---
layer: implementation
kind: adr
describes: [crates/team-platform/, crates/team-platform-linux/, crates/team-platform-macos/, crates/team-clock/]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# A port for every outside system: the core names no OS, harness, door or host

The team runs on two operating systems, may run on more than one harness, and talks to Daniel through Discord today and other doors later.
Before this decision, event kinds and fields carried one product's name, and the same chat channel was reached three different ways, so each new door or host would have meant reimplementing every path to it.

Each outside system is behind a port: a trait with adapters, one per system, and a fake for tests, each held to one contract suite.
The core and the model never name an operating system, a harness, a door or a host; an adapter maps the port's neutral terms onto its system.

This is the third of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out an event kind or a field named for one product, and a command that asks which system it runs on.
- The ports and their adapters are [Ports and adapters](../rust-core.md#ports-and-adapters) in `docs/rust-core.md`.
