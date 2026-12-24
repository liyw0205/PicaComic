#!/usr/bin/env bash
# Signed release APK build with native plugin registrant safety checks.
#
# Usage:
#   bash tool/build_signed_release.sh [--out-dir DIR] [--name-prefix NAME] [--abis abi1,abi2]
#
# Ensures GeneratedPluginRegistrant.java contains all runtime Android plugins
# and excludes only the dev-only integration_test plugin (which otherwise gets
# written by `flutter pub get` / `flutter test` and breaks release javac builds
# under --no-pub). Also never overwrites an existing APK destination.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ -f /root/workspace/myenv/activate.sh ]; then
  # shellcheck disable=SC1091
  source /root/workspace/myenv/activate.sh
fi

OUT_DIR="/sdcard/Download/DSH-Go"
NAME_PREFIX="PicaComic-5.0.5-custom"
ABIS="arm64-v8a,armeabi-v7a"

while (($#)); do
  case "$1" in
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --name-prefix) NAME_PREFIX="$2"; shift 2 ;;
    --abis) ABIS="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$OUT_DIR"

echo "==> Verifying signing certificate"
node doc/android-signing/configure.cjs verify

ensure_plugin_registrant() {
  local file="android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java"
  local need_pub=0
  if [ ! -f "$file" ] || ! grep -q "InAppWebViewFlutterPlugin" "$file"; then
    need_pub=1
  fi
  if ((need_pub)); then
    flutter pub get >/dev/null 2>&1 || true
  fi
  python3 - "$file" <<'PY'
import re, sys
from pathlib import Path

p = Path(sys.argv[1])
if not p.exists():
    raise SystemExit(f"Missing {p}; run flutter pub get first")
lines = p.read_text().splitlines(keepends=True)
blocks = []
i = 0
while i < len(lines):
    if lines[i].rstrip() == '    try {':
        end = i
        while end < len(lines) and lines[end].rstrip() != '    }':
            end += 1
        blocks.append((i, end + 1, ''.join(lines[i:end + 1])))
        i = end + 1
    else:
        i += 1
removed = [b for b in blocks if 'integration_test' in b[2]]
assert len(removed) <= 1, f"Unexpected integration_test blocks: {len(removed)}"
removed_ranges = {(b[0], b[1]) for b in removed}
block_by_start = {b[0]: b for b in blocks}
out = []
idx = 0
while idx < len(lines):
    b = block_by_start.get(idx)
    if b is not None:
        if (b[0], b[1]) not in removed_ranges:
            out.append(b[2])
        idx = b[1]
    else:
        out.append(lines[idx])
        idx += 1
text = ''.join(out)
assert text.count('{') == text.count('}'), "Unbalanced braces in registrant"
p.write_text(text)
PY
  python3 - "$file" <<'PY'
import re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
count = text.count('flutterEngine.getPlugins().add')
assert count >= 18, f"Too few registered native plugins: {count}"
assert 'integration_test' not in text
for required in [
    'InAppWebViewFlutterPlugin',
    'FlutterLocalNotificationsPlugin',
    'FlutterQjsPlugin',
    'FileSelectorAndroidPlugin',
    'FlutterSecureStoragePlugin',
    'PathProviderPlugin',
]:
    assert required in text, f"Missing required plugin: {required}"
print(f"Plugin registrant verified: {count} runtime plugins")
PY
}

ensure_plugin_registrant

python3 - <<'PY'
import json, os
from pathlib import Path
root = Path.cwd()
p = root / 'android/key.properties'
assert not p.exists(), 'Refusing to overwrite existing android/key.properties'
d = root / 'doc/android-signing'
c = json.loads((d / 'signing.json').read_text())
key = (d / c.get('keystoreFile', 'release.jks')).resolve()
assert key.is_relative_to(d.resolve()) and key.is_file()
fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, 'w') as f:
    f.write('\n'.join([
        f'storeFile={key}',
        f"storePassword={c['storePassword']}",
        f"keyAlias={c['keyAlias']}",
        f"keyPassword={c['keyPassword']}",
        '',
    ]))
PY

cleanup() {
  local rc=$?
  trap - EXIT
  rm -f "$ROOT/android/key.properties"
  exit "$rc"
}
trap cleanup EXIT

export GRADLE_OPTS='-Dorg.gradle.project.android.aapt2FromMavenOverride=/root/workspace/pica-build-bin/aapt2'
export CMAKE_BUILD_PARALLEL_LEVEL="${CMAKE_BUILD_PARALLEL_LEVEL:-2}"

FLUTTER_TARGETS=""
IFS=',' read -ra ABI_LIST <<< "$ABIS"
for abi in "${ABI_LIST[@]}"; do
  case "$abi" in
    arm64-v8a) mapped="android-arm64" ;;
    armeabi-v7a) mapped="android-arm" ;;
    x86_64) mapped="android-x64" ;;
    *) echo "Unsupported ABI: $abi" >&2; exit 2 ;;
  esac
  FLUTTER_TARGETS="${FLUTTER_TARGETS:+$FLUTTER_TARGETS,}$mapped"
done
echo "==> Building release APK for: $ABIS ($FLUTTER_TARGETS)"
flutter build apk --release --no-pub --target-platform "$FLUTTER_TARGETS"

trap - EXIT
rm -f "$ROOT/android/key.properties"
echo "==> Verifying and publishing APKs"
python3 - "$OUT_DIR" "$NAME_PREFIX" "$ABIS" <<'PY'
import hashlib, json, re, shutil, subprocess, sys, zipfile
from pathlib import Path

out_dir = Path(sys.argv[1])
name_prefix = sys.argv[2]
abis = sys.argv[3].split(',')
root = Path.cwd()
c = json.loads((root / 'doc/android-signing/signing.json').read_text())
expected = c['certificateSha256'].replace(':', '').lower()
assert not (root / 'android/key.properties').exists()

for abi in abis:
    src = root / f'build/app/outputs/apk/release/app-{abi}-release.apk'
    dst = out_dir / f'{name_prefix}-{abi}.apk'
    assert src.is_file(), f'Missing build output {src}'
    assert not dst.exists(), f'Refusing to overwrite existing {dst}'

    proc = subprocess.run(['apksigner', 'verify', '--print-certs', str(src)],
                          capture_output=True, text=True)
    assert proc.returncode == 0, proc.stderr
    m = re.search(r'certificate SHA-256 digest:\s*([0-9a-fA-F]+)', proc.stdout)
    assert m and m.group(1).lower() == expected, 'Certificate mismatch'

    with zipfile.ZipFile(src) as z:
        assert z.testzip() is None, 'Corrupt zip'
        required = ['libapp.so', 'libflutter.so', 'libqjs.so',
                    'libc++_shared.so', 'libpica_curl.so']
        if abi == 'arm64-v8a':
            required.append('libcurl.so')
        for lib in required:
            assert f'lib/{abi}/{lib}' in z.namelist(), f'Missing {lib}'

    badging = subprocess.run(
        ['/root/workspace/pica-build-bin/aapt2', 'dump', 'badging', str(src)],
        capture_output=True, text=True)
    line = badging.stdout.splitlines()[0]
    import re as _re
    pub = (root / 'pubspec.yaml').read_text()
    vm = _re.search(r'^version:\s*([0-9.]+)\+(\d+)', pub, _re.M)
    assert vm, 'Cannot read version from pubspec.yaml'
    expected_name, expected_code = vm.group(1), vm.group(2)
    assert f"versionCode='{expected_code}'" in line and f"versionName='{expected_name}'" in line, line

    shutil.copyfile(src, dst)
    def sha(path):
        with path.open('rb') as fh:
            return hashlib.file_digest(fh, 'sha256').hexdigest()
    assert sha(src) == sha(dst)
    print(f'OK {dst} ({dst.stat().st_size / 1048576:.1f} MiB) sha256={sha(dst)}')
PY
