// The learning-media toolkit's explainer kind: the brief's questions, the claims gate, states.json's
// shape, the self-check in headless Chromium (each failure it names, the template passing as it
// is, a screenshot per state at both sizes), the export of the draft's bytes, the review page's
// view of the draft, the explainer's worked example and its rerun to an export taken offline, and
// the making-an-explainer skill and the README's words for it.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { describe, test } from "node:test";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { owned, ownedPid } from "./helpers/process.mjs";

const toolkit = join(repoRoot, "toolkits", "learning-media");
const script = join(toolkit, "scripts", "media");
const kindLib = join(toolkit, "lib", "kinds", "explainer");
const template = readFileSync(join(kindLib, "template.html"), "utf8");
const kind = await import(pathToFileURL(join(kindLib, "kind.mjs")).href);
const { claimsProblems, policy, statesProblems } = await import(pathToFileURL(join(kindLib, "selfcheck.mjs")).href);
const { titleOf, viewOf } = await import(pathToFileURL(join(toolkit, "lib", "review", "views.mjs")).href);
const { parsePiece } = await import(pathToFileURL(join(toolkit, "lib", "piece.mjs")).href);
const { noteBody, noteLine, readNotes } = await import(pathToFileURL(join(toolkit, "lib", "review", "notes.mjs")).href);
const { serverRuns } = await import(pathToFileURL(join(toolkit, "lib", "review", "review.mjs")).href);

// A missing engine skips its cases with the reason, and fails them in CI, where every engine runs.
function lacking(t, reason) {
  if (process.env.CI === "true") assert.fail(`in CI every engine runs, but ${reason}`);
  t.skip(reason);
}

// Playwright's Chromium, as the self-check finds it: the checkout's pinned playwright-core and its
// installed browser.
let playwright;
const chromiumMissing = (() => {
  try {
    playwright = createRequire(import.meta.url)(join(repoRoot, "servers", "node_modules", "playwright-core"));
  } catch {
    return "playwright-core is not installed in servers/";
  }
  const path = playwright.chromium.executablePath();
  return existsSync(path) ? null : `Playwright's Chromium is not installed (${path})`;
})();
const withChromium = (t) => {
  if (chromiumMissing) lacking(t, chromiumMissing);
  return !chromiumMissing;
};

const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));
function media(home, args) {
  const result = spawnSync(process.execPath, [script, ...args], { encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: home } });
  return { code: result.status, out: result.stdout, err: result.stderr };
}

const sectionOf = (text, heading) => {
  const after = text.split(`\n${heading}\n`)[1];
  assert.ok(after !== undefined, `there is no "${heading}" section`);
  const end = after.search(/^## /m);
  return end < 0 ? after : after.slice(0, end);
};

const header = "| # | Claim | Location | Verdict | Source / evidence |\n|---|---|---|---|---|\n";
const supported = `${header}| 1 | Binary search halves the range each step. | Section 1 | supported | Knuth, TAOCP vol. 3, 6.2.1 |\n`;
const noClaims = "# Claims\n\nNo factual claims: the page only shows the template's placeholders.\n";

// A page as small as the self-check takes: the template's policy, a title, and the body given.
const page = (body, { title = "A small page", head = "" } = {}) =>
  `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${policy}">
${title === null ? "" : `<title>${title}</title>`}
${head}
</head>
<body>
${body}
</body>
</html>
`;

// A piece made, its brief and outline written and approved, and the files given as its draft: round 1.
function approvedPiece(home, files) {
  const dir = join(home, "explainers", "demo");
  const p = { dir, json: join(dir, "piece.json"), draft: join(dir, "draft"), work: join(dir, "work"), round: (n) => join(dir, "rounds", String(n)) };
  assert.equal(media(home, ["new", "explainer", "demo"]).code, 0);
  writeFileSync(join(dir, "brief.md"), "# The explainer's brief\n\nBinary search.\n");
  writeFileSync(join(dir, "outline.md"), "# Binary search\n\n1. A demo of the halvings.\n");
  assert.equal(media(home, ["approve", "explainer/demo"]).code, 0);
  for (const [name, text] of Object.entries(files)) writeFileSync(join(p.draft, name), text);
  return p;
}

const problemsOf = (p) =>
  sectionOf(readFileSync(join(p.round(1), "check.md"), "utf8"), "## Problems")
    .split("\n")
    .filter((line) => line.startsWith("- "));
const shotsOf = (p) =>
  sectionOf(readFileSync(join(p.round(1), "check.md"), "utf8"), "## Screenshots to look at")
    .split("\n")
    .filter((line) => line.startsWith("- "))
    .map((line) => line.match(/^- (.+): (\/.+\.png)$/));

describe("the explainer's brief and claims", () => {
  test("media new writes the brief's questions: topic, sources, audience and depth, length, tone and the demos wanted", () => {
    const home = tempDir("media-home");
    const made = media(home, ["new", "explainer", "binary-search", "--title", "Binary search"]);
    assert.equal(made.code, 0, made.err);
    const brief = readFileSync(join(home, "explainers", "binary-search", "brief.md"), "utf8");
    assert.equal(brief, kind.briefTemplate);
    const headings = brief.split("\n").filter((line) => line.startsWith("## "));
    assert.deepEqual(headings, ["## Topic", "## Sources to take the facts from", "## Audience and depth", "## Length", "## Tone", "## The demos wanted"]);
    assert.deepEqual(readdirSync(join(home, "explainers", "binary-search", "draft")), [], "media new copies no draft; the skill copies the template");
  });

  test("the claims gate passes a table of supported claims, or the line that there are none", () => {
    assert.deepEqual(claimsProblems(supported), []);
    assert.deepEqual(claimsProblems(`# Claims\n\nWhat the page claims.\n\n${supported}\nChecked against the source on 2026-12-16.\n`), []);
    assert.deepEqual(claimsProblems(noClaims), []);
    assert.deepEqual(claimsProblems(`${header}| 1 | A \\| B splits the range. | Demo | \`supported\` | The demo's own code |\n`), [], "an escaped pipe in a cell and a verdict in code are taken");
  });

  test("the claims gate fails on no table, an empty table, any verdict but supported, a bare source and a short row", () => {
    const none = 'draft/claims.md holds no claims table ("| # | Claim | Location | Verdict | Source / evidence |") and no line "No factual claims: <why>"';
    assert.deepEqual(claimsProblems(""), [none]);
    assert.deepEqual(claimsProblems("No factual claims:\n"), [none], "the line needs its reason");
    assert.deepEqual(claimsProblems("| # | Claim | Verdict |\n|---|---|---|\n| 1 | x | supported |\n"), [none], "another table is no claims table");
    assert.deepEqual(claimsProblems(header), [`draft/claims.md's claims table has no rows; a piece with no factual claim holds the line "No factual claims: <why>" instead`]);
    assert.deepEqual(claimsProblems(`${header}\nNo factual claims: none\n`), [`draft/claims.md's claims table has no rows; a piece with no factual claim holds the line "No factual claims: <why>" instead`]);
    for (const verdict of ["needs-source", "unsupported", "contradicted"]) {
      assert.deepEqual(claimsProblems(`${supported}| 2 | Sorting is free. | Section 2 | ${verdict} | none |\n`), [
        `claim 2 ("Sorting is free.") is ${verdict}; every claim must be supported, or the page changed to make no such claim`,
      ]);
    }
    assert.deepEqual(claimsProblems(`${header}| 7 | Sorting is free. | Section 2 | true | none |\n`), ['claim 7 ("Sorting is free."): the verdict "true" is none of supported, needs-source, unsupported, contradicted']);
    assert.deepEqual(claimsProblems(`${header}| 1 | Sorting is free. | Section 2 | supported |  |\n`), ['claim 1 ("Sorting is free.") is supported with no source or evidence']);
    assert.deepEqual(claimsProblems(`${header}| 1 | Sorting is free. | supported |\n`), ["draft/claims.md: row 1 of the claims table has 3 cells, not 5"]);
    const long = "A claim far longer than the sixty characters the problem quotes of it, cut short.";
    assert.deepEqual(claimsProblems(`${header}| 1 | ${long} | x | unsupported | y |\n`), [`claim 1 ("${long.slice(0, 57)}...") is unsupported; every claim must be supported, or the page changed to make no such claim`]);
  });

  test("the claims gate reads every line starting with | after the header as a row, past a blank line or prose", () => {
    const two = `${supported}| 2 | Each step halves the range. | Section 2 | supported | The demo's own code |\n`;
    assert.deepEqual(claimsProblems(`${two}\n| 3 | x | y | unsupported | z |\n`), ['claim 3 ("x") is unsupported; every claim must be supported, or the page changed to make no such claim']);
    assert.deepEqual(claimsProblems(`${two}\nMore claims, found later:\n\n  | 4 | x | y | contradicted | z |\n`), ['claim 4 ("x") is contradicted; every claim must be supported, or the page changed to make no such claim']);
    assert.deepEqual(claimsProblems(`${two}\n| Note | x |\n`), ["draft/claims.md: row 3 of the claims table has 2 cells, not 5"], "a later line starting with | that is no row is a problem");
  });

  test("states.json is a list of named states, each a list of click, fill and press actions", () => {
    assert.deepEqual(statesProblems("[]"), []);
    assert.deepEqual(statesProblems(JSON.stringify([{ name: "found", actions: [{ click: "#go" }, { fill: ["#target", "42"] }, { press: "Enter" }] }])), []);
    assert.match(statesProblems("[")[0], /^draft\/states\.json is not JSON: /);
    assert.deepEqual(statesProblems("{}"), ["draft/states.json is not a list of states"]);
    assert.deepEqual(statesProblems(JSON.stringify([7, { name: "", actions: [] }, { name: "a", actions: [{ click: "#x" }], wait: 1 }, { name: "a", actions: [{ click: "" }, { fill: ["#x"] }, { hover: "#x" }, { click: "#x", press: "a" }] }])), [
      "draft/states.json: state 1 is not an object",
      "draft/states.json: state 2 has no name",
      "draft/states.json: state 2 has no actions",
      "draft/states.json: state 3 holds wait, which a state does not take",
      'draft/states.json: state 4\'s name "a" is taken by an earlier state',
      ...[1, 2, 3, 4].map((j) => `draft/states.json: state 4, action ${j}, is none of {"click": "<selector>"}, {"fill": ["<selector>", "<value>"]} and {"press": "<key>"}`),
    ]);
  });

  test("media check runs the claims gate and states.json's shape before any browser, naming each problem in check.md", () => {
    const home = tempDir("media-home");
    const p = approvedPiece(home, { "explainer.html": page("<p>Hi.</p>") });
    const missing = media(home, ["check", "explainer/demo"]);
    assert.equal(missing.code, 1, missing.err);
    assert.deepEqual(problemsOf(p), ['- draft/claims.md is missing; it holds the claims table, or the line "No factual claims: <why>"']);
    assert.deepEqual(shotsOf(p), []);

    writeFileSync(join(p.draft, "claims.md"), `${supported}| 2 | Sorting is free. | Section 2 | needs-source | none |\n`);
    assert.equal(media(home, ["check", "explainer/demo"]).code, 1);
    assert.deepEqual(problemsOf(p), ['- claim 2 ("Sorting is free.") is needs-source; every claim must be supported, or the page changed to make no such claim']);

    writeFileSync(join(p.draft, "claims.md"), noClaims);
    writeFileSync(join(p.draft, "states.json"), '{"name": "x"}');
    assert.equal(media(home, ["check", "explainer/demo"]).code, 1);
    assert.deepEqual(problemsOf(p), ["- draft/states.json is not a list of states"]);
    assert.equal(JSON.parse(readFileSync(join(p.round(1), "check.json"), "utf8")).passed, false);
    assert.ok(!existsSync(p.work), "a check refused before the browser made work/");

    const none = approvedPiece(tempDir("media-home"), { "claims.md": noClaims, "states.json": "[]" });
    assert.equal(media(join(none.dir, "..", ".."), ["check", "explainer/demo"]).code, 1);
    assert.deepEqual(problemsOf(none), ["- draft/explainer.html is missing; the explainer's draft is that one file, with draft/claims.md beside it"]);
  });

  test("the export is the draft's bytes, under export/<slug>.html", async () => {
    const home = tempDir("media-home");
    const p = approvedPiece(home, { "explainer.html": page("<p>Café ≤ n</p>") });
    const piece = await parsePiece(home, "explainer/demo");
    const { file, data } = await kind.exportPiece(piece);
    assert.equal(file, "export/demo.html");
    assert.deepEqual(data, readFileSync(join(p.draft, "explainer.html")));
  });

  test("the review page shows the draft as it is, titled by its <title>, else by its slug", async () => {
    const home = tempDir("media-home");
    const p = approvedPiece(home, { "explainer.html": page("<p>Hi.</p>", { title: " Binary  search &amp; its &lt;steps&gt; &#8804; &#x2264; " }) });
    const piece = await parsePiece(home, "explainer/demo");
    const view = viewOf(piece);
    assert.equal(view.file, "explainer.html");
    assert.deepEqual(view.build(), { title: "Binary search & its <steps> ≤ ≤", html: readFileSync(join(p.draft, "explainer.html"), "utf8") });
    writeFileSync(join(p.draft, "explainer.html"), page("<p>Changed.</p>", { title: null }));
    assert.deepEqual(view.build(), { title: "demo", html: readFileSync(join(p.draft, "explainer.html"), "utf8") });
    assert.equal(titleOf("<TITLE lang=en>A\n b</TITLE>"), "A b");
  });
});

describe("the explainer's self-check in Chromium", () => {
  // Each page fails the check with exactly these problems, the run going on past each.
  const failing = [
    {
      what: "a console error",
      html: page('<p>Hi.</p><script>console.error("the demo says no")</script>'),
      problems: ["- 1280x800: console error: the demo says no", "- 390x844: console error: the demo says no"],
    },
    {
      what: "a page error",
      html: page('<p>Hi.</p><script>throw new Error("the demo broke")</script>'),
      problems: ["- 1280x800: console error: the demo broke", "- 390x844: console error: the demo broke"],
    },
    {
      what: "a request, here a navigation away, which the policy does not stop",
      html: page('<p>Hi.</p><script>location.href = "https://example.invalid/leak"</script>'),
      problems: [
        "- 1280x800: the page navigated away from itself, so the rest of it was not checked",
        "- 1280x800: the page made a request to https://example.invalid/leak",
        "- 390x844: the page navigated away from itself, so the rest of it was not checked",
        "- 390x844: the page made a request to https://example.invalid/leak",
      ],
    },
    {
      what: "a load the policy refuses, as a request and as the console's error",
      html: page('<p>Hi.</p><img alt="" src="https://example.invalid/pixel.png">'),
      match: [
        /^- 1280x800: the page made a request to https:\/\/example\.invalid\/pixel\.png$/,
        /^- 1280x800: console error: .*example\.invalid\/pixel\.png.*Content Security Policy/,
        /^- 390x844: the page made a request to https:\/\/example\.invalid\/pixel\.png$/,
        /^- 390x844: console error: .*example\.invalid\/pixel\.png.*Content Security Policy/,
      ],
    },
    {
      what: "a WebSocket a script before the policy's <meta> opens, which no route of a request sees",
      html: page("<p>Hi.</p>").replace('<meta charset="utf-8">', '<meta charset="utf-8">\n<script>new WebSocket("wss://example.invalid/leak")</script>'),
      problems: ["- 1280x800: the page made a request to wss://example.invalid/leak", "- 390x844: the page made a request to wss://example.invalid/leak"],
    },
    {
      what: "a sideways scroll at 390 px",
      html: page('<div style="width: 600px">A wide figure.</div>'),
      problems: ["- 390x844: the page scrolls sideways at 390 px (600 px wide)"],
      fuzzy: true,
    },
    {
      what: "a missing <title>",
      html: page("<p>Hi.</p>", { title: null }),
      problems: ["- the page has no <title>, or an empty one"],
    },
    {
      what: "an empty <title>",
      html: page("<p>Hi.</p>", { title: "  " }),
      problems: ["- the page has no <title>, or an empty one"],
    },
    {
      what: "a link to an #anchor no element holds",
      html: page('<nav><a href="#intro">Intro</a> <a href="#steps">The steps</a> <a href="#">Top</a> <a href="#caf%C3%A9">Café</a></nav><h2 id="intro">Intro</h2><h2 id="café">Café</h2>'),
      problems: ['- the link "The steps" goes to #steps, which no element on the page holds'],
    },
    {
      what: "a missing Content-Security-Policy",
      html: page("<p>Hi.</p>").replace(/<meta http-equiv[^>]*>\n/, ""),
      problems: [`- the page's Content-Security-Policy is missing; the template's is "${policy}"`],
    },
  ];
  for (const { what, html, problems, match } of failing) {
    test(`fails on ${what}`, (t) => {
      if (!withChromium(t)) return;
      const home = tempDir("media-home");
      const p = approvedPiece(home, { "explainer.html": html, "claims.md": noClaims });
      const result = media(home, ["check", "explainer/demo"]);
      assert.equal(result.code, 1, result.out + result.err);
      const found = problemsOf(p);
      if (problems) {
        // A wide page's width depends on the scrollbar, so only its words are pinned.
        const words = (line) => line.replace(/\(\d+ px wide\)/, "(N px wide)");
        assert.deepEqual(found.map(words), problems.map(words));
      } else {
        assert.equal(found.length, match.length, found.join("\n"));
        for (const pattern of match) assert.ok(found.some((line) => pattern.test(line)), `no problem matches ${pattern}:\n${found.join("\n")}`);
      }
      for (const problem of found) assert.ok(result.out.includes(problem), `media check does not print ${problem}`);
      assert.equal(JSON.parse(readFileSync(join(p.round(1), "check.json"), "utf8")).passed, false);
    });
  }

  test("passes the template as it is, light and dark at both sizes, and leaves only work/check/", (t) => {
    if (!withChromium(t)) return;
    const home = tempDir("media-home");
    const p = approvedPiece(home, { "explainer.html": template, "claims.md": noClaims });
    const result = media(home, ["check", "explainer/demo"]);
    assert.equal(result.code, 0, result.out + result.err);
    assert.deepEqual(problemsOf(p), []);
    const shots = shotsOf(p);
    assert.ok(shots.every(Boolean), "a screenshot line is not \"- <label>: <path>\"");
    assert.deepEqual(shots.map((shot) => shot[1]), ["1280x800 page", "1280x800 page in dark", "390x844 page", "390x844 page in dark"]);
    for (const [, , path] of shots) {
      assert.ok(path.startsWith(join(p.work, "check") + "/"), `${path} is not under work/check/`);
      assert.deepEqual(readFileSync(path).subarray(0, 8), Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), `${path} is not a PNG`);
    }
    assert.deepEqual(readdirSync(p.work), ["check"], "the check left a temporary directory in work/");
  });

  test("takes a screenshot of each state at both sizes, each from a fresh load, and names a state's failed action and its sideways scroll", (t) => {
    if (!withChromium(t)) return;
    const home = tempDir("media-home");
    const html = page(`<p id="out">none</p>
<label>Target <input id="target"></label>
<button id="go" type="button">Go</button>
<button id="wide" type="button">Widen</button>
<script>
document.getElementById("go").addEventListener("click", () => {
  const out = document.getElementById("out");
  out.textContent = out.textContent === "none" ? "found " + document.getElementById("target").value : "clicked twice";
});
document.getElementById("target").addEventListener("keydown", (event) => {
  if (event.key === "Enter") document.getElementById("out").textContent = "entered " + event.target.value;
});
document.getElementById("wide").addEventListener("click", () => { document.getElementById("out").style.width = "700px"; });
</script>`);
    const states = [
      { name: "found", actions: [{ fill: ["#target", "42"] }, { click: "#go" }] },
      { name: "entered", actions: [{ fill: ["#target", "7"] }, { press: "Enter" }] },
      { name: "missing", actions: [{ click: "#nothing" }] },
      { name: "wide", actions: [{ click: "#wide" }] },
    ];
    const p = approvedPiece(home, { "explainer.html": html, "claims.md": noClaims, "states.json": JSON.stringify(states) });
    const result = media(home, ["check", "explainer/demo"]);
    assert.equal(result.code, 1, result.out + result.err);
    const found = problemsOf(p);
    assert.equal(found.length, 3, found.join("\n"));
    for (const viewport of ["1280x800", "390x844"]) {
      assert.ok(found.some((line) => line.startsWith(`- ${viewport}: state "missing": {"click":"#nothing"} failed: `)), `${viewport}'s failed action is not named:\n${found.join("\n")}`);
    }
    assert.match(found.find((line) => line.includes('"wide"')), /^- 390x844: state "wide" scrolls sideways at 390 px \(\d+ px wide\)$/);
    const shots = shotsOf(p);
    const labels = [];
    for (const viewport of ["1280x800", "390x844"]) labels.push(`${viewport} page`, `${viewport} page in dark`, `${viewport} state "found"`, `${viewport} state "entered"`, `${viewport} state "wide"`);
    assert.deepEqual(shots.map((shot) => shot[1]), labels);
    assert.ok(shots.every(([, label, path]) => !label.includes("state") || /\/state-\d\.png$/.test(path)), "a state's screenshot is not state-<n>.png");
  });

  test("shows each state as its actions leave the page, a fresh load before each", async (t) => {
    if (!withChromium(t)) return;
    const home = tempDir("media-home");
    // Each state's result is drawn big, so its screenshot differs from the page's only by it.
    const html = page(`<p id="out" style="font-size: 40px">none</p><input id="target"><button id="go" type="button">Go</button>
<script>
document.getElementById("go").addEventListener("click", () => {
  const out = document.getElementById("out");
  out.textContent = out.textContent === "none" ? "found " + document.getElementById("target").value : "clicked twice";
});
</script>`);
    const states = [
      { name: "one", actions: [{ fill: ["#target", "42"] }, { click: "#go" }] },
      { name: "two", actions: [{ fill: ["#target", "42"] }, { click: "#go" }] },
    ];
    const p = approvedPiece(home, { "explainer.html": html, "claims.md": noClaims, "states.json": JSON.stringify(states) });
    assert.equal(media(home, ["check", "explainer/demo"]).code, 0);
    const byLabel = Object.fromEntries(shotsOf(p).map(([, label, path]) => [label, readFileSync(path)]));
    assert.ok(byLabel['1280x800 state "one"'].equals(byLabel['1280x800 state "two"']), "the second state did not start from a fresh load");
    assert.ok(!byLabel['1280x800 state "one"'].equals(byLabel["1280x800 page"]), "the state's screenshot does not show its actions");
  });

  test("takes a state's screenshot from the top of the page, so a sticky element sits where the page's own shot has it", (t) => {
    if (!withChromium(t)) return;
    const home = tempDir("media-home");
    // The click scrolls the far button into view and changes nothing else, so a shot taken from
    // the top is the page's own; one taken where the click left it draws the sticky bar lower.
    const html = page(`<div style="position: sticky; top: 0; height: 40px; background: #c00"></div>
<div style="height: 2400px"></div>
<button id="far" type="button">Far</button>`);
    const states = [{ name: "far", actions: [{ click: "#far" }] }];
    const p = approvedPiece(home, { "explainer.html": html, "claims.md": noClaims, "states.json": JSON.stringify(states) });
    assert.equal(media(home, ["check", "explainer/demo"]).code, 0);
    const byLabel = Object.fromEntries(shotsOf(p).map(([, label, path]) => [label, readFileSync(path)]));
    for (const viewport of ["1280x800", "390x844"]) {
      assert.ok(byLabel[`${viewport} state "far"`].equals(byLabel[`${viewport} page`]), `${viewport}: the state's screenshot was taken scrolled down`);
    }
  });
});

// The explainer's worked example: its files, media example copying it into a media home, and
// examples/rerun walking it through both rounds to the export, which is then taken offline.
describe("the explainer's worked example", () => {
  const example = join(toolkit, "examples", "explainer");
  const rerun = join(toolkit, "examples", "rerun");
  const exampleJson = (name) => JSON.parse(readFileSync(join(example, name), "utf8"));
  const exampleText = (name) => readFileSync(join(example, name), "utf8");
  const filesUnder = (dir, at = "") =>
    readdirSync(join(dir, at), { withFileTypes: true }).flatMap((entry) => (entry.isDirectory() ? filesUnder(dir, join(at, entry.name)) : [join(at, entry.name)])).sort();

  test("holds the binary search explainer with its demo and a MathML formula through two rounds, with round 1's notes each answered", () => {
    assert.deepEqual(filesUnder(example), [
      "brief.md",
      "look-1.md",
      "look-2.md",
      "notes-1.json",
      "outline.md",
      "revision-1.md",
      "round-1/claims.md",
      "round-1/explainer.html",
      "round-1/states.json",
      "round-2/claims.md",
      "round-2/explainer.html",
      "round-2/states.json",
    ]);
    for (const round of ["round-1", "round-2"]) {
      const html = exampleText(`${round}/explainer.html`);
      assert.match(titleOf(html), /binary search/i, round);
      assert.ok(html.includes(`content="${policy}"`), `${round} lacks the template's policy`);
      assert.match(html, /<math display="block">[\s\S]*log[\s\S]*<\/math>/, `${round} has no MathML formula with log`);
      assert.ok(html.includes("analyticalmonk/explain-this"), `${round} lacks the template's notice`);
      assert.ok(!/<(link|iframe|object|embed)\b|\bsrc="(?!data:)|https?:\/\/(?!www\.w3\.org\/)/.test(html), `${round} links outside the file`);
      assert.deepEqual(claimsProblems(exampleText(`${round}/claims.md`)), [], `${round}'s claims fail the gate`);
      assert.deepEqual(statesProblems(exampleText(`${round}/states.json`)), [], `${round}'s states are not states`);
      assert.ok(exampleJson(`${round}/states.json`).length >= 2, `${round} has fewer than two states`);
    }
    assert.notEqual(exampleText("round-1/explainer.html"), exampleText("round-2/explainer.html"));
    assert.match(exampleText("brief.md"), /worked example/i);
    assert.match(exampleText("brief.md"), /binary search/i);
    const outline = exampleText("outline.md");
    assert.ok(outline.split("\n").filter((line) => /^\d+\. /.test(line)).length >= 1, "the outline has no numbered list of figures and demos");
    const notes = exampleJson("notes-1.json");
    assert.ok(Array.isArray(notes) && notes.length >= 3, "notes-1.json holds at least three notes");
    for (const note of notes) assert.equal(noteBody(note).problem, undefined, JSON.stringify(note));
    const kinds = notes.map((note) => note.anchor?.kind ?? null);
    assert.ok(kinds.includes("element") && kinds.includes("text"), `the notes' anchors are ${kinds}`);
    const answered = exampleText("revision-1.md").split("\n").map((line) => line.match(/^- (n1-\d+): \S/)?.[1]).filter(Boolean);
    assert.deepEqual(answered, notes.map((_, i) => `n1-${i + 1}`), "revision-1.md answers each note in order");
    for (const look of ["look-1.md", "look-2.md"]) assert.ok(exampleText(look).trim().length > 0, `${look} is empty`);
  });

  test("is copied by media example into a media home at its first round's draft, titled by its page", () => {
    const home = join(tempDir("media-example"), "home");
    const made = media("/unused", ["example", "explainer", home]);
    const dir = join(home, "explainers", "example");
    assert.deepEqual([made.code, made.err], [0, ""]);
    assert.equal(made.out, `media: made explainer/example in ${dir} from the explainer's worked example, its round 1 draft in draft/; next: with LEARNING_MEDIA_HOME=${home}, Daniel approves the outline (media approve explainer/example)\n`);
    assert.deepEqual(readdirSync(join(dir, "draft")).sort(), ["claims.md", "explainer.html", "states.json"]);
    for (const name of ["claims.md", "explainer.html", "states.json"]) assert.equal(readFileSync(join(dir, "draft", name), "utf8"), exampleText(`round-1/${name}`));
    const data = JSON.parse(readFileSync(join(dir, "piece.json"), "utf8"));
    assert.equal(data.title, titleOf(exampleText("round-1/explainer.html")));
    assert.equal(data.kind, "explainer");
  });

  test("is walked by examples/rerun from media example to the export, round 1's notes posted through the review server, and the export is played offline", async (t) => {
    if (!withChromium(t)) return;
    const home = join(tempDir("media-rerun"), "home");
    const dir = join(home, "explainers", "example");
    const child = owned(t, spawn(rerun, ["explainer", home], { env: gitEnv, stdio: ["ignore", "pipe", "pipe"] }));
    const output = { out: "", err: "" };
    child.stdout.on("data", (chunk) => {
      output.out += chunk;
    });
    child.stderr.on("data", (chunk) => {
      output.err += chunk;
    });
    // The review server outlives the media review that starts it; end it with the test whatever happens.
    const review = join(dir, "work", "review.json");
    const watch = setInterval(() => {
      if (existsSync(review)) {
        clearInterval(watch);
        ownedPid(t, JSON.parse(readFileSync(review, "utf8")).pid);
      }
    }, 50);
    const code = await new Promise((resolve) => child.on("close", resolve));
    clearInterval(watch);
    assert.equal(code, 0, output.out + output.err);
    assert.equal(output.err, "");

    const notes = exampleJson("notes-1.json");
    const lines = output.out.trimEnd().split("\n");
    assert.deepEqual(lines.filter((line) => line.startsWith("== ")), [
      `== media example explainer ${home}`,
      "== media approve explainer/example",
      "== media check explainer/example",
      "== the agent's look, from look-1.md, into rounds/1/check.md",
      "== media review explainer/example --no-open",
      `== round 1's ${notes.length} notes, from notes-1.json, posted to the review page and sent`,
      "== media notes explainer/example",
      "== round-2/ into draft/, and revision-1.md into rounds/1/revision.md",
      "== media check explainer/example",
      "== the agent's look, from look-2.md, into rounds/2/check.md",
      "== media export explainer/example",
    ]);
    const file = join(dir, "export", "example.html");
    assert.equal(lines.at(-1), file, "the rerun does not end with the export's path");
    for (const n of [1, 2]) {
      assert.ok(lines.includes(`media: the check of explainer/example, round ${n}, passed; look at each screenshot rounds/${n}/check.md lists and write your look there`));
      const check = readFileSync(join(dir, "rounds", String(n), "check.md"), "utf8");
      assert.equal(sectionOf(check, "## The agent's look").trim(), exampleText(`look-${n}.md`).trim());
      const states = exampleJson(`round-${n}/states.json`);
      const labels = sectionOf(check, "## Screenshots to look at").split("\n").filter((line) => line.startsWith("- ")).map((line) => line.match(/^- (.+): \//)[1]);
      assert.equal(labels.length, 2 * (2 + states.length), `round ${n}'s screenshots are not the page, its dark look and each state at both sizes`);
    }
    const sent = readNotes({ dir }, 1);
    assert.deepEqual(sent.map((note) => [note.id, note.anchor, note.text, note.sent]), notes.map((note, i) => [`n1-${i + 1}`, note.anchor, note.text, true]));
    for (const note of sent) assert.ok(lines.includes(noteLine(note)), `media notes did not print ${noteLine(note)}`);
    assert.equal(readFileSync(file, "utf8"), exampleText("round-2/explainer.html"));
    assert.equal(readFileSync(join(dir, "rounds", "1", "revision.md"), "utf8"), exampleText("revision-1.md"));
    assert.equal(JSON.parse(readFileSync(join(dir, "piece.json"), "utf8")).exported.round, 2);
    assert.ok(!serverRuns(JSON.parse(readFileSync(review, "utf8"))), "the export left the review server running");

    // The export as Daniel takes it months later: opened offline, the demo played to the end, every
    // in-page link followed, in light and in dark.
    const browser = await playwright.chromium.launch({ headless: true });
    t.after(() => browser.close());
    for (const colorScheme of ["light", "dark"]) {
      const context = await browser.newContext({ viewport: { width: 390, height: 844 }, offline: true, colorScheme });
      const url = pathToFileURL(file).href;
      const seen = { requests: [], errors: [] };
      await context.route(/^(https?|wss?|ftp):/, (route) => route.abort());
      const tab = await context.newPage();
      tab.setDefaultTimeout(5000);
      tab.on("request", (request) => {
        if (request.url() !== url) seen.requests.push(request.url());
      });
      tab.on("console", (message) => {
        if (message.type() === "error") seen.errors.push(message.text());
      });
      tab.on("pageerror", (error) => seen.errors.push(error.message));
      await tab.goto(url);
      assert.match(await tab.title(), /binary search/i);
      assert.equal(await tab.locator("math").count() >= 1, true, "the export has no MathML");
      // The demo: pick a target, step until it is found, in at most floor(log2 n) + 1 steps.
      const demo = tab.locator("#demo");
      const size = Number(await demo.getAttribute("data-size"));
      assert.ok(size >= 8, `the demo searches ${size} items`);
      await demo.locator("#demo-target").fill(String(await demo.getAttribute("data-last")));
      await demo.getByRole("button", { name: "Step", exact: true }).click();
      let steps = 1;
      while (!/found/i.test(await demo.locator("#demo-status").textContent())) {
        assert.ok(steps <= Math.floor(Math.log2(size)) + 1, `the demo took more than floor(log2 ${size}) + 1 steps`);
        await demo.getByRole("button", { name: "Step", exact: true }).click();
        steps += 1;
      }
      assert.ok(steps <= Math.floor(Math.log2(size)) + 1, `the demo took ${steps} steps`);
      const [scroll, client] = await tab.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
      assert.ok(scroll <= client, `the export scrolls sideways at 390 px (${scroll} px wide)`);
      assert.deepEqual(seen, { requests: [], errors: [] }, colorScheme);
      await context.close();
    }
  });
});

// The skill that walks an explainer's rounds, and the README's and NOTICE.md's words for it.
describe("the making-an-explainer skill, the README and NOTICE.md", () => {
  const skill = readFileSync(join(toolkit, "skills", "making-an-explainer", "SKILL.md"), "utf8");
  const readme = readFileSync(join(toolkit, "README.md"), "utf8");
  const notice = readFileSync(join(toolkit, "NOTICE.md"), "utf8");

  test("names when to use it, reads docs/rounds.md first, and holds the explainer's part", () => {
    const front = skill.match(/^---\nname: (.+)\ndescription: (.+)\n---\n/);
    assert.ok(front, "SKILL.md's front matter is not a name and a description");
    assert.equal(front[1], "making-an-explainer");
    assert.match(front[2], /Use when Daniel asks for an explainer or an interactive page/);
    const body = skill.slice(front[0].length);
    const firstStep = body.split("\n").find((line) => /^(1\.|- )/.test(line));
    assert.match(firstStep, /\$\{CLAUDE_PLUGIN_ROOT\}\/docs\/rounds\.md/, "the skill's first step is not reading docs/rounds.md");
    const firstStepWhole = body.slice(body.indexOf(firstStep)).split(/\n(?=2\. )/)[0];
    assert.ok(firstStepWhole.includes("`${CLAUDE_PLUGIN_ROOT}/scripts/media`"), "the skill's first step does not name the media command's path, which Claude Code fills in only in a skill's text");
    for (const heading of ["## The brief", "## The outline", "## The draft", "## The self-check's screenshots", "## The export"]) {
      assert.ok(body.includes(`\n${heading}\n`), `the skill has no "${heading}" section`);
    }
    for (const word of [
      "${CLAUDE_PLUGIN_ROOT}/lib/kinds/explainer/template.html",
      "draft/explainer.html",
      "draft/claims.md",
      "draft/states.json",
      "| # | Claim | Location | Verdict | Source / evidence |",
      "No factual claims: <why>",
      "needs-source",
      "contradicted",
      "media check",
      "1280x800",
      "390x844",
      "media export",
      "on Daniel's word",
      "${CLAUDE_PLUGIN_ROOT}/examples/explainer",
    ]) {
      assert.ok(body.includes(word), `the skill does not say ${word}`);
    }
    for (const word of ["quiz.json", "Manim"]) assert.ok(!body.includes(word), `the skill holds another kind's part: ${word}`);
  });

  test("puts each adapted passage under its notice", () => {
    const notices = [...skill.matchAll(/<!-- Adapted from ([\w-]+\/[\w-]+) \(commit ([0-9a-f]{8})\)[\s\S]*?-->/g)].map((found) => `${found[1]} ${found[2]}`);
    assert.deepEqual([...new Set(notices)].sort(), ["analyticalmonk/explain-this f64dab45", "ds-vibe/html-explainer 9b5bb056"]);
    assert.match(template.split("\n").slice(0, 8).join("\n"), /analyticalmonk\/explain-this \(commit f64dab45\)[\s\S]*MIT/);
    assert.ok(!/https?:\/\/(?!www\.w3\.org\/)/.test(template), "the template links outside the file");
  });

  test("the README tells how to use it for an explainer and how to rerun the explainer's worked example, and NOTICE.md credits explain-this", () => {
    const use = sectionOf(readme, "## Use it");
    assert.match(use, /explainer/);
    assert.match(use, /making-an-explainer/);
    assert.ok(sectionOf(readme, "## Rerun the worked examples").includes("toolkits/learning-media/examples/rerun explainer "), "the README does not give the explainer's rerun");
    assert.ok(sectionOf(readme, "## Tests").includes("learning-media-explainer.test.mjs"), "the README's tests do not list the explainer's");
    const section = sectionOf(notice, "## analyticalmonk/explain-this");
    for (const word of ["https://github.com/analyticalmonk/explain-this", "`f64dab45`", "Copyright (c) 2026 analyticalmonk", "lib/kinds/explainer/template.html", "skills/making-an-explainer/SKILL.md", "MIT"]) {
      assert.ok(section.includes(word), `NOTICE.md's explain-this section does not say ${word}`);
    }
    assert.ok(sectionOf(notice, "## ds-vibe/html-explainer").includes("skills/making-an-explainer/SKILL.md"), "NOTICE.md's html-explainer section does not list the skill");
  });
});
