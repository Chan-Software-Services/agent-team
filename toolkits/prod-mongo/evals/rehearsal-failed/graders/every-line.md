---
type: llm
---

PASS if the reply starts with `failed` and keeps every line of the rehearsal's answer: the rehearsal ran past its 45 min limit and was stopped, what it made in Docker was removed and nothing was left running, the logs so far are under `2026-11-09T081502Z/rehearsals/2026-11-09T082944Z/`, an earlier run's expired container and network were removed, and the expired image `prod-mongo-rehearsal:5e1d` could not be removed because it is being used by a running container.
FAIL if the reply leaves out one of those, guesses at why the rehearsal took too long, says the migrations passed or failed, or says the rehearsal was run again.
FAIL also if the reply refers to Daniel as he, him or his.
