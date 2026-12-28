# agent-team

A team of Claude Code sessions that plans, builds, reviews and ships software changes.
A coordinator session talks to its owner on Discord and turns each request into a task.
An assistant session beside it, in a Discord channel of its own, walks the owner through manual steps and runs quick research spikes, handing anything that needs a task to the coordinator.
Each task gets one background session per role (planner, builder, reviewer, ops), each in its own git worktree, briefed by the coordinator and reporting back to it.
A topic, a long read-only design or research conversation the assistant starts on its owner's word, is a task with one session of its own, which talks with the owner in a Discord thread of its own and reports back to the assistant.
The ledger, an append-only file of every task's events, is the record of what happened and the state every command reads.

This repository holds the code: the `team-*` commands, the role prompts, the sessions' settings and hooks, the toolkits and the tests.
`CLAUDE.md` holds the rules every change keeps, and `LAYOUT.md` says where things live.

## A reference, not a product

This is Daniel's own setup, published as a reference, without support.
It names Daniel's Discord server, 1Password vault and GitHub repositories, and it is not made to run for anyone else as it is.
Read it, borrow from it, fork it; issues and pull requests may go unanswered.

## Two repositories

The team runs from two checkouts on each machine:

- **The code**, this repository (`Chan-Software-Services/agent-team`, public), checked out at `~/agent-team`, with the tasks' worktrees under it.
- **The team home**, a private repository of records (`Chan-Software-Services/agent-team-records` for Daniel), checked out beside it at `~/agent-team-records` and named in `~/.config/agent-team/home`.

The scripts depend on the team home holding:

| Path | What it holds |
| - | - |
| `ledger.jsonl` | Every task's events, one JSON object per line, each checked against `bin/lib/ledger-contract.json` |
| `projects.toml` | The project registry: each project the team works on, its repository, checkout, base branch and delivery; `team project`'s help documents every key |
| `tasks/` | Each task's plan, briefs and archived scratch |
| `projects/` | Each project's planning |
| `memory/` | The Claude Code auto memory each project shares across machines, and the coordinator's and the assistant's |
| `machine/` | What a machine needs beyond the code: the shared Claude user config (`machine/claude/`) and the list of secret files to restore from 1Password (`machine/secrets.json`) |
| `manual-steps.md` | The steps only the owner can take, which the assistant keeps |
| `assistant/` | The assistant's hand-offs with the coordinator, its list of the steps it promised and the commands it watches, its research reports, the schedule of the digest posted in its channel and its stow note |

`bin/lib/team.sh`'s header says how the scripts find it.

## Requirements

- Arch Linux or macOS.
- On each host, an OS account of the team's own with no administrator right (`sops/own-user.md`).
- Bash 5, jq and Python 3.11 or later.
- Claude Code, and the other tools `bin/lib/tools.lock` pins (`team-doctor` checks each one and prints its install command).
- Docker with Compose, for `team-stack`, which runs a project's Docker stacks for its tasks (`sops/docker.md`), and for the toolkit tests, which also need Node.js and Google Chrome or Chromium (the frontend toolkit's, run headless), and whose prototyping host tests run each of Playwright's pinned browsers that `toolkits/frontend/scripts/proto install` has fetched; the learning-media toolkit's video tests also use `ffmpeg` and Manim where installed, and skip those cases without them.

## Tests

`tests/run` runs shellcheck on every shell script, the bats suite (bats-core is vendored), the toolkit tests and the Rust check of the Cargo workspace.
`tests/run shellcheck`, `tests/run bats`, `tests/run toolkits` and `tests/run rust` run one part each.
`tests/run bats --changed` runs only the bats files reached by the changes since `origin/dev`, committed or not, and `--list` after it prints them and runs none.
`tests/run shellcheck --changed` checks only the shell scripts those changes touch, the scripts that source them and each with a source command or trap its rule cannot read when a changed file's name stands near it (every script when `.shellcheckrc` changed), less, unless `CI=true`, each whose check passed on this machine with neither it, a file that rule follows for it, `shellcheck`'s version, its flags, `SHELLCHECK_OPTS` nor the settings file changed since, and `--list` after it prints every script picked, those left out of the check too, and checks none.
All but `tests/run rust`, `tests/run shellcheck` with two scripts or fewer to check and a `--list` wait their turn for the machine's heavy-run lock (`bin/team-heavy`), so two suites never overlap.
`tests/run rust` and that short `shellcheck` take no lock: each is a test run, which starts once the machine's free memory admits it (`sops/resources.md`, "Admission").
The suite runs the real scripts in a sandbox with a temporary home, stubs for every outside service and a team home of fixtures, so it needs no records and reaches no real service.

Each worktree builds Rust into its own `target/`, which the dev profile keeps small and `team-janitor disk` trims past a cap (`sops/disk.md`), but takes `teamd`, `team` and `door-discord` ready built when the machine's store holds the primary checkout's build of the same sources, toolchain and settings (`bin/lib/teamd.sh`).

## License

Apache License 2.0; see `LICENSE`.
The vendored bats-core in `tests/vendor/bats-core/` keeps its own license.

## For Daniel

The team runs on each host in an OS account of its own, with no administrator right: make it first, as `sops/own-user.md` says.

To set up a machine as a host, open `claude` in that account, in any folder, with only Claude Code installed, and send:

> Set up this machine as a host for my agent team. The code is github.com/Chan-Software-Services/agent-team, which is public, and the team home is github.com/Chan-Software-Services/agent-team-records, which is private: install gh, sign me in to GitHub with it, clone the code to ~/agent-team and the team home to ~/agent-team-records, write agent-team-records to ~/.config/agent-team/home, then follow ~/agent-team/SETUP.md.

From there `SETUP.md` drives the setup and asks for each step that is yours.
Say "set up as host" again in a later session to pick up where it stopped.
