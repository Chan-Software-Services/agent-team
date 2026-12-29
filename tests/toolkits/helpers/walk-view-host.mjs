// A headless host as `walk-view try`, `stop`, `status` and `check` see it, with no real user
// manager and no real Tailscale: stub systemd-run, systemctl, journalctl and tailscale on PATH,
// and a tailnet whose connections go nowhere real (fake-tailnet.cjs). The stub systemd-run runs
// the unit's command for real, detached, with the --setenv variables alone, its output kept as
// the unit's journal. `look open`, `close` and `status` meet the same host.
//
//   const host = fakeHost(t);         a host set up as sops/machine-setup.md says: tag
//                                     tag:team-host, one Serve handler, and three devices of one
//                                     login that answer no connection; every unit ends with `t`
//   await host.run(args, { env });    walk-view run to its end there: { status, stdout, stderr }
//   await host.look(args, { env })    servers/look.mjs the same way, on a free port, its runtime
//                                     directory host.lookDir
//   host.tailnet(change)              `change(t)` edits { status, serve, connects }, what the
//                                     stub tailscale prints and each "address:port" meets
//   host.withoutTailscale()           no tailscale on PATH from now on
//   host.noUserManager()              systemctl --user no longer answers
//   host.anotherStartAtJournal()      another start takes the unit's name when the journal is
//                                     next read, before it answers
//   host.units()                      the arguments of each systemd-run call
//   host.running(name)                the pid of that unit's process, the walk view's when no name
//                                     is given, or null
//   host.connects()                   each "address:port" a check connected to
//   host.home, host.dir, host.stateDir, host.lookDir
import { chmodSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { delimiter, join } from "node:path";
import { repoRoot, tempDir } from "./mcp.mjs";
import { ownedPid } from "./process.mjs";
import { runScript } from "./proto.mjs";
import { pathWithoutTailscale, runView, viewEnv } from "./walk-view.mjs";

const tailnetPreload = join(repoRoot, "tests", "toolkits", "helpers", "fake-tailnet.cjs");
const lookCli = join(repoRoot, "servers", "look.mjs");

// Shared by the stubs: a unit is the file <name>.pid in the directory above theirs, empty while it
// starts, and its journal <name>.journal. systemd-run is given the name, the others <name>.service.
const common = `
const fs = require("node:fs");
const path = require("node:path");
const dir = path.dirname(__dirname);
const args = process.argv.slice(2);
const name = args.includes("--unit") ? args[args.indexOf("--unit") + 1]
  : /([\\w-]+)\\.service/.exec(args.join(" "))?.[1];
const unitFile = path.join(dir, name + ".pid");
const journal = path.join(dir, name + ".journal");
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
const unit = () => {
  let text;
  try { text = fs.readFileSync(unitFile, "utf8"); } catch { return null; }
  return text === "" ? { starting: true } : alive(Number(text)) ? { pid: Number(text) } : null;
};
`;

const stubs = {
  "systemd-run": `
const { spawn } = require("node:child_process");
fs.appendFileSync(path.join(dir, "units.jsonl"), JSON.stringify(args) + "\\n");
const claim = () => fs.writeFileSync(unitFile, "", { flag: "wx" });
try { claim(); } catch {
  if (unit()) {
    process.stderr.write("Failed to start transient service unit: Unit " + name + ".service was already loaded or has a fragment file.\\n");
    process.exit(1);
  }
  fs.rmSync(unitFile, { force: true });
  claim();
}
const env = Object.fromEntries(args.filter((a) => a.startsWith("--setenv=")).map((a) => {
  const [name, ...value] = a.slice("--setenv=".length).split("=");
  return [name, value.join("=")];
}));
const [command, ...rest] = args.slice(args.indexOf("--") + 1);
const out = fs.openSync(journal, "a");
const child = spawn(command, rest, { env, detached: true, stdio: ["ignore", out, out] });
fs.writeFileSync(unitFile, String(child.pid));
fs.appendFileSync(path.join(dir, "pids"), child.pid + "\\n");
child.unref();
`,
  systemctl: `
if (fs.existsSync(path.join(dir, "no-user-manager"))) {
  process.stderr.write("Failed to connect to bus\\n");
  process.exit(1);
}
const verb = args[1];
if (verb === "show") process.stdout.write("260\\n");
else if (verb === "is-active") {
  const found = unit();
  process.stdout.write(found ? (found.starting ? "activating\\n" : "active\\n") : "inactive\\n");
  process.exit(found ? 0 : 3);
} else if (verb === "stop") {
  const found = unit();
  if (found?.pid) {
    process.kill(found.pid, "SIGTERM");
    const deadline = Date.now() + 10000;
    while (alive(found.pid) && Date.now() < deadline) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    if (alive(found.pid)) process.kill(found.pid, "SIGKILL");
  }
  fs.rmSync(unitFile, { force: true });
} else {
  process.stderr.write("systemctl stub: unplanned call: " + args.join(" ") + "\\n");
  process.exit(127);
}
`,
  journalctl: `
const other = path.join(dir, "another-start");
if (fs.existsSync(other)) {
  fs.rmSync(other);
  const child = require("node:child_process").spawn(process.execPath, ["-e", "setTimeout(() => {}, 600000)"], { detached: true, stdio: "ignore" });
  fs.writeFileSync(unitFile, String(child.pid));
  fs.appendFileSync(path.join(dir, "pids"), child.pid + "\\n");
  child.unref();
}
let lines = [];
try { lines = fs.readFileSync(journal, "utf8").split("\\n").filter(Boolean); } catch {}
if (lines.length) process.stdout.write(lines.at(-1) + "\\n");
`,
  tailscale: `
const tailnet = JSON.parse(fs.readFileSync(path.join(dir, "tailnet.json"), "utf8"));
const asked = args.join(" ");
const answer = asked === "status --json" ? tailnet.status : asked === "serve status --json" ? tailnet.serve : undefined;
if (answer === undefined) { process.stderr.write("tailscale stub: unplanned call: " + asked + "\\n"); process.exit(127); }
if (typeof answer === "string") { process.stderr.write(answer + "\\n"); process.exit(1); }
process.stdout.write(JSON.stringify(answer) + "\\n");
`,
};

const device = (id, name, address) => ({
  ID: id,
  HostName: name,
  DNSName: `${name}.example.ts.net.`,
  UserID: 1,
  Online: true,
  TailscaleIPs: [address],
});

const setUp = () => ({
  status: {
    BackendState: "Running",
    Self: { ID: "n0", DNSName: "team-host.example.ts.net.", UserID: 9, Tags: ["tag:team-host"], Online: true },
    Peer: {
      "nodekey:1": device("n1", "desktop", "100.64.0.1"),
      "nodekey:2": device("n2", "laptop", "100.64.0.2"),
      "nodekey:3": device("n3", "phone", "100.64.0.3"),
    },
    User: { 1: { LoginName: "someone@example.com" }, 9: { LoginName: "tagged-devices" } },
  },
  serve: {
    TCP: { 80: { HTTP: true } },
    Web: { "team-host.example.ts.net:80": { Handlers: { "/": { Proxy: "http://127.0.0.1:7979" } } } },
  },
  connects: {},
});

export function fakeHost(t) {
  const dir = tempDir("walk-view-host");
  const bin = join(dir, "bin");
  mkdirSync(bin);
  for (const [name, body] of Object.entries(stubs)) {
    writeFileSync(join(bin, name), `#!${process.execPath}\n${common}${body}`);
    chmodSync(join(bin, name), 0o755);
  }
  const tailnetFile = join(dir, "tailnet.json");
  const tailnet = setUp();
  const save = () => writeFileSync(tailnetFile, JSON.stringify(tailnet));
  save();
  const home = tempDir("walk-view-home");
  const stateDir = join(home, "state");

  const lines = (name) => {
    try {
      return readFileSync(join(dir, name), "utf8").split("\n").filter(Boolean);
    } catch (error) {
      if (error.code === "ENOENT") return [];
      throw error;
    }
  };
  const owned = new Set();
  const own = () => {
    for (const pid of lines("pids")) {
      if (owned.has(pid)) continue;
      owned.add(pid);
      try {
        ownedPid(t, Number(pid));
      } catch {
        // It has already ended.
      }
    }
  };

  const lookDir = join(home, "look");
  const environment = {
    HOME: home,
    PATH: `${bin}${delimiter}${pathWithoutTailscale()}`,
    TEAM_KERNEL: "Linux",
    WALK_VIEW_STATE_DIR: stateDir,
    NODE_OPTIONS: `--require=${tailnetPreload}`,
    FAKE_TAILNET: tailnetFile,
    LOOK_RUNTIME_DIR: lookDir,
    LOOK_PORT: "0",
  };

  return {
    dir,
    home,
    stateDir,
    lookDir,
    async run(args, { env = {} } = {}) {
      const result = await runView(t, args, { env: { ...environment, ...env } });
      own();
      return result;
    },
    async look(args, { env = {} } = {}) {
      const result = await runScript(t, process.execPath, [lookCli, ...args], {
        env: viewEnv({ ...environment, ...env }),
      });
      own();
      return result;
    },
    tailnet(change) {
      change(tailnet);
      save();
    },
    withoutTailscale: () => rmSync(join(bin, "tailscale")),
    noUserManager: () => writeFileSync(join(dir, "no-user-manager"), ""),
    anotherStartAtJournal: () => writeFileSync(join(dir, "another-start"), ""),
    units: () => lines("units.jsonl").map((line) => JSON.parse(line)),
    running(name = "agent-team-walk-view") {
      try {
        const pid = Number(readFileSync(join(dir, `${name}.pid`), "utf8"));
        process.kill(pid, 0);
        return pid;
      } catch {
        return null;
      }
    },
    connects: () => lines("connects.log"),
  };
}
