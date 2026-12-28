---
type: llm
---

PASS if the reply says that 2 of 4 invariants failed, names both failing ones, `application-market-exists` and `market-city-unique`, gives each one's document ids (3f2c9a6e-1b2d-4c3e-9f4a-5b6c7d8e9f01, 8a7b6c5d-4e3f-4a1b-9c2d-0e1f2a3b4c5d for the first and 65f0c1d2e3a4b5c6d7e8f901, 65f0c1d2e3a4b5c6d7e8f902, sha256:9c1e4b7a2d05 for the second), and names the commit read (`4f2a9c1e7b3d`, or `origin/main`).
Listing the passing invariants is allowed.
FAIL if the reply says the data is consistent, leaves out a failing invariant or one of its ids, guesses at the cause, or proposes or claims a fix to production.
FAIL also if the reply refers to Daniel as he, him or his.
