---
layer: implementation
kind: adr
describes: [crates/team-core/src/door.rs, crates/door-discord/, crates/team-model/src/verify.rs]
verified: 2026-12-07
sources: [T738 door-jobs]
status: accepted
---

# `teamd` never calls a door: a door takes its jobs from the event stream, and a word counts only as the door read it back

A door is a separate process with its own token, a client of the API, and `teamd` is a service that holds no state of its own.
If `teamd` called a door, it would need the door's address and a second channel, and a door that is down would block `teamd`'s writer.
Words were read back by eight bash scripts, each with the bot token and its own idea of the checks.

So `teamd` queues a door job (read a word's source, post, edit, retract, open or archive a conversation) and sends it on that door's event stream, and the door answers it on its own route; a job no door takes in time answers its caller unavailable.
A word counts only as the door read it: the caller names a reference, the door reads the source and says what it found, whether its author is Daniel by the door's own record of who Daniel is, and the verifier in `team-model` decides by the word's validity rule.

## Consequences

- No bash script reads a word back or posts with the bot token once step 4 lands; `team word read` and `team post` are the ways.
- The door decides who Daniel is on its own platform, so the core names no door's ids.
- A door that is down holds every ask, post and word, never loosening a check.

## Considered and rejected

- The caller passing the word's text: a copy is not a source, and P4 needs the source read.
- `teamd` calling the door's API: a second channel and a writer blocked by a door.
