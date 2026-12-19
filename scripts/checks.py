"""Non-windowed checks and opt-in desktop tests for a release."""
import argparse
import fcntl
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/checks"
STATE = OUT / "background.json"
HEADLESS = ("CCSCoreTests|ArtifactSearchTests|SessionNotificationQueueTests|TimelineHistoryTests|"
            "WorkspaceSessionHistoryTests|WorkspaceSessionCatalogTests|WorkspaceFileSearchTests.testSearch|"
            "WorkspaceFileSearchTests.testNewSearch")


def tests(name, *args, **env):
    log = OUT / (name + ".log")
    print(f"Running {name} → {log.relative_to(ROOT)}", flush=True)
    start = time.monotonic()
    with log.open("w") as stream:
        result = subprocess.run(["swift", "test", *args], stdout=stream, stderr=subprocess.STDOUT,
                                env={**os.environ, **env})
    lines = log.read_text(errors="replace").splitlines()
    counts = [int(match[1]) for line, following in zip(lines, lines[1:])
              if ".xctest' passed" in line
              for match in [re.search(r"Executed (\d+) tests?,", following)] if match]
    for line in lines:
        if "Test skipped" in line or line.startswith(("Claude list fullscreen", "Terminal fullscreen",
                                                     "Chooser while frame locked", "Scroll Metal", "Scroll CoreGraphics")):
            print(line)
    skipped = sum("Test skipped" in line for line in lines)
    passed = sum(counts) - skipped
    if result.returncode or passed < 1:
        print("\n".join([line for line in lines if "error: -" in line or ": error:" in line][-10:] + lines[-10:]))
        raise SystemExit(result.returncode or f"{name}: no tests passed")
    print(f"{name}: {passed} passed, {skipped} skipped in {time.monotonic() - start:.1f}s", flush=True)


def desktop():
    # Build once. Isolate real full-screen transitions from each other.
    binary = os.environ.get("CCS_TEST_REPORT_CODEX") or shutil.which("codex")
    if not binary:
        raise SystemExit("Set CCS_TEST_REPORT_CODEX to the local Codex executable.")
    base = ["-c", "release"]
    tests("suite", *base, "--skip", "ReportSpacesTests|WorkspacePerformanceTests",
          CCS_TEST_REPORT_CODEX=binary, CCS_DISABLE_METAL="0", CCS_BENCHMARK="0")
    base.append("--skip-build")
    # Only the live PTY path depends on the renderer. The native list and
    # Codex restore, topic and history fixtures each run once.
    for name, disable_metal in (("picker", "0"), ("picker-cg", "1")):
        tests(name, *base, "--filter", "WorkspacePerformanceTests.testWorkspaceInFullScreen",
              CCS_TEST_REPORT_SPACES="1", CCS_DISABLE_METAL=disable_metal)
    tests("scroll", *base, "--filter", "WorkspacePerformanceTests.testScrollResponsiveness",
          CCS_BENCHMARK="1", CCS_DISABLE_METAL="0")
    tests("spaces", *base, "--filter", "ReportSpacesTests", CCS_TEST_REPORT_SPACES="1")


def record(**fields):
    temp = STATE.with_suffix(".tmp")
    temp.write_text(json.dumps({**fields, "time": time.ctime()}))
    temp.replace(STATE)


def background():
    # The worker inherits the lock even after its initiating shell exits.
    with (OUT / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("A background check is already running. Use bash scripts/dev.sh status.")
            return
        with (OUT / "background.log").open("w") as log:
            record(state="starting")
            process = subprocess.Popen([sys.executable, __file__, "worker"], stdin=subprocess.DEVNULL,
                                       stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
                                       pass_fds=(lock.fileno(),))
        print(f"Started background checks (PID {process.pid}). Use bash scripts/dev.sh status.")


def status():
    if not STATE.exists():
        raise SystemExit("No background check has run yet.")
    info = json.loads(STATE.read_text())
    print(info["state"], info["time"], "— build/checks/headless.log")
    if info["state"] in ("starting", "running"):
        with (OUT / "lock").open("r") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return
        raise SystemExit("Background check interrupted. Run it again.")
    print((OUT / "background.log").read_text(errors="replace").strip())
    raise SystemExit(info["code"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["check", "bg", "status", "desktop", "worker"])
    command = parser.parse_args().command
    os.chdir(ROOT)
    OUT.mkdir(parents=True, exist_ok=True)
    if command in ("check", "desktop"):
        subprocess.run([sys.executable, "scripts/test_release.py"], check=True)
    if command == "desktop":
        desktop()
    elif command == "bg":
        background()
    elif command == "status":
        status()
    elif command == "worker":
        os.nice(10)
        record(state="running")
        code = subprocess.call([sys.executable, __file__, "check"])
        record(state="failed" if code else "passed", code=code)
        raise SystemExit(code)
    else:
        tests("headless", "--jobs", "4", "--filter", HEADLESS)


if __name__ == "__main__":
    main()
