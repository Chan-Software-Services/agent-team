---
layer: implementation
kind: adr
describes: [crates/team-model/src/lease.rs, crates/team-core/src/lease.rs]
verified: 2026-12-11
sources: [T767 Q15]
status: accepted
---

# A machine judges a lease stale from its own readings, never from the holder's clock

A lease was stale when its `renewed_at`, written by the holder's clock, was over an hour behind this machine's clock, or more than a minute ahead of it.
So two clocks that disagree could show a live holder as one to take over, and no allowance for skew fits both a clock that is ahead and one that is behind.

So each machine counts, in its own `probe.json`, how long it has seen the same lease commit on origin, and a held lease is stale once that count passes the TTL.
A renewal is a new commit, so the same commit proves no renewal.
Each reading adds the time since the one before, 180 seconds at most and never less than nothing, so a jump of this machine's own clock cannot make a live holder stale.

## Consequences

- A machine that has just started watching reads a dead holder as fresh until it has watched for an hour; a steal, typed on a terminal, never waits for that.
- The count survives a restart of `teamd` in `probe.json`, and starts from nothing when that file is missing, unreadable or an older build's.
- `renewed_at` is still shown to a person, as the holder's own stamp, and a holder still renews its own lease when that stamp is ahead of its clock.

## Considered and rejected

- A wider skew allowance: it trades a live holder called stale for a dead one called fresh, and bounds neither.
- The time this machine first saw the commit: one jump of its own clock makes a live holder stale.
