---
name: judge-screens
description: Use in a visual pass task - pictures the app's screens with the project's scripted walk, has judges that know nothing read them, checks each finding and writes a report that recommends nothing.
argument-hint: "[<paths of past visual-triage.md files>]"
---

# Judge an app's screens

You picture every screen of the app, have judges that are told nothing look at the pictures, check what they found and report it.
You fix nothing and you recommend nothing.

`<task>` is the absolute path of `.scratch/task/` in your worktree.
`<walk>` is the scripted walk command the project's `AGENTS.md` names, without its subcommand: it takes `capture`, `batches`, `check` and `mark`.
Run it from the directory that file names, with absolute paths after `--out` and `--to`.
When the project's `AGENTS.md` names no scripted walk, report `blocked` and say so.

Every way out of this skill ends with `~/agent-team/bin/team-stack down`: a failed step, a `blocked` report and a `paused` report included.

When a pass was cut off, start at the first step whose file is missing, and keep what is there:

- step 1: `<task>/tiles/manifest.json`;
- step 2: `<task>/rubric.md`;
- step 3: `<task>/tiles/findings.json` with every batch judged, which `check` says: judge only the batches it names;
- steps 4 to 7: `<task>/report.md`, and without it delete `<task>/findings/` and `<task>/retakes/` and take step 4 again.

## 1. Start

Run `~/agent-team/bin/team-stack up` with `run_in_background`, since it may wait for room, and wait for it.
It seeds a new stack itself, and its line says whether it did.
When it says it did not seed, run `~/agent-team/bin/team-stack seed`.
When a `team-stack` command exits 1, report `blocked` with its sentence.
When it exits 75, report `paused` with its last line, and run this step again when you are resumed.

Then, in one call with `run_in_background`, run `eval "$(~/agent-team/bin/team-stack env)"`, go to the walk's directory and run `<walk> capture --out <task>/tiles`, and wait for it, however long it takes.
Exit 0 or 3 means go on: on 3 a state was missed, after the walk tried it twice, and the report names it.
Exit 1 means the walk could not run: report `blocked` with its sentence.
A `<task>/tiles/` with no `manifest.json` is a walk that was cut off: delete it and walk again.

Then run `~/agent-team/bin/team-stack stop`, so that the stack uses nothing while the judges read.

## 2. Rubric

Write the prose of the project's `DESIGN.md`, all after its front matter, to `<task>/rubric.md`:

```
awk 'NR == 1 && $0 == "---" {front = 1; next} front {if ($0 == "---") front = 0; next} {print}' DESIGN.md > <task>/rubric.md
```

## 3. Judge

Run `<walk> batches --out <task>/tiles`, which puts the pictures into batches of 40 and prints each batch's ids.
When it exits 1, as it does when every state was missed and there is nothing to judge, report `blocked` with its sentence.

Give each batch to a new agent, `subagent_type` `screens:screen-judge`, with no `model` override.
Its prompt is these three lines and nothing else, so no past finding, no name of a state and no hint:

```
Rubric: <task>/rubric.md
Pictures: <task>/tiles
Batch: <ids>
```

Run at most two at once, and never more than `~/agent-team/bin/team-capacity jobs` prints.
Save each reply unchanged to `<task>/tiles/replies/<n>.md`, `<n>` the batch's number.

Then run `<walk> check --out <task>/tiles`.
It reads each block's `What`, `Where`, `Rule`, `Severity` and `Sure`, and writes the findings of every reply it accepts to `<task>/tiles/findings.json`.
It exits 3 while a picture is not judged, and names those pictures in its `not judged` lines.
A new judge's reply takes the first one's place, so before you replace one, copy `findings.json` to `<task>/tiles/findings-first.json`, unless that file is there.
A batch with a refused reply, a failed judge or a `not judged` line goes to a new judge once, and you run `check` again.
Name in the report the pictures still not judged.

## 4. Second look

For each finding of `findings.json`, and of `findings-first.json` where step 3 made one, open its picture yourself, and drop it when one of these holds, noting which:

- it is not there;
- the project's design document asks for it (`docs/design-system.md` where it has one, else `DESIGN.md`, searched for the part's name);
- it is only the test data;
- a past pass's `visual-triage.md`, at the paths your brief names, has it as `fine` or as `waiting`;
- a proposal in `~/agent-team/bin/team queue list` or an open task has it (`~/agent-team/bin/team-snapshot` lists the open tasks).

Some findings are too small to settle at the picture's size.
For all of those together, bring the stack up once as in step 1, seeding it when `up` says it did not.
Take their states again with `<walk> capture --out <task>/retakes --only '^(<state>|<state>)$' --scale 2`, in one call with the stack's `env` as in step 1.
`--only` is a regular expression on the state's name, so escape what a state's name holds that one reads, and write `.` for each apostrophe, which would end the single quotes.
The retake numbers its pictures anew: find a finding's picture in `<task>/retakes/manifest.json` by its state, size and window.
Multiply the box by the new picture's width over the old one's and round each of the four numbers down, since `mark` takes whole pixels only, cut the part out with `<walk> mark --out <task>/retakes --tile <id> --box <x>,<y>,<w>,<h> --to <file>`, and look at that.
What is still open is marked "not sure".

Then run `~/agent-team/bin/team-stack down`.

## 5. Merge

One cause on several screens is one finding, with the clearest picture and the other states named.
A judge can compare only the pictures of its own batch, so compare the screens that share a frame across the batches yourself.

## 6. Order

`breaks`, then `rough`, then `small`.
Within each, what more people meet comes first.

## 7. Report

Give every numbered finding a picture with `<walk> mark --out <task>/tiles --tile <id> --box <x>,<y>,<w>,<h> --to <task>/findings/<n>.png`.
Then write `<task>/report.md`, in this order:

1. The commit and time: `commit` and `startedAt` of `<task>/tiles/manifest.json`, and that the worktree had changes when `dirty` is true.
2. What was not looked at, each with the manifest's reason: the states in `missed`, the routes in `unreachedRoutes`, the files in `undrawnFiles`, which no state drew, the 1440 wide window, which the walk leaves out, the states in `below`, which went on past their pictures, and the pictures not judged.
3. The numbered findings, each with its state, size, box, rule, "not sure" where step 4 marked it, what a person sees, its picture's absolute path and the commands that take it again.
   Those are `~/agent-team/bin/team-stack up`, then in one call `eval "$(~/agent-team/bin/team-stack env)"`, the walk's directory and `<walk> capture --out <new folder> --only '^<state>$'`, then `~/agent-team/bin/team-stack down`.
   What a state's name holds that a regular expression reads is escaped, and write `.` for each apostrophe in it.
4. The findings dropped, one line each with the reason.
5. The tokens and minutes: the judges' tokens as their results give them, the walk's `minutes` from the manifest and the minutes of the whole pass.

The report recommends nothing, so the consult step of your brief has nothing to audit.
