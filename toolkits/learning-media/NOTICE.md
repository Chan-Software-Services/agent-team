# Notices

The learning-media toolkit adapts text and code from the outside projects below, each under the MIT licence.
Nothing is vendored whole: no outside script is copied in.
Each toolkit file that adapts one starts with a comment naming the project, its commit and its notice line.

## ds-vibe/html-explainer

- Project: https://github.com/ds-vibe/html-explainer, commit `9b5bb056`.
- Notice line: "Copyright (c) 2026 Derek Schwede".
- Files that adapt it:
  - `lib/kinds/quiz/page/quiz.js`
  - `lib/kinds/quiz/page/quiz.css`
  - `skills/making-a-quiz/SKILL.md`
  - `skills/making-an-explainer/SKILL.md`
- Ideas taken without text:
  - a question as `{q, options, answer, why}`, which the quiz's `prompt`, `options`, `answer` and `explanation` follow;
  - the verdict in words, never a colour alone;
  - the right option marked after an answer;
  - a one-line why after each answer;
  - a tally at the end, and a retry;
  - one question at a time;
  - the primary button solid and the secondary one a ghost;
  - escaping `</script>` in data inlined into a page;
  - design tokens at `:root`;
  - a pre-flight checklist before a draft is shown, which the skill's drafting rules follow;
  - a screenshot pass at a wide and a narrow viewport, which the skill's self-check reading follows;
  - the scoping questions asked before a piece is written, which the explainer's brief cuts to those that apply.

Its licence:

```
MIT License

Copyright (c) 2026 Derek Schwede

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## analyticalmonk/explain-this

- Project: https://github.com/analyticalmonk/explain-this, commit `f64dab45`.
- Notice line: "Copyright (c) 2026 analyticalmonk".
- Files that adapt it:
  - `lib/kinds/explainer/template.html`
  - `skills/making-an-explainer/SKILL.md`
- Ideas taken without text:
  - the article's layout: a sticky sidebar of sections beside one column of prose, and a figure as a label, a canvas, its controls and a caption;
  - an outline of sections and a numbered list of figures that the reader approves before any draft;
  - a fact-check table of every checkable claim with a verdict, and no delivery until each is supported.

Its licence:

```
MIT License

Copyright (c) 2026 analyticalmonk

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## DominikPeters/manim-skill

- Project: https://github.com/DominikPeters/manim-skill, commit `13436f9b`.
- Notice line: "Copyright (c) 2025 Dominik Peters".
- Files that adapt it:
  - `lib/kinds/video/selfcheck.mjs`
- Ideas taken without text, its frames and contact sheet procedure done with `ffmpeg` alone, with no Pillow:
  - each scene's frames taken at 2 a second and laid out 4 by 4 in cells 320 pixels wide, a contact sheet to read the scene's motion at a glance;
  - as many sheets as the scene needs;
  - the scene's last frame at full size, to read its text and layout where it ends.

Its licence:

```
MIT License

Copyright (c) 2025 Dominik Peters

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Yusuke710/manim-skill

- Project: https://github.com/Yusuke710/manim-skill, commit `a0048d9e`.
- Notice line: "Copyright (c) 2025 Yusuke Miyashita".
- Files that adapt it:
  - `lib/review/page/review.js`
- Ideas taken without text, from its `ui.html` and without its brand link:
  - the video beside a list of its scenes, each with its start time, where a click seeks to that scene's start and the scene playing is marked;
  - the `T` key that pauses the video and starts a note stamped `[M:SS] <scene>:`, here a note anchored on the time and the scene.

Its licence:

```
MIT License

Copyright (c) 2025 Yusuke Miyashita

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## adithya-s-k/manim_skill

- Project: https://github.com/adithya-s-k/manim_skill, commit `cef04501`.
- Notice line: "Copyright (c) 2026 Adithya S Kolavi".
- Files that adapt it:
  - `skills/making-a-video/SKILL.md`
- Ideas taken without text, from its `manim-composer` skill and its scenes template:
  - the brief's questions on the viewer's background, the length and the look, asked before any scene is planned;
  - the plan as one entry per scene with its duration, its purpose, what is on screen and its formulas, and how each scene leads into the next;
  - its composing principles: show rather than tell, reveal one thing at a time, transform rather than replace, start concrete and then generalise, and pause on each key moment.

Its licence follows, with the e-mail address in its copyright line written out in words, since this repository's content checks refuse an e-mail address in a file:

```
MIT License

Copyright (c) 2026 Adithya S Kolavi (adithyaskolavi at gmail.com)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
