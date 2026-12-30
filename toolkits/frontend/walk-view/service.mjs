// The walk view as a unit of the user's systemd manager (unit.mjs), so that it outlives the session
// that started it: scripts/walk-view's `try`, `stop` and `status`.
//
//   await startTry(env)   starts `serve --try` as agent-team-walk-view in agent-team.slice, returns
//                         { key, port } once the view answers, its Chromium started; throws a
//                         one-line reason, leaving no unit of its own, when it cannot
//   await stop(env)       stops the unit and waits for its end: true, or false with none
//   await running(env)    what runs, in words with the way to end it, or null: the unit, or a view
//                         that `serve` runs in the foreground
//   await viewStatus(env) what the running view's /status says (server.mjs), or null
import { fileURLToPath } from "node:url";
import { checkPortFree } from "./browser.mjs";
import { checkRuntimeDir, readState, runtimeDir } from "./runtime.mjs";
import { webSocketServer } from "./server.mjs";
import { hasUserManager, userUnit } from "./unit.mjs";

const command = fileURLToPath(new URL("../scripts/walk-view", import.meta.url));
const startMs = 30_000;
const unit = userUnit({
  name: "agent-team-walk-view",
  what: "the try",
  prefix: "walk-view: ",
  properties: ["OOMScoreAdjust=1000", "MemoryMax=2G"],
  passed: [
    "HOME",
    "PATH",
    "TEAM_HOME",
    "TEAM_CHROME",
    "WALK_VIEW_RUNTIME_DIR",
    "WALK_VIEW_STATE_DIR",
    "WALK_VIEW_PORT",
    "WALK_VIEW_BROWSER_PORT",
    "WALK_VIEW_POLL_MS",
  ],
});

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

export async function running(env) {
  const status = await viewStatus(env);
  if (!status && !(await unit.runs(env))) return null;
  return `${status?.mode === "try" ? "a try is running" : "the walk view is running"}; walk-view stop ends it`;
}

export async function startTry(env) {
  if (!(await hasUserManager(env))) throw new Error("try runs only on Linux with a user manager that answers");
  const other = (await unit.runs(env)) && (await running(env));
  if (other) throw new Error(other);
  await webSocketServer();
  checkRuntimeDir(runtimeDir(env));
  await checkPortFree(Number(env.WALK_VIEW_PORT || 7979));
  await checkPortFree(Number(env.WALK_VIEW_BROWSER_PORT || 9222));
  return unit.start(env, [process.execPath, command, "serve", "--try"], {
    answer: () => ask(env),
    taken: () => running(env),
    waitMs: Number(env.WALK_VIEW_START_MS) || startMs,
  });
}

export const stop = (env) => unit.stop(env);
