// The host's side of the overlay's message authentication (page/mac.js signs in the page): the
// window's secret, which the overlay's init script holds in its closure, the nonce the host pushes
// in each state, and the check of a message's key.
//
//   mintSecret()                32 random bytes as hex, one per installation of the overlay
//   mintNonce()                 16 random bytes as hex, one per message the host takes
//   checkMac(secret, nonce, type, prompt, key)
//                               whether `key` is the hex HMAC-SHA-256, under `secret`, of the UTF-8
//                               of the nonce, "\n", the type, "\n", then nothing for a null prompt,
//                               else "=" and the prompt; compared in constant time, false for
//                               anything that is not such a string
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";

export const mintSecret = () => randomBytes(32).toString("hex");
export const mintNonce = () => randomBytes(16).toString("hex");

export function checkMac(secret, nonce, type, prompt, key) {
  if (typeof key !== "string" || !/^[0-9a-f]{64}$/.test(key)) return false;
  const expected = createHmac("sha256", Buffer.from(secret, "hex")).update(`${nonce}\n${type}\n${prompt === null ? "" : `=${prompt}`}`, "utf8").digest();
  return timingSafeEqual(Buffer.from(key, "hex"), expected);
}
