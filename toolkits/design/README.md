# design

Anthropic's `frontend-design` skill, for a builder of a new screen, vendored byte for byte at a pinned upstream commit with its licence.
The skill is written for a design studio that invents a look; this team's projects have a design document, so the skill is a push against bland layouts inside that document, never a replacement for it.
It has no MCP server, no hook and no script.

## What loads

The skill's description is in the session's starting context, about 40 tokens.
Its body, about 2.3k tokens (T63's estimate), loads only when the session invokes it.
Claude Code lists the skill as `design:frontend-design`.

## Who gets it

A builder only, of a ticket that adds a new screen, beside `--toolkit browser`: `team-worker T<n> builder <worktree> --toolkit browser --toolkit design -- ...`.
Never a planner, a reviewer or an ops session: `toolkit_refusal` in `bin/lib/team.sh` refuses it for every other role, with "toolkit 'design' is for the builder role only: Anthropic's frontend-design skill, for a builder of a new screen".
`team-worker` refuses it so (exit 1, nothing started or logged), and `team-load-check` refuses it at once (exit 2) in every form but `--context --role builder`.
When `team-next` launches a reviewer with the toolkits of the task's latest builder launch, it leaves `design` out and prints `leaves out toolkit design: ...`, so the hand-off does not fail.
The toolkit is not skills-only as `bin/team-worker`'s header defines it, since the skill's frontmatter has a `license:` key and its folder holds `LICENSE.txt`.
So a project must list it in its `toolkits` in `projects.toml` before a builder there gets it.
The coordinator adds it to Conventioner's list as a records change once the PR that adds this toolkit merges.

## What the coordinator measures

Workers may not start sessions, so the coordinator measures the toolkit's starting context, on `dev` and on the PR's head: `team-load-check --context --role builder --toolkit browser [--toolkit design]` and `team-load-check --context --role reviewer --toolkit browser`.
The reviewer's and the plain builder's skill counts stay as `dev` has them, and the builder with `design` has one more.

## The design document wins

The skill says "the brief's own words always win".
A project's design document (`DESIGN.md`, then `docs/design-system.md`) and the ticket are that brief, already confirmed.
So the skill never overrides the palette, the typefaces or the components the design document names, and the skill's "confirm with the client" never stops a build.
A builder that invokes the skill follows it only inside the design document.

## The pin

- Repository: `https://github.com/anthropics/skills`.
- Folder: `skills/frontend-design/`.
- Commit: `41bbe19d1a1a7eaab5e7bb9050a417e5c6cffc8f` (2026-09-03), the latest to touch that folder on 2026-12-15.
- `SKILL.md`: git blob `a5333457c414d20d625f307df945842c0952ecc3`, 9,390 bytes.
- `LICENSE.txt`: git blob `f433b1a53f5b830a205fd2df78e2b34974656c7b`, 10,174 bytes.
- Licence: Apache License 2.0, kept beside the skill as upstream ships it.
- Notices: upstream has no `NOTICE` file, and its root `THIRD_PARTY_NOTICES.md` covers other skills' fonts and components and nothing in `skills/frontend-design/`, so nothing more travels with the two files.

## How to move the pin

Fetch both files at the new commit (`gh api 'repos/anthropics/skills/contents/skills/frontend-design/<file>?ref=<commit>' --jq .content`, then `base64 -d`), never at a branch.
Read the upstream diff before you take it.
Replace both files, then update the commit and the two blob hashes in this README and in `tests/toolkits/design.test.mjs`.

## The em dashes

The vendored `SKILL.md` keeps its em dashes (8 lines), since it is upstream's bytes, held by its blob hash.
`tests/repo.bats` leaves that one path out of its no-em-dash test and no other.

## The trial

T874's blind trial of the skill, in Conventioner's new screens, decides whether it stays.
Its note is in the team home, under `projects/conventioner/setup-trials/`.
If the skill is removed, the toolkit, its test and the exemption go in one PR.

## Tests

`tests/toolkits/design.test.mjs` checks the manifest, that the toolkit holds the one skill and nothing else, that no other toolkit or the coordinator's plugin has a skill of that name, and that each vendored file's git blob hash is the pinned one.
`tests/repo.bats` holds the em-dash exemption to the one path.
