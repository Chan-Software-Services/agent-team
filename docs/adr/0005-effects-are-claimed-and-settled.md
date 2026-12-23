---
layer: implementation
kind: adr
describes: [crates/team-model/src/effect.rs, crates/teamd/src/posts.rs]
verified: 2026-12-22
sources: [H271 Q1, H495]
status: accepted
---

# Effects are claimed and settled: a crash never leaves an effect unknown

The team acts on outside systems: it posts to Discord, pushes and merges on GitHub, starts sessions and stacks.
A crash between the act and its record left nobody knowing whether it had happened, so a rerun either did it twice or never did it.

Every outside effect but one, [below](#the-one-exception), has a claim before it, recorded in the ledger under an idempotency key, and a settle after it, recording what happened.
A claim with no settle is reconciled, so a crash between the two leaves a known question to resolve, never a guess.

This is the fifth of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## The one exception

The release line of a handoff has no claim and no settle: the post in #assistant, in the thread that asked when there is one, that `teamd` makes once the machine has released the lease.
The reason is that a machine that has released the team writes no more to the ledger, so neither can be recorded.
The cost is that a crash right after posting leaves nothing on record, and a rerun could post it twice.
Daniel granted this exception on 2026-12-22.

## Consequences

- It rules out an action whose crash leaves nobody knowing whether it happened, but for the release line above.
- The effect events, retries and the reconciler are [Effects and failure](../rust-core.md#effects-and-failure) in `docs/rust-core.md`.
