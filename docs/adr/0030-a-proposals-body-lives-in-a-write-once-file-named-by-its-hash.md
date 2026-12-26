---
layer: implementation
kind: adr
describes: [crates/team-core/src/bodies.rs, crates/team-model/src/proposal.rs]
verified: 2026-12-12
sources: [T738 Q2]
status: accepted
---

# A proposal's body lives in a write-once file named by its sha256, and the ledger names that hash

A proposal's body is Markdown of up to tens of kilobytes, edited many times, and the ledger grew from 2.0 MB to 8.4 MB in one month; a body in every event would add about as much again each month.
A body in an ordinary file, though, is a second store a hand can change unseen.

So the ledger holds each proposal's state, its fields and the sha256 of its body, and the body lives in `<team home>/proposals/<sha256>.md`, written once by `teamd` alone, before the event that names it.
An edit writes a new file and logs an event naming its hash, so the ledger names the exact body at every point.
This keeps ADR 0001's single truth: the ledger decides which body a proposal has, and a file is only the bytes a hash already fixes, so a file whose bytes no longer match its name is a detected fault, never another truth.

## Consequences

- A hand edit of a body file is named as a hash mismatch by `team queue check` and in `teamd`'s log, and the body reads as missing until the proposal is amended; nothing repairs it.
- Every body an event ever named stays, since that event keeps naming it; a file no event names, left by a crash between the write and the append or put there by hand, is removed after 24 hours.
- The ledger grows by one line per edit, never by the text.

## Considered and rejected

- The body in each event: the ledger's growth, which Daniel ruled out.
- The body in a mutable file with only its state in the ledger: a second store a hand can change unseen.
