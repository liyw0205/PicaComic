#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
build="$scratch/with spaces"
mkdir -p "$build/configure"
archive=""
if [ -n "${PICA_ORT_ARCHIVE_DIR:-}" ]; then
    archive="$PICA_ORT_ARCHIVE_DIR/onnxruntime-linux-x64-1.23.0.tgz"
fi
if ! (
    CDPATH= cd -- "$build/configure"
    cmake "$root/test/linux_onnxruntime" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
        "-DPICA_ONNXRUNTIME_ARCHIVE=$archive" "-DCMAKE_INSTALL_PREFIX=$build/bundle"
    cmake -DCMAKE_INSTALL_COMPONENT=Runtime -P cmake_install.cmake
) > "$build/configure.log" 2>&1; then
    cat "$build/configure.log" >&2
    exit 1
fi
debian="$build/debian"
arch="$build/arch"
mkdir -p "$debian/DEBIAN" "$debian/usr/local/lib" "$arch/usr/bin"
cp -a "$build/bundle" "$debian/usr/local/lib/pica-comic"
cp -a "$build/bundle" "$arch/usr/bin/pica_comic_pkg"
cp "$root/test/linux_onnxruntime/fake_package_command.sh" "$debian/usr/local/lib/pica-comic/pica_comic"
cp "$root/test/linux_onnxruntime/fake_package_command.sh" "$arch/usr/bin/pica_comic_pkg/pica_comic"
chmod 755 "$debian/usr/local/lib/pica-comic/pica_comic" "$arch/usr/bin/pica_comic_pkg/pica_comic"
ln -s pica_comic_pkg/pica_comic "$arch/usr/bin/pica_comic"
printf '%s\n' 'Package: pica-comic' 'Version: 4.3.135' 'Architecture: amd64' \
    'Maintainer: Fixture <test@example.invalid>' 'Description: Packaging fixture' \
    > "$debian/DEBIAN/control"
printf '%s\n' 'pkgname = pica_comic' 'pkgver = 4.3.135-4438' 'arch = x86_64' \
    > "$arch/.PKGINFO"
chmod 755 "$debian/DEBIAN"
chmod 644 "$debian/DEBIAN/control"
if ! dpkg-deb -b "$debian" "$build/test.deb" > "$build/debian-build.log" 2>&1; then
    cat "$build/debian-build.log" >&2
    exit 1
fi

package_arch() {
    tar --zstd -cf "$build/test.pkg.tar.zst" -C "$arch" .PKGINFO usr
}
verify() {
    sh "$root/tool/verify_linux_packages.sh" "$build/test.deb" "$build/test.pkg.tar.zst"
}
reject() {
    reason=$1
    if verify > "$build/verify.log" 2>&1; then
        printf '%s\n' 'Invalid installation package unexpectedly passed' >&2
        exit 1
    fi
    if [ -n "$reason" ]; then
        grep -F "$reason" "$build/verify.log" > /dev/null
    fi
}

package_arch
verify > "$build/verify.log" 2>&1
printf '%s\n' 'PASS: Actual Debian/Arch archives, notices and relative launcher'

printf 'changed runtime\n' > "$arch/usr/bin/pica_comic_pkg/lib/libonnxruntime.so.1"
package_arch
reject 'ONNX Runtime SHA256 mismatch'
cp "$build/bundle/lib/libonnxruntime.so.1" "$arch/usr/bin/pica_comic_pkg/lib/libonnxruntime.so.1"
printf '%s\n' 'PASS: Changed Arch runtime rejected'

rm "$arch/usr/bin/pica_comic"
ln -s /home/user/pkg/pica_comic/usr/bin/pica_comic_pkg/pica_comic "$arch/usr/bin/pica_comic"
package_arch
reject ''
rm "$arch/usr/bin/pica_comic"
ln -s pica_comic_pkg/pica_comic "$arch/usr/bin/pica_comic"
printf '%s\n' 'PASS: Build-directory launcher rejected'

rm "$arch/usr/bin/pica_comic_pkg/data/onnxruntime/ThirdPartyNotices.txt"
package_arch
reject 'Missing regular ONNX Runtime file'
cp "$build/bundle/data/onnxruntime/ThirdPartyNotices.txt" "$arch/usr/bin/pica_comic_pkg/data/onnxruntime/ThirdPartyNotices.txt"
printf '%s\n' 'PASS: Missing packaged license notices rejected'

printf '%s\n' 'pkgname = pica_comic' 'pkgver = 4.3.135-4438' 'arch = aarch64' > "$arch/.PKGINFO"
package_arch
reject ''
printf '%s\n' 'pkgname = pica_comic' 'pkgver = 4.3.135-4438' 'arch = x86_64' > "$arch/.PKGINFO"
printf '%s\n' 'PASS: Incorrect package architecture rejected'

chmod 644 "$arch/usr/bin/pica_comic_pkg/pica_comic"
package_arch
reject ''
chmod 755 "$arch/usr/bin/pica_comic_pkg/pica_comic"
printf '%s\n' 'PASS: Non-executable installed launcher rejected'

package_arch
verify > "$build/verify.log" 2>&1
printf '%s\n' 'PASS: Restored installation archives verified'
mkdir -p "$scratch/bin" "$build/models" "$build/reports"
cp "$root/test/linux_onnxruntime/fake_dart_command.sh" "$scratch/bin/dart"
chmod 755 "$scratch/bin/dart"
export PICA_FAKE_OCR_MODELS="$build/models"
export PICA_FAKE_OCR_REPORTS="$build/reports"
export PICA_FAKE_OCR_CALLS="$build/ocr-calls.log"
PATH="$scratch/bin:$PATH" sh "$root/tool/verify_linux_packages.sh" \
    "$build/test.deb" "$build/test.pkg.tar.zst" "$build/models" "$build/reports" \
    > "$build/ocr-gate.log" 2>&1
test "$(wc -l < "$PICA_FAKE_OCR_CALLS")" -eq 2
sed -n '1p' "$PICA_FAKE_OCR_CALLS" | grep -F '/debian/usr/local/lib/pica-comic/pica_comic' > /dev/null
sed -n '2p' "$PICA_FAKE_OCR_CALLS" | grep -F '/arch/usr/bin/pica_comic' > /dev/null
test -f "$build/reports/debian.json"
test -f "$build/reports/arch.json"
test ! -e "$(sed -n '1p' "$PICA_FAKE_OCR_CALLS")"
test ! -e "$(sed -n '2p' "$PICA_FAKE_OCR_CALLS")"
printf '%s\n' 'PASS: Both installed package paths reach OCR gate and temporary roots are removed'
set +e
PICA_FAKE_OCR_FAIL_ARCH=1 PATH="$scratch/bin:$PATH" \
    sh "$root/tool/verify_linux_packages.sh" "$build/test.deb" "$build/test.pkg.tar.zst" \
    "$build/models" "$build/reports" > "$build/ocr-failure.log" 2>&1
status=$?
set -e
test "$status" -eq 42
test ! -e "$(tail -n 1 "$PICA_FAKE_OCR_CALLS")"
printf '%s\n' 'PASS: Installed OCR failure propagates and temporary roots are removed'
if sh "$root/tool/verify_linux_packages.sh" extra > "$build/arguments.log" 2>&1; then
    exit 1
fi
grep -F 'Usage:' "$build/arguments.log" > /dev/null
printf '%s\n' 'PASS: Invalid package-check arguments rejected'
