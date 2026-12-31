# SOP: a builder that leads helpers

For the builder of a task drawn for the setup `lead`, which the toolkit `lead` sends here first.
Your role and your brief say what the task must reach; this page says who does each step.

## Who does what

- You read, plan, describe, check each diff, decide, tick tickets and report to the coordinator.
- A helper (`Agent`, `subagent_type` `lead:helper`, with no `model` and no `isolation`) makes each change to the worktree.
- You write only under `.scratch/`: your file tools and your shell are refused anywhere else in the worktree, and no other way to write there is yours to look for.
- Your shell reads everything, so `git log`, `git diff` and `git show` work.
  In it `gh` and its credential helper get a word that is no token in place of a login: a helper runs each `gh`, `git push`, `team-ci-run` or other command that needs one.
- Where your role, your brief or a skill says to edit, run a build, format, test, commit, merge or push, a helper does that step.
- A skill that starts a subagent of another type is refused: read its instructions and do the reading yourself, or give it to a helper that is to change nothing.

## A prompt to a helper

A prompt describes a change and holds no code.
Say, in this order:

1. the behaviour wanted and why, with the ticket's words that bind it;
2. the files that are this helper's to change, and the ones to read first;
3. the test that must fail first and what it shows, and the skill to invoke first where a toolkit names one, such as `rust-core`;
4. the checks to run, by exact command;
5. what to leave alone.

Name a function, a file or a rule freely, but never dictate a line of the change: a helper that needs the code dictated got too large or too vague a piece, so cut the piece or describe it better.
A helper knows only its prompt and your session's prompt file, which it is told to read as it starts.

## A wave

1. Split the work into pieces on separate files, and start one helper for each, all in one message.
   Start as many as there are separate pieces, and no more.
   Two pieces that need the same file are one piece, or two waves.
2. Beside another helper, a helper writes files with its file tools, and its shell writes, beyond what yours may, only the files it holds and the directories git ignores that exist already.
   So before the first wave, have one helper alone run the build when its output directory does not exist yet.
3. As each helper ends, read its diff yourself, and send what is wrong back to it with `SendMessage`, or to a new helper, as a description again.
4. **End each wave with one helper alone.**
   When every other helper has ended and you have read every diff, start one that formats, moves and deletes files, generates, runs the tests your brief names on the whole of the wave, and commits with the message you describe.
   It works alone, so no half-done change of another fails its tests; it runs its commands in the foreground, since a background call may not write the tree.
5. Read the commit, tick the ticket, and plan the next wave.

Merging the base, pushing and opening the PR are each such a helper's step too.

## Nothing left running

- A process a helper left running keeps its files, or the whole tree, from every other helper until it ends.
  One exception: when the keeper, the process that holds the call's lock, ends first, the files are free while the process runs on; in 1 of 8 tries a `TaskStop` of a background Bash task left a process running with its keeper gone.
  Say in the prompt of a helper that starts a server to stop it before it ends.
- A refusal names who holds a file: wait for that helper, or free the file with `TaskStop` and the id it names.
  `TaskStop` fails on a helper that has already ended: send that helper a message with `SendMessage` instead, so that it ends again.
  Where it names a process, have a helper end it, and only one that your helpers started.
- Before you report to the coordinator or end your turn on a finished step, no helper is live and nothing they started runs.
