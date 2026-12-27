// What the modules of servers/look.mjs share: a problem to print, whole-file writes, hashes and
// the pinned packages.
import { createHash, randomBytes } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

// The archive of a task leaves out a file over 1 MiB, so a page and a picture's text end below it.
export const LARGEST = 1_000_000;

// A problem the command names on stderr, with exit 1: its lines are the whole message.
export class Problem extends Error {}

export const refuse = (...lines) => {
  throw new Problem(lines.join("\n"));
};

export const say = (line) => process.stdout.write(`${line}\n`);

export const kb = (bytes) => `${Math.ceil(bytes / 1000).toLocaleString("en")} KB`;

export const sha256 = (data) => createHash("sha256").update(data).digest("hex");

// A pinned package of servers/, or the command that installs it.
export async function pinned(name) {
  try {
    return await import(name);
  } catch (error) {
    if (error.code !== "ERR_MODULE_NOT_FOUND") throw error;
    return refuse(`${name} is not installed: run servers/install`);
  }
}

// The file whole or as it was, never a part of it. The unfinished one is in the directory
// `beside` names, the file's own by default; with another, a run killed here leaves nothing in the
// file's own.
export function writeWhole(path, data, beside = dirname(path)) {
  mkdirSync(dirname(path), { recursive: true });
  const unfinished = join(beside, `.unfinished-${randomBytes(6).toString("hex")}`);
  try {
    writeFileSync(unfinished, data);
    renameSync(unfinished, path);
  } catch (error) {
    rmSync(unfinished, { force: true });
    throw error;
  }
}

export const asJson = (value) => `${JSON.stringify(value, null, 2)}\n`;

// The file's bytes, or nothing when there is no such file.
export function readIf(path) {
  try {
    return readFileSync(path);
  } catch (error) {
    if (error.code === "ENOENT" || error.code === "ENOTDIR") return undefined;
    if (error.code === "EISDIR") return refuse(`${path} is a directory`);
    throw error;
  }
}

export const read = (path, what) => readIf(path) ?? refuse(`no ${what}: ${path}`);

export function readJson(path, what) {
  const text = read(path, what).toString("utf8");
  try {
    return JSON.parse(text);
  } catch (error) {
    return refuse(`${path} is not JSON: ${error.message}`);
  }
}

export const isObject = (value) =>
  value !== null && typeof value === "object" && !Array.isArray(value);
