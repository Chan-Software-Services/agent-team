# SOP: a write-confined session's writes

What holds the writes of a topic, planner, reviewer or lead session's shell, and what does not.
Such a session reads it when a write is refused, by the kernel or by `command-guard`, as its role's "When something is denied" says, and before it runs anything that writes outside its task directory.
`python3 ~/agent-team/bin/lib/confine.py --help` and `~/agent-team/bin/lib/broker_rules.py`'s header are the exact references.

## What holds them

- On Linux with Landlock ABI 3 or more the kernel holds your shell's writes whatever their spelling: it refuses with "Permission denied" any write, create, remove or rename by your commands, and every program they start, outside your write set.
- On macOS the kernel holds the same write set by Seatbelt once that Mac's switch is on (the file `~/.config/agent-team/confine/seatbelt-on`, which Daniel makes after the drill has passed there), and it refuses with "Operation not permitted", a mode, owner or time change outside included.
  It lets you write `/dev/fd/<n>`, `/dev/tty`, `/dev/zero` and `/dev/dtracehelper` too.
  It also refuses opening an app and an Apple Event.
  Chrome has no sandbox of its own inside it, since a macOS process cannot enter a second one, so a page that breaks out of Chrome there is held as any of your commands is, by that profile: your write set, and no app opened and no Apple Event; nothing holds its reads or its network.
- Your write set is fixed at your launch from `~/agent-team/bin/lib/confine-writes`, one row per place under the comment that says why:
  - a topic session: its task directory, its session and job tmps, the task's `ui/` and Chrome's session state;
  - a planner: its task directory and those of its task's other worktrees, the worktree, its session and job tmps, its tools' caches, what `team-stack` writes, the task's `ui/` and Chrome's session state;
  - a reviewer: its task directory, the worktree, its session and job tmps, its tools' caches, what `team-stack` writes, and Chrome's session state;
  - a lead (a builder with the toolkit `lead`, on Linux alone): its task directory, its session and job tmps, the shared tool caches (`~/.cargo`, `~/.cache`, `~/.npm`, `~/.local/share/pnpm`), the team's state (`~/.local/state/agent-team`), the task's `ui/` and Chrome's session state.
- A helper's call in a lead's session has a write set of its own, which the lead's guard writes as the call starts: the lead's set, and beside it the worktree and the git directory for a foreground call of a helper that works alone, or the files that helper holds and the directories git ignores for a background call or while another helper works.
  While another helper's call that may write the whole worktree still runs, it is the lead's set alone.
- A planner's and a reviewer's tools (Cargo, npm, pnpm, Go, pip, uv, what reads `XDG_CACHE_HOME`, Node's compile cache, Playwright's transform cache and Puppeteer's browser profiles) keep their caches in a folder of the session's own, `~/.cache/agent-team/sessions/<task>/<session>`, on disk rather than in the session tmp, which is memory where `/tmp` is a tmpfs; it goes with the session tmp, once the task is closed.
- No topic, planner or reviewer session writes in the shared git directory, nor a lead's own calls: not its objects, its remote-tracking refs, its tags, nor the worktree's `FETCH_HEAD`.
- A worktree your task opens after your launch is outside your set until you are relaunched.
- The file tools are held by the scratch hook, and a lead's and its helpers' by the lead's guard, not by the kernel.
- A broker that would write for you outside your confinement runs outside it, so the kernel cannot hold it: `command-guard`'s broker row refuses `systemd-run`, a `systemctl` start, a D-Bus call naming systemd, a Docker run, create or compose run mounting a host path, a `docker volume create` binding one or naming a device, and a `docker cp` to the host, and a topic session's settings deny `docker`, `team-stack` and `systemctl` too.
  In a team account on Linux (`sops/own-user.md`), Docker acts as that account, not as root, and is still outside a session's confinement.
- Your scripts' ledger events go through a relay: the hook appends the walk notes once their writer, kind and task hold; every other ledger write is refused.
- On Landlock ABI 2 the kernel holds only your removes and renames, and on an older kernel, or on macOS with the switch off, nothing but the text guard holds you, so write nowhere else.

## What none of them holds

- A broker asked by a file or a socket rather than by the call's words: a service's mounts in a compose file that `docker compose up` or `team-stack up` starts, a volume made earlier and mounted by its name, and a daemon of the user's reached by its socket that runs a command outside the confinement, as the team's compile server does for a builder: where there is a systemd user manager it is a user unit in no domain, so the `rustc` and proc macros of a compile it takes may remove and rename anywhere the user can, while cargo still runs build scripts in the builder's own domain.
- The worktree's `.git` file, which is in a planner's and a reviewer's write set: the team's scripts never read it to find the git directory, but take it from the repository's `worktrees/<id>/gitdir` record, and a launch, a hand-off, a slot's reuse and a close refuse a worktree whose `.git` file names another.
- A `.git` file changed after such a check and before a session's git, as by a planner or reviewer still busy in the same worktree when a builder starts: `team-worker` stops idle sessions whose work is handed on and waits up to 60 s for a busy one whose work is handed on, and the next check refuses.
- treehouse's pool-wide reads (`treehouse status`) of a leased slot whose `.git` file changed.
- On macOS with the switch on, a command that some other sandbox already holds: a sandbox cannot be entered twice, so it gets no profile of the team's and no notice, though `AGENT_TEAM_CONFINE_WRITES` is set for it as if its writes were held.

## What you do

- Write only inside your write set, and never change the worktree's `.git` file.
- Your launch fetched the base, and a review's brief fetched the head it names when the worktree's repository lacked it, so your own `git fetch` is refused, and is no `blocked` report unless your brief needs a ref it lacks.
  A lead has a helper run it (`~/agent-team/sops/builder-lead.md`).
- Run `git show` or `git log` with `--remerge-diff`, and `git merge-tree --write-tree`, as `~/agent-team/bin/lib/git-tmp-objects <the words after git>`: the objects they make go to a directory in your session's tmp, removed when it ends, not to the shared git directory your confinement refuses.
- A refused write is a `blocked` report, never another way: no broker, no file another program reads, no other command.
  The exceptions are an allowed way a hook's refusal names, where your role's "When something is denied" lets you take it, and a planner's or reviewer's standing way of `~/agent-team/sops/denials.md`; a kernel refusal has neither.
