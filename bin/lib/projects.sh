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

# project_counts <dir> — prints "<behind>\t<local edits>". Runs in a subshell.
# A broken project gives a non-zero status and no output.
project_counts() {
  (
    set -e
    TRICYCLE_NO_REGISTRY=1
    cd "$1"
    CWD="$1"
    load_config
    load_lock
    local scan plan behind edits
    scan=$(set -e; lock_scan)
    lock_apply_scan "$scan"
    plan=$(set -e; update_plan)
    # A lock with no toolkit field is from an older version. Its checksums for
    # the generated files are not of the generated content, so they say nothing.
    if [ -z "$LOCK_TOOLKIT" ]; then
      local g
      for g in "${TRICYCLE_GENERATED_PATHS[@]}"; do
        scan=$(printf '%s\n' "$scan" | grep -vxF "EDIT	$g" || true)
      done
    fi
    edits=$(printf '%s\n' "$scan" | grep -c '^EDIT' || true)
    behind=$(printf '%s\n' "$plan" | grep -cE '^(ADD|UPDATE|OVERWRITE|REMOVE|REMOVE_EDIT)	' || true)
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
  local counts rc w=7 d
  for dir in "${dirs[@]}"; do
    d=$(project_display "$dir")
    [ "${#d}" -gt "$w" ] && w=${#d}
    shown+=("$d")
    kinds+=("$(project_kind "$dir")")
    versions+=("$(project_version "$dir")")
    set +e
    counts=$(project_counts "$dir")
    rc=$?
    set -e
    if [ "$rc" -eq 0 ] && [ -n "$counts" ]; then
      behinds+=("${counts%%	*}")
      edits+=("${counts#*	}")
    else
      behinds+=("?")
      edits+=("?")
    fi
  done

  local i=0 n=${#dirs[@]}
  if [ "$STATUS_JSON" -eq 1 ]; then
    local v b e
    echo "["
    while [ "$i" -lt "$n" ]; do
      v="null"; [ -n "${versions[$i]}" ] && v="\"$(json_escape_str "${versions[$i]}")\""
      b="${behinds[$i]}"; [ "$b" = "?" ] && b="null"
      e="${edits[$i]}"; [ "$e" = "?" ] && e="null"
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

  local shown=() olds=() news=() results=() backups=()
  local d old new result nb out rc reason line failed=0 w=7
  for dir in "${dirs[@]}"; do
    d=$(project_display "$dir")
    [ "${#d}" -gt "$w" ] && w=${#d}
    old=$(project_version "$dir"); old="${old:-unknown}"
    new="$old"; nb=0; reason=""

    if [ -d "$dir/core/commands" ] && [ -f "$dir/bin/tricycle" ]; then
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
        nb=$(printf '%s\n' "$line" | sed -n 's/.*, \([0-9][0-9]*\) backed up.*/\1/p')
        nb="${nb:-0}"
        case "$line" in
          *"0 updated, 0 added, 0 adopted, 0 removed"*) result="current" ;;
          *) if [ "$DRY_RUN" -eq 1 ]; then result="would update"; else result="updated"; fi ;;
        esac
        new=$(project_version "$dir"); new="${new:-unknown}"
      fi
    fi
    shown+=("$d"); olds+=("$old"); news+=("$new"); results+=("$result"); backups+=("$nb")
  done

  local i=0 n=${#dirs[@]} rw=6
  while [ "$i" -lt "$n" ]; do
    [ "${#results[$i]}" -gt "$rw" ] && rw=${#results[$i]}
    i=$((i + 1))
  done
  echo ""
  printf "%-${w}s  %-9s  %-9s  %-${rw}s  %s\n" "PROJECT" "OLD" "NEW" "RESULT" "BACKUPS"
  i=0
  while [ "$i" -lt "$n" ]; do
    printf "%-${w}s  %-9s  %-9s  %-${rw}s  %s\n" "${shown[$i]}" "${olds[$i]}" "${news[$i]}" "${results[$i]}" "${backups[$i]}"
    i=$((i + 1))
  done
  echo ""

  [ "$failed" -eq 0 ] || exit 1
  return 0
}
