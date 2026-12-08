#!/bin/sh
set -eu
if [ "$#" -ne 2 ] && [ "$#" -ne 4 ]; then
    printf '%s\n' 'Usage: sh tool/verify_linux_packages.sh DEBIAN_PACKAGE ARCH_PACKAGE [MODEL_DIR REPORT_DIR]' >&2
    exit 64
fi
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
test "$(dpkg-deb -f "$1" Package)" = pica-comic
test "$(dpkg-deb -f "$1" Architecture)" = amd64
dpkg-deb -x "$1" "$scratch/debian"
mkdir -p "$scratch/arch"
tar --zstd -xf "$2" -C "$scratch/arch"
grep -Fx 'pkgname = pica_comic' "$scratch/arch/.PKGINFO" > /dev/null
grep -Fx 'arch = x86_64' "$scratch/arch/.PKGINFO" > /dev/null
debian="$scratch/debian/usr/local/lib/pica-comic"
arch="$scratch/arch/usr/bin/pica_comic_pkg"
cmake "-DBUNDLE_DIR=$debian" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
    -P "$root/linux/verify_onnxruntime.cmake"
cmake "-DBUNDLE_DIR=$arch" -DFLUTTER_TARGET_PLATFORM=linux-x64 \
    -P "$root/linux/verify_onnxruntime.cmake"
test -x "$debian/pica_comic"
test -x "$arch/pica_comic"
test "$(readlink "$scratch/arch/usr/bin/pica_comic")" = pica_comic_pkg/pica_comic
test -x "$scratch/arch/usr/bin/pica_comic"
printf '%s\n' 'Verified Debian and Arch package runtimes, notices and launchers'
if [ "$#" -eq 4 ]; then
    mkdir -p "$3" "$4"
    models=$(CDPATH= cd -- "$3" && pwd)
    reports=$(CDPATH= cd -- "$4" && pwd)
    (
        CDPATH= cd -- "$root"
        dart tool/verify_linux_page_ocr.dart "$debian/pica_comic" "$models" "$reports/debian.json"
        dart tool/verify_linux_page_ocr.dart "$scratch/arch/usr/bin/pica_comic" "$models" "$reports/arch.json"
    )
fi
