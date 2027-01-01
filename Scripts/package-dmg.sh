#!/bin/bash
# Build verifiable drag-to-install DMG images for NextFramePlayer.
#
# One native image per architecture (arm64 = Apple Silicon, x86_64 = Intel).
# The script never overwrites or merges existing artifacts: each target lands
# in dist/ClipGlance-<version>-<platform>/ and a rebuild needs a new
# --output-dir or a removed target directory.
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
readonly project_dir
product_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$project_dir/Packaging/Info.plist")"
readonly product_name
readonly executable_name="NextFramePlayer"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$project_dir/Packaging/Info.plist")"
readonly version
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$project_dir/Packaging/Info.plist")"
readonly build_number
minimum_macos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$project_dir/Packaging/Info.plist")"
case "$minimum_macos" in
  13.0|13.0.0) ;;
  *) printf 'Expected macOS 13.0 in Packaging/Info.plist, found %s\n' "$minimum_macos" >&2; exit 1 ;;
esac

architecture="all"
output_root="$project_dir/dist"
preflight_only=false
usage() {
  printf 'Usage: %s [--arch all|arm64|x86_64] [--output-dir PATH] [--preflight-only]\n' "$0"
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch|--output-dir)
      if [[ $# -lt 2 || -z "$2" ]]; then usage >&2; exit 2; fi
      case "$1" in --arch) architecture="$2" ;; --output-dir) output_root="$2" ;; esac
      shift 2 ;;
    --preflight-only) preflight_only=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
case "$architecture" in
  all) architectures=(arm64 x86_64) ;;
  arm64|x86_64) architectures=("$architecture") ;;
  *) printf 'Unsupported architecture: %s\n' "$architecture" >&2; exit 2 ;;
esac

if [[ -L "$output_root" || ( -e "$output_root" && ! -d "$output_root" ) ]]; then
  printf 'Output must be a real directory: %s\n' "$output_root" >&2; exit 1
fi
mkdir -p "$output_root"
output_root="$(cd "$output_root" && pwd -P)"

platform_for() {
  case "$1" in
    arm64) printf 'Mac-AppleSilicon' ;;
    x86_64) printf 'Mac-Intel' ;;
  esac
}
for target in "${architectures[@]}"; do
  destination="$output_root/$product_name-$version-$(platform_for "$target")"
  if [[ -e "$destination" || -L "$destination" ]]; then
    printf 'Refusing to overwrite existing artifacts: %s\nUse a new --output-dir.\n' "$destination" >&2
    exit 1
  fi
done
if "$preflight_only"; then exit 0; fi

if [[ "$architecture" == all ]]; then
  for target in "${architectures[@]}"; do
    /bin/bash "$project_dir/Scripts/package-dmg.sh" --arch "$target" --output-dir "$output_root"
  done
  exit 0
fi

readonly destination="$output_root/$product_name-$version-$(platform_for "$architecture")"
readonly artifact_name="${destination##*/}"
require_arch="$architecture"
readonly lock_dir="$project_dir/.build/package-dmg.lock"
lock_acquired=false
stage=""
validation_mount=""
readonly volume_name="$product_name $version $architecture Installer"
readonly packaging_env="$project_dir/.build/dmg-tools"

cleanup() {
  if [[ -n "$validation_mount" ]]; then
    if ! hdiutil detach "$validation_mount" -quiet; then
      printf 'Installer is still mounted; preserving staging files %s and lock %s\n' "$stage" "$lock_dir" >&2
      return
    fi
    rmdir "$validation_mount" 2>/dev/null || true
  fi
  if [[ -n "$stage" ]]; then
    rm -rf "$stage"
  fi
  if "$lock_acquired"; then
    rm -f "$lock_dir/pid" 2>/dev/null || true
    rmdir "$lock_dir" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$project_dir/.build"
if ! mkdir "$lock_dir" 2>/dev/null; then
  # A previous run may have been interrupted after publishing, or a sandboxed
  # shell may not be allowed to remove its own directory. Only break the lock
  # when the recorded process is gone.
  stale_pid="$(cat "$lock_dir/pid" 2>/dev/null || true)"
  if [[ -n "$stale_pid" ]] && kill -0 "$stale_pid" 2>/dev/null; then
    printf 'Another packaging run (pid %s) holds %s; retry after it finishes.\n' "$stale_pid" "$lock_dir" >&2
    exit 75
  fi
  rm -f "$lock_dir/pid" 2>/dev/null || true
  rmdir "$lock_dir" 2>/dev/null || rm -rf "$lock_dir"
  if ! mkdir "$lock_dir" 2>/dev/null; then
    printf 'Unable to acquire %s; inspect and remove it manually.\n' "$lock_dir" >&2
    exit 75
  fi
fi
lock_acquired=true
printf '%s\n' "$$" > "$lock_dir/pid"

stage="$(mktemp -d "$output_root/.$product_name-$architecture.XXXXXX")"
readonly stage
readonly app_path="$stage/$product_name.app"
readonly symbols_path="$stage/$product_name.app.dSYM"
readonly dmg_path="$stage/$artifact_name.dmg"
readonly checksum_path="$stage/$artifact_name.dmg.sha256"
readonly background_path="$stage/.dmg-install-background.png"

cd "$project_dir"

# The app layout (Info.plist, icon, license texts, Kit bundle, ad-hoc signature)
# is owned by Scripts/build-app.sh so the DMG and the ZIP share one recipe.
printf 'Building %s (%s)…\n' "$product_name" "$architecture"
built_app="$(bash Scripts/build-app.sh "$require_arch" | tail -n 1)"
if [[ ! -d "$built_app/Contents/MacOS" ]]; then
  printf 'build-app.sh did not produce an app bundle: %s\n' "$built_app" >&2
  exit 1
fi
ditto "$built_app" "$app_path"

bin_dir="$(swift build --disable-sandbox --manifest-cache local -c release --arch "$require_arch" --show-bin-path)"
if [[ -f "$bin_dir/$executable_name" ]]; then
  xcrun dsymutil "$bin_dir/$executable_name" -o "$symbols_path" 2>/dev/null || true
fi

actual_arch="$(lipo -archs "$app_path/Contents/MacOS/$executable_name")"
if [[ "$actual_arch" != "$require_arch" ]]; then
  printf 'Expected a %s-only executable, found: %s\n' "$require_arch" "$actual_arch" >&2
  exit 1
fi
codesign --verify --deep --strict --verbose=2 "$app_path"

# dmgbuild writes .DS_Store synchronously, without a Finder session or cached
# window state, so the layout a user sees is the layout declared here.
packaging_python=""
for candidate in "${PACKAGING_PYTHON:-python3}" /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
    packaging_python="$candidate"
    break
  fi
done
if [[ -z "$packaging_python" ]]; then
  printf 'Packaging requires Python 3.10 or newer; set PACKAGING_PYTHON to its executable.\n' >&2
  exit 1
fi
if [[ -x "$packaging_env/bin/python3" ]] && ! "$packaging_env/bin/python3" -c 'import sys; sys.exit(sys.version_info < (3, 10))'; then
  rm -rf "$packaging_env"
fi
if [[ ! -x "$packaging_env/bin/python3" ]]; then
  "$packaging_python" -m venv "$packaging_env"
fi
"$packaging_env/bin/python3" -m pip install --disable-pip-version-check -q -r Scripts/dmg-requirements.txt

swift Scripts/create-dmg-background.swift "$background_path" "$require_arch"
"$packaging_env/bin/python3" -m dmgbuild \
  -s Scripts/dmg-settings.py \
  -D app="$app_path" \
  -D background="$background_path" \
  "$volume_name" "$dmg_path"
hdiutil verify "$dmg_path" >/dev/null

validation_mount="$(mktemp -d "/tmp/$product_name-installer-check.XXXXXX")"
if ! hdiutil attach -readonly -noverify -noautoopen -mountpoint "$validation_mount" "$dmg_path" >/dev/null; then
  printf 'Unable to remount the final DMG for validation.\n' >&2
  exit 1
fi
"$packaging_env/bin/python3" Scripts/verify_dmg_layout.py "$validation_mount" "$product_name.app"
swift Scripts/verify-dmg-label-contrast.swift "$validation_mount/.background.png"
codesign --verify --deep --strict --verbose=2 "$validation_mount/$product_name.app"
if [[ "$(lipo -archs "$validation_mount/$product_name.app/Contents/MacOS/$executable_name")" != "$require_arch" ]]; then
  printf 'Mounted image carries an unexpected architecture.\n' >&2
  exit 1
fi
if [[ ! -f "$validation_mount/$product_name.app/Contents/Resources/NextFramePlayer-MIT.txt" ]]; then
  printf 'License text is missing from the mounted app.\n' >&2
  exit 1
fi
hdiutil detach "$validation_mount" -quiet
validation_mount=""

(cd "$stage" && shasum -a 256 "$artifact_name.dmg" > "$artifact_name.dmg.sha256")

python3 - "$stage/build-info.json" "$architecture" "$version" "$build_number" <<'BUILD_INFO'
import json, platform, subprocess, sys
from datetime import datetime, timezone

def output(*args):
    return subprocess.check_output(args, text=True).strip()

with open(sys.argv[1], "w") as file:
    json.dump({
        "product": "ClipGlance",
        "version": sys.argv[3],
        "build": sys.argv[4],
        "architecture": sys.argv[2],
        "minimum_macos": "13.0",
        "source_commit": output("git", "rev-parse", "HEAD"),
        "source_dirty": bool(output("git", "status", "--porcelain")),
        "built_at": datetime.now(timezone.utc).isoformat(),
        "host_architecture": platform.machine(),
        "host_macos": platform.mac_ver()[0],
        "xcode": output("xcodebuild", "-version"),
        "swift": output("swift", "--version"),
        "signing": "ad-hoc",
        "notarized": False,
    }, file, indent=2)
    file.write("\n")
BUILD_INFO

rm -f "$background_path"
# Darwin's exclusive rename publishes the whole verified directory atomically:
# unlike mv/ditto it cannot nest into a destination created by a concurrent run.
python3 - "$stage" "$destination" <<'PUBLISH'
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
rename = libc.renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4) != 0:  # RENAME_EXCL
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), sys.argv[2])
PUBLISH
printf 'Created %s/%s.dmg\n' "$destination" "$artifact_name"
printf 'Checksum %s/%s.dmg.sha256\n' "$destination" "$artifact_name"
