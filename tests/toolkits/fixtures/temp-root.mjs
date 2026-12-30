// A test file that holds a directory of helpers/mcp.mjs's and then fails or runs until it is
// stopped, for mcp-helper.test.mjs, which runs it with node --test.
import { writeFileSync } from "node:fs";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { tempDir } from "../helpers/mcp.mjs";

test("holds a test directory", async () => {
  tempDir("held");
  if (process.env.TEMP_ROOT_ENDS === "failed") throw new Error("a failed test");
  writeFileSync(process.env.TEMP_ROOT_READY, "");
  await sleep(600_000);
});
