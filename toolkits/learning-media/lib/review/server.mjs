// The review server of one piece, run detached by media review (review.mjs) as
//
//   node server.mjs <home> <piece> <round>
//
// It listens on 127.0.0.1 on a free port, makes a 32-hex-character token, and writes
// {pid, start, port, token, round} to the piece's work/review.json once it answers. Every URL path
// starts with the token, and a request without it gets 403. Behind it:
//
//   /                          the review page (page/review.html), and page/review.js and .css
//   view/<file>                the draft as the kind's page shows it (views.mjs), for the iframe
//   render/draft.mp4           a video's draft render, work/render/draft.mp4, for the <video>
//   draft/<file>               a file of the draft, within the draft directory, symlinks included
//   api/info                   GET: the piece, the round, its kind and title, the frame's path,
//                              and a video's render path and scenes ({name, start, end} seconds)
//   api/notes                  GET: {notes}; POST {anchor, text}: a new unsent note (201)
//   api/notes/<id>             PUT {anchor, text}: the note edited; DELETE: removed (204); each
//                              409 once the note is sent
//   api/send                   POST: every unsent note sent as the next batch, or 409 with none
//
// Any other path, and a segment that is empty, ".", "..", or holds "/", "\" or NUL once decoded,
// gets 404. Files are served to GET and HEAD with Range; a note's body is at most 1 MB. The server
// is the only writer of the round's notes.json and notes.md. It ends on SIGTERM (media review --stop
// and media export) and after LEARNING_MEDIA_REVIEW_IDLE_SECONDS (14400, 4 hours) with no request;
// work/review.json stays, naming a pid that no longer runs.
import { randomBytes, timingSafeEqual } from "node:crypto";
import { closeSync, fstatSync, openSync, readFileSync, readSync, realpathSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { dirname, extname, join, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { writeAtomic } from "../files.mjs";
import { startOf } from "../lock.mjs";
import { parsePiece, paths } from "../piece.mjs";
import { noteBody, readNotes, writeNotes } from "./notes.mjs";
import { idleSeconds } from "./review.mjs";
import { viewOf } from "./views.mjs";

const pageDir = join(dirname(fileURLToPath(import.meta.url)), "page");
const bodyLimit = 1024 * 1024;

const types = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".md": "text/markdown; charset=utf-8",
  ".txt": "text/plain; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".mp4": "video/mp4",
  ".webm": "video/webm",
  ".py": "text/plain; charset=utf-8",
};

const pageCsp = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-src 'self'; media-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
const pageFiles = {
  "": { file: "review.html", csp: pageCsp },
  "page/review.js": { file: "review.js" },
  "page/review.css": { file: "review.css" },
};

class Refusal extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function send(res, status, headers, body) {
  res.writeHead(status, { "x-content-type-options": "nosniff", "cache-control": "no-store", "referrer-policy": "no-referrer", ...headers });
  res.end(body);
}

const sendJson = (res, status, value) => send(res, status, { "content-type": "application/json; charset=utf-8" }, `${JSON.stringify(value)}\n`);

// The segments after the token, decoded, or null when one may not name a file.
function segmentsOf(rest) {
  const segments = [];
  for (const part of rest) {
    let decoded;
    try {
      decoded = decodeURIComponent(part);
    } catch {
      return null;
    }
    if (decoded === "" || decoded === "." || decoded === ".." || /[/\\\0]/.test(decoded)) return null;
    segments.push(decoded);
  }
  return segments;
}

// The one range of a Range header against a file of `size` bytes: {start, end}, "unsatisfiable",
// or null to send the whole file (no header, or one this server does not take).
function rangeOf(header, size) {
  const match = /^bytes=(\d*)-(\d*)$/.exec(header ?? "");
  if (!match || (match[1] === "" && match[2] === "")) return null;
  if (match[1] === "") {
    const length = Number(match[2]);
    if (length === 0) return "unsatisfiable";
    return { start: Math.max(0, size - length), end: size - 1 };
  }
  const start = Number(match[1]);
  const end = match[2] === "" ? size - 1 : Math.min(Number(match[2]), size - 1);
  if (start >= size) return "unsatisfiable";
  if (end < start) return null;
  return { start, end };
}

function sendBytes(req, res, bytes, headers) {
  if (req.method !== "GET" && req.method !== "HEAD") throw new Refusal(405, "a file takes GET or HEAD");
  const size = bytes.length;
  const range = rangeOf(req.headers.range, size);
  const common = { "accept-ranges": "bytes", ...headers };
  if (range === "unsatisfiable") return send(res, 416, { ...common, "content-range": `bytes */${size}` });
  const [status, part, extra] = range ? [206, bytes.subarray(range.start, range.end + 1), { "content-range": `bytes ${range.start}-${range.end}/${size}` }] : [200, bytes, {}];
  send(res, status, { ...common, ...extra, "content-length": part.length }, req.method === "HEAD" ? undefined : part);
}

// A file of the draft, its real path inside the draft directory's, or a 404.
function draftFile(piece, segments) {
  const notFound = new Refusal(404, "no such file of the draft");
  if (segments.length === 0) throw notFound;
  let root;
  let real;
  try {
    root = realpathSync(paths.draft(piece));
    real = realpathSync(join(paths.draft(piece), ...segments));
  } catch {
    throw notFound;
  }
  if (!real.startsWith(root + sep)) throw notFound;
  const fd = openSync(real, "r");
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile()) throw notFound;
    const bytes = Buffer.alloc(stat.size);
    let read = 0;
    while (read < stat.size) {
      const got = readSync(fd, bytes, read, stat.size - read, read);
      if (got === 0) break;
      read += got;
    }
    return bytes.subarray(0, read);
  } finally {
    closeSync(fd);
  }
}

// The request's body as parsed JSON: 413 past 1 MB, 400 when it is not JSON.
function jsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let over = false;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > bodyLimit) {
        over = true;
        if (size > 16 * bodyLimit) req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("error", reject);
    req.on("close", () => reject(new Refusal(413, "a body is at most 1 MB")));
    req.on("end", () => {
      if (over) return reject(new Refusal(413, "a body is at most 1 MB"));
      const text = Buffer.concat(chunks).toString("utf8");
      try {
        resolve(text === "" ? undefined : JSON.parse(text));
      } catch {
        reject(new Refusal(400, "the body is not JSON"));
      }
    });
  });
}

function makeNotes(piece, round) {
  const seqOf = (note) => Number(note.id.slice(note.id.indexOf("-") + 1));
  // The highest seq this server gave, so an id is never given twice while it runs. Only an unsent
  // note can be removed, so an id given again after a restart never names a note the agent read.
  let last = 0;
  const store = () => readNotes(piece, round);
  const find = (notes, id) => {
    const index = notes.findIndex((note) => note.id === id);
    if (index < 0) throw new Refusal(404, `no note ${id}`);
    if (notes[index].sent) throw new Refusal(409, `note ${id} is sent, and stays as it is`);
    return index;
  };
  const checked = (body) => {
    const parsed = noteBody(body);
    if (parsed.problem) throw new Refusal(400, parsed.problem);
    return parsed;
  };
  return {
    list: () => ({ notes: store() }),
    add(body) {
      const { anchor, text } = checked(body);
      const notes = store();
      last = Math.max(last, ...notes.map(seqOf)) + 1;
      const note = { id: `n${round}-${last}`, at: new Date().toISOString(), round, anchor, text, sent: false, batch: null };
      writeNotes(piece, round, [...notes, note]);
      return note;
    },
    edit(id, body) {
      const { anchor, text } = checked(body);
      const notes = store();
      const index = find(notes, id);
      notes[index] = { ...notes[index], anchor, text };
      writeNotes(piece, round, notes);
      return notes[index];
    },
    remove(id) {
      const notes = store();
      notes.splice(find(notes, id), 1);
      writeNotes(piece, round, notes);
    },
    send() {
      const notes = store();
      const unsent = notes.filter((note) => !note.sent);
      if (unsent.length === 0) throw new Refusal(409, "no note is waiting to be sent");
      const batch = Math.max(0, ...notes.filter((note) => note.sent).map((note) => note.batch)) + 1;
      writeNotes(piece, round, notes.map((note) => (note.sent ? note : { ...note, sent: true, batch })));
      return { batch, sent: unsent.map((note) => note.id) };
    },
  };
}

async function main([home, name, roundText]) {
  const piece = await parsePiece(home, name);
  const round = Number(roundText);
  const view = viewOf(piece);
  const notes = makeNotes(piece, round);
  const token = randomBytes(16).toString("hex");
  const tokenBytes = Buffer.from(token);
  const pages = Object.fromEntries(Object.entries(pageFiles).map(([path, { file, csp }]) => [path, { bytes: readFileSync(join(pageDir, file)), type: types[extname(file)], csp }]));

  const idle = idleSeconds(process.env) * 1000;
  let timer;
  const touch = () => {
    clearTimeout(timer);
    timer = setTimeout(() => process.exit(0), idle);
  };

  async function route(req, res, segments) {
    const path = segments.join("/");
    const page = Object.hasOwn(pages, path) ? pages[path] : undefined;
    if (page && (segments.length !== 0 || req.url.split("?")[0].endsWith("/"))) {
      return sendBytes(req, res, page.bytes, { "content-type": page.type, ...(page.csp ? { "content-security-policy": page.csp } : {}) });
    }
    const [head, ...rest] = segments;
    if (view.file && head === "view" && rest.length === 1 && rest[0] === view.file) {
      let built;
      try {
        built = view.build();
      } catch (error) {
        throw new Refusal(500, error.message);
      }
      return sendBytes(req, res, Buffer.from(built.html), { "content-type": "text/html; charset=utf-8", "content-security-policy": "frame-ancestors 'self'" });
    }
    if (view.video && path === view.video) {
      let bytes;
      try {
        bytes = readFileSync(view.render);
      } catch {
        throw new Refusal(404, "the draft has no render; run media check");
      }
      return sendBytes(req, res, bytes, { "content-type": "video/mp4" });
    }
    if (head === "draft") {
      const bytes = draftFile(piece, rest);
      return sendBytes(req, res, bytes, { "content-type": types[extname(rest.at(-1)).toLowerCase()] ?? "application/octet-stream", "content-security-policy": "sandbox" });
    }
    if (head !== "api") throw new Refusal(404, "no such page");
    const method = req.method;
    const call = rest.join("/");
    if (call === "info" && method === "GET") {
      let shown;
      try {
        shown = view.info();
      } catch (error) {
        throw new Refusal(500, error.message);
      }
      return sendJson(res, 200, { piece: piece.name, round, kind: piece.kind, ...shown, pid: process.pid });
    }
    if (call === "notes" && method === "GET") return sendJson(res, 200, notes.list());
    if (call === "notes" && method === "POST") return sendJson(res, 201, notes.add(await jsonBody(req)));
    if (rest[0] === "notes" && rest.length === 2 && method === "PUT") return sendJson(res, 200, notes.edit(rest[1], await jsonBody(req)));
    if (rest[0] === "notes" && rest.length === 2 && method === "DELETE") {
      notes.remove(rest[1]);
      return send(res, 204, {});
    }
    if (call === "send" && method === "POST") return sendJson(res, 200, notes.send());
    if (["info", "notes", "send"].includes(call) || (rest[0] === "notes" && rest.length === 2)) throw new Refusal(405, `${method} is not taken here`);
    throw new Refusal(404, "no such call");
  }

  const server = createServer(async (req, res) => {
    touch();
    try {
      const [, given, ...rest] = req.url.split("?")[0].split("/");
      const givenBytes = Buffer.from(given ?? "");
      if (givenBytes.length !== tokenBytes.length || !timingSafeEqual(givenBytes, tokenBytes)) throw new Refusal(403, "the URL's token is wrong");
      const segments = segmentsOf(rest.length === 1 && rest[0] === "" ? [] : rest);
      if (!segments) throw new Refusal(404, "no such path");
      await route(req, res, segments);
    } catch (error) {
      if (!(error instanceof Refusal)) process.stderr.write(`${new Date().toISOString()} ${req.method} ${error.stack ?? error}\n`);
      if (res.headersSent) return res.destroy();
      const status = error instanceof Refusal ? error.status : 500;
      // Read what is left of a refused body, so the answer reaches the client.
      if (!req.complete) req.resume();
      sendJson(res, status, { error: error.message });
    }
  });
  server.requestTimeout = 60_000;

  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => process.exit(0));
  server.listen(0, "127.0.0.1", () => {
    const { port } = server.address();
    writeAtomic(join(paths.work(piece), "review.json"), `${JSON.stringify({ pid: process.pid, start: startOf(process.pid), port, token, round })}\n`);
    process.stderr.write(`${new Date().toISOString()} serving ${piece.name}, round ${round}, on port ${port}\n`);
    touch();
  });
}

main(process.argv.slice(2)).catch((error) => {
  process.stderr.write(`${new Date().toISOString()} ${error.stack ?? error}\n`);
  process.exit(1);
});
