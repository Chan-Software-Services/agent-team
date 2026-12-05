---
layer: implementation
kind: adr
describes: [bin/lib/fence_rules.py, crates/team-cli/src/guard.rs]
verified: 2026-12-05
sources: [T716]
status: accepted
---

# Until Rust step 8, `team guard fence` reads a command's classes through `bin/lib/fence_rules.py`, and no shell reader is ported to Rust

The fence must read a Bash command the way `command-guard` does, or a spelling one reads as harmless and the other as a push would let a fenced machine push.
Both read the shell through the same Python readers, and step 8 replaces them with confinement, which needs no shell reading at all.
A Rust port of the readers, `fence_rules.py` and the 2,000 lines of `command_text.py` under it, would be written to be deleted, and would be a second reading that could drift from the first.

So `team guard fence` decides in Rust but takes a command's classes from `python3 -I bin/lib/fence_rules.py`, run through the process primitive bounded at 10 seconds.
A Bash command none of whose words can spell `gh`, `push` or `team-` passes on the fast path before the reader runs.

## Consequences

- A reader that fails, hangs past the bound or prints what the guard cannot read makes the guard refuse, naming the reader's error.
- `fence_rules.py`'s port map row is step 8's, and [ADR 0014](0014-guard-fixes-close-only-real-security-holes-until-step-8.md) still bounds the fixes made to it.
- This decision ends when step 8 of `docs/rust-core.md`'s [order of work](../rust-core.md#the-order-of-work) replaces the readers with confinement.
