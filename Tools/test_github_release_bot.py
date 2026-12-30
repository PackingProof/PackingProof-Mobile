import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import github_release_bot as bot


class ReleaseBotTests(unittest.TestCase):
    def test_new_token_for_each_command_no_personal_fallback(self):
        with patch.dict(os.environ, {"GH_TOKEN": "stale", "GITHUB_TOKEN": "personal"}), \
                patch.object(bot, "installation_token", side_effect=["first", "second"]), \
                patch.object(subprocess, "run") as run:
            bot.run(["check"])
            bot.run(["release", "view", "v0.0.1+1"])
            self.assertEqual(os.environ["GH_TOKEN"], "stale")
            for call, token in zip(run.call_args_list, ["first", "second"]):
                self.assertEqual(call.kwargs["env"]["GH_TOKEN"], token)
                self.assertNotIn("GITHUB_TOKEN", call.kwargs["env"])
                self.assertNotIn(token, call.args[0])
            self.assertEqual(run.call_args.args[0][-2:], ["--repo", bot.REPO])

    def test_missing_bot_never_calls_gh(self):
        with tempfile.TemporaryDirectory() as root, \
                patch.dict(os.environ, {"PACKINGPROOF_GITHUB_RELEASE_BOT_DIR": root,
                                        "GH_TOKEN": "personal"}), \
                patch.object(subprocess, "run") as run:
            with self.assertRaises(FileNotFoundError):
                bot.run(["check"])
            run.assert_not_called()

    def test_mobile_repository_scope_and_permission_required(self):
        with tempfile.TemporaryDirectory() as root, \
                patch.dict(os.environ, {"PACKINGPROOF_GITHUB_RELEASE_BOT_DIR": root}), \
                patch.object(bot.shutil, "which", return_value=bot.sys.executable), \
                patch.object(subprocess, "run") as sign, \
                patch.object(bot.urllib.request, "urlopen") as post:
            (Path(root) / "app.json").write_text('{"app_id":1,"installation_id":2}')
            (Path(root) / "private-key.pem").touch()
            sign.return_value.stdout = b"signature"
            post.return_value.__enter__.return_value.read.return_value = (
                b'{"token":"test","permissions":{"contents":"read"}}')
            with self.assertRaises(RuntimeError):
                bot.installation_token()
            self.assertEqual(json.loads(post.call_args.args[0].data), {
                "repositories": ["PackingProof-Mobile"], "permissions": {"contents": "write"}})

    def test_push_defaults_to_dry_run_and_rejects_source_history(self):
        commit = "1" * 40
        tag = "v0.0.1+1"
        with patch.object(subprocess, "check_output", side_effect=[
            commit, "false", commit, "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
            commit, "false", commit, "2" * 40,
        ]):
            args = bot.rc_push_args(tag, False)
            self.assertIn("--dry-run", args)
            self.assertEqual(args[-2:], [commit + ":refs/heads/release/rc",
                                         commit + ":refs/tags/" + tag])
            with self.assertRaises(RuntimeError):
                bot.rc_push_args(tag, True)

    def test_source_push_uses_only_version_tag_at_build_commit(self):
        commit = "a" * 40
        tag = "v1.2.3+4"
        with patch.object(subprocess, "check_output", side_effect=[
            commit, "false", "version: 1.2.3+4", commit, "false", "version: 1.2.3+5",
        ]) as git:
            args = bot.source_push_args(tag, False)
            self.assertIn("refs/tags/source-" + tag + "^{commit}", git.call_args_list[0].args[0])
            self.assertIn("--dry-run", args)
            self.assertEqual(args[args.index(bot.REMOTE) + 1:], [commit + ":refs/tags/" + tag])
            with self.assertRaises(RuntimeError):
                bot.source_push_args(tag, True)


if __name__ == "__main__":
    unittest.main()
