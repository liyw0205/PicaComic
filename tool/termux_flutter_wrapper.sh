#!/system/bin/sh
set -eu

root="${PICA_FLUTTER_ROOT:?Run tool/build_android_local.sh instead}"
exec "$root/bin/cache/dart-sdk/bin/dart" \
  --packages="$root/packages/flutter_tools/.dart_tool/package_config.json" \
  "$root/packages/flutter_tools/bin/flutter_tools.dart" "$@"
