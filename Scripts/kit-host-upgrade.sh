#!/bin/bash
# kit-host-upgrade.sh — 统一校验并更新 ClipGlanceKit / 历史 Kit 宿主版本锁。
# 用法:
#   Scripts/kit-host-upgrade.sh --host <宿主仓库> --env <Kit开关变量> \
#       [--kit <Kit仓库>] [--to <版本号|标签|commit>] \
#       [--build-cmd "<构建命令>"] [--test-cmd "<测试命令>"] [--log <日志路径>] \
#       [--checkout] [--write-lock] [--skip-test] [--force]
#
# --checkout 从目标 commit 创建临时独立源码快照，保持共享 Kit 工作树不变。
# 默认使用实际输入与冻结基线相同的现有 Kit 工作树，以复用 SwiftPM 构建缓存。
# --write-lock 仅在构建和回归均成功后原子更新锁文件。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
DEFAULT_KIT=$(cd "$SCRIPT_DIR/.." && pwd)
HOST="" ENV_VAR="" KIT="$DEFAULT_KIT" TO="" HOST_LOG=""
BUILD_CMD="swift build --disable-sandbox --manifest-cache local"
TEST_CMD="swift test --disable-sandbox --manifest-cache local"
DO_CHECKOUT=0 WRITE_LOCK=0 SKIP_TEST=0 FORCE=0
SNAPSHOT_DIR=""
RESOLVED_MANIFEST=""

fail() { printf '错误: %s\n' "$1" >&2; exit 1; }
cleanup() {
    if [[ -n "$RESOLVED_MANIFEST" ]]; then rm -f "$RESOLVED_MANIFEST"; fi
    if [[ -n "$SNAPSHOT_DIR" ]]; then rm -rf "$SNAPSHOT_DIR"; fi
}
trap cleanup EXIT

while [[ $# -gt 0 ]]; do
    case "$1" in
        --host|--env|--kit|--to|--build-cmd|--test-cmd|--log)
            [[ $# -ge 2 && -n "$2" ]] || fail "$1 需要参数"
            case "$1" in
                --host) HOST="$2" ;; --env) ENV_VAR="$2" ;; --kit) KIT="$2" ;;
                --to) TO="$2" ;; --build-cmd) BUILD_CMD="$2" ;; --test-cmd) TEST_CMD="$2" ;;
                --log) HOST_LOG="$2" ;;
            esac
            shift 2 ;;
        --checkout) DO_CHECKOUT=1; shift ;;
        --write-lock) WRITE_LOCK=1; shift ;;
        --skip-test) SKIP_TEST=1; shift ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) fail "未知参数: $1" ;;
    esac
done

[[ -n "$HOST" && -n "$ENV_VAR" ]] || fail "必须提供 --host 与 --env（见 --help）"
[[ "$ENV_VAR" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || fail "无效的环境变量名: $ENV_VAR"
[[ "$WRITE_LOCK" != 1 || "$SKIP_TEST" != 1 ]] || fail "--write-lock 不能与 --skip-test 同用"
HOST=$(cd "$HOST" && pwd -P) || fail "宿主目录不可访问"
KIT=$(cd "$KIT" && pwd -P) || fail "Kit 目录不可访问"
[[ "$(git -C "$HOST" rev-parse --show-toplevel 2>/dev/null)" == "$HOST" ]] || fail "宿主路径不是仓库根目录: $HOST"
[[ "$(git -C "$KIT" rev-parse --show-toplevel 2>/dev/null)" == "$KIT" ]] || fail "Kit 路径不是仓库根目录: $KIT"
[[ "$HOST" != "$KIT" ]] || fail "宿主与 Kit 应为两个独立仓库"

# 当前脚本所在控制仓的清单可以晚于被检出的冻结源码标签。
MANIFEST="$KIT/KitVersion.json"
[[ -f "$MANIFEST" ]] || MANIFEST="$DEFAULT_KIT/KitVersion.json"
HOST_LOCK=$(python3 -B "$SCRIPT_DIR/kit_identity.py" --lock "$HOST") || fail "无法选择唯一宿主锁"
HOST_REPOSITORY=$(git -C "$HOST" config --get remote.origin.url || true)
POLICY=$(python3 -B "$SCRIPT_DIR/kit_update_policy.py" --manifest "$MANIFEST" --lock "$HOST_LOCK" --repository "$HOST_REPOSITORY") || fail "无法校验宿主 Kit 更新通道"
CHANNEL=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["channel"])' <<< "$POLICY")
NATIVE_SNAPSHOT=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["nativeSnapshot"] or "")' <<< "$POLICY")
if [[ "$CHANNEL" == native ]]; then
    APPROVED=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["baseline"]["baselineCommit"])' <<< "$POLICY")
    APPROVED_VERSION=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["baseline"]["version"])' <<< "$POLICY")
fi
if [[ -z "$TO" ]]; then
    TO=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["baseline"]["version"])' <<< "$POLICY")
    if [[ -n "$NATIVE_SNAPSHOT" ]]; then
        if git -C "$KIT" merge-base --is-ancestor "$NATIVE_SNAPSHOT" "$APPROVED"; then
            :
        elif [[ "$?" == 1 ]]; then
            TO="$NATIVE_SNAPSHOT"
            printf '原生通道批准版本尚未包含宿主固定快照，继续验证现有快照。\n'
        else
            fail "无法核对原生快照与批准基线的提交关系"
        fi
    fi
fi

# ---------- 1. 解析目标与规范版本号 ----------
VERSION_INPUT=${TO#Kit-}
VERSION_INPUT=${VERSION_INPUT#v}
TARGET="" TAG="" VERSION=""
if [[ "$VERSION_INPUT" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]]; then
    for candidate in "Kit-v$VERSION_INPUT" "Kit-$VERSION_INPUT"; do
        if resolved=$(git -C "$KIT" rev-parse --verify --quiet "refs/tags/${candidate}^{commit}"); then
            [[ -z "$TARGET" || "$TARGET" == "$resolved" ]] || fail "同一版本的两个标签指向不同提交"
            if [[ -z "$TARGET" ]]; then TARGET="$resolved"; TAG="$candidate"; fi
        fi
    done
    [[ -n "$TARGET" ]] || fail "未找到 Kit 版本 $VERSION_INPUT 对应标签"
    VERSION="$VERSION_INPUT"
else
    TARGET=$(git -C "$KIT" rev-parse --verify --quiet --end-of-options "${TO}^{commit}") || fail "无法解析目标: $TO"
    # 裸提交如果已有模块标签，锁文件仍使用统一的版本号。
    while IFS= read -r candidate; do
        [[ "$candidate" =~ ^Kit-v?([0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?)$ ]] || continue
        candidate_version=${BASH_REMATCH[1]}
        [[ -z "$VERSION" || "$VERSION" == "$candidate_version" ]] || fail "目标提交对应多个 Kit 版本，请明确指定 --to 版本号"
        VERSION="$candidate_version"
        if [[ -z "$TAG" || "$candidate" == Kit-v* ]]; then TAG="$candidate"; fi
    done < <(git -C "$KIT" tag --points-at "$TARGET")
    [[ -n "$VERSION" ]] || VERSION="unversioned"
fi
if [[ "$CHANNEL" == native ]]; then
    if [[ -n "$NATIVE_SNAPSHOT" && "$TARGET" == "$NATIVE_SNAPSHOT" && "$VERSION" == unversioned ]]; then
        : # A registered untagged snapshot remains eligible for validation at its exact commit.
    else
        [[ "$TARGET" == "$APPROVED" && "$VERSION" == "$APPROVED_VERSION" ]] || fail "宿主使用轻量原生 Kit 通道，仅允许已批准的 Kit $APPROVED_VERSION ($APPROVED)；--force 不改变通道"
        if [[ -n "$NATIVE_SNAPSHOT" ]]; then
            git -C "$KIT" merge-base --is-ancestor "$NATIVE_SNAPSHOT" "$TARGET" || fail "批准的原生 Kit 不包含宿主固定快照，禁止降级或不明分支切换"
        fi
    fi
    [[ -z "$(git -C "$KIT" ls-tree --name-only "$TARGET" Sources/NextFramePlayerCompatibilityCore CompatibilityRuntime)" ]] || fail "原生通道目标包含兼容引擎组件"
fi
PRODUCT=$(git -C "$KIT" show "$TARGET:Package.swift" | python3 -B "$SCRIPT_DIR/kit_identity.py" --product -) || fail "无法识别目标 Package.swift 的实际 Kit product"
if [[ "$VERSION" != unversioned ]]; then
    case "$VERSION" in
        0.*) [[ "$PRODUCT" == NextFramePlayerKit ]] || fail "0.x 冻结版本必须保留历史 Kit product" ;;
        *) [[ "$PRODUCT" == ClipGlanceKit ]] || fail "1.x 及以后冻结版本必须使用 ClipGlanceKit product" ;;
    esac
fi
printf '[1/5] 目标 Kit %s%s → %s (%s)\n' "$VERSION" "${TAG:+ ($TAG)}" "$TARGET" "$PRODUCT"

# ---------- 2. 校验冻结输入或生成独立快照 ----------
KIT_INPUTS=(Package.swift Package.resolved Sources/NextFramePlayerKit Sources/ClipGlanceKit Sources/NextFramePlayerCompatibilityCore CompatibilityRuntime Scripts/stage-compatibility-runtime.py Vendor)
KIT_SOURCE="$KIT"
if [[ "$DO_CHECKOUT" == 1 ]]; then
    SNAPSHOT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nextframe-kit-source.XXXXXX")
    KIT_SOURCE="$SNAPSHOT_DIR/${PRODUCT%Kit}"
    mkdir "$KIT_SOURCE"
    git -C "$KIT" archive "$TARGET" | tar -xf - -C "$KIT_SOURCE"
    printf '[2/5] 已创建目标源码快照（共享工作树未切换）: %s\n' "$KIT_SOURCE"
else
    [[ -z "$(git -C "$KIT" status --porcelain -- "${KIT_INPUTS[@]}")" ]] || fail "Kit 构建输入存在未提交改动，请使用 --checkout 复验冻结版本"
    git -C "$KIT" diff --quiet "$TARGET" HEAD -- "${KIT_INPUTS[@]}" || fail "Kit 构建输入与目标不同，请使用 --checkout 复验冻结版本"
    printf '[2/5] Kit 构建输入与冻结目标完全一致，使用现有工作树: %s\n' "$KIT_SOURCE"
fi

# ---------- 3. 核对宿主锁文件 ----------
HOST_HEAD=$(git -C "$HOST" rev-parse HEAD)
# The lock attests the source commit. A commit containing only this lock does
# not change that source or force an endless sequence of new lock commits.
HOST_COMMIT=$(git -C "$HOST" log -1 --format=%H -- . ':(exclude)NextFramePlayerKit.lock.json' ':(exclude)ClipGlanceKit.lock.json')
if [[ "$WRITE_LOCK" == 1 ]]; then
    [[ -z "$(git -C "$HOST" status --porcelain -- . ':(exclude)NextFramePlayerKit.lock.json' ':(exclude)ClipGlanceKit.lock.json')" ]] ||
        fail "宿主有未提交的源码或配置；可先完成回归，提交后再写入版本锁"
fi
if [[ -f "$HOST_LOCK" ]]; then
    LOCK_COMMIT=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert isinstance(d,dict); print(d["kitCommit"])' "$HOST_LOCK") || fail "锁文件格式无效: $HOST_LOCK"
    if [[ "$LOCK_COMMIT" == "$TARGET" ]]; then
        printf '[3/5] 宿主锁文件与目标一致: %s\n' "$LOCK_COMMIT"
    elif [[ "$FORCE" == 1 ]]; then
        printf '[3/5] 已明确升级旧锁 %s 到 %s\n' "$LOCK_COMMIT" "$TARGET"
    else
        fail "锁文件指向 ${LOCK_COMMIT}；明确升级到 $TARGET 时请加 --force"
    fi
else
    printf '[3/5] 宿主尚无版本锁，回归通过后可创建。\n'
fi

# ---------- 4. 构建和回归 ----------
export "$ENV_VAR=$KIT_SOURCE"
printf '[4/5] 已导出 %s=%s\n' "$ENV_VAR" "$KIT_SOURCE"
if [[ "$SKIP_TEST" == 1 ]]; then
    printf '[4/5] --skip-test：仅校验版本及锁文件。\n'
else
    if [[ -z "$HOST_LOG" ]]; then
        HOST_LOG=$(mktemp "${TMPDIR:-/tmp}/kithost-upgrade.XXXXXX")
    else
        mkdir -p "$(dirname "$HOST_LOG")"
        HOST_LOG=$(cd "$(dirname "$HOST_LOG")" && pwd -P)/$(basename "$HOST_LOG")
    fi
    [[ "$HOST_LOG" != "$HOST/NextFramePlayerKit.lock.json" && "$HOST_LOG" != "$HOST/ClipGlanceKit.lock.json" ]] || fail "日志路径不能与版本锁相同"
    # 默认缓存放在宿主工作区内，避免访问未授权的用户全局缓存目录。
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$HOST/.build/kit-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"
    mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
    printf '[4/5] 构建：%s\n      回归：%s\n      日志：%s\n' "$BUILD_CMD" "$TEST_CMD" "$HOST_LOG"
    printf 'Kit %s (%s), commit %s\n宿主源码 %s\nKit 路径 %s\n构建 %s\n回归 %s\n' \
        "$VERSION" "$TAG" "$TARGET" "$HOST_COMMIT" "$KIT_SOURCE" "$BUILD_CMD" "$TEST_CMD" > "$HOST_LOG"
    # Verify the manifest actually selects this exact local product. An ignored
    # or misspelled environment variable must never certify the no-Kit build.
    RESOLVED_MANIFEST=$(mktemp "${TMPDIR:-/tmp}/kithost-manifest.XXXXXX")
    if ! (cd "$HOST" && swift package --disable-sandbox --manifest-cache local dump-package) > "$RESOLVED_MANIFEST" 2>> "$HOST_LOG"; then
        fail "无法求值宿主 SwiftPM 清单"
    fi
    python3 - "$RESOLVED_MANIFEST" "$KIT_SOURCE" "$PRODUCT" <<'MANIFEST_CHECK' | tee -a "$HOST_LOG" || fail "宿主未启用指定 Kit 路径及 product；请核对 --env 和 Package.swift"
import json, pathlib, sys
package = json.loads(pathlib.Path(sys.argv[1]).read_text())
expected = pathlib.Path(sys.argv[2]).resolve()
identities = {dependency["identity"].lower()
              for item in package.get("dependencies", [])
              for dependency in item.get("fileSystem", [])
              if pathlib.Path(dependency["path"]).resolve() == expected}
products = [entry["product"] for target in package.get("targets", [])
            for entry in target.get("dependencies", []) if "product" in entry]
selected = {product[0] for product in products if len(product) > 1
            and product[0] in ("NextFramePlayerKit", "ClipGlanceKit")
            and isinstance(product[1], str) and product[1].lower() in identities}
if selected != {sys.argv[3]}:
    raise SystemExit(1)
print(f"[4/5] SwiftPM 已实际解析冻结 Kit 路径和 {sys.argv[3]} product")
MANIFEST_CHECK
    if ! (cd "$HOST" && bash -c "$BUILD_CMD" && bash -c "$TEST_CMD") 2>&1 | tee -a "$HOST_LOG" | tail -20; then
        fail "构建或回归失败，保留原版本锁；完整日志 $HOST_LOG"
    fi
    [[ "$(git -C "$HOST" rev-parse HEAD)" == "$HOST_HEAD" ]] || fail "宿主 HEAD 在回归期间变化，无法写入本次版本锁"
    if [[ "$WRITE_LOCK" == 1 ]]; then
        [[ -z "$(git -C "$HOST" status --porcelain -- . ':(exclude)NextFramePlayerKit.lock.json' ':(exclude)ClipGlanceKit.lock.json')" ]] ||
            fail "宿主源码或配置在回归期间变化，保留原版本锁"
    fi
    if [[ "$DO_CHECKOUT" == 0 ]]; then
        [[ -z "$(git -C "$KIT" status --porcelain -- "${KIT_INPUTS[@]}")" ]] &&
            git -C "$KIT" diff --quiet "$TARGET" HEAD -- "${KIT_INPUTS[@]}" || fail "Kit 构建输入在回归期间变化"
    fi
    printf '      完整日志: %s\n' "$HOST_LOG"
fi

# ---------- 5. 原子更新宿主锁 ----------
if [[ "$WRITE_LOCK" == 1 ]]; then
    [[ "$(python3 -B "$SCRIPT_DIR/kit_identity.py" --lock "$HOST")" == "$HOST_LOCK" ]] || fail "宿主锁文件身份在回归期间变化"
    python3 - "$HOST_LOCK" "$VERSION" "$TARGET" "$TAG" "$HOST_COMMIT" "$(date +%F)" <<'PY'
import json, os, sys, tempfile
path, version, commit, tag, host, date = sys.argv[1:]
data = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as existing:
        data = json.load(existing)
data.update(kitVersion=version, kitCommit=commit, hostCommit=host,
            verifiedAt=date, regression="kit-host-upgrade.sh 构建与回归通过")
if tag:
    data["kitTag"] = tag
else:
    data.pop("kitTag", None)
with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=os.path.dirname(path),
                                 prefix=".nextframe-lock-", delete=False) as output:
    temporary = output.name
    json.dump(data, output, ensure_ascii=False, indent=2)
    output.write("\n")
try:
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PY
    printf '[5/5] 已写入版本锁: %s\n' "$HOST_LOCK"
else
    printf '[5/5] 未写入版本锁。\n'
fi
printf '\n宿主升级校验完成: %s @ Kit %s (%s)\n' "$(basename "$HOST")" "$VERSION" "$TARGET"
