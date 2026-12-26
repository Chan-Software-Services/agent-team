// The file writes every media command makes, and the draft's hash.
//
//   writeAtomic(path, data)   writes `data` beside `path` under a temporary name and renames it
//                             into place, so a reader or a killed command sees the old file or the
//                             new one, never part of one
//   readJson(path)            the parsed file, or undefined when there is none
//   draftHash(dir)            SHA-256 over the files under `dir`, sorted by relative path, each
//                             path and its bytes; any change to the draft changes it
//   placeholder               the line a template holds where the session has not written yet
import { createHash, randomBytes } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { basename, dirname, join, relative, sep } from "node:path";

export const placeholder = "(not written yet)";

export function writeAtomic(path, data) {
  mkdirSync(dirname(path), { recursive: true });
  const temporary = join(dirname(path), `.${basename(path)}.${process.pid}.${randomBytes(4).toString("hex")}.tmp`);
  try {
    writeFileSync(temporary, data);
    renameSync(temporary, path);
  } catch (error) {
    rmSync(temporary, { force: true });
    throw error;
  }
}

export function readJson(path) {
  if (!existsSync(path)) return undefined;
  return JSON.parse(readFileSync(path, "utf8"));
}

function filesUnder(dir) {
  const files = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) files.push(...filesUnder(path));
    else if (entry.isFile()) files.push(path);
  }
  return files;
}

// The draft's files by relative path, with "/" between parts on every system.
export function draftFiles(dir) {
  if (!existsSync(dir)) return [];
  return filesUnder(dir).map((path) => relative(dir, path).split(sep).join("/")).sort();
}

export function draftHash(dir) {
  const hash = createHash("sha256");
  for (const file of draftFiles(dir)) {
    const bytes = readFileSync(join(dir, file));
    hash.update(`${file}\0${bytes.length}\0`);
    hash.update(bytes);
  }
  return hash.digest("hex");
}

export const sha256 = (data) => createHash("sha256").update(data).digest("hex");

// A file the session writes counts as written once it exists, holds more than blanks and holds no
// placeholder line.
export function written(path) {
  if (!existsSync(path)) return false;
  const lines = readFileSync(path, "utf8").split("\n").map((line) => line.trim());
  return lines.some((line) => line !== "" && !line.startsWith("#")) && !lines.includes(placeholder);
}
