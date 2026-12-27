# screens

The `judge-screens` skill and the `screen-judge` agent, for a visual pass: a task that looks over every screen of a project's app and reports what looks wrong.
The skill pictures the screens with the project's scripted walk, gives the pictures in batches to judges that are told nothing about what to expect, checks each finding itself and writes a report that recommends nothing.
The toolkit names no project: the pass's task says which project it is, and the project's `AGENTS.md` names its scripted walk, a command that takes `capture`, `batches`, `check` and `mark`.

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
  The blind run's record below has a place for their tokens and minutes.
- A stack for as long as the walk and the second look take.
  It is stopped while the judges read.

## Tests

`tests/toolkits/screens.test.mjs` checks the plugin's layout and manifest, that the toolkit is skills-only by the launch rule's property, that no file holds an exclamation mark or an em dash, the judge's tools, inputs and answer block, the skill's seven steps in order with their commands, and this README's sections.
The answer block is what the `check` of a project's walk accepts, which this repository cannot run, so a change to the block is also run against that check.
Check the plugin with `claude plugin validate --strict toolkits/screens`.

### The blind run

The blind run gives the judges pictures of screens with known faults and no word of them.
A change to the judge's prompt or model asks for a new run.

Not run yet.
Its record goes here: the date, the model, the commit pictured, each known fault as found, missed or not visible, the counts of real and false findings, the tokens and the minutes.
