# SOP: trialling a cheaper model on one role, or a setup change

Written on 2026-10-27 by T52, for the first trial: Sonnet 5.5 for reviewers.
A later trial, of builders say, follows the same method with its own role.
A trial starts only on Daniel's word, and only Daniel's word keeps or ends its model.
It covers setup trials too, since T247: a toolkit, hook or instruction that claims to save tokens is trialled by the same measures, as "Trialling a setup change" below says.

## How a role gets a model

- Every session's model and effort come from the team home's `models.toml`, one line per choice, the most specific line naming each wins (`sops/models.md`, `team models --help=full`).
  It ships with one line, `"default" = { model = "opus", effort = "high" }`, so every role runs on Opus 5.5 at `high` until a line says otherwise.
- A trial arm is a line: `"reviewer.rereview" = { model = "sonnet" }` puts every re-review on Sonnet, `"builder path=small" = { model = "sonnet", effort = "high" }` every small task's builders, and `"reviewer project=conventioner"` one project's reviewers.
  `team models resolve` and `team models list` say which line decides each category before the next launch, and the next launch of the category takes it, an open task's included.
- A per-task arm is still the task's builder model: `team-open --builder-model <alias>` names it on the task's `opened` event as `builder_model`, and `team-worker` launches every builder of the task on it, in each of the task's projects' worktrees, a fix round's, `team-next`'s hand-offs and `--fill`'s ticket builders, and a resume's, a level's or a recovery's relaunch among them, so a task stays in its arm through every relaunch.
  With no `--builder-model`, the task names none, and its builders take the config's builder line at each launch.
  A builder launched with `team-worker --model <alias>` switches its task's builder model: every later builder launch of the task with no `--model` takes that one.
  `team-worker --model default` is the way back to the config: it passes the config's word for that launch, and for a task's builder of a task that has a builder model ends it from then on.
  The task's latest builder launch decides, so a builder launch on the config's or the settings' word, or a legacy one that logged no model, leaves the task none; a task opened before 2026-11-17, which has no `builder_model`, keeps the model of its latest builder launch when that one was on a named `--model <alias>` or logged a `model` with no `model_from`.
- `team-worker --model <alias>` launches one planner or reviewer on another model than the config's, for a paired review below, and the launch logs that model, as `model_from` `launch`; a builder's `--model` is its task's from then on, as above.
- `team-worker` passes the chosen model to `claude --bg` as `--model` and the chosen effort as `--effort`, and logs on the launch event `category`, `model` with `model_from` (`launch`, `task`, `config`, `settings` or `default`), and `effort` with `effort_from` (`config`, `settings` or `default`), so the ledger tells a trial's sessions from the baseline's by category and model alike.
  A launch no line names a model or effort for passes neither, and logs the settings' word as written, an alias such as `opus` as much as a model id: `model_from` `settings`, and with none `model` `default`, Claude Code's own default, and the same for the effort.
  So `model` is the model a session was asked for, and only `reply_models` (below) says what it ran on.
  A launch from before 2026-11-17 logged no `model` when none was named, and ran on the settings' model; one from before 2026-11-24 logged no `category` or `effort`, and one of those with `model_from` `registry` ran on the registry's retired `models` table.
- So one baseline is two rows: wherever launches are grouped by `model` (`team-time --json`'s `by_role_model`, `team-tokens`' `reviewer_models` and `builder_models`), the baseline's launches since 2026-11-17 are a row by its word (`opus` today), and the earlier ones are in `default`; add the two for the baseline.
- An ops session never takes `--model` or a task's builder model: it runs on the config's `ops` line, which changes only on Daniel's word.
  T0's launches take their `<role>.load-check` lines and no task's builder model.
- To read back what a session ran on, `team-tokens --json --task T<n>`'s `outcomes.reviewer_models` and `outcomes.builder_models` give each launch model's row with `reply_models`, the models its sessions' replies ran on, read from their transcripts.

## Before the trial

1. Daniel says yes to the trial, its project, its role and its model, and to the size (20 trial reviews unless they pick another number).
2. The effort is the baseline's, named in the trial's line beside its model.
   A line naming only a model takes the effort of the most specific line that names one, `default`'s `high` as the file ships, and with no line naming one the settings' word, which for Sonnet 5.5 may be its own default, `medium`; so a trial line reads `{ model = "sonnet", effort = "high" }` unless Daniel picks another effort, and holds whatever the lines above it become.
3. The coordinator edits `models.toml`, runs `team models --check`, checks with `team models resolve` that the trial's category resolves to the trial's model and effort, commits it as a records commit, and notes the trial's start time, `<start>`.

## While it runs

- Every launch of the trial's category runs on the trial model, and its launch event's `effort` must be the trial's, with `effort_from` `config`.
  The first trial review's transcript shows the effort it ran at, one count per value, no content: `jq -r 'select(.type == "assistant") | .effort' <transcript> | sort | uniq -c` must say the launch event's `effort`.
  If either does not, stop the trial and fix the line before counting any review.
- **The paired reviews.** For each of the first five trial reviews, an Opus reviewer reviews the same head too.
  Once the trial reviewer has reported and its session has ended (the two share the session name `T<n>-reviewer`), the coordinator launches `team-worker T<n> reviewer <worktree> --model opus -- <brief>`.
  Its brief names the trial review's head commit and not the PR, so it reviews `origin/<base>...<head>` whatever the builder has pushed since and, as a review with no PR, writes nothing to GitHub; and it names the file to write in place of `review.md`, which holds the trial review: `.scratch/task/paired-review-<k>.md`.
  The paired review never reaches the builder, `team-close` archives it into the team home with the task's scratch, and the coordinator logs no `review` event for it.
  The coordinator then compares the two finding lists item by item: each finding is in both, in the trial review only or in the paired one only, and each one found by only one is judged real or not, with why.
- When something real turns up that a passing trial review missed, the coordinator tells Daniel at once; Daniel may end the trial early.

## The measures

Each measure is taken per review, for the trial's reviews and for the baseline's.

| Measure | Where it comes from |
| - | - |
| Blocking findings and notes sent back | The ledger's `review` events: the share with `verdict` `findings`, and the notes sent back per review, the length of `sent_back`; since T659's merge a review sends back no plain note alone, only beside a serious finding, so a span across it counts fewer plain notes sent back |
| Re-review rounds per PR | `team-time --json`'s `reviews` (reviews and findings per PR, a review's PR the latest `pr` event before it), and `team-tokens --json`'s `rereviews` |
| Issues found after a passing review that it should have caught | By the gate after the pass (a later `gate-run` on the PR with a `cause` of `review`, `notes` or `gate-finding`), by a later review of the same PR, or by Daniel; the coordinator judges each and lists it with where it was found |
| $w per review | `team-tokens --json --task T<n>` for each of the project's tasks in the window: `outcomes.reviewer_models`, the trial model's row against the baseline's (`default`, or the baseline's model by name for a launch since 2026-11-17), whose `reply_models` must show the model each ran on |

The paired reviews' own launches log `opus`, so their $w is a row of their own in `reviewer_models`: the cost of the check, never part of the baseline.

## The baseline

- The baseline is the same project's Opus reviews before `<start>`: reviewer launches on the baseline's model (no `model`, or `model_from` `settings`, `default`, or `config` on the line the baseline ran on), from the weeks before the trial, back to the first with usage in the team home's `usage/` (`team-tokens`'s `sources`).
- Reviews are matched by PR size, the lines a PR changes (`gh pr view <n> --repo <repo> --json additions,deletions`, added and deleted together), in four buckets: under 100, 100 to 499, 500 to 1,999, and 2,000 or more.
  Each baseline measure is weighed to the trial's mix of buckets, so a trial of small PRs is never compared with a baseline of large ones.
- A bucket with no baseline review is left out of both sides, and the note says so.

## The end

- After the trial's 20th review (or Daniel's number), the coordinator writes a short note to Daniel and keeps it in the team home as `projects/<project>/model-trials/<YYYY-MM-DD>-<role>-<model>.md`, the date `<start>`'s.
- The note gives each measure for the trial and the baseline, each with the count of reviews behind it and the bucket mix; the five paired comparisons, finding by finding; the effort each side ran at; and the $w the trial model saved per review and over the trial.
- Daniel decides: the trial's line stays, as the category's new choice, or goes, by a records change to `models.toml` either way.

## Trialling a setup change

A toolkit, hook or instruction that claims to save tokens is kept only on a measured trial and Daniel's word, as a model is.
T239 (`tasks/T239/scratch/report.md`) is why: each token-saving method it judged claimed a saving on its own benchmark or surface, yet in the post's test of whole task runs two of them spent more tokens than the baseline (Context Mode 68% more, Mandarin 46%).
So a change's own numbers never keep it: only the team's own tasks with and without it, measured as below, and Daniel's decision on them.

### Before the setup trial

1. Daniel says yes to the change, its project, the roles it is for and the size.
2. The coordinator lists a toolkit in the project's `toolkits` in the team home's `projects.toml`, a records-only commit after `team project --check` passes, since those are the toolkits a worker of the project may be given (`team project --help=full`).
3. The coordinator notes the trial's start time, `<start>`.

### The arm

- A change that can be a toolkit is one: the coordinator gives `--toolkit <name>` to the first builder of every other task of the project opened after `<start>`, in the order they open, and not to the tasks between them.
- `team-next` launches a task's later builders with the toolkits of its latest builder launch, and its reviewers with those of its latest reviewer launch, else of its latest builder launch, each read among the task's launches in the launch's project first, else among all of them, so a task stays in its first builder's arm and a repository's worker carries another's toolkits only when its project has no launch of its own.
  A launch by hand (a resume, a replacement) gives the same `--toolkit`s as the task's latest launch of that role, else of its latest builder launch, so no task mixes arms.
- The ledger's launch events log each launch's `toolkits`, which tells the arms apart, and the measures below split by them.
- A change that cannot be a toolkit (a role prompt's wording or a setting, say) is trialled by alternating weeks from `<start>`: on in the first week, off in the second, and so on, each week's launches its arm, measured with `--since` and `--until` set to the week; the closing note says which form the trial took.

### The size

Daniel's number: 40 tickets done per arm for a builder-side change, and 40 reviews per arm for a reviewer-side one, unless they pick another.
At about 40 tickets per arm the trial detects a difference in builder $w per ticket of about 25% or more, assuming a spread of about the mean, which T239 could not measure; the note reports the spread it finds.

### The setup trial's measures

Each measure is taken per task, with `--task T<n>`, over the trial's tasks (the arm) and the tasks between them (the baseline): the project's tasks opened after `<start>` whose PR is merged or closed by the trial's end, `<end>`, which each report takes as `--until <end>`.
So a task opened before `<start>`, which also has no toolkit, never counts as baseline, and a task still in flight, with $w but no ticket done yet, counts in neither arm.
In each task's report the arm's rows are those whose `toolkits` hold the trial's toolkit; a project's other toolkits make rows of their own (`["browser"]` and `["browser", "codegraph"]`, say), each counted in its arm by whether it holds the trial's toolkit.

| Measure | Where it comes from |
| - | - |
| Builder $w per ticket done | `team-tokens --json --task T<n>`: `outcomes.builder_toolkits`, its rows by `project` and `toolkits`, their `tickets_done` and `w` (a ticket done counted for the builder launch that delivered it), summed over each arm's tasks |
| Reviewer $w per review | The same report's `outcomes.reviewer_toolkits`: `reviews` and `w` (a review counted for the reviewer launch that wrote it), summed over each arm's tasks |
| Findings share and notes sent back per review | The ledger's `review` events, as the model trial's measures are taken: the share with `verdict` `findings` (which `outcomes.reviewer_toolkits`'s `findings` over `reviews` gives per task), and the notes sent back per review, the length of `sent_back`, over each arm's tasks; since T659's merge a review sends back no plain note alone, only beside a serious finding, so a span across it counts fewer plain notes sent back |
| Re-review rounds per PR | `team-time --json --task T<n>`'s `reviews` and `team-tokens --json --task T<n>`'s `rereviews`, for each of the arm's tasks |
| Wall time per worker | `team-time --json --task T<n>`: `workers.lifetimes`, each lifetime's `minutes` by its `role` and `toolkits`, over each arm's tasks |

The same reports over the whole window, `team-tokens --json --since <start> --until <end>`'s toolkit rows and `team-time --json --since <start> --until <end>`'s `workers.stats.by_role_project_toolkits`, give a quick read while the trial runs, never the note's figures: they also hold the project's tasks opened before `<start>`, all in the baseline, and the $w of tasks not done by `--until`.

### The setup trial's baseline

- The baseline is the same project's launches without the toolkit in the same window: the tasks between the trial's, so both arms see the same weeks of the project's work.
- Each task is weighed by its PR's size in the model trial's four buckets (see "The baseline" above), its measures taken with `--task T<n>` as above, and the baseline weighed to the trial arm's mix of buckets; a bucket with no baseline task is left out of both sides, and the note says so.

### The stop rule

The coordinator tells Daniel at once when the trial arm's findings share or its re-review rounds per PR rise above the baseline's, and Daniel may end the trial there.

### The end of a setup trial

- Once each arm reaches the size, the coordinator writes a short note to Daniel and keeps it in the team home as `projects/<project>/setup-trials/<YYYY-MM-DD>-<role>-<toolkit>.md`, the date `<start>`'s.
- The note gives each measure for both arms, each with the counts of launches, tickets done or reviews behind it and the bucket mix, the spread of builder $w per ticket, and the $w the change saved or cost per ticket or review and over the trial.
- Daniel decides: the toolkit stays in the project's `toolkits` and the coordinator gives it to the project's builders and reviewers by default, or it leaves the registry, by a records change to `projects.toml` either way.

### The first setup trial: CodeGraph on Conventioner

- The arm was the codegraph toolkit on Conventioner's builders and reviewers, which printed a banner at session start to locate code with `codegraph explore` first.
- Both arms carried the user CLAUDE.md's CodeGraph instruction, to reach for CodeGraph where a `.codegraph/` directory exists, and on 2026-11-09 every Conventioner slot had one holding only its tracked `.gitignore`, with no index.
  So the trial began as a built index plus the banner against uninitialised slots, never CodeGraph against no mention of it.
  Since the change that pinned CodeGraph 1.6.5, on Daniel's word (2026-11-29), every worker session's own hook, `bin/hooks/codegraph-sync`, builds or syncs its slot's index in either arm, so from then on the arms differed by the banner alone.
- The arms stopped for tasks opened after T737's merge, on Daniel's word (T737 Q1), and the toolkit and its banner are gone; the trial is left open and unconcluded, with no note written.
- From then on every planner, builder and reviewer in an indexed worktree gets CodeGraph's read-only MCP server, the search reminder hook (`team hook codegraph-reminder`) and its role's CodeGraph line, with no arm to compare.
- The measure is `team uptake codegraph`, read from the sessions' own transcripts: the share of sessions calling CodeGraph, the calls per session, the first call's position and the searches and reads beside them, by role, with `--split` at T737's merge for the before and after.
  `team uptake codegraph --project conventioner --since 2026-11-14T00:18:18Z` gives the trial's before; once about ten tasks have run after the merge, the coordinator puts the after reading and its stop rule (CodeGraph used by under a third of sessions) to Daniel.

## The builders' autocompaction trial

Daniel's word, 2026-12-01: whether builders compact earlier, at 120k, than at the context mark (`bin/lib/context-mark`, 250k), measured by task.

- The arms: `team-worker` gives each task's builders one arm, 120k or the mark, as its header says.
  A task's first builder launch takes the arm opposite to the latest task's on the same model family (Opus, Sonnet), the mark for a family's first, and every later builder launch of the task keeps it, a ticket's, a fix round's, a resume's and one on another model among them.
  A task whose first builder launch came before the trial, or while it was off, stays out of it, at the mark.
  The arm is read from the ledger before the launch and logged after it, with no lock between, so two tasks' first builder launches on one family at once can both take the same arm; the arms may drift by such a pair, which the table's tasks per arm show.
- Each builder launch in the trial logs its arm as `autocompact_arm`, beside its `autocompact`; the builder role's "Compact instructions" section holds in both arms.
- The measures: `team-tokens`' builder arms table (`builder_arms` in `--json`, beside `builder_compactions`), per arm its tasks and tickets done, and per ticket its review rounds, CI failures, builder tokens and $w, and compactions.
  A task that logs no `ticket-done`, its PR carrying its tickets, counts one ticket per PR it merged, as the end's count of tickets does.
  Quality comes first (review rounds and CI failures per ticket), then cost (tokens and compactions per ticket).
- The end: at about 30 tickets per arm or on 2026-12-08, whichever comes first, the coordinator reports the table to Daniel, who decides; 120k is adopted only if quality is no worse and cost is lower.
- The abort: from the third day, if the 120k arm averages a full review round more per ticket than the other, or a builder visibly loses its place after a compaction (redoing finished work, losing its ticket), every builder goes back to the mark.
  The coordinator writes `trial=off` as the one line of the team home's `autocompact-trial`, commits it as a records commit, and tells Daniel.
  From the next launch every builder compacts at the mark and logs no arm, and no new task takes one; `trial=on`, or no file, turns the trial back on, each task in its own arm.
  A file that does not read refuses every task's builder launch, naming the file, until it is fixed.
- A task's tickets after the switch went off still count in its arm though its builders ran at the mark, so the trial's figures end at the switch: `team-tokens --until <the time of its commit>`.
