---
layer: implementation
kind: adr
describes: [Cargo.toml, toolkits/rust/README.md, bin/lib/disk.sh]
verified: 2026-12-15
sources: [T859]
status: superseded by 2026-12-26-a-worktree-takes-the-primary-checkouts-build-of-the-same-sources
---

# Each worktree builds Rust into its own target directory, and worktrees share compiled code only through sccache's cache

On 2026-12-15 home-pc's disk filled, five worktrees holding about 160 GB of `target/`, and one shared `CARGO_TARGET_DIR` looked like the fix.
Cargo gives a workspace member the same unit in every checkout of the workspace and judges it fresh by file times, so in one shared directory a worktree reused another worktree's build of the same crate and ran its code, as a probe on cargo 1.100 showed; and cargo's build-directory lock lets one build run at a time.
So each worktree keeps its own `target/`, and worktrees share compiled code only through sccache, which keys a compile by its inputs' content and so shares the registry dependencies, never a workspace crate's build.
The output stays bounded another way: the dev profile keeps line tables alone of the debug info, which was 88% of a test build's binaries, and `team-janitor disk` trims whole profile directories past a cap, least recently built first, never one a cargo or a live process holds.

## Consequences

- No launch, settings file, script or cargo config sets `CARGO_TARGET_DIR` or `build.build-dir`.
- A trimmed worktree's next build is a full rebuild of its own crates, its dependencies coming from sccache.
- A returned git worktree takes its build output with it, since the output lies inside it.

## Considered and rejected

- One shared target directory for a machine: wrong builds across worktrees, and one build at a time.
- A build directory per worktree under a cache home: it shares nothing, outlives the worktree's return, and lies outside a confined session's write set.
- Turning incremental compilation off: it saves under a fifth of a build and slows every edit-build loop.
