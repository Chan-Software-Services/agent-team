# {{task}} brief (reviewer): review {{title}}

Path: {{path}}; you are the reviewer.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}`; review `origin/{{base}}...{{head}}`.
`origin/{{base}}` was fetched into the worktree's repository when this brief was written, and `{{head}}` with it when the repository lacked it, so read them there by those shas: your confinement refuses your own `git fetch`.
Run `git show` or `git log` with `--remerge-diff`, and `git merge-tree --write-tree`, as `{{team_code}}/bin/lib/git-tmp-objects <the words after git>`, since they make objects your confinement refuses in the shared git directory.
Task directory: `{{task_dir}}/` in the worktree: `spec.md`, `tickets/`, `build-notes/`.{{ui}}{{pick}}

## Instruction and settings files

{{instruction_files}}

On agent-team, a role prompt under `roles/` that the change grows by anything but a line Daniel approved for that prompt in a plan is `blocking` (`{{team_code}}/sops/coordinator-manual.md`, "What holds a cap down").

## Tests and dependencies

{{dropped_tests}}

An assertion, test or check the change loosens counts as dropped too (a wider match or tolerance, a test marked to fail, retry or run less, a check turned off), every commit on the branch included, whoever made it: name each dropped test and each loosening in `review.md` with the reason the change gives for it; one with no reason is **blocking**.

{{dependencies}}

Name each listed dependency in `review.md` with its version; one `spec.md` does not name is `blocking`: the builder removes it, or the PR records Daniel's decision to keep it.

## Proofs

{{proofs}}

## Files outside the approved scope

{{outside_scope}}

## GitHub checks

{{> wait}}

## Check, beyond what every review covers

{{checks}}
{{> review-rules}}

## Deliver

- Local checks: {{local_checks}}.
  Run them on `{{head}}` with `{{team_bin}}/team-checks {{project}} {{head}}`, which runs them as `team-merge` does, in a fresh shared clone checked out at that head, and say in `{{task_dir}}/review.md` whether it passed; a failure is **blocking**, and they set no GitHub status.
- Before its counts, `{{task_dir}}/review.md` holds a `## Not verified` section: each behaviour this change touches that neither your reading, a test, CI nor a check proved (on a platform CI does not run, against a real outside service or real data, or a step only Daniel can take), each with what would prove it, or the line `none`; it is no finding and moves no count.
- A fix you name beside a finding, and a test plan's expected result, is what the builder builds and the next review judges: name one, through the path the code already has for the case, never a choice beside a second place, field or rule that decides it, and check it as you check the change, against the states the code meets and the text it would make untrue; where you have not, name only the behaviour that must hold.
{{> guards}}
{{> review}}
{{> path}}
{{> preferences}}

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Never the em dash; refer to Daniel with they/them.
