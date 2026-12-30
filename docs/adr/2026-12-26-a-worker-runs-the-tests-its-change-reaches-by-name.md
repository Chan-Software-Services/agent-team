---
layer: implementation
kind: adr
describes: [tests/run, .github/workflows/ci.yml, bin/lib/nightly-suite, bin/team-heavy, bin/lib/test-names.json]
verified: 2026-12-26
sources: [T767 Q18, T780 Q1, H567]
status: superseded by 2026-12-30-ci-runs-what-a-change-reaches-and-the-merge-queue-runs-the-whole-suite
---

# The whole test suite runs in CI, and on the machine a worker runs only the tests its change reaches, by name

The suite takes long enough that running it on the machine holds the CPU that live workers need, and one large test file can cost as much as many small changes together.
GitHub's billing stays off, and this repository is public, so its Linux runners cost nothing.
CI runs none of the bash suite on macOS, so a script that fails only there is found by nobody while the MacBook holds the team.

The whole suite runs in CI, on GitHub's free runners, for every head that is checked.
On the machine, a worker runs the tests its change reaches, by their names, and a check of each script it changed.
The team's test tool refuses a run of a whole test file unless it is told why, and keeps the reason.
One run of the suite on a machine is the exception: the bats suite on the MacBook, once a night, only while it holds the team, under the heavy-run lock and a time limit.
A project with no CI keeps its own whole-suite run or `local_checks` until it moves to CI-only, as `sops/ci-only.md` says.

## Consequences

- A test in a changed file that the worker did not name fails in CI and not before, which costs a round.
- What counts as naming a test is data, one row per test runner, and a runner with no row is not judged.
- `tests/run` runs every part of the suite, and `.github/workflows/ci.yml` runs it on GitHub's runners, the bats files split across the `test-shards` jobs.
- `bin/lib/nightly-suite` is the only other thing that runs the suite; its failure is an item for the coordinator and holds no merge.
- A check that only the machine can run, such as one that reads the real records, belongs in `team-doctor`, not in the suite.

## Considered and rejected

- Asking for names in the brief alone: the wording was there, and whole files still ran.
- The bash suite on a GitHub macOS runner: Daniel allows one macOS job, the Rust check.

## Superseded

[0027](0027-the-suite-runs-in-ci-and-nightly-on-the-macbook.md), which let a worker run each test file it touched whole.
