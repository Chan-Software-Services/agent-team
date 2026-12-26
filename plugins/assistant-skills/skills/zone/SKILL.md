---
name: zone
description: Daniel's time zone, the one every time shown to them is in, and the zone each machine is meant to be in. Use when Daniel says they moved or travel, or asks to see or change their zone.
---

# Zone

Daniel's zone is the one time zone every time shown to Daniel is in, kept by `team zone` in the team home.
Its rules are `roles/assistant.md`'s, and it copies no line of them: "Discord" for where to answer, and "Machine changes" for a change to a machine's own clock, which this skill never makes.

1. **Name.** To only see the zone, go to step 3.
   Turn the place Daniel names into an IANA name, as `Europe/Lisbon` for Lisbon, and say it back to them.
   An offset such as `+01:00`, or a city's name that is not itself an IANA name, such as `Taipei`, is refused.
   When the place has more than one zone, ask which.
2. **Set.** Run `team zone set <zone> --from <their message id>`.
   For the zone a machine is meant to be in, run `team zone set <zone> --machine <name> --from <their message id>` instead, which leaves Daniel's zone as it is.
   `<name>` is the machine's team name, such as `laptop`: the first line of its `~/.config/agent-team/machine`.
   A refusal says why: tell Daniel, and change nothing by another way.
   After exit 75, run the same command with the same message id.
3. **Tell.** Run `team zone` and `team-digest next`, and tell Daniel their lines: the time now, the day and the digest's next slots, leaving out each line's UTC time.
   A time you tell Daniel is in Daniel's zone, from `team zone --json`'s `now` and `offset`, never the machine's clock or UTC.
