---
layer: implementation
kind: adr
describes: [crates/team-model/src/memory.rs, crates/team-core/src/memory.rs, crates/teamd/src/memory.rs, bin/lib/doctor.d/125-memory-index.sh]
verified: 2026-12-18
sources: ["H472", "T958 Q1"]
status: accepted
---

# A project's memory index lists topic notes, and each memory stays a file of its own

Every session of a project loads its `MEMORY.md`, and Claude Code loads only its first 200 lines or 25,000 characters, so an index of one line per memory is cut once a project has a few hundred memories.
The index lists topic notes instead, one line each, and each topic note, `topic-<name>.md`, lists the memories of one area, one line each, while each memory stays its own file.
Topic notes that merge their memories' text were rejected: Claude Code's recall shows only the first 4,096 bytes of a file it picks, and a merged note of one area would hold 3 to 28 KB (agent-team's 30 areas on 2026-12-18), so a session would read that much for one fact and recall would show only its head, and approve and drop would edit sections inside a shared file.
A project that keeps topic notes names one, or `--standalone`, at each approve, a line in `MEMORY.md` is refused past three quarters of either cap, and the doctor warns at that headroom and when a topic note passes 4,096 bytes, which a split with `team memory regroup` mends.

## Consequences

Recall lists only the newest 200 files of the directory, so with more memories than that the oldest reach a session through the index and their topic note rather than through recall.
A memory is two reads from the index: its topic note, then its file.
The index still grows, by one line per topic: at about 170 characters a line the headroom holds about 110 topics, some 2,000 memories at 20 a note, which the doctor warns of before any line is cut.

## Considered and rejected

Merged topic notes, as `claude-code-facts.md` holds its facts; one line per memory, condensed to its hook, which cannot hold 355 memories in 200 lines; pruning alone, which cannot keep up with about 25 new memories a week.
