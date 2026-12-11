---
layer: implementation
kind: adr
describes: [crates/teamd/src/main.rs, crates/teamd/src/session.rs, crates/team-api/src/paths.rs, crates/team-api/src/staging.rs]
verified: 2026-12-11
sources: [T767 Q31]
status: accepted
---

# The workspace is unix-only until Windows is planned, and `teamd`'s `main.rs` is its one composition root

The team runs on Linux and macOS, and the platform port names its terms so that a Windows adapter could be written.
Code that only a unix has, and code that picks by operating system, had still spread outside the platform's adapters, and no document said whether that was allowed.
Routing every such site through the platform port, or adding a small crate that picks the platform, would be work for a system nobody plans to run yet.

The workspace is unix-only until Windows is planned.
[ADR 0003](0003-a-port-for-every-outside-system.md) stands: `team-core` and `team-model` are still to reach the machine through a port alone.
What only a unix has may be used directly in the binaries, in the adapters, with the code the platform adapters share in `team-platform`, and in `team-api`.
`teamd`'s `main.rs` is `teamd`'s one composition root, the place that picks the operating system's adapter and hands it on.

## Consequences

- `crates/teamd/src/session.rs` is to take the platform `main.rs` built, and today still picks an adapter itself.
- The door's runtime directory is to be passed to it in its unit's environment, as `TEAM_RUNTIME_DIR`, so that `team-api`'s paths need no `cfg`; today `crates/team-api/src/paths.rs` still picks by operating system, as `crates/team-api/src/staging.rs` does for the flags it opens a directory with.
- `team`, a binary of its own, picks its adapter in its own `main.rs`.
- Planning Windows starts by finding every use of what only a unix has, since the port does not hold them all.

## Considered and rejected

- Every operating system's difference through the platform port now: it widens the port for one system's benefit before that system is planned.
- A small crate that picks the platform: one more crate to hold a few lines.
- An exemption for `team-api`'s paths alone: it leaves the other sites unexplained.
