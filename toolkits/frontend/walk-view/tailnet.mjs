// `walk-view check`: whether this host's Tailscale is set up as sops/machine-setup.md, "A headless
// host", "The walk view's network", says, so that Daniel's own devices reach the view and this
// host reaches none of theirs.
//
//   const found = await check(env);
//       found.points   each point as one line, "ok: ...", "FAILED: ..." or "not tested: ..."
//       found.ok       nothing FAILED, there is a device, and each is ok now or was ok when last
//                      tried
//       found.why      why not, in one line
//       found.name     this host's name in the tailnet, when `tailscale status` gave one
//       found.unkept   why checked.json could not be written, when it could not
//   With `tailscale` not installed the one point is "Tailscale is not set up here".
//
// The points: `tailscale status` answers, is running, and this host's only tag is tag:team-host;
// Serve has one handler, HTTP port 80 to http://127.0.0.1:7979, and allows Funnel on nothing; no
// device (a peer with no tag) takes or refuses a TCP connection to any of the ports below within
// 3 s, since either means the packet arrived; and the devices are one login's. A device's last ok
// and whether it has failed since are kept in checked.json in the state directory, by its node id.
import { execFile } from "node:child_process";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { connect } from "node:net";
import { dirname, join } from "node:path";
import { stateDir } from "./runtime.mjs";

const tag = "tag:team-host";
const target = "http://127.0.0.1:7979";
// SSH, the web ports, Windows file sharing and the remote desktops.
const ports = [22, 80, 443, 445, 3389, 5900, 47989];
const connectMs = 3000;
const notSetUp = "Tailscale is not set up here";

// What `tailscale <args>` printed, read as JSON: { json }, { missing } when there is no tailscale,
// or { error } with the first line it said.
function tailscale(env, args) {
  return new Promise((done) => {
    execFile("tailscale", args, { env, timeout: 10_000 }, (error, stdout, stderr) => {
      if (error?.code === "ENOENT") return done({ missing: true });
      try {
        if (!error) return done({ json: JSON.parse(stdout || "{}") });
      } catch {
        return done({ error: "what it printed is not JSON" });
      }
      done({ error: (stderr || stdout).trim().split("\n")[0] || error.message });
    });
  });
}

const ok = (text) => ({ verdict: "ok", text });
const failed = (text) => ({ verdict: "FAILED", text });
const untested = (text) => ({ verdict: "not tested", text });

function statusPoint(status) {
  if (status.BackendState !== "Running") return failed(`Tailscale is not running (it says ${status.BackendState})`);
  const tags = status.Self?.Tags ?? [];
  if (tags.length !== 1 || tags[0] !== tag) {
    return failed(tags.length ? `this host's tags are ${tags.join(", ")}, not ${tag} alone` : `this host has no tag, not ${tag} alone`);
  }
  if (!status.Self.DNSName) return failed("this host has no name in the tailnet, so there is no link to give");
  return ok(`Tailscale is running, and this host's only tag is ${tag}`);
}

// Every way Serve passes something on: each mount of each web port, each port passed on as TCP and
// each service, in the background config and in any foreground session's.
function handlers(config) {
  const configs = [config, ...Object.values(config.Foreground ?? {})];
  return configs.flatMap(({ TCP = {}, Web = {}, Services = {} }) => [
    ...Object.entries(Web).flatMap(([at, { Handlers = {} }]) =>
      Object.entries(Handlers).map(([mount, to]) => ({ port: at.slice(at.lastIndexOf(":") + 1), mount, to })),
    ),
    ...Object.entries(TCP)
      .filter(([, port]) => port.TCPForward !== undefined)
      .map(([port]) => ({ port })),
    ...Object.keys(Services).map((name) => ({ port: name })),
  ]);
}

function servePoint(config) {
  if ([config, ...Object.values(config.Foreground ?? {})].some(({ AllowFunnel = {} }) => Object.values(AllowFunnel).some(Boolean))) {
    return failed("Funnel is allowed, which opens the view to the internet");
  }
  const found = handlers(config);
  if (found.length === 0) return failed(`Serve has no handler; it must pass HTTP port 80 to ${target}`);
  if (found.length > 1) return failed(`Serve has ${found.length} handlers, not one`);
  const [{ port, mount, to }] = found;
  const plain = config.TCP?.[80]?.HTTP === true && Object.keys(config.TCP).length === 1;
  if (!plain || port !== "80" || mount !== "/" || to.Proxy !== target) return failed(`Serve does not pass HTTP port 80 to ${target}`);
  return ok(`Serve passes port 80 to ${target} alone, with Funnel off`);
}

// What a connection to a device's port met: "silent" (nothing within 3 s), "connected",
// "refused", or the code of an error that says neither.
function meet(address, port) {
  return new Promise((done) => {
    const socket = connect({ host: address, port });
    const end = (met) => {
      clearTimeout(timer);
      socket.destroy();
      done(met);
    };
    const timer = setTimeout(end, connectMs, "silent");
    socket.on("connect", () => end("connected"));
    socket.on("error", ({ code }) => end({ ECONNREFUSED: "refused", ECONNRESET: "refused", ETIMEDOUT: "silent" }[code] ?? code));
  });
}

const nameOf = (peer) => peer.DNSName?.split(".")[0] || peer.HostName || peer.ID;

// A device as it answers now: { device, verdict, said }.
async function probe(device) {
  const address = device.TailscaleIPs?.[0];
  if (!device.Online || !address) return { device, verdict: "not tested", said: "offline" };
  const met = await Promise.all(ports.map((port) => meet(address, port)));
  const reached = met.findIndex((one) => one === "connected" || one === "refused");
  if (reached >= 0) {
    const how = met[reached] === "connected" ? "took" : "refused";
    return { device, verdict: "FAILED", said: `${how} a connection on port ${ports[reached]}` };
  }
  const odd = met.findIndex((one) => one !== "silent");
  if (odd >= 0) return { device, verdict: "not tested", said: `could not be tried on port ${ports[odd]}: ${met[odd]}` };
  return { device, verdict: "ok", said: "no answer on any port tried" };
}

function loginPoint(status, devices) {
  const logins = new Map();
  for (const device of devices) {
    const login = status.User?.[device.UserID]?.LoginName ?? device.UserID;
    logins.set(login, [...(logins.get(login) ?? []), nameOf(device)]);
  }
  if (logins.size === 1) return ok("every device belongs to one login");
  return failed(`the devices belong to ${logins.size} logins (${[...logins.values()].map((names) => names.join(", ")).join("; ")})`);
}

const today = () => {
  const now = new Date();
  return [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((part) => String(part).padStart(2, "0")).join("-");
};

function readRecord(file) {
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch {
    // None yet, or one that cannot be read: every device is as never tested.
    return {};
  }
}

// The devices' points, and why they do not pass, or null. `sound` is whether the host's own setup
// passed: an answerless device says nothing of the policy while it is not.
function devicePoints(results, record, sound) {
  const points = [];
  let why = null;
  for (const { device, verdict, said } of results) {
    const before = record[device.ID] ?? {};
    let now = verdict;
    let words = said;
    if (verdict === "ok" && !sound) {
      now = "not tested";
      words = "not recorded while this host's setup is wrong";
    }
    if (now === "ok") record[device.ID] = { ok: today(), failed: false };
    if (now === "FAILED") record[device.ID] = { ...before, failed: true };
    const last = (record[device.ID] ?? {}).ok;
    const since = now === "not tested" && before.failed ? ", and failed since" : "";
    points.push({ verdict: now, text: `${nameOf(device)}: ${words} (last ok ${last ?? "never"}${since})` });
    if (now === "not tested" && (!last || before.failed)) {
      why ??= before.failed ? `${nameOf(device)} failed when it was last tried` : `${nameOf(device)} has not been tested yet`;
    }
  }
  return { points, why };
}

function keep(file, record) {
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  writeFileSync(`${file}.${process.pid}`, `${JSON.stringify(record)}\n`, { mode: 0o600 });
  renameSync(`${file}.${process.pid}`, file);
}

function verdictOf(points, untestedWhy, extra) {
  const why = points.find((point) => point.verdict === "FAILED")?.text ?? untestedWhy;
  return { points: points.map(({ verdict, text }) => `${verdict}: ${text}`), ok: why === null, why, ...extra };
}

export async function check(env = process.env) {
  const status = await tailscale(env, ["status", "--json"]);
  if (status.missing) return { points: [notSetUp], ok: false, why: notSetUp };
  if (status.error) return verdictOf([failed(`\`tailscale status\` did not answer: ${status.error}`)], null);
  const self = statusPoint(status.json);
  const name = status.json.Self?.DNSName?.replace(/\.$/, "");
  if (status.json.BackendState !== "Running") return verdictOf([self], null, { name });

  const serve = await tailscale(env, ["serve", "status", "--json"]);
  const served = serve.json ? servePoint(serve.json) : failed(`\`tailscale serve status\` did not answer: ${serve.error}`);

  const devices = Object.values(status.json.Peer ?? {})
    .filter((peer) => !peer.Tags?.length)
    .sort((a, b) => nameOf(a).localeCompare(nameOf(b)));
  const file = join(stateDir(env), "checked.json");
  const record = readRecord(file);
  const results = await Promise.all(devices.map(probe));
  const tried = devicePoints(results, record, self.verdict === "ok" && served.verdict === "ok");
  let unkept;
  try {
    if (devices.length) keep(file, record);
  } catch (error) {
    unkept = error.message;
  }
  const none = "no device of yours is on the tailnet";
  const points = [self, served, ...tried.points, devices.length ? loginPoint(status.json, devices) : untested(none)];
  return verdictOf(points, devices.length ? tried.why : none, { name, unkept });
}
