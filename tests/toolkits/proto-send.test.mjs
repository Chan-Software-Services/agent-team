// "Send" in the prototyping window (toolkits/frontend/proto), driven as proto-select.test.mjs
// drives it, which checks what a Send stores: that no page's script can send a selection; "Click"
// and "Box" modes; what a collection refuses and survives; and the toolbar seam's reading, on a
// stand-in toolbar. Every engine the machine has runs; under CI=true a missing one fails, elsewhere
// it skips with its reason.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { isDeepStrictEqual } from "node:util";
import { pngSize, protoSession, readSelection } from "./helpers/proto.mjs";
import { engines, document_, onSave, fixture, idle, open, until, statusIs, pick, drag, box, send, storedNames } from "./helpers/selection.mjs";
import { toolbarAction } from "../../toolkits/frontend/proto/overlay-page.mjs";
import { playwright } from "../../toolkits/frontend/proto/playwright.mjs";

const alive = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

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
    test(`${engine}: sends no selection, by the binding, or by a click on Send or a Ctrl+Enter in "Prompt" of its own`, async (t) => {
      const proto = protoSession(t);
      const site = await reporting(t, acting(`
    const root = document.querySelector("proto-overlay").shadowRoot;
    const button = [...root.querySelectorAll("button")].find((each) => each.textContent === "Send");
    button.click();
    for (const type of ["pointerdown", "mousedown", "pointerup", "mouseup", "click"]) button.dispatchEvent(new MouseEvent(type, { bubbles: true, composed: true }));
    const box = root.querySelector("textarea");
    box.value = "words of the page's";
    for (const held of [{ ctrlKey: true }, { metaKey: true }]) box.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true, composed: true, ...held }));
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
      // Daniel's own selection is still pending, and theirs to send, with the page's words in the
      // box for them to see.
      const pending = await statusIs(proto, "1 item selected");
      assert.equal(pending.controls.Prompt.value, "words of the page's");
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
  for (const type of ["pointerdown", "pointerup", "pointermove", "mousedown", "mouseup", "mousemove", "click", "keydown", "keypress", "keyup"]) {
    addEventListener(type, (event) => {
      // A key wherever it is typed, as its name (what follows its press with the event's type); a
      // pointer's event outside the toolbar alone.
      const key = type.startsWith("key");
      if (key || !event.composedPath().some((node) => node.getAttribute?.("role") === "toolbar")) events.push(!key ? type : type === "keydown" ? event.key : type + " " + event.key);
    }, true);
    document.querySelector("#save").addEventListener(type, () => events.push("save " + type));
  }
  const rect = (node) => { const box = node.getBoundingClientRect(); return [box.x, box.y, box.width, box.height]; };
  let last;
  let observed;
  let dragged;
  setInterval(() => {
    const root = document.querySelector("proto-overlay")?.shadowRoot;
    // The box last drawn under a drag; one begun at the left edge gets an Escape from the page.
    if (root && !observed) {
      observed = new MutationObserver(() => {
        for (const node of root.querySelectorAll(".box")) {
          dragged = rect(node);
          if (dragged[0] === 5) dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }));
        }
      });
      observed.observe(root, { childList: true, subtree: true });
    }
    const all = (selector) => [...(root?.querySelectorAll(selector) ?? [])];
    const drawn = JSON.stringify({
      events,
      dragged,
      boxes: all(".box").length,
      layer: all(".layer").length,
      tags: all(".tag").map((node) => node.textContent),
      badges: all(".badge").map((node) => node.textContent),
      marks: all(".mark").map(rect),
    });
    if (drawn !== last) fetch("/drawn", { method: "POST", body: (last = drawn) });
  }, 25);
}</script>`;

// A page of the fixture's with `watching` and `body`, and what it last posted:
// { url, shows(expected, why) }.
async function watched(t, body = "") {
  let drawn;
  const site = await fixture(t, {
    "/": document_(`${body}${watching}`),
    "/drawn": (request, response) => {
      let text = "";
      request.setEncoding("utf8").on("data", (chunk) => (text += chunk));
      request.on("end", () => {
        drawn = JSON.parse(text);
        response.end();
      });
    },
  });
  return {
    ...site,
    events: () => drawn.events,
    async shows(expected, why) {
      const holds = () => drawn !== undefined && Object.entries(expected).every(([key, value]) => isDeepStrictEqual(drawn[key], value));
      await until(holds, why).catch(() => assert.deepEqual(drawn, expected, why));
    },
  };
}

describe("Click mode", () => {
  for (const engine of engines) {
    test(`${engine}: outlines the element under the pointer with its label, keeps the page's events, and drops with Escape, "Clear", "Hide toolbar" and a switch`, async (t) => {
      const proto = protoSession(t);
      const site = await watched(t);
      if (!(await proto.engine(t, engine))) return;
      // A phone's size, whose touch emulation changes which events an engine gives a mouse.
      await open(proto, site.url, `${engine}/phone-small`);
      const { shows } = site;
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
      await until(() => ["save click", "Escape"].every((event) => site.events().includes(event)), "the page's own events");
      assert.deepEqual(await proto.selections(), []);
    });
  }
});

// Two blocks side by side below "Save", for a box to cover.
const blocks = [[40, 120], [160, 120]].map(([left, top]) => `<div style="position:absolute;left:${left}px;top:${top}px;width:100px;height:60px;background:#222"></div>`).join("");

// A page which presses on the first layer the toolbar draws and never releases, as a context menu
// that swallowed the release leaves it, and posts to /pressed.
const pressing = `<script>{
  const timer = setInterval(() => {
    const layer = document.querySelector("proto-overlay")?.shadowRoot.querySelector(".layer");
    if (!layer) return;
    clearInterval(timer);
    layer.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, composed: true, button: 0 }));
    fetch("/pressed", { method: "POST" });
  }, 25);
}</script>`;

describe("Box mode", () => {
  for (const engine of engines) {
    test(`${engine}: draws the box being dragged, outlines and numbers what it selects, keeps the page's events and the prompt's keys, and drops with Escape, "Clear" and "Box" pressed again`, async (t) => {
      const proto = protoSession(t);
      const site = await watched(t, blocks);
      if (!(await proto.engine(t, engine))) return;
      // A phone's size, whose touch emulation changes which events an engine gives a mouse.
      await open(proto, site.url, `${engine}/phone-small`);
      const nothing = { layer: 0, boxes: 0, badges: [], marks: [] };
      const dropped = async (why) => {
        const read = await proto.toolbarUntil((each) => idle(each) && !("Send" in each.controls) && !("Prompt" in each.controls), why);
        assert.deepEqual([read.controls.Click.pressed, read.controls.Box.pressed, read.controls.Clear.disabled, read.status], [false, false, true, null], why);
        await site.shows(nothing, why);
      };
      await dropped("as opened");

      // One mode at a time.
      await proto.toolbar("click", { name: "Click" });
      await proto.toolbar("click", { name: "Box" });
      const boxing = await proto.toolbar("read");
      assert.deepEqual([boxing.controls.Click.pressed, boxing.controls.Box.pressed], [false, true]);
      await site.shows({ layer: 1 }, "Box mode's layer");
      await proto.toolbar("click", { name: "Box" });
      await dropped("Box pressed again");

      const selected = async () => {
        await box(proto, { x: 20, y: 110 }, { x: 300, y: 200 }, "2 items selected");
        await site.shows({ layer: 0, boxes: 0, dragged: [20, 110, 280, 90], badges: ["1", "2"], marks: [[40, 120, 100, 60], [160, 120, 100, 60]], events: [] }, "the box drawn, its items outlined and numbered, and no event the page's");
      };
      await selected();
      const pending = await proto.toolbar("read");
      assert.deepEqual([pending.controls.Box.pressed, pending.controls.Clear.disabled, pending.controls.Prompt.disabled, pending.controls.Send.disabled], [false, false, false, false]);
      // The keys typed in the box are the box's.
      await proto.toolbar("fill", { name: "Prompt", value: "wider" });
      await proto.toolbar("press", { value: "k" });
      await proto.toolbar("press", { value: "Enter" });
      assert.equal((await proto.toolbar("read")).controls.Prompt.value, "widerk\n");
      await site.shows({ events: [] }, "no key of the prompt's the page's");
      await proto.toolbar("press", { value: "Escape" });
      await dropped("Escape in the prompt");

      await selected();
      await proto.toolbar("click", { name: "Clear" });
      await dropped("Clear");

      // An Escape during a drag leaves its release the toolbar's still.
      await proto.toolbar("click", { name: "Box" });
      await drag(proto, { x: 5, y: 110 }, { x: 300, y: 200 });
      await dropped("Escape during a drag");
      await site.shows({ events: [] }, "no event of the dropped drag the page's");

      // With no mode the page has its pointer again.
      await proto.pointer("click", onSave);
      await until(() => site.events().includes("save click"), "the page's own click");
      assert.deepEqual(await proto.selections(), []);
    });

    test(`${engine}: a press on the layer whose release never comes costs the toolbar no click`, async (t) => {
      const proto = protoSession(t);
      let pressed = false;
      const site = await fixture(t, {
        "/": document_(pressing),
        "/pressed": (request, response) => {
          pressed = true;
          response.end();
        },
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await proto.toolbar("click", { name: "Box" });
      await until(() => pressed, "the page's press on the layer");
      await proto.toolbar("click", { name: "Box" });
      const read = await proto.toolbar("read");
      assert.deepEqual([read.controls.Box.pressed, read.controls.Clear.disabled], [false, true]);
    });
  }
});

describe("the toolbar seam", () => {
  for (const engine of engines) {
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
      assert.deepEqual(["Click", "Box", "Clear", "Prompt", "Send"].map((name) => running.controls[name].disabled), [true, true, true, true, true]);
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
