// The walk view's page (toolkits/frontend/walk-view/view/) in a second headless Chrome, driven by
// role and accessible name at a laptop's and a phone's size, against `walk-view serve` on fixture
// pages served on 127.0.0.1. A fixture page says what it saw in its title, which the view takes as
// its own.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createConnection, createServer } from "node:net";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { presets } from "../../toolkits/frontend/proto/catalogue.mjs";
import { chromePath, serveFixture } from "./helpers/chrome.mjs";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { children } from "./helpers/process.mjs";
import { startView, until } from "./helpers/walk-view.mjs";

const { chromium } = createRequire(import.meta.url)(join(repoRoot, "servers", "node_modules", "playwright-core"));

const laptop = { viewport: { width: 1440, height: 900 } };
const phone = { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true };

let browser;
before(async () => {
  browser = await chromium.launch({ executablePath: chromePath() });
});
after(() => browser?.close());

// What the view's page logged as an error, a refusal of its Content-Security-Policy included.
function watched(page) {
  const errors = [];
  page.on("console", (message) => message.type() === "error" && errors.push(message.text()));
  page.on("pageerror", (error) => errors.push(error.message));
  return errors;
}

// A viewer's device: a context of its own, closed with test `t`, and its page on the view's link.
async function open(t, link, device = laptop) {
  const context = await browser.newContext(device);
  t.after(() => context.close());
  const page = await context.newPage();
  page.errors = watched(page);
  await page.goto(link);
  return page;
}

const link = (view) => `${view.url}#${view.key}`;

async function fixture(t, pages) {
  const site = await serveFixture(pages);
  t.after(() => site.close());
  return site;
}

async function viewing(t, html, env) {
  const site = await fixture(t, { "/": html });
  return startView(t, { page: site.url, env });
}

// A page that says in its title its size and every press, in its own pixels.
const pressed = `<!doctype html><title>start</title><meta name=viewport content="width=device-width">
<style>body{margin:0;height:100vh;background:#e6007a}</style><script>
const seen = { presses: [] };
const say = () => (document.title = JSON.stringify({ ...seen, width: innerWidth, height: innerHeight, scale: devicePixelRatio, touch: matchMedia("(pointer: coarse)").matches }));
addEventListener("click", (event) => { seen.presses.push([event.clientX, event.clientY]); say(); });
addEventListener("resize", say);
// Touch is switched after the size is, with no resize of its own.
matchMedia("(pointer: coarse)").addEventListener("change", say);
addEventListener("DOMContentLoaded", say);
</script><body></body>`;

// What the walked page says, once `matches` it.
async function said(page, matches = () => true, what = "the page's word") {
  let title = "";
  return until(
    async () => {
      title = await page.title();
      if (!title.startsWith("{")) return null;
      const seen = JSON.parse(title);
      return matches(seen) && seen;
    },
    20_000,
    () => `no ${what}: the view's title is ${title}`,
  );
}

const picture = (page) => page.getByRole("img", { name: "The page" });

// The colour of the picture at a point given as fractions of its width and height.
const colourAt = (page, x, y) =>
  picture(page).evaluate(
    (canvas, at) => {
      const context = canvas.getContext("2d");
      return [...context.getImageData(Math.floor(at[0] * canvas.width), Math.floor(at[1] * canvas.height), 1, 1).data.slice(0, 3)];
    },
    [x, y],
  );

const isPink = ([r, g, b]) => r > 200 && g < 60 && b > 90 && b < 160;

// Where the page's point `(x, y)` is drawn in the view.
async function drawnAt(page, x, y, size) {
  const box = await picture(page).boundingBox();
  return [box.x + (x / size.width) * box.width, box.y + (y / size.height) * box.height];
}

// The picture drawn once the walked page has `width` x `height` and the view shows it.
async function sized(page, width, height) {
  const seen = await said(page, (s) => s.width === width && s.height === height, `page of ${width}x${height}`);
  await until(
    () => picture(page).evaluate((canvas, shape) => Math.abs(canvas.width / canvas.height - shape) < 0.01, width / height),
    20_000,
    () => `no picture of a ${width}x${height} page`,
  );
  return seen;
}

// The room the view gives its picture.
const room = (page) => page.getByRole("main").evaluate((main) => ({ width: main.clientWidth, height: main.clientHeight }));

// The page fitted to this screen and drawn.
async function fittedPicture(page) {
  await until(async () => (await picture(page).boundingBox()) !== null, 20_000, () => "no picture");
  const { width, height } = await room(page);
  const seen = await sized(page, width, height);
  await until(async () => isPink(await colourAt(page, 0.5, 0.5)), 20_000, () => "no picture of the page");
  return seen;
}

for (const [device, settings] of [["a laptop", laptop], ["a phone", phone]]) {
  test(`at ${device}'s size the link shows the page's picture, and a press reaches it there`, async (t) => {
    const view = await viewing(t, pressed);
    const page = await open(t, link(view), settings);
    const size = await fittedPicture(page);
    const [x, y] = await drawnAt(page, 100, 150, size);
    if (settings.hasTouch) await page.touchscreen.tap(x, y);
    else await page.mouse.click(x, y);
    const [[atX, atY]] = (await said(page, (seen) => seen.presses.length, "press")).presses;
    assert.ok(Math.abs(atX - 100) <= 2 && Math.abs(atY - 150) <= 2, `the press arrived at ${atX},${atY}`);
    assert.deepEqual(page.errors, []);
  });
}

const sizeChoice = (page) => page.getByRole("combobox", { name: "Size" });

for (const [device, settings] of [["a laptop", laptop], ["a phone", phone]]) {
  test(`a press on a page scaled down to fit ${device} reaches the right place`, async (t) => {
    const view = await viewing(t, pressed);
    const page = await open(t, link(view), settings);
    await fittedPicture(page);
    await sizeChoice(page).selectOption({ label: "Desktop 1920x1080" });
    const size = await sized(page, 1920, 1080);
    const box = await picture(page).boundingBox();
    const { width, height } = await room(page);
    assert.ok(box.width <= width && box.height <= height && box.width < 1920, `the picture is ${box.width}x${box.height}`);
    const [x, y] = await drawnAt(page, 1500, 900, size);
    if (settings.hasTouch) await page.touchscreen.tap(x, y);
    else await page.mouse.click(x, y);
    const [[atX, atY]] = (await said(page, (seen) => seen.presses.length, "press")).presses;
    // A pixel of the view is several of the page's on a phone.
    const off = 1920 / box.width + 2;
    assert.ok(Math.abs(atX - 1500) <= off && Math.abs(atY - 900) <= off, `the press arrived at ${atX},${atY}`);
  });
}

test("Fit this screen follows the window, resized or turned, and each preset gives its size", async (t) => {
  const view = await viewing(t, pressed);
  const page = await open(t, link(view));
  await fittedPicture(page);
  await page.setViewportSize({ width: 900, height: 700 });
  await fittedPicture(page);
  assert.equal((await room(page)).width, 900);
  for (const [name, { width, height, scale, mobile }] of Object.entries(presets).filter(([name]) => name !== "phone-small")) {
    const label = `${name[0].toUpperCase()}${name.slice(1)} ${width}x${height}`;
    await sizeChoice(page).selectOption({ label });
    await sized(page, width, height);
    await said(page, (seen) => seen.width === width && seen.scale === scale && seen.touch === mobile, `${label} at ${scale}, mobile ${mobile}`);
    // Never drawn larger than the page is.
    assert.ok((await picture(page).boundingBox()).width <= width);
  }
  // A chosen size stays through a resize and a reload.
  await page.setViewportSize({ width: 700, height: 900 });
  await page.reload();
  await sized(page, 1920, 1080);
  await sizeChoice(page).selectOption({ label: "Fit this screen" });
  await fittedPicture(page);

  const turned = await open(t, link(view), phone);
  await fittedPicture(turned);
  await turned.setViewportSize({ width: 844, height: 390 });
  await fittedPicture(turned);
  assert.equal((await room(turned)).width, 844);
});

// A long page that says how far it has scrolled, what it was sent and whether it has touch.
const long = `<!doctype html><title>start</title><meta name=viewport content="width=device-width">
<style>body{margin:0;background:#e6007a}div{height:5000px}</style><script>
const seen = { scroll: 0, sent: [] };
const say = () => (document.title = JSON.stringify({ ...seen, width: innerWidth, height: innerHeight, touch: matchMedia("(pointer: coarse)").matches }));
for (const type of ["touchstart", "wheel", "click"]) addEventListener(type, () => { seen.sent.includes(type) || seen.sent.push(type); say(); }, { passive: true });
addEventListener("scroll", () => { seen.scroll = Math.round(scrollY); say(); });
addEventListener("resize", say);
addEventListener("DOMContentLoaded", say);
</script><body><div></div></body>`;

// One finger put down on the picture, drawn up by `by` of the view's pixels, and lifted.
async function drag(page, by) {
  const box = await picture(page).boundingBox();
  const cdp = await page.context().newCDPSession(page);
  const x = box.x + box.width / 2;
  const from = box.y + box.height * 0.8;
  const touch = (type, y) => cdp.send("Input.dispatchTouchEvent", { type, touchPoints: y === undefined ? [] : [{ x, y }] });
  await touch("touchStart", from);
  for (let step = 1; step <= 10; step++) {
    await touch("touchMove", from - (by * step) / 10);
    await sleep(16);
  }
  await touch("touchEnd");
  await cdp.detach();
}

test("a finger's drag scrolls by touches with touch on, and by the wheel with it off, where a tap clicks", async (t) => {
  const view = await viewing(t, long);
  const page = await open(t, link(view), phone);
  await fittedPicture(page);
  await drag(page, 300);
  const touched = await said(page, (seen) => seen.scroll > 200, "scroll by touch");
  assert.ok(touched.touch && touched.sent.includes("touchstart") && !touched.sent.includes("wheel"), JSON.stringify(touched));

  await page.getByRole("button", { name: "Reload" }).click();
  await sizeChoice(page).selectOption({ label: "Laptop 1440x900" });
  await said(page, (seen) => seen.width === 1440, "laptop page");
  await sized(page, 1440, 900);
  const before = (await said(page)).scroll;
  // 1440 px of page drawn over 390 of the view: the page follows the finger.
  await drag(page, 100);
  const wheeled = await said(page, (seen) => seen.scroll > before + 250, "scroll by the wheel");
  assert.ok(wheeled.sent.includes("wheel") && !wheeled.touch, JSON.stringify(wheeled));
  assert.ok(!wheeled.sent.includes("click"), "a drag clicked");
  const box = await picture(page).boundingBox();
  await page.touchscreen.tap(box.x + box.width / 2, box.y + box.height / 2);
  await said(page, (seen) => seen.sent.includes("click"), "click by a tap");
  assert.deepEqual(page.errors, []);
});

const linked = (title, body) =>
  `<!doctype html><title>${title}</title><meta name=viewport content="width=device-width"><style>body{margin:0;background:#e6007a}a{display:block;height:200px}</style>${body}`;

test("Back, Forward, Reload and the address field lead between the walk's pages", async (t) => {
  const site = await fixture(t, {
    "/": linked("Stalls", '<a href="/vendors">vendors</a>'),
    "/vendors": linked("Vendors", "<script>sessionStorage.n = Number(sessionStorage.n ?? 0) + 1; document.title = 'Vendors ' + sessionStorage.n</script>"),
  });
  const view = await startView(t, { page: site.url });
  const page = await open(t, link(view));
  const shows = (title) => until(async () => (await page.title()) === title, 20_000, () => `not on ${title}`);
  const address = page.getByRole("textbox", { name: "Address" });
  const button = (name) => page.getByRole("button", { name });
  await shows("Stalls");
  await until(async () => (await address.inputValue()) === site.url, 20_000, () => "no address");
  await until(async () => isPink(await colourAt(page, 0.5, 0.5)), 20_000, () => "no picture of the page");
  await picture(page).click({ position: { x: 100, y: 100 } });
  await shows("Vendors 1");
  await button("Back").click();
  await shows("Stalls");
  await button("Forward").click();
  await shows("Vendors 1").catch(() => shows("Vendors 2"));
  const before = await page.title();
  await button("Reload").click();
  await until(async () => (await page.title()) !== before, 20_000, () => "not loaded again");

  // Typed over while the page's own address does not replace it, and sent with Enter.
  await address.fill("/");
  await address.press("Enter");
  await shows("Stalls");
  await address.fill(`localhost:1/elsewhere`);
  await address.press("Enter");
  await page.getByText("That page is not part of this walk.").waitFor();
  await address.fill(`${site.url.replace("http://", "")}vendors`);
  await address.press("Enter");
  await until(async () => (await page.title()).startsWith("Vendors"), 20_000, () => "not on Vendors");
  // Escape puts the page's address back.
  await address.fill("half typed");
  await address.press("Escape");
  assert.equal(await address.inputValue(), `${site.url}vendors`);
  assert.deepEqual(page.errors, []);
});

const words = {
  connecting: "Opening the page...",
  refused: "This link has ended. Ask for a new one in Discord.",
  moved: "This walk is open on another device.",
  lost: "Connection lost. Trying again...",
  over: "The walk is over. You can close this page.",
  stopped: "The page stopped on the server. Ask in Discord to start the walk again.",
};

const says = (page, phase) => page.getByText(words[phase], { exact: true }).waitFor({ timeout: 30_000 });
const useItHere = (page) => page.getByRole("button", { name: "Use it here" });
const live = async (page) => {
  await until(async () => (await page.getByRole("button", { name: "Back" }).isEnabled()) && isPink(await colourAt(page, 0.5, 0.5)), 30_000, () => "not live");
  assert.ok(await page.locator("#words").isHidden(), "words over a live picture");
};

test("the key leaves the address at once, and a reload still opens the view", async (t) => {
  const view = await viewing(t, pressed);
  const page = await open(t, link(view));
  assert.equal(page.url(), view.url);
  await live(page);
  await page.reload();
  await live(page);
  assert.equal(page.url(), view.url);
  // A new link opened in the same tab, which changes only what follows "#".
  await page.goto(`${view.url}#wrong`);
  await says(page, "refused");
  await page.goto(link(view));
  await live(page);
  assert.deepEqual(page.errors, []);
});

test("no key and a wrong key each say the link has ended", async (t) => {
  const view = await viewing(t, pressed);
  for (const address of [view.url, `${view.url}#wrong`]) {
    const page = await open(t, address);
    await says(page, "refused");
    assert.ok(await page.getByRole("button", { name: "Back" }).isDisabled());
    assert.ok(await useItHere(page).isHidden());
    assert.deepEqual(page.errors, []);
  }
});

test("a second device takes the view over, and Use it here takes it back", async (t) => {
  const view = await viewing(t, pressed);
  const first = await open(t, link(view));
  await live(first);
  const second = await open(t, link(view), phone);
  await live(second);
  await says(first, "moved");
  await first.keyboard.press("Tab");
  assert.deepEqual(await focusedControl(first).then(({ name, ring }) => [name, ring]), ["Use it here", true]);
  await useItHere(first).click();
  await live(first);
  await says(second, "moved");
  assert.ok((await useItHere(second).boundingBox()).height >= 44, "Use it here on touch");
  // Neither takes it back by itself.
  await sleep(3000);
  assert.ok(await useItHere(second).isVisible());
  assert.ok(await useItHere(first).isHidden());
  assert.deepEqual([...first.errors, ...second.errors], []);
});

// The view's port behind a line of its own, which a test can cut, silence or hold the WebSocket of.
async function line(t, view) {
  const sockets = new Set();
  const state = { down: false, silent: false, held: false };
  const server = createServer((near) => {
    if (state.down) return near.destroy();
    const far = createConnection(view.port, "127.0.0.1");
    for (const socket of [near, far]) {
      sockets.add(socket);
      socket.on("error", () => {});
      socket.on("close", () => (sockets.delete(socket), near.destroy(), far.destroy()));
    }
    near.on("data", (data) => (state.held && data.includes("GET /socket")) || state.silent || far.write(data));
    far.on("data", (data) => state.silent || near.write(data));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const cut = () => sockets.forEach((socket) => socket.destroy());
  t.after(() => (cut(), server.close()));
  return {
    link: `http://127.0.0.1:${server.address().port}/#${view.key}`,
    state,
    cut: () => ((state.down = true), cut()),
    restore: () => (state.down = false),
  };
}

test("a dropped line says so and the view connects again by itself, a silent one too", async (t) => {
  const view = await viewing(t, pressed);
  const through = await line(t, view);
  const page = await open(t, through.link);
  await live(page);
  through.cut();
  await says(page, "lost");
  // It stays said through the tries that fail.
  await sleep(4000);
  assert.ok(await page.getByText(words.lost).isVisible());
  through.restore();
  await live(page);

  through.state.silent = true;
  await says(page, "lost");
  through.state.silent = false;
  await live(page);
});

test("a device whose line dropped does not take the view back from a later one", async (t) => {
  const view = await viewing(t, pressed);
  const through = await line(t, view);
  const first = await open(t, through.link);
  await live(first);
  through.cut();
  await says(first, "lost");
  const second = await open(t, link(view));
  await live(second);
  through.restore();
  await says(first, "moved");
  await sleep(2000);
  assert.ok(await useItHere(second).isHidden());
  await live(second);
});

test("the view says it is opening, that the walk is over, and that the page stopped", async (t) => {
  const view = await viewing(t, pressed);
  const through = await line(t, view);
  through.state.held = true;
  const waiting = await open(t, through.link);
  await says(waiting, "connecting");

  const page = await open(t, link(view));
  await live(page);
  view.child.kill("SIGTERM");
  await says(page, "over");
  await sleep(2000);
  assert.ok(await page.getByText(words.over).isVisible());
  assert.deepEqual(page.errors, []);

  const other = await viewing(t, pressed);
  const stopping = await open(t, link(other));
  await live(stopping);
  process.kill(Number(children(other.child.pid)[0]), "SIGKILL");
  await says(stopping, "stopped");
  assert.deepEqual(stopping.errors, []);
});

// A page that says what its fields hold, the last keys it was sent and what was held with each.
// The view takes 4096 characters of a title at most, so a long field is told by its length.
const typing = `<!doctype html><title>start</title><meta name=viewport content="width=device-width">
<style>body{margin:0;height:100vh;background:#e6007a}input,textarea{display:block;margin:0;width:300px;height:60px;font:16px sans-serif}</style>
<form><input aria-label=name></form><textarea></textarea><script>
const seen = { keys: [], sent: 0 };
const [name, area] = [document.querySelector("input"), document.querySelector("textarea")];
const say = () => (document.title = JSON.stringify({ ...seen, name: name.value, area: area.value.slice(0, 200), long: area.value.length, on: document.activeElement.tagName, width: innerWidth, height: innerHeight }));
addEventListener("keydown", (e) => { seen.keys = [...seen.keys, (e.ctrlKey ? "Control+" : "") + (e.metaKey ? "Meta+" : "") + (e.shiftKey ? "Shift+" : "") + e.key].slice(-8); say(); });
addEventListener("submit", (e) => { e.preventDefault(); seen.sent++; say(); });
for (const type of ["input", "focusin", "resize", "DOMContentLoaded"]) addEventListener(type, say);
</script></body>`;

const keyboardButton = (page) => page.getByRole("button", { name: "Keyboard" });
const field = (page) => page.getByRole("textbox", { name: "Type in the page" });
const focused = (locator) => locator.evaluate((element) => element === document.activeElement);

// A press on the walked page's point (x, y), by tap or click as the device has.
async function pressAt(page, x, y) {
  const at = await drawnAt(page, x, y, await said(page));
  if (await page.evaluate(() => matchMedia("(pointer: coarse)").matches)) await page.touchscreen.tap(...at);
  else await page.mouse.click(...at);
}

test("on a phone Keyboard opens the hidden field inside the tap, and what is typed reaches the page", async (t) => {
  const view = await viewing(t, typing);
  const page = await open(t, link(view), phone);
  await fittedPicture(page);
  await keyboardButton(page).evaluate((button) =>
    button.addEventListener("click", () => (window.inTap = document.activeElement.getAttribute("aria-label"))),
  );
  await pressAt(page, 100, 30);
  await said(page, (seen) => seen.on === "INPUT", "field pressed");
  // A tap on the picture alone opens no keyboard.
  assert.ok(!(await focused(field(page))));
  await keyboardButton(page).tap();
  assert.equal(await page.evaluate(() => window.inTap), "Type in the page");
  assert.ok(await focused(field(page)));
  assert.equal(await keyboardButton(page).getAttribute("aria-pressed"), "true");

  // A phone's keyboard names no key: it writes into the field, composing a word as it goes.
  const cdp = await page.context().newCDPSession(page);
  for (const text of ["h", "he", "hrl"]) await cdp.send("Input.imeSetComposition", { text, selectionStart: text.length, selectionEnd: text.length });
  await cdp.send("Input.insertText", { text: "hello 你好 🎪" });
  await said(page, (seen) => seen.name === "hello 你好 🎪", "composed words");
  const rub = () => field(page).evaluate(() => document.execCommand("delete"));
  for (let i = 0; i < 3; i++) await rub();
  await said(page, (seen) => seen.name === "hello 你", "three rubbed out");
  // More than the field itself holds.
  for (let i = 0; i < 12; i++) await rub();
  await said(page, (seen) => seen.name === "", "all rubbed out");
  await cdp.send("Input.insertText", { text: "Ann" });
  // Keys a keyboard does name.
  await page.keyboard.type(" Lee!");
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Enter");
  const seen = await said(page, (s) => s.sent === 1, "form sent");
  assert.equal(seen.name, "Ann Lee");
  // The picture pressed with the keyboard open leaves it open.
  await pressAt(page, 100, 90);
  await said(page, (s) => s.on === "TEXTAREA", "the other field");
  assert.ok(await focused(field(page)));
  await keyboardButton(page).tap();
  assert.ok(!(await focused(field(page))));
  assert.deepEqual(page.errors, []);
});

test("on a laptop there is no Keyboard button, keys go to the page pressed, and Escape twice leaves it", async (t) => {
  const view = await viewing(t, typing);
  const context = await browser.newContext(laptop);
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: view.url.slice(0, -1) });
  t.after(() => context.close());
  const page = await context.newPage();
  const errors = watched(page);
  await page.goto(link(view));
  await fittedPicture(page);
  assert.ok(await keyboardButton(page).isHidden());
  await pressAt(page, 100, 30);
  await page.keyboard.type("Ann");
  await page.keyboard.press("Tab");
  await page.keyboard.type("one");
  await page.keyboard.press("Enter");
  await page.keyboard.type("two");
  await said(page, (seen) => seen.name === "Ann" && seen.area === "one\ntwo", "typed");
  // What the browser does on a switch to another window and back, which is no arrival by keyboard.
  await page.getByRole("textbox", { name: "Type in the page" }).evaluate((field) => {
    field.dispatchEvent(new FocusEvent("blur"));
    field.dispatchEvent(new FocusEvent("focus"));
  });
  assert.ok(await page.getByRole("status").isHidden(), "the way out was said again");
  // The page's own paste finds nothing to add: the words come once.
  await page.evaluate(() => navigator.clipboard.writeText(" pasted\r\nover two lines"));
  await page.keyboard.press("ControlOrMeta+v");
  await said(page, (seen) => seen.area === "one\ntwo pasted\nover two lines", "pasted");
  await page.evaluate(() => navigator.clipboard.writeText(", again"));
  await page.keyboard.press("Shift+Insert");
  await said(page, (seen) => seen.area === "one\ntwo pasted\nover two lines, again", "pasted by Shift+Insert");
  // The walk view runs on Linux, where Control edits: on a Mac the walked page runs on macOS too,
  // and takes none of the shortcuts it is sent.
  if (process.platform !== "darwin") {
    await page.keyboard.press("Control+a");
    await page.keyboard.press("Backspace");
    await said(page, (seen) => seen.area === "", "all taken");
    // A paste too long for one message arrives whole.
    await page.evaluate(() => navigator.clipboard.writeText("b".repeat(25_000)));
    await page.keyboard.press("Control+v");
    await page.keyboard.type("end");
    await said(page, (seen) => seen.long === 25_003, "a long paste whole");
    await page.keyboard.press("Control+a");
    await page.keyboard.press("Control+x");
    await said(page, (seen) => seen.area === "", "cut");
  }

  await page.keyboard.press("Escape");
  await page.keyboard.press("Escape");
  assert.ok(await focused(page.getByRole("textbox", { name: "Address" })));
  assert.deepEqual(errors, []);
});

test("on a Mac, Command with A, C, V, X and Z arrives as Control, and a paste arrives as text", async (t) => {
  const view = await viewing(t, typing);
  const userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.0 Safari/605.1.15";
  const page = await open(t, link(view), { ...laptop, userAgent });
  await fittedPicture(page);
  await pressAt(page, 100, 30);
  await page.keyboard.type("Ann");
  for (const key of ["a", "c", "v", "x", "z"]) await page.keyboard.press(`Meta+${key}`);
  await page.keyboard.press("Meta+Shift+z");
  // Another Command shortcut is the viewer's own browser's, Command+Y among them.
  await page.keyboard.press("Meta+l");
  await page.keyboard.press("Meta+y");
  await page.keyboard.press("y");
  const seen = await said(page, (s) => s.keys.at(-1) === "y", "the last key");
  assert.deepEqual(seen.keys.slice(-7), ["Control+a", "Control+c", "Control+v", "Control+x", "Control+z", "Control+Shift+z", "y"]);
  // Control+Y is the page's.
  await page.keyboard.press("Control+y");
  await said(page, (s) => s.keys.at(-1) === "Control+y", "Control+Y");
  await field(page).evaluate((element) => {
    const clipboardData = new DataTransfer();
    clipboardData.setData("text/plain", " from the Mac");
    element.dispatchEvent(new ClipboardEvent("paste", { clipboardData, bubbles: true, cancelable: true }));
  });
  await said(page, (s) => s.name.endsWith(" from the Mac"), "paste");
});

const delayLine = (page) => page.getByText(/^Delay: /);

test("on the try page the delay line shows a median and a largest, and each connection's figures are kept", async (t) => {
  const state = join(tempDir("walk-view-tries"), "state");
  const view = await startView(t, { try: true, env: { WALK_VIEW_STATE_DIR: state } });
  const page = await open(t, link(view));
  await page.getByRole("img", { name: "The page" }).waitFor();
  await until(async () => (await page.title()) === "Try the walk view", 20_000, () => "not the try page");
  assert.equal(await delayLine(page).textContent(), "Delay: press the page to measure");

  // The tile, across the page's middle, changes colour on each press.
  const box = await picture(page).boundingBox();
  const tile = { x: box.width / 2 - 200, y: 130 };
  const colour = () => colourAt(page, tile.x / box.width, tile.y / box.height);
  await until(async () => (await colour()).join() !== "0,0,0", 20_000, () => "no picture");
  for (let press = 1; press <= 3; press++) {
    const before = (await colour()).join();
    await picture(page).click({ position: tile });
    await until(async () => (await colour()).join() !== before, 20_000, () => `press ${press}: the tile stayed ${before}`);
  }
  const shown = /^Delay: (\d+) ms, slowest (\d+) ms$/;
  await until(async () => shown.test(await delayLine(page).textContent()), 20_000, () => "no figures");

  // A phone takes over, which ends the laptop's connection, and a wrong link opened on the phone
  // ends the phone's.
  const second = await open(t, link(view), phone);
  await says(page, "moved");
  await second.getByText("Delay: press the page to measure").waitFor();
  // Until the first picture the veil takes the taps.
  await second.getByText("Opening the page...").waitFor({ state: "hidden" });
  await second.touchscreen.tap(100, 300);
  await until(async () => shown.test(await delayLine(second).textContent()), 20_000, () => "no figures on the phone");
  const [, median, slowest] = shown.exec(await delayLine(second).textContent()).map(Number);
  // A link that has ended is no try.
  await second.goto(`${view.url}#wrong`);
  await says(second, "refused");
  assert.equal(await delayLine(second).isVisible(), false);
  view.child.kill("SIGTERM");
  await view.exited;

  const lines = readFileSync(join(state, "tries.jsonl"), "utf8").trim().split("\n").map(JSON.parse);
  assert.equal(lines.length, 2);
  const [laptopTry, phoneTry] = lines;
  assert.deepEqual([laptopTry.presses, laptopTry.width, laptopTry.height, laptopTry.touch], [3, 1440, 900, false]);
  assert.ok(laptopTry.median_ms > 0 && laptopTry.slowest_ms >= laptopTry.median_ms && laptopTry.slowest_ms < 20_000, JSON.stringify(laptopTry));
  assert.deepEqual(
    [phoneTry.presses, phoneTry.median_ms, phoneTry.slowest_ms, phoneTry.width, phoneTry.height, phoneTry.touch],
    [1, median, slowest, 390, 844, true],
  );
  assert.ok(Date.parse(phoneTry.at) >= Date.parse(laptopTry.at));
  assert.deepEqual([...page.errors, ...second.errors], []);
});

test("the delay line's figures are of the last 50 presses", async (t) => {
  const view = await startView(t, { try: true, env: { WALK_VIEW_STATE_DIR: tempDir("walk-view-tries") } });
  const page = await open(t, link(view));
  const figures = await page.evaluate(async () => {
    const { delayLine } = await import("/delay.js");
    let now = 0;
    performance.now = () => now;
    const line = {};
    let said;
    const delay = delayLine(line, (figures) => (said = figures));
    delay.start();
    // Ten slow presses, then fifty that took 11 to 60 ms.
    for (let n = 1; n <= 60; n++) {
      delay.pressed(n);
      now += n <= 10 ? 5000 : n;
      delay.drawn(n);
    }
    return { ...said, text: line.textContent };
  });
  assert.deepEqual(figures, { presses: 60, median: 36, slowest: 60, text: "Delay: 36 ms, slowest 60 ms" });
});

test("a walk's view has no delay line and keeps no figures", async (t) => {
  const state = join(tempDir("walk-view-walk"), "state");
  const view = await viewing(t, pressed, { WALK_VIEW_STATE_DIR: state });
  const page = await open(t, link(view));
  await fittedPicture(page);
  await picture(page).click();
  await said(page, (seen) => seen.presses.length, "press");
  assert.ok(await delayLine(page).isHidden());
  view.child.kill("SIGTERM");
  await view.exited;
  assert.ok(!existsSync(state));
});

// The control that has the focus, by the name a screen reader gives it, and whether its ring shows.
const focusedControl = (page) =>
  page.evaluate(() => {
    const element = document.activeElement;
    const name = element.getAttribute("aria-label") || element.textContent.trim();
    const ringOn = element.id === "field" ? getComputedStyle(element.closest("main"), "::after") : getComputedStyle(element);
    const style = ringOn.borderStyle === "solid" && element.id === "field" ? "solid" : ringOn.outlineStyle;
    const { top, left, height } = element.getBoundingClientRect();
    return { name, ring: style !== "none", top, left, height };
  });

const controls = (touch) => [
  ["button", "Back"],
  ["button", "Forward"],
  ["button", "Reload"],
  ["textbox", "Address"],
  ["combobox", "Size"],
  ...(touch ? [["button", "Keyboard"]] : []),
  ["textbox", "Type in the page"],
];

test("every control has a name, is reached by Tab with a ring, and is at least 44 px high on touch", async (t) => {
  const view = await viewing(t, pressed);
  for (const device of [laptop, phone, { viewport: { width: 768, height: 1024 }, isMobile: true, hasTouch: true }]) {
    const page = await open(t, link(view), device);
    await fittedPicture(page);
    const touch = device.hasTouch === true;
    for (const [role, name] of controls(touch)) {
      const control = page.getByRole(role, { name, exact: true });
      assert.equal(await control.count(), 1, name);
      // The field that is not seen is reached through the picture or the Keyboard button.
      if (touch && name !== "Type in the page") {
        const box = await control.boundingBox();
        assert.ok(box.height >= 44 && box.width >= 44, `${name} is ${box.width}x${box.height} at ${device.viewport.width}`);
      }
    }
    const reached = [];
    let last;
    for (let i = 0; i < controls(touch).length; i++) {
      await page.keyboard.press("Tab");
      const next = await focusedControl(page);
      const { name, ring, top, left } = next;
      assert.ok(ring, `no ring on ${name} at ${device.viewport.width}`);
      reached.push(name);
      // In the order the toolbar is read: along its line, then on the next.
      if (name === "Type in the page") continue;
      if (last) assert.ok(top >= last.top + last.height || (Math.abs(top - last.top) < 2 && left > last.left), `Tab goes back from ${last.name} to ${name} at ${device.viewport.width}`);
      last = next;
    }
    assert.deepEqual(reached.sort(), controls(touch).map(([, name]) => name).sort(), `at ${device.viewport.width}`);
    // With the field focused, the view does not scroll sideways.
    await page.getByRole("textbox", { name: "Type in the page" }).focus();
    const narrowEnough = await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth);
    assert.ok(narrowEnough, "the view scrolls sideways");
    await page.close();
  }
});

test("a toolbar button shows it is under the pointer and held, and the browser's bar takes the toolbar's colour", async (t) => {
  const view = await viewing(t, pressed);
  const page = await open(t, link(view));
  await fittedPicture(page);
  const back = page.getByRole("button", { name: "Back", exact: true });
  const look = () =>
    back.evaluate((button) => {
      const { borderTopColor, backgroundColor, touchAction } = getComputedStyle(button);
      return { borderTopColor, backgroundColor, touchAction };
    });
  const rest = await look();
  // Two taps in a row are two presses, never a zoom of the view.
  assert.equal(rest.touchAction, "manipulation");
  await back.hover();
  assert.notEqual((await look()).borderTopColor, rest.borderTopColor, "nothing changes under the pointer");
  await page.mouse.down();
  assert.notEqual((await look()).backgroundColor, rest.backgroundColor, "nothing changes while held");
  await page.mouse.up();
  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme });
    const [bar, theme] = await page.evaluate(() => {
      const meta = [...document.querySelectorAll('meta[name="theme-color"]')].find((each) => matchMedia(each.media).matches);
      const probe = document.body.appendChild(document.createElement("i"));
      probe.style.color = meta?.content ?? "transparent";
      const colours = [getComputedStyle(document.querySelector(".bar")).backgroundColor, getComputedStyle(probe).color];
      probe.remove();
      return colours;
    });
    assert.equal(theme, bar, colorScheme);
  }
});
