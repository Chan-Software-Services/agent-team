// Which pages the walk view's browser may load: those of the one page it is given, its origin
// alone.
//
//   const pages = pagesRule(page);   throws unless `page` is an http URL on localhost or 127.0.0.1
//   pages.start                      that page's URL
//   pages.allows(url)                whether a document at `url` may load
const localHosts = new Set(["localhost", "127.0.0.1"]);

export function pagesRule(page) {
  const refused = () => new Error(`--page must be an http URL on localhost or 127.0.0.1, not ${page}`);
  let start;
  try {
    start = new URL(page);
  } catch {
    throw refused();
  }
  if (start.protocol !== "http:" || !localHosts.has(start.hostname)) throw refused();
  return {
    start: start.href,
    allows: (url) => URL.canParse(url) && new URL(url).origin === start.origin,
  };
}
