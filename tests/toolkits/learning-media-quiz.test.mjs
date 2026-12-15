// The learning-media toolkit's quiz kind: each type's validation and marking through the loaded
// type modules, the page media check and media export build, that page taken in headless Chromium
// (every type right and wrong, the keys, "Take again" reshuffling, nothing stored and no request,
// no sideways scroll at 390 px), the self-check's failures, and the steps from a passing check to
// the export, driven through scripts/media on a temporary media home.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { cpSync, existsSync, readdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { after, before, describe, test } from "node:test";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "learning-media");
const script = join(toolkit, "scripts", "media");
const quizLib = join(toolkit, "lib", "kinds", "quiz");
const { loadTypes, typeNames, validateQuiz } = await import(pathToFileURL(join(quizLib, "types.mjs")).href);
const { buildPage } = await import(pathToFileURL(join(quizLib, "build.mjs")).href);
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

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
function media(home, args, { entry = script } = {}) {
  const result = spawnSync(process.execPath, [entry, ...args], { encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: home } });
  return { code: result.status, out: result.stdout, err: result.stderr };
}

// A quiz of the seven types, one question each, its options in order, so a test knows what each
// shows.
const planets = () => ({
  format: 1,
  title: "Planets & <moons>",
  description: "Five minutes on the planets. </script><!-- stays text",
  shuffle: { questions: false, options: false },
  questions: [
    { id: "largest", type: "single", prompt: "Which planet is largest?", options: ["Mercury", "Jupiter", "Mars"], answer: 1, explanation: "Jupiter holds more mass than every other planet together.", source: "NASA, Jupiter facts" },
    { id: "giants", type: "multiple", prompt: "Which are gas giants?", options: ["Jupiter", "Earth", "Saturn", "Mars"], answer: [0, 2], explanation: "Jupiter and Saturn are mostly hydrogen and helium." },
    { id: "venus", type: "truefalse", prompt: "Venus is hotter than Mercury.", answer: true, explanation: "Its thick air traps the heat.", source: "NASA, Venus facts" },
    { id: "red-spot", type: "typed", prompt: "Which planet has the Great Red Spot?", answer: ["Jupiter", "the planet Jupiter"], explanation: "The Great Red Spot is a storm on Jupiter." },
    { id: "jupiter-width", type: "number", prompt: "How wide is Jupiter at its equator?", answer: 142984, tolerance: 1000, unit: "km", explanation: "About eleven Earths side by side.", source: "NASA, Jupiter facts" },
    { id: "from-sun", type: "order", prompt: "Put these planets in order from the Sun, nearest first.", items: ["Mercury", "Venus", "Earth", "Mars"], explanation: "The four rocky planets come first." },
    { id: "moons", type: "match", prompt: "Match each moon to its planet.", pairs: [["Titan", "Saturn"], ["Phobos", "Mars"], ["Io", "Jupiter"]], explanation: "Titan is Saturn's largest moon, Phobos the larger of Mars's two, Io the nearest of Jupiter's large four." },
  ],
});
const shownOf = {
  largest: "Jupiter",
  giants: "Jupiter; Saturn",
  venus: "True",
  "red-spot": "Jupiter",
  "jupiter-width": "142,984 km (± 1,000)",
  "from-sun": "Mercury; Venus; Earth; Mars",
  moons: "Titan → Saturn; Phobos → Mars; Io → Jupiter",
};
const labelOf = {
  single: "Pick one",
  multiple: "Pick all that apply",
  truefalse: "True or false",
  typed: "Type the answer",
  number: "Type a number",
  order: "Put in order",
  match: "Match the pairs",
};
// What each driver's wrong answer leaves marked once checked: [right, wrong]. multiple's drops a
// right option, typed's and number's mark their one field, order's swaps the first two items and
// match's the first two pairs.
const marksOfWrong = { largest: [1, 1], giants: [2, 0], venus: [1, 1], "red-spot": [0, 1], "jupiter-width": [0, 1], "from-sun": [2, 2], moons: [1, 2] };

const piecePaths = (home, slug = "planets") => {
  const dir = join(home, "quizzes", slug);
  return { dir, json: join(dir, "piece.json"), brief: join(dir, "brief.md"), outline: join(dir, "outline.md"), draft: join(dir, "draft", "quiz.json"), work: join(dir, "work"), round: (n) => join(dir, "rounds", String(n)) };
};

// A piece made, its brief and outline written and approved, and the quiz as its draft: round 1.
function approvedPiece(home, quiz, { entry } = {}) {
  const p = piecePaths(home);
  assert.equal(media(home, ["new", "quiz", "planets"], { entry }).code, 0);
  writeFileSync(p.brief, "# The quiz's brief\n\nThe planets of the solar system.\n");
  writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
  assert.equal(media(home, ["approve", "quiz/planets"], { entry }).code, 0);
  writeFileSync(p.draft, `${JSON.stringify(quiz, null, 2)}\n`);
  return p;
}

// A copy of the toolkit at <temp>/agent-team/toolkits/learning-media, sharing the checkout's
// servers/, with a type added: { copy, entry }.
function toolkitWithType(name, source, play) {
  const checkout = join(tempDir("media-checkout"), "agent-team");
  const copy = join(checkout, "toolkits", "learning-media");
  cpSync(toolkit, copy, { recursive: true });
  symlinkSync(join(repoRoot, "servers"), join(checkout, "servers"));
  writeFileSync(join(copy, "lib", "kinds", "quiz", "types", `${name}.js`), source);
  if (play) writeFileSync(join(copy, "lib", "kinds", "quiz", "types", `${name}.play.mjs`), play);
  return { copy, entry: join(copy, "scripts", "media") };
}

const sectionOf = (text, heading) => {
  const after = text.split(`\n${heading}\n`)[1];
  assert.ok(after !== undefined, `there is no "${heading}" section`);
  const end = after.search(/^## /m);
  return end < 0 ? after : after.slice(0, end);
};

describe("the quiz types", () => {
  const types = loadTypes();
  const one = (type) => types.get(type);

  test("are found by listing lib/kinds/quiz/types/, each with its label and its Playwright driver", () => {
    assert.deepEqual(typeNames(), Object.keys(labelOf).sort());
    for (const name of typeNames()) {
      assert.equal(one(name).label, labelOf[name]);
      assert.ok(existsSync(one(name).driver), `${name} has no driver`);
    }
    const files = readdirSync(join(quizLib, "types"));
    for (const name of typeNames()) assert.ok(files.includes(`${name}.play.mjs`), `${name} has no ${name}.play.mjs`);
  });

  test("single takes 2 to 8 non-empty options and one index among them, and marks only that index right", () => {
    const q = (fields) => ({ id: "q", type: "single", ...fields });
    const single = one("single");
    assert.deepEqual(single.validate(q({ options: ["a", "b"], answer: 1 })), []);
    assert.deepEqual(single.validate(q({ options: ["a"], answer: 0 })), ["options must be a list of 2 to 8"]);
    assert.deepEqual(single.validate(q({ options: Array(9).fill("a"), answer: 0 })), ["options must be a list of 2 to 8"]);
    assert.deepEqual(single.validate(q({ options: "ab", answer: 0 })), ["options must be a list of 2 to 8"]);
    assert.deepEqual(single.validate(q({ options: ["a", " "], answer: 0 })), ["each option must be non-empty text"]);
    assert.deepEqual(single.validate(q({ options: ["a", 2], answer: 0 })), ["each option must be non-empty text"]);
    assert.deepEqual(single.validate(q({ options: ["a", "b"], answer: "0" })), ["answer must be an option's index"]);
    assert.deepEqual(single.validate(q({ options: ["a", "b"], answer: 1.5 })), ["answer must be an option's index"]);
    assert.deepEqual(single.validate(q({ options: ["a", "b"], answer: 2 })), ["answer 2 is out of range, options run 0 to 1"]);
    assert.deepEqual(single.validate(q({ options: ["a", "b"], answer: -1 })), ["answer -1 is out of range, options run 0 to 1"]);
    const asked = q({ options: ["Mercury", "Jupiter"], answer: 1 });
    assert.deepEqual(single.check(asked, 1), { correct: true, shown: "Jupiter" });
    assert.deepEqual(single.check(asked, 0), { correct: false, shown: "Jupiter" });
    assert.deepEqual(single.check(asked, null), { correct: false, shown: "Jupiter" });
  });

  test("multiple takes 2 to 8 options and a set of their indexes, and marks only exactly that set right", () => {
    const q = (fields) => ({ id: "q", type: "multiple", ...fields });
    const multiple = one("multiple");
    assert.deepEqual(multiple.validate(q({ options: ["a", "b", "c"], answer: [0, 2] })), []);
    assert.deepEqual(multiple.validate(q({ options: ["a"], answer: [0] })), ["options must be a list of 2 to 8"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", ""], answer: [0] })), ["each option must be non-empty text"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", "b"], answer: [] })), ["answer must be a list of at least one option index"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", "b"], answer: 0 })), ["answer must be a list of at least one option index"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", "b"], answer: [0, "1"] })), ["answer must hold only option indexes"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", "b"], answer: [0, 2] })), ["answer 2 is out of range, options run 0 to 1"]);
    assert.deepEqual(multiple.validate(q({ options: ["a", "b"], answer: [1, 1] })), ["answer 1 is listed twice"]);
    const asked = q({ options: ["Jupiter", "Earth", "Saturn"], answer: [2, 0] });
    assert.deepEqual(multiple.check(asked, [0, 2]), { correct: true, shown: "Jupiter; Saturn" });
    assert.deepEqual(multiple.check(asked, [2, 0]), { correct: true, shown: "Jupiter; Saturn" });
    assert.deepEqual(multiple.check(asked, [0]), { correct: false, shown: "Jupiter; Saturn" });
    assert.deepEqual(multiple.check(asked, [0, 1, 2]), { correct: false, shown: "Jupiter; Saturn" });
    assert.deepEqual(multiple.check(asked, null), { correct: false, shown: "Jupiter; Saturn" });
  });

  test("truefalse takes a boolean answer and shows it as True or False", () => {
    const truefalse = one("truefalse");
    assert.deepEqual(truefalse.validate({ id: "q", type: "truefalse", answer: false }), []);
    for (const answer of ["true", 1, null, undefined]) {
      assert.deepEqual(truefalse.validate({ id: "q", type: "truefalse", answer }), ["answer must be true or false"]);
    }
    assert.deepEqual(truefalse.check({ answer: true }, true), { correct: true, shown: "True" });
    assert.deepEqual(truefalse.check({ answer: true }, false), { correct: false, shown: "True" });
    assert.deepEqual(truefalse.check({ answer: false }, false), { correct: true, shown: "False" });
  });

  test("typed takes a list of accepted answers, and compares after NFC, trimming, one space and, unless case_sensitive, lower case", () => {
    const q = (fields) => ({ id: "q", type: "typed", ...fields });
    const typed = one("typed");
    assert.deepEqual(typed.validate(q({ answer: ["Jupiter"] })), []);
    assert.deepEqual(typed.validate(q({ answer: ["Jupiter"], case_sensitive: true })), []);
    assert.deepEqual(typed.validate(q({ answer: [] })), ["answer must be a list of at least one accepted answer"]);
    assert.deepEqual(typed.validate(q({ answer: "Jupiter" })), ["answer must be a list of at least one accepted answer"]);
    assert.deepEqual(typed.validate(q({ answer: ["Jupiter", "  "] })), ["each accepted answer must be non-empty text"]);
    assert.deepEqual(typed.validate(q({ answer: ["Jupiter", 5] })), ["each accepted answer must be non-empty text"]);
    assert.deepEqual(typed.validate(q({ answer: ["Jupiter"], case_sensitive: "yes" })), ["case_sensitive, when there is one, must be true or false"]);
    const asked = q({ answer: ["Café au lait", "latte"] });
    assert.deepEqual(typed.check(asked, "Café au lait"), { correct: true, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, "  CAFÉ   au\tLAIT "), { correct: true, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, "Latte"), { correct: true, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, "Cafe au lait"), { correct: false, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, "café au lait please"), { correct: false, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, ""), { correct: false, shown: "Café au lait" });
    assert.deepEqual(typed.check(asked, null), { correct: false, shown: "Café au lait" });
    const exact = q({ answer: ["NaCl"], case_sensitive: true });
    assert.deepEqual(typed.check(exact, " NaCl "), { correct: true, shown: "NaCl" });
    assert.deepEqual(typed.check(exact, "nacl"), { correct: false, shown: "NaCl" });
  });

  test("number reads the typed text without spaces and thousands commas, is right within the tolerance, and shows the unit", () => {
    const q = (fields) => ({ id: "q", type: "number", ...fields });
    const number = one("number");
    assert.deepEqual(number.validate(q({ answer: 2 })), []);
    assert.deepEqual(number.validate(q({ answer: -0.5, tolerance: 0.1, unit: "m" })), []);
    assert.deepEqual(number.validate(q({ answer: "2" })), ["answer must be a number"]);
    assert.deepEqual(number.validate(q({})), ["answer must be a number"]);
    assert.deepEqual(number.validate(q({ answer: 2, tolerance: -1 })), ["tolerance, when there is one, must be a number of 0 or more"]);
    assert.deepEqual(number.validate(q({ answer: 2, tolerance: "1" })), ["tolerance, when there is one, must be a number of 0 or more"]);
    assert.deepEqual(number.validate(q({ answer: 2, unit: " " })), ["unit, when there is one, must be non-empty text"]);
    const width = q({ answer: 142984, tolerance: 1000, unit: "km" });
    const shown = "142,984 km (± 1,000)";
    for (const text of ["142984", "142,984", " 142 984 ", "143,984", "141984.0", "142,000.5"]) {
      assert.deepEqual(number.check(width, text), { correct: true, shown }, text);
    }
    for (const text of ["143,985", "141983.9", "-142984", "142.984", "142,984 km", "1e5", "", null]) {
      assert.deepEqual(number.check(width, text), { correct: false, shown }, String(text));
    }
    const exact = q({ answer: -2.5 });
    assert.deepEqual(number.check(exact, "-2.5"), { correct: true, shown: "-2.5" });
    assert.deepEqual(number.check(exact, "- 2.50"), { correct: true, shown: "-2.5" });
    assert.deepEqual(number.check(exact, "-2.51"), { correct: false, shown: "-2.5" });
    assert.deepEqual(number.check(exact, "+2.5"), { correct: false, shown: "-2.5" });
    assert.deepEqual(number.check(exact, "-2,5"), { correct: false, shown: "-2.5" });
    assert.deepEqual(number.check(q({ answer: 0.5 }), ".5"), { correct: true, shown: "0.5" });
  });

  test("order takes 2 to 8 distinct items, right only in the given order", () => {
    const q = (fields) => ({ id: "q", type: "order", ...fields });
    const order = one("order");
    assert.deepEqual(order.validate(q({ items: ["a", "b"] })), []);
    assert.deepEqual(order.validate(q({ items: ["a"] })), ["items must be a list of 2 to 8"]);
    assert.deepEqual(order.validate(q({ items: Array.from({ length: 9 }, (_, i) => `i${i}`) })), ["items must be a list of 2 to 8"]);
    assert.deepEqual(order.validate(q({ items: ["a", ""] })), ["each item must be non-empty text"]);
    assert.deepEqual(order.validate(q({ items: ["a", "b", "a"] })), ["item a is listed twice"]);
    const asked = q({ items: ["Mercury", "Venus", "Earth"] });
    assert.deepEqual(order.check(asked, [0, 1, 2]), { correct: true, shown: "Mercury; Venus; Earth" });
    assert.deepEqual(order.check(asked, [1, 0, 2]), { correct: false, shown: "Mercury; Venus; Earth" });
    assert.deepEqual(order.check(asked, [0, 1]), { correct: false, shown: "Mercury; Venus; Earth" });
    assert.deepEqual(order.check(asked, null), { correct: false, shown: "Mercury; Venus; Earth" });
  });

  test("match takes 2 to 8 pairs of distinct sides, right only when every pair matches", () => {
    const q = (fields) => ({ id: "q", type: "match", ...fields });
    const match = one("match");
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"], ["b", "2"]] })), []);
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"]] })), ["pairs must be a list of 2 to 8"]);
    assert.deepEqual(match.validate(q({ pairs: Array.from({ length: 9 }, (_, i) => [`l${i}`, `r${i}`]) })), ["pairs must be a list of 2 to 8"]);
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"], ["b"]] })), ["each pair must be [left, right], both non-empty text"]);
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"], ["b", " "]] })), ["each pair must be [left, right], both non-empty text"]);
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"], ["a", "2"]] })), ["left item a is listed twice"]);
    assert.deepEqual(match.validate(q({ pairs: [["a", "1"], ["b", "1"]] })), ["right item 1 is listed twice"]);
    const asked = q({ pairs: [["Titan", "Saturn"], ["Phobos", "Mars"], ["Io", "Jupiter"]] });
    const shown = "Titan → Saturn; Phobos → Mars; Io → Jupiter";
    assert.deepEqual(match.check(asked, [0, 1, 2]), { correct: true, shown });
    assert.deepEqual(match.check(asked, [1, 0, 2]), { correct: false, shown });
    assert.deepEqual(match.check(asked, [0, 0, 2]), { correct: false, shown });
    assert.deepEqual(match.check(asked, [0, 1]), { correct: false, shown });
    assert.deepEqual(match.check(asked, null), { correct: false, shown });
  });
});

describe("a quiz.json's validation", () => {
  test("takes the planets quiz, and names each problem of the whole quiz", () => {
    assert.deepEqual(validateQuiz(JSON.stringify(planets())).problems, []);
    assert.match(validateQuiz("{").problems[0], /^quiz\.json is not JSON: /);
    assert.deepEqual(validateQuiz("[]").problems, ["quiz.json must hold an object"]);
    assert.deepEqual(validateQuiz("null").problems, ["quiz.json must hold an object"]);
    assert.deepEqual(validateQuiz(JSON.stringify({ format: 2, title: " ", description: 1, shuffle: { questions: true }, questions: [] })).problems, [
      "quiz.json: format must be 1",
      "quiz.json: title must be non-empty text",
      "quiz.json: description must be text",
      'quiz.json: shuffle must be {"questions": true or false, "options": true or false}',
      "quiz.json: questions must be a list of at least one",
    ]);
  });

  test("names each question's problem with its id, or its position when it has none", () => {
    const quiz = planets();
    quiz.questions.push(
      { id: "largest", type: "truefalse", prompt: "Again?", answer: true, explanation: "Twice." },
      { id: "Bad Id", type: "truefalse", prompt: "", answer: true, explanation: " ", source: "" },
      { type: "essay", prompt: "Why?", explanation: "Because." },
      "a question",
    );
    assert.deepEqual(validateQuiz(JSON.stringify(quiz)).problems, [
      "question largest: id largest is used twice",
      'question Bad Id: id must be lowercase letters, digits and "-"',
      "question Bad Id: prompt must be non-empty text",
      "question Bad Id: explanation must be non-empty text",
      "question Bad Id: source, when there is one, must be non-empty text",
      'question 10: id must be lowercase letters, digits and "-"',
      `question 10: type "essay" is not one of ${typeNames().join(", ")}`,
      "question 11: must be an object",
    ]);
  });

  test("puts a type's own problems under the question's name", () => {
    const quiz = planets();
    quiz.questions[0].answer = 3;
    quiz.questions[2].answer = "yes";
    quiz.questions[3].answer = [];
    quiz.questions[4].answer = "142,984";
    quiz.questions[5].items = ["Mercury", "Venus", "Earth", "Mars", "Jupiter", "Saturn", "Uranus", "Neptune", "Pluto"];
    quiz.questions[6].pairs = [["Titan", "Saturn"]];
    assert.deepEqual(validateQuiz(JSON.stringify(quiz)).problems, [
      "question largest: answer 3 is out of range, options run 0 to 2",
      "question venus: answer must be true or false",
      "question red-spot: answer must be a list of at least one accepted answer",
      "question jupiter-width: answer must be a number",
      "question from-sun: items must be a list of 2 to 8",
      "question moons: pairs must be a list of 2 to 8",
    ]);
  });
});

describe("the built page", () => {
  test("carries the spec's Content-Security-Policy, the escaped title, and data no prompt can end", () => {
    const html = buildPage(planets());
    assert.ok(html.includes(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">`));
    assert.ok(html.includes("<title>Planets &amp; &lt;moons&gt;</title>"));
    const data = html.match(/<script type="application\/json" id="quiz-data">(.*?)<\/script>/s)?.[1];
    assert.ok(data, "the page holds no quiz-data element");
    assert.ok(!data.includes("<"), "the quiz's data holds a raw <");
    assert.deepEqual(JSON.parse(data), planets());
    for (const name of typeNames()) assert.ok(html.includes(`type: "${name}"`), `the page does not inline the ${name} type`);
    assert.doesNotMatch(html, /https?:\/\//, "the page names an address it could load");
  });

  test("is refused by media check when a type's code holds </script, before any check is written", () => {
    const { entry } = toolkitWithType("broken", 'registerQuizType({ type: "broken", label: "</script>", validate: function () { return []; }, render: function () {}, check: function () { return { correct: false, shown: "" }; } });\n');
    const home = tempDir("media-home");
    const p = approvedPiece(home, planets(), { entry });
    const result = media(home, ["check", "quiz/planets"], { entry });
    assert.equal(result.code, 1);
    assert.match(result.err, /types\/broken\.js holds "<\/script" or "<!--", which would break the page it is inlined into/);
    assert.ok(!existsSync(p.round(1)), "the refused check wrote its round");
  });
});

// The page in Chromium: a context that aborts every request and records each one, every console
// error, and the page's text through the locators the tests read.
describe("the quiz page in Chromium", () => {
  let browser;
  before(async () => {
    if (!chromiumMissing) browser = await playwright.chromium.launch({ headless: true });
  });
  after(async () => {
    await browser?.close();
  });

  async function open(quiz, viewport) {
    const file = join(tempDir("media-page"), "quiz.html");
    writeFileSync(file, buildPage(quiz));
    const url = pathToFileURL(file).href;
    const context = await browser.newContext({ viewport });
    const seen = { requests: [], errors: [] };
    await context.route(/^(https?|wss?|ftp):/, (route) => route.abort());
    const page = await context.newPage();
    page.setDefaultTimeout(5000);
    page.on("request", (request) => {
      if (request.url() !== url) seen.requests.push(request.url());
    });
    page.on("console", (message) => {
      if (message.type() === "error") seen.errors.push(message.text());
    });
    page.on("pageerror", (error) => seen.errors.push(error.message));
    await page.goto(url);
    const text = async (selector) => (await page.locator(selector).textContent()).trim();
    const button = (name) => page.getByRole("button", { name, exact: true });
    // What the page keeps once taken: every store a page could use, empty, and nothing asked for.
    const storesNothing = async () => {
      const stores = await page.evaluate(async () => ({
        local: localStorage.length,
        session: sessionStorage.length,
        cookie: document.cookie,
        databases: (await indexedDB.databases()).length,
      }));
      assert.deepEqual(stores, { local: 0, session: 0, cookie: "", databases: 0 });
      assert.deepEqual(seen.requests, []);
      assert.deepEqual(seen.errors, []);
    };
    const noSidewaysScroll = async (where) => {
      const [scroll, client] = await page.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
      assert.ok(scroll <= client, `the ${where} scrolls sideways at ${viewport.width} px (${scroll} px wide)`);
    };
    return { context, page, text, button, storesNothing, noSidewaysScroll };
  }

  const drivers = new Map();
  const driverOf = async (type) => {
    if (!drivers.has(type)) drivers.set(type, await import(pathToFileURL(loadTypes().get(type).driver).href));
    return drivers.get(type);
  };

  test("shows the start screen's words, and Enter starts", async (t) => {
    if (!withChromium(t)) return;
    const { context, page, text, button, storesNothing } = await open(planets(), { width: 1280, height: 800 });
    try {
      assert.equal(await page.title(), "Planets & <moons>");
      assert.equal(await text(".start .title"), "Planets & <moons>");
      assert.equal(await text(".start .description"), "Five minutes on the planets. </script><!-- stays text");
      assert.equal(await text(".start .count"), "7 questions");
      assert.ok(await button("Start").isVisible());
      await page.keyboard.press("Enter");
      assert.equal(await text(".question .position"), "Question 1 of 7");
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("takes every type right by its keys at 1280x800: 1-9 pick, typing, Space on Up and Down, arrows in a select, Enter checks and then goes on", async (t) => {
    if (!withChromium(t)) return;
    const quiz = planets();
    const { context, page, text, button, storesNothing } = await open(quiz, { width: 1280, height: 800 });
    try {
      await button("Start").click();
      for (const [i, question] of quiz.questions.entries()) {
        const screen = page.locator(".screen.question");
        assert.equal(await text(".question .position"), `Question ${i + 1} of 7`);
        assert.equal(await page.locator(".progress[role=progressbar]").getAttribute("aria-valuenow"), String(i));
        assert.equal(await screen.getAttribute("data-type"), question.type);
        assert.equal(await text(".question .kind"), labelOf[question.type]);
        assert.equal(await text(".question .prompt"), question.prompt);
        assert.ok(await button("Check").isDisabled(), `Check is enabled before an answer to ${question.id}`);
        // Enter before an answer checks nothing.
        await page.keyboard.press("Enter");
        assert.ok(await page.locator(".feedback").isHidden());
        await (await driverOf(question.type)).answer({ page, area: page.locator(".screen.question .answer"), question, right: true, keys: true });
        assert.ok(await button("Check").isEnabled());
        await page.keyboard.press("Enter");
        assert.equal(await text(".feedback .verdict"), "Correct");
        assert.equal(await page.locator(".feedback .shown").count(), 0);
        assert.equal(await text(".feedback .explanation"), question.explanation);
        if (question.source) assert.equal(await text(".feedback .source"), `Source: ${question.source}`);
        else assert.equal(await page.locator(".feedback .source").count(), 0);
        assert.match(await screen.getAttribute("class"), /\bis-right\b/);
        assert.ok((await page.locator(".answer .right").count()) > 0, "the right option is not marked");
        assert.equal(await page.locator(".answer .wrong").count(), 0);
        assert.ok(await button(i === 6 ? "See score" : "Next").isVisible());
        await page.keyboard.press("Enter");
      }
      assert.equal(await text(".score .result"), "Score: 7 of 7");
      assert.equal(await text(".score .missed-heading"), "Missed");
      assert.equal(await text(".score .missed-none"), "None");
      assert.ok(await button("Take again").isVisible());
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("takes every type wrong by the pointer at 390x844, and lists each miss, with no sideways scroll", async (t) => {
    if (!withChromium(t)) return;
    const quiz = planets();
    const { context, page, text, button, storesNothing, noSidewaysScroll } = await open(quiz, { width: 390, height: 844 });
    try {
      await noSidewaysScroll("start screen");
      await button("Start").click();
      for (const [i, question] of quiz.questions.entries()) {
        await noSidewaysScroll(`question ${question.id}`);
        await (await driverOf(question.type)).answer({ page, area: page.locator(".screen.question .answer"), question, right: false, keys: false });
        await button("Check").click();
        assert.equal(await text(".feedback .verdict"), "Not quite");
        assert.equal(await text(".feedback .shown"), `Answer: ${shownOf[question.id]}`);
        assert.equal(await text(".feedback .explanation"), question.explanation);
        assert.match(await page.locator(".screen.question").getAttribute("class"), /\bis-wrong\b/);
        const [right, wrong] = marksOfWrong[question.id];
        assert.equal(await page.locator(".answer .right").count(), right, `${question.id}'s right marks`);
        assert.equal(await page.locator(".answer .wrong").count(), wrong, `${question.id}'s wrong marks`);
        const controls = page.locator(".answer").locator("button, input, select");
        assert.ok((await controls.count()) > 0);
        for (const control of await controls.all()) assert.ok(await control.isDisabled(), `a control of ${question.id} stays open after Check`);
        await noSidewaysScroll(`question ${question.id} after Check`);
        await button(i === 6 ? "See score" : "Next").click();
      }
      assert.equal(await text(".score .result"), "Score: 0 of 7");
      const missed = page.locator(".score ul.missed li");
      assert.equal(await missed.count(), 7);
      for (const [i, question] of quiz.questions.entries()) {
        assert.equal((await missed.nth(i).locator(".prompt").textContent()).trim(), question.prompt);
        assert.equal((await missed.nth(i).locator(".shown").textContent()).trim(), `Answer: ${shownOf[question.id]}`);
      }
      await noSidewaysScroll("score screen");
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("reshuffles the questions and their options on Take again, starting the score afresh", async (t) => {
    if (!withChromium(t)) return;
    const quiz = {
      format: 1,
      title: "Numbers",
      description: "",
      shuffle: { questions: true, options: true },
      questions: Array.from({ length: 6 }, (_, i) => ({ id: `n${i}`, type: "single", prompt: `Pick ${i}`, options: ["0", "1", "2", "3", "4", "5"], answer: i, explanation: `It is ${i}.` })),
    };
    const { context, page, text, button, storesNothing } = await open(quiz, { width: 1280, height: 800 });
    try {
      await button("Start").click();
      const takes = [];
      for (let take = 0; take < 4; take += 1) {
        const order = [];
        const options = [];
        for (let i = 0; i < 6; i += 1) {
          const id = await page.locator(".screen.question").getAttribute("data-question-id");
          order.push(id);
          options.push((await page.locator(".answer [data-option]").evaluateAll((buttons) => buttons.map((b) => b.dataset.option))).join(""));
          const question = quiz.questions.find((q) => q.id === id);
          await page.locator(`.answer [data-option="${question.answer}"]`).click();
          await button("Check").click();
          await button(i === 5 ? "See score" : "Next").click();
        }
        assert.deepEqual([...order].sort(), quiz.questions.map((q) => q.id));
        assert.equal(await text(".score .result"), "Score: 6 of 6");
        takes.push({ order: order.join(" "), options: options.join(" ") });
        if (take < 3) await button("Take again").click();
      }
      assert.ok(new Set(takes.map((one) => one.order)).size > 1, "four takes asked the questions in one order");
      assert.ok(new Set(takes.map((one) => one.options)).size > 1, "four takes showed the options in one order");
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  // A quiz of one question, as `fields` make it.
  const oneQuestion = (fields) => ({
    format: 1,
    title: "One",
    description: "",
    shuffle: { questions: false, options: false },
    questions: [{ id: "q", prompt: "Answer this.", explanation: "Because.", ...fields }],
  });

  test("typed gives a labelled text box, focused, whose blank text keeps Check off", async (t) => {
    if (!withChromium(t)) return;
    const { context, page, text, button, storesNothing } = await open(oneQuestion({ type: "typed", answer: ["Ganymede"] }), { width: 1280, height: 800 });
    try {
      await button("Start").click();
      const box = page.getByRole("textbox", { name: "Your answer" });
      assert.ok(await box.evaluate((element) => element === document.activeElement), "the text box is not focused");
      await page.keyboard.type("   ");
      assert.ok(await button("Check").isDisabled(), "Check is on for blank text");
      // A digit is typed, never taken as a pick.
      await page.keyboard.type("ganymede 3");
      assert.equal(await box.inputValue(), "   ganymede 3");
      await box.fill("  GANYMEDE ");
      assert.ok(await button("Check").isEnabled());
      await page.keyboard.press("Enter");
      assert.equal(await text(".feedback .verdict"), "Correct");
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("number shows its unit, keeps Check off for text it cannot read, and takes a negative with thousands commas", async (t) => {
    if (!withChromium(t)) return;
    const { context, page, text, button, storesNothing } = await open(oneQuestion({ type: "number", answer: -12345.5, unit: "m" }), { width: 390, height: 844 });
    try {
      await button("Start").click();
      const box = page.getByRole("textbox", { name: "Your answer, in m" });
      assert.equal(await text(".answer .unit"), "m");
      for (const unread of ["twelve", "12.3.4", "1e4", "--5"]) {
        await box.fill(unread);
        assert.ok(await button("Check").isDisabled(), `Check is on for ${unread}`);
      }
      await box.fill("-12,345.5");
      assert.ok(await button("Check").isEnabled());
      await button("Check").click();
      assert.equal(await text(".feedback .verdict"), "Correct");
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("order never shows its items already in order, moves them by Up and Down, and keeps the focus on the moved item", async (t) => {
    if (!withChromium(t)) return;
    const items = ["Mercury", "Venus", "Earth"];
    const { context, page, button, storesNothing } = await open(oneQuestion({ type: "order", items }), { width: 1280, height: 800 });
    const shown = () => page.locator(".answer [data-item]").evaluateAll((rows) => rows.map((row) => Number(row.dataset.item)));
    try {
      const seen = new Set();
      for (let take = 0; take < 12; take += 1) {
        if (take > 0) await page.reload();
        await button("Start").click();
        const order = await shown();
        assert.deepEqual([...order].sort(), [0, 1, 2]);
        assert.notDeepEqual(order, [0, 1, 2], "the items were shown already in order");
        seen.add(order.join(""));
      }
      assert.ok(seen.size > 1, "twelve takes showed the items in one order");

      const rows = page.locator(".answer [data-item]");
      assert.ok(await rows.first().getByRole("button", { name: /^Up, / }).isDisabled(), "the first row's Up is on");
      assert.ok(await rows.last().getByRole("button", { name: /^Down, / }).isDisabled(), "the last row's Down is on");
      assert.equal(await rows.first().getByRole("button").last().textContent(), "Down");
      assert.ok(await button("Check").isDisabled(), "Check is on before a move");
      const [first, second, third] = await shown();
      await page.getByRole("button", { name: `Down, ${items[first]}`, exact: true }).focus();
      await page.keyboard.press(" ");
      assert.deepEqual(await shown(), [second, first, third]);
      assert.equal(await page.evaluate(() => document.activeElement.getAttribute("aria-label")), `Down, ${items[first]}`);
      await page.keyboard.press(" ");
      assert.deepEqual(await shown(), [second, third, first]);
      // On the last row Down is off, so the focus goes to its Up.
      assert.equal(await page.evaluate(() => document.activeElement.getAttribute("aria-label")), `Up, ${items[first]}`);
      assert.ok(await button("Check").isEnabled());
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("match gives each left item a select of the right items, shuffled, and keeps Check off until each is chosen", async (t) => {
    if (!withChromium(t)) return;
    // A right item longer than a phone is wide: its select must still fit the row, never scroll it.
    const pairs = [["Titan", "Saturn"], ["Phobos", "Mars"], ["Io", "Jupiter"], ["Triton", "Neptune, the eighth and farthest planet from the Sun"]];
    const { context, page, button, storesNothing, noSidewaysScroll } = await open(oneQuestion({ type: "match", pairs }), { width: 390, height: 844 });
    try {
      const seen = new Set();
      for (let take = 0; take < 8; take += 1) {
        if (take > 0) await page.reload();
        await button("Start").click();
        const options = await page.getByLabel("Titan", { exact: true }).locator("option").evaluateAll((all) => all.map((option) => [option.value, option.textContent]));
        assert.deepEqual(options[0], ["", "Choose"]);
        assert.deepEqual(options.slice(1).sort(), pairs.map(([, right], index) => [String(index), right]).sort());
        seen.add(options.map(([value]) => value).join(""));
      }
      assert.ok(seen.size > 1, "eight takes showed the right items in one order");
      await noSidewaysScroll("match question");

      for (const [index, [left]] of pairs.entries()) {
        const select = page.getByLabel(left, { exact: true });
        assert.equal(await select.inputValue(), "");
        assert.ok(await button("Check").isDisabled(), `Check is on with ${left} not chosen`);
        await select.selectOption(String(index));
      }
      assert.ok(await button("Check").isEnabled());
      await page.getByLabel("Io", { exact: true }).selectOption("");
      assert.ok(await button("Check").isDisabled(), "Check is on after Io went back to Choose");
      await page.getByLabel("Io", { exact: true }).selectOption("2");
      await button("Check").click();
      assert.equal(await page.locator(".answer .right").count(), 4);
      await storesNothing();
    } finally {
      await context.close();
    }
  });

  test("starts afresh on a reload, keeping nothing of the take", async (t) => {
    if (!withChromium(t)) return;
    const quiz = planets();
    const { context, page, text, button, storesNothing } = await open(quiz, { width: 1280, height: 800 });
    try {
      await button("Start").click();
      await page.locator('.answer [data-option="1"]').click();
      await button("Check").click();
      await button("Next").click();
      assert.equal(await text(".question .position"), "Question 2 of 7");
      await page.reload();
      assert.equal(await text(".start .count"), "7 questions");
      await button("Start").click();
      assert.equal(await text(".question .position"), "Question 1 of 7");
      await storesNothing();
    } finally {
      await context.close();
    }
  });
});

// A type that misbehaves as its question's `mode` says: storage, a console error, a wide element,
// or a request by leaving the page. Its driver picks option 0, the right one.
const leaky = `registerQuizType({
  type: "leaky",
  label: "Leaky",
  validate: function () { return []; },
  render: function (q, element) {
    if (q.mode === "storage") { try { localStorage.setItem("seen", "1"); } catch (error) {} }
    if (q.mode === "console") console.error("the leaky type says no");
    if (q.mode === "wide") { var wide = document.createElement("div"); wide.style.width = "900px"; wide.textContent = "wide"; element.appendChild(wide); }
    if (q.mode === "request") location.assign("https://example.invalid/leak");
    var controls = choiceControls(element, ["Yes", "No"], { shuffle: false });
    return { read: function () { var picked = controls.read(); return picked.length === 1 ? picked[0] : null; } };
  },
  check: function (q, answer) { return { correct: answer === 0, shown: "Yes" }; },
});
`;
const leakyPlay = `import { pickOptions } from "../drive.mjs";
export async function answer({ area, right, keys }) {
  await pickOptions(area, [right ? 0 : 1], keys);
}
`;
const leakyQuiz = (modes) => ({
  format: 1,
  title: "Leaks",
  description: "",
  shuffle: { questions: false, options: false },
  questions: modes.map((mode) => ({ id: mode, type: "leaky", mode, prompt: `The ${mode} question`, explanation: "It leaks." })),
});

describe("the self-check", () => {
  test("fails on storage use, a console error and a sideways scroll at 390 px, naming each in check.md", (t) => {
    if (!withChromium(t)) return;
    const { entry } = toolkitWithType("leaky", leaky, leakyPlay);
    const home = tempDir("media-home");
    const p = approvedPiece(home, leakyQuiz(["storage", "console", "wide"]), { entry });
    const result = media(home, ["check", "quiz/planets"], { entry });
    assert.equal(result.code, 1, result.err);
    const problems = sectionOf(readFileSync(join(p.round(1), "check.md"), "utf8"), "## Problems").split("\n").filter((line) => line.startsWith("- "));
    for (const viewport of ["1280x800", "390x844"]) {
      assert.ok(problems.includes(`- ${viewport}: the page uses localStorage; it must store nothing`), `${viewport}'s storage use is not named:\n${problems.join("\n")}`);
      assert.ok(problems.includes(`- ${viewport}: console error: the leaky type says no`), `${viewport}'s console error is not named:\n${problems.join("\n")}`);
    }
    assert.ok(problems.some((line) => /^- 390x844: the question wide after Check scrolls sideways at 390 px \(\d+ px wide\)$/.test(line)), `the sideways scroll is not named:\n${problems.join("\n")}`);
    assert.ok(!problems.some((line) => line.startsWith("- 1280x800: the") && line.includes("scrolls sideways")), "a sideways scroll is named at 1280 px");
    for (const problem of problems) assert.ok(result.out.includes(problem), `media check does not print ${problem}`);
    assert.equal(JSON.parse(readFileSync(join(p.round(1), "check.json"), "utf8")).passed, false);
    assert.equal(media(home, ["status", "quiz/planets"], { entry }).out, "quiz/planets, round 1: next: fix the draft, its check failed\n");
  });

  test("fails on a request, naming its address and where the run stopped", (t) => {
    if (!withChromium(t)) return;
    const { entry } = toolkitWithType("leaky", leaky, leakyPlay);
    const home = tempDir("media-home");
    const p = approvedPiece(home, leakyQuiz(["request"]), { entry });
    const result = media(home, ["check", "quiz/planets"], { entry });
    assert.equal(result.code, 1, result.err);
    const problems = sectionOf(readFileSync(join(p.round(1), "check.md"), "utf8"), "## Problems");
    for (const viewport of ["1280x800", "390x844"]) {
      assert.ok(problems.includes(`- ${viewport}: the page made a request to https://example.invalid/leak\n`), `${viewport}'s request is not named:\n${problems}`);
      assert.match(problems, new RegExp(`^- ${viewport}: the run stopped: `, "m"));
    }
  });
});

describe("from a passing check to the export", () => {
  test("takes the quiz right and wrong at both sizes, lists every screenshot, and exports once the look is written", (t) => {
    if (!withChromium(t)) return;
    const home = tempDir("media-home");
    const quiz = planets();
    const p = approvedPiece(home, quiz);
    const status = () => media(home, ["status", "quiz/planets"]).out;

    const checked = media(home, ["check", "quiz/planets"]);
    assert.equal(checked.code, 0, checked.out + checked.err);
    assert.equal(checked.out, "media: the check of quiz/planets, round 1, passed; look at each screenshot rounds/1/check.md lists and write your look there\n");
    const checkMd = readFileSync(join(p.round(1), "check.md"), "utf8");
    assert.match(checkMd, /^Result: passed$/m);
    assert.equal(sectionOf(checkMd, "## Problems").trim(), "None.");
    const shots = sectionOf(checkMd, "## Screenshots to look at").split("\n").filter((line) => line.startsWith("- ")).map((line) => line.match(/^- (.+): (\/.+\.png)$/));
    const labels = [];
    for (const viewport of ["1280x800", "390x844"]) {
      labels.push(`${viewport} start screen`);
      for (const q of quiz.questions) {
        labels.push(`${viewport} ${q.type} question ${q.id} before Check`, `${viewport} ${q.type} question ${q.id} after a right answer`, `${viewport} ${q.type} question ${q.id} after a wrong answer`);
      }
      labels.push(`${viewport} score after every answer right`, `${viewport} score after every answer wrong`);
    }
    assert.ok(shots.every(Boolean), `a screenshot line is not "- <label>: <path>":\n${checkMd}`);
    assert.deepEqual(shots.map((shot) => shot[1]).sort(), labels.sort());
    for (const [, , path] of shots) {
      assert.ok(path.startsWith(join(p.work, "check") + "/"), `${path} is not under work/check/`);
      assert.deepEqual(readFileSync(path).subarray(0, 8), Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), `${path} is not a PNG`);
    }
    assert.deepEqual(readdirSync(p.work).sort(), ["check"], "the check left a temporary directory in work/");
    assert.equal(status(), "quiz/planets, round 1: next: write your look into rounds/1/check.md\n");

    const early = media(home, ["export", "quiz/planets"]);
    assert.deepEqual([early.code, early.err], [1, "media: write your look into rounds/1/check.md before media export\n"]);
    assert.ok(!existsSync(join(p.dir, "export", "planets.html")), "the refused export wrote its file");

    writeFileSync(join(p.round(1), "check.md"), checkMd.replace("(not written yet)", "Each screen reads well at both sizes."));
    assert.equal(status(), "quiz/planets, round 1: next: media review\n");
    const review = join(p.work, "review.json");
    writeFileSync(review, JSON.stringify({ pid: process.pid, port: 1, token: "t", round: 1 }));
    assert.equal(status(), "quiz/planets, round 1: next: Daniel's markup (media notes --wait)\n");
    const ended = spawnSync(process.execPath, ["-e", "process.stdout.write(String(process.pid))"], { encoding: "utf8" });
    writeFileSync(review, JSON.stringify({ pid: Number(ended.stdout), port: 1, token: "t", round: 1 }));
    assert.equal(status(), "quiz/planets, round 1: next: media export, on Daniel's word\n");

    const exported = media(home, ["export", "quiz/planets"]);
    const file = join(p.dir, "export", "planets.html");
    assert.deepEqual([exported.code, exported.out, exported.err], [0, `${file}\n`, ""]);
    assert.equal(readFileSync(file, "utf8"), buildPage(quiz));
    const record = JSON.parse(readFileSync(p.json, "utf8")).exported;
    assert.deepEqual({ ...record, at: undefined }, { at: undefined, round: 1, sha256: record.sha256, file: "export/planets.html" });
    assert.match(record.sha256, /^[0-9a-f]{64}$/);
    assert.ok(Math.abs(Date.parse(record.at) - Date.now()) < 60_000, `the export's time ${record.at} is not now`);
    assert.equal(status(), `quiz/planets, round 1: exported ${record.at.slice(0, 10)} (round 1)\n`);

    // A rerun of the export writes the page again, and a rerun of the check keeps the round and the look.
    writeFileSync(file, "stale");
    assert.equal(media(home, ["export", "quiz/planets"]).code, 0);
    assert.equal(readFileSync(file, "utf8"), buildPage(quiz));
    assert.equal(media(home, ["check", "quiz/planets"]).code, 0);
    assert.match(readFileSync(join(p.round(1), "check.md"), "utf8"), /^Each screen reads well at both sizes\.$/m);
    assert.equal(JSON.parse(readFileSync(p.json, "utf8")).round, 1);
    assert.match(status(), /^quiz\/planets, round 1: exported \d{4}-\d{2}-\d{2} \(round 1\)\n$/);

    // A changed draft is no longer the exported one, and its export waits for its own check.
    quiz.questions[0].explanation = "Jupiter is the largest planet.";
    writeFileSync(p.draft, JSON.stringify(quiz));
    assert.equal(status(), "quiz/planets, round 1: next: media check\n");
    const stale = media(home, ["export", "quiz/planets"]);
    assert.deepEqual([stale.code, stale.err], [1, "media: the current draft of quiz/planets has no passing check in round 1; run media check first\n"]);
    assert.equal(sha256(readFileSync(file)), sha256(buildPage(planets())));
  });
});
