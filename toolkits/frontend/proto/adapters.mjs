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
//                         "attr" and "none" have neither.
//   hostJobs(page, found) the parts to ask for a selection, in order, each { part, run }: `run()`
//                         answers { absent, related }, and `part` names it when it fails
export const hostAdapters = { attr: {}, none: {} };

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
