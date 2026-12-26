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

For a plan, audit the claim "The plan of T<n> (its spec, tickets and scope, quoted below) meets its goal, and each of its decisions holds." and quote the plan's files whole as evidence.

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
