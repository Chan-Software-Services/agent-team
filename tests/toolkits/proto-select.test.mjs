// A selection made in the prototyping window (toolkits/frontend/proto): "Click", a pointer click on
// an element and "Send" in the overlay, driven as Daniel does through the host's test seams
// (POST /v1/test/toolbar and /v1/test/pointer, the window's own mouse), the host headless in a
// runtime directory of each test's own (helpers/proto.mjs), against a fixture site on 127.0.0.1. It
// checks the payload each Send stores, against selection.v1.schema.json, and each of its files; that
// no page's script can send one; what a collection refuses and survives; the store's limits; and
// `proto selections` and `proto selection`. The page-side signer is checked on its own, and the
// toolbar seam's filling and reading on a stand-in toolbar. Every engine the machine has runs; under
// CI=true a missing one fails, elsewhere it skips with its reason.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createHmac, randomBytes } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { dirname, join } from "node:path";
import { describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { isDeepStrictEqual } from "node:util";
import { startChrome } from "./helpers/chrome.mjs";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { owned } from "./helpers/process.mjs";
import { pngPixel, pngSize, protoSession, readSelection } from "./helpers/proto.mjs";
import { presets } from "../../toolkits/frontend/proto/catalogue.mjs";
import { collect } from "../../toolkits/frontend/proto/collector.mjs";
import { launchedDriver } from "../../toolkits/frontend/proto/launched.mjs";
import { toolbarAction } from "../../toolkits/frontend/proto/overlay-page.mjs";
import { playwright } from "../../toolkits/frontend/proto/playwright.mjs";
import { checkoutPath } from "../../toolkits/frontend/proto/summary.mjs";

// Playwright in this process finds the browsers where the host does (helpers/proto.mjs).
if (process.env.PROTO_BROWSERS_PATH) process.env.PLAYWRIGHT_BROWSERS_PATH = process.env.PROTO_BROWSERS_PATH;

const protoDir = join(repoRoot, "toolkits", "frontend", "proto");
const engines = ["chromium", "firefox", "webkit"];

// A fixture page: a solid background, and a solid "Save" button at 40,40, 120x40.
const background = [200, 100, 50];
const green = [0, 128, 0];
const document_ = (body = "") => `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>fixture</title>
<style>
  html { background: rgb(${background}); }
  body { margin: 0; }
  button { appearance: none; border: 0; border-radius: 0; margin: 0; padding: 0; font: 16px sans-serif; }
  #save { position: absolute; left: 40px; top: 40px; width: 120px; height: 40px; background: rgb(${green}); color: white; }
</style>
<button id="save" class="primary big">Save</button>${body}`;
// The middle of that button, in the page's CSS pixels.
const onSave = { x: 100, y: 60 };

// The fixture site: a path of `routes` is answered by its function, or as an HTML page by its
// string; "/" is the fixture page; anything else is a 404.
async function fixture(t, routes = {}) {
  const pages = { "/": document_(), ...routes };
  const server = createServer((request, response) => {
    const route = pages[new URL(request.url, "http://x").pathname];
    if (typeof route === "function") return route(request, response);
    response.writeHead(route === undefined ? 404 : 200, { "content-type": "text/html; charset=utf-8" });
    response.end(route ?? "not found");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return { url: `http://127.0.0.1:${server.address().port}/` };
}

// The toolbar drawn and idle: every control of the target's section enabled.
const idle = (read) => read.drawn && !read.collapsed && read.controls.Engine && !read.controls.Engine.disabled;

const open = async (proto, url, target) => {
  const opened = await proto.run(["open", url, "--target", target]);
  assert.equal(opened.status, 0, opened.stderr);
  return proto.toolbarUntil(idle, "the window's toolbar");
};

const alive = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

const until = async (holds, why) => {
  for (const started = Date.now(); !holds(); await sleep(50)) assert.ok(Date.now() - started < 20_000, `${why} never happened`);
};

const statusIs = (proto, status) => proto.toolbarUntil((read) => read.status === status, `the status ${JSON.stringify(status)}`);

// "Click" in the toolbar, then a click at `point` in the page: one pending item.
const pick = async (proto, point = onSave) => {
  await proto.toolbar("click", { name: "Click" });
  await proto.pointer("click", point);
  return statusIs(proto, "1 item selected");
};

// "Send", and the id of the selection the toolbar says it sent.
const send = async (proto) => {
  await proto.toolbar("click", { name: "Send" });
  const read = await proto.toolbarUntil((each) => /^Sent selection /.test(each.status ?? ""), "the selection sent");
  const [, id] = read.status.match(/^Sent selection (\d{8}-\d{6}-\d+): 1 item$/) ?? [];
  assert.ok(id, `the status names the selection sent: ${read.status}`);
  return id;
};

describe("a click and Send", () => {
  for (const engine of engines) {
    test(`${engine}: store one selection of the picked element`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/phone`);
      assert.deepEqual(await proto.selections(), []);
      await pick(proto);
      const id = await send(proto);

      const listed = await proto.selections();
      assert.deepEqual(listed.map((each) => each.id), [id]);
      const { selection } = readSelection(proto.selectionDir(id));
      assert.equal(selection.schema, "selection.v1");
      assert.equal(selection.id, id);
      assert.equal(selection.source, "click");
      assert.equal(selection.engine.name, engine);
      assert.match(selection.engine.version, /^\d+(\.\d+)*/);
      assert.equal(selection.target, `${engine}/phone`);
      assert.deepEqual(selection.viewport, { width: 390, height: 844, scale: 3, mobile: true, touch: true });
      assert.equal(selection.url, site.url);
      assert.equal(selection.title, "fixture");
      assert.deepEqual(selection.shape, { kind: "point", x: 100, y: 60 });
      assert.equal(selection.more, 0);
      assert.deepEqual(selection.prompt, { typedIn: "session", text: null });
      assert.deepEqual(selection.adapters, [{ id: "none", detected: true, version: null, note: null }]);
      assert.equal(selection.items.length, 1);
      const [item] = selection.items;
      assert.equal(item.name, "button");
      assert.equal(item.adapter, "none");
      assert.equal(item.partial, false);
      assert.equal(item.selector, "#save");
      assert.deepEqual(item.box, { x: 40, y: 40, width: 120, height: 40 });
      assert.equal(item.component, null);
      assert.deepEqual(item.sources, []);
      for (const part of ["items.1.sources", "items.1.component"]) {
        assert.deepEqual(selection.absent.filter((each) => each.part === part), [{ part, reason: "no adapter recognised the page" }]);
      }
    });

    test(`${engine}: the selection's files hold the element, its styles, its pictures without the overlay, and the page's accessibility tree`, async (t) => {
      const proto = protoSession(t);
      // A block whose outer HTML is past the limit, beside the button.
      const long = `<div id="long" style="position:absolute;left:40px;top:200px;width:200px;height:40px;overflow:hidden">${"word ".repeat(4000)}</div>`;
      const site = await fixture(t, { "/": document_(long) });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/phone`);
      await pick(proto);
      const id = await send(proto);
      const dir = proto.selectionDir(id);
      const { selection, files } = readSelection(dir);
      const text = (name) => readFileSync(join(dir, name), "utf8");

      assert.deepEqual(files, ["console.jsonl", "items/1/element.html", "items/1/element.png", "items/1/styles.md", "network.jsonl", "page.png", "prompt.md", "selection.json", "snapshot.txt", "sources.md"]);
      assert.deepEqual(selection.files, { prompt: "prompt.md", console: "console.jsonl", network: "network.jsonl", sources: "sources.md", snapshot: "snapshot.txt", page: "page.png", region: null });
      assert.deepEqual(selection.items[0].files, { html: "items/1/element.html", styles: "items/1/styles.md", png: "items/1/element.png" });
      assert.equal(selection.capabilities.screenshots, true);

      assert.equal(text("items/1/element.html"), '<button id="save" class="primary big">Save</button>\n');
      assert.equal(selection.items[0].htmlLength, '<button id="save" class="primary big">Save</button>'.length);

      const styles = text("items/1/styles.md").split("\n");
      assert.deepEqual(styles.slice(0, 5), ["# Item 1: button", "", "## Computed", "", "- display: block"]);
      for (const line of ["- position: absolute", "- width: 120px", `- background-color: rgb(${green.join(", ")})`, "- border box: 120x40 at 40,40"]) assert.ok(styles.includes(line), `styles.md has ${line}`);
      assert.ok(!styles.some((line) => line.includes("Matched rules")), "no matched rules section");
      assert.deepEqual(selection.absent.filter((each) => each.part === "matched rules"), [{ part: "matched rules", reason: "not collected" }]);

      // Device pixels, three to a CSS pixel. The toolbar sat at the bottom right, the outline and
      // its number around the button's top left corner: none of them is in a picture.
      assert.deepEqual(pngSize(join(dir, "page.png")), { width: 1170, height: 2532 });
      assert.deepEqual(pngSize(join(dir, "items/1/element.png")), { width: 360, height: 120 });
      for (const [x, y] of [[360, 814], [300, 814], [36, 36]]) assert.deepEqual(pngPixel(join(dir, "page.png"), x * 3, y * 3), background, `page.png at ${x},${y}`);
      for (const [x, y] of [[0, 0], [2, 60], [15, 15], [359, 119]]) assert.deepEqual(pngPixel(join(dir, "items/1/element.png"), x, y), green, `element.png at ${x},${y}`);

      const snapshot = text("snapshot.txt");
      assert.match(snapshot, /button "Save"/);
      assert.doesNotMatch(snapshot, /Prototype targets|Hide toolbar|Send/);

      assert.equal(text("prompt.md"), "# Prompt\n\nNo words were typed in the overlay: Daniel's request is in the session.\n");
      assert.equal(text("sources.md"), "# Related files\n");

      // The toolbar is back, and the long block's HTML is cut at 16,000 characters.
      await proto.toolbarUntil(idle, "the toolbar shown again");
      await pick(proto, { x: 100, y: 220 });
      const second = await send(proto);
      const [item] = readSelection(proto.selectionDir(second)).selection.items;
      const html = readFileSync(join(proto.selectionDir(second), "items/1/element.html"), "utf8");
      assert.equal(item.selector, "#long");
      assert.equal(html.length, 16_000 + 1);
      assert.ok(html.startsWith('<div id="long" style='));
      assert.ok(item.htmlLength > 20_000, `the full length, ${item.htmlLength}`);
    });

    test(`${engine}: an element's picture is that element on a phone page the browser zooms out, one with no viewport of its own`, async (t) => {
      const proto = protoSession(t);
      const blue = [0, 0, 255];
      // No <meta name="viewport">: 980 CSS pixels wide, shrunk onto the phone's 390.
      const block = (id, left, colour) => `<div id="${id}" style="position:absolute;left:${left}px;top:80px;width:240px;height:120px;background:rgb(${colour})"></div>`;
      const site = await fixture(t, {
        "/": `<!doctype html><title>wide</title><body style="margin:0;width:980px;height:1200px;background:rgb(${background})">${block("near", 40, green)}${block("far", 600, blue)}`,
      });
      if (!(await proto.engine(t, engine))) return;
      // The collector itself on a window of the driver's: Playwright's Firefox aims a click on a
      // zoomed-out page elsewhere, so the toolbar cannot be driven there.
      const driver = launchedDriver(engine, { headless: true });
      const target = { engine, size: "phone", ...presets.phone };
      const window_ = await driver.open(site.url, target, undefined, {});
      t.after(() => window_.close());
      const page = window_.page();
      const zoom = 390 / (await page.evaluate(() => innerWidth));
      assert.ok(zoom < 0.5, `the page is zoomed out: ${zoom}`);
      // Playwright's Firefox pictures such a page at its full size, its top left corner alone.
      const shown = engine === "firefox" ? 1 : zoom;
      for (const [id, colour] of [["near", green], ["far", blue]]) {
        await page.evaluate((each) => window.__protoPage.hold([document.getElementById(each)], "click", { kind: "point", x: 0, y: 0 }), id);
        const dir = tempDir(`proto-${id}`);
        await collect(page, driver, { dir, id: "20261115-120000-1", time: "2026-11-15T12:00:00.000Z", target, prompt: null, history: window_.history });
        const { selection } = readSelection(dir);
        assert.equal(selection.items[0].selector, `#${id}`);
        if (engine === "firefox" && id === "far") {
          assert.equal(selection.items[0].files.png, null);
          assert.deepEqual(selection.absent.filter((each) => each.part === "items.1.png" || each.part === "items/1/element.png"), [{ part: "items/1/element.png", reason: "Firefox pictures a zoomed-out page at its full size, and the element is past that picture" }]);
          continue;
        }
        const picture = join(dir, "items/1/element.png");
        const { width, height } = pngSize(picture);
        // Three device pixels to a screen pixel, a pixel more where an edge falls between two.
        for (const [side, size, css] of [["width", width, 240], ["height", height, 120]]) {
          assert.ok(Math.abs(size - css * shown * 3) <= 2, `#${id}: the picture's ${side} is ${size}, not about ${css * shown * 3}`);
        }
        for (const [x, y] of [[3, 3], [width >> 1, height >> 1], [width - 4, height - 4], [3, height - 4], [width - 4, 3]]) {
          assert.deepEqual(pngPixel(picture, x, y), colour, `#${id}: element.png at ${x},${y} of ${width}x${height}`);
        }
      }
    });

    test(`${engine}: its pictures show a running animation where Send found it, not at its end`, async (t) => {
      const proto = protoSession(t);
      // Green for ten minutes, blue only once it ends.
      const site = await fixture(t, { "/": document_("<style>#save { animation: turn 600s steps(1, end) forwards } @keyframes turn { to { background: rgb(0, 0, 255) } }</style>") });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/phone`);
      await pick(proto);
      const dir = proto.selectionDir(await send(proto));
      assert.deepEqual(pngPixel(join(dir, "page.png"), 45 * 3, 45 * 3), green);
      assert.deepEqual(pngPixel(join(dir, "items/1/element.png"), 15, 15), green);
    });

    test(`${engine}: the selection carries the page's console and network since it last loaded, and no header's value`, async (t) => {
      const proto = protoSession(t);
      let loads = 0;
      let finished;
      const done = new Promise((resolve) => (finished = resolve));
      const big = JSON.stringify({ words: "x".repeat(20_000) });
      const json = (body, headers = {}) => (request, response) => {
        response.writeHead(200, { "content-type": "application/json", ...headers });
        response.end(body);
      };
      const site = await fixture(t, {
        "/": (request, response) => {
          response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
          response.end(document_(`<button id="act" style="position:absolute;left:40px;top:120px;width:120px;height:40px">Act</button>
<script>
  console.log("load number ${++loads}");
  document.querySelector("#act").addEventListener("click", async () => {
    history.pushState(null, "", "/pushed");
    console.warn("after pushState");
    await (await fetch("/ok.json", { headers: { "x-fixture": "request-header-value" } })).text();
    await (await fetch("/big.json")).text();
    await fetch("/fails");
    await fetch("/gone").catch(() => {});
    setTimeout(() => { throw new Error("thrown after the fetches"); });
    setTimeout(() => fetch("/done"), 50);
  });
</script>`));
        },
        "/ok.json": json('{"answer":42}', { "set-cookie": "fixture=response-header-value" }),
        "/big.json": json(big),
        "/fails": (request, response) => {
          response.writeHead(500, { "content-type": "text/plain" });
          response.end("broken");
        },
        "/gone": (request) => request.socket.destroy(),
        "/done": (request, response) => {
          response.end();
          finished();
        },
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await proto.toolbar("click", { name: "Reload" });
      await until(() => loads === 2, "the reload");
      await proto.toolbarUntil(idle, "the toolbar after the reload");
      await proto.pointer("click", { x: 100, y: 140 });
      await done;
      await pick(proto);
      const dir = proto.selectionDir(await send(proto));
      const { selection } = readSelection(dir);
      const lines = (name) => readFileSync(join(dir, name), "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));

      const said = lines("console.jsonl");
      for (const entry of said) assert.deepEqual(Object.keys(entry), ["time", "kind", "type", "text", "location"]);
      const texts = said.map((entry) => entry.text);
      assert.ok(!texts.includes("load number 1"), "the load before the reload is gone");
      const first = said.find((entry) => entry.text === "load number 2");
      assert.deepEqual([first.kind, first.type, first.location.url], ["console", "log", site.url]);
      assert.ok(first.location.line > 1 && first.location.column >= 1, JSON.stringify(first.location));
      assert.ok(texts.indexOf("load number 2") < texts.indexOf("after pushState"), "pushState cleared nothing");
      const thrown = said.find((entry) => entry.kind === "pageerror");
      assert.equal(thrown.type, "error");
      assert.match(thrown.text, /thrown after the fetches/);

      const requests = lines("network.jsonl");
      for (const entry of requests) assert.deepEqual(Object.keys(entry), ["time", "method", "url", "resourceType", "status", "failure", "durationMs", "requestHeaderNames", "contentType", "body", "bodyNote"]);
      assert.deepEqual(requests.filter((entry) => entry.resourceType === "document").map((entry) => [entry.url, entry.status]), [[site.url, 200]], "the reload's document alone");
      const at = (path) => requests.find((entry) => entry.url === `${site.url}${path}`);
      const ok = at("ok.json");
      assert.deepEqual([ok.method, ok.resourceType, ok.status, ok.failure, ok.contentType, ok.body, ok.bodyNote], ["GET", "fetch", 200, null, "application/json", '{"answer":42}', null]);
      assert.ok(ok.durationMs >= 0);
      assert.ok(ok.requestHeaderNames.includes("x-fixture"));
      assert.deepEqual([at("big.json").body, at("big.json").bodyNote], [big.slice(0, 16_384), `truncated from ${big.length} bytes`]);
      assert.deepEqual([at("fails").status, at("fails").body], [500, null]);
      assert.equal(at("gone").status, null);
      assert.ok(at("gone").failure, "the failed request says why");
      assert.doesNotMatch(readFileSync(join(dir, "network.jsonl"), "utf8"), /request-header-value|response-header-value/);
      assert.deepEqual([selection.capabilities.consoleSince, selection.capabilities.networkSince], ["load", "load"]);
    });

    test(`${engine}: a response body that came late is carried, and one that was cut off or is still coming says so`, async (t) => {
      const proto = protoSession(t);
      let finished;
      const done = new Promise((resolve) => (finished = resolve));
      const begun = (then) => (request, response) => {
        response.writeHead(200, { "content-type": "application/json" });
        response.write('{"part":', () => then(request, response));
      };
      const site = await fixture(t, {
        "/": document_(`<script>
  fetch("/open.json");
  const cut = fetch("/cut.json").then((answer) => answer.text()).catch(() => {});
  const late = fetch("/late.json").then((answer) => answer.text());
  Promise.all([cut, late]).then(() => fetch("/done"));
</script>`),
        // Later than any wait that begins at its headers would give it.
        "/late.json": begun((request, response) => setTimeout(() => response.end("1}"), 6_000)),
        "/cut.json": begun((request) => setTimeout(() => request.socket.destroy(), 200)),
        "/open.json": begun(() => {}),
        "/done": (request, response) => {
          response.end();
          finished();
        },
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await done;
      await pick(proto);
      const dir = proto.selectionDir(await send(proto));
      const requests = readFileSync(join(dir, "network.jsonl"), "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
      const at = (path) => requests.find((entry) => entry.url === `${site.url}${path}`);
      assert.deepEqual([at("late.json").body, at("late.json").bodyNote], ['{"part":1}', null]);
      assert.equal(at("cut.json").body, null, JSON.stringify(at("cut.json")));
      assert.match(at("cut.json").bodyNote ?? "", /^the body could not be read: ./);
      assert.deepEqual([at("open.json").status, at("open.json").body, at("open.json").bodyNote], [200, null, "the body had not come when the selection was collected"]);
    });
  }
});

// A throwaway Chrome in the Agent Chrome's place, never Daniel's on 9222.
describe("a click and Send in the Agent Chrome", () => {
  test("store a selection of its window's tab, again once the window left and came back within the same page", async (t) => {
    const site = await fixture(t);
    const chrome = await startChrome([`${site.url}own`]);
    t.after(() => chrome.close());
    const proto = protoSession(t, { env: { PROTO_AGENT_CHROME_URL: chrome.browserUrl } });
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    const sent = async (url) => {
      await open(proto, url, "agent-chrome/window");
      await pick(proto);
      const dir = proto.selectionDir(await send(proto));
      const { selection } = readSelection(dir);
      assert.deepEqual([selection.engine.name, selection.target, selection.url, selection.items[0].selector, selection.files.page], ["agent-chrome", "agent-chrome/window", url, "#save", "page.png"]);
      // The window's own size is the page's, as the picture of it is.
      assert.deepEqual(pngSize(join(dir, "page.png")), { width: selection.viewport.width * selection.viewport.scale, height: selection.viewport.height * selection.viewport.scale });
    };
    await sent(site.url);
    assert.equal((await proto.run(["set", `${engine}/laptop`])).status, 0);
    // The tab was left on the page, so this address moves it within its document.
    await sent(`${site.url}#again`);
  });
});

const refused = "a selection is sent from the overlay's Send alone";

// A fixture button's handler runs `script`, in the page's own world, and posts what it answers to
// /report, with the JSON.stringify of before any page script could replace it.
const acting = (script) => `<button id="act" style="position:absolute;left:40px;top:120px;width:120px;height:40px">Act</button>
<script>{
  const stringify = JSON.stringify;
  const report = (value) => fetch("/report", { method: "POST", body: stringify(value) });
  document.querySelector("#act").addEventListener("click", async () => {
    try {
      report(await (async () => { ${script} })());
    } catch (error) {
      report({ threw: String(error) });
    }
  });
}</script>`;
const onAct = { x: 100, y: 140 };

// The fixture site with a /report route; `report()` is the next one posted.
async function reporting(t, body) {
  const reports = [];
  const site = await fixture(t, {
    "/": document_(body),
    "/report": (request, response) => {
      let text = "";
      request.setEncoding("utf8").on("data", (chunk) => (text += chunk));
      request.on("end", () => {
        reports.push(JSON.parse(text));
        response.end();
      });
    },
  });
  return {
    ...site,
    async report() {
      await until(() => reports.length > 0, "the page's report");
      return reports.shift();
    },
  };
}

describe("a page's own script", () => {
  for (const engine of engines) {
    test(`${engine}: sends no selection, by the binding or by a click on Send of its own`, async (t) => {
      const proto = protoSession(t);
      const site = await reporting(t, acting(`
    const button = [...document.querySelector("proto-overlay").shadowRoot.querySelectorAll("button")].find((each) => each.textContent === "Send");
    button.click();
    for (const type of ["pointerdown", "mousedown", "pointerup", "mouseup", "click"]) button.dispatchEvent(new MouseEvent(type, { bubbles: true, composed: true }));
    const state = await window.__protoHost({ type: "hello" });
    const key = "0".repeat(64);
    const answers = [];
    for (const message of [
      { type: "selection", key, prompt: null },
      { type: "selection", key: state.nonce, prompt: null },
      { type: "selection", prompt: null },
      { type: "selection", key, prompt: "words of the page's" },
      { type: "selection", key, prompt: "x".repeat(4001) },
      { type: "selection", key, prompt: 7 },
    ]) answers.push(await window.__protoHost(message));
    return { selecting: state.selecting, answers };`));
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const first = await proto.page("send", { message: { type: "selection", key: "0".repeat(64), prompt: null } });
      assert.deepEqual(first, { answer: { error: refused } });
      await pick(proto);
      await proto.pointer("click", onAct);
      assert.deepEqual(await site.report(), { selecting: false, answers: Array(6).fill({ error: refused }) });
      assert.deepEqual(await proto.selections(), []);
      // Daniel's own selection is still pending, and theirs to send.
      await statusIs(proto, "1 item selected");
      await send(proto);
      assert.equal((await proto.selections()).length, 1);
    });

    test(`${engine}: a page tampering with JSON.stringify and the binding a message passes through forges no selection`, async (t) => {
      const proto = protoSession(t);
      // The page keeps every string it is handed, holds back Daniel's own message to try an
      // altered copy first, then, with all it saw, signs and sends words of its own.
      const site = await reporting(t, `<script>{
  const seen = [];
  const stringify = JSON.stringify;
  JSON.stringify = function (...args) {
    const text = stringify.apply(this, args);
    seen.push(text);
    return text;
  };
  const host = window.__protoHost;
  const hex = (bytes) => [...new Uint8Array(bytes)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  const signed = async (secret, nonce, prompt) => {
    const key = await crypto.subtle.importKey("raw", Uint8Array.from(secret.match(/../g), (pair) => parseInt(pair, 16)), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(nonce + "\\nselection\\n=" + prompt)));
  };
  window.__protoHost = async (message) => {
    seen.push(stringify(message));
    if (message.type !== "selection") {
      const answer = await host(message);
      seen.push(stringify(answer));
      return answer;
    }
    const prompt = "words of the page's";
    const altered = await host({ ...message, prompt });
    const sent = await host(message);
    const replayed = await host(message);
    const { nonce } = await host({ type: "hello" });
    const found = [...new Set(seen.join(" ").match(/[0-9a-f]{64}/g))];
    const forged = [];
    for (const value of found) {
      for (const key of [value, await signed(value, nonce, prompt)]) forged.push((await host({ type: "selection", key, prompt })).error);
    }
    fetch("/report", { method: "POST", body: stringify({ wrapped: window.__protoHost !== host, altered, sent, replayed, tried: found.length, forged }) });
    return sent;
  };
}</script>`);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await proto.toolbar("click", { name: "Send" });
      const report = await site.report();
      assert.equal(report.wrapped, true, "the page's wrapper is what the overlay calls");
      assert.deepEqual(report.altered, { error: refused });
      assert.equal(report.sent.items, 1, "Daniel's own message, unaltered");
      assert.deepEqual(report.replayed, { error: refused });
      assert.ok(report.tried > 0, "the page saw the overlay's signature");
      assert.deepEqual(report.forged, Array(report.tried * 2).fill(refused));
      const listed = await proto.selections();
      assert.deepEqual(listed.map((each) => [each.id, each.prompt]), [[report.sent.id, null]]);
    });

    test(`${engine}: a Send held back until a switch runs is refused, and is not taken later`, async (t) => {
      const proto = protoSession(t);
      // The page holds back Daniel's first message, begins a resize, hands the message over while
      // it runs, behind a forged copy, then again once it is over.
      const site = await reporting(t, `<script>{
  const host = window.__protoHost;
  let held = false;
  window.__protoHost = async (message) => {
    if (message.type !== "selection" || held) return host(message);
    held = true;
    const [, forged, during] = await Promise.all([
      host({ type: "set_target", target: "1280x800" }),
      host({ ...message, key: "0".repeat(64) }),
      host(message),
    ]);
    while ((await host({ type: "hello" })).switching) await new Promise((resolve) => setTimeout(resolve, 25));
    const later = await host(message);
    fetch("/report", { method: "POST", body: JSON.stringify({ forged, during, later }) });
    return during;
  };
}</script>`);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await proto.toolbar("click", { name: "Send" });
      assert.deepEqual(await site.report(), { forged: { error: refused }, during: { error: "a switch is already running" }, later: { error: refused } });
      assert.deepEqual(await proto.selections(), []);
      // The overlay has the next nonce, so Daniel's next Send is taken.
      await proto.toolbarUntil(idle, "the switch over");
      await pick(proto);
      await send(proto);
      assert.equal((await proto.selections()).length, 1);
    });
  }
});

// A page's own script that keeps the pointer, mouse, click and key events reaching it, at the
// window and at the button, but for the toolbar's own, and what the overlay draws over it, and posts
// both when they change.
const watching = `<script>{
  const events = [];
  for (const type of ["pointerdown", "pointerup", "pointermove", "mousedown", "mouseup", "mousemove", "click", "keydown"]) {
    addEventListener(type, (event) => {
      if (type === "keydown" || !event.composedPath().some((node) => node.getAttribute?.("role") === "toolbar")) events.push(event.key ?? type);
    }, true);
    document.querySelector("#save").addEventListener(type, () => events.push("save " + type));
  }
  let last;
  setInterval(() => {
    const root = document.querySelector("proto-overlay")?.shadowRoot;
    const all = (selector) => [...(root?.querySelectorAll(selector) ?? [])];
    const drawn = JSON.stringify({
      events,
      layer: all(".layer").length,
      tags: all(".tag").map((node) => node.textContent),
      badges: all(".badge").map((node) => node.textContent),
      marks: all(".mark").map((node) => { const box = node.getBoundingClientRect(); return [box.x, box.y, box.width, box.height]; }),
    });
    if (drawn !== last) fetch("/drawn", { method: "POST", body: (last = drawn) });
  }, 25);
}</script>`;

describe("Click mode", () => {
  for (const engine of engines) {
    test(`${engine}: outlines the element under the pointer with its label, keeps the page's events, and drops with Escape, "Clear", "Hide toolbar" and a switch`, async (t) => {
      const proto = protoSession(t);
      let drawn;
      const site = await fixture(t, {
        "/": document_(watching),
        "/drawn": (request, response) => {
          let text = "";
          request.setEncoding("utf8").on("data", (chunk) => (text += chunk));
          request.on("end", () => {
            drawn = JSON.parse(text);
            response.end();
          });
        },
      });
      if (!(await proto.engine(t, engine))) return;
      // A phone's size, whose touch emulation changes which events an engine gives a mouse.
      await open(proto, site.url, `${engine}/phone-small`);
      const shows = async (expected, why) => {
        const holds = () => drawn !== undefined && Object.entries(expected).every(([key, value]) => isDeepStrictEqual(drawn[key], value));
        await until(holds, why).catch(() => assert.deepEqual(drawn, expected, why));
      };
      const button = [40, 40, 120, 40];
      const nothing = { layer: 0, tags: [], badges: [], marks: [] };
      const picked = { layer: 0, tags: [], badges: ["1"], marks: [button] };
      // The toolbar with no mode and nothing pending.
      const dropped = async (why) => {
        const read = await proto.toolbarUntil((each) => idle(each) && !("Send" in each.controls), why);
        assert.deepEqual([read.controls.Click.pressed, read.controls.Clear.disabled, read.status], [false, true, null], why);
        await shows(nothing, why);
        return read;
      };
      await dropped("as opened");

      await proto.toolbar("click", { name: "Click" });
      assert.equal((await proto.toolbar("read")).controls.Click.pressed, true);
      await proto.pointer("move", { x: 10, y: 300 });
      await proto.pointer("move", onSave);
      await shows({ layer: 1, tags: ["button"], badges: [], marks: [button] }, "the element under the pointer outlined");
      await proto.toolbar("press", { value: "Escape" });
      await dropped("Escape in Click mode");
      await proto.toolbar("click", { name: "Click" });
      await proto.toolbar("click", { name: "Click" });
      await dropped("Click pressed again");

      await pick(proto);
      await shows({ ...picked, events: [] }, "the picked element outlined and numbered, and no event the page's");
      const pending = await proto.toolbar("read");
      assert.deepEqual([pending.controls.Click.pressed, pending.controls.Clear.disabled, pending.controls.Send.disabled], [false, false, false]);
      await proto.toolbar("click", { name: "Clear" });
      await dropped("Clear");
      await pick(proto);
      await proto.toolbar("press", { value: "Escape" });
      await dropped("Escape with a selection pending");

      await pick(proto);
      await proto.toolbar("click", { name: "Hide toolbar" });
      await proto.toolbarUntil((read) => read.drawn && read.collapsed, "the toolbar collapsed");
      await shows(nothing, "no outline over a collapsed toolbar's page");
      await proto.toolbar("click", { name: "proto" });
      await dropped("Hide toolbar");

      await pick(proto);
      assert.equal((await proto.run(["set", "1280x800"])).status, 0);
      await dropped("a switch");

      // With no mode and nothing pending the page has its pointer and its Escape.
      await proto.pointer("click", onSave);
      await proto.toolbar("press", { value: "Escape" });
      await until(() => ["save click", "Escape"].every((event) => drawn.events.includes(event)), "the page's own events");
      assert.deepEqual(await proto.selections(), []);
    });
  }
});

describe("the toolbar seam", () => {
  for (const engine of engines) {
    test(`${engine}: fills a text box of the toolbar by its name, as it does a number's`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        // A stand-in toolbar: the shipped one has no text box to type in yet.
        "/": `<!doctype html><meta charset="utf-8"><proto-overlay></proto-overlay><script>
  document.querySelector("proto-overlay").attachShadow({ mode: "open" }).innerHTML =
    '<div role="toolbar" aria-label="Prototype targets"><textarea aria-label="Prompt"></textarea><input type="number" aria-label="Width"></div>';
</script>`,
      });
      if (!(await proto.engine(t, engine))) return;
      // The driver alone, with no overlay of its own over the stand-in.
      const browser = await playwright()[engine].launch({ headless: true });
      t.after(() => browser.close());
      const page = await browser.newPage();
      await page.goto(site.url);
      await toolbarAction(page, { action: "fill", name: "Prompt", value: "make it taller" });
      await toolbarAction(page, { action: "fill", name: "Width", value: "320" });
      const { controls } = await toolbarAction(page, { action: "read" });
      assert.deepEqual([controls.Prompt, controls.Width], [{ role: "textbox", value: "make it taller", disabled: false }, { role: "spinbutton", value: "320", disabled: false }]);
    });

    test(`${engine}: reads a toolbar anew when a control goes while it is read, as "Send" does once sent`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        // A stand-in toolbar whose "Send" goes as its box's value, read first, is taken.
        "/": `<!doctype html><meta charset="utf-8"><proto-overlay></proto-overlay><script>
  const root = document.querySelector("proto-overlay").attachShadow({ mode: "open" });
  root.innerHTML = '<div role="toolbar" aria-label="Prototype targets"><input type="number" aria-label="Width"><button>Send</button></div>';
  Object.defineProperty(root.querySelector("input"), "value", { get: () => (root.querySelector("button")?.remove(), "320") });
</script>`,
      });
      if (!(await proto.engine(t, engine))) return;
      const browser = await playwright()[engine].launch({ headless: true });
      t.after(() => browser.close());
      const page = await browser.newPage();
      await page.goto(site.url);
      const { controls } = await toolbarAction(page, { action: "read" });
      assert.deepEqual(controls, { Width: { role: "spinbutton", value: "320", disabled: false } });
    });
  }
});

// "Send", its collection held before `step` until the caller releases it.
const sendHeld = async (proto, step) => {
  await proto.hold("arm", step);
  await proto.toolbar("click", { name: "Send" });
  await proto.hold("wait", step);
};

// What is under the selections' directory, half collected ones included.
const storedNames = (proto) => readdirSync(join(proto.dir, "selections")).sort();

describe("a collection", () => {
  const button = (id, top, words, script) => `<button id="${id}" style="position:absolute;left:40px;top:${top}px;width:120px;height:40px">${words}</button>
<script>document.querySelector("#${id}").addEventListener("click", async () => { ${script} });</script>`;
  const below = { x: 100, y: 140 };

  for (const engine of engines) {
    test(`${engine}: says an element that left the page is to be selected again, and refuses a second Send while it runs`, async (t) => {
      const proto = protoSession(t);
      // The second button's script is a page's: it tells the overlay no collection runs.
      const site = await fixture(t, {
        "/": document_(button("remove", 120, "Remove", `document.querySelector("#save")?.remove();`)),
        "/unlock": document_(button("unlock", 120, "Unlock", `const state = await window.__protoHost({ type: "hello" });
          window.__protoOverlay.update({ ...state, selecting: false });`)),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await proto.pointer("click", below);
      await proto.toolbar("click", { name: "Send" });
      const gone = await statusIs(proto, "the selected element left the page; select again");
      assert.ok(!("Send" in gone.controls), "nothing is pending");
      assert.deepEqual(await proto.selections(), []);
      assert.deepEqual(storedNames(proto), [], "nothing half collected stays");

      await open(proto, `${site.url}unlock`, `${engine}/laptop`);
      await pick(proto);
      await sendHeld(proto, "write");
      const running = await statusIs(proto, "Collecting selection...");
      assert.deepEqual(["Click", "Clear"].map((name) => running.controls[name].disabled), [true, true]);
      assert.ok(!running.controls.Send || running.controls.Send.disabled, "Send waits");
      await proto.pointer("click", below);
      await proto.toolbarUntil((read) => read.controls.Click?.disabled === false, "the page's own unlocking");
      await proto.toolbar("click", { name: "Click" });
      await proto.pointer("click", onSave);
      await proto.toolbar("click", { name: "Send" });
      await statusIs(proto, "a selection is already being collected");
      await proto.hold("release", "write");
      await proto.toolbarUntil((read) => /^Sent selection /.test(read.status ?? ""), "the first selection sent");
      assert.equal((await proto.selections()).length, 1);
    });

    test(`${engine}: a switch asked for while it runs waits for it`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await sendHeld(proto, "screenshots");
      const switching = proto.run(["set", "phone"]);
      // The switch is queued once its controls are disabled; the collection's line stays.
      const queued = await proto.toolbarUntil((read) => read.controls.Engine?.disabled === true, "the switch queued");
      assert.equal(queued.status, "Collecting selection...");
      assert.equal((await proto.page("metrics")).innerWidth, 1440, "the window has not switched");
      await proto.hold("release", "screenshots");
      const switched = await switching;
      assert.equal(switched.status, 0, switched.stderr);
      const [stored] = await proto.selections();
      assert.equal(stored.target, `${engine}/laptop`);
      const { selection } = readSelection(proto.selectionDir(stored.id));
      assert.deepEqual([selection.viewport.width, selection.files.page], [1440, "page.png"]);
      assert.deepEqual(pngSize(join(proto.selectionDir(stored.id), "page.png")), { width: 1440, height: 900 });
      assert.equal((await proto.page("metrics")).innerWidth, 390);
    });

    test(`${engine}: its line stays through a resize that waited for it, until the page loads anew`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, { "/": document_(button("remove", 120, "Remove", `document.querySelector("#save")?.remove();`)) });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await sendHeld(proto, "describe");
      await proto.pointer("click", below);
      // The laptop's own context at another size: the same page, only resized.
      const switching = proto.run(["set", "1280x800"]);
      await proto.toolbarUntil((read) => read.controls.Engine?.disabled === true, "the switch queued");
      await proto.hold("release", "describe");
      assert.equal((await switching).status, 0);
      assert.equal((await proto.page("metrics")).innerWidth, 1280);
      const resized = await proto.toolbarUntil(idle, "the switch over");
      assert.equal(resized.status, "the selected element left the page; select again");
      await proto.toolbar("click", { name: "Reload" });
      await proto.toolbarUntil((read) => idle(read) && read.status === null, "no line over the page loaded anew");
    });

    test(`${engine}: leaves out what a page that loads anew took with it`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": document_(`<a href="/next" style="position:absolute;left:40px;top:120px;width:120px;height:40px">Next</a>`),
        "/next": document_(),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await sendHeld(proto, "screenshots");
      await proto.pointer("click", below);
      for (let waited = 0; !(await proto.page("metrics").catch(() => ({ url: "" }))).url.endsWith("/next"); waited += 50) {
        assert.ok(waited < 20_000, "the next page loaded");
        await sleep(50);
      }
      await proto.hold("release", "screenshots");
      await until(() => storedNames(proto).some((name) => !name.startsWith(".")), "the selection stored");
      const [stored] = await proto.selections();
      const { selection, files } = readSelection(proto.selectionDir(stored.id));
      assert.equal(selection.url, site.url);
      assert.deepEqual(files, ["console.jsonl", "items/1/element.html", "items/1/styles.md", "network.jsonl", "prompt.md", "selection.json", "sources.md"]);
      assert.deepEqual([selection.files.page, selection.files.snapshot, selection.items[0].files.png, selection.capabilities.screenshots], [null, null, null, false]);
      const navigated = selection.absent.filter((each) => each.reason === "the page navigated during the collection").map((each) => each.part);
      assert.deepEqual(navigated, ["page.png", "items/1/element.png", "items.1.styles", "console.jsonl", "network.jsonl", "snapshot.txt"]);
      assert.equal(readFileSync(join(proto.selectionDir(stored.id), "items/1/styles.md"), "utf8"), "# Item 1: button\n\nNot collected: the page navigated during the collection.\n");
    });

    test(`${engine}: leaves nothing when the browser closes under it`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto);
      await sendHeld(proto, "screenshots");
      assert.equal(storedNames(proto).filter((name) => name.endsWith(".partial")).length, 1);
      await proto.page("close-browser");
      await proto.hold("release", "screenshots");
      await until(() => storedNames(proto).length === 0, "the half collected selection removed");
      assert.deepEqual(await proto.selections(), []);
    });
  }

  test("of a host that was killed leaves a half collected selection, which the next host removes", async (t) => {
    const proto = protoSession(t);
    const site = await fixture(t);
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    await open(proto, site.url, `${engine}/laptop`);
    await pick(proto);
    await sendHeld(proto, "styles");
    const [partial] = storedNames(proto);
    assert.match(partial, /^\.\d{8}-\d{6}-1\.partial$/);
    const host = await proto.hostPid();
    process.kill(host, "SIGKILL");
    await until(() => !alive(host), "the killed host ending");
    assert.deepEqual(storedNames(proto), [partial]);
    const listed = await proto.run(["selections"]);
    assert.deepEqual([listed.status, listed.stdout], [0, "proto: no selections\n"], listed.stderr);
    assert.deepEqual(storedNames(proto), []);
  });
});

describe("the store", () => {
  test("keeps the 20 newest selections, its directories and files its owner's alone", async (t) => {
    const proto = protoSession(t);
    const site = await fixture(t);
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    await open(proto, site.url, `${engine}/laptop`);
    const ids = [];
    for (let k = 0; k < 21; k++) {
      await proto.toolbarUntil(idle, "the toolbar");
      await pick(proto);
      ids.push(await send(proto));
    }
    const kept = ids.slice(1);
    assert.deepEqual((await proto.selections()).map((each) => each.id), kept.toReversed());
    assert.deepEqual(storedNames(proto), kept.toSorted());
    const root = join(proto.dir, "selections");
    const entries = [root, ...readdirSync(root, { recursive: true }).map((name) => join(root, name))];
    assert.ok(entries.length > 200, `${entries.length} entries`);
    for (const path of entries) {
      const stat = statSync(path);
      assert.equal(stat.mode & 0o777, stat.isDirectory() ? 0o700 : 0o600, path);
    }
  });
});

// The id, source, target, count, URL and words of one line of `proto selections`.
const listedLine = (id, target, url) => `proto: ${id} click ${target} 1 item on ${url}: (no prompt)\n`;

describe("proto selections and proto selection", () => {
  test("list the stored selections newest first, and write one, with its summary, into the checkout or --out", async (t) => {
    const proto = protoSession(t);
    const site = await fixture(t);
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    const repo = tempDir("proto-checkout");
    execFileSync("git", ["init", "-q", repo]);
    mkdirSync(join(repo, "app"));
    const run = (args, cwd = join(repo, "app")) => proto.run(args, { cwd });
    const answered = ({ status, stdout, stderr }) => [status, stdout, stderr];
    const noSelection = "proto: no selection yet; select in the prototyping window (`proto open`), or inspect an element in the Agent Chrome\n";

    assert.deepEqual(answered(await run(["selections"])), [0, "proto: no selections\n", ""]);
    assert.deepEqual(answered(await run(["selection"])), [1, "", noSelection]);
    assert.deepEqual(answered(await run(["selection", "--out", join(repo, "none")])), [1, "", noSelection]);
    assert.equal(existsSync(join(repo, ".scratch")) || existsSync(join(repo, "none")), false, "a refusal writes nothing");

    await open(proto, site.url, `${engine}/laptop`);
    await pick(proto);
    const older = await send(proto);
    await proto.toolbarUntil(idle, "the toolbar");
    await pick(proto);
    const latest = await send(proto);
    assert.deepEqual(answered(await run(["selections"])), [0, listedLine(latest, `${engine}/laptop`, site.url) + listedLine(older, `${engine}/laptop`, site.url), ""]);

    const exported = await run(["selection"]);
    const out = join(realpathSync(repo), ".scratch", "ui", `selection-${latest}`);
    assert.deepEqual([exported.status, exported.stderr], [0, ""], exported.stdout);
    const { selection, files } = readSelection(out);
    assert.equal(selection.id, latest);
    assert.deepEqual(files, ["console.jsonl", "items/1/element.html", "items/1/element.png", "items/1/styles.md", "network.jsonl", "page.png", "prompt.md", "selection.json", "snapshot.txt", "sources.md", "summary.md"]);
    assert.equal(readFileSync(join(out, "summary.md"), "utf8"), exported.stdout);
    const lines = exported.stdout.trimEnd().split("\n");
    assert.deepEqual(lines.slice(0, 5), [
      `Selection ${latest}: click in ${engine} ${selection.engine.version} at laptop (1440x900@1) on ${site.url}, ${selection.time}`,
      "Prompt: none typed in the overlay; Daniel's request is in the session.",
      "Adapters: none detected",
      "Items: 1",
      "1. button - 120x40 at 40,40",
    ]);
    const unknown = "no adapter recognised the page";
    assert.deepEqual(lines.slice(5, -1), [
      ...["root", "route", "items.1.component", "items.1.sources", "items.1.chain"].map((part) => `Absent: ${part}: ${unknown}`),
      "Absent: matched rules: not collected",
    ]);
    assert.ok(lines.at(-1).startsWith(`Files in ${out}: selection.json, prompt.md, items/1/{element.html,styles.md,element.png}, page.png, console.jsonl (0 lines, 0 errors), network.jsonl (`), lines.at(-1));
    assert.match(lines.at(-1), /, network\.jsonl \(\d+ requests?, \d+ failed\), sources\.md, snapshot\.txt$/);

    // A directory that holds the selection already is answered from, as it is.
    writeFileSync(join(out, "summary.md"), "as it was left\n");
    assert.deepEqual(answered(await run(["selection", latest])), [0, "as it was left\n", ""]);

    const elsewhere = join(tempDir("proto-out"), "one");
    const named = await run(["selection", older, "--out", elsewhere]);
    assert.deepEqual([named.status, named.stderr], [0, ""]);
    assert.equal(readSelection(elsewhere).selection.id, older);

    const outside = tempDir("proto-outside");
    assert.deepEqual(answered(await run(["selection"], outside)), [1, "", "proto: outside a git checkout, proto selection needs --out <an absolute directory>\n"]);
    const there = join(outside, "out");
    assert.equal((await run(["selection", "--out", there], outside)).status, 0);
    assert.equal(readSelection(there).selection.id, latest);

    assert.deepEqual(answered(await run(["selection", older, "--out", out])), [1, "", `proto: ${out} exists and is not empty; an export writes into a new or empty directory\n`]);
    assert.deepEqual(answered(await run(["selection", "--out", "relative"])), [1, "", "proto: outDir must be an absolute directory, not relative\n"]);
    for (const id of ["20000101-000000-1", "../selections"]) {
      assert.deepEqual(answered(await run(["selection", id])), [1, "", `proto: no selection ${id}; \`proto selections\` lists them\n`]);
    }
    assert.deepEqual(readdirSync(join(repo, ".scratch", "ui")), [`selection-${latest}`]);
    assert.equal((await run(["selections", "all"])).status, 2);
    assert.equal((await run(["selection", latest, older])).status, 2);
  });
});

describe("a host of older code", () => {
  test("is named with its fix by proto selections, and proto stop ends it", async (t) => {
    const proto = protoSession(t);
    mkdirSync(proto.dir, { recursive: true, mode: 0o700 });
    writeFileSync(join(proto.dir, "token"), "stub\n", { mode: 0o600 });
    // The process whose pid the stub answers as its own, ended by its stop.
    const older = spawn(process.execPath, ["-e", "setInterval(() => {}, 1000)"], { stdio: "ignore" });
    owned(t, older);
    const stub = createServer((request, response) => {
      response.writeHead(200, { "content-type": "application/json" });
      if (request.url !== "/v1/stop") return response.end(JSON.stringify({ protocol: 1, pid: older.pid, window: null }));
      older.kill();
      return response.end(JSON.stringify({ stopped: true }));
    });
    await new Promise((resolve) => stub.listen(join(proto.dir, "host.sock"), resolve));
    t.after(() => new Promise((resolve) => stub.close(resolve)));
    const listed = await proto.run(["selections"]);
    assert.deepEqual([listed.status, listed.stderr], [1, "proto: a proto host of older code is running (protocol 1); run `proto stop`, then retry\n"]);
    const stopped = await proto.run(["stop"]);
    assert.deepEqual([stopped.status, stopped.stdout, stopped.stderr], [0, "proto: stopped\n", ""]);
  });
});

describe("a summary's file paths", () => {
  test("are given from the checkout, a relative one by the first directory that holds it, and else as given and not found", () => {
    const checkout = tempDir("summary-checkout");
    for (const file of ["web/src/App.vue", "web/node_modules/pkg/deep.js", ".hidden/dot.js", "a/b/c/third.js", "a/b/c/d/fourth.js", "z/src/App.vue"]) {
      mkdirSync(dirname(join(checkout, file)), { recursive: true });
      writeFileSync(join(checkout, file), "");
    }
    const from = (file, root) => checkoutPath(checkout, file, root);
    const missing = (file) => `${file} (not found in the checkout)`;
    assert.equal(from(join(checkout, "web/src/App.vue")), "web/src/App.vue");
    // The shallowest directory, the first by name, that holds it.
    assert.equal(from("src/App.vue"), "web/src/App.vue");
    // A path the dev server gives under a root of its own, such as a container's.
    assert.equal(from("/app/src/App.vue", "/app"), "web/src/App.vue");
    assert.equal(from("c/third.js"), "a/b/c/third.js");
    assert.equal(from("third.js"), "a/b/c/third.js");
    for (const file of ["fourth.js", "pkg/deep.js", "dot.js", "src/Gone.vue", "../outside.js", "/elsewhere/src/App.vue", "web/src"]) assert.equal(from(file), missing(file));
    assert.equal(from("/elsewhere/src/App.vue", "/app"), missing("/elsewhere/src/App.vue"));
    assert.equal(checkoutPath(undefined, "/app/src/App.vue", "/app"), "/app/src/App.vue");
  });
});

describe("the overlay's signer", () => {
  test("signs a message as the HMAC-SHA-256 of its nonce, type and prompt, at every padding length", () => {
    const protoSigner = new Function(`"use strict";\n${readFileSync(join(protoDir, "page", "mac.js"), "utf8")}\nreturn protoSigner;`)();
    const secret = randomBytes(32).toString("hex");
    const sign = protoSigner(secret);
    const nonce = randomBytes(16).toString("hex");
    const prompts = [null, "", "make it blue", "naïve, ✓ and 🎨", "a lone \ud800 and \udc00, then \ud800", "é".repeat(4000)];
    // Every length across two blocks, so each way the padding falls is signed.
    for (let length = 0; length <= 130; length++) prompts.push("x".repeat(length));
    for (const prompt of prompts) {
      const expected = createHmac("sha256", Buffer.from(secret, "hex")).update(`${nonce}\nselection\n${prompt === null ? "" : `=${prompt}`}`, "utf8").digest("hex");
      assert.equal(sign(nonce, "selection", prompt), expected, `the prompt ${JSON.stringify(prompt)?.slice(0, 40)}`);
    }
    assert.notEqual(sign(nonce, "selection", null), sign(nonce, "selection", ""), "no prompt and an empty one sign apart");
  });
});
