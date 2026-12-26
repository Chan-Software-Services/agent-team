// The explainer's self-check: the claims gate on draft/claims.md, then draft/explainer.html in
// headless Chromium at 1280x800 and at 390x844, a full-page screenshot in light and in dark, and
// one of each state draft/states.json names, for the agent's look.
//
//   claimsProblems(text)   the claims gate: [] when claims.md holds the line "No factual claims:
//                          <why>", or a claims table whose every verdict is supported
//   statesProblems(text)   what is wrong with states.json's text, [] when nothing is
//   selfCheck(piece)       { problems, shots: [{ label, path }] }; a missing Chromium throws
//                          instead, so media check writes nothing
import { randomBytes } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { launchChromium } from "../../playwright.mjs";

export const policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:";
export const verdicts = ["supported", "needs-source", "unsupported", "contradicted"];
const header = ["#", "Claim", "Location", "Verdict", "Source / evidence"];

const viewports = [
  { name: "1280x800", width: 1280, height: 800 },
  { name: "390x844", width: 390, height: 844 },
];

// A table row's cells, a "\|" kept as text.
const cellsOf = (line) =>
  line
    .trim()
    .replace(/^\|/, "")
    .replace(/(?<!\\)\|$/, "")
    .split(/(?<!\\)\|/)
    .map((cell) => cell.trim().replaceAll("\\|", "|"));

export function claimsProblems(text) {
  const lines = text.split("\n");
  const start = lines.findIndex((line) => line.trim().startsWith("|") && cellsOf(line).join("|") === header.join("|"));
  if (start < 0) {
    if (lines.some((line) => /^No factual claims: \S/.test(line))) return [];
    return [`draft/claims.md holds no claims table ("| ${header.join(" | ")} |") and no line "No factual claims: <why>"`];
  }
  // Every line starting with "|" after the header is a row, past a blank line or prose, so no
  // claim set apart from the rest escapes the gate.
  const rows = lines.slice(start + 2).filter((line) => line.trim().startsWith("|")).map(cellsOf);
  if (rows.length === 0) return [`draft/claims.md's claims table has no rows; a piece with no factual claim holds the line "No factual claims: <why>" instead`];
  const problems = [];
  rows.forEach((cells, i) => {
    if (cells.length !== header.length) {
      problems.push(`draft/claims.md: row ${i + 1} of the claims table has ${cells.length} cells, not ${header.length}`);
      return;
    }
    const [number, claim, , raw, source] = cells;
    const verdict = raw.replace(/[`*_]/g, "").trim();
    const which = `claim ${number || i + 1} ("${claim.length > 60 ? `${claim.slice(0, 57)}...` : claim}")`;
    if (!verdicts.includes(verdict)) problems.push(`${which}: the verdict "${raw}" is none of ${verdicts.join(", ")}`);
    else if (verdict !== "supported") problems.push(`${which} is ${verdict}; every claim must be supported, or the page changed to make no such claim`);
    else if (source === "") problems.push(`${which} is supported with no source or evidence`);
  });
  return problems;
}

export function statesProblems(text) {
  let states;
  try {
    states = JSON.parse(text);
  } catch (error) {
    return [`draft/states.json is not JSON: ${error.message}`];
  }
  if (!Array.isArray(states)) return ["draft/states.json is not a list of states"];
  const problems = [];
  const names = new Set();
  states.forEach((state, i) => {
    const at = `draft/states.json: state ${i + 1}`;
    if (state === null || typeof state !== "object" || Array.isArray(state)) return problems.push(`${at} is not an object`);
    const extra = Object.keys(state).filter((key) => key !== "name" && key !== "actions");
    if (extra.length > 0) problems.push(`${at} holds ${extra.join(", ")}, which a state does not take`);
    if (typeof state.name !== "string" || state.name.trim() === "") problems.push(`${at} has no name`);
    else if (names.has(state.name)) problems.push(`${at}'s name "${state.name}" is taken by an earlier state`);
    else names.add(state.name);
    if (!Array.isArray(state.actions) || state.actions.length === 0) return problems.push(`${at} has no actions`);
    state.actions.forEach((action, j) => {
      const keys = action !== null && typeof action === "object" ? Object.keys(action) : [];
      const [key] = keys;
      const value = action?.[key];
      const good =
        keys.length === 1 &&
        ((key === "click" && typeof value === "string" && value !== "") ||
          (key === "press" && typeof value === "string" && value !== "") ||
          (key === "fill" && Array.isArray(value) && value.length === 2 && value.every((part) => typeof part === "string") && value[0] !== ""));
      if (!good) problems.push(`${at}, action ${j + 1}, is none of {"click": "<selector>"}, {"fill": ["<selector>", "<value>"]} and {"press": "<key>"}`);
    });
  });
  return problems;
}

// Each link to an in-page #anchor that no element holds, a fragment the browser scrolls to
// without one ("#", "#top") aside; and the page's title and policy.
function readPage() {
  const links = [];
  for (const link of document.querySelectorAll('a[href^="#"]')) {
    const href = link.getAttribute("href");
    if (href === "#" || href.toLowerCase() === "#top") continue;
    let id;
    try {
      id = decodeURIComponent(href.slice(1));
    } catch {
      id = href.slice(1);
    }
    if (!document.getElementById(id) && document.getElementsByName(id).length === 0) {
      links.push({ href, text: link.textContent.replace(/\s+/g, " ").trim().slice(0, 60) });
    }
  }
  const meta = document.querySelector('meta[http-equiv="Content-Security-Policy" i]');
  return { title: document.title.trim(), policy: meta?.getAttribute("content")?.replace(/\s+/g, " ").trim() ?? null, links };
}

const settle = (page) => page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));

async function takePage({ browser, viewport, first, pageUrl, states, dir, shots }) {
  const problems = [];
  const said = [];
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, reducedMotion: "reduce" });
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
      // A state's actions may scroll the page; a full-page shot taken there draws a sticky element mid-page.
      await page.evaluate(() => window.scrollTo(0, 0));
      await settle(page);
      await page.screenshot({ path, fullPage: true });
      shots.push({ label: `${viewport.name} ${label}`, path });
    };
    const overflow = async (where) => {
      if (viewport.width > 390) return;
      const [scroll, client] = await page.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
      if (scroll > client) problems.push(`${where} scrolls sideways at 390 px (${scroll} px wide)`);
    };
    // A page that navigates away leaves Chromium on another page, whose title and shots are not
    // the piece's, so the run of that size stops there with the navigation named.
    const open = async () => {
      await page.goto(pageUrl);
      await settle(page);
      if (page.url() === pageUrl) return true;
      problems.push("the page navigated away from itself, so the rest of it was not checked");
      return false;
    };

    if (!(await open())) return finish();
    if (first) {
      const found = await page.evaluate(readPage);
      if (found.title === "") said.push("the page has no <title>, or an empty one");
      if (found.policy !== policy) {
        said.push(`the page's Content-Security-Policy is ${found.policy === null ? "missing" : `"${found.policy}"`}; the template's is "${policy}"`);
      }
      for (const link of found.links) said.push(`the link "${link.text}" goes to ${link.href}, which no element on the page holds`);
    }
    await overflow("the page");
    await shot("page", "page");
    await page.emulateMedia({ colorScheme: "dark" });
    await settle(page);
    await shot("page-dark", "page in dark");
    await page.emulateMedia({ colorScheme: "light" });

    for (const [i, state] of states.entries()) {
      if (!(await open())) return finish();
      let failed = null;
      for (const action of state.actions) {
        try {
          if (action.click !== undefined) await page.click(action.click);
          else if (action.fill !== undefined) await page.fill(...action.fill);
          else await page.keyboard.press(action.press);
        } catch (error) {
          failed = `${JSON.stringify(action)} failed: ${String(error.message).split("\n")[0]}`;
          break;
        }
      }
      if (failed) {
        problems.push(`state "${state.name}": ${failed}`);
        continue;
      }
      await settle(page);
      await overflow(`state "${state.name}"`);
      await shot(`state-${i + 1}`, `state "${state.name}"`);
    }
  } catch (error) {
    // The page's own doing, as a navigation away mid-run, stops the run; a fault of this code throws.
    if (error instanceof TypeError || error instanceof ReferenceError || error instanceof SyntaxError) throw error;
    problems.push(`the run stopped: ${error.message.split("\n")[0]}`);
  } finally {
    await context.close();
  }
  return finish();

  function finish() {
    const all = [...problems];
    for (const url of new Set(requests)) all.push(`the page made a request to ${url}`);
    for (const text of new Set(errors)) all.push(`console error: ${text}`);
    return [...said, ...all.map((problem) => `${viewport.name}: ${problem}`)];
  }
}

export async function selfCheck(piece) {
  const draft = join(piece.dir, "draft");
  const file = join(draft, "explainer.html");
  if (!existsSync(file)) return { problems: ["draft/explainer.html is missing; the explainer's draft is that one file, with draft/claims.md beside it"], shots: [] };
  const claims = join(draft, "claims.md");
  const gate = existsSync(claims)
    ? claimsProblems(readFileSync(claims, "utf8"))
    : ['draft/claims.md is missing; it holds the claims table, or the line "No factual claims: <why>"'];
  if (gate.length > 0) return { problems: gate, shots: [] };
  const statesFile = join(draft, "states.json");
  const statesText = existsSync(statesFile) ? readFileSync(statesFile, "utf8") : "[]";
  const stateProblems = statesProblems(statesText);
  if (stateProblems.length > 0) return { problems: stateProblems, shots: [] };
  const states = JSON.parse(statesText);

  const work = join(piece.dir, "work");
  const final = join(work, "check");
  const dir = join(work, `check-${randomBytes(4).toString("hex")}`);
  const browser = await launchChromium();
  try {
    for (const viewport of viewports) mkdirSync(join(dir, viewport.name), { recursive: true });
    copyFileSync(file, join(dir, "explainer.html"));
    const pageUrl = pathToFileURL(join(dir, "explainer.html")).href;
    const shots = [];
    const found = [];
    for (const [i, viewport] of viewports.entries()) {
      found.push(...(await takePage({ browser, viewport, first: i === 0, pageUrl, states, dir, shots })));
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
