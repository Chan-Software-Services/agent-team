// A rectangle cut out of a screenshot: a PNG of 8-bit RGB or RGBA, not interlaced, as Playwright
// writes one.
//
//   readPng(bytes)   the picture, { width, height, crop(rect) }: `crop` answers the PNG of
//                    rect { x, y, width, height }, whole pixels inside the picture, with the
//                    chunks that stood before the picture's data (its colour space among them);
//                    throws on any other kind of PNG
import { crc32, deflateSync, inflateSync } from "node:zlib";

const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);

const chunk = (kind, data) => {
  const out = Buffer.alloc(12 + data.length);
  out.writeUInt32BE(data.length, 0);
  out.write(kind, 4, "latin1");
  data.copy(out, 8);
  out.writeUInt32BE(crc32(out.subarray(4, 8 + data.length)), 8 + data.length);
  return out;
};

// The paeth predictor of PNG's filter type 4.
const paeth = (a, b, c) => {
  const p = a + b - c;
  const [pa, pb, pc] = [Math.abs(p - a), Math.abs(p - b), Math.abs(p - c)];
  return pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
};

// The picture's rows of bytes, each filtered byte put back from its neighbours.
function unfilter(data, stride, height, pixel) {
  const rows = Buffer.alloc(stride * height);
  for (let line = 0; line < height; line++) {
    const filter = data[line * (stride + 1)];
    const from = line * (stride + 1) + 1;
    const to = line * stride;
    for (let i = 0; i < stride; i++) {
      const left = i >= pixel ? rows[to + i - pixel] : 0;
      const up = line > 0 ? rows[to + i - stride] : 0;
      const upLeft = line > 0 && i >= pixel ? rows[to + i - stride - pixel] : 0;
      const predicted = filter === 1 ? left : filter === 2 ? up : filter === 3 ? (left + up) >> 1 : filter === 4 ? paeth(left, up, upLeft) : 0;
      rows[to + i] = data[from + i] + predicted;
    }
  }
  return rows;
}

export function readPng(bytes) {
  if (!bytes.subarray(0, 8).equals(signature)) throw new Error("the screenshot is not a PNG");
  let header = null;
  const before = [];
  const compressed = [];
  for (let at = 8; at < bytes.length;) {
    const length = bytes.readUInt32BE(at);
    const kind = bytes.toString("latin1", at + 4, at + 8);
    const data = bytes.subarray(at + 8, at + 8 + length);
    if (kind === "IHDR") header = data;
    else if (kind === "IDAT") compressed.push(data);
    else if (kind === "IEND") break;
    else if (compressed.length === 0) before.push(bytes.subarray(at, at + 12 + length));
    at += 12 + length;
  }
  const [width, height] = [header.readUInt32BE(0), header.readUInt32BE(4)];
  const [depth, type, interlace] = [header[8], header[9], header[12]];
  if (depth !== 8 || (type !== 2 && type !== 6) || interlace !== 0) throw new Error(`the screenshot is a PNG of depth ${depth}, colour type ${type}, interlace ${interlace}, which is not cut`);
  const pixel = type === 6 ? 4 : 3;
  const stride = width * pixel;
  const rows = unfilter(inflateSync(Buffer.concat(compressed)), stride, height, pixel);
  return {
    width,
    height,
    crop(rect) {
      const line = rect.width * pixel;
      // Each row behind its filter type, 0: the bytes as they are.
      const data = Buffer.alloc((line + 1) * rect.height);
      for (let y = 0; y < rect.height; y++) {
        const from = (rect.y + y) * stride + rect.x * pixel;
        rows.copy(data, y * (line + 1) + 1, from, from + line);
      }
      const size = Buffer.from(header);
      size.writeUInt32BE(rect.width, 0);
      size.writeUInt32BE(rect.height, 4);
      return Buffer.concat([signature, chunk("IHDR", size), ...before, chunk("IDAT", deflateSync(data)), chunk("IEND", Buffer.alloc(0))]);
    },
  };
}
