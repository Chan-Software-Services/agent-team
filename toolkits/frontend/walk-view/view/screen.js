// The picture: each one the server sends, drawn on the canvas, which is sized to the stage and never
// larger than the page.

const headerBytes = 17;

export function screen(canvas, stage) {
  const context = canvas.getContext("2d");
  // The page's size in its own pixels, as the last picture drawn says it.
  let size = null;
  let turn = Promise.resolve();

  function fit() {
    if (!size) return;
    const ratio = Math.min(1, stage.clientWidth / size.width, stage.clientHeight / size.height);
    canvas.style.width = `${size.width * ratio}px`;
    canvas.style.height = `${size.height * ratio}px`;
  }

  async function draw(data) {
    const header = new DataView(data, 0, headerBytes);
    const [number, width, height, input] = [1, 5, 9, 13].map((at) => header.getUint32(at));
    try {
      const bitmap = await createImageBitmap(new Blob([data.slice(headerBytes)], { type: "image/jpeg" }));
      if (canvas.width !== bitmap.width || canvas.height !== bitmap.height) {
        canvas.width = bitmap.width;
        canvas.height = bitmap.height;
      }
      context.drawImage(bitmap, 0, 0);
      bitmap.close();
      size = { width, height };
      fit();
    } catch (error) {
      console.error(error);
    }
    return { number, input };
  }

  return {
    fit,
    // Drawn in the order given; answers the picture's number and input number once drawn, or once it
    // is known that it cannot be.
    show: (data) => (turn = turn.then(() => draw(data))),
    // Where a pointer at (clientX, clientY) is on the page, and how much the page is scaled down.
    at({ clientX, clientY }) {
      if (!size) return null;
      const box = canvas.getBoundingClientRect();
      const ratio = box.width / size.width;
      return { x: (clientX - box.left) / ratio, y: (clientY - box.top) / ratio, ratio, width: size.width, height: size.height };
    },
  };
}
