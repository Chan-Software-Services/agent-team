---
layer: implementation
kind: adr
describes: [templates/briefs/review/, crates/teamd/src/findings.rs, bin/team-next]
verified: 2026-12-16
sources: [H313 Q3, H313 Q9, H313 Q11, H313 Q16, T713 Q1]
status: superseded by 2026-12-27-plain-notes-wait-for-one-weekly-sorting
---

# A design finding holds a merge only when the change contradicts an ADR; under `design_watch`, the rest go to the weekly architecture review and a pause offers a redesign

A review checked a diff against its spec and never asked whether the change added a special case that a design change would remove, so narrow fixes piled up, and each review's plain notes opened a follow-up task whose own notes opened the next.
A task that kept failing review went round after round with no way out but narrowing, reverting or one more round.
Holding every merge on design would stop the work, and letting design go unseen keeps the pile growing.

Every reviewer asks one hard question of each change: does it add a special case where a design change would remove the class?
A design finding holds the merge only when the change contradicts an accepted ADR; any other is a design note, which is queued with the review's plain notes and, only in a project whose `design_watch` is true, held for the weekly architecture review.
That review triages the notes: a design smell becomes a candidate for Daniel to pick, and the rest go into one follow-up task a week.
In a project whose `design_watch` is true, a PR that keeps failing review pauses its task at every third review with findings (the PR's 3rd, 6th, 9th and on, each phase's PR counting from 0, as `team-next` counts), or when the churn alarm fires, and the pause asks Daniel, offering a redesign beside narrowing and one more round, and reverting the fix that widened only on churn.

## Consequences

- The review briefs under `templates/briefs/review/` ask for a `## Design` section and a `design=` list of the design notes' numbers.
- `team findings record` holds a new review-notes proposal, Proposed, for the architecture review's triage, in a project that turns the design watch on.
- `team-next` pauses such a task by asking Daniel, in a project that turns the design watch on.
- Correctness, security and real-data findings still go back before the merge, as they did.

## Considered and rejected

- A design finding that always holds the merge: it would turn every taste into a round.
- Each PR's notes opening their own follow-up task: it kept the notes-of-notes chains going.
