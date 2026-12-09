#!/usr/bin/env bash
# bin/manifest.sums lists the sha256 of every file version that the toolkit
# released. This test fails when the manifest is stale: a file under a source
# directory has no line in it. The fix: run bin/build-manifest.sh.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
export TRICYCLE_REGISTRY="$TMP/registry"
fail() { echo "FAIL: $1"; exit 1; }
MANIFEST="$ROOT/bin/manifest.sums"
BUILD="$ROOT/bin/build-manifest.sh"

[ -f "$MANIFEST" ] || fail "bin/manifest.sums is missing. Run bin/build-manifest.sh."

# The format: one full sha256 per line, sorted, each line once, no empty-file hash.
! grep -qvE '^[0-9a-f]{64}$' "$MANIFEST" || fail "bin/manifest.sums has a line that is not a sha256. Run bin/build-manifest.sh."
LC_ALL=C sort -u "$MANIFEST" | cmp -s - "$MANIFEST" || fail "bin/manifest.sums is not sorted and unique. Run bin/build-manifest.sh."
! grep -q '^e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855$' "$MANIFEST" \
  || fail "bin/manifest.sums holds the hash of the empty file. Run bin/build-manifest.sh."

# Every file under the source directories has its hash in the manifest.
OUT=$(bash "$BUILD" --check 2>&1) || fail "$OUT"

# --check finds a stale manifest, and the message names the script.
mkdir -p "$TMP/kit/bin" "$TMP/kit/core/hooks"
cp "$BUILD" "$TMP/kit/bin/" && cp "$MANIFEST" "$TMP/kit/bin/"
cp "$ROOT/core/hooks/rename-on-kickoff.sh" "$TMP/kit/core/hooks/"
bash "$TMP/kit/bin/build-manifest.sh" --check >/dev/null 2>&1 || fail "--check failed with only known files"
echo "a file version that no release holds" > "$TMP/kit/core/hooks/new-hook.sh"
if OUT=$(bash "$TMP/kit/bin/build-manifest.sh" --check 2>&1); then fail "--check passed with a file that is not in the manifest"; fi
printf '%s\n' "$OUT" | grep -q "Run bin/build-manifest.sh" || fail "the stale message does not name the script: $OUT"
# An empty file needs no line.
: > "$TMP/kit/core/hooks/new-hook.sh"
bash "$TMP/kit/bin/build-manifest.sh" --check >/dev/null 2>&1 || fail "--check wants a line for an empty file"
# Outside a git checkout the script writes nothing.
if bash "$TMP/kit/bin/build-manifest.sh" >/dev/null 2>&1; then fail "the build ran outside a git checkout"; fi
cmp -s "$MANIFEST" "$TMP/kit/bin/manifest.sums" || fail "a refused build changed the manifest"

# In a full git checkout: the build is deterministic, and the manifest holds
# every line of it.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 \
   && [ "$(git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null)" != "true" ]; then
  bash "$BUILD" --stdout > "$TMP/one"
  bash "$BUILD" --stdout > "$TMP/two"
  cmp -s "$TMP/one" "$TMP/two" || fail "two builds of the manifest differ"
  [ -z "$(LC_ALL=C comm -23 "$TMP/one" "$MANIFEST")" ] \
    || fail "bin/manifest.sums is stale: the history holds file versions that are not in it. Run bin/build-manifest.sh."
else
  echo "SKIP: the history cases need a full git checkout of the toolkit"
fi

# The manifest is not installed into a project.
# shellcheck source=tests/slim-toolkit.sh
source "$SCRIPT_DIR/slim-toolkit.sh"
make_slim_toolkit "$TMP/toolkit"
mkdir "$TMP/p" && cd "$TMP/p"
echo fixture | "$TMP/toolkit/bin/tricycle" init --preset single-app >/dev/null 2>&1 || fail "init failed"
[ -z "$(find "$TMP/p" -name 'manifest.sums' -o -name 'build-manifest.sh')" ] || fail "init installed the manifest into the project"

echo "manifest: OK"
