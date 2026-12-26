// The way out of a guarded context: a proxy on the loopback that the context's requests off
// localhost go through, and that can be shut. The localhost guard's route (launched.mjs) is what
// answers a navigation off localhost while a window is open (its header says where that was seen
// not to hold), but an engine can send one on, or start one unrouted, as its page is torn down; a
// context whose way out is shut first has nowhere to send it.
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
// own, and a CONNECT tunnel, which carries https and WebSockets. For https it sees only the host,
// never whether a request is a page's own navigation, so the route does that work and this only
// shuts. It answers 400 to a head it does not relay, 431 to a head not complete in 64 KiB, and 502
// when the server does not take the connection.
//
// A client's connection carries one request. A whole-address request that asks for no upgrade
// asks its server to close after the answer (`Connection: close`), and whether or not the server
// does, only a request's own bytes are sent on: its head and its body, counted by its
// Content-Length or read as chunks. The first byte past them would be a second request's, which
// may name another host: it is not sent on, and the connection is ended there, the first answer
// with it if that is still coming. A request that asks for an upgrade, sent on with
// `Connection: Upgrade`, is the one whose later bytes go on, once its server has answered 101.
//
// Its listener is not unref'ed: one left open keeps its process alive, so a leak shows.
import { connect, createServer } from "node:net";

const headLimit = 64 * 1024;
const headEnd = Buffer.from("\r\n\r\n");
// A proxy's own headers, and the ones about the connection to it, not the one it opens.
const hopHeaders = new Set(["proxy-connection", "proxy-authorization", "connection", "keep-alive"]);

const refusals = { 400: "Bad Request", 431: "Request Header Fields Too Large", 502: "Bad Gateway" };

// Where a request head asks to go: { host, port } and, for a request that is no tunnel, the head
// to send on, whether it asks for an upgrade, and its body's length (undefined for a chunked one).
// Undefined when it is no proxy request, or its body's length cannot be told.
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
  const values = (name) => kept.filter((line) => new RegExp(`^${name}\\s*:`, "i").test(line)).map((line) => line.slice(line.indexOf(":") + 1).trim());
  const upgrade = values("upgrade").length > 0;
  // One header says how long the body is, or none for no body: two could disagree.
  const [lengths, codings] = [values("content-length"), values("transfer-encoding")];
  if (lengths.length + codings.length > 1) return undefined;
  const [length = "0"] = lengths;
  const [coding] = codings;
  if (coding === undefined ? !/^\d+$/.test(length) : !/(^|,)\s*chunked$/i.test(coding)) return undefined;
  const sent = [`${method} ${url.pathname}${url.search} ${version}`, ...kept, `Connection: ${upgrade ? "Upgrade" : "close"}`];
  return {
    tunnel: false,
    host: url.hostname.replace(/^\[|\]$/g, ""),
    port: Number(url.port || 80),
    head: `${sent.join("\r\n")}\r\n\r\n`,
    upgrade,
    length: coding === undefined ? Number(length) : undefined,
  };
}

// Counts a request's body as it comes: a function that says how many of a chunk's first bytes are
// the body's. A body of a known length is that many bytes. A chunked one (length undefined) is
// read by its framing (RFC 9112, 7.1): each chunk's size line, its data and the line end after
// them, then the trailer lines to the empty one; it ends at a size line that is no hexadecimal
// number (one may have an extension after a `;`), and at a line past the head's limit.
function bodyCounter(length) {
  if (length !== undefined) {
    return (bytes) => {
      const own = Math.min(length, bytes.length);
      length -= own;
      return own;
    };
  }
  let data = 0; // What is left of a chunk's data and its line end.
  let line = "";
  let reading = "size"; // Then "trailers", then "done".
  return (bytes) => {
    let at = 0;
    while (at < bytes.length && reading !== "done") {
      if (data) {
        const own = Math.min(data, bytes.length - at);
        data -= own;
        at += own;
        continue;
      }
      const byte = bytes[at++];
      if (byte !== 10) {
        line += String.fromCharCode(byte);
        if (line.length > headLimit) reading = "done";
        continue;
      }
      const text = line.trim();
      line = "";
      if (reading === "trailers") {
        if (!text) reading = "done";
        continue;
      }
      const size = /^[0-9a-f]+\s*(;|$)/i.test(text) ? parseInt(text, 16) : NaN;
      if (size > 0) data = size + 2;
      else reading = size === 0 ? "trailers" : "done";
    }
    return at;
  };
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

  // A whole-address request's bytes after its head, `rest` and what the client sends later: the
  // request's own go on to its server, and the first byte past them ends the client's connection.
  const sendOwn = (socket, upstream, to, rest) => {
    let own = bodyCounter(to.length);
    if (to.upgrade) {
      // The server's 101 makes the connection a stream of the upgraded protocol's, all of it sent on.
      let answer = "";
      const onAnswer = (chunk) => {
        answer += chunk.toString("latin1");
        if (answer.length < 13) return;
        upstream.off("data", onAnswer);
        if (/^HTTP\/1\.[01] 101\D/.test(answer)) own = (bytes) => bytes.length;
      };
      upstream.on("data", onAnswer);
    }
    const onData = (chunk) => {
      const count = own(chunk);
      if (count && !upstream.write(chunk.subarray(0, count))) {
        socket.pause();
        upstream.once("drain", () => socket.resume());
      }
      if (count < chunk.length) socket.destroy();
    };
    onData(rest);
    socket.on("data", onData);
    socket.on("end", () => upstream.end());
    socket.resume();
  };

  const relay = (socket, to, rest) => {
    let connected = false;
    const upstream = connect({ host: to.host, port: to.port, allowHalfOpen: true });
    hold(upstream);
    upstream.on("connect", () => {
      connected = true;
      if (to.tunnel) {
        socket.write("HTTP/1.1 200 Connection Established\r\n\r\n");
        if (rest.length) upstream.write(rest);
        socket.pipe(upstream);
      } else {
        upstream.write(to.head, "latin1");
        sendOwn(socket, upstream, to, rest);
      }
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
