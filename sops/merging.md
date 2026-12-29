# SOP: merging on Daniel's word

Built by T186 (2026-11-02), to Daniel's standing order of 2026-11-01, and rebuilt by T276 (2026-11-12) on the approved plan.
T938 (2026-12-22) added the standing merge word, the carry through the branch's own commits, the circuit breaker and the one list of guarded heads.
`team-merge --help` is the exact reference for what each word holds the PR to, and `team-log --help` for each event's fields; this SOP says what the words are, how they are given and withdrawn, and what the coordinator does under each.

## The two words

A PR merges only through `team-merge T<n>` (`--pr <url>` for each PR of a task in two repos), and only on one of two words, each a ledger event of the task.
A step `team-merge`, `team-next` or `team-sweep` prints that says to run `team-merge T<n>` says `team-merge T<n> --pr <url>`, naming the PR it is about, in a task with more than one PR, or when the task's latest `pr` event is another URL's, since `team-merge T<n>` alone takes that event's PR (`merge_args` in `bin/lib/ledger.jq`).

| Word | Its event | Its fields | What it covers |
| - | - | - | - |
| Per head | `merge-approved` | `url`, `message`, `head`, and `item`, the waiting list's number Daniel answered by | One PR at the head Daniel's word named, through a merge of the base whose `rereview` passed, a clean one (`team-catch-up`), or the two in turn, and on agent-team through the branch's own commits under the carry's conditions |
| Default | `plan-approved`, withdrawn by `plan-approval-withdrawn` | `by` (`Daniel` or `coordinator`), Daniel's `ask` and `message`, and `plan` and `scope`, which `team-log` records itself; the withdrawal's `message` | The task's PRs, any head whose review passed, while the approval stands, the plan's files are unchanged and the default is not withdrawn for the task, its project or every project, a tripped circuit breaker included |

The per-head word is Daniel's word on one head; the default word is the task's approved plan, which needs no word at merge time.
Daniel's standing merge word is no third word for a PR: it only says that on agent-team the default word takes a plan the coordinator approved ("The standing word").
`merge_authority` in `bin/lib/ledger.jq` derives both from the ledger, once, for `team-merge` and for every reader that says what `team-merge` would do: `team-next`, `team-state`, `team-sweep` and `bin/lib/inbox-rules`.

## The order `team-merge` tries them

1. The per-head word, when a `merge-approved` names the PR's URL.
2. The default word, when none does, or when the per-head word does not hold for a reason of its own.

The first word that holds is the one merged on, and the `merged` event's `approval` says which: `head` or `default`.
A per-head word that holds never reads the default word, and one on an old head falls to the default word instead of hiding it.
A word that does not hold falls to the next only for its own reasons, never for the checks every merge gets: a red check refuses the merge whatever the word.

## What each word holds the PR to

Every merge, on either word, needs the checks every merge gets: the PR open, not a draft, not conflicting and on the project's base; no open box (a line starting `- [ ] `), a check box aside, from the first `## Before the merge word` line of the PR's body to the body's end; every required check present and passed on the head, none failing or pending (a check no merge waits on aside, see "The checks no merge waits on"); `agent-review` success on the head, which with the reviewer App on is the App's own check run on agent-team (see "agent-team behind the reviewer App") and on a project `bin/lib/review-app-repos` lists (see "Other projects behind the reviewer App"); no agent attribution line in its commits or its body; the built screen compared with Daniel's pick, for a PR that builds one ("What never merges on any word"); and the project's local checks passing on the head through `team-checks`.
No Markdown is read there: no later heading, fenced block or HTML block ends that section, and a `## Before the merge word` line opens it also where a fenced or HTML block quotes it.
A check box there is a check of the PR's own code, which `team-merge` runs on the word that merges the head: once every other condition of the merge holds, in a fresh detached worktree of exactly that head, ticking the box on a pass and merging nothing on a failure.
Its form is a line reading ``- [ ] check: `<command>` ``, or ticked, with any text after the closing backtick, and a tick is no proof of a run: the box is done only when the ledger holds a passing `pre-merge-check` of that command at that head.
The command is words joined by single spaces, each matching `^[A-Za-z0-9_./:=,@+%?&#~-]+$`, the first a relative path with no `..` part and no leading `/` or `-`, naming a file of the head's tree with mode `100755`: no environment assignment, quote, redirection or other shell syntax, and it runs through no shell.
It runs only when the review that stands for the head lists that exact command in its verdict's `checks`; else the merge is refused, and a `rereview` or a `verify` that lists it covers it.
It runs with the owner's environment only under Daniel's per-head word on the head that word names, or on one that adds only clean merges of the base to it.
It runs with a cleaned one with a fresh home under the default word, and on every other head a per-head word reaches, a carried word's among them, since Daniel has not seen what that head adds; there a check finds no login through its home or its environment (`team-merge --help` says what that environment does not hold).
A check that fails there under a per-head word stops the merge, and the refusal says to ask Daniel for the per-head word on that head with `team ask` in the task's thread, which gives the next run the owner's environment; the waiting list does not ask, since the word still stands.
Its log is under `${XDG_CACHE_HOME:-~/.cache}/agent-team/pre-merge/<task>/<head>/`, and a pass removes it.
Every other open box in that section is a step to do before the merge: once it is done, whoever runs `team-merge` ticks it in the body and runs it again, and the builder who wrote it never ticks it.

For the team's own code, the project whose primary checkout is the code checkout `team-merge` runs from, the checks every merge gets hold one more: the merge of the head into the base leaves every file that a hook in the base's settings runs where it is, still executable and still starting with `#!` if it did (`bin/lib/hook-paths removed`, which CI's `data` job runs too, on a pull request to `dev` and on a trial commit).
A session reads its hooks as it starts, so a PR that moves a hooked script leaves a shim at the old path that calls the new command, and a later PR removes the shim once every session started before the move has been relaunched.
A shim is `#!/usr/bin/env bash`, comment and blank lines, and the one line `exec "$(dirname "${BASH_SOURCE[0]}")/<path from its directory>" <words> "$@"`, each word plain (letters, digits and `_ . , : = @ % + / -`); under `bin/` it opens with a header comment, as every script there does.
It has to lead to a file the merge leaves runnable, and where the settings run the old script no more, to one their hooks now run: any other change to that script is refused, but for a symlink to such a file, or `exit 0` as the one line where the settings drop the hook and gain no command.
A hooked file that is no bash script takes no shim, so there it stays as it was or becomes such a symlink.
Once the code checkout has followed a merge that changed a settings file's hooks, `team-merge` names the coordinator, the assistant and the open tasks' workers that keep the old ones: the coordinator relaunches on a resume brief the workers that have work left and tells Daniel to relaunch itself and the assistant.

GitHub holds one more thing once `bin/lib/worker-login` names the worker login (`sops/machine-setup.md`, "What holds each base and `main`").
Where a base carries an update rule the worker login never bypasses, GitHub refuses a merge into it by a session's login, the worker login, so a PR merges only through `team-merge`, which runs on the owner login whatever session runs it.
On a queued base held with no update rule, since the merge queue cannot run under one, GitHub lets that login bring in only a pull request through the queue whose head carries the reviewer App's `agent-review`.

The per-head word needs Daniel's message read back from Discord, in the task's thread or `#coordinator`, from an author in `allowFrom`, sent no earlier than the head it names was first logged.
It holds for the PR at that head, or at one that adds only merges of the base since it, either with a passing review logged after the word, or made by `team-catch-up` from a head whose latest review is a pass logged after the word (git showing it adds only clean merges of the base to that head), or each clean (a merge of the base whose tree is `git merge-tree`'s of its parents, as `team-catch-up` makes it) with no review logged after the word that found something.

On agent-team with the reviewer App on, the word also carries to a head that holds the word's head and adds commits of the branch's own, when all of these hold:

- every merge commit since the word's head that the base does not hold is a merge of the base;
- the latest review of the new head passed, was logged after the word and named no guarded area, the latest review of the word's head passed and named none either, and no review of the task, before the word or after it, counted a security or real-data finding or left out its counts (`carry_review_reasons` in `bin/lib/ledger.jq`);
- a head `team-catch-up` made, standing on the review of the head it was made from, adds only clean merges of the base to that head;
- neither the PR's files at the new head nor the paths the PR changed at the word's head, each rename's old path too, are on the short list;
- the default word is not off for the task: no withdrawal covers it and no trip of the circuit breaker stands;
- every audit of the proofs the PR carries holds, since a carried word is not Daniel's reading of the new head's proofs.

So a force-push or a rebase, which drops the word's head from the new one, a merge of a branch other than the base and a new guarded path each end the word.
On another project, or with the reviewer App off, a commit of the branch's own ends it.
A head that holds the word's head but that the word does not carry to is refused with each reason, ending "the head moved past Daniel's word with <commit>: ask again"; one that dropped it is refused with "the head <head7> does not hold <word7>, the head Daniel's word named: ask again".
When a per-head word does not hold and the default word does not either, a `team-merge` run without `--holds` appends `merge-word-refused` (`word` `carried`) once for the head, on any project and at any head, so every reader then asks for the PR.
It logs none for a word the ledger already shows voided or deferred, nor after a circuit breaker trip that could not be appended.
A reason that cannot be told now, such as a failed fetch, is not logged, and when no reason can be told now `team-merge` says to run it again.
A merge on a carried word logs `approval` `head` and `carried`, the word's head.

The default word, the unattended one, needs:

- the task's plan approval standing: its latest `plan-approved` or `plan-approval-withdrawn` an approval (`plan_approval` in `bin/lib/ledger.jq`);
- on agent-team, the approval Daniel's, or the coordinator's while Daniel's standing merge word stands ("The standing word"), and never a legacy one;
- the default not withdrawn for the task, its project or every project, no trip of the circuit breaker standing, and a giving back that decides it read back from Discord (see "Withdrawing and giving back the default word");
- the plan's files hashing as the approval recorded them (`plan_files` in `bin/lib/team.sh`), each one that differs, is new or is gone named: "the plan changed since its approval at <ts> (<files>): approve it again", but for a `spec.md` the approval did not name that a small task's builder wrote for itself (`builders_own_spec` in `bin/lib/ledger.jq`);
- for an approval of Daniel's, their message sent no earlier than the ask it answers, read back from Discord in the task's thread or `#coordinator`, from an author in `allowFrom`;
- the PR from the task's own branch for the project;
- the latest review of the head passed and logged `guarded` naming none of the six areas, where a head `team-catch-up` made (its `caught-up` event) and no review names stands on the review of the head it was made from, once git shows it adds only clean merges of the base to it;
- no review of the task counted a security or real-data finding, fixed or not, or left out its finding counts;
- GitHub's paged list of the PR's files read in full, every changed path within the approval's `scope` when it has one, and no changed path (or a rename's old path) on the short list for the PR's project.
- for a task whose deliverable is `pr-with-proof`, or whose PR changes a `docs/proofs/*.md` file, every proof passing `proof_check` in `bin/lib/team.sh` with an audit that holds: a split or reversed audit (`stronger: neither` or `negation`) leaves the default word unmet, with "the waiting list asks Daniel for the per-head word; post the proof and the consultant's verdict side by side in the task's thread with the merge line's notes", and `team-next T<n> --ci` prints a merge ask carrying the audit line instead of the default word's merge.

A legacy approval, a `plan-approved` logged before T276 with no `plan`, has no hash to compare and no scope, and reads as the coordinator's whatever its `by` says.

For agent-team, the team's own project (`own_project` in `bin/lib/team.sh`: by name, by its path being the code checkout, or by its repo being the code checkout's origin), the default word needs more, as "agent-team behind the reviewer App" says; while the App is off it has one reason, "the team's own project merges unattended only behind the reviewer App's check, which is not set up", and `team-merge` reads nothing more for it, so its PRs merge on the per-head word alone.

The readers judge the default word on the ledger (`team-state` adding GitHub's branch and files, `team-next` the proofs' audits), so they can offer a merge that `team-merge` then refuses for what only it can see.
When the ledger shows the default word holding for the PR at its head and `team-merge` refuses it for a reason that can be told now (the short list, the scope, the plan's files, the branch, a catch-up head, the reviewer App's pin, a proof audit or a giving back that does not read back), it appends `merge-word-refused` (`word` `default`) once for the head, on every project, or, for a standing word that does not read back, `merge-delegation-withdrawn` in its place, so every reader then asks for the PR.
A new head ends that refusal, as does a later `plan-approved` or `branch-renamed` of the task, a `merge-delegated`, or a `merge-default-restored` covering the PR (`default_refusal` in `bin/lib/ledger.jq`).

## The checks no merge waits on

`bin/lib/advisory-checks` names the checks of the team's own project that block nothing: today `rust-paths` and `rust-macos`, the jobs of `.github/workflows/rust-macos.yml`, and `rust-macos-rerun`, the job of `.github/workflows/rust-macos-rerun.yml`, which reruns once a run of the first workflow whose `rust-macos` no runner took.
`rust-macos.yml` runs on every PR to `dev` and to `main`, on every merge queue's trial commit and by hand: `rust-macos` passes from a Linux runner when `rust-paths` answers that no Rust path changed, and else, by hand too, runs the Rust check on macOS.
The list also names every check of `.github/workflows/comment-check-release.yml`, which publishes the comment checker on a push to `dev` that changes it or `Cargo.lock`, and by hand: two of its builds run on macOS, and its checks land on `dev`'s tip, the head of a release pull request.
It names `guide-pages` too, the job of `.github/workflows/guide-pages.yml`, which serves the guide from `dev` and runs on a push to `dev` that changes `docs/guide/`, and by hand.

- No merge waits on one, red or pending: `team-merge`, `team-catch-up` and, through `team-merge --holds`, `team-land` leave it out of the checks they hold a head to, and `team-ci-wait` neither waits on it nor fails on it, on a head or on a trial commit.
  `rust-macos` reports on every head and trial commit, so requiring it is a settings change alone; `rust-paths`, which only chooses its runner, is never to be required.
  Once it is required, a `rust-macos` that reads skipped is no pass, though GitHub counts it as one: its run was cancelled, and is to be rerun (`gh run rerun <id> --repo <owner>/<name>`).
- A name the project's `required_checks`, the PR's server-required checks or the base's rules require is never left out of a merge's checks, and no other project's check of the name is.
  `team-ci-wait` counts the project's `required_checks`, and the base's rules once a read of them has succeeded, on a head and with `--merge-group`, so only a PR's head's `--look`, which reads no rules, or a wait whose every read of them failed passes over a name only the rules require, which `team-merge` still holds.
- A red one is a finding fixed in the background: the coordinator opens a task of its own for it, and it never holds the PR that showed it, nor becomes a round of that PR's builder.
  A `rust-macos` that is red because no runner took its job, which the run's annotation says (`gh run view <id> --repo <owner>/<name>`), is no finding in the code.
  `rust-macos-rerun` reruns such a first attempt once, and the header of `.github/workflows/rust-macos-rerun.yml` says when it does not; one whose rerun failed, or whose rerun no runner took either, stays as it ended.
- The coordinator reads it in `team-next T<n> --ci`'s merge line, as `team-ci-wait`'s passing or pending end names it too; for one that line said was still running, the coordinator reads its end later with `gh run list --repo <owner>/<name> --workflow <its workflow file>`, which lists that workflow's runs.
- Changing the list is a PR on this repository: the list is code, on the short list as a guardrail.

## Through the merge queue

On a base whose rules have a merge queue (`queue` in `base_rules` of `bin/lib/team.sh`), GitHub merges only what its queue built and checked, so `team-merge` lands the PR through the queue in place of `gh pr merge`.

- The words and the checks every merge gets are the same, with two more: the project's `merge_method` is `merge`, and the PR's queue entry can be read.
  A PR only behind its base needs no catch-up there: the queue merges it onto what is ahead of it, `team-next T<n> --ci` prints the merge line for it as for a PR up to date, and `team-catch-up` refuses it, naming `team-merge`; a PR that conflicts still takes the `builder-merge-base` round.
  A head that lacks a check the base newly requires is caught up there all the same, as "What the coordinator does" says, since `team-merge` queues no head lacking a required check.
  Its refusal says so: on a head behind its base, each missing required check ends with the step to run `team-catch-up T<n>`, unless a required `agent-review` is missing too, for which `team-catch-up` refuses the head.
- CodeQL on a trial commit: the code scanning roll-up `CodeQL`, which GitHub Advanced Security posts, appears only on a pull request, never on a trial commit, so a queued base where CodeQL runs requires its CodeQL workflow's own `Analyze (<language>)` checks in its place, which the workflow runs on `merge_group`, and holds a PR with a new alert out of the queue by its ruleset's `code_scanning` rule.
  That workflow is CodeQL's advanced setup, so the repository's default setup is off, since it runs nothing on a trial commit and refuses the workflow's uploads.
  agent-team runs no CodeQL, so its queue requires its CI's six checks and `agent-review` alone.
- The queue's settings, the same on every queued base and on the drill's scratch repository: the merge method `MERGE`, the grouping `ALLGREEN`, and at most 2 entries built and 5 merged at once.
  A queued base has a minimum of 3 with a wait of 15 minutes and a check timeout of 240 minutes, while the drill's scratch repository has a minimum of 1 with no wait and a check timeout of 120 minutes.
  - `ALLGREEN`, since `team-land` proves and posts `agent-review` on each entry's own trial commit and waits on its checks, so every entry must pass on its own commit, where `HEADGREEN` would land one whose own commit failed.
  - 2 built, since the organization's GitHub Free plan runs 20 jobs at once across all its repositories and one Conventioner trial commit asks for 19, so a third trial built at once only waits for runners while each failure ahead of it rebuilds it.
  - 5 merged, since the team merges in bursts while Daniel waits on fixes, so several green entries land together.
- `team-merge` logs `queued` (`url`, `head`, `project`) and runs `team-land --task T<n>`, which enqueues the PR at the reviewed head (GraphQL's `enqueuePullRequest` with `expectedHeadOid`, never `gh pr merge`, which would turn auto-merge on), posts `agent-review` on each trial commit the queue builds for it, and waits on that commit's checks with `team-ci-wait --merge-group`.
- The proof on a trial commit (`queue_commit_problems` in `bin/lib/team.sh`): `agent-review` is posted there only when the commit is the head commit of the PR's queue entry as GitHub answers at the call, the entry not `UNMERGEABLE`; it has exactly two parents, the second the PR's head and the first a commit holding the entry's base; its tree is `git merge-tree`'s clean merge of the two, made as GitHub makes it, with no merge driver the project's checkout or the user's git configuration registers (`host_merge` there), so a path a project merges with a driver of its own is merged as text; and the head's latest review passed, with, where the App posts, the App's own `agent-review` success on the head.
  So what the queue lands is the reviewed head merged cleanly onto what was ahead of it, which is what a clean `team-catch-up` claims on a base with no queue.
  A trial commit the poster refuses (its exit 1), the entry read again and still on it, has the PR taken out of the queue by `team-land`, which ends `dequeued`; what could not be read or posted now (exit 75) is tried again at each look.
- A trial commit `team-land` cannot mark is said, since it holds the PR and every PR behind it until the queue's check timeout.
  Each look that did not end in a post is one line of the PR's look log, `~/.local/state/agent-team/merge/land/<owner>/<name>/<n>.log`: the time, the trial commit, the step (`hold` or `post`), the exit and the reason line.
  As a run starts, it cuts the PR's log to its last 1000 lines and removes every look log untouched for 30 days.
  Once the same trial commit has stood unmarked with one reason for 10 minutes of looks, `team-land` takes one look at its other checks (`team-ci-wait --merge-group <trial> --look --no-agent-review`), says so once in the task's thread with `team post`, and logs `trial-unmarked` (`url`, `head`, `trial`, `reason`, `since`, `checks`: `passed`, `pending`, `failed` or `unknown`); while they were logged pending or unknown it looks again at each unmarked look, with one read, and logs `trial-unmarked` once more, with no post, when they first show passed.
  Its next post on any trial commit logs `trial-marked`, which ends them.
- A merge that no longer holds leaves the queue, since a trial commit that carries `agent-review` lands whatever a later run says.
  Before each trial commit's `agent-review`, `team-land` has `team-merge T<n> --pr <url> --holds <head>` judge the word and the checks again, the local checks aside and the PR's own checks not run, one not yet passed on that head refused: a merge that does not hold (the default word withdrawn, a later review with findings, a per-head word that no longer reads back) takes the PR out of the queue with GraphQL's `dequeuePullRequest` and ends `dequeued` with the reasons, and one that cannot be told now (GitHub unread, the plan's files unread) posts nothing and is held again at each look.
  A conflict GitHub has not worked out (`mergeable` UNKNOWN) is no reason for a PR in the queue, since GitHub does not work it out again for a PR that stands in the queue when its base moves: the queue is the proof there, unless the entry is `UNMERGEABLE`, which is a merge that does not hold; a conflict GitHub did work out refuses wherever the PR stands.
  A `team-merge T<n>` that refuses a PR in the queue takes it out the same way and logs `dequeued`, unless every reason is one that cannot be told now: GitHub unread, the plan's files unread, the head not fetched for the local checks or for the hooks check, or local checks that could not run (`team-checks` exit 75).
  Every other reason takes it out, a Discord message that does not read back among them, which fails closed at the cost of a second enqueue.
  When that run takes the PR out while another `team-merge` waits on it, the waiting run ends on the drop and logs no second `dequeued`, unless `team-land` names failures on the trial commit, which its own `dequeued` then carries.
  A withdrawal logged after a trial commit got its `agent-review` is not seen until the next trial commit or the next `team-merge T<n>`, so after withdrawing a word for a queued PR the coordinator runs `team-merge T<n>`, which takes it out.
- `team-land` is the landing alone and holds no word of its own, so the coordinator never runs it: `coordinator.settings.json` denies its Bash call of it, and `team guard fence` blocks it on a machine that lost the lease, as it blocks `team-merge`; `team-merge` and the drill start it themselves.
- The run may run the PR's own checks and ends when the queue does, so the coordinator always runs `team-merge T<n>` with Bash `run_in_background`.
- Several PRs ready at once each get their own `team-merge T<n>` at once, each in its own background call, never a chain: the queue builds two entries and merges up to five together, and an entry in the queue gets its `agent-review` only from its own run.
  The runs share the code checkout safely: each copies the checkout's `bin/` at its start, under a shared hold of `~/.local/state/agent-team/merge/code-follow.lock`, and runs from the copy, so a landing runs none of the scripts the checkout's moves change; the `team` and `teamd` binaries it calls stay the checkout's.
  The checkout's fast-forward waits for that lock exclusive, which a run holds while it copies, checks, merges and logs but not while it lands, so the checkout follows the base as each run that merged its project ends, or the next run to end when the follow was left due, whatever is landing meanwhile; a run started while it follows waits for the follow.
  - Merged: `merged` is logged with the queue's merge commit, and the story, the posts and the code checkout's fast-forward follow as after any merge.
  - Merged over a failure: the queue merges a PR whose own trial commit failed a check when another entry's group, built beside it, passed and GitHub merged them together.
    `team-land` then ends `merged` with a `reason` that begins `merged-over-failure:` and `failed` naming the jobs, and prints each with its link, which holds the run; `team-merge` logs `merged` as for any merge and says the same at once and again as its run ends, so a background run's last lines show it.
    A check that failed only after the look that saw the merge is not reported, and a job not completed at that look (queued, stuck or not yet listed) is no failure and is not named, so a green merge there is still read on the base's own run.
    A red check has reached the base: the coordinator opens a fix task for it at once, never leaving it for the next merge to show.
  - Dropped: `dequeued` is logged (`url`, `head`, `reason`, and `failed`, the failures `team-ci-wait` classed on the trial commit), and it exits 1 naming the next step: when a job had not completed (`infrastructure` of kind `queued`, `stuck` or `missing`) and no failure is `rules`, whatever else is listed, or GitHub's reason is `checks_timed_out` (the queue's check timeout) with no failure of the PR's own, and in either case no failure is `rules`, that the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of the repository's merge queue while the backlog stands, and run `team-merge T<n>` again once they say the runners are back, ending as `team-next T<n> --ci`'s infrastructure end does, since a plain run again meets the same wait (the runner backlog, which `runner_backlog` in `bin/lib/ledger.jq` alone defines, its step `runner_step`); else for a failure of the PR's own, the `builder-merge-base` brief and then a `rereview`, the coordinator sending the builder each failed check and its link, since the trial merge failed what the head passed, even beside a `rules` failure, since the queue cancels the rest of a trial commit it gives up, so a roll-up whose shards it cancelled reads as the rules' once no run is open, and a rules gap that is real shows alone on the round's new head; else for a `rules` failure, to run `team-doctor` (its `merge queue` line), fix the workflow's `merge_group` trigger or ask Daniel to change the repository's ruleset, then run `team-merge T<n>` again (for a check the project's `required_checks` alone require, to fix the workflow's trigger or those `required_checks` in the registry), since the trial merge cannot be judged until every required check runs there; otherwise `team-merge T<n>` again once what dropped it is fixed.
    `team-ci-wait --merge-group` reads the base's rules once at its start and holds every check they require but `agent-review`, which `team-land` posts itself, beside the registry's `required_checks`, as the checks wait on a PR's head does (below); a read that fails is said on one line, which `team-land` prints under the wait's result, and it holds the registry's alone, never reading the rules again.
    A check it holds that no check of the trial commit lists once the reading has stood for the settle, 2 minutes of looks with no new check listed, is a failure of class `rules`, never the PR's own, also beside a check that failed, and its classes sort `pr`, `rules`, `infrastructure`, `rollup`.
    While a workflow run of the trial commit is still open (queued, waiting or in progress), such a check is `infrastructure` instead, since GitHub lists a job only once the jobs it needs have run: a roll-up such as Conventioner's `e2e`, whose shards wait for a runner, is listed nowhere until they run, and its run may yet make it.
    GitHub names no job it has not listed, so any open run of the trial commit counts: a check no workflow makes there reads as `infrastructure` too while another run is open, and is a `rules` failure only on a trial commit whose runs all completed.
    Each `rules` failure carries its `source`: `rules` when the base's rules require the check, else `required_checks`, the project's alone.
    A wait that ends with any `rules` failure, whatever else failed, has `team-land` take the PR out of the queue at once, rather than leave it to the check's timeout, and end it `dequeued` with the reason "<names> never reported on the trial commit, which <base>'s rules require" (or "which the project's required_checks require", a clause for each source), never enqueuing it again.
    A drop whose failures are all infrastructure is enqueued once more by `team-land` before it counts as dropped.
    A drop of any class leaves Daniel's per-head word and the default word standing on the same head, since `merge_authority` in `bin/lib/ledger.jq` reads no queue event: what the drop changes is the next step, never the word.
    The coordinator learns of a drop from `team-merge`'s exit and `team-sweep`'s finding, and tells Daniel of a `rules` one whose check the base's rules require, since its fix is their ruleset or a workflow, and of a runner backlog, since they may raise the queue's check timeout and say when the runners are back.
  - Still queued at `team-land`'s deadline of 4 hours, or with the team holding offline: it exits 75; run it again to go on waiting.
    Nothing more is logged while the PR, read again, is in the queue; one in no queue and not merged is logged `dequeued`, as it is after a `team-land` that refused or gave no result, so a `queued` never stands for a PR known to be in no queue.
- The lock and the resume: `team-merge` holds `~/.local/state/agent-team/merge/T<n>.lock` while it lands, taken after the local checks and the PR's own checks, and let go once `merged` or `dequeued` is logged, and a second run meanwhile says "team-merge is already landing <url> (pid <n>)" and exits 0.
  When the task's latest `queued`, `dequeued` or `merged` of the PR is a `queued`, the run takes the lock as it starts, so it counts as waiting through its reads of GitHub, its local checks and the PR's own checks, and lets it go once `merged` is logged or as it ends; a run that finds it held then tries again before the local checks, since the holder may have ended with the PR still queued.
  The local checks, the PR's own checks, `team-merge`'s fetches of the PR's branches, those of the `--holds` run under `team-land` included, and the fetch that proves a trial commit before `agent-review` goes on it are not given the lock, so a process one of them leaves behind never holds it.
  Under the lock it reads the task's events again, so a `merged` another run logged meanwhile is not logged twice, and a `dequeued` another run logged meanwhile is followed by a new `queued` before the PR is enqueued.
  Run again on a PR already in the queue, it holds the word and the checks again, logs no second `queued` and goes on waiting; run on a PR GitHub shows merged at the head its standing `queued` names, which the queue landed while nothing waited, it logs the `merged`.
- The readers: `team-state` shows "in the merge queue since <ts>" with whether a `team-merge` waits on it; `team-sweep` raises no `merge-due` for a queued PR, `queue-wait` for one whose lock no process holds, to run `team-merge T<n>` again (it reads the `queued` events, then the locks, then the ledger again, so a `queued` logged while it reads the locks is judged at the next look), and `trial-unmarked` for one whose latest `trial-unmarked` since its `queued` says the trial commit passed every other check, with no `trial-marked` since, to fix what its reason names; the inbox leaves a queued PR out of the PRs ready to merge.
  A `queued` stands only for its head: once the task logs another head, by a `pr` event of the PR or by any review of the task, a push having dropped it from the queue, every reader takes it as in no queue.
  A `queued` whose PR is found merged at another head than it names is ended by a `dequeued` of the head the `queued` names at the next `team-merge T<n>`, which refuses the PR as merged.
  A PR dropped for a failure of its own on the trial merge, whatever else failed, until a `pr` event of it or a review of the task follows, is `team-sweep`'s `trial-failed`, never `merge-due`, is left out of the inbox's PRs ready to merge, and `team-next T<n> --ci` prints the `builder-merge-base` step for it in place of the merge line.
  A PR dropped for a `rules` failure and none of its own, until a `queued`, a `pr` event of it or a review of the task follows (`queue_state`'s `rules_due` in `bin/lib/ledger.jq`), is `team-sweep`'s `trial-rules`, to run `team-doctor`, tell Daniel and run `team-merge T<n>` once the rules or the workflow are fixed (for a check the project's `required_checks` alone require, once they or the workflow are), never `merge-due` or `trial-failed`, is left out of the inbox's PRs ready to merge, and `team-next T<n> --ci` prints `team-merge`'s rules step for it, its line starting `merge rules:`, in place of the merge line, and no merge-base or catch-up step.
  A PR dropped for a runner backlog, until a `queued`, a `pr` event of it or a review of the task follows (`queue_state`'s `runners_due`), keeps its `merge-due` while the default word holds, which then says the queue dropped it and names `team-merge`'s runners step, and `team-next T<n> --ci` prints that step, its line starting `merge runners:`, in place of the merge line, a merge-base step coming first, and the merge line staying after a `team-catch-up` line, for the merge it makes.
- `team-doctor`'s `merge queue` line holds each queued base's rules to this, naming the first problem of each base: the queue's merge method not the registry's, the strict rule on, classic protection left beside the ruleset, the roll-up `CodeQL` required (from GitHub Advanced Security, integration 57789, or from no integration), which never posts on a trial commit, a required `Analyze (<language>)` check while the repository's CodeQL default setup is configured (read on the owner login only for such a base), and on agent-team and each project the App posts for `agent-review` not pinned to the App.
  Each fix is Daniel's step 6 below on the repository, but a listed project's missing pin, whose fix is step 3 of "Other projects behind the reviewer App"; a base's rules or a default setup that cannot be read fails it too, with the `github login` line's fix.
  It passes naming each queued project with its queue's settings, as "conventioner (dev on Chan-Software-Services/Conventioner: merge, build 2, merge 5, timeout 240 min)", each project the App posts for adding the App's pin.
- `tests/merge-queue-drill` proves the path on a scratch repository (`sops/drills.md`, the merge queue drill), which is run before a base first gets a queue.

## The plan approval

- Daniel approves a plan through the plan ask, which lists `scope.txt` and says the approval is the merge word, and the coordinator logs their yes with `team-log T<n> plan-approved by=Daniel ask=<id> message=<id>`.
- The coordinator approves a small plan itself with `team-log T<n> plan-approved by=coordinator`; on a product project that is the merge word, and on agent-team it is one only while Daniel's standing merge word stands, and else starts the build alone.
  It logs its ruling on the plan first, `team-log T<n> ruling on=plan`, since `team-log` refuses its approval with no such ruling since the task's latest approval or withdrawal.
- `team-log` records what was approved itself, never from the command line: `plan`, each of `tasks/T<n>/plan.md` in the team home, and `spec.md` and `scope.txt` in the task directory of the worktree of the task's first project, each that exists there, to its sha256; and `scope`, `scope.txt`'s non-blank lines, each a clean repository path, a directory ending in `/`.
- `team-log` refuses a `by` but the two, Daniel's approval with no `ask` or `message`, an ask the task never logged or a message sent before it, the coordinator's with either, a closed task, no `plan.md`, a task whose first project's worktree is not a directory on this machine, since its `spec.md` and `scope.txt` could not be hashed, and a second approval whose `by` and `plan` equal the one standing.
- Once any of the files changes after the approval, a small task's builder's own new `spec.md` aside, the default word lapses, and `team-merge` names each file, until the plan is approved again, which the coordinator may do itself once it has read the change, where its approval is a merge word.
  A worktree that is not on this machine reads as a changed plan, so the merge runs on the machine that holds it.
- Daniel withdraws a task's plan approval with a message, logged `team-log T<n> plan-approval-withdrawn message=<id>`, which `team-log` refuses when no approval stands: it stops the task's build, every hand-off of `team-next` and every builder or reviewer launch of `team-worker` refused naming it, and the default word with it, until Daniel approves the plan again, since `team-log` then refuses the coordinator's approval.
  It is a separate act from withdrawing the default word, which stops merges alone.

## The short list

- `bin/lib/guarded` holds what still comes back to Daniel for the per-head word when a PR would merge on the default word or on a carried word; `team-merge` reads it from its own checkout, so a PR cannot loosen its own check.
- Its six areas, in its order: `ci`, `migrations`, `deploy`, `permissions`, `secrets` and `guardrails` (`guarded_areas` in `bin/lib/ledger.jq`).
- A line's area may be followed by `@<project>`, the registry name of the one project it applies to (Conventioner's auth code is `permissions@conventioner`), or `@own`, the team's own project (every agent-team line is `guardrails@own`); a line with no `@` applies to every project.
- Each pattern is matched case-insensitively against the whole path, and again with its camelCase humps split off, each rename's old path too.
- Test configs, `scripts/`, dependencies, the agents' instruction files and names that merely hold an auth word are left off on purpose; the reviewer still names an area by what the code does, in a file of any name, and a review naming one of the six holds the PR back.
- A review logged before T276 that names the retired areas `dependencies` or `settings` holds nothing back.
- A project whose auth code moves to a file of another name has it added to the list by an agent-team PR.

## Withdrawing and giving back the default word

- Daniel withdraws the default word in one message, in `#coordinator` or a task's thread, for one task, one project or every project, and gives it back the same way.
- The coordinator logs the withdrawal, a `merge-default-withdrawn`, with `team-log T<n> merge-default-withdrawn scope=<task|project|all> message=<id> channel=<id>`, and the giving back, a `merge-default-restored`, with `team-log T<n> merge-default-restored scope=<task|project|all> message=<id> channel=<id>`.
- `scope=task` covers the PRs of the task it is logged under; a registered project's name, every task's PRs in that project; `all`, every project.
- `T<n>` is the task in whose thread Daniel said it, or, said in `#coordinator`, the task it came up in or any open task; `channel` is where the message is.
- For a PR, the latest of the two kinds and the circuit breaker's trip (`merge-breaker-tripped`) whose scope covers it decides, over the whole ledger, and the default stands unless that is a withdrawal or a trip.
  So a giving back of `all` gives back every task and project withdrawn by name before it, and a withdrawal of `all` withdraws every project, whatever was given back before; to give back all but one project, give back `all`, then withdraw that one.
- A withdrawal holds whatever message it names, since it only stops merges: `team-merge` never reads it back.
- A withdrawal also ends the carry of a per-head word through the branch's own commits, and leaves a per-head word at its own head whole.
- A giving back holds only when Discord shows its message from an author in `allowFrom`, in `#coordinator` or the thread of the task it was logged under; while the latest event that covers a PR is a giving back that does not read back, the default word does not hold for it.
- `team-log` refuses a scope that is neither `task`, `all` nor a registered project, `task` on a closed task, a message or channel that is no Discord id, a channel that is neither `#coordinator`'s nor the task's latest thread, and a giving back when no PR it covers has a withdrawal or a trip as its latest covering event; a second withdrawal is logged, since it is harmless.
- `team project --check` refuses a project named `task`, `all` or `own`.
- Nothing checks what Daniel's message says, so the coordinator logs only a message that withdraws or gives back the default word, and asks in one line when it leaves the scope unclear.

## The standing word

Daniel's standing merge word is one message of theirs in `#coordinator`: from then on, a plan the coordinator approved counts as the default word on agent-team, the team's own project, as Daniel's own plan approval does.
It moves nothing guarded: the plan's files and scope, the short list, the review's areas and findings, the reviewer App's check and pin and the checks every merge gets hold as for Daniel's approval.
It changes nothing on another project, or while the reviewer App is off.

- The coordinator logs it with `team-log T<n> merge-delegated message=<id> channel=<id>`, which goes to `team word log`: `teamd` reads the message back as Daniel's and unedited in `#coordinator` and appends `merge-delegated`.
- `T<n>` is the task it came up in or any task the ledger holds; every reader reads the word over the whole ledger.
- `team-log` refuses it outside `#coordinator`, with an id that is no Discord id, or while a standing word stands.
- It stands while the latest `merge-delegated` or `merge-delegation-withdrawn` of the whole ledger is a `merge-delegated`, so a new message gives it again after a withdrawal.
- Daniel withdraws it with one message, in `#coordinator` or a task's thread, logged `team-log T<n> merge-delegation-withdrawn message=<id> channel=<id>`, `T<n>` being that thread's task for a message in one, appended at once and never read back, so stopping never waits on Discord.
- `team-log` refuses a withdrawal when no standing word stands, or whose channel is neither `#coordinator`'s nor the task's latest thread.
- Nothing checks what the message says, so the coordinator logs only a message that gives or withdraws the standing word.
- `team-merge` reads the message back at each merge that rests on it.
  A word that does not read back (not Daniel's, edited, deleted, out of place) refuses the default word, and `team-merge` appends `merge-delegation-withdrawn` itself, with the word's own message and `reason` why, so every reader stops counting it; Daniel gives it again with a new message.
  A door that cannot be reached logs nothing: the merge cannot be told now, and the word stands.
- While it stands, `team-snapshot` gives at session start "Standing merge word for the team's own project since <ts> (Discord message <id>, <task>)".
- A merge on it logs `delegation`, the word's message, on its `merged` event, whose `by` names the word, and the thread's merge post says so with a link to the word.

## A word typed in the coordinator's session

A merge word, a plan approval or a script's yes that Daniel types in the coordinator's own session, its terminal or the Claude app, is a request, never the word.
Nothing proves to a script who typed a prompt, while a door (Discord is the one built today) records who wrote a message, and the scripts read it back.

- The coordinator posts at once in the task's thread, with `team post T<n>`, what it will do, and says so in the session.
  The post names, for a merge, the PR's link, its title and the first 7 characters of its head; for a plan, the plan ask's id; for a script, the ask's id and the script's path.
  It ends "Reply yes here.", or, while the thread holds another question open or an earlier post named another head, "Reply `yes <name>` here.", the name being the head's 7 characters or the ask's id; a bare yes to such a post is asked again.
- "Merge all" gets one post in each PR's own thread.
- Daniel's reply there is the word, logged and checked as any other, with the reply's own message id: `merge-approved` with the head the post named, `plan-approved by=Daniel` with the plan ask's id, or `team answer` for a script.
- A plan or a script that was never asked about is asked first, with `team ask`, whose question takes the post's place.
- A merge word given in a thread is not held to the posted list, as today; one given in `#coordinator` is.
- With no reply nothing happens: the PR stays on the list and the ask stays open.
- Any other word a script reads back (a giving back, the standing merge word, a hold's lift, a schedule) is a request too, asked for where that word counts.
- A typed "no", hold or withdrawal is never a request, since it only stops work: the coordinator stops at once, posts in the thread what Daniel typed and what it stopped, and logs at once the event that stops it: `held` for the task, `plan-approval-withdrawn` for its plan approval, `merge-default-withdrawn` for the default word, or `merge-delegation-withdrawn` for the standing merge word, which none of the other three ends.
  Its `message`, a command's `<their message id>` included, is the id of that post, its `channel`, on the last two, the thread, and its `note` Daniel's typed words, since no script reads that message back.
  When the post fails it logs the same event at once all the same, `message` the id of the thread itself, which the ledger holds, and posts once the door is back: a stop never waits for a door.
  For a stop with no thread, as a withdrawal of the default word for every project may be, the post goes in `#coordinator`, and when it fails `message` and `channel` are both that channel's id, which `team-log` takes.
- "Hand off" typed there counts by itself; the `handoff` skill says what is no typed turn.

## The circuit breaker

The circuit breaker watches the unattended merges of agent-team: a `merged` event with `delegation`, a merge on the coordinator's plan under the standing word, or with `carried`, a per-head word carried through commits Daniel did not see.
A merge on Daniel's own plan approval or on a per-head word at its own head is not one, and no merge of another project is.
One landing is counted all the same: a queued PR the queue lands with no `team-merge` waiting, on the coordinator's plan under the standing word as they stood at the queueing, is counted as the standing word's when the per-head word does not hold at the landing, even at the head that word names, since `queued` records no word.

- A revert of an unattended merge within 7 days trips it: a commit whose message says "This reverts commit <sha>", naming the merge commit or a commit it brought in, that holds the merge commit and whose committer date is at most 7 days after it (`breaker_trips` in `bin/lib/team.sh`).
- `team-merge` looks for one before it judges any word on agent-team, in the base's commits of the last 30 days, so a revert merged outside `team-merge` counts, and again in a PR's own commits once it has merged it, so a revert PR trips it as it merges.
- It appends `merge-breaker-tripped` once for each revert, under the reverted merge's task, and says so; the coordinator tells Daniel at once.
- A trip withdraws the default word for agent-team, as a `merge-default-withdrawn` of the project does, Daniel's own plan approvals included, and ends every carry there; a per-head word at its own head merges as ever.
- A fetch that fails leaves the default word and a carry unable to be told now, and a trip that could not be appended refuses the default word and a carry, saying to run `team-merge` again.
- Daniel lifts it by giving the default word back for the project or every project (`merge-default-restored`); the standing word is untouched, and the same revert trips nothing again.
- The waiting list shows "Default merge word off for project <p> since <ts>: the circuit breaker, <revert7> reverted", linking the reverted PR, and `team-snapshot` "Default merge word off for project <p> since <ts>: the circuit breaker (<revert7> reverted <url>, <task>)".
- A PR the queue landed on the standing word or a carried word while no `team-merge` waited still logs `delegation` or `carried`, so the breaker watches it.
- A revert with no "This reverts commit" line, such as a fix by hand, trips nothing, so Daniel withdraws the default word by hand then.

## What never merges on any word

- A release to `main`: it stays Daniel's own, outside `team-merge`.
- With the worker login on, a merge by a session's own login into a base with an update rule it never bypasses, or into a queued base of a pull request without the reviewer App's `agent-review`: GitHub refuses both.
- A PR with a required check missing or not passed, any check failing or pending (a check no merge waits on aside), or any other check every merge gets unmet.
- On the default word, a PR of agent-team, the team's own project, until the reviewer App is set up and `dev`'s protection pins its check, on a plan the coordinator approved while Daniel's standing merge word does not stand, or on one approved before T276: it merges on the per-head word.
- On the default word or a carried word, a PR for whose task the default word is withdrawn or the circuit breaker tripped.
- On a carried word, a head that the carry's conditions do not reach ("What each word holds the PR to"): Daniel's word is asked again on it.
- On any word, a PR of agent-team with the reviewer App on whose head lacks the App's own `agent-review` check run passed.
- On the default word, a PR that touches the short list for its project, or whose reviewer named one of its six areas (CI, migrations, the deploy, permissions, secrets, or the team's own guardrails), or whose task ever counted a security or real-data finding, or that changes a path outside the approval's scope: these come back to Daniel for the per-head word.
- On the default word, a PR whose plan changed since its approval, until it is approved again.
- On any word, a PR of a task whose deliverable is `pr-with-proof`, or that changes a `docs/proofs/*.md` file, with a proof `proof_check` finds wanting: missing, misshapen, covering a path the head lacks, or with no audit, a stale one or one bound to another blob.
  `team-next T<n> --ci` prints `merge proof:` with the remedy in place of the merge line, and `team-merge` refuses before any effect.
  The per-head word merges past a split or reversed audit at its own head, since it is Daniel's own reading of the proof, but never past a missing or stale one; with `teamd` not answering, `team-merge --holds` exits 75.
- On any word, a PR that builds a screen Daniel picked (the `Pick:` line in `spec.md`) with something `pick_check` finds wanting: a pick that is not the one the line names, no comparison at the reviewed head, a picture without its pair as it was compared, a pair not in the task's thread, a difference Daniel has not accepted, an ask about an earlier comparison still open, or an answer of Daniel's that asks for fixes at that head.
  Each reason `team-merge` gives ends with the command that clears it or, for a pick that is not the one the line names, with what to put right; a check that could not be made (the head not fetched, the pick not read) gives only why.
  A clean merge of the base by `team-catch-up` keeps the comparison; any other new head needs its own.
  Daniel is asked about the differences, never about the merge: once they keep it as built, the PR merges by itself when the other gates pass, except where the merge needs their word anyway.

## What the coordinator does

- On a reviewer's pass on a PR, `team-next` says to arm the checks wait, `team-next T<n> --ci` with Bash `run_in_background`; once the checks pass, that wait prints "merge on Daniel's carried word: run team-merge T<n> for ..." when Daniel's word on an earlier head carries on the ledger to the reviewed one, or "merge on the default word: run team-merge T<n> for ..." when the default word holds on the ledger for it, or the carried word's line again when it does not and Daniel's word on an earlier head still stands on the ledger though it cannot carry there, which `team-merge` then merges on or refuses and lists, else the merge ask's facts, naming each of the six areas the review found and each review of the task that counted a security or real-data finding or logged no counts, with ", so the default word does not hold" while the plan stands approved on a project not the team's own, or on agent-team with the reviewer App on.
  Either line also ends with the task's rulings since its latest `merged` (any project), or since it opened with none: "; rulings: (1) <level>: <what>; why: <why>; if wrong: <cost> ...", at most 10 listed and the trivial ones counted, and a flag, "; with no ruling: questions ...; launches past asks ...", naming each worker question that no `ruling` answers and that was not put to Daniel with `team ask --from`, and each launch past an ask that no `ruling` answers; the coordinator passes both on to Daniel, in the ask on a merge ask and, on the default or a carried word's line, which has no ask, in its post to the task's thread with `team post T<n> --file <text>`.
- A failure of the PR's own goes back to the builder from that wait as a fix round, and an infrastructure failure is rerun once (a check with no runner for 20 minutes never), then named in a `blocked:` line.
  A round that reruns the failed check green on the same head ends with the builder's report, after which the checks wait waits on that head again, so arm `team-next T<n> --ci` once more.
  After each `team-catch-up`, the first or a later one, the wait is on the merge that catch-up made.
- A check the base newly requires strands no reviewed PR behind its base: GitHub runs a check only on a commit pushed since the base required it, so a head lacks it until a merge of the base, and `team-merge` refuses a head lacking a required check on any base.
  `team-catch-up T<n>` makes that merge when the merge is clean, every check the head has passed and none is failing or pending (a check no merge waits on aside), on a base with a merge queue too, and names each required check the head lacked; only a missing `agent-review`, when the base or the project requires it, still refuses it, since no run of the merge makes that one.
  The checks wait then waits on the merge's checks, a red one going back as a round as any failure does, and `team-merge` refuses the merge while a required check is still missing on it.
  That wait holds every check the base's rules require but `agent-review`, which the reviewer sets at its verdict, beside the registry's `required_checks`, so a check the rules require that the merge never reports ends it red once the reading has stood for 2 minutes of looks, as the PR's own, going back as a round before any merge ask.
  `team-ci-wait` reads the rules at the wait's start; a read that fails is said on one line on stderr, and it holds the registry's checks alone until a later look's read succeeds, trying again before each look.
  So once a repository requires a new check, the coordinator catches up each open, reviewed PR behind its base that `team-merge` refuses as missing it.
- When a builder moves a task's work to a new branch for a new PR while its old PR stays open, log it before the reviewer passes the new head: `team-log T<n> branch-renamed project=<project> branch=<new branch> replaces=<old PR url>`.
  Until the builder's `pr` report names the new PR, a pass on the new branch's head is taken as a pass with no PR, which the old PR's head does not hold up, and the builder is told to go on; `team-next` on that `pr` report closes the old PR with a comment linking the new one (or prints the `gh pr close` command), and the new PR is the task's PR for `team-state`, the checks wait and `team-merge` from then on.
- With the review passed and every check green, it names the review notes `team-next` queued, then:
  - when `team-next` says to merge on the default word or on Daniel's carried word, or `team-state T<n>` says `default word covers it`, runs `team-merge T<n>` with no ask and tells Daniel those notes;
  - otherwise posts the merge line's notes in the task's thread with `team post`, asking nothing there, since the waiting list asks Daniel for the head.
- Every head that needs Daniel's per-head word reaches them in one list, the waiting list's merge items, each "<task> <title>: ready to merge at <head7>".
  A head whose pre-merge check failed in the cleaned environment under a per-head word is the exception: `team-merge` says to ask for its word in the task's thread.
- `teamd` posts the whole list in `#coordinator` itself at most once an hour, when a head has joined it since the last list post, the digest's included, pinging Daniel (`crates/teamd/src/merge_list.rs`, on the machine that holds the lease).
- The coordinator posts it with `team inbox --post` whenever Daniel asks what waits.
- Daniel answers by number, or with "merge all", which is the per-head word for every merge item of the latest list posted before their message, each at the head that list named.
  For each, the coordinator logs `team-log T<n> merge-approved url=<PR url> message=<id> head=<listed head> item=<n>`, with no `item` for "merge all" or a word naming the PR, and runs `team-merge T<n>`; `team-log` takes the listed 7 characters and logs the full sha.
- An item keeps its number while it stays listed, but a freed number may go to another item.
  So `team-log` holds a word in `#coordinator` to every list Daniel may be reading, the latest posted at least 15 minutes before the message and each posted after it: a word by number to the item that number names in each list that numbers it, and a word with no number to a head that each of them shows.
  It refuses one that fails this, and the coordinator says in `#coordinator` which items were held back, which stay on the list for Daniel's next answer.
  A word given in a task's thread is not held to the lists, and takes no `item`.
- `team-state`'s line, shown while the task awaits merge with its plan approved, says `default word covers it`, `default word withdrawn` or `default word does not cover it: <the first reason>`; it adds GitHub's branch and files to the ledger's reasons, but reads neither the plan's files nor Daniel's message nor the checks, so it is the cue to try, never the merge's guarantee.
- `team-sweep`'s `merge-due` finding wakes the coordinator for a task awaiting merge with no ask open, no pause and no wait, the checks of its latest pass logged passed by the checks wait, no merge-base round in flight (a builder launch or `resumed` naming a merge-base brief, with no review since and a worker on it live), and a PR not merged whose default word holds on the ledger at the latest head the task logged; it reads no GitHub, so a short-list path no reviewer named, a changed plan or a message that does not read back is `team-merge`'s to find.
- Its `ci-due` finding names a pass whose checks no wait has ended, and none of them was rerun, for 100 minutes, to arm `team-next T<n> --ci` again unless it is running.
  A second `--ci` armed beside a running one says the wait is already running and ends, waiting on nothing (`team-next`'s per-task lock).
- On a merge on the default word, `team-merge` posts it in the task's thread alone, with the approval it merged on, "on the plan you approved, <link>" or "on the plan the coordinator approved at <ts>", which on agent-team reads "on the plan the coordinator approved at <ts>, under your standing merge word <link>", the merge commit and how to revert it, and the assistant's posted digest lists it under "Merged"; with no thread it posts nothing; the coordinator posts with `team post` the text of any post it says failed.
  A per-head merge posts nothing.
- On a refusal, `team-merge` names every reason it cannot merge, each once, and merges nothing.
  When the default word does not hold, it lists the per-head word's reasons when a `merge-approved` names the PR (or the task logged no plan approval either), then the default word's, then the checks every merge gets, and ends with: "(Daniel's default word does not hold: the refusal is logged, so <url> at <short head> joins the waiting list, which asks Daniel for the per-head word; ask nothing in the thread)", or, when the ledger already shows the reason, with "the ledger says so, so <url> at <short head> is on the waiting list" in place of the refusal being logged; the coordinator asks nothing in the thread, since the waiting list asks Daniel for the per-head word, or approves a changed plan again, as "The plan approval" says.
  A last line saying instead that the refusal was not logged, or that the word cannot be told now, says to run `team-merge` again.
  On a word that holds, only the checks every merge gets are listed, with no ask line: the coordinator fixes what they name.
  A refusal for an attribution line in the PR's body is fixed by editing the body (`gh pr edit <url> --body-file <file>`), which moves no head.
  No Markdown is read there either, so a line quoted inside a fenced code block counts too: a PR that documents the rule writes the phrase in backticks inside a sentence instead.
  A refusal for attribution lines is fixed first: `team-clean-messages <worktree>` strips them, its push, which the coordinator's settings deny it by hand, is the one line of a script it puts to Daniel with `team ask --script` and runs on their yes with `team-run-approved`, and the new head is reviewed again.
  On a branch the gate's mirror holds, it prints a second step after the push, `team-clean-messages <worktree> --clear-gate-lane`, which runs with the same OK once the push has landed, since the gate's next run would otherwise refuse the old commits.
  That step and the mirrors under `~/.no-mistakes/repos` are the coordinator's: `settings/worker.json` denies every worker the flag and any Bash call naming that path, and `coordinator.settings.json` denies neither.
- After a merge word, a refused word, a plan approval, the standing word, a trip, or a withdrawal or giving back is logged, `teamd` rewrites the team home's `waiting.md`, and the list `team inbox --post` posts with it: it shows each withdrawal of the default word that stands ("-# Default merge word withdrawn for <T<n>, project <name> or every project> since <link>"), a trip in its own words, and leaves out of its PRs ready to merge a PR the default word covers on the ledger, which a logged refusal of `team-merge` lists again.
  It also leaves out a PR whose per-head word stands on the ledger (`word_stands` in `bin/lib/ledger.jq`: the latest `merge-approved` naming its URL names a head the ledger logged for it, and no review logged since found something, or the word may carry, its conditions that the ledger holds are met, and no refused carry stands), so the word is not asked for again after a merge of the base or a fix whose re-review passed.
  What the ledger cannot show, the new head's commits and paths, stays `team-merge`'s to check, and `team-time` stops counting Daniel's wait on the same rule.
- `team-snapshot` gives at session start one line per withdrawal of the default word that stands: "Default merge word withdrawn for <T<n>, project <name> or every project> since <ts> (Discord message <id>, <task>)".
- While the reviewer App is off, no reader offers the default word for agent-team: `merge_authority` gives it the one reason above, so `team-next` prints the merge ask for its PRs, the sweep raises no `merge-due` for them, and `waiting.md` lists them.
  With the App on, the readers offer it on a plan Daniel approved, or on the coordinator's while the standing word stands, and `team-merge` alone reads the App's check, the pin and the standing word's message.

## agent-team behind the reviewer App

agent-team's PRs change the guards themselves, so it merges unattended only behind a check no session's token can post, the reviewer App's (T243).

- The reviewer App is one GitHub App owned by `chanjdaniel`, with Checks read and write and Metadata read and no webhook, installed on the organization `Chan-Software-Services` for all its repositories.
- `bin/lib/review-app` names it, one `id=<n>` and one `slug=<s>` line, a committed constant read by `review_app` in `bin/lib/team.sh`, never a registry key, since the registry is a record any session can edit; with no such file the App is off, and agent-team merges on the per-head word alone.
- Its key is `~/.config/agent-team/review-app.pem`, mode 600, the `review-app-key` entry of the team home's `machine/secrets.json`, restored by `team-secrets`; the worker and coordinator settings deny it to the `Read` and `Edit` tools and deny a Bash command naming its path (`*agent-team/review-app*`, `*.config/agent-team/*.pem*`, and a `cd` or `pushd` into `~/.config/agent-team`), and the load check's refusal probe tries the `Read` tool, two `cat` spellings, a `cd` and a `pushd` on it.
- `team-review-check <pr url> <sha> <success|failure> <summary>`, the coordinator's alone (a worker session is refused), posts `agent-review` as the App's check run on a PR's head, only when the task's latest review of that head has the verdict it posts, pass for success and findings for failure, and, as `team-review-check --merge-group <pr url> <trial sha>`, a success on the merge queue's trial commit for the PR, only under the proof of "Through the merge queue", since the queue requires the pinned check again on the commit it lands; it signs a JWT with the key, mints an installation token for the one repository with `checks: write` alone, posts and revokes the token, handing the JWT and the token to `curl` only on stdin.
- `team-next` runs it on a reviewer's `verdict` report, which `teamd` takes only from the session of the latest reviewer launch in the verdict's project, so the reviews of a task's PRs in two repositories run beside each other, after logging the review; a failed post exits 1 with the command to run again, the review staying logged.
  `team-catch-up` runs it on its clean merge of the base, in place of `team-review-status`, which refuses on agent-team while the App is on; `team-land` runs its `--merge-group` form on each trial commit; the reviewer sends its verdict only.
- `team-merge`, on every word, refuses an agent-team PR unless the App's latest `agent-review` check run on the exact head is `success`, and names a commit status or another App's check of that name as such ("agent-review on the head is a commit status by <creator>, not the reviewer App's check").
  On the default word it also needs a plan Daniel approved, or the coordinator's under Daniel's standing merge word ("The standing word"), a legacy approval refused, and `dev`'s rules, its classic protection and its rulesets as `base_rules` in `bin/lib/team.sh` reads them, requiring `agent-review` from the App's id, with classic protection enforcing its required checks for everyone and no ruleset with a bypass actor, and the `merged` event logs the App's check run id as `check_run`.
- `team-doctor`'s `review app` line passes saying the App is off with no `bin/lib/review-app`, and otherwise fails, naming the first thing wrong, unless the key is in place with mode 600 and the base's rules of each project that is the team's own pin `agent-review` to the committed id, in its classic protection or a ruleset, with classic protection's `enforcement_level` `everyone` and no bypass actor on a ruleset.

What the App proves: that the coordinator's own scripts took a reviewer's verdict on that exact head, and GitHub then holds it, since a required check pinned to an App is met by no other source, administrators included.
The ledger still says what the review found (its `guarded` areas, its security and real-data counts), so `team-merge` needs both, and neither alone merges.
What it does not prove, each a speed bump against a steered session of the same OS user, behind the deny rules and the classifier alone:

- a session that reads the key can forge the check;
- a session that writes `~/agent-team/bin/` directly changes the scripts with no merge at all;
- a session that writes the ledger or the live checkout's `bin/lib/review-app` changes what `team-merge` reads on this machine, though GitHub's pin still refuses the merge, which is why `team-merge` checks the pin;
- a script run with `AGENT_TEAM_ROLE` cleared is not refused as a worker's;
- while the worker login is off, a merge by the raw API, around `team-merge`, skips its other rules (the approved plan, the short list, the findings rule), which GitHub does not hold;
- on a queued base, GitHub holds the pull request, the queue and the App's check, and the rules named above stay `team-merge`'s.

A second App check, posted by `team-merge` itself just before it merges and required by the protection, would put those rules behind the key too; it is a small follow-up, not part of T276.

### Daniel's steps, in order

Until step 6, agent-team merges on the per-head word as before; no other project is touched.

1. After T276's second PR merges: create the App (github.com, Settings, Developer settings, GitHub Apps; no webhook; Checks read and write, Metadata read; installable on any account, since the organization installs it) and note its id.
2. Generate its private key and install the App on the organization `Chan-Software-Services`, for all its repositories.
3. Move the key to `~/.config/agent-team/review-app.pem` with mode 600, run `team-secrets save review-app-key` once the coordinator has added the manifest entry, delete the download, and restore it on the laptop.
4. Give the App's id in the task's thread; T276's third PR commits `bin/lib/review-app` and merges on the per-head word.
5. The coordinator posts the App's check with `team-review-check` on every open agent-team PR reviewed before.
6. Require `agent-review`, pinned to the App's id, on `dev`: in its ruleset's `required_status_checks`, as `{"context": "agent-review", "integration_id": <the App's id>}`, with the strict rule off (`strict_required_status_checks_policy` false), no bypass actor on the ruleset, and no classic protection left on `dev` beside it; the coordinator hands the `gh api` calls (the ruleset's `POST` or `PUT`, then the `DELETE` of the classic protection) with `team ask --script`.
   The ruleset is also where `dev`'s merge queue is set, once the merge queue drill has passed, with the settings "Through the merge queue" gives for a queued base: the merge method `MERGE`, the grouping `ALLGREEN`, at most 2 entries built and 5 merged at once, a minimum of 3 with a wait of 15 minutes and a check timeout of 240 minutes.
   On a base where CodeQL runs, as Conventioner's, the repository's CodeQL default setup is turned off first, and the ruleset requires the CodeQL workflow's `Analyze (<language>)` checks from GitHub Actions in place of the roll-up `CodeQL`, with a `code_scanning` rule for the tool `CodeQL` holding the alert thresholds the base had (on Conventioner, security alerts `medium_or_higher` and alerts `errors`).
   The ruleset bodies and the calls T464 gave the drill's repository, Conventioner and agent-team are in the team home's `tasks/T464/` (`daniel-steps.md` and its ruleset files), which this SOP never copies.
7. The coordinator runs the drill once and records it: a commit status `agent-review` success posted with Daniel's token on a scratch PR leaves it blocked on GitHub, and `team-merge` refuses it.
8. `team-doctor`'s `review app` line passes on both machines.

## Other projects behind the reviewer App

A project beside agent-team can have its `agent-review` posted by the reviewer App too, so that its base can require a check no session's token can post, and a queued base be held by its own rules with no update ruleset (`sops/machine-setup.md`, "What holds each base and `main`") (T687).

- `bin/lib/review-app-repos` names those projects' repositories, one `<owner>/<name>` line each, beside `bin/lib/review-app`: a committed constant read by `review_app_repos` and `review_app_repo_lines` in `bin/lib/team.sh`, never a registry key, and on the short list, so a change to it comes back to Daniel for the per-head word.
  It names `Chan-Software-Services/Conventioner`.
- It is read only while the App is on: with the App off, a listed project is held as before, and a malformed list is not read, so it can never stop the App being turned off.
  While the App is on, a malformed list (a line that is not `<owner>/<name>`, a directory in its place) stops every script that takes the bar, naming the file.
- A project is listed when the registry's `repo`, at the end of its moves (`bin/lib/repo-moves.json`), is a listed repository at the end of its moves, in any case.
  For a project other than the team's own, the bar (`own_bar` in `bin/lib/team.sh`, and `own_in` in `bin/lib/ledger.jq`) then says the App posts its `agent-review`, and the project is not the team's own; the team's own stays the team's own, listed or not.
- With the App on, a listed project gets the App's check on every path as agent-team does: the reviewer sets no status and sends its verdict, `team-review-status` refuses it, `team-next` posts the App's check on the reviewed head, `team-catch-up` on its clean merge and `team-land` on each trial commit, and `team-merge` refuses a head without the App's `success`, naming a commit status or another App's check as such.
- It keeps its own default word: the coordinator's plan approval still holds for it, and none of agent-team's `@own` lines of the short list apply to it.
  On the default word, `team-merge` also needs its base's rules to pin `agent-review` to the App, as on agent-team, its reason naming the project.
- `team-doctor`'s `review app` line reads each listed project's base after the team's own, failing on a missing pin with step 3 below as its fix, fails on a malformed list before it reads the registry, and warns naming a listed repository no registered project has, since no project gets the App from it.
  Its `merge queue` line requires the App's pin on a listed project's queued base, with the same fix.

### The steps, in order

The list lands in the PR that commits it; these steps hold Conventioner's `dev` by its own rules, and must all be done before Conventioner's next merge into `dev`.

1. Daniel: check that the reviewer App's installation on `Chan-Software-Services` covers Conventioner; it was installed for all the organization's repositories, so nothing may need changing.
2. The coordinator: post the App's check with `team-review-check`, from `~/agent-team`, on every open Conventioner PR whose head a task's review passed, so none loses its `agent-review` at step 3; a PR no task's `pr` event names, such as Dependabot's, gets none, as on agent-team.
3. Daniel: in Conventioner's `dev` ruleset 27548362, pin the required check `agent-review` to the App, as `{"context": "agent-review", "integration_id": 5727451}`; the strict rule stays off, and the ruleset keeps no bypass actor and `dev` no classic protection.
4. The coordinator: run `team-doctor` from the PR's worktree's `bin/` at the PR's head, whose `review app` and `merge queue` lines pass naming Conventioner, then ask Daniel for the per-head word, since the PR changes guarded paths.
5. The coordinator, after the merge: post the App's check again on any open Conventioner PR reviewed since step 2.
6. Daniel: turn off Conventioner's `dev` update ruleset 28442483; then `team-doctor`'s `worker login` line passes Conventioner's `dev` the queued way, naming it, and its merge queue lands PRs.

## The retired words

- T276 retired the plan-time word (`merge-preapproved`, withdrawn by `merge-preapproval-withdrawn`, for a project that opted in with the registry's `merge_with_plan`) and the old standing word (`merge-standing`, withdrawn by `merge-standing-withdrawn`, for one project or all), and the default word stands in their place.
- Daniel's standing merge word of T938 (`merge-delegated`) is another thing: it merges no PR by itself, and only says whose plan approval the default word takes.
- `team-log` refuses a new line of any of the four kinds, naming the default word and its withdrawal; the contract keeps them, so `--check` still passes the lines logged before.
- Those lines are history: `team-merge` reads none of them and no reader takes one for a merge word; a `merge-preapproved` still settles the ask of its id (`settles` in `bin/lib/ledger.jq`, read wherever an ask's state is), and `team-time` still reads the plan-time word's two kinds.
- `team project --check` refuses `merge_with_plan` as retired, naming T276.
- A `merged` event's `approval` of `plan` or `standing` names one of them.
