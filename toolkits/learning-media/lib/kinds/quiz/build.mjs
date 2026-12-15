// The quiz's one offline page: the template with its styles, the quiz's data, the engine and every
// type inlined, built by media check and media export alike.
//
//   buildPage(quiz)   the page's HTML for a validated quiz object
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { loadTypes } from "./types.mjs";

const pageDir = join(dirname(fileURLToPath(import.meta.url)), "page");
const read = (name) => readFileSync(join(pageDir, name), "utf8");

const escapeHtml = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

// Inlined code must not end its own <script> element or open an HTML comment inside it.
function inline(name, code) {
  if (/<\/script|<!--/i.test(code)) throw new Error(`${name} holds "</script" or "<!--", which would break the page it is inlined into`);
  return code;
}

export function buildPage(quiz) {
  const scripts = [inline("page/quiz.js", read("quiz.js"))];
  for (const type of loadTypes().values()) scripts.push(inline(`types/${type.type}.js`, type.source));
  scripts.push("startQuiz();");
  // Every "<" of the data as \u003c, so no "</script>" or "<!--" in a prompt can end the element.
  const data = JSON.stringify(quiz).replace(/</g, "\\u003c");
  const fills = {
    title: escapeHtml(quiz.title),
    style: inline("page/quiz.css", read("quiz.css")),
    data,
    scripts: scripts.join("\n"),
  };
  return read("quiz.html").replace(/\{\{(title|style|data|scripts)\}\}/g, (_, name) => fills[name]);
}
