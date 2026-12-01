// The Inspect source: the element selected in the Elements panel of the Agent Chrome's DevTools
// (right-click, Inspect), held as the pending selection of its page's kit (page/kit.js) for a
// collection.
//
//   await takeInspected(driver, { window, ownTabOnly }, use)
//                              `driver` the agent-chrome driver's, `window` the host's window while
//                              it is on the Agent Chrome, { handle, target }, else null. Takes the
//                              first localhost tab whose DevTools has an element selected other than
//                              its default, body or html: the visible tab before the others, then
//                              the focused, then in /json/list's order (the most recently active
//                              first), as ui-capture orders them; `ownTabOnly` looks at the window's
//                              tab alone, as the toolbar's "Inspected" does. Answers what
//                              use({ page, driver, target, history }) answers, called while the tab
//                              holds the selection: the window's own tab with its target, driver and
//                              history since load; another tab as "agent-chrome/window", with the
//                              history Playwright replays (history.mjs's replayedHistory) and
//                              overlayBeforePageScripts false. Nothing is navigated, sized or
//                              closed. Throws, with one line, when no Agent Chrome answers, nothing
//                              is selected, the Chrome cannot report DevTools' selection, or the
//                              selection cannot be taken, one in a frame of another origin among
//                              them. A selected text node or shadow root is taken as the element
//                              around it.
//
// DevTools' selection is read over one short DevTools protocol session on the browser's WebSocket:
// Target.getDevToolsTarget names a tab's DevTools, where the expression the pinned
// chrome-devtools-mcp evaluates reads the Elements panel's node. The node is then resolved on the
// tab, through the window's Agent Chrome connection, or else one of its own, closed afterwards.
import { resolveTarget } from "./catalogue.mjs";
import { firstLine } from "./first-line.mjs";
import { isLocalUrl } from "./guards.mjs";
import { replayedHistory } from "./history.mjs";
import { kitSource } from "./overlay-page.mjs";
import { within } from "./within.mjs";

const answerMs = 5_000;
const nothing = "nothing is selected in the Agent Chrome's DevTools Elements panel; right-click the element, pick Inspect, then retry";
const tooOld = "this Chrome cannot report DevTools' selection (Target.getDevToolsTarget needs Chrome 144 or later)";
// The protocol's error for a command it does not have.
const unknownMethod = -32601;
const otherOrigin = "it is in a frame of another origin";

// Read in a tab's DevTools: its Elements panel's selected node, or null. `foreign` when it is a
// frame's of another process, whose node ids the tab's own session reads as other nodes'.
const selectedNode = `(async () => {
  const UI = await import("/bundled/ui/legacy/legacy.js");
  const SDK = await import("/bundled/core/sdk/sdk.js");
  const node = UI.Context.Context.instance().flavor(SDK.DOMModel.DOMNode);
  if (!node) return null;
  const foreign = node.domModel().target() !== SDK.TargetManager.TargetManager.instance().primaryPageTarget();
  return { backendNodeId: node.backendNodeId(), name: node.localName(), foreign };
})()`;
// Read in a tab, as ui-capture orders them.
const standing = "({ visible: document.visibilityState === 'visible', focus: document.hasFocus() })";
// Run on the selected node, in its frame: an element is taken, any other node's element around it,
// its parent or its shadow root's host. False in a frame that cannot reach the page's kit.
const holdNode = `function () {
  let kit;
  try {
    kit = window.top.__protoPage;
  } catch {
    return false;
  }
  kit.hold([this.nodeType === 1 ? this : this.parentElement ?? this.getRootNode().host], "inspect", { kind: "inspect" });
  return true;
}`;

// One DevTools protocol session on the browser's own WebSocket: send(method, params, sessionId)
// resolves to the command's result, or rejects with its error, its `code` the protocol's.
async function browserSession(address) {
  const version = await fetch(new URL("/json/version", address), { signal: AbortSignal.timeout(answerMs) }).then((answer) => answer.json());
  const socket = new WebSocket(version.webSocketDebuggerUrl);
  await within(new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = () => reject(new Error("the Agent Chrome took no DevTools protocol connection"));
  }), answerMs, `the Agent Chrome took no DevTools protocol connection in ${answerMs / 1000} s`).catch((error) => {
    // One still connecting would open later, in a host that lives on.
    socket.close();
    throw error;
  });
  const waiting = new Map();
  let last = 0;
  socket.onmessage = ({ data }) => {
    const { id, result, error } = JSON.parse(data);
    const call = waiting.get(id);
    if (!call) return;
    if (error) call.reject(Object.assign(new Error(error.message), { code: error.code }));
    else call.resolve(result);
  };
  socket.onclose = () => {
    for (const call of waiting.values()) call.reject(new Error("the Agent Chrome closed the DevTools protocol connection"));
  };
  return {
    send(method, params = {}, sessionId) {
      const id = ++last;
      const answered = new Promise((resolve, reject) => waiting.set(id, { resolve, reject }));
      socket.send(JSON.stringify({ id, method, params, sessionId }));
      return within(answered, answerMs, `${method}: no answer in ${answerMs / 1000} s`).finally(() => waiting.delete(id));
    },
    close: () => socket.close(),
  };
}

// `expression`'s value in the target `targetId`, over a session attached for it alone.
async function evaluated(browser, targetId, expression) {
  const { sessionId } = await browser.send("Target.attachToTarget", { targetId, flatten: true });
  try {
    const { result, exceptionDetails } = await browser.send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (exceptionDetails) throw new Error(firstLine(exceptionDetails.exception?.description ?? exceptionDetails.text));
    return result.value;
  } finally {
    await browser.send("Target.detachFromTarget", { sessionId }).catch(() => {});
  }
}

// Each of `tabs` with an element selected in its DevTools, { tab, node }, in their order.
async function selectionsOf(browser, tabs) {
  const found = [];
  let failure = null;
  for (const tab of tabs) {
    try {
      const { targetId } = await browser.send("Target.getDevToolsTarget", { targetId: tab.id });
      if (!targetId) continue;
      const node = await evaluated(browser, targetId, selectedNode);
      if (node && node.name !== "body" && node.name !== "html") found.push({ tab, node });
    } catch (error) {
      if (error.code === unknownMethod) throw new Error(tooOld);
      failure ??= `DevTools' selection on ${tab.url} could not be read: ${firstLine(error)}`;
    }
  }
  if (!found.length) throw new Error(failure ?? nothing);
  return found;
}

// The first of `found` as ui-capture orders tabs: visible, then focused, then as listed.
async function foremost(browser, found) {
  if (found.length === 1) return found[0];
  const ranks = await Promise.all(found.map(async ({ tab }) => {
    const { visible, focus } = await evaluated(browser, tab.id, standing).catch(() => ({ visible: false, focus: false }));
    return (visible ? 2 : 0) + (focus ? 1 : 0);
  }));
  return found[ranks.indexOf(Math.max(...ranks))];
}

// The tab to take among the Agent Chrome's localhost pages, or `only`'s alone: { tab, node }.
async function inspectedTab(address, only) {
  const listed = await fetch(new URL("/json/list", address), { signal: AbortSignal.timeout(answerMs) }).then((answer) => answer.json());
  const tabs = listed.filter((each) => each.type === "page" && isLocalUrl(each.url) && (only === null || each.id === only));
  const browser = await browserSession(address);
  try {
    return await foremost(browser, await selectionsOf(browser, tabs));
  } finally {
    browser.close();
  }
}

// The node held as the pending selection of the page's kit, put in when the page has none.
async function hold(page, { backendNodeId, foreign }) {
  if (foreign) throw new Error(otherOrigin);
  if (await page.evaluate(() => typeof window.__protoPage === "undefined")) await page.evaluate(kitSource());
  const session = await page.context().newCDPSession(page);
  try {
    const { object } = await session.send("DOM.resolveNode", { backendNodeId });
    const { result, exceptionDetails } = await session.send("Runtime.callFunctionOn", { objectId: object.objectId, functionDeclaration: holdNode, returnByValue: true });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    if (!result.value) throw new Error(otherOrigin);
  } finally {
    await session.detach().catch(() => {});
  }
}

export async function takeInspected(driver, { window, ownTabOnly = false }, use) {
  const state = await driver.available();
  if (!state.available) throw new Error(state.reason);
  const { tab, node } = await inspectedTab(driver.address, ownTabOnly ? window.handle.targetId : null);
  const connection = window ? null : await driver.attach();
  try {
    const page = await (window ? window.handle : connection).tab(tab.id);
    if (!page) throw new Error(`the tab at ${tab.url} closed before its selection was taken`);
    const own = page === window?.handle.page();
    const history = own ? window.handle.history : replayedHistory(page);
    try {
      await within(hold(page, node), answerMs, `the page did not take it in ${answerMs / 1000} s`).catch((error) => {
        throw new Error(`the element selected in DevTools could not be taken: ${firstLine(error)}`);
      });
      return await use(own
        ? { page, driver, target: window.target, history }
        : { page, driver: { ...driver, capabilities: { ...driver.capabilities, overlayBeforePageScripts: false } }, target: resolveTarget("agent-chrome/window"), history });
    } finally {
      if (!own) history.close();
    }
  } finally {
    await connection?.close().catch(() => {});
  }
}
