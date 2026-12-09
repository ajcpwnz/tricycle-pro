#!/usr/bin/env bash
# goal.sh — `tricycle goal`: the checklist verdict of a spec, computed from facts.
#
# The script re-runs the proof command of each checklist item and compares the
# items with a frozen baseline. It is the only thing that decides a box: a tick
# that an agent wrote by hand does not count.
#
# Exit codes of `goal check`: 0 met, 1 not met, 2 met with items that wait for
# the user. All usage and setup errors exit 3.

GOAL_US=$'\x1f'
GOAL_FILE=""
GOAL_ID=""
GOAL_DIR=""
GOAL_TIMEOUT=600
GOAL_N=0
GOAL_LINE=()
GOAL_STATE=()
GOAL_IID=()
GOAL_REST=()
GOAL_IDX=0
GOAL_OUTCOME=""
GOAL_KIND=""
GOAL_CMD=""
GOAL_RC=0
GOAL_PN=0
GOAL_PCMD=()
GOAL_PRC=()

# Shared awk prelude: out() joins lines with "\n", and END restores the final
# newline only when the source file had one. Every other byte stays as it was.
GOAL_AWK_OUT='function out(s) { printf "%s%s", (goal_n++ ? "\n" : ""), s }
END { if (goal_n && ENVIRON["GOAL_NL"] == "1") printf "\n" }
'

goal_die() { echo "tricycle goal: $*" >&2; exit 3; }

goal_usage() {
  cat << 'EOF'
Usage:
  tricycle goal freeze <id> [--force]         Give ids to checklist items and freeze the baseline
  tricycle goal start <id>                    Set the active goal and print the /goal line
  tricycle goal check <id> [--json]           Run every proof again and print the verdict
  tricycle goal add <id> "<outcome>" --verify "<cmd>" | --manual "<text>"
  tricycle goal skip <id> <item-id> --ground gone|covered-by:<item-id> --proof "<cmd>"
  tricycle goal approve <id> <item-id>...     Record the user approval of a skip or a manual item
  tricycle goal reject <id> <item-id>...      Drop the skip and the approval, open the item again
  tricycle goal clear                         Remove the active goal

<id> is a spec id (resolved through spec.store and spec.dir) or a path to a spec file.
Exit codes of check: 0 met, 1 not met, 2 met with items that wait for the user, 3 error.
EOF
}

goal_load_config() {
  if [ -f "$CWD/tricycle.config.yml" ]; then load_config; else CONFIG_DATA=""; fi
  GOAL_TIMEOUT=$(cfg_get_or "goal.proof_timeout" "600")
  case "$GOAL_TIMEOUT" in ''|*[!0-9]*) GOAL_TIMEOUT=600 ;; esac
}

goal_resolve() { # <spec id or path> -> GOAL_FILE GOAL_ID GOAL_DIR
  local arg="$1" store dir
  [ -n "$arg" ] || { goal_usage >&2; exit 3; }
  if [ -f "$arg" ]; then
    GOAL_FILE="$arg"
  else
    store=$(cfg_get_or "spec.store" "repo")
    dir=$(cfg_get_or "spec.dir" "docs/specs")
    case "$store" in
      repo) GOAL_FILE="$CWD/$dir/$arg.md" ;;
      obsidian)
        [ -n "${OBSIDIAN_VAULT_PATH:-}" ] || goal_die "OBSIDIAN_VAULT_PATH is not set (spec.store: obsidian)"
        GOAL_FILE="$OBSIDIAN_VAULT_PATH/$dir/$arg.md"
        ;;
      *)
        echo "tricycle goal: spec.store $store has no spec file, the goal gate is not supported" >&2
        exit 3
        ;;
    esac
    [ -f "$GOAL_FILE" ] || goal_die "spec file not found: $GOAL_FILE"
  fi
  GOAL_ID=$(basename "$GOAL_FILE")
  GOAL_ID="${GOAL_ID%.md}"
  GOAL_DIR="$CWD/.trc/goal"
}

goal_has_section() {
  grep -qE '^## Checklist[[:space:]]*$' "$GOAL_FILE"
}

goal_need_section() {
  goal_has_section || goal_die "no '## Checklist' section in $GOAL_FILE"
}

goal_hash() { printf '%s' "$1" | $SHA_CMD | cut -d' ' -f1; }

goal_base_hash() { $SHA_CMD < "$GOAL_DIR/$GOAL_ID.baseline" | cut -c1-12; }

# Read the items of the `## Checklist` section into the GOAL_* arrays.
# State: o open, x done, s skipped. The id is empty when the line has none.
goal_parse() {
  GOAL_N=0; GOAL_LINE=(); GOAL_STATE=(); GOAL_IID=(); GOAL_REST=()
  local l s i r
  while IFS="$GOAL_US" read -r l s i r; do
    [ -n "$l" ] || continue
    GOAL_LINE[$GOAL_N]="$l"; GOAL_STATE[$GOAL_N]="$s"; GOAL_IID[$GOAL_N]="$i"; GOAL_REST[$GOAL_N]="$r"
    GOAL_N=$((GOAL_N + 1))
  done < <(LC_ALL=C awk '
    BEGIN { US = sprintf("%c", 31) }
    { line = $0; sub(/\r$/, "", line) }
    line ~ /^## / { insec = (line ~ /^## Checklist[ \t]*$/) ? 1 : 0; next }
    insec && line ~ /^- \[[ xX-]\]([ \t]|$)/ {
      c = substr(line, 4, 1); st = "o"
      if (c == "x" || c == "X") st = "x"
      if (c == "-") st = "s"
      rest = substr(line, 6); sub(/^[ \t]+/, "", rest); sub(/[ \t]+$/, "", rest)
      id = ""
      if (match(rest, /^C[0-9]+([ \t]|$)/)) {
        id = substr(rest, 1, RLENGTH); sub(/[ \t]+$/, "", id)
        rest = substr(rest, RLENGTH + 1); sub(/^[ \t]+/, "", rest)
      }
      print NR US st US id US rest
    }' "$GOAL_FILE")
}

goal_find() { # <item id> -> GOAL_IDX
  local i=0
  while [ "$i" -lt "$GOAL_N" ]; do
    if [ "${GOAL_IID[$i]}" = "$1" ]; then GOAL_IDX=$i; return 0; fi
    i=$((i + 1))
  done
  return 1
}

# Split the item text into outcome, proof kind (run or manual) and command.
goal_split() { # <item text> -> GOAL_OUTCOME GOAL_KIND GOAL_CMD
  local rest="$1" pre_run pre_manual after trimmed
  GOAL_KIND=manual; GOAL_CMD=""; GOAL_OUTCOME="$rest"
  pre_run="${rest%%"verify:"*}"
  pre_manual="${rest%%"verify(manual):"*}"
  if [ "${#pre_run}" -lt "${#pre_manual}" ]; then
    GOAL_OUTCOME="$pre_run"
    after="${rest#*"verify:"}"
    case "$after" in
      *'`'*'`'*)
        after="${after#*\`}"
        GOAL_CMD="${after%\`*}"
        [ -n "$GOAL_CMD" ] && GOAL_KIND=run
        ;;
    esac
  elif [ "${#pre_manual}" -lt "${#rest}" ]; then
    GOAL_OUTCOME="$pre_manual"
  fi
  # Drop the separator before the verify clause.
  while :; do
    trimmed="$GOAL_OUTCOME"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    trimmed="${trimmed%—}"; trimmed="${trimmed%–}"
    [ "$trimmed" = "$GOAL_OUTCOME" ] && break
    GOAL_OUTCOME="$trimmed"
  done
  return 0
}

# Run an awk program over the spec and replace the spec only when the result
# is different, so a check that changes nothing does not touch the file.
goal_rewrite() { # <awk program>; parameters come in exported GOAL_* variables
  local tmp="$GOAL_FILE.tmp.$$" nl=1
  if [ -s "$GOAL_FILE" ] && [ "$(tail -c1 "$GOAL_FILE" | wc -l | tr -d '[:space:]')" = "0" ]; then nl=0; fi
  cp -p "$GOAL_FILE" "$tmp"
  LC_ALL=C GOAL_NL=$nl awk "$GOAL_AWK_OUT$1" "$GOAL_FILE" > "$tmp"
  if cmp -s "$tmp" "$GOAL_FILE"; then rm -f "$tmp"; else mv -f "$tmp" "$GOAL_FILE"; fi
}

goal_set_boxes() { # <"line:state,line:state,">
  [ -n "$1" ] || return 0
  GOAL_EDITS="$1" goal_rewrite '
    BEGIN { n = split(ENVIRON["GOAL_EDITS"], e, ","); for (i = 1; i <= n; i++) { split(e[i], p, ":"); if (p[1] != "") m[p[1]] = p[2] } }
    { l = $0
      if (NR in m) { c = " "; if (m[NR] == "x") c = "x"; if (m[NR] == "s") c = "-"; sub(/^- \[[ xX-]\]/, "- [" c "]", l) }
      out(l) }'
}

goal_max_id() {
  local max=0 i=0 n
  while [ "$i" -lt "$GOAL_N" ]; do
    n="${GOAL_IID[$i]#C}"
    if [ -n "$n" ] && [ "$((10#$n))" -gt "$max" ]; then max=$((10#$n)); fi
    i=$((i + 1))
  done
  if [ -f "$GOAL_DIR/$GOAL_ID.baseline" ]; then
    while read -r n _; do
      n="${n#C}"
      case "$n" in ''|*[!0-9]*) continue ;; esac
      if [ "$((10#$n))" -gt "$max" ]; then max=$((10#$n)); fi
    done < "$GOAL_DIR/$GOAL_ID.baseline"
  fi
  printf '%s' "$max"
}

# Parse the spec, give the next free C<n> to each item that has no id, and
# refuse a spec in which two items share an id.
goal_load_items() {
  goal_parse
  local i=0 next edits="" j
  next=$(($(goal_max_id) + 1))
  while [ "$i" -lt "$GOAL_N" ]; do
    if [ -z "${GOAL_IID[$i]}" ]; then
      edits="$edits${GOAL_LINE[$i]}:C$next,"
      next=$((next + 1))
    fi
    i=$((i + 1))
  done
  if [ -n "$edits" ]; then
    GOAL_EDITS="$edits" goal_rewrite '
      BEGIN { n = split(ENVIRON["GOAL_EDITS"], e, ","); for (i = 1; i <= n; i++) { split(e[i], p, ":"); if (p[1] != "") m[p[1]] = p[2] } }
      { l = $0
        if (NR in m) { rest = substr(l, 6); sub(/^[ \t]+/, "", rest); l = substr(l, 1, 5) " " m[NR] (rest == "" ? "" : " " rest) }
        out(l) }'
    goal_parse
  fi
  i=0
  while [ "$i" -lt "$GOAL_N" ]; do
    j=$((i + 1))
    while [ "$j" -lt "$GOAL_N" ]; do
      [ "${GOAL_IID[$i]}" != "${GOAL_IID[$j]}" ] || goal_die "two checklist items have the id ${GOAL_IID[$i]} in $GOAL_FILE"
      j=$((j + 1))
    done
    i=$((i + 1))
  done
}

# Run a proof command in $CWD with the configured timeout. Each distinct
# command runs once in one invocation of the CLI.
goal_run_proof() { # <command> -> GOAL_RC
  local cmd="$1" i=0
  while [ "$i" -lt "$GOAL_PN" ]; do
    if [ "${GOAL_PCMD[$i]}" = "$cmd" ]; then GOAL_RC="${GOAL_PRC[$i]}"; return 0; fi
    i=$((i + 1))
  done
  GOAL_RC=0
  if [ "$GOAL_TIMEOUT" -gt 0 ] && command -v perl >/dev/null 2>&1; then
    # The proof gets its own process group, so a timeout stops its children too.
    (cd "$CWD" && exec perl -e '
      my $t = shift; my $p = fork();
      exit 127 unless defined $p;
      if (!$p) { eval { setpgrp(0, 0) }; exec @ARGV; exit 127 }
      $SIG{ALRM} = sub { kill "TERM", -$p; kill "TERM", $p; sleep 1; kill "KILL", -$p; kill "KILL", $p; exit 124 };
      alarm $t; waitpid($p, 0);
      exit(($? & 127) ? 128 + ($? & 127) : $? >> 8);
    ' "$GOAL_TIMEOUT" bash -c "$cmd") >/dev/null 2>&1 </dev/null || GOAL_RC=$?
  else
    (cd "$CWD" && exec bash -c "$cmd") >/dev/null 2>&1 </dev/null || GOAL_RC=$?
  fi
  GOAL_PCMD[$GOAL_PN]="$cmd"; GOAL_PRC[$GOAL_PN]="$GOAL_RC"; GOAL_PN=$((GOAL_PN + 1))
  return 0
}

goal_is_approved() { # <item id>
  [ -f "$GOAL_DIR/$GOAL_ID.approved" ] && grep -qxF "$1" "$GOAL_DIR/$GOAL_ID.approved"
}

goal_skip_record() { # <item id> -> prints "<ground>\t<proof>", or nothing
  [ -f "$GOAL_DIR/$GOAL_ID.skips" ] || return 0
  LC_ALL=C awk -F'\t' -v id="$1" '$1 == id { sub(/^[^\t]*\t/, ""); print; exit }' "$GOAL_DIR/$GOAL_ID.skips"
}

goal_drop_line() { # <file> <item id>: remove the record of this id
  [ -f "$1" ] || return 0
  LC_ALL=C awk -F'\t' -v id="$2" '$1 != id' "$1" > "$1.tmp.$$"
  mv -f "$1.tmp.$$" "$1"
}

goal_json_str() {
  local s tab=$'\t'
  s=$(json_escape "$1")
  s="${s//$tab/\\t}"
  printf '"%s"' "$s"
}

goal_head() {
  git -C "$CWD" rev-parse --short HEAD 2>/dev/null || printf 'nogit'
}

goal_do_freeze() {
  goal_need_section
  goal_load_items
  [ "$GOAL_N" -gt 0 ] || goal_die "the '## Checklist' section of $GOAL_FILE has no items"
  mkdir -p "$GOAL_DIR"
  local i=0 out="$GOAL_DIR/$GOAL_ID.baseline"
  : > "$out.tmp.$$"
  while [ "$i" -lt "$GOAL_N" ]; do
    printf '%s %s\n' "${GOAL_IID[$i]}" "$(goal_hash "${GOAL_REST[$i]}")" >> "$out.tmp.$$"
    i=$((i + 1))
  done
  mv -f "$out.tmp.$$" "$out"
  echo "BASELINE $GOAL_ID $(goal_base_hash) items=$GOAL_N"
}

goal_freeze() { # <spec> <force>
  goal_resolve "$1"
  if [ -f "$GOAL_DIR/$GOAL_ID.baseline" ] && [ "$2" != "1" ]; then
    goal_die "a baseline for $GOAL_ID exists already. Use --force to replace it."
  fi
  goal_do_freeze
}

goal_start() { # <spec>
  goal_resolve "$1"
  if [ -f "$GOAL_DIR/$GOAL_ID.baseline" ]; then
    goal_need_section
    goal_parse
    echo "BASELINE $GOAL_ID $(goal_base_hash) items=$(wc -l < "$GOAL_DIR/$GOAL_ID.baseline" | tr -d '[:space:]')"
  else
    echo "WARNING no baseline for $GOAL_ID: it was frozen now and not at plan time"
    goal_do_freeze
  fi
  mkdir -p "$GOAL_DIR"
  printf '%s\n' "$1" > "$GOAL_DIR/active"
  # shellcheck disable=SC2016
  printf '/goal the latest run of `tricycle goal check %s` printed a line that starts with GOAL MET, and no file changed after it\n' "$1"
}

goal_check() { # <spec> <json>
  goal_resolve "$1"
  local json="$2" bfile
  bfile="$GOAL_DIR/$GOAL_ID.baseline"
  [ -f "$bfile" ] || goal_die "no baseline for $GOAL_ID. Run: tricycle goal start $1"
  goal_load_items

  local i=0 id st rest want new rec ground proof target valid edits=""
  local lines="" n_open=0 n_pending=0
  local j_open="" j_pending="" j_added="" j_skipped=""
  local nl=$'\n' tab=$'\t'

  while [ "$i" -lt "$GOAL_N" ]; do
    id="${GOAL_IID[$i]}"; st="${GOAL_STATE[$i]}"; rest="${GOAL_REST[$i]}"
    goal_split "$rest"
    new=""
    want=$(LC_ALL=C awk -v id="$id" '$1 == id { print $2; exit }' "$bfile")
    if [ -z "$want" ]; then
      j_added="$j_added${j_added:+,}$(goal_json_str "$id")"
    elif [ "$want" != "$(goal_hash "$rest")" ]; then
      new=o
      lines="$lines${nl}FAILED-BASELINE $id changed"
      n_open=$((n_open + 1))
      j_open="$j_open${j_open:+,}{\"id\":$(goal_json_str "$id"),\"outcome\":$(goal_json_str "$GOAL_OUTCOME"),\"reason\":\"baseline changed\"}"
    fi

    if [ -z "$new" ] && [ "$st" = "s" ]; then
      rec=$(goal_skip_record "$id")
      valid=0
      if [ -n "$rec" ]; then
        ground="${rec%%"$tab"*}"; proof="${rec#*"$tab"}"
        valid=1
        case "$ground" in
          gone) ;;
          covered-by:*)
            # The item that covers this one must still be there and not skipped.
            target="${ground#covered-by:}"
            if ! goal_find "$target" || [ "${GOAL_STATE[$GOAL_IDX]}" = "s" ]; then valid=0; fi
            ;;
          *) valid=0 ;;
        esac
        if [ "$valid" = "1" ]; then
          goal_run_proof "$proof"
          [ "$GOAL_RC" = "0" ] || valid=0
        fi
      fi
      if [ "$valid" = "1" ]; then
        new=s
        j_skipped="$j_skipped${j_skipped:+,}$(goal_json_str "$id")"
        if ! goal_is_approved "$id"; then
          lines="$lines${nl}PENDING $id skip ($ground): $GOAL_OUTCOME"
          n_pending=$((n_pending + 1))
          j_pending="$j_pending${j_pending:+,}{\"id\":$(goal_json_str "$id"),\"kind\":\"skip\",\"outcome\":$(goal_json_str "$GOAL_OUTCOME")}"
        fi
      fi
    fi

    if [ -z "$new" ]; then
      if [ "$GOAL_KIND" = "run" ]; then
        goal_run_proof "$GOAL_CMD"
        if [ "$GOAL_RC" = "0" ]; then
          new=x
        else
          new=o
          lines="$lines${nl}OPEN $id $GOAL_OUTCOME: proof exit $GOAL_RC"
          n_open=$((n_open + 1))
          j_open="$j_open${j_open:+,}{\"id\":$(goal_json_str "$id"),\"outcome\":$(goal_json_str "$GOAL_OUTCOME"),\"reason\":\"proof exit $GOAL_RC\"}"
        fi
      elif goal_is_approved "$id"; then
        new=x
      else
        new=o
        lines="$lines${nl}PENDING $id manual: $GOAL_OUTCOME"
        n_pending=$((n_pending + 1))
        j_pending="$j_pending${j_pending:+,}{\"id\":$(goal_json_str "$id"),\"kind\":\"manual\",\"outcome\":$(goal_json_str "$GOAL_OUTCOME")}"
      fi
    fi

    [ "$new" = "$st" ] || edits="$edits${GOAL_LINE[$i]}:$new,"
    i=$((i + 1))
  done

  # Baseline items that are no longer in the checklist.
  while read -r id _; do
    [ -n "$id" ] || continue
    if ! goal_find "$id"; then
      lines="$lines${nl}FAILED-BASELINE $id missing"
      n_open=$((n_open + 1))
      j_open="$j_open${j_open:+,}{\"id\":$(goal_json_str "$id"),\"outcome\":\"\",\"reason\":\"baseline missing\"}"
    fi
  done < "$bfile"

  goal_set_boxes "$edits"

  local base head verdict code
  base=$(goal_base_hash); head=$(goal_head)
  if [ "$n_open" -gt 0 ]; then
    verdict="GOAL NOT MET $GOAL_ID base=$base head=$head open=$n_open"; code=1
  elif [ "$n_pending" -gt 0 ]; then
    verdict="GOAL MET, $n_pending PENDING USER $GOAL_ID base=$base head=$head"; code=2
  else
    verdict="GOAL MET $GOAL_ID base=$base head=$head"; code=0
  fi

  if [ "$json" = "1" ]; then
    local v=met
    [ "$code" = "2" ] && v=pending
    [ "$code" = "1" ] && v=not_met
    printf '{"id":%s,"verdict":"%s","base":"%s","head":"%s","open":[%s],"pending":[%s],"added":[%s],"skipped":[%s]}\n' \
      "$(goal_json_str "$GOAL_ID")" "$v" "$base" "$head" "$j_open" "$j_pending" "$j_added" "$j_skipped"
  else
    [ -z "$lines" ] || printf '%s\n' "${lines#"$nl"}"
    echo "$verdict"
  fi
  exit "$code"
}

goal_add() { # <spec> <outcome> <kind: run|manual> <proof text>
  goal_resolve "$1"
  local outcome="$2" kind="$3" text="$4" at next line
  [ -n "$outcome" ] || goal_die "goal add needs an outcome"
  [ -n "$text" ] || goal_die "the proof of the new item is empty"
  case "$outcome$text" in *$'\n'*|*$'\r'*) goal_die "the outcome and the proof must each be one line" ;; esac
  goal_need_section
  goal_load_items
  next=$(($(goal_max_id) + 1))
  if [ "$kind" = "run" ]; then
    line="- [ ] C$next $outcome (added) — verify: \`$text\`"
  else
    line="- [ ] C$next $outcome (added) — verify(manual): $text"
  fi
  # The new item goes after the last non-blank line of the section.
  at=$(LC_ALL=C awk '
    { line = $0; sub(/\r$/, "", line) }
    line ~ /^## / { insec = (line ~ /^## Checklist[ \t]*$/) ? 1 : 0 }
    insec && line ~ /[^ \t]/ { at = NR }
    END { print at + 0 }' "$GOAL_FILE")
  GOAL_AT="$at" GOAL_TEXT="$line" goal_rewrite '
    { out($0); if (NR == ENVIRON["GOAL_AT"] + 0) out(ENVIRON["GOAL_TEXT"]) }'
  echo "ADDED C$next"
}

goal_skip() { # <spec> <item id> <ground> <proof>
  goal_resolve "$1"
  local item="$2" ground="$3" proof="$4" line other
  [ -n "$item" ] || goal_die "goal skip needs an item id"
  case "$ground" in
    gone|covered-by:?*) ;;
    *) goal_die "the ground of a skip must be one of: gone, covered-by:<item-id> (got '$ground')" ;;
  esac
  [ -n "$proof" ] || goal_die "goal skip needs --proof \"<cmd>\""
  case "$proof" in *$'\n'*|*$'\r'*) goal_die "the proof must be one line" ;; esac
  goal_need_section
  goal_load_items
  goal_find "$item" || goal_die "no checklist item $item in $GOAL_FILE"
  line="${GOAL_LINE[$GOAL_IDX]}"
  if [ "$ground" != "gone" ]; then
    other="${ground#covered-by:}"
    [ "$other" != "$item" ] || goal_die "an item cannot be covered by itself"
    goal_find "$other" || goal_die "no checklist item $other in $GOAL_FILE (ground $ground)"
    [ "${GOAL_STATE[$GOAL_IDX]}" != "s" ] || goal_die "item $other is skipped itself, it cannot cover $item"
  fi
  goal_run_proof "$proof"
  if [ "$GOAL_RC" != "0" ]; then
    echo "SKIP REFUSED $item: proof exit $GOAL_RC"
    exit 1
  fi
  mkdir -p "$GOAL_DIR"
  goal_drop_line "$GOAL_DIR/$GOAL_ID.skips" "$item"
  # A new skip needs a new approval.
  goal_drop_line "$GOAL_DIR/$GOAL_ID.approved" "$item"
  printf '%s\t%s\t%s\n' "$item" "$ground" "$proof" >> "$GOAL_DIR/$GOAL_ID.skips"
  goal_set_boxes "$line:s,"
  echo "SKIPPED $item pending user approval"
}

goal_approve() { # <spec> <item id>...
  goal_resolve "$1"; shift
  [ $# -gt 0 ] || goal_die "goal approve needs one item id or more"
  goal_need_section
  goal_load_items
  local item
  for item in "$@"; do
    goal_find "$item" || goal_die "no checklist item $item in $GOAL_FILE"
    if [ "${GOAL_STATE[$GOAL_IDX]}" = "s" ] && [ -n "$(goal_skip_record "$item")" ]; then continue; fi
    goal_split "${GOAL_REST[$GOAL_IDX]}"
    [ "$GOAL_KIND" = "manual" ] || goal_die "item $item is not a valid skip and not a manual item, there is nothing to approve"
  done
  mkdir -p "$GOAL_DIR"
  for item in "$@"; do
    goal_is_approved "$item" || printf '%s\n' "$item" >> "$GOAL_DIR/$GOAL_ID.approved"
    echo "APPROVED $item"
  done
}

goal_reject() { # <spec> <item id>...
  goal_resolve "$1"; shift
  [ $# -gt 0 ] || goal_die "goal reject needs one item id or more"
  goal_need_section
  goal_load_items
  local item edits=""
  for item in "$@"; do
    goal_find "$item" || goal_die "no checklist item $item in $GOAL_FILE"
    edits="$edits${GOAL_LINE[$GOAL_IDX]}:o,"
  done
  for item in "$@"; do
    goal_drop_line "$GOAL_DIR/$GOAL_ID.approved" "$item"
    goal_drop_line "$GOAL_DIR/$GOAL_ID.skips" "$item"
  done
  goal_set_boxes "$edits"
  for item in "$@"; do echo "REJECTED $item"; done
}

# goal_main <subcommand> [args] — the entry point of `tricycle goal`.
goal_main() {
  local sub="${1:-}"
  [ $# -gt 0 ] && shift
  local args=() verify="" manual="" ground="" proof="" force=0 json=0 has_verify=0 has_manual=0 a v
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      --verify|--manual|--ground|--proof)
        [ $# -ge 2 ] || goal_die "$a needs a value"
        v="$2"; shift 2
        ;;
      --verify=*|--manual=*|--ground=*|--proof=*)
        v="${a#*=}"; a="${a%%=*}"; shift
        ;;
      --force) force=1; shift; continue ;;
      --json) json=1; shift; continue ;;
      -h|--help) goal_usage; exit 0 ;;
      -*) goal_die "unknown option $a" ;;
      *) args+=("$a"); shift; continue ;;
    esac
    case "$a" in
      --verify) verify="$v"; has_verify=1 ;;
      --manual) manual="$v"; has_manual=1 ;;
      --ground) ground="$v" ;;
      --proof) proof="$v" ;;
    esac
  done

  case "$sub" in
    freeze|start|check|add|skip|approve|reject)
      [ "${#args[@]}" -gt 0 ] || { goal_usage >&2; exit 3; }
      goal_load_config
      ;;
  esac

  case "$sub" in
    freeze) goal_freeze "${args[0]}" "$force" ;;
    start) goal_start "${args[0]}" ;;
    check) goal_check "${args[0]}" "$json" ;;
    add)
      [ $((has_verify + has_manual)) -eq 1 ] || goal_die "goal add needs exactly one of --verify \"<cmd>\" and --manual \"<text>\""
      if [ "$has_verify" = "1" ]; then
        goal_add "${args[0]}" "${args[1]:-}" run "$verify"
      else
        goal_add "${args[0]}" "${args[1]:-}" manual "$manual"
      fi
      ;;
    skip) goal_skip "${args[0]}" "${args[1]:-}" "$ground" "$proof" ;;
    approve) goal_approve "${args[@]}" ;;
    reject) goal_reject "${args[@]}" ;;
    clear) rm -f "$CWD/.trc/goal/active" ;;
    *) goal_usage >&2; exit 3 ;;
  esac
}
