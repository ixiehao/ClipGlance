#!/bin/bash
# kit-host-upgrade.sh — NextFramePlayerKit 宿主统一升级与回归校验。
#
# 用法:
#   Scripts/kit-host-upgrade.sh --host <宿主仓库路径> --env <宿主Kit开关变量名> \
#       [--kit <Kit仓库路径>] [--to <版本号|commit>] [--test-cmd "<测试命令>"] \
#       [--checkout] [--write-lock] [--skip-test] [--force]
#
# 流程:
#   1. 解析目标 Kit 版本（--to 版本号 → 标签 Kit-<版本>；--to 也接受 commit）
#   2. --checkout 时把 Kit 检出（detached）到目标 commit（要求 Kit 工作树干净）
#   3. 核对宿主锁文件 NextFramePlayerKit.lock.json（如存在）
#   4. 导出宿主开关变量指向 Kit 目录，执行 swift build + 回归测试
#   5. --write-lock 时在测试通过后把本次锁定的版本/commit 写入宿主锁文件
#
# 退出码: 0 成功；非 0 表示校验或回归失败。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
DEFAULT_KIT=$(cd "$SCRIPT_DIR/.." && pwd)

HOST="" ENV_VAR="" KIT="$DEFAULT_KIT" TO="" TEST_CMD="swift test --disable-sandbox"
DO_CHECKOUT=0 WRITE_LOCK=0 SKIP_TEST=0 FORCE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --host)      HOST="$2"; shift 2 ;;
        --env)       ENV_VAR="$2"; shift 2 ;;
        --kit)       KIT="$2"; shift 2 ;;
        --to)        TO="$2"; shift 2 ;;
        --test-cmd)  TEST_CMD="$2"; shift 2 ;;
        --checkout)  DO_CHECKOUT=1; shift ;;
        --write-lock) WRITE_LOCK=1; shift ;;
        --skip-test) SKIP_TEST=1; shift ;;
        --force)     FORCE=1; shift ;;
        -h|--help)   sed -n '2,17p' "$0"; exit 0 ;;
        *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
done

[[ -n "$HOST" && -n "$ENV_VAR" ]] || { echo "错误: 必须提供 --host 与 --env（见 --help）" >&2; exit 2; }
[[ -d "$HOST/.git" || -f "$HOST/.git" ]] || { echo "错误: 宿主路径不是 git 仓库: $HOST" >&2; exit 2; }
[[ -f "$KIT/KitVersion.json" ]] || { echo "错误: $KIT 下未找到 KitVersion.json" >&2; exit 2; }

MANIFEST="$KIT/KitVersion.json"
LOCK_NAME="NextFramePlayerKit.lock.json"

# ---------- 1. 解析目标版本 ----------
if [[ -z "$TO" ]]; then
    TO=$(python3 -c "import json;print(json.load(open('$MANIFEST'))['version'])")
    echo "[1/5] 未指定 --to，使用清单版本: $TO"
fi
if git -C "$KIT" rev-parse -q --verify "refs/tags/Kit-v$TO" >/dev/null; then
    TARGET=$(git -C "$KIT" rev-list -n 1 "Kit-v$TO"^{commit})
    echo "[1/5] 目标: Kit $TO → $TARGET"
elif git -C "$KIT" rev-parse -q --verify "refs/tags/Kit-$TO" >/dev/null; then
    TARGET=$(git -C "$KIT" rev-list -n 1 "Kit-$TO"^{commit})
    echo "[1/5] 目标: Kit $TO → $TARGET"
elif git -C "$KIT" cat-file -e "$TO^{commit}" 2>/dev/null; then
    TARGET=$(git -C "$KIT" rev-parse "$TO^{commit}")
    echo "[1/5] 目标: commit $TARGET"
else
    echo "错误: 无法解析目标版本 \"$TO\"（既不是 Kit-* 标签版本也不是有效 commit）" >&2
    exit 2
fi

# ---------- 2. 检出 Kit ----------
KIT_ORIGINAL=$(git -C "$KIT" rev-parse HEAD)
if [[ "$DO_CHECKOUT" == "1" ]]; then
    if [[ -n "$(git -C "$KIT" status --porcelain)" ]]; then
        echo "错误: Kit 工作树不干净，无法 --checkout。请先提交或 stash。" >&2
        exit 1
    fi
    if [[ "$KIT_ORIGINAL" != "$TARGET" ]]; then
        git -C "$KIT" checkout --detach "$TARGET" >/dev/null
        echo "[2/5] Kit 已检出到 ${TARGET}（原 HEAD: ${KIT_ORIGINAL}，可用 git checkout main 恢复）"
    else
        echo "[2/5] Kit 已在目标 commit"
    fi
else
    echo "[2/5] 未启用 --checkout，使用 Kit 当前工作树（HEAD ${KIT_ORIGINAL:0:9}）"
fi
CURRENT_KIT=$(git -C "$KIT" rev-parse HEAD)
if [[ "$CURRENT_KIT" != "$TARGET" ]]; then
    echo "错误: Kit 当前 HEAD ($CURRENT_KIT) 与目标 ($TARGET) 不一致。" >&2
    echo "      请使用 --checkout，或手动把 Kit 检出到目标 commit 后重试。" >&2
    exit 1
fi

# ---------- 3. 宿主锁文件核对 ----------
HOST_LOCK="$HOST/$LOCK_NAME"
if [[ -f "$HOST_LOCK" ]]; then
    LOCK_VERSION=$(python3 -c "import json;print(json.load(open('$HOST_LOCK')).get('kitVersion','?'))")
    LOCK_COMMIT=$(python3 -c "import json;print(json.load(open('$HOST_LOCK')).get('kitCommit','?'))")
    if [[ "$LOCK_COMMIT" == "$TARGET" ]]; then
        echo "[3/5] 宿主锁文件一致: Kit $LOCK_VERSION ($LOCK_COMMIT)"
    elif [[ "$FORCE" == "1" ]]; then
        echo "[3/5] ⚠️ 宿主锁文件为 Kit $LOCK_VERSION ($LOCK_COMMIT)，与目标不同；--force 继续"
    else
        echo "错误: 宿主锁文件锁定 Kit ${LOCK_COMMIT}，与目标 ${TARGET} 不同。" >&2
        echo "      确认要升级请加 --force；成功后用 --write-lock 更新锁文件。" >&2
        exit 1
    fi
else
    echo "[3/5] 宿主暂无锁文件（试点期正常）；回归通过后可用 --write-lock 建立 $LOCK_NAME"
fi

# ---------- 4. 构建与回归 ----------
export "$ENV_VAR=$KIT"
echo "[4/5] 已导出 $ENV_VAR=$KIT"
if [[ "$SKIP_TEST" == "1" ]]; then
    echo "[4/5] --skip-test：跳过构建与回归"
else
    HOST_LOG=$(mktemp -t kithost-upgrade.XXXXXX.log)
    echo "[4/5] 在宿主执行: swift build && $TEST_CMD  （日志: ${HOST_LOG}）"
    (
        cd "$HOST"
        swift build 2>&1
        $TEST_CMD 2>&1
    ) | tee "$HOST_LOG" | tail -20
    echo "      完整日志: $HOST_LOG"
fi

# ---------- 5. 写锁文件 ----------
if [[ "$WRITE_LOCK" == "1" ]]; then
    [[ "$SKIP_TEST" == "1" ]] && { echo "错误: --write-lock 需回归实际通过，不能与 --skip-test 同用" >&2; exit 2; }
    TODAY=$(date +%F)
    python3 - "$HOST_LOCK" "$TO" "$TARGET" "$TODAY" <<'EOF'
import json, sys, os
path, version, commit, date = sys.argv[1:5]
data = {}
if os.path.exists(path):
    try: data = json.load(open(path))
    except Exception: data = {}
data.update({
    "kitVersion": version,
    "kitCommit": commit,
    "verifiedAt": date,
    "regression": "kit-host-upgrade.sh 全流程通过（构建+回归）",
})
json.dump(data, open(path, "w"), ensure_ascii=False, indent=2)
open(path, "a").write("\n")
EOF
    echo "[5/5] 已写入宿主锁文件: $HOST_LOCK"
else
    echo "[5/5] 未写锁文件（加 --write-lock 可在回归通过后锁定本次版本）"
fi

echo
echo "✅ 宿主升级校验完成: $(basename "$HOST") @ Kit $TO ($TARGET)"