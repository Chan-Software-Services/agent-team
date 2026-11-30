# SOP: the posted digest

The posted digest is what waits on Daniel and the team's news, posted in `#assistant` at fixed times of Daniel's day by `team-digest`, whose `--help` has its exact rules.
It is not the assistant's SessionStart digest (`bin/hooks/assistant-digest`).
`team-digest draft` and `run` are not built yet, so nothing posts it yet.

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
