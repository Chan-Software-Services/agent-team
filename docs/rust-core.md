# The Rust core: design and port map

The team's core (the scripts in `bin/`, their library and their hooks) is being ported to Rust, step by step.
This doc is the one place that says what the core is, how its parts agree and where each part of today's team lands.
It states the design in the present tense, and what was decided when is in the [decisions index](#decisions-index).

## How it is kept

- The prose is written by hand (H178).
- A table that restates data sits between a pair of markers and is data, not prose: `<!-- data: <name> -->` before it and `<!-- /data: <name> -->` after it, each on its own line (T648 Q1).
  The marked tables are `steps`, `retired-names`, `machines`, `port-map-commands`, `port-map-hooks`, `port-map-library`, `port-map-kinds`, `port-map-new-kinds`, `port-map-records` and `decisions`.
  Each is written by hand until its generator exists, and is then generated from its source and held by a drift check (H262 Q2).
- A decision is cited once, at the statement it decides, as its id in parentheses, and the [decisions index](#decisions-index) says what each id is, what it supersedes and the section it lands in (H271 Q2).
  An id names a hand-off or a task in the team home; the records themselves never come here.
- An agent-team spec has a `## Rust core` section (`team-tickets --check` refuses one without it): where the change lands (crate, seam, config) and the lines of this doc it adds or changes, a sentence of a section or a row of a table, or `none`.
- A PR that adds, renames or removes a `bin/` script, a ledger event kind or a config file changes its row in the [port map](#the-port-map) in the same PR; the reviewer checks that the spec's section, this doc and the change agree.
- A step of the port reads this doc first; when it replaces a script, it deletes the bash and the script's row together, and the crate's own docs take over.
- The design sections bind a step; the crate names, the port map's rows and each statement a section marks as a proposal are proposals, which the step that reaches one confirms or changes in its own PR.
- A choice still open is listed under [Open](#open) with the step that needs it and who decides, and is never written as decided.
- `tests/rust-core-doc.bats` holds the doc to four rules: no retired name outside the glossary's table and the decisions index; every decision of the index lands in one section that exists and is cited there and nowhere else, and every citation is in the index; every port's subsection has the template's seven parts; and each step needs earlier steps only (T648 Q8).

Sources, each a path in the team home, which this doc summarises and never replaces:

- The consolidation design, `assistant/handoffs/H1.md`.
- Step 1's plan, `tasks/T370/plan.md`.
- The agreed shape, `assistant/research/2026-11-27-assistants-learnings-agreed-shape.md`.
- The formalizing report, `assistant/research/2026-11-28-formalizing-rules-and-decisions.md`.
- The harness reports, `assistant/research/2026-11-29-harness-lock-in-and-seams.md` and `assistant/research/2026-11-29-opencode-corollaries.md`.
- The interface notes, `assistant/research/2026-11-23-agent-team-interfaces.md` and `assistant/research/2026-11-23-interfaces-requirements.md`.
- The consolidation review, `assistant/research/2026-11-29-rust-core-consolidation-review.md`.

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
The core is Rust; the MCP servers and toolkits stay in JavaScript (`servers/`, `toolkits/`), and the vendored tools, the role prompts, the templates and the SOPs stay as they are, being text (H1 d2).

Daniel and the coordinator get fewer and more specific asks from it, each with its exact target, and silence when nothing needs them.
Nobody pastes a worker's message, re-arms a watch or carries a rule in memory.

## Principles

Every decision of the core passes these seven principles, and a proposal that fails one is changed, or the principle is, by Daniel (H271 Q1).

| Principle | Says | Rules out |
| - | - | - |
| P1, one log | The ledger is the only truth; every other store is a projection replay rebuilds, or a metric declared outside the truth | A second log, a state file that cannot be rebuilt, a second writer |
| P2, typed machines | Every stateful thing is a typed machine, stored or derived, checked by the engine on every append and by replay | State inferred differently by each reader, a transition no table allows |
| P3, a port for every outside system | Each outside system is behind a port with adapters and a fake; the core and the model never name an OS, a harness, a door or a host | An event kind or a field named for one product, a command that asks which system it runs on |
| P4, authority is verified, never granted | Only Daniel's attested words grant; every other mechanism can only narrow | A model, a door, a button or a session that grants |
| P5, effects are claimed and settled | Every outside effect has a claim before, a settle after and a way to reconcile, under an idempotency key | An action whose crash leaves nobody knowing whether it happened |
| P6, each rule is stated once | A rule or a decision has one home and every other mention cites it; a table that can be generated is | A restated decision, a hand-kept copy of data |
| P7, confinement is the boundary | Guards and deny rules are a speed bump; what a session can reach is what its confinement lets it reach | A guarantee that rests on reading a shell command's text |

## Glossary

Each concept has one name, and the domain's words are H1's (H1 d9).

| Term | What it is |
| - | - |
| Project | A repository the team works on, with its base and how it delivers |
| Proposal | Work someone thinks should happen, not yet started; proposed, approved, opened, dropped or expired |
| Task | Work that was started, with a goal and an end; its kind is its workspace and its deliverable |
| Workspace | Where a task's work happens: a git worktree is one kind, a scratch directory another |
| Deliverable | What ends a task, each kind with its own check: a PR merged, a report filed, an answer relayed, a decision recorded, an outside effect done |
| Outline | The coordinator's short statement of a task when it opens it, `plan.md` today (H1 d10) |
| Plan | A build task's spec and tickets, in versions; an approval names a version |
| Ticket | One unit of building in a plan, with what it waits for |
| Brief | What one session is started with |
| Session | One run of a model in a role, by a brief, of one of three kinds (judgment, work, conversation); it has a team session id, and its harness's own id is an attribute |
| Report | A work session's typed message to the engine (done, a PR, a question, blocked), which the engine checks before it records the fact |
| Item | Something that waits on someone, of one of four kinds with one lifecycle: a request, an attention item, a notice or a hand-off |
| Request | An item that waits on Daniel: a question, an approval, a manual step, a pick, a permission request |
| Attention item | An item that waits on a judgment session |
| Notice | An item that tells Daniel of a standing problem |
| Hand-off | An item between the assistant and the coordinator |
| The inbox | What waits on Daniel, a view of the open requests |
| The queue | The task queue, the proposals approved and not yet opened |
| Word | A message of Daniel's, as written, with its source; it answers a request or grants an action |
| Attestation | What a word carries so the core can verify it: its target, its validity rule and a reference to its source |
| Finding | One point of a review, with its kind, its scope and what became of it |
| Wait | Why a task is not moving, naming the thing awaited |
| Effect | Something the core does outside itself: a push, a merge, a post, a launch |
| Claim | The event that says an effect is about to be tried; its **settle** says how it ended |
| Tier | How freely an action may be taken: free, approve each time, or banned even when approved |
| Taint | A mark on a session that has read outside text, which narrows what it may do |
| Guard | A check run before a tool call or a git operation, which can refuse it |
| Seam | Where the core meets something outside it |
| Port | A seam inside the process: a trait the core calls, with adapters and a fake |
| Adapter | One implementation of a port, for one outside system |
| The API | The seam between processes, `team-api`, which the `team` command and every door use |
| Door | A separate process on the API that renders asks and notices to Daniel, collects their words and carries conversation to a session |
| Harness | The program a model session runs in, Claude Code or OpenCode |
| Lease | The record that says which machine holds the team, with its **epoch**; the **fence** is what stops a machine that no longer holds it |
| Lease handoff | Moving the team from one machine to another |
| Principal | Who calls the API: Daniel through a door, Daniel's user at the command line, a session, a door, or `teamd` itself |

These names are retired, by decisions that [Ports and adapters](#ports-and-adapters) and [The machines](#the-machines) cite, each with the name to use in its place:

<!-- data: retired-names -->

| Retired | Use |
| - | - |
| interface seam | the API and its doors |
| interface adapter | door |
| `adapter-discord` | `door-discord` |
| `adapter-web` | `door-web` |
| `Notifier` | a notice, an item on the event stream |
| `AskPresenter` | a request, an item on the event stream |
| attention queue | attention items |
| `list_waiting` | `list_inbox` |
| two seams | the ports and the API |

<!-- /data: retired-names -->

Four senses of a word are retired too, while the word keeps its other meaning (T648 Q7):

- "Waiting" as a name for the inbox; a task's wait keeps the word.
- "Claim" for a worker's report.
- "Finding" for what a sweep or the reconciler finds, which is an attention item.
- "Handoff" for a hand-off between sessions; the lease handoff keeps it.

## The record

One ledger, `ledger.jsonl` in the team home, append-only, is the only truth; every other store is a projection that replay rebuilds or a metric declared outside the truth ([P1](#principles)).

Events are one closed enum in `team-model`, one variant per kind.
A schema for clients that are not Rust is generated from the enum, as `ledger-contract.json` is the contract today.
Every line carries a schema version from step 2's first event, `team-model` holds an upcaster from each old version to the current one, and the ledger is never rewritten (H271 Q4).
Lines written before step 2 carry none and read as version 0.
The kinds and fields named for Discord (`thread`, `interview-thread`, `walk-note`, `image-posted`, `image-retracted`, and the Discord fields of 22 kinds) are door-neutral from step 2: they are renamed in the enum, with upcasters from the old names, and each reference to a door's message or conversation is an opaque reference, the door's kind and its id (H273 Q13).

A proposal, which step 2 confirms (T648 gap8):
Every entity has a team id (a task, a ticket, a session, an item, an effect, a word), and an id from outside (a harness's session, a door's message, a PR) is an opaque reference with its adapter's kind, stored once, on the entity it belongs to.

Each line carries the hash of the line before it, and the first chained line carries the hash of the ledger's bytes before it, so nothing is rewritten.
A handoff or a checkpoint writes the last sequence number and the chain head into the lease, and a resuming `teamd` refuses a ledger that does not extend it (H259 r4).
The chain shows a rewrite or a deletion in the middle and, with the lease, a truncation; it does not stop a forged append, which only `teamd` being the only writer does, and no worker's credentials reaching the team home (H258).
Until step 7 the chain is unanchored ([The order of work](#the-order-of-work)).
There is one append path, and from step 3 `teamd` is the only writer ([Migration](#migration)).

Each side store becomes ledger events, a projection, a declared metric or text, but the lease, which is none of these (H272 Q9):

| Store | What it becomes |
| - | - |
| `sessions.jsonl` | Ledger events |
| `assistant/handoffs.jsonl` | Ledger events |
| `assistant/topics.jsonl` | Ledger events |
| `drills.jsonl` | Ledger events |
| `waiting.json` | A projection |
| `waiting.md` | A projection |
| `notices.json` | A projection |
| `level.jsonl` | A declared metric |
| `usage/` | A declared metric |
| `manual-steps.md` | Text |
| `memory/` | Text |
| The role prompts | Text |
| The lease | None of these, its own record ([The engine and its processes](#the-engine-and-its-processes)) |

The read models are the folds of the machines over the ledger, held in memory or in a store beside it, always rebuildable by replay; no command filters events itself.
If step 2 keeps its read model in SQLite, full-text search over the events' text is one more index (H259 r9).

## The machines

Every stateful thing is a typed machine in `team-model`, its states and allowed transitions as data or enums, tested the way `tests/lifecycle.bats` tests the lifecycle table; each is stored, its transitions being events, or derived on read from other events (H261).

The table gives each machine its states, whether it is stored or derived, where it is today and the step that builds it.
A proposal, which step 2 confirms (T648 Q4):

<!-- data: machines -->

| Machine | States | Stored or derived | Today | Step |
| - | - | - | - | - |
| Task lifecycle | The statuses and phases of the lifecycle table, with its park causes | Stored | `bin/lib/lifecycle.json`, `bin/lib/ledger.jq` | 2 |
| Plan | Drafted, approved, withdrawn, replaced by a later version | Stored | `plan-approved` and its withdrawal | 2 |
| Ticket | Blocked, waiting, ready, running, done | Derived, from the plan's files, the launches and `ticket-done` | `bin/team-tickets` | 5 |
| Proposal | Proposed, approved, opened, dropped, expired | Stored; its readiness in the queue (waiting, ready, taken) derived | Queue files and `bin/lib/queue.jq`, derived on every read | 4 |
| Item (request, attention item, notice, hand-off) | Opened, surfaced, reminded, answered or expired, closed | Stored | `asked` and `answered`, `bin/lib/notice.jq`, `team-sweep`'s findings, `team-assistant`, `team-current` | 4 to 6 |
| Finding | Sent back, kept as a proposal, let go, expired | Stored | A review's notes | 4 |
| Effect | Claimed, settled; interrupted derived, a claim with no settle at a start or takeover | Stored | None | 2, 3, 5 |
| Word | Logged, voided, deferred | Stored | The message ids in events | 4 |
| Session | Its life (launched, resumed, stowed, ended) stored; its activity (busy, idle, stalled, waiting on a permission) derived | Both | `launch`, `sessions.jsonl`, the rules of `team-sweep` | 3 |
| Drill | Run, with its verdict; due derived | Stored | `drills.jsonl`, `bin/lib/drills.jq` | 7 |
| Health problem | Raised, alerting after a count of runs or a time, cleared | Derived, from each probe run and the machine's record of the last one; outside the ledger | `bin/lib/health.jq` | 3 |
| Lease and fence | Held or released, with its epoch; stale, lost, fenced, offline | Stored, in the lease's own record, outside the ledger | `bin/team-lease`, `team-timers`' offline and back steps | 7 |

<!-- /data: machines -->

Requests, attention items, notices and hand-offs are four kinds of one item with one lifecycle (opened, surfaced, reminded, answered or expired, closed) and per-kind data: who owes, who waits, a priority, an expiry, a target.
Current items retire into requests at step 4, and health problems stay their own machine, since nobody answers one (H273 Q11).

A proposal, which step 5 confirms:
An attention item and a notice are opened by a rule over the read model, as `team-sweep` derives its findings today, and `teamd` records each transition as an event under a stable key (the kind and the target), so an item's wait is measured and replayed.

What the core observes of a session, without asking it: its harness's list (state, harness id, start time), the time since its transcript was last written and the tool calls still running, its context size, a pending permission request, and whether its process tree is alive.

A workspace type and a deliverable type, each deliverable with its own check, are the route to work other than code, and a playbook's run fits them directly (H259 r10).

A memory proposal is a proposal of kind `fact` or `rule`; a `rule` is checked for whether a script or a hook could enforce it and becomes a ticket if one can; `MEMORY.md` has a size cap and is scanned for invisible Unicode (H259 r8).

## Authority

The rule is [P4](#principles): every grant is an attested word of Daniel's, and tiers, taint, guards and the judged check only narrow.
A permission answer from a door's button is a single-use attestation bound to its request, and an action in the banned tier no button approves (H272 Q8).

A proposal, which step 3 confirms (T648 Q3):
The principals are Daniel through a door; Daniel's own user at the command line; a session, by its kind, role and task; a door, by its token; and `teamd` itself.
One table in `team-model` says which verbs of the API each may call.
`teamd` issues a token per door and per session, never shared, and the socket's peer credentials say which local user spoke.
A work session has no socket: it reports through the team's MCP server, which writes typed reports into an outbox in its task directory that `teamd` reads ([Ports and adapters](#ports-and-adapters)).
A judgment or a conversation session calls the API with its own token, held to its role's verbs, and no session can give a word.

The authority policy, in whatever form it takes, is a guarded path, so a change to it needs Daniel's per-head word (H262 Q4).

The words that grant count only from a door, never from a turn typed into a session, and nothing a session says counts as one (H1 d7).
The command line carries none either, until confinement separates a session from Daniel's shell, since any process of Daniel's user can run it.

An `Attestation` carries its target and a validity rule, and no HMAC (H259 r2).
Each word has its own validity rule:

| Word | Validity rule |
| - | - |
| The merge word for a head | That exact head, or a head that adds only clean merges of the base to it |
| The default merge word, an approved plan | The plan's digest, with the PR inside its scope and off the guarded list |
| A plan approval | The plan's digest |
| A script's yes | Single use, bound to the approved bytes |
| The lease handoff and the steal | Single use |
| An ops link | Single use |
| A permission answer | Single use, bound to its request |
| An answer to a request | Bound to that request |

The reference to a word's source, opaque to the core, lives in its `Attestation`.
The door of its kind re-reads the source when the word is first logged and on a resume or a takeover, not before every action.
An edited or deleted source voids the word, and an unreachable door defers it, as an attention item with a priority, never voided and never passed unchecked (H259 r3).

Action tiers are one table in `team-model`, of three tiers: free, approve each time, and banned even when approved.
The table gathers today's scattered deny rules and hooks, and `team-guard` enforces it, for `teamd`'s own actions at step 5 and for sessions at step 8 (H259 r6).

Taint narrows and never escalates: a session that has read outside text keeps its work in its workspace but loses free-text posting and commenting, except through a typed command `teamd` checks (H259 r7).

A guard is `team-guard`, run by a harness's hook before a tool call with the guard input contract, and by git's hooks ([Ports and adapters](#ports-and-adapters)).
The outbound content scan of today's posting scripts becomes one of its checks, on `teamd`'s outbound commands (H256).

A model-judged check of tool calls stays, as Claude Code's auto mode is today (H267 Q4).
It runs in the harness's adapter, on a small fast model, on only the calls the allow and deny rules do not settle, at its accepted cost of about a million mostly cached input tokens for a worker session (H269 Q8).
Such a call is in the free tier unless narrowed: the check may deny it or turn it into a permission request to Daniel, and a judge that fails denies.
Passing a call grants nothing a rule or a tier refused.

Answering a session's pending permission request remotely is kept on every harness and door (H267 Q2).
A permission request is a request: it names the session and the call, shows in the inbox, and expires with the session's wait.
Daniel answers it through a door, as a message with Approve and Deny buttons, never through a harness's own web UI, a tunnel or a VPN (H269 Q7).
`teamd` delivers the answer through the harness port's answer-permission.

Four things are not taken (H259 not-taken):

- a model that grants or checks Daniel's words;
- single use for every word, which is wrong for the merge words;
- an HMAC on approvals, since before confinement any process of the same user reads the key and after it no worker reaches the ledger;
- a model fallback chain for the weekly allowance, since the allowance is shared across models and a cheaper model for one category is a `models.toml` line.

## Effects and failure

Every outside effect is one generic pair of events, `effect-claimed` and `effect-settled`, each with an effect key (kind, target, idempotency key), and every lifecycle action that moves into the engine claims first.
On a start or a takeover `teamd` first settles what it can check through the Vcs port, and only an effect it cannot check, a post in a door, becomes an attention item saying it was interrupted and may have happened (H259 r1).

A proposal, which step 2 confirms (T648 gap2):
One error type in `team-model` has four classes, each with its exit code:

| Class | Means | Exit | What the caller does |
| - | - | - | - |
| Refused | A rule said no | 1 | Nothing, it is final |
| Conflict | The state moved | 75 | Re-read and retry |
| Unavailable | Something outside is down, or `teamd` is | 75 | Retry later |
| Bug | The core broke its own rule | 70 | Stop, and a health problem is raised |

A malformed command line stays exit 2, the command line's alone.
The API carries the class and a typed reason, and the `team` command maps a class to its exit code in one place.

A proposal, which step 3 confirms:
An effect is retried only through its claim, under its idempotency key, so a retry is the same effect.
A ledger append is exactly once by its key.
The event stream to a door is at least once, and a door drops what it has seen by sequence number.
A notice is posted at least once, and a door may post it twice after a crash, which its claim's settle records.

## The engine and its processes

Five kinds of process make up the running team:

| Process | What it is | Lives |
| - | - | - |
| `teamd` | The engine, the only writer | One on the machine that holds the lease, a service the platform keeps running |
| `team` | The command line, a client of the API | One run per command; it reads the records itself only when `teamd` is down |
| A door | A client of the API with its own token | A separate process |
| A session | A model's run, started by `teamd` through a harness's adapter | Inside its confinement and limit |
| A guard | A check of one tool call | A short process a harness's hook starts for that call |

`teamd` is a service and not a broker: it holds no queue of its own, everything it knows is in the records, and stopping it loses nothing.

A proposal, which step 3 confirms (T648 gap4):
One writer task in `teamd` owns the log, and everything else reads snapshots.
An append is one write and one `fsync`, and a torn last line is cut at the start.
A start replays the ledger, checks the chain and runs the reconciler before it serves.
One `teamd` runs on a machine, held by a lock, apart from the lease between machines.
Nothing else writes when it is down, so a command then exits 75.

The platform gives only the primitive of a session: spawn a process tree in a confinement and a limit, signal it, reap it.
A harness's adapter owns how that harness's sessions map onto processes, one process per session for Claude Code.
`team-core` owns one typed session machine, keyed by a team session id that maps to the harness's own, and the task is the unit of confinement (H272 Q7).
On OpenCode one server runs per task and holds that task's sessions, so a task's limit and confinement stay as they are (H269 Q9).

A session's model and effort come from one config by its category, `models.toml`, the most specific line winning (H173).
A session lives for one brief and ends when it would wait on Daniel or on a merge; the next starts fresh from the records.

A judgment session wakes only on an attention item, read from the read model.
An item has a priority and can expire, and the items feed the digest and post nothing themselves.
A door may say Daniel is mid-conversation, which defers an item but never a merge-ready ping or a real blocker (H259 r5).
There are no standing team leads: the coordinator takes every attention item to begin with, then an item goes to a judgment session started with its project's rules and its task's facts.
How long an item waits, how many arrive per project a day and how often the coordinator compacts decide later (H1 d5).

The assistant is a conversation session; it starts researchers, never planners or builders (H1 d8).
On Daniel's word it starts a topic session for a long design or research conversation (H175).
The digest is posted three times a day from the records, and a ping is kept for what needs Daniel's answer and for real alerts (H176).
The digest's schedule is the clock port's ([Ports and adapters](#ports-and-adapters)).

Handoff between machines is a hard requirement, and macOS is a host (H1 d1).
The lease, the epoch and the fence are one module of `team-core`, one closed state type every command reads.
The lease is the one record outside the ledger, since it decides who may write the ledger, and it carries the chain head ([The record](#the-record)).
Until step 7 `teamd` reads the lease bash keeps and serves only while this machine holds it.

A proposal, which step 3 confirms (T648 gap7):
Diagnostics go to `teamd`'s log under the platform's state path, never into the ledger.
A health problem is derived from probes and events, `team-doctor`'s checks become probes `teamd` runs, and a problem Daniel must know of becomes a notice.

## Ports and adapters

The core keeps clean seams for the platform and for whatever the interface becomes, and there are two kinds of seam (H168).
A port is in the process: a trait `teamd` links, with adapters and a fake.
The API is between processes: the `team` command and every door are its clients.

### The template

Every port's subsection has these seven parts, each a bold label at the start of a list item, in this order: **Purpose**, **Operations**, **Adapters**, **The fake**, **The contract tests**, **The capabilities report**, **Known gaps** (H273 Q14).
The ports are Platform, Vcs, Harness, Clock and timers, Docker stacks, Model provider and quota, and Fetchers.
A port's fake and its one contract suite, which every adapter and the fake pass, live in the port's crate (T648 gap5).
The capabilities report is what an adapter says it cannot do, so a weaker adapter never passes silently.

### Platform

- **Purpose**: everything the operating system does for the team, so no command asks which system it runs on.
- **Operations**: the process primitive (spawn a process tree in a directory, an environment, a confinement and a limit; signal it; wait and reap it); confinement (file-system roots and denies); resource limits and the heavy-run lock; the service lifecycle of `teamd` (install, start, stop, status); the local socket, with the peer's credentials; paths (config, data, state, runtime, temp); secrets (a `SecretStore` over the OS keychain, with the 1Password restore as a separate provider); locks and file semantics (atomic append and rename, advisory locks, `fsync`, watching a file); the machine's readings (memory, load); and finding a program the team runs, such as Chrome.
- **Adapters**: Linux now (systemd user units and scopes, cgroups, Landlock, `/proc`); macOS at step 7 (launchd and its limits); Windows later, the trait naming its terms now.
- **The fake**: a process table and a file tree in a temporary directory, which records each spawn and enforces the roots it is given.
- **The contract tests**: an append is atomic and survives a kill; a lock excludes; a spawned tree is signalled and reaped whole; a confined process is refused outside its roots wherever the report says roots are enforced; the socket names its peer.
- **The capabilities report**: whether roots, denies and limits are enforced, and whether a service survives a logout.
- **Known gaps**: how a macOS worker is confined is open; the macOS adapter runs in no required check ([Verification](#verification)); Windows is not built.

### Vcs

- **Purpose**: git and GitHub, everything a script does by running `git` or `gh` or calling GitHub's API, on the worker login and the owner login.
- **Operations**: worktrees and branches; a head's ancestry and lineage; fetch and push; a PR with its checks, its reviews and the merge queue; the reviewer App's check; the checkpoint of the records; GitHub's rate limit and its cache.
- **Adapters**: `vcs-github` now; none other planned.
- **The fake**: bare repositories in a temporary directory and a scripted GitHub, as the bats suite's stubs are.
- **The contract tests**: a lineage that adds only clean merges is told from one that adds a commit; a push that is not a fast-forward is refused; a check's state on an exact head is read; an unreachable host is unavailable, never a pass.
- **The capabilities report**: which logins exist, whether the merge queue is on, whether the reviewer App is named.
- **Known gaps**: while GitHub is unreachable the team holds; a repository that moved owner answers under both names.

### Harness

- **Purpose**: one model harness's sessions behind the operations the team needs, so the team is poised to switch to better models and better harnesses without restriction (H266).
- **Operations**: the fourteen of this table.

| Operation | What it does |
| - | - |
| launch | Start a session in a directory with a role's prompt, settings, MCP servers, toolkits, model and effort, named and unattended, and return the team's session id |
| resume | Start a fresh session from the team's records, not the harness's |
| list | The live sessions, with name, state, harness id and start time |
| stop | End a session |
| remove | Drop a session's record |
| logs | Read a session's recent output |
| inject-context | Give a session the role prompt, the project's instructions and the first prompt |
| send | Put text into a running session's next turn |
| answer-permission | Answer a session's pending permission request |
| guard-tool-call | Render the harness's pre-tool event into the guard input contract, and the guard's refusal into the harness's block |
| read-transcript | Read the session's usage records and its running tool calls |
| render-config | Write permissions, MCP servers, skills, toolkits and subagents in the harness's own format |
| records | Say where a session's own files live, to fence and to purge |
| compaction | Hold or schedule a compaction |

The plan's usage windows are the provider port's, not the harness's.

The guard input contract is the team's own documented format: `tool_name`, `tool_input`, `cwd`, `session_id` and `hook_event_name`, with the role and the task in the environment.
Each harness's hook entry is an adapter of it, as `bin/lib/opencode-guard.js` already is.

The usage record, `usage/<machine>/<day>.jsonl`, is the neutral form of read-transcript: each harness needs a parser into it, and nothing downstream changes.

Messaging is a team MCP server every session has: a session reports to the engine or to a session by name, and lists the team's sessions.
Its delivery is the adapter's send, so the model's habit of reporting to the coordinator holds on every harness.

- **Adapters**: `harness-claude-code` now, one process per session; `harness-opencode` after the core, one server per task; the gate already runs OpenCode behind `opencode-guard.js`.
- **The fake**: scripted sessions that take a launch, answer a list and replay a transcript.
- **The contract tests**: every operation, and with them the guard contract (a refusal blocks the call, and a guard that fails or hangs blocks it) and a permission answer reaching its request and no other.
- **The capabilities report**: whether a pending permission can be answered from outside, whether a compaction can be held, whether the pre-tool hook covers every tool, whether a session is its own process, whether text can be sent to an idle session.
- **Known gaps**: what a switch from Claude Code loses outright: auto mode's classifier, which the judged check stands in for; Remote Control and the claude.ai session view, whose one kept use is the permission answer; the Discord channel plugin, until `door-discord` carries conversation; the subscription's quota windows and their economics; auto memory's writing; `claude plugin eval` for the skills' evals; a pre-compaction hold a hook can block.
  Guard coverage differs per harness, so confinement stays the boundary.
  On Claude Code nothing but the channel plugin and its own cross-session message puts text into an idle session.

### Clock and timers

- **Purpose**: time and schedules, so every machine with an expiry and every timer is testable.
- **Operations**: the time now; a wait until an instant; a schedule given as an IANA zone and local times, one line Daniel changes (H177); a monotonic time for timeouts.
- **Adapters**: the system clock now.
- **The fake**: a clock a test moves, as the `TEAM_*_NOW` seams do for the bash scripts.
- **The contract tests**: a schedule's next instants in its zone across a daylight-saving change; an expiry that falls due exactly once.
- **The capabilities report**: none; every clock does all of it.
- **Known gaps**: a wall clock that jumps; the fake moves no file's times.

### Docker stacks

- **Purpose**: a task's Docker stacks, so the engine names no container runtime.
- **Operations**: bring a stack up, seed it, stop it and take it down; its sizes; its labels and owner class; the idle sweep and the reaper.
- **Adapters**: `stacks-docker` now.
- **The fake**: stacks as records, as the opt-in stub `docker` of the bats suite is.
- **The contract tests**: a stack is admitted against the level's budget; a stack with no live owner is reaped, and another task's is never touched.
- **The capabilities report**: whether a daemon answers.
- **Known gaps**: a container started outside Compose is never reaped.

### Model provider and quota

- **Purpose**: who serves the models and what the plan allows, so admission and pacing name no provider.
- **Operations**: the models and their prices; the plan's usage windows, or a spend budget; the price of a usage record.
- **Adapters**: `provider-anthropic` now, the subscription's five-hour and weekly windows, read through Claude Code's own usage request and status line; a spend budget on an API key later, if Daniel names one.
- **The fake**: windows a test sets.
- **The contract tests**: a window past its limit refuses a launch; a reading that cannot be had is unavailable, never a pass.
- **The capabilities report**: whether windows exist or only spend, and how fresh a reading is.
- **Known gaps**: the usage request is Claude Code's private interface and may change in any release.

### Fetchers

- **Purpose**: the content behind a link Daniel shares, by its kind, so the link inbox names no site or tool.
- **Operations**: fetch one link into text and a short record, sandboxed, with no login anywhere.
- **Adapters**: none yet; they are built with the link inbox, after the core, one per kind, and differ by OS where the tools do.
- **The fake**: canned pages.
- **The contract tests**: fetched content is data and never runs; a fetch that needs a login is refused.
- **The capabilities report**: which kinds this machine can fetch.
- **Known gaps**: a site that cannot be fetched without a login, for which Daniel pastes the text.

### The API and its doors

`teamd` is the only writer; the `team` command and every door are clients of its API and hold no state.
Daniel talks to sessions, by any door that reaches them, and no one has to address the engine (H1 d6).

The door is the one human-facing concept: a separate process on the API that renders asks and notices, collects attested words and carries conversation to a session through `send_to_session`, which `teamd` delivers through the harness port's send (H272 Q6).
Discord stays the door, behind the API, one door among possible others: `door-discord` now, `door-web` later (H267 Q1).
Today's door is the Discord channel plugin inside the coordinator's and the assistant's sessions, with the bash scripts that post and read back; `door-discord` retires both, its first half at step 4 and its second at step 6.

The API has a command side and an event side.
The command side is typed requests with typed refusals: `answer_ask`, `approve_plan`, `give_merge_word`, `withdraw_approval`, `hand_off_lease`, `answer_permission`, `status`, `list_inbox`, `send_to_session` and the task verbs.
The event side is a resumable stream by sequence number.
A notice and a request are typed items on that stream, which each door renders in its own way: buttons in Discord, a numbered list at the command line, a card in a web app (H273 Q10).
A door attests only what its own kind can read back, and never grants ([Authority](#authority)).

Transport is HTTP and JSON with Server-Sent Events over a Unix socket, with a token per client.
The API is versioned from its first release (`/v1`), and its generated schema is what a check holds against a breaking change.

From Daniel's interface requirements, the API carries from the start a list of sessions and a session's stream, Daniel's verified message as its own kind, file transfer to and from a session, the event push, and signed actions for the words; the interfaces themselves are built after the core (H178 req).

## Crates and their rules

The core is a Cargo workspace inside this repository, so one PR replaces a bash script and its tests together (T370 d2).
The workspace is virtual, at the repository's root, its crates under `crates/`, the first a skeleton `crates/team-core` (T370 spec).

A proposal, which each step confirms for its own crates:

| Crate | Holds | Depends on |
| - | - | - |
| `team-model` | Events, schema versions and upcasters, every typed machine and its table, the folds, the authority tables, `Attestation`, the error type, config types; no I/O | nothing |
| `team-core` | The engine over ports: append, derive, the verifier, the reconciler, the item family, the session machine, the lease and the fence, the config readers | `team-model`, port crates |
| `team-platform`, `team-platform-linux`, `team-platform-macos` | The OS port, with `SecretStore`, and one adapter each | `team-model` |
| `team-vcs`, `vcs-github` | The Vcs port (git, GitHub, both logins, the reviewer App) and its adapter | `team-model` |
| `team-harness`, `harness-claude-code`, `harness-opencode` | The harness port and one adapter each, with its hook entry for the guard contract | `team-model`, `team-platform` |
| `team-clock`, `team-stacks`, `team-provider`, `team-fetch` | The four small ports of H273 Q14, each with its adapter crate once it names an outside system (`stacks-docker`, `provider-anthropic`) | `team-model` |
| `team-guard` | The guard a harness's hook and git's hooks run: the tier table, taint, the fence check | `team-model` |
| `team-api` | The API's wire types, its schema and its client | `team-model` |
| `teamd` | The service: wires `team-core` to one adapter per port and serves the API | all of the above |
| `team-cli` | The `team` command, a client of the API, which only reads the records when `teamd` is down | `team-api`, `team-model` |
| `door-discord`, `door-web` later | One door each, a separate process | `team-api` only |

The names are proposals, and a new, renamed or removed crate is a ticket's to name.

A port's trait, its types, its fake and its contract suite live in the port's own crate, which names no outside system.
An adapter is a crate of its own.
`team-core` and `team-model` depend on no adapter and name no OS, harness, door or host.
A door depends on `team-api` only.
`teamd` alone wires adapters to the core.
Step 2 adds the check that holds these rules to the workspace's dependency graph.

A crate is added only by a ticket that names it; `cargo-deny` gates licenses, advisories and sources, crates.io only; `Cargo.lock` is committed (T370 d4).

Rust is installed under the home directory with rustup, the toolchain and its rust-analyzer pinned by `rust-toolchain.toml`, and cargo-nextest and sccache pinned in `bin/lib/tools.lock` with a `team-doctor` line and a `team-bootstrap` step (T370 d3).

## Verification

The core is checked in layers, each with the steps it runs at:

| Layer | What it checks | When |
| - | - | - |
| Types | A closed enum and a `match` with no catch-all arm refuse a missed case at compile time | Step 2 on |
| Tables | Each machine's states and transitions are data, tested both ways against the code | Step 2 |
| Property tests | Each typed machine against its table, by generated sequences | Step 2 |
| The fold check | The Rust fold against the jq fold, on the real ledger | Step 2, until each jq fold is deleted |
| Replay | `teamd` replays the whole ledger through the typed machines and names every event a table forbids, in every schema version present | Step 3 on, a standing check |
| The lease's spec | A Quint spec of the epoch fence, the steal, offline and a draining successor, checked with Apalache and driven against `team-core`'s lease code through `quint-connect`, so the spec cannot drift | Step 7 |
| The injection corpus | `team-guard` against the corpus built for today's hooks; every guard fails closed and says which checks ran | Step 8 |
| Port contract suites | Every adapter and the fake of a port pass the port's one suite | With each port |
| The drills | A handoff and a steal on the two machines | Step 7 |

The property tests, the fold check and the replay hold the typed machines to their tables and to the jq fold they replace (H263 L4-5).
The lease's spec is checked with Apalache and driven against `team-core`'s lease code (H263 Q3).
The injection corpus built for today's hooks is `team-guard`'s acceptance suite (H257).
No property is to be proven for now, so Lean and Aeneas stay off the plan until Daniel names one (H263 Q5).

CI checks the workspace on Linux, and that check is required.
No macOS test runs on a Mac, and no macOS CI is required until Daniel says (T370 d1).
One macOS job, `rust-macos`, runs for the workspace on GitHub's runners and is required by nothing, its findings fixed without blocking a merge (H194).

## Migration

There is one append path during the port: from step 2 bash's `ledger_append` calls the Rust append, one binary, one lock, one chain; from step 3 it goes through `teamd`; and the jq fold stays the oracle until each read model's step deletes it (H271 Q3).

Each step deletes the bash it replaces in the same step, so no part has two paths for good.
An engine handler starts by proposing its action to the coordinator, and acts alone once a week of its record is clean.
No new feature goes into a bash file the next step replaces.
The retro judges each step by the measures taken before step 1 (H1 rules).

From step 3 `teamd` is the one scheduler: it runs each step of today's heartbeat that is still bash, until the step that ports it.

The port runs one task at a time, at queue priority 1 (T370 d5).

## The order of work

The steps are H1's (H1 steps), begun with the toolkit (H1 d3).
They are ordered so that each needs earlier steps only: the platform port and its Linux adapter start at steps 2 and 3, the harness port at step 3, and step 7 holds the lease, the fence, macOS and the drills (H273 Q12).

<!-- data: steps -->

| Step | What | Needs | Ends when |
| - | - | - | - |
| 0 | Sort the open and queued agent-team work against the port; done, by T359 | - | Daniel has a list to approve |
| 1 | The Rust toolkit, the build setup, CI; done, by T370 | 0 | A builder with the toolkit passes its evals |
| 2 | The model and the record: `team-model` (the event enum with schema versions, upcasters and door-neutral kinds, every typed machine with its table, the folds, the error type, the authority tables' types), the Rust append (contract, hash chain, lock) that bash's `ledger_append` calls, Platform's paths, locks and file semantics with the Linux adapter, the Clock port | 1 | The Rust fold agrees with the jq fold on the real ledger, and every append goes through the Rust append |
| 3 | The engine service: `teamd` installed and supervised through Platform (service lifecycle, the socket with peer credentials, the process primitive; Linux), `team-api` and the `team` command, bash's appends through `teamd`, the Vcs port, the Harness port with its Claude Code adapter and the session machine, effects with the reconciler, the replay check, workers' reports kind by kind | 2 | The coordinator pastes no worker message |
| 4 | What waits on someone: the item family (requests, the inbox, notices), `current.md`'s asks and owes retired, the verifier of Daniel's words with the re-check at the source, proposals in place of queue files, memory proposals, findings that can expire, and `door-discord`'s first half (it renders asks and notices, posts, and reads a word's source back) | 3 | `current.md` holds no request, and no review note is a hand-made file |
| 5 | Lifecycle steps move into the engine one at a time, each claiming its effects first: the launch with its admission and limits, the Docker stacks port, the provider and quota port, merge and close; the tier table for `teamd`'s own actions; attention items and judgment sessions | 4 | The manual holds judgment only |
| 6 | The assistant's commands and researchers, hand-offs as items, interviews as lists, and `door-discord`'s second half (conversation through `send_to_session`, permission answers by buttons), which retires the channel plugin | 5 | No session waits on a thread |
| 7 | The lease and the fence in `team-core` with their Quint spec, the hash chain anchored in the lease, the macOS platform adapter, the drills on both machines | 3 | A handoff and a steal drill pass on the two machines |
| 8 | Confinement as the boundary: the tiers and taint enforced by `team-guard` behind every harness's hook, each role's write and read rights, then the deny rules deleted; and a fresh machine's setup, one binary once the bash is gone | 5, 7 | The shell-reading hook is gone on Linux |

<!-- /data: steps -->

`door-discord` is built in two halves, at steps 4 and 6, and every script of the [port map](#the-port-map) has a step, the operations scripts among them (T648 Q5).

The hash chain is unanchored until step 7.
The reviewer pilot on another harness is a measurement, and the switch of a harness comes after the core.
Every step's row in the [port map](#the-port-map) says which bash it deletes.

Step 7 needs step 3 alone and is run straight after it, for 2026-12-18, the day Daniel leaves the home PC and the team must run on the MacBook (T648 Q9).
Until step 5 `teamd` runs today's bash stow in a lease handoff, as it runs every step still in bash ([Migration](#migration)).
Once the macOS adapter exists, a step that adds a platform operation adds it to both adapters, and the drills run again after step 5 changes what a lease handoff stows.

A fresh machine's setup is step 8's: until the bash is gone a fresh machine needs every bash tool, and one binary is true only at the end.

Bash work that a step replaces waits for that step, and the step builds its requirement; so does a kept bash change that adds behaviour (H279).
Each row names the requirement and the step that builds it, and its note names the bash work it covers:

| Step | The requirement it builds | Note |
| - | - | - |
| 1 | A language server for builders: rust-analyzer, pinned by `rust-toolchain.toml` | Paused: T658, a trial of TypeScript and Python language servers; done for Rust by step 1 |
| 2 | The hashes of a plan's files at its approval are in the record, so a later edit can be named | Paused: T653, with step 5 |
| 3 | The Harness port owns every session operation (launch, list, stop, remove, logs) and the session list's shape | Paused: T656, whose `bin/lib/harness.sh` has its row in the port map |
| 3 | Every command answers its help at a stated detail level, a brief level first and the full text on request, in a stable machine-readable form | Kept: T655, a convention of the rust toolkit's `rust-core` skill |
| 3 | No worker credential can push to the team home, so no append bypasses `teamd` | Kept: T652's check that none can |
| 3, 5 | The engine delivers its own hand-offs: a fix round goes to the live holder's session, the reviewer it hands off from is stopped, and the round is logged as that holder's running round | Paused: the queued item that `team-next` delivers its hand-offs |
| 4 | A queued proposal is linked to an open task only when the task's plan cites it outside what it leaves out of scope | Paused: T660's proposal 1 |
| 5 | The coordinator's mechanical rules are the engine's checks, and the manual keeps judgment only | Paused: T662; its inventory of the coordinator's 36 rules is this step's input |
| 5 | A plan edited after its approval is named when it happens, with the way on: approve it again, or ask Daniel | Paused: T653, with step 2 |
| 5 | A rereview can follow a PR already handed off, on its current head | Paused: T654 |
| 5 | A fix round that changes a code file, or resolves a merge of the base by hand, gets a rereview, never a verify | Kept: T660's proposal 2 |
| 5 | A review whose findings are only notes passes, each note recorded for the next ticket's brief or a follow-up | Kept: T659 |
| 8 | Each session's writes are confined to its own roots by the kernel, on Linux | Kept: T586, this step's Linux half |
| 8 | The hook injection corpus is data that `team-guard`'s tests read ([Verification](#verification)) | Kept: T657 |
| 8 | A post is scanned for Daniel's details and secrets before it leaves, by patterns that are data `team-guard` reuses | Kept: the queued outbound content scanner |
| After 3 | Workers' launch config gives them CodeGraph's read-only server, and their use of it is counted | Paused: the queued CodeGraph worker uptake |
| After 3 | A reviewer runs on another harness beside Claude Code, as the measurement this section names | Paused: the queued OpenCode reviewer pilot |

## After the core

Daniel's interface requirements and the web door wait until after the core ([Ports and adapters](#ports-and-adapters)).

Toolkits and playbooks become domain objects, data in `team-model`.
Access is a grant apart from toolkits, which never carry authority; a playbook's run is a task on a `playbook` path with its steps as checkpoints; and a toolkit's OS-specific parts go through the platform port (H179).

A link inbox: Daniel shares a link into its own channel, and each link starts a research task, whose fetchers are a port (H180).

The team is mixed: Claude Code and OpenCode run side by side for a long time, workers moving first and the coordinator and the assistant last, once the door carries conversation (H267 Q5).

Testing skills with and without them, and searching session transcripts once they are redacted, come after the core (H259 after).

Other kinds of task come in order: team chores (releases, drills, backups), then read-only chores (research, digests, the link inbox), then chores that send things; a standby host would be one more lease holder, with no new seam (H259 other-tasks).

## Open

Each choice still open, with the step that needs it and who decides:

| Open | Step | Who decides |
| - | - | - |
| Whether the read model is held in SQLite, with full-text search as one more index | 2 | Step 2's planner |
| The door-neutral names of the five Discord-named kinds | 2 | Step 2's planner |
| The async runtime, serialization, the command-line parser, an error helper crate, logging | 2 and 3 | Each step's planner, a ticket naming each crate |
| How the Claude Code adapter sends to an idle session | 3 | Step 3's planner, after a probe |
| Where `team-guard` lives: its own binary or a subcommand of `team` | 7 | Step 7's planner, since the fence is the first guard in Rust |
| Whether a ticket's identity includes its text | 5 | Daniel |
| Whether the engine bounds a builder's relaunches | 5 | Daniel |
| Whether the tiers move to Cedar | 5 | Daniel, only if they outgrow a `match` |
| Where a guard of one door's tools lives | 6 | Step 6's planner |
| How a successor `teamd` meets a lease its predecessor still holds while draining | 7 | Daniel, from the Quint spec's finding |
| How macOS workers are confined | 7 and 8 | Daniel, after research |
| How the sessions with no task (the coordinator, the assistant, a topic session) are confined | 8 | Daniel |
| Whether a harness can run on the Claude subscription | after the core | The reviewer pilot's result |
| Which of the 16 interface proposals Daniel keeps | after the core | Daniel |

Whether a ticket's identity includes its text: whether a ticket is running or done comes from its number alone (`bin/team-tickets`), and `plan-approved` records the sha256 of `plan.md`, `spec.md` and `scope.txt` but of no ticket file (`bin/lib/ledger-contract.json`).
One proposal: record each ticket file's hash at approval, and have the engine name a done ticket whose file changed since then, and its dependents, instead of letting it stay done unseen.
The idea comes from omo's DAG engine note, which keys a node by a fingerprint of its definition: https://github.com/code-yeongyu/oh-my-openagent/blob/9b85b90dc4e3e6593e35ca3830b0c2c92f1d1656/packages/senpi-task/src/dag/AGENTS.md.

Whether the engine bounds a builder's relaunches, where a relaunch becomes automatic: `team-next` names them `resume-build-NN`, then `-2`, `-3` and so on, with no bound.
One proposal: the engine counts them, and past a bound hands the ticket to the coordinator's `recover-worker` judgment instead of relaunching again.
The idea comes from omo's DAG engine note, where a lost child is readmitted at most three times: https://github.com/code-yeongyu/oh-my-openagent/blob/9b85b90dc4e3e6593e35ca3830b0c2c92f1d1656/packages/senpi-task/src/dag/AGENTS.md.

How a successor `teamd` meets a lease its predecessor still holds while draining.
One proposal: it treats the refusal as one to retry, never as final, watching the holder's pid and claiming the lease again once that process is gone, and never watching its own pid.
The idea comes from omo's DAG engine note's rule for a lease held by a live holder: https://github.com/code-yeongyu/oh-my-openagent/blob/9b85b90dc4e3e6593e35ca3830b0c2c92f1d1656/packages/senpi-task/src/dag/AGENTS.md.

## The port map

Each `team-<name>` command becomes `team <name>` of `team-cli` unless its line says otherwise, a client of the `team-api` command that does the work in the crate named.

### Planned, not built

The open plans' Rust core lines, taken from their plans; each moves into the map when its PR merges.

| Plan | What | Crate | Seam |
| - | - | - | - |
| T514 | The topic role and its script (`team-topic open`) | `team-core` (sessions) | `platform`, `interface` |
| T514 | The digest's schedule and its config line (an IANA zone and three local times) | `teamd` (a timer), `team-model` (its type) | `interface` (`Notifier`) |

### Commands

| Script | Crate | Seam | Note |
| - | - | - | - |
| `bin/claude-assistant` | `team-core` | `platform` | Starts the assistant's session |
| `bin/claude-assistant-read` | `team-core` | `platform` | Starts and ends the assistant's read session, one production question each |
| `bin/claude-coordinator` | `team-core` | `platform` | Starts the coordinator's session |
| `bin/team-answer` | `team-core` | `interface` | `answer_ask`, with Daniel's `Attestation` |
| `bin/team-ask` | `team-core` | `interface` | Requests (step 4), shown through `AskPresenter` |
| `bin/team-assistant` | `team-core` | `interface` | Hand-offs between the assistant and the coordinator |
| `bin/team-bootstrap` | `team-cli` | `platform` | A fresh machine |
| `bin/team-brief` | `team-core` | `none` | Briefs from `templates/` |
| `bin/team-capacity` | `team-core` | `platform` | The admission rule; the slices are the platform's |
| `bin/team-catch-up` | `team-core` | `vcs` | |
| `bin/team-checkpoint` | `team-core` | `vcs` | Pushes the records |
| `bin/team-checks` | `team-core` | `vcs`, `platform` | A detached worktree, under the heavy-run lock |
| `bin/team-ci-run` | `team-core` | `vcs` | |
| `bin/team-ci-wait` | `team-core` | `vcs` | |
| `bin/team-clean-messages` | `team-core` | `vcs` | |
| `bin/team-close` | `team-core` | `platform`, `vcs`, `interface` | |
| `bin/team-config` | `team-cli` | `platform` | The machine's Claude user config |
| `bin/team-current` | `team-core` | `none` | Step 4 moves its requests into the one inbox |
| `bin/team-doctor` | `team-cli` | `platform`, `vcs` | |
| `bin/team-drill` | `team-core` | `none` | |
| `bin/team-handoff` | `team-core` | `platform`, `vcs` | The lease (step 7) |
| `bin/team-heavy` | `team-platform` | `platform` | The heavy-run lock and its scope: the trait here, each OS's body (systemd's or launchd's scope) in its own crate |
| `bin/team-inbox` | `team-core` | `interface` | The one inbox (step 4); `list_waiting` |
| `bin/team-janitor` | `team-core` | `platform` | Docker, `/tmp` and the home directory's caches |
| `bin/team-land` | `team-core` | `vcs` | The merge queue |
| `bin/team-lease` | `team-core` | `vcs`, `platform` | The lease, the epoch and the fence (step 7) |
| `bin/team-level` | `team-core` | `platform` | |
| `bin/team-load-check` | `team-cli` | `platform` | Probes what a worker reaches |
| `bin/team-log` | `team-core` | `interface` | The append; reports become claims (step 3) |
| `bin/team-merge` | `team-core` | `vcs`, `interface` | `give_merge_word`, the verifier |
| `bin/team-models` | `team-model` | `none` | The model and effort config's reader (`sops/models.md`): its categories, each falling back through its parent to `default`, the most specific line winning; stays the reader until the port replaces it |
| `bin/team-next` | `team-core` | `interface` | Lifecycle actions (step 5) |
| `bin/team-open` | `team-core` | `vcs`, `interface` | |
| `bin/team-ops-end` | `team-core` | `platform` | |
| `bin/team-post` | `adapter-discord` | `interface` | `Notifier` |
| `bin/team-proc` | `team-platform` | `platform` | |
| `bin/team-project` | `team-model` | `none` | The registry's types and reader |
| `bin/team-queue` | `team-core` | `none` | Proposals in place of queue files (step 4) |
| `bin/team-quota` | `team-core` | `platform` | |
| `bin/team-records-rewrite` | `team-cli` | `vcs` | A one-off cutover; may retire instead |
| `bin/team-resume` | `team-core` | `platform`, `vcs` | The lease (step 7) |
| `bin/team-retro` | `team-core` | `none` | |
| `bin/team-review-check` | `team-core` | `vcs` | The reviewer App's check |
| `bin/team-review-comment` | `team-cli` | `vcs` | |
| `bin/team-review-status` | `team-cli` | `vcs` | |
| `bin/team-run-approved` | `team-core` | `platform`, `interface` | Bound to the approved bytes, with an `Attestation` |
| `bin/team-secrets` | `team-platform` | `platform` | `SecretStore` and the 1Password provider |
| `bin/team-snapshot` | `team-core` | `interface` | A read model view; `status` |
| `bin/team-stack` | `team-core` | `platform` | Docker behind the platform |
| `bin/team-state` | `team-core` | `interface` | A read model view |
| `bin/team-stow` | `team-core` | `platform` | |
| `bin/team-stowed` | `team-core` | `none` | |
| `bin/team-sweep` | `team-core` | `none` | The attention queue (step 5) |
| `bin/team-thread` | `adapter-discord` | `interface` | |
| `bin/team-tickets` | `team-cli` | `none` | The planner's ticket and spec rules |
| `bin/team-time` | `team-core` | `none` | A read model view |
| `bin/team-timers` | `teamd` | `platform` | The heartbeat becomes the service (step 3) |
| `bin/team-tokens` | `team-cli` | `platform` | Reads the sessions' transcripts |
| `bin/team-ui` | `team-cli` | `interface` | |
| `bin/team-uptime` | `teamd` | `interface` | `Notifier` |
| `bin/team-worker` | `team-core` | `platform` | Spawn and confinement |

### Hooks

| Script | Crate | Seam | Note |
| - | - | - | - |
| `bin/hooks/assistant-digest` | `team-cli` | `none` | A read model view |
| `bin/hooks/assistant-discord-guard` | `team-guard` | `interface` | Discord-specific: its place is open |
| `bin/hooks/assistant-stop` | `team-cli` | `none` | |
| `bin/hooks/axi-banner` | `team-cli` | `none` | |
| `bin/hooks/command-guard` | `team-guard` | `platform` | The rule table confinement does not hold (step 8) |
| `bin/hooks/compact-hold` | `team-cli` | `none` | |
| `bin/hooks/denial-log` | `team-cli` | `none` | Logs `denied` |
| `bin/hooks/git/pre-commit` | `team-guard` | `vcs` | |
| `bin/hooks/git/pre-merge-commit` | `team-guard` | `vcs` | |
| `bin/hooks/git/pre-push` | `team-guard` | `vcs` | |
| `bin/hooks/lease-fence` | `team-guard` | `none` | The fence (step 7) |
| `bin/hooks/ops-log` | `team-cli` | `none` | |
| `bin/hooks/records-git/pre-commit` | `team-guard` | `vcs` | |
| `bin/hooks/scratch-only-edits` | `team-guard` | `platform` | Confinement's roots (step 8) |
| `bin/hooks/session-digest` | `team-cli` | `none` | A read model view |
| `bin/hooks/session-records-guard` | `team-guard` | `platform` | |
| `bin/hooks/stop-sweep` | `team-cli` | `none` | The attention queue |

### The library

| Path | Crate | Seam | Note |
| - | - | - | - |
| `bin/lib/advisory-checks` | `team-model` | `vcs` | Config: the checks no merge waits on |
| `bin/lib/capacity.jq` | `team-core` | `platform` | The admission rule and its readings |
| `bin/lib/channel-access.sh` | `adapter-discord` | `interface` | |
| `bin/lib/chrome.sh` | `team-platform` | `platform` | The trait here, each OS's path in its own crate |
| `bin/lib/code` | `team-guard` | `none` | Config: the code paths |
| `bin/lib/command_rules.py` | `team-guard` | `platform` | |
| `bin/lib/command_text.py` | `team-guard` | `none` | |
| `bin/lib/compact-hold.sh` | `team-cli` | `none` | |
| `bin/lib/confine-roots` | `team-platform-linux` | `platform` | Config: the shared roots |
| `bin/lib/confine-session` | `team-platform-linux` | `platform` | |
| `bin/lib/confine-shell` | `team-platform-linux` | `platform` | |
| `bin/lib/confine.py` | `team-platform-linux` | `platform` | Landlock |
| `bin/lib/context-mark` | `team-model` | `none` | Config: the builders' context mark, their auto-compaction window and the fix round's mark |
| `bin/lib/context-mark.sh` | `team-model` | `none` | Its reader; retires with the bash |
| `bin/lib/data-check` | `team-guard` | `none` | |
| `bin/lib/delete_rules.py` | `team-guard` | `platform` | |
| `bin/lib/disk.sh` | `team-core` | `platform` | |
| `bin/lib/doctor.d/` | `team-cli` | `platform`, `vcs` | One check per file |
| `bin/lib/drills.jq` | `team-model` | `none` | |
| `bin/lib/drills.json` | `team-model` | `none` | Config: the drill registry |
| `bin/lib/error-view.sh` | `team-cli` | `interface` | |
| `bin/lib/fence_rules.py` | `team-guard` | `none` | |
| `bin/lib/gate-claude-settings.json` | stays | `none` | Config: the gate's Claude settings |
| `bin/lib/gate-config.awk` | `team-cli` | `none` | |
| `bin/lib/github-api.sh` | `team-platform` or a `Vcs` crate (open) | `vcs` | |
| `bin/lib/github-login.sh` | `team-platform` or a `Vcs` crate (open) | `vcs` | |
| `bin/lib/guarded` | `team-model` | `none` | Config: the short list |
| `bin/lib/health.jq` | `team-model` | `none` | |
| `bin/lib/kill_rules.py` | `team-guard` | `platform` | |
| `bin/lib/launch.sh` | `team-core` | `platform` | |
| `bin/lib/ledger-contract.json` | `team-model` | `none` | Config: becomes the event enum and its schema |
| `bin/lib/ledger.jq` | `team-model` | `none` | The read model (step 2) |
| `bin/lib/lifecycle.json` | `team-model` | `none` | Config: the lifecycle table |
| `bin/lib/messages.jq` | `team-model` | `none` | Retires once reports are claims (step 3); its `message_carried`, the tickets a PR carried, moves to the PR claim's handling |
| `bin/lib/notice.jq` | `team-model` | `none` | |
| `bin/lib/notices.sh` | `team-core` | `interface` | `Notifier` |
| `bin/lib/opencode-gate` | stays | `none` | The gate's opencode wrapper |
| `bin/lib/opencode-guard.js` | stays | `none` | An opencode plugin |
| `bin/lib/outbound.py` | `team-guard` | `platform` | |
| `bin/lib/platform.sh` | `team-platform` | `platform` | Retires: Rust needs no GNU tools on macOS |
| `bin/lib/prices.json` | `team-model` | `none` | Config: model prices |
| `bin/lib/probe.json` | `team-cli` | `platform` | Config: the refusal probe |
| `bin/lib/queue.jq` | `team-model` | `none` | |
| `bin/lib/quota.sh` | `team-core` | `none` | |
| `bin/lib/reading.sh` | `team-platform` | `platform` | The trait here, each OS's body (`/proc` on Linux) in its own crate |
| `bin/lib/records` | `team-guard` | `none` | Config: the records paths |
| `bin/lib/records-rewrite/` | `team-cli` | `vcs` | With `team-records-rewrite` |
| `bin/lib/repo-moves.json` | `team-model` | `none` | Config |
| `bin/lib/review-app` | `team-platform` or a `Vcs` crate (open) | `vcs` | Config: the reviewer App |
| `bin/lib/review_facts.py` | `team-core` | `vcs` | |
| `bin/lib/session-activity` | `team-core` | `platform` | |
| `bin/lib/session-purge.sh` | `team-core` | `platform` | Deletes what an ended session left, for `team-ops-end` and `claude-assistant-read` |
| `bin/lib/session_records.py` | `team-guard` | `platform` | |
| `bin/lib/stack.jq` | `team-core` | `platform` | |
| `bin/lib/stow.sh` | `team-core` | `platform`, `vcs` | |
| `bin/lib/team.sh` | every crate | all | The shared library, split by what each function does |
| `bin/lib/temp-files.sh` | `team-platform` | `platform` | |
| `bin/lib/threads.sh` | `adapter-discord` | `interface` | |
| `bin/lib/ticket_graph.py` | `team-cli` | `none` | |
| `bin/lib/time.jq` | `team-model` | `none` | |
| `bin/lib/tmp-leftovers` | `team-core` | `platform` | Config |
| `bin/lib/tmp.sh` | `team-core` | `platform` | |
| `bin/lib/tools.jq` | `team-cli` | `platform` | |
| `bin/lib/tools.lock` | `team-cli` | `platform` | Config: the pinned tools |
| `bin/lib/uptime.jq` | `team-model` | `none` | |
| `bin/lib/vendor/` | stays | `none` | Vendored: git filter-repo |
| `bin/lib/worker-login` | `team-platform` or a `Vcs` crate (open) | `vcs` | Config: the worker login, absent while it is off |
| `bin/lib/workers.jq` | `team-model` | `none` | |
| `bin/lib/working-set.awk` | `team-platform-linux` | `platform` | |

### Ledger event kinds

Every kind is a variant of `team-model`'s event enum; the column says which command writes it in the core.

| Kind | Written today by | Written in the core by | Seam |
| - | - | - | - |
| `answered` | `team-log`, `team-answer` | `answer_ask` | `interface` |
| `asked` | `team-log`, `team-ask` | requests (step 4) | `interface` |
| `blocked` | `team-log` | a worker's claim (step 3) | `none` |
| `branch-renamed` | `team-log` | `team-core` | `vcs` |
| `caught-up` | `team-catch-up` | `team-core` | `vcs` |
| `ci` | `team-log` | `team-core` | `vcs` |
| `ci-rerun` | `team-log` | `team-core` | `vcs` |
| `closed` | `team-close` | `team-core` | `none` |
| `denied` | `team-log`, `denial-log` | `team-cli`'s hook | `none` |
| `dequeued` | `team-merge` | `team-core` | `vcs` |
| `done` | `team-log` | a worker's claim (step 3) | `none` |
| `failed` | `team-log` | a worker's claim (step 3) | `none` |
| `gate-lane-cleared` | `team-clean-messages` | `team-core` | `vcs` |
| `gate-run` | `team-log` | `team-core` | `none` |
| `handoff` | `team-assistant` | `hand_off` | `interface` |
| `held` | `team-log` | `team-core`, on Daniel's word | `interface` |
| `history-rewritten` | `team-clean-messages` | `team-core` | `vcs` |
| `image-posted` | `team-post` | `adapter-discord` through `team-api` | `interface` |
| `image-retracted` | `team-post` | `adapter-discord` through `team-api` | `interface` |
| `injection` | `team-log` | a worker's claim (step 3) | `none` |
| `interview-thread` | `team-thread` | `adapter-discord` through `team-api` | `interface` |
| `launch` | `team-worker` | `team-core` (sessions) | `platform` |
| `merge-approved` | `team-log` | `give_merge_word` | `interface` |
| `merge-default-restored` | `team-log` | `team-core`, on Daniel's word | `interface` |
| `merge-default-withdrawn` | `team-log` | `withdraw_approval` | `interface` |
| The four retired merge-word kinds, which `sops/merging.md` names under "The retired words" | none: retired, `team-log` refuses a new one | none: retired, read only | `none` |
| `merged` | `team-merge` | `team-core` | `vcs` |
| `opened` | `team-open` | `team-core` | `none` |
| `paused` | `team-log`, `team-worker` | `team-core` | `none` |
| `plan-approval-withdrawn` | `team-log` | `withdraw_approval` | `interface` |
| `plan-approved` | `team-log` | `approve_plan` | `interface` |
| `pr` | `team-log` | a worker's claim (step 3) | `vcs` |
| `queued` | `team-merge` | `team-core` | `vcs` |
| `question` | `team-log`, `team-ask` | a worker's claim (step 3) | `none` |
| `ran` | `team-run-approved` | `team-core` | `platform` |
| `rehome-failed` | `team-resume` | `team-core` | `vcs` |
| `rehomed` | `team-open` | `team-core` | `vcs` |
| `resumed` | `team-log`, `team-answer` | `team-core` | `none` |
| `retro-change` | `team-log` | `team-core` | `none` |
| `retro-schedule` | `team-log` | `team-core`, on Daniel's word | `interface` |
| `review` | `team-log` | a reviewer's claim (step 3) | `none` |
| `stow-failed` | `team-stow` | `team-core` | `platform` |
| `stowed` | `team-stow` | `team-core` | `platform` |
| `stowing` | `team-stow` | `team-core` | `platform` |
| `thread` | `team-thread` | `adapter-discord` through `team-api` | `interface` |
| `ticket-done` | `team-log` | a worker's claim, the first kind (step 3), and one for each ticket a builder's PR claim carried, built with no claim of its own (`message_carried`) | `none` |
| `waiting` | `team-log` | `team-core` | `none` |
| `walk` | `team-ui` | `team-core` | `interface` |
| `walk-note` | `team-thread`, `team-ui` | `adapter-discord` through `team-api` | `interface` |
| `worktree-added` | `team-open` | `team-core` | `vcs` |
| `worktree-moved` | `team-open` | `team-core` | `vcs` |
| `worktree-returned` | `team-close` | `team-core` | `vcs` |

### Config files and records

The config in `bin/lib/` is in the library's table above; the rest, with the team home's records the scripts read:

| File | Where | Crate | Seam | Note |
| - | - | - | - | - |
| `ledger.jsonl` | the team home | `team-model` (events), `team-core` (the append) | `none` | The log the read model folds |
| `projects.toml` | the team home | `team-model` | `none` | The registry, read through `team-project` today |
| `models.toml` | the team home | `team-model` | `none` | The model and effort of every session category, read through `team-models` today; its format is the contract |
| `level.jsonl` | the team home | `team-core` | `platform` | The resource level |
| `sessions.jsonl` | the team home | `team-core` (sessions) | `none` | The coordinator's and the assistant's launches, each with what it runs on |
| `drills.jsonl` | the team home | `team-model` | `none` | |
| `waiting.json`, `waiting.md` | the team home | `team-core` | `interface` | The one inbox (step 4) |
| `tasks/current.md`, `assistant/current.md` | the team home | `team-core` | `none` | Step 4 moves their requests into the inbox |
| `tasks/queued/` | the team home | `team-core` | `none` | Proposals (step 4) |
| `machine/secrets.json` | the team home | `team-platform` | `platform` | `SecretStore`'s manifest |
| `machine/claude/` | the team home | `team-cli` | `platform` | `team-config` |
| `projects/<project>/review-rules.md` | the team home | `team-core` | `none` | A review brief's standing lines |
| `usage/` | the team home | `team-cli` | `platform` | `team-tokens` and `team-quota` |
| `assistant/handoffs.jsonl`, `assistant/topics.jsonl` | the team home | `team-core` | `interface` | The assistant's hand-offs and closed topics |
| `manual-steps.md` | the team home | stays | `none` | Text the assistant keeps |
| `memory/` | the team home | stays | `none` | Claude Code's auto memory |
| `~/.claude/channels/discord/access.json` | the machine | `adapter-discord` | `interface` | The Discord plugin's access |
| `~/.claude/channels/discord/.env` | the machine | `adapter-discord` | `interface` | The bot token, a secret |
| `~/.claude/channels/discord-assistant/` | the machine | `adapter-discord` | `interface` | The assistant's plugin state |
| `~/.claude.json` | the machine | `team-cli` | `platform` | Claude Code's user state |
| `~/.claude/settings.json` | the machine | `team-cli` | `platform` | Claude Code's user settings |
| `~/.config/agent-team/home` | the machine | `team-platform` | `platform` | Paths |
| `~/.config/agent-team/machine` | the machine | `team-platform` | `platform` | The machine's name |
| `~/.config/agent-team/capacity.json` | the machine | `team-core` | `platform` | |
| `~/.config/agent-team/stack.json` | the machine | `team-core` | `platform` | |
| `~/.config/agent-team/review-app.pem` | the machine | `team-platform` or a `Vcs` crate (open) | `vcs` | A secret |
| `~/.config/agent-team/gh-worker/` | the machine | `team-platform` or a `Vcs` crate (open) | `vcs` | The worker login |
| `~/.config/agent-team/confine/` | the machine | `team-platform-linux` | `platform` | Each confined session's roots |
| `~/.local/state/agent-team/` | the machine | `team-platform` (paths), `teamd` | `platform` | The machine's state: the lease, health, notices, the inbox, quota and uptime readings, locks and logs |
| `settings/*.json` | the code | stays | `platform` | Workers' Claude Code settings, with `team-guard`'s hooks |
| `coordinator.settings.json`, `assistant.settings.json`, `assistant-read.settings.json` | the code | stays | `platform` | |
| `rust-toolchain.toml` | the code | the workspace | `none` | |
| `Cargo.toml` | the code | the workspace | `none` | The virtual workspace: its members under `crates/`, its shared package keys and lints |
| `Cargo.lock` | the code | the workspace | `none` | Committed; `tests/run rust` builds with `--locked` |
| `clippy.toml` | the code | the workspace | `none` | Where a test may unwrap, expect and panic |
| `deny.toml` | the code | the workspace | `none` | The dependency policy `tests/run rust` holds the workspace to with `cargo-deny` |
| `.github/workflows/*.yml` | the code | stays | `vcs` | |
| `toolkits/*/.mcp.json`, `mcp-roles.json`, `hooks/hooks.json` | the code | stays | `platform` | |
| `~/.no-mistakes/` config | the machine | `team-cli` | `none` | The gate's, read and set by `gate-config.awk` |

## Decisions index

### Decided since H1

1. No macOS test run on a Mac and no macOS CI until Daniel says, but for the one job of decision 14; the core still keeps the platform seam, so it is meant to build for macOS (Daniel, 2026-11-15, T370's decision 1; it overrides H1's "both in CI from the first crate").
2. The core is a Cargo workspace inside this repository, so one PR replaces a bash script and its tests together (T370's decision 2).
3. Rust is installed under the home directory with rustup, the toolchain and its rust-analyzer component pinned by `rust-toolchain.toml`, and cargo-nextest and sccache pinned in `bin/lib/tools.lock` with a `team-doctor` line and a `team-bootstrap` step (T370's decision 3).
4. A crate is added only by a ticket that names it; `cargo-deny` gates licenses, advisories and sources (crates.io only); `Cargo.lock` is committed (T370's decision 4).
5. The port runs one task at a time at queue priority 1 (T370's decision 5).
6. The workspace sits at the repository's root, a virtual workspace with its crates under `crates/`, its first a skeleton `crates/team-core` that step 2 may rename (T370's spec).
7. The Rust core comes first, then the team working on macOS by 2026-12-18, and the core keeps two clean seams: the platform (Linux, macOS, Windows later) and the interface (the CLI, Discord, a web app or whatever the UI becomes) (Daniel, 2026-11-23, H168).
8. Daniel's interface requirements (any session, typed or dictated input; a dashboard of all active tasks; a secure shell; files and images both ways) are built after the core, and the interface seam carries them from the start (Daniel, 2026-11-23, the interface requirements' research note).
9. The model and effort of every session category come from one easy-to-change config, now in bash and in the core (Daniel, 2026-11-23, H173; T513).
10. Topic sessions, and the assistant's digest three times a day on a schedule given as an IANA zone and three local times (Daniel, 2026-11-23, H175 to H177; T514).
11. This doc and its port map, kept by hand, with no CI check (Daniel, 2026-11-23, H178).
12. Toolkits and playbooks become domain objects, data in `team-model`: access becomes a grant apart from toolkits, which never carry authority; a playbook run is a task on a `playbook` path with its steps as checkpoints; a toolkit's OS-specific parts go through the platform seam; decided, not built, since its design task waits until the core is done (Daniel, 2026-11-23, H179).
13. A link inbox: Daniel shares links into a `#inbox` channel, each starting a full research task; fetchers by kind, sandboxed, with no login anywhere; it runs on the team's host and moves with it; decided, not built, since it waits until the core is done (Daniel, 2026-11-23, H180).
  It lands as an input of the interface seam, its fetchers behind the platform seam where the tools differ (the assistant's sketch: faster-whisper on Linux, whisper.cpp on the Mac).
14. One macOS job in CI for the Rust workspace, on GitHub's runners, so long as nothing requires it to merge: neither a required check nor a job a required check depends on; its findings are fixed without blocking a merge, and if it cannot be kept so, there is none (Daniel, 2026-11-23, H194).
  It is `rust-macos` in `.github/workflows/rust-macos.yml`, which no required check names and `bin/lib/advisory-checks` keeps every merge from waiting on (`sops/merging.md`, "The checks no merge waits on").
