# {{task}} brief ({{role}}): resume {{title}}

Path: {{path}}; you are the {{role}}, resuming the task after {{from}}.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}`: the one you left, when it stayed on this machine, else made here from what was pushed and archived.{{parallel}}
Task directory: `{{task_dir}}/` in the worktree, as you left it, or restored from the task's archive with the worktree.

## Uncommitted work

The uncommitted changes the stow found in the worktree: {{snapshot}}.
Changes from a session the stow stopped may be half done, and its `handoff.md` older than they are.

## Do

1. A builder brings the branch to its head on origin, which `team-catch-up` may have moved on a PR (any other role skips this step): `git fetch origin && git merge --ff-only origin/{{branch}}`, leaving the merge out when there is no `origin/{{branch}}`; if the merge fails, report `blocked` with `what` the merge and `why` git's reason.
2. Read your brief `{{brief}}`: your work and how to deliver it are still what it says.
3. Then `{{task_dir}}/handoff.md` if it exists, for where the last session stopped.
4. Check the branch: `git status`, `git diff`, and `git log origin/{{base}}..HEAD` against what your brief and the handoff note say is done.
5. Continue from there.

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Never the em dash; refer to Daniel with they/them.
