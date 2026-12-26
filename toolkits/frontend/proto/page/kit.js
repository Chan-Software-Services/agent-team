// The in-page kit: what the host knows about a page's elements, framework-blind, a plain script
// with no build step. overlay-page.mjs adds it as an init script on the window's context, in a
// launched browser or the Agent Chrome, so it is in before the page's own scripts; it runs in the top frame
// alone, and a second run does nothing. A page's scripts can read and call it, and nothing it holds
// is stored but by the overlay's own Send or the host's Inspect source (inspect.mjs), which holds
// DevTools' selection itself.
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
//   .cover(rect)               the elements a box { x, y, width, height } of the viewport covers,
//                              in document order: each of <body> and its elements whose border box
//                              has an area, at least half of it inside the rectangle, that is
//                              displayed and not hidden, never <proto-overlay>, <script>, <style>,
//                              <link>, <meta> or <template>
//   .lift(elements, rect)      the items of a box over `rect` that covers `elements`, each
//                              { element, partial, covered }, `covered` the first 20 covered inside
//                              it. Where a component holds what the box covers (the component's root
//                              element standing for it, and for one with no single root, that of the
//                              component around it): the covered roots, those inside another dropped;
//                              when no such root is covered, the innermost component root around every
//                              covered element that a component holds, `partial`; when no component
//                              is around them all, each of their components' roots, those inside
//                              another dropped, `partial`. A box that covers nothing takes the
//                              component around the one element innermost of those holding the whole
//                              rectangle (when several are, the topmost at its middle, else the last
//                              of them; <body> when none holds it), `partial`. Where no component
//                              holds any of this: the covered elements with none around them, or,
//                              when there are none, that one element, `partial`
//   .hold(items, source, shape)   makes these the pending selection, replacing any before, and
//                              draws nothing: { count, more }, at most 12 held, in the order given,
//                              each an element, whichever frame's document made it, or an item of
//                              lift's
//   .holds()                   how many selections it has held, so the overlay can tell that the
//                              one it held has been replaced
//   .element(k)                held item k's element, from 1, or null
//   .describe()                the pending selection as data, { url, title, viewport: { width,
//                              height, scale }, visual: { x, y, scale } (the part of it on screen,
//                              by its offset and zoom: a pinch, or a phone shrinking a page with no
//                              viewport of its own), visibility, source, shape, adapters, root, route,
//                              items: [{ name, adapter, partial, selector, box, component, sources,
//                              chain, covered, html, htmlLength }], more, absent: [{ part, reason }]
//                              }, or { error } when none is held or one of its items left the page.
//                              `shape` is the one held, its point or box moved as far as the first
//                              item's element has since (a scroll, say), so it and each item's `box`
//                              are of the same instant. `covered` is each covered element still on
//                              the page, { selector, source }, `source` its innermost { file, line,
//                              column } or null; `absent` says how many an item lost. `selector` is
//                              "#<id>" for a unique id, else steps from the nearest ancestor with
//                              one, or from body, each the tag, its first three classes and
//                              :nth-of-type() where a sibling shares the tag, at most 12; `html` the
//                              outer HTML, at most 16,000 characters
//   .capturing(on)             hides <proto-overlay> for the host's screenshots, or shows it again
(() => {
  "use strict";
  if (window.top !== window || window.__protoPage) return;

  const itemLimit = 12;
  const htmlLimit = 16_000;
  const sourceLimit = 12;
  const pathLimit = 12;
  const coveredLimit = 20;
  const never = new Set(["proto-overlay", "script", "style", "link", "meta", "template"]);
  const adapters = new Map();
  let held = null;
  let count = 0;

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

  // The component holding the element and the adapter that knows it, { id, answer }, or null.
  const holding = (element, found) => first(found, ["vue", "attr"], (adapter) => adapter.component?.(element));

  const known = (element, found) => {
    const sources = first(found, ["attr", "vue"], (adapter) => adapter.locate?.(element));
    const component = holding(element, found);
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

  // <body> and every element in it that a box can take.
  const takeable = () => (document.body ? [document.body, ...document.body.querySelectorAll("*")].filter((each) => !never.has(each.localName)) : []);

  // An element with an area, displayed and not hidden.
  const shown = (element, box) => {
    if (box.width * box.height <= 0) return false;
    const style = getComputedStyle(element);
    return style.display !== "none" && style.visibility !== "hidden";
  };

  // The length two spans share.
  const shared = (from, to, otherFrom, otherTo) => Math.max(0, Math.min(to, otherTo) - Math.max(from, otherFrom));

  const cover = ({ x, y, width, height }) => takeable().filter((each) => {
    const box = each.getBoundingClientRect();
    const inside = shared(box.left, box.right, x, x + width) * shared(box.top, box.bottom, y, y + height);
    return inside * 2 >= box.width * box.height && shown(each, box);
  });

  // The innermost element holding the whole rectangle.
  const holder = ({ x, y, width, height }) => {
    const holding = takeable().filter((each) => {
      const box = each.getBoundingClientRect();
      return box.left <= x && box.top <= y && box.right >= x + width && box.bottom >= y + height && shown(each, box);
    });
    const innermost = holding.filter((each) => !holding.some((other) => other !== each && each.contains(other)));
    const middle = document.elementsFromPoint(x + width / 2, y + height / 2);
    return middle.find((each) => innermost.includes(each)) ?? innermost.at(-1) ?? document.body;
  };

  // The covered elements with none around them, each with those inside it.
  const outermost = (elements) => {
    const covered = new Set(elements);
    const items = new Map();
    for (const each of covered) {
      let top = each;
      for (let node = each.parentElement; node; node = node.parentElement) if (covered.has(node)) top = node;
      if (!items.has(top)) items.set(top, []);
      if (top !== each) items.get(top).push(each);
    }
    return [...items].map(([element, inner]) => ({ element, partial: false, covered: inner.slice(0, coveredLimit) }));
  };

  // The root of the component holding the element: for one with no single root element, that of
  // the one around it. Null when no adapter knows a component there.
  const holdingRoot = (element, found) => {
    for (let node = element; node; node = node.parentElement) {
      const component = holding(node, found)?.answer;
      if (!component) return null;
      if (component.root) return component.root;
    }
    return null;
  };

  // The innermost element that is a component's root and holds every one of `elements`, or null.
  const rootAround = (elements, found) => {
    let node = elements[0];
    for (const each of elements) while (node && !node.contains(each)) node = node.parentElement;
    while (node && holding(node, found)?.answer.root !== node) node = node.parentElement;
    return node;
  };

  // The items of a box by the page's components, or null when none holds what it covers (or, when
  // it covers nothing, the element holding the rectangle).
  const byComponent = (elements, rect, found) => {
    const rootOf = new Map(elements.map((each) => [each, holdingRoot(each, found)]));
    const roots = new Set([...rootOf.values()].filter(Boolean));
    const items = (tops, partial) => tops.map(({ element }) => ({ element, partial, covered: elements.filter((each) => each !== element && element.contains(each)).slice(0, coveredLimit) }));
    const whole = outermost(elements.filter((each) => roots.has(each)));
    if (whole.length) return items(whole, false);
    const held = elements.length ? elements.filter((each) => rootOf.get(each)) : [holder(rect)];
    const around = held.length ? rootAround(held, found) : null;
    const parts = around ? [{ element: around }] : outermost([...roots]);
    return parts.length ? items(parts, true) : null;
  };

  const lift = (elements, rect) => {
    const all = [...elements];
    const lifted = byComponent(all, rect, detected()) ?? outermost(all);
    if (lifted.length) return lifted;
    const element = holder(rect);
    return element ? [{ element, partial: true, covered: [] }] : [];
  };

  const hold = (items, source, shape) => {
    // Told by its node type: an element another frame's document made is no instance of Element.
    const all = [...items].map((each) => (each.nodeType === 1 ? { element: each, partial: false, covered: [] } : each));
    const taken = all.slice(0, itemLimit);
    held = taken.length ? { items: taken, source, shape, from: boxOf(taken[0].element), more: all.length - taken.length } : null;
    count++;
    return { count: taken.length, more: held?.more ?? 0 };
  };

  const holds = () => count;

  const element = (k) => held?.items[k - 1]?.element ?? null;

  // A covered element as the payload lists it.
  const listed = (element, found) => {
    const source = known(element, found).sources.find((each) => each.file);
    return { selector: selector(element), source: source ? { file: source.file, line: source.line ?? null, column: source.column ?? null } : null };
  };

  // The shape held, a point or a box moved as far as the first item's element has since.
  const placed = ({ shape, from, items }) => {
    if (shape.x === undefined) return shape;
    const now = boxOf(items[0].element);
    return { ...shape, x: shape.x + now.x - from.x, y: shape.y + now.y - from.y };
  };

  const describe = () => {
    if (!held) return { error: "nothing is selected" };
    if (held.items.some((each) => !each.element.isConnected)) return { error: "the selected element left the page; select again" };
    const found = detected();
    const absent = [];
    return {
      url: location.href,
      title: document.title,
      viewport: { width: window.innerWidth, height: window.innerHeight, scale: window.devicePixelRatio },
      visual: { x: window.visualViewport.offsetLeft, y: window.visualViewport.offsetTop, scale: window.visualViewport.scale },
      visibility: document.visibilityState,
      source: held.source,
      shape: placed(held),
      adapters: found.map((each) => each.report),
      root: first(found, ["vue", "attr"], (adapter) => adapter.root?.())?.answer ?? null,
      route: first(found, ["vue", "attr"], (adapter) => adapter.route?.())?.answer ?? null,
      items: held.items.map(({ element: each, partial, covered }, index) => {
        const html = each.outerHTML;
        const facts = known(each, found);
        const there = covered.filter((inner) => inner.isConnected);
        const left = covered.length - there.length;
        if (left) absent.push({ part: `items.${index + 1}.covered`, reason: `${left} of the elements it covered left the page before Send` });
        return {
          name: facts.component?.name ?? tagOf(each),
          adapter: facts.adapter,
          partial,
          selector: selector(each),
          box: boxOf(each),
          component: facts.component,
          sources: facts.sources,
          chain: facts.chain,
          covered: there.map((inner) => listed(inner, found)),
          html: trimmed(html),
          htmlLength: html.length,
        };
      }),
      more: held.more,
      absent,
    };
  };

  const capturing = (on) => {
    for (const overlay of document.querySelectorAll("proto-overlay")) overlay.toggleAttribute("data-proto-capturing", on === true);
  };

  Object.defineProperty(window, "__protoPage", {
    value: Object.freeze({ register, pick, label, cover, lift, hold, holds, element, describe, capturing }),
    configurable: false,
    enumerable: false,
    writable: false,
  });
})();
