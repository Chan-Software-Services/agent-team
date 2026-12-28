# lead

The builder of a task drawn for the setup `lead` in the trial of builder setups (`CONTEXT.md`, "Setup"): an Opus lead that writes no code, and Haiku helpers that make each change.

## When a launch has it

`team-worker` adds it to a builder's launch when the task's `opened` line says `builder_setup` `lead` and no rescue was launched, and takes it out of any other launch of a task, whatever was passed.
T0, the load check, takes it when it is given.
No project lists it in its `toolkits` line, and none needs to.
It needs Linux with Landlock ABI 3 or later: any other machine refuses the launch.

## What loads

- `agents/helper.md`: the agent `lead:helper`, on Haiku at effort `high`, with a window of 100,000 tokens, the lowest Claude Code takes, since Haiku's price rises fivefold for a prompt over it.
  It has no `Agent` tool, so a helper starts no helper.
- `roles/builder.md`: the line in the builder's prompt that sends it to `sops/builder-lead.md`.
- `settings.json`: `AGENT_TEAM_SETUP=lead` and the hooks of `team guard lead`.
  `team-worker` layers it over the worker's and the builder's settings, so the hooks do not hang on the plugin loading, and fills two placeholders of its own: `@CONFINE_DIR@`, the launch's confinement directory, and `@PROMPT_FILE@`, its generated prompt file, which a helper is told to read as it starts.
- No MCP server, skill or script.

## What holds it

- `team guard lead` refuses the lead's writes outside `.scratch/`, and gives each helper's shell call its own write set.
- The session's shell runs in the write set of the role `lead` (`bin/lib/confine-writes`), whatever the project's `confine` key says.
- `command-guard` refuses the lead's own `gh` and `git push`, and holds every call of the session to the broker row.

No other hook of the session may answer a shell call with `updatedInput`: Claude Code keeps only the last answer, and a helper's call without the guard's mark gets the lead's write set.

## Tests

`tests/team-worker.bats` holds the launch and the hooks' form, `tests/repo.bats` the PreToolUse hook's block on failure and timeout, the agent's definition and the manual, and `crates/team-cli/tests/guard_lead.rs` the guard.
