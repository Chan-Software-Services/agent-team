// The way out a guarded context's requests off localhost take (toolkits/frontend/proto/way-out.mjs):
// a proxy on the loopback that can be shut. Spoken to here as a browser speaks to a proxy, over a
// plain socket, against a server of the test's own, with no browser: that it listens on 127.0.0.1
// alone, relays a request given by its whole address and a CONNECT tunnel, answers what it cannot
// relay, ends every connection it holds when it is shut and each one that arrives after, and stops
// listening when it is ended.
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
