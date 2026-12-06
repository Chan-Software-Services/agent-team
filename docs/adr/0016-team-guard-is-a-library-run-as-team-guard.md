---
layer: implementation
kind: adr
describes: [crates/team-guard/, crates/team-cli/src/guard.rs, bin/team]
verified: 2026-12-05
sources: [T716 team-guard]
status: accepted
---

# `team-guard` is a library crate, run as `team guard`, a subcommand of the `team` binary, not a binary of its own

The guards are hooks a harness and git run before each tool call or git operation, so whatever runs them must start fast, take its inputs on stdin and answer with an exit code.
A binary of its own would be a second build, a second staleness check in the launcher and a second path in every settings file.
The `team` binary already has the launcher `bin/team`, which refuses a stale binary without building, and the process primitive the fence needs to run its command reader.

So `team-guard` is a library, seam `harness`, depending on `team-model` and `serde_json` alone: the guard input contract's reading, the fast path, the checks over a lease verdict, the refusal words and the checks line.
`team-cli` holds its world, the reads of the local records and the command reader's run, and runs it as `team guard fence`, which the settings' hooks call through `"@TEAM_CODE@/bin/team" guard fence`.
Step 8's guards land in the same library, under the same subcommand.

## Consequences

- A guard's logic is tested in `team-guard` with no I/O, and its world in `team-cli`.
- A hook that meets a stale or missing `team` binary blocks with exit 2, as any guard that cannot decide does.
- A guard is named in reports and the guard corpus by its first three words, `team guard fence`.
