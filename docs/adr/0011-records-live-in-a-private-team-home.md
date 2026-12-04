---
layer: implementation
kind: adr
describes: [bin/lib/records, bin/lib/code, LAYOUT.md]
verified: 2026-12-03
sources: [memory/coordinator/agent-team-design-decisions.md, T31]
status: accepted
---

# The records live in a private team home apart from this public repository, and a project's knowledge lives in that project

The team's code and its records once shared one repository.
The records hold Daniel's messages, the projects' plans and data about real people, and they are written several times a day, so a public repository holding them would publish each new record the moment it is pushed.
Records cannot be scanned clean, since a name nobody listed cannot be detected.

The code is this public repository, and the records live in a private repository of their own, the team home, which nothing here ever holds.
Every path belongs to one side by a checked list, so a new path cannot reach the public repository without a decision.
A project's knowledge (its design docs, its glossary, its decisions) lives in that project's own repository, and the team home only points to it.

## Consequences

- `bin/lib/code` lists the paths this repository holds and `bin/lib/records` the paths it never holds.
- `tests/repo.bats` checks every tracked path against both lists, and the git hooks keep the records' paths out of this repository's commits and pushes.
- `LAYOUT.md` says where each path lives, the team home's included.
- The test suite runs on a clone of the code alone, with no team home.
- A document here, an ADR included, cites a record by its id or its team home path and never copies it.
