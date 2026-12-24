// The explainer kind: what media new, media check and media export ask of an explainer.
//
//   plural          the media home's directory of explainers
//   briefTemplate   brief.md as media new writes it, a placeholder under each question
//   selfCheck       see selfcheck.mjs
//   exportPiece     { file, data }: export/<slug>.html, the bytes of draft/explainer.html
import { readFileSync } from "node:fs";
import { join } from "node:path";

export { selfCheck } from "./selfcheck.mjs";

export const plural = "explainers";

export const briefTemplate = `# The explainer's brief

## Topic

(not written yet)

## Sources to take the facts from

(not written yet)

## Audience and depth

(not written yet)

## Length

(not written yet)

## Tone

(not written yet)

## The demos wanted

(not written yet)
`;

export async function exportPiece(piece) {
  return { file: `export/${piece.slug}.html`, data: readFileSync(join(piece.dir, "draft", "explainer.html")) };
}
