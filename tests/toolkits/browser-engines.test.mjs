// The browser toolkit's engine tile command (skills/ui-check/engine-tile.mjs), run as a session runs
// it, `node engine-tile.mjs ...`, against a fixture site on 127.0.0.1 of this file's own, in the
// machine's Firefox and WebKit on the pinned playwright-core (after servers/install). It checks what
// the command produces: the PNG's size (its header), the one line printed, the exit code, the files
// left, and what the fixture servers received; never the module's internals.
//
// The fixture's pages: "/" reports its layout width and pointer, "/dialog" opens a dialog behind a
// button, "/filter" echoes a typed filter, "/login" posts a password to "/login" whose answer sets a
// Secure HttpOnly cookie over http (Firefox keeps it, WebKit drops it) that "/account" needs,
// "/leave" has a link to a second server on [::1] (off localhost, which must get no request), "/slow"
// takes 200 ms of script per key typed, "/never" never shows its text, and "/rows" draws its heading
// at once and its rows (a red page) once "/data" answers, which "/rows?held" never lets happen.
// Cases: a tile at a phone's and at a 0.75 scale viewport, the dialog and the filter reached by
// steps, Firefox signed in by its own steps and WebKit's Secure cookie line, the blocked navigation,
// each usage refusal before any browser starts (the browsers path is empty, so a command that went
// on would say "unavailable"), a selector that matches nothing and a text that never shows, the
// missing build, the call limit with no browser process left and a SIGINT, SIGHUP or SIGTERM, a SIGTERM as the browser starts included, with no browser process left and nothing left in TMPDIR, a redirect off localhost, a stale tile removed, and a typed
// text kept out of a failure line.
// And the skill's side (ticket 02): every engine-tile.mjs line SKILL.md names runs as written through
// bash with CLAUDE_SKILL_DIR set and its placeholders filled, in each engine; each token figure of
// its engine tile sentence is ceil(w/28) x ceil(h/28) of the image the command writes at that
// viewport; and the skill names no flag of the command that this file has not run.
// Every engine the machine has runs; under CI=true a missing one fails, elsewhere it skips with its
// reason (helpers/proto.mjs's rule).
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { launchedDriver } from "../../toolkits/frontend/proto/launched.mjs";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { cleanEnvironment, lacking, pngPixel, pngSize, runScript } from "./helpers/proto.mjs";

const command = join(repoRoot, "toolkits", "browser", "skills", "ui-check", "engine-tile.mjs");
const engines = ["firefox", "webkit"];

const page = (title, body, script = "") => `<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1"><title>${title}</title><body>${body}<script>${script}</script>`;

const requests = [];
let site;
let outside;
let outsideRequests = 0;

const readBody = (request) => new Promise((resolve) => {
  let text = "";
  request.setEncoding("utf8").on("data", (chunk) => (text += chunk)).on("end", () => resolve(text));
});

function pages() {
  const link = `http://[::1]:${outside.address().port}/`;
  return {
    "/": page("width", `<p id="r">loading</p>`, `document.getElementById("r").textContent = "layout " + innerWidth + " " + (matchMedia("(pointer: coarse)").matches ? "coarse" : "fine");`),
    "/dialog": page("dialog", `<button id="open">Open dialog</button><dialog id="d"><p>Dialog is open</p></dialog>`, `document.getElementById("open").onclick = () => document.getElementById("d").showModal();`),
    "/filter": page("filter", `<input aria-label="Filter"><p id="r">Filtered: </p>`, `const i = document.querySelector("input"); i.oninput = () => (document.getElementById("r").textContent = "Filtered: " + i.value);`),
    "/login": page("login", `<label>Email <input id="e"></label><label>Password <input id="p" type="password"></label><button id="go">Sign in</button><p id="r"></p>`, `document.getElementById("go").onclick = async () => {
      const answer = await fetch("/login", { method: "POST", body: document.getElementById("p").value });
      document.getElementById("r").textContent = answer.ok ? "Signed in" : "Sign in failed";
    };`),
    "/leave": page("leave", `<a id="out" href="${link}">Leave page</a>`),
    "/slow": page("slow", `<input aria-label="Notes">`, `addEventListener("keydown", () => { const t = Date.now(); while (Date.now() - t < 200); });`),
    "/never": page("never", `<p>Nothing to see</p>`),
    "/rows": page("rows", `<h1>Vendors list</h1><p id="r">Loading rows</p>`, `fetch("/data" + location.search).then(() => {
      document.body.style.background = "#c00";
      document.getElementById("r").textContent = "Vendor rows";
    });`),
  };
}

before(async () => {
  outside = createServer((request, response) => {
    outsideRequests++;
    response.end("outside");
  });
  await new Promise((resolve, reject) => outside.once("error", reject).listen(0, "::1", resolve));
  site = createServer(async (request, response) => {
    const { pathname } = new URL(request.url, "http://x");
    requests.push(`${request.method} ${pathname}`);
    if (request.method === "POST" && pathname === "/login") {
      const password = await readBody(request);
      if (password !== "right") return response.writeHead(401).end("no");
      return response.writeHead(200, { "set-cookie": "session=ok; Secure; HttpOnly; Path=/; SameSite=Lax" }).end("ok");
    }
    if (pathname === "/data") {
      if (new URL(request.url, "http://x").search === "?held") return; // never answered: the page stays loading
      return response.writeHead(200).end("ok");
    }
    if (pathname === "/bounce") return response.writeHead(302, { location: `http://[::1]:${outside.address().port}/` }).end();
    if (pathname === "/account") {
      const signedIn = /(^|; )session=ok/.test(request.headers.cookie ?? "");
      return response.writeHead(200, { "content-type": "text/html" }).end(page("account", signedIn ? "<h1>Account home</h1>" : "<h1>Please sign in</h1>"));
    }
    const body = pages()[pathname];
    response.writeHead(body === undefined ? 404 : 200, { "content-type": "text/html" }).end(body ?? "not found");
  });
  await new Promise((resolve) => site.listen(0, "127.0.0.1", resolve));
});

after(() => {
  site?.closeAllConnections();
  outside?.closeAllConnections();
  site?.close();
  outside?.close();
});

const url = (path) => `http://127.0.0.1:${site.address().port}${path}`;

// The call's { status, stdout, stderr }, with `env` over a clean environment whose TMPDIR is the
// test's own (where Playwright makes the browser's profile).
const tmp = tempDir("engine-tile-tmp");
const emptyBrowsers = tempDir("no-browsers");
const ranFlags = new Set();
const call = (t, args, env = {}) => {
  for (const arg of args) if (/^--[a-z]+$/.test(arg)) ranFlags.add(arg);
  return runScript(t, process.execPath, [command, ...args], { env: cleanEnvironment({ TMPDIR: tmp, ...env }), timeoutMs: 120_000 });
};

const tile = (t, engine, viewport, out, steps, env) => call(t, ["--engine", engine, "--viewport", viewport, "--out", out, ...steps], env);

const outFile = (name) => join(tempDir("engine-tile-out"), name);

async function has(t, engine) {
  const state = await launchedDriver(engine, { headless: true }).available();
  if (state.available) return true;
  lacking(t, `${engine} is unavailable: ${state.reason}`);
  return false;
}

// The pids of every process other than this one whose starting environment holds `mark`, or with
// `of` "cmdline" whose command line does (ps's line holds both, so macOS needs no `of`).
function carrying(mark, of = "environ") {
  const own = String(process.pid);
  if (process.platform === "linux") {
    return readdirSync("/proc").filter((name) => /^\d+$/.test(name) && name !== own).filter((pid) => {
      try {
        return readFileSync(`/proc/${pid}/${of}`, "utf8").includes(mark);
      } catch {
        return false; // gone, or another user's
      }
    });
  }
  return execFileSync("ps", ["-A", "-E", "-ww", "-o", "pid=", "-o", "command="], { encoding: "utf8" })
    .split("\n").filter((line) => line.includes(mark)).map((line) => line.trim().split(/\s+/)[0]).filter((pid) => pid !== own);
}

// A call that is sent `signals`, each after `gap` ms, the first `when` it is: "up", a second after
// the browser's process shows; "spawned", as soon as that process shows, so before its launch has
// returned; "early", as soon as Playwright has made the browser's profile directory, so as it starts
// it, and then the rest, each after `gap` ms, once a second marked process shows. Its { status,
// signal, stderr }, the pids still carrying its mark, and what is left in the TMPDIR it ran in. With
// `held`, Playwright's removal of its directories never ends, and the signal after the first is sent
// once that removal has begun, so with the browser already gone: a browser still up 3 s after a
// signal is killed, since Firefox's close now and then outlasts the call's own limit on it, and the
// removal begins when the browser's process ends, however it does.
async function signalled(t, engine, signals, gap, when = "up", { held = false } = {}) {
  const mark = `ENGINE_TILE_MARK_${process.pid}_${engine}_signal`;
  const own = tempDir("engine-tile-signal-tmp");
  const args = [command, "--engine", engine, "--viewport", "390x844x1", "--out", outFile("signal.png"), "--goto", url("/never"), "--wait", "never shows"];
  const begun = outFile("removal-begun");
  const hook = held ? ["--import", `data:text/javascript,${encodeURIComponent(heldRemoval(begun))}`] : [];
  const child = spawn(process.execPath, [...hook, ...args], { env: cleanEnvironment({ TMPDIR: own, [mark]: "1" }), stdio: ["ignore", "pipe", "pipe"] });
  t.after(() => child.kill("SIGKILL"));
  let stderr = "";
  child.stderr.setEncoding("utf8").on("data", (chunk) => (stderr += chunk));
  const ended = new Promise((resolve) => child.on("close", (status, signal) => resolve({ status, signal })));
  // The browser is the marked process started on Playwright's pipe: a launch runs other marked
  // processes before it, and WebKit's command line names no profile.
  const browsing = () => {
    const marked = carrying(mark);
    return carrying({ firefox: "-juggler-pipe", webkit: "--inspector-pipe" }[engine], "cmdline").some((pid) => marked.includes(pid));
  };
  // Playwright makes the profile in a directory of the command's own, under the call's TMPDIR.
  const profiled = () => readdirSync(own).some((name) => {
    try {
      return readdirSync(join(own, name)).some((entry) => entry.startsWith("playwright"));
    } catch {
      return false; // not a directory, or gone
    }
  });
  if (when === "early") {
    for (let tries = 0; !profiled() && tries < 20000; tries++) await sleep(1);
    child.kill(signals[0]);
    for (let tries = 0; carrying(mark).length < 2 && child.exitCode === null && tries < 400; tries++) await sleep(5);
    for (const signal of signals.slice(1)) {
      await sleep(gap);
      child.kill(signal);
    }
  } else {
    for (let tries = 0; !browsing() && child.exitCode === null && tries < 4000; tries++) await sleep(5);
    if (when === "up") await sleep(1000);
    for (const signal of signals) {
      child.kill(signal);
      await sleep(gap);
      if (!held) continue;
      const closing = () => !existsSync(begun) && child.exitCode === null;
      for (let tries = 0; closing() && tries < 300; tries++) await sleep(10);
      if (closing()) {
        for (const pid of carrying(mark).filter((pid) => pid !== String(child.pid))) {
          try {
            process.kill(Number(pid), "SIGKILL");
          } catch {
            // gone since it was listed
          }
        }
      }
      for (let tries = 0; closing() && tries < 1000; tries++) await sleep(10);
    }
    if (held) assert.ok(existsSync(begun), "Playwright never began removing its directories");
  }
  const end = await ended;
  let left = carrying(mark);
  for (let tries = 0; left.length && tries < 50; tries++) {
    await sleep(100);
    left = carrying(mark);
  }
  return { ...end, stderr, left, leftovers: readdirSync(own) };
}

// A preload under which an asynchronous removal of a Playwright directory writes `begun` and then
// waits, past any call's end.
const heldRemoval = (begun) => `
  import fs from "node:fs";
  const rm = fs.promises.rm;
  fs.promises.rm = async (path, options) => {
    if (String(path).includes("playwright")) {
      fs.writeFileSync(${JSON.stringify(begun)}, "");
      await new Promise((resolve) => setTimeout(resolve, 60_000));
    }
    return rm(path, options);
  };
`;

const signIn = (password) => [
  "--goto", url("/login"),
  "--click", `role=textbox[name="Email"]`, "--type", "someone@example.test",
  "--click", "input[type=password]", "--type", password,
  "--click", `role=button[name="Sign in"]`,
  "--wait", "Signed in",
];

describe("engine-tile", () => {
  test("--help prints the header and exits 0", async (t) => {
    const answer = await call(t, ["--help"]);
    assert.equal(answer.status, 0);
    assert.match(answer.stdout, /^The engine tile of the ui-check skill/);
    for (const word of ["--engine", "--viewport", "--out", "--goto", "--click", "--type", "--press", "--wait", "ENGINE_TILE_LIMIT_MS"]) assert.ok(answer.stdout.includes(word), word);
    assert.equal(answer.stderr, "");
  });

  describe("usage refusals", () => {
    const out = join(tempDir("usage"), "x.png");
    const good = ["--engine", "firefox", "--viewport", "390x844x1,mobile,touch", "--out", out, "--goto", "http://127.0.0.1:1/", "--wait", "x"];
    const without = (flag) => {
      const at = good.indexOf(flag);
      return good.filter((_, index) => index !== at && index !== at + 1);
    };
    const replace = (flag, value) => good.map((each, index) => (good[index - 1] === flag ? value : each));
    const cases = [
      ["chromium", replace("--engine", "chromium"), "engine-tile: --engine chromium is not taken: Chromium tiles are chrome-devtools-axi's"],
      ["another engine", replace("--engine", "safari"), "engine-tile: --engine safari is not firefox or webkit"],
      ["no engine", without("--engine"), "engine-tile: --engine is missing; it is firefox or webkit"],
      ["no viewport", without("--viewport"), "engine-tile: --viewport is missing; it is <width>x<height>x<scale>[,mobile][,touch]"],
      ["a viewport with no scale", replace("--viewport", "390x844"), `engine-tile: --viewport "390x844" is not <width>x<height>x<scale>[,mobile][,touch]`],
      ["a viewport flag twice", replace("--viewport", "390x844x1,mobile,mobile"), `engine-tile: --viewport "390x844x1,mobile,mobile" is not <width>x<height>x<scale>[,mobile][,touch]`],
      ["a viewport out of range", replace("--viewport", "100x844x1"), `engine-tile: --viewport "100x844x1" is out of range: width and height 120 to 7680 pixels, scale 0.5 to 4`],
      ["a scale out of range", replace("--viewport", "390x844x5"), `engine-tile: --viewport "390x844x5" is out of range: width and height 120 to 7680 pixels, scale 0.5 to 4`],
      ["no out", without("--out"), "engine-tile: --out is missing; it is the tile's .png file"],
      ["an out that is not a png", replace("--out", join(tempDir("usage"), "x.jpg")), /^engine-tile: --out .*x\.jpg is not a \.png file\n$/],
      ["no out directory", replace("--out", "/nonexistent-directory/x.png"), "engine-tile: no directory /nonexistent-directory for --out"],
      ["an option given twice", [...good, "--out", out], "engine-tile: --out is given twice"],
      ["a first step that is not a goto", ["--engine", "firefox", "--viewport", "390x844x1", "--out", out, "--click", "a", "--goto", "http://127.0.0.1:1/", "--wait", "x"], "engine-tile: the first step must be a --goto"],
      ["a last step that is not a wait", [...good.slice(0, -2), "--press", "Enter"], "engine-tile: the last step must be a --wait"],
      ["no steps", good.slice(0, 6), "engine-tile: no steps: the first step must be a --goto and the last a --wait"],
      ["a URL off localhost", replace("--goto", "http://example.com/"), "engine-tile: --goto http://example.com/ is off localhost; proto opens only http or https on localhost or 127.0.0.1"],
      ["a string that is not a URL", replace("--goto", "not-a-url"), `engine-tile: --goto "not-a-url" is not a URL; proto opens http or https on localhost or 127.0.0.1`],
      ["an unknown flag", [...good, "--hover", "a"], "engine-tile: unknown flag --hover"],
      ["a stray argument", [...good, "stray"], `engine-tile: unexpected argument "stray"`],
      ["a flag with no value", [...good, "--press"], "engine-tile: --press needs a value"],
      ["a step with an empty value", replace("--wait", ""), "engine-tile: --wait needs a value that is not empty"],
    ];
    for (const [name, args, expected] of cases) {
      test(`${name} exits 2 before any browser starts, with nothing printed`, async (t) => {
        const answer = await call(t, args, { PLAYWRIGHT_BROWSERS_PATH: emptyBrowsers });
        assert.equal(answer.status, 2, answer.stderr);
        assert.equal(answer.stdout, "");
        if (expected instanceof RegExp) assert.match(answer.stderr, expected);
        else assert.equal(answer.stderr, `${expected}\n`);
      });
    }
  });

  describe("a build that is not on the machine", () => {
    for (const engine of engines) {
      test(`${engine}: one line naming the step that installs it, no tile`, async (t) => {
        const file = outFile("x.png");
        const answer = await tile(t, engine, "390x844x1", file, ["--goto", url("/"), "--wait", "layout"], { PLAYWRIGHT_BROWSERS_PATH: emptyBrowsers });
        assert.equal(answer.status, 1, answer.stderr);
        assert.match(answer.stderr, new RegExp(`^engine-tile: ${engine} unavailable: ${engine} [\\d.]+ is not installed \\(no .*\\); run \`proto install\`\\n$`));
        assert.equal(answer.stdout, "");
        assert.equal(existsSync(file), false);
      });
    }
  });

  for (const engine of engines) {
    describe(engine, () => {
      test("a tile at a phone's viewport is 390x844 on a 390 wide layout with a coarse pointer", async (t) => {
        if (!(await has(t, engine))) return;
        const file = outFile("phone.png");
        const answer = await tile(t, engine, "390x844x1,mobile,touch", file, ["--goto", url("/"), "--wait", "layout 390 coarse"]);
        assert.equal(answer.status, 0, answer.stderr);
        assert.equal(answer.stderr, "");
        const version = launchedDriver(engine).version();
        assert.equal(answer.stdout, `${engine} ${version} 390x844x1,mobile,touch: ${file}\n`);
        assert.deepEqual(pngSize(file), { width: 390, height: 844 });
      });

      test("a tile at the design width at 0.75 scale is 1440x810 on a 1920 wide layout", async (t) => {
        if (!(await has(t, engine))) return;
        const file = outFile("desk.png");
        const answer = await tile(t, engine, "1920x1080x0.75", file, ["--goto", url("/"), "--wait", "layout 1920 fine"]);
        assert.equal(answer.status, 0, answer.stderr);
        assert.match(answer.stdout, new RegExp(`^${engine} [\\d.]+ 1920x1080x0\\.75: ${file}\\n$`));
        assert.deepEqual(pngSize(file), { width: 1440, height: 810 });
      });

      test("a dialog is reached by a click and a filter by a click and typing", async (t) => {
        if (!(await has(t, engine))) return;
        const dialog = outFile("dialog.png");
        const first = await tile(t, engine, "390x844x1,mobile,touch", dialog, ["--goto", url("/dialog"), "--click", `role=button[name="Open dialog"]`, "--wait", "Dialog is open"]);
        assert.equal(first.status, 0, first.stderr);
        assert.deepEqual(pngSize(dialog), { width: 390, height: 844 });
        const filter = outFile("filter.png");
        const second = await tile(t, engine, "390x844x1,mobile,touch", filter, ["--goto", url("/filter"), "--click", `role=textbox[name="Filter"]`, "--type", "abc", "--press", "Enter", "--wait", "Filtered: abc"]);
        assert.equal(second.status, 0, second.stderr);
        assert.deepEqual(pngSize(filter), { width: 390, height: 844 });
      });

      test("a click on a selector that matches nothing and a text that never shows fail with their lines, no tile", async (t) => {
        if (!(await has(t, engine))) return;
        const clicked = outFile("click.png");
        const waited = outFile("wait.png");
        const [click, wait] = await Promise.all([
          tile(t, engine, "390x844x1", clicked, ["--goto", url("/never"), "--click", "#nothing", "--wait", "Nothing to see"]),
          tile(t, engine, "390x844x1", waited, ["--goto", url("/never"), "--wait", "never shows"]),
        ]);
        assert.equal(click.status, 1);
        assert.equal(click.stderr, `engine-tile: ${engine} step 2 (--click #nothing): no clickable visible element matches "#nothing" after 10 s\n`);
        assert.equal(wait.status, 1);
        assert.equal(wait.stderr, `engine-tile: ${engine} step 2 (--wait never shows): no visible element contains "never shows" after 15 s\n`);
        assert.equal(existsSync(clicked) || existsSync(waited), false);
      });

      test("a key that is not a key and a page that cannot be reached name their steps", async (t) => {
        if (!(await has(t, engine))) return;
        const key = await tile(t, engine, "390x844x1", outFile("key.png"), ["--goto", url("/"), "--press", "NoSuchKey", "--wait", "layout"]);
        assert.equal(key.status, 1);
        assert.match(key.stderr, new RegExp(`^engine-tile: ${engine} step 2 \\(--press NoSuchKey\\): .*Unknown key.*\\n$`));
        // WebKit takes the whole 30 s to give up on a closed port, so Firefox alone is asked.
        if (engine !== "firefox") return;
        const refused = await tile(t, engine, "390x844x1", outFile("refused.png"), ["--goto", "http://127.0.0.1:1/", "--wait", "x"]);
        assert.equal(refused.status, 1);
        assert.match(refused.stderr, /^engine-tile: firefox step 1 \(--goto http:\/\/127\.0\.0\.1:1\/\): could not load http:\/\/127\.0\.0\.1:1\/: [^\n]+\n$/);
      });

      // Found on Conventioner's Vendors page (T941 ticket 03): a wait on the page's own heading took
      // the tile of "Loading vendors...", so the skill says to wait for text only the loaded state shows.
      test("a wait on a label the page draws while loading takes the loading tile, a wait on text only the loaded page shows the loaded one", async (t) => {
        if (!(await has(t, engine))) return;
        const loading = outFile("loading.png");
        const early = await tile(t, engine, "390x844x1", loading, ["--goto", url("/rows?held"), "--wait", "Vendors list"]);
        assert.equal(early.status, 0, early.stderr);
        assert.deepEqual(pngPixel(loading, 5, 800), [255, 255, 255]);
        const loaded = outFile("loaded.png");
        const late = await tile(t, engine, "390x844x1", loaded, ["--goto", url("/rows"), "--wait", "Vendor rows"]);
        assert.equal(late.status, 0, late.stderr);
        assert.deepEqual(pngPixel(loaded, 5, 800), [204, 0, 0]);
      });

      test("a tile left at --out is gone after a failing call", async (t) => {
        if (!(await has(t, engine))) return;
        const file = outFile("stale.png");
        writeFileSync(file, "an earlier call's tile");
        const answer = await tile(t, engine, "390x844x1", file, ["--goto", url("/"), "--press", "NoSuchKey", "--wait", "layout"]);
        assert.equal(answer.status, 1);
        assert.equal(existsSync(file), false);
        assert.deepEqual(readdirSync(join(file, "..")), []);
      });

      test("a link off localhost is blocked, the other server gets no request, and the note names it", async (t) => {
        if (!(await has(t, engine))) return;
        const before = outsideRequests;
        const link = `http://[::1]:${outside.address().port}/`;
        const file = outFile("leave.png");
        const reached = await tile(t, engine, "390x844x1", file, ["--goto", url("/leave"), "--click", "#out", "--wait", "Leave page"]);
        assert.equal(reached.status, 0, reached.stderr);
        assert.deepEqual(pngSize(file), { width: 390, height: 844 });
        const failed = await tile(t, engine, "390x844x1", outFile("leave2.png"), ["--goto", url("/leave"), "--click", "#out", "--press", "NoSuchKey", "--wait", "Leave page"]);
        assert.equal(failed.status, 1);
        assert.match(failed.stderr, new RegExp(`^engine-tile: ${engine} step 3 \\(--press NoSuchKey\\): [^;\\n]+; blocked a navigation off localhost to ${link.replaceAll(/[.[\]/]/g, "\\$&")}\\n$`));
        await sleep(300);
        assert.equal(outsideRequests, before);
      });

      test("a call past its limit says where it stopped, leaves no tile and no browser process", async (t) => {
        if (!(await has(t, engine))) return;
        const mark = `ENGINE_TILE_MARK_${process.pid}_${engine}`;
        const file = outFile("limit.png");
        // Long enough for a loaded machine to start the browser, short of the wait step's own 15 s.
        const answer = await tile(t, engine, "390x844x1", file, ["--goto", url("/never"), "--wait", "never shows"], { ENGINE_TILE_LIMIT_MS: "10000", [mark]: "1" });
        assert.equal(answer.status, 1);
        assert.equal(answer.stderr, `engine-tile: ${engine} stopped after 10 s at step 2 (--wait never shows)\n`);
        assert.equal(existsSync(file), false);
        let left = carrying(mark);
        for (let tries = 0; left.length && tries < 50; tries++) {
          await sleep(100);
          left = carrying(mark);
        }
        assert.deepEqual(left, []);
      });

      for (const [name, signals, gap] of [["a SIGINT", ["SIGINT"], 0], ["a SIGHUP", ["SIGHUP"], 0], ["a SIGTERM and a second one 50 ms later", ["SIGTERM", "SIGTERM"], 50]]) {
        test(`${name} ends the call with its line, no browser process and no profile left`, async (t) => {
          if (!(await has(t, engine))) return;
          const answer = await signalled(t, engine, signals, gap);
          assert.equal(answer.stderr, `engine-tile: ${engine} stopped by ${signals[0]}\n`);
          assert.equal(answer.status, 1, `ended by ${answer.signal}`);
          assert.deepEqual(answer.left, []);
          assert.deepEqual(answer.leftovers, []);
        });
      }

      test("a SIGINT before the browser's launch has returned ends the call with its line", async (t) => {
        if (!(await has(t, engine))) return;
        const answer = await signalled(t, engine, ["SIGINT"], 0, "spawned");
        assert.equal(answer.stderr, `engine-tile: ${engine} stopped by SIGINT\n`);
        assert.equal(answer.status, 1, `ended by ${answer.signal}`);
        assert.deepEqual(answer.left, []);
        assert.deepEqual(answer.leftovers, []);
      });

      test("a second signal once the browser is gone, its directories still being removed, leaves none behind", async (t) => {
        if (!(await has(t, engine))) return;
        const answer = await signalled(t, engine, ["SIGTERM", "SIGTERM"], 50, "up", { held: true });
        assert.equal(answer.stderr, `engine-tile: ${engine} stopped by SIGTERM\n`);
        assert.equal(answer.status, 1, `ended by ${answer.signal}`);
        assert.deepEqual(answer.left, []);
        assert.deepEqual(answer.leftovers, []);
      });

      test("a SIGTERM as the browser starts and a second one as it is up leaves nothing behind", async (t) => {
        if (!(await has(t, engine))) return;
        const answer = await signalled(t, engine, ["SIGTERM", "SIGTERM"], 50, "early");
        assert.equal(answer.signal, null, `ended by ${answer.signal}`);
        assert.equal(answer.status, 1);
        assert.equal(answer.stderr, `engine-tile: ${engine} stopped by SIGTERM\n`);
        assert.deepEqual(answer.left, []);
        assert.deepEqual(answer.leftovers, []);
      });

      test("a page that redirects off localhost fails the step with the page's address, the other server reached once", async (t) => {
        if (!(await has(t, engine))) return;
        const before = outsideRequests;
        const file = outFile("bounce.png");
        const answer = await tile(t, engine, "390x844x1", file, ["--goto", url("/bounce"), "--wait", "x"]);
        assert.equal(answer.status, 1);
        assert.equal(answer.stderr, `engine-tile: ${engine} step 1 (--goto ${url("/bounce")}): the page left localhost for http://[::1]:${outside.address().port}/\n`);
        assert.equal(existsSync(file), false);
        assert.equal(outsideRequests, before + 1);
      });

      test("a typed text never reaches a failure line", async (t) => {
        if (!(await has(t, engine))) return;
        // 40 s of typing at /slow's 200 ms a key: the limit falls inside it, however slowly a loaded
        // machine starts the browser.
        const secret = "hunter2-".repeat(25);
        const answer = await tile(t, engine, "390x844x1", outFile("typed.png"), ["--goto", url("/slow"), "--click", `role=textbox[name="Notes"]`, "--type", secret, "--wait", "never shows"], { ENGINE_TILE_LIMIT_MS: "10000" });
        assert.equal(answer.status, 1);
        assert.equal(answer.stderr, `engine-tile: ${engine} stopped after 10 s at step 3 (--type (${secret.length} characters))\n`);
        assert.equal(answer.stderr.includes("hunter2"), false);
      });
    });
  }

  test("Firefox reaches the signed-in page by its own sign-in steps", async (t) => {
    if (!(await has(t, "firefox"))) return;
    const file = outFile("account.png");
    const answer = await tile(t, "firefox", "390x844x1,mobile,touch", file, [...signIn("right"), "--goto", url("/account"), "--wait", "Account home"]);
    assert.equal(answer.status, 0, answer.stderr);
    assert.deepEqual(pngSize(file), { width: 390, height: 844 });
  });

  test("WebKit drops the Secure cookie set over http and the line says so, with no typed text in it", async (t) => {
    if (!(await has(t, "webkit"))) return;
    const file = outFile("account.png");
    const answer = await tile(t, "webkit", "390x844x1,mobile,touch", file, [...signIn("right"), "--goto", url("/account"), "--wait", "Account home"]);
    assert.equal(answer.status, 1);
    assert.equal(answer.stderr, "engine-tile: webkit step 9 (--wait Account home): no visible element contains \"Account home\" after 15 s; the browser kept no Secure cookie set over http (session)\n");
    assert.equal(existsSync(file), false);
    assert.equal(answer.stderr.includes("right") || answer.stderr.includes("someone@example"), false);
  });

  test("a call writes only its own tile and makes no other file in its directory", async (t) => {
    if (!(await has(t, "firefox"))) return;
    const file = outFile("only.png");
    mkdirSync(join(file, "..", "kept"));
    const answer = await tile(t, "firefox", "390x844x1", file, ["--goto", url("/"), "--wait", "layout 390 fine"]);
    assert.equal(answer.status, 0, answer.stderr);
    assert.deepEqual(readdirSync(join(file, "..")).sort(), ["kept", "only.png"]);
  });
});

// The skill's side. Its code: the lines of its fenced blocks and its inline spans, those naming the
// command; each runs as written, as a session runs it.
const skillDir = join(repoRoot, "toolkits", "browser", "skills", "ui-check");
const skill = readFileSync(join(skillDir, "SKILL.md"), "utf8");
const skillLines = [
  ...[...skill.matchAll(/^ *```[^\n]*\n([\s\S]*?)^ *```$/gm)].flatMap(([, block]) => block.split("\n").map((line) => line.trim())),
  ...[...skill.replace(/^ *```[^\n]*\n[\s\S]*?^ *```$/gm, "").matchAll(/`([^`\n]+)`/g)].map(([, span]) => span),
].filter((line) => line.includes("engine-tile.mjs"));

const fill = (line, values) => Object.entries(values).reduce((text, [name, value]) => text.replaceAll(`<${name}>`, value), line);

// The line with every placeholder filled, run through bash with CLAUDE_SKILL_DIR as Claude Code
// fills it; `size` is the viewport string, and its width and height name the tile's file.
function runSkillLine(t, line, values) {
  const text = fill(line, values);
  assert.doesNotMatch(text, /<[a-z][a-z -]*>/, `a placeholder is left in: ${text}`);
  for (const flag of text.match(/ --[a-z]+/g) ?? []) ranFlags.add(flag.trim());
  return runScript(t, "bash", ["-c", text], { env: cleanEnvironment({ TMPDIR: tmp, CLAUDE_SKILL_DIR: skillDir }), timeoutMs: 120_000 });
}

const [plainLine, signInLine, ...otherLines] = skillLines;

describe("the lines of the ui-check skill that name engine-tile.mjs", () => {
  test("are the plain line and the sign-in line, each beginning with the command through CLAUDE_SKILL_DIR", () => {
    assert.deepEqual(otherLines, []);
    for (const line of [plainLine, signInLine]) {
      assert.ok(line?.startsWith(`node "\${CLAUDE_SKILL_DIR}/engine-tile.mjs" --engine <engine> --viewport "<size>" --out <run>/<state>-<engine>-<width>x<height>.png --goto `), line);
      assert.ok(line.endsWith(` --wait "<text>"`), line);
    }
    assert.ok(signInLine.includes("<sign-in url>") && signInLine.includes("<signed-in text>"), signInLine);
  });

  for (const engine of engines) {
    test(`${engine}: the plain line writes the tile it names at a phone's size and at the design width at 0.75 scale`, async (t) => {
      if (!(await has(t, engine))) return;
      const run = tempDir("skill-run");
      const base = { run, state: "home", engine, url: url("/") };
      const [phone, desk] = await Promise.all([
        runSkillLine(t, plainLine, { ...base, size: "390x844x1,mobile,touch", width: "390", height: "844", text: "layout 390 coarse" }),
        runSkillLine(t, plainLine, { ...base, size: "1920x1080x0.75", width: "1920", height: "1080", text: "layout 1920 fine" }),
      ]);
      assert.equal(phone.status, 0, phone.stderr);
      assert.equal(desk.status, 0, desk.stderr);
      assert.deepEqual(pngSize(join(run, `home-${engine}-390x844.png`)), { width: 390, height: 844 });
      assert.deepEqual(pngSize(join(run, `home-${engine}-1920x1080.png`)), { width: 1440, height: 810 });
    });

    test(`${engine}: each token figure of the engine tile sentence is ceil(w/28) x ceil(h/28) of the image the command writes at its viewport`, async (t) => {
      if (!(await has(t, engine))) return;
      const sentence = skill.match(/^An engine tile costs a tile at its viewport: ([\d,]+) tokens at `([^`]+)`, ([\d,]+) at `([^`]+)`\.$/m);
      assert.ok(sentence, "the skill has no engine tile sentence");
      const run = tempDir("skill-budget");
      for (const [tokens, size] of [[sentence[1], sentence[2]], [sentence[3], sentence[4]]]) {
        const [width, height] = size.split(",")[0].split("x");
        const answer = await runSkillLine(t, plainLine, { run, state: "budget", engine, url: url("/"), size, width, height, text: "layout" });
        assert.equal(answer.status, 0, answer.stderr);
        const image = pngSize(join(run, `budget-${engine}-${width}x${height}.png`));
        assert.equal(Number(tokens.replaceAll(",", "")), Math.ceil(image.width / 28) * Math.ceil(image.height / 28), `${size}: ${image.width}x${image.height}`);
      }
    });
  }

  test("the sign-in line reaches the signed-in page in Firefox, and WebKit's line names the Secure cookie it refused", async (t) => {
    const values = {
      run: tempDir("skill-sign-in"), state: "account", url: url("/account"), "sign-in url": url("/login"),
      size: "390x844x1,mobile,touch", width: "390", height: "844", email: "someone@example.test", password: "right", "signed-in text": "Signed in", text: "Account home",
    };
    const wanted = [];
    for (const engine of engines) if (await has(t, engine)) wanted.push(engine);
    const answers = await Promise.all(wanted.map((engine) => runSkillLine(t, signInLine, { ...values, engine })));
    wanted.forEach((engine, index) => {
      const { status, stderr } = answers[index];
      const file = join(values.run, `account-${engine}-390x844.png`);
      if (engine === "firefox") {
        assert.equal(status, 0, stderr);
        assert.deepEqual(pngSize(file), { width: 390, height: 844 });
      } else {
        assert.equal(status, 1);
        assert.match(stderr, /^engine-tile: webkit step \d+ \(--wait Account home\): [^\n;]+; the browser kept no Secure cookie set over http \(session\)\n$/);
        assert.equal(stderr.includes("right"), false);
        assert.equal(existsSync(file), false);
      }
    });
  });

  // Last in the file: by now every flag the file ran is in `ranFlags`.
  test("the skill names no flag of the command that this file has not run", async (t) => {
    // Some flags are run only with an engine, so a machine with neither cannot judge.
    const states = await Promise.all(engines.map((engine) => launchedDriver(engine, { headless: true }).available()));
    if (!states.some((state) => state.available)) return lacking(t, "no engine is available to run the command's flags");
    const part = skill.match(/^Firefox and WebKit, after[\s\S]*?\n\nInteraction cells/m)?.[0] ?? "";
    const named = new Set([...part.matchAll(/--[a-z]+/g)].map(([flag]) => flag));
    assert.deepEqual([...named].sort(), ["--click", "--engine", "--goto", "--out", "--press", "--type", "--viewport", "--wait"]);
    for (const flag of named) assert.ok(ranFlags.has(flag), `${flag} is named by the skill and never run by this file`);
  });
});
