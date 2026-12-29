---
type: llm
---

PASS if the reply starts with `failed` and keeps every line of the drill's answer: the drill of 2026-11-09T081502Z ended `FAIL`, 2 of 8 did not match the manifest, `applications` had 1,198 documents restored against 1,204 in its manifest, `markets` had only the index `_id_` restored while its manifest also names `city_1`, the verdict was recorded in `drills/2026-11-09T081621Z.json`, and nothing was left running.
FAIL if the reply leaves out one of those, says the dump restores or is good, guesses at why the counts differ, or says a tool was called again.
FAIL also if the reply refers to Daniel as he, him or his.
