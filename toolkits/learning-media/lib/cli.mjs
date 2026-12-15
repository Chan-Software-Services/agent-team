// The media command's dispatch: each command's arguments, its checks and its output. scripts/media
// is a thin entry and its header the usage; the work is in the modules beside this one.
//
//   main(argv)   runs one command and resolves to its exit code: 0 done, 1 refused or a check
//                failed, 2 usage error
import { spawn } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, relative, resolve } from "node:path";
import { parseArgs } from "node:util";
import { doctor } from "./doctor.mjs";
import { draftFiles, draftHash, placeholder, readJson, sha256, writeAtomic } from "./files.mjs";
import { existingHome, homePath, homeRefusal, MediaError, toolkitDir } from "./home.mjs";
import { withLock } from "./lock.mjs";
import { allPieces, parsePiece, paths, readPiece, readText, writePiece } from "./piece.mjs";
import { noteLine, readNotes } from "./review/notes.mjs";
import { titleOf } from "./review/views.mjs";
import { idleSeconds, reviewRecord, reviewUrl, serverRuns, startReview, stopReview } from "./review/review.mjs";
import { checkOf, lookHeading, lookOf, lookWritten, nextStep, outlineState, sentNotes, unanswered } from "./rounds.mjs";

const print = (line) => process.stdout.write(`${line}\n`);
const usage = (message) => new MediaError(`media: ${message}; media --help shows the usage`, 2);

function usageText() {
  const lines = readFileSync(join(toolkitDir, "scripts", "media"), "utf8").split("\n").slice(1);
  const header = [];
  for (const line of lines) {
    if (!line.startsWith("//")) break;
    header.push(line.replace(/^\/\/ ?/, ""));
  }
  return header.join("\n");
}

function parse(args, options, positionals) {
  let parsed;
  try {
    parsed = parseArgs({ args, options, allowPositionals: true, strict: true });
  } catch (error) {
    throw usage(error.message.split("\n")[0].replace(/\.$/, ""));
  }
  if (parsed.positionals.length !== positionals.length) {
    throw usage(`this command takes ${positionals.map((name) => `<${name}>`).join(" ") || "no argument"}`);
  }
  return { values: parsed.values, positionals: parsed.positionals };
}

// The lock's file goes in the piece's directory, so a piece that does not exist is refused, by
// readPiece's "no piece" line, before the lock is taken.
function locked(piece, work) {
  readPiece(piece);
  return withLock(piece, work);
}

async function onePiece(args, options = {}) {
  const { values, positionals } = parse(args, options, ["piece"]);
  homePath(); // A relative home is a usage error before anything else.
  const home = existingHome();
  return { piece: await parsePiece(home, positionals[0]), values };
}

function needApprovedOutline(piece, data) {
  const state = outlineState(piece, data);
  if (state === "missing") throw new MediaError(`media: ${piece.name} has no outline yet; write outline.md, then Daniel approves it (media approve)`);
  if (state === "unapproved") throw new MediaError(`media: the outline of ${piece.name} is not approved yet; Daniel approves it first (media approve)`);
  if (state === "changed") throw new MediaError(`media: the outline of ${piece.name} changed since its approval; Daniel approves it again (media approve)`);
}

function needDraft(piece) {
  if (draftFiles(paths.draft(piece)).length === 0) throw new MediaError(`media: ${piece.name} has no draft yet; write it in ${paths.draft(piece)}`);
}

const refuseExisting = (piece) => {
  if (existsSync(piece.dir)) throw new MediaError(`media: ${piece.name} already exists in ${piece.home}; media status ${piece.name} says where it is`);
};

// Builds the piece beside its place and moves it in whole, so a failure or a kill leaves no half
// piece and the rerun is safe; the build's name is no slug, so no command lists it. fill(built)
// writes the files into built.dir, which holds draft/, rounds/ and export/, and returns the title.
function buildPiece(piece, fill) {
  mkdirSync(join(piece.home, piece.module.plural), { recursive: true });
  const build = mkdtempSync(join(piece.home, piece.module.plural, ".new-"));
  try {
    const built = { ...piece, dir: build };
    for (const dir of ["draft", "rounds", "export"]) mkdirSync(join(build, dir));
    const title = fill(built);
    writePiece(built, {
      format: 1,
      kind: piece.kind,
      slug: piece.slug,
      title,
      created: new Date().toISOString(),
      round: null,
      outline_approval: null,
      exported: null,
    });
    renameSync(build, piece.dir);
  } catch (error) {
    rmSync(build, { recursive: true, force: true });
    throw error;
  }
}

// The home, with its .gitignore that keeps each piece's work/ (screenshots, the review server's
// record) out of a repository Daniel may make of it.
function makeHome(home) {
  mkdirSync(home, { recursive: true });
  const ignore = join(home, ".gitignore");
  if (!existsSync(ignore)) writeFileSync(ignore, "*/*/work/\n");
}

async function commandNew(args) {
  const { values, positionals } = parse(args, { title: { type: "string" } }, ["kind", "slug"]);
  const home = homePath();
  const piece = await parsePiece(home, `${positionals[0]}/${positionals[1]}`);
  const refusal = homeRefusal(home);
  if (refusal) throw new MediaError(refusal);
  refuseExisting(piece);
  makeHome(home);
  buildPiece(piece, (built) => {
    writeAtomic(paths.brief(built), piece.module.briefTemplate);
    return values.title ?? piece.slug;
  });
  print(`media: made ${piece.name} in ${piece.dir}; next: write the brief`);
  return 0;
}

// The kind's worked example, as a piece at its first round's draft with its outline not yet
// approved: examples/rerun walks it from there.
async function commandExample(args) {
  const { positionals } = parse(args, {}, ["kind", "media home"]);
  const raw = positionals[1];
  const home = resolve(raw === "~" ? homedir() : raw.startsWith("~/") ? join(homedir(), raw.slice(2)) : raw);
  const piece = await parsePiece(home, `${positionals[0]}/example`);
  const refusal = homeRefusal(home, "give media example a media home outside it");
  if (refusal) throw new MediaError(refusal);
  const example = join(toolkitDir, "examples", piece.kind);
  if (!existsSync(join(example, "round-1"))) throw new MediaError(`media: the ${piece.kind} kind has no worked example yet`);
  refuseExisting(piece);
  makeHome(home);
  buildPiece(piece, (built) => {
    for (const file of ["brief.md", "outline.md"]) copyFileSync(join(example, file), join(built.dir, file));
    let title = piece.slug;
    for (const file of readdirSync(join(example, "round-1")).sort()) {
      copyFileSync(join(example, "round-1", file), join(built.dir, "draft", file));
      if (title !== piece.slug) continue;
      if (file.endsWith(".json")) title = readJson(join(example, "round-1", file)).title ?? title;
      else if (file.endsWith(".html")) title = titleOf(readFileSync(join(example, "round-1", file), "utf8")) || title;
    }
    return title;
  });
  print(`media: made ${piece.name} in ${piece.dir} from the ${piece.kind}'s worked example, its round 1 draft in draft/; next: with LEARNING_MEDIA_HOME=${home}, Daniel approves the outline (media approve ${piece.name})`);
  return 0;
}

async function commandStatus(args) {
  const { positionals } = parse(args, {}, args.length > 0 ? ["piece"] : []);
  const home = existingHome();
  const pieces = positionals.length > 0 ? [await parsePiece(home, positionals[0])] : await allPieces(home);
  if (pieces.length === 0) {
    print(`media: no piece in ${home} yet; media new <kind> <slug> makes one`);
    return 0;
  }
  for (const piece of pieces) {
    const data = readPiece(piece);
    const round = data.round === null ? "no round yet" : `round ${data.round}`;
    print(`${piece.name}, ${round}: ${nextStep(piece, data)}`);
  }
  return 0;
}

async function commandApprove(args) {
  const { piece } = await onePiece(args);
  return locked(piece, async () => {
    const data = readPiece(piece);
    if (outlineState(piece, data) === "missing") throw new MediaError(`media: ${piece.name} has no outline yet; write outline.md first`);
    const approval = { at: new Date().toISOString(), sha256: sha256(readFileSync(paths.outline(piece))) };
    const round = data.round ?? 1;
    writePiece(piece, { ...data, round, outline_approval: approval });
    print(`media: approved the outline of ${piece.name} (sha256 ${approval.sha256}), round ${round}; next: write the draft`);
    return 0;
  });
}

// The round a check of the current draft belongs to: the same round for an unchanged draft or for
// a round with no sent notes, else the next one, once each sent note has its answer.
function roundOfCheck(piece, data, hash) {
  const n = data.round;
  if (checkOf(piece, n)?.draft_sha256 === hash || sentNotes(piece, n).length === 0) return n;
  const missing = unanswered(piece, n);
  if (missing.length > 0) {
    throw new MediaError(`media: rounds/${n}/revision.md answers no note ${missing.join(", ")}; add a line "- <note id>: <what changed, or why not>" for each, then media check`);
  }
  return n + 1;
}

function checkText(piece, n, hash, at, problems, shots, look) {
  const lines = [`# Check of ${piece.name}, round ${n}`, "", `Draft: sha256 ${hash}`, `Checked: ${at}`, `Result: ${problems.length === 0 ? "passed" : "failed"}`, "", "## Problems", ""];
  lines.push(...(problems.length === 0 ? ["None."] : problems.map((problem) => `- ${problem}`)), "", "## Screenshots to look at", "");
  lines.push(...(shots.length === 0 ? ["None: the check stopped before taking any."] : shots.map((shot) => `- ${shot.label}: ${shot.path}`)), "", lookHeading);
  return `${lines.join("\n")}\n${look ?? `\n${placeholder}\n`}`;
}

async function commandCheck(args) {
  const { piece } = await onePiece(args);
  return locked(piece, async () => {
    const data = readPiece(piece);
    needApprovedOutline(piece, data);
    needDraft(piece);
    const hash = draftHash(paths.draft(piece));
    const n = roundOfCheck(piece, data, hash);
    const roundDir = paths.round(piece, n);
    const earlier = checkOf(piece, n);
    const look = earlier?.draft_sha256 === hash ? lookOf(readText(join(roundDir, "check.md"))) : undefined;
    const { problems, shots } = await piece.module.selfCheck(piece);
    const at = new Date().toISOString();
    // check.json last, so a check killed on the way leaves no passing check of this draft.
    writeAtomic(join(roundDir, "check.md"), checkText(piece, n, hash, at, problems, shots, look));
    writeAtomic(join(roundDir, "check.json"), `${JSON.stringify({ draft_sha256: hash, passed: problems.length === 0, at, problems }, null, 2)}\n`);
    if (n !== data.round) writePiece(piece, { ...readPiece(piece), round: n });
    const where = relative(piece.dir, join(roundDir, "check.md"));
    if (problems.length > 0) {
      print(`media: the check of ${piece.name}, round ${n}, failed with ${problems.length} problem${problems.length === 1 ? "" : "s"}:`);
      for (const problem of problems) print(`- ${problem}`);
      print(`media: fix the draft and run media check again; ${where} lists them`);
      return 1;
    }
    print(`media: the check of ${piece.name}, round ${n}, passed; look at each screenshot ${where} lists and write your look there`);
    return 0;
  });
}

// The current draft's passing check and the agent's look, which media review and media export need.
function needPassingCheck(piece, data, command) {
  needApprovedOutline(piece, data);
  needDraft(piece);
  const n = data.round;
  const hash = draftHash(paths.draft(piece));
  const check = checkOf(piece, n);
  if (!check || check.draft_sha256 !== hash || !check.passed) {
    throw new MediaError(`media: the current draft of ${piece.name} has no passing check in round ${n}; run media check first`);
  }
  if (!lookWrittenIn(piece, n)) throw new MediaError(`media: write your look into rounds/${n}/check.md before media ${command}`);
  return { n, hash };
}

async function commandExport(args) {
  const { piece } = await onePiece(args);
  return locked(piece, async () => {
    const data = readPiece(piece);
    const { n, hash } = needPassingCheck(piece, data, "export");
    const { file, data: bytes } = await piece.module.exportPiece(piece);
    writeAtomic(join(piece.dir, file), bytes);
    writePiece(piece, { ...data, exported: { at: new Date().toISOString(), round: n, sha256: hash, file } });
    await stopReview(piece);
    print(join(piece.dir, file));
    return 0;
  });
}

// media render and media frame work on a video alone.
function needVideo(piece, command) {
  if (piece.kind !== "video") throw usage(`media ${command} is for a video, and ${piece.name} is a${/^[aeiou]/.test(piece.kind) ? "n" : ""} ${piece.kind}`);
}

async function commandRender(args) {
  const { piece, values } = await onePiece(args, { scenes: { type: "string" }, quality: { type: "string", default: "draft" } });
  if (!["draft", "final"].includes(values.quality)) throw usage("--quality is draft or final");
  needVideo(piece, "render");
  const only = values.scenes?.split(",").map((name) => name.trim()).filter(Boolean);
  if (only?.length === 0) throw usage("--scenes takes scene class names, as --scenes Intro,Proof");
  return locked(piece, async () => {
    const data = readPiece(piece);
    needApprovedOutline(piece, data);
    needDraft(piece);
    const { clock } = piece.module;
    const { file, scenes } = await piece.module.render(piece, { quality: values.quality, only });
    print(`media: rendered ${piece.name} at ${values.quality} quality, ${clock(scenes.at(-1).end)} long: ${file}`);
    for (const scene of scenes) print(`- ${scene.name}: ${clock(scene.start)} to ${clock(scene.end)}`);
    return 0;
  });
}

// M:SS or seconds, each with an optional fraction, in seconds.
function timeOf(text) {
  const clock = /^(\d+):([0-5]\d(?:\.\d+)?)$/.exec(text);
  if (clock) return Number(clock[1]) * 60 + Number(clock[2]);
  if (/^\d+(?:\.\d+)?$/.test(text)) return Number(text);
  throw usage(`${text} is no time; give M:SS or seconds, as 1:05 or 65`);
}

async function commandFrame(args) {
  const { positionals } = parse(args, {}, ["piece", "M:SS | seconds"]);
  homePath();
  const piece = await parsePiece(existingHome(), positionals[0]);
  needVideo(piece, "frame");
  const at = timeOf(positionals[1]);
  return locked(piece, async () => {
    const { clock } = piece.module;
    const { file, scene } = await piece.module.frame(piece, at);
    print(`media: the draft's frame at ${clock(at)}, in scene ${scene.name} (${clock(scene.start)} to ${clock(scene.end)}): ${file}`);
    return 0;
  });
}

// A positive number of seconds from the environment, or a usage error naming the variable.
function seconds(name, value) {
  if (!(Number.isFinite(value) && value > 0)) throw usage(`${name} must be a positive number of seconds`);
  return value;
}

// Opens the URL in the desktop's browser; a missing opener is said on stderr, and the command
// still succeeds, the URL printed.
async function openUrl(url) {
  const opener = process.platform === "darwin" ? "open" : "xdg-open";
  const problem = await new Promise((resolve) => {
    const child = spawn(opener, [url], { detached: true, stdio: "ignore" });
    child.on("spawn", () => {
      child.unref();
      resolve(null);
    });
    child.on("error", (error) => resolve(error.message));
  });
  if (problem) process.stderr.write(`media: could not open the review page (${problem}); open the URL yourself\n`);
}

async function commandReview(args) {
  const { piece, values } = await onePiece(args, { stop: { type: "boolean" }, "no-open": { type: "boolean" } });
  if (values.stop && values["no-open"]) throw usage("--stop takes no --no-open");
  if (values.stop) {
    const stopped = await locked(piece, () => stopReview(piece));
    print(stopped ? `media: ended the review server of ${piece.name}` : `media: no review server runs for ${piece.name}`);
    return 0;
  }
  seconds("LEARNING_MEDIA_REVIEW_IDLE_SECONDS", idleSeconds(process.env));
  const record = await locked(piece, async () => {
    const data = readPiece(piece);
    const { n } = needPassingCheck(piece, data, "review");
    return (await startReview(piece, n)).record;
  });
  const url = reviewUrl(record);
  print(`media: review page for ${piece.name}, round ${record.round}: ${url}`);
  if (!values["no-open"]) await openUrl(url);
  return 0;
}

const waitSeconds = (env) => seconds("LEARNING_MEDIA_NOTES_WAIT_SECONDS", env.LEARNING_MEDIA_NOTES_WAIT_SECONDS === undefined ? 3600 : Number(env.LEARNING_MEDIA_NOTES_WAIT_SECONDS));
const spell = (count, unit) => `${count} ${unit}${count === 1 ? "" : "s"}`;
const spellSeconds = (total) => (total % 60 === 0 ? spell(total / 60, "minute") : spell(total, "second"));

async function commandNotes(args) {
  const { piece, values } = await onePiece(args, { wait: { type: "boolean" }, round: { type: "string" } });
  if (values.round !== undefined && !/^[1-9]\d*$/.test(values.round)) throw usage("--round takes a round number, 1 or more");
  const limit = values.wait ? waitSeconds(process.env) : 0;
  const n = values.round === undefined ? readPiece(piece).round : Number(values.round);
  if (n === null) throw new MediaError(`media: ${piece.name} has no round yet; media check starts round 1`);

  // work/notes-seen.json: by round number, the last batch of that round media notes printed, so
  // --wait ends only on a batch the agent has not read, and reading one round leaves another's mark.
  const seenFile = join(paths.work(piece), "notes-seen.json");
  const seenAll = () => readJson(seenFile) ?? {};
  const seenOf = () => (Object.hasOwn(seenAll(), n) ? seenAll()[n] : 0);
  const sent = () => readNotes(piece, n).filter((note) => note.sent);
  const markSeen = (notes) => {
    const batch = Math.max(seenOf(), ...notes.map((note) => note.batch));
    mkdirSync(paths.work(piece), { recursive: true });
    writeAtomic(seenFile, `${JSON.stringify({ ...seenAll(), [n]: batch })}\n`);
  };

  if (!values.wait) {
    const notes = sent();
    if (notes.length === 0) print(`media: no note of round ${n} of ${piece.name} is sent yet`);
    for (const note of notes) print(noteLine(note));
    if (notes.length > 0) markSeen(notes);
    return 0;
  }

  const ends = Date.now() + limit * 1000;
  let waited = false;
  for (;;) {
    const fresh = sent().filter((note) => note.batch > seenOf());
    if (fresh.length > 0) {
      print(`media: a new batch of notes on ${piece.name}, round ${n}:`);
      for (const note of fresh) print(noteLine(note));
      markSeen(fresh);
      return 0;
    }
    const record = reviewRecord(piece);
    if (!serverRuns(record) || record.round !== n) {
      print(waited ? `media: the review server of ${piece.name} ended with no new batch of notes; media review starts it again` : `media: no review server runs for ${piece.name}; media review starts one`);
      return 0;
    }
    if (Date.now() >= ends) {
      print(`media: no new batch of notes on ${piece.name} in ${spellSeconds(limit)}; run media notes --wait again`);
      return 0;
    }
    waited = true;
    await new Promise((resolve) => setTimeout(resolve, Math.min(250, Math.max(0, ends - Date.now()))));
  }
}

async function commandDoctor(args) {
  parse(args, {}, []);
  return doctor(process.env, print);
}

const lookWrittenIn = (piece, n) => lookWritten(readText(join(paths.round(piece, n), "check.md")));

const commands = {
  doctor: commandDoctor,
  new: commandNew,
  example: commandExample,
  status: commandStatus,
  approve: commandApprove,
  render: commandRender,
  check: commandCheck,
  frame: commandFrame,
  review: commandReview,
  notes: commandNotes,
  export: commandExport,
};

export async function main(argv) {
  const [command, ...args] = argv;
  try {
    if (command === undefined) throw usage("name a command");
    if (["--help", "-h", "help"].includes(command)) {
      print(usageText());
      return 0;
    }
    const run = commands[command];
    if (!run) throw usage(`no command ${command}`);
    return await run(args);
  } catch (error) {
    if (error instanceof MediaError) {
      process.stderr.write(`${error.message}\n`);
      return error.code;
    }
    process.stderr.write(`media: ${error.stack ?? error}\n`);
    return 1;
  }
}
