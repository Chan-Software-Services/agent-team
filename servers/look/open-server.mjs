// The server of an opened prototype, which Daniel's browser reaches through Tailscale: the team's
// page with a button for each option (view/), and each option's page inside its frame, from this
// one server since a page lets only its own server's page hold it.
//
//   GET /, /<file of view/>    the team's page, to anyone: it holds nothing of the prototype
//   GET /once?option=<option>  { address }, which answers for one load
//   GET /status                { options, option, since, idle_seconds }, `option` the one to draw first,
//                              `idle_seconds` since the last load, null before the first
//   GET /page/<random>         a page, once (server.mjs)
//
// /once and /status need the start's key in the header Look-Key. What Tailscale marks as from the
// internet is refused, whatever it asks.
import { STATUS_CODES, createServer } from "node:http";
import { resolve } from "node:path";

import {
  funnelled, isKey, newKey, pathOf, viewFiles,
} from "../../toolkits/frontend/walk-view/keyed-view.mjs";
import {
  checkRuntimeDir, removeState, runtimeDir, writeState,
} from "../../toolkits/frontend/walk-view/runtime.mjs";
import { Problem, refuse, say } from "./common.mjs";
import { listen, pagesOf } from "./server.mjs";
import { isDrawn, readShots } from "./shots.mjs";

const HEADERS = {
  "Content-Security-Policy": [
    "default-src 'none'", "script-src 'self'", "style-src 'self'", "connect-src 'self'",
    "frame-src 'self'", "frame-ancestors 'none'", "base-uri 'none'", "form-action 'none'",
  ].join("; "),
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "Cache-Control": "no-store",
};

// It ends after this many polls with no option loaded: four hours at the default minute.
const IDLE_POLLS = 240;

const numberFrom = (value, fallback) => (value === undefined || value === "" ? fallback : Number(value));

export const portOf = (env) => numberFrom(env.LOOK_PORT, 7979);

export const lookRuntimeDir = (env) =>
  runtimeDir(env, { own: "LOOK_RUNTIME_DIR", name: "agent-team-look" });

// The options of a round's directories: `first` is the one named, else the first of the latest
// round, and `path(option)` a path its page answers at for one load. Refuses what cannot be opened.
export function optionsOf(directories, named) {
  const paths = directories.map((directory) => resolve(directory));
  const pages = pagesOf(Object.fromEntries(paths.entries()));
  const options = new Map();
  let first;
  paths.forEach((directory, index) => {
    const drawn = readShots(directory, isDrawn);
    if (!drawn.length) refuse(`${directory} has no option to open`);
    for (const { option, round, query } of drawn) {
      const other = options.get(option);
      if (!other) options.set(option, { index, query });
      else if (other.index !== index) {
        refuse(`option ${option} is in both ${paths[other.index]} and ${directory}`);
      }
      if (!first || round > first.round) first = { option, round };
    }
  });
  if (named !== undefined && !options.has(named)) {
    refuse(`no option ${named}: there is ${[...options.keys()].join(", ")}`);
  }
  return {
    names: [...options.keys()],
    first: named ?? first.option,
    answer: pages.answer,
    path(option) {
      const { index, query } = options.get(option);
      return pages.path(String(index)) + (query && `?${query}`);
    },
  };
}

function answerer({ key, options, since, idleSeconds, loaded }) {
  const files = viewFiles(new URL("view/", import.meta.url));
  const keyed = {
    "/once": (request) => {
      const option = new URL(request.url, "http://localhost").searchParams.get("option");
      if (!options.names.includes(option)) return null;
      loaded();
      return { address: options.path(option) };
    },
    "/status": () => ({
      options: options.names, option: options.first, since, idle_seconds: idleSeconds(),
    }),
  };
  return (request, response) => {
    const send = (status, type, body) => {
      response.writeHead(status, { "Content-Type": type, ...HEADERS });
      response.end(body);
    };
    const refusal = (status) => send(status, "text/plain; charset=utf-8", `${STATUS_CODES[status]}\n`);
    if (funnelled(request)) return refusal(403);
    if (request.method !== "GET") return refusal(405);
    const path = pathOf(request);
    if (path.startsWith("/page/")) return options.answer(request, response);
    if (files.has(path)) return send(200, files.get(path).type, files.get(path).body);
    if (!Object.hasOwn(keyed, path)) return refusal(404);
    if (!isKey(key, request.headers["look-key"])) return refusal(401);
    const answer = keyed[path](request);
    return answer ? send(200, "application/json", JSON.stringify(answer)) : refusal(404);
  };
}

// Serves until a signal, or until nobody has loaded an option for four hours; a page already open on
// a device needs no server.
export async function serveOpen({ directories, option, env = process.env }) {
  const options = optionsOf(directories, option);
  const dir = lookRuntimeDir(env);
  checkRuntimeDir(dir);
  const key = newKey();
  const since = new Date().toISOString();
  const start = Date.now();
  let lastLoad = null;
  const server = createServer(answerer({
    key,
    options,
    since,
    idleSeconds: () => (lastLoad === null ? null : Math.floor((Date.now() - lastLoad) / 1000)),
    loaded: () => { lastLoad = Date.now(); },
  }));
  const asked = portOf(env);
  const port = await listen(server, asked).catch((error) => {
    if (error.code !== "EADDRINUSE") throw error;
    throw new Problem(`127.0.0.1:${asked} is taken by another program; stop it first`);
  });
  const end = () => {
    removeState(dir, key);
    process.exit(0);
  };
  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.once(signal, end);
  writeState(dir, { key, pid: process.pid, port, since });
  const pollMs = numberFrom(env.LOOK_POLL_MS, 60_000);
  setInterval(() => {
    if (Date.now() - (lastLoad ?? start) < IDLE_POLLS * pollMs) return;
    say("no option loaded for too long, so the prototype closes");
    end();
  }, pollMs);
  say(`serving on http://127.0.0.1:${port}/`);
}
