#!/bin/bash
# Verify a frozen commit, and optionally its final tag, from fresh source archives.
set -euo pipefail
cd "$(dirname "$0")/.."
contents_only=0
if [[ ${1:-} == --contents-only ]]; then
    contents_only=1
    shift
fi
[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: bash Scripts/check-kit-license-archive.sh [--contents-only] COMMIT [TAG]" >&2; exit 2; }
commit=$(git rev-parse --verify "$1^{commit}")
if [[ $# == 2 ]]; then
    tag_commit=$(git rev-parse --verify "refs/tags/$2^{commit}")
    [[ "$commit" == "$tag_commit" ]] || { echo "Tag does not point to the frozen commit" >&2; exit 1; }
fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/kit-license.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export CLANG_MODULE_CACHE_PATH="$tmp/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$tmp/module-cache"
kit_product=$(git show "$commit:Package.swift" | python3 -B Scripts/kit_identity.py --product -)
kit_package=${kit_product%Kit}
kit_bundle="${kit_package}_${kit_product}.bundle"
paths=(LICENSE Vendor/MediaPlayback/LICENSE "Sources/$kit_product/Resources/Tabler/LICENSE.txt")
# 4c35d948 records the reviewed copyright-holder change, not a license change.
# The old frozen native source still uses its original, distinct MIT text.
license_change=4c35d948b3630e4d762d626a141ca01674051244
if git merge-base --is-ancestor "$license_change" "$commit"; then
    root_hash=cfaf4a8eaae3d978ee9bc423b92309d66248c6c9c5347de64e813af42dc71183
else
    [[ $? == 1 ]] || { echo "Cannot determine reviewed license history" >&2; exit 1; }
    root_hash=9a8973713783f62e8ce62c983da5b9c2d582e6dfb53d255f1c6cd54532c4a066
fi
hashes=("$root_hash" 21c072dbb752e80cdc214f016bb6c9294705e7183fa453714e2afca52a1084b2 b740a1d46122672da62833e97f7e7c8a13fa85cbc7445b584b297cc00dde93db)
refs=("$commit")
[[ $# == 1 ]] || refs+=("refs/tags/$2")
index=0
for ref in "${refs[@]}"; do
    index=$((index + 1))
    dest="$tmp/archive-$index"
    mkdir -p "$dest"
    git archive --format=tar --prefix="$kit_package/" "$ref" > "$tmp/source-$index.tar"
    tar -xf "$tmp/source-$index.tar" -C "$dest"
    src="$dest/$kit_package"
    for i in 0 1 2; do
        path=${paths[$i]}
        git cat-file -e "$ref:$path" 2>/dev/null || { echo "Missing in $ref: $path" >&2; exit 1; }
        [[ -f "$src/$path" && ! -L "$src/$path" ]] || { echo "Missing from archive: $path" >&2; exit 1; }
        git show "$ref:$path" > "$tmp/expected"
        cmp -s "$tmp/expected" "$src/$path" || { echo "Archive differs from commit: $path" >&2; exit 1; }
        actual=$(shasum -a 256 "$src/$path" | awk '{print $1}')
        [[ "$actual" == "${hashes[$i]}" ]] || { echo "Unexpected license content: $path ($actual); review and update the check" >&2; exit 1; }
        echo "$ref: $path $actual"
    done
    if [[ "$contents_only" == 1 ]]; then
        echo "Verified frozen archive license contents: $ref"
        continue
    fi
    host="$tmp/host-$index"
    mkdir -p "$host/Sources/LicenseHost"
    cat > "$host/Package.swift" <<EOF
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "LicenseHost", platforms: [.macOS(.v13)], dependencies: [.package(path: "../archive-$index/$kit_package")], targets: [.executableTarget(name: "LicenseHost", dependencies: [.product(name: "$kit_product", package: "$kit_package")])])
EOF
    cat > "$host/Sources/LicenseHost/main.swift" <<EOF
import $kit_product
@main struct LicenseHost {
    @MainActor static func main() {
        let session = PlaybackSession()
        session.close()
        print("Kit session opened and closed")
    }
}
EOF
    swift build --package-path "$host" --disable-sandbox --configuration release -debug-info-format none
    bin=$(swift build --package-path "$host" --disable-sandbox --configuration release -debug-info-format none --show-bin-path)
    "$bin/LicenseHost"
    # Model an offline host distribution; SwiftPM does not copy both source licenses.
    dist="$tmp/distribution-$index"
    mkdir -p "$dist/Licenses"
    cp "$bin/LicenseHost" "$dist/"
    cp -R "$bin/$kit_bundle" "$dist/"
    cp "$src/${paths[0]}" "$dist/Licenses/NextFramePlayer-MIT.txt"
    cp "$src/${paths[1]}" "$dist/Licenses/MediaPlayback-MIT.txt"
    cp "$src/${paths[2]}" "$dist/Licenses/Tabler-MIT.txt"
    (cd "$dist" && zip -qr "$tmp/host-$index.zip" .)
    mkdir "$tmp/unpacked-$index"
    unzip -q "$tmp/host-$index.zip" -d "$tmp/unpacked-$index"
    for i in 0 1 2; do
        names=(NextFramePlayer-MIT.txt MediaPlayback-MIT.txt Tabler-MIT.txt)
        cmp -s "$src/${paths[$i]}" "$tmp/unpacked-$index/Licenses/${names[$i]}" || { echo "Host distribution license missing or changed: ${names[$i]}" >&2; exit 1; }
    done
    cmp -s "$src/${paths[2]}" "$tmp/unpacked-$index/$kit_bundle/Contents/Resources/Tabler/LICENSE.txt" || { echo "Kit resource bundle is missing the Tabler license" >&2; exit 1; }
    "$tmp/unpacked-$index/LicenseHost"
    echo "Verified archive and independent SwiftPM host distribution: $ref"
done
