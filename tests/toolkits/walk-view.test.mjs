// The walk view's process (toolkits/frontend/scripts/walk-view serve): a headless Chrome of its own
// on fixture pages served on 127.0.0.1, watched and driven over the view's WebSocket, as the view's
// page does it. A fixture page says what it saw in its title, which the view's `state` carries.
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, readFileSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer, get } from "node:http";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { chromePath, serveFixture } from "./helpers/chrome.mjs";
import { tempDir } from "./helpers/mcp.mjs";
import { children } from "./helpers/process.mjs";
import { connect, jpegSize, runView, startView, until, watch } from "./helpers/walk-view.mjs";

const moving = 0;
const sharp = 1;

const shell = (body, head = "") =>
  `<!doctype html><title>start</title><meta name=viewport content="width=device-width">
<style>body{margin:0;font:16px sans-serif} button,input,a,iframe{display:block;margin:0;width:200px;height:40px}</style>${head}${body}`;

// A server of the test's own on a free port of 127.0.0.1, closed with the test; answers its port.
async function listen(t, answer) {
  const server = createServer(answer);
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => new Promise((resolve) => (server.close(resolve), server.closeAllConnections())));
  return server.address().port;
}

async function freePort() {
  const server = createServer();
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  await new Promise((resolve) => server.close(resolve));
  return port;
}

async function fixture(t, pages) {
  const site = await serveFixture(pages);
  t.after(() => site.close());
  return site;
}

test("with the right key a viewer gets ready, state and a picture with its number, size and last input", async (t) => {
  const site = await fixture(t, { "/": shell("<h1>Stalls</h1>") });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  assert.equal(viewer.ready.viewer, 1);
  const state = await viewer.next("state", (s) => s.title === "start" && !s.loading);
  assert.equal(state.url, site.url);
  assert.deepEqual(state.size, { width: 800, height: 600, scale: 1, mobile: false, touch: false });
  const picture = await viewer.picture();
  assert.ok(picture.number >= 1);
  assert.deepEqual([picture.width, picture.height, picture.input], [800, 600, 0]);
  assert.deepEqual(jpegSize(picture.jpeg), [800, 600]);
  viewer.send({ type: "ping" });
  await viewer.next("pong");
});

test("a page at rest sends one sharp still and then nothing, at the page's own scale", async (t) => {
  const site = await fixture(t, { "/": shell("<h1>Stalls</h1>") });
  const view = await startView(t, { page: site.url });
  for (const scale of [1, 2, 3]) {
    const viewer = await watch(view, { width: 390, height: 700, scale });
    await viewer.picture((p) => p.kind === sharp);
    const count = viewer.pictures.length;
    await sleep(2000);
    const after = viewer.pictures.slice(count).map((p) => `kind ${p.kind}, ${p.jpeg.length} B after ${viewer.pictures[count - 1].jpeg.length} B, input ${p.input}`);
    assert.deepEqual(after, [], `scale ${scale}: a page at rest sent more`);
    const stills = viewer.pictures.filter((p) => p.kind === sharp);
    assert.equal(stills.length, 1, `scale ${scale}: ${stills.length} stills`);
    assert.equal(viewer.pictures.at(-1), stills[0]);
    assert.deepEqual(jpegSize(stills[0].jpeg), [390 * scale, 700 * scale]);
    assert.deepEqual([stills[0].width, stills[0].height], [390, 700]);
  }
});

test("a browser that stalls over a still leaves the view neither frozen nor blurred", async (t) => {
  const site = await fixture(t, { "/": shell("<h1>Stalls</h1>") });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  await viewer.picture((p) => p.kind === moving);
  const [browser] = children(view.child.pid);
  process.kill(browser, "SIGSTOP");
  const count = viewer.pictures.length;
  try {
    // Longer than the view waits for an answer from the browser.
    await sleep(32_000);
  } finally {
    process.kill(browser, "SIGCONT");
  }
  await viewer.picture((p) => p.kind === sharp && viewer.pictures.indexOf(p) >= count);
});

// A square that never stops crossing the page.
const busy = shell(
  "<div id=box></div>",
  "<style>#box{width:40px;height:40px;background:#000;animation:run 1s linear infinite alternate}@keyframes run{to{transform:translateX(300px)}}</style>",
);

test("a moving page sends moving pictures, and a viewer that acknowledges none gets at most 2", async (t) => {
  const site = await fixture(t, { "/": busy });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  await until(() => viewer.pictures.filter((p) => p.kind === moving).length >= 10, 20_000, () => `${viewer.pictures.length} pictures`);
  viewer.ackAll = false;
  await sleep(1000);
  const held = viewer.pictures.length;
  await sleep(1500);
  assert.equal(viewer.pictures.length, held);
  // One that acknowledges nothing from its first picture.
  const second = await connect(view);
  second.ackAll = false;
  second.hello();
  await second.picture((p) => p.number === 2);
  await sleep(1500);
  assert.deepEqual(
    second.pictures.map((p) => p.number),
    [1, 2],
  );
  // Acknowledged, the view goes on.
  second.send({ type: "ack", number: 2 });
  await second.picture((p) => p.number === 4);
});

// A title that says what the page saw: its clicks, what its fields hold, how far it has scrolled.
// A title is cut at 4096 characters, so a long run of one letter is said as its length.
const form = shell(
  `<button>Press</button><input><textarea rows=3></textarea><div style="height:3000px"></div>
<script>
const seen = { clicks: [], scroll: 0 };
const [field, area] = [document.querySelector("input"), document.querySelector("textarea")];
const said = (text) => text.replace(/b{2,}/g, (run) => "b*" + run.length);
const say = () => (document.title = JSON.stringify({ ...seen, field: field.value, area: said(area.value) }));
document.querySelector("button").onclick = (event) => { seen.clicks.push(event.isTrusted); say(); };
oninput = say;
onscroll = () => { seen.scroll = Math.round(scrollY); say(); };
say();
</script>`,
);

const titled = (viewer, matches) =>
  viewer.next("state", (s) => s.title.startsWith("{") && matches(JSON.parse(s.title))).then((s) => JSON.parse(s.title));

test("a press is a trusted click, and typed and inserted text arrives whole", async (t) => {
  const site = await fixture(t, { "/": form });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  await titled(viewer, () => true);
  let n = 0;
  const input = (message) => viewer.send({ ...message, n: ++n });
  const press = (x, y) => {
    input({ type: "mouse", event: "down", x, y, button: "left", buttons: 1, clicks: 1 });
    input({ type: "mouse", event: "up", x, y, button: "left", buttons: 0, clicks: 1 });
  };
  const type = (key, code, keyCode, extra = {}) => {
    input({ type: "key", event: "down", key, code, keyCode, ...extra });
    input({ type: "key", event: "up", key, code, keyCode });
  };

  press(100, 20);
  assert.deepEqual((await titled(viewer, (seen) => seen.clicks.length)).clicks, [true]);
  press(100, 60); // the input
  type("H", "KeyH", 72, { text: "H", modifiers: 8 });
  type("i", "KeyI", 73, { text: "i" });
  type("x", "KeyX", 88, { text: "x" });
  type("Backspace", "Backspace", 8);
  input({ type: "text", text: " there, 你好 🎪" });
  assert.equal((await titled(viewer, (seen) => seen.field.endsWith("🎪"))).field, "Hi there, 你好 🎪");
  type("Tab", "Tab", 9);
  type("a", "KeyA", 65, { text: "a" });
  type("Enter", "Enter", 13);
  input({ type: "text", text: "b".repeat(10_000) });
  assert.equal((await titled(viewer, (seen) => seen.area.includes("b*"))).area, "a\nb*10000");
  // A picture made after them says the last of them was taken.
  await viewer.picture((p) => p.input === n);
});

test("a wheel and a finger's drag each scroll", async (t) => {
  const site = await fixture(t, { "/": form });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  await titled(viewer, () => true);
  viewer.send({ type: "wheel", n: 1, x: 400, y: 300, dx: 0, dy: 500 });
  await titled(viewer, (seen) => seen.scroll === 500);

  const touched = await watch(view, { width: 390, height: 700, touch: true });
  const start = JSON.parse((await touched.next("state", (s) => s.size.touch)).title).scroll;
  const finger = (event, y, n) => touched.send({ type: "touch", n, event, points: event === "end" ? [] : [{ id: 0, x: 200, y }] });
  finger("start", 600, 1);
  for (let step = 1; step <= 10; step++) {
    finger("move", 600 - step * 30, step + 1);
    await sleep(16);
  }
  finger("end", 300, 12);
  await titled(touched, (seen) => seen.scroll > start + 100);
});

test("Back, Forward, Reload and go lead between the site's pages", async (t) => {
  let loads = 0;
  const site = await fixture(t, {
    "/": shell("<a href=/next>Next</a>"),
    get "/next"() {
      return `<title>next ${++loads}</title>`;
    },
  });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  const at = (title) => viewer.next("state", (s) => s.title === title && !s.loading);
  await at("start");
  viewer.send({ type: "mouse", n: 1, event: "down", x: 100, y: 20, button: "left", buttons: 1, clicks: 1 });
  viewer.send({ type: "mouse", n: 2, event: "up", x: 100, y: 20, button: "left", clicks: 1 });
  assert.equal((await at("next 1")).url, `${site.url}next`);
  viewer.send({ type: "back" });
  await at("start");
  viewer.send({ type: "forward" });
  assert.match((await viewer.next("state", (s) => s.url === `${site.url}next` && s.title.startsWith("next") && !s.loading)).title, /^next/);
  const before = loads;
  viewer.send({ type: "reload" });
  await at(`next ${before + 1}`);
  viewer.send({ type: "go", url: "/" });
  await at("start");
});

// With no viewport of its own, a mobile page is laid out 980 wide: the flag shows in the width.
const measured = `<!doctype html><title>start</title><body>x<script>
setInterval(() => (document.title = [innerWidth, devicePixelRatio, navigator.maxTouchPoints, matchMedia("(pointer: coarse)").matches].join(" ")), 50);
</script>`;

test("a size changes the page's width, scale, mobile and touch flags", async (t) => {
  const site = await fixture(t, { "/": measured });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  const at = async (title, size) => assert.deepEqual((await viewer.next("state", (s) => s.title === title)).size, size);
  await at("800 1 0 false", { width: 800, height: 600, scale: 1, mobile: false, touch: false });
  // `mobile` follows `touch` when it is not said.
  viewer.send({ type: "size", width: 390, height: 700, scale: 3, touch: true });
  await at("980 3 5 true", { width: 390, height: 700, scale: 3, mobile: true, touch: true });
  await viewer.picture((p) => p.kind === sharp && p.width === 390 && p.height === 700);
  viewer.send({ type: "size", width: 1024, height: 700, scale: 2, mobile: false, touch: true });
  await at("1024 2 5 true", { width: 1024, height: 700, scale: 2, mobile: false, touch: true });
  // Out of range is held to the range.
  viewer.send({ type: "size", width: 20, height: 100_000, scale: 9, touch: false });
  await viewer.next("state", (s) => s.size.width === 120 && s.size.height === 7680 && s.size.scale === 4);
});

const sawNothing = (viewer, why) => {
  assert.deepEqual(viewer.messages, [], why);
  assert.equal(viewer.pictures.length, 0, why);
};

test("no key, a wrong key, no hello in 5 s and a ninth waiting connection are closed with nothing sent", async (t) => {
  const site = await fixture(t, { "/": busy });
  const view = await startView(t, { page: site.url });
  const rightful = await watch(view);
  await rightful.picture();

  for (const [why, message] of [
    ["no key", { type: "hello", width: 800, height: 600, scale: 1, touch: false }],
    ["a wrong key", { type: "hello", key: "x".repeat(22), width: 800, height: 600, scale: 1, touch: false }],
    ["no hello first", { type: "ping" }],
  ]) {
    const viewer = await connect(view);
    viewer.send(message);
    assert.equal(await viewer.closed, 4401, why);
    sawNothing(viewer, why);
  }

  const since = Date.now();
  const silent = await Promise.all(Array.from({ length: 8 }, () => connect(view)));
  const ninth = await connect(view);
  assert.equal(await ninth.closed, 1013);
  sawNothing(ninth, "a ninth");
  for (const viewer of silent) {
    assert.equal(await viewer.closed, 4401);
    sawNothing(viewer, "no hello");
  }
  assert.ok(Date.now() - since >= 4500, "closed before 5 s");
  // Their places are free again, and the rightful viewer kept the view all along.
  rightful.send({ type: "ping" });
  await rightful.next("pong");
  await watch(view);
});

test("a second right hello takes over, and an automatic retry with an older viewer's number does not", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  const first = await watch(view);
  const second = await watch(view);
  await first.next("moved");
  assert.equal(await first.closed, 4409);
  assert.equal(second.ready.viewer, 2);

  const retry = await connect(view);
  retry.hello({ viewer: first.ready.viewer });
  await retry.next("moved");
  assert.equal(await retry.closed, 4409);
  assert.deepEqual(retry.messages, [{ type: "moved" }]);
  second.send({ type: "ping" });
  await second.next("pong");

  // The retry of the viewer who has the view, say over a lost network, has it again.
  const again = await watch(view, { viewer: second.ready.viewer });
  assert.equal(again.ready.viewer, 3);
  assert.equal(await second.closed, 4409);
});

test("a foreign Origin, a funnelled request, a long, malformed or unknown message are each refused", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  await assert.rejects(connect(view, { origin: "http://evil.example" }), /403/);
  await assert.rejects(connect(view, { origin: "null" }), /403/);
  await assert.rejects(connect(view, { origin: "" }), /403/); // none at all
  await assert.rejects(connect(view, { headers: { "Tailscale-Funnel-Request": "?1" } }), /403/);
  const funnelled = await fetch(view.url, { headers: { "Tailscale-Funnel-Request": "?1" } });
  assert.equal(funnelled.status, 403);

  for (const [why, message] of [
    ["over 64 KiB", JSON.stringify({ type: "ping", padding: "x".repeat(64 * 1024) })],
    ["not JSON", "{"],
    ["not an object", "null"],
    ["binary", Buffer.from('{"type":"ping"}')],
    ["an unknown type", { type: "evaluate" }],
    ["a second hello", { type: "hello", key: view.key, width: 800, height: 600, scale: 1, touch: false }],
    ["a wrong field", { type: "mouse", n: 1, event: "down", x: "10", y: 10 }],
  ]) {
    const viewer = await watch(view);
    viewer.send(message);
    assert.equal(await viewer.closed, 1008, why);
  }
});

test("a path that is no URL, and an input number past a picture's four bytes, end nothing", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  const status = await new Promise((resolve, reject) => get({ port: view.port, path: "//" }, (response) => resolve(response.resume().statusCode)).on("error", reject));
  assert.equal(status, 404);
  await assert.rejects(connect({ ...view, url: `${view.url}/` }, { origin: view.url.slice(0, -1) }), /404/);
  const viewer = await watch(view);
  viewer.send({ type: "text", n: 2 ** 32, text: "" });
  assert.equal(await viewer.closed, 1008);
  const next = await watch(view);
  await next.picture();
});

test("every response carries the headers, and nothing the view prints or serves holds its key", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  const socketAddress = `ws://127.0.0.1:${view.port}`;
  const expected = {
    "content-security-policy": `default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self' ${socketAddress}; img-src blob:; frame-ancestors 'none'`,
    "referrer-policy": "no-referrer",
    "x-content-type-options": "nosniff",
    "cache-control": "no-store",
  };
  const carries = (headers, what) => {
    for (const [name, value] of Object.entries(expected)) assert.equal(headers[name], value, `${what}: ${name}`);
  };
  let served = "";
  for (const [path, init, status] of [
    ["", {}, 200],
    ["index.html", { method: "HEAD" }, 200],
    ["nothing", {}, 404],
    ["..%2fserver.mjs", {}, 404],
    ["", { method: "POST" }, 405],
    ["", { headers: { "Tailscale-Funnel-Request": "?1" } }, 403],
  ]) {
    const response = await fetch(`${view.url}${path}`, init);
    assert.equal(response.status, status, path);
    carries(Object.fromEntries(response.headers), `${init.method ?? "GET"} /${path}`);
    served += JSON.stringify([...response.headers]) + (await response.text());
  }

  const viewer = await connect(view);
  carries(viewer.upgrade.headers, "the WebSocket");
  viewer.hello();
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  await assert.rejects(connect(view, { origin: "http://evil.example" }), (refusal) => {
    carries(refusal.headers, "a refused WebSocket");
    return true;
  });
  served += JSON.stringify([viewer.upgrade.headers, viewer.messages]);
  assert.ok(!(served + view.output()).includes(view.key), "the key was served or printed");
});

// Every process below `pid`, and whether any of `pids` still runs.
const tree = (pid) => children(pid).flatMap((child) => [child, ...tree(child)]);
const alive = (pid) => {
  try {
    process.kill(Number(pid), 0);
    return true;
  } catch {
    return false;
  }
};
const allGone = (pids) => until(() => !pids.some(alive), 20_000, () => `still running: ${pids.filter(alive).join(" ")}`);

test("state.json is mode 0600 in a directory of mode 0700, and ending the process removes it and Chromium", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  assert.equal(statSync(view.dir).mode & 0o777, 0o700);
  assert.equal(statSync(view.stateFile).mode & 0o777, 0o600);
  const state = JSON.parse(readFileSync(view.stateFile, "utf8"));
  assert.deepEqual([state.pid, state.port], [view.child.pid, view.port]);
  assert.equal(state.key, view.key);
  assert.match(state.key, /^[\w-]{22}$/);

  const viewer = await watch(view);
  const browser = tree(view.child.pid);
  assert.ok(browser.length > 0);
  view.child.kill("SIGTERM");
  assert.equal((await viewer.next("bye")).why, "over");
  assert.equal(await viewer.closed, 1001);
  assert.deepEqual(await view.exited, { code: 0, signal: null });
  assert.equal(existsSync(view.stateFile), false);
  await allGone(browser);
});

test("a process that is killed outright leaves no Chromium either", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  await watch(view);
  const browser = tree(view.child.pid);
  assert.ok(browser.length > 0);
  view.child.kill("SIGKILL");
  await view.exited;
  await allGone(browser);
});

// Chromium that reaches the session bus moves itself into a scope of its own, out of the unit
// whose MemoryMax holds it (browser-scope.test.mjs sees that live).
test("its Chromium is given no D-Bus session bus, whatever the view was given", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const dir = tempDir("walk-view-bus");
  const seen = join(dir, "bus");
  const wrapper = join(dir, "chrome");
  writeFileSync(wrapper, `#!/bin/sh\nprintf %s "$DBUS_SESSION_BUS_ADDRESS" >'${seen}'\nexec '${chromePath()}' "$@"\n`, { mode: 0o755 });
  await startView(t, { page: site.url, env: { TEAM_CHROME: wrapper, DBUS_SESSION_BUS_ADDRESS: "unix:path=/run/user/1000/bus" } });
  assert.equal(readFileSync(seen, "utf8"), "disabled:");
});

test("killing Chromium ends the process", async (t) => {
  const site = await fixture(t, { "/": shell("x") });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  const [chromium, ...others] = children(view.child.pid);
  assert.deepEqual(others, []);
  process.kill(Number(chromium), "SIGKILL");
  assert.equal((await viewer.next("bye")).why, "stopped");
  assert.equal((await view.exited).code, 1);
  assert.match(view.output(), /^walk-view: Chromium ended, so the walk view stops$/m);
  assert.equal(existsSync(view.stateFile), false);
});

test("a runtime directory open to others, a link or a file is refused", async (t) => {
  const home = tempDir("walk-view-refused");
  const open = join(home, "open");
  mkdirSync(open);
  chmodSync(open, 0o755);
  const own = join(home, "own");
  mkdirSync(own, { mode: 0o700 });
  const link = join(home, "link");
  symlinkSync(own, link);
  const file = join(home, "file");
  writeFileSync(file, "", { mode: 0o600 });
  for (const [dir, reason] of [
    [open, /is open to others \(mode 0755\)/],
    [link, /is a link or not a directory/],
    [file, /^walk-view: the runtime directory .* is a link or not a directory$/m],
  ]) {
    const run = await runView(t, ["serve", "--page", "http://127.0.0.1:1/"], { env: { WALK_VIEW_RUNTIME_DIR: dir } });
    assert.equal(run.status, 1);
    assert.match(run.stderr, reason);
    assert.equal(existsSync(join(dir, "state.json")), false);
  }
});

test("a port already taken is refused, and a browser already answering is named", async (t) => {
  const taken = String(await listen(t, (request, response) => response.writeHead(404).end()));
  const browser = String(await listen(t, (request, response) => response.end("{}")));
  for (const [env, reason] of [
    [{ WALK_VIEW_PORT: taken }, `walk-view: 127.0.0.1:${taken} is taken by another program; stop it first\n`],
    [{ WALK_VIEW_BROWSER_PORT: taken }, `walk-view: 127.0.0.1:${taken} is taken by another program; stop it first\n`],
    [{ WALK_VIEW_BROWSER_PORT: browser }, `walk-view: a browser already answers on 127.0.0.1:${browser}; stop it first\n`],
  ]) {
    const run = await runView(t, ["serve", "--page", "http://127.0.0.1:1/"], { env });
    assert.deepEqual([run.status, run.stderr], [1, reason]);
  }
});

test("a session with another role is refused before anything is read", async (t) => {
  const env = { AGENT_TEAM_ROLE: "builder", WALK_VIEW_RUNTIME_DIR: join(tempDir("walk-view-role"), "runtime") };
  const refusal = "walk-view: only the coordinator and Daniel run the walk view\n";
  for (const args of [["serve", "--page", "http://127.0.0.1:1/"], ["serve"], ["start", "T1"], ["stop"], ["try"], ["anything"], []]) {
    const run = await runView(t, args, { env });
    assert.deepEqual([run.status, run.stderr, run.stdout], [1, refusal, ""], args.join(" "));
  }
  assert.equal(existsSync(env.WALK_VIEW_RUNTIME_DIR), false);
  assert.notEqual((await runView(t, ["status"], { env })).stderr, refusal);
  // The check finds no Tailscale: viewEnv keeps a real one off PATH.
  assert.match((await runView(t, ["check"], { env })).stdout, /Tailscale is not set up here/);
  // The coordinator, and a shell of no role, are let in.
  for (const role of ["coordinator", ""]) {
    for (const args of [["serve"], ["serve", "--try", "extra"]]) {
      const run = await runView(t, args, { env: { AGENT_TEAM_ROLE: role } });
      assert.deepEqual([run.status, run.stderr], [2, "walk-view: usage: walk-view try | stop | status [--json] | check | serve (--page <url> | --try)\n"]);
    }
  }
});

test("--help prints the header, the seams in it", async (t) => {
  const run = await runView(t, ["--help"]);
  assert.equal(run.status, 0);
  assert.match(run.stdout, /^The walk view: a headless Chromium/);
  for (const said of ["Usage: walk-view try | stop | status [--json] | check | serve (--page <url> | --try)", "WALK_VIEW_STATE_DIR", "WALK_VIEW_RUNTIME_DIR", "WALK_VIEW_PORT", "WALK_VIEW_BROWSER_PORT", "TEAM_CHROME", "7979", "9222"]) {
    assert.ok(run.stdout.includes(said), said);
  }
});

test("the page it is given is one on this host", async (t) => {
  for (const page of ["https://127.0.0.1:1/", "http://example.com/", "file:///etc/passwd", "nowhere"]) {
    const run = await runView(t, ["serve", "--page", page]);
    assert.deepEqual([run.status, run.stderr], [1, `walk-view: --page must be an http URL on localhost or 127.0.0.1, not ${page}\n`]);
  }
});

// Another origin on this host, keeping the path of every request it gets.
async function foreignOrigin(t) {
  const asked = [];
  const port = await listen(t, (request, response) => {
    asked.push(request.url);
    if (request.url === "/worker.js") {
      // A service worker that answers every page load itself, asking the network nothing.
      return response.writeHead(200, { "content-type": "text/javascript" }).end(
        `oninstall = () => skipWaiting();
onfetch = (event) => event.respondWith(new Response("<title>outside</title>", { headers: { "content-type": "text/html" } }));`,
      );
    }
    const register = `<title>outside</title><script>navigator.serviceWorker.register("/worker.js").then(() => navigator.serviceWorker.ready).then(() => (document.title = "registered"));</script>`;
    response.writeHead(200, { "content-type": "text/html" }).end(request.url === "/register" ? register : "<title>outside</title>");
  });
  return { url: `http://localhost:${port}/`, asked };
}

const press = (viewer, y) => {
  viewer.send({ type: "mouse", n: 1, event: "down", x: 100, y, button: "left", buttons: 1, clicks: 1 });
  viewer.send({ type: "mouse", n: 2, event: "up", x: 100, y, button: "left", clicks: 1 });
};

test("a page's preloads of another origin fetch nothing, and its links to them stay refused", async (t) => {
  const foreign = await foreignOrigin(t);
  const links = ["prerendered", "prefetched", "linked"];
  const rules = (kind, path) => ({ [kind]: [{ source: "list", urls: [`${foreign.url}${path}`], eagerness: "immediate" }] });
  const site = await fixture(t, {
    "/": shell(`${links.map((path) => `<a href="${foreign.url}${path}">${path}</a>`).join("")}
<script type=speculationrules>${JSON.stringify({ ...rules("prerender", "prerendered"), ...rules("prefetch", "prefetched") })}</script>
<link rel=prefetch href="${foreign.url}linked">`),
  });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  await sleep(1500);
  // A <link rel=prefetch> is a fetch like an image's, which may be made; no document comes of it.
  assert.deepEqual(foreign.asked.filter((path) => path !== "/linked"), []);
  for (const [i] of links.entries()) {
    press(viewer, 20 + 40 * i);
    assert.equal((await viewer.next("notice")).text, "That page is not part of this walk.", links[i]);
  }
  viewer.send({ type: "ping" });
  await viewer.next("pong");
  assert.ok(!viewer.messages.some((m) => m.title === "outside"), "a document of another origin was shown");
});

test("a frame of another origin in the first page the browser opens is never fetched", async (t) => {
  const foreign = await foreignOrigin(t);
  const site = await fixture(t, { "/": shell(`<iframe src="${foreign.url}frame"></iframe>`) });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view);
  // The refusal's notice may come before this viewer does, so only the fetch is looked for.
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  await sleep(1500);
  assert.deepEqual(foreign.asked, []);
});

test("a service worker another origin left in the profile serves no document", async (t) => {
  const foreign = await foreignOrigin(t);
  const home = tempDir("walk-view-worker");
  // A view of that origin, on the same profile, registers it.
  const first = await startView(t, { page: `${foreign.url}register`, env: { HOME: home } });
  await (await watch(first)).next("state", (s) => s.title === "registered");
  first.child.kill("SIGTERM");
  await first.exited;

  const site = await fixture(t, {
    "/": shell(""),
    "/framed": shell(`<a href="${foreign.url}link">away</a><iframe src="${foreign.url}frame"></iframe>`),
  });
  const view = await startView(t, { page: site.url, env: { HOME: home } });
  const viewer = await watch(view);
  const refused = async (what) => assert.equal((await viewer.next("notice")).text, "That page is not part of this walk.", what);
  // A notice reaches only a viewer already there, so the frame loads once this one is watching.
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  viewer.send({ type: "go", url: "/framed" });
  await refused("the frame");
  await viewer.next("state", (s) => s.url === `${site.url}framed` && !s.loading);
  press(viewer, 20);
  await refused("the link");
  assert.ok(!viewer.messages.some((m) => m.title === "outside"), "a document of another origin was shown");
});

// Each press changes the page's colour, so a still follows it, and the title says where it landed.
const repainting = shell(
  "",
  `<style>body{height:100vh}</style><script>
let count = 0;
onmousedown = (event) => {
  document.body.style.background = "hsl(" + count * 47 + " 90% 50%)";
  document.title = [Math.round(event.clientX), Math.round(event.clientY), ++count].join(" ");
};
</script>`,
);

test("a press made while a still is taken lands where it was made, at a scale above 1", async (t) => {
  const site = await fixture(t, { "/": repainting });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view, { width: 390, height: 700, scale: 3, touch: true });
  await viewer.picture((p) => p.kind === sharp);
  const landed = [];
  // The still begins 350 ms after the last new picture: presses are made across that moment.
  for (let count = 1; count <= 25; count++) {
    await sleep(320 + count * 8);
    viewer.send({ type: "mouse", n: 2 * count - 1, event: "down", x: 120, y: 150, button: "left", buttons: 1, clicks: 1 });
    viewer.send({ type: "mouse", n: 2 * count, event: "up", x: 120, y: 150, button: "left", buttons: 0, clicks: 1 });
    landed.push((await viewer.next("state", (s) => s.title.endsWith(` ${count}`))).title);
  }
  assert.deepEqual(
    landed,
    landed.map((_, i) => `120 150 ${i + 1}`),
  );
});

// The frame answeringLate makes to look zoomed, by the byte added after the JPEG's own end.
const zoomed = (picture) => picture.jpeg.at(-1) === 0;

// A Chrome that answers late: the real one, behind a relay of its DevTools protocol that holds back
// the answers `late` names, by an input's type or a command's method, for that many milliseconds.
// With `zoomedFirst`, the screencast's first frame after a still has a byte more than the page at
// rest, as a frame drawn at the still's scale differs from it, and the right one follows it.
// With `straggler`, the last frame from before the still comes again 100 ms after that restart.
function answeringLate(late, { zoomedFirst = false, straggler = false } = {}) {
  const file = join(tempDir("walk-view-late"), "chrome.mjs");
  const ws = new URL("../../servers/node_modules/ws/wrapper.mjs", import.meta.url);
  writeFileSync(
    file,
    `#!${process.execPath}
import { spawn } from "node:child_process";
import WebSocket, { WebSocketServer } from ${JSON.stringify(ws.href)};
const chrome = spawn(${JSON.stringify(chromePath())}, process.argv.slice(2), { stdio: ["ignore", "ignore", "pipe", 3, 4] });
chrome.once("exit", () => process.exit(0));
process.on("SIGTERM", () => chrome.kill("SIGTERM"));
let log = "";
chrome.stderr.on("data", function find(chunk) {
  const found = /DevTools listening on (ws:\\/\\/\\S+)/.exec((log += chunk));
  if (!found) return;
  chrome.stderr.off("data", find).resume();
  const server = new WebSocketServer({ host: "127.0.0.1", port: 0 }, () =>
    process.stderr.write("DevTools listening on ws://127.0.0.1:" + server.address().port + "/\\n"),
  );
  server.on("connection", (near) => {
    const far = new WebSocket(found[1], { maxPayload: 0, perMessageDeflate: false });
    const opened = new Promise((done) => far.once("open", done));
    const late = new Map(Object.entries(${JSON.stringify(late)}));
    const held = new Map();
    let captured = false;
    let restarted = false;
    let before;
    near.on("message", async (data) => {
      const { id, method, params } = JSON.parse(data);
      captured ||= method === "Page.captureScreenshot";
      if (captured && method === "Page.startScreencast") {
        restarted = ${zoomedFirst};
        if (${straggler} && before) {
          const frame = before;
          before = null;
          setTimeout(() => near.send(frame), 100);
        }
      }
      const ms = late.get(params?.type ?? method);
      if (ms) held.set(id, ms);
      await opened;
      far.send(String(data));
    });
    far.on("message", (data) => {
      const send = () => near.send(String(data));
      const { id, method, params, sessionId } = JSON.parse(data);
      const ms = id === undefined ? late.get(method) : held.get(id);
      held.delete(id);
      if (ms === "never") return;
      if (!captured && method === "Page.screencastFrame") before = String(data);
      if (restarted && method === "Page.screencastFrame") {
        restarted = false;
        const zoomed = Buffer.concat([Buffer.from(params.data, "base64"), Buffer.alloc(1)]).toString("base64");
        setTimeout(() => near.send(JSON.stringify({ method, params: { ...params, data: zoomed }, sessionId })), ms ?? 0);
        setTimeout(send, (ms ?? 0) + 20);
      } else if (ms) setTimeout(send, ms);
      else send();
    });
  });
});
`,
    { mode: 0o755 },
  );
  return file;
}

test("a press's picture that comes before the browser's answer is named for the press", async (t) => {
  const site = await fixture(t, { "/": repainting });
  const view = await startView(t, { page: site.url, env: { TEAM_CHROME: answeringLate({ mousePressed: 1000 }) } });
  const viewer = await watch(view, { width: 800, height: 600, scale: 1, touch: false });
  await viewer.picture((p) => p.kind === sharp);
  await sleep(500);
  viewer.send({ type: "mouse", n: 1, event: "down", x: 120, y: 150, button: "left", buttons: 1, clicks: 1 });
  viewer.send({ type: "mouse", n: 2, event: "up", x: 120, y: 150, button: "left", buttons: 0, clicks: 1 });
  // A moving one: the sharp still comes long after on a slow browser.
  await viewer.picture((p) => p.kind === moving && p.input >= 1);
});

// A frame reaches the process some time after the browser has drawn it.
test("a picture drawn before a press is not named for it", async (t) => {
  const site = await fixture(t, { "/": busy });
  const view = await startView(t, { page: site.url, env: { TEAM_CHROME: answeringLate({ "Page.screencastFrame": 1500 }) } });
  const viewer = await watch(view, { width: 800, height: 600, scale: 1, touch: false });
  await viewer.picture((p) => p.kind === moving);
  for (let press = 0; press < 3; press++) {
    await sleep(1000 + press * 300);
    const pressed = Date.now();
    viewer.send({ type: "mouse", n: 2 * press + 1, event: "down", x: 120, y: 150, button: "left", buttons: 1, clicks: 1 });
    viewer.send({ type: "mouse", n: 2 * press + 2, event: "up", x: 120, y: 150, button: "left", buttons: 0, clicks: 1 });
    // A moving one: a sharp still is taken when it is asked for, and comes at once.
    await viewer.picture((p) => p.kind === moving && p.input >= 2 * press + 1);
    assert.ok(Date.now() - pressed >= 1400, `a picture named press ${press + 1} ${Date.now() - pressed} ms after it`);
  }
});

test("at a scale of 1 a press does not wait for a still that is being taken", async (t) => {
  const site = await fixture(t, { "/": repainting });
  const view = await startView(t, { page: site.url, env: { TEAM_CHROME: answeringLate({ "Page.captureScreenshot": "never" }) } });
  const viewer = await watch(view, { width: 800, height: 600, scale: 1, touch: false });
  await viewer.picture((p) => p.kind === moving);
  // The still has begun 350 ms after that picture, and is never answered.
  await sleep(1000);
  viewer.send({ type: "mouse", n: 1, event: "down", x: 120, y: 150, button: "left", buttons: 1, clicks: 1 });
  await viewer.next("state", (s) => s.title === "120 150 1");
  // The press has arrived before the view gave the still up, which it says.
  assert.doesNotMatch(view.output(), /no answer/);
});

// The first pictures of a new size may still show the old one's layout, which the view would stretch.
test("after a size change every picture has the shape of the size it names", async (t) => {
  const site = await fixture(t, { "/": busy });
  const view = await startView(t, { page: site.url });
  const tablet = { width: 768, height: 940, scale: 2, touch: true };
  const desktop = { width: 1920, height: 1080, scale: 1, touch: false };
  const viewer = await watch(view, tablet);
  for (const size of [desktop, tablet, desktop, tablet, desktop, tablet]) {
    viewer.send({ type: "size", ...size });
    await viewer.picture((p) => p.width === size.width && p.kind === moving);
    await sleep(1000);
  }
  const misshapen = viewer.pictures
    .map((p) => ({ said: [p.width, p.height], jpeg: jpegSize(p.jpeg) }))
    .filter(({ said: [width, height], jpeg }) => Math.abs(jpeg[0] / jpeg[1] - width / height) > 0.02)
    .map(({ said, jpeg }) => `${jpeg.join("x")} said to be ${said.join("x")}`);
  assert.deepEqual(misshapen, []);
});

// Restarted after a still, the screencast may first send a frame at the still's scale and put it
// right at once, and a loaded host delivers both long after the restart.
test("a zoomed frame that comes late after a still is not shown", async (t) => {
  const site = await fixture(t, { "/": shell("<h1>Still</h1>") });
  const view = await startView(t, { page: site.url, env: { TEAM_CHROME: answeringLate({ "Page.screencastFrame": 600 }, { zoomedFirst: true }) } });
  const viewer = await watch(view, { width: 390, height: 700, scale: 2, touch: false });
  await viewer.picture((p) => p.kind === sharp);
  // The page may paint its last after the screencast's first frame, which makes one more picture
  // and its still, so they are not counted: they end, and none of them is zoomed.
  await until(
    async () => {
      const seen = viewer.pictures.length;
      await sleep(3000);
      return viewer.pictures.length === seen;
    },
    30_000,
    () => "pictures kept coming from a page at rest",
  );
  assert.deepEqual(viewer.pictures.filter(zoomed).map((p) => p.kind), []);
});

// The browser draws a frame before it has encoded it, so one drawn before a still can come after the
// screencast is restarted.
test("a frame from before a still that comes after the restart does not end the hold on the restart's frames", async (t) => {
  const site = await fixture(t, { "/": shell("<h1>Still</h1>") });
  const env = { TEAM_CHROME: answeringLate({ "Page.screencastFrame": 600 }, { zoomedFirst: true, straggler: true }) };
  const view = await startView(t, { page: site.url, env });
  const viewer = await watch(view, { width: 390, height: 700, scale: 2, touch: false });
  await viewer.picture((p) => p.kind === sharp);
  await sleep(3000);
  assert.deepEqual(viewer.pictures.filter(zoomed).map((p) => p.kind), []);
});

// A blinking caret would set off a blurry picture and a sharp one again and again. The page
// replaces the style sheets it has adopted, as one of its own may.
test("a page at rest with a field focused sends nothing more", async (t) => {
  const site = await fixture(t, { "/": shell("<input autofocus><div id=host></div>", "<script>onload=()=>(document.adoptedStyleSheets=[],host).attachShadow({mode:'open'}).innerHTML='<input>'</script>") });
  const view = await startView(t, { page: site.url });
  const viewer = await watch(view, { width: 390, height: 700, scale: 3, touch: true });
  await viewer.picture((p) => p.kind === sharp);
  // The field in the page, then the one in a shadow tree of its own.
  for (const [n, y] of [[1, 20], [3, 60]]) {
    viewer.send({ type: "touch", n, event: "start", points: [{ id: 0, x: 100, y }] });
    viewer.send({ type: "touch", n: n + 1, event: "end" });
    // The tap's still, however long the browser takes over it, and any picture that trails it;
    // then nothing for longer than a caret takes to blink and a still to follow.
    await viewer.picture((p) => p.kind === sharp && p.input >= n);
    await until(
      async () => {
        const seen = viewer.pictures.length;
        await sleep(4000);
        return viewer.pictures.length === seen;
      },
      30_000,
      () => `pictures kept coming with the field at ${y} focused`,
    );
  }
});

test("downloads are denied", async (t) => {
  const site = await fixture(t, { "/": shell("<a href=/file download=walk.txt>save</a>"), "/file": "saved" });
  const home = tempDir("walk-view-download");
  const view = await startView(t, { page: site.url, env: { HOME: home } });
  const viewer = await watch(view);
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  press(viewer, 20);
  await sleep(2000);
  assert.equal(existsSync(join(home, "Downloads", "walk.txt")), false);
});

test("of the pictures that wait for an acknowledgement, the newest is sent", async (t) => {
  const site = await fixture(t, {
    "/": shell(`<button onclick="document.body.style.background = 'black'">dark</button>`),
  });
  const view = await startView(t, { page: site.url });
  const viewer = await connect(view);
  viewer.ackAll = false;
  viewer.hello();
  // The page at rest: a moving picture and its still are on their way.
  await viewer.picture((p) => p.number === 2);
  press(viewer, 20);
  await sleep(1500);
  assert.equal(viewer.pictures.length, 2);
  viewer.send({ type: "ack", number: 2 });
  const waited = await viewer.picture((p) => p.number === 3);
  assert.equal(waited.kind, sharp);
  assert.equal(waited.input, 2);
  await sleep(1000);
  assert.equal(viewer.pictures.length, 3);
});

test("no document of another origin is loaded, and the browser keeps one tab", async (t) => {
  const outside = [];
  const other = await listen(t, (request, response) => {
    outside.push(request.url);
    response.writeHead(200, { "content-type": "text/html" }).end("<title>outside</title>");
  });
  const foreign = `http://localhost:${other}/`;
  const pages = {
    "/": shell(""),
    "/framed": shell(`<a href="${foreign}link">away</a><a href="/redirect">on</a><a href="${foreign}tab" target=_blank>tab</a>
<a href="/next" target=_blank>own tab</a><iframe src="${foreign}frame"></iframe>`),
  };
  const port = await listen(t, (request, response) => {
    if (request.url === "/redirect") return response.writeHead(302, { location: `${foreign}redirected` }).end();
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(pages[request.url] ?? "<title>next</title>");
  });
  const url = `http://127.0.0.1:${port}/`;
  const browserPort = await freePort();
  const view = await startView(t, { page: url, env: { WALK_VIEW_BROWSER_PORT: String(browserPort) } });
  const viewer = await watch(view);
  await viewer.next("state", (s) => s.title === "start" && !s.loading);
  const tabs = async () => (await (await fetch(`http://127.0.0.1:${browserPort}/json/list`)).json()).filter((target) => target.type === "page").map((target) => target.url);
  const refused = async () => assert.equal((await viewer.next("notice")).text, "That page is not part of this walk.");
  // A notice reaches only a viewer already there, so the frame loads once this one is watching.
  viewer.send({ type: "go", url: "/framed" });
  await refused(); // the frame
  await viewer.next("state", (s) => s.url === `${url}framed` && !s.loading);

  let n = 0;
  const press = (y) => {
    viewer.send({ type: "mouse", n: ++n, event: "down", x: 100, y, button: "left", buttons: 1, clicks: 1 });
    viewer.send({ type: "mouse", n: ++n, event: "up", x: 100, y, button: "left", clicks: 1 });
  };
  press(20);
  await refused();
  press(60);
  await refused();
  viewer.send({ type: "go", url: `${foreign}typed` });
  await refused();
  press(100);
  press(140);
  await sleep(1000);
  assert.deepEqual(outside, []);
  // A press can open its tab well after that on a loaded host, and the close takes a moment more.
  let since = Date.now();
  await until(
    async () => {
      if ((await tabs()).length > 1) since = Date.now();
      return Date.now() - since > 3000;
    },
    20_000,
    () => "a second tab stayed open",
  );
  assert.deepEqual(await tabs(), [`${url}framed`]);
  // Still watched.
  viewer.send({ type: "go", url: "/next" });
  await viewer.next("state", (s) => s.title === "next" && s.url === `${url}next` && !s.loading);
});
