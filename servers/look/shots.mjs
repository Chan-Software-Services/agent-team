// shots.json, the list of a directory's pictures, checked whole before any of them is taken.
import { join, resolve } from "node:path";

import { isObject, readIf, readJson, refuse } from "./common.mjs";

const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
// Chromium draws nothing past 16,384 pixels a side, and a picture's strip needs some of them.
export const TALLEST = 16_000;

export const nameOf = ({ option, view }) => `${option}-${view}`;
export const titleOf = ({ option, view }) => `${option} ${view}`;
export const pictureOf = (entry) => join("shots", `${nameOf(entry)}.png`);
// A picture of the real app cannot be drawn again, so its text copy goes where images do not.
export const textOf = (entry) => `${nameOf(entry)}.png.b64`;
export const isDrawn = ({ taken }) => taken === undefined;

const whole = (least, most) => (value) =>
  Number.isInteger(value) && value >= least && value <= most;
const text = (value) => typeof value === "string";
const KEYS = {
  round: [whole(1, 999), "a whole number from 1"],
  option: [(value) => text(value) && /^([1-9]\d*)?[A-Z]([1-9]\d*)?$/.test(value),
    "a capital letter with an optional number after it and before it, such as B2 or 1B"],
  view: [(value) => text(value) && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(value),
    "a small word, such as phone"],
  width: [whole(1, TALLEST), "a number of pixels"],
  height: [whole(1, TALLEST), "a number of pixels"],
  scale: [(value) => typeof value === "number" && value > 0 && value <= 4, "a number up to 4"],
  full: [(value) => typeof value === "boolean", "true or false"],
  query: [text, "text"],
  caption: [(value) => text(value) && value.length <= 300, "text of at most 300 characters"],
  taken: [(value) => text(value) && value !== "", "the path of a PNG"],
};
const OF_A_PAGE = ["width", "height"];
const ONLY_A_PAGE = [...OF_A_PAGE, "query", "full"];
const DEFAULTS = { scale: 2, full: false, query: "", caption: "" };

// The wanted entries of <dir>/shots.json, each with its defaults and with `written`, the entry as
// the file has it. One with `taken` gets `picture`, its PNG's bytes, and `kept` when they are the
// text copy's, whose strip is on it already.
export function readShots(dir, isWanted = () => true) {
  const path = join(dir, "shots.json");
  const entries = readJson(path, "list of pictures");
  if (!Array.isArray(entries) || !entries.length) refuse(`${path} is no list of pictures`);
  const problems = entries.flatMap((entry, at) =>
    wrong(entry).map((words) => `picture ${at + 1} of ${path}: ${words}`));
  if (problems.length) refuse(...problems);

  const seen = new Set();
  const rounds = new Map();
  for (const entry of entries) {
    const { option, round } = entry;
    if (seen.has(nameOf(entry))) problems.push(`${titleOf(entry)} is in ${path} twice`);
    seen.add(nameOf(entry));
    if ((rounds.get(option) ?? round) !== round) {
      problems.push(`${option} is in round ${rounds.get(option)} and in round ${round}: `
        + "a name is used once, so give the later one the next unused number");
    }
    rounds.set(option, round);
  }
  if (problems.length) refuse(...problems);
  return entries.filter(isWanted).map((entry) => ({
    ...DEFAULTS, ...entry, written: entry, ...(!isDrawn(entry) && pictureBytes(dir, entry)),
  }));
}

function wrong(entry) {
  if (!isObject(entry)) return ["it is no entry"];
  const isTaken = !isDrawn(entry);
  const needed = ["round", "option", "view", ...(isTaken ? [] : OF_A_PAGE)];
  const problems = needed.filter((key) => entry[key] === undefined).map((key) => `no ${key}`);
  for (const [key, value] of Object.entries(entry)) {
    if (!Object.hasOwn(KEYS, key)) problems.push(`${key} is nothing an entry has`);
    else if (isTaken && ONLY_A_PAGE.includes(key)) problems.push(`${key} is of no taken picture`);
    else if (!KEYS[key][0](value)) {
      problems.push(`its ${key} is not ${KEYS[key][1]}: ${JSON.stringify(value)}`);
    }
  }
  const { width, height, scale } = { ...DEFAULTS, ...entry };
  if (!problems.length && !isTaken && Math.max(width, height) * scale > TALLEST) {
    problems.push(`it is over ${TALLEST} pixels a side at scale ${scale}`);
  }
  return problems;
}

function pictureBytes(dir, entry) {
  const isText = entry.taken === textOf(entry);
  const source = resolve(dir, entry.taken);
  const taken = isText ? undefined : readIf(source);
  const copy = taken ? undefined : readIf(join(dir, textOf(entry)));
  if (!taken && !copy) refuse(`no picture ${source}, which ${nameOf(entry)} takes`);
  const picture = taken ?? fromText(copy);
  if (!isPng(picture)) refuse(`${taken ? source : join(dir, textOf(entry))} is no PNG`);
  return { picture, kept: !taken };
}

export const fromText = (text) => Buffer.from(text.toString("latin1"), "base64");
export const isPng = (data) => data.length > 32 && data.subarray(0, 8).equals(PNG);
export const sizeOf = (png) => ({ width: png.readUInt32BE(16), height: png.readUInt32BE(20) });
