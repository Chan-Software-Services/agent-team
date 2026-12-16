// The keyboard pass of the ui-check skill: run as `chrome-devtools-axi run < keyboard-pass.js`, with
// the `page` global that command gives a script (only this script's own console.log reaches stdout).
// It takes no arguments and presses Tab through the open page, then prints one line per focus stop
// and its end lines:
//
//   <n>. <role> "<name>" <w>x<h> at <x>,<y> look: <changes>[ hidden][ outside][ repeat]
//   stops: <n>, closed|open|lost|error: <message>
//   escape: closed, focus on <role> "<name>"   (or `escape: still open` or `escape: error: <message>`;
//   only when a modal was open and the pass did not end in an error)
//
// Scope: an open modal (`dialog:modal`, or a visible [aria-modal="true"] that is not aria-hidden or
// inert, as a closed drawer is) when there is one, else the
// page. The pass starts at the scope's beginning, presses Tab at most 100 times with two animation
// frames after each, and ends `closed` when focus is back on stop 1, `open` after 100 presses, `lost`
// after two presses in a row that left focus on no control, `error` when a step throws (the page
// changing under the pass), with every stop taken before it. The session judges the lines, never this
// script; the skill says what each means.
//
// `look:` lists what focus changed as `<who>:<property>`, joined by ", ", or `none`, or `unknown` when the stop's rest look could not be read. <who> is `self`
// or `up1` to `up4`, the box that many levels up, since a box around a control may draw its focus;
// each property is read focused right after the press and at rest after the next press.

const MAX_PRESSES = 100;

// Runs in the page, sent as source with its mode, so it uses nothing outside itself. `window.__kp`
// holds the pass's state in the page, and is how a page that changed under the pass shows: its new
// document has none.
//   start: find the scope and put Tab's starting point at its beginning.
//   probe: after a press, the rest look of the last stop (focus has left it), then the focused one.
//   rest: the last stop's rest look, read when a press gave none (focus stayed on it) and once the pass has ended; focus goes back to that stop.
//   escape: after Escape, whether the modal is still open and what has focus.
const inPage = async (mode) => {
  const text = (s) => (s || "").replace(/\s+/g, " ").trim();
  const up = (el) => el.parentElement || (el.getRootNode() instanceof ShadowRoot ? el.getRootNode().host : null);
  // A modal is open when it has a box, is not visibility:hidden and neither it nor a box above it is
  // aria-hidden="true" or inert: a closed drawer often keeps its box, slid out of the window.
  const open = (e) => {
    const r = e.getBoundingClientRect();
    return Boolean(r.width && r.height) && getComputedStyle(e).visibility !== "hidden" && !e.closest('[aria-hidden="true"], [inert]');
  };
  const frames = (count) => new Promise((resolve) => {
    let seen = 0;
    const tick = () => (++seen === count ? resolve() : requestAnimationFrame(tick));
    requestAnimationFrame(tick);
    setTimeout(resolve, 250);
  });
  const focused = () => {
    let el = document.activeElement;
    while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
    return !el || el === document.body || el === document.documentElement ? null : el;
  };
  const describe = (el) => {
    const root = el.getRootNode();
    const labelled = (el.getAttribute("aria-labelledby") || "").split(/\s+/)
      .map((id) => text(root.getElementById ? root.getElementById(id)?.textContent : ""))
      .filter(Boolean).join(" ");
    const label = el.labels && el.labels[0] ? text(el.labels[0].textContent) : "";
    const images = [...el.querySelectorAll("img[alt]")].map((i) => i.alt).join(" ");
    const name = [el.getAttribute("aria-label"), labelled, label, el.tagName === "INPUT" ? "" : el.innerText ?? el.textContent, images,
      el.getAttribute("title"), el.getAttribute("placeholder"), el.value].map(text).find(Boolean) || "";
    const tag = el.tagName.toLowerCase();
    return { role: el.getAttribute("role") || (tag === "input" ? `input[${el.type}]` : tag), name: name.slice(0, 40) };
  };
  const props = ["outline-style", "outline-color", "outline-width", "box-shadow", "border-color",
    "background-color", "color", "text-decoration-line"];
  const looks = (el) => {
    const out = [];
    for (let box = el, level = 0; level < 5; level++, box = box && up(box)) {
      const style = box ? getComputedStyle(box) : null;
      out.push(Object.fromEntries(props.map((p) => [p, style ? style.getPropertyValue(p) : ""])));
    }
    return out;
  };

  if (mode === "start") {
    const modal = document.querySelector("dialog:modal") ||
      [...document.querySelectorAll('[aria-modal="true"]')].find(open) || null;
    window.__kp = { scope: modal, first: null, last: null, seen: new Set() };
    // Chrome starts Tab where focus or a click last was, so put the starting point at the scope's
    // beginning with a throw-away element, which also drops the focus the page has.
    const holder = modal || document.body;
    const mark = document.createElement("span");
    mark.tabIndex = -1;
    mark.setAttribute("style", "position:fixed;width:0;height:0;outline:none;opacity:0");
    holder.insertBefore(mark, holder.firstChild);
    mark.focus({ preventScroll: true });
    mark.remove();
    return { modal: Boolean(modal) };
  }

  const kp = window.__kp;
  if (!kp) throw new Error("the page changed under the pass");
  if (mode === "rest") {
    if (!kp.last || !kp.last.isConnected) return null;
    kp.last.blur();
    await frames(2);
    const rest = looks(kp.last);
    // Leave focus where Tab left it: Escape goes to the focused element, and a modal may listen there.
    kp.last.focus({ preventScroll: true });
    return rest;
  }
  if (mode === "escape") {
    await frames(2);
    const scope = kp.scope;
    const stillOpen = Boolean(scope && scope.isConnected && open(scope) && (scope.tagName !== "DIALOG" || scope.open));
    const el = focused();
    return { open: stillOpen, ...(el ? describe(el) : { role: "body", name: "" }) };
  }

  await frames(2);
  const el = focused();
  // A press that leaves focus where it was has no rest look to read: the caller blurs and reads it.
  const rest = kp.last && kp.last.isConnected && kp.last !== el ? looks(kp.last) : null;
  if (!el) {
    kp.last = null;
    return { rest, stop: null };
  }
  const r = el.getBoundingClientRect();
  const inside = (scope, node) => {
    for (; node; node = up(node)) if (node === scope) return true;
    return false;
  };
  const stop = {
    ...describe(el),
    w: Math.round(r.width),
    h: Math.round(r.height),
    x: Math.round(r.left),
    y: Math.round(r.top),
    hidden: !r.width || !r.height || r.right <= 0 || r.bottom <= 0 || r.left >= innerWidth || r.top >= innerHeight,
    outside: Boolean(kp.scope) && !inside(kp.scope, el),
    repeat: kp.seen.has(el) && el !== kp.first,
    first: el === kp.first,
    focused: looks(el),
  };
  if (!kp.first) kp.first = el;
  kp.seen.add(el);
  kp.last = el;
  return { rest, stop };
};
const inPageCall = (mode) => `() => (${inPage})(${JSON.stringify(mode)})`;

const lines = [];
let stops = 0;
let end = "open";
let pending = null; // the last stop taken: its line so far and its focused look
let bodyRun = 0;
let scoped = false;

// What focus changed: the properties whose focused and rest values differ, per box.
const look = (focused, rest) => {
  const who = ["self", "up1", "up2", "up3", "up4"];
  const changes = [];
  for (let level = 0; level < 5; level++) {
    for (const property of Object.keys(focused[level])) {
      if (focused[level][property] !== rest[level][property]) changes.push(`${who[level]}:${property}`);
    }
  }
  return changes.length ? changes.join(", ") : "none";
};
const settle = (rest) => {
  if (!pending) return;
  const { stop, n } = pending;
  const flags = [stop.hidden ? " hidden" : "", stop.outside ? " outside" : "", stop.repeat ? " repeat" : ""].join("");
  lines.push(`${n}. ${stop.role} "${stop.name}" ${stop.w}x${stop.h} at ${stop.x},${stop.y} look: ${rest ? look(stop.focused, rest) : "unknown"}${flags}`);
  pending = null;
};
const message = (error) => String(error?.message ?? error).split("\n")[0].replace(/^Error: /, "").replace(/\s+/g, " ").slice(0, 200);

try {
  scoped = (await page.eval(inPageCall("start"))).modal;
  for (let presses = 0; presses < MAX_PRESSES; presses++) {
    await page.press("Tab");
    const { rest, stop } = await page.eval(inPageCall("probe"));
    if (!stop) {
      settle(rest ?? (pending ? await page.eval(inPageCall("rest")) : null));
      if (++bodyRun === 2) {
        end = "lost";
        break;
      }
      continue;
    }
    bodyRun = 0;
    if (stop.first && stops > 0) {
      settle(rest ?? (await page.eval(inPageCall("rest"))));
      end = "closed";
      break;
    }
    settle(rest ?? (pending ? await page.eval(inPageCall("rest")) : null));
    pending = { stop, n: ++stops };
  }
  if (pending) settle(await page.eval(inPageCall("rest")));
} catch (error) {
  end = `error: ${message(error)}`;
  if (pending) {
    let rest = null;
    try {
      rest = await page.eval(inPageCall("rest"));
    } catch {
      // the page is gone: the look stays unknown
    }
    settle(rest);
  }
}
lines.push(`stops: ${stops}, ${end}`);

if (scoped && !end.startsWith("error")) {
  try {
    await page.press("Escape");
    const after = await page.eval(inPageCall("escape"));
    lines.push(after.open ? "escape: still open" : `escape: closed, focus on ${after.role} "${after.name}"`);
  } catch (error) {
    lines.push(`escape: error: ${message(error)}`);
  }
}
await page.eval(() => { delete window.__kp; return "ok"; }).catch(() => {});
console.log(lines.join("\n"));
