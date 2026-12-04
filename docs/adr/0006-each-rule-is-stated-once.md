---
layer: implementation
kind: adr
describes: [docs/rust-core.md, CONTEXT.md, tests/rust-core-doc.bats]
verified: 2026-12-03
sources: [H271 Q1]
status: accepted
---

# Each rule is stated once: one home, every other mention cites it

The Rust core's design doc had grown five rounds of amendments, with decisions kept in three trackers and the same decision copied in four places.
A change reached some copies and not others, so the doc came to contradict itself.

A rule or a decision has one home, and every other mention cites it: a decision by its hand-off or task id, a rule of the registry by its rule id, a term by its glossary entry, an ADR by its number.
A table that restates data is generated from its source or checked against it, never kept as a hand copy.

This is the sixth of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out a restated decision and a hand-kept copy of data.
- How `docs/rust-core.md` keeps its citations, tables and decisions index is its [How it is kept](../rust-core.md#how-it-is-kept).
