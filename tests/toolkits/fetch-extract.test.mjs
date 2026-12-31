// servers/fetch-extract.mjs, the reader of a page's text that `team fetch` runs in a stage with no
// network: pages written here go in on stdin, as the page reader gives it a page, and what it
// prints is read back. It is no MCP server, so the tests run the script itself.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";

import { repoRoot, tempDir } from "./helpers/mcp.mjs";

const ADDRESS = "https://news.example/2026/05/harbour.html";
const SENTENCE =
  "The harbour wall was rebuilt over two winters, stone by stone, while the boats moored further along the river and waited for the spring tides. ";

// The time limit is only there to end a hang: the longest page takes seconds of CPU, which a loaded
// machine can stretch past a minute.
const run = (page, { address = ADDRESS, charset, cwd = tempDir("page") } = {}) =>
  spawnSync(
    process.execPath,
    [join(repoRoot, "servers", "fetch-extract.mjs"), address, ...(charset ? [charset] : [])],
    { input: page, cwd, encoding: "utf8", timeout: 180_000, maxBuffer: 2 ** 25 },
  );

const extracted = (page, options) => {
  const { status, stdout, stderr } = run(page, options);
  assert.equal(stderr, "");
  assert.equal(status, 0);
  return JSON.parse(stdout);
};

const html = (body, head = "") => `<!doctype html><html><head>${head}</head><body>${body}</body></html>`;
const article = (body, head = "") =>
  html(
    `<nav><a href="/">Home</a> <a href="/about">About</a></nav>
     <article><h1>The harbour wall</h1><p>${SENTENCE.repeat(3)}</p>${body}<p>${SENTENCE.repeat(3)}</p></article>
     <footer>All rights reserved</footer>`,
    /<title>/.test(head) ? head : `<title>The harbour wall</title>${head}`,
  );

describe("a page with an article", () => {
  test("gives its title, author, date and text, without what stands around it", () => {
    const page = article(
      "<p>The plan is <a href='../plan.html?year=2026'>on the council's site</a>.</p>",
      `<title>The harbour wall | News Example</title>
       <meta property="og:title" content="The harbour wall">
       <meta name="author" content="By Ada Example">
       <meta property="article:published_time" content="2026-05-03T08:15:00+02:00">`,
    );
    const { text, ...rest } = extracted(page);
    assert.deepEqual(rest, {
      title: "The harbour wall",
      author: "Ada Example",
      published: "2026-05-03",
      abstract: null,
      pdf: null,
      citation: {},
      subscribers: false,
      password: false,
    });
    assert.deepEqual(text.split("\n\n"), [
      SENTENCE.repeat(3).trim(),
      "The plan is [on the council's site](https://news.example/2026/plan.html?year=2026).",
      SENTENCE.repeat(3).trim(),
    ]);
  });

  test("names every author its citation tags give, whatever line stands in the page", () => {
    const { author } = extracted(
      article(
        '<div class="byline">[Submitted on 12 Jun 2026]</div>',
        `<title>The harbour wall</title>
         <meta name="citation_author" content="Example, Ada"><meta name="citation_author" content="Sample, Ben">`,
      ),
    );
    assert.equal(author, "Example, Ada; Sample, Ben");
  });

  test("parts the date from the author when one line of the page gives both", () => {
    for (const [line, author, published] of [
      ["May 3, 2026 \u00b7 Ada Example", "Ada Example", "2026-05-03"],
      ["By Ada Example | 3 May 2026", "Ada Example", "2026-05-03"],
      ["Ada Example \u2022 The Harbour Desk", "Ada Example \u2022 The Harbour Desk", null],
    ]) {
      const said = extracted(article("").replace("</h1>", `</h1><div class="byline">${line}</div>`));
      assert.deepEqual([said.author, said.published], [author, published]);
    }
  });

  test("keeps its headings, lists, code, quotes, tables and pictures' words as Markdown", () => {
    const body = `
      <h2>What was <em>used</em></h2>
      <ul><li>Granite</li><li>Lime <b>mortar</b><ol><li>wet</li><li>dry</li></ol></li></ul>
      <pre><code>wall --height 3 \\
  --length 40</code></pre>
      <p>Run <code>wall</code> twice,<br>then stop.</p>
      <blockquote><p>It held.</p><p>All winter.</p></blockquote>
      <table><tr><th>Year</th><th>Metres</th></tr><tr><td>2025</td><td>12 | 13</td></tr></table>
      <p><img src="/wall.jpg" alt="The wall at low tide"> <img src="/dot.gif" alt=""></p>
      <p>About 10<sup>3</sup> stones.</p>`;
    assert.deepEqual(extracted(article(body)).text.split("\n\n").slice(1, -1), [
      "## What was used",
      "- Granite\n- Lime mortar\n  1. wet\n  2. dry",
      "```\nwall --height 3 \\\n  --length 40\n```",
      "Run `wall` twice,\nthen stop.",
      "> It held.\n>\n> All winter.",
      "| Year | Metres |\n| --- | --- |\n| 2025 | 12 \\| 13 |",
      "![The wall at low tide](https://news.example/wall.jpg)",
      "About 10^3 stones.",
    ]);
  });

  test("gives a link's address only when it is one a reader can open", () => {
    const body = `<p>See <a href="#notes">the notes</a>, <a href="javascript:steal()">this</a>,
      <a href="data:text/html,x">that</a>, <a href="//other.example/a b">the other</a> and
      <a href="mailto:ada@example.com">Ada</a>, or <a href="/wall_(harbour)">the wall</a>.</p>`;
    assert.equal(
      extracted(article(body)).text.split("\n\n")[1],
      "See the notes, this, that, [the other](https://other.example/a%20b) and " +
        "[Ada](mailto:ada@example.com), or [the wall](https://news.example/wall_%28harbour%29).",
    );
  });

  test("reads its links from the address its own base names", () => {
    const page = article("<p>See <a href='plan'>the plan</a>.</p>", "<base href='/docs/'>");
    assert.match(extracted(page).text, /\[the plan\]\(https:\/\/news\.example\/docs\/plan\)/);
  });

  test("leaves out what the page hides from its reader", () => {
    const body = `<p>Seen.</p><p hidden>Hidden one.</p><p style="display: none">Hidden two.</p>
      <p aria-hidden="true">Hidden three.</p><noscript><p>Turn scripts on.</p></noscript>`;
    const { text } = extracted(article(body));
    assert.match(text, /Seen\./);
    assert.doesNotMatch(text, /Hidden|Turn scripts on/);
  });
});

describe("a page with no article", () => {
  test("gives all its text, with its links", () => {
    const page = html(
      `<h1>Boats</h1><ul><li><a href="/blue">Blue boat</a></li><li><a href="/red">Red boat</a></li></ul>`,
      "<title>Boats for hire</title>",
    );
    const { title, author, published, text } = extracted(page);
    assert.deepEqual({ title, author, published }, { title: "Boats for hire", author: null, published: null });
    assert.match(text, /\[Blue boat\]\(https:\/\/news\.example\/blue\)/);
    assert.match(text, /\[Red boat\]\(https:\/\/news\.example\/red\)/);
  });

  test("gives the text of a page that leaves out its html, head and body tags", () => {
    const { title, text } = extracted("<title>Short</title><p>One line.<p>Another line.");
    assert.deepEqual({ title, text }, { title: "Short", text: "One line.\n\nAnother line." });
  });

  test("gives a lone abstract whole, as doi.org hands it over", () => {
    const { text } = extracted("<h2>Abstract</h2><p>We boil water in <i>H</i><sub>2</sub>O.</p>");
    assert.equal(text, "## Abstract\n\nWe boil water in H2O.");
  });

  test("is called by its first heading when it has no title of its own", () => {
    assert.equal(extracted(html("<h1>Boats <i>for hire</i></h1><p>Two of them.</p>")).title, "Boats for hire");
  });

  test("gives no text for a page that holds none", () => {
    for (const page of ["", html("<div id='root'></div><script>render()</script>", "<title>App</title>")]) {
      assert.equal(extracted(page).text, "");
    }
  });
});

describe("a page that asks for a password", () => {
  const form = `<form><h2>Log in</h2><label>Name <input name="name"></label>
    <label>Password <input type="password"></label><button>Go</button></form>`;

  test("has no text when it holds only the form and the links around it", () => {
    const page = html(`${form}<p>New here? <a href="/join">Join</a></p><footer><a href="/help">Help</a></footer>`);
    const { text, password } = extracted(page);
    assert.deepEqual({ text, password }, { text: "", password: true });
  });

  test("keeps the text of an article the form stands beside", () => {
    const { text, password } = extracted(article("<p>The wall held.</p>").replace("<footer>", `${form}<footer>`));
    assert.equal(password, true);
    assert.match(text, /The wall held\./);
    assert.doesNotMatch(text, /Log in/);
  });

  test("keeps the text of an article that shares its form with the password field", () => {
    const inOneForm = (page) =>
      page.replace("<body>", `<body>${form.replace("</form>", "")}`).replace("</body>", "</form></body>");
    const verses = Array.from({ length: 30 }, (_, at) => `<p>Verse ${at}: the tide came in.</p>`).join("");
    for (const [page, words] of [
      [article("<p>The wall held.</p>"), /The harbour wall was rebuilt.*The wall held\./s],
      [html(`<main><h1>Tides</h1>${verses}</main>`), /Verse 0: .*Verse 29: /s],
    ]) {
      const { text, password } = extracted(inOneForm(page));
      assert.equal(password, true);
      assert.match(text, words);
    }
  });

  const terms = `<p>By going on you agree to our terms of use and our notice on privacy, and to the cookies we keep
      on your machine to remember who you are and what you chose, as <a href="/c">our page on cookies</a> tells.</p>`;

  test("has no text when the form is a login alone with a short notice on terms or cookies", () => {
    const { text, password } = extracted(html(form.replace("</form>", `${terms}</form>`)));
    assert.deepEqual({ text, password }, { text: "", password: true });
  });

  test("keeps a notice of 500 letters and digits or more in its form as the text", () => {
    const { text, password } = extracted(html(form.replace("</form>", `${terms.repeat(5)}</form>`)));
    assert.equal(password, true);
    assert.equal(text.split("By going on you agree to our terms of use").length, 6);
  });

  test("keeps a text of short paragraphs alone, but no heap of short links", () => {
    const verses = Array.from({ length: 30 }, (_, at) => `<p>Verse ${at}: the tide came in.</p>`).join("");
    const poem = extracted(html(`<header>${form}</header><main><article><h1>Tides</h1>${verses}</article></main>`));
    assert.equal(poem.password, true);
    assert.match(poem.text, /Verse 0: .*Verse 29: /s);

    const links = Array.from({ length: 60 }, (_, at) => `<li><a href="/${at}">A page of help</a></li>`).join("");
    assert.equal(extracted(html(`${form}<ul>${links}</ul>`)).text, "");
  });
});

describe("what a page says of itself", () => {
  const data = (value) => `<script type="application/ld+json">${JSON.stringify(value)}</script>`;

  test("says the text is for subscribers, however its data is nested", () => {
    for (const head of [
      data({ "@type": "NewsArticle", isAccessibleForFree: false }),
      data({ "@graph": [{ "@type": "WebSite" }, { hasPart: [{ isAccessibleForFree: "False" }] }] }),
      `<script type="application/ld+json">{ not data</script>${data([{ isAccessibleForFree: "false" }])}`,
      `<meta itemprop="isAccessibleForFree" content="False">`,
    ]) {
      assert.equal(extracted(article("", head)).subscribers, true, head);
    }
  });

  test("says nothing of subscribers when the text is free", () => {
    for (const head of ["", data({ isAccessibleForFree: true }), data({ isAccessibleForFree: "True" }), data(null)]) {
      assert.equal(extracted(article("", head)).subscribers, false, head);
    }
  });

  test("gives its abstract by the first tag that holds one, and no mere description", () => {
    const tags = [
      '<meta name="description" content="Read it here.">',
      '<meta name="dc.description" content="By the Dublin Core.">',
      '<meta name="DCTERMS.abstract" content="By its terms.">',
      '<meta name="citation_abstract" content="By the citation.">',
    ];
    const abstracts = tags.map((_, at) => extracted(article("", tags.slice(0, at + 1).join(""))).abstract);
    assert.deepEqual(abstracts, [null, "By the Dublin Core.", "By its terms.", "By the citation."]);
  });

  test("gives the whole address of its PDF, and none it cannot read", () => {
    const pdf = (named) => extracted(article("", `<meta name="citation_pdf_url" content="${named}">`)).pdf;
    assert.equal(pdf("/walls.pdf"), "https://news.example/walls.pdf");
    assert.equal(pdf("https://files.example/a(1).pdf"), "https://files.example/a(1).pdf");
    assert.equal(pdf("http://["), null);
  });

  test("gives each citation tag with all its values", () => {
    const head = `<meta name="citation_title" content="On walls">
      <meta name="citation_author" content="Example, Ada">
      <meta name="Citation_Author" content="Sample, Bo">
      <meta name="citation_publication_date" content="2026/05/03">
      <meta name="citation_pdf_url" content="/walls.pdf">
      <meta name="description" content="A paper">`;
    const { citation, published } = extracted(article("", head));
    assert.deepEqual(citation, {
      citation_title: ["On walls"],
      citation_author: ["Example, Ada", "Sample, Bo"],
      citation_publication_date: ["2026/05/03"],
      citation_pdf_url: ["/walls.pdf"],
    });
    assert.equal(published, "2026-05-03");
  });
});

describe("the page's bytes", () => {
  const latin = (text) => Buffer.from(text, "latin1");

  test("are read in the character set the server, the page or the bytes name", () => {
    for (const [page, charset] of [
      [Buffer.from(html("<p>Café</p>"))],
      [Buffer.from(html("<p>Café</p>", "<meta charset='iso-8859-1'>")), "utf-8"],
      [latin(html("<p>Café</p>")), "windows-1252"],
      [latin(html("<p>Café</p>", "<meta charset='iso-8859-1'>"))],
      [latin(html("<p>Café</p>", "<meta http-equiv='Content-Type' content='text/html; charset=ISO-8859-1'>"))],
      [latin(html("<p>Café</p>"))],
      [latin(html("<p>Café</p>", "<meta charset='no-such-set'>"))],
      [Buffer.from(`﻿${html("<p>Café</p>")}`, "utf16le"), "iso-8859-1"],
    ]) {
      assert.equal(extracted(page, { charset }).text, "Café", `${charset} ${page}`);
    }
  });
});

describe("a long page", () => {
  test("is read whole", () => {
    const { text } = extracted(html("<p>One line.</p>".repeat(200_000)));
    assert.equal(text.split("\n\n").length, 200_000);
  });

  test("is read whole when it is one listing full of ticks", () => {
    const { text } = extracted(html(`<pre>${"`a ".repeat(200_000)}</pre>`));
    assert.equal(text.length, 3 * 200_000 - 1 + 8);
  });
});

describe("a page's scripts", () => {
  test("never run", () => {
    const cwd = tempDir("scripts");
    const write = "require('node:fs').writeFileSync('ran', '')";
    const reach = `(globalThis.process ?? top.process).getBuiltinModule('node:fs').writeFileSync('ran', '')`;
    const page = article(
      `<script>${write}</script><script>${reach}</script>
       <script type="module">import { writeFileSync } from 'node:fs'; writeFileSync('ran', '')</script>
       <img src="x" onerror="${reach}"><iframe srcdoc="<script>${reach}</script>"></iframe>
       <a href="javascript:${reach}">press</a>`,
      `<script>${reach}</script>`,
    ).replace("<body>", `<body onload="${reach}">`);
    assert.doesNotMatch(extracted(page, { cwd }).text, /writeFileSync/);
    assert.deepEqual(readdirSync(cwd), []);
    assert.equal(existsSync(join(repoRoot, "ran")), false);
  });
});
