#!/usr/bin/env bash
# Guards the fix for the self-replace race in `tricycle update-self`:
# the finalize step must run via `exec` into a standalone script so the
# old bin/tricycle process is gone before the new files overwrite its
# tree. If the old pattern (copy-in-place, then return) came back, bash
# would emit "unexpected EOF" noise on some systems.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Build a fake toolkit root that mirrors the install layout.
TOOLKIT="$TMP/toolkit"
mkdir -p "$TOOLKIT/bin/lib" "$TOOLKIT/core" "$TOOLKIT/generators" \
         "$TOOLKIT/modules" "$TOOLKIT/presets"

cp "$REPO_ROOT/bin/tricycle" "$TOOLKIT/bin/tricycle"
cp "$REPO_ROOT/bin/lib/"*.sh "$TOOLKIT/bin/lib/"
printf '0.0.1\n' > "$TOOLKIT/VERSION"

# Build a "remote" tarball with a newer version. Use a recognizable
# sentinel file so we can assert the new tree landed.
REMOTE_SRC="$TMP/remote/tricycle-pro-main"
mkdir -p "$REMOTE_SRC/bin/lib" "$REMOTE_SRC/core" "$REMOTE_SRC/generators" \
         "$REMOTE_SRC/modules" "$REMOTE_SRC/presets"
cp "$REPO_ROOT/bin/tricycle" "$REMOTE_SRC/bin/tricycle"
cp "$REPO_ROOT/bin/lib/"*.sh "$REMOTE_SRC/bin/lib/"
printf 'UPDATED\n' > "$REMOTE_SRC/core/sentinel.txt"
printf '9.9.9\n' > "$REMOTE_SRC/VERSION"

TARBALL="$TMP/remote.tar.gz"
tar czf "$TARBALL" -C "$TMP/remote" tricycle-pro-main

# Run update-self against the local tarball. Capture stderr to assert
# there are NO bash parse errors (the signature of the old race).
OUTPUT_STDERR=$(TRICYCLE_REPO="file://$TARBALL" "$TOOLKIT/bin/tricycle" update-self 2>&1 >/dev/null || true)

if printf '%s' "$OUTPUT_STDERR" | grep -qi 'unexpected EOF'; then
    echo "FAIL: update-self emitted 'unexpected EOF' — self-replace race re-introduced"
    printf '%s\n' "$OUTPUT_STDERR"
    exit 1
fi
if printf '%s' "$OUTPUT_STDERR" | grep -Ei 'syntax error|parse error'; then
    echo "FAIL: update-self emitted a parse/syntax error"
    printf '%s\n' "$OUTPUT_STDERR"
    exit 1
fi

# Verify the update actually happened.
[ "$(cat "$TOOLKIT/VERSION")" = "9.9.9" ] \
    || { echo "FAIL: VERSION not bumped"; cat "$TOOLKIT/VERSION"; exit 1; }
[ -f "$TOOLKIT/core/sentinel.txt" ] \
    || { echo "FAIL: core/ not replaced — sentinel missing"; exit 1; }

# The updated bin/tricycle must remain executable and syntactically valid.
[ -x "$TOOLKIT/bin/tricycle" ] || { echo "FAIL: bin/tricycle not executable"; exit 1; }
bash -n "$TOOLKIT/bin/tricycle" || { echo "FAIL: bin/tricycle syntax invalid after update"; exit 1; }

# The finalize script must have cleaned up its own tmpdir.
# (We can't assert the exact path — just that no stray *.sh finalize
# scripts are hanging around in /tmp from this run.)

# Idempotency: running update-self again with the same tarball where
# VERSION already matches should exit cleanly with "Already up to date".
OUTPUT_STDOUT=$(TRICYCLE_REPO="file://$TARBALL" "$TOOLKIT/bin/tricycle" update-self 2>/dev/null)
printf '%s' "$OUTPUT_STDOUT" | grep -q "Already up to date" \
    || { echo "FAIL: second run did not short-circuit"; printf '%s\n' "$OUTPUT_STDOUT"; exit 1; }

# ── Swap, version order, --check, symlink, git checkout ─────────────────────

fail() { echo "FAIL: $*"; exit 1; }

# Print one checksum line per file of a tree, to compare two states.
tree_sum() {
    (cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$(cksum < "$f")" "$f"
    done)
}

# No .new.* or .old.* sibling of the toolkit root may stay behind.
assert_no_siblings() {
    local left
    left=$(find "$(dirname "$1")" -maxdepth 1 \( -name "$(basename "$1").new.*" -o -name "$(basename "$1").old.*" \))
    [ -z "$left" ] || fail "leftover sibling directories: $left"
}

# make_remote <name> <version>: build a tarball, print its path.
make_remote() {
    local src="$TMP/$1/tricycle-pro-main"
    mkdir -p "$src/bin/lib" "$src/core" "$src/docs"
    cp "$REPO_ROOT/bin/tricycle" "$src/bin/tricycle"
    cp "$REPO_ROOT/bin/lib/"*.sh "$src/bin/lib/"
    printf 'doc\n' > "$src/docs/x.md"
    printf '%s\n' "$2" > "$src/VERSION"
    tar czf "$TMP/$1.tar.gz" -C "$TMP/$1" tricycle-pro-main
    printf '%s\n' "$TMP/$1.tar.gz"
}

# make_toolkit <dir> <version>: build a fake installed toolkit.
make_toolkit() {
    mkdir -p "$1/bin/lib" "$1/core"
    cp "$REPO_ROOT/bin/tricycle" "$1/bin/tricycle"
    cp "$REPO_ROOT/bin/lib/"*.sh "$1/bin/lib/"
    printf '%s\n' "$2" > "$1/VERSION"
}

assert_no_siblings "$TOOLKIT"

# Stale files go, files outside the old five directories arrive.
T2="$TMP/t2"
make_toolkit "$T2" 1.0.0
printf 'stale\n' > "$T2/bin/lib/stale.sh"
printf 'stale\n' > "$T2/STALE.txt"
R2=$(make_remote r2 1.0.10)
OUT=$(TRICYCLE_REPO="file://$R2" "$T2/bin/tricycle" update-self 2>&1) \
    || fail "update 1.0.0 to 1.0.10 exited non-zero: $OUT"
[ "$(cat "$T2/VERSION")" = "1.0.10" ] || fail "1.0.10 not installed over 1.0.0 (numeric order)"
[ ! -e "$T2/bin/lib/stale.sh" ] || fail "stale file in bin/lib survived the update"
[ ! -e "$T2/STALE.txt" ] || fail "stale file at the root survived the update"
[ -f "$T2/docs/x.md" ] || fail "docs/x.md from the tarball is missing"
[ ! -d "$T2/bin/bin" ] || fail "bin/bin was created"
[ -x "$T2/bin/tricycle" ] || fail "bin/tricycle not executable after the swap"
printf '%s\n' "$OUT" | grep -q '^Updated to v1\.0\.10\.$' || fail "no 'Updated to' line: $OUT"
printf '%s\n' "$OUT" | grep -qx 'Run tricycle projects to see which projects are behind\.' \
    || fail "no 'Run tricycle projects' line: $OUT"
assert_no_siblings "$T2"

# A lower remote version is refused, and --force accepts it.
R_LOW=$(make_remote rlow 1.0.9)
BEFORE=$(tree_sum "$T2")
if OUT=$(TRICYCLE_REPO="file://$R_LOW" "$T2/bin/tricycle" update-self 2>&1); then
    fail "lower remote version was not refused: $OUT"
fi
printf '%s' "$OUT" | grep -q '1\.0\.9' || fail "refusal does not name the remote version: $OUT"
printf '%s' "$OUT" | grep -q '1\.0\.10' || fail "refusal does not name the installed version: $OUT"
[ "$(tree_sum "$T2")" = "$BEFORE" ] || fail "tree changed after a refused downgrade"
assert_no_siblings "$T2"
TRICYCLE_REPO="file://$R_LOW" "$T2/bin/tricycle" update-self --force >/dev/null 2>&1 \
    || fail "--force downgrade exited non-zero"
[ "$(cat "$T2/VERSION")" = "1.0.9" ] || fail "--force did not install the lower version"
assert_no_siblings "$T2"

# An equal version changes nothing, and --force installs it again. The second
# case removes the stale files that an older, merging update-self left behind.
echo stale > "$T2/STALE2.txt"
OUT=$(TRICYCLE_REPO="file://$R_LOW" "$T2/bin/tricycle" update-self 2>&1) \
    || fail "update-self on an equal version exited non-zero: $OUT"
printf '%s' "$OUT" | grep -q 'Already up to date' || fail "equal version did not say 'Already up to date': $OUT"
[ -e "$T2/STALE2.txt" ] || fail "equal version without --force changed the tree"
TRICYCLE_REPO="file://$R_LOW" "$T2/bin/tricycle" update-self --force >/dev/null 2>&1 \
    || fail "--force on an equal version exited non-zero"
[ ! -e "$T2/STALE2.txt" ] || fail "--force on an equal version left a stale file"
[ "$(cat "$T2/VERSION")" = "1.0.9" ] || fail "--force on an equal version changed the version"
assert_no_siblings "$T2"

# A tarball with a syntax error in bin/tricycle changes nothing.
BAD_SRC="$TMP/rbad/tricycle-pro-main"
mkdir -p "$BAD_SRC/bin/lib"
printf '#!/usr/bin/env bash\nif then (\n' > "$BAD_SRC/bin/tricycle"
printf '5.0.0\n' > "$BAD_SRC/VERSION"
tar czf "$TMP/rbad.tar.gz" -C "$TMP/rbad" tricycle-pro-main
BEFORE=$(tree_sum "$T2")
if OUT=$(TRICYCLE_REPO="file://$TMP/rbad.tar.gz" "$T2/bin/tricycle" update-self 2>&1); then
    fail "broken tarball was accepted: $OUT"
fi
[ "$(tree_sum "$T2")" = "$BEFORE" ] || fail "tree changed after a broken tarball"
assert_no_siblings "$T2"

# --check prints the three lines and changes nothing.
BEFORE=$(tree_sum "$T2")
OUT=$(TRICYCLE_REPO="file://$R2" "$T2/bin/tricycle" update-self --check 2>&1) \
    || fail "--check exited non-zero"
[ "$OUT" = "installed: 1.0.9
available: 1.0.10
update available" ] || fail "--check output (update available) wrong: $OUT"
OUT=$(TRICYCLE_REPO="file://$R_LOW" "$T2/bin/tricycle" update-self --check 2>&1) \
    || fail "--check exited non-zero"
printf '%s\n' "$OUT" | grep -qx 'up to date' || fail "--check output (up to date) wrong: $OUT"
R_OLDER=$(make_remote rolder 0.9)
OUT=$(TRICYCLE_REPO="file://$R_OLDER" "$T2/bin/tricycle" update-self --check 2>&1) \
    || fail "--check exited non-zero"
printf '%s\n' "$OUT" | grep -qx 'installed is newer' || fail "--check output (installed is newer) wrong: $OUT"
[ "$(tree_sum "$T2")" = "$BEFORE" ] || fail "--check changed the tree"
assert_no_siblings "$T2"

# Through a symlink: the update works and the symlink runs the new version.
mkdir -p "$TMP/pathbin"
ln -s "$T2/bin/tricycle" "$TMP/pathbin/tricycle"
TRICYCLE_REPO="file://$R2" "$TMP/pathbin/tricycle" update-self >/dev/null 2>&1 \
    || fail "update through a symlink exited non-zero"
[ "$(cat "$T2/VERSION")" = "1.0.10" ] || fail "update through a symlink did not land"
[ -L "$TMP/pathbin/tricycle" ] || fail "the symlink is gone"
OUT=$("$TMP/pathbin/tricycle" --version 2>&1) || fail "the symlink does not run after the update"
[ "$OUT" = "tricycle-pro 1.0.10" ] || fail "the symlink runs the wrong version: $OUT"
assert_no_siblings "$T2"

# A git checkout is refused.
T3="$TMP/t3"
make_toolkit "$T3" 0.0.1
mkdir "$T3/.git"
BEFORE=$(tree_sum "$T3")
if OUT=$(TRICYCLE_REPO="file://$R2" "$T3/bin/tricycle" update-self 2>&1); then
    fail "git checkout was not refused: $OUT"
fi
printf '%s' "$OUT" | grep -q 'git pull' || fail "git refusal does not say 'git pull': $OUT"
[ "$(tree_sum "$T3")" = "$BEFORE" ] || fail "git checkout changed"
[ -d "$T3/.git" ] || fail ".git is gone"

echo "update-self-exec: OK"
