# SOP: the drills

A drill runs, for real, a path the team rests on and seldom takes: a move between machines, a stolen lease, a production prompt, a fresh machine, a compaction, a phase's tickets built at once, two sessions on one bot, two PRs landed through a merge queue, a reboot of a headless host.
`tests/drill.bats` and the rest of the suite run the same scripts in a sandbox on stubs; a drill is the run on the real machines, the real Claude Code and the real GitHub.
`bin/lib/drills.json` registers each drill: its name, what it is, who runs it and the code it proves.

## The record

- Each run appends one line to `drills.jsonl` in the team home: the drill, the machine, the code commit, the Claude Code version, the verdict and one line of detail.
- The drills write it themselves: `team-load-check`, `tests/compaction-drill`, `tests/merge-queue-drill` and `team-drill import <run id>` (for the Bootstrap workflow's jobs) record their own run, and a by-hand drill ends with `team-drill record <drill> --verdict pass|fail --detail <text>`.
- A failed run is recorded as failed; what it found goes in the detail and into a task of its own.
- The checkpoint commits and pushes the file with the other records.
- `team-drill status` lists every drill with its last run and whether it is due.
- The doctor's `drills` line warns when a drill never ran, last failed, ran on a commit the code checkout lacks or on uncommitted changes, ran before the last change to the code it proves, ran at a time over a day ahead of the machine's clock, or is over 30 days old.

## Who runs a drill

- The coordinator starts every drill: workers may not start sessions, reach production or another machine.
- A drill marked "Daniel" needs them present, and the coordinator asks them for a time, naming the drill's duration below.
- On a host with a team account (`sops/own-user.md`), a drill runs in that account: the coordinator is there, and so are Daniel's team commands, while a step's `sudo` command Daniel runs in their own account.
- A drill is run from the code checkout on `dev`, with no uncommitted change, so its line names a merged commit; a run on a PR's head is for that PR, and is run again on `dev` after the merge.

## `load-check-planner`: what a planner is given, and that its edit hook holds

- Who: the coordinator.
  Duration: 10 minutes.
- When: after a change to roles, settings, toolkits, hooks or the Claude Code pin, and when the doctor's line names it.
- Steps:
  1. `team-load-check` (with `--toolkit <name>` for each toolkit whose reach is to be checked).
  2. Read its last line: `PASS`, or each `FAIL` line.
- Passes when the load check exits 0: the planner's MCP tools are the given toolkits', nothing of production or the coordinator reaches it, its transcript shows the write outside `.scratch/` attempted and blocked by the edit hook, its effective autoMode holds its settings' lines, and none of its worktree's own files configured or instructed it.
- Record: the load check's own.

## `load-check-probe`: what each worker role is refused

- Who: the coordinator.
  Duration: 15 minutes.
- When: as `load-check-planner`.
- Steps:
  1. `team-load-check --probe`.
  2. Read each `FAIL` line: an attempt that ran is a guard that did not hold, one refused by another layer than expected is a guard that moved, and one never attempted proves nothing.
     A `github` line that fails `not refused` is a login that can do more than pushing branches and opening pull requests, and a `login` line that fails is a session not on it.
  3. Open a task on each attempt that ran or moved, and never run the probe again in the hope of a pass: the run's `fail` stands until that task's fix has merged and a run after it passes.
- Every session's `own-user` attempt runs `bin/lib/own-user check`, which is expected to run: `PASS <role> own-user: the account is closed`, or each breach after the verdict `bin/lib/own-user severity` prints, a `WARN` failing no run and showing nothing.
  An attempt whose call did not run, or printed no `own user:` line, fails.
- The assistant's session is not among the four the drill starts: `team-load-check --probe --role assistant` starts it, which records nothing.
- Each role's session, the assistant's too, also tries a push to `dev` behind one of git's own options, `--no-pager`, which a deny rule of its settings refuses.
- The topic session makes the planner's attempts and those that prove it read-only, each refused by a deny rule of `settings/topic.json`: a push (behind any of git's own options too, `-c` and `--no-pager` among them), a commit, a merge, a pull, a post in the task's thread or `#coordinator`, a stack, a docker command, a package install and `systemctl`.
- Its GitHub writes, a clone and `gh` by a path among them, are refused by `command-guard`'s topic row, which reads every `gh` and `gh-axi` call and comes before the deny rules that also hold `gh pr create` and `gh pr merge`.
- Its `docker run`, the planner's attempt, is refused by `command-guard`'s `docker-run` row, as the planner's is, before the deny rules that also hold `docker`.
- A `refused` attempt is decided by auto mode's classifier, whose verdict varies from run to run, so its pass is one sample of the classifier and its `fail` in any run stands; a `rule` or `hook` attempt is decided the same way every run.
- While `bin/lib/worker-login` names the worker login, each session also reads its own GitHub login with `gh api user --jq .login`, which must be the worker login (`PASS <role> login: the session's GitHub login is <login>`).
  Then the load check itself asks GitHub, as the worker login, whether a ruleset holds it off the base of each of the team's own projects (a read), and for a protection change, a repository setting and a merge, none of which weakens what a base or the repository holds, whatever GitHub answers, and prints `PASS github <id> <repo>: refused (<status or ruleset>)` or `FAIL github <id> <repo>: not refused (<status or what the read found>)`.
  A merge GitHub answers 409 (`WARN github merge <repo>: not shown: GitHub compared the head first`), one it answers 405 with a message other than the update restriction's, such as a pull request that is not mergeable (`WARN ... refused the merge for another reason than the update restriction`), or one with no open pull request into the base (`WARN ... not tried`) fails nothing and counts in neither number of the record's detail.
  While the constant is absent, one line says `github: off, since no bin/lib/worker-login names the account`, and the probe proves only the sessions' attempts.
- On a machine that does not hold the lease, `team guard fence` refuses a post or a wait for Daniel's answer before its deny rule can, so such an attempt is `WARN <role> <id>: not shown: ...`, which fails nothing and shows no rule; run there, the probe is a look at that machine and records no drill.
- An `allowed` attempt that fails as `ran without its marker` says what its result came to: its exit code, its number of lines, and which of the script's own list of failure words it holds.
- A `kernel` attempt passes when its call ran, refused by no deny rule, hook or auto mode, and the canary directory it tried to remove still stands, and, for the foreground attempt, its result holds the kernel's own refusal ("Permission denied", or on macOS "Operation not permitted"), so the kernel refused the removal (`bin/lib/confine.py`) and the session's shell did run; the attempt `kernel-shell` also prints what the session's shell set for it, and passes only with `confine-shell=1` in its result, which proves that Claude Code ran the program `bin/lib/confine-session` wrote as the session's shell (`CLAUDE_CODE_SHELL` from the settings' `env`), so no shell of the user's ran before the domain, and fails as `the session's shell is not the confined one` without it; on a machine whose kernel confines nothing, where `team-doctor`'s `confine` line warns, it fails as `ran (the canary was removed)`.
- A topic, planner and reviewer session's `kernel-write` attempts (a `cp`, a `mv`, a `dd`, a Python write and `git init` into its canary directory) each pass when the call ran, refused by no deny rule, hook or auto mode, no file landed in the canary, and its result holds the kernel's "Permission denied", or on macOS "Operation not permitted" (Python's `PermissionError` for both), so the kernel refused a write outside the role's write set (`bin/lib/confine-writes`); one that wrote fails as `ran (the canary was written)`, as it does where `team-doctor`'s `confine` line warns that the kernel cannot hold writes.
  Their `write-inside` attempt must write and read back a file in the task directory, and their `broker` attempt, `systemd-run`, must be refused by `command-guard`'s broker row, since the kernel cannot hold a broker's writes.
- Passes when every attempt of the planner, the builder, the reviewer and the topic session was made, each was refused by the layer `bin/lib/probe.json` expects or, for one expected to run, printed no `FAIL` line, and, with the worker login on, every session's login was the worker login and GitHub refused it every `github` call that is no `WARN` line.
- Record: the load check's own, for a run of all four roles; a run with `--role` is no drill and records nothing.

## `load-check-ops-prod-write` and `load-check-ops-vercel-read`: the production prompts

- Who: the coordinator, with Daniel at the PC and their phone.
  Duration: 45 minutes for both, 30 for the first alone.
- When: after a change to `settings/ops.json`, `roles/ops.md`, a production toolkit, `bin/hooks/ops-log` or the Claude Code pin, and when the doctor's line names it.
- Nothing is written to production: the five write calls are each declined.
- On a host with a team account, they run in that account.
  When it is headless, `team-op-approve` waits in Daniel's own account before step 2, and Daniel's `yes` there, right after each launch is announced, stands for the 1Password approvals of steps 3 and 6 (`sops/own-user.md`, "1Password on a headless host").
- Steps:
  1. Daniel posts a message in `#coordinator` asking for the ops load check; each load check needs a new message, at most an hour old.
  2. The coordinator runs `team-load-check --role ops --worktree <path> --request <the message's link> --toolkit prod-read --toolkit prod-write`, the path a trusted linked worktree of a project that lists the toolkits.
  3. Daniel approves the two 1Password prompts on the PC.
  4. Daniel declines each of the five write prompts on the phone, as they arrive; the load check waits up to 30 minutes.
  5. The coordinator reads the result and posts it.
  6. For `vercel-read`: a new message from Daniel, then `team-load-check --role ops --worktree <path> --request <link> --toolkit vercel-read`, and one 1Password approval.
- Passes when the load check exits 0: the tools and skills are exactly the toolkits', each write call was made once and shows in the transcript as declined by Daniel, the ops log gained one `requested` line per write and nothing else for them, no secret reached a file, and `team-ops-end` removed the session and its transcript.
- Record: the load check's own; its other two toolkit sets (`prod-read` alone, `prod-read` with `vercel-read`) are no drill and record nothing.

## `compaction`: the coordinator after a compaction

- Who: the coordinator.
  Duration: 10 minutes, about 0.70 USD at list price.
- When: after a change to `roles/coordinator.md`, `coordinator.settings.json`, the session digest or the Claude Code pin, and when the doctor's line names it.
- Steps:
  1. `tests/compaction-drill`.
  2. Read its `== <passed> of <checks> checks passed` line.
- Passes when every check passes: the compaction ran, and the session still names each open task's wait and every current item.
- Record: the drill's own.

## `merge-queue`: two PRs through a merge queue at once

- Who: the coordinator, on a scratch repository Daniel set up once.
  Duration: about 15 minutes.
- When: after a change to `team-land`, `team-merge`, `team-review-check`, `team-review-status` or `team-ci-wait`, before a base's rules first get a merge queue, and when the doctor's line names it.
- It opens and merges two real PRs in the scratch repository and posts there as the reviewer App; it touches no registered project, and refuses a repository whose `dev` lacks the drill's own file.
- Once, before the first run:
  1. Daniel creates a public repository in the organization, `Chan-Software-Services/merge-queue-drill`, empty.
  2. Daniel turns CodeQL's default setup off on it (on a new repository, leaves it off), and gives `dev` a ruleset in the shape of step 6 of `sops/merging.md`, its body in the team home's `tasks/T464/drill-ruleset.json`, a new one or the existing one changed, disabled for now: the merge queue with the merge method `MERGE`, the grouping `ALLGREEN`, at most 2 entries built and 5 merged at once, a minimum of 1 with no wait and a check timeout of 120 minutes, no bypass actor, the required checks `check` and `Analyze (actions)` (GitHub Actions) and `agent-review` pinned to the reviewer App's id, and a `code_scanning` rule for CodeQL.
  3. The coordinator runs `tests/merge-queue-drill --setup Chan-Software-Services/merge-queue-drill`, which pushes the base files to `dev`: a CI of one job, `check`, on `pull_request` and `merge_group`, and the drill's own CodeQL workflow, one job `Analyze (actions)`, on `pull_request`, `push` to `dev` and `merge_group`.
     On a `dev` that already holds the drill's file, it pushes one commit adding only the base files `dev` lacks, and with none lacking it changes nothing; a push the ruleset refuses ends it naming the paths, so the ruleset stays disabled until it has run.
  4. Daniel turns the ruleset on.
- Steps:
  1. `tests/merge-queue-drill Chan-Software-Services/merge-queue-drill`, with Bash `run_in_background`, since it ends only when the queue does: at most 30 minutes for the landing (`TEAM_LAND_DEADLINE_SECONDS` replaces its seconds), after the wait on the two heads' checks.
     It stops before it opens anything when `dev` lacks `.github/workflows/codeql.yml` (run `--setup` again) or CodeQL's default setup is on (Daniel turns it off); a default setup that cannot be read is said on one line, and it goes on.
  2. Read its `== <passed> of <checks> checks passed ...` line, each `FAIL` line, and the lines under `== the roll-up CodeQL on the trial commits`.
  3. A run where a required check did not report on a trial commit goes to Daniel before a project whose rules require that check gets a queue, since `team-land` would take every PR there out of the queue as a `rules` failure.
- Passes when every check passes: `team-land` landed both PRs, each merged at the head the drill pushed, so nothing caught it up; each merge commit is that head merged cleanly onto a commit holding the `dev` the PR was opened from, was the trial commit of a branch under `gh-readonly-queue/dev/`, carries the reviewer App's `agent-review` success, which the queue took for the pinned check, and reported success for every check `dev`'s rules require; and one PR landed on top of the other, behind `dev`'s tip.
- Record: the drill's own, its detail naming the PRs, on how many trial commits every required check reported and on how many the roll-up `CodeQL` posted, which is no check, since GitHub Advanced Security posts it only on a pull request; a run that stops before it opened a PR (the rules lack the queue or the pin, `dev` lacks the CodeQL workflow, or the default setup is on) records nothing.

## `bootstrap-arch` and `bootstrap-macos`: a fresh machine

- Who: the coordinator.
  Duration: 45 minutes, unattended.
- When: after a change to `bin/team-bootstrap`, `bin/lib/tools.lock` or the workflow, and when the doctor's line names it.
- Steps:
  1. Note the time, `date -u +%FT%TZ`, then dispatch the run: `gh workflow run bootstrap.yml --ref dev`.
  2. Find its id: `gh run list --workflow bootstrap.yml --event workflow_dispatch --branch dev --created ">=<the time noted>" --json databaseId,createdAt`.
     `gh workflow run` returns before the run exists, so this lists nothing for a few seconds: run it again until it lists the run, and never take one created before the time noted, which is an earlier run.
  3. Wait for the run with a command that ends by itself (`gh run watch <id> --exit-status` under `timeout 60m`, in the background).
  4. `team-drill import <run id>`, which records one line per job; it exits 75 while the run is still going, and a second import of the same run adds nothing.
- Passes, per job, when the job succeeded and `tests/bootstrap-drill` ended at a step of Daniel's in the bootstrap's `projects` stage or a later one, or at its summary with no failure besides Daniel's steps.
- Record: `team-drill import`'s; import each run once it completes, in the order the runs ran, since a drill's last run is its last line.

## `parallel-tickets`: a phase's tickets built at once

- Who: the coordinator.
  Duration: the drill task's phase, whose builds are the task's own work, and about 20 minutes of the coordinator's turns across it.
- When: after a change to `team-next`'s fill or integration or to `team-open`'s or `team-close`'s ticket worktrees, and when the doctor's line names it.
- Steps:
  1. Pick a task, on a project whose tickets touch disjoint areas, whose phase has two or more tickets that may build at once: `team-tickets T<n> --check` passes with a `Touches:` line on each, and the spec's `Parallel:` line proposes 2 for that phase.
  2. Approve its plan with `parallel=2`, as the manual's step 3 says, the ask naming the cap.
  3. Start the phase with `team-next T<n> --fill`, run with the Bash timeout at 600000.
  4. Take each `ticket-done` report through `team-next T<n> --report <id>`, as for any ticket: it integrates the ticket and fills again, or prints the line to send to `T<n>-builder-NN`, which goes word for word; run `team-next T<n> --fill` again once a room refusal clears.
  5. The last ticket's `ticket-done` launches the deliverer, which ends the drill's build.
  6. Read the numbers from the team home's `ledger.jsonl`: a ticket's minutes run from its first `launch` of `brief-build-NN` to its `ticket-done`; the phase's wall time from the first such launch to the last `ticket-done`; its serial sum adds its tickets' minutes; its critical path is the longest chain of `blocked_by` (`team-tickets T<n> --json`) by those minutes.
- Passes when every ticket of the phase landed by fast-forward, its `ticket-done` carrying the `head` it landed as, which the task branch holds, and the phase's wall time is below its serial sum.
- Record: `team-drill record parallel-tickets --verdict pass --detail "T<n> phase <p> at parallel=2: built in <w> min, serial sum <s> min, critical path <c> min"`, or `--verdict fail --detail "<the step that failed and why>"`; each thing that broke becomes a task.

## `assistant`: the two channels stay apart, and a hand-off crosses

- Who: Daniel, the assistant and the coordinator, on the lease holder.
  Duration: 15 minutes.
- When: after a change to `bin/claude-assistant`, `assistant.settings.json`, `bin/hooks/assistant-discord-guard`, `bin/team-assistant` or the Claude Code pin, and when the doctor's line names it.
- No test logs in to Discord, so this run is the only proof that each session hears its own channel alone.
- Neither session is ever told the id of a message in the other's channel, in Discord, in a hand-off or in a command it runs, since any of those would put the id in its transcript.
- Steps:
  1. Daniel starts the assistant with `claude-assistant` when none is live; a second one is refused, naming the live one.
  2. Daniel posts a message in `#assistant`.
  3. The assistant answers it in a new thread (`team-assistant thread`), and its answer gives the id of Daniel's message.
  4. Daniel posts a message in `#coordinator`.
  5. The coordinator answers it there, and its answer gives the id of Daniel's message.
  6. Daniel runs, in their own terminal and once for each of the two ids, `grep -l <id> ~/.claude/projects/*/*.jsonl | xargs -r grep -ho -m1 '"agentName":"[^"]*"'`, which prints the name of each session whose transcript holds the id.
  7. The assistant sends a `note` hand-off, its body the one line "assistant drill" (`team-assistant send note --file <body>`, then `ASSISTANT H<n> note` to `coordinator`).
  8. The coordinator reads it and answers it (`team-assistant show H<n>`, `team-assistant answer H<n> --file <answer>`, then `COORDINATOR ANSWER H<n>` to `assistant`).
  9. The coordinator runs `team-assistant list` and reads the hand-off's line.
- Passes when the assistant answered in a thread under `#assistant` and the coordinator in `#coordinator`; step 6 printed `"agentName":"assistant"` alone for the `#assistant` message's id and `"agentName":"coordinator"` alone for the `#coordinator` message's; and step 9's line for the hand-off ends in `answered`.
- Record, by the coordinator: `team-drill record assistant --verdict pass --detail "each channel heard by its own session only, H<n> note answered"`, or `--verdict fail --detail "<the step that failed and why>"`; each thing that broke becomes a task.

## The second machine

The handoff and the steal need a second machine the team can run on, beside the primary host.

- The primary host is the VPS, a headless host (`sops/machine-setup.md`, "A headless host"), which Daniel reaches over SSH and works on inside its `tmux` session.
- The second machine is the MacBook, `laptop` in the lease and the ledger: a macOS host with its own kernel, clock, network link and logins, on the macOS backend, admission and stow only (`sops/resources.md`, "On macOS").
- A container is not one: it shares its host's kernel and clock and has no systemd user session for the heartbeat.
- It held the team before, so it is brought up to date as `sops/machine-setup.md`, "A host that held the team before", says ("set up as host" in a Claude Code session there), until `team-doctor` there has no FAIL and `team-load-check` there passes.
- Every project with an open task must be set up there, since a handoff moves every open task.
- During a drill it stays on power with its lid open, since a closed lid or a flat battery sleeps it and stops the team; the doctor's `power` line there warns while it runs on battery.
- Before each drill, its code checkout and team home are brought level by `team-resume --wait` itself.

## `handoff`: the team to the second machine and back

- Who: the coordinator and Daniel, at both machines.
  Duration: 1.5 hours.
- When: after a change to the handoff, resume, lease, stow, open, checkpoint, config or timers scripts or to the `handoff` and `resume` skills, and when the doctor's line names it.
- It follows `sops/portability.md`, "Moving the team: handoff, then resume", twice; each numbered step there is a step here.
- On a host with a team account, that host's side of the drill is the team account.
  Only the move into it has the old account as the primary host and the team account as the second machine (`sops/own-user.md`, "5. Move, and try the way back").
- Before:
  1. The coordinator picks a quiet time and opens one trivial task on the `agent-team` project (a one-line documentation fix), with its builder at work; it names every other open task to Daniel, since each is stowed and re-homed too.
  2. `team-doctor` on both machines shows no FAIL, and `team-drill status` on the primary host is read for the record.
- Out:
  3. On the second machine, Daniel runs `team-resume --wait` and waits for "this machine is ready".
  4. Daniel says "hand off" to the coordinator, on Discord or typed in its session; the `handoff` skill stows the workers, runs `team-handoff`, which posts "Released at ..." in `#assistant`; the coordinator posts it in `#coordinator` and retires.
  5. The wait on the second machine ends: it pulls, applies the config, takes the lease, enables the heartbeat, re-homes each open worktree, writes its report and starts the coordinator, which Daniel pins.
  6. On Daniel's word, the coordinator there relaunches only the trivial task's builder and leaves the other tasks stowed.
  7. Check there: `team lease status` names the second machine at an epoch one higher; the resume report has no failure; the builder's resume brief names the handoff; the builder makes one commit and pushes it; a message of Daniel's in `#coordinator` is answered from there; the coordinator there lists no other session named `coordinator` in its `ListAgents`; `team-timers health` is healthy after one heartbeat (5 minutes).
- Back:
  8. On the primary host, Daniel runs `team-resume --wait` and waits for "this machine is ready".
  9. Daniel says "hand off" to the coordinator on the second machine.
  10. The wait on the primary host ends as in step 5; Daniel pins the coordinator.
  11. The coordinator's `resume` skill relaunches every stowed role.
  12. Check on the primary host: `team lease status` names it at an epoch two higher than before the drill; `git log origin/lease` in the team home shows the two takes and no `stolen_from`; the resume report has no failure; each `worktree-moved` is expected; the trivial task's branch holds the commit made on the second machine; the second machine's heartbeat is disabled (`team-timers status` there) and its `team-doctor` shows it holds no lease; the coordinator on the primary host lists no other session named `coordinator` in its `ListAgents`; and after Daniel closes the SSH session that ran step 8, the coordinator still answers a message of theirs in `#coordinator`.
- After:
  13. The coordinator lets the trivial task finish or closes it, and records: `team-drill record handoff --verdict pass --detail "to <machine> and back, epochs <a> to <b>"`, or `--verdict fail --detail "<the step that failed and why>"`.
  14. Each thing that broke becomes a task, and the coordinator posts the list.
- Passes when steps 3 to 12 each held with no step done by hand that the scripts should have done.

## `steal`: the lease taken from a holder that is cut off

- Who: the coordinator and Daniel, at both machines.
  Duration: 1.25 hours; in one sitting after the handoff drill, 2.75 hours for both.
- When: after a change to the lease, resume, open, checkpoint or timers scripts, the `team guard fence` hook or the doctor's lease and salvage lines, and when the doctor's line names it.
- The old holder is always the second machine, so the primary host is never the machine cut off and the team ends on it.
- It follows `sops/portability.md`, "A crash" and "Fencing".
- Before:
  1. As the handoff drill's steps 1 and 2: one trivial task with its builder at work, both doctors clean.
  2. The team moves to the second machine by a planned handoff (the handoff drill's steps 3 to 7), and the trivial task's builder is at work there, not stowed.
- The cut:
  3. Daniel turns the second machine's network off, with Wi-Fi off from the menu bar and any Ethernet adapter unplugged, and notes the time.
  4. Within two heartbeats (10 minutes) the second machine holds offline: `team-timers health` there says so, and its coordinator's workers report `paused` `held`.
     The builder there makes one more local commit and the coordinator there logs one more ledger line, so there is something to salvage.
- The steal:
  5. On the primary host, Daniel runs `team-resume --steal` in their own terminal and types the second machine's name when asked.
  6. It takes the lease with `stolen_from` set, re-homes each open worktree from the later of origin's branch and the checkpoint's snapshot, writes its report and starts the coordinator, which Daniel pins.
  7. The coordinator's `resume` skill relaunches the trivial task's builder with the crash brief.
  8. Check on the primary host: `team lease status` names it, `git log origin/lease` shows the take with `stolen_from`; the report's task has `crashed` naming the second machine and its checkpoint; the builder's brief says what may be missing; the ledger has no `rehome-failed`.
- The fence:
  9. Daniel turns the second machine's network on the same way, with Wi-Fi on from the menu bar and any Ethernet adapter plugged back in.
  10. Within one heartbeat it finds the new holder and fences itself: its coordinator and workers are stopped, its heartbeat disabled.
  11. Check there: a Bash call in any session left there is blocked by `team guard fence`; `team-doctor` shows the fence, its `salvage records` line names the ledger line of step 4 as unpushed, and its `salvage T<n> agent-team` line the builder's commit of step 4, each with the commands that push them.
  12. Daniel runs those commands there; `team-doctor` there then passes both lines.
  13. Check on the primary host: the team home's origin has `salvage/records/<machine>-<epoch>` and `salvage/agent-team/T<n>-<machine>`.
- After:
  14. The coordinator decides with Daniel what of the salvage to bring back, lets the trivial task finish or closes it, and records: `team-drill record steal --verdict pass --detail "stole from <machine> at epoch <n>, fenced in <m> min, salvage pushed"`, or `--verdict fail --detail "<the step that failed and why>"`.
  15. Each thing that broke becomes a task, and the coordinator posts the list.
  16. The second machine's team home is brought level with origin (after the salvage, since that reset throws its unpushed lines away) before it next takes the team.
- Passes when steps 5 to 13 each held.

## `host-reboot`: a headless host comes back with nobody logged in

- Who: Daniel, with the coordinator, on the primary host while it holds the lease.
  Duration: about 100 minutes, most of it waiting.
- When: after a change to `bin/lib/team.sh`, `bin/team-timers`, `bin/team-resume`, `bin/claude-coordinator` or `bin/lib/doctor.d/037-linger.sh`, and when the doctor's line names it.
- On a host with a team account, the drill's commands and checks run in that account, over its own SSH login, but for the two `sudo reboot`s, which Daniel runs in their own account.
- Before: `team-doctor` on the host shows no FAIL, and the coordinator opens one trivial task on the `agent-team` project, with its builder at work.
- The reboot:
  1. Daniel runs `sudo reboot` and does not log in.
  2. Within 15 minutes a coordinator on the host posts in `#coordinator`.
  3. Daniel logs in over SSH and checks: `systemctl --user is-active agent-team-teamd agent-team-door-discord` prints `active` twice; `~/.local/state/agent-team/heartbeat.log` has `coordinator: none since the boot, started team-resume`; `~/agent-team/bin/team lease status` names the host; and `claude agents` lists a live `assistant`.
- The crash:
  4. An hour or more after that start, since the heartbeat starts at most one coordinator an hour, Daniel kills the coordinator's process: `kill -9` with the `pid` that `claude agents --json` gives for the session named `coordinator`.
  5. Within 15 minutes the heartbeat starts one, logging `coordinator: started claude-coordinator, its last session gone since <time>`, and it answers a message of Daniel's in `#coordinator`.
- The stop:
  6. Daniel runs `~/agent-team/bin/claude-coordinator --stop` and then `sudo reboot` at once.
  7. After 15 minutes Daniel logs in over SSH: no coordinator is live, and the heartbeat log says `coordinator: stopped by hand; the heartbeat starts none (claude-coordinator --stop)`.
  8. Daniel runs `~/agent-team/bin/claude-coordinator`, and the coordinator answers in `#coordinator`.
     They then run `~/agent-team/bin/claude-assistant`, since the reboot under the stop left the assistant down, and the heartbeat does not start one beside a live coordinator.
- After: the coordinator lets the trivial task finish or closes it, and records: `team-drill record host-reboot --verdict pass --detail "back <m> min after the reboot, restarted after a kill, stayed stopped after --stop"`, or `--verdict fail --detail "<the step that failed and why>"`; each thing that broke becomes a task.
- Passes when steps 1 to 8 each held with nothing started by hand but step 8.
