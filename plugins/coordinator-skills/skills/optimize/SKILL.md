---
name: optimize
description: Run an optimize task. Use only when Daniel's own message says optimize X, never on your own judgment.
---

# Run an optimize task

An optimize task makes X as good as it can be under a metric and a cost model Daniel approves before any build, and ends in a merged PR that adds or changes a written lower-bound proof under the project's `docs/proofs/`.
It runs as a feature task does, with four differences: it opens only on Daniel's own message, its plan carries a metric and a proof section, only Daniel approves its plan, and its PR merges only once the proof has an audit.
`team-open` holds the first, the plan template and `team-tickets --check` (on the spec's metric section) the second, the path's row in the lifecycle table (`bin/lib/lifecycle.json`) the third, and the merge gate's `proof_check` (`bin/lib/team.sh`) the fourth, so a step you skip is refused and never merges unseen.

## 1. Open on Daniel's own message

1. Take the message in which Daniel asks to optimize something: their message in `#coordinator`, or the `daniel_message` and `daniel_channel` of the assistant's hand-off, never another message of theirs and never one you read as an ask.
   A message that only mentions speed or cost is a question to put to Daniel, not an optimize task.
2. Name the project from their words (`team project --list`; ask when it fits several).
3. Run `team-open --daniel <message id> --channel <channel id> <project> optimize perf <slug> <title>`, with `--task T<n>` for a number Daniel knows.
   It reads the word back from Discord and refuses, with its reason, a message that is not Daniel's, is edited, is in another place, or already opened a task; on exit 75, open the task once there is room when the line says "no room to open a task", and for any other reason run it again.
   Nothing it refuses has taken a worktree or a number.

## 2. Fill the plan's sections

The new `tasks/T<n>/plan.md` holds `## Metric and cost model` and `## Proof` after `## Acceptance criteria` and before `## Not in scope`.
Fill both from Daniel's own words, leaving each comment's questions to the planner where their words do not answer them:

- The metric as Daniel named it: what is counted, in what unit, on what input.
- What they asked to make better, and the code it covers.
- The proof doc's path under `docs/proofs/`, which the planner may rename.

Post the plan's outline in the task's thread, as for any task.

## 3. The planner

Write the brief with `team-brief T<n> planner-feature --set-file read=<file>` (`planner-interview` when Daniel's answers are many, as the manual's step 2 says), and launch it with `team-worker T<n> planner <worktree> -- "Read your brief at <path>"`.
The brief carries the path's duties: the spec states the metric and the cost model exactly in a `## Metric and cost model` section, listing the metric, the model, the code and the `docs/proofs/` path in a code span.
When the planner's `done` has gone through `team-next`, run `team-tickets T<n> --check`: it refuses a spec whose section is missing, empty, doubled or naming no proof path, and a refusal goes back to the planner.

## 4. The plan ask

Only Daniel approves this plan: `team-log T<n> plan-approved by=coordinator` is refused, and the append guard refuses any `plan-approved` that is not `by=Daniel`; a hand-appended `by=Daniel` line is not proven Daniel's until the records are signed, so log it only on their own yes.
Put the plan to Daniel with `team ask T<n> plan --file <question> --attach <png>`, as the manual's step 3 does, and write the question so that it:

- quotes the spec's `## Metric and cost model` section whole, in Daniel's terms, since their yes is their acceptance of that metric and that model;
- says the approval is the merge word for the plan, names the `Parallel:` line's caps and lists `scope.txt`, as for a feature plan;
- names the machine-checked proof when the tickets hold one, with its cost and the install its tool needs by name with its sizes, as the plan's `## Proof` section gives them, and says that Daniel can strike it, which drops its ticket and the spec's mention of it;
- carries the consult's `Recommended:` line, since the `consult` skill applies to any plan put to Daniel.

Log their yes with `team-log T<n> plan-approved by=Daniel ask=<id> message=<id>`.
Until it is logged no builder is launched, and a changed plan needs the ask again.

## 5. The build

Build as a feature's: a builder per ticket from `team-tickets T<n>`, review and the fix rounds by `team-next`, the manual's steps 4 and 5.
The builder's brief carries the path's duties: the proof doc in the PR, in its fixed shape (metric, model, bound, measurement, gap, and the code it covers), checked by `team proof check`, and the reviewer's brief lists each proof the range touches, which the reviewer reads against the code.
A proof the plan did not call for, or a bound the work cannot reach, goes back to Daniel as a question and never into the doc as a plateau; a benchmark that stopped improving is not a proof.

## 6. The merge proof

Once the review passes, arm the checks wait as the manual's step 6 says, `team-next T<n> --ci` with Bash `run_in_background`.
While a proof is wanting it prints `merge proof: <PR url> at <head>: <problems>` in place of the merge line, logs nothing, and `team-merge` refuses the same problems before any effect.
There are two remedies, and the line says which:

1. **The audit is what is wanting** (no audit, a stale one for another version of the proof, or one whose claim or quote is not the head's bytes): the line says to write each packet with `team proof packet`.
   Write it for each proof the line names:
   - `git rev-parse <head>:<proof path>` in the project's checkout gives the blob, and `git show <head>:<proof path>` the file's bytes, which you write to a file of your own.
   - Run `team proof packet --task T<n> --path <proof path> --blob <blob> --file <that file> --head <head>`: its output is the fixed head, with the claim, the negation and the proof quoted whole as E1.
     Add the measurement's output as E2 and on, with its source, and a `Reasoning:` section; never change a line of the head, since the gate takes only that wording and a quote equal to the blob's bytes.
   - Audit the packet by the `consult` skill, as an audit consult, and never alone: a consult is a fresh consultant's judgment and its hook records it.
   - Run `team-next T<n> --ci` again.
     A new commit on the proof means a new blob, so audit again.
2. **The proof itself is what is wanting** (missing, misshapen, or covering a path the head lacks): the review passed a PR that lacks its proof, and the line says so.
   Write the problems to a file and launch the `rereview` brief the line gives, with that file as its `since`, to a fresh reviewer on the task's worktree: its findings go back to the builder in a round as any finding does, and the audit is written afresh at the new head.

An audit the consultant did not reach (a refused or broken consult) is no audit; run it again.

## 7. The merge ask

With every audit found, the merge line carries one `; proof <path>: audit <outcome>, weakest point: <text>` for each proof.

- A proof whose audit **holds**, on a plan whose default word holds: `team-next` prints `merge on the default word`, and you run `team-merge T<n>` and tell Daniel as for any task, naming each proof's bound, the measurement, the gap and the audit line.
- A **split** or **reversed** audit turns the default word's merge into a merge ask, adding `the audit of <path> is <outcome>, so the default word does not hold: <reason>`.
  Run `team-merge T<n>` once, which refuses and logs it, so the waiting list asks Daniel for the per-head word; ask nothing in the thread.
  With the merge line's notes, post in the thread the full PR URL and the proof beside the consultant's verdict, side by side: for each such proof, its bound, its measurement and gap, the consultant's claim and negation, the verdict, the weakest point, and the reason.
  Their word is their reading of the proof, and `team-merge` merges past a split or reversed audit only with it, but never past a missing or stale one.
- For any merge with an audit that holds that waits on Daniel's word, name each proof's bound, measurement, gap and audit line in the notes you post, since Daniel's yes covers the proof as much as the code.

Close as for any task, `team-close T<n>`, once the PR has merged.
A later change to code a proof covers meets the proof in its review's `## Proofs` list: it keeps the bound, or updates the proof and audits it again, and does with a `## Machine check` what that line says.
