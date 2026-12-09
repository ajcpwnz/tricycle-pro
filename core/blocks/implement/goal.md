---
name: goal
step: implement
description: Start the goal gate for the spec and, with goal.enabled, hand the user the /goal line
required: true
default_enabled: true
order: 22
---

## Goal

Run `tricycle goal start <spec id>` in the directory where the work happens. The
command marks the spec as the active goal and prints a `BASELINE` line. Its last
line is a `/goal ...` line.

Then use the first case that applies:

1. **The command exits 3 (`spec.store: linear`):** the goal gate is not
   available. Tell the user. Continue, and use the linear rule of the checklist
   section.
2. **`goal.enabled` in `tricycle.config.yml` is `true`, and no `/goal` is active
   for this spec in this session:** stop the turn here.
   - Do not start the checklist before the user submits the line.
   - Tell the user in one sentence that Claude Code lets only the user start
     `/goal`.
   - End the message with the `/goal ...` line that the command printed. Write it
     verbatim, alone on the last line, in no code fence. Claude Code often offers
     the last line as the next prompt.
   - When the user submits the line, continue with the next section.
3. **All other cases:** continue without the stop. The `tricycle goal` rules of
   the checklist section still apply.
