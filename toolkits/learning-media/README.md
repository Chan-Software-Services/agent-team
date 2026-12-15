# learning-media

Quizzes, interactive explainers and Manim videos that Daniel learns from, made in rounds with Daniel.
Each round goes brief, an outline Daniel approves, a draft, the agent's check of its own render, Daniel's markup, a revision, and an export Daniel asks for.
The `media` command (`scripts/media`) keeps each piece's files and rounds, checks a draft in headless Chromium and exports it; `docs/rounds.md` says how a session walks the rounds.
This version makes quizzes with the question types `single`, `multiple` and `truefalse`; explainers, videos, the review page and the skills come with later versions.

## Words

- A piece is one quiz, explainer or video, named `<kind>/<slug>`, as `quiz/planets`.
- The media home is the directory that holds Daniel's pieces, one directory each under `quizzes/`, `explainers/` and `videos/`.
- A round is one draft's way from its check through Daniel's markup to the revision that answers it; it is numbered from 1, which starts when Daniel approves the piece's outline.
- The piece's outline is its `outline.md`: the plan of the piece (its questions, sections or scenes) that Daniel approves before any draft.
  It is not the team's Outline of a plan.

## Who uses it and how to start it

The toolkit is for Daniel's own Claude Code session alone, started with `claude --plugin-dir ~/agent-team/toolkits/learning-media`.
It ships scripts, so it is not skills-only, and no project lists it in the registry's `toolkits`: `team-worker` refuses it to every worker launch.
The command runs on its own too: `~/agent-team/toolkits/learning-media/scripts/media --help` prints its usage.
It needs Node 24 and `servers/node_modules` (`~/agent-team/servers/install`); `media doctor` names each tool it needs and the line that installs a missing one, and installs nothing itself.

## Set up

Daniel decided on 2026-12-15 (Q2) that pieces live in a media home of their own, outside this public repository.

1. Daniel makes a private GitHub repository under their own account, for example `learning-media`, and clones it to `~/learning-media`.
   This is Daniel's step: the toolkit runs no git command that writes, and it works the same on a plain folder.
2. To keep it elsewhere, Daniel sets `LEARNING_MEDIA_HOME` to its absolute path (a leading `~` is expanded); a relative path is a usage error.
3. `media doctor` checks the tools and the media home.

`media` refuses a media home inside the agent-team checkout it runs from, or inside any other clone whose `origin` names the same GitHub repository by an HTTPS or an SSH URL, before it writes anything.
`media new` makes the media home when it is missing, with a `.gitignore` holding `*/*/work/` when there is none, so renders and screenshots stay out of its git.
Committing and pushing there is Daniel's, or their session's on their word.

## What loads

- No MCP server, no hook and no role file.
- No skill yet: the skills come with later versions.
- `scripts/media` runs only when a session or Daniel calls it; its check of a quiz starts Playwright's headless Chromium for the check alone, and closes it.

## What it costs

- Nothing in the starting context of a session yet, since the toolkit has no skill.
- A quiz's check takes about 5 seconds: the quiz taken right and wrong at 1280x800 and 390x844, and about 25 screenshots under the piece's `work/check/`, which the agent reads.
- No request leaves the machine: the built page loads nothing and stores nothing.

## Tests

`tests/toolkits/learning-media.test.mjs` checks the plugin's layout and manifest, that it is not skills-only and no project lists it, `NOTICE.md`'s entries, this README's sections, the media home and its refusals, `new`, `status`'s next steps, `approve`, the round rules, the lock, a check stopped mid-way and `doctor`.
`tests/toolkits/learning-media-quiz.test.mjs` checks each question type's validation and marking, the built page in Chromium (every type answered right and wrong, the keys, "Take again" reshuffling, no storage, no request and no overflow at 390 px), the self-check's failures, and the steps from a passing check to the export.
Run each with `node --test tests/toolkits/<name>.test.mjs`; the Chromium cases skip with the reason when Playwright's Chromium is not installed, and fail instead under `CI=true`.
