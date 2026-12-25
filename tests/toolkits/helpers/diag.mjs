// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: what WebKit sends off
// localhost while two guarded windows, each navigating there every 15 ms, are open and then closed
// with their browser, with the way out ("guarded") and with the route alone ("plain"). It asserts
// nothing and prints `DIAG` lines: each request the second server took, when against the windows'
// first blocks and the shut, its headers, the context's request events for it and, given a
// protocol log (DEBUG=pw:protocol, DEBUG_FILE), the protocol's lines for it.
import { closeSync, fstatSync, openSync, readSync } from "node:fs";
import { createServer } from "node:http";
import { setTimeout as sleep } from "node:timers/promises";
import { lacking } from "./proto.mjs";

const listen = (server, host) => new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(0, host, () => resolve(server.address().port));
});

const kept = ["host", "connection", "referer", "sec-fetch-dest", "sec-fetch-mode", "sec-fetch-site", "upgrade-insecure-requests", "proxy-connection", "accept"];

async function fixture(t) {
  const sent = [];
  const site = {};
  const main = createServer((request, response) => {
    const url = new URL(request.url, "http://127.0.0.1");
    if (url.pathname === "/report") {
      setTimeout(() => {
        response.writeHead(204);
        response.end();
      }, 1500);
      return;
    }
    if (url.pathname !== "/page") {
      response.writeHead(404);
      response.end();
      return;
    }
    const away = `${site.other}page?r=${Number(url.searchParams.get("r"))}&w=${Number(url.searchParams.get("w"))}`;
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
    response.end(`<!doctype html><title>page</title><p>page</p><script>
      document.write('<img alt="" src="/report">');
      let n = 0;
      const away = () => (location.href = ${JSON.stringify(away)} + (${url.searchParams.get("count") === "1"} ? "&n=" + n++ : ""));
      away();
      setInterval(away, 15);
    </script>`);
  });
  const second = createServer((request, response) => {
    sent.push({ at: Date.now(), url: request.url, port: request.socket.remotePort, headers: Object.fromEntries(kept.filter((name) => name in request.headers).map((name) => [name, request.headers[name]])) });
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
    response.end("<!doctype html><title>other</title><p>other</p>");
  });
  site.url = `http://127.0.0.1:${await listen(main, "127.0.0.1")}/`;
  site.other = `http://[::1]:${await listen(second, "::1")}/`;
  t.after(() => Promise.all([main, second].map((server) => new Promise((resolve) => {
    server.closeAllConnections();
    server.close(resolve);
  }))));
  return { ...site, sent };
}

const offLocalhost = (address) => address.hostname !== "127.0.0.1" && address.hostname !== "localhost";

// launched.mjs's route with no way out, noting each request it lets on.
async function plainContext(browser, options, onBlocked, made) {
  const context = await browser.newContext(options);
  await context.route(offLocalhost, (route) => {
    const request = route.request();
    let mainFrame = false;
    let threw = "";
    try {
      mainFrame = request.isNavigationRequest() && request.frame().parentFrame() === null;
    } catch (error) {
      threw = error.message.split("\n")[0];
    }
    if (!mainFrame) {
      made.continued.push({ at: Date.now(), url: request.url(), navigation: request.isNavigationRequest(), threw });
      return route.continue();
    }
    onBlocked(request.url());
    return route.fulfill({ status: 204 });
  });
  return context;
}

const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const clip = (line) => (line.length > 420 ? `${line.slice(0, 420)}...` : line);

// The protocol's lines for one address: those that name it, and those of its target that name its
// request id or set the target up, within a second of the request.
function protocolLines(text, address, limit) {
  const lines = text.split("\n");
  const naming = new RegExp(`${escaped(address)}(?!\\d)`);
  const named = lines.filter((line) => naming.test(line));
  const will = named.find((line) => line.includes("Network.requestWillBeSent"));
  if (!will) return [`no Network.requestWillBeSent names it; ${named.length} lines do`, ...named.slice(0, limit).map(clip)];
  const request = /requestId\\?":\\?"([^"\\]+)/.exec(will)?.[1] ?? "";
  const target = /"targetId":"([^"]+)"/.exec(will)?.[1] ?? "";
  const at = Date.parse(will.slice(0, 24));
  const ofRequest = new RegExp(`requestId\\\\?":\\\\?"${escaped(request)}\\\\?"`);
  const setUp = /Target\.(targetCreated|targetDestroyed|didCommitProvisionalTarget|resume)|Network\.(setInterceptionEnabled|addInterception|enable)|provisionalLoad|Page\.navigate/;
  const related = lines.filter((line) => {
    const stamp = Date.parse(line.slice(0, 24));
    if (!(stamp >= at - 400 && stamp <= at + 1000)) return false;
    if (naming.test(line)) return true;
    if (target && !line.includes(`"${target}"`)) return false;
    return (request && ofRequest.test(line)) || setUp.test(line);
  });
  return [`request ${request} of target ${target}; ${related.length} lines`, ...related.slice(0, limit).map(clip)];
}

export async function closedWhole(t, { engine, mode, rounds, count = false, watch = false, protocolFile = "" }) {
  const say = (text) => console.log(`DIAG ${engine} ${mode}${watch ? " watched" : ""}: ${text}`);
  const { launchedDriver } = await import("../../../toolkits/frontend/proto/launched.mjs");
  const availability = await launchedDriver(engine).available();
  if (!availability.available) return lacking(t, availability.reason);
  const site = await fixture(t);
  const started = Date.now();
  const totals = { rounds: 0, windows: 0, before: 0, after: 0, late: 0, detailed: 0 };
  let offset = 0;
  for (let round = 0; round < rounds && Date.now() - started < 200_000; round++) {
    const from = Date.now();
    const mark = site.sent.length;
    const launched = await import(`../../../toolkits/frontend/proto/launched.mjs?diag-${engine}-${mode}-${watch}-${round}`);
    const browser = await launched.launchedDriver(engine, { headless: true }).launch();
    const windows = [];
    let late = false;
    let shut;
    try {
      const firsts = [];
      for (const width of [390, 1440]) {
        const made = { width, blocks: [], routed: [], continued: [], events: [] };
        firsts.push(new Promise((resolve) => (made.first = resolve)));
        const onBlocked = (url) => {
          made.blocks.push({ at: Date.now(), url });
          made.first();
        };
        const options = { viewport: { width, height: 844 } };
        made.context = mode === "plain" ? await plainContext(browser, options, onBlocked, made) : await launched.guardedContext(browser, options, onBlocked);
        if (watch) {
          await made.context.route(offLocalhost, (route) => {
            made.routed.push({ at: Date.now(), url: route.request().url() });
            return route.fallback();
          });
        }
        const note = (kind, url, more) => {
          if (url.startsWith(site.other)) made.events.push({ at: Date.now(), kind, url, more });
        };
        made.context.on("request", (request) => note("request", request.url(), request.isNavigationRequest() ? "navigation" : "not a navigation"));
        made.context.on("response", (response) => note("response", response.url(), String(response.status())));
        made.context.on("requestfailed", (request) => note("failed", request.url(), request.failure()?.errorText ?? ""));
        made.page = await made.context.newPage();
        windows.push(made);
        made.page.goto(`${site.url}page?r=${round}&w=${width}${count ? "&count=1" : ""}`).catch(() => {});
      }
      let timer;
      late = await Promise.race([
        Promise.all(firsts).then(() => false),
        new Promise((resolve) => (timer = setTimeout(() => resolve(true), 20_000))),
      ]);
      clearTimeout(timer);
      if (mode === "guarded") launched.shutAllGuarded();
      shut = Date.now();
      await sleep(50);
    } finally {
      await browser.close();
    }
    const closed = Date.now();
    await sleep(150);
    totals.rounds++;
    totals.windows += windows.length;
    if (late) totals.late++;
    const took = site.sent.slice(mark);
    let text = "";
    if (protocolFile) {
      const file = openSync(protocolFile, "r");
      const size = fstatSync(file).size;
      if ((took.length && totals.detailed < 4) || round === 0) {
        const chunk = Buffer.alloc(size - offset);
        readSync(file, chunk, 0, chunk.length, offset);
        text = chunk.toString("utf8");
      }
      closeSync(file);
      offset = size;
    }
    const firstBlocks = windows.map((made) => `${made.width} +${made.blocks.length ? made.blocks[0].at - from : "none"} of ${made.blocks.length}`).join(", ");
    if (round === 0 || took.length || late) {
      say(`round ${round}${late ? " NOT all blocked in 20 s" : ""}: first blocks ${firstBlocks}; shut +${shut - from}; closed +${closed - from}; the second server took ${took.length}; continued by the route ${windows.map((made) => made.continued.length).join(", ")}`);
    }
    if (round === 0 && text) {
      const first = windows[0].blocks[0]?.url;
      if (first) for (const line of protocolLines(text, first, 40)) say(`round 0 a blocked navigation's protocol: ${line}`);
    }
    for (const each of took) {
      if (each.at <= shut) totals.before++;
      else totals.after++;
      const made = windows.find((one) => each.url.includes(`w=${one.width}`));
      say(`round ${round} SENT ${each.url} +${each.at - from}, ${each.at <= shut ? `${shut - each.at} ms before` : `${each.at - shut} ms after`} the shut, from port ${each.port}, ${JSON.stringify(each.headers)}`);
      if (!made) continue;
      const address = `${site.other.slice(0, -1)}${each.url}`;
      const mine = (list) => list.filter((one) => (count ? one.url === address : Math.abs(one.at - each.at) <= 300));
      say(`round ${round} its window ${made.width}: blocked ${mine(made.blocks).length}${watch ? `, routed ${mine(made.routed).length}` : ""}, continued ${JSON.stringify(mine(made.continued))}, events ${mine(made.events).slice(0, 14).map((one) => `${one.kind} +${one.at - from} ${one.more}`).join("; ")}`);
      if (text && count && totals.detailed < 4) {
        totals.detailed++;
        for (const line of protocolLines(text, address, 70)) say(`round ${round} protocol: ${line}`);
      }
    }
    for (const made of windows) {
      const let_on = made.continued.filter((one) => one.navigation);
      if (let_on.length) say(`round ${round} window ${made.width}: the route let ${let_on.length} navigations on, first ${JSON.stringify(let_on[0])}`);
    }
  }
  say(`TOTAL rounds ${totals.rounds}, windows ${totals.windows}, sent before the shut ${totals.before}, after it ${totals.after}, rounds not all blocked ${totals.late}, in ${Date.now() - started} ms`);
}
