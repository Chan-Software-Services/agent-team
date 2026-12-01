// A time limit on a promise, for the capture, the collector's steps, an item's matched rules and
// the history's bodies.
//
//   await within(promise, ms, reason)   the promise's value, or an Error saying `reason` once `ms`
//                                       passed with it still pending
export function within(promise, ms, reason) {
  let timer;
  const late = new Promise((_, reject) => (timer = setTimeout(() => reject(new Error(reason)), ms)));
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}
