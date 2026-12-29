---
name: design-pause
description: Carry out Daniel's answer to a design pause. Use when team-next prints a line starting "paused:" that names a design- ask, or Daniel answers one.
---

# Carry out a design pause

In a project whose `design_watch` is true (`team project <project> design_watch`), at a findings round, when a PR's reviews with findings come to 3, 6, 9 or a later multiple of 3, or the churn alarm holds, `team-next` asks Daniel itself with `team ask T<n> design-<head8>`, prints `paused: asked Daniel design-<head8> (<reason>)`, and sends nothing to the builder.
A project without `design_watch` never pauses, so this skill, answer **2** included, never applies there: its churn alarm prints a `churn:` line leaving the call to you, or to Daniel for guarded areas, as `team-next`'s help says.
The ask parks the task until Daniel answers, so `team-next` and `team-worker` refuse every builder, reviewer and planner launch that does not name it with `--past-ask` meanwhile, and a rerun of the same `team-next` asks nothing again: it prints that the answer is awaited.
A `paused:` line that names a `pick-` ask is no design pause: it is about how the build differs from Daniel's pick, and you follow the line itself.

1. **Take the answer.** On Daniel's reply, run `team answer T<n> design-<head8> <message id>`, which checks the message is theirs, logs it, ends the wait and prints its text.
   Their answer is one bold number, as the question offered: **1** redesign here, **2** redesign in the architecture review, **3** narrow, **4** revert the fix that widened (offered only on the churn alarm), **5** one more round.
   An answer that is none of them, or more than one, goes back to Daniel as a one-line question in the task's thread before anything else.
2. **Act on the number.**

**1** - Redesign here: the plan is rewritten, not patched.

- When the task has a `plan-approved`, withdraw it with Daniel's answer: `team-log T<n> plan-approval-withdrawn message=<their answer's id>`.
- Stop the holder, the live builder the round line would have gone to (`team-state T<n>` lists it with its session id), with `claude stop <its session id>`, before the planner's launch: its commits stay in its worktree for the replan's builders, who start fresh from the new tickets.
  Never send it `T<n> STOW`, since its `paused` `stowed` report through `team-next` would launch a `builder-round` for findings the redesign may drop.
- Write a read file in `tasks/T<n>/` naming the task's review files (the findings files the reviews' messages named), the PR's URL and Daniel's answer verbatim.
- Run `team-brief T<n> planner-feature --set-file read=<file>`, then `team-worker T<n> planner <the task's worktree> -- "Read your brief at <path>"`, the path being what `team-brief` printed.
  Tell the planner, in that file, to write the rewritten plan to `.scratch/task/plan.md` in its worktree, never to the team-home `tasks/T<n>/plan.md`, which its `scratch-only-edits` hook refuses it.
  Tell it there too to keep each done ticket whose work stands, delete those the redesign drops, and number new tickets on from the highest.
  Tell it there too, before it rewrites anything, to name the one thing the failed fixes all assumed, to test that on its own with a read-only check, and to put the assumption, the test and what it showed under a `## What the failed fixes assumed` heading of the new plan, where the next review reads it.
- Once the planner's `done` report has gone through `team-next`, copy its draft, `.scratch/task/plan.md` in its worktree, into `tasks/T<n>/plan.md`, then take the plan to approval as step 3 of the manual says, put to Daniel whatever the task's path.
- Once approved, the builders rework the same branch and PR.

**2** - Redesign in the architecture review: the task closes unmerged, and its class is designed across the code.

- Propose `agent-team-redesign-t<n>` with `team queue propose`, as its `--help` gives it: `--kind redesign`, priority 2, size M, `--from T<n>` and `--waits "the next architecture review's triage (bin/lib/architecture)"`, its body file listing the reviews' findings, each with its review file, and quoting Daniel's answer; then approve it on that answer, `team queue approve agent-team-redesign-t<n> --by coordinator --reason "Daniel's answer 2 at T<n>'s design pause"`.
- Close the PR unmerged with a comment naming the proposal: `gh pr close <url> --comment "<text>"`.
- Run `team-close T<n> --drop "Daniel's answer 2 at the design pause"`: their answer **2** is the word `--drop` needs for the PR left unmerged and the phases not built.
  When it refuses a worktree whose work has not landed, that answer is the word `--keep-worktree` needs too, so run it again with both.
- Post the outcome in the task's thread, naming the proposal.

**3**, **4** and **5** - The round goes on, as Daniel chose.

- Run the same `team-next` again, which now prints `Daniel answered design-<head8>: ...` with the round line, and send that round line.
- For **3**, add to the message "make each finding a documented limit in the code's header instead of widening the fix"; for **4**, "revert the fix that widened"; for **5**, send it as it is.
- For **3** and **5**, `team-next` has already put the next step into the round: before the first fix, the builder names the one thing the failed fixes all assumed, tests it on its own, and writes the assumption, the test and what it showed in `.scratch/task/build-notes/design-pause.md`.
  A holder gets it at the end of the message the line prints, and a fresh `builder-round` brief carries it as part of its step 4, so send both as printed and add nothing of your own.
  When the line says `team-next` could not read Daniel's answer as one number, it ends with the step too: settle the number as step 1 says, and send the step to the builder only for **3** or **5**.
- When the round's PR comes back, the rereview's `--since <file>` names Daniel's choice, so the reviewer judges the round by it.
  For **1**, **3** and **5** `team-brief`'s derived since also tells the reviewer to read the assumption and its test first, in that note (after a redesign, in the plan's `## What the failed fixes assumed` section), and to report a missing or untested one as `blocking`.
