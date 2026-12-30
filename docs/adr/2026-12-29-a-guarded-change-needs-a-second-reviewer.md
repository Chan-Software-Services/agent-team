---
layer: implementation
kind: adr
describes: [bin/lib/guarded, bin/team-next, bin/team-merge, templates/briefs/guard-review.md]
verified: 2026-12-29
sources: [T1093 guard-review]
status: accepted
---

# A guarded change merges only once a second, fresh reviewer has passed the same head

No merge waits on Daniel's word, so a change to a guarded path would merge on one model's review.
A loosened guard fails no test, since what would have refused is what changed, and a leaked secret or a run migration is not undone by a revert.
So a change that touches a guarded area gets a guard review: a fresh session that asks only what the change lets through that was refused before, and must pass the head that merges.

It costs a reviewer launch on about three merges in five and some minutes, against the hour the word took.

## Consequences

- A fix after either review needs both passes again on the new head.
- The two reviewers are the same kind of model, so their misses overlap; what the guard reviews find is counted, and the rule goes if they find little.

## Considered and rejected

- One review with a section on guards: it costs almost nothing, and repeats the misreading of a reviewer who misread the change.
  It was the rule until this one was built.
- Nothing more: it leaves a quiet failure to be noticed after the merge.
