---
layer: implementation
kind: adr
describes: [crates/team-model/src/lifecycle.rs, crates/team-model/src/plan.rs, bin/lib/lifecycle.json]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# Typed machines: every stateful thing has a table the engine checks

A task's phase, a worker session's state and the items that wait on someone were each inferred by rules spread over the scripts that read them, so each reader could infer a state differently, and nothing refused a transition no rule meant to allow.

Every stateful thing is a typed machine, stored or derived: its states and the events that move it are a table in `team-model`.
The engine checks each append against the table, and replay checks the whole ledger against it, so a state is computed one way and an event the table forbids is refused before it is a fact.

This is the second of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out a state that each reader infers its own way, and a transition no table allows.
- The machines and their tables are [The machines](../rust-core.md#the-machines) in `docs/rust-core.md`.
