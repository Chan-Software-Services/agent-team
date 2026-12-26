// `look compare`: the built screens beside the pictures picked. The pick's side is drawn again
// from the page or the text pick.json hashes, so a changed picture in the pick never passes for it.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { asJson, isObject, read, readJson, refuse, say, sha256, writeWhole } from "./common.mjs";
import { PICK, clearComparison, verifiedPick } from "./pick.mjs";
import { studio } from "./pictures.mjs";
import { serve } from "./server.mjs";
import { isPng, nameOf, sizeOf } from "./shots.mjs";

export async function compare({ head, options, built, differences: list }) {
  const pick = verifiedPick();
  const entries = named(pick, [...new Set(options)]);
  const pictures = builtPictures(entries, built, options);
  const differences = list === undefined ? [] : readDifferences(list, entries);

  const pairs = await paired(pick, entries, pictures);
  clearComparison();
  for (const { file, image } of pairs) {
    writeWhole(join(PICK, file), image);
    say(`wrote ${join(PICK, file)}`);
  }
  writeWhole(join(PICK, "compare.md"), threadText(head, entries, differences));
  // Last, since it says that the rest is there.
  writeWhole(join(PICK, "compare.json"), asJson({
    head, options: [...new Set(entries.map(({ option }) => option))],
    pairs: pairs.map(({ option, view, file, hash }) => ({ option, view, file, sha256: hash })),
    differences,
  }));
  say(`wrote ${join(PICK, "compare.json")} and compare.md: ${differences.length} `
    + `difference${differences.length === 1 ? "" : "s"}`);
}

const title = ({ option, view }) => `${option} ${view}`;

// The entries of the options, each with the name of its part.
function named(pick, options) {
  const held = pick.flatMap(({ part }) => part.options);
  const unknown = options.filter((option) => !held.includes(option));
  if (unknown.length) {
    refuse(...unknown.map((option) => `option ${option} is not picked: ${held.join(", ")}`));
  }
  return pick.flatMap(({ name, entries }) =>
    entries.filter(({ option }) => options.includes(option))
      .map((entry) => ({ ...entry, part: name })));
}

function builtPictures(entries, built, options) {
  const pictures = new Map();
  const wanted = new Set(entries.map(nameOf));
  const problems = [];
  for (const { name, path } of built) {
    if (!wanted.has(name)) problems.push(`${name} is no picture of ${options.join(", ")}`);
    else if (pictures.has(name)) problems.push(`${name} is given twice`);
    else {
      const picture = read(path, `built picture of ${name}`);
      if (!isPng(picture)) problems.push(`${path} is no PNG`);
      pictures.set(name, picture);
    }
  }
  for (const entry of entries) {
    if (!pictures.has(nameOf(entry)) && !problems.length) {
      problems.push(`no built picture of ${title(entry)}: --built ${nameOf(entry)}=<png>`);
    }
  }
  if (problems.length) refuse(...problems);
  return pictures;
}

function readDifferences(path, entries) {
  const list = readJson(path, "list of differences");
  if (!Array.isArray(list)) refuse(`${path} is no list of differences`);
  const compared = new Set(entries.map(title));
  const seen = new Set();
  const problems = [];
  const differences = list.map((entry, at) => {
    const wrong = (words) => problems.push(`difference ${at + 1} of ${path} ${words}`);
    if (!isObject(entry)) return wrong("is no difference");
    const isText = (value) => typeof value === "string" && value.trim() !== "";
    const missing = ["option", "view", "words"].filter((key) => !isText(entry[key]));
    for (const key of missing) wrong(`has no ${key}`);
    const { option, view, words, reason = null, ...others } = entry;
    if (reason !== null && typeof reason !== "string") wrong("has a reason that is no text");
    for (const key of Object.keys(others)) wrong(`has ${key}, which no difference has`);
    if (missing.length) return null;
    if (!compared.has(title(entry))) wrong(`is of ${title(entry)}, which is not compared`);
    const key = JSON.stringify([option, view, words]);
    if (seen.has(key)) wrong("is there twice");
    seen.add(key);
    return { option, view, words, reason: isText(reason) ? reason : null };
  });
  if (problems.length) refuse(...problems);
  return differences;
}

async function paired(pick, entries, pictures) {
  const camera = studio();
  // The page as it was when its hash was checked, whatever is written to the pick meanwhile.
  const room = mkdtempSync(join(tmpdir(), "look-compare-"));
  let server;
  try {
    const pages = pick.filter(({ name, page }) =>
      page && entries.some(({ part, kept }) => part === name && !kept));
    const directories = pages.map(({ name, page }) => {
      const directory = mkdtempSync(join(room, "page-"));
      writeFileSync(join(directory, "page.json"), page);
      return [name, directory];
    });
    server = await serve(Object.fromEntries(directories));
    const pairs = [];
    for (const entry of entries) {
      const picked = await pickedPicture(entry, camera, server);
      const picture = pictures.get(nameOf(entry));
      const [{ width }, { width: builtWidth }] = [sizeOf(picked), sizeOf(picture)];
      if (width !== builtWidth) {
        say(`${title(entry)}: the built picture is ${builtWidth} pixels wide and is shown at `
          + `${width}, as the pick is`);
      }
      const image = await camera.beside([
        { title: "Your pick", picture: picked },
        { title: "As built", picture: await camera.labelled(picture, entry, width) },
      ], entry.scale);
      const hash = sha256(image);
      pairs.push({ ...entry, image, hash, file: `pair-${nameOf(entry)}-${hash.slice(0, 8)}.png` });
    }
    return pairs;
  } finally {
    await camera.close();
    await server?.close();
    rmSync(room, { recursive: true, force: true });
  }
}

async function pickedPicture(entry, camera, server) {
  if (entry.kept) return entry.picture;
  const { picture, problems } = await camera.draw(server.address(entry.part), entry);
  for (const words of problems) say(`${title(entry)}, as picked: ${words}`);
  return camera.labelled(picture, entry);
}

function threadText(head, entries, differences) {
  const line = (text) => text.replace(/\s+/g, " ").trim();
  const sentence = (text) => line(text).replace(/([^.!?])$/, "$1.");
  const listed = differences.map((difference) => `- ${title(difference)}: `
    + `${sentence(difference.words)} `
    + (difference.reason === null ? "No reason was given." : `Reason: ${sentence(difference.reason)}`));
  return [
    `Your pick beside the built screen at ${head.slice(0, 8)}: ${entries.map(title).join(", ")}.`,
    "",
    ...(listed.length ? ["What differs:", ...listed] : ["There is no difference you would notice."]),
    "",
  ].join("\n");
}
