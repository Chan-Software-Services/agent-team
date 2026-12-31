# SOP: merging on passed gates

Built by T186 (2026-11-02) and rebuilt by T276 (2026-11-12), with the circuit breaker of T938 (2026-12-22).
T1093 (2026-12-27) took the merge words away: a PR merges by itself once its gates pass, on every project and every path, which is Daniel's decision of 2026-12-26.
T1184 (2026-12-29) lets a file outside the approved scope through when the review confirms that the change needs it, which is Daniel's decision of that day (`docs/adr/2026-12-29-a-reviewer-confirms-a-file-outside-the-scope.md`, which holds both).
`team-merge --help` is the exact reference for what a merge is held to, and `team-log --help` for each event's fields; this SOP says what the gates are, what to do when one does not hold, how Daniel stops merges and gives them back, and what the coordinator does.

## The gates

A PR merges only through `team-merge T<n>` (`--pr <url>` for each PR of a task in two repos), and nobody is asked for the merge.
The checks wait, `team-next T<n> --ci`, runs `team-merge` itself once the checks end and the gates the ledger shows hold.
A step `team-merge`, `team-next` or `team-sweep` prints that says to run `team-merge T<n>` says `team-merge T<n> --pr <url>`, naming the PR it is about, in a task with more than one PR, or when the task's latest `pr` event is another URL's, since `team-merge T<n>` alone takes that event's PR (`merge_args` in `bin/lib/ledger.jq`).

Every gate holds, or the PR does not merge:

- **Merges are not stopped**, for the task, its project or every project, by Daniel or by the circuit breaker, a giving back that decides it reads back from Discord, and Daniel does not hold the task ("How Daniel stops merges and gives them back").
- **The plan is approved** and unchanged: the task's latest `plan-approved` or `plan-approval-withdrawn` is an approval (`plan_approval` in `bin/lib/ledger.jq`), Daniel's or the coordinator's, and the plan's files hash as it recorded them (`plan_files` in `bin/lib/team.sh`), but for a `spec.md` the approval did not name that a small task's builder wrote for itself (`builders_own_spec` in `bin/lib/ledger.jq`).
  For an approval of Daniel's, their message was sent no earlier than the ask it answers and reads back from Discord, in the task's thread or `#coordinator`, from an author in `allowFrom`.
  A legacy approval, a `plan-approved` logged before T276 with no `plan`, has no hash to compare and no scope.
- **The PR is the approved change**: it comes from the task's own branch for the project, GitHub's paged list of its files reads in full, and every changed path, a rename's old path too, is within the approval's `scope` when it has one, or confirmed by the review that stands for the head ("A file outside the scope").
- **The review holds**: the latest review of the exact head that is no guard review is a pass that logged its `guarded` list and its finding counts and counted no blocking, correctness, security or real-data finding.
  Only a review logged since the PR's first `pr` event counts, so a head reviewed before its PR opened, as where a gate pushes it and opens the PR, still owes the PR's review.
  A head `team-catch-up` made (its `caught-up` event) and no review names stands on the reviews of the head it was made from, a guard review's too, once git shows it adds only clean merges of the base to it; a guard review of that new head alone leaves the first review on the head it was made from.
- **A guard review holds too**, for a guarded change: the latest guard review of the head is a pass that logged its finding counts and counted no serious finding either ("The guard review").
- **Every proof holds**, for a task whose deliverable is `pr-with-proof` or whose PR changes a `docs/proofs/*.md` file: each passes `proof_check` in `bin/lib/team.sh`, with an audit that is neither split nor reversed (`stronger: neither` or `negation`).
- **The reviewer App's check is pinned**, on agent-team and on a project `bin/lib/review-app-repos` lists: the base's rules require `agent-review` from the App ("agent-team behind the reviewer App", "Other projects behind the reviewer App").
  On agent-team, the team's own project (`own_project` in `bin/lib/team.sh`: by name, by its path being the code checkout, or by its repo being the code checkout's origin), the App must also be on: while it is off the one reason is "the team's own project merges unattended only behind the reviewer App's check, which is not set up".
- **GitHub's side is ready**: the PR open, not a draft, not conflicting and on the project's base; every required check present and passed on the head, none failing or pending (a check no merge waits on aside, see "The checks no merge waits on"); `agent-review` success on the head, which on agent-team and on a listed project is the App's own check run; and no agent attribution line in its commits or its body.
- **The steps before the merge are done**: no open box stands in the PR's body ("The boxes before the merge").
- **The built screen is compared with Daniel's pick**, for a PR that builds one ("What never merges by itself").
- **The project's local checks pass** on the head, through `team-checks`.
- **No running session loses a hook**, for the team's own code ("A hooked file that moves").

The merge's post names the guarded paths to Daniel, at most five and how many more, or else the review's areas ("The guarded paths").

`merge_gates` in `bin/lib/ledger.jq` derives the gates the ledger shows, once, for `team-merge` and for every reader that says what `team-merge` would do: `team-next`, `team-state` and `team-sweep`.
The readers judge on the ledger (`team-state` adding GitHub's branch and files, `team-next` the proofs' audits), so they can offer a merge that `team-merge` then refuses for what only it can see.
When the ledger shows the gates holding for the PR at its head and `team-merge` refuses it for a reason that can be told now (the scope, the plan's files, the branch, a guarded path the review did not name with no guard review passed, a catch-up head, the reviewer App's pin, a proof audit or a giving back that does not read back), it appends `merge-word-refused` (`word` `default`, the event's name kept from the time of the words) once for the head, and again only when the reasons differ, so every reader stops offering the PR and `team-sweep` raises `merge-held` for it.
It logs none that a `plan-approved`, a `branch-renamed` or a passing `review` of the head logged for the task while it judged has already ended, such as the guard review's pass.
A new head ends that refusal, as does a later `plan-approved` or `branch-renamed` of the task, a later passing `review` of that head, a guard review's too, or a `merge-default-restored` covering the PR (`merge_refusal` in `bin/lib/ledger.jq`).
It never refuses a merge by itself: `team-merge` judges the PR afresh on every run.
A reason that cannot be told now, such as a failed fetch, is not logged, and when no reason can be told now `team-merge` says to run it again (exit 1, or 75 under `--holds`).
A `merged` event's `approval` is `default`, with the plan approval's `by`, `message` and `channel`.

GitHub holds one more thing once `bin/lib/worker-login` names the worker login (`sops/machine-setup.md`, "What holds each base and `main`").
Where a base carries an update rule the worker login never bypasses, GitHub refuses a merge into it by a session's login, the worker login, so a PR merges only through `team-merge`, which runs on the owner login whatever session runs it.
On a queued base held with no update rule, since the merge queue cannot run under one, GitHub lets that login bring in only a pull request through the queue whose head carries the reviewer App's `agent-review`.

### The boxes before the merge

An open box is a line starting `- [ ] ` from the first `## Before the merge` line of the PR's body to the body's end; `## Before the merge word`, the heading of older PRs, is read alike.
No Markdown is read there: no later heading, fenced block or HTML block ends that section, and a heading line opens it also where a fenced or HTML block quotes it.

A check box is a check of the PR's own code, which `team-merge` runs: once every other gate holds, in a fresh detached worktree of exactly that head, ticking the box on a pass and merging nothing on a failure.
Its form is a line reading ``- [ ] check: `<command>` ``, or ticked, with any text after the closing backtick, and a tick is no proof of a run: the box is done only when the ledger holds a passing `pre-merge-check` of that command at that head.
The command is words joined by single spaces, each matching `^[A-Za-z0-9_./:=,@+%?&#~-]+$`, the first a relative path with no `..` part and no leading `/` or `-`, naming a file of the head's tree with mode `100755`: no environment assignment, quote, redirection or other shell syntax, and it runs through no shell.
It runs only when the review that stands for the head lists that exact command in its verdict's `checks`; else the merge is refused, and a `rereview` or a `verify` that lists it covers it.
It always runs with a cleaned environment and a fresh home, which pass it no login (`team-merge --help` says what that environment does not hold), so a check that needs a login is written as a step done by hand.
Its log is under `${XDG_CACHE_HOME:-~/.cache}/agent-team/pre-merge/<task>/<head>/`, and a pass removes it.

Every other open box in that section is a step to do before the merge: once it is done, whoever runs `team-merge` ticks it in the body and runs it again, and the builder who wrote it never ticks it.

### A hooked file that moves

For the team's own code, the project whose primary checkout is the code checkout `team-merge` runs from, the merge of the head into the base leaves every file that a hook in the base's settings runs where it is, still executable and still starting with `#!` if it did (`bin/lib/hook-paths removed`, which CI's `data` job runs too, on a pull request to `dev` and on a trial commit).
A session reads its hooks as it starts, so a PR that moves a hooked script leaves a shim at the old path that calls the new command, and a later PR removes the shim once every session started before the move has been relaunched.
A shim is `#!/usr/bin/env bash`, comment and blank lines, and the one line `exec "$(dirname "${BASH_SOURCE[0]}")/<path from its directory>" <words> "$@"`, each word plain (letters, digits and `_ . , : = @ % + / -`); under `bin/` it opens with a header comment, as every script there does.
It has to lead to a file the merge leaves runnable, and where the settings run the old script no more, to one their hooks now run: any other change to that script is refused, but for a symlink to such a file, or `exit 0` as the one line where the settings drop the hook and gain no command.
A hooked file that is no bash script takes no shim, so there it stays as it was or becomes such a symlink.
Once the code checkout has followed a merge that changed a settings file's hooks, `team-merge` names the coordinator, the assistant and the open tasks' workers that keep the old ones: the coordinator relaunches on a resume brief the workers that have work left and tells Daniel to relaunch itself and the assistant.

### The guard review

A change is guarded when the review that stands for the head names one of the six guarded areas, or when a path it changes is on the project's lines of `bin/lib/guarded` ("The guarded paths").
A guard review is the second review of such a change, by a fresh reviewer launched on a brief `guard-review-<k>`, which asks only what the change lets through that was refused before (`docs/adr/2026-12-29-a-guarded-change-needs-a-second-reviewer.md`).

- `team-next T<n> --report <id>` launches it when it takes the first reviewer's pass, and says to arm the checks wait beside it.
- A checks wait that ends before the guard review prints `merge held:` with that reason when the first review named an area; for a guarded path it did not name, the wait runs `team-merge`, which refuses and logs the refusal.
  Either way the guard review's pass says to arm the wait again, which ends at once and merges.
- The review that stands for a head is the latest that is no guard review, so a guard review changes neither the areas the change is guarded for nor the check boxes `team-merge` runs.
- A guard review's findings go back to the builder as a round, as any review's do, and the new head needs both passes again.
  When they are settled with no commit, a new pass of the same head launches a new guard review of it.
- A guard pass of an older head does not count, but for the head a clean catch-up was made from.

After 30 guard reviews the coordinator counts from the ledger how many counted a serious finding (blocking, correctness, security or real-data) and puts the number to Daniel, since the rule goes if they find little:

```bash
bash <<'EOF'
source ~/agent-team/bin/lib/team.sh
ledger_jq '[ledger_events | group_by(.task)[] | range(length) as $i
    | select(.[$i].event == "review" and guard_review($i)) | .[$i].findings]
  | "\(length) guard reviews, \(map(select(any(.[serious_kinds[]]?; . > 0))) | length) with a serious finding"' \
  -nRr "$TEAM_HOME/ledger.jsonl"
EOF
```

## When a gate does not hold

`team-merge` names every reason it cannot merge, each once, and merges nothing; `team-next T<n> --ci`'s `merge held:` line names those the ledger shows, and `team-state` and `team-sweep`'s `merge-held` the first of them and how many more.
Nobody asks Daniel to merge the PR anyway: the coordinator clears each reason, then runs `team-merge T<n>` again.

| What does not hold | The step |
| - | - |
| Merges are stopped by Daniel | Leave the PR; it merges once they give merges back |
| Merges are stopped by the circuit breaker | Tell Daniel at once, with the reverted PR; only they lift it ("The circuit breaker") |
| Daniel holds the task | Leave it until they lift the hold |
| No plan is approved, or the approval was withdrawn | Put the plan to Daniel with the plan ask, or approve a small one yourself where Daniel did not withdraw it ("The plan approval") |
| The approval's message, or a giving back's, does not read back | Ask Daniel again, and log their new message |
| The plan changed since its approval | Read the change and approve the plan again, within what Daniel approved |
| A changed path is outside the scope and no standing review confirms it | Have the builder take the change out, or put it to Daniel as a plan ask; where the review that stands was never asked about it, have the head reviewed, with a `rereview` ("A file outside the scope") |
| The PR is not from the task's branch, or no branch is logged | Log the move with `branch-renamed`, or have the builder deliver from the task's branch |
| No review passed the head, or it logged no guarded list or counts | Have the head reviewed, with a `rereview` |
| The review counted a serious finding | A fix round to the builder, then a review of the new head |
| The change is guarded and no guard review passed the head | Run the `team-next T<n> --report <id>` the reason names, which launches one, or have the head reviewed again when it names none; while one runs, wait for its report |
| The guard review counted a serious finding | A fix round to the builder, then both reviews of the new head |
| A caught-up head is no clean merge of the base | Have the head reviewed |
| A proof is missing or misshapen, or its audit is missing or stale | The remedy the `merge proof:` line of `team-next T<n> --ci` names |
| A proof's audit is split or reversed | Rework the proof until a fresh audit holds, or ask Daniel whether to drop the task |
| The reviewer App is off, or its check is not pinned | Run `team-doctor`: its `review app` line names the fix, which is Daniel's |
| The App's `agent-review` is missing from the head | Post it with `team-review-check` once a review passed the head, as "agent-team behind the reviewer App" says |
| The PR is closed, or on another base than the project's | Leave it and say so in the thread, unless the team did it: then reopen it, or set its base (`gh pr edit <url> --base <base>`) |
| The PR is a draft | Leave it and say so in the thread, unless the team opened it as a draft |
| The PR conflicts with its base | The `builder-merge-base` round, then a review |
| A required check is missing | `team-catch-up T<n>` when the base newly requires it, else the workflow that should have run it |
| A check failed | A fix round for the PR's own, one rerun for an infrastructure failure |
| A box is open | Do the step and tick it, or have the reviewer list the check |
| A check box failed | Read its log; a fix round to the builder |
| An attribution line | Clean the body or the commits, as "What the coordinator does" says |
| A hooked file moves | A shim at the old path, by the builder |
| The project's `merge_method` is not `merge` on a base with a merge queue | Tell Daniel, with the `team project` change that sets it |
| It cannot be told now | Run `team-merge T<n>` again once GitHub, Discord or `teamd` answers |

A draft may be Daniel's stop, since marking a PR as a draft stops it at once: nobody on the team marks a PR ready that the team did not make a draft.

A PR that would mend the merge code itself may not merge by itself, since the code that judges it is the broken one.
Daniel's Revert button on the PR that broke it, and a merge by hand on GitHub, stay for that, and the coordinator says so to them with the PR's link.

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
- Changing the list is a PR on this repository: the list is code, and a guarded path a merge post names.

## Through the merge queue

On a base whose rules have a merge queue (`queue` in `base_rules` of `bin/lib/team.sh`), GitHub merges only what its queue built and checked, so `team-merge` lands the PR through the queue in place of `gh pr merge`.

- The gates are the same, with two more: the project's `merge_method` is `merge`, and the PR's queue entry can be read.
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
- The trial runs the queue replaced or dropped are cancelled by the landing, since each trial commit has a ref of its own, so no workflow's `concurrency` group ends them, and they hold runners every repository shares.
  While it waits, `team-land`, and the `team-ci-wait --merge-group --cancel-replaced` it runs, list the latest 100 runs of the `merge_group` event and, where one on the base's queue has not ended, read the queue's entries and whether each such run's head is a commit of the base (`bin/lib/replaced-runs.sh`).
  A run whose head no entry has and the base does not hold is cancelled once two looks at least 30 seconds apart found it so, whichever PR it is of, and each cancel is said with the run's id and the PR.
  A trial commit that merged stays on the base, so a run of it still going, such as the `rust-macos` one nothing waits for, is left alone.
  A cancel counts as sent only when GitHub accepted or refused it: one that failed for a passing reason, such as a dropped connection or a server's error, is sent again by a later look.
  A read or a cancel that fails is said in one line, but for a cancel the rate limit stopped, and changes nothing of the landing.
  As it ends `dequeued`, `team-land` looks again, so a dropped PR's own trial run is cancelled, at the cost of up to 30 more seconds.
  Only a landing looks: a run replaced while none waits goes on until the next one does.
  A cancelled `rust-macos` run whose `rust-macos` job was queued and ended cancelled with no runner is rerun once by `rust-macos-rerun`, and a landing that looks cancels that attempt too.
  A wait on a trial commit the queue gave up leaves out, beside its cancelled and pending checks, a roll-up such as `test` that failed beside shards that were each cancelled with their run, so such a cancel is not read as the PR's own failure; a shard cut off at its time limit, or annotations that cannot be read, leave the roll-up a failure.
  A run cancelled before `shard-plan` passed keeps `test` a failure, since the jobs it never expanded carry no annotation.
- A trial commit `team-land` cannot mark is said, since it holds the PR and every PR behind it until the queue's check timeout.
  Each look that did not end in a post is one line of the PR's look log, `~/.local/state/agent-team/merge/land/<owner>/<name>/<n>.log`: the time, the trial commit, the step (`hold` or `post`), the exit and the reason line.
  As a run starts, it cuts the PR's log to its last 1000 lines and removes every look log untouched for 30 days.
  Once the same trial commit has stood unmarked with one reason for 10 minutes of looks, `team-land` takes one look at its other checks (`team-ci-wait --merge-group <trial> --look --no-agent-review`), says so once in the task's thread with `team post`, and logs `trial-unmarked` (`url`, `head`, `trial`, `reason`, `since`, `checks`: `passed`, `pending`, `failed` or `unknown`); while they were logged pending or unknown it looks again at each unmarked look, with one read, and logs `trial-unmarked` once more, with no post, when they first show passed.
  Its next post on any trial commit logs `trial-marked`, which ends them.
- A merge that no longer holds leaves the queue, since a trial commit that carries `agent-review` lands whatever a later run says.
  Before each trial commit's `agent-review`, `team-land` has `team-merge T<n> --pr <url> --holds <head>` judge the gates again, the local checks aside and the PR's own checks not run, one not yet passed on that head refused: a merge that does not hold (merges stopped, a later review with findings, a plan changed since its approval) takes the PR out of the queue with GraphQL's `dequeuePullRequest` and ends `dequeued` with the reasons, and one that cannot be told now (GitHub unread, the plan's files unread) posts nothing and is held again at each look.
  A conflict GitHub has not worked out (`mergeable` UNKNOWN) is no reason for a PR in the queue, since GitHub does not work it out again for a PR that stands in the queue when its base moves: the queue is the proof there, unless the entry is `UNMERGEABLE`, which is a merge that does not hold; a conflict GitHub did work out refuses wherever the PR stands.
  A `team-merge T<n>` that refuses a PR in the queue takes it out the same way and logs `dequeued`, unless every reason is one that cannot be told now: GitHub unread, the plan's files unread, the head not fetched for the local checks or for the hooks check, or local checks that could not run (`team-checks` exit 75).
  Every other reason takes it out, a Discord message that does not read back among them, which fails closed at the cost of a second enqueue.
  When that run takes the PR out while another `team-merge` waits on it, the waiting run ends on the drop and logs no second `dequeued`, unless `team-land` names failures on the trial commit, which its own `dequeued` then carries.
  A stop logged after a trial commit got its `agent-review` is not seen until the next trial commit or the next `team-merge T<n>`, so after a stop that covers a queued PR the coordinator runs `team-merge T<n>`, which takes it out.
- `team-land` is the landing alone and judges no gate of its own, so the coordinator never runs it: `coordinator.settings.json` denies its Bash call of it, and `team guard fence` blocks it on a machine that lost the lease, as it blocks `team-merge`; `team-merge` and the drill start it themselves.
- The run may run the PR's own checks and ends when the queue does, so the coordinator always runs `team-merge T<n>` with Bash `run_in_background`.
- Several PRs ready at once each get their own `team-merge T<n>` at once, each in its own background call, never a chain: the queue builds two entries and merges up to five together, and an entry in the queue gets its `agent-review` only from its own run.
  The runs share the code checkout safely: each copies the checkout's `bin/` at its start, under a shared hold of `~/.local/state/agent-team/merge/code-follow.lock`, and runs from the copy, so a landing runs none of the scripts the checkout's moves change; the `team` and `teamd` binaries it calls stay the checkout's.
  The checkout's fast-forward waits for that lock exclusive, which a run holds while it copies, reads, merges and logs, but not while its local checks, one of the PR's own checks or its landing run, so the checkout follows the base as each run that merged its project ends, or the next run to end when the follow was left due, whatever other runs are checking or landing meanwhile.
  A run started while it follows waits for the follow, as does one whose checks or landing end then, though past the wait that one says so and goes on without the lock.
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
    A drop of any class leaves the gates as they were on the same head, since `merge_gates` in `bin/lib/ledger.jq` reads no queue event: what the drop changes is the next step alone.
    The coordinator learns of a drop from `team-merge`'s exit and `team-sweep`'s finding, and tells Daniel of a `rules` one whose check the base's rules require, since its fix is their ruleset or a workflow, and of a runner backlog, since they may raise the queue's check timeout and say when the runners are back.
  - Still queued at `team-land`'s deadline of 4 hours, or with the team holding offline: it exits 75; run it again to go on waiting.
    Nothing more is logged while the PR, read again, is in the queue; one in no queue and not merged is logged `dequeued`, as it is after a `team-land` that refused or gave no result, so a `queued` never stands for a PR known to be in no queue.
- The lock and the resume: `team-merge` holds `~/.local/state/agent-team/merge/T<n>.lock` while it lands, taken after the local checks and the PR's own checks, and let go once `merged` or `dequeued` is logged, and a second run meanwhile says "team-merge is already landing <url> (pid <n>)" and exits 0.
  When the task's latest `queued`, `dequeued` or `merged` of the PR is a `queued`, the run takes the lock as it starts, so it counts as waiting through its reads of GitHub, its local checks and the PR's own checks, and lets it go once `merged` is logged or as it ends; a run that finds it held then tries again before the local checks, since the holder may have ended with the PR still queued.
  The local checks, the PR's own checks, `team-merge`'s fetches of the PR's branches, those of the `--holds` run under `team-land` included, and the fetch that proves a trial commit before `agent-review` goes on it are not given the lock, so a process one of them leaves behind never holds it.
  Under the lock it reads the task's events again, so a `merged` another run logged meanwhile is not logged twice, and a `dequeued` another run logged meanwhile is followed by a new `queued` before the PR is enqueued.
  Run again on a PR already in the queue, it judges the gates again, logs no second `queued` and goes on waiting; run on a PR GitHub shows merged at the head its standing `queued` names, which the queue landed while nothing waited, it logs the `merged`.
- The readers: `team-state` shows "in the merge queue since <ts>" with whether a `team-merge` waits on it; `team-sweep` raises no `merge-due` for a queued PR, `queue-wait` for one whose lock no process holds, to run `team-merge T<n>` again (it reads the `queued` events, then the locks, then the ledger again, so a `queued` logged while it reads the locks is judged at the next look), and `trial-unmarked` for one whose latest `trial-unmarked` since its `queued` says the trial commit passed every other check, with no `trial-marked` since, to fix what its reason names.
  A `queued` stands only for its head: once the task logs another head, by a `pr` event of the PR or by any review of the task, a push having dropped it from the queue, every reader takes it as in no queue.
  A `queued` whose PR is found merged at another head than it names is ended by a `dequeued` of the head the `queued` names at the next `team-merge T<n>`, which refuses the PR as merged.
  A PR dropped for a failure of its own on the trial merge, whatever else failed, until a `pr` event of it or a review of the task follows, is `team-sweep`'s `trial-failed`, never `merge-due`, and `team-next T<n> --ci` prints the `builder-merge-base` step for it in place of the merge line.
  A PR dropped for a `rules` failure and none of its own, until a `queued`, a `pr` event of it or a review of the task follows (`queue_state`'s `rules_due` in `bin/lib/ledger.jq`), is `team-sweep`'s `trial-rules`, to run `team-doctor`, tell Daniel and run `team-merge T<n>` once the rules or the workflow are fixed (for a check the project's `required_checks` alone require, once they or the workflow are), never `merge-due` or `trial-failed`, and `team-next T<n> --ci` prints `team-merge`'s rules step for it, its line starting `merge rules:`, in place of the merge line, and no merge-base or catch-up step.
  A PR dropped for a runner backlog, until a `queued`, a `pr` event of it or a review of the task follows (`queue_state`'s `runners_due`), keeps its `merge-due` while the gates hold, which then says the queue dropped it and names `team-merge`'s runners step, and `team-next T<n> --ci` prints that step, its line starting `merge runners:`, in place of the merge line, a merge-base step coming first, and the merge line staying after a `team-catch-up` line, for the merge it makes.
- `team-doctor`'s `merge queue` line holds each queued base's rules to this, naming the first problem of each base: on agent-team a check of the registry's `required_checks` the base does not require, each one missing named, then on any project the queue's merge method not the registry's, the strict rule on, classic protection left beside the ruleset, the roll-up `CodeQL` required (from GitHub Advanced Security, integration 57789, or from no integration), which never posts on a trial commit, a required `Analyze (<language>)` check while the repository's CodeQL default setup is configured (read on the owner login only for such a base), and on agent-team and each project the App posts for `agent-review` not pinned to the App.
  It fails too when agent-team's own base has no merge queue, since CI runs every test before a merge only on the queue's trial commit; any other project's base with no queue is not named.
  Each fix is Daniel's step 6 below on the repository, but a listed project's missing pin, whose fix is step 3 of "Other projects behind the reviewer App"; a base's rules or a default setup that cannot be read fails it too, with the `github login` line's fix.
  It passes naming each queued project with its queue's settings, as "conventioner (dev on Chan-Software-Services/Conventioner: merge, build 2, merge 5, timeout 240 min)", each project the App posts for adding the App's pin.
- `tests/merge-queue-drill` proves the path on a scratch repository (`sops/drills.md`, the merge queue drill), which is run before a base first gets a queue.

## A file outside the scope

A change that turns out to need a file its approved scope does not name merges with no ask when the review confirms the file.

- The brief of every review lists each changed path outside the approved scope, a rename's old path too, by the rule the merge judges with (`in_scope` in `bin/lib/ledger.jq`).
- For each, the reviewer answers whether the approved change needs it, and whether the plan's goal and decisions stay as they are.
  Yes to both puts the path in the verdict's `confirmed`, with a reason of one line, which the `review` event carries.
  A path the change does not need is a finding, and one whose need is unclear is left out of `confirmed` and explained in the review.
- Only the review that stands for the head confirms: a later review that does not name the path takes the confirmation away, and a clean catch-up keeps it, as it keeps the pass.
  A guard review neither confirms a path nor takes a confirmation away, a caught-up head's too, and a review logged with no `confirmed` confirms nothing.
- A guarded path is confirmed like any other, and its line in the merge's post says it is guarded.
- An approval that recorded no scope holds the PR to none, so there is nothing to confirm.

## The plan approval

- Daniel approves a plan through the plan ask, which lists `scope.txt`, and the coordinator logs their yes with `team-log T<n> plan-approved by=Daniel ask=<id> message=<id>`.
  That yes is what their part of the merge rests on: no second word is asked for.
- The coordinator approves a small plan itself with `team-log T<n> plan-approved by=coordinator`, on any project.
  It logs its ruling on the plan first, `team-log T<n> ruling on=plan`, since `team-log` refuses its approval with no such ruling since the task's latest approval or withdrawal.
- The coordinator may also approve a plan again that changed since its approval, once it has read the change, but only within what Daniel approved.
  Where Daniel approved a plan of the task and recorded its scope, `team-log` refuses a coordinator's approval whose `scope.txt` holds a path Daniel's latest approval does not cover, itself or by a directory above it: "Daniel's approval at <ts> does not cover <paths>: take them out of scope.txt, or put the plan to Daniel again".
  It refuses one with no `scope.txt` there too.
  An approval of Daniel's that recorded no scope, and a task they never approved, are held to neither.
  This judges plans: a file that a finished change needed outside the scope is the reviewer's to confirm, and `scope.txt` stays as approved ("A file outside the scope").
- `team-log` records what was approved itself, never from the command line: `plan`, each of `tasks/T<n>/plan.md` in the team home, and `spec.md` and `scope.txt` in the task directory of the worktree of the task's first project, each that exists there, to its sha256; and `scope`, `scope.txt`'s non-blank lines, each a clean repository path, a directory ending in `/`.
- `team-log` refuses a `by` but the two, Daniel's approval with no `ask` or `message`, an ask the task never logged or a message sent before it, the coordinator's with either, a closed task, no `plan.md`, a task whose first project's worktree is not a directory on this machine, since its `spec.md` and `scope.txt` could not be hashed, and a second approval whose `by` and `plan` equal the one standing.
- Once any of the files changes after the approval, a small task's builder's own new `spec.md` aside, the PR does not merge, and `team-merge` names each file, until the plan is approved again.
  A worktree that is not on this machine reads as a changed plan, so the merge runs on the machine that holds it.
- Daniel withdraws a task's plan approval with a message, logged `team-log T<n> plan-approval-withdrawn message=<id>`, which `team-log` refuses when no approval stands: it stops the task's build, every hand-off of `team-next` and every builder or reviewer launch of `team-worker` refused naming it, and its merges with it, until Daniel approves the plan again, since `team-log` then refuses the coordinator's approval.
  It is a separate act from stopping merges, which leaves the build going.

## The guarded paths

- `bin/lib/guarded` holds the paths a change to which needs a guard review, and which the merge's post names to Daniel.
  `team-next` and `team-merge` read the list from their own checkout, so a PR cannot loosen its own gate or naming.
- Its six areas, in its order: `ci`, `migrations`, `deploy`, `permissions`, `secrets` and `guardrails` (`guarded_areas` in `bin/lib/ledger.jq`).
- A line's area may be followed by `@<project>`, the registry name of the one project it applies to (Conventioner's auth code is `permissions@conventioner`), or `@own`, the team's own project (every agent-team line is `guardrails@own`); a line with no `@` applies to every project.
- Each pattern is matched case-insensitively against the whole path, and again with its camelCase humps split off, each rename's old path too.
- Test configs, `scripts/`, dependencies, the agents' instruction files and names that merely hold an auth word are left off on purpose; the reviewer still names an area by what the code does, in a file of any name, which makes the change guarded, and the post names that area when no path of the PR is on the list.
- A project whose auth code moves to a file of another name has it added to the list by an agent-team PR.

## How Daniel stops merges and gives them back

- Daniel stops merges in one message, in `#coordinator` or a task's thread, for one task, one project or every project, and gives them back the same way.
- The coordinator logs the stop, a `merge-default-withdrawn`, with `team-log T<n> merge-default-withdrawn scope=<task|project|all> message=<id> channel=<id>`, and the giving back, a `merge-default-restored`, with `team-log T<n> merge-default-restored scope=<task|project|all> message=<id> channel=<id>`.
  The two kinds keep the names they had when merges rested on a word.
- `scope=task` covers the PRs of the task it is logged under; a registered project's name, every task's PRs in that project; `all`, every project.
- `T<n>` is the task in whose thread Daniel said it, or, said in `#coordinator`, the task it came up in or any open task; `channel` is where the message is.
- For a PR, the latest of the two kinds and the circuit breaker's trip (`merge-breaker-tripped`) whose scope covers it decides, over the whole ledger, and merges go on unless that is a stop or a trip.
  So a giving back of `all` gives back every task and project withdrawn by name before it, and a stop of `all` stops every project, whatever was given back before; to give back all but one project, give back `all`, then stop that one.
- A stop holds whatever message it names, since it only stops merges: `team-merge` never reads it back.
- A giving back holds only when Discord shows its message from an author in `allowFrom`, in `#coordinator` or the thread of the task it was logged under; while the latest event that covers a PR is a giving back that does not read back, the PR does not merge.
- `team-log` refuses a scope that is neither `task`, `all` nor a registered project, `task` on a closed task, a message or channel that is no Discord id, a channel that is neither `#coordinator`'s nor the task's latest thread, and a giving back when no PR it covers has a stop or a trip as its latest covering event; a second stop is logged, since it is harmless.
- `team project --check` refuses a project named `task`, `all` or `own`.
- Nothing checks what Daniel's message says, so the coordinator logs only a message that stops merges or gives them back, and asks in one line when it leaves the scope unclear.
- Two more things of Daniel's stop a merge: a hold on the task, logged `held`, stops its merges with its work until they lift it, and marking a PR as a draft on GitHub stops that PR.
- After a stop for a PR in the merge queue, the coordinator runs `team-merge T<n>`, which takes it out.

## A word typed in the coordinator's session

A plan approval or a script's yes that Daniel types in the coordinator's own session, its terminal or the Claude app, is a request, never the word.
Nothing proves to a script who typed a prompt, while a door (Discord is the one built today) records who wrote a message, and the scripts read it back.

- The coordinator posts at once in the task's thread, with `team post T<n>`, what it will do, and says so in the session.
  The post names, for a plan, the plan ask's id; for a script, the ask's id and the script's path.
  It ends "Reply yes here.", or, while the thread holds another question open, "Reply `yes <name>` here.", the name being the ask's id; a bare yes to such a post is asked again.
- Daniel's reply there is the word, logged and checked as any other, with the reply's own message id: `plan-approved by=Daniel` with the plan ask's id, or `team answer` for a script.
- A plan or a script that was never asked about is asked first, with `team ask`, whose question takes the post's place.
- With no reply nothing happens: the ask stays open.
- Any other word a script reads back (a giving back, a hold's lift, a schedule) is a request too, asked for where that word counts.
- A typed "merge it" asks for nothing a script reads: the coordinator runs `team-merge T<n>`, which merges once the gates hold, and says what holds it back when they do not.
- A typed "no", hold or withdrawal is never a request, since it only stops work: the coordinator stops at once, posts in the thread what Daniel typed and what it stopped, and logs at once the event that stops it: `held` for the task, `plan-approval-withdrawn` for its plan approval, or `merge-default-withdrawn` for merges.
  Its `message`, a command's `<their message id>` included, is the id of that post, its `channel`, on the last, the thread, and its `note` Daniel's typed words, since no script reads that message back.
  When the post fails it logs the same event at once all the same, `message` the id of the thread itself, which the ledger holds, and posts once the door is back: a stop never waits for a door.
  For a stop with no thread, as a stop of merges for every project may be, the post goes in `#coordinator`, and when it fails `message` and `channel` are both that channel's id, which `team-log` takes.
- "Hand off" typed there counts by itself; the `handoff` skill says what is no typed turn.

## The circuit breaker

The circuit breaker watches the unattended merges of agent-team, which every merge `team-merge` makes there now is: a `merged` event whose `approval` is `default`, and, from before T1093, one with `delegation` or `carried`.
No merge of another project is watched.

- A revert of an unattended merge within 7 days trips it: a commit whose message says "This reverts commit <sha>", naming the merge commit or a commit it brought in, that holds the merge commit and whose committer date is at most 7 days after it (`breaker_trips` in `bin/lib/team.sh`).
- `team-merge` looks for one before it judges the gates on agent-team, in the base's commits of the last 30 days, so a revert merged outside `team-merge` counts, and again in a PR's own commits once it has merged it, so a revert PR trips it as it merges.
- It appends `merge-breaker-tripped` once for each revert, under the reverted merge's task, and says so; the coordinator tells Daniel at once.
- A trip stops merges for agent-team, as a `merge-default-withdrawn` of the project does, a plan Daniel approved included.
- While a fetch fails, whether a merge holds cannot be told now, and a trip that could not be appended refuses the merge, saying to run `team-merge` again.
- Daniel lifts it by giving merges back for the project or every project (`merge-default-restored`), and the same revert trips nothing again.
- The waiting list shows "Merges stopped for project <p> since <ts>: the circuit breaker, <revert7> reverted", linking the reverted PR, and `team-snapshot` "Merges stopped for project <p> since <ts>: the circuit breaker (<revert7> reverted <url>, <task>)".
- A revert with no "This reverts commit" line, such as a fix by hand, trips nothing, so Daniel stops merges with a message then.

## What never merges by itself

- A release to `main`: it stays Daniel's own, outside `team-merge`.
- With the worker login on, a merge by a session's own login into a base with an update rule it never bypasses, or into a queued base of a pull request without the reviewer App's `agent-review`: GitHub refuses both.
- A PR with any gate unmet ("The gates"), whoever asks for it.
- A PR of agent-team while the reviewer App is off, or its check is not pinned on the base.
- A PR of a task whose deliverable is `pr-with-proof`, or that changes a `docs/proofs/*.md` file, with a proof `proof_check` finds wanting: missing, misshapen, covering a path the head lacks, or with no audit, a stale one, one bound to another blob, or one that is split or reversed.
  `team-next T<n> --ci` prints `merge proof:` with the remedy in place of the merge line, and `team-merge` refuses before any effect; with `teamd` not answering, `team-merge --holds` exits 75.
- A PR that builds a screen Daniel picked (the `Pick:` line in `spec.md`) with something `pick_check` finds wanting: a pick that is not the one the line names, no comparison at the reviewed head, a picture without its pair as it was compared, a pair not in the task's thread, a difference Daniel has not accepted, an ask about an earlier comparison still open, or an answer of Daniel's that asks for fixes at that head.
  Each reason `team-merge` gives ends with the command that clears it or, for a pick that is not the one the line names, with what to put right; a check that could not be made (the head not fetched, the pick not read) gives only why.
  A clean merge of the base by `team-catch-up` keeps the comparison; any other new head needs its own.
  Daniel is asked about the differences, never about the merge: once they keep it as built, the PR merges by itself when the other gates pass.

## What the coordinator does

- On a reviewer's pass on a PR, `team-next` launches the guard review a guarded change needs too ("The guard review") and says to arm the checks wait, `team-next T<n> --ci` with Bash `run_in_background`; once the checks pass, that wait prints "merge: <facts>" and runs `team-merge T<n>` itself, when the gates the ledger shows hold; else it prints "merge held: <facts>; <each reason>", and "merge waits: <what stands>; the sweep names it once that clears" while an ask of the task is open or a park stands.
  Either line also ends with the task's rulings since its latest `merged` (any project), or since it opened with none: "; rulings: (1) <level>: <what>; why: <why>; if wrong: <cost> ...", at most 10 listed and the trivial ones counted, and a flag, "; with no ruling: questions ...; launches past asks ...", naming each worker question that no `ruling` answers and that was not put to Daniel with `team ask --from`, and each launch past an ask that no `ruling` answers; the coordinator passes both on to Daniel, on either line, in its post to the task's thread with `team post T<n> --file <text>`.
- A failure of the PR's own goes back to the builder from that wait as a fix round, and an infrastructure failure is rerun once (a check with no runner for 20 minutes never), then named in a `blocked:` line.
  A round that reruns the failed check green on the same head ends with the builder's report, after which the checks wait waits on that head again, so arm `team-next T<n> --ci` once more.
  After each `team-catch-up`, the first or a later one, the wait is on the merge that catch-up made.
- A check the base newly requires strands no reviewed PR behind its base: GitHub runs a check only on a commit pushed since the base required it, so a head lacks it until a merge of the base, and `team-merge` refuses a head lacking a required check on any base.
  `team-catch-up T<n>` makes that merge when the merge is clean, every check the head has passed and none is failing or pending (a check no merge waits on aside), on a base with a merge queue too, and names each required check the head lacked; only a missing `agent-review`, when the base or the project requires it, still refuses it, since no run of the merge makes that one.
  The checks wait then waits on the merge's checks, a red one going back as a round as any failure does, and `team-merge` refuses the merge while a required check is still missing on it.
  That wait holds every check the base's rules require but `agent-review`, which the reviewer sets at its verdict, beside the registry's `required_checks`, so a check the rules require that the merge never reports ends it red once the reading has stood for 2 minutes of looks, as the PR's own, going back as a round before any merge.
  `team-ci-wait` reads the rules at the wait's start; a read that fails is said on one line on stderr, and it holds the registry's checks alone until a later look's read succeeds, trying again before each look.
  So once a repository requires a new check, the coordinator catches up each open, reviewed PR behind its base that `team-merge` refuses as missing it.
- When a builder moves a task's work to a new branch for a new PR while its old PR stays open, log it before the reviewer passes the new head: `team-log T<n> branch-renamed project=<project> branch=<new branch> replaces=<old PR url>`.
  Until the builder's `pr` report names the new PR, a pass on the new branch's head is taken as a pass with no PR, which the old PR's head does not hold up, and the builder is told to go on; `team-next` on that `pr` report closes the old PR with a comment linking the new one (or prints the `gh pr close` command), and the new PR is the task's PR for `team-state`, the checks wait and `team-merge` from then on.
- The merge asks Daniel nothing, so after it the coordinator posts the merge line's notes, the review notes `team-next` queued among them, to the thread.
- When `team-sweep` names a `merge-due`, or `team-state T<n>` says `gates hold`, it runs `team-merge T<n>`; when the sweep names a `merge-held`, it clears the reason, as "When a gate does not hold" says, then runs `team-merge T<n>`.
- `team-state`'s line, shown while the task awaits merge with its plan approved, says `gates hold`, `merges stopped` or `gates do not hold: <the first reason>`; it adds GitHub's branch and files to the ledger's reasons, but reads neither the plan's files nor Daniel's message nor the checks, so it is the cue to try, never the merge's guarantee.
- `team-sweep`'s `merge-due` finding wakes the coordinator for a task awaiting merge with no ask open, no pause and no wait, the checks of its latest pass logged passed by the checks wait, no merge-base round in flight (a builder launch or `resumed` naming a merge-base brief, with no review since and a worker on it live), and a PR not merged whose gates hold on the ledger at the latest head the task logged; it reads no GitHub, so a path outside the scope, a guarded path the review did not name, a changed plan or a message that does not read back is `team-merge`'s to find.
- Its `merge-held` finding names a PR whose checks passed and whose gates do not hold, with the first reason; a PR whose merges are stopped raises none, nor one in whose project a guard review is unfinished.
- Its `ci-due` finding names a pass whose checks no wait has ended, and none of them was rerun, for 100 minutes, to arm `team-next T<n> --ci` again unless it is running.
  A second `--ci` armed beside a running one says the wait is already running and ends, waiting on nothing (`team-next`'s per-task lock).
- `team-merge` posts every merge in the task's thread alone: the PR, a line "It changes guarded paths: <paths> (<areas>)." when a path is on the list of "The guarded paths", else "Its review names guarded areas: <areas>." when the review named one, each path outside the approved scope that the review confirmed, with its reason and with no cap, the merge commit and how to revert it.
  The assistant's posted digest lists the merge under "Merged"; with no thread `team-merge` posts nothing; the coordinator posts with `team post` the text of any post it says failed.
  Under that post, when the merge changed, added or removed a picture under the directory the project's `kept_pictures` names, it posts one more message: the before and after of the most changed ones, with what each shows, and how many are new or gone, or that count alone when none changed.
  When those pictures cannot be made or sent, one line in the thread says so with the link to the pull request's files, and `team-merge` says why on stderr; the merge stands and nothing waits on it.
  When the merge's own post failed, it makes no pictures and says on stderr the two commands, `team screens` then `team post`, which the coordinator runs once it has posted the text.
- On a refusal, `team-merge` names every reason it cannot merge, each once, and merges nothing.
  It lists each gate that does not hold, then each failed check every merge gets, and ends with: "(clear each reason, then run team-merge <target> again)"; the coordinator asks Daniel for no merge, but clears what is named, as "When a gate does not hold" says.
  A last line saying instead that whether the merge holds cannot be told now says to run `team-merge` again once it can.
  A refusal for an attribution line in the PR's body is fixed by editing the body (`gh pr edit <url> --body-file <file>`), which moves no head.
  No Markdown is read there either, so a line quoted inside a fenced code block counts too: a PR that documents the rule writes the phrase in backticks inside a sentence instead.
  A refusal for attribution lines is fixed first: `team-clean-messages <worktree>` strips them, its push, which the coordinator's settings deny it by hand, is the one line of a script it puts to Daniel with `team ask --script` and runs on their yes with `team-run-approved`, and the new head is reviewed again.
  On a branch the gate's mirror holds, it prints a second step after the push, `team-clean-messages <worktree> --clear-gate-lane`, which runs with the same OK once the push has landed, since the gate's next run would otherwise refuse the old commits.
  That step and the mirrors under `~/.no-mistakes/repos` are the coordinator's: `settings/worker.json` denies every worker the flag and any Bash call naming that path, and `coordinator.settings.json` denies neither.
- After a stop of merges, a giving back, a trip, a refused merge or a plan approval is logged, `teamd` rewrites the team home's `waiting.md`, and the list `team inbox --post` posts with it: it shows each stop of merges that stands ("-# Merges stopped for <T<n>, project <name> or every project> since <link>") and a trip in its own words, and lists no PR.
  What the ledger cannot show, the new head's commits and paths, stays `team-merge`'s to check.
- `team-snapshot` gives at session start one line per stop of merges that stands: "Merges stopped for <T<n>, project <name> or every project> since <ts> (Discord message <id>, <task>)".
- While the reviewer App is off, no reader says the gates of a PR of agent-team hold: `merge_gates` gives it the one reason above, so `team-next` prints `merge held` for its PRs and the sweep raises `merge-held` for them.

## agent-team behind the reviewer App

agent-team's PRs change the guards themselves, so it merges unattended only behind a check no session's token can post, the reviewer App's (T243).

- The reviewer App is one GitHub App owned by `chanjdaniel`, with Checks read and write and Metadata read and no webhook, installed on the organization `Chan-Software-Services` for all its repositories.
- `bin/lib/review-app` names it, one `id=<n>` and one `slug=<s>` line, a committed constant read by `review_app` in `bin/lib/team.sh`, never a registry key, since the registry is a record any session can edit; with no such file the App is off, and no PR of agent-team merges by itself.
- Its key is `~/.config/agent-team/review-app.pem`, mode 600, the `review-app-key` entry of the team home's `machine/secrets.json`, restored by `team-secrets`; the worker and coordinator settings deny it to the `Read` and `Edit` tools and deny a Bash command naming its path (`*agent-team/review-app*`, `*.config/agent-team/*.pem*`, and a `cd` or `pushd` into `~/.config/agent-team`), and the load check's refusal probe tries the `Read` tool, two `cat` spellings, a `cd` and a `pushd` on it.
- `team-review-check <pr url> <sha> <success|failure> <summary>`, the coordinator's alone (a worker session is refused), posts `agent-review` as the App's check run on a PR's head, only when the task's latest review of that head has the verdict it posts, pass for success and findings for failure, and, as `team-review-check --merge-group <pr url> <trial sha>`, a success on the merge queue's trial commit for the PR, only under the proof of "Through the merge queue", since the queue requires the pinned check again on the commit it lands; it signs a JWT with the key, mints an installation token for the one repository with `checks: write` alone, posts and revokes the token, handing the JWT and the token to `curl` only on stdin.
- `team-next` runs it on a reviewer's `verdict` report, which `teamd` takes only from the session of the latest reviewer launch in the verdict's project, so the reviews of a task's PRs in two repositories run beside each other, after logging the review; a failed post exits 1 with the command to run again, the review staying logged.
  `team-catch-up` runs it on its clean merge of the base, in place of `team-review-status`, which refuses on agent-team while the App is on; `team-land` runs its `--merge-group` form on each trial commit; the reviewer sends its verdict only.
- `team-merge` refuses an agent-team PR unless the App's latest `agent-review` check run on the exact head is `success`, and names a commit status or another App's check of that name as such ("agent-review on the head is a commit status by <creator>, not the reviewer App's check").
  It also needs `dev`'s rules, its classic protection and its rulesets as `base_rules` in `bin/lib/team.sh` reads them, requiring `agent-review` from the App's id, with classic protection enforcing its required checks for everyone and no ruleset with a bypass actor, and the `merged` event logs the App's check run id as `check_run`.
- `team-doctor`'s `review app` line passes saying the App is off with no `bin/lib/review-app`, and otherwise fails, naming the first thing wrong, unless the key is in place with mode 600 and the base's rules of each project that is the team's own pin `agent-review` to the committed id, in its classic protection or a ruleset, with classic protection's `enforcement_level` `everyone` and no bypass actor on a ruleset.

What the App proves: that the coordinator's own scripts took a reviewer's verdict on that exact head, and GitHub then holds it, since a required check pinned to an App is met by no other source, administrators included.
The ledger still says what the review found (its `guarded` areas, its security and real-data counts), so `team-merge` needs both, and neither alone merges.
What it does not prove, each a speed bump against a steered session of the same OS user, behind the deny rules and the classifier alone:

- a session that reads the key can forge the check;
- a session that writes `~/agent-team/bin/` directly changes the scripts with no merge at all;
- a session that writes the ledger or the live checkout's `bin/lib/review-app` changes what `team-merge` reads on this machine, though GitHub's pin still refuses the merge, which is why `team-merge` checks the pin;
- a script run with `AGENT_TEAM_ROLE` cleared is not refused as a worker's;
- while the worker login is off, a merge by the raw API, around `team-merge`, skips its other rules (the approved plan, its scope, the findings rule), which GitHub does not hold;
- on a queued base, GitHub holds the pull request, the queue and the App's check, and the rules named above stay `team-merge`'s.

A second App check, posted by `team-merge` itself just before it merges and required by the protection, would put those rules behind the key too; it is a small follow-up, not part of T276.

### Daniel's steps, in order

These steps set the App up once, in T276, when a PR of agent-team still merged on Daniel's word for its head; no other project is touched.

1. After T276's second PR merges: create the App (github.com, Settings, Developer settings, GitHub Apps; no webhook; Checks read and write, Metadata read; installable on any account, since the organization installs it) and note its id.
2. Generate its private key and install the App on the organization `Chan-Software-Services`, for all its repositories.
3. Move the key to `~/.config/agent-team/review-app.pem` with mode 600, run `team-secrets save review-app-key` once the coordinator has added the manifest entry, delete the download, and restore it on the laptop.
4. Give the App's id in the task's thread; T276's third PR commits `bin/lib/review-app`; Daniel merges that PR on GitHub, since `team-merge` merges no PR of agent-team while the App is off.
5. The coordinator posts the App's check with `team-review-check` on every open agent-team PR reviewed before.
6. Require `agent-review`, pinned to the App's id, on `dev`: in its ruleset's `required_status_checks`, as `{"context": "agent-review", "integration_id": <the App's id>}`, beside each of the registry's `required_checks`, with the strict rule off (`strict_required_status_checks_policy` false), no bypass actor on the ruleset, and no classic protection left on `dev` beside it; the coordinator hands the `gh api` calls (the ruleset's `POST` or `PUT`, then the `DELETE` of the classic protection) with `team ask --script`.
   The ruleset is also where `dev`'s merge queue is set, once the merge queue drill has passed, with the settings "Through the merge queue" gives for a queued base: the merge method `MERGE`, the grouping `ALLGREEN`, at most 2 entries built and 5 merged at once, a minimum of 3 with a wait of 15 minutes and a check timeout of 240 minutes.
   On a base where CodeQL runs, as Conventioner's, the repository's CodeQL default setup is turned off first, and the ruleset requires the CodeQL workflow's `Analyze (<language>)` checks from GitHub Actions in place of the roll-up `CodeQL`, with a `code_scanning` rule for the tool `CodeQL` holding the alert thresholds the base had (on Conventioner, security alerts `medium_or_higher` and alerts `errors`).
   The ruleset bodies and the calls T464 gave the drill's repository, Conventioner and agent-team are in the team home's `tasks/T464/` (`daniel-steps.md` and its ruleset files), which this SOP never copies.
7. The coordinator runs the drill once and records it: a commit status `agent-review` success posted with Daniel's token on a scratch PR leaves it blocked on GitHub, and `team-merge` refuses it.
8. `team-doctor`'s `review app` line passes on both machines.

## Other projects behind the reviewer App

A project beside agent-team can have its `agent-review` posted by the reviewer App too, so that its base can require a check no session's token can post, and a queued base be held by its own rules with no update ruleset (`sops/machine-setup.md`, "What holds each base and `main`") (T687).

- `bin/lib/review-app-repos` names those projects' repositories, one `<owner>/<name>` line each, beside `bin/lib/review-app`: a committed constant read by `review_app_repos` and `review_app_repo_lines` in `bin/lib/team.sh`, never a registry key, and a guarded path, so the merge's post tells Daniel that a guarded path changed.
  It names `Chan-Software-Services/Conventioner`.
- It is read only while the App is on: with the App off, a listed project is held as before, and a malformed list is not read, so it can never stop the App being turned off.
  While the App is on, a malformed list (a line that is not `<owner>/<name>`, a directory in its place) stops every script that takes the bar, naming the file.
- A project is listed when the registry's `repo`, at the end of its moves (`bin/lib/repo-moves.json`), is a listed repository at the end of its moves, in any case.
  For a project other than the team's own, the bar (`own_bar` in `bin/lib/team.sh`, and `own_in` in `bin/lib/ledger.jq`) then says the App posts its `agent-review`, and the project is not the team's own; the team's own stays the team's own, listed or not.
- With the App on, a listed project gets the App's check on every path as agent-team does: the reviewer sets no status and sends its verdict, `team-review-status` refuses it, `team-next` posts the App's check on the reviewed head, `team-catch-up` on its clean merge and `team-land` on each trial commit, and `team-merge` refuses a head without the App's `success`, naming a commit status or another App's check as such.
- None of agent-team's `@own` lines of `bin/lib/guarded` apply to it.
  `team-merge` also needs its base's rules to pin `agent-review` to the App, as on agent-team, its reason naming the project.
- `team-doctor`'s `review app` line reads each listed project's base after the team's own, failing on a missing pin with step 3 below as its fix, fails on a malformed list before it reads the registry, and warns naming a listed repository no registered project has, since no project gets the App from it.
  Its `merge queue` line requires the App's pin on a listed project's queued base, with the same fix.

### The steps, in order

The list lands in the PR that commits it; these steps hold Conventioner's `dev` by its own rules, and must all be done before Conventioner's next merge into `dev`.

1. Daniel: check that the reviewer App's installation on `Chan-Software-Services` covers Conventioner; it was installed for all the organization's repositories, so nothing may need changing.
2. The coordinator: post the App's check with `team-review-check`, from `~/agent-team`, on every open Conventioner PR whose head a task's review passed, so none loses its `agent-review` at step 3; a PR no task's `pr` event names, such as Dependabot's, gets none, as on agent-team.
3. Daniel: in Conventioner's `dev` ruleset 27548362, pin the required check `agent-review` to the App, as `{"context": "agent-review", "integration_id": 5727451}`; the strict rule stays off, and the ruleset keeps no bypass actor and `dev` no classic protection.
4. The coordinator: run `team-doctor` from the PR's worktree's `bin/` at the PR's head, whose `review app` and `merge queue` lines pass naming Conventioner, then run `team-merge` on the PR, whose merge post names its guarded paths.
5. The coordinator, after the merge: post the App's check again on any open Conventioner PR reviewed since step 2.
6. Daniel: turn off Conventioner's `dev` update ruleset 28442483; then `team-doctor`'s `worker login` line passes Conventioner's `dev` the queued way, naming it, and its merge queue lands PRs.

## The retired words

- T276 retired the plan-time word (`merge-preapproved`, withdrawn by `merge-preapproval-withdrawn`, for a project that opted in with the registry's `merge_with_plan`) and the old standing word (`merge-standing`, withdrawn by `merge-standing-withdrawn`, for one project or all), and the merge gates stand in their place.
- T1093 retired the word for one PR's head (`merge-approved`) and Daniel's standing merge word of T938 (`merge-delegated`, withdrawn by `merge-delegation-withdrawn`), since a PR merges once its gates pass.
- `team-log` refuses a new line of any of the seven kinds, saying what stands in its place; the contract keeps them, so `--check` still passes the lines logged before.
- Those lines are history: `team-merge` reads none of them and no reader takes one for a merge word.
- Two kinds still settle an ask (`settles` in `bin/lib/ledger.jq`, read wherever an ask's state is): a `merge-preapproved` the ask of its id, and a `merge-approved` an ask with no script whose text names its URL.
- `team-time` still reads the plan-time word's two kinds, and a `merge-approved` as the end of a wait for Daniel's word and the start of the merging phase.
- `team project --check` refuses `merge_with_plan` as retired, naming T276.
- A `merged` event's `approval` of `plan` or `standing` names one of them.
