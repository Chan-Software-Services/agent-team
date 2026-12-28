---
layer: implementation
kind: adr
describes: [crates/team-model/src/memory.rs, crates/team-core/src/memory.rs, crates/teamd/src/memory.rs, templates/briefs/memory-review.md, plugins/coordinator-skills/skills/memory-review/SKILL.md]
verified: 2026-12-26
sources: ["H514", "T1011 Q1", "T1011 Q2", "T1011 Q3"]
status: accepted
---

# A memory is kept true by a dated check and a review, and a script judges only the end it names

A memory was written once and never read again, and an audit found two thirds of the coordinator's out of date, one of them still followed two weeks after the trial it described had ended.
A memory now carries, once a check has found it right, the day of that check, the mark of the text it read and who checked, and a memory review, a planner's task opened for a project when its memories fall due, re-reads each one against the code and the records when it has no check, its check is 14 days old or its text has changed, and writes its fate, which the coordinator applies with one command.
A script judges only what a script can: an end the memory names, a date or a task's merge or close in the queue's own grammar, which makes it due the day that end comes.
Whether a memory is still true, whether a script now enforces it, and whether loaded text or another memory already says it, are read by the review, since a sample of 18 memories found 9 out of date and none with an end a script could have checked.
A memory that records Daniel's word names it once its writer or a review has labelled it, and a memory review rewords or retires a readable one only on their numbered answer, or retires it unasked at the end their own quoted words named for the whole memory.
The same review decides its project's waiting rules, which had waited for an architecture review that never ran.
Every 14 days a review of a project also reads its standing text whole, its `CLAUDE.md` and `AGENTS.md`, and for the team's own project the role prompts and the team home's `CLAUDE.md` too, and reports each line that is false, enforced by a script or said twice, which a small task then changes, or the assistant in the team home's file.

Three more numbers set when a review comes and what it reads.
A waiting rule makes a review due after 7 days, and an earlier review of its project decides it too, so it is decided within 10 days of being proposed, when the level has room for the review, against the 30 days after which it expires.
A review reads at most 120 memories and rules, since a planner with four forks of 30 reads that many in one session: a probe read 10 in 76 seconds.
A project's next review waits 3 days from its last, unless a memory has ended, names an end no script can read, or more than 120 are due, so new memories of the coordinator's are read within days without a task for each.

## Consequences

- No memory is kept from being followed while it is stale: the time it can be is bounded, by its own end where it names one and by the 14 days where it does not, a bound Daniel accepted (T1011 Q3).
- A memory nobody has read for 14 days, or that was edited since its check, is a state `team memory due` names, and the sweep asks for the review, so no one has to remember an audit.
- A new memory of the coordinator's or the assistant's is read within days of being written, which is where a duplicate of the manual is caught.
- A memory that names no end and goes out of date between two checks stays in force until the next one, 14 days and the wait for the review; nothing shortens that but an edit of the memory, which makes it due at once, and a worker's correction filed in its place.
- A role prompt names no task but T0, the load check's, and no hand-off or date, held by a test, and its other lines are read every 14 days; a line a code change made false stays until that read and the task that follows it.
- The coordinator may still edit its own memories by hand, and no script stops it changing a memory of Daniel's word that way.
- Until a memory of Daniel's word carries `word` or `asked`, no script can tell it is theirs, and only the review's own reading keeps it from being reworded or retired unasked.

## Considered and rejected

- A script that flags a memory when a file it names changes: the files memories name change every day, so every such memory would be flagged every week, and the flag says nothing about whether the memory is now wrong.
- A full audit once a month, with no dates in the memories: it reads everything in one large task, reads a memory written yesterday and one unread for a year alike, and leaves an ended memory in force for up to a month.
- The retro, every 48 hours, fixing the flagged memories: a retro proposes and Daniel decides each proposal, its planner sits in the team's own worktree and cannot check another project's memories against that project's code, and it has no way to apply a change.
- Removing an ended memory with no review: a wrong end would delete a right memory unseen, and a live session that loaded the memory keeps it until a finding tells it otherwise.
- Asking every writer for the end and the word in its role prompt: it costs standing text in every session, and holds only while each remembers.
