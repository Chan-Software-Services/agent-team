// The walk view as a unit of the user's systemd manager, so that it outlives the session that
// started it: scripts/walk-view's `try`, `stop` and `status`.
//
//   await startTry(env)   starts `serve --try` as agent-team-walk-view in agent-team.slice, returns
//                         { key, port } once the view answers, its Chromium started; throws a
//                         one-line reason, leaving no unit of its own, when it cannot
//   await stop(env)       stops the unit and waits for its end: true, or false with none
//   await viewStatus(env) what the running view's /status says (server.mjs), or null
import { execFile } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { checkPortFree } from "./browser.mjs";
import { checkRuntimeDir, readState, runtimeDir } from "./runtime.mjs";
import { webSocketServer } from "./server.mjs";

const unit = "agent-team-walk-view";
const command = fileURLToPath(new URL("../scripts/walk-view", import.meta.url));
const startMs = 30_000;
// What the unit gets of the caller's environment, since the user manager's is not the caller's.
const passed = [
  "HOME",
  "PATH",
  "TEAM_HOME",
  "TEAM_CHROME",
  "WALK_VIEW_RUNTIME_DIR",
  "WALK_VIEW_STATE_DIR",
  "WALK_VIEW_PORT",
  "WALK_VIEW_BROWSER_PORT",
  "WALK_VIEW_POLL_MS",
];

function call(env, program, args) {
  return new Promise((done) => {
    execFile(program, args, { env, timeout: 30_000 }, (error, stdout, stderr) =>
      done({ ok: !error, out: stdout.trim(), err: stderr.trim().split("\n")[0] || error?.message || "" }),
    );
  });
}

const systemctl = (env, ...args) => call(env, "systemctl", ["--user", ...args]);

async function hasUserManager(env) {
  const kernel = env.TEAM_KERNEL || (process.platform === "linux" ? "Linux" : process.platform);
  return kernel === "Linux" && (await systemctl(env, "show", "-P", "Version")).out !== "";
}

// Whether the unit runs, starting and stopping included.
const unitRuns = async (env) => !["", "inactive", "failed"].includes((await systemctl(env, "is-active", `${unit}.service`)).out);

// What the view named in state.json answers, with the port and key it was asked by, or null when
// none answers: a view that was killed leaves its state behind, and another program may answer on
// its port by then.
async function ask(env) {
  const state = readState(runtimeDir(env));
  if (!state) return null;
  const answer = await fetch(`http://127.0.0.1:${state.port}/status`, {
    headers: { "walk-view-key": state.key },
    signal: AbortSignal.timeout(2000),
  }).catch(() => null);
  const status = answer?.ok ? await answer.json().catch(() => null) : null;
  return ["try", "walk"].includes(status?.mode) ? { status, key: state.key, port: state.port } : null;
}

export async function viewStatus(env) {
  return (await ask(env))?.status ?? null;
}

async function refuseRunning(env) {
  const running = await viewStatus(env);
  const what = running?.mode === "try" ? "a try is running" : "the walk view is running";
  throw new Error(`${what}; walk-view stop ends it`);
}

// The last thing the unit's own process said since `from`, in seconds since 1970.
async function lastWords(env, from) {
  const { out } = await call(env, "journalctl", ["--user", "--no-pager", "-o", "cat", `--since=@${from}`, "-n", "1", `_SYSTEMD_USER_UNIT=${unit}.service`]);
  return out.split("\n").at(-1).replace(/^walk-view: /, "");
}

export async function startTry(env) {
  if (!(await hasUserManager(env))) throw new Error("try runs only on Linux with a user manager that answers");
  if (await unitRuns(env)) await refuseRunning(env);
  await webSocketServer();
  checkRuntimeDir(runtimeDir(env));
  await checkPortFree(Number(env.WALK_VIEW_PORT || 7979));
  await checkPortFree(Number(env.WALK_VIEW_BROWSER_PORT || 9222));

  const from = Math.floor(Date.now() / 1000);
  const started = await call(env, "systemd-run", [
    "--user",
    "--collect",
    "--quiet",
    "--unit",
    unit,
    "--slice",
    "agent-team.slice",
    "-p",
    "OOMScoreAdjust=1000",
    "-p",
    "MemoryMax=2G",
    ...passed.filter((name) => env[name] !== undefined).map((name) => `--setenv=${name}=${env[name]}`),
    "--",
    process.execPath,
    command,
    "serve",
    "--try",
  ]);
  if (!started.ok) {
    // Another start took the unit's one name first: its unit is not ours to stop.
    if (await unitRuns(env)) await refuseRunning(env);
    throw new Error(`systemd-run could not start the view: ${started.err}`);
  }

  const waitMs = Number(env.WALK_VIEW_START_MS) || startMs;
  const deadline = Date.now() + waitMs;
  let ended = false;
  while (!ended && Date.now() < deadline) {
    const up = await ask(env);
    if (up) return up;
    ended = !(await unitRuns(env));
    await sleep(100);
  }
  const said = await lastWords(env, from);
  // An ended unit's name may be another start's by now, so only one still running is stopped.
  if (!ended) await systemctl(env, "stop", `${unit}.service`);
  const unanswered = `no answer in ${waitMs / 1000} s${said && `; it last said: ${said}`}`;
  throw new Error(`the try did not start: ${ended ? said || "it ended without a word" : unanswered}`);
}

export async function stop(env) {
  if (!(await hasUserManager(env)) || !(await unitRuns(env))) return false;
  const stopped = await systemctl(env, "stop", `${unit}.service`);
  if (await unitRuns(env)) throw new Error(`could not stop ${unit}: ${stopped.err}`);
  return true;
}
