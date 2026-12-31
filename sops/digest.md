# SOP: the posted digest

The posted digest is what waits on Daniel and the team's news, posted in `#assistant` at fixed times of Daniel's day by `team-digest`, whose `--help` has its exact rules.
It is not the assistant's SessionStart digest (`bin/hooks/assistant-digest`).
`team-digest draft` prints it as a post now would read, writing and posting nothing.
The heartbeat's `digest` step runs `team-digest run` on the lease holder every run, which posts each slot's digest once ("The post" below).

## The schedule

- The schedule is one records file in the team home, `assistant/digest.json`: `{"times": ["06:00", "12:00", "18:00"]}`.
- With no such file the digest is off, and `team-digest next` says "the digest is off: no <team home>/assistant/digest.json".
- The zone is Daniel's zone, read through `team zone`, never the machine's own; `sops/zone.md` has its rules and where Daniel changes it, and a `zone` key left in `assistant/digest.json` is read only while no `zone.json` exists.
- The times are one to six distinct wall times of that zone, `HH:MM` from 00:00 to 23:59, in any order.
- A file that breaks a rule is one line, "team-digest: assistant/digest.json: <field>: <why>", and exit 1.
- When Daniel's zone cannot be read, the digest refuses with one line naming `team zone`'s failure (for a bad zone name in `zone.json`, "team-digest: team zone: zone.json: zone: <why>") and exit 1, and never runs on UTC (`sops/zone.md`).
- Each slot's instant is its wall time in the zone, converted by GNU `date` under `TZ=<zone>`, so the machine's own `TZ` or `/etc/timezone` changes nothing.
- A slot's label follows its place in the day: the first time "overnight progress", the last "before the night", any between "check-in", and a lone time "check-in".
- A wall time a clock change skips takes the offset before the change, and one it repeats takes the first; `next` says either in the slot's line.

## Changing the schedule

1. Daniel tells the assistant the times they want, in `#assistant`; a new zone is a change of Daniel's zone, which `sops/zone.md` says how to make.
2. The assistant edits the times in `assistant/digest.json` on their word; the team home's checkpoint commits it.
3. The assistant runs `team-digest next` and shows Daniel the lines, each slot in the zone and in UTC, such as `2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)`, so they can check the times read as they meant.

To turn the digest off, remove the file the same way.

## The sections and their sources

`team-digest draft [--slot <HH:MM>]` prints the digest, each section after a blank line, in this order, each left out when empty but the head and the waiting list.
The period is since the latest `posted` line of `assistant/digests.jsonl` in the team home, else the last 24 hours.

| Section | Source | What it shows |
| - | - | - |
| The head | the schedule and the clock | `**Digest: <label>**, <weekday date HH:MM> <zone>`, with ` (late: due <HH:MM>)` and now's time when now is more than 15 minutes past the slot |
| Waiting on you | `team inbox --lines` | the list's lines as `--post` shows them, numbered as `waiting.md` numbers them; each item's "unblocks <n>" only at the "before the night" slot and only when over 0; then the foot naming where a numbered answer counts, when anything waits, or "Nothing waits on you." |
| Merged | the ledger's `merged` events in the period | `<task> <title>: <PR link>`, at most 15, then "and <n> more" |
| Rulings | the ledger's `ruling` events in the period, of any task | `<task> <title>: <level>: <what>; why: <why>; if wrong: <cost>` for each one not trivial, the major ones first, then the minor, each oldest first, at most 10, then "and <n> more"; then "<n> trivial, not listed" when there are trivial ones |
| Opened and queued | the ledger's `opened` events in the period, then `team queue list --json` while the ledger holds a proposal | `<task> <title> (<path>)`, at most 15, then the ready count and the top ready item |
| Stuck | `team-sweep --json` and the ledger | each finding standing now, at most 10, then each open task stowed, waiting to resume |
| Refused calls | the ledger's `denied` events in the period, of any task, each a refused call, whether or not the worker got past it | one line for each guard that refused: `<guard>: <count>, in <tasks>; such as: <why>`, at most three tasks then "and <n> more", the why of the newest cut to 160 characters; the guard with most first, none left out; a refusal whose text names no guard the script knows counts as auto mode's when the hook logged it with no report, else under "no reason given"; a denial the hook logged and the worker also reported as `allowed-way` counts twice |
| Production | `team uptime --json` | its Production line, as it words it |
| Usage and warnings | `team-quota status --json`, `team notice list --digest --json`, the janitor's report of the day and `level.jsonl` | the week's use left and its reset, in the digest's zone, with the reading's age when it is stale, or, when the last day's rate would reach `quota_reserve` before the reset, about when launches would stop; each open notice of the usage window, the GitHub API budget and `/tmp`, oldest first; each alert of this machine's Docker report of the day at now; and each resource level change of the period |
| Topics | the ledger, `claude agents --json` and one `GET channels/<thread>` per open topic | `<task> <title> <#thread>`, its session live, stowed or none, and how long since the thread's last message, or "last message unknown" |

A source that fails is one line in its section, "-# <section> unread: <its last line on stderr>" (a topic's session or last message reads "unknown" instead), and the rest of the digest still prints.
`team-digest draft --slot <HH:MM>` reads as that time of today's post would on time, so Daniel or the assistant can see what a slot would say.

## What stopped pinging

These used to post in `#coordinator` and now reach Daniel only through the digest, so a ping there means something needs them:

- The usage-window notices (the heartbeat's `quota` step), the GitHub API budget notices (`github`) and the `/tmp` notice (`team-janitor tmp`): still opened, kept and closed by `teamd` as ledger events, a lower threshold's closing once a higher one of its window is wanted, a usage-window notice closing too once its usage falls under its threshold before the reset, never posted, and listed under "Usage and warnings" while they stand.
- The Docker janitor's alerts: kept in the day's report, `~/.local/state/agent-team/janitor/<local date>.md`, and listed under "Usage and warnings" (`sops/docker.md`).
- The resource level's automatic changes: kept in `level.jsonl` and the heartbeat log, and listed under "Usage and warnings" (`sops/resources.md`); the acknowledgement of Daniel's own level word is posted as before.
- The merged news: `team-merge` posts in the task's thread alone, and the digest lists the merge under "Merged".

A worker's `allowed-way` report no longer interrupts the coordinator's session: `teamd` logs it `denied` and sends the coordinator nothing, the digest counts it under "Refused calls", and the status report's denials line still counts it for 24 hours while its task is open.

What still pings in `#coordinator`: asks, plans, interviews, a worker stuck on Daniel, production down, the heartbeat's health alerts, and GitHub offline or refusing the login.

## The post

`team-digest run` is the heartbeat's `digest` step, on the lease holder after the `threads` step, stopped after 120 s and killed 10 s later.
It is never run off the lease, fenced or offline, and a worker or the assistant running it is refused, as is a machine that is fenced or lost the lease, before it writes anything.
Each run, in order:

1. It takes `~/.local/state/agent-team/digest.lock` with no wait, and stops at once, quiet, when another run holds it.
2. With no `assistant/digest.json` it does nothing; a bad one fails one run an hour, saying why, and the runs between pass quietly, so it never raises the `step-digest` alert; it is said at once when it breaks again after a good run.
3. It reads the slots of the last 24 hours against `assistant/digests.jsonl` in the team home, where a slot is its UTC instant, such as `2026-11-24T22:00:00Z`.
   A slot with a `posted` or `skipped` line is done.
4. The due slot is the latest open slot at most 3 hours past whose instant is not before the latest `posted` line's `at`.
5. Every other open slot with no line at all gets a `skipped` line and one log line: "missed by over 3 h" when more than 3 hours past, "covered by the digest posted <at>" when a digest went after it, else "a later slot came due".
6. When the due slot has a `posting` line with no `posted` after it, a run stopped mid-post: it reads `#assistant`'s latest 50 messages, and the bot's message whose first line is that posting's `head` is the post, recorded as `posted` with nothing posted again.
   When Discord cannot be read the step fails and posts nothing, so the next run looks again.
7. Otherwise it appends a `posting` line and pushes `assistant/digests.jsonl` to the team home's origin, then posts the digest as `team-digest draft` would show it, late when more than 15 minutes past, through `team inbox --post --assistant`.
   `teamd` posts it in `#assistant` and records the numbers the post showed (`inbox-posted`), so an answer by number in `#coordinator` still finds its item.
8. On success it appends a `posted` line with the message ids, pushes the file again, and logs "posted the <label> digest due <date> <HH:MM> <zone>: <link>".
   When Discord refuses the post, the step fails (exit 75 on a 429, else 1) and the `posting` line stays for the next run.
   A push that fails is one stderr line, printed at the run's end and after any refusal of the post, so the step logs the refusal as its failure and a run that posted logs no push line; it fails nothing, and the next checkpoint pushes the line.
   Step 6's `posted` line is pushed the same way.

So a slot posts at most once across crashes and a lease handoff, and across a steal once its `posting` line reached origin, since a holder that steals the lease then finds it there and looks on Discord:

- Missed: a slot more than 3 hours past is skipped, never posted, so a machine that was off all night posts one late digest, never three.
- Duplicate: a slot with a `posted` line, or covered by a later `posted` line, is never posted, so a change of Daniel's zone posts no twin of a slot it moves.
- A late digest's head says so: `... 08:59 Asia/Taipei (late: due 06:00)`.

The step's log lines are in `~/.local/state/agent-team/heartbeat.log` as `digest: ...`, and 12 failed runs in a row are the `step-digest` alert.
