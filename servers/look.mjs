// Build a prototype page from a project's own styles, take pictures of it, open it for Daniel to
// click around in, keep the ones they pick and set the built screen beside them.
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
//     height and query is a picture of the real app, at most 700 KB with its strip. "option" is a
//     capital letter with an optional number, as B2; in an ask of several questions the question's
//     number stands before it, as 1B.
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
//   open [--dir <directory>]... [--option <option>]
//     Opens the pages of a round's directories behind one link for Daniel's devices on the private
//     network, http://<this host's name there>/#<key>, with a button for each option; the one named
//     is drawn first, else the first of the latest round. It closes an earlier prototype, and gives
//     no link while the walk view runs or its `check` does not pass. It closes by itself after four
//     hours in which no option was loaded. The coordinator's and Daniel's, as close is.
//   close
//     Closes it.
//   status
//     Whether one is open, never its key.
//   serve [--dir <directory>]... [--option <option>]
//     What open's unit, agent-team-look, runs: the server alone, in the foreground.
//
// The directory is .scratch/task/proto unless --dir names another. page.html is markup alone: no
// script, no handler and no address, and what a click does is data-set="tab=two",
// data-toggle="drawer", data-when="tab=two" and data-class="tab=two:is-active".
//
// Exits 0 when done, 1 with each problem named on stderr (shoot still writes a picture that has
// one, to look at, but no "taken" one over 700 KB), and 2 for a malformed command line.
//
// Test seams of open: LOOK_RUNTIME_DIR, the directory of state.json, which holds the key;
// LOOK_PORT (7979; 0 a free one); LOOK_POLL_MS, the minute of which 240 are the four hours; and
// LOOK_START_MS, how long open waits for the server.
import { parseArgs } from "node:util";
import { readFileSync } from "node:fs";

import { Problem } from "./look/common.mjs";
import { page } from "./look/build.mjs";
import { compare } from "./look/compare.mjs";
import { close, open, serve, status } from "./look/open.mjs";
import { drop, pick, takeOver } from "./look/pick.mjs";
import { shoot } from "./look/shoot.mjs";

class Usage extends Error {}

const ROUND = {
  dir: { type: "string", multiple: true, default: [".scratch/task/proto"] },
  option: { type: "string" },
};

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
  open: { options: ROUND, run: ({ dir, option }) => open({ directories: dir, option }) },
  close: { run: () => close() },
  status: { run: () => status() },
  serve: { options: ROUND, run: ({ dir, option }) => serve({ directories: dir, option }) },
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
