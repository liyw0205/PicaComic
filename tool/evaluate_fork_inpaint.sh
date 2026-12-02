#!/usr/bin/env bash
set -euo pipefail

project_dir="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$project_dir"
reference=f656aa86dd4c90232e99172361e0f88d8a29c62c
output_dir="${1:-$project_dir/build/inpaint-evaluation}"
mkdir -p "$output_dir"
output_dir="$(CDPATH= cd -- "$output_dir" && pwd)"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# Extract the fixed MIT reference separately; only its import is adapted.
git archive "$reference" LICENSE \
  lib/foundation/image_translation/inpaint.dart \
  lib/foundation/image_translation/translation_types.dart | tar -x -C "$work_dir"
source_dir="$work_dir/lib/foundation/image_translation"
sed -i "s|package:pica_comic/foundation/image_translation/translation_types.dart|translation_types.dart|" \
  "$source_dir/inpaint.dart"
cp tool/fork_inpaint/benchmark.dart.template "$source_dir/benchmark.dart"
dart --packages="$project_dir/.dart_tool/package_config.json" \
  "$source_dir/benchmark.dart" "$output_dir"
