# The Rust core: design and port map

The team's core (the scripts in `bin/`, their library and their hooks) is being ported to Rust, step by step.
This doc is the one place that says what the core is, how its parts agree and where each part of today's team lands.
It states the design in the present tense, and what was decided when is in the [decisions index](#decisions-index).

## How it is kept

- The prose is written by hand (H178).
- Of built code the doc takes only what another part relies on (T1034 verdict): a promise a crate makes to another crate, a caller or a step to come, stated once, with the decision that fixed it.
  What one crate does inside itself (a constant's value, a function's or file's name, a refusal's words, a retry's schedule, what a test fake does) is said by its test's name and the command's `--help`, never here.
  A sentence is such when it would change with that crate's code and no decision, and no other crate, caller or later step relies on it; a PR that would correct one deletes it, once a test's name says the same.
  Git and the PR say what added a thing; `team check` holds only this, and a reviewer the rest:
  - [R:doc.no-attribution] No line of the Rust core doc outside its decisions index names, in a wording the rule's pattern reads, the task or the done step that added a thing.
- A table that restates data sits between a pair of markers and is data, not prose: `<!-- data: <name> -->` before it and `<!-- /data: <name> -->` after it, each on its own line (T648 Q1).
  The marked tables are `steps`, `machines`, `port-map-commands`, `port-map-hooks`, `port-map-library`, `port-map-kinds`, `port-map-new-kinds`, `port-map-records` and `decisions`.
  Each is generated from its source or checked against it (H262 Q2).
  `team check` does both ([The order of work](#the-order-of-work)):
  - It generates `port-map-kinds`' "Writers the contract allows" column while bash writes, a column step 8 deletes, and `machines`' States column.
  - It checks the rest; step 8 deletes `port-map-commands` and `port-map-hooks` with the bash and leaves `port-map-library` only its rows that stay or come after the core, each of the three keeping a row for whatever macOS still runs ([What the kernel cannot hold](#what-the-kernel-cannot-hold)).
  - `steps`, `port-map-new-kinds` and the hand-written columns of every table are their own source, edited in place.
- A decision is cited once, at the statement it decides, as its id in parentheses, and the [decisions index](#decisions-index) says what each id is, what it supersedes and the section it lands in, or an ADR's link, for a decision whose home is an ADR (H271 Q2).
  A decision's record never comes here.
  The index stays written by hand and is checked: `team check` holds its "Lands in" column ([R:doc.decisions-index]), and from step 6 `teamd`'s decision check compares its "Supersedes" column with the hand-offs' links ([The machines](#the-machines)) (T677 Q7).
- Prose cites a rule of the registry as `[R:<id>]`, and a line that begins with `[R:<id>]` states that rule, its text held to the registry's sentence by `team check` ([Verification](#verification)).
- An agent-team spec has a `## Rust core` section (`team-tickets --check` refuses one without it): where the change lands (crate, seam, config) and the design statements and table rows of this doc it adds or changes, or `none`, as for behaviour a test names.
- A PR that adds, renames or removes a `bin/` script, a ledger event kind or a config file changes its row in the [port map](#the-port-map) in the same PR; the reviewer checks that the spec's section, this doc and the change agree.
- A step of the port reads this doc first; when it replaces a script, it deletes the bash and the script's row together, and the names of the crate's tests and the command's `--help` take over.
- A step's last PR fills its row's `Done by` in the `steps` table with the step's task, `T<n>`, which is `-` until then, and removes from the sections it changed what they say of a transition it ended; once that task closes, an architecture review falls due while reviews are scheduled and none is open (`bin/lib/architecture status`).
- The design sections bind a step; the crate names, the port map's rows and each statement a section marks as a proposal are proposals, which the step that reaches one confirms or changes in its own PR.
- A choice still open is listed under [Open](#open) with the step that needs it and who decides, and is never written as decided.
- `team check` holds the doc to four more rules (T648 Q8):
  - [R:doc.no-retired-name] No retired name, an `_Avoid_` entry of `CONTEXT.md`, is used in the Rust core doc outside its decisions index or in `CONTEXT.md` outside its `_Avoid_` lines.
  - [R:doc.decisions-index] Each decision of the Rust core doc's index lands in one section that exists and is cited there once and nowhere else, or in an ADR that lists it in its sources, or in the index, or is superseded by another row, and in the last three is cited nowhere, and every citation is an id of the index.
  - [R:doc.port-template] Each port's subsection of the Rust core doc holds the template's seven parts, each once and in order.
  - [R:doc.steps] Each step of the Rust core doc's steps table is a whole number, with a lower-case letter or without but never both for one number, and comes after the step above it; its Needs is - or earlier steps or their phases joined by a comma, and its Done by is - or a task id.
- `team check` holds the doc's tables to five more rules:
  - [R:doc.generated-columns] The Kind and Writers the contract allows cells of the port map's kinds table, and the Machine and States cells of the machines table for each machine `team-model` holds, are those the event enum, the contract's writers and the machines' tables give, and `team check --write` rewrites the Writers the contract allows and States cells.
  - [R:doc.port-map-paths] Each path of the port map's commands, hooks and library tables is in the checkout.
  - [R:doc.bin-has-row] Each file under `bin/` but `bin/lib/vendor/` has a row of the port map's commands, hooks or library table, or is under a directory's row.
  - [R:doc.records-paths] Each path of a row of the port map's records table whose Where is the code is in the checkout.
  - [R:doc.new-kinds] A kind of the port map's new kinds table that the event enum has is in a row whose Step cell says in parentheses what is still to build.

Sources, each a path in the team home, which this doc summarises and never replaces:

- The consolidation design, `assistant/handoffs/H1.md`.
- Step 1's plan, `tasks/T370/plan.md`.
- The agreed shape, `assistant/research/2026-11-27-assistants-learnings-agreed-shape.md`.
- The formalizing report, `assistant/research/2026-11-28-formalizing-rules-and-decisions.md`.
- The harness reports, `assistant/research/2026-11-29-harness-lock-in-and-seams.md` and `assistant/research/2026-11-29-opencode-corollaries.md`.
- The interface notes, `assistant/research/2026-11-23-agent-team-interfaces.md` and `assistant/research/2026-11-23-interfaces-requirements.md`.
- The consolidation review, `assistant/research/2026-11-29-rust-core-consolidation-review.md`.
- The synthesis of the crate reviews, `tasks/T767/scratch/report.md`.
- The toolkits and playbooks design, `tasks/T764/scratch/report.md`.
- The guard census, `tasks/T779/scratch/report.md`.

## What the core is

The core is the team's process, made deterministic: code runs the process and models make judgments, and state lives in the records, so any session can end and another go on (H1 s3).
`teamd` is a deterministic lifecycle engine, with three kinds of model session around it: judgment (the coordinator and judgment sessions, deciding what code cannot), work (planners, builders, reviewers and ops, confined, reporting through typed reports) and conversation (the assistant and topic sessions) (H259 result).

The core is responsible for seven things:

1. The ledger, the one log every fact of the team is appended to ([The record](#the-record)).
2. The read models, which answer every question about the team's state from the ledger ([The record](#the-record)).
3. The typed machines, one for each stateful thing ([The machines](#the-machines)).
4. Effects, everything the core does outside itself ([Effects and failure](#effects-and-failure)).
5. Authority, what may grant an action and what may only narrow one ([Authority](#authority)).
6. Sessions, the model runs it starts, watches and ends ([The engine and its processes](#the-engine-and-its-processes)).
7. The lease, which says the machine that holds the team ([The engine and its processes](#the-engine-and-its-processes)).

It is not responsible for judgment, which is a model's; for rendering, which is a door's; for the operating system, which is the platform's; or for a harness's internals, which are its adapter's.
`teamd` calls no model: the one model-judged check of the design runs in a harness's adapter ([Authority](#authority)).
The log is the transport: a thing is recorded before anyone is told, a notice is only a hint to look, and a worker's report is checked by the engine before it becomes a fact (H1 d4).
The core is Rust; the MCP servers and toolkits stay in JavaScript (`servers/`, `toolkits/`), but for the team's own, `team mcp` ([Ports and adapters](#ports-and-adapters)), and the vendored tools, the role prompts, the templates and the SOPs stay as they are, being text (H1 d2).

Daniel and the coordinator get fewer and more specific asks from it, each with its exact target, and silence when nothing needs them.
Nobody pastes a worker's message, re-arms a watch or carries a rule in memory.

## Principles

Every decision of the core passes these seven principles, and a proposal that fails one is changed, or the principle is, by Daniel (H271 Q1).

- [P1, one log](adr/0001-one-log.md)
- [P2, typed machines](adr/0002-typed-machines.md)
- [P3, a port for every outside system](adr/0003-a-port-for-every-outside-system.md)
- [P4, authority is verified, never granted](adr/0004-authority-is-verified-never-granted.md)
- [P5, effects are claimed and settled](adr/0005-effects-are-claimed-and-settled.md)
- [P6, each rule is stated once](adr/0006-each-rule-is-stated-once.md)
- [P7, confinement is the boundary](adr/0007-confinement-is-the-boundary.md), narrowed for a harness's file tools by [ADR 0026](adr/0026-the-kernel-bounds-what-a-session-runs.md)

## Glossary

The team's glossary is [`CONTEXT.md`](../CONTEXT.md), which gives each concept one name, and the domain's words are H1's (H1 d9).
"Plan" means the planner's spec and tickets, and the coordinator's `plan.md` is the outline (H1 d10).
The retired names and senses are listed there, each name as an `_Avoid_` entry under the term to use in its place (T648 Q7).

## The record

One ledger, `ledger.jsonl` in the team home, append-only, is the only truth; every other store is a projection that replay rebuilds or a metric declared outside the truth ([P1](#principles)).

Events are one closed enum in `team-model`, one variant per kind.
A schema for clients that are not Rust is generated from `team-model`'s contract table, which tests hold equal to the enum, as `ledger-contract.json` is the contract today; step 5b generates it from the enum itself.
Every line appended from step 2's switch carries `v`, its schema version (1 from step 2, 2 from step 4, 3 from step 5b, 4 with the `setting` kind), `team-model` upcasts an older line to the current one, each version's step run in order, and the ledger is never rewritten (H271 Q4).
Lines written before step 2 carry none and read as version 0.
Every line names its writer, the script or the engine's program that logged it, from schema version 3; a kind the enum does not name is refused at every version, but for the two historical kinds on a version 0 line; and a change that adds a kind or a field a fold reads raises the version ([ADR 2026-12-27-an-event-records-the-fact-its-readers-would-guess](adr/2026-12-27-an-event-records-the-fact-its-readers-would-guess.md)).
The kinds and fields named for Discord (`thread`, `interview-thread`, `walk-note`, `image-posted`, `image-retracted`, and the Discord fields of 23 kinds) are door-neutral, and each reference to a door's message or conversation is an opaque reference, the door's kind and its id (H273 Q13).
The enum's names and its opaque references are door-neutral from step 2 (`thread` is `Conversation`, `interview-thread` `InterviewConversation`, `walk-note` `WalkMessage`, `image-posted` `AttachmentPosted`, `image-retracted` `AttachmentRetracted`, and a `discord_` field drops its prefix, `discord_thread` becoming `conversation`), and the wire carries them from schema version 2, at step 4 (T674 Q1): the kinds `conversation`, `interview-conversation`, `walk-message`, `attachment-posted` and `attachment-retracted`, the fields `conversation`, `message`, `channel`, `conversation_kind` and `conversations`, and a door's reference as an object naming its door, `{"door": "discord", "id": "<digits>"}`.
`team-model`'s upcaster reads versions 0 and 1 from one table of the renames (`team_model::rename`), and bash's readers of the renamed kinds and fields read through `bin/lib/upcast.jq`, generated from the same table; `teamd ledger append` refuses a kind or field in version 1's name, naming the new one.
The append also reads each line back through the typed reader (`upcast`), at the current version, before it is written, and refuses one it cannot read, so no stored line is one the next replay skips.

Every entity has a team id, and an id from outside (a harness's session, a door's message, a PR) is an opaque reference with its adapter's kind, stored once, on the entity it belongs to (T648 gap8).
The team ids are a task's, a ticket's, an ask's, a park's, a hand-off's, an item's, a word's, a proposal's and a finding's, each validated on construction (`TaskId`, `TicketNumber`, `AskId`, `ParkId`, `HandoffId`, and from step 4 `ItemId`, `WordId`, `ProposalId` and `FindingId`).
An ask's id is a letter or digit, then letters, digits, dots, dashes and underscores, or the lone `-` that 12 `answered` lines from before November carry; `AskId` takes both, and `teamd` refuses the `-` for a new ask or answer.
A task id is `T<n>` or the one reserved word `team`, the task of the team's own lines, which `ledger-accepted`, `item-numbered`, `inbox-posted`, `queue-reviewed`, `preference`, `setting` and a proposal's kinds but `proposal-opened` always carry, `consulted` carries when the consult's task is none, unknown or closed, `consult-cited` carries for a citation in a text of no task, and which the effect kinds and an item's or a word's kinds carry for an effect, an item or a word of the team's own: the ledger contract refuses it on any other kind and `T<n>` on those it always goes on, the lifecycle table neither checks nor folds its lines, and every reader that lists tasks (`ledger_events` in `bin/lib/ledger.jq`, `teamd`'s report route) skips it (T716 q11).
From step 5c the `action-*` kinds carry `team` too, for an action of the team's own, as the coordinator's launch is.
An outside id is typed as an `ExternalRef`, its adapter (`DoorDiscord`, `HarnessClaudeCode` or `VcsGithub`) and its id, and a door's message, conversation or channel is a `DoorRef`, an `ExternalRef` whose adapter is a door; at step 2 only the door references in the event enum are typed so, a session and a PR staying strings.
The session machine is keyed by the task and the harness's own session id, a string, and a session's team id, with the type that maps it to an `ExternalRef` of its harness, comes at step 5c, as the park's, the hand-off's and the ticket's ids are typed and built but constructed nowhere yet, and the ask's only by `teamd`'s ask and answer; a word's with the word's machine at step 4, and an effect's id is its effect key.

Each line appended from step 2's switch carries `prev`, the sha256 in lowercase hex of the line before it without its newline when that line carries `v`, and otherwise of every byte of the ledger before it (for an empty ledger, the hash of nothing).
A chained line holds its own `prev`, so the hash of the last line commits to the whole ledger and is the chain head.
A JSON object with no `v` after the first chained line was written outside the Rust append, and any other line there (no JSON, a blank line, JSON that is no object, a torn last line) breaks the chain; `team-log --check` names each, and no line is rewritten to repair a break.
A line there that is not a JSON object is named as that, since nothing in it says who wrote it.
A handoff or a checkpoint writes the last sequence number and the chain head into the lease, and a resuming `teamd` refuses a ledger that does not extend it (H259 r4).
The chain shows a rewrite or a deletion in the middle and, with the lease, a truncation; it does not stop a forged append, which only `teamd` being the only writer does, and no worker's credentials reaching the team home (H258).
`teamd` logs each chain break and each unreadable line by its line number when a replay first finds it, `team status` counts both and `teamd ledger replay-check` lists them; neither holds an append.
The lease's anchor is the ledger's line count and chain head: each checkpoint that pushes the records writes it, as does each lease handoff's release, and each take checks that the ledger extends it.
Only `team lease take --accept-ledger`, typed on Daniel's terminal, passes a ledger that does not, and `teamd` records it as a `ledger-accepted` line (T716 Q4); the terminal is the `team` client's check, which reads the line from `/dev/tty`, or in a debug build alone from the path in `TEAM_LEASE_TTY`, and sends it in the body, so a call that fills that line in itself would pass it; `teamd` refuses such a call all the same, as every write of the lease, from a caller it finds under a launch the ledger holds ([Authority](#authority)).
Given with `--steal`, it takes a lost holder's lease as well, on the holder's name and then the ledger's line count, both typed (T767 Q13).
While a holding machine's ledger does not extend the anchor, its `teamd` refuses every append and `team status` shows the anchor.
No append is written before this machine's lease record is read under the ledger's lock, and an append is refused with the reason unless that record says this machine holds the lease.
The one exception is a home where no lease is known yet, with no lease record and either no probe or one that has seen no lease commit on origin, so a new clone of a team that has one appends until its watch's first read of origin.
A release or a fence does not take the ledger's lock, so one that lands while an append is being made, or whose file on this machine is not written yet, does not stop that append.
`teamd` checks the anchor again whenever it reads the whole ledger again, so a cut below the anchor, or a rewrite of the anchor's own line, refuses the next append after that reading.
There is one append path, and from step 3 `teamd` is the only writer ([Migration](#migration)).

Each side store becomes ledger events, a projection, a declared metric or text, but the lease, which is none of these (H272 Q9):

| Store | What it becomes |
| - | - |
| `sessions.jsonl` | Ledger events |
| `assistant/handoffs.jsonl`, `assistant/handoffs/` | Ledger events |
| `assistant/topics.jsonl` | Ledger events |
| `drills.jsonl` | Ledger events |
| `waiting.json` | Gone: its numbers ledger events (`item-numbered`, `inbox-posted`), the list the `waiting.md` projection |
| `waiting.md` | A projection |
| `notices.json` | Ledger events (step 4) |
| `tasks/queued/` | Gone: proposals, ledger events (step 4) |
| `proposals/` | Write-once body files, named by the sha256 the ledger's events carry ([ADR 0030](adr/0030-a-proposals-body-lives-in-a-write-once-file-named-by-its-hash.md)) |
| `consults/`, `tasks/<T>/consults/` | Write-once record files, named by the sha256 the ledger's `consulted` lines carry (the ADR of 2026-12-15 on consults) |
| `tasks/queue.md` | A projection |
| `level.jsonl` | A declared metric |
| `usage/` | A declared metric |
| `manual-steps.md` | Text |
| `memory/` | Text |
| The role prompts | Text |
| The lease | None of these, its own record ([The engine and its processes](#the-engine-and-its-processes)) |

The read models are the folds of the machines over the ledger, held in memory or in a store beside it, always rebuildable by replay; no command filters events itself.
Step 3 keeps the read models in memory, rebuilt by replay at each start of `teamd`, with no store, and a store is chosen by the step that first needs one; if it is SQLite, full-text search over the events' text is one more index (H259 r9).

## The machines

Every stateful thing is a typed machine in `team-model`, its states and allowed transitions as data or enums, tested the way `tests/lifecycle.bats` tests the lifecycle table; each is stored, its transitions being events, or derived on read from other events (H261).
In the word, item, effect and session machines, a state and an input that the table has no row for is a bug of the core, named as one, and never a refusal.

The table gives each machine its states, whether it is stored or derived, where it is today and the step that builds it (T648 Q4):

<!-- data: machines -->

| Machine | States | Stored or derived | Today | Step |
| - | - | - | - | - |
| Task lifecycle | status `unknown`, `legacy`, `open`, `closed`, `closed-own-retro`; phase `planning`, `building`, `in-review`, `awaiting-merge`, `merged-part`, `merged`; park cause `daniel-hold`, `ask`, `daniel`, `outside`, `task`, `worker`, `denial`, `room`, `stow`, `coordinator-hold`, `offline`, `limit`, `machine`, `shutdown` | Stored | `bin/lib/lifecycle.json`, `bin/lib/ledger.jq` | 2 |
| Plan | plan `drafted`, `approved`, `withdrawn`; version `approved`, `replaced`, `withdrawn` | Stored | `plan-approved` and its withdrawal | 2 |
| Ticket | Blocked, waiting, ready, running, done | Derived, from the plan's files, the launches and `ticket-done` | `bin/team-tickets` | 5b |
| Proposal | `proposed`, `approved`, `opened`, `dropped`, `expired` | Stored; its readiness in the queue (waiting, ready, taken) derived | `team_model::proposal`, which `teamd` writes through `team queue` and `team findings record`, its readiness `team_core::queue`'s | 4 |
| Item (request, attention item, notice, hand-off, to-do) | `opened`, `surfaced`, `reminded`, `answered`, `expired`, `closed` | Stored | `team_model::item` for requests, notices and to-dos; the problems `team-sweep` derives, `team-assistant`, `team-current`'s `next` and `watch` | 4 (requests, notices), 5b, 6 |
| Finding | `pending`, `kept`, `let-go`, `expired`, `sent-back` | Stored | `team_model::finding`, written by `teamd` (`team findings record` and `triage`, the heartbeat's expiry) | 4 |
| Effect | `claimed`, `done`, `failed` | Stored; interrupted derived, a claim with no settle at a start or takeover | Its kinds and machine, built at step 2, written by `teamd` alone | 2, 3, 5c |
| Action | Started, running a step, waiting, ended (done, failed, stopped) | Stored | none: every lifecycle action is a blocking script today | 5c |
| Word | `logged`, `deferred`, `voided` | Stored | `team_model::word`, built | 4 |
| Session | life `launched`, `resumed`, `stowed`, `ended`; activity `busy`, `idle`, `stalled`, `waiting-on-permission`, `gone` | Both | Its life typed in `team_model::session` from `launch`, `stowed` and `closed`, which `teamd` folds to find a report's sender (step 3); `sessions.jsonl`, the rules of `team-sweep` | 3, 5b, 5c |
| Drill | Run, with its verdict; due derived | Stored | `drills.jsonl`, `bin/lib/drills.jq` | 5b |
| Health problem | Raised, alerting after a count of runs or a time, cleared | Derived, from each probe run and the machine's record of the last one; outside the ledger | `bin/lib/health.jq` | 5b |
| Lease and fence | `held`, `released` | Stored, in the lease's own record, outside the ledger; stale and lost derived; fenced and offline stored in the machine's own flag files | `team_model::lease`, its machine and decision table; `team-core`'s lease module, which reads and writes its record; `teamd`'s lease watch; `team-timers`' offline and back steps | 7 |
| Playbook step | Pending, waiting (a gate), running, done, failed, skipped, rolled back | Derived, from the run's step events | The release playbook's checklists, by hand | after |

<!-- /data: machines -->

Requests, attention items, notices, hand-offs and to-dos are five kinds of one item with one lifecycle (opened, surfaced, reminded, answered or expired, closed) and per-kind data: who owes, who waits, a priority, an expiry, a target.
Current items retire into requests at step 4, and health problems stay their own machine, since nobody answers one (H273 Q11).
The asks and owes of `tasks/current.md` and `assistant/current.md` are requests from step 4, `team ask` and `team owe`, and `team-current` refuses them, keeping only `next` and `watch` until step 5b's attention items take those too (T738 Q1).

A hand-off that records a decision carries two links: `supersedes`, the decisions it overrides, each by its id, and `lands_in`, where it lands, a section of this doc by its anchor, a rule's id, a task or a path, or `nowhere` with a reason.
The links are set when the item opens and changed only by an event.
Until step 6 they are the last two lines of the hand-off's body, `Supersedes: H<n>, ...` (or `Supersedes: none`) and then `Lands in: ...`.
The body is in `assistant/handoffs/H<n>.md`, above any answer appended to it, and `assistant/handoffs.jsonl` holds none of it, so step 6's import reads the two lines from that file into the item's fields (T677 Q8).
A hand-off with no such lines, or a malformed one, is imported with no links.

A proposal, which step 5b confirms:
An attention item and a notice are opened by a rule over the read model, as `team-sweep` derives its problems today, and `teamd` records each transition as an event under a stable key (the kind and the target), so an item's wait is measured and replayed.

What the core observes of a session, without asking it: its harness's list (state, harness id, start time), the time since its transcript was last written and the tool calls still running, its context size, a pending permission request, and whether its process tree is alive.

A workspace type and a deliverable type, each deliverable with its own check, are the route to work other than code, and a playbook's run fits them directly (H259 r10).

A task's path is one row of the lifecycle table: the phase its `opened` sets, who approves its plan before a build (`none`, `any` or `daniel`), its deliverable (`pr`, `pr-with-proof`, `report` or `answer`) and whether a proposal may carry it, and every reader of a path reads that row, never a list of its own (T895 d1).

A proposal still proposed 30 days after it was proposed expires at a heartbeat mark, and an approved one never does, so approved work stays Daniel's to drop (T738 Q7).
An opened proposal leaves the queue once its task merges whole or closes, but one whose task built by merging closed with no whole merge stays until `team queue drop` drops it, the only time an opened proposal may be dropped, and its work may then be proposed again under a new id (T738 f8).
A finding still pending 14 days after its review expires at a heartbeat mark too, whoever was to triage it, and the next architecture review's digest lists it once; a proposed review-notes proposal left with no finding pending or kept is dropped (T738 Q6).
A project's registry entry says who triages its plain notes, the architecture review (`design_watch`), the notes look (`notes_look`) or nobody, and in a project with the look a note marked as a fault a user would hit waits for no triage.

A queue audit, a task of the path `queue-audit`, reads every item of the queue in full, none skipped as unchanged (T1113 Q2), and one is due each week, once the allowance's weekly reset has passed since the last was opened, or 7 days after it with no reading of the reset (T1113 Q1).
`team queue audit` says whether one is due, lists every item for its readers and checks their rows, and writes nothing.

A notes look, a task of the path `notes-look`, sorts the waiting notes of a project whose `notes_look` is true and `design_watch` is not, and one is due for it when a note that can be read has a review older than the allowance's last weekly reset and its last look was opened before that reset, or there is none; with no reading of the reset, 7 days after the later of the last look's opening and the oldest such review.
A note can be read once its task has a merge later than its review, or has closed.
An open look holds the next one back unless it waits on Daniel, and a closed one whose planner never reported `done` does not count as the last.
`team findings look` says whether a project's look is due, lists what a look reads, checks the files a look writes and applies them.
Applying proposes one `work` proposal for each cause, gives each note it does not leave its fate through `team findings triage`'s write, and only then approves the causes, so no cause is ready while a note in its body has no fate.
A note that expired or got another fate meanwhile is named and left out of every approved body, a cause's proposal dropped or expired before its approval is named too while it holds notes, and a second run writes only what is missing.
A pattern's count is read from the ledger alone: the pattern each `finding-triaged` line of a patch names, and the state of the project's `search-<pattern>` proposals, which ends one count and starts the next.

A memory proposal is a proposal of kind `fact` or `rule`; a `rule` is checked for whether a script or a hook could enforce it and becomes a ticket if one can; `MEMORY.md` has a size cap and is scanned for invisible Unicode (H259 r8).
From step 4, `team-close` runs `team memory collect`, which opens one proposal per memory of the task's `memory.md` files, `rule` for a `feedback` memory and `fact` otherwise; the coordinator approves a fact at the close (T738 Q8), and a rule waits for its project's memory review, due by its own age (T1011 Q1); the coordinator's `team memory approve` content-scans a memory, stamps it with the day of the approval and files it as `memory/<project>/<name>.md` with its line in the topic note `--topic` names, `memory/<project>/topic-<name>.md`, or with `--standalone` in `MEMORY.md`, which a project that keeps topic notes must choose and which is refused past the index's headroom ([ADR 2026-12-18-a-memory-index-lists-topic-notes](adr/2026-12-18-a-memory-index-lists-topic-notes.md)), a `rule` only with `--rule`, the memory review's word, and `team memory ticket` turns a `rule` into a `work` proposal.
`team memory approve --replace` files a correction over the memory of its name, rewriting that memory's line where it is listed, and refuses a memory that carries `word` or `asked`.
`team memory regroup` rebuilds a project's topic notes and `MEMORY.md` from a map through `teamd`'s memory writer, leaving as it is a note that already says what the map says and warning of each line in it that is not the one its memory's description gives, and `--print-map` prints the map of what is there from the team home itself, with no `teamd`; `team memory check`, which `team-doctor`'s `memory index` line runs, reads from the team home the same way each project's index against its load cap and headroom, every memory file's reachability and each topic note's 4,096 bytes; both read through `team-core`'s one reader, so a project's directory that cannot be read fails either command, naming the path that could not be read, as a `memory/` that cannot be read, or a project's `MEMORY.md` that is a link or a directory, fails `team memory check`.
`teamd` stages the memory under the team home's ignored `.scratch/memory-filing/` before it logs `proposal-approved`, its text in `<proposal>.md` and where it goes in the record `<proposal>.json`, writes the line and the file, then removes both, and at each start on the holder it finishes a staged memory whose proposal is approved and removes one whose proposal is not, and a record with no text, but leaves staged, and names in its log, one whose record does not read, one whose topic note is gone and one that would land on what its approval did not judge.
No memory is approved while a copy of it that an older `teamd` staged stands under an old name, so a later start cannot file that copy's text in place of the approved one.
`team memory drop` of an approved memory still staged removes the staged copy when the file of its name does not hold its text, and a file that is there stays: each listing line on its name that is exactly the one the staged text gives becomes the one the file gives, or goes when the listing holds that one already, so a filing that wrote a memory's line and not its file is put right, a line that someone changed since is left, a file that does not read as a memory, or whose memory has another name, keeps its line, and with no file of that name every line on it goes.
A drop of an approved memory is refused while the file of its name is a link to nothing.
`teamd` finishes only what it staged and never refiles an approved memory from the ledger alone, since a wrong memory Daniel or the coordinator deleted by hand must stay deleted.
A memory's front matter may carry `checked`, the UTC day its text was last found right, that text's mark and who checked it; `until`, the condition that ends it, in the grammar of `team queue propose --after` less a proposal's id; `word`, the id of the words of Daniel's it records; and `asked`, the latest memory review that put a change of the memory to Daniel.
Its mark is taken of its text without the `metadata:`, `checked` and `asked` lines of its front matter, so `teamd`, which alone writes `checked` and `asked`, never changes a mark by writing them, and an edit of any line but those three does.
A memory is due for a check when its `until` is met or cannot be judged, when its file cannot be read as the memory of its name, when it was never checked or was edited since, and when its check is 14 days old (T1011 Q3), but not while the task its `asked` names is open; a waiting `rule` is due after the days `team memory due` prints.
`team memory due` names what is due in each project and whether the project's next memory review, a task of the path `memory-review`, is due, and writes nothing.
A memory review of a project also reads its standing text whole every 14 days.
`team memory revise` applies an open memory review's changes file, whose rows keep, replace, retire or ask about a memory and file, ticket or drop a waiting `rule`: `teamd` judges every row, a memory's by the mark of the text the review read, before it writes anything, and one wrong row refuses the whole file, while a run stopped midway is finished by the same file run again.
`team memory revise` replaces or retires a readable memory that carries `word` or `asked` only once the ledger holds Daniel's answer to the review's ask, but for its retirement once its `until` is met and for a replace that only adds a `word` or an `until` it lacked (T1011 Q2).
`team memory regroup` refuses, a dry run too, a map with a `retire` row for a memory that carries `word` or `asked`, naming each such memory, and writes nothing.
`team memory drop` of an approved memory proposal is refused when it would remove a memory file that carries `word` or `asked`, as the file reads at the drop, and then removes no line, file or staged copy and logs nothing, so the proposal keeps its state.

## Authority

The rule is [P4](#principles): every grant is an attested word of Daniel's, and tiers, taint, guards and the judged check only narrow.
A permission answer from a door's button is a single-use attestation bound to its request, and an action in the banned tier no button approves (H272 Q8).

The principals are Daniel through a door; the user at the command line; a session, by its kind, role and task; a door, by its token; and `teamd` itself (T648 Q3).
One table in `team-model`, the verbs table, gives each verb of the API its name, its route and who may call it (T1149 d2).
The socket's peer credentials say which local user spoke, and `teamd` refuses a peer of another user.
On a host with a team account (`sops/own-user.md`), that user is the team account's, which Daniel enters by a login, and `DanielAtCommandLine` is whoever that account's shell is.
`teamd` issues a token per door from step 4 and per session from step 5c, never shared; a session's token scopes its verbs against its mistakes only, since no token stops a write to the ledger file, which step 8's confinement does.
Every peer of the same user that presents none is `DanielAtCommandLine`, but for what `notice_judge` takes as `Engine` (below), and on Linux only until step 5c places each caller by its cgroup, as below, and a door's token is a boundary only once confinement holds.
`DanielAtCommandLine` holds every verb but `door_result`, so only a door's token answers a door's job, and no caller of the socket appends under the writer name `teamd`, which the ledger's contract trusts for a word read back from a door.
Until confinement, a process of the team's user can still write the ledger's file directly, and can read a door's token file and answer as that door.
The verbs table says which verbs `teamd` first resolves to the launch the caller runs under, the lease's four writing verbs among them, and a process under a launch is refused those (T767 Q16): a caller `teamd` finds under a launch the ledger holds takes, renews, releases and anchors no lease, whatever it types or sets, and where `teamd` cannot read who calls, it refuses the call and writes nothing.
Three limits stay: a process that has left its session's process tree is under no launch any more, until confinement (step 8); a caller that the session list or the ledger does not name passes as Daniel's, the load check's sessions included, whose launches the ledger never holds; and the coordinator and the assistant are no launches in the ledger, so `teamd` refuses neither: their settings and the client's terminal keep both from a steal and an acceptance, `command-guard` and the client refuse the assistant `take`, `renew` and `release`, and nothing refuses the coordinator the plain `take`, `renew`, `release` and `anchor`.
The door's token is built: `teamd service ensure` writes it to `doors/<door>.token` under the machine's state directory, mode 0600, and a peer that presents it is the `Door` principal of that door, whose verbs are `hello`, `events` and `door_result` alone.
A work session holds no token: it reports through `team mcp`'s `report` tool, which sends each typed report over `teamd`'s socket, and `teamd` takes it as the report of the launch whose Claude process the socket's peer runs under, so through the socket a session can report only as itself (H322); the verbs table's work-session row grants `post`, `consult_record` and `consult_list` alone and `report` passes by the peer's launch, not by that row, while `post`, `conversation_open`, `conversation_archive`, `ask`, `answer_ask`, `read_word`, `log_word`, `adopt_inbox`, `post_inbox`, `owe_add`, `owe_done`, `owe_renew`, `notice_judge`, `uptime_run`, `lease_take`, `lease_renew`, `lease_release`, `lease_anchor`, `preference_propose`, `preference_settle`, the writing `queue_*`, `findings_*` and `memory_*` verbs, `zone_set` and the `day_*` verbs take their sender from the same ancestry and every other verb takes none, so a process under a worker's Claude process calls those others as `DanielAtCommandLine`; `zone_set` and the `day_*` verbs also tell the assistant, and the `day_*` verbs the coordinator, by that ancestry; told by its process too is the heartbeat's run under way, which this `teamd` started or one before it did and noted, and which `notice_judge` alone takes as `Engine`, when the socket's peer descends from that run and is in that run's kernel session; `teamd` judges a report only while its sender waits on that socket, and reads none back from a file but the ledger, whose lines are what is trusted, so until confinement (step 8) whatever writes the ledger can forge a report; [Ports and adapters](#ports-and-adapters) says how.
A report kind is held to a role by `authority::REPORTS`, a table of `team-model` that `reporters` reads: only a builder's session reports a `ticket-done`, a `review-ready`, a `merged-base`, a `pr` or a `gate` ([R:authority.reports.pr], [R:authority.reports.gate]), only a reviewer's a `verdict` ([R:authority.reports.verdict]), any role's a kind whose row is open, such as a `question` or a `blocked`, and no role's a kind no row holds.
A judgment or a conversation session calls the API with its own token, held to its role's verbs, and no session can give a word.

From step 5c `teamd` takes a caller's session from the cgroup its process is in, the scope its launch placed it in, never from its parents or its environment, and a caller it cannot place has no verbs.
Today it walks a caller's parents, for some verbs only, and reads a caller under no session that presents no token as Daniel at the command line, but for what `notice_judge` takes as `Engine`.
So every caller that has verbs is placed by name before that change is turned on: a session by its scope, the coordinator's and the assistant's included, a service and a timer by its unit, and Daniel's own shell in a way that 5c's planner chooses and Daniel sees in 5c's plan.
The placement is what names the caller, and it is no boundary until step 8 closes the service manager's socket and keeps the cgroup file system out of every session's write set, since until then any process of the team's user can ask for a unit of any name, or move between the cgroups its user owns.
On a platform whose report says it cannot adopt a process into a limit ([Platform](#platform)), a caller is found by its parents, as today.
macOS, which has no cgroups, is one, and how that becomes a boundary there is part of how its workers are confined ([Open](#open)).

The authority policy is a guarded path in each of its forms, the authority tables of `team-model` and the rule registry's authority file, so a change to either needs a guard review's pass and is named to Daniel when it merges (H262 Q4).
Each goes on `bin/lib/guarded`'s list in the PR that creates it, the tables' file with step 2's authority types and the registry's authority file at step 5a.
The tables of `team-model` that list the engine's checks (step 5e) and the guard's checks are guarded paths too, since a removed row would change which check runs, and each goes on `bin/lib/guarded` in the PR that creates it, so a later edit of a table is named to them as well.

The words that grant count only from a door, never from a turn typed into a session, but for "hand off", and nothing a session says counts as one (H1 d7).
A plan approval or a script's yes that Daniel types in the coordinator's own session is a request: the coordinator says in a door what it is about to do, and Daniel's reply there is the word, since no harness proves to a program who typed a turn (T1010 Q1).
"Hand off" typed there counts by the coordinator's own reading of the turn: no program checks it from a door either, and it stops every worker here and releases the lease, which another machine takes on Daniel's own command.
The command line carries none of the words a door reads back either (a plan approval of Daniel's, a script's yes, a giving back, a hold's lift or a schedule), until confinement separates a session from Daniel's shell, since any process of the team's user can run it; the lease steal, which Daniel types at a terminal, is none of them.

An `Attestation` carries its target and a validity rule, and no HMAC (H259 r2).
Each word has its own validity rule:

| Word | Validity rule |
| - | - |
| The approved plan a PR merges on | The plan's digest, with each path of the PR inside its scope or confirmed by the review that stands for the head |
| A plan approval | The plan's digest |
| A script's yes | Single use, bound to the approved bytes |
| The lease handoff and the steal | Single use |
| An ops link | Single use |
| A permission answer | Single use, bound to its request |
| An answer to a request | Bound to that request |
| A hold's lift | Bound to that hold |
| A default merge word's restore | Bound to its scope |
| A schedule word | Bound to its kind |
| A proposal approval | The proposal's body hash |

The merge word for a head and Daniel's merge delegation are retired and have no rule here: no verb reads or logs one, no merge reads one, and no re-check counts one as in force.
The contract and the replay keep their kinds, so a ledger that holds old ones replays and checks as it did.

A merge also runs, until it has passed once at that head and before the merge, in a fresh checkout of that head, each check its PR's body lists before the merge that the review that stands for that head listed (T955 Q2), always with a cleaned environment and a fresh home.

The reference to a word's source, opaque to the core, lives in its `Attestation`, which the verifier builds and which no code reads again until step 5d builds the one evaluator, keyed on the rule, that the merge gates and a proposal approval's body hash need; the rules that clean merges and single use state stay in `bin/team-merge` and `bin/lib/team.sh` until then.
The door of its kind re-reads the source when the word is first logged, at every merge until step 5d (T738 Q5), and after a lease take, not before every action; `teamd` also re-checks every word in force at each of its starts, and only Daniel's plan approval and a script's yes count as in force.
The re-check takes each word's state from the replay's words with the ledger's lines the replay has not folded yet folded on, a word the replay does not hold is read again as logged, and a line the word's state refuses, as a second void, is logged by none and named in `teamd`'s log; the plan's fold steps its approval's word through the same machine, `team_model::word::Words`; a line that should be a word but does not read, as an answer that names no ask, and a conversation line whose reference does not read, of a task with a word in force, are named in `teamd`'s log, with their task and why, at each start's and take's re-check, which runs at the next beat when the lease could not be read then, and at no other beat.
An edited or deleted source voids the word, every word, since an edit means the text is not the one Daniel sent (T738 Q4), and a door that cannot be reached at a re-check of a logged word defers it with a `word-deferred` line, never voided and never passed unchecked, until a later re-check confirms or voids it (H259 r3); a word whose door cannot be reached at its first read is refused, not logged.
The deferral's notice opens once the running `teamd` has had time to read the word again, or at once when its time is ahead of the clock, so one with a sound time that the next beat's read clears is not posted; a deferred word of a retired kind, which nothing reads again, has no notice, and one that stands for it closes.
A withdrawal and a hold only narrow, so they are no words: they are logged at once, read back by no door, and a door that is down never delays stopping work.

Action tiers are to be one table in `team-model`, of three tiers: free, approve each time, and banned even when approved; `Tier` holds the three names today and no table.
The table gathers today's scattered deny rules and hooks, and `team-guard` enforces it, for `teamd`'s own actions at step 5e and for sessions at step 8 (H259 r6).
On Linux `team-guard` is to enforce the table for a session without reading a shell command: what today's rules and hooks hold of one goes where [What the kernel cannot hold](#what-the-kernel-cannot-hold) says.
The tiers stay the team's own types and do not move to Cedar's policy language, which is looked at again only if they outgrow a `match` (T767 Q6).

Taint narrows and never escalates: a session that has read outside text keeps its work in its workspace but loses free-text posting and commenting, except through a typed command `teamd` checks (H259 r7).

A guard is `team-guard`, run by a harness's hook before a tool call with the guard input contract, and by git's hooks ([Ports and adapters](#ports-and-adapters)).
The outbound content scan of today's posting scripts becomes one of its checks, on `teamd`'s outbound commands (H256).

Where a harness's file tools run outside a session's confinement, as Claude Code's do ([Harness](#harness)), a check of each file tool's structured path against the session's write set holds them, in `team-guard` behind the harness's hook and in the harness's own path rules ([ADR 0026](adr/0026-the-kernel-bounds-what-a-session-runs.md)).
The check reads no shell, so it is not the shell-reading hook that [ADR 0014](adr/0014-guard-fixes-close-only-real-security-holes-until-step-8.md) has step 8 retire.

A judgment or a conversation session writes only named text roots of the team home, `tasks/<T>/`, `memory/`, `assistant/research/` and `manual-steps.md`, and reaches everything else through its role's verbs (T767 Q3).
Step 5c plans the coordinator's launch to these roots, step 6 the assistant's, and step 8a turns the kernel on.
Today both sessions still write other files by hand, which steps 5c and 6 replace with verbs.

A model-judged check of tool calls stays, as Claude Code's auto mode is today (H267 Q4).
It runs in the harness's adapter, on a small fast model, on only the calls the allow and deny rules do not settle, at its accepted cost of about a million mostly cached input tokens for a worker session (H269 Q8).
Such a call is in the free tier unless narrowed: the check may deny it or turn it into a permission request to Daniel, and a judge that fails denies.
Passing a call grants nothing a rule or a tier refused.

Answering a session's pending permission request remotely is kept on every harness and door (H267 Q2).
A permission request is a request: it names the session and the call, shows in the inbox, and expires with the session's wait.
Daniel answers it through a door, as a message with Approve and Deny buttons, never through a harness's own web UI, a tunnel or a VPN (H269 Q7).
`teamd` delivers the answer through the harness port's answer-permission.

Daniel has given a lasting yes to repairs, which puts back a state that held before and never sets a new value.
`teamd` alone repairs a machine setting, at its heartbeat on the lease holder, and no command starts such a repair ([the ADR](adr/2026-12-29-teamd-puts-a-broken-machine-setting-back-itself.md)).
The services are the coordinator's to start and restart unasked, as `sops/repairs.md` says, which holds the whole rule.

Four things are not taken (H259 not-taken):

- a model that grants or checks Daniel's words;
- single use for every word, which is wrong for a word that holds until something ends it, as a plan approval does;
- an HMAC on approvals, since before confinement any process of the same user reads the key and after it no worker reaches the ledger;
- a model fallback chain for the weekly allowance, since the allowance is shared across models and a cheaper model for one category is a `models.toml` line.

## What the kernel cannot hold

From step 8 no guard on Linux is to read a shell command to decide a verdict.
What such a guard holds today is to go to one of four homes where it can: the kernel holds it, the capability is gone, the act is a typed verb `teamd` checks, or a check reads structured input.
The rest is to be held by GitHub, as a protected branch is, or is a known gap.
So `team-guard` is to carry no shell parsing, as [ADR 0014](adr/0014-guard-fixes-close-only-real-security-holes-until-step-8.md) has the architecture review check: what it reads is structured, such as a file tool's path, a verb's typed request or an outbound text.

From step 8 the kernel is to hold a session's files and its signals: what its shell and all it starts may write, read and delete, by its role's write set and read set, and which processes it may signal.
It judges what a process does, however the command is spelled.
The gate's own agents are to come under kernel limits earlier, in stages of their own ([The gate's agents](#the-gates-agents)).

On Linux a session's whole process, and not its shell alone, is to enter its domain from step 8a, through the launcher Claude Code starts its sessions with ([Harness](#harness)):

- The domain is to hold the role's write set and, as a list of its own, the paths the harness writes.
- The launcher is to pass a session that is not the team's untouched, to refuse a team session with no session file, and to refuse a warm standby.
- A launch whose session is not in its domain is to end `failed`.
- Before the launcher is turned on, every role is to have a write set and no hook is to write the team home by itself.
- The file tools' path check stays beside it, and reads the role's write set alone, never the harness's paths.

The kernel cannot hold these, and step 8 needs the home of each:

- **A broker**: Docker, the service manager, D-Bus, tmux, 1Password's command line and a harness's own daemon act for whoever reaches their socket, outside every confinement.
  Step 8's confinement is to refuse a session's connection to each, which needs Landlock ABI 9, so step 8 needs Linux 7.1 or later and `team-doctor` is to fail below it (T779 Q2).
  On Linux the gate's agents are to be refused the same from step 5c, so a machine that runs the gate needs that kernel then.
  In a team account on Linux, Docker acts as that account, not as root, and is still outside a session's confinement.
  A session's containers are to come through a `stack` verb, built at step 5c, which checks the config Docker would run, never the file the session wrote.
- **A login**: whoever holds one acts with it.
  No session is to hold a GitHub login (T779 Q1): its reads are to go through a `github_get` verb and its writes through `push`, `pr_open`, `pr_edit` and `review_post`, verbs that step 5d builds.
  A git operation of `teamd`'s that uses a login is never to run in a repository a session can configure: `teamd` is to fetch the commit by its id into a repository of its own and work there.
  It is still to run its other git operations in a task's worktree, with the git directory the repository's own record names.
  A git command there, `git status` included, can run a program that the repository's config or hooks name, so from step 8 no session's write set is to hold the config or hooks git reads there.
- **A protected branch**: a git hook on the session's side is no boundary, since `git push --no-verify` skips it, so GitHub's rulesets are to hold `dev`, `main` and the team home's `lease` branch.
- **Who is asking**: which session a caller is, which from step 5c `teamd` is to read from the cgroup the caller's process is in, as [Authority](#authority) says.
- **A harness's own file tools**: on Claude Code they run outside the shell's confinement, and the whole session's domain of step 8a must leave `~/.claude` writable, so `team-guard` is to check each file tool's path against the role's sets.
- **A production call**: the toolkit's server is to record it through `teamd`, with an `ops_record` verb that step 5c builds, before it runs.

These have no home at step 8, and are known gaps:

- What a session sends out over the network: it can send its worktree's text to any host, since Landlock's network rules name ports and never hosts (T779 Q3); its read set is to keep every secret out of that reach.
- A session can destroy what is in its own write set: its worktree, its task directory and the worktree's `.git` file.
  Each report is to copy the task directory into the records, and a worktree whose `.git` file is gone or names another git directory is refused until the file is restored by hand ([ADR 0020](adr/0020-scripts-take-a-worktrees-git-directory-from-the-repositorys-record.md)).
- A planner's or a reviewer's shell can change the worktree's code, since the app and its tests write there; a launch is to refuse a worktree left with uncommitted changes.
- A session can tell that a file exists outside its read set, since `stat` is no Landlock right.
- A kernel refusal says "Permission denied" and, unlike a text guard's, names no allowed way; a hook that only informs may add one ([ADR 0022](adr/0022-only-a-guards-shell-reading-waits-for-step-8.md)).
- A deny rule's and auto mode's refusals name none either, so `sops/denials.md` lists the standing ways a worker takes in their place: the same act in a form the guards read structurally (T955 Q1), or, after a refusal that gives no reason, the same command once more.

On macOS the text guards, with what they run on, stay until how its workers are confined is decided ([Open](#open)).

## The gate's agents

The gate's daemon starts agents of its own, on Claude Code or OpenCode, and runs a project's own commands beside them.
They are no sessions of `teamd`'s: no launch names them, no role's write set is theirs, and no supervisor of Claude Code's stands above them, so the daemon's child is the whole agent.
Until the first stage below is switched on, the kernel holds neither.
The text guards and the instructions are an agent's alone, and hold only a part.
The kernel is to hold them in three stages, and everything in this section is a plan until its stage says it is built.

### The launcher

- **The agents**: a launcher of the team's, which the gate's config names under `agent_path_override`, is to set the limits on itself and then become the agent (T1148 Q1).
  It is to refuse to start the agent when it cannot set them, and a kernel that holds removes and not writes counts as one that cannot.
  `team-doctor` is to check that the config names it, and the launcher, the gate's config and the agent's settings file are to stay outside the agent's write set.
  This way the limits are the team's code, tested with it, and the gate's fork needs no code of its own for them.
  Rejected: the limits inside the gate's fork, a close second that would win only if the launcher could not cover a project's commands, which it does; and limits on the daemon's service.
- **A project's commands**: the gate runs a project's prepare, test, lint and format commands itself, with no agent, and they are to go through the same launcher (T1148 Q2).
  They run the branch's own code, so they need the limits an agent needs.
  The fork is to get one setting for it, read from the machine's gate config alone and never from a project's, is to refuse a command when the launcher is missing, and is to hold by a test that every such command goes through it.
  Rejected: leaving them outside the limits as a known gap; and naming the launcher in each project's own config with the branch's commands off.

The launcher's command line is fixed here, but for what it calls open, so that on Linux step 5c swaps the program and every setting stays as it is:

- The launcher is to be installed in the gate's own folder of programs under one name for each thing it starts: `gate-launch-claude`, `gate-launch-opencode` and `gate-launch-command`.
  The name it is started by tells it what to start, since the setting holds one path for each agent and no arguments.
- `agent_path_override` is to name the first two, each under its agent, by full path, and the fork's new setting the third.
- Every word after the name is the agent's own argument, passed on unchanged and in order, so the launcher has no option of its own there.
  After `gate-launch-command` the words are the program and the arguments the gate would have started without it.
- The gate is to start it in the run's worktree, and the launcher takes the run from that directory.
  A start may belong to no run: the gate's setup wizard asks an agent for a branch name and a commit subject in the user's own checkout, before a run exists, and a version probe runs where its agent does.
  Where the directory is no run's worktree, the launcher is to give the agent, or the probe, no run's place to write; what else it does there is [open](#open).
- When the limits are set it is to run the program in its own place, so the process id, the streams, the signals and the exit status are the program's.
- When it refuses, it is to start nothing, print nothing on standard output, name what is missing in one line on standard error and exit with a status that is not 0.
  The fork is to tell a refusal of `gate-launch-command` from a failure of the command itself, and how it does is [open](#open).
- `gate-launch-opencode` is to start `bin/lib/opencode-gate`, which then becomes OpenCode.

### What it allows

- **Writes**: a run's own places, which are its worktree, its evidence folder, a temporary directory of its own and package caches kept apart from the builders' (T1148 Q3).
  In the gate's bare repository only the four directories a commit writes are to be open: `objects`, `refs/heads`, `logs/refs/heads` and the run's own `worktrees/<id>`; the shared config and hooks are to be closed.
  In the fork, git in a run's worktree is to run inside the limits with no login, and git with the login only from the gate's bare repository, by commit id, since git runs programs that a repository's config or hooks name.
  Rejected: opening the whole of the gate's repository; and opening none of it, with which an agent could not commit.
- **The agent's own folder**: the gate's Claude is to have a `CLAUDE_CONFIG_DIR` and a browser login of its own, which Daniel makes once, and `~/.claude` is to be closed to it (T1148 Q4).
  A project's commands are to get neither.
  A session's domain must leave `~/.claude` writable for the supervisor and the session list, and the gate uses neither.
  Rejected: a token of one year in the environment, a close second that stays the fallback; and `~/.claude` as the sessions have it, with a check of each file tool's path.
- **Reads**: only a named list, inside the home directory and outside it (T1148 Q5).
  On it are the run's own places, the project's repository in the gate, the system's programs, libraries and configuration, the toolchains and test browsers, and the gate's rules and settings; an agent alone also reads the gate's Claude folder.
  Off it is all else: every other login, `~/.ssh`, `~/.config`, `~/.claude`, the team's records, other worktrees and runs, and the gate's own config and database.
  The launcher is to pass on only the environment variables it names, and never a GitHub login; which part of that comes before step 5c is [open](#open).
  Rejected: reading everything; and reading everything outside the home directory but `/tmp`, with a list inside it, a close second that stays the fallback.
- **Sockets and containers**: Docker's socket is to be closed, with the service manager's, D-Bus's, tmux's, 1Password's and the gate's own control socket, and the network stays open (T1148 Q6).
  An agent is to get a container through `teamd`'s checked `stack` verb, for which the launcher tells `teamd` the run and its worktree, and a server a project needs is one the project declares.
  A test that still cannot get its container is to be reported "untested", never passed.
  Rejected: closed sockets with no containers at all; and Docker's socket open.
- **The text rules**: on Linux two stay for good, the instructions of `bin/lib/gate-rules.md`, cut to what the limits cannot hold, and a list of tools by name, since no kernel limit stops a tool that starts work elsewhere or publishes something (T1148 Q7).
  The command guard and the deny rules are to go once a drill shows the kernel refusing what each of them guarded.
  On macOS every text rule stays until the gate's limits are proven there.
  Rejected: keeping every text rule beside the limits; and keeping the instructions alone.

### The stages

The limits come in stages, writes first, and no text guard goes before the last (T1148 Q8):

| Stage | The kernel is to hold | Not yet held by the kernel |
| - | - | - |
| Before step 5c, on Linux, a launcher in Python on `bin/lib/confine.py` | The writes of an agent and of a project's commands | Reads, logins, containers and the other sockets |
| Step 5c, on Linux, a launcher in Rust behind the same settings | Writes, reads and the sockets, with containers through `stack` | The gaps that [What the limits leave](#what-the-limits-leave) names |
| Step 8a, on Linux | The same | The same |

An agent's text guards and instructions stay beside the limits until step 8a, which on Linux leaves the instructions, cut, and the list of tools.
Until step 5c the limits stop mistakes and not a determined agent, since the reads, the logins and the containers come with that step, on Linux.
Rejected: all of it at step 8a; and the fork's changes first with the launcher built at step 5c, which stays the fallback.

The first stage is built in this order: the fork's changes and the gate's own Claude folder, then the launcher, which needs both.
When a trial shows that `confine.py` cannot hold a whole gate agent, that fallback is taken, and the kernel holds nothing of a gate run before step 5c.
From step 5c the closed sockets need the kernel that step 8 needs ([What the kernel cannot hold](#what-the-kernel-cannot-hold)), on each Linux machine that runs the gate.
Step 5c ends with the Python launcher retired on Linux, and deleted unless a Mac's gate still runs it.
Which launcher a Mac's gate runs, if any, before step 5c and between steps 5c and 8 is [open](#open), since the macOS half of `confine.py` is ported only at step 8.
How and when the command guard and the deny rules are retired, for the gate and the team's sessions together, is step 8a's own design.

### What each stage must show

A stage is switched on only after a drill of its limits and whole gate runs under them.

Before step 5c:

- `npm ci`, `uv run` and the browser tests work under the write limits.
- A merge and the fix of a conflict work with only the four directories of the bare repository open.
- The gate's Claude login refreshes over weeks and with several agents at once, and Claude Code runs, `--resume` included, with `~/.claude` closed to its writes.
- An OpenCode gate starts its own service inside the limits.
- The instructions name the allowed way for each act the limits refuse, since a kernel refusal names none.

With step 5c, for the reads:

- `/proc`, `/dev` and the parts of `/run` that a run needs, name lookup among them, are on the list by narrow names, and `/tmp` never is.
- Git works with the user settings it can still read.
- Whole gate runs pass before the list is switched on; when they cannot, the fallback above is taken.

With step 5c, for the containers:

- Only the launcher registers a run with `teamd`, and a registration from inside an agent is refused.
- A run's placement and its stack go at the run's end.
- Each bind is checked against the agent's own limits.
- The fork's prompt for its test agent names the verb in place of Docker.

At step 8a, a drill for each deny rule and each thing the command guard refuses, which shows the kernel refusing the same act.

### What the limits leave

These are known gaps of the design, beside those of [What the kernel cannot hold](#what-the-kernel-cannot-hold):

- The gate's runs of one project share a repository, so the limits part a run from the rest of the machine and not its branch and objects from another run's.
- The network stays open, so what listens on the machine keeps itself by its own password.

Nothing of this design has run yet, and these were not measured or checked:

- whether an agent commits by itself beside the daemon's own commit; the four directories allow for both;
- how often a gate run needs a container;
- the size of the fork's change;
- which built-in tools Claude Code offers a run the gate starts;
- what each machine's gate config already sets for its agents, which the launcher's plan reads first;
- how the launcher learns a run's evidence folder, since its command line has no argument for it.

## Effects and failure

Every outside effect but one is one generic pair of events, `effect-claimed` and `effect-settled`, each with an effect key (kind, target, idempotency key), and every lifecycle action that moves into the engine claims first.
The one is a handoff's release line, posted with no claim and no settle, since a machine that has released the team writes no more to the ledger ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)).
A lifecycle action is an ordered list of such effects and of recorded waits, which [The engine's handlers](#the-engines-handlers) says how to run.
The reconciler there settles, at a start or a takeover, what a stop of `teamd` left claimed (H259 r1).
A stop of `teamd` waits for the effects it has begun: each claim of a door's act (a post, both kinds of ask, the posted inbox and digest, a notice, an uptime notice, and a conversation's opening, its archiving and an image's retract) is counted from just before its claim's append until its settle's append has answered, and while `teamd` drains it begins none, so a new one is refused in 75 as `teamd` not running, with nothing logged.
A notice to a session is not counted, since its check is a resend, so a cut one is harmless.
Every door job that leaves something in Discord, but the release line's ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)), is claimed before it is sent and settled once it is answered, the settle and the line the act logs in one append.
An opening is `conversation-open`, under `open-<task>-<kind>`, or `open-assistant-<hex>` with no task, its parent channel the target; an archiving is `conversation-archive` under `archive-<hex>`, since a conversation may be archived again; a retract is `attachment-retract` under `retract-<message>`; the last two have the conversation as the target, and an opening or an archiving with no task is claimed under `team`.
Reading a word's source leaves nothing in Discord, and a notice's edit is made inside its notice's own claim, so neither is claimed.
Openings are made one at a time, and an opening of a task's conversation reads the ledger's conversations after the one before has logged its line, so two openings of one task's conversation at once open one thread and the second answers the first's id.
An opening that has waited 20 seconds for the one before it is refused, to be opened again, and never made.
An opening whose caller is seen to have hung up before its door job is queued is not made: `teamd` looks just before it writes the claim and again once the door job's deadline is fixed, and a client that gives up on an opening closes its connection and waits out that deadline before it says so.
A retract the door answers as not found, of an image the ledger records, is logged as retracted, so a retract cut off after its act ends on its retry.
Today a post or an opening in a door that was interrupted, which no port can check, opens a notice saying it may have happened (step 4); an opening's says a thread no line names may stand under its channel.
That notice closes at the first judging that finds its own key claimed again and not settled failed, a later one of its kind made there, claimed after the key was last settled failed, or its task closed.
An interrupted archiving or retract opens none, since doing it again is harmless.
A `teamd` started where an append would be refused for want of the lease settles nothing until the machine takes it; its reconciler then runs once, before its next append and within one poll of the session list.

One error type in `team-model` has four classes, each with its exit code (T648 gap2):

| Class | Means | Exit | What the caller does |
| - | - | - | - |
| Refused | A rule said no | 1 | Nothing, it is final |
| Conflict | The state moved | 75 | Re-read and retry |
| Unavailable | Something outside is down, or `teamd` is | 75 | Retry later |
| Bug | The core broke its own rule | 70 | Stop, and a health problem is raised |

A malformed command line stays exit 2, the command line's alone.
Each `teamd ledger` command exits by its error's class: 1 for a refused event, 75 for the ledger's lock still held past the caller's wait, for no platform adapter on this OS, for a line of a newer schema version or for a ledger it cannot write, and 70 for a torn last line.
Only `teamd ledger replay-check`, or an append to a running `teamd` whose ledger tore under it, meets that 70, since the next start of `teamd` cuts the line.
A lock still held past the caller's own wait is `teamd`'s refusal, `ledger_lock_held`, in 75, and `ledger_lock_outwaited` for a report's append, nothing appended; an append's caller also waits for `teamd`'s answer 30 seconds past its own wait, and `teamd`'s one writer takes appends in turn, so appends queued behind a held lock end in 75 with "no answer within <n> seconds", the caller's, nothing appended, and so does a writer that does not answer, which may still append the line when it is slow after the caller's hang-up was last looked at, which is just before the write.
The API carries the class and a typed reason, and the `team` command maps a class to its exit code in one place.
A client waits for a verb's answer while `teamd` answers `hello`, for up to an hour, but for an append and a report, whose callers name their wait, and the opening of the event stream, which waits 30 seconds ([ADR 2026-12-28-a-client-waits-while-teamd-answers](adr/2026-12-28-a-client-waits-while-teamd-answers.md)).

An effect that is no step of an action is retried only through its claim, under its idempotency key, so a retry is the same effect; an action's step is retried as [The engine's handlers](#the-engines-handlers) says.
Every act that must happen once has a key on its ledger line, and `teamd` rebuilds its key index from those lines at a start, so the key holds across a restart (T809 spec).
An append under a key the index holds is answered `already` and appends nothing.
A report's key is its id, in `report_id`; a word's and an answer's is made from the act, in `act_key`; a door post's or an ask's is its claim's `key`.
A word's key is its word id and a digest of its line less the time, since one message can approve two PRs; an answer's is its task, its ask and its message.
`team post` and `team ask` make a call id for each run and send it again while `teamd` does not answer, so a retry of that run gets the first result; a command run again is a new call, even with the same text.
`team post --retract` and `--release` are the exceptions, the second being the release line's ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)): neither carries a call id or is sent again.
A retry of a post that ended failed, or whose end is not recorded, is refused and never posts again: where `teamd` stopped between the post and its record the post may have gone, which the notice above says.
Such a post or ask ends in 1 and never in 75, since 75 tells its caller to run it again.
A key a client sends on `append` lasts one run of `teamd`, under a name of its own, and one in the shape of a report's id is refused, as `append_key_reserved`.
bash's appends send no key, nor does a `teamd` batch whose key would be made new for each append, so each action step 5c moves into the engine carries a key its ledger line records.
A word of Daniel's that `team word log` appends carries its key in `act_key`, which `teamd` alone writes and only on the eight word kinds and on `item-opened` and `item-closed`: the word's id and the first 12 hex of the sha256 of the line less its `ts`, keys sorted, so a word logged again, across a restart too, is answered as the first time was, with no read at the door and nothing logged, and one voided since is refused as void.
An answer `team answer` logs carries `answered/<task>/<message>/<ask>` in `act_key`, with no digest, so a second message for the same ask is a second answer; the answer sent again is answered from its line, its text and its push, before the task's open check, the lease and the door, so a closed task or a lost lease does not change it; with `--item` it finds the line by the message and the item over the whole ledger before it reads the inbox's numbers, so a retry needs no number still listed; the `resumed` logged beside it carries no key, and an `answered` from before `act_key` keeps its refusal.
The team's own ask's answer is an `item-closed` with no `act_key`: sent again, by its id or with `--item`, it is found by the message and the ask's closed item (with `--item`, by the number that item last had), and the message is read again, which needs the lease and the door, with nothing logged.
A post `team post` sends, but for a `--retract` and the release line ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)), carries a call id, 32 lowercase hex digits the command makes once per run (or `teamd` makes when none comes), and its door-post claim's key is `post-<call>`; before the post's file, place, lease and scan checks `teamd` looks the key up in the task's lines, and a done settle answers the retry with the settle's `messages`, the door's references in order, a failed one refuses it as sent once already with the settle's detail, and a claim that stands is waited on for up to 90 seconds and then refused as one whose end is not recorded, so a retry, after a restart too, never posts twice; two sends at once claim once, the second answered from the first's settle, and a call id whose claim is another task's is refused.
`team post` sends a call whose answer is lost (the connection drops, `teamd` answers that it is stopping, or the client gives up after missed checks in a row or its long limit) again under the same id after 1, 2, 4, 8 and 15 seconds, then every 15, for 60 seconds from the first loss, by the resend module `team mcp`'s reports use too, and then exits 1, though a send begun within those 60 seconds waits as long as the first; a first connection that fails exits 75 at once, sending nothing, and a `--retract` and a `--release` line carry no call id and are not sent again.
An ask `team ask` sends carries a call id the same way, and its door-post claim's key is `ask-<call>`, for a task's ask and the team's alike; the lookup comes before the ask's file read, its open check, the lease and the door, so a retry, after a restart too and also once the file is gone or the task closed, is answered as the first send was, its push included, and an ask is asked once.
A task's ask settles with the question's messages and then the ping as its `messages`, and the team's with its one message, whose item a retry reads from the `item-surfaced` line of that message; a retry of a failed or an unrecorded ask is refused as `post-<call>`'s is, and `team ask` sends a lost answer again as `team post` does.
A task's ask whose question has a line that starts `Pictures:` names its images there (`team ask --help=full`), and `teamd` reads them from the question (`team-core`'s `items::pictures`, which reads no line inside a code fence), still as one door job under one claim and one settle.
The job's `text` and `attachments` are then its first section and its optional `followed_by` the later ones, each a text with its own files: the text before the first `**Q<n>**` line when there is any, each question with its pictures, and the cited consult records as a last section.
`door-discord` starts each section on a new message and numbers the parts over the whole job, and its answer says `sectioned`; `teamd` fails a post of a job with `followed_by` whose answer does not, as a door service from before the field, which posts the first section alone, answers.
A worker's report is appended under its report's id as the key, and each event it gives carries that id in its own optional field, `report_id`, which `teamd` alone writes and its key index reads, so a report is logged once whatever restart comes between; a `done` line's `report` stays its text.
Each event of a report also carries `report_kind` and `report_session`, and a verdict's `done` its `review` and `target`, all `teamd`'s alone, so the ledger is the report's whole record: a report sent again under an id the ledger holds is answered from those lines and appends nothing.
A report's events are appended together, in one write under the one lock and the one key, or none of them is: one event the contract or the lifecycle refuses refuses the report, and a retry of a report already logged appends none of its events again.
`teamd` knows a report's lines by their `report_id` and holds them to the lifecycle; its other lines are appended without that check until the engine owns each transition.
An append whose caller hangs up before `teamd` writes, while it waits for the ledger's lock or replays the ledger under it, is dropped, so a caller killed while it waits leaves no event behind, as when it appended in its own process.
The event stream to a door is at least once, and `door-discord` drops a job it has answered by the job's id, from the last 256 it holds in memory and with no cursor into the stream, so a restart of the door may do a job twice; each part of a post carries a nonce made from the job's id and its number, so Discord keeps one message of it within its window of a few minutes, while for any other job nothing records the second run, since the effect's settle holds the last answer's result; the stream has a cursor, `GET /v1/events?after=<line>`, which the door uses from step 6.
A door job's deadline goes on the wire with milliseconds: 30 seconds, and for a post, an ask's question included, 1 second more for each 512 KiB of its files or part of it, at most 120 more, which one function of `team-core`'s `door` module gives.
`teamd` waits 5 seconds past the deadline for a door that took the job, so the door's answer of what it posted before the deadline arrives; with no door connected it waits the deadline alone.
A post or an ask that failed with some of its messages posted is refused, naming their ids in its error and its settle, whatever the door's class, since a blind retry would post them again; so is an ask whose question was posted and whose ping was not.
A notice is posted at least once, and a door may post it twice after a crash, which its claim's settle records.

## The engine's handlers

A lifecycle action, such as a launch, a merge or a close, is several effects in order, with waits of up to hours between them, and the engine's handlers run it.
Step 5c builds them, and why they are shaped so, with what was rejected, is [ADR 0025](adr/0025-the-engines-handlers-are-level-triggered-rules.md).

**Triggers.**
A handler is a rule of `team-core` over the read model: given the read model and the time, it says which actions are due and what the next step of each open action is.
Handlers are level-triggered: an appended line or a timer only wakes the one dispatch, which asks every handler whose wake set holds that line's kind, or the clock.
What to do is computed from the read model, never from the line that woke it, so a wake lost to a crash loses nothing: the next start computes the same answer.
One dispatch task in `teamd` takes the writer's published appends in order and the runtime's next due instant, and it appends only through the writer.

**Actions.**
An action is one lifecycle operation with an id, `<kind>:<task>:<n>`, typed as `ActionId`, `n` counting that kind's actions on that task from 1.
It starts with an `action-started` line that names its kind, its target and its steps in order, each step an effect or a wait.
The step list is fixed at the start, and a branch the action cannot know then ends it and starts another.
An effect step is claimed and settled as an effect is, its claim and its settle carrying `action` and `step`, under the idempotency key `<action id>/<step>/<attempt>`.
A wait step is an `action-waiting` line and then an `action-waited` line.
The action ends with an `action-ended` line, `done`, `failed` or `stopped`, with a reason.
The action machine, in `team-model`, has its table like every machine ([P2](#principles)): one open action per kind and target, and a step only after the one before it settled.
The writer refuses any append the table forbids, `teamd`'s own included.
A step's retry is a new attempt under a new key, after a wait, up to the bound its handler's row names.
An attempt whose effect may have happened is settled by its check first, so a retry never doubles it.

**Waits.**
A wait is recorded state: `action-waiting` names what it waits on, a condition of the read model or an outside reading through a port, when it is next checked and its deadline.
One `action-waited` line ends every wait and says how it ended: met, timed out, refused or failed.
No action ends from an open wait.
An outside reading that changes what the action waits on is appended as its event (`ci`, `merged`) before anything acts on it.
A check that finds nothing new appends nothing, and the next check is computed from the wait's period.

**What wakes an open action.**
Every open action has, in the read model alone, a next instant or an awaited line that wakes the dispatch, whether it is at a wait, a standing claim or a retry.
A check that cannot answer, as when its port is down, is neither a pass nor a failure, and it is asked again at its next instant, with no restart.
The runtime arms one timer, for the earliest next instant of every open action, from the read model.
A restart arms it again from the ledger, and an instant already past is due at once.

**Effects outlive the request.**
A verb appends what it was asked (a word, a request) and answers.
The action it makes due runs in the engine's runtime, never in the connection, so a caller that hangs up changes nothing.
A caller that wants to follow an action reads its lines.

**Effect kinds and the reconciler.**
An effect kind is a variant of `team-model`'s closed `EffectKind`, and `team-core`'s `effects::check` is an exhaustive `match` from each kind to its check, so a kind with no check does not compile.
A check is one of three:

- `Verify`, a read through a port that says whether the effect happened, as for a push, a merge, a launch or a stack.
- `Resend`, for an effect whose repeat is harmless, as a notice to a session is.
- `Ask`, for an effect no port can verify, as a post in a door: it opens an attention item saying the effect was interrupted and may have happened, and holds the action until the item is answered, which settles the claim.

`team-core`'s `effects::claim` and `effects::settle` make the two lines, and `teamd` claims, acts and settles in that order for every effect but the release line ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)).
An effect acted but not settled keeps its claim, which the reconciler settles.
The writer checks a claim under its one lock and refuses one over a standing claim, so the reconciler settles an interrupted claim first, and a resend is then the next attempt.
The reconciler runs at a start, when `teamd` serves a lease take, and at the next instant of a claim that stands with no act running.
For each open action it settles a standing claim by its kind's check, arms a recorded wait again, and hands an action that is between steps to its handler for the next one.

**Who acts.**
A handler's row names its mode, `act` or `confirm`.
Three handlers are in `confirm`, since their mistakes cannot be undone: the merge, the close's deletion of branches and worktrees, and a launch's admission.
Every other handler acts from its first day, held by its tests on the fakes and undone by reverting its PR (T767 Q1).
In `confirm`, an action's first step is its confirmation, a wait on an attention item that names the action, its target and its steps.
The coordinator confirms it or refuses it with a reason, and once it is confirmed the engine runs the whole action.
The bash the handler replaces stays in the tree, run by nobody but as the way back, until 20 actions in a row were confirmed and ended `done`.
A refusal starts the count again, and so does a confirmed action that does not end `done`, whoever was at fault.
The count is derived from the ledger, and at 20 the engine opens an attention item.
A second PR then changes the handler's row to `act` and deletes the bash, so no handler changes its own mode.

**Tests.**
A handler's decisions are pure functions of a read model and a time, tested from event fixtures.
The runtime is tested against the ports' fakes with a clock the test moves: a scenario appends lines, runs the dispatch until nothing is due, moves the clock, runs it again, and asserts the ledger's lines and each port's calls.
Every effect step is also tested stopped at each of three points (after its claim and before its act, after its act and before its settle, after its settle and before the next step's first line) and restarted through replay and the reconciler, which must end with the effect done exactly once or with an attention item.
A wait step is tested stopped after its `action-waited` line and before the next step's first line, and restarted the same way, which must start the next step.
Step 5c's tests also show that nothing open needs a restart: a merge is claimed, its act succeeds, the append of its settle is refused once and the test moves the clock, and the claim is checked and settled `done` and the next step starts.
The same holds when the Vcs fake is unavailable at a start and then back.

## The engine and its processes

Five kinds of process make up the running team:

| Process | What it is | Lives |
| - | - | - |
| `teamd` | The engine, the only writer | One on the machine that holds the lease, a service the platform keeps running |
| `team` | The command line, a client of the API | One run per command; it reads the config files itself always, and the ledger and its projections itself only when `teamd` is down |
| A door | A client of the API with its own token | A separate process |
| A session | A model's run, started by `teamd` through a harness's adapter | Under its harness's own process tree, its shell inside its confinement (on Linux from step 8a the whole of it) and the whole in its task's slice of the team's limit |
| A guard | A check of one tool call | A short process a harness's hook starts for that call |

`teamd` is a service and not a broker: it holds the door's jobs (`team_core::door::Jobs`), the writer's queued appends and the keys clients send with an append in memory, and what it must keep across a restart is in the records.
On `SIGTERM`, `SIGINT` or an idle exit it tells its service manager it is stopping and drains: it begins no effect and waits until those begun are settled, at most 240 seconds, while it goes on serving its socket, the doors' stream and answers, appends and reads, and runs no heartbeat.
A second signal ends the drain at once, and so do the 240 seconds; an effect still unsettled then has its handler cut and keeps its claim, which the reconciler settles failed as interrupted, with its notice, at the next start or, on a machine that does not hold the lease, after it takes it.
Then it stops with a bound on each part: the socket goes, its loops have 30 seconds together and are then cut, the writer has 35, the lease watch and the connections 5 each, and the runtime's end 5, which with the drain stay under `team_platform::STOP_LIMIT`, 330 seconds.
Each background job, work `teamd` starts by itself and not to answer a request, the stall guard's thread apart, is an entry of one list, `teamd`'s `background`, which starts it and says how it stops: awaited with the loops, cut at once, left to the runtime's end, or after the writer.
The shipped program asks for every job but those its flags leave out, and an engine that a test starts inside itself for only those the test names ([ADR 2026-12-28-a-tests-engine-runs-no-background-job-the-test-does-not-name](adr/2026-12-28-a-tests-engine-runs-no-background-job-the-test-does-not-name.md)).
`teamd`'s service gives its manager that limit as the stop limit of its `ServiceSpec`, systemd's `TimeoutStopSec=330` and launchd's `ExitTimeOut` 330, so neither kills a draining `teamd`; the door's sets none, and the watchdog's `TimeoutAbortSec=30` stays.
A handoff stops it once the lease is released and checks that it stopped, so the next boot or `team-resume` starts it on the current binary (H325); before that it has `teamd` post the release line in #assistant, in the thread that asked when there is one (`team post --assistant --release [--thread <id>]`), which is the one post a released lease lets through, and only from the machine that released it: the post is a door post with no claim, settle or call id ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)), so it leaves no ledger line, which the ledger writer refuses once the lease is released, and its scan and its door are the post's own.
Its service manager restarts a `teamd` whose heartbeat marks stop for 15 minutes: systemd's watchdog on Linux, and on macOS `teamd`'s own stall guard, since launchd keeps none, each by `SIGTERM`, so the restart drains as a stop does, and the stall guard exits 70 when `teamd` has not stopped 30 seconds after its `SIGTERM` (T734).
A door is a service too, from step 4: `door-discord` runs as the user service `agent-team-door-discord` with no watchdog, and `teamd service ensure` writes its token, then installs, starts and keeps current `teamd` and it together, as `team-merge` does after each build (T738 Q3), and `team-open` and `team-resume` after a build for a code checkout they moved.
The door's unit carries `TEAM_HOME` and `TEAM_RUNTIME_DIR`, the runtime directory `teamd`'s own adapter gives, so `team-api`'s paths ask no OS for it, and a door without it refuses to start ([ADR 0029](adr/0029-the-workspace-is-unix-only-until-windows-is-planned.md)).
A service whose binary is not built is told from one that is down: the ensure neither installs, starts nor restarts it, stops an installed one that is not active, so its manager retries a missing file no more, and refuses naming `cargo build --release --locked --bin <binary>`, and `teamd service status` names that build too, as `team-doctor`'s `teamd` line does.
A service is current when its unit is the one the spec gives and was written no later than the second its process started, on Linux when systemd also says `NeedDaemonReload=no` and `UnitFileState=enabled`, so a unit replaced and never reloaded, or disabled, is not, and on macOS when a running job was loaded from that definition; the ensure installs any other again, which reloads and enables it, and restarts or starts it, and `teamd service status` calls it not current.
A running `teamd` reads the tokens only at its start and on `SIGHUP`, so the ensure restarts a current one when a door's token file is newer than its process, in whole seconds, or when the ensure wrote a token, so a token written by an ensure that then failed is read once the next one runs.
`teamd service start`, `restart` and `ensure` succeed only once the process the service runs answers `hello` on its team home's socket, the pid in the answer being the service's, so a command run right after one reaches it (T802).
The wait is in `crates/teamd/src/service.rs` and the same on both systems, since systemd's `Type=notify` start returns once `teamd` is ready and launchd's once it has the job; a `teamd` that answers already costs one look.
It ends after `SERVE_LIMIT`, 90 seconds, what systemd gives a unit to start by default, and at once when that process ends or its service runs another in its place; a service that shows no process gets 5 seconds.
Each look at the socket has what is left of that limit, 1 second at the least and 30 at the most, so a socket that takes a call and never answers ends the wait at most about a second late.
A start or restart of `teamd` whose command is cut at its own limit, 10 seconds, goes on to the wait only where the adapter's `service_command_goes_on` says the service manager goes on alone, as systemd does, whose status shows a starting unit's process; where it says not, as on macOS, there is no wait after the cut, and the command's timeout error is the failure.
After a cut restart only another process than the one that ran before counts as started: while the old one is gone and no new one shows, the wait goes on to its limit.
When 5 seconds change nothing after the cut, it fails with the cut command's timeout error alone.
A start, restart or ensure cut while the old `teamd` drains waits on while the status says `stopping` and shows the old process, up to `STOP_LIMIT`, and then fails as still active; the 90 seconds and the 5 for the new process start once the old one is gone.
`stopping` is systemd's `deactivating`, with the process it still shows; launchd has no such state, so it is false on macOS.
`teamd service stop`, cut the same way, waits while the status says `stopping`, up to `STOP_LIMIT`, then reads the status, and exits 75 naming the pid while the service is still active or stopping.
On macOS, where `teamd` makes the calls itself, a `bootout` command and its wait for the job to unload share one bound, `STOP_LIMIT` and 10 seconds: the command has what is left of it, a cut one goes on to the wait as a finished one does, and a reload bootstraps once the job is gone, so it never ends on a cut command with the job unloaded.
Any other wait that fails exits 75 and names the log's directory, and what the last look at the socket found: the pid of a `teamd` the service does not run, or why it gave no answer when that is more than nothing listening; a start the service manager itself calls failed exits 75 at once with that command's words.
The ensure waits for `teamd` before it turns to the door, and does not wait for the door.
It ensures the door whatever `teamd`'s ensure gave, prints the line of each that succeeded, and when either failed exits with `teamd`'s error, or the door's when `teamd`'s succeeded, the other error on stderr before it.

One writer task in `teamd` owns the log, and everything else reads snapshots (T648 gap4).
`teamd` holds one copy of the ledger's bytes, which the writer and its readers share, and a ledger that grew costs a reading of its last line and what follows it.
The lease's take, steal and `--accept-ledger` and the uptake answer read the file themselves.
A ledger that was cut or replaced, or whose last line changed, is read again whole at the next reading, and so is one rewritten in place at its old length.
A line rewritten in place just before an outside append shows in neither, so the first beat after a growth from outside compares the copy with the file, and one that differs is read again whole.
An append is one write and one `fsync`, and a torn last line, one with no newline at its end, is cut at the start, whose log names the file in the state directory that keeps the cut bytes, `ledger-torn-<byte>-<hash>`.
A start that cannot keep the bytes or cut the line fails with the ledger as it was, and a broken line that ends in a newline is never cut.
A start replays the ledger and checks the chain before it serves, and then runs the reconciler too when this machine holds the lease or no lease is known yet; otherwise the reconciler runs with the writer's first job after the take.
One `teamd` serves a team home, held by a lock per team home under the platform's state path, apart from the lease between machines.
Nothing else writes when it is down, so a command then exits 75.

A harness's adapter owns how that harness's sessions map onto processes, one process per session for Claude Code, whose own supervisor starts it.
So the platform offers a session three things, each in the mechanism's terms:

- adopting a running process tree into a limit: the team's slice, with each task a slice inside it, and the limit set on the team's slice alone;
- a confinement as a wrapper program, which a harness's adapter names as its shell and, on Linux from step 8a, as the launcher of its processes too;
- for an adapter that spawns its sessions itself, as OpenCode's server per task does, spawning a process tree in a confinement and a limit.

`team-core` owns one typed session machine, keyed today by the task and the harness's own session id, a string, with a team session id of its own at step 5c, and the task is the unit of confinement (H272 Q7).
On OpenCode one server runs per task and holds that task's sessions, so a task's limit and confinement stay as they are (H269 Q9).

From step 5c placing a session in its task's slice is a step of the launch.
A placement that fails is retried, and when it still fails the launch ends `failed`: the session is stopped and an attention item says so, since an unplaced session has no verbs ([Authority](#authority)) and could not report.
Today a failed placement is only a warning, and the session stands.
A platform whose report says it cannot adopt skips the placement, and the launch says so.

A session's model and effort come from one config by its category, `models.toml`, the most specific line winning (H173).
A session lives for one brief and ends when it would wait on Daniel or on a merge; the next starts fresh from the records.

A judgment session wakes only on an attention item, read from the read model.
An item has a priority and can expire, and the items feed the digest and post nothing themselves.
A door may say Daniel is mid-conversation, which defers an item but never a real blocker (H259 r5).
There are no standing team leads: the coordinator takes every attention item to begin with, then an item goes to a judgment session started with its project's rules and its task's facts.
How long an item waits, how many arrive per project a day and how often the coordinator compacts decide later (H1 d5).

The assistant is a conversation session; it starts researchers, never planners or builders (H1 d8).
On Daniel's word it starts a topic session for a long design or research conversation (H175).
The digest is posted three times a day from the records, and a ping is kept for what needs Daniel's answer and for real alerts (H176).
The digest's schedule is the clock port's ([Ports and adapters](#ports-and-adapters)).
The day list's roll-over is `teamd`'s rule at each heartbeat mark on the machine that holds the lease, at midnight in Daniel's zone, and each `team day` verb that `teamd` serves runs it first.

Handoff between machines is a hard requirement, and macOS is a host (H1 d1).
The lease's machine and decision table are `team_model::lease`, and `team-core`'s lease module, the writer and the fence run them; `team_model::lease::State` is read by the API's wire and the writer, and only tests read `Status`, with `Holding` and `TABLE`, so each command reads the lease record's own fields.
The lease is the one record outside the ledger, since it decides who may write the ledger, and it carries the chain head ([The record](#the-record)).
`teamd` serves the lease's verbs, which `team lease` calls, and its lease watch reads origin's lease at once and then every minute into the probe, fencing the machine at once on a reading that finds the lease lost ([ADR 0018](adr/0018-a-machine-fences-at-once-on-a-lost-reading.md)) and renewing this machine's own lease when its renewal is stamped more than 60 seconds ahead of the clock; the `teamd` of a machine that is fenced, or that knows of a lease and does not hold it, refuses to append.
`teamd`'s own gate refuses a post, an ask, an answer, a word, the opening of any conversation, a conversation's archiving, the inbox's list or a digest posted, a change to an owe, a notice judged and a production round asked for when the probe or the lease record does not say who holds the lease, naming the cause and the remedy (T767 Q14), and the ledger's own gate refuses every append once this machine's lease is released, so the handoff's release line is the one post `teamd` makes unlogged, from the machine whose own lease record says it released the lease and while no other machine holds it.
On a machine that is not fenced, with a fresh probe, `teamd`'s own gate passes every call in that list while the last read of origin failed, whatever the cause, a refused git login included, so until a read succeeds a machine that lost the lease without having read so can still post.
Just before the release line's post `teamd` reads origin's lease again and refuses the line when the lease names another machine; when origin does not answer, it judges by the last reading it has.
A held lease is stale once this machine's own readings, counted in the probe, have seen it unrenewed for longer than its TTL, and the holder's stamp never decides it ([ADR 0028](adr/0028-a-machine-judges-a-lease-stale-from-its-own-readings.md)).
The re-check of every word in force, asked at `teamd`'s start and after a take, stays owed in memory when it cannot read who holds the lease, and the first beat that can read it runs it.
So do the notices of the posts an earlier stop cut off, which the same start or take opens.
Until then `teamd` answers `team inbox` and writes nothing for it, neither a number, a close nor `waiting.md`, says so, and leaves to a later beat what a beat does on the lease alone: the production round, the owes whose PR merged and the move of a left `notices.json`, which the first judging of any notice makes sooner.
A successor that meets a fresh lease its predecessor still holds while draining is refused as one to retry, never as final, and takes it only after the release or by a steal on Daniel's terminal, which is the client's check as `--accept-ledger`'s is (T716 Q3).
A machine takes the lease only on a code checkout at or after the releaser's, with its `team` and `teamd` built from it, since an older checkout refuses a ledger line of a newer schema version whole and a binary is bound to the checkout that built it.
A registry key or a model config field a reader does not know is ignored by every reader but `team project --check` and `team models --check`, which refuse it ([R:config.registry-unknown-key], [R:config.models-unknown-field]), so a key a merge adds never breaks the older checkout a machine still runs.
`team-resume` fast-forwards the code checkout to origin's before it takes the lease, refusing a diverged one, and its doctor step refuses a `teamd` older than its sources.
When that fast-forward changes a build source, `team-resume` builds the binaries and runs `teamd service ensure`; a build or ensure that fails does not stop the resume at that step, and a fenced machine runs no ensure.
A bare `team lease take` checks the ledger against the anchor and nothing of the taker's code, so before one, bringing the checkout level and building are the operator's until step 7's third phase writes the releaser's commit and schema version into the lease beside the anchor and the take enforces it.

Diagnostics go to `teamd`'s log under the platform's state path, and a failed effect's settle line carries the reason's text in its `detail`, which a door's failed job fills with its adapter's error (T648 gap7).
A proposal, which step 5b confirms ([The order of work](#the-order-of-work)):
A health problem is derived from probes and events, `team-doctor`'s checks become probes `teamd` runs, and a problem Daniel must know of becomes a notice.

## Ports and adapters

The core keeps clean seams for the platform and for whatever the interface becomes, and there are two kinds of seam (H168).
A port is in the process: a trait `teamd` links, with adapters and a fake.
The API is between processes: the `team` command and every door are its clients.

### The template

Every port's subsection has these seven parts, each a bold label at the start of a list item, in this order: **Purpose**, **Operations**, **Adapters**, **The fake**, **The contract tests**, **The capabilities report**, **Known gaps** (H273 Q14).
The ports are Platform, Vcs, Harness, Clock and timers, Docker stacks, Model provider and quota, and Fetchers.
A port's fake and its one contract suite, which every adapter and the fake pass, live in the port's crate (T648 gap5); a test scripts the fake, and `tests/rust-tree-rules` refuses an `impl` of `Platform`, `Vcs` or `Harness` in a crate's `tests/` that `tests/rust-tree-exceptions` does not list.
The capabilities report is what an adapter says it cannot do, so a weaker adapter never passes silently.

### Platform

- **Purpose**: everything the operating system does for the team, so no command asks which system it runs on.
- **Operations**: the process primitive (spawn a process tree in a directory, an environment, a confinement and a limit; signal it; wait and reap it); read when a running process started, so a process noted before a restart is told from another given its pid; adopt a running process tree into a limit; a confinement's wrapper program, which runs a command inside the confinement, as a harness's shell and, on Linux from step 8a, as its process launcher too; confinement (file-system write sets and roots, per role within its task, as `team-model` data, and denies); resource limits, under which a service or a session may be placed in the lead slice, the heavy-run lock and the run table; the service lifecycle of `teamd` (install, start, stop, status, with the identity (device and inode) of the file the service's process runs, read from `/proc/<pid>/exe` on Linux and lsof on macOS, and its notices to the service manager (ready, alive at each heartbeat mark, stopping)); the local socket, with the peer's credentials; paths (config, data, state, runtime, temp); secrets (a `SecretStore` over the OS keychain, with the 1Password restore as a separate provider); locks and file semantics (atomic append and rename, advisory locks, `fsync`, watching a file); the machine's readings (memory, memory pressure, and the 5-minute load average, which a launch's admission reads at each asking); and finding a program the team runs, such as Chrome.
  Built beyond that list: appending several lines at once (`append_lines`), the service reads `service_matches` and `service_environment`, `unset_environment` on a spawn and the `Hangup` signal.
  The service lifecycle has one contract on every adapter: install writes the definition and never starts or stops, restart runs the installed definition, and a running service matches only when it started no earlier than the whole second its definition was written.
  launchd keeps the definition it loaded and starts a job that dies from that copy, so on macOS a running service also matches only when `launchctl print` shows the installed plist's `AGENT_TEAM_DEFINITION`, a digest of the plist that the adapter writes among its environment variables.
  Built are paths, locks and files (append a line and sync it, read, read the tail, replace atomically); the service lifecycle (install, uninstall, start, stop, restart and status of a systemd user unit or a LaunchAgent), the local socket with the peer's credentials, the process primitive without confinement or resource limits, and a process's ancestry (the process, then each parent); the Unix sockets a process has bound (`bound_sockets`, read from `/proc` on Linux and `lsof` on macOS, where the read is bounded by the limit the send has left), which a harness's send reads, and when a running process started (`process_started`, read from `/proc` on Linux and `ps` on macOS, where the read is bounded), which `teamd`'s schedule reads; each other operation is built at its step.
  The notices are built: `NOTIFY_SOCKET` datagrams on Linux, nothing on macOS.
  Finding a program on `PATH` (`find_program`) is built in both adapters and the fake (T737).
  The paths operation's data directory (`data_dir`) is built in both adapters and the fake.
  A file's state (`file_state`: what the path is, links followed, with its identity, length and modification time, a link that leads nowhere being a failed read), its removal (`remove`), a directory's creation with its missing parents (`create_dir_all`), making a path private (`make_private`: `0600` on a file, `0700` on a directory) and the private atomic replace (`replace_private`, whose temporary file is created `0600`) are built in both adapters and the fake.
  A path's real path, every link in it followed (`real_path`), and a directory's files in name order, none when it is missing (`files_in`), are built in both adapters and the fake.
  A directory's subdirectories in name order, a link to a directory and a link that leads nowhere among them, none when it is missing (`directories_in`), are built in both adapters and the fake.
  Step 5c builds adopting a running process tree into a limit and the confinement's wrapper program, since a session's process is not always one the platform spawned (T768 confinement).
  The process primitive also captures a child's output and runs it bounded: past its limit the child's process group gets `SIGTERM`, then `SIGKILL` as soon as the child has ended or 2 seconds have passed, and is reaped, so a helper that outlives its parent goes with it; `vcs-github`'s `gh` and `git`, `harness-claude-code`'s `claude` verbs and `systemctl --user` all run through it: `systemctl` bounded at 10 seconds, `vcs-github`'s calls at 20 seconds and its record calls at 60, and `harness-claude-code`'s verbs at the limit their caller passes, which the Harness trait requires of every operation ([Harness](#harness)): 20 seconds for an observation of `team-core`'s sessions read (`sessions.rs`), 60 for `teamd`'s own session list, logs and activity (`session.rs`) and for each of the uptake's transcript reads, and the lease's limit for the fence's read of the live sessions.
  `finish_or_stop` ends the child the same way when its caller sets a flag before the limit, as a cancelled MCP call asks.
  A child whose `wait` or `signal` fails in `finish` is killed and reaped before that first error returns, whatever the kill gives, and each wait for its end has 2 seconds, after which the child is left and the error says so.
  The macOS adapter and the fake start one child at a time in a process (`process::spawn_alone`), since macOS makes a pipe and marks it close-on-exec in two steps, and a child started between them would hold another's pipe until it ended; the Linux adapter needs no such turn, as `pipe2` does both at once.
- **Adapters**: Linux from step 2 (systemd user units and `/proc` built; scopes, cgroups and Landlock are not in the adapter yet, `bin/lib/confine.py`'s port map row being step 5c), the only one until step 7, before which `teamd ledger` refused on macOS (T674 Q2); macOS from step 7 (LaunchAgents under `~/Library/LaunchAgents`, run by `launchctl` in the user's `gui/<uid>` domain, and `F_FULLFSYNC` after each append and replace, since `fsync` alone leaves the bytes in the drive's cache); on any other OS `teamd` and `team` refuse, "no platform adapter for <os>"; Windows later, the trait naming its terms now.
- **The fake**: a process table and a file tree in a temporary directory, which records each spawn and enforces the roots it is given.
  The file tree has its paths set by the test, records each operation and refuses any path outside its root, as given or with its links followed.
- **The contract tests**: an append is atomic and survives a kill; a lock excludes; a spawned tree is signalled and reaped whole; a group whose members have all ended is signalled without error, which macOS answers with EPERM until its zombies are reaped; the socket names its peer; a process's start is read the same until the process ends; a notice with no service manager does nothing; and, not yet built, with no test behind it, a confined process is refused outside its roots wherever the report says roots are enforced.
  Two lockers exclude each other and a wait past its limit is a conflict; a child killed by `SIGKILL` in a loop of appends leaves whole lines, the last of them perhaps cut short as a prefix of the line it was writing; appends from two processes never interleave within a line; an atomic replace leaves the old content or the new; the team home follows its setting and refuses with the fix's words.
  A finished child gives its captured output and its status; a run past its limit stops the child within 2 seconds; and it kills a grandchild that ignores `SIGTERM`.
  A short child started at the same moment as many long ones finishes when it ends, never held up by a long one.
  A stop set while a child runs ends it, a grandchild that ignores `SIGTERM` included, and a stop never set changes nothing.
  A process's own listening socket is among its bound sockets, as the Linux and macOS adapters' tests have it (the fake returns what a test scripts).
  A socket path past the adapter's own limit, its `socket_path_max` (107 bytes on Linux, 103 on macOS), is refused; the macOS adapter's own tests bind one at its limit.
  A program is found in the first `PATH` entry holding it, a non-executable file, a directory and an empty entry are skipped, and an absent one is none.
  A path's state names a file, a directory or another kind, follows a link, is none for nothing there and changes its length and identity on a replace; a removal of a file already gone passes; missing directories are created and present ones kept; a path made private is its user's alone and an absent one is refused; a private replace leaves the new content `0600` with no file beside it, and no file there is ever readable by another user while it writes; and a dropped lock is free though a copy of its file is still open, as a child being spawned holds one.
  A path's real path follows each link in it, is none for nothing there or a link to nothing, and is refused under a file.
  A changed definition installed over a running service leaves its process, reads as not matching, and runs after a restart.
  The Linux adapter's service case runs on every run of `tests/run rust` over a stub `systemctl` that keeps a user manager's state in files and runs no program, and against the live user manager with `AGENT_TEAM_LIVE_SYSTEMD=1`, which CI's `rust` job sets once it has started the runner user's manager; asked for, a manager that does not answer fails the case.
- **The capabilities report**: whether roots, denies and limits are enforced, and whether a service survives a logout.
  Its entries include `service_lifecycle`, `peer_credentials`, `process_trees` and `service_survives_logout`, the last true on Linux when the user lingers and false on macOS, where a LaunchAgent runs only while the user is logged in.
  The doctor's `linger` line reads the same file as `service_survives_logout` and fails a headless host without it.
  Whether a host is headless (`host_headless` in `bin/lib/team.sh`) joins the report at step 8.
  `service_watchdog` is true on Linux and false on macOS, where launchd keeps no watchdog and `teamd` runs its own stall guard.
  `service_command_goes_on` is whether a start or restart whose command is cut goes on alone: true on Linux, where systemd has the job, and false on macOS, where `teamd` itself makes the `launchctl` calls one after another.
  Step 5c adds `adopts_into_limit` and `confinement_wrapper`, each false on macOS until step 8 decides how its workers are confined.
- **Known gaps**: a macOS worker runs on the text guards alone until the switch of the Seatbelt backend in `bin/lib/confine.py` is on there (T716 Q5), and its drill passed on macOS 14.8.9 on 2026-12-11, which T781 let start before step 8 (T781 Q2); Apple deprecates and does not document Seatbelt, so each macOS update is checked by the doctor's real run, and the macOS adapter at step 8 takes the backend over from `confine.py` (T781 Q1); inside a topic's, planner's or reviewer's confinement the Chrome that `chrome-devtools-axi` starts runs with `--no-sandbox`, since a macOS process cannot enter a second sandbox, while a builder's confinement adds no such flag, so Chrome would not start there; no hard memory limit holds the team on macOS, where the drill found none to set, only admission, stow, Docker Desktop's own cap and, from step 8, a watcher (T781 Q3); the macOS adapter runs in `rust-macos`, which reports on every PR and trial commit and which Daniel may require ([Verification](#verification)); Windows is not built, and until it is planned the workspace is unix-only ([ADR 0029](adr/0029-the-workspace-is-unix-only-until-windows-is-planned.md)); the macOS stall guard is a thread in `teamd`, so it cannot catch a process stopped whole (`SIGSTOP`), which systemd's watchdog does, T734; while the Mac sleeps (its lid closed, its battery flat, or idle with the heartbeat off) nothing runs: no mark, checkpoint, lease renewal or post, and nothing says so on wake until step 7's phase 3 names the gap, T780; the stub's service case runs no program, so a unit's program, environment and working directory reaching its process are held by the live case alone, and against a machine's own systemd, whose version differs from the runner's, only by hand: `AGENT_TEAM_LIVE_SYSTEMD=1 cargo nextest run --locked -p team-platform-linux --test contract`, T815.

### Vcs

- **Purpose**: git and GitHub, everything a script does by running `git` or `gh` or calling GitHub's API, on the worker login and the owner login, and in the team home on the records login, which its own git config names.
- **Operations**: worktrees and branches; a head's ancestry and lineage; fetch and push; a PR with its checks, its reviews and the merge queue; the reviewer App's check; the checkpoint of the records; GitHub's rate limit and its cache.
  A PR's read (`pr`), a head's ancestry (`is_ancestor`) and lineage (`adds_only_clean_merges`), the rate limit (`rate_limit`) and the login in use (`login`) are built; the lease built the record operations `read_record`, `write_record` and `file_at`; a reviewer's verdict built `capabilities`, the two reads of a checkout, `origin` and `main_worktree`, `team check` built `files`, and `team screens` built `changed_files`; each other operation is built by the step that first uses it.
- **Adapters**: `vcs-github` now; none other planned.
  `teamd` builds it from a checkout its caller names, whose `bin/lib/worker-login` gives the worker login and whose `bin/lib/review-app` and `bin/lib/review-app-repos` give the capabilities report: `serve` names the checkout it serves (`--code`) for its reports, its reconciler and its lease, and `teamd vcs pr` the checkout it was built in.
- **The fake**: bare repositories in a temporary directory and a scripted GitHub, as the bats suite's stubs are.
  A refused records login, which is refused and never unreachable, is told from an unreachable remote by `vcs-github`'s records tests and by the fake's own (`set_login_refused`), not by the shared contract suite.
- **The contract tests**: a lineage that adds only clean merges is told from one that adds a commit; a push that is not a fast-forward is refused; an unreachable host is unavailable, never a pass; and, not yet built, with no operation or test behind them, a check's state on an exact head is read, and a git operation in a linked worktree uses the git directory the repository's worktrees record names, whatever the worktree's `.git` file names, with a worktree whose `.git` file names another refused before a session works there.
- **The capabilities report**: which logins exist, whether the merge queue is on, whether the reviewer App is named, and for which repositories beside the team's own it posts.
  The first two are not built yet: the step whose code first branches on an entry builds it.
  The last two are built, as `reviewer_app` (the App's id and slug, none while the App is off) and `reviewer_app_repos` (the file's repositories as written, read only while the App is on); a file that is malformed is a refusal naming it.
  `origin(dir)` is a checkout's origin as an owner and name at the end of the moves, none with no origin, and `main_worktree(dir)` the directory its git directory lives in, none when it is not a checkout's.
  `files(dir)` is the paths of a checkout's files that git lists, tracked and untracked but not ignored, sorted, which `team check` reads; a directory that is no checkout is refused.
  `changed_files(repo, before, after, under)` is the files under a directory that differ between two commits, each added, removed or changed, sorted by path, a rename being a removal and an addition and a file that became a link a changed one; a commit git does not know is refused.
- **Known gaps**: while GitHub is unreachable the team holds; a repository that moved owner answers under both names.

### Harness

- **Purpose**: one model harness's sessions behind the operations the team needs, so the team is poised to switch to better models and better harnesses without restriction (H266).
- **Operations**: the fourteen of this table.
  Built are launch, list, stop, remove and logs, T656's verbs, and send, which writes to the session's messaging socket, found among the Unix sockets the session's process has bound (Platform's `bound_sockets`, given the time the send has left, which bounds the `lsof` read on macOS) whatever directory the session's own `TMPDIR` put it in, with `teamd`'s own runtime or temp directory as the place when the process has bound no socket named for its pid or its bound sockets cannot be read, and a send that fails on that place names the socket it tried and what the process has bound or why that could not be read; each other operation is built at its step.
  Read-transcript returns a session's activity: the seconds its transcript has been quiet and the tool calls still running.
  Built too are render-config's MCP servers (`team render-config mcp`), read-transcript's tool calls in order (`tool_calls`) and the search reminder hook.
  Every operation takes a limit, a plain `Duration`, so no caller can ask for none; the adapter's verbs end at it through the process primitive, and a transcript read checks it between lines and is `unavailable` past it.
  A transcript that is found but cannot be stat'ed, opened or read to its end is `unavailable`, not a short transcript, so its session reads as unknown with a warning and the uptake counts its launch as missing with a warning, while one that does not exist is none, and a projects directory or a session's subagents directory that cannot be listed reads as holding none; a background call a subagent made no later than the completed result of its foreground `Agent` call is not running, while one it made after that result is; a line longer than 64 MiB is skipped, read past without being kept, with a warning naming the file.
  One observation of the sessions, the list and every transcript read with it, has 20 seconds from its start, each read the time left, and a transcript not read in time is unknown with a warning; with at most 2 seconds more for the kill, a caller's 30 seconds leave `teamd` room to answer.
  Callers share reads: one that asked before the last read ended takes its result, a failure included, and otherwise a new read starts once 10 seconds have passed since the last one ended; a caller that needs a fresh list takes only a read that started at or after it asked.

| Operation | What it does |
| - | - |
| launch | Start a session in a directory with a role's prompt, settings, MCP servers, toolkits, model and effort, named and unattended, and return the harness's own session id, which `Launched` holds as a string until step 5c gives the team an id of its own |
| resume | Start a fresh session from the team's records, not the harness's |
| list | The live sessions, with name, state, harness id and start time |
| stop | End a session |
| remove | Drop a session's record |
| logs | Read a session's recent output |
| inject-context | Give a session the role prompt, each loaded toolkit's duty for its role, the project's instructions and the first prompt |
| send | Put text into a running session's next turn |
| answer-permission | Answer a session's pending permission request |
| guard-tool-call | Render the harness's pre-tool event into the guard input contract, and the guard's refusal into the harness's block |
| read-transcript | Read the session's usage records, its running tool calls and its tool calls in order |
| render-config | Write permissions, MCP servers, skills, toolkits and subagents in the harness's own format |
| records | Say where a session's own files live, to fence and to purge |
| compaction | Hold or schedule a compaction |

The plan's usage windows are the provider port's, not the harness's.

The guard input contract is the team's own documented format: `tool_name`, `tool_input`, `cwd`, `session_id` and `hook_event_name`, with the role and the task in the environment.
Each harness's hook entry is an adapter of it; `bin/lib/opencode-guard/` already renders an OpenCode 2 shell call into its `tool_name`, `tool_input` and `cwd`, with no role or task.

The launch's built-in MCP servers are one table in `team-model`, which holds `team mcp` for every work session, rendered by the adapter's render-config; the table also gives a builder's `team mcp`, and no other role's, the launch's project and worktree.
The search reminder is the adapter's hook `team hook codegraph-reminder`, which adds a line to a recursive search of an indexed worktree, refuses nothing, and passes on any failure, a stale binary included.
The consultant's SubagentStop hook is `team hook consult-record`: it reads the hook input and the agent transcript through the adapter, sends `consult_record`, and always exits 0 with nothing on stdout, a failure being one `consult not recorded: <why>` line on stderr.
The adapter's transcript reader hides the harness's hand-back call, which a background subagent ends by: it is no tool use, and its message is the verdict ahead of the stop event's last message.
`team uptake codegraph`, through the API's `uptake`, counts the sessions' CodeGraph calls from read-transcript's tool calls.

The usage record, `usage/<machine>/<day>.jsonl`, is the neutral form of read-transcript: each harness needs a parser into it, and nothing downstream changes.

Messaging is a team MCP server every session has, `team mcp`, written in Rust (T703 Q2): a session reports to the engine or to a session by name, and lists the team's sessions; its `report` tool is step 3's, and its `sessions` tool and `send_to_session` step 6's.
Its delivery is the adapter's send, so the model's habit of reporting to the coordinator holds on every harness.
Its one tool, `report`, is built: `team mcp` sends the report over `teamd`'s socket, and `teamd` takes the socket's peer pid, walks its parents through Platform's ancestry to the nearest that is a launch's Claude process in the session list, and takes the report as that launch's.
For the load check's `T0`, which is no task, `team mcp` lists `report` and refuses every report, sending `teamd` nothing.
For a report a review follows (`review-ready`, `merged-base`, `pr`), a builder's `team mcp` first runs the project's `docs_check` in the worktree, for at most 60 seconds.
A check that fails refuses the report, and `teamd` is sent nothing; one that does not run lets the report through, and the answer says so.
`teamd` runs no project's code for a report.
`teamd` refuses a report whose sender runs under no launch's Claude process, and one whose `session`, `session_id` or `task` is not that launch's, so a session cannot report through the socket as another launch.
Every process a session starts runs under its Claude process and counts as that session, so code a session runs, such as a PR's local checks a reviewer runs under `team-checks`, can report as it.
It refuses a report whose id is not the shape `team mcp` makes, `<YYYYMMDD>T<HHMMSS>Z-` and six lowercase hex digits, and one from a launch that has ended, naming the live launch that replaced it when there is one.
`teamd` keeps no report on disk and judges one only while its sender waits on the socket, so no report it judges is read back from a file but the ledger (T703 design-9a336dee): the record of a report is its lines in the ledger, keyed by `report_id`.
The ledger is what is trusted: `teamd` replays a ledger changed outside it, and takes any line carrying `report_id`, `report_kind` and `report_session` as a record, so until confinement (step 8) a same-user process that writes such lines, or appends as writer `teamd`, forges a report past every check of the intake, shown and handed on as that session's; a builder is write-confined only where its project sets `confine=on`.
A sender that closes its connection before the answer ends its report's judging, and drops its append while it waits on the ledger's lock: nothing is recorded until the sender's resend under the same id, which is judged afresh.
When `teamd` answers neither a verdict nor a refusal, as when it is stopped or an append outwaits the ledger's lock, `team mcp` sends the report again under the same id for up to two minutes, each send waiting for the answer the time left in the window, at least 1 second and at most the client's 150, and each wait between two sends cut to the time left, then answers the worker that `teamd` has not answered and for how many seconds, and a report of the same kind and fields the worker sends again goes under that id.
A report whose id the ledger already holds is answered from the ledger's lines, appending nothing, when its task, session and kind are the ones those lines name, and refused otherwise.
A refused report is told only to its sender, which waits for the answer; nothing is appended to the ledger and the coordinator is told nothing.
A reviewer's verdict is checked by `teamd` against the head its launch's brief record names, for a resume brief the record of the brief it resumes, and the registry's facts `teamd` reads itself (`team-core`'s `reports::facts`, from the registry and the Vcs's capabilities), and its `done` appended with its `review`, which the answer and `team report show`, through the API's `report_show`, read from the ledger for the coordinator's sent-back list.
At each poll of the session list, `teamd` tells the live coordinator session "T<n> report <id> from <name>: <kind>; next: <command>" for each report the ledger records and no settled notice has told, but an `allowed-way`, which the coordinator has nothing to decide on and the digest tells, as a `session-send` effect claimed and settled in the ledger, at least once and never none.
The notice is built from the ledger's record and carries none of the worker's own text, since it arrives as a turn in the coordinator's session: its id is checked again against the strict shape above, its kind is one of the `report` tool's fourteen, its name is the launch event's for the record's task and session, and `from <name>` is left out when no launch has them; the command is the one that takes a recorded report on, built from the record's id and its `review`.
At each start on a machine that holds the lease or where no lease is known yet, and otherwise once it takes the lease, the reconciler takes each claim a crash left standing by `team_core::effects::check` of its kind: a `session-send` is sent again when the ledger still owes its notice and is settled `failed` when it does not, and a ledger line naming a kind no `EffectKind` variant names is settled `failed` and logged.

- **Adapters**: `harness-claude-code` now, one process per session; `harness-opencode` once step 5c moves the launch into the engine, one server per task; the gate already runs OpenCode 2 behind `opencode-guard/`.
- **The fake**: scripted sessions that take a launch, answer a list and replay a transcript.
- **The contract tests**: every operation, and with them the guard contract (a refusal blocks the call, and a guard that fails or hangs blocks it) and a permission answer reaching its request and no other.
  A session's tool calls come in transcript order, its subagents' after and flagged, a session with no transcript is none, and the context at its end is its last usage's sum.
- **The capabilities report**: whether a pending permission can be answered from outside, whether a compaction can be held, whether the pre-tool hook covers every tool, whether a session is its own process, whether text can be sent to an idle session, whether every part of a toolkit (its skills, plugin directory and MCP servers) can be taken into a running session by a text `send`.
  `harness-claude-code` reports: a pending permission cannot be answered from outside until step 6, a compaction can be held by the hook, the pre-tool hook covers every tool, a session is its own process, text can be sent to an idle session while it has a process, and a toolkit cannot be loaded lazily: Claude Code 2.1.336 reads a `send` text off its messaging socket as a peer message with slash commands skipped, so `/reload-plugins`, which activates pending plugin changes, and `/reload-skills` do not run from it, and a skill written into `~/.claude/skills` is the one part that reaches a running session without them, so a mid-task toolkit request loads by relaunch.
  Step 5c adds `session_process_confined` and `file_tools_confined`, and `harness-claude-code` reports both false: on Claude Code the session's process is the supervisor's child, its Bash calls, hook lines and stdio MCP servers run through the confinement's wrapper as its shell and shell prefix, and its file tools, its own git and the team's exec-form hooks run outside it.
  Claude Code can start its supervisor and each background session through a launcher (`processWrapper`), so a session's whole process can enter a domain on Linux, which a probe with a real session showed on 2026-12-11; until step 8a builds it, both stay false, and the file tools' path check stays after it, since the domain must leave `~/.claude` writable (T785).
- **Known gaps**: what a switch from Claude Code loses outright: auto mode's classifier, which the judged check stands in for; Remote Control and the claude.ai session view, whose one kept use is the permission answer; the Discord channel plugin, until `door-discord` carries conversation; the subscription's quota windows and their economics; auto memory's writing; `claude plugin eval` for the skills' evals; a pre-compaction hold a hook can block.
  Guard coverage differs per harness, so confinement stays the boundary.
  A session killed while its report call waits, and then resumed, may send again under a new id a report `teamd` appended without answering, which is then logged twice.
  So may a call Claude Code cancels: `team mcp` reads no cancel and runs the call's resends on, and when `teamd` answers within the window the report is taken off the unanswered list, so the worker's next call of the same kind and fields sends a new id and the report is logged twice.
  A tool `team mcp` never started stays missing however `teamd` serves, as does a report from a process under no launch's Claude process: only a new start of the session mends either.
  On Claude Code nothing but the channel plugin and its own cross-session message puts text into an idle session.

### Clock and timers

- **Purpose**: time and schedules, so every machine with an expiry and every timer is testable.
- **Operations**: the time now; a wait until an instant; a schedule given as an IANA zone and local times, one line Daniel changes (H177), the zone being Daniel's zone of `zone.json`, which also gives a day and a clock text in that zone (H372); a monotonic time for timeouts.
- **Adapters**: the system clock now, which lives in `team-clock` itself, since it names no outside system.
- **The fake**: a clock a test moves, as the `TEAM_*_NOW` seams do for the bash scripts.
- **The contract tests**: a schedule's next instants in its zone across a daylight-saving change, which runs on the fake clock alone since the system clock cannot be set; an expiry that falls due exactly once.
- **The capabilities report**: none; every clock does all of it.
- **Known gaps**: `teamd`'s heartbeat survives a wall clock that jumps, since its wait is monotonic and a next mark over a period away is due now, T734; the clock port itself still offers no notice of a jump; the fake moves no file's times.

### Docker stacks

- **Purpose**: a task's Docker stacks, so the engine names no container runtime.
- **Operations**: bring a stack up, seed it, stop it and take it down; its sizes; its labels and owner class; the idle sweep and the reaper.
- **Adapters**: `stacks-docker` now.
- **The fake**: stacks as records, as the opt-in stub `docker` of the bats suite is.
- **The contract tests**: a stack is admitted against the level's budget; a stack with no live owner is reaped, and another task's is never touched; a worktree's own stack left without labels is its open task's to take down, and an unlabelled stack anywhere else is never taken down as a task's.
- **The capabilities report**: whether a daemon answers.
- **Known gaps**: a container started outside Compose is never reaped.

### Model provider and quota

- **Purpose**: who serves the models and what the plan allows, so admission and pacing name no provider.
- **Operations**: the models and their prices; the plan's usage windows, or a spend budget; the price of a usage record.
- **Adapters**: `provider-anthropic` now, the subscription's five-hour and weekly windows, read through Claude Code's own usage request and status line; a spend budget on an API key later, if Daniel names one.
- **The fake**: windows a test sets.
- **The contract tests**: a window at its reserve refuses a session's launch; a reading that is too old or cannot be had is unavailable, and the launch is admitted and says so; a week at its limit is logged as a park of each task with unfinished work, ended once the week is back.
- **The capabilities report**: whether windows exist or only spend, and how fresh a reading is.
- **Known gaps**: the usage request is Claude Code's private interface and may change in any release.

### Fetchers

- **Purpose**: the content behind a link Daniel shares, its text and its pictures, by its kind, so the link inbox names no site or tool.
- **Operations**: `kind`, the kind of link the adapter reads; `capability`, what this machine can do for that kind and what it lacks; `fetch`, one link into text and a short record, sandboxed, with no login anywhere; `look`, a video's frames at named moments or the times its picture changes, which a kind with no video refuses.
- **Adapters**: `fetch-sites`, one adapter per kind, built ahead of the core (H335): reels, web pages, papers, YouTube videos and GitHub repositories; Linux alone.
  `team fetch` runs them with no `teamd`, and refuses every role but the assistant and the coordinator ([ADR 0023](adr/0023-a-fetch-runs-in-bubblewrap-with-one-checked-way-out.md) holds the sandbox).
  A refused private address decides the fetch whatever else ran: the host it names is the one the sandbox's proxy refused, which may be a host the fetched side chose (a page's redirect or its embedded link), rather than the one Daniel gave.
  Before a reel or a video, at most once in 24 hours, yt-dlp updates itself from its signed releases, inside the sandbox (T782 Q2): a newer one is used only when its signature, its sha256 and the version it prints all hold, and else the one in place stays.
  T812 gives the reel and the video `look`, as `team fetch --at` and `--changes`, reads a photo post's pictures at its first read, the first 20, from the addresses yt-dlp's answer lists, and an image leaves the sandbox as raw pixels, from which `fetch-sites` writes the PNG ([ADR 2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels](adr/2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels.md)).
- **The fake**: `FakeFetcher`, canned answers: a text, hostile text, a login wall or a private address; a tool can be taken from it, and it keeps the arguments its stages would have had; its look gives a canned frame a moment, or `0:00` as its one change, for a reel or a video.
- **The contract tests**: a fetched text is never empty; a login wall is refused; a private address is refused; a missing tool makes the fetch unavailable and is in the capability; hostile text comes back as plain text and in no stage's arguments; a look of a kind with a video succeeds, with an image or a change and never neither, and a kind with no video refuses it.
- **The capabilities report**: each kind as whole, caption alone or none, with the tools it lacks and whether `team fetch --install` brings each; for a reel it checks neither `curl`, which a share link and a photo post's pictures need, nor Chrome, which a share link may need.
  It also says yt-dlp's version and when its newest release was last looked for.
- **Known gaps**: a site that cannot be fetched without a login, for which Daniel pastes the text; macOS has no sandbox for a fetch, so it fetches nothing; the text in an image is read by the assistant and by no program; small text over moving footage may not be in the list of changes.

### The API and its doors

`teamd` is the only writer; the `team` command and every door are clients of its API and hold no state.
Daniel talks to sessions, by any door that reaches them, and no one has to address the engine (H1 d6).

The door is the one human-facing concept: a separate process on the API that renders asks and notices, collects attested words and carries conversation to a session through `send_to_session`, which `teamd` delivers through the harness port's send (H272 Q6).
Discord stays the door, behind the API, one door among possible others: `door-discord` now, `door-web` later (H267 Q1).
Today's door is the Discord channel plugin inside the coordinator's and the assistant's sessions; `door-discord` retires it, its first half at step 4 and its second at step 6.
The first half is built, a service of its own beside `teamd` ([The engine and its processes](#the-engine-and-its-processes)): it does the posts of `team post`, `team ask` and the conversation verbs and every read of a word's source, so no bash script reads a word back with the bot token; bash still reads a channel with the bot token to decide whether a word was said under #assistant or the topic channel (`bin/lib/team.sh`'s channel checks), which step 6 moves into the door.

The API has a command side and an event side.
The command side is typed requests with typed refusals.
The built verbs include `hello`, `append`, `status` (`teamd`'s own health alone), `sessions`, `report_show`, `uptake`, `report`, the six `lease_*` verbs (`lease_status`, `lease_check`, `lease_take`, `lease_renew`, `lease_release` and `lease_anchor`), `events`, `door_result`, `post`, `conversation_open`, `conversation_archive`, `ask`, `answer_ask`, `read_word`, `log_word`, `list_inbox`, `adopt_inbox`, `post_inbox`, `owe_add`, `owe_done`, `owe_renew`, `owe_list`, `notice_judge`, `notice_list`, `uptime_status`, `uptime_run`, `consult_record`, `consult_list`, `consult_check`, `preference_propose`, `preference_settle`, `preference_list`, the six `findings_*` verbs (`findings_record`, `findings_triage`, `findings_list`, `findings_numbers`, `findings_look` and `findings_apply`), and the six day-list verbs `day_list`, `day_add`, `day_done`, `day_keep`, `day_drop` and `day_date`; `append` and `log_word` carry untyped JSON, which the generated schema cannot hold against a breaking change.
The design's other names have a step: `approve_plan` and `withdraw_approval` at step 5b are the typed forms that replace `log_word`, `hand_off_lease` is `lease_release` and `lease_take`, built at step 7's phases 1 and 2 and ported in 7b, `answer_permission` and `send_to_session` are step 6's, and the task verbs, which return a task's state, are step 5b's read model views, and of the verbs step 8 needs ([What the kernel cannot hold](#what-the-kernel-cannot-hold)), `stack`, `process_stop` and `ops_record` are step 5c's and `github_get`, `push`, `pr_open`, `pr_edit` and `review_post` are step 5d's.
The event side is a resumable stream by sequence number, built at step 4 as `GET /v1/events?after=<line>`, Server-Sent Events of two frames: `ledger`, a ledger line with its line number as the frame's id, and `job`, a door job for the door that asked.
A door job (read a word's source, post, edit, retract, open or archive a conversation) is queued by `teamd`, sent on its door's stream and answered on `door_result`; a job no door takes in time answers its caller unavailable ([ADR 0021](adr/0021-teamd-never-calls-a-door.md)).
A door job is typed in the schema: its id, its deadline and one branch for each kind, tagged by `kind`, and each kind's job type names its answer's type, so `teamd`'s call takes the job alone and gives that answer, and a kind with another kind's answer does not compile.
`door_result`'s request is any of the door's answers, and the JSON of every job and answer is what it was before they were typed, so a door from before goes on working through the upgrade.
A job frame whose `id` reads but whose fields do not fit its kind, or whose kind the door does not know, reaches the door as an unread job with its reason, which the door answers as a bug and goes on with the stream; a frame with no `id` still breaks the stream.
A notice and a request are typed items on that stream, which each door renders in its own way: buttons in Discord, a numbered list at the command line, a card in a web app (H273 Q10).
Until step 6 `teamd` composes the text of its posts, an ask's ping among them, and sends the door each one finished ([Crates and their rules](#crates-and-their-rules)).
The mention is the door's already: a post job with `mention_owner`, which an ask's ping and an ask of the team's set, is posted with the door's owners' mentions and a space before its text, before the text is cut, each Discord user id in `allowFrom` of the channel plugin's `access.json` as `<@id>` in that order.
With no owner on record the door refuses the post and sends nothing, so an ask's question is posted and its ping fails, and `teamd` reads no file of the channel plugin.
The field is left off the wire when false, so every other post is as it was, and a door that does not know it posts the ping without the mention.
A read of a word's source whose place is the named channel `assistant` covers the threads under it that the message may stand in too: the open ones, and the public ones archived since the message was sent.
One whose place is another named channel, or a conversation's id, covers that place alone, so a word given in another task's thread is not found for this one.
The time a word is bound by is the door's too: a read of a word's source names the message that bounds it, `since`, and the door's `found` answer gives that message's time beside the read one's, both taken from the message ids to the second.
`teamd` judges the bound only after the read, two messages of one second told apart by their ids, and keeps no Discord epoch.
A bound by a time (`team word read --since <time>`, an ask whose question names no message, or a plan's ask) sends no `since`, and neither does a read with no bound.
A `found` answer with no `since` for a read that named one is a bug, "the door gave no time for message <id>", which a door from before the field gives until it is restarted.
A door attests only what its own kind can read back, and never grants ([Authority](#authority)).
An `ask` and a `team_ask` check the question's `Consult:` lines before anything is posted (`teamd`'s `ask_consults`, over `team_model::consult::check`): the writer hands the check its replayed `consulted` and `consult-cited` lines (`consults::Change::Evidence`), `teamd` reads the record files raw and, for a plan ask, the modification times of the plan's files, and any problem refuses the ask with all of them and appends nothing.
An ask that passes attaches each cited record file once, after its other files and, in an ask with `Pictures:` lines, on a message of their own, and logs a `consult-cited` line for each citation in the batch with `asked` (a `team_ask`'s after its settle); the door sends a `.md` record of UTF-8 text as `text/markdown`, which it sends of no other attachment.
The check and the append are not one step, so two asks that cite one record for two labels at once could both pass; the next ask to cite it sees both and refuses.
`team proof check` judges a proof doc by `team_model::proof`, its shape and the newest recorded audit bound to its bytes (the fixed claim naming its path and blob, and the proof quoted whole, as `team proof packet` writes the packet), reading the task's consults through `consult_list`, so the merge gate in `bin/lib/team.sh` (`proof_check`) asks `teamd` nothing new (T895 d2).

Transport is HTTP and JSON with Server-Sent Events over a Unix socket, with a token per client.
The API is versioned from its first release (`/v1`), and its generated schema, `crates/team-api/api-v1.schema.json`, is what a check holds against a breaking change: every version `dev` published that the checkout is built on is compared with the generator's output.
A client reads an error `teamd` answered as `team_api::client::ClientError::Answered`, with the class, the reason id as text and the message, so an id a newer `teamd` made reads on an older client, and a failure on the client's own side is `ClientError::Local`.
The schema's error `reason` is a string with an `enum` of every reason id, held equal to `team_model::error`'s tables by a test, and an id a client does not know keeps its class's exit code and its message, which `crates/team-api/tests/schema.rs` and `crates/team-api/tests/client.rs` hold (T767 Q29).
The check follows each verb's request and answer, and the top-level error, through every `$ref`, and holds a type a request reaches alone to a request's rules, one an answer or the error reaches alone to an answer's, and one reached by both or by neither to both.
A removed or retyped property, type or verb, a lost enum value or a lost branch of a `oneOf` or `anyOf` is a break in both; a property that became required is one in a request, and a property no longer required, a value gained by a named enum type or a gained branch is one in an answer, since a client reads those as closed; a verb that gained a request is a break, and one that gained an answer is not.
A property's string that gains an `enum`, or a value in its `enum`, is compatible in an answer, and an `enum` added to one a request reaches is a break, since it narrows what a request may send.
An intended break goes on `INTENDED_BREAKS` in `crates/team-api/tests/schema.rs`, the check's exact line with why it is safe, usually that `teamd`, `team` and the door are built and restarted together; the door's typed jobs and answers are its first lines.

From Daniel's interface requirements, the API is to carry a list of sessions and a session's stream, Daniel's verified message as its own kind, file transfer to and from a session, the event push, and signed actions for the words; the interfaces themselves are built after the core (H178 req).
The list of sessions (`sessions`) and the event push (`events`) are built; Daniel's verified message and file transfer are step 6's, and a session's stream and signed actions come with the interfaces after the core (T767 Q10).

## Crates and their rules

The core is a Cargo workspace inside this repository, so one PR replaces a bash script and its tests together (T370 d2).
The workspace is virtual, at the repository's root, its crates under `crates/`, the first a skeleton `crates/team-core` (T370 spec).

A proposal, which each step confirms for its own crates:

| Crate | Holds | Depends on |
| - | - | - |
| `team-model` | Events, schema versions and upcasters, every typed machine and its table, the folds, the authority tables, the verbs' routes, `Attestation`, the error type, the report tool's bodies and its answer (`Body`, `Verdict`), which `team-core` judges and builds, config types, the rule registry, the tables of the engine's checks and the guard's checks, and the one shell-text reader that only informs, the CodeGraph search reminder's, which ADR 0022 allows, and the memory index's rules (the load rule, topic notes, a map's regroup plan and the index check, over a directory's texts, a memory's keys and mark, when it is due, and the plan of a review's changes); no I/O | nothing |
| `team-core` | The engine over ports: append, derive, the verifier, the reconciler, the item family, the session machine, the lease and the fence, the config readers | `team-model`, port crates |
| `team-platform`, `team-platform-linux`, `team-platform-macos` | The OS port, with `SecretStore`, and one adapter each | `team-model`; an adapter also the ports |
| `team-vcs`, `vcs-github` | The Vcs port (git, GitHub, both logins, the reviewer App) and its adapter | `team-model`; the adapter also the ports |
| `team-harness`, `harness-claude-code`, `harness-opencode` | The harness port and one adapter each, with its hook entry for the guard contract | `team-model`, `team-platform`; an adapter also the other ports |
| `team-clock`, `team-stacks`, `team-provider`, `team-fetch` | The four small ports of H273 Q14, each with its adapter crate once it names an outside system (`fetch-sites`, `stacks-docker`, `provider-anthropic`) | `team-model`; an adapter also the ports |
| `team-guard` | A library, run as `team guard` by a harness's hook and git's hooks: the tier table, taint, the check of a file tool's path and the fence check, of which step 7 holds the fence ([ADR 0016](adr/0016-team-guard-is-a-library-run-as-team-guard.md)); on Linux it is to read no shell command from step 8, the fence's included ([What the kernel cannot hold](#what-the-kernel-cannot-hold)) | `team-model` |
| `team-api` | The API's wire types, its schema, the report tool's input schema and its client | `team-model` |
| `teamd` | From step 2 the one-shot `teamd ledger` and `teamd generate` commands bash calls; from step 3 the service: wires `team-core` to one adapter per port and serves the API | any member |
| `team-cli` | The `team` command, a client of the API, which reads the config files itself and the ledger and its projections only when `teamd` is down; `team project`, `team models`, `team zone` and `team check`, which read the config and the code checkout themselves, `team guide`, which reads the checkout itself, `team screens`, which reads the config and the kept pictures in a project's primary checkout itself, `team day roll --dry-run`, which replays a team home's ledger itself through `team-core`'s fold (`team day`'s list and its `add`, `done`, `keep`, `drop` and `date` are clients of `teamd`), `team memory regroup --print-map` and `team memory check`, which read a project's memory directory themselves, through `team-core`'s reader, and `team memory mark`, which reads the files it is given itself (`team memory due` and `team memory revise` are clients of `teamd`); `team preference list` without `--proposed` or `--json`, which reads `preferences.md` itself; `team word approves`, which reads the answer it judges on stdin itself and asks no `teamd`; and `team guard`, `team hook`, `team render-config`, `team uptake` and `team fetch` | `team-api`, `team-guard`, `team-model`, `team-core`, `team-platform`, `team-clock`, `team-fetch`, `team-vcs`, `fetch-sites`, `harness-claude-code`, `vcs-github`, `comment-check` and the OS's adapter |
| `door-discord`, `door-web` later | One door each, a separate process | `team-api` only |
| `comment-check` | The comment checker: comment lines per file by tree-sitter grammars, the fixed allowlist, the baseline and the ADR check, and the width of `#` comment lines and Python module docstrings (`comment-check width`), shell, jq and awk files read by text; a tool a repository's CI runs from its release, outside the engine | nothing |

The names are proposals, and a new, renamed or removed crate is a ticket's to name.
Step 2 confirms `team-model`, `team-platform`, `team-platform-linux` and `team-clock`, with `team-core` and `teamd`, and the dependencies they take from crates.io: `serde` and `serde_json` for serialization, `regex`, `sha2`, `jiff` for the clock and, since T811, for `team-model`'s times and for checking Daniel's zone, `clap` for the command line, and `proptest` and `tempfile` for tests; no error helper crate, and no async runtime and no logging, which are step 3's (T674 spec).
Step 3 confirms `team-api`, `team-cli`, `team-harness`, `harness-claude-code`, `team-vcs` and `vcs-github`, and the dependencies `tokio` for the async runtime, `hyper`, `hyper-util` and `http-body-util` for the API's HTTP, `tracing`, `tracing-subscriber` and `tracing-appender` for `teamd`'s log (`team-core` depends on `tracing` too), `schemars` for the API's schema and `rustix` for the process primitive's signals, the user's id and whether a socket's caller has hung up (T703 spec), and, in `team-api`, for opening each file a post names once; `harness-claude-code` takes `tracing` for a transcript's warnings and `rustix` for a send's socket timeout.
`team-cli` depends on `harness-claude-code`, which its row of the table names.
Step 4 confirms `door-discord`, and the dependencies `hyper-rustls`, `rustls` and `rustls-native-certs` for the door's HTTPS to Discord, and `getrandom` for the door's token (T738 spec).
Step 7 confirms `team-platform-macos`, which builds empty on any OS but macOS and takes from crates.io `rustix`, for `F_FULLFSYNC`, signals and the user's id, and `tempfile` for its tests.
Step 7 also confirms `team-guard`, which takes `serde_json`, and `quint-connect` as a dev dependency of `team-core` alone, for the lease's spec, with one `deny.toml` exception for the crate `colored` (MPL-2.0) it pulls in (T716 Q2).
T763 confirms `comment-check`, and the dependencies `tree-sitter` with the grammars `tree-sitter-rust`, `tree-sitter-python`, `tree-sitter-typescript`, `tree-sitter-javascript`, `tree-sitter-html` and `tree-sitter-css`, and `toml` (T763 spec).
Step 5a confirms `toml` for `team-model`, which reads `projects.toml` and `models.toml` and embeds the rule registry's files, and gives `team-cli` its commands that read the config and a checkout themselves, `team project`, `team models`, `team check` and, since T1192, `team screens`, which take `team-model`, `team-vcs`, `vcs-github` and `comment-check` among the dependencies the table names.
T782 confirms `team-fetch` and its adapter crate `fetch-sites`, built ahead of the core, and the dependency `url`, with which `team-fetch` reads a link (T782 spec).
T812 confirms the dependency `png`, with which `fetch-sites` writes an image ([ADR 2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels](adr/2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels.md)), and T1192 gives it to `team-cli`, whose `team screens` reads the kept pictures and writes the joined ones.
`team-model` also takes `pulldown-cmark`, with which it tells the code in a Markdown file from the rest, since `team check` reads no rule citation in code.
`team-cli` takes `tree-sitter` and `tree-sitter-html`, which `comment-check` takes too, to read the guide's pages (T301 spec).
`team-api` holds the help levels every command answers, so `teamd` and `team` print the same brief and full help in text or JSON.

A port's trait, its types, its fake and its contract suite live in the port's own crate, which names no outside system.
An adapter is a crate of its own.
`team-core` and `team-model` depend on no adapter and name no OS, harness, door or host.
That rule means that no behaviour of theirs is keyed on which adapter runs (T767 Q9).
A text check in `tests/rust-tree-rules` holds it in part: each file of `team-core` is held to its count in `tests/rust-tree-exceptions` of lines that reach the machine directly or name an outside system, and a raised count or a new line of the list is left to review ([Crates and their rules](#crates-and-their-rules)).
One exception is step 4's shape: the core composes an ask's ping and the inbox's lines, and `teamd` the rest of its posts, in Discord's markup, and `teamd` sends the door each one finished.
Step 6 moves the rendering into the door, step 5c moves the harness's words out of the core and step 5d the reading of a PR's address.
Three small parts came before step 6, and all are built: the post job says to mention Daniel and the door fills in the ids, the fence's `Call::Discord` is renamed `Call::DoorPost`, and a word's time bound comes from the door's own read.
A door depends on `team-api` only.
`teamd` alone wires adapters to the core.
The table above is what `tests/crate-rules`, a step of `tests/run rust`, holds the workspace to: each member's normal and build dependencies on other members stay within its row.
There, the ports are `team-platform`, `team-vcs`, `team-harness`, `team-clock`, `team-stacks`, `team-provider` and `team-fetch`, and an adapter is a `team-platform-*`, `vcs-*`, `harness-*`, `stacks-*`, `provider-*` or `fetch-*` crate.
A member with no row fails, so a new crate's row is written with the crate.

A dev-dependency is outside the rules, since no build of the crate links it.

No number of 17 digits or more, single underscores between digits allowed, is written under `crates/` or in a `.toml` file at the root, since it could be a real id and the repository is public.
`tests/rust-tree-rules`, a step of `tests/run rust`, names each such line, with no exception; a test that needs such a number builds it as it runs.

The same check reads the text of three crates' sources, tests apart, for what the graph cannot show.
It counts the lines of `team-core` that reach the machine directly (its files, processes, environment, network, OS calls or clock) or name an outside system, and the lines of `teamd`, which is the process, that reach its files directly or start a task or a thread other than on a runtime, a handle or a `JoinSet`, since a background job starts through its list ([The engine and its processes](#the-engine-and-its-processes)).
`team-model` does no I/O, so any such call there fails.
The check also counts, in the files under every crate's `tests/`, the lines that open an `impl` of `Platform`, `Vcs` or `Harness`, since a test scripts the port's fake instead ([The template](#the-template)).
In the files under `crates/teamd/tests/`, those of `crates/teamd/tests/home/` apart, it counts the lines that hold `CARGO_BIN_EXE_teamd`, `serve_on` or `struct Home`, since a test starts the engine from the test home there, with either of its two starts.
What `team-core`, `teamd` and those tests still hold is listed in `tests/rust-tree-exceptions`, a count for each file and kind.
A file with more lines than its count fails, and so does one with fewer until the list says so, so a count goes down as the calls leave.
A new line of the list is a ticket's to name, as a new crate is.
A call that moves to another file, in a rename or a split too, takes its count along from one line of the list to the other, a new line included, and needs no ticket while the crate's total for that kind does not rise.
The check reads text, so it misses a module imported under another name, a macro that hides the call, a call through another crate, a path that only a grouped import holds and a call of a function imported by its own name, whose `use` line alone is counted.
Nor does it compare the list with the base's, so a change that raises a count or adds a line passes it.
Those stay review's to catch.

A crate is added only by a ticket that names it; `cargo-deny` gates licenses, advisories and sources, crates.io only; `Cargo.lock` is committed (T370 d4).

Rust is installed under the home directory with rustup, the toolchain and its rust-analyzer pinned by `rust-toolchain.toml`, and cargo-nextest and sccache pinned in `bin/lib/tools.lock` with a `team-doctor` line and a `team-bootstrap` step (T370 d3).

Each worktree builds into its own `target/`, and worktrees share compiled dependencies only through sccache: in one shared target directory cargo gives a workspace member the same unit in every worktree and judges it fresh by file times, so one worktree ran another's build ([the ADR](adr/2026-12-15-each-worktree-builds-rust-into-its-own-target-directory.md), T859).
The three release binaries bash runs are the exception: a linked worktree whose sources, toolchain and build settings are those of a stored build of the primary checkout's takes a copy of that build from a store on the machine, keyed by their content (`bin/lib/teamd.sh`, [the ADR](adr/2026-12-26-a-worktree-takes-the-primary-checkouts-build-of-the-same-sources.md)).
Each binary holds its code directory in one slot of fixed size (`CODE_DIR_SLOT`, `crates/team-api/src/paths.rs`), so the copy is made to serve the worktree by writing the worktree's path there.
Where the store has no such build, a bats run in a linked worktree builds with the profile `bats`, release unoptimised: `target/bats` holds cargo's output, from which the run puts `teamd`, `team` and `door-discord` in `target/release`, so a program's speed is measured there only after `teamd_build`.
Where there is a systemd user manager, sccache's server runs in a user unit of its own in `agent-team.slice`, so that it is not in the session that first compiled, unless another server already holds the port or the unit does not come up; `bin/lib/sccache-server.sh` starts it, and `sops/resources.md` says how many compiles it runs at once.
The dev profile keeps line tables alone of the debug info, and `team-janitor disk` trims a worktree's profile directories past a cap (`sops/disk.md`).

### Comments and `unsafe`

The Rust tree is every `.rs` file under `crates/`, and it is born under a ban on code comments (H289 Q8).
No code comment is written in it, doc comments (`///`, `//!`) included (H289 Q3).
Test files fall under the same rule, while the fixtures under the repository's `tests/` are not part of the Rust tree (H290 Q14).
The only exemptions are a fixed allowlist `comment-check` holds, never one made by judgment: in the Rust tree, license headers and files with a generated-file marker (H289 Q2).

There is no tag that excuses a comment: a constant's source goes into its name or a named constant, and a non-obvious decision goes into an ADR (H289 Q4).
An ADR is `docs/adr/YYYY-MM-DD-slug.md`, dated by the day it is added (0001 to 0030 keep their `NNNN-slug.md`), in Conventioner's format, and names the paths it governs, which `tests/adr.bats` verifies still exist (H289 Q7).
A hack is never explained in a comment: it becomes a team queue item (H289 Q5).

`comment-check` enforces the rule by `comment-check-baseline.json`, a per-file count of comment lines that only goes down, the Rust tree's at zero (H289 Q6).
`tests/run rust` runs the `comment-check` on `PATH`, trailing comments included.
CI installs the release `bin/lib/tools.lock` pins.
From step 3 `tests/rust-tree-rules`, a step of `tests/run rust`, holds that every crate takes the workspace's lints, which forbid `unsafe` code (T677 Q9) and every panic they can see outside a test: `unwrap`, `expect`, `panic!`, `todo!`, `unimplemented!`, `unreachable!`, indexing and slicing, a string's included, while a release build panics on an arithmetic overflow (T815).

The core forbids `unsafe` code: each crate's root has `#![forbid(unsafe_code)]`, so no `// SAFETY:` comment ever arises, and a crate that someday needs `unsafe` is decided then (H290 Q13).

## Verification

The core is checked in layers, each with the steps it runs at:

| Layer | What it checks | When |
| - | - | - |
| Types | A closed enum and a `match` with no catch-all arm refuse a missed case at compile time | Step 2 on |
| Tables | Each machine's states and transitions are data, tested both ways against the code | Step 2 |
| Property tests | Each typed machine against its table, by generated sequences | Step 2 |
| The fold check | The Rust fold against the jq fold, by `tests/fold-check`: on a fixture ledger of every schema version in CI, and on the real ledger by hand | Step 2, until each jq fold is deleted |
| Replay | `teamd ledger replay-check` replays the whole ledger through the typed machines and names every event a table forbids, in every schema version present, lists the chain's breaks and the unreadable lines, and `tests/fold-check` compares it with the jq lifecycle check | Step 3 on, a standing check |
| The comment ban | `comment-check` holds the Rust tree to its baseline, `comment-check-baseline.json`; beside it `tests/rust-tree-rules` holds each crate to the workspace's lints and `#![forbid(unsafe_code)]`, the tree to no number of 17 digits or more, `team-model` to no direct call of the machine, each crate's sources to no ledger event's key written by name outside `team-model`'s event module ([The record](#the-record)), and `team-core`'s direct calls and outside names, `teamd`'s direct file calls and its starts of a task or a thread other than on a runtime, a handle or a `JoinSet`, the impls of `Platform`, `Vcs` and `Harness` under a crate's `tests/`, and the homes and engine starts of `teamd`'s test files to what `tests/rust-tree-exceptions` lists ([Crates and their rules](#crates-and-their-rules)) | Step 3 on |
| The rule registry | `team check`: every rule's home and test exist, every `[R:<id>]` names a current rule, and a line stating a rule matches its sentence | Built at step 5a, in CI |
| The doc's tables | `team check`: the Writers the contract allows and States columns are generated, and the rest checked against the tree, the enum and the machines ([How it is kept](#how-it-is-kept)) | Built at step 5a, in CI |
| Linked decisions | `teamd` opens an attention item for a superseded decision cited as current, and for one whose `lands_in` resolves to nothing | Step 6 on, a standing check |
| The lease's spec | A Quint spec of the epoch fence, the steal, the steal that also accepts the taker's ledger, offline and a draining successor, `crates/team-core/spec/lease.qnt`, checked with Apalache by `tests/lease-spec` to 6 steps, which CI's `rust` job runs on a PR that changes a lease path (`crates/team-core/src/lease*`, `crates/team-model/src/lease*`, the spec or the driver) or `crates/team-core/src/writer.rs`, and not `fence.rs`, and driven against `team-core`'s lease code and its `Writer`, which makes each append, through `quint-connect`, so the spec cannot drift | Step 7 |
| The injection corpus | `team-guard` against the corpus built for today's hooks; every guard fails closed and says which checks ran | Step 8 |
| Port contract suites | Every adapter and the fake of a port pass the port's one suite | With each port |
| The drills | A handoff and a steal on the two machines, on the Rust lease and fence under the bash handoff and resume, then again after phase 3 | Step 7 |

The property tests, the fold check and the replay hold the typed machines to their tables and to the jq fold they replace (H263 L4-5).
The lease's spec is checked with Apalache and driven against `team-core`'s lease code (H263 Q3).
The injection corpus built for today's hooks is `team-guard`'s acceptance suite (H257).
Since `team-guard` is to read no shell from step 8, each of its cases that is a shell command is on Linux to be met by the home [What the kernel cannot hold](#what-the-kernel-cannot-hold) gives it, or named a known gap.
Each case says so in its `after` field, which names the outcome and who holds it (a verb, the kernel, a check, a removed capability or nothing) once its hook is gone, and the corpus's own test refuses a case without one.
No property is to be proven for now, so Lean and Aeneas stay off the plan until Daniel names one (H263 Q5).

The rule registry, the decision links and the doc tables' checks are designed into the core and built by its steps, never in bash first (T677 c).
A rule is one entry of the registry: its id (`area.name`, lowercase and dotted), its one sentence, the decisions behind it by their ids alone, its home and its test.
Its home is a row of a `team-model` table, by the row's id, or, during the port, a file and a symbol; its test is a test's path and name.
A rule whose home is a table's row carries its rule id in that row, so the sentence lives in the registry and the behaviour in the table ([P6](#principles)).
The registry is TOML files in `team-model`, read at build time so the crate stays free of I/O, and its authority rules sit in a file of their own beside the authority tables ([Authority](#authority)).

The core's tables of rules keep their own design and gain only a rule id on each row:

- the API's verbs per principal, a proposal step 3 confirms ([Authority](#authority));
- the words' validity rules, typed at step 2, with the source's facts verified at step 4 and each rule's evaluation, which bash holds today, built once at step 5d;
- the tier table, which `team-guard` enforces for `teamd`'s actions at step 5e and for sessions at step 8;
- step 5e's engine checks, one for each mechanical rule of the coordinator's manual, listed in a table of `team-model` that `team-core`'s engine reads;
- `team-guard`'s guard checks, listed in a table of `team-model` that `team-guard` reads.

`team check` is one command of `team-cli`, which reads the checkout, and its pure logic is in `team-model`; CI runs it from step 5a.
The comment checker's check that an ADR's paths and symbols still exist is `comment-check`'s, and `team check` resolves a Rust or Python file's symbols through the same function of its library, so `team-cli` depends on `comment-check`; a bash function, in a file other than a bats file that `comment-check` reads as shell, a jq def and a bats test are found by the line that defines them.

The decision check is `teamd`'s from step 6.
It opens an attention item for each superseded decision cited as current, in the docs, in the records' text (memory and the review rules) or among a rule's decisions, and for each decision whose `lands_in` resolves to nothing: a section anchor this doc no longer has, a task closed unmerged, a missing rule, or a path that does not cite it.
A line that also names the decision superseding it is history, and is never reported.
A `lands_in` of `nowhere` with a reason is never reported.

CI checks the workspace on Linux, and that check is required.
The bash suite runs each night on the MacBook while it holds the team, its failures an item for the coordinator (T767 Q18), and no macOS CI is required until Daniel says (T370 d1).
One macOS job, `rust-macos`, reports on every PR and trial commit and does its work on a Mac, one of GitHub's runners, unless `rust-paths` answers that no Rust path changed; it is required by nothing yet, and a red run of it is fixed without blocking a merge (H194).
The Rust integration tests run on both systems but for the cases that read `/proc`, an abstract socket or systemd, those that need something else macOS lacks, as the link fetcher's sandbox is, and the files that are one system's whole, which `tests/README.md` names under "macOS".
The comment checker's release workflow also builds on macOS, on `dev`; no merge waits on any of its checks, which `bin/lib/advisory-checks` names beside `rust-macos`'s.

## Migration

There is one append path during the port: from step 2 bash's `ledger_append` calls the Rust append, one binary, one lock, one chain; from step 3 it goes through `teamd`; and the jq fold stays the oracle until each read model's step deletes it (H271 Q3).
The jq lifecycle fold stays the readers' fold and, with its problems and `check_lifecycle`, `teamd`'s oracle until step 5b.

Each step deletes the bash it replaces in the same step, so no part has two paths for good.
Three engine handlers wait for a confirmation before they act ([The engine's handlers](#the-engines-handlers)); the rest act from the day they land.
[The order of work](#the-order-of-work) says what may still change in a bash file a later step replaces.
The retro judges each step by the measures taken before step 1 (H1 rules).

From step 3 `teamd` is the one scheduler: it runs `team-timers run` at each five-minute mark while the machine's `heartbeat-enabled` flag exists, so each step of today's heartbeat that is still bash runs from it until the step that ports it.
A start of `teamd` runs a mark at once when the health record holds no last run or the last run began over five minutes before, and no run of the `teamd` before it is still going.
A mark that falls while the run before it is still going is skipped, with a line in `teamd`'s log saying so.
A run outlives a `teamd` that stops, so `teamd` notes the run under way in `heartbeat-run.json` in the state directory: its pid, when that process started and when the run did.
The next `teamd` takes a noted process that is still the same one as its own run, whatever `heartbeat-enabled` says, starts none beside it, and skips marks until it ends, with an end whose exit it cannot know.
A read that finds the process gone or another in its place ends such a run, and so do reads that have failed in a row for five minutes, after which the heartbeat's lock is what keeps the next run off one still going: fewer failed reads keep it, and until one read has found it, `notice_judge` takes no caller as it.
The note is trusted as written, so until confinement (step 8) whatever writes the state directory can name a process of its own there.
From step 4 the lease holder's `teamd` runs each project's production checks itself at the same marks, its outages notices of source `uptime`.
Its marks are wall-clock five-minute boundaries waited for on a monotonic clock, a next mark more than a period away means the clock went back and is due at once, and each mark it handles is the alive notice the watchdog waits for, T734.
`team-merge` installs and restarts `teamd`'s service after each build of it, and moves the heartbeat from its systemd timer, or on macOS its launchd job, into `teamd`, on the first merge after step 3's plan was approved that finds the old job, and each merge after it checks again (T703 Q3).
It also restarts the service when its process does not run the built file, told by the file's device and inode, never by start times, T734.
A service that does not match its definition has the definition written again and is restarted, or started if it is down.

The port runs one task at a time, at queue priority 1 (T370 d5).

## The order of work

The steps are H1's (H1 steps), begun with the toolkit (H1 d3).
They are ordered so that each needs earlier steps only: the platform port and its Linux adapter start at steps 2 and 3, the harness port at step 3, and step 7 holds the lease, the fence, macOS and the drills (H273 Q12).

<!-- data: steps -->

| Step | What | Needs | Ends when | Done by |
| - | - | - | - | - |
| 0 | Sort the open and queued agent-team work against the port | - | Daniel has a list to approve | T359 |
| 1 | The Rust toolkit, the build setup, CI | 0 | A builder with the toolkit passes its evals | T370 |
| 2 | The model and the record: `team-model` (the event enum with schema versions, upcasters and door-neutral kinds, every typed machine with its table, the folds, the error type, the authority tables' types), the Rust append (contract, hash chain, lock) that bash's `ledger_append` calls, Platform's paths, locks and file semantics with the Linux adapter, the Clock port | 1 | The Rust fold agrees with the jq fold on the real ledger, and every append goes through the Rust append | T674 |
| 3 | The engine service: `teamd` installed and supervised through Platform (service lifecycle, the socket with peer credentials, the process primitive; Linux), `team-api` and the `team` command, bash's appends through `teamd`, the Vcs port, the Harness port with its Claude Code adapter and the session machine, effects with the reconciler, the replay check, workers' reports kind by kind | 2 | The coordinator pastes no worker message | T703 |
| 4 | What waits on someone: the item family (requests, the inbox, notices), `current.md`'s asks and owes retired, the verifier of Daniel's words with the re-check at the source, proposals in place of queue files, memory proposals, findings that can expire, and `door-discord`'s first half (it posts asks and notices, and reads a word's source back) | 3 | `current.md` holds no request, and no review note is a hand-made file | T738 |
| 5a | The crates' base (the error reasons by owner, typed roles and effect kinds, one test harness), the config readers (`projects.toml` and `models.toml` as `team project` and `team models`, a reviewer's verdict facts) and the rule registry with `team check` (rules, citations, the doc's tables, the toolkits' names) | 4 | `teamd` runs no `bin/team-project` and no verdict script, the doc's bats file is deleted in favour of `team check`'s rules, and the port map holds no script row of step 5a | T768 |
| 5b | The read model as the readers' fold: events read once as typed, version-checked events, a view per question, `team-snapshot`, `team-state`, `team-time`, `team-retro`, `team-tickets` and the inbox's rules as views, the Ticket and Drill machines, `team-sweep`'s rules as attention items, health problems, the session machine's events | 5a | `bin/lib/ledger.jq` and `tests/fold-check` are deleted, and the port map holds no script row of step 5b | - |
| 5c | The engine's handlers and the launch: the runtime of [The engine's handlers](#the-engines-handlers), the principal resolved once, the launch as an action with its admission, level, limits and placement, the Docker stacks and provider ports, briefs, toolkits and grants as data, stow and resume of a session, the usage record, hand-off delivery, the review cycle's routing, the coordinator as a launch, and the gate's launcher in Rust, with its read list, its closed sockets and its containers ([The gate's agents](#the-gates-agents)) | 5b | No script under `bin/` runs `claude` but those of steps 5d, 6, 7 and 8, the port map holds no script row of step 5c, and on Linux the gate's settings start the Rust launcher, with the one in Python retired there | - |
| 5d | Merge and close in the engine: the merge gates and the evaluator of the words' validity rules, the merge queue with a merge judged as the base's host makes it, the checks wait, the catch-up, the reviewer App's check and a review's posts, open, close, the checkpoint and the records' push, the code checkout's follow | 5c | The coordinator runs no command in the background to wait, no session is given a GitHub login, and the port map holds no script row of step 5d | - |
| 5e | The manual holds judgment only: an engine check with a registry id for each mechanical rule of the coordinator's manual, the tier table for `teamd`'s own actions, the content scan as `team-guard`'s check of `teamd`'s outbound commands, judgment sessions woken by attention items | 5d | Every row of T662's inventory a script can decide has a registry id whose home is an engine check, `team check` finds each cited in the manual, and the port map holds no script row of steps 5a to 5e | - |
| 6 | The assistant's commands and researchers, hand-offs as items with their decision links, the decision check, interviews as lists, and `door-discord`'s second half (conversation through `send_to_session`, permission answers by buttons), which retires the channel plugin | 5b, 5c | `bin/team-thread` and `bin/lib/threads.sh` are deleted and no settings file loads the channel plugin | - |
| 7a | Phases 1 and 2: the lease and the fence in `team-core` with their Quint spec, the hash chain anchored in the lease, the macOS platform adapter | 3's phase 1 | The lease and the fence in Rust, the anchor and the macOS adapter are merged | T716 |
| 7b | Phase 3: `team handoff` and `team resume` in Rust, which call the stow step 5c's launch moves; then the drills on both machines | 5c, 7a | A handoff and a steal drill pass on the two machines, run again after the Rust handoff and resume | - |
| 8a | Confinement as the boundary: the tiers and taint enforced by `team-guard` behind every harness's hook, each role's write and read rights, then on Linux the text guards turned off and the deny rules deleted ([What the kernel cannot hold](#what-the-kernel-cannot-hold)) | 5e, 7a, 7b | On Linux no session runs `bin/hooks/command-guard` or reads a command through `bin/lib/command_text.py`, once all six hold: **1** no session reaches a broker's socket, which step 8's confinement closes; **2** `teamd` takes a caller's session from its cgroup and gives a caller it cannot place no verbs, as step 5c builds, and no session's write set reaches the cgroup file system; **3** every role has a write set, the builder's and the gate's agents' too; **4** every role has a read set, the gate's agents' too; **5** the kernel holds a session's signals, with step 5c's `process_stop` verb or one confinement for the whole session; **6** the verbs of steps 5c and 5d that [What the kernel cannot hold](#what-the-kernel-cannot-hold) names are in use and no session holds a GitHub login. The gate's command guard and deny rules go in the same step, on Linux, each once a drill shows the kernel refusing what it guarded. macOS keeps its guards until how its workers are confined, [Open](#open)'s, is decided | - |
| 8b | A fresh machine's setup, one binary once the bash is gone | 6, 8a | `bin/` holds no script a fresh Linux machine needs | - |

<!-- /data: steps -->

Steps 5a to 5e move the team's lifecycle into the engine one part at a time, each action claiming its effect first.
A script row is a row of the port map's commands, hooks or library tables whose path is bash, jq, awk or Python; a row whose note begins "Config" and every row of the records table stay when the sub-step that reads them lands.
A row whose Step cell is a range or a list counts as a row of the last step it names.

Each sub-step ports against an oracle, and some of it is new:

- 5a: the oracle was `tests/team-project.bats` and `tests/team-models.bats`, each run against both readers until its callers moved and its script went, and the cases of the doc's bats file as `team check`'s tests; new were the unknown-key rule, the two reports only a builder sends, the client's answered error and the toolkits' names.
- 5b: the oracle is the jq fold on the real ledger (`tests/fold-check`), until each fold is deleted; new are attention items for `team-sweep`'s problems, a health problem for a replay break after the baseline, a ticket file's hash at approval, the refusal of an event kind the enum does not name and the read through a `teamd` one-shot while `teamd` is down.
- 5c and 5d: the oracle is the bats cases of each script they replace, pinned at a commit and re-pointed at the `team` command before the script is deleted; new are the requirement rows whose notes say "New" or name a ticket of T764, each a ticket of its own after its sub-step's parity.
- 5e: the oracle is T662's inventory, each row an engine check with a test; new are judgment sessions.

"Prerequisite queued" and the stacked build, proposed below the requirement rows, come after 5d, not in it.

Each sub-step's planner takes these rows of the crate reviews' synthesis (`tasks/T767/scratch/report.md`):

- 5b: S21 first, then S48, S50, S51, S53, S55's attention item, S70, S89, S91, S94 and S97.
- 5c: S22 first, then S19, S20, S30, S42's harness words, S49, S52's launch, S54, S68, S69, S71, S76, S87, S88, S122, S124 and S131.
- 5d: S23 first, then S19, S39's rule for clean merges, S42's PR addresses, S52's logins and killed push, S55's first Vcs row, S90 and S93.
- 5e: S125.
- S130 goes with whichever sub-step next changes each of its files.

The verbs 5c and 5d build in place of a session's own commands are those of the guard census (`tasks/T779/scratch/report.md`), each a requirement row of its step (T767 Q2).
Their names are proposals, which 5c's and 5d's planners confirm.
Once 5c's design is written and before its first build ticket, `/claude-api harness-audit` runs once on it, which the coordinator arranges, since a worker's settings refuse `claude -p`, and its findings go to 5c's planner (H334).

`door-discord` is built in two halves, at steps 4 and 6, and every script of the [port map](#the-port-map) has a step, the operations scripts among them (T648 Q5).

From step 7 the hash chain is anchored in the lease ([The record](#the-record)).
The reviewer pilot on another harness is a measurement, built as a second Harness adapter once step 5c moves the launch into the engine, and the switch of a harness comes after the core.
Every step's row in the [port map](#the-port-map) says which bash it deletes.

Step 7's phases 1 and 2 (row 7a) need step 3's phase 1 alone, for 2026-12-18, the day Daniel leaves the home PC and the team must run on the MacBook (T648 Q9), so they run beside step 3's phase 2 (H318).
Phase 3 is row 7b, and 7b needs 5c, which holds the launch and the stow, since the handoff and resume it ports call that stow.
The drills take two sittings at the Mac: T258's bash drills once step 7's phase 1 merges, then step 7's own after step 3's phase 2 and its cutover (T716 Q6).
Step 7's phase 2 is the lease and the fence in Rust, and its phase 3, `team handoff` and `team resume` in Rust, runs after 2026-12-18 as a task of its own (row 7b), with the drills again after it; until then the drills run on the Rust lease and fence under the bash handoff and resume (T716 Q1).
Until phase 3 reworks the handoff, the fence guard keeps passing a lease this machine released, as the bash does (T767 Q23).
The guard's own reading of a lease as lost, which differs from the lease machine's, is to get a name of its own before then, and has none yet.
After the drills the lease's module in `team-model` is to be split into files by its concerns, and step 8 is to move the fence's verdict into `team-guard` (T767 Q33).
Until step 5c `teamd` runs today's bash stow in a lease handoff, as it runs every step still in bash ([Migration](#migration)).
Once the macOS adapter exists, a step that adds a platform operation adds it to both adapters, and the drills run again after step 5c changes what a lease handoff stows.

Step 3 builds the engine service, the append through `teamd`, workers' reports, the three ports and the replay check, and moves the read model views, the health problems and the session machine's events to step 5b, the `review` event of a reviewer's report (`teamd` takes a verdict as a `done` line today) to step 5c and the registry's reader to step 5a, which its port map rows say (T703 Q1).

A fresh machine's setup is step 8b's, which needs step 6 as well as 8a: `bin/team-assistant`, `bin/team-topic`, `bin/team-digest`, `bin/team-ui` and `bin/claude-assistant` source `bin/lib/team.sh`, whose port map row runs to step 8, so until step 6 has ported them a fresh machine needs every bash tool, and one binary is true only at the end, and on Linux alone while macOS keeps its guards ([What the kernel cannot hold](#what-the-kernel-cannot-hold)).
Until step 8 the engine's binary keeps the name `teamd`, which libteam's `/usr/bin/teamd` on the home PC has too, so whatever runs it is to name it by its absolute path, as its service's unit does (T767 Q35).

The rule registry and `team check` are step 5a's, and by step 5e each of the coordinator's mechanical rules is an engine check with a registry id, which the manual cites (T677 Q6).

Bash work that a step replaces is not fixed: its note becomes a requirement of the step that replaces the code (H329), and a kept bash change that adds behaviour has a line naming its requirement and its step too.
A task starts before that step only if the code it changes survives the core and it touches nothing the step being built is changing.
From the approval of a sub-step's plan, the scripts that sub-step replaces are frozen.
A defect that loses work or hides a red check is the exception to both rules: it is fixed in bash before that approval and after it (T767 Q8).
Each row names the requirement and the step that builds it, and its note names the bash work it covers; a requirement that is built has no row, its section says it (the Harness port's operations, the API's help levels and the comment ban):

| Step | The requirement it builds | Note |
| - | - | - |
| 1 | A language server for builders: rust-analyzer, pinned by `rust-toolchain.toml` | Paused: T658, a trial of TypeScript and Python language servers; done for Rust by step 1 |
| 2 | The hashes of `plan.md`, `spec.md` and `scope.txt` at a plan's approval are in the record, so a later edit can be named; built: `plan-approved`'s `plan` field, typed as the plan machine's approved version; its tickets' hashes join them at step 5b | Paused: T653, with step 5b |
| 3 | No worker credential can push to the team home, so no append bypasses `teamd` | Kept: T652's check that none can |
| 3, 5c | The engine delivers its own hand-offs: a fix round goes to the live holder's session, the reviewer it hands off from is stopped, and the round is logged as that holder's running round | Paused: the queued item that `team-next` delivers its hand-offs |
| 4 | A task's plan links a queued proposal to the task only by a "From the queue:" line naming it, never by another mention | Kept: T723, tested by `tests/team-queue-tidy.bats` |
| 4 | In a project whose registry key `design_watch` is true, a review's notes wait for the weekly architecture review's triage and leave as one batch, a design note as a candidate; in one whose `notes_look` is true they wait for a weekly notes look, all but those a user would hit; other projects' notes do not wait | Kept: T713, as `team findings record`'s Proposed review-notes proposal, which waits for `team findings triage` or the notes look, beside the approved proposal for a user's faults, tested by `tests/team-queue-notes.bats` and `tests/team-open.bats` |
| 4 | Opening a task on a ready review-notes item with `team-open --queued` takes the project's other ready review-notes items into that task too | Kept: T723, tested by `tests/team-open.bats` |
| 4 | A merge is refused while the PR's own list of steps before the merge has one not done | Kept: T723, tested by `tests/team-merge.bats` |
| 5d | A merge is refused while the PR's body carries an agent attribution line, the lines no commit message may carry | Kept: T916, in `bin/team-merge` through `ATTRIBUTION_RE`, tested by `tests/team-merge.bats` |
| 4 | An ask for Daniel's OK to run a script stays open until its own answer, never settled by an old merge word on a PR its text names | Kept: T733, tested by `tests/team-ask.bats` |
| 5b | A plan edited after its approval is named when it happens, with the way on: approve it again, or ask Daniel | Paused: T653, with step 2 |
| 5b | The findings `team queue list --json` makes (`queue-ready`, `queue`, `notes-look-due`, `queue-audit-due`, `queue-review-due` and the findings of the queue answer that are not Daniel's) become attention items, with the same texts and next steps | Kept: T843's `queue-review-due`, made in Rust by `team queue list` and passed on by `team-sweep`'s queue relay, tested by `tests/team-queue-review.bats`, and T1113's `queue-audit-due`, made and passed on the same way just before it, tested by `tests/team-queue-audit.bats`, and T1125's `notes-look-due`, one for each project whose look is due, made and passed on the same way before both, tested by `tests/team-findings-look.bats` |
| 5b | An architecture review is due weekly and when a Rust step lands, as an attention item | Kept: T713's `bin/lib/architecture` and `architecture-due` |
| 5b | A memory review is due for a project by its memories' dates and ends and its waiting rules, as an attention item | Kept: T1011's `team memory due` and `memory-due` |
| 5b | A plan's approval records the sha256 of each ticket file beside `plan.md`'s, `spec.md`'s and `scope.txt`'s, and a done ticket whose file changed since opens an attention item naming it and the tickets it blocks; the engine never undoes a done ticket (T767 Q4) | New |
| 5b | An event kind the enum does not name is refused at every schema version but the two historical kinds of version 0, which are named (T767 Q19) | New, tested by `crates/team-core/tests/replay.rs` and `crates/team-model/tests/contract.rs` |
| 5b | With `teamd` down, `team` reads the records through a `teamd` one-shot, as `teamd ledger fold` is, never by a replay of its own (T767 Q25) | New |
| 5b | A drill's run is a ledger event, its machine beside the health probes that read "due" (T767 Q24) | Ported, with the Drill rows moved here from step 7 |
| 5b | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/lib/health.jq` and `bin/team-tickets`, tested by each script's bats file |
| 5b | While the account is out of usage (a fresh reading with the 5-hour window or the week at 100% or over and not reset) no finding ages toward being left unattended, and each is dated anew from the last such look; a model's own window does not count, and the alert names it and its remedy instead | Kept: T983, in `bin/lib/health.jq` and `bin/team-timers`' coordinator step, tested by `tests/team-timers-health.bats` |
| 5b | The time report starts a park logged after the fact at its `since`, though lines that move no task came between | New; until then `bin/lib/time.jq` starts it at the last such line |
| 5c | A rereview can follow a PR already handed off, on its current head | Paused: T654 |
| 5c | A fix round that changes a code file, or resolves a merge of the base by hand, gets a rereview, never a verify | Kept: T660's proposal 2 |
| 5c | A review whose findings are only notes passes, each note recorded for the next ticket's brief or a follow-up | Kept: T659 |
| 5c | In a project whose `design_watch` is true, a PR's 3rd, 6th and each later multiple-of-3 review with findings, and the churn alarm, pause the task with an ask offering a redesign; in another project the churn line stays and the decision is the coordinator's | Kept: T713's `team-next` design pause |
| 5c | The engine launches a builder of one ticket at most three times, then opens an attention item for the coordinator's recovery judgment (T767 Q5) | New |
| 5c | A session has a team id, minted by its launch, with its mapping to the harness's own reference (T767 Q26) | New |
| 5c | The launch's rendered config and the search reminder hook are operations of the Harness port, in its trait, its fake and its suite, before a second adapter is built (T767 Q27) | New |
| 5c | A stow counts as unfinished a builder that holds a round sent by message for a review's findings or a merge of the base, until its next `pr`, `done` or `review-ready`, the merge of the task's last open PR or the launch of a redesign's planner, so a handoff's stowed roles and the resume relaunch it | Kept: T807, in both folds; a round for failed CI checks is not counted |
| 5c | A reviewer's notes are typed parts of its report, so no note is read back from free Markdown | New: T725's review notes |
| 5c | A builder is told its context use and the mark at which it is replaced, as a trial whose arms, measures and end 5c's plan sets; the review rounds and the guards stay as they are | New: a small trial, after parity |
| 5c | `teamd` takes a caller's session from its process's cgroup, and a caller it cannot place has no verbs; Daniel's own shell, the coordinator, the assistant and the team's services and timers are placed by name first | New: T779 |
| 5c | `launch` refuses a worktree handed on from another session that holds uncommitted changes, since a planner's and a reviewer's shell can change the code there | New: T779 |
| 5c | `process_stop` stops a process by its id or its listening port, only one in the caller's own cgroup and never the harness's own, through a pidfd; it exists before the kernel refuses signals between Bash calls | New: T779 |
| 5c | `stack` is the only way to a container for a session and for a gate agent: `teamd` checks the config Docker would run, rendered into its own directory, so that each bind, build context, env file and secret file resolves inside the worktree and no service is privileged, takes a device, joins a namespace of the host or mounts a socket; `once` starts a one-off server the project declares | Ported with a check: T779 |
| 5c | `ops_record` records a production toolkit's typed call before and after it runs, and a call that cannot be recorded is refused | Ported from `bin/hooks/ops-log`: T779 |
| 5c | Each report copies the task directory's files into the records, so a session that empties its directory loses only what it never reported | New: T779 |
| 5c | On Linux the gate's launcher is a Rust program behind the settings the first one had, and holds an agent and a project's command to their write set and read list, with every broker's socket closed | New: T1148 |
| 5c | Only the gate's launcher registers a gate run with `teamd`: a registration from inside an agent is refused, and the run's placement and stack go at its end | New: T1148 |
| 5c | The launch takes its toolkits from their manifests and its grants from the grant table, both data, and records them apart | T764 ticket 02 |
| 5c | A launch resolves its toolkits' `requires` | T764 ticket 03 |
| 5c | `need-toolkit` opens an attention item, of the kind 5b builds, that the engine checks first; a built-in server never replaces a toolkit's in silence | T764 ticket 03 |
| 5c | While a Mac holds the team, the bats suite runs on it each night, since CI runs it on Linux alone, and a night that did not pass is an item on the coordinator's list | Kept: T780's `bin/lib/nightly-suite`; at 5c, whose oracle is a replaced script's bats cases, since it runs effects and waits |
| 5c | A cgroup's memory use is its working set plus its swap (memory.swap.current), a process's its proportional set size plus its proportional swap; the budget is a figure of RAM, `memory_gib` or without it the level's share, and admission, the stow plan, the learned costs (measure footprint) and the statuses read that use, while the slice's MemoryHigh is held against the working set alone | Kept: T883 |
| 5c | The slice's MemoryHigh is worked out with the slice's own files in /tmp that no process maps (its memory.stat's shmem less file_mapped, kept in each reading as memory.team_tmpfs) out of the other programs' memory, since the kernel counts them as the slice's use; the budget and admission still count them | Kept: T1190, in `bin/lib/reading.sh` and `bin/lib/capacity.jq`'s `level_limits`, tested by `tests/team-level.bats` and `tests/team-capacity.bats` |
| 5c | Every process in the team's slice runs at oom_score_adj 1000, raised by each placement and the heartbeat's sweep, and the gate daemon's unit sets OOMScoreAdjust=1000 | Kept: T883 |
| 5c | The coordinator, the assistant and teamd come before the workers: by a slice of their own with a higher CPU weight and protected memory, on Linux alone | Kept: T1080 |
| 5c | New work (a new task, the first launch of a role in a task but a reviewer's, a stowed task's resume) waits while the machine's 5-minute load average per core is at or above load_per_core (1.5) and, where idle time is read, it stood under a tenth idle, and with `base_cores` set also while the base is full (a new session would pass session_share (0.7) of it) or the team is held to it; work in flight never does, and stacks, heavy runs and test runs never wait for the load or a full base, but with `base_cores` set they do wait while the team is held to the base or the allowance does not cover them; a load that cannot be read admits by memory and says so; and cores full for 60 minutes are an alert | Kept: T979, changed: T1088 |
| 5c | A worker's shell routes a call that starts with one of its project's test commands, the project's `test_commands` or without it the team's default list, a leading load of the stack's environment passed over, and names no self-admitting command, through the run admission; every other call runs unrouted, and the route refuses nothing of its own | Kept: T968, T1088 |
| 5c | A session reserves its role's average use, its test runs' memory counted in it, and the room kept for runs is the largest of what those averages pay for, one largest test run and what the live runs hold; with `memory_gib` set that room is also never under one largest heavy run's estimate, for admission alone, as over budget and a stow count it at one test run | Kept: T968, changed: T1088 |
| 5c | A gate stack whose worktree is gone, and a team stack whose tasks are closed or worktrees gone, go at the next heartbeat | Kept: T1088 |
| 5c | With the figures set, the whole team's CPU has a base, a ceiling and an allowance in core-hours, which use above the base spends and use below it refills, written by the heartbeat's level step alone; one definition gives the CPU the team may use now, the ceiling while the allowance lasts and the host does not limit the machine, else the base, both lower at level minor, held by the CPU quotas of the team's slice on Linux and of each team container, so running work is slowed and never stopped | New: T1088 |
| 5c | While the machine's host gives it less CPU than it asks for, seen as steal, the team is held to its base, no heavy run, test run or stack starts, new work waits, and the allowance stays smaller, a quarter at each new episode and never under a quarter of its figure, until that figure is changed | New: T1088 |
| 5c | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/team-quota`, `bin/team-capacity`, `bin/team-level`, `bin/lib/capacity.jq`, `bin/team-stack`, `bin/team-janitor` and `bin/lib/nightly-suite`'s window and night key, tested by each script's bats file |
| 5c | While the week's usage is out, each open task with unfinished work holds a paused of cause limit, logged by the heartbeat and ended once the week is back; the account's own usage reading is trusted over a session's status line | Kept: T981 |
| 5c | No worker session is launched while the week's usage is at or over quota_reserve (95%) before its reset, the load check and ops apart, and stacks and heavy runs are not held; the refusal is a paused of cause limit with its role, named again once the launch would be admitted | Kept: T981 |
| 5c | The quota reading says when the week's usage would reach quota_reserve before its reset, at the last day's rate, from every machine's readings and only those of the running week, each hour's highest, so a session's old reading lowers none; it says nothing on too little to go on | Kept: T1219, in `bin/team-quota`, tested by `tests/team-quota.bats` |
| 5c | A new task is admitted by a kind of session its path sets: a topic as a topic session; `optimize`, `research`, `retro`, `architecture`, `memory-review`, `queue-audit` and `notes-look` as a planner, a `research` task opened for an ops session too, since its path does not tell the two apart; a feature as a builder, since one soon follows its planner; and any other path as a builder | Kept: T1114, in `bin/team-open`'s room check, tested by `tests/team-open.bats` |
| 5c | A fill relaunches a ticket's builder launched on this machine before its present boot and not running since, its work left in its worktree, and one that ended with no boot since is named for recovery | Kept, in `bin/team-next`, tested by `tests/team-next-tickets.bats` |
| 5c | A stow of a task that is stowed and waits to resume with no launch but an ops one since that stow, names its roles that nothing ended since, from any machine, and one already stowed from this machine is stowed again only when its worktrees changed or it has unfinished work, as a builder a review brought back is | Kept, in `bin/lib/stow.sh`, tested by `tests/team-stow.bats` |
| 5c | A handoff's and a level's stow wait for the `paused` `stowed` of each live worker of the tasks stowing, a topic's included, at most 10 minutes, and name each that did not answer | Kept, in `bin/team-stow --wait`, tested by `tests/team-stow.bats` |
| 5c | A step of a stow that fails and still leaves its task stowed is logged with its task, step and reason, and the resume report names it | Kept, as `stow-step-failed`, tested by `tests/team-stow.bats` and `tests/team-resume.bats` |
| 5c | Stopping a task's stacks where Docker is off is no failure of the stow | Kept, in `bin/team-stow`, tested by `tests/team-stow.bats` |
| 5c | A worktree where a session with a process, or a process of this user, has its working directory keeps its Rust builds; the cap on Rust build output is the larger of 40 GiB and a quarter of the space free with no build output; a session list, processes or free space that cannot be read trims nothing | Kept: T1090, in `bin/lib/disk.sh` and `bin/lib/tmp.sh`, tested by `tests/team-janitor-disk.bats` |
| 5c, 5d | Every git operation in a task worktree takes the worktree's git directory from the repository's own record, never from the worktree's .git file, and a launch, a hand-off, a slot's reuse and a close refuse a worktree whose .git file names another | Kept: T714 |
| 5d | Several merges land at once, each from its own snapshot of the code's scripts, and the code checkout follows the base as each that merged its project ends, waiting for no other merge's checks or landing | Kept: T729, changed: T933 and T1252 |
| 5d | A PR the merge queue merges although the checks of its own trial commit failed is said so, naming the failed jobs and their links, in the landing's result and again as the merge run ends, and the coordinator opens a fix task at once | Kept: T749's `merged-over-failure` in `bin/team-land` and `bin/team-merge` |
| 5d | A worktree the checkpoint skips at its deadline is a note, no failed step, sweep finding or health alert, while its newest snapshot is under an hour old (counted from its first skip in a row, a time stamped ahead of the clock counting from the run), and a failure from an hour on; real failures still alert after 2 runs | Kept: T853's `SNAPSHOT_BOUND_SECONDS` in `bin/team-checkpoint`, whose `checkpoint-first` times the port keeps |
| 5d | Neither a worktree's archive and snapshot nor the usage export keeps the heartbeat's checkpoint's records commit, their push or the lease's anchor past the step's limit: each is stopped at a bound of its own, the worktree counted as a skipped one, and a checkpoint stopped on the way says which stage it was in and what each before it took, the last of them kept in the failures log | Kept: T1110's `keep_bounded` and `stage` in `bin/team-checkpoint`, and `checkpoint_step` in `bin/team-timers` |
| 5d | The search for email addresses in a file or a text takes time in step with its size, however long its lines are, but for a run of address characters that itself holds an address, since it holds the ledger's lock in a records commit: it splits before it matches, or uses a matcher that is linear | Kept: T1212's `text_emails` in `bin/lib/team.sh`, tested by `tests/team-checkpoint.bats` and `tests/data-check.bats` |
| 5d | A merge is judged as the base's host will make it, with no custom merge driver, in `team-catch-up`'s and `team-merge`'s refusals and `team-next --ci`'s next step, and a head is tested against the queue's entries ahead of it, naming the one it conflicts with; the Vcs port gets the operation and its contract test | Paused: the queued merge-driver item, a requirement of this step's merge and close, with no bash fix |
| 5d | A failed step of a CI run that met an HTTP error downloading a pinned tool, or failed to pull a registry image, is infrastructure and is rerun, under the guards of the apt rule | Paused: the queued tool-download item, a requirement of this step's CI wait, with no bash fix |
| 5d | A checks wait ends early at a job failed as the branch's own, only on a failure whose log was read | Kept: T745's early end in `team-ci-wait` |
| 5d | A checks wait on a pull request GitHub reports as conflicting with its base ends as a conflict, not as the PR's failed checks, when a required check was not reported and every reported check passed, and the checks wait's next step is the builder's merge-base step, with the wait logged as its own `ci` outcome, `conflict`, which ends it, never as a failure; a mergeable GitHub has not computed yet is read again, never taken as a conflict | Kept: T880's `conflict` outcome in `team-ci-wait` and `team-next --ci` |
| 5d | `teamd` alone follows the code checkout, and "a merge is due" is derived from the ledger's `merged` events, so no script follows the checkout it runs from | Kept: T729's behaviour in `team-merge`, whose lock protocol this replaces |
| 5d | A move of the code checkout to a commit that changes a build source puts that commit's binaries in place with it, when they build and no source has a local change, so a command hooked meanwhile meets no stale binary, and then ensures the services unless the machine is fenced | Kept: T789's `follow_code` |
| 5d | The reviewer App posts `agent-review` for each repository a committed, guarded list names beside the team's own, whose merges are then held to that check | Kept: T687's `bin/lib/review-app-repos` |
| 5d, 8 | A change that would leave a script the running sessions' hooks run gone or unable to run, with no shim in its place, is refused on its pull request and at its merge, and a merge that changed a session's hooks names the sessions to relaunch | Kept: T736's `bin/lib/hook-paths` and `team-merge` |
| 5d | A PR's proofs are checked at its merge: each proof under `docs/proofs/` that it adds, changes or renames has its shape, its covered paths at the head and a holding audit bound to its blob at the head, and a split or reversed audit holds the merge | Kept: T895's `proof_check` in `bin/lib/team.sh` |
| 5d | A PR merges by itself, on every project and path, once its gates pass: an approved plan unchanged since, every changed path inside that plan's scope, or confirmed by the review that stands for the head, and the PR from the task's branch, a passed review of the exact head, or of the head a clean catch-up of the base was made from, that counted no blocking, correctness, security or real-data finding, the required checks, the project's local checks and the reviewer App's, a holding audit of every proof the PR carries, and no stop of merges or hold of Daniel's | Kept: T1093 and T1184, tested by `tests/merge-authority.bats`, `tests/team-merge-default.bats` and `tests/team-merge.bats` |
| 5d | A guarded change, one whose review names a guarded area or that changes a path of the guarded list, merges only once a second, fresh reviewer's guard review has passed the same head too, or the head a clean catch-up of the base was made from | Kept: T1093 guard-review, [ADR 2026-12-29-a-guarded-change-needs-a-second-reviewer](adr/2026-12-29-a-guarded-change-needs-a-second-reviewer.md), tested by `tests/ledger.bats`, `tests/team-merge-default.bats` and `tests/merge-authority.bats` |
| 5d | A coordinator's plan approval is refused when its scope holds a path that Daniel's latest approval of the task does not cover | Kept: T1093, tested by `tests/team-log.bats` |
| 5d | On the team's own project a revert of a merge no word of Daniel's named, within 7 days of it, stops the project's merges until Daniel gives them back | Kept: T938, tested by `tests/team-merge-default.bats` |
| 5d | The gate is reached through the Vcs port, as a git remote and a status read, with no port of its own (T767 Q7) | Ported |
| 5d | No session holds a GitHub login: it reads through `github_get` (GET alone, a REST path under a registered repository, no GraphQL, the answer marked as outside text) and writes through `push`, `pr_open`, `pr_edit` and `review_post`, each held to the caller's own task and the content scan; a script still in bash reads through the same verb | New: T779 |
| 5d | `push` sends the task's own branch to the origin or to the gate, fast-forward only, and refuses on a fenced machine or while offline; `fetch` brings a branch or a pull request of the task's repository | New: T779 |
| 5d | `teamd` never runs git with a login in a repository a session can configure: it fetches the commit by its id into a repository of its own and works there, so no hook or config a session wrote runs with the login | New: T779 |
| 5d | `gate_run` starts the task's own gate run or answers its park, approving alone only the park kinds its brief lists | Ported: T779 |
| 5d | `merge`, `task_open`, `task_close`, `catch_up`, `checks`, `records_push` and `run_approved` are verbs of the coordinator and the engine, each reading the lease inside `teamd` | Ported: T779 |
| 5d | `opened` carries a workspace and a deliverable ([The machines](#the-machines)) | T764 ticket 04 |
| 5d | A small task with no approved ticket plan merges whole, its merged event logging no `phases_left`, and its builder's `pr` report reads no tickets, whatever spec and tickets the builder wrote, an approval after its launch that records that spec included | Kept: `team-merge` by `whole_by_its_pr` in `bin/lib/ledger.jq`, tested by `tests/team-merge.bats`; `teamd`'s `pr` report by `team_model::plan::whole_by_its_pr`, which `crates/team-model/tests/plan.rs` holds equal to the jq rule |
| 5d | A close is refused while a PR the task logged is not merged (a closed one that a later merged PR of its repository replaced aside), or a phase of its tickets, or one its latest `merged` left, is not built and merged, naming each; a task whose PR is its whole scope, or whose path delivers a report or an answer and that launched no builder, has no phase to check; a task said to be dropped closes all the same, with a reason that goes into `closed`'s note, after `unchecked:` when the check found only what it cannot tell, else after `dropped:`; this check asks GitHub only about a PR the ledger does not show as merged, and refuses when GitHub cannot tell or the tickets cannot be read | Kept: `team-close`'s `undelivered_problems` and `--drop`, tested by `tests/team-close.bats` |
| 5d | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/lib/github-api.sh`, `bin/team-heavy`, `bin/team-open` and `bin/lib/records-push`, tested by each script's bats file |
| 5d | A check a PR's body lists before the merge runs in a fresh detached worktree of the head that merges, under the heavy-run lock, once every other condition holds, and only when the review that stands for that head, the latest that is no guard review, listed it, always with a cleaned environment and a fresh home; a failure merges nothing | Kept: T955's pre-merge checks in `bin/team-merge` |
| 5d | A heavy or test run is admitted by the machine's available memory read at that moment, less the reserve, what the stacks, the gate and new sessions are promised and what the live runs may still grow by, within the level's budget, first come first served with a waiter that would fit an idle machine passed for at most two minutes; with `base_cores` set a run also waits while the team is held to its base, or while the allowance left, less what live runs still hold of it, is under the core-hours the run holds, its kind's learned figure or a default; under memory pressure runs go one at a time, and under critical pressure one stops itself | Kept: T968, changed: T1088 |
| 5d | A landing in the merge queue cancels the trial runs the queue replaced or dropped: a `merge_group` run of the base's queue, not ended, whose head no queue entry has and the base does not hold, once two looks at least 30 seconds apart found it so, the list of runs read before the queue; only a queue read whole says a head is in no entry; a landing that ends `dequeued` looks again before it ends; a cancel counts as sent only when GitHub accepted or refused it, not when it failed for a passing reason; a failed read or cancel changes nothing of the landing; a wait on a trial commit the queue gave up counts no failed roll-up whose unpassed shards were each cancelled with their run, as their annotations show | Kept: `bin/lib/replaced-runs.sh`, run by `team-land` and `team-ci-wait --cancel-replaced`, tested by `tests/team-land.bats` and `tests/team-ci-wait.bats` |
| 5d | A heavy or test run also waits while the live runs' expected cores and its own pass cores_overbook (2) times the cores the runs can get, in the same line as for memory, and one run may always go alone | Kept: T1080 |
| 5d | A test run of a whole test file is refused unless told why, by data with a row per runner | Kept: T1088 |
| 5d | A merge that changed a project's kept pictures sends their before and after to the task's thread after its post, and a failure there holds nothing | Kept: T1192's `team screens` and `team-merge`, tested by `tests/team-merge-screens.bats` |
| 5e | The coordinator's mechanical rules are the engine's checks, and the manual keeps judgment only | Paused: T662; its inventory of the coordinator's 36 rules is this step's input |
| 5e | A post is scanned for secrets, the owner's details and each project's real-data markers before it leaves, by patterns and values that are data `team-guard` reads | Kept: T682, the bash scanner, which the Rust posting commands of steps 3 and 4 run until then |
| 5e | The tier table's action classes have ids a playbook step cites | T764 ticket 04 |
| 5e | A wait on a task whose workers a stow or a boot has stopped, or a stow under way is stopping, which their relaunch would go past, is refused, and the refusal names Daniel's hold | Kept, in `bin/team-log`, tested by `tests/team-log.bats` |
| 5e | A park logged after the fact may begin before lines that move no task, never before the latest that does | Kept, in `bin/team-log`, tested by `tests/team-log.bats` |
| after 5c | A reviewer runs on another harness beside Claude Code, as the measurement this section names, built as a second Harness adapter once the launch is in the engine, never in the bash launchers | Paused: the queued OpenCode reviewer pilot, held for the launch |
| after 5c | The LSP plugins' trial: its arms are rows of the launch's config | Paused: the queued LSP plugins trial |
| 6 | A decision's hand-off carries `supersedes` and `lands_in`, and a check names a superseded decision cited as current or one whose `lands_in` resolves to nothing | Paused: T677's decision links and records check |
| 6 | A session can post only to #coordinator, #assistant or a thread under them, never a DM channel: the door refuses any other target, with no hook on the plugin | Paused: the queued chat-id guard item, a requirement of this step's door, with no bash fix |
| 6 | A grant request and a proposed step's draft are answered by the door's buttons, and the assistant's read session takes its production access as grants | T764 ticket 05 |
| 6 | The API carries Daniel's verified message as a kind of its own, and files to and from a session | New |
| 6 | The door renders what Daniel reads: the mention, Discord's markup and the time a message id holds are `door-discord`'s, and the core sends it typed jobs | New |
| 6 | A Discord id is a type of its own in the door, a `Snowflake`, and the door's job dispatch, id arithmetic and multipart framing are split apart, as Discord's specifics move into it (T767 Q34) | New |
| 6 | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/team-digest`'s zone source, tested by each script's bats file |
| 6 | The digest's week line says about when launches would stop, and how long before the reset, only when the quota reading forecasts it, and calls it a rough guess | Kept: T1219, in `bin/team-digest`, tested by `tests/team-digest.bats` |
| 7 | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/team-handoff` and `bin/team-timers`' outage and back posts, tested by each script's bats file |
| 7 | The resume's report lists, for each task and whatever its stow, Daniel's hold, the open asks and every other standing wait, and only a task with none is relaunched with no judgement | Kept, in `bin/team-resume`, tested by `tests/team-resume.bats` |
| 8 | Each session's writes are confined to its own roots by the kernel, on Linux | Kept: T586, this step's Linux half |
| 8 | The texts this step ports read Daniel's zone through `team_clock::zone`, with ` UTC` after a time on the fallback | Kept: T870, in `bin/lib/doctor.d/216-zone.sh`, tested by each script's bats file |
| 8 | The hook injection corpus is data that `team-guard`'s tests read ([Verification](#verification)) | Kept: T657 |
| 8 | A write-confined session's git read that makes objects keeps them in a fresh directory of its own tmp, never in the shared git directory | Kept: T745's `bin/lib/git-tmp-objects` |
| 8 | A refusal probe waits longer for a session that has more attempts to make | Kept: T750 |
| 8 | One command starts a headless turn under each role's rendered permissions but the worker's, running no hook of the checkout, and fails on any permission-rule warning Claude Code gives at start | Kept: T732's `team-load-check --startup` |
| 8a | A grant's secret reach is part of the launch's confinement, and render-config writes toolkits from their manifests | T764 ticket 06 |
| 8a | On Linux the gate's command guard and each of its deny rules go only after a drill shows the kernel refusing what it guarded | New: T1148 |

A proposal (H280):
A dependent task's planner starts once its prerequisite enters the merge queue, a condition named "prerequisite queued", instead of once the prerequisite merges.
An option to weigh with it is a stacked build on the prerequisite's reviewed head: the dependent is rebased after the prerequisite is ejected from the merge queue, its review diffs are taken against the prerequisite's head, and a gate lets it merge only after the prerequisite.

## After the core

The core is done when each row of the order of work has its `Done by` task closed, 8b the last, and its "Ends when" holds; what follows starts then, but for the room the core's steps build for toolkits and the reviewer pilot's adapter below, which start sooner.

Daniel's interface requirements, but for their verified message and file transfer, which step 6 builds, and the web door wait until after the core ([Ports and adapters](#ports-and-adapters)).

Toolkits and playbooks become domain objects, data in `team-model` (T764 design).
The core's steps build the room they need, as the requirement rows of [The order of work](#the-order-of-work) say, and the rest is built after the core.
A toolkit is a directory with a manifest of its roles, its `requires`, its machine needs and the grant its servers start under; `team check` refuses two toolkits shipping the same skill, agent or server name ([R:toolkits.one-owner]), and a launch resolves `requires` and checks again.
A toolkit's OS-specific parts go through the platform port.
A project's `toolkits` in the registry is its default set, which a launch takes without asking, and any other toolkit of agent-team is loaded on the coordinator's recorded approval (T764 Q1).
Access is a grant apart from toolkits, which never carry authority: a row of the grant table, given by Daniel's word, and made real by confinement at step 8a.
Every production grant is for one launch, on a message of Daniel's at most an hour old (T764 Q2).
A work session asks for a toolkit with `need-toolkit`, an attention item the coordinator answers alone, and for a grant with `need-grant`, a request Daniel answers.
When a planner or a builder asks for a production grant, Daniel's yes gives an ops session for its task, whose answer comes back to the asker as a file, so the asker never holds the access itself (T764 Q3).
A toolkit asked for mid-task is loaded by relaunching the session, since Claude Code loads none into a running one ([Harness](#harness)).
A playbook is two files, its data in `playbook.toml`, which the engine reads, and its SOP in `playbook.md`, which the session running it reads (T764 Q6).
Its run is a task on the `playbook` path, each step a checkpoint and each outside step an effect, gated auto, propose or Daniel's, with a step's gate no weaker than the tier table's minimum for what it touches, and a step needing a grant run as its own ops launch.
The run's session has a role of its own, `runner`, which stops at every gate, reports every step and writes no code (T764 Q4).
A run starts on a word, Daniel's or the coordinator's, or on a schedule; triggers on an event come later, once a playbook needs one (T764 Q5).
A playbook's data file, which holds its gates, grants and what each step touches, is a guarded path, so an edit of it is named to Daniel when it merges, and an edit of its prose is not (T764 Q7).
The first playbook is Conventioner's release, then a production backfill and a dependency update, and onboarding a project after; the retro stays its own path and the digest `teamd`'s code, and a lease move and worker recovery stay the coordinator's skills (T764 Q8).

A link inbox: Daniel shares a link into its own channel, and each link starts a research task, whose fetchers are a port (H180).
Its fetchers are built ahead of it ([Fetchers](#fetchers)); its channel and its tasks wait for the core.

The team is mixed: Claude Code and OpenCode run side by side for a long time, workers moving first and the coordinator and the assistant last, once the door carries conversation (H267 Q5).
It starts with the reviewer pilot once step 5c's launch is in the engine, before step 8a, so 8a is planned with two harnesses in view, since guard coverage differs per harness.

Testing skills with and without them, and searching session transcripts once they are redacted, come after the core (H259 after).

Other kinds of task come in order: team chores (releases, drills, backups), then read-only chores (research, digests, the link inbox), then chores that send things; a standby host would be one more lease holder, with no new seam (H259 other-tasks).

## Open

Each choice still open, with the step that needs it and who decides:

| Open | Step | Who decides |
| - | - | - |
| Whether a harness can run on the Claude subscription | after 5c | The reviewer pilot's result |
| Which of the 16 interface proposals Daniel keeps, a shortlist they give before step 6 is planned | 6 | Daniel |
| How the ledger is split by time, or read without a whole scan, at its growth of about 6 MB a month | after 4 | Daniel |
| Whether `confine.py` holds a whole gate agent's writes, or the gate's launcher is built with step 5c instead | before 5c | The first stage's trial |
| Which environment variables the gate's launcher passes on, and which part of that comes in the first stage | before 5c | The launcher's task |
| What the gate's launcher does with an agent or a version probe started where no run is, beyond giving it no run's place to write | before 5c | The launcher's task |
| How the gate's fork tells a refusal of `gate-launch-command` from a failure of the command itself | before 5c | The launcher's task |
| Which launcher a Mac's gate runs, if any, before step 5c and between steps 5c and 8 | before 5c | The launcher's task |
| Whether the gate's own Claude login lasts, or a token of one year takes its place | before 5c | The trial over weeks |
| Whether a gate run works with the named read list, or with the wider one that is its fallback | 5c | Whole gate runs under it |
| How and when the command guard and the deny rules are retired, for the gate and the team's sessions together | 8a | Daniel, on step 8a's design |

## The port map

Each `team-<name>` command becomes `team <name>` of `team-cli` unless its row says otherwise, a client of the command of [the API](#the-api-and-its-doors) that does the work in the crate named.
A row was planned for `bin/lib/harness.sh` and the file was never built: the Harness port's operations took its place at step 3 (H272 QA).

The columns:

- **Crate**: the crate of [Crates and their rules](#crates-and-their-rules) the row lands in; `stays` for what is not ported, `retires` for what is deleted with nothing in its place; in a row whose note says that macOS keeps the file, `retires` means that Linux stops using it.
- **Seam**: the port a row reaches (`platform`, `vcs`, `harness`, `clock`, `stacks`, `provider`, `fetch`), `api` for a row that is a command or a view of the API or belongs to a door, `none` for the model or the engine alone.
- **Step**: the step of [The order of work](#the-order-of-work) that replaces the bash and deletes it, or, for a file that macOS keeps, ends its use on Linux; `2 to 5b` for a file replaced a part at a time; `after` for after the core; `after 5c` for a file the second Harness adapter takes once 5c is built; `-` for a row that stays.
- A machine typed in `team-model` at step 2 keeps its jq until the step in its row.

A row added for a path or a kind the tables lack follows the first line of this section for a command, and these rules:

- A guard is `team-guard`, seam `harness`, step 8; what reads a shell command to decide its verdict is `retires` instead ([What the kernel cannot hold](#what-the-kernel-cannot-hold)).
- A Claude Code hook that is not a guard is `harness-claude-code`, seam `harness`, at the step of what it shows or holds.
- A script that runs `git` or `gh` reaches `vcs`; one that runs `claude` reaches `harness`; one that runs `docker` reaches `stacks`; one that posts to or reads Discord is `door-discord`, seam `api`.

### Commands

<!-- data: port-map-commands -->

| Script | Crate | Seam | Step | Note |
| - | - | - | - | - |
| `bin/claude-assistant` | `team-core` | `harness` | 6 | Starts the assistant's session, a launch of the conversation kind |
| `bin/claude-assistant-read` | `team-core` | `harness` | 6 | Starts and ends the assistant's read session, one production question each |
| `bin/claude-coordinator` | `team-core` | `harness` | 5c | Starts the coordinator's session, a launch of the judgment kind, and stops it on purpose (`--stop`), writing the stop marker Daniel's next start removes |
| `bin/team` | `team-cli` | `api` | 8 | Runs the `team` binary for bash and for the hooks that run `team guard`; goes with the bash |
| `bin/team-assistant` | `team-core` | `api` | 6 | Hand-offs, items between the assistant and the coordinator; a decision's or research hand-off's consults are checked by `consult_check` |
| `bin/team-bootstrap` | `team-cli` | `platform` | 8 | A fresh machine |
| `bin/team-brief` | `team-core` | `vcs` | 5c | Briefs from `templates/` |
| `bin/team-capacity` | `team-core` | `platform` | 5c | The admission rule of a launch and of a run; the limits are Platform's; its private `--tasks` serves `bin/team-sweep` alone and is not ported |
| `bin/team-catch-up` | `team-core` | `vcs` | 5d | |
| `bin/team-checkpoint` | `team-core` | `vcs` | 5d | Pushes the records, then anchors the lease at the pushed commit through `team lease anchor`; reads the origin's `wip` refs once a run, and `--cpu` prints a run's CPU by its parts. Step 5d must keep that a repository in a build or Playwright folder is left out of a task's archive. A project's registry entry and the secret targets are asked for again only when their file has changed or the last read of it failed, which step 5d need not keep as they are |
| `bin/team-checks` | `team-core` | `vcs`, `platform` | 5d | A shared clone at the head, under the heavy-run lock |
| `bin/team-ci-run` | `team-core` | `vcs` | 5d | |
| `bin/team-ci-wait` | `team-core` | `vcs` | 5d | |
| `bin/team-clean-messages` | `team-core` | `vcs` | 5d | |
| `bin/team-close` | `team-core` | `vcs`, `harness`, `stacks`, `platform` | 5d | |
| `bin/team-config` | `team-cli` | `harness`, `platform` | 8 | The machine's harness config, through the adapter's render-config |
| `bin/team-current` | `team-core` | `none` | 4, 5b | Its asks and owes are requests from step 4; its `next` and `watch` retire with step 5b's attention items; `check` starts one `sha256sum` for all its items' ids and no `date` for their dates, finds the first of each item's lines in one pass, and reads only the closings and merges (`ledger_read ends`), of which step 5b has nothing to keep |
| `bin/team-digest` | `teamd` | `clock`, `api` | 6 | The posted digest: a timer of the clock port fires once per slot of `assistant/digest.json`'s schedule; its sections are read model queries a door renders |
| `bin/team-doctor` | `team-cli` | `platform`, `vcs` | 8 | Its checks become probes `teamd` runs |
| `bin/team-drill` | `team-core` | `none` | 5b | A drill's run becomes a ledger event |
| `bin/team-handoff` | `team-core` | `platform`, `vcs` | 7 | The lease handoff, whose release goes through `team lease`; Rust at step 7's phase 3, after 2026-12-18 |
| `bin/team-heavy` | `team-platform` | `platform` | 5d | The heavy-run lock, the run table and a run's scope: the trait here, each OS's body in its own crate |
| `bin/team-janitor` | `team-core` | `stacks`, `platform` | 5c | Docker, `/tmp`, the home directory's caches and the worktrees' Rust build output; each dry run of `tmp` and `disk` ends on a line of counts and CPU seconds, which step 5c keeps while [the proof](proofs/costliest-scripts.md) cites it |
| `bin/team-land` | `team-core` | `vcs` | 5d | The merge queue |
| `bin/team-level` | `team-core` | `platform` | 5c | The resource level, a declared metric |
| `bin/team-load-check` | `team-cli` | `harness`, `platform`, `vcs` | 8 | Probes what a worker reaches |
| `bin/team-log` | `team-core` | `api` | 3 to 5e | The append goes through `teamd` from step 3, and a worker's reports are `teamd`'s (`--from-message` deleted); Daniel's words through `teamd`'s verifier from step 4 (`team word log`), the rest by step 5e; `--check` and `--check-lifecycle` read `teamd`'s reports from step 2 |
| `bin/team-merge` | `team-core` | `vcs`, `api` | 5d | It reads Daniel's words through `team word read`, step 4's verifier |
| `bin/team-next` | `team-core` | `api`, `vcs` | 5c to 5e | Lifecycle actions |
| `bin/team-op-approve` | `stays` | `none` | - | Reads from 1Password what Daniel approves, in their own account on a headless host, from a copy with no checkout beside it |
| `bin/team-open` | `team-core` | `vcs`, `api` | 5d | |
| `bin/team-ops-end` | `team-core` | `harness` | 5c | Ends an ops session and purges its records |
| `bin/team-pool-move` | `team-cli` | `vcs` | 8 | Moves a project's worktree pool with its origin |
| `bin/team-proc` | `team-platform` | `platform` | 5c | A process's counters, for sessions denied `/proc` |
| `bin/team-quota` | `team-core` | `provider` | 5c | |
| `bin/team-records-rewrite` | `team-cli` | `vcs` | 8 | A one-off cutover; may retire instead |
| `bin/team-repo-create` | `team-core` | `vcs`, `api` | 5d | A new project's repository, its set-up commit, its rulesets and its empty real-data markers; it reads Daniel's word through `team word read`, step 4's verifier, as `team-merge` does |
| `bin/team-resume` | `team-core` | `platform`, `vcs` | 7 | The lease, taken through `team lease`; Rust at step 7's phase 3, after 2026-12-18 |
| `bin/team-retro` | `team-core` | `none` | 5b | |
| `bin/team-review-check` | `team-core` | `vcs` | 5d | The reviewer App's check |
| `bin/team-review-comment` | `team-cli` | `vcs` | 5d | A reviewer's report |
| `bin/team-review-status` | `team-cli` | `vcs` | 5d | A reviewer's report |
| `bin/team-run-approved` | `team-core` | `platform`, `api` | 5d | Bound to the approved bytes, with a single-use `Attestation`; the bash already has `team word approves` judge Daniel's answer, by `team-core`'s approval rule |
| `bin/team-secrets` | `team-platform` | `platform` | 8 | `SecretStore` and the 1Password provider |
| `bin/team-snapshot` | `team-core` | `api` | 5b | A read model view; no verb returns a task's state today, and `status` is `teamd`'s own health alone; one program parses the ledger once for every part but the queue's and the inbox's, the held merge locks are found by one look, and each base's rules are asked of GitHub once a run |
| `bin/team-stack` | `team-core` | `stacks`, `vcs` | 5c | |
| `bin/team-state` | `team-core` | `api` | 5b | A read model view |
| `bin/team-stow` | `team-core` | `harness`, `vcs` | 5c | |
| `bin/team-stowed` | `team-core` | `harness` | 5c | Releases a held compaction |
| `bin/team-sweep` | `team-core` | `harness` | 3, 5b | Splits in two: a session's observed activity, whose machine and list are built at step 3 while the sweep still reads them in bash until its rules move, and the rules that open attention items (step 5b); the bash sweep parses the ledger once a look, gives `team-capacity plan` its tasks by file, and both its jq programs read each input that grows with the records (the ledger's answer, queue, sessions, plan, current items, hand-offs) from a file, never as a process argument, which Linux refuses at 128 KB, and the port keeps no such limit; it folds each open task once a run, and one with a refusal or a walk message once more, over the lines `ledger_read sweep` keeps, which step 5b has by its stored fold and need not keep |
| `bin/team-thread` | `door-discord` | `api` | 4, 6 | Open and archive through the door from step 4; its reading of a conversation at step 6; `archive` reads the ledger by `ledger_read threads`, which goes with that function |
| `bin/team-tickets` | `team-cli` | `none` | 5b | The planner's ticket and spec rules; until then `team-core`'s builder report runs it as a child; its private `--events` serves `bin/lib/inbox-rules` alone and is not ported |
| `bin/team-time` | `team-core` | `api` | 5b | A read model view |
| `bin/team-timers` | `teamd` | `platform`, `clock` | 3 to 7 | The heartbeat's schedule is `teamd`'s from step 3 on Linux and from step 7 on macOS, where `teamd`'s LaunchAgent runs `team-timers run`; its steps go at the step of the script each runs: the fence, probe, offline, back and lease steps at 7, the digest at 6, `team queue tidy` and `team-thread archive` at 4 (its reading of a conversation at 6), where the inbox's and `team-uptime`'s are already `teamd`'s own, the `team-current` and health alert steps at 5b, with the `services` step, the checkpoint and GitHub steps at 5d, and the quota, `team-capacity`, `team-level`, `team-stack`, `team-janitor` and `lib/nightly-suite` steps at 5c, with the `finished` step (the stop of each finished session) and the `pack` step (`git gc` of the team home), which run no script of their own, at 5c with the launch and the janitor; the `ledger` step (the ledger scan), which runs no script of its own, and the `coordinator` step, whose live-session look runs none and whose findings run `team-sweep --json` (that half has `team-sweep`'s steps) and `team-quota status --json`, are not placed yet; on a headless host the `coordinator` step also starts `team-resume` or `claude-coordinator` when no coordinator is live, and that start moves with the harness's launch at step 5c |
| `bin/team-tokens` | `team-cli` | `harness` | 5c | Reads each session's transcript into the usage record; the export reads a transcript again only when it can change a day file |
| `bin/team-topic` | `team-core` | `harness`, `api` | 6 | `topic_open`, with Daniel's `Attestation` from their request in the door, at most two topics open at once (a core rule); a topic session is a launch of the conversation kind, and its close files the topic's report |
| `bin/team-ui` | `team-cli` | `api` | 6 | |
| `bin/team-worker` | `team-core` | `harness`, `platform`, `vcs` | 5c | The launch: a session adopted into its task's slice, its shell in its confinement |

<!-- /data: port-map-commands -->

### Hooks

<!-- data: port-map-hooks -->

| Script | Crate | Seam | Step | Note |
| - | - | - | - | - |
| `bin/hooks/assistant-digest` | `harness-claude-code` | `harness` | 6 | inject-context, a read model view |
| `bin/hooks/assistant-discord-guard` | `retires` | `harness` | 6 | Step 6 retires the channel plugin, so a session has no door tool to guard; a session's post is a typed command, and the door's channel allow-list is its own config (`bin/lib/discord-channels`) |
| `bin/hooks/assistant-stop` | `retires` | `harness` | 6 | The assistant wakes on its items instead |
| `bin/hooks/axi-banner` | `harness-claude-code` | `harness` | 5c | inject-context |
| `bin/hooks/codegraph-sync` | `retires` | `harness` | 5c | An exit 0 shim for the sessions launched before T1012's first phase; its second phase removes it |
| `bin/hooks/command-guard` | `retires` | `harness` | 8 | On Linux, as [What the kernel cannot hold](#what-the-kernel-cannot-hold) says; macOS keeps it until its confinement is decided |
| `bin/hooks/compact-hold` | `harness-claude-code` | `harness` | 5c | The compaction operation |
| `bin/hooks/denial-log` | `harness-claude-code` | `harness` | 5c | Reports each denial, which `teamd` logs as `denied` |
| `bin/hooks/git/pre-commit` | `team-guard` | `vcs` | 8 | |
| `bin/hooks/git/pre-merge-commit` | `team-guard` | `vcs` | 8 | |
| `bin/hooks/git/pre-push` | `team-guard` | `vcs` | 8 | |
| `bin/hooks/ledger-relay` | `teamd` | `api` | 6 | Live today: it takes a write-confined session's spooled `walk-message` into `teamd`'s one append path, and the API's socket replaces it for a session once it reaches the socket |
| `bin/hooks/ops-log` | `retires` | `harness` | 5c | A toolkit's server is to record its own production call through `teamd`, with `ops_record`, before it runs ([What the kernel cannot hold](#what-the-kernel-cannot-hold)) |
| `bin/hooks/records-git/pre-commit` | `team-guard` | `vcs` | 8 | |
| `bin/hooks/reply-scan` | `retires` | `harness` | 6 | Step 6 retires the channel plugin; the content scan is `teamd`'s check on its post verbs, run before the door's job is queued, since a door depends on `team-api` only and cannot link `team-guard` |
| `bin/hooks/scratch-only-edits` | `team-guard` | `harness` | 8 | Its file-tool half stays as `team-guard`'s check of a file tool's structured path; its Bash half goes to confinement and retires on Linux, and macOS keeps it until its confinement is decided |
| `bin/hooks/session-digest` | `harness-claude-code` | `harness` | 5c | inject-context, a read model view |
| `bin/hooks/session-records-guard` | `team-guard` | `harness` | 8 | Its file-tool half stays as `team-guard`'s check of a file tool's structured path; its Bash half retires on Linux, and macOS keeps it until its confinement is decided |
| `bin/hooks/stop-sweep` | `retires` | `harness` | 5e | A judgment session wakes on an attention item instead |

<!-- /data: port-map-hooks -->

### The library

<!-- data: port-map-library -->

| Path | Crate | Seam | Step | Note |
| - | - | - | - | - |
| `bin/lib/advisory-checks` | `team-model` | `vcs` | 5d | Config: the checks no merge waits on |
| `bin/lib/allowance.awk` | `team-platform-linux` | `platform` | 5c | The CPU allowance's counters, one file each |
| `bin/lib/architecture` | `team-core` | `vcs` | 5b | The architecture review's status, digest and render |
| `bin/lib/architecture.jq` | `team-model` | `none` | 5b | The architecture review's due rule and numbers |
| `bin/lib/branch-names.jq` | `team-core` | `none` | 5d | `team-open`'s and `team queue list`'s branch name checks |
| `bin/lib/broker_rules.py` | `retires` | `harness` | 8 | On Linux, where the confinement is to refuse a broker's socket; macOS keeps it until its confinement is decided |
| `bin/lib/capacity.jq` | `team-core` | `platform` | 5c | The admission rule and its readings |
| `bin/lib/channel-access.sh` | `door-discord` | `api` | 4 | |
| `bin/lib/chrome.sh` | `team-platform` | `platform` | 8 | The trait here, each OS's path in its own crate |
| `bin/lib/code` | `team-guard` | `none` | 8 | Config: the code paths |
| `bin/lib/code-follow.sh` | `team-core` | `vcs`, `platform` | 5d, 7 | The code checkout's follow, with `team-merge`, `team-open` and `team-resume`: its lock, the fast-forward, the build, the service ensure and the once-only moves into `teamd`; and the compile of the guards' Python modules, which goes with the guards at step 8 |
| `bin/lib/command_rules.py` | `retires` | `harness` | 8 | On Linux; macOS keeps it until its confinement is decided. Its `gate-delete` row passes plain push forms alone against a delete by refspec on the gate's remote, which no deny rule can spell; among what it does not see: a split `git -C` value, a push git's `-c` config names, a remote `xargs -I` substitutes |
| `bin/lib/command_text.py` | `retires` | `none` | 8 | On Linux; macOS keeps it until its confinement is decided |
| `bin/lib/compact-hold.sh` | `harness-claude-code` | `harness` | 5c | |
| `bin/lib/confine-roots` | `team-platform-linux` | `platform` | 5c | Config: the shared roots |
| `bin/lib/confine-session` | `harness-claude-code` | `harness`, `platform` | 5c | How the adapter puts a session's shell in its confinement |
| `bin/lib/confine-shell` | `harness-claude-code` | `harness`, `platform` | 5c | |
| `bin/lib/confine-writes` | `team-model`, `team-platform-linux` | `platform` | 5c | Config: each role's write set |
| `bin/lib/confine.py` | `team-platform-linux`; its macOS (Seatbelt) half the macOS adapter, at step 8 | `platform` | 5c | Landlock on Linux: removes, and writes for a write set; on macOS the same write sets as a Seatbelt profile, behind each Mac's own switch; on Linux the gate's first launcher is to run on it until step 5c |
| `bin/lib/content-patterns.json` | `team-guard` | `none` | 5e | Config: the secret patterns, in a dialect grep and Rust's `regex` share |
| `bin/lib/content-scan` | `team-guard` | `none` | 5e | The outbound content check the posting commands run |
| `bin/lib/content-scan.sh` | `team-guard` | `none` | 5e | Its checks, which the reply hook shares |
| `bin/lib/context-mark` | `team-model` | `harness` | 5c | Config: the context mark, at or past which the fix round goes to a fresh builder |
| `bin/lib/context-mark.sh` | `team-model` | `harness` | 5c | Config: the builders' auto-compaction window, and the mark's reader, which retires |
| `bin/lib/data-check` | `team-guard` | `none` | 8 | |
| `bin/lib/delete_rules.py` | `retires` | `harness` | 8 | On Linux, where the write set is to hold a delete; macOS keeps it until its confinement is decided |
| `bin/lib/discord-channels` | `door-discord` | `api` | 6 | Config: the door's channels, which `team.sh` reads too until step 6 |
| `bin/lib/disk.sh` | `team-core` | `platform` | 5c | The home directory's caches and the worktrees' Rust build output, as capped stores; the job directories are listed by two `find`s a run, however many there are, and only a done or failed session's last change is asked. Its dry run's last line, which step 5c keeps while [the proof](proofs/costliest-scripts.md) cites it, counts both |
| `bin/lib/doctor.d/` | `team-cli` | `platform`, `vcs` | 8 | One check per file, each a probe |
| `bin/lib/drills.jq` | `team-model` | `none` | 5b | |
| `bin/lib/drills.json` | `team-model` | `none` | 5b | Config: the drill registry |
| `bin/lib/error-view.sh` | `team-cli` | `api` | 5b | |
| `bin/lib/fence_rules.py` | `retires` | `none` | 8 | On Linux, where each of `teamd`'s verbs is to read the lease itself; macOS keeps it until its confinement is decided. The command classes `team guard fence` reads ([ADR 0022](adr/0022-only-a-guards-shell-reading-waits-for-step-8.md), which superseded ADR 0017) |
| `bin/lib/gate-claude-settings.json` | `stays` | `none` | - | Config: the gate's Claude settings; on Linux its deny rules on commands and paths and its guard hook are to go at step 8a, and its denied whole tools stay |
| `bin/lib/gate-config.awk` | `team-cli` | `none` | 8 | It reads and sets OpenCode's entry of `agent_path_override`, the setting that is to name the gate's launcher |
| `bin/lib/gate-models.json` | `stays` | `none` | - | Config: the agent and models the gate runs on |
| `bin/lib/gate-rules.md` | `stays` | `none` | - | Text: the rules the gate's agents read, on Linux to be cut at step 8a to what the limits cannot hold |
| `bin/lib/git-tmp-objects` | `team-cli` | `vcs` | 8 | A write-confined session's git read that makes objects, its new objects in a temporary object directory |
| `bin/lib/github-api.sh` | `vcs-github` | `vcs` | 5d | |
| `bin/lib/github-login.sh` | `vcs-github` | `vcs` | 5d | |
| `bin/lib/guard.sh` | `team-guard` | `harness` | 8 | The guard hooks' checks report and exit trap |
| `bin/lib/guarded` | `team-model` | `none` | 5d | Config: the guarded paths |
| `bin/lib/health.jq` | `team-model` | `none` | 5b | Health problems, their own machine |
| `bin/lib/hook-paths` | `team-guard` | `vcs` | 8 | Holds a merge to leaving each script that running sessions' hooks run, or a shim in its place, and names the settings whose hooks a move changed |
| `bin/lib/inbox-rules` | `team-model` | `none` | 5b | The inbox's derived items, the jq oracle's reading until step 5b ports the fold; it reads the ledger once and hands `team-tickets` each task's events; it folds each open task once a run, which step 5b has by its stored fold and need not keep |
| `bin/lib/kill_rules.py` | `retires` | `harness` | 8 | On Linux, where the kernel is to hold a signal; macOS keeps it until its confinement is decided |
| `bin/lib/launch.sh` | `harness-claude-code` | `harness` | 5c | |
| `bin/lib/ledger-contract.json` | `team-model` | `none` | 2 | Generated from team-model's contract table (`teamd generate contract`), held by a drift test |
| `bin/lib/ledger-lines.awk` | `team-model` | `none` | 5b | Picks the ledger's lines `ledger_read` reads in its modes `open`, `sweep` and `worded`; deleted with the last jq reader |
| `bin/lib/ledger-push` | `team-core` | `vcs` | 5d | `ledger_push` for the `team` commands, until the records' push moves into the engine |
| `bin/lib/ledger-read.sh` | `team-model` | `none` | 5b | `ledger_jq`, which loads the part of `ledger.jq` a program uses, and `ledger_read`, which reads the lines that hold its answer, by a mode for each kind of question (`launches`, `sweep`, `ends` and `threads` among them); deleted with the last jq reader |
| `bin/lib/ledger-relay.sh` | `teamd` | `api` | 6 | Live today: `ledger_relay_spool` spools a confined session's event for the hook; deleted with it |
| `bin/lib/ledger-slice.awk` | `team-model` | `none` | 5b | Picks the definitions `ledger_jq` loads; deleted with the last jq reader |
| `bin/lib/ledger.jq` | `team-model` | `none` | 2 to 5b | Step 2 deleted its contract checks; the lifecycle fold stays the readers' fold and, with its problems and `check_lifecycle`, `teamd`'s oracle until step 5b |
| `bin/lib/lifecycle.json` | `team-model` | `none` | 2 | Generated from team-model's lifecycle table, its paths included (`teamd generate lifecycle`), held by a drift test |
| `bin/lib/nightly-suite` | `teamd` | `platform`, `clock` | 5c | The MacBook's nightly bats run and its item |
| `bin/lib/op-ask` | `stays` | `none` | - | Asks `team-op-approve`, for the toolkits' servers, which stay in JavaScript, and for `team-secrets` |
| `bin/lib/opencode-gate` | `stays` | `none` | - | The gate's opencode wrapper, which the gate's launcher is to start |
| `bin/lib/opencode-guard/` | `harness-opencode` | `harness` | after 5c | A first, partial adapter of the guard input contract (an OpenCode 2 shell call's `tool_name`, `tool_input` and `cwd`), today the gate's alone, and the list of the tools a gate agent may call (`tools.js`), every other name refused |
| `bin/lib/opencode-probe.mjs` | `harness-opencode` | `harness` | after 5c | The doctor's proof, through the gate's OpenCode 2 on a fake model, that `opencode-guard/` still refuses a denied shell call, and that its tool list has a row for each tool that OpenCode offers the model |
| `bin/lib/outbound.py` | `retires` | `harness` | 8 | On Linux, where what a session sends out is a known gap; macOS keeps it until its confinement is decided |
| `bin/lib/own-user` | `team-cli` | `platform` | 8 | The rule of the team account, a probe |
| `bin/lib/platform.sh` | `retires` | `platform` | 8 | Rust needs no GNU tools on macOS |
| `bin/lib/post-checks` | `team-guard` | `none` | 8 | A worker's post's place and address rules, which `teamd` runs until `team-guard` takes them |
| `bin/lib/prices.json` | `team-model` | `provider` | 5c | Config: model prices |
| `bin/lib/probe.json` | `team-cli` | `harness` | 8 | Config: the refusal probe |
| `bin/lib/quota.sh` | `team-core` | `provider` | 5c | |
| `bin/lib/reading.sh` | `team-platform` | `platform` | 5c | The trait here, each OS's body (`/proc` on Linux) in its own crate; the reading asks which worktrees are held by `ledger_read open`, which goes with that function |
| `bin/lib/records` | `team-guard` | `none` | 8 | Config: the records paths |
| `bin/lib/records-push` | `team-core` | `vcs` | 5d | `records_push` for `team zone set`, until the records' push moves into the engine |
| `bin/lib/records-rewrite/` | `team-cli` | `vcs` | 8 | With `team-records-rewrite` |
| `bin/lib/replaced-runs.sh` | `team-core` | `vcs` | 5d | The merge queue's replaced trial runs |
| `bin/lib/repo-moves.json` | `team-model` | `none` | 2 | Config, embedded in team-model at build |
| `bin/lib/review-app` | `vcs-github` | `vcs` | 5a | Config: the reviewer App, which `vcs-github` reads for the capabilities report, the bash reader staying until 5d |
| `bin/lib/review-app-repos` | `vcs-github` | `vcs` | 5a | Config: the repositories beside the team's own whose agent-review the reviewer App posts, which `vcs-github` reads for the capabilities report, the bash reader staying until 5d |
| `bin/lib/review_facts.py` | `team-core` | `vcs` | 5c | |
| `bin/lib/role-settings.jq` | `harness-claude-code` | `harness` | 5c | The launch's settings rendering, which the load check's start-up form takes too |
| `bin/lib/rootless-docker` | `team-cli` | `platform` | 8 | The team account's own Docker on Linux |
| `bin/lib/runs.sh` | `team-platform` | `platform` | 5d | The run table: an entry per heavy or test run, live while its lock is held |
| `bin/lib/sccache-server.sh` | `retires` | `platform` | 8 | The compile server's user unit, which `tests/run rust` and bash's `teamd` build start first when they go through sccache, and a Rust session at its start; a build `teamd` runs itself is to start it the same way |
| `bin/lib/session-purge.sh` | `harness-claude-code` | `harness` | 5c | The records operation |
| `bin/lib/session_records.py` | `harness-claude-code` | `harness` | 8 | The table is the adapter's records operation; the rule on it is `team-guard`'s, for a file tool's path; its reading of a shell command retires on Linux, and macOS keeps it until its confinement is decided |
| `bin/lib/shell-files.sh` | `team-guard` | `vcs` | 8 | The rule of which files are shell files, which the pre-commit hook's port keeps; `tests/run` and `tests/helpers/shell_source.py` read it from bash |
| `bin/lib/stack.jq` | `team-core` | `stacks` | 5c | |
| `bin/lib/stall-limits.json` | `team-model` | `none` | 5b | Config: the stall limits, in seconds, that the session rules of `team-sweep` read |
| `bin/lib/stow.sh` | `team-core` | `harness`, `vcs` | 5c | |
| `bin/lib/team.sh` | every crate | all | 2 to 8 | The shared library, split by what each function does; held merge locks are found by one look at the processes, however many lock files there are, which step 5d keeps |
| `bin/lib/teamd.sh` | `retires` | `platform` | 8 | Builds `teamd` for bash, a follow's build of the commit to come included, with the profile the test helpers name for their own runs, and keeps the store linked worktrees take a build from; goes with the bash |
| `bin/lib/temp-files.sh` | `retires` | `platform` | 8 | Its temporary files need no successor; `session_tmp_dir`, the name of a task's session tmp, and `session_cache_dir`, the name of the folder of its sessions' tool caches, are ported with their callers, `bin/lib/confine-session` the first, at 5c, and `session_tool_env`, the settings' env that keeps the tools' caches there, with the launchers that call it |
| `bin/lib/test-names.jq` | `team-platform` | `none` | 5d | Whether a test command runs a whole test file or more, by the data of `test-names.json`, for `team-heavy test` |
| `bin/lib/test-names.json` | `team-platform` | `none` | 5d | Config: a row per test runner of how its command names tests |
| `bin/lib/test-router` | `harness-claude-code` | `harness`, `platform` | 5c | Sends a call that starts with one of its project's test commands through `team-heavy test` |
| `bin/lib/threads.sh` | `door-discord` | `api` | 4, 6 | Archives through the door from step 4; what stays, the quiet-a-day rule and the reads `team-thread wait` and `history` use, goes with the conversation reading at step 6 |
| `bin/lib/ticket_graph.py` | `team-cli` | `none` | 5b | |
| `bin/lib/time.jq` | `team-model` | `none` | 5b | |
| `bin/lib/tmp-leftovers` | `team-core` | `platform` | 5c | Config |
| `bin/lib/tmp.sh` | `team-core` | `platform` | 5c | Its dry run's last line, the names looked at and the CPU seconds by part, which step 5c keeps while [the proof](proofs/costliest-scripts.md) cites the dry runs |
| `bin/lib/tool-dirs` | `team-cli` | `platform` | 8 | Config: the tool directories, written from the lock |
| `bin/lib/tools.jq` | `team-cli` | `platform` | 8 | |
| `bin/lib/tools.lock` | `team-cli` | `platform` | 8 | Config: the pinned tools |
| `bin/lib/treehouse_state.py` | `team-cli` | `vcs` | 8 | With `team-pool-move` |
| `bin/lib/upcast.jq` | `team-model` | `none` | 5e | Generated from team-model's rename table (`teamd generate upcast-jq`), held by a drift test; goes when the last jq reader does |
| `bin/lib/vendor/` | `stays` | `none` | - | Vendored: git filter-repo |
| `bin/lib/worker-login` | `vcs-github` | `vcs` | 3 | Config: the worker login, absent while it is off |
| `bin/lib/workers.jq` | `team-model` | `none` | 5b | |
| `bin/lib/working-set.awk` | `team-platform-linux` | `platform` | 5c | |

<!-- /data: port-map-library -->

### Ledger event kinds

Every kind is a variant of `team-model`'s event enum; the column says what writes it in the core.

<!-- data: port-map-kinds -->

| Kind | Writers the contract allows | Written in the core by | Seam |
| - | - | - | - |
| `answered` | `team-log`, `teamd` | `answer_ask` | `api` |
| `architecture-schedule` | `teamd` | `team-core`, on Daniel's word | `api` |
| `asked` | `team-log`, `teamd` | a request's opening (step 4) | `api` |
| `attachment-posted` | `teamd` | a door through the API | `api` |
| `attachment-retracted` | `teamd` | a door through the API | `api` |
| `blocked` | `team-log`, `teamd` | a worker's report (step 3) | `none` |
| `branch-renamed` | `team-log`, `teamd` | `team-core` | `vcs` |
| `caught-up` | `team-catch-up` | `team-core` | `vcs` |
| `ci` | `team-log` | `team-core` | `vcs` |
| `ci-rerun` | `team-log` | `team-core` | `vcs` |
| `closed` | `team-close` | `team-core` | `none` |
| `consult-cited` | `teamd` | `ask` and `consult_check` | `api` |
| `consulted` | `teamd` | `consult_record` | `harness` |
| `conversation` | `teamd` | a door through the API | `api` |
| `denied` | `team-log`, `denial-log`, `content-scan`, `reply-scan`, `teamd` | `team-core`, from the harness adapter's report of a denial or the content scan's refusal of a post | `harness` |
| `dequeued` | `team-merge` | `team-core` | `vcs` |
| `done` | `team-log`, `teamd` | a worker's report (step 3) | `none` |
| `effect-claimed` | `teamd` | `teamd` | `none` |
| `effect-settled` | `teamd` | `teamd` | `none` |
| `failed` | `team-log`, `teamd` | a worker's report (step 3) | `none` |
| `finding-expired` | `teamd` | an unmet triage's expiry (step 4) | `none` |
| `finding-recorded` | `teamd` | `team findings record` (step 4) | `none` |
| `finding-triaged` | `teamd` | `team findings triage` (step 4) | `none` |
| `gate-lane-cleared` | `team-clean-messages` | `team-core` | `vcs` |
| `gate-run` | `team-log`, `teamd` | `team-core` | `none` |
| `handoff` | `team-assistant` | a hand-off item's opening (step 6) | `api` |
| `held` | `team-log` | `team-core`, on Daniel's word | `api` |
| `history-rewritten` | `team-clean-messages` | `team-core` | `vcs` |
| `inbox-posted` | `teamd` | a door through the API | `api` |
| `injection` | `team-log`, `teamd` | a worker's report (step 3) | `none` |
| `interview-conversation` | `teamd` | a door through the API | `api` |
| `item-closed` | `teamd` | an item's closed transition (step 4 for requests and notices, T870 for to-dos, 5b for attention items, 6 for hand-offs) | `api` |
| `item-expired` | `teamd` | an item's expired transition (step 4 for requests and notices, 5b for attention items, 6 for hand-offs) | `api` |
| `item-numbered` | `teamd` | `teamd` | `api` |
| `item-opened` | `teamd` | an item's opened transition (step 4 for requests and notices, T870 for to-dos, 5b for attention items, 6 for hand-offs) | `api` |
| `item-reminded` | `teamd` | an item's reminded transition (step 4 for requests and notices, T870 for to-dos, 5b for attention items, 6 for hand-offs) | `api` |
| `item-surfaced` | `teamd` | an item's surfaced transition (step 4 for requests and notices, T870 for to-dos, 5b for attention items, 6 for hand-offs) | `api` |
| `launch` | `team-worker` | `team-core` (the session machine) | `harness` |
| `ledger-accepted` | `teamd` | `team-core`'s lease module, on Daniel's typed word | `vcs` |
| `merge-breaker-tripped` | `team-merge` | `team-core` | `vcs` |
| `merge-default-restored` | `teamd` | `team-core`, on Daniel's word | `api` |
| `merge-default-withdrawn` | `team-log` | `withdraw_approval` | `api` |
| The seven retired merge-word kinds, which `sops/merging.md` names under "The retired words" | none: retired | none: retired, read only | `none` |
| `merge-word-refused` | `team-merge` | `team-core` | `vcs` |
| `merged` | `team-merge` | `team-core` | `vcs` |
| `opened` | `team-open` | `team-core`; a topic's by `topic_open`, on Daniel's word | `api` |
| `paused` | `team-log`, `team-worker`, `team-timers`, `teamd` | `team-core` | `none` |
| `plan-approval-withdrawn` | `team-log` | `withdraw_approval` | `api` |
| `plan-approved` | `team-log`, `teamd` | `approve_plan` | `api` |
| `pr` | `team-log`, `teamd` | a worker's report (step 3) | `vcs` |
| `pre-merge-check` | `team-merge` | `team-core` | `vcs` |
| `preference` | `teamd` | `team preference propose` and `settle` | `api` |
| `proposal-amended` | `teamd` | `team queue amend` (step 4) | `none` |
| `proposal-approved` | `teamd` | `team queue approve`, on Daniel's word or the coordinator's, or a rule of the team's (step 4) | `none` |
| `proposal-dropped` | `teamd` | `team queue drop` (step 4) | `none` |
| `proposal-expired` | `teamd` | an unapproved proposal's expiry (step 4) | `none` |
| `proposal-opened` | `teamd` | `team queue take` (step 4) | `none` |
| `proposal-proposed` | `teamd` | `team queue propose` (step 4) | `none` |
| `question` | `team-log`, `teamd` | a worker's report (step 3) | `none` |
| `queue-reviewed` | `team` | `team queue review --done` (step 4) | `none` |
| `queued` | `team-merge` | `team-core` | `vcs` |
| `ran` | `team-run-approved` | `team-core` | `platform` |
| `rehome-failed` | `team-resume` | `team-core` | `vcs` |
| `rehomed` | `team-open` | `team-core` | `vcs` |
| `resumed` | `team-log`, `team-timers`, `teamd` | `team-core` | `none` |
| `retro-change` | `team-log` | `team-core` | `none` |
| `retro-schedule` | `teamd` | `team-core`, on Daniel's word | `api` |
| `review` | `team-log` | a reviewer's report (step 5c) | `none` |
| `ruling` | `team-log` | `team-core`, on the coordinator's call | `none` |
| `setting` | `teamd` | `teamd`, at the heartbeat | `platform` |
| `stow-failed` | `team-stow` | `team-core` | `harness` |
| `stow-step-failed` | `team-stow` | `team-core` | `harness` |
| `stowed` | `team-stow` | `team-core` | `harness` |
| `stowing` | `team-stow` | `team-core` | `harness` |
| `ticket-done` | `team-log`, `teamd` | a worker's report, the first kind (step 3), and one for each ticket a builder's PR report carried, built with no report of its own | `none` |
| `trial-marked` | `team-land` | `team-core` | `vcs` |
| `trial-unmarked` | `team-land` | `team-core` | `vcs` |
| `waiting` | `team-log` | `team-core` | `none` |
| `walk` | `team-ui` | `team-core` | `api` |
| `walk-message` | `team-thread`, `team-ui` | a door through the API | `api` |
| `word-confirmed` | `teamd` | `teamd` (`team_model::word`) | `api` |
| `word-deferred` | `teamd` | `teamd` (`team_model::word`) | `api` |
| `word-voided` | `teamd` | `teamd` (`team_model::word`) | `api` |
| `worktree-added` | `team-open` | `team-core` | `vcs` |
| `worktree-moved` | `team-open` | `team-core` | `vcs` |
| `worktree-returned` | `team-close` | `team-core` | `vcs` |

<!-- /data: port-map-kinds -->

#### Kinds the design adds

The effect kinds and the item, word, proposal and finding kinds are in the contract and have their rows above; the effect and item kinds alone have a row here too, for what they serve and what of them is still to build, and each other kind is named by the step that adds it.

<!-- data: port-map-new-kinds -->

| Kinds | For | Step |
| - | - | - |
| `effect-claimed`, `effect-settled` | Every outside effect but a handoff's release line ([ADR 0005](adr/0005-effects-are-claimed-and-settled.md#the-one-exception)), by its effect key (kind, target, idempotency key); the kinds are in the contract from step 2 | 3 (the reconciler), 5c (each action) |
| `action-started`, `action-waiting`, `action-waited`, `action-ended` | An action's progress, read from the ledger alone | 5c |
| A session's life: resumed, stowed and ended beside `launch`, for every session kind | The session machine; what `sessions.jsonl` holds today | 5c (resumed, stowed and ended) |
| An item's transitions: opened, surfaced, reminded, answered, expired, closed, for a request, an attention item, a notice and a hand-off | The item family; `asked`, `answered` and `handoff` are its first members; `item-opened`, `item-surfaced`, `item-reminded`, `item-expired` and `item-closed` are in the contract from step 4 | 4 (requests, notices), 5b (attention items), 6 (hand-offs) |
| A permission request and its answer | A request with a single-use attestation | 6 |
| A topic closed | What `assistant/topics.jsonl` holds today | 6 |
| A decision's links set or changed | Linked decisions | 6 |
| A digest slot's posting, posted or skipped | What `assistant/digests.jsonl` holds today | 6 |
| A drill's run | What `drills.jsonl` holds today | 5b |
| `toolkit-approved`, `toolkit-refused` | A toolkit request's answer | after |
| `grant-given`, `grant-used`, `grant-withdrawn` | A grant, its use by one launch, its withdrawal | after |
| `playbook-step-started`, `-proposed`, `-confirmed`, `-done`, `-failed`, `-skipped`, `-rolled-back` | A playbook run's steps | after |

<!-- /data: port-map-new-kinds -->

### Config files and records

The config in `bin/lib/` is in the library's table above; this table holds the rest, with the team home's records the scripts read.
"Fate" says what the record is once the core holds it: the ledger, a projection that replay rebuilds, a declared metric outside the truth, config, or text.

<!-- data: port-map-records -->

| File | Where | Crate | Seam | Step | Fate and note |
| - | - | - | - | - | - |
| `ledger.jsonl` | the team home | `team-model` (events), `team-core` (the append) | `none` | 2 | The ledger, the one truth, chained from step 2 |
| `projects.toml` | the team home | `team-model` | `none` | 5a | Config: the registry, read through `team project` |
| `models.toml` | the team home | `team-model` | `none` | 5a | Config: the model and effort of every session category; its format is the contract |
| `level.jsonl` | the team home | `team-core` | `platform` | 5c | A declared metric |
| `sessions.jsonl` | the team home | `team-core` | `harness` | 5c, 6 | Becomes ledger events of the session machine, written by the engine with the launch at step 5c, and for `claude-coordinator` at step 5c and `claude-assistant` at step 6 |
| `drills.jsonl` | the team home | `team-model` | `none` | 5b | Becomes ledger events |
| `waiting.md` | the team home | `team-core` | `api` | 4 | A projection: the inbox, which `teamd` writes; `waiting.json` is gone, a left one adopted once by `team inbox --adopt` |
| `preferences.md` | the team home | `team-core` | `none` | - | A projection: Daniel's preferences, which `teamd` writes from the ledger's `preference` lines after `team preference propose` and `settle` and at its start on the holder |
| `tasks/current.md`, `assistant/current.md` | the team home | `team-core` | `none` | 4, 5b | Their asks and owes are requests from step 4; their `next` and `watch` retire with step 5b's attention items |
| `proposals/` | the team home | `team-core` | `none` | 4 | Write-once body files, each named by the sha256 the ledger's proposal events carry, written by `teamd` alone ([ADR 0030](adr/0030-a-proposals-body-lives-in-a-write-once-file-named-by-its-hash.md)) |
| `consults/` | the team home | `team-core` | `none` | - | Write-once consult records, each named by the sha256 its `consulted` line carries, written by `teamd` alone |
| `tasks/queue.md` | the team home | `team-core` | `none` | 4 | A projection: the queue, which `teamd` writes after each proposal event and at each heartbeat mark |
| `tasks/queued/` | the team home | `team-core` | `none` | 4 | Gone: proposals from step 4; `team queue import`, which the code checkout's follow (`team-merge`, `team-open`, `team-resume`) runs while a file is left, makes each file a proposal and removes it |
| `machine/secrets.json` | the team home | `team-platform` | `platform` | 8 | Config: `SecretStore`'s manifest |
| `machine/claude/` | the team home | `team-cli` | `harness` | 8 | Config: `team-config` |
| `projects/<project>/review-rules.md` | the team home | `team-core` | `none` | 5c | Text: a review brief's standing lines |
| `projects/<project>/real-data-markers.json` | the team home | `team-guard` | `none` | 5e | Config: a project's real-data markers the content scan looks for |
| `usage/` | the team home | `team-cli` | `harness`, `provider` | 5c | A declared metric: the usage record, the neutral form of a transcript, and the quota readings |
| `assistant/handoffs.jsonl`, `assistant/handoffs/`, `assistant/topics.jsonl` | the team home | `team-core` | `api` | 6 | Become ledger events |
| `zone.json` | the team home | `team-model` | `clock` | - | Config: Daniel's zone and each machine's intended zone, which `team zone` reads and `teamd`'s `zone_set` writes; with no file, `assistant/digest.json`'s zone, else UTC |
| `assistant/digest.json` | the team home | `team-model` | `clock` | 6 | Config: the posted digest's schedule, one to six local times in Daniel's zone (`zone.json`; its own zone is read only while there is no `zone.json`), its format the contract; no file means the digest is off |
| `assistant/digests.jsonl` | the team home | `teamd` | `none` | 6 | Becomes ledger events: each slot's `posting` line appended before its post and `posted` after, or `skipped` |
| `manual-steps.md` | the team home | `stays` | `none` | - | Text the assistant keeps |
| `memory/` | the team home | `stays` | `none` | - | Text: a harness's memory files |
| `~/.claude/channels/discord/access.json` | the machine | `door-discord` | `api` | 6 | The channel plugin's access, until the door takes its place |
| `~/.claude/channels/discord/.env` | the machine | `door-discord` | `api` | 6 | The bot token, a secret |
| `~/.claude/channels/discord-assistant/` | the machine | `door-discord` | `api` | 6 | The assistant's plugin state |
| `~/.claude.json` | the machine | `harness-claude-code` | `harness` | 8 | Claude Code's user state |
| `~/.claude/settings.json` | the machine | `harness-claude-code` | `harness` | 8 | Claude Code's user settings |
| `~/.config/agent-team/home` | the machine | `team-platform` | `platform` | 2 | Paths: the team home, which Platform's paths read |
| `~/.config/agent-team/machine` | the machine | `team-platform` | `platform` | 2 | The machine's name, which Platform's paths read |
| `~/.config/agent-team/capacity.json` | the machine | `team-core` | `platform` | 5c | Config; `teamd` keeps its good copy and puts a broken text back |
| `~/.config/agent-team/stack.json` | the machine | `team-core` | `stacks` | 5c | Config; `teamd` keeps its good copy and puts a broken text back |
| `~/.config/agent-team/review-app.pem` | the machine | `vcs-github` | `vcs` | 5d | A secret |
| `~/.config/agent-team/owner-details.json` | the machine | `team-guard` | `platform` | 5e | A secret file: the owner's details the content scan looks for, which `SecretStore` restores |
| `~/.config/agent-team/gh-worker/` | the machine | `vcs-github` | `vcs` | 3 | The worker login |
| `~/.config/agent-team/records-token` | the machine | `vcs-github` | `vcs` | 5d | A secret: the records login, which the team home's git reads through its credential helper |
| `~/.config/agent-team/confine/` | the machine | `harness-claude-code` | `harness`, `platform` | 5c | Each confined session's roots, write set and wrappers |
| `~/.local/state/agent-team/` | the machine | `team-platform` (paths), `teamd` | `platform` | 3 | The machine's state: the lease, the health record, `teamd`'s lock, its log, the torn ledger lines it cut (`ledger-torn-*`), the `heartbeat-enabled` flag and the note of the heartbeat run under way (`heartbeat-run.json`), the doors' tokens in `doors/`, `door-discord`'s log in `door-discord/`, quota readings, locks, and on a headless host the record of the heartbeat's coordinator starts (`coordinator-restart.json`), their output (`coordinator-starts.log`) and the stop marker (`coordinator-stopped`) |
| `~/.local/state/agent-team/capacity/runs/` | the machine | `team-platform` | `platform` | 5d | The run table, its last pass and its relief log; a declared metric, rebuilt from nothing |
| `~/.local/state/agent-team/settings/` | the machine | `teamd` | `platform` | - | Each text of a machine setting that `teamd` read, up to 1 MiB, valid or broken, named by its hash and written again when its copy is missing or altered; the ledger's `setting` lines name them by hash |
| `~/.local/state/agent-team/nightly-suite/` | the machine | `teamd` | `platform` | 5c | A declared metric: each night's record and log, written by `bin/lib/nightly-suite`, which removes those older than 14 nights, and while a run goes its note of what it started, which it removes as it ends, or its `step` once the run has died |
| `~/.local/state/agent-team/rust-builds/` | the machine | `stays` | `platform` | - | A cache: the newest 10 builds of `teamd`, `team` and `door-discord` that a follow or `team-bootstrap` made for the primary checkout, each under the key of what it was built from, with their sha256, written and read by `bin/lib/teamd.sh` |
| `~/.local/state/agent-team/walk-view/` | the machine | `stays` | `platform` | - | A declared metric: the walk view's tries (`tries.jsonl`); and, in `checked.json`, the day each of Daniel's devices last passed the view's network check and whether it has failed since |
| `~/.local/state/agent-team/fetches/` | the machine | `team-cli`, `fetch-sites` | `fetch` | - | A cache: what each link gave `team fetch`, its images kept 7 days and the rest 90; its `log.jsonl` is a declared metric, with no title and no text |
| `~/.local/state/agent-team/fetch/` | the machine | `fetch-sites` | `fetch` | - | The fetcher's locks, `instagram.lock`, `speech.lock` and `yt-dlp.lock`; `instagram.last`, the time of the last request to Instagram; and `yt-dlp.last`, when yt-dlp's newest release was last looked for |
| `~/.local/share/agent-team/fetch/` | the machine | `fetch-sites` | `fetch` | - | The fetcher's tools, each pinned by version and sha256, which `team fetch --install` puts in place; yt-dlp's later releases; and `yt-dlp.versions`, which names the one taken last and the one before it, each with its sha256 |
| `~/.local/share/agent-team/docker-rootless/` | the machine | `stays` | `platform` | - | Docker's rootless archive, unpacked by `bin/lib/rootless-docker` |
| `~/.config/systemd/user/docker.service.d/agent-team.conf` | the machine | `stays` | `platform` | - | A drop-in for the rootless Docker service, written by `bin/lib/rootless-docker` |
| `~/.config/systemd/user/agent-team-teamd.service` | the machine | `team-platform-linux` | `platform` | 3 | The service's unit, written by `teamd service install` |
| `~/.config/systemd/user/agent-team-door-discord.service`, `~/Library/LaunchAgents/agent-team-door-discord.plist` | the machine | `team-platform-linux`, `team-platform-macos` | `platform` | 4 | The door's unit, written by `teamd service ensure` |
| `~/Library/LaunchAgents/agent-team-teamd.plist` | the machine | `team-platform-macos` | `platform` | 3 | `teamd`'s service on macOS, written by `teamd service install` |
| `~/Library/LaunchAgents/agent-team.caffeinate.plist` | the machine | `team-platform-macos` | `platform` | 3 to 7 | macOS only: a LaunchAgent keeping `caffeinate -i` alive so the Mac does not sleep while the heartbeat is enabled, written by `team-timers enable` until the Platform's service lifecycle takes it |
| `crates/team-api/api-v1.schema.json` | the code | `team-api` | `api` | - | Generated, held by a drift test and a no-breaking-change test |
| `settings/*.json` | the code | `harness-claude-code` | `harness` | 8 | Workers' Claude Code settings, the reviewer's and planner's files holding `promptCacheTtl` `"5m"` over the shared `"1h"`: the adapter's render-config writes them once the deny rules are deleted, on Linux; macOS keeps the deny rules until its confinement is decided |
| `coordinator.settings.json`, `assistant.settings.json`, `assistant-read.settings.json` | the code | `harness-claude-code` | `harness` | 8 | |
| `rust-toolchain.toml` | the code | the workspace | `none` | - | |
| `Cargo.toml` | the code | the workspace | `none` | - | The virtual workspace: its members under `crates/`, its shared package keys and lints, the release profile, whose `overflow-checks` makes an overflow a panic, and the profile `bats`, which inherits it unoptimised for a worktree's bats runs |
| `Cargo.lock` | the code | the workspace | `none` | - | Committed; `tests/run rust` builds with `--locked` |
| `clippy.toml` | the code | the workspace | `none` | - | Where a test may unwrap, expect, panic and index |
| `.config/nextest.toml` | the code | the workspace | `none` | - | The `report-all` profile, which `rust-macos.yml` selects so its run lists every failing test, where nextest's default profile stops at the first |
| `deny.toml` | the code | the workspace | `none` | - | The dependency policy `tests/run rust` holds the workspace to with `cargo-deny` |
| `comment-check.toml` | the code | `comment-check` | `none` | - | Config: the paths the checker reads, and the `[width]` table's for `comment-check width` |
| `comment-check-baseline.json` | the code | `comment-check` | `none` | - | Config: the comment baseline, which `comment-check baseline` rewrites |
| `crates/team-model/rules/*.toml` | the code | `team-model` | `none` | 5a | Config: the rules, read at build time; the authority file among them is a guarded path |
| `.github/workflows/*.yml` | the code | `stays` | `vcs` | - | |
| `toolkits/*/.mcp.json`, `toolkits/*/mcp-roles.json`, `toolkits/*/hooks/hooks.json`, `toolkits/*/.claude-plugin/plugin.json` | the code | `stays` | `harness` | - | A toolkit's MCP servers, hooks and language servers, which the harness's launch carries |
| `toolkits/frontend/proto/selection.v1.schema.json` | the code | `stays` | `api` | - | The selection payload's contract: a selection's directory, which `send_to_session`'s file transfer carries, is checked against it |
| `~/.no-mistakes/` config | the machine | `team-cli` | `none` | 8 | The gate's, read and set by `gate-config.awk` |
| `/run/agent-team-op/` | the machine | `stays` | `none` | - | The socket of `bin/team-op-approve`, in a directory only root makes |

<!-- /data: port-map-records -->

## Decisions index

An id is a hand-off or a task of the team home, with the answer's own label where one holds several; "Lands in" is the one section that cites it, a row that lands in an ADR is cited by that ADR's `sources` alone, and a row that lands in this index is recorded here alone.

<!-- data: decisions -->

| Id | Says | Supersedes | Lands in |
| - | - | - | - |
| H1 d1 | Handoff between machines is a hard requirement, and macOS is a host | - | [The engine and its processes](#the-engine-and-its-processes) |
| H1 d2 | The core is ported to Rust; the MCP servers and toolkits stay in JavaScript | - | [What the core is](#what-the-core-is) |
| H1 d3 | The port begins with a toolkit for developing in Rust | - | [The order of work](#the-order-of-work) |
| H1 d4 | Messages between agents are event-driven: the log is the transport, and a worker's report is checked by the engine before it is a fact | - | [What the core is](#what-the-core-is) |
| H1 d5 | No standing team leads; project-scoped judgment sessions are tried first, and named measures decide later | - | [The engine and its processes](#the-engine-and-its-processes) |
| H1 d6 | Daniel talks to sessions, by any channel that reaches them, and the engine sits behind them | - | [Ports and adapters](#ports-and-adapters) |
| H1 d7 | The first-hand words count only from an external interface, never from a turn typed into a session | - | [Authority](#authority) |
| H1 d8 | The assistant may start researchers, never planners or builders | - | [The engine and its processes](#the-engine-and-its-processes) |
| H1 d9 | The domain model: proposals, tasks, versioned plans, requests answered by Daniel's words, sessions, findings and waits | - | [Glossary](#glossary) |
| H1 d10 | The coordinator's `plan.md` is the outline, and "plan" means the planner's spec and tickets | - | [Glossary](#glossary) |
| H1 d11 | The agent team builds the port, once its bottlenecks of 2026-11-15 were addressed | - | [Decisions index](#decisions-index) |
| H1 s3 | Code runs the process and models make judgments; state lives in the records, so any session can end and another go on | - | [What the core is](#what-the-core-is) |
| H1 steps | The order of work, steps 0 to 8, each with what ends it | - | [The order of work](#the-order-of-work) |
| H1 rules | Each step deletes the bash it replaces; an engine handler proposes its action first and acts alone after a clean week; no new feature goes into bash the next step replaces; the retro judges each step | - | [Migration](#migration) |
| T301 spec | `team guide` and its dependencies `tree-sitter` and `tree-sitter-html` | - | [Crates and their rules](#crates-and-their-rules) |
| T370 d1 | No macOS test run on a Mac and no macOS CI until Daniel says | H1's "both in CI from the first crate" | [Verification](#verification) |
| T370 d2 | The core is a Cargo workspace inside this repository, so one PR replaces a script and its tests | - | [Crates and their rules](#crates-and-their-rules) |
| T370 d3 | Rust is installed under the home directory with rustup, the toolchain pinned by `rust-toolchain.toml`, the tools pinned in `bin/lib/tools.lock` | - | [Crates and their rules](#crates-and-their-rules) |
| T370 d4 | A crate is added only by a ticket that names it; `cargo-deny` gates licenses, advisories and sources; `Cargo.lock` is committed | - | [Crates and their rules](#crates-and-their-rules) |
| T370 d5 | The port runs one task at a time at queue priority 1 | - | [Migration](#migration) |
| T370 spec | The workspace is virtual, at the repository's root, its crates under `crates/` | - | [Crates and their rules](#crates-and-their-rules) |
| H168 | The core keeps clean seams for the platform and for whatever the interface becomes, and the team works on macOS by 2026-12-18, when Daniel leaves the home PC | - | [Ports and adapters](#ports-and-adapters) |
| H173 | The model and effort of every session category come from one config that is easy to change, in bash and in the core | - | [The engine and its processes](#the-engine-and-its-processes) |
| H175 | Topic sessions: the assistant starts one on Daniel's word for a long design or research conversation | - | [The engine and its processes](#the-engine-and-its-processes) |
| H176 | The digest is posted three times a day from the records, and pings stay for what needs Daniel's answer and real alerts | - | [The engine and its processes](#the-engine-and-its-processes) |
| H177 | The digest's schedule is an IANA zone and three local times, one line Daniel changes | - | [Ports and adapters](#ports-and-adapters) |
| H178 | This doc: the crates, the seams, the port map, a `## Rust core` section in every agent-team spec, the reviewer's check that they agree, and each port step reading it first | - | [How it is kept](#how-it-is-kept) |
| H178 req | Daniel's interface requirements (any session, a dashboard, a secure shell, files both ways) are built after the core, and the API carries what they need from the start | - | [Ports and adapters](#ports-and-adapters) |
| H179 | Toolkits and playbooks become domain objects, access a grant apart from toolkits, a playbook run a task on its own path; designed after the core | - | superseded |
| H180 | A link inbox: each shared link starts a research task, its fetchers sandboxed with no login; its channel and its tasks are built after the core | - | [After the core](#after-the-core) |
| H194 | One macOS job in CI for the Rust workspace, required by nothing, its findings fixed without blocking a merge | T370 d1, for that one job | [Verification](#verification) |
| H254, H255 | The discussion between the assistant and the coordinator that H259's agreed shape came from | - | [Decisions index](#decisions-index) |
| H256 | An outbound content scanner in bash before the core, which becomes a `team-guard` check on `teamd`'s outbound commands | - | [Authority](#authority) |
| H257 | An injection test corpus against today's hooks, which becomes `team-guard`'s acceptance suite | - | [Verification](#verification) |
| H258 | No worker's credentials may push to the team home, which the hash chain's guarantee rests on | - | [The record](#the-record) |
| H259 r1 | Every outside effect is claimed before and settled after, with a reconciler on a start or takeover | - | [Effects and failure](#effects-and-failure) |
| H259 r2 | An `Attestation` carries its target and a validity rule: exact head, head lineage, plan digest or single use; no HMAC | - | [Authority](#authority) |
| H259 r3 | A word's source reference lives in its `Attestation` and is re-checked when first logged and on a resume or takeover; an edited or deleted source voids it, an unreachable one defers it | - | [Authority](#authority) |
| H259 r4 | Each ledger line carries the hash of the line before, and the chain head is written into the lease | - | [The record](#the-record) |
| H259 r5 | A judgment session wakes only on an item, read from the read model, with a priority and an expiry | - | [The engine and its processes](#the-engine-and-its-processes) |
| H259 r6 | Action tiers are one table in `team-model` (free, approve each time, banned even when approved), enforced by `team-guard` | - | [Authority](#authority) |
| H259 r7 | Taint narrows and never escalates | - | [Authority](#authority) |
| H259 r8 | A memory proposal is a `fact` or a `rule`, and a `rule` a script could enforce becomes a ticket | - | [The machines](#the-machines) |
| H259 r9 | Full-text search over the ledger is one more index if the read model is in SQLite | - | [The record](#the-record) |
| H259 r10 | A workspace type and a deliverable type, each deliverable with its own check, are the route to work other than code | - | [The machines](#the-machines) |
| H259 result | `teamd` is a deterministic lifecycle engine with three kinds of model session around it | - | [What the core is](#what-the-core-is) |
| H259 after | Testing skills with and without them, and searching session transcripts after redaction, wait until after the core | - | [After the core](#after-the-core) |
| H259 not-taken | Not taken: single use for every word, an HMAC on approvals, a model fallback chain for the weekly allowance | - | [Authority](#authority) |
| H259 other-tasks | Other kinds of task come in order: team chores, then read-only chores, then chores that send things; a VPS standby would be one more lease holder | - | [After the core](#after-the-core) |
| H261 | Every state machine is typed in `team-model`, each said to be stored or derived, and the doc says what the core observes of a worker session | - | [The machines](#the-machines) |
| H262 Q2 | The doc's tables are generated or checked; its prose stays written by hand | H178's "kept by hand, with no CI check", for the tables | [How it is kept](#how-it-is-kept) |
| H262 Q4 | The authority policy, in whatever form, is a guarded path | - | [Authority](#authority) |
| H263 Q3 | At step 7 the lease gets a Quint spec, checked with Apalache and driven against `team-core`'s lease code through `quint-connect` | - | [Verification](#verification) |
| H263 Q5 | No property is to be proven for now, so Lean and Aeneas stay off the plan | - | [Verification](#verification) |
| H263 L4-5 | Each typed machine is property-tested against its table and the Rust fold checked against the jq fold at step 2; `teamd` replays the whole ledger through the machines from step 3 | - | [Verification](#verification) |
| H264, H265 | CodeGraph for workers: the launch's built-in server, the reminder hook and the uptake count | - | superseded |
| H266 | A harness seam is a goal of the port: one adapter per harness behind the operations the team needs, the guard input contract the team's own format, the usage record the neutral form of a transcript, messaging a team MCP server | H168's count of two seams | [Ports and adapters](#ports-and-adapters) |
| H267 Q1 | Discord stays the door, behind a clean seam, one door among possible others | - | [Ports and adapters](#ports-and-adapters) |
| H267 Q2 | Answering a session's pending permission request remotely is kept on every harness and door | - | [Authority](#authority) |
| H267 Q3 | Artifacts are not kept; the team builds its own | - | [Decisions index](#decisions-index) |
| H267 Q4 | A model-judged tool-call check stays | H259's "not taken: a separate model checking every action's intent", as H272 Q8 rewords it | [Authority](#authority) |
| H267 Q5 | A mixed team for a long time: workers move to another harness first, the coordinator and the assistant last | - | [After the core](#after-the-core) |
| H269 Q7 | A permission request is answered through the door, as buttons, never by exposing a harness's own web UI | - | [Authority](#authority) |
| H269 Q8 | The judged check runs on a small fast model, on only the calls the rules do not settle, at its accepted cost | - | [Authority](#authority) |
| H269 Q9 | One OpenCode server per task, so per-task limits and confinement stay as they are | - | [The engine and its processes](#the-engine-and-its-processes) |
| H269 Q10 | No API key budget now; the reviewer pilot runs on the Claude Agent provider first | - | [Decisions index](#decisions-index) |
| H270, H275 | How this consolidation was queued: its planner, its place, its date | - | [Decisions index](#decisions-index) |
| H271 Q1 | The seven principles are the test every core decision passes | - | [Principles](#principles) |
| H271 Q2 | Decisions leave the doc for a decision log; the doc cites each once in the present tense; its tables and a decisions index are generated | H178's "decided since H1" list | [How it is kept](#how-it-is-kept) |
| H271 Q3 | One append path during the port: bash's `ledger_append` calls the Rust append from step 2 and goes through `teamd` from step 3; the jq fold is the oracle until each read model's step deletes it | - | [Migration](#migration) |
| H271 Q4 | Every ledger line carries a schema version from step 2's first event, with upcasters in `team-model`; the ledger is never rewritten | - | [The record](#the-record) |
| H271 Q5 | How this consolidation is built and reviewed, and that it goes before the rule-registry task | H259's and H270's builder model | [Decisions index](#decisions-index) |
| H272 Q6 | One human-facing concept, the door: a separate process on the API that renders asks and notices, collects attested words and carries conversation to a session | H178's "a conversation door, not a client of `teamd`"; the term "interface adapter" | [Ports and adapters](#ports-and-adapters) |
| H272 Q7 | Platform gives only the process primitive, the harness adapter owns how sessions map onto processes, `team-core` owns one typed session machine, and the task is the unit of confinement | - | [The engine and its processes](#the-engine-and-its-processes) |
| H272 Q8 | One authority model: every grant is an attested word of Daniel's, and tiers, taint, guards and the judged check only narrow; a permission answer is a single-use attestation | H259 not-taken's first line, now "no model that grants or checks Daniel's words" | [Authority](#authority) |
| H272 Q9 | `sessions.jsonl`, hand-offs, topics and drills become ledger events, `waiting.json` and `notices.json` projections, `level.jsonl` a declared metric | - | [The record](#the-record) |
| H272 QA | This doc carried the port-map line of `bin/lib/harness.sh`, which was never built, and every port step is queued after this consolidation | - | [The port map](#the-port-map) |
| H273 Q10 | Notices and asks are typed items on `teamd`'s event stream that each door renders | H178's `Notifier` and `AskPresenter` traits | [Ports and adapters](#ports-and-adapters) |
| H273 Q11 | Requests, attention items, notices and hand-offs share one item lifecycle; "the queue" is the task queue and "the inbox" what waits on Daniel | The terms "waiting" and "attention queue" | [The machines](#the-machines) |
| H273 Q12 | The step plan is reordered, each step with a "needs" column naming earlier steps only; the hash chain is unanchored until step 7; the reviewer pilot is a measurement | H1 steps' place for the platform seam | [The order of work](#the-order-of-work) |
| H273 Q13 | The Discord-named event kinds and the Discord fields become door-neutral at step 2, with an opaque reference and upcasters from the old names | - | [The record](#the-record) |
| H273 Q14 | One template for every port; ports for the clock and timers, the link inbox's fetchers, Docker stacks, and the model provider and quota; `Vcs` its own port | H178's `Vcs` as a sibling inside Platform | [Ports and adapters](#ports-and-adapters) |
| H279 | Bash work a core step replaces pauses until that step; each paused item, and each kept bash change that adds behaviour, has a line naming its requirement and the step that builds it | - | superseded |
| H280 | A "prerequisite queued" condition, which starts a dependent task's planner once its prerequisite enters the merge queue, is not built now and is a proposal for the core, with a stacked build on the prerequisite's reviewed head as an option to weigh | - | [The order of work](#the-order-of-work) |
| H289 Q2 | A fixed allowlist, never judgment, exempts a comment: lint directives, license headers and generated-file markers | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q3 | Doc comments are comments, banned with the rest | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q4 | No exception tag: a constant's source goes into its name or a named constant, a non-obvious decision into an ADR | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q5 | A hack is never explained in a comment: it becomes a team queue item | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q6 | A committed per-file comment-count baseline only goes down, zero for the Rust tree, with review holding the line until a checker exists | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q7 | An ADR is in Conventioner's format and names the paths it governs, which a check verifies still exist | - | [Crates and their rules](#crates-and-their-rules) |
| H289 Q8 | The Rust tree is born under a ban on code comments, ahead of the comment policy for the other codebases | - | [Crates and their rules](#crates-and-their-rules) |
| H290 Q13 | The core forbids `unsafe` code in each crate, so no `// SAFETY:` comment arises; a crate that someday needs it is decided then | - | [Crates and their rules](#crates-and-their-rules) |
| H290 Q14 | Test files fall under the comment rule; the fixtures under the repository's `tests/` are not the Rust tree | - | [Crates and their rules](#crates-and-their-rules) |
| H318 | Step 7 starts once step 3's phase 1 merges and runs beside its phase 2, which it needs nothing of | T648 Q9's "run straight after" step 3 | [The order of work](#the-order-of-work) |
| H322 | A work session's `team mcp` sends its reports over `teamd`'s socket, and `teamd` takes the sender from the peer's pid, walking its parents to the Claude process of a live launch and refusing a process under none, so a session can report only as itself | T648 Q3's "has no socket" and "into an outbox" | [Authority](#authority) |
| H325 | A handoff stops `teamd` once the lease is released and checks that it stopped, so the next boot or `team-resume` starts it on the current binary | - | [The engine and its processes](#the-engine-and-its-processes) |
| H329 | A task starts now only if the code it changes survives the core and it touches nothing the step being built is changing; bash work a step replaces becomes that step's requirement with no bash fix; the OpenCode reviewer pilot waits for step 5's launch and is then a second Harness adapter; the toolkits and playbooks design is pulled forward, design only | H179, H279 | [The order of work](#the-order-of-work) |
| H334 | Step 5c tries telling a builder its context use and the mark at which it is replaced, and `/claude-api harness-audit` runs once on its design before it is built; the review rounds and the guards stay | - | [The order of work](#the-order-of-work) |
| H335 | The link inbox's fetchers are built now, ahead of the core | - | [Ports and adapters](#ports-and-adapters) |
| H372 | Daniel's zone is one config every time shown to Daniel reads, changed from Discord | - | [Ports and adapters](#ports-and-adapters) |
| H495 | A handoff's release line, the post in #assistant a released machine makes, is the one outside effect with no claim and no settle | H259 r1, for that one post | [ADR 0005](adr/0005-effects-are-claimed-and-settled.md) |
| H513 | CodeGraph is dropped: no session starts it, is told of it or waits on it | H264, H265; T919 | [Decisions index](#decisions-index) |
| T648 Q1 | The doc has eighteen sections, and its data tables sit between markers, written by hand until the rule-registry task generates them | H178's sections | [How it is kept](#how-it-is-kept) |
| T648 gap2 | One error type with four classes (refused, conflict, unavailable, bug), each with its exit code; an effect is retried only through its claim | - | [Effects and failure](#effects-and-failure) |
| T648 gap4 | `teamd`'s own life: one writer task, an append of one write and one `fsync`, replay and reconcile before serving, one per machine, and no other writer when it is down | - | [The engine and its processes](#the-engine-and-its-processes) |
| T648 gap5 | Each port has a fake and one contract suite that every adapter and the fake pass | - | [Ports and adapters](#ports-and-adapters) |
| T648 gap7 | Diagnostics go to `teamd`'s log, never the ledger; health problems are derived from probes and events | - | [The engine and its processes](#the-engine-and-its-processes) |
| T648 gap8 | Every entity has a team id, and an outside id is an opaque reference with its adapter's kind | - | [The record](#the-record) |
| T648 Q3 | The API's principals and their verbs are one table; a work session has no socket and reports through the team's MCP server into an outbox | - | [Authority](#authority) |
| T648 Q4 | Which machine is stored and which derived; an attention item is opened by a rule and its transitions are events | - | [The machines](#the-machines) |
| T648 Q5 | `door-discord` is built at steps 4 and 6, every script of the port map has a step, and the Vcs port is step 3 | H178 req's "built after the core", for the Discord door | [The order of work](#the-order-of-work) |
| T648 Q6 | The design carries no date | - | superseded |
| T648 Q9 | Step 7 needs step 3 alone and is run straight after it, for 2026-12-18; a fresh machine's setup is step 8's, and step 8 needs 5 and 7 | T648 Q6; H168's order, macOS only after the whole core | [The order of work](#the-order-of-work) |
| T648 Q7 | "Claim" is an effect's and a worker's message a report; "finding" is a review's; "hand-off" is between sessions and "lease handoff" between machines; "seam" is the general word, "port" and "the API" its two kinds | H1 d4's "claim" for a worker's report | [Glossary](#glossary) |
| T648 Q8 | A test file holds the doc to four rules: no retired name, each decision cited once where it lands, each port in the template, each step needing earlier steps only | H178's "no CI check", for these four rules | [How it is kept](#how-it-is-kept) |
| T677 c | The rule registry, linked decisions and the doc tables' checks are designed into the core and built by its steps, not in bash first | H262 Q1's "layers 1 to 3 now, in bash" | [Verification](#verification) |
| T677 Q6 | The rule registry and `team check` are built at step 5, beside the engine checks | T648 Q1's "written by hand until the rule-registry task generates them" | [The order of work](#the-order-of-work) |
| T677 Q7 | The decisions index stays written by hand, and is checked | H271 Q2's "a decisions index generated" | [How it is kept](#how-it-is-kept) |
| T677 Q8 | A decision's hand-off carries its links as two body lines until step 6 makes them the item's fields | - | [The machines](#the-machines) |
| T677 Q9 | A workspace test from step 3 holds the Rust tree's whole-line comments and its lints until the comment checker | H289 Q6's review alone, for whole-line comments from step 3 | [Crates and their rules](#crates-and-their-rules) |
| T674 Q1 | The model is door-neutral from step 2, and the wire keeps today's kind and field names until step 4 | H273 Q13's renaming on the wire at step 2 | [The record](#the-record) |
| T674 Q2 | Platform's adapter is Linux only until step 7, and on macOS `teamd ledger` refuses | - | [Ports and adapters](#ports-and-adapters) |
| T674 spec | Step 2's crates, their dependencies and the `teamd` one-shot commands | - | [Crates and their rules](#crates-and-their-rules) |
| T703 Q1 | Step 3's scope: the engine service, the append through `teamd`, workers' reports, the three ports and the replay check, with the read model views, the reviewer's reports, the registry's reader, the health problems and the session machine's events moved to step 5 | - | [The order of work](#the-order-of-work) |
| T703 Q2 | The team's MCP server is `team mcp`, written in Rust | H1 d2's "the MCP servers stay in JavaScript", for the team's own server | [Ports and adapters](#ports-and-adapters) |
| T703 Q3 | `team-merge` installs and restarts `teamd`'s service after each build, and the heartbeat's cutover to `teamd` runs once, after the plan's approval | - | [Migration](#migration) |
| T703 spec | Step 3's crates, their dependencies and its choices: the read models in memory with no store, `tracing` for the log, `tokio` and `hyper` for the API | - | [Crates and their rules](#crates-and-their-rules) |
| T703 design-9a336dee | `teamd` judges a report only while its sender waits on the socket and keeps no report on disk; a report is resent under its id, and an id the ledger holds is answered from the ledger; the notice is built from the ledger | - | [Ports and adapters](#ports-and-adapters) |
| T716 Q1 | Step 7's phase 3, `team handoff` and `team resume` in Rust, runs after 2026-12-18 as a task of its own, and until then the drills run on the Rust lease and fence under the bash handoff and resume | - | [The order of work](#the-order-of-work) |
| T716 Q2 | One `deny.toml` exception, for the crate `colored` (MPL-2.0) that `quint-connect` pulls in as `team-core`'s dev dependency | - | [Crates and their rules](#crates-and-their-rules) |
| T716 Q3 | A successor that meets a fresh lease its draining predecessor still holds retries until the release, never treating the refusal as final, and takes only then or by a steal on Daniel's terminal | - | [The engine and its processes](#the-engine-and-its-processes) |
| T716 Q4 | A take refuses a ledger that does not extend the lease's anchor, and only `team lease take --accept-ledger`, typed on Daniel's terminal, passes it, as a `ledger-accepted` line | - | [The record](#the-record) |
| T716 Q5 | macOS workers run on the text guards alone until step 8 researches and decides their confinement; T781 Q2 moved the start before step 8, and Q1 decided the confinement | - | [Ports and adapters](#ports-and-adapters) |
| T716 Q6 | Two sittings at the Mac: T258's drills once step 7's phase 1 merges, then step 7's after step 3's phase 2 and its cutover | - | [The order of work](#the-order-of-work) |
| T716 q11 | `ledger-accepted` lines carry the reserved task id `team`, a `TaskId` of its own that the ledger contract allows on `ledger-accepted`, `item-numbered`, `inbox-posted`, the proposal kinds but `proposal-opened`, and the effect, item and word kinds alone and every task reader skips | - | [The record](#the-record) |
| T716 q3-fence | Every read that finds the lease lost fences the machine at once, not only a renew or the probe | - | [ADR 0018](adr/0018-a-machine-fences-at-once-on-a-lost-reading.md) |
| T716 team-guard | `team-guard` is a library crate, run as `team guard`, a subcommand of the `team` binary, and not a binary of its own | - | [ADR 0016](adr/0016-team-guard-is-a-library-run-as-team-guard.md) |
| T734 | `teamd` runs the heartbeat at wall-clock five-minute marks waited for on a monotonic clock, each mark an alive notice to the service manager; its service is restarted by `SIGTERM` when marks stop for 15 minutes (macOS: `teamd`'s own stall guard) and when its process does not run the built file, told by device and inode | - | [The engine and its processes](#the-engine-and-its-processes) |
| T737 | `team-cli` depends on `harness-claude-code`, and finding a program on `PATH` is a Platform operation in both adapters and the fake | - | [Ports and adapters](#ports-and-adapters) |
| T738 Q1 | `team-current` keeps only `next` and `watch` until step 5's attention items, and refuses an ask or an owe, which are requests | - | [The machines](#the-machines) |
| T738 Q2 | The ledger holds a proposal's state, fields and the sha256 of its body, and the body is a write-once file named by that hash, written only by `teamd` | - | [ADR 0030](adr/0030-a-proposals-body-lives-in-a-write-once-file-named-by-its-hash.md) |
| T738 Q3 | `agent-team-door-discord` is a user service of its own, with its own token, installed and restarted by `teamd service ensure` and `team-merge` without asking | - | [The engine and its processes](#the-engine-and-its-processes) |
| T738 Q4 | An edited message voids every word | - | [Authority](#authority) |
| T738 Q5 | `team-merge` reads its words at every merge, through the verifier, until step 5 | - | [Authority](#authority) |
| T738 Q6 | A finding the triage has not reached 14 days after its review expires, listed once in the next architecture review's digest | - | [The machines](#the-machines) |
| T738 Q7 | A proposed proposal not approved in 30 days expires; an approved one never does | - | [The machines](#the-machines) |
| T738 Q8 | The coordinator approves memory facts at the close | - | [The machines](#the-machines) |
| T738 f8 | An opened proposal may be dropped only once the task that opened it closed with no whole merge | - | [The machines](#the-machines) |
| T738 spec | Step 4's crate, `door-discord`, and its dependencies `hyper-rustls`, `rustls`, `rustls-native-certs` and `getrandom` | - | [Crates and their rules](#crates-and-their-rules) |
| T738 door-jobs | `teamd` never calls a door: a door takes its jobs from the event stream, and a word counts only as the door read it back | - | [ADR 0021](adr/0021-teamd-never-calls-a-door.md) |
| T763 spec | The comment checker's crate, `comment-check`, and its dependencies | - | [Crates and their rules](#crates-and-their-rules) |
| T764 design | Toolkits and playbooks are data: a toolkit's manifest, access as grants apart from toolkits, a request for either, and a playbook whose run is a task with its steps as checkpoints and effects | - | [After the core](#after-the-core) |
| T764 Q1 | A project's `toolkits` is its default set, not an allow list that needs Daniel's yes, and any other toolkit is loaded on the coordinator's recorded approval | - | [After the core](#after-the-core) |
| T764 Q2 | Every production grant stays per launch, on one of Daniel's messages at most an hour old | - | [After the core](#after-the-core) |
| T764 Q3 | A planner or a builder that asks for a production grant gets an ops session for its task, never the access itself | - | [After the core](#after-the-core) |
| T764 Q4 | A playbook's run has a new role, `runner`, not a builder with a playbook brief | - | [After the core](#after-the-core) |
| T764 Q5 | A playbook's triggers are a word and a schedule; event triggers come later | - | [After the core](#after-the-core) |
| T764 Q6 | A playbook is `playbook.toml` beside `playbook.md`, not one Markdown file with a front matter | - | [After the core](#after-the-core) |
| T764 Q7 | A playbook's data file is a guarded path, and its prose merges on the default word | - | [After the core](#after-the-core) |
| T764 Q8 | Conventioner's release is the first playbook, then a production backfill and a dependency update, then onboarding a project; the retro, the digest, a lease move and worker recovery stay as they are | - | [After the core](#after-the-core) |
| T767 Q1 | Only the handlers whose mistakes cannot be undone wait for a confirmation before they act (the merge, the close's deletion of branches and worktrees, a launch's admission), until a count of clean runs; the rest act from the day they land | H1 rules' 'acts alone after a clean week' | [The engine's handlers](#the-engines-handlers) |
| T767 Q2 | A research task names where each rule of the shell-reading guards lives after step 8 (the kernel, a removed capability, a typed verb `teamd` checks or a broker on structured input), with T657's injection corpus as its test data; its verbs are 5c's and 5d's to build | - | [The order of work](#the-order-of-work) |
| T767 Q3 | A judgment or a conversation session writes only named text roots of the team home, and reaches everything else through its role's verbs | - | [Authority](#authority) |
| T767 Q4 | A ticket's identity includes its text: each ticket file is hashed at the plan's approval, and the engine opens an attention item for a done ticket whose file changed, never undoing it by itself | - | [The order of work](#the-order-of-work) |
| T767 Q5 | The engine launches one ticket's builder at most three times, then the coordinator's `recover-worker` judgment takes it | - | [The order of work](#the-order-of-work) |
| T767 Q6 | The tiers do not move to Cedar, unless they outgrow a `match` | - | [Authority](#authority) |
| T767 Q7 | The gate gets no port of its own: 5d's plan says how it is reached through the Vcs port, as a git remote and a status read | - | [The order of work](#the-order-of-work) |
| T767 Q8 | A bash change that is kept and adds behaviour has a requirement row, and a sub-step's scripts are frozen from its plan's approval but for a defect that loses work or hides a red check | H329's "with no bash fix", for such a defect | [The order of work](#the-order-of-work) |
| T767 Q9 | That the core names no OS, harness, door or host means no behaviour keyed on an adapter; the rendering moves to the door at step 6, the harness's words and the PR addresses at step 5 | - | [Crates and their rules](#crates-and-their-rules) |
| T767 Q10 | Daniel's verified message and file transfer are step 6's, and a session's stream and signed actions come with the interfaces after the core | H178 req's "from the start", for those four | [Ports and adapters](#ports-and-adapters) |
| T767 Q13 | `team lease take --steal --accept-ledger` takes a lost holder's lease on a ledger that does not extend the anchor, on the holder's name and then the line count typed on Daniel's terminal | - | [The record](#the-record) |
| T767 Q14 | `teamd`'s gate posts nothing while it cannot tell who holds the lease, but passes while the last read of origin failed, whatever the cause | - | [The engine and its processes](#the-engine-and-its-processes) |
| T767 Q15 | A machine judges a lease stale from its own readings, never from the holder's clock | - | [ADR 0028](adr/0028-a-machine-judges-a-lease-stale-from-its-own-readings.md) |
| T767 Q16 | `teamd` refuses the lease's writing verbs to a process under a launch, by the caller's ancestry, until sessions hold tokens | - | [Authority](#authority) |
| T767 Q18 | The bash suite runs each night on the MacBook while it holds the team, and its failures are an item for the coordinator | T370 d1's "No macOS test run on a Mac" | [Verification](#verification) |
| T767 Q19 | The open `Unknown` kind becomes a closed legacy kind naming the two historical kinds | - | [The order of work](#the-order-of-work) |
| T767 Q23 | A lease this machine released keeps passing the fence guard until step 7's phase 3 reworks the handoff | - | [The order of work](#the-order-of-work) |
| T767 Q24 | The drill is step 5's, beside the health probes | - | [The order of work](#the-order-of-work) |
| T767 Q25 | With `teamd` down, `team` reads the records through a `teamd` one-shot, which keeps one replay | - | [The order of work](#the-order-of-work) |
| T767 Q26 | The team's session id is built with the launch | - | [The order of work](#the-order-of-work) |
| T767 Q27 | The launch's rendered config and the search reminder hook join the Harness trait, its fake and its suite, at step 5c, before a second harness | - | [The order of work](#the-order-of-work) |
| T767 Q29 | A client's answered error is a type of its own, and the schema lists the reason ids as an enum | - | [Ports and adapters](#ports-and-adapters) |
| T767 Q31 | The workspace is unix-only until Windows is planned, with `teamd`'s `main.rs` as its one composition root | - | [ADR 0029](adr/0029-the-workspace-is-unix-only-until-windows-is-planned.md) |
| T767 Q33 | The lease's module is split into files after the drills, and the fence's verdict moves to `team-guard` at step 8 | - | [The order of work](#the-order-of-work) |
| T767 Q34 | A Discord id becomes a type of its own in the door at step 6 | - | [The order of work](#the-order-of-work) |
| T767 Q35 | The binary keeps the name `teamd` until step 8, and is called by its absolute path | - | [The order of work](#the-order-of-work) |
| T768 handlers | The engine's handlers are level-triggered rules over the read model, and an action is an ordered list of effects and recorded waits under one id | - | [ADR 0025](adr/0025-the-engines-handlers-are-level-triggered-rules.md) |
| T768 Q1 | The kernel bounds what a session runs, and a harness's file tools that run outside the domain are bounded by a check of their structured paths | - | [ADR 0026](adr/0026-the-kernel-bounds-what-a-session-runs.md) |
| T768 confinement | A session's process is its harness's own: Platform adopts it into a limit and gives its shell a confinement as a wrapper program, and each harness reports whether the session's process and its file tools are confined | - | [Ports and adapters](#ports-and-adapters) |
| T779 Q1, T779 Q2, T779 Q3 | No session holds a GitHub login, step 8 needs Linux 7.1 or later, and what a session sends out over the network is a known gap at step 8 | T648 Q1's "eighteen sections"; H322's walk of the peer's parents, on Linux from step 5 | [What the kernel cannot hold](#what-the-kernel-cannot-hold) |
| T782 spec | The fetchers' crates, `team-fetch` and `fetch-sites`, and the dependency `url` | - | [Crates and their rules](#crates-and-their-rules) |
| T781 Q1 | A macOS session is confined by Seatbelt (`/usr/bin/sandbox-exec`), entered by the wrapper Linux uses and from the same write sets, with Apple's deprecating it accepted and a Linux VM the fallback should the drill fail or Apple remove it | - | [Ports and adapters](#ports-and-adapters) |
| T781 Q2 | The Seatbelt backend in `bin/lib/confine.py` starts before step 8, off on each Mac until its drill and load check pass there | T716 Q5's wait for step 8 | [Ports and adapters](#ports-and-adapters) |
| T781 Q3 | A macOS host without a hard memory limit is accepted: admission, Docker Desktop's own cap and, from step 8, a watcher hold, and the gap is stated here | - | [Ports and adapters](#ports-and-adapters) |
| T782 Q2 | yt-dlp updates itself from its signed releases, inside the sandbox | - | [Ports and adapters](#ports-and-adapters) |
| T785 | A Linux session's whole process enters its domain through Claude Code's launcher at step 8a, and the file tools' path check stays beside it | - | [Ports and adapters](#ports-and-adapters) |
| T802 | A start, restart or ensure of `teamd`'s service returns once that service's own process answers on its socket, through one wait in the core on both systems | - | [The engine and its processes](#the-engine-and-its-processes) |
| T809 spec | An act's key is on its ledger line, and a post that may have gone is never posted again | - | [Effects and failure](#effects-and-failure) |
| T812 spec | An image leaves a fetch's sandbox as raw pixels, and the dependency `png` | - | [ADR 2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels](adr/2026-12-14-an-image-leaves-a-fetchs-sandbox-as-raw-pixels.md) |
| T815 | The workspace's lints deny every panic they can see outside a test, indexing, slicing and `unreachable!` included, and a release build panics on an arithmetic overflow | - | [Crates and their rules](#crates-and-their-rules) |
| T830 Q1 | The consultant's definition and the consult skill are code, under `claude/`, which `team-config apply` installs with `models.toml`'s model | - | [ADR 2026-12-15-a-recommendation-reaches-daniel-only-with-a-consult](adr/2026-12-15-a-recommendation-reaches-daniel-only-with-a-consult.md) |
| T895 d1 | A task's path is one row of the lifecycle table, and every reader of a path reads that row | - | [The machines](#the-machines) |
| T895 d2 | A proof doc is judged by `team_model::proof`, and the merge gate reads its audit through the existing `consult_list` verb | - | [Ports and adapters](#ports-and-adapters) |
| T895 Q1 | Each proof is a file under the project's `docs/proofs/`, in its own repository | - | [ADR 2026-12-17-an-optimize-task-ends-in-an-audited-written-proof](adr/2026-12-17-an-optimize-task-ends-in-an-audited-written-proof.md) |
| T895 Q2 | An optimize proof's audit is a consult bound to the proof's blob, and an audit that holds merges on the default word, where a split or reversed one goes to Daniel | - | [ADR 2026-12-17-an-optimize-task-ends-in-an-audited-written-proof](adr/2026-12-17-an-optimize-task-ends-in-an-audited-written-proof.md) |
| T895 Q3 | An optimize task opens only on a message of Daniel's, read back from Discord | - | [ADR 2026-12-17-an-optimize-task-ends-in-an-audited-written-proof](adr/2026-12-17-an-optimize-task-ends-in-an-audited-written-proof.md) |
| T919 | CodeGraph's built-in server runs CodeGraph per call, a sync and then an explore, so no session holds a CodeGraph process between calls | - | superseded |
| T938 Q1 | `teamd` posts the inbox's list in `#coordinator` itself at most once an hour, when a PR ready to merge at a head the last list post, the digest's included, did not show has joined it | - | superseded |
| T955 Q1 | A worker takes a standing way of `sops/denials.md` itself and reports it, as it takes a hook's named way | - | [What the kernel cannot hold](#what-the-kernel-cannot-hold) |
| T955 Q2 | The word that merges a head runs that head's own listed pre-merge checks, through `team-merge` | - | [Authority](#authority) |
| T955 Q3 | A pre-merge check runs with the owner's environment only under Daniel's per-head word, and with a cleaned one with a fresh home under the default word | - | superseded |
| T938 Q3 | Under a per-head word too, a pre-merge check runs with the cleaned environment on a head that adds more than clean merges of the base to the one the word names, a carried word's among them | - | superseded |
| T1004 | The team runs in an OS account of its own on each host, one that is no administrator, with a Docker of its own on Linux, and it enters and leaves that account by a lease handoff | - | [ADR 2026-12-23-the-team-runs-in-an-os-account-of-its-own](adr/2026-12-23-the-team-runs-in-an-os-account-of-its-own.md) |
| T1010 Q1 | A merge word, a plan approval or a script's yes typed in the coordinator's session is a request that Daniel confirms in a door; "hand off" typed there counts by itself | H1 d7's "never from a turn typed into a session", for "hand off" | [Authority](#authority) |
| T1011 Q1 | Each memory review decides its project's waiting rules, due by their own age | T738 Q8 | [The machines](#the-machines) |
| T1011 Q2 | A memory of Daniel's word changes only on their answer, or is retired at the end their own words named | - | [The machines](#the-machines) |
| T1011 Q3 | A memory is re-read every 14 days, a bound on how long a stale one stays in force, with 30 days the fallback if the first reviews run late | - | [The machines](#the-machines) |
| T1034 verdict | The doc takes of built code only what another part relies on, and names no task or done step that added a thing | - | [How it is kept](#how-it-is-kept) |
| T1093 | A PR merges by itself once its gates pass, on every project and path, and no merge reads a merge word of Daniel's | T938 Q3, T955 Q3, and for the merge words H262 Q4, T764 Q7, T895 Q2, T938 Q1 and T1010 Q1 | [ADR 2026-12-27-a-pull-request-merges-once-its-gates-pass](adr/2026-12-27-a-pull-request-merges-once-its-gates-pass.md) |
| T1093 guard-review | A guarded change merges only once a second, fresh reviewer has passed the same head | - | [ADR 2026-12-29-a-guarded-change-needs-a-second-reviewer](adr/2026-12-29-a-guarded-change-needs-a-second-reviewer.md) |
| T1184 | A file outside the approved scope merges with no ask when the review that stands for the head confirms that the change needs it | T1093, for the scope gate alone | [ADR 2026-12-29-a-reviewer-confirms-a-file-outside-the-scope](adr/2026-12-29-a-reviewer-confirms-a-file-outside-the-scope.md) |
| T1043 Q5 | Daniel's preferences are one record in the team home, a section per topic, each entry marked with the projects it covers | - | [ADR 2026-12-25-daniels-preferences-are-one-record-entered-only-on-their-yes](adr/2026-12-25-daniels-preferences-are-one-record-entered-only-on-their-yes.md) |
| T1043 Q6 | An agent proposes a preference with the words of Daniel's it rests on, and it goes in or changes only on their yes | - | [ADR 2026-12-25-daniels-preferences-are-one-record-entered-only-on-their-yes](adr/2026-12-25-daniels-preferences-are-one-record-entered-only-on-their-yes.md) |
| T1113 Q1 | A queue audit comes due each week, after the allowance's reset | - | [The machines](#the-machines) |
| T1113 Q2 | Each queue audit reads every item in full, none skipped as unchanged, with no limit on its cost, which the audit's ask and closing post give | - | [The machines](#the-machines) |
| T1125 Q1 | The notes look drops a note by itself only within stated limits, never a fault a user would hit, a false statement in a doc or a test that misses its fault, and Daniel sees each drop and can call it back | - | [ADR 2026-12-27-plain-notes-wait-for-one-weekly-sorting](adr/2026-12-27-plain-notes-wait-for-one-weekly-sorting.md) |
| T1125 Q2 | A notes look reads every waiting note, and tells the number of notes and the cost | - | [ADR 2026-12-27-plain-notes-wait-for-one-weekly-sorting](adr/2026-12-27-plain-notes-wait-for-one-weekly-sorting.md) |
| T1125 Q3 | A search of the whole code starts by itself as far as a plan, at most one a look, and Daniel approves the plan before anything is fixed | - | [ADR 2026-12-27-plain-notes-wait-for-one-weekly-sorting](adr/2026-12-27-plain-notes-wait-for-one-weekly-sorting.md) |
| T1148 Q1 | A launcher of the team's, named by the gate's `agent_path_override`, puts the kernel limits on a gate agent and refuses to start it without them | - | [The gate's agents](#the-gates-agents) |
| T1148 Q2 | A project's commands that the gate runs itself go through the same launcher, by one setting of the fork's read from the machine's gate config alone | - | [The gate's agents](#the-gates-agents) |
| T1148 Q3 | A gate run writes its own places alone, and in the gate's repository the four directories a commit writes | - | [The gate's agents](#the-gates-agents) |
| T1148 Q4 | The gate's Claude has a folder and a browser login of its own, and `~/.claude` is closed to it | - | [The gate's agents](#the-gates-agents) |
| T1148 Q5 | A gate agent reads a named list alone, and gets no GitHub login | - | [The gate's agents](#the-gates-agents) |
| T1148 Q6 | Docker's and every other broker's socket is closed to a gate agent, a container comes through `teamd`'s `stack` verb, and the network stays open | - | [The gate's agents](#the-gates-agents) |
| T1148 Q7 | On Linux the gate's instructions, cut, and a list of tools stay, and its command guard and deny rules go once a drill shows the kernel refusing what each guarded | - | [The gate's agents](#the-gates-agents) |
| T1148 Q8 | The gate's limits start with the writes on `confine.py`, step 5c brings the rest in Rust, and the text guards stay until step 8a | - | [The gate's agents](#the-gates-agents) |
| T1149 d1 | A client waits for a verb's answer while `teamd` answers, not for a sum of the engine's steps | - | [ADR 2026-12-28-a-client-waits-while-teamd-answers](adr/2026-12-28-a-client-waits-while-teamd-answers.md) |
| T1149 d2 | The verbs table gives each verb its name, its route and who may call it | - | [Authority](#authority) |

<!-- /data: decisions -->
