#!/usr/bin/env bash
# `tricycle update --all` updates each registered project in a child process,
# skips worktrees, dirty projects and the toolkit repo, keeps local edits, and
# never commits.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck source=tests/slim-toolkit.sh
source "$SCRIPT_DIR/slim-toolkit.sh"
KIT_ROOT="$TMP/toolkit"
make_slim_toolkit "$KIT_ROOT"
CLI="$KIT_ROOT/bin/tricycle"
trap 'rm -rf "$TMP"' EXIT
export TRICYCLE_REGISTRY="$TMP/registry"
VERSION=$(tr -d '[:space:]' < "$ROOT/VERSION")
fail() { echo "FAIL: $1"; exit 1; }
tree() { (cd "$1" && find . -type f ! -path './.git/*' | LC_ALL=C sort | xargs shasum -a 256); }
commit() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.test commit -qm "$2"; }
# row <output> <project dir>: the summary table row of one project.
row() { printf '%s\n' "$1" | sed -n '/^PROJECT /,$p' | grep "^$2 " || true; }
mkproject() {
  mkdir -p "$1" && git -C "$1" init -q
  (cd "$1" && echo fixture | "$CLI" init --preset single-app >/dev/null 2>&1) || fail "init failed in $1"
  (cd "$1" && "$CLI" update >/dev/null 2>&1) || fail "first update failed in $1"
  commit "$1" init
}
HOOK=.claude/hooks/rename-on-kickoff.sh
TPL=.trc/templates/spec-template.md

CLEAN="$TMP/clean"; DIRTY="$TMP/dirty"; BROKEN="$TMP/broken"; BASE="$TMP/base"; WT="$TMP/base-wt"
for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE"; do mkproject "$p"; done
git -C "$BASE" worktree add -q "$WT" -b wt >/dev/null 2>&1
(cd "$WT" && "$CLI" validate >/dev/null 2>&1) || true

# Make each project stale: an old version stamp and a missing managed file.
for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT"; do
  rm "$p/$TPL"
  # The lock is ignored by git, so the linked worktree has none.
  if [ -f "$p/.tricycle.lock" ]; then
    sed 's/"toolkit": "[^"]*"/"toolkit": "0.0.1"/' "$p/.tricycle.lock" > "$p/lock.tmp" && mv "$p/lock.tmp" "$p/.tricycle.lock"
  fi
  commit "$p" stale
done
echo "uncommitted" >> "$DIRTY/$HOOK"
printf '\nworkflow:\n  blocks:\n    implement:\n      custom:\n        - .trc/blocks/custom/missing.md\n' >> "$BROKEN/tricycle.config.yml"
commit "$BROKEN" "custom block"
# A toolkit repo: core/commands and bin/tricycle.
KIT="$TMP/kit"
mkdir -p "$KIT/core/commands" "$KIT/bin" && : > "$KIT/bin/tricycle"
cp "$CLEAN/tricycle.config.yml" "$KIT/"
for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT" "$KIT"; do "$CLI" projects scan "$p" >/dev/null; done
heads() { for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT"; do git -C "$p" rev-parse HEAD; done; }
HEADS=$(heads)
NOPROJ="$TMP/not-a-project"; mkdir "$NOPROJ"; cd "$NOPROJ"

# --dry-run changes no file in any project.
BEFORE=$(for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT"; do tree "$p"; done)
if OUT=$("$CLI" update --all --dry-run 2>&1); then fail "--dry-run exited 0 with a broken project"; fi
[ "$BEFORE" = "$(for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT"; do tree "$p"; done)" ] || fail "--dry-run changed a file"
# NEW shows the version that the update gives, the version of the binary.
row "$OUT" "$CLEAN" | grep -q "0\.0\.1  *$VERSION  *would update  *0$" || { printf '%s\n' "$OUT"; fail "--dry-run row of the clean project is wrong"; }
printf '%s\n' "$OUT" | grep -q "^PROJECT .* OLD  *NEW  *RESULT  *KEPT$" || { printf '%s\n' "$OUT"; fail "the summary table has no KEPT column"; }
! printf '%s\n' "$OUT" | grep -q "BACKUPS" || fail "the summary table still has a BACKUPS column"
printf '%s\n' "$OUT" | grep -q "^    Would: 0 updated, 1 added, 0 adopted, 0 removed$" || { printf '%s\n' "$OUT"; fail "--dry-run shows no indented counts"; }

# The plain run, started from a directory that is not a project.
if OUT=$("$CLI" update --all 2>&1); then fail "update --all exited 0 with a failed project"; fi
printf '%s\n' "$OUT" | grep -qx "== $CLEAN" || { printf '%s\n' "$OUT"; fail "no header line for the clean project"; }
row "$OUT" "$CLEAN" | grep -q "0\.0\.1  *$VERSION  *updated  *0$" || { printf '%s\n' "$OUT"; fail "the clean project is not updated"; }
[ -f "$CLEAN/$TPL" ] || fail "the clean project did not get the file"
row "$OUT" "$DIRTY" | grep -q "skipped: uncommitted changes in \.claude or \.trc" || { printf '%s\n' "$OUT"; fail "the dirty project is not skipped"; }
[ ! -f "$DIRTY/$TPL" ] || fail "the dirty project was updated"
row "$OUT" "$WT" | grep -q "skipped: worktree" || { printf '%s\n' "$OUT"; fail "the worktree is not skipped"; }
[ ! -f "$WT/$TPL" ] || fail "the worktree was updated"
row "$OUT" "$BASE" | grep -q "updated" || { printf '%s\n' "$OUT"; fail "the worktree's base project is not updated"; }
row "$OUT" "$BROKEN" | grep -q "failed: ERROR: custom block not found: .*missing\.md" || { printf '%s\n' "$OUT"; fail "the broken project is not failed with its first error line"; }
[ ! -f "$BROKEN/$TPL" ] || fail "the broken project was changed"
[ -z "$(git -C "$BROKEN" status --porcelain)" ] || fail "the broken project has a diff"
row "$OUT" "$KIT" | grep -q "skipped: toolkit repo, use dogfood" || { printf '%s\n' "$OUT"; fail "the toolkit repo is not skipped"; }
[ ! -e "$KIT/.claude" ] || fail "the toolkit repo was updated"

# A second run: the updated project has uncommitted changes, so it is skipped.
OUT=$("$CLI" update --all 2>&1) || true
row "$OUT" "$CLEAN" | grep -q "skipped: uncommitted changes" || { printf '%s\n' "$OUT"; fail "a project with the update's own diff is not skipped"; }
commit "$CLEAN" updated; commit "$BASE" updated
HEADS=$(heads)
OUT=$("$CLI" update --all 2>&1) || true
row "$OUT" "$CLEAN" | grep -q "$VERSION  *$VERSION  *current  *0$" || { printf '%s\n' "$OUT"; fail "an up-to-date project is not current"; }

# --force includes the dirty project and keeps its local edit.
cp "$DIRTY/$HOOK" "$TMP/dirty-hook"
OUT=$("$CLI" update --all --force 2>&1) || true
row "$OUT" "$DIRTY" | grep -q "0\.0\.1  *$VERSION  *updated  *1$" || { printf '%s\n' "$OUT"; fail "--force did not update the dirty project with 1 kept file"; }
[ -f "$DIRTY/$TPL" ] || fail "--force did not add the file"
cmp -s "$TMP/dirty-hook" "$DIRTY/$HOOK" || fail "--force changed the local edit"
cmp -s "$ROOT/core/hooks/rename-on-kickoff.sh" "$DIRTY/.trc/local/incoming/$HOOK" || fail "--force did not write the new version to incoming"
[ ! -e "$DIRTY/.trc/local/backup" ] || fail "--force made a backup with no --take"
row "$OUT" "$WT" | grep -q "skipped: worktree" || fail "--force included the worktree"

# --worktrees includes the linked worktree.
OUT=$("$CLI" update --all --worktrees 2>&1) || true
row "$OUT" "$WT" | grep -q "unknown  *$VERSION  *updated" || { printf '%s\n' "$OUT"; fail "--worktrees did not update the worktree"; }
[ -f "$WT/$TPL" ] || fail "--worktrees did not add the file"

# No commit and no stash in any project.
[ "$HEADS" = "$(heads)" ] || fail "update --all made a commit"
for p in "$CLEAN" "$DIRTY" "$BROKEN" "$BASE" "$WT"; do
  [ -z "$(git -C "$p" stash list)" ] || fail "update --all made a stash in $p"
done
[ -n "$(git -C "$DIRTY" status --porcelain)" ] || fail "update --all left no uncommitted diff"

# With every project healthy, the exit code is 0.
"$CLI" projects forget "$BROKEN" >/dev/null
"$CLI" update --all --force --worktrees >/dev/null 2>&1 || fail "update --all exited non-zero with no failed project"

# --take and --take-all are per project: an error with --all.
if "$CLI" update --all --take "$HOOK" >/dev/null 2>&1; then fail "update --all --take exited 0"; fi
if "$CLI" update --all --take-all >/dev/null 2>&1; then fail "update --all --take-all exited 0"; fi

# An unknown flag is an error. Flags work in any order.
if "$CLI" update --bogus >/dev/null 2>&1; then fail "update --bogus exited 0"; fi
"$CLI" update --force --dry-run --all >/dev/null 2>&1 || fail "update --force --dry-run --all failed"

echo "update-all: OK"
