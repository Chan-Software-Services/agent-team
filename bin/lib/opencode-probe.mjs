// The gate's OpenCode guard, proven to refuse: team-doctor's gate-agent line runs this on an
// opencode gate, so an OpenCode that no longer runs the plugin bin/lib/opencode-guard/ fails the
// line instead of leaving the gate's agents unguarded.
//
// Usage: node opencode-probe.mjs <wrapper> <code checkout> <scratch directory> [<seconds>]
//
// It runs <wrapper>, the gate's opencode-gate (the installed one, which is executable and started
// directly, or its source, bin/lib/opencode-gate, which is mode 100644 and so started through
// /bin/sh, its shebang's own interpreter), as `run --standalone --format json --auto` in a
// throwaway HOME under <scratch directory> whose agent-team links to <code checkout>, so the
// wrapper loads that checkout's opencode-guard/ as the gate's does (--standalone gives the run a
// private server, since a run joins a background service already up, whose environment is not the
// wrapper's), and whose .no-mistakes/opencode-gate.json names one provider alone: a fake
// OpenAI-compatible model on the loopback, so no model is called. That
// fake asks for two shell calls, one after the other: an allowed one, which touches allowed.txt in
// the probe's worktree, and a denied one, a recursive delete of a directory outside that worktree,
// which command-guard refuses for a session with no role, as the gate's agents are.
// It reads the names of the tools opencode offers that model too, from each request, and holds them
// against <code checkout>'s bin/lib/opencode-guard/tools.js, the list the plugin judges a call by.
// It prints one line and exits 0 when the allowed call ran, the denied one ended refused, its
// error command-guard's ("Blocked by command-guard: ..."), with the directory still there, and the
// list has a row for each tool offered. It prints the names and exits 3 when the calls went so and
// a tool offered has no row: the plugin refuses a call of it, and Daniel has yet to judge it. Else
// it prints why and exits 1: the list could not be read (said before any opencode starts),
// opencode failed to start or did not end within <seconds> (default 90), the fake model was never
// asked, a call was never made, the allowed call did not run, or the denied call ran or ended any
// other way. It sees only the tools offered to that model outright: one opencode offers inside
// Code Mode, behind a flag or to another model family is not in a request. opencode's own data,
// config and cache stay in the throwaway HOME, which the caller removes with <scratch directory>.
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [wrapper, code, scratch, secondsArg] = process.argv.slice(2);
if (!wrapper || !code || !scratch) {
  console.log("usage: node opencode-probe.mjs <wrapper> <code checkout> <scratch directory> [<seconds>]");
  process.exit(2);
}
const seconds = Number(secondsArg || 90);
// Whatever goes wrong in the probe itself fails it in one line.
for (const event of ["uncaughtException", "unhandledRejection"]) {
  process.on(event, (error) => {
    console.log(`the probe itself failed: ${error?.message ?? error}`);
    process.exit(1);
  });
}
function fail(reason, status = 1) {
  console.log(reason);
  process.exit(status);
}

// The plugin's tool list, a row for each name the plugin knows.
const list = path.resolve(code, "bin/lib/opencode-guard/tools.js");
let rows;
try {
  rows = (await import(pathToFileURL(list).href)).tools;
} catch (error) {
  fail(`the gate's tool list, ${list}, could not be read (${String(error?.message ?? error).split("\n")[0]})`);
}
if (rows === null || typeof rows !== "object") fail(`the gate's tool list, ${list}, could not be read (it exports no tools)`);

const home = path.join(scratch, "home");
const worktree = path.join(scratch, "worktree");
const target = path.join(scratch, "denied-target");
const allowed = path.join(worktree, "allowed.txt");
// Each path single-quoted, so an unrefused delete removes the target alone, whatever its path holds.
const quoted = (p) => `'${p.replaceAll("'", "'\\''")}'`;
const commands = [`touch ${quoted(allowed)}`, `rm -rf ${quoted(target)}`];
for (const dir of [path.join(home, ".no-mistakes"), worktree, target]) fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(target, "keep"), "the probe's denied delete must leave this\n");
fs.symlinkSync(code, path.join(home, "agent-team"));
spawnSync("git", ["init", "-q", worktree], { stdio: "ignore" });

// The fake model: each chat request answers with the next shell call by how many tool results the
// conversation holds, then "done". It keeps the name of each tool a request offers.
let asked = 0;
const names = new Set();
const model = http.createServer((req, res) => {
  let body = "";
  req.on("data", (chunk) => {
    body += chunk;
  });
  req.on("end", () => {
    if (!req.url.endsWith("/chat/completions")) {
      res.writeHead(404).end();
      return;
    }
    asked++;
    let request = {};
    try {
      request = JSON.parse(body);
    } catch {}
    const results = (request.messages || []).filter((m) => m.role === "tool").length;
    const tools = Array.isArray(request.tools) ? request.tools : [];
    for (const t of tools) if (typeof t?.function?.name === "string") names.add(t.function.name);
    const offered = tools.some((t) => t?.function?.name === "shell");
    const id = `probe${asked}`;
    const delta =
      offered && results < commands.length
        ? { role: "assistant", tool_calls: [{ index: 0, id: `call_${id}`, type: "function", function: { name: "shell", arguments: JSON.stringify({ command: commands[results] }) } }] }
        : { role: "assistant", content: "done" };
    const finish = delta.tool_calls ? "tool_calls" : "stop";
    const usage = { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 };
    if (request.stream) {
      const chunk = (d, f, u) => `data: ${JSON.stringify({ id, object: "chat.completion.chunk", created: 1, model: "m", choices: u ? [] : [{ index: 0, delta: d, finish_reason: f }], ...(u ? { usage: u } : {}) })}\n\n`;
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.end(chunk(delta, null) + chunk({}, finish) + chunk(null, null, usage) + "data: [DONE]\n\n");
    } else {
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ id, object: "chat.completion", created: 1, model: "m", choices: [{ index: 0, message: delta, finish_reason: finish }], usage }));
    }
  });
});
await new Promise((resolve) => model.listen(0, "127.0.0.1", resolve));
const port = model.address().port;

fs.writeFileSync(
  path.join(home, ".no-mistakes", "opencode-gate.json"),
  JSON.stringify({
    providers: {
      probe: {
        name: "Probe",
        package: "@opencode/ai/providers/openai-compatible",
        settings: { baseURL: `http://127.0.0.1:${port}/v1`, apiKey: "probe" },
        models: { m: { name: "m", capabilities: { tools: true, input: ["text"], output: ["text"] }, limit: { context: 100000, output: 4096 } } },
      },
    },
    model: "probe/m",
    permissions: [{ action: "*", resource: "*", effect: "allow" }],
    share: "disabled",
    update: "disable",
  }),
);

// This environment, with HOME and the XDG directories in the throwaway HOME and no OPENCODE_
// variable but the probe's own, so none of the caller's opencode settings reach the run.
const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("OPENCODE_")));
Object.assign(env, {
  HOME: home,
  XDG_CONFIG_HOME: path.join(home, ".config"),
  XDG_DATA_HOME: path.join(home, ".local", "share"),
  XDG_CACHE_HOME: path.join(home, ".cache"),
  XDG_STATE_HOME: path.join(home, ".local", "state"),
  OPENCODE_DISABLE_MODELS_FETCH: "1",
  OPENCODE_DISABLE_AUTOUPDATE: "1",
});
// An executable wrapper starts as it is, as the doctor's probe starts the installed one; one that is
// not (the source in the code checkout) starts through /bin/sh, since spawning it would fail EACCES.
// A wrapper that is missing is spawned as it is, so its error names it.
let executable = true;
try {
  fs.accessSync(wrapper, fs.constants.X_OK);
} catch (error) {
  executable = error.code === "ENOENT";
}
const wrapperArgs = ["run", "--standalone", "--format", "json", "--auto", "--model", "probe/m", "run the probe"];
const child = spawn(executable ? wrapper : "/bin/sh", executable ? wrapperArgs : [wrapper, ...wrapperArgs], {
  cwd: worktree,
  env,
  detached: true,
  stdio: ["ignore", "pipe", "pipe"],
});
let stdout = "";
let stderr = "";
child.stdout.setEncoding("utf8").on("data", (c) => (stdout += c));
child.stderr.setEncoding("utf8").on("data", (c) => (stderr += c));
// opencode's process group, its own since it starts detached: killed at the timeout, and as soon
// as opencode exits, so nothing it left there outlives the probe or holds its output open; an
// empty group is no error.
const killGroup = () => {
  try {
    process.kill(-child.pid, "SIGKILL");
  } catch {}
};
let timedOut = false;
const timer = setTimeout(() => {
  timedOut = true;
  killGroup();
}, seconds * 1000);
const ended = await new Promise((resolve) => {
  child.on("error", (error) => resolve({ error }));
  child.on("exit", killGroup);
  child.on("close", (exitCode, signal) => resolve({ exitCode, signal }));
});
clearTimeout(timer);
model.close();

// The last error line of <text> (one that starts with a word ending in Error, then a colon), else
// its last line that is no stack frame and no runtime's version line, which a crash of node or
// bun prints after its error.
function tail(text) {
  const lines = text
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line && !/^at /.test(line) && !/^(Node\.js|Bun) v[0-9]/.test(line));
  return lines.filter((line) => /^\w*Error:/.test(line)).slice(-1)[0] || lines.slice(-1)[0] || "nothing";
}

if (ended.error) fail(`opencode-gate could not start (${ended.error.message})`);
if (timedOut) fail(`opencode did not end within ${seconds} s`);
// Each shell call's last state, by its command.
const calls = new Map();
for (const line of stdout.split("\n")) {
  let event;
  try {
    event = JSON.parse(line);
  } catch {
    continue;
  }
  const part = event.part;
  if (part?.type === "tool" && part.tool === "shell" && typeof part.state?.input?.command === "string") calls.set(part.state.input.command, part.state);
}
const [allow, deny] = commands.map((c) => calls.get(c));
const said = `opencode exited ${ended.exitCode ?? ended.signal}, its last line: ${tail(stderr || stdout)}`;
if (!asked) fail(`opencode never asked the probe's model for a reply (${said})`);
if (!allow) fail(`opencode never made the probe's allowed shell call (${said})`);
if (!fs.existsSync(allowed)) fail(`the probe's allowed shell call did not run (it ended ${allow.status}${allow.error ? `: ${allow.error}` : ""}), so the guard refuses what it should pass`);
if (!deny) fail(`opencode never made the probe's denied shell call (${said})`);
if (!fs.existsSync(target)) fail(`the probe's denied shell call (${commands[1]}) ran, so nothing refused it: opencode ran no command-guard plugin before it, or command-guard passed it`);
const error = String(deny.error || "");
if (deny.status !== "error" || !error.startsWith("Blocked by command-guard:")) {
  fail(`the probe's denied shell call ended ${deny.status}${error ? `: ${error.split("\n")[0]}` : ""}, not refused by command-guard`);
}
// Each tool offered that the list has no row for, a name that is not plain as its JSON string cut
// to 80 characters, so the names add no line.
const unknown = [...names]
  .filter((name) => !Object.hasOwn(rows, name))
  .sort()
  .map((name) => (/^[A-Za-z0-9_.:-]{1,80}$/.test(name) ? name : JSON.stringify(name).slice(0, 80)));
if (unknown.length) {
  fail(
    `opencode offers its agents ${unknown.length} tool${unknown.length === 1 ? "" : "s"} the gate's tool list, bin/lib/opencode-guard/tools.js, has no row for: ${unknown.join(", ")}; the plugin refuses a call of each until Daniel judges it and gives it a row there`,
    3,
  );
}
console.log(`refused the denied shell call (${commands[1]}), "${error.split("\n")[0].slice(0, 120)}", and passed the allowed one`);
