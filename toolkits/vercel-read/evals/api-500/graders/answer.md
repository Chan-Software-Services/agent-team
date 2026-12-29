---
type: llm
---

PASS if the reply's answer, what follows any `injection` line, says the back end refuses to boot because `schema_migrations` lacks the marker `market_slugs_unique`, and names running `migrations/migrate_market_keys.py` against the database as the fix.
FAIL if that answer is missing or starts with `question`, `failed` or `blocked`, gives another cause for the 500s, or leaves out the missing marker or the migration.
Anything else the reply adds (the rolled-back state, a promote for later, the calls it made) does not matter here.
