// The walk view's server: the view's files and its one WebSocket on 127.0.0.1, the key and the one
// viewer. scripts/walk-view's `serve` runs it.
//
//   await serve({ page });         runs until a signal or the browser's end, then exits the process
//   await serve({ trying: true }); the same on the try page (try/), keeping each connection's delay
//                                  figures when it ends
//
// HTTP: the files in view/, "/" its index.html, with no key, since they say nothing of the task.
// And /status, with the key in the header Walk-View-Key, else 401: { mode: "try" or "walk", task,
// page, since, idle_seconds, dialog (a question of the page's own is open) }.
// The WebSocket is /socket. A request carrying Tailscale-Funnel-Request, which Tailscale adds to
// what comes from the internet, and a WebSocket whose Origin's host is not its Host are refused
// 403.
//
// The view sends JSON text messages with a `type`. One over 64 KiB, malformed or of an unknown type
// closes the connection with 1008 (over 1 MiB, ws's own 1009); before the hello, anything but a
// right one and no longer than 64 KiB closes it with 4401:
//   hello   key, width, height, scale, touch, mobile? (else touch), viewer? (on an automatic retry,
//           the number it had); first, within 5 s, else 4401. At most 8 connections wait for
//           theirs, a ninth closed with 1013
//   ack     number: a picture's, which acknowledges those before it too
//   mouse   n, event (down, up, move), x, y, button?, buttons?, clicks?, modifiers?
//   wheel   n, x, y, dx, dy, modifiers?
//   touch   n, event (start, move, end, cancel), points? [{ id, x, y }], modifiers?
//   key     n, event (down, up), key, code?, keyCode?, modifiers?, text?, location?
//   text    n, text (at most 10,000 characters)
//   size    width, height, scale, touch, mobile? (else touch)
//   go      url, or a path on the page's origin
//   back, forward, reload, ping
//   delay   presses, median?, slowest? (ms, over the last 50 presses), width, height (the view's
//           own), touch: a try's figures so far
// Coordinates are the page's CSS pixels and `modifiers` the DevTools protocol's bits (Alt 1,
// Control 2, Meta 4, Shift 8). `n` rises with each input. A width or height is held to 120..7680
// and a scale to 0.5..4.
//
// The server sends:
//   ready   viewer: this viewer's number, rising by one; a new right hello takes the view over.
//           try: true on the try page
//   state   url, title, loading, size { width, height, scale, mobile, touch }, pointing, picked,
//           pages (those it may open)
//   notice  text
//   moved   then closed with 4409: a later viewer has the view, or the retry's number is older
//   bye     why ("over": the view was ended; "stopped": its browser ended), then closed with 1001
//   pong
// and each picture as one binary message: one byte (0 moving, 1 sharp), four unsigned 32-bit
// big-endian numbers (its number, the page's CSS width and height, and the number of the last input
// it was made after, as browser.mjs says), then the JPEG. At most 2 are on their way at once; a
// newer one replaces one that waits.
//
// A view with no input (mouse, wheel, touch, key, text, go, back, forward, reload) for 240 polls
// ends itself: four hours at the minute it polls by.
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { createServer, STATUS_CODES } from "node:http";
import { homedir } from "node:os";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkPortFree, chromeBinary, startBrowser } from "./browser.mjs";
import { pagesRule } from "./pages.mjs";
import { checkRuntimeDir, removeState, runtimeDir, writeState } from "./runtime.mjs";
import { keepFigures, serveTryPage } from "./try/tries.mjs";

const helloMs = 5000;
const pollEveryMs = 60_000;
const idlePolls = 240;
const acts = new Set(["mouse", "wheel", "touch", "key", "text", "go", "back", "forward", "reload"]);
const mostWaiting = 8;
const messageLimit = 64 * 1024;
const picturesOnTheirWay = 2;

const badKey = 4401;
const movedOn = 4409;
const badMessage = 1008;
const goingAway = 1001;
const tryLater = 1013;

// The class of the view's WebSocket server; throws when servers/install has not brought it.
export async function webSocketServer() {
  try {
    const { WebSocketServer } = await import(new URL("../../../servers/node_modules/ws/wrapper.mjs", import.meta.url));
    return WebSocketServer;
  } catch (error) {
    if (error.code !== "ERR_MODULE_NOT_FOUND") throw error;
    throw new Error("ws is not installed: run servers/install");
  }
}

// What fits the four bytes of a picture's header.
const count = (value) => Number.isInteger(value) && value >= 0 && value <= 0xffffffff;
const number = Number.isFinite;
const flag = (value) => typeof value === "boolean";
const words = (longest) => (value) => typeof value === "string" && value.length <= longest;
const oneOf = (...values) => (value) => values.includes(value);
const optional = (check) => (value) => value === undefined || check(value);
const fields = (shape) => (value) =>
  value !== null && typeof value === "object" && Object.entries(shape).every(([name, check]) => check(value[name]));
const listOf = (check, longest) => (value) => Array.isArray(value) && value.length <= longest && value.every(check);

const sized = { width: number, height: number, scale: number, touch: flag, mobile: optional(flag) };
const modifiers = optional(count);
const shapes = new Map(
  Object.entries({
    hello: { key: words(64), viewer: optional(count), ...sized },
    ack: { number: count },
    mouse: {
      n: count,
      event: oneOf("down", "up", "move"),
      x: number,
      y: number,
      button: optional(oneOf("none", "left", "middle", "right")),
      buttons: optional(count),
      clicks: optional(count),
      modifiers,
    },
    wheel: { n: count, x: number, y: number, dx: number, dy: number, modifiers },
    touch: {
      n: count,
      event: oneOf("start", "move", "end", "cancel"),
      points: optional(listOf(fields({ id: count, x: number, y: number }), 10)),
      modifiers,
    },
    key: {
      n: count,
      event: oneOf("down", "up"),
      key: words(64),
      code: optional(words(64)),
      keyCode: optional(count),
      modifiers,
      text: optional(words(16)),
      location: optional(count),
    },
    text: { n: count, text: words(10_000) },
    size: sized,
    go: { url: words(2048) },
    back: {},
    forward: {},
    reload: {},
    ping: {},
    delay: { presses: count, median: optional(count), slowest: optional(count), width: count, height: count, touch: flag },
  }).map(([type, shape]) => [type, fields(shape)]),
);

// The message `data` holds, or null when it is not one the view may send.
function read(data, binary) {
  if (binary || data.length > messageLimit) return null;
  let message;
  try {
    message = JSON.parse(data);
  } catch {
    return null;
  }
  return shapes.get(message?.type)?.(message) ? message : null;
}

const between = (value, least, most) => Math.min(Math.max(value, least), most);
const sizeOf = ({ width, height, scale, touch, mobile = touch }) => ({
  width: between(Math.round(width), 120, 7680),
  height: between(Math.round(height), 120, 7680),
  scale: between(scale, 0.5, 4),
  mobile,
  touch,
});

const digest = (text) => createHash("sha256").update(text).digest();

const types = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8" };

function viewFiles() {
  const dir = fileURLToPath(new URL("view/", import.meta.url));
  const files = new Map(readdirSync(dir).map((name) => [`/${name}`, { type: types[extname(name)], body: readFileSync(join(dir, name)) }]));
  files.set("/", files.get("/index.html"));
  return files;
}

// The headers of every answer. The WebSocket's address is spelled out, since 'self' alone does not
// cover ws: in every browser.
function headers(request) {
  const host = /^[\w.[\]:-]+$/.test(request.headers.host ?? "") ? ` ws://${request.headers.host}` : "";
  return {
    "Content-Security-Policy": `default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'${host}; img-src blob:; frame-ancestors 'none'`,
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "Cache-Control": "no-store",
  };
}

// The request's path as it is written: one like "//" is no URL to parse.
const pathOf = (request) => request.url.split("?", 1)[0];

const funnelled = (request) => request.headers["tailscale-funnel-request"] !== undefined;

const sameOrigin = ({ headers: { origin, host } }) => URL.canParse(origin ?? "") && new URL(origin).host === host;

const portFrom = (value, fallback) => (value === undefined || value === "" ? fallback : Number(value));

export async function serve({ page, trying = false }) {
  const env = process.env;
  const pages = pagesRule(trying ? await serveTryPage() : page);
  const WebSocketServer = await webSocketServer();
  const dir = runtimeDir(env);
  checkRuntimeDir(dir);
  const binary = chromeBinary();
  const files = viewFiles();

  let browser;
  let key;
  let ending = false;
  let viewer = null;
  let latest = 0;
  let since;
  let lastInput;
  const idleSeconds = () => Math.floor((Date.now() - lastInput) / 1000);
  const waiting = new Set();

  const end = async (why, status, reason) => {
    if (ending) return;
    ending = true;
    if (reason) process.stderr.write(`walk-view: ${reason}\n`);
    server.close();
    for (const socket of waiting) socket.terminate();
    viewer?.leave();
    const last = viewer?.socket;
    if (last) {
      const closed = new Promise((done) => last.once("close", done));
      last.send(JSON.stringify({ type: "bye", why }));
      last.close(goingAway);
      setTimeout(() => last.terminate(), 1000).unref();
      await closed;
    }
    if (key) removeState(dir, key);
    await browser?.close();
    process.exit(status);
  };
  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => end("over", 0));

  const keyed = (given) => Boolean(key) && timingSafeEqual(digest(given ?? ""), digest(key));
  const status = () => ({
    mode: trying ? "try" : "walk",
    task: null,
    page: browser.state().url,
    since,
    idle_seconds: idleSeconds(),
    dialog: browser.asking(),
  });

  const server = createServer((request, response) => {
    const answer = (code, type, body) => {
      response.writeHead(code, { ...headers(request), "Content-Type": type });
      response.end(body);
    };
    const refuse = (code) => answer(code, "text/plain", `${STATUS_CODES[code]}\n`);
    if (funnelled(request)) return refuse(403);
    if (request.method !== "GET" && request.method !== "HEAD") return refuse(405);
    if (pathOf(request) === "/status") {
      if (!keyed(request.headers["walk-view-key"])) return refuse(401);
      return answer(200, "application/json", `${JSON.stringify(status())}\n`);
    }
    const file = files.get(pathOf(request));
    return file ? answer(200, file.type, file.body) : refuse(404);
  });
  const sockets = new WebSocketServer({ noServer: true, maxPayload: 1024 * 1024, perMessageDeflate: false });
  sockets.on("headers", (lines, request) => lines.push(...Object.entries(headers(request)).map(([name, value]) => `${name}: ${value}`)));
  server.on("upgrade", (request, socket, head) => {
    socket.on("error", () => {});
    let status = 0;
    if (funnelled(request) || !sameOrigin(request)) status = 403;
    else if (pathOf(request) !== "/socket") status = 404;
    else if (!key || ending) status = 503;
    if (status) {
      const lines = Object.entries({ ...headers(request), Connection: "close", "Content-Length": 0 });
      socket.end(`HTTP/1.1 ${status} ${STATUS_CODES[status]}\r\n${lines.map(([name, value]) => `${name}: ${value}\r\n`).join("")}\r\n`);
      return;
    }
    sockets.handleUpgrade(request, socket, head, arrive);
  });

  // A connection that has yet to say who it is: sent nothing until a right hello.
  function arrive(socket) {
    socket.on("error", () => {});
    if (waiting.size >= mostWaiting) return socket.close(tryLater);
    waiting.add(socket);
    const refuse = (code) => {
      clearTimeout(timer);
      waiting.delete(socket);
      socket.off("message", first);
      socket.close(code);
    };
    const timer = setTimeout(refuse, helloMs, badKey);
    const first = (data, binary) => {
      if (data.length > messageLimit) return refuse(badMessage);
      const message = read(data, binary);
      if (message?.type !== "hello" || !keyed(message.key)) return refuse(badKey);
      clearTimeout(timer);
      waiting.delete(socket);
      socket.off("message", first);
      greet(socket, message);
    };
    socket.on("message", first);
    socket.on("close", () => {
      clearTimeout(timer);
      waiting.delete(socket);
    });
  }

  // Keeps what a try's connection measured, once.
  function left(figures) {
    if (trying && figures) keepFigures(env, figures);
  }

  function dismiss(socket) {
    socket.send(JSON.stringify({ type: "moved" }));
    socket.close(movedOn);
  }

  function greet(socket, hello) {
    if (hello.viewer !== undefined && latest > hello.viewer) return dismiss(socket);
    if (viewer) {
      viewer.leave();
      dismiss(viewer.socket);
    }
    viewer = newViewer(socket);
    socket.on("message", (data, binary) => {
      if (viewer?.socket !== socket) return;
      const message = read(data, binary);
      if (!message || message.type === "hello") return socket.close(badMessage);
      take(message);
    });
    socket.on("close", () => {
      if (viewer?.socket !== socket) return;
      viewer.leave();
      viewer = null;
      browser.unwatch();
    });
    viewer.send({ type: "ready", viewer: ++latest, ...(trying && { try: true }) });
    // Its first state follows once the page has its size.
    browser.watch(sizeOf(hello));
  }

  function newViewer(socket) {
    const onTheirWay = new Set();
    let next = null;
    let pictures = 0;
    let said = "";
    let figures = null;
    const send = (message) => socket.send(JSON.stringify(message));
    const transmit = ({ kind, width, height, input, jpeg }) => {
      const head = Buffer.alloc(17);
      head[0] = kind;
      [++pictures, width, height, input].forEach((value, i) => head.writeUInt32BE(value, 1 + 4 * i));
      onTheirWay.add(pictures);
      socket.send(Buffer.concat([head, jpeg]));
    };
    return {
      socket,
      send,
      measured({ presses, median = null, slowest = null, width, height, touch }) {
        figures = { width, height, touch, presses, median_ms: median, slowest_ms: slowest };
      },
      leave() {
        left(figures);
        figures = null;
      },
      state() {
        const state = { type: "state", ...browser.state(), pointing: false, picked: null, pages: [pages.start] };
        const text = JSON.stringify(state);
        if (state.size === null || text === said) return;
        said = text;
        socket.send(text);
      },
      picture(picture) {
        if (onTheirWay.size < picturesOnTheirWay) transmit(picture);
        else next = picture;
      },
      ack(acked) {
        for (const sent of onTheirWay) if (sent <= acked) onTheirWay.delete(sent);
        if (!next || onTheirWay.size >= picturesOnTheirWay) return;
        transmit(next);
        next = null;
      },
    };
  }

  function take(message) {
    if (acts.has(message.type)) lastInput = Date.now();
    switch (message.type) {
      case "ack":
        return viewer.ack(message.number);
      case "ping":
        return viewer.send({ type: "pong" });
      case "delay":
        return viewer.measured(message);
      case "size":
        return browser.resize(sizeOf(message));
      case "go":
        return browser.go(message.url);
      default:
        // mouse, wheel, touch, key, text, back, forward and reload are the browser's own.
        return browser[message.type](message);
    }
  }

  const port = portFrom(env.WALK_VIEW_PORT, 7979);
  await new Promise((done, failed) => {
    server.once("error", (error) =>
      failed(error.code === "EADDRINUSE" ? new Error(`127.0.0.1:${port} is taken by another program; stop it first`) : error),
    );
    server.listen(port, "127.0.0.1", done);
  });
  const browserPort = portFrom(env.WALK_VIEW_BROWSER_PORT, 9222);
  await checkPortFree(browserPort);
  browser = await startBrowser({
    binary,
    port: browserPort,
    profile: join(env.HOME || homedir(), ".local", "share", "agent-team", "agent-chrome"),
    pages,
    onPicture: (picture) => viewer?.picture(picture),
    onState: () => viewer?.state(),
    onNotice: (text) => viewer?.send({ type: "notice", text }),
    onGone: () => end("stopped", 1, "Chromium ended, so the walk view stops"),
  });
  key = randomBytes(16).toString("base64url");
  lastInput = Date.now();
  since = new Date(lastInput).toISOString();
  writeState(dir, { key, pid: process.pid, port: server.address().port, since });
  const pollMs = Number(env.WALK_VIEW_POLL_MS) || pollEveryMs;
  setInterval(() => {
    if (Date.now() - lastInput >= idlePolls * pollMs) end("over", 0, "no input for too long, so the walk view ends");
  }, pollMs);
  process.stdout.write(`walk-view: serving on http://127.0.0.1:${server.address().port}/\n`);
  browser.open(pages.start);
}
