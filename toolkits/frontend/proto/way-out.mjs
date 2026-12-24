// The way out of a guarded context: a proxy on the loopback that the context's requests off
// localhost go through, and that can be shut. The localhost guard's route (launched.mjs) answers a
// navigation off localhost while a window is open, but an engine can send one on, or start one
// unrouted, as its page is torn down; a context whose way out is shut first has nowhere to send it.
//
//   const way = await openWayOut();
//   way.proxy     "http://127.0.0.1:<port>", for a context's `proxy.server`; it listens on 127.0.0.1
//                 alone, on a port the system picks
//   way.shut()    ends every connection it holds and each one that arrives after, at once and for
//                 good; nothing is awaited
//   way.end()     shut(), and it stops listening: a promise of its listener gone, the same one when
//                 called again
//
// While it is open it relays what it is sent and filters nothing: a request given by its whole
// address (`GET http://host/path`), over http alone, sent on in origin form on a connection of its
// own that is closed after the answer, and a CONNECT tunnel, which carries https and WebSockets.
// For https it sees only the host, never whether a request is a page's own navigation, so the
// route does that work and this only shuts. It answers 400 to what is no proxy request, 431 to a
// head not complete in 64 KiB, and 502 when the server does not take the connection.
//
// Its listener is not unref'ed: one left open keeps its process alive, so a leak shows.
import { connect, createServer } from "node:net";

const headLimit = 64 * 1024;
const headEnd = Buffer.from("\r\n\r\n");
// A proxy's own headers, and the ones about the connection to it, not the one it opens.
const hopHeaders = new Set(["proxy-connection", "proxy-authorization", "connection", "keep-alive"]);

const refusals = { 400: "Bad Request", 431: "Request Header Fields Too Large", 502: "Bad Gateway" };

// Where a request head asks to go: { host, port } and, for a request that is no tunnel, the head
// to send on. Undefined when it is no proxy request.
function parseHead(head) {
  const [requestLine, ...headers] = head.split("\r\n");
  const [method, target, version, ...more] = requestLine.split(" ");
  if (!method || !target || !/^HTTP\/1\.[01]$/.test(version ?? "") || more.length) return undefined;
  if (method === "CONNECT") {
    const [, host, port] = /^(?:\[([^\]]+)\]|([^:[\]]+)):(\d+)$/.exec(target)?.filter((part) => part !== undefined) ?? [];
    return host && Number(port) > 0 && Number(port) < 65536 ? { tunnel: true, host, port: Number(port) } : undefined;
  }
  let url;
  try {
    url = new URL(target);
  } catch {
    return undefined;
  }
  if (url.protocol !== "http:" || !/^http:\/\//i.test(target)) return undefined;
  const kept = headers.filter((line) => !hopHeaders.has(line.slice(0, line.indexOf(":")).trim().toLowerCase()));
  const upgrade = kept.some((line) => /^upgrade\s*:/i.test(line));
  const sent = [`${method} ${url.pathname}${url.search} ${version}`, ...kept, `Connection: ${upgrade ? "Upgrade" : "close"}`];
  return { tunnel: false, host: url.hostname.replace(/^\[|\]$/g, ""), port: Number(url.port || 80), head: `${sent.join("\r\n")}\r\n\r\n` };
}

export async function openWayOut() {
  const held = new Set();
  let shut = false;

  const hold = (socket) => {
    held.add(socket);
    socket.on("close", () => held.delete(socket));
    // A reset or a refused connection is an ordinary end of one, and its close follows.
    socket.on("error", () => {});
  };

  // The answer, the rest of what the client sends read and dropped, and the connection ended.
  const refuse = (socket, status) => {
    socket.removeAllListeners("data");
    socket.resume();
    socket.end(`HTTP/1.1 ${status} ${refusals[status]}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
  };

  const relay = (socket, to, rest) => {
    let connected = false;
    const upstream = connect({ host: to.host, port: to.port, allowHalfOpen: true });
    hold(upstream);
    upstream.on("connect", () => {
      connected = true;
      if (to.tunnel) socket.write("HTTP/1.1 200 Connection Established\r\n\r\n");
      else upstream.write(to.head, "latin1");
      if (rest.length) upstream.write(rest);
      socket.pipe(upstream);
      upstream.pipe(socket);
    });
    upstream.on("close", () => (connected ? socket.destroy() : refuse(socket, 502)));
    socket.on("close", () => upstream.destroy());
  };

  const server = createServer({ allowHalfOpen: true }, (socket) => {
    if (shut) return void socket.destroy();
    hold(socket);
    let read = Buffer.alloc(0);
    const onData = (chunk) => {
      read = Buffer.concat([read, chunk]);
      const end = read.indexOf(headEnd);
      if (end < 0 || end > headLimit) return void (read.length >= headLimit && refuse(socket, 431));
      socket.off("data", onData);
      socket.off("end", onEnd);
      socket.pause();
      const to = parseHead(read.subarray(0, end).toString("latin1"));
      if (!to) return void refuse(socket, 400);
      relay(socket, to, read.subarray(end + headEnd.length));
    };
    // The client went before its head was whole.
    const onEnd = () => socket.destroy();
    socket.on("data", onData);
    socket.on("end", onEnd);
  });
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "127.0.0.1", resolve));

  let ended;
  const way = {
    proxy: `http://127.0.0.1:${server.address().port}`,
    shut() {
      shut = true;
      for (const socket of held) socket.destroy();
    },
    end() {
      way.shut();
      ended ??= new Promise((resolve) => server.close(resolve));
      return ended;
    },
  };
  return way;
}
