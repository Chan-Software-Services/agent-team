---
layer: implementation
kind: adr
describes: [crates/team-model/src/preference.rs, bin/team-brief]
verified: 2026-12-25
sources: [T1043 Q5, T1043 Q6]
status: accepted
---

# Daniel's preferences are one record in the team home, and an entry goes in or changes only on their yes

Daniel's standing choices were spread over agents' notes, among working lessons, where no judge and few workers read them.
They are now one record in the private team home, a section per topic, each entry marked with the projects it covers.
An agent proposes an entry with the words of Daniel's it rests on, or says it has none, and `teamd` enters it on their answer, read back from the door.
The ledger holds each entry, and the file is written from it.
The planner, builder, reviewer and rereview briefs that hold a `{{> preferences}}` line carry the entries of their project, since a record nobody is shown is not followed.

## Considered and rejected

- Daniel's own instruction file: every session on that machine would load it, the team's or not, and no other machine would.
- A file in each project's repository: the same preference would stand in several places, and this repository is public.
- Entries the coordinator writes and Daniel strikes: a wrong entry would steer decisions until someone noticed it.
