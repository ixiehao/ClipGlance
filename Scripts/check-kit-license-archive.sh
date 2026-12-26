#!/bin/bash
# Verify a frozen commit, and optionally its final tag, from fresh source archives.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: bash Scripts/check-kit-license-archive.sh COMMIT [TAG]" >&2; exit 2; }
commit=$(git rev-parse --verify "$1^{commit}")
if [[ $# == 2 ]]; then
    tag_commit=$(git rev-parse --verify "refs/tags/$2^{commit}")
    [[ "$commit" == "$tag_commit" ]] || { echo "Tag does not point to the frozen commit" >&2; exit 1; }
fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/kit-license.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export CLANG_MODULE_CACHE_PATH="$tmp/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$tmp/module-cache"
paths=(LICENSE Vendor/MediaPlayback/LICENSE Sources/NextFramePlayerKit/Resources/Tabler/LICENSE.txt)
hashes=(9a8973713783f62e8ce62c983da5b9c2d582e6dfb53d255f1c6cd54532c4a066 21c072dbb752e80cdc214f016bb6c9294705e7183fa453714e2afca52a1084b2 b740a1d46122672da62833e97f7e7c8a13fa85cbc7445b584b297cc00dde93db)
refs=("$commit")
[[ $# == 1 ]] || refs+=("refs/tags/$2")
index=0
for ref in "${refs[@]}"; do
    index=$((index + 1))
    dest="$tmp/archive-$index"
    mkdir -p "$dest"
    git archive --format=tar --prefix=NextFramePlayer/ "$ref" > "$tmp/source-$index.tar"
    tar -xf "$tmp/source-$index.tar" -C "$dest"
    src="$dest/NextFramePlayer"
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
    host="$tmp/host-$index"
    mkdir -p "$host/Sources/LicenseHost"
    cat > "$host/Package.swift" <<'EOF'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "LicenseHost", platforms: [.macOS(.v13)], dependencies: [.package(path: "../archive-PLACEHOLDER/NextFramePlayer")], targets: [.executableTarget(name: "LicenseHost", dependencies: [.product(name: "NextFramePlayerKit", package: "NextFramePlayer")])])
EOF
    sed -i '' "s/archive-PLACEHOLDER/archive-$index/" "$host/Package.swift"
    cat > "$host/Sources/LicenseHost/main.swift" <<'EOF'
import NextFramePlayerKit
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
    cp -R "$bin/NextFramePlayer_NextFramePlayerKit.bundle" "$dist/"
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
    cmp -s "$src/${paths[2]}" "$tmp/unpacked-$index/NextFramePlayer_NextFramePlayerKit.bundle/Contents/Resources/Tabler/LICENSE.txt" || { echo "Kit resource bundle is missing the Tabler license" >&2; exit 1; }
    "$tmp/unpacked-$index/LicenseHost"
    echo "Verified archive and independent SwiftPM host distribution: $ref"
done
