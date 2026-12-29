---
layer: implementation
kind: adr
describes: [roles/coordinator.md, bin/team-next, bin/team-merge, bin/lib/ledger.jq, crates/team-model/rules/authority.toml]
verified: 2026-12-22
sources: [H463, T938, T922, memory/coordinator/agent-team-design-decisions.md]
status: superseded by 2026-12-27-a-pull-request-merges-once-its-gates-pass
---

# Development runs without waiting on Daniel: their word is for guarded merges and any merge a plan does not cover, their own decisions and the irreversible, and the coordinator's plan counts on the team's own project only under their standing word

The team exists so that work moves while Daniel is away, and a loop that stops for their attention at every step moves at the speed of their inbox.
Each stop also spends the one resource the team cannot add more of.

The planner, builder and reviewer loop runs on its own: the coordinator launches each next step from the ledger, and a review's findings go back to a builder without asking anyone, but at a design pause, which asks Daniel in a project that sets `design_watch`, and before a round on a churn whose review found guardrails, permissions or secrets, where `team-next` says to ask Daniel in a project without `design_watch`.
Daniel's word is needed for these things only: a merge of a guarded head; a merge the task's approved plan does not cover; on the team's own project, a merge of any head whose plan only the coordinator approved while their standing merge word is not given or is withdrawn; on any project, a merge of any head while the default merge word is withdrawn for its task, its project or every project, a tripped circuit breaker included; a merge of a head whose proof's audit is split or reversed; a decision only they can make (a choice between designs, a guardrail, a plan too big for the coordinator to approve); and anything that cannot be undone.
A head is guarded when it changes a path on the short list, its review names a guarded area, or a review of its task counted a security or real-data finding.
A merge goes on one of two words: Daniel's word for the PR's head, asked for a guarded head in one list, or the task's approved plan.
On the team's own project a merge without Daniel's word for its head needs the reviewer App's check on that head, and there the coordinator's approval of the plan counts only while Daniel's standing merge word, given first-hand in `#coordinator`, stands, and a legacy approval, logged with no plan, never counts there; their own approval always counts.
On any other project the coordinator may approve a small plan itself, and a bigger one goes to Daniel.
On the team's own project, behind the reviewer App's check, Daniel's word for a head carries to a later head through the branch's own commits once the review of the new head passes, where the latest review of the word's head passed too, while both heads are unguarded: neither changes a short-list path, neither head's review names a guarded area, and no review of the task counted a security or real-data finding or left out its counts; every audit of the proofs the PR carries holds; and the default merge word is not withdrawn; a force-push, a rebase, a merge of a branch other than the base or a guarded path ends it.
A word on a guarded head never carries, though Daniel saw that head when they gave it: the commits after it are ones they did not see.
A revert of an unattended merge within 7 days withdraws the project's default merge word until Daniel gives it back.
The safety lives at those gates, not in watching every round.

## Consequences

- A merge happens only on a word recorded in the ledger, which `team-merge` checks: Daniel's word for the PR's head, read back from the message it names, or the task's approved plan, whose approval on the team's own project is Daniel's, or the coordinator's under their standing word, read back at each merge.
- The standing word and the plan approval only select what may merge; the short list, the review's areas and findings, the plan's scope and the breaker only narrow, as ADR 0004 requires.
- `team-next` decides the next step of a task from the ledger and asks Daniel only where one of these gates is reached.
- A step that needs Daniel parks its task with an ask, and the rest of the team goes on.

## Superseded

This replaces [2026-12-17-daniels-word-is-for-merges-on-the-teams-own-project-and-the-rest](2026-12-17-daniels-word-is-for-merges-on-the-teams-own-project-and-the-rest.md), whose merge gate needed Daniel's own plan approval or per-head word for every merge on the team's own project and ended a per-head word at the branch's first commit of its own.
Nothing else in its decision changes.
