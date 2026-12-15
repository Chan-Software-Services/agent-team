# Architecture decisions

The team's decisions that reach across its code, each in a file of its own, read before a plan and checked by `tests/adr.bats`.
Every file here but this one is an ADR.
An ADR from 0001 to 0030 is named `NNNN-kebab-title.md`; every newer one is named `YYYY-MM-DD-kebab-title.md`, for the day its author adds it, so the folder lists the ADRs from oldest to newest and two branches that each add one take the same name only when they pick the same slug on the same day.

An ADR records one decision that clears a three-part bar: it is hard to reverse, it is surprising without its context, and it settled a real trade-off.
A decision that fails the bar lives where it applies: a script's header, `docs/rust-core.md`, or a line of `CONTEXT.md`.

## The format

```
---
layer: implementation
kind: adr
describes: [<each path it governs, a file or a directory ending in />]
verified: YYYY-MM-DD
sources: [<ids, as strings>]
status: accepted | proposed | superseded by <NNNN, or the newer ADR's name without .md>
---

# <the decision as a sentence>

<the context, the decision and why, in a few sentences>

## Consequences            (optional)
## Considered and rejected (optional)
## Superseded              (optional)
```

- `describes` names the code the decision governs most, each path still in the repository.
- `verified` is the day the author last read the ADR against that code.
- A source is a hand-off or task id, with the answer's own label where one holds several (`H271 Q1`, `T680 churn-2`), or a path in the team home (`memory/coordinator/agent-team-design-decisions.md`).
- An ADR quotes nobody, and holds no Discord id, no address and no name but Daniel's, since this repository is public.
- Each sentence is on its own line.

## Names and superseding

The numbered ADRs, 0001 to 0030, keep their names and numbers, which were taken in order and are never reused.
A new ADR has no number: its name is the day it is added and a slug (`2026-12-16-a-fetch-runs-in-bubblewrap.md`), the date a real one, the slug kebab-case and the slug of no other ADR.
It has no row in the list below, which is closed, so no two branches edit the same line.
A document cites an ADR by a link to its file, as `[ADR 2026-12-16-a-fetch-runs-in-bubblewrap](adr/2026-12-16-a-fetch-runs-in-bubblewrap.md)`, and a numbered one by its number too (`ADR 0030`).
To read the newer ones with their titles, from the repository's root: `awk 'FNR > 1 && /^# / { print FILENAME ": " substr($0, 3); nextfile }' docs/adr/2*.md`.
A decision that changes an ADR is a new ADR, whose `## Superseded` section links the one it replaces; the old one stays, its `status` set to `superseded by` the new one's number, or its name without `.md`.
A decision of `docs/rust-core.md`'s decisions index may have its home in an ADR, as that doc's "How it is kept" says, and the index's "Lands in" cell links it as `[ADR <number or name>](adr/<file>)`.

## Decisions

The numbered ADRs, 0001 to 0030.

- [0001: One log: the ledger is the only truth](0001-one-log.md) - every other store is a projection replay rebuilds, or a metric declared outside the truth
- [0002: Typed machines: every stateful thing has a table the engine checks](0002-typed-machines.md) - stored or derived, checked on every append and by replay
- [0003: A port for every outside system: the core names no OS, harness, door or host](0003-a-port-for-every-outside-system.md) - adapters and a fake behind each port, no product's name in a kind or a field
- [0004: Authority is verified, never granted: only Daniel's attested words grant](0004-authority-is-verified-never-granted.md) - tiers, taint, guards and a judged check only narrow
- [0005: Effects are claimed and settled: a crash never leaves an effect unknown](0005-effects-are-claimed-and-settled.md) - a claim before, a settle after and a reconciliation, under an idempotency key
- [0006: Each rule is stated once: one home, every other mention cites it](0006-each-rule-is-stated-once.md) - a table that can be generated is, and no decision is restated
- [0007: Confinement is the boundary: a guard reading a command's text is a speed bump](0007-confinement-is-the-boundary.md) - what a session can reach is what its confinement lets it reach
- [0008: Development runs without waiting on Daniel: their word is for merges, their own decisions and the irreversible](0008-development-runs-without-waiting-on-daniel.md) - the builder and reviewer loop runs on its own, and Daniel guards three gates
- [0009: A blocked worker ends visibly, never stuck silently](0009-a-blocked-worker-ends-visibly.md) - it reports blocked or prompts where Daniel sees it, and the sweep finds the rest
- [0010: Every worker is its own background session, and production access is the ops role's alone, launched on Daniel's request](0010-every-worker-is-its-own-background-session.md) - never a coordinator subagent, and no production toolkit in any other role
- [0011: The records live in a private team home apart from this public repository, and a project's knowledge lives in that project](0011-records-live-in-a-private-team-home.md) - two checked path lists keep every record out of the public code
- [0012: The whole test suite runs in CI on free runners, never on the machine](0012-the-whole-test-suite-runs-in-ci.md) - a worker runs only the checks its change touches
- [0013: A guard that cannot read a shape refuses its whole class, and never reads more shell to let it through](0013-a-guard-refuses-a-shape-it-cannot-read.md) - each reader of more spelling opened the next gap
- [0014: Until Rust step 8, a bash guard fix must close a real security hole, and any other edge case becomes a documented limit](0014-guard-fixes-close-only-real-security-holes-until-step-8.md) - the port deletes the bash guards, so their edge cases wait for team-guard
- [0015: A design finding holds a merge only when the change contradicts an ADR; the rest go to the weekly architecture review, and a pause offers a redesign](0015-a-design-finding-holds-a-merge-only-against-an-adr.md) - the hard question in every review, the notes triaged weekly, and a way out of churn
- [0016: `team-guard` is a library crate, run as `team guard`, a subcommand of the `team` binary, not a binary of its own](0016-team-guard-is-a-library-run-as-team-guard.md) - one launcher, one staleness check and one settings path for every guard
- [0017: Until Rust step 8, `team guard fence` reads a command's classes through `bin/lib/fence_rules.py`, and no shell reader is ported to Rust](0017-the-fence-reads-commands-through-fence-rules-until-step-8.md) - the fence reads as `command-guard` does, and confinement replaces both
- [0018: A machine fences itself at once on any reading that finds the lease lost](0018-a-machine-fences-at-once-on-a-lost-reading.md) - not only a renew or the probe, so a lost machine cannot act between readings
- [0019: The lease record in Rust stays wire-compatible with `lease.json`, and adds only the optional anchor](0019-the-lease-record-stays-wire-compatible-with-lease-json.md) - the machines move one at a time, and an old checkout reads it with `jq`
- [0020: The team's scripts take a worktree's git directory from the repository's record, never from the worktree's own .git file, and refuse a worktree whose file names another](0020-scripts-take-a-worktrees-git-directory-from-the-repositorys-record.md) - one resolver pins git for every script, and a worktree whose .git file the scripts cannot pin is refused, never repaired
- [0021: `teamd` never calls a door: a door takes its jobs from the event stream, and a word counts only as the door read it back](0021-teamd-never-calls-a-door.md) - no second channel, no writer blocked by a door, and one verifier where eight scripts read words back
- [0022: Until Rust step 8, a reader of shell text that decides a guard's verdict stays the Python one, and a reader that only informs may be Rust](0022-only-a-guards-shell-reading-waits-for-step-8.md) - a misread reminder costs a line, never a refusal, so the search reading may be Rust
- [0023: A fetch runs in bubblewrap with one checked way out, not in the team's Landlock wrapper](0023-a-fetch-runs-in-bubblewrap-with-one-checked-way-out.md) - no file, socket or home address for a parser a page took over
- [0024: Each repository's comments are judged by a pinned release of `comment-check`, never by the build of the change being judged](0024-comments-are-judged-by-a-pinned-release-of-comment-check.md) - a check built from the pull request it judges could be weakened by it, so a change to the checker judges code only once released and pinned
- [0025: The engine's handlers are level-triggered rules over the read model, and an action is an ordered list of effects and recorded waits under one id](0025-the-engines-handlers-are-level-triggered-rules.md) - a restart takes every action on from the ledger alone, and a lost wake loses nothing
- [0026: The kernel bounds what a session runs; a harness's file tools that run outside the domain are bounded by a check of their structured paths](0026-the-kernel-bounds-what-a-session-runs.md) - Claude Code's file tools run outside its shell's confinement, so their paths are to be checked against the same write set
- [0027: The whole test suite runs in CI on free runners, and on the machine only as the MacBook's nightly run](0027-the-suite-runs-in-ci-and-nightly-on-the-macbook.md) - a worker runs only the checks its change touches, and the Mac runs the bats suite each night while it holds the team
- [0028: A machine judges a lease stale from its own readings, never from the holder's clock](0028-a-machine-judges-a-lease-stale-from-its-own-readings.md) - a running count of how long the same lease commit has stood, so no clock's jump makes a live holder stale
- [0029: The workspace is unix-only until Windows is planned, and `teamd`'s `main.rs` is its one composition root](0029-the-workspace-is-unix-only-until-windows-is-planned.md) - the binaries, the adapters and `team-api` may use what only a unix has directly, while the core and the model still go through a port
- [0030: A proposal's body lives in a write-once file named by its sha256, and the ledger names that hash](0030-a-proposals-body-lives-in-a-write-once-file-named-by-its-hash.md) - the ledger says which body a proposal has and grows by a line per edit, and a body changed by hand is a detected fault
- [0031: A recommendation reaches Daniel only with a consult: a tool-less subagent's verdict on a packet that hides the author's pick, recorded by its harness's hook](0031-a-recommendation-reaches-daniel-only-with-a-consult.md) - the consultant judges a packet alone, its hook writes the record through `teamd`, and `team ask` and `team-assistant send` refuse a recommendation without a valid one
