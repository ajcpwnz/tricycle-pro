#!/usr/bin/env bash
set -euo pipefail
# install.sh — Bootstrapper for one-off execution and system installation
# Usage:
#   One-off:  curl -sL https://github.com/ajcpwnz/tricycle-pro/raw/main/install.sh | bash -s init --preset single-app
#   Install:  curl -sL https://github.com/ajcpwnz/tricycle-pro/raw/main/install.sh | bash -s -- --install [target-path]
#
# Install over an existing target replaces the whole tree: the tarball is
# unpacked beside the target, validated, then swapped in. Files that the
# tarball does not hold do not survive. A target that is a git checkout, or
# a non-empty directory that is not a Tricycle Pro install, is refused.
#
# Environment:
#   TRICYCLE_REPO     Tarball URL (default: the main branch on GitHub).
#   TRICYCLE_BIN_DIR  Directory for the `tricycle` symlink. Default:
#                     /usr/local/bin when writable, otherwise ~/.local/bin.

TARBALL_URL="${TRICYCLE_REPO:-https://github.com/ajcpwnz/tricycle-pro/archive/main.tar.gz}"
DEFAULT_INSTALL_PATH="$HOME/.tricycle-pro"

error() { echo "Error: $*" >&2; exit 1; }

command -v curl >/dev/null 2>&1 || error "curl is required but not installed."
command -v tar >/dev/null 2>&1 || error "tar is required but not installed."

fetch_tarball() {
  local dest="$1"
  curl -sL "$TARBALL_URL" | tar xz -C "$dest" --strip-components=1
}

detect_shell_rc() {
  local shell_name
  shell_name=$(basename "${SHELL:-/bin/bash}")
  case "$shell_name" in
    zsh)  echo "$HOME/.zshrc" ;;
    bash)
      # Prefer .bashrc, fall back to .bash_profile (macOS default)
      if [ -f "$HOME/.bashrc" ]; then
        echo "$HOME/.bashrc"
      else
        echo "$HOME/.bash_profile"
      fi
      ;;
    fish) echo "$HOME/.config/fish/config.fish" ;;
    *)    echo "$HOME/.profile" ;;
  esac
}

add_to_path() {
  local bin_dir="$1"
  local rc_file
  rc_file=$(detect_shell_rc)
  local export_line="export PATH=\"$bin_dir:\$PATH\""
  # fish does not read the bash export syntax.
  case "$rc_file" in
    */config.fish) export_line="fish_add_path \"$bin_dir\"" ;;
  esac

  # Already on PATH — nothing to do
  case ":$PATH:" in
    *":$bin_dir:"*) return 0 ;;
  esac

  # Already in rc file — just source it
  if [ -f "$rc_file" ] && grep -qF "$bin_dir" "$rc_file"; then
    export PATH="$bin_dir:$PATH"
    return 0
  fi

  # Append to rc file
  mkdir -p "$(dirname "$rc_file")"
  printf '\n# Tricycle Pro\n%s\n' "$export_line" >> "$rc_file"
  export PATH="$bin_dir:$PATH"
  echo "Added $bin_dir to PATH in $rc_file"
}

if [ "${1:-}" = "--install" ]; then
  # ─── Install mode ────────────────────────────────────────────────────────
  TARGET="${2:-$DEFAULT_INSTALL_PATH}"

  [ "$TARGET" != "/" ] && TARGET="${TARGET%/}"
  [ -n "$TARGET" ] || error "The install target is empty."

  if [ -e "$TARGET/.git" ]; then
    error "$TARGET is a git checkout. Use \"git pull\" there instead."
  fi
  if [ -e "$TARGET" ] && [ ! -d "$TARGET" ]; then
    error "$TARGET exists and is not a directory."
  fi
  # The swap deletes the old tree, so it must be an install of this tool.
  if [ -d "$TARGET" ] && [ ! -f "$TARGET/bin/tricycle" ] && [ -n "$(ls -A "$TARGET")" ]; then
    error "$TARGET is not empty and is not a Tricycle Pro install. Nothing changed."
  fi

  echo "Installing Tricycle Pro to $TARGET..."
  mkdir -p "$(dirname "$TARGET")"

  # Unpack beside the target (same filesystem, so each mv is a rename),
  # validate the new tree, then swap. The old tree stays untouched until
  # the new tree is known to be good.
  NEW_TREE="$TARGET.new.$$"
  OLD_TREE="$TARGET.old.$$"
  TARBALL=$(mktemp)
  install_fail() {
    rm -rf "$NEW_TREE"
    rm -f "$TARBALL"
    error "$*"
  }

  curl -fsSL "$TARBALL_URL" -o "$TARBALL" || install_fail "Could not download $TARBALL_URL"
  rm -rf "$NEW_TREE"
  mkdir "$NEW_TREE" || install_fail "Could not create $NEW_TREE."
  tar xzf "$TARBALL" -C "$NEW_TREE" --strip-components=1 2>/dev/null \
    || install_fail "Could not unpack the tarball. Nothing changed."
  rm -f "$TARBALL"

  [ -f "$NEW_TREE/bin/tricycle" ] \
    || install_fail "The tarball has no bin/tricycle. Nothing changed."
  [ -n "$(tr -d '[:space:]' < "$NEW_TREE/VERSION" 2>/dev/null || true)" ] \
    || install_fail "The tarball has no VERSION. Nothing changed."
  bash -n "$NEW_TREE/bin/tricycle" 2>/dev/null \
    || install_fail "bin/tricycle in the tarball has a syntax error. Nothing changed."
  chmod +x "$NEW_TREE/bin/tricycle"

  if [ -d "$TARGET" ]; then
    mv "$TARGET" "$OLD_TREE" || install_fail "Could not move $TARGET aside. Nothing changed."
    if ! mv "$NEW_TREE" "$TARGET"; then
      mv "$OLD_TREE" "$TARGET" || echo "Error: the old tree is at $OLD_TREE. Move it back to $TARGET." >&2
      install_fail "Could not put the new tree in place. The old tree is restored."
    fi
    rm -rf "$OLD_TREE"
  else
    mv "$NEW_TREE" "$TARGET" || install_fail "Could not create $TARGET."
  fi

  # Try to symlink to a dir already on PATH, otherwise add to PATH via shell rc
  if [ -n "${TRICYCLE_BIN_DIR:-}" ]; then
    mkdir -p "$TRICYCLE_BIN_DIR"
    ln -sf "$TARGET/bin/tricycle" "$TRICYCLE_BIN_DIR/tricycle"
    echo "Symlinked to $TRICYCLE_BIN_DIR/tricycle"
    add_to_path "$TRICYCLE_BIN_DIR"
  elif [ -w /usr/local/bin ]; then
    ln -sf "$TARGET/bin/tricycle" /usr/local/bin/tricycle
    echo "Symlinked to /usr/local/bin/tricycle"
  elif [ -d "$HOME/.local/bin" ]; then
    ln -sf "$TARGET/bin/tricycle" "$HOME/.local/bin/tricycle"
    echo "Symlinked to $HOME/.local/bin/tricycle"
    add_to_path "$HOME/.local/bin"
  else
    mkdir -p "$HOME/.local/bin"
    ln -sf "$TARGET/bin/tricycle" "$HOME/.local/bin/tricycle"
    echo "Symlinked to $HOME/.local/bin/tricycle"
    add_to_path "$HOME/.local/bin"
  fi

  installed_version="unknown"
  [ -f "$TARGET/VERSION" ] && installed_version=$(cat "$TARGET/VERSION" | tr -d '[:space:]')

  echo ""
  echo "Tricycle Pro v${installed_version} installed. Run: tricycle --help"
else
  # ─── One-off mode ──────────────────────────────────────────────────────
  TMPDIR=$(mktemp -d)
  trap 'rm -rf "$TMPDIR"' EXIT

  echo "Fetching Tricycle Pro..." >&2
  fetch_tarball "$TMPDIR"

  chmod +x "$TMPDIR/bin/tricycle"
  "$TMPDIR/bin/tricycle" "$@"
fi
