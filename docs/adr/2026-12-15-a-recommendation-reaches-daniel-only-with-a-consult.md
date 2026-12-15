---
layer: implementation
kind: adr
describes: [claude/agents/consultant.md, crates/team-model/src/consult.rs, crates/teamd/src/consults.rs, bin/team-assistant]
verified: 2026-12-15
sources: [H390, T830 Q1]
status: accepted
---

# A recommendation reaches Daniel only with a consult: a tool-less subagent's verdict on a packet that hides the author's pick, recorded by its harness's hook

An agent asked "are you sure?" tends to change its answer with no new fact, since the session judging the recommendation is the one that made it.
A fresh context is enough to break that: the consultant is a subagent with no tools and no instruction files, given only a packet of the question, its options or a claim and its negation, and the evidence quoted with its source, never the author's pick.
It is a subagent, not a worker session as ADR 0010 asks of workers, because it does no work: with no tools it reaches nothing, so there is nothing to confine, watch or stop apart from its parent.
Its record is written by a hook of its own definition when it stops, through `teamd`, so the author never writes it, and the scripts that carry a recommendation to Daniel refuse one without a valid record, compute holds, split or reversed themselves, and refuse a record cited before for another answer.

## Consequences

- A chat reply cannot be gated; the role's rule covers it, and an audit finds a missing consult.
- Until step 8 a session can forge a record by running the hook's command, as it can forge a report.
- The consultant's text is code, reviewed in a PR and installed on every machine by `team-config apply`.

## Considered and rejected

- A `team consult` runner that starts the consultant and writes the record: the hook sees the agent's type, transcript and last message, so a runner adds a second way to start it and nothing more.
- The definition and the skill in the team home's `machine/claude/`: records no PR reviews and CI cannot test, which would let the consultant's wording drift from the code that parses its verdict.
- Telling the consultant the author's pick in a choice: it anchors the judgment the consult exists to make free.
