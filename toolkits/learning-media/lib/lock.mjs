// piece.lock: one command at a time writes a piece.
//
//   withLock(piece, work)   runs `work` holding <piece>/piece.lock, made by an exclusive create
//                           (a link of a written temporary file, so no reader sees it half
//                           written) holding {pid, start}; a lock whose process no longer runs is
//                           taken over, and a live one refuses. The lock goes when `work` ends,
//                           and on exit, so a SIGINT or SIGTERM leaves none behind.
//
// A takeover removes a stale lock only while it holds the lock's token, piece.lock.<inode>.taken,
// made by the same exclusive link, and only when the file is still the one it judged (same inode,
// same text). Only a token's holder removes that lock, and a dead holder never writes again, so a
// takeover never moves or removes another command's lock. A token whose maker died is stale in
// turn, and goes the same way.
//
// A process is the lock's when its pid runs and its start time is the one written: Linux's
// /proc/<pid>/stat field 22, else ps's lstart in UTC, so a pid used again by another process
// does not hold the lock. A lock with no start is judged by its pid alone.
import { execFileSync } from "node:child_process";
import { closeSync, fstatSync, linkSync, openSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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

// The lock file as read now: its inode, its text and its holder, or undefined when there is none.
function seen(file) {
  let fd;
  try {
    fd = openSync(file, "r");
  } catch (error) {
    if (error.code === "ENOENT") return undefined;
    throw error;
  }
  try {
    const text = readFileSync(fd, "utf8");
    let holder;
    try {
      holder = JSON.parse(text);
    } catch {
      holder = {}; // Unreadable: no live holder can be named, so it is stale.
    }
    return { ino: fstatSync(fd).ino, text, holder };
  } finally {
    closeSync(fd);
  }
}

const holder = (file) => seen(file)?.holder;

const live = (lock) => Number.isInteger(lock?.pid) && runs(lock.pid) && (!lock.start || startOf(lock.pid) === lock.start);

// Links `temporary` as `file`; false when `file` exists.
function link(temporary, file) {
  try {
    linkSync(temporary, file);
    return true;
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
    return false;
  }
}

// Removes `file` if it is still `judged`, the stale lock as read, under its token; a live token's
// holder is taking it over already, so this leaves it.
function removeStale(file, judged, temporary, depth = 0) {
  const token = `${file}.${judged.ino}.taken`;
  for (let attempt = 0; !link(temporary, token); attempt += 1) {
    if (attempt >= 3) return;
    const other = seen(token);
    if (!other) continue;
    if (live(other.holder) || depth >= 3) return;
    removeStale(token, other, temporary, depth + 1);
  }
  try {
    const now = seen(file);
    if (now?.ino === judged.ino && now.text === judged.text) rmSync(file);
  } finally {
    rmSync(token, { force: true });
  }
}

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
      if (link(temporary, file)) {
        return () => {
          if (holder(file)?.pid === process.pid) rmSync(file, { force: true });
        };
      }
      const lock = seen(file);
      if (!lock) continue;
      if (live(lock.holder)) {
        throw new MediaError(`media: another media command (pid ${lock.holder.pid}) is working on ${piece.name}; wait for it or end it`);
      }
      removeStale(file, lock, temporary);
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
