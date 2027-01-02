#!/usr/bin/env python3
"""Run the existing local maintenance checks and keep per-run evidence."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
MEDIA = Path('.build/qa-fixtures')
EXTRA = Path('.build/build14-fixtures')
MATRIX_FILES = (
    'h264-640x360-30fps-12s.mp4', 'h264-vfr-640x360-8s.mp4',
    'h264-longgop-1280x720-30fps-20s.mp4', 'hevc-1280x720-30fps-8s.mp4',
    'h264-uhd-3840x2160-30fps-4s.mp4', 'h264-portrait-360x640-8s.mp4',
    'h264-rotation90-640x360-8s.mp4', 'h264-filmstrip-quality-320x180-6s.mp4',
    'h264-audio-tracks-640x360-30fps-12s.mp4',
)
FIXTURE_ENV = {
    'NEXTFRAMEPLAYER_TEST_VIDEO': MEDIA / MATRIX_FILES[0],
    'NEXTFRAMEPLAYER_TEST_PORTRAIT': MEDIA / MATRIX_FILES[5],
    'NEXTFRAMEPLAYER_TEST_ROTATED': MEDIA / MATRIX_FILES[6],
    'NEXTFRAMEPLAYER_TEST_AUDIO_VIDEO': MEDIA / MATRIX_FILES[8],
    'NEXTFRAMEPLAYER_TEST_FLASH_VIDEO': Path('.build/seek-fixtures/h264-flash-320x180-120s.mp4'),
    'NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO': Path('.build/subtitle-fixtures/h264-subtitles-640x360-30fps-12s.mp4'),
    'NEXTFRAMEPLAYER_TEST_EXTRA_FIXTURES': EXTRA,
    'NFP14_EXTRA_FIXTURES': EXTRA,
}
EXTRA_FILES = (
    'playlist/01-red.mp4', 'playlist/02-green.mp4', 'playlist/10-blue.mp4',
    'same-name-a/Same Clip.mp4', 'same-name-b/Same Clip.mp4',
    'faults/Unplayable.mp4', 'ab/ab-cfr-longgop.mp4', 'ab/ab-vfr-longgop.mp4',
)
PROBE_SCENARIOS = {'flash-0.5x', 'flash-1x', 'flash-2x', 'longgop-1x', 'longgop-2x', 'vfr-1x'}

# CompatibilityFormatMatrixTests exercises this additional, format-specific set.
EXTENDED_MATRIX_FILES = (
    'mkv-h264-aac.mkv', 'mkv-hevc-eac3.mkv', 'mkv-av1.mkv', 'mkv-vfr.mkv', 'mkv-nonzero.mkv',
    'webm-vp8-vorbis.webm', 'webm-vp9-opus.webm', 'avi-mjpeg.avi', 'avi-h264-mp3.avi',
    'flv-h264-aac.flv', 'flv-h263.flv', 'ts-h264.ts', 'm2ts-h264.m2ts', 'mpg-mpeg2.mpg',
    'ogg-vp8-opus.ogv', 'mp4-hevc-hev1.mp4', 'mp4-av1.mp4', 'mp4-h264.mp4',
)
G1_FILE_ENV = ('NFP_G1_POSITIVE_FIXTURE', 'NFP_G1_INVALID_TIMELINE_FIXTURE', 'NFP_G1_UNIFIED_CLOSE_FIXTURE',
               'NFP_G1_ROTATION_FIXTURE',
               'NFP_SPLIT_ENGINE_ZIP', 'NFP_SPLIT_ENGINE_METADATA', 'NFP_COMPONENT_SOURCE_ZIP')
G1_URL_ENV = ('NFP_SPLIT_ENGINE_URL', 'NFP_SPLIT_ENGINE_SLOW_URL', 'NFP_COMPONENT_SOURCE_URL')
G1_DIR_ENV = ('NFP_G1_RUNTIME', 'CLIP_MATRIX_FIXTURES')
G1_MARKERS = {'G1_NFP_ENTRY_OK': 1, 'UNINDEXED_COMPATIBILITY_PLAYBACK_OK': 1,
              'SPLIT_ENGINE_INSTALL_AND_PLAYBACK_OK': 2, 'SPLIT_ENGINE_DOWNLOAD_CANCEL_RETRY_OK': 1,
              'ONE_CLICK_COMPONENT_ENGINE_AND_SOURCE_CANCEL_RETRY_OFFLINE_OK': 1,
              'G1_UNIFIED_CLOSE_OWNERSHIP_OK': 1, 'G1_ROTATION_GEOMETRY_OK': 1,
              'G1_ROTATION_ZERO_BOUNDS_OK': 1}


def sha256(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def prepare_compatibility_inputs(run):
    """Validate local inputs for the current integrated compatibility XCTest suite."""
    env = run.env
    paths = {}
    problems = []
    for key in G1_FILE_ENV + G1_DIR_ENV:
        value = env.get(key)
        if not value:
            problems.append(f'Missing {key}')
            continue
        path = Path(value).expanduser().resolve()
        if key in G1_DIR_ENV and not path.is_dir():
            problems.append(f'Invalid directory {key}: {path}')
        elif key in G1_FILE_ENV and (not path.is_file() or not path.stat().st_size):
            problems.append(f'Missing or empty file {key}: {path}')
        else:
            paths[key] = path
    for key in G1_URL_ENV:
        value = env.get(key, '')
        try:
            url = urlsplit(value)
            local = url.scheme == 'http' and url.hostname in {'127.0.0.1', '::1', 'localhost'} and not url.username and not url.password
        except ValueError:
            local = False
        if not local:
            problems.append(f'{key} must identify a local HTTP attachment service')
    if env.get('NFP_SPLIT_ENGINE_URL') == env.get('NFP_SPLIT_ENGINE_SLOW_URL'):
        problems.append('The compatibility download cancellation test needs a distinct slow attachment URL')
    if env.get('NFP_COMPONENT_PUBLIC_DOWNLOAD') == '1':
        problems.append('Full local QA does not use public attachment downloads')
    requested = env.get('CLIP_MATRIX_FILES')
    if requested and (len(requested.split(',')) != len(EXTENDED_MATRIX_FILES) or
                      set(requested.split(',')) != set(EXTENDED_MATRIX_FILES)):
        problems.append('Full QA requires all eighteen extended compatibility fixtures')
    if problems:
        return run.record('compatibility-inputs', 'blocked', detail='; '.join(problems))
    try:
        metadata = json.loads(paths['NFP_SPLIT_ENGINE_METADATA'].read_text(encoding='utf-8'))
        for key, size_key, digest_key in (('NFP_SPLIT_ENGINE_ZIP', 'bytes', 'sha256'),
                                          ('NFP_COMPONENT_SOURCE_ZIP', 'sourceBytes', 'sourceSHA256')):
            path = paths[key]
            if path.stat().st_size != metadata[size_key] or sha256(path) != metadata[digest_key]:
                raise ValueError(f'{key} differs from the candidate attachment metadata')
        runtime_manifest = paths['NFP_G1_RUNTIME'] / 'bin/trusted-manifest.txt'
        runtime_hash = sha256(runtime_manifest)
        header = (ROOT / 'Sources/NextFramePlayerCompatibilityCore/TrustedManifestID.h').read_text(encoding='utf-8')
        if runtime_hash not in re.findall(r'#define NFP_TRUSTED_MANIFEST_SHA256 "([0-9a-f]{64})"', header):
            raise ValueError('The supplied runtime manifest is not declared by the candidate source')
        fixture_dir = paths['CLIP_MATRIX_FIXTURES']
        fixture_manifest = fixture_dir / 'manifest-rational.json'
        manifest = json.loads(fixture_manifest.read_text(encoding='utf-8'))
        for name in EXTENDED_MATRIX_FILES:
            fixture = fixture_dir / name
            row = manifest[name]
            if sha256(fixture) != row['sha256']:
                raise ValueError(f'Extended compatibility fixture identity mismatch: {name}')
            if not row['ids'] or len(row['ids']) != len(row['timestamp_ticks']) or len(row['ids']) != len(row['timestamps']):
                raise ValueError(f'Incomplete extended fixture frame truth: {name}')
        evidence = {'manifest_sha256': runtime_hash,
                    'extended_fixture_manifest_sha256': sha256(fixture_manifest),
                    'positive_fixture_sha256': sha256(paths['NFP_G1_POSITIVE_FIXTURE']),
                    'invalid_timeline_fixture_sha256': sha256(paths['NFP_G1_INVALID_TIMELINE_FIXTURE']),
                    'unified_close_fixture_sha256': sha256(paths['NFP_G1_UNIFIED_CLOSE_FIXTURE']),
                    'rotation_fixture_sha256': sha256(paths['NFP_G1_ROTATION_FIXTURE']),
                    'engine_archive_sha256': metadata['sha256'], 'source_archive_sha256': metadata['sourceSHA256']}
    except (OSError, ValueError, KeyError, TypeError) as error:
        return run.record('compatibility-inputs', 'blocked', detail=str(error))
    env.update({key: str(path) for key, path in paths.items()})
    env['NFP_QA_COMPONENT_METADATA'] = env['NFP_SPLIT_ENGINE_METADATA']
    env['CLIP_MATRIX_OUTPUT'] = str(run.output / 'extended-compatibility')
    env.pop('CLIP_MATRIX_FILES', None)
    return run.record('compatibility-inputs', 'passed', identities=evidence)


def full_compatibility_coverage(log, report):
    error = test_coverage(log)
    if error:
        return error
    missing = [marker for marker, count in G1_MARKERS.items() if log.count(marker) < count]
    if missing:
        return 'Missing compatibility success evidence: ' + ', '.join(missing)
    try:
        rows = json.loads(report.read_text(encoding='utf-8'))
        names = [row['file'] for row in rows]
        if len(names) != len(EXTENDED_MATRIX_FILES) or set(names) != set(EXTENDED_MATRIX_FILES):
            return 'Extended compatibility matrix did not report all eighteen expected fixtures'
    except (OSError, ValueError, KeyError, TypeError) as error:
        return f'Missing or invalid extended compatibility matrix: {error}'
    return ''


RUNTIME_FAULT_MARKERS = (
    'PASS permission failure closes descriptor and removes owned snapshot',
    'PASS allocation failure removes fully materialized owned snapshot',
    'PASS retained runtime releases snapshot only after last owner closes',
    'PASS replacement list distinguishes empty, valid, truncated and malformed records',
)


def runtime_fault_checks(run):
    executable = run.output / 'trusted-runtime-tests'
    auth_home = run.output / 'runtime-fault-home'
    auth_home.mkdir(mode=0o700)
    if not run.step('runtime-fault-build', [
        'clang', '-O2', '-mmacosx-version-min=13.0', '-Werror=unguarded-availability-new',
        '-I', 'Sources/NextFramePlayerCompatibilityCore/include',
        'Tests/CompatibilityRuntimeTests/TrustedRuntimeTests.c',
        '-framework', 'Security', '-framework', 'CoreFoundation', '-o', str(executable),
    ]):
        run.record('runtime-fault-tests', 'blocked', detail='Runtime fault test compilation failed')
        return

    def check(log):
        missing = [marker for marker in RUNTIME_FAULT_MARKERS if marker not in log]
        return 'Missing runtime fault evidence: ' + '; '.join(missing) if missing else ''

    run.step('runtime-fault-tests', [str(executable), run.env['NFP_G1_RUNTIME'], str(auth_home)], check)


class Run:
    def __init__(self, profile: str, output: Path):
        self.output = output
        self.env = os.environ.copy()
        self.report = {'profile': profile, 'started_at': datetime.now(timezone.utc).isoformat(),
                       'macos': platform.mac_ver()[0], 'architecture': platform.machine(),
                       'result': 'incomplete', 'stages': []}
        revision = subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=ROOT,
                                  capture_output=True, text=True)
        if revision.returncode == 0:
            self.report['head'] = revision.stdout.strip()
        self.save()

    def record(self, name, status, seconds=0, **details):
        self.report['stages'].append({'stage': name, 'status': status,
                                      'seconds': round(seconds, 3), **details})
        self.save()
        print(f'{name}: {status} ({seconds:.1f}s)', flush=True)
        if details.get('detail'):
            print(f'  {details["detail"]}', flush=True)
        return status == 'passed'

    def save(self):
        temporary = self.output / 'summary.tmp'
        temporary.write_text(json.dumps(self.report, indent=2) + '\n')
        temporary.replace(self.output / 'summary.json')

    def step(self, name, command, check=None, informational=False):
        start = time.monotonic()
        log = self.output / f'{name}.log'
        print(f'Running {name} ...', flush=True)
        with log.open('w', encoding='utf-8') as out:
            try:
                code = subprocess.run(command, cwd=ROOT, env=self.env,
                                      stdout=out, stderr=subprocess.STDOUT).returncode
            except OSError as error:
                print(error, file=out)
                code = 1
        detail = f'Exit code {code}' if code else ''
        if not code and check:
            detail = check(log.read_text(encoding='utf-8', errors='replace'))
        if informational:
            print(log.read_text(encoding='utf-8', errors='replace'), end='', flush=True)
        status = 'failed' if detail else 'informational' if informational else 'passed'
        return self.record(name, status, time.monotonic() - start,
                           exit_code=code, log=log.name, detail=detail)

    def succeeded(self):
        return all(row['status'] in {'passed', 'informational'} for row in self.report['stages'])


def test_coverage(log):
    # XCTest prints a final aggregate (after the individual suites).
    totals = re.findall(r'Executed (\d+) tests?, with ([^\n]+)', log)
    if not totals or int(totals[-1][0]) == 0:
        return 'No executed XCTest summary found'
    if re.search(r'\b[1-9]\d* (?:tests? )?skipped\b|\bskipped \(', log, re.IGNORECASE):
        return 'XCTest reported skipped cases; full QA is incomplete'
    if any(not re.search(r'\b0 failures?\b', summary) for _, summary in totals):
        return 'XCTest summary contains failures'
    return ''


def matrix_coverage(report):
    if not report.is_file():
        return 'Missing compatibility report'
    text = report.read_text(encoding='utf-8')
    rows = re.findall(r'^\| `([^`]+)` .* \| ✅ 通过 \|$', text, re.MULTILINE)
    if len(rows) != len(MATRIX_FILES) or set(rows) != set(MATRIX_FILES):
        return 'Compatibility report did not pass all nine expected fixtures'
    return ''


def probe_coverage(log):
    rows = re.findall(r'^RANGE_PROBE\|([^|\n]+)\|', log, re.MULTILINE)
    rows = [row for row in rows if row != 'scenario']
    if len(rows) != len(PROBE_SCENARIOS) or set(rows) != PROBE_SCENARIOS:
        return 'Range probe did not report all six scenarios'
    return ''


def qa(run):
    # Reuse the cache location already used by build-app.sh. Explicitly pin
    # synthetic fixture paths even when the invoking shell has test overrides.
    cache = ROOT / '.build/module-cache'
    cache.mkdir(parents=True, exist_ok=True)
    run.env['CLANG_MODULE_CACHE_PATH'] = run.env.get('CLANG_MODULE_CACHE_PATH') or str(cache)
    run.env['SWIFTPM_MODULECACHE_OVERRIDE'] = (run.env.get('SWIFTPM_MODULECACHE_OVERRIDE')
                                             or run.env['CLANG_MODULE_CACHE_PATH'])
    run.env.pop('NEXTFRAMEPLAYER_RANGE_PROBE', None)
    run.env.update({key: str(ROOT / path) for key, path in FIXTURE_ENV.items()})
    extended = (ROOT / 'Tests/NextFramePlayerAppTests/G1CompatibilityHandoffTests.swift').is_file()
    if extended and not prepare_compatibility_inputs(run):
        for name in ('runtime-fault-build', 'runtime-fault-tests', 'swift-tests', 'compatibility', 'range-probe'):
            run.record(name, 'blocked', detail='Extended compatibility input preparation failed')
        return
    if extended:
        runtime_fault_checks(run)
    generators = (
        ('fixtures', ['bash', 'Scripts/make-fixtures.sh']),
        ('quality', ['bash', 'Scripts/make-fixtures.sh', 'quality']),
        ('flash', ['bash', 'Scripts/make-fixtures.sh', '--out', '.build/seek-fixtures', 'flash']),
        ('subtitles', ['bash', 'Scripts/make-fixtures.sh', '--out', '.build/subtitle-fixtures', 'subtitles']),
        ('audio', ['bash', 'Scripts/make-audio-fixture.sh']),
        ('build14', ['bash', 'Scripts/make-build14-fixtures.sh']),
    )
    generated = [run.step(name, command) for name, command in generators]
    required = {MEDIA / name for name in MATRIX_FILES}
    required.update(path for path in FIXTURE_ENV.values() if path != EXTRA)
    required.update(EXTRA / name for name in EXTRA_FILES)
    missing = sorted(str(path) for path in required
                     if not (ROOT / path).is_file() or not (ROOT / path).stat().st_size)
    invalid = ROOT / EXTRA / 'faults/Missing.mp4'
    if invalid.exists() or invalid.is_symlink():
        missing.append(f'Unexpected file: {EXTRA / "faults/Missing.mp4"}')
    detail = '; '.join(missing)
    complete = run.record('fixture-coverage', 'failed' if detail else 'passed', detail=detail)
    if not all(generated) or not complete:
        for name in ('swift-tests', 'compatibility', 'range-probe'):
            run.record(name, 'blocked', detail='Fixture preparation failed')
        return
    def check_tests(log):
        if extended:
            return full_compatibility_coverage(log, run.output / 'extended-compatibility/results.json')
        return test_coverage(log)
    run.step('swift-tests', ['swift', 'test', '--disable-sandbox'], check_tests)
    # Only the expected synthetic clips enter the compatibility matrix.
    # The existing probe accepts a directory and otherwise probes every video in it.
    matrix = run.output / 'matrix-fixtures'
    matrix.mkdir()
    for name in MATRIX_FILES:
        (matrix / name).symlink_to(ROOT / MEDIA / name)
    report = run.output / 'compatibility.md'
    run.step('compatibility', ['bash', 'Scripts/check-compatibility.sh', '--fixtures',
                               str(matrix), '--out', str(report)], lambda _: matrix_coverage(report))
    run.step('range-probe', ['bash', 'Scripts/probe-range-loop.sh',
                             str(run.output / 'range-detail.log')], probe_coverage)


def checks(run):
    for name, command in (
        ('site', [sys.executable, '-B', 'Scripts/check-site.py']),
        ('kit-license-archive-tests', [sys.executable, '-B', 'Scripts/test-kit-license-archive.py']),
        ('kit-upgrade-tests', [sys.executable, '-B', 'Scripts/test-kit-host-upgrade.py']),
        ('kit-reminder-tests', [sys.executable, '-B', 'Scripts/test-kit-update-reminder.py']),
        ('kit-release-baseline-tests', [sys.executable, '-B', 'Scripts/test-kit-release-baselines.py']),
        ('kit-release-baselines', [sys.executable, '-B', 'Scripts/check-kit-release-baselines.py',
                                   '--previous-ref', 'origin/main']),
        ('automation-tests', [sys.executable, '-B', 'Scripts/test-verify.py']),
        ('diff-check', ['git', 'diff', '--check']),
        ('staged-diff-check', ['git', 'diff', '--cached', '--check']),
    ):
        run.step(name, command)
    run.step('kit-releases', ['bash', 'Scripts/kit-status.sh', '--releases'], informational=True)
    run.step('kit-status', ['bash', 'Scripts/kit-status.sh'], informational=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('profile', choices=['qa', 'checks'], help='full media QA or local maintenance checks')
    args = parser.parse_args()
    base = ROOT / '.build/qa-results'
    base.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix=f'verify-{args.profile}-', dir=base))
    print(f'Evidence: {output}', flush=True)
    run = Run(args.profile, output)
    if args.profile == 'qa':
        # Prevent simultaneous runs through this entry point from regenerating
        # the same fixtures. The OS releases the lock if a process exits.
        with (base / 'verify-qa.lock').open('a') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                run.record('qa-lock', 'blocked', detail='Another full QA run is active')
            else:
                qa(run)
    else:
        checks(run)
    success = run.succeeded()
    run.report['result'] = 'passed' if success else 'failed'
    run.report['finished_at'] = datetime.now(timezone.utc).isoformat()
    run.save()
    print(f'Summary: {output / "summary.json"}', flush=True)
    return 0 if success else 1


if __name__ == '__main__':
    sys.exit(main())
