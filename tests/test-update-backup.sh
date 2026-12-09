#!/usr/bin/env bash
# `tricycle update` saves a local edit before it overwrites the file, fails
# before the first write, never writes the files that the repo owns, and reads
# an old lock with no false local edit.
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
fail() { echo "FAIL: $1"; exit 1; }
tree() { (cd "$1" && find . -type f | LC_ALL=C sort | xargs shasum -a 256); }
backups() { find "$1/.trc/local/backup" -type f 2>/dev/null | wc -l | tr -d ' '; }

P="$TMP/p"
mkdir -p "$P" && cd "$P" && git init -q
echo fixture | "$CLI" init --preset single-app >/dev/null 2>&1 || fail "init failed"
"$CLI" update >/dev/null 2>&1 || fail "first update failed"

# An unedited project: no backup directory, no OVERWRITE line.
rm .trc/templates/spec-template.md
OUT=$("$CLI" update 2>&1)
[ ! -e .trc/local/backup ] || fail "an update with no local edit made a backup dir"
! printf '%s\n' "$OUT" | grep -q OVERWRITE || fail "an update with no local edit printed OVERWRITE"
! printf '%s\n' "$OUT" | grep -q "backed up" || fail "the summary names backups with no local edit"

# .trc/local/ is ignored by git.
git check-ignore -q .trc/local/backup/x || fail ".trc/local/ is not ignored by git"

# Local edits: a managed file, a skill file, trc.plan.md and settings.json.
HOOK=.claude/hooks/rename-on-kickoff.sh
SKILL=.claude/skills/tdd/SKILL.md
PLAN=.claude/commands/trc.plan.md
SETTINGS=.claude/settings.json
printf '\n# local edit\n\n\n' >> "$HOOK"
echo "skill edit" >> "$SKILL"
echo "plan edit" >> "$PLAN"
printf '{"hand": "edit"}\n' > "$SETTINGS"
mkdir "$TMP/old"
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do mkdir -p "$TMP/old/$(dirname "$f")"; cp "$f" "$TMP/old/$f"; done

# --dry-run reports each local edit and writes nothing.
BEFORE=$(tree "$P")
OUT=$("$CLI" update --dry-run 2>&1)
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do
  printf '%s\n' "$OUT" | grep -qF "Would: OVERWRITE $f (local edit)" || { printf '%s\n' "$OUT"; fail "--dry-run did not report $f"; }
done
printf '%s\n' "$OUT" | grep -q "^Would: 4 updated, 0 added, 0 adopted, 0 removed, 4 backed up$" || { printf '%s\n' "$OUT"; fail "--dry-run summary is wrong"; }
[ "$BEFORE" = "$(tree "$P")" ] || fail "--dry-run changed a file"
[ ! -e .trc/local/backup ] || fail "--dry-run made a backup dir"

# The update overwrites each file, and the backup holds the exact old bytes.
OUT=$("$CLI" update 2>&1) || { printf '%s\n' "$OUT"; fail "update with local edits failed"; }
[ "$(ls .trc/local/backup | wc -l | tr -d ' ')" = "1" ] || fail "the run did not use one timestamp dir"
STAMP=$(ls .trc/local/backup)
printf '%s' "$STAMP" | grep -Eq '^[0-9]{8}T[0-9]{6}Z$' || fail "the backup dir is not a UTC timestamp: $STAMP"
for f in "$HOOK" "$SKILL" "$PLAN" "$SETTINGS"; do
  B=".trc/local/backup/$STAMP/$f"
  cmp -s "$TMP/old/$f" "$B" || fail "the backup of $f does not hold the old bytes"
  printf '%s\n' "$OUT" | grep -qF "OVERWRITE $f (local edit saved to $B)" || { printf '%s\n' "$OUT"; fail "no OVERWRITE line for $f"; }
  ! cmp -s "$TMP/old/$f" "$f" || fail "$f was not overwritten"
done
cmp -s "$ROOT/core/hooks/rename-on-kickoff.sh" "$HOOK" || fail "the hook is not the core copy"
printf '%s\n' "$OUT" | grep -q "^4 updated, 0 added, 0 adopted, 0 removed, 4 backed up$" || { printf '%s\n' "$OUT"; fail "the summary does not count the backups"; }
[ "$(backups "$P")" = "4" ] || fail "expected 4 backup files, got $(backups "$P")"

# A second run right after makes no backup.
OUT=$("$CLI" update 2>&1)
! printf '%s\n' "$OUT" | grep -q OVERWRITE || fail "the second run printed OVERWRITE"
printf '%s\n' "$OUT" | grep -q "^0 updated, 0 added, 0 adopted, 0 removed$" || fail "the second run reported work"
[ "$(backups "$P")" = "4" ] || fail "the second run made a backup"

# A hand edit that matches the generated content makes no backup.
cp "$SETTINGS" "$TMP/settings.same" && cp "$TMP/settings.same" "$SETTINGS"
"$CLI" update 2>&1 | grep -q OVERWRITE && fail "an unchanged settings.json was backed up"

# A file with no lock entry that differs from core is backed up too.
python3 - <<'PY'
import json
lock = json.load(open(".tricycle.lock"))
del lock["files"][".claude/hooks/rename-on-kickoff.sh"]
del lock["files"][".claude/settings.json"]
json.dump(lock, open(".tricycle.lock", "w"), indent=2)
PY
echo "never tracked" > "$HOOK"
printf '{"old": "project"}\n' > "$SETTINGS"
OUT=$("$CLI" update 2>&1)
printf '%s\n' "$OUT" | grep -qF "OVERWRITE $HOOK (local edit saved to" || { printf '%s\n' "$OUT"; fail "an untracked file that differs was not backed up"; }
printf '%s\n' "$OUT" | grep -qF "OVERWRITE $SETTINGS (local edit saved to" || { printf '%s\n' "$OUT"; fail "settings.json with no recorded checksum was not backed up"; }

# `tricycle assemble` and `tricycle generate settings` record what they write.
"$CLI" assemble >/dev/null 2>&1 && "$CLI" generate settings >/dev/null 2>&1
"$CLI" update 2>&1 | grep -q OVERWRITE && fail "update after assemble reported a local edit"

# The files that the repo owns are byte-identical after a successful update.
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
BEFORE=$(sums)
echo "edit again" >> "$HOOK"
rm .trc/templates/plan-template.md 2>/dev/null || rm .trc/templates/spec-template.md
OUT=$("$CLI" update 2>&1) || { printf '%s\n' "$OUT"; fail "update with a custom block failed"; }
[ "$BEFORE" = "$(sums)" ] || fail "update wrote a file that the repo owns"
grep -q REPO-OWNED-BLOCK-MARKER .claude/commands/trc.implement.md || fail "the custom block is not in trc.implement.md"

# A missing custom block: exit 1, and no file in the project changes.
mv .trc/blocks/custom/review.md "$TMP/review.md"
echo "edit before the failed run" >> "$HOOK"
rm .trc/templates/spec-template.md
BEFORE=$(tree "$P")
if OUT=$("$CLI" update 2>&1); then fail "update with a missing custom block exited 0"; fi
printf '%s\n' "$OUT" | grep -q "custom block not found" || { printf '%s\n' "$OUT"; fail "the failure does not name the missing custom block"; }
[ "$BEFORE" = "$(tree "$P")" ] || { diff <(printf '%s\n' "$BEFORE") <(tree "$P") || true; fail "a failed update changed a file"; }
if "$CLI" update --dry-run >/dev/null 2>&1; then fail "--dry-run with a missing custom block exited 0"; fi
[ "$BEFORE" = "$(tree "$P")" ] || fail "a failed --dry-run changed a file"
mv "$TMP/review.md" .trc/blocks/custom/review.md
"$CLI" update >/dev/null 2>&1 || fail "update failed after the custom block came back"

# update works when .gitignore does not ignore .trc/local/.
rm .gitignore
echo "edit with no gitignore" >> "$HOOK"
"$CLI" update >/dev/null 2>&1 || fail "update failed with no .gitignore"

# An old-style lock: legacy checksums and no toolkit field. No false OVERWRITE.
Q="$TMP/q"
mkdir -p "$Q" && cd "$Q" && git init -q
echo fixture | "$CLI" init --preset single-app >/dev/null 2>&1
"$CLI" update >/dev/null 2>&1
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
r = [r for r in json.load(sys.stdin) if r["path"].endswith("/q")][0]
assert r["version"] is None and r["local_edits"] == 0 and r["behind"] == 0, r' || fail "an old-style lock lists local edits"
OUT=$("$CLI" update 2>&1) || { printf '%s\n' "$OUT"; fail "update with an old-style lock failed"; }
! printf '%s\n' "$OUT" | grep -q OVERWRITE || { printf '%s\n' "$OUT"; fail "an old-style lock gave a false OVERWRITE"; }
[ ! -e .trc/local/backup ] || fail "an old-style lock made a backup"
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
echo "edit under an old lock" >> .claude/hooks/rename-on-kickoff.sh
OUT=$("$CLI" update 2>&1)
[ "$(printf '%s\n' "$OUT" | grep -c OVERWRITE)" = "1" ] || { printf '%s\n' "$OUT"; fail "expected one OVERWRITE under an old-style lock"; }

echo "update-backup: OK"
