// The learning-media toolkit's review page: `media review` starting, reusing and stopping the
// piece's server, its token, the paths it serves and refuses and `Range`, the notes saved, sent in
// batches and kept across a restart, `media notes` and `--wait`, the server's ends (stop, export,
// idle), "Mark" mode's element and text notes on a quiz in headless Chromium, and a video's panel:
// its draft render in a <video>, its scenes seeking on a click, and T or "Note at this moment"
// making a time note with the scene, the video's currentTime set by the test rather than played.
// Each test drives scripts/media as a child process on a temporary media home and talks to the
// server over HTTP as the page does; every server a test starts is ended by ownedPid.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { spawn, spawnSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { createRequire } from "node:module";
import { join, relative } from "node:path";
import { after, before, describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { owned, ownedPid } from "./helpers/process.mjs";

const toolkit = join(repoRoot, "toolkits", "learning-media");
const script = join(toolkit, "scripts", "media");
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

// A missing engine skips its cases with the reason, and fails them in CI, where every engine runs.
function lacking(t, reason) {
  if (process.env.CI === "true") assert.fail(`in CI every engine runs, but ${reason}`);
  t.skip(reason);
}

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

const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_") && !name.startsWith("LEARNING_MEDIA_")));
const envOf = (home, env = {}) => ({ ...gitEnv, LEARNING_MEDIA_HOME: home, ...env });
function media(home, args, env) {
  const result = spawnSync(process.execPath, [script, ...args], { encoding: "utf8", env: envOf(home, env) });
  return { code: result.status, out: result.stdout, err: result.stderr };
}

// A media command left running (media notes --wait): its output once it exits.
function mediaRunning(t, home, args, env) {
  const child = owned(t, spawn(process.execPath, [script, ...args], { env: envOf(home, env), stdio: ["ignore", "pipe", "pipe"] }));
  let out = "";
  let err = "";
  child.stdout.on("data", (chunk) => (out += chunk));
  child.stderr.on("data", (chunk) => (err += chunk));
  const done = new Promise((resolve) => child.on("close", (code) => resolve({ code, out, err })));
  return { child, done };
}

const planets = () => ({
  format: 1,
  title: "Planets",
  description: "Five minutes on the planets.",
  shuffle: { questions: false, options: false },
  questions: [
    { id: "largest", type: "single", prompt: "Which planet is largest?", options: ["Mercury", "Jupiter", "Mars"], answer: 1, explanation: "Jupiter holds more mass than every other planet together." },
    { id: "venus", type: "truefalse", prompt: "Venus is hotter than Mercury.", answer: true, explanation: "Its thick air traps the heat." },
  ],
});

const piecePaths = (home) => {
  const dir = join(home, "quizzes", "planets");
  return { dir, json: join(dir, "piece.json"), outline: join(dir, "outline.md"), draft: join(dir, "draft", "quiz.json"), work: join(dir, "work"), review: join(dir, "work", "review.json"), round: (n) => join(dir, "rounds", String(n)) };
};

// One media home whose quiz/planets has a passing check of round 1 and the agent's look written,
// made once through media check (which takes the quiz in Chromium), and copied for each test.
let checkedHome;
before(() => {
  if (chromiumMissing) return;
  const home = tempDir("media-review-base");
  const p = piecePaths(home);
  assert.equal(media(home, ["new", "quiz", "planets"]).code, 0);
  writeFileSync(join(p.dir, "brief.md"), "# The quiz's brief\n\nThe planets.\n");
  writeFileSync(p.outline, "1. The largest planet.\n2. Venus's heat.\n");
  assert.equal(media(home, ["approve", "quiz/planets"]).code, 0);
  writeFileSync(p.draft, `${JSON.stringify(planets(), null, 2)}\n`);
  const checked = media(home, ["check", "quiz/planets"]);
  assert.equal(checked.code, 0, checked.out + checked.err);
  const checkMd = join(p.round(1), "check.md");
  writeFileSync(checkMd, readFileSync(checkMd, "utf8").replace("(not written yet)", "Each screen reads well."));
  checkedHome = home;
});

// A copy of the checked home for one test: { home, p }, or null when the test skipped.
function checkedPiece(t) {
  if (chromiumMissing) {
    lacking(t, chromiumMissing);
    return null;
  }
  const home = tempDir("media-review");
  cpSync(checkedHome, home, { recursive: true });
  return { home, p: piecePaths(home) };
}

const urlLine = /^media: review page for quiz\/planets, round 1: (http:\/\/127\.0\.0\.1:(\d+)\/([0-9a-f]{32})\/)\n$/;

// media review --no-open, its server owned by the test: { url, port, token, record }.
function review(t, home, env) {
  const started = media(home, ["review", "quiz/planets", "--no-open"], env);
  assert.equal(started.code, 0, started.out + started.err);
  const match = started.out.match(urlLine);
  assert.ok(match, `media review printed ${JSON.stringify(started.out)}`);
  const record = JSON.parse(readFileSync(piecePaths(home).review, "utf8"));
  ownedPid(t, record.pid);
  return { url: match[1], port: Number(match[2]), token: match[3], record, err: started.err };
}

// An HTTP request sent as written, the path unnormalized: { status, headers, body }.
function raw(port, path, { method = "GET", headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = request({ host: "127.0.0.1", port, path, method, headers }, (res) => {
      const chunks = [];
      res.on("data", (chunk) => chunks.push(chunk));
      res.on("end", () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }));
    });
    req.on("error", reject);
    if (body !== undefined) req.write(body);
    req.end();
  });
}

// The page's own calls: JSON in, JSON out.
async function api(server, method, path, body) {
  const res = await raw(server.port, `/${server.token}/api/${path}`, {
    method,
    headers: body === undefined ? {} : { "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = res.body.toString("utf8");
  return { status: res.status, json: text.startsWith("{") || text.startsWith("[") ? JSON.parse(text) : text };
}

const runs = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === "EPERM";
  }
};
async function gone(pid, seconds = 10) {
  for (let waited = 0; waited < seconds * 1000; waited += 100) {
    if (!runs(pid)) return true;
    await sleep(100);
  }
  return false;
}

// Every file under `dir` and its hash, so a refused request is seen to write nothing.
function snapshot(dir) {
  const files = {};
  const walk = (at) => {
    for (const entry of readdirSync(at, { withFileTypes: true })) {
      const path = join(at, entry.name);
      if (entry.isDirectory()) walk(path);
      else files[relative(dir, path)] = sha256(readFileSync(path));
    }
  };
  walk(dir);
  return files;
}

const notesOf = (p, n = 1) => JSON.parse(readFileSync(join(p.round(n), "notes.json"), "utf8")).notes;
const status = (home) => media(home, ["status", "quiz/planets"]).out;

describe("media review", () => {
  test("refuses without a passing check of the current draft, without the look, or with a changed outline, and starts nothing", (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const refused = (expected) => {
      const result = media(home, ["review", "quiz/planets", "--no-open"]);
      assert.deepEqual([result.code, result.out, result.err], [1, "", `${expected}\n`]);
      assert.ok(!existsSync(p.review), "a refused review wrote work/review.json");
    };
    const draft = readFileSync(p.draft);
    writeFileSync(p.draft, JSON.stringify({ ...planets(), title: "Changed" }));
    refused("media: the current draft of quiz/planets has no passing check in round 1; run media check first");
    writeFileSync(p.draft, draft);

    const checkJson = join(p.round(1), "check.json");
    const check = readFileSync(checkJson);
    writeFileSync(checkJson, JSON.stringify({ ...JSON.parse(check), passed: false }));
    refused("media: the current draft of quiz/planets has no passing check in round 1; run media check first");
    writeFileSync(checkJson, check);

    const checkMd = join(p.round(1), "check.md");
    const look = readFileSync(checkMd, "utf8");
    writeFileSync(checkMd, look.replace("Each screen reads well.", "(not written yet)"));
    refused("media: write your look into rounds/1/check.md before media review");
    writeFileSync(checkMd, look);

    const outline = readFileSync(p.outline);
    writeFileSync(p.outline, "1. Something else.\n");
    refused("media: the outline of quiz/planets changed since its approval; Daniel approves it again (media approve)");
    writeFileSync(p.outline, outline);

    const usage = media(home, ["review", "quiz/planets", "--stop", "--no-open"]);
    assert.deepEqual([usage.code, usage.out], [2, ""]);
    assert.match(usage.err, /^media: .+; media --help shows the usage\n$/);
    assert.equal(status(home), "quiz/planets, round 1: next: media review\n");
  });

  test("starts the server detached on 127.0.0.1, records it, reuses it, and --stop ends it", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const first = review(t, home);
    assert.equal(first.err, "");
    assert.deepEqual(Object.keys(first.record).sort(), ["pid", "port", "round", "start", "token"]);
    assert.deepEqual([first.record.port, first.record.token, first.record.round], [first.port, first.token, 1]);
    assert.ok(runs(first.record.pid), "the server does not run after media review exits");
    assert.equal(status(home), "quiz/planets, round 1: next: Daniel's markup (media notes --wait)\n");

    const page = await raw(first.port, `/${first.token}/`);
    assert.equal(page.status, 200);
    assert.match(page.headers["content-type"], /^text\/html/);
    assert.match(page.body.toString(), /<iframe/);
    const info = await api(first, "GET", "info");
    assert.equal(info.status, 200);
    assert.deepEqual(info.json, { piece: "quiz/planets", round: 1, kind: "quiz", title: "Planets", frame: "view/quiz.html", pid: first.record.pid });
    const frame = await raw(first.port, `/${first.token}/view/quiz.html`);
    assert.equal(frame.status, 200);
    assert.match(frame.body.toString(), /<title>Planets<\/title>/);

    const again = review(t, home);
    assert.equal(again.url, first.url, "a second media review did not reuse the running server");
    assert.equal(again.record.pid, first.record.pid);

    const stopped = media(home, ["review", "quiz/planets", "--stop"]);
    assert.deepEqual([stopped.code, stopped.out, stopped.err], [0, "media: ended the review server of quiz/planets\n", ""]);
    assert.ok(await gone(first.record.pid, 1), "the server still runs after --stop");
    assert.equal(status(home), "quiz/planets, round 1: next: media export, on Daniel's word\n");
    const none = media(home, ["review", "quiz/planets", "--stop"]);
    assert.deepEqual([none.code, none.out, none.err], [0, "media: no review server runs for quiz/planets\n", ""]);

    // A record whose server is gone starts a new server, with a new token.
    const fresh = review(t, home);
    assert.notEqual(fresh.token, first.token);
    assert.notEqual(fresh.record.pid, first.record.pid);
    assert.ok(existsSync(join(p.work, "review.log")), "the server's log is not in work/review.log");
  });

  test("leaves a process that is not its server alone, though work/review.json names its pid", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const other = owned(t, spawn(process.execPath, ["-e", "setInterval(() => {}, 1000)"], { stdio: "ignore" }));
    mkdirSync(p.work, { recursive: true });
    writeFileSync(p.review, JSON.stringify({ pid: other.pid, start: "1", port: 1, token: "0".repeat(32), round: 1 }));
    assert.equal(status(home), "quiz/planets, round 1: next: media export, on Daniel's word\n", "media status takes the other process for the server");
    const stopped = media(home, ["review", "quiz/planets", "--stop"]);
    assert.deepEqual([stopped.code, stopped.out], [0, "media: no review server runs for quiz/planets\n"]);
    const fresh = review(t, home);
    assert.notEqual(fresh.record.pid, other.pid);
    assert.ok(runs(other.pid), "media review ended a process that was not its server");
  });

  test("opens the URL with xdg-open on Linux or open on macOS, and still prints it", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const bin = tempDir("media-opener");
    const opened = join(bin, "opened");
    for (const name of ["xdg-open", "open"]) {
      writeFileSync(join(bin, name), `#!/bin/sh\nprintf '%s %s\\n' "${name}" "$*" >> '${opened}'\n`);
      chmodSync(join(bin, name), 0o755);
    }
    const started = media(home, ["review", "quiz/planets"], { PATH: `${bin}:${process.env.PATH}` });
    assert.equal(started.code, 0, started.err);
    const url = started.out.match(urlLine)?.[1];
    assert.ok(url, started.out);
    ownedPid(t, JSON.parse(readFileSync(p.review, "utf8")).pid);
    for (let waited = 0; !existsSync(opened) && waited < 5000; waited += 50) await sleep(50);
    assert.equal(readFileSync(opened, "utf8"), `${process.platform === "darwin" ? "open" : "xdg-open"} ${url}\n`);

    const noOpener = media(home, ["review", "quiz/planets"], { PATH: tempDir("media-no-opener") });
    assert.equal(noOpener.code, 0);
    assert.equal(noOpener.out, `media: review page for quiz/planets, round 1: ${url}\n`);
    assert.match(noOpener.err, /^media: could not open the review page \(.+\); open the URL yourself\n$/);
  });
});

describe("the review server's paths", () => {
  test("refuses a request with no token or a wrong one (403) and a path leaving the piece (404), and writes nothing", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    symlinkSync(join(home, "quizzes", "planets", "brief.md"), join(p.dir, "draft", "brief-link.md"));
    writeFileSync(join(p.dir, "secret.txt"), "not served");
    const before = snapshot(p.dir);
    const wrong = "f".repeat(32) === server.token ? "e".repeat(32) : "f".repeat(32);
    const note = JSON.stringify({ anchor: null, text: "x" });
    const json = { "content-type": "application/json" };
    for (const [path, method, expected] of [
      ["/", "GET", 403],
      ["/api/info", "GET", 403],
      [`/${wrong}/`, "GET", 403],
      [`/${wrong}/api/notes`, "POST", 403],
      [`/${wrong}/api/send`, "POST", 403],
      [`/${server.token.slice(0, 31)}/`, "GET", 403],
      [`/${server.token.toUpperCase()}/`, "GET", 403],
      [`/${server.token}/draft/../secret.txt`, "GET", 404],
      [`/${server.token}/draft/%2e%2e/secret.txt`, "GET", 404],
      [`/${server.token}/draft/..%2fsecret.txt`, "GET", 404],
      [`/${server.token}/draft/..%5csecret.txt`, "GET", 404],
      [`/${server.token}/draft/%00`, "GET", 404],
      [`/${server.token}/draft//quiz.json`, "GET", 404],
      [`/${server.token}/draft/brief-link.md`, "GET", 404],
      [`/${server.token}/draft/`, "GET", 404],
      [`/${server.token}/draft/%E0%A4%A`, "GET", 404],
      [`/${server.token}/page/../../../../etc/passwd`, "GET", 404],
      [`/${server.token}/page/review.html`, "GET", 404],
      [`/${server.token}/view/../piece.json`, "GET", 404],
      [`/${server.token}/piece.json`, "GET", 404],
      [`/${server.token}/api/notes/../../secret.txt`, "GET", 404],
      [`/${server.token}/constructor`, "GET", 404],
      [`/${server.token}/toString`, "GET", 404],
      [`/${server.token}/__proto__`, "GET", 404],
    ]) {
      const res = await raw(server.port, path, { method, headers: method === "POST" ? json : {}, body: method === "POST" ? note : undefined });
      assert.equal(res.status, expected, `${method} ${path} got ${res.status}`);
      assert.ok(!res.body.toString().includes("not served"), `${method} ${path} served the file outside the draft`);
    }
    assert.deepEqual(snapshot(p.dir), before, "a refused request changed a file of the piece");
    assert.ok(!existsSync(join(p.round(1), "notes.json")));
    // The draft's own files are served, with nosniff and no caching.
    const draft = await raw(server.port, `/${server.token}/draft/quiz.json`);
    assert.equal(draft.status, 200);
    assert.deepEqual(draft.body, readFileSync(p.draft));
    assert.equal(draft.headers["x-content-type-options"], "nosniff");
    assert.equal(draft.headers["cache-control"], "no-store");
  });

  test("answers Range requests with 206 and the bytes asked for, and 416 for a range past the end", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    const bytes = readFileSync(p.draft);
    const path = `/${server.token}/draft/quiz.json`;
    const whole = await raw(server.port, path);
    assert.equal(whole.headers["accept-ranges"], "bytes");
    assert.equal(Number(whole.headers["content-length"]), bytes.length);
    for (const [range, start, end] of [["bytes=0-9", 0, 9], ["bytes=5-", 5, bytes.length - 1], ["bytes=-5", bytes.length - 5, bytes.length - 1], [`bytes=10-${bytes.length + 100}`, 10, bytes.length - 1]]) {
      const res = await raw(server.port, path, { headers: { range } });
      assert.equal(res.status, 206, range);
      assert.equal(res.headers["content-range"], `bytes ${start}-${end}/${bytes.length}`, range);
      assert.deepEqual(res.body, bytes.subarray(start, end + 1), range);
    }
    for (const range of [`bytes=${bytes.length}-`, `bytes=${bytes.length + 5}-${bytes.length + 9}`]) {
      const res = await raw(server.port, path, { headers: { range } });
      assert.equal(res.status, 416, range);
      assert.equal(res.headers["content-range"], `bytes */${bytes.length}`, range);
    }
    const head = await raw(server.port, path, { method: "HEAD" });
    assert.deepEqual([head.status, Number(head.headers["content-length"]), head.body.length], [200, bytes.length, 0]);
    const post = await raw(server.port, path, { method: "POST" });
    assert.equal(post.status, 405);
  });
});

describe("the notes", () => {
  const element = { kind: "element", selector: "section[data-question-id=\"largest\"] > h2.prompt", text: "Which planet is largest?", question_id: "largest" };

  test("are saved as added, unsent, edited or removed until sent, and \"Send notes\" sends every unsent note as one batch", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    assert.deepEqual((await api(server, "GET", "notes")).json, { notes: [] });

    const one = await api(server, "POST", "notes", { anchor: element, text: "Name the planet in the prompt." });
    assert.equal(one.status, 201);
    assert.equal(one.json.id, "n1-1");
    assert.deepEqual({ ...one.json, at: undefined }, { id: "n1-1", at: undefined, round: 1, anchor: element, text: "Name the planet in the prompt.", sent: false, batch: null });
    assert.ok(Math.abs(Date.parse(one.json.at) - Date.now()) < 60_000);
    assert.deepEqual(notesOf(p), [one.json], "the note is not in notes.json as soon as it is added");
    const two = await api(server, "POST", "notes", { anchor: { kind: "text", quote: "thick air" }, text: "Say which gas." });
    const three = await api(server, "POST", "notes", { anchor: null, text: "Too short overall." });
    assert.deepEqual([two.json.id, three.json.id], ["n1-2", "n1-3"]);

    const edited = await api(server, "PUT", "notes/n1-3", { anchor: null, text: "Add a third question." });
    assert.deepEqual([edited.status, edited.json.text], [200, "Add a third question."]);
    assert.equal((await api(server, "DELETE", "notes/n1-2")).status, 204);
    assert.deepEqual(notesOf(p).map((note) => [note.id, note.text]), [["n1-1", "Name the planet in the prompt."], ["n1-3", "Add a third question."]]);
    assert.equal((await api(server, "PUT", "notes/n1-9", { anchor: null, text: "x" })).status, 404);

    const md = () => readFileSync(join(p.round(1), "notes.md"), "utf8");
    assert.equal(md(), "# Notes on quiz/planets, round 1\n\n## Not sent yet\n\n- n1-1 at section[data-question-id=\"largest\"] > h2.prompt (\"Which planet is largest?\"): Name the planet in the prompt.\n- n1-3: Add a third question.\n");

    const sent = await api(server, "POST", "send");
    assert.deepEqual([sent.status, sent.json], [200, { batch: 1, sent: ["n1-1", "n1-3"] }]);
    assert.deepEqual(notesOf(p).map((note) => [note.id, note.sent, note.batch]), [["n1-1", true, 1], ["n1-3", true, 1]]);
    assert.equal((await api(server, "POST", "send")).status, 409, "a send with no unsent note made a batch");
    assert.equal((await api(server, "PUT", "notes/n1-1", { anchor: null, text: "changed" })).status, 409, "a sent note was edited");
    assert.equal((await api(server, "DELETE", "notes/n1-1")).status, 409, "a sent note was removed");
    assert.equal(status(home), "quiz/planets, round 1: next: revise, answer each note in rounds/1/revision.md, then media check\n");

    const four = await api(server, "POST", "notes", { anchor: null, text: "One more." });
    assert.equal(four.json.id, "n1-4", "an id was used again");
    assert.deepEqual((await api(server, "POST", "send")).json, { batch: 2, sent: ["n1-4"] });
    assert.equal(md(), "# Notes on quiz/planets, round 1\n\n## Batch 1\n\n- n1-1 at section[data-question-id=\"largest\"] > h2.prompt (\"Which planet is largest?\"): Name the planet in the prompt.\n- n1-3: Add a third question.\n\n## Batch 2\n\n- n1-4: One more.\n");
    assert.deepEqual(readdirSync(p.round(1)).filter((name) => name.startsWith(".")), [], "a temporary file was left in rounds/1/");
  });

  test("refuses a note whose text or anchor is wrong, and a body over 1 MB, writing nothing", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    for (const body of [
      { anchor: null, text: "" },
      { anchor: null, text: "   " },
      { anchor: null, text: "x".repeat(4001) },
      { anchor: null },
      { text: "no anchor key" },
      { anchor: null, text: "x", extra: 1 },
      { anchor: { kind: "element", selector: "h2" }, text: "x" },
      { anchor: { kind: "element", selector: "h2", text: "t", question_id: 3 }, text: "x" },
      { anchor: { kind: "element", selector: "h2", text: "x".repeat(201) }, text: "x" },
      { anchor: { kind: "text", quote: "" }, text: "x" },
      { anchor: { kind: "text", quote: "q", selector: "h2" }, text: "x" },
      { anchor: { kind: "time", seconds: -1, stamp: "0:00", scene: "" }, text: "x" },
      { anchor: { kind: "place" }, text: "x" },
      [],
    ]) {
      const res = await api(server, "POST", "notes", body);
      assert.equal(res.status, 400, `${JSON.stringify(body).slice(0, 80)} got ${res.status}`);
    }
    const notJson = await raw(server.port, `/${server.token}/api/notes`, { method: "POST", headers: { "content-type": "application/json" }, body: "{" });
    assert.equal(notJson.status, 400);
    const big = await raw(server.port, `/${server.token}/api/notes`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ anchor: null, text: "x".repeat(1024 * 1024) }) }).catch((error) => ({ status: error.code }));
    assert.ok([413, "ECONNRESET", "EPIPE"].includes(big.status), `a body over 1 MB got ${big.status}`);
    assert.ok(!existsSync(join(p.round(1), "notes.json")), "a refused note wrote notes.json");
    assert.ok(runs(server.record.pid), "a refused note ended the server");
    const fine = await api(server, "POST", "notes", { anchor: { kind: "time", seconds: 7.5, stamp: "0:07", scene: "Theorem" }, text: "x".repeat(4000) });
    assert.equal(fine.status, 201, "a note of 4,000 characters was refused");
  });

  test("keep an unsent note across a stop and a start of the server", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const first = review(t, home);
    const added = await api(first, "POST", "notes", { anchor: null, text: "Kept." });
    assert.equal(media(home, ["review", "quiz/planets", "--stop"]).code, 0);
    assert.ok(await gone(first.record.pid, 1));
    const second = review(t, home);
    assert.deepEqual((await api(second, "GET", "notes")).json, { notes: [added.json] });
    assert.deepEqual(notesOf(p), [added.json]);
    assert.equal(media(home, ["notes", "quiz/planets"]).out, "media: no note of round 1 of quiz/planets is sent yet\n");
  });

  test("media notes prints each sent note in its line form, and --round picks the round", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home } = piece;
    const server = review(t, home);
    await api(server, "POST", "notes", { anchor: null, text: "Too short\n  overall." });
    await api(server, "POST", "notes", { anchor: element, text: "Name it." });
    await api(server, "POST", "notes", { anchor: { kind: "text", quote: "thick\nair" }, text: "Which gas?" });
    await api(server, "POST", "notes", { anchor: { kind: "time", seconds: 7.2, stamp: "0:07", scene: "Theorem" }, text: "Slower." });
    await api(server, "POST", "notes", { anchor: { kind: "element", selector: "div.bar", text: "" }, text: "Thinner." });
    await api(server, "POST", "send");
    await api(server, "POST", "notes", { anchor: null, text: "Not sent." });
    const lines = [
      "- n1-1: Too short overall.",
      "- n1-2 at section[data-question-id=\"largest\"] > h2.prompt (\"Which planet is largest?\"): Name it.",
      "- n1-3 on \"thick air\": Which gas?",
      "- n1-4 [0:07] Theorem: Slower.",
      "- n1-5 at div.bar: Thinner.",
    ];
    const printed = media(home, ["notes", "quiz/planets"]);
    assert.deepEqual([printed.code, printed.out, printed.err], [0, `${lines.join("\n")}\n`, ""]);
    assert.equal(media(home, ["notes", "quiz/planets", "--round", "1"]).out, `${lines.join("\n")}\n`);
    assert.equal(media(home, ["notes", "quiz/planets", "--round", "2"]).out, "media: no note of round 2 of quiz/planets is sent yet\n");
    for (const round of ["0", "x", "1.5"]) {
      const bad = media(home, ["notes", "quiz/planets", "--round", round]);
      assert.deepEqual([bad.code, bad.out], [2, ""], `--round ${round}`);
      assert.match(bad.err, /; media --help shows the usage\n$/);
    }
  });
});

describe("media notes --wait", () => {
  test("ends on a new batch and prints it, and a batch sent while none waited ends the next wait at once", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home } = piece;
    const server = review(t, home);
    await api(server, "POST", "notes", { anchor: null, text: "First." });
    await api(server, "POST", "send");
    assert.equal(media(home, ["notes", "quiz/planets"]).out, "- n1-1: First.\n");

    const waiting = mediaRunning(t, home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "30" });
    await sleep(500);
    assert.equal(waiting.child.exitCode, null, "--wait ended on a batch it had already printed");
    await api(server, "POST", "notes", { anchor: null, text: "Second." });
    await api(server, "POST", "send");
    const ended = await waiting.done;
    assert.deepEqual([ended.code, ended.out, ended.err], [0, "media: a new batch of notes on quiz/planets, round 1:\n- n1-2: Second.\n", ""]);

    // Sent while no wait ran: the next wait prints it without waiting.
    await api(server, "POST", "notes", { anchor: null, text: "Third." });
    await api(server, "POST", "send");
    const next = media(home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "30" });
    assert.deepEqual([next.code, next.out], [0, "media: a new batch of notes on quiz/planets, round 1:\n- n1-3: Third.\n"]);
  });

  test("keeps each round's mark of what it printed, so reading an earlier round with --round never brings a printed batch back", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const first = review(t, home);
    await api(first, "POST", "notes", { anchor: null, text: "First." });
    await api(first, "POST", "send");
    assert.equal(media(home, ["notes", "quiz/planets"]).out, "- n1-1: First.\n");
    assert.equal(media(home, ["review", "quiz/planets", "--stop"]).code, 0);
    writeFileSync(join(p.round(1), "revision.md"), "- n1-1: done\n");
    writeFileSync(p.draft, `${JSON.stringify({ ...planets(), title: "The planets, revised" }, null, 2)}\n`);
    const checked = media(home, ["check", "quiz/planets"]);
    assert.equal(checked.code, 0, checked.out + checked.err);
    const checkMd = join(p.round(2), "check.md");
    writeFileSync(checkMd, readFileSync(checkMd, "utf8").replace("(not written yet)", "Each screen reads well."));
    const started = media(home, ["review", "quiz/planets", "--no-open"]);
    assert.equal(started.code, 0, started.out + started.err);
    const [, port, token] = started.out.match(/:(\d+)\/([0-9a-f]{32})\/\n$/);
    ownedPid(t, JSON.parse(readFileSync(p.review, "utf8")).pid);
    const second = { port: Number(port), token };
    await api(second, "POST", "notes", { anchor: null, text: "Second." });
    await api(second, "POST", "send");
    assert.equal(media(home, ["notes", "quiz/planets"]).out, "- n2-1: Second.\n");

    assert.equal(media(home, ["notes", "quiz/planets", "--round", "1"]).out, "- n1-1: First.\n");
    const ended = media(home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "1" });
    assert.deepEqual([ended.code, ended.out], [0, "media: no new batch of notes on quiz/planets in 1 second; run media notes --wait again\n"]);
  });

  test("ends when the review server ends, saying so", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home } = piece;
    const none = media(home, ["notes", "quiz/planets", "--wait"]);
    assert.deepEqual([none.code, none.out], [0, "media: no review server runs for quiz/planets; media review starts one\n"]);
    review(t, home);
    const waiting = mediaRunning(t, home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "30" });
    await sleep(300);
    assert.equal(media(home, ["review", "quiz/planets", "--stop"]).code, 0);
    const ended = await waiting.done;
    assert.deepEqual([ended.code, ended.out, ended.err], [0, "media: the review server of quiz/planets ended with no new batch of notes; media review starts it again\n", ""]);
  });

  test("ends after the limit its header documents, saying so", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home } = piece;
    review(t, home);
    const header = readFileSync(script, "utf8");
    assert.match(header, /^\/\/ .*LEARNING_MEDIA_NOTES_WAIT_SECONDS/m);
    const started = Date.now();
    const ended = media(home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "1" });
    assert.deepEqual([ended.code, ended.out, ended.err], [0, "media: no new batch of notes on quiz/planets in 1 second; run media notes --wait again\n", ""]);
    assert.ok(Date.now() - started >= 1000, "--wait ended before its limit");
    const bad = media(home, ["notes", "quiz/planets", "--wait"], { LEARNING_MEDIA_NOTES_WAIT_SECONDS: "soon" });
    assert.equal(bad.code, 2);
  });
});

describe("the review server's end", () => {
  test("comes after the idle limit its header documents, each request putting it off", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home } = piece;
    assert.match(readFileSync(script, "utf8"), /^\/\/ .*LEARNING_MEDIA_REVIEW_IDLE_SECONDS/m);
    const server = review(t, home, { LEARNING_MEDIA_REVIEW_IDLE_SECONDS: "2" });
    for (let i = 0; i < 4; i += 1) {
      await sleep(1000);
      assert.equal((await api(server, "GET", "notes")).status, 200, `the server ended ${i + 1} s in, though asked each second`);
    }
    assert.ok(await gone(server.record.pid, 10), "the server still runs after its idle limit");
    assert.equal(status(home), "quiz/planets, round 1: next: media export, on Daniel's word\n");
  });

  test("comes with media export", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    const exported = media(home, ["export", "quiz/planets"]);
    assert.deepEqual([exported.code, exported.out, exported.err], [0, `${join(p.dir, "export", "planets.html")}\n`, ""]);
    assert.ok(!runs(server.record.pid), "the review server still runs after media export");
    assert.ok(statSync(p.review).isFile(), "media export removed the review's record");
  });
});

describe("the review page in Chromium", () => {
  let browser;
  before(async () => {
    if (!chromiumMissing) browser = await playwright.chromium.launch({ headless: true });
  });
  after(async () => {
    await browser?.close();
  });

  test("Mark mode makes an element note with its selector, text and question id, and a selection a note quoting it, never changing the draft", async (t) => {
    const piece = checkedPiece(t);
    if (!piece) return;
    const { home, p } = piece;
    const server = review(t, home);
    const draftBefore = sha256(readFileSync(p.draft));
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    t.after(() => context.close());
    const origin = `http://127.0.0.1:${server.port}/`;
    await context.route((url) => !url.href.startsWith(origin), (route) => route.abort());
    const page = await context.newPage();
    page.setDefaultTimeout(5000);
    const errors = [];
    page.on("console", (message) => {
      if (message.type() === "error") errors.push(message.text());
    });
    page.on("pageerror", (error) => errors.push(error.message));
    await page.goto(server.url);
    const frame = page.frameLocator("#draft");
    const button = (name) => page.getByRole("button", { name, exact: true });

    // Out of Mark mode the quiz works as itself.
    await frame.getByRole("button", { name: "Start", exact: true }).click();
    await frame.locator("h2.prompt").waitFor();
    await button("Mark").click();
    assert.equal(await button("Mark").getAttribute("aria-pressed"), "true");

    // A click on an option's label makes a note on it, and picks nothing.
    await frame.getByText("Jupiter", { exact: true }).click();
    assert.equal(await frame.locator("button.choice[aria-pressed=\"true\"]").count(), 0, "a click in Mark mode picked an option");
    await page.getByLabel("Note").fill("Bold the right answer.");
    await button("Add note").click();
    await page.locator("#unsent li").first().waitFor();

    await frame.locator("h2.prompt").click();
    await page.getByLabel("Note").fill("Name the planet in the prompt.");
    await button("Add note").click();
    await page.locator("#unsent li").nth(1).waitFor();

    // A selection dragged across the prompt makes a note quoting it.
    const box = await frame.locator("h2.prompt").boundingBox();
    await page.mouse.move(box.x + 2, box.y + box.height / 2);
    await page.mouse.down();
    await page.mouse.move(box.x + box.width * 0.6, box.y + box.height / 2, { steps: 5 });
    await page.mouse.up();
    const selected = await frame.locator("body").evaluate(() => document.getSelection().toString());
    assert.ok(selected.length > 3, `the drag selected ${JSON.stringify(selected)}`);
    await page.getByLabel("Note").fill("Shorter.");
    await button("Add note").click();
    await page.locator("#unsent li").nth(2).waitFor();

    // A note with no anchor.
    await page.getByLabel("Note").fill("Too short overall.");
    await button("Add note").click();
    await page.locator("#unsent li").nth(3).waitFor();

    const notes = notesOf(p);
    assert.deepEqual(notes.map((note) => [note.id, note.sent]), [["n1-1", false], ["n1-2", false], ["n1-3", false], ["n1-4", false]]);
    const [option, prompt, quoted, loose] = notes;
    assert.equal(option.anchor.kind, "element");
    assert.equal(option.anchor.text, "Jupiter");
    assert.equal(option.anchor.question_id, "largest");
    assert.deepEqual(prompt.anchor, { kind: "element", selector: prompt.anchor.selector, text: "Which planet is largest?", question_id: "largest" });
    for (const note of [option, prompt]) {
      const found = await frame.locator("body").evaluate((body, selector) => {
        const all = document.querySelectorAll(selector);
        return all.length === 1 ? all[0].textContent.trim() : `${all.length} elements`;
      }, note.anchor.selector);
      assert.equal(found, note.anchor.text, `${note.anchor.selector} does not name the one element noted`);
    }
    assert.deepEqual(quoted.anchor, { kind: "text", quote: selected.trim() });
    assert.ok("Which planet is largest?".startsWith(quoted.anchor.quote.slice(0, 3)));
    assert.equal(loose.anchor, null);
    assert.equal(sha256(readFileSync(p.draft)), draftBefore, "the draft changed");
    assert.equal(await frame.locator("button.choice[aria-pressed=\"true\"]").count(), 0, "the draft's page was changed by the marking");

    // Send notes sends them as one batch; the page shows them sent after a reload.
    await button("Send notes").click();
    await page.locator("#sent li").nth(3).waitFor();
    assert.deepEqual(notesOf(p).map((note) => [note.sent, note.batch]), [[true, 1], [true, 1], [true, 1], [true, 1]]);
    await page.reload();
    await page.locator("#sent li").nth(3).waitFor();
    assert.equal(await page.locator("#unsent li").count(), 0);
    assert.ok(await button("Send notes").isDisabled(), "Send notes is enabled with nothing to send");
    assert.deepEqual(errors, []);
  });
});

// A video piece, video/pythagoras, whose round 1 draft has a passing check and the look: three
// scene classes, a 20-second testsrc draft render made with ffmpeg as media render would leave it,
// with Intro from 0 to 5, Theorem from 5 to 12 and Proof from 12 to 20, and the check written as
// media check writes it, so no Manim runs. { home, dir, url, port, token }, its server owned by
// the test, or null when the test skipped.
const ffmpegMissing = ["ffmpeg", "ffprobe"].filter((name) => spawnSync(name, ["-version"]).error);
async function videoPiece(t) {
  if (chromiumMissing) {
    lacking(t, chromiumMissing);
    return null;
  }
  if (ffmpegMissing.length > 0) {
    const reason = `${ffmpegMissing.join(" and ")} ${ffmpegMissing.length > 1 ? "are" : "is"} not on PATH`;
    if (process.env.LEARNING_MEDIA_TESTS === "require") assert.fail(`LEARNING_MEDIA_TESTS=require, but ${reason}`);
    t.skip(reason);
    return null;
  }
  const { draftHash } = await import(join(toolkit, "lib", "files.mjs"));
  const home = tempDir("media-review-video");
  const dir = join(home, "videos", "pythagoras");
  assert.equal(media(home, ["new", "video", "pythagoras", "--title", "The Pythagorean theorem"]).code, 0);
  writeFileSync(join(dir, "brief.md"), "# The video's brief\n\nWhy a^2 + b^2 = c^2.\n");
  writeFileSync(join(dir, "outline.md"), "| Scene | Duration |\n| --- | --- |\n| Intro | 5 s |\n| Theorem | 7 s |\n| Proof | 8 s |\n");
  assert.equal(media(home, ["approve", "video/pythagoras"]).code, 0);
  const draft = join(dir, "draft");
  mkdirSync(draft, { recursive: true });
  writeFileSync(join(draft, "scenes.py"), "from manim import *\n\n\nclass Intro(Scene):\n    pass\n\n\nclass Theorem(Scene):\n    pass\n\n\nclass Proof(Scene):\n    pass\n");
  writeFileSync(join(draft, "scenes.json"), `${JSON.stringify({ scenes: ["Intro", "Theorem", "Proof"] })}\n`);
  const hash = draftHash(draft);
  const render = join(dir, "work", "render");
  mkdirSync(render, { recursive: true });
  const made = spawnSync("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=854x480:rate=15", "-t", "20", "-pix_fmt", "yuv420p", join(render, "draft.mp4")], { encoding: "utf8" });
  assert.equal(made.status, 0, made.stderr);
  const scenes = [{ name: "Intro", start: 0, end: 5 }, { name: "Theorem", start: 5, end: 12 }, { name: "Proof", start: 12, end: 20 }];
  writeFileSync(join(render, "draft.json"), `${JSON.stringify({ draft_sha256: hash, scenes })}\n`);
  const round = join(dir, "rounds", "1");
  mkdirSync(round, { recursive: true });
  writeFileSync(join(round, "check.json"), `${JSON.stringify({ draft_sha256: hash, passed: true, at: new Date().toISOString(), problems: [] })}\n`);
  writeFileSync(join(round, "check.md"), "# Check of video/pythagoras, round 1\n\n## The agent's look\n\nEach sheet reads well.\n");
  const started = media(home, ["review", "video/pythagoras", "--no-open"]);
  assert.equal(started.code, 0, started.out + started.err);
  const match = started.out.match(/^media: review page for video\/pythagoras, round 1: (http:\/\/127\.0\.0\.1:(\d+)\/([0-9a-f]{32})\/)\n$/);
  assert.ok(match, `media review printed ${JSON.stringify(started.out)}`);
  ownedPid(t, JSON.parse(readFileSync(join(dir, "work", "review.json"), "utf8")).pid);
  return { home, dir, url: match[1], port: Number(match[2]), token: match[3] };
}

describe("the review page of a video", () => {
  let browser;
  before(async () => {
    if (!chromiumMissing) browser = await playwright.chromium.launch({ headless: true });
  });
  after(async () => {
    await browser?.close();
  });

  test("serves the draft render with Range, its scenes in api/info, and lets the page play it", async (t) => {
    const piece = await videoPiece(t);
    if (!piece) return;
    const bytes = readFileSync(join(piece.dir, "work", "render", "draft.mp4"));
    const path = `/${piece.token}/render/draft.mp4`;
    const whole = await raw(piece.port, path);
    assert.deepEqual([whole.status, whole.headers["content-type"], whole.headers["accept-ranges"]], [200, "video/mp4", "bytes"]);
    assert.deepEqual(whole.body, bytes);
    const part = await raw(piece.port, path, { headers: { range: "bytes=100-199" } });
    assert.deepEqual([part.status, part.headers["content-range"], part.body], [206, `bytes 100-199/${bytes.length}`, bytes.subarray(100, 200)]);
    for (const other of ["render/final.mp4", "render/draft.json", "render", "view/quiz.html", "view/explainer.html"]) {
      assert.equal((await raw(piece.port, `/${piece.token}/${other}`)).status, 404, other);
    }
    assert.equal((await raw(piece.port, `/0123456789abcdef0123456789abcdef/render/draft.mp4`)).status, 403);
    const info = await api(piece, "GET", "info");
    assert.deepEqual(info.json, {
      piece: "video/pythagoras",
      round: 1,
      kind: "video",
      title: "The Pythagorean theorem",
      frame: null,
      video: "render/draft.mp4",
      scenes: [{ name: "Intro", start: 0, end: 5 }, { name: "Theorem", start: 5, end: 12 }, { name: "Proof", start: 12, end: 20 }],
      pid: info.json.pid,
    });
    const page = await raw(piece.port, `/${piece.token}/`);
    assert.match(page.headers["content-security-policy"], /(^|; )media-src 'self'(;|$)/);
  });

  test("lists the scenes, seeks to one on a click, and T or \"Note at this moment\" pauses and starts a note stamped with the time and scene", async (t) => {
    const piece = await videoPiece(t);
    if (!piece) return;
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    t.after(() => context.close());
    const origin = `http://127.0.0.1:${piece.port}/`;
    await context.route((url) => !url.href.startsWith(origin), (route) => route.abort());
    const page = await context.newPage();
    page.setDefaultTimeout(5000);
    const errors = [];
    page.on("console", (message) => {
      if (message.type() === "error") errors.push(message.text());
    });
    page.on("pageerror", (error) => errors.push(error.message));
    await page.goto(piece.url);
    const button = (name) => page.getByRole("button", { name, exact: true });
    const video = page.locator("video");

    // The draft render in a <video>, its scenes listed with their starts, and no frame or Mark.
    await page.getByRole("heading", { name: "The Pythagorean theorem" }).waitFor();
    await video.evaluate((element) => element.readyState >= 1 || new Promise((resolve) => element.addEventListener("loadedmetadata", resolve, { once: true })));
    assert.ok(Math.abs((await video.evaluate((element) => element.duration)) - 20) < 0.5);
    assert.equal(await video.getAttribute("src"), "render/draft.mp4");
    assert.deepEqual(await page.locator("#scenes button").allInnerTexts(), ["Intro 0:00", "Theorem 0:05", "Proof 0:12"].map((text) => text.replace(" ", "\n")));
    assert.ok(await page.locator("#draft").isHidden(), "the frame shows for a video");
    assert.equal(await button("Mark").count(), 0);

    // A click on a scene seeks to its start and marks it as the one playing; no test plays the
    // video, so each time below is set on it, and each pause is counted.
    await button("Proof 0:12").click();
    assert.equal(await video.evaluate((element) => element.currentTime), 12);
    await page.locator("#scenes button[aria-current=\"true\"]", { hasText: "Proof" }).waitFor();
    await video.evaluate((element) => {
      window.pauses = 0;
      element.pause = () => {
        window.pauses += 1;
        HTMLMediaElement.prototype.pause.call(element);
      };
    });
    const at = (seconds) => video.evaluate((element, value) => new Promise((resolve) => {
      element.addEventListener("seeked", resolve, { once: true });
      element.currentTime = value;
    }), seconds);

    await at(1.5);
    await page.locator("#scenes button[aria-current=\"true\"]", { hasText: "Intro" }).waitFor();
    await button("Note at this moment").click();
    assert.equal(await page.locator("#anchor-text").innerText(), "On 0:01 Intro");
    assert.equal(await page.evaluate(() => document.activeElement?.id), "note");
    await page.getByLabel("Note").fill("Hold the title longer.");
    await button("Add note").click();
    await page.locator("#unsent li").first().waitFor();

    await page.getByLabel("Note").fill("Too fast overall.");
    await button("Add note").click();
    await page.locator("#unsent li").nth(1).waitFor();

    // T in the page stamps the note; a t typed in the note is only a letter.
    await at(7.2);
    await page.locator("body").press("t");
    assert.equal(await page.locator("#anchor-text").innerText(), "On 0:07 Theorem");
    await at(13);
    await page.getByLabel("Note").pressSequentially("Slower at the formula");
    assert.equal(await page.locator("#anchor-text").innerText(), "On 0:07 Theorem");
    await button("Add note").click();
    await page.locator("#unsent li").nth(2).waitFor();
    assert.equal(await page.evaluate(() => window.pauses), 2);

    const notes = JSON.parse(readFileSync(join(piece.dir, "rounds", "1", "notes.json"), "utf8")).notes;
    assert.deepEqual(notes.map((note) => [note.id, note.anchor, note.text]), [
      ["n1-1", { kind: "time", seconds: 1.5, stamp: "0:01", scene: "Intro" }, "Hold the title longer."],
      ["n1-2", null, "Too fast overall."],
      ["n1-3", { kind: "time", seconds: 7.2, stamp: "0:07", scene: "Theorem" }, "Slower at the formula"],
    ]);
    await button("Send notes").click();
    await page.locator("#sent li").nth(2).waitFor();
    const printed = media(piece.home, ["notes", "video/pythagoras"]);
    assert.deepEqual([printed.code, printed.out, printed.err], [0, "- n1-1 [0:01] Intro: Hold the title longer.\n- n1-2: Too fast overall.\n- n1-3 [0:07] Theorem: Slower at the formula\n", ""]);
    assert.deepEqual(errors, []);
  });
});
