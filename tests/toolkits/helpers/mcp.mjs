// A toolkit's MCP server started as its .mcp.json declares, with @TEAM_CODE@ resolved to this
// checkout and @WORKTREE@ to a session's worktree, and AGENT_TEAM_ROLE=ops in its environment unless
// the test names another role or none (what team-worker does for an ops launch's servers), spoken
// to over stdio by a minimal MCP client.
//
//   const server = startToolkitServer("prod-read", { home, opDir, env, path, role, cwd });
//                                  `cwd`, the server's working directory (a session's worktree),
//                                  the test's own when left out
//   await server.initialize();                         or initialize({ elicitation: true })
//   const tools = await server.listTools();
//   const result = await server.callTool("find", { database, collection, filter });
//                                  or callTool(name, args, { progressToken, timeoutMs }), which
//                                  asks for progress notifications (in fromServer) and waits
//                                  `timeoutMs` for the answer, 30 seconds when left out
//   await server.close();
//   server.stdout, server.stderr   everything the server printed, for leak checks
//   server.pid, server.exited      the server process, and a promise of { code, signal }
//   server.spied()                 the spied commands the server ran (see spyDir)
//   server.fromServer              requests and notifications the server sent; an elicitation
//                                  request is answered with a decline, any other request refused
//
// startServer({ command, args, env }, options) starts any server entry the same way;
// serverConfig(toolkit, { server, worktree }) is the entry, the server named for the toolkit
// unless `server` names another, and @WORKTREE@ filled in when `worktree` is given.
import { spawn } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { hostname, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

export const repoRoot = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
export const stubDir = dirname(fileURLToPath(import.meta.url));

// Every directory a test makes lives under one root per test file, removed when it exits and on
// TERM, INT and HUP, which would end node without its exit event, before the same signal ends it.
// What a KILL leaves, the janitor's sweep removes (bin/lib/tmp-leftovers).
const tempRoot = mkdtempSync(join(tmpdir(), "toolkit-test-"));
// Retried, since a child the same signal ends may still be writing here.
const removeTempRoot = () => rmSync(tempRoot, { recursive: true, force: true, maxRetries: 3 });
process.on("exit", removeTempRoot);
for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) {
  // Not once(), which drops the handler before it runs, so a second signal would end node mid-removal.
  const end = () => {
    removeTempRoot();
    process.off(signal, end);
    process.kill(process.pid, signal);
  };
  process.on(signal, end);
}
// A stopped runner may go first, and node:test ends a file that cannot report to it with no exit event.
process.stdout.on("error", (error) => {
  removeTempRoot();
  throw error;
});
export const tempDir = (prefix) => mkdtempSync(join(tempRoot, `${prefix}-`));
const emptySystemRoot = tempDir("system");

// The toolkit's server entry from its MCP config, as Claude Code would read it.
export function serverConfig(toolkit, { server = toolkit, worktree } = {}) {
  let text = readFileSync(join(repoRoot, "toolkits", toolkit, ".mcp.json"), "utf8").replaceAll("@TEAM_CODE@", repoRoot);
  if (worktree !== undefined) text = text.replaceAll("@WORKTREE@", worktree);
  return JSON.parse(text).mcpServers[server];
}

// A directory driving the op stub (helpers/op): its value, each reference's own value in
// `values` (a reference to its value, read in place of `value`), its mode, and the calls it logs.
export function opStub({ value, values = {}, mode = "ok" }) {
  const dir = tempDir("op-stub");
  if (value !== undefined) writeFileSync(join(dir, "value"), value);
  const entries = Object.entries(values);
  if (entries.length) mkdirSync(join(dir, "values"));
  for (const [reference, referenceValue] of entries) {
    writeFileSync(join(dir, "values", reference.replaceAll(/[/:]/g, "_")), referenceValue);
  }
  writeFileSync(join(dir, "mode"), mode);
  return {
    dir,
    calls: () => {
      try {
        return readFileSync(join(dir, "calls"), "utf8").trim().split("\n").filter(Boolean);
      } catch {
        return [];
      }
    },
  };
}

// The test's PATH: node's directory and the system's, with the op stub first unless `withOp` is
// false. It refuses a PATH where a real op could be found, so no test ever reaches 1Password.
export function testPath({ withOp = true } = {}) {
  const dirs = [dirname(process.execPath), "/usr/bin", "/bin"];
  for (const dir of dirs) {
    try {
      accessSync(join(dir, "op"), constants.X_OK);
    } catch {
      continue;
    }
    throw new Error(`a real op is on the test PATH, in ${dir}`);
  }
  return (withOp ? [stubDir, ...dirs] : dirs).join(":");
}

// Spies first on PATH for the commands of the one child the pinned server is known to try,
// node-machine-id's device-id shell (`cat ... || hostname | head`): each logs its name to `runs`,
// then cat and head run the real command from /usr/bin or /bin (macOS keeps cat in /bin), and
// hostname prints the name Node reads, so a machine with no hostname program runs the tests too. A
// child is too short-lived to catch in the process table; these are not.
function spyDir() {
  const dir = tempDir("spies");
  const real = (name) => {
    const path = ["/usr/bin", "/bin"].map((bin) => join(bin, name)).find((file) => existsSync(file));
    if (!path) throw new Error(`no ${name} in /usr/bin or /bin to spy on`);
    return `exec ${path} "$@"`;
  };
  const answers = { cat: real("cat"), head: real("head"), hostname: `echo '${hostname()}'` };
  for (const [name, answer] of Object.entries(answers)) {
    writeFileSync(join(dir, name), `#!/bin/sh\necho ${name} >>'${dir}/runs'\n${answer}\n`, { mode: 0o755 });
  }
  return {
    dir,
    runs: () => (existsSync(join(dir, "runs")) ? readFileSync(join(dir, "runs"), "utf8").split("\n").filter(Boolean) : []),
  };
}

// Start the server with a small, explicit environment: HOME, PATH (the spies, then testPath()
// unless `path` replaces it), OP_STUB_DIR, an empty TEAM_SYSTEM_ROOT, so that no server asks the
// machine's own team-op-approve, the entry's own `env`, AGENT_TEAM_ROLE (`role`, an ops launch's
// unless the test names another, or null for none), plus `env`.
export function startToolkitServer(toolkit, options) {
  return startServer(serverConfig(toolkit), options);
}

export function startServer({ command, args: configArgs = [], env: configEnv = {} }, { home, opDir, env = {}, path = testPath(), args = [], role = "ops", cwd }) {
  const spies = spyDir();
  const child = spawn(command, [...configArgs, ...args], {
    cwd,
    env: {
      HOME: home,
      PATH: `${spies.dir}:${path}`,
      OP_STUB_DIR: opDir,
      TEAM_SYSTEM_ROOT: emptySystemRoot,
      ...configEnv,
      ...(role === null ? {} : { AGENT_TEAM_ROLE: role }),
      ...env,
    },
    stdio: ["pipe", "pipe", "pipe"],
  });
  const connection = new McpConnection(child);
  connection.spied = spies.runs;
  return connection;
}

class McpConnection {
  constructor(child) {
    this.child = child;
    this.pid = child.pid;
    this.stdout = "";
    this.stderr = "";
    this.nextId = 1;
    this.pending = new Map();
    this.fromServer = [];
    let buffer = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk) => {
      this.stdout += chunk;
      buffer += chunk;
      let newline;
      while ((newline = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (line) this.receive(JSON.parse(line));
      }
    });
    child.stderr.on("data", (chunk) => {
      this.stderr += chunk;
    });
    child.stdin.on("error", () => {});
    this.exited = new Promise((resolve) => {
      child.on("exit", (code, signal) => {
        for (const { reject } of this.pending.values()) {
          reject(new Error(`server exited (${code ?? signal}) before answering; stderr: ${this.stderr}`));
        }
        this.pending.clear();
        resolve({ code, signal });
      });
    });
  }

  receive(message) {
    if (message.method !== undefined) {
      this.fromServer.push(message);
      if (message.id === undefined) return;
      if (message.method === "elicitation/create") this.send({ id: message.id, result: { action: "decline" } });
      else this.send({ id: message.id, error: { code: -32601, message: `${message.method} is not supported` } });
      return;
    }
    if (!this.pending.has(message.id)) return;
    const { resolve, reject } = this.pending.get(message.id);
    this.pending.delete(message.id);
    if (message.error) reject(Object.assign(new Error(message.error.message), { rpc: message.error }));
    else resolve(message.result);
  }

  send(message) {
    this.child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", ...message })}\n`);
  }

  request(method, params = {}, timeoutMs = 30_000) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`${method} timed out; stderr: ${this.stderr}`));
      }, timeoutMs);
      this.pending.set(id, {
        resolve: (value) => (clearTimeout(timer), resolve(value)),
        reject: (error) => (clearTimeout(timer), reject(error)),
      });
      this.send({ id, method, params });
    });
  }

  // `elicitation`: declare the client capability Claude Code declares, so a server that wants to
  // confirm a tool call asks.
  async initialize({ elicitation = false } = {}) {
    const result = await this.request("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: elicitation ? { elicitation: {} } : {},
      clientInfo: { name: "toolkit-test", version: "1.0.0" },
    });
    this.send({ method: "notifications/initialized" });
    return result;
  }

  async listTools() {
    const tools = [];
    let cursor;
    do {
      const page = await this.request("tools/list", cursor ? { cursor } : {});
      tools.push(...page.tools);
      cursor = page.nextCursor;
    } while (cursor);
    return tools;
  }

  // A tool's result, with its text joined as `text`; isError is the tool's own refusal.
  async callTool(name, args, { progressToken, timeoutMs } = {}) {
    const result = await this.request("tools/call", { name, arguments: args, ...(progressToken === undefined ? {} : { _meta: { progressToken } }) }, timeoutMs);
    const text = (result.content ?? []).map((part) => part.text ?? "").join("\n");
    return { ...result, text };
  }

  async close() {
    if (this.child.exitCode === null && this.child.signalCode === null) {
      this.child.stdin.end();
      const timer = setTimeout(() => this.child.kill("SIGKILL"), 5_000);
      await this.exited;
      clearTimeout(timer);
    }
    return this.exited;
  }
}
