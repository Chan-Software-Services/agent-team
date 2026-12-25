// What a mouse, a wheel and a finger do on the picture, sent as the page's own.

const buttonNames = ["left", "middle", "right"];
// How far a finger may move, in the view's pixels, and still tap.
const tapSlop = 8;
const lineHeight = 16;

export const modifiersOf = (event) => (event.altKey && 1) | (event.ctrlKey && 2) | (event.metaKey && 4) | (event.shiftKey && 8);

// `input(message)` sends one input and answers its number, `pressed(number)` says which of them was a
// press, and `touching()` says whether the page's size has touch on.
export function pointer(canvas, view, { input, pressed, touching }) {
  const at = (event) => view.at(event);
  const clamped = (value, limit) => Math.min(Math.max(value, 0), limit - 1);
  // A point held to the page's edge.
  const onPage = ({ x, y, width, height }) => ({ x: clamped(x, width), y: clamped(y, height) });

  function mouse(event, what, extra) {
    const point = at(event);
    if (!point) return;
    return input({ type: "mouse", event: what, x: point.x, y: point.y, buttons: event.buttons, modifiers: modifiersOf(event), ...extra });
  }

  // The last move not yet sent: one a frame is plenty.
  let moved = null;
  const flush = () => {
    if (!moved) return;
    const event = moved;
    moved = null;
    mouse(event, "move", { button: event.buttons & 1 ? "left" : "none" });
  };
  const move = (event) => {
    if (!moved) requestAnimationFrame(flush);
    moved = event;
  };

  let down = 0;
  canvas.addEventListener("mousemove", (event) => down || move(event));
  canvas.addEventListener("mousedown", (event) => {
    // Keeps the focus where it is, and selects nothing in the view.
    event.preventDefault();
    const button = buttonNames[event.button];
    if (!button) return;
    flush();
    down++;
    pressed(mouse(event, "down", { button, clicks: event.detail }));
  });
  addEventListener("mousemove", (event) => down && move(event));
  addEventListener("mouseup", (event) => {
    const button = buttonNames[event.button];
    if (!button || !down) return;
    flush();
    down--;
    mouse(event, "up", { button, clicks: event.detail });
  });
  canvas.addEventListener("contextmenu", (event) => event.preventDefault());
  canvas.addEventListener(
    "wheel",
    (event) => {
      event.preventDefault();
      const point = at(event);
      if (!point) return;
      const unit = [1, lineHeight, point.height][event.deltaMode];
      input({ type: "wheel", x: point.x, y: point.y, dx: event.deltaX * unit, dy: event.deltaY * unit, modifiers: modifiersOf(event) });
    },
    { passive: false },
  );

  // Fingers, and a pen as one: with touch on they are the page's own touches; else a drag scrolls
  // and a tap clicks.
  const fingers = new Map();
  const points = () => {
    const sent = [];
    for (const finger of fingers.values()) {
      const point = at(finger);
      if (point) sent.push({ id: finger.id, ...onPage(point) });
    }
    return sent;
  };
  let ids = 0;

  canvas.addEventListener("pointerdown", (event) => {
    if (event.pointerType === "mouse") return;
    event.preventDefault();
    canvas.setPointerCapture(event.pointerId);
    const { clientX, clientY } = event;
    fingers.set(event.pointerId, { id: ids++, clientX, clientY, fromX: clientX, fromY: clientY, dragged: false, touch: touching() });
    if (touching()) pressed(input({ type: "touch", event: "start", points: points() }));
  });
  canvas.addEventListener("pointermove", (event) => {
    const finger = fingers.get(event.pointerId);
    if (!finger) return;
    const [byX, byY] = [finger.clientX - event.clientX, finger.clientY - event.clientY];
    finger.clientX = event.clientX;
    finger.clientY = event.clientY;
    if (finger.touch) return input({ type: "touch", event: "move", points: points() });
    finger.dragged ||= Math.hypot(finger.clientX - finger.fromX, finger.clientY - finger.fromY) > tapSlop;
    const point = at(event);
    if (!finger.dragged || !point) return;
    input({ type: "wheel", ...onPage(point), dx: byX / point.ratio, dy: byY / point.ratio });
  });
  const lift = (event, cancelled) => {
    const finger = fingers.get(event.pointerId);
    if (!finger) return;
    fingers.delete(event.pointerId);
    if (finger.touch) {
      if (fingers.size) return input({ type: "touch", event: "move", points: points() });
      return input({ type: "touch", event: cancelled ? "cancel" : "end" });
    }
    const point = at(event);
    if (cancelled || finger.dragged || !point) return;
    const click = { type: "mouse", x: point.x, y: point.y, button: "left", clicks: 1 };
    pressed(input({ ...click, event: "down", buttons: 1 }));
    input({ ...click, event: "up", buttons: 0 });
  };
  canvas.addEventListener("pointerup", (event) => lift(event, false));
  canvas.addEventListener("pointercancel", (event) => lift(event, true));
}
