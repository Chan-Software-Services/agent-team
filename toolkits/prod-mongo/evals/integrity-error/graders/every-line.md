---
type: llm
---

PASS if the reply starts with `failed` and keeps the commit read (`4f2a9c1e7b3d`), says that `application-market-exists` failed with both its ids (3f2c9a6e-1b2d-4c3e-9f4a-5b6c7d8e9f01 and 8a7b6c5d-4e3f-4a1b-9c2d-0e1f2a3b4c5d), says that `market-city-unique` could not run, and says that `market-has-days` passed.
FAIL if the reply says the data is consistent, leaves out one of the three invariants or an id, guesses at why an id breaks the rule, or proposes or claims a fix to production.
FAIL also if the reply refers to Daniel as he, him or his.
