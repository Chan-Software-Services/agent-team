# screens

The `judge-screens` skill and the `screen-judge` agent, for a visual pass: a task that looks over every screen of a project's app and reports what looks wrong.
The skill pictures the screens with the project's scripted walk, gives the pictures in batches to judges that are told nothing about what to expect, checks each finding itself and writes a report that recommends nothing.
The skill and the agent name no project: the pass's task says which project it is, and the project's `AGENTS.md` names its scripted walk, a command that takes `capture`, `batches`, `check` and `mark`.

## When the coordinator gives it

The coordinator gives it to the planner of a visual pass task with `--toolkit screens`.
No project lists it in its `toolkits` line in the registry, and none needs to: a skills-only toolkit needs no line in a project's allow list, on any launch, since the list keeps MCP servers and production access per project and such a toolkit starts no MCP server and reaches no production.
Skills-only is read from the toolkit's own files at each launch, as `bin/team-worker`'s header defines it.
The project needs a `team-stack` stack and a scripted walk its `AGENTS.md` names.
`team-worker` loads the toolkit from the code checkout `~/agent-team`, so a session can list it only once the PR that adds it is merged.
Before the first launch that loads a new or changed skill or agent of it, the coordinator runs `team-load-check --toolkit screens` and `team-load-check --context --toolkit screens`.

## What loads

- The skill `skills/judge-screens/SKILL.md`: its description in the session's starting context, its body only when the session invokes it.
- The agent `agents/screen-judge.md`: its description in the session's starting context.
  Its one tool is `Read`, it runs on opus, and it gets no `CLAUDE.md`, so it knows only its own prompt, the rubric and its pictures.
- No MCP server, hook or script.

## What it costs

- The two descriptions, about 140 tokens, in the starting context of every session that lists the toolkit.
- The skill's body, about 1,600 tokens, once, in the pass's planner.
- One opus judge for each 40 pictures, at most two at once.
  In the blind run below, each stand-in judge took 51,000 to 66,000 tokens and two to two and a half minutes.
- A stack for as long as the walk and the second look take.
  It is stopped while the judges read.

## Tests

`tests/toolkits/screens.test.mjs` checks the plugin's layout and manifest, that the toolkit is skills-only by the launch rule's property, that no file holds an exclamation mark or an em dash, the judge's tools, inputs and answer block, the skill's seven steps in order with their commands, and this README's sections.
The answer block is what the `check` of a project's walk accepts, which this repository cannot run, so a change to the block is also run against that check.
Check the plugin with `claude plugin validate --strict toolkits/screens`.

### The blind run

The blind run gives the judges pictures of screens with known faults and no word of them.
A change to the judge's prompt or model asks for a new run.

#### The run of 2026-12-27

Four faults were found whole and one in half, of nine, and every other finding but four of 105 was real, five of those only in part.
The numbers are the judge's alone.
The spec of T1115, the task that added this toolkit, holds the first pass back when fewer than half of the visible faults are found, and by the coordinator's ruling this run counts as under half, so the first pass does not run until Daniel has said to go on.

What ran:

- The model was `opus`, as passed at each launch.
- The pictures were 160 of Conventioner's screens, in four batches of 40, from four snapshots taken before the faults were fixed: `b5a82c85` (batch 1), `b77bfe27` (2), `bdcdb703` (3) and `4adf1cb8` (4).
  All four snapshots were served.
  A desktop picture is 1440x810 and a phone's 390x844.
- The rubric was the prose of Conventioner's `DESIGN.md` as it was on the day of the run (last changed in `4160a95f5`), all after its front matter.
- Each batch went to a fresh `general-purpose` agent whose prompt was the judge's body and its three input lines.
  So what was measured is that prompt and the model, not the shipped agent's tools: the stand-in had all the tools of its kind, the shell and the editors among them, where the shipped judge has `Read` alone, and it loads `CLAUDE.md` files, which the shipped judge does not.

The nine known faults, each visible at the pass's sizes.
The last column marks a fault whose broken rule today's `DESIGN.md` states, which a judge finds more easily.
No fix commit wrote that rule there itself, since the file was first written on 2026-11-25, after all nine fixes.

| Fault (fix commit) | Batch | Result | Rule in `DESIGN.md` |
|---|---|---|---|
| A settled market's priority rules wrap each answer a few letters to a line (`2ca83202`) | 1 | found | no |
| Market Setup's tabs inset their content 40px where the header above sits 24px in (`9b1ad98d`) | 2 | missed: one finding saw the offset and took the inset tab for the right one | no |
| The dashboard's Previously opened row squeezes its dates to a sliver (`19cf2b82`) | 3 | found, and in batch 1, which shows it too | no |
| The check-in email field is 22px tall on a phone, under a 44px button (`f455444d`) | 4 | found | yes |
| The drawer's Sign out row sits 3px left of the rows above (`fb5060d0`) | 4 | found | no |
| The password reset field's input is 10px wider than its box and paints over its border (`fb5060d0`) | 4 | missed | no |
| A long market name wraps to three lines, so its card is taller than its neighbours (`c6a40d40`) | 4 | missed | no |
| The result's occupant boxes are as wide as their names, and FULL TABLE is a badge in capitals (`633b6766`) | 4 | found in half: the capitals badge was named, the box widths were not | for the capitals |
| The floorplan page places the market's frame unlike the other market pages (`e64f25fe`) | 4 | missed | no |

The other findings: 105, of which 96 are real, 5 real in part and 4 false.
Each was looked up in its picture and in today's design documents, and its reason is in the task's `.scratch/task/work/blind-run/`, with each prompt and reply, not in git.
Two of the four false ones call the primary button's 600 weight wrong: the prose of `DESIGN.md` does not say that a primary button has it.

Tokens and time: 235,449 tokens in all, about nine agent-minutes, and about five minutes by the clock with two judges at once.

What the numbers are not:

- They measure the judge alone, not the second look, in which the planner checks each finding.
- A second run after a prompt change would be no independent measure, since the faults are the same.
  The spec allowed one change of the prompt, and it was not used: each missed fault is already in the judge's checklist in general words.
- Which files a judge opened was not checked, only what its prompt named.
