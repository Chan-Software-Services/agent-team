#!/usr/bin/env node
// The rust toolkit's language server as Claude Code sees it: it runs rust-analyzer as its own child,
// passes LSP messages between the two, ends the child once it has been idle for ten minutes, and
// starts it again for the next lookup. rust-analyzer loads the whole workspace to answer a few
// lookups and then keeps that memory for the session's life, which a waiting launch needs.
//
// Usage: rust-lsp.mjs
// Claude Code starts it from the toolkit's plugin.json and speaks LSP to it over stdio.
// rust-analyzer is found on PATH and gets this process's environment and stderr.
//
// Idle is ten minutes with no lookup asked or being answered, once the workspace has loaded; a
// server that is loading is never idle. A document opened or changed is no lookup.
// After an idle end the next lookup starts rust-analyzer again, told what the session told the
// first: its initialize request and the documents it has open now, as they are now.
// A lookup made before the workspace has loaded waits for that, since rust-analyzer would answer it
// at once and wrongly, with nothing found; a file's symbols need no workspace and do not wait.
// A lookup that cannot be answered gets an error of one plain line, saying to make it again: when
// the load outlasts the wait of 170 s (below the manifest's requestTimeout), and when rust-analyzer
// ends by itself, after which the next lookup starts it again. When rust-analyzer ends before it
// has answered the session's own initialize request, so does this, with exit code 1.
// It ends when Claude Code sends `exit`, closes its stdin or sends it SIGTERM, SIGINT or SIGHUP,
// and rust-analyzer with it: by SIGTERM, then SIGKILL when that has not ended it in 5 s.
// It signals its own child and nothing else. The child's proc macro servers end with the child.
// It tells Claude Code that documents are synced whole, never by ranges, so the text it keeps for
// the next start is the last one sent.
// It works the same on Linux and macOS.
//
// Environment, all in milliseconds and the tests' seams, never set by settings:
//   RUST_LSP_IDLE_MS   the idle time, in place of ten minutes
//   RUST_LSP_WAIT_MS   how long a lookup waits for the load, in place of 170 s
//   RUST_LSP_GRACE_MS  the time from SIGTERM to SIGKILL, in place of 5 s
import { spawn } from "node:child_process";

const idleMs = Number(process.env.RUST_LSP_IDLE_MS ?? 600_000);
const waitMs = Number(process.env.RUST_LSP_WAIT_MS ?? 170_000);
const graceMs = Number(process.env.RUST_LSP_GRACE_MS ?? 5000);

const needsNoWorkspace = new Set(["textDocument/documentSymbol"]);
const initializeId = "rust-lsp-initialize";
// LSP's error codes.
const requestCancelled = -32800;
const requestFailed = -32803;

const documents = new Map(); // Each open document's uri to its { uri, languageId, version, text }.
const held = new Map(); // A lookup's id to its { message, timer }, until rust-analyzer can answer it.
const answering = new Set(); // The ids of the lookups rust-analyzer has.
const asked = new Map(); // The id a request of rust-analyzer's was passed on with, to its own.
const children = new Set(); // Every child that has not exited, an ending one included.
let initialize; // The session's initialize request.
let initializeAnswered = false;
let server; // { child, initialized, loaded, quiescent }, or undefined while none runs.
let idleTimer;
let lastAsked = 0;
let exitCode; // Set once this process is ending.

const write = (stream, message) => {
  const body = JSON.stringify({ jsonrpc: "2.0", ...message });
  stream.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
};
const toSession = (message) => write(process.stdout, message);
const toServer = (message) => write(server.child.stdin, message);
const refuse = (id, code, message) => toSession({ id, error: { code, message } });

// A listener for a stream's data that calls `receive` with each whole message.
function messages(receive) {
  let buffer = Buffer.alloc(0);
  return (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (;;) {
      const end = buffer.indexOf("\r\n\r\n");
      if (end < 0) return;
      const start = end + 4;
      const length = Number(/Content-Length: *(\d+)/i.exec(buffer.toString("latin1", 0, end))[1]);
      if (buffer.length < start + length) return;
      const message = JSON.parse(buffer.toString("utf8", start, start + length));
      buffer = buffer.subarray(start + length);
      receive(message);
    }
  };
}

function start() {
  const child = spawn("rust-analyzer", [], { stdio: ["pipe", "pipe", "inherit"] });
  const started = { child, initialized: false, loaded: false, quiescent: false };
  server = started;
  children.add(child);
  const gone = (reason) => {
    children.delete(child);
    if (server === started) lost(reason);
    if (exitCode !== undefined && children.size === 0) process.exit(exitCode);
  };
  child.on("error", (error) => child.pid === undefined && gone(`did not start (${error.message})`));
  child.on("exit", (code, signal) => gone(`ended (${signal ?? `exit code ${code}`})`));
  child.stdin.on("error", () => {}); // It has ended, which "exit" tells.
  child.stdout.on("data", messages((message) => server === started && fromServer(message)));
  const { capabilities } = initialize.params;
  toServer({ id: initializeId, method: "initialize", params: { ...initialize.params, capabilities: {
    ...capabilities, experimental: { ...capabilities.experimental, serverStatusNotification: true },
  } } });
}

// The running server is no longer there to answer, for `reason`.
function lost(reason) {
  server = undefined;
  clearTimeout(idleTimer);
  asked.clear();
  if (!initializeAnswered) {
    refuse(initialize.id, requestFailed, `rust-analyzer ${reason}`);
    quit(1);
    return;
  }
  for (const id of [...answering, ...held.keys()]) {
    clearTimeout(held.get(id)?.timer);
    refuse(id, requestFailed, `rust-analyzer ${reason} before it answered: make the same lookup again, which starts it again`);
  }
  answering.clear();
  held.clear();
}

function endServer() {
  const { child } = server;
  server = undefined;
  clearTimeout(idleTimer);
  asked.clear();
  child.kill("SIGTERM");
  const timer = setTimeout(() => child.kill("SIGKILL"), graceMs);
  child.once("exit", () => clearTimeout(timer));
}

function quit(code) {
  if (exitCode !== undefined) return;
  exitCode = code;
  if (server) endServer();
  if (children.size === 0) process.exit(code);
}

// Starts the idle time again, or stops it while the server loads or answers.
function rest() {
  clearTimeout(idleTimer);
  if (server?.quiescent && answering.size === 0) idleTimer = setTimeout(endServer, idleMs);
}

// Gives the server each held lookup it can answer now.
function release() {
  for (const [id, { message, timer }] of held) {
    if (!server.loaded && !(server.initialized && needsNoWorkspace.has(message.method))) continue;
    clearTimeout(timer);
    held.delete(id);
    answering.add(id);
    toServer(message);
  }
  rest();
}

function beginSession() {
  server.initialized = true;
  toServer({ method: "initialized", params: {} });
  for (const textDocument of documents.values()) toServer({ method: "textDocument/didOpen", params: { textDocument } });
  release();
}

function fromServer(message) {
  const { id, method, params } = message;
  if (method === "experimental/serverStatus") {
    server.quiescent = params.quiescent;
    server.loaded ||= params.quiescent;
    release();
  } else if (method !== undefined && id !== undefined) {
    const passedAs = `rust-lsp-${++lastAsked}`;
    asked.set(passedAs, id);
    toSession({ ...message, id: passedAs });
  } else if (method !== undefined) {
    toSession(message);
  } else if (id !== initializeId) {
    if (answering.delete(id)) toSession(message);
    rest();
  } else if (initializeAnswered) {
    beginSession();
  } else {
    initializeAnswered = true;
    const sync = message.result?.capabilities?.textDocumentSync;
    if (sync?.change) sync.change = 1; // TextDocumentSyncKind.Full
    toSession({ ...message, id: initialize.id });
  }
}

function fromSession(message) {
  const { id, method, params } = message;
  if (method === undefined) {
    if (asked.has(id)) toServer({ ...message, id: asked.get(id) });
    asked.delete(id);
  } else if (method === "initialize") {
    initialize = message;
    start();
  } else if (method === "initialized") {
    if (server) beginSession();
  } else if (method === "shutdown") {
    toSession({ id, result: null });
  } else if (method === "exit") {
    quit(0);
  } else if (id !== undefined) {
    const timer = setTimeout(() => {
      held.delete(id);
      refuse(id, requestFailed, "rust-analyzer is still loading the workspace: make the same lookup again, which waits for it");
    }, waitMs);
    held.set(id, { message, timer });
    if (!server) start();
    release();
  } else if (method === "$/cancelRequest" && held.has(params.id)) {
    clearTimeout(held.get(params.id).timer);
    held.delete(params.id);
    refuse(params.id, requestCancelled, "cancelled");
  } else {
    keepDocument(method, params);
    // One that is starting gets the documents as they then are, from beginSession.
    if (server?.initialized) toServer(message);
  }
}

function keepDocument(method, params) {
  const uri = params?.textDocument?.uri;
  if (method === "textDocument/didOpen") documents.set(uri, { ...params.textDocument });
  if (method === "textDocument/didClose") documents.delete(uri);
  if (method === "textDocument/didChange" && documents.has(uri)) {
    Object.assign(documents.get(uri), { version: params.textDocument.version, text: params.contentChanges.at(-1).text });
  }
}

for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => quit(0));
process.stdout.on("error", () => quit(0)); // Claude Code has ended.
process.stdin.on("data", messages((message) => exitCode === undefined && fromSession(message)));
process.stdin.on("end", () => quit(0));
