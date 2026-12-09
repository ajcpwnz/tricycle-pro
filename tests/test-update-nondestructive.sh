#!/usr/bin/env bash
# `tricycle update` is nondestructive. It replaces or removes a file only when
# trc can prove that it wrote the content: the sha256 is in bin/manifest.sums,
# the lock holds the checksum, or an assembled command is the assembly of the
# project's current blocks. All other content is a local edit: the file stays
# and the new version goes to .trc/local/incoming/. Only `--take` replaces it.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck source=tests/slim-toolkit.sh
source "$SCRIPT_DIR/slim-toolkit.sh"
KIT_ROOT="$TMP/toolkit"
make_slim_toolkit "$KIT_ROOT"
mkdir -p "$KIT_ROOT/modules" && cp -R "$ROOT/modules/ci-watch" "$KIT_ROOT/modules/ci-watch"
CLI="$KIT_ROOT/bin/tricycle"
trap 'rm -rf "$TMP"' EXIT
export TRICYCLE_REGISTRY="$TMP/registry"
fail() { echo "FAIL: $1"; exit 1; }
show() { printf '%s\n' "$OUT"; }
# Every file with its checksum, and every directory.
tree() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum -a 256; find . -path ./.git -prune -o -type d -print | LC_ALL=C sort); }
has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
summary() { printf '%s\n' "$OUT" | grep -E '^(Would: )?[0-9]+ updated, ' | tail -n 1; }
mkproject() {
  mkdir -p "$1" && cd "$1" && git init -q
  echo fixture | "$CLI" init --preset single-app >/dev/null 2>&1 || fail "init failed in $1"
  "$CLI" update >/dev/null 2>&1 || fail "first update failed in $1"
}
# lock <python statements> — edit .tricycle.lock. `files` is the files object.
lock() {
  python3 - "$1" <<'PY'
import hashlib, json, sys
lock = json.load(open(".tricycle.lock"))
files = lock["files"]
def cs(path): return hashlib.sha256(open(path, "rb").read()).hexdigest()[:16]
exec(sys.argv[1])
json.dump(lock, open(".tricycle.lock", "w"), indent=2)
PY
}
# old_version <path in the toolkit repo> <out file> — an older released
# version of the file, from the git history. Status 1 outside a git checkout.
old_version() {
  local r
  git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || return 1
  for r in $(git -C "$ROOT" log --format=%H -- "$1"); do
    if git -C "$ROOT" show "$r:$1" > "$2" 2>/dev/null && [ -s "$2" ] && ! cmp -s "$2" "$ROOT/$1"; then return 0; fi
  done
  return 1
}

HOOK=.claude/hooks/rename-on-kickoff.sh
SKILL=.claude/skills/tdd/SKILL.md
PLAN=.claude/commands/trc.plan.md
SETTINGS=.claude/settings.json
TPL=.trc/templates/spec-template.md
INC=.trc/local/incoming

P="$TMP/p"
mkproject "$P"

# The files that the repo owns. No run in this test changes one of them.
mkdir -p .trc/blocks/custom
cat > .trc/blocks/custom/review.md <<'BLOCK'
---
name: review
step: implement
description: Custom review
required: false
default_enabled: false
order: 55
---

## Custom Review

REPO-OWNED-BLOCK-MARKER
BLOCK
cat >> tricycle.config.yml <<'YAML'

workflow:
  blocks:
    implement:
      custom:
        - .trc/blocks/custom/review.md
YAML
echo "# repo claude md" > CLAUDE.md
echo '{"mcpServers": {}}' > .mcp.json
echo "repo note" > .claude/notes.md
echo "repo command" > .claude/commands/repo-own.md
printf 'push:\n  require_tests: true\n' > tricycle.config.local.yml
OWNED="tricycle.config.yml tricycle.config.local.yml CLAUDE.md .mcp.json .trc/blocks/custom/review.md .claude/notes.md .claude/commands/repo-own.md"
sums() { for f in $OWNED; do shasum -a 256 "$f"; done; }
OWNED_SUMS=$(sums)
owned_ok() { [ "$OWNED_SUMS" = "$(sums)" ] || fail "$1 changed a file that the repo owns"; }
"$CLI" update >/dev/null 2>&1 || fail "update with a custom block failed"
grep -q REPO-OWNED-BLOCK-MARKER .claude/commands/trc.implement.md || fail "the custom block is not in trc.implement.md"
owned_ok "update"

# An unedited project: a missing file comes back, nothing is kept.
rm "$TPL"
OUT=$("$CLI" update 2>&1)
[ -f "$TPL" ] || fail "update did not add the missing file"
[ ! -e .trc/local/backup ] && [ ! -e "$INC" ] || fail "an update with no local edit made a backup or incoming dir"
! has KEPT && ! has "kept" || { show; fail "an update with no local edit kept a file"; }
! has "backed up" && ! has OVERWRITE || { show; fail "an update with no local edit names a backup"; }
git check-ignore -q "$INC/x" || fail ".trc/local/ is not ignored by git"

# ── Local edits: a core file, a skill file, trc.plan.md and settings.json ────
mkdir "$TMP/new" "$TMP/old"
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do mkdir -p "$TMP/new/$(dirname "$f")" "$TMP/old/$(dirname "$f")"; cp "$f" "$TMP/new/$f"; done
printf '\n# local edit\n\n\n' >> "$HOOK"
echo "skill edit" >> "$SKILL"
echo "plan edit" >> "$PLAN"
printf '{"hand": "edit"}\n' > "$SETTINGS"
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do cp "$f" "$TMP/old/$f"; done

# --dry-run reports each local edit. It makes no file and no directory.
BEFORE=$(tree "$P")
OUT=$("$CLI" update --dry-run 2>&1) || { show; fail "--dry-run failed"; }
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do
  has "Would: KEEP $f (local edit)" || { show; fail "--dry-run did not report $f"; }
done
[ "$(summary)" = "Would: 0 updated, 0 added, 0 adopted, 0 removed, 4 kept" ] || { show; fail "--dry-run summary is wrong"; }
[ "$BEFORE" = "$(tree "$P")" ] || fail "--dry-run changed the tree"

# update keeps each file, byte for byte, and writes the new version to incoming.
OUT=$("$CLI" update 2>&1) || { show; fail "update with local edits exited non-zero"; }
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do
  cmp -s "$TMP/old/$f" "$f" || fail "update changed the local file $f"
  cmp -s "$TMP/new/$f" "$INC/$f" || fail "$INC/$f does not hold the new version"
  has "KEPT $f (local edit, new version in $INC/$f)" || { show; fail "no KEPT line for $f"; }
done
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 0 removed, 4 kept" ] || { show; fail "the summary does not count the kept files"; }
has "Claude Code does not register the new hooks until you take or merge $INC/$SETTINGS." || { show; fail "no line about the hooks of the kept settings.json"; }
has "See the difference: diff <path> $INC/<path>" || { show; fail "no diff hint"; }
has "Take the new version: tricycle update --take <path>" || { show; fail "no take hint"; }
! has OVERWRITE || { show; fail "update printed OVERWRITE"; }
[ ! -e .trc/local/backup ] || fail "update made a backup with no --take"
owned_ok "update with local edits"
OUT=$("$CLI" projects --json)
printf '%s' "$OUT" | python3 -c '
import json, sys
r = [r for r in json.load(sys.stdin) if r["path"].endswith("/p")][0]
assert r["local_edits"] == 4 and r["behind"] == 0, r' || { show; fail "projects does not count the 4 kept files"; }

# A second run gives the same result. Nothing grows.
BEFORE=$(tree "$P")
OUT2=$("$CLI" update 2>&1)
OUT="$OUT2"
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 0 removed, 4 kept" ] || { show; fail "the second run gave a different summary"; }
[ "$BEFORE" = "$(tree "$P")" ] || { diff <(printf '%s\n' "$BEFORE") <(tree "$P") || true; fail "the second run changed the tree"; }

# `tricycle generate settings` and `tricycle assemble` keep a local file too.
OUT=$("$CLI" generate settings 2>&1) || { show; fail "generate settings failed"; }
has "KEPT $SETTINGS (local edit" || { show; fail "generate settings did not keep the local settings.json"; }
OUT=$("$CLI" assemble 2>&1) || { show; fail "assemble failed"; }
has "KEPT $PLAN (local edit" || { show; fail "assemble did not keep the local trc.plan.md"; }
[ "$BEFORE" = "$(tree "$P")" ] || fail "generate settings or assemble changed the tree"

# ── --take ────────────────────────────────────────────────────────────────────
# A path that is not a kept local file: exit 1, nothing changes.
if OUT=$("$CLI" update --take "$TPL" 2>&1); then show; fail "--take of a file that is not kept exited 0"; fi
has "$TPL is not a kept local file" || { show; fail "--take does not name the wrong path"; }
if "$CLI" update --take "$HOOK" no/such/file >/dev/null 2>&1; then fail "--take with one wrong path exited 0"; fi
if "$CLI" update --take >/dev/null 2>&1; then fail "--take with no path exited 0"; fi
if "$CLI" update --take "$HOOK" --all >/dev/null 2>&1; then fail "--take with --all exited 0"; fi
if "$CLI" update --take-all --all >/dev/null 2>&1; then fail "--take-all with --all exited 0"; fi
if "$CLI" update "$HOOK" >/dev/null 2>&1; then fail "a path with no --take exited 0"; fi
[ "$BEFORE" = "$(tree "$P")" ] || fail "a refused --take changed the tree"

# --take <path>: the new version is in place, the backup holds the old bytes.
OUT=$("$CLI" update --take "$HOOK" 2>&1) || { show; fail "--take failed"; }
cmp -s "$ROOT/core/hooks/rename-on-kickoff.sh" "$HOOK" || fail "--take did not write the new version"
[ "$(ls .trc/local/backup | wc -l | tr -d ' ')" = "1" ] || fail "--take did not use one timestamp dir"
STAMP=$(ls .trc/local/backup)
printf '%s' "$STAMP" | grep -Eq '^[0-9]{8}T[0-9]{6}Z$' || fail "the backup dir is not a UTC timestamp: $STAMP"
cmp -s "$TMP/old/$HOOK" ".trc/local/backup/$STAMP/$HOOK" || fail "the backup does not hold the old bytes"
has "TOOK $HOOK (old file saved to .trc/local/backup/$STAMP/$HOOK)" || { show; fail "no TOOK line"; }
[ "$(summary)" = "1 updated, 0 added, 0 adopted, 0 removed, 3 kept, 1 backed up" ] || { show; fail "the --take summary is wrong"; }
[ ! -e "$INC/$HOOK" ] || fail "the incoming copy of a taken file is still there"
for f in "$SKILL" "$PLAN" "$SETTINGS"; do cmp -s "$TMP/old/$f" "$f" || fail "--take of one path changed $f"; done
OUT=$("$CLI" update 2>&1)
! has "$HOOK" || { show; fail "a taken file is reported again"; }
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 0 removed, 3 kept" ] || { show; fail "the run after --take is wrong"; }

# --take-all takes every kept file. The next update keeps nothing.
OUT=$("$CLI" update --take-all 2>&1) || { show; fail "--take-all failed"; }
for f in "$SKILL" "$PLAN" "$SETTINGS"; do
  cmp -s "$TMP/new/$f" "$f" || fail "--take-all did not write the new $f"
  B=$(find .trc/local/backup -type f -path "*/$f" | head -n 1)
  [ -n "$B" ] && cmp -s "$TMP/old/$f" "$B" || fail "--take-all did not save the old $f"
  has "TOOK $f (old file saved to $B)" || { show; fail "no TOOK line for $f"; }
done
[ "$(find .trc/local/backup -type f | wc -l | tr -d ' ')" = "4" ] || fail "expected 4 backup files"
OUT=$("$CLI" update 2>&1)
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 0 removed" ] || { show; fail "the run after --take-all kept a file"; }
[ ! -e "$INC" ] || fail "the incoming dir is still there after --take-all"
[ "$(find .trc/local/backup -type f | wc -l | tr -d ' ')" = "4" ] || fail "a run with no --take made a backup"
"$CLI" update --take-all >/dev/null 2>&1 || fail "--take-all with nothing to take failed"
owned_ok "--take"

# ── An old released version, with a lock that does not know it ───────────────
# The files came through git: the lock of this machine is stale.
if old_version core/hooks/rename-on-kickoff.sh "$TMP/old-hook" && old_version core/templates/spec-template.md "$TMP/old-tpl"; then
  # The lock does not list the file.
  cp "$TMP/old-hook" "$HOOK"
  lock 'del files[".claude/hooks/rename-on-kickoff.sh"]'
  # The lock lists a different checksum.
  cp "$TMP/old-tpl" "$TPL"
  OUT=$("$CLI" projects --json)
  printf '%s' "$OUT" | python3 -c '
import json, sys
r = [r for r in json.load(sys.stdin) if r["path"].endswith("/p")][0]
assert r["local_edits"] == 0 and r["behind"] == 2, r' || { show; fail "projects counts an old released version as a local edit"; }
  OUT=$("$CLI" update 2>&1) || { show; fail "update of old released versions failed"; }
  ! has KEPT || { show; fail "an old released version was kept"; }
  cmp -s "$ROOT/core/hooks/rename-on-kickoff.sh" "$HOOK" || fail "the old released hook was not updated"
  cmp -s "$ROOT/core/templates/spec-template.md" "$TPL" || fail "the old released template was not updated"
  [ "$(summary)" = "2 updated, 0 added, 0 adopted, 0 removed" ] || { show; fail "the summary of the old-version update is wrong"; }

  # An obsolete path with old released content and a wrong lock checksum: removed.
  cp "$TMP/old-tpl" .trc/templates/retired-released.md
  lock 'files[".trc/templates/retired-released.md"] = {"checksum": "0000000000000000"}'
  OUT=$("$CLI" update 2>&1)
  [ ! -e .trc/templates/retired-released.md ] || { show; fail "an obsolete file with released content was not removed"; }

  # With no manifest: one warning line, and a file that the lock does not prove stays.
  mv "$KIT_ROOT/bin/manifest.sums" "$TMP/manifest.sums"
  cp "$TMP/old-hook" "$HOOK"
  cp "$TMP/old-tpl" "$TPL"
  lock 'del files[".claude/hooks/rename-on-kickoff.sh"]
files[".trc/templates/spec-template.md"]["checksum"] = cs(".trc/templates/spec-template.md")'
  OUT=$("$CLI" update 2>&1) || { show; fail "update with no manifest failed"; }
  [ "$(printf '%s\n' "$OUT" | grep -c 'Warning: .*manifest\.sums is missing')" = "1" ] || { show; fail "expected one warning line for the missing manifest"; }
  has "KEPT $HOOK (local edit" || { show; fail "with no manifest, a file that the lock does not prove was not kept"; }
  cmp -s "$TMP/old-hook" "$HOOK" || fail "with no manifest, the unproven file changed"
  cmp -s "$ROOT/core/templates/spec-template.md" "$TPL" || fail "with no manifest, a file that the lock proves was not updated"
  mv "$TMP/manifest.sums" "$KIT_ROOT/bin/manifest.sums"
  OUT=$("$CLI" update 2>&1)
  ! has KEPT || { show; fail "with the manifest back, the old version is still kept"; }
  [ ! -e "$INC" ] || fail "the incoming dir is still there after the file was updated"
else
  echo "SKIP: the old-released-version cases need the git history of the toolkit (not a git checkout, or no older version)"
fi

# ── An obsolete file: trc no longer ships the path ───────────────────────────
echo "retired, as trc wrote it" > .trc/templates/retired-clean.md
echo "retired, with a local edit" > .trc/templates/retired-edit.md
lock 'files[".trc/templates/retired-clean.md"] = {"checksum": cs(".trc/templates/retired-clean.md")}
files[".trc/templates/retired-edit.md"] = {"checksum": "0000000000000000"}'
OUT=$("$CLI" update --dry-run 2>&1)
has "REMOVE .trc/templates/retired-clean.md" && has "Would: KEEP .trc/templates/retired-edit.md (local edit)" || { show; fail "--dry-run does not classify the obsolete files"; }
OUT=$("$CLI" update 2>&1)
[ ! -e .trc/templates/retired-clean.md ] || fail "a pristine obsolete file was not removed"
[ "$(cat .trc/templates/retired-edit.md)" = "retired, with a local edit" ] || fail "an edited obsolete file did not stay"
has "KEPT .trc/templates/retired-edit.md (local edit, trc no longer ships this file)" || { show; fail "no KEPT line for the edited obsolete file"; }
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 1 removed, 1 kept" ] || { show; fail "the obsolete-file summary is wrong"; }
OUT=$("$CLI" update 2>&1)
has "KEPT .trc/templates/retired-edit.md (local edit, trc no longer ships this file)" || { show; fail "the second run prints a different line for the obsolete file"; }
[ "$(summary)" = "0 updated, 0 added, 0 adopted, 0 removed, 1 kept" ] || { show; fail "the second obsolete-file summary is wrong"; }
OUT=$("$CLI" update --take .trc/templates/retired-edit.md 2>&1) || { show; fail "--take of an obsolete file failed"; }
[ ! -e .trc/templates/retired-edit.md ] || fail "--take did not remove the obsolete file"
B=$(find .trc/local/backup -type f -name retired-edit.md)
[ -n "$B" ] && [ "$(cat "$B")" = "retired, with a local edit" ] || fail "--take did not save the obsolete file"
OUT=$("$CLI" update 2>&1)
! has retired || { show; fail "the obsolete file is reported after --take"; }

# ── A hook that the config disables ──────────────────────────────────────────
printf '\nclaude:\n  disable_core_hooks:\n    - rename-on-kickoff\n' >> tricycle.config.yml
OWNED_SUMS=$(sums)
echo "# edit of a disabled hook" >> "$HOOK"
cp "$HOOK" "$TMP/disabled-hook"
OUT=$("$CLI" update 2>&1)
cmp -s "$TMP/disabled-hook" "$HOOK" || fail "an edited hook that the config disables did not stay"
has "KEPT $HOOK (local edit, the config disables this hook)" || { show; fail "no KEPT line for the disabled hook"; }
cp "$ROOT/core/hooks/rename-on-kickoff.sh" "$HOOK"
OUT=$("$CLI" update 2>&1)
[ ! -e "$HOOK" ] || { show; fail "a pristine hook that the config disables was not removed"; }

# ── A skill that the config disables ─────────────────────────────────────────
echo "skill edit" >> "$SKILL"
echo "the repo's own note" > .claude/skills/tdd/own-note.md
printf '\nskills:\n  disable: [tdd]\n' >> tricycle.config.yml
OWNED_SUMS=$(sums)
OUT=$("$CLI" update 2>&1) || { show; fail "update with a disabled skill failed"; }
grep -q "skill edit" "$SKILL" || fail "an edited file of a disabled skill did not stay"
[ -f .claude/skills/tdd/own-note.md ] || fail "an untracked file in a disabled skill was removed"
[ ! -e .claude/skills/tdd/SOURCE ] || fail "the pristine SOURCE of a disabled skill was not removed"
has "KEPT $SKILL (local edit, the config disables this skill)" || { show; fail "no KEPT line for the disabled skill file"; }

# ── trc.plan.md: a hand edit stays, an unedited one is regenerated ───────────
# An old project: the lock has no record for trc.plan.md. The toolkit ships a
# new block. The file is the assembly of the project's current blocks, so trc
# wrote it.
Q="$TMP/q"
mkproject "$Q"
lock 'del files[".claude/commands/trc.plan.md"]
lock.pop("toolkit", None)'
printf '\nA new line in the block.\n' >> "$KIT_ROOT/core/blocks/plan/slim-plan.md"
cp "$PLAN" "$TMP/plan.before"
OUT=$("$CLI" update 2>&1) || { show; fail "update of an old project failed"; }
! has KEPT || { show; fail "an unedited trc.plan.md with no lock record was kept"; }
grep -q "A new line in the block" "$PLAN" || fail "trc.plan.md was not regenerated from the new block"
# The same change, with a hand-edited trc.plan.md and a hand-edited block.
printf '\nA second new line.\n' >> "$KIT_ROOT/core/blocks/plan/slim-plan.md"
lock 'del files[".claude/commands/trc.plan.md"]'
echo "plan edit" >> "$PLAN"
cp "$PLAN" "$TMP/plan.edited"
OUT=$("$CLI" update 2>&1)
cmp -s "$TMP/plan.edited" "$PLAN" || fail "a hand-edited trc.plan.md with no lock record changed"
has "KEPT $PLAN (local edit, new version in $INC/$PLAN)" || { show; fail "no KEPT line for the hand-edited trc.plan.md"; }
grep -q "A second new line" "$INC/$PLAN" || fail "the incoming trc.plan.md does not hold the new block"
# A kept local block goes into the assembled command.
"$CLI" update --take-all >/dev/null 2>&1 || fail "--take-all failed in the old project"
echo "LOCAL-BLOCK-LINE" >> .trc/blocks/implement/slim-implement.md
printf '\nA toolkit change in the implement block.\n' >> "$KIT_ROOT/core/blocks/implement/slim-implement.md"
OUT=$("$CLI" update 2>&1)
has "KEPT .trc/blocks/implement/slim-implement.md (local edit" || { show; fail "an edited block was not kept"; }
grep -q LOCAL-BLOCK-LINE .claude/commands/trc.implement.md || fail "the kept local block is not in trc.implement.md"
! grep -q "A toolkit change in the implement block" .claude/commands/trc.implement.md || fail "trc.implement.md holds the block version that was not taken"

# ── A hand-edited settings.json with no lock record ──────────────────────────
lock 'del files[".claude/settings.json"]'
printf '{"old": "project"}\n' > "$SETTINGS"
OUT=$("$CLI" update 2>&1)
[ "$(cat "$SETTINGS")" = '{"old": "project"}' ] || fail "settings.json with no lock record changed"
has "KEPT $SETTINGS (local edit, new version in $INC/$SETTINGS)" || { show; fail "no KEPT line for settings.json"; }
grep -q '"permissions"' "$INC/$SETTINGS" || fail "the incoming settings.json is not the generated one"
# The same content as the generated file is not a local edit.
cp "$INC/$SETTINGS" "$SETTINGS"
OUT=$("$CLI" update 2>&1)
! has "$SETTINGS" || { show; fail "a settings.json with the generated content is reported"; }

# ── An empty file at a managed path is a local edit ──────────────────────────
: > "$TPL"
lock 'del files[".trc/templates/spec-template.md"]'
OUT=$("$CLI" update 2>&1)
[ ! -s "$TPL" ] || fail "an empty file with no lock record was replaced"
has "KEPT $TPL (local edit" || { show; fail "no KEPT line for the empty file"; }

# ── A missing custom block: exit 1, and no file in the project changes ───────
cd "$P"
mv .trc/blocks/custom/review.md "$TMP/review.md"
rm "$TPL"
echo "edit before the failed run" >> .claude/hooks/session-context.sh
BEFORE=$(tree "$P")
if OUT=$("$CLI" update 2>&1); then fail "update with a missing custom block exited 0"; fi
has "custom block not found" || { show; fail "the failure does not name the missing custom block"; }
[ "$BEFORE" = "$(tree "$P")" ] || { diff <(printf '%s\n' "$BEFORE") <(tree "$P") || true; fail "a failed update changed the tree"; }
if "$CLI" update --dry-run >/dev/null 2>&1; then fail "--dry-run with a missing custom block exited 0"; fi
[ "$BEFORE" = "$(tree "$P")" ] || fail "a failed --dry-run changed the tree"
mv "$TMP/review.md" .trc/blocks/custom/review.md
"$CLI" update >/dev/null 2>&1 || fail "update failed after the custom block came back"
owned_ok "the failed update"

# update works when .gitignore does not ignore .trc/local/.
rm .gitignore
"$CLI" update >/dev/null 2>&1 || fail "update failed with no .gitignore"

# ── init and add keep a file that the directory already holds ────────────────
R="$TMP/r"
mkdir -p "$R/.claude/hooks" "$R/.claude/commands" && cd "$R" && git init -q
echo "the repo's own hook" > "$HOOK"
echo "the repo's own command" > .claude/commands/wait-ci.md
OUT=$(echo fixture | "$CLI" init --preset single-app 2>&1) || { show; fail "init into a directory with files failed"; }
[ "$(cat "$HOOK")" = "the repo's own hook" ] || fail "init replaced a file that the directory held"
has "KEPT $HOOK (local edit, new version in $INC/$HOOK)" || { show; fail "init printed no KEPT line"; }
cmp -s "$ROOT/core/hooks/rename-on-kickoff.sh" "$INC/$HOOK" || fail "init did not write the incoming copy"
OUT=$("$CLI" add ci-watch 2>&1) || { show; fail "add into a directory with files failed"; }
[ "$(cat .claude/commands/wait-ci.md)" = "the repo's own command" ] || fail "add replaced a file that the directory held"
has "KEPT .claude/commands/wait-ci.md (local edit" || { show; fail "add printed no KEPT line"; }

# ── An old-style lock: legacy checksums and no toolkit field ─────────────────
S="$TMP/s"
mkproject "$S"
python3 - <<'PY'
import hashlib, json
lock = json.load(open(".tricycle.lock"))
lock.pop("toolkit", None)
changed = 0
for path, entry in lock["files"].items():
    data = open(path, "rb").read()
    legacy = hashlib.sha256(data.rstrip(b"\n")).hexdigest()[:16]
    changed += legacy != entry["checksum"]
    entry["checksum"] = legacy
    entry["customized"] = False
for gen in (".claude/settings.json",):
    lock["files"].pop(gen, None)
assert changed > 20, changed
json.dump(lock, open(".tricycle.lock", "w"), indent=2)
PY
OUT=$("$CLI" projects --json)
printf '%s' "$OUT" | python3 -c '
import json, sys
r = [r for r in json.load(sys.stdin) if r["path"].endswith("/s")][0]
assert r["version"] is None and r["local_edits"] == 0 and r["behind"] == 0, r' || { show; fail "an old-style lock lists local edits"; }
OUT=$("$CLI" update 2>&1) || { show; fail "update with an old-style lock failed"; }
! has KEPT || { show; fail "an old-style lock gave a false KEPT"; }
[ ! -e .trc/local ] || fail "an old-style lock made a .trc/local dir"
grep -q '"toolkit"' .tricycle.lock || fail "the lock has no toolkit field after update"
python3 - <<'PY' || fail "the lock still holds a legacy checksum"
import hashlib, json
lock = json.load(open(".tricycle.lock"))
for path, entry in lock["files"].items():
    assert entry["checksum"] == hashlib.sha256(open(path, "rb").read()).hexdigest()[:16], path
PY
# An edit under an old-style lock is still a local edit.
python3 - <<'PY'
import hashlib, json
lock = json.load(open(".tricycle.lock"))
for path, entry in lock["files"].items():
    entry["checksum"] = hashlib.sha256(open(path, "rb").read().rstrip(b"\n")).hexdigest()[:16]
json.dump(lock, open(".tricycle.lock", "w"), indent=2)
PY
echo "edit under an old lock" >> .claude/hooks/session-context.sh
OUT=$("$CLI" update 2>&1)
[ "$(printf '%s\n' "$OUT" | grep -c KEPT)" = "1" ] || { show; fail "expected one KEPT under an old-style lock"; }

# ── A stale lock record: the file is not on disk ────────────────────────────
# Nothing is removed, so the run prints no REMOVE line and counts no removal.
lock 'files[".trc/blocks/plan/not-on-disk.md"] = {"checksum": "0123456789abcdef", "customized": False}'
OUT=$("$CLI" update --dry-run 2>&1)
! has REMOVE || { show; fail "--dry-run reports REMOVE for a file that is not on disk"; }
OUT=$("$CLI" update 2>&1)
! has REMOVE || { show; fail "update reports REMOVE for a file that is not on disk"; }
summary | grep -q ", 0 removed" || { show; fail "a stale lock record counts as a removal"; }
! grep -q not-on-disk .tricycle.lock || fail "the stale lock record stays in the lock"

echo "update-nondestructive: OK"
