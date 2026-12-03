---
layer: implementation
kind: adr
describes: [bin/hooks/command-guard, bin/lib/command_rules.py, bin/lib/command_text.py, bin/lib/delete_rules.py, bin/lib/kill_rules.py, bin/lib/fence_rules.py]
verified: 2026-12-03
sources: [H313 Q12, H313 Q15]
status: accepted
---

# Until Rust step 8, a bash guard change must close a real security hole, and any other edge case becomes a documented limit

The guard family is the team's worst hot spot: about 5,000 lines of rule files and 144 commits, 64 of them fixes, each reading more shell text.
Rust step 8 replaces it with `team-guard` and confinement, so every further edge case fixed in the bash is work the port deletes, and each fix risks the next.

Until step 8 lands, a change to the bash guard family is made only to close a real security hole: a shape that lets a session reach what its role must never reach.
Any other edge case, such as a shape refused too broadly or a spelling read wrong without harm, is written down as a limit in the guard's own code, pointing at step 8's `team-guard`, and left as it is.
The guard family is also the first target of the architecture review, which checks that `team-guard`'s plan carries none of the shell parsing.

## Consequences

- A guard finding that is not a security hole is answered with a documented limit in the guard's header or the rule's docstring, not with a new reading.
- A security fix follows [ADR 0013](0013-a-guard-refuses-a-shape-it-cannot-read.md): it refuses the shape's whole class.
- This decision ends when step 8 of `docs/rust-core.md`'s [order of work](../rust-core.md#the-order-of-work) is done and the shell-reading hook is gone.
