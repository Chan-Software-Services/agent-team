# learning-media

Quizzes, interactive explainers and Manim videos that Daniel learns from, made in rounds with Daniel.
Each round goes brief, an outline Daniel approves, a draft, the agent's check of its own render, Daniel's markup, a revision, and an export Daniel asks for.
The `media` command (`scripts/media`) keeps each piece's files and rounds, checks a draft in headless Chromium and exports it; `docs/rounds.md` says how a session walks the rounds.
This version makes quizzes, with the `making-a-quiz` skill and seven question types, explainers, with the `making-an-explainer` skill, and short silent Manim videos, with the `making-a-video` skill and `media render` and `media frame` beside the shared commands.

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
On the MacBook, Manim builds on cairo, so before the Manim line `media doctor` names, Daniel runs `brew install cairo pkg-config`; installing either is Daniel's step.

## Set up

Daniel decided on 2026-12-15 that pieces live in a media home of their own, outside this public repository.

1. Daniel makes a private GitHub repository under their own account, for example `learning-media`, and clones it to `~/learning-media`.
   This is Daniel's step: the toolkit runs no git command that writes, and it works the same on a plain folder.
2. To keep it elsewhere, Daniel sets `LEARNING_MEDIA_HOME` to its absolute path (a leading `~` is expanded); a relative path is a usage error.
3. `media doctor` checks the tools and the media home.

`media` refuses a media home inside the agent-team checkout it runs from, or inside any other clone whose `origin` names the same GitHub repository by an HTTPS or an SSH URL, before it writes anything.
`media new` makes the media home when it is missing, with a `.gitignore` holding `*/*/work/` when there is none, so renders and screenshots stay out of its git.
Committing and pushing there is Daniel's, or their session's on their word.

## Use it

For a quiz, Daniel starts their session with the toolkit (above) and asks for one, as "make me a 50-question quiz on the French Revolution from my notes".
The `making-a-quiz` skill takes over: it asks the brief's questions, writes the outline for Daniel to approve, drafts the quiz, checks it and reads its screenshots, then runs `media review`, which opens the draft in Daniel's browser for their markup.
Daniel marks what to change and presses "Send notes"; the session revises and checks again, round after round, until Daniel says to export.
The export is `export/<slug>.html` in the piece's directory, one file that opens offline in any browser.

For an explainer, Daniel asks for one the same way, as "make me an explainer on how binary search works, with a demo".
The `making-an-explainer` skill takes over: it asks the brief's questions, writes an outline of sections and figures for Daniel to approve, and drafts `explainer.html` from the template with a table of its factual claims, each checked against a source.
Its check refuses a draft until every claim is `supported`, then loads the page in Chromium at 1280x800 and 390x844, light and dark, and screenshots each state the draft's `states.json` names, such as a demo after a few clicks.
The rounds of markup and the export are the quiz's.

For a video, Daniel asks for one the same way, as "make me a short video on why the Pythagorean theorem holds".
The `making-a-video` skill takes over: it asks the brief's questions, writes a table of scenes for Daniel to approve, and drafts one Manim scene class per row in `scenes.py`, every formula in Typst.
Its check renders the scenes at 854x480 and 15 frames a second into one draft, and makes each scene's contact sheets and last frame, which the agent reads.
On the review page the draft plays in a video player beside its list of scenes, and a click on a scene seeks to its start.
Daniel presses `T` or "Note at this moment" to pause and write a note on that moment, which reaches the session as `[0:07] Theorem: <text>`; the session runs `media frame` to see the same frame, and re-renders only the scenes the notes touch.
The export is `export/<slug>.mp4`, every scene rendered again at 1920x1080 and 60 frames a second.
A video needs Manim and `ffmpeg`, which `media doctor` checks.

## Rerun the worked examples

Each kind has a worked example under `examples/`, a synthetic piece through two rounds, and `examples/rerun` walks it through every round step on a media home of its own, printing each step and ending with the export's path:

```
~/agent-team/toolkits/learning-media/examples/rerun quiz /tmp/learning-media-example
~/agent-team/toolkits/learning-media/examples/rerun explainer /tmp/learning-media-example-explainer
~/agent-team/toolkits/learning-media/examples/rerun video /tmp/learning-media-example-video
```

The video's rerun renders with the real Manim and `ffmpeg`, so it needs both (`media doctor`); it takes about 20 seconds.

The media home must be outside this repository, and must not hold the example already; `media example <kind> <media home>` alone copies the example in at its round 1 draft, to walk by hand.

## What loads

- No MCP server, no hook and no role file.
- Three skills, `making-a-quiz`, `making-an-explainer` and `making-a-video`, which Claude Code lists by their names and descriptions and loads in full only when Daniel asks for a quiz, an explainer or a video.
- `scripts/media` runs only when a session or Daniel calls it; its check of a quiz or an explainer starts Playwright's headless Chromium for the check alone, and closes it, and its render of a video runs Manim and `ffmpeg` to their end.

## What it costs

- In the starting context of a session, each skill's name and description, under 300 characters each.
- A quiz's check takes about 5 seconds: the quiz taken right and wrong at 1280x800 and 390x844, with screenshots of the start, each type's first question before and after Check, and both scores at each size (48 for a quiz of all seven types) under the piece's `work/check/`, which the agent reads.
- An explainer's check takes a few seconds: the page at 1280x800 and 390x844 in light and dark, and each state of `states.json` at both sizes in light, as screenshots under the piece's `work/check/`.
- A video's check takes about 5 seconds for the worked example's three scenes, rendering every scene at draft quality and making its contact sheets, and its export about 10 seconds, every scene at 1920x1080 and 60 frames a second; a longer video takes longer, and the renders stay under the piece's `work/`.
- No request leaves the machine: the built page loads nothing and stores nothing, and the video's player plays the draft from the review server.

## Tests

`tests/toolkits/learning-media.test.mjs` checks the plugin's layout and manifest, that it is not skills-only and no project lists it, `NOTICE.md`'s entries, this README's sections, the media home and its refusals, `new`, `status`'s next steps, `approve`, the round rules, the lock, a check stopped mid-way and `doctor`.
`tests/toolkits/learning-media-quiz.test.mjs` checks each question type's validation and marking, the built page in Chromium (every type answered right and wrong, the keys, "Take again" reshuffling, no storage, no request and no overflow at 390 px), the self-check's failures, the steps from a passing check to the export, the quiz's worked example and its rerun to an export taken offline in Chromium, and the `making-a-quiz` skill.
`tests/toolkits/learning-media-explainer.test.mjs` checks the template, the claims gate, the self-check's failures (a console or page error, any request, overflow at 390 px, a missing `<title>`, an `#anchor` to no element) and its screenshots of each state, the export, the explainer's worked example and its rerun to an export loaded offline, the `making-an-explainer` skill, and this README's and `NOTICE.md`'s explainer parts.
`tests/toolkits/learning-media-review.test.mjs` checks the review server, its page and `media notes`, and the video's panel: its scenes, a seek on a click, and a note at a moment set by the video's `currentTime`.
`tests/toolkits/learning-media-video.test.mjs` checks `media render`, the video's self-check (its contact sheets and last frames), `media frame` and the export on a stub `manim` that writes `ffmpeg` test clips, the install lines named when `manim` or `ffmpeg` is missing, one real Manim render of a `MathTypst` formula, the video's worked example and its rerun to an export with the real Manim, the `making-a-video` skill, and this README's and `NOTICE.md`'s video parts.
Run each with `node --test tests/toolkits/<name>.test.mjs`; the Chromium cases skip with the reason when Playwright's Chromium is not installed, and fail instead under `CI=true`.
Its `ffmpeg` cases skip with the reason when `ffmpeg` is not on `PATH`, and its two real Manim cases when `manim` is not; under `LEARNING_MEDIA_TESTS=require` each fails instead, so a run on a machine set up for videos (`media doctor` passing) proves them.
