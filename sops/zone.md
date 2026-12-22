# SOP: Daniel's zone

Daniel's zone is one time zone, in the team home's `zone.json`, that every time shown to Daniel reads (H372).
A machine's own zone (what `date` prints on it) is another thing: it is wherever the machine sits, and the two may differ.
`team zone --help` is the exact reference for reading it, and `team zone set --help` for changing it.
This file says what follows Daniel's zone and what stays on the machine's, the rule for a new time, and how the zone changes.

## The file

- `zone.json` in the team home is `{"zone": "<IANA name>", "machines": {"<machine>": "<IANA name>"}}`.
  `zone` is Daniel's zone.
  `machines` names the zone each machine is meant to be set to, which the doctor's `zone` line checks.
  A zone's name is written in the zone database's own spelling, as `Asia/Taipei`: the same name in another case is refused.
- With no `zone.json`, the zone is the `zone` of `assistant/digest.json` (the bridge, source `assistant/digest.json`), else UTC (source `default`).
- A `zone.json` that breaks a rule is refused: `team zone` exits 1 with one line, `team zone: <file>: <field>: <why>`.

## Reading it

- A script formats a Daniel-facing time with `TZ=$(daniel_zone)` on its `date` or `jq` call (`strflocaltime` reads `TZ`), never with `%(...)T`, which keeps the zone the shell started in.
  `daniel_zone [<seconds>]` (`bin/lib/team.sh`) runs `team zone --name` once per process and keeps the name in `DANIEL_ZONE`.
  `$(daniel_zone)` is a subshell, so a script that wants the answer kept, or `DANIEL_ZONE_FALLBACK`, calls `daniel_zone >/dev/null` once itself first.
- When the zone cannot be read (no `team` binary, a `zone.json` that breaks a rule, an old `team` with no `zone` command), `daniel_zone` gives `UTC` and sets `DANIEL_ZONE_FALLBACK`, and the caller's clock text ends in ` UTC`, never a wrong unlabelled time.
  With no file at all it gives UTC and sets no fallback: nothing is wrong.
- With `<seconds>` (the Claude Code status line calls `daniel_zone 1`) it never builds a missing or stale binary, waits at most that long for the build lock, and bounds the call to 2 seconds, so it gives `UTC` with the fallback set when there is no current binary or no answer in time.
- The digest and the nightly window need the true zone, so they refuse, naming `team zone`'s failure, instead of using the fallback.
  That is also what an old binary does, which cannot happen through the checkout's own path: a follow builds the new binaries before it moves the checkout, and `bin/team` builds a stale `team` before it runs it.
- Rust formats a Daniel-facing time through `team_clock::zone`, read at each text it makes and never kept across texts, so a change reaches `teamd`'s next post with no restart.
  A clock text is the instant's wall time in the zone at that instant, so a daylight-saving change is right.
- A Daniel-facing time names no zone (T870 Q6); `team zone`'s own output and the digest's head name it.

## What follows Daniel's zone

A Daniel-facing time is one a script or `teamd` prints, posts or returns for Daniel or a session to read.
Each row was on the machine's zone before H372; the ticket is the one of T870 that moves it.

| # | Where | What Daniel reads | Ticket |
|---|---|---|---|
| 1 | `bin/team-janitor`, jq `localtime` on OOM events | the janitor report's Alerts, then the digest's "- Docker:" line | 04 |
| 2 | `bin/lib/github-api.sh`, `gh_limit_text` | "until HH:MM" in `team-ci-wait`'s and `team-ci-run`'s stderr and `gh_refused`'s reasons in `team-merge` and `team-land` | 04 |
| 3 | `bin/lib/health.jq`, `health_clock` | `team-timers`' alert posts in `#coordinator` | 04 |
| 4 | `bin/lib/capacity.jq`, `capacity_time`, through `team-capacity status` | `team-capacity status`'s first line | 05 |
| 5 | `bin/lib/capacity.jq`, through `team-level status` | `team-level status`'s "(the reading at HH:MM)" | 05 |
| 6 | `bin/lib/capacity.jq`, through `team-level status` | `team-level status`'s "last change ... at" | 05 |
| 7 | `bin/team-quota`, `clock` | the Claude Code status line's "resets ddd HH:MM" | 05 |
| 8 | `bin/team-quota`, `reset_text` | `team-quota status`, `capacity.jq`, `team-tokens`, the quota notice and so the digest | 05 |
| 9 | `bin/team-timers`, `clock()` | the outage and back posts in `#coordinator` | 04 |
| 10 | `bin/team-timers`, the GitHub notice | "it resets at HH:MM", in the digest | 04 |
| 11 | `bin/lib/team.sh`, `ledger_push` | "since HH:MM" on a script's stderr | 04 |
| 12 | `bin/lib/team.sh`, `offline_hold` | "since HH:MM" in `team-thread`, `team-ci-wait`, `team-ci-run`, `team-land` and `hooks/assistant-digest` | 04 |
| 13 | `bin/team-stack`, `%(%F %T %z)T` | the heavy lock's holder line | 05 |
| 14 | `bin/team-heavy`, `%(%F %T %z)T` | `team-heavy status`, its waits and prod-mongo's busy text | 05 |
| 15 | `bin/team-open`, `date +%F` | `plan.md`'s date line | 05 |
| 16 | `bin/team-handoff` | "Released at HH:MM from <machine>" | 05 |
| 17 | `crates/team-model/src/lease.rs`, `OfflineHold` | the offline hold's refusal, "since HH:MM" | 06 |
| 18 | `crates/team-cli/src/guard.rs`, `records()` (`zone::shown`) | the same refusal through `team guard` | 06 |
| 19 | `crates/team-cli/src/uptime.rs` | `team uptime`'s "since/checked HH:MM" | 06 |
| 20 | `crates/teamd/src/uptime.rs`, `down_text` | "Production down ... since HH:MM" in `#coordinator` | 06 |
| 21 | `crates/teamd/src/uptime.rs`, `still_text` | the still-down reminder post | 06 |
| 22 | `crates/teamd/src/uptime.rs`, `back_text` | the back post | 06 |
| 23 | `crates/teamd/src/uptime.rs`, `status_line` | `team uptime --json`'s `.line`, the digest and `team-snapshot` | 06 |
| 24 | `crates/teamd/src/notices.rs`, `local_clock` | every notice's "Resolved at HH:MM" edit and post | 06 |
| 25 | `bin/team-tickets` and `bin/lib/ticket_graph.py` | the ticket graph's "As of" line, on `tickets.png`, which goes to Daniel with each plan | 05 |

Also following Daniel's zone:

- `bin/team-digest` reads its zone from `daniel_zone_strict`, no longer from `assistant/digest.json`, whose schema becomes `{"times": [...]}`; a `zone` key left there is read only as the bridge while no `zone.json` exists.
  It still picks the janitor's day file by the machine's date, since the janitor writes it by the machine's date.
- The nightly suite's 01:00 to 03:59 window reads Daniel's zone (T870 Q5).
  Its night key, `nightly-suite/<date>.json`, is the date in Daniel's zone at the run's start, so a run and its record agree.
  This is the one day key that moves: a key in the machine's zone would name a night started at 01:00 in Daniel's zone by a date that can be the day before or after, so one night could take two keys or two nights one.
  Its retention cutoff counts back from the run's own night key by date arithmetic, so it follows the key with no change of its own.
- The day list (`team day`) is by Daniel's days: its day, the `Day:` head post, the roll-over at midnight and the 3-day count.
  The dates it records are dates in Daniel's zone too: a to-do's `since`, and the date ending its `day-post/`, `day-thread/` and `day-archive/` effect keys.

## What stays on the machine's zone

A time stays when no person reads it (a record or ledger field, a log line, an id, a file name or day key, an argument another command parses), or when only a session reads it and it names its zone (an instant ending `Z`, a text ending `UTC`), or when it is a scheduling or bucketing decision on its own day.
A clock or date text Daniel reads moves, whatever zone it names today.

- Records, logs and keys:
  - `bin/team-log`'s `ts`, the hooks' `todate` (`denial-log`, `ops-log`, `session-digest`'s argument), `bin/lib/launch.sh`'s event `ts`;
  - `bin/lib/ledger.jq`'s retro `next` and window `until`, `bin/team-tokens`' per-day usage files and their `Z` stamps, `bin/team-stack`'s `sweep.log` lines;
  - `bin/team-timers`' GitHub notice key's reset (a key; its text is row 10), `bin/team-digest`'s skip reason "covered by the digest posted <Z>", and every JS `toISOString()`.
- Read by sessions, and naming their zone:
  - the "was sent at <Z>" refusals of `bin/team-log`, `team-open`, `team-worker`, `team-ui` and `claude-assistant-read`, `bin/lib/compact-hold.sh`'s `compact_hold_clock`, `bin/lib/disk.sh`'s "unused since <Z>";
  - `bin/lib/ledger.jq`'s twin findings' "started <Z>" for `team-sweep`, `bin/team-tokens`' report stamps, `crates/team-cli/src/uptake.rs`'s `time` (which parses `--since` and `--until` input).
- No clock text, or a decision:
  - `bin/team-secrets`' `expires` check, `bin/lib/doctor.d/210-clock.sh` (a skew in seconds), `bin/team-current`'s `added <Z>` and its `today`;
  - `crates/fetch-sites/src/yt_dlp.rs`'s `published`, `crates/team-cli/src/fetch/log.rs`'s ISO week buckets, `crates/team-clock/src/schedule.rs` (which already takes a named zone).
- Only the team's code reads these, so they keep the machine's zone: the janitor's, disk's and tmp's day files and their "today", the janitor's once-a-day step, the stacks' log directories, `team-resume`'s and `team-secrets`' stamps, and every log line.
- `team-level tick`'s own line, "Resources: auto lowered the team to minor (30%) at 14:05: ...", stays on the machine's zone: the heartbeat logs it and posts it nowhere, and the digest makes its own text from the record in Daniel's zone.

A session that compares a time the code shows (now in Daniel's zone) with its own `date` or a log line (the machine's zone) converts with `team zone --json`'s `offset`, a signed `+HH:MM` text.

## Times a session writes

No code makes these, so no code moves them, and each role prompt is held at its byte cap, so the rule lives here for a role change to cite later:

- A time the coordinator tells Daniel (in an ask, a post or a thread) is in Daniel's zone.
- A time the assistant tells Daniel in a reply is in Daniel's zone, from `team zone --json`'s `now` and `offset`.
- The assistant's session is not launched with `TZ` set to Daniel's zone: every script it runs would inherit it and move the uses above that stay on the machine's zone (the janitor's day files, `team-digest`'s pick of them).

## The rule for a new time

- A time Daniel or a session reads as a clock or a date is made through `daniel_zone` in Bash (`TZ=$(daniel_zone)`) or `team_clock::zone` in Rust, and names no zone.
- A file name, a day key, a log line or a record keeps the machine's zone or UTC as it is today; add the use to the lists above in the same change as its code.
- Never make a Daniel-facing time with `%(...)T`, `date` or `localtime` on the machine's zone alone.

## How the zone changes

- Daniel's word is the only authority: their message in Discord, which the assistant passes with `--from`, or their own command line; the assistant runs `team zone set <zone> --from <the message's id>` on it, and `teamd` reads the message back (Daniel's own, unedited, in `#assistant` or a thread under it, at most 24 hours old), validates the zone and writes `zone.json` atomically, keeping `machines` and dropping the digest's `zone`; the command commits and pushes it to the team home and prints `Daniel's zone: <old> -> <new>; now <ddd HH:MM> <new>`.
- `team zone set <zone> --machine <name>` sets the zone a machine is meant to have and leaves Daniel's zone and the digest as they are; with no `zone.json` yet it writes nothing and exits 1.
- Daniel at their own command line needs no `--from`; a work session, the coordinator and any other session are refused.
- A change logs no ledger event: the file's git history is its record.
- Only the holder of the lease sets the zone; another machine reads its own clone's `zone.json`, which lags until it pulls.

## The doctor's line

`team-doctor`'s `zone` line (`bin/lib/doctor.d/216-zone.sh`, built by ticket 07) checks this machine's zone against `team zone --json` and changes nothing; Daniel runs the fix.

- FAIL when `zone.json` breaks a rule, naming `team zone`'s line.
  A bad `zone` is mended by `team zone set <zone>`, and any other fault is fixed by hand.
- WARN when the zone is still read from `assistant/digest.json` (fix `team zone set <that zone>`), when it is not set at all (every time shows UTC), when `machines` names no zone for this machine, or when this machine's zone differs from its intended one.
- PASS: `this machine's zone is <zone>, as intended; Daniel's zone is <zone>`.
