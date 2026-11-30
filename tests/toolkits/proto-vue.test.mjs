// The `vue` adapter of a selection (toolkits/frontend/proto/page/adapter-vue.js) and its host's
// side (adapters.mjs) on a real Vue 3 dev build: the app of fixtures/vue-app on a real Vite
// (helpers/vite-app.mjs) with vite-plugin-vue-devtools, which brings the inspector; the same app
// with code-inspector-plugin beside it; and with no inspector. Clicks and boxes are made as Daniel
// makes them, through the host's test seams (helpers/selection.mjs), and each Send's payload is
// read back against selection.v1.schema.json: the first build's in every engine the machine has,
// the other two's in one of them. Under CI=true a missing engine fails, elsewhere it skips with
// its reason.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot } from "./helpers/mcp.mjs";
import { protoSession, readSelection } from "./helpers/proto.mjs";
import { engines, idle, open, pick, box, send } from "./helpers/selection.mjs";
import { viteApp } from "./helpers/vite-app.mjs";

const vueVersion = JSON.parse(readFileSync(join(repoRoot, "servers", "node_modules", "vue", "package.json"), "utf8")).version;

const app = "src/App.vue";
const view = "src/views/CardsView.vue";
const card = "src/components/Card.vue";
const cardTitle = "src/components/CardTitle.vue";
const actionButton = "src/components/ActionButton.vue";

// The middle of the card's "Save" button and of its title, and a box around the whole card and one
// around the two elements of the legend beside it, a component with two root elements.
const onSaveButton = { x: 120, y: 240 };
const onTitle = { x: 200, y: 120 };
const aroundCard = [{ x: 30, y: 70 }, { x: 370, y: 290 }];
const aroundLegend = [{ x: 390, y: 70 }, { x: 610, y: 160 }];

const places = (rows) => rows.map(([file, line, column, component]) => ({ file, line, column, component }));

// The components around the "Save" button, innermost first. vue-router's RouterView, between the
// view and the app, has no file.
const buttonChain = [["ActionButton", actionButton], ["Card", card], ["CardsView", view], ["App", app]];
const chainOf = (rows, root = "") => rows.map(([name, file]) => ({ name, file: `${root}${file}` }));

const routeOf = (viewFile) => [
  { path: "/", name: null, component: null, file: null },
  { path: "/cards", name: "cards", component: "CardsView", file: viewFile },
];

const detections = (attrNote = null) => [
  { id: "vue", detected: true, version: vueVersion, note: null },
  { id: "attr", detected: attrNote !== null, version: null, note: attrNote },
  { id: "none", detected: true, version: null, note: null },
];

const noInspector = "this Vue dev build has no vite-plugin-vue-inspector; add `vite-plugin-vue-devtools` 8 (it brings the inspector) or `vite-plugin-vue-inspector` to the Vite config's plugins";

const picked = ({ name, adapter, partial, component, sources, chain }) => ({ name, adapter, partial, component, sources, chain });

const relatedText = (root, lines) => `# Related files\n\nPaths are relative to the dev server's root, ${root}.\n\n${lines.join("\n")}\n`;

// What was lacking, but for the styles' own lines, which proto-styles.test.mjs holds.
const lacking = ({ absent }) => absent.filter((each) => !/styles|matched rules/.test(each.part));

// The payload of the pending selection, sent and read back with its sources.md, and the toolbar
// idle again.
const stored = async (proto) => {
  const dir = proto.selectionDir(await send(proto));
  const sent = { ...readSelection(dir), related: readFileSync(join(dir, "sources.md"), "utf8") };
  await proto.toolbarUntil(idle, "the toolbar");
  return sent;
};

describe("the vue adapter", () => {
  for (const engine of engines) {
    test(`${engine}: a click gives the element's line from the inspector, its component, the app's components around it and the route; a box gives a card as one item with its imports, and lifts a component with no one root to its parent`, async (t) => {
      const proto = protoSession(t);
      if (!(await proto.engine(t, engine))) return;
      const served = await viteApp(t, "vue-app");
      await open(proto, new URL("cards", served.url).href, `${engine}/laptop`);

      await pick(proto, onSaveButton);
      const clicked = await stored(proto);
      assert.deepEqual(clicked.selection.adapters, detections());
      assert.deepEqual(picked(clicked.selection.items[0]), {
        name: "ActionButton",
        adapter: "vue",
        partial: false,
        component: { name: "ActionButton", file: actionButton, line: 6, column: 3 },
        sources: places([[actionButton, 6, 3, "ActionButton"], [card, 7, 3, "Card"], [view, 7, 3, "CardsView"], [app, 11, 5, "App"], [app, 6, 3, "App"]]),
        chain: chainOf(buttonChain),
      });
      assert.deepEqual([clicked.selection.root, clicked.selection.route], [served.root, routeOf(view)]);
      assert.deepEqual(lacking(clicked.selection), []);

      // A template's comment beside its one element, which a dev build keeps: that element is the
      // component's root still.
      await pick(proto, onTitle);
      const [title] = (await stored(proto)).selection.items;
      assert.deepEqual(title.component, { name: "CardTitle", file: cardTitle, line: 7, column: 3 });

      await box(proto, ...aroundCard, "1 item selected");
      const boxed = await stored(proto);
      assert.deepEqual(boxed.selection.items.map((item) => [item.name, item.partial, item.component]), [["Card", false, { name: "Card", file: card, line: 7, column: 3 }]]);
      assert.deepEqual(boxed.selection.items[0].covered.map((each) => each.source), [
        { file: cardTitle, line: 7, column: 3 },
        { file: actionButton, line: 6, column: 3 },
        { file: actionButton, line: 6, column: 3 },
      ]);
      assert.deepEqual(lacking(boxed.selection), []);
      assert.equal(boxed.related, relatedText(served.root, [
        `- ${card}:7 - item 1's component, Card; item 1's element`,
        `- ${actionButton} - imported by ${card}`,
        `- ${cardTitle} - imported by ${card}`,
        `- ${view} - the route's view, /cards`,
      ]));

      await box(proto, ...aroundLegend, "1 item selected");
      const legend = (await stored(proto)).selection;
      assert.deepEqual(legend.items.map((item) => [item.name, item.partial, item.component.file]), [["CardsView", true, view]]);
      assert.deepEqual(legend.items[0].covered.map((each) => each.source), [
        { file: "src/components/CardLegend.vue", line: 6, column: 3 },
        { file: "src/components/CardLegend.vue", line: 7, column: 3 },
      ]);

      // A module the dev server will not give: its imports alone are lacking.
      writeFileSync(join(served.root, "refused"), `/${card}\n`);
      await box(proto, ...aroundCard, "1 item selected");
      const refused = await stored(proto);
      assert.deepEqual(lacking(refused.selection), [{ part: `imports of ${card}`, reason: "the dev server answered 403" }]);
      assert.equal(refused.related, relatedText(served.root, [
        `- ${card}:7 - item 1's component, Card; item 1's element`,
        `- ${view} - the route's view, /cards`,
      ]));
    });
  }

  test("takes lines from code-inspector-plugin's attributes where it runs too, and says what a build with no inspector lacks", async (t) => {
    const proto = protoSession(t);
    const [engine] = (await proto.available(t, 1)) ?? [];
    if (!engine) return;
    const attributed = await viteApp(t, "vue-app", { VUE_FIXTURE_ATTR: "1" });
    await open(proto, new URL("cards", attributed.url).href, `${engine}/laptop`);
    await pick(proto, onSaveButton);
    const both = (await stored(proto)).selection;
    assert.deepEqual(both.adapters, detections("elements carry data-insp-path"));
    // The attribute a component's user wrote on it stands for its root element's own, and leaves
    // that element no location of the inspector's.
    assert.deepEqual(picked(both.items[0]), {
      name: "ActionButton",
      adapter: "vue",
      partial: false,
      component: { name: "ActionButton", file: actionButton, line: null, column: null },
      sources: places([[card, 9, 5, "Card"], [view, 8, 5, "CardsView"], [app, 12, 7, "App"], [app, 11, 5, "App"], [app, 6, 3, "App"]]),
      chain: chainOf(buttonChain),
    });
    assert.deepEqual([both.root, both.route], [attributed.root, routeOf(view)]);
    assert.deepEqual(lacking(both), []);

    const bare = await viteApp(t, "vue-app", { VUE_FIXTURE_NO_INSPECTOR: "1" });
    await open(proto, new URL("cards", bare.url).href, `${engine}/laptop`);
    await pick(proto, onSaveButton);
    const { selection } = await stored(proto);
    const file = `${bare.root}/${actionButton}`;
    assert.deepEqual(selection.adapters, detections());
    assert.deepEqual(picked(selection.items[0]), {
      name: "ActionButton",
      adapter: "vue",
      partial: false,
      component: { name: "ActionButton", file, line: null, column: null },
      sources: [],
      chain: chainOf(buttonChain, `${bare.root}/`),
    });
    assert.deepEqual([selection.root, selection.route], [null, routeOf(`${bare.root}/${view}`)]);
    assert.deepEqual(lacking(selection).toSorted((a, b) => a.part.localeCompare(b.part)), [
      { part: "element lines", reason: noInspector },
      { part: `imports of ${file}`, reason: "the dev server's root is unknown" },
      { part: "items.1.sources", reason: "no adapter gave it" },
      { part: "root", reason: "no adapter gave it" },
    ]);
  });
});
