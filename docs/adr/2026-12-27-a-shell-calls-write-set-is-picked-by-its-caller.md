---
layer: implementation
kind: adr
describes: [crates/team-guard/, bin/lib/confine.py, bin/lib/confine-session, toolkits/lead/]
verified: 2026-12-27
sources: ["H534", "T1130"]
status: accepted
---

# A shell call's write set is picked by its caller, in the lead's sessions

A lead's session holds two kinds of caller, a lead that may write no code and helpers that may, and both use one shell program.
Claude Code tells a hook which subagent calls and tells the shell nothing.
So the hook writes the call's write set to a file no shell of the session can write, and marks the command with the call's id, and the shell program enters the domain that file names.
A call with no mark gets the session's own set, the lead's, so every failure narrows.

## Consequences

- One helper at a time can change the whole tree, and helpers side by side change, of the files git does not ignore, only those they hold.
- A call lasts as long as a process holds its lock, so what it leaves running keeps its files.
- The hook reads no command's text but its own mark.

## Considered and rejected

- No shell for the lead: it could not read a diff or the history.
- One narrow set for the whole session: nobody could format, move, delete or commit.
- Reading the command's text to judge its writes: a guard on text is a speed bump (ADR 0007).
