#!/usr/bin/env bash
# build-manifest.sh — write bin/manifest.sums: the sha256 of every file version
# that the toolkit released, one per line, sorted.
#
# Usage: bin/build-manifest.sh [--check|--stdout]
#   --check   write nothing. Exit 1 when a file in the working tree has no line
#             in the manifest.
#   --stdout  print the manifest. Write no file.
#
# `tricycle update` reads the manifest. A project file whose sha256 is in it
# holds content that trc wrote, so trc may replace it. All other content is a
# local edit and stays.
#
# The script reads every blob that the history of HEAD holds below the source
# directories, and the files in the working tree. Run it in a full git clone
# of the toolkit, before each release commit. The same history gives the same
# file. The hash of the empty file is never written: an empty file proves
# nothing.
set -euo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/bin/manifest.sums"
# The directories whose files `tricycle init`, `update` and `add` install.
SOURCES=(core/commands core/blocks core/templates core/scripts/bash core/agents core/hooks core/skills modules)
EMPTY="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

if command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"; else SHA="shasum -a 256"; fi

# The hashes of the files in the working tree.
tree_sums() {
  local d dirs=()
  for d in "${SOURCES[@]}"; do
    if [ -d "$ROOT/$d" ]; then dirs+=("$d"); fi
  done
  [ "${#dirs[@]}" -gt 0 ] || return 0
  (cd "$ROOT" && find "${dirs[@]}" -type f ! -name .DS_Store ! -name Thumbs.db -print0 \
    | xargs -0 $SHA | cut -c1-64)
}

if [ "${1:-}" = "--check" ]; then
  [ -f "$OUT" ] || { echo "Error: $OUT is missing. Run bin/build-manifest.sh." >&2; exit 1; }
  missing=$(tree_sums | grep -v "^$EMPTY\$" | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$OUT" | wc -l | tr -d ' ')
  if [ "$missing" -ne 0 ]; then
    echo "Error: bin/manifest.sums is stale: $missing file versions are not in it. Run bin/build-manifest.sh." >&2
    exit 1
  fi
  echo "manifest: OK"
  exit 0
fi

git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 \
  || { echo "Error: $ROOT is not a git checkout. The manifest needs the history." >&2; exit 1; }
if [ "$(git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null)" = "true" ]; then
  echo "Error: $ROOT is a shallow clone. The manifest needs the full history." >&2
  exit 1
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/tricycle-manifest-XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# Every blob id that a commit reachable from HEAD put below a source directory.
# Mode 100644 and 100755 only: no symlink, no submodule.
git -C "$ROOT" log --raw --no-abbrev --no-renames -m --format= HEAD -- "${SOURCES[@]}" \
  | awk '/^:/ && ($2 == "100644" || $2 == "100755") && $4 !~ /^0+$/ { print $4 }' \
  | LC_ALL=C sort -u > "$TMP/blobs"

mkdir "$TMP/blob"
while IFS= read -r id; do
  git -C "$ROOT" cat-file blob "$id" > "$TMP/blob/$id"
done < "$TMP/blobs"

{
  if [ -s "$TMP/blobs" ]; then
    (cd "$TMP/blob" && xargs $SHA < "$TMP/blobs" | cut -c1-64)
  fi
  tree_sums
} | grep -v "^$EMPTY\$" | LC_ALL=C sort -u > "$TMP/sums"

if [ "${1:-}" = "--stdout" ]; then
  cat "$TMP/sums"
  exit 0
fi
mv -f "$TMP/sums" "$OUT"
echo "WRITE bin/manifest.sums ($(wc -l < "$OUT" | tr -d ' ') lines)"
