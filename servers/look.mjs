// Build a prototype page from a project's own styles, take pictures of it, keep the ones Daniel
// picks and set the built screen beside them.
//
// Usage: node servers/look.mjs <subcommand> [--dir <directory>] ...
//
//   page --worktree <path> --at <commit> [--recipe <file>]...
//     Builds <directory>/page.json from page.html, proto.css (optional) and the app's styles, which
//     are read at the commit. A recipe is JSON: "sheets", the app's entry style sheets; "public", the
//     directory "/" means in a url(); "scoped", the .vue files whose <style> blocks are taken;
//     "images", a name to a path, used in page.html as look:image:<name>. Several add up.
//     A class word no rule matches is printed.
//   shoot [--round <n>]
//     Takes the pictures <directory>/shots.json lists into shots/<option>-<view>.png, each under a
//     strip with its name. An entry is {"round": 1, "option": "B2", "view": "phone", "width": 390,
//     "height": 844, "query": "layout=b2", "caption": "..."}, with "scale" (2) and "full" (false)
//     optional; a width of 640 or less is a touch phone. "taken": "<png>" in place of the width,
//     height and query is a picture of the real app, at most 700 KB with its strip.
//   pick [<option>...]
//     Keeps the options, or all, in .scratch/task/pick/<last word of the directory>/, in place of
//     what was picked from the same directory before, and prints the spec's "Pick:" line.
//   pick --from <a pick directory> --as <name> [<option>...]
//     Takes over another task's pick, each part as <name>-<part> and its pick.md as <name>.md.
//   pick --drop <part>
//     Takes a part out of the pick.
//   compare --head <sha> --option <option>... --built <option>-<view>=<png>...
//           [--differences <file>]
//     Writes, in .scratch/task/pick/, a picture of each pair, the pick drawn again from what
//     pick.json hashes, then compare.json and compare.md, the text for the thread. A difference is
//     {"option": "B2", "view": "phone", "words": "...", "reason": "..."}, the reason null when
//     nobody gave one, in a JSON list.
//
// The directory is .scratch/task/proto unless --dir names another. page.html is markup alone: no
// script, no handler and no address, and what a click does is data-set="tab=two",
// data-toggle="drawer", data-when="tab=two" and data-class="tab=two:is-active".
//
// Exits 0 when done, 1 with each problem named on stderr (shoot still writes a picture that has
// one, to look at, but no "taken" one over 700 KB), and 2 for a malformed command line.
import { parseArgs } from "node:util";
import { readFileSync } from "node:fs";

import { Problem } from "./look/common.mjs";
import { page } from "./look/build.mjs";
import { compare } from "./look/compare.mjs";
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
  compare: {
    options: {
      head: { type: "string" }, differences: { type: "string" },
      option: { type: "string", multiple: true, default: [] },
      built: { type: "string", multiple: true, default: [] },
    },
    run: ({ head, option, built, differences }) => {
      if (!/^[0-9a-f]{40}$/.test(needed("head", head))) {
        throw new Usage(`--head is a commit's whole sha, 40 characters, not ${head}`);
      }
      needed("option", option.length);
      return compare({ head, options: option, differences, built: built.map((pair) => {
        const [, name, path] = /^([^=]+)=(.+)$/.exec(pair) ?? [];
        if (!name) throw new Usage(`--built is <option>-<view>=<png>, not ${pair}`);
        return { name, path };
      }) });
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
