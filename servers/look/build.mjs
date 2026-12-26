// `look page`: page.json from the prototype's markup and rules and the app's styles at a commit.
import { spawnSync } from "node:child_process";
import { join, posix } from "node:path";

import {
  LARGEST, isObject, kb, read, readIf, readJson, refuse, say, writeWhole,
} from "./common.mjs";
import { classesOf, readMarkup } from "./markup.mjs";
import { classesIn, compileSheets, componentStyles, dataUrls, largest } from "./styles.mjs";

export async function page({ dir, worktree, at, recipes }) {
  const markup = read(join(dir, "page.html"), "page").toString("utf8");
  const rules = readIf(join(dir, "proto.css"))?.toString("utf8");
  const app = appAt(worktree, at);
  const recipe = joined(recipes);
  const sources = { app, dir: directory(dir) };
  const urls = dataUrls(sources);
  const warnings = new Set();

  const body = await readMarkup(markup, (name, by) => (recipe.images.has(name)
    ? urls.of("app", recipe.images.get(name), "the recipe")
    : refuse(`${by}: no recipe has an image named ${name}`)));
  const classes = classesOf(body);
  const sheets = [
    ...recipe.sheets.map((path) => ({
      source: "app", path, css: app.read(path, "the recipe").toString("utf8"),
    })),
    ...recipe.scoped.flatMap((path) => {
      const blocks = componentStyles(path, app.read(path, "the recipe").toString("utf8"));
      if (!blocks.length) warnings.add(`${path} has no <style> block`);
      return blocks.map((css) => ({ source: "app", path, css }));
    }),
    ...(rules === undefined ? [] : [{ source: "dir", path: "proto.css", css: rules }]),
  ];
  const css = await compileSheets({
    sheets, sources, urls, publics: recipe.publics,
    words: [...classes, ...markup.split(/[\s"'`<>]+/).filter(Boolean)],
    warn: (line) => warnings.add(line),
  });

  const path = join(dir, "page.json");
  const text = JSON.stringify({ commit: app.commit, css, ...body });
  writeWhole(path, text);
  const bytes = Buffer.byteLength(text);
  say(`wrote ${path}: ${kb(bytes)}, the app at ${app.commit.slice(0, 8)}`);
  const known = classesIn(css);
  const unknown = classes.filter((word) => !known.has(word));
  if (unknown.length) say(`no rule for: ${unknown.join(" ")}`);
  for (const line of warnings) say(line);
  if (bytes > LARGEST) {
    say(`over ${kb(LARGEST)}, which look pick refuses; the largest: ${largest(urls.sizes)}`);
  }
}

const KEYS = { sheets: "list", public: "path", scoped: "list", images: "names" };

// The recipes as one, each adding to those before it.
function joined(files) {
  const all = { sheets: [], publics: [], scoped: [], images: new Map() };
  for (const file of files) {
    const recipe = readJson(file, "recipe");
    if (!isObject(recipe)) refuse(`${file} is no recipe: a recipe is a JSON object`);
    for (const [key, value] of Object.entries(recipe)) {
      const paths = KEYS[key] === "list" ? value
        : KEYS[key] === "path" ? [value]
          : KEYS[key] === "names" && isObject(value) ? Object.values(value)
            : null;
      if (!(key in KEYS)) refuse(`${file} has ${key}: a recipe has ${Object.keys(KEYS).join(", ")}`);
      if (!Array.isArray(paths) || paths.some((path) => typeof path !== "string" || !path)) {
        refuse(`${file}'s ${key} is not ${{
          list: "a list of paths", path: "a path", names: "an object of names to paths",
        }[KEYS[key]]}`);
      }
    }
    all.sheets.push(...(recipe.sheets ?? []).map(posix.normalize));
    all.scoped.push(...(recipe.scoped ?? []).map(posix.normalize));
    if (recipe.public !== undefined) all.publics.push(recipe.public);
    for (const [name, path] of Object.entries(recipe.images ?? {})) {
      all.images.set(name, posix.normalize(path));
    }
  }
  for (const list of ["sheets", "publics", "scoped"]) all[list] = [...new Set(all[list])];
  return all;
}

// The app's files as the commit has them, so the worktree's own copy changes nothing.
function appAt(worktree, at) {
  const git = (...args) => {
    const run = spawnSync("git", ["-C", worktree, ...args], { maxBuffer: 1 << 28 });
    if (run.error) throw run.error;
    return run;
  };
  const named = git("rev-parse", "--verify", "--quiet", "--end-of-options", `${at}^{commit}`);
  if (named.status !== 0) refuse(`no commit ${at} in ${worktree}`);
  const commit = named.stdout.toString().trim();
  const files = new Map();
  const blob = (path) => {
    if (!files.has(path)) {
      const run = git("cat-file", "blob", `${commit}:${path}`);
      files.set(path, run.status === 0 ? run.stdout : undefined);
    }
    return files.get(path);
  };
  return {
    commit,
    has: (path) => blob(path) !== undefined,
    read: (path, by) => blob(path)
      ?? refuse(`no file ${path} at ${commit.slice(0, 8)}, which ${by} names`),
  };
}

// The prototype directory's own files, which only its proto.css can name.
function directory(dir) {
  const inside = (path) => (path.startsWith("../") ? undefined : readIf(join(dir, path)));
  return {
    has: (path) => inside(path) !== undefined,
    read: (path, by) => inside(path) ?? refuse(`no file ${path} in ${dir}, which ${by} names`),
  };
}
