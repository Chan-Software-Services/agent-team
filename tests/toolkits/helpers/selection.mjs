// What the selection tests (proto-select.test.mjs, proto-send.test.mjs, proto-adapters.test.mjs)
// drive a selection with, on a session of proto.mjs's:
//
//   engines                     the launched engines, by name
//   fixture(t, routes)          a fixture site on 127.0.0.1, { url }: a path of `routes` answered by
//                               its function, or as an HTML page by its string; "/" is the fixture
//                               page; anything else is a 404
//   posted(take)                a route of the fixture's that hands `take` the JSON a page posts it
//   document_(body)             that page's HTML: a solid `background`, and a solid `green` "Save"
//                               button, whose middle is `onSave`, with `body` after it
//   open(proto, url, target)    `proto open`, answered once the window's toolbar is `idle`
//   statusIs(proto, status)     the toolbar once its status line reads `status`
//   pick(proto, point)          "Click" in the toolbar, then a click at `point` (onSave): one
//                               pending item
//   drag(proto, from, to)       the window's mouse dragged from `from` to `to`
//   box(proto, from, to, status)
//                               "Box" in the toolbar, then that drag, answered once the status
//                               line reads `status`, such as "2 items selected"
//   send(proto, items)          "Send", answered with the id of the selection the toolbar names,
//                               of `items`, by default "1 item"
//   sent(proto, items)          that id alone, for a selection sent another way
//   storedNames(proto)          what is under the selections' directory, half collected ones too
//   until(holds, why)           waits until `holds()`, 20 s at most
import assert from "node:assert/strict";
import { readdirSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

// Playwright in a test's own process finds the browsers where the host does (proto.mjs).
if (process.env.PROTO_BROWSERS_PATH) process.env.PLAYWRIGHT_BROWSERS_PATH = process.env.PROTO_BROWSERS_PATH;

export const engines = ["chromium", "firefox", "webkit"];

// A fixture page: a solid background, and a solid "Save" button at 40,40, 120x40.
export const background = [200, 100, 50];
export const green = [0, 128, 0];
export const document_ = (body = "") => `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>fixture</title>
<style>
  html { background: rgb(${background}); }
  body { margin: 0; }
  button { appearance: none; border: 0; border-radius: 0; margin: 0; padding: 0; font: 16px sans-serif; }
  #save { position: absolute; left: 40px; top: 40px; width: 120px; height: 40px; background: rgb(${green}); color: white; }
</style>
<button id="save" class="primary big">Save</button>${body}`;
// The middle of that button, in the page's CSS pixels.
export const onSave = { x: 100, y: 60 };

// The fixture site: a path of `routes` is answered by its function, or as an HTML page by its
// string; "/" is the fixture page; anything else is a 404.
export async function fixture(t, routes = {}) {
  const pages = { "/": document_(), ...routes };
  const server = createServer((request, response) => {
    const route = pages[new URL(request.url, "http://x").pathname];
    if (typeof route === "function") return route(request, response);
    response.writeHead(route === undefined ? 404 : 200, { "content-type": "text/html; charset=utf-8" });
    response.end(route ?? "not found");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return { url: `http://127.0.0.1:${server.address().port}/` };
}

export const posted = (take) => (request, response) => {
  let text = "";
  request.setEncoding("utf8").on("data", (chunk) => (text += chunk));
  request.on("end", () => {
    take(JSON.parse(text));
    response.end();
  });
};

// The toolbar drawn and idle: every control of the target's section enabled.
export const idle = (read) => read.drawn && !read.collapsed && read.controls.Engine && !read.controls.Engine.disabled;

export const open = async (proto, url, target) => {
  const opened = await proto.run(["open", url, "--target", target]);
  assert.equal(opened.status, 0, opened.stderr);
  return proto.toolbarUntil(idle, "the window's toolbar");
};

export const until = async (holds, why) => {
  for (const started = Date.now(); !holds(); await sleep(50)) assert.ok(Date.now() - started < 20_000, `${why} never happened`);
};

// The toolbar once its status line reads `status`.
export const statusIs = (proto, status) => proto.toolbarUntil((read) => read.status === status, `the status ${JSON.stringify(status)}`);

// "Click" in the toolbar, then a click at `point` in the page: one pending item.
export const pick = async (proto, point = onSave) => {
  await proto.toolbar("click", { name: "Click" });
  await proto.pointer("click", point);
  return statusIs(proto, "1 item selected");
};

// A drag across the page from `from` to `to`, as "Box" takes one.
export const drag = (proto, from, to) => proto.pointer("drag", { ...from, toX: to.x, toY: to.y });

// "Box" in the toolbar, then a drag from `from` to `to`, and the toolbar once its status line
// reads `status`.
export const box = async (proto, from, to, status) => {
  await proto.toolbar("click", { name: "Box" });
  await drag(proto, from, to);
  return statusIs(proto, status);
};

// The id of the selection the toolbar says it sent, of `items` ("1 item").
export const sent = async (proto, items = "1 item") => {
  const read = await proto.toolbarUntil((each) => /^Sent selection /.test(each.status ?? ""), "the selection sent");
  const [, id] = read.status.match(new RegExp(`^Sent selection (\\d{8}-\\d{6}-\\d+): ${items}$`)) ?? [];
  assert.ok(id, `the status names the selection sent, of ${items}: ${read.status}`);
  return id;
};

// "Send", and the id of the selection the toolbar says it sent.
export const send = async (proto, items) => {
  await proto.toolbar("click", { name: "Send" });
  return sent(proto, items);
};

// What is under the selections' directory, half collected ones included.
export const storedNames = (proto) => readdirSync(join(proto.dir, "selections")).sort();
