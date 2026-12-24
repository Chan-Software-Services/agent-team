---
layer: implementation
kind: adr
describes: [sops/machine-setup.md, bin/lib/doctor.d/111-worker-login.sh, bin/team-merge, bin/team-repo-create]
verified: 2026-12-23
sources: [T954, T892, T379, H297, T957]
status: accepted
---

# A base with no merge queue exempts the owner login from its update ruleset, so team-merge merges with a plain merge and never asks GitHub for a bypass

Each base with no merge queue is held off the worker login by a ruleset that restricts updates, and `team-merge` merges on the owner login.
GitHub reads a bypass of mode "Always" as one the merger must ask for, by the web page's box or `gh pr merge --admin`, so with it `team-merge`'s plain merge was refused and a reviewed fork fix waited half a day for Daniel's hands.
A base with no merge queue gives the Repository admin role the mode "Exempt" in that ruleset, so none of its rules run for the owner login and the worker login stays refused.
`team-merge` keeps never passing `--admin`, and `team-doctor` warns where such a base's update ruleset does not exempt the owner login.

## Consequences

- The owner login runs none of that ruleset's rules on the base, its deletion and force-push rules included, and GitHub writes no bypass entry for it; the worker login is in no bypass list, so it is refused as before.
- Each branch has its own update ruleset, so the base's mode never changes `main`'s: a `main` the team never merges into keeps Repository admin "Always", and only Daniel moves it, each move asked for and audited.
- `team-repo-create` posts the base's ruleset with the owner exempt and `main`'s with "Always", and with `--setup-only` adds none for a branch an update rule already holds.
- A queued base still carries no update ruleset, since GitHub's merge-queue bot is refused by one even with the owner exempt.

## Considered and rejected

- `team-merge` passing `--admin`: it skips every rule of the base, required checks and pull request rules included, not only the one that holds the worker off.
- Leaving "Always" and having Daniel merge each such pull request: every merge on those bases waits on Daniel.
- A merge queue behind the reviewer App on every base: it needs the App on each repository and a `merge_group` trigger in each project's CI, far more than one bypass setting.
