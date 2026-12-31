# {{task}} brief (planner): {{title}}

Path: {{path}}; you are the planner, and the report is the deliverable.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}` from `origin/{{base}}`.
Task directory: `{{task_dir}}/` in the worktree (excluded from git).

## Read first

- The high-level plan: `{{plan}}`.
{{read}}{{ui}}

## Deliver, in `{{task_dir}}/`

1. `report.md`: everything the plan's acceptance criteria ask for, citing the primary sources you used, with anything unverified marked as unverified.
2. `tickets/NN-<slug>.md` for the follow-up work, when the plan asks for it, each with `Blocked by:` and a `- [ ]` acceptance list.
   Keep each probe a ticket cites as text in `work/probes/`, and point what a probe's run leaves (a test's `TMPDIR`, a build) at `{{task_dir}}/tmp/`, beside `work/` and never inside it, so the task's archive keeps the probes at its close.
   The archive keeps no file over 1 MiB, no image, video or build output, and no directory holding over 200 files through its subdirectories, a bound `work/` takes as a whole, its probes and every file beside them counted (`archive_left_out` in `{{team_code}}/bin/lib/team.sh` is the list).
3. Audit your report's verdict by the `consult` skill, and put its `Consult:` line after the verdict.
{{> invented-examples}}
4. Report `done` with `report` `{{task_dir}}/report.md`.
{{> preferences}}

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Fanning a sweep out to forks: read `{{team_code}}/sops/fan-out.md` first.
A question whose evidence is on the web or in other people's repositories: choose the mode by the `research` skill's test, lead its swarm from this session when the test says swarm, and make its report your `report.md`.
Draw a question of looks by the `draw-options` skill before you ask it: write it to `{{worktree}}/{{task_dir}}/questions-<round>.md`, each question a line that opens `**Q<n>**`, its pictures all in one line of their own under it, `Pictures: <absolute path>, <absolute path>`, at most 10 to a question, and report a `question` with `text` that path.
Never read or print secrets (`.env` values, tokens).
Markdown: one sentence per line; never the em dash, use "-"; refer to Daniel with they/them.
