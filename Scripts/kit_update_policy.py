#!/usr/bin/env python3
"""Select a Kit baseline for the configured host update channel."""
import argparse
import json
import re
from pathlib import Path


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


def select_baseline(manifest, lock, repository=None):
    channel = lock.get("updateChannel")
    name = repository_name(repository)
    for host in manifest.get("integratedHosts", []):
        if name and repository_name(host.get("repository")) == name:
            registered = host.get("updateChannel")
            if channel is not None and registered is not None and channel != registered:
                raise ValueError("host update channel differs from its registered channel")
            channel = channel if channel is not None else registered
            break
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
    if baseline["tag"] != f"Kit-v{baseline['version']}":
        raise ValueError("native baseline tag and version differ")
    return channel, baseline


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--lock", required=True, type=Path)
    parser.add_argument("--repository")
    args = parser.parse_args()
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        lock = json.loads(args.lock.read_text(encoding="utf-8")) if args.lock.exists() else {}
        channel, baseline = select_baseline(manifest, lock, args.repository)
        print(json.dumps({"channel": channel, "baseline": baseline}))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(2, f"Kit update channel check failed: {exc}\n")


if __name__ == "__main__":
    main()
