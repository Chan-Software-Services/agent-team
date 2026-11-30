# The agent team's code

This repo is the code of Daniel's agent team: the scripts that run a task's life, the prompts and settings each session starts with, the hooks, the toolkits and the tests.
The team's records live in the team home, a private repository of their own (see "The team home").
The team's own work on this repo goes through a task and a PR to `dev`, like any project's.

## Layout

One path per bullet and one thing per line, alphabetical within each list, so two PRs that add different things edit different lines.

- `assistant-read.settings.json`: the settings of the assistant's read session, which `claude-assistant-read` fills in: no shell or web, its one answer file, its production reads' log, Remote Control off and its role.
- `assistant.settings.json`: the assistant's own settings, which `claude-assistant` fills in: its Discord state directory, its memory, its hooks and its denials.
- `bin/`: the team's commands, `team-*`, `claude-assistant`, `claude-assistant-read` and `claude-coordinator`.
  - `bin/hooks/`: the sessions' hooks.
    - `git/`: git's hooks for the code checkout.
    - `records-git/`: git's hooks for the team home.
  - `bin/lib/`: the shared library.
    - `advisory-checks`: the checks of the team's own project that no merge waits on, one `<workflow file> <check name>` line each, a committed constant, which `team-ci-wait` and `pr_part` pass over (`sops/merging.md`).
    - `capacity.jq`: `team-capacity`'s settings of `capacity.json`, the worktrees held, a reading of the machine's load and the team's use per task, the cost samples and estimates, the reservations and the admission rule, the stow and resume plans, and their texts.
    - `channel-access.sh`: the bot's permissions in one Discord channel, worked out as Discord does from its roles and the channel's overwrites, and the doctor line reported from them, for the doctor's interview and assistant channel lines.
    - `chrome.sh`: the one lookup of a machine's Chrome, its executable and its app, which `team-doctor`'s `chrome` line and `team-tickets --graph` both take.
    - `code`: the paths every tracked path matches.
    - `command_rules.py`: `bin/hooks/command-guard`'s rows, one per guarded thing a call runs (an ops launch, the capture script, role and login variables, an emptied environment, a lease steal, the coordinator's commands, the assistant's acts and writes, an upload, a force push, a cd to the keys).
    - `command_text.py`: a Bash command's code text (heredoc bodies out unless a shell may read one, `-c` strings and what is piped into a shell in) and the walk of each simple command it runs, past wrappers, into tools' strings, for `command_rules.py`; `team-tokens` takes its heredoc rule.
    - `compact-hold.sh`: the record of the coordinator's held auto-compaction, one file per session, written under its lock, and its log of each hold, tell, reminder, stow and release, for `bin/hooks/compact-hold` and `team-stowed`.
    - `confine-roots`: the roots every confined session has beside its own, one path per line: the team's machine state `~/.local/state/agent-team`, `~/.cargo` and `~/.cache/sccache`; a guarded path, and none may be in the team home, `~/.config/agent-team` or `~/.claude`.
    - `confine-session`: writes a confined session's directory, `~/.config/agent-team/confine/<task>/<stem>/`, at its launch: `session.json`, its roots, and the program `bash`, its shell and shell prefix, and records its job tmp once it has an id.
    - `confine-shell`: what a session's program `bash` runs, as its shell (`-c ...`, Claude Code's `CLAUDE_CODE_SHELL`) and as its prefix (one line, `CLAUDE_CODE_SHELL_PREFIX`): both hand the session's file to `confine.py`, so no shell runs before the domain.
    - `confine.py`: the kernel layer, which enters a Landlock domain and runs its command there, so a remove or a rename of a directory entry succeeds only under its roots (`--root`, and those of `--session <file>`, read from that file alone), and runs it unconfined, saying so, with no Landlock.
    - `data-check`: the one scan the CI's `data` job and the records' hook refuse with.
    - `delete_rules.py`: `command_rules.py`'s delete rows, refusing a recursive delete (`rm -r`, `find -delete`, `find -exec rm`) outside the worktree and the job's tmp, of either, its `.scratch/task` or what holds one, of a `.git`, an empty variable or no `find` start path, or of an unread path.
    - `disk.sh`: `team-janitor disk`'s sweep of the home directory's caches, which empties the job tmp of each team session nothing will wake or quiet for a day and trims Go's build cache to its cap, and `disk_clear_job_tmp`, its one clearing, which `team-close` calls too.
    - `doctor.d/`: `team-doctor`'s checks, one file each, which it sources in the order of their names (a new check is a new file, its number between its neighbours').
    - `drills.jq`: the drills module, the one place that says what a line of the team home's `drills.jsonl` is, when a drill is due and how `team-drill status` shows it.
    - `drills.json`: the drill registry, each drill's name, what it is, who runs it (`coordinator`, or `daniel` when it needs them present) and the code it proves, with the one age past which a drill is due.
    - `error-view.sh`: a sibling script's failure as the `{error}` a view holds in its place, its last stderr line with `~` for the home directory, for `team-queue`, `team-snapshot` and `team-sweep`.
    - `fence_rules.py`: `bin/hooks/lease-fence`'s reader, the classes of command the fence holds (a `git push`, `gh`, the team scripts that post, answer, wait or write) among those a Bash call runs, by `command_text.py`'s walk, never where a call only names one.
    - `gate-claude-settings.json`: the settings the gate's Claude takes with `--settings`, its commit attribution off, `gate-rules.md` printed at each session start and `command-guard` run on Bash from `~/agent-team`, since it loads no user settings.
    - `gate-config.awk`: reads and sets the one key the team writes in Daniel's no-mistakes config (`agent_path_override`'s opencode), and reads `agent_args_override`'s list for one agent.
    - `gate-rules.md`: the rules every agent of the gate reads, on either agent: at most 4 busy CPU cores of added load with a timeout, each process stopped by its own pid, and names without a task's.
    - `github-api.sh`: the one reader of GitHub's REST answers for the scripts that poll it, its state one per GitHub login: a cache revalidated with ETags, the budget each answer reports, a rate-limit refusal held until it lifts, and a log of each request by the command that sent it.
    - `github-login.sh`: where the worker and owner logins live, sourced by `team.sh`: the worker login's constant read, its gh directory judged, a session's environment on it, gh or any command (`bounded` too) run on either login, and the team home's GitHub credential helpers on the owner login.
    - `guarded`: the short list, one extended regular expression per line with its area, `@<project>` or `@own` for one project's line, any changed path of which brings a merge on the default word, the approved plan, back to Daniel for the per-head word, read by `team-merge` from its own checkout.
    - `health.jq`: the health module, the one place that says what unhealthy means: the fold of each heartbeat run into the health record, the ledger's one-pass scan, every health threshold, and the view `team-timers health` prints, its problems and its line in markup and plain text.
    - `kill_rules.py`: `command_rules.py`'s kill rows, refusing a kill by name or pattern, tmux's `kill-*` off its `-S` socket, a kill of PIDs read from input, of a PID it cannot read, of a process group, every process or PID 0 or 1, or of a literal PID not proven its own, each with its allowed way.
    - `launch.sh`: the launchers' shared parts, which `claude-coordinator` and `claude-assistant` take: the launch lock, the check that no session of the name is live, the writer of the session's settings and MCP config, and the step that turns the user's personal skills off.
    - `ledger-contract.json` and `ledger.jq`: the ledger contract and its jq.
    - `lifecycle.json`: the task lifecycle's table, its statuses, phases, start states, what each kind may follow and does, the park causes and what ends each, and the `lifecycle_from` and `asked_parks_from` cutovers, which `ledger.jq` imports.
    - `messages.jq`: reads a worker's message into the events the coordinator's message table gives it, for `team-log --from-message`.
    - `notice.jq`: the notice module, the one lifecycle of every notice of a standing problem the heartbeat posts in `#coordinator`: the notice record `notices.json`, the table of each source's rules, the judging, its outcomes and the move from the old records.
    - `notices.sh`: the notice record's reads and locked writes, and the move of each old record into it, sourced after `team.sh` by `team-timers` and `team-uptime`.
    - `opencode-gate`: the gate's opencode wrapper, which `team-bootstrap` installs in `~/.no-mistakes/bin` and Daniel's no-mistakes config names on an opencode gate, and which loads `opencode-guard.js` and names `gate-rules.md` as an instruction.
    - `opencode-guard.js`: the opencode plugin that runs `command-guard` before each bash call of an opencode gate's agents, refusing the call on any exit but 0.
    - `outbound.py`: whether a Bash command's `curl` or `wget` sends a request body or a file to a literal host outside the team's own local ones, directly or through a proxy, decided on each command of `command_text.py`'s walk, for `command_rules.py`'s upload row.
    - `prices.json`: each model's list prices per million tokens with the date read and the source, the weights `team-tokens` gives each reply.
    - `probe.json`: the refusal probe's data: each attempt `team-load-check --probe` has a worker role or the assistant make, the layer that should refuse it or a read's marker, each deny rule in a family, their PreToolUse hooks with an attempt or why none, and its GitHub calls as the worker login.
    - `queue.jq`: the queue module, the one place that says an item's state, when its `after:` is met, how items rank, the room for one more task, the problems `index --check` names, the index's and the list's text, the waits' ages, the sweep's findings and what `set`, `take` and `tidy` write.
    - `quota.sh`: the one Bash reader of `team-quota status --json`, its timeout and its reasons, which `team-capacity status` and the heartbeat's quota step take, and `team-tokens` keeps in Python.
    - `reading.sh`: one reading of the machine's load (its memory, its processes by directory and descent, the team's stacks), which `team-capacity sample` takes.
    - `records`: the team home's paths, which no tracked path matches.
    - `records-rewrite/`: `team-records-rewrite`'s drop list, message expression, S02 callback and `verify.py`.
    - `repo-moves.json`: the repositories that moved owner, each old `owner/name` to its new one with the date, a constant `ledger.jq` imports, so a PR URL under either owner is one PR to the ledger's event readers, and `team-project` reads for `--find repo` and `--check`.
    - `review-app`: the reviewer App's id and slug, one `id=<n>` and one `slug=<s>` line, a committed constant; with no such file the App is off and agent-team merges on the per-head word alone.
    - `review_facts.py`: the facts of a diff a review brief lists for its reviewer, the tests it drops and the direct dependencies it adds or changes, which `team-brief` derives as `dropped_tests` and `dependencies`.
    - `session-activity`: how long each live session's transcripts have gone unwritten, and the tool calls still running in a quiet one, for `team-sweep`'s stalled finding.
    - `session-purge.sh`: the deletion of what a background session left on this machine, its transcript and `<uuid>/` directory, its own MCP logs, its `session-env/` and `file-history/` directories, by its full uuid, which `team-ops-end` and the read session's end share.
    - `session_records.py`: `bin/hooks/session-records-guard`'s table of every session-record place of Claude Code, keyed by a session or job id or refused whole, and its rule for one path of a Read, Grep or Glob and for each path a Bash call's commands spell.
    - `stack.jq`: `team-stack`'s owner classes, Docker's sizes, the reaper's rules and the `stack.json` settings, with the keys no longer read since the level's budget admits a stack.
    - `stow.sh`: `team-stow`'s steps, which `team-handoff` takes through `team-stow`: each task's branches checked and pushed, its `stowing` logged, its sessions stopped, its ops session ended, its `stowed` logged, or its `stow-failed` when a later step refuses it or the run stops.
    - `temp-files.sh`: the temporary files and directories a script makes with `team_mktemp`, its `mktemp`, removed by the one EXIT trap however the script ends, a signal included, after the script's own exit action (`team_exit_trap`); sourced by `team.sh`, and alone by `confine-session`.
    - `threads.sh`: the archive of the team's Discord threads, sourced by `team-thread`, `team-close`, `team-assistant` and `lease-fence`: the 1-day idle time, the rule (archived only once a current `waiting.json` names nothing of it and its last message is a day old) and its one-thread pass.
    - `ticket_graph.py`: draws a task's ticket list, as `team-tickets --json` prints it, as the self-contained HTML page of its dependency graph that `team-tickets --html` writes.
    - `time.jq`: `team-time`'s split of each task's time into phases, and its counts.
    - `tmp-leftovers`: the names of what the team's test runs leave in `/tmp` and `/var/tmp`, and a killed script's list of its temporary paths, one `<maker> <expression>` per line, the only names `team-janitor tmp` removes by, read from its own checkout.
    - `tmp.sh`: `team-janitor tmp`'s sweep of the stale leftovers in `/tmp` and `/var/tmp` and its warning: the rules (type, owner, a list, task or gate name, age, no live process), the removal, each removal's line and day file, the reading of `/tmp`, `status` and the `tmp` notice.
    - `tools.jq`: turns `tools.lock` into each tool's pin and install command for a machine.
    - `tools.lock`: the tools `team-doctor` checks, pinned or with a minimum, and their source per OS (for treehouse and no-mistakes, a GitHub release with each archive's checksum, or a fork's commit; for MongoDB's Database Tools, the publisher's archive with its checksum).
    - `treehouse_state.py`: for `team-pool-move`, the folder of a checkout's treehouse pools, found as treehouse finds it, and a pool's state, each entry authenticated by a digest over its path, checked, then renamed and re-rooted under its lock, and the versions it was checked against.
    - `uptime.jq`: `team-uptime`'s rules, the counting of each production check, when one is down, its outages judged as notices through `notice.jq`, each post's text, and the status line.
    - `vendor/git-filter-repo/`: git filter-repo 2.47.0, vendored with its MIT license.
    - `worker-login`: the worker login's GitHub account, one `login=<name>` line, a committed constant; with no such file the worker login is off and every session runs on the machine's own GitHub login.
    - `workers.jq`: `team-time`'s worker lifetimes, from each launch to its done, pr or ticket-done, review, replacement, stow or close, with their averages by role, path, project, model and toolkits, the longest, the running, and the classes and breakdown of their time rows.
    - `working-set.awk`: a cgroup's working set, its `memory.current` less the reclaimable page cache, the one measure of memory use `team-capacity`, `team-heavy` and `team-level` read a cgroup by.
- `Cargo.lock`: the Cargo workspace's lock file, committed, which `tests/run rust`'s clippy, test and `cargo-deny` steps take with `--locked`.
- `Cargo.toml`: the Cargo workspace at the root, virtual (`members = ["crates/*"]`, resolver 3), its shared package keys and the lints every crate takes (`[workspace.lints]`).
- `clippy.toml`: clippy's settings, the one place a test may unwrap, expect and panic.
- `coordinator.settings.json`: the coordinator's own settings: Discord, its hooks, its denials and the skills kept out of its listing.
- `crates/`: the team's Rust crates, one per directory, the workspace's members.
  - `team-core/`: the core, a dependency-free skeleton (`version()` and its test) until step 2 of the port; each platform's implementation and each interface is a crate of its own beside it, which it never depends on.
- `deny.toml`: the dependency policy, which `tests/run rust` holds the workspace to with `cargo-deny`: the licenses allowed, the advisories that fail, the bans and crates.io as the one source.
- `docs/`: design docs, beside what a stranger reads first in `README.md`.
  - `rust-core.md`: the Rust core's design and its port map, kept by hand: the crates, the platform and interface seams, what was decided since the first design, and each `bin/` script, ledger event kind and config file against its future crate and seam.
- `LICENSE`: the Apache License 2.0; vendored bats-core and git filter-repo keep their own.
- `plugins/assistant-skills/`: skills loaded only into the assistant by `bin/claude-assistant`: `walk`, through what waits on Daniel one item at a time.
- `plugins/coordinator-skills/`: skills loaded only into the coordinator by `bin/claude-coordinator`.
- `README.md`, `SETUP.md`: what a stranger reads first, with the sentence Daniel types on a new machine, and the agent's entry point for "set up as host".
- `roles/`: the role prompts each session's system prompt is appended with, one per role, the coordinator's, the assistant's and its read session's included; `team-worker` follows a planner's, builder's or reviewer's with its project's root `CLAUDE.md` and `AGENTS.md` as `origin/<base>` has them.
- `rust-toolchain.toml`: the Rust toolchain every checkout builds with, its channel, profile and components, which rustup reads below the root and `team-doctor`'s `tool rust-toolchain` line checks.
- `servers/`: the MCP servers the toolkits and sessions run, the MCP client `ui-capture` speaks with, the `chrome-devtools-axi` client the browser toolkit's test runs, and the packages of the effect toolkit's tests and the frontend toolkit's fixture Vue app.
  - `install`: puts them in the gitignored `servers/node_modules/`, as `team-bootstrap` does while `team-doctor`'s `servers` line fails.
  - `package.json` and `package-lock.json`: the packages and their pins, among them:
    - `@effect/platform-browser`: the Effect browser platform `foldkit` takes as a peer, for the effect toolkit's fixture Foldkit app.
    - `@effect/tsgo`: Effect's language service on TypeScript 7, whose `effect-tsgo` the effect toolkit's test runs its post-edit hook and the `effect-v4` skill's check against.
    - `@foldkit/devtools-mcp`: Foldkit's DevTools MCP server, the version released with the `foldkit` that the Foldkit app the team builds pins, which the effect toolkit's wrapper starts confined to the session's worktree.
    - `@foldkit/vite-plugin`: the Vite plugin whose relay `@foldkit/devtools-mcp` reaches, for the fixture Foldkit app's dev servers.
    - `@vitejs/plugin-vue`: the Vue plugin of the frontend toolkit's fixture Vue app, which `proto-vue.test.mjs` runs.
    - `acorn`: the parser the frontend toolkit's prototyping host reads a Vue component's imports with, from the module the dev server makes of it.
    - `chrome-devtools-axi`: the client the browser toolkit's test runs, since CI's runner has no global install; sessions run the one `tools.lock` pins, at the same version.
    - `chrome-devtools-mcp`: the sessions' MCP server, which their settings name by `CHROME_DEVTOOLS_AXI_MCP_PATH`.
    - `code-inspector-plugin`: the build plugin whose source attributes the fixture Vue app also writes, for the host's `attr` adapter.
    - `effect`: the Effect version whose exports the effect toolkit's test holds the `effect-v4` skill's trap table to.
    - `foldkit`: the Foldkit version that app pins, the framework of the effect toolkit's fixture app.
    - `mongodb`: the driver the prod-mongo server counts and checks its dumps with, at the version the pinned MongoDB MCP server installs.
    - `playwright-core`: the engine API of the frontend toolkit's prototyping host, whose own installer fetches its pinned Chromium, Firefox and WebKit, never `servers/install`.
    - `typescript`: TypeScript 7, which `effect-tsgo diagnostics` needs installed beside it, though `@effect/tsgo` declares no peer.
    - `vite`: the Vite version that Foldkit app pins, which runs both fixture apps' dev servers.
    - `vite-plugin-vue-devtools`: the plugin that brings the Vue inspector to the fixture Vue app, the one Conventioner runs.
    - `vue`: the Vue version of the fixture Vue app.
    - `vue-router`: that app's router, whose current route the `vue` adapter reads.
  - `prod-mongo/`: the prod-mongo toolkit's server body: its start and tools, the backups root's rules, `childEnv` and `scrubbed`, a dump's counts, the throwaway MongoDB a drill or a rehearsal restores a dump into, the snapshots that say what changed, by ids, and the undo it prepares for Daniel.
- `settings/`: worker settings: `worker.json` shared, one file per role layered on it; with the user settings, all a planner, builder or reviewer loads (`--setting-sources user`), none of its worktree's `.claude/`.
- `sops/`: standing procedures.
  - `ci-only.md`: moving a project's whole test suite off the team's machine into required CI checks, only when its repository goes public on Daniel's word: the workflow's task, Daniel's steps at github.com, the proof and the registry edit.
  - `coordinator-manual.md`: what goes in a script, a coordinator skill, a brief template and the coordinator's manual, cheapest first, the manual's line and byte caps and what holds them down, and its no-task-number rule.
  - `disk.md`: what the team clears from its home directory so its disk does not fill, by what and when: the job tmps of finished sessions, the Go build cache's cap, the day's file, the record, the status and the test seams.
  - `docker.md`: the team's Docker stacks: labels, owner classes, the wrapper contract, `team-stack`'s subcommands, instances, admission, the idle sweep, the reaper, `team-janitor`'s daily report, the heartbeat's steps, the close teardown and the agents' rules.
  - `drills.md`: the drills, live runs of the paths the team's portability and guards rest on: the record in `drills.jsonl`, who runs one, and each drill's runbook, its steps, who takes each, its duration, what passes and how it is recorded.
  - `fan-out.md`: a planner's read-only sweep fanned out to forks: the manifest and its selector, the shards, the fixed block per item, the forks' mechanics, the reduce script that refuses a missing or doubled item and its overrides, and the planner's own check.
  - `frontend-patterns.md`: rules that hold beyond one project for a UI's dev-only component library, combobox, large list, dialog, realistic fixture and bundle growth, each with its why.
  - `knowledge-graph.md`: a project's knowledge graph.
  - `machine-setup.md`: a new machine, driven by `SETUP.md`.
  - `merging.md`: merging on the per-head word and the default word, the approved plan: their events, the order `team-merge` tries them, what each holds a PR to, the plan approval, the short list, the withdrawals, what never merges, the coordinator's steps and the retired words.
  - `model-trials.md`: trialling a cheaper model on one role of one project, or a setup change that claims to save tokens: a `models.toml` arm, a task's builder model, the effort check, the paired reviews, a toolkit's arm, the measures, their sources, the PR-size baseline and the note to Daniel.
  - `models.md`: how each session's model and effort are chosen: `models.toml`, its lines, categories and precedence, the overrides, what each launch logs and where, what is left out and where those models are set, how a line is changed, and how the Rust core keeps the same config.
  - `platform-gotchas.md`: general rules about the tools the team runs on, which every brief but the ops one points at in the code checkout, never the team home; the retro proposes keeping it short, and each change Daniel approves lands through a PR on this repository.
  - `portability.md`: moving the team between machines.
  - `records-rewrite.md`: the cutover that rewrites the records repository's history with `team-records-rewrite`, each step Daniel's or the coordinator's.
  - `resources.md`: the team's resources: its systemd user slice and each task's, `team-capacity install`, the placement of worker sessions and the gate in it, the checked assumptions, the readings per task, the learned costs, heavy runs' scopes, and the doctor's `resources` line.
  - `tmp.md`: the team's temporary files: `team-janitor tmp`'s roots, rules and list and how a line is added, the session tmp and task-named scratch, what a run says and where, the warning, the heartbeat's step, the doctor's `tmp` line and the test seams.
- `templates/`: the task plan and the worker briefs `team-open` and `team-brief` render.
  - `briefs/planner-walk.md`: a planner following Daniel's manual QC walk in its interview thread, capturing the page they drive.
  - `plan-rust-core.md`: the `## Rust core` section `team-open` puts in a plan of the team's own project alone, where `templates/plan.md` has `{{rust_core}}`.
- `tests/`: the bats suite, one `.bats` file per script (a long one split by topic, as `team-doctor-*.bats`).
  - `tests/bootstrap-drill`: runs `team-bootstrap` on a fresh runner for the by-hand Bootstrap workflow, and ends with the record line `team-drill import` reads from the job's log.
  - `tests/bootstrap-drill.bats`: runs `tests/bootstrap-drill` on a stub `team-bootstrap`.
  - `tests/bound-kills`: names each process search in the tests whose pids a kill may reach and that is not bound by both its owner and the test's own temporary directory.
  - `tests/compaction-drill`: run by hand by the coordinator, since it starts a real Claude session; it compacts a coordinator-shaped session in a sandbox team home built from `tests/fixtures/compaction-drill/`, checks it still knows each task's wait and every current item, and records its run.
  - `tests/compaction-drill.bats`: dry-runs `tests/compaction-drill` on a stub `claude`.
  - `tests/drill.bats`: the two-machine drill (handoff, steal, crash, outage, and the records rewrite's cutover on one machine).
  - `tests/fixtures/guard-corpus/allowed.jsonl`: the calls every guard hook must allow, one JSON object a line with the roles that make it, in the shapes of real ones with fixture values only.
  - `tests/fixtures/rust-deny/`: a Cargo workspace of its own whose `app` depends by path on `refused-license` (`GPL-3.0-only`), which `tests/run rust` shows `deny.toml` refuses, offline.
  - `tests/guard-corpus.bats`: runs each role's PreToolUse hooks, as its settings files write them, on that corpus's calls, with the lease held and, for a call marked `local`, on a fenced machine and while the team holds offline.
  - `tests/guard-paths`: rewrites each unguarded path variable a test hands git or `rm -r` to `${var:?}`, and with `--check` names each one left.
  - `tests/helpers/`: the helpers, among them:
    - `confine-seams.py`: runs `bin/lib/confine.py`, which has no test seam, on another ABI or a domain that cannot be entered.
    - `discord-threads.bash`: the fake Discord of the thread archive's tests, its threads, the bot's user, their archiving and the team home's `waiting.json`.
    - `docker.bash`: the opt-in stub `docker`.
    - `shell_source.py`: the lexer of the tests' shell source that `tests/guard-paths` and `tests/bound-kills` share.
    - `signals.bash`: a script ended by TERM, HUP or INT in the middle of a stub's call, for the tests that show it leaves no temporary file.
  - `tests/merge-queue-drill`: run by hand by the coordinator, since it merges real PRs; it lands two PRs at once through a scratch repository's merge queue with `team-land` in a sandbox team home, checks each trial commit, and records its run.
  - `tests/merge-queue-drill.bats`: dry-runs `tests/merge-queue-drill` on a stub `gh`, a stub `team-land` and a bare repository.
  - `tests/shards`: splits the bats files into `tests/run bats --shard`'s shards by their seconds in the timings, and `tests/shards update` rewrites their Linux seconds from a CI run's shard jobs, keeping their macOS ones, into `tests/timings.tsv` or `--to`'s file, as CI's `shard-plan` runs it.
  - `tests/task-life.bats`: a whole task's life across the scripts.
  - `tests/tests-run-rust.bats`: `tests/run rust` on stub Rust tools: its steps, their stop, the missing tool, the jobs and wrapper it sets, `--changed` and `--list`.
  - `tests/timings.tsv`: each bats file's seconds on Linux in one CI run, and on macOS as the last CI run with macOS bats jobs had them, which `tests/shards` weighs it by on a local run, and on CI only when `shard-plan` cannot read the latest successful run.
  - `tests/toolkits/`: the toolkits' Node tests.
  - `tests/vendor/`: bats-core, vendored, with the two patches its `VENDOR.md` describes.
- `toolkits/`: plugin directories a worker loads with `team-worker --toolkit <name>`: MCP config (`.mcp.json`) and the roles a server starts for when not every one (`mcp-roles.json`), skills, hooks (`hooks/hooks.json`), docs, scripts, and the skills' evals (`claude plugin eval`, on MCP mocks).
  - `browser/`: its session-start hook prints a banner for a UI task's builder and reviewer, whose `ui-check` skill captures and judges the screens a UI change touches.
  - `codegraph/`: for a setup trial's builders and reviewers, a session-start hook that, in a worktree with a `.codegraph/` directory, builds or syncs that worktree's CodeGraph index and prints a banner to locate code with `codegraph explore` first; no MCP server.
  - `coordinator/`: the coordinator's MCP servers and the claude.ai connectors it keeps, no worker's, the only ones `claude-coordinator` lets it load (its README says how the others are denied and how one is added).
  - `effect/`: for an Effect project's planner, builder and reviewer, the `effect-v4` skill (the installed `effect`'s sources, the v3 and beta traps, the check), a hook giving Effect's findings on each TypeScript file edited, and, but for a planner, Foldkit's DevTools server, held to the worktree.
  - `frontend/`: for Daniel's own session and the coordinator's intake, a walk's planner by `team-ui --capture` alone, never a build worker: Chrome DevTools MCP on the Agent Chrome, `ui-capture`, a skill to fix the selected element, and the prototyping host `proto` with its MCP bridge.
    - `proto/`: the prototyping host's modules, which `scripts/proto` drives: Daniel's one localhost window in Chromium, Firefox or WebKit, Playwright's pinned builds, at a preset, a device's or any free size.
  - `prod-mongo/`: for the ops role only, backups of Conventioner's production database into `~/conventioner-backups`, their restore drills, rehearsals of a release's migrations on a dump and undos prepared for Daniel, on the read user's connection string from 1Password.
  - `prod-read/`: for the ops role and the assistant's read session (`claude-assistant-read`) only, read-only access to Conventioner's production database through the pinned MongoDB MCP server, on a read-only Atlas user whose connection string comes from 1Password at server start.
  - `prod-write/`: for the ops role only, beside `prod-read`, document writes and index changes in Conventioner's production database through the pinned MongoDB MCP server, on a user that cannot drop or rename collections, every tool behind an ask rule.
  - `rust/`: for a planner, builder and reviewer writing Rust in agent-team's Cargo workspace, the `rust-core` skill, rust-analyzer as a language server for navigation only, a session-start banner and a hook giving the compiler's and clippy's findings after each Rust file edited; no MCP server.
  - `spec-review/`: the `spec-review` skill, two fresh readers of a task's spec and tickets, and `claims-check`, a fresh reader of a branch's prose against its code, which `team-worker` gives every delivering builder.
  - `vercel-read/`: for the ops role and the assistant's read session (`claude-assistant-read`) only, read-only access to Conventioner's two Vercel projects through the team's own MCP server, which sends only GET requests to a fixed set of endpoints on two project-scoped tokens from 1Password.

`.scratch/task/` is the task directory of a task on this repo, ignored by git.

## The team home

The team home is the records the scripts read and write: a git checkout of a private repository of its own, never part of this repo.
It holds:

| Path | What it holds |
| - | - |
| `ledger.jsonl` | The append-only record of every task's events |
| `level.jsonl` | The team's resource level and mode, one line per change (`team-level`), committed with the ledger so a level holds across restarts and handoffs |
| `drills.jsonl` | Each run of a drill, one line per run (`team-drill`): what ran, on which machine, code commit and Claude Code version, and its verdict, appended and never rewritten |
| `sessions.jsonl` | Each launch of the coordinator and the assistant, one line per launch (`claude-coordinator`, `claude-assistant`): the machine, the session's name, its model category and the model and effort it launched on, with where each came from, as a worker's ledger `launch` event says them |
| `waiting.md` | What waits on Daniel, every open ask, PR ready to merge, interview and walk, and the asks and owed replies of the two kept lists, `tasks/current.md` and `assistant/current.md`, the assistant's marked, numbered and ranked by what each answer unblocks, as `team-inbox` last wrote it from the ledger and those files |
| `waiting.json` | The same list with each item's number, key and count and the latest post, which `team-inbox` reads to keep each number while its item stands |
| `projects.toml` | The project registry, read only through `bin/team-project`, whose `--help` documents every key |
| `models.toml` | The model config, the model and effort each session category launches on, one line per choice, read through `bin/team-models` (the doctor's `models` line also counts its keys), whose `--help` documents the line form, the categories and the precedence |
| `tasks/` | Each task's plan, briefs and archived scratch; history, kept as written |
| `projects/` | Each project's planning (Conventioner's backlog) |
| `memory/` | Each registered project's Claude Code auto memory, `memory/<project>/`, which every machine and worktree of it shares once `team-config apply` points the project at it (a worker of it through `team-worker`'s settings), and the coordinator's, `memory/coordinator/`, the team home's own while it is no project's primary checkout, and the assistant's, `memory/assistant/`, which its settings name |
| `machine/` | What a machine needs to run the team, beyond the tools `bin/lib/tools.lock` pins: `claude/`, the Claude user config every machine shares (instructions, settings, skills, plugins), which `team-config` applies and captures; `secrets.json`, every secret file a machine needs, never a value, which `team-secrets` checks and restores from 1Password, described for Daniel in `secrets.md` |
| `usage/` | Each machine's Claude usage, `usage/<machine>/<YYYY-MM-DD>.jsonl`, one line per assistant reply (token counts, model, session, never content), and `usage/<machine>/time/<YYYY-MM-DD>.jsonl`, one row per launched worker session and day of where its time went (durations and tool or command names only), which `team-tokens export` writes from that machine's transcripts at each checkpoint and handoff, so they outlive Claude Code's 30-day transcript cleanup; and `usage/<machine>/quota/<YYYY-MM-DD>.jsonl`, each changed reading of the subscription's usage limits (the 5-hour and weekly windows) that `team-quota line` takes from a session's status line, and each reading of the 5-hour and weekly windows and each model's own week that `team-quota usage` takes from Claude Code's usage request, which `team-quota status` reads |
| `manual-steps.md` | The steps only Daniel can take, which the assistant keeps |
| `assistant/` | The assistant's records: its hand-offs with the coordinator, `handoffs/H<n>.md` (one per hand-off) and their log `handoffs.jsonl`, which `team-assistant` writes; its list of what it asks or owes Daniel, `current.md`, which `team-current` keeps; its spikes' reports, `research/<YYYY-MM-DD>-<slug>.md`; the topics it closed, `topics.jsonl`, which `team-assistant thread --close` writes and `team-thread archive` reads; its production reads' logs, `prod-reads/<message id>/ops-log.md`, each read's production calls by their inputs alone, masked, which `claude-assistant-read start` makes and its session's `ops-log` hook writes; and its stow note, `handoff.md` |

- The scripts find it as `TEAM_HOME` when set, else the first line of `~/.config/agent-team/home` (a path relative to `$HOME`, or absolute); the library and `team-project` find it the same way, and refuse to start when neither names a directory, naming the fix (`echo agent-team-records > ~/.config/agent-team/home`), never falling back to the code checkout.
- Code never comes from the team home, and records never go into this repo: `bin/lib/records` lists the records paths, and the `pre-push` hook (below) keeps a tree holding any of them away from every repository but the team home's origin.

## Pull requests only

- The code repository changes only through pull requests to `dev`, and nothing is committed on `main`, which a release fast-forwards from `dev`.
- GitHub holds the rule: `dev`'s protection requires a pull request, refuses force pushes and deletion, and applies to administrators.
- The team's sessions push branches and open pull requests on the worker login when `bin/lib/worker-login` names one, while `team-merge` merges on the owner login (`sops/machine-setup.md`, "The worker login").
- `dev` also requires `agent-review`, pinned by its protection to the reviewer App's check run, which `team-review-check` posts, signed with the App's key `~/.config/agent-team/review-app.pem` (mode 600, restored by `team-secrets`, denied to the workers' and the coordinator's `Read` and Bash), and which `team-merge` requires on the head of every agent-team PR while `bin/lib/review-app` names the App; `team-doctor`'s `review app` line holds the key, the id and the pin together, and `sops/merging.md` says what the App proves and Daniel's steps to set it up.
- Records never come here: every tracked path is code, listed in `bin/lib/code`, and none matches `bin/lib/records`; `tests/repo.bats` checks both, so a new path is listed as code in its PR.
- Git runs `bin/hooks/git/` as the code checkout's hooks once it has `git -C ~/agent-team config core.hooksPath bin/hooks/git`, which every worktree shares, each running its own checkout's hooks; they are the local guard, and need no team home.
  Its `pre-commit` (and `pre-merge-commit`) refuses every commit on `dev` and on `main`, and on any other branch a commit that adds or changes a records path, naming each.
  Its `pre-push` catches what those never see (a cherry-pick, a revert, `git am`, a fast-forward merge): it refuses every push to `dev`, and a push to `main` may only fast-forward it to a commit already on `origin/dev`.
  On every remote and branch, it also refuses a push whose tip tree holds a records path unless the remote's URL is the team home's origin (a trailing `.git` or slash aside), so the records never reach the code repository from a stale checkout.
- The records repository takes its one hook from here by absolute path, `git -C ~/agent-team-records config core.hooksPath ~/agent-team/bin/hooks/records-git`, which `team-doctor`'s `records hooks` line checks: its `pre-commit` refuses a records commit that adds an email address at a public provider or any image (a screenshot is never kept in git), naming each path, never the address.
  It also refuses a commit that stages a `models.toml` that does not read, naming each problem `team-models --check` finds in the staged file, so a broken one never reaches another machine.
- One scan, `bin/lib/data-check`, holds both data rules: that hook runs its `records` policy, and CI's `data` job its `code` policy (no email address outside the fixture domains, no image, no `node_modules/` path), after gitleaks over the PR's commits.
  Its rule on addresses is `email_kind` and `refused_emails` in `bin/lib/team.sh`, which `team-post` holds a worker's post and a capture's text to as well.
  A test that needs an address uses `example.com`, `example.invalid` or another fixture domain `bin/lib/data-check`'s header lists, and builds one at a real provider from a variable, so the file never holds one written out.
- Every session is denied skipping the hooks (`--no-verify`, `git commit -n`) and setting, unsetting or overriding `core.hooksPath` (reading it stays allowed), so the setup lines above are Daniel's to run.
  Those deny rules are a speed bump, never the guarantee: git accepts too many spellings for a deny list to cover, so the hooks and `dev`'s protection are what hold the rule.

## Tests and shellcheck

- `tests/run` runs shellcheck (CI pins 0.11.0) on every shell script in `bin/`, `tests/`, `servers/` and `toolkits/`, then the whole bats suite, then the toolkit tests, then the Rust check; `tests/run shellcheck`, `tests/run bats`, `tests/run toolkits` and `tests/run rust` run one part each, as the CI jobs do; `tests/run bats --shard <k>/<n>` runs one shard of the bats files, as CI's `test-shards` jobs do, whose `test` job keeps the required id.
  `tests/run bats --changed [<base>]` runs only the bats files a change reaches, by the repository's naming, from the paths changed since `<base>` (default `origin/dev`) and in the working tree; its header says which files each path reaches.
  `tests/run shellcheck --changed [<base>]` checks only the shell scripts among those paths and each script that sources one of them, directly or through another, so a changed library is checked where it is read; it checks nothing, and says so, when the change reaches no shell script, and `--list` prints the scripts and checks none.
  `tests/run rust` checks the Cargo workspace in six steps, each printed first as `rust: <step>`, stopping at the first that fails: `cargo fmt --check`, `cargo clippy` with `-D warnings`, `cargo nextest run`, `cargo test --doc`, `cargo-deny check` on `deny.toml` (which fetches the advisory database), and `deny.toml`'s refusal of `tests/fixtures/rust-deny/`, offline; it names a missing `cargo`, `cargo-nextest` or `cargo-deny` and `team-doctor` first.
  It sets `CARGO_BUILD_JOBS` and `NEXTEST_TEST_THREADS` as the bats part chooses its count (but leaves cargo's default where that is `nproc`), and `RUSTC_WRAPPER=sccache` when that is unset and `sccache` is on `PATH`, and takes no heavy-run lock alone, since the skeleton builds in seconds; once it passes 5 minutes or 4 GiB on home-pc, it goes under `team-heavy`.
  `tests/run rust --changed [<base>]` runs it only when a Rust path changed since `<base>` (the root's Cargo, clippy, deny and toolchain files, `tests/run`, `ci.yml`, `rust-macos.yml`, or a path under `crates/`, `tests/fixtures/rust-deny/`, `toolkits/rust/` or `tests/toolkits/fixtures/rust-crate/`), else says so and passes, and `--list` prints those paths; its header has the exact list.
  Its bats files run in parallel, one bats per file and as many at once as `TEAM_JOBS` says when set, else as the team's CPU budget allows when a team home is found (`team-capacity jobs`, 3 at minor on 12 cores), else as there are CPUs (CI, a fresh clone), so every file must stay independent of the others; its last line is the wall time and the most files it ran at once.
  It stops a bats test that runs past `TESTS_TEST_SECONDS` (default 600) and a bats file that runs past `TESTS_FILE_MINUTES` (default 40), each failing with the test's or the file's name, so a hang names itself long before CI's job ends.
  `team-checks` gives the commands it runs `TEAM_JOBS` from `team-capacity jobs` unless it is set.
  `tests/shards` splits them by each file's seconds in CI (a file the timings lack weighed by its bytes): on CI, the latest successful run's, which the `shard-plan` job reads with `tests/shards update --to` on every run, so the shards there never need a refresh; elsewhere, and on CI only when that job cannot read a run, the committed `tests/timings.tsv`.
  So when `tests/run` names a bats file slower than its timing, find what slowed it; refresh `tests/timings.tsv` with `tests/shards update` only for a local run whose timings have gone stale.
  A removed bats file takes its row in `tests/timings.tsv` with it, as `tests/repo.bats` holds.
  Every part but `shellcheck` alone, `rust` alone and a `--list` (a shard's or `--changed`'s) runs under the machine's heavy-run lock (`bin/team-heavy`, which `team-checks` takes for the local checks too), so two suites on one machine queue instead of overlapping, each in a process group (and on Linux a scope) of its own that leaves a cost sample, and the sandbox clears `TEAM_HEAVY_HELD`, `AGENT_TEAM_TASK` and `TEAM_JOBS` so the tests take their own.
  No session runs a whole test suite on the team's machine (Daniel's rule, 2026-11-15): a worker runs only the tests of the code it changed and the whole suite runs in CI, but for a project with no CI, whose builder runs it once at its end until the project moves to CI-only (`sops/ci-only.md`).
  What runs where: a builder of a project whose `projects.toml` entry has `branch_ci`, as agent-team's has `ci.yml`, runs only `tests/run shellcheck --changed` and the single test files it wrote or changed on the machine, and the suite on GitHub, whose `shellcheck` job checks every script.
  At its round's end it pushes its branch, a ticket branch too, and runs `team-ci-run <project> <branch> <sha>` in the background, which waits through `team-ci-wait --run` on `ci.yml`'s run of that exact head (one already there, as the PR's own is when a PR is open, else one it starts with `workflow_dispatch`), and it reports `DONE` or `PR` only once that exits 0.
  So the heavy-run lock queues only what still runs here, a `tests/run` by hand, `team-checks`' local checks of a project that lists them, a builder's local end-to-end run and a gate's, and `team-stack`'s steps that make or remove a stack's network (`sops/docker.md`), and `tests/run bats --changed` stays a by-hand tool that no brief or role names.
- A PR to `dev` is checked on GitHub: `.github/workflows/ci.yml` runs its jobs (`shellcheck`, `test`, `toolkits`, `rust`, `data` and `zizmor`, with the shard jobs `shard-plan`, whose timings the shards split by, and `test-shards`, which `test` waits for), all on Linux, on every PR to `dev` and to `main`, on each trial commit a merge queue builds (`merge_group`, its `checks_requested` type) and by hand (`workflow_dispatch`), which is how `team-ci-run` starts a run on a builder's branch when CI has none of its head.
  On a trial commit the `data` job reads what it adds to the commit the queue built it on (the merge group's base and head shas).
  The `rust` job runs `tests/run rust --changed` from that same base on a pull request and a trial commit, so it checks only a change that reaches a Rust path and passes at once on any other, and `tests/run rust` whole by hand, with cargo-nextest and cargo-deny at `tools.lock`'s pins, each archive checked by its SHA-256, and the toolchain `rust-toolchain.toml` pins; the `toolkits` job installs that toolchain too and sets `RUST_TOOLKIT_TESTS=require`, so the rust toolkit's real-cargo cases run there and a skip fails; `tests/repo.bats` holds both.
  Each job has a time limit (`timeout-minutes`), about twice its longest recent run, and each that runs bats one above `tests/run`'s file limit, which `tests/repo.bats` holds.
  `dev`'s protection and `projects.toml`'s `required_checks` for `agent-team` require each job by its id, so renaming a job changes a required check, and `team-merge` merges only with every one passed on the PR's exact head.
  `tests/repo.bats` holds the jobs but the shard jobs to the registry fixture's `required_checks`, and each shard job to the job that waits for it, and each workflow's triggers, and no workflow runs on a push, a schedule or `pull_request_target`.
  The `zizmor` job audits the workflows offline with zizmor, pinned by version and sha256 as gitleaks is, and fails on any finding; an accepted one is ignored on its own line as `# zizmor: ignore[<audit>] <reason>`, which `tests/repo.bats` holds, with no zizmor config to ignore more.
  `.github/workflows/zizmor-online.yml` runs the same zizmor on every PR to `dev` and to `main` and by hand, never on a trial commit, with the run's read-only token, for its online audits (an impostor commit, a known-vulnerable action, ref confusion); it is never a required check, since it depends on GitHub's API, and `tests/repo.bats` holds its triggers and its zizmor pin to `ci.yml`'s.
  A project that still lists `local_checks` in `projects.toml` has them run through `bin/team-checks`, in a fresh detached worktree of the head: by `team-merge` before it merges, and by reviewers on the head they review; `agent-team` lists none, so for it `team-checks` says so and passes.
  `.github/workflows/rust-macos.yml` runs the Rust check on one `macos-15` job, `rust-macos`, on every PR to `dev` and to `main` and by hand, never on a trial commit, on the `rust` job's terms (what a change reaches on a PR, the whole workspace by hand) and `tools.lock`'s macOS pins, which `tests/repo.bats` holds.
  It is required by nothing and holds nothing: `bin/lib/advisory-checks` names it, which `team-ci-wait`, `team-merge`, `team-catch-up` and `team-land` pass over, and a red one is fixed in a task of its own (`sops/merging.md`, "The checks no merge waits on").
  The Bootstrap workflow (`.github/workflows/bootstrap.yml`) runs only by hand: `team-bootstrap` on a fresh macOS runner and in an Arch container, which installs real tools.
- The toolkit tests are `node --test` files in `tests/toolkits/`, run after `servers/install`: each starts a toolkit's server exactly as its `.mcp.json` declares, with `op` stubbed and a throwaway MongoDB in Docker (for `vercel-read`, a fake of Vercel's API on the loopback instead), and speaks MCP to it over stdio (`tests/toolkits/helpers/` documents the helpers); the rust toolkit has no server, and its test runs its hooks on stub cargo and, where the pinned toolchain is installed, on real cargo, skipping those cases otherwise unless `RUST_TOOLKIT_TESTS=require`.
  The prototyping host's tests (`proto-*.test.mjs`) run each of `playwright-core`'s pinned browsers, skipping one the machine lacks with the reason but failing under `CI=true`, so CI's `toolkits` job installs all three with `--with-deps`.
  Each test file's header comment says what it checks and against what.
  No test reaches 1Password or production: the test `PATH` refuses to start if a real `op` is on it.
  `owned` (`tests/toolkits/helpers/process.mjs`) ends a process a test started, and every process below it, when the test ends, passed, failed or timed out, since a child left running holds `node --test` open; the prod-mongo tests hand it each restore drill, rehearsal, `team-heavy` and `flock` they start.
  `tests/run toolkits` gives each test and hook a 5-minute limit and ends each file's process once its tests have, so a stuck test fails with its name long before CI's job limit.
- One file: `tests/vendor/bats-core/bin/bats tests/<name>.bats`; one test: add `-f '<part of its name>'`.
  A toolkit test file: `node --test tests/toolkits/<name>.test.mjs`; one test: add `--test-name-pattern '<part of its name>'`.
- Tests run the real scripts in a sandbox (`load helpers/common`, then `sandbox` in `setup`): `TEAM_HOME` and `HOME` are temporary, `claude`, `gh`, `curl`, `op`, `systemctl`, `launchctl`, `busctl` and `systemd-run` are stubs, and git is real.
  The sandbox's `TMPDIR` is the test's own `$BATS_TEST_TMPDIR/tmp`, so every script under test and every inner bats makes its temporary files where bats removes them, and a test run leaves nothing in `/tmp`.
  The sandbox's `TEAM_CGROUP_ROOT` holds the cgroup tree and `/proc` that `team-capacity place` and `check` read, empty until a test writes them, so no test moves the machine's processes; `team-capacity sample` reads the machine through its seams, which the sandbox sets to an idle one (`TEAM_MEMINFO` 24 GiB available of 32, `TEAM_READING_PROCS` no process, `TEAM_READING_CPUS` 12) and a test may rewrite or unset.
  The sandbox also pins each clock seam of `bin/` named `TEAM_*_NOW` or `TEAM_*_TODAY` (`TEAM_CURRENT_NOW`, `TEAM_SWEEP_NOW` and `TEAM_COMPACT_HOLD_NOW` at 2026-11-15T12:00:00Z, `TEAM_QUEUE_TODAY` at 2026-11-15), so no fixture date falls due on the real clock, which `tests/repo.bats` holds: a test sets a seam itself only for another instant, and a test of the real clock unsets it.
  The sandbox's `TEAM_SYSTEM_ROOT` puts the library's system tool directories (treehouse's `/usr/local/bin` on Arch) inside it, so a PATH a test trims never gets the machine's own tools back on it.
  It also stands for `/` in the session tmp `team-close` and `team-load-check` remove, `/tmp/agent-team-T<n>`, so no test removes a live task's.
  The sandbox refuses a TMPDIR under `/home` or `/Users` (a job's own tmp under HOME, say), whose paths the ledger reads as a machine's HOME: run the tests with one outside them, as the default is.
  A script run from this checkout has the reviewer App on, since `bin/lib/review-app` names it, while a copy of `bin/` (`copy_bin`) has it off: a test that needs either says so, with `review_app_on` or `review_app_off`.
  A copy of `bin/` has the worker login off too, whatever this checkout commits: a test that needs it on says so with `worker_login_on`, which also writes the login's file into the sandbox's HOME.
  `tests/helpers/common.bash` documents the helpers.
- macOS assesses each new executable file on its first run, about a quarter of a second each, so a test never writes or copies an executable it could share: `stub_command`, `copy_bin` and the doctor's version stubs hard-link a read-only copy made once per run (`shared` in `tests/helpers/common.bash`).
- No test reads the records of the checkout it runs in, so the suite passes on the code alone: a test that needs a real-shaped registry or secrets manifest copies it from `tests/fixtures/`, and `team-doctor`'s `records` line checks the team home's real ledger, registry and secrets description.
- A jq program that includes a module of `bin/lib` also includes, after it, every module that one includes, directly or not (`include "workers"; include "time"; include "ledger";`), which `tests/repo.bats` holds.
  jq 1.8.2, Homebrew's on macOS, loads a module before the ones it includes unless the program loaded them first, and frees the definitions that only another module calls, so a call into one reads freed memory and may fail an assertion ("Unknown function type"); jq fixed it after 1.8.2 (jqlang/jq#3620), and a program's includes load last first.
- Scripts and tests run on Linux and macOS: on macOS `bin/lib/platform.sh` (sourced by the library and the test helpers) puts Homebrew's GNU coreutils, findutils, sed, grep and `flock` first on `PATH`, so GNU forms are fine and BSD-only ones are not.
  CI runs no part of the suite on macOS, only the Rust check, so a failure of a script or a bats test that only macOS shows is seen only when the suite runs on a Mac.
- Repo invariants are tests too: every executable in `bin/` answers `--help` with its header, every `bin/team-*` script is named in `roles/coordinator.md`, which is held to the caps in `tests/coordinator-manual.bats`, no tracked Markdown or template outside the records (`bin/lib/records`, kept as written) has an em dash, and the Layout above stays a list, one thing per line of at most 300 characters, alphabetical within each list.
  A test runs `git -C`, `--git-dir`, `--work-tree`, `rm -r` or a git line's `cd` on a variable path only as `${var:?}`, so an empty variable stops its line instead of reaching the code checkout or the team home, which `tests/guard-paths --check` holds through `tests/repo.bats`, and `tests/guard-paths` rewrites.
  The check reads only what the test file's own shell expands, so a single-quoted `bash -c` body or a quoted heredoc's stub, which expands its variables when it runs, is guarded by hand.
  A test kills the pids of a process search (`ps -A`, `pgrep`, `pkill` and the rest) only when the search is bound by its owner (`-U` or `-u`) and by `$BATS_TEST_TMPDIR` or `$BATS_FILE_TMPDIR`, as a path its filter holds or the environment it reads (`own_pids` in `tests/helpers/common.bash`), which `tests/bound-kills` holds through `tests/repo.bats`: the sandbox stubs no `kill`, and a filter that matches every process sends TERM to the whole desktop session.
  No test file or helper runs a bare `wait`, which `tests/repo.bats` holds: bats runs a test's time limit countdown as a background job of the test's own shell, so a bare `wait` waits out the whole limit, and a test waits on the processes it started, by their pids.
- Every PreToolUse hook entry, in `settings/*.json`, `coordinator.settings.json`, `assistant.settings.json`, `assistant-read.settings.json`, `bin/lib/gate-claude-settings.json` and a toolkit's `hooks/hooks.json`, sets `"onFailure": "block"` and a whole-number `timeout` from 1 to 120 seconds beside its `command`, which `tests/repo.bats` holds, so a guard hook that fails or hangs blocks the call; `team-doctor`'s `guard hooks` line runs `scratch-only-edits`, `command-guard`, `lease-fence` in each of its modes and `session-records-guard` on a harmless Bash call, `assistant-discord-guard` on a read of `#assistant`, and `session-records-guard` on a Read outside the session records as well, since a guard that always fails then blocks every call it sees.
  Every hook entry of `settings/*.json` is in exec form, a `command` with no blank or quote and an `args` array, which `tests/team-worker.bats` holds: Claude Code runs a shell-form hook through a confined session's `CLAUDE_CODE_SHELL_PREFIX`, and the team's hooks must run outside the domain.

## Script conventions

- Bash 5 (the library refuses older), `set -euo pipefail`, then the library: `source "$(dirname "${BASH_SOURCE[0]}")/lib/team.sh" "$@"`; `bin/lib/team.sh`'s header lists what it provides.
- The header (the comment block under the shebang) is the script's usage and its `--help`, which the library prints; exact commands live there and nowhere else.
- The team home is found as "The team home" says; `TEAM_HOME` is not exported, so pass it to a sibling script explicitly.
- The code checkout is the directory above `bin/` (`~/agent-team`): code (roles, settings, templates, plugins, hooks, toolkits) comes from the script's own checkout, never from the team home.
  In settings files and a toolkit's `.mcp.json`, `@TEAM_CODE@` names the code checkout, `@TASK_DIR@` the team home's `tasks/T<n>/` and `@WORKTREE@` the session's worktree by its real path; `team-worker` fills them in, and `claude-coordinator` fills `@TEAM_CODE@`.
- Exit codes: 0 done, 1 refused or a check failed (`die`), 2 a malformed command line (`usage_error`), 75 try again later.
- A temporary file or directory is made with `team_mktemp` (`bin/lib/temp-files.sh`), never a bare `mktemp`, and a script's own exit action is set with `team_exit_trap`, never `trap ... EXIT` once the library is sourced, since the library's one EXIT trap removes the files on every end, a signal included, and a script that ends by `exec`, which runs no EXIT trap, calls `team_tmp_clean` first; `tests/repo.bats` holds the first two.
- The ledger changes only through the library's `ledger_append`, which checks each event against `bin/lib/ledger-contract.json` and that the script is its kind's writer, or one of them, and, under the ledger's lock, a `refusing_writers` script's event against the task's state by `bin/lib/lifecycle.json`; a new kind or field goes in the contract first.
  A kind the contract marks `"push": true` (Daniel's word or an outside fact) is committed and pushed the moment it is logged by the library's `ledger_push`, which each of its writers calls once after its last event, as `tests/repo.bats` holds.
- The registry is read only through `team-project`; a new key goes in its key lists and in its header, which documents every key.
- A script reaches Discord's API only through `discord_api` and GitHub through `gh`, but for the reviewer App's calls, which go through `review_app_api` and `curl`, since `gh` takes a token only from its environment or its login; and it never prints a secret.
- A script reaches GitHub as the session's login, the worker login when one is named, unless it is the owner's: `use_owner_login` for a script that is the owner's throughout, as `team-merge` is, or `owner_gh` (`with_owner_login` for a bounded call) for one call, all in `bin/lib/github-login.sh`.

## Markdown

- One sentence per line; keep normal Markdown structure.
- The plain dash "-", never the em dash.
- Daniel is "they".
