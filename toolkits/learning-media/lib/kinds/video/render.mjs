// The video's renders: Manim scene by scene into work/manim, the scenes joined by ffmpeg's concat
// demuxer into work/render/<quality>.mp4 with each scene's start and end beside it, and the draft
// render's frames.
//
//   needTools(names)             throws one refusal naming each of manim, ffmpeg and ffprobe that
//                                is not on PATH, with the line that installs it; installs nothing
//   sceneList(piece)             { scenes, problems }: draft/scenes.json's classes in playing
//                                order, and each thing wrong with scenes.json or scenes.py
//   render(piece, { quality, only })
//                                renders the scenes `only` names (all when it is undefined) at
//                                draft or final quality and joins every scene, the others from
//                                their earlier clips; resolves to { file, clips, scenes: [{ name,
//                                start, end, draft_sha256 }] }, each scene's hash that of the draft
//                                its clip was made from. A scene that fails throws a SceneFailure
//                                and the previous render stays
//   frame(piece, seconds)        writes the draft render's frame at `seconds` into work/frames/,
//                                refusing a render any of whose clips was made from another draft;
//                                resolves to { file, scene }
//   SceneFailure                 the refusal of a scene that failed to render: its scene, its log
//                                file and Manim's last 40 log lines
//   clock(seconds)               M:SS.s, as 1:05.0
//   runTool(command, args, what) runs ffmpeg or ffprobe to its end and resolves to its stdout; a
//                                failure throws, naming `what` it was doing
import { spawn } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { delimiter, dirname, join } from "node:path";
import { ffmpegInstall, manimInstall } from "../../doctor.mjs";
import { draftHash, readJson, writeAtomic } from "../../files.mjs";
import { MediaError } from "../../home.mjs";
import { paths } from "../../piece.mjs";

// Manim's quality flag and the directory under videos/scenes/ it writes the clip to.
const qualities = {
  draft: { flag: "-ql", dir: "480p15" },
  final: { flag: "-qh", dir: "1080p60" },
};
const logLines = 40;

export class SceneFailure extends MediaError {
  constructor(scene, log, tail) {
    super(`media: scene ${scene} failed to render (Manim's whole log: ${log}); its last ${logLines} lines:\n${tail.join("\n")}`);
    this.scene = scene;
    this.log = log;
    this.tail = tail;
  }
}

export function clock(seconds) {
  const tenths = Math.round(seconds * 10);
  const rest = tenths % 600;
  return `${Math.floor(tenths / 600)}:${String(Math.floor(rest / 10)).padStart(2, "0")}.${rest % 10}`;
}

function onPath(name) {
  for (const dir of (process.env.PATH ?? "").split(delimiter)) {
    if (dir === "") continue;
    try {
      accessSync(join(dir, name), constants.X_OK);
      return true;
    } catch {
      // not in this directory
    }
  }
  return false;
}

export function needTools(names) {
  const missing = names.filter((name) => !onPath(name));
  if (missing.length === 0) return;
  const install = (name) => (name === "manim" ? manimInstall : ffmpegInstall());
  const lines = missing.map((name) => `media: ${name} is not on PATH; install it with: ${install(name)}`);
  throw new MediaError([...lines, "media: the video kind needs Manim and ffmpeg, and installs neither; media doctor lists each tool"].join("\n"));
}

const className = /^[A-Za-z_][A-Za-z0-9_]*$/;
const shape = 'draft/scenes.json must be {"scenes": ["<Class>", ...]}, each a Python class name, at least one and none twice';

export function sceneList(piece) {
  const draft = paths.draft(piece);
  const listFile = join(draft, "scenes.json");
  if (!existsSync(listFile)) return { scenes: [], problems: ['draft/scenes.json is missing; it lists the scenes in playing order, as {"scenes": ["<Class>", ...]}'] };
  let scenes;
  try {
    scenes = JSON.parse(readFileSync(listFile, "utf8")).scenes;
  } catch {
    scenes = undefined;
  }
  const good = Array.isArray(scenes) && scenes.length > 0 && scenes.every((name) => typeof name === "string" && className.test(name)) && new Set(scenes).size === scenes.length;
  if (!good) return { scenes: [], problems: [shape] };
  const source = join(draft, "scenes.py");
  if (!existsSync(source)) return { scenes, problems: ["draft/scenes.py is missing; it holds a Manim Scene class for each scene draft/scenes.json names"] };
  const classes = new Set([...readFileSync(source, "utf8").matchAll(/^class\s+([A-Za-z_]\w*)\s*[(:]/gm)].map((match) => match[1]));
  return { scenes, problems: scenes.filter((name) => !classes.has(name)).map((name) => `draft/scenes.json names ${name}, which draft/scenes.py has no class of`) };
}

// A child this process runs ends with it, so an interrupted render leaves no Manim running.
const children = new Set();
process.on("exit", () => {
  for (const child of children) child.kill();
});

// Runs a tool to its end: its exit code, its stdout, and stdout and stderr as they came.
function run(command, args, options = {}) {
  return new Promise((resolve) => {
    const child = spawn(command, args, { ...options, stdio: ["ignore", "pipe", "pipe"] });
    children.add(child);
    const out = [];
    const all = [];
    child.stdout.on("data", (chunk) => {
      out.push(chunk);
      all.push(chunk);
    });
    child.stderr.on("data", (chunk) => all.push(chunk));
    child.on("error", (error) => {
      children.delete(child);
      resolve({ code: null, stdout: "", all: error.message });
    });
    child.on("close", (code) => {
      children.delete(child);
      resolve({ code, stdout: Buffer.concat(out).toString("utf8"), all: Buffer.concat(all).toString("utf8") });
    });
  });
}

export async function runTool(command, args, what) {
  const result = await run(command, args);
  if (result.code !== 0) {
    const said = result.all.trim().split("\n").slice(-5).join("\n");
    throw new MediaError(`media: ${command} failed ${what}${said ? `:\n${said}` : ""}`);
  }
  return result.stdout;
}

const clipOf = (piece, quality, scene) => join(paths.work(piece), "manim", "videos", "scenes", qualities[quality].dir, `${scene}.mp4`);

// work/manim/<quality>.clips.json: the hash of the draft each scene's clip was made from, written as
// each clip is made, so a render that joins an earlier clip knows which draft it shows.
const clipDraftsOf = (piece, quality) => join(paths.work(piece), "manim", `${quality}.clips.json`);

export async function render(piece, { quality = "draft", only } = {}) {
  needTools(["manim", "ffmpeg", "ffprobe"]);
  const { scenes, problems } = sceneList(piece);
  if (problems.length > 0) throw new MediaError(problems.map((problem) => `media: ${problem}`).join("\n"));
  const named = only ?? scenes;
  const unknown = named.filter((name) => !scenes.includes(name));
  if (unknown.length > 0) throw new MediaError(`media: --scenes names ${unknown.join(", ")}, which draft/scenes.json does not; media --help shows the usage`, 2);
  const unrendered = scenes.filter((name) => !named.includes(name) && !existsSync(clipOf(piece, quality, name)));
  if (unrendered.length > 0) {
    const both = scenes.filter((name) => named.includes(name) || unrendered.includes(name)).join(",");
    const which = unrendered.length === 1 ? `scene ${unrendered[0]} has` : `scenes ${unrendered.join(", ")} have`;
    throw new MediaError(`media: ${which} no ${quality} clip yet; render ${unrendered.length === 1 ? "it" : "them"} too (--scenes ${both}) or render every scene (no --scenes)`);
  }

  const hash = draftHash(paths.draft(piece));
  const work = paths.work(piece);
  const logs = join(work, "manim", "logs");
  mkdirSync(logs, { recursive: true });
  const clipDrafts = readJson(clipDraftsOf(piece, quality)) ?? {};
  for (const scene of scenes.filter((name) => named.includes(name))) {
    const clip = clipOf(piece, quality, scene);
    // No clip of an earlier render may stand in for one this render failed to write.
    delete clipDrafts[scene];
    writeAtomic(clipDraftsOf(piece, quality), `${JSON.stringify(clipDrafts, null, 2)}\n`);
    rmSync(clip, { force: true });
    const log = join(logs, `${scene}.log`);
    const args = ["render", qualities[quality].flag, "--format", "mp4", "--media_dir", join(work, "manim"), "draft/scenes.py", scene];
    // No __pycache__ in draft/, which would change the draft's hash.
    const result = await run("manim", args, { cwd: piece.dir, env: { ...process.env, PYTHONDONTWRITEBYTECODE: "1" } });
    writeFileSync(log, result.all);
    if (result.code !== 0 || !existsSync(clip)) {
      const lines = result.all.replace(/\n+$/, "").split("\n");
      if (result.code === 0) lines.push(`(Manim exited 0 but wrote no ${clip})`);
      throw new SceneFailure(scene, log, lines.slice(-logLines));
    }
    clipDrafts[scene] = hash;
    writeAtomic(clipDraftsOf(piece, quality), `${JSON.stringify(clipDrafts, null, 2)}\n`);
  }

  const clips = scenes.map((name) => clipOf(piece, quality, name));
  const times = [];
  let start = 0;
  for (const [i, name] of scenes.entries()) {
    const length = Number((await runTool("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", clips[i]], `reading the length of scene ${name}'s clip`)).trim());
    if (!(length > 0)) throw new MediaError(`media: ffprobe gave no length for scene ${name}'s clip ${clips[i]}`);
    const end = Math.round((start + length) * 1000) / 1000;
    times.push({ name, start, end, draft_sha256: clipDrafts[name] ?? null });
    start = end;
  }

  const renderDir = join(work, "render");
  mkdirSync(renderDir, { recursive: true });
  const file = join(renderDir, `${quality}.mp4`);
  const list = join(renderDir, `.${quality}.${process.pid}.concat.txt`);
  const temporary = join(renderDir, `.${quality}.${process.pid}.mp4`);
  writeFileSync(list, `${clips.map((clip) => `file '${clip.replaceAll("'", "'\\''")}'`).join("\n")}\n`);
  try {
    await runTool("ffmpeg", ["-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", list, "-c", "copy", "-movflags", "+faststart", "-f", "mp4", temporary], "joining the scenes");
    renameSync(temporary, file);
  } finally {
    rmSync(list, { force: true });
    rmSync(temporary, { force: true });
  }
  // The render is of the draft only when every clip in it was made from the draft.
  const whole = times.every((scene) => scene.draft_sha256 === hash) ? hash : null;
  writeAtomic(join(renderDir, `${quality}.json`), `${JSON.stringify({ draft_sha256: whole, scenes: times }, null, 2)}\n`);
  return { file, clips, scenes: times };
}

export async function frame(piece, seconds) {
  needTools(["ffmpeg"]);
  const renderDir = join(paths.work(piece), "render");
  const video = join(renderDir, "draft.mp4");
  const record = readJson(join(renderDir, "draft.json"));
  if (!record || !existsSync(video)) throw new MediaError(`media: ${piece.name} has no draft render yet; run media render first`);
  const hash = draftHash(paths.draft(piece));
  if (record.draft_sha256 !== hash) {
    const earlier = record.scenes.filter((each) => each.draft_sha256 !== hash).map((each) => each.name);
    if (earlier.length === record.scenes.length) throw new MediaError(`media: the draft of ${piece.name} changed since its draft render; run media render first`);
    const which = earlier.length === 1 ? `scene ${earlier[0]}'s clip` : `the clips of scenes ${earlier.join(", ")}`;
    throw new MediaError(`media: the draft render of ${piece.name} joins ${which} from an earlier draft; run media render first`);
  }
  const total = record.scenes.at(-1).end;
  if (seconds >= total) throw new MediaError(`media: ${clock(seconds)} is past the end of the draft render of ${piece.name}, which lasts ${clock(total)}`);
  const scene = record.scenes.find((each) => seconds < each.end);
  const file = join(paths.work(piece), "frames", `${seconds}.png`);
  mkdirSync(dirname(file), { recursive: true });
  rmSync(file, { force: true });
  await runTool("ffmpeg", ["-v", "error", "-y", "-ss", String(seconds), "-i", video, "-frames:v", "1", "-update", "1", file], `taking the frame at ${clock(seconds)}`);
  if (!existsSync(file)) throw new MediaError(`media: ffmpeg wrote no frame at ${clock(seconds)} of ${video}`);
  return { file, scene };
}
