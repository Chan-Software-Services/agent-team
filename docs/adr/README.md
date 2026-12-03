# Architecture decisions

The team's decisions that reach across its code, each in a file of its own, read before a plan and checked by `tests/adr.bats`.
Every file here but this one is an ADR, named `NNNN-kebab-title.md`.

An ADR records one decision that clears a three-part bar: it is hard to reverse, it is surprising without its context, and it settled a real trade-off.
A decision that fails the bar lives where it applies: a script's header, `docs/rust-core.md`, or a line of `CONTEXT.md`.

## The format

```
---
layer: implementation
kind: adr
describes: [<each path it governs, a file or a directory ending in />]
verified: YYYY-MM-DD
sources: [<ids, as strings>]
status: accepted | proposed | superseded by NNNN
---

# <the decision as a sentence>

<the context, the decision and why, in a few sentences>

## Consequences            (optional)
## Considered and rejected (optional)
## Superseded              (optional)
```

- `describes` names the code the decision governs most, each path still in the repository.
- `verified` is the day the author last read the ADR against that code.
- A source is a hand-off or task id, with the answer's own label where one holds several (`H271 Q1`, `T680 churn-2`), or a path in the team home (`memory/coordinator/agent-team-design-decisions.md`).
- An ADR quotes nobody, and holds no Discord id, no address and no name but Daniel's, since this repository is public.
- Each sentence is on its own line.

## Numbers and superseding

Numbers are taken in order from 0001 and never reused.
A decision that changes an ADR is a new ADR, whose `## Superseded` section links the one it replaces; the old one stays, its `status` set to `superseded by NNNN`.
A decision of `docs/rust-core.md`'s decisions index may have its home in an ADR, as that doc's "How it is kept" says.

## Decisions

- [0001: One log: the ledger is the only truth](0001-one-log.md) - every other store is a projection replay rebuilds, or a metric declared outside the truth
- [0002: Typed machines: every stateful thing has a table the engine checks](0002-typed-machines.md) - stored or derived, checked on every append and by replay
- [0003: A port for every outside system: the core names no OS, harness, door or host](0003-a-port-for-every-outside-system.md) - adapters and a fake behind each port, no product's name in a kind or a field
- [0004: Authority is verified, never granted: only Daniel's attested words grant](0004-authority-is-verified-never-granted.md) - tiers, taint, guards and a judged check only narrow
- [0005: Effects are claimed and settled: a crash never leaves an effect unknown](0005-effects-are-claimed-and-settled.md) - a claim before, a settle after and a reconciliation, under an idempotency key
- [0006: Each rule is stated once: one home, every other mention cites it](0006-each-rule-is-stated-once.md) - a table that can be generated is, and no decision is restated
- [0007: Confinement is the boundary: a guard reading a command's text is a speed bump](0007-confinement-is-the-boundary.md) - what a session can reach is what its confinement lets it reach
