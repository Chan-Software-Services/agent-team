// Read one web page on stdin and print what it says as one JSON object: the page reader of
// `team fetch`, which runs it in a stage with no network.
//
// Usage: node servers/fetch-extract.mjs <the page's address> [<the character set the server named>]
//
//   title, author   one line each, or null
//   published       YYYY-MM-DD, or the date as the page words it, or null
//   text            the article Readability finds, or the whole page when it finds none, as simple
//                   Markdown with the whole address of each http, https or mailto link that leaves
//                   the page; empty when the page holds none
//   abstract        the abstract its tags give, as one line, or null
//   pdf             the whole address of the PDF its citation_pdf_url names, or null
//   citation        the page's citation_* tags, each name with the list of its values
//   subscribers     whether the page's data says its text is for subscribers (isAccessibleForFree)
//   password        whether the page asks for a password; the form that does is no text of the page
//                   unless it holds 500 letters and digits or more outside its links, a login's long
//                   notice on terms included, and with only a few words beside it the text is empty
//
// The page is read with linkedom, which runs none of its scripts and loads nothing it names.
import { buffer } from "node:stream/consumers";

import readability from "@mozilla/readability";
import { parseHTML } from "linkedom";

const PASSWORD = 'input[type="password" i]';
// What makes a page asking for a password more than a login page: this many letters and digits in
// one paragraph, or in all. What makes its form more than a login: that many in all, since a
// login's line on terms or cookies can be a long paragraph.
const A_PARAGRAPH = 110;
const A_TEXT = 500;

const [address, named] = process.argv.slice(2);
const page = decoded(await buffer(process.stdin), named);
const document = documentOf(page);
const base = baseOf(document, address);
// Readability takes the document apart, so what the page says of itself is read before.
const said = saidOf(document);
const password = document.querySelector(PASSWORD) !== null;
for (const field of document.querySelectorAll(PASSWORD)) {
  const form = field.closest("form");
  (form && sum(lettersOf(markdown(form))) < A_TEXT ? form : field).remove();
}
const whole = markdown(document.body);
const article = new readability.Readability(document, { serializer: (element) => element }).parse();
const text = (article && markdown(article.content)) || whole;
// A page written to be cited names every author; its line of authors may be any line near the top.
const byline = partsOf(said.citation.citation_author?.join("; ") ?? line(article?.byline) ?? said.author);

console.log(
  JSON.stringify({
    title: line(article?.title) ?? said.title,
    author: byline.author,
    published: dated(line(article?.publishedTime) ?? said.published) ?? byline.published,
    text: password && !holdsMoreThanALogin(text) ? "" : text,
    abstract: said.abstract,
    pdf: said.pdf,
    citation: said.citation,
    subscribers: said.subscribers,
    password,
  }),
);

function decoded(bytes, named) {
  const mark = [
    ["utf-8", [0xef, 0xbb, 0xbf]],
    ["utf-16le", [0xff, 0xfe]],
    ["utf-16be", [0xfe, 0xff]],
  ].find(([, mark]) => mark.every((byte, at) => bytes[at] === byte));
  const inPage = /<meta\b[^>]*?\bcharset\s*=\s*["']?\s*([\w.:-]+)/i.exec(bytes.toString("latin1", 0, 4096))?.[1];
  // A page that could be read far enough to name a 16-bit set is not written in one.
  const own = /^utf-?16/i.test(inPage ?? "") ? "utf-8" : inPage;
  for (const [set, fatal] of [[mark?.[0]], [named], [own], ["utf-8", true]]) {
    if (!set) continue;
    try {
      return new TextDecoder(set, { fatal }).decode(bytes);
    } catch {
      // Not a set there is, or not what the bytes are written in.
    }
  }
  return new TextDecoder("windows-1252").decode(bytes);
}

// A page may leave out its html, head and body tags, which linkedom does not add.
function documentOf(page) {
  const { document } = parseHTML(page);
  if (document.querySelector("html > body")) return document;
  return parseHTML(`<!doctype html><html><head></head><body>${page}</body></html>`).document;
}

function baseOf(document, address) {
  const named = document.querySelector("base[href]")?.getAttribute("href");
  return named && URL.canParse(named, address) ? new URL(named, address).href : address;
}

function saidOf(document) {
  const citation = {};
  const meta = new Map();
  for (const tag of document.querySelectorAll("meta[content]")) {
    const name = (tag.getAttribute("name") ?? tag.getAttribute("property") ?? "").trim().toLowerCase();
    const value = line(tag.getAttribute("content"));
    if (!name || !value) continue;
    if (!meta.has(name)) meta.set(name, value);
    if (name.startsWith("citation_")) (citation[name] ??= []).push(value);
  }
  const first = (...names) => names.map((name) => meta.get(name)).find(Boolean) ?? null;
  const time = document.querySelector(
    'time[itemprop="datePublished"], time[pubdate], article time[datetime], main time[datetime]',
  );
  return {
    title:
      first("citation_title", "og:title") ??
      line(document.querySelector("title")?.textContent) ??
      line(document.querySelector("h1")?.textContent),
    author: first("author"),
    published:
      first("article:published_time", "citation_publication_date", "citation_date", "dcterms.date", "dc.date", "date") ??
      line(time?.getAttribute("datetime")),
    abstract: first("citation_abstract", "dcterms.abstract", "dc.description"),
    pdf: wholeAddress(citation.citation_pdf_url?.[0]),
    citation,
    subscribers: forSubscribers(document),
  };
}

function wholeAddress(named) {
  return named && URL.canParse(named, base) ? new URL(named, base).href : null;
}

function forSubscribers(document) {
  const no = (value) => value === false || (typeof value === "string" && /^\s*(\S*\/)?false\s*$/i.test(value));
  for (const tag of document.querySelectorAll('[itemprop="isAccessibleForFree"]')) {
    if (no(tag.getAttribute("content") ?? tag.getAttribute("href") ?? tag.textContent)) return true;
  }
  for (const script of document.querySelectorAll('script[type="application/ld+json"]')) {
    let left;
    try {
      left = [JSON.parse(script.textContent)];
    } catch {
      continue;
    }
    while (left.length) {
      const value = left.pop();
      if (value === null || typeof value !== "object") continue;
      if (no(value.isAccessibleForFree)) return true;
      for (const inner of Object.values(value)) left.push(inner);
    }
  }
  return false;
}

function line(text) {
  return text?.replace(/\s+/g, " ").trim() || null;
}

function dated(text) {
  return text?.replace(/^(\d{4})[-/](\d{2})[-/](\d{2})(?!\d).*$/, "$1-$2-$3") ?? null;
}

// A page's line of its author's name often gives its date too, parted by a mark.
function partsOf(byline) {
  const parted = /\s+[|\u00b7\u2022]\s+/;
  const day = (part) => {
    const at = /\b(19|20)\d{2}\b/.test(part) ? Date.parse(`${part} UTC`) : NaN;
    return Number.isNaN(at) ? null : new Date(at).toISOString().slice(0, 10);
  };
  const parts = byline?.split(parted) ?? [];
  const published = parts.map(day).find(Boolean) ?? null;
  const author = published ? parts.filter((part) => !day(part)).join(" \u00b7 ") : byline;
  return { author: author?.replace(/^by\s+/i, "") || null, published };
}

function holdsMoreThanALogin(text) {
  const counts = lettersOf(text);
  return counts.some((count) => count >= A_PARAGRAPH) || sum(counts) >= A_TEXT;
}

// How many letters and digits each paragraph has. The words of a link do not count: a login page's
// links can be many.
function lettersOf(text) {
  return text
    .split("\n\n")
    .map((block) => block.replace(/!?\[[^\]]*\]\([^)]*\)/g, "").replace(/[^\p{L}\p{N}]/gu, "").length);
}

function sum(counts) {
  return counts.reduce((sum, count) => sum + count, 0);
}

function markdown(root) {
  const LEFT_OUT =
    "base, button, canvas, dialog:not([open]), head, iframe, input, link, meta, noscript, object, option, script, " +
    'select, style, svg, template, textarea, title, [hidden], [aria-hidden="true"]';
  const BLOCKS =
    "address, article, aside, blockquote, body, center, dd, details, div, dl, dt, fieldset, figcaption, figure, " +
    "footer, form, h1, h2, h3, h4, h5, h6, header, hr, li, main, nav, ol, p, pre, section, summary, table, tbody, " +
    "td, tfoot, th, thead, tr, ul";
  const UNSEEN = /(^|;)\s*(display\s*:\s*none|visibility\s*:\s*hidden)/i;

  const leftOut = new Set(root.querySelectorAll(LEFT_OUT));
  for (const styled of root.querySelectorAll("[style]")) {
    if (UNSEEN.test(styled.getAttribute("style"))) leftOut.add(styled);
  }
  // Every element that is a block, or holds one.
  const blocky = new Set();
  for (const block of root.querySelectorAll(BLOCKS)) {
    for (let at = block; at && at !== root && !blocky.has(at); at = at.parentNode) blocky.add(at);
  }

  const tidy = (words) => words.replace(/ *\n */g, "\n").trim();
  const oneLine = (element) => tidy(inline(element)).replace(/\s+/g, " ");
  return blocksOf(root).join("\n\n");

  function blocksOf(element) {
    const blocks = [];
    let words = "";
    const end = () => {
      const paragraph = tidy(words);
      if (paragraph) blocks.push(paragraph);
      words = "";
    };
    for (const child of element.childNodes) {
      if (!blocky.has(child) || child.localName === "a") {
        words += inlineOf(child);
        continue;
      }
      end();
      if (leftOut.has(child)) continue;
      for (const block of blockOf(child)) if (block) blocks.push(block);
    }
    end();
    return blocks;
  }

  function blockOf(element) {
    switch (element.localName) {
      case "h1":
      case "h2":
      case "h3":
      case "h4":
      case "h5":
      case "h6": {
        const words = oneLine(element);
        return [words && `${"#".repeat(Number(element.localName[1]))} ${words}`];
      }
      case "pre":
        return [fenced(verbatim(element))];
      case "blockquote":
        return [blocksOf(element).join("\n\n").replace(/^/gm, "> ").replace(/^> $/gm, ">")];
      case "ul":
      case "ol":
        return [list(element)];
      case "table":
        return element.querySelector("table, pre") ? blocksOf(element) : table(element);
      default:
        return blocksOf(element);
    }
  }

  function list(element) {
    let number = Number.parseInt(element.getAttribute("start") ?? "1", 10) || 1;
    return Array.from(element.children)
      .filter((item) => !leftOut.has(item))
      .map((item) => {
        const words = (item.localName === "li" ? blocksOf(item) : blockOf(item)).join("\n");
        if (!words) return "";
        const mark = element.localName === "ol" ? `${number++}. ` : "- ";
        return mark + words.replaceAll("\n", "\n  ");
      })
      .filter(Boolean)
      .join("\n");
  }

  function table(element) {
    const rows = Array.from(element.querySelectorAll("tr"), (row) =>
      Array.from(row.children)
        .filter((cell) => /^t[dh]$/.test(cell.localName) && !leftOut.has(cell))
        .map((cell) => oneLine(cell)),
    ).filter((cells) => cells.some(Boolean));
    if (rows.every((cells) => cells.length === 1)) return rows.flat();
    const lines = rows.map((cells) => `| ${cells.map((cell) => cell.replaceAll("|", "\\|")).join(" | ")} |`);
    lines.splice(1, 0, `| ${rows[0].map(() => "---").join(" | ")} |`);
    const caption = element.querySelector("caption");
    return [caption && oneLine(caption), lines.join("\n")];
  }

  function inline(element) {
    let words = "";
    for (const child of element.childNodes) words += blocky.has(child) ? ` ${inlineOf(child)} ` : inlineOf(child);
    return words;
  }

  function inlineOf(node) {
    if (node.nodeType === node.TEXT_NODE) return node.textContent.replace(/\s+/g, " ");
    if (node.nodeType !== node.ELEMENT_NODE || leftOut.has(node)) return "";
    switch (node.localName) {
      case "br":
        return "\n";
      case "img":
        return picture(node);
      case "a": {
        const words = oneLine(node);
        const to = opened(node.getAttribute("href"));
        return words && to ? `[${words}](${to})` : words;
      }
      case "code":
      case "kbd":
      case "samp": {
        const words = line(node.textContent);
        return words ? `\`${words}\`` : "";
      }
      case "sup": {
        const words = oneLine(node);
        return /^[-+−]?\w+$/.test(words) ? `^${words}` : words;
      }
      default:
        return inline(node);
    }
  }

  function picture(element) {
    const words = line(element.getAttribute("alt"));
    const from = opened(element.getAttribute("src"));
    return words ? (from ? `![${words}](${from})` : words) : "";
  }
}

// The whole address of a link that leaves this page, with no bracket that would end it early.
function opened(target) {
  if (!target || target.trim().startsWith("#") || !URL.canParse(target, base)) return null;
  const { protocol, href } = new URL(target, base);
  if (!["http:", "https:", "mailto:"].includes(protocol)) return null;
  return href.replaceAll("(", "%28").replaceAll(")", "%29");
}

function verbatim(node) {
  if (node.nodeType === node.TEXT_NODE) return node.textContent;
  if (node.localName === "br") return "\n";
  return Array.from(node.childNodes, verbatim).join("");
}

function fenced(words) {
  const code = words.replace(/^\n+|\s+$/g, "");
  const longest = (code.match(/`+/g) ?? []).reduce((most, ticks) => Math.max(most, ticks.length), 2);
  const fence = "`".repeat(longest + 1);
  return code && `${fence}\n${code}\n${fence}`;
}
