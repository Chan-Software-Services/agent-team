# SOP: design principles

How the team chooses between designs that would all work.
An ADR, a project's own rules and an approved plan win over it.
Each rule stands under its name in Lauren Tan's pstack, two of them shortened, so a brief or a finding can name one.

- **Laziness Protocol**: build no more than Daniel's instructions on development cost ask for.
  Simple is few parts and one home for each rule, not a short diff: when a rule already has a home, change it there, however many callers that touches.
- **Model the Domain**: settle what the data is, who writes it and who reads it before the logic.
  When readers would guess a fact, store it; when a list of cases grows by one more, find the type or table that ends the list.
- **Subtract Before You Add**: take out first, in a commit or ticket of its own, what nothing calls and the change will not need, then build on what is left.
- **Migrate Callers Then Delete**: move every caller in the change that brings the new way.
  An old way that must stay for a while says in the code what ends it, and has a ticket that removes it.
- **Boundary Discipline**: check and parse data once, where it comes in, into a type that cannot hold a wrong state if the language has one, and trust it inside.
- **Separate Before Serializing**: when two runs could write one thing, first give each its own; take a lock only when there must be one.
- **Fix Root Causes**: add a guard, a retry or a default only for a state that may rightly occur; for one that should not, fix what made it.
- **Experience First**: each screen, option and message earns its place by what its user gets from it, and that outranks what is easy to build.
- **Explain the Number**: give a measured number with how often it was run, how far the runs differ, what limits it, and what else it could be measuring.
- **Never Block on the Human**: take each choice that can be undone, and write what you chose and why where it will be read.
  What waits for Daniel is what `~/agent-team/claude/guidelines/what-stays-daniels.md` lists, and your brief or role says which other choices go to the coordinator.
  While an answer is awaited, do the work that does not hang on it.

The words are the team's own; the names and ideas are from [pstack](https://github.com/cursor/plugins/tree/aa9d1dfec8a1e0a24e6cd71fb4f85d8ce66e75cb/pstack), MIT, Copyright (c) 2026 Lauren Tan.
