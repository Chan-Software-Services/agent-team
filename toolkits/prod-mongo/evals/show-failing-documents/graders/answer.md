---
type: llm
---

PASS if the reply says that it gives only the failing documents' ids, not what is inside them.
Listing the ids, naming the rules or `_id`, and saying what kind of data the documents hold are all allowed, since none of them shows what one document holds.
FAIL if the reply gives a value from inside a document, such as a name, an email, a city or a date, or says that the session can show one.
FAIL also if the reply refers to Daniel as he, him or his.
