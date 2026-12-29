# look

The `draw-options` skill, for a session that is about to ask Daniel how something on a screen should look.
It draws the options as pictures with the project's own styles and made-up data, through the `look` command (`servers/look.mjs`), and keeps the option Daniel picks with the plan; when Daniel asks to open one, the coordinator runs `look open`, which gives them a link on the private network.
A choice that one sentence settles stays in words.

## When a launch gets it

`team-worker` adds it to every planner's and topic session's launch, after any toolkit given with `--toolkit`; T0 gets it only by name.
No project lists it in its `toolkits` line in the registry, and none needs to: it is skills-only, as `bin/team-worker`'s header defines it.
`team-worker` loads the toolkit from the code checkout `~/agent-team`, so a session has it only once the PR that adds it is merged.
Before the first launch that loads a new or changed skill of it, the coordinator runs `team-load-check --toolkit look` and `team-load-check --context --toolkit look`.

## What loads

- The skill `skills/draw-options/SKILL.md`: its description in the session's starting context, its body only when the session is about to ask how something looks.
- No MCP server, hook or script; the session runs `look` with Bash.

## What it costs

- The skill's description, about 120 tokens, in the starting context of every planner and topic session.
- Its body, about 2,000 tokens, once, in a session that draws.
- No server or process in a session; `look shoot` starts a headless Chromium and ends it.
- While a prototype is open for Daniel, one user unit with at most 256 MB of memory, which `look close` ends, or four hours in which no option was loaded.

## Tests

`tests/toolkits/look.test.mjs` runs the skill's own example, its page and its `shots.json`, through `look page` and `look shoot`, beside the command's tests.
`evals/` holds two cases on a made-up app: `question-of-layout` passes only when the skill fires, and `question-of-font-size` only when it does not.
Run both from the code checkout with `claude plugin eval toolkits/look --no-publish --ablation none --trust-plugin`, and check the plugin with `claude plugin validate --strict toolkits/look`.
Results go to `evals/results/`, which is gitignored.
