// The codegraph toolkit as team-worker --toolkit codegraph loads it: its plugin layout, and its one
// SessionStart hook run as Claude Code runs a plugin's hook, with CLAUDE_PLUGIN_ROOT set to the
// toolkit and the SessionStart event on stdin, on a stub codegraph that records its arguments, for
// a builder, a reviewer and the roles it skips, with and without .codegraph/ and an index, its
// banner held to six lines and no codegraph run, since every worker session's own hook,
// bin/hooks/codegraph-sync (tests/codegraph-sync.bats), syncs the index; and, where a real
// codegraph is on PATH (not on CI), once against it, with that sync hook run as a worker session
// runs it, on a small project written here at run time, so nothing is indexed in the repository,
// checking the banner and the sync name only subcommands that CLI has.
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, readFileSync, readdirSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "codegraph");
const hooks = JSON.parse(readFileSync(join(toolkit, "hooks", "hooks.json"), "utf8"));
const system = ["/usr/bin", "/bin"];

// The hook's Bash 5 and jq, found where the caller's PATH has them (Homebrew's on macOS, whose
// /bin/bash is 3.2), linked into a directory of their own so nothing else of that PATH comes along.
const tools = tempDir("tools");
for (const name of ["bash", "jq"]) {
  symlinkSync(execFileSync("sh", ["-c", `command -v ${name}`], { encoding: "utf8" }).trim(), join(tools, name));
}

// The system directories hold no codegraph, so a PATH without the stub has none.
for (const dir of system) {
  assert.ok(!existsSync(join(dir, "codegraph")), `${dir} holds a codegraph, so no case can run without one`);
}

// A stub codegraph that logs each call's arguments to `calls` and its telemetry variables
// (CODEGRAPH_TELEMETRY and DO_NOT_TRACK, - when unset) to `env`, prints on stderr and, but for the
// JSON of `status --json`, on stdout (which the hook must keep out of its output), reports a
// directory initialised once it has a database, makes one on init, and exits with the code in
// `fail` when that file names the call's subcommand.
function stub() {
  const dir = tempDir("stub");
  writeFileSync(join(dir, "codegraph"), `#!/bin/sh
printf '%s\\n' "$*" >>'${dir}/calls'
printf '%s %s\\n' "\${CODEGRAPH_TELEMETRY:--}" "\${DO_NOT_TRACK:--}" >>'${dir}/env'
[ "$1" = status ] || echo "stub $1 output"
echo "stub $1 error" >&2
if [ -f '${dir}/fail' ]; then
  read -r sub code <'${dir}/fail'
  [ "$sub" = "$1" ] && exit "$code"
fi
eval "path=\\\${$#}"
case $1 in
  status)
    if [ -f "$path/.codegraph/codegraph.db" ]; then echo '{"initialized":true}'; else echo '{"initialized":false}'; fi ;;
  init) : >"$path/.codegraph/codegraph.db" ;;
esac
`, { mode: 0o755 });
  return {
    dir,
    fail: (sub, code) => writeFileSync(join(dir, "fail"), `${sub} ${code}\n`),
    calls: () => (existsSync(join(dir, "calls")) ? readFileSync(join(dir, "calls"), "utf8").trim().split("\n") : []),
    env: () => (existsSync(join(dir, "env")) ? readFileSync(join(dir, "env"), "utf8").trim().split("\n") : []),
  };
}

// A project directory, with a .codegraph/ holding only its tracked .gitignore unless told otherwise.
function project({ codegraph = true, indexed = false } = {}) {
  const dir = tempDir("project");
  if (codegraph) {
    mkdirSync(join(dir, ".codegraph"));
    writeFileSync(join(dir, ".codegraph", ".gitignore"), "*\n!.gitignore\n");
    if (indexed) writeFileSync(join(dir, ".codegraph", "codegraph.db"), "");
  }
  return dir;
}

// The hook's command through a shell, as Claude Code runs a plugin hook: CLAUDE_PLUGIN_ROOT in its
// environment and the SessionStart event on stdin, whose cwd is the session's directory.
function runHook({ role = "builder", cwd, eventCwd = cwd, path, env = {} }) {
  const event = { session_id: "3169fcbd-0000-4000-8000-000000000000", hook_event_name: "SessionStart", source: "startup" };
  if (eventCwd !== undefined) event.cwd = eventCwd;
  const { command } = hooks.hooks.SessionStart[0].hooks[0];
  const result = spawnSync("sh", ["-c", command], {
    cwd,
    encoding: "utf8",
    input: JSON.stringify(event),
    env: { HOME: tempDir("home"), PATH: path, CLAUDE_PLUGIN_ROOT: toolkit, ...(role ? { AGENT_TEAM_ROLE: role } : {}), ...env },
  });
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

const stubPath = (s) => [s.dir, tools, ...system].join(":");

// The banner's sentences, in the order the spec gives them.
const bannerOrder = [
  /index is synced at each session start; another line starting "CodeGraph:" says so when it is stale or its sync failed/,
  /`codegraph explore "<symbol names or a question>"`/,
  /before grep, find or whole-file reads/,
  /`codegraph node <name>`/,
  /`codegraph sync`/,
  /still read the exact lines/i,
];

function assertBanner(out) {
  const lines = out.trimEnd().split("\n");
  assert.ok(lines.length <= 6, `the banner is ${lines.length} lines`);
  assert.doesNotMatch(out, /stub/, "codegraph's own output reached the session");
  let at = -1;
  for (const part of bannerOrder) {
    const found = out.search(part);
    assert.ok(found > at, `${part} is missing or out of order in:\n${out}`);
    at = found;
  }
}

describe("the codegraph toolkit", () => {
  test("is a plugin named codegraph with one SessionStart hook, no matcher, no MCP server and no skill", () => {
    const manifest = JSON.parse(readFileSync(join(toolkit, ".claude-plugin", "plugin.json"), "utf8"));
    assert.equal(manifest.name, "codegraph");
    assert.ok(!existsSync(join(toolkit, ".mcp.json")), "the toolkit declares an MCP server");
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "hooks", "scripts"]);
    assert.deepEqual(readdirSync(join(toolkit, "scripts")), ["codegraph-banner"]);
    accessSync(join(toolkit, "scripts", "codegraph-banner"), constants.X_OK);
    assert.deepEqual(Object.keys(hooks.hooks), ["SessionStart"]);
    assert.equal(hooks.hooks.SessionStart.length, 1);
    assert.ok(!("matcher" in hooks.hooks.SessionStart[0]), "the hook has a matcher, so a compacted session may miss the banner");
    assert.deepEqual(hooks.hooks.SessionStart[0].hooks, [{
      type: "command",
      command: '"${CLAUDE_PLUGIN_ROOT}/scripts/codegraph-banner"',
      timeout: 10,
    }]);
  });

  test("the repository tracks nothing under .codegraph/ but its .gitignore, so never an index", () => {
    const tracked = execFileSync("git", ["-C", repoRoot, "ls-files"], { encoding: "utf8" }).split("\n");
    assert.deepEqual(tracked.filter((path) => /(^|\/)\.codegraph\//.test(path)), [".codegraph/.gitignore"]);
  });

  for (const role of ["builder", "reviewer"]) {
    for (const indexed of [false, true]) {
      test(`for a ${role} in a .codegraph/ ${indexed ? "with" : "without"} an index it prints the banner and runs no codegraph`, () => {
        const s = stub();
        const dir = project({ indexed });
        const out = runHook({ role, cwd: dir, path: stubPath(s) });
        assert.equal(out.status, 0, out.stderr);
        assertBanner(out.stdout);
        assert.equal(out.stderr, "");
        assert.deepEqual(s.calls(), []);
      });
    }
  }

  test("the event's cwd wins over the hook's working directory, which is the fallback", () => {
    const s = stub();
    const dir = project();
    const elsewhere = project({ codegraph: false });
    assertBanner(runHook({ cwd: elsewhere, eventCwd: dir, path: stubPath(s) }).stdout);
    assert.deepEqual(runHook({ cwd: dir, eventCwd: elsewhere, path: stubPath(s) }), { status: 0, stdout: "", stderr: "" });
    assertBanner(runHook({ cwd: dir, eventCwd: undefined, path: stubPath(s) }).stdout);
    assert.deepEqual(s.calls(), []);
  });

  test("with no .codegraph/ it prints nothing and calls nothing", () => {
    const s = stub();
    const out = runHook({ cwd: project({ codegraph: false }), path: stubPath(s) });
    assert.deepEqual(out, { status: 0, stdout: "", stderr: "" });
    assert.deepEqual(s.calls(), []);
  });

  test("a .codegraph file, not a directory, counts as none", () => {
    const s = stub();
    const dir = project({ codegraph: false });
    writeFileSync(join(dir, ".codegraph"), "");
    assert.deepEqual(runHook({ cwd: dir, path: stubPath(s) }), { status: 0, stdout: "", stderr: "" });
    assert.deepEqual(s.calls(), []);
  });

  test("with no codegraph on PATH it prints nothing", () => {
    const out = runHook({ cwd: project(), path: [tools, ...system].join(":") });
    assert.deepEqual(out, { status: 0, stdout: "", stderr: "" });
  });

  for (const role of ["planner", "ops", "coordinator", ""]) {
    test(`for ${role ? `${role === "ops" ? "an" : "a"} ${role}` : "a session with no role"} it prints nothing and calls nothing`, () => {
      const s = stub();
      const out = runHook({ role, cwd: project(), path: stubPath(s) });
      assert.deepEqual(out, { status: 0, stdout: "", stderr: "" });
      assert.deepEqual(s.calls(), []);
    });
  }

  test("its README says when the coordinator gives it, what it writes, and the trial that gives it", () => {
    const readme = readFileSync(join(toolkit, "README.md"), "utf8");
    assert.match(readme, /^## When the coordinator gives it$/m);
    assert.match(readme, /--toolkit codegraph/);
    assert.match(readme, /no daemon/);
    assert.match(readme, /"Trialling a setup change" section of `sops\/model-trials\.md`/);
    assert.match(readme, /CodeGraph in every worktree/);
  });
});

// The real codegraph, where the caller's PATH has one.
const real = spawnSync("sh", ["-c", "command -v codegraph"], { encoding: "utf8" }).stdout.trim();

describe("the codegraph toolkit on the installed codegraph", () => {
  const skip = real ? false : "no codegraph on PATH (CI installs none)";
  // The real CLI's directory and node's, then the hook's tools. The hook runs as it ships, turning
  // telemetry off itself; the test's own calls turn it off here.
  const path = () => [dirname(real), dirname(process.execPath), tools, ...system].join(":");
  const env = { CODEGRAPH_TELEMETRY: "0", DO_NOT_TRACK: "1" };

  // The sync hook as settings/worker.json runs it for every worker session, beside the banner.
  const syncHook = join(repoRoot, "bin", "hooks", "codegraph-sync");
  const runSync = (dir) => {
    const event = { session_id: "3169fcbd-0000-4000-8000-000000000000", hook_event_name: "SessionStart", source: "startup", cwd: dir };
    const result = spawnSync(syncHook, [], {
      cwd: dir,
      encoding: "utf8",
      input: JSON.stringify(event),
      env: { HOME: tempDir("home"), PATH: path(), AGENT_TEAM_ROLE: "builder" },
    });
    return { status: result.status, stdout: result.stdout, stderr: result.stderr };
  };
  const statusOf = (dir) => JSON.parse(execFileSync(real, ["status", "--json", dir], { encoding: "utf8", env: { ...process.env, ...env } }));

  test("the sync hook builds a small project's index, then syncs an edit into it, printing nothing; the banner prints beside it", { skip }, () => {
    const dir = project();
    writeFileSync(join(dir, "greet.ts"), "export function hello() {\n  return 1;\n}\nexport function world() {\n  return hello();\n}\n");
    assert.deepEqual(runSync(dir), { status: 0, stdout: "", stderr: "" });
    assert.ok(statSync(join(dir, ".codegraph", "codegraph.db")).size > 0, "no index was built");
    let status = statusOf(dir);
    assert.equal(status.initialized, true);
    assert.equal(status.fileCount, 1);
    assert.equal(status.index.reindexRecommended, false);
    const found = execFileSync(real, ["explore", "--path", dir, "world"], { encoding: "utf8", env: { ...process.env, ...env } });
    assert.match(found, /greet\.ts/);
    writeFileSync(join(dir, "more.ts"), "export const more = 2;\n");
    assert.deepEqual(runSync(dir), { status: 0, stdout: "", stderr: "" });
    status = statusOf(dir);
    assert.equal(status.fileCount, 2);
    assert.deepEqual(status.pendingChanges, { added: 0, modified: 0, removed: 0 });
    const banner = runHook({ cwd: dir, path: path() });
    assert.equal(banner.status, 0, banner.stderr);
    assertBanner(banner.stdout);
  });

  test("names only subcommands the installed codegraph has", { skip }, () => {
    const help = execFileSync(real, ["--help"], { encoding: "utf8" });
    const commands = new Set([...help.matchAll(/^ {2}([a-z]+)(?:\|[a-z]+)? /gm)].map(([, name]) => name));
    const out = runHook({ cwd: project({ indexed: true }), path: stubPath(stub()) }).stdout;
    const named = [...out.matchAll(/`codegraph ([a-z]+)/g)].map(([, name]) => name);
    assert.deepEqual(named, ["explore", "node", "sync"]);
    // The banner's, and the ones the sync hook runs.
    for (const name of [...named, "status", "init", "index"]) assert.ok(commands.has(name), `codegraph has no ${name} subcommand`);
  });
});
