#!/usr/bin/env python3
"""Validate published Kit channels and protect the native release baseline."""
import argparse
import json
from pathlib import Path
import subprocess

from kit_update_policy import commit, repository_name, verify_native_tree, version
from kit_identity import frozen_product, release_product


def git(repo, *args):
    return subprocess.check_output(['git', '-C', str(repo), *args], text=True).strip()


def identity(baseline):
    release = baseline['version']
    version(release)
    if baseline.get('kit', release_product(release)) != release_product(release):
        raise ValueError(f'Kit product does not match version {release}')
    if baseline['tag'] != f'Kit-v{release}':
        raise ValueError(f'Kit tag does not match version {release}')
    return release, baseline['tag'], commit(baseline['baselineCommit'])


def native_hosts(manifest):
    hosts = {}
    registered = set()
    for host in manifest['integratedHosts']:
        repository = repository_name(host.get('repository'))
        if repository:
            if repository in registered:
                raise ValueError(f'duplicate host repository: {repository}')
            registered.add(repository)
        if host.get('updateChannel') == 'native':
            if not repository:
                raise ValueError('native hosts require repository identities')
            hosts[repository] = host
    return hosts


def validate_target(repo, baseline, *, native=False):
    release, tag, expected = identity(baseline)
    actual = git(repo, 'rev-parse', '--verify', f'refs/tags/{tag}^{{commit}}')
    if actual != expected:
        raise ValueError(f'{tag} points to {actual}, expected {expected}')
    if native:
        verify_native_tree(repo, expected)
    if frozen_product(repo, expected) != release_product(release):
        raise ValueError(f'{tag} has a Kit product inconsistent with its version')
    return release, tag, expected


def validate_transition(previous, current, repo):
    if current['kit'] != release_product(current['version']) or previous['kit'] != release_product(previous['version']):
        raise ValueError('invalid Kit identity')
    old_global, new_global = identity(previous), identity(current)
    old_native = previous['nativeBaseline']
    new_native = current['nativeBaseline']
    old_native_id, new_native_id = identity(old_native), identity(new_native)
    old_hosts, new_hosts = native_hosts(previous), native_hosts(current)

    if not old_hosts.keys() <= new_hosts.keys():
        raise ValueError('registered native host was removed or switched to another channel')
    if old_global != new_global:
        if old_native != new_native or old_hosts != new_hosts:
            raise ValueError('global Kit release must preserve the native baseline and native host registrations')
        if old_global[0] == new_global[0]:
            raise ValueError('published global Kit version cannot change its frozen identity')
        if version(new_global[0]) < version(old_global[0]):
            raise ValueError('global Kit release requires a new, higher version')
    if old_native_id != new_native_id and version(new_native_id[0]) <= version(old_native_id[0]):
        raise ValueError('native Kit promotion requires a new, higher version')

    if current.get('optionalCompatibility') and new_native_id[2] == new_global[2]:
        raise ValueError('native baseline cannot share the compatibility-enabled global commit')
    validate_target(repo, current)
    validate_target(repo, new_native, native=True)
    if old_native_id != new_native_id:
        validate_target(repo, old_native, native=True)
    for repository, host in new_hosts.items():
        if host['kitVersion'] == 'unversioned':
            if 'kitTag' in host:
                raise ValueError(f'{repository} unversioned native registration declares a tag')
            verify_native_tree(repo, host['kitCommit'])
            continue
        host_id = validate_target(repo, {
            'version': host['kitVersion'], 'tag': host['kitTag'], 'baselineCommit': host['kitCommit'],
        }, native=True)
        if version(host_id[0]) > version(new_native_id[0]) or (host_id[0] == new_native_id[0] and host_id != new_native_id):
            raise ValueError(f'{repository} registration is outside its approved native baseline')
    return new_global[0], new_native_id[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--previous-ref', required=True, help='trusted previous manifest commit or ref')
    args = parser.parse_args()
    try:
        previous_ref = git(args.repo, 'rev-parse', '--verify', '--end-of-options', f'{args.previous_ref}^{{commit}}')
        previous = json.loads(git(args.repo, 'show', f'{previous_ref}:KitVersion.json'))
        current = json.loads((args.repo / 'KitVersion.json').read_text(encoding='utf-8'))
        global_version, native_version = validate_transition(previous, current, args.repo)
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f'Kit release baseline check failed: {exc}\n')
    print(f'Kit release baselines verified: global {global_version}; native {native_version}')


if __name__ == '__main__':
    main()
