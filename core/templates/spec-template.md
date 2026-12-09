# <Title: the outcome, in a few words>

Source: <ticket id, URL, or request> · Status: draft

## Analysis

- **Problem:** what is wrong or missing, and for whom.
- **Current behavior:** what the code does today, each claim with a `path:line` reference to a source file.
- **Constraints:** rules from CLAUDE.md, the constitution, and the code that bound the solution.
- **Out of scope:** what this change does not touch.

## Proposed Solution

- **Approach:** the change in a few sentences, naming the files, modules or endpoints it touches. Not the edits.
- **Decisions:** each choice with the alternative it beat and why.
- **Risks:** what can break, and how the checklist catches it.

## Checklist

One line per outcome, never per edit. Each line has an id and names the proof.

- [ ] C1 <outcome> — verify: `<shell command>`
- [ ] C2 <outcome> — verify(manual): <observed behavior>

A runnable proof is the default: a shell command in backticks that exits 0 when the outcome is true.
A manual proof uses `verify(manual):`, and it waits for the user's approval.
The implementer does not tick boxes: `tricycle goal check` writes them.

## Open Questions

None. A spec with an open question fails validation.

## Implementer Notes

Handoffs from the validator. The implementer resolves each one during the work.
