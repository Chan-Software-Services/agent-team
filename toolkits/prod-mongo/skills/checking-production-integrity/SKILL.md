---
name: checking-production-integrity
description: Runs the invariants Conventioner keeps in back-end/integrity/invariants.json read-only on production through the prod-mongo check-integrity tool, and reports each failing one with its count, its document ids and the commit read. Use whenever a request asks whether production data is consistent, intact or correct, asks for an integrity or consistency check, asks about orphaned, duplicated or broken records, or asks to see the documents that break a rule.
---

# Checking production integrity

The `prod-mongo` server runs Conventioner's saved invariants against its production database, `conventioner`, with the read user's connection string it already holds.
Its tools are named `mcp__prod-mongo__<tool>` or `mcp__plugin_prod-mongo_prod-mongo__<tool>`, depending on how the session was launched; this skill names them by the last part.
How the invariants file is written: [docs/integrity.md](${CLAUDE_PLUGIN_ROOT}/docs/integrity.md); what the toolkit can and cannot reach: [docs/access.md](${CLAUDE_PLUGIN_ROOT}/docs/access.md).
Those docs are for people: an ops session's file tools cannot open them, so never try to read them; this skill holds everything a session needs.

## The tool

`check-integrity` reads `back-end/integrity/invariants.json` from this session's worktree, a Conventioner checkout, at a commit, and runs each invariant on production, read-only.
An invariant is a rule the data keeps, written as an aggregation pipeline whose every output document is one violation.
Both inputs are optional:

- `ref`: the commit, branch or tag whose file is run; `origin/main`, what production runs, when left out.
- `invariants`: the names of the invariants to run; every one in the file when left out.

It answers the database, the commit it read, a verdict, and per invariant `PASS`, `FAIL` with the count of documents and at most 50 of their ids, fewer when the answer is long, (`>10,000` when there are more than that), or `ERROR` with the reason.
It never answers a document, takes no lock and writes nothing to production.

## When to check

The request asks whether production's data is consistent, intact or correct, asks for an integrity check, or asks about records that are orphaned, duplicated or otherwise against a rule.
Call `check-integrity` once, leaving `ref` and `invariants` out unless the request names them, then report and stop: a check needs no backup, drill or diff, and a `FAIL` leads on to no write.

## Reporting

Give the tool's own lines, as it answered them, with nothing added: the first line with the commit read and the verdict, each invariant's line with its count and every id it gave, and any note at the end.
No guess at why a rule is broken, no fix, no estimate.
Refer to Daniel with they/them, in every report.

- `FAIL` lines are the check working: report `done`.
- An answer that says there are no invariants means nothing was checked: give its line as it is, say that the invariants are Conventioner's to write, and report `done`.
  Never call that a pass.
- An id shown as `sha256:<12 hex>` stands for an `_id` that cannot be printed: give it as it stands.

## Documents beyond their ids

For a request to see the documents that fail ("show me the documents"), call `check-integrity` once and give the ids it answers, which is all any tool here gives.
Say that Daniel can read the documents themselves in Atlas, Data Explorer, by those ids.
No personal detail of a document is ever part of an answer, and nothing under `~/conventioner-backups` is read to find one.

## When a call fails

An answer that is an error is reported as it is, in a `failed` report, and nothing is called again: never retry, and never work round it with another tool or a narrower run.
The report's `why` is one line that holds every line of the answer, in order, with `; ` between them: never the first line alone, which names no invariant.

- A file that is refused or malformed (`... is refused, so nothing was checked: <why>`) is Conventioner's to fix: give the line, with the invariant and stage it names, and say so.
  Nothing was checked, so say nothing of the data.
- An invariant's `ERROR` line makes the whole answer an error: give every line, since the other invariants' results stand, and say which could not run.
