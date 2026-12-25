"""Select local checks, run the release suite or measure an unlocked desktop."""
import argparse
import fcntl
import json
import os
import re
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/checks"
STATE = OUT / "background.json"
HEADLESS = ("CCSCoreTests|ArtifactSearchTests|SessionNotificationQueueTests|TimelineHistoryTests|"
            "WorkspaceSessionHistoryTests|WorkspaceSessionCatalogTests|WorkspaceFileSearchTests.testSearchIncludes|"
            "WorkspaceFileSearchTests.testNewSearch")


# Keep common UI edits local. Shared or unfamiliar app code gets the broader
# app suite. Real Space transitions and timing trials are always explicit.
SCREEN = "ReportSpacesTests|WorkspacePerformanceTests"
AREAS = {
    "UniWheel UnicornMenu":
        "UniLauncherTests|BubbleDragTests",
    "Popup PaletteRows PaletteSearch TransientUIDismissal":
        "PaletteTests|UniLauncherTests|TerminalSelectionTests",
    "TerminalTimeline TimelineHistory":
        "TimelineHistoryTests|TimelineRowTests|ReportDeskTests.testScrollFocus|WorkspaceSessionPaneTests.testSessionShortcut|ReportCodexIntegrationTests",
    "WorkspaceBrowser WorkspaceFileTree WorkspaceFileSearch WorkspacePins":
        "WorkspaceFileSearchTests|WorkspaceTreeTests|WorkspacePinsTests|WorkspaceSessionPaneTests.testFilesSidebar",
    "WorkspaceSessionPane ReportDivider WorkspaceHeader":
        "WorkspaceSessionPaneTests|ReportDeskTests.testHeader|ReportDeskTests.testScrollFocus|ReportEmbeddedTerminalTests.testLivePrompt",
    "ReportDesk ReportDeskRegistry WorkspaceLaunch":
        "ReportDeskTests|ReportDeskRegistryTests|WorkspaceSessionPaneTests|WorkspaceContinuityTests",
    "ReportEmbeddedTerminal TerminalTranscriptStyle":
        "ReportEmbeddedTerminalTests|TerminalTranscriptStyleTests|ReportDeskTests.testScrollFocus",
    "TerminalSessionPopup BubbleDrag SessionSpeechBubble":
        "TerminalSessionPopupTests|BubbleDragTests|SessionOverviewTests|UniLauncherTests",
}


def changed_paths():
    # Include the index, working tree, new files and both sides of renames.
    for command in (["diff", "--name-only", "--no-renames", "-z", "HEAD", "--"],
                    ["ls-files", "--others", "--exclude-standard", "-z"]):
        for path in subprocess.check_output(["git", *command]).split(b"\0"):
            if path:
                yield Path(os.fsdecode(path))


def select(paths):
    suites = {folder.name for folder in (ROOT / "Tests").glob("*Tests") if folder.is_dir()}
    filters = set()
    for path in paths:
        if path.parts[0] in ("Vendor", "macOS") or path.name in ("Package.swift", "Package.resolved"):
            return "|".join(sorted(suites))
        if path.parts[0] not in ("Sources", "Tests"):
            continue
        name, module = path.stem, path.parts[1]
        if path.parts[0] == "Tests":
            if name in SCREEN.split("|"):
                continue
            classes = re.findall(r"class (\w+)\s*:\s*XCTestCase", path.read_text()) if path.suffix == ".swift" and path.is_file() else []
            filters.update(classes or [module if module in suites else "CCSAppTests"])
        elif module == "CCSAskUni" and name in ("Capture", "Launcher", "PanelView"):
            filters.update(("CaptureTests", "UniLauncherTests", "PaletteTests", "TerminalSelectionTests"))
        elif module in ("CCSCLI", "CTerminal", "CCSCore"):
            filters.add("CCSCoreTests")
        elif module + "Tests" in suites and module != "CCSApp":
            filters.add(module + "Tests")
        else:
            area = next((group for names, group in AREAS.items() if name in names.split()), None)
            if area:
                filters.update(area.split("|"))
            elif (ROOT / "Tests/CCSAppTests" / (name + "Tests.swift")).is_file():
                filters.add(name + "Tests")
            else:
                filters.add("CCSAppTests")
    return "|".join(sorted(filters))


# Real windows are only needed for changes to Space transitions, docking,
# or rendering. Keep the two renderer checks separate from the Spaces tests.
RENDER = {"WorkspacePerformanceTests", "TerminalTimeline", "ReportSessionPicker",
          "ReportDivider", "TerminalTranscriptStyle"}
SPACES = {"ReportSpacesTests", "ReportDeskRegistry", "WorkspaceLaunch",
          "AppDelegate", "main", "TerminalSessionPopup"}
BOTH = {"ReportEmbeddedTerminal", "ReportDesk", "WorkspaceSessionPane",
        "WorkspaceHeader", "FullScreenRefreshPanel"}


def desktop_groups(paths):
    groups = set()
    for path in paths:
        if path.parts[0] in ("macOS", "Vendor") or path.name in ("Package.swift", "Package.resolved"):
            return {"picker", "spaces"}
        if path.parts[0] not in ("Sources", "Tests"):
            continue
        if path.parts[1] == "CTerminal":
            return {"picker", "spaces"}
        if path.parts[1] not in ("CCSApp", "CCSAppTests"):
            continue
        if path.stem in BOTH:
            return {"picker", "spaces"}
        if path.stem in RENDER:
            groups.add("picker")
        if path.stem in SPACES:
            groups.add("spaces")
    return groups


def release_paths(base):
    # Compare the entire staged snapshot, including commits since publication,
    # deletions and both sides of renames. Never include unrelated local drafts.
    names = subprocess.check_output(["git", "diff", "--cached", "--no-renames", "--name-only", "-z", base, "--"])
    paths = {Path(os.fsdecode(name)) for name in names.split(b"\0") if name}
    plist = Path("macOS/Info.plist")
    if plist in paths:
        def settings(ref):
            info = plistlib.loads(subprocess.check_output(["git", "show", f"{ref}:{plist}"]))
            for key in ("CFBundleVersion", "CFBundleShortVersionString"):
                info.pop(key, None)
            return info
        if settings(base) == settings(""):
            paths.remove(plist)
    return paths


def changed(preview):
    paths = set(changed_paths())
    selected = select(paths)
    if any(p.parent == Path("scripts") and p.suffix in (".sh", ".py") for p in paths):
        print("Offline script checks", flush=True)
        if not preview:
            offline()
    if desktop_groups(paths):
        print("For full-screen or desktop behavior, run bash scripts/dev.sh screen.")
    run_selected(selected, preview)


def run_selected(selected, preview, runner=None):
    if not selected:
        print("No regular Swift checks selected for the working tree.")
        return
    print("Selected:", selected, flush=True)
    if preview:
        return
    env = {}
    if any(group in selected for group in ("ReportCodexIntegrationTests", "WorkspaceAskLaunchTests", "CCSAppTests")):
        binary = os.environ.get("CCS_TEST_REPORT_CODEX") or shutil.which("codex")
        if binary:
            env["CCS_TEST_REPORT_CODEX"] = binary
        elif runner:
            raise SystemExit("Set CCS_TEST_REPORT_CODEX to the local Codex executable.")
    execute = runner or tests
    # Region selection cancels on app or Space changes. In a broad release
    # run, give it a fresh AppKit process after the workspace focus tests.
    eye = "UniLauncherTests.testEyeOpensRegionPickerAndEscapeCancelsBeforeCapture"
    isolate_eye = runner is not None and "CCSAppTests" in selected.split("|")
    skip = SCREEN + "|" + eye if isolate_eye else SCREEN
    execute("changed", "--filter", selected, "--skip", skip, CCS_BENCHMARK="0", CCS_TEST_REPORT_SPACES="0", **env)
    if isolate_eye:
        execute("eye", "--filter", eye, CCS_BENCHMARK="0", CCS_TEST_REPORT_SPACES="0")


def offline():
    subprocess.run([sys.executable, "-m", "unittest", "discover", "-s", "scripts", "-p", "test_*.py"], check=True)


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
                                                     "Chooser while frame locked", "Metal presentation",
                                                     "Terminal wheel", "Metal wheel")):
            print(line)
    skipped = sum("Test skipped" in line for line in lines)
    passed = sum(counts) - skipped
    if result.returncode or passed < 1:
        errors = [line for line in lines if "error: -" in line or ".swift:" in line and ": error:" in line]
        print("\n".join(errors[-10:] + lines[-10:]))
        raise SystemExit(result.returncode or f"{name}: no tests passed")
    print(f"{name}: {passed} passed, {skipped} skipped in {time.monotonic() - start:.1f}s", flush=True)


def release_checks(base, preview):
    paths = release_paths(base)
    selected, screen = select(paths), desktop_groups(paths)
    scripts = any(p.parent == Path("scripts") and p.suffix in (".sh", ".py") for p in paths)
    groups = ", ".join(sorted(screen)) or "none"
    print(f"Release changes since {base} | scripts: {scripts} | desktop: {groups}", flush=True)
    if preview:
        run_selected(selected, True)
        return
    if scripts:
        offline()

    # Resume after a failed group only with identical staged inputs and base.
    progress = OUT / "release-progress.json"
    key = [base, subprocess.check_output(["git", "write-tree"], text=True).strip()]
    try:
        state = json.loads(progress.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        state = {}
    passed = state.get("passed", []) if state.get("key") == key else []
    built = False

    def run_group(name, *args, **env):
        nonlocal built
        if name in passed:
            print(f"{name}: already passed for this tree", flush=True)
            return
        # A previous invocation may have cleaned the build directory.
        if screen:
            flags = ["-c", "release"] + (["--skip-build"] if built else [])
            args = [*flags, *args]
        tests(name, *args, **env)
        built = True
        passed.append(name)
        progress.write_text(json.dumps({"key": key, "passed": passed}))

    run_selected(selected, False, run_group)
    if screen:
        screen_tests(run_group, screen)
    progress.unlink(missing_ok=True)


def screen_tests(run_group, groups, benchmark=False):
    if "picker" in groups:
        for name, disable_metal in (("picker", "0"), ("picker-cg", "1")):
            run_group(("benchmark-" if benchmark else "") + name, "--filter", "WorkspacePerformanceTests",
                      CCS_TEST_REPORT_SPACES="1", CCS_DISABLE_METAL=disable_metal, CCS_BENCHMARK="1" if benchmark else "0")
    if "spaces" in groups:
        # Keep dock activation independent of temporary desktops.
        dock = "ReportSpacesTests.testUnicornDocks"
        run_group("spaces", "--filter", "ReportSpacesTests", "--skip", dock, CCS_TEST_REPORT_SPACES="1")
        run_group("dock", "--filter", dock, CCS_TEST_REPORT_SPACES="1")


def desktop(command):
    base = ["-c", "release"]

    def run_group(name, *args, **env):
        tests(name, *base, *args, **env)
        if "--skip-build" not in base:
            base.append("--skip-build")

    if command == "desktop":
        binary = os.environ.get("CCS_TEST_REPORT_CODEX") or shutil.which("codex")
        if not binary:
            raise SystemExit("Set CCS_TEST_REPORT_CODEX to the local Codex executable.")
        run_group("suite", "--skip", SCREEN, CCS_TEST_REPORT_CODEX=binary,
                  CCS_DISABLE_METAL="0", CCS_BENCHMARK="0")
    benchmark = command == "benchmark"
    screen_tests(run_group, {"picker"} if benchmark else {"picker", "spaces"}, benchmark)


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
    parser.add_argument("command", choices=["release", "release-plan", "changed", "plan", "check", "bg", "status", "desktop", "screen", "benchmark", "worker"])
    parser.add_argument("--base")
    args = parser.parse_args()
    command = args.command
    os.chdir(ROOT)
    OUT.mkdir(parents=True, exist_ok=True)
    if command in ("release", "release-plan"):
        if not args.base:
            parser.error("--base is required for release checks")
        return release_checks(args.base, command == "release-plan")
    if command in ("check", "desktop"):
        offline()
    if command in ("changed", "plan"):
        changed(command == "plan")
    elif command in ("desktop", "screen", "benchmark"):
        desktop(command)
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
