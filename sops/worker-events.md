# SOP: a session's rare events

A role prompt holds only what most of its sessions need, so what a session does on an event few of them meet is here, and its role says when to read it.
Each section names the roles it is for; the coordinator's own steps for these events are in its manual and skills.

## A send finds two coordinators

For the topic and the assistant, which send to `coordinator`; a work session reports through the `report` tool and sends it nothing unless that tool is missing or fails.

When a send to `coordinator` fails with "N agents are named 'coordinator'", send it again at once to `coordinator [<ref>]`, the row "on this machine" most recently active, never one on another machine, and say nothing else, since the coordinator's sweep raises the twin.

## Report tool

For the planner, the builder, the reviewer and ops, when the `report` tool is missing or answers that `teamd` has not answered:

- Send `T<n> BLOCKED report-tool <the tool's answer's first line, or "missing">` to `coordinator` with SendMessage, and wait.
- Once the coordinator answers that `teamd` serves, report again with the same kind and fields: `team mcp` sends it under the same id, so it is logged once.
- A tool still missing once `teamd` serves, or a refusal saying the sender runs in no launch's process tree, is a limit `teamd` cannot mend: `team mcp` starts only with the session, and `teamd` takes a report only from a launch's process tree, so only a new start of the session mends it. Send `T<n> BLOCKED report-tool <that line> after teamd serves` once, and wait.
- Never send a report's content as a message: the coordinator logs no worker's report by hand.
- A send that finds two coordinators goes as "A send finds two coordinators" says.

## On STOW

For the builder:

- On `T<n> STOW`, finish or abandon the current step (with a no-mistakes run active, wait for it first and say so in `handoff.md`), then commit what is unfinished as `wip: <what is unfinished>` on the task branch and push it, unless a Disclosure section holds your pushes: then push nothing, and the checkpoint keeps it on the team home's `wip/` until the review passes.
- Then write `.scratch/task/handoff.md` (done, next, anything odd) and report `paused` with `why` `stowed`.
- In a ticket worktree, commit and report without pushing: the checkpoint keeps the ticket branch.
- Never rewrite a `wip:` commit later: carry on from it with new commits.
- A test or gate run killed or aborted while a `T<n> STOW` waits is never a failure to fix: note it in `handoff.md` and run it again on resume.

For the planner and the reviewer, who have nothing to commit:

- On `T<n> STOW`, write `.scratch/task/handoff.md` (done, next, anything odd) and report `paused` with `why` `stowed`.

For the builder, the planner and the reviewer, in that same report:

- Add `work_left` `false` when nothing of yours is left: every report your brief asks for is made, by you or a session before you, and no message since asks you for more; waiting for a review, the checks or a merge is nothing left, and waiting for the answer to a question of yours is work left.
- Leave it out in every other case, and when in doubt: a worker that leaves it out is brought back, and one that wrongly says `false` is forgotten.

For the topic:

- On `T<n> STOW`, write `.scratch/task/handoff.md` (where the conversation stands, the last message id you read, what you were about to post) and reply `T<n> PAUSED stowed`.

For the assistant:

- On `ASSISTANT STOW`, write `assistant/handoff.md` in the team home, your stow note: each open topic with its thread id and what it waits on, each message of Daniel's not yet answered with its id, and each hand-off in flight.
- Then reply `ASSISTANT PAUSED stowed` to `coordinator` and start nothing new.

An ops session is never stowed: `team-stow` and `team-handoff` end it.

## On a resume

For the builder, the planner and the reviewer: read `.scratch/task/handoff.md` first when it exists, and delete it once the work it describes is done.
The assistant's digest prints its stow note, with the same rule.
For the topic: read `.scratch/task/handoff.md` when it exists, `notes.md` and `team-thread history T<n>` before you post, then tell Daniel in a line that you are back and where you were; delete `handoff.md` once you have.

## When GitHub is unreachable

For the builder, the planner, the reviewer and the topic:

- On a GitHub network failure (a push, `gh` or a fetch that cannot reach GitHub, or the hook's "the team is holding" block), report `paused` with `why` `offline <what failed>` (the topic sends `T<n> PAUSED offline <what failed>`) and wait, without retrying; that block is the hold, not a denial to report as BLOCKED.
- On `T<n> HOLD`, do what STOW does, without pushing, and report `paused` with `why` `held` (the topic replies `T<n> PAUSED held`).
- On `T<n> RESUME`, the builder pushes what was held and goes on; the planner, the reviewer and the topic go on where `handoff.md` says.

The assistant's hold is in the hook's block itself: keep talking with Daniel, and touch no GitHub.
