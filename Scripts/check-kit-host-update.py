#!/usr/bin/env python3
"""Compare a host lock with a published Kit manifest; no network or writes."""
import argparse
import json
import subprocess
import sys
from kit_update_policy import commit, native_snapshot, select_baseline, snapshot_status, version
from pathlib import Path
from kit_identity import frozen_product, lock_path, release_product


def verify_lock_tag(manifest, lock, repo):
    # Historical hosts may omit kitTag. A present tag must match the version
    # spelling emitted by kit-host-upgrade and the frozen commit it identifies.
    if "kitTag" not in lock:
        return
    current = lock["kitVersion"]
    version(current)
    tag = lock["kitTag"]
    if tag not in (f"Kit-v{current}", f"Kit-{current}"):
        raise ValueError("host lock tag and version differ")
    expected = commit(lock["kitCommit"])
    for baseline in (manifest, manifest.get("nativeBaseline")):
        if baseline and current == baseline["version"] and expected != baseline["baselineCommit"]:
            raise ValueError("host lock tag and published commit differ")
    # The reminder can also compare detached JSON copies without a checkout.
    # Use the exact repository containing the manifest when it is available.
    top = subprocess.run(["git", "-C", str(repo), "rev-parse", "--show-toplevel"],
                         capture_output=True, text=True)
    if top.returncode != 0 or Path(top.stdout.strip()).resolve() != repo:
        return
    actual = subprocess.run(["git", "-C", str(repo), "rev-parse", "--verify", "--quiet",
                             f"refs/tags/{tag}^{{commit}}"], capture_output=True, text=True)
    if actual.returncode or actual.stdout.strip() != expected:
        raise ValueError("host lock tag does not identify its frozen commit")
    if frozen_product(repo, expected) != release_product(current):
        raise ValueError("host lock tag resolves to a Kit product inconsistent with its version")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--lock", required=True)
    parser.add_argument("--repository")
    args = parser.parse_args()
    try:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
        lock = json.loads(lock_path(args.lock).read_text(encoding="utf-8"))
        catalog_version = manifest["version"]
        version(catalog_version)
        commit(manifest["baselineCommit"])
        if manifest["kit"] != release_product(catalog_version) or manifest["tag"] != f"Kit-v{catalog_version}":
            raise ValueError("invalid Kit identity or tag")
        channel, baseline = select_baseline(manifest, lock, args.repository)
        current, latest = lock["kitVersion"], baseline["version"]
        catalog_repo = Path(args.manifest).resolve().parent
        top = subprocess.run(["git", "-C", str(catalog_repo), "rev-parse", "--show-toplevel"],
                             capture_output=True, text=True)
        if top.returncode == 0 and Path(top.stdout.strip()).resolve() == catalog_repo:
            for published in (manifest, baseline):
                actual = subprocess.check_output(["git", "-C", str(catalog_repo), "rev-parse",
                                                  "--verify", f"refs/tags/{published['tag']}^{{commit}}"], text=True).strip()
                if actual != published["baselineCommit"] or frozen_product(catalog_repo, actual) != release_product(published["version"]):
                    raise ValueError("published tag does not match frozen Kit identity")
        old_commit, new_commit = commit(lock["kitCommit"]), commit(baseline["baselineCommit"])
        snapshot = native_snapshot(manifest, lock, args.repository, channel)
        if snapshot:
            status = snapshot_status(Path(args.manifest).resolve().parent, snapshot, new_commit)
        else:
            verify_lock_tag(manifest, lock, Path(args.manifest).resolve().parent)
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
