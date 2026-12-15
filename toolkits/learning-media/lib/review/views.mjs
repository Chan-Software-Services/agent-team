// What the review page shows of each kind in its frame, built from the current draft on each
// request, so the page shows the draft as it is now.
//
//   titleOf(html)   the page's <title> as text, "" when it has none
//   viewOf(piece)   { file, build(): {title, html} } for the piece's kind, file the frame's name
//                   under view/; a refusal for a kind the review page cannot show yet
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { MediaError } from "../home.mjs";
import { buildPage } from "../kinds/quiz/build.mjs";
import { validateQuiz } from "../kinds/quiz/types.mjs";
import { paths } from "../piece.mjs";

// The page's <title>, its entities read, else "".
export function titleOf(html) {
  const found = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
  if (!found) return "";
  const named = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
  return found[1]
    .replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z]+);/gi, (whole, name) =>
      name[0] === "#"
        ? String.fromCodePoint(name[1].toLowerCase() === "x" ? parseInt(name.slice(2), 16) : Number(name.slice(1)))
        : (named[name.toLowerCase()] ?? whole),
    )
    .replace(/\s+/g, " ")
    .trim();
}

const views = {
  explainer: (piece) => ({
    file: "explainer.html",
    build() {
      const html = readFileSync(join(paths.draft(piece), "explainer.html"), "utf8");
      return { title: titleOf(html) || piece.slug, html };
    },
  }),
  quiz: (piece) => ({
    file: "quiz.html",
    build() {
      const { quiz, problems } = validateQuiz(readFileSync(join(paths.draft(piece), "quiz.json"), "utf8"));
      if (problems.length > 0) throw new Error(`the draft does not validate: ${problems.join("; ")}; run media check`);
      return { title: quiz.title, html: buildPage(quiz) };
    },
  }),
};

export function viewOf(piece) {
  const view = views[piece.kind];
  if (!view) throw new MediaError(`media: the review page cannot show a ${piece.kind} yet`);
  return view(piece);
}
