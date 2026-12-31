---
layer: implementation
kind: adr
describes: [bin/lib/capacity.jq, bin/lib/allowance.awk, bin/team-capacity, bin/team-level, sops/resources.md]
verified: 2026-12-31
sources: [H539, H565, H568, T1088]
status: accepted
---

# The team uses a fixed base of CPU over hours, and heavy work goes above it only by spending an allowance that refills

A rented machine's host slows it after hours of high use and publishes no figure, so a flat cap is either slow all day or trips the host at night.
Each machine has a base, a ceiling, an allowance in core-hours and an amount of memory, all of them the whole team's: sessions, runs, containers, browsers, the gate, the coordinator and the assistant.
Use above the base spends the allowance and use below it refills it.
With none left, running work is slowed to the base by the kernel's quota and nothing is stopped, and new heavy runs, test runs and stacks wait.
The figures are fixed, and do not follow what Daniel's own programs use.

## Consequences

- Heavy work lives on what sessions leave of the base, so new sessions stop before the base is full.
- A high load average no longer means a full machine by itself, since the team's work queues behind its own quota: where idle time is measured, the machine must also have next to none.
- The record of the allowance is the machine's own, survives a reboot and does not move at a handoff.
- Only the heartbeat's level step writes it, so a burst can overrun by up to five minutes, which is paid back.
- When the host limits the machine all the same, no heavy run, test run or stack starts until it lifts, and the allowance stays smaller, a quarter at each new episode and never under a quarter of its figure, until Daniel sets it.
- On macOS only Docker's containers are slowed, since it has no control groups: for everything else the figures only hold back new work.
- The team's memory is a fixed figure in place of a share of the machine's, and still counts swap as [ADR 2026-12-16-the-teams-memory-use-counts-swap](2026-12-16-the-teams-memory-use-counts-swap.md) says.

## Considered and rejected

- A lower flat cap: sessions and tests share it, so everybody is slow all day.
- A budget that shrinks as other programs grow: the team's size swung with what was open on the desktop.
- Counting time over the base in place of core-hours: one core over and six cores over are not the same to the host.
