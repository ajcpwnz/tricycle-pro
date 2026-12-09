#!/usr/bin/env bash
# The project registry and `tricycle projects`: registration by init and
# update, scan, forget, pruning, the lock field `toolkit`, the kinds, the
# `behind` and `local edits` counts, --json, -C, and a registry that cannot be
# written.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck source=tests/slim-toolkit.sh
source "$SCRIPT_DIR/slim-toolkit.sh"
KIT_ROOT="$TMP/toolkit"
make_slim_toolkit "$KIT_ROOT"
CLI="$KIT_ROOT/bin/tricycle"
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export TRICYCLE_REGISTRY="$TMP/registry"
unset TRICYCLE_NO_REGISTRY
VERSION=$(tr -d '[:space:]' < "$ROOT/VERSION")
fail() { echo "FAIL: $1"; exit 1; }
count() { grep -cxF "$1" "$TRICYCLE_REGISTRY" || true; }
# field <path> <json key>: one value from `projects --json`.
field() {
  "$CLI" projects --json | python3 -c '
import json, sys
rows = [r for r in json.load(sys.stdin) if r["path"] == sys.argv[1]]
print(json.dumps(rows[0][sys.argv[2]]))' "$1" "$2"
}
mkproject() { # <dir> [git]
  mkdir -p "$1"
  if [ "${2:-}" = "git" ]; then git -C "$1" init -q; fi
  (cd "$1" && echo fixture | "$CLI" init --preset single-app >/dev/null 2>&1) || fail "init failed in $1"
}

# init registers the project. A second run does not duplicate the entry.
A="$TMP/a"
mkproject "$A" git
[ "$(count "$A")" = "1" ] || fail "init did not register the project"
(cd "$A" && "$CLI" update >/dev/null 2>&1) || fail "update failed"
(cd "$A" && "$CLI" update >/dev/null 2>&1)
[ "$(count "$A")" = "1" ] || fail "a second run duplicated the entry"

# update registers a project that the registry does not hold.
: > "$TRICYCLE_REGISTRY"
(cd "$A" && "$CLI" update >/dev/null 2>&1)
[ "$(count "$A")" = "1" ] || fail "update did not register the project"

# The lock holds the toolkit version of the binary.
grep -q "^  \"toolkit\": \"$VERSION\",$" "$A/.tricycle.lock" || fail "the lock has no toolkit field with $VERSION"
[ "$(field "$A" version)" = "\"$VERSION\"" ] || fail "the list does not show the lock version"

# kind repo, behind 0 and local edits 0 right after update.
[ "$(field "$A" kind)" = '"repo"' ] || fail "kind is not repo"
[ "$(field "$A" behind)" = "0" ] || fail "behind is not 0 right after update: $(field "$A" behind)"
[ "$(field "$A" local_edits)" = "0" ] || fail "local edits is not 0 right after update"

# behind counts a deleted core-managed file. local edits counts an edited one.
rm "$A/.trc/templates/spec-template.md"
[ "$(field "$A" behind)" -gt 0 ] || fail "behind is 0 after a managed file was deleted"
echo "local edit" >> "$A/.claude/hooks/rename-on-kickoff.sh"
[ "$(field "$A" local_edits)" = "1" ] || fail "local edits does not count the edited file: $(field "$A" local_edits)"
(cd "$A" && "$CLI" update >/dev/null 2>&1)
[ "$(field "$A" behind)" = "0" ] || fail "behind is not 0 after the repair"

# The table shows the toolkit version of the binary and one row per project.
OUT=$("$CLI" projects)
printf '%s\n' "$OUT" | grep -q "^Toolkit version: $VERSION$" || fail "no header line with the toolkit version"
printf '%s\n' "$OUT" | grep -q "^$A  *repo  *$VERSION  *0  *0$" || { printf '%s\n' "$OUT"; fail "no table row for the project"; }

# $HOME shows as ~.
OUT=$(HOME="$TMP" "$CLI" projects)
printf '%s\n' "$OUT" | grep -q "^~/a " || fail "\$HOME is not shown as ~"

# A lock without the toolkit field lists as unknown.
B="$TMP/b"
mkproject "$B"
grep -v '"toolkit"' "$B/.tricycle.lock" > "$B/lock.tmp" && mv "$B/lock.tmp" "$B/.tricycle.lock"
[ "$(field "$B" version)" = "null" ] || fail "a lock without the field is not null in JSON"
"$CLI" projects | grep -q "^$B  *no-git  *unknown " || fail "a lock without the field does not list as unknown"
[ "$(field "$B" kind)" = '"no-git"' ] || fail "kind is not no-git"

# kind worktree for a linked worktree.
git -C "$A" add -A
git -C "$A" -c user.name=t -c user.email=t@example.test commit -qm base
git -C "$A" worktree add -q "$TMP/a-wt" -b wt >/dev/null 2>&1
(cd "$TMP/a-wt" && "$CLI" validate >/dev/null 2>&1) || true
[ "$(count "$TMP/a-wt")" = "1" ] || fail "a command in the worktree did not register it"
[ "$(field "$TMP/a-wt" kind)" = '"worktree"' ] || fail "kind is not worktree"

# --json parses, and each number is a number.
"$CLI" projects --json | python3 -c '
import json, sys
rows = json.load(sys.stdin)
assert len(rows) == 3, rows
for r in rows:
    assert set(r) == {"path", "kind", "version", "behind", "local_edits"}, r
    assert isinstance(r["behind"], int) and isinstance(r["local_edits"], int), r
' || fail "--json output is wrong"

# scan finds an unregistered project and prunes node_modules.
S="$TMP/scan"
mkdir -p "$S/one/two/proj" "$S/node_modules/pkg" "$S/.hidden/proj"
cp "$A/tricycle.config.yml" "$S/one/two/proj/"
cp "$A/tricycle.config.yml" "$S/node_modules/pkg/"
cp "$A/tricycle.config.yml" "$S/.hidden/proj/"
mkdir -p "$S/one/two/proj/presets/x" && cp "$A/tricycle.config.yml" "$S/one/two/proj/presets/x/"
OUT=$("$CLI" projects scan "$S")
printf '%s\n' "$OUT" | grep -qx "FOUND $S/one/two/proj" || { printf '%s\n' "$OUT"; fail "scan did not find the project"; }
[ "$(printf '%s\n' "$OUT" | grep -c '^FOUND ')" = "1" ] || { printf '%s\n' "$OUT"; fail "scan found a pruned or nested directory"; }
printf '%s\n' "$OUT" | grep -q "^The scan found 1 new project\. The registry holds 4 projects\.$" || { printf '%s\n' "$OUT"; fail "scan printed no count line"; }
OUT=$("$CLI" projects scan "$S")
! printf '%s\n' "$OUT" | grep -q '^FOUND ' || fail "a second scan reported the project as new"

# A deleted directory leaves the list, and the registry file.
rm -rf "$S/one"
! "$CLI" projects | grep -q "$S/one/two/proj" || fail "a deleted project is still listed"
[ "$(count "$S/one/two/proj")" = "0" ] || fail "a deleted project is still in the registry"

# forget removes one entry. A relative path and a ~ path work.
OUT=$(cd "$TMP" && "$CLI" projects forget b)
[ "$OUT" = "FORGOT $B" ] || fail "forget with a relative path printed: $OUT"
[ "$(count "$B")" = "0" ] || fail "forget did not remove the entry"
OUT=$(HOME="$TMP" "$CLI" projects forget "~/a-wt")
[ "$OUT" = "FORGOT $TMP/a-wt" ] || fail "forget with a ~ path printed: $OUT"
if "$CLI" projects forget "$B" >/dev/null 2>&1; then fail "forget of an unregistered path exited 0"; fi

# An empty registry prints the hint.
"$CLI" projects forget "$A" >/dev/null
"$CLI" projects | grep -q 'tricycle projects scan' || fail "an empty registry prints no hint"
[ "$("$CLI" projects --json)" = "[]" ] || fail "an empty registry is not [] in JSON"

# -C <dir> update gives the same result as update inside the dir.
C1="$TMP/c1"; C2="$TMP/c2"
mkproject "$C1"; mkproject "$C2"
for d in "$C1" "$C2"; do echo "local edit" >> "$d/.claude/hooks/rename-on-kickoff.sh"; rm "$d/.trc/templates/spec-template.md"; done
OUT1=$(cd "$C1" && "$CLI" update 2>&1)
OUT2=$(cd / && "$CLI" -C "$C2" update 2>&1)
strip() { sed -E 's/[0-9]{8}T[0-9]{6}Z/STAMP/g'; }
[ "$(printf '%s\n' "$OUT1" | strip)" = "$(printf '%s\n' "$OUT2" | strip)" ] || { diff <(printf '%s\n' "$OUT1") <(printf '%s\n' "$OUT2"); fail "-C output differs"; }
tree() { (cd "$1" && find . -type f ! -path './.trc/local/*' ! -name SOURCE | LC_ALL=C sort | xargs shasum -a 256); }
[ "$(tree "$C1")" = "$(tree "$C2")" ] || fail "-C result differs from a run inside the dir"
[ "$(count "$C2")" = "1" ] || fail "-C did not register the project"
if "$CLI" -C "$TMP/missing" update >/dev/null 2>&1; then fail "-C with a missing dir exited 0"; fi

# A registry that cannot be written does not fail update.
mkdir "$TMP/ro" && chmod 555 "$TMP/ro"
OUT=$(cd "$C1" && TRICYCLE_REGISTRY="$TMP/ro/sub/registry" "$CLI" update 2>&1) || { printf '%s\n' "$OUT"; fail "update failed when the registry cannot be written"; }
[ ! -e "$TMP/ro/sub" ] || [ "$(id -u)" = "0" ] || fail "the registry was written in a read-only dir"
OUT=$(cd "$C1" && TRICYCLE_REGISTRY="$TMP/c1/tricycle.config.yml/registry" "$CLI" update 2>&1) || { printf '%s\n' "$OUT"; fail "update failed when the registry path is not valid"; }

# TRICYCLE_NO_REGISTRY=1 registers nothing.
: > "$TRICYCLE_REGISTRY"
(cd "$C1" && TRICYCLE_NO_REGISTRY=1 "$CLI" update >/dev/null 2>&1)
[ ! -s "$TRICYCLE_REGISTRY" ] || fail "TRICYCLE_NO_REGISTRY=1 still registered the project"

echo "projects: OK"
