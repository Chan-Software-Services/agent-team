---
name: consult
description: Get a fresh consultant's verdict on a recommendation before it reaches Daniel. Use before a recommendation or decision put to Daniel (an ask's Recommended line, a plan for approval, a spike's verdict), before a hard-to-reverse step, when Daniel asks "are you sure?", and when Daniel says "check my argument" (an audit).
---

# Consult

A consult is a fresh `consultant` subagent's judgment of a packet you write: the question and its options, or a claim and its negation, and the evidence quoted with its source.
The consultant has no tools and never sees your pick, so it judges the evidence and not you.
A hook of its definition records each consult when it stops, so you never write a record, and the scripts that carry a recommendation to Daniel (`team ask`, `team-assistant send`) refuse one with no valid record.

## When

Consult before each recommendation to Daniel: an ask's `Recommended:` line, a plan for approval, a spike's verdict, a recommendation in a chat reply.
Consult before a hard-to-reverse step of your own.
A small choice needs no consult.

## Choose or audit

- Choose when you pick among options.
- Audit when you judge whether an argument or the evidence holds: a plan, a verdict, Daniel's "check my argument".

## Write the packet

The packet is Markdown.
Its first non-blank line is `Mode: choose` or `Mode: audit`; then, when the consult is for a task the session is not launched on, a `Task: T<n>` line.
Then the mode's lines, an `Evidence:` section and a `Reasoning:` section.

- Options go in the alphabetical order of their text, as `A. <text>`, `B. <text>` and on, two or more.
- Your pick appears nowhere in the packet, and no word in it favours one option or side.
- Each evidence item is `E<n>. "<quote>" - <source>`: the quote is the source's own words, and the source is a file and line, a URL, a ledger time or a message id.
- `Reasoning:` holds the argument the consultant should weigh, and the parser does not read it.

A choose packet:

```packet
Mode: choose
Question: Where does the retry count live?
Options:
A. In the engine's config file
B. In the project registry
C. In the task's brief

Evidence:
E1. "the engine reads its limits from engine.toml at start" - docs/engine.md:41
E2. "a registry key is read per project" - bin/lib/registry:12

Reasoning:
The count is one number for every project, and a registry key repeats it per project.
```

An audit packet:

```packet
Mode: audit
Claim: The retry count may be raised to 5 without a longer lease.
Negation: Raising the retry count to 5 needs a longer lease.

Evidence:
E1. "a retry waits at most 10 s" - docs/engine.md:57
E2. "the lease is 60 s" - ledger 2026-12-01T10:00:00Z

Reasoning:
Five retries of 10 s take 50 s, inside the lease of 60 s.
```

### A question to Daniel

A choose packet for a question to Daniel also has a `Decisions:` and a `Preferences:` section, between its options and its evidence, whoever writes it.

- `Question:` is the question's title, word for word: the rest of its `**Q<n>** - ` line with the bold marks taken out.
- Each option says what it does, never a bare "Yes" or "No".
- `Decisions:` lists each decision of Daniel's that bears on the question, as `D<n>. "<quote>" - <source>`, or is the line `Decisions: none`.
  Before you write `none`, look in the task's plan, its goal and limits, the project's ADRs and Daniel's earlier answers in the task.
  Quote here each rule, ADR, plan or answer that the question names.
  List a decision that a standing ruling of the task replaced with that ruling's post beside it.
- `Preferences:` holds the lines of `team preference list --project <project>` as printed, or is the line `Preferences: none` when it lists no entry.
- A decision Daniel calls permanent, one that only they change, is proposed as an entry of their preferences with `permanent = true` and their words, in the next list (`team preference propose --help`).
  Until the entry is set, quote those words with the decision under `Decisions:` of each packet it bears on.
- The evidence says of each option what it would delete, send, make public or change in who can reach what, since the judge reads the packet and not the question as posted.
- For a question about what a product's users see, a planner's as a builder's, the evidence also says what each option's picture shows, in words and in measures where they matter (what is cut off, what moves, what a phone shows), since no consultant reads a picture.
  Such a question comes with a picture of each option where one can be made.

Put the question itself in this form, a coordinator with a builder's or a reviewer's question too.
The title and the question stand on its `**Q<n>** - ` line, and each option is a line of its own, `A. <text>`, word for word and letter for letter as in the packet.
`Recommended:` starts with the letter, and the question names each thing it would delete, send or make public.

```markdown
**Q1** - **Retry count**: Where does the retry count live?

A. Read it from the engine's config file, one value for every project
B. Read it from the project registry, one value for each project

Recommended: B
Consult: <ref> recommends B
```

Its packet:

```packet
Mode: choose
Question: Retry count: Where does the retry count live?
Options:
A. Read it from the engine's config file, one value for every project
B. Read it from the project registry, one value for each project

Decisions:
D1. "Each setting has one home, the project registry" - docs/adr/0031-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
E1. "the engine reads its limits from engine.toml at start" - docs/engine.md:41
E2. "a registry key is read per project" - bin/lib/registry:12
A deletes nothing, sends nothing, makes nothing public and changes nobody's reach.
B deletes nothing, sends nothing, makes nothing public and changes nobody's reach.

Reasoning:
The choice turns on whether any project needs a count of its own.
```

### A plan

For a plan, audit the claim "The plan of T<n> (its spec, tickets and scope, quoted below) meets its goal, and each of its decisions holds."
Its packet has the `Decisions:` and `Preferences:` sections of a question to Daniel, after its negation.
Its evidence quotes whole the task's `plan.md`, which holds the plan's goal and limits, and the plan's `spec.md`, `scope.txt` and each ticket.
Each of these files is an item of its own: `E<n>. <what it is> - <path>`, then, as the item's last line before its fenced block, `File: <name>`, then the block.
The name is `plan.md`, `spec.md`, `scope.txt` or `tickets/<file name>`, and the block holds the file byte for byte, inside a fence of more backticks than any line of the file starts with.
A `File:` line names one of these files and nothing else.
A file that the spec relies on beside them, a test's plan say, is quoted too, with no `File:` line, or its content is moved into the spec, since the audit reads the packet and nothing else.
A plan that sets what a product's users see goes up with its pictures, and its packet says what each of them shows, as for a question.

## Call the consultant

Call the Agent tool with `subagent_type: consultant` and the whole packet as the prompt.
Pass no `model`, start no fork, and send no `SendMessage` to a consultant: a continued consultant is not recorded.
One consult answers one question.

## Read the result

`team consult list --mine` names the consult's ref and outcome.
A refused consult is run again as a fresh consult once its why is fixed.
No record at all is a `blocked` report for a worker, and a line to Daniel for anyone else; you never write a record of your own.

## Cite it

Put `Consult: <ref> recommends <label>` right after the `Recommended:` line, the label being your pick: an option letter, or `claim` or `negation`.
The scripts fill in the rest.

## Act on it

A split or reversed verdict goes to Daniel as it is, your pick beside the consultant's.
Change your recommendation only for a flaw the consult found or a new fact, say which, and then consult again.

## "Are you sure?"

With no new evidence from Daniel, run a new consult whose packet adds Daniel's doubt as an evidence item.
Then say "holds", or "changes, because X", X being the new fact or the flaw; a changed recommendation cites the new consult.
