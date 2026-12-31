---
name: level
description: Set the team's resource level on Daniel's word, and stow or relaunch tasks to fit it. Use when Daniel says "level full", "level minor", "level none", "auto", "manual" or "shut down" in #coordinator, or team-sweep reports a level-stow, level-resume or level-launch finding.
---

# Level

The team runs at one of three levels, each a share of this machine: full (90%), minor (30%) and none (0%); `sops/resources.md` says how each is held.
In manual mode the level holds until Daniel changes it; in automatic mode the heartbeat picks it from what Daniel's own programs use.
`team-level` records each change in the team home's `level.jsonl`, so the level holds across restarts and handoffs.
You stay up at every level, outside the share.
The team's use counts its memory in RAM and in swap against a budget of RAM, so a team that has spilled into swap reads over budget and stows, and `team-level status` says how much of its use is swap.

## Daniel's word

1. **Record.** On Daniel's "level full", "level minor", "level none", "auto" or "manual" in `#coordinator`, run `team-level <word> --message <id>`, the id being their message's.
   It records the change in `level.jsonl`, applies the limits, and prints one line, "Resources: manual, minor (30%): 9.2 GiB and 3.6 cores for the team; 6.1 GiB reserved; load 0.4 per core; T171 and T174 stow."
2. **Acknowledge.** Post that line in `#coordinator` word for word, with any line it said on stderr about a limit it could not set.
3. **Stow.** When the line names tasks to stow, stow them as "Stowing tasks" says, with `--stop-runs`: Daniel asked for the room now, so a running test or gate stops.
   "Nothing needs to stow" ends it; "what must stow is unknown" means `team-capacity plan` failed: post its reason (on stderr) and wait for the sweep's `level` finding.

"Shut down" is not a level: follow the `handoff` skill's same-machine case.

## The sweep's findings

- `level-stow` ("level: over budget at minor (30%): stow T174, then T171", newest task first, and a task whose walk counts after every other) comes once `team-capacity plan` confirms the team is over budget, in two readings in a row or in one since the level changed, a drop automatic mode made included: stow the tasks it names as "Stowing tasks" says, without `--stop-runs`, so a running test or gate finishes first.
- `level-resume` ("level: T171 fits again: relaunch its builder") names one task at a time, the earliest stowed of those that fit, whether the level or a handoff stowed it (one the `resume` skill could not relaunch): relaunch it as "Relaunching a task" says, and once it is launched the next finding names the next.
  It never names a task on hold: Daniel's hold (`held message=<their message id>`) and an ask no launch went past hold it wherever they were logged, and to keep a stowed task stowed for anyone but Daniel, log `waiting on=<who>` after its stow; `resumed id=<that park>` lifts it (Daniel's hold only with `message=` of their word), the ask's answer ends its hold, and `level-resume` then names it once it fits.
- `level-launch` ("level: T5 has room again: launch its reviewer, refused for room at <time>", or for the week's reserve "level: T5 is under the week's reserve again: launch its reviewer, refused for the week at <time>") names a task whose launch `team-worker` refused with 75, which logs that refusal itself (`paused cause=room role=<role>`, or `cause=limit` for the week, with its line), one task and one role at a time, a task's next refused role once that one launched: run the same `team-worker` command again, with the brief you wrote for it; a 75 again logs its own `paused`, and the next `level-launch` names it again.
  For a ticket builder of a parallel phase (its `paused` names a `brief-build-NN` brief, or a `brief-resume-build-NN` one for a relaunch, and `team-state T<n>` lists ticket NN's worktree), run `team-next T<n> --fill` instead, never by role: it launches each ticket ready under the cap, and its own 75 says which tickets wait for room.
  It never names a task on hold either: Daniel's hold and an ask no launch went past hold it wherever logged, and `waiting on=<who>` after the refusal keeps it unlaunched; `resumed id=<that park>` lifts it.
- A launch refused for the CPU ("the machine's cores are full", "the team's base is full", "the allowance is spent" or "the host limits this machine") needs no act: `level-resume` and `level-launch` name it once there is room, and only Daniel's word raises `load_per_core` or `session_share` (`sops/resources.md`, "Full cores").
- A launch refused for the week ("the week is at 96%, at its 95% reserve") needs no act either: `level-resume` and `level-launch` name it once the week is no longer held and it would be admitted, and only Daniel's word raises `quota_reserve` (`sops/resources.md`, "The week's reserve").
- `level` (an error) is `team-capacity`'s: fix what it names, or take it to Daniel.

## Stowing tasks

1. **STOW.** First run `team-stow <tasks> --begin`, which logs each task's `stowing`, so a compaction or restart before step 4 does not plan the same stow again; then send `T<n> STOW` to each live worker of the named tasks, each ticket builder `T<n>-builder-NN` among them, but never to an ops session (`T<n>-ops`), which `team-stow` ends.
   A live worker here is each `T<n>-<role>` session, ops apart, that `claude agents --json --all` lists in any state but stopped: step 3 waits for those.
2. **Stop runs.** For Daniel's manual change only, run `team-stow <tasks> --stop-runs` right after: it stops each task's heavy and test runs and aborts its active gate run, so a worker blocked in one returns and reads the STOW.
3. **Wait.** Wait up to 10 minutes for each `paused` `stowed` report, running nothing on it, since `teamd` has logged it, never `team-next`, which would launch a fix round's builder.
   Do the waiting with `team-stow <tasks> --wait` under Bash's `run_in_background`, so a topic's `PAUSED stowed` still reaches you, to log: it ends once every live worker of the tasks has answered, or after the 10 minutes, naming each that has not.
4. **Run.** `team-stow <tasks>`: it stops the tasks' sessions and stacks, checkpoints, pushes their branches and logs one `stowed` per task, with cause level.
   A worker that had not answered is stopped as it stands; the checkpoint keeps its uncommitted work.
   Exit 1 names each task it refused (a diverged branch, a session that would not stop), each logged `stow-failed`: fix what it names, then run it again, which stows only what is left.
   Exit 75: the lease is unconfirmed (GitHub unreachable, no `teamd` serving) or another `team-stow` runs; run it again once that clears.
5. **Post.** In each task's thread: stowed for the level, and who did not answer STOW.

A task stowed on Daniel's word until a later word of theirs is logged `held message=<their message id>`.

## Relaunching a task

A ticket builder of a parallel phase (a builder whose last launch has a `ticket` in `team-state T<n> --json`'s workers) is relaunched with `team-next T<n> --fill`, never by role: it relaunches each stowed ticket builder in its own ticket worktree on its resume brief (a `built` ticket's only once it is asked, as `team-next --help` says), then launches each ticket ready under the cap; its 75 is step 2's, and step 3 follows once it has run.

1. **Brief.** For each role the `level-resume` finding names: its last brief, the newest `tasks/T<n>/brief*.md` whose first line is `# T<n> brief (<role>)`, other than a `brief-resume-*.md`, or for a builder stopped in a round of a review's findings the round's, rendered first with `team-brief T<n> builder-round --name round-<k>` as the `resume` skill says; then `team-brief T<n> resume --name resume-<role> --force --set role=<role> --set brief=<that brief> --set from="the stow for the level at <the stowed time>" --set snapshot="none: your worktree stayed in place, as you left it"`, or for a task a handoff stowed the `from` and `snapshot` the `resume` skill gives it.
2. **Launch.** `team-worker T<n> <role> <worktree> -- "Read your brief at <path>"`, with each `--toolkit` of the role's last launch.
   It refuses a task on Daniel's hold, one with an open ask unless `--past-ask <id>` names it, and a feature task's build before its plan, each with its reason, starting nothing.
   Exit 75 means it has no room after all, in the level's budget, for the CPU or under the week's reserve, or `team-capacity admit` judged nothing (`capacity.lock`), and `team-worker` has logged its `paused` itself (`cause=room`, or `cause=limit` for the week): leave it for the next `level-resume` (or, once a launch followed the stow, `level-launch`).
3. **Log.** `team-log T<n> resumed all=true` once the task's roles run again, which ends every park but Daniel's hold and an ask's wait, and say so in its thread.
