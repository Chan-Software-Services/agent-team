---
layer: implementation
kind: adr
describes: [bin/team-merge, bin/team-next, bin/lib/ledger.jq, sops/merging.md]
verified: 2026-12-27
sources: [T1093, T938, T922]
status: superseded by 2026-12-29-a-reviewer-confirms-a-file-outside-the-scope
---

# A pull request merges once its gates pass, on every project and path, and asks Daniel for nothing

The team waited on Daniel's word for most of its merges, a median of an hour each on its own project, after every other gate had passed.
Daniel decided that no merge needs a word: a pull request merges by itself once its gates pass.
That decision is the standing grant for every merge, and each gate only narrows it, as [ADR 0004](0004-authority-is-verified-never-granted.md) requires.

The gates are an approved plan that has not changed since, a change inside that plan's scope and from the task's branch, a passed review of the exact head, or of the head a clean catch-up of the base was made from, with no blocking, correctness, security or real-data finding open, every required check and the project's local checks, the reviewer App's check where the App posts it, a holding audit of each proof the change carries, and no merge stop.
The coordinator may approve a changed plan again, but never with a path that Daniel's own approval did not cover.
A gate that does not hold goes to the coordinator as work to do, never to Daniel as a question whether to merge anyway, since a word that gets past a gate would bring back the wait and the list.

Daniel keeps the approval of any plan bigger than a small task, a release to `main`, a production write, a one-off script's yes and "hand off".
They stop merges for a task, a project or all with one message, and nothing merges past a stop or a hold.
A revert of a merge on the team's own project within 7 days stops merges there until Daniel gives them back.

## Consequences

- A change to a guarded path, the team's own merge rules included, is live before Daniel has seen it; they are told in the task's thread, when it has one, with at most five of the paths named and how to revert.
- A pull request is judged by the rules in force before it, so none loosens its own check.
- A gate that cannot be passed, as when the reviewer App is off, leaves only a merge by hand on GitHub, which is Daniel's.
- The development loop is otherwise as before: `team-next` decides each next step from the ledger, a step that needs Daniel parks its task, and the rest of the team goes on.

## Considered and rejected

- `teamd` reading merge words itself: it makes the word reliable and keeps the wait.
- Keeping the word for guarded paths alone: they are three merges in five.

## Superseded

This replaces [2026-12-22-unguarded-heads-of-the-teams-own-project-merge-on-a-passed-review](2026-12-22-unguarded-heads-of-the-teams-own-project-merge-on-a-passed-review.md), whose decision kept Daniel's word for a guarded head, a merge no plan covers, a withdrawn default and a proof whose audit does not hold.
