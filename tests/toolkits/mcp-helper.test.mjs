// What helpers/mcp.mjs's test directory leaves in the temporary folder, against a node:test file
// of its own, fixtures/temp-root.mjs, run with node --test in a process group of its own: nothing
// after a failed run, nothing after TERM, INT or HUP to the group, as a stopped run sends, and after
// KILL a directory whose name the janitor's list holds (bin/lib/tmp-leftovers).
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";
import { owned } from "./helpers/process.mjs";

const roots = (tmp) => readdirSync(tmp).filter((name) => name.startsWith("toolkit-test-"));

// The fixture's run, its temporary folder, and the file it makes once it holds its directory.
function fixtureRun(t, ends) {
  const tmp = tempDir("temp-root");
  const ready = join(tempDir("temp-root-ready"), "ready");
  // Without NODE_TEST_CONTEXT, so the inner node --test runs its file instead of skipping it.
  const { NODE_TEST_CONTEXT: _context, ...env } = process.env;
  const run = owned(t, spawn(process.execPath, ["--test", join(repoRoot, "tests", "toolkits", "fixtures", "temp-root.mjs")], {
    env: { ...env, TMPDIR: tmp, TEMP_ROOT_ENDS: ends, TEMP_ROOT_READY: ready },
    stdio: "ignore",
    detached: true,
  }));
  const closed = new Promise((resolve) => run.on("close", resolve));
  return { tmp, ready, run, closed };
}

// The roots left once they are gone, or after 30 s: a file process outlives the runner a moment.
async function left(tmp) {
  for (const deadline = Date.now() + 30_000; roots(tmp).length && Date.now() < deadline;) await sleep(50);
  return roots(tmp);
}

test("a failed run leaves no test directory", async (t) => {
  const { tmp, closed } = fixtureRun(t, "failed");
  assert.notEqual(await closed, 0);
  assert.deepEqual(await left(tmp), []);
});

async function held(ready) {
  for (const deadline = Date.now() + 60_000; !existsSync(ready) && Date.now() < deadline;) await sleep(50);
  assert.ok(existsSync(ready), "the fixture never held its directory");
}

test("what a KILL leaves has a name the janitor's list holds", async (t) => {
  const { tmp, ready, run, closed } = fixtureRun(t, "stopped");
  await held(ready);
  process.kill(-run.pid, "SIGKILL");
  await closed;
  const [name, ...others] = roots(tmp);
  assert.deepEqual(others, []);
  const list = readFileSync(join(repoRoot, "bin", "lib", "tmp-leftovers"), "utf8").split("\n")
    .filter((line) => line && !line.startsWith("#")).map((line) => line.split(" ")[1]);
  assert.ok(list.some((expression) => new RegExp(`^(${expression})$`).test(name)), `no line of the list holds ${name}`);
});

for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) {
  test(`a run stopped by ${signal} leaves no test directory and ends`, async (t) => {
    const { tmp, ready, run, closed } = fixtureRun(t, "stopped");
    await held(ready);
    assert.equal(roots(tmp).length, 1);
    process.kill(-run.pid, signal);
    // The fixture sleeps 600 s, so a run that ignored the signal would not close.
    const ended = await Promise.race([closed.then(() => true), sleep(60_000, false, { ref: false })]);
    assert.ok(ended, `node --test still runs after ${signal}`);
    assert.deepEqual(await left(tmp), []);
  });
}

// node --test stopped by TERM sends its file processes a TERM of its own beside the group's.
test("a second SIGTERM while the directory is being removed leaves none of it", async (t) => {
  const { tmp, ready, run } = fixtureRun(t, "stopped");
  await held(ready);
  const root = join(tmp, roots(tmp)[0]);
  for (let file = 0; file < 5000; file += 1) writeFileSync(join(root, `file-${file}`), "");
  const files = () => {
    try {
      return readdirSync(root).length;
    } catch {
      return 0;
    }
  };
  const full = files();
  process.kill(-run.pid, "SIGTERM");
  for (const deadline = Date.now() + 30_000; files() === full && Date.now() < deadline;);
  try {
    process.kill(-run.pid, "SIGTERM");
  } catch (error) {
    // The whole group has ended already.
    if (error.code !== "ESRCH") throw error;
  }
  assert.deepEqual(await left(tmp), []);
});

// A stopped node --test can end before its file processes see the signal, so a file's next report fails.
test("a file whose runner has gone leaves no test directory", async (t) => {
  const tmp = tempDir("temp-root");
  const ready = join(tempDir("temp-root-ready"), "ready");
  const run = owned(t, spawn(process.execPath, [join(repoRoot, "tests", "toolkits", "fixtures", "temp-root.mjs")], {
    env: { ...process.env, NODE_TEST_CONTEXT: "child-v8", TMPDIR: tmp, TEMP_ROOT_ENDS: "stopped", TEMP_ROOT_READY: ready },
    stdio: ["ignore", "pipe", "ignore"],
    detached: true,
  }));
  const closed = new Promise((resolve) => run.on("close", resolve));
  run.stdout.destroy();
  const ended = await Promise.race([closed.then(() => true), sleep(60_000, false, { ref: false })]);
  assert.ok(ended, "the file still runs with nothing reading its report");
  assert.ok(existsSync(ready), "the fixture never held its directory");
  assert.deepEqual(roots(tmp), []);
});
