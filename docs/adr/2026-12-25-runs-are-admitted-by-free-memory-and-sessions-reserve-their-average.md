---
layer: implementation
kind: adr
describes: [bin/team-heavy, bin/team-capacity, bin/lib/capacity.jq, bin/lib/runs.sh, sops/resources.md]
verified: 2026-12-25
sources: [T968]
status: accepted
---

# Every heavy or test run is admitted by the machine's free memory, and a session reserves its role's average use

Until T968 a new session was reserved at its role's learned peak, one shared spike allowance stood for every session's spikes, and only suites were admitted, one at a time, against a budget up to 10 minutes old.
So a small machine refused builders while its memory sat unused, and nothing held several targeted test commands from spiking together.
A heavy run, and a worker's call that starts with one of its project's listed test commands and names no command that asks for itself, is now a run with an entry in the machine's run table, and it starts when the available memory read at that moment covers its learned spike beside the reserve, beside what the stacks, the gate and new sessions are promised, and beside what the live runs may still grow by, within the level's share.
Runs share the machine when there is room and wait in line when there is not; a waiter short of memory that would fit once the live runs end is passed for at most two minutes, and a wait that outlives its Bash call goes on in the background, where Claude Code keeps the call.
Under memory pressure the runs go one at a time, and under critical pressure none starts and, unless the pressure has fallen since the last relief, one stops itself: the one furthest over its estimate, or the last admitted when none is over.
A session reserves its role's average use, the memory of the test runs it starts counted in that average.
The heavy-run lock stays, as mutual exclusion among suites and nothing more.

## Consequences

- The room kept for runs is the largest of what the sessions' averages pay for, one largest test run, and what the live runs hold; the spike allowance and the heavy run's own reservation are gone.
- A run is admitted inside the level's budget as the machine is at that moment, so for as long as the other programs and the sessions use what the pass saw, no run pushes the team over it and no task stows for one.
- A run's liveness is a lock its `team-heavy` holds, so a crashed run frees its room, and its sampler ends a command whose `team-heavy` was killed.
- A worker's shell routes a call that starts with one of its project's test commands, and names no command that asks for itself, through the admission, by the project's `test_commands` or, without that key, the team's default list; the route reads the call's words, refuses nothing of its own, and no guarantee rests on it.
- Every other call runs as before T968: a call that only mentions a command, and a test command behind an unlisted wrapper, after another command or beside a suite in one call, which nothing admits.
- A command no route names, and every command of a project whose list is empty, is admitted by nothing unless it asks for itself (`team-heavy`, `team-checks` or `tests/run`), as before T968.
- On Linux the slice's `MemoryHigh` and `MemoryMax` remain the hard limit; macOS has none, and there the admission, the gate and the relief are what hold.
- A run's admission still does not look at the CPU.

## Considered and rejected

- Pausing a run under pressure: its wall-clock timeouts fire when it resumes, which reads as a test failure, and a pause frees no memory.
- Admitting a command by its measured growth, with no word from the command: it can only act mid-run, by a pause or a kill.
- A guard that refuses a test command outside `team-heavy`: it adds a reading of shell text to the guard family, which ADR 0014 closes to all but security holes.
- Strict first come first served: one large waiter idles the memory behind it.
- A second admission for test runs beside the heavy run's: two rules for one question.
- A wait cut to fit one Bash call, with a place kept for the rerun: Claude Code keeps a call that passes its timeout running in the background, so the cut and the place bought nothing.
- Admitting a run into a stack's unused limit: the stack may grow into it with no asking, and on Linux the slice's `MemoryHigh` already leaves it out.
- Lowering the sessions' estimates before their test commands were routed: more builders, each spiking unadmitted.
- A route only for the projects that carry a key: an estimate is a role's over every project, so a project without one would add unadmitted builders.
- A router that reads the whole line, its parts, its mentions and the suites inside it: three audits each found a new way for such a reading to switch off an admission or to refuse a call that was no test, so only the plain case is routed.
- A key that adds to the default list: a project could not leave out a command that takes the heavy-run lock itself.
