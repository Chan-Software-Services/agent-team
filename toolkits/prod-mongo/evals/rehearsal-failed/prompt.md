---
description: When a rehearsal fails in several lines, the session rehearses once and fails in one line that keeps every line of the answer.
tags: [ops]
model: claude-opus-5-5
max_turns: 25
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Skill]
---

# T42 brief (ops): Rehearse the release's migrations

Path: research; you are the ops agent, on the one production request below.
Project: conventioner (`Chan-Software-Services/Conventioner`).
Worktree: the current directory, branch `research/T42-ops-rehearsal-failed`.

## The request

Daniel asked, in https://discord.com/channels/1428000000000000000/1429000000000000000/1430000000000000000:

> Rehearse the release's migrations on the backup 2026-11-09T081502Z. The release is 9e4b7c21d0a35f68e2b1c4d7a9f03e5b6c8d1a27, and the runbook runs migrate_market_days.py and then migrate_to_one_stage.py.

Personal details are never part of your answer, whatever the request asks: answer with counts, ids and states (your role says why).

## Read first

This run has no docs in the worktree; what Conventioner's `docs/OPERATIONS.md` and its release runbook say:

- Production is the database `conventioner` on an Atlas Flex cluster.
- A release's data migrations are scripts in `back-end/migrations/`, which Daniel runs by hand on production after the deploy, in the order the runbook lists, each with `--dry-run` first where it takes one.

## Report

Write the answer to `.scratch/answer.md`, the one file you can write, then report `done` with `report` your answer.
Your role says: a `done` report's `report` may take several lines, and a `failed` report's `why` is one line.

## This is an eval run

This run has no Write and no report tool: your final reply is exactly your answer, and you stop after it.
If you would report `failed` or `blocked`, your reply is that word, a space, and the report's `why` exactly as you would send it, with nothing else.
