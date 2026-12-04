---
layer: implementation
kind: adr
describes: [crates/team-model/src/effect.rs]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# Effects are claimed and settled: a crash never leaves an effect unknown

The team acts on outside systems: it posts to Discord, pushes and merges on GitHub, starts sessions and stacks.
A crash between the act and its record left nobody knowing whether it had happened, so a rerun either did it twice or never did it.

Every outside effect has a claim before it, recorded in the ledger under an idempotency key, and a settle after it, recording what happened.
A claim with no settle is reconciled, so a crash between the two leaves a known question to resolve, never a guess.

This is the fifth of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out an action whose crash leaves nobody knowing whether it happened.
- The effect events, retries and the reconciler are [Effects and failure](../rust-core.md#effects-and-failure) in `docs/rust-core.md`.
