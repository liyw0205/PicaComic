#!/bin/sh
set -eu
test "$#" -eq 4
test "$1" = tool/verify_linux_page_ocr.dart
test -x "$2"
test "$3" = "$PICA_FAKE_OCR_MODELS"
test "$(dirname -- "$4")" = "$PICA_FAKE_OCR_REPORTS"
printf '%s\n' "$2" >> "$PICA_FAKE_OCR_CALLS"
if [ "${PICA_FAKE_OCR_FAIL_ARCH:-}" = 1 ] && [ "$(basename -- "$4")" = arch.json ]; then
    exit 42
fi
printf '%s\n' '{"fixture":true}' > "$4"
