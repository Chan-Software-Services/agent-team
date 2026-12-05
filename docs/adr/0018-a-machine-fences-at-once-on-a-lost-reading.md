---
layer: implementation
kind: adr
describes: [crates/team-model/src/lease.rs, crates/team-core/src/lease.rs, crates/teamd/src/watch.rs, crates/teamd/src/lease.rs]
verified: 2026-12-05
sources: [T716 q3-fence]
status: accepted
---

# A machine fences itself at once on any reading that finds the lease lost

In the bash, only a renew or the probe that found the lease held elsewhere wrote the fence; a check, a refused take or a release that read the same lease refused that one call and left the machine free to try the next.
Between those readings a machine that had lost the lease could still append, post or push on any path that did not renew first.

So `team-model` decides one way for every reading: a decision that ends in no write, whose reading finds the lease held by another machine, gives the fence.
A steal's prompt and an `--accept-ledger` prompt on such a reading fence too, and still show the prompt, so the holder's name Daniel types at a steal's prompt, on their own terminal, still writes the lease and clears the fence.
`team-core`'s lease module runs every verb but status, `check` and the watch included, through one read and decide loop that writes the fence when the model gives it, and status, which decides nothing, writes the same fence when a confirmed reading finds the lease lost.
It answers that fence's line as `fenced_now` in the reading that wrote it, so `team-timers` logs the line rather than renewing, which would fence the machine a second time.
`teamd`'s lease watch reads origin's lease at once and then every minute, so a machine that lost the lease while idle is fenced within a minute.

## Consequences

- A fenced machine's `teamd` refuses every append, and `team guard fence` refuses the calls the lease decides, until a take clears the fence.
- A prompt that no typed answer follows, with no terminal or on Ctrl-C, leaves the machine fenced, as every lost reading does.
- A check on a machine already fenced, whose lease still reads lost, fences again and names the holder.
- The lease's Quint spec, `crates/team-core/spec/lease.qnt`, fences on every lost reading, and its driver checks the module against it.
