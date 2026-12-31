#!/usr/bin/env python3
"""Assemble, sign and verify the macOS 13 compatibility runtime from the private prefix."""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

repo, work, evidence, prior = (Path(v).resolve() for v in sys.argv[1:5])
identity = sys.argv[5]
prefix = work / 'prefix'
# G1 source identity is the source of the previously validated runtime layout.
PREVIOUS_ARCHIVE = '2e557d45fdd3335aeff812e4920fe7bddd5499be44c23bdf967aae22e02ccd28'
PREVIOUS_MANIFEST = '5a1afef5793ed59c71113358dcda6cfa3986c0b7943f74dcdf39c59c1b3b15e2'


def sha(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def run(*args):
    args = [str(a) for a in args]
    print('+', ' '.join(args), flush=True)
    subprocess.run(args, check=True)


def output(*args):
    return subprocess.check_output([str(a) for a in args], text=True)


def dependencies(path):
    return [line.strip().split(' (', 1)[0] for line in output('otool', '-L', path).splitlines()[1:] if line.strip()]


def deployment(path):
    lines = output('otool', '-l', path).splitlines()
    for i, line in enumerate(lines):
        if 'cmd LC_BUILD_VERSION' in line:
            return next(s.split()[1] for s in lines[i:i+8] if s.strip().startswith('minos '))
    raise ValueError(f'Missing deployment version: {path}')


def sign(path, entitlements=None):
    args = ['codesign', '--force', '--options', 'runtime', '--timestamp', '--sign', identity]
    if entitlements is not None:
        args.extend(['--entitlements', entitlements])
    run(*args, path)
    run('codesign', '--verify', '--strict', path)


if sha(prior) != PREVIOUS_ARCHIVE:
    raise ValueError('Unexpected G1 archive identity')
with zipfile.ZipFile(prior) as z:
    previous_manifest = z.read('MP4Flow G1 Trial.app/Contents/Resources/G0Runtime/bin/trusted-manifest.txt')
    if hashlib.sha256(previous_manifest).hexdigest() != PREVIOUS_MANIFEST:
        raise ValueError('Unexpected G1 manifest identity')
rows = [line.split('\t') for line in previous_manifest.decode().splitlines()]
fast_float_commit = '1bf70101536d37fa9954cc4f03fd0903d045a9f3'
fast_float_source = work / 'src' / f'fast_float-{fast_float_commit}'
fast_float_archive = work / 'inputs' / f'fast_float-{fast_float_commit}.tar.gz'
for kind in ('APACHE', 'BOOST', 'MIT'):
    rows.append(['FILE', f'licenses/fast_float-LICENSE-{kind}.txt', '', 'data'])

root = work / 'release-runtime'
root.mkdir()
runtime = root / 'G0Runtime'
dist = root / 'G0Distribution'
for folder in ['bin', 'runtime/lib', 'runtime/bin', 'licenses']:
    (runtime / folder).mkdir(parents=True, exist_ok=True)
# Retain prior distribution records as historical identities and replace the active records below.
extract = work / 'prior-distribution'
extract.mkdir()
run('ditto', '-x', '-k', prior, extract)
old_dist = extract / 'MP4Flow G1 Trial.app/Contents/Resources/G0Distribution'
shutil.copytree(old_dist, dist, symlinks=True)
shutil.copy2(fast_float_archive, dist / 'sources' / fast_float_archive.name)
(dist / 'patches').mkdir(exist_ok=True)
shutil.copy2(repo/'CompatibilityRuntime/patches/mpv-coreaudio-headless.patch', dist/'patches/mpv-coreaudio-headless.patch')
for kind in ('APACHE', 'BOOST', 'MIT'):
    name = f'fast_float-LICENSE-{kind}.txt'
    shutil.copy2(fast_float_source / f'LICENSE-{kind}', dist / 'licenses' / name)
    shutil.copy2(fast_float_source / f'LICENSE-{kind}', work / 'licenses' / name)

# Copy only the exact 14 library entries and their relative links from the fixed layout.
libs = runtime / 'runtime/lib'
names = {Path(row[1]).name for row in rows if row[1].startswith('runtime/lib/')}
aliases = {Path(row[1]).name: row[2] for row in rows if row[0] == 'LINK'}
for row in rows:
    path = runtime / row[1]
    if row[0] == 'LINK':
        path.symlink_to(row[2])
    elif row[1].startswith('runtime/lib/'):
        shutil.copy2(prefix / 'lib' / path.name, path)
    elif row[1].startswith('licenses/'):
        shutil.copy2(work / 'licenses' / path.name, path)
        path.chmod(0o644)


def normalize(path, library=False):
    ds = dependencies(path)
    if library:
        run('install_name_tool', '-id', '@rpath/' + path.name, path)
        ds = ds[1:]
    changes = []
    for dep in ds:
        leaf = Path(dep).name
        if leaf in names:
            target = ('@loader_path/' if library else '@rpath/') + aliases.get(leaf, leaf)
            if dep != target:
                changes.append((dep, target))
        elif not dep.startswith(('/System/Library/', '/usr/lib/')):
            raise ValueError(f'Uncontrolled dependency {dep} in {path}')
    if changes:
        args = [arg for old, new in changes for arg in ('-change', old, new)]
        run('install_name_tool', *args, path)
    lines = output('otool', '-l', path).splitlines()
    rpaths = [lines[i+2].strip().split(' (offset',1)[0].removeprefix('path ') for i, line in enumerate(lines) if 'cmd LC_RPATH' in line]
    desired = '@executable_path/../lib'
    for rp in rpaths:
        if rp.startswith('/private/tmp/') or rp.startswith(str(work)):
            run('install_name_tool', '-delete_rpath', rp, path)
    if not library and path.parent == runtime / 'runtime/bin' and desired not in rpaths:
        run('install_name_tool', '-add_rpath', desired, path)
    if deployment(path) != '13.0':
        raise ValueError(f'Wrong deployment target {deployment(path)}: {path}')


for row in rows:
    if row[0] == 'FILE' and row[1].startswith('runtime/lib/'):
        path = runtime / row[1]
        normalize(path, library=True)
        sign(path)

# Official ffprobe from the very same LGPL-only FFmpeg build.
probe = runtime / 'runtime/bin/ffprobe'
shutil.copy2(prefix / 'bin/ffprobe', probe)
normalize(probe)
probe_unsigned_sha256 = sha(probe)
ent = dist / 'g0-library-replacement.entitlements'
sign(probe, ent)

core = repo / 'Sources/NextFramePlayerCompatibilityCore'
source = repo / 'CompatibilityRuntime'
hostipc = source / 'host-ipc'
clang = ['clang', '-O2', '-mmacosx-version-min=13.0', '-Werror=unguarded-availability-new', '-Wl,-headerpad_max_install_names']
objc = clang + ['-fobjc-arc', '-fblocks', '-Wno-deprecated-declarations']
frameworks = [v for f in ['AppKit','AVFoundation','CoreMedia','CoreVideo','VideoToolbox','AudioToolbox','CoreAudio','QuartzCore','Metal'] for v in ['-framework', f]]
worker = runtime / 'runtime/bin/media-worker'
run(*objc, '-I'+str(prefix/'include'), '-L'+str(libs), hostipc/'MediaSourceWorker.m', hostipc/'MediaSourceSession.m', '-lavformat','-lavcodec','-lavutil','-lswresample','-lswscale', *frameworks, '-Wl,-rpath,@executable_path/../lib','-o',worker)
normalize(worker); sign(worker, ent)
seek = runtime / 'runtime/bin/seek-worker'
run(*clang, '-DNFP_CMPV_MPV_ONLY','-I'+str(core/'include'),source/'seek-worker.c',core/'CMPV.c','-Wl,-rpath,@executable_path/../lib','-o',seek)
normalize(seek); sign(seek, ent)
coord = runtime / 'bin/libG0Coordinator.dylib'
run(*objc,'-dynamiclib',hostipc/'MediaSourceIPC.m',hostipc/'UnifiedSession.m',*frameworks,'-Wl,-install_name,@rpath/libG0Coordinator.dylib','-o',coord)
if deployment(coord) != '13.0': raise ValueError('Coordinator deployment mismatch')
sign(coord)
driver = runtime / 'bin/coordinator-driver'
run(*objc,source/'CoordinatorDriver.m','-L'+str(runtime/'bin'),'-lG0Coordinator','-Wl,-rpath,@executable_path','-framework','AppKit','-framework','CoreMedia','-o',driver)
if deployment(driver) != '13.0': raise ValueError('Driver deployment mismatch')
sign(driver)

manifest = runtime / 'bin/trusted-manifest.txt'
manifest.write_text(''.join(('\t'.join([row[0],row[1],sha(runtime/row[1]),row[3]]) if row[0]=='FILE' else '\t'.join(row))+'\n' for row in rows))
manifest.chmod(0o644)
digest = sha(manifest)
pin = work / 'pin'
pin.mkdir()
shutil.copy2(core/'TrustedRuntime.c',pin/'TrustedRuntime.c')
header = pin/'TrustedManifestID.h'
header.write_text('#ifndef NFP_TRUSTED_MANIFEST_ID_H\n#define NFP_TRUSTED_MANIFEST_ID_H\n#define NFP_TRUSTED_MANIFEST_SHA256 "'+digest+'"\n#endif\n')
launcher = runtime/'bin/trusted-launcher'
run(*clang,'-I'+str(core/'include'),'-I'+str(pin),source/'trusted-launcher.c',pin/'TrustedRuntime.c','-framework','Security','-framework','CoreFoundation','-o',launcher)
if deployment(launcher) != '13.0': raise ValueError('Launcher deployment mismatch')
sign(launcher)
run(launcher,'--verify')
run(probe,'-version')

active_records = dist/'build-records'
historical = dist/'previous-build-records'
active_records.rename(historical)
active_records.mkdir()
for name in ['INPUTS.sha256']:
    shutil.copy2(work/'inputs'/name,active_records/name)
for log in sorted(evidence.glob('*.log')):
    if log.name.startswith(('pkgconf','ffmpeg','freetype','fribidi','harfbuzz','libass','libplacebo','mpv','offline-build-tools','dependency-build')):
        shutil.copy2(log,active_records/log.name)
identity_record = {row[1]: {'sha256':sha(runtime/row[1]), 'minimum_os':deployment(runtime/row[1]), 'dependencies':dependencies(runtime/row[1])} for row in rows if row[0]=='FILE' and row[3]=='code'}
identity_record['bin/trusted-launcher']={'sha256':sha(launcher),'minimum_os':deployment(launcher),'dependencies':dependencies(launcher)}
identity_record['manifest_sha256']=digest
(active_records/'release-runtime-identity.json').write_text(json.dumps(identity_record,indent=2)+'\n')
# Explicitly identify active vs previous records; preserve original upstream source provenance.
inventory=dist/'component-inventory.json'
old_inventory=dist/'previous-component-inventory.json'
inventory.rename(old_inventory)
record=json.loads(old_inventory.read_text())
for item in record.get('binaries',[]):
    name=item.get('binary','')
    target=libs/name
    if target.is_file(): item['sha256']=sha(target)
    if name == 'libmpv.2.dylib':
        item['local_source_patches'] = ['patches/mpv-coreaudio-headless.patch']
        item['patch_sha256'] = sha(dist/'patches/mpv-coreaudio-headless.patch')
for item in record.get('executables', []):
    name = item.get('binary', item.get('name', item.get('path', '')))
    candidate = runtime / 'runtime/bin' / Path(name).name
    if candidate.is_file():
        item['sha256'] = sha(candidate)
        if Path(name).name == 'ffprobe':
            item['unsigned_sha256'] = probe_unsigned_sha256
            item['build_identity'] = 'build-records/release-runtime-identity.json'
            item['build_records'] = ['build-records/release-runtime-identity.json','build-records/ffmpeg-configure.log','build-records/ffmpeg-build.log']

record['fast_float'] = {'source_archive': fast_float_archive.name, 'source_sha256': sha(fast_float_archive), 'commit': fast_float_commit, 'upstream': 'https://github.com/fastfloat/fast_float', 'license': 'MIT OR Apache-2.0 OR BSL-1.0', 'usage': 'Header-only fallback in libplacebo on macOS 13'}
record['release_runtime_manifest']=digest
record['runtime_minimum_macos']='13.0 arm64'
record['release_runtime_identity']='build-records/release-runtime-identity.json'
record['previous_records']='previous-build-records/; previous-component-inventory.json'
inventory.write_text(json.dumps(record,indent=2)+'\n')
(dist/'README-Release.md').write_text(f'''# Fixed compatibility runtime for macOS 13 or later (Apple Silicon)\n\nRuntime manifest SHA-256: `{digest}`. All runtime Mach-O files target macOS 13.0, from the same fixed upstream sources. FFmpeg is built with GPL, nonfree, version3 and network features disabled; mpv uses the LGPL build and enables CoreAudio. The active build records are in `build-records`; prior G1 records are retained as historical provenance only. The `sources` and `licenses` directories preserve the upstream source archives and license texts, including the exact fast_float submodule required by macOS 13 libc++. The separate offline build-tools archive accompanies this distribution.\n\nThe runtime is dynamically linked. Existing explicit user-authorized LGPL replacement support is preserved. See the original G0 distribution description for the authorization mechanism and `build-records/release-runtime-identity.json` for current binary identities.\n''')
# Preserve G0 description as historical; do not imply its old digest describes this runtime.
for old in ['README-G0分发说明.md','G1-Compatibility-README.md']:
    if (dist/old).exists(): (dist/old).rename(dist/('previous-'+old))
shutil.copy2(active_records/'release-runtime-identity.json',evidence/'release-runtime-identity.json')
shutil.copy2(manifest,evidence/'trusted-manifest.txt')
shutil.copy2(header,evidence/'TrustedManifestID.h')
print('RELEASE_RUNTIME_OK',digest,flush=True)
