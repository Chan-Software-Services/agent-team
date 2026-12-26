// A browser a worker starts stays in the worker's systemd scope, so the team's slice counts and
// limits it. Chromium on Linux asks the user's systemd, over the D-Bus session bus, to move it
// into a scope of its own (app-<name>-<pid>.scope, in app.slice, which has no limit), and the
// environment settings/worker.json gives a session keeps it from reaching that bus.
//
// Each browser Playwright starts here runs in a throwaway scope of this test's, outside the
// team's slice, once with a session's environment, where every one of its processes stays, and
// once without it, where one leaves, so a pass is never a browser that would not have moved.
//
// The walk view's browser is held by the walk view itself, in a unit that has the user manager's
// bus: it runs once, with the bus reachable, and every process stays.
//
// It starts scopes in the live systemd user manager, so it runs only on Linux with
// AGENT_TEAM_LIVE_SYSTEMD=1 set, as CI's toolkits job sets it, and set with no manager or bus
// answering it fails instead of skipping.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot, stubDir } from "./helpers/mcp.mjs";

const skip =
  process.platform !== "linux"
    ? "no systemd on this host: a browser has no scope to leave"
    : process.env.AGENT_TEAM_LIVE_SYSTEMD !== "1" && "it starts scopes in the live systemd user manager, so it runs only with AGENT_TEAM_LIVE_SYSTEMD=1";

const probe = join(stubDir, "browser-scope.mjs");

describe("a worker's session scope", { skip }, () => {
  const bus = `${process.env.XDG_RUNTIME_DIR}/bus`;
  // What the claude daemon hands a session, the user's session bus, and what the session's
  // settings then set over it.
  const daemon = { ...process.env, DBUS_SESSION_BUS_ADDRESS: `unix:path=${bus}` };
  const session = () => ({ ...daemon, ...JSON.parse(readFileSync(join(repoRoot, "settings", "worker.json"), "utf8")).env });

  let scopes = 0;
  // <command> run with <env> in a new scope, as a session's commands run in the session's.
  function inScope(env, command) {
    const unit = `browser-scope-test-${process.pid}-${++scopes}.scope`;
    const output = execFileSync(
      "systemd-run",
      ["--user", "--scope", "--collect", "--quiet", `--unit=${unit}`, "--slice=browserscopetest.slice", "--", ...command],
      { env, encoding: "utf8", timeout: 90_000 },
    );
    return { unit, output };
  }
  function launch(env, ...args) {
    const { unit, output } = inScope(env, [process.execPath, probe, ...args]);
    const { own, processes } = JSON.parse(output);
    assert.ok(own.endsWith(`/${unit}`), `the probe did not run in its scope: ${own}`);
    // The browser, its zygotes and a renderer at least.
    assert.ok(processes.length >= 3, `only ${processes.length} of the browser's processes were seen: ${JSON.stringify(processes)}`);
    return { own, processes };
  }

  for (const channel of ["chromium-headless-shell", "chromium", "chrome"]) {
    test(`holds the browser a worker starts: ${channel}`, () => {
      assert.ok(existsSync(bus), `no D-Bus session bus at ${bus}`);
      // Without the session's environment first: the browser does move on this host.
      const control = launch(daemon, channel, "30000", "until-moved");
      const moved = control.processes.flatMap((entry) => entry.cgroups).filter((cgroup) => cgroup !== control.own);
      assert.ok(moved.some((cgroup) => /\/app-[^/]*\.scope$/.test(cgroup)), `with the bus reachable no process left ${control.own}, so this test cannot see the move`);

      const held = launch(session(), channel, "8000");
      const left = held.processes.filter((entry) => entry.cgroups.some((cgroup) => cgroup !== held.own));
      assert.deepEqual(left, [], `processes left ${held.own}`);
    });
  }

  test("holds the walk view's browser, started with the bus reachable", () => {
    const { own, processes } = launch(daemon, "walk-view", "8000");
    const left = processes.filter((entry) => entry.cgroups.some((cgroup) => cgroup !== own));
    assert.deepEqual(left, [], `processes left ${own}`);
  });

  // team-heavy starts its run's scope from inside the session's, with the session's environment.
  test("still reaches systemd's user manager, by systemctl --user and systemd-run --user", () => {
    const { output } = inScope(session(), ["sh", "-c", "systemctl --user show -p Version && systemd-run --user --scope --collect --quiet -- echo scoped"]);
    assert.match(output, /^Version=.+\nscoped\n$/);
  });
});
