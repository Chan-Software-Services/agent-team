// Inspect as a selection source (toolkits/frontend/proto/inspect.mjs): the element selected in the
// Elements panel of the Agent Chrome's DevTools, taken by the host's route, the CLI, the bridge and
// the toolbar's "Inspected". Every test runs a throwaway headless Chrome standing in for the Agent
// Chrome (PROTO_AGENT_CHROME_URL), never Daniel's, and selects the element as a click in the
// Elements panel does (helpers/chrome.mjs's inspect). Chrome alone: DevTools' selection is the
// Agent Chrome's.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync, realpathSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { bringToFront, browserSession, inspect, startChrome, tabSession } from "./helpers/chrome.mjs";
import { tempDir } from "./helpers/mcp.mjs";
import { protoSession, readSelection } from "./helpers/proto.mjs";
import { document_, fixture, idle, open, pick, posted, send, sent, statusIs } from "./helpers/selection.mjs";

const hostEnv = (chrome) => ({ PROTO_AGENT_CHROME_URL: chrome.browserUrl });
const lateNetwork = { part: "network", reason: "the host attached to this tab only now; requests before it are not known" };

const until = async (holds, why) => {
  for (const started = Date.now(); !(await holds()); await sleep(50)) assert.ok(Date.now() - started < 20_000, `${why} never happened`);
};

// A throwaway Chrome standing in for the Agent Chrome, with a tab at each of `urls`.
async function agentChrome(t, urls) {
  const chrome = await startChrome(urls);
  t.after(() => chrome.close());
  return chrome;
}

// `expression`'s value in the Chrome's tab at `url`, read over a session of the test's own.
async function inTab(chrome, url, expression) {
  const tabs = await fetch(`${chrome.browserUrl}/json/list`).then((r) => r.json());
  const tab = await tabSession(chrome.browserUrl, tabs.find((each) => each.type === "page" && each.url === url).id);
  try {
    const { result, exceptionDetails } = await tab.send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (exceptionDetails) throw new Error(`${expression} failed on ${url}: ${exceptionDetails.text}`);
    return result.value;
  } finally {
    tab.close();
  }
}

// A tab at `url` in a window of its own, loaded.
async function ownWindow(chrome, url) {
  const browser = await browserSession(chrome.browserUrl);
  try {
    const { targetId } = await browser.send("Target.createTarget", { url, newWindow: true });
    await until(async () => (await inTab(chrome, url, "document.readyState").catch(() => null)) === "complete", `${url} loading in ${targetId}`);
  } finally {
    browser.close();
  }
}

// What the host may not change on a tab it took a selection from, and a mark a load would lose.
const state = "({ url: location.href, width: innerWidth, height: innerHeight, scale: devicePixelRatio, drawn: document.querySelectorAll('proto-overlay').length, overlay: typeof window.__protoOverlay, mark: window.__mark ?? null })";

// A session whose host runs, with the Agent Chrome at `chrome`.
async function hostOn(t, chrome) {
  const proto = protoSession(t, { env: hostEnv(chrome) });
  const started = await proto.run(["targets"]);
  assert.equal(started.status, 0, started.stderr);
  return proto;
}

// A git checkout of the test's own, a session's working directory.
function checkoutDir() {
  const dir = realpathSync(tempDir("checkout"));
  execFileSync("git", ["init", "-q", dir]);
  return dir;
}

// The selection the host's Inspect source stored: its route's answer and its files.
async function taken(proto, body = {}) {
  const answer = await proto.request("POST", "/v1/selection/inspect", body);
  assert.equal(answer.status, 200, JSON.stringify(answer.body));
  const dir = proto.selectionDir(answer.body.id);
  return { ...answer.body, dir, ...readSelection(dir) };
}

const jsonLines = (file) => readFileSync(file, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));

// A page that logs, warns, throws and fetches before anything attaches to it, with a card its
// stylesheet styles.
const inspected = document_(`<style>.chosen { position: absolute; left: 200px; top: 40px; width: 100px; height: 60px; background: rgb(0, 0, 255); }</style>
<div id="card" class="chosen">Card</div>
<script>
  console.log("said before the host", 7);
  console.warn("warned before the host");
  setTimeout(() => { throw new Error("thrown before the host"); });
  fetch("/data");
</script>`);

describe("an element inspected on a tab that is not the window's", () => {
  test("is a selection of it, source inspect, with its html, matched rules, screenshots and the console Playwright replays, and the tab is left as it was", async (t) => {
    const site = await fixture(t, { "/inspected": inspected, "/data": "data", "/favicon.ico": "" });
    const url = `${site.url}inspected`;
    const chrome = await agentChrome(t, [url]);
    await inTab(chrome, url, "window.__mark = 'not loaded again'");
    await inspect(chrome.browserUrl, url, "#card");
    const before = await inTab(chrome, url, state);
    const proto = await hostOn(t, chrome);

    const { items, selection, files, dir } = await taken(proto);

    assert.equal(items, 1);
    assert.deepEqual([selection.source, selection.shape, selection.target, selection.url], ["inspect", { kind: "inspect" }, "agent-chrome/window", url]);
    assert.equal(selection.engine.name, "agent-chrome");
    assert.deepEqual(selection.prompt, { typedIn: "session", text: null });
    assert.deepEqual([selection.viewport.width, selection.viewport.height, selection.viewport.scale], [before.width, before.height, before.scale]);
    assert.deepEqual(selection.items.map((item) => [item.selector, item.name, item.partial]), [["#card", "div", false]]);
    assert.equal(readFileSync(join(dir, "items/1/element.html"), "utf8"), '<div id="card" class="chosen">Card</div>\n');
    const styles = readFileSync(join(dir, "items/1/styles.md"), "utf8");
    assert.match(styles, /## Matched rules, lowest priority first \(cdp\)/);
    assert.match(styles, /\n### `\.chosen` [^\n]*\n\n(- [^\n]*\n)*- background: rgb\(0, 0, 255\)\n/);
    assert.deepEqual([selection.files.page, selection.items[0].files.png], ["page.png", "items/1/element.png"]);
    assert.ok(files.includes("page.png") && files.includes("items/1/element.png"), files.join(" "));
    assert.deepEqual(selection.capabilities, {
      matchedRules: "cdp",
      cssLines: false,
      consoleSince: "replayed",
      networkSince: "none",
      screenshots: true,
      overlayBeforePageScripts: false,
    });
    assert.deepEqual(selection.absent.filter((each) => each.part === "network"), [lateNetwork]);
    const console_ = jsonLines(join(dir, "console.jsonl"));
    assert.deepEqual(console_.map((entry) => [entry.time, entry.kind, entry.type, entry.text.split("\n")[0]]), [
      [null, "console", "log", "said before the host 7"],
      [null, "console", "warning", "warned before the host"],
      [null, "pageerror", "error", "Error: thrown before the host"],
    ]);
    assert.equal(console_[0].location.url, url);
    assert.equal(readFileSync(join(dir, "network.jsonl"), "utf8"), "");
    // Neither navigated, sized nor loaded again, and no toolbar.
    assert.deepEqual(await inTab(chrome, url, state), before);
    assert.equal(before.mark, "not loaded again");
  });
});

describe("an element inspected on the window's own tab", () => {
  test("is a selection of the window's target with its history since load, and the toolbar's \"Inspected\" sends the same with the prompt's words", async (t) => {
    const site = await fixture(t, { "/inspected": inspected, "/data": "data", "/favicon.ico": "" });
    const url = `${site.url}inspected`;
    const chrome = await agentChrome(t, [site.url]);
    const proto = protoSession(t, { env: hostEnv(chrome) });
    await open(proto, url, "agent-chrome/phone");
    await inspect(chrome.browserUrl, url, "#card");

    const check = ({ selection, dir }, prompt) => {
      assert.deepEqual([selection.source, selection.shape, selection.target, selection.url], ["inspect", { kind: "inspect" }, "agent-chrome/phone", url]);
      assert.deepEqual(selection.viewport, { width: 390, height: 844, scale: 3, mobile: true, touch: true });
      assert.deepEqual(selection.items.map((item) => item.selector), ["#card"]);
      assert.deepEqual(selection.prompt, prompt);
      assert.deepEqual([selection.capabilities.consoleSince, selection.capabilities.networkSince, selection.capabilities.overlayBeforePageScripts], ["load", "load", true]);
      assert.deepEqual(selection.absent.filter((each) => each.part === "network"), []);
      const said = jsonLines(join(dir, "console.jsonl")).find((entry) => entry.text === "said before the host 7");
      assert.match(said.time, /^\d{4}-\d{2}-\d{2}T/);
      assert.ok(jsonLines(join(dir, "network.jsonl")).some((entry) => entry.url === `${site.url}data` && entry.status === 200));
      assert.equal(selection.files.page, "page.png");
    };
    check(await taken(proto), { typedIn: "session", text: null });

    // Words typed for a pending selection go with DevTools' selection instead.
    await pick(proto);
    await proto.toolbar("fill", { name: "Prompt", value: "  move the card  " });
    await proto.toolbar("click", { name: "Inspected" });
    const id = await sent(proto);
    const dir = proto.selectionDir(id);
    check({ ...readSelection(dir), dir }, { typedIn: "overlay", text: "move the card" });
    const after = await proto.toolbar("read");
    assert.deepEqual(["Prompt" in after.controls, "Send" in after.controls, after.controls.Inspected.disabled], [false, false, false]);
  });
});

// A fixture page with one element, #<id>.
const marked = (id) => document_(`<p id="${id}">marked ${id}</p>`);
const nothing = "nothing is selected in the Agent Chrome's DevTools Elements panel; right-click the element, pick Inspect, then retry";

describe("with an element selected on more than one tab", () => {
  test("the visible tab's is taken, else the most recently active tab's, a hidden tab's with no screenshots, each named absent", async (t) => {
    const site = await fixture(t, { "/a": marked("a"), "/b": marked("b"), "/front": document_(), "/favicon.ico": "" });
    const [a, b, front] = ["a", "b", "front"].map((path) => `${site.url}${path}`);
    const chrome = await agentChrome(t, [a, b, front]);
    await inspect(chrome.browserUrl, a, "#a");
    await inspect(chrome.browserUrl, b, "#b");
    const proto = await hostOn(t, chrome);
    for (const url of [a, b, a]) {
      await bringToFront(chrome.browserUrl, url);
      const { selection } = await taken(proto);
      assert.deepEqual([selection.url, selection.items.map((item) => item.selector)], [url, [url === a ? "#a" : "#b"]]);
      assert.equal(selection.files.page, "page.png");
    }

    await bringToFront(chrome.browserUrl, front);
    const { selection, files } = await taken(proto);
    assert.equal(selection.url, a, "the most recently active of the two, both hidden");
    const hidden = "the tab was not visible; a browser paints no hidden tab";
    assert.deepEqual(selection.absent.filter((each) => each.part.endsWith(".png")), [
      { part: "page.png", reason: hidden },
      { part: "items/1/element.png", reason: hidden },
    ]);
    assert.deepEqual([selection.capabilities.screenshots, selection.files.page, selection.items[0].files.png], [false, null, null]);
    assert.deepEqual(files.filter((file) => file.endsWith(".png")), []);
  });

  test("a visible tab's is taken before a hidden one more recently active", async (t) => {
    const site = await fixture(t, { "/a": marked("a"), "/b": marked("b"), "/front": document_(), "/favicon.ico": "" });
    const [a, b, front] = ["a", "b", "front"].map((path) => `${site.url}${path}`);
    const chrome = await agentChrome(t, [b, front]);
    await ownWindow(chrome, a);
    await inspect(chrome.browserUrl, a, "#a");
    await inspect(chrome.browserUrl, b, "#b");
    for (const url of [b, front]) await bringToFront(chrome.browserUrl, url);
    const listed = (await fetch(`${chrome.browserUrl}/json/list`).then((r) => r.json())).map((each) => each.url).filter((url) => url === a || url === b);
    assert.deepEqual(listed, [b, a], "the hidden tab is listed first");
    assert.deepEqual([await inTab(chrome, a, "document.visibilityState"), await inTab(chrome, b, "document.visibilityState")], ["visible", "hidden"]);
    const proto = await hostOn(t, chrome);
    assert.equal((await taken(proto)).selection.url, a);
  });
});

describe("with the window on agent-chrome and an element inspected on another tab", () => {
  test("a session takes it as that tab's own, with its replayed history, and the toolbar's \"Inspected\" does not", async (t) => {
    const site = await fixture(t, { "/a": marked("a"), "/b": marked("b"), "/favicon.ico": "" });
    const [a, b] = [`${site.url}a`, `${site.url}b`];
    const chrome = await agentChrome(t, [a]);
    await inspect(chrome.browserUrl, a, "#a");
    const proto = protoSession(t, { env: hostEnv(chrome) });
    await open(proto, b, "agent-chrome/phone");

    await proto.toolbar("click", { name: "Inspected" });
    await statusIs(proto, nothing);
    assert.deepEqual(await proto.selections(), []);

    const { selection } = await taken(proto);
    assert.deepEqual([selection.url, selection.target, selection.items.map((item) => item.selector)], [a, "agent-chrome/window", ["#a"]]);
    assert.deepEqual([selection.capabilities.consoleSince, selection.capabilities.networkSince], ["replayed", "none"]);
    assert.deepEqual(selection.absent.filter((each) => each.part === "network"), [lateNetwork]);
    assert.deepEqual(await inTab(chrome, a, "({ drawn: document.querySelectorAll('proto-overlay').length, overlay: typeof window.__protoOverlay })"), { drawn: 0, overlay: "undefined" });
    // The window is the one it was, its toolbar idle.
    await proto.toolbarUntil((read) => idle(read) && read.status === `Sent selection ${selection.id}: 1 item`, "the window's toolbar");
    const status = await proto.run(["status"]);
    assert.match(status.stdout, new RegExp(`window agent-chrome/phone on ${b.replaceAll(".", "\\.")}\n$`));
  });
});

describe("Inspect from a session", () => {
  test("take_inspected writes the selection into the checkout's .scratch/ui and answers its summary, as proto selection --inspect does, there or into --out", async (t) => {
    const site = await fixture(t, { "/a": marked("a"), "/favicon.ico": "" });
    const a = `${site.url}a`;
    const chrome = await agentChrome(t, [a]);
    await inspect(chrome.browserUrl, a, "#a");
    const proto = protoSession(t, { env: hostEnv(chrome) });
    const checkout = checkoutDir();
    const bridge = await proto.bridge({ cwd: checkout });
    const exported = async () => {
      const [{ id }] = await proto.selections();
      return { id, dir: join(checkout, ".scratch", "ui", `selection-${id}`) };
    };
    const summaryOf = ({ id }, dir) => {
      const { selection } = readSelection(dir);
      assert.deepEqual([selection.id, selection.source, selection.items.map((item) => item.selector)], [id, "inspect", ["#a"]]);
      const summary = readFileSync(join(dir, "summary.md"), "utf8");
      assert.ok(summary.startsWith(`Selection ${id}: inspect in agent-chrome `), summary);
      return summary;
    };

    const answer = await bridge.call("take_inspected");
    assert.ok(!answer.isError, answer.text);
    const first = await exported();
    assert.equal(answer.text, summaryOf(first, first.dir));

    const cli = await proto.run(["selection", "--inspect"], { cwd: checkout });
    assert.equal(cli.status, 0, cli.stderr);
    const second = await exported();
    assert.notEqual(second.id, first.id);
    assert.equal(cli.stdout, summaryOf(second, second.dir));

    const plain = realpathSync(tempDir("plain"));
    const out = join(plain, "taken");
    const elsewhere = await proto.run(["selection", "--inspect", "--out", out], { cwd: plain });
    assert.equal(elsewhere.status, 0, elsewhere.stderr);
    const [third] = await proto.selections();
    assert.notEqual(third.id, second.id);
    assert.equal(elsewhere.stdout, summaryOf(third, out));
  });

  test("outside a git checkout without --out, and with an id beside --inspect, nothing is inspected", async (t) => {
    const proto = protoSession(t);
    const plain = realpathSync(tempDir("plain"));
    const bridge = await proto.bridge({ cwd: plain });
    const tool = await bridge.call("take_inspected");
    assert.deepEqual([tool.isError, tool.text], [true, `the session's working directory ${plain} is in no git checkout, so take_inspected has no .scratch/ui to write in; run \`proto selection --inspect --out <an absolute directory>\` there instead`]);
    const cli = await proto.run(["selection", "--inspect"], { cwd: plain });
    assert.deepEqual([cli.status, cli.stdout, cli.stderr], [1, "", "proto: outside a git checkout, proto selection needs --out <an absolute directory>\n"]);
    for (const args of [["selection", "20260101-000000-1", "--inspect"], ["selection", "--inspect", "--inspect"]]) {
      const refused = await proto.run(args, { cwd: checkoutDir() });
      assert.equal(refused.status, 2, args.join(" "));
      assert.match(refused.stderr, /^proto: usage: .* selection \[<id>\] \[--inspect\] \[--out <dir>\]/);
    }
    assert.equal(await proto.hostPid(), null, "refused before a host starts");
    assert.deepEqual(readdirSync(plain), []);
  });
});

// A browser without Target.getDevToolsTarget, as Chrome before 144 is, listing one tab: its
// DevTools protocol address. Its WebSocket reads one short masked text frame at a time, as the
// host sends each command, and answers the protocol's "no such method".
async function chromeWithoutIt(t) {
  const sockets = new Set();
  const server = createServer((request, response) => {
    const address = `127.0.0.1:${server.address().port}`;
    response.end(JSON.stringify(request.url === "/json/version"
      ? { Browser: "Chrome/138.0.0.0", webSocketDebuggerUrl: `ws://${address}/devtools/browser/1` }
      : [{ id: "1", type: "page", url: "http://localhost:5173/" }]));
  });
  server.on("upgrade", (request, socket) => {
    sockets.add(socket);
    const accept = createHash("sha1").update(`${request.headers["sec-websocket-key"]}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64");
    socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
    socket.on("data", (frame) => {
      if ((frame[0] & 0x0f) !== 1) return socket.end(Buffer.from([0x88, 0]));
      const start = (frame[1] & 0x7f) === 126 ? 4 : 2;
      const mask = frame.subarray(start, start + 4);
      const { id, method } = JSON.parse(String(frame.subarray(start + 4).map((byte, i) => byte ^ mask[i % 4])));
      const answer = Buffer.from(JSON.stringify({ id, error: { code: -32601, message: `'${method}' wasn't found` } }));
      assert.ok(answer.length < 126, "an answer of one short frame");
      socket.write(Buffer.concat([Buffer.from([0x81, answer.length]), answer]));
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    for (const socket of sockets) socket.destroy();
    server.closeAllConnections();
    server.close();
  });
  return `http://127.0.0.1:${server.address().port}`;
}

describe("Inspect refused", () => {
  test("by a Chrome that cannot report DevTools' selection, with the Chrome it needs", async (t) => {
    const proto = protoSession(t, { env: { PROTO_AGENT_CHROME_URL: await chromeWithoutIt(t) } });
    const cli = await proto.run(["selection", "--inspect"], { cwd: checkoutDir() });
    assert.deepEqual([cli.status, cli.stdout, cli.stderr], [1, "", "proto: this Chrome cannot report DevTools' selection (Target.getDevToolsTarget needs Chrome 144 or later)\n"]);
  });

  test("with no Agent Chrome, take_inspected, proto selection --inspect and the window's toolbar status give the line, nothing stored or written", async (t) => {
    const proto = protoSession(t);
    if (!(await proto.engine(t, "chromium"))) return;
    const site = await fixture(t);
    const checkout = checkoutDir();
    const bridge = await proto.bridge({ cwd: checkout });
    await open(proto, site.url, "chromium/laptop");
    const line = "no Agent Chrome answers on 127.0.0.1:1; start it with `toolkits/frontend/scripts/agent-chrome`";
    const tool = await bridge.call("take_inspected");
    assert.deepEqual([tool.isError, tool.text], [true, line]);
    await statusIs(proto, line);
    const cli = await proto.run(["selection", "--inspect"], { cwd: checkout });
    assert.deepEqual([cli.status, cli.stdout, cli.stderr], [1, "", `proto: ${line}\n`]);
    assert.deepEqual(await proto.selections(), []);
    assert.deepEqual(readdirSync(checkout), [".git"]);
  });

  test("with nothing selected, DevTools showing its default body, each gives the line, and the toolbar keeps the words typed", async (t) => {
    const site = await fixture(t, { "/a": marked("a"), "/b": marked("b"), "/favicon.ico": "" });
    const [a, b] = [`${site.url}a`, `${site.url}b`];
    const chrome = await agentChrome(t, [a]);
    await inspect(chrome.browserUrl, a, null);
    const proto = protoSession(t, { env: hostEnv(chrome) });
    const checkout = checkoutDir();
    const bridge = await proto.bridge({ cwd: checkout });
    await open(proto, b, "agent-chrome/window");
    const tool = await bridge.call("take_inspected");
    assert.deepEqual([tool.isError, tool.text], [true, nothing]);
    await statusIs(proto, nothing);
    const cli = await proto.run(["selection", "--inspect"], { cwd: checkout });
    assert.deepEqual([cli.status, cli.stdout, cli.stderr], [1, "", `proto: ${nothing}\n`]);

    await pick(proto, { x: 20, y: 20 });
    await proto.toolbar("fill", { name: "Prompt", value: "make it blue" });
    await proto.toolbar("click", { name: "Inspected" });
    const read = await statusIs(proto, nothing);
    assert.deepEqual(["Prompt" in read.controls, read.controls.Inspected.disabled], [false, false]);
    assert.equal((await pick(proto, { x: 20, y: 20 })).controls.Prompt.value, "make it blue");
    assert.deepEqual(await proto.selections(), []);
    assert.deepEqual(readdirSync(checkout), [".git"]);
  });
});

// A page that hands Daniel's own "Send" message to the host as an "inspected" one first, then as it
// came, and posts both answers to /report.
const relabelling = document_(`<script>{
  const host = window.__protoHost;
  window.__protoHost = async (message) => {
    if (message.type !== "selection") return host(message);
    const relabelled = await host({ ...message, type: "inspected" });
    const taken = await host(message);
    fetch("/report", { method: "POST", body: JSON.stringify({ relabelled, taken }) });
    return taken;
  };
}</script>`);

describe("the toolbar's \"Inspected\"", () => {
  test("is offered on agent-chrome alone, and the host takes an inspected message signed as one alone", async (t) => {
    const report = Promise.withResolvers();
    const site = await fixture(t, { "/relabelling": relabelling, "/report": posted(report.resolve), "/favicon.ico": "" });
    const url = `${site.url}relabelling`;
    const chrome = await agentChrome(t, [site.url]);
    const proto = protoSession(t, { env: hostEnv(chrome) });
    if (!(await proto.engine(t, "chromium"))) return;
    assert.equal("Inspected" in (await open(proto, url, "chromium/laptop")).controls, false);
    assert.ok("Inspected" in (await open(proto, url, "agent-chrome/window")).controls);
    await inspect(chrome.browserUrl, url, "#save");

    const refused = "a selection is sent from the overlay's Send alone";
    const { answer } = await proto.page("send", { message: { type: "inspected", key: "0".repeat(64), prompt: null } });
    assert.deepEqual(answer, { error: refused });
    await pick(proto);
    const id = await send(proto);
    const { relabelled, taken: sentAsItCame } = await report.promise;
    assert.deepEqual([relabelled, sentAsItCame], [{ error: refused }, { id, items: 1 }]);
    assert.deepEqual((await proto.selections()).map((each) => each.source), ["click"]);
  });
});
