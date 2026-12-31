---
layer: implementation
kind: adr
describes: [templates/briefs/review/, crates/team-core/src/findings.rs, crates/teamd/src/findings.rs, bin/team-next, plugins/coordinator-skills/skills/notes-look/]
verified: 2026-12-27
sources: [H313 Q3, H313 Q9, H313 Q11, H313 Q16, T713 Q1, H575, T1125 Q1, T1125 Q2, T1125 Q3]
status: accepted
---

# A design finding holds a merge only when the change contradicts an ADR, and a project's plain notes wait for one weekly sorting where its registry entry says so

A review checked a diff against its spec and never asked whether the change added a special case that a design change would remove, so narrow fixes piled up.
Each review's plain notes opened a follow-up task whose own reviews left the next notes: in one project nearly half of the new tasks over twelve days fixed review notes, and more than half of those fixed notes that another such task had left.
A task that kept failing review went round after round with no way out but narrowing, reverting or one more round.
Holding every merge on a note would stop the work, and letting the notes go unread would hide what they share.

Every reviewer asks one hard question of each change: does it add a special case where a design change would remove the class?
A design finding holds the merge only when the change contradicts an accepted ADR; any other is a design note, one of the review's plain notes.

A project's registry entry says who sorts its plain notes.
With `design_watch` they wait for the weekly architecture review, where a design smell becomes a candidate for Daniel to pick and the rest go into one follow-up task a week.
With `notes_look` they wait for a weekly notes look, a task that reads every one, sorts them by cause and ends in one proposal for each cause.
With neither they open at once, and no project sets both.

A notes look differs from the architecture review in three ways:

- A note the reviewer marked as a fault a user would hit does not wait for it.
- It drops a note by itself, but only one whose fault is gone, one where a change would have no effect now, one that repeats another, or wording that misleads nobody, and never a false statement in a doc, a test that misses its fault or the last note of a fault a user would hit; Daniel sees each drop and can call it back.
- When the notes of three tasks within 28 days show one kind of code problem, it opens a search of the whole code for that kind, at most one a look, whose plan Daniel approves before the places it found are fixed and which ends in an automatic check where one can be written; a search that finds the kind not worth fixing ends without asking them, with only the notes themselves fixed.

In a project whose `design_watch` is true, a PR that keeps failing review pauses its task at every third review with findings (the PR's 3rd, 6th, 9th and on, each phase's PR counting from 0, as `team-next` counts), or when the churn alarm fires, and the pause asks Daniel, offering a redesign beside narrowing and one more round, and reverting the fix that widened only on churn.

## Consequences

- The review briefs under `templates/briefs/review/` ask for a `## Design` section and for the numbers of the design notes and of the notes a user would hit.
- `team findings record` holds a project's plain notes, proposed, for whoever its registry entry names, and puts the notes a user would hit in an approved proposal of their own where the notes look holds the rest.
- `team-next` pauses such a task by asking Daniel, in a project that turns the design watch on.
- Correctness, security and real-data findings still go back before the merge, as they did.
- A note waits up to a week, so the lines it names may have moved by then.
- A note that no sorting reaches in 14 days expires.

## Considered and rejected

- A design finding that always holds the merge: it would turn every taste into a round.
- Each PR's notes opening their own follow-up task: it kept the notes-of-notes chains going.
- The design watch for every project: its review reads the team's own code and design, and it brings the design pause with it.
- Daniel approving each drop: a weekly list of small points, none of them work they had approved.
- A daily pass that looks for bad patterns: the notes already hold more than is worth fixing.
- A search built to its end with no plan put to Daniel: its size is not known until the code has been searched.

## Superseded

This replaces [ADR 0015](0015-a-design-finding-holds-a-merge-only-against-an-adr.md), which held design notes only in a project whose `design_watch` is true, and only for the architecture review.
Nothing else in 0015's decision changes.
