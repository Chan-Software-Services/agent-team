// The pages' server: it answers on the loopback alone, with the team's fixed document and script
// and a directory's page.json inside as text, so what an agent wrote reaches the browser as data
// whatever is in the directory. The headers are a second wall, which allow that script by its hash
// and no load.
import { createHash, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";

import { LISTS, refusal } from "./allowed.mjs";
import { isObject, readJson, refuse } from "./common.mjs";

const SCRIPT = [
  `const LISTS = ${JSON.stringify(LISTS)};`,
  refusal.toString(),
  readFileSync(new URL("page.js", import.meta.url), "utf8"),
].join("\n");

const HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  "Content-Security-Policy": [
    "default-src 'none'",
    "style-src 'unsafe-inline'",
    `script-src 'sha256-${createHash("sha256").update(SCRIPT).digest("base64")}'`,
    "img-src data: blob:",
    "font-src data:",
    "form-action 'none'",
    "base-uri 'none'",
    "frame-ancestors 'self'",
    "sandbox allow-scripts",
  ].join("; "),
  "X-DNS-Prefetch-Control": "off",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "Cache-Control": "no-store",
};

const documentOf = (page) => [
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">",
  "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>look</title>",
  "</head><body><script type=\"application/json\" id=\"page\">",
  JSON.stringify(page).replace(/</g, "\\u003c"),
  `</script><script>${SCRIPT}</script></body></html>`,
].join("");

function readPage(directory) {
  const path = join(directory, "page.json");
  const page = readJson(path, "page (run look page)");
  if (!isObject(page) || typeof page.css !== "string" || !isObject(page.root)
    || !Array.isArray(page.body)) {
    refuse(`${path} is no page: it has css, root and body`);
  }
  return page;
}

// `directories` is an object of names to directories, whose pages it holds from now on.
// `path(name)` gives a path that page answers at for one load, and `answer(request, response)`
// answers a request for a page: 404 for a path it did not give, or gave and answered.
export function pagesOf(directories) {
  const documents = new Map(Object.entries(directories)
    .map(([name, directory]) => [name, documentOf(readPage(directory))]));
  const keys = new Map();
  return {
    path(name) {
      if (!documents.has(name)) throw new Error(`no page named ${name}`);
      const key = randomBytes(16).toString("hex");
      keys.set(key, name);
      return `/page/${key}`;
    },
    answer(request, response) {
      const key = request.method === "GET"
        && request.url.match(/^\/page\/([0-9a-f]{32})(?:\?.*)?$/)?.[1];
      const name = keys.get(key);
      keys.delete(key);
      response.writeHead(name === undefined ? 404 : 200, HEADERS);
      response.end(name === undefined ? "no such page" : documents.get(name));
    },
  };
}

export async function listen(server, port) {
  await new Promise((listening, failed) => {
    server.once("error", failed);
    server.listen(port, "127.0.0.1", listening);
  });
  return server.address().port;
}

// Those pages on a free port, for this process's own browser: `address(name)` is `path`'s, whole.
export async function serve(directories) {
  const pages = pagesOf(directories);
  const server = createServer(pages.answer);
  const port = await listen(server, 0);
  return {
    address: (name) => `http://127.0.0.1:${port}${pages.path(name)}`,
    close: () => new Promise((closed) => {
      server.close(closed);
      server.closeAllConnections();
    }),
  };
}
