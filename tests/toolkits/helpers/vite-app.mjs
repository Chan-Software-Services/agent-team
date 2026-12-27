// A real Vite dev server of a fixture app of tests/toolkits/fixtures/, as the frontend toolkit's
// adapter test runs a Vue app's:
//
//   await viteApp(t, name, env)
//                         copies the fixture app `name` to a temporary directory, makes the copy
//                         a git repository of its own, gives it a node_modules of links to the
//                         packages of servers/node_modules (servers/install), so Vite's cache
//                         stays in the copy, and starts that Vite there on port 0 of 127.0.0.1,
//                         its environment HOME and TMPDIR of its own, PATH, NO_COLOR and `env`
//                         alone: { root, url, log() }, `root` the copy's real path, `url` the page's and
//                         `log()` what the server has printed. The process is handed to owned
//                         (process.mjs) of test `t`. A start that loses the port Vite picked is
//                         made again, three starts in all; one that ends or serves nothing in
//                         60 s fails with what it printed.
import { execFileSync, spawn } from "node:child_process";
import { cpSync, mkdirSync, readdirSync, realpathSync, symlinkSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { repoRoot, tempDir } from "./mcp.mjs";
import { owned } from "./process.mjs";

const modules = join(repoRoot, "servers", "node_modules");

// The line Vite exits with when its server's bind loses the port it picked: it picks one by
// binding probes to port 0 and closing them, and another listener can take it in between.
const lostPort = /^ *Error: Port \d+ is already in use$/m;
const startMs = 60_000;

export async function viteApp(t, name, env = {}) {
  const dir = join(tempDir(name), "app");
  cpSync(join(repoRoot, "tests", "toolkits", "fixtures", name), dir, { recursive: true });
  execFileSync("git", ["init", "--quiet", dir]);
  mkdirSync(join(dir, "node_modules"));
  for (const each of readdirSync(modules)) {
    if (!each.startsWith(".")) symlinkSync(join(modules, each), join(dir, "node_modules", each));
  }
  const root = realpathSync(dir);
  const lost = [];
  for (;;) {
    const started = await start(t, root, env);
    if (started.url) return { root, ...started };
    if (!lostPort.test(started.log()) || lost.length === 2) throw new Error(`the dev server of ${name} did not start:\n${[...lost, started.log()].join("\n")}`);
    lost.push(started.log());
  }
}

// One start: { url, log } once the server says where it serves, or { log } of one that did not.
async function start(t, root, env) {
  const child = owned(t, spawn(process.execPath, [join(modules, "vite", "bin", "vite.js"), "--port", "0"], {
    cwd: root,
    env: { HOME: tempDir("vite-home"), TMPDIR: tempDir("vite-tmp"), PATH: process.env.PATH, NO_COLOR: "1", ...env },
    stdio: ["ignore", "pipe", "pipe"],
  }));
  let printed = "";
  child.stdout.on("data", (chunk) => (printed += chunk));
  child.stderr.on("data", (chunk) => (printed += chunk));
  const log = () => printed;
  // "close", not "exit": by then all a server that ended printed is read.
  let closed = false;
  child.on("close", () => (closed = true));
  for (const started = Date.now(); Date.now() - started < startMs && !closed; await sleep(100)) {
    const url = printed.match(/Local:\s+(http:\/\/\S+)/)?.[1];
    if (url) return { url, log };
  }
  child.kill("SIGKILL");
  return { log };
}
