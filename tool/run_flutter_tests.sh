#!/usr/bin/env bash
set -euo pipefail

# Local runs stay serial; CI opts into file-level concurrency. Each Flutter
# test file retains its own isolate and suite-local setup/teardown.
jobs="${FLUTTER_TEST_CONCURRENCY:-1}"
if ! [[ "$jobs" =~ ^[1-9][0-9]*$ ]]; then
  echo "FLUTTER_TEST_CONCURRENCY must be a positive integer" >&2
  exit 2
fi

run_performance="${FLUTTER_TEST_PERFORMANCE:-0}"
if [[ "$run_performance" != 0 && "$run_performance" != 1 ]]; then
  echo "FLUTTER_TEST_PERFORMANCE must be 0 or 1" >&2
  exit 2
fi
# Benchmarks are opt-in, including tag builds. Do not inherit a stale opt-in.
export PICA_RUN_PERF_TESTS="$run_performance"

declare -A seen_files=()
deduped_args=()
for arg in "$@"; do
  if [[ "$arg" == test/*.dart && -f "$arg" ]]; then
    if [[ -n "${seen_files[$arg]+x}" ]]; then
      continue
    fi
    seen_files["$arg"]=1
  fi
  deduped_args+=("$arg")
done
flutter_args=("${deduped_args[@]}")

# Local iteration can select the affected suites without changing the full
# tag gate. Values are whitespace-separated paths; duplicate paths are removed
# across both explicit arguments and the environment list.
if [[ -n "${FLUTTER_TEST_FILES:-}" ]]; then
  read -r -a requested_files <<<"$FLUTTER_TEST_FILES"
  for file in "${requested_files[@]}"; do
    if [[ "$file" != test/*_test.dart || ! -f "$file" ]]; then
      echo "FLUTTER_TEST_FILES contains a missing or non-test Dart file: $file" >&2
      exit 2
    fi
    if [[ -z "${seen_files[$file]+x}" ]]; then
      flutter_args+=("$file")
      seen_files["$file"]=1
    fi
  done
fi

# Flutter's native sharding loads every suite in every job. Partition files
# instead so compilation, isolate startup and setUpAll happen only once.
shards="${FLUTTER_TEST_SHARDS:-1}"
shard="${FLUTTER_TEST_SHARD_INDEX:-0}"
if ! [[ "$shards" =~ ^[1-9][0-9]{0,3}$ && "$shard" =~ ^(0|[1-9][0-9]{0,3})$ ]] ||
    (( shard >= shards )); then
  echo "Invalid FLUTTER_TEST_SHARDS / FLUTTER_TEST_SHARD_INDEX" >&2
  exit 2
fi
if (( shards > 1 )); then
  for arg in "${flutter_args[@]}"; do
    if [[ "$arg" == test || "$arg" == test/* || "$arg" == --total-shards* || "$arg" == --shard-index* ]]; then
      echo "File sharding requires the default test directory without native sharding" >&2
      exit 2
    fi
  done
  mapfile -d '' -t all_files < <(find test -type f -name '*_test.dart' -print0 | LC_ALL=C sort -z)
  selected=0
  for (( index=shard; index<${#all_files[@]}; index+=shards )); do
    flutter_args+=("${all_files[$index]}")
    selected=$((selected + 1))
  done
  if (( selected == 0 )); then
    echo "Flutter test shard is empty" >&2
    exit 2
  fi
  echo "Flutter test shard $shard/$shards: $selected/${#all_files[@]} files"
fi

if [[ -n "${FLUTTER_TEST_NAME:-}" ]]; then
  flutter_args+=(--name "$FLUTTER_TEST_NAME")
fi

if [[ -n "${FLUTTER_TEST_REPORT:-}" ]]; then
  mkdir -p "$(dirname "$FLUTTER_TEST_REPORT")"
  flutter_args+=(--file-reporter="json:$FLUTTER_TEST_REPORT")
fi

exec flutter test --no-pub --concurrency="$jobs" --fail-fast "${flutter_args[@]}"
