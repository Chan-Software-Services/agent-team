// The walk view's browser: one headless Chromium of its own with one tab, driven over the DevTools
// protocol, whose pictures come out and whose input goes in.
//
//   const binary = chromeBinary();           the Chrome bin/lib/chrome.sh finds; throws with none
//   await checkPortFree(port);               throws naming what holds 127.0.0.1:<port>
//   const browser = await startBrowser({ binary, port, profile, pages, onPicture, onState,
//                                        onNotice, onGone });
//       port     its remote debugging port on 127.0.0.1, where ui-capture looks
//       pages    pages.mjs's rule: no document it does not allow is loaded, frames and redirects
//                included, and `go` and `back` lead nowhere it does not allow; so that none slips
//                by, no service worker answers a load, the page's own included, and preloading is
//                turned off in the profile
//       onPicture({ kind, width, height, input, jpeg })   a moving (0) or sharp (1) picture, the
//                page's CSS size, and the number of an input: for a moving picture the last one given
//                to the browser before it was drawn, for a sharp one the last the browser answered
//       onState()     state() may answer something new
//       onNotice(text)    words for the person watching
//       onGone()      the browser, or its tab, ended without close()
//   browser.open(url)                  loads it
//   browser.watch(size)                a new viewer: `size` applied, pictures start anew and inputs
//                                      are counted from 0
//   browser.resize(size)               { width, height, scale, mobile, touch }
//   browser.unwatch()                  no pictures until the next watch
//   browser.mouse(m), wheel(m), touch(m), key(m), text(m)   the view's input messages, taken in
//                                      the order given; one outside the page is dropped, but for a
//                                      button's release, held to the page's edge, and a touch's end
//   browser.go(url), back(), forward(), reload()
//   browser.state()                    { url, title, loading, size }
//   browser.asking()                   whether a question of the page's own (alert, confirm,
//                                      prompt, leave) is open
//   await browser.close()              ends Chromium
//
// Moving pictures are the screencast's, which may come at the page's CSS size whatever its scale.
// Once no new one has come for stillAfterMs, one sharp still is taken at the page's own scale, with
// the screencast stopped around it: at a scale over 1 a capture taken with it running sets off a
// picture at full size and one at CSS size, each unlike the last, and the two would take stills for
// ever. While a still at a scale over 1 is taken the browser takes input at that scale too, so a
// press would land short of its place: at such a scale no input is given it then, and no still is
// begun before it has taken the input it was given. A frame reaches this process some time after
// the browser has drawn it, so it names the inputs given to the browser before it was drawn, not
// those answered before it came; a still names those answered before it was asked for. Restarted,
// the screencast may first send a frame still drawn at the still's scale, the page zoomed in, and
// put it right some milliseconds later, both arriving long after the restart on a loaded host: so
// its frames are held until settleMs after the first one drawn since the restart arrives, and only
// the last is a picture. Just after a resize a frame may still show the old layout while the
// new size is asked for: one that has not the size's shape is no picture, and a still follows. A
// blinking caret would make a page with a field focused take stills for ever, so each document's
// caret is held steady. A still that fails, as of a browser that does not answer in time, is tried
// again, so the view does not stay on a moving picture.
//
// Chromium also gets --remote-debugging-pipe, over which nothing is sent: it quits when that pipe
// closes, so it ends with this process however that ends. It is given no D-Bus session bus, which
// on Linux it would use to move itself into a scope of its own, out of the walk view's unit and
// that unit's memory limit.
import { spawn, spawnSync } from "node:child_process";
import { createServer } from "node:net";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const checkout = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");

const moving = 0;
const sharp = 1;

const stillAfterMs = 350;
// How long the screencast's frames are held once the first has come after a still restarted it,
// and how long after the restart they are let go when none has.
const settleMs = 200;
const noFrameMs = 2000;
// How long after a still that failed the next is tried.
const stillAgainMs = 2000;
const launchMs = 60_000;
const answerMs = 30_000;
// A page that answers nothing (a question of its own is open) must not hold every later input.
const inputMs = 10_000;
// A title a page changes on its own is reported by no event, so it is asked for.
const titleEveryMs = 500;

export function chromeBinary() {
  const { stdout } = spawnSync(
    "bash",
    ["-c", 'source "$0/bin/lib/chrome.sh"; path=$(chrome_path); [[ -z $path ]] || chrome_binary "$path"', checkout],
    { encoding: "utf8" },
  );
  const binary = stdout?.trim();
  if (binary) return binary;
  if (process.env.TEAM_CHROME) throw new Error(`TEAM_CHROME is ${process.env.TEAM_CHROME}, which is not an executable`);
  throw new Error("neither Google Chrome nor Chromium is on PATH");
}

const bindable = (port) =>
  new Promise((done) => {
    const server = createServer();
    server.once("error", () => done(false));
    server.listen(port, "127.0.0.1", () => server.close(() => done(true)));
  });

export async function checkPortFree(port) {
  if (port === 0 || (await bindable(port))) return;
  const browser = await fetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) })
    .then((response) => response.ok)
    .catch(() => false);
  throw new Error(
    browser
      ? `a browser already answers on 127.0.0.1:${port}; stop it first`
      : `127.0.0.1:${port} is taken by another program; stop it first`,
  );
}

// Turns preloading off in the profile, where it stays. A page's speculation rules would otherwise
// fetch a document of another origin and show it on a click, past the guard on documents, which
// sees neither; no switch of Chromium's or of the DevTools protocol's stops that.
function stopPreloading(profile) {
  const file = join(profile, "Default", "Preferences");
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  let preferences = {};
  try {
    preferences = JSON.parse(readFileSync(file, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") throw new Error(`could not read the browser's ${file}: ${error.message}`);
  }
  preferences.net = { ...preferences.net, network_prediction_options: 2 };
  writeFileSync(`${file}.walk-view`, JSON.stringify(preferences), { mode: 0o600 });
  renameSync(`${file}.walk-view`, file);
}

// Whether a JPEG is `width` by `height` in shape, to a pixel's rounding.
function shaped(jpeg, { width, height }) {
  for (let at = 2; at + 9 < jpeg.length; at += 2 + jpeg.readUInt16BE(at + 2)) {
    // The start of a frame, which says the image's height and width.
    if (jpeg[at + 1] < 0xc0 || jpeg[at + 1] > 0xc3) continue;
    return Math.abs(jpeg.readUInt16BE(at + 7) * height - jpeg.readUInt16BE(at + 5) * width) <= 2 * Math.max(width, height);
  }
  return false;
}

// Run in each new document: the caret held steady, shadow trees' too, since they inherit it. A
// page may replace the sheets it has adopted, so ours is put back.
const steadyCaret = `{
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(":root { caret-animation: manual; }");
  const steady = () =>
    document.adoptedStyleSheets.includes(sheet) || (document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]);
  steady();
  setInterval(steady, 1000);
}`;

// Chromium started on about:blank, once it says where its DevTools protocol answers.
async function launch(binary, port, profile) {
  stopPreloading(profile);
  const child = spawn(
    binary,
    [
      "--headless=new",
      `--remote-debugging-port=${port}`,
      "--remote-debugging-pipe",
      `--user-data-dir=${profile}`,
      "--no-first-run",
      "--no-default-browser-check",
      "--use-mock-keychain",
      "--password-store=basic",
      "about:blank",
    ],
    { env: { ...process.env, DBUS_SESSION_BUS_ADDRESS: "disabled:" }, stdio: ["ignore", "ignore", "pipe", "pipe", "pipe"] },
  );
  process.once("exit", () => child.kill("SIGKILL"));
  for (const pipe of [child.stdio[3], child.stdio[4]]) pipe.on("error", () => {});
  child.stdio[4].resume();
  let log = "";
  const address = await new Promise((done, failed) => {
    const timer = setTimeout(() => failed(new Error(`Chromium did not open its debugging port in ${launchMs / 1000} s`)), launchMs);
    child.stderr.on("data", (chunk) => {
      log = (log + chunk).slice(-4000);
      const found = /DevTools listening on (ws:\/\/\S+)/.exec(log);
      if (!found) return;
      clearTimeout(timer);
      done(found[1]);
    });
    const ended = (what) => {
      clearTimeout(timer);
      failed(new Error(`Chromium did not start (${what}): ${log.trim().split("\n").at(-1) ?? ""}`));
    };
    child.once("error", (error) => ended(error.code));
    child.once("exit", (status, signal) => ended(signal ?? `status ${status}`));
  });
  return { child, address };
}

// One DevTools protocol connection to the browser, its targets' sessions on it.
async function connect(address, onEvent, onClose) {
  const socket = new WebSocket(address);
  await new Promise((done, failed) => {
    socket.onopen = done;
    socket.onerror = () => failed(new Error("could not connect to Chromium's DevTools protocol"));
  });
  const pending = new Map();
  let lastId = 0;
  socket.onmessage = ({ data }) => {
    const { id, result, error, method, params, sessionId } = JSON.parse(data);
    if (method) return onEvent(method, params, sessionId);
    const call = pending.get(id);
    pending.delete(id);
    if (error) call?.failed(new Error(`${call.method}: ${error.message}`));
    else call?.done(result);
  };
  socket.onclose = () => {
    for (const call of pending.values()) call.failed(new Error(`${call.method}: the browser closed the connection`));
    pending.clear();
    onClose();
  };
  return (method, params = {}, sessionId, ms = answerMs) =>
    new Promise((done, failed) => {
      if (socket.readyState !== WebSocket.OPEN) return failed(new Error(`${method}: the browser closed the connection`));
      const id = ++lastId;
      const timer = setTimeout(() => {
        pending.delete(id);
        failed(new Error(`${method}: no answer in ${ms / 1000} s`));
      }, ms);
      pending.set(id, {
        method,
        done: (result) => done(clearTimeout(timer) ?? result),
        failed: (error) => failed(clearTimeout(timer) ?? error),
      });
      socket.send(JSON.stringify({ id, method, params, sessionId }));
    });
}

export async function startBrowser({ binary, port, profile, pages, onPicture, onState, onNotice, onGone }) {
  const { child, address } = await launch(binary, port, profile);
  const exited = new Promise((done) => child.once("exit", done));
  let closing = false;
  let goneSaid = false;
  const gone = () => {
    if (closing || goneSaid) return;
    goneSaid = true;
    onGone();
  };
  child.once("exit", gone);

  let tab;
  let found;
  const tabFound = new Promise((done) => (found = done));
  let url = "about:blank";
  let title = "";
  let loading = false;
  let asking = false;
  let loads = 0;
  let titlePoll;
  // The size asked for, and whether the page has it yet: none is said before it does.
  let size = null;
  let sized = false;
  let resized = Promise.resolve();
  // Which viewer's inputs are being counted.
  let viewing = 0;

  const events = {
    "Target.attachedToTarget": ({ sessionId, targetInfo, waitingForDebugger }) => {
      if (targetInfo.type === "page") {
        if (!tab) {
          tab = { id: targetInfo.targetId, session: sessionId };
          found();
        } else {
          // A second tab hides the first from the pictures and from ui-capture, and would load
          // whatever it likes; it is closed while it still waits to load anything.
          send("Target.closeTarget", { targetId: targetInfo.targetId })
            .then(() => onTab("Page.bringToFront"))
            .catch(() => {});
        }
      } else {
        guard(sessionId)
          .then(() => waitingForDebugger && send("Runtime.runIfWaitingForDebugger", {}, sessionId))
          .catch(() => {});
      }
    },
    "Target.targetInfoChanged": ({ targetInfo }) => {
      if (targetInfo.targetId !== tab?.id) return;
      ({ url, title } = targetInfo);
      onState();
    },
    "Target.targetDestroyed": ({ targetId }) => {
      if (targetId === tab?.id) gone();
    },
    "Page.javascriptDialogOpening": () => (asking = true),
    "Page.javascriptDialogClosed": () => (asking = false),
    "Page.frameStartedLoading": ({ frameId }) => {
      if (frameId !== tab.id) return;
      loads++;
      loading = true;
      onState();
    },
    // Said once the title is asked for, so a page that has loaded is never shown with the last one's.
    "Page.frameStoppedLoading": async ({ frameId }) => {
      if (frameId !== tab.id) return;
      const load = loads;
      await retitle();
      if (load !== loads) return;
      loading = false;
      onState();
    },
    "Page.screencastFrame": ({ data, sessionId, metadata }) => {
      onTab("Page.screencastFrameAck", { sessionId }).catch(() => {});
      if (!watching) return;
      const jpeg = Buffer.from(data, "base64");
      if (!shaped(jpeg, size)) {
        if (!held) stillIn(stillAfterMs);
        return;
      }
      // In seconds since 1970, and said to be optional.
      const drawn = metadata.timestamp === undefined ? Date.now() : metadata.timestamp * 1000;
      const input = inputBy(drawn);
      if (!held) return picture(moving, jpeg, input);
      held.last = { jpeg, input };
      if (held.restarted && drawn >= held.restarted && !held.settling) {
        held.settling = true;
        settleIn(settleMs);
      }
    },
    "Fetch.requestPaused": ({ requestId, request }, session) => {
      const allowed = pages.allows(request.url);
      const answer = allowed
        ? send("Fetch.continueRequest", { requestId }, session)
        : send("Fetch.failRequest", { requestId, errorReason: "Aborted" }, session);
      answer.catch(() => {});
      if (!allowed) onNotice(notPart);
    },
  };
  const send = await connect(address, (method, params, session) => events[method]?.(params, session), gone);
  const onTab = (method, params, ms) => send(method, params, tab.session, ms);

  // The documents of one target, and of each frame of another process below it.
  const childFrames = { autoAttach: true, waitForDebuggerOnStart: true, flatten: true, filter: [{ type: "iframe" }, { exclude: true }] };
  async function guard(session) {
    await send("Fetch.enable", { patterns: [{ urlPattern: "*", resourceType: "Document" }] }, session);
    // A service worker answers a page load without a request to pause, one another origin left in
    // the profile included.
    // It takes effect only with the Network domain on, whose own events and buffers are not wanted.
    await send("Network.enable", { maxTotalBufferSize: 0, maxResourceBufferSize: 0 }, session);
    await send("Network.setBypassServiceWorker", { bypass: true }, session);
    await send("Target.setAutoAttach", childFrames, session);
  }

  async function retitle() {
    const answer = await send("Target.getTargetInfo", { targetId: tab.id }).catch(() => null);
    if (!answer) return;
    ({ url, title } = answer.targetInfo);
    onState();
  }

  // Pictures.
  let watching = false;
  let generation = 0;
  let stillTimer;
  // The screencast's frames from a still until it has settled again: { last: { jpeg, input },
  // restarted: when it was, in ms, settling }.
  let held = null;
  let settleTimer;
  let lastMoving = null;
  let shown = null;
  let cast = Promise.resolve();
  // A step that fails is said, since all the viewer would see of it is a view that stays still.
  const inTurn = (step) =>
    (cast = cast.then(step).catch((error) => {
      if (!closing) process.stderr.write(`walk-view: ${error.message}\n`);
    }));

  function picture(kind, jpeg, input) {
    if (kind === moving) {
      if (lastMoving?.equals(jpeg)) return;
      lastMoving = jpeg;
      stillIn(stillAfterMs);
    } else if (shown?.equals(jpeg)) {
      return;
    }
    shown = jpeg;
    onPicture({ kind, width: size.width, height: size.height, input, jpeg });
  }

  const startCast = () =>
    onTab("Page.startScreencast", {
      format: "jpeg",
      quality: 60,
      maxWidth: Math.round(size.width * size.scale),
      maxHeight: Math.round(size.height * size.scale),
    });
  const stopCast = () => {
    clearTimeout(stillTimer);
    clearTimeout(settleTimer);
    held = null;
    return onTab("Page.stopScreencast");
  };

  function settle() {
    const { last } = held;
    held = null;
    if (watching && last) picture(moving, last.jpeg, last.input);
  }

  function settleIn(ms) {
    clearTimeout(settleTimer);
    settleTimer = setTimeout(settle, ms);
  }

  function stillIn(ms) {
    clearTimeout(stillTimer);
    stillTimer = setTimeout(takeStill, ms);
  }

  // The capture of a still at a scale over 1, and the input the browser is taking: neither begins
  // during the other.
  let capture = null;
  let sending = null;

  function takeStill() {
    const taken = generation;
    inTurn(async () => {
      if (taken !== generation) return;
      clearTimeout(settleTimer);
      held = { last: null };
      try {
        await onTab("Page.stopScreencast");
        let captured;
        if (size.scale > 1) capture = new Promise((done) => (captured = done));
        await sending;
        const input = lastInput;
        const { data } = await onTab("Page.captureScreenshot", { format: "jpeg", quality: 85 }, inputMs).finally(() => {
          capture = null;
          captured?.();
        });
        if (taken === generation) picture(sharp, Buffer.from(data, "base64"), input);
      } catch (error) {
        if (!closing && taken === generation) stillIn(stillAgainMs);
        throw error;
      } finally {
        // The frames are let go however the steps before ended.
        held.restarted = Date.now();
        await startCast().finally(() => {
          if (held && !held.settling) settleIn(noFrameMs);
        });
      }
    });
  }

  function show(wanted, fresh) {
    const mine = ++generation;
    watching = false;
    size = wanted;
    sized = false;
    if (fresh) {
      viewing++;
      queue.length = 0;
      lastInput = drawnInput = 0;
      given = [];
    }
    resized = inTurn(async () => {
      if (mine !== generation) return;
      await stopCast();
      const { width, height, scale, mobile, touch } = wanted;
      await onTab("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: scale, mobile });
      await onTab("Emulation.setTouchEmulationEnabled", touch ? { enabled: true, maxTouchPoints: 5 } : { enabled: false });
      if (mine !== generation) return;
      sized = true;
      onState();
      lastMoving = shown = null;
      watching = true;
      clearInterval(titlePoll);
      titlePoll = setInterval(retitle, titleEveryMs);
      await startCast();
    });
  }

  // Input, one command at a time, so none overtakes another or a size asked for before it; a move or
  // a wheel that still waits takes in the next one, so a quick hand never runs ahead of the page.
  const queue = [];
  let taking = false;
  let lastInput = 0;
  // The inputs given that no frame has been drawn after, { n, at }, and the last one that has.
  let given = [];
  let drawnInput = 0;

  // The last input given to the browser before `drawn`, frames being drawn in the order they come.
  function inputBy(drawn) {
    while (given.length && given[0].at <= drawn) drawnInput = given.shift().n;
    return drawnInput;
  }

  function enqueue(input) {
    const waiting = queue.at(-1);
    if (input.joins && waiting?.joins === input.joins) {
      queue.pop();
      if (input.joins === "wheel") {
        input.params.deltaX += waiting.params.deltaX;
        input.params.deltaY += waiting.params.deltaY;
      }
    }
    queue.push(input);
    drain();
  }

  async function drain() {
    if (taking) return;
    taking = true;
    while (queue.length) {
      await resized;
      await capture;
      const next = queue.shift();
      if (!next) break;
      const mine = viewing;
      given.push({ n: next.n, at: Date.now() });
      sending = onTab(next.method, next.params, inputMs).catch(() => {});
      await sending;
      if (mine !== viewing) continue;
      lastInput = Math.max(lastInput, next.n);
    }
    taking = false;
  }

  const inside = ({ x, y }) => size !== null && x >= 0 && y >= 0 && x < size.width && y < size.height;
  // Where a button is let go outside the page, it is let go at its edge: a release that is dropped
  // leaves the button held.
  const onPage = ({ x, y }) => ({
    x: Math.min(Math.max(x, 0), size.width - 1),
    y: Math.min(Math.max(y, 0), size.height - 1),
  });

  const mouseTypes = { down: "mousePressed", up: "mouseReleased", move: "mouseMoved" };
  const touchTypes = { start: "touchStart", move: "touchMove", end: "touchEnd", cancel: "touchCancel" };

  async function historyStep(by) {
    const { currentIndex, entries } = await onTab("Page.getNavigationHistory");
    const entry = entries[currentIndex + by];
    if (entry && pages.allows(entry.url)) await onTab("Page.navigateToHistoryEntry", { entryId: entry.id });
  }

  const navigate = (to) => onTab("Page.navigate", { url: to }).catch(() => {});

  await send("Browser.setDownloadBehavior", { behavior: "deny" });
  await send("Target.setDiscoverTargets", { discover: true });
  await send("Target.setAutoAttach", {
    autoAttach: true,
    waitForDebuggerOnStart: true,
    flatten: true,
    filter: [{ type: "page" }, { exclude: true }],
  });
  await tabFound;
  await onTab("Page.enable");
  await onTab("Page.addScriptToEvaluateOnNewDocument", { source: steadyCaret });
  await guard(tab.session);

  return {
    open: navigate,
    watch: (wanted) => show(wanted, true),
    resize: (wanted) => show(wanted, false),
    unwatch() {
      generation++;
      watching = false;
      clearInterval(titlePoll);
      inTurn(stopCast);
    },
    mouse({ n, event, x, y, button = "none", buttons = 0, clicks = 0, modifiers = 0 }) {
      const at = event === "up" && size ? onPage({ x, y }) : { x, y };
      if (!inside(at)) return;
      enqueue({
        n,
        method: "Input.dispatchMouseEvent",
        params: { type: mouseTypes[event], ...at, button, buttons, clickCount: clicks, modifiers },
        joins: event === "move" && "mouse",
      });
    },
    wheel({ n, x, y, dx, dy, modifiers = 0 }) {
      if (!inside({ x, y })) return;
      enqueue({ n, method: "Input.dispatchMouseEvent", params: { type: "mouseWheel", x, y, deltaX: dx, deltaY: dy, modifiers }, joins: "wheel" });
    },
    touch({ n, event, points = [], modifiers = 0 }) {
      const ends = event === "end" || event === "cancel";
      if (!ends && (points.length === 0 || !points.every(inside))) return;
      const touchPoints = ends ? [] : points.map(({ x, y, id }) => ({ x, y, id }));
      enqueue({ n, method: "Input.dispatchTouchEvent", params: { type: touchTypes[event], touchPoints, modifiers }, joins: event === "move" && "touch" });
    },
    key({ n, event, key, code: keyName = "", keyCode = 0, modifiers = 0, text, location = 0 }) {
      // Enter types a line break unless Alt, Control or Meta is held, and a form sends on it.
      const typed = text ?? (key === "Enter" && !(modifiers & 7) ? "\r" : undefined);
      const down = typed ? "keyDown" : "rawKeyDown";
      enqueue({
        n,
        method: "Input.dispatchKeyEvent",
        params: {
          type: event === "up" ? "keyUp" : down,
          key,
          code: keyName,
          windowsVirtualKeyCode: keyCode,
          nativeVirtualKeyCode: keyCode,
          modifiers,
          location,
          ...(event === "down" && typed && { text: typed, unmodifiedText: typed }),
        },
      });
    },
    text: ({ n, text }) => enqueue({ n, method: "Input.insertText", params: { text } }),
    go(to) {
      const target = URL.canParse(to, url) ? new URL(to, url).href : to;
      if (pages.allows(target)) navigate(target);
      else onNotice(notPart);
    },
    back: () => historyStep(-1).catch(() => {}),
    forward: () => historyStep(1).catch(() => {}),
    reload: () => onTab("Page.reload").catch(() => {}),
    state: () => ({ url, title, loading, size: sized ? size : null }),
    asking: () => asking,
    async close() {
      closing = true;
      clearTimeout(stillTimer);
      clearTimeout(settleTimer);
      clearInterval(titlePoll);
      child.kill("SIGTERM");
      await Promise.race([exited, sleep(5000, undefined, { ref: false }).then(() => child.kill("SIGKILL"))]);
      await exited;
    },
  };
}

const notPart = "That page is not part of this walk.";
