// The prototyping host: one long-lived process per user, started detached by a client (the CLI,
// or the bridge) through client.mjs, which owns the browsers and Daniel's one prototyping window.
//
// Usage: node host.mjs   (no arguments; a client starts it, its output to host.log)
//
// It serves HTTP and JSON on a Unix socket, host.sock in the runtime directory (guards.mjs's
// runtimeDir, mode 0700, refused when open to others), the socket mode 0600, with a token
// minted at each start (32 random bytes as hex, mode 0600) that every request carries as
// "Authorization: Bearer <token>", compared in constant time; a missing or wrong one is answered
// 401 and nothing else. It binds the socket first, so two hosts started at once leave one (the
// other exits 1), then writes the token and only then answers a request. It closes no kept
// connection for being idle.
//
//   GET  /v1/status    { protocol, pid, window: { target, url } or null }
//   GET  /v1/targets   { engines: [{ name, available, reason, version, capabilities }], sizes,
//                      devices, current }: the catalogue for the window's project
//   POST /v1/open      { url?, target?, project? } -> the window's { target, url, engine,
//                      version, width, height, scale, mobile, touch }: opens one when none is
//                      open, else moves the one open to the URL and target as a switch does.
//                      The URL defaults to the project's url, the target to the window's own,
//                      else chromium/laptop; an engine or a size alone keeps the other.
//                      `project` is the client's reading of .proto.json, { file, settings },
//                      checked again here and kept for the window.
//   POST /v1/target    { target, url? } -> the window's answer, as open's, after the switch:
//                      the URL defaults to the page's own now, wherever it navigated; refused
//                      400 with no window open ("run `proto open`") and 409 while another open
//                      or switch is queued or running ("a switch is already running").
//                      A switch, by open or target:
//                      - another engine: the window's storage state, localhost's cookies and
//                        origins alone, is read, the new engine opened at the URL with it, and
//                        once its page has loaded the old browser is closed;
//                      - the same engine at another scale, mobile or touch flag or user agent,
//                        or at another URL, or in WebKit at another width and height at a mobile
//                        size (whose headed layout viewport stays at the size before a resize):
//                        a fresh context in the same browser, carrying the storage state the
//                        same way, and then the old context is closed;
//                      - the same engine and URL at another width and height alone: the
//                        viewport resized in place, the page not loaded again.
//                      When the new window fails (an engine unavailable, a launch or a load
//                      failing), what it opened is closed and the old window stays as it was.
//                      While a switch runs, the toolbar's status says "Opening <engine> at
//                      <size>..." and its controls are disabled; a failed one leaves its error
//                      there, which the window's next navigation clears.
//   POST /v1/reload    { target, url } once the window's page has reloaded; 400 with no window
//   POST /v1/capture   { outDir, url?, engines?, sizes?, selector?, fullPage?, project? } ->
//                      { rows: [{ target, file } or { target, error }], index }: the page taken
//                      at every target asked in headless browsers of its own (capture.mjs),
//                      never in the window, which keeps its engine, size and page meanwhile.
//                      The URL defaults to the window's page now, else the project's url; the
//                      engines and sizes to the project's matrix (`project` as open takes it,
//                      else the window's), else every launched engine at the five presets; each
//                      row carries the window's localhost cookies and localStorage, read in the
//                      window's queue as the capture's turn comes, or none with no window.
//                      `outDir` must be absolute and new or empty, and is made at once; a body
//                      that is bad (agent-chrome among the engines: "the Agent Chrome is
//                      Daniel's window; a capture uses launched engines") is refused 400 and
//                      writes nothing, and a row that fails fails alone, its error on it.
//                      Captures run one at a time, on a queue of their own beside the window's
//   GET  /v1/selections   { selections: [{ id, time, source, target, url, items, more, prompt }] },
//                      the stored ones, newest first (payload.mjs)
//   POST /v1/selection/export { id?, outDir, checkout? } -> { id, dir, summary }: that selection,
//                      or the latest, copied into outDir with its summary.md (summary.mjs), the
//                      paths given from `checkout`; outDir and checkout absolute; 404 "no
//                      selection yet; ..." and 404 "no selection <id>; ..."
//   POST /v1/selection/inspect { prompt? } -> { id, items }: what DevTools' Elements panel has
//                      selected on a localhost tab of the Agent Chrome (inspect.mjs), collected
//                      into the store, source inspect, whatever engine the window is on and with
//                      none open; `prompt` (null or at most 4,000 characters) the session's own
//                      words, stored typedIn "session", never shown as the overlay's; 409 any
//                      failure to take or collect it, in one line (inspect.mjs's refusals among
//                      them), and "a selection is already being collected"
//   POST /v1/stop      { stopped: true }, then it closes its windows, removes the socket and the
//                      token, and exits 0; SIGTERM, SIGINT and SIGHUP do the same
//   POST /v1/test/page { action, url? } (PROTO_TEST_SEAM=1 only; 404 without it):
//                      "metrics" -> the window page's innerWidth, innerHeight, layoutWidth,
//                      layoutHeight, devicePixelRatio, maxTouchPoints, userAgent, cookie and
//                      url; "navigate" with `url` -> follows a link there as a user would
//                      (launched.mjs's follow), then the metrics and `status`,
//                      the host's status line ("Blocked <url>: off localhost", which the next
//                      main-frame navigation clears) or null; "close-browser" -> closes the
//                      window's browser as Daniel quits it, then { closed: true }; "popup" with
//                      `url` -> a second page of the window's context opened there, as another
//                      tab sharing it, read and closed: { overlay, shown, drawn }
//                      (overlay-page.mjs); "send" with `message` -> the binding's answer to
//                      `message`, sent from the window page's own script
//   POST /v1/test/toolbar { action, name, value } (PROTO_TEST_SEAM=1 only): an act on the
//                      window's toolbar by role and accessible name, as a click there does:
//                      "select" an option of the combobox `name`, "fill" the textbox or
//                      spinbutton `name`, "click" the button `name`, "press" the key `value` on
//                      the window's keyboard, -> { done }; "read" -> the toolbar's visible state,
//                      { drawn, collapsed, status, controls, aria } (overlay-page.mjs)
//   POST /v1/test/pointer { action, x, y, toX, toY } (PROTO_TEST_SEAM=1 only): the window's
//                      mouse "move"s to x, y, "click"s there or "drag"s from there to toX, toY,
//                      -> { done }
//   POST /v1/test/hold { action, step } (PROTO_TEST_SEAM=1 only): "arm" holds the next collection
//                      before its step (collector.mjs's), "wait" answers once it is held there,
//                      "release" lets it go on, each -> { done }; a stop releases every hold
// The overlay (overlay.js), an init script on the window's page, asks the host by its binding,
// one message at a time, each dispatched on its `type` (overlay.js's header lists them, and an
// unknown one is answered { error } and changes nothing, as every message is while the host
// stops): hello is answered { show: false } for any page that is not the window's, the window's
// page off localhost included, else the state, { show, engines, sizes, current, switching,
// status, collapsed, nonce, selecting, lastSelection }; set_target begins a switch as POST
// /v1/target does, reload reloads the page, collapse sets the collapsed flag the host keeps
// across reloads and switches, selection { key, prompt } collects the page's pending selection
// into the store, answering { id, items } once it is stored, and inspected { key, prompt } does
// what POST /v1/selection/inspect does for the window's tab alone. Each of those two is taken
// only with `key`, the window's overlay's signature of the state's nonce, the type and the
// prompt (mac.mjs; `prompt` null or at most 4,000 characters): any other is refused "a selection
// is sent from the overlay's Send alone" and stores nothing, and the first message so signed
// spends the nonce, taken or not.
// A collection, a message's or the route's, runs in the window's queue, one at a time (a second
// is refused "a selection is already being collected"), no message's begun while a switch is
// queued or running ("a switch is already running"); while it runs the status says "Collecting
// selection...", and its line there ("Sent selection <id>: <n> items" or why it failed) stands
// until the next selection or the page loads anew, a switch that only resizes the page showing it
// again (not a mobile size in WebKit, which opens a fresh context). Each change of the state is
// pushed to the window's page while it is on localhost.
// A window whose page or browser Daniel closes is dropped (status's window null, "no window")
// while the host runs on; `proto open` opens a new one.
// An error answers { error: "<one line>" }: 400 a bad body, target or URL (one off localhost is
// refused before anything opens), 401, 404, 503 an engine unavailable or failing to start or
// load, with its reason; 409 a switch while another runs, a capture into a directory another
// capture is writing, or an open or a switch with no screen: on Linux with neither DISPLAY nor
// WAYLAND_DISPLAY in the host's environment, unless PROTO_HEADLESS is 1, both are refused before
// any browser is launched, while every other route works. Window operations run one at a time, in
// the order they came.
// The host's stop closes the browser of a capture under way whole. It first shuts the way out of
// every guarded context (launched.mjs's shutAllGuarded), so a navigation off localhost that an
// engine sends on or starts as its browser closes reaches no server.
// `protocol` is 2; a client refuses a host that answers another.
// The selections are stored in the runtime directory (payload.mjs), where a stop leaves them; a
// host removes what an earlier one left half collected once it holds the socket.
//
// It refuses to run in a team session (AGENT_TEAM_ROLE set), before anything is read.
// Seams, read only from the environment:
//   PROTO_HEADLESS=1        launch the window headless
//   PROTO_RUNTIME_DIR       the runtime directory (guards.mjs)
//   PROTO_AGENT_CHROME_URL  the Agent Chrome's debugging address (default http://127.0.0.1:9222),
//                           so a test attaches to a throwaway Chrome, never Daniel's
//   PROTO_BROWSERS_PATH     Playwright's browsers path, passed on as PLAYWRIGHT_BROWSERS_PATH,
//                           so a test points an engine at an empty directory
//   PROTO_LDD               the program WebKit's library check runs in place of ldd
//                           (webkit-libs.mjs), so a test names a soname missing
//   PROTO_TEST_SEAM=1       serve the POST /v1/test/ routes
import { randomBytes, timingSafeEqual } from "node:crypto";
import { chmodSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { isAbsolute } from "node:path";
import { catalogue, checkProject, defaultTarget, launchedEngines, readProject, resolveTarget, targetText } from "./catalogue.mjs";
import { noSelection, protocol } from "./client.mjs";
import { checkLocalUrl, checkRuntimeDir, refuseTeamSession, runtimeDir, runtimePaths } from "./guards.mjs";
import { agentChromeDriver, defaultAgentChromeUrl } from "./agent-chrome.mjs";
import { planCapture, prepareOutDir, runCapture } from "./capture.mjs";
import { collect } from "./collector.mjs";
import { firstLine } from "./first-line.mjs";
import { takeInspected } from "./inspect.mjs";
import { launchedDriver, shutAllGuarded } from "./launched.mjs";
import { checkMac, mintNonce } from "./mac.mjs";
import { selectionStore } from "./payload.mjs";
import { checkAbsoluteOutDir, counted, exportSelection } from "./summary.mjs";

refuseTeamSession();

const env = process.env;
if (env.PROTO_BROWSERS_PATH) env.PLAYWRIGHT_BROWSERS_PATH = env.PROTO_BROWSERS_PATH;

const fail = (reason) => {
  process.stderr.write(`proto host: ${reason}\n`);
  process.exit(1);
};

const dir = runtimeDir(env);
try {
  checkRuntimeDir(dir, { create: true });
} catch (error) {
  fail(error.message);
}
const paths = runtimePaths(dir);
const store = selectionStore(dir);

const headless = env.PROTO_HEADLESS === "1";
// macOS sets neither variable.
const noScreen = process.platform === "linux" && !headless && !env.DISPLAY && !env.WAYLAND_DISPLAY;
const drivers = new Map(launchedEngines.map((name) => [name, launchedDriver(name, { headless })]));
drivers.set("agent-chrome", agentChromeDriver({ address: env.PROTO_AGENT_CHROME_URL || defaultAgentChromeUrl }));

class Refusal extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

// The window: { driver, handle, target, project, nonce }, or null. A switch changes its target and
// project in place, or puts a new one here.
let current = null;
const defaultProject = readProject(null);
let stopping = false;
// The open and target operations queued or running, the status line the toolbar shows, whether
// the toolbar is collapsed, and the window record being opened by a switch, whose page the
// overlay may already ask.
let switching = 0;
let statusLine = null;
let collapsed = false;
let placing = null;
// Whether a selection is being collected, the last one stored, { id, items }, and the last
// collection's line, which stands until the next selection or the page loads anew: a switch that
// only resizes the page shows it again, but not a mobile size in WebKit, which opens a fresh
// context.
let selecting = false;
let lastSelection = null;
let collectionLine = null;

// One window operation at a time, in the order they came.
let queue = Promise.resolve();
const queued = (operation) => {
  const run = queue.then(operation);
  queue = run.catch(() => {});
  return run;
};

// Captures, one at a time on a queue of their own beside the window's, the output directories
// of those queued or running, and the browser of the one running, which stop closes.
let captureQueue = Promise.resolve();
const capturing = new Set();
let captureBrowser = null;
const track = (browser) => {
  captureBrowser = browser;
  // Launched as the host stops: closed at once, so the capture's rows left fail and it ends.
  if (browser && stopping) browser.close().catch(() => {});
};

const windowAnswer = (window) => ({
  target: targetText(window.target),
  url: window.handle.url(),
  engine: window.target.engine,
  size: window.target.size,
  version: window.driver.version(),
  width: window.target.width,
  height: window.target.height,
  scale: window.target.scale,
  mobile: window.target.mobile,
  touch: window.target.touch,
});

async function engineState(driver) {
  const { available, reason = null } = await driver.available();
  return { name: driver.name, available, reason, version: driver.version(), capabilities: driver.capabilities };
}

// The engines' availability as the toolbar last read it: read again at each hello and at each
// switch's end, not at every push (WebKit's check runs ldd, the Agent Chrome's asks its address).
let toolbarEngines = null;
const readToolbarEngines = async () => (toolbarEngines = await Promise.all([...drivers.values()].map(async (driver) => {
  const { available, reason = null } = await driver.available();
  return { name: driver.name, available, reason };
})));

// The state of the window `record`, the host's window or the one a switch is opening.
const overlayState = (record = current) => ({
  show: true,
  engines: toolbarEngines ?? [],
  sizes: catalogue(record.project).sizes.map(({ id, width, height, scale }) => ({ id, width, height, scale })),
  current: { engine: record.target.engine, size: record.target.size, width: record.target.width, height: record.target.height, scale: record.target.scale },
  switching: switching > 0,
  status: statusLine,
  collapsed,
  nonce: record.nonce,
  selecting,
  lastSelection,
});

const pushState = () => {
  if (current) current.handle.push(overlayState());
};

function checkBody(body, fields) {
  if (body === null || typeof body !== "object" || Array.isArray(body)) throw new Refusal(400, "the body must be a JSON object");
  for (const key of Object.keys(body)) if (!fields.includes(key)) throw new Refusal(400, `unknown field "${key}"; this route takes ${fields.join(", ") || "none"}`);
}

function readRequestProject(project) {
  if (project === undefined) return current?.project ?? defaultProject;
  if (project === null || typeof project !== "object" || typeof project.settings !== "object") {
    throw new Refusal(400, "project must be { file, settings }, the client's reading of .proto.json");
  }
  try {
    return { ...checkProject(project.settings, project.file ?? "the open request's project"), file: project.file ?? null, settings: project.settings };
  } catch (error) {
    throw new Refusal(400, error.message);
  }
}

// The hooks of a window record not yet made: each acts only while it is the host's window.
function windowHooks() {
  const record = { nonce: mintNonce() };
  const mine = () => current !== null && current === record;
  record.hooks = {
    onGone: () => {
      if (!mine()) return;
      current = null;
      statusLine = null;
      collectionLine = null;
    },
    onBlocked: (url) => {
      if (!mine()) return;
      statusLine = `Blocked ${url}: off localhost`;
      pushState();
    },
    onNavigated: () => {
      if (!mine()) return;
      collectionLine = null;
      if (switching === 0) statusLine = null;
    },
    onMessage: (message, { own }) => overlayMessage(message, own && (mine() || placing === record) ? record : null),
  };
  return record;
}

// The overlay's messages, by type; each answers the binding.
const messages = {
  hello: async (message, record) => {
    await readToolbarEngines();
    return overlayState(record);
  },
  set_target: (message) => {
    checkMessage(message, ["target"]);
    // Begun, not awaited: an engine switch closes the page that asked; the state is pushed.
    beginSwitch({ target: message.target }).catch(() => {});
    return overlayState();
  },
  reload: (message) => {
    checkMessage(message, []);
    reload().catch(() => {});
    return { reloading: true };
  },
  collapse: (message) => {
    checkMessage(message, ["collapsed"]);
    if (typeof message.collapsed !== "boolean") throw new Refusal(400, "collapse takes collapsed, true or false");
    collapsed = message.collapsed;
    pushState();
    return overlayState();
  },
  selection: (message, record) => select(record, signed(message, record)),
  inspected: (message, record) => inspect(signed(message, record), record),
};

// The words of a `selection` or `inspected` message to be collected now; throws a refusal for any
// other.
function signed(message, record) {
  checkMessage(message, ["key", "prompt"]);
  if (record !== current) throw new Refusal(409, "this page is not the prototyping window's");
  const { type, key, prompt } = message;
  if (!fits(prompt) || !checkMac(record.handle.key, record.nonce, type, prompt, key)) throw new Refusal(400, "a selection is sent from the overlay's Send alone");
  // The nonce is spent on the first message signed with it, taken or not, so a page can hold
  // none back to hand over later. A refused one's successor goes with the state pushed when the
  // collection or the switch that refused it ends.
  record.nonce = mintNonce();
  if (selecting) throw new Refusal(409, alreadyCollecting);
  if (switching > 0) throw new Refusal(409, "a switch is already running");
  return prompt;
}

const promptLimit = 4_000;
// Whether `prompt` is a selection's words, or null for none.
const fits = (prompt) => prompt === null || (typeof prompt === "string" && prompt.length <= promptLimit);
const alreadyCollecting = "a selection is already being collected";

// The test seam's holds of a collection, by step: { reached, reach, released, release }.
const holds = new Map();
async function holdAt(step) {
  const hold = holds.get(step);
  if (!hold) return;
  hold.reach();
  await hold.released;
}

const collectingLine = "Collecting selection...";

// One selection collected into the store, in the window's queue: `collection(window)`, the window
// open at its turn or null, answers the one stored. That window's status says how it went.
async function gather(collection) {
  selecting = true;
  collectionLine = null;
  // A switch under way says its own line.
  if (switching === 0) statusLine = collectingLine;
  pushState();
  let line = null;
  let window = null;
  try {
    const stored = await queued(() => {
      window = current;
      return collection(window);
    });
    lastSelection = stored;
    line = `Sent selection ${stored.id}: ${counted(stored.items, "item")}`;
    return stored;
  } catch (error) {
    line = firstLine(error);
    throw error;
  } finally {
    selecting = false;
    if (current === window) collectionLine = line;
    if (switching === 0) statusLine = line;
    pushState();
  }
}

// The window a selection's message came from is still the one open at its turn.
function checkWindow(window, record) {
  if (window !== record) throw new Refusal(409, "the window changed before the selection was collected");
}

// The window `record`'s pending selection.
const select = (record, prompt) => gather((window) => {
  checkWindow(window, record);
  return store.add(({ dir: into, id, time }) => collect(record.handle.page(), record.driver, { dir: into, id, time, target: record.target, prompt, history: record.handle.history, step: holdAt }));
});

// The element the Agent Chrome's DevTools has selected (inspect.mjs): on any localhost tab, or,
// for the toolbar of the window `record`, on its tab alone.
const inspect = (prompt, record = null) => gather((window) => {
  if (record) checkWindow(window, record);
  return store.add(({ dir: into, id, time }) => takeInspected(
    drivers.get("agent-chrome"),
    { window: window?.driver.name === "agent-chrome" ? window : null, ownTabOnly: record !== null },
    ({ page, driver, target, history }) => collect(page, driver, { dir: into, id, time, target, prompt, typedIn: record ? "overlay" : "session", history, step: holdAt }),
  ));
});

async function inspectRoute(body) {
  checkBody(body, ["prompt"]);
  const prompt = body.prompt ?? null;
  if (!fits(prompt)) throw new Refusal(400, `prompt must be a string of at most ${promptLimit} characters, or null`);
  if (selecting) throw new Refusal(409, alreadyCollecting);
  try {
    return await inspect(prompt);
  } catch (error) {
    throw new Refusal(409, firstLine(error));
  }
}

function checkMessage(message, fields) {
  for (const key of Object.keys(message)) {
    if (key !== "type" && !fields.includes(key)) throw new Refusal(400, `unknown field "${key}" in ${message.type}; it takes ${fields.join(", ") || "none"}`);
  }
}

// `record` is the window whose page sent it, or null for any other page. Once the host is
// stopping every message is refused, as every route is, so none begins a switch as it exits.
async function overlayMessage(message, record) {
  if (stopping) return { error: "the host is stopping" };
  if (message === null || typeof message !== "object" || Array.isArray(message) || typeof message.type !== "string") {
    return { error: "a message is an object with a type" };
  }
  if (!Object.hasOwn(messages, message.type)) {
    return { error: `unknown message type ${JSON.stringify(message.type)}; the types are ${Object.keys(messages).join(", ")}` };
  }
  if (!record) return message.type === "hello" ? { show: false } : { error: "this page is not the prototyping window's" };
  try {
    return await messages[message.type](message, record);
  } catch (error) {
    return { error: error instanceof Refusal ? error.message : firstLine(error) };
  }
}

const sameContext = (a, b) => a.scale === b.scale && a.mobile === b.mobile && a.touch === b.touch && (a.userAgent ?? null) === (b.userAgent ?? null);
const sameViewport = (a, b) => a.width === b.width && a.height === b.height;
// A headed WebKit keeps a mobile page's layout viewport at the size before a resize, so what is
// fixed to it, the toolbar, stands outside the window's frame; a page loaded anew takes the size.
const resizesInPlace = (a, b) => sameViewport(a, b) || !(b.engine === "webkit" && b.mobile);

// Opens the window, or moves the one open to `url` and `target` (the header's "A switch"); in the
// queue, so `current` holds still.
async function place(url, target, project) {
  const old = current;
  const driver = drivers.get(target.engine);
  const sameEngine = old !== null && old.target.engine === target.engine;
  if (sameEngine && sameContext(old.target, target) && url === old.handle.url() && resizesInPlace(old.target, target)) {
    if (!sameViewport(old.target, target)) await old.handle.resize(target);
    old.target = target;
    old.project = project;
    return windowAnswer(old);
  }
  if (!sameEngine) {
    const state = await driver.available();
    if (!state.available) throw new Refusal(503, state.reason);
  }
  const record = windowHooks();
  Object.assign(record, { driver, target, project });
  placing = record;
  try {
    const storage = old ? await old.handle.storageState() : undefined;
    record.handle = sameEngine ? await old.handle.reopen(url, target, storage, record.hooks) : await driver.open(url, target, storage, record.hooks);
  } catch (error) {
    throw new Refusal(503, `${target.engine} could not open ${url}: ${firstLine(error)}`);
  } finally {
    placing = null;
  }
  current = record;
  collectionLine = null;
  if (old) await old.handle.close().catch(() => {});
  return windowAnswer(record);
}

// A window operation that switches to `target`: queued, and counted while it waits and runs; the
// toolbar shows it running, then its error, or the collection's line while that stands.
function switched(target, operation) {
  switching++;
  statusLine = `Opening ${target.engine} at ${target.size}...`;
  pushState();
  const done = async (error) => {
    switching--;
    if (error) statusLine = error instanceof Refusal ? error.message : firstLine(error);
    else if (switching === 0) statusLine = selecting ? collectingLine : collectionLine;
    await readToolbarEngines();
    pushState();
  };
  return queued(operation).then(async (answer) => {
    await done(null);
    return answer;
  }, async (error) => {
    await done(error);
    throw error;
  });
}

// Refuse what opens or changes a window where there is no screen for one.
function needScreen() {
  if (noScreen) throw new Refusal(409, 'no screen here (neither DISPLAY nor WAYLAND_DISPLAY is set), so the prototyping window cannot open; on a headless host prototyping waits (sops/machine-setup.md, "A headless host")');
}

async function open(body) {
  needScreen();
  checkBody(body, ["url", "target", "project"]);
  const project = readRequestProject(body.project);
  let url;
  try {
    url = checkLocalUrl(body.url ?? project.url);
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  const base = current ? targetText(current.target) : defaultTarget;
  let target;
  try {
    target = resolveTarget(body.target ?? base, project, base);
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  return switched(target, () => place(url, target, project));
}

const noWindow = "no window is open; run `proto open`";

// Checks a switch at once, so a refusal is thrown before anything is queued, and answers the
// promise of the switch.
function beginSwitch(body) {
  needScreen();
  checkBody(body, ["target", "url"]);
  if (switching > 0) throw new Refusal(409, "a switch is already running");
  if (!current) throw new Refusal(400, noWindow);
  let url;
  let target;
  try {
    if (body.url !== undefined) url = checkLocalUrl(body.url);
    target = resolveTarget(body.target, current.project, targetText(current.target));
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  return switched(target, async () => {
    if (!current) throw new Refusal(400, noWindow);
    let here = url;
    if (here === undefined) {
      try {
        here = checkLocalUrl(current.handle.url());
      } catch (error) {
        throw new Refusal(400, `the window's page is not one proto opens: ${error.message}`);
      }
    }
    return place(here, target, current.project);
  });
}

const reload = () => queued(async () => {
  if (!current) throw new Refusal(400, noWindow);
  await current.handle.reload();
  return { target: targetText(current.target), url: current.handle.url() };
});

// A capture (capture.mjs): checked at once, its directory made, then run in its turn with the
// window's login read in the window's queue, so a switch under way ends first.
async function capture(body) {
  checkBody(body, ["outDir", "url", "engines", "sizes", "selector", "fullPage", "project"]);
  const project = readRequestProject(body.project);
  let plan;
  try {
    plan = planCapture(body, project);
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  let url = plan.url;
  if (url === undefined) {
    try {
      url = checkLocalUrl(current ? current.handle.url() : project.url);
    } catch (error) {
      throw new Refusal(400, `the window's page is not one proto captures: ${error.message}`);
    }
  }
  if (capturing.has(plan.outDir)) throw new Refusal(409, `another capture is writing ${plan.outDir}`);
  try {
    prepareOutDir(plan.outDir);
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  capturing.add(plan.outDir);
  const run = captureQueue.then(async () => {
    const storageState = await queued(async () => (current ? current.handle.storageState().catch(() => undefined) : undefined));
    return runCapture(plan, { url, storageState, drivers, track });
  });
  captureQueue = run.catch(() => {});
  return run.finally(() => capturing.delete(plan.outDir));
}

function checkAction(action, actions) {
  if (!actions.includes(action)) throw new Refusal(400, `unknown action ${JSON.stringify(action)}; the actions are ${actions.join(", ")}`);
}

const testActions = ["metrics", "navigate", "close-browser", "popup", "send"];

async function testPage(body) {
  checkBody(body, ["action", "url", "message"]);
  checkAction(body.action, testActions);
  if (!current) throw new Refusal(400, noWindow);
  const window = current;
  if (body.action === "metrics") return window.handle.metrics();
  if (body.action === "close-browser") {
    await window.handle.closeBrowser();
    return { closed: true };
  }
  if (body.action === "send") return { answer: await window.handle.send(body.message) };
  if (typeof body.url !== "string" || !URL.canParse(body.url)) throw new Refusal(400, "navigate takes url, the link's address");
  if (body.action === "popup") return window.handle.popup(body.url);
  await window.handle.follow(body.url);
  return { ...(await window.handle.metrics()), status: statusLine };
}

const pointerActions = ["move", "click", "drag"];

async function testPointer(body) {
  checkBody(body, ["action", "x", "y", "toX", "toY"]);
  checkAction(body.action, pointerActions);
  const needed = body.action === "drag" ? ["x", "y", "toX", "toY"] : ["x", "y"];
  if (needed.some((key) => !Number.isFinite(body[key]))) throw new Refusal(400, `${body.action} takes ${needed.join(", ")}, numbers`);
  if (!current) throw new Refusal(400, noWindow);
  return current.handle.pointer(body);
}

const holdActions = ["arm", "wait", "release"];

async function testHold(body) {
  checkBody(body, ["action", "step"]);
  checkAction(body.action, holdActions);
  if (typeof body.step !== "string") throw new Refusal(400, `${body.action} takes step, a collection's step`);
  if (body.action === "arm") {
    const hold = {};
    hold.reached = new Promise((resolve) => (hold.reach = resolve));
    hold.released = new Promise((resolve) => (hold.release = resolve));
    holds.set(body.step, hold);
    return { done: body.action };
  }
  const hold = holds.get(body.step);
  if (!hold) throw new Refusal(400, `no hold is armed at ${JSON.stringify(body.step)}`);
  if (body.action === "wait") {
    await hold.reached;
  } else {
    holds.delete(body.step);
    hold.release();
  }
  return { done: body.action };
}

async function exportStored(body) {
  checkBody(body, ["id", "outDir", "checkout"]);
  if (body.id !== undefined && typeof body.id !== "string") throw new Refusal(400, "id must be a selection's id");
  try {
    checkAbsoluteOutDir(body.outDir);
  } catch (error) {
    throw new Refusal(400, error.message);
  }
  if (body.checkout !== undefined && (typeof body.checkout !== "string" || !isAbsolute(body.checkout))) throw new Refusal(400, `checkout must be an absolute directory, not ${body.checkout}`);
  const stored = store.find(body.id);
  if (!stored) {
    throw new Refusal(404, body.id === undefined ? noSelection : `no selection ${body.id}; \`proto selections\` lists them`);
  }
  try {
    return exportSelection(stored, { outDir: body.outDir, checkout: body.checkout });
  } catch (error) {
    throw new Refusal(400, firstLine(error));
  }
}

const toolbarActions = ["select", "fill", "click", "press", "read"];

async function testToolbar(body) {
  checkBody(body, ["action", "name", "value"]);
  checkAction(body.action, toolbarActions);
  if (!["read", "press"].includes(body.action) && typeof body.name !== "string") throw new Refusal(400, `${body.action} takes name, the control's accessible name`);
  if (!current) throw new Refusal(400, noWindow);
  try {
    return await current.handle.toolbar(body);
  } catch (error) {
    throw new Refusal(400, `${body.action} ${JSON.stringify(body.name ?? "")}: ${firstLine(error)}`);
  }
}

async function stop() {
  if (stopping) return;
  stopping = true;
  // Before anything is awaited: a capture's browser is closed whole from here on, by this stop,
  // and on a signal every browser by Playwright's own handlers at the same moment.
  shutAllGuarded();
  for (const hold of holds.values()) hold.release();
  holds.clear();
  // The queue first, so an open under way ends before its window is closed; a capture's browser
  // is closed, so its rows left fail and it ends.
  await captureBrowser?.close().catch(() => {});
  await queue;
  await captureQueue;
  if (current) await current.handle.close().catch(() => {});
  current = null;
  server.close();
  rmSync(paths.socket, { force: true });
  rmSync(paths.token, { force: true });
  process.exit(0);
}

const routes = {
  "GET /v1/status": async () => ({ protocol, pid: process.pid, window: current ? { target: targetText(current.target), url: current.handle.url() } : null }),
  "GET /v1/targets": async () => {
    const project = current?.project ?? defaultProject;
    const listing = catalogue(project);
    return { ...listing, engines: await Promise.all(listing.engines.map((name) => engineState(drivers.get(name)))), current: current ? targetText(current.target) : null };
  },
  "POST /v1/open": open,
  "POST /v1/target": beginSwitch,
  "POST /v1/capture": capture,
  "GET /v1/selections": async () => ({ selections: store.list() }),
  "POST /v1/selection/export": exportStored,
  "POST /v1/selection/inspect": inspectRoute,
  "POST /v1/reload": async (body) => {
    checkBody(body, []);
    return reload();
  },
  "POST /v1/stop": async () => {
    setImmediate(stop);
    return { stopped: true };
  },
  ...(env.PROTO_TEST_SEAM === "1" ? { "POST /v1/test/page": testPage, "POST /v1/test/toolbar": testToolbar, "POST /v1/test/pointer": testPointer, "POST /v1/test/hold": testHold } : {}),
};

const token = randomBytes(32).toString("hex");
const tokenBytes = Buffer.from(`Bearer ${token}`);
const authorised = (header) => {
  const given = Buffer.from(header ?? "");
  return given.length === tokenBytes.length && timingSafeEqual(given, tokenBytes);
};

let ready;
const whenReady = new Promise((resolve) => (ready = resolve));

const answer = (response, status, value) => {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(`${JSON.stringify(value)}\n`);
};

const bodyLimit = 1 << 20;
// A body past the limit is refused at once: the request stops being read, and its connection is
// closed once the refusal is written, so the rest is never buffered.
function readBody(request, response) {
  return new Promise((resolve, reject) => {
    let text = "";
    request.setEncoding("utf8");
    const onData = (chunk) => {
      text += chunk;
      if (text.length <= bodyLimit) return;
      request.off("data", onData);
      request.pause();
      response.once("finish", () => request.destroy());
      reject(new Refusal(400, "the body is over 1 MiB"));
    };
    request.on("data", onData);
    request.on("end", () => {
      if (text === "") return resolve({});
      try {
        resolve(JSON.parse(text));
      } catch {
        reject(new Refusal(400, "the body is not JSON"));
      }
    });
    request.on("error", reject);
  });
}

const server = createServer(async (request, response) => {
  await whenReady;
  if (!authorised(request.headers.authorization)) return answer(response, 401, { error: "unauthorised" });
  const route = routes[`${request.method} ${new URL(request.url, "http://host").pathname}`];
  if (!route) return answer(response, 404, { error: `no route ${request.method} ${request.url}` });
  if (stopping) return answer(response, 503, { error: "the host is stopping" });
  try {
    const body = request.method === "POST" ? await readBody(request, response) : {};
    answer(response, 200, await route(body));
  } catch (error) {
    if (error instanceof Refusal) return answer(response, error.status, { error: error.message });
    process.stderr.write(`proto host: ${request.method} ${request.url}: ${error.stack}\n`);
    answer(response, 500, { error: firstLine(error) });
  }
});
// No idle timeout: while the host's loop is held (a WebKit library check), a request on a kept
// connection waits unread, and the timeout would reset it. A client closes one it leaves unused.
server.keepAliveTimeout = 0;

server.on("error", (error) => {
  if (error.code === "EADDRINUSE") fail(`another host holds ${paths.socket}`);
  fail(`${paths.socket}: ${error.message}`);
});

const previousMask = process.umask(0o177);
server.listen(paths.socket, () => {
  process.umask(previousMask);
  chmodSync(paths.socket, 0o600);
  const staged = `${paths.token}.${process.pid}`;
  writeFileSync(staged, `${token}\n`, { mode: 0o600 });
  renameSync(staged, paths.token);
  store.sweep();
  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, stop);
  process.stdout.write(`proto host: ${process.pid} on ${paths.socket}\n`);
  ready();
});
