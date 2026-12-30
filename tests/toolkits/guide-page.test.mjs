import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { describe, test } from "node:test";
import { createContext, runInContext } from "node:vm";

import { repoRoot } from "./helpers/mcp.mjs";

const { parseHTML } = createRequire(join(repoRoot, "servers", "package.json"))("linkedom");

const COMMIT = "0123456789abcdef0123456789abcdef01234567";
const BLOB = `https://github.com/Chan-Software-Services/agent-team/blob/${COMMIT}`;
const PARTS = `<table id="parts">
<caption>Every part of the repository, from LAYOUT.md</caption>
<thead><tr><th>Part</th><th>What it is</th><th>Source</th><th>Explained in</th></tr></thead>
<tbody>
<tr><td><code>bin/</code></td><td>The scripts</td><td><cite>LAYOUT.md:9</cite></td><td></td></tr>
<tr><td><code>bin/team-queue</code></td><td>The work queue</td><td><cite>docs/queue.md:12-15</cite></td><td></td></tr>
<tr><td><code>crates/</code></td><td>The Rust core</td><td><cite>crates/team-cli/src/main.rs:3-9</cite></td><td></td></tr>
</tbody>
</table>`;

const skeleton = (name) =>
  readFileSync(join(repoRoot, "templates", "guide", name), "utf8")
    .replaceAll("EDITION-COMMIT", COMMIT)
    .replaceAll("EDITION-DATE", "2026-01-05");

const contents = () => skeleton("index.html").replace('<table id="parts"></table>', PARTS);

const memory = () => {
  const kept = new Map();
  return {
    kept,
    getItem: (key) => kept.get(key) ?? null,
    setItem: (key, value) => kept.set(key, value),
    removeItem: (key) => kept.delete(key),
  };
};

const open = (html, { storage = () => memory(), dark = false } = {}) => {
  const { document, window } = parseHTML(html);
  const listeners = {};
  const context = createContext({
    document,
    matchMedia: () => ({ matches: dark, addEventListener: () => {} }),
    addEventListener: (name, listener) => {
      listeners[name] = listener;
    },
  });
  Object.defineProperty(context, "localStorage", { get: storage });
  runInContext(readFileSync(join(repoRoot, "templates", "guide", "guide.js"), "utf8"), context);
  const send = (element, name) => element.dispatchEvent(new window.Event(name));
  return { document, listeners, send };
};

const shownParts = (document) =>
  [...document.querySelectorAll("#parts tbody tr")]
    .filter((row) => !row.hasAttribute("hidden"))
    .map((row) => row.querySelector("code").textContent);

describe("the guide's page script", () => {
  test("makes each cite a link to its lines at the edition's commit, as plain text for Markdown", () => {
    const { document } = open(contents());
    const links = [...document.querySelectorAll("cite a")];
    assert.deepEqual(
      links.map((link) => link.getAttribute("href")),
      [
        `${BLOB}/LAYOUT.md?plain=1#L9`,
        `${BLOB}/docs/queue.md?plain=1#L12-L15`,
        `${BLOB}/crates/team-cli/src/main.rs#L3-L9`,
      ],
    );
    assert.deepEqual(
      links.map((link) => link.getAttribute("aria-label")),
      ["Source: LAYOUT.md:9", "Source: docs/queue.md:12-15", "Source: crates/team-cli/src/main.rs:3-9"],
    );
  });

  test("filters the parts over path and words and says how many of how many are shown", () => {
    const { document, send } = open(contents());
    const input = document.querySelector("#filter");
    const count = document.querySelector("output");
    assert.equal(count.textContent, "3 of 3 shown");
    input.value = "Team-Queue";
    send(input, "input");
    assert.deepEqual(shownParts(document), ["bin/team-queue"]);
    assert.equal(count.textContent, "1 of 3 shown");
    input.value = "rust core";
    send(input, "input");
    assert.deepEqual(shownParts(document), ["crates/"]);
    input.value = "";
    send(input, "input");
    assert.equal(count.textContent, "3 of 3 shown");
  });

  test("keeps the reader's theme while it differs from the system's", () => {
    const storage = memory();
    const first = open(contents(), { storage: () => storage });
    const button = first.document.querySelector("header button");
    assert.equal(button.getAttribute("aria-pressed"), "false");
    first.send(button, "click");
    assert.equal(first.document.documentElement.getAttribute("data-theme"), "dark");
    assert.deepEqual([...storage.kept.values()], ["dark"]);
    const next = open(skeleton("chapter.html"), { storage: () => storage });
    assert.equal(next.document.documentElement.getAttribute("data-theme"), "dark");
    next.send(next.document.querySelector("header button"), "click");
    assert.equal(next.document.documentElement.hasAttribute("data-theme"), false);
    assert.equal(storage.kept.size, 0);
  });

  test("works where localStorage throws", () => {
    const { document, send } = open(contents(), {
      storage: () => {
        throw new Error("The operation is insecure.");
      },
    });
    assert.equal(document.querySelectorAll("cite a").length, 3);
    assert.equal(document.querySelector("output").textContent, "3 of 3 shown");
    const button = document.querySelector("header button");
    send(button, "click");
    assert.equal(document.documentElement.getAttribute("data-theme"), "dark");
    assert.equal(button.getAttribute("aria-pressed"), "true");
  });

  test("opens every folded section before printing", () => {
    const { document, listeners } = open(skeleton("chapter.html"));
    const fold = document.querySelector("details");
    fold.removeAttribute("open");
    listeners.beforeprint();
    assert.equal(fold.hasAttribute("open"), true);
  });
});
