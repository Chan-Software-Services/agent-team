---
layer: implementation
kind: adr
describes: [bin/hooks/command-guard, bin/lib/confine.py, settings/]
verified: 2026-12-03
sources: [H271 Q1]
status: superseded by 0026
---

# Confinement is the boundary: a guard reading a command's text is a speed bump

The team's guards read each Bash command's text and refuse what they recognise, which means modelling how the shell will read that text.
The shell has more forms than any guard models, so each guard fix opened the next way around it, and no guarantee could rest on the reading.

What a session can reach is what its confinement lets it reach: the operating system's limits on the files it may write and the processes it may touch.
Guards and deny rules are a speed bump that catches a mistake early and says why, never the boundary.

This is the seventh of the seven principles every decision of the Rust core passes, and a proposal that fails it is changed, or the principle is, by Daniel.

## Consequences

- It rules out a guarantee that rests on reading a shell command's text.
- Confinement is the [Platform](../rust-core.md#platform) port's, and where each guard goes in the port is the port map's [Hooks](../rust-core.md#hooks), in `docs/rust-core.md`.
