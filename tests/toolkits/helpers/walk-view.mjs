// The walk view run as a test runs it, and a viewer of it over its WebSocket.
//
//   const view = await startView(t, { page, env });   `walk-view serve --page <page>` (or, with
//                                            `try: true`, `serve --try`) on free ports, a HOME and a
//                                            runtime directory of its own, once it says where it
//                                            serves; ended with the test
//   view.url, view.port, view.key, view.dir, view.stateFile, view.child, view.output()
//   view.exited                              a promise of the process's { code, signal }
//   const run = await runView(t, args, { env });   the command run to its end:
//                                            { status, stdout, stderr }
//   const viewer = await connect(view, { origin, headers });   a WebSocket to it, open; a refused
//                                            one rejects, the answer's `headers` on the error
//   viewer.upgrade                           the response that opened it
//   viewer.send(message)                     a JSON message, or a string or Buffer as it is
//   viewer.hello(extra)                      a right hello, at a 800x600 laptop unless `extra` says
//   await viewer.next(type, test)            the next unread message of that type that passes `test`
//   await viewer.picture(test)               the next unread picture that passes `test`:
//                                            { kind, number, width, height, input, jpeg }
//   viewer.messages, viewer.pictures         everything received, read or not
//   await viewer.closed                      the close code
//   viewer.ackAll                            true unless set false: each picture is acknowledged
//   await watch(view, extra)                 connect, hello, and the viewer once `ready` has come
//   jpegSize(buffer)                         [width, height] of a JPEG
//   await until(get, ms, failure)            `get()`'s first truthy answer; fails with failure()
//   viewEnv(env)                             the environment a command under test gets
//   pathWithoutTailscale()                   PATH with no tailscale on it, which viewEnv gives
import { spawn } from "node:child_process";
import { existsSync, readFileSync, readdirSync, symlinkSync } from "node:fs";
import { delimiter, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { repoRoot, tempDir } from "./mcp.mjs";
import { owned } from "./process.mjs";

const command = join(repoRoot, "toolkits", "frontend", "scripts", "walk-view");
const { WebSocket } = await import(join(repoRoot, "servers", "node_modules", "ws", "wrapper.mjs"));

// No test reaches a real Tailscale: each directory of PATH that holds one is replaced by links to
// the rest.
let tailscaleFree;
export function pathWithoutTailscale() {
  tailscaleFree ??= process.env.PATH.split(delimiter)
    .map((entry) => {
      if (!existsSync(join(entry, "tailscale"))) return entry;
      const links = tempDir("walk-view-path");
      for (const name of readdirSync(entry)) if (name !== "tailscale") symlinkSync(join(entry, name), join(links, name));
      return links;
    })
    .join(delimiter);
  return tailscaleFree;
}

// The environment a command under test gets: of the session running the test, its PATH without
// tailscale and its TEAM_CHROME alone, never its role or runtime directory.
export function viewEnv(env = {}) {
  const home = env.HOME ?? tempDir("walk-view-home");
  return {
    PATH: pathWithoutTailscale(),
    HOME: home,
    ...(process.env.TEAM_CHROME && { TEAM_CHROME: process.env.TEAM_CHROME }),
    WALK_VIEW_RUNTIME_DIR: join(home, "runtime"),
    WALK_VIEW_PORT: "0",
    WALK_VIEW_BROWSER_PORT: "0",
    ...env,
  };
}

const startMs = 90_000;

// The command running under test `t`, which ends it, and what it has printed so far.
function launch(t, args, env) {
  const child = owned(t, spawn(process.execPath, [command, ...args], { env, stdio: ["ignore", "pipe", "pipe"] }));
  const said = { stdout: "", stderr: "" };
  child.stdout.on("data", (chunk) => (said.stdout += chunk));
  child.stderr.on("data", (chunk) => (said.stderr += chunk));
  // Exited, with all it printed read.
  const exited = new Promise((resolve) => child.once("close", (code, signal) => resolve({ code, signal })));
  return { child, said, exited };
}

export async function runView(t, args, { env = {} } = {}) {
  const run = launch(t, args, viewEnv(env));
  const timer = setTimeout(() => run.child.kill("SIGKILL"), startMs);
  const { code, signal } = await run.exited;
  clearTimeout(timer);
  return { status: code ?? signal, ...run.said };
}

export async function startView(t, { page, try: trying = false, env = {} }) {
  const environment = viewEnv(env);
  const { child, said, exited } = launch(t, ["serve", ...(trying ? ["--try"] : ["--page", page])], environment);
  const port = await until(
    () => {
      if (child.exitCode !== null) throw new Error(`walk-view serve exited ${child.exitCode}: ${said.stderr}`);
      return /serving on http:\/\/127\.0\.0\.1:(\d+)\//.exec(said.stdout)?.[1];
    },
    startMs,
    () => `walk-view serve did not say where it serves: ${said.stdout}${said.stderr}`,
  );
  const dir = environment.WALK_VIEW_RUNTIME_DIR;
  const stateFile = join(dir, "state.json");
  const { key } = JSON.parse(readFileSync(stateFile, "utf8"));
  return { url: `http://127.0.0.1:${port}/`, port: Number(port), key, dir, stateFile, child, exited, output: () => said.stdout + said.stderr };
}

// `get()`'s first truthy answer, asked until `ms` have passed.
export async function until(get, ms, failure) {
  const deadline = Date.now() + ms;
  for (;;) {
    const answer = await get();
    if (answer) return answer;
    if (Date.now() > deadline) throw new Error(failure());
    await sleep(25);
  }
}

export function jpegSize(jpeg) {
  for (let i = 2; i < jpeg.length; ) {
    const marker = jpeg[i + 1];
    if (marker >= 0xc0 && marker <= 0xc3) return [jpeg.readUInt16BE(i + 7), jpeg.readUInt16BE(i + 5)];
    i += 2 + jpeg.readUInt16BE(i + 2);
  }
  throw new Error("not a JPEG with a size");
}

const waitMs = 30_000;

export async function connect(view, { origin = view.url.slice(0, -1), headers = {} } = {}) {
  const socket = new WebSocket(`${view.url.replace("http", "ws")}socket`, { origin, headers });
  const viewer = { socket, messages: [], pictures: [], ackAll: true };
  socket.once("upgrade", (response) => (viewer.upgrade = response));
  const unread = { messages: [], pictures: [] };
  socket.on("message", (data, binary) => {
    if (!binary) {
      const message = JSON.parse(data);
      viewer.messages.push(message);
      unread.messages.push(message);
      return;
    }
    const picture = {
      kind: data[0],
      number: data.readUInt32BE(1),
      width: data.readUInt32BE(5),
      height: data.readUInt32BE(9),
      input: data.readUInt32BE(13),
      jpeg: data.subarray(17),
    };
    viewer.pictures.push(picture);
    unread.pictures.push(picture);
    if (viewer.ackAll) viewer.send({ type: "ack", number: picture.number });
  });
  viewer.closed = new Promise((resolve) => socket.on("close", (code) => resolve(code)));
  viewer.send = (message) => socket.send(typeof message === "string" || Buffer.isBuffer(message) ? message : JSON.stringify(message));
  viewer.hello = (extra = {}) => viewer.send({ type: "hello", key: view.key, width: 800, height: 600, scale: 1, touch: false, ...extra });
  const take = (queue, matches, what) =>
    until(
      () => {
        const at = queue.findIndex(matches);
        return at >= 0 && queue.splice(at, 1)[0];
      },
      waitMs,
      () => `no ${what} in ${waitMs / 1000} s; received ${JSON.stringify(viewer.messages)} and ${viewer.pictures.length} pictures`,
    );
  viewer.next = (type, test = () => true) => take(unread.messages, (m) => m.type === type && test(m), `${type} message`);
  viewer.picture = (test = () => true) => take(unread.pictures, test, "picture");
  await new Promise((resolve, reject) => {
    socket.once("open", resolve);
    socket.on("error", reject);
    socket.once("unexpected-response", (request, response) => {
      request.destroy();
      reject(Object.assign(new Error(`the WebSocket was refused ${response.statusCode}`), { headers: response.headers }));
    });
  });
  return viewer;
}

export async function watch(view, extra) {
  const viewer = await connect(view);
  viewer.hello(extra);
  viewer.ready = await viewer.next("ready");
  return viewer;
}
