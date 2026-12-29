#!/usr/bin/env node
// A stand-in for rust-analyzer, which rust-lsp.test.mjs puts on PATH under that name: a language
// server over stdio that loads no workspace, says when it "has loaded" as the real one does
// (experimental/serverStatus, only to a client that asks for it), and answers a lookup made before
// that at once, with `loaded` false. It does not end when its stdin closes, so a test that sees it
// gone saw it ended.
// It writes a JSON line to $STAND_IN_LOG for its start ({ pid, start: true }), each request or
// notification it gets ({ pid, method, params }) and a SIGTERM ({ pid, signal: "SIGTERM" }).
//
//   textDocument/hover            { pid, loaded, text }: `text` is what it holds for the document,
//                                 null for one not open
//   textDocument/documentSymbol   the same
//   test/slow                     the same, after params.ms
//   test/crash                    no answer: it exits with code 3
//   test/reload                   the same as hover, once it has loaded again
//   test/ask                      what the client answered to a workspace/configuration request
//
// Environment:
//   STAND_IN_LOG        the log's path
//   STAND_IN_LOAD_MS    how long it loads after `initialized`; 0 when unset
//   STAND_IN_HEALTH     a file's path: while the file is there, a load ends with the health it holds
//                       ("warning" or "error"), and a first load that ends in "error" loads nothing
//   STAND_IN_STUBBORN   set, it does not end on SIGTERM
//   STAND_IN_BROKEN     set, it exits with code 4 when asked to initialize
import { appendFileSync, existsSync, readFileSync } from "node:fs";

const log = (line) => appendFileSync(process.env.STAND_IN_LOG, `${JSON.stringify({ pid: process.pid, ...line })}\n`);
const documents = new Map();
let loaded = false;
let reportsStatus = false;
let asked; // The id of the test/ask that waits for the client's answer.

function send(message) {
  const body = JSON.stringify({ jsonrpc: "2.0", ...message });
  process.stdout.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
}

function status(quiescent, health = "ok") {
  const message = health === "error" ? "Failed to load workspaces." : null;
  if (reportsStatus) send({ method: "experimental/serverStatus", params: { health, quiescent, message } });
}

function load(done = () => {}) {
  status(false);
  setTimeout(() => {
    const file = process.env.STAND_IN_HEALTH;
    const health = file && existsSync(file) ? readFileSync(file, "utf8") : "ok";
    loaded ||= health !== "error";
    status(true, health);
    done();
  }, Number(process.env.STAND_IN_LOAD_MS ?? 0));
}

const view = (params) => ({ pid: process.pid, loaded, text: documents.get(params.textDocument?.uri) ?? null });

const handlers = {
  initialize({ id, params }) {
    if (process.env.STAND_IN_BROKEN) process.exit(4);
    reportsStatus = params.capabilities.experimental?.serverStatusNotification === true;
    send({ id, result: { capabilities: { hoverProvider: true, textDocumentSync: { openClose: true, change: 2 } } } });
  },
  initialized: () => load(),
  "textDocument/didOpen": ({ params }) => documents.set(params.textDocument.uri, params.textDocument.text),
  "textDocument/didChange": ({ params }) => documents.set(params.textDocument.uri, params.contentChanges.at(-1).text),
  "textDocument/didClose": ({ params }) => documents.delete(params.textDocument.uri),
  "textDocument/hover": ({ id, params }) => send({ id, result: view(params) }),
  "textDocument/documentSymbol": ({ id, params }) => send({ id, result: view(params) }),
  "test/slow": ({ id, params }) => setTimeout(() => send({ id, result: view(params) }), params.ms),
  "test/reload": ({ id, params }) => load(() => send({ id, result: view(params) })),
  "test/crash": () => process.exit(3),
  "test/ask"({ id }) {
    asked = id;
    send({ id: 0, method: "workspace/configuration", params: { items: [{ section: "a" }, { section: "b" }] } });
  },
};

process.on("SIGTERM", () => {
  log({ signal: "SIGTERM" });
  if (!process.env.STAND_IN_STUBBORN) process.exit(143);
});

let buffer = Buffer.alloc(0);
process.stdin.on("data", (chunk) => {
  buffer = Buffer.concat([buffer, chunk]);
  for (;;) {
    const end = buffer.indexOf("\r\n\r\n");
    if (end < 0) return;
    const length = Number(buffer.toString("ascii", 0, end).match(/Content-Length: (\d+)/i)[1]);
    if (buffer.length < end + 4 + length) return;
    const message = JSON.parse(buffer.toString("utf8", end + 4, end + 4 + length));
    buffer = buffer.subarray(end + 4 + length);
    if (message.method === undefined) {
      send({ id: asked, result: message.result });
      continue;
    }
    log({ method: message.method, params: message.params });
    handlers[message.method]?.(message);
  }
});

log({ start: true });
setInterval(() => {}, 60_000);
