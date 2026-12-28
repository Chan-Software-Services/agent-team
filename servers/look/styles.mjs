// The app's sheets as one plain sheet that loads nothing: Tailwind's own compiler follows the
// imports and makes the classes the page uses, and each file a rule still names is put inside it.
import { randomBytes } from "node:crypto";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
import { dirname, join, posix } from "node:path";

import { Problem, kb, pinned, refuse } from "./common.mjs";

// The compiler's own sheets, by the name a project imports them with.
const PACKAGE = new Map(["index", "theme", "preflight", "utilities"].map((sheet) =>
  [sheet === "index" ? "tailwindcss" : `tailwindcss/${sheet}`, `${sheet}.css`]));

const TYPES = {
  ".woff2": "font/woff2", ".woff": "font/woff", ".ttf": "font/ttf", ".otf": "font/otf",
  ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif",
  ".webp": "image/webp", ".avif": "image/avif", ".svg": "image/svg+xml", ".ico": "image/x-icon",
};

const QUOTED = String.raw`"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'`;
// The parts of a sheet that hold an address, and those that only look as if they did.
const PARTS = new RegExp([
  String.raw`/\*[\s\S]*?(?:\*/|$)`,
  String.raw`@import\s*(?:url\(\s*(?<called>${QUOTED}|[^)\s"']*)\s*\)|(?<named>${QUOTED}))`,
  String.raw`(?<![\w-])url\(\s*(?<url>${QUOTED}|(?:\\[\s\S]|[^)\\\s"'])*)\s*\)`,
  QUOTED,
  String.raw`\\[\s\S]`,
].join("|"), "gi");

const unquoted = (text) => (/^["']/.test(text) ? text.slice(1, -1) : text)
  .replace(/\\([0-9a-f]{1,6})\s?/gi, (_, code) => String.fromCodePoint(parseInt(code, 16)))
  .replace(/\\([\s\S])/g, "$1");
const quoted = (text) => `"${text.replace(/["\\]/g, "\\$&").replace(/\n/g, "\\a ")}"`;
const outside = (address) => /^(https?:)?\/\//i.test(address);

// The data URLs of files, each file's size kept so a page too large can say what makes it so.
export function dataUrls(sources) {
  const sizes = new Map();
  return {
    sizes,
    of(source, path, by) {
      const type = TYPES[posix.extname(path).toLowerCase()]
        ?? refuse(`${by} names ${path}, which is no image or font this command knows`);
      const url = `data:${type};base64,${sources[source].read(path, by).toString("base64")}`;
      sizes.set(path, url.length);
      return url;
    },
  };
}

// `sources` reads a file by its path: `app` at the commit, `dir` from the prototype's directory.
// Each sheet is { source, path, css }.
export async function compileSheets({ sheets, publics, sources, words, urls, warn }) {
  const names = new Set(words);
  const { compile } = await pinned("tailwindcss");
  const own = dirname(createRequire(import.meta.url).resolve("tailwindcss/package.json"));

  // The files the sheets name. A sheet holds a file's place here as an address of the run's own
  // name, which no sheet can write for itself.
  const files = [];
  const place = `look-${randomBytes(16).toString("hex")}:`;

  // The sheet with each import as the compiler takes it and each file's place for its address,
  // since the compiler puts an imported sheet's rules into the one importing it.
  const settled = ({ source, path, css }) => css.replace(PARTS, (whole, ...rest) => {
    const { called, named, url } = rest.at(-1);
    const imported = called ?? named;
    if (imported !== undefined) {
      const address = unquoted(imported);
      if (outside(address)) refuse(`${path} imports ${address}: a page loads nothing`);
      return `@import ${quoted(address)}`;
    }
    if (url === undefined) return whole;
    const address = unquoted(url);
    if (outside(address)) {
      warn(`${path} names ${address}, which the page cannot load`);
      return whole;
    }
    if (address === "" || /^(#|[a-z][a-z0-9+.-]*:)/i.test(address)) return whole;
    const [, file, end] = address.match(/^([^?#]*)(?:\?[^#]*)?(#.*)?$/s);
    const from = file.startsWith("/")
      ? shared(decodeURI(file), path)
      : { source, path: posix.join(posix.dirname(path), decodeURI(file)) };
    return `url("${place}${files.push({ ...from, by: path, end: end ?? "" }) - 1}")`;
  });

  const shared = (file, by) => {
    if (!publics.length) refuse(`${by} names ${file}, and no recipe says which directory / is`);
    const paths = publics.map((directory) => posix.join(directory, file));
    return { source: "app", path: paths.find((path) => sources.app.has(path)) ?? paths[0] };
  };

  const variables = (css) => {
    for (const [name] of css.matchAll(/--[\w-]+/g)) names.add(name);
    return css;
  };

  const loadStylesheet = async (id, base) => {
    const [source, directory] = [base.slice(0, base.indexOf(":")), base.slice(base.indexOf(":") + 1)];
    if (PACKAGE.has(id)) {
      return { path: id, base, content: readFileSync(join(own, PACKAGE.get(id)), "utf8") };
    }
    const path = id.startsWith("/") ? shared(id, `a sheet in ${directory}`).path
      : posix.join(directory, id);
    if (!/^[./]/.test(id) && !sources[source].has(path)) {
      refuse(`a sheet in ${directory} imports ${id}: `
        + "only tailwindcss's own sheets can come from a package");
    }
    const css = sources[source].read(path, `a sheet in ${directory}`).toString("utf8");
    return {
      path, base: `${source}:${posix.dirname(path)}`,
      content: variables(settled({ source, path, css })),
    };
  };

  const compilers = [];
  for (const sheet of sheets) {
    try {
      compilers.push([sheet.path, await compile(variables(settled(sheet)), {
        base: `${sheet.source}:${posix.dirname(sheet.path)}`,
        loadStylesheet,
        loadModule: async (id) => refuse(`${sheet.path} runs ${id}: a page's sheets run no script`),
      })]);
    } catch (error) {
      if (error instanceof Problem) throw error;
      refuse(`${sheet.path} cannot be read as CSS: ${error.message}`);
    }
  }
  // Built once every sheet is read, since one sheet's rule can use another's variable.
  const css = compilers.map(([path, compiler]) => {
    const built = compiler.build([...names]);
    if (/@import\b/i.test(withoutText(built))) refuse(`${path} has an import that cannot be read`);
    return built;
  }).join("\n");
  return css.replace(new RegExp(`url\\("${place}(\\d+)"\\)`, "g"), (_, at) => {
    const { source, path, by, end } = files[at];
    return `url(${quoted(urls.of(source, path, by) + end)})`;
  });
}

const withoutText = (css) =>
  css.replace(PARTS, (whole) => (/^[@\\]/.test(whole) ? whole : ""));

// The class names the sheet has a rule for.
export function classesIn(css) {
  const names = new Set();
  const name = /\.((?:\\[0-9a-f]{1,6}\s?|\\[\s\S]|[a-z_-]|[^\x00-\x7f])(?:\\[0-9a-f]{1,6}\s?|\\[\s\S]|[\w-]|[^\x00-\x7f])*)/gi;
  for (const [, written] of withoutText(css).matchAll(name)) names.add(unquoted(written));
  return names;
}

// The rules of a .vue file's <style> blocks, without the selectors only Vue's compiler reads.
export function componentStyles(path, source) {
  const blocks = [];
  const block = /<style\b((?:"[^"]*"|'[^']*'|[^'">])*)>([\s\S]*?)<\/style\s*>/gi;
  for (const [, attributes, css] of source.matchAll(block)) {
    const lang = attributes.match(/\blang\s*=\s*["']?([\w-]+)/i)?.[1];
    if (lang && lang.toLowerCase() !== "css") {
      refuse(`${path} has a <style lang="${lang}">, which is not CSS: `
        + "write the rules the page needs in proto.css");
    }
    if (/\bsrc\s*=/i.test(attributes)) {
      refuse(`${path} has a <style src>: name that sheet in the recipe's sheets`);
    }
    blocks.push(unwrapped(css));
  }
  return blocks;
}

function unwrapped(css) {
  const start = /:(?:deep|global|slotted)\(/g;
  let out = "";
  let from = 0;
  for (let found; (found = start.exec(css)); ) {
    let depth = 1;
    let end = start.lastIndex;
    let comma = false;
    for (; end < css.length && depth; end += 1) {
      if (css[end] === "(") depth += 1;
      else if (css[end] === ")") depth -= 1;
      else if (css[end] === "," && depth === 1) comma = true;
    }
    const inner = unwrapped(css.slice(start.lastIndex, end - 1));
    out += css.slice(from, found.index) + (comma ? `:is(${inner})` : inner);
    from = end;
    start.lastIndex = end;
  }
  return out + css.slice(from);
}

export const largest = (sizes) => [...sizes].sort((a, b) => b[1] - a[1]).slice(0, 5)
  .map(([path, bytes]) => `${path} ${kb(bytes)}`).join(", ");
