---
layer: implementation
kind: adr
describes: [roles/coordinator.md, bin/team-next, bin/team-merge]
verified: 2026-12-16
sources: [memory/coordinator/agent-team-design-decisions.md]
status: superseded by 2026-12-17-daniels-word-is-for-merges-on-the-teams-own-project-and-the-rest
---

# Development runs without waiting on Daniel: their word is for merges, their own decisions and the irreversible

The team exists so that work moves while Daniel is away, and a loop that stops for their attention at every step moves at the speed of their inbox.
Each stop also spends the one resource the team cannot add more of.

The planner, builder and reviewer loop runs on its own: the coordinator launches each next step from the ledger, and a review's findings go back to a builder without asking anyone, but at a design pause, which asks Daniel in a project that sets `design_watch`, and before a round on a churn whose review found guardrails, permissions or secrets, where `team-next` says to ask Daniel in a project without `design_watch`.
Daniel's word is needed for three things only: a merge (their word for the PR's head, or the task's approved plan, which must be theirs on the team's own project), a decision only they can make (a plan's approval, a choice between designs, a guardrail), and anything that cannot be undone.
The safety lives at those three gates, not in watching every round.

## Consequences

- A merge happens only on a word recorded in the ledger, which `team-merge` checks: Daniel's word for the PR's head, read back from the message it names, or the task's approved plan, which must be Daniel's on the team's own project.
- `team-next` decides the next step of a task from the ledger and asks Daniel only where one of the three gates is reached.
- A step that needs Daniel parks its task with an ask, and the rest of the team goes on.
