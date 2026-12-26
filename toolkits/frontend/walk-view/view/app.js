// The walk view's page: the connection and its words, the toolbar, and the page shown as pictures.
// walk-view/server.mjs's header says what passes over the socket.
import { delayLine } from "./delay.js";
import { keyboard } from "./keys.js";
import { pointer } from "./pointer.js";
import { screen } from "./screen.js";

const element = (id) => document.getElementById(id);
const stage = element("stage");
const canvas = element("screen");

const words = {
  connecting: "Opening the page...",
  refused: "This link has ended. Ask for a new one in Discord.",
  moved: "This walk is open on another device.",
  lost: "Connection lost. Trying again...",
  over: "The walk is over. You can close this page.",
  stopped: "The page stopped on the server. Ask in Discord to start the walk again.",
};
const badKey = 4401;
const movedOn = 4409;
const deepestScale = 3;
const pingEveryMs = 4000;
// How long a line may say nothing to a ping, or to a new connection, before it is taken for lost.
const silentMs = 8000;
const longestRetryS = 8;
// The prototyping catalogue's presets (proto/catalogue.mjs).
const preset = (width, height, scale, mobile) => ({ width, height, scale, touch: mobile, mobile });
const presets = {
  phone: preset(390, 844, 3, true),
  tablet: preset(768, 1024, 2, true),
  laptop: preset(1440, 900, 1, false),
  desktop: preset(1920, 1080, 1, false),
};
// How long after the room last changed its new size is asked for.
const roomSettlesMs = 150;
const noticeMs = 6000;

const touchDevice = matchMedia("(pointer: coarse)").matches;

// The tab's icon, as a blob, the one kind of image the server's policy lets load; without it the
// browser asks for /favicon.ico, which the policy refuses aloud.
const icon = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect x="1" y="2" width="14" height="12" rx="2" fill="#1d5fd6"/><circle cx="8" cy="8" r="2.5" fill="#fff"/></svg>';
document.head.append(
  Object.assign(document.createElement("link"), { rel: "icon", href: URL.createObjectURL(new Blob([icon], { type: "image/svg+xml" })) }),
);

let socket = null;
// This viewer's number, which an automatic retry sends back.
let viewer;
// Since when the line has owed an answer.
let waiting = null;
// Whether the next picture drawn is the first of its connection.
let opening = false;
let retries = 0;
let retry;
// The number of the last input sent on this connection.
let inputs = 0;
// The page's size as last asked for.
let asked = null;

function show(phase) {
  document.body.dataset.phase = phase;
  element("words").textContent = words[phase] ?? "";
  element("here").hidden = phase !== "moved";
  element("notice").textContent = "";
  for (const control of document.querySelectorAll(".bar button, .bar input, .bar select, #field")) control.disabled = phase !== "live";
}

const send = (message) => {
  if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify(message));
};

function input(message) {
  send({ ...message, n: ++inputs });
  return inputs;
}

const fitted = () => ({
  width: stage.clientWidth,
  height: stage.clientHeight,
  scale: Math.min(devicePixelRatio, deepestScale),
  touch: touchDevice,
  mobile: touchDevice,
});

const sizeChoice = element("size");
sizeChoice.value = sessionStorage.getItem("size") ?? "fit";
const wanted = () => presets[sizeChoice.value] ?? fitted();

// Asks for the chosen size when it is not the one the page has.
function resize() {
  const size = wanted();
  if (!asked || Object.keys(size).every((name) => size[name] === asked[name])) return;
  asked = size;
  send({ type: "size", ...size });
}

sizeChoice.addEventListener("change", () => {
  sessionStorage.setItem("size", sizeChoice.value);
  resize();
});

let settling;
new ResizeObserver(() => {
  view.fit();
  clearTimeout(settling);
  settling = setTimeout(resize, roomSettlesMs);
}).observe(stage);

const view = screen(canvas, stage);
// The view's own size, not the page's: it says which device a try was made on.
const delay = delayLine(element("delay"), (figures) =>
  send({ type: "delay", ...figures, width: innerWidth, height: innerHeight, touch: touchDevice }),
);

async function picture(data) {
  const from = socket;
  const { number, input } = await view.show(data);
  if (from !== socket) return;
  send({ type: "ack", number });
  delay.drawn(input);
  if (!opening) return;
  opening = false;
  show("live");
}

for (const id of ["back", "forward", "reload"]) element(id).addEventListener("click", () => send({ type: id }));

const address = element("address");
// The page's address, which the field shows unless it is being typed in.
let url = "";
let typed = false;
const showAddress = () => {
  typed = false;
  address.value = url;
};
address.addEventListener("input", () => (typed = true));
address.addEventListener("blur", () => typed || showAddress());
address.addEventListener("keydown", (event) => event.key === "Escape" && showAddress());
element("go").addEventListener("submit", (event) => {
  event.preventDefault();
  const to = address.value.trim();
  typed = false;
  // "localhost:5173/x" would else be read as an address of the scheme "localhost".
  if (to) send({ type: "go", url: /^(localhost|127\.0\.0\.1)[:/]/.test(to) ? `http://${to}` : to });
});

let noticeEnds;
function notice(text) {
  element("notice").textContent = text;
  clearTimeout(noticeEnds);
  noticeEnds = setTimeout(() => (element("notice").textContent = ""), noticeMs);
}

const field = element("field");
const keyboardButton = element("keyboard");
const keys = keyboard(field, { input, leave: () => address.focus() });

keyboardButton.hidden = !touchDevice;
// The press leaves the focus where it was, so the click can tell whether the keyboard is open.
keyboardButton.addEventListener("pointerdown", (event) => event.preventDefault());
// Focused inside the tap itself, which a phone needs to open its keyboard.
keyboardButton.addEventListener("click", () => (document.activeElement === field ? field.blur() : field.focus()));
field.addEventListener("focus", () => keyboardButton.setAttribute("aria-pressed", "true"));
field.addEventListener("blur", () => keyboardButton.setAttribute("aria-pressed", "false"));

// A press by mouse sends the keys to the page. A finger's opens no keyboard: Keyboard does.
canvas.addEventListener("mousedown", () => {
  stage.dataset.byPointer = "";
  field.focus({ preventScroll: true });
  keys.reset();
});
canvas.addEventListener("pointerdown", () => keys.reset());
// A switch to another window leaves the focus on the field, to come back to.
field.addEventListener("blur", () => document.activeElement === field || delete stage.dataset.byPointer);
field.addEventListener("focus", () => {
  if (!touchDevice && !("byPointer" in stage.dataset)) notice(element("leave").textContent);
});

pointer(canvas, view, { input, pressed: delay.pressed, touching: () => asked.touch });

function heard({ data }) {
  waiting = null;
  if (typeof data !== "string") return picture(data);
  const message = JSON.parse(data);
  if (message.type === "ready") {
    viewer = message.viewer;
    opening = true;
    retries = 0;
    if (message.try) delay.start();
  }
  if (message.type === "state") {
    url = message.url;
    if (!typed) address.value = url;
    document.title = message.title || "Walk view";
  }
  if (message.type === "notice") notice(message.text);
  if (message.type === "moved") end("moved");
  if (message.type === "bye") end(message.why === "stopped" ? "stopped" : "over");
}

// Lets go of the connection, whose later words and close are no longer heard.
function hangUp() {
  clearTimeout(retry);
  if (!socket) return;
  socket.onopen = socket.onmessage = socket.onclose = null;
  socket.close();
  socket = null;
  opening = false;
  waiting = null;
}

// Ends with words that no retry of its own changes.
function end(phase) {
  hangUp();
  show(phase);
  // A link that has ended is no try.
  if (phase === "refused") element("delay").hidden = true;
}

function lost() {
  hangUp();
  show("lost");
  retry = setTimeout(() => connect({ again: true }), Math.min(2 ** retries++, longestRetryS) * 1000);
}

// `again`: an automatic retry, which takes nothing back from a viewer that came since.
function connect({ again = false } = {}) {
  hangUp();
  if (!again) {
    viewer = undefined;
    show("connecting");
  }
  inputs = 0;
  waiting = performance.now();
  socket = new WebSocket(`${location.origin.replace(/^http/, "ws")}/socket`);
  socket.binaryType = "arraybuffer";
  socket.onopen = () => {
    asked = wanted();
    send({ type: "hello", key, viewer, ...asked });
  };
  socket.onmessage = heard;
  socket.onclose = ({ code }) => {
    if (code === badKey) return end("refused");
    if (code === movedOn) return end("moved");
    lost();
  };
}

// A line that died without closing, as when a phone changes networks, is found by asking.
function ping() {
  if (!socket) return;
  if (waiting !== null && performance.now() - waiting > silentMs) return lost();
  if (socket.readyState !== WebSocket.OPEN) return;
  waiting ??= performance.now();
  send({ type: "ping" });
}
setInterval(ping, pingEveryMs);
addEventListener("visibilitychange", () => document.visibilityState === "visible" && ping());

element("here").addEventListener("click", () => connect());

// The key arrives after "#", which is sent nowhere; it is kept for a reload and taken out of the
// address.
function takeKey() {
  const given = location.hash.slice(1);
  if (given) {
    sessionStorage.setItem("key", given);
    history.replaceState(null, "", location.pathname + location.search);
  }
  return sessionStorage.getItem("key");
}

let key;
function start() {
  key = takeKey();
  if (key) connect();
  else end("refused");
}
// A new link opened in this tab changes only what follows "#".
addEventListener("hashchange", start);
start();
