// The `vue` adapter of a selection (toolkits/frontend/proto/page/adapter-vue.js) and its host's
// side (adapters.mjs) on a real Vue 3 dev build: the app of fixtures/vue-app on a real Vite
// (helpers/vite-app.mjs) with vite-plugin-vue-devtools, which brings the inspector; the same app
// with code-inspector-plugin beside it; and with no inspector. Clicks and boxes are made as Daniel
// makes them, through the host's test seams (helpers/selection.mjs), and each Send's payload is
// read back against selection.v1.schema.json, in every engine the machine has; under CI=true a
// missing engine fails, elsewhere it skips with its reason. The host's rule on what a component
// imports is asked of it alone, against a stand-in for a dev server.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { describe, test } from "node:test";
import { hostAdapters } from "../../toolkits/frontend/proto/adapters.mjs";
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
      assert.deepEqual(clicked.selection.absent, []);
      assert.equal(clicked.related, relatedText(served.root, [
        `- ${actionButton}:6 - item 1's component, ActionButton; item 1's element`,
        "- src/assets/global.css - stylesheet of item 1's matched rules",
        `- ${card} - stylesheet of item 1's matched rules`,
        `- ${view} - the route's view, /cards`,
      ]));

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
      assert.deepEqual(boxed.selection.absent, []);
      assert.equal(boxed.related, relatedText(served.root, [
        `- ${card}:7 - item 1's component, Card; item 1's element; stylesheet of item 1's matched rules`,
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
      assert.deepEqual(refused.selection.absent, [{ part: `imports of ${card}`, reason: "the dev server answered 403" }]);
      assert.equal(refused.related, relatedText(served.root, [
        `- ${card}:7 - item 1's component, Card; item 1's element; stylesheet of item 1's matched rules`,
        `- ${view} - the route's view, /cards`,
      ]));
    });

    test(`${engine}: a click takes lines from code-inspector-plugin's attributes where it runs too, and on a build with no inspector says what is lacking`, async (t) => {
      const proto = protoSession(t);
      if (!(await proto.engine(t, engine))) return;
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
      assert.deepEqual(both.absent, []);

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
      assert.deepEqual(selection.absent.toSorted((a, b) => a.part.localeCompare(b.part)), [
        { part: "element lines", reason: noInspector },
        { part: `imports of ${file}`, reason: "the dev server's root is unknown" },
        { part: "items.1.sources", reason: "no adapter gave it" },
        { part: "root", reason: "no adapter gave it" },
      ]);
    });
  }
});

// A component's module with every form of import the host's rule tells apart, as Vite writes one.
const asServed = `import { createHotContext as __vite__createHotContext } from "/@vite/client";
import.meta.hot = __vite__createHotContext("/src/A.vue");
import { defineComponent } from "/node_modules/.vite/deps/vue.js?v=1";
import Card from "/src/Card.vue?t=123";
import {
  one,
  two as three,
} from "/src/many.js";
import "/src/side.css";
import virtual from "/@id/virtual:icons";
import remote from "//cdn.example.invalid/remote.js";
import Outside from "/@fs/shared/Outside.vue";
import Inside from "/@fs/app/src/Inside.vue";
import self from "/src/A.vue?vue&type=script";
export * from "/src/passed-on.js";
const lazy = () => import("/src/Lazy.vue");
const again = () => import( '/src/Card.vue' );
const named = (name) => import(\`/src/\${name}.vue\`);
const shown = "import('/src/InString.vue')";
// const old = () => import("/src/InLineComment.vue");
/*
import gone from "/src/InBlockComment.js";
*/
const sample = \`
import tpl from "/src/InTemplate.js";
\`;
const quotes = /["'\`]/g, later = () => import("/src/AfterPattern.vue");
`;

// A stand-in for a dev server on 127.0.0.1, answering each path of \`answers\` by its function and
// any other with 404; its URL.
const standIn = async (t, answers) => {
  const server = createServer((request, response) => {
    const answer = answers[new URL(request.url, "http://127.0.0.1").pathname];
    if (answer) answer(response);
    else response.writeHead(404).end();
  });
  await new Promise((done) => server.listen(0, "127.0.0.1", done));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return `http://127.0.0.1:${server.address().port}/`;
};

const served = (type, body) => (response) => response.writeHead(200, { "content-type": type }).end(body);

describe("the vue adapter's related files", () => {
  test("are the paths from the server's root that its module imports, each once, at most 20, or one line why they cannot be known", async (t) => {
    const url = await standIn(t, {
      "/src/A.vue": served("text/javascript", asServed),
      "/src/Wide.vue": served("text/javascript", Array.from({ length: 25 }, (_, n) => `import c${n} from "/src/c${n}.js";`).join("\n")),
      "/src/Page.vue": served("text/html", "<!doctype html>"),
      "/src/Broken.vue": served("text/javascript", "import a from ;"),
      "/src/Silent.vue": () => {},
      "/src/Stalled.vue": (response) => response.writeHead(200, { "content-type": "text/javascript" }).write("import a from "),
    });
    const related = (file, root = "/app") => hostAdapters.vue.related(file, { url: `${url}cards`, root });

    assert.deepEqual(await related("src/A.vue"), ["src/Card.vue", "src/many.js", "src/Inside.vue", "src/Lazy.vue", "src/AfterPattern.vue"].map((file) => ({ file, why: "imported by src/A.vue" })));
    assert.deepEqual((await related("src/Wide.vue")).map((each) => each.file), Array.from({ length: 20 }, (_, n) => `src/c${n}.js`));
    await assert.rejects(related("src/Broken.vue"), /^Error: the dev server's module could not be read: /);
    await Promise.all(
      [
        [related("src/Gone.vue"), "the dev server answered 404"],
        [related("src/Page.vue"), "the dev server answered with no module"],
        [related("src/Silent.vue"), "the dev server gave no answer in 5 s"],
        [related("src/Stalled.vue"), "the dev server gave no answer in 5 s"],
        [related("/elsewhere/B.vue"), "it is outside the dev server's root"],
        [related("/elsewhere/B.vue", null), "the dev server's root is unknown"],
      ].map(([asked, message]) => assert.rejects(asked, { message })),
    );
  });
});
