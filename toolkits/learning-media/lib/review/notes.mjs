// Daniel's notes on a round: their shape, the checks a new or edited note meets, the files the
// review server keeps them in, and the one-line form media notes and notes.md give each.
//
//   readNotes(piece, n)          round n's notes, from rounds/<n>/notes.json ({"notes": [...]})
//   writeNotes(piece, n, notes)  notes.json and notes.md, each through a temporary file and a
//                                rename; only the review server calls it
//   noteBody(body)               { anchor, text } of a request's parsed body, or { problem }
//   noteLine(note)               "- n1-3 [0:07] Theorem: <text>", "- n1-2 at <selector>
//                                ("<text>"): <text>", "- n1-1 on "<quote>": <text>" or
//                                "- n1-4: <text>", whitespace runs as one space
//
// A note is {id: "n<round>-<seq>", at, round, anchor, text, sent, batch}: its anchor null (the
// whole piece), {kind: "element", selector, text, question_id?}, {kind: "text", quote} or
// {kind: "time", seconds, stamp, scene}; sent false and batch null until "Send notes" sends it with
// every other unsent note as batch 1, 2, and so on.
import { join } from "node:path";
import { readJson, writeAtomic } from "../files.mjs";
import { paths } from "../piece.mjs";

export const textLimit = 4000;

export const readNotes = (piece, n) => readJson(join(paths.round(piece, n), "notes.json"))?.notes ?? [];

const flat = (text) => text.replace(/\s+/g, " ").trim();

export function noteLine(note) {
  const anchor = note.anchor;
  const text = flat(note.text);
  if (!anchor) return `- ${note.id}: ${text}`;
  if (anchor.kind === "time") return `- ${note.id} [${flat(anchor.stamp)}]${flat(anchor.scene) ? ` ${flat(anchor.scene)}` : ""}: ${text}`;
  if (anchor.kind === "text") return `- ${note.id} on "${flat(anchor.quote)}": ${text}`;
  const shown = flat(anchor.text);
  return `- ${note.id} at ${flat(anchor.selector)}${shown ? ` ("${shown}")` : ""}: ${text}`;
}

function notesMd(piece, n, notes) {
  const lines = [`# Notes on ${piece.name}, round ${n}`, ""];
  if (notes.length === 0) lines.push("No note yet.", "");
  const batches = [...new Set(notes.filter((note) => note.sent).map((note) => note.batch))].sort((a, b) => a - b);
  for (const batch of batches) {
    lines.push(`## Batch ${batch}`, "", ...notes.filter((note) => note.sent && note.batch === batch).map(noteLine), "");
  }
  const unsent = notes.filter((note) => !note.sent);
  if (unsent.length > 0) lines.push("## Not sent yet", "", ...unsent.map(noteLine), "");
  return `${lines.join("\n").replace(/\n+$/, "")}\n`;
}

export function writeNotes(piece, n, notes) {
  const dir = paths.round(piece, n);
  writeAtomic(join(dir, "notes.json"), `${JSON.stringify({ notes }, null, 2)}\n`);
  writeAtomic(join(dir, "notes.md"), notesMd(piece, n, notes));
}

const isObject = (value) => typeof value === "object" && value !== null && !Array.isArray(value);
const keysAre = (value, required, optional = []) =>
  required.every((key) => key in value) && Object.keys(value).every((key) => required.includes(key) || optional.includes(key));
const text = (value, max, { empty = false } = {}) => typeof value === "string" && value.length <= max && (empty || value.trim() !== "");

function anchorProblem(anchor) {
  if (anchor === null) return null;
  if (!isObject(anchor)) return "anchor must be null or an object";
  if (anchor.kind === "element") {
    if (!keysAre(anchor, ["kind", "selector", "text"], ["question_id"])) return "an element anchor holds selector, text and an optional question_id, and nothing else";
    if (!text(anchor.selector, 1000)) return "an element anchor's selector must be text of 1 to 1,000 characters";
    if (!text(anchor.text, 200, { empty: true })) return "an element anchor's text must be text of at most 200 characters";
    if ("question_id" in anchor && !text(anchor.question_id, 200)) return "an element anchor's question_id must be text of 1 to 200 characters";
    return null;
  }
  if (anchor.kind === "text") {
    if (!keysAre(anchor, ["kind", "quote"])) return "a text anchor holds a quote and nothing else";
    if (!text(anchor.quote, textLimit)) return `a text anchor's quote must be text of 1 to ${textLimit} characters`;
    return null;
  }
  if (anchor.kind === "time") {
    if (!keysAre(anchor, ["kind", "seconds", "stamp", "scene"])) return "a time anchor holds seconds, stamp and scene, and nothing else";
    if (typeof anchor.seconds !== "number" || !Number.isFinite(anchor.seconds) || anchor.seconds < 0) return "a time anchor's seconds must be a number of 0 or more";
    if (!text(anchor.stamp, 20)) return "a time anchor's stamp must be text of 1 to 20 characters";
    if (!text(anchor.scene, 200, { empty: true })) return "a time anchor's scene must be text of at most 200 characters";
    return null;
  }
  return "an anchor's kind must be element, text or time";
}

export function noteBody(body) {
  if (!isObject(body) || !keysAre(body, ["anchor", "text"])) return { problem: "a note is {\"anchor\": ..., \"text\": ...} and nothing else" };
  if (!text(body.text, textLimit)) return { problem: `a note's text must be text of 1 to ${textLimit} characters` };
  const problem = anchorProblem(body.anchor);
  return problem ? { problem } : { anchor: body.anchor, text: body.text };
}
