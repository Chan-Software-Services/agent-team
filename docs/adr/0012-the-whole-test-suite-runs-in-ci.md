---
layer: implementation
kind: adr
describes: [tests/run, .github/workflows/ci.yml]
verified: 2026-12-03
sources: [memory/coordinator/agent-team-design-decisions.md]
status: superseded by 0027
---

# The whole test suite runs in CI on free runners, never on the machine

The suite takes long enough that running it on the machine holds the CPU that live workers need, and several workers running it at once slow each other down.
GitHub's billing stays off, and this repository is public, so its Actions runners cost nothing.

The whole suite runs in CI, on GitHub's free runners, for every head that is checked.
On the machine, a worker runs only the checks its own change touches: the shellcheck of the scripts it changed and the test files it wrote or changed, each alone.
Where a project's CI is not free, local checks are preferred instead.

## Consequences

- `tests/run` runs every part of the suite, and `.github/workflows/ci.yml` runs it on GitHub's runners, the bats files split across the `test-shards` jobs.
- A builder's brief names the tests it runs locally and leaves the rest to CI on its branch's head.
- A check that only the machine can run, such as one that reads the real records, belongs in `team-doctor`, not in the suite.
