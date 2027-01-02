#!/usr/bin/env python3
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent


class ReminderTests(unittest.TestCase):
    def test_versions_and_invalid_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = {"kit": "NextFramePlayerKit", "version": "0.2.2", "tag": "Kit-v0.2.2", "baselineCommit": "a" * 40}
            (root / "manifest").write_text(json.dumps(manifest))
            lock = {"kitVersion": "0.2.1", "kitCommit": "b" * 40}
            for update, expected in [({}, "outdated"), ({"kitVersion": "0.2.2"}, "mismatch"),
                                     ({"kitVersion": "0.2.2", "kitCommit": "a" * 40}, "current"),
                                     ({"kitVersion": "0.3.0"}, "ahead")]:
                (root / "lock").write_text(json.dumps(lock | update))
                result = subprocess.check_output(["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(root / "manifest"), "--lock", str(root / "lock")])
                self.assertEqual(json.loads(result)["status"], expected)
            (root / "lock").write_text('{}')
            result = subprocess.run(["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(root / "manifest"), "--lock", str(root / "lock")], capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_renamed_catalog_and_dual_lock_conflict(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = {"kit": "ClipGlanceKit", "version": "1.0.0", "tag": "Kit-v1.0.0", "baselineCommit": "a" * 40}
            manifest_path = root / "manifest"
            manifest_path.write_text(json.dumps(manifest))
            old = root / "NextFramePlayerKit.lock.json"
            new = root / "ClipGlanceKit.lock.json"
            old.write_text(json.dumps({"kitVersion": "0.3.1", "kitCommit": "b" * 40}))
            command = ["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(manifest_path), "--lock", str(root)]
            self.assertEqual(json.loads(subprocess.check_output(command))["status"], "outdated")
            old.rename(new)
            self.assertEqual(json.loads(subprocess.check_output(command))["status"], "outdated")
            old.write_text(new.read_text())
            result = subprocess.run(command, capture_output=True)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            old.unlink()
            manifest_path.write_text(json.dumps(manifest | {"kit": "NextFramePlayerKit"}))
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 2)

    def test_lock_tag_must_agree_with_version_and_published_commit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = {"kit": "NextFramePlayerKit", "version": "0.3.1", "tag": "Kit-v0.3.1",
                        "baselineCommit": "b" * 40,
                        "nativeBaseline": {"version": "0.2.2", "tag": "Kit-v0.2.2", "baselineCommit": "a" * 40}}
            (root / "manifest").write_text(json.dumps(manifest))
            lock = {"kitVersion": "0.2.2", "kitCommit": "a" * 40, "updateChannel": "native"}
            command = ["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(root / "manifest"), "--lock", str(root / "lock")]
            for update in ({}, {"kitTag": "Kit-v0.2.2"}, {"kitTag": "Kit-0.2.2"}):
                (root / "lock").write_text(json.dumps(lock | update))
                self.assertEqual(json.loads(subprocess.check_output(command))["status"], "current")
            for update in ({"kitTag": "Kit-v0.3.1"}, {"kitTag": "bad-tag"},
                           {"kitTag": None}, {"kitTag": "Kit-v0.2.2", "kitCommit": "c" * 40}):
                with self.subTest(update=update):
                    (root / "lock").write_text(json.dumps(lock | update))
                    result = subprocess.run(command, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)

    def test_repository_verifies_historical_tag_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            lock_path = Path(tmp) / "lock"
            repo = ROOT.parent
            tag = "Kit-v0.2.1"
            historical = subprocess.check_output(["git", "-C", str(repo), "rev-parse", f"{tag}^{{commit}}"], text=True).strip()
            lock = {"kitVersion": "0.2.1", "kitCommit": historical, "kitTag": tag}
            command = ["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(repo / "KitVersion.json"), "--lock", str(lock_path)]
            lock_path.write_text(json.dumps(lock))
            self.assertEqual(json.loads(subprocess.check_output(command))["status"], "outdated")
            lock_path.write_text(json.dumps(lock | {"kitCommit": "d" * 40}))
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("tag does not identify", result.stderr)

    def test_native_channel_ignores_global_compatibility_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = {
                "kit": "NextFramePlayerKit", "version": "0.3.1", "tag": "Kit-v0.3.1",
                "baselineCommit": "b" * 40,
                "nativeBaseline": {"version": "0.2.2", "tag": "Kit-v0.2.2", "baselineCommit": "a" * 40},
                "integratedHosts": [{"repository": "example/NativeHost", "updateChannel": "native"}],
            }
            lock = {"kitVersion": "0.2.2", "kitCommit": "a" * 40}
            (root / "manifest").write_text(json.dumps(manifest))
            command = ["python3", "-B", str(ROOT / "check-kit-host-update.py"), "--manifest", str(root / "manifest"), "--lock", str(root / "lock")]
            for saved, repository, status, channel, target in [
                (lock, "example/NativeHost", "current", "native", "0.2.2"),
                (lock | {"updateChannel": "native"}, None, "current", "native", "0.2.2"),
                (lock, "example/OtherHost", "outdated", "latest", "0.3.1"),
                ({"kitVersion": "0.2.1", "kitCommit": "c" * 40, "updateChannel": "native"}, None, "outdated", "native", "0.2.2"),
                ({"kitVersion": "0.3.1", "kitCommit": "b" * 40}, "example/NativeHost", "channel-mismatch", "native", "0.2.2"),
                (lock | {"kitCommit": "c" * 40, "updateChannel": "native"}, None, "channel-mismatch", "native", "0.2.2"),
            ]:
                with self.subTest(saved=saved, repository=repository):
                    (root / "lock").write_text(json.dumps(saved))
                    args = command + (["--repository", repository] if repository else [])
                    result = json.loads(subprocess.check_output(args))
                    self.assertEqual((result["status"], result["channel"], result["latest"]), (status, channel, target))
                    self.assertEqual(result["tag"], f"Kit-v{target}")
            (root / "lock").write_text(json.dumps(lock | {"updateChannel": "latest"}))
            result = subprocess.run(command + ["--repository", "example/NativeHost"], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            del manifest["nativeBaseline"]
            (root / "manifest").write_text(json.dumps(manifest))
            (root / "lock").write_text(json.dumps(lock | {"updateChannel": "native"}))
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)

    def test_native_current_has_no_issue_and_channel_mismatch_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            gh = root / "gh"
            gh.write_text('#!/bin/sh\necho called >> "$MOCK_LOG"\nexit 1\n')
            gh.chmod(0o755)
            log = root / "log"
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", GITHUB_REPOSITORY="example/host", MOCK_LOG=str(log))
            command = ["python3", "-B", str(ROOT / "notify-kit-host-update.py")]
            data = {"current":"0.2.2", "latest":"0.2.2", "channel":"native", "status":"current"}
            result = subprocess.run(command, input=json.dumps(data), text=True, env=env, capture_output=True)
            self.assertEqual(result.returncode, 0)
            result = subprocess.run(command, input=json.dumps(data | {"current":"unversioned", "status":"native-snapshot"}), text=True, env=env, capture_output=True)
            self.assertEqual(result.returncode, 0)
            result = subprocess.run(command, input=json.dumps(data | {"current":"0.3.1", "status":"channel-mismatch"}), text=True, env=env, capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(log.exists(), "A native channel mismatch must not create an upgrade issue")

    def test_notification_deduplication(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            gh = root / "gh"
            gh.write_text('#!/bin/sh\nif [ "$2" = list ]; then cat "$MOCK_ISSUES"; else echo created; echo create >> "$MOCK_LOG"; fi\n')
            gh.chmod(0o755)
            issues, log = root / "issues", root / "log"
            data = {"status": "outdated", "current": "0.2.1", "latest": "0.2.2", "current_commit": "b" * 40, "latest_commit": "a" * 40, "tag": "Kit-v0.2.2"}
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", GITHUB_REPOSITORY="example/host", MOCK_ISSUES=str(issues), MOCK_LOG=str(log))
            for existing in [[], [{"title": "NextFramePlayerKit update available: 0.2.2", "url": "https://example.test/1", "state": "OPEN"}]]:
                issues.write_text(json.dumps(existing))
                subprocess.run(["python3", "-B", str(ROOT / "notify-kit-host-update.py")], input=json.dumps(data), text=True, env=env, check=True, capture_output=True)
            self.assertEqual(log.read_text().splitlines(), ["create"])
            renamed = data | {"latest": "1.0.0", "tag": "Kit-v1.0.0"}
            issues.write_text(json.dumps([{"title": "ClipGlanceKit update available: 1.0.0", "url": "https://example.test/2", "state": "OPEN"}]))
            subprocess.run(["python3", "-B", str(ROOT / "notify-kit-host-update.py")], input=json.dumps(renamed), text=True, env=env, check=True, capture_output=True)
            self.assertEqual(log.read_text().splitlines(), ["create"])


if __name__ == "__main__":
    unittest.main()
