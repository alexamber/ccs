"""Offline checks for the release gates. Never contact GitHub or Keychain."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(folder.name)
        self.release = release.Release("2.1.0")
        release.OUT.mkdir(parents=True)
        release.DIST.mkdir()
        for name in self.release.names:
            (release.DIST / name).write_bytes(name.encode())
        self.receipt = {"tree": "reviewed", "assets": self.release.assets()}
        self.release.receipt.write_text(json.dumps(self.receipt))

    def test_invalid_versions(self):
        for value in ("2.1", "v2.1.0", "2.1.0-rc", "../tag"):
            with self.assertRaises(SystemExit):
                release.Release(value)

    def test_changed_files_stop_before_tag_or_push(self):
        with patch.object(release, "run") as run, patch.object(release, "output") as output:
            for tree in ("changed", "reviewed"):
                output.side_effect = ["main", "https://github.com/alexamber/ccs.git", tree]
                with patch.object(release, "check_source", return_value=tree):
                    with self.assertRaisesRegex(SystemExit, "Inputs changed"):
                        self.release.publish()
                run.assert_not_called()
                (release.DIST / "appcast.xml").write_bytes(b"edited")

    def test_wrong_draft_digest_or_missing_asset_blocks_publication(self):
        files = [dict(name=name, digest="sha256:" + digest, size=len(name))
                 for name, digest in self.receipt["assets"].items()]
        data = dict(isDraft=True, isPrerelease=False, tagName=self.release.tag, assets=files)
        with patch.object(release, "output", side_effect=lambda *args: json.dumps(data)), patch("builtins.print"):
            self.release.remote_assets(True)
            files[-1]["digest"] = "sha256:incorrect"
            with self.assertRaisesRegex(SystemExit, "digest"):
                self.release.remote_assets(True)
            files.pop()
            with self.assertRaisesRegex(SystemExit, "assets"):
                self.release.remote_assets(True)


if __name__ == "__main__":
    unittest.main()
