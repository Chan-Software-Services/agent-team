// An opened prototype as a unit of the user's systemd manager, so that it outlives the session that
// opened it: `look open`, `close` and `status`, and `serve`, which the unit runs. The unit, the
// network check, the port and the way to state.json are the walk view's own.
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

import { checkPortFree } from "../../toolkits/frontend/walk-view/browser.mjs";
import { checkRuntimeDir, readState } from "../../toolkits/frontend/walk-view/runtime.mjs";
import { running } from "../../toolkits/frontend/walk-view/service.mjs";
import { check } from "../../toolkits/frontend/walk-view/tailnet.mjs";
import { hasUserManager, userUnit } from "../../toolkits/frontend/walk-view/unit.mjs";
import { Problem, refuse, say } from "./common.mjs";
import { lookRuntimeDir, optionsOf, portOf, serveOpen } from "./open-server.mjs";

const COMMAND = fileURLToPath(new URL("../look.mjs", import.meta.url));
const unit = userUnit({
  name: "agent-team-look",
  what: "the prototype",
  prefix: "look: ",
  properties: ["MemoryMax=256M"],
  passed: ["HOME", "PATH", "TEAM_HOME", "XDG_RUNTIME_DIR", "LOOK_RUNTIME_DIR", "LOOK_PORT", "LOOK_POLL_MS"],
});

// What the prototype named in state.json answers, with its key, or null when none answers: one that
// was killed leaves its state behind, and another program may answer on its port by then.
async function ask(env) {
  const state = readState(lookRuntimeDir(env));
  if (!state) return null;
  const answer = await fetch(`http://127.0.0.1:${state.port}/status`, {
    headers: { "look-key": state.key },
    signal: AbortSignal.timeout(2000),
  }).catch(() => null);
  const status = answer?.ok ? await answer.json().catch(() => null) : null;
  return Array.isArray(status?.options) ? { status, key: state.key } : null;
}

// The walk view's modules give a reason as a plain Error of one line; a fault of the code has a
// class or a code of its own, and keeps its stack.
const named = (run) => async (...args) => {
  try {
    return await run(...args);
  } catch (error) {
    if (error.constructor !== Error || error.code) throw error;
    throw new Problem(error.message);
  }
};

function refuseOtherRoles({ AGENT_TEAM_ROLE: role }) {
  if (role && role !== "coordinator") {
    refuse("only the coordinator and Daniel open or close a prototype");
  }
}

export const open = named(async ({ directories, option, env = process.env }) => {
  refuseOtherRoles(env);
  optionsOf(directories, option);
  if (!(await hasUserManager(env))) {
    refuse("open runs only on Linux with a user manager that answers");
  }
  const view = await running(env);
  if (view) refuse(view);
  const network = await check(env);
  if (network.unkept) process.stderr.write(`look: the check's record was not kept: ${network.unkept}\n`);
  if (!network.ok) refuse(`no link: ${network.why}`);
  checkRuntimeDir(lookRuntimeDir(env));
  if (await unit.stop(env)) say("look: closed the prototype that was open");
  await checkPortFree(portOf(env));
  const command = [
    process.execPath, COMMAND, "serve",
    ...directories.flatMap((directory) => ["--dir", resolve(directory)]),
    ...(option === undefined ? [] : ["--option", option]),
  ];
  const { key } = await unit.start(env, command, {
    answer: () => ask(env),
    taken: async () => "another look open came first; run it again to replace that one",
    waitMs: Number(env.LOOK_START_MS) || 30_000,
  });
  say(`http://${network.name}/#${key}`);
});

export const close = named(async (env = process.env) => {
  refuseOtherRoles(env);
  say(await unit.stop(env) ? "look: closed" : "look: no prototype is open");
});

export const status = named(async (env = process.env) => {
  const found = (await ask(env))?.status;
  if (!found) return say("look: no prototype is open");
  const { since, options, idle_seconds: idle } = found;
  say(`look: a prototype is open since ${since}, options ${options.join(", ")}, `
    + (idle === null ? "no option loaded yet" : `the last one loaded ${idle} s ago`));
});

export const serve = named(async ({ directories, option, env = process.env }) => {
  refuseOtherRoles(env);
  await serveOpen({ directories, option, env });
});
