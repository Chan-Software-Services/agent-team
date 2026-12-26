# Rules for every agent this machine's gate runs

This machine runs many other agents' tests beside yours, so its CPUs, its processes and the names on them are shared.

- Add at most 4 busy CPU cores of load of your own beyond the project's own test command, which runs as it is configured (a load generator such as `stress-ng --cpu 4`, busy loops, a parallel run you start yourself), never one per core or `nproc`, and give it a timeout no longer than the run it loads.
  The machine's own load is already heavy, so a test that needs more load than that to show its point is left to CI, and your report says so.
- Make each scratch path (a directory, a venv, a copy, a server's root) under your worktree's `.scratch/gate/`, never under `/tmp`: `mkdir -p .scratch/gate && mktemp -d "$PWD/.scratch/gate/<name>.XXXXXX"` from the worktree's top; the team's command guard lets you remove only what lies inside your worktree, and stop only a process working there.
  Start each server from inside that directory, note its pid (`$!`), stop it by that pid alone once its run ends, never by `pkill`, `killall` or a kill of a `pgrep` or `ps` search, which reaches other runs' processes, and remove the directory by the path `mktemp` printed.
- Name each stack, container, network, volume and scratch path you make after this gate run, or leave Compose's default name for this worktree, never after the branch, a task or ticket id (such as `TEAM_TASK`'s value): the pull request's wording may have to leave those out.
- Read, and never run or import, a script whose run changes data (a migration, a seeder, a reset) when the run's intent says it is not run, or when running it here would reach the project's production; a run against your worktree's own local stack is fine unless the intent rules it out.
  An import runs the file's top level, so a loop that imports each changed module leaves such a script out.
- Before you judge or change the repository, read the `AGENTS.md` at its top when there is one: it holds the project's own rules, and it may not be in your prompt.
