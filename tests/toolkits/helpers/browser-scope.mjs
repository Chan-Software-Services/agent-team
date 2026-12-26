// Run inside a systemd scope by tests/toolkits/browser-scope.test.mjs: starts Playwright's
// Chromium as a project's test does, or the walk view's, with this process's environment, opens a
// page, and watches which cgroup each of the browser's processes is in.
//
//   node browser-scope.mjs <channel> <watch-ms> [until-moved]
//
// <channel> is one of playwright-core's: chromium-headless-shell (its default headless browser),
// chromium (its full browser in the new headless mode) or chrome (the machine's Google Chrome,
// which chrome-devtools-axi drives); or walk-view, the browser `walk-view serve` starts, with a
// HOME and a runtime directory made for this run. It watches for <watch-ms>, or with until-moved only until
// a process is in another cgroup than this one (and two seconds more, for the rest to follow),
// and prints one JSON object: own, this process's cgroup, and processes, each {pid, name,
// cgroups} with every cgroup it was seen in.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtempSync, readdirSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { chromium } from "../../../servers/node_modules/playwright-core/index.mjs";

const [channel, watchMs, untilMoved] = process.argv.slice(2);

const read = (path) => {
  try {
    return readFileSync(path, "utf8");
  } catch {
    // The process ended.
    return "";
  }
};
const cgroupOf = (pid) => /^0::(.*)$/m.exec(read(`/proc/${pid}/cgroup`))?.[1];

// The browser's processes: this process's descendants, and every process naming the profile
// directory one of them runs on, one that was reparented away from this process among them.
function browserProcesses() {
  const children = new Map();
  const commands = new Map();
  for (const pid of readdirSync("/proc").filter((entry) => /^\d+$/.test(entry)).map(Number)) {
    const parent = Number(/^PPid:\s+(\d+)$/m.exec(read(`/proc/${pid}/status`))?.[1]);
    children.set(parent, [...(children.get(parent) ?? []), pid]);
    commands.set(pid, read(`/proc/${pid}/cmdline`).replaceAll("\0", " ").trim());
  }
  const queue = [process.pid];
  for (const parent of queue) queue.push(...(children.get(parent) ?? []));
  const found = new Set(queue.slice(1));
  const profiles = [...found].flatMap((pid) => /--user-data-dir=(\S+)/.exec(commands.get(pid))?.[1] ?? []);
  for (const [pid, command] of commands) {
    if (pid !== process.pid && profiles.some((profile) => command.includes(profile))) found.add(pid);
  }
  return [...found].map((pid) => ({ pid, command: commands.get(pid) }));
}

async function playwright() {
  const browser = await chromium.launch(channel === "chromium-headless-shell" ? {} : { channel });
  const page = await browser.newPage();
  await page.setContent("<title>scope</title>");
  return browser;
}

// Says where it serves once its browser is up.
async function walkView() {
  const home = mkdtempSync(join(tmpdir(), "browser-scope-walk-view-"));
  const site = createServer((request, response) => response.end("<title>scope</title>"));
  await new Promise((resolve) => site.listen(0, "127.0.0.1", resolve));
  const command = fileURLToPath(new URL("../../../toolkits/frontend/scripts/walk-view", import.meta.url));
  const view = spawn(process.execPath, [command, "serve", "--page", `http://127.0.0.1:${site.address().port}/`], {
    env: { ...process.env, HOME: home, WALK_VIEW_RUNTIME_DIR: join(home, "runtime"), WALK_VIEW_PORT: "0", WALK_VIEW_BROWSER_PORT: "0" },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const exited = once(view, "exit");
  await new Promise((resolve, reject) => {
    view.stdout.on("data", (chunk) => String(chunk).includes("serving on") && resolve());
    exited.then(([status]) => reject(new Error(`walk-view serve exited ${status}`)));
  });
  return {
    async close() {
      view.kill("SIGTERM");
      await exited;
      site.close();
      site.closeAllConnections();
    },
  };
}

const browser = await (channel === "walk-view" ? walkView() : playwright());

const own = cgroupOf("self");
const seen = new Map();
let end = Date.now() + Number(watchMs);
let moved = false;
while (Date.now() < end) {
  for (const { pid, command } of browserProcesses()) {
    const cgroup = cgroupOf(pid);
    if (!cgroup || !command) continue;
    const [program, ...words] = command.split(" ");
    const name = [program, ...words.filter((word) => word.startsWith("--type="))].join(" ");
    const entry = seen.get(pid) ?? { pid, name, cgroups: new Set() };
    entry.cgroups.add(cgroup);
    seen.set(pid, entry);
    if (cgroup !== own && untilMoved && !moved) {
      moved = true;
      end = Math.min(end, Date.now() + 2000);
    }
  }
  await sleep(50);
}
await browser.close();
console.log(JSON.stringify({ own, processes: [...seen.values()].map((entry) => ({ ...entry, cgroups: [...entry.cgroups] })) }));
