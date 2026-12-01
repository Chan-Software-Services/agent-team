// The kit's `vue` adapter (kit.js, window.__protoPage): what a Vue 3 dev build holds on its own
// elements and app. overlay-page.mjs runs it after the kit, in the same script; it runs in the top
// frame alone.
//
// A dev build keeps on each element the component instance that renders it (__vueParentComponent)
// and its vnode, whose props vite-plugin-vue-inspector gives the template's place the element came
// from (__v_inspector, <file>:<line>:<column>, relative to the directory the dev server runs in).
// The app is the first mounted one that has a router, else the first (__vue_app__ on its
// container): vite-plugin-vue-devtools mounts apps of its own beside the page's.
//
//   detect()            { detected, version }: detected when an app is mounted
//   locate(element)     the inspector's places on the element and its ancestors, innermost first, a
//                       repeat of the one before dropped, at most 12, [{ file, line, column,
//                       component }], `component` the name of the instance that renders it
//   component(element)  { name, file, line, column, root } of the nearest instance walking up, or
//                       null: `file` its __file, relative to root() when under it; `root` its one
//                       root element, null when it has several or none; `line` and `column` the
//                       inspector's place on that element, when its own file wrote it
//   chain(element)      that instance and each parent that has a file, innermost first,
//                       [{ name, file }]
//   route()             the current route's matched records, [{ path, name, component, file }], or
//                       null when the app has no router
//   root()              the directory the inspector's paths start from, by a component whose root
//                       element's place ends its __file, or null
(() => {
  "use strict";
  if (window.top !== window) return;

  const sourceLimit = 12;
  // Vue's patch flag of a fragment a dev build alone makes: one element and a template's comments.
  const devRootFragment = 2048;

  // `read`'s answer, read once however often the kit asks within one task: it asks a label, a box
  // or a selection of many elements at one go.
  const once = (read) => {
    let answer;
    return () => {
      if (answer) return answer.value;
      answer = { value: read() };
      queueMicrotask(() => (answer = undefined));
      return answer.value;
    };
  };

  const app = once(() => {
    const mounted = (selector) => [...document.querySelectorAll(selector)].map((each) => each.__vue_app__).filter(Boolean);
    // Vue marks each app's container; the search of every element is for one that lost the mark.
    let apps = mounted("[data-v-app]");
    if (!apps.length) apps = mounted("*");
    return apps.find((each) => each.config?.globalProperties?.$router) ?? apps[0] ?? null;
  });

  // The inspector's place on the element's own vnode, or null.
  const placeOf = (element) => {
    const [, file, line, column] = /^(.+):(\d+):(\d+)$/.exec(element.__vnode?.props?.__v_inspector ?? "") ?? [];
    return file ? { file, line: Number(line), column: Number(column) } : null;
  };

  const instanceOf = (element) => {
    for (let node = element; node; node = node.parentElement) if (node.__vueParentComponent) return node.__vueParentComponent;
    return null;
  };

  const nameOf = (type) => type.__name || type.name || "anonymous";

  // The instance's one root element, or null.
  const rootOf = (instance) => {
    let tree = instance.subTree;
    if (tree?.patchFlag > 0 && tree.patchFlag & devRootFragment) tree = tree.children.find((each) => each.el?.nodeType !== Node.COMMENT_NODE);
    return tree?.el?.nodeType === Node.ELEMENT_NODE ? tree.el : null;
  };

  // The place, when the component's own file is the one it names.
  const wroteIt = (type, place) => Boolean(place && type.__file?.endsWith(`/${place.file}`));

  const root = once(() => {
    for (const element of document.querySelectorAll("*")) {
      const place = placeOf(element);
      const instance = element.__vueParentComponent;
      if (instance && wroteIt(instance.type, place) && rootOf(instance) === element) return instance.type.__file.slice(0, -place.file.length - 1);
    }
    return null;
  });

  const relative = (file) => {
    if (!file) return null;
    const base = root();
    return base !== null && file.startsWith(`${base}/`) ? file.slice(base.length + 1) : file;
  };

  const detect = () => {
    const found = app();
    return found ? { detected: true, version: found.version ?? null } : { detected: false };
  };

  const locate = (element) => {
    const sources = [];
    for (let node = element; node && sources.length < sourceLimit; node = node.parentElement) {
      const place = placeOf(node);
      if (!place) continue;
      const before = sources.at(-1);
      if (before && before.file === place.file && before.line === place.line && before.column === place.column) continue;
      sources.push({ ...place, component: node.__vueParentComponent ? nameOf(node.__vueParentComponent.type) : null });
    }
    return sources;
  };

  const component = (element) => {
    const instance = instanceOf(element);
    if (!instance) return null;
    const rootElement = rootOf(instance);
    const place = rootElement && placeOf(rootElement);
    const own = wroteIt(instance.type, place) ? place : null;
    return { name: nameOf(instance.type), file: relative(instance.type.__file), line: own?.line ?? null, column: own?.column ?? null, root: rootElement };
  };

  const chain = (element) => {
    const components = [];
    for (let instance = instanceOf(element); instance; instance = instance.parent) {
      // One with no file, such as vue-router's RouterView, is a library's: nothing of the app's to edit.
      if (instance.type.__file) components.push({ name: nameOf(instance.type), file: relative(instance.type.__file) });
    }
    return components;
  };

  const route = () => {
    const matched = app()?.config?.globalProperties?.$router?.currentRoute?.value?.matched;
    if (!Array.isArray(matched)) return null;
    return matched.map((record) => {
      const view = record.components?.default;
      return { path: String(record.path), name: record.name == null ? null : String(record.name), component: view ? nameOf(view) : null, file: relative(view?.__file) };
    });
  };

  window.__protoPage.register({ id: "vue", detect, locate, component, chain, route, root });
})();
