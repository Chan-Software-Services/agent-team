// The gate's OpenCode 2 plugin that runs command-guard before each shell call of the gate's agents,
// as gate-claude-settings.json's PreToolUse hook does on a Claude gate. bin/lib/opencode-gate loads
// it for the gate's OpenCode alone, by this directory, $HOME/agent-team/bin/lib/opencode-guard, in
// OPENCODE_CONFIG_CONTENT's plugins list, which OpenCode adds to the plugins of Daniel's
// opencode-gate.json without changing that file. OpenCode 2 loads a plugin only from a directory,
// this file as its server entry, and runs no plugin written for OpenCode 1.
//
// Its module is OpenCode 2's: one default export, a plain { id, setup } object, and no other
// export. setup awaits ctx.tool.hook("execute.before", handler), which OpenCode runs before every
// tool call, a subagent's and a Code Mode program's nested calls included, and whose throw rejects
// that call alone, unrun, the error's message shown to the agent. The handler reads the tool name
// as the hook sees it, event.tool, and judges by it:
// - shell: gives this checkout's bin/hooks/command-guard a Claude-shaped input, tool_name "Bash",
//   tool_input.command the call's event.input.command, and cwd its workdir resolved against
//   ctx.location.directory (that directory itself when the call has none), with CLAUDE_PROJECT_DIR
//   the session's project directory, ctx.location.project.directory (left to command-guard's own
//   git lookup when that is not a string or is "/"), and no AGENT_TEAM_ROLE, AGENT_TEAM_TASK or
//   CLAUDE_JOB_DIR, so the gate's agents take the no-role suffix and have no job tmp.
//   command-guard's exit 0 passes the call; its exit 2 refuses it with its stderr, which ends with
//   command-guard's checks line; any other end (an exit code, a signal, its 10-second timeout, a
//   start that fails, a command that is not a string) refuses it too, naming why, so a guard that
//   cannot decide refuses.
// - execute, Code Mode's tool: refused, since the gate never ran Code Mode on OpenCode 1 and the
//   guard cannot read what a Code Mode program runs; its agents run each command with the shell tool.
// - automation_create, opencode_worktree_remove and opencode_session_move, tools OpenCode 2.5.1 adds
//   to every agent: refused, since the first stores a shell command that OpenCode runs later with no
//   hook before it, the second deletes a worktree's files and the third moves the session out of the
//   directory command-guard judges from, none of which command-guard reads. The names are the ones
//   the hook sees, a tool's namespace and name joined by "_" (effectiveName, packages/core/src/
//   tool/runtime.ts at tag v2.5.1).
// - any other tool passes.
//
// Checks: tool (named only on a refusal of a tool), command (the call's input.command, a string),
// guard (command-guard's run and its exit). Each refusal of the plugin's own ends with its checks
// line, as a guard hook's does: "opencode-guard checks: tool; refused at tool:execute." for Code
// Mode, "opencode-guard checks: command; could not decide at command." when the command is not a
// string, and "opencode-guard checks: command, guard; could not decide at guard." when
// command-guard could not start, timed out, was ended by a signal, exited 2 with nothing on stderr
// or exited other than 0 or 2. It writes no report (TEAM_GUARD_REPORT), which command-guard, given
// the plugin's environment, writes for its own runs.
//
// OpenCode refuses a module with any other default export or none, so this file exports one value.
import { spawn } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const guard = fileURLToPath(new URL("../../hooks/command-guard", import.meta.url));
const timeoutMs = 10000;
const suffix = "; a guardrail, so do not reach it another way.";

// A refusal of the plugin's own: <message>, then the checks line naming <checks>, the last of
// them the one that could not decide.
function undecided(message, checks) {
  return new Error(`${message}${suffix}\nopencode-guard checks: ${checks.join(", ")}; could not decide at ${checks.at(-1)}.`);
}

// Run command-guard on input with env: resolves to { code, signal, stderr }, or rejects when it
// cannot start.
function runGuard(input, env) {
  return new Promise((resolve, reject) => {
    const child = spawn(guard, [], { env, stdio: ["pipe", "ignore", "pipe"], timeout: timeoutMs });
    let stderr = "";
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk) => {
      stderr += chunk;
    });
    child.on("error", reject);
    child.on("close", (code, signal) => resolve({ code, signal, stderr: stderr.trim() }));
    child.stdin.on("error", () => {});
    child.stdin.end(JSON.stringify(input));
  });
}

// The tools refused whole, by the name the hook sees, and why the agent is told.
const refused = {
  execute: "Code Mode's execute tool is off on the gate; run each command with the shell tool",
  automation_create: "the automation_create tool is off on the gate, since it stores a command that runs later with no guard before it; run each command with the shell tool",
  opencode_worktree_remove: "the opencode_worktree_remove tool is off on the gate, since it deletes files with no guard before it; the gate's agents remove no worktree",
  opencode_session_move: "the opencode_session_move tool is off on the gate, since it moves the session out of the directory the guard judges from; the gate's agents stay in their worktree",
};

async function judgeShell(event, ctx) {
  const command = event.input?.command;
  if (typeof command !== "string") {
    throw undecided("Blocked by command-guard: it could not read the shell call's command (input.command, a string)", ["command"]);
  }
  const workdir = event.input.workdir;
  const directory = ctx.location.directory;
  const cwd = path.resolve(directory, typeof workdir === "string" ? workdir : ".");
  const env = { ...process.env };
  delete env.AGENT_TEAM_ROLE;
  delete env.AGENT_TEAM_TASK;
  delete env.CLAUDE_JOB_DIR;
  delete env.CLAUDE_PROJECT_DIR;
  const project = ctx.location.project?.directory;
  if (typeof project === "string" && project !== "/") env.CLAUDE_PROJECT_DIR = project;
  let result;
  try {
    result = await runGuard({ tool_name: "Bash", tool_input: { command }, cwd }, env);
  } catch (error) {
    throw undecided(`Blocked by command-guard: it could not start (${error.message})`, ["command", "guard"]);
  }
  if (result.code === 0) return;
  if (result.code === 2 && result.stderr) throw new Error(result.stderr);
  const end = result.signal ? `was ended by ${result.signal}` : `exited ${result.code}`;
  const said = result.stderr ? `: ${result.stderr}` : "";
  throw undecided(`Blocked by command-guard: it ${end}${said}`, ["command", "guard"]);
}

export default {
  id: "agent-team-command-guard",
  async setup(ctx) {
    await ctx.tool.hook("execute.before", async (event) => {
      if (event.tool === "shell") return judgeShell(event, ctx);
      if (Object.hasOwn(refused, event.tool)) {
        throw new Error(`Blocked by opencode-guard: ${refused[event.tool]}${suffix}\nopencode-guard checks: tool; refused at tool:${event.tool}.`);
      }
    });
  },
};
