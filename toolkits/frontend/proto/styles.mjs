// A selection item's styles, its items/<k>/styles.md (collector.mjs).
//
//   await itemStyles(page, k, { name, box })
//                              { markdown, stylesheets, absent } for the item the page's kit holds
//                              as k: "# Item <k>: <name>", then "## Computed", one "- <property>:
//                              <value>" a line for the fixed list below, in its order, then the
//                              item's border box. `stylesheets` the files of its matched rules
//                              and `absent` the parts not given: no matched rules are collected,
//                              named { part: "matched rules", reason: "not collected" }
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

const round = (number) => Math.round(number * 100) / 100;

export async function itemStyles(page, k, { name, box }) {
  const computed = await page.evaluate(({ item, list }) => {
    const element = window.__protoPage.element(item);
    if (!element?.isConnected) throw new Error("the selected element left the page");
    const style = getComputedStyle(element);
    return list.map((property) => [property, style.getPropertyValue(property)]);
  }, { item: k, list: properties });
  const lines = [
    `# Item ${k}: ${name}`,
    "",
    "## Computed",
    "",
    ...computed.map(([property, value]) => `- ${property}: ${value}`),
    `- border box: ${round(box.width)}x${round(box.height)} at ${round(box.x)},${round(box.y)}`,
  ];
  return { markdown: `${lines.join("\n")}\n`, stylesheets: [], absent: [{ part: "matched rules", reason: "not collected" }] };
}
