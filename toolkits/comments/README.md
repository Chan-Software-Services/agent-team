# comments

The `/delete-comment <path>` skill, for a cleanup task that takes a project's comments out and keeps what they knew.
It lists the comments under a path with `comment-check list` (`crates/comment-check/`) and sorts each into one of four kinds: a Tautology or a Stale comment is deleted, an Excuse becomes a queue item file in the task directory, which `team-close` proposes to the queue, and a Decision record moves into an ADR or a constant's name.
It then lowers the project's comment baseline and writes a table of every comment, with its kind and where it went, for the PR body.

## When the coordinator gives it

The coordinator gives it to the launches of a comment cleanup task with `--toolkit comments`, and `team-next` carries it to the task's later builders and reviewers.
No project lists it in its `toolkits` line in the registry, and none needs to: a skills-only toolkit needs no line in a project's allow list, on any launch, since the list keeps MCP servers and production access per project and such a toolkit starts no MCP server and reaches no production.
Skills-only is read from the toolkit's own files at each launch, as `bin/team-worker`'s header defines it.
The project needs a `comment-check.toml` and its baseline, and the session needs `comment-check` on its `PATH`.
`team-worker` loads the toolkit from the code checkout `~/agent-team`, so a session can list it only once the PR that adds it is merged.
Before the first launch that loads a new or changed skill of it, the coordinator runs `team-load-check --toolkit comments` and `team-load-check --context --toolkit comments`.

## What loads

- The skill `skills/delete-comment/SKILL.md`: its description in the session's starting context, its body only when the session invokes it as `/delete-comment <path>`.
- No MCP server, hook or script.

## What it costs

- The skill's description, about 55 tokens, in the starting context of every session that lists the toolkit.
- Its body, about 1,300 tokens, once, in a session that invokes it.
- No server or process.

## Tests

`tests/toolkits/comments.test.mjs` checks the plugin's layout and manifest, that the toolkit is skills-only by the launch rule's property, the skill's name, description, size and five steps in order, the four kinds and each one's action, its queue item's front matter, its table's columns, this README's sections, and that the eval case's listing matches the repository its scaffold writes.
`evals/` holds one case, `sort-four-kinds`: a small repository with one comment of each kind, and the output of `comment-check list --json` for it in the prompt, since the eval's sandbox gives its session no Bash.
It passes when the skill fires and the reply's table gives each comment its kind.
Run it from the code checkout with `claude plugin eval toolkits/comments --no-publish --scaffold --ablation none --trust-plugin`, and check the plugin with `claude plugin validate --strict toolkits/comments`.
Results go to `evals/results/`, which is gitignored.
