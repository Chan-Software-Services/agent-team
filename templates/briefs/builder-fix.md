# {{task}} brief (builder): {{title}}

Path: {{path}}; you are the builder, then you deliver.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}` from `origin/{{base}}`.
Task directory: `{{task_dir}}/` in the worktree (excluded from git), for your spec, tickets and notes.

## Read first

- The high-level plan: `{{plan}}`.
{{read}}{{ui}}{{pick}}

## Do

1. When the task fixes a bug (its path is `bug` or its branch starts `fix/`), start with `/diagnosing-bugs`: reproduce the bug end to end, as its user meets it, before you change any code, and keep that reproduction as the fix's first failing test.
2. Write the spec and tickets yourself in `{{task_dir}}/` if the work needs more than one commit (a fix of one commit needs neither); a small fix needs one or two tickets at most, each a file `tickets/NN-<slug>.md` with one `Blocked by:` line, written `Blocked by: None` or `Blocked by: 01, 03` (the two-digit numbers of this task's tickets, nothing else on the line).
   `spec.md` has an `## Implementation Decisions` and a `## Testing Decisions` section, and these sections, which a planner's spec carries too and `team-tickets --check` requires; where they say to report `done`, a builder reports its `pr`:
{{> spec-sections}}
   Once they are written, and before your first commit, run `{{team_bin}}/team-tickets {{task}} --check` and fix each line it names.
{{> invented-examples}}
3. Commit types for this task: {{commits}}.
4. You are this task's one builder to the end: work through every ticket yourself and never report `ticket-done`; once all are built, deliver and report as the delivery section below says.

{{> delivery}}
{{> preferences}}

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
A choice the spec you write leaves open whose cost if wrong is above trivial (it would not be undone inside this task before its merge) goes to the coordinator as a `question` report, `<text> | options: ...`, before you take it, since its answer is logged as a ruling Daniel sees; take a trivial one yourself and name it in your spec's Implementation Decisions.
Draw a question of looks by the `draw-options` skill before you ask it (when your session has no such skill, report `need-toolkit` `look`): write it to `{{worktree}}/{{task_dir}}/questions-<round>.md`, each question a line that opens `**Q<n>**`, its pictures all in one line of their own under it, `Pictures: <absolute path>, <absolute path>`, at most 10 to a question, each look named by the skill's "Letters" and that name large on its picture, and report a `question` with `text` that path.
Never the em dash; refer to Daniel with they/them.
