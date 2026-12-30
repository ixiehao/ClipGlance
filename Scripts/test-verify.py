#!/usr/bin/env python3
"""Exercise the QA entry point with synthetic child-command responses."""
import fcntl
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
