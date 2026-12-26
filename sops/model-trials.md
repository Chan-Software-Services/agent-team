# SOP: trialling a cheaper model on one role, or a setup change

Written on 2026-10-27 by T52, for the first trial: Sonnet 5.5 for reviewers.
A later trial, of builders say, follows the same method with its own role.
A trial starts only on Daniel's word, and only Daniel's word keeps or ends its model.
It covers setup trials too, since T247: a toolkit, hook or instruction that claims to save tokens is trialled by the same measures, as "Trialling a setup change" below says.

## How a role gets a model

- Every session's model and effort come from the team home's `models.toml`, one line per choice, the most specific line naming each wins (`sops/models.md`, `team models --help=full`).
  It ships with one line, `"default" = { model = "opus", effort = "high" }`, so every role runs on Opus 5.6 at `high` until a line says otherwise.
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
   A line naming only a model takes the effort of the most specific line that names one, `default`'s `high` as the file ships, and with no line naming one the settings' word, which for Sonnet 5.6 may be its own default, `medium`; so a trial line reads `{ model = "sonnet", effort = "high" }` unless Daniel picks another effort, and holds whatever the lines above it become.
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
In each task's report the arm's rows are those whose `toolkits` hold the trial's toolkit; a project's other toolkits make rows of their own (`["browser"]` and `["browser", "rust"]`, say), each counted in its arm by whether it holds the trial's toolkit.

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

### The first setup trial: CodeGraph on Conventioner (closed)

- The arm was the codegraph toolkit on Conventioner's builders and reviewers, which printed a banner at session start to locate code with `codegraph explore` first.
- Both arms carried the user CLAUDE.md's CodeGraph instruction, to reach for CodeGraph where a `.codegraph/` directory exists, and on 2026-11-09 every Conventioner slot had one holding only its tracked `.gitignore`, with no index.
  So the trial began as a built index plus the banner against uninitialised slots, never CodeGraph against no mention of it.
- Outcome: dropped, on Daniel's word of 2026-12-23 (H513), for every role and project, with no further comparison; no arm note was written.
- What was known then: 72 of 213 worker sessions of 2026-12-21 to 2026-12-23 called it, nothing measured showed a gain or a loss, since sessions chose for themselves whether to use it, about 47% of agent-team's code lines were in languages it does not index, and its index step ran out its time limit at launches on a loaded machine (the team home's `assistant/research/2026-12-23-codegraph-keep-or-drop.md`).

### The second setup trial: language servers

The arm is `--toolkit lsp` (`toolkits/lsp/README.md`): the `LSP` tool over a TypeScript and JavaScript server and a Python server, whose errors and warnings come after each edit of a file they serve, and a two-line banner.
The trial runs on agent-team now and on Conventioner from 2026-12-19, each with an alternation and a `<start>` of its own, and each project's arms are reported apart.
A small pilot comes first, since cost figures mean nothing until the arm's sessions are seen to use the servers.

Before the arm starts, the coordinator, in this order:

1. Asks Daniel for their yes on installing the language servers on this machine, and installs nothing without it.
2. Runs `servers/install` in the code checkout, and sees `team-doctor`'s `servers` line pass.
3. Lists `lsp` in agent-team's `toolkits`, as step 2 of "Before the setup trial" says.
4. Runs `team-load-check --toolkit lsp`, `team-load-check` and `team-load-check --context --toolkit lsp`, each of which must pass.
   The first must say that the `LSP` tool is listed and that both servers, `typescript` and `pyright`, answered, and the second, the control arm's proof, `no LSP tool, as no given toolkit declares a language server`.
5. Notes `<start>`.

The arm:

- Every other agent-team task opened after `<start>` and not given the `rust` toolkit gets `--toolkit lsp` on its planner, when it has one, and on its first builder.
  The coordinator launches that first builder with the flag, since a builder never takes its planner's toolkits; `team-next` then carries it on to the task's later builders and its reviewers.
- A task given `rust` at any launch is in neither arm, since rust-analyzer gives its sessions the `LSP` tool anyway.
- Conventioner joins once Daniel has lifted the hold on its tasks and the coordinator has listed `lsp` in its `toolkits`.
- After the first arm builder that edited a served file, the coordinator checks that its row's `diagnostic_sets` (`team-tokens --json --task T<n>`, in `outcomes.language_servers`) is the sum of the counts that the transcripts of the builder sessions in that row give, since the shape of a diagnostics attachment was read from Claude Code's binary and never seen in a worker's transcript.
  For each transcript, the first command prints how many attachments of each type it has, and the second how many files with a diagnostic its `diagnostics` ones name:

  ```bash
  jq -Rr 'fromjson? | .attachment?.type? // empty' <transcript> | sort | uniq -c
  jq -nR '[inputs | fromjson? | objects | select(.isSidechain != true) | .attachment? | objects | select(.type == "diagnostics") | [.files | arrays[] | objects | select(any(.diagnostics | arrays[]; type == "object")) | .uri | strings] | unique | length] | add // 0' <transcript>
  ```

  The check fails when the second command's counts do not add up to the row's, when they are all 0 though the first lists `diagnostics`, or when the first lists none though the builder's edits left type errors.
  Then no diagnostics figure is read until `team-tokens` is fixed.

The pilot:

- It runs to about ten counted tasks per arm in each project.
- On both arms it counts only the tasks whose PR changes a `.py`, `.pyi`, `.js`, `.jsx`, `.mjs`, `.cjs`, `.ts`, `.tsx`, `.mts` or `.cts` file (`gh pr view <n> --repo <repo> --json files`), so that tasks the servers cannot help do not swamp the shares.
- Its measures are the rows of `outcomes.language_servers` in `team-tokens --json --task T<n>`, their counts summed over each arm's counted tasks and each share taken from the sums, never as a mean of the tasks' shares:
  - by role, the share of sessions that called the `LSP` tool (`lsp_sessions` over `sessions`), and its calls per session (`lsp_calls` over `sessions`);
  - the diagnosed share, over the builder rows: the builder sessions that edited a served file and got a diagnostic (`diagnosed_sessions` over `served_edit_sessions`).
- `served_edit_sessions` counts edits by the edit tools alone, never one made by a Bash command, so it may be small, and the note gives the count behind each share.
  It also counts `.rs` files, which the `rust` toolkit serves and this arm does not, so a builder session that edited `.rs` files and no other served one, by its time rows' `counts.edits` (`team-tokens time`), is taken out of it.
- The stop rule: the trial stops after the pilot only when the arm's `LSP` share, over all its sessions, and its diagnosed share are both under a third.
  A share with no session behind it is unknown, not under a third.
- Either way the coordinator writes the pilot's note to Daniel, the shares first, and keeps it in the team home as `projects/<project>/setup-trials/<YYYY-MM-DD>-pilot-lsp.md`, the date the project's `<start>`'s.

The full trial follows only on Daniel's yes and their size.
It takes the measures of "The setup trial's measures", weighed by PR size as "The setup trial's baseline" says, and beside them, for each arm:

- From the same `outcomes.language_servers` rows, each role apart: the Read calls and the Bash search calls per session, a task's `read_calls_per_session` and `search_calls_per_session` each weighed by its `sessions`; the diagnostics acted on, `diagnostic_sets_acted` of `diagnostic_sets`; and the type errors caught before review, the builder rows' `error_sets_acted` of `error_sets`.
- A set is one file in one delivery of diagnostics, and it is acted on when the session edits that file again, by an edit tool, before the file's next diagnostics and before the session's end.
  That is an upper bound, since the later edit may have fixed something else, and the note says so.
- Memory: the median and the largest of its builder sessions' peaks, and for each the difference between the arms times three, the builders the team runs at once at the `minor` level.
  A median cannot be summed from the tasks' `memory_median_gib`, so it is read from this machine's cost lines, with the arm's counted tasks named in `tasks`:

  ```bash
  jq -nR --argjson tasks '["T<n>", "T<m>"]' '[inputs | fromjson? | objects | select(.kind == "session:builder" and (.session | type) == "string" and (.peak_bytes | type) == "number" and (.task | IN($tasks[])))] | group_by(.session[:8]) | map((map(.peak_bytes) | max) / 1073741824) | sort | select(length > 0) | {sessions: length, median_gib: ((.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2), largest_gib: last}' ~/.local/state/agent-team/capacity/costs.jsonl
  ```

Its notes are `projects/<project>/setup-trials/<YYYY-MM-DD>-builder-lsp.md` and `-reviewer-lsp.md`, and it ends as "The end of a setup trial" says.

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
