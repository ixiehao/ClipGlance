#!/usr/bin/env python3
"""Resolve the two supported frozen Kit identities and host lock spellings."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

LEGACY = 'NextFramePlayerKit'
CURRENT = 'ClipGlanceKit'
PRODUCTS = (LEGACY, CURRENT)
LEGACY_LOCK = f'{LEGACY}.lock.json'
CURRENT_LOCK = f'{CURRENT}.lock.json'


def package_product(text):
    """Identify the actual package/library declaration in a frozen Package.swift."""
    names = re.findall(r'^\s*let\s+package\s*=\s*Package\s*\(\s*name\s*:\s*"(\w+)"', text, flags=re.MULTILINE)
    libraries = re.findall(r'^\s*\.library\s*\(\s*name\s*:\s*"(\w+)"\s*,\s*targets\s*:\s*\[\s*"(\w+)"\s*\]',
                           text, flags=re.MULTILINE)
    products = [(name, target) for name, target in libraries if name in PRODUCTS or target in PRODUCTS]
    if len(names) != 1 or len(products) != 1:
        raise ValueError('Kit Package.swift must declare a single supported package and library product')
    product, target = products[0]
    if product != target or names[0] != product.removesuffix('Kit'):
        raise ValueError('Kit package, library product, and target names do not agree')
    return product


def release_product(version):
    if not isinstance(version, str) or not re.fullmatch(r'(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)', version):
        raise ValueError(f'unsupported version: {version!r}')
    return LEGACY if version.startswith('0.') else CURRENT


def frozen_product(repo, revision):
    args = ['git', '-C', str(repo)]
    text = subprocess.check_output(args + ['show', f'{revision}:Package.swift'], text=True)
    product = package_product(text)
    paths = subprocess.check_output(args + ['ls-tree', '--name-only', revision, '--',
                                           f'Sources/{LEGACY}', f'Sources/{CURRENT}'], text=True).splitlines()
    if paths != [f'Sources/{product}']:
        raise ValueError('frozen source directory does not match Kit library product')
    return product


def lock_path(path):
    path = Path(path)
    if not path.is_dir() and path.name not in (CURRENT_LOCK, LEGACY_LOCK):
        return path  # Explicit fixture or exported lock with a distinct filename.
    directory = path.parent if path.name in (CURRENT_LOCK, LEGACY_LOCK) else path
    candidates = [directory / name for name in (CURRENT_LOCK, LEGACY_LOCK)]
    present = [candidate for candidate in candidates if candidate.exists() or candidate.is_symlink()]
    if len(present) > 1:
        raise ValueError('both ClipGlanceKit.lock.json and NextFramePlayerKit.lock.json exist; keep exactly one lock')
    if present and not present[0].is_file():
        raise ValueError(f'Kit lock is not a file: {present[0]}')
    return present[0] if present else candidates[0]


def main():
    parser = argparse.ArgumentParser()
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument('--lock', type=Path)
    selection.add_argument('--product')
    args = parser.parse_args()
    try:
        if args.lock is not None:
            print(lock_path(args.lock))
        else:
            print(package_product(sys.stdin.read() if args.product == '-' else Path(args.product).read_text()))
    except (OSError, ValueError) as exc:
        parser.exit(2, f'Kit identity check failed: {exc}\n')


if __name__ == '__main__':
    main()
