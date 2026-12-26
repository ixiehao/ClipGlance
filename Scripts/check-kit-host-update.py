#!/usr/bin/env python3
"""Compare a host lock with a published Kit manifest; no network or writes."""
import argparse
import json
import re
import sys
from pathlib import Path


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", value):
        raise ValueError(f"unsupported version: {value!r}")
    return tuple(map(int, value.split(".")))


def commit(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", value):
        raise ValueError("invalid commit")
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--lock", required=True)
    args = parser.parse_args()
    try:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
        lock = json.loads(Path(args.lock).read_text(encoding="utf-8"))
        current, latest = lock["kitVersion"], manifest["version"]
        old, new = version(current), version(latest)
        old_commit, new_commit = commit(lock["kitCommit"]), commit(manifest["baselineCommit"])
        if manifest["kit"] != "NextFramePlayerKit" or manifest["tag"] != f"Kit-v{latest}":
            raise ValueError("invalid Kit identity or tag")
        status = "outdated" if old < new else "ahead" if old > new else "current" if old_commit == new_commit else "mismatch"
        print(json.dumps({"status": status, "current": current, "latest": latest,
                          "current_commit": old_commit, "latest_commit": new_commit, "tag": manifest["tag"]}))
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
        print(f"Kit update check failed: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
