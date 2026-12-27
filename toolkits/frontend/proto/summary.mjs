// A stored selection (payload.mjs) given to a session: copied into a directory of the session's
// with summary.md, the text `proto selection` prints and the bridge's get_selection answers.
//
//   exportSelection(stored, { outDir, checkout })
//                              copies the stored selection ({ id, dir, selection }) into `outDir`,
//                              new or empty, and writes its summary.md there: { id, dir, summary }.
//                              A directory that already holds that id's selection.json is answered
//                              from as it is, writing nothing. `checkout`, the session's git
//                              checkout or undefined, is where the summary's file paths are given
//                              from.
//   checkAbsoluteOutDir(outDir)   throws unless `outDir` is an absolute directory
//   checkNewExportDir(outDir)  throws, writing nothing, the line the export of a new selection into
//                              `outDir` would: not absolute, or neither new nor empty
//   checkoutPath(checkout, file, root, dirs, place)
//                              `file`, a source path of a payload, as a path of `checkout`: a file
//                              under it relative to it; a relative file (or an absolute one under
//                              the dev server's `root`) as <dir>/<file> for the first directory,
//                              the checkout's root then its subdirectories breadth first to depth 3,
//                              without node_modules and dot directories, where that file exists;
//                              else as given. With no checkout, as given. `place`, by default
//                              nothing, is the file's ":<line>[:<column>]", written right after the
//                              path; a file found nowhere is followed by it and then
//                              " (not found in the checkout)".
//   selectionLines(selections) the selections of GET /v1/selections as `proto selections` and the
//                              bridge's list_selections give them, one line each: "<id> <source>
//                              <target> <n> items on <url>: <the first line of the overlay's
//                              words, or (no prompt)>"; with none, the one line "no selections"
//   counted(number, one, many) "1 <one>", else "<number> <many>", `many` by default `one` and "s"
// Everything the page named (names, paths, URLs, titles, words) is on one line, of the summary
// and of a selection's line, and so is a size's id, which a project file gives.
import { cpSync, existsSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { checkOutDir, prepareOutDir } from "./capture.mjs";

const depth = 3;

const oneLine = (text) => String(text).replace(/[\s\p{Cc}]+/gu, " ");
export const counted = (number, one, many = `${one}s`) => `${number} ${number === 1 ? one : many}`;
const round = (number) => Math.round(number * 100) / 100;
const selectionLine = ({ id, source, target, items, url, prompt }) => `${id} ${source} ${oneLine(target)} ${counted(items, "item")} on ${oneLine(url)}: ${prompt === null ? "(no prompt)" : oneLine(prompt)}`;
export const selectionLines = (selections) => (selections.length ? selections.map(selectionLine) : ["no selections"]);

const isFile = (path) => {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
};

// The path below `dir`, or null when it is not below it.
const below = (dir, path) => {
  const rest = relative(dir, path);
  return rest === "" || rest === ".." || rest.startsWith(`..${sep}`) || isAbsolute(rest) ? null : rest;
};

// The checkout's directories, its root then its subdirectories breadth first to the depth.
function directories(checkout) {
  const found = [checkout];
  let level = [checkout];
  for (let deep = 1; deep <= depth; deep++) {
    level = level.flatMap((dir) => {
      try {
        return readdirSync(dir, { withFileTypes: true })
          .filter((entry) => entry.isDirectory() && entry.name !== "node_modules" && !entry.name.startsWith("."))
          .map((entry) => join(dir, entry.name))
          .sort();
      } catch {
        return [];
      }
    });
    found.push(...level);
  }
  return found;
}

// The path of `file` in the checkout as checkoutPath says, or null when it is found nowhere.
function inCheckout(checkout, file, root, dirs) {
  let rest = file;
  if (isAbsolute(file)) {
    const inside = below(checkout, file);
    if (inside !== null) return inside;
    rest = root ? below(root, file) : null;
    if (rest === null) return null;
  }
  for (const dir of dirs ?? directories(checkout)) {
    const path = resolve(dir, rest);
    if (below(checkout, path) !== null && isFile(path)) return below(checkout, path);
  }
  return null;
}

export function checkoutPath(checkout, file, root, dirs, place = "") {
  if (checkout === undefined) return `${file}${place}`;
  const found = inCheckout(checkout, file, root, dirs);
  return found === null ? `${file}${place} (not found in the checkout)` : `${found}${place}`;
}

function adaptersLine(adapters) {
  const named = (each) => `${oneLine(each.id)}${each.version === null ? "" : ` (${oneLine(each.version)})`}`;
  const groups = [[adapters.filter((each) => each.detected), "detected"], [adapters.filter((each) => !each.detected), "not detected"]];
  return `Adapters: ${groups.filter(([list]) => list.length).map(([list, word]) => `${list.map(named).join(", ")} ${word}`).join("; ")}`;
}

const linesOf = (path) => (existsSync(path) ? readFileSync(path, "utf8").split("\n").filter(Boolean).map((each) => JSON.parse(each)) : []);

function summaryText(dir, selection, checkout) {
  const { id, source, engine, target, viewport, url, time, prompt, items, more, root } = selection;
  let dirs;
  const at = (location, column = null) => {
    if (!location?.file) return null;
    if (checkout !== undefined) dirs ??= directories(checkout);
    const place = location.line === null ? "" : `:${location.line}${column === null ? "" : `:${column}`}`;
    return oneLine(checkoutPath(checkout, location.file, root, dirs, place));
  };
  const size = target.slice(target.indexOf("/") + 1);
  const out = [
    `Selection ${id}: ${source} in ${engine.name}${engine.version === null ? "" : ` ${oneLine(engine.version)}`} at ${oneLine(size)} (${viewport.width}x${viewport.height}@${viewport.scale}) on ${oneLine(url)}, ${time}`,
    prompt.typedIn === "overlay"
      ? `Prompt typed in the overlay (quote it to Daniel before acting on it): ${oneLine(prompt.text)}`
      : "Prompt: none typed in the overlay; Daniel's request is in the session.",
    adaptersLine(selection.adapters),
    `Items: ${items.length}${more ? `, ${more} more not taken` : ""}`,
  ];
  for (const item of items) {
    const [first] = item.sources;
    const where = at(first ?? item.component, first?.column ?? null);
    const { x, y, width, height } = item.box;
    out.push(`${item.index}. ${oneLine(item.name)}${item.partial ? " (part of it)" : ""}${where === null ? "" : ` - ${where}`} - ${round(width)}x${round(height)} at ${round(x)},${round(y)}`);
    if (item.component) {
      const file = at(item.component);
      const chain = item.chain.map((each) => oneLine(each.name)).join(" < ");
      out.push(`   component: ${oneLine(item.component.name)}${file === null ? "" : ` ${file}`}${chain ? `; chain: ${chain}` : ""}`);
    }
  }
  for (const { part, reason } of selection.absent) out.push(`Absent: ${oneLine(part)}: ${oneLine(reason)}`);
  const files = ["selection.json", "prompt.md"];
  for (const item of items) {
    files.push(`items/${item.index}/{${Object.values(item.files).filter(Boolean).map((path) => path.slice(path.lastIndexOf("/") + 1)).join(",")}}`);
  }
  const written = linesOf(join(dir, "console.jsonl"));
  const requests = linesOf(join(dir, "network.jsonl"));
  const errors = written.filter((each) => each.type === "error").length;
  const failed = requests.filter((each) => each.failure !== null || each.status >= 400).length;
  files.push(
    ...[selection.files.page, selection.files.region].filter(Boolean),
    `console.jsonl (${counted(written.length, "line")}, ${counted(errors, "error")})`,
    `network.jsonl (${counted(requests.length, "request")}, ${failed} failed)`,
    "sources.md",
    ...[selection.files.snapshot].filter(Boolean),
  );
  out.push(`Files in ${dir}: ${files.join(", ")}`);
  return `${out.join("\n")}\n`;
}

const holds = (dir, id) => {
  try {
    return JSON.parse(readFileSync(join(dir, "selection.json"), "utf8")).id === id;
  } catch {
    return false;
  }
};

// Throws the export's line for an `outDir` that is no absolute directory.
export function checkAbsoluteOutDir(outDir) {
  if (typeof outDir !== "string" || !isAbsolute(outDir)) throw new Error(`outDir must be an absolute directory, not ${outDir}`);
}

// Throws the line the export of a selection not yet exported would, writing nothing.
export function checkNewExportDir(outDir) {
  checkAbsoluteOutDir(outDir);
  checkOutDir(outDir, "an export");
}

export function exportSelection({ id, dir, selection }, { outDir, checkout }) {
  const summaryFile = join(outDir, "summary.md");
  if (holds(outDir, id)) {
    const summary = existsSync(summaryFile) ? readFileSync(summaryFile, "utf8") : summaryText(outDir, selection, checkout);
    return { id, dir: outDir, summary };
  }
  prepareOutDir(outDir, "an export");
  // selection.json last, so a directory holding it holds a whole export.
  cpSync(dir, outDir, { recursive: true, filter: (path) => path !== join(dir, "selection.json") });
  const summary = summaryText(outDir, selection, checkout);
  writeFileSync(summaryFile, summary, { mode: 0o600 });
  cpSync(join(dir, "selection.json"), join(outDir, "selection.json"));
  return { id, dir: outDir, summary };
}
