// The host's side of the adapters the in-page kit registers (page/kit.js): what only the host can
// say of a page one of them recognised.
//
//   hostAdapters          each adapter's host parts, by its id, each part optional:
//                           check(page, found)  what the page's dev build lacks for the adapter,
//                                               [{ part, reason }], each reason naming the fix;
//                                               asked when `found`, the kit's describe(), says the
//                                               adapter is detected
//                           related(file, found)
//                                               the files an item's component file leads to,
//                                               [{ file, why }], asked once for each component file
//                                               of the items whose adapter it is; throws, with one
//                                               line, when they cannot be known
//                         "attr" and "none" have neither. "vue" checks that an element of the page
//                         carries the inspector's __v_inspector, and takes a component file's
//                         imports from the module the dev server makes of it, <page origin>/<file>,
//                         asked on localhost alone and for 5 s at most, and parsed: the files its
//                         `import ... from` and `import()` name by a path from the server's root,
//                         but for packages and Vite's own modules, each once and at most 20.
//   hostJobs(page, found) the parts to ask for a selection, in order, each { part, run }: `run()`
//                         answers { absent, related }, and `part` names it when it fails
import { checkLocalUrl } from "./guards.mjs";

const noInspector = "this Vue dev build has no vite-plugin-vue-inspector; add `vite-plugin-vue-devtools` 8 (it brings the inspector) or `vite-plugin-vue-inspector` to the Vite config's plugins";
const moduleMs = 5_000;
const importLimit = 20;

// The parser of a component's module, from the toolkits' own packages (servers/install).
const acorn = new URL("../../../servers/node_modules/acorn/dist/acorn.mjs", import.meta.url);

// Every node of a syntax tree of acorn's.
function* nodes(node) {
  yield node;
  for (const value of Object.values(node)) {
    for (const child of Array.isArray(value) ? value : [value]) {
      if (typeof child?.type === "string") yield* nodes(child);
    }
  }
}

// The paths a module's `import ... from` and `import()` name as strings, in its order.
const importPaths = async (code) => {
  const { parse } = await import(acorn);
  let tree;
  try {
    tree = parse(code, { ecmaVersion: "latest", sourceType: "module" });
  } catch (error) {
    throw new Error(`the dev server's module could not be read: ${error.message}`);
  }
  return [...nodes(tree)]
    .filter((node) => node.type === "ImportExpression" || (node.type === "ImportDeclaration" && node.specifiers.length > 0))
    .toSorted((a, b) => a.start - b.start)
    .map((node) => node.source.value)
    .filter((path) => typeof path === "string");
};

const vueCheck = async (page) => {
  const inspected = await page.evaluate(() => [...document.querySelectorAll("*")].some((each) => each.__vnode?.props?.__v_inspector));
  return inspected ? [] : [{ part: "element lines", reason: noInspector }];
};

// The file under the server's root an import's path names, or null for a package's, Vite's own and
// one outside it.
const fileOfImport = (path, root) => {
  const bare = path.replace(/[?#].*$/, "");
  if (bare.startsWith("/@fs/")) return root !== null && bare.startsWith(`/@fs${root}/`) ? bare.slice(`/@fs${root}/`.length) : null;
  return /^\/(?!\/|node_modules\/|@vite\/|@id\/)/.test(bare) ? bare.slice(1) : null;
};

const vueImports = async (file, found) => {
  // A path the kit could not make relative to the root.
  if (file.startsWith("/")) throw new Error(found.root === null ? "the dev server's root is unknown" : "it is outside the dev server's root");
  // The path is set on the page's own URL, so no file name leads off its origin.
  const url = new URL(found.url);
  Object.assign(url, { pathname: file, search: "", hash: "" });
  // The 5 s are the whole answer's, its body too.
  const unanswered = (error) => {
    throw new Error(error.name === "TimeoutError" ? `the dev server gave no answer in ${moduleMs / 1000} s` : `the dev server could not be asked: ${error.cause?.message ?? error.message}`);
  };
  const response = await fetch(checkLocalUrl(url.href), { redirect: "manual", signal: AbortSignal.timeout(moduleMs) }).catch(unanswered);
  // Read whatever it says, so no answer is left holding its connection.
  const body = await response.text().catch(unanswered);
  if (response.status !== 200) throw new Error(`the dev server answered ${response.status}`);
  // A path it knows no file for is answered with the app's own page.
  if (!/javascript/.test(response.headers.get("content-type") ?? "")) throw new Error("the dev server answered with no module");
  const files = new Set((await importPaths(body)).map((path) => fileOfImport(path, found.root)));
  files.delete(null);
  files.delete(file);
  return [...files].slice(0, importLimit).map((each) => ({ file: each, why: `imported by ${file}` }));
};

export const hostAdapters = { vue: { check: vueCheck, related: vueImports }, attr: {}, none: {} };

export function hostJobs(page, found) {
  const checks = found.adapters
    .filter((each) => each.detected && hostAdapters[each.id]?.check)
    .map(({ id }) => ({ part: `the ${id} adapter's check`, run: async () => ({ absent: await hostAdapters[id].check(page, found), related: [] }) }));
  const files = new Map();
  for (const { adapter, component } of found.items) {
    if (component?.file && hostAdapters[adapter]?.related) files.set(component.file, adapter);
  }
  const related = [...files].map(([file, id]) => ({ part: `imports of ${file}`, run: async () => ({ absent: [], related: await hostAdapters[id].related(file, found) }) }));
  return [...checks, ...related];
}
