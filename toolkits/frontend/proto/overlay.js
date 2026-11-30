// The prototyping window's overlay (M3): plain DOM in the page, framework-blind, no build step.
// The host adds it as an init script on the window's page (overlay-page.mjs's installOverlay),
// so it is in before the page's own scripts in every engine; it runs in the top frame alone, and
// draws itself only once the host has answered that this page is its window's. The init script puts
// it in one closure after page/mac.js and the window's secret, which gives it protoWindowKey and
// protoSigner; it picks and holds elements through the kit (page/kit.js, window.__protoPage),
// another init script, and keeps for itself the DOM functions its listeners need.
//
//   window.__protoOverlay.update(state)   draws the host's state; the host pushes each change
//                                         with page.evaluate
//   window.__protoOverlay.ready           a promise of the answer to hello: true once the
//                                         toolbar is drawn, false when the host said { show: false }
//
// The binding, window.__protoHost(message) -> answer, which the host adds beside this script:
// every message is { type, ...body }, and the host dispatches on `type`, answering { error } for
// one it does not know, so a later phase's message is a new type:
//   hello                        on DOMContentLoaded: { show: false } for a page that is not the
//                                window's (another tab of the context, or the window's page off
//                                localhost), else the state
//   set_target { target }        the state, a switch begun (an engine or a size alone keeps the
//                                other), or { error }
//   reload                       { reloading: true }; the page reloads
//   collapse { collapsed }       the state, the collapsed flag kept by the host across reloads
//                                and switches
//   selection { key, prompt }    the pending selection sent: { id, items } or { error }. `key` is
//                                page/mac.js's HMAC, under the window's secret, of the state's
//                                nonce, the type and the prompt, so the host takes one message a
//                                nonce, from this script alone. Sent only by a trusted click on
//                                "Send"
// The state: { show: true, engines: [{ name, available, reason }], sizes: [{ id, width, height,
// scale }], current: { engine, size, width, height, scale }, switching, status, collapsed, nonce,
// selecting, lastSelection }.
//
// The element: one custom element, <proto-overlay>, appended to document.documentElement, with
// an open shadow root holding its own styles (:host { all: initial !important }, fixed at the
// bottom right, the top z-index; no CSS variable and no rem, which the page's :root would reach),
// so the page's CSS cannot reach it and its CSS cannot reach the page.
// The toolbar, role="toolbar" named "Prototype targets", is built from a list of sections, each a
// function of the state that returns its elements:
//   target    the "Engine" select (an unavailable engine disabled, "<engine> (unavailable)", its
//             title the reason) and the "Size" select (the presets, the project's sizes, the
//             window's own size when no listed one, "window" on agent-chrome, and "Custom...",
//             which shows "Width", "Height" and "Scale" and "Apply")
//   reload    the "Reload" button
//   select    the "Click" toggle (aria-pressed) and "Clear", enabled while a selection is pending,
//             a row of their own
//   send      "Send", while a selection is pending
//   collapse  the "Hide toolbar" button; collapsed, the toolbar is one "proto" button that shows
//             it again
//   status    the status line, role="status": what is happening ("Opening <engine> at
//             <size>...", "Collecting selection...", "Blocked <url>: off localhost"), the pending
//             selection ("2 items selected (3 more not taken)") or an error's one line; a host line
//             shown before a selection stays out until the host says another; empty when idle
// While a switch runs every control but "Hide toolbar" is disabled; while a selection is collected,
// "Click", "Clear" and "Send".
// Click mode: a layer over the viewport in the shadow root takes the pointer (cursor crosshair),
// the app getting no pointer, mouse or touch event of it, a wheel still scrolling; the element under
// the pointer is outlined with the kit's label; a click holds it and ends the mode. A pending
// selection outlines each item with its number. Escape or "Clear" ends the mode and drops the
// pending selection, as do a switch and "Hide toolbar".
(() => {
  if (window.top !== window || window.__protoOverlay) return;

  // Taken now, before the page's scripts run, so a page that replaces them changes nothing here.
  const createElement = Document.prototype.createElement.bind(document);
  const listen = Function.prototype.call.bind(EventTarget.prototype.addEventListener);
  const pathOf = Function.prototype.call.bind(Event.prototype.composedPath);
  const sign = protoSigner(protoWindowKey);

  const css = `
    :host {
      all: initial !important;
      position: fixed !important;
      right: 8px !important;
      bottom: 8px !important;
      z-index: 2147483647 !important;
      display: block !important;
      color-scheme: dark !important;
    }
    /* Out of the host's screenshots. */
    :host([data-proto-capturing]) { display: none !important; }
    * { box-sizing: border-box; }
    .layer { position: fixed; inset: 0; cursor: crosshair; }
    .mark { position: fixed; pointer-events: none; border: 2px solid #4c8dff; border-radius: 2px; }
    .tag, .badge {
      position: fixed;
      pointer-events: none;
      background: #4c8dff;
      color: #0b1220;
      font: 600 11px/16px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
    }
    .tag { max-width: calc(100vw - 4px); padding: 0 4px; border-radius: 2px; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
    .badge { min-width: 16px; padding: 0 4px; border-radius: 8px; text-align: center; }
    .bar {
      position: relative;
      z-index: 1;
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: flex-end;
      row-gap: 4px;
      max-width: min(420px, calc(100vw - 16px));
      padding: 4px;
      border: 1px solid #3c404a;
      border-radius: 6px;
      background: #181a1f;
      color: #e6e7ea;
      font: 12px/16px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
      box-shadow: 0 2px 10px rgba(0, 0, 0, 0.45);
    }
    select, input, button {
      height: 24px;
      margin: 0;
      padding: 0 6px;
      border: 1px solid #4a4f5a;
      border-radius: 4px;
      background: #262930;
      color: #e6e7ea;
      font: 12px/16px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
    }
    /* Drawn alike in every engine (WebKit's own select sets its text low and clips it), the
       arrow two gradients rather than an image a page's CSP could refuse. Fixed widths: a
       select is as wide as its widest option, "agent-chrome (unavailable)". */
    select {
      appearance: none;
      padding: 0 18px 0 6px;
      text-overflow: ellipsis;
      white-space: nowrap;
      background-image: linear-gradient(45deg, transparent 50%, #b8bcc4 50%), linear-gradient(135deg, #b8bcc4 50%, transparent 50%);
      background-position: calc(100% - 11px) 50%, calc(100% - 7px) 50%;
      background-size: 4px 4px;
      background-repeat: no-repeat;
    }
    select.engine { width: 88px; }
    select.size { width: 100px; }
    input { width: 60px; }
    input.scale { width: 48px; }
    button { cursor: pointer; }
    button.icon { width: 24px; padding: 0; font-size: 14px; }
    button:hover:not(:disabled), select:hover:not(:disabled) { background: #31353d; }
    :disabled { opacity: 0.5; cursor: default; }
    button[aria-pressed="true"]:not(:disabled), button.primary:not(:disabled) { border-color: #4c8dff; background: #4c8dff; color: #0b1220; }
    button.primary:hover:not(:disabled) { background: #74a7ff; }
    button.primary { font-weight: 600; }
    :focus-visible { outline: 2px solid #78a9ff; outline-offset: 1px; }
    /* Margins, not a column gap: a flex container's max-content counts a gap beside each row's
       item, which would widen the bar by one for each row below the controls. */
    .bar > * + * { margin-left: 4px; }
    .group { display: flex; align-items: center; gap: 4px; }
    /* The custom size's fields, the selection's controls and "Send": rows of their own under the
       first, which stays where it was and fits the narrowest window. */
    .bar > .custom, .bar > .modes, .bar > .send, .bar > .status { margin-left: 0; }
    .custom, .modes, .send { order: 1; flex-basis: 100%; justify-content: flex-end; contain: inline-size; }
    /* No intrinsic width of its own, so a long line wraps under the controls, never widening the bar. */
    .status {
      flex-basis: 100%;
      contain: inline-size;
      overflow-wrap: anywhere;
      order: 2;
      color: #c9ccd2;
    }
    /* Kept in the tree when empty, so the live region is there before its first line. */
    .status:empty { height: 0; margin-top: -4px; }
    .collapsed {
      height: 24px;
      padding: 0 8px;
      border: 1px solid #3c404a;
      border-radius: 6px;
      background: #181a1f;
      box-shadow: 0 2px 10px rgba(0, 0, 0, 0.45);
    }
  `;

  const element = (tag, props = {}, children = []) => {
    const node = createElement(tag);
    for (const [key, value] of Object.entries(props)) {
      if (value === undefined || value === null || value === false) continue;
      if (key === "text") node.textContent = value;
      else if (key.startsWith("on")) listen(node, key.slice(2), value);
      else if (key in node && key !== "role") node[key] = value;
      else node.setAttribute(key, value === true ? "" : value);
    }
    node.append(...children);
    return node;
  };

  let state = null;
  let host = null;
  let shadow = null;
  // What the page alone keeps: the custom size being typed, { width, height, scale }; the element
  // under the pointer in a mode; an answer's error; the host's line a selection put out of date.
  const local = { custom: null, hover: null, error: null, dismissed: null };
  // The selection mode on ("click") or null, and the pending selection the kit holds, { count,
  // more }, or null.
  let mode = null;
  let pending = null;
  let layer = null;
  let marks = null;
  let markReady;
  const ready = new Promise((resolve) => (markReady = resolve));

  // The host's answer to a message, { error } with one line when the call itself fails.
  async function ask(message) {
    try {
      return await window.__protoHost(message);
    } catch (error) {
      return { error: String(error?.message ?? error).split("\n")[0] };
    }
  }

  async function send(message) {
    const answer = await ask(message);
    if (answer?.show === true) update(answer);
    else if (answer?.error && state) {
      local.error = answer.error;
      draw(state);
    }
    return answer;
  }

  // "Send": a trusted click alone sends, signed for this state's nonce.
  async function submit(event) {
    if (!event.isTrusted || !pending) return;
    const answer = await ask({ type: "selection", key: sign(state.nonce, "selection", null), prompt: null });
    if (answer?.id) pending = null;
    else if (!state.selecting) {
      local.error = answer?.error ?? "the selection was not sent";
      pending = null;
    }
    draw(state);
  }

  const drop = () => {
    mode = null;
    pending = null;
    local.hover = null;
  };

  const take = (found, x, y) => {
    pending = window.__protoPage.hold([found], "click", { kind: "point", x, y });
    mode = null;
    local.hover = null;
    local.error = null;
    local.dismissed = state.status;
    draw(state);
  };

  // Every pointer, mouse and touch event of the mode's layer ends here, before any of the page's
  // own listeners: the window's, in the capture phase, added before the page's scripts ran.
  const pointer = (event) => {
    if (!layer || !pathOf(event).includes(layer)) return;
    event.stopImmediatePropagation();
    if (event.type === "mousedown" || event.type === "click") event.preventDefault();
    // The mouse's own event: an engine emulating touch may give a moving mouse no pointer event.
    if (event.type === "mousemove") {
      local.hover = window.__protoPage.pick(event.clientX, event.clientY);
      mark();
    } else if (event.type === "click") {
      const found = window.__protoPage.pick(event.clientX, event.clientY);
      if (found) take(found, event.clientX, event.clientY);
    }
  };
  for (const type of ["pointerdown", "pointerup", "pointermove", "pointerover", "pointerout", "pointerenter", "pointerleave", "pointercancel",
    "mousedown", "mouseup", "mousemove", "mouseover", "mouseout", "click", "dblclick", "auxclick", "contextmenu",
    "touchstart", "touchmove", "touchend", "touchcancel"]) listen(window, type, pointer, true);

  listen(window, "keydown", (event) => {
    if (event.key !== "Escape" || (!mode && !pending) || state?.selecting) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    drop();
    draw(state);
  }, true);
  listen(window, "scroll", () => mark(), true);
  listen(window, "resize", () => mark());

  // The outlines: of the element under the pointer, with its label, and of each pending item, with
  // its number.
  function mark() {
    if (!marks?.isConnected) return;
    const outline = ({ left, top, width, height }) => {
      const node = element("div", { class: "mark" });
      Object.assign(node.style, { left: `${left}px`, top: `${top}px`, width: `${width}px`, height: `${height}px` });
      return node;
    };
    const drawn = [];
    for (let k = 1; k <= (pending?.count ?? 0); k++) {
      const item = window.__protoPage.element(k);
      if (!item?.isConnected) continue;
      const box = item.getBoundingClientRect();
      const badge = element("span", { class: "badge", text: String(k) });
      Object.assign(badge.style, { left: `${Math.max(0, box.left - 8)}px`, top: `${Math.max(0, box.top - 8)}px` });
      drawn.push(outline(box), badge);
    }
    const under = mode && local.hover?.isConnected ? local.hover : null;
    const tag = under ? element("span", { class: "tag", text: window.__protoPage.label(under) }) : null;
    if (under) drawn.push(outline(under.getBoundingClientRect()), tag);
    marks.replaceChildren(...drawn);
    if (!tag) return;
    // Above the element, or inside its top edge when there is no room, and within the viewport.
    const box = under.getBoundingClientRect();
    const left = Math.max(0, Math.min(box.left, document.documentElement.clientWidth - tag.offsetWidth));
    const top = Math.max(0, box.top >= tag.offsetHeight ? box.top - tag.offsetHeight : box.top);
    Object.assign(tag.style, { left: `${left}px`, top: `${top}px` });
  }

  const statusText = (view) => {
    if (view.selecting) return "Collecting selection...";
    if (local.error) return local.error;
    if (pending) return `${pending.count === 1 ? "1 item" : `${pending.count} items`} selected${pending.more ? ` (${pending.more} more not taken)` : ""}`;
    return view.status === local.dismissed ? "" : (view.status ?? "");
  };

  const sizeText = (size) => (size.scale === 1 ? `${size.width}x${size.height}` : `${size.width}x${size.height}@${size.scale}`);

  // Each section: a function of the state, returning its elements.
  const sections = {
    target(view) {
      const busy = view.switching;
      const engine = element("select", {
        "aria-label": "Engine",
        class: "engine",
        title: "Engine",
        disabled: busy,
        onchange: (event) => {
          local.custom = null;
          send({ type: "set_target", target: event.target.value });
        },
      }, view.engines.map((each) => element("option", {
        value: each.name,
        text: each.available ? each.name : `${each.name} (unavailable)`,
        title: each.available ? undefined : each.reason,
        disabled: !each.available,
        selected: each.name === view.current.engine,
      })));
      const listed = [...view.sizes];
      if (view.current.engine === "agent-chrome") listed.push({ id: "window", width: null });
      if (!listed.some((size) => size.id === view.current.size)) listed.push({ id: view.current.size, width: view.current.width, height: view.current.height, scale: view.current.scale });
      const options = listed.map((size) => element("option", {
        value: size.id,
        text: size.id,
        title: size.width === null ? "the window's own size" : sizeText(size),
        selected: local.custom === null && size.id === view.current.size,
      }));
      options.push(element("option", { value: "custom", text: "Custom...", selected: local.custom !== null }));
      const size = element("select", {
        "aria-label": "Size",
        class: "size",
        title: view.current.width === null ? `Size: ${view.current.size}, the window's own` : `Size: ${view.current.size}, ${sizeText(view.current)}`,
        disabled: busy,
        onchange: (event) => {
          if (event.target.value === "custom") {
            const { width, height, scale } = view.current;
            local.custom = { width: width ?? 1280, height: height ?? 800, scale: scale ?? 1 };
            draw(state);
            shadow.querySelector("input")?.focus();
            return;
          }
          local.custom = null;
          send({ type: "set_target", target: `${view.current.engine}/${event.target.value}` });
        },
      }, options);
      const parts = [element("div", { class: "group" }, [engine, size])];
      if (local.custom !== null) {
        const field = (name, key, limits) => element("input", {
          type: "number",
          "aria-label": name,
          title: name,
          class: key,
          disabled: busy,
          value: String(local.custom[key]),
          ...limits,
          oninput: (event) => (local.custom[key] = event.target.value),
        });
        const apply = async () => {
          const { width, height, scale } = local.custom;
          const answer = await send({ type: "set_target", target: `${view.current.engine}/${width}x${height}@${scale}` });
          if (!answer?.error) {
            local.custom = null;
            draw(state);
          }
        };
        parts.push(element("div", { class: "group custom" }, [
          field("Width", "width", { min: "120", max: "7680", step: "1" }),
          field("Height", "height", { min: "120", max: "7680", step: "1" }),
          field("Scale", "scale", { min: "0.5", max: "4", step: "0.25" }),
          element("button", { type: "button", text: "Apply", disabled: busy, onclick: apply }),
        ]));
      }
      return parts;
    },
    reload: (view) => [element("button", {
      type: "button",
      class: "icon",
      "aria-label": "Reload",
      title: "Reload the page",
      text: "↻",
      disabled: view.switching,
      onclick: () => send({ type: "reload" }),
    })],
    select: (view) => [element("div", { class: "group modes" }, [
      element("button", {
        type: "button",
        text: "Click",
        title: "Select an element by clicking it",
        "aria-pressed": mode === "click" ? "true" : "false",
        disabled: view.switching || view.selecting,
        onclick: () => {
          mode = mode === "click" ? null : "click";
          local.hover = null;
          draw(state);
        },
      }),
      element("button", {
        type: "button",
        text: "Clear",
        title: "Drop the selection (Escape)",
        disabled: !pending || view.switching || view.selecting,
        onclick: () => {
          drop();
          draw(state);
        },
      }),
    ])],
    send: (view) => {
      if (!pending) return [];
      const button = element("button", { type: "button", class: "primary", text: "Send", disabled: view.switching || view.selecting });
      // Put on the button itself, never among element()'s props.
      listen(button, "click", submit);
      return [element("div", { class: "group send" }, [button])];
    },
    collapse: () => [element("button", {
      type: "button",
      class: "icon",
      "aria-label": "Hide toolbar",
      title: "Hide the toolbar",
      text: "−",
      onclick: () => send({ type: "collapse", collapsed: true }),
    })],
    status: (view) => [element("div", { role: "status", class: "status", text: statusText(view) })],
  };
  const order = ["target", "reload", "select", "send", "collapse", "status"];

  function draw(view) {
    if (!shadow) {
      host = createElement("proto-overlay");
      shadow = host.attachShadow({ mode: "open" });
    }
    if (!host.isConnected) document.documentElement.append(host);
    const style = element("style", { text: css });
    layer = null;
    marks = null;
    if (view.collapsed) {
      shadow.replaceChildren(style, element("button", {
        type: "button",
        class: "collapsed",
        title: "Show the prototype targets toolbar",
        text: "proto",
        onclick: () => send({ type: "collapse", collapsed: false }),
      }));
      return;
    }
    const bar = element("div", { role: "toolbar", "aria-label": "Prototype targets", class: "bar" }, order.flatMap((name) => sections[name](view)));
    if (mode) layer = element("div", { class: "layer" });
    marks = element("div", { class: "marks" });
    shadow.replaceChildren(style, ...(layer ? [layer] : []), marks, bar);
    mark();
  }

  function update(next) {
    local.error = null;
    if (next?.status !== state?.status) local.dismissed = null;
    // A collection that ended took the pending selection with it.
    if (state?.selecting && !next?.selecting) pending = null;
    if (next?.switching || next?.collapsed) drop();
    state = next;
    if (!next || next.show !== true) return;
    if (document.documentElement) draw(next);
    else listen(document, "DOMContentLoaded", () => draw(state), { once: true });
  }

  async function hello() {
    let answer;
    try {
      answer = await window.__protoHost({ type: "hello" });
    } catch {
      answer = { show: false };
    }
    if (answer?.show === true) update(answer);
    markReady(answer?.show === true);
  }

  if (!customElements.get("proto-overlay")) customElements.define("proto-overlay", class extends HTMLElement {});
  Object.defineProperty(window, "__protoOverlay", {
    value: Object.freeze({ update, ready }),
    configurable: false,
    enumerable: false,
    writable: false,
  });
  if (document.readyState === "loading") listen(document, "DOMContentLoaded", hello, { once: true });
  else hello();
})();
