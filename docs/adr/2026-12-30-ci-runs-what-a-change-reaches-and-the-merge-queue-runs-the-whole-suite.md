---
layer: implementation
kind: adr
describes: [tests/ci-base, tests/run, tests/toolkit-inward, .github/workflows/ci.yml, bin/lib/nightly-suite, bin/team-heavy, bin/lib/test-names.json]
verified: 2026-12-30
sources: [T767 Q18, T780 Q1, H567, T1128 Q1, T1128 Q2]
status: accepted
---

# CI runs what a change reaches on a branch and a pull request, and the whole suite on the merge queue's trial commit

The whole suite ran in CI for every head that was checked: on a builder's branch, on the pull request after each push, and on the merge queue's trial commit.
For one merge the tests ran about eight times over, and the organization's 20 shared jobs were full, so most of a pull request's wait was for a machine.
A fault has to be caught before `dev` changes, and the trial commit is what `dev` becomes, so the trial commit is the one head that needs every test.
On the machine the suite would hold the CPU that live workers need, and one large test file can cost as much as many small changes together.
GitHub's billing stays off, and this repository is public, so its Linux runners cost nothing but the wait for one.
CI runs none of the bash suite on macOS, so without a run on the MacBook nobody would find a script that fails only there while the MacBook holds the team.

On a builder's branch and on a pull request to `dev`, CI runs the checks the change reaches: the bats files `tests/run bats --changed` picks, every toolkit test when a toolkit changed and else all but those listed as using nothing of the team's outside the toolkits, and shellcheck and the Rust checks on what changed.
On a trial commit it runs every bats file, every toolkit test, every script's shellcheck and the lease's whole spec, and the Rust workspace's checks when a change reaches a Rust path, else its crates' tests alone.
A pull request to `main`, which has no queue, a run by hand that asks for it and any event the rule does not know run everything too.
`tests/ci-base` says which of the two a run is and what it compares with, and a base it cannot read fails the run.
The Rust workspace on a trial commit is an exception: it compares with the commit the queue built on, as the `future-clock` and `data` jobs do there.
No whole suite runs on the machine but one: the bats suite on the MacBook, once a night, only while it holds the team, under the heavy-run lock and a time limit.
On the machine a worker runs the tests its change reaches, by their names, and a check of each script it changed, as `tests/README.md` says.
The team's test tool refuses a run of a whole test file unless it is told why, and keeps the reason.
A project with no CI keeps its own whole-suite run or `local_checks` until it moves to CI-only, as `sops/ci-only.md` says.

## Consequences

- This rests on the merge queue: with the queue off for `dev`, nothing would run every test before a merge, so turning it off means going back to whole runs on pull requests.
  `team-doctor` fails while the queue is off or misses a required check.
  A merge made past the queue by hand has only the picked checks behind it.
- The rule can leave out a test that would fail.
  The trial commit then fails, the queue drops the pull request, and the change takes one more fix and one more run.
- A trial commit names each failed test file the rule would have left out, a script's or a toolkit's.
  When three of twenty merges in a row are held up by one, the rule is too narrow, and branches and pull requests go back to whole runs until it is mended.
- A change to a source the Rust programs are built from, to the library every script loads or to CI's own workflow reaches every bats file.
- A test in a changed file that the worker did not name fails in CI and not before, which costs a round.
- What counts as naming a test is data, one row per test runner, and a runner with no row is not judged.
- `bin/lib/nightly-suite` is the only thing that runs the suite on a machine of the team's; its failure is an item for the coordinator and holds no merge.
- A check that only the machine can run, such as one that reads the real records, belongs in `team-doctor`, not in the suite.

## Considered and rejected

- Every test on every head, as before: a merge cost about 1,350 runner minutes (`docs/proofs/ci-runner-minutes.md`), where one whole run costs about 160.
- Only the test files that name a changed file, on a builder's branch: by the estimate made before this was built it saves 25% of the minutes where this saves 18%, which the proof then measured as 15.9%, but it left out 3 of 35 past failures, and is a second rule to keep.
- A machine-checked proof of the rule: it would show that the rule does what it says, not that what it says is enough, and the trial commit runs every test whatever the rule left out.
- Asking for names in the brief alone: the wording was there, and whole files still ran.
- The bash suite on a GitHub macOS runner: Daniel allows one macOS job, the Rust check.
- A run on every merge while the MacBook holds the team: it would hold the machine's CPU through the working day.

## Superseded

[The whole test suite runs in CI, and on the machine a worker runs only the tests its change reaches, by name](2026-12-26-a-worker-runs-the-tests-its-change-reaches-by-name.md), which had the whole suite run on every head.
