// The in-page kit: what the host knows about a page's elements, framework-blind, a plain script
// with no build step. overlay-page.mjs adds it as an init script on the window's context, in a
// launched browser or the Agent Chrome, so it is in before the page's own scripts; it runs in the top frame
// alone, and a second run does nothing. A page's scripts can read and call it, and nothing it holds
// is stored but by the overlay's own Send.
//
//   window.__protoPage.register(adapter)   adds an adapter, a plain object, data in and data out:
//                              id ("vue", "attr" or "none"), and, each optional:
//                                detect()            { detected, version?, note? }
//                                locate(element)     the source chain, innermost first,
//                                                    [{ file, line, column, component }]
//                                component(element)  { name, file, line, column, root } or null
//                                chain(element)      [{ name, file }], innermost first
//                                route()             [{ path, name, component, file }] or null
//                                root()              the dev server's root directory or null
//                              The kit asks each detected adapter in the order vue, attr, none:
//                              sources from attr, else vue; component, chain and route from vue,
//                              else attr; none answers nothing and is always detected.
//   .pick(x, y)                the element at a viewport point, the first there that is not
//                              <proto-overlay>, <html> or in <head>, or null
//   .label(element)            "<component's name, else its tag> <file>:<line>", the file when known
//   .hold(elements, source, shape)   makes these the pending selection, replacing any before, and
//                              draws nothing: { count, more }, at most 12 held, in the order given
//   .element(k)                held item k's element, from 1, or null
//   .describe()                the pending selection as data, { url, title, viewport: { width,
//                              height, scale }, visual: { x, y, scale } (the part of it on screen,
//                              by its offset and zoom: a pinch, or a phone shrinking a page with no
//                              viewport of its own), visibility, source, shape, adapters, root, route,
//                              items: [{ name, adapter, partial, selector, box, component, sources,
//                              chain, covered, html, htmlLength }], more }, or { error } when none
//                              is held or one of its elements left the page. `selector` is "#<id>"
//                              for a unique id, else steps from the nearest ancestor with one, or
//                              from body, each the tag, its first three classes and :nth-of-type()
//                              where a sibling shares the tag, at most 12; `html` the outer HTML,
//                              at most 16,000 characters
//   .capturing(on)             hides <proto-overlay> for the host's screenshots, or shows it again
(() => {
  "use strict";
  if (window.top !== window || window.__protoPage) return;

  const itemLimit = 12;
  const htmlLimit = 16_000;
  const sourceLimit = 12;
  const pathLimit = 12;
  const adapters = new Map();
  let held = null;

  const register = (adapter) => adapters.set(adapter.id, adapter);
  register({ id: "none" });

  // The adapters on this page, in the order the kit asks them.
  const detected = () => ["vue", "attr", "none"]
    .filter((id) => adapters.has(id))
    .map((id) => {
      const adapter = adapters.get(id);
      const found = adapter.detect ? adapter.detect() : { detected: true };
      return { adapter, report: { id, detected: found.detected === true, version: found.version ?? null, note: found.note ?? null } };
    });

  // The first of the named adapters, among those detected, whose answer `ask` holds.
  const first = (found, ids, ask) => {
    for (const id of ids) {
      const one = found.find((each) => each.report.id === id && each.report.detected);
      if (!one) continue;
      const answer = ask(one.adapter);
      if (answer !== null && answer !== undefined && !(Array.isArray(answer) && answer.length === 0)) return { id, answer };
    }
    return null;
  };

  const known = (element, found) => {
    const sources = first(found, ["attr", "vue"], (adapter) => adapter.locate?.(element));
    const component = first(found, ["vue", "attr"], (adapter) => adapter.component?.(element));
    const chain = first(found, ["vue", "attr"], (adapter) => adapter.chain?.(element));
    return {
      adapter: component?.id ?? sources?.id ?? "none",
      component: component ? { name: component.answer.name, file: component.answer.file ?? null, line: component.answer.line ?? null, column: component.answer.column ?? null } : null,
      sources: sources ? sources.answer.slice(0, sourceLimit) : [],
      chain: chain ? chain.answer : [],
    };
  };

  const tagOf = (element) => element.localName;

  const uniqueId = (element) => element.id !== "" && document.querySelectorAll(`#${CSS.escape(element.id)}`).length === 1;

  const step = (element) => {
    let text = CSS.escape(tagOf(element));
    for (const name of [...element.classList].slice(0, 3)) text += `.${CSS.escape(name)}`;
    const siblings = element.parentElement ? [...element.parentElement.children].filter((each) => each.localName === element.localName) : [element];
    if (siblings.length > 1) text += `:nth-of-type(${siblings.indexOf(element) + 1})`;
    return text;
  };

  const selector = (element) => {
    const steps = [];
    for (let node = element; node && steps.length < pathLimit; node = node.parentElement) {
      if (uniqueId(node)) {
        steps.unshift(`#${CSS.escape(node.id)}`);
        break;
      }
      if (node === document.body || node === document.documentElement) {
        steps.unshift(tagOf(node));
        break;
      }
      steps.unshift(step(node));
    }
    return steps.join(" > ");
  };

  const boxOf = (element) => {
    const { x, y, width, height } = element.getBoundingClientRect();
    return { x, y, width, height };
  };

  // At most the limit, never half of a surrogate pair.
  const trimmed = (text) => {
    if (text.length <= htmlLimit) return text;
    const last = text.charCodeAt(htmlLimit - 1);
    return text.slice(0, last >= 0xd800 && last < 0xdc00 ? htmlLimit - 1 : htmlLimit);
  };

  const pick = (x, y) => document.elementsFromPoint(x, y)
    .find((element) => element.localName !== "proto-overlay" && element !== document.documentElement && !document.head?.contains(element)) ?? null;

  const label = (element) => {
    const { component, sources } = known(element, detected());
    const name = component?.name ?? tagOf(element);
    const [source] = sources;
    return source?.file ? `${name} ${source.file}${source.line === null ? "" : `:${source.line}`}` : name;
  };

  const hold = (elements, source, shape) => {
    const taken = [...elements].slice(0, itemLimit);
    held = taken.length ? { elements: taken, source, shape, more: elements.length - taken.length } : null;
    return { count: taken.length, more: held?.more ?? 0 };
  };

  const element = (k) => held?.elements[k - 1] ?? null;

  const describe = () => {
    if (!held) return { error: "nothing is selected" };
    if (held.elements.some((each) => !each.isConnected)) return { error: "the selected element left the page; select again" };
    const found = detected();
    return {
      url: location.href,
      title: document.title,
      viewport: { width: window.innerWidth, height: window.innerHeight, scale: window.devicePixelRatio },
      visual: { x: window.visualViewport.offsetLeft, y: window.visualViewport.offsetTop, scale: window.visualViewport.scale },
      visibility: document.visibilityState,
      source: held.source,
      shape: held.shape,
      adapters: found.map((each) => each.report),
      root: first(found, ["vue", "attr"], (adapter) => adapter.root?.())?.answer ?? null,
      route: first(found, ["vue", "attr"], (adapter) => adapter.route?.())?.answer ?? null,
      items: held.elements.map((each) => {
        const html = each.outerHTML;
        const facts = known(each, found);
        return {
          name: facts.component?.name ?? tagOf(each),
          adapter: facts.adapter,
          partial: false,
          selector: selector(each),
          box: boxOf(each),
          component: facts.component,
          sources: facts.sources,
          chain: facts.chain,
          covered: [],
          html: trimmed(html),
          htmlLength: html.length,
        };
      }),
      more: held.more,
    };
  };

  const capturing = (on) => {
    for (const overlay of document.querySelectorAll("proto-overlay")) overlay.toggleAttribute("data-proto-capturing", on === true);
  };

  Object.defineProperty(window, "__protoPage", {
    value: Object.freeze({ register, pick, label, hold, element, describe, capturing }),
    configurable: false,
    enumerable: false,
    writable: false,
  });
})();
