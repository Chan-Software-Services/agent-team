---
layer: implementation
kind: adr
describes: [bin/lib/confine-shell, bin/hooks/scratch-only-edits, crates/team-harness/src/harness.rs]
verified: 2026-12-10
sources: [T768 Q1, T753]
status: accepted
---

# The kernel bounds what a session runs; a harness's file tools that run outside the domain are bounded by a check of their structured paths

ADR 0007 makes confinement the boundary and every guard a speed bump.
On Claude Code the team never starts a session's process: Claude Code's supervisor does, and today the team confines only its shell, through the program Claude Code runs as its shell and shell prefix.
The session's file tools run in that process, and its own git and the team's exec-form hooks are started by it with no shell, all outside any domain, so today no kernel rule holds a planner's Write tool to its roots.

Confinement stays the boundary of everything a session runs through its shell, and a guard or a deny rule that reads a command's text stays a speed bump and never the boundary.
A file tool that runs in the harness's own process is to be bounded by a check of its structured path against the session's write set, in `team-guard` behind the harness's hook and in the harness's own path rules; the check reads no shell text.
Each harness adapter's capabilities report is to say whether a session's process and its file tools are confined, and for Claude Code both answers are no.

## Consequences

- It rules out a guarantee that rests on reading a shell command's text, as ADR 0007 did.
- Step 8 keeps the file tools' path check and deletes only the shell-reading half of `scratch-only-edits`.
- A harness that runs its sessions inside the domain whole needs no path check, and its report says so.
- Whether a Claude Code session's whole process can run inside its domain is open: a launcher that Claude Code's `processWrapper` setting names can reach the whole process, and whether that holds has not been tested with a real session.
  If it holds, the kernel is added and the check stays, which only narrows.

## Superseded

- [ADR 0007](0007-confinement-is-the-boundary.md): its "what a session can reach is what its confinement lets it reach" is narrowed to what the session runs through its shell; the rest of its decision stands, stated again above, and it is still the seventh principle.
