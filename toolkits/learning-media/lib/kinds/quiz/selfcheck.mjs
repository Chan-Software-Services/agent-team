// The quiz's self-check: validate draft/quiz.json, build its page into work/check/quiz.html, and
// take it in headless Chromium at 1280x800 (by the keyboard) and at 390x844 (by the pointer),
// every question right and then every question wrong, with screenshots for the agent's look.
//
//   selfCheck(piece)   { problems, shots: [{ label, path }] }; a type module that throws, or a
//                      missing Chromium, throws instead, so media check writes nothing
import { randomBytes } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { launchChromium } from "../../playwright.mjs";
import { buildPage } from "./build.mjs";
import { loadTypes, validateQuiz } from "./types.mjs";

const viewports = [
  { name: "1280x800", width: 1280, height: 800, keys: true },
  { name: "390x844", width: 390, height: 844, keys: false },
];

// Run before the page's own script: record every touch of the stores a page could keep anything in.
function watchStorage() {
  const used = [];
  Object.defineProperty(window, "__storageUse", { value: used });
  // A Window attribute lives on the window itself (Window is the global), a Document's on its prototype.
  const watch = (where, name, label) => {
    const owner = where.find((object) => Object.getOwnPropertyDescriptor(object, name));
    if (!owner) return;
    const real = Object.getOwnPropertyDescriptor(owner, name);
    Object.defineProperty(owner, name, {
      configurable: true,
      get() {
        used.push(label);
        return real.get ? real.get.call(this) : real.value;
      },
      set(value) {
        used.push(label);
        if (real.set) real.set.call(this, value);
      },
    });
  };
  watch([window, Window.prototype], "localStorage", "localStorage");
  watch([window, Window.prototype], "sessionStorage", "sessionStorage");
  watch([window, Window.prototype], "indexedDB", "indexedDB");
  watch([Document.prototype], "cookie", "document.cookie");
}

class Stop extends Error {}

async function takeQuiz({ browser, viewport, pageUrl, quiz, expected, drivers, dir, shots }) {
  const problems = [];
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height } });
  const requests = [];
  const errors = [];
  try {
    await context.route(/^(https?|ftp):/, (route) => route.abort());
    // A WebSocket passes no route of a request and fires no request event, so its own route
    // notes it and closes it before it reaches the network.
    await context.routeWebSocket(/^wss?:/, (socket) => {
      requests.push(socket.url());
      socket.close();
    });
    await context.addInitScript(watchStorage);
    const page = await context.newPage();
    page.setDefaultTimeout(5000);
    page.on("request", (request) => {
      const url = request.url();
      if (url !== pageUrl && !url.startsWith("data:")) requests.push(url);
    });
    page.on("console", (message) => {
      if (message.type() === "error") errors.push(message.text());
    });
    page.on("pageerror", (error) => errors.push(error.message));

    const shot = async (name, label) => {
      const path = join(dir, viewport.name, `${name}.png`);
      await page.screenshot({ path, fullPage: true });
      shots.push({ label: `${viewport.name} ${label}`, path });
    };
    const overflow = async (where) => {
      if (viewport.width > 390) return;
      const [scroll, client] = await page.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
      if (scroll > client) problems.push(`the ${where} scrolls sideways at 390 px (${scroll} px wide)`);
    };
    const press = async (name) => {
      if (viewport.keys) await page.keyboard.press("Enter");
      else await page.getByRole("button", { name, exact: true }).click();
    };
    const textOf = async (selector) => (await page.locator(selector).textContent()).trim();
    const expect = (what, got, want) => {
      if (got !== want) throw new Stop(`${what} shows "${got}", not "${want}"`);
    };

    await page.goto(pageUrl);
    const total = quiz.questions.length;
    expect("the start screen", await textOf(".start .count"), `${total} ${total === 1 ? "question" : "questions"}`);
    await overflow("start screen");
    await shot("start", "start screen");
    await press("Start");

    for (const right of [true, false]) {
      const run = right ? "right" : "wrong";
      const pictured = new Set();
      for (let i = 1; i <= total; i += 1) {
        const screen = page.locator(".screen.question");
        expect(`question ${i}'s heading`, await textOf(".screen.question .position"), `Question ${i} of ${total}`);
        const id = await screen.getAttribute("data-question-id");
        const question = quiz.questions.find((q) => q.id === id);
        if (!question) throw new Stop(`question ${i} carries the id ${id}, which quiz.json does not hold`);
        const first = !pictured.has(question.type);
        if (first && right) await shot(`${question.type}-before`, `${question.type} question ${id} before Check`);
        if (await page.getByRole("button", { name: "Check", exact: true }).isEnabled()) {
          problems.push(`question ${id}: Check is enabled before any answer`);
        }
        await drivers.get(question.type).answer({ page, area: page.locator(".screen.question .answer"), question, right, keys: viewport.keys });
        await press("Check");
        expect(`question ${id}'s verdict after a ${run} answer`, await textOf(".feedback .verdict"), right ? "Correct" : "Not quite");
        if (!right) expect(`question ${id}'s answer line`, await textOf(".feedback .shown"), `Answer: ${expected.get(id)}`);
        if (first) {
          await shot(`${question.type}-${run}`, `${question.type} question ${id} after a ${run} answer`);
          pictured.add(question.type);
        }
        await overflow(`question ${id} after Check`);
        await press(i === total ? "See score" : "Next");
      }
      expect(`the score after every answer ${run}`, await textOf(".score .result"), `Score: ${right ? total : 0} of ${total}`);
      await overflow("score screen");
      await shot(`score-${run}`, `score after every answer ${run}`);
      if (right) await press("Take again");
    }

    const storage = await page.evaluate(() => window.__storageUse.slice());
    if (storage.length > 0) problems.push(`the page uses ${[...new Set(storage)].join(", ")}; it must store nothing`);
  } catch (error) {
    if (!(error instanceof Stop) && error.name !== "TimeoutError") throw error;
    problems.push(`the run stopped: ${error.message.split("\n")[0]}`);
  } finally {
    await context.close();
  }
  for (const url of new Set(requests)) problems.push(`the page made a request to ${url}`);
  for (const text of new Set(errors)) problems.push(`console error: ${text}`);
  return problems.map((problem) => `${viewport.name}: ${problem}`);
}

export async function selfCheck(piece) {
  const file = join(piece.dir, "draft", "quiz.json");
  if (!existsSync(file)) return { problems: ["draft/quiz.json is missing; the quiz's draft is that one file"], shots: [] };
  const { quiz, problems } = validateQuiz(readFileSync(file, "utf8"));
  if (problems.length > 0) return { problems, shots: [] };

  const types = loadTypes();
  // The right answer of each question as the page shows it; a type that throws here stops the check.
  const expected = new Map(quiz.questions.map((q) => [q.id, types.get(q.type).check(q, null).shown]));
  const drivers = new Map();
  for (const name of new Set(quiz.questions.map((q) => q.type))) {
    drivers.set(name, await import(pathToFileURL(types.get(name).driver).href));
  }
  const html = buildPage(quiz);

  const work = join(piece.dir, "work");
  const final = join(work, "check");
  const dir = join(work, `check-${randomBytes(4).toString("hex")}`);
  const browser = await launchChromium();
  try {
    for (const viewport of viewports) mkdirSync(join(dir, viewport.name), { recursive: true });
    writeFileSync(join(dir, "quiz.html"), html);
    const pageUrl = pathToFileURL(join(dir, "quiz.html")).href;
    const shots = [];
    const found = [];
    for (const viewport of viewports) {
      found.push(...(await takeQuiz({ browser, viewport, pageUrl, quiz, expected, drivers, dir, shots })));
    }
    // The new screenshots replace the last check's in one step; until then the old ones stand.
    rmSync(final, { recursive: true, force: true });
    renameSync(dir, final);
    return { problems: found, shots: shots.map((shot) => ({ label: shot.label, path: shot.path.replace(dir, final) })) };
  } finally {
    await browser.close();
    rmSync(dir, { recursive: true, force: true });
  }
}
