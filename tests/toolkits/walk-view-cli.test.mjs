// `walk-view try`, `stop`, `status` and `check` as Daniel and the coordinator run them, on a
// headless host whose user manager and Tailscale are stubs (helpers/walk-view-host.mjs): the stub
// systemd-run runs `walk-view serve` for real, with its own headless Chrome.
import assert from "node:assert/strict";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { serveFixture } from "./helpers/chrome.mjs";
import { tempDir } from "./helpers/mcp.mjs";
import { fakeHost } from "./helpers/walk-view-host.mjs";
import { connect, startView, until, watch } from "./helpers/walk-view.mjs";

const dayOf = (date) => [date.getFullYear(), date.getMonth() + 1, date.getDate()].map((part) => String(part).padStart(2, "0")).join("-");
const today = () => dayOf(new Date());

const tailnetLink = /^open on any of your devices: http:\/\/team-host\.example\.ts\.net\/#([\w-]{22})$/m;
const sshLine = /^or from the MacBook: ssh -N -L (\d+):127\.0\.0\.1:\1 <your name for this host>, then http:\/\/localhost:\1\/#([\w-]{22})$/m;

// The view a started try says it serves, for the helpers' WebSocket.
function viewOf(stdout) {
  const [, port, key] = sshLine.exec(stdout) ?? assert.fail(`no SSH line in: ${stdout}`);
  return { url: `http://127.0.0.1:${port}/`, port: Number(port), key };
}

const status = async (host) => {
  const run = await host.run(["status", "--json"]);
  assert.equal(run.status, 0, run.stderr);
  return JSON.parse(run.stdout);
};

// A program on a port that is neither the view nor a browser.
async function listen(t) {
  const server = createServer((request, response) => response.writeHead(404).end());
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => new Promise((resolve) => (server.close(resolve), server.closeAllConnections())));
  return server.address().port;
}

function chromeScript(body) {
  const path = join(tempDir("walk-view-chrome"), "chrome");
  writeFileSync(path, `#!/bin/sh\n${body}\n`);
  chmodSync(path, 0o755);
  return path;
}

test("try starts the view as its own unit and prints the two ways in with one key", async (t) => {
  const host = fakeHost(t);
  const run = await host.run(["try"]);
  assert.equal(run.status, 0, run.stderr);

  const [unit] = host.units();
  const before = unit.slice(0, unit.indexOf("--"));
  assert.deepEqual(before.filter((arg) => !arg.startsWith("--setenv=")), [
    "--user", "--collect", "--quiet",
    "--unit", "agent-team-walk-view",
    "--slice", "agent-team.slice",
    "-p", "OOMScoreAdjust=1000",
    "-p", "MemoryMax=2G",
  ]);
  assert.ok(before.includes(`--setenv=HOME=${host.home}`), before.join(" "));
  assert.ok(before.some((arg) => arg.startsWith("--setenv=PATH=")), before.join(" "));
  const command = unit.slice(unit.indexOf("--") + 1);
  assert.equal(command[0], process.execPath);
  assert.deepEqual(command.slice(2), ["serve", "--try"]);

  assert.match(run.stdout, /^walk-view: the try is running$/m);
  const view = viewOf(run.stdout);
  assert.equal(tailnetLink.exec(run.stdout)?.[1], view.key, run.stdout);

  // The view and its browser answer by the time try returns.
  const viewer = await watch(view);
  assert.equal(viewer.ready.try, true);
  await viewer.picture();

  // What a try's connection measured is kept, one line per connection.
  viewer.send({ type: "delay", presses: 3, median: 120, slowest: 400, width: 800, height: 600, touch: false });
  viewer.send({ type: "ping" });
  await viewer.next("pong");
  viewer.socket.close();
  const second = await watch(view);
  second.socket.close();
  const kept = join(host.stateDir, "tries.jsonl");
  const lines = await until(
    () => existsSync(kept) && readFileSync(kept, "utf8").trim().split("\n"),
    10_000,
    () => "no tries.jsonl",
  );
  assert.equal(lines.length, 1, "a connection that sent no figures has none to keep");
  assert.equal(JSON.parse(lines[0]).median_ms, 120);
});

test("status says what runs and never the key, stop ends it, and a stop with none says so", async (t) => {
  const host = fakeHost(t);
  const none = { running: false, mode: null, task: null, page: null, since: null, idle_seconds: null, dialog: false };
  assert.deepEqual(await status(host), none);

  const run = await host.run(["try"]);
  assert.equal(run.status, 0, run.stderr);
  const { key } = viewOf(run.stdout);
  const asked = await host.run(["status", "--json"], { env: { AGENT_TEAM_ROLE: "planner" } });
  assert.equal(asked.status, 0, asked.stderr);
  assert.ok(!asked.stdout.includes(key), asked.stdout);
  const found = JSON.parse(asked.stdout);
  assert.deepEqual(Object.keys(found), Object.keys(none));
  assert.equal(found.running, true);
  assert.equal(found.mode, "try");
  assert.equal(found.task, null);
  assert.match(found.page, /^http:\/\/127\.0\.0\.1:\d+\/$/);
  assert.ok(Date.parse(found.since) <= Date.now(), found.since);
  assert.ok(Number.isInteger(found.idle_seconds) && found.idle_seconds >= 0 && found.idle_seconds < 60, String(found.idle_seconds));
  assert.equal(found.dialog, false);
  const words = await host.run(["status"]);
  assert.match(words.stdout, /^walk-view: a try is running since \S+, idle \d+ s\n$/);
  assert.ok(!words.stdout.includes(key));

  const stopped = await host.run(["stop"]);
  assert.equal(stopped.status, 0, stopped.stderr);
  assert.equal(stopped.stdout, "walk-view: stopped\n");
  assert.equal(host.running(), null);
  assert.deepEqual(await status(host), none);
  const again = await host.run(["stop"]);
  assert.equal(again.status, 0, again.stderr);
  assert.equal(again.stdout, "walk-view: not running\n");
  assert.equal((await host.run(["status"])).stdout, "walk-view: not running\n");
});

test("a view that was killed is not running, whatever state it left behind", async (t) => {
  const host = fakeHost(t);
  assert.equal((await host.run(["try"])).status, 0);
  process.kill(host.running(), "SIGKILL");
  await until(() => host.running() === null, 10_000, () => "the view did not end");
  assert.ok(existsSync(join(host.home, "runtime", "state.json")));
  assert.equal((await status(host)).running, false);

  // Another program now holds the port the state names, and answers 200 to every path.
  let said;
  const other = createServer((request, response) => response.end(said));
  t.after(() => other.close());
  await new Promise((done) => other.listen(0, "127.0.0.1", done));
  const stateFile = join(host.home, "runtime", "state.json");
  writeFileSync(stateFile, JSON.stringify({ ...JSON.parse(readFileSync(stateFile, "utf8")), port: other.address().port }));
  for (said of ["ok\n", "null", '{"mode":"something else"}']) assert.equal((await status(host)).running, false, said);

  const next = await host.run(["try"]);
  assert.equal(next.status, 0, next.stderr);
  await watch(viewOf(next.stdout));
});

test("a second try is refused while one runs, and of two at once one starts", async (t) => {
  const host = fakeHost(t);
  const both = await Promise.all([host.run(["try"]), host.run(["try"])]);
  const [first, second] = both.sort((a, b) => a.status - b.status);
  assert.equal(first.status, 0, first.stderr);
  assert.equal(second.status, 1, second.stdout);
  assert.match(second.stderr, /^walk-view: .*walk-view stop ends it\n$/);
  // The loser stops nothing of the winner's.
  await watch(viewOf(first.stdout));

  const third = await host.run(["try"]);
  assert.equal(third.status, 1, third.stdout);
  assert.equal(third.stderr, "walk-view: a try is running; walk-view stop ends it\n");
  await watch(viewOf(first.stdout));
});

test("a start that does not come up leaves no unit and says why, and the next one works", async (t) => {
  const host = fakeHost(t);
  const silent = await host.run(["try"], { env: { TEAM_CHROME: chromeScript("exec sleep 300"), WALK_VIEW_START_MS: "3000" } });
  assert.equal(silent.status, 1, silent.stdout);
  assert.equal(silent.stderr, "walk-view: the try did not start: no answer in 3 s\n");
  assert.equal(silent.stdout, "");
  assert.equal(host.running(), null);

  const broken = await host.run(["try"], { env: { TEAM_CHROME: chromeScript("echo the sandbox would not start >&2; exit 1") } });
  assert.equal(broken.status, 1, broken.stdout);
  assert.equal(broken.stderr, "walk-view: the try did not start: Chromium did not start (status 1): the sandbox would not start\n");
  assert.equal(host.running(), null);

  const next = await host.run(["try"]);
  assert.equal(next.status, 0, next.stderr);
});

test("a start whose unit has ended stops nothing, so another start's unit stays", async (t) => {
  const host = fakeHost(t);
  host.anotherStartAtJournal();
  const broken = await host.run(["try"], { env: { TEAM_CHROME: chromeScript("exit 1") } });
  assert.equal(broken.status, 1, broken.stdout);
  assert.match(broken.stderr, /^walk-view: the try did not start: /);
  assert.notEqual(host.running(), null);
});

test("a taken port is refused by name, and no unit is started", async (t) => {
  const host = fakeHost(t);
  const view = await listen(t);
  const taken = await host.run(["try"], { env: { WALK_VIEW_PORT: String(view) } });
  assert.equal(taken.status, 1, taken.stdout);
  assert.equal(taken.stderr, `walk-view: 127.0.0.1:${view} is taken by another program; stop it first\n`);
  const browser = await listen(t);
  const other = await host.run(["try"], { env: { WALK_VIEW_BROWSER_PORT: String(browser) } });
  assert.equal(other.status, 1, other.stdout);
  assert.equal(other.stderr, `walk-view: 127.0.0.1:${browser} is taken by another program; stop it first\n`);
  assert.deepEqual(host.units(), []);
});

test("try runs only on Linux with a user manager that answers", async (t) => {
  const host = fakeHost(t);
  const refusal = "walk-view: try runs only on Linux with a user manager that answers\n";
  const mac = await host.run(["try"], { env: { TEAM_KERNEL: "Darwin" } });
  assert.equal(mac.stderr, refusal);
  assert.equal(mac.status, 1);
  host.noUserManager();
  const unanswered = await host.run(["try"]);
  assert.equal(unanswered.stderr, refusal);
  assert.equal(unanswered.status, 1);
  assert.deepEqual(host.units(), []);
});

test("a view with no input for its idle limit ends itself, and an input puts that off", async (t) => {
  // The limit is 240 polls, four hours at the minute it polls by.
  const view = await startView(t, { try: true, env: { WALK_VIEW_POLL_MS: "25" } });
  const viewer = await watch(view);
  let ended = false;
  view.exited.then(() => (ended = true));
  for (let n = 1; n <= 9; n++) {
    await sleep(1000);
    viewer.send({ type: "mouse", n, event: "move", x: 10 + n, y: 10 });
  }
  assert.equal(ended, false, view.output());
  // Pings and acknowledgements are no one's input.
  const pinging = setInterval(() => viewer.socket.readyState === 1 && viewer.send({ type: "ping" }), 500);
  t.after(() => clearInterval(pinging));
  const { code } = await Promise.race([view.exited, sleep(20_000, { code: "still running" })]);
  clearInterval(pinging);
  assert.equal(code, 0, view.output());
  assert.match(view.output(), /^walk-view: no input for too long, so the walk view ends$/m);
  assert.equal(await viewer.closed, 1001);
});

test("status says when the page has a question of its own open", async (t) => {
  const site = await serveFixture({ "/": "<!doctype html><title>asks</title><script>setTimeout(() => alert('sure?'), 100)</script>" });
  t.after(() => site.close());
  const view = await startView(t, { page: site.url });
  const host = fakeHost(t);
  const asked = () => host.run(["status", "--json"], { env: { WALK_VIEW_RUNTIME_DIR: view.dir } });
  await until(async () => JSON.parse((await asked()).stdout).dialog, 30_000, () => "status never said a dialog was open");
});

test("the view's status answers no one without its key", async (t) => {
  const view = await startView(t, { try: true });
  assert.equal((await fetch(`${view.url}status`)).status, 401);
  assert.equal((await fetch(`${view.url}status`, { headers: { "walk-view-key": "x".repeat(22) } })).status, 401);
  assert.equal((await fetch(`${view.url}status`, { headers: { "walk-view-key": view.key } })).status, 200);
  assert.equal((await fetch(`${view.url}status`, { headers: { "walk-view-key": view.key, "Tailscale-Funnel-Request": "?1" } })).status, 403);
  const viewer = await connect(view);
  viewer.socket.close();
});

// What check prints and exits with on the host `change` makes of the one set up as it should be.
async function checked(t, change, options) {
  const host = fakeHost(t);
  if (change) host.tailnet(change);
  const run = await host.run(["check"], options);
  return { host, ...run, lines: run.stdout.trim().split("\n") };
}

const peer = (tailnet, name) => Object.values(tailnet.status.Peer).find((one) => one.HostName === name);

test("check passes on the host as it should be set up, having tried every port of every device", async (t) => {
  const run = await checked(t, null, { env: { AGENT_TEAM_ROLE: "builder" } });
  assert.equal(run.status, 0, run.stdout + run.stderr);
  assert.deepEqual(run.lines, [
    "ok: Tailscale is running, and this host's only tag is tag:team-host",
    "ok: Serve passes port 80 to http://127.0.0.1:7979 alone, with Funnel off",
    `ok: desktop: no answer on any port tried (last ok ${today()})`,
    `ok: laptop: no answer on any port tried (last ok ${today()})`,
    `ok: phone: no answer on any port tried (last ok ${today()})`,
    "ok: every device belongs to one login",
  ]);
  const tried = [22, 80, 443, 445, 3389, 5900, 47989].flatMap((port) => [1, 2, 3].map((n) => `100.64.0.${n}:${port}`));
  assert.deepEqual(run.host.connects().sort(), tried.sort());
});

test("check fails, naming the point, on each way the host's setup can be wrong", async (t) => {
  const proxy = (tailnet) => tailnet.serve.Web["team-host.example.ts.net:80"].Handlers["/"];
  const cases = [
    ["another tag", (n) => (n.status.Self.Tags = ["tag:other"]), "this host's tags are tag:other, not tag:team-host alone"],
    ["a second tag", (n) => n.status.Self.Tags.push("tag:other"), "this host's tags are tag:team-host, tag:other, not tag:team-host alone"],
    ["no tag", (n) => delete n.status.Self.Tags, "this host has no tag, not tag:team-host alone"],
    ["not running", (n) => (n.status.BackendState = "Stopped"), "Tailscale is not running (it says Stopped)"],
    ["no daemon", (n) => (n.status = "failed to connect to local tailscaled"), "`tailscale status` did not answer: failed to connect to local tailscaled"],
    [
      "a second handler",
      (n) => (n.serve.Web["team-host.example.ts.net:80"].Handlers["/more"] = { Proxy: "http://127.0.0.1:3000" }),
      "Serve has 2 handlers, not one",
    ],
    [
      "a TCP forward beside it",
      (n) => (n.serve.TCP[2222] = { TCPForward: "127.0.0.1:22" }),
      "Serve has 2 handlers, not one",
    ],
    [
      "a foreground serve",
      (n) => (n.serve.Foreground = { abc: { TCP: { 8080: { HTTP: true } }, Web: { "team-host.example.ts.net:8080": { Handlers: { "/": { Proxy: "http://127.0.0.1:3000" } } } } } }),
      "Serve has 2 handlers, not one",
    ],
    ["nothing served", (n) => (n.serve = {}), "Serve has no handler; it must pass HTTP port 80 to http://127.0.0.1:7979"],
    ["another target", (n) => (proxy(n).Proxy = "http://127.0.0.1:3000"), "Serve does not pass HTTP port 80 to http://127.0.0.1:7979"],
    [
      "another port",
      (n) => (n.serve = { TCP: { 443: { HTTPS: true } }, Web: { "team-host.example.ts.net:443": n.serve.Web["team-host.example.ts.net:80"] } }),
      "Serve does not pass HTTP port 80 to http://127.0.0.1:7979",
    ],
    ["Funnel", (n) => (n.serve.AllowFunnel = { "team-host.example.ts.net:443": true }), "Funnel is allowed, which opens the view to the internet"],
    [
      "two logins",
      (n) => {
        n.status.User[2] = { LoginName: "another@example.com" };
        peer(n, "phone").UserID = 2;
      },
      "the devices belong to 2 logins (desktop, laptop; phone)",
    ],
    [
      "an offline device of another login",
      (n) => Object.assign(peer(n, "phone"), { UserID: 2, Online: false }),
      "the devices belong to 2 logins (desktop, laptop; phone)",
    ],
    ["a device that takes a connection", (n) => (n.connects["100.64.0.2:22"] = "connected"), "laptop: took a connection on port 22 (last ok never)"],
    ["a device that refuses one", (n) => (n.connects["100.64.0.3:5900"] = "refused"), "phone: refused a connection on port 5900 (last ok never)"],
  ];
  await Promise.all(
    cases.map(async ([name, change, why]) => {
      const run = await checked(t, change);
      assert.equal(run.status, 1, `${name}: ${run.stdout}${run.stderr}`);
      assert.deepEqual(run.lines.filter((line) => line.startsWith("FAILED: ")), [`FAILED: ${why}`], `${name}: ${run.stdout}`);
    }),
  );
});

test("check keeps each device's last ok, and passes only when each is ok now or was before", async (t) => {
  const host = fakeHost(t);
  const check = async () => {
    const run = await host.run(["check"]);
    return { ...run, phone: run.stdout.split("\n").find((line) => line.includes("phone")) };
  };
  const offline = (value) => host.tailnet((n) => (peer(n, "phone").Online = !value));

  offline(true);
  const never = await check();
  assert.equal(never.phone, "not tested: phone: offline (last ok never)");
  assert.equal(never.status, 1, never.stdout);
  offline(false);
  assert.equal((await check()).status, 0);
  offline(true);
  const before = await check();
  assert.equal(before.phone, `not tested: phone: offline (last ok ${today()})`);
  assert.equal(before.status, 0, before.stdout);

  // An error that is neither an answer nor silence tests nothing.
  offline(false);
  host.tailnet((n) => (n.connects["100.64.0.3:22"] = "ENETUNREACH"));
  const unreachable = await check();
  assert.equal(unreachable.phone, `not tested: phone: could not be tried on port 22: ENETUNREACH (last ok ${today()})`);
  assert.equal(unreachable.status, 0, unreachable.stdout);

  // A device that failed and then went offline does not pass on its earlier ok.
  host.tailnet((n) => (n.connects = { "100.64.0.3:22": "connected" }));
  assert.equal((await check()).phone, `FAILED: phone: took a connection on port 22 (last ok ${today()})`);
  offline(true);
  const after = await check();
  assert.equal(after.phone, `not tested: phone: offline (last ok ${today()}, and failed since)`);
  assert.equal(after.status, 1, after.stdout);
});

test("check records no ok while the host lacks its tag, and does not pass with no device", async (t) => {
  const host = fakeHost(t);
  host.tailnet((n) => delete n.status.Self.Tags);
  const untagged = await host.run(["check"]);
  assert.match(untagged.stdout, /^not tested: desktop: not recorded while this host's setup is wrong \(last ok never\)$/m);

  host.tailnet((n) => {
    n.status.Self.Tags = ["tag:team-host"];
    for (const one of Object.values(n.status.Peer)) one.Tags = ["tag:server"];
  });
  const none = await host.run(["check"]);
  assert.equal(none.status, 1, none.stdout);
  assert.match(none.stdout, /^not tested: no device of yours is on the tailnet$/m);
});

test("check answers when its record cannot be written, saying so", async (t) => {
  const file = join(tempDir("walk-view-state"), "not-a-directory");
  writeFileSync(file, "");
  const run = await checked(t, null, { env: { WALK_VIEW_STATE_DIR: file } });
  assert.equal(run.status, 0, run.stdout + run.stderr);
  assert.match(run.stderr, /^walk-view: the check's record was not kept: /);
});

test("check says Tailscale is not set up where it is not installed", async (t) => {
  const host = fakeHost(t);
  host.withoutTailscale();
  const run = await host.run(["check"]);
  assert.equal(run.stdout, "Tailscale is not set up here\n");
  assert.equal(run.status, 1);
});

test("a try prints no Tailscale link when the check fails, and keeps the SSH way", async (t) => {
  const tries = [
    [(host) => host.tailnet((n) => (n.serve.AllowFunnel = { "team-host.example.ts.net:80": true })), "Funnel is allowed, which opens the view to the internet"],
    [(host) => host.tailnet((n) => (n.status = "Tailscale is stopped.")), "`tailscale status` did not answer: Tailscale is stopped."],
    [(host) => host.withoutTailscale(), "Tailscale is not set up here"],
    [(host) => host.tailnet((n) => (peer(n, "phone").Online = false)), "phone has not been tested yet"],
  ];
  for (const [change, why] of tries) {
    const host = fakeHost(t);
    change(host);
    const run = await host.run(["try"]);
    assert.equal(run.status, 0, run.stderr);
    assert.ok(run.stdout.includes(`\nno Tailscale link: ${why}\n`), run.stdout);
    assert.doesNotMatch(run.stdout, /open on any of your devices/);
    viewOf(run.stdout);
    await host.run(["stop"]);
  }
});

test("the header names the commands, their seams and the unit", async (t) => {
  const host = fakeHost(t);
  const help = await host.run(["--help"]);
  assert.equal(help.status, 0, help.stderr);
  for (const said of ["Usage: walk-view try | stop | status [--json] | check | serve (--page <url> | --try)", "agent-team-walk-view", "WALK_VIEW_POLL_MS", "WALK_VIEW_START_MS"]) {
    assert.ok(help.stdout.includes(said), `${said} in ${help.stdout}`);
  }
  for (const args of [["stop", "now"], ["status", "--yaml"], ["try", "x"], ["check", "x"]]) {
    const run = await host.run(args);
    assert.equal(run.status, 2, `${args}: ${run.stderr}`);
  }
  for (const command of ["try", "stop"]) {
    const run = await host.run([command], { env: { AGENT_TEAM_ROLE: "builder" } });
    assert.equal(run.stderr, "walk-view: only the coordinator and Daniel run the walk view\n");
    assert.equal(run.status, 1);
  }
  assert.deepEqual(host.units(), []);
});
