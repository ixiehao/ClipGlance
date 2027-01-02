#!/usr/bin/env python3
"""Exercise actual Git tags and release manifest transitions in a temporary repo."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent


class ReleaseBaselineTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='kit-release-baselines-')
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name)
        self.git('init', '-q')
        self.git('config', 'user.name', 'Fixture')
        self.git('config', 'user.email', 'fixture@example.invalid')
        self.write_package('NextFramePlayerKit', 'synthetic native fixture')
        self.native = self.freeze('0.2.2')
        (self.repo / 'CompatibilityRuntime').mkdir()
        (self.repo / 'CompatibilityRuntime' / 'README.md').write_text('compatibility engine fixture')
        self.full = self.freeze('0.3.1')
        self.host = {'host': 'ClipArray', 'repository': 'ixiehao/ClipArray', 'updateChannel': 'native',
                     'kitVersion': '0.2.2', 'kitTag': 'Kit-v0.2.2', 'kitCommit': self.native['baselineCommit']}
        self.manifest = {'kit': 'NextFramePlayerKit', **self.full, 'nativeBaseline': self.native,
                         'integratedHosts': [self.host, {'host': 'Other', 'kitCommit': self.full['baselineCommit']}]}
        self.write_manifest(self.manifest)
        self.git('add', 'KitVersion.json')
        self.git('commit', '-qm', 'previous published manifest')
        self.previous = self.git('rev-parse', 'HEAD')
        self.write_package('NextFramePlayerKit', 'synthetic full update')
        self.next_full = self.freeze('0.3.2')
        self.git('switch', '--detach', self.native['baselineCommit'])
        self.write_package('NextFramePlayerKit', 'synthetic untagged native snapshot')
        self.git('add', 'Package.swift')
        self.git('commit', '-qm', 'native snapshot')
        self.snapshot = self.git('rev-parse', 'HEAD')
        self.write_package('NextFramePlayerKit', 'synthetic newer native fixture')
        self.next_native = self.freeze('0.2.3')
        self.git('switch', '-')

    def write_package(self, product, reason):
        (self.repo / 'Package.swift').write_text(f'// {reason}\nlet package = Package(name: "{product.removesuffix("Kit")}", products: [\n'
                                                f'    .library(name: "{product}", targets: ["{product}"])\n])\n')
        (self.repo / 'Sources' / product).mkdir(parents=True, exist_ok=True)
        (self.repo / 'Sources' / product / 'Fixture.swift').write_text('// actual source directory fixture\n')

    def git(self, *args):
        return subprocess.check_output(['git', '-C', str(self.repo), *args], text=True,
                                       stderr=subprocess.PIPE).strip()

    def freeze(self, release):
        self.git('add', '.')
        self.git('commit', '-qm', f'freeze {release}')
        tag = f'Kit-v{release}'
        self.git('tag', '-am', f'fixture {release}', tag)
        return {'version': release, 'tag': tag, 'baselineCommit': self.git('rev-parse', 'HEAD')}

    def write_manifest(self, manifest):
        (self.repo / 'KitVersion.json').write_text(json.dumps(manifest))

    def run_check(self, manifest, *, expected=None):
        self.write_manifest(manifest)
        result = subprocess.run([sys.executable, '-B', str(SCRIPTS / 'check-kit-release-baselines.py'),
                                 '--repo', str(self.repo), '--previous-ref', self.previous], text=True, capture_output=True)
        if expected is None:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(expected, result.stderr)
        return result

    def test_full_release_keeps_native_baseline_and_reminder(self):
        candidate = self.manifest | self.next_full
        self.assertIn('global 0.3.2; native 0.2.2', self.run_check(candidate).stdout)
        lock = self.repo / 'host-lock.json'
        lock.write_text(json.dumps(self.host))
        status = subprocess.check_output([sys.executable, '-B', str(SCRIPTS / 'check-kit-host-update.py'),
                                         '--manifest', str(self.repo / 'KitVersion.json'), '--lock', str(lock),
                                         '--repository', 'ixiehao/ClipArray'], text=True)
        result = json.loads(status)
        self.assertEqual((result['status'], result['channel'], result['latest'], result['catalog_latest']),
                         ('current', 'native', '0.2.2', '0.3.2'))

    def test_full_release_cannot_promote_even_a_valid_native_target(self):
        self.run_check(self.manifest | self.next_full | {'nativeBaseline': self.next_native},
                       expected='global Kit release must preserve')
        self.run_check(self.manifest | self.next_full | {'nativeBaseline': self.next_full},
                       expected='global Kit release must preserve')

    def test_missing_native_baseline_and_reclassified_host_fail(self):
        candidate = copy.deepcopy(self.manifest | self.next_full)
        del candidate['nativeBaseline']
        self.run_check(candidate, expected='nativeBaseline')
        candidate = copy.deepcopy(self.manifest | self.next_full)
        candidate['integratedHosts'][0]['updateChannel'] = 'latest'
        self.run_check(candidate, expected='registered native host was removed or switched')
        candidate = copy.deepcopy(self.manifest | self.next_full)
        candidate['integratedHosts'].insert(0, self.host | {'updateChannel': 'latest'})
        self.run_check(candidate, expected='duplicate host repository')
        candidate = copy.deepcopy(self.manifest | self.next_full)
        candidate['integratedHosts'][0]['kitCommit'] = self.next_full['baselineCommit']
        self.run_check(candidate, expected='global Kit release must preserve')

    def test_native_only_promotion_requires_a_native_tree(self):
        self.assertIn('global 0.3.1; native 0.2.3',
                      self.run_check(self.manifest | {'nativeBaseline': self.next_native}).stdout)
        self.run_check(self.manifest | {'nativeBaseline': self.next_full}, expected='contains compatibility engine paths')
        self.run_check(self.manifest | {'nativeBaseline': self.full, 'optionalCompatibility': {'backend': 'libmpv'}},
                       expected='cannot share the compatibility-enabled global commit')

    def test_frozen_tag_identity_and_native_downgrade_fail(self):
        wrong = self.next_native | {'baselineCommit': self.next_full['baselineCommit']}
        self.run_check(self.manifest | {'nativeBaseline': wrong}, expected='points to')
        lower = self.native | {'version': '0.2.1', 'tag': 'Kit-v0.2.1'}
        self.run_check(self.manifest | {'nativeBaseline': lower}, expected='new, higher version')
        missing = self.next_full | {'version': '0.3.3', 'tag': 'Kit-v0.3.3'}
        self.run_check(self.manifest | missing, expected='Kit release baseline check failed')

    def test_native_host_cannot_register_compatibility_kit_separately(self):
        candidate = copy.deepcopy(self.manifest)
        candidate['integratedHosts'][0].update(kitVersion='0.3.1', kitTag='Kit-v0.3.1',
                                               kitCommit=self.full['baselineCommit'])
        self.run_check(candidate, expected='contains compatibility engine paths')

    def test_native_snapshot_registration_and_future_reminder(self):
        candidate = copy.deepcopy(self.manifest)
        host = {'host': 'SnapshotHost', 'repository': 'ixiehao/SnapshotHost', 'updateChannel': 'native',
                'kitVersion': 'unversioned', 'kitCommit': self.snapshot}
        candidate['integratedHosts'].append(host)
        self.run_check(candidate)
        self.git('add', 'KitVersion.json')
        self.git('commit', '-qm', 'register verified snapshot')
        self.previous = self.git('rev-parse', 'HEAD')
        lock = self.repo / 'host-lock.json'
        lock.write_text(json.dumps(host))
        command = [sys.executable, '-B', str(SCRIPTS / 'check-kit-host-update.py'),
                   '--manifest', str(self.repo / 'KitVersion.json'), '--lock', str(lock),
                   '--repository', 'ixiehao/SnapshotHost']
        for manifest, status, target in (
            (candidate, 'native-snapshot', '0.2.2'),
            (candidate | self.next_full, 'native-snapshot', '0.2.2'),
            (candidate | {'nativeBaseline': self.next_native}, 'outdated', '0.2.3'),
        ):
            self.run_check(manifest)
            result = json.loads(subprocess.check_output(command, text=True))
            self.assertEqual((result['status'], result['channel'], result['latest']), (status, 'native', target))
        lock.write_text(json.dumps(host | {'kitCommit': self.next_native['baselineCommit']}))
        self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)
        candidate['integratedHosts'][-1]['kitCommit'] = self.full['baselineCommit']
        self.run_check(candidate, expected='contains compatibility engine paths')

    def test_renamed_native_and_global_are_independent(self):
        self.git('switch', '--detach', self.next_native['baselineCommit'])
        (self.repo / 'Sources/NextFramePlayerKit').rename(self.repo / 'Sources/ClipGlanceKit')
        self.write_package('ClipGlanceKit', 'native renamed product')
        renamed_native = self.freeze('1.0.0')
        # Native 1.x may precede the global 1.x release.
        self.run_check(self.manifest | {'nativeBaseline': renamed_native})
        candidate = self.manifest | {'nativeBaseline': renamed_native | {'kit': 'NextFramePlayerKit'}}
        self.run_check(candidate, expected='Kit product does not match version')
        (self.repo / 'KitVersion.json').unlink(missing_ok=True)
        self.git('switch', '--discard-changes', '--detach', self.next_full['baselineCommit'])
        (self.repo / 'Sources/NextFramePlayerKit').rename(self.repo / 'Sources/ClipGlanceKit')
        self.write_package('ClipGlanceKit', 'global renamed product')
        renamed_full = self.freeze('1.1.0')
        self.run_check(self.manifest | renamed_full | {'kit': 'ClipGlanceKit'})
        self.run_check(self.manifest | renamed_full, expected='invalid Kit identity')
        self.run_check(self.manifest | renamed_full | {'kit': 'ClipGlanceKit', 'nativeBaseline': renamed_native},
                       expected='global Kit release must preserve')
        # A version declaration and catalog identity alone cannot attest an old product.
        self.git('switch', '--discard-changes', '--detach', self.next_full['baselineCommit'])
        self.write_package('NextFramePlayerKit', 'wrong product at renamed version')
        wrong = self.freeze('1.2.0')
        self.run_check(self.manifest | wrong | {'kit': 'ClipGlanceKit'}, expected='Kit product inconsistent')

    def test_other_host_registration_can_change_with_full_release(self):
        candidate = copy.deepcopy(self.manifest | self.next_full)
        candidate['integratedHosts'][1]['kitCommit'] = self.next_full['baselineCommit']
        self.run_check(candidate)


if __name__ == '__main__':
    unittest.main()
