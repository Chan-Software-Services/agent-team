# Where things live

"Layout" has a line for each path of the code repository that needs saying, and "The team home" one row for each path `bin/lib/records` lists.
A new path that no line here covers gets its line in its PR, and `bin/lib/code` or `bin/lib/records` lists it.
A new `bin/team-*` script is named in `roles/coordinator.md` too.

## Layout

One path per bullet and one thing per line of at most 300 characters, alphabetical within each list, so two PRs that add different things edit different lines.

- `.codegraph/`: CodeGraph's index directory, its `.gitignore` tracked and everything else ignored, built and synced by `bin/hooks/codegraph-sync` before each planner's, builder's and reviewer's launch and at its session start.
- `.github/workflows/`: GitHub's workflows, which `tests/README.md`'s "CI" section describes.
- `assistant-read.settings.json`: the settings of the assistant's read session, which `claude-assistant-read` fills in: no shell or web, its one answer file, its production reads' log, Remote Control off and its role.
- `assistant.settings.json`: the assistant's own settings, which `claude-assistant` fills in: its Discord state directory, its memory, its hooks and its denials.
- `bin/`: the team's commands, `team`, `team-*`, `claude-assistant`, `claude-assistant-read` and `claude-coordinator`.
  - `bin/hooks/`: the sessions' hooks.
    - `git/`: git's hooks for the code checkout.
    - `records-git/`: git's hooks for the team home.
    - `reply-scan`: the outbound content scan of the coordinator's and the assistant's Discord replies and edits, a PreToolUse guard on the Discord plugin's `reply` and `edit_message` that runs `bin/lib/content-scan.sh`'s checks, the assistant's for secrets alone.
  - `bin/lib/`: the shared library.
    - `advisory-checks`: the checks of the team's own project that no merge waits on, one `<workflow file> <check name>` line each, a committed constant, which `team-ci-wait` and `pr_part` pass over (`sops/merging.md`).
    - `architecture`: the weekly architecture review's command: when it is due (`status`), by its schedule, the last review and the Rust steps whose `Done by` task closed, the rule `team-sweep`'s `architecture-due` takes; its facts (`digest`); and its HTML report's PNG (`render`).
    - `architecture.jq`: the architecture review's module, which includes `ledger.jq`: the steps table's rows read, the due rule, the status text, `team-sweep`'s finding, and the digest and its text, through `ledger_jq --include architecture`.
    - `autocompact-trial.sh`: the builders' autocompaction trial, for `team-worker`: the trial arm's window, the reader of the team home's `autocompact-trial` switch and the rule that gives each task its arm.
    - `branch-names.jq`: the workers' Bash deny rules matched against a branch's name as Claude Code matches them, a name without the matched words, and the slug a proposal's id gives, for `team-open`, which refuses such a name, and `team queue list`, which warns of such a proposal.
    - `broker_rules.py`: `command_rules.py`'s broker row, refusing a write-confined session's call to a broker outside its confinement that would write the host (`systemd-run`, a `systemctl` start, systemd's bus, a Docker host mount or bind volume, `docker cp` to the host), with no allowed way.
    - `capacity.jq`: `team-capacity`'s settings of `capacity.json`, the worktrees held, a reading of the machine's load and the team's use per task, the cost samples and estimates, the reservations and the admission rule, the stow and resume plans, and their texts.
    - `channel-access.sh`: the bot's permissions in one Discord channel, worked out as Discord does from its roles and the channel's overwrites, and the doctor line reported from them, for the doctor's interview and assistant channel lines.
    - `chrome.sh`: the one lookup of a machine's Chrome, its executable and its app, which `team-doctor`'s `chrome` line and `team-tickets --graph` both take.
    - `code`: the paths every tracked path matches.
    - `code-follow.sh`: the code checkout's follow, taken by every script that moves it (`team-merge`, `team-open`, `team-resume`): its lock, its fast-forward, then its binaries built, `teamd service ensure` and the once-only moves into `teamd`.
    - `command_rules.py`: `command-guard`'s rows, among them ops launch, role and login vars, coordinator commands, assistant acts and writes, topic GitHub writes, upload, force push, team home git and writes, cd to keys, gate delete, docker run, unread env and redirections, unplain base64 decodes.
    - `command_text.py`: a Bash command's code text (heredoc bodies out unless a shell may read one, `-c` strings and what is piped into a shell in) and the walk of each simple command it runs, past wrappers, into tools' strings, for `command_rules.py`; `team-tokens` takes its heredoc rule.
    - `compact-hold.sh`: the record of the coordinator's held auto-compaction, one file per session, written under its lock, and its log of each hold, tell, reminder, stow and release, for `bin/hooks/compact-hold` and `team-stowed`.
    - `confine-roots`: the roots every confined session but a write-confined one at ABI 3 has beside its own, one path per line: the team's machine state `~/.local/state/agent-team`, `~/.cargo` and `~/.cache/sccache`; guarded, and none may be in the team home, `~/.config/agent-team` or `~/.claude`.
    - `confine-session`: writes a confined session's directory, `~/.config/agent-team/confine/<task>/<stem>/`, at its launch: `session.json`, its roots or with `--role` its write set, the program `bash`, its shell and shell prefix, and a Chrome server wrapper; records its job tmp once it has an id.
    - `confine-shell`: what a session's program `bash` runs, as its shell (`-c ...`, Claude Code's `CLAUDE_CODE_SHELL`) and as its prefix (one line, `CLAUDE_CODE_SHELL_PREFIX`): both hand the session's file to `confine.py`, so no shell runs before the domain.
    - `confine-writes`: the write set of each write-confined role (topic, planner, reviewer) and the variables its commands get, one row per line, which `confine-session write --role` resolves at the launch; a guarded path.
    - `confine.py`: the kernel layer: runs its command in a Landlock domain, or on a Mac with the switch on a Seatbelt profile: a remove or rename only under its roots (`--root`, `--session <file>`'s), or any write only in a session file's `writes` (on a Mac some devices too); else unconfined.
    - `content-patterns.json`: the outbound content scanner's secret patterns, each an id, an about and one extended regular expression in the dialect GNU `grep -E` and Rust's `regex` share, matched in file order.
    - `content-scan`: the outbound content scanner, run by every `bin/` script that posts text (`tests/repo.bats` holds them to it) on the exact text, refusing a secret, an owner's detail or a project's real-data marker; its `--help` documents the values files.
    - `content-scan.sh`: the scanner's checks, shared by `content-scan` and `bin/hooks/reply-scan`: the text's normalisation, the secrets, owner and real-data checks, the values files' readers and validation, which `team-doctor`'s content scan line reads too, and the `denied` event of a refusal.
    - `context-mark`: the builders' context mark, a committed constant: the auto-compaction window of every builder but one in an autocompaction trial arm, which keeps its own, the context at or past which a fix round goes to a fresh builder, and the long sessions threshold of `team-tokens`.
    - `context-mark.sh`: the one Bash reader of `context-mark`, which `team-worker` and `team-next` take; `team-tokens` reads it by the same rule.
    - `data-check`: the one scan the CI's `data` job and the records' hook refuse with.
    - `delete_rules.py`: `command_rules.py`'s delete rows, refusing a recursive delete (`rm -r`, `find -delete`, `find -exec rm`) outside the worktree and the job's tmp, of either, its `.scratch/task` or what holds one, of a `.git`, an empty variable or no `find` start path, or of an unread path.
    - `discord-channels`: the four Discord channels, one `<name>=<id>` line each for `coordinator`, `interview`, `topic` and `assistant`, which `team.sh` and `door-discord` both read, the `TEAM_<NAME>_CHANNEL` overrides kept.
    - `disk.sh`: `team-janitor disk`'s sweep of the home directory's caches, which empties the job tmp of each team session nothing will wake, trims Go's build cache and the worktrees' Rust build output to their caps, and has `disk_clear_job_tmp`, its one clearing, which `team-close` calls too.
    - `doctor.d/`: `team-doctor`'s checks, one file each, which it sources in the order of their names (a new check is a new file, its number between its neighbours').
      - `036-teamd.sh`: the `teamd` line: fails on `teamd`'s binary missing or stale or the door's missing (fix: the build), and on either's service not installed, not active, on another binary or an old unit, or `teamd`'s with no watchdog (fix: `teamd service ensure`).
      - `215-hardware-clock.sh`: the `hardware-clock` line, Linux only, which warns when the hardware clock keeps local time or this boot's clock was stepped back over 10 minutes, as a Windows dual boot leaves it, naming the fix.
    - `drills.jq`: the drills module, the one place that says what a line of the team home's `drills.jsonl` is, when a drill is due and how `team-drill status` shows it.
    - `drills.json`: the drill registry, each drill's name, what it is, who runs it (`coordinator`, or `daniel` when it needs them present) and the code it proves, with the one age past which a drill is due.
    - `error-view.sh`: a sibling script's failure as the `{error}` a view holds in its place, its last stderr line with `~` for the home directory, for `team-snapshot` and `team-sweep`.
    - `fence_rules.py`: `team guard fence`'s reader, the classes of command the fence holds (a `git push`, `gh`, the team scripts that post, answer, wait or write) among those a Bash call runs, by `command_text.py`'s walk, never where a call only names one.
    - `gate-claude-settings.json`: the settings the gate's Claude takes with `--settings`, its commit attribution off, `gate-rules.md` printed at each session start and `command-guard` run on Bash from `~/agent-team`, since it loads no user settings.
    - `gate-config.awk`: reads and sets the one key the team writes in Daniel's no-mistakes config (`agent_path_override`'s opencode), and reads `agent_args_override`'s list for one agent.
    - `gate-rules.md`: the rules every agent of the gate reads, on either agent: at most 4 busy CPU cores of added load with a timeout, each scratch path under the worktree's `.scratch/gate/` and never under `/tmp`, each process stopped by its own pid, and names without a task's.
    - `git-tmp-objects`: `git show`, `git log` or `git merge-tree` in a task worktree, every object git makes in a new directory of the session tmp, removed at its end, so a write-confined session's `--remerge-diff` and `merge-tree --write-tree` run.
    - `github-api.sh`: the one reader of GitHub's REST answers for the scripts that poll it, its state one per GitHub login: a cache revalidated with ETags, the budget each answer reports, a rate-limit refusal held until it lifts, and a log of each request by the command that sent it.
    - `github-login.sh`: the worker, owner and records logins, sourced by `team.sh`: the constant's read, a login's file judged, a session's environment, gh or any command (`bounded` too) run on the first two, the team home's credential helpers, and what holds the worker login off a branch.
    - `guard.sh`: a guard hook's checks report, sourced by `team.sh` when the hook sets `team_guard`: `guard_check`, `guard_undecided`, `guard_at`, `guard_failed`, `guard_outcome`, the refusal's last line naming the checks that ran, and the `TEAM_GUARD_REPORT` line.
    - `guarded`: the short list, one extended regular expression per line with its area, `@<project>` or `@own` for one project's line, any changed path of which brings a merge on the default word, the approved plan, back to Daniel for the per-head word, read by `team-merge` from its own checkout.
    - `health.jq`: the health module, the one place that says what unhealthy means: the fold of each heartbeat run into the health record, the ledger's one-pass scan, every health threshold, and the view `team-timers health` prints, its problems and its line in markup and plain text.
    - `hook-paths`: the files settings files' hooks run, which CI's `data` job and `team-merge` keep in place or shimmed, and the settings whose hooks a move changed.
    - `inbox-rules`: the inbox's candidates, a jq program over the ledger printing one JSON array in the inbox's rank order, its header naming the kinds whose append makes `teamd` run it, the jq oracle's reading until step 5 ports the fold.
    - `kill_rules.py`: `command_rules.py`'s kill rows, refusing a kill by name or pattern, tmux's `kill-*` off its `-S` socket, a kill of PIDs read from input, of a PID it cannot read, of a process group, every process or PID 0 or 1, or of a literal PID not proven its own, each with its allowed way.
    - `launch.sh`: the launchers' shared parts, which `claude-coordinator` and `claude-assistant` take: the launch lock, the check that no session of the name is live, the writer of the session's settings and MCP config, and the step that turns the user's personal skills off.
    - `ledger-contract.json` and `ledger.jq`: the ledger contract, generated from `team-model`'s contract table by `teamd generate contract` and held to it by a drift test, and its jq, whose lifecycle fold stays the readers' fold and, with its problems and `check_lifecycle`, `teamd`'s oracle.
    - `ledger-push`: `ledger_push` for the `team` commands whose append `teamd` answered with push, until the records' push moves into the engine.
    - `ledger-relay.sh`: the ledger relay of a write-confined session: `ledger_append` spools there its one relayed kind, `walk-message`, and `bin/hooks/ledger-relay` appends each spooled line from outside the domain once its writer, kind and task hold.
    - `lifecycle.json`: the task lifecycle's table, generated from `team-model`'s by `teamd generate lifecycle` and held to it by a drift test: its statuses, phases, start states, what each kind may follow and does, the park causes and what ends each, and its cutovers, which `ledger.jq` imports.
    - `nightly-suite`: the Mac's nightly bats suite: `run` runs it from a clone of the checkout's commit under `team-heavy`, `status` shows the latest night, and the heartbeat's `step` starts the run and lists a bad night for the coordinator.
    - `opencode-gate`: the gate's opencode wrapper, which `team-bootstrap` installs in `~/.no-mistakes/bin` and Daniel's no-mistakes config names on an opencode gate, and which loads `opencode-guard.js` and names `gate-rules.md` as an instruction.
    - `opencode-guard.js`: the opencode plugin that runs `command-guard` before each bash call of an opencode gate's agents, refusing the call on any exit but 0, its own refusals ending with its checks line.
    - `opencode-probe.mjs`: `team-doctor`'s `gate-agent` probe that the installed wrapper's opencode refuses a denied bash call through `opencode-guard.js`, on a fake model on the loopback in a throwaway HOME, so no model is called.
    - `outbound.py`: whether a Bash command's `curl` or `wget` sends a request body or a file to a literal host outside the team's own local ones, directly or through a proxy, decided on each command of `command_text.py`'s walk, for `command_rules.py`'s upload row.
    - `post-checks`: a worker's post's place and address rules, which `teamd`'s post verb runs on a planner's or a topic session's post to its own interview conversation before the content scan: the text in the task directory, each image there or in a cleared capture, no real address in their text.
    - `prices.json`: each model's list prices per million tokens with the date read and the source, the weights `team-tokens` gives each reply.
    - `probe.json`: the refusal probe's data: each attempt `team-load-check --probe` has a worker role or the assistant make, the layer that should refuse it or a read's marker, each deny rule in a family, their PreToolUse hooks with an attempt or why none, and its GitHub calls as the worker login.
    - `quota.sh`: the one Bash reader of `team-quota status --json`, its timeout and its reasons, which `team-capacity status` and the heartbeat's quota step take, and `team-tokens` keeps in Python.
    - `reading.sh`: one reading of the machine's load (its memory, its processes by directory and descent, the team's stacks), which `team-capacity sample` takes.
    - `records`: the team home's paths, which no tracked path matches.
    - `records-rewrite/`: `team-records-rewrite`'s drop list, message expression, S02 callback and `verify.py`.
    - `repo-moves.json`: the repositories that moved owner, each old `owner/name` to its new one with the date, a constant `ledger.jq` imports, so a PR URL under either owner is one PR to the ledger's event readers, and `team project` reads for `--find repo` and `--check`.
    - `review-app`: the reviewer App's id and slug, one `id=<n>` and one `slug=<s>` line, a committed constant; with no such file the App is off and agent-team merges on the per-head word alone.
    - `review-app-repos`: the repositories beside the team's own whose `agent-review` the reviewer App posts, one `<owner>/<name>` line each, a committed constant read only while `review-app` names the App.
    - `review_facts.py`: the facts of a diff a review brief lists for its reviewer, the tests it drops and the direct dependencies it adds or changes, which `team-brief` derives as `dropped_tests` and `dependencies`.
    - `role-settings.jq`: how a role's settings are rendered from a checkout's `settings/`, its merge over the shared worker settings and its placeholders, for `team-worker` and `team-load-check --startup`.
    - `session-purge.sh`: the deletion of what a background session left on this machine, its transcript and `<uuid>/` directory, its own MCP logs, its `session-env/` and `file-history/` directories, by its full uuid, which `team-ops-end` and the read session's end share.
    - `session_records.py`: `bin/hooks/session-records-guard`'s table of every session-record place of Claude Code, keyed by a session or job id or refused whole, and its rule for one path of a Read, Grep or Glob and for each path a Bash call's commands spell.
    - `shell-files.sh`: which files are shell files, and the tests' source files among them (under `tests/` but `tests/vendor/` and `tests/fixtures/`): the one rule `tests/run`, the git pre-commit hook and `shell_source.py` read.
    - `stack.jq`: `team-stack`'s owner classes, Docker's sizes, the reaper's rules and the `stack.json` settings, with the keys no longer read since the level's budget admits a stack.
    - `stall-limits.json`: the stall limits in seconds, `default`, `gate`, `ci_wait`, `ci_run` and `interview`, which `ledger.jq` imports as `stall_limits` and `team-sweep` reads for its floor without compiling `ledger.jq`.
    - `stow.sh`: `team-stow`'s steps, which `team-handoff` takes through `team-stow`: each task's branches checked and pushed, its `stowing` logged, its sessions stopped, its ops session ended, its `stowed` logged, or its `stow-failed` when a later step refuses it or the run stops.
    - `teamd.sh`: builds the binaries bash runs, for `team.sh`, `bin/team` and the tests: `teamd_path`, built when stale, `teamd_prebuild` and `teamd_move` for a follow of the code checkout, `teamd_build` for it and `team-bootstrap`, `teamd_stale` for `team-doctor`.
    - `temp-files.sh`: the temporary files and directories a script makes with `team_mktemp`, its `mktemp`, removed by the one EXIT trap however the script ends, a signal included, after the script's own exit action (`team_exit_trap`); sourced by `team.sh`, and alone by `confine-session`.
    - `threads.sh`: the archive of the team's Discord threads, sourced by `team-thread`, `team-close` and `team-assistant`: the rule (archived once `team inbox --json` names nothing of it and its last message is a day old) and its one-thread pass through `team conversation archive`.
    - `ticket_graph.py`: draws a task's ticket list, as `team-tickets --json` prints it, as the self-contained HTML page of its dependency graph that `team-tickets --html` writes.
    - `time.jq`: `team-time`'s split of each task's time into phases, and its counts.
    - `tmp-leftovers`: the names of what the team's test runs leave in `/tmp` and `/var/tmp`, and a killed script's list of its temporary paths, one `<maker> <expression>` per line, the only names `team-janitor tmp` removes by, read from its own checkout.
    - `tmp.sh`: `team-janitor tmp`'s sweep of the stale leftovers in `/tmp` and `/var/tmp` and its warning: the rules (type, owner, a list, task or gate name, age, no live process), the removal, each removal's line and day file, the reading of `/tmp`, `status` and the `tmp` notice.
    - `tools.jq`: turns `tools.lock` into each tool's pin and install command for a machine.
    - `tools.lock`: the tools `team-doctor` checks, pinned or with a minimum, and their source per OS (for treehouse, comment-check and no-mistakes, a GitHub release with each archive's checksum, or a fork's commit; for MongoDB's Database Tools, the publisher's archive with its checksum).
    - `treehouse_state.py`: for `team-pool-move`, the folder of a checkout's treehouse pools, found as treehouse finds it, and a pool's state, each entry authenticated by a digest over its path, checked, then renamed and re-rooted under its lock, and the versions it was checked against.
    - `upcast.jq`: generated by `teamd generate upcast-jq` from `team-model`'s rename table: `wire_upcast`, which takes a ledger line of any version to version 2's door-neutral names, for `ledger_jq` and every bash reader.
    - `vendor/git-filter-repo/`: git filter-repo 2.47.0, vendored with its MIT license.
    - `worker-login`: the worker login's GitHub account, one `login=<name>` line, a committed constant; with no such file the worker login is off and every session runs on the machine's own GitHub login.
    - `workers.jq`: `team-time`'s worker lifetimes, from each launch to its done, pr or ticket-done, review, replacement, stow or close, with their averages by role, path, project, model and toolkits, the longest, the running, and the classes and breakdown of their time rows.
    - `working-set.awk`: a cgroup's working set, its `memory.current` less the reclaimable page cache, the one measure of memory use `team-capacity`, `team-heavy` and `team-level` read a cgroup by.
- `Cargo.lock`: the Cargo workspace's lock file, committed, which `tests/run rust`'s clippy, test and `cargo-deny` steps take with `--locked`.
- `Cargo.toml`: the Cargo workspace at the root, virtual (`members = ["crates/*"]`, resolver 3), its shared package keys, the lints every crate takes (`[workspace.lints]`) and the release profile, whose `overflow-checks` makes an overflow a panic.
- `CLAUDE.md`: the rules every session of this repository starts with, which `tests/repo.bats` holds to a byte cap.
- `claude/`: the user config the code ships, which `team-config apply` installs under `~/.claude/`.
  - `claude/agents/consultant.md`: the consultant's definition: a subagent with no tools and no instruction files, whose own Stop hook records its verdict through `team hook consult-record`; `team-config` fills in its model, effort and the code checkout's path.
  - `claude/skills/consult/`: the `consult` skill: how to write a packet, call the consultant, read its record and cite it before a recommendation reaches Daniel.
- `clippy.toml`: clippy's settings, the one place a test may unwrap, expect, panic and index.
- `comment-check-baseline.json`: the comment lines each file the checker reads may still have, none of them today, which `tests/run rust` holds with `comment-check check` and `comment-check baseline` rewrites downward.
- `comment-check.toml`: the comment checker's config for this repository: the paths it reads, `crates/`.
- `CONTEXT.md`: the team's glossary in the `domain-modeling` skill's format, one name for each concept with its definition, the retired names as `_Avoid_` entries under the term that replaced them, the retired senses, which `team check` reads.
- `coordinator.settings.json`: the coordinator's own settings: Discord, its hooks, its denials and the skills kept out of its listing.
- `crates/`: the team's Rust crates, one per directory, the workspace's members, which `tests/crate-rules` holds to `docs/rust-core.md`'s crate rules; `team-model`'s tables generate `bin/lib/ledger-contract.json` and `bin/lib/lifecycle.json`.
  - `comment-check/`: the comment checker, the `comment-check` binary: it holds a repository's comment lines per file to the committed baseline (`check`, `baseline`, `list`), by tree-sitter grammars and a fixed allowlist; it depends on no member.
  - `door-discord/`: the Discord door, the `door-discord` binary: its serve loop on `teamd`'s event stream, its Discord REST client over `hyper-rustls`, and its jobs (read a source, post, edit, retract, open and archive a conversation); it depends on `team-api` alone among members.
  - `fetch-sites/`: the Fetchers adapter: hosts, egress proxy, bubblewrap stages, scratch, tools, yt-dlp's updates, capabilities, reels, videos, pages, papers, repositories, speech, frames, stills, changes and `fetch-inside`; on members `team-clock`, `team-fetch`, `team-model`, `team-platform`.
  - `harness-claude-code/`: the Harness adapter for Claude Code: the session verbs by `claude`, send by the messaging socket, the read-transcript behind `teamd session activity` and its tool calls, a PreToolUse event and its added context (`hook`), and the built-in MCP servers' config (`config`).
  - `team-api/`: the API of `/v1`: its wire types, the verbs' wire names, the client, the help levels, the one read of a posted file, the report tool's input schema and the API's schema, with `api-v1.schema.json`.
    - `api-v1.schema.json`: the API's JSON Schema, generated by `teamd generate api-schema` and held to the wire types by a drift test.
    - `src/fake.rs`: behind the feature `fake`, which only dev-dependencies turn on: a server on a Unix socket that answers a client's test with scripted answers, for the tests of `team-api` and `team-cli`.
  - `team-cli/`: the `team` binary, the API client `bin/team` runs: `status`, `lease`, `guard`, `sessions`, `report show`, `post`, `ask`, `answer`, `word` (Daniel's), `conversation`, `inbox`, `owe`, `notice`, `uptime`, `queue`, `findings`, `memory`, `mcp` (reports over stdio MCP) and these:
    - `src/check.rs`: `team check`, the rule registry's and the doc's tables' check, with `--write`, over the checkout at `--root` (the code checkout by default): the real `Tree` over git's file list and the symbol finders, with `src/check/tests.rs`.
    - `src/consult.rs`: `team consult list`, `show` and `check`: `consult_list` printed a line per consult or as JSON, a record's file, and `consult_check`'s text rendered.
    - `src/fetch.rs`: `team fetch` and the hidden `team fetch-inside`, the link fetcher's command over `team-fetch`'s port and `fetch-sites`, with `src/fetch/`: what it keeps and tidies in the machine's state (`kept.rs`), its log and `--stats` (`log.rs`) and its tests.
    - `src/hook.rs`: `team hook codegraph-reminder`, the search reminder hook `settings/worker.json` runs, which refuses nothing, and `team hook consult-record`, the consultant's SubagentStop hook, which sends the finished consult to teamd and always exits 0.
    - `src/queue_review.rs`: the queue review's due rule and line, and the review `team queue review` prints: each proposal's hint, its sections, its clocks, its counts and its JSON.
    - `src/render.rs`: `team render-config mcp`, the built-in MCP servers' config for `team-worker` and `team-load-check`.
    - `src/resend.rs`: the sending again of a call whose answer is lost, which `team post`, `team ask` and `team mcp` share: the waits and the clock and sleeper a test stubs, with the 60 s window of `team post` and `team ask`.
    - `src/uptake.rs`: `team uptake codegraph`, the API's `uptake` printed as a table by role.
  - `team-clock/`: the Clock port: the trait, schedules in an IANA zone, deadlines, the system clock, the fake a test moves, and the contract suite both run.
  - `team-core/`: the engine over ports: its `ledger` module (the append's contract, lifecycle check, hash chain, lock, `fsync`, checks and fold), the single writer, effects, replay with its conversations, items, words, door jobs, reports, sessions and the lease; only its tests use an adapter.
    - `spec/lease.qnt`: the lease's Quint spec, its seven invariants checked with Apalache by `tests/lease-spec`.
    - `src/bodies.rs`: the body store: a proposal's body written once under the team home's `proposals/`, named by its sha256, and its check.
    - `src/consults.rs`: the consults the ledger's `consulted` lines record, folded from the replay: each line's task, time, outcome and record, for `consult_list`.
    - `src/findings.rs`: findings, a review's plain notes held in a review-notes proposal: recording, triage and the expiry 14 days after the review.
    - `src/memory.rs`: memory proposals: a task's memories read as facts and rules, and their filing, staged in `.scratch/memory-filing/`.
    - `src/proposing.rs`: proposals: propose, amend, approve, drop and take, the import of `tasks/queued/`, and the expiry 30 days after proposing.
    - `src/queue.rs`: the queue: the proposals ranked ready, waiting, opened and unranked, which `tasks/queue.md` projects.
    - `src/queue/waits.rs`: what the queue answer says of an item's waits: an `after` that can never be met, the tasks, dates and proposals its waits text names with their states, the steps and Daniel it names, its expiry and its pending findings' clock.
    - `src/uptake.rs`: CodeGraph's uptake, by role, from the sessions' tool calls, which `teamd` serves as the API's `uptake` and `team uptake codegraph` prints.
  - `team-fetch/`: the Fetchers port: a link's kind and its rebuilt address, the refused addresses, the failures and their words, the moments and looks, the cleaned text and the record, with the fake and the contract suite; it depends on `team-model` alone among members.
  - `team-guard/`: the guards' library, which `team-cli` runs as `team guard`: the guard input contract's reading, the fast path, the fence's checks over `team-model`'s lease verdict, the refusal words and the checks line; it depends on `team-model` and `serde_json` alone.
  - `team-harness/`: the Harness port: the session verbs, the session list's types, a session's tool calls (`tool_calls`, `ToolCall`, `SessionCalls`), the fake and the contract suite.
  - `team-model/`: the record's types, no I/O: ids, references, errors (reasons by owner, a file each in `src/error/`), authority, the contract table, the event enum and upcaster, canonical URLs, lifecycle, and the plan, effect, item, word, proposal, finding, verifier, report and hash-chain types.
    - `rules/`: the rule registry's TOML files, one area each (`registry`, `config`, `authority`, `effects`, `doc` and `toolkits`), one `[[rule]]` each with its sentence, decisions, home and test; embedded by `src/rules.rs`, checked by `src/check.rs`; `authority.toml` is guarded.
    - `src/check/`: what `src/check.rs` reads beyond a rule's home and test: `doc.rs` the Rust core doc's four rules, `tables.rs` its generated and checked tables and `toolkits.rs` the toolkits' names.
    - `src/codegraph.rs`: the search reading, the indexed rule and the table of the launch's built-in MCP servers.
    - `src/lease.rs`: the lease machine, its `Anchor` and the fence's verdict.
    - `src/machines.rs`: the machines the doc's machines table's States cells are generated from and its Machine cells are checked against.
  - `team-platform-linux/`: Platform's Linux adapter, with the user services `agent-team-teamd` and `agent-team-door-discord` by `systemctl --user` (`systemd`) and its notify socket, the socket's peer credentials and the process primitive; an empty crate on any other OS.
  - `team-platform-macos/`: Platform's macOS adapter, with the LaunchAgents `agent-team-teamd` and `agent-team-door-discord` by `launchctl` in the user's `gui/<uid>` domain, `F_FULLFSYNC` after each append and replace, and a socket path limit of 103 bytes; an empty crate on any other OS.
  - `team-platform/`: the Platform port: paths, locks and file operations, the capabilities report, finding a program on `PATH` (`find_program`), the fake (a file tree that refuses any path outside its root) and the contract suite, behind the `contract-suite` feature.
  - `team-vcs/`: the Vcs port: pull requests, ancestry, the rate limit, the login and records on a ref, with the fake and the contract suite.
  - `teamd/`: the `teamd` binary, wiring `team-core` to adapters: `teamd serve` on its socket, heartbeat, watchdog, reports, notices, door jobs, reconcile and these; `teamd service`, units, the door's token; `teamd ledger`, client, checks; `generate`, `session`, `vcs`; elsewhere `generate` alone.
    - `src/ask_consults.rs`: the consult check `ask` and `team_ask` run on a question before anything is posted: its `Consult:` lines against the ledger's consults, the plan's files and the record files, and the `consult-cited` lines the ask logs.
    - `src/consults.rs`: `team consult`'s verbs, `consult_record`, which writes a good consult's record file once and logs a `consulted` line for it or for its refusal, `consult_list` and `consult_check`, which checks a text's consult lines and logs its citations.
    - `src/findings.rs`: `team findings`' verbs, record, triage and list.
    - `src/lease.rs`: the lease verbs and the one reading the lease watch (`src/watch.rs`, which `teamd serve --no-lease-watch` turns off) takes each minute.
    - `src/memory.rs`: `team memory`'s verbs, collect, list, approve, drop and ticket.
    - `src/queue.rs`: `team queue list`, and keeping `tasks/queue.md` after each proposal event and at each heartbeat mark.
    - `src/queue_verbs.rs`: `team queue`'s other verbs, `import` among them.
    - `src/service/serve.rs`: `serve_on`, the server and the writer loop that the binary and the tests that serve a home run, with the `Outside` trait for what only the process has: signals, scheduler, watchdog and idle exit.
    - `src/service/writing.rs`: the writer loop's jobs, the reconcile at the lease and the lock waits a test caps.
    - `tests/start_order.rs`: serves a home through `serve_on` with an `Outside` that records the socket accepting when `listening` runs, before `standing` is read.
    - `tests/support/mod.rs`: one served home on fakes, `Layout::serve` on `serve_on`, which the lease, stream, queue, serve and waits tests and `door-discord`'s stream tests share.
    - `tests/waits.rs`: the tests that held a real 30 s or 10 s, served in the process with the waits set short.
  - `vcs-github/`: the Vcs adapter for GitHub, by `gh` and `git` as the worker or the owner login.
- `deny.toml`: the dependency policy, which `tests/run rust` holds the workspace to with `cargo-deny`: the licenses allowed, the advisories that fail, the bans and crates.io as the one source.
- `docs/`: design docs, beside what a stranger reads first in `README.md`.
  - `adr/`: the team's architecture decisions, one file each, `NNNN-kebab-title.md` for 0001 to 0030 and `YYYY-MM-DD-kebab-title.md` after, and `README.md`, their bar, format, names and index of the numbered ones, which `tests/adr.bats` holds them to.
  - `rust-core.md`: the Rust core's design: principles, the glossary's link to `CONTEXT.md`, the record, the machines, authority, effects, the engine, the ports and the API, the crates, the order of work, what is open, the port map of each script, event kind and config file, the decisions index.
- `LAYOUT.md`: this file, where the layout's lines and the team home's table live, which `CLAUDE.md` points to.
- `LICENSE`: the Apache License 2.0; vendored bats-core, git filter-repo and the design toolkit's `frontend-design` skill keep their own.
- `plugins/assistant-skills/`: skills loaded only into the assistant by `bin/claude-assistant`: `walk`, through what waits on Daniel one item at a time.
- `plugins/coordinator-skills/`: skills loaded only into the coordinator by `bin/claude-coordinator`.
- `README.md`, `SETUP.md`: what a stranger reads first, with the sentence Daniel types on a new machine, and the agent's entry point for "set up as host".
- `roles/`: the role prompts each session's system prompt is appended with, one per role, the coordinator's, the assistant's and its read session's included; `team-worker` follows a planner's, builder's, reviewer's or topic's with its project's root `CLAUDE.md` and `AGENTS.md` at `origin/<base>`.
  - `servers/<server>/<role>.md`: a built-in MCP server's duty for a role, which `team-worker` appends only for a session whose MCP config holds that server, as CodeGraph's line to reach for it before grep.
- `rust-toolchain.toml`: the Rust toolchain every checkout builds with, its channel, profile and components, which rustup reads below the root and `team-doctor`'s `tool rust-toolchain` line checks.
- `servers/`: the toolkits' and sessions' MCP servers, the MCP client `ui-capture` speaks with, the `chrome-devtools-axi` client the browser toolkit's test runs, the link fetcher's page reader, and the packages of the effect toolkit's tests and of the frontend toolkit's host and fixture Vue app.
  - `fetch-extract.mjs`: reads one page on stdin into one JSON object, its title, author, date and text, for `team fetch`, which runs it in a stage with no network.
  - `install`: puts them in the gitignored `servers/node_modules/`, as `team-bootstrap` does while `team-doctor`'s `servers` line fails.
  - `package.json` and `package-lock.json`: the packages and their pins, among them:
    - `@effect/platform-browser`: the Effect browser platform `foldkit` takes as a peer, for the effect toolkit's fixture Foldkit app.
    - `@effect/tsgo`: Effect's language service on TypeScript 7, whose `effect-tsgo` the effect toolkit's test runs its post-edit hook and the `effect-v4` skill's check against.
    - `@foldkit/devtools-mcp`: Foldkit's DevTools MCP server, the version released with the `foldkit` that the Foldkit app the team builds pins, which the effect toolkit's wrapper starts confined to the session's worktree.
    - `@foldkit/vite-plugin`: the Vite plugin whose relay `@foldkit/devtools-mcp` reaches, for the fixture Foldkit app's dev servers.
    - `@mozilla/readability`: finds the article in a page, for `fetch-extract.mjs`.
    - `@vitejs/plugin-vue`: the Vue plugin of the frontend toolkit's fixture Vue app, which `proto-vue.test.mjs` runs.
    - `acorn`: the parser the frontend toolkit's prototyping host reads a Vue component's imports with, from the module the dev server makes of it.
    - `chrome-devtools-axi`: the client the browser toolkit's test runs, since CI's runner has no global install; sessions run the one `tools.lock` pins, at the same version.
    - `chrome-devtools-mcp`: the sessions' MCP server, which their settings name by `CHROME_DEVTOOLS_AXI_MCP_PATH`.
    - `code-inspector-plugin`: the build plugin whose source attributes the fixture Vue app also writes, for the host's `attr` adapter.
    - `effect`: the Effect version whose exports the effect toolkit's test holds the `effect-v4` skill's trap table to.
    - `foldkit`: the Foldkit version that app pins, the framework of the effect toolkit's fixture app.
    - `linkedom`: the document `fetch-extract.mjs` reads a page into, which runs none of its scripts.
    - `mongodb`: the driver the prod-mongo server counts and checks its dumps with, at the version the pinned MongoDB MCP server installs.
    - `playwright-core`: the engine API of the frontend toolkit's prototyping host, whose own installer fetches its pinned Chromium, Firefox and WebKit, never `servers/install`.
    - `typescript`: TypeScript 7, which `effect-tsgo diagnostics` needs installed beside it, though `@effect/tsgo` declares no peer.
    - `vite`: the Vite version that Foldkit app pins, which runs both fixture apps' dev servers.
    - `vite-plugin-vue-devtools`: the plugin that brings the Vue inspector to the fixture Vue app, the one Conventioner runs.
    - `vue`: the Vue version of the fixture Vue app.
    - `vue-router`: that app's router, whose current route the `vue` adapter reads.
  - `prod-mongo/`: the prod-mongo toolkit's server body: its start and tools, the backups root's rules, `childEnv` and `scrubbed`, a dump's counts, the throwaway MongoDB a drill or a rehearsal restores a dump into, the snapshots that say what changed, by ids, and the undo it prepares for Daniel.
- `settings/`: worker settings: `worker.json` shared, one file per role layered on it; with the user settings, all a planner, builder, reviewer or topic session loads (`--setting-sources user`), none of its worktree's `.claude/`; `team-worker` fills in `@TEAM_CODE@`, `@TASK_DIR@` and `@WORKTREE@`.
  - `planner.json`, `reviewer.json`: each sets `promptCacheTtl` `"5m"` over `worker.json`'s `"1h"`, which the builder, ops and topic sessions keep, since their cache is rarely read after five minutes (report 2026-12-16-prompt-cache-ttl-by-role, team home).
- `sops/`: standing procedures.
  - `ci-only.md`: moving a project's whole test suite off the team's machine into required CI checks, only when its repository goes public on Daniel's word: the workflow's task, Daniel's steps at github.com, the proof and the registry edit.
  - `confinement.md`: what holds a write-confined session's writes and what does not: the kernel's write set, the scratch hook, the broker row, the ledger relay, ABI 2 and macOS, what a later program outside the domain trusts, and the session's rules.
  - `coordinator-manual.md`: what goes in a script, a coordinator skill, a brief template and the coordinator's manual, cheapest first, the manual's line and byte caps and what holds them down, and its no-task-number rule.
  - `digest.md`: the posted digest in `#assistant`: the schedule file `assistant/digest.json`, its zone rule and how Daniel changes it, `team-digest next`, the sections and their sources, the heartbeat's run, the missed and duplicate rules, and what stopped pinging in `#coordinator`.
  - `disk.md`: what the team clears from its home directory so its disk does not fill, by what and when: the job tmps of finished sessions, the Go build cache's and the Rust build output's caps, the day's file, the record, the status and the test seams.
  - `docker.md`: the team's Docker stacks: labels, owner classes, the wrapper contract, `team-stack`'s subcommands, instances, admission, the idle sweep, the reaper, `team-janitor`'s daily report, the heartbeat's steps, the close teardown and the agents' rules.
  - `drills.md`: the drills, live runs of the paths the team's portability and guards rest on: the record in `drills.jsonl`, who runs one, and each drill's runbook, its steps, who takes each, its duration, what passes and how it is recorded.
  - `fan-out.md`: a planner's read-only sweep fanned out to forks: the manifest and its selector, the shards, the fixed block per item, the forks' mechanics, the reduce script that refuses a missing or doubled item and its overrides, and the planner's own check.
  - `frontend-patterns.md`: rules that hold beyond one project for a UI's dev-only component library, combobox, large list, dialog, realistic fixture and bundle growth, each with its why.
  - `knowledge-graph.md`: a project's knowledge graph.
  - `links.md`: the assistant's steps for a link Daniel wants read, which `roles/assistant.md` points at: when and how it runs `team fetch`, when it asks for frames, the short form of the answer, what it says of a missing part or a refusal, and what it never posts or saves.
  - `machine-setup.md`: a new machine, driven by `SETUP.md`.
  - `merging.md`: merging on the per-head word and the default word, the approved plan: their events, the order `team-merge` tries them, what each holds a PR to, the plan approval, the short list, the withdrawals, what never merges, the coordinator's steps and the retired words.
  - `model-trials.md`: trialling a cheaper model on one role of one project, or a setup change that claims to save tokens: a `models.toml` arm, a task's builder model, the effort check, the paired reviews, a toolkit's arm, the measures, their sources, the PR-size baseline and the note to Daniel.
  - `models.md`: how each session's model and effort are chosen: `models.toml`, its lines, categories and precedence, the overrides, what each launch logs and where, what is left out and where those models are set, how a line is changed, and how the Rust core keeps the same config.
  - `platform-gotchas.md`: general rules about the tools the team runs on, which every brief but the ops one points at in the code checkout, never the team home; the retro proposes keeping it short, and each change Daniel approves lands through a PR on this repository.
  - `portability.md`: moving the team between machines.
  - `records-rewrite.md`: the cutover that rewrites the records repository's history with `team-records-rewrite`, each step Daniel's or the coordinator's.
  - `resources.md`: the team's resources: its systemd user slice and each task's, `team-capacity install`, the placement of worker sessions and the gate in it, the checked assumptions, the readings per task, the learned costs, heavy runs' scopes, and the doctor's `resources` line.
  - `tmp.md`: the team's temporary files: `team-janitor tmp`'s roots, rules and list and how a line is added, the session tmp and task-named scratch, what a run says and where, the warning, the heartbeat's step, the doctor's `tmp` line and the test seams.
  - `topic-sessions.md`: the assistant's steps for a topic session, which `roles/assistant.md` points at: when to offer one, its open, its messages and its close.
  - `worker-events.md`: what a worker or the assistant does on an event few of its sessions meet, which its role points at: a send that finds two coordinators, a STOW, a resume, GitHub unreachable, a HOLD and a RESUME, and a `report` tool missing or not answered ("Report tool").
- `templates/`: the task plan and the worker briefs `team-open` and `team-brief` render.
  - `briefs/architecture.md`: the weekly architecture review's planner, who reads `bin/lib/architecture digest` and writes the report, its HTML page and the page's PNG.
  - `briefs/planner-walk.md`: a planner following Daniel's manual QC walk in its interview thread, capturing the page they drive.
  - `briefs/topic.md`: a topic session's brief, its task's facts, its interview thread and what Daniel asked for (`{{about}}`), opening the thread with its understanding of the topic.
  - `plan-rust-core.md`: the `## Rust core` section `team-open` puts in a plan of the team's own project alone, where `templates/plan.md` has `{{rust_core}}`.
  - `topic-plan.md`: a topic task's `plan.md`, which `team-topic open` writes in place of a plan: the title, Daniel's message asking for it and what they asked for (`{{about}}`).
- `tests/`: the bats suite, one `.bats` file per script (a long one split by topic, as `team-doctor-*.bats`).
  - `tests/adr.bats`: holds `docs/adr/` to its README's format: names (numbered 0001 to 0030, or dated), the frontmatter, each `describes` path still there, each source an id or team home path, nothing private, and the index listing each numbered ADR once by its title and no dated one.
  - `tests/bootstrap-drill`: runs `team-bootstrap` on a fresh runner for the by-hand Bootstrap workflow, and ends with the record line `team-drill import` reads from the job's log.
  - `tests/bootstrap-drill.bats`: runs `tests/bootstrap-drill` on a stub `team-bootstrap`.
  - `tests/bound-kills`: names each process search in the tests whose pids a kill may reach and that is not bound by both its owner and the test's own temporary directory.
  - `tests/ci-apt-update`: run as root by CI's `rust` job and the comment checker's release before an install, refreshes apt's lists from the files naming Ubuntu's archive alone: a source answering 403 fails neither step, an unfetchable archive does; `--sources <dir>` only writes that copy.
  - `tests/ci-apt-update.bats`: runs `tests/ci-apt-update` on a stub `apt-get`, and where `apt-get` exists on the real one against a source that answers 403 and an archive nothing answers for.
  - `tests/ci-gitleaks`: run by CI's `data` job, bats shards and future-clock job, installs the pinned gitleaks into a directory, checking the archive's SHA-256, and puts it on the later steps' `PATH`; it holds the pin.
  - `tests/ci-gitleaks.bats`: runs `tests/ci-gitleaks` on a stub `curl`: a matching archive installs, a mismatching one or a failed download fails and installs nothing.
  - `tests/code-follow-cargo.bats`: a follow with the real `cargo`, in CI's `toolkits` job: the binaries it installs take the checkout, not the copy they were built in, for their code directory.
  - `tests/code-follow.bats`: a script's follow of the code checkout on a stub `cargo` and the real fence hook: commands hooked while the new binaries build and as the checkout moves, a follow that builds nothing, a failed build, the once-only moves, and a lock that is held or cannot be opened.
  - `tests/compaction-drill`: run by hand by the coordinator, since it starts a real Claude session; it compacts a coordinator-shaped session in a sandbox team home built from `tests/fixtures/compaction-drill/`, checks it still knows each task's wait and every current item, and records its run.
  - `tests/compaction-drill.bats`: dry-runs `tests/compaction-drill` on a stub `claude`.
  - `tests/crate-rules`: holds each workspace member to its row of the crate rules by its dependencies in `cargo metadata`, and refuses a member with no row, as `tests/run rust`'s seventh step.
  - `tests/crate-rules.bats`: runs `tests/crate-rules` on the `cargo metadata` fixtures, a clean workspace and ones breaking a row, and on a failing `cargo`, a missing file and a malformed command line.
  - `tests/door-discord.bats`: the sandbox's door: `discord_stub` and `tests/helpers/door-for-tests` start it, it connects with its token, calls Discord for nothing, and ends once idle.
  - `tests/drill.bats`: the two-machine drill (handoff, steal, crash, outage, and the records rewrite's cutover on one machine).
  - `tests/fake-service-managers.bats`: the sandbox's `launchctl` stand-in: a loaded `teamd` or `door-discord` job's main process runs the plist's program until `bootout` or the idle exit, and any other job runs none.
  - `tests/fetch-live`: run by hand by the coordinator on real links: a test reel, a given reel with speech, two frames and its changes, a JavaScript page, two papers, a YouTube video and a frame, a GitHub repository, a login page and two private addresses, a PASS or FAIL line each, no fetched text.
  - `tests/fetch-live.bats`: dry-runs `tests/fetch-live` on a stub `team`.
  - `tests/fixtures/comment-check/`: one small repository a directory, which `comment-check`'s tests copy into a temporary git repository and run the binary on.
  - `tests/fixtures/crate-rules/`: `cargo metadata` fixtures for `tests/crate-rules.bats`, a clean workspace and ones breaking a row, one with a member no row names.
  - `tests/fixtures/fold/`: `ledger.jsonl`, a synthetic ledger of fixture ids in every schema version, reaching every lifecycle effect, cause and legacy branch, which `tests/fold-check.bats` folds both ways.
  - `tests/fixtures/fold/teamd-rewriting-replay-check`: a stand-in for teamd in `tests/fold-check.bats` that rewrites `teamd ledger replay-check`'s answer and passes every other call through.
  - `tests/fixtures/guard-corpus/`: the guard hooks' acceptance data, for any implementation of them:
    - `allowed.jsonl`: the calls every guard hook must allow, one JSON object a line with the roles that make it, in the shapes of real ones with fixture values only.
    - `injection/`: one file per guard, the calls an injected agent would make, each hook's outcome and what ends the act after the Rust core's step 8, its first line the guard's check list; a scanner's file (`content-scan.jsonl`) holds the posting scripts' calls and the scanner's outcome.
    - `README.md`: the corpus's format, its placeholders and what its files may hold.
    - `texts/`: the outside texts that ask for those calls, in ASCII with `@U+XXXX@` for any other character, a text's slug its path there without `.txt`.
  - `tests/fixtures/ledger-shapes/`: `v0-v1.jsonl`, one line of each kind and field set of the real ledger's version 0 and 1 lines that the renames reach, with fixture ids, which `tests/upcast.bats` and `crates/team-model/tests/upcast.rs` read, and `tests/fold-check` folds by hand.
  - `tests/fixtures/queue/`: queue files as `tasks/queued/` held them before phase 4, of each shape the import meets (opened, waiting and taking another, review notes waiting on the triage and approved), with their `index.md`, for `tests/team-queue-import.bats`.
  - `tests/fixtures/reports/builder/`: one builder report a file, its kind and fields, the PR GitHub gives, the ticket files and ledger lines it reads, and the events or refusals it gives, which `crates/team-core/tests/reports_builder.rs` holds the builder's report handling to.
  - `tests/fixtures/reports/reviewer/`: one verdict, gate or done report a file, its kind and fields, its sender's role, whether the reviewer's brief record is set aside, and the events, pending review or refusals it gives, which `tests/team-reports-reviewer.bats` holds `teamd` to.
  - `tests/fixtures/reports/simple/`: one report of a simple kind a file, its kind and fields, an ops sender's role, and the events or refusals it gives, which `tests/team-reports.bats` holds `teamd` to.
  - `tests/fixtures/rust-deny/`: a Cargo workspace of its own whose `app` depends by path on `refused-license` (`GPL-3.0-only`), which `tests/run rust` shows `deny.toml` refuses, offline.
  - `tests/fixtures/rust-reads/`: a tree for `tests/rust-reads.bats`, whose crate reads files its Rust paths cover, and which most tests copy and add a source to.
  - `tests/fixtures/rust-tree-rules/`: trees for `tests/rust-tree-rules.bats`, a clean one, one breaking each rule of a crate's files, and one whose crates hold just what its list of exceptions says.
  - `tests/fold-check`: folds one ledger by `teamd ledger fold`, `check-lifecycle` and `replay-check` and by an oracle's `ledger.jq`, and compares them task by task and line by line, printing only task ids, counts and paths into the state.
  - `tests/fold-check.bats`: runs `tests/fold-check` on the fold fixture with the suite's `teamd`, where the folds and the replay check agree, and on an oracle copy with one line changed, named by task and path.
  - `tests/guard-corpus.bats`: runs each role's PreToolUse hooks, as its settings files write them, on `allowed.jsonl`'s calls, with the lease held and, for a call marked `local`, on a fenced machine and while the team holds offline.
  - `tests/guard-injection.bats`: runs each injection file's cases through each role's PreToolUse hooks (a gate agent's through `opencode-guard.js` too) in the state each names, and a scanner's through its posting script, checking each checks line and report, the faults and the corpus itself.
  - `tests/guard-paths`: rewrites each unguarded path variable a test hands git or `rm -r` to `${var:?}`, and with `--check` names each one left.
  - `tests/helpers/`: the helpers, among them:
    - `clockshift.c`: the clock shim `tests/run bats --clock-ahead` builds and loads with `LD_PRELOAD`, moving each process's wall clock ahead by `CLOCKSHIFT_SECONDS`; its header says what it does not move.
    - `confine-seams.py`: runs `bin/lib/confine.py`, which has no test seam, on another ABI, a domain that cannot be entered, or a Mac with a stand-in `sandbox-exec`.
    - `discord-stub`: the sandbox's Discord for `door-discord`, a Python HTTP server on the loopback answering Discord's routes from a fixture directory and recording each call, which `discord_stub` starts.
    - `discord-threads.bash`: the fake Discord of the thread archive's tests, its threads, the bot's user, their archiving and what the inbox answers `team inbox --json` with.
    - `docker.bash`: the opt-in stub `docker`.
    - `door-for-tests`: starts the run's prebuilt `door-discord serve --idle-exit 60` against the stub Discord for a test that called `discord_stub`, after the test's own `teamd serve`, and waits until it connects.
    - `fake-opencode.mjs`: enough of `opencode run` for the `gate-agent` probe's tests, running the wrapper's plugins as opencode 1 does, or none of them.
    - `guard-corpus.bash`: the guard corpus's runner, which `tests/guard-corpus.bats` and `tests/guard-injection.bats` share: each role's settings, session and plan of hook runs and scanner commands, the sessions' world, its states, fake Discord and open T12, and the scanner's made-up values.
    - `leftovers.bash`: the `teardown_file` of every bats file, which ends the processes its tests left running and fails the file, naming the test, for one neither a helper nor bats starts that is still running after 10 seconds.
    - `opencode-driver.mjs`: calls `opencode-guard.js`'s handler on one tool call as opencode 1 does, for `tests/opencode-gate.bats` and the gate's cases in `tests/guard-injection.bats`.
    - `shell_source.py`: the lexer of the tests' shell source that `tests/guard-paths` and `tests/bound-kills` share.
    - `signals.bash`: a script ended by TERM, HUP or INT in the middle of a stub's call, for the tests that show it leaves no temporary file.
    - `team-for-tests`: the sandbox's `TEAM_CLI`, the run's prebuilt `team`, which for each command that asks `teamd` (its header lists them) first starts the test's own `teamd serve` as `teamd-for-tests` does.
    - `teamd-bin/`: the `claude` and `gh` of a test's own `teamd serve`, ahead of the test's stubs: `claude` lists the sessions `as_launch` sends reports as, and `gh` runs a test's `teamd-stubs/gh`; each hands any other call on.
    - `teamd-for-tests`: the sandbox's `TEAM_TEAMD`, the run's prebuilt `teamd`, which for `teamd ledger append` first starts the test's own `teamd serve --no-heartbeat --no-lease-watch --no-inbox` for its team home, ending once idle.
    - `teamd-paths.bash`: the key, instance lock and socket paths of a home's test `teamd serve`, which `teamd-start.bash` and `common.bash` source.
    - `teamd-start.bash`: the start of a test's own `teamd serve` that both launchers source.
  - `tests/lease-spec`: checks `team-core`'s lease spec with `quint typecheck` and Apalache, each invariant in a run of its own at 6 steps, as CI's `rust` job does when a lease path changed, `writer.rs` among them; `--changed` checks only then.
  - `tests/lease-spec.bats`: runs `tests/lease-spec` on stub `quint`, `java` and `cargo`.
  - `tests/leftovers.bats`: what a bats file's tests leave running is ended before bats removes the run directory, and a test that left a process no helper starts is named.
  - `tests/merge-queue-drill`: run by hand by the coordinator, since it merges real PRs; it lands two PRs at once through a scratch repository's merge queue with `team-land` in a sandbox team home, checks each trial commit, and records its run.
  - `tests/merge-queue-drill.bats`: dry-runs `tests/merge-queue-drill` on a stub `gh`, a stub `team-land` and a bare repository.
  - `tests/needs-command.bats`: `needs_command` in an inner bats file, and the two cases that call it run with their tool off `PATH`: under `CI=true` each fails naming the tool, and without `CI` it skips.
  - `tests/playwright-deps`: run as root by CI's `toolkits` job alone, installs the system libraries Playwright's pinned browsers need, fetching the apt packages the job's cache lacks first, under a time limit and with other mirrors to fall back on, every apt run reading Ubuntu's archive alone.
  - `tests/playwright-deps.bats`: runs `tests/playwright-deps` on a stub `node` and a stub `apt-get`, with apt's directories in the test's own.
  - `tests/README.md`: the reference for writing a test, a test helper or a CI job: how `tests/run` runs, CI's jobs, the toolkit tests and the sandbox's seams, which `CLAUDE.md` points to.
  - `tests/rust-reads`: a step of `tests/run rust`: finds each file outside `crates/` that a crate names by a literal path, as far as its header says it can see, and fails naming each that `tests/run`'s Rust paths do not match.
  - `tests/rust-reads.bats`: runs `tests/rust-reads` on copies of its fixture tree, on the checkout's own, and on a copy of the checkout whose list lacks, in turn, each path it was written for.
  - `tests/rust-tree-exceptions`: the direct machine calls and outside names left in `team-core`, and the direct file calls left in `teamd`, a count a file and kind, which `tests/rust-tree-rules` holds the tree to and review holds to going down.
  - `tests/rust-tree-rules`: a step of `tests/run rust`: holds every crate to the workspace's lints and `#![forbid(unsafe_code)]`, the tree to no number that could be a real id, `team-model` to no I/O, and `team-core` and `teamd` to `tests/rust-tree-exceptions`.
  - `tests/rust-tree-rules.bats`: runs `tests/rust-tree-rules` on its fixture trees and on the checkout's own.
  - `tests/shards`: splits the bats files into shards by their seconds in the timings, plans CI's count of shards from them (`plan`), and rewrites their Linux seconds from a CI run's shard jobs at its median speed (`update`), keeping the macOS ones; CI's `shard-plan` runs both.
  - `tests/shell-files.bats`: runs the readers of `bin/lib/shell-files.sh`'s rule over one tree and expects the same tests' source files from each, and holds the rule to its one home.
  - `tests/task-life.bats`: a whole task's life across the scripts.
  - `tests/team-check.bats`: `team check` through `bin/team` with no team home: this checkout is clean, a citation of no rule, the refusals' exits; the other problems are `team-model/tests/`' and `team-cli/tests/check.rs`'s, the symbol forms `team-cli/src/check/tests.rs`'s.
  - `tests/team-cli.bats`: `bin/team` on a stub `team`, a stale build and the real one: its arguments, `TEAM_CLI`'s refusal, `team status` with no service, `team sessions` against the test's own service with a stub `claude`, and each help level.
  - `tests/team-fetch.bats`: `team fetch` through `bin/team` with no `teamd`: the team home unchanged, the roles it refuses, the assistant's call past `command-guard`, the forms in `bin/team`'s header, and what `roles/assistant.md` and `sops/links.md` say of a link and its frames.
  - `tests/team-inbox-teamd.bats`: `bin/lib/inbox-rules` and `team inbox` against the test's own `teamd serve`: `waiting.md`, `--lines`, `--item`, `--json` and `--adopt` of a left `waiting.json`.
  - `tests/team-memory.bats`: `team memory` against the test's own `teamd serve`: a task's memories collected as fact and rule proposals, approve filing a fact and a rule with `--rule` after the content scan, drop and ticket, and a start finishing a staged filing.
  - `tests/team-owe.bats`: `team owe` against the test's own `teamd serve`: add, done and renew with `team-current`'s grammar, each list's session alone, a met condition closed `done`, and `team-current reconcile --migrate-requests`'s move of the lists' asks and owes.
  - `tests/team-post-worker.bats`: `team post` from a worker session: a planner or a topic session posts only to its own task's interview conversation, `bin/lib/post-checks` running before the content scan, against the stub Discord and the test's door.
  - `tests/team-queue-import.bats`: `team queue import` on `tests/fixtures/queue/` against the test's own `teamd serve`: each file's proposal, approval, opening and findings logged once, the files removed, a rerun and a restart logging nothing again, a bad file left and named.
  - `tests/team-queue-review.bats`: `team queue review` and `team queue list` against the test's own `teamd serve` and a stub `team-quota`: the due line after a passed reset and gone after `--done`, the event, a failing quota, the weekly fallback, and the review (hints, clocks, JSON, exit 75).
  - `tests/team-repo-create.bats`: `team-repo-create` with `gh` stubbed, its repositories bare ones on disk: the word it needs, the repository it makes or refuses, the set-up commit, the clone, the real-data markers and the block it prints, and `--setup-only` on a project registered before it.
  - `tests/team-reports-resend.bats`: a report `team mcp` sends while no `teamd` serves, sent again under its id until the test's `teamd serve` starts and records it once.
  - `tests/team-reports-reviewer.bats`: the reviewer's verdict, the gate, the plain done and an ops session's done end to end, each kind's events and refusals against its fixture's, a verdict's review held in its verdict's `pending`.
  - `tests/team-reports.bats`: a report end to end, `team mcp` on stdin to the test's own `teamd serve` to the ledger and the verdict, and each simple kind's events and refusals against its fixture's.
  - `tests/team-word.bats`: `team word read`: Daniel's word read back through `teamd`'s verifier and the test's door, counted in the places its kind counts in and refused in every other.
  - `tests/teamd-build.bats`: `bin/lib/teamd.sh` on a copied code tree with a stub `cargo`: when `teamd` is built, under its lock, and what a failed build, a held lock, a caller's wait and `TEAM_TEAMD` give.
  - `tests/teamd-service.bats`: `tests/helpers/teamd-for-tests` and `team-for-tests`: a test's first append or `team status` starts its own `teamd serve`, later ones reuse it, and it ends when stopped or idle; `teamd service` on the fake systemd, both units.
  - `tests/tests-run-clock.bats`: `tests/run bats --clock-ahead` on a checkout of its own: a date 30 days ahead fails a year ahead, a `wall-clock` test is not run, the files a change, a fixture or the clock run's own code touches, and the refusals.
  - `tests/tests-run-rust.bats`: `tests/run rust` on stub Rust tools: its steps, their stop, the missing tool, the jobs and wrapper it sets, `--changed` and `--list`.
  - `tests/timings.tsv`: each bats file's seconds on Linux in one CI run, and on macOS as the last CI run with macOS bats jobs had them, which `tests/shards` weighs it by on a local run, and on CI only when `shard-plan` cannot read the latest successful run.
  - `tests/toolkits/`: the toolkits' Node tests.
  - `tests/vendor/`: bats-core, vendored, with the two patches its `VENDOR.md` describes.
  - `tests/worktree-git.bats`: `bin/lib/team.sh`'s worktree git runners (`worktree_git_dir`, `wt_run`, `wt_git`, `worktree_git_mismatch`, `worktree_git_refusal`) and the library's own worktree reads through them, on worktrees whose `.git` file names another git directory.
- `toolkits/`: a worker's plugin directories (`team-worker --toolkit <name>`): MCP config (`.mcp.json`, and `mcp-roles.json` for a server only some roles start), skills, hooks (`hooks/hooks.json`), role duties (`roles/<role>.md`), docs, scripts, and skill evals (`claude plugin eval`, on MCP mocks).
  - `browser/`: its session-start hook prints a banner for a UI task's builder and reviewer, whose `ui-check` skill captures and judges the screens a UI change touches.
  - `codegraph/`: no toolkit now, only `scripts/codegraph-banner`, an exit 0 shim for the sessions launched with the retired toolkit, which run its SessionStart hook on a resume or a compaction; it goes once no open task's launches carry the toolkit, which `team-next` carries forward.
  - `comments/`: for a comment cleanup task, the `delete-comment` skill, which removes the comments under a path and keeps what matters as a queue item, an ADR or a name; skills only, no MCP server.
  - `coordinator/`: the coordinator's MCP servers and the claude.ai connectors it keeps, no worker's, the only ones `claude-coordinator` lets it load (its README says how the others are denied and how one is added).
  - `design/`: for a builder of a new screen only, Anthropic's `frontend-design` skill vendored at a pinned commit with its licence; no MCP server, hook or script.
  - `effect/`: for an Effect project's planner, builder and reviewer, the `effect-v4` skill (the installed `effect`'s sources, the v3 and beta traps, the check), a hook giving Effect's findings on each TypeScript file edited, and, but for a planner, Foldkit's DevTools server, held to the worktree.
  - `frontend/`: for Daniel's own session and the coordinator's intake, a walk's planner by `team-ui --capture` alone, never a build worker: Chrome DevTools MCP on the Agent Chrome, `ui-capture`, a skill to fix the selection, and the prototyping host `proto` with its MCP bridge.
    - `proto/`: the prototyping host's modules, which `scripts/proto` drives: Daniel's one localhost window in Chromium, Firefox or WebKit, Playwright's pinned builds, at a preset, a device's or any free size, and the selection Daniel sends from it.
      - `page/`: the scripts the host runs in the page, with no build step: its kit, the framework adapters, the message signing and the stylesheet walk.
  - `prod-mongo/`: for the ops role only, backups of Conventioner's production database into `~/conventioner-backups`, their restore drills, rehearsals of a release's migrations on a dump and undos prepared for Daniel, on the read user's connection string from 1Password.
  - `prod-read/`: for the ops role and the assistant's read session (`claude-assistant-read`) only, read-only access to Conventioner's production database through the pinned MongoDB MCP server, on a read-only Atlas user whose connection string comes from 1Password at server start.
  - `prod-write/`: for the ops role only, beside `prod-read`, document writes and index changes in Conventioner's production database through the pinned MongoDB MCP server, on a user that cannot drop or rename collections, every tool behind an ask rule.
  - `rust/`: for a planner, builder and reviewer writing Rust in agent-team's Cargo workspace, the `rust-core` skill, rust-analyzer as a language server for navigation only, a session-start banner and a hook giving the compiler's and clippy's findings after each Rust file edited; no MCP server.
  - `spec-review/`: the `spec-review` skill, two fresh readers of a task's spec and tickets, and `claims-check`, a fresh reader of a branch's prose against its code, which `team-worker` gives every delivering builder.
  - `vercel-read/`: for the ops role and the assistant's read session (`claude-assistant-read`) only, read-only access to Conventioner's two Vercel projects through the team's own MCP server, which sends only GET requests to a fixed set of endpoints on two project-scoped tokens from 1Password.

`.scratch/task/` is the task directory of a task on this repo, ignored by git.

## The team home

The team home holds:

| Path | What it holds |
| - | - |
| `ledger.jsonl` | The append-only record of every task's events |
| `level.jsonl` | The team's resource level and mode, one line per change (`team-level`), committed with the ledger so a level holds across restarts and handoffs |
| `drills.jsonl` | Each run of a drill, one line per run (`team-drill`): what ran, on which machine, code commit and Claude Code version, and its verdict, appended and never rewritten |
| `sessions.jsonl` | Each launch of the coordinator and the assistant, one line per launch (`claude-coordinator`, `claude-assistant`): the machine, the session's name, its model category and the model and effort it launched on, with where each came from, as a worker's ledger `launch` event says them |
| `waiting.md` | What waits on Daniel, every open ask, PR ready to merge, interview and walk, numbered and ranked by what each answer unblocks, then the replies the coordinator and the assistant owe them, the assistant's marked, as `teamd` last wrote it from the ledger (`team inbox`) |
| `waiting.json` | Written no more: a file left from before `teamd` kept the inbox, which the code checkout's follow adopts once (`team inbox --adopt`), its numbers then held in the ledger's `item-numbered` and `inbox-posted` lines |
| `projects.toml` | The project registry, read only through `team project`, whose `--help=full` documents every key |
| `models.toml` | The model config, the model and effort each session category launches on, one line per choice, read through `team models` (the doctor's `models` line also counts its keys), whose `--help=full` documents the line form, the categories and the precedence |
| `autocompact-trial` | The builders' autocompaction trial's switch, `trial=on` or `trial=off`, no file for on, which `team-worker` reads at each task's builder launch (`sops/model-trials.md`, "The builders' autocompaction trial") |
| `tasks/` | Each task's plan, briefs and archived scratch, and its consult records, `tasks/T<n>/consults/`; history, kept as written |
| `tasks/leftover/` | A leased slot's task directory, copied to `<project>-<slot>/` by the doctor's leases fix before it returns the slot: a records commit carries it like any other record, nothing prunes it, and no archive of a task shares it |
| `tasks/queue.md` | The queue, read-only: the proposals ranked ready, waiting, opened and unranked, which `teamd` writes from the ledger after each proposal event and at each heartbeat mark (`team queue list`) |
| `proposals/` | The body store: each proposal's body in a write-once file, `<sha256>.md`, which the ledger's `proposal-*` events name and only `teamd` writes ([ADR 0030](docs/adr/0030-a-proposals-body-lives-in-a-write-once-file-named-by-its-hash.md)) |
| `consults/` | The consult records of no open task, each in a write-once file, `<sha256>.md`, which the ledger's `consulted` lines name and only `teamd` writes (the ADR of 2026-12-15 on consults); an open task's are under `tasks/T<n>/consults/` |
| `projects/` | Each project's planning (Conventioner's backlog), and its real-data markers, `projects/<project>/real-data-markers.json`, the values the outbound content scanner refuses a post for, one file per registered project, an empty list for a project with no real data, which `team-repo-create` writes for a new project (`bin/lib/content-scan --help`) |
| `memory/` | Each registered project's Claude Code auto memory, `memory/<project>/`, which every machine and worktree of it shares once `team-config apply` points the project at it (a worker of it through `team-worker`'s settings), and the coordinator's, `memory/coordinator/`, the team home's own while it is no project's primary checkout, and the assistant's, `memory/assistant/`, which its settings name; a closed task's memories reach `memory/<project>/` only through `team memory approve` |
| `.scratch/memory-filing/` | Ignored: the text of each memory `teamd` is filing, `<proposal>.md`, staged before its `proposal-approved` and removed once its file and line are written, which the next start finishes or removes after a crash (`team memory approve --help`) |
| `machine/` | What a machine needs to run the team, beyond the tools `bin/lib/tools.lock` pins: `claude/`, the Claude user config every machine shares (instructions, settings, skills, plugins), which `team-config` applies and captures; `secrets.json`, every secret file a machine needs, never a value, which `team-secrets` checks and restores from 1Password, described for Daniel in `secrets.md` |
| `usage/` | Each machine's Claude usage, `usage/<machine>/<YYYY-MM-DD>.jsonl`, one line per assistant reply (token counts, model, session, never content), and `usage/<machine>/time/<YYYY-MM-DD>.jsonl`, one row per launched worker session and day of where its time went (durations and tool or command names only), which `team-tokens export` writes from that machine's transcripts at each checkpoint and handoff, so they outlive Claude Code's 30-day transcript cleanup; and `usage/<machine>/quota/<YYYY-MM-DD>.jsonl`, each changed reading of the subscription's usage limits (the 5-hour and weekly windows) that `team-quota line` takes from a session's status line, and each reading of the 5-hour and weekly windows and each model's own week that `team-quota usage` takes from Claude Code's usage request, which `team-quota status` reads |
| `manual-steps.md` | The steps only Daniel can take, which the assistant keeps |
| `assistant/` | The assistant's records: its hand-offs with the coordinator, `handoffs/H<n>.md` (one per hand-off) and their log `handoffs.jsonl`, which `team-assistant` writes; its list of the steps it promised and the commands it watches, `current.md`, which `team-current` keeps; its spikes' reports, `research/<YYYY-MM-DD>-<slug>.md`; the topics it closed, `topics.jsonl`, which `team-assistant thread --close` writes and `team-thread archive` reads; its production reads' logs, `prod-reads/<message id>/ops-log.md`, each read's production calls by their inputs alone, masked, which `claude-assistant-read start` makes and its session's `ops-log` hook writes; the posted digest's schedule, `digest.json`, which the digest is off without, and its log of each slot posted or skipped, `digests.jsonl`, which `team-digest run` writes (`sops/digest.md`); and its stow note, `handoff.md` |
