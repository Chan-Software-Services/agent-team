// The walk view's two directories: the runtime directory and the state.json a running view keeps
// in it, { key, pid, port, since }, mode 0600, the one place its key is written; and the state
// directory, which keeps what outlasts a view (a try's figures, the network check's record).
//
//   runtimeDir(env)          WALK_VIEW_RUNTIME_DIR, else $XDG_RUNTIME_DIR/agent-team-walk-view;
//                            throws with neither set. runtimeDir(env, { own, name }) is another
//                            view's, by its variable and its directory's name: an opened
//                            prototype keeps its state.json by the same rules
//   checkRuntimeDir(dir)     makes it mode 0700 when it is missing; throws a one-line reason when
//                            it is a link or no directory, another user's, or open to others
//   writeState(dir, state)   replaces state.json
//   readState(dir)           what state.json holds, or null without one; refuses the directory as
//                            checkRuntimeDir does, but makes none
//   removeState(dir, key)    removes state.json while it still holds `key`, so a view that ends
//                            leaves a later view's state alone
//   stateDir(env)            WALK_VIEW_STATE_DIR, else ~/.local/state/agent-team/walk-view
import { lstatSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const walkView = { own: "WALK_VIEW_RUNTIME_DIR", name: "agent-team-walk-view" };

export function runtimeDir(env = process.env, { own, name } = walkView) {
  if (env[own]) return env[own];
  if (env.XDG_RUNTIME_DIR) return join(env.XDG_RUNTIME_DIR, name);
  throw new Error("XDG_RUNTIME_DIR is not set, so there is no runtime directory for the view's key");
}

export const stateDir = (env = process.env) =>
  env.WALK_VIEW_STATE_DIR || join(env.HOME || homedir(), ".local", "state", "agent-team", "walk-view");

export function checkRuntimeDir(dir) {
  if (!lstatSync(dir, { throwIfNoEntry: false })) mkdirSync(dir, { recursive: true, mode: 0o700 });
  refuseOpenDir(dir);
}

function refuseOpenDir(dir) {
  const stat = lstatSync(dir);
  if (!stat.isDirectory()) throw new Error(`the runtime directory ${dir} is a link or not a directory`);
  if (stat.uid !== process.getuid()) throw new Error(`the runtime directory ${dir} is owned by another user (uid ${stat.uid})`);
  const mode = stat.mode & 0o777;
  if (mode & 0o077) {
    throw new Error(`the runtime directory ${dir} is open to others (mode ${mode.toString(8).padStart(4, "0")}); make it 0700 or remove it`);
  }
}

const stateFile = (dir) => join(dir, "state.json");

export function writeState(dir, state) {
  const partial = join(dir, `.state.json.${process.pid}`);
  rmSync(partial, { force: true });
  writeFileSync(partial, `${JSON.stringify(state)}\n`, { mode: 0o600, flag: "wx" });
  renameSync(partial, stateFile(dir));
}

export function readState(dir) {
  if (!lstatSync(dir, { throwIfNoEntry: false })) return null;
  refuseOpenDir(dir);
  try {
    return JSON.parse(readFileSync(stateFile(dir), "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
}

export function removeState(dir, key) {
  try {
    if (JSON.parse(readFileSync(stateFile(dir), "utf8")).key === key) rmSync(stateFile(dir));
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
}
