---
layer: implementation
kind: adr
describes: [bin/team-merge, bin/team-next, bin/lib/ledger.jq, sops/merging.md]
verified: 2026-12-29
sources: [T1184, T1093, T938, T922]
status: accepted
---

# A pull request merges once its gates pass, and the reviewer confirms each file outside the approved scope

The team waited on Daniel's word for most of its merges, a median of an hour each on its own project, after every other gate had passed.
Daniel decided that no merge needs a word: a pull request merges by itself once its gates pass.
That decision is the standing grant for every merge, and each gate only narrows it, as [ADR 0004](0004-authority-is-verified-never-granted.md) requires.

One gate still asked Daniel often: a finished change that touched a file outside its approved scope, which most open branches did, since a plan cannot foresee every file its change needs.
Daniel decided that the reviewer answers for such a file: it merges with no ask when the review that stands for the head confirms that the approved change needs it and that the plan's goal and decisions stay as they are.
Each confirmation names one file with its reason, and Daniel reads all of them after the merge.

The gates are an approved plan that has not changed since, a change from the task's branch whose every file is inside that plan's scope or confirmed by that review, a passed review of the exact head, or of the head a clean catch-up of the base was made from, with no blocking, correctness, security or real-data finding open, every required check and the project's local checks, the reviewer App's check where the App posts it, a holding audit of each proof the change carries, and no merge stop.
A later review that does not confirm a file takes its confirmation away, but a guard review neither gives one nor takes one away.
The coordinator may approve a changed plan again, but never with a path that Daniel's own approval did not cover: the reviewer judges finished changes, never plans.
A gate that does not hold goes to the coordinator as work to do, never to Daniel as a question whether to merge anyway, since a word that gets past a gate would bring back the wait and the list.

Daniel keeps the approval of any plan bigger than a small task, a file outside the scope whose need the reviewer finds unclear, a release to `main`, a production write, a one-off script's yes and "hand off".
They stop merges for a task, a project or all with one message, and nothing merges past a stop or a hold.
A revert of a merge on the team's own project within 7 days stops merges there until Daniel gives them back.

## Consequences

- A change to a guarded path, the team's own merge rules included, is live before Daniel has seen it; they are told in the task's thread, when it has one, with at most five of the paths named and how to revert.
- A file outside the scope is live before Daniel has seen it too; the same post names every confirmed one with its reason, with no cap.
- A review logged before this decision confirms nothing, so a branch it passed is reviewed again before such a file merges.
- A pull request is judged by the rules in force before it, so none loosens its own check.
- A gate that cannot be passed, as when the reviewer App is off, leaves only a merge by hand on GitHub, which is Daniel's.
- The development loop is otherwise as before: `team-next` decides each next step from the ledger, a step that needs Daniel parks its task, and the rest of the team goes on.

## Considered and rejected

- `teamd` reading merge words itself: it makes the word reliable and keeps the wait.
- Keeping the word for guarded paths alone: they are three merges in five.
- Keeping the ask for each file outside the scope: it brings back the wait for a question the review already has the change open to answer.
- Letting the coordinator widen the scope past Daniel's approval: it would change what Daniel approved, and by a session that has not reviewed the change.
- Keeping the ask for a guarded file outside the scope: the post says beside its reason that it is guarded.

## Superseded

This replaces [2026-12-27-a-pull-request-merges-once-its-gates-pass](2026-12-27-a-pull-request-merges-once-its-gates-pass.md), whose scope gate let through no file outside the approved scope.
