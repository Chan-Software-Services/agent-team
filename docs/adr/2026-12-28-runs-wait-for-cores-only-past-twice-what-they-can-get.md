---
layer: implementation
kind: adr
describes: [bin/lib/capacity.jq, bin/team-capacity, bin/team-heavy, bin/lib/test-router]
verified: 2026-12-28
sources: [T1080, T968]
status: accepted
---

# Runs wait for cores only past twice the cores they can get, since a tighter line makes development slower by the clock

The team wants to waste less CPU, and not to pay for it in time.
A heavy or test run waits when its expected cores and those of the runs already going pass `cores_overbook` times the cores the machine has for them, 2 unless the machine sets another, and one run may always go alone.
Those cores are the CPU budget less the stacks' cores, `min_cores` at least, and on macOS, which holds no quota, that budget is counted without `reserve_cores`.
The strict line, which starts a run only when its cores are free, is what a reader would expect, but in a simulation over a day's recorded runs it made the average run finish 1.4 to 10 times later.
At twice the cores the average stayed within 4% of no line up to double the day's load, while the most runs at once fell from 35 to 13 in the heaviest of those cases.
At three times the load, or at double with the other programs taking over half the machine, the average was 17% later and the slowest tenth of the runs finished sooner.
On Linux the slice's CPU quota, the whole CPU budget, still holds the workers, whatever the line admits.

## Consequences

- On an ordinary day the line holds nobody back, and it is not meant to.
- The line does not lower the CPU used in total; only doing less work does.
- The simulation counts no cost of a pile-up, such as tests that pass their time limits, so a machine where those are seen sets a lower factor.

## Considered and rejected

- No line on cores: nothing then stops a pile-up on a machine with no hard limit, as macOS is.
- A second line for cores beside the one for memory: a run could hold room in one while it waits in the other.
- A factor of 1.5: up to 22% slower on average in the simulation at double the load, and 2.6 times at three times the load.
- Counting from the budget with its reserve on macOS too: nothing holds the runs to that budget there, so the line was tighter than its factor says, and up to 4 times slower.
