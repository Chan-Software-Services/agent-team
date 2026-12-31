# SOP: set up a machine for the team

From T7's draft (2026-10-21), rebuilt by T17 (2026-10-23) to the commands it built.
It covers Arch Linux (the home PC, and the VPS as a headless host) and macOS (the laptop); section 4 lists every macOS difference, and section 5 what differs on a headless host.
Every command it names answers `--help` with its exact usage, which is the reference; this SOP says when to run each.

## 1. What it is for

A new or rebuilt machine ends this SOP as a host: `team-doctor` has no FAIL, `team-load-check` passes, and the machine can take the lease when Daniel wants the team there.
It does not move work in flight; that is `team-handoff` on the machine being left and `team-resume` on this one (`sops/portability.md`).

A host is set up in a **team account**, an OS account of the team's own with no administrator right: `sops/own-user.md` makes it and says what changes for Daniel, and this SOP runs in it.
A host set up before team accounts runs in an account that may use `sudo` until `sops/own-user.md` moves it, so where a step differs between the two, this SOP says both.

**Who performs it:** an interactive Claude Code session on the new machine, after Daniel says "set up as host".
That session starts at `SETUP.md`, which does stage 1 and says how to ask Daniel for each of their steps (in the session with `!`, in their own terminal, or in a browser or app), then follows this SOP.
The team itself (coordinator and workers) runs here only after stage 9, because it needs the lease.

**Rules for the agent:**

- Secrets reach this machine only through `team-secrets restore`, which Daniel runs in their own terminal; you check them with `team-secrets check`, which prints ids and verdicts only.
  Leave alone every secret file, credentials file, `~/.claude.json`, `~/.claude/channels/`, the reviewer App's key `~/.config/agent-team/review-app.pem`, the worker login's `~/.config/agent-team/gh-worker/` and the records login's `~/.config/agent-team/records-token`: never read, print, copy or hash them, and never run `op`.
- The lease is Daniel's: run `team-resume` only when Daniel says the team should run here (stage 9); a steal is Daniel's alone, typed in their own terminal.
- Anything needing `sudo` or an admin password is Daniel's, in their own terminal; the bootstrap stops with the exact command.
  A team account has neither, so there Daniel runs it in their own account, and on macOS Homebrew's commands too.
- Three settings are Daniel's call even where you could write them: the code checkout's and the team home's `core.hooksPath` (every team session is denied setting it), `autoMode.environment` (what auto mode's classifier believes about this machine, which every worker reads before the team's own lines, `settings/worker.json`'s `autoMode`), and a `team-config apply` that replaces a file or skill changed on this machine.
- Every stage is idempotent and skips what the doctor already passes, so re-running is the answer to any interruption.
- GitHub unreachable: stop and say so; carry on from the same stage once it answers.
- The same step failing twice: stop and give Daniel the failing doctor lines (they never hold a secret) and the last lines of `~/.local/state/agent-team/bootstrap.log`.

## 2. Stages

Each stage after the first is one `~/agent-team/bin/team-bootstrap` run; read its lines (each prefixed by its stage) before the next.
`team-bootstrap` with no `--stage` runs every stage in order and stops at the first step that is Daniel's, which is the quickest way to see where a half-set-up machine stands.

| # | Stage | Who | Done when |
| - | - | - | - |
| 1 | git, gh, GitHub login, git's identity, the code checkout and the team home cloned, the team home's setting written | agent, Daniel logs in | `SETUP.md` stage 1's checks pass |
| 2 | Preflight, the machine's name, and `team-bootstrap` setting the team home's login (the records login) once its file is there, which on a new machine is after stage 7's restore | agent, Daniel names it | `machine: named this machine <name>` or `done`, `machine: done: ~/.config/agent-team/home names ~/agent-team-records`, `machine: done: the team home fetches only dev and lease`, and `machine: done: the team home shares history with origin's dev` |
| 3 | OS packages | agent; Daniel for what needs an administrator | `packages: done` |
| 4 | Tools at their pins | agent; Daniel for what needs an administrator | `tools: done` |
| 5 | Projects | agent | `projects: done` |
| 6 | Claude config, plugins and the heartbeat | agent, Daniel restarts the session | `config: done` and `heartbeat: done` |
| 7 | Daniel's steps, `team-secrets restore` among them, which brings the worker and records logins with the other secrets | Daniel, one at a time | `check` lists no `Daniel <n>:` line |
| 8 | Verification and the summary | agent | `team-doctor` has no FAIL and `team-load-check` passes |
| 9 | Taking the team (only when Daniel says so) | Daniel decides, agent runs | the coordinator runs here and is pinned |

### Stage 1: git, gh and the two checkouts

`SETUP.md`, stage 1: on macOS the Xcode Command Line Tools and Homebrew, then git, gh and Homebrew's Bash 5, the GitHub login (`gh auth login --web`, then `gh auth setup-git`), git's identity (`user.name` and `user.email`, which the doctor's `git identity` line asks for), the clone of the public `https://github.com/Chan-Software-Services/agent-team.git` at `~/agent-team` (the code checkout), the clone of the private `https://github.com/Chan-Software-Services/agent-team-records.git` at `~/agent-team-records` (the team home, fetching only `dev` and `lease`), and `agent-team-records` written to `~/.config/agent-team/home`.

### Stage 2: preflight and the machine's name

1. `~/agent-team/bin/team-bootstrap --stage preflight`: the OS is Arch or macOS, on macOS the Xcode tools and Homebrew are there, and jq, git and Python 3.11 are installed.
   On Arch, missing ones stop it with the `sudo` command (stage 3 says who runs it).
   On a headless host it also prints `preflight: headless: no graphical login`.
2. Ask Daniel for the machine's team name (`laptop`, `home-pc`, or a new one in lower-case kebab case; never the hostname), then `~/agent-team/bin/team-bootstrap --name <name> --stage machine`.
   The name goes in `~/.config/agent-team/machine` and is what the lease and the ledger call this machine.
   A team account takes a name of its own, such as `vps-team`, never that of an earlier set-up on the same machine (`sops/portability.md`, "Two set-ups on one machine").
3. The machine stage also reports the team home's setting, which stage 1 wrote: `~/.config/agent-team/home` holds the team home's path, relative to `$HOME` (or absolute), and is how every script, hook and session on this machine finds the team home; like the machine's name it is this machine's own and never moved.
   When it is missing, `~/agent-team/bin/team-bootstrap --home agent-team-records --stage machine` writes it (it can go with `--name` in one run).
   The bootstrap writes it once: a setting that names another checkout is left as it is, and a path with no checkout yet is refused until the clone is there.
   Until it is written, nothing names the team home: every script but the bootstrap refuses, naming the setting, the doctor's `team home` line fails, and the machine stage stops on Daniel's step to clone `~/agent-team-records` (when it is missing) and name it.
4. The machine stage sets the team home's login once the records login's file is on this machine, so the team home's git reaches the records on the records login from any session, the worker login on or off (section 7).
   While the team home's own git config is not as that login needs it, the stage gives the config two values for the records repository's URL (`credential.<that URL>.helper`), an empty one and then the helper that reads the file, sets its `credential.useHttpPath`, and removes its own `credential.https://github.com.helper`.
   On a new machine the file comes only with stage 7's `team-secrets restore`: until then the stage says that the team home's git login is left as it is, names the restore and goes on, and stage 7 runs it again.
   With or without the file, the stage then sets the first fetch URL or the first push URL of the team home's `origin` to the records repository's URL where it is spelled another way.
   An `origin` that holds several URLs, which `git remote set-url` refuses to overwrite, and one that a `url.<base>.insteadOf` entry in git's config rewrites, are not fixed that way.
   The stage does the rest first, then says the first of them as Daniel's step, which stops the run, with the `git config` command that sets the one URL or removes the rewrite (a line saying to remove the entry, when no file holds it), and the doctor's line names the same fix.
5. The machine stage then fetches the team home and asks the doctor for its `team home history` line alone.
   A team home that shares no history with origin's `dev` is a clone from before a rewrite of the records' history, such as the records rewrite of 2026-10-28, and the stage stops on it as Daniel's re-clone (section 3), so no later stage reads the old records.
   A fetch that fails is said on one line, and the line is read as the team home was last fetched.
6. The machine's resource levels need no question here: the defaults in `bin/team-capacity`'s header hold until the team runs on this machine, and its figures and its `~/.config/agent-team/capacity.json` are set then ("The team's resources, once it runs here" below).
   Like the name, that file is this machine's own and never moved; the bootstrap does not write it.

### Stage 3: OS packages

`~/agent-team/bin/team-bootstrap --stage packages`: every failing tool line whose fix is an OS package.

- In a team account, on either OS, the stage runs neither `sudo` nor Homebrew: it prints each command as `packages: Daniel: in an account that may administer this machine, run <command>; then team-bootstrap again` and exits 1.
  Daniel runs each in their own account, and you run the stage again.
- macOS, in an account that may use `sudo`: `brew install` (no password), plus `brew install --cask docker-desktop`; when Homebrew's GNU tools were missing, the run starts itself again under them.
- Arch, in such an account: one `pacman -S --needed` for all of them needs `sudo`, so without a terminal the stage stops with `packages: Daniel: in your own terminal run ~/agent-team/bin/team-bootstrap --stage packages, ...`.
  Ask Daniel to paste exactly that command in their own terminal, where `sudo` asks for their password, then run the stage again yourself.

### Stage 4: tools

`~/agent-team/bin/team-bootstrap --stage tools`: everything else `bin/lib/tools.lock` pins for this OS: Claude Code, nvm with Node and the global npm tools (OpenCode 2, the gate's agent on an opencode gate, among them), Bun, the release archives of treehouse and of the comment checker, `comment-check` (each checked against its SHA-256, `comment-check` into `~/.local/bin` with no `sudo`), no-mistakes built from Daniel's fork at its pinned commit (with stage 3's Go and make), the Rust tools, `mongodump`, `mongorestore` and `mongoimport` from MongoDB's Database Tools archive (checked against its SHA-256, into `~/.local/bin`), `shellcheck` (the one CI runs), `uv`, `uvx` and `gitleaks` from their publishers' release archives (checked and put there the same way), and on Arch the 1Password CLI.
The Rust tools go under `~/.cargo/bin` with no `sudo`, each checked against its SHA-256: rustup (from its `rustup-init`, run with `--no-modify-path`), then the toolchain `rust-toolchain.toml` pins with its components (the doctor's `tool rust-toolchain` line, whose fix `rustup toolchain install` in the code checkout runs after rustup's), and cargo-nextest, sccache and cargo-deny from their release archives.
When rustup has no default toolchain, the stage makes that pinned toolchain its default (`rustup default <channel>`), and it never changes a default already set.
So after the tools stage, `cargo` and `rustc` everywhere are rustup's, from `~/.cargo/bin`, on the team's pin unless Daniel sets another default.
An OS package's `cargo` and `rustc` (Arch's `rust`) may stay installed, but `~/.cargo/bin` comes before them on `PATH`, so they are reached only by their path (`/usr/bin/cargo`).
The MacBook gets them from this stage at its next setup; no task installs them there ahead of it.
Then, while the doctor's `gate-agent` line asks for it (only where `bin/lib/gate-models.json` names opencode as the gate's agent, never on a Claude gate), it installs the gate's opencode wrapper, `~/.no-mistakes/bin/opencode-gate`, from `bin/lib/opencode-gate`: it gives every opencode the gate starts the gate-only config and the code's `command-guard` plugin, and starts only OpenCode 2, on Arch and macOS alike.
After the installs, while `no-mistakes daemon status` says the gate's daemon runs, the stage restarts it with `no-mistakes daemon restart` (never `--force`, which would kill a gate run) when it installed no-mistakes or `uv` in this run or the doctor's `gate daemon` or `gate uv` line failed, so the daemon runs the new binary and its agent adapter and not the deleted old one, and starts with your login shell's `PATH` as it is now (the doctor's `gate daemon` line fails while the daemon's executable is deleted or is not the `no-mistakes` the `tool` line checked; on macOS, while the binary was written after the daemon started; it warns while that cannot be read).
While the daemon runs, the `gate uv` line fails when the `PATH` it logged at its start finds no `uv`, which a gate step such as Conventioner's lint runs: put `uv`'s directory (`~/.local/bin`) on the `PATH` your login shell sets, then restart the daemon.
A daemon not running is left; a restart a running pipeline refuses, or that fails otherwise, is said, with the step to take once no gate runs (`no-mistakes daemon restart`, never `--force`), and the stage goes on, so `--stage check` shows the `gate daemon` or `gate uv` FAIL while the daemon still runs as it started.
On Linux the restart keeps `team-capacity install`'s drop-in, which lives beside the unit no-mistakes rewrites.
Last, `servers/install` puts the pinned MCP servers in `~/agent-team/servers/node_modules/` and the `lsp` toolkit's language servers in `~/agent-team/servers/lsp/node_modules/` while the doctor's `servers` line fails: the toolkits' servers, the `chrome-devtools-mcp` every session's `chrome-devtools-axi` runs, the packages `team fetch` reads a web page with, and `typescript-language-server` and `pyright`, none of them on PATH.
Once the tools stage is done, `~/agent-team/bin/team-bootstrap --stage teamd` builds the code checkout's `teamd`, the binary the scripts run, `team`, its client, and `door-discord`, its Discord door, with that toolchain while the doctor's `teamd` line fails (`cargo build --release --locked --bin teamd --bin team --bin door-discord`, under `target/teamd-build.lock`); a build that fails stops it with the last lines of `~/.local/state/agent-team/bootstrap.log`.

- On Arch, treehouse and `op` install with `sudo`: in an account that may use it, the same stop and the same request as stage 3, with `--stage tools`.
- In a team account, the stage does all that needs no administrator first, then prints each command that needs one, as stage 3 does, and exits 1.
  A full run stops there, so its later stages (`teamd`, projects and config among them) wait for the next run, once Daniel has run the commands.
- In a team account on Linux, the stage also installs the account's own rootless Docker (`bin/lib/rootless-docker install`, `sops/docker.md`, "The account's Docker"), while the doctor's `docker` line names it as its fix.
- Every team script, the bootstrap included, and every session `team-worker` and `claude-coordinator` start, run with one `PATH` the library builds from `bin/lib/tools.lock`: the directories its tools install into that exist (`~/.local/bin`, nvm's directory of the pinned Node, `~/.bun/bin`, `~/.no-mistakes/bin`, `~/.cargo/bin`, and on macOS Homebrew's `python@3.12/libexec/bin`) go first, right after Homebrew's GNU tools, and on Arch `/usr/local/bin` comes last when `PATH` lacks it.
  So `team-doctor`, `team-load-check`, `team-resume` and the bootstrap's `check` give one verdict, whatever shell called them.
- `~/.local/bin`, `~/.no-mistakes/bin` and `~/.cargo/bin` get one `export PATH=...  # team-bootstrap` line each in `~/.zshrc` or `~/.bashrc` (by `$SHELL`), for Daniel's own shell, when it lacked them; for another shell, ask Daniel to add them.
- A Claude Code newer than its pin is a WARN and is left alone.
- `~/.no-mistakes/config.yaml` comes back with `team-secrets restore`, one of stage 7's steps, and the doctor's `gate-agent` line fails until it runs the gate on the agent `bin/lib/gate-models.json` names, set up the way the team runs that agent, warns while a model differs from that file's, and on a Claude gate only warns while nothing but its `--settings` is missing.
  On opencode: `agent: opencode`, and `agent_path_override` naming the wrapper for `opencode` by this machine's full path (no-mistakes does not expand `~`), where a copy saved on another machine names that machine's.
  OpenCode is OpenCode 2, the npm package `@opencode/cli` at `bin/lib/tools.lock`'s pin, which the `tool opencode` line's fix installs after removing OpenCode 1's `opencode-ai` (both own the `opencode` command), so one `--stage tools` run moves a machine.
  The move is Daniel's to allow: home-pc moves on Daniel's yes once the pin has merged, with the coordinator running `team-bootstrap --stage tools`, then `team-doctor`, then, on a machine whose gate runs on Claude, the probe once by hand, since only an opencode gate has the doctor run it (`node ~/agent-team/bin/lib/opencode-probe.mjs ~/agent-team/bin/lib/opencode-gate ~/agent-team "$(mktemp -d)" 90`, which prints one line and exits 0); the MacBook moves at its next use, by Daniel, with the same commands.
  The wrapper loads the directory `~/agent-team/bin/lib/opencode-guard/` as an opencode plugin through `OPENCODE_CONFIG_CONTENT`, whose `plugins` OpenCode adds to `opencode-gate.json`'s without changing that file, and starts opencode with its updater off (`OPENCODE_DISABLE_AUTOUPDATE=1`), so the version the doctor checks is the version the gate runs; the plugin runs `command-guard` before every shell call of the gate's agents, so they are refused what `command-guard` refuses a Claude gate's agents (below), with the session's git worktree as their own and no job tmp, and passes only the other tools its list, `bin/lib/opencode-guard/tools.js`, allows (the file, search, question, skill, subagent and web tools).
  It refuses every other name: Code Mode's `execute`, which runs commands the guard cannot read, and `automation_create`, `opencode_worktree_remove` and `opencode_session_move`, which store a command to run later, delete a worktree's files and move the session out of its worktree, each with its own reason, and any name with no row in the list (a tool a later OpenCode adds, an MCP server's or another plugin's) with one general reason, until Daniel judges the tool and gives it a row there.
  The wrapper's `OPENCODE_CONFIG_CONTENT` also sets `formatter` to `false`, which turns off every formatter a config file names, the worktree's own `opencode.json` included: OpenCode's `write`, `edit` and `patch` start a file's formatter after they write it, a command the plugin never reads.
  The wrapper also sets `OPENCODE_DISABLE_PROJECT_CONFIG=1` (and unsets `OPENCODE_CONFIG_PROJECT_DISABLE`, the switch's other name, which OpenCode reads first when it is set), so OpenCode reads no config of the worktree or of a directory above it: its `opencode.json`, plugins, MCP servers, agents, commands and skills do not load on a gate, where a plugin or an MCP server's command would run outside `command-guard`.
  Nor does OpenCode load the `AGENTS.md` at the worktree's top then, so the gate's rules send each agent to read it; one in a directory below the top is still added to the session when an agent reads a file there.
  The hand probe above is run on the wrapper's source, `bin/lib/opencode-gate`, which stays mode 100644 (an executable file under `bin/` must answer `--help` with its header, and the wrapper hands `--help` to opencode) and which the probe starts through `/bin/sh` when it is not executable; the tools stage installs the wrapper only where `bin/lib/gate-models.json` names opencode as the gate's agent, since only there the `gate-agent` line fails a stale or missing installed one with the install as its fix, so a machine whose gate runs on Claude may have no installed wrapper, or a stale one, and the source, which is never stale, is the one proved.
  The wrapper starts no opencode when that directory's `server.js` or `tools.js` is missing (the code checkout is not `~/agent-team`) or when `opencode --version` is not 2.x, since an opencode that fails to load a plugin only logs it and would run the agents unguarded.
  The line passes on opencode only once a probe (`bin/lib/opencode-probe.mjs`) has run the installed wrapper on a fake model on the loopback, on a private server (`run --standalone`, since a run joins a background service already up, whose environment is not the wrapper's), in a throwaway HOME whose `agent-team` is the doctor's checkout, and seen the plugin pass an allowed shell call and refuse a denied one with `command-guard`'s error, so an opencode that runs none of the plugin's hooks fails it.
  The probe also reads the names of the tools opencode offers its fake model and fails the line, naming each, on one the plugin's list has no row for: the plugin refuses a call of that tool, and the fix is to judge it and give it a row in `bin/lib/opencode-guard/tools.js`, a guarded path, so the merge's post tells Daniel that a guarded path changed.
  It sees only the tools offered to that model outright, so a move of the `opencode` pin also rereads, in OpenCode's source at the new version, the tools it offers inside Code Mode, behind a flag or to another model family, as the pin's `note` in `bin/lib/tools.lock` says.
  The line also fails while a login shell's `PATH`, which the gate's daemon takes when it starts, or the `PATH` the running daemon logged at its start (the last `daemon environment ready` line of `~/.no-mistakes/logs/daemon.log`), finds another `opencode` (on a Claude gate, another `claude`) than the file the `tool` line checked, naming the shadowing path and its version; it warns while the login shell does not answer within 30 s or the daemon has logged no start.
  A curl-installed OpenCode is the usual shadow: OpenCode's own installer puts `~/.opencode/bin` first on `PATH` with a line in the shell's rc file under `# opencode`, so `opencode` there is OpenCode 1, which the wrapper refuses.
  Taking that directory off `PATH` (its rc file line, and the directory `~/.opencode/bin` itself) is Daniel's step, never the tools stage's, and a daemon that still holds the old `PATH` then needs `no-mistakes daemon restart` (never `--force`) once no gate runs.
  The MacBook is checked for `~/.opencode/bin` before its move, so the move meets no shadow.
  OpenCode 2 imports OpenCode 1's `auth.json` login once, at its first server start, so on a new machine stage 7's restore of `opencode-auth-json` comes before the gate's first run.
  On Claude Code: `agent: claude`, and `agent_args_override`'s `claude` list carrying `--setting-sources` with sources that leave out `user` (`project,local`, say), `--strict-mcp-config` and `--settings` naming the code checkout's `bin/lib/gate-claude-settings.json` by its absolute path, so the gate's claude loads none of Daniel's user settings (their hooks, the Discord plugin, Remote Control) and none of their MCP servers, and its own commits carry no agent line; it needs no wrapper.
  That file also runs `command-guard` on every Bash call of the gate's agents, as `"$HOME/agent-team/bin/hooks/command-guard"`, so they are refused what it refuses a worker, a kill by name or pattern and a recursive delete outside the gate's worktree among them, with that worktree as their own and no job tmp; the line warns, the gate still running, while a `--settings` file runs no `command-guard` on Bash that is this checkout's, as when the code checkout is not `~/agent-team`.
  Its `permissions.deny` holds the whole tools denied to every worker (`RemoteTrigger`, `CronCreate` and `Artifact` among them) and the workers' deny rules that guard production and real data (the email migration, a `mongodb+srv` address, `vercel`, `op`, the production servers and toolkits, `conventioner-backups`, the owner's details file, the log of withheld posts), which Claude Code keeps in every permission mode; an opencode gate has no such rules on production and real data, and its plugin's own list, `bin/lib/opencode-guard/tools.js`, says which whole tools it runs.
  Both ways give every agent of the gate the code's rules for it, `~/agent-team/bin/lib/gate-rules.md` (at most 4 busy CPU cores of added load, with a timeout, each scratch path under the worktree's `.scratch/gate/` and never under `/tmp`, each process stopped by its own pid, names without a task's, a script that changes data read and never run or imported when the run's intent says it is not run or running it there would reach the project's production, and the repository's `AGENTS.md` read before judging or changing it): on Claude Code that file's `SessionStart` hook prints them into each session, and on opencode the wrapper names them in `OPENCODE_CONFIG_CONTENT`'s instructions, which opencode adds to `opencode-gate.json`'s and reads into each agent's system prompt.
  In a one-line flow list, quote `"project,local"`, since YAML splits a flow list on every comma outside quotes; unquoted, the line warns.
  With `agent: auto` the gate would run on whichever agent no-mistakes finds first, Claude on a machine without opencode.
  On an opencode gate, this stage sets the `agent_path_override` key, which holds no credential, keeping the rest of the file byte for byte and its mode, and printing none of it; a missing file it leaves to the restore, and the agent and its flags to Daniel, as one of stage 7's steps.
  So once Daniel has run the restore of an opencode gate's config, run `~/agent-team/bin/team-bootstrap --stage tools` again before the next `--stage check`: `check` shows the `agent_path_override` failure among the doctor's FAILs with this fix, never as Daniel's step.
  Only a form the edit does not change (a flow mapping over several lines, or a scalar) stops it as Daniel's hand edit.

### Stage 5: projects

`~/agent-team/bin/team-bootstrap --stage projects`: each project in `projects.toml` cloned from `https://github.com/<repo>.git` to its registry path (treehouse names its pool from that exact origin, so the registry's slots hold here), its task directory added to `.git/info/exclude` (and, for a git pool, `.claude/worktrees/`, where `team-open` makes its worktrees on demand, with the folder of any registered slot inside the checkout, each unless git already ignores it), and for a no-mistakes project `.scratch/gate/` there too, where the gate's agents make their scratch, unless git already ignores it, and `no-mistakes init` when it has no gate.

- It needs the GitHub login from stage 1; a missing one stops it, and stage 1's step 4 is the fix.
- A folder already in a project's way is Daniel's: show the doctor's line and ask whether to move it.
- Treehouse pools start cold; the first lease warms a slot.
  Dev data is never copied: a task seeds its own.
- Another clone of a project with the same folder name and origin (an older checkout elsewhere, say) shares its treehouse pool, and a slot that clone made is leased only to it.
  The doctor's `slots <project>` line names such a slot with how many are left for the team; what to do with the other clone is Daniel's.

### Stage 6: Claude config, plugins and the heartbeat

1. `~/agent-team/bin/team-bootstrap --stage config`: the marketplaces and plugins of `machine/claude/plugins.txt`, then `team-config apply` (the shared `CLAUDE.md`, `AGENTS.md`, `settings.json` and skills copied into `~/.claude`, and each project's auto memory pointed at the team home's `memory/<project>`, `~/agent-team-records/memory/<project>`, the team home's own at `memory/coordinator` once it is no project's primary checkout), then the Discord plugin turned off in user settings.
   When a file or skill already differs here, apply is skipped and listed: show Daniel `~/agent-team/bin/team-config diff --full` and ask which they want.
   On a new machine that is almost always `~/agent-team/bin/team-config apply` (whatever it replaces goes to `~/.claude/backups/`); `team-config capture` instead keeps this machine's version, for a records commit on `dev`.
2. `~/agent-team/bin/team-bootstrap --stage heartbeat`: the heartbeat stays disabled; `team-resume` enables it when this machine takes the lease.
3. When the config changed, ask Daniel to restart the session: exit, run `claude` in `~/agent-team`, and say "set up as host" again.
   The new session starts at `SETUP.md`, whose checks pass, and carries on here at stage 7.

### Stage 7: Daniel's steps

`~/agent-team/bin/team-bootstrap --stage check` runs the doctor and prints Daniel's remaining steps in order, one `check: Daniel <n>: <check>: <fix> (<reason>)` line each.
Take them one at a time, in that order: ask for the first, wait for Daniel's word, run `--stage check` again, and ask for the next.
After `team-secrets restore`, run two stages before `--stage check`: `~/agent-team/bin/team-bootstrap --stage machine`, so the team home's git takes the restored records login (stage 2), and `~/agent-team/bin/team-bootstrap --stage tools`, so that, where `bin/lib/gate-models.json` names opencode as the gate's agent, the restored `~/.no-mistakes/config.yaml` names this machine's gate wrapper (stage 4).
Section 3 says where each one is done.
When two or more roots are untrusted, `check` lists them as one step, `trust: in your own terminal run ~/agent-team/bin/team-bootstrap --stage trust`: that stage refuses unless it runs in a terminal, says which root is next, starts `claude` there for Daniel to accept its trust dialog and type `/exit`, probes that root again, and goes on to the next, saying any root still untrusted and exiting 1 if one is left.
Done when `check` lists no `Daniel <n>:` line.

### Stage 8: verification and the summary

1. `~/agent-team/bin/team-doctor`: no FAIL; a WARN is fine when its reason is stated (the lease held by another machine is one).
2. `~/agent-team/bin/team-load-check`: it runs the doctor first, then proves each treehouse project's pool, then runs a throwaway planner that proves isolation, toolkits and the edit hook.
   For each treehouse project it leases one slot through the project's lease command, checks the slot is clean after the pre-warm exactly as `team-open` would, and returns it, so a pre-warm that dirties a slot (as the laptop's did on 2026-10-24) fails here, before any handoff, with the project and the changed paths named.
   A cold slot's pre-warm can take minutes; run it in the background and wait for it to end.
   A `WARN lease <project>: no free slot` is fine on a busy machine: every slot is leased, and the line names the holders.
   The planner runs in the next free numbered worktree of the code checkout, `~/agent-team/.claude/worktrees/<n>`, made fresh for the run by the code that makes `team-open`'s on-demand worktrees, locked as `team-load-check <its pid>` and removed at its end (and at the next run's start, once that pid runs no load check, if a run was killed), so the code checkout's trust covers it and it needs no trust step of its own.
3. Give Daniel one summary, here in the conversation: the bootstrap's `summary:` line in plain words, any WARN left, and what comes next.
   On a standby: "This machine is ready as a standby; to move the team here, tell me to resume here: I start `team-resume --wait`, and once it says this machine is ready, you say 'hand off' to the coordinator on <holder>."

### Stage 9: taking the team (only when Daniel says so)

- Another machine holds the lease: first run `~/agent-team/bin/team-resume --wait` here, in the background; only then does Daniel say "hand off" to the coordinator there (on Discord or typed in its session).
  It runs the doctor and checks that the team home and the code checkout can fast-forward before it waits, so it is the preflight: a FAIL or a refused checkout stops it with nothing changed while the old machine still runs the team, and you fix it and start it again.
  When it prints "this machine is ready: say 'hand off' to the coordinator there now", tell Daniel so; it then waits for the release and takes the team.
- No machine holds it: `~/agent-team/bin/team-resume`.
- The holder is dead or unreachable: Daniel runs `~/agent-team/bin/team-resume --steal` in their own terminal and types the holder's name.
  When the holder is another account of this same machine, stop that account first (`sops/portability.md`, "Two set-ups on one machine").
- `team-resume` ends by starting the coordinator; ask Daniel to pin it in `claude agents` (Ctrl+T).
- Done when the coordinator posts on Discord from this machine.

### The team's resources, once it runs here

In this order, once the team runs on the machine (stage 9):

1. On every machine, the coordinator sets the machine's figures, its CPU base and ceiling, its allowance and its memory.
   Before it writes one, both of these hold:
   - `teamd` runs a build of the code checkout as it is now: `~/agent-team/bin/team-bootstrap --stage teamd` builds and restarts it where it does not, and then `team-doctor`'s `teamd` line passes.
     A `teamd` on a checkout from before these keys takes them for a broken file and puts the old text back.
   - Every open agent-team branch on this machine that will still run tests has taken in `dev`: a branch from before these keys refuses them, so its `tests/run` fails at `team-capacity admit --entry` from the moment one is set.

   It then shows Daniel the column for this machine under "Each machine's figures" in `sops/resources.md`, and on their word writes it with this command, each `<n>` the column's figure, and `min_cores` added the same way where the column gives it one; every other key the file has stays:
   `f=~/.config/agent-team/capacity.json; mkdir -p "${f%/*}" && { [[ -s $f ]] || echo '{}' >"$f"; } && jq '. + {base_cores: <n>, ceiling_cores: <n>, allowance_core_hours: <n>, memory_gib: <n>}' "$f" >"$f.new" && mv "$f.new" "$f"`
   For a machine with no column, ask Daniel for the four figures.
   Then run `~/agent-team/bin/team-capacity status`, which refuses a wrong key or figure, naming each.
   `teamd` asks Daniel about the change even after their word, and only their `yes` settles it (`sops/repairs.md`, "Machine settings"), so tell them that as you write it.
   To take a figure back, remove its key, with the same command and `del(.<key>)` as the filter `jq` is given.
   The next level step counts without it: with no `base_cores` the CPU base and allowance rules are off, with no `memory_gib` the memory budget is the level's share again, and `ceiling_cores` and `allowance_core_hours` go back to their defaults.
   `teamd` asks about this change too.
   With no figures the machine keeps the share rules (`sops/resources.md`, "The budget"), and `team-capacity check` warns while `base_cores` is unset.
   Where a host limits the machine to fewer cores than it has, the limit and its source (the host's plan or its notice) are written beside the setting, in `~/.config/agent-team/host-limit.md`, since `capacity.json` takes no other key.
2. On Linux, `~/agent-team/bin/team-capacity install`, on Daniel's yes (`sops/resources.md`, "The team's slice" and "The lead slice").
3. On Linux, Daniel runs the root step (`sops/resources.md`, "The root step"): without it no memory of the coordinator, the assistant or `teamd` is protected.
4. On Linux, `teamd` is restarted (`~/agent-team/target/release/teamd service restart`), and the coordinator and the assistant are started again, since memory a session had before it was placed is not protected: at a terminal in the team's account, `~/agent-team/bin/claude-coordinator --stop` and then `~/agent-team/bin/claude-coordinator`; for an assistant that runs, `claude stop <id>`, with its id from `claude agents`, and then `~/agent-team/bin/claude-assistant`.
5. On Linux, `~/agent-team/bin/team-capacity check` has no line about the lead slice, and the drill (`sops/resources.md`, "The drill") shows the effect; where the workers' quota is under half the cores, it shows nothing about CPU and only its memory lines count.

### A host that held the team before

A machine that held the team before and whose checkouts and tools have fallen behind, such as the laptop, is brought up to date by the same stages, from "set up as host", and each stage skips what already passes.

1. Stage 1: `SETUP.md` stage 1's history checks come first.
   A code checkout only behind origin's branch is fast-forwarded by the agent; one with local commits or no common commit is Daniel's call.
   A team home that shares no history with origin's `dev` is Daniel's re-clone (section 3), before any later stage; the machine stage stops on the `team home history` line too.
2. Stage 2: the machine's name and the team home's setting are this machine's own and already written, so the machine stage says `done` for them.
3. Stage 4: the tools stage brings Node, the global npm tools and the other tools to their pins in `bin/lib/tools.lock`; an old Node stays installed under nvm, for a rollback.
4. Stage 5: the projects stage clones each project registered since, and leaves the ones already cloned.
5. Stage 7: `check` lists the steps still Daniel's, such as the secrets added since (`team-secrets restore` fetches a missing one, and stage 7's two stages follow it), the trust of each new project root, and the gate's agent in `~/.no-mistakes/config.yaml`.
6. Old task worktrees and slots, from tasks closed or moved since, are Daniel's to keep or remove; the doctor's `leases <project>` and `slots <project>` lines name them, with the commands.
7. It ends at stage 8, as a standby; stage 9 waits for Daniel's word, as on any machine.

## 3. What only Daniel does

In a team account, "own terminal" below is a shell of that account, but what needs `sudo`, and on macOS Homebrew, Daniel runs in their own account (`sops/own-user.md`, "What changes for Daniel").

| Step | Stage | Where | Why only Daniel |
| - | - | - | - |
| Xcode Command Line Tools (macOS) | 1 | the dialog `xcode-select --install` opens | GUI dialog |
| Homebrew (macOS) | 1 | own terminal | admin password |
| git and gh (Arch) | 1 | own terminal: `sudo pacman -S --needed git github-cli` | `sudo` |
| GitHub login | 1 | browser, with the code the agent relays | account login |
| Git's identity, `user.name` and `user.email` | 1 | the conversation: Daniel gives the values the other machines use, and the agent sets them | the name and address are Daniel's |
| The machine's name | 2 | the conversation | Daniel's naming |
| The team home's re-clone, when the `team home history` line fails | 2 | own terminal: `sops/records-rewrite.md` step 10 | a records guard and a directory move are Daniel's |
| The team home's setting, when stage 7 lists it (stage 1 writes it, so only when that was skipped) | 7 | the conversation: Daniel says the team home is cloned at `~/agent-team-records`, then the agent runs `team-bootstrap --home agent-team-records` | where the records live is Daniel's layout |
| `sudo` stages (Arch: preflight, packages, tools) | 2 to 4 | own terminal: the `team-bootstrap --stage <stage>` it names; for a team account, each command it prints, in Daniel's own account, then the agent runs the stage again | password |
| Choosing apply or capture when config differs | 6 | the conversation | whose config wins |
| Restarting the session after the config changed | 6 | exit, `claude` in `~/agent-team` | a session cannot reload itself |
| The walk view's network, on a headless host: without it the view is reached over SSH alone; the doctor's `walk view` line says what is wrong with it | 7 | section 5, "The walk view's network": Tailscale's admin page, `sudo` in Daniel's SSH session and the phone's app | the tailnet and its policy are Daniel's, and `sudo` |
| Claude Code login, if the doctor fails it | 7 | own terminal: `claude auth login --claudeai` (browser) | account login |
| Docker access | 7 | macOS: open Docker Desktop (for a team account, on its own desktop), accept its license, and turn on Settings, General, "Start Docker Desktop when you sign in", so a restart never leaves the team without Docker; Arch, a team account: no step, since stage 4 installs the account's own rootless Docker and the account is never in the `docker` group (where the machine is not ready for it, the stage says what Daniel runs); Arch, another account: own terminal, `sudo systemctl enable --now docker.service`, then `sudo usermod -aG docker $USER` and a new login if the doctor then says permission denied | GUI or `sudo` |
| The Docker veth sysctl (Arch, not due for a team account's rootless daemon), when the doctor's `docker veth` line warns: without it each new Docker veth gets an IPv6 link-local address, whose coming and going makes Chromium fail a page load with `net::ERR_NETWORK_CHANGED`, the end-to-end flake home-pc had until it was set on 2026-11-14 (79 of 80 runs passed beside a container started every 3 s before it, 80 of 80 after) | 7 | own terminal: `echo 'net.ipv6.conf.default.addr_gen_mode = 1' \| sudo tee /etc/sysctl.d/90-docker-no-ll6.conf`, then `sudo sysctl --system` | `sudo` |
| `linger`, on a headless host, when the doctor's `linger` line fails: without it `teamd`, the Discord door and the heartbeat stop with the last login and do not start at boot | 7 | own terminal: `sudo loginctl enable-linger <user>` | `sudo` |
| 1Password app: install, sign in, CLI integration (and on Arch, unlock with system authentication) | 7 | macOS: `brew install --cask 1password`; Arch: the native AUR package; then the app's Settings > Developer > Integrate with 1Password CLI; a headless host has no app: for a team account, Daniel signs in in their own account only, where `team-op-approve` runs (`sops/own-user.md`, "1Password on a headless host"); for another account, `eval $(op signin)` in the SSH session (the first time, `op account add`), in the terminal that then runs the restore | account login, app settings |
| `team-secrets restore` | 7 | own terminal: `~/agent-team/bin/team-secrets restore`, for a team account on a headless host with Daniel's approver waiting in their own account and one `yes` there; it fetches a secret that is missing, empty or off its mode (a file off its mode may be another machine's old copy, so it is replaced, the old one kept beside it as `<file>.bak-<date and time>`, mode 600), the reviewer App's key `~/.config/agent-team/review-app.pem` among them once the team home's `machine/secrets.json` lists its `review-app-key` entry, the worker login's `~/.config/agent-team/gh-worker/hosts.yml` once it lists `worker-github-login`, and the records login's `~/.config/agent-team/records-token` once it lists `records-token`, which the team home's git takes at the next `~/agent-team/bin/team-bootstrap --stage machine` (section 7); the doctor's `review app` line checks the key, beside the App's pin of `agent-review` on agent-team's `dev` and on the base of each project `bin/lib/review-app-repos` lists, once `bin/lib/review-app` names the App (`sops/merging.md`, "agent-team behind the reviewer App" and "Other projects behind the reviewer App") | Touch ID or system authentication; values never reach an agent |
| The owner's details file, when the doctor's `content scan owner's details` line fails: the outbound content scanner refuses every post and every coordinator reply until it is there, but for the heartbeat's and the uptime rounds' posts, which go out as a line saying their detail was withheld, and an assistant session's, whose scan stops after secrets | 7 | own terminal: write `~/.config/agent-team/owner-details.json` as `~/agent-team/bin/lib/content-scan --help` describes (an empty `details` list is a valid choice, for nothing to look for), `chmod 600` it, and, once the team home's `machine/secrets.json` lists it as `owner-details`, save it with `~/agent-team/bin/team-secrets save owner-details`, so that on the next machine `team-secrets restore` puts it in place | the owner's personal details stay out of every git repository, and the worker, coordinator and assistant settings deny the file to the Read and Edit tools and to a Bash command naming its path, as for the reviewer App's key |
| Each registered project's real-data markers, when the doctor's `content scan <project>` line fails: the scanner refuses every post until each project has one, but for the heartbeat's and the uptime rounds' posts, which go out as a line saying their detail was withheld, and an assistant session's, whose scan stops after secrets | 7 | own edit in the team home: `projects/<project>/real-data-markers.json` as `content-scan --help` describes (an empty `markers` list, for a project with no real data, is a valid choice, and `team-repo-create` writes it for a project it makes), committed and pushed with the records | the markers are a project's real customer and vendor data, which only the owner writes; they are team home records, which every session can read, and no other git repository holds them |
| `#coordinator` letting in only Daniel, when the doctor's `discord access` line fails on a restored `access.json` | 7 | Daniel's own Claude Code session: the `/discord:access group add <#coordinator id> --no-mention --allow <their id>` the line names | the plugin edits `access.json` only on Daniel's own command |
| The interview channel, when the doctor's `interview channel` line fails on its group or the bot's permissions (the channel is the server's, made once, its id the `interview` line of `bin/lib/discord-channels`) | 7 | Daniel's own Claude Code session for `/discord:access group rm <its id>`; Discord's channel settings for the bot role's View Channel, Read Message History, Create Public Threads, Send Messages in Threads and Attach Files | the plugin edits `access.json` only on Daniel's own command, and the server is Daniel's |
| `#assistant`, when the doctor's `assistant channel` line fails on a group for it in the coordinator's `access.json` or on the bot's permissions (the channel is the server's, made once, its id the `assistant` line of `bin/lib/discord-channels`) | 7 | Daniel's command in the coordinator, `/discord:access group rm <its id>`; Discord's channel settings for the bot role's View Channel, Send Messages, Read Message History, Create Public Threads, Send Messages in Threads, Attach Files and Add Reactions | the plugin edits `access.json` only on Daniel's own command, and the server is Daniel's |
| `~/.no-mistakes/config.yaml` running the gate on the agent and models `bin/lib/gate-models.json` names, when restore did not bring it in | 7 | Daniel's own edit, as the `gate-agent` line's fix words it: on a Claude gate, `agent: claude` with `agent_args_override: {claude: [--setting-sources, "project,local", --strict-mcp-config, --settings, <the code checkout>/bin/lib/gate-claude-settings.json]}`, `agent_config.claude.model` and `review_agents`' `reviewer` and `fixer`; on an opencode gate, `agent: opencode` (the tools stage sets `agent_path_override`'s `opencode` to the wrapper) | it is Daniel's own config file |
| Trust, once in the team home (`~/agent-team-records`, where the coordinator starts: the doctor's `trust team home` line) and once per project root (its `trust <project>` line) | 7 | own terminal: `~/agent-team/bin/team-bootstrap --stage trust`, which starts `claude` in each untrusted root in turn (accept, `/exit`); for a single root, `claude` there | interactive dialog |
| Chrome | 7 | macOS: `brew install --cask google-chrome`; Arch: `google-chrome` from the AUR, or `sudo pacman -S --needed chromium`; a headless host: `sudo pacman -S --needed chromium noto-fonts` | browser sign-in, `sudo` on Arch |
| The dev guard | 7 | this session: `! git -C ~/agent-team config core.hooksPath bin/hooks/git` | every team session is denied setting `core.hooksPath` |
| The records guard | 7 | this session: `! git -C ~/agent-team-records config core.hooksPath ~/agent-team/bin/hooks/records-git` | every team session is denied setting `core.hooksPath` |
| `autoMode.environment` | 7 | Daniel's own edit of `~/.claude/settings.json` (`claude auto-mode defaults` shows the form) | it is what auto mode's classifier trusts about this machine |
| "hand off" on the old machine, or the steal | 9 | Discord or the coordinator's session; own terminal for `team-resume --steal` | the lease is Daniel's call |
| Pinning the coordinator | 9 | `claude agents`, Ctrl+T | an agent-view keystroke, no CLI |
| The lead slice's root step, on Linux, after `team-capacity install` | 9 | own terminal, in an account that may use `sudo`: the commands of `sops/resources.md`, "The root step" | `sudo` |

On a fresh machine, Daniel meets them in this order (the desktop lines recorded from `team-bootstrap` in a scratch `$HOME` with every installer stubbed, 2026-10-23; the git identity and the headless line follow `SETUP.md` stage 1 and the check stage's order):

- macOS: Command Line Tools dialog, Homebrew, GitHub login, git's identity, the name, (restart), Docker Desktop's license, the 1Password app, `team-secrets restore`, trust for the team home and each project root (one `--stage trust` in their terminal), Chrome, the dev guard, the records guard, `autoMode.environment`.
- Arch: git and gh, GitHub login, git's identity, the name, `team-bootstrap --stage packages` and then `--stage tools` in their terminal, (restart), the Docker daemon (and the `docker` group), the Docker veth sysctl, the 1Password app, `team-secrets restore`, trust for the team home and each project root (one `--stage trust` in their terminal), Chrome, the dev guard, the records guard, `autoMode.environment`.
- Headless Arch: Daniel's first steps (section 5, `linger` among them), GitHub login by URL, git's identity, the name, `team-bootstrap --stage packages` and then `--stage tools` in their SSH session, (restart), the Docker daemon (and the `docker` group), the Docker veth sysctl, `op signin`, `team-secrets restore`, trust for the team home and each project root (one `--stage trust`), Chrome, the dev guard, the records guard, `autoMode.environment`.

The two Arch lists are those of an account that may use `sudo`.
In a team account the order is the same, but Daniel runs each `sudo` command and each Homebrew step in their own account, Linux has neither the Docker daemon nor the veth step, and a headless host takes Daniel's approver in place of `op signin`.

## 4. macOS differences

| Topic | Arch (home PC) | macOS (laptop) |
| - | - | - |
| Package manager | `pacman`, with `sudo` | Homebrew (`/opt/homebrew` on Apple silicon), after the Xcode Command Line Tools; no `sudo` |
| Shell | Bash 5 is `/bin/bash` | `/bin/bash` is 3.2; the scripts refuse it and need Homebrew's `bash` first on `PATH` |
| Userland | GNU | `bin/lib/platform.sh` puts Homebrew's GNU coreutils, findutils, sed, grep and `flock` first on `PATH` for every script, and refuses with the `brew install` line when one is missing |
| Python | the OS's 3.11 or newer | Homebrew's `python@3.12`, which the lock pins (macOS's own `python3` is too old for `tomllib`); its `python3` is only in the formula's `libexec/bin`, which the library puts first on every script's `PATH`, and the doctor's `tool python` line names the `python3` it found |
| Docker | in a team account, the account's own rootless Docker (`sops/docker.md`, "The account's Docker"); in another, the daemon, enabled with `sudo`, and the `docker` group | Docker Desktop (`brew install --cask docker-desktop`), opened once to accept its license, with Settings, General, "Start Docker Desktop when you sign in" turned on, so a restart never leaves the team without Docker |
| Docker veth sysctl | `net.ipv6.conf.default.addr_gen_mode = 1` in `/etc/sysctl.d/90-docker-no-ll6.conf`, which the doctor's `docker veth` line checks | none: Docker Desktop's veths are inside its VM |
| treehouse | `/usr/local/bin`, with `sudo` | `~/.local/bin` |
| 1Password CLI | 1Password's zip into `/usr/local/bin` with the `onepassword-cli` group, with `sudo` | `brew install 1password-cli` |
| 1Password unlock | system authentication (PolKit); the native AUR app, not Snap or Flatpak | Touch ID |
| rc file the bootstrap writes `PATH` lines to | `~/.bashrc` | `~/.zshrc` |
| Heartbeat | `teamd`'s user service `agent-team-teamd` in `~/.config/systemd/user/`, which runs it at each five-minute mark while `~/.local/state/agent-team/heartbeat-enabled` exists, and at once on start when the last run is over five minutes old and no run of the `teamd` before it is still going | `teamd`'s LaunchAgent `agent-team-teamd`, which runs it as on Linux while the flag exists, and `agent-team.caffeinate` (`caffeinate -i` while the heartbeat is enabled, so the Mac does not idle-sleep), both in `~/Library/LaunchAgents/`; `team-timers enable` removes the bash-era `agent-team.heartbeat` job |
| Discord door | `door-discord`'s user service `agent-team-door-discord` in `~/.config/systemd/user/`, which `teamd service ensure` installs and keeps current beside `teamd`'s, its token in `~/.local/state/agent-team/doors/` | its LaunchAgent `agent-team-door-discord`, ensured the same way |
| Resource levels | `agent-team.slice`, which `team-capacity install` writes on Daniel's yes, with the `CPUQuota`, `MemoryHigh` and `MemoryMax` that `team-level` sets on it; the coordinator, the assistant and `teamd` come first, by `agent-lead.slice` | admission and stow only, nothing putting the coordinator, the assistant or `teamd` first, with no hard CPU or memory limit on the team's sessions, heavy runs or gate; the containers' CPU held by `docker update`, their memory by Docker Desktop's VM (`sops/resources.md`, "On macOS") |
| Sleep | none | `caffeinate -i` stops idle sleep only, so the lid stays open and the Mac on power while it holds the team; the doctor's `power` line warns on battery power |
| Claude Code login | `~/.claude/.credentials.json` | the macOS Keychain |
| Home path | `/home/<user>` | `/Users/<user>`; recorded paths under either are read as the same path under this `$HOME` |
| Filesystem | case-sensitive | APFS, case-insensitive by default; no repo has case-only name clashes today, and path case no longer matters for the registry: the scripts compare checkout paths by file identity, so `Documents/projects` in `projects.toml` names `~/Documents/Projects` |
| Release archives | `linux-amd64` | `darwin-arm64` or `darwin-amd64` |
| The gate's environment | the no-mistakes daemon is a systemd user unit; `~/.no-mistakes/bin/opencode-gate` sets opencode's environment, and `team-capacity install`'s drop-in names the worker login's directory when the worker login is on (section 7) | a LaunchAgent that no-mistakes rewrites on each start, keeping only `HOME`, `PATH` and proxy variables; the same wrapper sets opencode's environment, and the daemon runs on the machine's own GitHub login, which the doctor's `worker login` line warns of while the worker login is on |

## 5. A headless host

A **headless host** is a Linux machine that starts no graphical login and is reached over SSH, as the VPS is.
The scripts tell it by one test, `host_headless` in `bin/lib/team.sh`: `systemctl get-default` says `multi-user.target`, or says `graphical.target` with no `display-manager.service`, as on the VPS's image.
A machine that answers otherwise, or not at all, is taken for a desktop.
On a machine that reads as headless, the doctor's `os` line adds `headless (no graphical login)` and the preflight prints `headless: no graphical login`.
It runs the same stages as any Arch machine; this section holds what differs.

### Daniel's first steps

Before `SETUP.md`, Daniel does these on the new server, in their own account:

1. SSH by key alone, with root login off, and the provider's firewall open to SSH alone.
2. `sudo` asking for a password: `sudo -k; sudo -n true` must fail.
3. `sudo pacman -S --needed git github-cli tmux`.
4. The team account, lingering, so `teamd`, the Discord door and the heartbeat outlive a login and start at boot, and then the way for 1Password (`sops/own-user.md`, "Make the account" and "Make the way for 1Password").
5. In a shell of the team account, `tmux new -A -s team`, and everything after it inside that session, so a dropped connection stops neither the setup nor `team-resume --wait`; the same command reattaches.

Then start `SETUP.md` there, in that session.

### The desktop steps, headless

- The GitHub login (`gh auth login --web`) and the Claude Code login (`claude auth login --claudeai`) each give a URL, which Daniel opens on another machine.
- 1Password has no app here.
  For a team account, Daniel signs in in their own account only: with `team-op-approve` waiting there, `~/agent-team/bin/team-secrets restore` runs in the team account, in a second window of its `tmux`, and one `yes` to the approver restores every file (`sops/own-user.md`, "1Password on a headless host").
  In an account that may use `sudo`, on a host where the approver's way is not made, Daniel runs `eval $(op signin)` in their SSH session (the first time, `op account add`), then `~/agent-team/bin/team-secrets restore` in that same terminal, which stops before fetching or asking anything when `op` is not signed in.
- Chrome, for the workers' browser: `sudo pacman -S --needed chromium noto-fonts`, the fonts being ones a server image lacks.
- Trust: `~/agent-team/bin/team-bootstrap --stage trust` in the SSH session.
- Pinning the coordinator: `claude agents` over SSH, then Ctrl+T.

Two steps make the host the team's own, each once:

- Daniel's zone, when the doctor's `zone` line asks: `team zone set <zone>` (the VPS: `Asia/Taipei`), at Daniel's own command line or by the assistant on Daniel's message (`sops/zone.md`).
- The resource levels: the steps of "The team's resources, once it runs here" (section 2), `~/agent-team/bin/team-capacity install` on Daniel's yes and Daniel's root step among them.

### The coordinator

Nobody sits at this host, so while it holds the lease its heartbeat starts what is missing: `team-resume` after a reboot, and `claude-coordinator` for a coordinator that ended, by the rules `team-timers --help` gives.
A dead assistant alone starts nothing.

- `claude-coordinator --stop` keeps the coordinator stopped, through a reboot too, until Daniel's next `claude-coordinator` or `team-resume`.
  After a reboot under it the assistant is down too: `team-resume` starts both, and `claude-coordinator` the coordinator alone, so `claude-assistant` follows it.
- A bare `claude stop` holds only until the next reboot.
- `team-timers disable` turns the whole heartbeat off: once it returns, no run makes a start, one already under way included.
  A `team-resume` the heartbeat started before goes on, its coordinator and assistant included, and leaves the heartbeat off.

### The walk view's network

The walk view is a page this host serves on its loopback, showing a headless browser that whoever opens it drives.
A prototype opened with `look open` is served at the same address, one of the two at a time, and only over Tailscale.
Daniel reaches the walk view from their own devices through Tailscale, or over SSH.
`~/agent-team/toolkits/frontend/scripts/walk-view --help` names its commands, and `walk-view try` starts it on a page made to feel the delay.
Without the steps below it is reached over SSH alone.

Daniel does these once, in this order.

1. In Tailscale's admin page, under access controls, before this host joins: replace the rule that lets everything reach everything with the two grants below, keeping any other section, and save.
   Keep a copy of the rule you replace, which the undo puts back.
   Then check, with the PC and the MacBook on, that the remote desktop and SSH between them still work.

   ```
   "tagOwners": { "tag:team-host": ["autogroup:admin"] },
   "grants": [
     { "src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["*"] },
     { "src": ["autogroup:member"], "dst": ["tag:team-host"], "ip": ["tcp:80"] }
   ],
   "tests": [
     { "src": "tag:team-host", "proto": "tcp", "deny": ["<your Tailscale login>:22", "<your Tailscale login>:80", "<your Tailscale login>:443", "<your Tailscale login>:445", "<your Tailscale login>:3389", "<your Tailscale login>:5900", "<your Tailscale login>:47989"] }
   ]
   ```

   The first grant keeps Daniel's own devices as they are with each other, and the test makes Tailscale refuse a later edit that opens one of those seven ports to this host.
   What shuts every other port is that no grant or rule names `tag:team-host` as a source: keep it so.
2. On this host: `sudo pacman -S --needed tailscale`, `sudo systemctl enable --now tailscaled`, then `sudo tailscale up --advertise-tags=tag:team-host --accept-dns=false --accept-routes=false`, whose link Daniel opens.
3. On this host: `sudo tailscale serve --bg --http=80 http://127.0.0.1:7979`, which stays through a reboot; with neither a view nor a prototype open, nothing answers behind it.
4. Tailscale's app on the phone, signed in with the same account.
5. With the PC, the MacBook and the phone on, the agent runs `~/agent-team/toolkits/frontend/scripts/walk-view check`, which must say `ok` for each of the three; no Tailscale link is printed before that.
   A device added later is tested the same way before a link is printed again, and one no longer used is removed in Tailscale's admin page.

To undo it:

- On this host: `sudo tailscale serve reset` (step 3), then `sudo tailscale logout` and `sudo systemctl disable --now tailscaled` (step 2), and `sudo pacman -R tailscale` where step 2 installed it.
- On the phone: sign out of Tailscale's app and remove it, where step 4 added it.
- In Tailscale's admin page: put back the rule step 1 replaced, and take out the `tagOwners`, `grants` and `tests` it added.

What the setup leaves open:

- A view's link holds its key, and is in the output of the `walk-view try` that started it: whoever reads it there and reaches the page can use the view while it runs.
- A prototype's link holds its key, and is in the task's thread and in the output of the `look open` that gave it: whoever reads it there and reaches the page can see the prototype while it is open.
- Any account on this host, not only the team's user, can reach port 9222, the view's browser, while a view runs.

### What waits, and what is shared

UI walks and prototyping wait for a host with a screen: `team-ui --capture` and `team-ui --walk start`, the Agent Chrome and the prototyping window all refuse here.

Daniel keeps the VPS set as the home PC is: no disk encryption, and a full `gh` login of theirs as the owner login (in a team account, a sign-in of its own).
The VPS has figures of its own in its `~/.config/agent-team/capacity.json` (`sops/resources.md`, "Each machine's figures").
Of the two Docker cleanups the heartbeat can run (`sops/docker.md`, "The heartbeat's steps"), the stack sweep is on there, as it is unless `stack.json` turns it off, and the janitor is off.

### Known risks

- The VPS's provider caps the CPU at a fraction once a few busy hours have spent the plan's CPU credits, and the cap cannot be turned off.
- The provider can read the disk, which is not encrypted, and Daniel's full `gh` login is on it.
  A team account does not end this.
- In a set-up in Daniel's own account, the user is in the `docker` group, which is root's equal.
  A team account ends this.
- The sessions' deny rules on `~/.ssh` and on `sudo` stop the plain ways only: another spelling, a script, or a compose file that mounts the host gets past them, and in a set-up in Daniel's own account nothing on the machine holds a session that sets out to reach root through Docker.
  A team account ends that way to root, being no administrator, with a Docker that has no root behind it.
- Those rules refuse too much in one case: a command that only names a path under `~/.ssh` is refused.
- After a change that locks SSH out, the provider's console is the way back in; its panel login is on no machine of the team.

## 6. When something fails

- Run `team-bootstrap` again; it resumes where the doctor first fails.
- A FAIL line names its fix; when the fix is Daniel's, ask for it in one request as section 3 says.
- `--dry-run` says what each stage would run, and Daniel's steps, changing nothing.
- The same step failing twice, or GitHub unreachable: the rules in section 1.

## 7. The worker login

The **worker login** is the GitHub account the team's sessions (planner, builder, reviewer, the coordinator and the assistant) and, on Linux, the gate's daemon push branches and open pull requests with: it has the Write role on each project's repository and no access to the records repository.
The **owner login** is the machine's own `gh` login, the repositories' owner, which `team-merge` and Daniel's own terminal run on.
The **records login** is a fine-grained token limited to the records repository, with Contents read and write there, which the team home's own git runs on.

`bin/lib/worker-login` names the account in one `login=<the account's login>` line, a committed constant that changes only through a PR to `dev`, never a registry key, since the registry is a record.
With no such file the worker login is off: every session runs on the machine's own GitHub login, as before, and all this section changes on a machine is the team home's git, which runs on the records login either way.
A file that is anything but that one line makes `team-worker` (but for an ops session), `claude-coordinator` and `claude-assistant` refuse, naming the file, and fails the doctor's `worker login` line.

On a machine the worker login is `gh`'s own login file, `~/.config/agent-team/gh-worker/hosts.yml`, mode 600 in a directory of mode 700, the secret `worker-github-login`, which `team-secrets restore` brings, as it brings every secret.
The records login is the token alone on the one line of `~/.config/agent-team/records-token`, mode 600, the secret `records-token`, which `team-secrets restore` brings too.
`bin/lib/github-login.sh` is the one script in `bin/` that knows where each of the three logins lives.
With the worker login on:

- `team-worker` (but for an ops session), `claude-coordinator` and `claude-assistant` give their session `GH_CONFIG_DIR` naming that directory and `GH_TOKEN` and `GITHUB_TOKEN` empty, so `gh`, `gh-axi` and git all answer with the worker login; each refuses to start a session, naming `team-secrets restore`, while the file is missing, empty or off its mode.
- `command-guard` refuses a session's own assignment or unset of those three names, and the coordinator's settings deny a Bash call naming them, since its session runs no `command-guard`; both hold with the worker login off too.
- `team-merge` runs on the owner login throughout, whatever session runs it.
- The team home's git takes the records login for the records repository's URL, the worker login on or off, through two credential helper values of its own checkout with `credential.useHttpPath` set, which `team-bootstrap`'s machine stage sets once the file is there.
  The helper reads the file at each call, so a token written again is in use at once, and while the file holds none git gets no login there.
  The doctor's `team home login` line checks the file and those values, asks GitHub with a dry run whether the login may push, and fails when any of them is wrong.
  From 30 days before the `expires` date that the team home's `machine/secrets.json` gives `records-token`, and while it gives none, the line warns.
  The line checks too that neither the first fetch URL nor the first push URL of its `origin` spells the records repository's URL another way, which those helpers would not answer for.
  A push URL set apart from the fetch URL and spelled the same wrong way takes two `team-bootstrap` runs, the first setting the fetch URL and the second the push URL.
  Where the checkpoint, the stow, a resume or `team-records-rewrite` reaches the team home's `origin` from outside the team home, the call is given the same helpers and reads no worktree's or project checkout's config.
  The checkout holds no helper of its own for github.com as a whole, so its git asks for any other repository as the machine's global config says.
- `team-capacity install` gives the gate's daemon the worker login in its drop-in; on macOS the daemon stays on the machine's own GitHub login.
- The doctor's `worker login` line fails while the file is missing, is the owner's account, holds a token with scopes beyond `repo`, `workflow` and `read:org`, reaches the records repository, administers a project or cannot push to one, and fails or warns where no ruleset holds the worker login off a project's base branch, or its `main`.
  `team-load-check --probe` shows, on the team's own project, that a ruleset holds the worker login off the base, and GitHub refusing it a merge, a protection change and a repository setting.
- The doctor's `team home push` line asks GitHub whether any worker credential may write to the records repository, whose every branch (`dev`, `lease`, `wip/*`) a resuming machine reads: it fails when the worker login reaches the records repository at all (the worker login line's own reading of the one answer), the reviewer App's installation holds contents or administration write, or a deploy key of the records repository is not read-only, and warns while the worker login is off, since every session then runs on the owner login.
  A session's own git in the team home is `command-guard`'s to refuse (`bin/lib/command_rules.py`): its team home git row refuses a planner's, builder's, reviewer's or topic session's git run there, which `team-load-check --probe` tries, and its team home write row refuses any other session's but the assistant's push, commit, fetch, merge, pull, update-ref or reset run there, and a push into it.

### What holds each base and `main`

A branch's pull request and required check rules hold what may be merged, never who merges it, and an account with the Write role may merge a pull request that meets them.
So a ruleset holds the worker login off each `dev` and `main`, in one of two ways, by whether the branch has a merge queue.

- A branch with no merge queue, a `main` or a base without one, carries one more ruleset, apart from its other rules, that restricts updates ("Restrict updates", `update` in the API), whose bypass list holds the Repository admin role.
  On a `main` that a release App advances, it holds that App too, in mode "Exempt".
  GitHub then refuses a push or a merge into the branch from every other account.
  On a base the role's mode is "Exempt", since `team-merge` merges on the owner login with a plain `gh pr merge`, which an "Always" bypass refuses: GitHub reads "Always" as a bypass the merger asks for, and `team-merge` never passes `--admin`.
  On a `main` the team never merges into it is "Always": only Daniel moves that branch, each move asked for and audited.
  Each branch has its own ruleset, `worker cannot update <base>` on the base with Repository admin "Exempt", and `worker cannot update main` on a `main` that is not the base with Repository admin "Always", each with the update, deletion and non-fast-forward rules on its one branch.
  A repository whose one ruleset holds both branches, as agent-company's, intone_app's and bumbo's did when this rule was written, has it narrowed to `main`, kept as made, and a base ruleset added, which the doctor's warning asks for.
  `team-repo-create` adds those rulesets to a new public repository of an organisation, in its first form, and to a registered one that lacks them, as `team-repo-create --setup-only <project> --word <message id>` on Daniel's word, which adds none for a branch whose rules already hold an update rule, whatever that ruleset's name, and no base ruleset for a queued base.
  On a private repository or a personal account's, which GitHub cannot restrict, it adds none and says so, and the doctor's `worker login` line warns there, as it always has.
  Where a release App advances the project's `main`, add that App to the bypass list of `main`'s ruleset after `--setup-only` adds it, or its releases stop.
  The doctor's `worker login` FAIL for a public organisation repository whose branch no ruleset holds names that command as its fix, or this section for a queued base.
  For a branch whose rules already hold an update rule, which that command adds nothing for, it names that ruleset instead, with the "Restrict deletions" rule to add to it, or, where the worker login bypasses every update rule there, the bypass to remove, and the rule to add too where none would then hold the login, or, where that ruleset covers other branches as well, a ruleset to add on the branch alone; a queued base's fix is still this section.
- A queued base carries no such rule, since the rule refuses GitHub's merge queue too, with "Cannot update this protected ref".
  There its rules, none of which the worker login may bypass, require a pull request, the merge queue and `agent-review` pinned to the reviewer App's id (`sops/merging.md`, "agent-team behind the reviewer App"), so nothing reaches the base but a pull request through the queue whose head that check passed.
  The reviewer App posts `agent-review` on agent-team and on each project `bin/lib/review-app-repos` lists (`sops/merging.md`, "Other projects behind the reviewer App"), so only those bases can be held this way; Conventioner's `dev` is held this way once that section's steps are done.
  GitHub holds such a merge no further: the team's other merge rules there are `team-merge`'s.

Either way, the branch also needs the rule "Restrict deletions" (`deletion` in the API) in a ruleset the worker login may not bypass, since neither way's rules refuse deleting it.

Classic protection's "Restrict who can push to matching branches" is not used: the doctor and the probe read rulesets alone.
The doctor's `worker login` line passes a branch when GitHub, asked as the worker login, says it can never bypass a deletion rule on it, and can never bypass an update rule on it or, on a queued base, any of those three rules, and, when the line passes, names each base it passed the second way.
It warns where a base with no merge queue held by an update ruleset does not exempt the owner login, its fix being the split above when that ruleset's targets name `refs/heads/main` and the base is another branch, else "Exempt" in that ruleset.
A queued base whose `agent-review` is not yet pinned to the reviewer App keeps its update ruleset, and its queue lands nothing, until the pin; then the update ruleset is turned off, with none in its place.

### The steps, in order

Until the PR that commits `bin/lib/worker-login` merges, every session runs on the machine's own GitHub login, as before.

1. Daniel: create the machine account, with two-factor authentication, and give the coordinator its login.
2. Daniel: invite it to the organization `Chan-Software-Services` as a member, set the organization's base permission to "No permission", and give it the Write role directly on each project's repository, so it reaches no other private repository, the records one included.
3. Daniel, then the coordinator: Daniel transfers each project still under their personal account to the organization and gives the account Write on it; the coordinator edits the registry's `repo` of each, and the PR that commits `bin/lib/worker-login` adds each move to `bin/lib/repo-moves.json`.
4. Daniel: hold the worker login off `dev` and `main` of each public project, as "What holds each base and `main`" above says: `team-repo-create --setup-only <project>` on Daniel's word adds the update rulesets, Repository admin "Exempt" on a base with no merge queue and "Always" on a `main` that is not the base, and a queued base takes the queue's rules instead.
   On the Free plan GitHub holds a ruleset only for public repositories, so the doctor warns, never fails, for the rest.
5. Daniel, signed in as the machine account: create one classic token with the scopes `repo`, `workflow` and `read:org`, expiring in a year.
   `gh auth login --with-token` refuses a classic token without `read:org`.
6. Daniel, in their own terminal: write the login with the one command below, pasting the token and ending the input with Ctrl-D, then run `~/agent-team/bin/team-secrets save worker-github-login` once the coordinator has added its entry to the team home's `machine/secrets.json`; on the other machine, `~/agent-team/bin/team-secrets restore`.
7. Daniel: remove the owner's `github.com` entry from `~/.git-credentials`, the file of git's generic `store` helper, which git never asks for github.com, since an empty helper value comes first.
8. Once the PR that commits `bin/lib/worker-login` merges, on each machine: Daniel runs `~/agent-team/bin/team-capacity install` (the gate's daemon) and restarts the coordinator and the assistant, then the coordinator runs the `load-check-probe` drill (`sops/drills.md`).

The one login command, run in Daniel's own terminal, never in a session:

```
mkdir -m 700 -p ~/.config/agent-team/gh-worker && GH_CONFIG_DIR=~/.config/agent-team/gh-worker gh auth login --hostname github.com --git-protocol https --insecure-storage --with-token
```

A new token for the worker login, when the old one expires or the doctor's `worker login` line asks for one, is steps 5 and 6 again; the team home's `machine/secrets.md` says how the other machine takes it.
Sessions running when the constant lands keep the login they started with; a session started after it on a machine without the file is refused until the restore.

### Replacing the records login's token

Daniel writes a new one as "Rotating the records token" in the team home's `machine/secrets.md` says, when the doctor's `team home login` line warns of its expiry, says that GitHub refuses it, or says that the file holds no fine-grained token.
No other login stands in for it meanwhile: the team home's pushes and fetches wait until the new token is in the file.
