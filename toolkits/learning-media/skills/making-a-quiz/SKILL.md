---
name: making-a-quiz
description: Make a quiz with Daniel in rounds, from a brief and an outline they approve to a single offline HTML file. Use when Daniel asks for a quiz, a test or practice questions on something they are learning.
---

<!-- Adapted from ds-vibe/html-explainer (commit 9b5bb056), its quiz rules, pre-flight checklist and screenshot pass.
Copyright (c) 2026 Derek Schwede, MIT licence; NOTICE.md holds it. -->

# Making a quiz

1. Read `${CLAUDE_PLUGIN_ROOT}/docs/rounds.md` first, and walk its steps: this skill holds only what is a quiz's own.
   The `media` command there and below is `${CLAUDE_PLUGIN_ROOT}/scripts/media`, which no `PATH` holds: run it by that path.
2. Start the piece with `media new quiz <slug> --title "<title>"`, where `<slug>` is lowercase letters, digits and "-".
3. To see a whole quiz made, `${CLAUDE_PLUGIN_ROOT}/examples/quiz` holds a worked example through two rounds: its brief, outline, both drafts, Daniel's notes on round 1 and the revision that answers them.

## The brief

`media new` writes `brief.md` with five questions.
Ask Daniel each one, and write their answers under it:

- The topic.
- What the quiz is for: a check after a course, a warm-up, practice before an exam.
- The sources to take the facts from: the books, pages or notes Daniel names, and none they did not.
- How many questions.
- The question types wanted, or "any".

## The outline

Write `outline.md` as a numbered list, one line per question: the fact it asks, its type, and its source, as `4. Which planets have rings; multiple; NASA, Planetary rings.`
Take every fact from the brief's sources; a fact no source holds is left out, or asked about with Daniel.
Show the outline to Daniel, and run `media approve quiz/<slug>` only on their explicit approval of it.

## The draft

The draft is one file, `draft/quiz.json`; `media check` builds the page from it.

```json
{
  "format": 1,
  "title": "The planets",
  "description": "Ten questions on the eight planets of the solar system, about five minutes in all.",
  "shuffle": { "questions": true, "options": true },
  "questions": [
    {
      "id": "largest",
      "type": "single",
      "prompt": "Which planet is the largest?",
      "options": ["Saturn", "Jupiter", "Neptune", "Earth"],
      "answer": 1,
      "explanation": "Jupiter is the largest planet, more than twice as massive as all the others together.",
      "source": "NASA, Jupiter facts"
    }
  ]
}
```

Every question has an `id` (lowercase letters, digits and "-", each used once), a `type`, a `prompt` and an `explanation`, and a `source` naming where its fact comes from.
The seven types and what each holds beside those:

- `single`: `options`, 2 to 8, and `answer`, the right option's index from 0.
- `multiple`: `options`, 2 to 8, and `answer`, a list of the right options' indexes.
- `truefalse`: `answer`, true or false.
- `typed`: `answer`, a list of the accepted answers, the first shown when wrong; extra spaces are ignored, and case too unless `case_sensitive` is true.
- `number`: `answer`, a number, with `tolerance` (0 when absent) and an optional `unit` shown beside the box.
- `order`: `items`, 2 to 8, in the right order; the page shuffles them and Daniel moves them with "Up" and "Down".
- `match`: `pairs`, 2 to 8 of `[left, right]`; each left item gets a select of the right items.

Daniel described the quiz this is for: about 50 questions, taken months later, offline, on the PC or the MacBook, to see what stayed.
So draft for a reader who has forgotten the course:

- One question at a time, and one fact per question, the one the outline names.
- Write each prompt so it stands alone, with no "as above" and no answer hinted by its wording.
- Make wrong options plausible: the mistakes a learner makes, never jokes or "all of the above".
- Keep `single` and `multiple` to 4 to 6 options, so the keys `1` to `9` pick each one; Enter checks the answer and then goes on.
- Prefer `typed` or `number` where recalling the answer matters more than recognising it; list every spelling Daniel would accept in a `typed` answer, and give a `number` a tolerance that accepts a fair rounding.
- Give each question an explanation of one or two sentences that says why the answer is right, since the page shows it after every answer, right or wrong.
- Mix the types the brief asked for, and let `shuffle` reorder the questions and options unless the order teaches something.
- Say in the description roughly how long the quiz takes.

`media check` names every problem in `quiz.json` with its question's id; fix each and check again.

## The self-check's screenshots

`media check` takes the quiz in headless Chromium at 1280x800 and at 390x844, every question right and then every question wrong, and `rounds/<n>/check.md` lists its screenshots: the start, each type's first question before and after "Check", and both scores.
Read every one, and look for:

- The start screen: the title, the description and "<n> questions" read well, and "Start" is in view.
- Each question: its label, its prompt and every option in full, with no text cut off or overlapping, and no sideways scroll at 390 px.
- After "Check": the verdict in words ("Correct" or "Not quite"), the right answer marked, "Answer:" with the right answer when wrong, the explanation and the source.
- The `order` rows with their "Up" and "Down" buttons beside each item, and the `match` selects fitting the width at 390 px.
- The score: "Score: <n> of <n>" on the right pass, "Score: 0 of <n>" on the wrong one with every question under "Missed".
- Anything a learner would trip on: a prompt that gives its answer away, an explanation that does not explain, a wrong answer that is arguably right.

Write what you saw under "The agent's look" in `check.md`, and fix what you can before Daniel sees it.

## The export

Run `media export quiz/<slug>` only on Daniel's word.
It writes `export/<slug>.html`: one file holding the whole quiz, which loads nothing, stores nothing and opens offline in any browser.
Tell Daniel its path; copying it to the MacBook, or committing it to the media home, is theirs.
