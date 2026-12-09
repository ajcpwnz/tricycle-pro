#!/bin/bash
# PreToolUse(Bash): no `git push` and no `gh pr create` while the active goal
# is not met.
#
# `tricycle goal start <id>` writes the spec id to .trc/goal/active. This hook
# runs `tricycle goal check <id>` again and blocks the command unless the check
# exits 0. Without an active goal, or without the CLI, the hook does nothing.

INPUT=$(cat)
CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
[ -n "$CMD" ] || exit 0
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$CWD" ] || CWD="$PWD"

block() { jq -nc --arg r "$1" '{decision:"block", reason:$r}'; exit 0; }

# Split on ; | & and parentheses outside quotes, one segment per line.
split_segments() {
  awk '{
    line = $0; out = ""; q = ""
    for (i = 1; i <= length(line); i++) {
      c = substr(line, i, 1)
      if (q != "") { if (c == "\\" && q == "\"") { out = out c substr(line, ++i, 1); continue }
                     if (c == q) q = ""; out = out c; continue }
      if (c == "\"" || c == "'"'"'") { q = c; out = out c; continue }
      if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")") { out = out "\n"; continue }
      out = out c
    }
    print out
  }'
}

# Is this `git ...` word list a push? Global options before the subcommand are skipped.
is_git_push() {
  local w skip=0
  for w in "${@:2}"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      -C|-c|--git-dir|--work-tree|--namespace) skip=1 ;;
      -*) ;;
      push) return 0 ;;
      *) return 1 ;;
    esac
  done
  return 1
}

PUSHES=0
while IFS= read -r SEG; do
  SEG=$(printf '%s' "$SEG" | sed -E 's/^[[:space:]]*//; s/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)+//')
  [ -n "$SEG" ] || continue
  read -ra W <<< "$SEG"
  case "${W[0]}" in
    git) is_git_push "${W[@]}" && PUSHES=1 ;;
    gh) [ "${W[1]}" = "pr" ] && [ "${W[2]}" = "create" ] && PUSHES=1 ;;
  esac
done <<< "$(printf '%s\n' "$CMD" | split_segments)"
[ "$PUSHES" = 1 ] || exit 0

# The goal state is in the directory where `tricycle goal start` ran: the
# payload cwd, or the root of its repo when the cwd is a subdirectory.
ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)
DIR="$CWD"
if [ ! -f "$DIR/.trc/goal/active" ] && [ -n "$ROOT" ]; then DIR="$ROOT"; fi
[ -f "$DIR/.trc/goal/active" ] || exit 0
ACTIVE=$(head -n 1 "$DIR/.trc/goal/active")
[ -n "$ACTIVE" ] || exit 0

CLI=$(command -v tricycle 2>/dev/null)
if [ -z "$CLI" ] && [ -n "$ROOT" ] && [ -x "$ROOT/bin/tricycle" ]; then CLI="$ROOT/bin/tricycle"; fi
[ -n "$CLI" ] || exit 0

OUT=$(cd "$DIR" && "$CLI" goal check "$ACTIVE" 2>&1 </dev/null)
RC=$?
[ "$RC" = 0 ] && exit 0

block "BLOCKED: the active goal $ACTIVE is not met, so there is no push and no pull request. Output of \`tricycle goal check $ACTIVE\` (exit $RC):
$OUT
Do the open items, then run the check again. Pending items need \`tricycle goal approve $ACTIVE <item-id>\` after the user approves them."
