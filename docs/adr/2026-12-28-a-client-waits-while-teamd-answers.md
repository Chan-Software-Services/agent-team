---
layer: implementation
kind: adr
describes: [crates/team-api/src/wait.rs, crates/team-api/src/client.rs, crates/teamd/src/posts.rs]
verified: 2026-12-28
sources: [T1149 d1]
status: accepted
---

# A client waits while teamd answers, not for a sum of the engine's steps

Each verb's wait was the sum of the steps its handler could take, kept by hand in the client.
A step added to a handler made the sum wrong, and the caller was told "no answer" while the act went on.

While it waits, the client asks `teamd` at a steady pace whether it answers, by `hello`, whose handler needs neither the writer nor a lock.
It waits on while `teamd` answers, and gives up after several missed checks in a row, or at one long limit that holds for every verb.
A caller that names its own wait keeps it: an append and a worker's report.

## Consequences

- A handler may gain or lengthen a step with no change to the client.
- A step that hangs while the rest of `teamd` answers holds its caller until the long limit.
- The long limit, 3600 seconds, covers one whole lease call ahead of the caller's own, not two, and an opening given up at it tells its caller at 3635 seconds.
- `hello` must stay free of the writer, of locks and of slow reads, or the check says less than it seems to.
- Missed checks do not prove that `teamd` stood still, so an effect that must not happen after its caller was told rests on more: `teamd` looks at the caller once the effect's deadline is fixed, and the client, its connection closed, waits that deadline out before it tells.

## Considered and rejected

- One flat long wait for every verb: a frozen `teamd` would be told only at its end.
- A budget written beside each step and summed by the code: it catches a changed length, never an added step.
