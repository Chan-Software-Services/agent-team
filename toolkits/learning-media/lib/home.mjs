// The media home: where it is, and the refusal that keeps Daniel's pieces out of the public
// agent-team repository.
//
//   toolkitDir, checkoutDir   this toolkit, and the agent-team checkout it runs from
//   MediaError                an error the command prints as its one line, with its exit code
//                             (1 refused or failed, 2 usage error)
//   homePath(env)             LEARNING_MEDIA_HOME, "~" expanded, else ~/learning-media; a value
//                             that is not absolute is a usage error
//   homeRefusal(home, advice) the refusal's message when the home resolves inside a checkout of
//                             the public repository, ending in the advice, else null
//   existingHome(env)         the home of a command that needs one made: refused, or missing,
//                             are both errors
import { execFileSync } from "node:child_process";
import { existsSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

export const toolkitDir = resolve(dirname(fileURLToPath(import.meta.url)), "..");
export const checkoutDir = resolve(toolkitDir, "..", "..");

export class MediaError extends Error {
  constructor(message, code = 1) {
    super(message);
    this.code = code;
  }
}

export function homePath(env = process.env) {
  const raw = env.LEARNING_MEDIA_HOME;
  if (raw === undefined || raw === "") return join(homedir(), "learning-media");
  const expanded = raw === "~" ? homedir() : raw.startsWith("~/") ? join(homedir(), raw.slice(2)) : raw;
  if (!isAbsolute(expanded)) {
    throw new MediaError(`media: LEARNING_MEDIA_HOME must be an absolute path, not ${raw}`, 2);
  }
  return resolve(expanded);
}

const inside = (path, dir) => path === dir || path.startsWith(dir.endsWith(sep) ? dir : dir + sep);

function nearestExisting(path) {
  let at = path;
  while (!existsSync(at)) at = dirname(at);
  return realpathSync(at);
}

// git with none of the caller's GIT_ variables, which would point it at another repository.
function originOf(dir) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));
  try {
    return execFileSync("git", ["-C", dir, "config", "--get", "remote.origin.url"], { env, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch {
    return "";
  }
}

// "owner/name", lowercased, from an HTTPS or an SSH URL; null for anything else.
export function repositoryOf(url) {
  const match = url.trim().replace(/\/+$/, "").replace(/\.git$/i, "").match(/[:/]([^/:]+)\/([^/:]+)$/);
  return match ? `${match[1]}/${match[2]}`.toLowerCase() : null;
}

export function homeRefusal(home, advice = "set LEARNING_MEDIA_HOME to a private place") {
  const message = `media: the media home ${home} is inside a checkout of the public agent-team repository; ${advice}`;
  const at = nearestExisting(home);
  if (inside(at, realpathSync(checkoutDir))) return message;
  const ours = repositoryOf(originOf(checkoutDir));
  if (!ours) return null;
  // Every work tree above the home, the nearest first, so one nested in a clone is still held.
  for (let dir = at; ; dir = dirname(dir)) {
    if (existsSync(join(dir, ".git")) && repositoryOf(originOf(dir)) === ours) return message;
    if (dirname(dir) === dir) return null;
  }
}

export function existingHome(env = process.env) {
  const home = homePath(env);
  const refusal = homeRefusal(home);
  if (refusal) throw new MediaError(refusal);
  if (!existsSync(home)) throw new MediaError(`media: no media home at ${home}; run media new first`);
  return home;
}
