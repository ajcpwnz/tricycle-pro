#!/usr/bin/env bash
# core/hooks/guard-goal-push.sh: `git push` and `gh pr create` are blocked
# while the active goal is not met. Other commands pass without output.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HOOK="$REPO_ROOT/core/hooks/guard-goal-push.sh"
fail() { echo "FAIL: $1"; exit 1; }
[ -x "$HOOK" ] || fail "hook not executable at $HOOK"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# The real CLI on PATH under the name the hook looks for.
mkdir -p "$TMP/bin" "$TMP/proj/docs/specs" "$TMP/proj/sub"
ln -s "$REPO_ROOT/bin/tricycle" "$TMP/bin/tricycle"
export PATH="$TMP/bin:$PATH"

cd "$TMP/proj"
git init -q
printf 'project:\n  name: fixture\n' > tricycle.config.yml
printf '# T\n\n## Checklist\n\n- [x] C1 the marker exists — verify: `test -f marker`\n- [ ] C2 a person looks — verify(manual): look\n' > docs/specs/X-1.md

run_hook() { # <command> [cwd]
  jq -nc --arg c "$1" --arg d "${2:-$TMP/proj}" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | bash "$HOOK"
}
expect_pass() { # <label> <command> [cwd]
  local out
  out=$(run_hook "$2" "${3:-}") || fail "$1: hook exited non-zero"
  [ -z "$out" ] || fail "$1: expected no output, got: $out"
}
expect_block() { # <label> <command> [cwd] -> REASON
  local out
  out=$(run_hook "$2" "${3:-}") || fail "$1: hook exited non-zero"
  [ "$(printf '%s' "$out" | jq -r '.decision // empty')" = "block" ] || fail "$1: expected a block, got: $out"
  REASON=$(printf '%s' "$out" | jq -r '.reason')
}

# No active goal: nothing is blocked.
expect_pass "non-push, no goal" "ls -la"
expect_pass "push, no active goal" "git push origin HEAD"

tricycle goal start X-1 >/dev/null

# Commands that do not push pass, with an unmet active goal too.
expect_pass "non-push" "ls -la"
expect_pass "git commit that names push" "git commit -m 'push it later'"
expect_pass "git stash push" "git stash push -m wip"
expect_pass "gh pr view" "gh pr view 12"

# Unmet goal: the push and the PR are blocked, and the reason carries the check output.
expect_block "git push, unmet goal" "git push origin HEAD"
case "$REASON" in *"OPEN C1 the marker exists: proof exit 1"*) ;; *) fail "reason has no OPEN line: $REASON" ;; esac
case "$REASON" in *"GOAL NOT MET X-1 "*) ;; *) fail "reason has no verdict line: $REASON" ;; esac
case "$REASON" in *"tricycle goal approve"*) ;; *) fail "reason does not name goal approve: $REASON" ;; esac
grep -qxF -- '- [ ] C1 the marker exists — verify: `test -f marker`' docs/specs/X-1.md || fail "the hook check did not open the false tick"
expect_block "gh pr create" "gh pr create --fill"
expect_block "push after other commands" "git add -A && git commit -m x && git -C . push -u origin feat"
expect_block "push with an env prefix" "GIT_TRACE=1 git push"
expect_block "push from a subdirectory" "git push" "$TMP/proj/sub"

# Met but pending the user: blocked until the user approves.
touch marker
expect_block "push, pending user" "git push"
case "$REASON" in *"GOAL MET, 1 PENDING USER X-1 "*) ;; *) fail "reason has no pending verdict: $REASON" ;; esac
case "$REASON" in *"PENDING C2 manual: a person looks"*) ;; *) fail "reason has no PENDING line: $REASON" ;; esac

# Met goal: the push passes.
tricycle goal approve X-1 C2 >/dev/null
expect_pass "push, met goal" "git push origin HEAD"
expect_pass "gh pr create, met goal" "gh pr create --fill"

# Cleared goal: the push passes again with an unmet checklist.
rm marker
expect_block "push, goal unmet again" "git push"
tricycle goal clear
expect_pass "push, goal cleared" "git push"

echo "goal-push-hook: OK"
