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
//                                nonce, from this script alone. `prompt` is the words of "Prompt",
//                                trimmed and cut at 4,000 characters, or null when empty. Sent only
//                                by a trusted click on "Send", or a trusted Ctrl+Enter or
//                                Meta+Enter in "Prompt"
//   inspected { key, prompt }    what DevTools' Elements panel has selected on this tab sent,
//                                signed and answered as `selection` is, `prompt` the words of
//                                "Prompt" while it is shown, else null. Sent only by a trusted
//                                click on "Inspected"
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
//   select    the "Click" and "Box" toggles (aria-pressed), one on at a time, "Clear", enabled
//             while a selection is pending, and on agent-chrome "Inspected", a row of their own
//   send      the "Prompt" box and "Send", while a selection is pending
//   collapse  the "Hide toolbar" button; collapsed, the toolbar is one "proto" button that shows
//             it again
//   status    the status line, role="status": what is happening ("Opening <engine> at
//             <size>...", "Collecting selection...", "Blocked <url>: off localhost"), the pending
//             selection ("2 items selected (3 more not taken)") or an error's one line; a host line
//             shown before a selection stays out until the host says another; empty when idle
// While a switch runs every control but "Hide toolbar" is disabled; while a selection is collected,
// "Click", "Box", "Clear", "Inspected", "Prompt" and "Send".
// A mode: a layer over the viewport in the shadow root takes the pointer (cursor crosshair), the
// app getting no pointer, mouse or touch event of it, a wheel still scrolling. In Click mode the
// element under the pointer is outlined with the kit's label, and a click holds it. In Box mode a
// drag draws a rectangle, and its release holds the items the kit lifts from what the rectangle
// covers; a drag under 4 pixels both ways selects nothing. A selection ends the mode, and while it
// is pending each of its items is outlined with its number. Escape or "Clear" ends the mode and
// drops the pending selection and the words in "Prompt", as do a switch and "Hide toolbar". A
// "Send" that fails drops the selection and keeps the words for the next one, as does a collection
// that held another in its place (the Inspect source on this tab, a session's or "Inspected"'s);
// any other collection leaves it pending. A new press of the main button ends one whose release
// never came. The keys typed in "Prompt", and the Escape that drops a selection or a mode, reach
// none of the page's key listeners, their releases neither.
(() => {
  if (window.top !== window || window.__protoOverlay) return;

  // Taken now, before the page's scripts run, so a page that replaces them changes nothing here.
  const createElement = Document.prototype.createElement.bind(document);
  const listen = Function.prototype.call.bind(EventTarget.prototype.addEventListener);
  const pathOf = Function.prototype.call.bind(Event.prototype.composedPath);
  const wordsOf = Function.prototype.call.bind(Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, "value").get);
  const trim = Function.prototype.call.bind(String.prototype.trim);
  const slice = Function.prototype.call.bind(String.prototype.slice);
  const charCodeAt = Function.prototype.call.bind(String.prototype.charCodeAt);
  const later = window.setTimeout.bind(window);
  const sign = protoSigner(protoWindowKey);
  const promptLimit = 4000;
  // The least a drag moves, in either direction, to be a box.
  const dragMinimum = 4;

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
    .box { position: fixed; pointer-events: none; border: 1px solid #4c8dff; background: rgba(76, 141, 255, 0.12); }
    .mark { position: fixed; pointer-events: none; border: 2px solid #4c8dff; border-radius: 2px; }
    .tag, .badge {
      position: fixed;
      pointer-events: none;
      background: #4c8dff;
      color: #0b1220;
      font: 600 11px/16px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
    }
    /* A label wider than the viewport wraps, so its file's name and line, at its end, show; four
       lines at most, whatever a page names. Its width is its own, not what is left of the viewport
       where it is first laid out, beside the toolbar. */
    .tag { width: max-content; max-width: calc(100vw - 4px); max-height: 64px; padding: 0 4px; border-radius: 2px; overflow: hidden; overflow-wrap: anywhere; }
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
    select, input, button, textarea {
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
    /* Two rows, beside "Send" at its foot. No padding above or below them, which a scrolled
       textarea would fill with half a line. */
    textarea { flex: 1; min-width: 0; height: 42px; padding: 0 6px; line-height: 20px; resize: none; }
    .bar > .send { align-items: flex-end; }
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
  // The selection mode on ("click" or "box") or null, and the pending selection the kit holds,
  // { count, more, hold }, `hold` the kit's count of holds once it held it, or null.
  let mode = null;
  let pending = null;
  // The box being dragged, { x, y, toX, toY } in the viewport, or null; and whether the mouse's
  // button, pressed on a mode's layer, is down still.
  let drag = null;
  let pressed = false;
  // The "Prompt" box, made anew once its words are sent or dropped, and kept between drawings; and
  // the nonce of the send under way, which no second click or key sends again.
  let promptBox = null;
  let sending = null;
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

  // The words in "Prompt" as they are sent, while it is shown, with a selection pending: trimmed,
  // cut at the limit between characters, null when there are none.
  const prompted = () => {
    if (!pending || !promptBox) return null;
    let words = trim(wordsOf(promptBox));
    if (words.length > promptLimit) {
      const last = charCodeAt(words, promptLimit - 1);
      words = slice(words, 0, last >= 0xd800 && last < 0xdc00 ? promptLimit - 1 : promptLimit);
    }
    return words === "" ? null : words;
  };

  // Whether the kit holds the pending selection still: the Inspect source holds DevTools' in its
  // place.
  const stillHeld = () => window.__protoPage.holds() === pending?.hold;

  // No selection is made or sent while a switch runs or a selection is collected.
  const locked = (view) => view.switching || view.selecting;

  // "Send" (`type` "selection", the pending one) and "Inspected" (`type` "inspected", DevTools'):
  // a trusted click or Ctrl+Enter alone sends, signed for this state's nonce.
  async function submit(event, type) {
    const { nonce } = state;
    if (!event.isTrusted || (type === "selection" && !pending) || locked(state) || sending === nonce) return;
    sending = nonce;
    // Read now: the answer may find the selection already dropped.
    const shown = pending !== null;
    const prompt = prompted();
    const answer = await ask({ type, key: sign(nonce, type, prompt), prompt });
    if (sending === nonce) sending = null;
    if (answer?.id) {
      pending = null;
      // A box that was shown went with its selection; words in no box wait for the next one.
      if (shown) promptBox = null;
    } else if (!state.selecting) {
      local.error = answer?.error ?? "the selection was not sent";
      // A failed "Send" drops its selection; "Inspected" only one DevTools' element replaced.
      if (type === "selection" || !stillHeld()) pending = null;
    }
    draw(state);
  }

  const drop = () => {
    mode = null;
    pending = null;
    drag = null;
    promptBox = null;
    local.hover = null;
  };

  // The kit holds `items` as the pending selection, and the mode ends.
  const take = (items, source, shape) => {
    const held = window.__protoPage.hold(items, source, shape);
    pending = held.count ? { ...held, hold: window.__protoPage.holds() } : null;
    mode = null;
    local.hover = null;
    local.error = null;
    local.dismissed = state.status;
    draw(state);
  };

  const rectOf = ({ x, y, toX, toY }) => ({ x: Math.min(x, toX), y: Math.min(y, toY), width: Math.abs(toX - x), height: Math.abs(toY - y) });

  // The drag released: its box's items are the selection.
  const release = () => {
    const rect = rectOf(drag);
    drag = null;
    if (rect.width < dragMinimum && rect.height < dragMinimum) return mark();
    take(window.__protoPage.lift(window.__protoPage.cover(rect), rect), "box", { kind: "box", ...rect });
  };

  // Every pointer, mouse and touch event of the mode's layer ends here, before any of the page's
  // own listeners: the window's, in the capture phase, added before the page's scripts ran. So does
  // every one while a button pressed on the layer is down, wherever the pointer goes.
  const pointer = (event) => {
    // A new press of the main button ends one whose release never came (a context menu took it).
    if (event.type === "mousedown" && event.button === 0) {
      pressed = false;
      if (drag) {
        drag = null;
        mark();
      }
    }
    const onLayer = layer !== null && pathOf(event).includes(layer);
    if (!onLayer && !pressed) return;
    event.stopImmediatePropagation();
    if (event.type === "mousedown" || event.type === "click") event.preventDefault();
    const { clientX: x, clientY: y } = event;
    // The mouse's own events: an engine emulating touch may give a moving mouse no pointer event.
    if (event.type === "mousedown" && event.button === 0) {
      pressed = true;
      if (mode === "box") drag = { x, y, toX: x, toY: y };
    } else if (event.type === "mousemove") {
      if (drag) Object.assign(drag, { toX: x, toY: y });
      else if (mode === "click") local.hover = window.__protoPage.pick(x, y);
      mark();
    } else if (event.type === "mouseup" && event.button === 0) {
      // Once the release's own click has passed.
      later(() => (pressed = false));
      if (drag) {
        Object.assign(drag, { toX: x, toY: y });
        release();
      }
    } else if (event.type === "click" && onLayer && mode === "click") {
      const found = window.__protoPage.pick(x, y);
      if (found) take([found], "click", { kind: "point", x, y });
    }
  };
  for (const type of ["pointerdown", "pointerup", "pointermove", "pointerover", "pointerout", "pointerenter", "pointerleave", "pointercancel",
    "mousedown", "mouseup", "mousemove", "mouseover", "mouseout", "click", "dblclick", "auxclick", "contextmenu",
    "touchstart", "touchmove", "touchend", "touchcancel"]) listen(window, type, pointer, true);

  const inPrompt = (event) => promptBox !== null && pathOf(event)[0] === promptBox;

  // By code, whether each key's last press was the toolbar's: its release is then the toolbar's
  // too, wherever the focus has gone since.
  const taken = { __proto__: null };
  listen(window, "keydown", (event) => {
    // An Escape that ends an input method's composition is the composition's.
    const dropping = event.key === "Escape" && !event.isComposing && (mode || pending) && !state?.selecting;
    taken[event.code] = dropping || inPrompt(event);
    if (!taken[event.code]) return;
    event.stopImmediatePropagation();
    if (dropping) {
      event.preventDefault();
      drop();
      draw(state);
    } else if (event.key === "Enter" && (event.ctrlKey || event.metaKey)) {
      event.preventDefault();
      submit(event, "selection");
    }
  }, true);
  for (const type of ["keypress", "keyup"]) listen(window, type, (event) => {
    if (taken[event.code] || inPrompt(event)) event.stopImmediatePropagation();
  }, true);
  listen(window, "scroll", () => mark(), true);
  listen(window, "resize", () => mark());

  // The outlines: of the element under the pointer, with its label, and of each pending item, with
  // its number; and the box being dragged.
  function mark() {
    if (!marks?.isConnected) return;
    const placed = (name, left, top, width, height) => {
      const node = element("div", { class: name });
      Object.assign(node.style, { left: `${left}px`, top: `${top}px`, width: `${width}px`, height: `${height}px` });
      return node;
    };
    const outline = ({ left, top, width, height }) => placed("mark", left, top, width, height);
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
    if (drag) {
      const { x, y, width, height } = rectOf(drag);
      drawn.push(placed("box", x, y, width, height));
    }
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

  // A button that sends a selection, of `type`.
  const sender = (type, props, view) => {
    const button = element("button", { type: "button", ...props, disabled: locked(view) });
    // Put on the button itself, never among element()'s props.
    listen(button, "click", (event) => submit(event, type));
    return button;
  };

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
      ...[["click", "Click", "Select an element by clicking it"], ["box", "Box", "Select what a box covers"]].map(([name, text, title]) => element("button", {
        type: "button",
        text,
        title,
        "aria-pressed": mode === name ? "true" : "false",
        disabled: locked(view),
        onclick: () => {
          mode = mode === name ? null : name;
          drag = null;
          local.hover = null;
          draw(state);
        },
      })),
      element("button", {
        type: "button",
        text: "Clear",
        title: "Drop the selection (Escape)",
        disabled: !pending || locked(view),
        onclick: () => {
          drop();
          draw(state);
        },
      }),
      ...(view.current.engine === "agent-chrome" ? [sender("inspected", { text: "Inspected", title: "Send what DevTools' Elements panel has selected on this tab" }, view)] : []),
    ])],
    send: (view) => {
      if (!pending) return [];
      promptBox ??= element("textarea", { "aria-label": "Prompt", placeholder: "What should change?", rows: 2 });
      promptBox.disabled = locked(view);
      const button = sender("selection", { class: "primary", text: "Send", title: "Send the selection (Ctrl+Enter in the prompt)" }, view);
      return [element("div", { class: "group send" }, [promptBox, button])];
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
    // A drawing takes "Prompt" out and puts it back, which takes its focus.
    const typing = promptBox !== null && shadow.activeElement === promptBox;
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
    if (typing && promptBox?.isConnected) promptBox.focus({ preventScroll: true });
    mark();
  }

  function update(next) {
    local.error = null;
    if (next?.status !== state?.status) local.dismissed = null;
    // A collection that ended may have held another selection in the pending one's place.
    if (state?.selecting && !next?.selecting && pending && !stillHeld()) pending = null;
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
