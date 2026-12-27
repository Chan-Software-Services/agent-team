---
layer: implementation
kind: adr
describes: [crates/comment-check/, .github/workflows/comment-check-release.yml, bin/lib/tools.lock, comment-check.toml, comment-check-baseline.json]
verified: 2026-12-11
sources: [H291, T763 Q1, T763 Q2]
status: accepted
---

# Each repository's comments are judged by a pinned release of `comment-check`, never by the build of the change being judged

The comment checker lives in agent-team's Cargo workspace, but agent-team's own CI could run it from source, as it builds `teamd`.
A check built from the pull request it judges can be weakened by that pull request: a narrower walk or a longer allowlist passes itself.
Every other repository downloads the checker anyway, so a pinned release is the one form every repository can run.

So `comment-check` is a crate that depends on no member of the workspace, a workflow publishes each version raised on `dev` as a release with one archive per platform and their SHA-256, and every repository, agent-team included, runs the release its pin names: agent-team's pin is in `bin/lib/tools.lock`, which its CI and both machines install from.
A change to the checker is tested by its own tests in the PR that makes it, and judges code only once released and pinned.

## Consequences

- A change to the checker reaches a repository's CI in two PRs: the change with its version raised, then the pin.
- The machines run the same binary as CI, installed by `team-bootstrap` and checked by `team-doctor`, so a pin bump is a setup step on each machine.

## Considered and rejected

- Building the checker from source in agent-team's CI: one PR fewer per change, but the change would judge itself, and agent-team would run a different binary from every other repository.
