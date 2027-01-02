#!/usr/bin/env python3
"""Exercise the QA entry point with synthetic child-command responses."""
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('verify.py')
SPEC = importlib.util.spec_from_file_location('verify', SCRIPT)
verify = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verify)


class VerifyTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='nfp verify ')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.scripts = self.root / 'Scripts'
        self.scripts.mkdir()
        shutil.copyfile(SCRIPT, self.scripts / SCRIPT.name)
        for name in ('make-fixtures.sh', 'make-audio-fixture.sh', 'make-build14-fixtures.sh'):
            (self.scripts / name).write_text('exit 0\n')
        files = {verify.MEDIA / name for name in verify.MATRIX_FILES}
        files.update(path for path in verify.FIXTURE_ENV.values() if path != verify.EXTRA)
        files.update(verify.EXTRA / name for name in verify.EXTRA_FILES)
        for file in files:
            target = self.root / file
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('synthetic test placeholder')
        tools = self.root / 'bin'
        tools.mkdir()
        self.swift = tools / 'swift'
        self.swift.write_text('#!/bin/bash\n[[ "$NEXTFRAMEPLAYER_TEST_VIDEO" == "$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" ]] || exit 9\n'
                              '[[ "$NFP14_EXTRA_FIXTURES" == "$PWD/.build/build14-fixtures" ]] || exit 9\n'
                              'echo "Executed 42 tests, with 0 failures"\n')
        self.swift.chmod(0o755)
        self.matrix = self.scripts / 'check-compatibility.sh'
        self.matrix.write_text('[[ "$1" == --fixtures && "$3" == --out ]] || exit 2\n'
                               'for file in "$2"/*.mp4; do\n'
                               'printf "| \\`%s\\` | test | ✅ 通过 |\\n" "$(basename "$file")"\n'
                               'done > "$4"\n')
        self.probe = self.scripts / 'probe-range-loop.sh'
        self.probe.write_text('\n'.join(f'echo "RANGE_PROBE|{name}|test"' for name in sorted(verify.PROBE_SCENARIOS)) + '\n')
        self.env = os.environ | {'PATH': f'{tools}:{os.environ["PATH"]}',
                                 'NEXTFRAMEPLAYER_TEST_VIDEO': '/outside/fixture.mp4',
                                 'NFP14_EXTRA_FIXTURES': '/outside/extra'}
        for key in verify.G1_FILE_ENV + verify.G1_DIR_ENV + verify.G1_URL_ENV + ('NFP_COMPONENT_PUBLIC_DOWNLOAD', 'CLIP_MATRIX_FILES'):
            self.env.pop(key, None)

    def run_qa(self):
        result = subprocess.run([sys.executable, str(self.scripts / SCRIPT.name), 'qa'],
                                cwd=self.root.parent, env=self.env, capture_output=True, text=True)
        reports = sorted((self.root / '.build/qa-results').glob('verify-qa-*/summary.json'))
        self.assertEqual(len(reports), 1, result.stdout + result.stderr)
        summary = json.loads(reports[0].read_text())
        return result.returncode, summary['result'], {row['stage']: row['status'] for row in summary['stages']}

    def test_complete_run_pins_inputs_and_ignores_unexpected_media(self):
        (self.root / verify.MEDIA / 'unrelated.mp4').write_text('not a QA fixture')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (0, 'passed'))
        self.assertEqual(set(stages.values()), {'passed'})
        self.assertEqual(len(stages), 10)

    def add_compatibility_suite(self):
        tests = self.root / 'Tests/NextFramePlayerAppTests'
        tests.mkdir(parents=True)
        (tests / 'G1CompatibilityHandoffTests.swift').touch()

    def add_compatibility_inputs(self):
        self.add_compatibility_suite()
        self.clang = self.root / 'bin/clang'
        self.clang.write_text('#!/bin/bash\nwhile [[ "$1" != -o ]]; do shift; done\nshift\n'
                              'cat > "$1" <<\'HARNESS\'\n#!/bin/bash\n'
                              + '\n'.join(f'echo "{marker}"' for marker in verify.RUNTIME_FAULT_MARKERS)
                              + '\nHARNESS\nchmod +x "$1"\n')
        self.clang.chmod(0o755)
        inputs = self.root / 'local inputs'
        inputs.mkdir()
        runtime = inputs / 'G0Runtime/bin'
        runtime.mkdir(parents=True)
        trusted = runtime / 'trusted-manifest.txt'
        trusted.write_text('synthetic test runtime manifest')
        header = self.root / 'Sources/NextFramePlayerCompatibilityCore/TrustedManifestID.h'
        header.parent.mkdir(parents=True)
        header.write_text(f'#define NFP_TRUSTED_MANIFEST_SHA256 "{hashlib.sha256(trusted.read_bytes()).hexdigest()}"\n')
        self.env['NFP_G1_RUNTIME'] = str(runtime.parent)
        for key in verify.G1_FILE_ENV:
            path = inputs / key
            path.write_text(key)
            self.env[key] = str(path)
        def asset(key):
            file = Path(self.env[key])
            return file.stat().st_size, hashlib.sha256(file.read_bytes()).hexdigest()
        size, digest = asset('NFP_SPLIT_ENGINE_ZIP')
        source_size, source_digest = asset('NFP_COMPONENT_SOURCE_ZIP')
        Path(self.env['NFP_SPLIT_ENGINE_METADATA']).write_text(json.dumps({'bytes': size, 'sha256': digest,
                                                                          'sourceBytes': source_size, 'sourceSHA256': source_digest}))
        self.env.update(NFP_SPLIT_ENGINE_URL='http://localhost:1234/engine.zip',
                        NFP_SPLIT_ENGINE_SLOW_URL='http://localhost:1234/engine.zip?slow=1',
                        NFP_COMPONENT_SOURCE_URL='http://localhost:1234/source.zip')
        matrix = inputs / 'matrix'
        matrix.mkdir()
        self.env['CLIP_MATRIX_FIXTURES'] = str(matrix)
        manifest = {}
        for name in verify.EXTENDED_MATRIX_FILES:
            fixture = matrix / name
            fixture.write_text(name)
            manifest[name] = {'sha256': hashlib.sha256(fixture.read_bytes()).hexdigest(),
                              'ids': [1], 'timestamps': [0], 'timestamp_ticks': [0]}
        (matrix / 'manifest-rational.json').write_text(json.dumps(manifest))

    def mock_compatibility_results(self, markers=None, names=None):
        markers = verify.G1_MARKERS if markers is None else markers
        names = verify.EXTENDED_MATRIX_FILES if names is None else names
        code = self.swift.read_text()
        code += '[ "$NFP_QA_COMPONENT_METADATA" = "$NFP_SPLIT_ENGINE_METADATA" ] || exit 4\n'
        code += 'mkdir -p "$CLIP_MATRIX_OUTPUT"\n'
        rows = json.dumps([{'file': name} for name in names])
        code += f'printf "%s" \'{rows}\' > "$CLIP_MATRIX_OUTPUT/results.json"\n'
        for marker, count in markers.items():
            code += (f'echo {marker}\n') * count
        self.swift.write_text(code)

    def test_compatibility_missing_inputs_blocks_full_qa_before_media(self):
        self.add_compatibility_suite()
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages, {name: 'blocked' for name in ('compatibility-inputs', 'runtime-fault-build', 'runtime-fault-tests', 'swift-tests', 'compatibility', 'range-probe')})

    def test_full_integrated_compatibility_inputs_and_evidence(self):
        self.add_compatibility_inputs()
        self.mock_compatibility_results()
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (0, 'passed'))
        self.assertEqual(stages['compatibility-inputs'], 'passed')
        self.assertEqual(stages['runtime-fault-tests'], 'passed')

    def test_missing_runtime_fault_evidence_fails_full_qa(self):
        self.add_compatibility_inputs()
        self.mock_compatibility_results()
        code = self.clang.read_text().replace(f'echo "{verify.RUNTIME_FAULT_MARKERS[0]}"\n', '')
        self.clang.write_text(code)
        result_code, result, stages = self.run_qa()
        self.assertEqual((result_code, result, stages['runtime-fault-tests']), (1, 'failed', 'failed'))

    def test_tampered_candidate_archive_blocks_qa(self):
        self.add_compatibility_inputs()
        Path(self.env['NFP_SPLIT_ENGINE_ZIP']).write_text('wrong candidate archive')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['compatibility-inputs'], 'blocked')

    def test_tampered_extended_fixture_blocks_qa(self):
        self.add_compatibility_inputs()
        (Path(self.env['CLIP_MATRIX_FIXTURES']) / verify.EXTENDED_MATRIX_FILES[0]).write_text('wrong fixture')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result, stages['compatibility-inputs']), (1, 'failed', 'blocked'))

    def test_unrecognized_runtime_manifest_blocks_qa(self):
        self.add_compatibility_inputs()
        (Path(self.env['NFP_G1_RUNTIME']) / 'bin/trusted-manifest.txt').write_text('other runtime')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result, stages['compatibility-inputs']), (1, 'failed', 'blocked'))

    def test_public_download_is_not_local_qa(self):
        self.add_compatibility_inputs()
        self.env['NFP_COMPONENT_PUBLIC_DOWNLOAD'] = '1'
        code, result, stages = self.run_qa()
        self.assertEqual((code, result, stages['compatibility-inputs']), (1, 'failed', 'blocked'))

    def test_partial_extended_matrix_is_not_full_qa(self):
        self.add_compatibility_inputs()
        self.env['CLIP_MATRIX_FILES'] = verify.EXTENDED_MATRIX_FILES[0]
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['compatibility-inputs'], 'blocked')

    def test_compatibility_cancellation_evidence_cannot_be_skipped(self):
        self.add_compatibility_inputs()
        self.mock_compatibility_results(markers={key: value for key, value in verify.G1_MARKERS.items()
                                                 if key != 'SPLIT_ENGINE_DOWNLOAD_CANCEL_RETRY_OK'})
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['compatibility-inputs'], 'passed')
        self.assertEqual(stages['swift-tests'], 'failed')
        self.assertEqual(stages['compatibility'], 'passed')

    def test_compatibility_matrix_result_must_include_every_fixture(self):
        self.add_compatibility_inputs()
        self.mock_compatibility_results(names=verify.EXTENDED_MATRIX_FILES[:-1])
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['swift-tests'], 'failed')

    def test_missing_fixture_blocks_media_even_if_generator_returns_zero(self):
        (self.root / verify.MEDIA / verify.MATRIX_FILES[3]).unlink()
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['fixture-coverage'], 'failed')
        self.assertTrue(all(stages[name] == 'blocked' for name in ('swift-tests', 'compatibility', 'range-probe')))

    def test_generator_error_blocks_tests_even_with_existing_files(self):
        (self.scripts / 'make-fixtures.sh').write_text('exit 5\n')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['fixtures'], 'failed')
        self.assertEqual(stages['swift-tests'], 'blocked')

    def test_xctest_skips_fail_qa_but_independent_probes_still_run(self):
        self.swift.write_text('#!/bin/bash\necho "Executed 42 tests, with 1 test skipped and 0 failures"\necho "Executed 4 tests, with 0 failures"\n')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['swift-tests'], 'failed')
        self.assertEqual(stages['compatibility'], 'passed')
        self.assertEqual(stages['range-probe'], 'passed')

    def test_missing_matrix_and_probe_rows_cannot_pass(self):
        self.matrix.write_text('echo incomplete > "$4"\n')
        self.probe.write_text('echo "RANGE_PROBE|flash-1x|test"\n')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['compatibility'], 'failed')
        self.assertEqual(stages['range-probe'], 'failed')

    def test_concurrent_qa_is_blocked(self):
        base = self.root / '.build/qa-results'
        base.mkdir()
        with (base / 'verify-qa.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages, {'qa-lock': 'blocked'})

    def test_no_xctest_cases(self):
        self.swift.write_text('#!/bin/bash\necho "Executed 0 tests, with 0 failures"\n')
        code, result, stages = self.run_qa()
        self.assertEqual((code, result), (1, 'failed'))
        self.assertEqual(stages['swift-tests'], 'failed')


if __name__ == '__main__':
    unittest.main()
