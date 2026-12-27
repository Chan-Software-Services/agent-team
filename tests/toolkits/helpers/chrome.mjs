// A headless Chrome standing in for the Agent Chrome, and Daniel's hand in its DevTools.
//
//   const site = await serveFixture({ "/": html });   a local page server on 127.0.0.1
//   const chrome = await startChrome([site.url, "data:text/html,..."]);
//   chrome.browserUrl                                 http://127.0.0.1:<port>, its remote debugging
//   chrome.pid                                        its process
//   await inspect(chrome.browserUrl, site.url, "button.menu");   Inspect: DevTools open on that
//                                                     page, the element selected in Elements
//   const { server, pages } = await serverListing(connect, url);   a server whose list names url
//   const browser = await browserSession(chrome.browserUrl);   CDP to the browser itself:
//   await browser.send("Target.getTargets"); browser.on("Target.targetInfoChanged", fn);
//   browser.close();
//   const tab = await tabSession(chrome.browserUrl, targetId);   the same on one tab, by its id
//   const server = await declaredServer(chrome.browserUrl);   the frontend toolkit's MCP server
//                                                     as .mcp.json declares it, on that Chrome:
//                                                     server.call(name, args) answers text,
//                                                     server.client is the MCP client
//   declared()                                        that server's entry in .mcp.json, with
//                                                     ${CLAUDE_PLUGIN_ROOT} resolved to the toolkit
//   await bringToFront(chrome.browserUrl, url);       Daniel's click on the tab at that URL: it is
//                                                     its window's front tab, the most recent
//   await chrome.close(); await site.close();
//
// Chrome is the machine's (TEAM_CHROME, else Google Chrome's app on macOS, else google-chrome or
// chromium on PATH), started with a throwaway profile, the mock keychain and the basic password
// store (no keychain prompt under the test's HOME), and no first-run, sync or metrics; its tabs
// are off the record, so no page's first request waits for the profile's cookie database. Each
// launch has 120 s (or startChrome's { portWaitMs }) to open its debugging port, so a slow start
// on a loaded machine is waited for; a Chrome that has not by then is ended and fails
// startChrome, and one that exits first, or one too old for open_devtools, fails it at once.
// inspect drives the DevTools window through the pinned chrome-devtools-mcp with
// --experimentalDevtools and --devtoolsComments (which brings open_devtools), setting the
// Elements panel's selection exactly as a click there does; ui-capture never runs with that flag.
import { spawn, execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { repoRoot, tempDir } from "./mcp.mjs";

const modules = join(repoRoot, "servers", "node_modules");
const devtoolsServer = join(modules, "chrome-devtools-mcp", "build", "src", "bin", "chrome-devtools-mcp.js");
// How long a launched Chrome has to open its debugging port, unless startChrome's caller says: a
// loaded CI runner's has taken more than 30 s, and this is under half of the 5 minutes tests/run
// gives a test or hook.
const defaultPortWaitMs = 120_000;

export function chromePath() {
  const candidates = [process.env.TEAM_CHROME, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"];
  for (const name of ["google-chrome-stable", "google-chrome", "chromium", "chromium-browser"]) {
    try {
      candidates.push(execFileSync("sh", ["-c", `command -v ${name}`], { encoding: "utf8" }).trim());
    } catch {
      // not on PATH
    }
  }
  const found = candidates.find((path) => path && existsSync(path));
  if (!found) throw new Error("no Chrome found: set TEAM_CHROME, or install Google Chrome or Chromium");
  return found;
}

// A page server on 127.0.0.1, an ephemeral port, serving `pages` ({ path: html }).
export async function serveFixture(pages) {
  const server = createServer((request, response) => {
    const page = pages[new URL(request.url, "http://x").pathname];
    response.writeHead(page === undefined ? 404 : 200, { "content-type": "text/html; charset=utf-8" });
    response.end(page ?? "not found");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    url: `http://127.0.0.1:${server.address().port}/`,
    // A browser opens sockets ahead of need that may never carry a request, which close() alone
    // waits out until the header timeout, a minute.
    close: () =>
      new Promise((resolve) => {
        server.close(resolve);
        server.closeAllConnections();
      }),
  };
}

// Headless Chrome on an ephemeral debugging port, a tab for each of `urls` in one off-the-record
// browser context and no page outside it; resolves once each tab has loaded (shows its URL and
// title). On a busy machine a tab can wait a long time for its first request, and a tab that has
// not loaded never answers the DevTools protocol, so a tab not loaded within 20 s is closed and
// opened again, twice, and then the whole Chrome is started again, twice at most.
export async function startChrome(urls, { portWaitMs = defaultPortWaitMs } = {}) {
  for (let launch = 1; ; launch++) {
    const chrome = await launchChrome(portWaitMs);
    const browser = await browserSession(chrome.browserUrl);
    let pages = [];
    try {
      // Off the record, the context's cookies live in memory: in the profile's on-disk cookie
      // database, which a fresh profile opens on its first request, a busy Mac can hold every
      // page's first request for minutes. chrome-devtools-mcp lists its pages with an
      // isolatedContext, as it would a page the Agent Chrome opened in one.
      const { browserContextId } = await browser.send("Target.createBrowserContext");
      const open = (url) => browser.send("Target.createTarget", { url, browserContextId });
      for (const url of urls) await open(url);
      for (let round = 1; round <= 3; round++) {
        const deadline = Date.now() + 20_000;
        while (Date.now() < deadline) {
          pages = (await browser.send("Target.getTargets")).targetInfos.filter((t) => t.type === "page");
          // The tab Chrome opens at its start, in the default context.
          for (const t of pages.filter((t) => t.browserContextId !== browserContextId)) {
            await browser.send("Target.closeTarget", { targetId: t.targetId }).catch(() => {});
          }
          if (pages.every((t) => t.browserContextId === browserContextId) && urls.every((url) => loaded(pages, url))) {
            return chrome;
          }
          await sleep(100);
        }
        for (const url of urls.filter((url) => !loaded(pages, url))) {
          for (const t of pages.filter((t) => t.url === url)) {
            await browser.send("Target.closeTarget", { targetId: t.targetId }).catch(() => {});
          }
          await open(url);
        }
      }
    } catch (error) {
      await chrome.close();
      throw error;
    } finally {
      browser.close();
    }
    await chrome.close();
    if (launch === 3) {
      const tabs = pages.map((t) => `${t.url} "${t.title}"`);
      throw new Error(`Chrome did not load ${urls.join(", ")} in three launches; its tabs: ${tabs.join(", ") || "none"}`);
    }
  }
}

// Whether `pages` (Target.getTargets' page targets) show a page at `url` with its own title, loaded.
const loaded = (pages, url) => pages.some((t) => t.url === url && t.title && t.title !== url);

// A CDP session on the browser itself at `browserUrl`: `send(method, params)` resolves to the
// command's result, or rejects with its error or after 30 s; `on(method, fn)` calls fn with the
// params of each event of that method.
export async function browserSession(browserUrl) {
  const { webSocketDebuggerUrl } = await fetch(`${browserUrl}/json/version`, { signal: AbortSignal.timeout(10_000) }).then((r) => r.json());
  return socketSession(webSocketDebuggerUrl);
}

// A CDP session on one tab of the browser at `browserUrl`, by its target id, over the tab's own
// debugging socket, as browserSession's.
export async function tabSession(browserUrl, targetId) {
  const tabs = await fetch(`${browserUrl}/json/list`, { signal: AbortSignal.timeout(10_000) }).then((r) => r.json());
  const tab = tabs.find((t) => t.id === targetId);
  if (!tab) throw new Error(`tabSession: no tab ${targetId} in ${browserUrl}`);
  return socketSession(tab.webSocketDebuggerUrl);
}

async function socketSession(webSocketDebuggerUrl) {
  const socket = new WebSocket(webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = () => reject(new Error(`could not connect to ${webSocketDebuggerUrl}`));
  });
  const pending = new Map();
  const listeners = [];
  let lastId = 0;
  socket.onmessage = ({ data }) => {
    const { id, result, error, method, params } = JSON.parse(data);
    if (method) for (const listener of listeners.filter((l) => l.method === method)) listener.fn(params);
    const call = pending.get(id);
    if (!call) return;
    pending.delete(id);
    if (error) call.reject(new Error(`${call.method}: ${error.message}`));
    else call.resolve(result);
  };
  socket.onclose = () => {
    for (const call of pending.values()) call.reject(new Error(`${call.method}: the browser closed the session`));
    pending.clear();
  };
  const send = (method, params = {}) => {
    const id = ++lastId;
    const answered = new Promise((resolve, reject) => pending.set(id, { method, resolve, reject }));
    socket.send(JSON.stringify({ id, method, params }));
    return Promise.race([
      answered,
      sleep(30_000, undefined, { ref: false }).then(() => {
        throw new Error(`${method}: no answer in 30 s`);
      }),
    ]).finally(() => pending.delete(id));
  };
  return { send, on: (method, fn) => listeners.push({ method, fn }), close: () => socket.close() };
}

// Daniel's click on the tab at `url` (the first, should two show it): Target.activateTarget makes
// it its window's front tab, visible, and the first tab in /json/list, the most recently active
// (a DevTools window, which is no tab, may come before it).
export async function bringToFront(browserUrl, url) {
  const browser = await browserSession(browserUrl);
  try {
    const target = (await browser.send("Target.getTargets")).targetInfos.find((t) => t.type === "page" && t.url === url);
    if (!target) throw new Error(`bringToFront: no tab at ${url}`);
    await browser.send("Target.activateTarget", { targetId: target.targetId });
    // Until the browser's own list puts it first.
    for (let i = 0; i < 50; i++) {
      const tabs = (await fetch(`${browserUrl}/json/list`).then((r) => r.json())).filter((t) => t.type === "page");
      const [first] = tabs.filter((t) => !t.url.startsWith("devtools://"));
      if (first?.id === target.targetId) return;
      await sleep(100);
    }
    throw new Error(`bringToFront: ${url} is not the first tab in /json/list`);
  } finally {
    browser.close();
  }
}

// One headless Chrome, at the tab it opens at its start.
async function launchChrome(portWaitMs) {
  const profile = tempDir("chrome-profile");
  const child = spawn(
    chromePath(),
    [
      "--headless=new",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-sync",
      "--disable-background-networking",
      "--metrics-recording-only",
      "--use-mock-keychain",
      "--password-store=basic",
      // A laptop-sized window, so DevTools docked beside the page leaves it a usable width.
      "--window-size=1600,1000",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  // Chrome's own logging, kept for the error should it never open its port.
  let log = "";
  child.stderr.on("data", (chunk) => (log = (log + chunk).slice(-4000)));
  const exited = new Promise((resolve) => child.once("exit", resolve));
  // Exited, with all it logged read.
  const drained = new Promise((resolve) => child.once("close", resolve));
  const close = async () => {
    child.kill("SIGTERM");
    await Promise.race([exited, sleep(5000).then(() => child.kill("SIGKILL"))]);
  };
  const deadline = Date.now() + portWaitMs;
  const gone = () => child.exitCode !== null || child.signalCode !== null;
  let port;
  while (!port && !gone() && Date.now() < deadline) {
    try {
      port = readFileSync(join(profile, "DevToolsActivePort"), "utf8").split("\n")[0];
    } catch {
      // not written yet
    }
    if (!port) await sleep(50);
  }
  if (!port) {
    let failure = `Chrome did not open its debugging port in ${portWaitMs / 1000} s`;
    if (gone()) {
      failure = `Chrome exited (${child.signalCode ?? `status ${child.exitCode}`}) before it opened its debugging port`;
      // A process it started may hold its stderr open after it.
      await Promise.race([drained, sleep(1000)]);
    }
    await close();
    child.stderr.destroy();
    throw new Error(`${failure}:\n${log}`);
  }
  const browserUrl = `http://127.0.0.1:${port}`;
  // open_devtools, which inspect drives, sends Target.openDevTools and Target.getDevToolsTarget:
  // on a Chrome without them (138 has neither) each inspect would only time out.
  const json = (path) => fetch(`${browserUrl}${path}`, { signal: AbortSignal.timeout(10_000) }).then((r) => r.json());
  const target = (await json("/json/protocol")).domains.find((d) => d.domain === "Target");
  const missing = ["openDevTools", "getDevToolsTarget"].filter((name) => !target?.commands.some((c) => c.name === name));
  if (missing.length) {
    const { Browser } = await json("/json/version");
    await close();
    throw new Error(
      `${Browser} has no ${missing.map((name) => `Target.${name}`).join(" or ")}, which open_devtools needs: ` +
        "update Chrome, or set TEAM_CHROME to a current one",
    );
  }
  return { browserUrl, pid: child.pid, close };
}

// An MCP client of the pinned chrome-devtools-mcp attached to the browser; `call` returns text.
export async function devtoolsClient(browserUrl, flags = []) {
  const { Client } = await import(join(modules, "@modelcontextprotocol", "sdk", "dist", "esm", "client", "index.js"));
  const { StdioClientTransport } = await import(join(modules, "@modelcontextprotocol", "sdk", "dist", "esm", "client", "stdio.js"));
  const client = new Client({ name: "toolkit-test", version: "0" });
  await client.connect(
    new StdioClientTransport({
      command: process.execPath,
      args: [devtoolsServer, `--browser-url=${browserUrl}`, "--no-usage-statistics", "--no-performance-crux", "--no-page-id-routing", ...flags],
      env: { PATH: process.env.PATH, HOME: process.env.HOME, CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS: "1", CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS: "1" },
      stderr: "ignore",
    }),
  );
  const call = async (name, args = {}) => {
    // Generous: the helper stands in for Daniel's hand on a test machine that may be very busy.
    const result = await client.callTool({ name, arguments: args }, undefined, { timeout: 90_000 });
    const text = result.content.filter((c) => c.type === "text").map((c) => c.text).join("\n");
    if (result.isError) throw new Error(`${name}: ${text}`);
    return text;
  };
  return { call, close: () => client.close() };
}

// The toolkit's server exactly as .mcp.json declares it, with ${CLAUDE_PLUGIN_ROOT} resolved as
// Claude Code does for --plugin-dir and the Agent Chrome's port moved to the test's.
export async function declaredServer(browserUrl) {
  const { Client } = await import(join(modules, "@modelcontextprotocol", "sdk", "dist", "esm", "client", "index.js"));
  const { StdioClientTransport } = await import(join(modules, "@modelcontextprotocol", "sdk", "dist", "esm", "client", "stdio.js"));
  const entry = declared();
  const client = new Client({ name: "toolkit-test", version: "0" });
  await client.connect(
    new StdioClientTransport({
      command: entry.command === "node" ? process.execPath : entry.command,
      args: entry.args.map((arg) => (arg === "--browser-url=http://127.0.0.1:9222" ? `--browser-url=${browserUrl}` : arg)),
      env: { PATH: process.env.PATH, HOME: process.env.HOME, ...entry.env },
      stderr: "ignore",
    }),
  );
  const call = async (name, args = {}) => {
    const result = await client.callTool({ name, arguments: args }, undefined, { timeout: 90_000 });
    return result.content.filter((c) => c.type === "text").map((c) => c.text).join("\n");
  };
  return { client, call, close: () => client.close() };
}

// The frontend server's entry in the toolkit's .mcp.json, ${CLAUDE_PLUGIN_ROOT} resolved.
export function declared() {
  const text = readFileSync(join(repoRoot, "toolkits", "frontend", ".mcp.json"), "utf8");
  return JSON.parse(text.replaceAll("${CLAUDE_PLUGIN_ROOT}", join(repoRoot, "toolkits", "frontend"))).mcpServers.frontend;
}

// Ask `connect()` for a server until its list_pages names `url`, as `listed` in inspect does:
// resolves to { server, pages }.
export async function serverListing(connect, url) {
  for (let connection = 1; connection <= 3; connection++) {
    const server = await connect();
    for (let attempt = 0; attempt < 30; attempt++) {
      const pages = await server.call("list_pages");
      if (pages.includes(`(${url})`)) return { server, pages };
      await sleep(100);
    }
    await server.close();
  }
  throw new Error(`no server listed ${url}`);
}

// Daniel's Inspect on the page at `pageUrl`: DevTools opened on it, then (unless `selector` is
// null, leaving DevTools' own default selection) the element matching `selector` selected in
// the Elements panel. With `frame`, a URL, the selector is matched in that frame of another
// process; `within`, a function's source, picks the node selected from the element matched (a text
// node, a shadow root).
export async function inspect(browserUrl, pageUrl, selector, { frame = null, within = "(node) => node" } = {}) {
  const flags = ["--experimentalDevtools", "--devtoolsComments"];
  const deadline = Date.now() + 180_000;
  const inTime = () => {
    if (Date.now() > deadline) throw new Error(`inspect ${selector} on ${pageUrl}: not done in 180 s`);
  };
  let devtools;
  const reconnect = async () => {
    await devtools?.close().catch(() => {});
    devtools = await devtoolsClient(browserUrl, flags);
  };
  await reconnect();
  try {
    const pageIds = (list, test) =>
      [...list.matchAll(/^(\d+): (.*?)( \[selected\])?( isolatedContext=\S+)?$/gm)]
        .filter(([, , rest]) => test(rest.endsWith(")") ? rest.slice(rest.lastIndexOf(" (") + 2, -1) : rest))
        .map(([, id]) => Number(id));
    // The server lists a tab once it has attached to it: slowly on a busy machine, or never on
    // that connection when the attach failed, so ask again, and after 30 asks on a new connection.
    const listed = async (test) => {
      for (;;) {
        for (let attempt = 0; attempt < 30; attempt++) {
          inTime();
          const ids = pageIds(await devtools.call("list_pages"), test);
          if (ids.length) return ids;
          await sleep(100);
        }
        await reconnect();
      }
    };
    const [app] = await listed((url) => url === pageUrl);
    await devtools.call("select_page", { pageId: app });
    await devtools.call("open_devtools");
    if (selector === null) {
      // Until the window has opened: Chrome lists a new DevTools window as an "other" target, then
      // as a page once it shows, when it comes to the front with the page it inspects behind it, so
      // a tab brought to the front before then loses its place in /json/list.
      for (;;) {
        inTime();
        const windows = (await fetch(`${browserUrl}/json/list`).then((r) => r.json())).filter((t) => t.url.startsWith("devtools://"));
        if (windows.length && windows.every((t) => t.type === "page")) return;
        await sleep(50);
      }
    }
    // Each DevTools window, until the one inspecting that page. While every window listed
    // inspects another page or has not loaded its Elements panel yet, ask again, and every tenth
    // pass on a new connection, which attaches to a window the last one missed.
    for (let pass = 1; ; pass++) {
      for (const window of await listed((url) => url.startsWith("devtools://"))) {
        inTime();
        await devtools.call("select_page", { pageId: window });
        const result = await devtools.call("evaluate_script", {
          function: `async () => {
            const SDK = await import('/bundled/core/sdk/sdk.js');
            const UI = await import('/bundled/ui/legacy/legacy.js');
            let current = null;
            for (let i = 0; i < 20 && !current; i++) {
              current = UI.Context.Context.instance().flavor(SDK.DOMModel.DOMNode);
              if (!current) await new Promise((r) => setTimeout(r, 100));
            }
            if (!current) return 'not loaded';
            if (current.domModel().target().inspectedURL() !== ${JSON.stringify(pageUrl)}) return 'another page';
            const dom = ${JSON.stringify(frame)} === null ? current.domModel()
              : SDK.TargetManager.TargetManager.instance().models(SDK.DOMModel.DOMModel).find((model) => model.target().inspectedURL() === ${JSON.stringify(frame)});
            if (!dom) return 'not loaded';
            const doc = await dom.requestDocument();
            const id = await dom.querySelector(doc.id, ${JSON.stringify(selector)});
            if (!id) return 'no element matches';
            const node = await (${within})(dom.nodeForId(id));
            if (!node) return 'no node picked';
            UI.Context.Context.instance().setFlavor(SDK.DOMModel.DOMNode, node);
            return 'selected';
          }`,
        });
        if (result.includes('"selected"')) return;
        if (!result.includes('"another page"') && !result.includes('"not loaded"')) throw new Error(`inspect ${selector}: ${result}`);
      }
      if (pass % 10 === 0) await reconnect();
      else await sleep(200);
    }
  } finally {
    await devtools?.close();
  }
}
