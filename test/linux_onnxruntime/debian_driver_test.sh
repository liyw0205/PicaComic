#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT HUP INT TERM
build="$temporary/with spaces"
mkdir -p "$build/bin" "$build/home/.pub-cache/bin" "$build/debian/gui"
cp "$root/debian/debian.yaml" "$build/debian/debian.yaml"
cp "$root/debian/gui/pica-comic.desktop" "$build/debian/gui/pica-comic.desktop"
cp "$root/pubspec.yaml" "$build/pubspec.yaml"
cp "$root/test/linux_onnxruntime/fake_package_command.sh" "$build/bin/flutter"
cp "$root/test/linux_onnxruntime/fake_package_command.sh" "$build/home/.pub-cache/bin/flutter_to_debian"
chmod +x "$build/bin/flutter" "$build/home/.pub-cache/bin/flutter_to_debian"

run_driver() {
    (
        CDPATH= cd -- "$build"
        env "PATH=$build/bin:$PATH" "HOME=$build/home" "PICA_TEST_CALLS=$build/calls.txt" \
            "PICA_TEST_FLUTTER_EXIT=$1" "PICA_TEST_DEBIAN_EXIT=$2" \
            python3 "$root/debian/build.py"
    )
}

unchanged() {
    cmp "$root/debian/debian.yaml" "$build/debian/debian.yaml"
    cmp "$root/debian/gui/pica-comic.desktop" "$build/debian/gui/pica-comic.desktop"
}

if run_driver 11 0 > "$build/output.log" 2>&1; then
    printf '%s\n' 'Flutter failure must stop the Debian build driver' >&2
    exit 1
fi
test "$(wc -l < "$build/calls.txt")" -eq 1
test "$(sed -n '1p' "$build/calls.txt")" = flutter
unchanged
printf '%s\n' 'PASS: Flutter failure is propagated, packaging skipped, templates restored'

rm "$build/calls.txt"
if run_driver 0 12 > "$build/output.log" 2>&1; then
    printf '%s\n' 'Packaging failure must stop the Debian build driver' >&2
    exit 1
fi
test "$(wc -l < "$build/calls.txt")" -eq 2
test "$(sed -n '2p' "$build/calls.txt")" = flutter_to_debian
unchanged
printf '%s\n' 'PASS: Packaging failure is propagated and templates restored'

rm "$build/calls.txt"
run_driver 0 0 > "$build/output.log" 2>&1
test "$(wc -l < "$build/calls.txt")" -eq 2
test "$(sed -n '1p' "$build/calls.txt")" = flutter
test "$(sed -n '2p' "$build/calls.txt")" = flutter_to_debian
unchanged
printf '%s\n' 'PASS: Successful build executes both commands and restores templates'
