// A selection item's styles, its items/<k>/styles.md (collector.mjs): the computed styles and the
// matched CSS rules.
//
//   await itemStyles(page, k, { name, box }, { matchedRules, root })
//       { markdown, stylesheets, absent } for the item the page's kit holds as k. `matchedRules` is
//       the driver's capability, "cdp" or "stylesheet-walk", and `root` the dev server's root, or
//       null. `markdown` is "# Item <k>: <name>"; "## Computed", one "- <property>: <value>" a line
//       for the fixed list below, in its order, then the item's border box; and "## Matched rules,
//       lowest priority first (<cdp or stylesheet walk>)": each rule that matches the element and
//       declares something as "### `<selector>` - <file>[, specificity <a>,<b>,<c> (the walk)]
//       [, @layer <name>][, @container <condition>]" over
//       "- <property>: <value>[ !important][ [overridden]]", a rule's !important ones after its
//       others (WebKit holds them so), the element's own style last as "### element.style";
//       "(none)" when there is no such rule, "Not collected: <why>." when they could not be read.
//       A nested rule's selector stands inside its parents', as "<parent> { <selector> }". A rule's
//       line is not given, and no rule the element only inherits from or the browser's own is
//       listed. `stylesheets` is each file its rules came from, once. `absent` is what could not be
//       given, each { part: "matched rules", reason }: the rules never fail the computed styles.
//
// A rule's file is its sheet's URL's path, else its <style> element's data-vite-dev-id (Vite's
// module id) without its query, either relative to the root when under it. One with neither is
// "inline <style> <n>", its place among the document's, "a shadow tree's <style>" or "a
// constructed stylesheet", and a sheet of a URL that is no file (data:, blob:) is
// "a <protocol> stylesheet".
//
// Over "cdp" the browser answers which rules match, in cascade order, on a DevTools session of the
// page's; the walk reads them from the object model (page/styles-walk.js). A declaration is marked
// "[overridden]" when it wins none of the longhands it sets in the cascade of the listed rules: a
// later rule wins; between !important ones the earlier layer's wins, the shadow tree's over the
// page's, and the element's own style over every rule of its weight; a winning revert-layer
// leaves the layers under it standing; a rule that may not apply (the walk's @container ones)
// overrides nothing. A logical property competes with the physical one it names under the
// element's writing mode and direction. A shorthand the walk reads is one declaration, marked only
// when every longhand of it is overridden.
import { readFileSync } from "node:fs";
import { firstLine } from "./first-line.mjs";
import { within } from "./within.mjs";

const properties = [
  "display", "position", "top", "right", "bottom", "left", "z-index", "box-sizing", "width", "height",
  "min-width", "min-height", "max-width", "max-height",
  "margin-top", "margin-right", "margin-bottom", "margin-left",
  "padding-top", "padding-right", "padding-bottom", "padding-left",
  "border-top-width", "border-right-width", "border-bottom-width", "border-left-width",
  "border-top-style", "border-right-style", "border-bottom-style", "border-left-style",
  "border-top-color", "border-right-color", "border-bottom-color", "border-left-color",
  "border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius",
  "flex-direction", "flex-wrap", "justify-content", "align-items", "align-self", "align-content",
  "flex-grow", "flex-shrink", "flex-basis", "row-gap", "column-gap",
  "grid-template-columns", "grid-template-rows", "grid-column", "grid-row",
  "overflow-x", "overflow-y",
  "font-family", "font-size", "font-weight", "font-style", "line-height", "letter-spacing", "text-align", "text-transform", "white-space",
  "color", "background-color", "background-image", "opacity", "visibility", "transform", "box-shadow", "cursor",
];

// Within the collector's own limit on an item's styles, so the computed ones are kept.
const rulesMs = 8_000;

const round = (number) => Math.round(number * 100) / 100;
// Page text on one line, so none of it reads as the file's own structure.
const oneLine = (text) => String(text).replace(/\s*[\p{Cc}\p{Zl}\p{Zp}]+\s*/gu, " ").trim();

// The walk's answer, as page/styles-walk.js says.
function fromWalk(page, k) {
  const walk = readFileSync(new URL("./page/styles-walk.js", import.meta.url), "utf8");
  return page.evaluate(`(() => {\n${walk}\nreturn protoStylesWalk(${k});\n})()`);
}

// What the walk answers, as the browser says it over the DevTools protocol: no specificity, and no
// gaps, since the browser reads every stylesheet it applies.
async function fromDevTools(page, k) {
  const session = await page.context().newCDPSession(page);
  try {
    const headers = new Map();
    session.on("CSS.styleSheetAdded", ({ header }) => headers.set(header.styleSheetId, header));
    await session.send("DOM.enable");
    await session.send("CSS.enable");
    await session.send("DOM.getDocument", { depth: 0 });
    const { result } = await session.send("Runtime.evaluate", { expression: `window.__protoPage.element(${k})` });
    if (!result.objectId) throw new Error("the selected element left the page");
    const { nodeId } = await session.send("DOM.requestNode", { objectId: result.objectId });
    const matched = await session.send("CSS.getMatchedStylesForNode", { nodeId });

    // The sheets named by the rules, each asked about once.
    const sheets = new Map();
    const sheetOf = async (id) => {
      if (!sheets.has(id)) sheets.set(id, await sheetFacts(session, headers.get(id)));
      return sheets.get(id);
    };
    // The declarations with authored text, which leaves out what the browser expands them to.
    const declarations = (style) => (style?.cssProperties ?? [])
      .filter((each) => each.text && !each.disabled && each.parsedOk !== false)
      .map((each) => ({ name: each.name, value: each.value.replace(/\s*!\s*important\s*$/i, "").trim(), important: Boolean(each.important) }));

    const rules = [];
    for (const { rule } of matched.matchedCSSRules ?? []) {
      if (rule.origin === "user-agent") continue;
      const layers = rule.layers ?? [];
      // A shadow tree's rules cascade apart from the page's, as a layer of their own does.
      const shadow = /:host|::slotted/.test(rule.selectorList.text) ? "shadow " : "";
      // Nested declarations carry no selector of their own, and name their parent's first among
      // the ones they are nested under.
      const bare = rule.selectorList.selectors.length === 0;
      rules.push({
        selector: rule.selectorList.text,
        // The browser names the innermost parent first, and likewise the innermost container.
        parents: (rule.nestingSelectors ?? []).slice(bare ? 1 : 0).reverse(),
        sheet: await sheetOf(rule.styleSheetId),
        layer: layers.map((each) => each.text || "(anonymous)").join(".") || null,
        // An anonymous layer is known by where it is written.
        layerKey: shadow + layers.map((each) => each.text || `${each.styleSheetId}:${each.range?.startLine}:${each.range?.startColumn}`).join("."),
        containers: (rule.containerQueries ?? []).map((each) => each.conditionText ?? [each.name, each.text].filter(Boolean).join(" ")).reverse(),
        declarations: declarations(rule.style),
      });
    }
    return { rules, inline: declarations(matched.inlineStyle), gaps: [] };
  } finally {
    await session.detach().catch(() => {});
  }
}

// A sheet as the walk describes one, from the header the browser gave it.
async function sheetFacts(session, header) {
  const none = { href: null, viteId: null, styleIndex: null, constructed: false };
  if (!header) return none;
  if (header.isConstructed) return { ...none, constructed: true };
  // A sheet with no node of its own is an imported one.
  if (!header.ownerNode) return { ...none, href: header.sourceURL || null };
  const { object } = await session.send("DOM.resolveNode", { backendNodeId: header.ownerNode });
  const { result } = await session.send("Runtime.callFunctionOn", {
    objectId: object.objectId,
    returnByValue: true,
    functionDeclaration: `function () {
      const style = this.localName === "style";
      return {
        href: style ? null : this.sheet?.href ?? this.href ?? null,
        viteId: style ? this.getAttribute("data-vite-dev-id") : null,
        styleIndex: style ? [...document.querySelectorAll("style")].indexOf(this) + 1 : null,
        constructed: false,
      };
    }`,
  });
  return result.value;
}

// A sheet's name in a heading, and whether it is a file the page's code holds.
function fileOf({ href, viteId, styleIndex, constructed }, root) {
  const under = (path) => {
    const top = root?.replace(/\/+$/, "");
    return { name: top && path.startsWith(`${top}/`) ? path.slice(top.length + 1) : path, isFile: true };
  };
  const url = URL.canParse(href) ? new URL(href) : null;
  if (url && ["http:", "https:", "file:"].includes(url.protocol)) {
    let path = url.pathname;
    try {
      path = decodeURIComponent(path);
    } catch {
      // A path that is no UTF-8 stays as the URL has it.
    }
    return under(path);
  }
  if (href) return { name: `a ${url?.protocol ?? "nameless:"} stylesheet`, isFile: false };
  if (viteId) return under(viteId.split("?")[0]);
  if (styleIndex) return { name: `inline <style> ${styleIndex}`, isFile: false };
  if (styleIndex === 0) return { name: "a shadow tree's <style>", isFile: false };
  return { name: constructed ? "a constructed stylesheet" : "a stylesheet with no file", isFile: false };
}

function gapReason({ why, sheet, message, conditions }, { k, root }) {
  if (why === "shadow") return `item ${k}: the rules of a shadow tree that styles the element are not walked`;
  if (why === "container") return `${conditions.map((each) => `@container ${oneLine(each)}`).join(", ")}: whether it applies cannot be asked, so its declarations override nothing here`;
  const name = () => oneLine(fileOf(sheet, root).name);
  if (why === "origin") return `${oneLine(sheet.href ?? name())}: another origin's stylesheet cannot be read`;
  if (why === "layers") return `${oneLine(sheet.href ?? name())}: its cascade layers are unknown, so the rules of the page's layers may be out of order`;
  if (why === "scope") return `${name()}: its @scope rules are not walked`;
  return `${name()}: its rules cannot be read: ${oneLine(message)}`;
}

// The physical longhand a logical one sets on an element of this writing mode and direction.
function physical(property, { mode, direction }) {
  const vertical = mode !== "horizontal-tb";
  const reversed = direction === "rtl";
  const opposite = { top: "bottom", bottom: "top", left: "right", right: "left" };
  const starts = {
    block: !vertical ? "top" : mode.endsWith("-rl") ? "right" : "left",
    inline: !vertical ? (reversed ? "right" : "left") : (mode === "sideways-lr") !== reversed ? "bottom" : "top",
  };
  const side = (axis, end) => (end === "start" ? starts[axis] : opposite[starts[axis]]);
  const across = (axis) => (axis === "inline") !== vertical;
  return property
    .replace(/^(margin|padding|scroll-margin|scroll-padding)-(block|inline)-(start|end)$/, (_, box, axis, end) => `${box}-${side(axis, end)}`)
    .replace(/^inset-(block|inline)-(start|end)$/, (_, axis, end) => side(axis, end))
    .replace(/^border-(block|inline)-(start|end)-(width|style|color)$/, (_, axis, end, part) => `border-${side(axis, end)}-${part}`)
    .replace(/^border-(start|end)-(start|end)-radius$/, (_, block, inline) => {
      const corner = [side("block", block), side("inline", inline)];
      if (vertical) corner.reverse();
      return `border-${corner.join("-")}-radius`;
    })
    .replace(/^(min-|max-|contain-intrinsic-)?(block|inline)-size$/, (_, before = "", axis) => `${before}${across(axis) ? "width" : "height"}`)
    .replace(/^(overflow|overscroll-behavior)-(block|inline)$/, (_, name, axis) => `${name}-${across(axis) ? "x" : "y"}`);
}

// Whether one claim on a longhand wins over another, each { rule, declaration, at }, `at` its place
// in the listed order: !important first; between !important ones of two rules, the element's own
// style, then the earlier layer's; else the later.
function beats(one, other) {
  const { important } = one.declaration;
  if (important !== other.declaration.important) return important;
  if (important && one.rule !== other.rule) {
    if (one.rule.inline || other.rule.inline) return Boolean(one.rule.inline);
    if (one.rule.layerKey !== other.rule.layerKey) return one.at < other.at;
  }
  return one.at > other.at;
}

// The declarations in effect on a longhand at least, of rules lowest priority first.
async function winners(page, k, rules) {
  const names = [...new Set(rules.flatMap((rule) => rule.declarations.map((each) => each.name)))];
  const known = await page.evaluate(({ item, list }) => {
    const style = getComputedStyle(window.__protoPage.element(item));
    return {
      mode: style.writingMode,
      direction: style.direction,
      // What the engine itself expands each property to.
      longhands: list.map((name) => {
        const probe = document.createElement("div").style;
        probe.setProperty(name, "inherit");
        return probe.length ? [...probe] : [name];
      }),
    };
  }, { item: k, list: names });
  const expanded = new Map(names.map((name, index) => [name, known.longhands[index].map((each) => physical(each, known))]));

  // The claims on each longhand, and apart those of the rules that may not apply.
  const claims = new Map();
  const unasked = [];
  let at = 0;
  for (const rule of rules) {
    for (const declaration of rule.declarations) {
      const claim = { rule, declaration, at: at++ };
      for (const property of expanded.get(declaration.name)) {
        if (rule.unasked) unasked.push({ property, claim });
        else claims.set(property, [...(claims.get(property) ?? []), claim]);
      }
    }
  }
  const strongest = (list) => list.reduce((best, each) => (beats(each, best) ? each : best));
  const won = new Set();
  const first = new Map();
  for (const [property, list] of claims) {
    first.set(property, strongest(list));
    let left = list;
    while (left.length > 0) {
      const winner = strongest(left);
      won.add(winner.declaration);
      if (winner.declaration.value !== "revert-layer") break;
      // It hands the property back to the layers under its own.
      left = left.filter((each) => each.rule.layerKey !== winner.rule.layerKey);
    }
  }
  for (const { property, claim } of unasked) {
    if (!first.has(property) || beats(claim, first.get(property))) won.add(claim.declaration);
  }
  return won;
}

async function matchedRules(page, k, { method, root }) {
  const found = method === "cdp" ? await fromDevTools(page, k) : await fromWalk(page, k);
  const rules = [...found.rules, { inline: true, declarations: found.inline }].filter((rule) => rule.declarations.length > 0);
  const won = await winners(page, k, rules);
  const files = new Set();
  const blocks = rules.map((rule) => {
    const heading = [];
    if (rule.inline) heading.push("### element.style");
    else {
      const { name, isFile } = fileOf(rule.sheet, root);
      if (isFile) files.add(oneLine(name));
      const selector = rule.parents.reduceRight((inner, outer) => `${outer} { ${inner} }`, rule.selector);
      heading.push(`### \`${oneLine(selector)}\` - ${oneLine(name)}`);
      if (rule.specificity) heading.push(`specificity ${rule.specificity.join(",")}`);
      if (rule.layer) heading.push(`@layer ${oneLine(rule.layer)}`);
      for (const condition of rule.containers) heading.push(`@container ${oneLine(condition)}`);
    }
    // WebKit holds a rule's !important declarations after its others: every engine lists them so.
    const listed = [...rule.declarations].sort((one, other) => Number(one.important) - Number(other.important));
    const lines = listed.map((declaration) => {
      const { name, value, important } = declaration;
      // A custom property's value may be empty; any other empty one is a value not held.
      const shown = value || name.startsWith("--") ? value : "(set by a shorthand with var(), which cannot be read here)";
      return `- ${oneLine(name)}: ${oneLine(shown)}${important ? " !important" : ""}${won.has(declaration) ? "" : " [overridden]"}\n`;
    });
    return `${heading.join(", ")}\n\n${lines.join("")}`;
  });
  return {
    text: blocks.join("\n") || "(none)\n",
    stylesheets: [...files],
    reasons: [...new Set(found.gaps.map((gap) => gapReason(gap, { k, root })))],
  };
}

export async function itemStyles(page, k, { name, box }, { matchedRules: method, root }) {
  const computed = await page.evaluate(({ item, list }) => {
    const element = window.__protoPage.element(item);
    if (!element?.isConnected) throw new Error("the selected element left the page");
    const style = getComputedStyle(element);
    return list.map((property) => [property, style.getPropertyValue(property)]);
  }, { item: k, list: properties });
  const matched = await within(matchedRules(page, k, { method, root }), rulesMs, `no answer in ${rulesMs / 1000} s`).catch((error) => {
    const why = firstLine(error);
    return { text: `Not collected: ${why}.\n`, stylesheets: [], reasons: [`item ${k}: ${why}`] };
  });
  const lines = [
    `# Item ${k}: ${name}`,
    "",
    "## Computed",
    "",
    ...computed.map(([property, value]) => `- ${property}: ${value}`),
    `- border box: ${round(box.width)}x${round(box.height)} at ${round(box.x)},${round(box.y)}`,
    "",
    `## Matched rules, lowest priority first (${method === "cdp" ? "cdp" : "stylesheet walk"})`,
    "",
  ];
  return {
    markdown: `${lines.join("\n")}\n${matched.text}`,
    stylesheets: matched.stylesheets,
    absent: matched.reasons.map((reason) => ({ part: "matched rules", reason })),
  };
}
