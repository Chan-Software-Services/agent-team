// The rounds of a piece: the outline's approval, the round a check belongs to, the notes Daniel
// sent, the agent's look, and the next step `media status` names.
//
//   outlineState(piece, data)   "missing", "unapproved", "changed" or "approved"
//   sentNotes(piece, n)         round n's sent notes, from rounds/<n>/notes.json ({"notes": [...]},
//                               each note sent when its `sent` is true)
//   unanswered(piece, n)        the ids of round n's sent notes rounds/<n>/revision.md does not
//                               answer with a line "- <id>:"
//   lookOf(text), lookWritten(text)
//                               check.md's "## The agent's look" section, and whether the session
//                               has written it (some text, and no placeholder line)
//   nextStep(piece, data)       the status line's step for the piece
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { draftFiles, draftHash, placeholder, readJson, sha256, written } from "./files.mjs";
import { paths, readText } from "./piece.mjs";

export const lookHeading = "## The agent's look";

export function outlineState(piece, data) {
  const outline = paths.outline(piece);
  if (!written(outline)) return "missing";
  if (!data.outline_approval) return "unapproved";
  return sha256(readFileSync(outline)) === data.outline_approval.sha256 ? "approved" : "changed";
}

export function sentNotes(piece, n) {
  const notes = readJson(join(paths.round(piece, n), "notes.json"))?.notes ?? [];
  return notes.filter((note) => note?.sent === true);
}

export function unanswered(piece, n) {
  const revision = readText(join(paths.round(piece, n), "revision.md"));
  const answered = new Set(revision.split("\n").map((line) => line.match(/^- ([^\s:]+):/)?.[1]).filter(Boolean));
  return sentNotes(piece, n).map((note) => note.id).filter((id) => !answered.has(id));
}

export function lookOf(text) {
  const after = text.split(`\n${lookHeading}\n`)[1];
  if (after === undefined) return "";
  const end = after.search(/^## /m);
  return end < 0 ? after : after.slice(0, end);
}

export function lookWritten(text) {
  const lines = lookOf(text).split("\n").map((line) => line.trim());
  return lines.some((line) => line !== "") && !lines.includes(placeholder);
}

export const checkOf = (piece, n) => readJson(join(paths.round(piece, n), "check.json"));

// The review server's record (ticket 03 writes it): {pid, port, token, round}, kept after the
// server ends, so a record whose pid no longer runs is a review that ended.
function reviewState(piece, n) {
  const review = readJson(join(paths.work(piece), "review.json"));
  if (!review || review.round !== n) return "none";
  try {
    process.kill(review.pid, 0);
    return "running";
  } catch (error) {
    return error.code === "EPERM" ? "running" : "ended";
  }
}

export function nextStep(piece, data) {
  if (!written(paths.brief(piece))) return "next: write the brief";
  const outline = outlineState(piece, data);
  if (outline === "missing") return "next: write the outline";
  if (outline === "unapproved") return "next: Daniel approves the outline (media approve)";
  if (outline === "changed") return "next: approve again, the outline changed since its approval";
  if (draftFiles(paths.draft(piece)).length === 0) return "next: write the draft";
  const n = data.round;
  const hash = draftHash(paths.draft(piece));
  if (data.exported && data.exported.round === n && data.exported.sha256 === hash) {
    return `exported ${data.exported.at.slice(0, 10)} (round ${n})`;
  }
  if (sentNotes(piece, n).length > 0) return `next: revise, answer each note in rounds/${n}/revision.md, then media check`;
  const check = checkOf(piece, n);
  if (!check || check.draft_sha256 !== hash) return "next: media check";
  if (!check.passed) return "next: fix the draft, its check failed";
  if (!lookWritten(readText(join(paths.round(piece, n), "check.md")))) return `next: write your look into rounds/${n}/check.md`;
  const review = reviewState(piece, n);
  if (review === "running") return "next: Daniel's markup (media notes --wait)";
  if (review === "ended") return "next: media export, on Daniel's word";
  return "next: media review";
}

