// The one script of a drawn page: it makes the page's elements from page.json, by the list and the
// rule of allowed.mjs, which server.mjs puts above it as LISTS and refusal. The page's CSS and
// texts go in as text, so nothing in them is ever read as markup.
{
  const data = document.getElementById("page");
  // Taken now, since an element of the page can be named like a property of the document.
  const { head, body } = document;
  const page = JSON.parse(data.textContent);
  data.remove();
  document.currentScript.remove();

  // The page's named states, each "off" until the address or a click sets it.
  const states = new Map(new URLSearchParams(location.search));
  const watchers = [];
  const redraw = () => watchers.forEach((watch) => watch());

  // "tab=two" as [name, value]; a state's name and value are plain words.
  const pair = (text, value = /^[\w.-]+$/) => {
    const at = text.indexOf("=");
    if (at < 1 || !/^[\w.-]+$/.test(text.slice(0, at)) || !value.test(text.slice(at + 1))) {
      throw new Error(`not a state: ${text}`);
    }
    return [text.slice(0, at), text.slice(at + 1)];
  };
  const words = (text) => text.split(/\s+/).filter(Boolean);
  // Whether "tab=one|two drawer=on" holds: either value, and both states.
  const condition = (text) => {
    const pairs = words(text).map((word) => pair(word, /^[\w.-]+(\|[\w.-]+)*$/));
    if (!pairs.length) throw new Error(`not a state: ${text}`);
    return () => pairs.every(([name, values]) =>
      values.split("|").includes(states.get(name) ?? "off"));
  };

  const behaviours = {
    "data-set": (element, text) => {
      const pairs = words(text).map((word) => pair(word));
      element.addEventListener("click", () => {
        for (const [name, value] of pairs) states.set(name, value);
        redraw();
      });
    },
    "data-toggle": (element, text) => {
      const [name] = pair(`${text}=on`);
      element.addEventListener("click", () => {
        states.set(name, states.get(name) === "on" ? "off" : "on");
        redraw();
      });
    },
    // Out of the page while it does not hold, so no rule of the app can show it.
    "data-when": (element, text) => {
      if (element === body) throw new Error("not allowed: data-when on the body");
      const holds = condition(text);
      const place = document.createComment("");
      watchers.push(() => {
        const [shown, other] = holds() ? [element, place] : [place, element];
        if (other.parentNode) other.replaceWith(shown);
      });
    },
    "data-class": (element, text) => {
      const parts = text.split(";").filter((part) => part.trim()).map((part) => {
        const at = part.indexOf(":");
        if (at < 0) throw new Error(`not a state: ${part}`);
        return [condition(part.slice(0, at)), words(part.slice(at + 1))];
      });
      const always = new Set(element.classList);
      const names = new Set(parts.flatMap(([, classes]) => classes));
      watchers.push(() => {
        const on = new Set(parts.flatMap(([holds, classes]) => (holds() ? classes : [])));
        for (const name of names) element.classList.toggle(name, on.has(name) || always.has(name));
      });
    },
  };

  const dress = (element, attributes) => {
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value);
    for (const [name, behave] of Object.entries(behaviours)) {
      if (Object.hasOwn(attributes, name)) behave(element, attributes[name]);
    }
  };
  const check = (inSvg, name, attributes) => {
    const refused = refusal(LISTS, inSvg, name, attributes);
    if (refused) throw new Error(`not allowed: ${[name, refused.attribute].filter(Boolean).join(" ")}`);
  };
  const build = (node, inSvg) => {
    if (typeof node === "string") return document.createTextNode(node);
    const [name, attributes, children] = node;
    const isSvg = inSvg || name === "svg";
    check(isSvg, name, attributes);
    const element = isSvg
      ? document.createElementNS("http://www.w3.org/2000/svg", name)
      : document.createElement(name);
    dress(element, attributes);
    // At once, since a form's fields can be named like its own methods.
    element.append(...children.map((child) => build(child, isSvg)));
    return element;
  };

  try {
    // Whole before any of it is shown: a page with a refused part is not drawn.
    const drawn = document.createDocumentFragment();
    drawn.append(...page.body.map((node) => build(node, false)));
    check(false, "div", page.root);
    dress(body, page.root);
    redraw();
    const style = document.createElement("style");
    style.textContent = page.css;
    head.append(style);
    body.append(drawn);
  } catch (error) {
    for (const { name } of [...body.attributes]) body.removeAttribute(name);
    body.textContent = error.message;
    throw error;
  }

  // A link and a form keep their looks and their keys, and lead nowhere.
  for (const event of ["click", "auxclick"]) {
    body.addEventListener(event, (happened) => {
      if (happened.target.closest("a")) happened.preventDefault();
    });
  }
  body.addEventListener("submit", (happened) => happened.preventDefault());
}
