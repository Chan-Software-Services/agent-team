---
name: draw-options
description: Draw a question of looks as pictures before asking Daniel. Use when you are about to ask or recommend how something on a screen should look and the options differ in what they would see (layout, order, colour, density, the shape of a control), when Daniel asks for pictures or picks an option, or when a question is about how real screens behave. A choice one sentence settles (a font size, a label's wording, a number, whether a thing exists) is asked in words, without this skill.
---

# Draw options

Daniel picks from pictures: named options, drawn on a page with the app's own styles and made-up data.
Aim for the first pictures within 5 minutes of the question; past 10, show what you have and say what is missing.

A prototype is one of two forms:

- **A standalone page**, the usual one: the steps below.
- **The real app**, for behaviour alone, such as dragging or a flow over several pages: "Over the real app" below.

`look` below is `node ~/agent-team/servers/look.mjs`, whose `--help` has every option, and `<dir>` is `.scratch/task/proto`, from the worktree's root.

## Steps

1. **Start from what exists.**
   Take the recipe, and an earlier page of the same project when there is one ("The recipe" below).
   Read the component the question touches at `origin/<base>`, for its markup and class names, and of the rest only what decides its look: the shared component it is made of, the wrapper elements of the app's shell, the order and formats of its values.
   Done when you can name the parts of the screen that stay the same in every option.
2. **Name the options**, two to four, by "Letters" below.
   Each differs from the others in the thing asked about and in nothing else, and one of them is the one you would recommend.
   What today's screen shows stays in every option; when one leaves something out or shows a value the app does not have yet, its caption or your line on it says so.
3. **Write `<dir>/page.html`**: the screen once, inside the app's own wrapper elements and classes, and what differs per option under a state, `layout` here.
   Made-up rows follow the app's own order and formats, with one long name and one empty or zero value among them.
   Rules of your own go in `<dir>/proto.css`.

   ```html
   <body>
     <h1>Orders</h1>
     <ul data-when="layout=a">
       <li>Ada Example, 3 mugs</li>
       <li>Ben Sample, 1 lamp</li>
     </ul>
     <table data-when="layout=b">
       <tr><td>Ada Example</td><td>3 mugs</td></tr>
       <tr><td>Ben Sample</td><td>1 lamp</td></tr>
     </table>
   </body>
   ```

4. **Write `<dir>/shots.json`**: one entry for each option in each view the question is about.
   The caption says what differs, since it is on the picture with the name.

   ```json
   [
     {"round": 1, "option": "A", "view": "phone", "width": 390, "height": 844,
      "query": "layout=a", "caption": "One line per order"},
     {"round": 1, "option": "B", "view": "phone", "width": 390, "height": 844,
      "query": "layout=b", "caption": "A table with a column per fact"}
   ]
   ```

5. **Build and shoot**: `look page --worktree . --at origin/<base> --recipe <recipe>`, then `look shoot`.
   Fix each class word `look page` says no rule matches, unless the app's own markup has it with no style.
6. **Look at every picture** with the Read tool before Daniel sees it: the right option, nothing overlapping or cut off but by the bottom of the screen (`"full": true` in an entry takes the whole page), the app's own fonts and colours, made-up names and values only.
   Fix the page and shoot again until each one passes.
7. **Show them as your brief says**, naming each option and its difference in a line, your recommendation first.
   Daniel can also open a standalone page on their own device and click around in it, by "When Daniel asks to open one" below.
8. **Another round** is new states on the same page and new entries with the next `round`: `look shoot --round 2` takes those alone.
   Leave earlier options as they are, so their pictures can be taken again.
9. **Keep what Daniel chose**, by "The pick" below.

## The page

What a page does is written with four attributes over named states.
A state starts from the entry's `query` and is `off` when nothing set it.

- `data-set="tab=two"`: a click sets it.
- `data-toggle="drawer"`: a click turns it `on` or `off`.
- `data-when="tab=two"`: the element shows only while it holds; `tab=one|two` is either, and a space between two conditions asks for both.
- `data-class="tab=two:is-active"`: the element has the class while it holds; the class is all after the first `:`, and `;` separates more.

The browser's own controls (typing, checkboxes, `details`) and CSS (hover, focus, transitions, `:has(:checked)`) work beside them.

They cannot compute, count, drag, keep what was typed or load anything, and a page takes no script, handler or address.
Write a value a rule would compute into `proto.css` as its result.
An image is `look:image:<name>`, a name of the recipe.

## Letters

- An ask of one question names its options A, B, C.
- An ask of several questions names each option by its question's number and a letter, as 1A and 1B under Q1 and 2A and 2B under Q2, on its picture, the picture's file, the option's line and the `Recommended:` line: a name means one look in the whole ask, and `team ask` refuses one named under two questions.
- A consult packet and the `Consult:` line that cites it keep the bare letter, the one after the question's number: 1A is the packet's A.
- Another round on B is B1, B2, B3, and a round on B2 takes the next unused numbers, B4 and B5; another round on 1B is 1B1, 1B2, 1B3.
- A new idea takes the next unused letter.
- An option keeps its name in every view and every round, and a name is never used again for something else.

## The recipe

The recipe names the app's styles: `~/agent-team-records/projects/<project>/look.json`.
For a project with none, write `<dir>/look.json` from the app's entry style sheet (the keys are in `look --help`), and save a memory of the project that holds it whole, so the next session finds it.
Name a further component's `.vue` file, when its scoped styles are missing, in a second recipe of your own in `<dir>`: `{"sheets": [], "scoped": ["<path>.vue"]}`.

The archive holds every earlier page: `ls ~/agent-team-records/tasks/*/scratch/{proto,proto/*,pick/*}/page.json` lists them, and the `Project:` line of `tasks/T<m>/brief.md` says whose each is.
Copy from the `page.html` beside it, or from `page.json` where a pick kept only that, and only where the app still looks that way.

## Helpers

Draw alone, but for a round of more than 4 options or two unrelated screens at once: then start helpers with the Agent tool, at most 2 at a time, each with the model `opus` named in the call.

Give each its own options, with the names you chose, its own directory `.scratch/task/proto/<name>/`, the recipe, the components to read, and this skill's file to read for "The page".
Put these limits in its brief: write only that directory; no browser, stack, install, network or helper of its own; end within 10 minutes with `page.html`, `proto.css` and its `shots.json` entries.

You build, shoot and look at every page yourself, one run at a time, with `--dir .scratch/task/proto/<name>`.
Leave out a helper that has not answered in 10 minutes, and say in the post which options are missing.

## Over the real app

Each planner has its own worktree's stack; a topic session has none, so it says so, draws what the standalone page can show, and leaves the rest to the planner of the task that follows.

1. Write a throwaway script in `<dir>` that draws the idea over the running app, with no repository edit.
   It uses what the worktree has installed and takes the worktree's path and the stack's URL as arguments, so it runs again from another slot.
2. Start the stack with `~/agent-team/bin/team-stack up`, run with Bash `run_in_background` as a call of its own, since it may wait for room; reach it with `eval "$(~/agent-team/bin/team-stack env)"`, and never the primary stack.
   When `up` exits 75, report `paused` with `why` its reason line, tell Daniel in your thread, when you have one, that the pictures wait for room, and try `up` again when they answer or the coordinator resumes you.
3. Give each picture an entry of `shots.json` with `"taken": "<png>"`, a path from `<dir>`, in place of its size and query, so `look shoot` names it and a pick can keep it.
   Every value on it comes from the stack's seed or the script.
4. Stop the stack with `~/agent-team/bin/team-stack stop` once the pictures are taken, unless your brief keeps it up: it keeps its data, and the next `up` starts it again.

Then go on from step 6 above.

## When Daniel asks to open one

The coordinator opens it and posts the link, never you: it runs the pages of the round on the private network, with a button for each option.

- With a thread of your own (an interview, a walk or a topic), when Daniel asks there to open an option, report `blocked` with `what` `open-prototype` and `why` `<each prototype directory of the round, by its full path> <option>`, and go on waiting in the thread.
  Name a helper's directory too when the round has options there; each one needs its `page.json`.
- With an ask that has pictures, send no report: the coordinator has the commands beside your question.
- A picture taken over the real app has no page to open: say so, and offer more pictures of it.

## The pick

1. Run `look pick <option>...` with the options Daniel chose: it keeps them in `.scratch/task/pick/` and prints a `Pick:` line.
   An option from a helper's page is picked from its directory, a run for each: `look pick --dir .scratch/task/proto/<name> <option>...`; the last run's `Pick:` line is the one to use.
   `look pick --drop <part>` takes one out again.
2. Write `.scratch/task/pick/pick.md`: Daniel's words with their message id, what the pick settles, and what it leaves open.
3. A planner puts the `Pick:` line in `spec.md`, with the ticket that finishes each option's screen added when there are tickets: `Pick: <hash>; B2 by 06, C1 by 08`.
   The spec's Implementation Decisions name `.scratch/task/pick/` and say in words what the pictures cannot.
   A topic session names its `pick/` in its report.
4. A plan that follows a topic takes its pick over with `look pick --from ~/agent-team-records/tasks/T<m>/scratch/pick --as T<m>` and goes on from its letters.
   When a name is refused as taken, draw that option again under the next unused letter, and say in `pick.md` which it was.
