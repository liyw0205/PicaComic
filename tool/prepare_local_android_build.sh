#!/usr/bin/env bash
# Local (non-Termux, e.g. proot aarch64) Android release build preflight.
# 1) Verifies android/key.properties exists (and referenced storeFile is present).
# 2) Strips any integration_test block accidentally generated into
#    GeneratedPluginRegistrant.java by `flutter test` (a --no-pub build would
#    otherwise fail javac because integration_test is a dev dependency).
# 3) Verifies qemu/override aapt2 binary is executable.
set -euo pipefail

cd "$(dirname "$0")/.."

key_props="android/key.properties"
if [[ ! -f "$key_props" ]]; then
  echo "Missing $key_props (Android signing config required)" >&2
  exit 1
fi

store_file="$(sed -n 's/^storeFile=//p' "$key_props" | tail -n 1 | tr -d '\r')"
if [[ -n "$store_file" ]]; then
  if [[ "$store_file" != /* ]]; then
    # Android Gradle resolves storeFile relative to android/ or module dir.
    if [[ ! -f "android/$store_file" && ! -f "android/app/$store_file" && ! -f "$store_file" ]]; then
      echo "storeFile in $key_props not found: $store_file" >&2
      exit 1
    fi
  elif [[ ! -f "$store_file" ]]; then
    echo "storeFile in $key_props not found: $store_file" >&2
    exit 1
  fi
fi

registrant="android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java"
if [[ -f "$registrant" ]] && grep -q "integration_test" "$registrant"; then
  python3 - "$registrant" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path, encoding='utf-8').read()
# Remove try { Class.forName("...integration_test...") ... } catch (...) { ... }
pattern = re.compile(
    r'[ \t]*try\s*\{[^{}]*(?:\{[^{}]*\}[^{}]*)?integration_test.*?\n[ \t]*\}[ \t]*catch\s*\([^)]*\)\s*\{(?:[^{}]|\{[^{}]*\})*\}[ \t]*\n?',
    re.S)
updated = pattern.sub('', text)
if 'integration_test' in updated:
    # Fallback: remove line-by-line surrounding try/catch block lines
    lines = text.splitlines(keepends=True)
    out, i = [], 0
    while i < len(lines):
        if lines[i].lstrip().startswith('try') and any(
                'integration_test' in l for l in lines[i:i + 10]):
            depth = lines[i].count('{') - lines[i].count('}')
            i += 1
            while i < len(lines) and (depth > 0 or not lines[i].lstrip().startswith('catch')):
                depth += lines[i].count('{') - lines[i].count('}')
                i += 1
                if depth <= 0 and i < len(lines) and 'catch' in lines[i]:
                    depth += lines[i].count('{') - lines[i].count('}')
                    i += 1
                    if depth <= 0:
                        break
            continue
        out.append(lines[i])
        i += 1
    updated = ''.join(out)
open(path, 'w', encoding='utf-8').write(updated)
PY
  if grep -q "integration_test" "$registrant"; then
    echo "Failed to remove integration_test from $registrant" >&2
    exit 1
  fi
  echo "Cleaned integration_test registration from GeneratedPluginRegistrant.java"
fi

aapt2_bin="${AAPT2_OVERRIDE:-/root/workspace/pica-build-bin/aapt2}"
if [[ ! -x "$aapt2_bin" ]]; then
  echo "aapt2 override binary missing or not executable: $aapt2_bin" >&2
  exit 1
fi

echo "Local Android build preflight OK"
