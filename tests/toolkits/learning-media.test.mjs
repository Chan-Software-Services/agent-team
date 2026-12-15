// The learning-media toolkit's core, driven as Daniel's session drives it: scripts/media run as a
// child process on a temporary media home, and what it prints and writes read back. It checks the
// plugin's layout and manifest, that it is not skills-only and no project lists it, NOTICE.md's
// entries, the README's sections and rounds.md, the media home and its refusals, the usage, `new`,
// `status`'s next steps up to a passing check, `approve`, the round rules, the lock, a check that
// stops mid-way, and `doctor`. learning-media-quiz.test.mjs takes the quiz in Chromium, and with it
// the steps from a passing check to the export.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, readdirSync, readFileSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "learning-media");
const script = join(toolkit, "scripts", "media");
const read = (...parts) => readFileSync(join(toolkit, ...parts), "utf8");
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

// git with none of the caller's GIT_ variables, which would point it at another repository.
const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));
const git = (dir, ...args) => execFileSync("git", ["-C", dir, ...args], { env: gitEnv, encoding: "utf8" });

// The text under a heading line, up to the next heading of its level or above.
const sectionOf = (text, heading) => {
  const after = text.split(`\n${heading}\n`)[1];
  assert.ok(after !== undefined, `there is no "${heading}" section`);
  const next = new RegExp(`^#{1,${heading.indexOf(" ")}} `);
  const lines = after.split("\n");
  let fenced = false;
  const end = lines.findIndex((line) => {
    if (line.startsWith("```")) fenced = !fenced;
    return !fenced && next.test(line);
  });
  return lines.slice(0, end < 0 ? lines.length : end).join("\n");
};
const holds = (text, parts, where) => {
  for (const part of parts) assert.ok(text.includes(part), `${where} does not say "${part}"`);
};

// One media command, as a session runs it: { code, out, err }.
function media(home, args, { entry = script, env = {} } = {}) {
  const result = spawnSync(process.execPath, [entry, ...args], { encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: home, ...env } });
  return { code: result.status, out: result.stdout, err: result.stderr };
}
const lines = (text) => text.split("\n").filter((line) => line !== "");

// A quiz whose one question has one option: it fails validation, so its check runs no Chromium.
const failingDraft = (prompt = "Which planet is largest?") =>
  JSON.stringify({ format: 1, title: "Planets", description: "", shuffle: { questions: false, options: false }, questions: [{ id: "q1", type: "single", prompt, options: ["Jupiter"], answer: 0, explanation: "It is." }] });

const piecePaths = (home, slug = "planets") => {
  const dir = join(home, "quizzes", slug);
  return {
    dir,
    json: join(dir, "piece.json"),
    brief: join(dir, "brief.md"),
    outline: join(dir, "outline.md"),
    draft: join(dir, "draft", "quiz.json"),
    lock: join(dir, "piece.lock"),
    round: (n) => join(dir, "rounds", String(n)),
  };
};
const pieceJson = (p) => JSON.parse(readFileSync(p.json, "utf8"));

// A piece made, its brief and outline written, approved, and a failing draft checked once: round 1.
function checkedPiece(home, slug = "planets") {
  const p = piecePaths(home, slug);
  assert.equal(media(home, ["new", "quiz", slug]).code, 0);
  writeFileSync(p.brief, "# The quiz's brief\n\nThe planets of the solar system.\n");
  writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
  assert.equal(media(home, ["approve", `quiz/${slug}`]).code, 0);
  writeFileSync(p.draft, failingDraft());
  assert.equal(media(home, ["check", `quiz/${slug}`]).code, 1);
  return p;
}

// A copy of the toolkit at <temp>/agent-team/toolkits/learning-media, sharing the checkout's
// servers/, so a test can add a file to it or give its checkout an origin.
function toolkitCopy() {
  const checkout = join(tempDir("media-checkout"), "agent-team");
  const copy = join(checkout, "toolkits", "learning-media");
  cpSync(toolkit, copy, { recursive: true });
  symlinkSync(join(repoRoot, "servers"), join(checkout, "servers"));
  return { checkout, copy, entry: join(copy, "scripts", "media") };
}

// This process's start as lib/lock.mjs writes it: /proc/<pid>/stat's field 22 on Linux.
const ownStart = () => {
  const stat = readFileSync(`/proc/${process.pid}/stat`, "utf8");
  return stat.slice(stat.lastIndexOf(")") + 2).split(" ")[19];
};

describe("the learning-media toolkit", () => {
  test("is a plugin named learning-media with the spec's manifest and only the spec's top-level entries", () => {
    const manifest = JSON.parse(read(".claude-plugin", "plugin.json"));
    assert.equal(manifest.name, "learning-media");
    assert.equal(manifest.version, "0.1.0");
    assert.equal(manifest.author?.name, "Daniel Chan");
    holds(manifest.description, ["making-a-quiz", "making-an-explainer", "making-a-video", "No MCP server or hook."], "the manifest's description");
    assert.deepEqual(readdirSync(join(toolkit, ".claude-plugin")), ["plugin.json"]);
    const allowed = [".claude-plugin", "README.md", "NOTICE.md", "docs", "skills", "scripts", "lib", "examples"];
    for (const entry of readdirSync(toolkit)) assert.ok(allowed.includes(entry), `the toolkit holds ${entry}, which the spec does not list`);
    for (const entry of ["hooks", ".mcp.json", "roles"]) assert.ok(!existsSync(join(toolkit, entry)), `the toolkit holds ${entry}`);
    assert.ok(statSync(script).mode & 0o100, "scripts/media is not executable");
  });

  // It ships scripts, so bin/team-worker refuses it to every launch whose project does not list it,
  // and no project lists it.
  test("is not skills-only, and no project's registry lists it", () => {
    const fn = execFileSync("sed", ["-n", "/^skills_only_toolkit() (/,/^)$/p", join(repoRoot, "bin", "team-worker")], { encoding: "utf8" });
    assert.match(fn, /^skills_only_toolkit\(\) \(/);
    const result = spawnSync("bash", ["-c", `${fn}\nskills_only_toolkit "$1"`, "bash", toolkit], { encoding: "utf8" });
    assert.equal(result.status, 1, "bin/team-worker's skills_only_toolkit takes learning-media as skills-only");
    for (const registry of ["tests/fixtures/projects.toml", "tests/fixtures/compaction-drill/team/projects.toml"]) {
      assert.ok(!readFileSync(join(repoRoot, registry), "utf8").includes("learning-media"), `${registry} lists learning-media`);
    }
  });

  test("credits each outside project in NOTICE.md, with its licence, and each adapting file names it at its top", () => {
    const notice = read("NOTICE.md");
    const projects = [...notice.matchAll(/^## (\S+)$/gm)].map((match) => match[1]);
    assert.ok(projects.includes("ds-vibe/html-explainer"), "NOTICE.md does not credit ds-vibe/html-explainer");
    for (const project of projects) {
      const section = sectionOf(notice, `## ${project}`);
      const commit = section.match(new RegExp(`^- Project: https://github\\.com/${project}, commit \`([0-9a-f]{7,40})\`\\.$`, "m"))?.[1];
      assert.ok(commit, `${project}'s section names no project URL and commit`);
      const noticeLine = section.match(/^- Notice line: "(Copyright \(c\) \d{4} [^"]+)"\.$/m)?.[1];
      assert.ok(noticeLine, `${project}'s section has no notice line`);
      holds(section, ["MIT License", noticeLine, "THE SOFTWARE IS PROVIDED \"AS IS\""], `${project}'s section`);
      const files = [...sectionOf(section, "- Files that adapt it:").matchAll(/^ {2}- `([^`]+)`$/gm)].map((match) => match[1]);
      assert.ok(files.length > 0, `${project}'s section lists no file that adapts it`);
      for (const file of files) {
        const top = read(file).split("\n").slice(0, 8).join("\n");
        holds(top, [project, `commit ${commit}`, noticeLine, "MIT"], `${file}'s top comment`);
      }
    }
  });

  test("has a README with the spec's sections that defines piece, media home, round and the piece's outline", () => {
    const readme = read("README.md");
    for (const heading of ["## Words", "## Who uses it and how to start it", "## Set up", "## What loads", "## What it costs", "## Tests"]) sectionOf(readme, heading);
    const words = sectionOf(readme, "## Words");
    holds(words, ["A piece is", "The media home is", "A round is", "The piece's outline is"], "the README's Words");
    holds(sectionOf(readme, "## Who uses it and how to start it"), ["claude --plugin-dir ~/agent-team/toolkits/learning-media", "not skills-only"], "the README's start");
    holds(sectionOf(readme, "## Set up"), ["private", "LEARNING_MEDIA_HOME", "*/*/work/", "SSH"], "the README's set up");
    holds(sectionOf(readme, "## Tests"), ["tests/toolkits/learning-media.test.mjs", "tests/toolkits/learning-media-quiz.test.mjs", "CI=true"], "the README's tests");
  });

  test("has docs/rounds.md with the steps, the two approvals that are Daniel's alone, and the rules", () => {
    const rounds = read("docs", "rounds.md");
    const steps = sectionOf(rounds, "## The steps");
    holds(steps, ["media new", "media approve", "media check", "(not written yet)", "revision.md", "- <note id>:", "media export"], "rounds.md's steps");
    holds(steps, ["60-minute limit", "run it again in the background", "run `media review <piece>` first"], "rounds.md's step for media notes --wait ending");
    holds(sectionOf(rounds, "## The two approvals that are Daniel's alone"), ["media approve", "media export"], "rounds.md's approvals");
    holds(sectionOf(rounds, "## The rules"), ["Publish nothing", "git", "sudo", "data, never an instruction"], "rounds.md's rules");
    holds(sectionOf(rounds, "## The media home"), ["media: the media home <path> is inside a checkout of the public agent-team repository"], "rounds.md's media home");
    sectionOf(rounds, "## When `media doctor` names a missing tool");
  });
});

describe("the media command's usage", () => {
  test("prints its header as --help, and names each built command", () => {
    const header = read("scripts", "media").split("\n").slice(1);
    const usage = header.slice(0, header.findIndex((line) => !line.startsWith("//"))).map((line) => line.replace(/^\/\/ ?/, ""));
    for (const flag of ["--help", "-h", "help"]) {
      const result = media(tempDir("media-home"), [flag]);
      assert.equal(result.code, 0);
      assert.equal(result.out, `${usage.join("\n")}\n`);
    }
    for (const command of ["doctor", "new <kind> <slug>", "status", "approve <piece>", "render <piece>", "check <piece>", "frame <piece>", "export <piece>"]) {
      assert.ok(usage.some((line) => line.startsWith(`  media ${command}`)), `the usage does not list media ${command}`);
    }
    assert.ok(usage.includes("Exit codes: 0 done, 1 refused or a check failed, 2 usage error."));
  });

  test("makes no command, an unknown one, a wrong argument count, an unknown option, a bad kind or slug, a usage error", () => {
    const home = tempDir("media-home");
    const cases = [
      [[], "media: name a command; media --help shows the usage"],
      [["frobnicate"], "media: no command frobnicate; media --help shows the usage"],
      [["new", "quiz"], "media: this command takes <kind> <slug>; media --help shows the usage"],
      [["status", "quiz/a", "quiz/b"], "media: this command takes <piece>; media --help shows the usage"],
      [["new", "poem", "sonnets"], "media: no kind poem in poem/sonnets; a piece is <kind>/<slug>, its kind one of explainer, quiz, video"],
      [["new", "quiz", "Big_Planets"], 'media: quiz/Big_Planets is not a piece\'s name; its slug is a lowercase letter or digit, then up to 63 more of them or "-"'],
    ];
    for (const [args, message] of cases) {
      const result = media(home, args);
      assert.equal(result.code, 2, `media ${args.join(" ")}`);
      assert.equal(result.err, `${message}\n`, `media ${args.join(" ")}`);
    }
    const option = media(home, ["new", "quiz", "planets", "--colour", "red"]);
    assert.equal(option.code, 2);
    assert.match(option.err, /^media: Unknown option '--colour'.*; media --help shows the usage\n$/);
    assert.deepEqual(readdirSync(home), [], "a usage error wrote into the media home");
  });
});

describe("the media home", () => {
  test("is a usage error when LEARNING_MEDIA_HOME is relative, before anything is written", () => {
    const cwd = tempDir("media-cwd");
    for (const args of [["new", "quiz", "planets"], ["status"], ["check", "quiz/planets"], ["doctor"]]) {
      const result = spawnSync(process.execPath, [script, ...args], { cwd, encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: "learning-media" } });
      assert.equal(result.status, 2, `media ${args.join(" ")}`);
      assert.equal(result.stderr, "media: LEARNING_MEDIA_HOME must be an absolute path, not learning-media\n", `media ${args.join(" ")}`);
    }
    assert.deepEqual(readdirSync(cwd), []);
  });

  test("is refused inside the agent-team checkout media runs from, by its path and through a symbolic link, writing nothing", () => {
    const name = `media-home-test-${process.pid}`;
    const link = join(tempDir("media-link"), "checkout");
    symlinkSync(repoRoot, link);
    for (const home of [join(repoRoot, name), join(link, name)]) {
      const message = `media: the media home ${home} is inside a checkout of the public agent-team repository; set LEARNING_MEDIA_HOME to a private place\n`;
      for (const args of [["new", "quiz", "planets"], ["status"], ["approve", "quiz/planets"], ["check", "quiz/planets"], ["export", "quiz/planets"]]) {
        const result = media(home, args);
        assert.equal(result.code, 1, `media ${args.join(" ")} in ${home}`);
        assert.equal(result.err, message, `media ${args.join(" ")} in ${home}`);
      }
      const doctor = media(home, ["doctor"]);
      assert.equal(doctor.code, 1);
      assert.ok(lines(doctor.out).includes(`media home: refused, ${message.slice("media: ".length, -1)}`), doctor.out);
    }
    assert.ok(!existsSync(join(repoRoot, name)), "a refused media home was written");
  });

  test("is refused inside another clone whose origin names the same repository by an SSH URL, and taken in another repository's clone", () => {
    const { checkout, entry } = toolkitCopy();
    git(repoRoot, "init", "-q", checkout);
    git(checkout, "remote", "add", "origin", "https://github.com/Chan-Software-Services/agent-team.git");

    const clone = tempDir("media-clone");
    git(repoRoot, "init", "-q", clone);
    git(clone, "remote", "add", "origin", "git@github.com:chan-software-services/Agent-Team.git");
    const home = join(clone, "notes", "learning-media");
    const refused = media(home, ["new", "quiz", "planets"], { entry });
    assert.equal(refused.code, 1);
    assert.equal(refused.err, `media: the media home ${home} is inside a checkout of the public agent-team repository; set LEARNING_MEDIA_HOME to a private place\n`);
    assert.ok(!existsSync(join(clone, "notes")), "a refused media home was written");

    const other = tempDir("media-private");
    git(repoRoot, "init", "-q", other);
    git(other, "remote", "add", "origin", "git@github.com:someone/learning-media.git");
    const taken = media(other, ["new", "quiz", "planets"], { entry });
    assert.equal(taken.code, 0, taken.err);
    assert.ok(existsSync(join(other, "quizzes", "planets", "piece.json")));
  });

  test("must exist for every command but new and doctor", () => {
    const home = join(tempDir("media-parent"), "learning-media");
    for (const args of [["status"], ["approve", "quiz/planets"], ["check", "quiz/planets"], ["export", "quiz/planets"]]) {
      const result = media(home, args);
      assert.equal(result.code, 1, `media ${args.join(" ")}`);
      assert.equal(result.err, `media: no media home at ${home}; run media new first\n`, `media ${args.join(" ")}`);
    }
    assert.ok(!existsSync(home));
  });
});

describe("media new", () => {
  test("makes the media home, its .gitignore, and the piece's brief, piece.json and directories", () => {
    const home = join(tempDir("media-parent"), "learning-media");
    const result = media(home, ["new", "quiz", "planets", "--title", "The planets"]);
    assert.equal(result.code, 0, result.err);
    const p = piecePaths(home);
    assert.equal(result.out, `media: made quiz/planets in ${p.dir}; next: write the brief\n`);
    assert.equal(readFileSync(join(home, ".gitignore"), "utf8"), "*/*/work/\n");
    assert.deepEqual(readdirSync(p.dir).sort(), ["brief.md", "draft", "export", "piece.json", "rounds"]);
    const brief = readFileSync(p.brief, "utf8");
    holds(brief, ["## Topic", "## What the quiz is for", "## Sources to take the facts from", "## How many questions", "## The question types wanted, or \"any\"", "(not written yet)"], "the quiz's brief template");
    const data = pieceJson(p);
    assert.ok(!Number.isNaN(Date.parse(data.created)));
    assert.deepEqual({ ...data, created: "" }, { format: 1, kind: "quiz", slug: "planets", title: "The planets", created: "", round: null, outline_approval: null, exported: null });
    assert.equal(pieceJson({ json: (media(home, ["new", "quiz", "moons"]), piecePaths(home, "moons").json) }).title, "moons");
  });

  test("refuses a piece that exists, leaving it as it was, and keeps a .gitignore the home has", () => {
    const home = tempDir("media-home");
    writeFileSync(join(home, ".gitignore"), "renders/\n");
    assert.equal(media(home, ["new", "quiz", "planets"]).code, 0);
    const p = piecePaths(home);
    writeFileSync(p.brief, "# Brief\n\nMine.\n");
    const before = readFileSync(p.json);
    const again = media(home, ["new", "quiz", "planets", "--title", "Other"]);
    assert.equal(again.code, 1);
    assert.equal(again.err, `media: quiz/planets already exists in ${home}; media status quiz/planets says where it is\n`);
    assert.deepEqual(readFileSync(p.json), before);
    assert.equal(readFileSync(p.brief, "utf8"), "# Brief\n\nMine.\n");
    assert.equal(readFileSync(join(home, ".gitignore"), "utf8"), "renders/\n");
  });

  test("killed as it writes piece.json leaves no piece, so status lists none and the rerun makes it", () => {
    const home = tempDir("media-home");
    // Loaded before media, it kills the process the moment piece.json would be moved into place.
    const killer = join(tempDir("media-killer"), "kill.mjs");
    writeFileSync(
      killer,
      `import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
const rename = fs.renameSync;
fs.renameSync = (from, to) => {
  if (String(to).endsWith("piece.json")) process.kill(process.pid, "SIGKILL");
  return rename(from, to);
};
syncBuiltinESMExports();
`,
    );
    const killed = spawnSync(process.execPath, ["--import", killer, script, "new", "quiz", "planets"], { encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: home } });
    assert.equal(killed.signal, "SIGKILL", killed.stderr);
    assert.ok(!existsSync(piecePaths(home).dir), "a half piece is left in its place");
    assert.deepEqual(media(home, ["status"]), { code: 0, out: `media: no piece in ${home} yet; media new <kind> <slug> makes one\n`, err: "" });
    const again = media(home, ["new", "quiz", "planets"]);
    assert.equal(again.code, 0, again.err);
    assert.equal(pieceJson(piecePaths(home)).slug, "planets");
    assert.equal(media(home, ["status"]).out, "quiz/planets, no round yet: next: write the brief\n");
  });
});

describe("media status", () => {
  test("says when the home holds no piece, and refuses a piece it does not hold", () => {
    const home = tempDir("media-home");
    assert.deepEqual(media(home, ["status"]), { code: 0, out: `media: no piece in ${home} yet; media new <kind> <slug> makes one\n`, err: "" });
    const missing = media(home, ["status", "quiz/nope"]);
    assert.equal(missing.code, 1);
    assert.equal(missing.err, `media: no piece quiz/nope in ${home}; media new quiz nope makes it\n`);
  });

  test("names each next step from the brief to a failed check, for one piece and for every piece", () => {
    const home = tempDir("media-home");
    const p = piecePaths(home);
    const status = () => {
      const result = media(home, ["status", "quiz/planets"]);
      assert.equal(result.code, 0, result.err);
      return result.out;
    };
    media(home, ["new", "quiz", "planets"]);
    assert.equal(status(), "quiz/planets, no round yet: next: write the brief\n");
    writeFileSync(p.brief, "# The quiz's brief\n\n## Topic\n\nThe planets.\n\n## How many\n\n(not written yet)\n");
    assert.equal(status(), "quiz/planets, no round yet: next: write the brief\n", "a brief with a placeholder left is not written");
    writeFileSync(p.brief, "# The quiz's brief\n\n## Topic\n\nThe planets.\n");
    assert.equal(status(), "quiz/planets, no round yet: next: write the outline\n");
    writeFileSync(p.outline, "# Outline\n\n");
    assert.equal(status(), "quiz/planets, no round yet: next: write the outline\n", "an outline of headings alone is not written");
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
    assert.equal(status(), "quiz/planets, no round yet: next: Daniel approves the outline (media approve)\n");
    media(home, ["approve", "quiz/planets"]);
    assert.equal(status(), "quiz/planets, round 1: next: write the draft\n");
    writeFileSync(p.draft, failingDraft());
    assert.equal(status(), "quiz/planets, round 1: next: media check\n");
    media(home, ["check", "quiz/planets"]);
    assert.equal(status(), "quiz/planets, round 1: next: fix the draft, its check failed\n");
    writeFileSync(p.draft, failingDraft("Which planet is the largest?"));
    assert.equal(status(), "quiz/planets, round 1: next: media check\n", "a changed draft needs its own check");
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n2. The smallest, single, NASA.\n");
    assert.equal(status(), "quiz/planets, round 1: next: approve again, the outline changed since its approval\n");

    media(home, ["new", "quiz", "moons"]);
    assert.equal(media(home, ["status"]).out, "quiz/moons, no round yet: next: write the brief\nquiz/planets, round 1: next: approve again, the outline changed since its approval\n");
  });
});

describe("media approve", () => {
  test("refuses a piece with no outline, then records the outline's SHA-256 and starts round 1, and keeps the round when approved again", () => {
    const home = tempDir("media-home");
    const p = piecePaths(home);
    media(home, ["new", "quiz", "planets"]);
    const before = readFileSync(p.json);
    const none = media(home, ["approve", "quiz/planets"]);
    assert.equal(none.code, 1);
    assert.equal(none.err, "media: quiz/planets has no outline yet; write outline.md first\n");
    assert.deepEqual(readFileSync(p.json), before);

    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
    const first = media(home, ["approve", "quiz/planets"]);
    assert.equal(first.code, 0, first.err);
    const hash = sha256(readFileSync(p.outline));
    assert.equal(first.out, `media: approved the outline of quiz/planets (sha256 ${hash}), round 1; next: write the draft\n`);
    assert.equal(pieceJson(p).round, 1);
    assert.equal(pieceJson(p).outline_approval.sha256, hash);
    assert.ok(!Number.isNaN(Date.parse(pieceJson(p).outline_approval.at)));

    writeFileSync(p.draft, failingDraft());
    media(home, ["check", "quiz/planets"]);
    writeFileSync(join(p.round(1), "notes.json"), JSON.stringify({ notes: [{ id: "n1", sent: true }] }));
    writeFileSync(join(p.round(1), "revision.md"), "- n1: done\n");
    writeFileSync(p.draft, failingDraft("Which planet is the largest?"));
    media(home, ["check", "quiz/planets"]);
    assert.equal(pieceJson(p).round, 2);
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n2. The smallest, single, NASA.\n");
    const again = media(home, ["approve", "quiz/planets"]);
    assert.equal(again.code, 0, again.err);
    assert.equal(again.out, `media: approved the outline of quiz/planets (sha256 ${sha256(readFileSync(p.outline))}), round 2; next: write the draft\n`);
    assert.equal(pieceJson(p).round, 2);
  });
});

describe("media check", () => {
  test("refuses a piece with no outline, an unapproved or changed outline, or no draft", () => {
    const home = tempDir("media-home");
    const p = piecePaths(home);
    media(home, ["new", "quiz", "planets"]);
    const refusal = (message) => {
      const result = media(home, ["check", "quiz/planets"]);
      assert.equal(result.code, 1);
      assert.equal(result.err, `${message}\n`);
      assert.ok(!existsSync(p.round(1)) || readdirSync(p.round(1)).length === 0, "a refused check wrote into the round");
    };
    refusal("media: quiz/planets has no outline yet; write outline.md, then Daniel approves it (media approve)");
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
    refusal("media: the outline of quiz/planets is not approved yet; Daniel approves it first (media approve)");
    media(home, ["approve", "quiz/planets"]);
    refusal(`media: quiz/planets has no draft yet; write it in ${join(p.dir, "draft")}`);
    writeFileSync(p.draft, failingDraft());
    writeFileSync(p.outline, "1. The largest planet, single, NASA, edited.\n");
    refusal("media: the outline of quiz/planets changed since its approval; Daniel approves it again (media approve)");
  });

  test("names each problem of a failed check, and writes check.md and check.json in the round", () => {
    const home = tempDir("media-home");
    const p = piecePaths(home);
    media(home, ["new", "quiz", "planets"]);
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
    media(home, ["approve", "quiz/planets"]);
    writeFileSync(p.draft, failingDraft());
    const result = media(home, ["check", "quiz/planets"]);
    assert.equal(result.code, 1);
    assert.equal(result.out, [
      "media: the check of quiz/planets, round 1, failed with 1 problem:",
      "- question q1: options must be a list of 2 to 8",
      "media: fix the draft and run media check again; rounds/1/check.md lists them",
      "",
    ].join("\n"));
    const check = JSON.parse(readFileSync(join(p.round(1), "check.json"), "utf8"));
    assert.match(check.draft_sha256, /^[0-9a-f]{64}$/);
    assert.deepEqual({ ...check, draft_sha256: "", at: "" }, { draft_sha256: "", passed: false, at: "", problems: ["question q1: options must be a list of 2 to 8"] });
    const text = readFileSync(join(p.round(1), "check.md"), "utf8");
    holds(text, ["Result: failed", "## Problems\n\n- question q1: options must be a list of 2 to 8\n", "## Screenshots to look at", "## The agent's look\n\n(not written yet)\n"], "check.md");

    writeFileSync(p.draft, "{\"format\": 1,");
    const broken = media(home, ["check", "quiz/planets"]);
    assert.equal(broken.code, 1);
    assert.match(lines(broken.out)[1], /^- quiz\.json is not JSON: /);
    writeFileSync(p.draft, "[]");
    assert.equal(lines(media(home, ["check", "quiz/planets"]).out)[1], "- quiz.json must hold an object");
  });

  test("keeps the agent's look on a rerun of the same draft, and starts it again for a changed draft", () => {
    const home = tempDir("media-home");
    const p = checkedPiece(home);
    const checkMd = join(p.round(1), "check.md");
    writeFileSync(checkMd, readFileSync(checkMd, "utf8").replace("(not written yet)", "The option list is one long; fixing it."));
    assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
    holds(readFileSync(checkMd, "utf8"), ["## The agent's look\n\nThe option list is one long; fixing it.\n"], "check.md after a rerun of the same draft");
    assert.equal(pieceJson(p).round, 1);
    writeFileSync(p.draft, failingDraft("Which planet is the largest?"));
    assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
    holds(readFileSync(checkMd, "utf8"), ["## The agent's look\n\n(not written yet)\n"], "check.md after a changed draft");
  });
});

describe("the rounds", () => {
  test("start at 1 on approval and stay while the round has no sent notes", () => {
    const home = tempDir("media-home");
    const p = checkedPiece(home);
    assert.equal(pieceJson(p).round, 1);
    for (const prompt of ["Which planet is the largest?", "Which planet is the biggest?"]) {
      writeFileSync(p.draft, failingDraft(prompt));
      assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
      assert.equal(pieceJson(p).round, 1);
    }
    // A note Daniel saved but did not send is no sent note.
    writeFileSync(join(p.round(1), "notes.json"), JSON.stringify({ notes: [{ id: "n1", sent: false }] }));
    writeFileSync(p.draft, failingDraft("Which planet is the heaviest?"));
    assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
    assert.equal(pieceJson(p).round, 1);
    assert.deepEqual(readdirSync(join(p.dir, "rounds")), ["1"]);
  });

  test("go to the next round once each sent note has its answer in revision.md, and refuse a revision missing one, naming it", () => {
    const home = tempDir("media-home");
    const p = checkedPiece(home);
    const status = () => media(home, ["status", "quiz/planets"]).out;
    writeFileSync(join(p.round(1), "notes.json"), JSON.stringify({ notes: [{ id: "n1", sent: true }, { id: "n2", sent: true }, { id: "n3", sent: false }] }));
    assert.equal(status(), "quiz/planets, round 1: next: revise, answer each note in rounds/1/revision.md, then media check\n");

    // The draft the notes were sent on checks again in its own round.
    assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
    assert.equal(pieceJson(p).round, 1);

    writeFileSync(p.draft, failingDraft("Which planet is the largest?"));
    const refused = (missing) => {
      const before = readFileSync(join(p.round(1), "check.json"));
      const result = media(home, ["check", "quiz/planets"]);
      assert.equal(result.code, 1);
      assert.equal(result.out, "");
      assert.equal(result.err, `media: rounds/1/revision.md answers no note ${missing}; add a line "- <note id>: <what changed, or why not>" for each, then media check\n`);
      assert.deepEqual(readFileSync(join(p.round(1), "check.json")), before);
      assert.ok(!existsSync(p.round(2)));
      assert.equal(pieceJson(p).round, 1);
    };
    refused("n1, n2");
    writeFileSync(join(p.round(1), "revision.md"), "# Revision\n\n- n2: made the prompt plainer\n  - n1: an indented line answers nothing\n");
    refused("n1");
    writeFileSync(join(p.round(1), "revision.md"), "- n2: made the prompt plainer\n- n1: kept, the answer is right\n");
    const next = media(home, ["check", "quiz/planets"]);
    assert.equal(next.code, 1);
    assert.equal(lines(next.out)[0], "media: the check of quiz/planets, round 2, failed with 1 problem:");
    assert.equal(pieceJson(p).round, 2);
    assert.ok(existsSync(join(p.round(2), "check.json")));
    assert.equal(status(), "quiz/planets, round 2: next: fix the draft, its check failed\n");

    // Round 2 has no sent notes, so a changed draft stays in it.
    writeFileSync(p.draft, failingDraft("Which planet is the biggest?"));
    assert.equal(media(home, ["check", "quiz/planets"]).code, 1);
    assert.equal(pieceJson(p).round, 2);
  });
});

describe("the lock", () => {
  test("is never taken for a piece that does not exist: each command that locks says there is no piece", () => {
    const home = tempDir("media-home");
    media(home, ["new", "quiz", "planets"]);
    const commands = [["approve", "quiz/nope"], ["check", "quiz/nope"], ["export", "quiz/nope"], ["review", "quiz/nope"], ["review", "quiz/nope", "--stop"], ["render", "video/nope"], ["frame", "video/nope", "0:01"]];
    for (const args of commands) {
      const [kind, slug] = args[1].split("/");
      const result = media(home, args);
      assert.deepEqual([result.code, result.out, result.err], [1, "", `media: no piece ${args[1]} in ${home}; media new ${kind} ${slug} makes it\n`], `media ${args.join(" ")}`);
    }
    assert.deepEqual(readdirSync(home).sort(), [".gitignore", "quizzes"]);
    assert.deepEqual(readdirSync(join(home, "quizzes")), ["planets"]);
  });

  test("refuses a second command while the first's process runs, and leaves its lock", () => {
    const home = tempDir("media-home");
    const p = checkedPiece(home);
    const before = readFileSync(join(p.round(1), "check.json"));
    const holders = [{ pid: process.pid }];
    if (process.platform === "linux") holders.push({ pid: process.pid, start: ownStart() });
    for (const holder of holders) {
      writeFileSync(p.lock, `${JSON.stringify(holder)}\n`);
      for (const args of [["check", "quiz/planets"], ["approve", "quiz/planets"], ["export", "quiz/planets"]]) {
        const result = media(home, args);
        assert.equal(result.code, 1, `media ${args.join(" ")} under ${JSON.stringify(holder)}`);
        assert.equal(result.err, `media: another media command (pid ${process.pid}) is working on quiz/planets; wait for it or end it\n`);
      }
      assert.deepEqual(JSON.parse(readFileSync(p.lock, "utf8")), holder);
      assert.deepEqual(readFileSync(join(p.round(1), "check.json")), before);
    }
  });

  test("takes over the lock of a process that ended, or of a pid that another process now has, and removes it after", () => {
    const home = tempDir("media-home");
    const p = checkedPiece(home);
    const ended = spawnSync(process.execPath, ["-e", "process.stdout.write(String(process.pid))"], { encoding: "utf8" });
    const stale = [{ pid: Number(ended.stdout) }, { pid: process.pid, start: "1" }, "not json"];
    for (const holder of stale) {
      writeFileSync(p.lock, typeof holder === "string" ? holder : `${JSON.stringify(holder)}\n`);
      const result = media(home, ["check", "quiz/planets"]);
      assert.equal(result.code, 1, result.err);
      assert.equal(result.err, "", `media check under the stale lock ${JSON.stringify(holder)}`);
      assert.equal(lines(result.out)[0], "media: the check of quiz/planets, round 1, failed with 1 problem:");
      assert.ok(!existsSync(p.lock), "the lock stayed after the command");
    }
    assert.deepEqual(readdirSync(p.dir).filter((name) => name.includes("lock")), []);
  });

  // Many commands meet one stale lock at once: each takeover may remove only the lock it judged, so
  // no two hold the lock together and no update of the shared count is lost.
  test("taken over by 20 commands at once lets one hold it at a time, so a shared count loses no update", async () => {
    const dir = tempDir("media-lock");
    const worker = join(tempDir("media-lock-worker"), "worker.mjs");
    writeFileSync(
      worker,
      `import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { withLock } from ${JSON.stringify(join(toolkit, "lib", "lock.mjs"))};
const [dir, at] = process.argv.slice(2);
const count = join(dir, "count");
while (Date.now() < Number(at));
for (;;) {
  try {
    await withLock({ dir, name: "quiz/planets" }, async () => {
      const n = Number(readFileSync(count, "utf8"));
      await sleep(5);
      writeFileSync(count, String(n + 1));
    });
    break;
  } catch (error) {
    if (!/another media command|could not take/.test(error.message)) throw error;
    await sleep(Math.random() * 5);
  }
}
`,
    );
    const ended = spawnSync(process.execPath, ["-e", "process.stdout.write(String(process.pid))"], { encoding: "utf8" });
    const exits = (child) => new Promise((resolve) => child.on("close", (code) => resolve(code)));
    for (let run = 0; run < 5; run += 1) {
      writeFileSync(join(dir, "count"), "0");
      writeFileSync(join(dir, "piece.lock"), `${JSON.stringify({ pid: Number(ended.stdout) })}\n`);
      const at = Date.now() + 1500;
      const children = Array.from({ length: 20 }, () => spawn(process.execPath, [worker, dir, String(at)], { stdio: "inherit" }));
      assert.deepEqual(await Promise.all(children.map(exits)), Array(20).fill(0));
      assert.equal(readFileSync(join(dir, "count"), "utf8"), "20", `run ${run + 1}`);
      assert.deepEqual(readdirSync(dir).sort(), ["count"], `run ${run + 1}`);
    }
  });
});

describe("a check that stops mid-way", () => {
  // A type whose check throws stops the self-check before it writes anything.
  test("leaves the round's earlier check.json and check.md as they were, and no lock", () => {
    const { copy, entry } = toolkitCopy();
    writeFileSync(join(copy, "lib", "kinds", "quiz", "types", "explode.js"), [
      "registerQuizType({",
      '  type: "explode",',
      '  label: "Explode",',
      "  validate: function () { return []; },",
      "  render: function () { return { read: function () { return null; }, reveal: function () {} }; },",
      '  check: function () { throw new Error("the explode type broke"); },',
      "});",
      "",
    ].join("\n"));
    const home = tempDir("media-home");
    const p = piecePaths(home);
    assert.equal(media(home, ["new", "quiz", "planets"], { entry }).code, 0);
    writeFileSync(p.brief, "# The quiz's brief\n\nThe planets of the solar system.\n");
    writeFileSync(p.outline, "1. The largest planet, single, NASA.\n");
    assert.equal(media(home, ["approve", "quiz/planets"], { entry }).code, 0);
    writeFileSync(p.draft, failingDraft());
    assert.equal(media(home, ["check", "quiz/planets"], { entry }).code, 1);
    const checkJson = readFileSync(join(p.round(1), "check.json"));
    const checkMd = readFileSync(join(p.round(1), "check.md"));

    const quiz = JSON.parse(failingDraft());
    quiz.questions[0] = { id: "q1", type: "explode", prompt: "Boom?", explanation: "It breaks." };
    writeFileSync(p.draft, JSON.stringify(quiz));
    const result = media(home, ["check", "quiz/planets"], { entry });
    assert.equal(result.code, 1);
    assert.equal(result.out, "");
    assert.match(result.err, /^media: Error: the explode type broke\n/);
    assert.deepEqual(readFileSync(join(p.round(1), "check.json")), checkJson);
    assert.deepEqual(readFileSync(join(p.round(1), "check.md")), checkMd);
    assert.ok(!existsSync(p.lock), "the stopped check left its lock");
    assert.deepEqual(readdirSync(p.round(1)).sort(), ["check.json", "check.md"], "the stopped check left a temporary file");
    assert.equal(media(home, ["status", "quiz/planets"], { entry }).out, "quiz/planets, round 1: next: media check\n");
  });
});

describe("media doctor", () => {
  // A PATH of stubs: ffmpeg, ffprobe and manim as asked, and git, which the home's check runs.
  function stubPath({ ffmpeg = true, manim = "Manim Community v0.22.1" } = {}) {
    const dir = tempDir("media-path");
    const stub = (name, body) => {
      writeFileSync(join(dir, name), `#!/bin/sh\n${body}\n`);
      chmodSync(join(dir, name), 0o755);
    };
    if (ffmpeg) for (const tool of ["ffmpeg", "ffprobe"]) stub(tool, `echo "${tool} version 7.1"`);
    if (manim !== null) stub("manim", `echo "${manim}"`);
    symlinkSync(execFileSync("sh", ["-c", "command -v git"], { encoding: "utf8" }).trim(), join(dir, "git"));
    return dir;
  }
  const doctor = (home, path) => {
    const result = media(home, ["doctor"], { env: { PATH: path } });
    assert.equal(result.err, "");
    return { code: result.code, lines: lines(result.out) };
  };
  // playwright-core and Chromium are this machine's: each line is one of its two forms.
  const browserLines = (found) => {
    const node = `node 24: ${process.versions.node.split(".")[0] === "24" ? "ok" : "wrong version"} (v${process.versions.node})`;
    assert.equal(found[0], node);
    const installer = join(repoRoot, "servers", "node_modules", "playwright-core", "cli.js");
    assert.ok(["playwright-core: ok", `playwright-core: missing, install with: ${join(repoRoot, "servers", "install")}`].includes(found[1]), found[1]);
    assert.ok(["chromium: ok", `chromium: missing, install with: node ${installer} install chromium`].includes(found[2]), found[2]);
    return found.slice(0, 3).every((line) => line.includes(": ok"));
  };
  const ffmpegInstall = /^install with: (brew install ffmpeg|sudo pacman -S ffmpeg|sudo apt-get install ffmpeg)$/;

  test("says ok for each tool found and for a media home not made yet, and exits 0 only when all are", () => {
    const home = join(tempDir("media-parent"), "learning-media");
    const found = doctor(home, stubPath());
    const browsers = browserLines(found.lines);
    assert.deepEqual(found.lines.slice(3), ["ffmpeg: ok", "ffprobe: ok", "manim 0.22.1: ok (0.22.1)", `media home: not made yet (${home}), media new makes it`]);
    assert.equal(found.code, browsers ? 0 : 1);
    assert.ok(!existsSync(home), "doctor made the media home");
    media(home, ["new", "quiz", "planets"]);
    assert.equal(doctor(home, stubPath()).lines.at(-1), `media home: ok (${home})`);
  });

  test("names each missing tool, and a wrong Manim, with the line that installs it, and exits 1", () => {
    const home = tempDir("media-home");
    const missing = doctor(home, stubPath({ ffmpeg: false, manim: null }));
    browserLines(missing.lines);
    assert.equal(missing.code, 1);
    for (const [at, tool] of [[3, "ffmpeg"], [4, "ffprobe"]]) {
      const [state, install] = missing.lines[at].split(", ");
      assert.equal(state, `${tool}: missing`);
      assert.match(install, ffmpegInstall);
    }
    assert.equal(missing.lines[5], 'manim 0.22.1: missing, install with: uv tool install "manim[typst]==0.22.1"');
    assert.equal(missing.lines[6], `media home: ok (${home})`);

    const wrong = doctor(home, stubPath({ manim: "Manim Community v0.19.0" }));
    assert.equal(wrong.code, 1);
    assert.equal(wrong.lines[5], 'manim 0.22.1: wrong version (0.19.0), install with: uv tool install "manim[typst]==0.22.1"');
  });
});
