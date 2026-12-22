// The pinned playwright-core, loaded from the checkout's servers/node_modules (installed by
// servers/install), and its Chromium, for the self-checks; the toolkit's own loader, so it leans
// on no other toolkit's module.
//
//   serversDir            the code checkout's servers/
//   installerPath         playwright-core's own installer, cli.js
//   chromiumInstall       the line that installs Playwright's Chromium
//   playwright()          playwright-core's exports, loaded on the first call; throws a MediaError
//                         naming servers/install when it is not installed
//   launchChromium()      a headless Chromium; throws a MediaError naming the install line when
//                         Playwright's Chromium is missing
import { createRequire } from "node:module";
import { join } from "node:path";
import { checkoutDir, MediaError } from "./home.mjs";

export const serversDir = join(checkoutDir, "servers");
const packageDir = join(serversDir, "node_modules", "playwright-core");
export const installerPath = join(packageDir, "cli.js");
export const serversInstall = join(serversDir, "install");
export const chromiumInstall = `node ${installerPath} install chromium`;

let loaded;
export function playwright() {
  if (loaded) return loaded;
  try {
    loaded = createRequire(import.meta.url)(packageDir);
  } catch (error) {
    if (error.code !== "MODULE_NOT_FOUND") throw error;
    throw new MediaError(`media: playwright-core is not installed in ${serversDir}; install it with: ${serversInstall}`);
  }
  return loaded;
}

export async function launchChromium() {
  const { chromium } = playwright();
  try {
    return await chromium.launch({ headless: true });
  } catch (error) {
    const reason = String(error.message).split("\n")[0];
    throw new MediaError(`media: Playwright's Chromium does not start (${reason}); install it with: ${chromiumInstall}`);
  }
}
