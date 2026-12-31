---
name: queue-review
description: Run agent-team's weekly queue review from reading to the answers. Use when team-sweep reports queue-review-due, or when Daniel asks for a queue review.
---

# Run a queue review

A queue review is the weekly re-check, after the allowance's weekly reset, of every waiting proposal's wait.
`team queue review` does the part a script can do: it re-checks each wait against the ledger, the calendar and the Rust core's steps table, and sorts each proposal under a hint (ready now, waits on Daniel, waits on the team, or stale), with the clocks that run out before the next review.
You confirm or move each hint by judgment, clear the waits that ended, open what is ready as room allows, drop what is stale, and end with one list of what waits on Daniel, which the assistant holds for their next walk.
The review is no task: it opens no thread and changes no code.

1. **Read.** Run `team queue review` and `team queue review --json`.
   Go on whether it says the review is due or Daniel asked.
   The text's last line counts the proposals under each hint and the clocks within 8 days.
2. **Sort.** Take each hint as a starting point, and confirm or move it by judgment, reading the body (`proposals/<hash>.md` in the team home, `<hash>` the item's `body` in `team queue list --json`) only where the facts do not settle it.
   - Ready now: clear the wait with `team queue amend <id> --waits=`.
     When a merge or a date is still awaited, move it into `--after` instead.
     Never clear a review-notes proposal's wait unless that batch is meant to open now: `team-open --queued` of one review-notes proposal takes every ready review-notes proposal of the project, so a triage's waves are cleared one wave at a time, the next only once the one before opened.
   - Stale: drop with `team queue drop <id> --reason <text>`, the reason naming the fact (`T515 closed with no merge at <ts>`).
     When the work still matters, propose it again under a new id, as `team queue drop --help` says.
   - Waits on the team: keep it.
     Move a task's merge or close, or a date, its text names into `--after` (`team queue amend <id> --after <conditions> --waits=<the rest>`), as the line's `move to --after` says.
     An unapproved fact is approved or dropped with `team memory`, as at a task's close.
   - Waits on Daniel: one line for Daniel's list, with the proposal, what it waits on, the options and a recommendation.
   - Clocks: for each proposal with pending findings that expire before the next review, one line for Daniel's list: the counts and the first expiry, with the answers "triage now", "let them expire" and "schedule the architecture review".
     The findings of a project with `notes_look` are no question for Daniel: run the `notes-look` skill when `team queue list` says that a look is due.
     An unapproved proposal near its 30 days is sorted with the rest: Daniel's when it is work, the memory review's when it is a rule, and the architecture review's when it is review notes; a rule or review notes also go on Daniel's list as a clock.

   When `projects/<project>/goals.md` exists in the team home, order that project's ready items by its goals, its guard and its limits, and change no priority, since the page never ranks one project against another.
   Read the body of each of those items to settle whether it is an urgent or security item, and give such an item, in the order, the place the queue's rank gives it among the project's ready items.
   Keep as many of the order's first ids as one current item's line holds, in place of that project's earlier item (`team-current done <its id>`), and end the id of each urgent or security item among them with `*`: `team-current add next - "<project> queue-ready: open as queue-review step 3 says, from this order: <id>, <id>*" --where projects/<project>/goals.md --review-by <the next review's day, at most 7 days off>`.
3. **Open.** While `team queue list` says there is room, run `team-open --queued <id>` for the proposal its `queue-ready` line names.
   Stop at "no room", or at `team-open`'s exit 75 for room; the rest stay ranked ready for the sweep's `queue-ready`.
   When a current item holds the order of the named item's project, choose, at this step and at the sweep's `queue-ready` alike, only among the named item and the ready items `team queue list` ranks after it with no other project's ready item between, so that no other project loses its turn to the page.
   Of those, open the first of them whose id in the current item ends with `*`, else the first of the order among them, else the named one.
   Once none of the order's ids is still ready, order what is ready by the page again, as step 2 says, and write a new item.
   That order never delays an urgent or security item: open one that the current item does not hold, judged by its body, before any item of that project that `team queue list` ranks after it.
   The hold follows the item you open, never the one named: when `team queue list` marks it `alone`, hold the project's other open tasks first.
4. **Hand off.** When at least one line waits on Daniel, write the list to a file (`mktemp`).
   - Its first line is `# Queue review <YYYY-MM-DD>`.
   - Then `Opened:`, `Made ready:` and `Dropped:` lines naming the proposals, the opened with their task numbers and the dropped with their reasons.
   - Then a `## Waits on you` section, one line for each item, `**<n>** - <id>: <question>; options: ...; recommended: ...`, the numbers bold and never a Markdown ordered list, which Discord renumbers.
   - The clocks' lines go last in the section.
   - The file ends asking the assistant to hold the list for Daniel's next walk.
   Run `team-assistant send walkthrough --file <list>`, then send `assistant` the line `COORDINATOR H<n> walkthrough`, the id the script printed.
   With nothing on Daniel, send no hand-off.
5. **Record.** Run `team queue review --done --handoff H<n>`, or `--done` alone with no hand-off.
   Post one line in `#coordinator` with `team post --coordinator --file <line>`: `Queue review: <o> opened, <r> made ready, <d> dropped, <n> wait on you at your next /walk (H<n>)`, the last part left out when none.
6. **Answers.** The walk hands each answer back as `ASSISTANT H<m> decision`, which the manual's hand-off rows already route.
   For a queue item:
   - approve with `team queue approve <id> --message <their message id>`;
   - drop with `team queue drop <id> --reason "<their word>, message <message id>"`;
   - change a wait with `team queue amend`.
   "Triage now" opens a one-pass triage research task: `team-open agent-team research research findings-triage-<YYYY-MM-DD> "<title>"`, its plan's goal naming the proposals and the first expiry.
   "Schedule the architecture review" runs the `architecture-review` skill from its step 1's `team-open`, Daniel's word standing for its due check, and logs the cadence they give on that task, as that skill's step 4 says.
   On `ASSISTANT ANSWER H<n>` for the review's hand-off, read it with `team-assistant show H<n>`; it needs nothing more.

A rerun after a crash is safe.
A second `--done` is harmless, since the latest record counts.
A second hand-off is harmless, since the walk takes every open queue-review hand-off and keeps each proposal once, the latest list's line winning.
