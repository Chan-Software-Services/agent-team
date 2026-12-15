// piece.lock: one command at a time writes a piece.
//
//   withLock(piece, work)   runs `work` holding <piece>/piece.lock, made by an exclusive create
//                           (a link of a written temporary file, so no reader sees it half
//                           written) holding {pid, start}; a lock whose process no longer runs is
//                           taken over, and a live one refuses. The lock goes when `work` ends,
//                           and on exit, so a SIGINT or SIGTERM leaves none behind.
//
// A process is the lock's when its pid runs and its start time is the one written: Linux's
// /proc/<pid>/stat field 22, else ps's lstart in UTC, so a pid used again by another process
// does not hold the lock. A lock with no start is judged by its pid alone.
import { execFileSync } from "node:child_process";
import { linkSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { randomBytes } from "node:crypto";
import { MediaError } from "./home.mjs";
import { paths } from "./piece.mjs";

export function startOf(pid) {
  try {
    if (process.platform === "linux") {
      const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
      return stat.slice(stat.lastIndexOf(")") + 2).split(" ")[19];
    }
    return execFileSync("ps", ["-o", "lstart=", "-p", String(pid)], { encoding: "utf8", env: { ...process.env, LC_ALL: "C", TZ: "UTC" }, stdio: ["ignore", "pipe", "ignore"] }).trim() || null;
  } catch {
    return null;
  }
}

function runs(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === "EPERM";
  }
}

function holder(file) {
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return undefined;
    return {}; // Unreadable: no live holder can be named, so it is stale.
  }
}

const live = (lock) => Number.isInteger(lock?.pid) && runs(lock.pid) && (!lock.start || startOf(lock.pid) === lock.start);

const releases = new Set();
process.on("exit", () => {
  for (const release of releases) release();
});
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit(signal === "SIGINT" ? 130 : 143));

function take(piece) {
  const file = paths.lock(piece);
  const mine = { pid: process.pid, start: startOf(process.pid) };
  const temporary = join(piece.dir, `.piece.lock.${process.pid}.${randomBytes(4).toString("hex")}`);
  writeFileSync(temporary, `${JSON.stringify(mine)}\n`);
  try {
    for (let attempt = 0; attempt < 5; attempt += 1) {
      try {
        linkSync(temporary, file);
        return () => {
          if (holder(file)?.pid === process.pid) rmSync(file, { force: true });
        };
      } catch (error) {
        if (error.code !== "EEXIST") throw error;
      }
      const lock = holder(file);
      if (live(lock)) {
        throw new MediaError(`media: another media command (pid ${lock.pid}) is working on ${piece.name}; wait for it or end it`);
      }
      // Stale: moved aside, and put back if another command's live lock took its place meanwhile.
      const aside = `${file}.stale.${process.pid}`;
      try {
        renameSync(file, aside);
      } catch (error) {
        if (error.code !== "ENOENT") throw error;
        continue;
      }
      if (live(holder(aside))) renameSync(aside, file);
      else rmSync(aside, { force: true });
    }
    throw new MediaError(`media: could not take ${file}; run the command again`);
  } finally {
    rmSync(temporary, { force: true });
  }
}

export async function withLock(piece, work) {
  const release = take(piece);
  releases.add(release);
  try {
    return await work();
  } finally {
    releases.delete(release);
    release();
  }
}
