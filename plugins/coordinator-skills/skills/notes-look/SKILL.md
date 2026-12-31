---
name: notes-look
description: Run a project's weekly notes look, which sorts its waiting review notes by cause, from opening to close. Use when team-sweep reports notes-look-due, or when Daniel asks for a notes look or to bring a dropped note back.
---

# Run a notes look

A notes look is a task of path `notes-look`, in a project whose registry entry sets `notes_look`: a planner reads every review note that waits, drops those not worth fixing within Daniel's limits, and sorts the rest by cause.
You apply what it wrote, and tell Daniel.

1. **Open.** Run `team findings look <project>`.
   Go on when it says a look is due, or when Daniel asked for one and notes wait.
   When it says one is open, open no second.
   Run `team-open <project> notes-look research notes-look-<YYYY-MM-DD> "Notes look <YYYY-MM-DD>"`, and fill the plan's goal ("every waiting review note read, and sorted into causes or dropped within Daniel's limits, per the notes-look brief") and its why, with the figures before, the lines of `team findings numbers conventioner --since 2026-12-15T00:00:00Z --until 2026-12-26T18:00:00Z`, and for a project that got its look later those of the 12 days before its key was set.
   Post its outline in the thread as for any task.
   Exit 75 is as for any open: tell Daniel once when there is no room or the week is at its reserve, and run it again once there is room, or at once for a lock.
2. **Brief and launch.** Run `team-brief T<n> notes-look`, then `team-worker T<n> planner <worktree> -- "Read your brief at <path>"`, the path being what `team-brief` printed.
3. **Check.** On the planner's `done` report, run `team-next T<n> --report <id>`, then read the report.
   Run `team findings look <project> --check <worktree>/<task_dir>/notes-look`; when it exits 1, or its counts are not the report's, send the planner back with what it printed.
   Read each `harmless` drop yourself: one that is a false statement, or that you are unsure of, goes back to the planner as a patch.
   Start `team-tokens --task T<n>` in the background: it takes a minute or more.
4. **Apply.** Run `team findings look <project> --apply <worktree>/<task_dir>/notes-look --task T<n>`, and keep what it prints.
   Run it again after any stop: it makes only what is missing.
   A `left:` line names a note that expired or got another fate meanwhile, a repeat of such a note, or a cause's proposal that was dropped or expired before its approval: propose each that still matters by hand, with `team queue propose`, and give a repeat, which is still pending, its fate there with `team findings triage <finding> patch <proposal>`.
   The causes are approved and open by themselves as room allows; a search's plan goes to Daniel before anything is fixed, but for one whose planner found the pattern not worth fixing and plans the look's own notes alone, which you may approve.
5. **Tell.** Post in the look's thread, with `team post T<n> --file <file>`: the notes read, the causes in a line each, the drops by ground with the harmless wording apart, the faults a user would hit that no reviewer had marked, and the whole figure of `team-tokens`, said as "up to the report".
   Then post there the `## Dropped` list as step 4 printed it, with a first line saying that Daniel can bring any of them back by naming it.
   Post one line in `#coordinator`, with `team post --coordinator --file <line>`: the notes read, the causes, the drops, the cost, and the thread as `<#id>`, the id its `conversation` line in the ledger holds.
6. **Fourth look.** When this is the project's fourth look, or the fourth since Daniel last answered this question, put to them, for each week since the first look, the lines of `team findings numbers <project> --since <its start> --until <its end>`, and for the whole time since it, beside those of the spans before (for conventioner 2026-12-15 to 12-19, four days, and 12-19 to 12-26, seven), compared by the day and for each 100 notes recorded, and the cost of the looks, judge by the tasks so compared, the share of the notes taken that such tasks left and the notes left for each one taken, never by the tasks that follow another or the deepest chain alone, which joining notes into causes raises, and ask whether to keep the look, change it or stop it, and whether another project gets one, with a recommendation and its consult, by the `consult` skill: `team ask T<n> notes-look --file <file>`, and `team answer T<n> notes-look <message id>` for each answer.
   Setting or clearing `notes_look` in `projects.toml` is yours, on their word.
7. **Close.** Run `team-close T<n>`: it archives the files.

**Bringing a note back.** When Daniel names a dropped note, propose it as work: `team queue propose <project>-back-<a short slug>`, its body the note's text from its review's proposal and why it was dropped, `--from` its task, and approve it with `team queue approve <id> --message <their message id>`.
