// The opencode gate plugin's driver, which tests/opencode-gate.bats and tests/guard-injection.bats
// share: it loads the plugin module at <plugin> as opencode 1 does, calling each export with the
// session's <directory> and <worktree>, calls each hook's tool.execute.before handler on one
// <tool> call with <args> (JSON), and prints "passed" or "refused: <the error's message>".
// node opencode-driver.mjs <plugin> <directory> <worktree> <tool> <args>
const [plugin, directory, worktree, tool, args] = process.argv.slice(2);
const mod = await import(plugin);
const hooks = [];
for (const fn of Object.values(mod)) hooks.push(await fn({ directory, worktree }));
try {
  for (const h of hooks) await h["tool.execute.before"]({ tool, sessionID: "s", callID: "c" }, { args: JSON.parse(args) });
  console.log("passed");
} catch (error) {
  console.log(`refused: ${error.message}`);
}
