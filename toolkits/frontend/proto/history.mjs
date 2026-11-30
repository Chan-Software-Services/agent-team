// A window page's console and network since it last loaded, what a selection carries
// (collector.mjs). The drivers watch each window page as they make it, before its first load.
//
//   const history = watchHistory(page)   listens to the page's console, pageerror, request,
//                                        response, requestfinished and requestfailed events
//   history.loads()              how many times the page loaded a new document since it was watched
//   await history.read()         { consoleSince: "load", networkSince: "load", console, network },
//                                once the bodies of the requests finished by then are read (5 s
//                                each at most)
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

  page.on("console", (message) => {
    const { url, line, column } = message.location();
    say({
      time: new Date(message.timestamp()).toISOString(),
      kind: "console",
      type: message.type(),
      text: cut(message.text()),
      location: url ? { url, line: line + 1, column: column + 1 } : null,
    });
  });

  page.on("pageerror", (error) => {
    const stack = error.stack ?? "";
    const text = stack.includes(error.message) ? stack : `${error.message}\n${stack}`;
    say({ time: new Date().toISOString(), kind: "pageerror", type: "error", text: cut(text), location: null });
  });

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

  // Whether the response answers a main-frame navigation with a new document.
  const loadsPage = (response) => {
    const request = response.request();
    if (!request.isNavigationRequest() || request.frame() !== page.mainFrame()) return false;
    const status = response.status();
    if (status === 204 || status === 205 || (status >= 300 && status < 400)) return false;
    return !/^\s*attachment\b/i.test(response.headers()["content-disposition"] ?? "");
  };

  page.on("response", (response) => {
    const request = response.request();
    const row = requests.get(request);
    if (loadsPage(response)) {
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
    async read() {
      await Promise.all(pending);
      const bodies = new Set(network.filter((row) => row.response).slice(-bodyCount));
      const entry = (row) => {
        if (!row.response) return { ...row.entry };
        if (!bodies.has(row)) return { ...row.entry, body: null, bodyNote: null };
        return row.ended ? { ...row.entry } : { ...row.entry, bodyNote: notCome };
      };
      return {
        consoleSince: "load",
        networkSince: "load",
        console: console_.map((each) => ({ ...each.entry })),
        network: network.map(entry),
      };
    },
  };
}
