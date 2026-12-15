---
name: making-a-video
description: Make a short silent Manim video with Daniel in rounds, from a brief and a scenes table they approve to an MP4 file, with every formula in Typst. Use when Daniel asks for a video, a Manim video or an animation that explains something.
---

<!-- Adapted from adithya-s-k/manim_skill (commit cef04501), its manim-composer skill's clarifying questions, scenes template and composing principles.
Copyright (c) 2026 Adithya S Kolavi, MIT licence; NOTICE.md holds it. -->

# Making a video

1. Read `${CLAUDE_PLUGIN_ROOT}/docs/rounds.md` first, and walk its steps: this skill holds only what is a video's own.
   The `media` command there and below is `${CLAUDE_PLUGIN_ROOT}/scripts/media`, which no `PATH` holds: run it by that path.
2. Start the piece with `media new video <slug> --title "<title>"`, where `<slug>` is lowercase letters, digits and "-".
3. To see a whole video made, `${CLAUDE_PLUGIN_ROOT}/examples/video` holds a worked example through two rounds: its brief, its scenes table, both drafts, Daniel's notes on round 1 with their time notes, and the revision that answers them.

The video kind needs Manim and ffmpeg; `media doctor` says whether each is there.

## The brief

`media new` writes `brief.md` with five questions.
Ask Daniel each one in one message, with your suggested answer beside each, and write their answers under it:

- Audience: what the viewer already knows, as "knows what a square number is" or "has done calculus".
- The one idea: what the viewer should take away, in a sentence; a video carries one idea well, and a second idea is a second video.
- Length: about how many seconds, and so how many scenes, at roughly 5 to 15 seconds a scene.
- Formulas: each formula the video shows, in Typst's math syntax, as `a^2 + b^2 = c^2`.
- The look: the background, the colours and what each one stands for, and any picture Daniel has in mind.

The video is silent: it explains with what is drawn and short on-screen text, never with a voice.

## The outline

The outline, `outline.md`, is a scenes table, one row per scene in playing order:

| Scene | Duration | Purpose | On screen | Formulas |
| --- | --- | --- | --- | --- |
| `Intro` | ~6 s | Show the right triangle and name its sides. | The title, then the triangle with its right-angle mark, then its labels. | `a`, `b`, `c` |

- Scene: the Manim class's name, in CamelCase, which `scenes.json` and the review page's scene list use too.
- Duration: about how long the scene plays.
- Purpose: what the scene does for the one idea, in a sentence.
- On screen: what is drawn and written, in the order it appears, specific enough that the scene could be written from it.
- Formulas: each formula the scene shows, in Typst, or "none".

Under the table, say in a line or two how one scene leads into the next and what carries over between them, such as a shape that stays or a colour that keeps its meaning.
Show the outline to Daniel, and run `media approve video/<slug>` only on their explicit approval of it.

Compose the scenes by these principles:

- Show, do not only tell: every step of the idea has a picture.
- Reveal one thing at a time, and build up rather than showing everything at once.
- Transform an object into its next form rather than removing it and drawing a new one, so the eye can follow.
- Start from a concrete case, then generalise.
- Pause on each key moment long enough to read it, and end each scene on a settled frame.

## The draft

The draft is two files in `draft/`:

- `scenes.py`: one Manim Community `Scene` class per row of the outline, named as its row, each drawing its scene from an empty screen.
  Put a shape or a value two scenes share in a module-level function or constant, never in one scene that another imports.
- `scenes.json`: the title and the scene classes in playing order, `{"title": "<title>", "scenes": ["Intro", "Theorem", "Proof"]}`.

```python
from manim import *


class Theorem(Scene):
    def construct(self):
        lead = Text("In every right triangle", font_size=40).to_edge(UP)
        formula = MathTypst("a^2 + b^2 = c^2", font_size=80)
        self.play(FadeIn(lead))
        self.play(Write(formula))
        self.wait(2)
```

Write every formula with `MathTypst`, and text with formulas in it with `Typst`; never `Tex`, `MathTex` or anything built on them, since LaTeX is not installed and the scene fails to render.
Manim builds on `MathTex` behind its back in `DecimalNumber`, `Integer`, `Variable` and `Matrix`, in a `NumberLine` or `Axes` with `include_numbers=True` or `add_coordinates`, and in `get_axis_labels` given strings; place a Typst label of your own instead, as `MathTypst("3").next_to(dot, DOWN)`.
Plain words go in `Text`.

Keep it legible at the draft's 854x480, which is how Daniel first sees it: a `font_size` of about 40 for text and 48 for a lone label, larger for the formula a scene is about, and less only inside a group you scale down, whose last frame shows whether it still reads.
Keep everything clear of the frame's edge, with `to_edge` and `next_to` rather than hand-placed coordinates near it.
Hold the end of each scene with `self.wait(1)` or more, so the viewer can read it before the next scene starts.

`media check video/<slug>` renders every scene at draft quality, 854x480 at 15 frames a second, and joins them into `work/render/draft.mp4`.
A scene that fails to render is a problem named with its log file; read the log's last lines, fix the scene and check again.
To see one scene on its own while writing it, `media render video/<slug> --scenes <Class>` renders only that scene, and joins it with the other scenes' earlier clips.

## The self-check's screenshots

`check.md` lists, for each scene, its contact sheets, a grid of 16 frames at 2 a second, and its last frame at full size.
Read every contact sheet and every last frame before the review, and look for:

- Each scene doing what its row of the outline says, in that order.
- Text or formulas cut off by the frame's edge, overlapping each other or a shape, or too small to read.
- A formula drawn as you meant it: every exponent, subscript and sign in place.
- Labels beside the parts they name, and each colour keeping the meaning the brief gave it.
- A moment too quick to read on the sheet, where one frame shows a formula half-written and the next shows the scene moving on.
- A last frame that is settled and complete, not mid-animation or empty.

Write what you saw under "The agent's look" in `check.md`, and fix what you can before Daniel sees it.

## A time note

On the review page Daniel watches the draft render, and a note made at a moment carries its time and its scene, which `media notes` prints as `- n1-3 [0:07] Theorem: <text>`.
For each such note, run `media frame video/<slug> 0:07` and read the frame it writes to `work/frames/`, so you see what Daniel saw before you change anything; the scene it prints is the class to change.

## Revising

Change only the scenes the notes touch, and leave the rest as they were.
Manim caches each animation it has rendered, so the next check re-renders only the animations whose code changed, and an untouched scene comes from the cache.
`media render video/<slug> --scenes <A,B>` renders only the touched scenes when you want to see them before the check.

## The export

Run `media export video/<slug>` only on Daniel's word.
It renders every scene at final quality, 1920x1080 at 60 frames a second, and writes `export/<slug>.mp4`.
Tell Daniel the file's path; copying it to the MacBook, or committing it to the media home, is theirs.
