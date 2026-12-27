// The browser toolkit as team-worker --toolkit browser loads it: its plugin layout; its one
// SessionStart hook run as Claude Code runs a plugin's hook, with CLAUDE_PLUGIN_ROOT set to the
// toolkit and a stub chrome-devtools-axi first on PATH, under the user settings of today and under
// the guarded ones the PR proposes; and its ui-check skill, whose every chrome-devtools-axi command
// runs here on the client servers/ pins, headless, against a fixture site, in a named axi session
// of its own; it fails when the skill names a command it does not run, or when its budget table's
// token figures do not match its image sizes. A bridge that never becomes ready fails the suite
// once, in the test of its start, and skips every step after it.
// And the same client in a planner's session on a stand-in for a Mac (tests/helpers/confine-seams.py,
// with a sandbox-exec and a Chrome script of this file's own): its Chrome opens a page inside the
// Seatbelt confinement, and keeps its own sandbox where the switch is off.
// The skill's matrix too: a frame tile after hover, the focus eval, an emulate that names Offline
// and the one after it, the trace at the design width, and the keyboard pass (keyboard-pass.js) on
// fixture pages, which end it closed, open and in an error.
// And that client's --help against the variables the command guard keeps for the assistant's browser
// (BROWSER_VARIABLES, bin/lib/command_rules.py), so a pin that adds one fails here.
// And the skill's two rule lists, vendored under skills/ui-check/rules/: each file held to its pinned
// SHA-256, the rules README to the pins, the skill to naming them with no fetch, and the skill's sed
// and jq lines run on the files as written.
import assert from "node:assert/strict";
import { execFile, execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { promisify } from "node:util";
import { inflateSync } from "node:zlib";
import { chromePath, serveFixture } from "./helpers/chrome.mjs";
import { repoRoot, tempDir, testPath } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "browser");
const hooks = JSON.parse(readFileSync(join(toolkit, "hooks", "hooks.json"), "utf8"));
const banner = "chrome-devtools-axi banner";

// The hook's Bash 5 and jq, found where the caller's PATH has them (Homebrew's on macOS, whose
// /bin/bash is 3.2), linked into a directory of their own so nothing else of that PATH comes along.
const tools = tempDir("tools");
for (const name of ["bash", "jq"]) {
  symlinkSync(execFileSync("sh", ["-c", `command -v ${name}`], { encoding: "utf8" }).trim(), join(tools, name));
}

// A HOME whose user settings run each SessionStart command given, and a stub chrome-devtools-axi.
function machine(commands) {
  const home = tempDir("home");
  mkdirSync(join(home, ".claude"));
  writeFileSync(join(home, ".claude", "settings.json"), JSON.stringify({
    hooks: { SessionStart: commands.map((command) => ({ matcher: "", hooks: [{ type: "command", command, timeout: 10 }] })) },
  }));
  const stubs = tempDir("stubs");
  writeFileSync(join(stubs, "chrome-devtools-axi"), `#!/bin/sh\necho '${banner}'\n`, { mode: 0o755 });
  return { home, path: `${stubs}:${tools}:${testPath({ withOp: false })}` };
}

// The hook's command through a shell, as Claude Code runs a plugin hook: CLAUDE_PLUGIN_ROOT in its
// environment and the SessionStart event on stdin.
function runHook({ home, path }, role) {
  const { command } = hooks.hooks.SessionStart[0].hooks[0];
  return execFileSync("sh", ["-c", command], {
    cwd: home,
    encoding: "utf8",
    input: JSON.stringify({ session_id: "3169fcbd-0000-4000-8000-000000000000", hook_event_name: "SessionStart", source: "startup" }),
    env: { HOME: home, PATH: path, CLAUDE_PLUGIN_ROOT: toolkit, AGENT_TEAM_ROLE: role },
  });
}

describe("the browser toolkit", () => {
  test("is a plugin named browser with one hook, no MCP server and one skill, ui-check", () => {
    const manifest = JSON.parse(readFileSync(join(toolkit, ".claude-plugin", "plugin.json"), "utf8"));
    assert.equal(manifest.name, "browser");
    assert.ok(!existsSync(join(toolkit, ".mcp.json")), "the toolkit declares an MCP server");
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "hooks", "roles", "skills"]);
    assert.deepEqual(readdirSync(join(toolkit, "roles")).sort(), ["builder.md", "reviewer.md"]);
    assert.deepEqual(readdirSync(join(toolkit, "skills")), ["ui-check"]);
    assert.deepEqual(readdirSync(join(toolkit, "skills", "ui-check")).sort(), ["SKILL.md", "engine-tile.mjs", "keyboard-pass.js", "rules"]);
    assert.deepEqual(Object.keys(hooks.hooks), ["SessionStart"]);
    assert.equal(hooks.hooks.SessionStart.length, 1);
    assert.deepEqual(hooks.hooks.SessionStart[0].hooks, [{
      type: "command",
      command: '"${CLAUDE_PLUGIN_ROOT}/../../bin/hooks/axi-banner" chrome-devtools-axi',
      timeout: 10,
    }]);
  });

  test("its hook prints nothing while the user settings print the banner in every session", () => {
    const out = runHook(machine(["gh-axi", "chrome-devtools-axi", "lavish-axi"]), "builder");
    assert.equal(out, "");
  });

  test("its hook prints the banner once the user settings print it outside the team only", () => {
    const guarded = (tool) => `[ -n "$AGENT_TEAM_ROLE" ] || ${tool}`;
    const out = runHook(machine([guarded("gh-axi"), guarded("chrome-devtools-axi"), guarded("lavish-axi")]), "reviewer");
    assert.equal(out, `${banner}\n`);
  });

  test("its README says when the coordinator gives it", () => {
    const readme = readFileSync(join(toolkit, "README.md"), "utf8");
    assert.match(readme, /^## When the coordinator gives it$/m);
    assert.match(readme, /--toolkit browser/);
  });
});

const skillFile = join(toolkit, "skills", "ui-check", "SKILL.md");
const skill = readFileSync(skillFile, "utf8");

// The skill's code: its inline code spans and the lines of its fenced blocks.
const code = [
  ...[...skill.matchAll(/^ *```[^\n]*\n([\s\S]*?)^ *```$/gm)].flatMap(([, block]) => block.split("\n")),
  ...[...skill.replace(/^ *```[^\n]*\n[\s\S]*?^ *```$/gm, "").matchAll(/`([^`\n]+)`/g)].map(([, span]) => span),
];

// A command line's words, a quoted one whole and unquoted, up to the end of its command (a pipe, a
// semicolon or an &&).
function words(line) {
  const out = [];
  for (const [word] of line.matchAll(/"(?:[^"\\]|\\.)*"|'[^']*'|\S+/g)) {
    if (["|", ";", "&&", "||"].includes(word)) break;
    out.push(/^(["']).*\1$/s.test(word) ? word.slice(1, -1) : word);
  }
  return out;
}

// Every chrome-devtools-axi invocation the skill names, as its words after the command's name.
const invocations = code.flatMap((line) =>
  [...line.matchAll(/(?:^|\s)chrome-devtools-axi\s+(.*)$/g)].map(([, rest]) => words(rest)),
);

// An invocation's command and its flags, sorted: what the test must have run.
const signature = ([command, ...args]) =>
  [command, ...args.filter((a) => a.startsWith("--")).map((a) => a.split("=")[0]).sort()].join(" ");

// The skill's evals, each with the placeholders it may hold filled in.
const evals = invocations.filter(([command]) => command === "eval").map(([, js]) => js);
const skillEval = (kind, fill = {}) => {
  const found = evals.filter((js) => kind.test(js));
  assert.equal(found.length, 1, `the skill names one eval matching ${kind}, not ${found.length}`);
  return Object.entries(fill).reduce((js, [name, value]) => js.replaceAll(`<${name}>`, value), found[0]);
};
// The kinds of eval the test runs; the skill may name no other.
const evalKinds = { navigate: /location\.assign/, open: /\.click\(\)/, focus: /focusVisible/, blur: /activeElement\.blur/, scroll: /scrollBy/, probe: /overflow/ };

// The viewports the skill sizes its tiles with, and the image each must give.
const viewports = {
  "1920x1080x1": [1920, 1080],
  "1440x900x1": [1440, 900],
  "1920x1080x0.75": [1440, 810],
  "390x844x1,mobile,touch": [390, 844],
  "768x1024x1,mobile,touch": [768, 1024],
  "375x812x1,mobile,touch": [375, 812],
};

// The rows of the skill's budget table: each viewport with the image and the tokens beside it.
const budget = [...skill.matchAll(/^\|.*`chrome-devtools-axi emulate --viewport "([^"]+)"` \| (\d+)x(\d+) \| ([\d,]+) \|$/gm)]
  .map(([row, viewport, width, height, tokens]) => ({ row, viewport, image: [Number(width), Number(height)], tokens: Number(tokens.replaceAll(",", "")) }));

describe("the ui-check skill", () => {
  const frontmatter = skill.match(/^---\n([\s\S]*?)\n---\n/)?.[1] ?? "";
  const field = (name) => frontmatter.match(new RegExp(`^${name}: (.*)$`, "m"))?.[1];

  test("is named ui-check, its description under 250 characters and its whole file under 18 kB", () => {
    assert.equal(field("name"), "ui-check");
    const description = field("description");
    assert.ok(description, "the skill has no description");
    assert.ok(description.length < 250, `its description is ${description.length} characters`);
    assert.match(description, /before delivering or approving/);
    assert.match(description, /the states, sizes, keyboard stops and engines it touches/);
    const size = Buffer.byteLength(skill);
    assert.ok(size < 18432, `the skill is ${size} bytes`);
  });

  // A skill of the same name in another plugin a session loads would bring the check to a session
  // without the browser toolkit.
  test("is the only skill named ui-check in any toolkit or the coordinator's plugin", () => {
    const named = [];
    for (const root of [join(repoRoot, "toolkits"), join(repoRoot, "plugins")]) {
      for (const plugin of readdirSync(root)) {
        const skills = join(root, plugin, "skills");
        if (!existsSync(skills)) continue;
        for (const dir of readdirSync(skills)) {
          const text = readFileSync(join(skills, dir, "SKILL.md"), "utf8");
          if (dir === "ui-check" || /^name: ui-check$/m.test(text)) named.push(`${plugin}/${dir}`);
        }
      }
    }
    assert.deepEqual(named, ["browser/ui-check"]);
  });

  test("captures viewport tiles only, never the whole page, and never resizes the window", () => {
    assert.doesNotMatch(skill, /--full-page|fullPage/);
    assert.ok(!invocations.some(([command]) => command === "resize"), "the skill names resize");
  });

  test("sizes its tiles with the viewports the test runs, and names no eval the test does not run", () => {
    // The skill's own placeholders for a size are filled with one the test runs; no other may stay.
    const named = invocations.filter(([command]) => command === "emulate").flatMap((args) => {
      const at = args.indexOf("--viewport");
      return at < 0 ? [] : [args[at + 1].replace(/^<(size|design width)>$/, "1920x1080x1")];
    });
    assert.deepEqual([...new Set(named)].sort(), Object.keys(viewports).sort());
    assert.ok(invocations.filter(([command]) => command === "emulate").every((args) => args.includes("--viewport")), "an emulate that names no viewport");
    for (const js of evals) {
      assert.ok(Object.values(evalKinds).some((kind) => kind.test(js)), `an eval the test does not run: ${js}`);
    }
  });

  // Image tokens are ceil(w/28) x ceil(h/28), as Anthropic's vision documentation gives them and
  // T67 measured; the run checks each viewport gives the image its row names.
  test("its budget table gives each viewport's image and its tokens as ceil(w/28) x ceil(h/28)", () => {
    assert.deepEqual(budget.map(({ viewport }) => viewport).sort(), Object.keys(viewports).sort());
    for (const { row, viewport, image: [width, height], tokens } of budget) {
      assert.deepEqual([width, height], viewports[viewport], row);
      assert.equal(tokens, Math.ceil(width / 28) * Math.ceil(height / 28), row);
    }
  });

  // The archive, the roles and the reviewer find a run's record there.
  test("writes its tiles and findings.md under the task directory's ui-check, and caps a run's image tokens", () => {
    assert.match(skill, /`\.scratch\/task\/ui-check\/<role>-<short head>\/`/);
    assert.match(skill, /`<state>-<width>x<height>\[-<n>\]\.png`/);
    for (const interaction of ["hover", "focus", "disabled"]) {
      assert.ok(skill.includes(`<state>-<control>-${interaction}.png`), `no ${interaction} tile name`);
    }
    assert.match(skill, /`findings\.md`/);
    assert.match(skill, /16,000 image tokens/);
  });

  // As toolkits/browser/roles/builder.md says: the full walk runs once per change, never once per ticket.
  test("limits a ticket builder to a spot check, and a fix round or rereview to what the fixes touched", () => {
    assert.match(skill, /A ticket builder takes at most a spot check, of the states its own commits touch; walk and judge is for the builder who delivers and the reviewer\./);
    assert.match(skill, /A fix round, a rereview or a verify judges only the cells the fixes touched and their siblings\./);
  });

  // The Matrix heading, the order the cap cuts in, and what the record holds.
  test("names its cells, the order the cap cuts them in, the verdict words and what the record holds", () => {
    assert.match(skill, /^## Matrix$/m);
    assert.match(skill, /Above it, cells give way in this order, the last first: siblings and Firefox's design-width tiles, sizes after the first and engine tiles at the phone size, disabled cells, hover cells; first-size tiles, focus cells and keyboard passes stay; within a group, engine tiles go before Chromium's\./);
    for (const verdict of ["`pass`", "`finding <n>`", "`source: <file:line>`", "`not reached: <why>`", "`not judged: <why>`"]) {
      assert.ok(skill.includes(verdict), `the record names no verdict ${verdict}`);
    }
    assert.match(skill, /^- `Engines: Chromium judged; Firefox <n> judged, <m> not reached, <k> not judged; WebKit <n> judged, <m> not reached, <k> not judged` for a walk, a fix round, a rereview or a verify, counting the rows/m);
    assert.match(skill, /`Engines: Chromium judged; Firefox and WebKit not judged \(<why>\)` for a spot check/);
    assert.doesNotMatch(skill, /`Engines: Chromium judged; Firefox and WebKit not judged`/);
    assert.match(skill, /start and end times/);
    assert.match(skill, /^- a Keyboard part per touched state/m);
    assert.match(skill, /the run's image tokens, the sum of the rows/);
  });

  // An engine tile is a cell of its own (decision 12 of T941): its name, its two sizes and the tiers
  // that take it, and the engine tile's cost in the budget.
  test("names the engine tile, its two sizes, its tiers and its cost, each cost as ceil(w/28) x ceil(h/28)", () => {
    assert.match(skill, /named `<state>-<engine>-<width>x<height>\.png` by the size the page lays out at \(`1920x1080` for a tile taken at `1920x1080x0\.75`\)/);
    assert.match(skill, /^- a screen that ships at a phone size: a Firefox tile and a WebKit tile at it, scale 1, mobile and touch \(`375x812x1,mobile,touch` when no sizes are named\);$/m);
    assert.match(skill, /^- a screen that ships at no phone size: a Firefox tile at `<design width>x<height>x0\.75` only, and WebKit's row `not judged: ships at no phone size`\.$/m);
    assert.match(skill, /A walk and judge takes each touched state's engine tiles; a fix round, a rereview or a verify, those of the cells the fixes touched; a spot check and a sibling, none\./);
    const sentence = skill.match(/^An engine tile costs a tile at its viewport: ([\d,]+) tokens at `([^`]+)`, ([\d,]+) at `([^`]+)`\.$/m);
    assert.ok(sentence, "the budget has no engine tile sentence");
    for (const [tokens, viewport] of [[sentence[1], sentence[2]], [sentence[3], sentence[4]]]) {
      const [width, height] = viewports[viewport];
      assert.equal(Number(tokens.replaceAll(",", "")), Math.ceil(width / 28) * Math.ceil(height / 28), viewport);
    }
    assert.deepEqual([sentence[2], sentence[4]], ["390x844x1,mobile,touch", "1920x1080x0.75"]);
  });

  test("has an engine tile's last wait name text only the loaded state shows, never a label drawn while it loads", () => {
    assert.match(skill, /`--wait` last, for text only the loaded state shows \(a row's name, a count\), never a label the page also draws while it loads/);
  });

  test("judges an engine tile against Chromium's tile of the same state and size, a finding naming its engine", () => {
    const judge = skill.match(/^## Judge\n([\s\S]*?)\n## /m)?.[1] ?? "";
    assert.match(judge, /^- An engine tile is judged against Chromium's tile of the same state and size \(Firefox's 0\.75 scale tile against Chromium's design-width one: the same layout, drawn smaller\), for breakage and drawn differences[^\n]*, not pixels; a finding names its engine\.$/m);
  });

  // The front-end AI smells a run looks for on the page, beside the layout checks. The section
  // holds the copy tells, the element-presence tells and the function-and-states tells, and says
  // that a design document asking for sentence case wins over Vercel's Title Case rule.
  test("judges the front-end AI smells: copy, element presence, function and states, and sentence case", () => {
    const judge = skill.match(/^## Judge\n([\s\S]*?)\n## /m)?.[1] ?? "";
    const smells = [
      [/sentence case/, "sentence case"],
      [/Title Case/, "Title Case"],
      [/"\.\.\."/, 'the "..." for an ellipsis'],
      [/successfully!/, '"successfully!" copy'],
      [/eyebrow/i, "eyebrow labels"],
      [/side stripe/i, "side stripes"],
      [/sparkle/i, "sparkle icons"],
      [/blur/i, "decorative blur"],
      [/placebo|does nothing/i, "placebo controls"],
      [/happy path/i, "a happy path only"],
      [/link to nowhere|links to nowhere/i, "links to nowhere"],
      [/invented/i, "invented data"],
    ];
    for (const [pattern, name] of smells) assert.match(judge, pattern, `the Judge section lacks ${name}`);
    assert.match(judge, /design document[^\n]*\(it overrides[^\n]*Title Case rule\)/i, "it does not say the design document overrides Title Case");
  });

  test("credits the chrome-devtools-mcp skills whose steps it adapts", () => {
    assert.match(skill, /chrome-devtools-mcp 1\.12\.0/);
    assert.match(skill, /a11y-debugging/);
    assert.match(skill, /debug-optimize-lcp/);
    assert.match(skill, /Apache-2\.0/);
  });

  test("credits OneRedOak's design-review agent for the phases of its matrix", () => {
    assert.match(skill, /adapted from OneRedOak's design-review agent \(MIT\)/);
  });
});

// The two rule lists the skill judges against, vendored byte for byte at a pinned upstream commit
// with their licences: each file's SHA-256 is the pinned one, as the rules README records it.
const skillDir = join(toolkit, "skills", "ui-check");
const rulesDir = join(skillDir, "rules");
const pinned = {
  "web-interface-guidelines": {
    repo: "vercel-labs/web-interface-guidelines",
    commit: "434b7f91364665f2f733b310ec54809bf8f37937",
    files: {
      "command.md": "d246b026f4f29b5823a9cc857f9edf3d2507002e055e32040cadeaf3b38e0234",
      LICENSE: "6cd1609c9c12233507cdd2ce0d32e9a721e3c27494951be06b90090deeeb7af2",
    },
  },
  impeccable: {
    repo: "pbakaus/impeccable",
    commit: "637e3adaa1adc72a38bbb80c82e1f200f239ceec",
    files: {
      "antipatterns.json": "af83f4a4e28de728762887aeb8228617f0dce38bc9ebe0b7b7776ea2da69c6d2",
      LICENSE: "02bb8c3b4e70190e3986c0404ad2fd8d639b4f534252d82379cc1b502b6d1812",
      "NOTICE.md": "8c71f64b2cfcfedcb927ae7e3ef2220279f5c516611d3f5487b291add8cc1308",
    },
  },
};
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

// The skill's code lines that name a vendored file, run as the skill writes them with the skill's
// directory in CLAUDE_SKILL_DIR, as Claude Code substitutes it.
const runRuleLine = (needle, fill = {}) => {
  const lines = code.filter((line) => line.includes(needle));
  assert.equal(lines.length, 1, `the skill names one command with ${needle}, not ${lines.length}`);
  const command = Object.entries(fill).reduce((text, [name, value]) => text.replaceAll(`<${name}>`, value), lines[0]);
  return execFileSync("bash", ["-c", command], { encoding: "utf8", env: { ...process.env, CLAUDE_SKILL_DIR: skillDir } });
};

describe("the ui-check rule lists", () => {
  test("sit in the skill's rules directory with their licences and nothing else", () => {
    assert.deepEqual(readdirSync(rulesDir).sort(), ["README.md", "impeccable", "web-interface-guidelines"]);
    for (const [dir, { files }] of Object.entries(pinned)) {
      assert.deepEqual(readdirSync(join(rulesDir, dir)).sort(), Object.keys(files).sort());
    }
  });

  test("are upstream's bytes at the pinned commit, by SHA-256", () => {
    for (const [dir, { files, commit }] of Object.entries(pinned)) {
      for (const [file, hash] of Object.entries(files)) {
        assert.equal(sha256(readFileSync(join(rulesDir, dir, file))), hash, `${dir}/${file} is not upstream's bytes at ${commit}`);
      }
    }
  });

  test("are recorded in the rules README with their repository, commit, hashes and licences", () => {
    const readme = readFileSync(join(rulesDir, "README.md"), "utf8");
    for (const { repo, commit, files } of Object.values(pinned)) {
      for (const part of [repo, commit, ...Object.values(files)]) assert.ok(readme.includes(part), `the rules README lacks ${part}`);
    }
    assert.match(readme, /MIT/);
    assert.match(readme, /Apache-2\.0/);
    assert.match(readme, /^## Bumping a pin$/m);
  });

  test("are named by the skill by files that exist, and nothing in it fetches them", () => {
    for (const [dir, { files }] of Object.entries(pinned)) {
      for (const file of ["command.md", "antipatterns.json"].filter((name) => name in files)) {
        assert.ok(skill.includes("${CLAUDE_SKILL_DIR}/rules/" + dir + "/" + file), `the skill does not name rules/${dir}/${file}`);
      }
    }
    for (const fetcher of [/\bcurl\b/, /\bwget\b/, /\bgh api\b/, /WebFetch/, /https?:\/\//]) {
      assert.doesNotMatch(skill, fetcher, `the skill reaches for ${fetcher}`);
    }
  });

  test("Vercel's rules print from their Rules heading to the Output Format heading", () => {
    const out = runRuleLine("web-interface-guidelines/command.md");
    assert.match(out, /^## Rules$/m);
    assert.match(out, /^### Anti-patterns \(flag these\)$/m);
    assert.match(out, /Never `transition: all`/);
    assert.doesNotMatch(out, /Output Format/, "upstream's own output format would override the skill's record");
  });

  test("Impeccable's registry lists every anti-pattern by id and name, and one description by id", () => {
    const registry = JSON.parse(readFileSync(join(rulesDir, "impeccable", "antipatterns.json"), "utf8"));
    const list = runRuleLine("\\(.id): \\(.name)").trim().split("\n");
    assert.equal(list.length, registry.length);
    assert.ok(list.some((line) => line.startsWith("slop side-tab: ")), "no line for side-tab");
    const description = runRuleLine("select(.id == $id)", { id: "side-tab" }).trim();
    assert.equal(description, registry.find((row) => row.id === "side-tab").description);
  });

  test("are judged on each state and reported by rule, as file:line or the state", () => {
    assert.match(skill, /## Rule lists/);
    assert.match(skill, /`file:line`/);
    assert.match(skill, /Web Interface Guidelines/);
    assert.match(skill, /Impeccable/);
    assert.match(skill, /the design document wins/i);
  });
});

// The fixture site: a sign-in form, and a page with a menu, a dialog, an empty state, a disabled
// control, an element wider than a phone, one small target, a button with no name (the
// accessibility fault) and an error in its console. Every control but the small one is at least
// 48px each way, and the page is taller than a window.
const page = (title, body) => `<!doctype html>
<html lang="en">
<meta name="viewport" content="width=device-width">
<title>${title}</title>
<style>
  body { margin: 0; font: 16px sans-serif; }
  button, a, input { display: block; min-width: 120px; min-height: 48px; box-sizing: border-box; }
  .tiny { min-width: 0; min-height: 0; width: 20px; height: 20px; }
  .wide { width: 600px; height: 40px; background: #ddd; }
  .tall { height: 3000px; }
  #menu:hover { background: rgb(255, 0, 0); }
</style>
<main>${body}</main>
</html>`;
// The pages the keyboard pass runs on: the main page with a link, a field, an opener and a modal
// dialog; 120 links; a fake modal that traps nothing; a button in a shadow root; a box that draws
// the focus ring of the button in it; a button whose focus handler leaves the page.
const keyboardPages = {
  "/keys.html": page("Keys", `<a href="/two.html">Docs</a> <input aria-label="Email"> <button id="o">Order</button> <button style="outline: none">Quiet</button>
    <dialog id="d"><p>Sure?</p><button id="c">Close</button><button>Confirm</button></dialog>
    <script>o.onclick = () => d.showModal(); c.onclick = () => d.close()</script>`),
  "/links.html": page("Links", Array.from({ length: 120 }, (_, i) => `<a href="#l${i}">Link ${i}</a>`).join("\n")),
  "/fake.html": page("Fake", `<button>Open</button>
    <div aria-modal="true" role="dialog" style="position: fixed; top: 0; left: 0; width: 300px; height: 300px; background: #eee"><button>Inside</button></div>
    <button>After</button>`),
  "/shadow.html": page("Shadow", `<div id="h"></div><script>h.attachShadow({ mode: "open" }).innerHTML = "<button>Shadow btn</button>"</script>`),
  "/ring.html": page("Ring", `<style>.box { padding: 8px } .box:focus-within { box-shadow: 0 0 0 3px red }</style>
    <div class="box"><button style="outline: none">Plain</button></div>`),
  // The Conventioner Vendors page's drawer: closed it is aria-hidden="true" and slid off to the right
  // but keeps its box, and Escape closes it again the same way, with focus back on its opener.
  "/drawer.html": page("Drawer", `<button id="o">Open</button><a href="/two.html"><img alt="Home logo" src="data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAACAkQBADs="></a>
    <div id="p" role="dialog" aria-modal="true" aria-hidden="true" style="position: fixed; top: 0; right: 0; width: 300px; height: 300px; background: #eee; transform: translateX(100%)"><button tabindex="-1">Shut</button></div>
    <script>
      const b = p.querySelector("button");
      const shut = () => { p.setAttribute("aria-hidden", "true"); p.style.transform = "translateX(100%)"; b.tabIndex = -1; o.focus() };
      o.onclick = () => { p.setAttribute("aria-hidden", "false"); p.style.transform = "none"; b.tabIndex = 0; b.focus() };
      p.addEventListener("keydown", (e) => { if (e.key === "Escape") shut() });</script>`),
  // A modal that keeps Tab on its one button and closes on Escape, both handled on the panel itself.
  "/trap.html": page("Trap", `<button id="o">Open</button>
    <div id="p" role="dialog" aria-modal="true" hidden><button id="s">Stay</button></div>
    <script>
      o.onclick = () => { p.hidden = false; s.focus() };
      p.addEventListener("keydown", (e) => {
        if (e.key === "Tab") { e.preventDefault(); s.focus() }
        if (e.key === "Escape") { p.hidden = true; o.focus() }
      });</script>`),
  // A link off the left of the window; a button that sends the first Tab after the last control back
  // to the one before it.
  "/odd.html": page("Odd", `<a href="/two.html" style="position: absolute; left: -9999px">Skip</a>
    <button id="b">Back</button> <button id="c">Last</button>
    <script>let sent = false; c.addEventListener("keydown", (e) => { if (e.key === "Tab" && !e.shiftKey && !sent) { sent = true; e.preventDefault(); b.focus() } })</script>`),
  // A link whose name is two blocks, a person and their address.
  "/rows.html": page("Rows", `<a href="/two.html"><div>Ann Lee</div><div>ann@example.test</div></a>`),
  // A button that drops its own focus, so Tab finds no control twice running.
  "/ghost.html": page("Ghost", `<button onfocus="this.blur()">Ghost</button>`),
  "/nav.html": page("Nav",`<button>First</button><button id="n">Leaves</button><script>n.addEventListener("focus", () => location.assign("/two.html"))</script>`),
};
const pages = {
  "/": page("Sign in", `<form onsubmit="event.preventDefault(); location.assign('/home.html')">
    <label>Email <input name="email" type="email"></label>
    <label>Password <input name="password" type="password"></label>
    <button>Sign in</button>
  </form>`),
  "/home.html": page("Home", `<h1>Home</h1>
    <nav aria-label="Tools"><button id="menu" aria-label="Open menu" onclick="document.querySelector('#items').hidden = false">Menu</button></nav>
    <ul id="items" hidden><li><a href="/two.html">Profile</a></li></ul>
    <button id="open-dialog" onclick="document.querySelector('dialog').showModal()">Order</button>
    <dialog><p>Confirm order</p><button onclick="this.closest('dialog').close()">Close</button></dialog>
    <button id="clear" onclick="document.querySelector('#orders').textContent = 'No orders yet'">Clear filters</button>
    <p id="orders">Order 1</p>
    <button disabled>Submit</button>
    <button class="icon"></button>
    <a class="tiny" href="/two.html">?</a>
    <div class="wide"></div>
    <div class="tall"></div>
    <script>console.error("fixture-error: the orders failed to load")</script>`),
  "/two.html": page("Second", "<h1>Second page</h1>"),
  ...keyboardPages,
};

// A PNG's width and height, from its header.
function pngSize(file) {
  const data = readFileSync(file);
  assert.equal(data.toString("latin1", 1, 4), "PNG", `${file} is not a PNG`);
  return [data.readUInt32BE(16), data.readUInt32BE(20)];
}

// The red, green and blue of the pixel at x, y of an 8-bit, non-interlaced PNG, as Chrome writes one.
function pngPixel(file, x, y) {
  const data = readFileSync(file);
  const width = data.readUInt32BE(16);
  const [depth, colour, , , interlace] = data.subarray(24, 29);
  assert.ok(depth === 8 && [2, 6].includes(colour) && interlace === 0, `${file} is a PNG of another kind`);
  const idat = [];
  for (let at = 8; at < data.length; at += 12 + data.readUInt32BE(at)) {
    if (data.toString("latin1", at + 4, at + 8) === "IDAT") idat.push(data.subarray(at + 8, at + 8 + data.readUInt32BE(at)));
  }
  const raw = inflateSync(Buffer.concat(idat));
  const bpp = colour === 6 ? 4 : 3;
  const stride = width * bpp;
  const rows = [];
  for (let row = 0; row <= y; row++) {
    const filter = raw[row * (stride + 1)];
    const line = Buffer.from(raw.subarray(row * (stride + 1) + 1, (row + 1) * (stride + 1)));
    const prior = rows[row - 1] ?? Buffer.alloc(stride);
    for (let i = 0; i < stride; i++) {
      const a = i >= bpp ? line[i - bpp] : 0;
      const b = prior[i];
      const c = i >= bpp ? prior[i - bpp] : 0;
      const p = a + b - c;
      const pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
      const predicted = [0, a, b, (a + b) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? b : c][filter];
      line[i] = (line[i] + predicted) & 255;
    }
    rows.push(line);
  }
  return [...rows[y].subarray(x * bpp, x * bpp + 3)];
}

// The ref of the element with that role and name in a snapshot axi printed.
function ref(output, role, name) {
  const found = output.match(new RegExp(`uid=(\\S+) ${role} "${name}"`));
  assert.ok(found, `no ${role} "${name}" in:\n${output}`);
  return `@${found[1]}`;
}

// A port for the test's bridge, since a named session's own port is hashed from its name into a
// range other sessions on the machine share: a random one from 20000 to 29999, below every default
// ephemeral range (Linux's starts at 32768, macOS's at 49152), so no socket the kernel picks a port
// for can take it between this check and the bridge's bind, checked free by listening on it once.
async function bridgePort() {
  for (let tries = 0; tries < 100; tries++) {
    const port = 20000 + Math.floor(Math.random() * 10000);
    const server = createServer();
    const free = await new Promise((resolve) => {
      server.once("error", () => resolve(false));
      server.listen(port, "127.0.0.1", () => server.close(() => resolve(true)));
    });
    if (free) return port;
  }
  throw new Error("no free port from 20000 to 29999 in 100 tries");
}

// chrome-devtools-axi's refusal when its bridge exits at once because something holds its port.
const portInUse = /^help\[\d+\]: "Port \d+ is already in use\./m;

// What `start`, which runs `chrome-devtools-axi start` under `env`, printed, with the port it took
// in env. A port another socket took after bridgePort's check refuses the bridge's bind: it tries
// another, 3 tries in all.
async function startBridge(env, start) {
  const tried = [];
  for (;;) {
    const port = await bridgePort();
    tried.push(port);
    env.CHROME_DEVTOOLS_AXI_PORT = String(port);
    try {
      return await start();
    } catch (error) {
      if (!portInUse.test(error.message)) throw error;
      if (tried.length === 3) {
        throw new Error(`the axi bridge's ports ${tried.join(", ")} were each already in use:\n${error.message}`);
      }
    }
  }
}

const axiBin = join(repoRoot, "servers", "node_modules", ".bin", "chrome-devtools-axi");
const axiServer = join(repoRoot, "servers", "node_modules", "chrome-devtools-mcp", "build", "src", "bin", "chrome-devtools-mcp.js");

test("the command guard names every variable the pinned client reads, but the headed one", () => {
  const help = execFileSync(axiBin, ["--help"], { encoding: "utf8" });
  const read = "import sys; sys.path.insert(0, sys.argv[1]); import command_rules; print(*command_rules.BROWSER_VARIABLES)";
  const held = execFileSync("python3", ["-I", "-B", "-c", read, join(repoRoot, "bin", "lib")], { encoding: "utf8" });
  assert.deepEqual(
    [...held.trim().split(" "), "CHROME_DEVTOOLS_AXI_HEADED"].sort(),
    [...new Set(help.match(/CHROME_DEVTOOLS_AXI_[A-Z_]+/g))].sort(),
  );
});

describe("every chrome-devtools-axi command ui-check names, run headless on a fixture site", () => {
  const ran = new Set();
  const home = tempDir("axi-home");
  const out = tempDir("axi-out");
  let site, env, started, notReady;

  // A step that needs the bridge: skipped once its start has failed, so a bridge that never
  // started fails the run once, in the test of its start below, not again in every step.
  const step = (name, fn) =>
    test(name, (t) => (notReady ? t.skip("the axi bridge never became ready") : fn(t)));

  // One command, as a session runs it in its own named session: its output, or a failure with it.
  async function axi(...args) {
    ran.add(signature(args));
    try {
      const { stdout } = await promisify(execFile)(axiBin, args, { cwd: out, env, timeout: 120_000 });
      return stdout;
    } catch (error) {
      throw new Error(`chrome-devtools-axi ${args.join(" ")} failed (${error.code ?? error.signal}):\n${error.stdout}${error.stderr}`);
    }
  }
  // One command line of the skill that names the axi client, run as written through bash in the
  // test's session, with the skill's directory in CLAUDE_SKILL_DIR as Claude Code substitutes it, and
  // the run's directory and the state in place of <run> and <state>.
  async function axiLine(needle, state) {
    const lines = code.filter((line) => line.includes(needle));
    assert.equal(lines.length, 1, `the skill names one command with ${needle}, not ${lines.length}`);
    for (const [, rest] of lines[0].matchAll(/(?:^|\s)chrome-devtools-axi\s+(.*)$/g)) ran.add(signature(words(rest)));
    const command = lines[0].replaceAll("chrome-devtools-axi", `"${axiBin}"`).replaceAll("<run>", out).replaceAll("<state>", state);
    const { stdout } = await promisify(execFile)("bash", ["-c", command], { cwd: out, env: { ...env, CLAUDE_SKILL_DIR: skillDir }, timeout: 120_000 });
    return stdout;
  }
  const go = async (path, text) => {
    await axi("eval", skillEval(evalKinds.navigate, { path }));
    await axi("wait", text);
  };

  before(async () => {
    site = await serveFixture(pages);
    env = {
      HOME: home,
      PATH: testPath({ withOp: false }),
      CHROME_DEVTOOLS_AXI_SESSION: `toolkit-test-${process.pid}`,
      CHROME_DEVTOOLS_AXI_MCP_PATH: axiServer,
      CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH: chromePath(),
      CHROME_DEVTOOLS_AXI_CHROME_ARGS: "--use-mock-keychain --password-store=basic",
      CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS: "1",
      CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS: "1",
      // How long the bridge may take to answer its deep health check. axi's default, 30 s, is
      // below what a loaded CI runner needs: a healthy first open there took about 14.5 s, and run
      // 42599355955's ran past 33 s, which axi reported as "the attached CDP target appears to have
      // gone away". 110 s stays under axi()'s 120 s limit, so a slow start ends as axi's own error,
      // never as the command's kill.
      CHROME_DEVTOOLS_AXI_BRIDGE_TIMEOUT_MS: "110000",
    };
    try {
      started = await startBridge(env, () => axi("start"));
    } catch (error) {
      notReady = `the axi bridge never became ready:\n${error.message}`;
    }
  });
  after(async () => {
    await promisify(execFile)(axiBin, ["stop"], { env, timeout: 60_000 }).catch(() => {});
    await site?.close();
  });

  test("starts its bridge on the port it chose, within its readiness deadline", () => {
    if (notReady) assert.fail(notReady);
    assert.match(started, /^status: ready$/m);
    assert.match(started, new RegExp(`^port: ${env.CHROME_DEVTOOLS_AXI_PORT}$`, "m"));
  });

  step("signs in with open, fill and click, each taking its refs from the last output", async () => {
    const form = await axi("open", site.url);
    const email = await axi("fill", ref(form, "textbox", "Email"), "user@example.com");
    const password = await axi("fill", ref(email, "textbox", "Password"), "fixture-password");
    await axi("click", ref(password, "button", "Sign in"));
    assert.match(await axi("wait", "Home"), /^waited: Home$/m);
  });

  step("navigates with eval and wait, with no snapshot", async () => {
    const nav = await axi("eval", skillEval(evalKinds.navigate, { path: "/two.html" }));
    assert.doesNotMatch(nav, /uid=/);
    assert.match(await axi("wait", "Second page"), /^waited: Second page$/m);
    assert.equal(await axi("eval", "location.pathname").then((o) => o.match(/^result: (.*)$/m)[1]), '"\\"/two.html\\""');
    await go("/home.html", "Home");
  });

  step("opens a menu, a dialog and an empty state by selector, each printing a line", async () => {
    for (const [selector, text] of [["#menu", "Profile"], ["#open-dialog", "Confirm order"], ["#clear", "No orders yet"]]) {
      const opened = await axi("eval", skillEval(evalKinds.open, { selector }));
      assert.doesNotMatch(opened, /uid=/);
      assert.match(await axi("wait", text), new RegExp(`^waited: ${text}$`, "m"));
    }
    await go("/home.html", "Home");
  });

  step("captures one element from a snapshot's ref at its own size", async () => {
    await axi("emulate", "--viewport", "1920x1080x1");
    const snapshot = await axi("snapshot");
    assert.match(snapshot, /button "Submit" .*\bdisabled\b/);
    const tile = join(out, "home-menu.png");
    assert.match(await axi("screenshot", tile, "--uid", ref(snapshot, "button", "Open menu")), /^screenshot: /m);
    assert.deepEqual(pngSize(tile), [120, 48]);
  });

  step("captures a viewport tile of the size the skill gives at each of its viewports", async () => {
    for (const [viewport, size] of Object.entries(viewports)) {
      await axi("emulate", "--viewport", viewport);
      const tile = join(out, `home-${size.join("x")}.png`);
      await axi("screenshot", tile);
      assert.deepEqual(pngSize(tile), size, viewport);
      if (viewport === "1920x1080x0.75") {
        assert.match(await axi("eval", "innerWidth"), /^result: "1920"$/m, "the reduced scale changed the layout width");
      }
    }
  });

  step("scrolls a tall state one window at a time", async () => {
    await axi("emulate", "--viewport", "1920x1080x1");
    await go("/home.html", "Home");
    assert.match(await axi("eval", skillEval(evalKinds.scroll)), /^result: "1080"$/m);
    assert.match(await axi("eval", skillEval(evalKinds.scroll)), /^result: "2160"$/m);
  });

  step("the phone probe counts the overflow and the small targets at phone width", async () => {
    await axi("emulate", "--viewport", "390x844x1,mobile,touch");
    await go("/home.html", "Home");
    const result = (await axi("eval", skillEval(evalKinds.probe))).match(/^result: (.*)$/m)[1];
    assert.deepEqual(JSON.parse(JSON.parse(result)), { overflow: 210, small: 1 });
  });

  step("console lists the page's errors", async () => {
    assert.match(await axi("console"), /fixture-error: the orders failed to load/);
  });

  step("Lighthouse's snapshot audit and the skill's jq filter name the fixture's accessibility fault", async () => {
    await axi("emulate", "--viewport", "1920x1080x1");
    await go("/home.html", "Home");
    const reports = join(out, "lighthouse");
    assert.match(await axi("lighthouse", "--mode", "snapshot", "--output-dir", reports), /Accessibility: \d+/);
    const jq = code.map((line) => line.match(/(?:^|\s)jq -r '([^']+)'/)?.[1]).filter((filter) => filter?.includes("accessibility"));
    assert.equal(jq.length, 1, "the skill names one accessibility jq filter");
    const failing = execFileSync("jq", ["-r", jq[0], join(reports, "report.json")], { encoding: "utf8" });
    assert.match(failing, /^button-name: .*\[body > main > button\.icon\]$/m);
    assert.doesNotMatch(failing, /meta-description/, "the filter reads audits outside accessibility");
  });

  // The frame tile of the skill's interaction cells: the nearest container of the control, at its size.
  const geometry = async (selector) => {
    const found = await axi("eval", `() => JSON.stringify((({ x, y, width, height }) => ({ x, y, width, height }))(document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect()))`);
    let value = JSON.parse(found.match(/^result: (.*)$/m)[1]);
    while (typeof value === "string") value = JSON.parse(value);
    return value;
  };

  step("a frame tile after hover has the frame's size and the hover colour at the control's place", async () => {
    await axi("emulate", "--viewport", "1920x1080x1");
    await go("/home.html", "Home");
    const snapshot = await axi("snapshot");
    const hovered = await axi("hover", ref(snapshot, "button", "Open menu"));
    const tile = join(out, "home-menu-hover.png");
    await axi("screenshot", tile, "--uid", ref(hovered, "navigation", "Tools"));
    const [frame, control] = [await geometry("nav"), await geometry("#menu")];
    assert.deepEqual(pngSize(tile), [frame.width, frame.height]);
    const [red, green, blue] = pngPixel(tile, Math.round(control.x - frame.x) + 8, Math.round(control.y - frame.y) + 8);
    assert.ok(red > 240 && green < 20 && blue < 20, `the hover colour is not at the control's place: ${[red, green, blue]}`);
  });

  step("the focus eval leaves the control matching :focus-visible, and its frame tile has the frame's size", async () => {
    await go("/home.html", "Home");
    const snapshot = await axi("snapshot");
    await axi("eval", skillEval(evalKinds.focus, { selector: "#menu" }));
    assert.match(await axi("eval", "document.querySelector('#menu').matches(':focus-visible')"), /^result: (true|"true")$/m);
    await axi("eval", skillEval(evalKinds.blur));
    assert.match(await axi("eval", "document.querySelector('#menu').matches(':focus-visible')"), /^result: (false|"false")$/m);
    await axi("eval", skillEval(evalKinds.focus, { selector: "#menu" }));
    const tile = join(out, "home-menu-focus.png");
    await axi("screenshot", tile, "--uid", ref(snapshot, "navigation", "Tools"));
    const frame = await geometry("nav");
    assert.deepEqual(pngSize(tile), [frame.width, frame.height]);
  });

  step("an emulate reloads the page only between a desktop size and a touch one", async () => {
    await go("/home.html", "Home");
    await axi("emulate", "--viewport", "1920x1080x1");
    await axi("eval", "window.__k = 1");
    await axi("emulate", "--viewport", "1440x900x1");
    assert.match(await axi("eval", "String(window.__k)"), /^result: "\\"1\\""$/m, "a desktop to desktop emulate reloaded the page");
    await axi("emulate", "--viewport", "768x1024x1,mobile,touch");
    assert.match(await axi("eval", "String(window.__k)"), /^result: "\\"undefined\\""$/m, "a desktop to touch emulate kept the page");
  });

  step("an emulate that names Offline at the size already set keeps the page and its width, and the next plain emulate brings the page back online", async () => {
    await go("/home.html", "Home");
    await axi("emulate", "--viewport", "768x1024x1,mobile,touch");
    await axi("emulate", "--viewport", "768x1024x1,mobile,touch", "--network", "Offline");
    assert.match(await axi("eval", "location.pathname"), /^result: "\\"\/home\.html\\""$/m);
    assert.match(await axi("eval", "innerWidth"), /^result: "768"$/m);
    assert.match(await axi("eval", "String(navigator.onLine)"), /^result: "\\"false\\""$/m);
    await axi("emulate", "--viewport", "1920x1080x1");
    assert.match(await axi("eval", "innerWidth"), /^result: "1920"$/m);
    assert.match(await axi("eval", "String(navigator.onLine)"), /^result: "\\"true\\""$/m);
  });

  // The keyboard pass, as the skill runs it, on a page and its end lines.
  const keys = async (path, text) => {
    await go(path, text);
    return axiLine("keyboard-pass.js", "keys");
  };
  const stop = /^\d+\. \S+ ".*" \d+x\d+ at -?\d+,-?\d+ look: \S.*$/;

  step("the keyboard pass prints each focus stop of the main page in Tab order, and ends closed", async () => {
    const lines = (await keys("/keys.html", "Docs")).trim().split("\n");
    assert.equal(lines.length, 5, lines.join("\n"));
    assert.match(lines[0], /^1\. a "Docs" /);
    assert.match(lines[1], /^2\. input\[text\] "Email" /);
    assert.match(lines[2], /^3\. button "Order" /);
    assert.match(lines[3], /^4\. button "Quiet" \d+x\d+ at -?\d+,-?\d+ look: none$/);
    for (const line of lines.slice(0, 3)) assert.match(line, stop);
    assert.match(lines[0], /look: self:outline/);
    assert.equal(lines[4], "stops: 4, closed");
    assert.equal(readFileSync(join(out, "keys-keys.txt"), "utf8"), `${lines.join("\n")}\n`);
  });

  step("on the open dialog it prints only the stops inside it, wraps at its last control, and Escape returns focus to the opener", async () => {
    await go("/keys.html", "Docs");
    await axi("eval", skillEval(evalKinds.open, { selector: "#o" }));
    const lines = (await axiLine("keyboard-pass.js", "keys")).trim().split("\n");
    assert.deepEqual(lines.map((line) => line.replace(/^\d+\. (\S+ ".*?") .*/, "$1")), [
      'button "Close"', 'button "Confirm"', "stops: 2, closed", 'escape: closed, focus on button "Order"',
    ]);
    assert.match(await axi("eval", "String(document.querySelector('#d').open)"), /^result: "\\"false\\""$/m);
  });

  step("the keyboard pass ends open at 100 stops on a page of 120 links", async () => {
    const lines = (await keys("/links.html", "Link 0")).trim().split("\n");
    assert.equal(lines.length, 101);
    assert.equal(lines.at(-1), "stops: 100, open");
  });

  step("the keyboard pass marks the stops outside a fake modal", async () => {
    const lines = (await keys("/fake.html", "Inside")).trim().split("\n");
    assert.match(lines[0], /^1\. button "Inside" /);
    assert.doesNotMatch(lines[0], /outside/);
    assert.match(lines[1], /^2\. button "After" .* outside$/);
  });

  step("the keyboard pass takes a closed aria-hidden modal for no modal, and names a link by its image's alt", async () => {
    const lines = (await keys("/drawer.html", "Open")).trim().split("\n");
    assert.deepEqual(lines.map((line) => line.replace(/^\d+\. (\S+ ".*?") .*/, "$1")), ['button "Open"', 'a "Home logo"', "stops: 2, closed"]);
    assert.doesNotMatch(lines.join("\n"), /outside/);
  });

  step("the keyboard pass reads the escape of a drawer that closes by aria-hidden as closed", async () => {
    await go("/drawer.html", "Open");
    await axi("eval", skillEval(evalKinds.open, { selector: "#o" }));
    const lines = (await axiLine("keyboard-pass.js", "keys")).trim().split("\n");
    // The fixture has no focus trap, so the pass leaves the drawer after Shut and marks those stops outside.
    assert.match(lines[0], /^1\. button "Shut" /);
    assert.doesNotMatch(lines[0], /outside/);
    assert.match(lines[1], /^2\. button "Open" .* outside$/);
    assert.deepEqual(lines.slice(-2), ["stops: 3, closed", 'escape: closed, focus on button "Open"']);
  });

  step("the keyboard pass flags a stop off the window as hidden and a stop reached twice as repeat", async () => {
    const lines = (await keys("/odd.html", "Back")).trim().split("\n");
    assert.deepEqual(lines.map((line) => line.replace(/^\d+\. (\S+ ".*?") .*?( hidden| repeat)?$/, "$1$2")), [
      'a "Skip" hidden', 'button "Back"', 'button "Last"', 'button "Back" repeat', 'button "Last" repeat', "stops: 5, closed",
    ]);
  });

  step("the keyboard pass names a link of two blocks with a space between them", async () => {
    assert.match(await keys("/rows.html", "Ann"), /^1\. a "Ann Lee ann@example\.test" /m);
  });

  step("the keyboard pass ends lost when two presses in a row leave focus on no control", async () => {
    const lines = (await keys("/ghost.html", "Ghost")).trim().split("\n");
    assert.match(lines.at(-1), /^stops: \d+, lost$/, lines.join("\n"));
  });

  step("the keyboard pass leaves focus where Tab left it, so a modal that closes on Escape in its own handler closes", async () => {
    await go("/trap.html", "Open");
    await axi("eval", skillEval(evalKinds.open, { selector: "#o" }));
    const lines = (await axiLine("keyboard-pass.js", "keys")).trim().split("\n");
    assert.deepEqual(lines.map((line) => line.replace(/^\d+\. (\S+ ".*?") .*/, "$1")), [
      'button "Stay"', "stops: 1, closed", 'escape: closed, focus on button "Open"',
    ]);
  });

  step("the keyboard pass names a button in a shadow root", async () => {
    assert.match(await keys("/shadow.html", "Shadow"), /^1\. button "Shadow btn" /m);
  });

  step("the keyboard pass finds the ring a box around the button draws", async () => {
    assert.match(await keys("/ring.html", "Ring"), /^1\. button "Plain" .* look: up1:box-shadow$/m);
  });

  step("the keyboard pass ends in an error, after the stops taken, when a focus handler leaves the page", async () => {
    const lines = (await keys("/nav.html", "First")).trim().split("\n");
    assert.match(lines[0], /^1\. button "First" /);
    assert.match(lines.at(-1), /^stops: 1, error: /);
  });

  step("a throttled trace keeps the design width and gives the LCP breakdown", async () => {
    await go("/home.html", "Home");
    assert.match(await axi("emulate", "--viewport", "1920x1080x1", "--network", "Slow 4G", "--cpu", "4"), /networkConditions: Slow 4G/);
    assert.match(await axi("eval", "innerWidth"), /^result: "1920"$/m);
    assert.match(await axi("perf-start", "--no-auto-stop"), /^trace: started$/m);
    await axi("wait", "Home");
    const trace = await axi("perf-stop");
    assert.match(trace, /insight name: LCPBreakdown/);
    const set = trace.match(/insight set id: (\S+)/)[1];
    assert.match(await axi("perf-insight", set, "LCPBreakdown"), /## Insight Title: LCP breakdown/);
  });

  step("stop ends the session's bridge and its browser", async () => {
    const { pid } = JSON.parse(readFileSync(join(home, ".chrome-devtools-axi", "sessions", env.CHROME_DEVTOOLS_AXI_SESSION, "bridge.pid"), "utf8"));
    assert.match(await axi("stop"), /^status: stopped$/m);
    assert.throws(() => process.kill(pid, 0), "the bridge still runs");
  });

  step("the skill names no command or flag the test has not run", () => {
    const missing = [...new Set(invocations.map(signature))].filter((s) => !ran.has(s));
    assert.deepEqual(missing, []);
  });
});

// A planner's session on a Mac, as tests/confine-seatbelt.bats makes one: the real confine-session's
// directory, with confine-seams.py and a stand-in sandbox-exec that confines nothing. Chrome is this
// machine's behind a script that does what a Mac's kernel makes Chrome do there: inside the stand-in
// (which leaves `held`) it exits 1 unless it was told to start no sandbox of its own.
describe("chrome-devtools-axi in a planner's session on a Mac", () => {
  const callerArgs = ["--no-sandbox-lookalike", "--caller-arg"]; // Chrome ignores a switch it does not know
  let site;
  before(async () => {
    site = await serveFixture(pages);
  });
  after(() => site?.close());

  async function planner(t, { confined }) {
    const box = realpathSync(tempDir("mac"));
    const path = (name) => join(box, name);
    const home = path("home");
    const confine = join(home, ".config", "agent-team", "confine");
    const dir = join(confine, "T7", "session.test");
    const session = `toolkit-mac-${process.pid}-${confined ? "on" : "off"}`;
    for (const name of ["home/.config/agent-team/confine", "home/.claude/jobs/0badc0de/tmp", "records/tasks/T7/ui", "wt", "git", "lib"]) {
      mkdirSync(path(name), { recursive: true });
    }
    if (confined) writeFileSync(join(confine, "seatbelt-on"), "");
    for (const name of ["confine-session", "confine-shell", "confine-writes", "temp-files.sh"]) {
      symlinkSync(join(repoRoot, "bin", "lib", name), path(`lib/${name}`));
    }
    copyFileSync(join(repoRoot, "tests", "helpers", "confine-seams.py"), path("lib/confine.py"));
    writeFileSync(path("sandbox-exec"), `#!/bin/sh
shift 2
: >'${path("held")}'
export CONFINE_TEST_SANDBOXED=1
exec "$@"
`, { mode: 0o755 });
    writeFileSync(path("chrome"), `#!/bin/sh
printf '%s\\n' "$@" >'${path("chrome-args")}'
if [ -e '${path("held")}' ]; then
  case " $* " in
    *' --no-sandbox '*) ;;
    *) echo 'sandbox initialization failed: Operation not permitted' >&2; exit 1 ;;
  esac
fi
exec '${chromePath()}' "$@"
`, { mode: 0o755 });
    const env = {
      HOME: home,
      PATH: `${tools}:${testPath({ withOp: false })}`,
      CONFINE_REAL: join(repoRoot, "bin", "lib", "confine.py"),
      CONFINE_TEST_SEATBELT: path("sandbox-exec"),
      CHROME_DEVTOOLS_AXI_SESSION: session,
      CHROME_DEVTOOLS_AXI_MCP_PATH: join(dir, "chrome-devtools-mcp.mjs"),
      CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH: path("chrome"),
      CHROME_DEVTOOLS_AXI_CHROME_ARGS: ["--use-mock-keychain", "--password-store=basic", ...callerArgs].join(" "),
      CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS: "1",
      CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS: "1",
      CHROME_DEVTOOLS_AXI_BRIDGE_TIMEOUT_MS: "110000",
    };
    const write = ["write", "--dir", dir, "--task", "T7", "--worktree", path("wt"), "--git-dir", path("git"), "--team-home", path("records"),
      "--home", home, "--session-tmp", path("stmp"), "--role", "planner", "--axi-session", session, "--ui", path("records/tasks/T7/ui"), "--chrome-mcp", axiServer];
    execFileSync(path("lib/confine-session"), write, { env, encoding: "utf8" });
    execFileSync(path("lib/confine-session"), ["job", "--dir", dir, "--session-id", "0badc0de"], { env, encoding: "utf8" });
    // A Bash call of the session's, which Claude Code runs as <shell> -c "<command>".
    const call = async (...args) => {
      const line = [axiBin, ...args].map((word) => `'${word}'`).join(" ");
      try {
        return (await promisify(execFile)(join(dir, "bash"), ["-c", line], { cwd: path("wt"), env, timeout: 120_000 })).stdout;
      } catch (error) {
        throw new Error(`chrome-devtools-axi ${args.join(" ")} failed (${error.code ?? error.signal}):\n${error.stdout}${error.stderr}`);
      }
    };
    t.after(() => call("stop").catch(() => {}));
    await startBridge(env, () => call("start"));
    const opened = await call("open", `${site.url}two.html`);
    return { opened, held: existsSync(path("held")), args: readFileSync(path("chrome-args"), "utf8").split("\n") };
  }

  test("opens a page inside the Seatbelt confinement, its Chrome started with no sandbox of its own", async (t) => {
    const { opened, held, args } = await planner(t, { confined: true });
    assert.ok(held, "no command of the session reached sandbox-exec");
    assert.match(opened, /heading "Second page"/);
    const expected = [...callerArgs, "--no-sandbox"];
    assert.deepEqual(args.filter((arg) => expected.includes(arg)), expected);
  });

  test("opens a page with the switch off, its Chrome in its own sandbox", async (t) => {
    const { opened, held, args } = await planner(t, { confined: false });
    assert.ok(!held, "a command of the session reached sandbox-exec");
    assert.match(opened, /heading "Second page"/);
    assert.deepEqual(args.filter((arg) => [...callerArgs, "--no-sandbox"].includes(arg)), callerArgs);
  });
});
