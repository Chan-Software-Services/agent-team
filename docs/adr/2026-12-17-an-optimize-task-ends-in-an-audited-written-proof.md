---
layer: implementation
kind: adr
describes: [crates/team-model/src/proof.rs, crates/team-model/src/lifecycle.rs, bin/lib/team.sh, templates/proof.md]
verified: 2026-12-17
sources: [H390, T895 Q1, T895 Q2, T895 Q3]
status: accepted
---

# An optimize task ends in a written lower-bound proof in the project's docs, audited by a consult bound to the proof's blob

Daniel asks for some work to be optimized to its limit, and for a proof when it cannot go further.
A benchmark that stopped improving shows only that the tries stopped working, so the task's deliverable is a written lower bound under a cost model stated in the plan Daniel approved, with the measurement achieved and the gap.
The proof is a file under the project's `docs/proofs/`, in a fixed shape whose frontmatter names the code it covers, so it outlives the task and every later review of that code is asked whether it still holds.
Its audit is a consult whose packet, which `team proof packet` writes, states a fixed claim naming the proof's path and its git blob at the PR head and quotes the proof whole, and the merge gate takes only a record whose claim is that claim and whose quote is the blob's bytes, so the consultant judged exactly the bytes that merge, and an edit after the audit needs a new one.
The merge gate is in the scripts that carry a PR to its merge, `team-next`'s checks wait and `team-merge`, and only Daniel approves an optimize plan, since the metric and the model are theirs to accept.
An optimize task opens only on a message of Daniel's asking for it, read back from Discord, since the path is theirs to start and never a standing rule.

## Consequences

- A change to code a proof covers is reviewed against the proof, and one that breaks it updates the proof and audits it again, or changes course.
- A proof changed by any task, not only an optimize one, merges only with a bound audit, so no bound changes unjudged.
- An audit that holds lets the PR merge on the approved plan where the default word holds; a split or reversed one goes to Daniel side by side.
- Until step 8 a session can forge a consult record as it can forge a report, as the consult ADR says.

## Considered and rejected

- A machine-checked proof by default for every optimization: it costs a formal model of the code each time; a change that skips data before it is read plans one, as [ADR 2026-12-25-a-change-that-skips-data-plans-a-machine-check](2026-12-25-a-change-that-skips-data-plans-a-machine-check.md) says, and Daniel asks for one when they want it elsewhere.
- Binding the audit by the time of the proof's last change, as a plan ask binds the plan's files: a branch's file times say nothing of what merges, and the blob does.
- Matching an audit by a `<path>@<blob>` token in its claim alone: a claim of any wording holding the token would pass, and the packet could quote other bytes; the gate takes only the fixed claim and a quote equal to the blob's bytes.
- Proofs in the team home: a proof is about a project's code and must be read by whoever changes that code, in the project's own repository.
