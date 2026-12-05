---
layer: implementation
kind: adr
describes: [crates/team-model/src/lease.rs]
verified: 2026-12-05
sources: [T716]
status: accepted
---

# The lease record in Rust stays wire-compatible with `lease.json`, and adds only the optional anchor

The lease lives in `lease.json` on origin's `lease` branch, and the two machines move to the Rust lease one at a time, so for a while one machine's checkout still reads the record with `jq`.
A new shape would fence that machine on a record it could not read, or let it write one the other could not.

So `team-model`'s `Lease` reads and writes the fields `lease.json` has, `holder`, `epoch`, `state`, `taken_at`, `renewed_at`, `ttl_minutes` and `stolen_from`, by the same names and in the same order.
Its one new field, `anchor`, the ledger's line count and chain head, is optional: written only when it is set, and read as unanchored when it is missing.

## Consequences

- A lease the bash wrote parses and serializes back byte for byte, which `crates/team-model/tests/lease.rs` checks.
- An unanchored lease reads as the empty anchor, which every ledger extends, so a take passes until the first checkpoint that pushes or the first anchored release after the move anchors it.
- A later field is added the same way, optional and skipped when unset, while any checkout still reads the record with `jq`.
