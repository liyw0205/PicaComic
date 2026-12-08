#!/bin/sh
set -eu

if [ "$#" -gt 1 ]; then
    printf 'Usage: %s [output.tar.gz]\n' "$0" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=${1:-$root/project.tar.gz}
case "$output" in
    *.tar.gz) ;;
    *) printf 'Output must end in .tar.gz\n' >&2; exit 2 ;;
esac
case "$output" in
    /*) ;;
    *) output="$(pwd)/$output" ;;
esac
directory=$(dirname -- "$output")
mkdir -p "$directory"
scratch=$(mktemp -d "$directory/.pica-archive.XXXXXX")
trap 'rm -rf "$scratch"' EXIT HUP INT TERM

cd "$root"
git ls-files --cached -z > "$scratch/files"
tar --create --gzip --file "$scratch/project.tar.gz" \
    --anchored \
    --exclude='test' --exclude='test/*' \
    --exclude='test_live' --exclude='test_live/*' \
    --exclude='doc' --exclude='doc/*' \
    --exclude='docs' --exclude='docs/*' \
    --exclude='scripts' --exclude='scripts/*' \
    --exclude='tool' --exclude='tool/*' \
    --null --verbatim-files-from --files-from "$scratch/files"
mv -- "$scratch/project.tar.gz" "$output"
printf 'Created %s\n' "$output"
