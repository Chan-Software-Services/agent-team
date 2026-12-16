// The OpenCode gate plugin's driver, which tests/opencode-gate.bats and tests/guard-injection.bats
// share: it loads the plugin directory <plugin> through tests/helpers/opencode-host.mjs as OpenCode 2
// does, with <directory> as the session's directory and <project> as its project directory, calls
// its execute.before handlers on one <tool> call with <input> (JSON), and prints "passed" or
// "refused: <the error's message>"; a directory that is no plugin prints "load failed: <why>".
// node opencode-driver.mjs <plugin> <directory> <project> <tool> <input>
import { loadPlugin } from "./opencode-host.mjs";

const [plugin, directory, project, tool, input] = process.argv.slice(2);
let loaded;
try {
  loaded = await loadPlugin(plugin, { directory, projectDirectory: project });
} catch (error) {
  console.log(`load failed: ${error.message}`);
  process.exit(0);
}
try {
  await loaded.call(tool, JSON.parse(input));
  console.log("passed");
} catch (error) {
  console.log(`refused: ${error.message}`);
}
