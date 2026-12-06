---
layer: implementation
kind: adr
describes: [roles/, bin/team-sweep]
verified: 2026-12-04
sources: [memory/coordinator/agent-team-design-decisions.md]
status: accepted
---

# A blocked worker ends visibly, never stuck silently

Workers run in the background, where nobody watches their screens.
A worker that stops on a prompt nobody answers, or waits on something that never comes, looks the same from outside as one that is working, and the task stalls for hours before anyone notices.

A worker that cannot go on says so and stops: it reports `blocked` with what and why to the coordinator, or it waits on a prompt that reaches Daniel where they will see it.
It never waits unseen.
The sweep backs this up from outside, naming a session that waits for input or has gone silent.

## Consequences

- Each worker role tells its worker to report `blocked` (a topic session, which has no `report` tool, sends `BLOCKED`) and stop that line of work when a permission rule, a hook or auto mode's safety check denies an action, unless a `command-guard` refusal names an allowed way, which it takes.
- `team-sweep` reports a live session of an open task that is waiting for input or silent, so a worker stuck despite its role is still found.
- A wait a worker starts must end on its own, so a check whose status never settles cannot hold it forever.
