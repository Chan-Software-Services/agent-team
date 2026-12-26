---
layer: implementation
kind: adr
describes: [templates/briefs/path/optimize/, templates/proof.md, bin/team-brief]
verified: 2026-12-25
sources: [T1067, T1073]
status: accepted
---

# An optimize task whose change skips data before it is read plans a machine-checked proof beside its written one

A change that skips data before it is read (a filter, an index, a kept answer) is safe only while its skip rule is right, and a wrong rule changes an answer with nothing to show it.
A trial checked such a filter with Lean: it proved that the filter leaves the answer unchanged, which tests show only for the inputs they hold.
So the plan of such an optimize task has a machine-checked proof as a ticket of its own, which Daniel can strike when they approve the plan, beside the written lower bound of [ADR 2026-12-17-an-optimize-task-ends-in-an-audited-written-proof](2026-12-17-an-optimize-task-ends-in-an-audited-written-proof.md).
Any other optimize task has none unless Daniel asks.
The checker is unpacked in the session's own temporary directory and deleted when the check ends, only on Daniel's yes, which names it and its size.
The proof records the git blob of each file it models and covers those files and its formal source, so a later change to one is reviewed against it: the check is run again, or its section and source are removed in the same PR.

## Consequences

- In the trial the check took about 50 minutes of build and 1,300 lines of source, and its tool was 661 MB to download and 3.3 GB unpacked.
- A later change to a modelled file runs the check again or removes it, and either edits the proof, so it takes a fresh audit.
- The reviewer compares the recorded blobs by hand, and judges what the model and its tie leave out, which no checker does.

## Considered and rejected

- A machine check for every optimization: most cannot change an answer unseen, so a formal model of their code buys little.
- A machine check only on Daniel's ask: the changes where a wrong rule hides are the ones Daniel would not know to ask about.
- A CI job that runs the checker: each run would fetch and unpack the whole tool.
- A script that compares the recorded blobs: the reviewer does it until a second such proof exists.
