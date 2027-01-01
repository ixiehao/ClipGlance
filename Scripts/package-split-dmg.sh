#!/bin/bash
# Create a signed DMG around a previously notarized standalone player App.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 4 ]]; then
    echo "Usage: $0 arm64|x86_64 notarized-app.dirs output.dmg signing-identity" >&2
    exit 2
fi
arch=$1
app=$2
output=$3
identity=$4
case "$arch" in arm64|x86_64) ;; *) exit 2 ;; esac
[[ ! -e "$output" && -d "$app" && -x .build/dmg-tools/bin/python3 ]]
[[ "$(lipo -archs "$app/Contents/MacOS/NextFramePlayer")" == "$arch" ]]
xcrun stapler validate "$app"
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
product=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist")
app_name=$(basename "$app")
work=$(mktemp -d "$PWD/.build/split-dmg.XXXXXX")
created_mount=""
cleanup() {
    if [[ -n "$created_mount" ]]; then hdiutil detach "$created_mount" -quiet || return; fi
    rm -rf "$work"
}
trap cleanup EXIT
swift Scripts/create-dmg-background.swift "$work/background.png" "$arch" notarized
.build/dmg-tools/bin/python3 -m dmgbuild -s Scripts/dmg-settings.py -D app="$app" -D background="$work/background.png" "$product $version $arch Installer" "$output"
codesign --force --sign "$identity" --timestamp "$output"
codesign --verify --verbose=2 "$output"
hdiutil verify "$output"
created_mount="$work/mount"
mkdir "$created_mount"
hdiutil attach -readonly -noverify -noautoopen -mountpoint "$created_mount" "$output" >/dev/null
.build/dmg-tools/bin/python3 Scripts/verify_dmg_layout.py "$created_mount" "$app_name"
swift Scripts/verify-dmg-label-contrast.swift "$created_mount/.background.png"
codesign --verify --deep --strict "$created_mount/$app_name"
xcrun stapler validate "$created_mount/$app_name"
[[ "$(lipo -archs "$created_mount/$app_name/Contents/MacOS/NextFramePlayer")" == "$arch" ]]
[[ -f "$created_mount/$app_name/Contents/Resources/CompatibilityEngine.json" ]]
hdiutil detach "$created_mount" -quiet
created_mount=""
[[ $(stat -f '%z' "$output") -le 2000000 ]]
echo "SPLIT_DMG_READY $arch $(stat -f '%z' "$output") $output"
