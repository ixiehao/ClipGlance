#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/module-cache}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
arch="${1:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Use arm64 or x86_64" >&2; exit 1 ;; esac
app_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' Packaging/Info.plist)"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' Packaging/Info.plist)"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Packaging/Info.plist)"
swift build --disable-sandbox --manifest-cache local -c release -debug-info-format none --arch "$arch" --product "$executable"
bin_dir="$(swift build --disable-sandbox --manifest-cache local -c release -debug-info-format none --arch "$arch" --show-bin-path)"
output_dir="dist/$arch"
mkdir -p "$output_dir"
stage="$(mktemp -d "$output_dir/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/$app_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Packaging/Info.plist "$app/Contents/Info.plist"
# 应用图标由 Scripts/make-icon.swift 生成，产物提交在 Packaging/AppIcon.icns。
# 缺失时 cp 会因 set -e 直接失败，避免悄悄打出一个没有图标的包。
cp Packaging/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp "$bin_dir/$executable" "$app/Contents/MacOS/$executable"
# Strip only the staged app executable before signing. Keep the matching
# unstripped SwiftPM build for diagnostics and leave embedded hosts alone.
xcrun strip -x "$app/Contents/MacOS/$executable"
for bundle in "$bin_dir"/*.bundle; do
    if [[ -d "$bundle" ]]; then ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"; fi
done
cp LICENSE "$app/Contents/Resources/NextFramePlayer-MIT.txt"
cp Vendor/MediaPlayback/LICENSE "$app/Contents/Resources/MediaPlayback-MIT.txt"
if [[ -n "${NFP_COMPATIBILITY_ARCHIVE:-}" ]]; then
    python3 Scripts/stage-compatibility-runtime.py "$NFP_COMPATIBILITY_ARCHIVE" "$app"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
destination="$output_dir/$app_name.app"
if [[ -e "$destination" ]]; then
    echo "Existing app preserved: $destination" >&2
    destination="$output_dir/$app_name-Build$build_number.app"
    if [[ -e "$destination" ]]; then destination="$output_dir/$app_name-Build$build_number-$(date +%Y%m%d-%H%M%S).app"; fi
fi
mv "$app" "$destination"
echo "$PWD/$destination"
