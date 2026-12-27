---
layer: implementation
kind: adr
describes: [crates/team-model/src/authority.rs, crates/teamd/src/asks.rs]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# Authority is verified, never granted: only Daniel's attested words grant

Authority had grown in pieces, each added by a different round: attestations, action tiers, taint, guards, a model-judged check and buttons that answer a permission request.
With no shared rule, a button answer could grant with no attestation behind it, and a judged check could allow what the rules had not.

Only Daniel's attested words grant.
Every other mechanism, tiers, taint, guards and the judged check, can only narrow what a grant allows: refuse it, or escalate it to Daniel.

This is the fourth of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out a model, a door, a button or a session that grants.
- The attestations and their validity rules are [Authority](../rust-core.md#authority) in `docs/rust-core.md`.
