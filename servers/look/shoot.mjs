// `look shoot`: the pictures of shots.json, each under a strip with its name.
import { rmSync } from "node:fs";
import { join } from "node:path";

import { kb, refuse, say, writeWhole } from "./common.mjs";
import { studio } from "./pictures.mjs";
import { serve } from "./server.mjs";
import { pictureOf, readShots, textOf } from "./shots.mjs";

// What a pick can keep of a picture as text, which is a third larger, below the archive's limit.
const LARGEST_TAKEN = 700_000;

export async function shoot({ dir, round }) {
  const entries = readShots(dir, (entry) => round === undefined || entry.round === round);
  if (!entries.length) refuse(`${join(dir, "shots.json")} has no picture of round ${round}`);
  const problems = await take(dir, entries);
  if (problems.length) refuse(...problems);
}

// Writes the entries' pictures into the directory and gives what is wrong with them, a line each.
export async function take(dir, entries, { isQuiet = false } = {}) {
  const problems = [];
  const camera = studio();
  const server = entries.some(({ picture }) => !picture) ? await serve({ page: dir }) : null;
  try {
    for (const entry of entries) {
      const path = join(dir, pictureOf(entry));
      const name = `${entry.option} ${entry.view}`;
      const { picture, found, refused } = await pictureFor(entry, camera, server);
      problems.push(...found.map((words) => `${name}: ${words}`));
      if (refused) {
        // The picture of an earlier run is not this entry's any more.
        for (const old of [path, join(dir, textOf(entry))]) rmSync(old, { force: true });
        continue;
      }
      writeWhole(path, picture, dir);
      if (entry.picture && !entry.kept) {
        writeWhole(join(dir, textOf(entry)), picture.toString("base64"), dir);
      }
      if (!isQuiet) say(`wrote ${path}${entry.kept ? `, from ${textOf(entry)}` : ""}`);
    }
  } finally {
    await camera.close();
    await server?.close();
  }
  return problems;
}

async function pictureFor(entry, camera, server) {
  if (entry.kept) return { picture: entry.picture, found: [] };
  if (!entry.picture) {
    const { picture, problems } = await camera.draw(server.address("page"), entry);
    return { picture: await camera.labelled(picture, entry), found: problems };
  }
  const found = await camera.isFlat(entry.picture) ? ["it is one flat colour"] : [];
  const picture = await camera.labelled(entry.picture, entry);
  if (picture.length <= LARGEST_TAKEN) return { picture, found };
  return {
    refused: true,
    found: [`${kb(picture.length)} with its strip, over the ${kb(LARGEST_TAKEN)} a pick can keep: `
      + "crop it or take it at a smaller scale"],
  };
}
