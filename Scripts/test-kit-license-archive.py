#!/usr/bin/env python3
"""Exercise the actual archive-content check for both reviewed license eras."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'Scripts/check-kit-license-archive.sh'
NATIVE = '07faf3ae5a20dd6d3c6cf2af4698e2e7e53428ed'
SNAPSHOT = '7c4e52a5ce680edf7212adeb319c461e124d9bcc'
LATEST = '1951fbce7e7502d63e89b4f0ef4404fec0188a58'


class LicenseArchiveTests(unittest.TestCase):
    def check(self, repo, revision, tag=None):
        command = ['bash', str(repo / 'Scripts/check-kit-license-archive.sh'),
                   '--contents-only', revision]
        if tag:
            command.append(tag)
        return subprocess.run(command, text=True, capture_output=True)

    def test_reviewed_frozen_archives(self):
        for revision, tag in ((NATIVE, 'Kit-v0.2.2'), (SNAPSHOT, None),
                              (LATEST, 'Kit-v0.3.1')):
            with self.subTest(revision=revision):
                result = self.check(ROOT, revision, tag)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tampered_license_rejected_in_both_histories(self):
        with tempfile.TemporaryDirectory(prefix='kit-license-test-') as temporary:
            repo = Path(temporary) / 'repo'
            subprocess.run(['git', 'clone', '--shared', '--no-checkout', str(ROOT), str(repo)],
                           check=True, capture_output=True)
            script = repo / 'Scripts/check-kit-license-archive.sh'
            script.parent.mkdir()
            shutil.copyfile(SCRIPT, script)
            shutil.copyfile(SCRIPT.with_name("kit_identity.py"), script.with_name("kit_identity.py"))

            def git(*args, text=None):
                return subprocess.check_output(['git', '-C', str(repo), *args],
                                               input=text, text=True).strip()

            for base in (NATIVE, LATEST):
                with self.subTest(base=base):
                    git('read-tree', base)
                    original = git('show', f'{base}:LICENSE')
                    modified = git('hash-object', '-w', '--stdin', text=original + '\nTampered.\n')
                    git('update-index', '--cacheinfo', '100644', modified, 'LICENSE')
                    tree = git('write-tree')
                    fixture = git('-c', 'user.name=License Fixture', '-c', 'user.email=fixture@example.invalid',
                                  'commit-tree', tree, '-p', base, text='Test fixture: changed license\n')
                    result = self.check(repo, fixture)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Unexpected license content: LICENSE', result.stderr)

    def test_renamed_frozen_archive_and_renamed_resource_tamper(self):
        with tempfile.TemporaryDirectory(prefix='clipglance-license-test-') as temporary:
            repo = Path(temporary) / 'repo'
            subprocess.run(['git', 'clone', '--shared', '--no-checkout', str(ROOT), str(repo)],
                           check=True, capture_output=True)
            def git(*args, text=None):
                return subprocess.check_output(['git', '-C', str(repo), *args], input=text, text=True).strip()
            git('read-tree', LATEST)
            git('checkout-index', '-a')
            (repo / 'Sources/NextFramePlayerKit').rename(repo / 'Sources/ClipGlanceKit')
            package = repo / 'Package.swift'
            package.write_text(package.read_text().replace('name: "NextFramePlayer"', 'name: "ClipGlance"', 1)
                               .replace('NextFramePlayerKit', 'ClipGlanceKit'))
            git('add', 'Package.swift', 'Sources')
            fixture = git('-c', 'user.name=License Fixture', '-c', 'user.email=fixture@example.invalid',
                          'commit-tree', git('write-tree'), '-p', LATEST, text='Test fixture: new Kit identity\n')
            script = repo / 'Scripts/check-kit-license-archive.sh'
            shutil.copyfile(SCRIPT, script)
            shutil.copyfile(SCRIPT.with_name('kit_identity.py'), script.with_name('kit_identity.py'))
            result = self.check(repo, fixture)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('Sources/ClipGlanceKit/Resources/Tabler/LICENSE.txt', result.stdout)
            license_path = 'Sources/ClipGlanceKit/Resources/Tabler/LICENSE.txt'
            (repo / license_path).write_text('Tampered renamed resource license\n')
            git('add', license_path)
            altered = git('-c', 'user.name=License Fixture', '-c', 'user.email=fixture@example.invalid',
                          'commit-tree', git('write-tree'), '-p', fixture, text='Test fixture: changed renamed resource\n')
            result = self.check(repo, altered)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(f'Unexpected license content: {license_path}', result.stderr)

    def test_wrong_tag_is_rejected(self):
        result = self.check(ROOT, NATIVE, 'Kit-v0.3.1')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Tag does not point', result.stderr)


if __name__ == '__main__':
    unittest.main()
