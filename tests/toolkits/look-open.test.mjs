// `look open` (servers/look/open.mjs): the server of an opened prototype, the team's page around it,
// the unit it runs as, on a host with stub systemd and Tailscale, and what a page of data can reach
// from its frame in three browser engines.
import test from "node:test";
import assert from "node:assert/strict";
import dgram from "node:dgram";
import { existsSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { join } from "node:path";
import { launchedDriver } from "../../toolkits/frontend/proto/launched.mjs";
import { playwright } from "../../toolkits/frontend/proto/playwright.mjs";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { lacking } from "./helpers/proto.mjs";
import { roundOf, servePages } from "./helpers/look-open.mjs";
import { fakeHost } from "./helpers/walk-view-host.mjs";
import { until } from "./helpers/walk-view.mjs";

const { chromium } = createRequire(join(repoRoot, "servers/package.json"))("playwright-core");
const browserless = process.env.CI !== "true" && !existsSync(chromium.executablePath())
  && "no headless Chromium: toolkits/frontend/scripts/proto install";
const drawn = { skip: browserless };

const LOOK_UNIT = "agent-team-look";
const optionBody = (...options) => options.map((option) =>
  ["p", { "data-when": `layout=${option.toLowerCase()}` }, [`Page ${option}`]]);
const round = (options, more) => roundOf({ options, body: optionBody(...options), ...more });

async function openPage(t, link, context = {}) {
  const browser = await chromium.launch();
  t.after(() => browser.close());
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 800 }, ...context }))
    .newPage();
  const errors = [];
  page.on("console", (message) => message.type() === "error" && errors.push(message.text()));
  await page.goto(link);
  return { page, errors };
}

const showing = (page, option) => page.frameLocator(`iframe[title="Option ${option}"]`)
  .getByText(`Page ${option}`, { exact: true }).waitFor();

test("open: a page's address answers once, a wrong key is refused, and so is the internet", async (t) => {
  const { url, key } = await servePages(t, [round(["A", "B"])]);
  const get = (path, headers = {}) => fetch(`${url}${path}`, { headers });
  const status = async (...args) => (await get(...args)).status;

  const { address } = await (await get("/once?option=B", { "look-key": key })).json();
  const first = await get(address);
  assert.equal(first.status, 200);
  assert.match(first.headers.get("content-security-policy"), /default-src 'none'/);
  assert.equal(await status(address), 404);

  assert.equal(await status("/once?option=B", { "look-key": "0".repeat(key.length) }), 401);
  assert.equal(await status("/once?option=B"), 401);
  assert.equal(await status("/status"), 401);
  assert.equal(await status("/once?option=C", { "look-key": key }), 404);

  const again = await (await get("/once?option=A", { "look-key": key })).json();
  const internet = { "look-key": key, "tailscale-funnel-request": "?1" };
  for (const path of ["/", "/status", "/once?option=A", again.address]) {
    assert.equal(await status(path, internet), 403, path);
  }
  assert.equal(await status(again.address), 200, "a refused request spends no address");
  assert.equal((await fetch(`${url}/`, { method: "POST" })).status, 405);
});

test("open: each option's button draws it by mouse and keyboard at a desktop's size", drawn, async (t) => {
  const { link } = await servePages(t, [round(["A", "B", "C"])]);
  const { page, errors } = await openPage(t, link);
  await showing(page, "A");
  assert.equal(new URL(page.url()).hash, "", "the key is out of the address");
  for (const option of ["B", "C", "A"]) {
    await page.getByRole("button", { name: option, exact: true }).click();
    await showing(page, option);
    assert.deepEqual(await page.locator("button[aria-pressed=true]").allTextContents(), [option]);
  }
  await page.getByRole("button", { name: "A", exact: true }).focus();
  await page.keyboard.press("Tab");
  await page.keyboard.press("Enter");
  await showing(page, "B");
  await page.keyboard.press("Tab");
  await page.keyboard.press("Space");
  await showing(page, "C");
  await page.reload();
  await showing(page, "C");
  assert.deepEqual(errors, []);
});

test("open: each option's button draws it by touch at a phone's size", drawn, async (t) => {
  const { link } = await servePages(t, [round(["A", "B"])], { option: "B" });
  const { page, errors } = await openPage(t, link, {
    viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2,
  });
  await showing(page, "B");
  await page.getByRole("button", { name: "A", exact: true }).tap();
  await showing(page, "A");
  for (const button of await page.getByRole("button").all()) {
    assert.ok((await button.boundingBox()).height >= 44);
  }
  const frame = await page.locator("iframe").boundingBox();
  assert.equal(frame.width, 390, "the page has the phone's own width");
  assert.equal(Math.round(frame.y + frame.height), 844);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
  assert.deepEqual(errors, []);
});

test("open: a page.json with anything outside the list is not drawn, and the view says so", drawn, async (t) => {
  const { link } = await servePages(t, [roundOf({
    options: ["A"], body: [["p", {}, ["Total"]], ["img", { src: "http://127.0.0.1:9/" }]],
  })]);
  const { page } = await openPage(t, link);
  const body = page.frameLocator("iframe").locator("body");
  await body.filter({ hasText: "not allowed" }).waitFor();
  assert.match(await body.innerText(), /^not allowed: img/);
});

test("open: a link that has ended says so and names the way to a new one", drawn, async (t) => {
  const { url, link, child } = await servePages(t, [round(["A", "B"])]);
  const { page } = await openPage(t, `${url}/#${"0".repeat(32)}`);
  const words = page.getByRole("status");
  await words.filter({ hasText: "This link has ended. Ask for a new one in Discord." }).waitFor();
  await page.goto(link);
  await showing(page, "A");
  child.kill();
  await until(() => child.exitCode !== null || child.signalCode, 10_000, () => "look serve goes on");
  await page.getByRole("button", { name: "B", exact: true }).click();
  await words.filter({ hasText: "The prototype does not answer." }).waitFor();
});

test("open: hours with no option loaded end the server and free its port", async (t) => {
  const { url, child, output, hasState } = await servePages(t, [round(["A"])], { env: { LOOK_POLL_MS: "2" } });
  await until(() => child.exitCode !== null, 20_000, () => "look serve goes on with nobody there");
  assert.equal(child.exitCode, 0);
  assert.match(output(), /no option loaded for too long/);
  assert.equal(hasState(), false);
  await assert.rejects(fetch(url));
});

test("look open: two directories are behind one link, and status and close say no key", async (t) => {
  const host = fakeHost(t);
  const [first, second] = [round(["A", "B"]), round(["C1", "C2"], { round: 2 })];
  const opened = await host.look(["open", "--dir", first, "--dir", second, "--option", "B"]);
  assert.equal(opened.status, 0, opened.stderr);
  const [, key] = /^http:\/\/team-host\.example\.ts\.net\/#([\w-]{22})$/m.exec(opened.stdout) ?? [];
  assert.ok(key, opened.stdout);
  const { port } = JSON.parse(readFileSync(join(host.lookDir, "state.json"), "utf8"));
  const status = await fetch(`http://127.0.0.1:${port}/status`, { headers: { "look-key": key } });
  const { options, option } = await status.json();
  assert.deepEqual([options, option], [["A", "B", "C1", "C2"], "B"]);

  const said = await host.look(["status"]);
  assert.match(said.stdout, /a prototype is open since .*options A, B, C1, C2/);
  assert.match(said.stdout, /no option loaded yet/);
  assert.doesNotMatch(said.stdout, /the last one loaded/);
  assert.ok(!said.stdout.includes(key) && !said.stderr.includes(key));
  const loading = await fetch(`http://127.0.0.1:${port}/once?option=B`, { headers: { "look-key": key } });
  assert.equal(loading.status, 200);
  assert.match((await host.look(["status"])).stdout, /the last one loaded \d+ s ago/);

  const pid = host.running(LOOK_UNIT);
  const next = await host.look(["open", "--dir", first, "--dir", second]);
  assert.equal(next.status, 0, next.stderr);
  assert.match(next.stdout, /closed the prototype that was open/);
  assert.ok(!next.stdout.includes(key), "a new start has a new key");
  assert.notEqual(host.running(LOOK_UNIT), pid);
  assert.throws(() => process.kill(pid, 0), { code: "ESRCH" });
  const latest = JSON.parse(readFileSync(join(host.lookDir, "state.json"), "utf8"));
  const drawnFirst = await fetch(`http://127.0.0.1:${latest.port}/status`, { headers: { "look-key": latest.key } });
  assert.equal((await drawnFirst.json()).option, "C1", "the first of the latest round");

  const closed = await host.look(["close"]);
  assert.match(closed.stdout, /closed/);
  assert.equal(host.running(LOOK_UNIT), null);
  await assert.rejects(fetch(`http://127.0.0.1:${latest.port}/`));
  assert.match((await host.look(["status"])).stdout, /no prototype is open/);
  assert.match((await host.look(["close"])).stdout, /no prototype is open/);
});

test("look open refuses what it cannot open, and starts nothing", async (t) => {
  const host = fakeHost(t);
  const refused = async (args, reason, env) => {
    const { status, stdout, stderr } = await host.look(["open", ...args], { env });
    assert.equal(status, 1, stdout);
    assert.match(stderr, reason);
    assert.doesNotMatch(stdout, /http/);
    assert.deepEqual(host.units(), []);
  };
  const dir = round(["A", "B"]);
  await refused(["--dir", dir, "--dir", round(["B"])], /option B is in both/);
  const bare = round(["A"]);
  rmSync(join(bare, "page.json"));
  await refused(["--dir", bare], /no page/);
  await refused(["--dir", dir, "--option", "Z"], /no option Z: there is A, B/);
  await refused(["--dir", dir], /only the coordinator/, { AGENT_TEAM_ROLE: "builder" });
  const closing = await host.look(["close"], { env: { AGENT_TEAM_ROLE: "planner" } });
  assert.equal(closing.status, 1);
  assert.match(closing.stderr, /only the coordinator/);
  host.tailnet((tailnet) => { tailnet.status.Self.Tags = []; });
  await refused(["--dir", dir], /no link: /);
  host.withoutTailscale();
  await refused(["--dir", dir], /no link: Tailscale is not set up here/);
  host.noUserManager();
  await refused(["--dir", dir], /only on Linux with a user manager/);
});

test("look open leaves a running walk view alone and names what ends it", drawn, async (t) => {
  const host = fakeHost(t);
  const tried = await host.run(["try"]);
  assert.equal(tried.status, 0, tried.stderr);
  const pid = host.running();
  const { status, stderr } = await host.look(["open", "--dir", round(["A"])]);
  assert.equal(status, 1);
  assert.match(stderr, /walk-view stop/);
  assert.equal(host.running(), pid);
  assert.equal(host.running(LOOK_UNIT), null);
});

// The ways out of a page. Each names the address `to`; `control` is plain markup of it, and `page`
// the same tried in a page of data, by hand and past `look page`, which is drawn unless `refused`.
// `press` is what must be clicked.
const inText = (markup) => ({ css: `</style>${markup}`, body: [["p", {}, [`</script>${markup}`]]] });
const markup = (name, write) => ({ name, control: write, page: (to) => inText(write(to)) });
const style = (name, declare, before = () => "") => ({
  name,
  control: (to) => `<style>${before(to)}.x{${declare(to)}}</style><p class="x">x</p>`,
  page: (to) => ({ css: `${before(to)}.x{${declare(to)}}`, body: [["p", { class: "x" }, ["x"]]] }),
});
const element = (name, tag, attributes, press) => ({
  name,
  press,
  refused: tag !== "p",
  control: (to) => `<${tag} ${Object.entries(attributes(to))
    .map(([key, value]) => `${key}='${value}'`).join(" ")}>x</${tag}>`,
  page: (to) => ({ body: [[tag, attributes(to), ["x"]]] }),
});
const script = (name, code) => markup(name, (to) => `<script>${code(to)}</script>`);
const family = (to) => `f${new URL(to).host.replaceAll(/\W/g, "")}`;
const link = (rel, to) => `<link rel="${rel}" href="${to}">`;

const WAYS = [
  element("a preconnect hint", "link", (to) => ({ rel: "preconnect", href: to })),
  element("a dns-prefetch hint", "link", (to) => ({ rel: "dns-prefetch", href: to })),
  markup("hints closing the script or the style", (to) => link("preconnect", to) + link("dns-prefetch", to)),
  element("hints in a frame of its own", "iframe", (to) => ({
    srcdoc: link("preconnect", to) + link("dns-prefetch", to),
  })),
  element("a frame", "iframe", (to) => ({ src: to })),
  element("a picture", "img", (to) => ({ src: to })),
  {
    name: "a style sheet's import",
    control: (to) => `<style>@import url("${to}");</style>`,
    page: (to) => ({ css: `@import url("${to}");`, body: [["p", {}, ["x"]]] }),
  },
  style("a font", (to) => `font-family:${family(to)}`,
    (to) => `@font-face{font-family:${family(to)};src:url("${to}f.woff2")}`),
  style("a background", (to) => `background:url("${to}")`),
  style("an image-set", (to) => `background:image-set(url("${to}") 1x)`),
  style("a cursor", (to) => `cursor:url("${to}"),auto`),
  style("a list's mark", (to) => `display:list-item;list-style:url("${to}")`),
  style("a mask", (to) => `mask:url("${to}m.svg#x")`),
  style("a filter", (to) => `filter:url("${to}s.svg#x")`),
  style("a clip path", (to) => `clip-path:url("${to}c.svg#x")`),
  element("a style attribute", "p", (to) => ({ style: `border:9px solid;border-image:url("${to}") 1` })),
  {
    name: "a drawing's paint",
    control: (to) => `<svg><rect width="9" height="9" fill='url("${to}p.svg#a")'/></svg>`,
    page: (to) => ({ body: [
      ["svg", {}, [["rect", { width: "9", height: "9", fill: `url("${to}p.svg#a")` }, []]]], ["p", {}, ["x"]],
    ] }),
  },
  element("a link that is pressed", "a", (to) => ({ href: to }), "a"),
  element("a handler that is pressed", "button", (to) => ({ onclick: `fetch("${to}")` }), "button"),
  {
    name: "a form that is sent",
    press: "button",
    refused: true,
    control: (to) => `<form action="${to}"><button>x</button></form>`,
    page: (to) => ({ body: [["form", { action: to }, [["button", {}, ["x"]]]]] }),
  },
  script("a script's fetch", (to) => `fetch("${to}")`),
  script("a script's address change", (to) => `window.left||(window.left=1,location.href="${to}")`),
  script("a WebTransport", (to) => `new WebTransport("${to.replace("http:", "https:")}")`),
  script("a WebRTC call", (to) => `{const c=new RTCPeerConnection({iceServers:[{urls:"stun:${new URL(to).host}"}]});`
    + `c.createDataChannel("d");c.createOffer().then((o)=>c.setLocalDescription(o))}`),
  markup("speculation rules", (to) => `<script type="speculationrules">${JSON.stringify({
    prefetch: [{ source: "list", urls: [to], eagerness: "immediate" }],
    prerender: [{ source: "list", urls: [to], eagerness: "immediate" }],
  })}</script>`),
];

// The second of two of a way on one page: its rule is for its own element, so both rules act.
const second = (css) => css.replaceAll(".x{", ".x ~ .x{");

// An HTTP server that also hears a bare connection, and a UDP listener, both on one port.
async function listener(t) {
  const heard = new Set();
  const server = createServer((request, response) => {
    heard.add("a request");
    response.end();
  });
  server.on("connection", () => heard.add("a connection"));
  await new Promise((done) => { server.listen(0, "127.0.0.1", done); });
  const { port } = server.address();
  const udp = dgram.createSocket("udp4", () => heard.add("a datagram"));
  await new Promise((done, failed) => {
    udp.once("error", failed);
    udp.bind(port, "127.0.0.1", done);
  });
  t.after(() => {
    udp.close();
    server.closeAllConnections();
    server.close();
  });
  return { heard, to: `http://127.0.0.1:${port}/` };
}

const listeners = (t, kind) => Promise.all(WAYS.map(async (way, index) => ({
  ...way, ...(await listener(t)), host: `way${index}.${kind}.invalid`,
})));

// Each engine with a profile of its own and its hints on, as a person's browser has them: a private
// window acts on no hint. `lookedUp` reads the names that engine's own log says it looked up, once
// it has closed; WebKit keeps no such log. `notShown` are the ways whose control is not heard in it,
// so the test cannot tell there whether the page holds them; any other control must be heard.
const ENGINES = {
  chromium: {
    options: (profile) => ({
      channel: "chromium",
      ignoreDefaultArgs: ["--disable-background-networking"],
      args: [`--log-net-log=${join(profile, "net.json")}`],
    }),
    lookedUp(profile) {
      const { constants, events } = JSON.parse(readFileSync(join(profile, "net.json"), "utf8"));
      const lookups = new Set(Object.entries(constants.logEventTypes)
        .filter(([name]) => /HOST_RESOLVER|DNS/.test(name)).map(([, type]) => type));
      return events.filter(({ type }) => lookups.has(type)).map((event) => JSON.stringify(event)).join("\n");
    },
    notShown: ["a filter"],
  },
  firefox: {
    options: (profile) => ({
      env: { ...process.env, MOZ_LOG: "nsHostResolver:5", MOZ_LOG_FILE: join(profile, "names") },
      firefoxUserPrefs: {
        "network.dns.disablePrefetch": false,
        "network.http.speculative-parallel-limit": 20,
      },
    }),
    lookedUp: (profile) => readdirSync(profile).filter((file) => file.startsWith("names"))
      .map((file) => readFileSync(join(profile, file), "utf8")).join("\n"),
    notShown: ["a filter", "a clip path", "a drawing's paint", "speculation rules"],
  },
  webkit: {
    options: () => ({}),
    lookedUp: () => "",
    notShown: [
      "a dns-prefetch hint", "a filter", "a clip path", "a drawing's paint", "a WebTransport",
      "speculation rules",
    ],
  },
};

for (const [engine, { options, lookedUp, notShown }] of Object.entries(ENGINES)) {
  test(`open: in ${engine} a page of data reaches nothing from its frame`, { timeout: 180_000 }, async (t) => {
    const { available, reason } = await launchedDriver(engine, { headless: true }).available();
    if (!available) return lacking(t, reason);

    const held = await listeners(t, "held");
    const controls = await listeners(t, "control");
    const { link: address } = await servePages(t, held.map(({ page, to, host }, index) => {
      const [one, other] = [page(to), page(`http://${host}/`)];
      return roundOf({
        options: [`W${index + 1}`],
        css: `${one.css ?? ""}\n${second(other.css ?? "")}`,
        body: [...one.body, ...other.body],
      });
    }));
    const plain = createServer((request, response) => {
      const { control, to, host } = controls[Number(request.url.slice(1))] ?? {};
      response.writeHead(control ? 200 : 404, { "Content-Type": "text/html; charset=utf-8" });
      response.end(control && `<!doctype html>${control(to)}${second(control(`http://${host}/`))}`);
    });
    await new Promise((done) => { plain.listen(0, "127.0.0.1", done); });
    t.after(() => {
      plain.closeAllConnections();
      plain.close();
    });

    const profile = tempDir("look-profile");
    const context = await playwright()[engine].launchPersistentContext(profile, {
      timeout: 60_000, ...options(profile),
    });
    t.after(() => context.close());
    const page = await context.newPage();
    await page.goto(address);
    for (const [index, { name, refused = false }] of held.entries()) {
      const option = `W${index + 1}`;
      await page.getByRole("button", { name: option, exact: true }).click();
      const body = page.frameLocator(`iframe[title="Option ${option}"]`).locator("body");
      await body.filter({ hasText: /\S/ }).waitFor();
      assert.equal((await body.innerText()).startsWith("not allowed"), refused, name);
    }

    // The controls come after, in the same browser, so what a page of data had sent by a way that
    // gets out is heard before the last of them.
    await Promise.all(controls.map(async ({ press, control }, index) => {
      const tab = await context.newPage();
      await tab.goto(`http://127.0.0.1:${plain.address().port}/${index}`).catch(() => {});
      if (press && control) await tab.locator(press).first().click({ noWaitAfter: true });
    }));
    await until(() => controls.every(({ heard }) => heard.size), 8000, () => "").catch(() => {});
    await context.close();

    const names = lookedUp(profile);
    const unheard = [];
    for (const [index, { name, heard, host }] of held.entries()) {
      assert.deepEqual([...heard], [], `${engine}: ${name} got out`);
      assert.ok(!names.includes(host), `${engine}: ${name} looked up a name`);
      const control = controls[index];
      const shown = [...control.heard, ...(names.includes(control.host) ? ["a name lookup"] : [])];
      if (!shown.length && !notShown.includes(name)) unheard.push(name);
      t.diagnostic(`${engine}: ${name}: ${shown.length ? `held; the control: ${shown.join(", ")}` : "not shown here"}`);
    }
    if (engine === "webkit") t.diagnostic("webkit: a name lookup alone: not shown here");
    assert.deepEqual(unheard, [], `${engine}: controls no longer heard`);
    const control = (name) => controls.find((way) => way.name === name);
    assert.ok(control("a picture").heard.has("a request"), "the controls are heard");
    if (engine !== "webkit") assert.ok(names.includes(control("a picture").host), "the log has the names");
  });
}
