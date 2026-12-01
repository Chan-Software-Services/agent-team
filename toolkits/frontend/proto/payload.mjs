// The stored selections, <runtime dir>/selections/<id>/, one directory a selection.v1 payload
// (selection.v1.schema.json), directories mode 0700 and files 0600, and the one way a payload is
// written. A selection is collected into .<id>.partial/ and renamed once it is whole, so a listed
// one always is.
//
//   const store = selectionStore(runtimeDir)
//   store.sweep()                removes every .partial directory, left by a host that was killed
//   await store.add(fill)        a new selection: awaits fill({ dir, id, time }), which writes the
//                                payload into `dir`, its selection.json last (writeSelection), then
//                                lists it, removes the oldest past 20 and answers { id, ...what fill
//                                answered }; a fill that throws leaves nothing. `id` is
//                                "<UTC YYYYMMDD-HHMMSS>-<n>", n this host's count from 1
//   store.list()                 [{ id, time, source, target, url, items, more, prompt }], newest
//                                first, `items` their number, `prompt` the first line of the
//                                overlay's words, at most 120 characters, or null
//   store.find(id?)              { id, dir, selection } of that selection, or of the newest with no
//                                id, or null
//   writeFile(dir, name, content)   a file of a payload, its directories made, 0600 and 0700
//   writeSelection(dir, selection)  selection.json, once it passes the schema; throws the schema's
//                                first error, writing nothing
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

const kept = 20;
const idForm = /^\d{8}-\d{6}-[1-9]\d*$/;
const listedPromptLength = 120;

const schema = new URL("selection.v1.schema.json", import.meta.url);
// The schema's checker, from the toolkits' own packages (servers/install).
const ajv = new URL("../../../servers/node_modules/ajv/dist/2020.js", import.meta.url);
let validator;

async function check(selection) {
  if (!validator) {
    const { default: Ajv2020 } = await import(ajv);
    validator = new Ajv2020({ strict: true, allowUnionTypes: true }).compile(JSON.parse(readFileSync(schema, "utf8")));
  }
  if (!validator(selection)) {
    const [first] = validator.errors;
    throw new Error(`the selection collected fails its schema: ${first.instancePath || "/"} ${first.message}`);
  }
}

export function writeFile(dir, name, content) {
  const path = join(dir, name);
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  writeFileSync(path, content, { mode: 0o600 });
}

export async function writeSelection(dir, selection) {
  await check(selection);
  writeFile(dir, "selection.json", `${JSON.stringify(selection, null, 2)}\n`);
}

// 2026-11-25T09:08:07.123Z -> 20261125-090807
const stamp = (now) => now.toISOString().slice(0, 19).replace(/[-:]/g, "").replace("T", "-");

const countOf = (id) => Number(id.slice(id.lastIndexOf("-") + 1));

export function selectionStore(runtimeDir) {
  const root = join(runtimeDir, "selections");
  let count = 0;
  const names = () => (existsSync(root) ? readdirSync(root) : []);
  const read = (id) => {
    try {
      const dir = join(root, id);
      return { id, dir, selection: JSON.parse(readFileSync(join(dir, "selection.json"), "utf8")) };
    } catch {
      return null;
    }
  };
  const stored = () => names()
    .filter((name) => idForm.test(name))
    .map(read)
    .filter(Boolean)
    .sort((a, b) => b.selection.time.localeCompare(a.selection.time) || countOf(b.id) - countOf(a.id));

  return {
    sweep() {
      for (const name of names()) {
        if (name.endsWith(".partial")) rmSync(join(root, name), { recursive: true, force: true });
      }
    },
    async add(fill) {
      mkdirSync(root, { recursive: true, mode: 0o700 });
      const now = new Date();
      let id;
      do id = `${stamp(now)}-${++count}`;
      while (existsSync(join(root, id)));
      const partial = join(root, `.${id}.partial`);
      mkdirSync(partial, { mode: 0o700 });
      let answer;
      try {
        answer = await fill({ dir: partial, id, time: now.toISOString() });
        renameSync(partial, join(root, id));
      } catch (error) {
        rmSync(partial, { recursive: true, force: true });
        throw error;
      }
      for (const old of stored().slice(kept)) rmSync(old.dir, { recursive: true, force: true });
      return { id, ...answer };
    },
    list() {
      return stored().map(({ id, selection }) => ({
        id,
        time: selection.time,
        source: selection.source,
        target: selection.target,
        url: selection.url,
        items: selection.items.length,
        more: selection.more,
        prompt: selection.prompt.typedIn === "overlay" ? selection.prompt.text.split("\n")[0].slice(0, listedPromptLength) : null,
      }));
    },
    find(id) {
      if (id === undefined) return stored()[0] ?? null;
      return idForm.test(id) ? read(id) : null;
    },
  };
}
