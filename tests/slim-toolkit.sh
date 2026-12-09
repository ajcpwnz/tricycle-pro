#!/usr/bin/env bash
# Sourced by tests. make_slim_toolkit <dir> copies the CLI of this repo with a
# small core: the real commands, hooks, templates and scripts, two small blocks
# and one skill. An update from it is fast, because the assembler reads few
# blocks. Needs ROOT, the root of this repo.
make_slim_toolkit() {
  local kit="$1"
  mkdir -p "$kit/bin" "$kit/core/blocks/plan" "$kit/core/blocks/implement" "$kit/core/skills" "$kit/presets"
  cp "$ROOT/bin/tricycle" "$kit/bin/tricycle"
  cp -R "$ROOT/bin/lib" "$kit/bin/lib"
  cp "$ROOT/bin/manifest.sums" "$kit/bin/manifest.sums"
  cp "$ROOT/VERSION" "$kit/VERSION"
  cp -R "$ROOT/core/commands" "$ROOT/core/hooks" "$ROOT/core/templates" "$ROOT/core/scripts" "$kit/core/"
  cp -R "$ROOT/core/skills/tdd" "$kit/core/skills/tdd"
  cp -R "$ROOT/presets/single-app" "$kit/presets/single-app"
  local step
  for step in plan implement; do
    printf -- '---\nname: slim-%s\nstep: %s\ndescription: Slim block\nrequired: true\ndefault_enabled: true\norder: 10\n---\n\n## Slim %s\n\nBody of the %s block.\n' \
      "$step" "$step" "$step" "$step" > "$kit/core/blocks/$step/slim-$step.md"
  done
}
