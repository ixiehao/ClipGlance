#!/usr/bin/env python3
"""Create one host issue per published version; requires GH_TOKEN and issues:write."""
import json
import os
import subprocess
import sys
from kit_identity import release_product


def gh(*args):
    return subprocess.check_output(["gh", *args], text=True).strip()


def main():
    data = json.load(sys.stdin)
    if data["status"] == "channel-mismatch":
        print(f"Native channel lock mismatch: review {data['current']} against approved native Kit {data['latest']}.", file=sys.stderr)
        return 2
    if data["status"] not in ("outdated", "mismatch"):
        print(f"Kit status: {data['status']}")
        return
    repo = os.environ["GITHUB_REPOSITORY"]
    title = f"{release_product(data['latest'])} update available: {data['latest']}"
    is_test = os.environ.get("KIT_REMINDER_TEST") == "1"
    if is_test:
        title = f"[TEST] {title}"
    issues = json.loads(gh("issue", "list", "--repo", repo, "--state", "all", "--limit", "100",
                           "--search", f'"{title}" in:title', "--json", "title,url,state"))
    for issue in issues:
        if issue["title"] == title:
            print(f"Existing {issue['state']} issue: {issue['url']}")
            return
    body = (
        f"This repository locks Kit {data['current']} (`{data['current_commit']}`). "
        f"The published {data.get('channel', 'latest')} channel baseline is {data['latest']} (`{data['latest_commit']}`, `{data['tag']}`).\n\n"
        "- [ ] Review the [Kit integration and upgrade guide](https://github.com/ixiehao/ClipGlance/blob/main/docs/Kit%E6%8E%A5%E5%85%A5%E4%B8%8E%E6%9B%B4%E6%96%B0%E8%A7%84%E8%8C%83.md) and release notes.\n"
        "- [ ] Upgrade the dependency and lock only after host-specific build and regression checks pass.\n"
        "- [ ] Verify all Kit license texts in the final host distribution.\n\n"
        "This reminder does not change the dependency. If the versions are equal but commits differ, "
        "investigate the mismatch before upgrading."
    )
    if is_test:
        body = "This is a manually triggered notification test; no host upgrade is requested.\n\n" + body
    print(gh("issue", "create", "--repo", repo, "--title", title, "--body", body))


if __name__ == "__main__":
    sys.exit(main())
