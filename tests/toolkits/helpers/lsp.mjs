// A toolkit's language server, started as Claude Code starts it from the toolkit's plugin.json (its
// command, arguments, env and initializationOptions, ${CLAUDE_PLUGIN_ROOT} being the toolkit), on
// one project directory, spoken to over stdio by a minimal LSP client that answers the server's
// own requests. It ends with the test `t` (owned, process.mjs).
//
//   const server = await startLanguageServer(t, "typescript", { cwd, env, toolkit });
//                                  initialized; `cwd` is the project, `env` adds to HOME (a
//                                  directory of its own) and PATH (testPath() without the op stub),
//                                  `toolkit` is a directory of toolkits/, lsp when left out
//   await server.request(method, params)        the answer's result; an error answer rejects
//   server.send({ method, params })             a notification, sent and not waited for
//   await server.open(file, { until })          didOpen, then the first diagnostics pushed for the
//                                               file that `until` accepts, any when left out
//   await server.definition(file, position)     [{ file, line }], files relative to `cwd`
//   await server.symbols(file)                  every symbol's name, nested ones after their parent
//   await server.notification(method, accept)   the first notification of that method `accept` takes,
//                                               one already received included
//   server.child, server.pid                    the process the manifest's command started: the
//                                               lsp toolkit's server itself, since lsp-server
//                                               execs it, and the rust toolkit's rust-lsp.mjs
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { extname, join, relative } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { repoRoot, tempDir, testPath } from "./mcp.mjs";
import { owned } from "./process.mjs";

const timeoutMs = 60_000;

export async function startLanguageServer(t, name, { cwd, env = {}, toolkit: directory = "lsp" }) {
  const toolkit = join(repoRoot, "toolkits", directory);
  const manifest = JSON.parse(readFileSync(join(toolkit, ".claude-plugin", "plugin.json"), "utf8"));
  const config = manifest.lspServers[name];
  const child = owned(t, spawn(config.command.replaceAll("${CLAUDE_PLUGIN_ROOT}", toolkit), config.args ?? [], {
    cwd,
    env: { HOME: tempDir("home"), PATH: testPath({ withOp: false }), ...config.env, ...env },
    stdio: ["pipe", "pipe", "pipe"],
  }));
  const client = new LspClient(child, cwd, config);
  await client.initialize();
  return client;
}

class LspClient {
  constructor(child, root, config) {
    this.pid = child.pid;
    this.child = child;
    this.root = root;
    this.config = config;
    this.stderr = "";
    this.nextId = 1;
    this.pending = new Map(); // A request's id to its { resolve, reject }.
    this.received = []; // Every notification, in order.
    this.waiting = new Set(); // Called with each notification as it comes.
    let buffer = Buffer.alloc(0);
    child.stdout.on("data", (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      for (;;) {
        const end = buffer.indexOf("\r\n\r\n");
        if (end < 0) return;
        const start = end + 4;
        const length = Number(buffer.toString("ascii", 0, end).match(/Content-Length: (\d+)/i)[1]);
        if (buffer.length < start + length) return;
        const message = JSON.parse(buffer.toString("utf8", start, start + length));
        buffer = buffer.subarray(start + length);
        this.receive(message);
      }
    });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk) => (this.stderr += chunk));
    child.stdin.on("error", () => {});
    child.on("error", (error) => this.fail(error));
    child.on("exit", (code, signal) => this.fail(new Error(`the server exited (${code ?? signal}); stderr: ${this.stderr}`)));
  }

  fail(error) {
    this.ended = error;
    for (const { reject } of this.pending.values()) reject(error);
    this.pending.clear();
  }

  receive(message) {
    if (message.method === undefined) {
      const request = this.pending.get(message.id);
      this.pending.delete(message.id);
      if (message.error) request?.reject(new Error(message.error.message));
      else request?.resolve(message.result);
    } else if (message.id === undefined) {
      this.received.push(message);
      for (const wake of this.waiting) wake(message);
    } else {
      // A setting asked for has no value here; any other request is only acknowledged.
      const result = message.method === "workspace/configuration" ? message.params.items.map(() => null) : null;
      this.send({ id: message.id, result });
    }
  }

  send(message) {
    const body = JSON.stringify({ jsonrpc: "2.0", ...message });
    this.child.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
  }

  // Resolves by `start(resolve)`, or fails with the server's own end, or naming `what` when the
  // time is up.
  wait(what, start) {
    if (this.ended) return Promise.reject(this.ended);
    const key = Symbol(what);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`no ${what} in ${timeoutMs / 1000} s; stderr: ${this.stderr}`)), timeoutMs);
      const settle = (done) => (value) => {
        clearTimeout(timer);
        this.pending.delete(key);
        done(value);
      };
      this.pending.set(key, { resolve: settle(resolve), reject: settle(reject) });
      start(settle(resolve), settle(reject));
    });
  }

  request(method, params) {
    return this.wait(`answer to ${method}`, (resolve, reject) => {
      const id = this.nextId++;
      this.pending.set(id, { resolve, reject });
      this.send({ id, method, params });
    });
  }

  async notification(method, accept = () => true) {
    const wanted = (message) => message.method === method && accept(message.params);
    const past = this.received.find(wanted);
    if (past) return past.params;
    let wake;
    try {
      return await this.wait(method, (resolve) => {
        wake = (message) => wanted(message) && resolve(message.params);
        this.waiting.add(wake);
      });
    } finally {
      this.waiting.delete(wake);
    }
  }

  uri(file) {
    return pathToFileURL(join(this.root, file)).href;
  }

  async initialize() {
    const uri = pathToFileURL(this.root).href;
    await this.request("initialize", {
      processId: process.pid,
      rootPath: this.root,
      rootUri: uri,
      workspaceFolders: [{ uri, name: "project" }],
      initializationOptions: this.config.initializationOptions ?? {},
      capabilities: {
        workspace: { configuration: false, workspaceFolders: false },
        textDocument: {
          synchronization: { dynamicRegistration: false, didSave: true },
          publishDiagnostics: { relatedInformation: true },
          definition: { dynamicRegistration: false, linkSupport: true },
          documentSymbol: { dynamicRegistration: false, hierarchicalDocumentSymbolSupport: true },
        },
      },
    });
    this.send({ method: "initialized", params: {} });
  }

  async open(file, { until = () => true } = {}) {
    this.send({ method: "textDocument/didOpen", params: { textDocument: {
      uri: this.uri(file),
      languageId: this.config.extensionToLanguage[extname(file)],
      version: 1,
      text: readFileSync(join(this.root, file), "utf8"),
    } } });
    const { diagnostics } = await this.notification("textDocument/publishDiagnostics",
      (params) => params.uri === this.uri(file) && until(params.diagnostics));
    return diagnostics;
  }

  async definition(file, position) {
    const result = await this.request("textDocument/definition", { textDocument: { uri: this.uri(file) }, position });
    return [result ?? []].flat().map((found) => ({
      file: relative(this.root, fileURLToPath(found.targetUri ?? found.uri)),
      line: (found.targetSelectionRange ?? found.range).start.line,
    }));
  }

  async symbols(file) {
    const names = (symbols) => symbols.flatMap((symbol) => [symbol.name, ...names(symbol.children ?? [])]);
    return names(await this.request("textDocument/documentSymbol", { textDocument: { uri: this.uri(file) } }) ?? []);
  }
}
