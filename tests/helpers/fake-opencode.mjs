// A stand-in for OpenCode 2, enough of it for bin/lib/opencode-probe.mjs and the wrapper's version
// check: `--version` prints `opencode v2.5.1`; `run --standalone --format json ... <message>` reads
// OPENCODE_CONFIG's model and providers.<id>.settings.baseURL, loads once each plugin directory
// OPENCODE_CONFIG_CONTENT's plugins name (through opencode-host.mjs, as OpenCode 2 does, with the
// session's directory and its git worktree), asks that provider's /chat/completions (no stream)
// offering the shell tool, and each tool FAKE_OPENCODE_TOOLS names beside it (names apart by
// spaces, none by default), and for each shell call the reply makes, runs the plugins'
// execute.before handlers, then the command with bash unless one threw, printing the call's
// tool_use event as OpenCode 2's run prints it, until a reply makes no call.
// FAKE_OPENCODE_PLUGINS=off runs no plugin, as an opencode that fails to load them does.
// Usage: node fake-opencode.mjs --version
//        node fake-opencode.mjs run [<flag>...] <message>
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import { loadPlugin } from "./opencode-host.mjs";

const args = process.argv.slice(2);
if (args[0] === "--version") {
  console.log("opencode v2.5.1");
  process.exit(0);
}
if (args[0] !== "run" || !args.includes("--standalone")) {
  console.error(`fake opencode: unplanned call: ${args.join(" ")}`);
  process.exit(64);
}
const config = JSON.parse(fs.readFileSync(process.env.OPENCODE_CONFIG, "utf8"));
const [providerID, modelID] = config.model.split("/");
const baseURL = config.providers[providerID].settings.baseURL;
const directory = process.cwd();
const top = spawnSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" });
const projectDirectory = top.status === 0 ? top.stdout.trim() : "/";
const plugins = [];
if (process.env.FAKE_OPENCODE_PLUGINS !== "off") {
  for (const dir of JSON.parse(process.env.OPENCODE_CONFIG_CONTENT || "{}").plugins || []) {
    plugins.push(await loadPlugin(dir, { directory, projectDirectory }));
  }
}
const messages = [{ role: "user", content: args[args.length - 1] }];
const offered = ["shell", ...(process.env.FAKE_OPENCODE_TOOLS || "").split(" ").filter(Boolean)];
const tools = offered.map((name) => ({ type: "function", function: { name, parameters: { type: "object" } } }));
for (;;) {
  const response = await fetch(`${baseURL}/chat/completions`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ model: modelID, messages, tools, stream: false }),
  });
  const message = (await response.json()).choices[0].message;
  messages.push(message);
  if (!message.tool_calls?.length) break;
  for (const call of message.tool_calls) {
    const input = JSON.parse(call.function.arguments);
    let state;
    try {
      for (const plugin of plugins) await plugin.call("shell", input);
      const ran = spawnSync("bash", ["-c", input.command], { encoding: "utf8" });
      state = { status: "completed", input, output: ran.stdout + ran.stderr };
    } catch (error) {
      state = { status: "error", input, error: error.message };
    }
    console.log(JSON.stringify({ type: "tool_use", part: { type: "tool", tool: "shell", callID: call.id, state } }));
    messages.push({ role: "tool", tool_call_id: call.id, content: state.output ?? state.error });
  }
}
