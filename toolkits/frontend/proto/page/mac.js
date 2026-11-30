// The overlay's message authentication: HMAC-SHA-256 computed in the page, in plain integer
// arithmetic, so the window's secret is used and never sent. A plain script with no build step,
// which overlay-page.mjs puts inside the overlay's init script, ahead of overlay.js.
//
//   protoSigner(secretHex)     the signer for a window's secret (32 bytes as hex), which it takes
//                              before the page's own scripts run:
//     sign(nonce, type, prompt)   the hex HMAC, under the secret, of the UTF-8 of the nonce, "\n",
//                              the message's type, "\n", then nothing for a null prompt, else "="
//                              and the prompt (a lone surrogate as U+FFFD, as Node encodes one);
//                              proto/mac.mjs checks it
function protoSigner(secretHex) {
  const Bytes = Uint8Array;
  const Words = Uint32Array;
  const charCodeAt = Function.prototype.call.bind(String.prototype.charCodeAt);
  const digits = "0123456789abcdef";
  const rounds = new Words([
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ]);
  const initial = new Words([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);

  // The hash under way: its state, the schedule, the block being filled and the bytes hashed.
  const state = new Words(8);
  const schedule = new Words(64);
  const block = new Bytes(64);
  let filled = 0;
  let total = 0;

  const compress = () => {
    for (let i = 0; i < 16; i++) schedule[i] = (block[4 * i] << 24) | (block[4 * i + 1] << 16) | (block[4 * i + 2] << 8) | block[4 * i + 3];
    for (let i = 16; i < 64; i++) {
      const x = schedule[i - 15];
      const y = schedule[i - 2];
      const s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3);
      const s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10);
      schedule[i] = schedule[i - 16] + s0 + schedule[i - 7] + s1;
    }
    let a = state[0];
    let b = state[1];
    let c = state[2];
    let d = state[3];
    let e = state[4];
    let f = state[5];
    let g = state[6];
    let h = state[7];
    for (let i = 0; i < 64; i++) {
      const s1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      const t1 = (h + s1 + ((e & f) ^ (~e & g)) + rounds[i] + schedule[i]) | 0;
      const s0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      const t2 = (s0 + ((a & b) ^ (a & c) ^ (b & c))) | 0;
      h = g;
      g = f;
      f = e;
      e = (d + t1) | 0;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) | 0;
    }
    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
    state[5] += f;
    state[6] += g;
    state[7] += h;
  };

  const push = (byte) => {
    block[filled++] = byte;
    total++;
    if (filled === 64) {
      compress();
      filled = 0;
    }
  };

  // The hash begun from `from`, a state that has taken `taken` bytes in whole blocks.
  const start = (from, taken) => {
    for (let i = 0; i < 8; i++) state[i] = from[i];
    filled = 0;
    total = taken;
  };

  // The padding hashed and the digest written into `out`, 32 bytes.
  const finish = (out) => {
    const bits = total * 8;
    push(0x80);
    while (filled !== 56) push(0);
    // The length in 8 bytes; a message here is far below the 2^32 bits the upper 4 would count.
    for (let i = 0; i < 4; i++) push(0);
    for (let shift = 24; shift >= 0; shift -= 8) push((bits >>> shift) & 0xff);
    for (let i = 0; i < 32; i++) out[i] = state[i >> 2] >>> (24 - 8 * (i % 4));
  };

  const utf8 = (text) => {
    for (let i = 0; i < text.length; i++) {
      let code = charCodeAt(text, i);
      if (code >= 0xd800 && code < 0xe000) {
        const low = code < 0xdc00 && i + 1 < text.length ? charCodeAt(text, i + 1) : 0;
        if (low >= 0xdc00 && low < 0xe000) {
          code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
          i++;
        } else {
          code = 0xfffd;
        }
      }
      if (code < 0x80) {
        push(code);
      } else if (code < 0x800) {
        push(0xc0 | (code >> 6));
        push(0x80 | (code & 63));
      } else if (code < 0x10000) {
        push(0xe0 | (code >> 12));
        push(0x80 | ((code >> 6) & 63));
        push(0x80 | (code & 63));
      } else {
        push(0xf0 | (code >> 18));
        push(0x80 | ((code >> 12) & 63));
        push(0x80 | ((code >> 6) & 63));
        push(0x80 | (code & 63));
      }
    }
  };

  const nibble = (digit) => {
    for (let n = 0; n < 16; n++) if (digits[n] === digit) return n;
    throw new Error("the secret is not hex");
  };

  // HMAC's two hashes, each begun with the secret already in them.
  const keyed = (pad) => {
    start(initial, 0);
    for (let i = 0; i < 64; i++) push((i < 32 ? (nibble(secretHex[2 * i]) << 4) | nibble(secretHex[2 * i + 1]) : 0) ^ pad);
    return new Words(state);
  };
  const inner = keyed(0x36);
  const outer = keyed(0x5c);
  const digest = new Bytes(32);

  return (nonce, type, prompt) => {
    start(inner, 64);
    utf8(nonce);
    push(10);
    utf8(type);
    push(10);
    if (prompt !== null) {
      push(61);
      utf8(prompt);
    }
    finish(digest);
    start(outer, 64);
    for (let i = 0; i < 32; i++) push(digest[i]);
    finish(digest);
    let hex = "";
    for (let i = 0; i < 32; i++) hex += digits[digest[i] >> 4] + digits[digest[i] & 15];
    return hex;
  };
}
