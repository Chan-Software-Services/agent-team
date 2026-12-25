// The way out a guarded context's requests off localhost take (toolkits/frontend/proto/way-out.mjs):
// a proxy on the loopback that can be shut. Spoken to here as a browser speaks to a proxy, over a
// plain socket, against a server of the test's own, with no browser: that it listens on 127.0.0.1
// alone, relays a request given by its whole address and a CONNECT tunnel, sends a request's server
// that request's bytes alone and ends a connection at the first byte past them, answers what it
// cannot relay, ends every connection it holds when it is shut and each one that arrives after, and
// stops listening when it is ended.
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { connect, createServer as createListener } from "node:net";
import { networkInterfaces } from "node:os";
import { describe, test } from "node:test";
import { openWayOut } from "../../toolkits/frontend/proto/way-out.mjs";
import { tcpListeners } from "./helpers/proto.mjs";

// A server on the loopback answering each request with its method, path and host header, and
// holding /held open after its first bytes.
async function upstream(t) {
  const seen = [];
  const server = createServer((request, response) => {
    seen.push(`${request.method} ${request.url}`);
    response.writeHead(200, { "content-type": "text/plain" });
    if (request.url === "/held") return void response.write("first\n");
    response.end(`${request.method} ${request.url} host=${request.headers.host} proxy=${request.headers["proxy-connection"] ?? "none"}`);
  });
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "127.0.0.1", resolve));
  t.after(() => {
    server.closeAllConnections();
    return new Promise((resolve) => server.close(resolve));
  });
  return { port: server.address().port, seen };
}

// A server on the loopback that breaks the rule the way out's `Connection: close` leans on: it
// answers each head it is sent with a length and "ok", whatever the head says, and never closes.
// `seen` is each head's first line, and `read` every byte it was sent. With `upgrades` it answers
// 101 in place of that, and from then on each thing it is sent with "echo:" before it.
async function stubborn(t, { upgrades = false } = {}) {
  const site = { seen: [], read: "" };
  const sockets = new Set();
  const server = createListener((socket) => {
    sockets.add(socket);
    let unread = "";
    let upgraded = false;
    socket.on("error", () => {});
    socket.on("data", (chunk) => {
      site.read += chunk.toString("latin1");
      if (upgraded) return void socket.write(`echo:${chunk.toString("latin1")}`);
      unread += chunk.toString("latin1");
      for (let end = unread.indexOf("\r\n\r\n"); end >= 0; end = unread.indexOf("\r\n\r\n")) {
        site.seen.push(unread.slice(0, unread.indexOf("\r\n")));
        unread = unread.slice(end + 4);
        upgraded = upgrades;
        socket.write(upgrades ? "HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\n" : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok");
      }
    });
  });
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "127.0.0.1", resolve));
  t.after(() => {
    for (const socket of sockets) socket.destroy();
    return new Promise((resolve) => server.close(resolve));
  });
  site.port = server.address().port;
  return site;
}

async function wayOut(t) {
  const way = await openWayOut();
  t.after(() => way.end());
  return way;
}

// One connection to the way out: what it has answered so far, a wait for some text in it, and a
// promise of its end, "ended" when the way out closed it and "refused" when nothing listens.
function speak(way, text) {
  const { port } = new URL(way.proxy);
  const socket = connect({ port: Number(port), host: "127.0.0.1" });
  let answer = "";
  const waiters = new Set();
  const closed = new Promise((resolve) => {
    let refused = false;
    socket.on("error", (error) => (refused = error.code === "ECONNREFUSED"));
    socket.on("close", () => resolve(refused ? "refused" : "ended"));
  });
  socket.on("data", (chunk) => {
    answer += chunk.toString("latin1");
    for (const check of waiters) check();
  });
  if (text) socket.write(text);
  return {
    socket,
    closed,
    answer: () => answer,
    until: (part) =>
      new Promise((resolve, reject) => {
        const check = () => {
          if (!answer.includes(part)) return false;
          waiters.delete(check);
          resolve(answer);
          return true;
        };
        if (check()) return;
        waiters.add(check);
        closed.then(() => check() || reject(new Error(`the connection ended before ${JSON.stringify(part)}: ${JSON.stringify(answer)}`)));
      }),
  };
}

// Whether a listener of the test's own can take the port at that address.
const free = (port, host) =>
  new Promise((resolve) => {
    const listener = createListener();
    listener.once("error", () => resolve(false)).listen(port, host, () => listener.close(() => resolve(true)));
  });

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const sooner = (promise, ms, otherwise) => {
  let timer;
  const late = new Promise((resolve) => (timer = setTimeout(() => resolve(otherwise), ms)));
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
};

describe("the way out", () => {
  test("listens on 127.0.0.1 alone, on a port of its own", async (t) => {
    const first = await wayOut(t);
    const second = await wayOut(t);
    assert.match(first.proxy, /^http:\/\/127\.0\.0\.1:\d+$/);
    assert.notEqual(first.proxy, second.proxy);
    // Its port stays free at the machine's other addresses, which one listening on every address
    // would hold. Another program may hold one of them by chance, so three ways out at most.
    const outside = Object.values(networkInterfaces()).flat().find((each) => each.family === "IPv4" && !each.internal)?.address;
    const elsewhere = ["::1", ...(outside ? [outside] : [])];
    let held = [];
    for (const way of [first, second, await wayOut(t)]) {
      const { port } = new URL(way.proxy);
      held = [];
      for (const host of elsewhere) if (!(await free(Number(port), host))) held.push(`${host} at ${port}`);
      if (!held.length) break;
    }
    assert.deepEqual(held, [], "its port is free at every other address");
  });

  test("relays a request given by its whole address, in origin form and without the proxy's own headers", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    const call = speak(way, `GET http://127.0.0.1:${site.port}/dot.svg?a=1 HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nProxy-Connection: keep-alive\r\n\r\n`);
    assert.equal(await call.closed, "ended");
    assert.match(call.answer(), /^HTTP\/1\.1 200 /);
    assert.match(call.answer(), new RegExp(`GET /dot\\.svg\\?a=1 host=127\\.0\\.0\\.1:${site.port} proxy=none\r\n`));
    assert.deepEqual(site.seen, ["GET /dot.svg?a=1"]);
  });

  test("relays a request's body", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    const call = speak(way, `POST http://127.0.0.1:${site.port}/form HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nContent-Length: 5\r\n\r\nhello`);
    assert.equal(await call.closed, "ended");
    assert.match(call.answer(), /POST \/form host=/);
  });

  test("ends a connection that sends a second request, which never reaches the first one's server", async (t) => {
    const first = await stubborn(t);
    const second = await upstream(t);
    const way = await wayOut(t);
    const call = speak(way, `GET http://127.0.0.1:${first.port}/first HTTP/1.1\r\nHost: 127.0.0.1:${first.port}\r\n\r\n`);
    await call.until("\r\n\r\nok");
    call.socket.write(`GET http://127.0.0.1:${second.port}/second HTTP/1.1\r\nHost: 127.0.0.1:${second.port}\r\nCookie: of=second\r\n\r\n`);
    assert.equal(await sooner(call.closed, 2000, "open"), "ended");
    assert.deepEqual(first.seen, ["GET /first HTTP/1.1"], "the first server is sent the first request alone");
    assert.deepEqual(second.seen, [], "the second request is ended unanswered");
  });

  // A second request's head, which these tests write once a request has ended: after its body, or
  // after its answer.
  const next = "GET http://127.0.0.1:9/next HTTP/1.1\r\nHost: 127.0.0.1:9\r\nCookie: of=next\r\n\r\n";

  test("sends on a body that comes in pieces, whole, and nothing past its Content-Length", async (t) => {
    const site = await stubborn(t);
    const way = await wayOut(t);
    const call = speak(way, `POST http://127.0.0.1:${site.port}/form HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nContent-Length: 10\r\n\r\nhel`);
    await pause(50);
    call.socket.write("lo");
    await pause(50);
    assert.equal(await sooner(call.closed, 200, "open"), "open", "a body still coming keeps its connection");
    call.socket.write(`world${next}`);
    assert.equal(await sooner(call.closed, 2000, "open"), "ended");
    assert.deepEqual(site.seen, ["POST /form HTTP/1.1"]);
    assert.equal(site.read.slice(site.read.indexOf("\r\n\r\n") + 4), "helloworld");
  });

  test("sends on a chunked body whole, its extensions and trailers with it, and nothing past it", async (t) => {
    const body = "5;note=1\r\nhello\r\n1\r\n \r\nA\r\n0123456789\r\n0\r\nX-Sum: 16\r\n\r\n";
    // In one write, and a byte or two at a time, where each line and each chunk is cut somewhere.
    for (const size of [body.length + next.length, 1, 2]) {
      const site = await stubborn(t);
      const way = await wayOut(t);
      const call = speak(way, `POST http://127.0.0.1:${site.port}/form HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nTransfer-Encoding: chunked\r\n\r\n`);
      call.socket.setNoDelay(true);
      for (let at = 0; at < body.length + next.length; at += size) {
        call.socket.write((body + next).slice(at, at + size));
        if (size < 3) await pause(1);
      }
      assert.equal(await sooner(call.closed, 2000, "open"), "ended", `${size} at a time`);
      // Its trailers end as a head does, so the server counts heads wrongly here: what it read says.
      assert.match(site.read, /^POST \/form HTTP\/1\.1\r\n/, `${size} at a time`);
      assert.equal(site.read.slice(site.read.indexOf("\r\n\r\n") + 4), body, `${size} at a time`);
    }
  });

  test("ends a chunked body at a size line that is no hexadecimal number, with nothing past the line sent on", async (t) => {
    for (const line of ["5xyz", "5 6", "g", "", "-1", "5 ;name"]) {
      const site = await stubborn(t);
      const way = await wayOut(t);
      const call = speak(way, `POST http://127.0.0.1:${site.port}/form HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n${line}\r\nhello\r\n0\r\n\r\n${next}`);
      assert.equal(await sooner(call.closed, 2000, "open"), "ended", line);
      const body = site.read.slice(site.read.indexOf("\r\n\r\n") + 4);
      // A size with an extension after it is a size: its chunk goes on, and the body ends at its last one.
      assert.equal(body, line === "5 ;name" ? `3\r\nabc\r\n${line}\r\nhello\r\n0\r\n\r\n` : `3\r\nabc\r\n${line}\r\n`, line);
    }
  });

  test("carries an upgraded connection's bytes both ways once its server answers 101, and not when it answers otherwise", async (t) => {
    const asks = (site) => `GET http://127.0.0.1:${site.port}/live HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\nConnection: Upgrade\r\nUpgrade: test\r\n\r\n`;
    const way = await wayOut(t);
    const taken = await stubborn(t, { upgrades: true });
    const live = speak(way, asks(taken));
    await live.until("HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\n");
    assert.match(taken.read, /^GET \/live HTTP\/1\.1\r\n(?:.*\r\n)*Upgrade: test\r\n(?:.*\r\n)*Connection: Upgrade\r\n\r\n$/);
    live.socket.write("one");
    await live.until("echo:one");
    live.socket.write(next);
    await live.until(`echo:${next}`);
    assert.equal(await sooner(live.closed, 200, "open"), "open", "an upgraded connection stays open");

    const refused = await stubborn(t);
    const plain = speak(way, asks(refused));
    await plain.until("\r\n\r\nok");
    plain.socket.write(next);
    assert.equal(await sooner(plain.closed, 2000, "open"), "ended");
    assert.deepEqual(refused.seen, ["GET /live HTTP/1.1"]);
  });

  test("opens a CONNECT tunnel and carries its bytes both ways", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    const call = speak(way, `CONNECT 127.0.0.1:${site.port} HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\n\r\n`);
    await call.until("200 Connection Established\r\n\r\n");
    call.socket.write(`GET /through HTTP/1.1\r\nHost: tunnel\r\nConnection: close\r\n\r\n`);
    await call.until("GET /through host=tunnel");
    assert.deepEqual(site.seen, ["GET /through"]);
  });

  test("answers 502 when the server it is sent to does not answer", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    const gone = await wayOut(t);
    const { port } = new URL(gone.proxy);
    await gone.end();
    const call = speak(way, `GET http://127.0.0.1:${port}/ HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\n\r\n`);
    assert.equal(await call.closed, "ended");
    assert.match(call.answer(), /^HTTP\/1\.1 502 /);
    const tunnel = speak(way, `CONNECT 127.0.0.1:${port} HTTP/1.1\r\n\r\n`);
    assert.equal(await tunnel.closed, "ended");
    assert.match(tunnel.answer(), /^HTTP\/1\.1 502 /);
    assert.deepEqual(site.seen, []);
  });

  test("answers 400 to what is no proxy request, and 431 to a head past 64 KiB", async (t) => {
    const way = await wayOut(t);
    for (const head of ["GET /page HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", "GET https://127.0.0.1/ HTTP/1.1\r\n\r\n", "nonsense\r\n\r\n", "CONNECT nowhere HTTP/1.1\r\n\r\n"]) {
      const call = speak(way, head);
      assert.equal(await call.closed, "ended");
      assert.match(call.answer(), /^HTTP\/1\.1 400 /, head);
    }
    const long = speak(way, `GET http://127.0.0.1/ HTTP/1.1\r\nX-Long: ${"a".repeat(70_000)}`);
    assert.equal(await long.closed, "ended");
    assert.match(long.answer(), /^HTTP\/1\.1 431 /);
  });

  test("answers 400 to a request whose body's length it cannot tell", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    for (const headers of ["Content-Length: 5\r\nTransfer-Encoding: chunked", "Content-Length: 5\r\nContent-Length: 6", "Content-Length: five", "Content-Length: -5", "Transfer-Encoding: chunked, gzip"]) {
      const call = speak(way, `POST http://127.0.0.1:${site.port}/form HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\n${headers}\r\n\r\nhello`);
      assert.equal(await call.closed, "ended");
      assert.match(call.answer(), /^HTTP\/1\.1 400 /, headers);
    }
    assert.deepEqual(site.seen, []);
  });

  test("shut ends every connection it holds, and each one that arrives after", async (t) => {
    const site = await upstream(t);
    const way = await wayOut(t);
    const held = speak(way, `GET http://127.0.0.1:${site.port}/held HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\n\r\n`);
    await held.until("first\n");
    const tunnel = speak(way, `CONNECT 127.0.0.1:${site.port} HTTP/1.1\r\n\r\n`);
    await tunnel.until("200 Connection Established");
    const idle = speak(way, "");
    await new Promise((resolve) => idle.socket.once("connect", resolve));
    assert.equal(await sooner(held.closed, 200, "open"), "open", "a held answer stays open until the shut");

    way.shut();
    assert.equal(await sooner(held.closed, 2000, "open"), "ended");
    assert.equal(await sooner(tunnel.closed, 2000, "open"), "ended");
    assert.equal(await sooner(idle.closed, 2000, "open"), "ended");

    const seen = site.seen.length;
    const after = speak(way, `GET http://127.0.0.1:${site.port}/after HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\n\r\n`);
    assert.equal(await sooner(after.closed, 2000, "open"), "ended");
    assert.equal(after.answer(), "", "nothing is answered after the shut");
    assert.equal(site.seen.length, seen, "nothing reaches the server after the shut");
    way.shut();
  });

  test("end shuts it and stops it listening, once or twice", async (t) => {
    const site = await upstream(t);
    const before = await tcpListeners();
    const way = await openWayOut();
    assert.equal(await tcpListeners(), before + 1);
    const held = speak(way, `GET http://127.0.0.1:${site.port}/held HTTP/1.1\r\nHost: 127.0.0.1:${site.port}\r\n\r\n`);
    await held.until("first\n");

    way.end();
    await way.end();
    assert.equal(await sooner(held.closed, 2000, "open"), "ended");
    assert.equal(await speak(way, "").closed, "refused");
    assert.equal(await tcpListeners(), before, "its listener is gone");
  });
});
