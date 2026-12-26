#!/bin/bash
# kit-status.sh — 显示 NextFramePlayerKit 版本、冻结输入和宿主实际版本锁。
# 用法: Scripts/kit-status.sh [Kit仓库路径]   （默认: 脚本所在仓库）
set -euo pipefail

KIT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$KIT"
KIT=$(pwd -P)
MANIFEST="$KIT/KitVersion.json"
[[ -f "$MANIFEST" ]] || { printf '错误: 未找到 %s\n' "$MANIFEST" >&2; exit 1; }

VERSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$MANIFEST")
TAG=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag"])' "$MANIFEST")
BASELINE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["baselineCommit"])' "$MANIFEST")
HEAD_SHA=$(git rev-parse HEAD)
KIT_INPUTS=(Package.swift Package.resolved Sources/NextFramePlayerKit Vendor)

printf '== NextFramePlayerKit 版本状态 ==\n'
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
python3 - "$MANIFEST" "$KIT" <<'PY'
import json, pathlib, subprocess, sys
manifest = json.loads(pathlib.Path(sys.argv[1]).read_text())
workspace = pathlib.Path(sys.argv[2]).parent
for host in manifest.get("integratedHosts", []):
    print(f"  {host['host']} · {host['branch']} · 登记 Kit {host['kitCommit'][:9]} · {host['env']}")
    repo = workspace / host["host"]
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
    lock_path = path / "NextFramePlayerKit.lock.json"
    if not lock_path.is_file():
        print(f"    ⚠️ 尚无版本锁（当前宿主 {head[:9]}）: {path}")
        continue
    try:
        lock = json.loads(lock_path.read_text())
        version, commit = lock["kitVersion"], lock["kitCommit"]
    except (ValueError, OSError, KeyError, TypeError):
        print(f"    ⚠️ 锁文件格式无效: {lock_path}")
        continue
    symbol = "✅" if commit == host["kitCommit"] else "⚠️"
    print(f"    {symbol} 实际锁 Kit {version} ({commit[:9]}) · 宿主 HEAD {head[:9]} · {lock.get('verifiedAt','未知日期')}")
    if commit != manifest["baselineCommit"]:
        print(f"    ℹ️ 与当前 Kit 基线 {manifest['version']} ({manifest['baselineCommit'][:9]}) 不同，请检查是否需要升级")
PY
