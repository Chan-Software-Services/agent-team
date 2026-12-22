// The quiz types, loaded in Node from the same classic scripts the built page runs, and the
// validation of a quiz.json.
//
//   typesDir              lib/kinds/quiz/types/, one <type>.js per type, beside its <type>.play.mjs
//   typeNames()           each type's name, from listing typesDir, sorted
//   loadTypes()           name -> { type, label, validate(q), check(q, answer), source, driver }:
//                         each script run in its own vm context, its results copied into this
//                         realm's values; a script whose type differs from its file name throws
//   validateQuiz(text)    { quiz, problems }: the quiz parsed (undefined when it is no JSON object),
//                         each problem one line, a question's prefixed with its id or position
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

export const typesDir = join(dirname(fileURLToPath(import.meta.url)), "types");
const idPattern = /^[a-z0-9-]+$/;

export function typeNames() {
  return readdirSync(typesDir)
    .filter((name) => /^[a-z0-9-]+\.js$/.test(name))
    .map((name) => name.slice(0, -".js".length))
    .sort();
}

// A value from the script's vm realm made a plain value of this one, so an array passes
// Array.isArray and deepEqual here.
const plain = (value) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)));

function loadType(name) {
  const file = join(typesDir, `${name}.js`);
  const source = readFileSync(file, "utf8");
  const registered = [];
  const context = vm.createContext({ registerQuizType: (definition) => registered.push(definition) });
  vm.runInContext(source, context, { filename: file });
  if (registered.length !== 1 || registered[0].type !== name) {
    throw new Error(`${file} must call registerQuizType once with type "${name}"`);
  }
  const definition = registered[0];
  // The question goes in as a copy made in the script's realm, so the script sees its own arrays.
  const inside = (value) => vm.runInContext(`(${JSON.stringify(value ?? null)})`, context);
  return {
    type: name,
    label: String(definition.label),
    validate: (q) => Array.from(plain(definition.validate(inside(q))) ?? [], String),
    check: (q, answer) => {
      const result = definition.check(inside(q), inside(answer));
      return { correct: Boolean(result.correct), shown: String(result.shown) };
    },
    source,
    driver: join(typesDir, `${name}.play.mjs`),
  };
}

let types;
export function loadTypes() {
  if (types) return types;
  types = new Map(typeNames().map((name) => [name, loadType(name)]));
  return types;
}

const isText = (value) => typeof value === "string" && value.trim() !== "";

function questionProblems(q, position, ids, all) {
  if (q === null || typeof q !== "object" || Array.isArray(q)) return [`question ${position}: must be an object`];
  const name = typeof q.id === "string" && q.id !== "" ? `question ${q.id}` : `question ${position}`;
  const problems = [];
  if (!(typeof q.id === "string" && idPattern.test(q.id))) problems.push("id must be lowercase letters, digits and \"-\"");
  else if (ids.has(q.id)) problems.push(`id ${q.id} is used twice`);
  else ids.add(q.id);
  if (!isText(q.prompt)) problems.push("prompt must be non-empty text");
  if (!isText(q.explanation)) problems.push("explanation must be non-empty text");
  if (q.source !== undefined && !isText(q.source)) problems.push("source, when there is one, must be non-empty text");
  const type = all.get(q.type);
  if (!type) problems.push(`type ${JSON.stringify(q.type ?? null)} is not one of ${[...all.keys()].join(", ")}`);
  else problems.push(...type.validate(q));
  return problems.map((problem) => `${name}: ${problem}`);
}

export function validateQuiz(text) {
  let quiz;
  try {
    quiz = JSON.parse(text);
  } catch (error) {
    return { quiz: undefined, problems: [`quiz.json is not JSON: ${error.message}`] };
  }
  if (quiz === null || typeof quiz !== "object" || Array.isArray(quiz)) return { quiz: undefined, problems: ["quiz.json must hold an object"] };
  const problems = [];
  if (quiz.format !== 1) problems.push("quiz.json: format must be 1");
  if (!isText(quiz.title)) problems.push("quiz.json: title must be non-empty text");
  if (typeof quiz.description !== "string") problems.push("quiz.json: description must be text");
  const shuffle = quiz.shuffle;
  if (shuffle === null || typeof shuffle !== "object" || typeof shuffle.questions !== "boolean" || typeof shuffle.options !== "boolean") {
    problems.push("quiz.json: shuffle must be {\"questions\": true or false, \"options\": true or false}");
  }
  if (!Array.isArray(quiz.questions) || quiz.questions.length === 0) {
    problems.push("quiz.json: questions must be a list of at least one");
    return { quiz, problems };
  }
  const all = loadTypes();
  const ids = new Set();
  quiz.questions.forEach((q, index) => problems.push(...questionProblems(q, index + 1, ids, all)));
  return { quiz, problems };
}
