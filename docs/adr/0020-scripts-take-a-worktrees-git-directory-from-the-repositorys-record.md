---
layer: implementation
kind: adr
describes: [bin/lib/team.sh, bin/lib/confine-writes]
verified: 2026-12-05
sources: [T714 Q1, T714 Q2]
status: accepted
---

# The team's scripts take a worktree's git directory from the repository's record, never from the worktree's own .git file, and refuse a worktree whose file names another

A linked worktree's `.git` file is one line in the worktree, among the files a session there may write, while the repository keeps its own record of each worktree under `<common>/worktrees/<id>/gitdir`.
The team's scripts run git in task worktrees, ticket worktrees and pool slots about 95 times across 14 files, and every new script adds more.

Every such git call takes the worktree's root and git directory from the repository's record, through the library's one resolver (`worktree_git_dir`) and its runners (`wt_run`, `wt_git`), so git never reads the worktree's `.git` file.
The doctor's slots check reads a pool slot's own git directory only when no record of the project names the slot, to name the other clone that slot belongs to, or to count the slot as the team's when that directory is the checkout's own.
Its slots check warns on a slot the record names whose `.git` file names another git directory, with what `worktree_git_mismatch` finds that file to be, and its captures check leaves that slot alone.
The warning's fix holds none of the file's text, and runs no git in the slot or in what the file names: Daniel looks first at what it names, since when that is another repository's record of the folder, the checkout's record is the one left over to remove, and the file is restored by hand otherwise.
Where the scripts cannot pin git themselves (the next session's own git, and a pool tool's), a worktree whose `.git` file names another git directory is refused, naming the file, what it names, what it should name and the line that restores it, and nothing runs there until it is restored by hand.
Planners and reviewers no longer write the shared git directory: their write set holds none of its objects, remote-tracking refs, tags or their logs, so the kernel keeps them to their own worktree's state.

## Consequences

- A script runs git in a worktree with `wt_git <worktree> ...`, or another git-running command with `wt_run <worktree> ...`, never `git -C <worktree>` alone; a reader new to the code would otherwise write the plain form.
- A path that neither a registered project's repository nor the code checkout's records as a worktree runs nothing: the runners print the reason and return 128.
- A launch, a hand-off, a slot's reuse and a close check the worktree's `.git` file with `worktree_git_refusal` and stop on its line.
- The rule is recorded for the Vcs port of `docs/rust-core.md`, where a git operation in a worktree lives after the port.

## Considered and rejected

- Repairing the file silently: a `.git` file names another git directory only after something rewrote it, so mending it would hide that, and two paths (repair and refuse) would each need keeping.
- Checking each caller's surroundings: a check at each of the 95 calls, and at each one added later, is a special case per caller where one resolver removes the class.
