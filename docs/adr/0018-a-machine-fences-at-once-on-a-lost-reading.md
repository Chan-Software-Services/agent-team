---
layer: implementation
kind: adr
describes: [crates/team-model/src/lease.rs, crates/team-core/src/lease.rs, crates/teamd/src/watch.rs]
verified: 2026-12-05
sources: [T716 q3-fence]
status: accepted
---

# A machine fences itself at once on any reading that finds the lease lost

In the bash, only a renew or the probe that found the lease held elsewhere wrote the fence; a check, a refused take or a release that read the same lease refused that one call and left the machine free to try the next.
Between those readings a machine that had lost the lease could still append, post or push on any path that did not renew first.

So `team-model` decides one way for every reading: a decision that ends in no write, whose reading finds the lease held by another machine, gives the fence.
`team-core`'s lease module runs every verb, `check` and the watch included, through one read and decide loop that writes the fence when the model gives it.
`teamd`'s lease watch reads origin's lease at once and then every minute, so a machine that lost the lease while idle is fenced within a minute.

## Consequences

- A fenced machine's `teamd` refuses every append, and `team guard fence` refuses the calls the lease decides, until a take clears the fence.
- A check on a machine already fenced, whose lease still reads lost, fences again and names the holder.
- The lease's Quint spec, `crates/team-core/spec/lease.qnt`, fences on every lost reading, and its driver checks the module against it.
