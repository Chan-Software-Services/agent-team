// A piece: one quiz, explainer or video in the media home, addressed as <kind>/<slug>, and its
// piece.json.
//
//   loadKinds()            every kind, found by listing lib/kinds/*/kind.mjs: name -> its module
//                          (its `plural`, the directory its pieces live under, among the rest)
//   parsePiece(home, arg)  the piece "<kind>/<slug>" names; a bad name is a usage error
//   allPieces(home)        every piece in the home, by kind and slug
//   readPiece(piece)       its piece.json, or a refusal when it has none
//   writePiece(piece, data) piece.json, through a temporary file and a rename
//   paths                  the files of a piece, by name
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { readJson, writeAtomic } from "./files.mjs";
import { MediaError, toolkitDir } from "./home.mjs";

const kindsDir = join(toolkitDir, "lib", "kinds");
const slugPattern = /^[a-z0-9][a-z0-9-]{0,63}$/;

let kinds;
export async function loadKinds() {
  if (kinds) return kinds;
  kinds = new Map();
  for (const name of readdirSync(kindsDir).sort()) {
    const file = join(kindsDir, name, "kind.mjs");
    if (existsSync(file)) kinds.set(name, await import(pathToFileURL(file).href));
  }
  return kinds;
}

export async function parsePiece(home, arg) {
  const all = await loadKinds();
  const [kind, slug, ...rest] = String(arg ?? "").split("/");
  if (!all.has(kind)) {
    throw new MediaError(`media: no kind ${kind || "(none)"} in ${arg ?? "(no piece named)"}; a piece is <kind>/<slug>, its kind one of ${[...all.keys()].join(", ")}`, 2);
  }
  if (rest.length > 0 || !slugPattern.test(slug ?? "")) {
    throw new MediaError(`media: ${arg} is not a piece's name; its slug is a lowercase letter or digit, then up to 63 more of them or "-"`, 2);
  }
  return pieceAt(home, all.get(kind), kind, slug);
}

function pieceAt(home, module, kind, slug) {
  const dir = join(home, module.plural, slug);
  return { kind, slug, name: `${kind}/${slug}`, home, dir, module };
}

export async function allPieces(home) {
  const pieces = [];
  for (const [kind, module] of await loadKinds()) {
    const dir = join(home, module.plural);
    if (!existsSync(dir)) continue;
    for (const slug of readdirSync(dir).sort()) {
      if (slugPattern.test(slug) && existsSync(join(dir, slug, "piece.json"))) pieces.push(pieceAt(home, module, kind, slug));
    }
  }
  return pieces;
}

export const paths = {
  json: (piece) => join(piece.dir, "piece.json"),
  brief: (piece) => join(piece.dir, "brief.md"),
  outline: (piece) => join(piece.dir, "outline.md"),
  draft: (piece) => join(piece.dir, "draft"),
  round: (piece, n) => join(piece.dir, "rounds", String(n)),
  work: (piece) => join(piece.dir, "work"),
  lock: (piece) => join(piece.dir, "piece.lock"),
};

export function readPiece(piece) {
  const data = readJson(paths.json(piece));
  if (!data) throw new MediaError(`media: no piece ${piece.name} in ${piece.home}; media new ${piece.kind} ${piece.slug} makes it`);
  return data;
}

export const writePiece = (piece, data) => writeAtomic(paths.json(piece), `${JSON.stringify(data, null, 2)}\n`);

export const readText = (path) => (existsSync(path) ? readFileSync(path, "utf8") : "");
