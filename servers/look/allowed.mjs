// What a drawn page may hold: the one list of elements and attributes, and the one rule that reads
// it. `look page` refuses by it, naming the line, and the page's own script draws by it, whatever
// a page.json holds; server.mjs puts both into that script.
//
// Nothing here is a list of what is forbidden: an element or attribute that is not named cannot be
// written, a <link>, a frame, a script and a handler among them, nor an address in src or href.
const words = (text) => text.trim().split(/\s+/);

export const LISTS = {
  html: words(`
    div span p h1 h2 h3 h4 h5 h6 ul ol li dl dt dd a button input textarea select option optgroup
    label table caption colgroup col thead tbody tfoot tr th td img header footer main nav section
    article aside form fieldset legend details summary b i em strong small code pre br hr time
    figure figcaption kbd mark sub sup u s del ins abbr blockquote q cite address output progress
    meter`),
  svg: words(`
    svg g path circle rect line polyline polygon ellipse text tspan defs linearGradient
    radialGradient stop clipPath mask title`),
  attributes: words(`
    class id style type value placeholder checked disabled selected for title alt role tabindex
    colspan rowspan scope rows cols open name readonly required multiple min max step maxlength
    size start datetime label lang dir hidden width height
    viewBox preserveAspectRatio d cx cy r rx ry x y x1 y1 x2 y2 dx dy fx fy points pathLength
    fill fill-opacity fill-rule clip-rule clip-path mask opacity transform vector-effect
    stroke stroke-width stroke-opacity stroke-linecap stroke-linejoin stroke-dasharray
    stroke-dashoffset stroke-miterlimit offset stop-color stop-opacity gradientUnits
    gradientTransform text-anchor dominant-baseline font-family font-size font-weight`),
  // An app's own names for its styles and for a screen reader; no browser acts on a data- one.
  named: "^(aria|data)-[a-z0-9-]+$",
  // The only two attributes whose value is checked, each with its element and value.
  image: "^data:image/",
  nowhere: "#_",
};

// Why the element cannot be drawn, `{}` for itself and `{ attribute }` for one of its attributes,
// or null. The browser runs this function's own text, so it reads nothing but its arguments.
export function refusal(lists, inSvg, element, attributes) {
  if (!lists[inSvg ? "svg" : "html"].includes(element)) return {};
  for (const [attribute, value] of Object.entries(attributes)) {
    if (typeof value !== "string") return { attribute };
    const allowed =
      attribute === "src"
        ? element === "img" && new RegExp(lists.image).test(value)
        : attribute === "href"
          ? element === "a" && !inSvg && value === lists.nowhere
          : lists.attributes.includes(attribute) || new RegExp(lists.named).test(attribute);
    if (!allowed) return { attribute };
  }
  return null;
}
