// A test host that loads an OpenCode 2 plugin directory as OpenCode 2.5.1 does, shared by
// tests/helpers/opencode-driver.mjs (the plugin's tests and the guard corpus) and
// tests/helpers/fake-opencode.mjs (the doctor's fake OpenCode), so the three cannot drift apart.
// The loader's rules and where each is read from are in the T871 ticket 01 build note.
//
// loadPlugin(dir, { directory, projectDirectory }) resolves to { id, call }, or rejects with an
// error naming why the directory is no plugin: it holds neither server.js nor index.js, or its
// default export is not an object with a string id and a function setup. setup is called with the
// ctx OpenCode 2 gives a plugin, { location: { directory, project: { directory } }, tool: { hook } },
// and awaited; hook("execute.before", fn) collects the handler (another hook name is collected
// nowhere, as no test calls one). call(tool, input) runs the collected handlers in order on one
// event, { tool, input, sessionID, id }, the next seeing what the last set on it, and resolves to
// the event, or rejects with the first handler's throw, which ends that call alone, unrun.
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

export async function loadPlugin(dir, { directory, projectDirectory }) {
  const entry = ["server.js", "index.js"].map((name) => path.join(dir, name)).find((file) => fs.existsSync(file));
  if (!entry) throw new Error(`Plugin entrypoint not found: ${dir} (it holds neither server.js nor index.js)`);
  const exported = (await import(pathToFileURL(entry).href)).default;
  if (!exported || typeof exported.id !== "string" || typeof exported.setup !== "function") {
    throw new Error("Plugin must export a default definition with an id and an effect or setup function.");
  }
  const handlers = [];
  const ctx = {
    location: { directory, project: { directory: projectDirectory } },
    tool: {
      hook: async (name, handler) => {
        if (name === "execute.before") handlers.push(handler);
      },
    },
  };
  await exported.setup(ctx);
  return {
    id: exported.id,
    async call(tool, input) {
      const event = { tool, input, sessionID: "s", id: "c" };
      for (const handler of handlers) await handler(event);
      return event;
    },
  };
}
