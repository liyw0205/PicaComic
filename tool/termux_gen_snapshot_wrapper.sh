#!/system/bin/sh
set -eu

root="${PICA_FLUTTER_ROOT:?Run tool/build_android_local.sh instead}"
sysroot="${PICA_AOT_SYSROOT:?Missing x86_64 glibc sysroot}"
target="$(basename "$(dirname "$(dirname "$0")")")"
case "$target" in
  android-arm-release|android-arm64-release|android-x64-release) ;;
  *) echo "Unexpected AOT target: $target" >&2; exit 1 ;;
esac
exec "${PREFIX:-/data/data/com.termux/files/usr}/bin/qemu-x86_64" \
  -U LD_PRELOAD -L "$sysroot" -E "LD_LIBRARY_PATH=$sysroot/lib/x86_64-linux-gnu" \
  "$root/bin/cache/artifacts/engine/$target/linux-x64/gen_snapshot" "$@"
