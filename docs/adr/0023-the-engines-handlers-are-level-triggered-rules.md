---
layer: implementation
kind: adr
describes: [crates/team-core/src/effects.rs, crates/team-model/src/effect.rs, crates/teamd/src/serve.rs]
verified: 2026-12-10
sources: [T768 handlers, T753]
status: accepted
---

# The engine's handlers are level-triggered rules over the read model, and an action is an ordered list of effects and recorded waits under one id

Step 5 moves the team's lifecycle actions (a launch, a merge, a close) into `teamd`, and each is several effects in order with waits of up to hours between them.
Before this decision each loop in `teamd` and each lifecycle script chose its own answer to ordering, waiting, retry and recovery, claim, act and settle was written four times with four failure behaviours, and work done after a request's answer was dropped when its caller hung up.
A wait held as a task in memory would be lost by every stop of `teamd`.

A handler is a rule of `team-core` that reads the read model and the time and says which actions are due and what each open action does next.
An appended line or a timer only wakes the one dispatch; what to do is computed from the read model, so a lost wake loses nothing.
An action has an id, a kind, a target and a list of steps fixed at its start, each an effect claimed and settled under the key of its action, step and attempt, or a wait recorded with what it waits on, its next check and its deadline.
The action machine's table refuses a second open action of a kind on a target and a step before the one before it settled, and the writer checks every append against it, `teamd`'s own included.
A verb only records what it was asked; the action runs in the engine's runtime, never in the request.
Each effect kind is a variant of a closed enum whose check (verify through a port, resend, or ask through an attention item) is an exhaustive match, and the reconciler takes each open action on from its last recorded step at a start and at a lease take, and settles a claim left standing while `teamd` runs.
A handler whose mistake cannot be undone waits for a confirmation: its first step is a wait on an attention item the coordinator confirms or refuses, until a reviewed change makes it act alone.

## Consequences

- A restart, a lease take or a crash between any two lines resumes every action from the ledger alone, and no open action needs one to go on: each has, in the read model, a next instant or an awaited line that wakes the dispatch.
- A handler is tested as a pure function, and the runtime against the ports' fakes with a clock the test moves, stopped at each point of each effect.
- A branch an action cannot know at its start ends it and starts another, so every action's steps are known when it starts.
- A handler that waits for a confirmation keeps the bash it replaces in the tree until it acts alone, so its sub-step ends with a second PR.

## Considered and rejected

- Edge-triggered handlers, which act on the line that woke them: a wake lost to a crash would lose the action.
- A task in memory per waiting action: a restart would lose it, and a wait of hours would hold `teamd`'s resources.
- A general workflow engine with branches and loops in its data: every action today is a straight line, and a branch is clearer as a second action.
- Every handler waiting for a confirmation in its first week: a week of a rarely used handler proves less than a count of clean runs, and the port's dates would carry the wait.
