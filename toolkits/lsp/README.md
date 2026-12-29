# lsp

A TypeScript and JavaScript language server and a Python one, and a two-line session-start banner that names the `LSP` tool they give a session.
With the servers a worker can ask for a symbol's definition, its references or a file's symbols instead of searching for them, and gets the type errors and warnings of such a file after each edit of it.
They are the servers of Anthropic's `typescript-lsp` and `pyright-lsp` plugins, for the same file extensions, at versions this repository pins.

## When the coordinator gives it

To the tasks in the arm of the language servers' setup trial: `--toolkit lsp` on the task's planner, when it has one, and on its first builder (`team-worker T<n> builder <worktree> --toolkit lsp -- ...`), which `team-next` carries on to its later builders and its reviewers, so a whole task is in one arm.
Never with the `rust` toolkit in the trial, since rust-analyzer gives a session the `LSP` tool anyway.
How a setup trial gives a toolkit to alternate tasks of one project is in the "Trialling a setup change" section of `sops/model-trials.md`.
The coordinator gives it on a project only once that project lists `lsp` in its `toolkits` in `projects.toml`, and only on a machine where `team-doctor`'s `servers` line passes, which says the servers are installed.
Before its first launch on a project, the coordinator runs `team-load-check --toolkit lsp` and `team-load-check --context --toolkit lsp`.

## What loads

The same for the planner, the builder and the reviewer.
No MCP server and no skill.

- The language server `typescript`, for `.ts`, `.tsx`, `.mts`, `.cts`, `.js`, `.jsx`, `.mjs` and `.cjs` files: `typescript-language-server` 6.1.0 over TypeScript 6.0.3.
  TypeScript 6 and not 7, because TypeScript 7 ships no `tsserver`, which `typescript-language-server` runs, and its own server (`tsc --lsp --stdio`) pushes no diagnostics, the only kind Claude Code takes.
  A worktree with a TypeScript of its own in the `node_modules` at its root is served by that one, when it has a `tsserver`, and any other by 6.0.3.
  Its option `disableAutomaticTypingAcquisition` is on, since `tsserver` would otherwise run `npm install` of `@types` packages for a JavaScript project, into `~/.cache/typescript`.
  The installed package leaves out the `docs/configuration.md` its README points to, so the option's name was read in its `lib/cli.mjs`, and the test checks that each `tsserver` starts with `--disableAutomaticTypingAcquisition`.
- The language server `pyright`, for `.py` and `.pyi` files: `pyright-langserver` of pyright 1.1.414.
  It resolves imports through the `python` on the session's `PATH`.
- Both are declared inline in `.claude-plugin/plugin.json` as `lspServers`, with their pushed diagnostics on (the default), 30 s to start, 5 s to shut down and at most two restarts.
  The config object is strict, an unknown key failing the plugin's load, so the test holds its keys.
- `scripts/lsp-server <typescript|pyright>`, the command of both, runs the server from its own checkout's `servers/lsp/node_modules/.bin/`, which `servers/install` fills from `servers/lsp/package-lock.json`; nothing is on `PATH`.
  When the server is not installed it exits 1 with one line on stderr naming `servers/install`.
- The session-start hook `scripts/lsp-banner` (`SessionStart` with no matcher, so it runs on startup, resume, clear and compact, and a compacted session gets the banner back; timeout 5 s).
  It prints two lines, the same for every role: the files the `LSP` tool serves and how to load it, and when to use it.

## What it costs

- The banner, two lines of 271 characters in all, about 70 tokens, in every session that lists the toolkit.
- The `LSP` tool is deferred in a worker session: its name alone is in the starting context, and its definition only once the session loads it with `ToolSearch`; `team-load-check --context --toolkit lsp` measures what each role starts with.
- What each `LSP` call returns, and the errors and warnings that come after an edit.
- Memory, resident, measured on home-pc on 2026-12-27 with the test's client on a worktree of this repository, after one `documentSymbol` call to each server, and the same 25 s later:
  - `typescript`, on `bin/lib/opencode-guard/server.js`: about 485 MB, in three processes (`typescript-language-server` 68 MB, and two `tsserver` of 202 MB and 215 MB).
  - `pyright`, on `bin/lib/command_rules.py`: about 350 MB, in one process.
  - So about 840 MB for a session that runs both, and about 2.5 GB for three such builders at once.
- Time, in the same run, from starting the server to its answer: 3 s for `typescript` and 8 s for `pyright`, both started at once, on a machine busy with other work.

## What it writes

Nothing in the worktree, and no log and no downloaded types under the home directory.
`tsserver` leaves Node's compile cache in the folder `NODE_COMPILE_CACHE` names, which in the team's sessions, but not a confined builder's, is under `~/.cache/agent-team/sessions`, else in `node-compile-cache/` in the temporary directory (`TMPDIR`, else `/tmp`).
Each server ended by a signal, as the check below ended it, leaves an empty directory or two in the temporary directory.

Checked on home-pc on 2026-12-26 with `find -newer` on a stamp file, over a run of each server from its start through one `documentSymbol` call to its end:

- With an empty home directory of its own, each server left it empty, and the worktree unchanged.
- With the real home directory, what changed in `~/.cache`, `~/.config`, `~/.local`, `~/.npm` and the home directory's own entries was sccache's cache, the team's state in `~/.local/state/agent-team` and `~/.cargo`, which the machine's other sessions were using, and nothing of TypeScript's, Node's or pyright's.
  The rest of the home directory was not searched, since it holds the session records.

## Tests

`tests/toolkits/lsp.test.mjs` checks the plugin's layout (its manifest, each server's keys and values exactly, the hook's command and timeout, and no MCP config, `.lsp.json` or skill), the banner's two lines, its extensions being those of the servers, and, in a copy of the toolkit, `lsp-server`'s usage line, its missing-install line and that it runs its own checkout's server with stdin and stdout untouched.
Then it starts each real server as Claude Code does, through `tests/toolkits/helpers/lsp.mjs`, on a small project with a type error: the server pushes that error once the file is open, and answers `definition` and `documentSymbol`; the TypeScript one reports its bundled 6.0.3.
Those cases need `servers/install`: without it they skip, naming why, and fail under `CI=true`.
