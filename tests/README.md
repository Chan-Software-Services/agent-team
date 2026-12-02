# The tests

The reference for writing or changing a test, a test helper or a CI job.
It holds every rule a test, a test helper or a CI job keeps, with the reasons behind the sandbox, path variable, `wait`, jq include, macOS and hook entry rules, and says how the suite runs, what CI runs and what the sandbox gives a test; `CLAUDE.md` keeps only the conventions every change keeps.
The repo invariants, the byte caps among them, are tests in `tests/repo.bats` and `tests/coordinator-manual.bats`.
Exact commands are in each script's header (`tests/run --help`), and a builder's brief gives the commands that run one test file, and one bats test, from the registry's `changed_tests`.

## How `tests/run` runs

`tests/run` runs shellcheck (CI pins 0.11.0) on every shell script in `bin/`, `tests/`, `servers/` and `toolkits/`, then the whole bats suite, then the toolkit tests, then the Rust check; `tests/run shellcheck`, `tests/run bats`, `tests/run toolkits` and `tests/run rust` run one part each, as the CI jobs do; `tests/run bats --shard <k>/<n>` runs one shard of the bats files, as CI's `test-shards` jobs do, whose `test` job keeps the required id.
`tests/run bats --changed [<base>]` runs only the bats files a change reaches, by the repository's naming, from the paths changed since `<base>` (default `origin/dev`) and in the working tree; its header says which files each path reaches.
`tests/run bats --clock-ahead <days> --touched <base>` runs the bats files changed since `<base>`, those naming a fixture it changed, and `tests/tests-run-clock.bats` when it changed `tests/run`, `tests/shards` or the shim, with the wall clock `<days>` days ahead through `tests/helpers/clockshift.c`, on Linux with `cc`, as CI's `future-clock` job does a year ahead, so a test that will fail on a later date fails in the PR that writes it; a test whose result rests on a clock the shim does not move, such as a file's times, is tagged `# bats test_tags=wall-clock` and not run there.
`tests/run shellcheck --changed [<base>]` checks only the shell scripts among those paths and each script that sources one of them, directly or through another, so a changed library is checked where it is read; it checks nothing, and says so, when the change reaches no shell script, and `--list` prints the scripts and checks none.
`tests/run rust` checks the Cargo workspace in six steps, each printed first as `rust: <step>`, stopping at the first that fails: `cargo fmt --check`, `cargo clippy` with `-D warnings`, `cargo nextest run`, `cargo test --doc`, `cargo-deny check` on `deny.toml` (which fetches the advisory database), and `deny.toml`'s refusal of `tests/fixtures/rust-deny/`, offline; it names a missing `cargo`, `cargo-nextest` or `cargo-deny` and `team-doctor` first.
It sets `CARGO_BUILD_JOBS` and `NEXTEST_TEST_THREADS` as the bats part chooses its count (but leaves cargo's default where that is `nproc`), and `RUSTC_WRAPPER=sccache` when that is unset and `sccache` is on `PATH`, and takes no heavy-run lock alone, since the skeleton builds in seconds; once it passes 5 minutes or 4 GiB on home-pc, it goes under `team-heavy`.
`tests/run rust --changed [<base>]` runs it only when a Rust path changed since `<base>` (the root's Cargo, clippy, deny and toolchain files, `tests/run`, `ci.yml`, `rust-macos.yml`, or a path under `crates/`, `tests/fixtures/rust-deny/`, `toolkits/rust/` or `tests/toolkits/fixtures/rust-crate/`), else says so and passes, and `--list` prints those paths; its header has the exact list.
Its bats files run in parallel, one bats per file and as many at once as `TEAM_JOBS` says when set, else as the team's CPU budget allows when a team home is found (`team-capacity jobs`, 3 at minor on 12 cores), else as there are CPUs (CI, a fresh clone), so every file must stay independent of the others; its last line is the wall time and the most files it ran at once.
A test that measures something writes a `timing: <what it measured>` line to bats' fd 3, and `tests/run` prints it after the file lines (`tests/<file>.bats: timing: ...`) for a file that passed, since a passing file's one `ok` line shows no more; `tests/team-sweep.bats`'s 1,000-event test prints its best-of-three CPU and wall times against its baseline's so, which is how a run's margin under the test's bounds is read in CI's logs.
It stops a bats test that runs past `TESTS_TEST_SECONDS` (default 600) and a bats file that runs past `TESTS_FILE_MINUTES` (default 40), each failing with the test's or the file's name, so a hang names itself long before CI's job ends.
`team-checks` gives the commands it runs `TEAM_JOBS` from `team-capacity jobs` unless it is set.
`tests/shards` splits them by each file's seconds in CI (a file the timings lack weighed by its bytes): on CI, the latest successful run's, which the `shard-plan` job reads with `tests/shards update --to` on every run, so the shards there never need a refresh; elsewhere, and on CI only when that job cannot read a run, the committed `tests/timings.tsv`.
So when `tests/run` names a bats file slower than its timing, find what slowed it; refresh `tests/timings.tsv` with `tests/shards update` only for a local run whose timings have gone stale.
A removed bats file takes its row in `tests/timings.tsv` with it, as `tests/repo.bats` holds.
Every part but `shellcheck` alone, `rust` alone and a `--list` (a shard's or `--changed`'s) runs under the machine's heavy-run lock (`bin/team-heavy`, which `team-checks` takes for the local checks too), so two suites on one machine queue instead of overlapping, each in a process group (and on Linux a scope) of its own that leaves a cost sample, and the sandbox clears `TEAM_HEAVY_HELD`, `AGENT_TEAM_TASK` and `TEAM_JOBS` so the tests take their own.

## What runs where

A builder of a project whose `projects.toml` entry has `branch_ci`, as agent-team's has `ci.yml`, runs only `tests/run shellcheck --changed` and the single test files it wrote or changed on the machine, and the suite on GitHub, whose `shellcheck` job checks every script.
At its round's end it pushes its branch, a ticket branch too, and runs `team-ci-run <project> <branch> <sha>` in the background, which waits through `team-ci-wait --run` on `ci.yml`'s run of that exact head (one already there, as the PR's own is when a PR is open, else one it starts with `workflow_dispatch`), and it reports `DONE` or `PR` only once that exits 0.
So the heavy-run lock queues only what still runs here, a `tests/run` by hand, `team-checks`' local checks of a project that lists them, a builder's local end-to-end run and a gate's, and `team-stack`'s steps that make or remove a stack's network (`sops/docker.md`), and `tests/run bats --changed` stays a by-hand tool that no brief or role names.

## CI

A PR to `dev` is checked on GitHub: `.github/workflows/ci.yml` runs its jobs (`shellcheck`, `test`, `toolkits`, `rust`, `data` and `zizmor`, with the shard jobs `shard-plan`, whose timings the shards split by, and `test-shards`, and `future-clock`, the bats files a change touches run a year ahead, both of which `test` waits for), all on Linux, on every PR to `dev` and to `main`, on each trial commit a merge queue builds (`merge_group`, its `checks_requested` type) and by hand (`workflow_dispatch`), which is how `team-ci-run` starts a run on a builder's branch when CI has none of its head.
On a trial commit the `data` job reads what it adds to the commit the queue built it on (the merge group's base and head shas).
The `rust` job runs `tests/run rust --changed` from that same base on a pull request and a trial commit, so it checks only a change that reaches a Rust path and passes at once on any other, and `tests/run rust` whole by hand, with cargo-nextest and cargo-deny at `tools.lock`'s pins, each archive checked by its SHA-256, and the toolchain `rust-toolchain.toml` pins; the `toolkits` job installs that toolchain too and sets `RUST_TOOLKIT_TESTS=require`, so the rust toolkit's real-cargo cases run there and a skip fails; `tests/repo.bats` holds both.
Each job has a time limit (`timeout-minutes`), about twice its longest recent run, and each that runs bats one above `tests/run`'s file limit, which `tests/repo.bats` holds.
`dev`'s protection and `projects.toml`'s `required_checks` for `agent-team` require each job by its id, so renaming a job changes a required check, and `team-merge` merges only with every one passed on the PR's exact head.
`tests/repo.bats` holds the jobs but those another job waits for to the registry fixture's `required_checks`, and each shard job and `future-clock` to the job that waits for it, and each workflow's triggers, and no workflow runs on a push, a schedule or `pull_request_target`.
The `zizmor` job audits the workflows offline with zizmor, pinned by version and sha256 as gitleaks is, and fails on any finding; an accepted one is ignored on its own line as `# zizmor: ignore[<audit>] <reason>`, which `tests/repo.bats` holds, with no zizmor config to ignore more.
`.github/workflows/zizmor-online.yml` runs the same zizmor on every PR to `dev` and to `main` and by hand, never on a trial commit, with the run's read-only token, for its online audits (an impostor commit, a known-vulnerable action, ref confusion); it is never a required check, since it depends on GitHub's API, and `tests/repo.bats` holds its triggers and its zizmor pin to `ci.yml`'s.
A project that still lists `local_checks` in `projects.toml` has them run through `bin/team-checks`, in a fresh detached worktree of the head: by `team-merge` before it merges, and by reviewers on the head they review; `agent-team` lists none, so for it `team-checks` says so and passes.
`.github/workflows/rust-macos.yml` runs the Rust check on one `macos-15` job, `rust-macos`, on every PR to `dev` and to `main` and by hand, never on a trial commit, on the `rust` job's terms (what a change reaches on a PR, the whole workspace by hand) and `tools.lock`'s macOS pins, which `tests/repo.bats` holds.
It is required by nothing and holds nothing: `bin/lib/advisory-checks` names it, which `team-ci-wait`, `team-merge`, `team-catch-up` and `team-land` pass over, and a red one is fixed in a task of its own (`sops/merging.md`, "The checks no merge waits on").
The Bootstrap workflow (`.github/workflows/bootstrap.yml`) runs only by hand: `team-bootstrap` on a fresh macOS runner and in an Arch container, which installs real tools.

## The toolkit tests

The toolkit tests are `node --test` files in `tests/toolkits/`, run after `servers/install`: each starts a toolkit's server exactly as its `.mcp.json` declares, with `op` stubbed and a throwaway MongoDB in Docker (for `vercel-read`, a fake of Vercel's API on the loopback instead), and speaks MCP to it over stdio (`tests/toolkits/helpers/` documents the helpers); the rust toolkit has no server, and its test runs its hooks on stub cargo and, where the pinned toolchain is installed, on real cargo, skipping those cases otherwise unless `RUST_TOOLKIT_TESTS=require`.
One test of a toolkit file runs with `--test-name-pattern '<part of its name>'` added to its `node --test` command.
The prototyping host's tests (`proto-*.test.mjs`) run each of `playwright-core`'s pinned browsers, skipping one the machine lacks with the reason but failing under `CI=true`, so CI's `toolkits` job installs all three, their system libraries by `tests/playwright-deps`.
That job keeps in GitHub's cache the browsers by `playwright-core`'s version, and the libraries' apt packages by that and the runner image's; a run that finds no packages there (as a PR's first run or a merge queue's trial commit does unless a run started by hand on `dev` saved them) fetches them under the script's time limits, which go on to another mirror when the runner's is slow.
Each test file's header comment says what it checks and against what.
No test reaches 1Password or production: the test `PATH` refuses to start if a real `op` is on it.
`owned` (`tests/toolkits/helpers/process.mjs`) ends a process a test started, and every process below it, when the test ends, passed, failed or timed out, since a child left running holds `node --test` open; the prod-mongo tests hand it each restore drill, rehearsal, `team-heavy` and `flock` they start.
`tests/run toolkits` gives each test and hook a 5-minute limit and ends each file's process once its tests have, so a stuck test fails with its name long before CI's job limit.

## The sandbox

Tests run the real scripts in a sandbox (`load helpers/common`, then `sandbox` in `setup`): `TEAM_HOME` and `HOME` are temporary, `claude`, `gh`, `curl`, `op`, `systemctl`, `launchctl`, `busctl` and `systemd-run` are stubs, and git is real.
git reads only the sandbox's config, which turns its automatic maintenance off: that maintenance detaches and writes on after its git command returned, so a test that reads each file of a repository could list one that is then gone.
The sandbox's `TMPDIR` is the test's own `$BATS_TEST_TMPDIR/tmp`, so every script under test and every inner bats makes its temporary files where bats removes them, and a test run leaves nothing in `/tmp`.
The sandbox's `TEAM_CGROUP_ROOT` holds the cgroup tree and `/proc` that `team-capacity place` and `check` read, empty until a test writes them, so no test moves the machine's processes; `team-capacity sample` reads the machine through its seams, which the sandbox sets to an idle one (`TEAM_MEMINFO` 24 GiB available of 32, `TEAM_READING_PROCS` no process, `TEAM_READING_CPUS` 12) and a test may rewrite or unset.
The sandbox also pins each clock seam of `bin/` named `TEAM_*_NOW` or `TEAM_*_TODAY` (`TEAM_CURRENT_NOW`, `TEAM_SWEEP_NOW` and `TEAM_COMPACT_HOLD_NOW` at 2026-11-15T12:00:00Z, `TEAM_QUEUE_TODAY` at 2026-11-15), so no fixture date falls due on the real clock, which `tests/repo.bats` holds: a test sets a seam itself only for another instant, and a test of the real clock unsets it.
The sandbox's `TEAM_SYSTEM_ROOT` puts the library's system tool directories (treehouse's `/usr/local/bin` on Arch) inside it, so a PATH a test trims never gets the machine's own tools back on it.
It also stands for `/` in the session tmp `team-close` and `team-load-check` remove, `/tmp/agent-team-T<n>`, so no test removes a live task's.
The sandbox refuses a TMPDIR under `/home` or `/Users` (a job's own tmp under HOME, say), whose paths the ledger reads as a machine's HOME: run the tests with one outside them, as the default is.
A script run from this checkout has the reviewer App on, since `bin/lib/review-app` names it, while a copy of `bin/` (`copy_bin`) has it off: a test that needs either says so, with `review_app_on` or `review_app_off`.
This checkout commits `bin/lib/worker-login` too, and a script that reads it refuses or fails in a sandbox HOME without the login's file: a test file whose scripts read it calls `login_off_checkout` in its setup, which runs them from a copy of this checkout with the login off and names that copy `REPO_ROOT`.
A copy of `bin/` has the worker login off, whatever this checkout commits: a test that needs it on says so with `worker_login_on`, which also writes the login's file into the sandbox's HOME.
`tests/helpers/common.bash` documents the helpers.
A test that needs an address uses `example.com`, `example.invalid` or another fixture domain `bin/lib/data-check`'s header lists, and builds one at a real provider from a variable, so the file never holds one written out.
No test reaches 1Password or production.
No test reads the records of the checkout it runs in, so the suite passes on the code alone: a test that needs a real-shaped registry or secrets manifest copies it from `tests/fixtures/`, and `team-doctor`'s `records` line checks the team home's real ledger, registry and secrets description.

## macOS

macOS assesses each new executable file on its first run, about a quarter of a second each, so a test never writes or copies an executable it could share: `stub_command`, `copy_bin` and the doctor's version stubs hard-link a read-only copy made once per run (`shared` in `tests/helpers/common.bash`).
Scripts and tests run on Linux and macOS: on macOS `bin/lib/platform.sh` (sourced by the library and the test helpers) puts Homebrew's GNU coreutils, findutils, sed, grep and `flock` first on `PATH`, so GNU forms are fine and BSD-only ones are not.
CI runs no part of the suite on macOS, only the Rust check, so a failure of a script or a bats test that only macOS shows is seen only when the suite runs on a Mac.

## jq includes

A jq program that includes a module of `bin/lib` also includes, after it, every module that one includes, directly or not (`include "workers"; include "time"; include "ledger";`), which `tests/repo.bats` holds.
jq 1.8.2, Homebrew's on macOS, loads a module before the ones it includes unless the program loaded them first, and frees the definitions that only another module calls, so a call into one reads freed memory and may fail an assertion ("Unknown function type"); jq fixed it after 1.8.2 (jqlang/jq#3620), and a program's includes load last first.

## Path variables, kills and `wait`

A test runs `git -C`, `--git-dir`, `--work-tree`, `rm -r` or a git line's `cd` on a variable path only as `${var:?}`, so an empty variable stops its line instead of reaching the code checkout or the team home, which `tests/guard-paths --check` holds through `tests/repo.bats`, and `tests/guard-paths` rewrites.
The check reads only what the test file's own shell expands, so a single-quoted `bash -c` body or a quoted heredoc's stub, which expands its variables when it runs, is guarded by hand.
A test kills the pids of a process search (`ps -A`, `pgrep`, `pkill` and the rest) only when the search is bound by its owner (`-U` or `-u`) and by `$BATS_TEST_TMPDIR` or `$BATS_FILE_TMPDIR`, as a path its filter holds or the environment it reads (`own_pids` in `tests/helpers/common.bash`), which `tests/bound-kills` holds through `tests/repo.bats`: the sandbox stubs no `kill`, and a filter that matches every process sends TERM to the whole desktop session.
No test file or helper runs a bare `wait`, which `tests/repo.bats` holds: bats runs a test's time limit countdown as a background job of the test's own shell, so a bare `wait` waits out the whole limit, and a test waits on the processes it started, by their pids.
A bats test that sends a script INT does it through `signalled` (`tests/helpers/signals.bash`), which starts the script with the signal it sends at its default.
A bats file started as a script's background job (`bats <file> &`, or `tests/run` where GNU `timeout` is 9.10 or later) inherits INT and QUIT ignored, and Bash cannot take an ignored signal back, so a script started without that reset runs on past an INT.
CI's runners have an older `timeout`, which resets them, so a test that starts its script without that reset passes there.

## PreToolUse hook entries

Every PreToolUse hook entry, in `settings/*.json`, `coordinator.settings.json`, `assistant.settings.json`, `assistant-read.settings.json`, `bin/lib/gate-claude-settings.json` and a toolkit's `hooks/hooks.json`, sets `"onFailure": "block"` and a whole-number `timeout` from 1 to 120 seconds beside its `command`, which `tests/repo.bats` holds, so a guard hook that fails or hangs blocks the call; `team-doctor`'s `guard hooks` line runs `scratch-only-edits`, `command-guard`, `lease-fence` in each of its modes and `session-records-guard` on a harmless Bash call, `assistant-discord-guard` on a read of `#assistant`, and `session-records-guard` on a Read outside the session records as well, since a guard that always fails then blocks every call it sees.
Every hook entry of `settings/*.json` is in exec form, a `command` with no blank or quote and an `args` array, which `tests/team-worker.bats` holds: Claude Code runs a shell-form hook through a confined session's `CLAUDE_CODE_SHELL_PREFIX`, and the team's hooks must run outside the domain.
