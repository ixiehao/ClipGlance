#!/usr/bin/env python3
"""Compare a host lock with a published Kit manifest; no network or writes."""
import argparse
import json
import subprocess
import sys
from kit_update_policy import commit, native_snapshot, select_baseline, snapshot_status, version
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--lock", required=True)
    parser.add_argument("--repository")
    args = parser.parse_args()
    try:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
        lock = json.loads(Path(args.lock).read_text(encoding="utf-8"))
        catalog_version = manifest["version"]
        version(catalog_version)
        commit(manifest["baselineCommit"])
        if manifest["kit"] != "NextFramePlayerKit" or manifest["tag"] != f"Kit-v{catalog_version}":
            raise ValueError("invalid Kit identity or tag")
        channel, baseline = select_baseline(manifest, lock, args.repository)
        current, latest = lock["kitVersion"], baseline["version"]
        old_commit, new_commit = commit(lock["kitCommit"]), commit(baseline["baselineCommit"])
        snapshot = native_snapshot(manifest, lock, args.repository, channel)
        if snapshot:
            status = snapshot_status(Path(args.manifest).resolve().parent, snapshot, new_commit)
        else:
            old, new = version(current), version(latest)
            if channel == "native" and (old > new or (old == new and old_commit != new_commit)):
                status = "channel-mismatch"
            else:
                status = "outdated" if old < new else "ahead" if old > new else "current" if old_commit == new_commit else "mismatch"
        print(json.dumps({"status": status, "channel": channel, "current": current, "latest": latest,
                          "current_commit": old_commit, "latest_commit": new_commit, "tag": baseline["tag"],
                          "catalog_latest": catalog_version}))
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError, subprocess.CalledProcessError) as exc:
        print(f"Kit update check failed: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
