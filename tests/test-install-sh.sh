#!/usr/bin/env bash
# Guards `install.sh --install`:
#   - an install over an old tree swaps the whole tree, so no file stays
#     that the tarball does not hold;
#   - a broken tarball leaves the old install intact;
#   - fish gets `fish_add_path`, other shells get the export line, and a
#     second run does not add the line again.
# No network: TRICYCLE_REPO points at file:// tarballs. HOME points at a
# temp dir and TRICYCLE_BIN_DIR keeps the symlink out of /usr/local/bin.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*"; exit 1; }

tree_sum() {
    (cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$(cksum < "$f")" "$f"
    done)
}

assert_no_siblings() {
    local left
    left=$(find "$(dirname "$1")" -maxdepth 1 \( -name "$(basename "$1").new.*" -o -name "$(basename "$1").old.*" \))
    [ -z "$left" ] || fail "leftover sibling directories: $left"
}

# make_remote <name> <version>: build a tarball, print its path.
make_remote() {
    local src="$TMP/$1/tricycle-pro-main"
    mkdir -p "$src/bin/lib" "$src/docs"
    cp "$REPO_ROOT/bin/tricycle" "$src/bin/tricycle"
    cp "$REPO_ROOT/bin/lib/"*.sh "$src/bin/lib/"
    printf 'doc\n' > "$src/docs/x.md"
    printf '%s\n' "$2" > "$src/VERSION"
    tar czf "$TMP/$1.tar.gz" -C "$TMP/$1" tricycle-pro-main
    printf '%s\n' "$TMP/$1.tar.gz"
}

# run_install <home> <shell> <tarball> [target]
# PATH is fixed so that the temp bin dir is never on it already.
run_install() {
    local home="$1" shell="$2" tarball="$3"
    shift 3
    HOME="$home" SHELL="$shell" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        TRICYCLE_BIN_DIR="$home/.local/bin" TRICYCLE_REPO="file://$tarball" \
        bash "$INSTALL_SH" --install "$@" 2>&1
}

R1=$(make_remote r1 3.2.1)
R2=$(make_remote r2 3.3.0)

# ── Fresh install to an explicit target ─────────────────────────────────────
H1="$TMP/home1"
mkdir -p "$H1"
TARGET="$H1/tools/tricycle-pro"
OUT=$(run_install "$H1" /bin/zsh "$R1" "$TARGET") || fail "fresh install exited non-zero: $OUT"
[ "$(cat "$TARGET/VERSION")" = "3.2.1" ] || fail "fresh install has the wrong VERSION"
printf '%s\n' "$OUT" | grep -q 'Tricycle Pro v3\.2\.1 installed' || fail "installed version not printed: $OUT"
[ -L "$H1/.local/bin/tricycle" ] || fail "no symlink in TRICYCLE_BIN_DIR"
VOUT=$("$H1/.local/bin/tricycle" --version 2>&1) || fail "the symlink does not run"
[ "$VOUT" = "tricycle-pro 3.2.1" ] || fail "the symlink prints the wrong version: $VOUT"
assert_no_siblings "$TARGET"

# ── Install over an old tree: nothing stays that the tarball does not hold ──
printf 'stale\n' > "$TARGET/bin/lib/stale.sh"
printf 'stale\n' > "$TARGET/STALE.txt"
mkdir -p "$TARGET/olddir"
printf 'stale\n' > "$TARGET/olddir/f"
OUT=$(run_install "$H1" /bin/zsh "$R2" "$TARGET") || fail "install over an old tree exited non-zero: $OUT"
[ "$(cat "$TARGET/VERSION")" = "3.3.0" ] || fail "install over an old tree has the wrong VERSION"
EXPECT=$(cd "$TMP/r2/tricycle-pro-main" && find . | LC_ALL=C sort)
ACTUAL=$(cd "$TARGET" && find . | LC_ALL=C sort)
[ "$EXPECT" = "$ACTUAL" ] || fail "installed tree differs from the tarball:
$(diff <(printf '%s\n' "$EXPECT") <(printf '%s\n' "$ACTUAL") || true)"
VOUT=$("$H1/.local/bin/tricycle" --version 2>&1) || fail "the symlink does not run after the swap"
[ "$VOUT" = "tricycle-pro 3.3.0" ] || fail "the symlink prints the wrong version after the swap: $VOUT"
assert_no_siblings "$TARGET"

# ── A broken tarball leaves the old install intact ──────────────────────────
BAD_SRC="$TMP/rbad/tricycle-pro-main"
mkdir -p "$BAD_SRC/bin/lib"
printf '#!/usr/bin/env bash\nif then (\n' > "$BAD_SRC/bin/tricycle"
printf '9.0.0\n' > "$BAD_SRC/VERSION"
tar czf "$TMP/rbad.tar.gz" -C "$TMP/rbad" tricycle-pro-main
BEFORE=$(tree_sum "$TARGET")
if OUT=$(run_install "$H1" /bin/zsh "$TMP/rbad.tar.gz" "$TARGET"); then
    fail "broken tarball was accepted: $OUT"
fi
[ "$(tree_sum "$TARGET")" = "$BEFORE" ] || fail "old install changed after a broken tarball"
assert_no_siblings "$TARGET"

# A tarball with no VERSION is refused too.
NOVER_SRC="$TMP/rnover/tricycle-pro-main"
mkdir -p "$NOVER_SRC/bin/lib"
cp "$REPO_ROOT/bin/tricycle" "$NOVER_SRC/bin/tricycle"
tar czf "$TMP/rnover.tar.gz" -C "$TMP/rnover" tricycle-pro-main
if OUT=$(run_install "$H1" /bin/zsh "$TMP/rnover.tar.gz" "$TARGET"); then
    fail "tarball with no VERSION was accepted: $OUT"
fi
[ "$(tree_sum "$TARGET")" = "$BEFORE" ] || fail "old install changed after a tarball with no VERSION"
assert_no_siblings "$TARGET"

# ── A directory that is not an install is refused ───────────────────────────
mkdir -p "$TMP/notinstall"
printf 'mine\n' > "$TMP/notinstall/keep.txt"
if OUT=$(run_install "$H1" /bin/zsh "$R1" "$TMP/notinstall"); then
    fail "a non-install directory was replaced: $OUT"
fi
[ -f "$TMP/notinstall/keep.txt" ] || fail "a file in a non-install directory is gone"

# ── zsh: export line, default target, no duplicate on a second run ──────────
ZRC="$H1/.zshrc"
[ "$(grep -cF "export PATH=\"$H1/.local/bin:\$PATH\"" "$ZRC")" = "1" ] \
    || fail "zsh rc does not hold exactly one export line: $(cat "$ZRC")"
if grep -q 'fish_add_path' "$ZRC"; then fail "zsh rc holds fish_add_path"; fi

H2="$TMP/home2"
mkdir -p "$H2"
OUT=$(run_install "$H2" /bin/zsh "$R1") || fail "default-target install exited non-zero: $OUT"
[ "$(cat "$H2/.tricycle-pro/VERSION")" = "3.2.1" ] || fail "default target is not \$HOME/.tricycle-pro"
OUT=$(run_install "$H2" /bin/zsh "$R2") || fail "second zsh install exited non-zero: $OUT"
[ "$(grep -c 'export PATH=' "$H2/.zshrc")" = "1" ] || fail "zsh export line duplicated: $(cat "$H2/.zshrc")"

# ── fish: fish_add_path, no export line, no duplicate on a second run ───────
H3="$TMP/home3"
mkdir -p "$H3"
OUT=$(run_install "$H3" /usr/bin/fish "$R1") || fail "fish install exited non-zero: $OUT"
FRC="$H3/.config/fish/config.fish"
[ -f "$FRC" ] || fail "config.fish not written"
grep -qF "fish_add_path \"$H3/.local/bin\"" "$FRC" || fail "config.fish has no fish_add_path line: $(cat "$FRC")"
if grep -q 'export PATH=' "$FRC"; then fail "config.fish holds the bash export line"; fi
OUT=$(run_install "$H3" /usr/bin/fish "$R2") || fail "second fish install exited non-zero: $OUT"
[ "$(grep -c 'fish_add_path' "$FRC")" = "1" ] || fail "fish_add_path line duplicated: $(cat "$FRC")"

# An rc file that already holds the bash export form counts as present.
H4="$TMP/home4"
mkdir -p "$H4/.config/fish"
printf 'export PATH="%s/.local/bin:$PATH"\n' "$H4" > "$H4/.config/fish/config.fish"
OUT=$(run_install "$H4" /usr/bin/fish "$R1") || fail "fish install over an old rc exited non-zero: $OUT"
if grep -q 'fish_add_path' "$H4/.config/fish/config.fish"; then
    fail "a line was added although the directory was already present"
fi

# Nothing was written outside the temp homes.
[ ! -e "$TMP/home1/.tricycle-pro" ] || fail "explicit-target install also wrote the default target"

echo "install-sh: OK"
