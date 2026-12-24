// What the review page shows of each kind: a quiz or an explainer in its frame, built from the
// current draft on each request, so the page shows the draft as it is now; a video as its draft
// render, which media check makes, with the render's scenes.
//
//   titleOf(html)   the page's <title> as text, "" when it has none
//   viewOf(piece)   the piece's view; a refusal for a kind the review page cannot show
//
// A view has info(), the kind's part of api/info: {title, frame, video?, scenes?}, frame the path
// of the frame's page or null for a video. A framed view has file, the page's name under view/,
// and build(): {title, html}. A video's has video, the render's path under the token, and
// render, the file it serves there.
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { MediaError } from "../home.mjs";
import { buildPage } from "../kinds/quiz/build.mjs";
import { validateQuiz } from "../kinds/quiz/types.mjs";
import { paths, readPiece } from "../piece.mjs";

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

// A view in the frame: its title is the built page's, else the piece's when the draft does not build.
function framed(piece, file, build) {
  return {
    file,
    build,
    info() {
      let title;
      try {
        title = build().title;
      } catch {
        title = readPiece(piece).title;
      }
      return { title, frame: `view/${file}` };
    },
  };
}

const views = {
  explainer: (piece) =>
    framed(piece, "explainer.html", () => {
      const html = readFileSync(join(paths.draft(piece), "explainer.html"), "utf8");
      return { title: titleOf(html) || piece.slug, html };
    }),
  quiz: (piece) =>
    framed(piece, "quiz.html", () => {
      const { quiz, problems } = validateQuiz(readFileSync(join(paths.draft(piece), "quiz.json"), "utf8"));
      if (problems.length > 0) throw new Error(`the draft does not validate: ${problems.join("; ")}; run media check`);
      return { title: quiz.title, html: buildPage(quiz) };
    }),
  video: (piece) => {
    const render = join(paths.work(piece), "render", "draft.mp4");
    const record = join(paths.work(piece), "render", "draft.json");
    return {
      video: "render/draft.mp4",
      render,
      info() {
        if (!existsSync(render) || !existsSync(record)) throw new Error("the draft has no render; run media check");
        const scenes = JSON.parse(readFileSync(record, "utf8")).scenes.map(({ name, start, end }) => ({ name, start, end }));
        return { title: readPiece(piece).title, frame: null, video: "render/draft.mp4", scenes };
      },
    };
  },
};

export function viewOf(piece) {
  const view = views[piece.kind];
  if (!view) throw new MediaError(`media: the review page cannot show a ${piece.kind}`);
  return view(piece);
}
