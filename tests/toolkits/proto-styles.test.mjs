// A selection item's matched CSS rules (toolkits/frontend/proto/styles.mjs), read as the agent
// reads them: a click and "Send" in the prototyping window, driven through the host's test seams,
// against fixture sites on 127.0.0.1 and one stylesheet on [::1], another origin. It checks each
// item's items/<k>/styles.md section of matched rules, the stylesheets sources.md names and what
// `absent` says could not be read, in every engine: Chromium and the Agent Chrome over the DevTools
// protocol, Firefox and WebKit by the stylesheet walk, which must order the rules and mark them
// [overridden] as the browser's cascade does. Every engine the machine has runs; under CI=true a
// missing one fails, elsewhere it skips with its reason; the Agent Chrome is a throwaway one.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { describe, test } from "node:test";
import { startChrome } from "./helpers/chrome.mjs";
import { protoSession, readSelection } from "./helpers/proto.mjs";
import { engines, fixture, open, pick, send } from "./helpers/selection.mjs";

// Where each page's card is clicked: the card is at 40,40, 200x80.
const onCard = { x: 60, y: 60 };
const geometry = "position: absolute; left: 40px; top: 40px; width: 200px; height: 80px";
const page_ = (head, body) => `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>styled</title>
<style>body { margin: 0px }</style>
${head}
${body}`;

const css = (text) => (request, response) => {
  response.writeHead(200, { "content-type": "text/css; charset=utf-8" });
  response.end(text);
};

// A server on [::1], which the localhost guard's rule makes another origin, answering one
// stylesheet.
async function foreign(t, text) {
  const server = createServer(css(text));
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "::1", resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return `http://[::1]:${server.address().port}/foreign.css`;
}

// The selection of the card of the window's page, clicked and sent: its item's styles.md, the
// matched rules' section of it alone, sources.md and selection.json.
async function sent(proto) {
  await pick(proto, onCard);
  const id = await send(proto);
  const dir = proto.selectionDir(id);
  const { selection } = readSelection(dir);
  const styles = readFileSync(join(dir, "items/1/styles.md"), "utf8");
  const at = styles.indexOf("## Matched rules");
  return {
    selection,
    styles,
    matched: at < 0 ? null : styles.slice(at),
    computed: Object.fromEntries([...styles.slice(0, at).matchAll(/^- ([a-z-]+): (.*)$/gm)].map(([, name, value]) => [name, value])),
    sources: readFileSync(join(dir, "sources.md"), "utf8"),
    absent: selection.absent.filter((each) => each.part === "matched rules").map((each) => each.reason),
  };
}

// The matched rules' section as a styles.md has it: `rules` each [selector, file, specificity,
// declarations, conditions], the specificity written on the walk alone, a null file for
// element.style.
function section(walk, rules) {
  const blocks = rules.map(([selector, file, specificity, declarations, conditions = ""]) => {
    const heading = file === null ? "### element.style" : `### \`${selector}\` - ${file}${walk ? `, specificity ${specificity}` : ""}${conditions}`;
    return `${heading}\n\n${declarations.map((each) => `- ${each}\n`).join("")}`;
  });
  return `## Matched rules, lowest priority first (${walk ? "stylesheet walk" : "cdp"})\n\n${blocks.join("\n")}`;
}

const walks = (engine) => engine !== "chromium";
const capability = (engine) => (walks(engine) ? "stylesheet-walk" : "cdp");

const vite = "/abs/app/src/components/Card.vue";

// The ticket's page: a linked sheet and one it imports, a sheet of another origin, Vite's <style>,
// a plain one, a constructed one and an inline style.
async function cardSite(t) {
  const otherOrigin = await foreign(t, ".card { border-top-style: dotted }");
  const html = page_(`<link rel="stylesheet" href="/assets/app.css">
<link rel="stylesheet" href="${otherOrigin}">
<style data-vite-dev-id="${vite}?vue&amp;type=style&amp;index=0&amp;scoped=1">
.card[data-v-7ba5bd90] { color: rgb(4, 4, 4); margin: 0px }
</style>
<style>
div.card { color: rgb(5, 5, 5) !important; padding: 4px }
.card.primary { color: rgb(6, 6, 6); padding-left: 2px }
.card { &.primary { text-decoration-line: underline } }
:where(#card) { text-align: center }
:is(#nobody, .card) { letter-spacing: 1px }
@media (min-width: 1px) { .card { z-index: 3 } }
@media (max-width: 1px) { .card { z-index: 4 } }
@supports (display: grid) { .card { cursor: pointer } }
@supports (display: nope) { .card { cursor: wait } }
.other, .card::before { content: "none of it" }
</style>
<style media="(max-width: 1px)">.card { z-index: 5 }</style>`, `<div id="card" class="card primary" data-v-7ba5bd90 style="font-weight: 700; outline-style: solid">Card</div>
<script>
  const constructed = new CSSStyleSheet();
  constructed.replaceSync(".card { word-spacing: 1px }");
  document.adoptedStyleSheets = [constructed];
</script>`);
  const site = await fixture(t, {
    "/": html,
    // The same page, its dev server's root told by an adapter, as a framework's would be.
    "/rooted": `${html}<script>window.__protoPage.register({ id: "vue", detect: () => ({ detected: true }), root: () => "/abs/app" })</script>`,
    "/assets/app.css": css(`@import url("/assets/base.css");\n.card { ${geometry}; padding-top: 8px; background-color: rgb(1, 1, 1) }\n`),
    "/assets/base.css": css("div { margin-top: 2px; line-height: 3 }\n"),
  });
  return { ...site, otherOrigin };
}

// What the card's rules are, in cascade order. The walk cannot read the other origin's.
const cardRules = (walk, { viteFile = vite } = {}) => [
  [":where(#card)", "inline <style> 3", "0,0,0", ["text-align: center"]],
  ["div", "/assets/base.css", "0,0,1", ["margin-top: 2px [overridden]", "line-height: 3"]],
  [".card", "/assets/app.css", "0,1,0", ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px", "padding-top: 8px [overridden]", "background-color: rgb(1, 1, 1)"]],
  ...(walk ? [] : [[".card", "/foreign.css", null, ["border-top-style: dotted"]]]),
  [".card", "inline <style> 3", "0,1,0", ["z-index: 3"]],
  [".card", "inline <style> 3", "0,1,0", ["cursor: pointer"]],
  [".card", "a constructed stylesheet", "0,1,0", ["word-spacing: 1px"]],
  ["div.card", "inline <style> 3", "0,1,1", ["padding: 4px", "color: rgb(5, 5, 5) !important"]],
  [".card[data-v-7ba5bd90]", viteFile, "0,2,0", ["color: rgb(4, 4, 4) [overridden]", "margin: 0px"]],
  [".card.primary", "inline <style> 3", "0,2,0", ["color: rgb(6, 6, 6) [overridden]", "padding-left: 2px"]],
  [".card { &.primary }", "inline <style> 3", "0,2,0", ["text-decoration-line: underline"]],
  [":is(#nobody, .card)", "inline <style> 3", "1,0,0", ["letter-spacing: 1px"]],
  [null, null, null, ["font-weight: 700", "outline-style: solid"]],
];

describe("an item's matched rules", () => {
  for (const engine of engines) {
    test(`${engine}: are listed in cascade order with the overridden declarations marked, each rule's file, and the element's own style last`, async (t) => {
      const proto = protoSession(t);
      const site = await cardSite(t);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      assert.equal(got.matched, section(walks(engine), cardRules(walks(engine))));
      assert.equal(got.selection.capabilities.matchedRules, capability(engine));
      assert.equal(got.selection.capabilities.cssLines, false);
      assert.ok(got.styles.startsWith("# Item 1: div\n\n## Computed\n\n- display: block\n"), got.styles.slice(0, 80));
      assert.deepEqual(got.absent, walks(engine) ? [`${site.otherOrigin}: another origin's stylesheet cannot be read`] : []);
      // Each stylesheet file once; a <style> with no module's id is no file.
      const files = ["/assets/base.css", "/assets/app.css", ...(walks(engine) ? [] : ["/foreign.css"]), vite];
      assert.equal(got.sources, `# Related files\n\n${files.map((file) => `- ${file} - stylesheet of item 1's matched rules\n`).join("")}`);
    });

    test(`${engine}: name a file under the page's root relative to it`, async (t) => {
      const proto = protoSession(t);
      const site = await cardSite(t);
      if (!(await proto.engine(t, engine))) return;
      await open(proto, `${site.url}rooted`, `${engine}/laptop`);
      const got = await sent(proto);
      assert.equal(got.selection.root, "/abs/app");
      assert.equal(got.matched, section(walks(engine), cardRules(walks(engine), { viteFile: "src/components/Card.vue" })));
      assert.ok(got.sources.includes("\n- src/components/Card.vue - stylesheet of item 1's matched rules\n"), got.sources);
    });

    test(`${engine}: follow the cascade layers, an !important in an earlier layer winning over a later one's and over none's`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
@layer reset, theme;
@layer theme { .card { color: rgb(2, 2, 2); z-index: 2 !important; letter-spacing: 2px } }
@layer reset { #card.card { color: rgb(1, 1, 1); z-index: 1 !important } }
@layer { .card { column-gap: 1px !important; row-gap: 1px } }
@layer { .card { column-gap: 2px !important; row-gap: 2px } }
@layer outer { .card { text-indent: 3px } @layer inner { #card { text-indent: 1px } } }
@media (max-width: 1px) { @layer late { .card { order: 9 } } }
@layer last, late;
@layer late { .card { order: 2 } }
@layer last { .card { order: 1 } }
.card { color: rgb(3, 3, 3); z-index: 3 !important }
</style>
<style>@import url("/layered.css") layer(imported);</style>`, `<div id="card" class="card" style="${geometry}; column-gap: 5px; z-index: 4">Card</div>`),
        "/layered.css": css(".card { word-spacing: 1px }\n"),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const style = "inline <style> 2";
      assert.equal(got.matched, section(walks(engine), [
        ["#card.card", style, "1,1,0", ["color: rgb(1, 1, 1) [overridden]", "z-index: 1 !important"], ", @layer reset"],
        [".card", style, "0,1,0", ["color: rgb(2, 2, 2) [overridden]", "letter-spacing: 2px", "z-index: 2 !important [overridden]"], ", @layer theme"],
        [".card", style, "0,1,0", ["row-gap: 1px [overridden]", "column-gap: 1px !important"], ", @layer (anonymous)"],
        [".card", style, "0,1,0", ["row-gap: 2px", "column-gap: 2px !important [overridden]"], ", @layer (anonymous)"],
        ["#card", style, "1,0,0", ["text-indent: 1px [overridden]"], ", @layer outer.inner"],
        [".card", style, "0,1,0", ["text-indent: 3px"], ", @layer outer"],
        // "late" is declared after "last": a layer a rule that does not apply names is not declared.
        [".card", style, "0,1,0", ["order: 1 [overridden]"], ", @layer last"],
        [".card", style, "0,1,0", ["order: 2"], ", @layer late"],
        [".card", "/layered.css", "0,1,0", ["word-spacing: 1px"], ", @layer imported"],
        [".card", style, "0,1,0", ["color: rgb(3, 3, 3)", "z-index: 3 !important [overridden]"]],
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px", "column-gap: 5px [overridden]", "z-index: 4 [overridden]"]],
      ]));
      // The marks are the browser's own cascade's.
      const winners = { color: "rgb(3, 3, 3)", "z-index": "1", "column-gap": "1px", "row-gap": "2px", "letter-spacing": "2px" };
      assert.deepEqual(Object.fromEntries(Object.keys(winners).map((name) => [name, got.computed[name]])), winners);
      assert.deepEqual(got.absent, []);
    });

    test(`${engine}: weigh each selector as the cascade does, and keep what a shorthand and its parts leave each other`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
html body > div.card { --a: 1 }
div#card { --b: 1 }
.card:not(#nobody, .other) { --c: 1 }
div:has(> span.nobody, > span) { --d: 1 }
div:nth-child(1 of .card) { --e: 1 }
.absent, div.card.md\\:flex { --f: 1 }
div:lang(en) { --g: 1 }
[data-x="a]b"] { --h: "a;b" }
.md\\:flex { --i: 1 }
:where(.card, #nobody) { --j: 1 }
body div { --k: 1 }
div { --p: 1px; margin: var(--p); margin-top: 3px }
* { border-top-width: 0px; border-top-style: none }
.card { border: 1px solid red }
body { container: page / inline-size }
@container page (min-width: 1px) { @container (min-width: 2px) { .card { --q: 1 } } }
.card[lang] { border-top: 2px dashed blue }
</style>`, `<div id="card" class="card md:flex" data-x="a]b" lang="en" style="${geometry}"><span></span></div>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const style = "inline <style> 2";
      const walk = walks(engine);
      // CSSOM holds no text of a shorthand with var() that its rule overrode in part.
      const unread = (side) => `margin-${side}: (set by a shorthand with var(), which cannot be read here)`;
      const margin = walk
        ? [unread("right"), unread("bottom"), unread("left"), "margin-top: 3px"]
        : ["margin: var(--p)", "margin-top: 3px"];
      assert.equal(got.matched, section(walk, [
        [":where(.card, #nobody)", style, "0,0,0", ["--j: 1"]],
        ["*", style, "0,0,0", ["border-top-width: 0px [overridden]", "border-top-style: none [overridden]"]],
        ["div", style, "0,0,1", ["--p: 1px", ...margin]],
        ["body div", style, "0,0,2", ["--k: 1"]],
        // Overridden in its top edge alone, the shorthand still stands for the others.
        ["[data-x=\"a]b\"]", style, "0,1,0", ["--h: \"a;b\""]],
        [".md\\:flex", style, "0,1,0", ["--i: 1"]],
        [".card", style, "0,1,0", ["border: 1px solid red"]],
        [".card", style, "0,1,0", ["--q: 1"], ", @container page (min-width: 1px), @container (min-width: 2px)"],
        ["div:lang(en)", style, "0,1,1", ["--g: 1"]],
        ["div:has(> span.nobody, > span)", style, "0,1,2", ["--d: 1"]],
        ["html body > div.card", style, "0,1,3", ["--a: 1"]],
        [".card[lang]", style, "0,2,0", ["border-top: 2px dashed blue"]],
        ["div:nth-child(1 of .card)", style, "0,2,1", ["--e: 1"]],
        [".absent, div.card.md\\:flex", style, "0,2,1", ["--f: 1"]],
        ["div#card", style, "1,0,1", ["--b: 1"]],
        [".card:not(#nobody, .other)", style, "1,1,0", ["--c: 1"]],
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px"]],
      ]));
      assert.deepEqual(got.absent, walk ? ["@container page (min-width: 1px), @container (min-width: 2px): whether it applies cannot be asked, so its declarations override nothing here"] : []);
    });

    test(`${engine}: set a logical property against the physical one it names under the element's writing mode and direction`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
:where(.card) { all: unset; margin-left: 4px }
div { margin-top: 1px; margin-right: 2px; margin-bottom: 3px; min-height: 1px; border-bottom-right-radius: 1px }
.card { writing-mode: vertical-rl; direction: rtl; margin-block-start: 5px; margin-inline-start: 6px; min-inline-size: 2px; border-start-start-radius: 7px }
</style>`, `<div class="card" style="${geometry}">Card</div>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const style = "inline <style> 2";
      assert.equal(got.matched, section(walks(engine), [
        // However the object model writes it out, a rule's `all` is one declaration.
        [":where(.card)", style, "0,0,0", ["all: unset", "margin-left: 4px"]],
        ["div", style, "0,0,1", ["margin-top: 1px", "margin-right: 2px [overridden]", "margin-bottom: 3px [overridden]", "min-height: 1px [overridden]", "border-bottom-right-radius: 1px [overridden]"]],
        [".card", style, "0,1,0", ["writing-mode: vertical-rl", "direction: rtl", "margin-block-start: 5px", "margin-inline-start: 6px", "min-inline-size: 2px", "border-start-start-radius: 7px"]],
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px"]],
      ]));
      const winners = { "margin-top": "1px", "margin-right": "5px", "margin-bottom": "6px", "margin-left": "4px", "min-height": "2px", "border-bottom-right-radius": "7px" };
      assert.deepEqual(Object.fromEntries(Object.keys(winners).map((name) => [name, got.computed[name]])), winners);
    });

    test(`${engine}: head a nested rule with its parents' selectors around its own`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
body { & .card { &[data-x] { --n: 1 } @media (min-width: 1px) { --m: 1 } } }
</style>`, `<div class="card" data-x style="${geometry}">Card</div>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const style = "inline <style> 2";
      assert.equal(got.matched, section(walks(engine), [
        ["body { & .card }", style, "0,1,1", ["--m: 1"]],
        ["body { & .card { &[data-x] } }", style, "0,2,1", ["--n: 1"]],
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px"]],
      ]));
    });

    test(`${engine}: mark nothing against a rule that may not apply, and nothing a revert-layer hands back to`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
body { container-type: inline-size }
.card { color: rgb(1, 1, 1) }
@container (min-width: 5000px) { .card { color: rgb(2, 2, 2) } }
@layer a, b;
@layer a { .card { z-index: 1 } }
@layer b { .card { z-index: revert-layer } }
:scope { color: rgb(9, 9, 9) !important }
</style>`, `<div class="card" style="${geometry}">Card</div>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const style = "inline <style> 2";
      const walk = walks(engine);
      // The browser drops the block that does not apply; the walk lists it and says it cannot tell.
      const unasked = [".card", style, "0,1,0", ["color: rgb(2, 2, 2)"], ", @container (min-width: 5000px)"];
      assert.equal(got.matched, section(walk, [
        [".card", style, "0,1,0", ["z-index: 1"], ", @layer a"],
        [".card", style, "0,1,0", ["z-index: revert-layer"], ", @layer b"],
        [".card", style, "0,1,0", ["color: rgb(1, 1, 1)"]],
        ...(walk ? [unasked] : []),
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px"]],
      ]));
      assert.deepEqual([got.computed.color, got.computed["z-index"]], ["rgb(1, 1, 1)", "1"]);
      assert.deepEqual(got.absent, walk ? ["@container (min-width: 5000px): whether it applies cannot be asked, so its declarations override nothing here"] : []);
    });

    test(`${engine}: keep the !important of the element's own shadow tree above the page's`, async (t) => {
      const proto = protoSession(t);
      const site = await fixture(t, {
        "/": page_(`<style>
.card { color: rgb(1, 1, 1) !important; z-index: 2 }
</style>`, `<div class="card" style="${geometry}">Card</div>
<script>document.querySelector(".card").attachShadow({ mode: "open" }).innerHTML = "<style>:host { color: rgb(7, 7, 7) !important; z-index: 3 }</style><slot></slot>"</script>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      const walk = walks(engine);
      const host = [":host", "a shadow tree's <style>", null, ["z-index: 3 [overridden]", "color: rgb(7, 7, 7) !important"]];
      assert.equal(got.matched, section(walk, [
        ...(walk ? [] : [host]),
        [".card", "inline <style> 2", "0,1,0", ["z-index: 2", `color: rgb(1, 1, 1) !important${walk ? "" : " [overridden]"}`]],
        [null, null, null, ["position: absolute", "left: 40px", "top: 40px", "width: 200px", "height: 80px"]],
      ]));
      assert.deepEqual([got.computed.color, got.computed["z-index"]], ["rgb(7, 7, 7)", "2"]);
      assert.deepEqual(got.absent, walk ? ["item 1: the rules of a shadow tree that styles the element are not walked"] : []);
    });

    test(`${engine}: say what could not be walked, and keep the computed styles when the rules cannot be read`, async (t) => {
      const proto = protoSession(t);
      const otherOrigin = await foreign(t, "@layer theirs { .card { order: 1 } }");
      const site = await fixture(t, {
        "/": page_(`<link rel="stylesheet" href="${otherOrigin}">
<style>
@layer ours { .card { order: 2 } }
@layer mine { .card { flex-grow: 1 } }
@scope (body) { .card { z-index: 1 } }
</style>`, `<div class="card" style="${geometry}">Card</div>`),
        "/broken": page_("", `<div class="card" style="${geometry}">Card</div>
<script>Object.defineProperty(document, "styleSheets", { get() { throw new Error("no sheets here"); } })</script>`),
      });
      if (!(await proto.engine(t, engine))) return;
      await open(proto, site.url, `${engine}/laptop`);
      const got = await sent(proto);
      assert.deepEqual(got.absent, walks(engine)
        ? [
          `${otherOrigin}: another origin's stylesheet cannot be read`,
          "inline <style> 2: its @scope rules are not walked",
          `${otherOrigin}: its cascade layers are unknown, so the rules of the page's layers may be out of order`,
        ]
        : []);
      assert.equal(got.matched.includes("z-index: 1"), !walks(engine), got.matched);
      assert.match(got.matched, /order: 2/);

      assert.equal((await proto.run(["open", `${site.url}broken`])).status, 0);
      await proto.toolbarUntil((read) => read.drawn && read.status === null, "the broken page's toolbar");
      const broken = await sent(proto);
      assert.equal(broken.computed.position, "absolute");
      if (walks(engine)) {
        // WebKit's message names the error's class too.
        const why = engine === "webkit" ? "Error: no sheets here" : "no sheets here";
        assert.deepEqual(broken.absent, [`item 1: ${why}`]);
        assert.equal(broken.matched, `## Matched rules, lowest priority first (stylesheet walk)\n\nNot collected: ${why}.\n`);
      } else {
        assert.deepEqual(broken.absent, []);
        assert.match(broken.matched, /^### element\.style$/m);
      }
    });
  }

  test("agent-chrome: are read over the DevTools protocol, as in Chromium", async (t) => {
    const site = await cardSite(t);
    const chrome = await startChrome([]);
    t.after(() => chrome.close());
    const proto = protoSession(t, { env: { PROTO_AGENT_CHROME_URL: chrome.browserUrl } });
    await open(proto, site.url, "agent-chrome/window");
    const got = await sent(proto);
    assert.equal(got.matched, section(false, cardRules(false)));
    assert.equal(got.selection.capabilities.matchedRules, "cdp");
    assert.deepEqual(got.absent, []);
  });
});
