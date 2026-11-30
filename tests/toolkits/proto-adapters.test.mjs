// The framework adapters of a selection (toolkits/frontend/proto): the in-page kit's registry and
// merge (page/kit.js), the `attr` adapter (page/adapter-attr.js), which reads the source attributes
// a build plugin writes, the component half of a box's lift rule, and the host's side of the
// adapters (adapters.mjs), on static pages on 127.0.0.1 written in each plugin's attribute form,
// with a stand-in "vue" adapter of a page's own where two adapters meet. Clicks and boxes are made
// as Daniel makes them, through the host's test seams (helpers/selection.mjs), and each Send's
// payload is read back against selection.v1.schema.json, in every engine the machine has; the
// host's side is asked in one of them, of the collector itself on a window of the driver's, with
// parts the test gives `attr`. Under CI=true a missing engine fails, elsewhere it skips with its
// reason.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { tempDir } from "./helpers/mcp.mjs";
import { protoSession, readSelection } from "./helpers/proto.mjs";
import { engines, document_, onSave, fixture, posted, idle, open, until, pick, box, send } from "./helpers/selection.mjs";
import { hostAdapters } from "../../toolkits/frontend/proto/adapters.mjs";
import { presets } from "../../toolkits/frontend/proto/catalogue.mjs";
import { collect } from "../../toolkits/frontend/proto/collector.mjs";
import { launchedDriver } from "../../toolkits/frontend/proto/launched.mjs";

const app = "src/App.vue";
const card = "src/components/Card.vue";
const cardTitle = "src/components/CardTitle.vue";
const actionButton = "src/components/ActionButton.vue";

// An element's source attribute as a plugin writes it; code-inspector-plugin's ends with the tag.
const mark = (attribute, file, line, column, tag = "div") => `${attribute}="${file}:${line}:${column}${attribute === "data-insp-path" ? `:${tag}` : ""}"`;

const place = (left, top, width, height) => `style="display:block;position:absolute;margin:0;left:${left}px;top:${top}px;width:${width}px;height:${height}px"`;

const page = (body) => `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>adapters</title>
<body style="margin:0;height:2000px">${body}`;

// A component three levels deep in its own file, inside another file's: a bold title in a heading
// in a card, its middle at `onTitle`. Between them an element with no attribute, and one that
// repeats the title's own location.
const titled = (attribute) => page(`<div ${mark(attribute, app, 2, 3)}>
<section id="card" ${mark(attribute, card, 2, 3, "section")} ${place(40, 40, 240, 160)}><span style="display:contents">
<h2 ${mark(attribute, card, 3, 5, "h2")} ${place(10, 10, 200, 60)}><i style="display:contents" ${mark(attribute, card, 4, 7, "i")}>
<b id="title" ${mark(attribute, card, 4, 7, "b")} ${place(10, 10, 100, 30)}>Title</b></i></h2></span></section></div>`);
const onTitle = { x: 110, y: 75 };

// The same elements, each carrying another plugin's attribute: one carries two, whose first the
// adapter reads, and one a value that names no place.
const mixed = page(`<div ${mark("data-v-inspector", app, 2, 3)}>
<section ${mark("data-insp-path", card, 2, 3, "section")} ${place(40, 40, 240, 160)}>
<h2 data-source-loc="${card}" ${place(10, 10, 200, 60)}><span style="display:contents" ${mark("data-source-loc", card, 3, 5)}>
<b id="title" ${mark("data-v-inspector", card, 4, 7)} ${mark("data-source-loc", "src/Other.tsx", 1, 1)} ${place(10, 10, 100, 30)}>Title</b></span></h2></section></div>`);

const titleSources = [[card, 4, 7, "Card"], [card, 3, 5, "Card"], [card, 2, 3, "Card"], [app, 2, 3, "App"]]
  .map(([file, line, column, component]) => ({ file, line, column, component }));

// What a click on the title stores, in every attribute's form.
const titleItem = {
  name: "Card",
  adapter: "attr",
  partial: false,
  selector: "#title",
  component: { name: "Card", file: card, line: 2, column: 3 },
  sources: titleSources,
  chain: [{ name: "Card", file: card }, { name: "App", file: app }],
};

const picked = (item, expected) => Object.fromEntries(Object.keys(expected).map((key) => [key, item[key]]));

// Every key of a payload, by its path; a list's entries share one path.
const keys = (value, path = "") => {
  if (Array.isArray(value)) return value.flatMap((each) => keys(each, `${path}[]`));
  if (value === null || typeof value !== "object") return [];
  return Object.entries(value).flatMap(([key, each]) => [`${path}.${key}`, ...keys(each, `${path}.${key}`)]);
};

// The toolbar's label of the element under the pointer, which the page posts to /drawn: its text,
// and whether all of it shows, none cut off and none past the viewport.
const watching = `<script>{
  let last;
  setInterval(() => {
    const tag = document.querySelector("proto-overlay")?.shadowRoot.querySelector(".tag");
    if (!tag || !tag.style.left) return;
    const { left, top, right, bottom } = tag.getBoundingClientRect();
    const shows = tag.scrollWidth <= tag.clientWidth && tag.scrollHeight <= tag.clientHeight && left >= 0 && top >= 0 && right <= innerWidth && bottom <= innerHeight;
    const drawn = JSON.stringify({ text: tag.textContent, shows });
    if (drawn !== last) fetch("/drawn", { method: "POST", body: (last = drawn) });
  }, 25);
}</script>`;

// A component whose file's path is longer than the narrowest window is wide.
const deep = "src/components/settings/notifications/NotificationPreferenceCard.vue";
const longNamed = page(`<button ${mark("data-insp-path", deep, 369, 11, "button")} ${place(40, 120, 160, 40)}>Save preferences</button>`);

// The payload of the pending selection, sent and read back with its sources.md.
const stored = async (proto, items) => {
  const dir = proto.selectionDir(await send(proto, items));
  return { ...readSelection(dir), related: readFileSync(join(dir, "sources.md"), "utf8") };
};

describe("the attr adapter", () => {
  for (const engine of engines) {
    test(`${engine}: a click gives the element's lines, its component by where the file changes and its chain, from each plugin's attribute, in the shape a plain page's has`, async (t) => {
      const proto = protoSession(t);
      let label;
      const site = await fixture(t, {
        "/": `${titled("data-insp-path")}${watching}`,
        "/long": `${longNamed}${watching}`,
        "/drawn": posted((drawn) => (label = drawn)),
        "/inspector": titled("data-v-inspector"),
        "/solid": titled("data-source-loc"),
        "/mixed": mixed,
        "/plain": document_(),
      });
      if (!(await proto.engine(t, engine))) return;
      const target = `${engine}/laptop`;
      await open(proto, site.url, target);

      // The label under the pointer at `point`, in Click mode, which is left again.
      const labelled = async (point, text) => {
        await proto.toolbar("click", { name: "Click" });
        await proto.pointer("move", point);
        await until(() => label?.text === text, `the label ${text}`);
        await proto.toolbar("click", { name: "Click" });
        return label;
      };
      await labelled(onTitle, `Card ${card}:4`);

      // What a click on the title of `path` stores.
      const titleOf = async (path, note) => {
        await open(proto, new URL(path, site.url).href, target);
        await pick(proto, onTitle);
        const sent = await stored(proto);
        const { selection } = sent;
        assert.deepEqual(selection.adapters.filter((each) => each.detected), [
          { id: "attr", detected: true, version: null, note },
          { id: "none", detected: true, version: null, note: null },
        ], path);
        assert.deepEqual(picked(selection.items[0], titleItem), titleItem, path);
        assert.deepEqual([selection.root, selection.route], [null, null], path);
        assert.deepEqual(selection.absent.filter((each) => each.part !== "matched rules"), [
          { part: "root", reason: "no adapter gave it" },
          { part: "route", reason: "no adapter gave it" },
        ], path);
        assert.equal(sent.related, `# Related files\n\n- ${card}:2 - item 1's component, Card; item 1's element\n`, path);
        return selection;
      };
      const marked = await titleOf("/", "elements carry data-insp-path");
      await titleOf("/inspector", "elements carry data-v-inspector");
      await titleOf("/solid", "elements carry data-source-loc");
      await titleOf("/mixed", "elements carry data-insp-path, data-v-inspector, data-source-loc");

      await open(proto, new URL("/long", site.url).href, `${engine}/phone-small`);
      const long = await labelled({ x: 120, y: 140 }, `NotificationPreferenceCard ${deep}:369`);
      assert.equal(long.shows, true, "the whole label shows in the narrowest window");

      await open(proto, new URL("/plain", site.url).href, target);
      await pick(proto, onSave);
      const { selection: plain, related } = await stored(proto);
      const attr = plain.adapters.find((each) => each.id === "attr");
      assert.deepEqual(attr, { id: "attr", detected: false, version: null, note: null });
      assert.deepEqual([plain.items[0].adapter, plain.items[0].component, plain.items[0].sources, plain.items[0].chain, plain.root, plain.route], ["none", null, [], [], null, null]);
      const absent = plain.absent.filter((each) => each.part !== "matched rules");
      assert.deepEqual(absent.map((each) => each.part), ["root", "route", "items.1.component", "items.1.sources", "items.1.chain"]);
      for (const { reason } of absent) assert.match(reason, /^no adapter recognised the page \((vue, )?attr: not detected\)$/);
      assert.equal(related, "# Related files\n");
      // The same keys at every level, but those below what no adapter gave.
      const [withAll, without] = [new Set(keys(marked)), new Set(keys(plain))];
      assert.deepEqual([...without].filter((key) => !withAll.has(key)), []);
      assert.deepEqual([...withAll].filter((key) => !without.has(key) && !/^\.items\[\]\.(component|sources\[\]|chain\[\])\./.test(key)), []);
    });
  }
});

// Two cards side by side in the app's root, each a title of a file of its own, two lines of the
// card's own and two buttons of a file of theirs; beside the app, an element no file wrote.
const cardAt = (id, left) => `<section id="${id}" ${mark("data-insp-path", card, 2, 3, "section")} ${place(left, 40, 200, 200)}>
<header ${mark("data-insp-path", cardTitle, 2, 3, "header")} ${place(10, 10, 180, 30)}>${id}</header>
<p class="first" ${mark("data-insp-path", card, 3, 5, "p")} ${place(10, 50, 180, 20)}>first</p>
<p class="second" ${mark("data-insp-path", card, 4, 5, "p")} ${place(10, 80, 180, 20)}>second</p>
<button class="one" ${mark("data-insp-path", actionButton, 2, 3, "button")} ${place(10, 150, 80, 30)}>One</button>
<button class="two" ${mark("data-insp-path", actionButton, 2, 3, "button")} ${place(100, 150, 80, 30)}>Two</button></section>`;
const cards = page(`<div id="app" ${mark("data-insp-path", app, 2, 3)} ${place(0, 0, 700, 400)}>${cardAt("alpha", 40)}${cardAt("beta", 260)}</div>
<p id="outside" ${place(720, 90, 100, 20)}>outside</p>`);

// Two cards no app's root holds.
const unwrapped = page(`${cardAt("alpha", 40)}${cardAt("beta", 260)}`);

// An app's root taller than the element it is mounted in, which no file wrote.
const overflowing = page(`<div id="mount" ${place(0, 0, 700, 300)}><div id="app" ${mark("data-insp-path", app, 2, 3)} ${place(0, 0, 700, 900)}>
<p ${mark("data-insp-path", app, 3, 5, "p")} ${place(0, 0, 600, 100)}>top</p></div></div>`);

const titles = ({ items }) => items.map((item) => [item.name, item.selector, item.partial]);

describe("a box on a page with components", () => {
  for (const engine of engines) {
    test(`${engine}: gives one item for each outermost component it covers the root of, else the innermost component around what it covers, else those it covers part of, else the elements`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, { "/": cards, "/loose": unwrapped, "/overflowing": overflowing });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const boxed = async (from, to, items = "1 item") => {
        await proto.toolbarUntil(idle, "the toolbar");
        await box(proto, from, to, `${items} selected`);
        return stored(proto, items);
      };

      const two = await boxed({ x: 30, y: 30 }, { x: 470, y: 250 }, "2 items");
      assert.deepEqual(titles(two.selection), [["Card", "#alpha", false], ["Card", "#beta", false]]);
      for (const [item, id] of [[two.selection.items[0], "alpha"], [two.selection.items[1], "beta"]]) {
        assert.deepEqual(item.component, { name: "Card", file: card, line: 2, column: 3 });
        assert.deepEqual(item.covered, [
          [" > header", cardTitle, 2, 3],
          [" > p.first:nth-of-type(1)", card, 3, 5],
          [" > p.second:nth-of-type(2)", card, 4, 5],
          [" > button.one:nth-of-type(1)", actionButton, 2, 3],
          [" > button.two:nth-of-type(2)", actionButton, 2, 3],
        ].map(([step, file, line, column]) => ({ selector: `#${id}${step}`, source: { file, line, column } })), id);
      }
      assert.equal(two.related, `# Related files\n\n- ${card}:2 - item 1's component, Card; item 2's component, Card; item 1's element; item 2's element\n`);

      // Over both of a card's own lines and less than half of the card.
      const inside = await boxed({ x: 45, y: 85 }, { x: 235, y: 145 });
      assert.deepEqual(titles(inside.selection), [["Card", "#alpha", true]]);
      assert.deepEqual(inside.selection.items[0].covered.map((each) => each.selector), ["#alpha > p.first:nth-of-type(1)", "#alpha > p.second:nth-of-type(2)"]);
      assert.deepEqual(inside.selection.items[0].component, { name: "Card", file: card, line: 2, column: 3 });
      // Over no element: the component around the box.
      const bare = await boxed({ x: 50, y: 165 }, { x: 80, y: 180 });
      assert.deepEqual([titles(bare.selection), bare.selection.items[0].covered], [[["Card", "#alpha", true]], []]);
      // Over lines of both cards and neither card: the component holding both.
      const across = await boxed({ x: 60, y: 85 }, { x: 440, y: 145 });
      assert.deepEqual(titles(across.selection), [["App", "#app", true]]);
      assert.equal(across.selection.items[0].covered.length, 4);
      // The buttons are covered roots; the card, covered in less than half, is none, and its line
      // is no item.
      const buttons = await boxed({ x: 45, y: 115 }, { x: 180, y: 225 }, "2 items");
      assert.deepEqual(titles(buttons.selection), [
        ["ActionButton", "#alpha > button.one:nth-of-type(1)", false],
        ["ActionButton", "#alpha > button.two:nth-of-type(2)", false],
      ]);
      // An element no file wrote has no component, so a box takes it as on a plain page.
      const beside = await boxed({ x: 710, y: 80 }, { x: 830, y: 115 });
      assert.deepEqual(titles(beside.selection), [["p", "#outside", false]]);
      assert.deepEqual([beside.selection.items[0].adapter, beside.selection.items[0].component], ["none", null]);
      // Over it and lines of both cards: it, in no component, is left out.
      const past = await boxed({ x: 60, y: 85 }, { x: 830, y: 112 });
      assert.deepEqual(titles(past.selection), [["App", "#app", true]]);
      assert.deepEqual(past.selection.items[0].covered.map((each) => each.selector), ["#alpha > p.first:nth-of-type(1)", "#beta > p.first:nth-of-type(1)"]);

      // Over lines of two cards no component holds together: each card, in part.
      await open(proto, new URL("/loose", site.url).href, `${engine}/laptop`);
      const loose = await boxed({ x: 60, y: 85 }, { x: 440, y: 112 }, "2 items");
      assert.deepEqual(titles(loose.selection), [["Card", "#alpha", true], ["Card", "#beta", true]]);
      assert.deepEqual(loose.selection.items.map((item) => item.covered.map((each) => each.selector)), [["#alpha > p.first:nth-of-type(1)"], ["#beta > p.first:nth-of-type(1)"]]);

      // Over an element no file wrote and, inside it, a line of an app too tall to be covered: the
      // app, in part.
      await open(proto, new URL("/overflowing", site.url).href, `${engine}/laptop`);
      const over = await boxed({ x: 5, y: 5 }, { x: 600, y: 200 });
      assert.deepEqual(titles(over.selection), [["App", "#app", true]]);
      assert.deepEqual(over.selection.items[0].covered.map((each) => each.selector), ["#app > p"]);
    });
  }
});

// A page whose own script registers a "vue" adapter beside the kit's: its components are the
// elements with data-component, one marked data-fragment having no single root element, its
// sources one place of its own for any element.
const standing = `<script>{
  const holding = (element) => element.closest("[data-component]");
  const named = (node) => ({ name: node.dataset.component, file: "src/" + node.dataset.component + ".vue" });
  window.__protoPage.register({
    id: "vue",
    detect: () => ({ detected: true, version: "3.9.9" }),
    locate: (element) => [{ file: "src/Vue.vue", line: 7, column: 2, component: holding(element)?.dataset.component ?? null }],
    component: (element) => {
      const node = holding(element);
      return node && { ...named(node), line: 1, column: 1, root: "fragment" in node.dataset ? null : node };
    },
    chain: (element) => {
      const list = [];
      for (let node = holding(element); node; node = holding(node.parentElement ?? document.documentElement)) list.push(named(node));
      return list;
    },
    route: () => [{ path: "/cards", name: "cards", component: "CardsView", file: "src/CardsView.vue" }],
    root: () => "/app",
  });
}</script>`;
const both = page(`<div id="view" data-component="View" ${place(40, 40, 600, 300)}>
<ul id="parts" data-component="Parts" data-fragment ${place(10, 10, 200, 100)}>
<li class="marked" ${mark("data-insp-path", card, 3, 5, "li")} ${place(0, 0, 200, 30)}>marked</li>
<li class="bare" ${place(0, 50, 200, 30)}>bare</li></ul></div>${standing}`);

describe("the adapters together", () => {
  for (const engine of engines) {
    test(`${engine}: take each element's lines from attr else vue and its component, chain and route from vue, and lift a component with no one root to its parent`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, { "/": both });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      await pick(proto, { x: 100, y: 65 });
      const clicked = await stored(proto);
      const [item] = clicked.selection.items;
      assert.deepEqual(clicked.selection.adapters.map((each) => [each.id, each.detected, each.version]), [["vue", true, "3.9.9"], ["attr", true, null], ["none", true, null]]);
      assert.deepEqual([item.adapter, item.selector, item.name], ["vue", "#parts > li.marked:nth-of-type(1)", "Parts"]);
      assert.deepEqual(item.sources, [{ file: card, line: 3, column: 5, component: "Card" }]);
      assert.deepEqual(item.component, { name: "Parts", file: "src/Parts.vue", line: 1, column: 1 });
      assert.deepEqual(item.chain, [{ name: "Parts", file: "src/Parts.vue" }, { name: "View", file: "src/View.vue" }]);
      assert.deepEqual([clicked.selection.root, clicked.selection.route], ["/app", [{ path: "/cards", name: "cards", component: "CardsView", file: "src/CardsView.vue" }]]);
      assert.equal(clicked.related, [
        "# Related files",
        "Paths are relative to the dev server's root, /app.",
        [
          "- src/Parts.vue:1 - item 1's component, Parts",
          `- ${card}:3 - item 1's element`,
          "- src/CardsView.vue - the route's view, /cards",
        ].join("\n"),
      ].join("\n\n") + "\n");

      // An element the build plugin wrote no attribute for has vue's lines.
      await proto.toolbarUntil(idle, "the toolbar");
      await pick(proto, { x: 100, y: 115 });
      const [bare] = (await stored(proto)).selection.items;
      assert.deepEqual(bare.sources, [{ file: "src/Vue.vue", line: 7, column: 2, component: "Parts" }]);

      // Over the whole of the component with no one root: its parent's root, around it, is the
      // item.
      await proto.toolbarUntil(idle, "the toolbar");
      await box(proto, { x: 45, y: 45 }, { x: 255, y: 155 }, "1 item selected");
      const { selection } = await stored(proto);
      assert.deepEqual(titles(selection), [["View", "#view", true]]);
      assert.deepEqual(selection.items[0].covered.map((each) => each.selector), ["#parts", "#parts > li.marked:nth-of-type(1)", "#parts > li.bare:nth-of-type(2)"]);
    });
  }
});

describe("the host's side of the adapters", () => {
  test("puts what a detected adapter finds lacking in the payload, and its related files in sources.md, each failure named", async (t) => {
    const proto = protoSession(t);
    const site = await fixture(t, { "/": cards });
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    const before = hostAdapters.attr;
    t.after(() => (hostAdapters.attr = before));
    const asked = [];
    hostAdapters.attr = {
      check: async (page_, found) => [{ part: "element lines", reason: `lacking on ${found.title}` }],
      related: async (file) => {
        asked.push(file);
        if (file === actionButton) throw new Error("the dev server did not answer\nand more");
        return [{ file: "src/format.ts", why: `imported by ${file}` }, { file: app, why: `imported by ${file}` }];
      },
    };
    const driver = launchedDriver(engine, { headless: true });
    const target = { engine, size: "laptop", ...presets.laptop };
    const window_ = await driver.open(site.url, target, undefined, {});
    t.after(() => window_.close());
    // Two cards of one file and a button of another: each file asked of once.
    await window_.page().evaluate(() => {
      const items = ["#alpha", "#beta", "#alpha .one"].map((each) => document.querySelector(each));
      window.__protoPage.hold(items, "box", { kind: "box", x: 0, y: 0, width: 1, height: 1 });
    });
    const dir = tempDir("proto-parts");
    await collect(window_.page(), driver, { dir, id: "20261201-120000-1", time: "2026-12-01T12:00:00.000Z", target, prompt: null, history: window_.history });
    const { selection } = readSelection(dir);
    assert.deepEqual(asked, [card, actionButton]);
    // The parts are asked at once, so what they lack is listed as their answers come.
    const lacking = selection.absent.filter((each) => !["root", "route", "matched rules"].includes(each.part));
    assert.deepEqual(lacking.toSorted((a, b) => a.part.localeCompare(b.part)), [
      { part: "element lines", reason: "lacking on adapters" },
      { part: `imports of ${actionButton}`, reason: "the dev server did not answer" },
    ]);
    assert.equal(readFileSync(join(dir, "sources.md"), "utf8"), [
      "# Related files",
      [
        `- ${card}:2 - item 1's component, Card; item 2's component, Card; item 1's element; item 2's element`,
        `- ${actionButton}:2 - item 3's component, ActionButton; item 3's element`,
        `- src/format.ts - imported by ${card}`,
        `- ${app} - imported by ${card}`,
      ].join("\n"),
    ].join("\n\n") + "\n");
  });
});
