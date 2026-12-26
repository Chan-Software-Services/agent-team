---
layer: implementation
kind: adr
describes: [crates/team-model/src/codegraph.rs, bin/lib/fence_rules.py, crates/team-cli/src/guard.rs]
verified: 2026-12-07
sources: [T737 Q5]
status: accepted
---

# Until Rust step 8, a reader of shell text that decides a guard's verdict stays the Python one, and a reader that only informs may be Rust

ADR 0017 kept every shell reader out of Rust until step 8, because the fence must read a command exactly as `command-guard` does, and step 8's confinement deletes both readers.
Those reasons are a guard's: a second reading that drifts from the first could let a fenced machine push, and a port of the guard's readers would be written to be deleted.
The CodeGraph search reminder and the uptake count must also tell a recursive search from other Bash commands, but a misreading there costs one missing or one extra reminder line, never a refusal, and step 8 deletes nothing of them.

So a reader whose result decides a guard's verdict stays the Python one (`bin/lib/command_text.py` and the rule files over it) until step 8, as ADR 0017 said.
A reader whose result only informs, such as `team-model`'s search reading, may be Rust, small and best effort, and never decides a refusal.

## Consequences

- `team guard fence` still takes a command's classes from `bin/lib/fence_rules.py`, and ADR 0014 still bounds the bash guards' fixes.
- A Rust reader that only informs is tested for the cases it reads, and its misses are documented limits, never security findings.
- No guard may call an informing reader to decide a verdict.

## Superseded

- [ADR 0017](0017-the-fence-reads-commands-through-fence-rules-until-step-8.md): its "no shell reader is ported to Rust" is narrowed to readers that decide a guard's verdict; its decision for the fence stands.
