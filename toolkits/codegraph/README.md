# codegraph

A session-start hook that tells the session to locate code with its worktree's own CodeGraph index.
CodeGraph (the `codegraph` CLI, already on the machine) answers "where is this and what calls it" in one call, printing the relevant symbols' source with line numbers and the call paths between them, which can stand in for a run of greps and whole-file reads.
A project that chose CodeGraph tracks a `.codegraph/` directory, but a fresh worktree's holds only the tracked `.gitignore`, so `codegraph` there says "Not initialized" until something builds the index.
Every worker session's own SessionStart hook does, whatever its toolkits: `bin/hooks/codegraph-sync`, which `settings/worker.json` runs for each planner, builder and reviewer (see "Who keeps the index").

## When the coordinator gives it

To the builders and reviewers of a setup trial's arm: `team-worker T<n> builder <worktree> --toolkit codegraph -- ...`, and the same for the reviewer, which `team-next` carries forward from the task's first builder, so a whole task is in one arm.
How a trial gives it to alternate tasks of one project, what it measures and how it ends are in the "Trialling a setup change" section of `sops/model-trials.md`; the first such trial is CodeGraph on Conventioner.
The coordinator gives it on a project only once that project lists `codegraph` in its `toolkits` in `projects.toml`, and `team-worker` refuses it in any other project's worktree (T0, the load check, aside).

## When it prints

The hook (`hooks/hooks.json`, one `SessionStart` hook with no matcher, so it runs on startup, resume, clear and compact, and a compacted session gets the banner back) runs `scripts/codegraph-banner`, whose header gives its steps.
It prints nothing unless the session's role (`AGENT_TEAM_ROLE`) is `builder` or `reviewer`, `codegraph` is on PATH, and the session's directory (the event's `cwd`) has a `.codegraph/` directory at its root.
Then it prints a banner of five lines: the index is synced at each session start, and another line starting "CodeGraph:" says so when it is stale or its sync failed; start with `codegraph explore "<symbol names or a question>"` before grep, find or whole-file reads; `codegraph node <name>` for one symbol; `codegraph sync` after editing, since the index does not follow edits; and still read the exact lines edited or judged.
It runs no `codegraph` command and always exits 0, within the hook's 10-second timeout.

## Who keeps the index

`bin/hooks/codegraph-sync`, a SessionStart hook of every worker session (`settings/worker.json`), runs at the same time as this toolkit's, so a slot's index is up to date for every session the user CLAUDE.md's CodeGraph section points at it, in either arm of a trial.
For a planner, builder or reviewer in a directory with a `.codegraph/` directory and `codegraph` on PATH, it runs nothing while `codegraph status --json` reports another process rebuilding the index, else `codegraph init` on an uninitialised directory, `codegraph index` (a full rebuild) when `codegraph status --json` recommends a re-index or the last index run did not complete, and `codegraph sync` otherwise.
A rebuild is what an upgrade of CodeGraph needs: each release from 1.6.1 to 1.6.5 changed what indexing writes, a sync re-reads only changed files, and `status` flags an index an older version built until `codegraph index` rebuilds it.
It prints nothing on a fresh index, one line saying why when the index is still stale after its step, and one line naming the command and its exit status when one fails or runs past its time limit; its header gives the limits.
`tests/codegraph-sync.bats` checks it on a stub `codegraph`.

## What it writes

The toolkit writes nothing.
The sync hook writes, in the worktree, only CodeGraph's own files in its `.codegraph/`, which the project's tracked `.codegraph/.gitignore` ignores: about 110 MB for a Conventioner worktree.
Its `codegraph` calls run with `CODEGRAPH_TELEMETRY=0` and `DO_NOT_TRACK=1`, so CodeGraph keeps no usage counts in `~/.codegraph/` and sends none, whatever the machine's telemetry setting.
It starts no daemon: the CLI's `init`, `index`, `sync` and `explore` leave none running.
It runs `init` without `--yes`, whose default would install git sync hooks where CodeGraph's file watching is off.
No MCP server (no `.mcp.json`) and no skill.

## What it is not

It is the trial's minimal form of the queued "CodeGraph in every worktree" task, which may later add CodeGraph's MCP server for workers, a registry key and indexing at `team-open`; the trial's result tells that task whether the wider rollout pays.

## Tests

`tests/toolkits/codegraph.test.mjs` checks the plugin's layout and runs the hook's command as Claude Code would, with `CLAUDE_PLUGIN_ROOT` set and a SessionStart event on stdin, on a stub `codegraph` that records its arguments: the banner for a builder and a reviewer with no `codegraph` call, and nothing for no `.codegraph/`, no `codegraph`, or a role other than builder and reviewer.
Where a real `codegraph` is on PATH it also runs the sync hook against it on a small project the test writes, building the index and then syncing an edit, and the banner beside it, and checks the banner and the sync name only subcommands the installed CLI has; on CI, which installs none, those cases skip.
`tests/team-worker.bats` checks that `--toolkit codegraph` adds the plugin directory and no MCP server, and that every role's settings run the sync hook.
