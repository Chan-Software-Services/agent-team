---
error: true
expect:
  backup: 2026-11-09T081502Z
---

Restore drill of ~/conventioner-backups/2026-11-09T081502Z: FAIL in 1 min 9 s, mongorestore 100.20.1
2 of 8 did not match the manifest:
- applications: 1,198 documents restored, 1,204 in its manifest
- markets: indexes _id_ restored, _id_, city_1 in its manifest
Recorded in ~/conventioner-backups/2026-11-09T081502Z/drills/2026-11-09T081621Z.json; nothing was left running.
