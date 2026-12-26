// The kit's `attr` adapter (kit.js, window.__protoPage): where a page's build plugin writes on each
// element the place in the source it came from, this reads it. overlay-page.mjs runs it after the
// kit, in the same script; it runs in the top frame alone.
//
// An element's place is the first of these attributes of its own that names one, a file and a line
// and column in it:
//   data-insp-path      code-inspector-plugin's, <file>:<line>:<column>:<tag>
//   data-v-inspector    vite-plugin-vue-inspector's attribute mode, <file>:<line>:<column>
//   data-source-loc     solid-devtools', <file>:<line>:<column>
// else that of its nearest ancestor that has one. The paths are as the plugin wrote them, relative
// to the project's root by default. No file has a name but its own: a component's is its file's,
// without the directory and the extension.
//
//   detect()            { detected, note }: detected when an element of the page carries one of the
//                       attributes, which the note names
//   locate(element)     the places on the element and its ancestors, innermost first, a repeat of
//                       the one before dropped, [{ file, line, column, component }]
//   component(element)  { name, file, line, column, root }: `root` the outermost of the element and
//                       its ancestors whose place is in the same file as the element's, walking up
//                       until another file's, and `line` and `column` that root's; or null
//   chain(element)      each distinct file met walking up, innermost first, [{ name, file }]
// It knows no route and no root directory.
(() => {
  "use strict";
  if (window.top !== window) return;

  const attributes = [
    ["data-insp-path", /^(.+):(\d+):(\d+):[^:]*$/],
    ["data-v-inspector", /^(.+):(\d+):(\d+)$/],
    ["data-source-loc", /^(.+):(\d+):(\d+)$/],
  ];

  // The place the element's own attributes name, or null.
  const own = (element) => {
    for (const [name, form] of attributes) {
      const [, file, line, column] = form.exec(element.getAttribute(name) ?? "") ?? [];
      if (file) return { file, line: Number(line), column: Number(column) };
    }
    return null;
  };

  // The element and its ancestors that carry a place, innermost first.
  function* places(element) {
    for (let node = element; node; node = node.parentElement) {
      const place = own(node);
      if (place) yield { node, place };
    }
  }

  const nameOf = (file) => file.slice(Math.max(file.lastIndexOf("/"), file.lastIndexOf("\\")) + 1).replace(/(?<=.)\.[^.]*$/, "");

  const locate = (element) => {
    const sources = [];
    for (const { place } of places(element)) {
      const before = sources.at(-1);
      if (before && before.file === place.file && before.line === place.line && before.column === place.column) continue;
      sources.push({ ...place, component: nameOf(place.file) });
    }
    return sources;
  };

  const component = (element) => {
    let outermost = null;
    for (const each of places(element)) {
      if (outermost && each.place.file !== outermost.place.file) break;
      outermost = each;
    }
    if (!outermost) return null;
    const { node, place } = outermost;
    return { name: nameOf(place.file), ...place, root: node };
  };

  const chain = (element) => {
    const files = new Set();
    for (const { place } of places(element)) files.add(place.file);
    return [...files].map((file) => ({ name: nameOf(file), file }));
  };

  const detect = () => {
    const present = attributes.map(([name]) => name).filter((name) => document.querySelector(`[${name}]`));
    return present.length ? { detected: true, note: `elements carry ${present.join(", ")}` } : { detected: false };
  };

  window.__protoPage.register({ id: "attr", detect, locate, component, chain });
})();
