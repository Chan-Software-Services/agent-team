---
layer: implementation
kind: adr
describes: [bin/hooks/command-guard, bin/lib/command_rules.py, bin/lib/command_text.py]
verified: 2026-12-03
sources: [T652 class-56, T680 churn-2, T680 churn5]
status: accepted
---

# A guard that cannot read a shape refuses its whole class, and never reads more shell to let it through

The command guard judges a Bash call by reading its text the way the shell would.
Twice in two days a fix to read one more spelling opened the next way around it: T652's readings of `env` and T680's decoding of base64 each went round after round, every round finding new shapes in what the last one added.
The shell has more spellings than a reader models, so reading more never closes the class.

When the guard meets a shape it cannot read with confidence, it refuses every call of that shape, and its refusal names the plain way to write the same command.
It never adds a reader for more of the shell's spelling to let such a call through.
Daniel made this call three times: on `env` words the guard cannot read, on a decoder whose output reaches a shell, and again when a decoder's output reaches anything but a file or a plain reader.

## Consequences

- A legitimate call of a refused shape must be written plainly, and the refusal says how.
- The `env-unread` row refuses an `env` whose words the guard cannot read, rather than reading them.
- A row that would need to decode or re-read text to decide is a row that refuses the shape instead.
- This does not make the guard a boundary, which [ADR 0007](0007-confinement-is-the-boundary.md) rules out; it only keeps the speed bump from growing without end.

## Considered and rejected

- Decoding the text and judging what it decodes to: each round of it in T680 let through shapes the previous head refused.
- Reading every hidden assignment and option of `env`: T652's rounds showed each reading leaves another shape unread.
