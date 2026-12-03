---
layer: implementation
kind: adr
describes: [crates/team-model/, crates/team-core/, bin/lib/ledger.jq]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# One log: the ledger is the only truth

The team's state grew in many stores: the ledger, a separate sessions log, hand-offs, topics, drill records and state files that nothing could rebuild.
Each store had its own writer and its own idea of what had happened, so two readers could disagree about one fact, and a store lost on one machine could not be rebuilt on another.

The ledger, one append-only log, is the only truth.
Every other store is a projection that replay rebuilds from it, or a metric declared outside the truth, which nothing decides on.

This is the first of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out a second log, a state file that cannot be rebuilt from the ledger, and a second writer.
- How the ledger is appended to and read is [The record](../rust-core.md#the-record) in `docs/rust-core.md`.
