---
layer: implementation
kind: adr
describes: [roles/coordinator.md, bin/team-next, bin/team-merge]
verified: 2026-12-03
sources: [memory/coordinator/agent-team-design-decisions.md]
status: accepted
---

# Development runs without waiting on Daniel: their word is for merges, their own decisions and the irreversible

The team exists so that work moves while Daniel is away, and a loop that stops for their attention at every step moves at the speed of their inbox.
Each stop also spends the one resource the team cannot add more of.

The planner, builder and reviewer loop runs on its own: the coordinator launches each next step from the ledger, and a review's findings go back to a builder without asking anyone.
Daniel's word is needed for three things only: a merge, a decision only they can make (a plan's approval, a choice between designs, a guardrail), and anything that cannot be undone.
The safety lives at those three gates, not in watching every round.

## Consequences

- A merge happens only on Daniel's recorded word, which `team-merge` checks against the ledger and the message it names.
- `team-next` decides the next step of a task from the ledger and asks Daniel only where one of the three gates is reached.
- A step that needs Daniel parks its task with an ask, and the rest of the team goes on.

## Considered and rejected

- Asking Daniel before each launch or each round: safe, but development would wait on their attention, which is what this decision rules out.
