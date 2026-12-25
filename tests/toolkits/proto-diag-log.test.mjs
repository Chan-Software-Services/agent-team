// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: helpers/diag.mjs's rounds
// with Playwright's protocol log and a second route that notes how each request routed reads.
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
  test("chromium: with the way out and with the route alone, in turns", (t) => closedWhole(t, { engine: "chromium", rounds: 4, watch: true, protocolFile }));
  test("webkit: with the way out and with the route alone, in turns", (t) => closedWhole(t, { engine: "webkit", rounds: 40, watch: true, protocolFile }));
});
