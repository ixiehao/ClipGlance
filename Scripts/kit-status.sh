#!/bin/bash
# kit-status.sh — 显示 NextFramePlayerKit 版本状态与宿主锁定情况。
# 用法: Scripts/kit-status.sh [Kit仓库路径]   （默认: 脚本所在仓库）
set -euo pipefail

KIT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$KIT"

if [[ ! -f KitVersion.json ]]; then
    echo "错误: $KIT 下未找到 KitVersion.json" >&2
    exit 1
fi

MANIFEST="$KIT/KitVersion.json"
VERSION=$(python3 -c "import json;print(json.load(open('$MANIFEST'))['version'])")
TAG=$(python3 -c "import json;print(json.load(open('$MANIFEST'))['tag'])")
BASELINE=$(python3 -c "import json;print(json.load(open('$MANIFEST'))['baselineCommit'])")

HEAD_SHA=$(git rev-parse HEAD)
DIRTY=$(git status --porcelain -- Sources Vendor | head -1)

echo "== NextFramePlayerKit 版本状态 =="
echo "清单版本:     $VERSION  (标签 $TAG)"
echo "冻结基线:     $BASELINE"
echo "当前 HEAD:    $HEAD_SHA"
if [[ -n "$DIRTY" ]]; then
    echo "Kit 源码状态: ⚠️  Sources/Vendor 存在未提交改动"
elif [[ "$HEAD_SHA" == "$BASELINE" ]]; then
    echo "Kit 源码状态: ✅ 与 $TAG 基线完全一致"
else
    KITDIFF=$(git diff --stat "$BASELINE" HEAD -- Sources/NextFramePlayerKit Vendor | tail -1)
    if [[ -z "$KITDIFF" ]]; then
        echo "Kit 源码状态: ✅ Kit 源码与 $TAG 基线一致（HEAD 差异仅在文档/脚本/清单）"
    else
        echo "Kit 源码状态: ⚠️ 相对 $TAG 基线已变动:"
        echo "  $KITDIFF"
        echo "  → 发布新 Kit 版本前须完成全部宿主回归，见 docs/Kit接入与更新规范.md"
    fi
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    TAGGED=$(git rev-list -n 1 "$TAG"^{commit})
    if [[ "$TAGGED" == "$BASELINE" ]]; then
        echo "标签校验:     ✅ $TAG 指向冻结基线"
    else
        echo "标签校验:     ⚠️ $TAG 指向 ${TAGGED}，与清单基线不符"
    fi
else
    echo "标签校验:     ⚠️ 标签 $TAG 不存在"
fi

echo
echo "== 已登记宿主（KitVersion.json integratedHosts）=="
python3 - "$MANIFEST" <<'EOF'
import json, sys
data = json.load(open(sys.argv[1]))
for h in data.get("integratedHosts", []):
    print(f"  {h['host']:<14} 分支 {h['branch']}  宿主提交 {h['commit'][:9]}  Kit {h['kitCommit'][:9]}  开关 {h['env']}")
EOF