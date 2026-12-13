#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
build_mode="${1:-release}"
if [[ "$build_mode" != debug && "$build_mode" != release ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 2
fi
if [[ -z "${PREFIX:-}" || ! -d "$PREFIX/glibc/lib" ]]; then
  echo "This local build helper requires Termux with glibc installed." >&2
  exit 1
fi
for command in flutter proot node aapt2 unzip curl; do
  command -v "$command" >/dev/null
done
flutter_root="${PICA_FLUTTER_ROOT:-$(flutter --version --machine | node -e '
let text = "";
process.stdin.on("data", chunk => text += chunk);
process.stdin.on("end", () => process.stdout.write(JSON.parse(text).flutterRoot));
')}"
expected_flutter="$(tr -d '\r\n' < .flutter-version)"
engine="$(tr -d '\r\n' < "$flutter_root/bin/cache/engine.stamp")"
cache="${PICA_ANDROID_BUILD_CACHE:-$HOME/.cache/pica-android-build}"
dart_sdk="${PICA_DART_SDK:-$cache/$engine/dart-sdk}"
if [[ ! -x "$dart_sdk/bin/dart" ]]; then
  mkdir -p "$cache/$engine"
  archive="$cache/$engine/dart-sdk.zip"
  curl --fail --location --retry 3 \
    "${FLUTTER_STORAGE_BASE_URL:-https://storage.googleapis.com}/flutter_infra_release/flutter/$engine/dart-sdk-linux-arm64.zip" \
    --output "$archive"
  unzip -q "$archive" -d "$cache/$engine"
  rm -f "$archive"
fi

temporary="$(mktemp -d "${TMPDIR:-/tmp}/pica-android-build.XXXXXX")"
key_properties_created=0
cleanup() {
  status=$?
  trap - EXIT HUP INT TERM
  if ((key_properties_created)); then
    if ! rm -f "$root/android/key.properties"; then
      echo "Failed to remove temporary signing properties." >&2
      status=1
    fi
  fi
  rm -rf "$temporary"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

export PICA_FLUTTER_ROOT="$flutter_root"
bindings=(
  -b "$PREFIX/glibc/lib:/lib"
  -b "$PREFIX/bin:/usr/bin"
  -b "$dart_sdk:$flutter_root/bin/cache/dart-sdk"
  -b "$root/tool/termux_flutter_wrapper.sh:$flutter_root/bin/flutter"
)
run_flutter_environment() {
  env -u LD_PRELOAD -u LD_LIBRARY_PATH proot "${bindings[@]}" "$@"
}
run_flutter() {
  run_flutter_environment "$flutter_root/bin/flutter" "$@"
}
actual_flutter="$(run_flutter --version --machine | node -e '
let text = "";
process.stdin.on("data", chunk => text += chunk);
process.stdin.on("end", () => process.stdout.write(JSON.parse(text).frameworkVersion));
')"
if [[ "$actual_flutter" != "$expected_flutter" ]]; then
  echo "Expected Flutter $expected_flutter, found $actual_flutter." >&2
  exit 1
fi
run_flutter_environment "$flutter_root/bin/cache/dart-sdk/bin/dart" --version
LD_LIBRARY_PATH="$PREFIX/lib" aapt2 version >/dev/null

if [[ "$build_mode" == release ]]; then
  command -v qemu-x86_64 >/dev/null
  export PICA_AOT_SYSROOT="${PICA_AOT_SYSROOT:-$cache/x86_64-sysroot}"
  if [[ ! -f "$PICA_AOT_SYSROOT/lib64/ld-linux-x86-64.so.2" ]]; then
    mkdir -p "$PICA_AOT_SYSROOT/lib64" "$PICA_AOT_SYSROOT/lib/x86_64-linux-gnu"
    deb="$temporary/libc6.deb"
    curl --fail --location --retry 3 \
      'https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.36-9+deb12u14_amd64.deb' \
      --output "$deb"
    dpkg-deb --extract "$deb" "$temporary/libc6"
    cp -a "$temporary/libc6/lib/x86_64-linux-gnu/." "$PICA_AOT_SYSROOT/lib/x86_64-linux-gnu/"
    cp "$temporary/libc6/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2" \
      "$PICA_AOT_SYSROOT/lib64/ld-linux-x86-64.so.2"
  fi
  for target in android-arm-release android-arm64-release android-x64-release; do
    compiler="$flutter_root/bin/cache/artifacts/engine/$target/linux-x64/gen_snapshot"
    if [[ ! -x "$compiler" ]]; then
      echo "Missing Android AOT compiler: $compiler. Run flutter precache --android first." >&2
      exit 1
    fi
    directory="$temporary/$target/linux-arm64"
    mkdir -p "$directory"
    cp "$root/tool/termux_gen_snapshot_wrapper.sh" "$directory/gen_snapshot"
    bindings+=(-b "$directory:$flutter_root/bin/cache/artifacts/engine/$target/linux-arm64")
  done
  run_flutter_environment \
    "$flutter_root/bin/cache/artifacts/engine/android-arm64-release/linux-arm64/gen_snapshot" --version
fi

if [[ "$build_mode" == release && ! -f android/key.properties ]]; then
  node doc/android-signing/configure.cjs verify
  node - "$root" "$temporary/key.properties" <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const root = process.argv[2];
const directory = path.join(root, 'doc/android-signing');
const configuration = JSON.parse(fs.readFileSync(path.join(directory, 'signing.json'), 'utf8'));
const properties = [
  `storeFile=${path.join(directory, configuration.keystoreFile || 'release.jks')}`,
  `storePassword=${configuration.storePassword}`,
  `keyAlias=${configuration.keyAlias}`,
  `keyPassword=${configuration.keyPassword}`,
  '',
].join('\n');
fs.writeFileSync(process.argv[3], properties, { flag: 'wx', mode: 0o600 });
NODE
  if [[ -e android/key.properties ]]; then
    echo "android/key.properties appeared during setup; refusing to overwrite it." >&2
    exit 1
  fi
  mv "$temporary/key.properties" android/key.properties
  key_properties_created=1
fi

echo "Resolving locked dependencies and generating Android plugin configuration..."
run_flutter pub get --enforce-lockfile
run_flutter build apk "--$build_mode" --config-only
echo "Building $build_mode APKs with Flutter's matching Dart SDK..."
gradle_options=(-Pandroid.aapt2FromMavenOverride="$root/tool/aapt2")
if [[ "$build_mode" == release ]]; then
  gradle_options+=(-Ptree-shake-icons=true)
fi
(cd android && run_flutter_environment ./gradlew --no-daemon --no-parallel \
  "--max-workers=${PICA_GRADLE_WORKERS:-2}" \
  "-Dorg.gradle.jvmargs=-Xmx${PICA_GRADLE_HEAP:-2048m} -XX:MaxMetaspaceSize=512m -XX:ActiveProcessorCount=2 -Dfile.encoding=UTF-8" \
  -Pkotlin.compiler.execution.strategy=in-process \
  "assemble${build_mode^}" "${gradle_options[@]}")
FLUTTER_VERSION="$expected_flutter" bash tool/android_apk_metadata.sh \
  --apk-root "build/app/outputs/apk/$build_mode" --build-mode "$build_mode" \
  --output build/apk-metadata.json
node - "$key_properties_created" <<'NODE'
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const metadata = JSON.parse(fs.readFileSync('build/apk-metadata.json', 'utf8'));
const expectedSigner = process.argv[2] === '1'
  ? JSON.parse(fs.readFileSync('doc/android-signing/signing.json', 'utf8')).certificateSha256
  : null;
for (const apk of metadata.apks) {
  execFileSync('unzip', ['-tq', apk.path]);
  const entries = new Set(execFileSync('unzip', ['-Z1', apk.path], { encoding: 'utf8' }).trim().split('\n'));
  for (const abi of apk.abis) {
    for (const library of ['libflutter.so', 'libqjs.so', 'libc++_shared.so']) {
      if (!entries.has(`lib/${abi}/${library}`)) throw new Error(`${apk.name}: missing ${abi}/${library}`);
    }
  }
  if (expectedSigner && apk.signerSha256 !== expectedSigner) {
    throw new Error(`${apk.name}: signing certificate differs from the CI release key`);
  }
  console.log(`${apk.name}: ${(apk.sizeBytes / 1048576).toFixed(1)} MiB; native libraries and signing verified`);
}
NODE
printf '\n%s APKs:\n' "$build_mode"
find "build/app/outputs/apk/$build_mode" -maxdepth 1 -type f -name '*.apk' -print | sort
