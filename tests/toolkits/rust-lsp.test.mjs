// The rust toolkit's language server, toolkits/rust/scripts/rust-lsp.mjs, started from the
// toolkit's manifest as Claude Code starts it, with a stand-in for rust-analyzer first on PATH
// (fixtures/stand-in-rust-analyzer.mjs) and a short idle time: an idle server ends, one that
// answers or loads does not, the next lookup starts another and is answered once that has loaded,
// with the documents the session has open, a lookup that cannot be answered gets one plain line,
// a server whose first load failed or never ends is ended, the server ends with its session, and no
// process but the wrapper's own child is signalled.
// The real rust-analyzer is not run here.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { delimiter, join } from "node:path";
import { describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { startLanguageServer } from "./helpers/lsp.mjs";
import { repoRoot, tempDir, testPath } from "./helpers/mcp.mjs";
import { owned } from "./helpers/process.mjs";

const standIn = join(repoRoot, "tests", "toolkits", "fixtures", "stand-in-rust-analyzer.mjs");
const uri = "file:///project/lib.rs";
const at = { textDocument: { uri }, position: { line: 0, character: 0 } };

function alive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

async function until(what, holds) {
  for (const deadline = Date.now() + 30_000; Date.now() < deadline; await sleep(20)) {
    if (holds()) return;
  }
  assert.fail(`not in 30 s: ${what}`);
}

// A session's language server on the stand-in; `log()` is what every stand-in of it wrote.
async function session(t, { idleMs = 300, env = {} } = {}) {
  const dir = tempDir("rust-lsp");
  symlinkSync(standIn, join(dir, "rust-analyzer"));
  const logFile = join(dir, "log");
  const environment = {
    PATH: `${dir}${delimiter}${testPath({ withOp: false })}`,
    STAND_IN_LOG: logFile,
    RUST_LSP_IDLE_MS: String(idleMs),
    ...env,
  };
  const log = () => (existsSync(logFile) ? readFileSync(logFile, "utf8").trim().split("\n").map((line) => JSON.parse(line)) : []);
  // Whatever fails, no stand-in of the test outlives it.
  t.after(() => log().filter((line) => line.start && alive(line.pid)).forEach((line) => process.kill(line.pid, "SIGKILL")));
  const server = await startLanguageServer(t, "rust-analyzer", { cwd: dir, env: environment, toolkit: "rust" });
  const starts = () => log().filter((line) => line.start).map((line) => line.pid);
  return { server, log, starts, environment, dir };
}

const open = (server, text) =>
  server.send({ method: "textDocument/didOpen", params: { textDocument: { uri, languageId: "rust", version: 1, text } } });

describe("the rust toolkit's language server", { concurrency: 4 }, () => {
  test("ends rust-analyzer once it is idle, and serves the next lookup from a new one with the open documents", async (t) => {
    const { server, log, starts } = await session(t, { env: { STAND_IN_LOAD_MS: "200" } });
    open(server, "one");
    server.send({ method: "textDocument/didChange", params: { textDocument: { uri, version: 2 }, contentChanges: [{ text: "two" }] } });
    const first = await server.request("textDocument/hover", at);
    assert.equal(first.text, "two");
    await until("the idle server's end", () => !alive(first.pid));
    assert.deepEqual(log().filter((line) => line.signal), [{ pid: first.pid, signal: "SIGTERM" }]);

    // What the session tells it meanwhile starts nothing and is not lost.
    server.send({ method: "textDocument/didChange", params: { textDocument: { uri, version: 3 }, contentChanges: [{ text: "three" }] } });
    server.send({ method: "textDocument/didOpen", params: { textDocument: { uri: `${uri}2`, languageId: "rust", version: 1, text: "closed" } } });
    server.send({ method: "textDocument/didClose", params: { textDocument: { uri: `${uri}2` } } });
    await sleep(300);
    assert.deepEqual(starts(), [first.pid]);

    const second = await server.request("textDocument/hover", at);
    assert.notEqual(second.pid, first.pid);
    assert.deepEqual(second, { pid: second.pid, loaded: true, text: "three" });
    const told = log().filter((line) => line.pid === second.pid && line.method);
    assert.deepEqual(told.map((line) => line.method), ["initialize", "initialized", "textDocument/didOpen", "textDocument/hover"]);
    assert.deepEqual(told[0].params, log().find((line) => line.method === "initialize").params);
    assert.deepEqual(told[2].params.textDocument, { uri, languageId: "rust", version: 3, text: "three" });
    await until("the second server's idle end", () => !alive(second.pid));
  });

  test("holds a lookup until the workspace has loaded, and gives a file's symbols before", async (t) => {
    const { server } = await session(t, { env: { STAND_IN_LOAD_MS: "1500" } });
    const [symbols, hover] = await Promise.all([
      server.request("textDocument/documentSymbol", at),
      server.request("textDocument/hover", at),
    ]);
    assert.equal(symbols.loaded, false);
    assert.equal(hover.loaded, true);
  });

  test("does not end a server that is loading or answering", async (t) => {
    const { server, starts } = await session(t, { idleMs: 200, env: { STAND_IN_LOAD_MS: "3000" } });
    await sleep(900);
    const [pid] = starts();
    assert.ok(alive(pid), "it ended while it loaded");
    const slow = await server.request("test/slow", { ms: 1200 });
    assert.equal(slow.pid, pid);
    assert.deepEqual(starts(), [pid]);
    await until("its end once idle", () => !alive(pid));
  });

  test("says in one line that the workspace is still loading when the load outlasts the wait", async (t) => {
    const { server } = await session(t, { env: { STAND_IN_LOAD_MS: "2500", RUST_LSP_WAIT_MS: "300" } });
    await assert.rejects(server.request("textDocument/hover", at),
      { message: "rust-analyzer is still loading the workspace: make the same lookup again, which waits for it" });
    let answer;
    for (const deadline = Date.now() + 30_000; !answer && Date.now() < deadline;) {
      answer = await server.request("textDocument/hover", at).catch(() => undefined);
    }
    assert.equal(answer?.loaded, true);
  });

  test("says in one line that the workspace did not load, and serves the next lookup once it can", async (t) => {
    const health = join(tempDir("rust-lsp-health"), "health");
    writeFileSync(health, "error");
    const { server, starts } = await session(t, { idleMs: 60_000, env: { STAND_IN_HEALTH: health, STAND_IN_LOAD_MS: "300" } });
    const [symbols, hover] = await Promise.allSettled([
      server.request("textDocument/documentSymbol", at),
      server.request("textDocument/hover", at),
    ]);
    assert.equal(symbols.value?.loaded, false);
    assert.equal(hover.reason?.message, "rust-analyzer could not load the workspace, as when a Cargo.toml does not parse: "
      + "once `cargo metadata` gives no error, make the same lookup again");
    const [failed] = starts();
    await until("the end of the server with no workspace", () => !alive(failed));
    assert.equal((await server.request("textDocument/documentSymbol", at)).loaded, false);

    rmSync(health);
    const mended = await server.request("textDocument/hover", at);
    assert.equal(mended.loaded, true);
    assert.notEqual(mended.pid, failed);
  });

  test("goes on with a server that loaded with a warning, or that a later load failed", async (t) => {
    const health = join(tempDir("rust-lsp-health"), "health");
    writeFileSync(health, "warning");
    const { server, starts } = await session(t, { idleMs: 60_000, env: { STAND_IN_HEALTH: health } });
    const { pid, loaded } = await server.request("textDocument/hover", at);
    assert.equal(loaded, true);
    writeFileSync(health, "error");
    await server.request("test/reload", {});
    assert.deepEqual(await server.request("textDocument/hover", at), { pid, loaded: true, text: null });
    assert.deepEqual(starts(), [pid]);
  });

  test("gives up on a load that never ends, and does not send the session round with the same words", async (t) => {
    const { server, starts } = await session(t, { idleMs: 60_000, env: {
      STAND_IN_LOAD_MS: "600000", RUST_LSP_WAIT_MS: "300", RUST_LSP_LOAD_MS: "3000",
    } });
    const hover = () => server.request("textDocument/hover", at);
    const [stuck] = starts();
    const first = "rust-analyzer is still loading the workspace: make the same lookup again, which waits for it";
    const again = "rust-analyzer has still not loaded the workspace: search the files' text instead, since the same lookup may only wait again";
    assert.deepEqual((await Promise.allSettled([hover(), hover()])).map(({ reason }) => reason?.message), [first, first]);
    await assert.rejects(hover(), { message: again });
    await until("the end of the server that does not load", () => !alive(stuck));
    await assert.rejects(hover(), { message: again });
    await until("the second server's start", () => starts().length === 2);
  });

  test("says in one line that the server ended before its answer, and serves the next lookup", async (t) => {
    const { server, starts } = await session(t, { idleMs: 60_000 });
    const { pid } = await server.request("textDocument/hover", at);
    await assert.rejects(server.request("test/crash", {}),
      { message: "rust-analyzer ended (exit code 3) before it answered: make the same lookup again, which starts it again" });
    const next = await server.request("textDocument/hover", at);
    assert.notEqual(next.pid, pid);
    assert.deepEqual(starts(), [pid, next.pid]);
  });

  test("fails as the server does when it cannot start", async (t) => {
    await assert.rejects(session(t, { env: { STAND_IN_BROKEN: "1" } }), /rust-analyzer ended \(exit code 4\)/);
  });

  test("passes the server's own requests to the session, and the answers back, after a restart too", async (t) => {
    const { server } = await session(t);
    const { pid } = await server.request("textDocument/hover", at);
    assert.deepEqual(await server.request("test/ask", {}), [null, null]);
    await until("the idle server's end", () => !alive(pid));
    assert.deepEqual(await server.request("test/ask", {}), [null, null]);
  });

  test("cancels a lookup it still holds", async (t) => {
    const { server, log } = await session(t, { env: { STAND_IN_LOAD_MS: "800" } });
    const held = server.request("textDocument/hover", at);
    server.send({ method: "$/cancelRequest", params: { id: server.nextId - 1 } });
    await assert.rejects(held, { message: "cancelled" });
    assert.equal((await server.request("test/slow", { ms: 0 })).loaded, true);
    assert.deepEqual(log().filter((line) => line.method === "textDocument/hover"), []);
  });

  for (const [how, end] of [
    ["closes its input", (server) => server.child.stdin.end()],
    ["sends exit", (server) => server.request("shutdown").then(() => server.send({ method: "exit" }))],
    ["ends it by SIGTERM", (server) => server.child.kill("SIGTERM")],
  ]) {
    test(`ends the server with its session, when that ${how}`, async (t) => {
      const { server } = await session(t, { idleMs: 60_000 });
      const { pid } = await server.request("textDocument/hover", at);
      await end(server);
      await until("the server's end", () => !alive(pid));
      await until("the wrapper's end", () => server.child.exitCode !== null || server.child.signalCode !== null);
    });
  }

  test("kills a server that does not end on SIGTERM", async (t) => {
    const { server, log } = await session(t, { env: { STAND_IN_STUBBORN: "1", RUST_LSP_GRACE_MS: "300" } });
    const { pid } = await server.request("textDocument/hover", at);
    await until("the server's end", () => !alive(pid));
    assert.deepEqual(log().filter((line) => line.signal), [{ pid, signal: "SIGTERM" }]);
  });

  // The bystander is another session's: the same program under the same name, in the wrapper's own
  // process group.
  test("signals its own server alone, never another session's", async (t) => {
    const { server, environment, dir } = await session(t);
    const bystanderLog = join(dir, "bystander");
    const bystander = owned(t, spawn(join(dir, "rust-analyzer"), { env: { ...environment, STAND_IN_LOG: bystanderLog }, stdio: "pipe" }));
    await until("the bystander's start", () => existsSync(bystanderLog));
    const { pid } = await server.request("textDocument/hover", at);
    await until("the idle server's end", () => !alive(pid));
    const next = await server.request("textDocument/hover", at);
    server.child.kill("SIGTERM");
    await until("the second server's end", () => !alive(next.pid));
    await until("the wrapper's end", () => server.child.exitCode !== null || server.child.signalCode !== null);
    assert.ok(alive(bystander.pid));
    assert.doesNotMatch(readFileSync(bystanderLog, "utf8"), /signal/);
  });
});
