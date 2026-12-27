// The video panel adapts the chapter list, the timestamp format and the T shortcut of ui.html in
// Yusuke710/manim-skill (https://github.com/Yusuke710/manim-skill), commit a0048d9e, under its
// MIT licence: "Copyright (c) 2025 Yusuke Miyashita". See NOTICE.md.
//
// The review page: the draft in a same-origin frame, "Mark" mode to anchor a note on an element or
// on selected text, the notes not sent yet, and "Send notes" to send them to the session as one
// batch. The server keeps the notes; this page only shows them and asks for changes.
// A video's draft shows instead in a <video> with its scenes: a click on one seeks to its start,
// and T or "Note at this moment" pauses and anchors the note on the time and the scene there.
"use strict";

const $ = (id) => document.getElementById(id);
const frame = $("draft");
const markButton = $("mark");
const noteField = $("note");
const addButton = $("add");
const cancelButton = $("cancel");
const sendButton = $("send");
const hover = $("hover");
const problemLine = $("problem");

let marking = false;
let anchor = null;
let editing = null;
let notes = [];

async function call(path, options = {}) {
  const response = await fetch(path, {
    ...options,
    headers: options.body === undefined ? {} : { "content-type": "application/json" },
  });
  const body = response.status === 204 ? null : await response.json();
  if (!response.ok) throw new Error(body?.error ?? `the server answered ${response.status}`);
  return body;
}

function showProblem(error) {
  problemLine.textContent = error ? `Not done: ${error.message}` : "";
  problemLine.hidden = !error;
}

// What a note is on, in words: an element by its text and question (its selector shows on hover).
function anchorWords(given) {
  if (!given) return "the whole piece";
  if (given.kind === "text") return `"${given.quote}"`;
  if (given.kind === "time") return `${given.stamp}${given.scene ? ` ${given.scene}` : ""}`;
  const what = given.text ? `"${given.text}"` : given.selector;
  return given.question_id ? `${what} in question ${given.question_id}` : what;
}

function setAnchor(given) {
  anchor = given;
  $("anchor").hidden = !given;
  $("anchor-text").textContent = given ? `On ${anchorWords(given)}` : "";
  $("anchor-text").title = given?.kind === "element" ? given.selector : "";
}

function noteItem(note) {
  const item = document.createElement("li");
  const where = document.createElement("span");
  where.className = "where";
  where.textContent = `${note.id} on ${anchorWords(note.anchor)}`;
  if (note.anchor?.kind === "element") where.title = note.anchor.selector;
  const text = document.createElement("span");
  text.textContent = note.text;
  item.append(where, text);
  if (!note.sent) {
    const tools = document.createElement("span");
    tools.className = "tools";
    const edit = document.createElement("button");
    edit.type = "button";
    edit.textContent = "Edit";
    edit.setAttribute("aria-label", `Edit ${note.id}`);
    edit.addEventListener("click", () => startEdit(note));
    const remove = document.createElement("button");
    remove.type = "button";
    remove.textContent = "Remove";
    remove.setAttribute("aria-label", `Remove ${note.id}`);
    remove.addEventListener("click", () => removeNote(note));
    tools.append(edit, remove);
    item.append(tools);
  }
  return item;
}

function render() {
  const unsent = notes.filter((note) => !note.sent);
  const sent = notes.filter((note) => note.sent);
  $("unsent").replaceChildren(...unsent.map(noteItem));
  $("sent").replaceChildren(...sent.map(noteItem));
  sendButton.disabled = unsent.length === 0;
}

async function load() {
  notes = (await call("api/notes")).notes;
  render();
}

function stopEdit() {
  editing = null;
  addButton.textContent = "Add note";
  cancelButton.hidden = true;
  noteField.value = "";
  setAnchor(null);
}

function startEdit(note) {
  editing = note.id;
  addButton.textContent = "Save note";
  cancelButton.hidden = false;
  noteField.value = note.text;
  setAnchor(note.anchor);
  noteField.focus();
}

async function removeNote(note) {
  try {
    await call(`api/notes/${encodeURIComponent(note.id)}`, { method: "DELETE" });
    if (editing === note.id) stopEdit();
    showProblem(null);
  } catch (error) {
    showProblem(error);
  }
  await load();
}

$("compose").addEventListener("submit", async (event) => {
  event.preventDefault();
  const text = noteField.value.trim();
  if (!text) {
    showProblem(new Error("write the note first"));
    return;
  }
  const body = JSON.stringify({ anchor, text });
  try {
    if (editing) await call(`api/notes/${encodeURIComponent(editing)}`, { method: "PUT", body });
    else await call("api/notes", { method: "POST", body });
    stopEdit();
    showProblem(null);
  } catch (error) {
    showProblem(error);
  }
  await load();
});

cancelButton.addEventListener("click", stopEdit);
$("anchor-clear").addEventListener("click", () => setAnchor(null));

sendButton.addEventListener("click", async () => {
  sendButton.disabled = true;
  try {
    await call("api/send", { method: "POST" });
    showProblem(null);
  } catch (error) {
    showProblem(error);
  }
  await load();
});

markButton.addEventListener("click", () => {
  marking = !marking;
  markButton.setAttribute("aria-pressed", String(marking));
  if (!marking) hover.hidden = true;
});

// A selector naming the one element: it stops at an id or a question's data-question-id, and each
// other step is the tag, its first class, and its place among same-tag siblings when it has any.
function selectorOf(element, win) {
  const steps = [];
  for (let node = element; node && node.nodeType === 1; node = node.parentElement) {
    const tag = node.localName;
    if (node.id) {
      steps.unshift(`#${win.CSS.escape(node.id)}`);
      break;
    }
    if (node.hasAttribute("data-question-id")) {
      steps.unshift(`${tag}[data-question-id="${win.CSS.escape(node.getAttribute("data-question-id"))}"]`);
      break;
    }
    if (tag === "body" || tag === "html") {
      steps.unshift(tag);
      break;
    }
    let step = tag;
    const first = node.classList[0];
    if (first) step += `.${win.CSS.escape(first)}`;
    const parent = node.parentElement;
    const sameTag = parent ? [...parent.children].filter((child) => child.localName === tag) : [node];
    if (sameTag.length > 1) step += `:nth-of-type(${sameTag.indexOf(node) + 1})`;
    steps.unshift(step);
  }
  return steps.join(" > ");
}

function elementAnchor(element, win) {
  const given = { kind: "element", selector: selectorOf(element, win), text: element.textContent.replace(/\s+/g, " ").trim().slice(0, 200) };
  const question = element.closest("[data-question-id]");
  if (question) given.question_id = question.getAttribute("data-question-id");
  return given;
}

function selectionOf(win) {
  const selection = win.getSelection();
  if (!selection || selection.isCollapsed) return "";
  return selection.toString().trim();
}

function showHover(element) {
  const rect = element.getBoundingClientRect();
  hover.style.left = `${rect.left}px`;
  hover.style.top = `${rect.top}px`;
  hover.style.width = `${rect.width}px`;
  hover.style.height = `${rect.height}px`;
  hover.hidden = false;
}

// In Mark mode the draft's own handlers never see a click: the frame's window takes it first, in
// its capture phase, and stops it there.
function watchFrame() {
  const win = frame.contentWindow;
  if (!win) return;
  const doc = win.document;
  const swallow = (event) => {
    if (!marking) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  };
  win.addEventListener("click", (event) => {
    if (!marking) return;
    swallow(event);
    if (selectionOf(win)) return;
    const target = event.target.nodeType === 1 ? event.target : event.target.parentElement;
    if (!target || target === doc.documentElement) return;
    setAnchor(elementAnchor(target, win));
    noteField.focus({ preventScroll: true });
  }, true);
  for (const type of ["dblclick", "auxclick", "submit", "keydown"]) win.addEventListener(type, swallow, true);
  win.addEventListener("mouseup", () => {
    if (!marking) return;
    const quote = selectionOf(win);
    if (quote) setAnchor({ kind: "text", quote: quote.slice(0, 4000) });
  }, true);
  win.addEventListener("mouseover", (event) => {
    if (marking && event.target.nodeType === 1) showHover(event.target);
  }, true);
  win.addEventListener("scroll", () => {
    hover.hidden = true;
  }, true);
  doc.documentElement.addEventListener("mouseleave", () => {
    hover.hidden = true;
  });
}

// A time as M:SS, the seconds rounded down, as a note on a video is stamped.
const stamp = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;

// The video's panel: the scenes as buttons that seek, the one playing marked, and the moment's note.
function showVideo(info) {
  const video = $("video");
  const scenes = info.scenes;
  const sceneAt = (seconds) => scenes.findLast((scene) => seconds >= scene.start) ?? scenes[0];
  const buttons = scenes.map((scene) => {
    const button = document.createElement("button");
    button.type = "button";
    const time = document.createElement("span");
    time.className = "time";
    time.textContent = stamp(scene.start);
    button.append(scene.name, " ", time);
    button.addEventListener("click", () => {
      video.currentTime = scene.start;
      markScene();
    });
    const item = document.createElement("li");
    item.append(button);
    return item;
  });
  $("scenes").replaceChildren(...buttons);
  function markScene() {
    const playing = sceneAt(video.currentTime);
    scenes.forEach((scene, index) => {
      const button = buttons[index].firstChild;
      if (scene === playing) button.setAttribute("aria-current", "true");
      else button.removeAttribute("aria-current");
    });
  }
  function noteMoment() {
    video.pause();
    const seconds = video.currentTime;
    setAnchor({ kind: "time", seconds: Math.round(seconds * 10) / 10, stamp: stamp(seconds), scene: sceneAt(seconds)?.name ?? "" });
    noteField.focus();
  }
  for (const type of ["timeupdate", "seeked", "loadedmetadata"]) video.addEventListener(type, markScene);
  $("moment").addEventListener("click", noteMoment);
  document.addEventListener("keydown", (event) => {
    if (event.code !== "KeyT" || event.metaKey || event.ctrlKey || event.altKey) return;
    if (event.target.closest?.("textarea, input, select, [contenteditable]")) return;
    event.preventDefault();
    noteMoment();
  });
  markButton.hidden = true;
  frame.hidden = true;
  noteField.placeholder = "Press T or \"Note at this moment\" to note the moment playing, or write a note on the whole video";
  $("player").hidden = false;
  video.setAttribute("src", info.video);
  markScene();
}

async function start() {
  try {
    const info = await call("api/info");
    document.title = `Review: ${info.title}`;
    $("title").textContent = info.title;
    $("round").textContent = `${info.piece}, round ${info.round}`;
    if (info.video) showVideo(info);
    else {
      frame.addEventListener("load", watchFrame);
      frame.src = info.frame;
    }
    await load();
  } catch (error) {
    showProblem(error);
  }
}

start();
