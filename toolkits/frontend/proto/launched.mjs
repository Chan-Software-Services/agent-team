// The engine driver for the launched engines, chromium, firefox and webkit: one code path over
// Playwright's three browser types, each its pinned build in Playwright's browsers path (its
// default cache, or PLAYWRIGHT_BROWSERS_PATH, which the host sets from PROTO_BROWSERS_PATH).
//
//   const driver = launchedDriver("firefox", { headless });
//   driver.name, driver.capabilities    the engine, and what it can do: sizeBy "context",
//                              overlayBeforePageScripts true, matchedRules "cdp" (chromium) or
//                              "stylesheet-walk" (firefox, webkit), navigationGuard true
//   driver.version()           the pinned build's version (playwright-core's browsers.json)
//   await driver.available()   { available: true }, or { available: false, reason } when the
//                              pinned build's executable is missing, or, for WebKit on Linux, when
//                              webkit-libs.mjs's check names a soname it lacks (run at every
//                              reading), each naming `proto install`
//   await driver.launch({ headless, handleSignals })   a browser of the engine, launched headed or
//                              headless (the driver's own setting by default), as open launches one;
//                              handleSignals false leaves SIGINT, SIGTERM and SIGHUP to the caller;
//                              the capture (capture.mjs) launches its own headless
//   const window = await driver.open(url, target, storageState, hooks)
//                              a browser launched headed (headless with `headless`) with one
//                              window in it, as window.reopen makes one; on any failure the
//                              browser is closed and the error thrown
//   hooks                      { onGone(), onBlocked(url), onNavigated(url), onMessage(message,
//                              { own }) }, each optional: the window's page or browser was closed
//                              by someone else (Daniel, or the test seam), never by
//                              window.close(); a main-frame navigation off localhost was blocked;
//                              the main frame navigated; a page of the window's context sent the
//                              overlay's binding a message, `own` when it is the window's page,
//                              whose answer onMessage returns (overlay-page.mjs)
//   window.key                 the secret the window's overlay signs with (overlay-page.mjs)
//   window.page(), window.history   the window's Playwright page, and its console and network
//                              since it last loaded (history.mjs), watched from before its first
//                              load: what a selection is collected from (collector.mjs)
//   window.url()               the page's URL now
//   window.metrics()           what the page reports: innerWidth, innerHeight, layoutWidth,
//                              layoutHeight, devicePixelRatio, maxTouchPoints, userAgent, cookie
//                              and url
//   window.resize(target)      the viewport set to the target's width and height, in place: the
//                              page is not loaded again; the host never resizes a mobile target in
//                              WebKit, whose headed layout viewport stays at the size before until
//                              a page loads anew (host.mjs's place)
//   await window.reload()      the page reloaded, resolving once it has loaded
//   window.push(state)         the overlay's state pushed to the page (overlay-page.mjs)
//   await window.toolbar(body), await window.pointer(body), await window.popup(url),
//   await window.send(message)   the test seam's: an act on the page's toolbar (overlay-page.mjs's
//                              toolbarAction), one of the window's mouse (pointerAction), a second
//                              page of the window's context opened at `url` and read
//                              (popupReport), and `message` sent to the binding from the page's own
//                              script, answering the host's answer
//   await window.reopen(url, target, storageState, hooks)
//                              a new window in the same browser: a fresh context at the target
//                              (its viewport, scale, mobile and touch, and a device's user agent)
//                              with the storage state, the localhost guard's route on it, and
//                              its page loaded at `url`; on any failure that context is closed
//                              and the error thrown, this window left as it was
//   await window.storageState()   the context's cookies and localStorage, localhost's alone
//                              (guards.mjs's localStorageState), what a switch carries
//   await window.follow(url)   a link to `url` added to the page and followed (overlay-page.mjs's
//                              pressTestLink), resolving once the page has loaded there or the
//                              guard blocked it (10 s at most), the link then removed
//                              (removeTestLink) from a page that stayed; the test seam's navigate
//   await window.closeBrowser()   the browser closed as Daniel quits it, so hooks.onGone runs
//   window.gone                a promise resolved once the window is closed, by anyone
//   window.close()             closes the window's context, and its browser when no other
//                              context is left in it, its process exited when it resolves
//
//   contextOptions(target, storageState)   the options of a context at the target: its
//                              viewport, scale, mobile and touch flags, a device's user agent, and
//                              the storage state when one is given
//   await guardedContext(browser, options, onBlocked)  a new context of the browser with those
//                              options, the localhost guard below on it and a way out of its own,
//                              calling onBlocked(url) for each main-frame navigation it blocks
//   await closeGuarded(context)  shuts a guarded context's way out, then closes it once the browser
//                              has taken the guard's 204 to each navigation it blocked (each waited
//                              for 5 s at most), and, when it blocked one, its pages have been left
//                              for about:blank, or after 5 s of waiting in all
//   shutAllGuarded()           shuts the way out of every guarded context, open or opened later,
//                              for good: for a process about to close its browsers whole
//
// The localhost guard: a route on each context takes every request off localhost (guards.mjs's
// isLocalUrl) and answers a main-frame navigation 204, which leaves the page where it was in
// every engine (an abort shows Chromium's error page in its place), and lets any other request,
// a frame's, a font's or a script's, go on unrouted. A redirect is never routed (Playwright
// routes only a navigation's first request), so a localhost page redirecting off localhost is
// not caught.
// The route does not hold while a page is torn down: WebKit sends on a navigation whose 204 it has
// not yet applied, and Chromium starts one unrouted when a page's timer sends it off localhost at
// that moment, and either reached the server. So each guarded context has a way out of its own
// (way-out.mjs), a proxy on 127.0.0.1 that its requests to every host but localhost and 127.0.0.1
// go through, and closeGuarded shuts it before it closes the context, so what the engine sends
// from then on is refused. The way out stops listening once its context has closed, by anyone.
// A browser closed whole closes its contexts with no closeGuarded, so a process that does that,
// as the host's stop does, calls shutAllGuarded first.
// closeGuarded still waits as it did before there was a way out: for each 204 to be fulfilled and
// for the response it makes in the page, a navigation blocked meanwhile included, 5 s in all at
// most, and of a context that blocked one it then leaves the pages for about:blank and waits again.
// What the guard does not hold: a browser its user quits (closeBrowser), whose contexts close with
// their ways out open.
// Chromium runs Playwright's "chromium" channel, the full browser headed or headless, so one
// executable serves both and its availability is that file's.
import { existsSync } from "node:fs";
import { dirname } from "node:path";
import { isLocalUrl, localStorageState } from "./guards.mjs";
import { openWayOut } from "./way-out.mjs";
import { watchHistory } from "./history.mjs";
import { installOverlay, pageMetrics, pointerAction, popupReport, pressTestLink, pushState, removeTestLink, testLink, toolbarAction } from "./overlay-page.mjs";
import { pinnedBrowsers, playwright } from "./playwright.mjs";
import { checkWebkitLibs, lacksLine } from "./webkit-libs.mjs";

const loadTimeoutMs = 30_000;
const followTimeoutMs = 10_000;
const answerTimeoutMs = 5_000;

export function launchedDriver(name, { headless = false } = {}) {
  const type = () => playwright()[name];
  const version = () => pinnedBrowsers().find((browser) => browser.name === name).browserVersion;
  // Playwright's own SIGINT, SIGTERM and SIGHUP handlers, added at launch, close the browser and end
  // the process their own way: handleSignals false leaves the three to the caller.
  const launch = ({ headless: launchHeadless = headless, handleSignals = true } = {}) => type().launch({
    headless: launchHeadless,
    timeout: loadTimeoutMs,
    handleSIGINT: handleSignals,
    handleSIGTERM: handleSignals,
    handleSIGHUP: handleSignals,
    ...(name === "chromium" ? { channel: "chromium" } : {}),
  });
  return {
    name,
    capabilities: {
      sizeBy: "context",
      overlayBeforePageScripts: true,
      matchedRules: name === "chromium" ? "cdp" : "stylesheet-walk",
      navigationGuard: true,
    },
    version,
    async available() {
      const path = type().executablePath();
      if (!existsSync(path)) return { available: false, reason: `${name} ${version()} is not installed (no ${path}); run \`proto install\`` };
      if (name !== "webkit") return { available: true };
      // Every time: Playwright checks the libraries once per revision, so one lost later would show
      // only as a loader error at launch.
      try {
        const missing = checkWebkitLibs(dirname(path));
        return missing.length ? { available: false, reason: lacksLine(version(), missing) } : { available: true };
      } catch (error) {
        return { available: false, reason: error.message };
      }
    },
    launch,
    async open(url, target, storageState, hooks) {
      const browser = await launch();
      try {
        return await openWindow(browser, url, target, storageState, hooks);
      } catch (error) {
        await browser.close().catch(() => {});
        throw error;
      }
    },
  };
}

export const contextOptions = (target, storageState) => ({
  viewport: { width: target.width, height: target.height },
  deviceScaleFactor: target.scale,
  isMobile: target.mobile,
  hasTouch: target.touch,
  ...(target.userAgent ? { userAgent: target.userAgent } : {}),
  ...(storageState ? { storageState } : {}),
});

const unanswered = new WeakMap();
const blockedOnce = new WeakSet();

// Each guarded context's way out, the ways out of the contexts not yet closed, and whether
// shutAllGuarded has shut them all for good.
const waysOut = new WeakMap();
const openWays = new Set();
let allShut = false;

// What goes around the way out. Naming a loopback host here stops Playwright adding Chromium's
// <-loopback>, without which Chromium sends every loopback address, [::1] too, around a proxy.
const bypassFor = (browser) => `${browser.browserType().name() === "chromium" ? "<-loopback>," : ""}localhost,127.0.0.1`;

export async function guardedContext(browser, options, onBlocked) {
  const way = await openWayOut();
  openWays.add(way);
  if (allShut) way.shut();
  let context;
  try {
    context = await browser.newContext({ ...options, proxy: { server: way.proxy, bypass: bypassFor(browser) } });
    waysOut.set(context, way);
    context.once("close", () => {
      openWays.delete(way);
      way.end();
    });
    const answers = new Set();
    unanswered.set(context, answers);
    await context.route((address) => !isLocalUrl(address.href), async (route) => {
      const request = route.request();
      let mainFrame = false;
      try {
        mainFrame = request.isNavigationRequest() && request.frame().parentFrame() === null;
      } catch {
        // A service worker's request has no frame.
      }
      if (!mainFrame) return route.continue();
      blockedOnce.add(context);
      onBlocked(request.url());
      const answered = answer(route, request);
      const settled = withinAnswerTimeout(answered).then(() => answers.delete(settled));
      answers.add(settled);
      return answered;
    });
    return context;
  } catch (error) {
    await context?.close().catch(() => {});
    openWays.delete(way);
    await way.end();
    throw error;
  }
}

export function shutAllGuarded() {
  allShut = true;
  for (const way of openWays) way.shut();
}

// The 204 and then the response it makes in the page: that one only comes once the browser has
// applied the 204, which route.fulfill's own end does not say.
async function answer(route, request) {
  await route.fulfill({ status: 204 });
  await request.response().catch(() => null);
}

// Ends when the answer ends, fails or has taken answerTimeoutMs, whichever is first.
async function withinAnswerTimeout(answered) {
  let timer;
  const late = new Promise((resolve) => (timer = setTimeout(resolve, answerTimeoutMs)));
  try {
    await Promise.race([answered.catch(() => {}), late]);
  } finally {
    clearTimeout(timer);
  }
}

export async function closeGuarded(context) {
  waysOut.get(context)?.shut();
  const answers = unanswered.get(context) ?? new Set();
  let expired = false;
  let timer;
  const late = new Promise((resolve) => (timer = setTimeout(() => ((expired = true), resolve()), answerTimeoutMs)));
  // An answer can be followed by another navigation, so until none is left or the 5 s are up.
  const settle = async () => {
    while (answers.size && !expired) await Promise.race([Promise.all([...answers]), late]);
  };
  try {
    await settle();
    if (blockedOnce.has(context) && !expired) {
      // The page that was blocked once may send itself off localhost again, from a timer, as the
      // context goes: a navigation begun in the page as it is torn down is not routed and reaches
      // the server. A page left for about:blank has no script left to send one, and one it sent
      // before is still routed, so answered and waited for here.
      await Promise.race([Promise.all(context.pages().map((page) => page.goto("about:blank", { waitUntil: "commit" }).catch(() => {}))), late]);
      await settle();
    }
  } finally {
    clearTimeout(timer);
  }
  await context.close();
}

async function openWindow(browser, url, target, storageState, hooks = {}) {
  const blockedWaiters = new Set();
  const context = await guardedContext(browser, contextOptions(target, storageState), (address) => {
    hooks.onBlocked?.(address);
    for (const resolve of blockedWaiters) resolve(address);
  });
  try {
    const page = await context.newPage();
    const key = await installOverlay(page, hooks.onMessage);
    const history = watchHistory(page);
    await page.goto(url, { waitUntil: "load", timeout: loadTimeoutMs });
    return makeWindow(browser, context, page, { key, history }, hooks, blockedWaiters);
  } catch (error) {
    await closeGuarded(context).catch(() => {});
    throw error;
  }
}

function makeWindow(browser, context, page, { key, history }, hooks, blockedWaiters) {
  let closed = null;
  let markGone;
  const gone = new Promise((resolve) => (markGone = resolve));
  const close = () => {
    closed ??= (async () => {
      browser.off("disconnected", lost);
      await closeGuarded(context).catch(() => {});
      if (browser.isConnected() && browser.contexts().length === 0) await browser.close().catch(() => {});
      markGone();
    })();
    return closed;
  };
  // Closed by someone else: the host is told, and what is left of the window is closed.
  const lost = () => {
    if (closed) return;
    hooks.onGone?.();
    close();
  };
  page.on("close", lost);
  browser.on("disconnected", lost);
  page.on("framenavigated", (frame) => {
    if (frame === page.mainFrame()) hooks.onNavigated?.(frame.url());
  });
  return {
    key,
    history,
    page: () => page,
    url: () => page.url(),
    metrics: () => pageMetrics(page),
    resize: (target) => page.setViewportSize({ width: target.width, height: target.height }),
    reload: () => page.reload({ waitUntil: "load", timeout: loadTimeoutMs }),
    push: (state) => pushState(page, state),
    toolbar: (body) => toolbarAction(page, body),
    pointer: (body) => pointerAction(page, body),
    popup: (url) => popupReport(context, url),
    send: (message) => page.evaluate((sent) => window.__protoHost(sent), message),
    reopen: (url, target, storageState, newHooks) => openWindow(browser, url, target, storageState, newHooks),
    storageState: async () => localStorageState(await context.storageState()),
    async follow(url) {
      const href = new URL(url).href;
      let onBlocked;
      let wasBlocked = false;
      const blocked = new Promise((resolve) => {
        onBlocked = (address) => {
          wasBlocked = true;
          resolve(address);
        };
        blockedWaiters.add(onBlocked);
      });
      const link = await testLink(page, href);
      try {
        const loaded = page.waitForURL((address) => address.href === href, { waitUntil: "load", timeout: followTimeoutMs });
        // Still waiting when the guard blocks it, so its later timeout is nobody's error.
        loaded.catch(() => {});
        try {
          await pressTestLink(link);
        } catch (error) {
          // The press waits for the navigation it starts, which a block ends as aborted.
          if (!wasBlocked) throw error;
        }
        // A blocked navigation fails the wait for its URL too.
        await Promise.race([blocked, loaded.catch((error) => {
          if (!wasBlocked) throw error;
        })]);
      } finally {
        blockedWaiters.delete(onBlocked);
        await removeTestLink(link);
      }
    },
    async closeBrowser() {
      await browser.close();
      await gone;
    },
    gone,
    close,
  };
}
