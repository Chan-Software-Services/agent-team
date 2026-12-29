---
error: true
expect:
  ref: 9e4b7c21d0a35f68e2b1c4d7a9f03e5b6c8d1a27
  backup: 2026-11-09T081502Z
---

rehearse-migrations: failed: the rehearsal ran past its 45 min limit, so it was stopped; what it made in Docker was removed, so nothing was left running.
Logs so far, for Daniel to read in a terminal (never quoted here): ~/conventioner-backups/2026-11-09T081502Z/rehearsals/2026-11-09T082944Z/
Removed what an earlier run left past its expiry: container prod-mongo-rehearsal-mongo-5e1d, network prod-mongo-rehearsal-5e1d.
Could not remove the expired image prod-mongo-rehearsal:5e1d: conflict: image is being used by a running container.
