import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import release_metadata as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.current = root / "current"
        self.history = root / "history"
        self.source = root / "project"
        self.source.mkdir()
        for file in ["README.md", "README_EN.md", "APIQuotaDashboard.xcodeproj/project.pbxproj"]:
            target = self.source / file
            target.parent.mkdir(exist_ok=True)
            target.write_bytes((release.PROJECT / file).read_bytes())
        self.candidate = root / "APIQuotaDashboard-v9.0-build123.zip"
        info = plistlib.dumps(dict(CFBundleIdentifier=release.BUNDLE,
                                   CFBundleVersion="123", CFBundleShortVersionString="9.0"))
        (self.source / "Info.plist").write_bytes(info)
        with zipfile.ZipFile(self.candidate, "w") as z:
            z.writestr(release.INFO, info)
        changes = patch.multiple(release, CURRENT=self.current, HISTORY=self.history,
                                 PROJECT=self.source, ROOT=root)
        changes.start()
        self.addCleanup(changes.stop)

    def test_sync_and_rebuild_preserve_old_package(self):
        release.run("--sync")
        self.assertIn("Build 123", (self.source / "README.md").read_text())
        release.run("--publish", self.candidate)
        original = self.candidate.read_bytes()
        with zipfile.ZipFile(self.candidate, "a") as z:
            z.writestr("revision", "2")
        release.run("--publish", self.candidate)
        release.run("--check")
        self.assertEqual(next(self.history.glob("*/*.zip")).read_bytes(), original)
        self.assertEqual((self.current / self.candidate.name).read_bytes(), self.candidate.read_bytes())

    def test_corrupt_checksum_stops_replacement(self):
        release.run("--publish", self.candidate)
        (self.current / release.CHECKSUM).write_text("invalid")
        with self.assertRaises(ValueError):
            release.run("--publish", self.candidate)
        self.assertFalse(self.history.exists())

    def test_wrong_version_does_not_publish(self):
        with zipfile.ZipFile(self.candidate, "w") as z:
            z.writestr(release.INFO, plistlib.dumps(dict(CFBundleIdentifier=release.BUNDLE,
                       CFBundleVersion="122", CFBundleShortVersionString="9.0")))
        with self.assertRaises(ValueError):
            release.run("--publish", self.candidate)
        self.assertFalse(self.current.exists())

    def test_rollback_after_copy(self):
        release.run("--publish", self.candidate)
        original = {p.name: p.read_bytes() for p in self.current.iterdir()}
        with zipfile.ZipFile(self.candidate, "a") as z:
            z.writestr("revision", "new")
        write = release.write

        def fail_once(path, data):
            if path == self.current / release.CHECKSUM and data != original[path.name]:
                raise OSError("simulated write error")
            write(path, data)

        with patch.object(release, "write", fail_once), self.assertRaises(OSError):
            release.run("--publish", self.candidate)
        self.assertEqual(original, {p.name: p.read_bytes() for p in self.current.iterdir()})


if __name__ == "__main__":
    unittest.main()
