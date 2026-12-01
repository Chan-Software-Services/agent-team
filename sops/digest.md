# SOP: the posted digest

The posted digest is what waits on Daniel and the team's news, posted in `#assistant` at fixed times of Daniel's day by `team-digest`, whose `--help` has its exact rules.
It is not the assistant's SessionStart digest (`bin/hooks/assistant-digest`).
`team-digest draft` prints it as a post now would read, writing and posting nothing; `team-digest run`, which posts it, is not built yet, so nothing posts it yet.

## The schedule

- The schedule is one records file in the team home, `assistant/digest.json`: `{"zone": "Asia/Taipei", "times": ["06:00", "12:00", "18:00"]}`.
- With no such file the digest is off, and `team-digest next` says "the digest is off: no <team home>/assistant/digest.json".
- The zone is an IANA name, never an offset, an abbreviation or the machine's zone: its file `/usr/share/zoneinfo/<zone>` must exist, and the name holds only letters, digits, `_`, `-`, `+` and `/`.
- The times are one to six distinct wall times of that zone, `HH:MM` from 00:00 to 23:59, in any order.
- A file that breaks a rule is one line, "team-digest: assistant/digest.json: <field>: <why>", and exit 1.
- Each slot's instant is its wall time in the zone, converted by GNU `date` under `TZ=<zone>`, so the machine's own `TZ` or `/etc/timezone` changes nothing.
- A slot's label follows its place in the day: the first time "overnight progress", the last "before the night", any between "check-in", and a lone time "check-in".
- A wall time a clock change skips takes the offset before the change, and one it repeats takes the first; `next` says either in the slot's line.

## Changing the schedule

1. Daniel tells the assistant the zone or the times they want, in `#assistant`.
2. The assistant edits `assistant/digest.json` on their word; the team home's checkpoint commits it.
3. The assistant runs `team-digest next` and shows Daniel the lines, each slot in the zone and in UTC, such as `2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)`, so they can check the times read as they meant.

To turn the digest off, remove the file the same way.

## The sections and their sources

`team-digest draft [--slot <HH:MM>]` prints the digest, each section after a blank line, in this order, each left out when empty but the head and the waiting list.
The period is since the latest `posted` line of `assistant/digests.jsonl` in the team home, else the last 24 hours.

| Section | Source | What it shows |
| - | - | - |
| The head | the schedule and the clock | `**Digest: <label>**, <weekday date HH:MM> <zone>`, with ` (late: due <HH:MM>)` and now's time when now is more than 15 minutes past the slot |
| Waiting on you | `team-inbox --lines` | the list's lines as `--post` shows them, numbered as `waiting.md` numbers them; each item's "unblocks <n>" only at the "before the night" slot and only when over 0; then the foot naming where a numbered answer counts, when anything waits, or "Nothing waits on you." |
| Merged | the ledger's `merged` events in the period | `<task> <title>: <PR link>`, at most 15, then "and <n> more" |
| Opened and queued | the ledger's `opened` events in the period, then `team-queue list --json` while `tasks/queued/` exists | `<task> <title> (<path>)`, at most 15, then the ready count and the top ready item |
| Stuck | `team-sweep --json` and the ledger | each finding standing now, at most 10, then each open task stowed, waiting to resume |
| Production | `team-uptime status --json` | its Production line, as it words it |
| Usage and warnings | `team-quota status --json` | the week's use left and its reset, in the digest's zone, with the reading's age when it is stale |
| Topics | the ledger, `claude agents --json` and one `GET channels/<thread>` per open topic | `<task> <title> <#thread>`, its session live, stowed or none, and how long since the thread's last message, or "last message unknown" |

A source that fails is one line in its section, "-# <section> unread: <its last line on stderr>", and the rest of the digest still prints.
`team-digest draft --slot <HH:MM>` reads as that time of today's post would on time, so Daniel or the assistant can see what a slot would say.
