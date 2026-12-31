#!/bin/bash
# Compile the fixed, already hash-checked upstream inputs in a private build root.
# Usage: build-dependencies.sh BUILD_ROOT EVIDENCE_DIR [JOBS]
set -euo pipefail
root=$(cd "$1" && pwd -P)
evidence=$(cd "$2" && pwd -P)
jobs=${3:-6}
[[ "$jobs" =~ ^[1-8]$ ]] || exit 2
prefix="$root/prefix"
python=$(command -v python3)
export PYTHONPATH="$root/tools/python"
export PATH="$root/tools/python/bin:$root/tools/pkgconf/bin:$(dirname "$python"):/usr/bin:/bin:/usr/sbin:/sbin"
export MACOSX_DEPLOYMENT_TARGET=13.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export CFLAGS="-mmacosx-version-min=13.0 -Werror=unguarded-availability-new -O2 -g0 -I$prefix/include"
export CXXFLAGS="$CFLAGS"
export OBJCFLAGS="$CFLAGS"
export LDFLAGS="-mmacosx-version-min=13.0 -Wl,-headerpad_max_install_names -L$prefix/lib"
export PKG_CONFIG_PATH=
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig:$prefix/share/pkgconfig"
export TMPDIR="$root/tmp"
# libplacebo's fixed fast_float gitlink is required on Apple libc++ for macOS 13.
fast_float="$root/src/fast_float-1bf70101536d37fa9954cc4f03fd0903d045a9f3"
[ -f "$fast_float/include/fast_float/fast_float.h" ] || { echo 'Missing pinned fast_float source' >&2; exit 2; }
mkdir -p "$prefix/include"
cp -R "$fast_float/include/fast_float" "$prefix/include/"

meson() { "$python" -m mesonbuild.mesonmain "$@"; }
check_space() {
  local kb
  kb=$(du -sk "$root" | awk '{print $1}')
  printf 'scratch_kib=%s\n' "$kb"
  [ "$kb" -lt 7340032 ] || { echo 'Build root approaching authorized 8 GiB limit' >&2; exit 92; }
}
component() {
  local name=$1 source=$2; shift 2
  local out="$root/build/out-$name"
  if [ ! -f "$out/meson-private/coredata.dat" ]; then
    meson setup "$out" "$root/src/$source" --prefix "$prefix" --libdir lib --default-library shared --buildtype release --wrap-mode nodownload -Dauto_features=disabled "$@" > "$evidence/$name-setup.log" 2>&1
  fi
  meson compile -C "$out" -j "$jobs" > "$evidence/$name-build.log" 2>&1
  meson install -C "$out" --no-rebuild > "$evidence/$name-install.log" 2>&1
  echo "BUILT $name"
  check_space
}
if [ ! -x "$root/tools/pkgconf/bin/pkgconf" ]; then
  meson setup "$root/build/out-pkgconf" "$root/src/pkgconf-pkgconf-2.3.0" --prefix "$root/tools/pkgconf" --default-library static --buildtype release -Dtests=disabled --wrap-mode nodownload > "$evidence/pkgconf-setup.log" 2>&1
  meson compile -C "$root/build/out-pkgconf" -j "$jobs" > "$evidence/pkgconf-build.log" 2>&1
  meson install -C "$root/build/out-pkgconf" --no-rebuild > "$evidence/pkgconf-install.log" 2>&1
fi
export PKG_CONFIG="$root/tools/pkgconf/bin/pkgconf"
# The official FFmpeg build also builds ffprobe directly, from the same LGPL source.
ffbuild="$root/build/ffmpeg-out"
mkdir -p "$ffbuild"
if [ ! -f "$ffbuild/ffbuild/config.mak" ]; then
  (cd "$ffbuild" && "$root/src/ffmpeg-9.1/configure" --prefix="$prefix" --install-name-dir=@rpath --disable-gpl --disable-nonfree --disable-version3 --disable-autodetect --disable-static --enable-shared --disable-programs --enable-ffprobe --disable-doc --disable-debug --disable-network --enable-videotoolbox --enable-audiotoolbox --enable-pthreads --extra-cflags="-mmacosx-version-min=13.0 -Werror=unguarded-availability-new" --extra-ldflags="-mmacosx-version-min=13.0 -Wl,-headerpad_max_install_names") > "$evidence/ffmpeg-configure.log" 2>&1
fi
make -C "$ffbuild" -j "$jobs" > "$evidence/ffmpeg-build.log" 2>&1
make -C "$ffbuild" install > "$evidence/ffmpeg-install.log" 2>&1
echo 'BUILT ffmpeg and ffprobe'
check_space
component freetype freetype-VER-2-13-3
component fribidi fribidi-1.0.16 -Ddocs=false -Dbin=false -Dtests=false
component harfbuzz harfbuzz-10.4.0 -Dfreetype=enabled -Dtests=disabled -Dutilities=disabled
component libass libass-0.17.4 -Dcoretext=enabled
component libplacebo libplacebo-7.351.0 -Ddemos=false
patch_file="$(cd "$(dirname "$0")" && pwd -P)/patches/mpv-coreaudio-headless.patch"
mpv_src="$root/src/mpv-0.41.0"
if (cd "$mpv_src" && patch -p1 --dry-run --forward < "$patch_file") >/dev/null 2>&1; then
  (cd "$mpv_src" && patch -p1 < "$patch_file") > "$evidence/mpv-coreaudio-headless-patch.log"
else
  (cd "$mpv_src" && patch -p1 --dry-run --reverse < "$patch_file") >/dev/null 2>&1 || exit 2
fi
component mpv mpv-0.41.0 -Dgpl=false -Dcplayer=false -Dlibmpv=true -Dbuild-date=false -Dlua=disabled -Djavascript=disabled -Dcplugins=disabled -Drubberband=disabled -Dgl=disabled -Dcoreaudio=enabled
echo 'ALL_DEPENDENCIES_BUILT'
