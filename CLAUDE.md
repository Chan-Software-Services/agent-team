# The agent team's code

This repo is the code of Daniel's agent team: the scripts that run a task's life, the prompts and settings each session starts with, the hooks, the toolkits and the tests.
The team's records live in the team home, a private repository of their own (see "The team home").

Before locating where something lives, or when adding, moving or removing a path, read `LAYOUT.md`: a line for each directory and each file that needs saying, and the team home's table; a new path that no line there covers gets its line in its PR.
Before writing or changing a test, a test helper or a CI job, read `tests/README.md`.
The spec's `## Rust core` section, the lines of `docs/rust-core.md` and the change agree: the change lands where the section says, and the PR changes each line of that doc it makes false, as for a script, a ledger event kind or a config file it adds, renames or removes.

## The team home

The team home is the records the scripts read and write: a git checkout of a private repository of its own, never part of this repo.

## Script conventions

- Bash 5 (the library refuses older), `set -euo pipefail`, then the library: `source "$(dirname "${BASH_SOURCE[0]}")/lib/team.sh" "$@"`; `bin/lib/team.sh`'s header lists what it provides.
- The header (the comment block under the shebang) is the script's usage and its `--help`, which the library prints; exact commands live there and nowhere else.
- `TEAM_HOME` is not exported, so pass it to a sibling script explicitly.
- The code checkout is the directory above `bin/` (`~/agent-team`): code (roles, settings, templates, plugins, hooks, toolkits) comes from the script's own checkout, never from the team home.
- Scripts and tests run on Linux and macOS, where `bin/lib/platform.sh` puts Homebrew's GNU tools first on `PATH`, so GNU forms are fine and BSD-only ones are not; CI runs no part of the suite on macOS, only the Rust check, so a failure that only macOS shows is seen only when the suite runs on a Mac.
- A temporary file or directory is made with `team_mktemp` (`bin/lib/temp-files.sh`), never a bare `mktemp`, and a script's own exit action is set with `team_exit_trap`, never `trap ... EXIT` once the library is sourced, since the library's one EXIT trap removes the files on every end, a signal included, and a script that ends by `exec`, which runs no EXIT trap, calls `team_tmp_clean` first; `tests/repo.bats` holds the first two.
- The ledger changes only through `ledger_append`, which the running `teamd` appends; a new kind or field goes in `team-model`'s table first.
- The registry is read only through `team project`; a new key goes in its key lists (`crates/team-model/src/registry.rs`) and in its `--help` (`crates/team-cli/src/project.rs`), which documents every key.
- A script reaches Discord's API only through `discord_api` and GitHub through `gh`, but for the reviewer App's calls, which go through `review_app_api` and `curl`, since `gh` takes a token only from its environment or its login; and it never prints a secret.
- A script reaches GitHub as the session's login, the worker login when one is named, unless it is the owner's: `use_owner_login` for a script that is the owner's throughout, as `team-merge` is, or `owner_gh` (`with_owner_login` for a bounded call) for one call, all in `bin/lib/github-login.sh`.
