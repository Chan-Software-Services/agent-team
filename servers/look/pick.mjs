// `look pick`: the options Daniel picked, kept where a later round changes nothing. Each part of
// the pick is one directory's page, list and pictures, and pick.json holds the hashes of what the
// pictures are made from.
import {
  cpSync, existsSync, lstatSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync,
  statSync, writeFileSync,
} from "node:fs";
import { basename, isAbsolute, join, relative, resolve } from "node:path";

import {
  LARGEST, asJson, isObject, kb, read, readIf, readJson, refuse, say, sha256, writeWhole,
} from "./common.mjs";
import { take } from "./shoot.mjs";
import { fromText, isDrawn, isPng, pictureOf, readShots, textOf, titleOf } from "./shots.mjs";

export const PICK = ".scratch/task/pick";
const LIST = join(PICK, "pick.json");
const UNFINISHED = ".unfinished-";
const NAME = /^[A-Za-z0-9][A-Za-z0-9_-]*$/;
const NOTE = /^[A-Za-z0-9][A-Za-z0-9_-]*\.md$/;

export async function pick({ dir, options }) {
  if (!relative(resolve(PICK), resolve(dir)).startsWith("..")) refuse(`${dir} is in the pick already`);
  const part = basename(resolve(dir));
  if (!NAME.test(part)) refuse(`${dir}: a part's name is letters, digits, - and _, not ${part}`);
  const entries = chosen(dir, options);
  const problems = entries.flatMap((entry) => {
    const picture = isDrawn(entry) ? readIf(join(dir, pictureOf(entry))) : readText(dir, entry);
    return picture && isPng(picture) ? [] : [`no picture of ${titleOf(entry)}: run look shoot`];
  });
  if (problems.length) refuse(...problems);
  const page = readIf(join(dir, "page.json"));
  if (!page && entries.some(isDrawn)) refuse(`no page ${join(dir, "page.json")}: run look page`);
  for (const entry of entries.filter(isDrawn)) {
    if (statSync(join(dir, pictureOf(entry))).mtimeMs < statSync(join(dir, "page.json")).mtimeMs) {
      say(`${titleOf(entry)} was taken before page.json was last built: `
        + "run look shoot and look at it again");
    }
  }

  await keep([{ name: part, dir, entries, page }], (staged) => {
    for (const entry of entries.filter(isDrawn)) {
      cpSync(join(dir, pictureOf(entry)), join(staged, pictureOf(entry)));
    }
  });
}

// Another task's pick, whole or the options named, from an archive that holds no images.
export async function takeOver({ from, as, options }) {
  if (!NAME.test(as)) refuse(`--as is letters, digits, - and _, not ${as}`);
  if (["pick", "compare"].includes(as)) refuse(`--as ${as}: ${as}.md is a file of the pick's own`);
  const theirs = readPick(from) ?? refuse(`no pick in ${from}`);
  const held = theirs.flatMap(([, part]) => part.options);
  const unknown = options.filter((option) => !held.includes(option));
  if (unknown.length) refuse(...unknown.map((option) => `no option ${option} in ${from}`));

  const notes = new Map();
  const parts = theirs.flatMap(([name, part]) => {
    const wanted = part.options.filter((option) => !options.length || options.includes(option));
    if (!wanted.length) return [];
    const dir = join(from, name);
    const isOurs = matching(dir, part.files);
    isOurs("shots.json");
    const entries = chosen(dir, wanted, ({ written }) => isOurs(textOf(written)));
    const page = isOurs("page.json", !entries.some(isDrawn));
    const files = new Map([["pick.md", `${as}.md`],
      ...(part.notes ?? []).map((note) => [note, `${as}-${note}`])]);
    for (const [theirNote, note] of files) {
      const words = readNote(join(from, theirNote));
      if (words) notes.set(note, words);
      else files.delete(theirNote);
    }
    return [{ name: `${as}-${name}`, dir, entries, page, notes: [...files.values()] }];
  });
  if (!notes.has(`${as}.md`)) say(`${from} has no pick.md: write Daniel's words in ${as}.md`);

  await keep(parts, async (staged) => {
    for (const problem of await take(staged, readShots(staged), { isQuiet: true })) say(problem);
  }, notes);
}

export function drop(name) {
  const parts = new Map(readPick() ?? refuse(`no pick in ${PICK}`));
  const gone = parts.get(name)
    ?? refuse(`no part ${name} in the pick: ${[...parts.keys()].join(", ") || "it has none"}`);
  parts.delete(name);
  write(parts);
  rmSync(join(PICK, name), { recursive: true, force: true });
  const left = new Set([...parts.values()].flatMap(({ notes = [] }) => notes));
  for (const note of gone.notes ?? []) if (!left.has(note)) rmSync(join(PICK, note), { force: true });
  say(`dropped ${name}: ${gone.options.join(", ")}`);
  sayLine();
}

// The parts of the pick as { name, part, page, entries }, each file read once and still the one
// pick.json names.
export function verifiedPick() {
  const parts = readPick() ?? refuse(`no pick in ${PICK}: run look pick`);
  return parts.map(([name, part]) => {
    const isOurs = matching(join(PICK, name), part.files);
    for (const file of ["shots.json", ...Object.keys(part.files)]) isOurs(file);
    const entries = readShots(join(PICK, name));
    for (const entry of entries.filter((entry) => !isDrawn(entry))) isOurs(textOf(entry));
    return { name, part, entries, page: isOurs("page.json", !entries.some(isDrawn)) };
  });
}

function readText(dir, entry) {
  const text = readIf(join(dir, textOf(entry)));
  return text && fromText(text);
}

// A note of another pick, or nothing. A link there could name any file of this machine.
function readNote(path) {
  const found = lstatSync(path, { throwIfNoEntry: false });
  if (!found) return undefined;
  return found.isFile() ? readFileSync(path) : refuse(`${path} is no ordinary file`);
}

function readPick(from = PICK) {
  const path = join(from, "pick.json");
  if (!existsSync(path)) return null;
  const { parts } = readJson(path, "pick");
  const isPart = (part) => isObject(part) && Array.isArray(part.options) && isObject(part.files)
    && (part.notes === undefined || (Array.isArray(part.notes)
      && part.notes.every((note) => typeof note === "string" && NOTE.test(note))));
  if (!isObject(parts) || !Object.entries(parts).every(([name, part]) =>
    NAME.test(name) && isPart(part))) refuse(`${path} is no pick`);
  return Object.entries(parts);
}

// Reads a file of a part, refused when it is not the one the part's hashes name.
const matching = (dir, files) => (file, isSpare = false) => {
  const path = join(dir, file);
  const data = readIf(path);
  if (!data) return isSpare ? undefined : refuse(`${path} is missing`);
  return Object.hasOwn(files, file) && sha256(data) === files[file]
    ? data : refuse(`${path} is not the one pick.json names`);
};

// The directory's entries of the options named, or all of them, each option with one at least.
function chosen(dir, options, check = () => {}) {
  const wanted = new Set(options);
  const entries = readShots(dir, ({ option }) => !wanted.size || wanted.has(option));
  const held = new Set(entries.map(({ option }) => option));
  const unknown = [...wanted].filter((option) => !held.has(option));
  if (unknown.length) {
    refuse(...unknown.map((option) => `no option ${option} in ${join(dir, "shots.json")}`));
  }
  entries.filter((entry) => !isDrawn(entry)).forEach(check);
  return entries;
}

// Puts the parts in the pick: each is made whole beside the others, then takes its place, and
// pick.json, which names them, is written last.
async function keep(picked, addPictures, notes = new Map()) {
  const parts = new Map(readPick() ?? []);
  const problems = [];
  const made = picked.map(({ name, dir, entries, page, notes: ofPart }) => {
    const options = [...new Set(entries.map(({ option }) => option))];
    const from = whereFrom(dir);
    const old = parts.get(name);
    if (old && old.dir !== from) {
      problems.push(`the part ${name} was picked from ${old.dir}, not ${from}: `
        + `give the directory another name, or run look pick --drop ${name} first`);
    }
    for (const [other, part] of parts) {
      if (other === name) continue;
      for (const option of options.filter((option) => part.options.includes(option))) {
        problems.push(`option ${option} is in the part ${other} already: `
          + "draw it again under the next unused name");
      }
    }
    const files = new Map([
      ...(page ? [["page.json", page]] : []),
      ["shots.json", asJson(entries.map(({ written }) =>
        (isDrawn(written) ? written : { ...written, taken: textOf(written) })))],
      ...entries.filter((entry) => !isDrawn(entry)).map((entry) =>
        [textOf(entry), read(join(dir, textOf(entry)), "picture's text")]),
    ]);
    for (const [file, data] of files) {
      if (data.length > LARGEST) {
        problems.push(`${join(dir, file)} is ${kb(data.length)}, over the ${kb(LARGEST)} an `
          + `archive keeps${file === "page.json" ? ": give its images at a smaller size" : ""}`);
      }
    }
    return { name, from, options, page, files, old, notes: ofPart };
  });
  if (problems.length) refuse(...problems);

  mkdirSync(PICK, { recursive: true });
  tidy();
  try {
    for (const part of made) {
      part.staged = join(PICK, `${UNFINISHED}${part.name}`);
      mkdirSync(join(part.staged, "shots"), { recursive: true });
      for (const [file, data] of part.files) {
        writeFileSync(join(part.staged, file), data);
        if (file.endsWith(".b64")) {
          writeFileSync(join(part.staged, "shots", basename(file, ".b64")), fromText(data));
        }
      }
      await addPictures(part.staged);
    }
    for (const { name, from, options, page, files, old, notes: ofPart, staged } of made) {
      const left = (old?.options ?? []).filter((option) => !options.includes(option));
      if (left.length) say(`${left.join(", ")} ${left.length > 1 ? "are" : "is"} no longer picked`);
      rmSync(join(PICK, name), { recursive: true, force: true });
      renameSync(staged, join(PICK, name));
      parts.set(name, {
        dir: from, options, commit: page ? commitOf(page) : null,
        files: Object.fromEntries([...files].map(([file, data]) => [file, sha256(data)])),
        ...(ofPart?.length && { notes: ofPart }),
      });
      say(`kept ${options.join(", ")} in ${join(PICK, name)}`);
    }
    for (const [note, words] of notes) writeWhole(join(PICK, note), words);
    write(parts);
  } finally {
    tidy();
  }
  sayLine();
}

function commitOf(page) {
  try {
    return JSON.parse(page.toString("utf8")).commit ?? null;
  } catch (error) {
    return refuse(`page.json is not JSON: ${error.message}`);
  }
}

// What a killed run left.
function tidy() {
  for (const name of readdirSync(PICK).filter((entry) => entry.startsWith(UNFINISHED))) {
    rmSync(join(PICK, name), { recursive: true, force: true });
  }
}

function write(parts) {
  const text = asJson({ parts: Object.fromEntries(parts) });
  if (readIf(LIST)?.toString("utf8") === text) return;
  // A comparison is of the pick it was made with.
  clearComparison();
  writeWhole(LIST, text);
}

export function clearComparison() {
  const files = readdirSync(PICK).filter((name) => /^(compare\.(json|md)|pair-.*\.png)$/.test(name));
  // The list goes first: with a pair of it gone it says what is not there.
  for (const name of files.sort()) rmSync(join(PICK, name), { force: true });
}

const sayLine = () => say(`Pick: ${sha256(read(LIST, "pick"))}`);

// A directory of this task reads the same in any checkout of it.
function whereFrom(dir) {
  const path = relative(process.cwd(), resolve(dir));
  return path.startsWith("..") || isAbsolute(path) ? resolve(dir) : path;
}
