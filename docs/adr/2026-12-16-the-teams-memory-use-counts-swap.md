---
layer: implementation
kind: adr
describes: [bin/lib/working-set.awk, bin/lib/reading.sh, bin/lib/capacity.jq, bin/team-capacity, sops/resources.md]
verified: 2026-12-16
sources: [H422, T883]
status: accepted
---

# The team's memory use counts its swap and is held by admission and stowing, never by a swap cap, and every process in its slice is the kernel's first OOM choice

Until T883 the team measured its memory as RAM alone, and its slice's limits pushed what it grew past them into swap, uncounted, so the team read under budget while home-pc swapped hard and a global OOM killed Daniel's apps.
The team's use is now its working set plus its swap, a process's proportional set size plus its proportional swap, everywhere it measures itself, and its budget stays a share of the machine's RAM, so its whole footprint must fit the RAM it is given.
The kernel stays free to swap the team's idle pages when Daniel's programs need RAM, and those pages still count against the team, so it never grows into the RAM they freed.
Every process in `agent-team.slice` runs at `oom_score_adj` 1000, so in a global OOM the kernel kills a team process before any program of Daniel's at the desktop's 200.

## Consequences

- A team that has spilled into swap reads over budget, so admission refuses and the stow plan names tasks until it fits.
- The slice's `MemoryHigh` is still held against its working set alone, since it is a RAM limit.
- The macOS backend has no per-process swap figure and counts RAM alone.
- The team's Docker containers run as root outside the slice and keep Docker's OOM priority.

## Considered and rejected

- A swap cap on the slice (`MemorySwapMax`): it stops the kernel from swapping the team's idle pages under Daniel's pressure, so the kernel takes Daniel's own pages instead.
- Counting Daniel's programs' swap in what they use: their swapped pages need no RAM now, and the budget is the RAM they leave.
