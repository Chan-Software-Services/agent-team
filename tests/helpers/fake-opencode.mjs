// A stand-in for `opencode run --format json`, enough of it for bin/lib/opencode-probe.mjs: it
// reads OPENCODE_CONFIG's model and provider, asks that provider's /chat/completions (no stream)
// offering one bash tool, and for each bash call the reply makes, runs each plugin
// OPENCODE_CONFIG_CONTENT names (every export called with the session's directory and worktree, as
// opencode 1 does) through its tool.execute.before, then runs the command with bash unless one
// threw, printing the call's tool_use event as opencode does, until a reply makes no call.
// FAKE_OPENCODE_PLUGINS=off runs no plugin, as an opencode that runs none of them would.
// Usage: node fake-opencode.mjs run [<flag>...] <message>
import { spawnSync } from "node:child_process";
import fs from "node:fs";

const args = process.argv.slice(2);
if (args[0] !== "run") {
  console.error(`fake opencode: unplanned call: ${args.join(" ")}`);
  process.exit(64);
}
const config = JSON.parse(fs.readFileSync(process.env.OPENCODE_CONFIG, "utf8"));
const [providerID, modelID] = config.model.split("/");
const baseURL = config.provider[providerID].options.baseURL;
const directory = process.cwd();
const top = spawnSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" });
const worktree = top.status === 0 ? top.stdout.trim() : "/";
const hooks = [];
if (process.env.FAKE_OPENCODE_PLUGINS !== "off") {
  for (const plugin of JSON.parse(process.env.OPENCODE_CONFIG_CONTENT || "{}").plugin || []) {
    for (const fn of Object.values(await import(plugin))) hooks.push(await fn({ directory, worktree }));
  }
}
const messages = [{ role: "user", content: args[args.length - 1] }];
const tools = [{ type: "function", function: { name: "bash", parameters: { type: "object" } } }];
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
      for (const hook of hooks) await hook["tool.execute.before"]?.({ tool: "bash", sessionID: "s", callID: call.id }, { args: input });
      const ran = spawnSync("bash", ["-c", input.command], { encoding: "utf8" });
      state = { status: "completed", input, output: ran.stdout + ran.stderr };
    } catch (error) {
      state = { status: "error", input, error: error.message };
    }
    console.log(JSON.stringify({ type: "tool_use", part: { type: "tool", tool: "bash", callID: call.id, state } }));
    messages.push({ role: "tool", tool_call_id: call.id, content: state.output ?? state.error });
  }
}
