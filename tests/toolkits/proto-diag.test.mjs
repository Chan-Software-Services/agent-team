// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: helpers/diag.mjs's rounds
// as the product runs them, with no protocol log and no second route.
import { describe, test } from "node:test";
import { closedWhole } from "./helpers/diag.mjs";

describe("DIAG a browser closed whole", () => {
  test("chromium: with the way out and with the route alone, in turns", (t) => closedWhole(t, { engine: "chromium", rounds: 4 }));
  test("webkit: with the way out and with the route alone, in turns", (t) => closedWhole(t, { engine: "webkit", rounds: 40 }));
});
