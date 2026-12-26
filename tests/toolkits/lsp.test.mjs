// The lsp toolkit as team-worker --toolkit lsp loads it: its plugin layout (the manifest, its two
// language servers declared inline as lspServers with exactly the keys and values the spec gives,
// its one SessionStart hook, and no MCP config, .lsp.json or skill); the banner, run as Claude Code
// runs a plugin's hook, its two lines and the file extensions it names; its README's sections and the
// versions it names, against servers/lsp/package.json; and scripts/lsp-server in a
// copy of the toolkit: its usage line, its missing-install line, and the server it runs, a stub.
// Then each real server, started as Claude Code starts it from the manifest, through lsp-server over
// stdio, on a project written here at run time: its pushed diagnostics, a definition, a file's
// symbols and, for TypeScript, the version it runs and its type acquisition off. Those cases need
// servers/install: with no install they fail under CI=true, and skip elsewhere, naming why.
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { accessSync, constants, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { startLanguageServer } from "./helpers/lsp.mjs";
import { repoRoot, tempDir, testPath } from "./helpers/mcp.mjs";
import { children } from "./helpers/process.mjs";

const toolkit = join(repoRoot, "toolkits", "lsp");
const manifest = JSON.parse(readFileSync(join(toolkit, ".claude-plugin", "plugin.json"), "utf8"));
const hooks = JSON.parse(readFileSync(join(toolkit, "hooks", "hooks.json"), "utf8"));

// The servers Claude Code starts for a session that lists the toolkit. The config object is strict,
// an unknown key failing the plugin's load, so the keys are held exactly; the extension maps are
// those of Anthropic's typescript-lsp and pyright-lsp plugins.
const languageServers = {
  typescript: {
    command: "${CLAUDE_PLUGIN_ROOT}/scripts/lsp-server",
    args: ["typescript"],
    extensionToLanguage: {
      ".ts": "typescript",
      ".tsx": "typescriptreact",
      ".js": "javascript",
      ".jsx": "javascriptreact",
      ".mts": "typescript",
      ".cts": "typescript",
      ".mjs": "javascript",
      ".cjs": "javascript",
    },
    initializationOptions: { disableAutomaticTypingAcquisition: true },
    startupTimeout: 30000,
    shutdownTimeout: 5000,
    maxRestarts: 2,
  },
  pyright: {
    command: "${CLAUDE_PLUGIN_ROOT}/scripts/lsp-server",
    args: ["pyright"],
    extensionToLanguage: { ".py": "python", ".pyi": "python" },
    startupTimeout: 30000,
    shutdownTimeout: 5000,
    maxRestarts: 2,
  },
};
const binaries = { typescript: "typescript-language-server", pyright: "pyright-langserver" };

// A copy of the toolkit in a checkout of its own, whose servers/lsp has no install.
function checkoutCopy() {
  const checkout = realpathSync(tempDir("checkout"));
  cpSync(toolkit, join(checkout, "toolkits", "lsp"), { recursive: true });
  mkdirSync(join(checkout, "servers", "lsp"), { recursive: true });
  return checkout;
}

function runServerScript(checkout, args, input = "") {
  const { status, stdout, stderr } = spawnSync(join(checkout, "toolkits", "lsp", "scripts", "lsp-server"), args, {
    cwd: tempDir("elsewhere"),
    encoding: "utf8",
    env: { HOME: tempDir("home"), PATH: testPath({ withOp: false }) },
    input,
  });
  return { status, stdout, stderr };
}

describe("the lsp toolkit", () => {
  test("is a plugin named lsp with two language servers, no MCP server, no .lsp.json and no skill", () => {
    assert.deepEqual(Object.keys(manifest).sort(), ["author", "description", "lspServers", "name", "version"]);
    assert.equal(manifest.name, "lsp");
    assert.equal(manifest.version, "0.1.0");
    assert.deepEqual(manifest.author, { name: "Daniel Chan" });
    assert.ok(manifest.description.length > 0);
    assert.deepEqual(manifest.lspServers, languageServers);
    // No .mcp.json, mcp-roles.json, .lsp.json or skills directory among them.
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "hooks", "scripts"]);
    assert.deepEqual(readdirSync(join(toolkit, ".claude-plugin")), ["plugin.json"]);
    assert.deepEqual(readdirSync(join(toolkit, "scripts")).sort(), ["lsp-banner", "lsp-server"]);
    for (const script of ["lsp-banner", "lsp-server"]) accessSync(join(toolkit, "scripts", script), constants.X_OK);
  });

  // With no matcher the hook runs on startup, resume, clear and compact, so a compacted session gets
  // the banner back.
  test("has one hook, SessionStart with no matcher, running lsp-banner", () => {
    assert.deepEqual(Object.keys(hooks).sort(), ["description", "hooks"]);
    assert.deepEqual(hooks.hooks, { SessionStart: [{ hooks: [{
      type: "command",
      command: '"${CLAUDE_PLUGIN_ROOT}/scripts/lsp-banner"',
      timeout: 5,
    }] }] });
    assert.deepEqual(readdirSync(join(toolkit, "hooks")), ["hooks.json"]);
  });

  for (const role of ["planner", "builder", "reviewer"]) {
    test(`its banner is the two lines for a ${role}, naming the extensions the servers serve`, () => {
      const { status, stdout, stderr } = spawnSync("sh", ["-c", hooks.hooks.SessionStart[0].hooks[0].command], {
        cwd: tempDir("session"),
        encoding: "utf8",
        input: JSON.stringify({ hook_event_name: "SessionStart", source: "startup" }),
        env: { HOME: tempDir("home"), PATH: testPath({ withOp: false }), CLAUDE_PLUGIN_ROOT: toolkit, AGENT_TEAM_ROLE: role },
      });
      assert.deepEqual({ status, stderr }, { status: 0, stderr: "" });
      assert.equal(stdout, [
        "lsp: the LSP tool serves .py .pyi .ts .tsx .mts .cts .js .jsx .mjs .cjs files here; load it with ToolSearch select:LSP.",
        "lsp: use it before grep to find a symbol's definition, references, callers or a file's symbols; errors and warnings come after each edit of such a file.",
        "",
      ].join("\n"));
      const named = stdout.match(/serves (.*) files here/)[1].split(" ");
      const served = Object.values(manifest.lspServers).flatMap((server) => Object.keys(server.extensionToLanguage));
      assert.deepEqual(named.sort(), served.sort());
    });
  }

  test("its README has its sections in order, says when the coordinator gives it, and names the pinned versions", () => {
    const readme = readFileSync(join(toolkit, "README.md"), "utf8");
    assert.deepEqual([...readme.matchAll(/^## (.*)$/gm)].map(([, title]) => title),
      ["When the coordinator gives it", "What loads", "What it costs", "What it writes", "Tests"]);
    const when = readme.split("## When the coordinator gives it\n")[1].split("\n## ")[0];
    for (const part of ["--toolkit lsp", "`toolkits`", "team-next", "team-load-check --toolkit lsp", "team-load-check --context --toolkit lsp"]) {
      assert.ok(when.includes(part), `"When the coordinator gives it" does not name ${part}`);
    }
    const { dependencies } = JSON.parse(readFileSync(join(repoRoot, "servers", "lsp", "package.json"), "utf8"));
    assert.ok(readme.includes(`\`typescript-language-server\` ${dependencies["typescript-language-server"]} over TypeScript ${dependencies.typescript}`));
    assert.ok(readme.includes(`pyright ${dependencies.pyright}`));
  });

  for (const args of [[], [""], ["rust"], ["typescript", "pyright"]]) {
    test(`lsp-server ${JSON.stringify(args)} gives its usage on stderr alone and exits 2`, () => {
      assert.deepEqual(runServerScript(checkoutCopy(), args),
        { status: 2, stdout: "", stderr: "lsp-server: usage: lsp-server typescript|pyright\n" });
    });
  }

  for (const [server, binary] of Object.entries(binaries)) {
    test(`lsp-server ${server} with no install names the fix on stderr alone and exits 1`, () => {
      const checkout = checkoutCopy();
      assert.deepEqual(runServerScript(checkout, [server]), {
        status: 1,
        stdout: "",
        stderr: `lsp-server: ${binary} is not installed in ${checkout}/servers/lsp/node_modules/.bin: run ${checkout}/servers/install (team-doctor's servers line)\n`,
      });
    });

    test(`lsp-server ${server} runs its own checkout's ${binary} --stdio, stdin and stdout untouched`, () => {
      const checkout = checkoutCopy();
      const bin = join(checkout, "servers", "lsp", "node_modules", ".bin");
      mkdirSync(bin, { recursive: true });
      writeFileSync(join(bin, binary), '#!/bin/sh\necho "$0 $*" >&2\nexec cat\n', { mode: 0o755 });
      const message = "Content-Length: 2\r\n\r\n{}";
      assert.deepEqual(runServerScript(checkout, [server], message),
        { status: 0, stdout: message, stderr: `${bin}/${binary} --stdio\n` });
    });
  }
});

// Both servers as servers/install leaves them, which CI's toolkits job runs first.
const missing = Object.values(binaries).filter((binary) => !existsSync(join(repoRoot, "servers", "lsp", "node_modules", ".bin", binary)));
const why = `${missing.join(" and ")} not installed in servers/lsp: run servers/install`;
const skip = missing.length && process.env.CI !== "true" ? why : false;

// A project of its own, with no node_modules, so TypeScript is the server's bundled one.
function project(files) {
  const dir = realpathSync(tempDir("project"));
  for (const [name, text] of Object.entries(files)) writeFileSync(join(dir, name), text);
  return dir;
}

describe("the lsp toolkit's servers, from servers/lsp", () => {
  test("typescript pushes a type error, answers definition and documentSymbol, and runs TypeScript 6.0.3 with type acquisition off", { skip, timeout: 120_000 }, async (t) => {
    assert.equal(missing.length, 0, why);
    const dir = project({
      "greet.ts": [
        "export function greet(name: string): string {",
        "  return `hello ${name}`;",
        "}",
        'export const wrong: number = greet("x");',
        "",
      ].join("\n"),
    });
    const server = await startLanguageServer(t, "typescript", { cwd: dir });
    // TypeScript's own code for "Type 'string' is not assignable to type 'number'".
    const [error] = await server.open("greet.ts", { until: (diagnostics) => diagnostics.length > 0 });
    assert.equal(error.code, 2322);
    assert.equal(error.severity, 1);
    assert.equal(error.range.start.line, 3);
    assert.match(error.message, /Type 'string' is not assignable to type 'number'/);
    const definition = await server.definition("greet.ts", { line: 3, character: 30 });
    assert.deepEqual(definition, [{ file: "greet.ts", line: 0 }]);
    assert.deepEqual(await server.symbols("greet.ts"), ["greet", "wrong"]);
    const version = await server.notification("$/typescriptVersion");
    assert.deepEqual(version, { version: "6.0.3", source: "bundled" });
    // The option's name is the server's to know, so it is checked where it lands: on each tsserver.
    const commands = children(server.pid).map((pid) => execFileSync("ps", ["-ww", "-o", "args=", "-p", pid], { encoding: "utf8" }))
      .filter((command) => command.includes("tsserver"));
    assert.ok(commands.length > 0, "no tsserver is running");
    for (const command of commands) assert.match(command, /--disableAutomaticTypingAcquisition/);
  });

  test("pyright pushes a type error, and answers definition and documentSymbol", { skip, timeout: 120_000 }, async (t) => {
    assert.equal(missing.length, 0, why);
    const dir = project({
      "greet.py": [
        "def greet(name: str) -> str:",
        '    return f"hello {name}"',
        "",
        'wrong: int = greet("x")',
        "",
      ].join("\n"),
    });
    const server = await startLanguageServer(t, "pyright", { cwd: dir });
    const [error] = await server.open("greet.py", { until: (diagnostics) => diagnostics.length > 0 });
    assert.equal(error.code, "reportAssignmentType");
    assert.equal(error.severity, 1);
    assert.equal(error.range.start.line, 3);
    assert.match(error.message, /"str" is not assignable to "int"/);
    const definition = await server.definition("greet.py", { line: 3, character: 14 });
    assert.deepEqual(definition, [{ file: "greet.py", line: 0 }]);
    // Pyright lists a function's parameters and variables under it.
    const symbols = await server.symbols("greet.py");
    for (const name of ["greet", "wrong"]) assert.ok(symbols.includes(name), `no ${name} in ${symbols}`);
  });
});
