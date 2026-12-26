---
name: recover-worker
description: The recovery ladder for a stuck worker. Use when a worker is silent, idle without reporting, waiting for input it should not need or at a permission prompt, or reports the same failure twice, or when team-sweep names a silent, waiting-input or stalled session. Use it too when a usage limit has stopped workers or may be holding them, whatever the sweep calls them.
---

# Recover a worker

Climb the ladder one rung at a time, and stop at the rung that frees the worker.
Run `team-state T<n>` first, so you act on the task's state, not on the last message you remember.

When one stop the ledger did not see ended several sessions at once (the usage limit, a crash, a reboot), first log each stopped task's park with when it began, the limit message's time when you have it, else the task's last event before the stop: `team-log T<n> paused cause=limit reason="usage limit: <what stopped it>" since=<ISO time>`, with `cause=shutdown` for a crash or a reboot.
The relaunch, or that `resumed`, then clears it, and `team-time` counts the stop as the usage limit (or the machine off), not as work, by its cause.
The heartbeat logs the weekly limit's stop itself, so log none for a task whose ledger already holds its `paused` of that stop, reason `the week's usage ran out at <time>`, whether that park still stands or has ended.
`grep "the week's usage ran out at " ledger.jsonl | grep '"task":"T<n>"'` lists them, where `team-state` shows a standing park only.

After a usage limit's reset, look before you relaunch: a session may have waited the limit out itself (the retry watchdog in its settings) and be working again.
Run `team-sweep` once more, since a finding its watch printed during the wait may be over.
End each usage limit park logged by hand whose limit has ended with `team-log T<n> resumed id=<the park's id>` (the heartbeat ends its own once the week is back), so the sweep watches the task again (it names no ticket builder that is live and idle after its park, so look at that one yourself), and relaunch only a worker that has ended or has written nothing 30 minutes after the limit ended, at its reset or lifted early.

1. **Read its log.** `claude logs <session id>` shows what the worker last did and where it stands.
   Often the answer is there: a prompt it is waiting on, a question it asked in the wrong place, a finished step it never reported.

**A usage limit** is no fault, whatever finding named the worker: the end of its log shows a retry waiting for a limit to reset, or `team-quota status` shows the week, the 5-hour window or its model's own week at 100% with the reset ahead and its log shows no other cause.
Stop nothing, send nothing and climb no further.
Unless a limit park of the task stands, or the heartbeat has logged one for this stop, as above, log `team-log T<n> paused cause=limit reason="usage limit: <which limit, and when it resets>"` (a ticket builder's with `session=`, as below).
The sweep names no silent or stalled worker of a parked task, so keep one current item for the reset: `team-current add watch - "see that the usage limit parks of <the tasks> ended at <the reset> and their workers write" --where "ledger <a park's UTC time>" --review-by <the reset's date, UTC>`.
At the reset end those logged by hand, as above, and close the item once their workers write or are relaunched.
When only one model's limit is out and the rest of the team works on, tell Daniel in the task's thread which model and when it resets, and ask whether to relaunch the worker on another model.

On a `waiting-input` finding that names an open dialog, or a log that shows the worker at a permission prompt, take the dialog rung in place of rung 2.
You settle it without Daniel: never answer the dialog, and never pass it to Daniel to answer.
The one exception is an ops session's production write prompt, which Daniel approves or declines on their phone: tell them in `#coordinator` that it waits, and leave the session running.
An ops session at any other dialog ends with `team-ops-end T<n>`, and its relaunch waits for a new request of Daniel's.

- **A call the work can do without**: take rung 3, whose "Progress so far" names the call and tells the worker not to make it.
- **A call that was the work itself**: `claude stop <session id>`, launch nothing, and treat it as a denial (hard rule 2), logging `team-log T<n> blocked cause=denial reason="<the call, asked at a permission prompt>"` (a ticket builder's with `session=`, as below).
- **Nothing to relaunch now** (the worker's work is handed on, or its task is on a hold or a pause): `claude stop <session id>` alone, and where the park's end will relaunch it, write its brief's "Progress so far" now.
- **An unanswered ask** that did not hold the worker's work takes `--past-ask <id>` on the relaunch.
- Ask Daniel in `#coordinator` only for what only they can grant: an install, a setting, a production toolkit.

On a `stalled` finding, take the stalled rung before rung 2.
The finding names the tool call the worker waits on, whether it runs in the background or in a subagent, and for how long.

- **A call in the background** (the worker's turn has ended): send the worker one line naming the command and what it waits on; a message wakes the session.
- **A call in the foreground** (it holds the turn): find that command's process among the descendants of the session's `pid` from `claude agents --json` (`ps -A -o pid=,ppid=,args=` lists each process with its parent), kill that exact pid and no other, then send the worker one line saying why.
- **A CI wait** (a worker's `team-ci-wait`, run by hand, or a builder's `team-ci-run` on its branch's head): each always ends, naming a stuck check, and the PR's checks are the coordinator's own wait, `team-next T<n> --ci`, which reruns a stuck check itself: free the worker's wait as above and tell it to go on with its brief, which for a `team-ci-run` is to run it again, since it waits on the same run and the builder reports only once it exits 0.
- **No tool call running**: the session is stuck inside Claude Code, so go on with rung 2.

When the worker stays stuck, the ladder goes on from rung 2.

2. **Send one line.** SendMessage to the worker's name with the one thing it needs: the answer, the next step, or "report where you stand with the protocol's kind".
   Check the sweep watch (`team-sweep --wait`) is running, arming it if not, and give the worker the time to act: its finding was there when you re-armed the watch, so the watch wakes you if it still stands 30 minutes later.
3. **Stop and respawn.** `claude stop <session id>`, then add a "Progress so far" section at the top of its brief in `tasks/T<n>/`: what it did that the ledger does not hold (ticked boxes, uncommitted work, the step it was on), what is left, and what went wrong; the tickets done and the reviews are the ledger's, which `team-state T<n>` reads.
   Launch a fresh worker with the same `team-worker` command and brief.
   Log why: `team-log T<n> blocked reason="<what stuck it>"` before the stop; the launch clears it.
4. **Escalate.** When a second respawn fails the same way, run `team-log T<n> failed reason="<evidence>"` and send Daniel FAILED in the task's thread: what the task needed, what each attempt did, and the log lines that show it.

A ticket builder of a parallel phase (`T<n>-builder-NN`) is recovered in its own ticket worktree, on its ticket's brief, while the other tickets build on: rung 3 logs `team-log T<n> blocked reason="<what stuck it>" session=<its 8-character session id>`, the id the sweep names it by and `team-state T<n> --json`'s workers carry, which parks its ticket alone, and launches `team-worker T<n> builder <its ticket worktree> -- "Read your brief at <the path of tasks/T<n>/brief-build-NN.md>"`, the worktree the one `team-state T<n> --json` lists with its `ticket` and `returned` false.
On the sweep's `ticket-gone` (its session is gone with its ticket not done), run `team-next T<n> --fill` first, which relaunches itself one whose launch was on another machine (a crash) or on this one before its last restart, and names one that ended with no restart since, one whose stow failed on another machine, one whose process still runs, or one whose ticket worktree is not on this machine (make it with the `team-open` line it prints, then `--fill` again): take rung 3 at once for one that ended, writing the brief's "Progress so far" from its ticket worktree (`git log` and `git status` there).
One it names as launched before the restart with its process running is never relaunched, since two builders would write one worktree: start at rung 1, as its session may be alive, or its `pid` another process's now.

A low context reading is not a reason to intervene: a worker compacts and goes on.
A worker that is busy and logging progress is working, however long it takes.
