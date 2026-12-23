---
layer: implementation
kind: adr
describes: [bin/lib/own-user, bin/lib/rootless-docker, sops/own-user.md]
verified: 2026-12-23
sources: [T1004]
status: accepted
---

# The team runs in an OS account of its own on each host, with a Docker of its own

An OS account is a boundary the operating system keeps for everything a session starts, its harness's own file tools included, with no list to keep.
It stands outside each session's confinement, as a second layer.

So on each host the team runs in an account that is no administrator, belongs to no group that is root's equal, and has no way into another person's home.
On Linux it runs a rootless Docker of its own, since whoever reaches the machine's Docker daemon acts as root.
The account is a machine of its own to the team: its own machine name, checkouts, secrets, services and lease record, so the team enters and leaves it by a lease handoff.

## Consequences

- Daniel attaches by a login into the team account, and a step that needs an administrator is run in their own account, from a command the scripts print.
- `teamd` still refuses a peer of another user, so the user at its command line is the team account's.
- `team-doctor` and the refusal probe check the account, by one rule in `bin/lib/own-user`.
- Two set-ups may stand on one machine, so what a session makes in a shared place carries its account in its name.
- On macOS the account must be logged in to a desktop of its own while the machine holds the team, since its services are LaunchAgents.
- On a headless host Daniel signs in to 1Password in their own account, and only the values they approve there reach the team account.
- An account parts the team from people, not one role from another: that stays confinement's.

## Considered and rejected

- Rules that deny each private path: a list that is never complete, read from a command's text.
- Staying in the `docker` group, or a proxy that judges each request to the machine's Docker.
- A virtual machine for each host: a stronger wall, with memory and disk to set aside for it and no desktop for the walks.
- Copying the old home into the new account: it carries what nobody listed.
