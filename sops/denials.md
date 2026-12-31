# SOP: a denial's standing ways

A builder, a planner or a reviewer reads this when a refusal of one of its Bash calls names no allowed way, as its role's "When something is denied" says, or when a guard timed out on a call of any tool; the ops role and topic sessions never use it.
Each way below is the same act in a form the guards read structurally, which Daniel approved in advance.
It lifts no guard: the redo meets the deny rules and hooks that hold the tool it uses.
It is for a refusal of a call's form, never of its act.
Way 5 alone may run a call again in the form it had, since a refusal with no reason says neither.

## When a standing way applies

All of these hold; for way 5 they are asked of the command as it runs again:

- A permission rule, auto mode's safety check, or a `command-guard`, `scratch-only-edits` or `session-records-guard` refusal refused one of your Bash calls and named no allowed way.
  A refusal that names one is taken as your role already says.
  A kernel refusal is never covered, since it means a write outside your write set.
- For auto mode, its words fault only the call's form (a chain, a heredoc, a `cd`, a compound or quoted command, a path or target it could not resolve), never what the call or the file it writes would do.
  A refusal whose words name data, a secret, a credential, production, the network, oversight, scope, deletion or harm is never covered, since auto mode judged the act and not its shape.
- It is the first refusal of that act: never a redo of a redo.
- Every part of the call was one of the acts the ways below cover: a change to files, a read or search of files, a `git add` or `git commit` on the task's branch, a run of the project's own tests or build, or, for way 5 alone, what else it covers.
- Every file it wrote is in your write set: for a builder the task's worktree, never its `.git`, and its task directory, or, for a lead (a builder with the toolkit `lead`), the task directory alone; for a planner or a reviewer what `~/agent-team/sops/confinement.md` names, the file tools holding to the worktree's `.scratch` and, for a planner, the task directories of its task's other worktrees.
- It read or wrote no guarded path:
  - nothing under `~/.claude/` or `~/.config/`;
  - no path a Read, Edit or Bash deny rule of yours names (a path a Bash rule names is guarded for what writing or reading it does, whatever tool does it);
  - nothing under `~/.no-mistakes/` (the gate's config, repositories and worktrees).
- The refusal's words do not say that it would expose or send data or touch a secret, a credential or production.
  A fixture literal a test needs (a fake credential) is no secret.

A guard that timed out (`[command hook <n>]: timed out; blocking because onFailure is "block"`, or `fence_rules.py gave no answer within <n> seconds` from `team guard fence`) judged nothing, so it is no refusal.
Once your own heavy run has ended, make the same call once more, whatever it is, since the guard then judges it; a second timeout is a `blocked` report.

## The ways

Each is taken once, in this order.

1. A file change: the same content to the same files with the Edit or Write tool, by absolute path, one file per call.
2. A read or search: the Read, Grep or Glob tool, or one plain Bash call per read with absolute paths, no `cd`, and no `;`, `&&` or `||` chain.
3. A commit: `git -C <worktree> add <paths>` and `git -C <worktree> commit -F <message file>`, each a call of its own, after the files are in place.
4. A test or build run: a call of its own, after the files are in place.
5. After a refusal that gives no reason ("Permission to use Bash with command ... has been denied" and nothing more): the same command once more, as a call of its own, without the parts it does not need and without any part a deny rule of yours names, and not at all when what is left still matches one.
   It covers what ways 1 to 4 do not: a call of their acts that had a part a deny rule names, one that starts a browser, a server or a sandbox for the project's own tests, and one that runs `team` scripts your brief or role names, itself or through a script it runs.
   Such a `team` script is covered although its own work reaches the network or changes the task branch's refs; it is never covered when the call, or a script it runs, touches a secret or production, or merges, approves or answers anything.
   A deny rule's refusal gives no reason, even for one path in a chained read, so look first for a path under `/proc`, `~/.config` or `~/.claude` (`~/agent-team/sops/platform-gotchas.md`, "Read nothing under `/proc`"), and run what you leave out no other way.

## What it never covers

A call with any such part, left out or not, stays a `blocked` report, as your role says, but for what way 5 says of a `team` script's own work:

- It starts a container, a session or another agent, or a server, a browser or a sandbox that way 5 does not allow.
- It reaches the network: `curl`, `wget`, `gh`, `git fetch`, `pull` or `push`, an install or a download.
- It changes git's config, refs or history but by `add` and `commit` on the task's branch: `reset`, `rebase`, `checkout -b`, `switch -c`, `branch`, `tag`, `stash`, `worktree`.
- It kills or deletes anything.
- It reads or writes a secret: a key, token or credential file, or an `.env` file but a committed template such as `.env.example`.
- It touches production, or merges, approves or answers anything: a PR, a gate park, a review, an ask or a permission.
- It runs `sudo`, `docker`, `systemctl`, `op` or `claude`, or a `team` script that way 5 does not allow.
- It writes outside your write set.

Past cases none of the ways covers:

- a front end started from an archive with a read of its env files (T422);
- the approval of a gate park, refused as undermining oversight (T474);
- a sandbox started by hand to test its walls (T782);
- a branch whose name a deny rule matched (T672);
- `git reset --hard` (T714), whose way, a fresh branch under a new name, is no standing way.

## What you report

Report `allowed-way` with `what` the refused tool or command (one word), `why` the refusal's source and its words on one line, and `way` `denials.md <n>: <what you did>`, `<n>` the number of the way above.
A redo refused again is a `blocked` report with both refusals, and no further way.
