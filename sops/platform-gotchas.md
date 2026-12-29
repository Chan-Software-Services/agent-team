# SOP: platform gotchas

Every worker reads this before its first command, as its brief says.
Each entry is a general rule about the tools the team runs on (Claude Code, git, the gate, Docker, the machine), with why it holds and where the team hit it.
The retro proposes adding, merging and dropping entries, and Daniel approves every change, which lands through a PR on the code repository, since this file is code.
A `Seen:` line's `tasks/`, `memory/` and ledger citations are records: read them in the team home, never in the code checkout.

## Keep a background session's working files out of `.claude/` directories, except `.claude/worktrees/`

Why: Claude Code protects `.claude/` paths, so allow rules never pre-approve a write there and every write prompts, which a background session cannot answer.

Seen: T16 ticket 04's load check, whose sessions in `.claude/load-check/wt` blocked on their first write (ledger 2026-10-22T14:09:42Z; T16 build note 04, archived under `tasks/T16/` at its close).

## Never run a command that may call `sudo`, and leave to Daniel what needs it: a system package, a daemon restart

Why: with no terminal each `sudo` attempt counts as a failed login, enough of them lock Daniel's account, and installer flags and system package steps call it unasked; after the machine's packages are upgraded, a daemon keeps running its old binaries until that restart, so check that it answers (`docker info`) before a heavy run.

Seen: T18, whose test script's Playwright `--with-deps` locked Daniel's account (ledger 2026-10-22T12:16:15Z, `tasks/T18/plan.md`); T5, T12 and T15, which waited on Daniel's Docker restart (ledger 2026-10-22T00:09:49Z to 2026-10-22T11:08:03Z).

## Treat any commit that lands on a PR after its review as unreviewed

Why: a review reads one head, and a tool may commit on its own after it: the gate's steps commit after the team's first review, which is why a gated PR is re-reviewed, and its ci step pushed "apply CI fixes" commits even after that re-review had read the head, until the gated delivery skipped that step.

Seen: T4 and T18, whose reviews found such commits (`tasks/T4/scratch/review.md`, `tasks/T18/scratch/review.md`); T5, where one set a `verified` date that had not come yet (`tasks/T5/brief-revert.md`).

## Wait for work with a command that ends when the work does, never a self-set timer or a loop that may never end

Why: auto mode refuses a timer as persistence, three refusals in a row leave a background session on a prompt nobody sees, and commands such as `team-ci-wait` and `docker compose up --wait` wait without one.
The wait must end on its own too: `gh pr checks --watch` reads each check's status, so a job whose status GitHub lost keeps it waiting forever, and Claude Code moves a foreground call to the background after 10 minutes, so the session ends its turn and waits unseen; `team-ci-wait`, which the coordinator's checks wait (`team-next T<n> --ci`) runs and a worker may run by hand, each with Bash `run_in_background`, names such a stuck check and always ends.

Seen: T17 ticket 08, whose builder stuck on that prompt and was relaunched (ledger 2026-10-22T14:40:56Z); T121, whose builder `21de9a86` watched PR 217's checks for 7 hours after run 41110572636 completed with its `e2e` job still `in_progress`, until the coordinator killed the watch (2026-10-30T19:02:24Z to 2026-10-31T02:09:45Z).

## When a tool rewrites the remote branch under you, start a fresh local branch from the remote one under a new name and carry your commits over

Why: a reset throws away local commits and auto mode refuses it, a force-push throws away what the tool pushed, and a forced delete of the stale local branch (`git branch -D`) is refused too, so leave it for the task's close.

Seen: T12 and T22 (twice), whose gate rebased and force-pushed their branches (ledger 2026-10-22T12:05:30Z, 2026-10-23T13:57:02Z); T115, whose builder went on under `-r2` once `git branch -D` was refused (2026-10-30T06:38:26Z).

## Permission rules match a Bash call's whole text: pin a rule's fixed parts on both sides of each `*`, and make each call one action with no prose in it

Why: `*` matches any text, spaces and other arguments included, a rule whose one `*` ends it after a space also matches the command with nothing there (two, as `**`, keep the space required), and a deny rule or auto mode judges the whole call, so a rule matches more commands than it looks, and one matching part (a word in a commit message, a grep pattern or a heredoc, or one guarded step of a chain) refuses the whole call; write messages and file contents with the Write or Edit tool and pass the file (`git commit -F <file>`, `gh pr edit --body-file <file>`), and run each commit, push and edit as its own call.
A call that sets git's config, a token or the role for one run (`git -c`, `GIT_CONFIG_*`, `GH_TOKEN`, `AGENT_TEAM_ROLE`) is refused too: a check that needs one sets it in the test's own code, and a plan asks for it there.

Seen: T172's planner's heredoc of ticket files, refused whole for prose naming `team-worker` (2026-11-01T05:44:17Z); T94's and T113's read of `git config core.hooksPath`, which the write rule `git config core.hooksPath *` matched with nothing after the key (2026-10-29T09:24:23Z, 23:45:43Z), until T134 ended the write rules in `**`; T449's and T486's planned git config runs (2026-11-16T23:40:31Z, 2026-11-18T02:35:29Z), the second parking T486 on Daniel's ruling.

## To know what a CI or deploy run built, read the commit its checkout fetched, never the run's branch and commit label

Why: GitHub labels a run started by another workflow (`workflow_run`) or a schedule with the default branch and that branch's tip when it started, whatever it checked out, so the label can name code that never ran; the checkout step's log (`HEAD is now at`) and `workflow_run.head_sha` say what did.

Seen: T24's force-push, where a Deploy labelled "dev 5694c2af" had deployed `main` at `0fa47646`, and production was nearly migrated for code it did not run (ledger 2026-10-23T15:13:26Z to 15:20:46Z; `tasks/T29/scratch/early-finding.md`).

## Make scratch under the job's tmp or `.scratch/task/work/` and leave it there; remove or kill nothing you did not make

Why: the sessions on a machine share `/tmp` and the process table, so a glob or a name match reaches other sessions' live files and processes, and a delete or kill the guards cannot read before it runs is refused, your own scratch's too; none is needed, since the job's tmp goes with the job and `team-close` archives the task directory, so kill only a process id you noted when you started it.

Seen: T44's builder, whose `rm -rf` of every `bats-run-*` under `$TMPDIR` took other sessions' live test directories (ledger 2026-10-25T02:59:06Z); T687, T703 and T680, whose removals of their own scratch were refused (2026-12-02T14:45:12Z, 2026-12-04T02:42:18Z, 01:45:12Z).

## Write a file with the Write tool, or by its absolute path under `.scratch/` spelled out in the redirect, and put a loop, a timing or a parse in a script file there and run that

Why: a hook on planners, topic sessions and reviewers (`scratch-only-edits`) reads a call that holds `>`, `tee`, `ln`, `link` or `cp`, and refuses the whole call when it cannot tell where that call writes: a relative target on a line after a `cd`, a target or a command word from a variable whose value it does not know (`"$@"` too), or the name `IFS` (but an empty `IFS=` before a command), in a `grep` pattern too; it refuses the Write tool outside `.scratch/` too, the job's tmp included.
Write the script with the Write tool, one that writes nowhere else, and run it by its path (`bash <path>`).

Seen: 167 refusals from 2026-12-07 to 2026-12-21, about 97 of them a relative target; 45 from 2026-12-23T20:12:17Z to 2026-12-25T21:52:07Z, 17 of them `IFS` or a command word from a variable (T1016, T1067 and T1074 among them).

## Give each heredoc of a call a word of its own, one that no line of its text holds, or write a file's text with the Write tool

Why: a heredoc ends at the first line that is its word alone, so a text that holds that line, as a test with a heredoc of its own does, ends it early, and Bash runs the rest of the text as commands, with your own home and files.
`command-guard` refuses a call of more than one line in which a heredoc's word stands alone on two lines, or is quoted or escaped in any way but `'WORD'`, `"WORD"` or `\WORD`, but it does not see every heredoc that ends early.

Seen: a builder's test, written into a `.bats` file by a `python3 -I -` heredoc whose text held a heredoc with the same word; the rest ran with the real home and overwrote the machine's `capacity.json`, which stopped every launch for 3h25m (2026-12-28, `tasks/T1161/plan.md`).

## Read nothing under `/proc`, nor the machine's load by `uptime`

Why: a rule refuses the whole call that reads a file there, as with `cat` or `grep`, and gives no reason, and the team's own locks and room check already hold heavy runs back.
Run the command you wanted, without the read, and leave the machine's processor and load out of a proof.

Seen: 20 refusals in 15 tasks from 2026-12-23T22:02:14Z to 2026-12-25T11:07:27Z, 12 of the load and 8 of `cpuinfo`, `stat`, `pressure`, `sys` or a process's `fd` (T1016, T1017, T1063 and T1074 among them).
