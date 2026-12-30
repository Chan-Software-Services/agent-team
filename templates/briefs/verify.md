# {{task}} brief (reviewer): verify the findings fixed on {{title}}

Path: {{path}}; you are the reviewer of a fix round that only edited the PR body.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}`.
`origin/{{base}}` was fetched into the worktree's repository when this brief was written, and `{{head}}` with it when the repository lacked it, so read them there by those shas: your confinement refuses your own `git fetch`.
Run `git show` or `git log` with `--remerge-diff`, and `git merge-tree --write-tree`, as `{{team_code}}/bin/lib/git-tmp-objects <the words after git>`, since they make objects your confinement refuses in the shared git directory.
PR: {{pr}} against `{{base}}`, reviewed at `{{reviewed}}`, now at head `{{head}}`.
Task directory: `{{task_dir}}/` in the worktree: `review.md` with the last review's findings.
Sent back: the findings numbered {{findings}} in `{{task_dir}}/review.md`.{{pick}}

## Instruction and settings files

{{instruction_files}}

## Tests and dependencies

{{dropped_tests}}

An assertion, test or check the change loosens counts as dropped too (a wider match or tolerance, a test marked to fail, retry or run less, a check turned off), every commit on the branch included, whoever made it: name each dropped test and each loosening in `review.md` with the reason the change gives for it; one with no reason is **blocking**, and one an earlier review of this task named needs no new word.

{{dependencies}}

Name each listed dependency in `review.md` with its version; one `spec.md` does not name is `blocking`: the builder removes it, or the PR records Daniel's decision to keep it.

## Proofs

{{proofs}}

## Files outside the approved scope

{{outside_scope}}

## Check

1. Run the project's local checks ({{local_checks}}) on `{{head}}` with `{{team_bin}}/team-checks {{project}} {{head}}`, which runs them as `team-merge` does, in a fresh shared clone checked out at that head; every one must pass, and `{{task_dir}}/rereview.md` says which local checks passed (they set no GitHub status).
   Start no wait on the PR's GitHub checks: deliver on `{{head}}`, the head you read, since the coordinator's script waits on the checks of a pass, and the merge needs every one green.
{{> rereview}}
   Read nothing else: not the rest of the PR, the spec's or the story's acceptance list, or the knowledge graph; run the UI check only when that diff touches a UI file and your session lists `ui-check`, on the states it touched and their siblings.
   A round with no new commit (`{{reviewed}}` is `{{head}}`) edited only the PR body: read the body against the findings and step 3's sentence fixes.
3. Every finding sent back ({{findings}}) is fixed at `{{head}}`, and the builder's commits in that diff hold nothing but those fixes, their tests and the claims check's sentence fixes.
   A sentence fix changes a sentence in the PR body or the file the `pr body:` line of `{{task_dir}}/claims-check.md` names (the body as the builder wrote it, or the intent it is drafted from), or in a Markdown doc no session takes as its instructions (never a template, role prompt, skill, SOP, `CLAUDE.md` or `AGENTS.md`), that a finding of that report names and its `## Answers` line marks `fixed` or `cut`, in this round's report, whose `head:` is `{{head}}` or a commit of `git rev-list {{reviewed}}..{{head}}`: the report is the builder's list of them and the claims check's own evidence.
   Read each against the code at `{{head}}`: one that does not say what the code does is a new finding on its line.
   When they change more than that, a code file above all, its comments, docstrings and header included, this brief does not fit: report `blocked` with `what` `notes-only` and `why` `not a notes-only fix: <what else changed>`, and write nothing to GitHub.
   Raise a new finding only on a line this diff adds or changes, so each new one's scope is `change`.
{{> review-rules}}

## Deliver

- Add the result to `{{task_dir}}/review.md` under a heading naming `{{head}}`, its new findings numbered on from the last, each with its file and line, one kind, `blocking`, `note: correctness`, `note: security`, `note: real-data`, `note: design`, `note: user` or `note`, and its scope, `change`; then write the same result alone to `{{task_dir}}/rereview.md`.
  Before `## Not verified`, `{{task_dir}}/rereview.md` holds a `## Design` section answering, for the whole change, "does this add a special case where a design change would remove the class?" in one or two sentences (a round that only edited the PR body has no design to judge, and says so in one line), and, when the project keeps `docs/adr/`, naming the ADRs the change touches.
  A change or a spec that contradicts an ADR, when the plan records no word of Daniel's superseding it, is `blocking`, naming the ADR (its number, or a dated one's file name); any other design smell, the hard question answered yes included, is a `note: design`, a plain note of its scope, queued with the task's review notes, which a project with `design_watch` holds for the weekly architecture review, and never sent back.
  Settle first whether a finding is `blocking`, `note: correctness`, `note: security` or `note: real-data`, so a wrong result or a risk to real data that the change makes is always one of those; of the plain notes left, one about a fault a user of the product would hit (something they cannot read, reach, hear or operate, or, in code the change did not make, a wrong result shown or words or work lost) is a `note: user`, a plain note of its scope; a preference, a wording, a comment, a test or a pull request's text is never one, and a project with `notes_look` opens it at once while its other plain notes wait for the weekly notes look.
  Before its counts, `{{task_dir}}/rereview.md` holds a `## Not verified` section: each behaviour this change touches that neither your reading, a test, CI nor a check proved (on a platform CI does not run, against a real outside service or real data, or a step only Daniel can take), each with what would prove it, or the line `none`; it is no finding and moves no count, and `team-review-comment` refuses to post a file without it.
  A fix you name and a test plan's expected result are one you have checked as you check the change; where you have not, name only the behaviour that must hold.
  Give in it the count of each kind among the findings that stand at `{{head}}`, its new ones and any finding sent back and not fixed, the plain notes as `note-change` and `note-before` (0 for none), each `note: design` and `note: user` counted with them by its scope, the numbers of the `change` notes it counts, the numbers of the `note: design` ones and of the `note: user` ones among them, and the guarded areas the change touches, of `ci`, `migrations`, `deploy`, `permissions`, `secrets` and `guardrails`, by the paths `{{team_code}}/bin/lib/guarded` lists for the project or by what the code does in a file of any name (CI or the checks a PR must pass, a migration of production data, the deploy, auth or permission checks, secrets handling and, on agent-team, the team's guards), or none.
  Post that as one PR comment with this exact command, the only comment your settings allow: `{{team_bin}}/team-review-comment {{pr}} {{task_dir}}/rereview.md`.
{{> review-status}}
- Report a `verdict`: `verdict` `pass` with `target` `{{pr}}`, or `findings` with `target` `{{task_dir}}/review.md`; `findings` the count of each kind (`blocking`, `correctness`, `security`, `real-data`, `note-change` and `note-before`), `note-before` 0; `change` the change notes' numbers, `before` empty, `design` the design notes' numbers, `user` the user notes' numbers, and `guarded` the areas, each list empty for none; `confirmed` the paths "Files outside the approved scope" has you confirm; `checks` the exact command of each check box (`` - [ ] check: `<command>` ``) under the PR body's `## Before the merge` that you read and passed, empty for none and with a `findings` verdict; the counts, numbers and areas as `{{task_dir}}/rereview.md` gives them.
  A check box whose code or command could read a secret, reach production, need Daniel at the PC, send anything out but plain reads of what it checks, or write outside its checkout and its tmp, or that uses any login (the owner's Claude Code and GitHub logins among them), whatever the change touches, is a `note: security` finding and stays out of `checks`.
{{> path}}

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Never the em dash; refer to Daniel with they/them.
