#!/usr/bin/env python3
"""Regression tests for checking the staged source and the shareable ZIP."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


class SourcePrivacyTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / "script").mkdir()
        self.checker = self.root / "script" / "check_source_privacy.py"
        shutil.copyfile(Path(__file__).with_name(self.checker.name), self.checker)
        self.git("init", "-q")
        self.git("add", "script")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True)

    def check(self, *args):
        return subprocess.run([sys.executable, self.checker, *args], cwd=self.root,
                              capture_output=True, text=True)

    def test_index_and_working_copy_are_both_checked(self):
        file = self.root / "guide.md"
        private = "/Users" + "/example-owner"
        file.write_text(private)
        self.git("add", file.name)
        file.write_text("shareable example")
        for result in [self.check(), self.check_after_deletion(file)]:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("absolute user home path", result.stderr)
            self.assertNotIn(private, result.stderr)
        file.write_text("shareable example")
        self.git("add", file.name)
        self.assertEqual(self.check().returncode, 0)
        file.write_text(private)
        self.assertNotEqual(self.check().returncode, 0)

    def check_after_deletion(self, file):
        file.unlink()
        return self.check()

    def test_archived_state_and_private_terms(self):
        archive = self.root / "source.zip"
        terms = self.root / "local-terms"
        terms.write_text("fixture-only-name")
        with zipfile.ZipFile(archive, "w") as source:
            source.writestr("FinderPath/terminal-sessions.json", "[]")
            source.writestr("FinderPath/readme.md", "Fixture-Only-Name")
        result = self.check("--archive", archive, "--private-terms-file", terms)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("private configuration or user data", result.stderr)
        self.assertIn("maintainer-specified private information", result.stderr)
        self.assertNotIn("fixture-only-name", result.stderr.lower())
        with zipfile.ZipFile(archive, "w") as source:
            source.writestr("FinderPath/readme.md", "Open-source build instructions")
        self.assertEqual(self.check("--archive", archive, "--private-terms-file", terms).returncode, 0)

    def test_zip_metadata_and_directory_names_are_scanned(self):
        archive = self.root / "source.zip"
        private = "/Users" + "/example-owner"
        with zipfile.ZipFile(archive, "w") as source:
            source.comment = private.encode()
            file = zipfile.ZipInfo("readme.md")
            file.comment = private.encode()
            filename = private.lstrip("/") + "/"
            source.writestr("source/" + filename, b"")
            source.writestr(file, "Public text")
        result = self.check("--archive", archive)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ZIP comment", result.stderr)
        self.assertIn("private information in filename", result.stderr)
        self.assertIn("readme.md", result.stderr)
        self.assertNotIn("example-owner", result.stderr)


if __name__ == "__main__":
    unittest.main()
