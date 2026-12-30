// An opened prototype for a test: a round's directory, and `look serve` over some of them.
//
//   roundOf({ options, body, css, round, name })
//                               a directory named `name` whose one page has the options, each drawn
//                               by the query layout=<option in lower case>
//   await servePages(t, directories, { option, env })
//                               the server on a free port, ended with the test: { url, key, link,
//                               output(), hasState(), child }
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { repoRoot, tempDir } from "./mcp.mjs";
import { owned } from "./process.mjs";
import { cleanEnvironment } from "./proto.mjs";
import { until } from "./walk-view.mjs";

const LOOK = join(repoRoot, "servers", "look.mjs");

export function roundOf({ options, body, css = "", round = 1, name = "proto" }) {
  const dir = join(tempDir("look-open"), name);
  mkdirSync(dir);
  writeFileSync(join(dir, "page.json"), JSON.stringify({ css, root: {}, body, commit: "0".repeat(40) }));
  writeFileSync(join(dir, "shots.json"), JSON.stringify(options.map((option) => ({
    round, option, view: "phone", width: 390, height: 844,
    query: `layout=${option.toLowerCase()}`, caption: `Option ${option}`,
  }))));
  return dir;
}

export async function servePages(t, directories, { option, env = {} } = {}) {
  const runtime = join(tempDir("look-runtime"), "look");
  const args = [
    ...directories.flatMap((dir) => ["--dir", dir]), ...(option ? ["--option", option] : []),
  ];
  const child = owned(t, spawn(process.execPath, [LOOK, "serve", ...args], {
    env: cleanEnvironment({ LOOK_PORT: "0", LOOK_RUNTIME_DIR: runtime, ...env }),
    stdio: ["ignore", "pipe", "pipe"],
  }));
  let output = "";
  for (const stream of [child.stdout, child.stderr]) {
    stream.on("data", (chunk) => { output += chunk; });
  }
  const url = await until(() => {
    if (child.exitCode !== null) throw new Error(`look serve ended: ${output}`);
    return /serving on (http:\/\/127\.0\.0\.1:\d+)\//.exec(output)?.[1];
  }, 20_000, () => `look serve does not say where it serves: ${output}`);
  const state = join(runtime, "state.json");
  const { key } = JSON.parse(readFileSync(state, "utf8"));
  return {
    url, key, link: `${url}/#${key}`, output: () => output, hasState: () => existsSync(state), child,
  };
}
