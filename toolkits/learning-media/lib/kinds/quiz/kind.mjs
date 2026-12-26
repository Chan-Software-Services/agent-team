// The quiz kind: what media new, media check and media export ask of a quiz.
//
//   plural          the media home's directory of quizzes
//   briefTemplate   brief.md as media new writes it, a placeholder under each question
//   selfCheck       see selfcheck.mjs
//   exportPiece     { file, data }: export/<slug>.html, the built page of the current draft
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { buildPage } from "./build.mjs";
import { validateQuiz } from "./types.mjs";

export { selfCheck } from "./selfcheck.mjs";

export const plural = "quizzes";

export const briefTemplate = `# The quiz's brief

## Topic

(not written yet)

## What the quiz is for

(not written yet)

## Sources to take the facts from

(not written yet)

## How many questions

(not written yet)

## The question types wanted, or "any"

(not written yet)
`;

export async function exportPiece(piece) {
  const { quiz, problems } = validateQuiz(readFileSync(join(piece.dir, "draft", "quiz.json"), "utf8"));
  if (problems.length > 0) throw new Error(`the checked draft no longer validates: ${problems.join("; ")}`);
  return { file: `export/${piece.slug}.html`, data: buildPage(quiz) };
}
