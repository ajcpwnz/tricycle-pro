# Tricycle Pro – Charted Specs

AI-driven, spec-first development workflow toolkit for [Claude Code](https://docs.anthropic.com/en/docs/claude-code).

Tricycle Pro gives Claude Code two commands. `/trc.plan` writes or revalidates one compact spec. `/trc.implement` starts only after an independent validator passes that spec, then works its checklist to the end.

## What It Does

trc is opt-in. A developer who never runs a trc command still works with the project's rules, because `CLAUDE.md` and the constitution load in every Claude Code session. The commands add the strict process on top.

```
/trc.plan <request | ticket | spec>   →   spec (analysis, proposed solution, checklist), validated
/trc.implement <spec>                 →   validation gate → work the checklist → lint/test → ship
```

## Quick Start

```bash
# Install
curl -fsSL https://raw.githubusercontent.com/ajcpwnz/tricycle-pro/main/install.sh | bash -s -- --install

# Initialize a project
tricycle init
tricycle init --preset monorepo-turborepo
```

After init, open Claude Code and run:

```
/trc.plan Add user authentication with OAuth2
/trc.implement add-user-authentication
```

## Workflow Overview

| Command | Input | What it does |
|---------|-------|--------------|
| `/trc.plan` | A request, a ticket id or URL, or a spec file | New work: enters plan mode (unless trivial), researches the code and the rules, writes the spec, validates it, stores it. An existing spec or a filled ticket is revalidated and fixed, never rewritten. |
| `/trc.implement` | A spec id, ticket, or spec file | Validates the spec and stops on failure. Then works in a worktree (if configured), works the checklist item by item with proof, runs lint and tests, bumps the version and ships. |
| `/trc.audit` | File scope + criteria | `docs/audits/audit-*.md` report |
| `/trc.constitution` | Principles | Project constitution |

### The spec

One file (`core/templates/spec-template.md`). The spec says what to build and why, not each edit:

- **Analysis:** the problem, current behavior with `path:line` references, constraints, out of scope.
- **Proposed Solution:** the approach, decisions with the alternatives they beat, risks.
- **Checklist:** one line per outcome, each with an id `C<n>` and its proof. Outcomes, not edit instructions. See [Goal gate](#goal-gate).
- **Implementer Notes:** handoffs from the validator, for the implementer to resolve.

A checklist item has an id and a proof. The box is `[ ]` (open), `[x]` (done) or `[-]` (skipped):

```
- [ ] C1 <outcome> — verify: `<shell command>`
- [ ] C2 <outcome> — verify(manual): <observed behavior>
```

A runnable proof in backticks is the default. A manual proof (`verify(manual):`) needs the user's approval.

Where it lives is set by `spec.store`:

```yaml
spec:
  store: repo        # repo: <spec.dir>/<id>.md, committed with the work
                     # linear: the ticket description is the spec
                     # obsidian: the note <spec.dir>/<id>.md in an Obsidian vault
  dir: docs/specs
```

**Obsidian store:** with `spec.store: obsidian`, `spec.dir` is a folder relative to the vault root. The commands read, write and patch the note through the MCP server named `obsidian`. If that server is not connected, the commands stop. They do not fall back to a repo file.

`tricycle generate mcp` adds that server with `@bitbonsai/mcpvault`. This server needs Node.js v22.12.0 or later. Set `OBSIDIAN_VAULT_PATH` to the vault path, then restart Claude Code. To use a different server, define `mcp.custom.obsidian`. It replaces the default.

`tricycle generate mcp` asks the four layout questions once, when `spec.obsidian` is missing. It reads the answers from the terminal and writes them to `tricycle.config.yml`. When `spec.obsidian` exists, it asks nothing. The commands never ask setup questions.

| Question | Key | Options (default first) |
|----------|-----|-------------------------|
| Vault folder for specs, relative to the vault root | `spec.dir` | Free text. The default is the current `spec.dir`, or `Specs`. |
| Note name | `spec.obsidian.note_name` | `id` (`<id>.md`), `id-title` (`<id> <title>.md`) |
| Frontmatter | `spec.obsidian.frontmatter` | `none`, `properties` (`status`, `source`, `tags: [spec]`) |
| Done specs | `spec.obsidian.done` | `stay`, `move` (to `<spec.dir>/done` after merge) |

With no terminal input, the CLI writes the defaults and prints them. A missing `spec.obsidian` key takes its default.

```yaml
spec:
  store: obsidian
  dir: Specs
  obsidian:
    note_name: id        # id | id-title
    frontmatter: none    # none | properties
    done: stay           # stay | move
```

### Goal gate

The implementer cannot tick its own boxes. `tricycle goal check <id>` runs each proof again and writes the boxes itself.

- **Baseline:** `/trc.plan` runs `tricycle goal freeze <id>`. The check fails if a baseline item is missing or its text changed.
- **Arm `/goal`:** with `goal.enabled: true`, `/trc.implement` stops after its prerequisites and prints a `/goal ...` line. Submit that line: Claude Code lets only the user start `/goal`.
- **Skips:** the only grounds are `gone` (the target no longer exists) and `covered-by:<item>` (the proof of another item covers it). Each skip needs a proof that exits 0, and the user's approval. A manual proof also waits for the user.
- **Verifier:** the `trc-goal-verifier` agent reads the spec and the diff before the last check. Each finding becomes a new item.
- **Push:** the `guard-goal-push.sh` hook blocks `git push` and `gh pr create` while the check of the active goal does not exit 0.
- **Limits:** `spec.store: linear` is not supported (exit 3). The baseline file is on disk: a changed baseline shows as a different `base=` hash.

### Validation

The `trc-spec-validator` agent (installed to `.claude/agents/`) reads the spec and the code with no context from the session that wrote it, and returns PASS or FAIL. The writer and the validator use one rubric, `core/templates/spec-rubric.md` (installed to `.trc/templates/`). Each finding is a `blocker` or a `handoff`:

- **Blocker:** building the spec as written breaks the app or the feature. Examples: the design rests on code that does not exist, a copy that would break stays unchanged, a project rule is broken, a question only the user can answer is open.
- **Handoff:** everything else, such as an off `path:line`, an implementation choice or a weak proof. The implementer resolves it during the work.

`/trc.plan` fixes each blocker, asks the user what only the user can settle, and runs the validator again to test the fix (three rounds at most). On PASS it copies the handoffs into the `## Implementer Notes` section of the spec and sets `Status: validated @ <sha>`. `/trc.implement` resolves each implementer note as part of the work. It runs the validator only when a file that the spec cites changed after that commit, and on FAIL it stops and points to `/trc.plan`.

### Writing style (optional)

Two plugins set the register, and trc wires them in only when they are installed:

| Where | Style | Plugin | How trc applies it |
|-------|-------|--------|--------------------|
| Chat | `ultracave` (terse fragments, payload only) | [caveman](https://github.com/JuliusBrussee/caveman) | `style.chat` writes `.caveman.json`. The plugin injects its rules at session start, after compaction, on every turn and into every subagent. |
| Persisted prose: docs, specs, commits, PR bodies, tickets | Short ASD-STE100 (the `ste-short` skill) | [asd-ste100](https://github.com/danyuchn/asd-ste100-skill) | `style.artifacts: ste-short` injects the skill at session start, so the first draft follows the rules. It also registers `style-gate.sh`, which lints the added prose with the plugin's linter. The gate never blocks: it names the flagged sentences, and the agent fixes each one with a small edit. Commit messages follow the skill but are not gated. |

Without a plugin, its part does nothing: `.caveman.json` is inert and `style-gate.sh` exits 0. A chat style is advice to the model. The artifact gate is a check that runs on every write.

### Models and workers

`/trc.implement` hands self-contained checklist items and long test runs to worker subagents. The workers report back the diff summary and the evidence, so the main context stays slim. It re-runs every worker's proof itself. Only `tricycle goal check` marks an item done.

```yaml
models:              # Claude Code aliases: fable, opus, sonnet, haiku
  plan: fable        # /trc.plan (default fable)
  implement: opus    # /trc.implement (default opus)
  workers: opus      # implement's worker subagents (default opus)
  validator: opus    # trc-spec-validator and trc-goal-verifier (default opus)
```

### Orchestrators

Both run `/trc.plan` then `/trc.implement` for each ticket, unattended. A spec that passes the validator counts as approved. A worker stops only for input that only the user holds.

Two commands run the workflow across multiple tickets instead of one:

| Command | Shape | Execution | Push policy |
|---------|-------|-----------|-------------|
| `/trc.chain TRI-100..TRI-105` | Flat range/list of 2–8 tickets | Up to `chain.max_parallel` (default 2) workers at a time. A ticket that another ticket in the run blocks starts after its blocker | Approval per ticket |
| `/trc.band TRI-200` | One parent issue broken into sub-issues | Parallel step-controlled workers in dependency waves | One approval for the whole epic |

`/trc.band` takes a parent Linear issue and fetches its sub-issues. It writes a codebase recon into `specs/.band-runs/<run-id>/recon.md`: a high-level epic spec from `recon-template.md`. The recon holds a dependency roadmap: waves of parallel-safe sub-issues, a complexity rating, and a worker model for each sub-issue.

After the user approves the recon, the band starts background worker agents, up to `band.max_parallel` (default 3). Each worker runs in its own git worktree and runs plan, then implement, **one step at a time**. Every step reports back. The orchestrator reviews the step and issues the next one, with any concerns folded in.

Workers never pause. A real ambiguity comes back as a structured `blocked` report, the whole band pauses, and the band asks the user. Completed branches merge locally into an integration branch (`band/<PARENT-ID>`) in roadmap order, with a rebase on conflict (2 rounds at most). Nothing is pushed until the epic is done and fully verified. Then there is one approval gate, one push and one epic PR.

### Audit

`/trc.audit` evaluates scoped files against the project constitution, a custom prompt, or common-sense best practices.

```bash
/trc.audit src/                          # audit src/ against constitution
/trc.audit --feature TRI-42             # audit files changed in a feature branch
/trc.audit --prompt "check for XSS"     # custom criteria
```

Reports are saved to `docs/audits/audit-YYYY-MM-DD-<summary>.md`. Configured output skills (e.g., `linear-audit`) can route findings to external systems like Linear.

## Blocks

Each command is assembled from **blocks**: markdown files with YAML frontmatter whose bodies are prompt text. `tricycle assemble` (also run by `tricycle update`) writes `.claude/commands/trc.plan.md` and `trc.implement.md` from them.

### Block Inventory

**Plan:**

| Block | Order | Required | Description |
|-------|-------|----------|-------------|
| `resolve-input` | 10 | yes | New work, or an existing spec to revalidate |
| `plan-mode` | 15 | no | Enter Claude Code plan mode unless the work is trivial |
| `graphify-context` | 25 | no | Graphify briefing (runtime gate) |
| `research` | 30 | yes | Ground the spec in the code and the rules |
| `write-spec` | 40 | yes | Fill the spec template |
| `validate` | 50 | yes | Fix blockers and revalidate, hand the rest to the implementer |
| `store-spec` | 60 | yes | Write to the repo, the tracker or the Obsidian vault. Freeze the goal baseline |

**Implement:**

| Block | Order | Required | Description |
|-------|-------|----------|-------------|
| `load-spec` | 10 | yes | Load the spec named by the input |
| `validate-gate` | 15 | yes | Refuse to start on a failing spec |
| `goal` | 22 | yes | Start the goal gate. With `goal.enabled`, hand the user the `/goal` line |
| `graphify-context` | 25 | no | Graphify briefing (runtime gate) |
| `execute` | 30 | yes | Work the checklist, proving each item |
| `test` | 40 | yes | Configured lint and test until green |
| `version-bump` | 60 | no | Bump VERSION |
| `push-deploy` | 65 | no | Push, PR, merge |

### Optional Blocks

| Block | Step | Order | Enabled by |
|-------|------|-------|------------|
| `catholic` | plan | 1 | `workflow.blocks.plan.enable` |
| `worktree-setup` | implement | 20 | `worktree.enabled: true` |
| `test-local-stack` | implement | 45 | `workflow.blocks.implement.enable` |
| `qa-testing` | implement | 55 | `qa.enabled: true` |
| `worktree-cleanup` | implement | 70 | `worktree.enabled: true` |

### Customizing Blocks

```yaml
# tricycle.config.yml
workflow:
  blocks:
    plan:
      disable:
        - plan-mode             # required blocks cannot be disabled
    implement:
      enable:
        - test-local-stack
      custom:
        - .trc/blocks/custom/security-review.md  # your own block
```

After changing config, run `tricycle assemble` to regenerate the command files.

### Creating Your Own Blocks

Blocks are markdown files with YAML frontmatter. The body is a prompt — instructions that the AI agent follows during that workflow step.

**1. Create the file:**

```bash
# Project-local custom block
mkdir -p .trc/blocks/custom
cat > .trc/blocks/custom/security-review.md << 'EOF'
---
name: security-review
step: implement
description: Run security review before push
required: false
default_enabled: false
order: 55
---

## Security Review

Before marking implementation complete, review all changes for:

1. **Input validation**: Check all user inputs are sanitized
2. **Auth boundaries**: Verify no endpoints are accidentally public
3. **Secrets**: Confirm no credentials are hardcoded or committed

If any issue is found, fix it before proceeding.
EOF
```

**2. Enable it in config:**

```yaml
# tricycle.config.yml
workflow:
  blocks:
    implement:
      custom:
        - .trc/blocks/custom/security-review.md
```

**3. Reassemble:**

```bash
tricycle assemble
```

Your block is now part of the implement command, at order 55: after `test` (40) and before `version-bump` (60).

### Block Authoring Guide

**Frontmatter fields:**

| Field | Required | Description |
|-------|----------|-------------|
| `name` | yes | Unique identifier (kebab-case) |
| `step` | yes | Which command: `plan` or `implement` |
| `description` | yes | One-line summary |
| `required` | yes | `true` blocks cannot be disabled |
| `default_enabled` | yes | `true` = active without config, `false` = opt-in |
| `order` | yes | Execution order within the step (lower = earlier) |

**Writing the body:**

- Write in imperative voice ("Read the config", "Check for conflicts")
- Use numbered steps for sequential actions
- Use `**STOP**` for gates where the agent must wait
- Reference config values by their `tricycle.config.yml` path (e.g., `push.pr_target`)
- The agent sees the assembled markdown — it has no runtime, no variables, no templating. Everything is a prompt instruction.

**Order spacing convention:**

| Range | Purpose |
|-------|---------|
| 10-20 | Validation and prerequisites |
| 30-40 | Setup and preparation |
| 45-55 | Core execution |
| 60-70 | Post-execution (version bump, push, cleanup) |

Leave gaps between your blocks so others can slot in between.

### Contributing Blocks

Built a block that others might find useful? We accept contributions to `core/blocks/optional/`:

1. Place the block in `core/blocks/optional/{step}/your-block.md`
2. Set `default_enabled: false` (opt-in only)
3. Add a row to the Optional Blocks table in this README
4. Add test coverage in `tests/test-assemble-commands.sh`: the block appears, in order, when enabled
5. Open a PR

Blocks in `core/blocks/optional/` ship with the toolkit but are inactive unless enabled in config. This keeps the default workflow lean while making community blocks discoverable.

### Catholic Block & Skill

Tricycle Pro ships an optional **catholic** block and skill. They add reverent Christian wording to non-code artifacts: blessings, gratitude, and references to divine guidance.

**What it does**:
- The **catholic skill** (`/catholic`) guides Claude to use reverent language in specs and READMEs.
- The **catholic block** opens the plan command with a prayer for the feature's success and closes it with a blessing.
- Source code, tests and config files are never affected.

**Enable it**:

```yaml
# tricycle.config.yml
workflow:
  blocks:
    plan:
      enable:
        - catholic
```

Then run `tricycle assemble` to rebuild the commands. To turn it off, remove `catholic` from the list and run `tricycle assemble` again.

## Skills

Skills are prompt modules in `.claude/skills/`. Claude Code reads each skill's description and invokes the skill when the work fits it. `skills.disable` in `tricycle.config.yml` keeps a core skill from being installed.

| Skill | Description |
|-------|-------------|
| `catholic` | Reverent, faith-inspired verbiage for non-code artifacts |
| `code-reviewer` | Structured PR review: correctness, security, performance, maintainability |
| `debugging` | Reproduce-isolate-trace-fix-verify debugging workflow |
| `document-writer` | Generate DOCX, PDF, PPTX, and other formatted documents |
| `linear-audit` | Route audit findings to Linear as issues (`/trc.audit --linear`) |
| `ste-short` | Short ASD-STE100 rules for persisted prose |
| `tdd` | Red-Green-Refactor test-driven development workflow |

## SessionStart Hook

The SessionStart hook adds context at the start of every session. It adds the project constitution and the files in `context.session_start.files`. With `style.artifacts: ste-short`, it also adds the `ste-short` skill. Each of these three settings installs the hook alone.

```yaml
# tricycle.config.yml
context:
  session_start:
    constitution: true              # inject constitution (default: true)
    files:                          # additional files to inject
      - docs/architecture.md
      - .trc/memory/decisions.md
```

Run `tricycle generate settings` to wire up the hook. It writes `.claude/hooks/.session-context.conf` and registers the hook in `.claude/settings.json`. Files that don't exist or contain only placeholder content are silently skipped.

## CLI Commands

```bash
tricycle init [--preset <name>]     # Initialize project
tricycle add <module>               # Add module (worktree, qa, ci-watch, mcp, memory)
tricycle assemble [--dry-run]       # Assemble commands from blocks
tricycle generate <target>          # Generate files (claude-md, settings, mcp, gitignore)
                                    # mcp also asks the Obsidian layout questions once
tricycle skills list                # List installed skills and their status
tricycle status [<spec id>] [--json]  # Spec status and checklist progress
tricycle goal freeze <id>           # Give ids to the checklist items, write .trc/goal/<id>.baseline
tricycle goal start <id>            # Mark the spec as the active goal, print the /goal line
tricycle goal check <id> [--json]   # Run each proof again, write the boxes, print the verdict
tricycle goal add <id> "<outcome>" --verify "<cmd>" | --manual "<text>"   # Append an item
tricycle goal skip <id> <item> --ground gone|covered-by:<item> --proof "<cmd>"   # Skip a moot item
tricycle goal approve|reject <id> <item>...   # Record the user's decision on a skip or a manual proof
tricycle goal clear                 # Remove the active-goal mark
tricycle update [--dry-run]         # Update the files that trc wrote, keep each local edit
tricycle update --take <path>...    # Replace a kept local file with the new version, save the old file first
tricycle update --take-all          # Replace every kept local file of this project
tricycle update --all [--dry-run] [--worktrees] [--force]   # Update each registered project
tricycle projects [--json]          # List each registered project with its toolkit version
tricycle projects scan [<dir>...]   # Register the projects below <dir> (default: the home directory)
tricycle projects forget <path>     # Remove one project from the registry
tricycle -C <dir> <command>         # Run the command as if started in <dir>
tricycle dogfood [--yes]            # Mirror core/ into this repo, remove dropped copies (tricycle-pro only)
tricycle update-self                # Replace the CLI with the newest version
tricycle update-self --check        # Compare the installed and the newest version, change nothing
tricycle validate                   # Validate configuration
tricycle graphify <sub>             # Manage optional graphify integration
```

The last line of `tricycle goal check` is the verdict:

| Last line | Exit | Meaning |
|-----------|------|---------|
| `GOAL MET <id> base=<hash> head=<sha>` | 0 | Each item is done. |
| `GOAL MET, <n> PENDING USER <id> ...` | 2 | Skips or manual proofs wait for the user. |
| `GOAL NOT MET <id> ... open=<n>` | 1 | An item is open, or a baseline item is missing or changed. |

## Upgrade and Uninstall

The installer puts the toolkit in `~/.tricycle-pro` and a `tricycle` symlink on your `PATH`.

**Upgrade the CLI:**

```bash
tricycle update-self --check   # compare versions
tricycle update-self           # replace the toolkit
tricycle projects              # see which projects are behind
```

- `update-self` replaces the whole toolkit directory. It keeps no file from the old version.
- It checks the new version before the swap. A broken download leaves the old version in place.
- It refuses a lower version. Use `--force` to install it.
- `--force` also installs the same version again. On macOS, use it once after an upgrade from 1.2.0 or older, to remove old files.
- On Linux, do not use `update-self` in version 1.2.0 or older. It puts the new code in `bin/bin`, and the old code stays active. Run the install command again. It replaces the whole toolkit.
- It refuses a toolkit that is a git checkout. Use `git pull` there.
- The project registry is in `~/.config/tricycle/projects`, outside the toolkit, so the upgrade keeps it.

**Uninstall:**

```bash
rm -rf ~/.tricycle-pro
rm "$(command -v tricycle)"
rm -rf ~/.config/tricycle
```

Then remove the `# Tricycle Pro` lines from your shell rc file, if the installer added them.
The files in your projects stay. Delete `.trc/`, `.tricycle.lock`, `tricycle.config.yml` and the `trc.*` files under `.claude/` to remove them.

## Many projects on one machine

One `tricycle` binary serves every project on the machine. The registry file `~/.config/tricycle/projects` holds one project path per line.

- Each command that reads `tricycle.config.yml` registers its project. `tricycle projects scan` registers the projects below the home directory.
- A project below a temp directory is registered only by `tricycle projects scan <dir>`.
- `tricycle projects` shows the kind, the toolkit version, the files behind and the local edits of each project.
- `BEHIND` counts the core copies and `settings.json` that an update writes or removes. It does not count the assembled commands.
- `LOCAL EDITS` counts the files that an update keeps.
- `tricycle update --all` updates each registered project in turn. It never commits, pushes or stashes.
- It skips a linked worktree, because the worktree gets the files when its base branch is merged. `--worktrees` includes it.
- It skips a project with uncommitted changes in `.claude` or `.trc`. `--force` includes it.
- It skips the toolkit repo. Use `tricycle dogfood` there.
- `update` never changes a local edit. A local edit is a managed file with content that trc did not write.
- `update` writes the new version of a kept file to `.trc/local/incoming/<path>`. The `KEPT` column of `update --all` counts the kept files.
- `tricycle update --take <path>` replaces a kept file. It first saves the old file to `.trc/local/backup/<UTC timestamp>/<path>`.
- `--take` and `--take-all` do not work with `--all`. Take files in one project at a time.
- `tricycle projects` shows `-` in `BEHIND` and `LOCAL EDITS` for the toolkit repo.
- `TRICYCLE_REGISTRY` names a different registry file. `TRICYCLE_NO_REGISTRY=1` stops registration.

## Generated Files Are Never Hand-Edited

Every file below is an output. Make every change in the source column, then regenerate.

| Output | Written by | Change it in |
|--------|-----------|--------------|
| `.claude/settings.json` | `tricycle generate settings` (also run by `update`) | `tricycle.config.yml` |
| `.mcp.json` | `tricycle generate mcp` | `tricycle.config.yml` |
| `CLAUDE.md` | `tricycle generate claude-md` | `tricycle.config.yml`, `generators/sections/` |
| `.claude/commands/trc.*.md` | `tricycle assemble` (also run by `update`) | custom blocks in `.trc/blocks/custom/`, `workflow.blocks` in `tricycle.config.yml` |
| Core copies in `.trc/`, `.claude/hooks/`, `.claude/skills/`, `.claude/agents/` | `tricycle update` | upstream `core/` in tricycle-pro |

`tricycle update` is nondestructive. `init`, `add`, `assemble` and `generate settings` follow the same rule.

- trc replaces or removes a file only when it can prove that it wrote the content.
- Proof 1: the sha256 of the file is in `bin/manifest.sums`. This file lists every file version that the toolkit released.
- Proof 2: the checksum of the file is in `.tricycle.lock`. trc wrote the file on this machine.
- Proof 3: `trc.plan.md` or `trc.implement.md` is the assembly of the current blocks and config of the project.
- All other content is a local edit. trc keeps the file as it is and prints a `KEPT` line.
- trc writes the new version to `.trc/local/incoming/<path>`.
- Run `diff <path> .trc/local/incoming/<path>` to see the difference.
- Run `tricycle update --take <path>` to replace the file with the new version.
- `--take` first saves the old file to `.trc/local/backup/<UTC timestamp>/<path>`. `--take-all` takes every kept file.
- A kept `.claude/settings.json` does not register new hooks. Take or merge the incoming file.
- A kept local block goes into the assembled commands.
- A kept file that trc no longer ships stays. `--take` removes it and saves a copy.
- An empty file is a local edit, unless the lock holds its checksum.
- `update` never touches a file that core does not ship.

`tricycle generate mcp` and `tricycle generate claude-md` do not follow this rule. Each one replaces its whole output file.

A repo-specific need goes into the config, a custom block, or a repo-owned hook script. A local edit of a core copy stops the updates of that file.

## Configuration

`tricycle.config.yml` at project root:

```yaml
project:
  name: my-project
  type: single-app              # or monorepo
  package_manager: npm          # npm, bun, yarn, pnpm
  base_branch: main

apps:
  - name: web
    path: "."
    type: web
    lint: "npm run lint"
    test: "npm test"

spec:
  store: repo                     # repo | linear | obsidian
  dir: docs/specs                 # obsidian: a folder relative to the vault root
  # obsidian:                     # written by `tricycle generate mcp` (see The spec)
  #   note_name: id               # id | id-title
  #   frontmatter: none           # none | properties
  #   done: stay                  # stay | move

workflow:
  blocks:
    # per-command overrides (see Blocks)

worktree:
  enabled: false

band:
  max_parallel: 3                 # /trc.band: max concurrent sub-issue workers (1-8)

goal:
  enabled: false                  # true: /trc.implement stops and prints the /goal line for the user
  proof_timeout: 600              # seconds for one proof command
  push_guard: true                # guard-goal-push.sh blocks push and PR while the check does not exit 0

push:
  require_approval: true
  require_lint: true
  require_tests: true
  pr_target: main
  merge_strategy: squash
  watch_ci: false                 # true: watch the PR checks, each failed check becomes a goal item

constitution:
  root: .trc/memory/constitution.md

context:
  session_start:
    constitution: true            # inject constitution on session start (default)
    files: []                     # additional files to inject

claude:                           # sources for .claude/settings.json
  disable_core_hooks:             # trc core hooks to leave out (not registered, not installed)
    - rename-on-kickoff
  permissions:
    allow:
      - "Bash(make:*)"            # appended to the generated allow list
  hooks:                          # repo hooks, registered after trc's own
    - event: PreToolUse
      matcher: Bash
      command: $CLAUDE_PROJECT_DIR/.claude/hooks/guard-db.sh
      timeout: 10                 # optional
```

```yaml
style:                            # optional; each part works only when its plugin is installed
  chat: ultracave                 # caveman plugin default mode, written to .caveman.json
  artifacts: ste-short            # injects the ste-short skill and registers style-gate (flags, never blocks)
```

Core hooks: `guard-main-checkout` (when `worktree.enabled`), `rename-on-kickoff`, `graphify-refresh-on-kickoff`, `session-context`, `style-gate` (when `style.artifacts: ste-short`), `guard-goal-push` (unless `goal.push_guard: false`). Repo hook scripts live in `.claude/hooks/` next to them. `tricycle update` never touches a file that core does not ship.

## Local Config Overrides

Create `tricycle.config.local.yml` in your project root to override a subset of config fields per-developer, without modifying the shared `tricycle.config.yml`.

```yaml
# tricycle.config.local.yml
qa:
  enabled: true

push:
  require_approval: false

worktree:
  enabled: true
```

### How It Works

1. `load_config()` detects `tricycle.config.local.yml` and merges it over the base config at runtime
2. Only whitelisted prefixes can be overridden: `push.`, `qa.`, `worktree.`, `workflow.blocks.`, `stealth.`
3. Non-overridable keys (e.g., `project.name`) emit a warning and are ignored
4. The override file is automatically gitignored in both normal and stealth modes

### Assembly Two-Pass Strategy

When an override file exists, `tricycle assemble` runs two passes:

1. **Pass 1** (base config) generates `.claude/commands/` — committed, identical for all developers
2. **Pass 2** (merged config) generates `.trc/local/commands/` — gitignored, reflects local overrides

The session-context hook detects `.trc/local/commands/` and instructs Claude to prefer local command variants when available.

### Overridable Fields

| Prefix | Example Keys |
|--------|-------------|
| `push.` | `push.require_approval`, `push.require_tests` |
| `qa.` | `qa.enabled`, `qa.suites` |
| `worktree.` | `worktree.enabled`, `worktree.env_copy` |
| `workflow.blocks.` | `workflow.blocks.implement.enable` |
| `stealth.` | `stealth.enabled` |

### Graceful Degradation

- Missing override file: no effect, no warning
- Empty override file: no effect, no warning
- Unreadable or invalid YAML: warning emitted, base config used
- Non-overridable keys: per-key warning with list of valid sections

## Presets

```bash
tricycle init --preset <name>
```

| Preset | Description |
|--------|-------------|
| `single-app` | Minimal single-app project |
| `nextjs-prisma` | Next.js + Prisma + PostgreSQL with worktree isolation |
| `express-prisma` | Express API + Prisma + PostgreSQL with worktree isolation |
| `monorepo-turborepo` | Turborepo monorepo with Bun, QA, deployment workflows |

## Modules

```bash
tricycle add <module>
```

| Module | Description |
|--------|-------------|
| `worktree` | Git worktree support with per-branch DB isolation |
| `qa` | QA testing (Chrome DevTools, Playwright) |
| `ci-watch` | CI pipeline monitoring |
| `mcp` | Model Context Protocol server presets |
| `memory` | Agent memory persistence via seeds |

## Graphify Integration (optional)

[Graphify](https://github.com/safishamsi/graphify) is a separately-distributed
skill + PyPI package (`graphifyy`) that builds a persistent, queryable knowledge
graph of your repo. When enabled, tricycle:

1. **Refreshes the graph automatically** at every `/trc.plan`, `/trc.implement`, `/trc.chain`,
   or `/trc.band` kickoff (fire-and-forget, cached — no-op is cheap when
   nothing changed).
2. **Briefs the agent.** The plan and implement commands carry a Graphify Context
   block. It tells the agent to query the graph before a wide search, through the
   `graphify` CLI or through MCP tools after `tricycle graphify mcp-start`.

All disabled by default. When the flag is off, the hook is a silent no-op and
the Graphify Context block tells the agent to skip the graph.

### Language support

Graphify's AST extractor covers these languages:

- Python, JS, TS, Go, Rust, Java, C, C++, Ruby, C#, Kotlin, Scala, PHP.
- Swift, Lua, Zig, PowerShell, Elixir, Objective-C, Julia, Verilog,
  SystemVerilog, Vue, Svelte, Dart.

The CLI-side build (`tricycle graphify bootstrap` and the kickoff refresh) does
**not** extract Bash, shell, YAML or Markdown. For shell-heavy repos, the
auto-built graph is thin. On a mostly-Bash toolkit, the CLI produced 53 nodes,
all from the few JS test files.

The richer build is the skill-side `/graphify .` that you run inside your AI
assistant. It uses an LLM to extract concepts from docs, papers, images and
code in any language. Treat the CLI bootstrap as the code-structure floor, and
run the skill form for fuller context.

### Quickstart

```bash
tricycle graphify install               # pip install graphifyy
tricycle graphify bootstrap             # first-time `graphify .` on the repo
# Then flip the flag in tricycle.config.yml:
#   integrations:
#     graphify:
#       enabled: true
tricycle generate settings              # re-register the kickoff hook
```

### Config

```yaml
integrations:
  graphify:
    enabled: false            # master switch — required for any of the below
    auto_install: false       # let the hook `pip install graphifyy` if missing
    auto_bootstrap: false     # let the hook run first-time `graphify .`
    refresh_on_kickoff: true  # async `graphify . --update` at every kickoff
```

### Commands

```bash
tricycle graphify status [--json]       # show install/graph/mcp state
tricycle graphify install               # pip install graphifyy
tricycle graphify bootstrap             # first-time graph build
tricycle graphify refresh               # async --update (hook uses this)
tricycle graphify mcp-start [--run-id X]   # register graphify in .mcp.json
tricycle graphify mcp-stop  [--run-id X]   # unregister graphify from .mcp.json
```

### Troubleshooting

- **Hook silently did nothing** — check `tricycle graphify status`. If
  `installed: false`, either run `tricycle graphify install` or set
  `auto_install: true`. If `graph: false`, run `tricycle graphify bootstrap`
  or set `auto_bootstrap: true`.
- **Refresh log** — every async refresh writes to `graphify-out/.refresh.log`
  and stores the PID in `graphify-out/.refresh.pid`.
- **MCP registration** — `tricycle graphify status` shows whether `.mcp.json`
  has a `graphify` entry. Your Claude Code host spawns the stdio server
  on demand when workers first call a graphify tool.
- **Stale graph after bulk code changes** — run `tricycle graphify refresh`
  manually. Do not trust nodes after you rewrite large parts of the tree.
- **macOS Homebrew Python** — `install` falls back to
  `--break-system-packages`. If you'd rather keep the system Python clean,
  install graphify into a venv and put its `graphify` shim on your PATH
  before invoking tricycle.

## Project Structure

```
tricycle-pro/
├── bin/
│   ├── tricycle              # CLI entry point
│   ├── build-manifest.sh     # Writes manifest.sums from the git history (run before a release)
│   ├── manifest.sums         # The sha256 of every released file version
│   └── lib/                  # CLI libraries (yaml, json, helpers, templates, assembly)
├── core/
│   ├── agents/               # Subagents (trc-spec-validator, trc-goal-verifier)
│   ├── blocks/               # Block source files
│   │   ├── plan/             # /trc.plan blocks
│   │   ├── implement/        # /trc.implement blocks
│   │   └── optional/         # Opt-in blocks (catholic, worktree, qa, local stack)
│   ├── commands/             # Commands (plan and implement are assembled from blocks)
│   ├── hooks/                # Enforcement hooks (lint gate, branch protection, session context)
│   ├── scripts/bash/         # Shared scripts (common.sh, assembly, feature creation)
│   ├── skills/               # Skill modules (catholic, code-reviewer, debugging, etc.)
│   └── templates/            # Spec, constitution and recon templates
├── modules/                  # Optional modules (worktree, qa, ci-watch, mcp, memory)
├── presets/                  # Starter configs (single-app, nextjs-prisma, etc.)
├── generators/               # CLAUDE.md section templates
├── docs/                     # Audit reports, specs
└── specs/                    # Dogfooding artifacts (see below)
```

## Dogfooding

Tricycle Pro is built with itself. The `specs/` directory holds the artifacts of the earlier four-step workflow, kept as history:

**[`001-headless-mode`](specs/001-headless-mode/)** — Added `/trc.headless` for single-command workflow execution. JavaScript/Node.js implementation with `node:test`. Full artifact set: spec, plan, research, data model, contracts, tasks, checklist.

**[`002-shell-only-cli`](specs/002-shell-only-cli/)** — Rewrote the CLI as pure Bash with zero npm/Node.js dependencies. Defined CLI interface contracts and migration strategy from the Node.js version.

**[`003-workflow-chains-blocks`](specs/003-workflow-chains-blocks/)** — The blocks and chains system itself. Decomposed all commands into 22 pluggable blocks, added configurable workflow chains, build-time assembly, and companion blocks.

A change to a file below `core/` or `modules/` needs a new `bin/manifest.sums`. Run `bin/build-manifest.sh` in a full git clone before the release commit. `tests/test-manifest.sh` fails when the manifest is stale.

Browse `specs/` for more history: the skills system, the audit command, session hooks and others. Release 1.0 removed `/trc.headless`, configurable chains and companion blocks.


## License

MIT
