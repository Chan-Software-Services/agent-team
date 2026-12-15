---
name: making-an-explainer
description: Make an interactive explainer with Daniel in rounds, from a brief and an outline they approve to a single offline HTML file with playable demos and every factual claim checked. Use when Daniel asks for an explainer or an interactive page that explains something.
---

<!-- Adapted from ds-vibe/html-explainer (commit 9b5bb056), its scoping questions and pre-flight checklist, and from analyticalmonk/explain-this (commit f64dab45), its outline gate and fact-check table; each passage below names its source.
Copyright (c) 2026 Derek Schwede, MIT licence, and Copyright (c) 2026 analyticalmonk, MIT licence; NOTICE.md holds both. -->

# Making an explainer

1. Read `${CLAUDE_PLUGIN_ROOT}/docs/rounds.md` first, and walk its steps: this skill holds only what is an explainer's own.
   The `media` command there and below is `${CLAUDE_PLUGIN_ROOT}/scripts/media`, which no `PATH` holds: run it by that path.
2. Start the piece with `media new explainer <slug> --title "<title>"`, where `<slug>` is lowercase letters, digits and "-".
3. To see a whole explainer made, `${CLAUDE_PLUGIN_ROOT}/examples/explainer` holds a worked example through two rounds: its brief, outline, both drafts with their claims and states, Daniel's notes on round 1 and the revision that answers them.

<!-- Adapted from ds-vibe/html-explainer (commit 9b5bb056): its Phase 0 scoping questions, cut to those that apply here. -->

## The brief

`media new` writes `brief.md` with six questions.
Ask Daniel each one in one message, with your suggested answer beside each, and write their answers under it:

- The topic: what the reader should understand at the end, in a sentence.
- The sources to take the facts from: the books, pages or notes Daniel names, which are the source of truth, and none they did not.
  When Daniel names none, ask whether the topic is settled (how binary search works) or may have changed (a law, a product, recent events); a topic that may have changed needs sources before any drafting.
- Audience and depth: a newcomer, a practitioner, or both with a fast path for the expert.
- Length: a one-pager of about 3 minutes with one demo, a standard piece of about 8 to 10 minutes, or a deep dive.
- Tone: play it straight (sober and exact, the subject's colour as a light accent) or go bold (one look built around the subject, still plainly legible).
- The demos wanted: what the reader should play with, or "you suggest".

Note every source as you read it; each claim the draft makes is checked against one of them.

<!-- Adapted from analyticalmonk/explain-this (commit f64dab45): creating-explainers' outline gate, and fact-checking-explainers' verdicts and verification table in "The draft". -->

## The outline

The outline is the highest-leverage check: if it is wrong, everything after it is wasted.
Write `outline.md` with:

- The title and a one-line subtitle.
- The sections in order, each with a one-line summary of what the reader learns there.
- A numbered list of the figures and demos, each with what it shows and how the reader plays with it, as `1. The halving, in the section "One guess halves the list": sixteen sorted numbers; type a target and press "Step" to watch the range shrink.`

Every figure pays off something the prose has just set up; a decorative figure is cut.
Show the outline to Daniel, and run `media approve explainer/<slug>` only on their explicit approval of it.

## The draft

The draft is three files in `draft/`.

`draft/explainer.html` is the page, one self-contained file.
Copy `${CLAUDE_PLUGIN_ROOT}/lib/kinds/explainer/template.html` to it and replace every `{{...}}`; keep the template's notice comment, its Content-Security-Policy, its light and dark colours and its layout, which fits 390 px.
The policy lets the page load nothing: no font, script, stylesheet, frame or image from anywhere, and an image only as a `data:` URI.
So the CSS and the script are inline, the fonts are the system's, and the sources are named in words in the footer, never linked.

- Write in the second person, plainly, opening each section with a concrete case or a question, not a definition.
- Keep paragraphs to 80 to 180 words, and narrate rather than list.
- Give each figure a caption that says what to look for, with the moving part in `<strong>`.
- Write each demo as its own function holding its state, with buttons labelled in words; the page draws every figure on load, with no click needed first.
- Write a formula in MathML, `<math display="block">` for one on its own line; the browser draws it with no library.
- Give each section and each figure an `id`, and the sidebar one link to each; every `#anchor` must name an element.
- Use a callout only for the few ideas that matter most.
- No em dash anywhere.

`draft/claims.md` is the fact-check, written after the prose and before `media check`.
List every checkable claim in the draft: each number, date, name, quote, order of events, and each "X does Y" or "X is faster than Y".
An analogy the reader knows is one, and the page's own framing, are not claims; when unsure, check it.

```markdown
| # | Claim | Location | Verdict | Source / evidence |
|---|-------|----------|---------|-------------------|
| 1 | "at most ⌊log₂ n⌋ + 1 steps" | How many steps, the formula | supported | Knuth, TAOCP vol. 3, section 6.2.1: the search makes at most ⌊lg N⌋ + 1 comparisons |
```

For each claim, open the source and find the passage that backs it; that a source is cited does not mean it says what the draft says.
The verdicts:

- `supported`: a passage in a source directly backs the claim.
- `needs-source`: plausible, with no source yet; find one, or soften the claim to plain opinion, or cut it.
- `unsupported`: no source backs it; source it, soften it or cut it.
- `contradicted`: a source says otherwise; correct the claim to match, or cut it.

Every verdict must be `supported` before `media check` passes.
A piece that makes no factual claim at all holds the line `No factual claims: <why>` in place of the table.

`draft/states.json`, optional, names the demo states for the self-check to screenshot, each from a fresh load:

```json
[
  { "name": "found", "actions": [{ "fill": ["#demo-target", "62"] }, { "click": "#demo-step" }, { "click": "#demo-step" }] },
  { "name": "first key", "actions": [{ "press": "ArrowRight" }] }
]
```

Each action is a `click` on a selector, a `fill` of a selector with a value, or a `press` of a key.
Name a state for each thing a demo shows that its first look does not: a step part way, the end, an edge case.

`media check` names every problem it finds; fix each and check again.

<!-- Adapted from ds-vibe/html-explainer (commit 9b5bb056): its Phase 4 pre-flight checklist and its definition of done. -->

## The self-check's screenshots

`media check` runs the claims gate, then opens the page in headless Chromium at 1280x800 and at 390x844.
It fails on a console error, a page error, any request, a sideways scroll at 390 px, a missing `<title>`, or an `#anchor` link to no element.
`rounds/<n>/check.md` lists its screenshots at both sizes: the whole page in light, the whole page in dark, and each state of `states.json`.
Read every one, and look for:

- The page in each scheme: every text and control plainly readable, nothing cut off or overlapping, the sidebar beside the text at 1280 px and gone at 390 px.
- Each figure drawn on load, its caption below it, and its controls fitting the width at 390 px.
- Each demo state showing what its name says, with the result also said in words, never by colour alone.
- The formula drawn as mathematics, not as raw text.
- The primary control of each demo plainly the one to press, and "Reset" quieter.
- At least two things to play with, unless the brief asked for fewer.
- Anything a reader would trip on: a term used before it is explained, a figure that shows nothing the prose set up, a caption that says what a figure is but not what to look for.

Write what you saw under "The agent's look" in `check.md`, and fix what you can before Daniel sees it.

## The export

Run `media export explainer/<slug>` only on Daniel's word.
It writes `export/<slug>.html`: the draft file itself, which loads nothing, stores nothing and opens offline in any browser.
Tell Daniel its path; copying it to the MacBook, sending it to someone, or committing it to the media home, is theirs.
