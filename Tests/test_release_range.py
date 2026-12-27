"""Local Git fixtures. No network, repository hooks, user profiles, or application."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import verify_commit_privacy as identity
import verify_publish_range as publish


class PublishRange(unittest.TestCase):
    def run_git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "core.hooksPath=/dev/null", "-C", str(self.repo), *args], stderr=subprocess.PIPE
        ).decode().strip()

    def commit(self, text, name="item.txt", message="edit"):
        (self.repo / name).write_text(text)
        self.run_git("add", "--", name)
        self.run_git("commit", "-m", message)
        return self.run_git("rev-parse", "HEAD")

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name)
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(HOME=str(self.repo), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        for kind in ("AUTHOR", "COMMITTER"):
            env["GIT_" + kind + "_NAME"] = "Fixture"
            env["GIT_" + kind + "_EMAIL"] = "tester@users.noreply.github.com"
        for context in (patch.dict(os.environ, env, clear=True), patch.object(identity, "ROOT", self.repo)):
            context.start()
            self.addCleanup(context.stop)
        self.run_git("init", "-b", "main")
        self.base = self.commit("safe")

    def test_metadata_and_both_types_of_tag(self):
        self.commit("good")
        self.run_git("tag", "light")
        self.run_git("tag", "-a", "release", "-m", "ready")
        self.assertEqual(publish.check(self.base, "HEAD", ["light", "release"]), (1, 1, []))

    def test_intermediate_file_even_after_reversion(self):
        self.commit("/" + "Users/" + "fixture/notes")
        self.commit("safe")
        count, files, issues = publish.check(self.base, "HEAD", [])
        self.assertEqual((count, files), (2, 1))
        self.assertEqual(issues, ["commit #2 file content"])

    def test_intermediate_credentials_in_message(self):
        self.commit("ok", message="gh" + "p_" + "Z" * 24)
        self.assertIn("commit #1 metadata", publish.check(self.base, "HEAD", [])[2])

    def test_link_and_renamed_dotenv_are_refused(self):
        self.commit("safe", name=".env.local")
        (self.repo / "link").symlink_to("item.txt")
        self.run_git("add", "link")
        self.run_git("commit", "-m", "link")
        self.assertEqual(len(publish.check(self.base, "HEAD", [])[2]), 2)

    def test_reject_other_target_and_indirect_tag(self):
        self.run_git("tag", "old")
        self.commit("current")
        self.run_git("tag", "-a", "one", "-m", "release")
        self.run_git("tag", "-a", "two", "one", "-m", "release")
        self.assertEqual(publish.check(self.base, "HEAD", ["old", "two"])[2], ["tag #1", "tag #2"])

    def test_reject_private_tagger_and_message(self):
        self.commit("new")
        self.run_git("tag", "-a", "message", "-m", "private@example.invalid")
        with patch.dict(os.environ, GIT_COMMITTER_EMAIL="private@example.invalid"):
            self.run_git("tag", "-a", "sender", "-m", "ready")
        self.assertEqual(publish.check(self.base, "HEAD", ["sender", "message"])[2], ["tag #1", "tag #2"])

    def test_missing_tag_and_reverse_history_return_error_without_values(self):
        head = self.commit("new")
        for args in (["--base", self.base, "--tag", "hidden"], ["--base", head, "--head", self.base, "--no-tags"]):
            with patch.object(sys, "argv", ["check", *args]), redirect_stderr(StringIO()) as output:
                self.assertEqual(publish.main(), 2)
                self.assertNotIn("hidden", output.getvalue())
                self.assertNotIn(self.base, output.getvalue())

    def test_large_artifact_is_refused_without_examining_content(self):
        self.commit("new")
        with patch.object(publish, "MAX_BYTES", 2):
            self.assertEqual(publish.check(self.base, "HEAD", [])[2], ["commit #1 unsafe entry"])

    def test_filename_and_unfamiliar_mail_host_in_content(self):
        self.commit("ok", name="sample@example.invalid")
        self.commit("alias" + "@sample.mailbox.invalid")
        count, _, issues = publish.check(self.base, "HEAD", [])
        self.assertEqual(count, 2)
        self.assertEqual(set(issues), {"commit #1 file content", "commit #2 unsafe entry"})
        self.assertNotIn("sample", repr(issues))

    def test_explicit_tag_choice_and_receipt(self):
        tip = self.commit("ok")
        self.run_git("tag", "-a", "one", "-m", "release")
        tag_object = self.run_git("rev-parse", "refs/tags/one")
        for args in ([], ["--tag", "one", "--no-tags"]):
            with patch.object(sys, "argv", ["check", "--base", self.base, *args]), redirect_stderr(StringIO()):
                with self.assertRaises(SystemExit):
                    publish.main()
        for args in (["--no-tags"], ["--tag", "one"]):
            with patch.object(sys, "argv", ["check", "--base", self.base, *args]), redirect_stdout(StringIO()) as output:
                self.assertEqual(publish.main(), 0)
                self.assertIn(tip, output.getvalue())
                self.assertEqual(tag_object in output.getvalue(), "--tag" in args)

    def test_failed_tag_does_not_issue_receipt(self):
        self.commit("ok")
        self.run_git("tag", "-a", "problem", "-m", "private@example.invalid")
        out = []
        self.assertTrue(publish.check(self.base, "HEAD", ["problem"], receipt=out)[2])
        self.assertEqual(out, [])

    def test_private_paths_including_os_metadata_and_database_companions(self):
        for name in [".DS_Store", "Docs/.dS_sToRe", "._document", "Data/.env.stage/data",
                     "Local/cache.db-shm", "Local/state.SQLite3-WAL", "test.sqlite-journal",
                     "id_ecdsa", "fixture.CRT", "data.keychain-db", ".SSH/config"]:
            with self.subTest(name=name):
                self.assertTrue(publish.bad_name(name.encode()))
        for name in ["notes.swift", "Docs/DS_Store.md", "notes.sqlite.md", "Schemas/new.sql"]:
            self.assertFalse(publish.bad_name(name.encode()))

    def test_no_receipt_for_mac_metadata_in_a_prior_tree(self):
        self.commit("local", name=".DS_Store")
        self.run_git("mv", ".DS_Store", "renamed")
        self.run_git("commit", "-m", "rename")
        receipt = []
        self.assertIn("commit #2 unsafe entry", publish.check(self.base, "HEAD", [], receipt=receipt)[2])
        self.assertEqual(receipt, [])

    def test_long_runs_before_email_delimiters_keep_the_same_policy(self):
        run = b"a" * 8192
        self.assertFalse(publish.flagged(run + b"@example.invalid"))
        self.assertTrue(publish.flagged(run + b"@" + b"gmail.com"))
        self.assertTrue(publish.address_in(run + b"@example.invalid"))
        self.assertEqual(list(identity.EMAIL.finditer(run)), [])
        data = run + b" user-name[bot]@users.noreply.github.com"
        self.assertTrue(identity.PUBLIC.fullmatch(identity.EMAIL.search(data)[0]))

    def test_spaces_and_non_ascii_macos_user_paths(self):
        for component in ["user.test", "full name", "示例用户", "cafe\u0301"]:
            with self.subTest(component=component):
                self.assertTrue(publish.flagged(("/" + "Users/" + component + "/file").encode()))
        self.assertFalse(publish.flagged(b"Users are reading the manual"))
