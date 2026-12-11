---
name: architecture-review
description: Run agent-team's weekly architecture review from opening to close. Use when team-sweep reports architecture-due, or bin/lib/architecture status says a review is due.
---

# Run an architecture review

An architecture review is a small task of path `architecture`: a planner reads the digest of the design's evidence since the last review and writes a report of design candidates, and Daniel picks which to grill.
It also triages the review notes waiting on it (their `waits:` names the architecture review's triage) and the redesign items a design pause queued.
The review itself changes no code; a candidate Daniel picks becomes its own work through a topic and a feature task.

1. **Open.** Run `~/agent-team/bin/lib/architecture status`, and go on only when it says the review is due.
   Run `team-open agent-team architecture research architecture-<YYYY-MM-DD> "Architecture review <YYYY-MM-DD>"`, fill the plan's goal ("design candidates from the digest since <since>, per the architecture brief", <since> the opening of the last review `status` names, or the ledger's start when none ran), and post its outline in the thread as for any task.
   Exit 75 naming no room means the level has no room for a builder: tell Daniel in `#coordinator` once, with its reason, and open the review once there is room; exit 75 naming the pool's lock means another open held it 10 minutes, and exit 75 saying it cannot tell yet whether a task fits means another admission held `capacity.lock` 2 minutes: for either, run it again.
2. **Brief and launch.** Run `team-brief T<n> architecture`, then `team-worker T<n> planner <worktree> -- "Read your brief at <path>"`, the path being what `team-brief` printed.
3. **Relay.** On the planner's `done` report, run `team-next T<n> --report <id>`, which logs the planner's done with its report and has no hand-off, then read the report and look at `report.png` beside it.
   Write the question to a file (`mktemp`): a first line asking Daniel to pick a candidate by number to grill, or none, and to give the reason for one they reject for good.
   Then one line of the four numbers against their baselines, from the report's "The numbers".
   Then one line per candidate, `**<n>** - <title>, <strength>`, the numbers bold and never a Markdown ordered list, which Discord renumbers.
   Then one line of the notes triage's counts: notes to patch, design notes, dropped notes, and redesign items.
   Put it with `team ask T<n> architecture --file <file> --attach <report.png>`, with no `--attach` when there is no PNG, which posts it in the review's thread, pings Daniel in `#coordinator` and logs the ask and its wait.
4. **Answer.** Take each message of Daniel's on it with `team answer T<n> architecture <message id>`, which checks the message is theirs, logs it as the answer, clears the wait and prints its text.
   A topic is the assistant's, opened on Daniel's word in `#assistant`, so you open none: for each candidate Daniel picks, write a body file with the candidate's card from `report.md` (title, files, problem, solution, benefits, strength, inputs, any ADR it contradicts), the report's path, the slug `architecture-<slug>`, the title, and a last line asking the assistant to answer `H<n>` only once the topic's report is filed, naming the path it is filed at, and hand it on with `team-assistant send spike --file <body> --task T<n>`, then send `COORDINATOR H<n> spike` to `assistant` and tell Daniel in a line to go to `#assistant`.
   There the assistant asks Daniel and, on their yes, runs `team-topic open --daniel <their message id> --channel <its channel> --about <file> --project agent-team architecture-<slug> "<candidate title>"`, as `sops/topic-sessions.md` says.
   On its `ASSISTANT ANSWER H<n>`, whose answer names the topic's filed report, open the candidate's work with `team-open agent-team feature feat <slug> <title>`, whose plan points at that report and asks the spec to carry, in its `## Design` section, the ADR the grilling decided.
   For a candidate Daniel rejects with a lasting reason, propose `agent-team-adr-<slug>` with `team queue propose`, as its `--help` gives it, priority 3, size S, `--from T<n>`, and approve it on their answer with `team queue approve <id> --by coordinator --reason <text>`, its body file the candidate's card and Daniel's reason, asking for an ADR in the format of `docs/adr/README.md` that keeps the current design, the candidate under `## Considered and rejected`, its source `T<n>`.
   A rejection with no lasting reason needs nothing more: the `answered` event and the archived report keep the next review, which reads them, from proposing it again unchanged.
   A new cadence in their answer (a number of hours, or stop) is logged on the same task: `team-log T<n> architecture-schedule every_hours=<hours, 0 to stop> message=<id>`.
5. **Act.** Act on the report's notes triage, making each change to records in place, never committing them by hand: the heartbeat's checkpoint commits them on `dev`, or `team-checkpoint --force` at once.
   When any note is to patch, propose the batch `agent-team-review-notes-<YYYY-MM-DD>`, the review's date, with `team queue propose`, as its `--help` gives it, and approve it with `--by coordinator`: project `agent-team`, priority 3, size S for up to 10 notes to patch and M above, `--from` every task whose notes it patches, `--takes` every proposal it triages that has a note to patch, and its body file listing each note to patch by proposal and number (`- <proposal>, note <n> (<scope>): <first line>`), the proposals it takes holding each note's whole block.
   Approve each proposal it takes, `--by coordinator`, since the triage was its wait, so the next digest does not triage it again.
   Drop each proposal whose notes are all design notes or dropped, `team queue drop <id> --reason <text>`: its design notes live on in the report's candidates, which the archive keeps.
   Each redesign proposal (`agent-team-redesign-t<n>`) whose candidate Daniel picked is taken by the task that candidate became, `team queue take T<new> <id>`, once it is open; drop one whose candidate Daniel did not pick, or that the report folded into no candidate.
6. **Close.** Once Daniel's answer is taken and the triage acted on, run `team-close T<n>`: it archives the report to `tasks/T<n>/scratch/report.md`, where the next review's digest names it.
   A picked candidate's topic, its feature task and the take of its redesign items come later, as the assistant answers, and need the review no longer open.
   Post the outcome in the thread: the candidates Daniel picked and their topics, any ADR item, and the batch item with the counts it patches.
