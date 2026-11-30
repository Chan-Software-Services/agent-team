// The matched CSS rules of one selection item, walked through the CSS object model, for an engine
// without the DevTools protocol. A plain script with no build step, which styles.mjs evaluates in
// the page beside its kit (page/kit.js).
//
//   protoStylesWalk(item)   { rules, inline, gaps } for the item the page's kit holds as `item`
//                           rules    each style rule one of whose selectors the element matches,
//                                    lowest priority first as normal declarations cascade: by
//                                    cascade layer (a layer's own rules after its sublayers',
//                                    unlayered ones last), then specificity, then source order.
//                                    Each { selector, sheet, layer, layerKey, containers,
//                                    specificity, declarations }: `selector` the rule's as written
//                                    (nested declarations' their parent's), `layer` its dotted
//                                    name or null, `layerKey` the same for the same layer alone,
//                                    `containers` the conditions of its @container blocks,
//                                    outermost first, `specificity` [a, b, c] of the heaviest
//                                    selector matched
//                           inline   the declarations of the element's style attribute
//                           gaps     what the walk could not give, each { sheet, why[, message] },
//                                    `why` "origin" (another origin's rules), "unreadable"
//                                    (`message` says why), "scope" (@scope rules, not walked) or
//                                    "layers" (a sheet whose rules cannot be read comes before a
//                                    layer is first named, so it may have ordered the layers)
//
// A sheet is { href, viteId, styleIndex, constructed }: its URL, else its <style> element's
// data-vite-dev-id and its place among the document's, from 1. A declaration is { name, value,
// important }, `value` empty where the object model holds none (a shorthand with var() that its
// rule overrode in part). @media and @supports blocks are walked when their condition holds,
// @container blocks always, since no call answers whether one applies.
function protoStylesWalk(item) {
  const element = window.__protoPage.element(item);
  if (!element?.isConnected) throw new Error("the selected element left the page");
  const styles = [...document.querySelectorAll("style")];
  const isA = (rule, type) => typeof window[type] === "function" && rule instanceof window[type];
  const holds = (media) => !media?.mediaText || window.matchMedia(media.mediaText).matches;

  // The parts of `text` between the separators that no bracket, string, comment or escape holds.
  const split = (text, separator) => {
    const parts = [];
    let depth = 0;
    let quote = "";
    let from = 0;
    for (let at = 0; at < text.length; at++) {
      const char = text[at];
      if (char === "\\") at++;
      else if (quote) {
        if (char === quote) quote = "";
      } else if (char === "/" && text[at + 1] === "*") {
        const end = text.indexOf("*/", at + 2);
        at = end < 0 ? text.length : end + 1;
      } else if (char === '"' || char === "'") quote = char;
      else if ("([{".includes(char)) depth++;
      else if (")]}".includes(char)) depth--;
      else if (char === separator && depth === 0) {
        parts.push(text.slice(from, at));
        from = at + 1;
      }
    }
    parts.push(text.slice(from));
    return parts.map((part) => part.trim()).filter(Boolean);
  };

  // A nested rule's selector, written out against its parent's.
  const nest = (selector, parent) => {
    const tokens = /\\[\s\S]|"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|&/g;
    let named = false;
    const written = selector.replace(tokens, (token) => {
      if (token !== "&") return token;
      named = true;
      return `:is(${parent})`;
    });
    return named ? written : `:is(${parent}) ${written}`;
  };

  const identifier = /^(?:\\[0-9a-fA-F]{1,6}\s?|\\[\s\S]|[-\w]|[^\x00-\x7f])+/;
  const compare = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
  const heaviest = (list) => list.reduce((best, each) => (compare(each, best) > 0 ? each : best), [0, 0, 0]);
  // One complex selector's specificity: ids; classes, attributes and pseudo-classes; types and
  // pseudo-elements. :is, :not and :has weigh as their heaviest argument, :where as nothing.
  const specificity = (selector) => {
    const total = [0, 0, 0];
    const add = (more) => more.forEach((count, index) => (total[index] += count));
    const among = (list) => add(heaviest(split(list, ",").map(specificity)));
    let at = 0;
    const name = () => {
      const found = identifier.exec(selector.slice(at))?.[0] ?? "";
      at += found.length;
      return found;
    };
    // What the bracket opening here holds; reading goes on past its end.
    const inside = () => {
      const from = at + 1;
      let depth = 0;
      let quote = "";
      for (; at < selector.length; at++) {
        const char = selector[at];
        if (char === "\\") at++;
        else if (quote) {
          if (char === quote) quote = "";
        } else if (char === '"' || char === "'") quote = char;
        else if (char === "(" || char === "[") depth++;
        else if ((char === ")" || char === "]") && --depth === 0) return selector.slice(from, at++);
      }
      return selector.slice(from);
    };
    while (at < selector.length) {
      const char = selector[at];
      if (char === "#" || char === ".") {
        at++;
        name();
        total[char === "#" ? 0 : 1]++;
      } else if (char === "[") {
        inside();
        total[1]++;
      } else if (char === ":") {
        const doubled = selector[at + 1] === ":";
        at += doubled ? 2 : 1;
        const pseudo = name().toLowerCase();
        const argument = selector[at] === "(" ? inside() : "";
        if (doubled || ["before", "after", "first-line", "first-letter"].includes(pseudo)) total[2]++;
        else if (["is", "not", "has", "matches", "-webkit-any", "-moz-any"].includes(pseudo)) among(argument);
        else if (pseudo !== "where") {
          total[1]++;
          if (pseudo === "nth-child" || pseudo === "nth-last-child") among(/\sof\s([\s\S]*)$/.exec(argument)?.[1] ?? "");
        }
      } else if (name()) {
        // A name before "|" is a namespace, not a type.
        if (selector[at] === "|") at++;
        else total[2]++;
      } else at++;
    }
    return total;
  };

  // The cascade layers in the order the page first names them.
  const layer = (path) => ({ path, sublayers: [], named: new Map() });
  const unlayered = layer([]);
  let layers = 0;
  // The sheets whose rules cannot be read, and how many came before a layer was last first named.
  const unread = [];
  let unsure = 0;
  // The layer `name` (dotted, or empty for an anonymous one) under `parent`.
  const declare = (parent, name) => {
    let node = parent;
    for (const part of name ? name.split(/(?<!\\)\./) : [""]) {
      let next = node.named.get(part);
      if (!next) {
        next = layer([...node.path, part || "(anonymous)"]);
        node.sublayers.push(next);
        layers++;
        if (part) {
          node.named.set(part, next);
          unsure = unread.length;
        }
      }
      node = next;
    }
    return node;
  };

  const rules = [];
  const gaps = [];

  // A rule whose `all` was overridden in part is written out longhand by longhand, hundreds of
  // them: one "all" is put back for the parts of its keyword.
  const folded = (list) => {
    for (const value of ["initial", "inherit", "unset", "revert", "revert-layer"]) {
      for (const important of [false, true]) {
        const part = (each) => each.value === value && each.important === important
          && !each.name.startsWith("--") && each.name !== "direction" && each.name !== "unicode-bidi";
        // Far more of one keyword than anyone writes out.
        if (list.filter(part).length > 100) return [{ name: "all", value, important }, ...list.filter((each) => !part(each))];
      }
    }
    return list;
  };

  const declarations = (style) => folded(split(style.cssText, ";").flatMap((text) => {
    const found = /^((?:\\[\s\S]|[^\\:])+):([\s\S]*)$/.exec(text);
    if (!found) return [];
    const written = found[2].trim();
    const value = written.replace(/\s*!\s*important$/i, "");
    return [{ name: found[1].trim(), value, important: value !== written }];
  }));

  // The rule of `selectors`, if the element matches one of them.
  const record = (selectors, selector, style, sheet, context) => {
    const matched = selectors.filter((each) => {
      try {
        return element.matches(each);
      } catch {
        // A selector the engine cannot test matches nothing here.
        return false;
      }
    });
    if (matched.length === 0) return;
    rules.push({
      selector,
      sheet,
      layer: context.layer,
      containers: context.containers,
      specificity: heaviest(matched.map(specificity)),
      declarations: declarations(style),
    });
  };

  const walk = (list, sheet, context) => {
    for (const rule of list) {
      if (isA(rule, "CSSStyleRule")) {
        const written = split(rule.selectorText, ",");
        const selectors = context.selectors ? written.map((each) => nest(each, context.selectors.join(", "))) : written;
        record(selectors, rule.selectorText, rule.style, sheet, context);
        if (rule.cssRules?.length) walk(rule.cssRules, sheet, { ...context, selectors, selector: rule.selectorText });
      } else if (isA(rule, "CSSNestedDeclarations")) {
        if (context.selectors) record(context.selectors, context.selector, rule.style, sheet, context);
      } else if (isA(rule, "CSSImportRule")) {
        if (!holds(rule.media) || (rule.supportsText && !CSS.supports(rule.supportsText))) continue;
        const into = typeof rule.layerName === "string" ? declare(context.layer, rule.layerName) : context.layer;
        if (rule.styleSheet) read(rule.styleSheet, { ...context, layer: into });
      } else if (isA(rule, "CSSMediaRule")) {
        if (holds(rule.media)) walk(rule.cssRules, sheet, context);
      } else if (isA(rule, "CSSSupportsRule")) {
        if (CSS.supports(rule.conditionText)) walk(rule.cssRules, sheet, context);
      } else if (isA(rule, "CSSContainerRule")) {
        walk(rule.cssRules, sheet, { ...context, containers: [...context.containers, rule.conditionText] });
      } else if (isA(rule, "CSSLayerBlockRule")) {
        walk(rule.cssRules, sheet, { ...context, layer: declare(context.layer, rule.name) });
      } else if (isA(rule, "CSSLayerStatementRule")) {
        for (const name of rule.nameList) declare(context.layer, name);
      } else if (isA(rule, "CSSScopeRule")) {
        gaps.push({ sheet, why: "scope" });
      }
    }
  };

  const read = (from, context) => {
    const owner = from.ownerNode?.localName === "style" ? from.ownerNode : null;
    const sheet = {
      href: from.href ?? null,
      viteId: owner?.getAttribute("data-vite-dev-id") ?? null,
      styleIndex: owner ? styles.indexOf(owner) + 1 : null,
      constructed: !from.href && !from.ownerNode && !from.ownerRule,
    };
    let list;
    try {
      list = from.cssRules;
    } catch (error) {
      if (error.name !== "SecurityError") {
        gaps.push({ sheet, why: "unreadable", message: String(error.message) });
        return;
      }
    }
    if (!list) {
      unread.push(sheet);
      gaps.push({ sheet, why: "origin" });
      return;
    }
    walk(list, sheet, context);
  };

  // The adopted sheets come after the document's own in the cascade.
  for (const sheet of [...document.styleSheets, ...document.adoptedStyleSheets]) {
    if (!sheet.disabled && holds(sheet.media)) read(sheet, { layer: unlayered, containers: [], selectors: null, selector: null });
  }

  let ranked = 0;
  const rank = (node) => {
    node.sublayers.forEach(rank);
    node.rank = ranked++;
  };
  rank(unlayered);
  if (layers > 1) gaps.push(...unread.slice(0, unsure).map((sheet) => ({ sheet, why: "layers" })));

  return {
    // The sort is stable, so rules of one layer and specificity keep their source order.
    rules: rules
      .sort((a, b) => a.layer.rank - b.layer.rank || compare(a.specificity, b.specificity))
      .map((rule) => ({ ...rule, layer: rule.layer.path.join(".") || null, layerKey: rule.layer.rank })),
    inline: element.style ? declarations(element.style) : [],
    gaps,
  };
}
