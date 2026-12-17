// The engine tile of the ui-check skill: one viewport tile of a state, taken in headless Firefox or
// WebKit on the pinned playwright-core, beside the Chromium tile chrome-devtools-axi takes. Run as
// `node engine-tile.mjs`, with every option a flag, the steps run in the order given:
//
//   node engine-tile.mjs --engine <firefox|webkit> --viewport "<axi viewport>" --out <file.png>
//        --goto <url> [<step>...] --wait "<text>"
//
//   --engine <firefox|webkit>   once; Chromium's tiles are chrome-devtools-axi's, so chromium is refused
//   --viewport "<size>"         once, in chrome-devtools-axi emulate's form: <width>x<height>x<scale>,
//                               then ,mobile and ,touch in either order, each at most once; whole
//                               pixels 120 to 7680, a scale 0.5 to 4 (mobile is Playwright's
//                               isMobile, touch its hasTouch)
//   --out <file.png>            once; the tile's file, in a directory that exists
//   --goto <url>                step: http or https on localhost or 127.0.0.1, any port; waits for the load event
//   --click <selector>          step: the first visible match (10 s), focused and clicked; a selector
//                               is Playwright's, CSS or role=<role>[name="<name>"]
//   --type <text>               step: typed by the keyboard into what has focus
//   --press <key>               step: a Playwright key name, such as Enter or Escape
//   --wait <text>               step: until a visible element contains the text (15 s)
//   --help                      this text
//
// The first step must be a --goto and the last a --wait, so no tile is taken before the state's own
// text shows. A call is a fresh headless browser and context with the localhost guard on it (a
// navigation off localhost is blocked and the page stays), signed in by its own steps when the state
// needs it, closed before the command ends: on success, failure, the limit and SIGINT or SIGTERM.
// Once the usage checks pass, a file already at --out is removed, so a failed rerun leaves no tile
// of an earlier call. After the last step it waits for document.fonts.ready (10 s) and writes the
// viewport (never the full page), animations off and the caret hidden.
//
// Success, exit 0, one line on stdout: `<engine> <version> <viewport>: <absolute file>`.
// Exit 1, the state not reached, and exit 2, a usage error refused before any browser starts, each
// one line on stderr starting `engine-tile: ` (a Playwright error cut to its first line):
//
//   engine-tile: <what is wrong>                          usage
//   engine-tile: <engine> unavailable: <reason>           no build, no WebKit libraries, no
//                                                         playwright-core, or a launch that failed
//   engine-tile: <engine> step <n> (<step>): <reason>     a step failed; a --type value is printed
//                                                         as --type (<k> characters), never typed text;
//                                                         then each that applies, after "; ":
//                                                         the browser kept no Secure cookie set over
//                                                         http (<names>), and blocked a navigation
//                                                         off localhost to <url>
//   engine-tile: <engine> stopped after <s> s at step <n> (<step>)   the whole-call limit, 90 s
//   engine-tile: <engine> stopped by <SIGINT|SIGTERM>
//
// Step limits: --goto 30 s, --click 10 s, --wait 15 s, fonts 10 s. ENGINE_TILE_LIMIT_MS sets the
// whole-call limit in milliseconds, a test seam.
//
// The localhost rule, the driver and WebKit's library check are the prototyping host's own
// (toolkits/frontend/proto), imported from the checkout that holds this file, and this command
// never calls its team-session gate: it drives no host, socket or window of Daniel's. Run
// servers/install in that checkout first.
import { readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { firstLine } from "../../../frontend/proto/first-line.mjs";
import { checkLocalUrl, isLocalUrl } from "../../../frontend/proto/guards.mjs";
import { closeGuarded, contextOptions, guardContext, launchedDriver } from "../../../frontend/proto/launched.mjs";
import { within } from "../../../frontend/proto/within.mjs";

const loadTimeoutMs = 30_000;
const clickTimeoutMs = 10_000;
const waitTimeoutMs = 15_000;
const fontsTimeoutMs = 10_000;
const screenshotTimeoutMs = 30_000;
const callLimitMs = 90_000;
const closeLimitMs = 15_000;

const stepFlags = new Set(["--goto", "--click", "--type", "--press", "--wait"]);
const onceFlags = new Set(["--engine", "--viewport", "--out"]);

class Usage extends Error {}

function helpText() {
  const lines = readFileSync(fileURLToPath(import.meta.url), "utf8").split("\n");
  const header = lines.slice(0, lines.findIndex((line) => !line.startsWith("//")));
  return `${header.map((line) => line.replace(/^\/\/ ?/, "")).join("\n")}\n`;
}

// "390x844x1,mobile,touch" -> { width, height, scale, mobile, touch }, or a Usage error.
function parseViewport(text) {
  const form = `--viewport "${text}" is not <width>x<height>x<scale>[,mobile][,touch]`;
  const [size, ...flags] = text.split(",");
  const match = /^(\d+)x(\d+)x(\d+(?:\.\d+)?)$/.exec(size);
  if (!match || flags.some((flag) => flag !== "mobile" && flag !== "touch") || new Set(flags).size !== flags.length) throw new Usage(form);
  const [width, height, scale] = [Number(match[1]), Number(match[2]), Number(match[3])];
  if (![width, height].every((pixels) => pixels >= 120 && pixels <= 7680) || scale < 0.5 || scale > 4) {
    throw new Usage(`--viewport "${text}" is out of range: width and height 120 to 7680 pixels, scale 0.5 to 4`);
  }
  return { width, height, scale, mobile: flags.includes("mobile"), touch: flags.includes("touch") };
}

function parseArguments(argv) {
  const once = {};
  const steps = [];
  for (let at = 0; at < argv.length; at++) {
    const flag = argv[at];
    const known = onceFlags.has(flag) || stepFlags.has(flag);
    if (!known) throw new Usage(flag.startsWith("--") ? `unknown flag ${flag}` : `unexpected argument "${flag}"`);
    if (at + 1 >= argv.length) throw new Usage(`${flag} needs a value`);
    const value = argv[++at];
    if (onceFlags.has(flag)) {
      if (flag in once) throw new Usage(`${flag} is given twice`);
      once[flag] = value;
    } else {
      steps.push({ flag, value });
    }
  }
  return { once, steps };
}

function plan(argv) {
  const { once, steps } = parseArguments(argv);
  const engine = once["--engine"];
  if (engine === undefined) throw new Usage("--engine is missing; it is firefox or webkit");
  if (engine === "chromium") throw new Usage("--engine chromium is not taken: Chromium tiles are chrome-devtools-axi's");
  if (engine !== "firefox" && engine !== "webkit") throw new Usage(`--engine ${engine} is not firefox or webkit`);
  if (once["--viewport"] === undefined) throw new Usage("--viewport is missing; it is <width>x<height>x<scale>[,mobile][,touch]");
  const target = parseViewport(once["--viewport"]);
  const out = once["--out"];
  if (out === undefined) throw new Usage("--out is missing; it is the tile's .png file");
  if (!out.endsWith(".png")) throw new Usage(`--out ${out} is not a .png file`);
  const file = resolve(out);
  try {
    if (!statSync(dirname(file)).isDirectory()) throw new Error("not a directory");
  } catch {
    throw new Usage(`no directory ${dirname(file)} for --out`);
  }
  if (steps.length === 0) throw new Usage("no steps: the first step must be a --goto and the last a --wait");
  if (steps[0].flag !== "--goto") throw new Usage("the first step must be a --goto");
  if (steps.at(-1).flag !== "--wait") throw new Usage("the last step must be a --wait");
  for (const { flag, value } of steps) {
    if (value === "") throw new Usage(`${flag} needs a value that is not empty`);
    if (flag === "--goto") {
      try {
        checkLocalUrl(value);
      } catch (error) {
        throw new Usage(`--goto ${error.message}`);
      }
    }
  }
  return { engine, viewport: once["--viewport"], target, file, steps };
}

// A step as the failure line prints it: the flag and its value as given, a typed text only as its
// length, so a password never reaches the line.
const stepText = ({ flag, value }) => (flag === "--type" ? `--type (${[...value].length} characters)` : `${flag} ${value.replace(/[\r\n]+/g, " ")}`);

const quoted = (text) => JSON.stringify(text);

async function runStep(page, { flag, value }) {
  if (flag === "--goto") {
    try {
      await page.goto(checkLocalUrl(value), { waitUntil: "load", timeout: loadTimeoutMs });
    } catch (error) {
      if (error.name === "TimeoutError") throw new Error(`could not load ${value} in ${loadTimeoutMs / 1000} s`);
      throw new Error(`could not load ${value}: ${firstLine(error)}`);
    }
    // A redirect is not routed by the guard, so a page that left localhost by one is caught here.
    if (!isLocalUrl(page.url())) throw new Error(`the page left localhost for ${page.url()}`);
  } else if (flag === "--click") {
    const element = page.locator(value).filter({ visible: true }).first();
    try {
      await element.waitFor({ state: "visible", timeout: clickTimeoutMs });
      await element.focus({ timeout: clickTimeoutMs });
      await element.click({ timeout: clickTimeoutMs });
    } catch (error) {
      if (error.name === "TimeoutError") throw new Error(`no clickable visible element matches ${quoted(value)} after ${clickTimeoutMs / 1000} s`);
      throw new Error(`the selector ${quoted(value)}: ${firstLine(error)}`);
    }
  } else if (flag === "--type") {
    await page.keyboard.type(value);
  } else if (flag === "--press") {
    try {
      await page.keyboard.press(value);
    } catch (error) {
      throw new Error(firstLine(error));
    }
  } else {
    try {
      await page.getByText(value).filter({ visible: true }).first().waitFor({ state: "visible", timeout: waitTimeoutMs });
    } catch (error) {
      if (error.name === "TimeoutError") throw new Error(`no visible element contains ${quoted(value)} after ${waitTimeoutMs / 1000} s`);
      throw new Error(firstLine(error));
    }
  }
}

// The names of the cookies a response over http set with the Secure attribute, which the browser
// then did not keep: WebKit drops them, Firefox keeps them.
function watchSecureCookies(context) {
  const set = new Set();
  const reading = new Set();
  context.on("response", (response) => {
    if (!response.url().startsWith("http:")) return;
    const read = response.headersArray().then((headers) => {
      for (const { name, value } of headers) {
        if (name.toLowerCase() === "set-cookie" && /;\s*secure\s*(;|$)/i.test(value)) set.add(value.split("=")[0].trim());
      }
    }).catch(() => {}).finally(() => reading.delete(read));
    reading.add(read);
  });
  return async () => {
    await Promise.allSettled([...reading]);
    const kept = new Set((await context.cookies().catch(() => [])).map((cookie) => cookie.name));
    return [...set].filter((name) => !kept.has(name));
  };
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv.includes("--help")) {
    process.stdout.write(helpText());
    return process.exit(0);
  }
  let call;
  try {
    call = plan(argv);
  } catch (error) {
    if (!(error instanceof Usage)) throw error;
    process.stderr.write(`engine-tile: ${error.message}\n`);
    return process.exit(2);
  }
  const { engine, viewport, target, file, steps } = call;
  rmSync(file, { force: true });

  let browser = null;
  let context = null;
  let current = 0;
  let finishing = false;
  let timer;
  const blocked = [];
  const finish = async (code, text) => {
    if (finishing) return;
    finishing = true;
    clearTimeout(timer);
    if (code !== 0) rmSync(file, { force: true });
    process.removeAllListeners("SIGINT");
    process.removeAllListeners("SIGTERM");
    const closed = (async () => {
      if (context) await closeGuarded(context).catch(() => {});
      if (browser) await browser.close().catch(() => {});
    })();
    let giveUp;
    await Promise.race([closed, new Promise((resolveLate) => (giveUp = setTimeout(resolveLate, closeLimitMs)))]);
    clearTimeout(giveUp);
    const write = code === 0 ? process.stdout : process.stderr;
    write.write(`${text}\n`, () => process.exit(code));
  };
  const lineFor = (reason) => `engine-tile: ${engine} ${reason}`;
  const limitMs = Number(process.env.ENGINE_TILE_LIMIT_MS) > 0 ? Number(process.env.ENGINE_TILE_LIMIT_MS) : callLimitMs;
  timer = setTimeout(() => {
    const step = steps[Math.max(current - 1, 0)];
    finish(1, lineFor(`stopped after ${Number((limitMs / 1000).toFixed(1))} s at step ${Math.max(current, 1)} (${stepText(step)})`));
  }, limitMs);
  for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => finish(1, lineFor(`stopped by ${signal}`)));

  try {
    const driver = launchedDriver(engine, { headless: true });
    let state;
    try {
      state = await driver.available();
    } catch (error) {
      state = { available: false, reason: firstLine(error) };
    }
    if (!state.available) return await finish(1, lineFor(`unavailable: ${firstLine(state.reason)}`));
    try {
      browser = await driver.launch({ headless: true });
    } catch (error) {
      return await finish(1, lineFor(`unavailable: could not start: ${firstLine(error)}`));
    }
    context = await browser.newContext(contextOptions(target));
    const unkept = watchSecureCookies(context);
    await guardContext(context, (address) => blocked.push(address));
    const page = await context.newPage();

    for (const [index, step] of steps.entries()) {
      current = index + 1;
      try {
        await runStep(page, step);
      } catch (error) {
        const notes = [];
        const names = await unkept().catch(() => []);
        if (names.length) notes.push(`the browser kept no Secure cookie set over http (${names.join(", ")})`);
        for (const address of new Set(blocked)) notes.push(`blocked a navigation off localhost to ${address}`);
        return await finish(1, [lineFor(`step ${current} (${stepText(step)}): ${firstLine(error)}`), ...notes].join("; "));
      }
    }
    try {
      await within(page.evaluate(() => document.fonts.ready.then(() => null)), fontsTimeoutMs, `the page's fonts did not load in ${fontsTimeoutMs / 1000} s`);
      if (!isLocalUrl(page.url())) throw new Error(`the page left localhost for ${page.url()}`);
      const png = await page.screenshot({ animations: "disabled", caret: "hide", timeout: screenshotTimeoutMs });
      if (finishing) return;
      writeFileSync(file, png);
    } catch (error) {
      rmSync(file, { force: true });
      return await finish(1, lineFor(`step ${current} (${stepText(steps[current - 1])}): ${firstLine(error)}`));
    }
    return await finish(0, `${engine} ${driver.version()} ${viewport}: ${file}`);
  } catch (error) {
    rmSync(file, { force: true });
    return await finish(1, lineFor(`step ${Math.max(current, 1)} (${stepText(steps[Math.max(current - 1, 0)])}): ${firstLine(error)}`));
  }
}

main();
