#!/usr/bin/env bash
# `tricycle goal`: the checklist verdict comes from the proofs and the frozen
# baseline, not from the boxes that an agent ticked.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="$(cd "$SCRIPT_DIR/.." && pwd)/bin/tricycle"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $1"; exit 1; }

SPEC=""
new_fixture() { # <name> [extra config yaml]; the spec body comes on stdin
  mkdir -p "$TMP/$1/docs/specs"
  cd "$TMP/$1"
  printf 'project:\n  name: fixture\n%s' "${2:-}" > tricycle.config.yml
  SPEC="$TMP/$1/docs/specs/X-1.md"
  cat > "$SPEC"
}
OUT=""; RC=0
run() { RC=0; OUT=$("$CLI" "$@" 2>&1) || RC=$?; }
last() { printf '%s\n' "$OUT" | tail -n 1; }
expect_rc() { [ "$RC" = "$1" ] || fail "$2: exit $RC, expected $1. Output: $OUT"; }
has_line() { grep -qxF -- "$1" "$SPEC" || fail "$2: spec has no line '$1'. Spec: $(cat "$SPEC")"; }

# ── freeze gives ids, prints BASELINE, and refuses a second time ─────────────
new_fixture freeze <<'EOF'
# Add export

Source: X-1 · Status: validated

- [x] a box outside the checklist — verify: `false`

## Checklist

- [ ] the export button is there — verify: `true`
- [ ] C5 the file has a header | a/b & c — verify: `test -n "x"`
- [ ] the docs name the export — verify: `true`

## Notes

- [ ] a box after the checklist — verify: `false`
EOF
run goal freeze X-1
expect_rc 0 "freeze"
case "$OUT" in "BASELINE X-1 "[0-9a-f]*" items=3") ;; *) fail "freeze output: $OUT" ;; esac
has_line '- [ ] C6 the export button is there — verify: `true`' "freeze gives the next free id"
has_line '- [ ] C5 the file has a header | a/b & c — verify: `test -n "x"`' "freeze keeps an id"
has_line '- [ ] C7 the docs name the export — verify: `true`' "freeze gives ids in order"
has_line '- [x] a box outside the checklist — verify: `false`' "freeze leaves boxes outside the checklist"
[ "$(wc -l < .trc/goal/X-1.baseline | tr -d ' ')" = "3" ] || fail "baseline does not have 3 lines"
grep -qE '^C6 [0-9a-f]{64}$' .trc/goal/X-1.baseline || fail "baseline line format"
run goal freeze X-1
expect_rc 3 "second freeze"
run goal freeze X-1 --force
expect_rc 0 "freeze --force"

# ── all proofs pass: GOAL MET, boxes ticked, boxes outside the section ignored ─
run goal check X-1
expect_rc 0 "check with all proofs passing"
case "$(last)" in "GOAL MET X-1 base="*" head="*) ;; *) fail "verdict line: $(last)" ;; esac
[ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = "1" ] || fail "a met goal prints only the verdict: $OUT"
has_line '- [x] C6 the export button is there — verify: `true`' "check ticks a passing item"
has_line '- [x] C5 the file has a header | a/b & c — verify: `test -n "x"`' "check ticks a passing item"
has_line '- [x] a box outside the checklist — verify: `false`' "check ignores a box before the checklist"
has_line '- [ ] a box after the checklist — verify: `false`' "check ignores a box after the checklist"

# ── --json parses and carries the verdict ────────────────────────────────────
"$CLI" goal check X-1 --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["id"] == "X-1" and d["verdict"] == "met", d
assert d["open"] == [] and d["pending"] == [] and d["added"] == [] and d["skipped"] == [], d
assert len(d["base"]) == 12 and d["head"], d
' || fail "--json for a met goal"

# ── a hand-written [x] on a failing item is opened again ─────────────────────
new_fixture handtick <<'EOF'
# T

## Checklist

- [x] C1 it works — verify: `false`
- [ ] C2 it builds — verify: `true`
EOF
run goal freeze X-1; expect_rc 0 "freeze"
run goal check X-1
expect_rc 1 "hand-written tick"
case "$(last)" in "GOAL NOT MET X-1 base="*" open=1") ;; *) fail "verdict line: $(last)" ;; esac
case "$OUT" in *"GOAL MET"*) fail "GOAL NOT MET output holds the text GOAL MET" ;; esac
printf '%s\n' "$OUT" | grep -qxF 'OPEN C1 it works: proof exit 1' || fail "no OPEN line: $OUT"
has_line '- [ ] C1 it works — verify: `false`' "the false tick is removed"
has_line '- [x] C2 it builds — verify: `true`' "the passing item is ticked"
RC=0; JSON=$("$CLI" goal check X-1 --json) || RC=$?
[ "$RC" = "1" ] || fail "--json exit code for not met: $RC"
printf '%s' "$JSON" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["verdict"] == "not_met", d
assert d["open"] == [{"id": "C1", "outcome": "it works", "reason": "proof exit 1"}], d
' || fail "--json for an unmet goal"

# ── a changed or removed baseline item fails the goal ────────────────────────
new_fixture baseline <<'EOF'
# T

## Checklist

- [ ] C1 it works — verify: `true`
- [ ] C2 it builds — verify: `true`
- [ ] C3 it ships — verify: `true`
EOF
run goal freeze X-1; expect_rc 0 "freeze"
cp "$SPEC" "$TMP/spec.orig"
sed 's/C2 it builds/C2 it mostly builds/' "$TMP/spec.orig" > "$SPEC"
run goal check X-1
expect_rc 1 "changed baseline item"
printf '%s\n' "$OUT" | grep -qxF 'FAILED-BASELINE C2 changed' || fail "no FAILED-BASELINE changed line: $OUT"
case "$(last)" in "GOAL NOT MET X-1 "*" open=1") ;; *) fail "verdict line: $(last)" ;; esac
grep -v 'C3 it ships' "$TMP/spec.orig" > "$SPEC"
run goal check X-1
expect_rc 1 "removed baseline item"
printf '%s\n' "$OUT" | grep -qxF 'FAILED-BASELINE C3 missing' || fail "no FAILED-BASELINE missing line: $OUT"
cp "$TMP/spec.orig" "$SPEC"
run goal check X-1
expect_rc 0 "restored baseline"

# ── skip: bad ground, failing proof, passing proof, approve, reject ──────────
new_fixture skip <<'EOF'
# T

## Checklist

- [ ] C1 it works — verify: `true`
- [ ] C2 the old flag is removed — verify: `false`
- [-] C3 a skip written by hand — verify: `false`
EOF
run goal freeze X-1; expect_rc 0 "freeze"
run goal skip X-1 C2 --ground "too hard" --proof "true"
expect_rc 3 "skip with a bad ground"
case "$OUT" in *gone*covered-by*) ;; *) fail "bad-ground message does not list the grounds: $OUT" ;; esac
run goal skip X-1 C2 --ground gone --proof "false"
expect_rc 1 "skip with a failing proof"
[ "$OUT" = "SKIP REFUSED C2: proof exit 1" ] || fail "refusal output: $OUT"
has_line '- [ ] C2 the old flag is removed — verify: `false`' "a refused skip changes nothing"
[ ! -s .trc/goal/X-1.skips ] || fail "a refused skip left a record"
run goal skip X-1 C2 --ground covered-by:C9 --proof "true"
expect_rc 3 "covered-by an item that does not exist"
run goal skip X-1 C2 --ground covered-by:C3 --proof "true"
expect_rc 3 "covered-by an item that is skipped"

run goal check X-1
expect_rc 1 "hand-written skip"
printf '%s\n' "$OUT" | grep -qxF 'OPEN C3 a skip written by hand: proof exit 1' || fail "hand-written [-] is not open: $OUT"
has_line '- [ ] C3 a skip written by hand — verify: `false`' "hand-written [-] is opened again"

run goal skip X-1 C3 --ground covered-by:C1 --proof "true"
expect_rc 0 "skip covered-by"
run goal skip X-1 C2 --ground gone --proof "test ! -e old-flag"
expect_rc 0 "skip with a passing proof"
[ "$OUT" = "SKIPPED C2 pending user approval" ] || fail "skip output: $OUT"
has_line '- [-] C2 the old flag is removed — verify: `false`' "skip writes [-]"
[ "$(grep -c "^C2	gone	test ! -e old-flag$" .trc/goal/X-1.skips)" = "1" ] || fail "skips record: $(cat .trc/goal/X-1.skips)"
run goal approve X-1 C1
expect_rc 3 "approve of an item that is not a skip and not manual"
run goal approve X-1 C3
expect_rc 0 "approve C3"

run goal check X-1
expect_rc 2 "valid skip, not approved"
case "$(last)" in "GOAL MET, 1 PENDING USER X-1 base="*" head="*) ;; *) fail "verdict line: $(last)" ;; esac
printf '%s\n' "$OUT" | grep -qxF 'PENDING C2 skip (gone): the old flag is removed' || fail "no PENDING skip line: $OUT"
RC=0; JSON=$("$CLI" goal check X-1 --json) || RC=$?
[ "$RC" = "2" ] || fail "--json exit code for pending: $RC"
printf '%s' "$JSON" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["verdict"] == "pending", d
assert d["pending"] == [{"id": "C2", "kind": "skip", "outcome": "the old flag is removed"}], d
assert d["skipped"] == ["C2", "C3"], d
' || fail "--json for a pending goal"

run goal approve X-1 C2
expect_rc 0 "approve"
run goal check X-1
expect_rc 0 "approved skip"
case "$(last)" in "GOAL MET X-1 "*) ;; *) fail "verdict line: $(last)" ;; esac
has_line '- [-] C2 the old flag is removed — verify: `false`' "an approved skip keeps [-]"

# The stored skip proof runs again in each check.
touch old-flag
run goal check X-1
expect_rc 1 "skip proof that fails now"
has_line '- [ ] C2 the old flag is removed — verify: `false`' "a skip with a failing proof is opened"
rm old-flag
run goal skip X-1 C2 --ground gone --proof "test ! -e old-flag"; expect_rc 0 "skip again"
run goal check X-1
expect_rc 2 "a new skip needs a new approval"
run goal approve X-1 C2; expect_rc 0 "approve again"

run goal reject X-1 C2
expect_rc 0 "reject"
has_line '- [ ] C2 the old flag is removed — verify: `false`' "reject opens the box"
! grep -q '^C2' .trc/goal/X-1.skips || fail "reject left the skips record"
! grep -qx 'C2' .trc/goal/X-1.approved || fail "reject left the approval"
run goal check X-1
expect_rc 1 "rejected skip"
printf '%s\n' "$OUT" | grep -qxF 'OPEN C2 the old flag is removed: proof exit 1' || fail "rejected item is not open: $OUT"

# ── a manual item waits for the user ─────────────────────────────────────────
new_fixture manual <<'EOF'
# T

## Checklist

- [ ] C1 it works — verify: `true`
- [x] C2 the page looks right — verify(manual): open the page and look
- [x] C3 legacy proof with no command — verify: read the log
EOF
run goal freeze X-1; expect_rc 0 "freeze"
run goal check X-1
expect_rc 2 "manual items"
case "$(last)" in "GOAL MET, 2 PENDING USER X-1 "*) ;; *) fail "verdict line: $(last)" ;; esac
printf '%s\n' "$OUT" | grep -qxF 'PENDING C2 manual: the page looks right' || fail "no PENDING manual line: $OUT"
has_line '- [ ] C2 the page looks right — verify(manual): open the page and look' "manual box stays open"
run goal approve X-1 C2 C3; expect_rc 0 "approve manual"
run goal check X-1
expect_rc 0 "approved manual items"
has_line '- [x] C2 the page looks right — verify(manual): open the page and look' "approved manual box is ticked"

# ── add: next id, (added), not met until the proof passes, baseline valid ────
new_fixture add <<'EOF'
# T

## Checklist

- [ ] C1 it works — verify: `true`
- [ ] C2 it builds — verify: `true`

## Notes

Text after the checklist.
EOF
run goal freeze X-1; expect_rc 0 "freeze"
cp .trc/goal/X-1.baseline "$TMP/baseline.before"
run goal add X-1 "the marker file exists"
expect_rc 3 "add without a proof flag"
run goal add X-1 "the marker file exists" --verify "true" --manual "look"
expect_rc 3 "add with both proof flags"
run goal add X-1 "the marker file exists" --verify "test -f marker"
expect_rc 0 "add"
[ "$OUT" = "ADDED C3" ] || fail "add output: $OUT"
has_line '- [ ] C3 the marker file exists (added) — verify: `test -f marker`' "added line"
[ "$(grep -n 'C3 the marker' "$SPEC" | cut -d: -f1)" = "7" ] || fail "the added item is not at the end of the checklist: $(cat "$SPEC")"
cmp -s .trc/goal/X-1.baseline "$TMP/baseline.before" || fail "add changed the baseline"
run goal check X-1
expect_rc 1 "added item with a failing proof"
printf '%s\n' "$OUT" | grep -qxF 'OPEN C3 the marker file exists (added): proof exit 1' || fail "no OPEN line for the added item: $OUT"
! printf '%s\n' "$OUT" | grep -q 'FAILED-BASELINE' || fail "an added item broke the baseline: $OUT"
touch marker
run goal check X-1
expect_rc 0 "added item with a passing proof"
"$CLI" goal check X-1 --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["verdict"] == "met" and d["added"] == ["C3"], d
' || fail "--json lists the added item"
run goal add X-1 "a person checks the copy" --manual "read the page"
expect_rc 0 "add --manual"
has_line '- [ ] C4 a person checks the copy (added) — verify(manual): read the page' "added manual line"

# ── start prints the exact /goal line and writes the active goal ─────────────
new_fixture start <<'EOF'
# T

## Checklist

- [ ] it works — verify: `true`
EOF
run goal start X-1
expect_rc 0 "start"
# shellcheck disable=SC2016
[ "$(last)" = '/goal the latest run of `tricycle goal check X-1` printed a line that starts with GOAL MET, and no file changed after it' ] || fail "/goal line: $(last)"
printf '%s\n' "$OUT" | grep -qE '^BASELINE X-1 [0-9a-f]{12} items=1$' || fail "start prints no BASELINE line: $OUT"
printf '%s\n' "$OUT" | grep -qi 'not at plan time' || fail "start gives no warning for a late baseline: $OUT"
[ "$(cat .trc/goal/active)" = "X-1" ] || fail ".trc/goal/active: $(cat .trc/goal/active 2>&1)"
run goal start X-1
expect_rc 0 "second start"
! printf '%s\n' "$OUT" | grep -qi 'not at plan time' || fail "start warns although the baseline existed"
run goal start docs/specs/X-1.md
expect_rc 0 "start with a path"
[ "$(cat .trc/goal/active)" = "docs/specs/X-1.md" ] || fail "active for a path: $(cat .trc/goal/active)"
run goal check docs/specs/X-1.md
expect_rc 0 "check with a path"
case "$(last)" in "GOAL MET X-1 "*) ;; *) fail "verdict for a path: $(last)" ;; esac
run goal clear
expect_rc 0 "clear"
[ ! -e .trc/goal/active ] || fail "clear left .trc/goal/active"

# ── errors: no baseline, no spec, no subcommand, tracker store ───────────────
new_fixture errors <<'EOF'
# T

## Checklist

- [ ] it works — verify: `true`
EOF
run goal check X-1
expect_rc 3 "check without a baseline"
case "$OUT" in *"tricycle goal start"*) ;; *) fail "no pointer to goal start: $OUT" ;; esac
run goal check X-404; expect_rc 3 "missing spec"
run goal; expect_rc 3 "no subcommand"
run goal frobnicate X-1; expect_rc 3 "unknown subcommand"
printf 'project:\n  name: fixture\nspec:\n  store: linear\n' > tricycle.config.yml
run goal check X-1
expect_rc 3 "spec.store: linear"
[ "$OUT" = "tricycle goal: spec.store linear has no spec file, the goal gate is not supported" ] || fail "tracker store message: $OUT"

# ── a proof that runs past goal.proof_timeout fails ──────────────────────────
if command -v perl >/dev/null 2>&1; then
  new_fixture timeout 'goal:
  proof_timeout: 1
' <<'EOF'
# T

## Checklist

- [ ] C1 it ends — verify: `sleep 6`
EOF
  run goal freeze X-1; expect_rc 0 "freeze"
  START=$(date +%s)
  run goal check X-1
  expect_rc 1 "proof timeout"
  [ $(($(date +%s) - START)) -lt 6 ] || fail "the proof was not stopped at the timeout"
  case "$(last)" in "GOAL NOT MET X-1 "*) ;; *) fail "verdict line: $(last)" ;; esac
  has_line '- [ ] C1 it ends — verify: `sleep 6`' "a timed-out item stays open"
fi

# ── bytes outside the edited lines stay as they were ─────────────────────────
mkdir -p "$TMP/bytes/docs/specs"; cd "$TMP/bytes"
printf 'project:\n  name: fixture\n' > tricycle.config.yml
SPEC="$TMP/bytes/docs/specs/X-1.md"
printf '# T\n\ttab — ünï\n\n## Checklist\n\n- [ ] C1 a\\b & c — verify: `true`' > "$SPEC"
run goal freeze X-1; expect_rc 0 "freeze"
run goal check X-1; expect_rc 0 "check"
printf '# T\n\ttab — ünï\n\n## Checklist\n\n- [x] C1 a\\b & c — verify: `true`' > "$TMP/bytes.expected"
cmp -s "$SPEC" "$TMP/bytes.expected" || fail "check changed bytes outside the box"

echo "goal: OK"
