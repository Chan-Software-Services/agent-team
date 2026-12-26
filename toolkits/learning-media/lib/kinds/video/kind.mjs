// The video kind: what media new, media render, media check, media frame and media export ask of
// a Manim video, draft/scenes.py with one Scene class per scene and draft/scenes.json, {"scenes":
// ["<Class>", ...]} in playing order.
//
//   plural          the media home's directory of videos
//   briefTemplate   brief.md as media new writes it, a placeholder under each question
//   selfCheck       see selfcheck.mjs
//   render, frame, clock
//                   see render.mjs
//   exportPiece     { file, data }: export/<slug>.mp4, the bytes of a render at final quality,
//                   made now
import { readFileSync } from "node:fs";
import { render } from "./render.mjs";

export { selfCheck } from "./selfcheck.mjs";
export { clock, frame, render } from "./render.mjs";

export const plural = "videos";

export const briefTemplate = `# The video's brief

## Audience

(not written yet)

## The one idea

(not written yet)

## Length

(not written yet)

## Formulas

(not written yet)

## The look

(not written yet)
`;

export async function exportPiece(piece) {
  const { file } = await render(piece, { quality: "final" });
  return { file: `export/${piece.slug}.mp4`, data: readFileSync(file) };
}
