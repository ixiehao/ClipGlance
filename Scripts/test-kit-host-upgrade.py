#!/usr/bin/env python3
"""Regression tests for Kit version resolution, source pinning and lock writes."""
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().with_name("kit-host-upgrade.sh")


class UpgradeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="kit upgrade '")
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name)
        self.kit = self.root / "NextFramePlayer"
        self.host = self.root / "Host"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for repo in (self.kit, self.host):
            repo.mkdir()
            self.git(repo, "init", "-q")
        (self.kit / "Sources/NextFramePlayerKit").mkdir(parents=True)
        (self.kit / "Package.swift").write_text('let package = Package(name: "NextFramePlayer", products: [\n    .library(name: "NextFramePlayerKit", targets: ["NextFramePlayerKit"])\n])\n')
        self.source = self.kit / "Sources/NextFramePlayerKit/content.swift"
        self.source.write_text("frozen")
        self.commit(self.kit, "frozen kit")
        self.target = self.git(self.kit, "rev-parse", "HEAD").strip()
        for tag in ("Kit-v0.1.0", "Kit-0.1.0"):
            self.git(self.kit, "tag", tag, self.target)
        (self.kit / "KitVersion.json").write_text(json.dumps({"version": "0.1.0"}))
        self.commit(self.kit, "later tooling")
        self.control_head = self.git(self.kit, "rev-parse", "HEAD").strip()
        (self.host / "Package.swift").write_text("host package")
        self.commit(self.host, "host")
        self.lock = self.host / "ClipGlanceKit.lock.json"
        # Stand in for SwiftPM manifest evaluation. No toolchain or external
        # dependency is needed to test the script's own control flow.
        swift = self.bin / "swift"
        swift.write_text('''#!/usr/bin/env python3
import json, os, pathlib
root = os.environ.get("HOST_CLIPGLANCE_PATH") or os.environ.get("HOST_NEXTFRAMEPLAYER_PATH")
product = "ClipGlanceKit" if os.environ.get("HOST_CLIPGLANCE_PATH") else "NextFramePlayerKit"
if root:
    name = pathlib.Path(root).name
    print(json.dumps({"dependencies":[{"fileSystem":[{"path":root,"identity":name.lower()}]}],
     "targets":[{"dependencies":[{"product":[product,name,None,None]}]}]}))
else:
    print(json.dumps({"dependencies":[],"targets":[]}))
''')
        swift.chmod(0o755)
        self.environment = os.environ.copy()
        self.environment.pop("HOST_NEXTFRAMEPLAYER_PATH", None)
        self.environment.pop("HOST_CLIPGLANCE_PATH", None)
        self.environment["PATH"] = str(self.bin) + os.pathsep + self.environment["PATH"]
        self.environment["CLANG_MODULE_CACHE_PATH"] = str(self.root / "module-cache")
        self.environment["SWIFTPM_MODULECACHE_OVERRIDE"] = str(self.root / "module-cache")

    def git(self, repo, *args):
        return subprocess.check_output(["git", "-C", str(repo), *args], text=True, stderr=subprocess.STDOUT)

    def commit(self, repo, message):
        self.git(repo, "add", ".")
        self.git(repo, "-c", "user.name=Kit test", "-c", "user.email=kit-test@example.invalid", "commit", "-qm", message)

    def run_upgrade(self, *args, env="HOST_NEXTFRAMEPLAYER_PATH"):
        return subprocess.run(["bash", str(SCRIPT), "--host", str(self.host), "--kit", str(self.kit),
                               "--env", env, *args], env=self.environment, text=True, capture_output=True)

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_all_version_spellings_and_commit_use_canonical_version(self):
        for target in ("0.1.0", "v0.1.0", "Kit-v0.1.0", "Kit-0.1.0", self.target):
            with self.subTest(target=target):
                result = self.run_upgrade("--to", target, "--skip-test")
                self.assert_success(result)
                self.assertIn("Kit 0.1.0", result.stdout)
                self.assertIn(self.target, result.stdout)
        self.assertFalse(self.lock.exists())
        self.assertEqual(self.git(self.kit, "rev-parse", "HEAD").strip(), self.control_head)

    def test_snapshot_uses_frozen_source_without_switching_checkout(self):
        self.source.write_text("changed after the frozen version")
        result = self.run_upgrade("--to", "0.1.0", "--skip-test")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.lock.exists())
        result = self.run_upgrade("--to", "Kit-v0.1.0", "--checkout", "--write-lock",
                                  "--build-cmd", 'test "$(cat "$HOST_NEXTFRAMEPLAYER_PATH/Sources/NextFramePlayerKit/content.swift")" = frozen',
                                  "--test-cmd", 'test ! -e "$HOST_NEXTFRAMEPLAYER_PATH/KitVersion.json"')
        self.assert_success(result)
        lock = json.loads(self.lock.read_text())
        self.assertEqual(lock["kitVersion"], "0.1.0")
        self.assertEqual(lock["kitCommit"], self.target)
        self.assertEqual(lock["kitTag"], "Kit-v0.1.0")
        self.assertEqual(self.git(self.kit, "rev-parse", "HEAD").strip(), self.control_head)
        self.assertEqual(self.source.read_text(), "changed after the frozen version")

    def test_native_snapshot_default_and_upgrade_cannot_downgrade(self):
        self.source.write_text("newer native snapshot")
        self.commit(self.kit, "untagged native snapshot")
        snapshot = self.git(self.kit, "rev-parse", "HEAD").strip()
        self.git(self.host, "remote", "add", "origin", "https://github.com/example/NativeHost.git")
        locked = {"kitVersion": "unversioned", "kitCommit": snapshot, "updateChannel": "native"}
        self.lock.write_text(json.dumps(locked))
        self.commit(self.host, "record native snapshot")
        manifest = {"version": "0.1.0", "nativeBaseline": {"version": "0.1.0", "tag": "Kit-v0.1.0", "baselineCommit": self.target},
                    "integratedHosts": [locked | {"repository": "example/NativeHost"}]}
        (self.kit / "KitVersion.json").write_text(json.dumps(manifest))
        self.commit(self.kit, "register snapshot")
        result = self.run_upgrade("--checkout", "--skip-test")
        self.assert_success(result)
        self.assertIn(f"Kit unversioned ({snapshot})", result.stdout)
        result = self.run_upgrade("--to", "0.1.0", "--force", "--checkout", "--skip-test")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("禁止降级", result.stderr)
        self.source.write_text("approved native successor")
        self.commit(self.kit, "new native release")
        successor = self.git(self.kit, "rev-parse", "HEAD").strip()
        self.git(self.kit, "tag", "Kit-v0.1.1", successor)
        manifest["nativeBaseline"] = {"version": "0.1.1", "tag": "Kit-v0.1.1", "baselineCommit": successor}
        (self.kit / "KitVersion.json").write_text(json.dumps(manifest))
        result = self.run_upgrade("--force", "--checkout", "--skip-test")
        self.assert_success(result)
        self.assertIn("Kit 0.1.1", result.stdout)

    def test_native_channel_blocks_full_kit_even_with_force(self):
        (self.kit / "CompatibilityRuntime").mkdir()
        (self.kit / "CompatibilityRuntime" / "fixture.txt").write_text("compatibility fixture")
        self.commit(self.kit, "full kit")
        full = self.git(self.kit, "rev-parse", "HEAD").strip()
        self.git(self.kit, "tag", "Kit-v0.3.1", full)
        (self.kit / "KitVersion.json").write_text(json.dumps({
            "version": "0.3.1", "baselineCommit": full, "tag": "Kit-v0.3.1",
            "nativeBaseline": {"version": "0.1.0", "baselineCommit": self.target, "tag": "Kit-v0.1.0"},
        }))
        self.commit(self.kit, "select native channel")
        self.lock.write_text(json.dumps({"kitVersion": "0.1.0", "kitCommit": self.target, "updateChannel": "native"}))
        original = self.lock.read_bytes()
        result = self.run_upgrade("--checkout", "--skip-test")
        self.assert_success(result)
        self.assertIn(self.target, result.stdout)
        for target in ("0.3.1", full):
            result = self.run_upgrade("--to", target, "--force", "--checkout", "--skip-test")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("--force", result.stderr)
            self.assertEqual(self.lock.read_bytes(), original)
        self.commit(self.host, "record native channel")
        self.assert_success(self.run_upgrade("--checkout", "--write-lock", "--build-cmd", "true", "--test-cmd", "true"))
        self.assertEqual(json.loads(self.lock.read_text())["updateChannel"], "native")
        # Even a mistaken native-baseline declaration cannot select a tree
        # containing the compatibility runtime.
        (self.kit / "KitVersion.json").write_text(json.dumps({"version": "0.3.1", "nativeBaseline": {"version": "0.3.1", "baselineCommit": full, "tag": "Kit-v0.3.1"}}))
        result = self.run_upgrade("--checkout", "--force", "--skip-test")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("兼容引擎", result.stderr)

    def test_legacy_existing_lock_and_dual_lock_conflict(self):
        legacy = self.host / "NextFramePlayerKit.lock.json"
        legacy.write_text(json.dumps({"kitVersion": "0.1.0", "kitCommit": self.target}))
        self.commit(self.host, "legacy host lock")
        result = self.run_upgrade("--to", "0.1.0", "--write-lock", "--build-cmd", "true", "--test-cmd", "true")
        self.assert_success(result)
        self.assertFalse(self.lock.exists())
        old = legacy.read_bytes()
        self.lock.write_bytes(old)
        result = self.run_upgrade("--to", "0.1.0", "--skip-test")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("both ClipGlanceKit.lock.json and NextFramePlayerKit.lock.json", result.stderr)
        self.assertEqual(legacy.read_bytes(), old)
        self.assertEqual(self.lock.read_bytes(), old)

    def test_renamed_frozen_product_and_wrong_legacy_switch(self):
        (self.kit / "Sources/NextFramePlayerKit").rename(self.kit / "Sources/ClipGlanceKit")
        (self.kit / "Package.swift").write_text('let package = Package(name: "ClipGlance", products: [\n    .library(name: "ClipGlanceKit", targets: ["ClipGlanceKit"])\n])\n')
        self.commit(self.kit, "renamed kit")
        self.git(self.kit, "tag", "Kit-v1.0.0")
        args = ("--to", "1.0.0", "--checkout", "--write-lock", "--build-cmd", "true", "--test-cmd", "true")
        failure = self.run_upgrade(*args)
        self.assertNotEqual(failure.returncode, 0)
        self.assertFalse(self.lock.exists())
        self.assert_success(self.run_upgrade(*args, env="HOST_CLIPGLANCE_PATH"))
        self.assertEqual(json.loads(self.lock.read_text())["kitVersion"], "1.0.0")

    def test_wrong_switch_and_failed_build_cannot_write_lock(self):
        bad_switch = self.run_upgrade("--to", "0.1.0", "--write-lock", "--build-cmd", "true", "--test-cmd", "true", env="WRONG_SWITCH")
        self.assertNotEqual(bad_switch.returncode, 0)
        self.assertFalse(self.lock.exists())
        result = self.run_upgrade("--to", "0.1.0", "--write-lock", "--build-cmd", "exit 7", "--test-cmd", "touch test-ran")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.host / "test-ran").exists())
        self.assertFalse(self.lock.exists())
        self.assertNotEqual(self.run_upgrade("--skip-test", "--write-lock").returncode, 0)

    def test_failed_regression_preserves_previous_lock(self):
        original = '{"kitVersion":"0.0.9","kitCommit":"previous"}\n'
        self.lock.write_text(original)
        self.assertNotEqual(self.run_upgrade("--to", "0.1.0", "--skip-test").returncode, 0)
        result = self.run_upgrade("--to", "0.1.0", "--force", "--write-lock", "--build-cmd", "true", "--test-cmd", "exit 8")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.lock.read_text(), original)

    def test_lock_only_commit_is_idempotent_and_dirty_source_cannot_be_attested(self):
        args = ("--to", "0.1.0", "--write-lock", "--build-cmd", "true", "--test-cmd", "true")
        self.assert_success(self.run_upgrade(*args))
        original = self.lock.read_text()
        self.commit(self.host, "record verified kit lock")
        self.assert_success(self.run_upgrade(*args))
        self.assertEqual(self.lock.read_text(), original)
        (self.host / "Package.swift").write_text("uncommitted host input")
        self.assertNotEqual(self.run_upgrade(*args).returncode, 0)
        self.assertEqual(self.lock.read_text(), original)


if __name__ == "__main__":
    unittest.main()
