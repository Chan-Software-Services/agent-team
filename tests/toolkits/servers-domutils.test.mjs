// htmlparser2 as servers/ installs it for linkedom, on the domutils that servers/package.json's
// overrides puts in place of htmlparser2's ^3 (4.x, a major update; tests/repo.bats holds the lock
// to 4.1.0 or later). linkedom takes only htmlparser2's Parser, which uses no domutils; htmlparser2
// also hands domutils on as DomUtils, getFeed and parseFeed, which read the nodes its own, older
// domhandler builds. Both are run here, from each of htmlparser2's two builds.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire, findPackageJSON } from "node:module";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { test } from "node:test";
import { repoRoot } from "./helpers/mcp.mjs";

// A package's directory and package.json as an importer at `from` (a file URL) resolves it.
const resolvePackage = (name, from) => {
  const file = findPackageJSON(name, from);
  return { dir: dirname(file), pkg: JSON.parse(readFileSync(file, "utf8")) };
};
const esmEntry = ({ dir, pkg }) => pathToFileURL(join(dir, pkg.exports["."].import.default ?? pkg.exports["."].import));

const linkedom = resolvePackage("linkedom", pathToFileURL(join(repoRoot, "servers/package.json")));
const linkedomEntry = esmEntry(linkedom);
const htmlparser2Entry = esmEntry(resolvePackage("htmlparser2", linkedomEntry));

const builds = [
  ["import", await import(htmlparser2Entry.href)],
  ["require", createRequire(linkedomEntry)("htmlparser2")],
];

const MARKUP = '<ul id="boats"><li>Blue<li>Red</ul><p>Moored <b>here';

test("htmlparser2 takes domutils 4.1.0 or later", () => {
  const { version } = resolvePackage("domutils", htmlparser2Entry).pkg;
  const [major, minor] = version.split(".").map(Number);
  assert.ok(major > 4 || (major === 4 && minor >= 1), `domutils ${version}`);
});

for (const [build, { DomUtils, ElementType, parseDocument, parseFeed }] of builds) {
  test(`htmlparser2's DomUtils reads the nodes it parsed (${build})`, () => {
    const document = parseDocument(MARKUP);
    const items = DomUtils.findAll((element) => element.name === "li", document.children);
    assert.deepEqual(items.map((item) => DomUtils.textContent(item)), ["Blue", "Red"]);

    const list = DomUtils.getElementById("boats", document);
    assert.equal(list.type, ElementType.Tag);
    assert.equal(DomUtils.findOne((element) => element.name === "b", document.children).parent.name, "p");
    assert.equal(DomUtils.existsOne((element) => element.name === "table", document.children), false);
    assert.deepEqual(DomUtils.removeSubsets([items[1], list, items[0]]), [list]);
    assert.deepEqual(DomUtils.uniqueSort([items[1], items[0], items[1]]), items);
    assert.equal(DomUtils.getOuterHTML(list), '<ul id="boats"><li>Blue</li><li>Red</li></ul>');
  });

  test(`htmlparser2's parseFeed reads a feed (${build})`, () => {
    const feed = parseFeed(
      `<rss version="2.0"><channel><title>Tides</title><item><title>Spring tide</title>
       <link>https://news.example/tide</link></item></channel></rss>`,
    );
    assert.equal(feed.type, "rss");
    assert.equal(feed.title, "Tides");
    assert.deepEqual(
      feed.items.map(({ title, link }) => ({ title, link })),
      [{ title: "Spring tide", link: "https://news.example/tide" }],
    );
  });
}

test("linkedom reads a page of unclosed tags", async () => {
  const { parseHTML } = await import(linkedomEntry.href);
  const { document } = parseHTML(`<!doctype html><html><body>${MARKUP}</body></html>`);
  assert.deepEqual([...document.querySelectorAll("li")].map((item) => item.textContent), ["Blue", "Red"]);
  assert.equal(document.querySelector("#boats + p > b").textContent, "here");
});
