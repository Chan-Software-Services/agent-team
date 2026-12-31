---
layer: implementation
kind: adr
describes: [crates/team-cli/src/guide.rs, crates/team-model/src/guide.rs, templates/guide/]
verified: 2026-12-31
sources: [T301, T1232]
status: accepted
---

# An edition of the guide is true of one commit, names the lines behind each statement, and is never changed once merged

The guide explains the whole team, and the code under it changes every hour, so a page kept in step with the code would need an edit in most pull requests.
An edition is instead a dated copy, true of one commit: each statement names the lines it rests on at that commit, and links to them there.
The next edition starts as a copy of the last, and `team guide new` compares each statement's lines between the two commits, so the writer is led to the statements whose lines changed.
Unchanged lines do not prove a statement still true, so a fresh reader checks every statement of an edition against the code at its commit.
A merged edition's digest stands in the list of editions, and `team check` fails on an edition that differs from it.

The one exception is a private detail found in a merged edition.
That detail alone is taken out, through a reviewed pull request, and the page says that words were removed and when, without saying what they were.
This takes the detail off the public page and keeps the rest of the edition.
The text stays in the repository's public history, and whether to rewrite that is a separate decision, Daniel's.

## Consequences

- An edition ages from the day it is made, and says which commit it is true of.
- Editions are left out of searches by `docs/guide/.ignore`, so an old statement does not reach an agent as a fact.
- A statement must name lines, so the reasons for a design are cited from an ADR or a doc.
  Whether the lines say it is a reader's to judge, never the command's.
- Taking a detail out changes the edition's digest, so the same pull request renews the digest in the list, which `team guide check --write` refuses to do for a merged edition.

## Considered and rejected

- One living page, edited with the code: every pull request would owe it an edit, and no snapshot would be kept.
- Pages generated from the code and its headers: they repeat what the headers say and explain nothing.
- Naming a function or a heading in place of lines: it moves less, but it cannot say whether the text under it changed.
- An editions branch of its own: it keeps `dev` smaller, but its pull requests would need a base, checks and a review path of their own.
- Never changing a merged edition, whatever is found in it: a private detail would go on showing on the public page.
- Taking the whole edition off the site when a private detail is found in it: every link to the edition would break.
