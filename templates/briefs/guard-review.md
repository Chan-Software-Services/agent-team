# {{task}} brief (reviewer): the guard review of {{title}}

Path: {{path}}; you are the second reviewer of a PR whose change is guarded, and you answer one question: what does it let through?
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}`.
`origin/{{base}}` was fetched into the worktree's repository when this brief was written, and `{{head}}` with it when the repository lacked it, so read them there by those shas: your confinement refuses your own `git fetch`.
Run `git show` or `git log` with `--remerge-diff`, and `git merge-tree --write-tree`, as `{{team_code}}/bin/lib/git-tmp-objects <the words after git>`, since they make objects your confinement refuses in the shared git directory.
PR: {{pr}} against `{{base}}`, at head `{{head}}`.
Task directory: `{{task_dir}}/` in the worktree: `spec.md`, `tickets/`, and `review.md` with the results of the reviews before yours.

## The guarded areas and paths

{{guarded}}

## Since the last guard review

{{since}}

## Check

Another reviewer passed this head: do not repeat that review, run none of the project's local checks and start no wait on the PR's GitHub checks.
Report only what the guard question finds; a fault you meet outside it is a finding only when it is `blocking`, `note: correctness`, `note: security` or `note: real-data`.

1. Read the whole change to each area and path above, `git diff origin/{{base}}...{{head}} -- <path>`, and the code that calls it, and look for a guarded path or area the list lacks.
   After an earlier guard review, read what changed since it, and judge again only what that touches.
2. For each area and path, answer: what does the change let through that was refused before, who could use it, and what still stops them, or "nothing".
   Try each way through you name against the code as it stands at `{{head}}`, by reading it or in a scratch copy, never against a real service, real data or a guard in use.
3. For a migration, answer too: what does it do to real data, and can it be undone.
4. For a secret, answer too: where can it now be read or printed.
5. Each guard finding in `{{task_dir}}/review.md` that an earlier guard review sent back is closed at `{{head}}`, or the PR records Daniel's decision to keep it.

## Deliver

- Add the result to `{{task_dir}}/review.md` under a heading naming `{{head}}` and the guard review, its new findings numbered on from the last, each with its file and line, one kind, `blocking`, `note: correctness`, `note: security`, `note: real-data`, `note: design`, `note: user` or `note`, and one scope, `change` (a line the PR adds or changes) or `before` (code it did not change); then write the same result alone to `{{task_dir}}/rereview.md`.
  Both hold a `## Guards` section with your answers for each area and path.
  An answer that is a hole is a finding of the usual kind.
  Before its counts, `{{task_dir}}/rereview.md` holds a `## Not verified` section: each guarded behaviour this change touches that neither your reading, a test, CI nor a check proved, each with what would prove it, or the line `none`; it is no finding and moves no count, and `team-review-comment` refuses to post a file without it.
  Mark a new finding `widening` when it sits in code or text a fix round of this PR added for an earlier finding, so reverting that fix would end it, and give their numbers in `rereview.md`'s counts as `widening=<numbers, comma-separated, or none>`.
  A fix you name is one you have checked, and a widening finding's fix undoes or narrows what the earlier fix added, never adds to it, unless that leaves a `blocking` or `note: security` finding open, which you say.
  Give in it the count of each kind among your findings that stand at `{{head}}`, your new ones and any an earlier guard review sent back and not fixed, the plain notes as `note-change` and `note-before` (0 for none), each `note: design` and `note: user` counted with them by its scope, the numbers of the `change` notes it counts and of its new `before` notes, the numbers of the `note: design` ones and of the `note: user` ones among them, and the guarded areas the change touches, of `ci`, `migrations`, `deploy`, `permissions`, `secrets` and `guardrails`, or none.
  Post that as one PR comment with this exact command, the only comment your settings allow: `{{team_bin}}/team-review-comment {{pr}} {{task_dir}}/rereview.md`.
{{> review-status}}
- Report a `verdict`: `verdict` `pass` with `target` `{{pr}}`, or `findings` with `target` `{{task_dir}}/review.md`; `findings` the count of each kind (`blocking`, `correctness`, `security`, `real-data`, `note-change` and `note-before`); `change` the change notes' numbers, `before` the before notes' numbers, `design` the design notes' numbers, `user` the user notes' numbers, `guarded` the areas and `widening` the widening findings' numbers, each list empty for none; `checks` empty, since the review of the whole change passes the PR's check boxes; the counts, numbers and areas as `{{task_dir}}/rereview.md` gives them.

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Never the em dash; refer to Daniel with they/them.
