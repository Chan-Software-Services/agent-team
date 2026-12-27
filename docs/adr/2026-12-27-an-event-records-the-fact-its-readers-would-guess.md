---
layer: implementation
kind: adr
describes: [crates/team-model/, crates/team-core/]
verified: 2026-12-27
sources: [T1030, T1029, T981, T972, T996]
status: accepted
---

# An event records the fact its readers would guess

A fact a reader needs is a typed field of the event that makes it, written where it happens: the program that wrote a line, the planner's report an approval approved, the ticket a builder was launched on.
A view reads the field and answers "not recorded" for a line from before it.
A rule that used to infer the fact stays only as the stated answer for such old lines, and is deleted when no open task holds one.
The writer's name says which program logged a line and grants nothing.

## Consequences

- A view's test needs one line, not a history in the right order.
- A new fact costs a field and, where it must be on every line, a schema version.
- Old lines are never rewritten, so each fact has a date before which it is unknown.

## Considered and rejected

- Inferring the fact in one shared rule: it is still a guess, and each guess here has been wrong at least once.
- Rewriting old lines with the inferred value: the log is never rewritten.
