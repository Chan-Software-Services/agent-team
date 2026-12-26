// The keyboard, through one field that is not seen: a key that names itself is sent as that key; a
// phone's keyboard and an input method name none, so what they write into the field is sent as text,
// and what they take out of it as Backspaces; a paste is sent as text.
//
//   const keys = keyboard(field, { input, leave });   `input(message)` sends one input; `leave()` is
//                                                     called on Escape pressed twice
//   keys.reset()                                      the page's caret may have moved
import { modifiersOf } from "./pointer.js";

const mac = /Mac|iPhone|iPad/.test(navigator.userAgent);
const [control, meta] = [2, 4];
// The shortcuts that are the page's: with Control, and with a Mac's Command, sent as Control. A
// Mac's Command+Y is not one: it stays the viewer's own browser's.
const pageShortcuts = "acvxyz";
const commandShortcuts = "acvxz";
// Keys that say nothing of what they type.
const unnamed = ["Unidentified", "Dead", "Process"];
const imeKeyCode = 229;
const escapeTwiceMs = 600;
// What one text message holds.
const longestText = 10_000;
// What the field holds for a Backspace to take, when nothing is typed: zero-width spaces.
const filler = "\u200b".repeat(8);
const longestField = 200;

export function keyboard(field, { input, leave }) {
  // What the field held when last read.
  let was = "";
  // The keys sent down and not yet up, by their physical key.
  const held = new Map();
  let escaped = 0;

  function reset() {
    field.value = was = filler;
    field.setSelectionRange(filler.length, filler.length);
  }

  const send = (event, message) => input({ type: "key", event, ...message });
  const tap = (message) => {
    send("down", message);
    send("up", message);
  };
  const named = (key, keyCode) => tap({ key, code: key, keyCode });

  function type(text) {
    for (let at = 0; at < text.length; ) {
      let end = Math.min(at + longestText, text.length);
      // A character of two units stays whole.
      if (end < text.length && (text.charCodeAt(end - 1) & 0xfc00) === 0xd800) end--;
      input({ type: "text", text: text.slice(at, end) });
      at = end;
    }
  }

  // Sends what has changed in the field since it was last read.
  function read() {
    const now = field.value;
    let same = 0;
    while (same < now.length && now[same] === was[same]) same++;
    if ((was.charCodeAt(same - 1) & 0xfc00) === 0xd800) same--;
    for (const _ of was.slice(same)) named("Backspace", 8);
    const lines = now.slice(same).replaceAll(filler[0], "").split("\n");
    lines.forEach((line, i) => {
      if (i) named("Enter", 13);
      type(line);
    });
    was = now;
  }

  // Back to the filler once it is nearly used up, or the field has grown long; never while a word is
  // being composed in it.
  const tidy = () => (field.value.length < filler.length / 2 || field.value.length > longestField || field.value.includes("\n")) && reset();

  field.addEventListener("input", (event) => {
    read();
    if (!event.isComposing) tidy();
  });
  field.addEventListener("compositionend", tidy);
  field.addEventListener("paste", (event) => {
    event.preventDefault();
    type(event.clipboardData.getData("text/plain").replace(/\r\n?/g, "\n"));
  });

  field.addEventListener("keydown", (event) => {
    if (event.isComposing || event.keyCode === imeKeyCode || unnamed.includes(event.key)) return;
    const { key, code, keyCode, location } = event;
    const letter = key.toLowerCase();
    let modifiers = modifiersOf(event);
    if (key === "Meta") return;
    if (modifiers & meta) {
      // A Mac's Command: the page runs on Linux, where Control does this.
      if (!mac || !commandShortcuts.includes(letter)) return;
      modifiers = (modifiers & ~meta) | control;
    }
    // A character that takes AltGr, or a Mac's Option, is typed as it is.
    const composed = key.length === 1 && (event.getModifierState("AltGraph") || (mac && event.altKey));
    if (composed) modifiers &= 8;
    const shortcut = key.length === 1 && modifiers & control;
    // Any other shortcut is the viewer's own browser's.
    if (shortcut && !pageShortcuts.includes(letter)) return;
    const message = { key, code, keyCode, location, modifiers };
    if ((shortcut && letter === "v") || (key === "Insert" && modifiers === 8)) {
      // The viewer's browser pastes into the field, and that is sent; so the page gets the key with
      // no key code, which keeps its browser from pasting what its own clipboard holds.
      tap({ ...message, keyCode: 0 });
      return;
    }
    event.preventDefault();
    if (shortcut) {
      // At once: a Mac reports no release of a letter held with Command.
      tap(message);
      return;
    }
    send("down", { ...message, ...(key.length === 1 && !(modifiers & 5) && { text: key }) });
    held.set(code || key, message);
    if (key === "Escape") {
      if (performance.now() - escaped < escapeTwiceMs) leave();
      else escaped = performance.now();
    }
  });
  const release = (name) => {
    const message = held.get(name);
    if (!message) return;
    held.delete(name);
    send("up", message);
  };
  field.addEventListener("keyup", (event) => release(event.code || event.key));
  field.addEventListener("focus", reset);
  field.addEventListener("blur", () => [...held.keys()].forEach(release));

  return { reset };
}
