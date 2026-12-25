// TEMPORARY, for one CI round (T1050), to go before the PR is delivered: helpers/diag.mjs's rounds
// as the product runs them, with no protocol log and no second route.
import { describe, test } from "node:test";
import { closedWhole } from "./helpers/diag.mjs";

describe("DIAG a browser closed whole", () => {
  test("chromium: with the way out", (t) => closedWhole(t, { engine: "chromium", mode: "guarded", rounds: 2 }));
  test("chromium: with the route alone", (t) => closedWhole(t, { engine: "chromium", mode: "plain", rounds: 2 }));
  test("webkit: with the way out", (t) => closedWhole(t, { engine: "webkit", mode: "guarded", rounds: 25 }));
  test("webkit: with the route alone", (t) => closedWhole(t, { engine: "webkit", mode: "plain", rounds: 25 }));
});
