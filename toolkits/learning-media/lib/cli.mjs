// The media command's dispatch: each command's arguments, its checks and its output. scripts/media
// is a thin entry and its header the usage; the work is in the modules beside this one.
//
//   main(argv)   runs one command and resolves to its exit code: 0 done, 1 refused or a check
//                failed, 2 usage error
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { parseArgs } from "node:util";
import { doctor } from "./doctor.mjs";
import { draftFiles, draftHash, placeholder, sha256, writeAtomic } from "./files.mjs";
import { existingHome, homePath, homeRefusal, MediaError, toolkitDir } from "./home.mjs";
import { withLock } from "./lock.mjs";
import { allPieces, parsePiece, paths, readPiece, readText, writePiece } from "./piece.mjs";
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

async function commandNew(args) {
  const { values, positionals } = parse(args, { title: { type: "string" } }, ["kind", "slug"]);
  const home = homePath();
  const piece = await parsePiece(home, `${positionals[0]}/${positionals[1]}`);
  const refusal = homeRefusal(home);
  if (refusal) throw new MediaError(refusal);
  if (existsSync(piece.dir)) throw new MediaError(`media: ${piece.name} already exists in ${home}; media status ${piece.name} says where it is`);
  mkdirSync(home, { recursive: true });
  const ignore = join(home, ".gitignore");
  if (!existsSync(ignore)) writeFileSync(ignore, "*/*/work/\n");
  for (const dir of ["draft", "rounds", "export"]) mkdirSync(join(piece.dir, dir), { recursive: true });
  writeAtomic(paths.brief(piece), piece.module.briefTemplate);
  writePiece(piece, {
    format: 1,
    kind: piece.kind,
    slug: piece.slug,
    title: values.title ?? piece.slug,
    created: new Date().toISOString(),
    round: null,
    outline_approval: null,
    exported: null,
  });
  print(`media: made ${piece.name} in ${piece.dir}; next: write the brief`);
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
  return withLock(piece, async () => {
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
  return withLock(piece, async () => {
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

async function commandExport(args) {
  const { piece } = await onePiece(args);
  return withLock(piece, async () => {
    const data = readPiece(piece);
    needApprovedOutline(piece, data);
    needDraft(piece);
    const n = data.round;
    const hash = draftHash(paths.draft(piece));
    const check = checkOf(piece, n);
    if (!check || check.draft_sha256 !== hash || !check.passed) {
      throw new MediaError(`media: the current draft of ${piece.name} has no passing check in round ${n}; run media check first`);
    }
    if (!lookWrittenIn(piece, n)) throw new MediaError(`media: write your look into rounds/${n}/check.md before media export`);
    const { file, data: bytes } = await piece.module.exportPiece(piece);
    writeAtomic(join(piece.dir, file), bytes);
    writePiece(piece, { ...data, exported: { at: new Date().toISOString(), round: n, sha256: hash, file } });
    print(join(piece.dir, file));
    return 0;
  });
}

async function commandDoctor(args) {
  parse(args, {}, []);
  return doctor(process.env, print);
}

const lookWrittenIn = (piece, n) => lookWritten(readText(join(paths.round(piece, n), "check.md")));

const notYet = new Set(["review", "notes", "frame", "render", "example"]);

const commands = {
  doctor: commandDoctor,
  new: commandNew,
  status: commandStatus,
  approve: commandApprove,
  check: commandCheck,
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
    if (notYet.has(command)) throw new MediaError(`media: ${command} is not built yet; it comes with a later version of the toolkit`, 2);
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
