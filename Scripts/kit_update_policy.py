#!/usr/bin/env python3
"""Select a Kit baseline for the configured host update channel."""
import argparse
import json
import re
import subprocess
from pathlib import Path
from kit_identity import frozen_product, lock_path, release_product


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", value):
        raise ValueError(f"unsupported version: {value!r}")
    return tuple(map(int, value.split(".")))


def commit(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", value):
        raise ValueError("invalid commit")
    return value


def repository_name(value):
    if not value:
        return None
    match = re.fullmatch(r"(?:(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/))?([\w.-]+/[\w.-]+?)(?:\.git)?/?", value, re.IGNORECASE)
    return match[1].lower() if match else None


def registered_host(manifest, repository):
    name = repository_name(repository)
    return next((host for host in manifest.get("integratedHosts", [])
                 if name and repository_name(host.get("repository")) == name), {})


def select_baseline(manifest, lock, repository=None):
    channel = lock.get("updateChannel")
    registered = registered_host(manifest, repository).get("updateChannel")
    if channel is not None and registered is not None and channel != registered:
        raise ValueError("host update channel differs from its registered channel")
    channel = channel if channel is not None else registered
    channel = channel if channel is not None else "latest"
    if channel == "latest":
        return channel, manifest
    if channel != "native":
        raise ValueError(f"unknown Kit update channel: {channel!r}")
    baseline = manifest.get("nativeBaseline")
    if not isinstance(baseline, dict):
        raise ValueError("native channel requires an approved nativeBaseline in KitVersion.json")
    version(baseline["version"])
    commit(baseline["baselineCommit"])
    if baseline.get("kit", release_product(baseline["version"])) != release_product(baseline["version"]):
        raise ValueError("native baseline Kit identity does not match its version")
    if baseline["tag"] != f"Kit-v{baseline['version']}":
        raise ValueError("native baseline tag and version differ")
    return channel, baseline


def native_snapshot(manifest, lock, repository, channel):
    if channel != "native" or lock.get("kitVersion") != "unversioned":
        return None
    host = registered_host(manifest, repository)
    pinned = commit(lock["kitCommit"])
    if (host.get("updateChannel") != "native" or host.get("kitVersion") != "unversioned"
            or host.get("kitCommit") != pinned or "kitTag" in lock or "kitTag" in host):
        raise ValueError("unversioned native lock must match its registered snapshot")
    return pinned


def verify_native_tree(repo, revision):
    revision = commit(revision)
    args = ["git", "-C", str(repo)]
    if subprocess.check_output(args + ["cat-file", "-t", revision], text=True).strip() != "commit":
        raise ValueError("native snapshot must identify a Git commit")
    paths = subprocess.check_output(args + ["ls-tree", "--name-only", revision, "--",
                                          "CompatibilityRuntime", "Sources/NextFramePlayerCompatibilityCore"], text=True)
    if paths.strip():
        raise ValueError(f"native Kit contains compatibility engine paths: {paths.strip()}")
    frozen_product(repo, revision)


def snapshot_status(repo, pinned, approved):
    verify_native_tree(repo, pinned)
    verify_native_tree(repo, approved)
    if pinned == approved:
        return "current"
    result = subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", pinned, approved])
    if result.returncode not in (0, 1):
        result.check_returncode()
    return "outdated" if result.returncode == 0 else "native-snapshot"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--lock", required=True, type=Path)
    parser.add_argument("--repository")
    args = parser.parse_args()
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        lock_file = lock_path(args.lock)
        lock = json.loads(lock_file.read_text(encoding="utf-8")) if lock_file.exists() else {}
        channel, baseline = select_baseline(manifest, lock, args.repository)
        snapshot = native_snapshot(manifest, lock, args.repository, channel)
        print(json.dumps({"channel": channel, "baseline": baseline, "nativeSnapshot": snapshot}))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(2, f"Kit update channel check failed: {exc}\n")


if __name__ == "__main__":
    main()
