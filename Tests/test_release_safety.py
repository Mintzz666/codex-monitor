"""Offline tests for local checks. Never contact GitHub or launch an application."""
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import verify_commit_privacy as privacy
import verify_release_artifact as release


def example(author=b"1+tester@users.noreply.github.com", committer=b"tester@users.noreply.github.com", message=b"test"):
    return b"tree " + b"0" * 40 + b"\nauthor Test <" + author + b"> 100 +0000\ncommitter Test <" + committer + b"> 100 +0000\n\n" + message + b"\n"


class ReleaseChecks(unittest.TestCase):
    def test_public_and_private_metadata(self):
        self.assertEqual(privacy.privacy_issues(example()), [])
        self.assertEqual(privacy.privacy_issues(example(author=b"3+example[bot]@users.noreply.github.com")), [])
        private = b"personal@example.invalid"
        for raw in (example(author=private), example(committer=private), example(message=private),
                    example(message=b"/" + b"Users/" + b"test/notes"), example(author=b"person@localhost"),
                    example().replace(b"author Test", b"author alias@example.invalid"), b"invalid"):
            self.assertTrue(privacy.privacy_issues(raw))
            self.assertNotIn("personal", repr(privacy.privacy_issues(raw)))

    def test_never_log_private_input(self):
        with patch.object(privacy, "audit", side_effect=subprocess.CalledProcessError(
                1, "private input", stderr=b"private output")), patch.object(sys, "argv", ["check", "--base", "private"]), redirect_stderr(StringIO()) as err:
            self.assertEqual(privacy.main(), 2)
            self.assertNotIn("private", err.getvalue().lower())

    def test_intermediate_commit_is_audited(self):
        start, bad, end = b"1" * 40, b"2" * 40, b"3" * 40
        sequence = [b"false", start, b"commit", end, b"commit", b"", end + b"\n" + bad, example(),
                    example(committer=b"person@example.invalid")]
        with patch.object(privacy, "git", side_effect=sequence):
            count, failed = privacy.audit("base")
        self.assertEqual((count, len(failed)), (2, 1))
        self.assertIn("#2", failed[0])
        self.assertNotIn("example.invalid", failed[0])

    def test_reject_shallow_tag_and_nonfastforward(self):
        for seq in ([b"true"], [b"false", b"1"*40, b"tag"],
                    [b"false", b"1"*40, b"commit", b"2"*40, b"commit", subprocess.CalledProcessError(1, "no")]):
            with patch.object(privacy, "git", side_effect=seq):
                with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                    privacy.audit("upstream")

    def test_every_expected_slice_exactly_once(self):
        with patch.object(subprocess, "check_output", return_value=b"x86_64 arm64\n"):
            release.verify_architectures(Path("sample"))
        for data in [b"", b"x86_64", b"arm64", b"arm64 arm64", b"x86_64 arm64 arm64e"]:
            with patch.object(subprocess, "check_output", return_value=data):
                with self.assertRaises(ValueError):
                    release.verify_architectures(Path("sample"))

    def test_reject_symlinks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "file").write_text("test")
            release.require_regular_tree(root)
            (root / "link").symlink_to(root / "file")
            with self.assertRaises(ValueError):
                release.require_regular_tree(root)

    def test_cannot_mix_app_only_and_dmg(self):
        with patch.object(sys, "argv", ["check", "--app-only", "--dmg", "a.dmg"]), redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit) as stop:
                release.main()
            self.assertEqual(stop.exception.code, 2)
