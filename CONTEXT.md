# agent-team

A team of model sessions, briefed and recorded by this repository's scripts, that takes work on Daniel's projects from a proposal to a merged change.
Each concept here has one name, which the code, the docs and every session use (H1 d9 in `docs/rust-core.md`).

## Language

### Work

**Project**:
A repository the team works on, with its base and how it delivers.

**Proposal**:
Work someone thinks should happen, not yet started; proposed, approved, opened, dropped or expired.

**Task**:
Work that was started, with a goal and an end.
Its kind is its workspace and its deliverable.

**Workspace**:
Where a task's work happens: a git worktree is one kind, a scratch directory another.

**Deliverable**:
What ends a task, each kind with its own check: a PR merged, a report filed, an answer relayed, a decision recorded, an outside effect done.

**Path**:
How a task runs: its start phase, who approves its plan, and its deliverable, one row of the lifecycle table.

**Proof**:
A written lower bound on an optimize task's metric under its stated cost model, with the measurement achieved and the gap, in a project's `docs/proofs/` beside the code it covers, audited by a consult.

**Outline**:
The coordinator's short statement of a task when it opens it, `plan.md` today.

**Plan**:
A build task's spec and tickets, in versions; an approval names a version.

**Scope**:
The files and directories an approved plan says its change touches.

**Confirmed path**:
A changed file outside the scope that the review which stands for the head says the approved change needs, with its reason.

**Ticket**:
One unit of building in a plan, with what it waits for.

**Prototype**:
A standalone page drawn during planning to ask Daniel how something should look; it is never merged.

**Option**:
One look a prototype offers, named by a letter, or a letter and a number, that never changes its meaning.

**Pick**:
The option Daniel chose, kept with the plan as the target of the build.

**Setup**:
How a build task's builder works in the trial of builder setups: `sonnet`, a Sonnet builder, `opus`, an Opus one, or `lead`, an Opus lead with its helpers.
Its role is `builder` in all three.

**Draw**:
The pick that gives a task its setup when it is opened.

**Rescue**:
The fresh Opus builder that takes a task over after two failed fix rounds.

**Ruling**:
A decision the team takes on Daniel's behalf, logged with what, why, what it costs if wrong and a level; listed for Daniel in the post on the task's merge, the close post and the digest unless trivial.

**Preference**:
A standing choice of Daniel's, entered in the record only on their yes, that later decisions follow.

**Toolkit**:
A collection of docs, skills, scripts and servers a session is given or asks for to do its work; it carries no authority.

**Playbook**:
An SOP for a complex recurring task, as data and prose, whose steps are each gated auto, propose or Daniel's.

**Run**:
One task carrying out a playbook, its steps checkpoints in the ledger.
_Avoid_: playbook task

### Sessions

**Brief**:
What one session is started with.

**Session**:
One run of a model in a role, by a brief, of one of three kinds (judgment, work, conversation).
It has a team session id, and its harness's own id is an attribute.

**Lead**:
The main session of a `lead` task's builder, which writes no code itself and gives each change to a helper.

**Helper**:
A Haiku subagent of a lead.

**Hold**:
A helper's sole claim on a file, from its first write there, by a tool or by its shell, until it and every process its calls left running have ended.

**Report**:
A work session's typed message to the engine (done, a PR, a question, blocked), which the engine checks before it records the fact.

**Docs check**:
A project's own command that says whether a branch's docs still match its code, run before a report that a review follows.

**Harness**:
The program a model session runs in, Claude Code or OpenCode.

**Consult**:
A fresh, tool-less judgment of a recommendation's packet, recorded by its harness's hook, never by its author; its record is cited where the recommendation reaches Daniel.
_Avoid_: second opinion.

**Consultant**:
The subagent that judges a consult's packet alone, with no tools and no instruction files.

### Items

**Item**:
Something that waits on someone, of one of five kinds with one lifecycle: a request, an attention item, a notice, a hand-off or a to-do.

**Request**:
An item that waits on Daniel: a question, an approval, a manual step, a pick, a permission request.
_Avoid_: `AskPresenter`

**Attention item**:
An item that waits on a judgment session.
_Avoid_: attention queue

**Notice**:
An item that tells Daniel of a standing problem.
_Avoid_: `Notifier`

**Hand-off**:
An item between the assistant and the coordinator.

**To-do**:
An item Daniel keeps for themself on their day list.

**Day list**:
Daniel's open to-dos of one day in their zone, posted in `#assistant` with its thread.

**The inbox**:
What waits on Daniel, a view of the open requests, which the API lists as `list_inbox`.
_Avoid_: `list_waiting`

**The queue**:
The task queue, the proposals approved and not yet opened.

**Queue review**:
The weekly re-check, after the subscription's weekly reset, of every waiting proposal's wait.
It ends in one list of what waits on Daniel.

**Queue audit**:
The weekly task that reads every item of the queue in full and gives each a verdict with its evidence.
It changes nothing: the coordinator applies its fixes, and Daniel answers its choices.

**Body store**:
The write-once files of proposals' bodies, each named by its sha256, which the ledger's events name.

### Authority

**Word**:
A message of Daniel's, as written, with its source; it answers a request or grants an action.

**Attestation**:
What a word carries so the core can verify it: its target, its validity rule and a reference to its source.

**Merge gates**:
What a PR must pass to merge, on every project and path, read by one derivation that every reader shares.
_Avoid_: standing merge word, carried word

**Guard review**:
The second review of a guarded change, by a fresh session that asks only what the change lets through that was refused before.

**Merge stop**:
Daniel's withdrawal of merges for a task, a project or all, until they give them back.

**Unattended merge**:
A merge that no word of Daniel's named, which every merge now is.

**Circuit breaker**:
The merge stop `team-merge` logs for the team's own project when a revert of an unattended merge lands within 7 days of it; Daniel's giving back lifts it.

**Grant**:
Access a session is given for one launch by Daniel's word, apart from any toolkit.

**Machine setting**:
A file of a machine's own that the team reads and Daniel sets, `capacity.json` or `stack.json`.

**Good copy**:
The last text of a machine setting that was valid and in force, kept byte for byte, whoever wrote it.

**Repair target**:
The text a repair writes: the good copy, or the settled text when Daniel did not confirm the good copy's settings.

**Settled text**:
The last text of a machine setting that Daniel stands behind: the first one seen, or one they answered for.

**Repair**:
Putting a machine setting or a service of the team's back to a state that held before, without asking, told to Daniel afterwards; it never sets a new value.

**Tier**:
How freely an action may be taken: free, approve each time, or banned even when approved.

**Taint**:
A mark on a session that has read outside text, which narrows what it may do.

**Guard**:
A check run before a tool call or a git operation, which can refuse it.

**Write set**:
The paths a session may write, by its role within its task, which its confinement and the file tools' check both hold; in a lead's session a shell call has its own, by who makes it.

**Standing way**:
The same act, refused in one form, taken in a form the guards read structurally, or, after a refusal that gives no reason, once more without what it does not need.
Daniel approved each in advance in `sops/denials.md`; a worker takes it once and reports it.

**Pre-merge check**:
A check of a PR's own code that its body lists before the merge, which `team-merge` runs in a fresh checkout of the head, passing it no login, when the review that stands for that head listed it.

**Lease**:
The record that says which machine holds the team, with its **epoch**.
The **fence** is what stops a machine that no longer holds it.

**Anchor**:
The ledger's line count and chain head written into the lease, which a take checks the ledger extends.

**Probe**:
`teamd`'s once-a-minute read of origin's lease, kept in `probe.json` with how long this machine has seen that lease unchanged, from which the guard decides with no network.

**Stale lease**:
A held lease this machine has itself watched go unrenewed for longer than its TTL; the holder's own stamp never decides it.

**Lease handoff**:
Moving the team from one machine to another.

**Headless host**:
A Linux host that starts no graphical login, reached over SSH, such as the VPS; its user lingers, and its heartbeat starts a missing coordinator.

**Team account**:
The OS account the team runs in on a host, apart from any person's: no administrator, and with no way into another home.
To the scripts it is a machine of its own, with its own name.

**Principal**:
Who calls the API: Daniel through a door, the user at the command line, a session, a door, or `teamd` itself.

### The core

**Finding**:
One point of a review, with its kind, its scope and what became of it.

**Wait**:
Why a task or an action is not moving, naming the thing awaited; an action's wait is recorded with when it is next checked.

**Handler**:
A rule of the engine that says, from the read model and the time, which actions are due and what each open action does next.

**Action**:
One lifecycle operation the engine runs, a launch, a merge or a close, as an ordered list of effects and waits under one id.

**Effect**:
Something the core does outside itself: a push, a merge, a post, a launch.

**Claim**:
The event that says an effect is about to be tried; its **settle** says how it ended.

**Recorded fact**:
A field an event carries so that no reader infers it, answered "not recorded" for a line from before the field.

**Act key**:
What names one act, so that a retry of it is known: a word's or an answer's, made from the act and recorded on its ledger line.

**Call id**:
What the `team` command makes for one run of a post or an ask, and sends again when it retries that run.

**Seam**:
Where the core meets something outside it; its kinds are the ports and the API.
_Avoid_: two seams

**Port**:
A seam inside the process: a trait the core calls, with adapters and a fake.

**Adapter**:
One implementation of a port, for one outside system.

**Fetcher**:
An adapter of the Fetchers port, which turns one kind of link into text and a record, and a reel's, a photo post's or a video's into images too.

**Frame**:
One still of a video at a time the assistant named.

**Picture**:
One image of a photo post, named by its place in the post.

**Kept picture**:
A picture of one screen at one width that a project keeps in its repository and draws again when the screen's look changes.

**Stage**:
One program run in a fetch's sandbox.

**The API**:
The seam between processes, `team-api`, which the `team` command and every door use.
_Avoid_: interface seam

**Door**:
A separate process on the API that renders asks and notices to Daniel, collects their words and carries conversation to a session; `door-discord` and `door-web` are two.
_Avoid_: interface adapter, `adapter-discord`, `adapter-web`

**Door job**:
A piece of work `teamd` queues for a door on the event stream (read a word's source, post, edit), done by the door and answered with its result.

**Background job**:
Work `teamd` starts by itself, at its start, at a heartbeat mark or on an event, and not to answer a request.

**Test home**:
The shared layout of a machine and its team home that a test of `teamd` starts the engine from, in place of a layout of its own.

**Memory**:
One fact a session keeps for later sessions, a file of a memory directory, with the day it was last checked once it has been, the end it names when it has one, and the word of Daniel's it records when it records one.
_Avoid_: memory note

**Standing text**:
The text a project's sessions load whatever they do: its CLAUDE.md and AGENTS.md, and for the team's own project the role prompts and the team home's CLAUDE.md.
_Avoid_: always-loaded text

**Topic note**:
A memory file, `topic-<name>.md`, that lists the memories of one area, one line each; a project's `MEMORY.md` lists its topic notes.

**Base**:
The CPU, in cores, the whole team may use on a machine all day.

**Allowance**:
The core-hours the team may use above the base, spent by use over it and refilled by use under it.

**Ceiling**:
The most cores the team may use at once, however much allowance is left.

**Heavy work**:
Tests, compiles, whole checks, gates and Docker stacks, the work that may go above the base by spending the allowance.

**Host limit**:
The machine's host giving it less CPU than it asks for, seen as steal.

### Design

**Architecture review**:
The weekly task that surfaces design candidates for Daniel to pick.

**Notes look**:
The weekly task that reads a project's held review notes, sorts them by cause, drops those not worth fixing within Daniel's limits, and ends in one proposal for each cause.
It runs for a project that sets `notes_look`.

**Cause**:
What several notes of a notes look share, which one proposal fixes.

**Pattern**:
A kind of code problem that notes of several tasks show, named by a slug.
One seen in the notes of three tasks within 28 days starts a search of the whole code.

**Memory review**:
The task that re-reads a project's due memories against the code and the records, writes each one's fate, decides the project's waiting rules, and, every 14 days, reads the project's standing text whole.
_Avoid_: notes review

**User note**:
A plain note about a fault a user of the product would hit, marked by the reviewer, so it waits for no notes look.

**Candidate**:
One proposed design change of an architecture review, picked or rejected by Daniel.

**Design note**:
A review's plain note naming a design smell, queued for the architecture review.

**Design pause**:
A task held on Daniel's answer at a PR's 3rd, 6th or later third review with findings, or at the churn alarm, in a project that sets `design_watch`.

**ADR**:
One recorded decision under `docs/adr/`, cited by its file name, and by its number too when it has one (0001 to 0030).

**Guide**:
The document that explains the whole team, made in editions.

**Edition**:
One dated version of the guide, true of one commit and never changed once merged.

**Comment checker**:
`comment-check`, the tool that holds a repository's files to its comment baseline and its ADRs to the code they name.

**Comment baseline**:
The committed count of each file's comment lines, which only goes down.

### Time

**Daniel's zone**:
The one IANA time zone, in the team home's `zone.json`, that every day and clock time shown to Daniel is read in, changed from Discord.

## Retired senses

Each of these words keeps its other meaning (T648 Q7 in `docs/rust-core.md`):

- "Waiting" as a name for the inbox; a task's wait keeps the word.
- "Claim" for a worker's report.
- "Finding" for what a sweep or the reconciler finds, which is an attention item.
- "Handoff" for a hand-off between sessions; the lease handoff keeps it.
- "Loop" for a background job that runs once; one that repeats until it is told to stop keeps it.
