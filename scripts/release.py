#!/usr/bin/env python3
"""Build on the signing Mac. Only 'publish' changes GitHub."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
REPO = "alexamber/ccs"
PLIST = Path("macOS/Info.plist")
CASK = Path("Casks/ccs.rb")
DIST = Path("dist")
APP = Path("build/CCS.app")
OUT = Path("build/release")
DOWNLOAD = f"https://github.com/{REPO}/releases/download"
GITLEAKS = os.environ.get("GITLEAKS", "gitleaks")


def run(*args):
    subprocess.run(args, check=True)


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def manifest(app):
    return {p.relative_to(app): ("link", os.readlink(p)) if p.is_symlink() else
            (p.stat().st_mode & 0o111, digest(p)) if p.is_file() else ("directory",)
            for p in app.rglob("*")}


def scan(path):
    run(GITLEAKS, "dir", "--redact=100", "--no-banner", path)


def verify_bundle(version, build, base, work):
    mounted, extracted = work / "mounted", work / "extracted"
    mounted.mkdir()
    dmg = DIST / (base + ".dmg")
    run("hdiutil", "verify", dmg)
    run("codesign", "--verify", "--strict", dmg)
    run("xcrun", "stapler", "validate", dmg)
    run("spctl", "-a", "--type", "execute", APP)
    run("spctl", "-a", "--type", "open", "--context", "context:primary-signature", dmg)
    run("ditto", "-x", "-k", DIST / (base + ".zip"), extracted)
    expected = manifest(APP)
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mounted, dmg)
    try:
        for directory in (mounted, extracted):
            bundle = directory / "CCS.app"
            require(manifest(bundle) == expected, f"{directory.name} differs from signed app")
            run("codesign", "--verify", "--deep", "--strict", bundle)
            run("xcrun", "stapler", "validate", bundle)
        scan(mounted)
    finally:
        run("hdiutil", "detach", mounted)
    contents = APP / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (version, build),
            "Wrong app version or build number")
    for name in ("CCSApp", "ccs"):
        architectures = output("lipo", "-archs", contents / "MacOS" / name).split()
        require({"arm64", "x86_64"}.issubset(architectures), f"{name} is not universal")
    for name in ("LICENSE", "SwiftTerm-LICENSE", "Sparkle-LICENSE"):
        require((contents / "Resources" / name).stat().st_size, f"Empty {name}")
    for path in contents.rglob("*"):
        if not path.is_symlink() and path.is_file():
            require(os.fsencode(Path.home()) not in path.read_bytes(), f"Local home path in {path}")
    cli = contents / "MacOS/ccs"
    require(output(cli, "--version") == "ccs " + version, "CLI version mismatch")
    run(sys.executable, "scripts/check-native.py", cli)
    run(sys.executable, "scripts/check-update.py")


def version_tuple(version):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Use a stable version such as 2.1.0")
    return tuple(map(int, version.split(".")))


def check_source():
    run("git", "diff", "--quiet")
    run("git", "diff", "--cached", "--check")
    require(not output("git", "ls-files", "--others", "--exclude-standard", "--", "Sources", "Tests", "macOS", "Vendor"),
            "Review untracked build inputs before packaging")
    return output("git", "write-tree")


class Release:
    def __init__(self, version):
        version_tuple(version)
        self.version = version
        self.tag = "v" + version
        self.notes = Path(f"docs/release-notes-{version}.md")
        self.base = f"CCS-{version}-macos-universal"
        self.names = [self.base + ext for ext in (".dmg", ".zip", ".sha256")] + ["appcast.xml"]
        self.receipt = OUT / (self.tag + ".json")

    def checks(self, preview=False):
        latest = output("gh", "release", "view", "--repo", REPO, "--json", "tagName", "--jq", ".tagName")
        require(latest.startswith("v") and version_tuple(latest[1:]) < version_tuple(self.version),
                "Release must advance the published version")
        run("git", "merge-base", "--is-ancestor", latest, "HEAD")
        command = [sys.executable, "scripts/checks.py", "release-plan" if preview else "release", "--base", latest]
        if not preview:
            command = ["caffeinate", "-di", *command]
        run(*command)

    def plan(self):
        self.checks(preview=True)

    def prepare(self):
        check_source()
        run("git", "ls-files", "--error-unmatch", self.notes)
        info = plistlib.loads(PLIST.read_bytes())
        current = version_tuple(info["CFBundleShortVersionString"])
        require(version_tuple(self.version) >= current, "Refusing to lower the version")
        if version_tuple(self.version) > current:
            info["CFBundleShortVersionString"] = self.version
            info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + 1)
            PLIST.write_bytes(plistlib.dumps(info, sort_keys=False))
            run("git", "add", "--", PLIST)
        inputs = check_source()
        self.checks()
        require(inputs == check_source(), "Source changed during tests")
        run("bash", "scripts/build-app.sh", "--release")
        require(inputs == check_source(), "Source changed during packaging")
        run("bash", "scripts/make-cask.sh")
        readme = Path("README.md")
        text = re.sub(r"v[0-9.]+/CCS-[0-9.]+-macos-universal.dmg", f"{self.tag}/{self.base}.dmg", readme.read_text())
        text = re.sub(r"what’s new in CCS [0-9.]+\]\(docs/release-notes-[0-9.]+.md\)",
                      f"what’s new in CCS {self.version.rsplit('.', 1)[0]}]({self.notes})", text)
        readme.write_text(text)
        run("git", "add", "--", readme, CASK)
        self.verify()

    def assets(self):
        return {name: digest(DIST / name) for name in self.names}

    def verify_metadata(self, assets):
        info = plistlib.loads(PLIST.read_bytes())
        build = info["CFBundleVersion"]
        require(info["CFBundleShortVersionString"] == self.version, "Wrong source version")
        dmg, archive, checksums, feed = self.names
        expected = [f"{assets[name]}  {name}" for name in (dmg, archive, feed)]
        require((DIST / checksums).read_text().splitlines() == expected, "Manifest mismatch")
        cask = CASK.read_text()
        require(f'version "{self.version}"' in cask and f'sha256 "{assets[dmg]}"' in cask, "Cask mismatch")
        readme = Path("README.md").read_text()
        require(f"{DOWNLOAD}/{self.tag}/{dmg}" in readme and str(self.notes) in readme, "README links out of date")
        require(self.notes.read_text().startswith("# CCS " + self.version + "\n"), "Missing release notes heading")
        item = ElementTree.parse(DIST / feed).find("channel/item")
        ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        require(item is not None and item.findtext(ns + "shortVersionString") == self.version
                and item.findtext(ns + "version") == build, "Feed version mismatch")
        enclosure = item.find("enclosure")
        require(enclosure is not None and enclosure.get("url") == f"{DOWNLOAD}/{self.tag}/{archive}"
                and enclosure.get("length") == str((DIST / archive).stat().st_size), "Feed enclosure mismatch")
        return build

    def verify(self):
        tree, assets = check_source(), self.assets()
        inputs = output("git", "ls-files", "-z", "--", "Sources", "macOS", "Vendor", "Package.swift",
                        "Package.resolved", "scripts/build-app.sh").split("\0")
        for path in filter(None, inputs):
            require(Path(path).stat().st_mtime <= (APP / "Contents/MacOS/CCSApp").stat().st_mtime,
                    f"{path} changed after packaging. Run prepare again.")
        build = self.verify_metadata(assets)
        run(".build/artifacts/sparkle/Sparkle/bin/sign_update", "--account", "io.github.alexamber.ccs",
            "--verify", DIST / "appcast.xml")
        with tempfile.TemporaryDirectory(dir=OUT) as folder:
            work = Path(folder).resolve()
            run("git", "checkout-index", "--all", "--prefix=" + str(work / "source") + "/")
            scan(work / "source")
            verify_bundle(self.version, build, self.base, work)
        require(tree == check_source() and assets == self.assets(), "Inputs changed during verification")
        self.receipt.write_text(json.dumps(dict(tree=tree, assets=assets)))
        print("Verified", self.tag, "build", build, "tree", tree, flush=True)

    def remote_assets(self, draft):
        info = json.loads(output("gh", "release", "view", self.tag, "--repo", REPO,
                                 "--json", "isDraft,isPrerelease,tagName,assets"))
        require(info["isDraft"] == draft and not info["isPrerelease"] and info["tagName"] == self.tag,
                "Unexpected GitHub release state")
        files = {a["name"]: a for a in info["assets"]}
        require(set(files) == set(self.names), "Unexpected GitHub assets")
        for name, sha in self.assets().items():
            require(files[name]["digest"] == "sha256:" + sha and files[name]["size"] == (DIST / name).stat().st_size,
                    "GitHub digest or size mismatch for " + name)
        print("Verified four GitHub assets", flush=True)

    def verify_public(self):
        self.remote_assets(False)
        self.verify_metadata(self.assets())
        latest = output("gh", "release", "view", "--repo", REPO, "--json", "tagName", "--jq", ".tagName")
        require(latest == self.tag, "Unexpected latest release")
        with tempfile.TemporaryDirectory(dir=OUT) as folder:
            for name in self.names:
                target = Path(folder) / name
                url = (f"https://github.com/{REPO}/releases/latest/download/appcast.xml" if name == "appcast.xml"
                       else f"{DOWNLOAD}/{self.tag}/{name}")
                run("curl", "-fsSL", "--retry", "3", "-o", target, url)
                require(digest(target) == digest(DIST / name), "Download mismatch for " + name)
        cask = subprocess.check_output(["gh", "api", "-H", "Accept: application/vnd.github.raw+json",
                                        f"repos/{REPO}/contents/{CASK}?ref=main"])
        require(cask == CASK.read_bytes(), "Published Homebrew cask mismatch")
        print(f"Verified public downloads, update feed and cask for {self.tag}")

    def publish(self):
        require(output("git", "branch", "--show-current") == "main", "Publish from main")
        require(output("git", "remote", "get-url", "--push", "origin") in
                (f"https://github.com/{REPO}.git", f"git@github.com:{REPO}.git"), "Unexpected origin")
        tree = check_source()
        require(tree == output("git", "rev-parse", "HEAD^{tree}"), "Commit the reviewed release first")
        receipt = json.loads(self.receipt.read_text())
        require(receipt == dict(tree=tree, assets=self.assets()), "Inputs changed. Verify again.")
        build = self.verify_metadata(receipt["assets"])
        latest = output("gh", "release", "view", "--repo", REPO, "--json", "tagName", "--jq", ".tagName")
        if latest == self.tag:
            self.verify_public()
            return
        require(latest.startswith("v") and version_tuple(latest[1:]) < version_tuple(self.version),
                "Release must advance the published version")
        previous = plistlib.loads(subprocess.check_output(["git", "show", f"{latest}:{PLIST}"]))
        require(int(build) > int(previous["CFBundleVersion"]), "Increment CFBundleVersion before publishing")
        run("git", "merge-base", "--is-ancestor", latest, "HEAD")
        run(GITLEAKS, "git", "--log-opts=--all", "--redact=100", "--no-banner")
        if not output("git", "tag", "--list", self.tag):
            run("git", "tag", "-a", self.tag, "-m", "CCS " + self.version)
        require(output("git", "rev-parse", self.tag + "^{commit}") == output("git", "rev-parse", "HEAD"),
                "Existing tag points at another commit")
        run("git", "push", "--atomic", "origin", "HEAD:refs/heads/main", "refs/tags/" + self.tag)
        releases = json.loads(output("gh", "release", "list", "--repo", REPO, "--limit", "100",
                                     "--json", "tagName,isDraft"))
        if not any(r["tagName"] == self.tag for r in releases):
            run("gh", "release", "create", self.tag, "--repo", REPO, "--verify-tag", "--draft",
                "--title", "CCS " + self.version, "--notes-file", self.notes)
        draft = json.loads(output("gh", "release", "view", self.tag, "--repo", REPO,
                                  "--json", "isDraft,isPrerelease,assets,body"))
        require(draft["isDraft"] and not draft["isPrerelease"], "Expected an unpublished stable draft")
        require(draft["body"].strip() == self.notes.read_text().strip(), "Draft notes differ from reviewed notes")
        missing = [DIST / n for n in self.names if n not in {a["name"] for a in draft["assets"]}]
        if missing:
            run("gh", "release", "upload", self.tag, "--repo", REPO, *missing)
        self.remote_assets(True)
        run("gh", "release", "edit", self.tag, "--repo", REPO, "--draft=false", "--latest")
        self.verify_public()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["plan", "prepare", "verify", "publish", "verify-public"])
    parser.add_argument("version", help="Stable version, e.g. 2.1.0")
    args = parser.parse_args()
    os.chdir(ROOT)
    OUT.mkdir(parents=True, exist_ok=True)
    release = Release(args.version)
    try:
        getattr(release, args.command.replace("-", "_"))()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))


if __name__ == "__main__":
    main()
