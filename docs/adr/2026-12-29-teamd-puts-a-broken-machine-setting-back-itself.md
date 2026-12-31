---
layer: implementation
kind: adr
describes: [crates/team-core/src/settings.rs, crates/teamd/src/settings.rs]
verified: 2026-12-29
sources: [T1156]
status: accepted
---

# `teamd` puts a broken machine setting back itself, and only to a text the ledger says was in force

A machine's settings file that breaks stops every launch on that machine, and going back to the last text that worked needed Daniel's yes each time.
Daniel gave a lasting yes to such recoveries, for a state that held before and never for a new value.

`teamd` reads the files every five minutes, keeps each valid text byte for byte under its hash, and logs which one is good.
It writes a file only when the file's text is refused by the rule its readers use, and only with bytes whose hash the ledger names as having been in force.
A valid text that is new, whoever wrote it, stays in force and is asked about, since it may be Daniel's own edit, and the question stands until they answer, the text they last settled is back or a question on a newer text replaces it.

## Consequences

- No command starts such a repair, so no session has one to misuse.
- A repair that does not hold ends in one question, after two in 24 hours.
- A new machine setting joins by a pull request.
- Only the machine that holds the lease is looked after.

## Considered and rejected

- A command the coordinator runs: a repair would wait for a session to notice, and a worker could try the command.
- A backup file beside each setting: whoever breaks one can break both, and nothing says which text was in force.
- Rewriting the file from its parsed keys: a build that does not know a new key would drop it.
- Putting a valid change back at once: it would undo Daniel's own edits.
