// The try's two ends on the host: its page, on a loopback port of its own, and the delay figures
// each connection to it leaves.
//
//   const url = await serveTryPage();   serves index.html at every path until the process ends
//   keepFigures(env, figures);          appends them, with the time, to tries.jsonl in the state
//                                       directory (runtime.mjs)
import { appendFileSync, mkdirSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { stateDir } from "../runtime.mjs";

export async function serveTryPage() {
  const page = readFileSync(new URL("index.html", import.meta.url));
  const server = createServer((request, response) => {
    response.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
    response.end(page);
  });
  await new Promise((done, failed) => {
    server.once("error", failed);
    server.listen(0, "127.0.0.1", done);
  });
  return `http://127.0.0.1:${server.address().port}/`;
}

export function keepFigures(env, figures) {
  const dir = stateDir(env);
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    appendFileSync(join(dir, "tries.jsonl"), `${JSON.stringify({ at: new Date().toISOString(), ...figures })}\n`);
  } catch (error) {
    process.stderr.write(`walk-view: the try's figures were not kept: ${error.message}\n`);
  }
}
