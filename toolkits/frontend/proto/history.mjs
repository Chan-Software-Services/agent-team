// A page's console and network history, what a selection carries (collector.mjs): since it last
// loaded for a window page, which the drivers watch as they make it, before its first load; as
// Playwright replays it for a page taken later (an Agent Chrome tab at Inspect, inspect.mjs).
//
//   const history = watchHistory(page)   listens to the page's console, pageerror, request,
//                                        response, requestfinished and requestfailed events
//   const history = replayedHistory(page)   a page nobody watched from its start: its console is
//                                        Playwright's replay (page.consoleMessages() and
//                                        page.pageErrors()), each `time` null, and its network
//                                        empty. Playwright replays the two apart and gives an error
//                                        no time, so the page errors come after the console's
//                                        messages, and past the limit the oldest messages go first
//   history.loads()              how many times the page loaded a new document since it was watched
//   history.since                { consoleSince, networkSince }: "load" and "load" for a watched
//                                page, "replayed" and "none" for a replayed one
//   history.absent               what it cannot know, [{ part, reason }]
//   await history.read()         { console, network }, a watched page's once the bodies of the
//                                requests finished by then are read (5 s each at most)
//   history.close()              a replayed history stops listening to the page
//
// A load clears what came before its navigation: when a main-frame navigation is answered with a
// new document (any answer but a redirect, a 204, a 205 or a download), every entry older than the
// navigation's first request goes. A same-document navigation (a router's pushState) asks nothing
// and clears nothing, and neither does a navigation the localhost guard answers 204.
// console: the last 300 of { time, kind: "console" | "pageerror", type, text, location }, `type`
// the console's method ("error" for a page error), `text` at most 2,000 characters (a page
// error's message and stack), `location` { url, line, column } from 1, or null.
// network: the last 300, in the order the requests started, of { time, method, url, resourceType,
// status, failure, durationMs, requestHeaderNames, contentType, body, bodyNote }: `url` at most
// 2,000 characters; no header's value but the response's content type; `body` the response text of
// a fetch or xhr request whose content type is JSON, at most 16 KiB ("truncated from <n> bytes"),
// for the last 20 such requests alone, read once the request finishes, `bodyNote` saying why one
// could not be read, or that it had not come yet.
import { firstLine } from "./first-line.mjs";
import { within } from "./within.mjs";

const entryLimit = 300;
const textLimit = 2_000;
const bodyLimit = 16 * 1024;
const bodyCount = 20;
const bodyWaitMs = 5_000;
const jsonType = /^[^;]*[/+]json\s*(;|$)/i;
const notCome = "the body had not come when the selection was collected";

const cut = (text) => (text.length > textLimit ? text.slice(0, textLimit) : text);

// A console message and a page error as the payload lists them, at `time`.
function consoleEntry(message, time) {
  const { url, line, column } = message.location();
  return {
    time,
    kind: "console",
    type: message.type(),
    text: cut(message.text()),
    location: url ? { url, line: line + 1, column: column + 1 } : null,
  };
}

function errorEntry(error, time) {
  const stack = error.stack ?? "";
  const text = stack.includes(error.message) ? stack : `${error.message}\n${stack}`;
  return { time, kind: "pageerror", type: "error", text: cut(text), location: null };
}

// Whether the response answers a main-frame navigation of `page` with a new document.
function loadsPage(page, response) {
  const request = response.request();
  if (!request.isNavigationRequest() || request.frame() !== page.mainFrame()) return false;
  const status = response.status();
  if (status === 204 || status === 205 || (status >= 300 && status < 400)) return false;
  return !/^\s*attachment\b/i.test(response.headers()["content-disposition"] ?? "");
}

export function watchHistory(page) {
  let count = 0;
  let loads = 0;
  // Each entry beside the order it came in.
  let console_ = [];
  let network = [];
  const requests = new Map();
  const pending = new Set();

  const keep = (list) => {
    while (list.length > entryLimit) {
      const gone = list.shift();
      if (gone.request) requests.delete(gone.request);
    }
  };
  const say = (entry) => {
    console_.push({ order: ++count, entry });
    keep(console_);
  };

  page.on("console", (message) => say(consoleEntry(message, new Date(message.timestamp()).toISOString())));

  page.on("pageerror", (error) => say(errorEntry(error, new Date().toISOString())));

  page.on("request", (request) => {
    const url = request.url();
    const row = {
      order: ++count,
      request,
      started: Date.now(),
      entry: {
        time: new Date().toISOString(),
        method: request.method(),
        url: cut(url),
        resourceType: request.resourceType(),
        status: null,
        failure: null,
        durationMs: null,
        requestHeaderNames: Object.keys(request.headers()),
        contentType: null,
        body: null,
        bodyNote: null,
      },
    };
    requests.set(request, row);
    network.push(row);
    keep(network);
  });

  page.on("response", (response) => {
    const request = response.request();
    const row = requests.get(request);
    if (loadsPage(page, response)) {
      let start = request;
      while (start.redirectedFrom()) start = start.redirectedFrom();
      const from = requests.get(start)?.order ?? row?.order;
      if (from !== undefined) {
        loads++;
        console_ = console_.filter((each) => each.order > from);
        for (const old of network.filter((each) => each.order < from)) requests.delete(old.request);
        network = network.filter((each) => each.order >= from);
      }
    }
    if (!row) return;
    row.entry.status = response.status();
    row.entry.contentType = response.headers()["content-type"] ?? null;
    const type = row.entry.resourceType;
    if ((type === "fetch" || type === "xhr") && jsonType.test(row.entry.contentType ?? "")) row.response = response;
  });

  const unread = (row, why) => {
    row.entry.bodyNote = `the body could not be read: ${why}`;
  };
  // A finished request's body is there to take; one still coming is waited for by nobody.
  const take = (row) => {
    const read = within(row.response.body(), bodyWaitMs, `the browser gave none in ${bodyWaitMs / 1000} s`).then((body) => {
      // A character cut in half at the limit is left out.
      row.entry.body = body.length > bodyLimit ? new TextDecoder().decode(body.subarray(0, bodyLimit), { stream: true }) : body.toString("utf8");
      if (body.length > bodyLimit) row.entry.bodyNote = `truncated from ${body.length} bytes`;
    }, (error) => unread(row, firstLine(error))).finally(() => pending.delete(read));
    pending.add(read);
  };

  const ended = (request, failure) => {
    const row = requests.get(request);
    if (!row) return;
    const { responseEnd } = request.timing();
    row.entry.durationMs = Math.round(responseEnd >= 0 ? responseEnd : Date.now() - row.started);
    row.entry.failure = failure;
    row.ended = true;
    if (!row.response) return;
    if (failure === null) take(row);
    else unread(row, failure);
  };
  page.on("requestfinished", (request) => ended(request, null));
  page.on("requestfailed", (request) => ended(request, request.failure()?.errorText ?? "the request failed"));

  return {
    loads: () => loads,
    since: { consoleSince: "load", networkSince: "load" },
    absent: [],
    async read() {
      await Promise.all(pending);
      const bodies = new Set(network.filter((row) => row.response).slice(-bodyCount));
      const entry = (row) => {
        if (!row.response) return { ...row.entry };
        if (!bodies.has(row)) return { ...row.entry, body: null, bodyNote: null };
        return row.ended ? { ...row.entry } : { ...row.entry, bodyNote: notCome };
      };
      return { console: console_.map((each) => ({ ...each.entry })), network: network.map(entry) };
    },
  };
}

export function replayedHistory(page) {
  let loads = 0;
  const loaded = (response) => {
    if (loadsPage(page, response)) loads++;
  };
  page.on("response", loaded);
  return {
    loads: () => loads,
    since: { consoleSince: "replayed", networkSince: "none" },
    absent: [{ part: "network", reason: "the host attached to this tab only now; requests before it are not known" }],
    async read() {
      const [messages, errors] = await Promise.all([page.consoleMessages(), page.pageErrors()]);
      const entries = [...messages.map((message) => consoleEntry(message, null)), ...errors.map((error) => errorEntry(error, null))];
      return { console: entries.slice(-entryLimit), network: [] };
    },
    close: () => page.off("response", loaded),
  };
}
