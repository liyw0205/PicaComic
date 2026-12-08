#!/bin/sh
set -eu
name=$(basename -- "$0")
printf '%s\n' "$name" >> "$PICA_TEST_CALLS"
case "$name" in
    flutter) exit "${PICA_TEST_FLUTTER_EXIT:-0}";;
    flutter_to_debian) exit "${PICA_TEST_DEBIAN_EXIT:-0}";;
    *) exit 64;;
esac
