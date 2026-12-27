// page.html as data: the body's attributes, and each element as [name, {attributes}, [children]].
import { LISTS, refusal } from "./allowed.mjs";
import { pinned, refuse } from "./common.mjs";

const ELEMENT = 1;
const TEXT = 3;
// The elements whose content the parser gives as text, or not at all, whatever tags are in it.
const CLOSED = ["script", "style", "title", "textarea", "xmp", "template"];
const IMAGE = /^look:image:(.*)$/s;

// The list's own spelling of a name, since markup is read without regard to case and SVG has some.
const spelled = (list, name) =>
  list.find((listed) => listed.toLowerCase() === name.toLowerCase()) ?? name;

// `image` gives a named image's data URL. Every element with something off the
// list is named at once, with its line: the element itself, or else its first refused attribute.
export async function readMarkup(source, image) {
  const { parseHTML } = await pinned("linkedom");
  const { document } = parseHTML("<!doctype html><html><body></body></html>");
  const holder = document.createElement("div");
  holder.innerHTML = source;
  const problems = [];
  const lineOf = lines(source);

  // An element's data; `lineOf` counts it even when it is refused, so later lines stay right.
  const element = (node, inSvg) => {
    const written = node.localName;
    const at = lineOf(written);
    const isSvg = inSvg || written === "svg";
    const name = spelled(isSvg ? LISTS.svg : LISTS.html, written);
    const attributes = attributesOf(node, name, isSvg, at);
    const found = refusal(LISTS, isSvg, name, attributes);
    if (found) problems.push(refused(at, written, found.attribute, node));
    return [name, attributes, children(node, isSvg)];
  };

  const attributesOf = (node, name, isSvg, at) => {
    const attributes = {};
    for (const { name: written, value } of node.attributes) {
      if (written === "xmlns" || written.startsWith("xmlns:")) continue;
      const attribute = spelled(LISTS.attributes, /^(src|href|(aria|data)-.*)$/i.test(written)
        ? written.toLowerCase() : written);
      const named = attribute === "src" && name === "img" ? value.trim().match(IMAGE) : null;
      attributes[attribute] = named ? image(named[1], `page.html:${at}`) : value;
    }
    if (name === "a" && !isSvg) attributes.href = LISTS.nowhere;
    return attributes;
  };

  const children = (node, inSvg) => {
    const data = [];
    for (const child of node.childNodes) {
      if (child.nodeType === ELEMENT) data.push(element(child, inSvg));
      else if (child.nodeType !== TEXT) continue;
      // The parser ends a text at each entity.
      else if (typeof data.at(-1) === "string") data[data.length - 1] += child.data;
      else data.push(child.data);
    }
    return data;
  };

  const body = holder.children.length === 1 && holder.children[0].localName === "body"
    ? holder.children[0] : null;
  if (body && [...holder.childNodes].some((node) => node.nodeType === TEXT && node.data.trim())) {
    refuse("page.html has text outside its <body>");
  }
  let root = {};
  if (body) {
    const at = lineOf("body");
    root = attributesOf(body, "body", false, at);
    // The body is the document's own, so only its attributes are the page's.
    const found = refusal(LISTS, false, "div", root)
      ?? ("data-when" in root ? { attribute: "data-when" } : null);
    if (found) problems.push(refused(at, "body", found.attribute, body));
  }
  const data = children(body ?? holder, false);
  if (problems.length) refuse(...problems);
  return { root, body: data };
}

const refused = (line, element, attribute, node) => {
  if (attribute === undefined) return `page.html:${line}: a <${element}> cannot be in a page`;
  const written = [...node.attributes].find(({ name }) =>
    name.toLowerCase() === attribute.toLowerCase());
  const hint = attribute === "src" && element === "img"
    ? ": write look:image:<name> for an image of the recipe" : "";
  return `page.html:${line}: a <${element}> cannot have ${written?.name ?? attribute}${hint}`;
};

// A reader of lines: the nth call for a name gives the line of its nth tag in the source.
function lines(source) {
  const places = new Map();
  const tags = /<!--[\s\S]*?(?:-->|$)|<([a-z][^\s/>]*)(?:"[^"]*"|'[^']*'|[^'">])*/gi;
  for (let tag; (tag = tags.exec(source)); ) {
    if (!tag[1]) continue;
    const name = tag[1].toLowerCase();
    places.set(name, [...(places.get(name) ?? []), tag.index]);
    const end = CLOSED.includes(name) ? source.toLowerCase().indexOf(`</${name}`, tags.lastIndex) : -1;
    if (end !== -1) tags.lastIndex = end;
  }
  return (name) => {
    const index = places.get(name.toLowerCase())?.shift() ?? 0;
    return source.slice(0, index).split("\n").length;
  };
}

// Each class word the page can have, a data-class's included, in the order written.
export function classesOf({ root, body }) {
  const classes = new Set();
  const take = (attributes) => {
    const later = (attributes["data-class"] ?? "").split(";")
      .map((part) => part.slice(part.indexOf(":") + 1));
    for (const word of [attributes.class ?? "", ...later].join(" ").split(/\s+/)) {
      if (word) classes.add(word);
    }
  };
  const walk = (node) => {
    if (typeof node === "string") return;
    take(node[1]);
    node[2].forEach(walk);
  };
  take(root);
  body.forEach(walk);
  return [...classes];
}
