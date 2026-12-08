#!/bin/sh
set -eu
if [ "$#" -gt 1 ]; then
    printf '%s\n' 'Usage: sh test/linux_onnxruntime/run.sh [ACTUAL_BUNDLE]' >&2
    exit 64
fi
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
temporary=$(mktemp -d)
build="$temporary/with spaces"
mkdir -p "$build"
trap 'rm -rf "$temporary"' EXIT HUP INT TERM
count=0

check() {
    name=$1
    shift
    if ! "$@" > "$build/check.log" 2>&1; then
        printf 'FAILED: %s\n' "$name" >&2
        cat "$build/check.log" >&2
        exit 1
    fi
    count=$((count + 1))
    printf 'PASS: %s\n' "$name"
}

reject() {
    name=$1
    reason=$2
    shift 2
    if "$@" > "$build/check.log" 2>&1; then
        printf 'FAILED: %s unexpectedly succeeded\n' "$name" >&2
        exit 1
    fi
    if ! grep -F "$reason" "$build/check.log" > /dev/null; then
        printf 'FAILED: %s failed for the wrong reason\n' "$name" >&2
        cat "$build/check.log" >&2
        exit 1
    fi
    count=$((count + 1))
    printf 'PASS: %s\n' "$name"
}

configure() {
    dir=$1
    shift
    mkdir -p "$dir"
    (
        CDPATH= cd -- "$dir"
        cmake "$root/test/linux_onnxruntime" "$@"
    )
}

install_bundle() {
    cmake -DCMAKE_INSTALL_COMPONENT=Runtime -P "$1/cmake_install.cmake"
}

verify() {
    cmake "-DBUNDLE_DIR=$1" "-DFLUTTER_TARGET_PLATFORM=$2" \
        -P "$root/linux/verify_onnxruntime.cmake"
}

offline_configure() {
    (
        CDPATH= cd -- "$1"
        env https_proxy=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 \
            ALL_PROXY=http://127.0.0.1:1 \
            cmake "$root/test/linux_onnxruntime" -DPICA_ONNXRUNTIME_ARCHIVE= \
            "-DFLUTTER_TARGET_PLATFORM=${2:-linux-x64}"
    )
}

check 'Linux pin matches the existing Android dependency' \
    grep -F 'com.microsoft.onnxruntime:onnxruntime-android:1.23.0' "$root/android/app/build.gradle"
check 'Debian build driver propagates failures and restores templates' \
    sh "$root/test/linux_onnxruntime/debian_driver_test.sh"
reject 'invalid test arguments rejected' 'Usage:' sh "$0" extra extra

for arch in x64 aarch64; do
    target=linux-x64
    machine='Advanced Micro Devices X86-64'
    if [ "$arch" = aarch64 ]; then
        target=linux-arm64
        machine=AArch64
    fi
    dir="$build/$arch"
    bundle="$dir/bundle"
    archive=""
    if [ -n "${PICA_ORT_ARCHIVE_DIR:-}" ]; then
        archive="$PICA_ORT_ARCHIVE_DIR/onnxruntime-linux-$arch-1.23.0.tgz"
    fi
    check "$arch configure official archive" configure "$dir" \
        "-DFLUTTER_TARGET_PLATFORM=$target" "-DCMAKE_INSTALL_PREFIX=$bundle" \
        "-DPICA_ONNXRUNTIME_ARCHIVE=$archive"
    check "$arch install Runtime component" install_bundle "$dir"
    check "$arch installed hashes, notices and provenance" verify "$bundle" "$target"
    test "$(find "$bundle" -type f | wc -l)" -eq 8
    test "$(find "$bundle" -type l | wc -l)" -eq 0
    test ! -d "$bundle/include"
    readelf -h "$bundle/lib/libonnxruntime.so.1" > "$build/elf-header.txt"
    check "$arch ELF machine" grep -F "$machine" "$build/elf-header.txt"
    readelf -d "$bundle/lib/libonnxruntime.so.1" > "$build/elf-dynamic.txt"
    check "$arch SONAME" grep -F 'Library soname: [libonnxruntime.so.1]' "$build/elf-dynamic.txt"
    check "$arch relative runtime search path" grep -F 'Library runpath: [$ORIGIN]' "$build/elf-dynamic.txt"

    # Exercise the same configure cache without permitting a network request.
    cached="$dir/onnxruntime/onnxruntime-linux-$arch-1.23.0.tgz"
    if [ -n "$archive" ]; then
        cp "$archive" "$cached"
    fi
    unpacked="$dir/onnxruntime/unpacked/onnxruntime-linux-$arch-1.23.0"
    printf 'corrupted unpacked library\n' > "$unpacked/lib/libonnxruntime.so.1.23.0"
    printf 'corrupted unpacked license\n' > "$unpacked/LICENSE"
    check "$arch offline cache restores unpacked files" offline_configure "$dir" "$target"
    check "$arch repeat installation" install_bundle "$dir"
    check "$arch restored output verified" verify "$bundle" "$target"
    check "$arch DESTDIR staging and install-time verification" env "DESTDIR=$build/staging-$arch" \
        cmake -DCMAKE_INSTALL_COMPONENT=Runtime -P "$dir/cmake_install.cmake"
    check "$arch staged bundle verified" verify "$build/staging-$arch$bundle" "$target"
done

for processor in x86_64 AMD64 aarch64 arm64; do
    expected=x64
    case "$processor" in aarch64|arm64) expected=aarch64;; esac
    check "processor $processor selects $expected" configure "$build/processor-$processor" \
        -DTEST_ARTIFACT_ONLY=ON "-DTEST_PROCESSOR=$processor" "-DTEST_EXPECTED_ARCH=$expected"
done
check 'Flutter cross target takes priority over host' configure "$build/cross-target" \
    -DTEST_ARTIFACT_ONLY=ON -DTEST_PROCESSOR=x86_64 \
    -DFLUTTER_TARGET_PLATFORM=linux-arm64 -DTEST_EXPECTED_ARCH=aarch64
reject 'unknown processor rejected' 'Unsupported ONNX Runtime processor' \
    configure "$build/unknown-processor" -DTEST_ARTIFACT_ONLY=ON -DTEST_PROCESSOR=riscv64
reject 'unknown Flutter target rejected without host fallback' 'Unsupported ONNX Runtime target' \
    configure "$build/unknown-target" -DTEST_ARTIFACT_ONLY=ON \
    -DTEST_PROCESSOR=x86_64 -DFLUTTER_TARGET_PLATFORM=linux-riscv64
reject 'missing verifier bundle parameter rejected' 'Pass -DBUNDLE_DIR' \
    cmake -DFLUTTER_TARGET_PLATFORM=linux-x64 -P "$root/linux/verify_onnxruntime.cmake"
reject 'missing verifier target parameter rejected' 'Pass -DFLUTTER_TARGET_PLATFORM' \
    cmake "-DBUNDLE_DIR=$build/x64/bundle" -P "$root/linux/verify_onnxruntime.cmake"
mkdir -p "$build/network-failure"
reject 'download failure stops configuration' 'ONNX Runtime download failed' \
    offline_configure "$build/network-failure"
test ! -e "$build/network-failure/onnxruntime/onnxruntime-linux-x64-1.23.0.tgz.download"

x64_archive="$build/x64/onnxruntime/onnxruntime-linux-x64-1.23.0.tgz"
arm_archive="$build/aarch64/onnxruntime/onnxruntime-linux-aarch64-1.23.0.tgz"
reject 'wrong-architecture archive rejected before installation' 'ONNX Runtime SHA256 mismatch' \
    configure "$build/wrong-archive" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
    "-DPICA_ONNXRUNTIME_ARCHIVE=$arm_archive" "-DCMAKE_INSTALL_PREFIX=$build/wrong-bundle"
test ! -e "$build/wrong-bundle"
cp "$x64_archive" "$build/corrupt.tgz"
printf 'corruption\n' >> "$build/corrupt.tgz"
reject 'corrupted local archive rejected' 'ONNX Runtime SHA256 mismatch' \
    configure "$build/corrupt-archive" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
    "-DPICA_ONNXRUNTIME_ARCHIVE=$build/corrupt.tgz"
ln -s "$x64_archive" "$build/symlink.tgz"
reject 'archive symlink rejected' 'Missing regular ONNX Runtime file' \
    configure "$build/symlink-archive" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
    "-DPICA_ONNXRUNTIME_ARCHIVE=$build/symlink.tgz"
mkdir -p "$build/corrupt-cache/onnxruntime"
cp "$build/corrupt.tgz" "$build/corrupt-cache/onnxruntime/onnxruntime-linux-x64-1.23.0.tgz"
reject 'corrupted configure cache rejected' 'ONNX Runtime SHA256 mismatch' \
    configure "$build/corrupt-cache" -DFLUTTER_TARGET_PLATFORM=linux-x64

printf 'corrupted between configure and install\n' > \
    "$build/x64/onnxruntime/unpacked/onnxruntime-linux-x64-1.23.0/lib/libonnxruntime.so.1.23.0"
reject 'changed build input rejected by install-time verification' 'ONNX Runtime SHA256 mismatch' \
    install_bundle "$build/x64"
check 'verified cache restores changed build input' offline_configure "$build/x64"
check 'install restored build input' install_bundle "$build/x64"

bundle="$build/x64/bundle"
reject 'installed architecture mismatch rejected' 'ONNX Runtime SHA256 mismatch' \
    verify "$bundle" linux-arm64
printf 'corrupted runtime\n' > "$bundle/lib/libonnxruntime.so.1"
reject 'corrupted installed runtime rejected' 'ONNX Runtime SHA256 mismatch' \
    verify "$bundle" linux-x64
rm "$bundle/lib/libonnxruntime.so.1"
install_bundle "$build/x64" > /dev/null
printf 'corrupted provider\n' > "$bundle/lib/libonnxruntime_providers_shared.so"
reject 'corrupted installed provider rejected' 'ONNX Runtime SHA256 mismatch' \
    verify "$bundle" linux-x64
rm "$bundle/lib/libonnxruntime_providers_shared.so"
install_bundle "$build/x64" > /dev/null
rm "$bundle/lib/libonnxruntime.so.1"
ln -s "$build/x64/onnxruntime/unpacked/onnxruntime-linux-x64-1.23.0/lib/libonnxruntime.so.1.23.0" \
    "$bundle/lib/libonnxruntime.so.1"
reject 'installed library symlink rejected despite matching content' 'Missing regular ONNX Runtime file' \
    verify "$bundle" linux-x64
rm "$bundle/lib/libonnxruntime.so.1"
install_bundle "$build/x64" > /dev/null
for notice in LICENSE ThirdPartyNotices.txt Privacy.md VERSION_NUMBER GIT_COMMIT_ID; do
    rm "$bundle/data/onnxruntime/$notice"
    reject "missing $notice rejected" 'Missing regular ONNX Runtime file' \
        verify "$bundle" linux-x64
    install_bundle "$build/x64" > /dev/null
done
printf 'corrupted license\n' > "$bundle/data/onnxruntime/LICENSE"
reject 'corrupted notice rejected' 'ONNX Runtime SHA256 mismatch' verify "$bundle" linux-x64
rm "$bundle/data/onnxruntime/LICENSE"
install_bundle "$build/x64" > /dev/null
printf 'wrong provenance\n' > "$bundle/data/onnxruntime/BUILD_INFO.txt"
reject 'wrong build provenance rejected' 'ONNX Runtime build information mismatch' \
    verify "$bundle" linux-x64
rm "$bundle/data/onnxruntime/BUILD_INFO.txt"
install_bundle "$build/x64" > /dev/null
cp "$bundle/lib/libonnxruntime.so.1" "$bundle/lib/libonnxruntime.so"
reject 'extra runtime copy rejected' 'Unexpected duplicate ONNX Runtime libraries' \
    verify "$bundle" linux-x64
rm "$bundle/lib/libonnxruntime.so"
check 'final restored bundle' verify "$bundle" linux-x64
if [ "$#" -eq 1 ]; then
    check 'actual Flutter bundle' verify "$1" "${PICA_ORT_BUNDLE_TARGET:-linux-x64}"
fi
printf 'Linux ONNX Runtime packaging: %s checks passed\n' "$count"
