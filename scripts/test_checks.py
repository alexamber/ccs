"""Exercise release selection without Swift, GUI access, signing or network."""
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import checks


class ReleaseChecksTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(folder.name)
        self.enterContext(patch.object(checks, "OUT", Path(folder.name)))
        self.enterContext(patch("builtins.print"))
        self.run_tests = self.enterContext(patch.object(checks, "tests"))
        self.offline = self.enterContext(patch.object(checks, "offline"))
        self.git("init", "-q")
        self.git("config", "user.email", "fixture@example.org")
        self.git("config", "user.name", "Fixture")
        self.plist = {"CFBundleVersion": "42", "CFBundleShortVersionString": "2.5.1", "LSUIElement": True}
        self.stage("macOS/Info.plist", plistlib.dumps(self.plist))
        self.git("commit", "-qm", "Published")
        self.git("tag", "v2.5.1")

    def git(self, *args):
        subprocess.run(["git", *args], check=True)

    def stage(self, name, data=b""):
        path = Path(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        self.git("add", "--", name)

    def test_eye_fix_includes_commits_and_staged_changes_but_ignores_version_bump(self):
        self.stage("Sources/CCSAskUni/Capture.swift")
        self.git("commit", "-qm", "Picker")
        self.stage("Sources/CCSApp/BubbleDrag.swift")
        self.stage("macOS/Info.plist", plistlib.dumps(dict(self.plist, CFBundleVersion="43",
                                                            CFBundleShortVersionString="2.5.2")))
        Path("Sources/CCSApp/ReportDesk.swift").touch()
        checks.release_checks("v2.5.1", True)
        self.run_tests.assert_not_called()
        checks.release_checks("v2.5.1", False)
        self.run_tests.assert_called_once()
        args = self.run_tests.call_args.args
        selected = args[args.index("--filter") + 1].split("|")
        for group in ("CaptureTests", "UniLauncherTests", "BubbleDragTests"):
            self.assertIn(group, selected)
        self.assertNotIn("CCSAppTests", selected)
        self.assertIn(checks.SCREEN, args)

    def test_broad_release_runs_region_picker_in_its_own_process(self):
        self.stage("Sources/CCSApp/main.swift")
        checks.release_checks("v2.5.1", False)
        changed, eye, spaces, dock = (call.args for call in self.run_tests.call_args_list)
        self.assertEqual([changed[0], eye[0], spaces[0], dock[0]], ["changed", "eye", "spaces", "dock"])
        target = eye[eye.index("--filter") + 1]
        self.assertEqual(target, "UniLauncherTests.testEyeOpensRegionPickerAndEscapeCancelsBeforeCapture")
        self.assertIn(target, changed[changed.index("--skip") + 1].split("|"))

    def test_metadata_and_script_changes(self):
        self.stage("docs/release-notes.md")
        checks.release_checks("v2.5.1", False)
        self.offline.assert_not_called()
        self.stage("scripts/release.py")
        checks.release_checks("v2.5.1", False)
        self.offline.assert_called_once()
        self.run_tests.assert_not_called()

    def test_real_plist_change_keeps_broad_coverage(self):
        self.stage("macOS/Info.plist", plistlib.dumps(dict(self.plist, LSUIElement=False)))
        paths = checks.release_paths("v2.5.1")
        self.assertIn(Path("macOS/Info.plist"), paths)
        self.assertEqual(checks.desktop_groups(paths), {"picker", "spaces"})

    def test_retry_resumes_at_failed_group_unless_tree_changed(self):
        self.stage("Sources/CCSApp/ReportDesk.swift")
        for edit in (False, True):
            with self.subTest(edit=edit):
                self.run_tests.side_effect = [None, None, None, SystemExit(1)]
                with self.assertRaises(SystemExit):
                    checks.release_checks("v2.5.1", False)
                self.run_tests.reset_mock(side_effect=True)
                if edit:
                    self.stage("Sources/CCSApp/ReportDesk.swift", b"edited")
                checks.release_checks("v2.5.1", False)
                groups = [call.args[0] for call in self.run_tests.call_args_list]
                self.assertEqual(groups, (["changed", "picker", "picker-cg"] if edit else []) + ["spaces", "dock"])
                self.assertNotIn("--skip-build", self.run_tests.call_args_list[0].args)
                self.run_tests.reset_mock()

    def test_desktop_scope(self):
        self.assertEqual(checks.desktop_groups([Path("Sources/CCSCLI/main.swift")]), set())
        for source, expected in (("UniWheel", set()), ("TerminalTimeline", {"picker"}),
                                 ("TerminalSessionPopup", {"spaces"}), ("ReportDesk", {"picker", "spaces"})):
            self.assertEqual(checks.desktop_groups([Path(f"Sources/CCSApp/{source}.swift")]), expected)
