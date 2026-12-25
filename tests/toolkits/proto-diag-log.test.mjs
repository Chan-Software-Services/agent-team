// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: helpers/diag.mjs's rounds
// with Playwright's protocol log, each navigation's address its own, and a second route that
// notes each request routed.
import { join } from "node:path";
import { describe, test } from "node:test";
import { closedWhole } from "./helpers/diag.mjs";
import { tempDir } from "./helpers/mcp.mjs";

// Playwright reads these as it loads, which is at the first launch.
const protocolFile = join(tempDir("diag"), "protocol.log");
process.env.DEBUG = "pw:protocol";
process.env.DEBUG_COLORS = "no";
process.env.DEBUG_FILE = protocolFile;

describe("DIAG a browser closed whole, its protocol logged", () => {
  test("chromium: with the way out", (t) => closedWhole(t, { engine: "chromium", mode: "guarded", rounds: 2, count: true, watch: true, protocolFile }));
  test("webkit: with the way out", (t) => closedWhole(t, { engine: "webkit", mode: "guarded", rounds: 25, count: true, watch: true, protocolFile }));
});
