#!/bin/bash
# kit-status.sh — 显示 ClipGlanceKit 与历史冻结版本、冻结输入和宿主实际版本锁。
# 用法: Scripts/kit-status.sh [--releases] [Kit仓库路径] （默认: 脚本所在仓库）
set -euo pipefail

RELEASES_ONLY=false
if [[ "${1:-}" == "--releases" ]]; then
    RELEASES_ONLY=true
    shift
fi
if [[ "$#" -gt 1 ]]; then
    printf '用法: %s [--releases] [Kit仓库路径]\n' "$0" >&2
    exit 2
fi

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
KIT="${1:-$(cd "$SCRIPT_DIR/.." && pwd)}"
cd "$KIT"
KIT=$(pwd -P)
MANIFEST="$KIT/KitVersion.json"
[[ -f "$MANIFEST" ]] || { printf '错误: 未找到 %s\n' "$MANIFEST" >&2; exit 1; }

print_registered_releases() {
    python3 - "$MANIFEST" <<'PYTHON'
import json
import sys
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text())
print("== 清单登记的公开发行状态（未执行网络或发行包验证） ==")
print(f"Kit {manifest['version']} · {manifest['tag']} · {manifest['baselineCommit']}")
for host in manifest["integratedHosts"]:
    contains = host["publicReleaseContainsKit"]
    if type(contains) is not bool:
        raise ValueError(f"{host['host']}: publicReleaseContainsKit must be boolean")
    state = "已包含 Kit" if contains else "尚未包含 Kit"
    channel = host.get("updateChannel", "latest")
    print(f"{host['host']} · {host['branch']} · {host['kitCommit']} · {host['publicRelease']} · {state} · 更新通道 {channel}")
PYTHON
}

if [[ "$RELEASES_ONLY" == true ]]; then
    print_registered_releases
    exit
fi

VERSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$MANIFEST")
TAG=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag"])' "$MANIFEST")
BASELINE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["baselineCommit"])' "$MANIFEST")
HEAD_SHA=$(git rev-parse HEAD)
KIT_INPUTS=(Package.swift Package.resolved Sources/NextFramePlayerKit Sources/ClipGlanceKit Sources/NextFramePlayerCompatibilityCore CompatibilityRuntime Scripts/stage-compatibility-runtime.py Vendor)

printf '== ClipGlanceKit / 历史 Kit 版本状态 ==\n'
printf '清单版本:     %s  (标签 %s)\n冻结基线:     %s\n当前 HEAD:    %s\n' "$VERSION" "$TAG" "$BASELINE" "$HEAD_SHA"
if [[ -n "$(git status --porcelain -- "${KIT_INPUTS[@]}")" ]]; then
    printf 'Kit 构建输入: ⚠️  存在未提交改动\n'
elif git diff --quiet "$BASELINE" HEAD -- "${KIT_INPUTS[@]}"; then
    printf 'Kit 构建输入: ✅ 与 %s 冻结基线一致\n' "$TAG"
else
    printf 'Kit 构建输入: ⚠️  相对 %s 已变动\n' "$TAG"
    git diff --stat "$BASELINE" HEAD -- "${KIT_INPUTS[@]}"
fi
if TAGGED=$(git rev-parse --verify --quiet "refs/tags/${TAG}^{commit}"); then
    if [[ "$TAGGED" == "$BASELINE" ]]; then
        printf '标签校验:     ✅ %s 指向冻结基线\n' "$TAG"
    else
        printf '标签校验:     ⚠️ %s 指向 %s，与清单基线不符\n' "$TAG" "$TAGGED"
    fi
else
    printf '标签校验:     ⚠️ 标签 %s 不存在\n' "$TAG"
fi

printf '\n== 已登记宿主及实际版本锁 ==\n'
python3 -B - "$MANIFEST" "$KIT" "$SCRIPT_DIR" <<'PY'
import json, pathlib, subprocess, sys
sys.path.insert(0, sys.argv[3])
from kit_update_policy import native_snapshot, select_baseline, snapshot_status
from kit_identity import lock_path
manifest = json.loads(pathlib.Path(sys.argv[1]).read_text())
workspace = pathlib.Path(sys.argv[2]).parent
if workspace.name == ".worktrees":
    workspace = workspace.parent
for host in manifest.get("integratedHosts", []):
    print(f"  {host['host']} · {host['branch']} · 登记 Kit {host['kitCommit'][:9]} · {host['env']}")
    repo = workspace / host.get("localDirectory", host["host"])
    if not repo.is_dir():
        print("    ⚠️ 本机未找到宿主仓库")
        continue
    try:
        entries = subprocess.check_output(["git", "-C", str(repo), "worktree", "list", "--porcelain", "-z"], text=True).split("\0")
    except subprocess.CalledProcessError:
        print("    ⚠️ 无法读取宿主工作树")
        continue
    path = head = None
    for entry in entries:
        if entry.startswith("worktree "):
            path, head = pathlib.Path(entry[9:]), None
        elif entry.startswith("HEAD "):
            head = entry[5:]
        elif entry == f"branch refs/heads/{host['branch']}":
            break
    else:
        print("    ⚠️ 未找到登记分支对应的工作树")
        continue
    try:
        selected_lock = lock_path(path)
    except (ValueError, OSError) as exc:
        print(f"    ⚠️ 宿主锁文件身份冲突: {exc}")
        continue
    if not selected_lock.is_file():
        print(f"    ⚠️ 尚无版本锁（当前宿主 {head[:9]}）: {path}")
        continue
    try:
        lock = json.loads(selected_lock.read_text())
        version, commit = lock["kitVersion"], lock["kitCommit"]
    except (ValueError, OSError, KeyError, TypeError):
        print(f"    ⚠️ 锁文件格式无效: {selected_lock}")
        continue
    symbol = "✅" if commit == host["kitCommit"] else "⚠️"
    print(f"    {symbol} 实际锁 Kit {version} ({commit[:9]}) · 宿主 HEAD {head[:9]} · {lock.get('verifiedAt','未知日期')}")
    try:
        channel, baseline = select_baseline(manifest, lock, host.get("repository"))
        snapshot = native_snapshot(manifest, lock, host.get("repository"), channel)
        snapshot_state = snapshot_status(sys.argv[2], snapshot, baseline["baselineCommit"]) if snapshot else None
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as exc:
        print(f"    ⚠️ 宿主更新通道无效: {exc}")
        continue
    if channel == "native":
        if snapshot_state:
            print(f"    ✅ 已登记原生固定快照 {commit[:9]} · 状态 {snapshot_state} · 已批准原生版本 {baseline['version']}")
        elif version == baseline["version"] and commit == baseline["baselineCommit"]:
            print(f"    ✅ 轻量原生通道 Kit {version} 已是批准基线（全局 Kit {manifest['version']} 不适用于此通道）")
        else:
            print(f"    ⚠️ 实际锁与轻量原生通道批准基线 {baseline['version']} ({baseline['baselineCommit'][:9]}) 不同")
    elif commit != baseline["baselineCommit"]:
        print(f"    ℹ️ 与当前 Kit 基线 {baseline['version']} ({baseline['baselineCommit'][:9]}) 不同，请检查是否需要升级")
PY
