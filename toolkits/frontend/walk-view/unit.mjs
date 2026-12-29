// A view as a transient unit of the user's systemd manager, in agent-team.slice: the walk view's
// and an opened prototype's (servers/look/open.mjs). Linux with a user manager alone.
//
//   hasUserManager(env)      whether that manager answers
//   const unit = userUnit({ name, what, properties, passed, prefix });
//                            `what` is what a failure calls it, `passed` names what the unit gets
//                            of the caller's environment, since the user manager's is not the
//                            caller's, and `prefix` is what its program begins an error line
//                            with, cut from its last words
//   await unit.runs(env)     whether it runs, starting and stopping included
//   await unit.start(env, command, { answer, taken, waitMs })
//                            starts `command`, and gives what `answer()` first gives that is not
//                            null; throws with the unit's last words when it ends before that, or
//                            has not answered in `waitMs`, and then leaves no unit. `taken()`
//                            says in words what runs, when another start took the name first
//   await unit.stop(env)     stops it and waits for its end; false when it did not run
import { execFile } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";

function call(env, program, args) {
  return new Promise((done) => {
    execFile(program, args, { env, timeout: 30_000 }, (error, stdout, stderr) =>
      done({ ok: !error, out: stdout.trim(), err: stderr.trim().split("\n")[0] || error?.message || "" }));
  });
}

const systemctl = (env, ...args) => call(env, "systemctl", ["--user", ...args]);

export async function hasUserManager(env) {
  const kernel = env.TEAM_KERNEL || (process.platform === "linux" ? "Linux" : process.platform);
  return kernel === "Linux" && (await systemctl(env, "show", "-P", "Version")).out !== "";
}

export function userUnit({ name, what, properties, passed, prefix }) {
  const service = `${name}.service`;

  const runs = async (env) => !["", "inactive", "failed"].includes((await systemctl(env, "is-active", service)).out);

  // The last line the unit wrote since `from`, a time in seconds.
  async function lastWords(env, from) {
    const { out } = await call(env, "journalctl", ["--user", "--no-pager", "-o", "cat", `--since=@${from}`, "-n", "1", `_SYSTEMD_USER_UNIT=${service}`]);
    const line = out.split("\n").at(-1);
    return line.startsWith(prefix) ? line.slice(prefix.length) : line;
  }

  async function start(env, command, { answer, taken, waitMs }) {
    const from = Math.floor(Date.now() / 1000);
    const started = await call(env, "systemd-run", [
      "--user", "--collect", "--quiet",
      "--unit", name,
      "--slice", "agent-team.slice",
      ...properties.flatMap((property) => ["-p", property]),
      ...passed.filter((variable) => env[variable] !== undefined).map((variable) => `--setenv=${variable}=${env[variable]}`),
      "--", ...command,
    ]);
    if (!started.ok) {
      const other = (await runs(env)) && (await taken());
      if (other) throw new Error(other);
      throw new Error(`systemd-run could not start ${what}: ${started.err}`);
    }
    const deadline = Date.now() + waitMs;
    let ended = false;
    while (!ended && Date.now() < deadline) {
      const up = await answer();
      if (up) return up;
      ended = !(await runs(env));
      await sleep(100);
    }
    const said = await lastWords(env, from);
    // An ended unit's name may be another start's by now, so only one still running is stopped.
    if (!ended) await systemctl(env, "stop", service);
    const unanswered = `no answer in ${waitMs / 1000} s${said && `; it last said: ${said}`}`;
    throw new Error(`${what} did not start: ${ended ? said || "it ended without a word" : unanswered}`);
  }

  async function stop(env) {
    if (!(await hasUserManager(env)) || !(await runs(env))) return false;
    const stopped = await systemctl(env, "stop", service);
    if (await runs(env)) throw new Error(`could not stop ${name}: ${stopped.err}`);
    return true;
  }

  return { runs, start, stop };
}
