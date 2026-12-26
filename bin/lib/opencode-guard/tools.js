// The tools an OpenCode gate's agents may call: the one list server.js judges each call by, and
// bin/lib/opencode-probe.mjs checks the installed OpenCode's offered tools against.
// A row is a tool's name as the execute.before hook sees it, its verdict and one reason:
// - allowed: the call passes with no check of its input.
// - judged: the call's command goes to command-guard, which passes or refuses it.
// - refused: the call is refused, and why is what the agent is told.
// A name with no row is refused too, with one general reason (server.js), so a tool a new OpenCode
// release adds, or an MCP server's or another plugin's tool, is off on the gate until Daniel judges
// it and gives it a row here: this directory is a guarded path, changed only by a PR Daniel merges
// by their own word.
// The name the hook sees is the name the model called for a top-level call, which OpenCode hands
// over before it looks the tool up, so it can be any text; for a call made inside Code Mode or by
// another tool it is the tool's registry name, <namespace>_<name> with every character outside
// [a-zA-Z0-9_-] as "_" (an MCP server's tool: <server>_<tool>).
// The rows are OpenCode 2.5.1's, read from its source (packages/core/src/tool/plugin/): the tools it
// offers a gate agent directly, but Code Mode's execute, are allowed or judged, and of the rest
// (the tools behind a flag, inside Code Mode's catalog, of the browser plugin), only the three that
// needed their own reason have a row. A move of bin/lib/tools.lock's opencode pin rereads the list
// against the new version.
export const tools = {
  shell: { verdict: "judged", why: "runs a command, which command-guard reads first" },
  read: { verdict: "allowed", why: "reads a file or lists a directory, and runs no command" },
  // write, edit and patch run no command only while no formatter is on, since each starts the
  // written file's formatter with no hook before it: bin/lib/opencode-gate sets formatter to false.
  write: { verdict: "allowed", why: "writes the one file its call names, and runs no command" },
  edit: { verdict: "allowed", why: "changes text in the one file its call names, and runs no command" },
  patch: {
    verdict: "allowed",
    why: "changes the files its patch names and runs no command; a GPT-5 model's edit and write",
  },
  glob: { verdict: "allowed", why: "lists the file names a pattern matches" },
  grep: { verdict: "allowed", why: "searches file contents for a pattern" },
  question: { verdict: "allowed", why: "asks the session's user a question, and runs no command" },
  skill: { verdict: "allowed", why: "loads a skill's instructions into the session" },
  subagent: {
    verdict: "allowed",
    why: "starts a child session in the same OpenCode, whose tool calls come through this hook too",
  },
  webfetch: { verdict: "allowed", why: "fetches a URL's content, and runs no command" },
  websearch: { verdict: "allowed", why: "searches the web, and runs no command" },
  // The guard cannot read what a Code Mode program runs, and the gate never ran Code Mode.
  execute: {
    verdict: "refused",
    why: "Code Mode's execute tool is off on the gate; run each command with the shell tool",
  },
  automation_create: {
    verdict: "refused",
    why: "the automation_create tool is off on the gate, since it stores a command that runs later with no guard before it; run each command with the shell tool",
  },
  opencode_worktree_remove: {
    verdict: "refused",
    why: "the opencode_worktree_remove tool is off on the gate, since it deletes files with no guard before it; the gate's agents remove no worktree",
  },
  opencode_session_move: {
    verdict: "refused",
    why: "the opencode_session_move tool is off on the gate, since it moves the session out of the directory the guard judges from; the gate's agents stay in their worktree",
  },
};
