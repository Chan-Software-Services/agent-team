// Build a prototype page from a project's own styles, take pictures of it, keep the ones Daniel
// picks and set the built screen beside them.
//
// Usage: node servers/look.mjs <subcommand> [--dir <directory>] ...
import { parseArgs } from "node:util";
import { readFileSync } from "node:fs";

import { Problem } from "./look/common.mjs";
import { page } from "./look/build.mjs";
import { drop, pick, takeOver } from "./look/pick.mjs";
import { shoot } from "./look/shoot.mjs";

class Usage extends Error {}

const SUBCOMMANDS = {
  page: {
    options: {
      worktree: { type: "string" }, at: { type: "string" },
      recipe: { type: "string", multiple: true, default: [] },
    },
    run: ({ dir, worktree, at, recipe }) =>
      page({ dir, worktree: needed("worktree", worktree), at: needed("at", at), recipes: recipe }),
  },
  shoot: {
    options: { round: { type: "string" } },
    run: ({ dir, round }) => {
      if (round !== undefined && !/^[1-9]\d*$/.test(round)) throw new Usage(`no round ${round}`);
      return shoot({ dir, round: round && Number(round) });
    },
  },
  pick: {
    positionals: true,
    options: { from: { type: "string" }, as: { type: "string" }, drop: { type: "string" } },
    run: ({ dir, from, as, drop: part }, options) => {
      if (part !== undefined) {
        if (from || as || options.length) throw new Usage("--drop takes one part and nothing else");
        return drop(part);
      }
      if (!from !== !as) throw new Usage("--from and --as go together");
      return from ? takeOver({ from, as, options }) : pick({ dir, options });
    },
  },
};

const needed = (name, value) => {
  if (!value) throw new Usage(`--${name} is needed`);
  return value;
};

function header() {
  const lines = readFileSync(new URL(import.meta.url), "utf8").split("\n");
  return lines.slice(0, lines.findIndex((line) => !line.startsWith("//")))
    .map((line) => line.replace(/^\/\/ ?/, "")).join("\n");
}

async function main([name, ...args]) {
  if ([name, ...args].some((arg) => arg === "--help" || arg === "-h")) {
    process.stdout.write(`${header()}\n`);
    return;
  }
  const subcommand = Object.hasOwn(SUBCOMMANDS, name ?? "") ? SUBCOMMANDS[name] : null;
  if (!subcommand) {
    throw new Usage(`${name ? `no subcommand ${name}` : "a subcommand is needed"}: `
      + Object.keys(SUBCOMMANDS).join(", "));
  }
  let read;
  try {
    read = parseArgs({
      args, allowPositionals: subcommand.positionals ?? false,
      options: { dir: { type: "string", default: ".scratch/task/proto" }, ...subcommand.options },
    });
  } catch (error) {
    if (!error.code?.startsWith("ERR_PARSE_ARGS")) throw error;
    throw new Usage(error.message);
  }
  await subcommand.run(read.values, read.positionals);
}

try {
  await main(process.argv.slice(2));
} catch (error) {
  if (!(error instanceof Problem || error instanceof Usage)) throw error;
  process.stderr.write(`look: ${error.message}\n`);
  process.exitCode = error instanceof Usage ? 2 : 1;
}
