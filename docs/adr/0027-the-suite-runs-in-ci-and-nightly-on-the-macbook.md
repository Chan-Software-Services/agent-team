---
layer: implementation
kind: adr
describes: [tests/run, .github/workflows/ci.yml, bin/lib/nightly-suite]
verified: 2026-12-11
sources: [memory/coordinator/agent-team-design-decisions.md, T767 Q18, T780 Q1]
status: accepted
---

# The whole test suite runs in CI on free runners, and on the machine only as the MacBook's nightly run

The suite takes long enough that running it on the machine holds the CPU that live workers need, and several workers running it at once slow each other down.
GitHub's billing stays off, and this repository is public, so its Linux runners cost nothing.
CI runs none of the bash suite on macOS, so a script that fails only there is found by nobody while the MacBook holds the team.

The whole suite runs in CI, on GitHub's free runners, for every head that is checked.
On the machine, a worker runs only the checks its own change touches: the shellcheck of the scripts it changed and the test files it wrote or changed, each alone.
One run is the exception: the bats suite on the MacBook, once a night, only while it holds the team, under the heavy-run lock and a time limit.
Where a project's CI is not free, local checks are preferred instead.

## Consequences

- `tests/run` runs every part of the suite, and `.github/workflows/ci.yml` runs it on GitHub's runners, the bats files split across the `test-shards` jobs.
- A builder's brief names the tests it runs locally and leaves the rest to CI on its branch's head.
- `bin/lib/nightly-suite` is the only other thing that runs the suite; its failure is an item for the coordinator and holds no merge.
- A check that only the machine can run, such as one that reads the real records, belongs in `team-doctor`, not in the suite.

## Considered and rejected

- The bash suite on a GitHub macOS runner: Daniel allows one macOS job, the Rust check.
- A run on every merge while the MacBook holds the team: it would hold the machine's CPU through the working day.

## Superseded

[0012](0012-the-whole-test-suite-runs-in-ci.md), which allowed no run on the machine.
