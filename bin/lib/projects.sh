#!/usr/bin/env bash
# projects.sh — Project registry, `tricycle projects`, and `tricycle update --all`

# ─── Registry ────────────────────────────────────────────────────────────────
# The registry file holds one absolute physical project path per line.

REGISTRY_ADDED=0
REGISTRY_LIST=""

registry_file() {
  printf '%s' "${TRICYCLE_REGISTRY:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/tricycle/projects}"
}

# A path below a system temp directory. Such a project does not last.
registry_is_temp() { # <physical dir>
  local t
  case "$1" in
    /tmp/*|/private/tmp/*|/var/tmp/*|/private/var/tmp/*|/var/folders/*|/private/var/folders/*) return 0 ;;
  esac
  if [ -n "${TMPDIR:-}" ]; then
    t=$(cd "$TMPDIR" 2>/dev/null && pwd -P) || return 1
    case "$1" in "$t"/*) return 0 ;; esac
  fi
  return 1
}

# registry_add <dir> [force] — add the project to the registry. A failed write
# is ignored. Sets REGISTRY_ADDED to 1 when the entry is new.
# Nothing is written when TRICYCLE_NO_REGISTRY is 1. A project below a temp
# directory is written only with `force` or when TRICYCLE_REGISTRY is set.
registry_add() {
  REGISTRY_ADDED=0
  [ "${TRICYCLE_NO_REGISTRY:-}" = "1" ] && return 0
  local dir file
  dir=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  if [ -z "${TRICYCLE_REGISTRY:-}" ] && [ "${2:-}" != "force" ] && registry_is_temp "$dir"; then
    return 0
  fi
  file=$(registry_file)
  if [ -f "$file" ] && grep -qxF -- "$dir" "$file" 2>/dev/null; then
    return 0
  fi
  { mkdir -p "$(dirname "$file")" && printf '%s\n' "$dir" >> "$file"; } 2>/dev/null || return 0
  REGISTRY_ADDED=1
  return 0
}

# registry_prune — drop each entry whose directory or tricycle.config.yml is
# gone, and each duplicate. Sets REGISTRY_LIST to the entries that stay.
registry_prune() {
  REGISTRY_LIST=""
  local file dir changed=0
  file=$(registry_file)
  [ -f "$file" ] || return 0
  while IFS= read -r dir || [ -n "$dir" ]; do
    [ -n "$dir" ] || continue
    if [ -d "$dir" ] && [ -f "$dir/tricycle.config.yml" ]; then
      case $'\n'"$REGISTRY_LIST" in
        *$'\n'"$dir"$'\n'*) changed=1 ;;
        *) REGISTRY_LIST="$REGISTRY_LIST$dir"$'\n' ;;
      esac
    else
      changed=1
    fi
  done < "$file"
  if [ "$changed" -eq 1 ]; then
    { printf '%s' "$REGISTRY_LIST" > "$file.tmp.$$" && mv -f "$file.tmp.$$" "$file"; } 2>/dev/null \
      || rm -f "$file.tmp.$$" 2>/dev/null || true
  fi
  return 0
}

# ─── Project facts ───────────────────────────────────────────────────────────

project_display() { # <dir> — the path with $HOME shown as ~
  local home="${HOME:-}" phys
  [ -n "$home" ] || { printf '%s' "$1"; return 0; }
  phys=$(cd "$home" 2>/dev/null && pwd -P) || phys="$home"
  case "$1" in
    "$home"|"$phys") printf '~' ;;
    "$home"/*) printf '~/%s' "${1#"$home"/}" ;;
    "$phys"/*) printf '~/%s' "${1#"$phys"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

project_kind() { # <dir>
  if [ -f "$1/.git" ]; then echo "worktree"
  elif [ -e "$1/.git" ]; then echo "repo"
  else echo "no-git"
  fi
}

# The lock field `toolkit`, or nothing.
project_version() { # <dir>
  [ -f "$1/.tricycle.lock" ] || return 0
  awk '/"files"/ { exit }
       /^[[:space:]]*"toolkit"[[:space:]]*:/ { gsub(/.*: *"/, ""); gsub(/".*/, ""); print; exit }' "$1/.tricycle.lock"
}

# The toolkit's own repo. `tricycle dogfood` mirrors core/ there, so the
# counts of `update` say nothing.
project_is_toolkit() { # <dir>
  [ -d "$1/core/commands" ] && [ -f "$1/bin/tricycle" ]
}

# project_counts <dir> — prints "<behind>\t<local edits>". Runs in a subshell.
# The classifier of `update` gives both counts.
#   behind       the core copies and settings.json that an update writes or
#                removes. The assembled commands are not counted: only an
#                assembly tells if they change, and an assembly is slow.
#   local edits  every file that an update keeps.
# The commands are assembled only when the lock and the manifest prove nothing.
# A broken project gives a non-zero status and no output.
project_counts() {
  (
    set -e
    TRICYCLE_NO_REGISTRY=1
    DRY_RUN=0
    TAKE_ALL=0
    TAKE_PATHS=()
    cd "$1"
    CWD="$1"
    load_config
    load_lock
    manifest_load
    local stage plan gplan="" behind edits rel f unproven="" staged
    stage=$(mktemp -d "${TMPDIR:-/tmp}/tricycle-counts-XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    plan=$(set -e; update_plan)

    # The settings files: the generator is fast.
    mkdir -p "$stage/root"
    if ( set -e; SETTINGS_OUT_DIR="$stage/root"; settings_build ) >/dev/null 2>&1; then
      for rel in ".claude/settings.json" "${TRICYCLE_SETTINGS_SIDE_PATHS[@]}"; do
        if [ -f "$stage/root/$rel" ]; then
          gplan="$gplan$(plan_file "$stage/root/$rel" "$rel" "" quiet)"$'\n'
        fi
      done
    fi
    gplan=$(printf '%s' "$gplan" | sed 's/^QADD	\.claude\/settings\.json	/ADD	.claude\/settings.json	/; s/^QUPDATE	\.claude\/settings\.json	/UPDATE	.claude\/settings.json	/')

    # The assembled commands and the local overlay. Proof c assembles the
    # current blocks, and only when the lock and the manifest prove nothing.
    PRE_ASSEMBLE_DIR="$stage/pre"
    for rel in .claude/commands/trc.plan.md .claude/commands/trc.implement.md \
               .trc/local/commands/trc.plan.md .trc/local/commands/trc.implement.md; do
      if [ ! -e "$CWD/$rel" ] && [ ! -L "$CWD/$rel" ]; then continue; fi
      file_state "$rel"
      if [ "$FILE_STATE" = "local" ]; then unproven="$unproven$rel"$'\n'; fi
    done
    edits=$(printf '%s\n%s\n' "$plan" "$gplan" | grep -cE '^(KEEP|KEEP_GONE)	' || true)
    if [ -n "$unproven" ]; then
      if plan_changes_blocks "$plan"; then
        # The update changes blocks: the file can still be the new assembly.
        if ( set -e; update_stage "$stage" "$plan" ) >/dev/null 2>&1; then
          while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            case "$rel" in
              .claude/commands/*) staged="$stage/root/$rel" ;;
              *) staged="$stage/local-commands/${rel##*/}" ;;
            esac
            if [ -L "$CWD/$rel" ] || ! cmp -s "$staged" "$CWD/$rel"; then edits=$((edits + 1)); fi
          done <<< "$unproven"
        fi
      elif [ -e "$stage/pre/.ok" ]; then
        # No block changes: the assembly of the current blocks is the new one.
        edits=$((edits + $(printf '%s' "$unproven" | grep -c . || true)))
      fi
    fi
    behind=$(printf '%s\n%s\n' "$plan" "$gplan" | grep -cE '^(ADD|UPDATE|REMOVE)	' || true)
    printf '%s\t%s\n' "$behind" "$edits"
  ) 2>/dev/null
}

json_escape_str() {
  local v=${1//\\/\\\\}
  printf '%s' "${v//\"/\\\"}"
}

# ─── tricycle projects ───────────────────────────────────────────────────────

cmd_projects() {
  local sub="${POSITIONALS[1]:-list}"
  case "$sub" in
    list) projects_list ;;
    scan) projects_scan ${POSITIONALS[@]+"${POSITIONALS[@]:2}"} ;;
    forget) projects_forget "${POSITIONALS[2]:-}" ;;
    *)
      error "Unknown projects subcommand: $sub"
      echo "Usage: tricycle projects [list|scan [<dir>...]|forget <path>] [--json]" >&2
      exit 1
      ;;
  esac
}

projects_list() {
  registry_prune

  local dirs=() dir
  while IFS= read -r dir; do
    [ -n "$dir" ] && dirs+=("$dir")
  done <<< "$REGISTRY_LIST"

  if [ "${#dirs[@]}" -eq 0 ]; then
    if [ "$STATUS_JSON" -eq 1 ]; then
      echo "[]"
    else
      echo "No project is registered. Run \`tricycle projects scan\` to find projects."
    fi
    return 0
  fi

  local shown=() kinds=() versions=() behinds=() edits=()
  local counts w=7 d tmpd idx=0 running=0
  # The counts of each project come from a child process. Eight run at a time.
  tmpd=$(mktemp -d "${TMPDIR:-/tmp}/tricycle-projects-XXXXXX")
  for dir in "${dirs[@]}"; do
    if ! project_is_toolkit "$dir"; then
      ( project_counts "$dir" > "$tmpd/$idx.tmp" && mv "$tmpd/$idx.tmp" "$tmpd/$idx" ) 2>/dev/null &
      running=$((running + 1))
      if [ "$running" -ge 8 ]; then wait; running=0; fi
    fi
    idx=$((idx + 1))
  done
  wait

  idx=0
  for dir in "${dirs[@]}"; do
    d=$(project_display "$dir")
    [ "${#d}" -gt "$w" ] && w=${#d}
    shown+=("$d")
    kinds+=("$(project_kind "$dir")")
    versions+=("$(project_version "$dir")")
    counts=""
    if [ -s "$tmpd/$idx" ]; then counts=$(cat "$tmpd/$idx"); fi
    idx=$((idx + 1))
    if project_is_toolkit "$dir"; then
      behinds+=("-")
      edits+=("-")
    elif [ -n "$counts" ]; then
      behinds+=("${counts%%	*}")
      edits+=("${counts#*	}")
    else
      behinds+=("?")
      edits+=("?")
    fi
  done
  rm -rf "$tmpd"

  local i=0 n=${#dirs[@]}
  if [ "$STATUS_JSON" -eq 1 ]; then
    local v b e
    echo "["
    while [ "$i" -lt "$n" ]; do
      v="null"; [ -n "${versions[$i]}" ] && v="\"$(json_escape_str "${versions[$i]}")\""
      b="${behinds[$i]}"; case "$b" in "?"|"-") b="null" ;; esac
      e="${edits[$i]}"; case "$e" in "?"|"-") e="null" ;; esac
      printf '  {"path": "%s", "kind": "%s", "version": %s, "behind": %s, "local_edits": %s}' \
        "$(json_escape_str "${dirs[$i]}")" "${kinds[$i]}" "$v" "$b" "$e"
      i=$((i + 1))
      if [ "$i" -lt "$n" ]; then printf ',\n'; else printf '\n'; fi
    done
    echo "]"
    return 0
  fi

  echo ""
  echo "Toolkit version: ${VERSION:-unknown}"
  echo ""
  printf "%-${w}s  %-8s  %-9s  %-6s  %s\n" "PROJECT" "KIND" "VERSION" "BEHIND" "LOCAL EDITS"
  while [ "$i" -lt "$n" ]; do
    printf "%-${w}s  %-8s  %-9s  %-6s  %s\n" "${shown[$i]}" "${kinds[$i]}" \
      "${versions[$i]:-unknown}" "${behinds[$i]}" "${edits[$i]}"
    i=$((i + 1))
  done
  echo ""
}

# projects_scan [dir...] — register each project found to depth 4 below a dir.
# A directory inside a found project is not a project of its own.
projects_scan() {
  local roots=("$@") root dir seen inside found=0 projects=""
  [ "${#roots[@]}" -gt 0 ] || roots=("${HOME:-$CWD}")

  for root in "${roots[@]}"; do
    case "$root" in
      "~") root="${HOME:-}" ;;
      "~/"*) root="${HOME:-}/${root#"~/"}" ;;
    esac
    [[ "$root" == /* ]] || root="$CWD/$root"
    if [ ! -d "$root" ]; then
      error "Directory not found: $root"
      exit 1
    fi
    root=$(cd "$root" && pwd -P)
    projects=""
    # Sorted, so a project comes before the directories inside it.
    while IFS= read -r dir; do
      [ -n "$dir" ] || continue
      inside=0
      while IFS= read -r seen; do
        [ -n "$seen" ] || continue
        case "$dir" in "$seen"/*) inside=1; break ;; esac
      done <<< "$projects"
      [ "$inside" -eq 0 ] || continue
      projects="$projects$dir"$'\n'
      registry_add "$dir" force
      if [ "$REGISTRY_ADDED" -eq 1 ]; then
        echo "FOUND $dir"
        found=$((found + 1))
      fi
    done < <(
      find "$root" -mindepth 1 -maxdepth 5 \
        \( -type d \( -name node_modules -o -name .git -o -name Library -o -name .Trash -o -name '.?*' \) -prune \) \
        -o -type f -name tricycle.config.yml -print 2>/dev/null \
        | sed 's|/tricycle\.config\.yml$||' | LC_ALL=C sort -u
    )
  done

  registry_prune
  local total=0
  while IFS= read -r dir; do
    [ -n "$dir" ] && total=$((total + 1))
  done <<< "$REGISTRY_LIST"
  local fw="projects" tw="projects"
  [ "$found" -eq 1 ] && fw="project"
  [ "$total" -eq 1 ] && tw="project"
  echo "The scan found $found new $fw. The registry holds $total $tw."
}

projects_forget() { # <path>
  local p="$1" file phys
  if [ -z "$p" ]; then
    echo "Usage: tricycle projects forget <path>" >&2
    exit 1
  fi
  case "$p" in
    "~") p="${HOME:-}" ;;
    "~/"*) p="${HOME:-}/${p#"~/"}" ;;
  esac
  [[ "$p" == /* ]] || p="$CWD/$p"
  while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  if phys=$(cd "$p" 2>/dev/null && pwd -P); then p="$phys"; fi

  file=$(registry_file)
  if [ ! -f "$file" ] || ! grep -qxF -- "$p" "$file"; then
    error "Not registered: $p"
    exit 1
  fi
  awk -v p="$p" '$0 != p' "$file" > "$file.tmp.$$"
  mv -f "$file.tmp.$$" "$file"
  echo "FORGOT $p"
}

# ─── tricycle update --all ───────────────────────────────────────────────────

# Runs `tricycle -C <dir> update` for each registered project, each in a child
# process. Never commits, pushes or stashes.
cmd_update_all() {
  registry_prune

  local dirs=() dir
  while IFS= read -r dir; do
    [ -n "$dir" ] && dirs+=("$dir")
  done <<< "$REGISTRY_LIST"

  if [ "${#dirs[@]}" -eq 0 ]; then
    echo "No project is registered. Run \`tricycle projects scan\` to find projects."
    return 0
  fi

  local child_args=(update)
  [ "$DRY_RUN" -eq 1 ] && child_args+=(--dry-run)

  local shown=() olds=() news=() results=() kepts=()
  local d old new result nk out rc reason line failed=0 w=7
  for dir in "${dirs[@]}"; do
    d=$(project_display "$dir")
    [ "${#d}" -gt "$w" ] && w=${#d}
    old=$(project_version "$dir"); old="${old:-unknown}"
    new="$old"; nk=0; reason=""

    if project_is_toolkit "$dir"; then
      reason="toolkit repo, use dogfood"
    elif [ "$UPDATE_WORKTREES" -eq 0 ] && [ "$(project_kind "$dir")" = "worktree" ]; then
      reason="worktree"
    elif [ "$UPDATE_FORCE" -eq 0 ] && [ -n "$(git -C "$dir" status --porcelain -- .claude .trc 2>/dev/null || true)" ]; then
      reason="uncommitted changes in .claude or .trc"
    fi

    echo "== $d"
    if [ -n "$reason" ]; then
      result="skipped: $reason"
      echo "    $result"
    else
      set +e
      out=$("$TOOLKIT_ROOT/bin/tricycle" -C "$dir" "${child_args[@]}" 2>&1 < /dev/null)
      rc=$?
      set -e
      [ -n "$out" ] && printf '%s\n' "$out" | sed 's/^/    /'
      if [ "$rc" -ne 0 ]; then
        line=$(printf '%s\n' "$out" | grep -E '^(ERROR|Error):' | head -n 1 || true)
        [ -n "$line" ] || line=$(printf '%s\n' "$out" | sed '/^[[:space:]]*$/d' | tail -n 1)
        result="failed: ${line:-exit $rc}"
        failed=$((failed + 1))
      else
        line=$(printf '%s\n' "$out" | grep -E '[0-9]+ updated, [0-9]+ added, [0-9]+ adopted, [0-9]+ removed' | tail -n 1 || true)
        nk=$(printf '%s\n' "$line" | sed -n 's/.*, \([0-9][0-9]*\) kept.*/\1/p')
        nk="${nk:-0}"
        new=$(project_version "$dir"); new="${new:-unknown}"
        case "$line" in
          *"0 updated, 0 added, 0 adopted, 0 removed"*) result="current" ;;
          # A dry run writes no lock: show the version that the update gives.
          *) if [ "$DRY_RUN" -eq 1 ]; then result="would update"; new="${VERSION:-unknown}"; else result="updated"; fi ;;
        esac
      fi
    fi
    shown+=("$d"); olds+=("$old"); news+=("$new"); results+=("$result"); kepts+=("$nk")
  done

  local i=0 n=${#dirs[@]} rw=6
  while [ "$i" -lt "$n" ]; do
    [ "${#results[$i]}" -gt "$rw" ] && rw=${#results[$i]}
    i=$((i + 1))
  done
  echo ""
  printf "%-${w}s  %-9s  %-9s  %-${rw}s  %s\n" "PROJECT" "OLD" "NEW" "RESULT" "KEPT"
  i=0
  while [ "$i" -lt "$n" ]; do
    printf "%-${w}s  %-9s  %-9s  %-${rw}s  %s\n" "${shown[$i]}" "${olds[$i]}" "${news[$i]}" "${results[$i]}" "${kepts[$i]}"
    i=$((i + 1))
  done
  echo ""

  [ "$failed" -eq 0 ] || exit 1
  return 0
}
