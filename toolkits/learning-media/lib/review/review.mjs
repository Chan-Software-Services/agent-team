// The review server as media review, media notes and media export meet it: its record in
// work/review.json, whether it is the server that record names, starting it detached, and ending
// it. server.mjs is the server itself.
//
//   reviewRecord(piece)          work/review.json's {pid, start, port, token, round}, or undefined
//   serverRuns(record)           the record's pid runs and started when the record says, so a pid
//                                the system gave to another process since is never taken for it
//   startReview(piece, n)        {record, reused}: the running server of round n when it answers,
//                                else a new one, started detached with its log in work/review.log
//   stopReview(piece)            ends the recorded server, true when one ran
//   reviewUrl(record)            http://127.0.0.1:<port>/<token>/
//   idleSeconds(env)             LEARNING_MEDIA_REVIEW_IDLE_SECONDS as a number, 14400 (4 hours)
//                                when it is not set; media review refuses one that is not positive
import { spawn } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync } from "node:fs";
import { request } from "node:http";
import { dirname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { readJson } from "../files.mjs";
import { MediaError } from "../home.mjs";
import { startOf } from "../lock.mjs";
import { paths } from "../piece.mjs";

const serverScript = join(dirname(fileURLToPath(import.meta.url)), "server.mjs");
const recordPath = (piece) => join(paths.work(piece), "review.json");
const logPath = (piece) => join(paths.work(piece), "review.log");

export const reviewRecord = (piece) => readJson(recordPath(piece));
export const idleSeconds = (env) => (env.LEARNING_MEDIA_REVIEW_IDLE_SECONDS === undefined ? 14400 : Number(env.LEARNING_MEDIA_REVIEW_IDLE_SECONDS));
export const reviewUrl = (record) => `http://127.0.0.1:${record.port}/${record.token}/`;

function runs(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === "EPERM";
  }
}

export const serverRuns = (record) => Number.isInteger(record?.pid) && typeof record.start === "string" && runs(record.pid) && startOf(record.pid) === record.start;

// The server's own answer to api/info, or null when it does not answer within two seconds.
function info(record) {
  return new Promise((resolve) => {
    const req = request({ host: "127.0.0.1", port: record.port, path: `/${record.token}/api/info`, timeout: 2000 }, (res) => {
      const chunks = [];
      res.on("data", (chunk) => chunks.push(chunk));
      res.on("end", () => {
        try {
          resolve(res.statusCode === 200 ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : null);
        } catch {
          resolve(null);
        }
      });
    });
    req.on("timeout", () => req.destroy());
    req.on("error", () => resolve(null));
    req.end();
  });
}

const answers = async (record, n) => serverRuns(record) && record.round === n && (await info(record))?.pid === record.pid;

export async function stopReview(piece) {
  const record = reviewRecord(piece);
  if (!serverRuns(record)) return false;
  process.kill(record.pid, "SIGTERM");
  for (let waited = 0; waited < 5000; waited += 50) {
    if (!runs(record.pid)) return true;
    await sleep(50);
  }
  if (serverRuns(record)) process.kill(record.pid, "SIGKILL");
  return true;
}

function logTail(piece) {
  const lines = existsSync(logPath(piece)) ? readFileSync(logPath(piece), "utf8").trimEnd().split("\n") : [];
  return lines.slice(-5).join("\n");
}

export async function startReview(piece, n) {
  const old = reviewRecord(piece);
  if (await answers(old, n)) return { record: old, reused: true };
  await stopReview(piece);

  mkdirSync(paths.work(piece), { recursive: true });
  const log = openSync(logPath(piece), "a");
  let child;
  try {
    child = spawn(process.execPath, [serverScript, piece.home, piece.name, String(n)], { detached: true, stdio: ["ignore", log, log] });
  } finally {
    closeSync(log);
  }
  let exited = null;
  child.on("exit", (code, signal) => (exited = signal ?? `exit ${code}`));
  child.on("error", (error) => (exited = error.message));
  try {
    for (let waited = 0; waited < 10_000; waited += 50) {
      await sleep(50);
      if (exited) break;
      const record = reviewRecord(piece);
      if (record?.pid === child.pid && (await answers(record, n))) {
        child.unref();
        return { record, reused: false };
      }
    }
  } catch (error) {
    child.kill("SIGKILL");
    throw error;
  }
  if (!exited) child.kill("SIGKILL");
  const tail = logTail(piece);
  throw new MediaError(`media: the review server of ${piece.name} did not start (${exited ?? "no answer in 10 seconds"})${tail ? `; work/review.log ends:\n${tail}` : ""}`);
}
