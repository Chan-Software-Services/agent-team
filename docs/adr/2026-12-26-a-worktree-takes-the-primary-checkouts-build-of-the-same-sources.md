---
layer: implementation
kind: adr
describes: [bin/lib/teamd.sh, crates/team-api/src/paths.rs, Cargo.toml, toolkits/rust/README.md, bin/lib/disk.sh]
verified: 2026-12-26
sources: [T1124]
status: accepted
---

# A worktree takes the primary checkout's build of the same sources, and builds everything else in its own target directory

A test run in a fresh worktree built `teamd`, `team` and `door-discord` again, though the primary checkout had built the same sources, since worktrees shared only sccache's compiles of the registry dependencies.
So a build of the three that a follow or `team-bootstrap` makes for the primary checkout is kept in a store on the machine, keyed by the content of every source, the toolchain, the build settings `bin/lib/teamd.sh` lists and the profile, and a linked worktree whose key matches takes a copy in place of a build.
A key of content cannot hand one worktree another's code, which file times in a shared target directory did.
Only a checkout whose `.git` is a directory fills the store, so no linked worktree's build reaches another session.
Each binary holds its code directory in one slot of fixed size, which the taker overwrites in its own copy, so a taken binary runs and reads the worktree it was put in and the primary checkout's own binaries find their code as before.
Everything else stays as it was: each worktree keeps its own `target/`, and worktrees share other compiled code only through sccache.

## Consequences

- No launch, settings file, script or cargo config sets `CARGO_TARGET_DIR` or `build.build-dir`.
- A build setting that changes the binaries and is not in the key would hand out a wrong build, so a new one joins `_teamd_build_settings` in `bin/lib/teamd.sh`.
- On a Mac the taker signs its copy again, since the write ends the linker's signature.
- A trimmed worktree's next build of another profile is a full rebuild of its own crates, its dependencies coming from sccache.

## Considered and rejected

- One shared target directory for a machine: wrong builds across worktrees, and one build at a time.
- The code directory found at run time, from the binary's own path or a file beside it: it changes how the primary checkout finds its code, and a binary moved or a file lost serves the wrong checkout or none.
- The code directory in an environment variable: a binary run without it serves the primary checkout.
- Linking the stored objects again in each worktree: it needs cargo and the objects, and costs the link.

## Superseded

This replaces [2026-12-15-each-worktree-builds-rust-into-its-own-target-directory](2026-12-15-each-worktree-builds-rust-into-its-own-target-directory.md), whose decision said a workspace crate's build is never shared.
The rest of it stands: each worktree has its own `target/`, sccache shares the registry dependencies, and `team-janitor disk` holds the output to a cap.
