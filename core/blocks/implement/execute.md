---
name: execute
step: implement
description: Work the spec checklist to the end, proving each item, with workers keeping the context slim
required: true
default_enabled: true
order: 30
---

## Work the checklist

1. Re-read the code the spec names. If it no longer matches the analysis, stop
   and send the user to `/trc.plan`.
2. Resolve each item of `## Implementer Notes` in the spec: read the code it
   names, decide, and do it as part of the item it touches. A note that turns
   out to break the feature as specified: stop and send the user to `/trc.plan`.
3. Work the checklist items in order. Write a failing test first wherever the
   project has tests for that area.
4. **Delegate to keep this context slim.** Hand an item to a worker subagent
   (Agent tool, model `{{models.workers}}`) when its work is self-contained. A
   self-contained item touches its own files and needs no decision from this
   session. Give the worker the spec, the one item, the files and its proof. Ask
   for the diff summary and the evidence back, not file dumps. Keep in this session the items
   that cut across others or need a judgment call. Workers on different items run
   in parallel only when their files do not overlap.
5. An item is done only when `tricycle goal check <spec id>` reports it done.
   The command runs each runnable proof again and writes the boxes: in the file
   in repo mode, in the note in obsidian mode. Never write `[x]`, `[ ]` or `[-]`
   in the checklist. A worker's report is a claim: check its diff and re-run its
   proof here. A manual proof waits for the user's approval at the push gate.
6. Do not stop with an open item unless it needs something only the user holds.
   In that case, name it and ask.
7. Work that an outcome of the spec needs becomes an item. Run
   `tricycle goal add <spec id> "<outcome>" --verify "<cmd>"`, or use
   `--manual "<text>"` for a manual proof. Work that no outcome needs is out of
   scope. Mention it, do not do it.
8. A moot item gets a skip, with a proof that the item is moot. Run
   `tricycle goal skip <spec id> <item> --ground gone --proof "<cmd>"` or
   `tricycle goal skip <spec id> <item> --ground covered-by:<item> --proof "<cmd>"`.
   The command writes `[-]` only if the proof exits 0. The skip then waits for
   the user. The only grounds are:
   - `gone`: the target no longer exists.
   - `covered-by:<item>`: the proof of another item covers this item.

   "Too hard", "flaky", "a failure that existed before" and "a follow-up ticket"
   are not grounds. When in doubt, do the item. An outcome that is already true
   is not a skip: its proof passes.
9. No item is partly done. Split it: the item stays as written and keeps the part
   that passes. Add the remainder with `tricycle goal add`.
10. Never edit the text of a checklist item. Never weaken, skip or delete a test
    to make a proof pass. A wrong proof command is a reason to stop and ask the
    user.
11. Before the last check, run the `trc-goal-verifier` agent (Agent tool, model
    `{{models.validator}}`), one time for each round. Give it the spec, the
    output of `git diff <validated sha>` and the output of `git status --short`.
    This diff includes the work that is not committed. The `<validated sha>` is
    in the status line of the spec. Give it nothing of this session's reasoning.
    - Add each finding as an item with `tricycle goal add`, and work the item.
      Then run the agent again.
    - After three rounds that still return findings, stop and report to the user.
    - On `VERDICT: CLEAN`, run `tricycle goal check <spec id>`. The work is
      complete only when its last line starts with `GOAL MET`.

**Linear mode:** `tricycle goal` is not available. Mark an item `[x]` in the
ticket description only after you observe its proof, with a short note of the
evidence. Add or skip an item there by hand, with the same rules.
