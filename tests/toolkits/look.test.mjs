// The `look` command (servers/look.mjs), run as a session runs it: on a small app in a git
// repository of its own, in the pinned headless Chromium, with the pictures' pixels read back.
// The page's own walls are tested on the page the command's server serves.
// The toolkit that teaches the command (toolkits/look) is tested by drawing its skill's own example.
//
// A machine without the browser skips the tests that draw; CI installs it, so there they fail.
import assert from "node:assert/strict";
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { once } from "node:events";
import {
  cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, symlinkSync,
  writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { crc32, deflateSync, inflateSync } from "node:zlib";

import { load } from "../../servers/look/pictures.mjs";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { owned } from "./helpers/process.mjs";

const LOOK = join(repoRoot, "servers/look.mjs");
const FIXTURES = join(repoRoot, "tests/toolkits/fixtures/look");
const RECIPE = join(FIXTURES, "recipe.json");
const UTILITIES = join(FIXTURES, "utilities.json");
const PROTO = ".scratch/task/proto";
const PICK = ".scratch/task/pick";

const { chromium } = createRequire(join(repoRoot, "servers/package.json"))("playwright-core");
const browserless = process.env.CI !== "true" && !existsSync(chromium.executablePath())
  && "no headless Chromium: toolkits/frontend/scripts/proto install";
const drawn = { skip: browserless };

const git = (directory, ...args) =>
  execFileSync("git", ["-C", directory, ...args], {
    encoding: "utf8",
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@example.invalid",
      GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@example.invalid",
    },
  }).trim();

// A task's worktree: the fixture app, committed, with an empty prototype directory. Its image is
// made here, since this repository takes none.
function worktree(files = {}) {
  const root = tempDir("look");
  cpSync(join(FIXTURES, "app"), root, { recursive: true });
  put(root, { "public/dot.png": png(8, 8, () => [160, 80, 0]) });
  put(root, files);
  git(root, "init", "-q");
  git(root, "add", "-A");
  git(root, "commit", "-qm", "app");
  mkdirSync(join(root, PROTO), { recursive: true });
  return root;
}

function put(root, files) {
  for (const [path, content] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), typeof content === "string" || Buffer.isBuffer(content)
      ? content : JSON.stringify(content));
  }
}

const look = (root, ...args) =>
  spawnSync(process.execPath, [LOOK, ...args], { cwd: root, encoding: "utf8" });

function done(result) {
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}

function refused(result, words, status = 1) {
  assert.equal(result.status, status, result.stdout + result.stderr);
  assert.match(result.stderr, words);
}

// `look page` over the page's markup, its own CSS and the recipes named.
function page(root, html, { css, recipes = [RECIPE], at = "HEAD" } = {}) {
  put(join(root, PROTO), { "page.html": html, ...(css === undefined ? {} : { "proto.css": css }) });
  return look(root, "page", "--worktree", ".", "--at", at,
    ...recipes.flatMap((recipe) => ["--recipe", recipe]));
}

const json = (...path) => JSON.parse(readFileSync(join(...path), "utf8"));
const sha256 = (data) => createHash("sha256").update(data).digest("hex");

let browser;
after(() => browser?.close());

// The directories' pages as the command's server serves them.
async function served(t, directories) {
  const { serve } = await import(join(repoRoot, "servers/look/server.mjs"));
  const server = await serve(directories);
  t.after(() => server.close());
  return server;
}

// The directory's page, open in a browser.
async function opened(t, directory, query = "") {
  const server = await served(t, { page: directory });
  browser ??= await chromium.launch();
  const view = await browser.newPage();
  t.after(() => view.close());
  const errors = [];
  view.on("pageerror", (error) => errors.push(error.message));
  const response = await load(view, () => server.address("page") + query);
  return { view, errors, response, server };
}

test("page.json holds the app's styles at the named commit, not the worktree's", () => {
  const root = worktree();
  const at = git(root, "rev-parse", "HEAD");
  put(root, { "styles/app.css": ".card { color: rgb(1, 1, 1); }" });

  done(page(root, `<p class="card">Total</p>`, { css: ".own { color: rgb(9, 8, 7); }", at }));

  const built = json(root, PROTO, "page.json");
  assert.equal(built.commit, at);
  assert.deepEqual(built.body, [["p", { class: "card" }, ["Total"]]]);
  assert.match(built.css, /200, 0, 0/);
  assert.doesNotMatch(built.css, /1, 1, 1/);
  assert.match(built.css, /9, 8, 7/);
});

test("a plain sheet keeps its layer, its font and its image in the drawn page", drawn, async (t) => {
  const root = worktree();
  done(page(root, `<body class="shell"><div class="panel"><div class="row card">A</div></div>
    <div class="banner"></div><img src="look:image:dot" alt=""></body>`));

  const { view, errors } = await opened(t, join(root, PROTO));
  const seen = await view.evaluate(async () => {
    await document.fonts.ready;
    const card = getComputedStyle(document.querySelector(".card"));
    return {
      shell: document.body.className,
      color: card.color, padding: card.paddingTop, margin: card.marginLeft,
      font: [...document.fonts].map((font) => `${font.family} ${font.status}`),
      banner: getComputedStyle(document.querySelector(".banner")).backgroundImage.slice(0, 27),
      image: document.querySelector("img").naturalWidth,
    };
  });
  assert.deepEqual(errors, []);
  assert.deepEqual(seen, {
    shell: "shell",
    // The rule outside the layer wins over the longer selector inside it.
    color: "rgb(200, 0, 0)", padding: "7px", margin: "13px",
    font: ["Block loaded"],
    banner: `url("data:image/png;base64,`,
    image: 8,
  });
});

test("an address in the CSS brings in no file from outside the prototype's directory", () => {
  const root = worktree();
  put(root, { "outside.png": REAL, [`${PROTO}/own.png`]: REAL });
  const up = "x/../../../../outside.png";
  done(page(root, `<p class="a">x</p>`, { css: `
    .a { background: url("look-dir:${up}|proto.css"); }
    .b { background: url("look-dir:0"); }
    .c { background: url("look-app:x"); }
    .d { background: url("own.png"); }` }));
  const { css } = json(root, PROTO, "page.json");
  // The recipe's own files and the directory's one image.
  assert.equal(css.split(REAL.toString("base64")).length - 1, 1);
  assert.match(css, /look-dir:x/);
  for (const address of [up, "../../../outside.png", "%2e%2e/%2e%2e/%2e%2e/outside.png"]) {
    refused(page(root, "<p>x</p>", { css: `.a { background: url("${address}"); }` }),
      /no file \.\.\/.*outside\.png in /);
  }
});

test("a Tailwind sheet gives the page's classes with the project's tokens", drawn, async (t) => {
  const root = worktree();
  const out = done(page(root, `
    <p class="text-moss mystery">One</p>
    <p id="later" class="p-4" data-class="layout=b2:md:text-clay;layout=b2:puzzle">Two</p>`,
    { css: `#later { border-color: var(--color-clay); }`, recipes: [UTILITIES] }));
  assert.match(out, /^no rule for: mystery puzzle$/m);

  const { view, errors } = await opened(t, join(root, PROTO), "?layout=b2");
  assert.deepEqual(errors, []);
  assert.deepEqual(await view.evaluate(() => [...document.querySelectorAll("p")]
    .map((p) => [getComputedStyle(p).color, getComputedStyle(p).padding])),
  [["rgb(10, 120, 60)", "0px"], ["rgb(180, 90, 40)", "16px"]]);
  assert.equal(await view.evaluate(() =>
    getComputedStyle(document.querySelector("#later")).borderTopColor), "rgb(180, 90, 40)");
});

test("look page refuses, by name, what it cannot read or a page cannot load", () => {
  const root = worktree({
    "styles/other.css": `@import "some-kit/theme.css";`,
    "styles/away.css": `@import url(https://example.com/a.css);`,
    "styles/plugin.css": `@import "tailwindcss"; @plugin "./plugin.mjs";`,
    "styles/lost.css": `.a { background: url("gone.png"); }`,
    "components/Nested.vue": `<style scoped lang="scss">.a { .b { color: red } }</style>`,
  });
  const recipe = (value) => {
    put(root, { "recipe.json": value });
    return page(root, "<p>x</p>", { recipes: ["recipe.json"] });
  };
  refused(recipe({ sheets: ["styles/none.css"] }), /no file styles\/none\.css at [0-9a-f]{8}/);
  refused(recipe({ sheets: ["styles/other.css"] }), /imports some-kit\/theme\.css/);
  refused(recipe({ sheets: ["styles/away.css"] }), /imports https:\/\/example\.com\/a\.css/);
  refused(recipe({ sheets: ["styles/plugin.css"] }), /runs \.\/plugin\.mjs/);
  refused(recipe({ sheets: ["styles/lost.css"] }), /no file styles\/gone\.png .*styles\/lost\.css/);
  refused(recipe({ scoped: ["components/Nested.vue"] }), /components\/Nested\.vue .*lang="scss"/);
  refused(recipe({ sheet: [] }), /recipe\.json has sheet:/);
  refused(recipe({ toString: [] }), /recipe\.json has toString:/);
  refused(page(root, `<img src="look:image:cat" alt="">`), /page\.html:1: no recipe .*cat/);
  refused(page(root, "<p>x</p>", { at: "no-such-branch" }), /no commit no-such-branch/);
  assert.equal(existsSync(join(root, PROTO, "page.json")), false);
  refused(look(root, "page", "--worktree", "."), /--at is needed/, 2);
});

test("look page names each element and attribute outside the list, with its line", () => {
  const root = worktree();
  const result = page(root, `<!-- <script> -->
<p onClick="go()">fine text</p>
<script>alert(1)</script>
<div>
  <img src="look:image:dot" alt=""> <img alt="" src="https://example.com/a.png">
  <iframe srcdoc="x"></iframe>
</div>
<svg viewBox="0 0 9 9"><use href="#x"/><p>no</p></svg>
<link rel="stylesheet" href="a.css">
<textarea><i></textarea>
<i onclick="x">a</i>`);
  assert.equal(result.status, 1);
  assert.deepEqual(result.stderr.trim().split("\n").map((line) => line.replace("look: ", "")), [
    "page.html:2: a <p> cannot have onClick",
    "page.html:3: a <script> cannot be in a page",
    "page.html:5: a <img> cannot have src: write look:image:<name> for an image of the recipe",
    "page.html:6: a <iframe> cannot be in a page",
    "page.html:8: a <use> cannot be in a page",
    "page.html:8: a <p> cannot be in a page",
    "page.html:9: a <link> cannot be in a page",
    "page.html:11: a <i> cannot have onclick",
  ]);
});

test("a link of the app leads nowhere, and SVG and entities stay as written", () => {
  const root = worktree();
  done(page(root, `<a href="https://example.com/">Tom &amp; Ann</a>`
    + `<svg viewBox="0 0 9 9"><linearGradient id="g"/></svg>`));
  assert.deepEqual(json(root, PROTO, "page.json").body, [
    ["a", { href: "#_" }, ["Tom & Ann"]],
    ["svg", { viewBox: "0 0 9 9" }, [["linearGradient", { id: "g" }, []]]],
  ]);
});

test("look page warns of a page look pick would refuse, naming its largest files", () => {
  const root = worktree({ "public/big.png": randomBytes(900_000) });
  put(root, { "recipe.json": { images: { big: "public/big.png" } } });
  const out = done(page(root, `<img src="look:image:big" alt="">`, { recipes: ["recipe.json"] }));
  assert.match(out, /over 1,000 KB, which look pick refuses; the largest: public\/big\.png 1,201 KB/);
});

// A page.json of the test's own, as an agent's hand could write it, open in the browser.
const drawnFrom = (t, page, query) => opened(t, kept(page), query);

function kept({ css = "", root = {}, body = [] }) {
  const directory = tempDir("look-page");
  put(directory, { "page.json": { css, root, body } });
  return directory;
}

test("markup in a text, an attribute or the CSS stays text", drawn, async (t) => {
  const markup = `</script></style><!--<script>document.title = "in"</script>`
    + `<img src="https://example.invalid/a" onerror="document.title = 'in'">`;
  const { view, errors } = await drawnFrom(t, {
    css: `/* ${markup} */ p { color: rgb(1, 2, 3); }`,
    root: { class: markup },
    body: [["p", { title: markup }, [markup]]],
  });
  assert.deepEqual(errors, []);
  assert.deepEqual(await view.evaluate(() => ({
    title: document.title,
    elements: [...document.querySelectorAll("body, body *")].map((element) => element.localName),
    text: document.querySelector("p").textContent,
    named: document.querySelector("p").title,
    color: getComputedStyle(document.querySelector("p")).color,
  })), {
    title: "look", elements: ["body", "p"], text: markup, named: markup, color: "rgb(1, 2, 3)",
  });
});

test("the page's script draws nothing of a page with a part outside its list", drawn, async (t) => {
  const away = "https://example.invalid/";
  const cases = [
    ["link", ["link", { rel: "preconnect", href: away }, []]],
    ["script", ["script", {}, ["document.title = 'in'"]]],
    ["iframe", ["iframe", { srcdoc: "<p>in</p>" }, []]],
    ["style", ["style", {}, ["p { color: red }"]]],
    ["meta", ["meta", { "http-equiv": "refresh", content: `0;url=${away}` }, []]],
    ["foreignObject", ["svg", {}, [["foreignObject", {}, []]]]],
    ["use", ["svg", {}, [["use", { href: `${away}#a` }, []]]]],
    ["a href", ["svg", {}, [["g", {}, [["a", { href: away }, []]]]]], "a"],
    ["a href", ["a", { href: away }, ["x"]]],
    ["a href", ["a", { href: "javascript:document.title='in'" }, ["x"]]],
    ["a target", ["a", { href: "#_", target: "_blank" }, ["x"]]],
    ["img src", ["img", { src: `${away}a.png` }, []]],
    ["img srcset", ["img", { srcset: `${away}a.png 2x` }, []]],
    ["input src", ["input", { type: "image", src: "data:image/png;base64,AA" }, []]],
    ["p onclick", ["p", { onclick: "document.title = 'in'" }, ["x"]]],
    ["form action", ["form", { action: away }, []]],
    ["button formaction", ["button", { formaction: away }, ["x"]]],
  ];
  const { view, errors } = await drawnFrom(t, { root: { onload: "1" }, body: [["p", {}, ["x"]]] });
  assert.deepEqual(errors, ["not allowed: div onload"]);
  const server = await served(t, Object.fromEntries(cases.map(([, node], at) =>
    [at, kept({ body: [["p", {}, ["before"]], node] })])));
  for (const [at, [named, , instead]] of cases.entries()) {
    errors.length = 0;
    await load(view, () => server.address(String(at)));
    assert.deepEqual(errors, [`not allowed: ${instead ?? named}`]);
    assert.equal(await view.evaluate(() => document.body.childElementCount), 0, named);
    assert.equal(await view.title(), "look");
  }
});

test("the four state attributes work by mouse and by keyboard", drawn, async (t) => {
  const { view, errors } = await drawnFrom(t, {
    css: "p { display: block !important; } .md\\:on { color: rgb(9, 9, 9); }",
    body: [
      ["button", { "data-set": "tab=two", id: "two" }, ["Two"]],
      ["a", { href: "#_", "data-set": "tab=three", id: "three" }, ["Three"]],
      ["a", { href: "#_", "data-toggle": "drawer", id: "drawer" }, ["Drawer"]],
      ["p", { "data-when": "tab=one" }, ["one"]],
      ["p", { "data-when": "tab=two|three" }, ["two or three"]],
      ["p", { "data-when": "tab=three drawer=on" }, ["both"]],
      ["p", { "data-when": "drawer=off" }, ["closed"]],
      ["b", { id: "marked", class: "own", "data-class": "tab=two:md:on;drawer=on:open own" }, []],
    ],
  }, "?tab=one");
  const shown = () => view.evaluate(() => [
    [...document.querySelectorAll("p")].map((p) => p.textContent).join(", "),
    document.querySelector("#marked").className,
  ]);
  const address = view.url();

  assert.deepEqual(await shown(), ["one, closed", "own"]);
  await view.click("#two");
  assert.deepEqual(await shown(), ["two or three, closed", "own md:on"]);
  await view.focus("#three");
  await view.keyboard.press("Enter");
  assert.deepEqual(await shown(), ["two or three, closed", "own"]);
  await view.focus("#drawer");
  await view.keyboard.press("Enter");
  assert.deepEqual(await shown(), ["two or three, both", "own open"]);
  await view.click("#drawer");
  await view.focus("#two");
  await view.keyboard.press("Space");
  assert.deepEqual(await shown(), ["two or three, closed", "own md:on"]);
  await view.click("#three", { button: "middle" });
  assert.equal(view.url(), address);
  assert.equal(view.context().pages().length, 1);
  assert.deepEqual(errors, []);

  const wrong = await drawnFrom(t, { body: [["p", { "data-when": "tab" }, ["x"]]] });
  assert.deepEqual(wrong.errors, ["not a state: tab"]);
});

test("the page is served once, with headers that allow the team's script and no load", drawn,
  async (t) => {
    const { view, response, server } = await drawnFrom(t, {
      css: `p { background: url("https://example.invalid/a.png"); }`, body: [["p", {}, ["x"]]],
    });
    const headers = response.headers();
    const script = await fetch(server.address("page")).then((answer) => answer.text())
      .then((text) => text.match(/<script>([\s\S]*)<\/script>/)[1]);
    assert.equal(headers["content-security-policy"], "default-src 'none'; "
      + "style-src 'unsafe-inline'; "
      + `script-src 'sha256-${createHash("sha256").update(script).digest("base64")}'; `
      + "img-src data: blob:; font-src data:; form-action 'none'; base-uri 'none'; "
      + "frame-ancestors 'self'; sandbox allow-scripts");
    assert.equal(headers["x-dns-prefetch-control"], "off");
    assert.equal(headers["referrer-policy"], "no-referrer");
    assert.equal(headers["x-content-type-options"], "nosniff");
    assert.equal(headers["cache-control"], "no-store");

    assert.match(view.url(), /^http:\/\/127\.0\.0\.1:\d+\/page\/[0-9a-f]{32}$/);
    assert.equal((await fetch(view.url())).status, 404);
    assert.equal((await fetch(new URL("/page/", view.url()))).status, 404);
    assert.notEqual(server.address("page"), server.address("page"));
  });

test("a page kept from an earlier pick still draws", drawn, async (t) => {
  const { view, errors } = await opened(t, join(FIXTURES, "kept"), "?tab=two");
  assert.deepEqual(errors, []);
  assert.deepEqual(await view.evaluate(() => ({
    shell: document.body.className,
    shown: document.querySelector("main").innerText.split(/\n+/),
    color: getComputedStyle(document.querySelector("h1")).color,
    image: document.querySelector("img").naturalWidth,
    circle: document.querySelector("circle").getBoundingClientRect().width,
    chosen: document.querySelector("select").value,
  })), {
    shell: "shell", shown: ["Orders", "Second tab"], color: "rgb(20, 60, 120)", image: 8,
    circle: 20, chosen: "b",
  });
});

// A PNG's size and pixels, read without the browser that made it.
function pixels(file) {
  const png = readFileSync(file);
  assert.equal(png.toString("latin1", 1, 4), "PNG");
  const [width, height] = [png.readUInt32BE(16), png.readUInt32BE(20)];
  const channels = { 2: 3, 6: 4 }[png[25]];
  const parts = [];
  for (let at = 8; at < png.length; at += 12 + png.readUInt32BE(at)) {
    if (png.toString("latin1", at + 4, at + 8) === "IDAT") {
      parts.push(png.subarray(at + 8, at + 8 + png.readUInt32BE(at)));
    }
  }
  const raw = inflateSync(Buffer.concat(parts));
  const stride = width * channels;
  const out = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y += 1) {
    const filter = raw[y * (stride + 1)];
    for (let x = 0; x < stride; x += 1) {
      const at = y * stride + x;
      const a = x >= channels ? out[at - channels] : 0;
      const b = y ? out[at - stride] : 0;
      const c = x >= channels && y ? out[at - stride - channels] : 0;
      const [pa, pb, pc] = [Math.abs(b - c), Math.abs(a - c), Math.abs(a + b - 2 * c)];
      const add = [0, a, b, (a + b) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? b : c][filter];
      out[at] = raw[y * (stride + 1) + 1 + x] + add;
    }
  }
  return {
    width, height, at: (x, y) => [...out.subarray(y * stride + x * channels).subarray(0, 3)],
  };
}

// A PNG whose pixels `color(x, y)` gives, each [r, g, b].
function png(width, height, color) {
  const chunk = (kind, data) => {
    const body = Buffer.concat([Buffer.from(kind, "latin1"), data]);
    const [size, sum] = [Buffer.alloc(4), Buffer.alloc(4)];
    size.writeUInt32BE(data.length);
    sum.writeUInt32BE(crc32(body));
    return Buffer.concat([size, body, sum]);
  };
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header.set([8, 2, 0, 0, 0], 8);
  const rows = Buffer.alloc(height * (width * 3 + 1));
  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) rows.set(color(x, y), y * (width * 3 + 1) + 1 + x * 3);
  }
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk("IHDR", header), chunk("IDAT", deflateSync(rows)), chunk("IEND", Buffer.alloc(0))]);
}

const BLUE = [20, 60, 120];
const SAND = [240, 220, 180];
// Blue above, sand below: no flat picture, and its edges are easy to find.
const TWO_TONE = {
  css: `body { margin: 0; background: rgb(${SAND}); } .top { height: 50vh; background: rgb(${BLUE}); }`,
  body: [["div", { class: "top" }, []], ["p", { "data-when": "layout=b2" }, ["Second"]]],
};

// A task's directory with a page of the test's own and the pictures to take of it.
function prototype(shots, page = TWO_TONE, files = {}) {
  const root = tempDir("look");
  put(join(root, PROTO), {
    ...(page && { "page.json": { commit: "0".repeat(40), css: "", root: {}, body: [], ...page } }),
    "shots.json": shots, ...files,
  });
  return root;
}
const shot = (option, view, more = {}) => ({
  round: 1, option, view, width: 200, height: 100, query: "", caption: "Two tones", ...more,
});
const taken = (option, view, name, more = {}) =>
  ({ round: 1, option, view, caption: "The real app", taken: name, ...more });
const pictures = (root, directory = PROTO) => readdirSync(join(root, directory, "shots")).sort();

// Where a picture's strip ends: its own background is at the left edge from the top.
function stripOf(picture) {
  const strip = picture.at(0, 0);
  let height = 0;
  while (height < picture.height && picture.at(0, height).join() === strip.join()) height += 1;
  return height;
}

test("look shoot writes each picture at its size and scale, a strip above it", drawn, () => {
  const root = prototype([
    shot("A", "phone"),
    shot("B2", "desktop", { width: 700, height: 300, scale: 1, query: "layout=b2" }),
    shot("C", "long", { round: 2, scale: 1, full: true, caption: "" }),
  ], { ...TWO_TONE, css: `${TWO_TONE.css} body { height: 400px; }` });
  done(look(root, "shoot"));
  assert.deepEqual(pictures(root), ["A-phone.png", "B2-desktop.png", "C-long.png"]);
  const of = (name) => pixels(join(root, PROTO, "shots", name));

  for (const [name, width, height] of [
    ["A-phone.png", 400, 200], ["B2-desktop.png", 700, 300], ["C-long.png", 200, 400],
  ]) {
    const picture = of(name);
    const strip = stripOf(picture);
    assert.equal(picture.width, width, name);
    assert.ok(strip > 15, `${name} has a strip`);
    assert.equal(picture.height - strip, height, name);
    assert.deepEqual(picture.at(5, strip + 2), BLUE);
    assert.deepEqual(picture.at(width - 1, picture.height - 1), SAND);
    // The strip has words: a second colour on its rows.
    const strange = [...Array(width * strip).keys()].some((at) =>
      picture.at(at % width, Math.floor(at / width)).join() !== picture.at(0, 0).join());
    assert.ok(strange, `${name}'s strip has words`);
  }

  rmSync(join(root, PROTO, "shots"), { recursive: true });
  done(look(root, "shoot", "--round", "2"));
  assert.deepEqual(pictures(root), ["C-long.png"]);
  refused(look(root, "shoot", "--round", "3"), /no picture of round 3/);
});

test("look shoot puts the strip on a taken picture and keeps it as text", drawn, () => {
  const real = png(300, 120, (x) => (x < 150 ? BLUE : SAND));
  const root = prototype([taken("A", "desktop", "../real.png", { scale: 1 })], null);
  writeFileSync(join(root, PROTO, "../real.png"), real);
  done(look(root, "shoot"));
  const file = join(root, PROTO, "shots/A-desktop.png");
  const picture = pixels(file);
  const strip = stripOf(picture);
  assert.deepEqual([picture.width, picture.height - strip], [300, 120]);
  assert.deepEqual([picture.at(149, strip + 60), picture.at(150, strip + 60)], [BLUE, SAND]);

  // The text copy makes the picture again on a machine that has neither PNG.
  const first = readFileSync(file);
  assert.deepEqual(
    Buffer.from(readFileSync(join(root, PROTO, "A-desktop.png.b64"), "latin1"), "base64"), first);
  rmSync(join(root, PROTO, "shots"), { recursive: true });
  rmSync(join(root, PROTO, "../real.png"));
  assert.match(done(look(root, "shoot")), /A-desktop\.png, from A-desktop\.png\.b64/);
  assert.deepEqual(readFileSync(file), first);

  // It opens no window of the page, which here is one that cannot be drawn.
  put(join(root, PROTO), { "page.json": { css: "", root: {}, body: [["script", {}, []]] } });
  assert.match(done(look(root, "shoot")), /A-desktop\.png/);

  writeFileSync(join(root, PROTO, "../real.png"), "GIF89a and more words than a header has room for");
  refused(look(root, "shoot"), /real\.png is no PNG/);
});

test("look shoot refuses a taken picture a pick could not keep", drawn, () => {
  // Noise, which no PNG makes smaller.
  let seed = 1;
  const noise = () => (seed = (seed * 48271) % 2147483647) & 255;
  const root = prototype([taken("A", "desktop", "big.png", { scale: 1 })], null, {
    "big.png": png(500, 500, () => [noise(), noise(), noise()]),
  });
  refused(look(root, "shoot"), /A desktop: 7\d\d KB with its strip.*crop it.*smaller scale/);
  assert.equal(existsSync(join(root, PROTO, "shots/A-desktop.png")), false);
  assert.equal(existsSync(join(root, PROTO, "A-desktop.png.b64")), false);
});

test("look shoot refuses a wrong list before it starts a browser", () => {
  const cases = [
    [[shot("b2", "phone")], /its option is not a capital letter.*"b2"/],
    [[shot("AB", "phone")], /its option is not a capital letter/],
    [[shot("0A", "phone")], /its option is not a capital letter/],
    // A name with its question's number is taken, so the list is read as far as the repeat.
    [[shot("12B3", "phone"), shot("12B3", "phone")], /12B3 phone is in .*shots\.json twice/],
    [[shot("A", "../x")], /its view is not a small word/],
    [[shot("A", "phone"), shot("A", "phone")], /A phone is in .*shots\.json twice/],
    [[shot("A", "phone"), shot("A", "desktop", { round: 2 })], /A is in round 1 and in round 2/],
    [[shot("A", "phone", { width: undefined })], /no width/],
    [[shot("A", "phone", { zoom: 2 })], /zoom is nothing an entry has/],
    [[shot("A", "phone", { taken: "a.png" })], /width is of no taken picture/],
    [[taken("A", "phone", "a.png")], /no picture .*a\.png, which A-phone takes/],
    [[], /no list of pictures/],
  ];
  for (const [shots, words] of cases) {
    const root = prototype(shots);
    // A browser asked for where there is none would name the script that installs it.
    refused(look(root, "shoot"), words);
    assert.equal(existsSync(join(root, PROTO, "shots")), false);
  }
});

test("look shoot names each picture with something wrong, and writes it", drawn, () => {
  const root = prototype([
    shot("A", "right"), shot("A", "web", { query: "s=web" }), shot("A", "flat", { query: "s=flat" }),
    shot("A", "wide", { query: "s=wide" }),
  ], {
    css: `${TWO_TONE.css} .web { height: 9px; background: url(https://example.invalid/a.png); }
      .flat { position: fixed; inset: 0; background: red; } .wide { width: 700px; height: 9px; }`,
    body: [...TWO_TONE.body, ...["web", "flat", "wide"].map((name) =>
      ["div", { class: name, "data-when": `s=${name}` }, []])],
  });
  const result = look(root, "shoot");
  refused(result, /A web: the page's headers refused img-src https:\/\/example\.invalid/);
  assert.match(result.stderr, /A flat: it is one flat colour/);
  assert.match(result.stderr, /A wide: the page scrolls sideways: 700 pixels wide in 200/);
  assert.equal(result.stderr.trim().split("\n").length, 3);
  assert.deepEqual(pictures(root), ["A-flat.png", "A-right.png", "A-web.png", "A-wide.png"]);

  const broken = prototype([shot("A", "phone")], { body: [["script", {}, []]] });
  refused(look(broken, "shoot"), /A phone: the page raised an error: not allowed: script/);
  assert.deepEqual(pictures(broken), ["A-phone.png"]);
});

test("look shoot names the command that installs a missing browser or a missing package", () => {
  const root = prototype([shot("A", "phone")]);
  const shoot = (script, env = {}) => spawnSync(process.execPath, [script, "shoot"],
    { cwd: root, encoding: "utf8", env: { ...process.env, ...env } });
  refused(shoot(LOOK, { PLAYWRIGHT_BROWSERS_PATH: tempDir("look-no-browser") }),
    /no browser for the pictures: run toolkits\/frontend\/scripts\/proto install/);

  refused(shoot(join(bareCheckout(), "servers/look.mjs")),
    /playwright-core is not installed: run servers\/install/);
});

// A checkout with the command and none of its packages.
function bareCheckout() {
  const bare = tempDir("look-bare");
  for (const part of ["servers/look.mjs", "servers/look", "toolkits/frontend/walk-view"]) {
    cpSync(join(repoRoot, part), join(bare, part), { recursive: true });
  }
  return bare;
}

// The real browser, whose first loads end with the errors DROPS lists though the server answered
// them, as Chrome's do when a network interface of the machine comes or goes. LOADS counts them.
const DROPPING = `
import { appendFileSync } from "node:fs";
import { createRequire } from "node:module";
const real = createRequire(${JSON.stringify(join(repoRoot, "servers/package.json"))})("playwright-core");
const drops = JSON.parse(process.env.DROPS);
const patch = (object, name, wrap) => {
  const own = object[name].bind(object);
  object[name] = (...args) => wrap(own, ...args);
  return object;
};
const page = (made) => patch(made, "goto", async (goto, address) => {
  appendFileSync(process.env.LOADS, "x");
  const error = drops.shift();
  if (!error) return goto(address);
  await (await fetch(address)).text();
  throw new Error("page.goto: " + error + " at " + address);
});
const context = (made) => patch(made, "newPage", async (own) => page(await own()));
export const chromium = {
  launch: async () => patch(await real.chromium.launch(), "newContext",
    async (own, options) => context(await own(options))),
};
`;

test("a load the machine's network change drops is tried again, and no other error is", drawn, () => {
  const bare = bareCheckout();
  put(join(bare, "servers/node_modules/playwright-core"), {
    "package.json": { type: "module", exports: "./index.mjs" }, "index.mjs": DROPPING,
  });
  const shoot = (drops) => {
    const root = prototype([shot("A", "phone", { query: "layout=a" })]);
    const loads = join(root, "loads");
    const result = spawnSync(process.execPath, [join(bare, "servers/look.mjs"), "shoot"], {
      cwd: root, encoding: "utf8",
      env: { ...process.env, DROPS: JSON.stringify(drops), LOADS: loads },
    });
    return { root, result, loads: readFileSync(loads, "utf8").length };
  };
  const pictureIn = (root) => readFileSync(join(root, PROTO, "shots/A-phone.png"));
  const changed = "net::ERR_NETWORK_CHANGED";

  const whole = shoot([]);
  done(whole.result);
  const once = shoot([changed]);
  done(once.result);
  assert.equal(once.loads, 2);
  assert.ok(pictureIn(once.root).equals(pictureIn(whole.root)), "the page's own picture");

  const always = shoot(Array(20).fill(changed));
  refused(always.result, /page\.goto: net::ERR_NETWORK_CHANGED at http:/);
  assert.equal(always.loads, 4);

  const other = shoot(["net::ERR_CONNECTION_RESET"]);
  refused(other.result, /page\.goto: net::ERR_CONNECTION_RESET at http:/);
  assert.equal(other.loads, 1);
});

test("a picture 640 pixels wide or less is drawn as a phone with touch, a wider one is not", drawn, () => {
  const root = prototype([
    shot("A", "phone", { width: 640, scale: 1 }), shot("A", "desktop", { width: 641, scale: 1 }),
  ], {
    ...TWO_TONE,
    css: `${TWO_TONE.css} .top { background: rgb(${SAND}); }
      p { margin: 0; height: 9px; background: rgb(${BLUE}); }
      @media (pointer: coarse) and (hover: none) { .top { background: rgb(${BLUE}); } }`,
    body: [["div", { class: "top" }, []], ["p", {}, []]],
  });
  done(look(root, "shoot"));
  for (const [name, top] of [["A-phone.png", BLUE], ["A-desktop.png", SAND]]) {
    const picture = pixels(join(root, PROTO, "shots", name));
    assert.deepEqual(picture.at(5, stripOf(picture) + 2), top, name);
  }
});

test("a page that keeps room for a scroll bar shows no empty strip at its edge", drawn, () => {
  const root = prototype([shot("A", "desktop", { width: 900, height: 200, scale: 1 })], {
    css: `html { scrollbar-gutter: stable; background: white; } body { margin: 0; }
      .top { height: 100px; background: rgb(${BLUE}); } .rest { height: 900px; background: rgb(${SAND}); }`,
    body: [["div", { class: "top" }, []], ["div", { class: "rest" }, []]],
  });
  done(look(root, "shoot"));
  const picture = pixels(join(root, PROTO, "shots/A-desktop.png"));
  assert.deepEqual(picture.at(899, picture.height - 1), SAND);
});

test("a look shoot killed part way leaves no broken picture", drawn, async (t) => {
  const views = [..."abcdefgh"];
  const root = prototype(views.map((view) => shot("A", view, { width: 900, height: 900 })));
  const run = owned(t, spawn(process.execPath, [LOOK, "shoot"], { cwd: root, stdio: "ignore" }));
  const shots = join(root, PROTO, "shots");
  const late = Date.now() + 60_000;
  while (!existsSync(shots) || !readdirSync(shots).length) {
    assert.ok(Date.now() < late, "it wrote no picture in a minute");
    assert.equal(run.exitCode, null, "it ended before the test could kill it");
    await new Promise((later) => setTimeout(later, 5));
  }
  const ended = once(run, "exit");
  run.kill("SIGKILL");
  await ended;
  const left = pictures(root);
  assert.ok(left.length < views.length, "it was killed part way");
  for (const name of left) {
    assert.match(name, /^A-[a-h]\.png$/);
    assert.equal(pixels(join(shots, name)).width, 1800);
  }
});

const listed = (root, ...path) => readdirSync(join(root, ...path)).sort();
const pickOf = (root) => json(root, PICK, "pick.json");
const REAL = png(300, 120, (x) => (x < 150 ? BLUE : SAND));
const SMALL = { width: 60, height: 40, scale: 1 };

// The line the spec quotes, which every pick ends with.
function pickLine(root, result) {
  const hash = sha256(readFileSync(join(root, PICK, "pick.json")));
  assert.equal(done(result).trim().split("\n").at(-1), `Pick: ${hash}`);
}

// A prototype with its pictures taken: A drawn, B2 drawn twice and C taken over the real app.
function shotPrototype() {
  const root = prototype([
    shot("A", "phone", SMALL), shot("B2", "phone", { ...SMALL, round: 2, query: "layout=b2" }),
    shot("B2", "desktop", { ...SMALL, round: 2 }), taken("C", "desktop", "real.png", { scale: 1 }),
  ], TWO_TONE, { "real.png": REAL });
  done(look(root, "shoot"));
  return root;
}

test("look pick keeps the page, the entries and the pictures of the options picked", drawn, () => {
  const root = shotPrototype();
  const shots = (name) => readFileSync(join(root, PROTO, "shots", name));
  pickLine(root, look(root, "pick", "B2", "C"));
  assert.deepEqual(listed(root, PICK, "proto"),
    ["C-desktop.png.b64", "page.json", "shots", "shots.json"]);
  assert.deepEqual(json(root, PICK, "proto/shots.json").map(({ option, view }) => option + view),
    ["B2phone", "B2desktop", "Cdesktop"]);
  const file = (name) => sha256(readFileSync(join(root, PICK, "proto", name)));
  assert.deepEqual(pickOf(root), { parts: { proto: {
    dir: PROTO, options: ["B2", "C"], commit: "0".repeat(40),
    files: {
      "page.json": file("page.json"), "shots.json": file("shots.json"),
      "C-desktop.png.b64": file("C-desktop.png.b64"),
    },
  } } });

  // The archive leaves the images out, and the part makes each again.
  const kept = join(root, PICK, "proto/shots");
  assert.deepEqual(readdirSync(kept).sort(), ["B2-desktop.png", "B2-phone.png", "C-desktop.png"]);
  rmSync(kept, { recursive: true });
  done(look(root, "shoot", "--dir", join(PICK, "proto")));
  assert.deepEqual(readdirSync(kept).sort(), ["B2-desktop.png", "B2-phone.png", "C-desktop.png"]);
  for (const name of readdirSync(kept)) assert.deepEqual(readFileSync(join(kept, name)), shots(name));

  const again = look(root, "pick", "A", "B2");
  pickLine(root, again);
  assert.match(again.stdout, /C is no longer picked/);
  assert.deepEqual(pickOf(root).parts.proto.options, ["A", "B2"]);
  assert.equal(existsSync(join(root, PICK, "proto/C-desktop.png.b64")), false);
});

test("look pick refuses what it cannot keep, and leaves the pick as it was", drawn, () => {
  const root = shotPrototype();
  done(look(root, "pick", "A"));
  const before = readFileSync(join(root, PICK, "pick.json"));
  const other = (directory, option) => {
    put(join(root, directory), {
      "page.json": { commit: null, ...TWO_TONE }, "shots.json": [shot(option, "phone", SMALL)],
      [`shots/${option}-phone.png`]: REAL,
    });
    return look(root, "pick", "--dir", directory);
  };
  refused(look(root, "pick", "D"), /no option D in .*shots\.json/);
  refused(other(".scratch/task/other", "A"), /option A is in the part proto already/);
  refused(other(".scratch/elsewhere/proto", "D"), /part proto was picked from \.scratch\/task\/proto/);
  refused(look(root, "pick", "--dir", join(PICK, "proto")), /is in the pick already/);
  rmSync(join(root, PROTO, "shots/A-phone.png"));
  refused(look(root, "pick", "A"), /no picture of A phone: run look shoot/);
  put(join(root, PROTO), { "page.json": { ...TWO_TONE, css: " ".repeat(1_000_000) } });
  refused(look(root, "pick", "B2"), /page\.json is 1,001 KB, over the 1,000 KB/);
  assert.deepEqual(readFileSync(join(root, PICK, "pick.json")), before);
  assert.deepEqual(listed(root, PICK), ["pick.json", "proto"]);

  // Another directory's part joins, and a taken picture at the limit is kept whole.
  const limit = Buffer.concat([REAL, Buffer.alloc(700_000 - REAL.length)]);
  put(join(root, ".scratch/task/other"), {
    "shots.json": [taken("D", "desktop", "real.png")], "real.png": REAL,
    "D-desktop.png.b64": limit.toString("base64"), "shots/D-desktop.png": limit,
  });
  rmSync(join(root, ".scratch/task/other/page.json"));
  pickLine(root, look(root, "pick", "--dir", ".scratch/task/other"));
  assert.deepEqual(Object.keys(pickOf(root).parts), ["proto", "other"]);
  assert.equal(pickOf(root).parts.other.commit, null);
  rmSync(join(root, PICK, "other/shots"), { recursive: true });
  done(look(root, "shoot", "--dir", join(PICK, "other")));
  assert.deepEqual(readFileSync(join(root, PICK, "other/shots/D-desktop.png")), limit);

  put(join(root, ".scratch/task/other"), {
    "D-desktop.png.b64": Buffer.concat([limit, Buffer.alloc(51_000)]).toString("base64"),
  });
  refused(look(root, "pick", "--dir", ".scratch/task/other"), /D-desktop\.png\.b64 is 1,002 KB/);
});

test("look pick --from takes over another pick from an archive with no image", drawn, () => {
  const topic = shotPrototype();
  done(look(topic, "pick", "A", "B2", "C"));
  const pictured = (name) => readFileSync(join(topic, PICK, "proto/shots", name));
  const images = ["A-phone.png", "B2-desktop.png", "B2-phone.png", "C-desktop.png"]
    .map((name) => [name, pictured(name)]);
  writeFileSync(join(topic, PICK, "pick.md"), "B2, with the words above.\n");
  rmSync(join(topic, PICK, "proto/shots"), { recursive: true });
  const from = join(topic, PICK);

  const root = prototype([shot("D", "phone", SMALL)]);
  done(look(root, "shoot"));
  pickLine(root, look(root, "pick", "--from", from, "--as", "T7"));
  assert.deepEqual(listed(root, PICK), ["T7-proto", "T7.md", "pick.json"]);
  for (const [name, image] of images) {
    assert.deepEqual(readFileSync(join(root, PICK, "T7-proto/shots", name)), image, name);
  }
  const over = pickOf(root).parts["T7-proto"];
  assert.deepEqual(over.options, ["A", "B2", "C"]);

  // This task's own pick beside it, picked twice, leaves it alone.
  pickLine(root, look(root, "pick"));
  pickLine(root, look(root, "pick", "D"));
  assert.deepEqual(pickOf(root).parts["T7-proto"], over);

  pickLine(root, look(root, "pick", "--drop", "T7-proto"));
  assert.deepEqual(listed(root, PICK), ["pick.json", "proto"]);
  refused(look(root, "pick", "--drop", "T7-proto"), /no part T7-proto in the pick: proto/);

  pickLine(root, look(root, "pick", "--from", from, "--as", "T7", "C"));
  assert.deepEqual(pictures(root, join(PICK, "T7-proto")), ["C-desktop.png"]);
  refused(look(root, "pick", "--from", from, "--as", "T8", "C"), /option C is in the part T7-proto/);
  refused(look(root, "pick", "--from", from, "--as", "T8", "E"), /no option E in/);

  // A note is a file of the pick itself, never a link to one elsewhere.
  writeFileSync(join(topic, "private.txt"), "not of this pick");
  rmSync(join(from, "pick.md"));
  symlinkSync(join(topic, "private.txt"), join(from, "pick.md"));
  refused(look(root, "pick", "--from", from, "--as", "T7", "C"), /pick\.md is no ordinary file/);
  rmSync(join(from, "pick.md"));
  const theirs = json(from, "pick.json");
  for (const notes of ["x.md", [["x.md"]], ["../x.md"]]) {
    const parts = { proto: { ...theirs.parts.proto, notes } };
    put(from, { "pick.json": { ...theirs, parts } });
    refused(look(root, "pick", "--from", from, "--as", "T7", "C"), /pick\.json/);
  }
  put(from, { "pick.json": theirs });

  // An option goes only with what it is made from: the page here, and never the taken one's text.
  const page = readFileSync(join(from, "proto/page.json"));
  rmSync(join(from, "proto/page.json"));
  refused(look(root, "pick", "--from", from, "--as", "T8", "A"), /proto\/page\.json is missing/);
  pickLine(root, look(root, "pick", "--from", from, "--as", "T7", "C"));
  writeFileSync(join(from, "proto/page.json"), `${page} `);
  refused(look(root, "pick", "--from", from, "--as", "T8", "A"),
    /proto\/page\.json is not the one pick\.json names/);
});

const HEAD = "a1b2c3d4".repeat(5);

test("look compare sets each built picture beside the pick, drawn again from its page", drawn, () => {
  const root = shotPrototype();
  done(look(root, "pick", "A", "B2", "C"));
  // The pictures in the pick are nobody's word: another image there is not what Daniel picked.
  const green = png(60, 60, (x) => (x < 30 ? [0, 160, 0] : [0, 90, 0]));
  put(join(root, PICK, "proto/shots"), { "B2-phone.png": green, "C-desktop.png": green });
  const built = png(60, 40, (x, y) => (y < 20 ? [200, 0, 0] : SAND));
  put(root, {
    "phone.png": built, "desktop.png": built, "real.png": REAL,
    "differences.json": [
      { option: "B2", view: "phone", words: "The top is red", reason: "The theme has no blue" },
      { option: "C", view: "desktop", words: "The bar is shorter", reason: null },
    ],
  });
  const run = () => done(look(root, "compare", "--head", HEAD, "--option", "B2", "--option", "C",
    "--built", "B2-phone=phone.png", "--built", "B2-desktop=desktop.png",
    "--built", "C-desktop=real.png", "--differences", "differences.json"));
  run();

  const compared = json(root, PICK, "compare.json");
  assert.deepEqual(Object.keys(compared), ["head", "options", "pairs", "differences"]);
  assert.equal(compared.head, HEAD);
  assert.deepEqual(compared.options, ["B2", "C"]);
  assert.deepEqual(compared.differences, json(root, "differences.json"));
  assert.deepEqual(compared.pairs.map(({ option, view }) => `${option}-${view}`),
    ["B2-phone", "B2-desktop", "C-desktop"]);
  for (const { option, view, file, sha256: hash } of compared.pairs) {
    assert.equal(sha256(readFileSync(join(root, PICK, file))), hash);
    assert.equal(file, `pair-${option}-${view}-${hash.slice(0, 8)}.png`);
  }

  // Along a row under both strips: the pick on the left, the built one on the right, no third.
  const colours = (pair, fromBottom) => {
    const image = pixels(join(root, PICK, compared.pairs[pair].file));
    const row = Array.from({ length: image.width }, (_, x) =>
      image.at(x, image.height - fromBottom).join());
    return row.filter((color, x) => color !== row[x - 1] && color !== "255,255,255");
  };
  assert.deepEqual(colours(0, 12 + 30), [BLUE.join(), "200,0,0"]);
  assert.deepEqual(colours(0, 12 + 5), [SAND.join(), SAND.join()]);
  assert.deepEqual(colours(2, 12 + 30), [BLUE, SAND, BLUE, SAND].map(String));

  const text = readFileSync(join(root, PICK, "compare.md"), "utf8");
  assert.match(text, /a1b2c3d4/);
  assert.match(text, /B2 phone: The top is red\. Reason: The theme has no blue/);
  assert.match(text, /C desktop: The bar is shorter\. No reason was given/);

  // Another run leaves only its own pairs, and a new pick leaves no comparison of the old one.
  done(look(root, "compare", "--head", HEAD, "--option", "C", "--built", "C-desktop=real.png"));
  const pairs = () => listed(root, PICK).filter((name) => name.startsWith("pair-"));
  assert.deepEqual(pairs(), [compared.pairs[2].file]);
  assert.deepEqual(json(root, PICK, "compare.json").differences, []);
  assert.match(readFileSync(join(root, PICK, "compare.md"), "utf8"), /no difference/i);
  done(look(root, "pick", "A"));
  assert.deepEqual(listed(root, PICK), ["pick.json", "proto"]);
});

test("look compare refuses a pair that is missing or a pick that has changed", drawn, () => {
  const root = shotPrototype();
  done(look(root, "pick", "B2", "C"));
  put(root, { "built.png": REAL, "no.png": "no picture" });
  const built = (...names) => names.flatMap((name) => ["--built", `${name}=built.png`]);
  const compare = (options, ...args) => look(root, "compare", "--head", HEAD,
    ...options.flatMap((option) => ["--option", option]), ...args);
  const B2 = built("B2-phone", "B2-desktop");

  refused(compare(["B2"], ...built("B2-phone")), /no built picture of B2 desktop/);
  refused(compare(["A"], ...built("A-phone")), /option A is not picked: B2, C/);
  refused(compare(["B2"], ...B2, ...built("C-desktop")), /C-desktop is no picture of B2/);
  refused(compare(["B2"], ...B2, ...built("B2-phone")), /B2-phone is given twice/);
  refused(compare(["C"], "--built", "C-desktop=no.png"), /no\.png is no PNG/);
  refused(compare(["C"], "--built", "C-desktop=gone.png"), /gone\.png/);
  const good = { option: "B2", view: "phone", words: "The top is red", reason: null };
  for (const [difference, words] of [
    [{ ...good, option: undefined }, /difference 1 .* no option/],
    [{ ...good, view: "" }, /difference 1 .* no view/],
    [{ ...good, words: " " }, /difference 1 .* no words/],
    [{ ...good, reason: 3 }, /difference 1 .* reason/],
    [{ ...good, option: "C", view: "desktop" }, /difference 1 .* C desktop, .*not compared/],
  ]) {
    put(root, { "differences.json": [difference] });
    refused(compare(["B2"], ...B2, "--differences", "differences.json"), words);
  }
  refused(look(root, "compare", "--head", "a1b2c3d4", "--option", "B2", ...B2), /40/, 2);
  refused(look(root, "compare", "--head", HEAD, ...B2), /--option/, 2);
  refused(compare(["B2"], "--built", "B2-phone"), /--built/, 2);

  for (const file of ["page.json", "shots.json", "C-desktop.png.b64"]) {
    const path = join(root, PICK, "proto", file);
    const was = readFileSync(path);
    writeFileSync(path, Buffer.concat([was, Buffer.from("\n")]));
    refused(compare(["B2"], ...B2), new RegExp(`${file} is not the one pick\\.json names`));
    writeFileSync(path, was);
  }
  assert.deepEqual(listed(root, PICK), ["pick.json", "proto"]);
});

test("look --help tells every subcommand, with its options and exits", () => {
  const help = done(look(tempDir("look"), "--help"));
  for (const words of ["page --worktree", "shoot", "pick", "--from", "--as", "--drop", "compare",
    "--head", "--built", "--differences", "--recipe", "--round", "--dir"]) {
    assert.ok(help.includes(words), words);
  }
  assert.doesNotMatch(help, /^import/m);
  refused(look(tempDir("look"), "draw"), /no subcommand draw: page, shoot, pick, compare/, 2);
});

test("the draw-options skill's example page and shots.json draw its two options", drawn, () => {
  const skill = readFileSync(
    join(repoRoot, "toolkits/look/skills/draw-options/SKILL.md"), "utf8");
  const example = (language) =>
    skill.match(new RegExp(`^ *\`\`\`${language}\\n([\\s\\S]*?)^ *\`\`\`$`, "m"))[1];
  const root = worktree();

  const said = done(page(root, example("html")));
  assert.doesNotMatch(said, /no rule/);
  put(join(root, PROTO), { "shots.json": example("json") });
  done(look(root, "shoot"));

  assert.deepEqual(pictures(root), ["A-phone.png", "B-phone.png"]);
  const [a, b] = ["A", "B"].map((option) =>
    readFileSync(join(root, PROTO, "shots", `${option}-phone.png`)));
  assert.notDeepEqual(a, b);
});
