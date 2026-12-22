---
layer: implementation
kind: adr
describes: [roles/coordinator.md, bin/team-next, bin/team-merge]
verified: 2026-12-17
sources: [T817, T922, memory/coordinator/agent-team-design-decisions.md]
status: superseded by 2026-12-22-unguarded-heads-of-the-teams-own-project-merge-on-a-passed-review
---

# Development runs without waiting on Daniel: their word is for the team's own merges and any merge a plan does not cover, their own decisions and the irreversible, and the coordinator approves a small plan elsewhere

The team exists so that work moves while Daniel is away, and a loop that stops for their attention at every step moves at the speed of their inbox.
Each stop also spends the one resource the team cannot add more of.

The planner, builder and reviewer loop runs on its own: the coordinator launches each next step from the ledger, and a review's findings go back to a builder without asking anyone, but at a design pause, which asks Daniel in a project that sets `design_watch`, and before a round on a churn whose review found guardrails, permissions or secrets, where `team-next` says to ask Daniel in a project without `design_watch`.
Daniel's word is needed for three things only: a merge on the team's own project or one the task's approved plan does not cover, a decision only they can make (a choice between designs, a guardrail, a plan too big for the coordinator to approve), and anything that cannot be undone.
A merge goes on one of two words: Daniel's word for the PR's head, or the task's approved plan.
On the team's own project that plan's approval must be Daniel's.
On any other project the coordinator may approve a small plan itself, and a bigger one goes to Daniel.
The safety lives at those gates, not in watching every round.

## Consequences

- A merge happens only on a word recorded in the ledger, which `team-merge` checks: Daniel's word for the PR's head, read back from the message it names, or the task's approved plan, which must be Daniel's on the team's own project.
  `team-merge` refuses the plan's word in the cases its header (`bin/team-merge`) lists, and then it takes Daniel's word for the PR's head.
- On the team's own project the coordinator's approval of a small plan starts the build and nothing more, as `roles/coordinator.md` step 3 says, so Daniel's word is still needed for the merge.
- `team-next` decides the next step of a task from the ledger and asks Daniel only where one of these gates is reached.
- A step that needs Daniel parks its task with an ask, and the rest of the team goes on.

## Superseded

This replaces [ADR 0008](0008-development-runs-without-waiting-on-daniel.md), whose decision sentence said Daniel's word was needed for a merge and for a plan's approval without exception, while its own parenthetical, its first consequence, `roles/coordinator.md` and `bin/team-merge` let a plan the coordinator approved be a merge's word off the team's own project.
Nothing else in 0008's decision changes, and the practice stays as those two files have it.
