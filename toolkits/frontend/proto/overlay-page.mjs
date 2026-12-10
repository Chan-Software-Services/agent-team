// The overlay's Playwright side, one for every engine's driver: the init scripts and the binding
// of the window's page, the state pushed to a page, the test seam's acts on a page's toolbar, by
// role and accessible name as Daniel's clicks are, and its reading of a page and its link to
// follow.
//
//   await installOverlay(page, onMessage)
//                              adds to `page`'s context the binding window.__protoHost and the kit
//                              with its adapters as an init script, and to `page`, the window's, the
//                              overlay as one, so it has them before its own scripts at every load
//                              (both run in the top frame alone); the overlay is in no other page.
//                              Answers the secret this installation's overlay signs with (mac.mjs),
//                              new each time: the overlay's init script is one closure holding it,
//                              page/mac.js and overlay.js, so a page's scripts have no name for
//                              any of them; each message is answered by onMessage(message,
//                              { own }), `own` true only for the main frame of `page` while that
//                              frame is on localhost (guards.mjs's isLocalUrl); a frame that is not
//                              it is answered { show: false } to hello by the host
//   kitSource()                the kit (page/kit.js) and the adapters that register with it
//                              (page/adapter-attr.js, page/adapter-vue.js), one script in that
//                              order, to run in a page that has no init script of it
//   pushState(page, state)     window.__protoOverlay.update(state) in `page` while it is on
//                              localhost, else nothing; a page between documents is skipped, its
//                              next hello reads the state
//   await toolbarAction(page, { action, name, value })
//                              the test seam's act on the page's toolbar: "select" the option
//                              `value` (its value or its text) of the combobox `name`, "fill" the
//                              textbox or spinbutton `name` with `value`, "click" the button
//                              `name`, each by Playwright's role locators inside <proto-overlay>,
//                              "press" the key `value` on the page's keyboard; "read" answers
//                              { drawn, collapsed, status, controls, aria }: each control by its
//                              accessible name, { role, value, disabled }, a toggle's pressed, and
//                              a combobox's options [{ value, text, disabled, title }], from
//                              Playwright's aria snapshot of the element, which `aria` holds, taken
//                              anew when a control of it goes before it is read
//   await pointerAction(page, { action, x, y, toX, toY })
//                              the test seam's act of the page's mouse, trusted input in every
//                              engine, in CSS pixels of the viewport: "move" to x, y, "click" there,
//                              or "drag" from there to toX, toY
//   await pageMetrics(page)    the test seam's "metrics": the page's own innerWidth, innerHeight,
//                              layoutWidth and layoutHeight (the document element's client size,
//                              the layout viewport), devicePixelRatio, maxTouchPoints, userAgent,
//                              cookie and url
//   await testLink(page, href) the test seam's link for "navigate": an <a> to `href` added at the
//                              page's top-left corner, its element handle, which a driver follows
//                              with pressTestLink and then takes out with removeTestLink
//   await pressTestLink(link)  that link followed by Enter on it, as a user at the keyboard does,
//                              never by a click: the browser sends a click to what it has drawn at
//                              that point, which can lag the page, so a click on a link not yet
//                              drawn goes into a cross-origin frame under it, Playwright takes it
//                              as done, and nothing navigates
//   await removeTestLink(link) the cleanup after it: the link removed, when the page still holds
//                              its document, and its handle disposed. When the link still has the
//                              focus, the focus goes back to the element that had it at testLink,
//                              found through open shadow roots; a focus the navigate moved stays
//                              where it is. A focus that was inside a frame or a closed shadow
//                              root, which this does not reach into, goes back to the frame or the
//                              root's host at most
//   await popupReport(context, url)
//                              a second page of the window's context opened at `url`, as another
//                              tab sharing it is: { overlay, shown, drawn }, the type of its
//                              window.__protoOverlay, the answer to its hello and its count of
//                              <proto-overlay> elements; then closed
import { readFileSync } from "node:fs";
import { isLocalUrl } from "./guards.mjs";
import { mintSecret } from "./mac.mjs";

const source = (name) => readFileSync(new URL(name, import.meta.url), "utf8");

// One script: Playwright runs a context's init scripts in no promised order.
export const kitSource = () => ["./page/kit.js", "./page/adapter-attr.js", "./page/adapter-vue.js"].map(source).join("\n");

const overlaySource = (secret) => `(() => {
"use strict";
if (window.top !== window) return;
const protoWindowKey = ${JSON.stringify(secret)};
${source("./page/mac.js")}
${source("./overlay.js")}
})();
`;

const actionTimeoutMs = 5_000;
const readings = 10;
const roles = ["combobox", "spinbutton", "textbox", "button"];

export async function installOverlay(page, onMessage) {
  const secret = mintSecret();
  const context = page.context();
  await context.exposeBinding("__protoHost", async (source, message) => {
    // The window's page off localhost (the Agent Chrome's tab, which no route guards, or a
    // redirect) is any other page: no toolbar, and its scripts drive nothing.
    const own = source.page === page && source.frame === page.mainFrame() && isLocalUrl(source.frame.url());
    return onMessage ? onMessage(message, { own }) : { show: false };
  });
  await context.addInitScript({ content: kitSource() });
  // The overlay, with its secret, goes to the window's page alone.
  await page.addInitScript({ content: overlaySource(secret) });
  return secret;
}

export const pushState = async (page, state) => {
  if (!isLocalUrl(page.url())) return;
  await page.evaluate((next) => window.__protoOverlay?.update(next), state).catch(() => {});
};

// The aria snapshot's nodes, depth first.
function* nodes(list) {
  for (const node of Array.isArray(list) ? list : [list]) {
    if (node === null || typeof node !== "object") continue;
    yield node;
    if (node.children) yield* nodes(node.children);
  }
}

// One reading of the toolbar, or null when a control of its snapshot is no longer there to be read.
async function readOnce(overlay) {
  const aria = await overlay.ariaSnapshotJSON({ timeout: actionTimeoutMs });
  const controls = {};
  let status = null;
  let toolbar = false;
  for (const node of nodes(aria)) {
    if (node.role === "toolbar" && node.name === "Prototype targets") toolbar = true;
    if (node.role === "status") status = [...nodes(node.children ?? [])].filter((each) => each.role === "text").map((each) => each.text).join("") || node.text || null;
    if (!roles.includes(node.role) || !node.name) continue;
    // evaluateAll waits for nothing: a control that has gone answers none at once.
    const found = await overlay.getByRole(node.role, { name: node.name, exact: true }).evaluateAll((fields, role) => fields.map((field) => ({
      role,
      value: field.tagName === "BUTTON" ? null : field.value,
      disabled: field.disabled,
      ...(field.hasAttribute("aria-pressed") ? { pressed: field.getAttribute("aria-pressed") === "true" } : {}),
      ...(field.tagName === "SELECT"
        ? { options: [...field.options].map((option) => ({ value: option.value, text: option.text, disabled: option.disabled, title: option.title || null })) }
        : {}),
    })), node.role);
    if (found.length === 0) return null;
    if (found.length > 1) throw new Error(`the toolbar has ${found.length} controls of role ${node.role} named ${node.name}`);
    [controls[node.name]] = found;
  }
  return { drawn: true, collapsed: !toolbar && "proto" in controls, status, controls, aria };
}

async function read(page) {
  const overlay = page.locator("proto-overlay");
  if ((await overlay.count()) === 0) return { drawn: false };
  // The overlay draws its toolbar anew under a reading, as when a selection is sent.
  for (let reading = 1; reading <= readings; reading++) {
    const answer = await readOnce(overlay);
    if (answer) return answer;
  }
  throw new Error(`the toolbar's controls kept changing through ${readings} readings`);
}

export async function toolbarAction(page, { action, name, value }) {
  if (action === "read") return read(page);
  const overlay = page.locator("proto-overlay");
  const options = { timeout: actionTimeoutMs };
  if (action === "select") {
    const select = overlay.getByRole("combobox", { name, exact: true });
    // Its value, else its text, as a click on the option is.
    const values = await select.evaluate((field) => [...field.options].map((option) => [option.value, option.text]), undefined, options);
    const match = values.find(([optionValue]) => optionValue === value) ?? values.find(([, text]) => text === value);
    if (!match) throw new Error(`the ${name} select has no option ${JSON.stringify(value)}`);
    await select.selectOption(match[0], options);
  } else if (action === "fill") {
    const named = (role) => overlay.getByRole(role, { name, exact: true });
    await named("textbox").or(named("spinbutton")).fill(String(value), options);
  } else if (action === "click") {
    await overlay.getByRole("button", { name, exact: true }).click(options);
  } else if (action === "press") {
    await page.keyboard.press(String(value));
  }
  return { done: action };
}

export async function pointerAction(page, { action, x, y, toX, toY }) {
  if (action === "click") {
    await page.mouse.click(x, y);
  } else {
    await page.mouse.move(x, y);
    if (action === "drag") {
      await page.mouse.down();
      await page.mouse.move(toX, toY, { steps: 5 });
      await page.mouse.up();
    }
  }
  return { done: action };
}

export const pageMetrics = (page) => page.evaluate(() => ({
  innerWidth,
  innerHeight,
  layoutWidth: document.documentElement.clientWidth,
  layoutHeight: document.documentElement.clientHeight,
  devicePixelRatio,
  maxTouchPoints: navigator.maxTouchPoints,
  userAgent: navigator.userAgent,
  cookie: document.cookie,
  url: location.href,
}));

// Fixed, so focusing it never scrolls the page.
export const testLink = (page, href) => page.evaluateHandle((to) => {
  const anchor = document.createElement("a");
  anchor.href = to;
  anchor.textContent = "proto test link";
  anchor.style.cssText = "position: fixed; left: 0; top: 0";
  let focused = document.activeElement;
  while (focused?.shadowRoot?.activeElement) focused = focused.shadowRoot.activeElement;
  anchor.focusedBefore = focused;
  document.body.append(anchor);
  return anchor;
}, href);

export const pressTestLink = (link) => link.asElement().press("Enter");

export async function removeTestLink(link) {
  // A navigate that left the document leaves nothing to remove, and the evaluate fails.
  await link.evaluate((anchor) => {
    // A focus the navigate moved, as to a fragment's target, stays where it is.
    const held = document.activeElement === anchor;
    anchor.remove();
    if (held) anchor.focusedBefore?.focus({ preventScroll: true });
  }).catch(() => {});
  await link.dispose().catch(() => {});
}

export async function popupReport(context, url) {
  const page = await context.newPage();
  try {
    await page.goto(url, { waitUntil: "load", timeout: 30_000 });
    return await page.evaluate(async () => ({
      overlay: typeof window.__protoOverlay,
      shown: window.__protoOverlay ? await window.__protoOverlay.ready : null,
      drawn: document.querySelectorAll("proto-overlay").length,
    }));
  } finally {
    await page.close().catch(() => {});
  }
}
