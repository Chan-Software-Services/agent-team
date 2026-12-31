# SOP: moving the team between machines

The method T6 designed, T7 revised and T17 built (2026-10-23), in short; the research is in `tasks/T6/report.md` and `tasks/T7/report.md`, and nothing here needs it.
Each command's `--help` is its exact reference.
`tests/drill.bats` runs these paths in a sandbox (a handoff, a stale lease, a crash and an outage, end to end through the real commands, two machines against local bare repos), and `sops/drills.md` lists the drills that run them for real, between real machines.
Setting up a machine is `sops/machine-setup.md`.

## Principles

- Exactly one machine runs the team at a time: the holder of the lease.
  No confirmed lease, no coordinator and no worker.
- Git is the transport and GitHub the meeting point; nothing moves by copying directories between machines.
- Every machine has the same layout under `$HOME`: the code checkout at `~/agent-team`, the team home at `~/agent-team-records`, the path `~/.config/agent-team/home` names (relative to `$HOME`), and each project at its registry path; a path recorded under any home directory (`/home/<name>/...`, `/Users/<name>/...`) means the same path under this machine's `$HOME`.
- Every script finds the team home the same way: `TEAM_HOME` when set (the tests, and a script calling a sibling), else `~/.config/agent-team/home`, and refuses to start when neither names it; code (scripts, roles, settings, hooks, templates, plugins, toolkits) always comes from the code checkout.
- Conversations are a cache and never move: a resume rebuilds every session from the ledger, the briefs, the tickets, `handoff.md`, the branch and the archived scratch.
- Secrets never touch git, logs, Discord or transcripts.
- The VPS is the default holder; the home PC and the MacBook are its clients, and each stays a machine that can take the team ("The VPS").
- No machine is started remotely: `team-resume` runs at the machine Daniel is at, or in their SSH session to a headless host, where the heartbeat may run it too, after a reboot ("The heartbeat").

## What lives where

Two repositories hold the team, each checked out on every machine:

- **The code**, `Chan-Software-Services/agent-team`, public, at `~/agent-team`: the scripts, roles, settings, hooks, templates, plugins, toolkits and tests, and nothing from the records; changed only through merged PRs to `dev`.
- **The team home**, `Chan-Software-Services/agent-team-records`, private, at `~/agent-team-records`: the records (the ledger, the registry, `tasks/`, `projects/`, `memory/`, `machine/`, `usage/`, `manual-steps.md`), committed straight to `dev` by the scripts, and the `lease` branch; its origin also holds the work a project's origin must not see (`wip/<project>/T<n>` snapshots and `salvage/` branches), since a project's origin may be public.
  Those branches are reached by URL, never through the team home checkout, which fetches only `dev` and `lease` (the doctor's `team home fetch` line).

| What | Where | Moved by |
| - | - | - |
| Scripts, roles, settings, hooks, templates, plugins, toolkits | the code checkout (`Chan-Software-Services/agent-team`), `dev` | git, through merged PRs: `team-merge` fast-forwards the code checkout after merging its own project, and `team-resume` on the machine taking over |
| Plans, briefs, the ledger, the registry | the team home (`Chan-Software-Services/agent-team-records`), `dev` | git |
| The lease | the team home's origin, orphan branch `lease`, one `lease.json` | `team lease` |
| Each task's scratch (spec, tickets, notes, `handoff.md`) | `tasks/T<n>/scratch/` (`scratch-<project>/` for an added project) | `team-checkpoint`, `team-handoff`; restored by `team-open --resume` |
| Work in flight | each project's origin: the task branch; the team home's origin: `wip/<project>/T<n>` | workers' pushes; `team-checkpoint` |
| Claude user config (instructions, settings, skills, plugins) | `machine/claude/` | `team-config capture` (in a handoff), `team-config apply` (in a resume) |
| Auto memory | `memory/<project>/`, which every worktree of the project uses through `autoMemoryDirectory`, and `memory/coordinator/`, the team home's own once it is no project's primary checkout | `team-checkpoint`, `team-handoff` |
| Each machine's Claude usage (token counts, never content), and where each launched worker session's time went and what it did (durations, tool or command names, and counts of searches, edits by file extension and diagnostics only) | `usage/<machine>/`, the time rows in `usage/<machine>/time/` | `team-tokens export`, in `team-checkpoint` and `team-handoff` |
| Each session category's model and effort, and the coordinator's and the assistant's launches | `models.toml` (`sops/models.md`), `sessions.jsonl` | edited by hand and checked by `team models --check`; `claude-coordinator` and `claude-assistant` append to `sessions.jsonl`; `team-checkpoint`, `team-handoff` |
| Each drill's runs (what ran, the machine, the code commit, the Claude Code version and the verdict) | `drills.jsonl` | `team-drill` and the drills that record themselves; `team-checkpoint`, `team-handoff` |
| Tool versions | `bin/lib/tools.lock` | read by `team-doctor` and `team-bootstrap` |
| Which secrets a machine needs (never a value) | `machine/secrets.json`, described in `machine/secrets.md` | read by `team-secrets` |
| Secret values | 1Password, the `agent-team` vault | `team-secrets restore` and `save`, in Daniel's own terminal only |
| This machine's name, its team home's path, its capacity settings and its state (lease record, fence, offline flag, logs) | `~/.config/agent-team/machine`, `~/.config/agent-team/home`, `~/.config/agent-team/capacity.json`, `~/.local/state/agent-team/` | never moved |

`machine/`, `memory/`, `tasks/`, `usage/` and the ledger are records, committed straight to `dev` by the scripts.

## The lease

- `lease.json` holds the holder, an epoch, `held` or `released`, when it was taken and renewed, and `stolen_from`.
  The epoch rises by one each time the holder changes, and is the fencing token.
- Every change is a commit on the tip just read, pushed without force: a rejected push means another machine moved it first, so two machines racing end with one holder.
  `git log origin/lease` is its history.
- The lease also holds an anchor, the ledger's line count and chain head at a commit origin has, which `team-checkpoint` writes (`team lease anchor`) once it pushed the records and `team-handoff`'s release writes as well.
  A take refuses a team home whose ledger does not extend the anchor, so a machine that takes the team carries every line the last holder pushed; accepting such a ledger anyway is `team lease take --accept-ledger` on Daniel's terminal, which takes only on the ledger's line count typed there and logs `ledger-accepted`.
  With another machine still the holder, it is `team lease take --steal --accept-ledger` there, which asks for the holder's name, then the line count, and takes on both.
- A machine takes the lease only on a code checkout at or after the one that released it, with `team` and `teamd` built from that checkout: an older checkout refuses a ledger line of a newer schema version whole, and a binary is bound to the checkout that built it.
  A registry key or a model config key a checkout does not know is ignored by every reader but `team project --check` and `team models --check`, which refuse it, so a key a merge adds never breaks an older checkout's reads; a checkout from before step 5a of the Rust port has no such rule and refuses the key whole.
  `team-resume` fast-forwards the code checkout to origin's before it takes the lease and refuses a diverged one, `--wait` checks that before the release, and its doctor step refuses a `teamd` older than its sources.
  Nothing checks the take itself, a bare `team lease take`, which compares the ledger with the anchor and nothing of the taker's code, or that the running `teamd` was built from the checkout `team-resume` has just pulled, since it ensured the service before the pull: so before the take, bring the checkout level with the releasing machine's and build `team` and `teamd` from it; step 7's third phase has the lease carry the releaser's commit and schema version, so the take can check it.
- `team lease take` takes a released lease; one another machine holds is refused, saying fresh or stale.
  Stale (this machine has itself seen no renewal for over 60 minutes, whatever the holder's clock says: `docs/adr/0028-a-machine-judges-a-lease-stale-from-its-own-readings.md`) changes that message and makes the refusal final (exit 1) where a fresh one is to retry (exit 75): taking it still needs `take --steal` and the holder's name typed on a terminal, which the coordinator's deny rules and the workers' `command-guard` keep every team session from doing.
  A machine that has just started watching a dead holder's lease calls it fresh for that hour; the steal need not wait for it.
  `team-resume --wait` stops on a stale lease, naming that steal; on one not stale and renewed more than 60 seconds ahead of this machine's clock it says by how many minutes, asks that both clocks be checked, names no steal and goes on waiting.
- `claude-coordinator` and `team-worker` (all but the load check's `T0`) refuse unless `team lease check` confirms against origin that this machine holds it; offline, they refuse too.
- `teamd` refuses `team lease take`, `renew`, `release` and `anchor`, with `--steal`, `--accept-ledger` or both too, from a caller it finds under a launch the ledger holds, as a worker's process is: it looks the calling process up in `claude agents --json`.
  A caller that the list or the ledger does not name passes as Daniel's, the load check's sessions included, whose launches the ledger never holds.
  While the list cannot be read, it refuses every one of the four, whoever calls: with exit 75, or with exit 1 a caller that its reading of the last 10 seconds already places under a launch.
  The heartbeat's renewal, the one that ends a GitHub outage too, then fails its `lease` step and tries again in 5 minutes, and while `team lease check` still finds this machine the holder, the run goes on to the checkpoint, the later steps and the alerts.
  `team lease status` and `team lease check` look nobody up and answer any session.
- Team sessions run with `isolatePeerMachines`, so a message to a session on another machine asks first.

## The heartbeat

`team-timers enable` has one job every 5 minutes run `team-timers run` on the holder (`teamd`'s service `agent-team-teamd`, a systemd user unit on Linux and a LaunchAgent on macOS, plus `caffeinate -i` on a Mac): probe GitHub, renew the lease once the last renewal is 15 minutes old or is stamped more than 60 seconds ahead of the clock, checkpoint on each run (once the last checkpoint is 5 minutes old, less a minute for the timer's slack, or is stamped more than 60 seconds ahead of the clock) right after the renewal, so no slower step widens the window of records not yet on origin, then take a reading of the machine's load with the team's use per task and place its sessions in their slices (`team-capacity sample` and `place`), and hold the team to its resource level (`team-level tick`, `sops/resources.md`).
Between the checkpoint and the capacity step it reads the ledger once for lines no reader can parse, looks in the live session list for a session named `coordinator`, runs `team-sweep --json` and remembers since when it has seen each finding, and writes its health record, `health.json` in `~/.local/state/agent-team/`, which `team-timers health` reads and the health line of the list `team inbox --post` posts, the doctor's `health` line and the sweep's `checkpoint-stale` and `health` findings show.
When checkpoints fail two runs in a row, stop for 15 minutes or the last good one is stamped more than 60 seconds ahead of the clock, no coordinator session is live two runs in a row, a live coordinator has left a sweep finding standing for an hour with nothing logged since, the machine's cores have been full for an hour, the ledger holds a line no reader can parse, or another step but `services` fails 12 runs in a row, it posts once in `#coordinator`, and edits that post to say it is resolved once the cause ends.
The `services` step, which reads `teamd service status`, posts nothing: two failed runs in a row make it a sweep finding for the coordinator (`sops/repairs.md`).
A post made in an earlier holding of the lease gets no such edit: the first run after the lease comes back closes it, and posts afresh if the cause still stands.
On a desktop host it never starts or restarts a coordinator itself: its posts name `claude-coordinator`, the command that starts one.
On a headless holder it also starts what is missing, `team-resume` after a reboot and `claude-coordinator` for a coordinator that ended, by the rules `team-timers --help` gives; `claude-coordinator --stop` keeps it stopped.
After those it packs the team home (`git gc`) once it has 200 loose objects, so the records' git stays packed on whichever machine holds the lease; `team-doctor`'s `team home pack` line warns at 400.
It also removes leftover stacks and stops idle ones, unless `stack.json` turns that off, and runs `team-janitor` daily once Daniel turns that on (`sops/docker.md`, "The heartbeat's steps").
It is enabled only on the holder: `team-resume` enables it, `team-handoff` disables it, and a run on a machine that does not hold the lease changes nothing.
`teamd` also has a heartbeat of its own that looks after the machine's settings (`sops/repairs.md`).

## Checkpoints

What a dead machine can lose:

- while checkpoints succeed, about the last 5 minutes of work in flight, since the heartbeat checkpoints on each run;
- none of the ledger's events of a kind its contract marks `"push": true` (Daniel's word and answers, a `plan-approved`, a `merged`, a `closed`, a `ran`), since each writer pushes the ledger the moment it logs one (`ledger_push` in `bin/lib/team.sh`), and a push that fails, or one not tried while the team holds offline, says so on stderr and leaves it to the next checkpoint;
- when checkpoints stop, everything since the last good one, which no window bounds: what holds then is the heartbeat's post in `#coordinator` and the sweep's `checkpoint-stale` finding, both standing until a checkpoint succeeds again.

What `team-checkpoint` does:

- first, before any worktree, `ledger.jsonl`, `level.jsonl` and `sessions.jsonl` alone are committed as `chore: checkpoint ledger` and pushed, so no worktree, however slow or broken, keeps the ledger from origin;
- each open task's task directory is mirrored into its archive in the team home, less what `archive_left_out` (`bin/lib/team.sh`) leaves out, each named on a line of the checkpoint's output, which is no failure: its stderr holds problems only, and the heartbeat logs each of them.
  `team-close` archives the same way, and `team-open --resume` leaves those paths in the worktree as they are;
- each worktree's work is kept on the team home's origin as `wip/<project>/T<n>` (a ticket worktree's, made by `team-open --ticket`, as `wip/<project>/T<n>--NN`), pushed with the worktree's objects to that origin's URL, from a temporary repository that reads none of the worktree's repository config (so no URL rewrite there can send it elsewhere), and never to the project's origin, which may be public (Conventioner's is): the branch head, or, with uncommitted changes, a snapshot commit on it built from a temporary index (untracked files included), never touching the worktree's files, index or stash, and running no command the repository's config names (no `core.fsmonitor`, no filter's clean command, so a file Git LFS would clean is kept as it is on disk);
- untracked files that may hold a secret are left out of the snapshot, each named in the checkpoint's output: a name starting with `.env` or ending with `.pem` or `.key`, or a path that a target in `machine/secrets.json` ends with.
  A secret has no place in git even in a private repository, and a project's `.gitignore` need not cover every `.env` variant a worker makes; such a file stays only on the machine it was made on;
- on the heartbeat, once the checkpoint has run 120 seconds, each worktree not yet begun is skipped, with a note and no failure, and taken first by the next checkpoint (a worktree skipped by each checkpoint for an hour or more is a failure, since its snapshot is that old), so the records commit below still begins inside the heartbeat's 5-minute limit for the checkpoint while GitHub is slow; the archive and snapshot of a worktree begun by then are stopped once the checkpoint has run 180 seconds, and the worktree counted as a skipped one (the git calls that look at it first have no such bound), and the usage export below is stopped at 210 seconds, or 10 seconds after it starts when that is later, with a warning; the checkpoint `team-stow` and `team-handoff` run has no such deadline and takes every worktree;
- `team-tokens export` writes this machine's usage of each complete UTC day into `usage/<machine>/`, and its launched workers' time rows into `usage/<machine>/time/` (a failed export is a warning on stderr and fails nothing).
- every records path `bin/lib/records` lists (the ledger, `tasks/` with the archives, plans, briefs and `tasks/current.md`, the coordinator's current items, `projects/`, `projects.toml`, `memory/`, `machine/`, `usage/` and `manual-steps.md`), less what git ignores, is committed as `chore: checkpoint` and pushed, so the coordinator never commits records by hand; `team-handoff` commits the same set.
  When the team home's hook refuses a path in that one commit, the checkpoint commits each group alone instead, as `chore: checkpoint <group>`, the ledger's first, then the others in name order, so a refused path keeps only its own group out until it is fixed; a group is a top-level records entry, or under `tasks/` the entry one level down (`tasks/T5/`, `tasks/current.md`).

Nothing new means no commit and no push; `team-close` deletes the task's `wip/<project>/T<n>` and every `wip/<project>/T<n>--NN`, and the copies that `team-open --resume` fetched into the primary checkout; `team-close --ticket <NN>` deletes that ticket's alone.

## Fencing

A machine fences itself at once on any reading of origin's lease that finds another holder or a higher epoch, whichever reads it: `teamd`'s lease watch, a status, a check, a take, a renew, a release or an anchor, and a steal's or an `--accept-ledger` prompt, which still shows its prompt.
`teamd` logs the fence's line when its watch, a status or a prompt fences, since a status exits 0 and some of its callers drop the answer.
It writes `fenced`, stops its own coordinator, assistant and `T<n>-<role>` sessions, and disables its heartbeat; from then on `teamd` appends nothing to the ledger until a take clears the fence.
On macOS the caffeinate job goes with the flag, and `teamd`'s LaunchAgent keeps serving, as its user unit does on Linux.
`teamd`'s lease watch reads origin's lease as `teamd` starts and then once a minute, fencing on a lost reading, and keeps what it read in `probe.json` beside the `fenced` flag; every lease command's read of origin, `team lease status`'s included, refreshes it too.
A probe stamped more than 60 seconds ahead of this machine's clock, as one written before the clock was put back is, is never fresh to `teamd` or the hook: the watch's next read of origin rewrites the probe and, on a machine that is not fenced, renews this machine's own lease when its renewal is stamped that far ahead.
The probe also counts how long this machine has seen the same lease commit, each read adding the time since the one before, 180 seconds at most, so a jump of its clock or a stop of `teamd` adds no more than that.
The scripts hold to the same rule: their own check (`lease_origin_tip` in `bin/lib/team.sh`) asks origin again rather than trust such a probe, the heartbeat renews at once a lease of its own renewed that far ahead and checkpoints at once after a last checkpoint stamped that far ahead, and its health view (`bin/lib/health.jq`) reads no last run, lease write, lease take, last good checkpoint or ledger event that far ahead as recent.
The `team guard fence` hook reads that probe and asks the network nothing, so it blocks the coordinator's Discord replies, and its `git push`, `team-merge`, `team-catch-up`, `team-open` and `team-close`, from the moment a fenced machine wakes, before any heartbeat runs, and blocks workers' pushes.
It blocks the assistant's Discord replies the same way, and its `git push`, `team-assistant` and `team-current` (`team guard fence --assistant`), and `team-assistant` refuses its writing forms there by itself too.
It blocks `team post`, `team ask`, `team answer`, `team inbox --post` and `--adopt`, `team-thread wait` and `team-thread archive` for every role the same way, and `team post`, `team ask`, `team answer` and `team inbox --post` (`teamd`'s own lease check, `team_core::fence::lease_refusal`), and `team-thread`'s `--interview`, `wait` and `archive` refuse there by themselves too, the scripts through `lease_refusal` in `bin/lib/team.sh`, as do `team-close`'s and `team-assistant`'s archiving of a thread.
While GitHub is unreachable, or the probe is missing, over 180 seconds old (no lease watch is running) or stamped more than 60 seconds ahead of the clock, the hook cannot tell who holds the lease, so it refuses every call the lease decides, the coordinator's and the assistant's Discord posts, `team answer` and their pushes and team writes included, naming the cause, until the watch reads origin's lease again; so does a machine with no name, a team home with no origin once its last probe is over 180 seconds old, or a lease record of its own that exists but cannot be read while origin's lease names it.
The coordinator then works on what needs neither Discord nor GitHub, and posts what it owes once the watch reads the lease.
The heartbeat, which no hook sees, still posts its one outage notice to `#coordinator` and holds the workers.
`teamd`'s own check refuses a post, its retraction, an ask, an answer, a word, the opening of an interview's or a topic's conversation, a conversation's archiving, the inbox's list or a digest posted, a change to an owe, a notice judged and a production round asked for while the probe or the lease record does not say who holds the lease, naming the cause and what to run; the scripts' `lease_refusal` still passes an unreadable lease.
On a machine that is not fenced, with a fresh probe, it passes them all while the last read of origin failed, whatever the cause, a refused git login included, so until a read succeeds a machine that lost the lease without having read so can still post.
So a coordinator left running on a machine that lost the lease (its fence's `claude stop` failed, or `team-handoff --retire` never ran) acts on nothing the holder's coordinator owns.
`team-doctor` on a fenced machine lists, per task worktree with work origin lacks, the command that pushes it to the team home's origin as `salvage/<project>/T<n>-<machine>`, for Daniel to run.
Like a snapshot, a salvage never goes to the project's origin, which may be public; `team-open --resume` names the same place for a branch here with commits origin's lacks.
A worktree whose head a salvage branch holds, with nothing uncommitted, is salvaged, and neither a salvage nor a snapshot ever counts as landed for `team-close`.
Its `salvage records` line does the same for the team home itself, as "A crash" says.
`team lease take` (inside `team-resume`) clears the fence.

## Offline

- The probe is `git ls-remote` of the lease branch, 20 seconds at most; a network failure is tried again after 60 seconds, and a second one means offline.
  GitHub refusing the login is not offline: it is posted once per refusal (again at the next refused run when Discord refused the post) and the doctor fails it.
- Offline, the holder keeps the lease and holds the team: the heartbeat posts the hold in `#coordinator` once, the hook blocks workers' pushes, `gh` and `team-thread wait` with the hold message (and a wait already running ends with it), and no worker starts, no coordinator starts, and no checkpoint, handoff, resume or take runs.
- The coordinator learns of it through its offline watch, `team-timers watch --once` in the background (or a worker's `paused` `offline` report), sends `T<n> HOLD` to each live worker, and each commits locally, writes `handoff.md` and reports `paused` `held`.
- The first probe that answers renews the lease, clears the flag and posts "GitHub back"; the coordinator sends `T<n> RESUME`.
  If another machine took the lease meanwhile, the renew fences this one instead.

## Holding the team on the MacBook

The MacBook is `laptop` in the lease and the ledger.
While it holds the team, the team stops while the Mac sleeps:

- A closed lid or a flat battery sleeps it, and so does sitting idle while the heartbeat is off, since the heartbeat's `caffeinate -i` stops idle sleep and nothing else.
  So it stays on power with its lid open while it holds the team, and the doctor's `power` line there warns while it runs on battery.
- Nothing runs until it wakes: no session works, and there is no heartbeat, checkpoint, lease renewal or post.
- From elsewhere it shows as silence: the coordinator answers nothing on Discord, and the lease is not renewed, so a machine that has watched it for 60 minutes reads it as stale ("The lease").
- Nothing says on wake that it slept.
  What is left is a gap in the lease's history (`git log origin/lease`), which gets a renewal about every 15 minutes while the Mac is awake, online and running its heartbeat.
- Just after a wake the `team guard fence` hook may refuse every call the lease decides, until `teamd`'s lease watch has read origin's lease again ("Fencing").

CI runs the bats suite on Linux alone, so the Mac runs it each night while it holds the team (`bin/lib/nightly-suite`, whose header says what a run does):

- The heartbeat starts a run from 01:00 to 03:59 of Daniel's zone (`sops/zone.md`), on the commit the code checkout is at, unless that date already has one, so a Mac asleep through those hours has none.
  A run waits up to 60 minutes for room behind other heavy runs, and ends within 5 hours of its start.
- Other work waits behind the run while it holds the heavy-run lock, which for a night's run can be until about 09:00.
  A `team-stack up` that must make a network exits 75 after `wait_minutes`, 15 by default.
  A builder's local end-to-end run, and a project's local checks at a review or a merge, exit 75 after 180 minutes.
  When that work cannot wait, stop the run (below), and the night reads as `stopped`.
- An item on the coordinator's list that starts "The MacBook's nightly suite" says the last night's run did not pass: test files failed, it could not run, it timed out, or it died before writing how it ended.
  The coordinator reads the log the item names and opens a task for what failed.
  The heartbeat closes the item after the next night that ends, and adds a new one if that night did not pass either; a night that was stopped leaves it.
- To start a run by hand: `bin/lib/nightly-suite run --detach`, in the code checkout.
- To read the latest night: `bin/lib/nightly-suite status`.
  Each night's record and log are in `~/.local/state/agent-team/nightly-suite/`.
- To stop a run: `bin/team-heavy stop`, only while `bin/team-heavy status` names `the nightly suite`, since it stops whichever run holds the heavy-run lock.
  A run still waiting for the lock or for room is stopped by TERM to its process, which `pgrep -f 'lib/nightly-suite run'` finds.
  A hand-off stops a run too.

These steps need Daniel's hands, and a coordinator can do none of them from another machine.
The first three are on the MacBook before the drills (`sops/drills.md`, "The second machine"), and the next two once it holds the team:

1. Daniel brings the MacBook up to date as `sops/machine-setup.md`, "A host that held the team before", says.
2. With the team still on another machine, Daniel runs `target/release/teamd service ensure` twice in the MacBook's code checkout: the first may restart `teamd`, and the second must say it is running and current.
3. Daniel stops `teamd` there (`target/release/teamd service stop`), then runs `team-resume`: it must start `teamd` again and not say "GitHub unreachable".
4. Once the MacBook holds the team, the coordinator there starts `bin/lib/nightly-suite run --detach`, then runs `target/release/teamd service restart`: the run must go on.
   Daniel leaves the Mac on power with its lid open for up to 5 hours.
5. Daniel reads its result with the coordinator, and lets it open tasks for what failed.
6. On the day of the move, if Daniel wants a red `rust-macos` to block a merge, they add it to `dev`'s required checks, a GitHub setting that needs no Mac.

## Moving the team: handoff, then resume

1. At the machine taking the team, Daniel starts `team-resume --wait` (or tells the setup session to run it) before anything else.
   It makes sure `teamd` is running and current, runs the doctor, then checks that the team home and the code checkout can fast-forward to origin's (and that the team home holds no commit origin's lacks), so either refuses with nothing changed while the old machine still runs the team; once both pass it prints "this machine is ready: say 'hand off' to the coordinator there now" and waits for the release.
2. Then Daniel says "hand off" to the coordinator, on Discord or typed in its session.
   Its `handoff` skill asks whether that `team-resume --wait` is running and has said so, and starts only on Daniel's yes; it checks (`team-handoff --check`), posts what is in flight, runs `team-stow --all --begin --cause handoff` (each open task's `stowing`, a stow under way, so a compaction or restart before step 3 does not plan the same stow again), sends `T<n> STOW` to each live worker and `ASSISTANT STOW` to the assistant, and waits up to 10 minutes for each `paused` `stowed` report (`team-stow --all --wait`, which ends at the last one) and `ASSISTANT PAUSED stowed` (a builder pushes a `wip:` commit and writes `handoff.md`; the assistant writes its stow note, `assistant/handoff.md` in the team home).
3. It runs `team-handoff`, whose stow step is `team-stow --all --cause handoff --down` (`sops/resources.md`, "Stowing"): workers stopped and removed, every task stack taken down with its logs saved, a forced checkpoint, task branches pushed (a ticket worktree's branch never, its work kept as `wip/<project>/T<n>--NN`), one `stowed` per open task, ending its `stowing`; then every live session named `assistant` stopped and removed; then `team-config capture`, `team-tokens export --through-now`, the records committed as `chore: handoff from <machine>` (all of `tasks/`, `machine/`, `memory/`, `usage/`, the ledger) and pushed, the heartbeat disabled, the lease released, and `teamd` stopped (`teamd service stop`), so that the next start runs the binary built by then.
   A `teamd` that does not stop leaves the handoff done and exit 0: it says why, its message names the command to run before the machine shuts down, and `team-handoff` run again tries the stop again.
   The workers stop before the checkpoint, so it holds their worktrees' last state: a worker that never answered STOW leaves its uncommitted changes in `wip/<project>/T<n>`, and its `stowed` marks that worktree `uncommitted`.
   A diverged task branch refuses its task before that task's workers stop, which logs its `stow-failed` once the skill's `--begin` logged its `stowing`, and the handoff stops before the release, naming it; the other tasks are stowed already when it is run again.
   A stow step that stops (a checkpoint that fails) logs a `stow-failed` for each task whose `stowing` stands and that it did not stow, and `team-handoff` run again logs a new `stowing` and stows it.
   An ops session is never carried over: `team-ops-end` ends it, deleting its transcript and answer file (the fence does the same), `ops` is never a role to relaunch, and a production question left unanswered is Daniel's to ask again on the new machine.
   Each step is idempotent: a run interrupted anywhere finishes when run again, and after the release come only the release line's post in `#assistant`, the stop of `teamd` and the message.
   A run again past the recorded release reads it from this machine's own lease record, with no `teamd`, and starts none; one interrupted before that record was made reads it through `teamd`.
   A release line not yet posted goes only through a `teamd` that is serving, so after a failed post a run again that finds `teamd` stopped does not post it: the line is in the message of step 4, for `#coordinator`.
   `teamd` reads origin's lease again just before it posts the line, so when that reading (or, when origin does not answer, the last one it has) names another machine, as it can once a waiting `team-resume` has taken the lease within seconds of the release, the line is refused, the handoff says why and goes on, and the line is again in the message of step 4.
4. It posts "Released at 14:05 from home-pc. The `team-resume --wait` started on the other machine takes the team now; with none running there, run `team-resume` there.", the line on `teamd` (``teamd is stopped: the next boot, or `team-resume`, starts it on the current binary.``, or `teamd did not stop: <why>` with the command to run) and what config it captured (and any it left to Daniel: a `settings.json` with an `env` key, or a skill folder holding a dotenv-like file) in `#coordinator`, the coordinator posting them, and `team-handoff` has already posted the release line in `#assistant` (in the thread that asked for the handoff, when `--thread` names one), through `teamd`, with no ledger line, since the ledger takes none once the lease is released; `team-handoff --retire` removes the coordinator.
5. The release ends the wait of step 1 (with no `--wait` running, Daniel runs `team-resume` at the other machine, which refuses a fresh lease held elsewhere with nothing changed).
   After the release it pulls the team home and then the code checkout, applies the config, takes the lease, enables the heartbeat, re-homes each open worktree with `team-open --task T<n> --resume <project>` (from origin's branch and the task's archive, with `wip/<project>/T<n>` applied as uncommitted changes to a worktree its `stowed` marks `uncommitted`), then each ticket worktree with `--ticket NN` from `wip/<project>/T<n>--NN` and its own archive, writes `tasks/resume-<date>-<time>.json` (one report per run, never overwritten; each worktree it could not re-home is also a `rehome-failed` in the ledger, which `team-state` shows until the worktree is made), starts the coordinator, then the assistant with `claude-assistant`, which reads its stow note first.
   An assistant that does not start is said with its reason, the coordinator left running, and `team-resume` exits 1: Daniel starts it with `claude-assistant` once the reason is fixed.
   The machine's load never refuses a re-homing: every open task is re-homed whatever the level, and what is admitted is each relaunch (`team-worker`, `sops/resources.md`), by the level's budget, by the week being under its reserve and, for a stowed task, by the cores not being full, so a role with no room waits for the sweep's `level-resume` finding.
6. The coordinator's `resume` skill reads the report, catches up on Discord messages sent while no coordinator listened, relaunches each stowed role with a `resume` brief (which says what became of the uncommitted changes), and each ticket builder of a parallel phase with `team-next T<n> --fill`, logs `resumed all=true`, and posts what resumed and what did not, and whether the assistant started.
7. Daniel pins the coordinator and the assistant in `claude agents`.

Before a machine that has not held the team before starts a builder as a lead with helpers, the coordinator runs `team-load-check --setup lead` there and starts none until it passes, since what holds a lead is that machine's kernel, its Claude Code and its guard.
Its PASS names each hold it could not exercise, which that run does not prove.
The hold after a stopped call (`stopped-hold`) is one of them on every run with today's Claude Code (seen on 2.1.354): its stop of a helper also ends what that helper's calls left running, so no process is left to hold anything.

## A shutdown: a handoff to the same machine

Taking the holder down for a while (an update, a restart, a night off) is a handoff whose next holder is the same machine.

1. The coordinator stows each live worker as for a handoff (`team-stow --all --begin --cause handoff`, then `T<n> STOW` and `ASSISTANT STOW`, up to 10 minutes for each stowed answer), with no `team-resume --wait` to check, since no other machine takes the team.
2. It runs `team-handoff --here`: the steps of a move's step 3 above, but `team-stow --all --cause handoff` without `--down`, so each task stack is stopped, its containers and volumes kept for the restart.
   It stops `teamd` after the release, as a move does.
   A run interrupted after the stow step finishes only with `--here` again, and a handoff started without it only without it.
3. It posts "Released at 14:05 from home-pc for a restart here. After the restart, run `team-resume` here." with the line on `teamd`, as a move's step 4 gives it, and the config lines in `#coordinator`, the coordinator posting them, and `team-handoff --here` has already posted the release line in `#assistant` (in the thread that asked for the restart, when `--thread` names one); `team-handoff --retire` removes the coordinator.
   The lease is released, the heartbeat disabled, `teamd` stopped, and the team's sessions stopped and removed.
4. After the restart, Daniel runs `team-resume` on the same machine.
   It starts `teamd` if the boot did not, as on a machine that never restarted, takes the lease again (its epoch kept, since no other machine held it), enables the heartbeat, finds each worktree where it was, and starts the coordinator and the assistant; each task stowed here gets the line "T1: stowed here on home-pc: a same-machine resume", and `here: true` in the report.
   The level holds: neither `team-handoff` nor `team-resume` writes `level.jsonl`, so the team comes back in the mode and at the level it had.
5. The coordinator's `resume` skill relaunches the stowed roles as after a move; a relaunched builder's `team-stack up` starts its stopped stack again, with its data.

## A crash

- The surviving machine: Daniel runs `team-resume --steal` in their own terminal and types the dead holder's name.
  If it stops because this machine's ledger does not extend the lease's anchor, they run the command its refusal names, `team lease take --steal --accept-ledger`, type the dead holder's name and then the ledger's line count, and run `team-resume` again.
- A task crashed when its latest `stowed`, `stow-failed`, `launch` or `worktree-moved` is a launch on another machine (or one naming none, as an old launch); one last launched on this machine did not, since this machine only restarted, so its live worktree gets no crash's snapshot.
  On a crashed task, `team-open --resume` resumes it from the later of origin's branch and the head `wip/<project>/T<n>` holds, and applies the snapshot as uncommitted changes only when its parent is that head.
- The resume brief tells each worker the checkpoint it starts from and what may be missing, as "Checkpoints" says, with any no-mistakes run in flight, so it checks before building on it.
- When the dead machine boots, its still-enabled heartbeat finds the new holder and fences it before anyone could start a coordinator there (sessions do not restart on their own after a shutdown, and a headless host's heartbeat starts none on a machine that does not hold the lease); its doctor then lists the salvage commands.
- Its doctor's `salvage records` line names what its team home holds that origin's branch lacks, the commits and the uncommitted records (the ledger lines of its last minutes, with their count), and the commands that commit them as `wip: salvage records from <machine>` and push the head to the team home's origin as `salvage/records/<machine>-<epoch>`, the epoch of the lease that machine last held.
  Daniel runs them before that team home is brought level with origin, since the reset that levels it throws those lines away; the line passes once the salvage branch holds the head and nothing is uncommitted.

## Two set-ups on one machine

A machine can hold an old set-up in Daniel's account and another in a team account, as while it moves to one (`sops/own-user.md`).

- The scripts take them as two machines: each has a name of its own, such as `home-pc` and `home-pc-team`, and its own checkouts, lease record and heartbeat.
- The team moves between them as between any two machines, by a handoff.
- A steal between them starts by stopping the other account, since a steal stops none of its sessions or stacks by itself, both share the machine's ports, and its network cannot be turned off for one account.
- `sops/own-user.md`, "The trial", gives the commands that stop the account and start it again, and the way back to the old set-up.

## A repository that moves owner

GitHub redirects a moved repository's old URL, but only until someone makes a repository at the old name, so each machine follows a move.
`bin/lib/repo-moves.json` is the table of the moves, old `owner/name` to new; every reader of the ledger and every script that takes a PR URL reads a URL under either owner as the same repository, and logs it under the new one.
Its moves of 2026-11-14 took agent-team, agent-team-records, Conventioner and intone_app from Daniel's own account to the organization `Chan-Software-Services`.
Its move of 2026-11-16 took the no-mistakes fork, which `bin/lib/tools.lock` builds the gate from, to the same organization.

The coordinator's steps, in order, once the code that adds a move has merged:

1. The registry edit: `team project --check` names each project whose `repo` is a move's old one, with the `repo` to set; set each in `projects.toml`, in one commit of the team home, and `--check` passes.
2. On each machine, `team-doctor`'s `moved origins` line names the code checkout and the team home when its origin names a moved repository, and each other registered project's `moved origin <project>` line its primary checkout, each with its fix; run `git -C <path> remote set-url origin https://github.com/<new>.git` for each but a treehouse project's, and each line passes once its checkout is fixed.
   `team-load-check` goes on past a `moved origin <project>` failure of a project none of its sessions needs, as it goes past that project's other lines, and stops on `moved origins`, so a treehouse project's move can wait for a time when no session runs in one of its slots.
3. For a treehouse project, whose pool treehouse names `<checkout's folder>-<the first 3 bytes of the SHA-256 of the origin URL, in hex>`, so that a bare `set-url` would send the next lease to a new, empty pool and the registry's `slots` would stop matching, move the pool with the origin, keeping its pre-warmed slots, their work and their leases:
   1. Check that no session runs in a slot: `treehouse status` in the primary checkout lists each leased slot with its holder, and `team-state` shows none of those tasks with a live session; stow or hold each that has one, since a held task may keep its lease for weeks.
   2. Run `team-pool-move <project> https://github.com/<new>.git`, which refuses, with nothing changed, a slot with a process in it, a slot treehouse already quarantined, a treehouse version or state format it was not checked against, and a pool already at the new name beside the old one; then, under the pool's lock, renames the pool folder to the name treehouse derives from the new URL and rewrites treehouse's state for the new folder with the pool's own key, repairs the slots' worktrees, sets the origin, and checks that `treehouse status` lists each slot leased by its holder.
      A refusal after the rename names what is done and how to finish, which is running it again; a failure of its final check leaves the move done, and a run again then only checks.
      Never rename the folder by hand: treehouse authenticates each slot's state by its path, so on a renamed pool it quarantines every slot, frees each one it can prove safe after moving that slot's untracked files into a backup folder, and leaves the rest leased to its `recovered` holder, which `treehouse lease` refuses.
   3. Rewrite the project's `slots` in `projects.toml` under the new folder, which `team-pool-move` names, in a commit of the team home.
   4. For each task it names as holding a slot, run the `team-open --task T<n> --resume <project>` it prints (`--ticket <NN>` for a ticket's slot), which finds the task's branch in that slot at its new path and logs `worktree-moved`, so the task resumes there; for a task it refuses (a branch with commits origin lacks, or uncommitted changes on a branch behind origin), fix what the refusal names (a salvage push or a dirty slot is Daniel's word) and run it again before that task resumes.
   5. Check that the doctor's `origin`, `slots`, `leases` and `moved origin <project>` lines pass.
4. For a gated project (`delivery = "no-mistakes"`), re-register it with the gate: `no-mistakes init` in its primary checkout, then check that `no-mistakes status` there names the new URL as its remote.

## The VPS

Daniel's rented VPS, a headless host (`sops/machine-setup.md`, "A headless host"), holds the team for good.

- The home PC and the MacBook are its clients: Daniel reaches the team from them by Discord, Remote Control and SSH.
- Each stays a host that can take the team as the second machine, so the lease and fencing stay, for failover and maintenance.
- Logins are made over SSH: GitHub's and Claude Code's by a URL opened on another machine, and the secrets by `op signin`, then `team-secrets restore`, in Daniel's SSH session; a team account takes Daniel's approver in place of `op signin` (`sops/own-user.md`, "1Password on a headless host").
- Supervision is the heartbeat's coordinator step ("The heartbeat"), not a coordinator service under systemd, since agent view does not restart sessions after a reboot.
- Trust is accepted once per root over SSH (`team-bootstrap --stage trust`); the doctor's check is the same.
- Sizing: worktrees are made on demand, and each worker's treehouse slot has its own `node_modules` and Docker stack, so the resource level and the machine's RAM and disk bound the worktrees (`sops/resources.md`), a treehouse pool's `max_trees` being its own cap.
