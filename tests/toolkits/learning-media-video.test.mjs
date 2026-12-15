// The learning-media toolkit's video kind: media render's scenes, joined by ffmpeg's concat demuxer
// with each scene's start and end, --scenes, a failing scene that keeps the previous render; the
// self-check's contact sheets and last frames and its missing scene class; media frame; media
// export's final render; the refusal with no manim on PATH; all on a stub manim that writes clips
// with ffmpeg's testsrc. Then one MathTypst formula through the real Manim 0.22.1.
// The ffmpeg cases skip with the reason when ffmpeg or ffprobe is not on PATH, and the real-Manim
// case when manim is not; under LEARNING_MEDIA_TESTS=require each fails instead.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { accessSync, chmodSync, constants, existsSync, mkdirSync, readdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import { delimiter, join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot, tempDir } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "learning-media");
const script = join(toolkit, "scripts", "media");

// A missing tool skips its cases with the reason, and fails them under LEARNING_MEDIA_TESTS=require.
function lacking(t, reason) {
  if (process.env.LEARNING_MEDIA_TESTS === "require") assert.fail(`LEARNING_MEDIA_TESTS=require, but ${reason}`);
  t.skip(reason);
}

function which(name, path = process.env.PATH ?? "") {
  for (const dir of path.split(delimiter)) {
    if (dir === "") continue;
    try {
      accessSync(join(dir, name), constants.X_OK);
      return join(dir, name);
    } catch {
      // not in this directory
    }
  }
  return null;
}

const ffmpegMissing = ["ffmpeg", "ffprobe"].filter((name) => !which(name));
const withFfmpeg = (t) => {
  if (ffmpegMissing.length > 0) lacking(t, `${ffmpegMissing.join(" and ")} ${ffmpegMissing.length > 1 ? "are" : "is"} not on PATH`);
  return ffmpegMissing.length === 0;
};

// A directory of links to the tools the command may run, git always, ffmpeg and ffprobe when
// present: a PATH with no manim on it.
function toolsDir() {
  const dir = tempDir("media-tools");
  for (const name of ["git", "ffmpeg", "ffprobe"]) {
    const found = which(name);
    if (found) symlinkSync(found, join(dir, name));
  }
  return dir;
}

// The stub manim: `manim render -ql|-qh --format mp4 --media_dir <dir> <file> <Class>` writes
// <dir>/videos/<file's stem>/<480p15|1080p60>/<Class>.mp4, as Manim 0.22.1 does, a testsrc clip
// of STUB_MANIM_SECONDS' length for the class (default 2), and logs its arguments to
// STUB_MANIM_LOG; a class STUB_MANIM_FAIL names prints 50 numbered log lines and exits 1.
const stubManim = `#!${process.execPath}
const { appendFileSync, mkdirSync } = require("node:fs");
const { spawnSync } = require("node:child_process");
const { basename, join } = require("node:path");
const args = process.argv.slice(2);
if (args[0] === "--version") {
  console.log("Manim Community v0.22.1");
  process.exit(0);
}
appendFileSync(process.env.STUB_MANIM_LOG, JSON.stringify({ args, cwd: process.cwd() }) + "\\n");
const scene = args.at(-1);
if ((process.env.STUB_MANIM_FAIL ?? "").split(",").includes(scene)) {
  for (let i = 1; i <= 50; i += 1) console.log("manim log " + String(i).padStart(2, "0"));
  process.exit(1);
}
const final = args[1] === "-qh";
const seconds = Object.fromEntries((process.env.STUB_MANIM_SECONDS ?? "").split(",").filter(Boolean).map((pair) => pair.split("=")))[scene] ?? "2";
const dir = join(args[args.indexOf("--media_dir") + 1], "videos", basename(args.at(-2), ".py"), final ? "1080p60" : "480p15");
mkdirSync(dir, { recursive: true });
const source = "testsrc=size=" + (final ? "1920x1080:rate=60" : "854x480:rate=15");
const made = spawnSync("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", source, "-t", seconds, "-pix_fmt", "yuv420p", join(dir, scene + ".mp4")], { stdio: "inherit" });
process.exit(made.status ?? 1);
`;

function stubPath() {
  const bin = tempDir("media-stub-manim");
  writeFileSync(join(bin, "manim"), stubManim);
  chmodSync(join(bin, "manim"), 0o755);
  return `${bin}${delimiter}${toolsDir()}`;
}

const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_") && !name.startsWith("STUB_MANIM_")));
function media(home, args, env = {}) {
  const result = spawnSync(process.execPath, [script, ...args], { encoding: "utf8", env: { ...gitEnv, LEARNING_MEDIA_HOME: home, ...env } });
  return { code: result.status, out: result.stdout, err: result.stderr };
}

const sectionOf = (text, heading) => {
  const after = text.split(`\n${heading}\n`)[1];
  assert.ok(after !== undefined, `there is no "${heading}" section`);
  const end = after.search(/^## /m);
  return end < 0 ? after : after.slice(0, end);
};

const sceneOf = (name, seconds) => `class ${name}(Scene):\n    def construct(self):\n        self.wait(${seconds})\n`;
const scenesPy = (names) => `from manim import *\n\n\n${names.map((name) => sceneOf(name, 1)).join("\n\n")}`;

// A video piece with its outline approved and the draft given: scenes.py's classes and
// scenes.json's order, and a stub manim on PATH whose calls `stubLog()` reads.
function videoPiece({ classes = ["Intro", "Proof"], order = classes, path } = {}) {
  const home = tempDir("media-home");
  const dir = join(home, "videos", "demo");
  const log = join(tempDir("media-stub-log"), "calls.jsonl");
  const env = { PATH: path ?? stubPath(), STUB_MANIM_LOG: log };
  assert.equal(media(home, ["new", "video", "demo"], env).code, 0);
  writeFileSync(join(dir, "brief.md"), "# The video's brief\n\nWhy e to the i pi is -1.\n");
  writeFileSync(join(dir, "outline.md"), "# Euler\n\n| Scene | Duration |\n|---|---|\n| Intro | 9 s |\n| Proof | 2 s |\n");
  assert.equal(media(home, ["approve", "video/demo"], env).code, 0);
  writeFileSync(join(dir, "draft", "scenes.py"), scenesPy(classes));
  writeFileSync(join(dir, "draft", "scenes.json"), `${JSON.stringify({ scenes: order })}\n`);
  return {
    home,
    dir,
    env,
    run: (args, more = {}) => media(home, args, { ...env, ...more }),
    stubLog: () => (existsSync(log) ? readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line)) : []),
    work: (...parts) => join(dir, "work", ...parts),
  };
}

const probe = (file, entries) =>
  spawnSync("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", entries, "-of", "csv=p=0", file], { encoding: "utf8" }).stdout.trim();
const sizeOf = (file) => probe(file, "stream=width,height");
const durationOf = (file) => Number(spawnSync("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", file], { encoding: "utf8" }).stdout.trim());
const pngSize = (file) => {
  const bytes = readFileSync(file);
  return `${bytes.readUInt32BE(16)},${bytes.readUInt32BE(20)}`;
};

describe("media render on a stub manim", () => {
  test("renders each scene at draft quality into work/manim, joins them into work/render/draft.mp4, and writes each scene's start and end", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    const result = v.run(["render", "video/demo"], { STUB_MANIM_SECONDS: "Intro=3,Proof=2" });
    assert.equal(result.code, 0, result.err);
    const calls = v.stubLog();
    assert.deepEqual(
      calls.map((call) => call.args),
      ["Intro", "Proof"].map((scene) => ["render", "-ql", "--format", "mp4", "--media_dir", v.work("manim"), "draft/scenes.py", scene]),
    );
    assert.equal(calls[0].cwd, v.dir);
    for (const scene of ["Intro", "Proof"]) assert.ok(existsSync(v.work("manim", "videos", "scenes", "480p15", `${scene}.mp4`)), scene);
    const draft = v.work("render", "draft.mp4");
    assert.equal(sizeOf(draft), "854,480");
    assert.ok(Math.abs(durationOf(draft) - 5) < 0.2, `draft.mp4 lasts ${durationOf(draft)} s`);
    const { scenes } = JSON.parse(readFileSync(v.work("render", "draft.json"), "utf8"));
    assert.deepEqual(scenes.map((scene) => scene.name), ["Intro", "Proof"]);
    assert.equal(scenes[0].start, 0);
    assert.ok(Math.abs(scenes[0].end - 3) < 0.1 && scenes[1].start === scenes[0].end && Math.abs(scenes[1].end - 5) < 0.1, JSON.stringify(scenes));
    assert.match(result.out, new RegExp(`${draft.replaceAll(".", "\\.")}$`, "m"));
    assert.match(result.out, /^- Intro: 0:00\.0 to 0:03\.0$/m);
  });

  test("plays the scenes in scenes.json's order, not scenes.py's", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece({ order: ["Proof", "Intro"] });
    assert.equal(v.run(["render", "video/demo"]).code, 0);
    const { scenes } = JSON.parse(readFileSync(v.work("render", "draft.json"), "utf8"));
    assert.deepEqual(scenes.map((scene) => scene.name), ["Proof", "Intro"]);
  });

  test("--scenes renders only those named, and joins the others from their earlier clips", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece({ classes: ["Intro", "Proof", "Outro"] });
    assert.equal(v.run(["render", "video/demo"]).code, 0);
    const before = v.stubLog().length;
    const result = v.run(["render", "video/demo", "--scenes", "Proof,Outro"], { STUB_MANIM_SECONDS: "Proof=4" });
    assert.equal(result.code, 0, result.err);
    assert.deepEqual(v.stubLog().slice(before).map((call) => call.args.at(-1)), ["Proof", "Outro"]);
    const { scenes } = JSON.parse(readFileSync(v.work("render", "draft.json"), "utf8"));
    assert.deepEqual(scenes.map((scene) => scene.name), ["Intro", "Proof", "Outro"]);
    assert.ok(Math.abs(scenes[2].end - 8) < 0.2, JSON.stringify(scenes));
  });

  test("--scenes refuses a scene no clip was rendered for yet that it does not name", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    const result = v.run(["render", "video/demo", "--scenes", "Proof"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, "media: scene Intro has no draft clip yet; render it too (--scenes Intro,Proof) or render every scene (no --scenes)\n");
    assert.deepEqual(v.stubLog(), []);
  });

  test("stops at a scene that fails with Manim's last 40 log lines and exit 1, keeping the previous render", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    assert.equal(v.run(["render", "video/demo"]).code, 0);
    const draft = readFileSync(v.work("render", "draft.mp4"));
    const json = readFileSync(v.work("render", "draft.json"), "utf8");
    const result = v.run(["render", "video/demo"], { STUB_MANIM_FAIL: "Intro", STUB_MANIM_SECONDS: "Proof=5" });
    assert.equal(result.code, 1);
    const lines = result.err.trim().split("\n");
    assert.equal(lines[0], `media: scene Intro failed to render (Manim's whole log: ${v.work("manim", "logs", "Intro.log")}); its last 40 lines:`);
    assert.deepEqual(lines.slice(1), Array.from({ length: 40 }, (_, i) => `manim log ${String(i + 11).padStart(2, "0")}`));
    assert.deepEqual(v.stubLog().slice(2).map((call) => call.args.at(-1)), ["Intro"], "the render stops at the failing scene");
    assert.ok(readFileSync(v.work("render", "draft.mp4")).equals(draft), "the previous draft.mp4 is kept");
    assert.equal(readFileSync(v.work("render", "draft.json"), "utf8"), json);
    assert.match(readFileSync(v.work("manim", "logs", "Intro.log"), "utf8"), /^manim log 01$/m);
  });

  test("refuses a scene class scenes.py lacks, a bad scenes.json, a --scenes name it lacks, a bad --quality and a piece of another kind", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece({ classes: ["Intro"], order: ["Intro", "Proof"] });
    let result = v.run(["render", "video/demo"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, "media: draft/scenes.json names Proof, which draft/scenes.py has no class of\n");
    writeFileSync(join(v.dir, "draft", "scenes.json"), '{"scenes": ["Intro", "Intro"]}\n');
    result = v.run(["render", "video/demo"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, 'media: draft/scenes.json must be {"scenes": ["<Class>", ...]}, each a Python class name, at least one and none twice\n');
    writeFileSync(join(v.dir, "draft", "scenes.json"), '{"scenes": ["Intro"]}\n');
    result = v.run(["render", "video/demo", "--scenes", "Proof"]);
    assert.equal(result.code, 2);
    assert.equal(result.err, "media: --scenes names Proof, which draft/scenes.json does not; media --help shows the usage\n");
    result = v.run(["render", "video/demo", "--quality", "best"]);
    assert.equal(result.code, 2);
    assert.equal(result.err, "media: --quality is draft or final; media --help shows the usage\n");
    assert.deepEqual(v.stubLog(), []);
    assert.equal(v.run(["new", "quiz", "planets"]).code, 0);
    for (const command of [["render", "quiz/planets"], ["frame", "quiz/planets", "1"]]) {
      result = v.run(command);
      assert.equal(result.code, 2);
      assert.equal(result.err, `media: media ${command[0]} is for a video, and quiz/planets is a quiz; media --help shows the usage\n`);
    }
  });
});

describe("the video's self-check on a stub manim", () => {
  test("renders the draft, and writes each scene's contact sheets and its last frame at full size, listed in check.md", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    const result = v.run(["check", "video/demo"], { STUB_MANIM_SECONDS: "Intro=9,Proof=2" });
    assert.equal(result.code, 0, result.err);
    assert.ok(existsSync(v.work("render", "draft.mp4")));
    const check = v.work("check");
    assert.deepEqual(readdirSync(check).sort(), ["01-Intro-last.png", "01-Intro-sheet-01.png", "01-Intro-sheet-02.png", "02-Proof-last.png", "02-Proof-sheet-01.png"]);
    // 4x4 cells 320 wide: 1280 wide, and 4 cells of 320x180 high for 854x480's frames.
    assert.equal(pngSize(join(check, "01-Intro-sheet-01.png")), "1280,720");
    for (const last of ["01-Intro-last.png", "02-Proof-last.png"]) assert.equal(pngSize(join(check, last)), "854,480", last);
    const shots = sectionOf(readFileSync(join(v.dir, "rounds", "1", "check.md"), "utf8"), "## Screenshots to look at").trim().split("\n");
    assert.deepEqual(shots, [
      `- Intro, contact sheet 1 of 2, the scene's 0 s to 8 s at 2 frames a second: ${join(check, "01-Intro-sheet-01.png")}`,
      `- Intro, contact sheet 2 of 2, the scene's 8 s to 9 s at 2 frames a second: ${join(check, "01-Intro-sheet-02.png")}`,
      `- Intro, last frame: ${join(check, "01-Intro-last.png")}`,
      `- Proof, contact sheet 1 of 1, the scene's 0 s to 2 s at 2 frames a second: ${join(check, "02-Proof-sheet-01.png")}`,
      `- Proof, last frame: ${join(check, "02-Proof-last.png")}`,
    ]);
  });

  test("fails on a scene class scenes.py lacks, rendering nothing", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece({ classes: ["Intro"], order: ["Intro", "Proof"] });
    const result = v.run(["check", "video/demo"]);
    assert.equal(result.code, 1);
    const check = readFileSync(join(v.dir, "rounds", "1", "check.md"), "utf8");
    assert.deepEqual(sectionOf(check, "## Problems").trim().split("\n"), ["- draft/scenes.json names Proof, which draft/scenes.py has no class of"]);
    assert.equal(sectionOf(check, "## Screenshots to look at").trim(), "None: the check stopped before taking any.");
    assert.deepEqual(v.stubLog(), []);
  });

  test("fails on a scene that fails to render, naming its log, and leaves no sheets of an earlier check", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    assert.equal(v.run(["check", "video/demo"]).code, 0);
    const result = v.run(["check", "video/demo"], { STUB_MANIM_FAIL: "Proof" });
    assert.equal(result.code, 1);
    const check = readFileSync(join(v.dir, "rounds", "1", "check.md"), "utf8");
    assert.deepEqual(sectionOf(check, "## Problems").trim().split("\n"), [
      `- scene Proof failed to render; Manim's whole log is ${v.work("manim", "logs", "Proof.log")}, whose last line is "manim log 50"`,
    ]);
    assert.deepEqual(readdirSync(v.work("check")), []);
  });
});

describe("media frame and media export on a stub manim", () => {
  test("writes the draft render's frame at M:SS or at seconds, and names its scene", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    let result = v.run(["frame", "video/demo", "1"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, "media: video/demo has no draft render yet; run media render first\n");
    assert.equal(v.run(["render", "video/demo"], { STUB_MANIM_SECONDS: "Intro=9,Proof=3" }).code, 0);
    result = v.run(["frame", "video/demo", "0:10"]);
    assert.equal(result.code, 0, result.err);
    assert.equal(result.out, `media: the draft's frame at 0:10.0, in scene Proof (0:09.0 to 0:12.0): ${v.work("frames", "10.png")}\n`);
    assert.equal(pngSize(v.work("frames", "10.png")), "854,480");
    result = v.run(["frame", "video/demo", "3.5"]);
    assert.equal(result.code, 0, result.err);
    assert.equal(result.out, `media: the draft's frame at 0:03.5, in scene Intro (0:00.0 to 0:09.0): ${v.work("frames", "3.5.png")}\n`);
    result = v.run(["frame", "video/demo", "0:12"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, "media: 0:12.0 is past the end of the draft render of video/demo, which lasts 0:12.0\n");
    for (const time of ["1:75", "1.2.3", "soon"]) {
      result = v.run(["frame", "video/demo", time]);
      assert.equal(result.code, 2, time);
      assert.equal(result.err, `media: ${time} is no time; give M:SS or seconds, as 1:05 or 65; media --help shows the usage\n`);
    }
    writeFileSync(join(v.dir, "draft", "scenes.py"), `${scenesPy(["Intro", "Proof"])}\n# changed\n`);
    result = v.run(["frame", "video/demo", "1"]);
    assert.equal(result.code, 1);
    assert.equal(result.err, "media: the draft of video/demo changed since its draft render; run media render first\n");
  });

  test("export renders at final quality and writes export/<slug>.mp4 from that render", (t) => {
    if (!withFfmpeg(t)) return;
    const v = videoPiece();
    assert.equal(v.run(["check", "video/demo"]).code, 0);
    const checkFile = join(v.dir, "rounds", "1", "check.md");
    writeFileSync(checkFile, readFileSync(checkFile, "utf8").replace(/\(not written yet\)\n$/, "Each sheet shows the clip as planned.\n"));
    const result = v.run(["export", "video/demo"]);
    assert.equal(result.code, 0, result.err);
    const exported = join(v.dir, "export", "demo.mp4");
    assert.equal(result.out, `${exported}\n`);
    assert.deepEqual(
      v.stubLog().slice(-2).map((call) => call.args.slice(0, 2).concat(call.args.at(-1))),
      [["render", "-qh", "Intro"], ["render", "-qh", "Proof"]],
    );
    assert.equal(sizeOf(exported), "1920,1080");
    assert.ok(readFileSync(exported).equals(readFileSync(v.work("render", "final.mp4"))));
    assert.ok(existsSync(v.work("render", "final.json")));
    assert.equal(JSON.parse(readFileSync(join(v.dir, "piece.json"), "utf8")).exported.file, "export/demo.mp4");
  });
});

describe("the video's tools", () => {
  test("with no manim on PATH, media check names the line that installs it and installs nothing", () => {
    const tools = toolsDir();
    const uvLog = join(tempDir("media-uv"), "uv.log");
    writeFileSync(join(tools, "uv"), `#!/bin/sh\necho "$@" >> '${uvLog}'\n`);
    chmodSync(join(tools, "uv"), 0o755);
    const v = videoPiece({ path: tools });
    for (const command of [["check", "video/demo"], ["render", "video/demo"]]) {
      const result = v.run(command);
      assert.equal(result.code, 1, command[0]);
      assert.match(result.err, /^media: manim is not on PATH; install it with: uv tool install "manim\[typst\]==0\.22\.1"$/m, command[0]);
      assert.match(result.err, /^media: the video kind needs Manim and ffmpeg, and installs neither; media doctor lists each tool$/m, command[0]);
    }
    assert.ok(!existsSync(uvLog), "uv was run");
    assert.ok(!existsSync(join(v.dir, "rounds", "1", "check.md")), "the check wrote check.md");
  });

  test("names ffmpeg's install line when ffmpeg is not on PATH", () => {
    const bin = tempDir("media-stub-manim");
    writeFileSync(join(bin, "manim"), stubManim);
    chmodSync(join(bin, "manim"), 0o755);
    symlinkSync(which("git"), join(bin, "git"));
    const v = videoPiece({ path: bin });
    const result = v.run(["render", "video/demo"]);
    assert.equal(result.code, 1);
    assert.match(result.err, /^media: ffmpeg is not on PATH; install it with: (brew install ffmpeg|sudo pacman -S ffmpeg|sudo apt-get install ffmpeg)$/m);
    assert.match(result.err, /^media: ffprobe is not on PATH; install it with: /m);
    assert.doesNotMatch(result.err, /manim is not on PATH/);
  });
});

describe("the real Manim", () => {
  // Proves the spec's Typst assumption: Manim 0.22.1's [typst] extra renders MathTypst with no
  // LaTeX and no typst binary of its own.
  test("renders a MathTypst formula through media check, its last frame showing it", (t) => {
    if (!withFfmpeg(t)) return;
    if (!which("manim")) {
      lacking(t, 'manim is not on PATH (uv tool install "manim[typst]==0.22.1")');
      return;
    }
    const v = videoPiece({ classes: [], order: ["Euler"], path: process.env.PATH });
    writeFileSync(
      join(v.dir, "draft", "scenes.py"),
      'from manim import *\n\n\nclass Euler(Scene):\n    def construct(self):\n        self.add(MathTypst("e^(i pi) + 1 = 0", font_size=96))\n        self.wait(1)\n',
    );
    const result = v.run(["check", "video/demo"]);
    assert.equal(result.code, 0, `${result.out}${result.err}`);
    const last = v.work("check", "01-Euler-last.png");
    assert.equal(pngSize(last), "854,480");
    // The formula is white on Manim's black: a frame with no formula has no light pixel, and this
    // one had 1503 of the frame's 409920 with Manim 0.22.1.
    const gray = spawnSync("ffmpeg", ["-v", "error", "-i", last, "-f", "rawvideo", "-pix_fmt", "gray", "-"], { maxBuffer: 1 << 24 }).stdout;
    const light = gray.filter((value) => value > 128).length;
    assert.ok(light > 750 && light < gray.length / 20, `${light} light pixels in the last frame, not a formula's`);
    assert.equal(sizeOf(v.work("render", "draft.mp4")), "854,480");
  });
});

// The README, tests/README.md and NOTICE.md name the video's tests and its credit.
describe("the video's docs", () => {
  test("tests/README.md and the toolkit's README name LEARNING_MEDIA_TESTS=require, and NOTICE.md credits DominikPeters/manim-skill", () => {
    const testsReadme = readFileSync(join(repoRoot, "tests", "README.md"), "utf8");
    assert.match(testsReadme, /learning-media[^\n]*LEARNING_MEDIA_TESTS=require/);
    const readme = readFileSync(join(toolkit, "README.md"), "utf8");
    assert.match(readme, /`tests\/toolkits\/learning-media-video\.test\.mjs`/);
    assert.match(readme, /LEARNING_MEDIA_TESTS=require/);
    const notice = readFileSync(join(toolkit, "NOTICE.md"), "utf8");
    const section = sectionOf(notice, "## DominikPeters/manim-skill");
    assert.match(section, /^ {2}- `lib\/kinds\/video\/selfcheck\.mjs`$/m);
    assert.match(section, /contact sheet/);
  });
});
