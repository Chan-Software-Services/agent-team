// A toolkit's server on a headless host, as Claude Code starts it: it gets what it reads through
// bin/lib/op-ask from bin/team-op-approve, run here with the op stub on a pseudo-terminal
// (helpers/terminal.py), as in Daniel's own account. The place is under a temporary
// TEAM_SYSTEM_ROOT, and the server's PATH holds no op, so a value it starts on came over the socket.
// Where there is no place the servers run op themselves, which the other toolkit tests cover.
// The approver refuses to start off Linux, so what runs it is Linux's.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { describe, test } from "node:test";
import { opStub, repoRoot, startToolkitServer, tempDir, testPath } from "./helpers/mcp.mjs";
import { children, owned, startingEnvironment } from "./helpers/process.mjs";
import { assertNoLeak } from "./helpers/toolkit.mjs";

const reference = "op://agent-team/conventioner-prod-read/uri";
const linuxOnly = { skip: process.platform !== "linux" && "team-op-approve runs on Linux alone" };
const marker = `pwmarker${randomBytes(8).toString("hex")}`;
// A connection string the launcher accepts; the server connects only at a tool call.
const value = `mongodb://reader:${marker}@127.0.0.1:1/`;

// A system root holding the place, as systemd makes it on a headless host.
function host() {
  const root = tempDir("system");
  const place = join(root, "run", "agent-team-op");
  mkdirSync(place, { recursive: true, mode: 0o750 });
  return { root, socket: join(place, "approve.sock") };
}

const listening = (root) => {
  try {
    execFileSync(join(repoRoot, "bin/lib/op-ask"), ["--listening"], { env: { PATH: testPath(), TEAM_SYSTEM_ROOT: root }, stdio: "ignore" });
    return true;
  } catch {
    return false;
  }
};

// team-op-approve listening in `root`, typing each [expect, send] of `steps` once its terminal
// shows `expect`. `ended` resolves with what the terminal showed once it has ended; a test that
// does not end it leaves that to the test's own end.
async function approver(t, root, { steps = [], mode, env = {} } = {}) {
  const op = opStub({ value, mode });
  const typed = steps.flatMap(([expect, send]) => ["--expect", expect, "--send", send]);
  const approve = ["env", "-u", "AGENT_TEAM_ROLE", "-u", "TMUX", join(repoRoot, "bin/team-op-approve")];
  const child = owned(t, spawn("python3", ["-I", join(repoRoot, "tests/helpers/terminal.py"), ...typed, "--", ...approve], {
    env: { HOME: tempDir("daniel"), PATH: testPath(), OP_STUB_DIR: op.dir, TEAM_SYSTEM_ROOT: root, ...env },
    stdio: ["ignore", "pipe", "inherit"],
  }));
  let shown = "";
  child.stdout.on("data", (data) => (shown += data));
  const ended = new Promise((resolve) => child.on("close", () => resolve(shown)));
  for (let tries = 0; !listening(root); tries += 1) {
    assert.ok(tries < 200, "team-op-approve did not start");
    await delay(50);
  }
  return { op, ended };
}

function start(t, root) {
  const home = tempDir("home");
  const serverOp = opStub({ value: "not-this-one" });
  const server = startToolkitServer("prod-read", { home, opDir: serverOp.dir, path: testPath({ withOp: false }), env: { TEAM_SYSTEM_ROOT: root } });
  t.after(() => server.close());
  return { home, server };
}

// The server's one line as it exits 1 before it serves.
async function refused(t, root) {
  const { home, server } = start(t, root);
  await assert.rejects(server.initialize(), /server exited \(1\)/);
  assert.equal((await server.exited).code, 1);
  assert.equal(server.stdout, "");
  assertNoLeak(server, { marker, home });
  const lines = server.stderr.split("\n").filter(Boolean);
  assert.equal(lines.length, 1, server.stderr);
  return lines[0];
}

const filesHolding = (dir, text) =>
  readdirSync(dir, { recursive: true }).filter((name) => statSync(join(dir, name)).isFile() && readFileSync(join(dir, name), "utf8").includes(text));

describe("with team-op-approve listening", linuxOnly, () => {
  test("a yes starts the server on the value, which is shown and stored nowhere", async (t) => {
    const { root, socket } = host();
    const { op, ended } = await approver(t, root, { steps: [["Type yes", "yes\n"], ["Answer sent", "\x03"]] });
    const { home, server } = start(t, root);

    await server.initialize();

    assert.ok((await server.listTools()).some(({ name }) => name === "find"));
    const environment = startingEnvironment(server.pid);
    assert.ok(environment.includes(`TEAM_SYSTEM_ROOT=${root}`), "the starting environment was not read");
    assert.ok(!environment.includes(marker), "the value is in the starting environment");
    assert.deepEqual(children(server.pid), []);
    assertNoLeak(server, { marker, home });
    const shown = await ended;
    assert.ok(shown.includes(reference), shown);
    assert.ok(!shown.includes(marker), "the value is on the approver's terminal");
    assert.deepEqual(filesHolding(home, marker), []);
    assert.deepEqual(filesHolding(root, marker), []);
    assert.ok(!existsSync(socket));
    assert.deepEqual(op.calls().map((line) => line.split(" ")[0]), ["whoami", "read", "signout"]);
  });

  test("two servers that ask at once are asked one after the other, and both start", async (t) => {
    const { root } = host();
    const steps = [["Type yes", "yes\n"], ["Type yes", "yes\n"], ["Answer sent", "\x03"]];
    const { op, ended } = await approver(t, root, { steps });
    const servers = [start(t, root).server, start(t, root).server];

    await Promise.all(servers.map((server) => server.initialize()));

    const shown = await ended;
    const asked = shown.match(/A request\.|Answer sent to prod-read\./g);
    assert.deepEqual(asked, ["A request.", "Answer sent to prod-read.", "A request.", "Answer sent to prod-read."], shown);
    assert.deepEqual(op.calls().map((line) => line.split(" ")[0]), ["whoami", "read", "read", "signout"]);
  });

  for (const [what, typed] of [["a no", "no\n"], ["another word", "y\n"]]) {
    test(`${what} ends the server with one line, and reads nothing`, async (t) => {
      const { root } = host();
      const { op } = await approver(t, root, { steps: [["Type yes", typed]] });

      assert.equal(await refused(t, root), "prod-read: team-op-approve refused: Daniel did not type yes");
      assert.deepEqual(op.calls().map((line) => line.split(" ")[0]), ["whoami"]);
    });
  }

  test("no answer within the time limit ends the server with one line", async (t) => {
    const { root } = host();
    await approver(t, root, { env: { TEAM_OP_APPROVE_ANSWER_SECONDS: "1" } });

    assert.equal(await refused(t, root), "prod-read: team-op-approve refused: no yes within 1 s of the request");
  });

  test("an op read that fails ends the server with its reason", async (t) => {
    const { root } = host();
    await approver(t, root, { steps: [["Type yes", "yes\n"]], mode: "fail" });

    const line = await refused(t, root);

    assert.ok(line.startsWith(`prod-read: op read failed for ${reference}: `), line);
    assert.match(line, /authorization prompt dismissed/);
  });
});

test("a listener that goes away before it answers ends the server with one line", async (t) => {
  const { root, socket } = host();
  const listener = createServer((connection) => connection.once("data", () => connection.end()));
  await new Promise((resolve) => listener.listen(socket, resolve));
  t.after(() => listener.close());

  assert.equal(await refused(t, root), "prod-read: team-op-approve went away before it answered");
});

test("a socket nothing answers ends the server, saying what Daniel runs", linuxOnly, async (t) => {
  const { root, socket } = host();
  execFileSync("python3", ["-I", "-c", "import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])", socket]);

  const line = await refused(t, root);

  assert.ok(line.startsWith(`prod-read: nothing answers at ${socket} (`), line);
  assert.match(line, /Daniel runs, in their own account .*eval \$\(op signin\) .*\.local\/bin\/team-op-approve$/);
});
