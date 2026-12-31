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
// as the hook sees it, event.tool, and judges by its row in the tool list beside this file,
// tools.js, which names each tool a gate agent may call, so a name with no row there is refused:
// - shell, the one judged tool: gives this checkout's bin/hooks/command-guard a Claude-shaped
//   input, tool_name "Bash", tool_input.command the call's event.input.command, and cwd its
//   workdir resolved against ctx.location.directory (that directory itself when the call has
//   none), with CLAUDE_PROJECT_DIR the session's project directory,
//   ctx.location.project.directory (left to command-guard's own git lookup when that is not a
//   string or is "/"), and no AGENT_TEAM_ROLE, AGENT_TEAM_TASK or CLAUDE_JOB_DIR, so the gate's
//   agents take the no-role suffix and have no job tmp.
//   command-guard has the time the Claude gate's hook gives it: the timeout, in seconds, of the
//   PreToolUse hook whose command names command-guard in gate-claude-settings.json, beside this
//   directory, read within each shell call.
//   command-guard's exit 0 passes the call; its exit 2 refuses it with its stderr, which ends with
//   command-guard's checks line; any other end (an exit code, a signal, that time running out, a
//   start that fails) refuses it too, naming why, so a guard that cannot decide refuses. A call
//   whose command is not a string, and every call while the settings file gives no time (missing,
//   not JSON, no such hook, or a timeout that is no positive number), is refused with no run of
//   command-guard.
// - execute, Code Mode's tool: refused, since the gate never ran Code Mode on OpenCode 1 and the
//   guard cannot read what a Code Mode program runs; its agents run each command with the shell tool.
// - automation_create, opencode_worktree_remove and opencode_session_move, tools OpenCode 2.5.1 adds
//   to every agent: refused, since the first stores a shell command that OpenCode runs later with no
//   hook before it, the second deletes a worktree's files and the third moves the session out of the
//   directory command-guard judges from, none of which command-guard reads. The names are the ones
//   the hook sees, a tool's namespace and name joined by "_" (effectiveName, packages/core/src/
//   tool/runtime.ts at tag v2.5.1).
// - a tool the list allows (read, write, edit and the like, each with its reason there): passes,
//   its input unread.
// - any other name, one with no row in the list: refused with one general reason, which says the
//   tool is off on the gate until Daniel judges it and gives it a row in tools.js, and names the
//   tools the gate has. So a tool a later OpenCode adds, an MCP server's or another plugin's tool
//   (<server>_<tool> to the hook) and a name the model made up are all refused, the last before
//   OpenCode's own "no such tool" answer, since the hook runs before OpenCode looks the name up.
//   The refusal shows a name that is not plain (letters, digits, "_", ".", ":" and "-", at most 80)
//   as its JSON string cut to 80 characters, so every refusal of a tool is two lines.
//
// Checks: tool (named only on a refusal of a tool), command (the call's input.command, a string),
// guard (command-guard's time, its run and its exit). Each refusal of the plugin's own ends with
// its checks line, as a guard hook's does: "opencode-guard checks: tool; refused at tool:execute."
// for Code Mode and likewise for every refused name, as the refusal shows it,
// "opencode-guard checks: command; could not decide at command." when the command is not a
// string, and "opencode-guard checks: command, guard; could not decide at guard." when the
// settings give command-guard no time ("its time could not be read from
// gate-claude-settings.json", with why), or it could not start, timed out, was ended by a signal,
// exited 2 with nothing on stderr or exited other than 0 or 2. It writes no report
// (TEAM_GUARD_REPORT), which command-guard, given the plugin's environment, writes for its own
// runs.
//
// OpenCode refuses a module with any other default export or none, so this file exports one value
// and the tool list, which the probe reads too, is a module of its own.
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { tools } from "./tools.js";

const guard = fileURLToPath(new URL("../../hooks/command-guard", import.meta.url));
const settingsFile = new URL("../gate-claude-settings.json", import.meta.url);
const suffix = "; a guardrail, so do not reach it another way.";

// A refusal of the plugin's own: <message>, then the checks line naming <checks>, the last of
// them the one that could not decide.
function undecided(message, checks) {
  return new Error(`${message}${suffix}\nopencode-guard checks: ${checks.join(", ")}; could not decide at ${checks.at(-1)}.`);
}

// The milliseconds command-guard may run, as the gate's settings give it; throws why they give
// none. spawn would take a timeout of 0 as no limit.
function guardTimeMs() {
  const settings = JSON.parse(readFileSync(settingsFile, "utf8"));
  const hook = settings?.hooks?.PreToolUse?.flatMap((entry) => entry.hooks).find((one) => one?.command?.includes("command-guard"));
  if (!hook) throw new Error("it has no PreToolUse hook whose command names command-guard");
  const seconds = hook.timeout;
  if (!Number.isFinite(seconds) || seconds <= 0) {
    throw new Error(`its command-guard hook's timeout is ${JSON.stringify(seconds)}, no positive number`);
  }
  return Math.ceil(seconds * 1000);
}

// Run command-guard on input with env, ending it after timeout milliseconds: resolves to
// { code, signal, stderr }, or rejects when it cannot start.
function runGuard(input, env, timeout) {
  return new Promise((resolve, reject) => {
    const child = spawn(guard, [], { env, stdio: ["pipe", "ignore", "pipe"], timeout });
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

// The names a gate agent may call, shell first, as a refusal of any other name lists them.
const callable = Object.keys(tools).filter((name) => tools[name].verdict !== "refused");

// A tool name as a refusal shows it: itself when it is plain (letters, digits, "_", ".", ":" and
// "-", at most 80 of them), else its JSON string cut to 80 characters, so a name the model made up
// adds no line to the refusal and cannot pose as its checks line.
function shown(name) {
  if (typeof name === "string" && /^[A-Za-z0-9_.:-]{1,80}$/.test(name)) return name;
  return JSON.stringify(String(name)).slice(0, 80);
}

// A refusal of a tool: <why>, then the checks line naming <tool>.
function refusedTool(why, tool) {
  return new Error(`Blocked by opencode-guard: ${why}${suffix}\nopencode-guard checks: tool; refused at tool:${tool}.`);
}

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
  let timeout;
  try {
    timeout = guardTimeMs();
  } catch (error) {
    throw undecided(`Blocked by command-guard: its time could not be read from gate-claude-settings.json (${error.message})`, ["command", "guard"]);
  }
  let result;
  try {
    result = await runGuard({ tool_name: "Bash", tool_input: { command }, cwd }, env, timeout);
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
      // An own row alone: "constructor" and "toString" are names of every object, and no tool's.
      const row = typeof event.tool === "string" && Object.hasOwn(tools, event.tool) ? tools[event.tool] : undefined;
      if (row?.verdict === "allowed") return;
      if (row?.verdict === "judged") return judgeShell(event, ctx);
      if (row?.verdict === "refused") throw refusedTool(row.why, event.tool);
      const tool = shown(event.tool);
      throw refusedTool(
        `the ${tool} tool is not on the gate's list of tools, so it is off on the gate until Daniel judges it and gives it a row in bin/lib/opencode-guard/tools.js; the gate's tools are ${callable.join(", ")}`,
        tool,
      );
    });
  },
};
