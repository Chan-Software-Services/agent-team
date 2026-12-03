---
layer: implementation
kind: adr
describes: [bin/team-worker, roles/ops.md, toolkits/]
verified: 2026-12-03
sources: [memory/coordinator/agent-team-design-decisions.md]
status: accepted
---

# Every worker is its own background session, and production access is the ops role's alone, launched on Daniel's request

A subagent of the coordinator shares the coordinator's context, permissions and tools, so its work cannot be confined, watched or stopped apart from the coordinator's.
Production data is the one place where a mistake reaches real people, so the tools that reach it must not sit in any session that does not need them.

Every worker, a research worker included, is a separate background session that `team-worker` starts with its role's settings and nothing else.
No session but the ops role's has a production toolkit, and an ops session starts only on Daniel's request, which its launch names.

## Consequences

- A worker's permissions, tools and toolkits are its role's alone, and a builder never inherits what the coordinator may do.
- `team-worker` refuses an ops launch that does not name Daniel's message asking for it.
- The production toolkits under `toolkits/` are given only to an ops session.

## Considered and rejected

- A coordinator subagent for short research: cheaper to start, but it would run with the coordinator's rights and outside the ledger's view of launches.
