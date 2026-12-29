// What the views served to Daniel's devices behind Tailscale share: the walk view and an opened
// prototype (servers/look/open-server.mjs).
//
//   newKey()                a key for one start of a view, 128 random bits
//   isKey(key, given)       whether a request gave that key, in a time that says nothing of it
//   viewFiles(dir)          the files of a view's page, "/<name>" to { type, body }, "/" its index
//   pathOf(request)         the request's path as it is written: one like "//" is no URL to parse
//   funnelled(request)      whether Tailscale marked it as from the internet
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";

const digest = (text) => createHash("sha256").update(text).digest();

export const newKey = () => randomBytes(16).toString("base64url");

export const isKey = (key, given) => Boolean(key) && timingSafeEqual(digest(given ?? ""), digest(key));

const types = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8" };

export function viewFiles(dir) {
  const from = fileURLToPath(dir);
  const files = new Map(readdirSync(from).map((name) => [`/${name}`, { type: types[extname(name)], body: readFileSync(join(from, name)) }]));
  files.set("/", files.get("/index.html"));
  return files;
}

export const pathOf = (request) => request.url.split("?", 1)[0];

export const funnelled = (request) => request.headers["tailscale-funnel-request"] !== undefined;
