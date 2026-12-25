// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: what WebKit sends off
// localhost while two windows, each navigating there every 15 ms, are open and then closed with
// their browser. The page and the two servers are proto-capture.test.mjs's own, and the rounds
// take turns: one with the way out ("guarded"), the next with the route alone ("plain"), so both
// meet the same load. It asserts nothing and prints `DIAG` lines: each request the second server
// took, when against the windows' first blocks and the shut, its headers and, given a protocol log
// (DEBUG=pw:protocol, DEBUG_FILE), what the protocol said of each request of such a round.
import { closeSync, fstatSync, openSync, readSync } from "node:fs";
import { createServer } from "node:http";
import { setTimeout as sleep } from "node:timers/promises";
import { lacking } from "./proto.mjs";

const listen = (server, host) => new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(0, host, () => resolve(server.address().port));
});

const kept = ["host", "connection", "referer", "sec-fetch-dest", "sec-fetch-mode", "sec-fetch-site", "upgrade-insecure-requests", "proxy-connection", "accept", "cache-control"];

// proto-capture.test.mjs's fixture, its /page and /report alone: one handler on both servers.
async function fixture(t) {
  const sent = [];
  const site = {};
  const handler = (request, response) => {
    const url = new URL(request.url, `http://${request.headers.host}`);
    const query = Object.fromEntries(url.searchParams);
    if (url.origin === site.origin) {
      sent.push({ at: Date.now(), url: request.url, port: request.socket.remotePort, headers: Object.fromEntries(kept.filter((name) => name in request.headers).map((name) => [name, request.headers[name]])) });
    }
    if (url.pathname === "/report") {
      const end = () => {
        response.writeHead(204);
        response.end();
      };
      const slow = Number(query.slow ?? 0);
      return slow ? setTimeout(end, slow) : end();
    }
    if (url.pathname !== "/page") {
      response.writeHead(404);
      return response.end("not found");
    }
    const report = `const cls = matchMedia("(min-width: 1200px)").matches ? "wide" : matchMedia("(min-width: 600px)").matches ? "medium" : "narrow";
      const fields = { width: innerWidth, height: innerHeight, scale: devicePixelRatio, cls, overlay: typeof window.__protoOverlay, tag: "", slow: ${JSON.stringify(query.slow ?? "0")} };
      document.write('<img alt="" src="/report?' + new URLSearchParams(fields) + '">');
      if (${JSON.stringify(query.away ?? "")} === cls) location.href = ${JSON.stringify(`${site.other}page`)};
      if (${JSON.stringify(query.every ?? "")}) setInterval(() => (location.href = ${JSON.stringify(`${site.other}page`)}), ${Number(query.every ?? 0) || 1000});`;
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
    return response.end(`<!doctype html><meta name="viewport" content="width=device-width"><title>page</title><style>
      html, body { margin: 0 }
      body { background: rgb(200, 0, 0); }
      @media (min-width: 600px) { body { background: rgb(0, 200, 0) } }
      @media (min-width: 1200px) { body { background: rgb(0, 0, 200) } }
      #box { position: absolute; left: 20px; top: 40px; width: 200px; height: 100px; background: rgb(250, 200, 0) }
      #wide-only { display: none }
      @media (min-width: 1200px) { #wide-only { display: block; position: absolute; left: 300px; top: 40px; width: 120px; height: 60px; background: white } }
      #class { position: absolute; left: 20px; top: 200px; margin: 0; font: 16px sans-serif }
      #class::after { content: "narrow" }
      @media (min-width: 600px) { #class::after { content: "medium" } }
      @media (min-width: 1200px) { #class::after { content: "wide" } }
    </style><div id="box"></div><div id="wide-only"></div><p id="class"></p><script>${report}</script>`);
  };
  const servers = [createServer(handler), createServer(handler)];
  site.url = `http://127.0.0.1:${await listen(servers[0], "127.0.0.1")}/`;
  site.other = `http://[::1]:${await listen(servers[1], "::1")}/`;
  site.origin = new URL(site.other).origin;
  t.after(() => Promise.all(servers.map((server) => new Promise((resolve) => {
    server.closeAllConnections();
    server.close(resolve);
  }))));
  return { ...site, sent };
}

const offLocalhost = (address) => address.hostname !== "127.0.0.1" && address.hostname !== "localhost";

// What launched.mjs's route would do with a request: block it, or let it on and why.
function reading(request) {
  try {
    if (!request.isNavigationRequest()) return "on: not a navigation";
    return request.frame().parentFrame() === null ? "block" : "on: a child frame's";
  } catch (error) {
    return `on: frame() threw ${error.message.split("\n")[0]}`;
  }
}

// launched.mjs's route with no way out.
async function plainContext(browser, options, onBlocked) {
  const context = await browser.newContext(options);
  await context.route(offLocalhost, (route) => {
    const request = route.request();
    let mainFrame = false;
    try {
      mainFrame = request.isNavigationRequest() && request.frame().parentFrame() === null;
    } catch {
      mainFrame = false;
    }
    if (!mainFrame) return route.continue();
    onBlocked(request.url());
    return route.fulfill({ status: 204 });
  });
  return context;
}

const clip = (line) => (line.length > 460 ? `${line.slice(0, 460)}...` : line);

// One protocol line as { at, target, method, params, line }, a WebKit page's message unwrapped.
function message(line) {
  const brace = line.indexOf("{");
  if (brace < 0) return null;
  let outer;
  try {
    outer = JSON.parse(line.slice(brace));
  } catch {
    return null;
  }
  const at = Date.parse(line.slice(0, 24));
  let inner = outer;
  let target = outer.sessionId ?? "";
  if ((outer.method === "Target.sendMessageToTarget" || outer.method === "Target.dispatchMessageFromTarget") && typeof outer.params?.message === "string") {
    target = outer.params.targetId ?? "";
    try {
      inner = JSON.parse(outer.params.message);
    } catch {
      return null;
    }
  } else if (outer.params?.targetInfo?.targetId) {
    target = outer.params.targetInfo.targetId;
  } else if (outer.params?.targetId) {
    target = outer.params.targetId;
  }
  return { at, target, method: inner.method ?? "", params: inner.params ?? {}, line };
}

// What the protocol said of each request to `origin` in a round's lines: how many went each way,
// the lines of each request that was let on or answered by a server, and the targets made and
// ended near the moments in `moments`.
function protocolOf(text, origin, moments) {
  const messages = text.split("\n").map(message).filter(Boolean);
  const requests = new Map();
  for (const each of messages) {
    if (!each.method.startsWith("Network.") && !each.method.startsWith("Fetch.")) continue;
    const id = each.params.requestId ?? each.params.networkId;
    if (!id) continue;
    const key = `${each.target} ${id}`;
    const address = each.params.request?.url ?? "";
    let one = requests.get(key);
    if (!one) requests.set(key, (one = { key, address: "", steps: [], lines: [] }));
    if (address) one.address = address;
    const name = each.method.replace(/^(Network|Fetch)\./, "");
    one.steps.push(name === "responseReceived" ? `responseReceived ${each.params.response?.status}` : name);
    one.lines.push(each.line);
  }
  const mine = [...requests.values()].filter((one) => one.address.startsWith(origin));
  const ways = new Map();
  for (const one of mine) ways.set(one.steps.join(" > "), (ways.get(one.steps.join(" > ")) ?? 0) + 1);
  const out = [`${mine.length} requests to it in the protocol`];
  for (const [way, times] of [...ways].sort((a, b) => b[1] - a[1]).slice(0, 12)) out.push(`  ${times} x ${way}`);
  const odd = mine.filter((one) => one.steps.some((step) => /^(interceptWithRequest|interceptContinue|continueRequest)$/.test(step) || (step.startsWith("responseReceived") && step !== "responseReceived 204")));
  out.push(`${odd.length} of them let on or answered by a server`);
  for (const one of odd.slice(0, 5)) {
    out.push(`  request ${one.key}:`);
    for (const line of one.lines.slice(0, 12)) out.push(`    ${clip(line)}`);
  }
  for (const moment of moments.slice(0, 3)) {
    const near = messages.filter((each) => each.at >= moment - 250 && each.at <= moment + 60 && (/^Target\.(targetCreated|targetDestroyed|didCommitProvisionalTarget|resume)$/.test(each.method) || /^Network\.(setInterceptionEnabled|addInterception|requestWillBeSent|requestIntercepted|interceptRequestWithResponse|interceptWithRequest|responseReceived|loadingFailed)$/.test(each.method)));
    out.push(`near the request taken at ${new Date(moment).toISOString()}: ${near.length} lines from 250 ms before to 60 ms after`);
    for (const each of near.slice(-60)) out.push(`    ${each.line.slice(11, 24)} ${each.target} ${each.method}${each.params.requestId ? ` ${each.params.requestId}` : ""}${each.params.targetInfo ? ` ${JSON.stringify(each.params.targetInfo)}` : ""}${each.params.request?.url ? ` ${each.params.request.url}` : ""}${each.params.response ? ` ${each.params.response.status}` : ""}${each.params.errorText ? ` ${each.params.errorText}` : ""}`);
  }
  return out;
}

const middle = (numbers) => [...numbers].sort((a, b) => a - b)[Math.floor(numbers.length / 2)] ?? "none";

export async function closedWhole(t, { engine, rounds, within = 120_000, watch = false, protocolFile = "" }) {
  const say = (text) => console.log(`DIAG ${engine}${watch ? " watched" : ""}: ${text}`);
  const { launchedDriver } = await import("../../../toolkits/frontend/proto/launched.mjs");
  const availability = await launchedDriver(engine).available();
  if (!availability.available) return lacking(t, availability.reason);
  const site = await fixture(t);
  const started = Date.now();
  const totals = Object.fromEntries(["guarded", "plain"].map((mode) => [mode, { rounds: 0, windows: 0, before: 0, after: 0, late: 0, blockedIn: [], closeIn: [], letOn: 0, detailed: 0 }]));
  let offset = 0;
  for (let round = 0; round < rounds && Date.now() - started < within; round++) {
    const mode = round % 2 === 0 ? "guarded" : "plain";
    const total = totals[mode];
    const from = Date.now();
    const mark = site.sent.length;
    const launched = await import(`../../../toolkits/frontend/proto/launched.mjs?diag-${engine}-${watch}-${round}`);
    const browser = await launched.launchedDriver(engine, { headless: true }).launch();
    const windows = [];
    let late = false;
    let shut;
    let shutAt;
    try {
      const firsts = [];
      for (const width of [390, 1440]) {
        const made = { width, blocks: [], routed: [], events: [] };
        firsts.push(new Promise((resolve) => (made.first = resolve)));
        const onBlocked = () => {
          made.blocks.push(Date.now());
          made.first();
        };
        const options = { viewport: { width, height: 844 } };
        made.context = mode === "plain" ? await plainContext(browser, options, onBlocked) : await launched.guardedContext(browser, options, onBlocked);
        if (watch) {
          await made.context.route(offLocalhost, (route) => {
            made.routed.push({ at: Date.now(), does: reading(route.request()) });
            return route.fallback();
          });
          const note = (kind, url, more) => {
            if (url.startsWith(site.other)) made.events.push({ at: Date.now(), kind, more });
          };
          made.context.on("request", (request) => note("request", request.url(), request.isNavigationRequest() ? "navigation" : "not a navigation"));
          made.context.on("response", (response) => note("response", response.url(), String(response.status())));
          made.context.on("requestfailed", (request) => note("failed", request.url(), request.failure()?.errorText ?? ""));
        }
        made.page = await made.context.newPage();
        windows.push(made);
        made.page.goto(`${site.url}page?away=${width < 600 ? "narrow" : "wide"}&slow=1500&every=15`).catch(() => {});
      }
      let timer;
      late = await Promise.race([
        Promise.all(firsts).then(() => false),
        new Promise((resolve) => (timer = setTimeout(() => resolve(true), 20_000))),
      ]);
      clearTimeout(timer);
      if (mode === "guarded") launched.shutAllGuarded();
      shutAt = Date.now();
      await sleep(50);
      for (let turn = 0; turn < 3; turn++) await new Promise((resolve) => setImmediate(resolve));
      shut = site.sent.length;
    } finally {
      await browser.close();
    }
    const closed = Date.now();
    await sleep(150);
    total.rounds++;
    total.windows += windows.length;
    if (late) total.late++;
    else total.blockedIn.push(shutAt - from);
    total.closeIn.push(closed - shutAt);
    const before = site.sent.slice(mark, shut);
    const after = site.sent.slice(shut);
    total.before += before.length;
    total.after += after.length;
    let text = "";
    if (protocolFile) {
      const file = openSync(protocolFile, "r");
      const size = fstatSync(file).size;
      if (round < 2 || (before.length + after.length > 0 && total.detailed < 3)) {
        const chunk = Buffer.alloc(size - offset);
        readSync(file, chunk, 0, chunk.length, offset);
        text = chunk.toString("utf8");
      }
      closeSync(file);
      offset = size;
    }
    const letOn = windows.flatMap((made) => made.routed.filter((one) => one.does !== "block").map((one) => `${made.width} +${one.at - from} ${one.does}`));
    total.letOn += letOn.length;
    if (round < 2 || before.length || after.length || late || letOn.length) {
      say(`round ${round} ${mode}${late ? " NOT all blocked in 20 s" : ""}: first blocks ${windows.map((made) => `${made.width} +${made.blocks.length ? made.blocks[0] - from : "none"} of ${made.blocks.length}`).join(", ")}; shut +${shutAt - from}; closed +${closed - from}; the second server took ${before.length} before the shut, ${after.length} after${watch ? `; routed ${windows.map((made) => made.routed.length).join(", ")}, let on by the route's reading ${letOn.length}` : ""}`);
    }
    for (const each of letOn.slice(0, 6)) say(`round ${round} ${mode} LET ON ${each}`);
    for (const each of [...before, ...after]) {
      say(`round ${round} ${mode} SENT ${each.url} +${each.at - from}, ${each.at <= shutAt ? `${shutAt - each.at} ms before` : `${each.at - shutAt} ms after`} the shut, from port ${each.port}, ${JSON.stringify(each.headers)}`);
      for (const made of windows) {
        const near = (list) => list.filter((one) => Math.abs(one.at - each.at) <= 250);
        if (watch) say(`round ${round} ${mode} window ${made.width} within 250 ms of it: routed ${near(made.routed).map((one) => `+${one.at - from} ${one.does}`).join("; ") || "none"}; events ${near(made.events).slice(0, 16).map((one) => `${one.kind} +${one.at - from} ${one.more}`).join("; ") || "none"}`);
      }
    }
    if (text) {
      if (before.length + after.length > 0) total.detailed++;
      for (const line of protocolOf(text, site.origin, [...before, ...after].map((each) => each.at))) say(`round ${round} ${mode} protocol: ${line}`);
    }
  }
  for (const [mode, total] of Object.entries(totals)) {
    say(`TOTAL ${mode}: rounds ${total.rounds}, windows ${total.windows}, sent before the shut ${total.before}, after it ${total.after}, rounds not all blocked in 20 s ${total.late}, all blocked in a middle ${middle(total.blockedIn)} ms and at most ${Math.max(0, ...total.blockedIn)} ms, closed in a middle ${middle(total.closeIn)} ms${watch ? `, let on by the route's reading ${total.letOn}` : ""}`);
  }
  say(`in ${Date.now() - started} ms`);
}
