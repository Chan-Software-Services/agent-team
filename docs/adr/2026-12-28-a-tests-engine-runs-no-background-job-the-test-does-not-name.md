---
layer: implementation
kind: adr
describes: [crates/teamd/src/background.rs, crates/teamd/src/service/serve.rs]
verified: 2026-12-28
sources: [T1140, T1147]
status: accepted
---

# A test's engine runs no background job the test does not name, and the shipped program runs every job of the one list

`teamd` does much by itself: it watches the lease, keeps the inbox and the queue, sends notices and finishes what an earlier run left.
In a test each of those runs beside what the test does, and a test failed in CI because the lease watch wrote over a file the test had just written.
Switches for single jobs, added when one of them got in the way, left the others running and every new job on in every test.

So each background job the engine runs as a task is an entry of one list, which starts it and says what a stop does with it.
The shipped program asks for all but what its flags leave out, and a test that starts the engine inside itself asks for what it names, so a new job runs in the program, and in an engine inside a test only once that test names it or asks for every job.
`tests/rust-tree-rules` refuses a line that starts a task or a thread above its file's count in `tests/rust-tree-exceptions`, but does not see a start called on a runtime, a handle or a `JoinSet`.

## Consequences

- A test that relies on a job says so by naming it.
- A clash between two jobs shows only where both run, so a few tests run every job at once and assert only what always holds.
- The real program has no way to turn off a job that has no flag, so a test on it still runs those.

## Considered and rejected

- Every job on in tests, with each test guarding against the ones that bother it: the failure comes back with each new job.
- A flag of the shipped program for each job: flags that only tests use, in what users run.
- Clippy's `disallowed-methods` for the check: one config holds the whole workspace, and the rule is about one crate.
