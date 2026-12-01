// The app the frontend toolkit's adapter test (proto-vue.test.mjs) runs: a copy of it with the
// packages of servers/node_modules (helpers/vite-app.mjs). Its plugins are Conventioner's: vue()
// and vite-plugin-vue-devtools, which brings vite-plugin-vue-inspector.
//   VUE_FIXTURE_ATTR=1          code-inspector-plugin too, which writes data-insp-path on
//                               elements; its own server, which opens an editor and listens on
//                               every interface, stays closed
//   VUE_FIXTURE_NO_INSPECTOR=1  no vite-plugin-vue-devtools, so no inspector
// A path the file "refused" in the app's directory lists, one a line, is answered 403, as a
// module the dev server cannot give.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import vue from "@vitejs/plugin-vue";
import { codeInspectorPlugin } from "code-inspector-plugin";
import { defineConfig } from "vite";
import vueDevTools from "vite-plugin-vue-devtools";

const refusals = () => ({
  name: "fixture-refusals",
  configureServer(server) {
    server.middlewares.use((request, response, next) => {
      let refused = [];
      try {
        refused = readFileSync(join(server.config.root, "refused"), "utf8").split("\n");
      } catch {
        // No path is refused.
      }
      if (!refused.includes(request.url.split("?")[0])) return next();
      response.statusCode = 403;
      response.end("refused by the fixture");
    });
  },
});

export default defineConfig({
  plugins: [
    refusals(),
    process.env.VUE_FIXTURE_ATTR === "1" && codeInspectorPlugin({ bundler: "vite", server: "close" }),
    vue(),
    process.env.VUE_FIXTURE_NO_INSPECTOR !== "1" && vueDevTools(),
  ],
  clearScreen: false,
  server: { host: "127.0.0.1", strictPort: true, fs: { strict: false } },
});
