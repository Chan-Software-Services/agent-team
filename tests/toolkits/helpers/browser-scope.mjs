// Run inside a systemd scope by tests/toolkits/browser-scope.test.mjs: starts Playwright's
// Chromium as a project's test does, with this process's environment, opens a page, and watches
// which cgroup each of the browser's processes is in.
//
//   node browser-scope.mjs <channel> <watch-ms> [until-moved]
//
// <channel> is one of playwright-core's: chromium-headless-shell (its default headless browser),
// chromium (its full browser in the new headless mode) or chrome (the machine's Google Chrome,
// which chrome-devtools-axi drives). It watches for <watch-ms>, or with until-moved only until
// a process is in another cgroup than this one (and two seconds more, for the rest to follow),
// and prints one JSON object: own, this process's cgroup, and processes, each {pid, name,
// cgroups} with every cgroup it was seen in.
import { readdirSync, readFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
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

const browser = await chromium.launch(channel === "chromium-headless-shell" ? {} : { channel });
const page = await browser.newPage();
await page.setContent("<title>scope</title>");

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
