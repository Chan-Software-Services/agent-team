# SOP: a write-confined session's writes

What holds the writes of a topic, planner or reviewer session's shell, and what does not.
Such a session reads it when a write is refused, by the kernel or by `command-guard`, as its role's "When something is denied" says, and before it runs anything that writes outside its task directory.
`python3 ~/agent-team/bin/lib/confine.py --help` and `~/agent-team/bin/lib/broker_rules.py`'s header are the exact references.

## What holds them

- On Linux with Landlock ABI 3 or more the kernel holds your shell's writes whatever their spelling: it refuses with "Permission denied" any write, create, remove or rename by your commands, and every program they start, outside your write set.
- Your write set is fixed at your launch from `~/agent-team/bin/lib/confine-writes`, one row per place under the comment that says why:
  - a topic session: its task directory, its session and job tmps, the task's `ui/` and Chrome's session state;
  - a planner: its task directory and those of its task's other worktrees, the worktree, its session and job tmps, what `git fetch` and `team-stack` write, the task's `ui/` and Chrome's session state;
  - a reviewer: its task directory, the worktree, its session and job tmps, what `git fetch` and `team-stack` write, and Chrome's session state.
- A worktree your task opens after your launch is outside your set until you are relaunched.
- The file tools are held by the scratch hook, not by the kernel.
- A broker that would write for you outside your confinement runs outside it, so the kernel cannot hold it: `command-guard`'s broker row refuses `systemd-run`, a `systemctl` start, a D-Bus call naming systemd, a Docker run, create or compose run mounting a host path, a `docker volume create` binding one or naming a device, and a `docker cp` to the host, and a topic session's settings deny `docker`, `team-stack` and `systemctl` too.
- Your scripts' ledger events go through a relay: the hook appends `team-post`'s image lines and the walk notes once their writer, kind and task, and an image's thread, hold; every other ledger write is refused.
- On Landlock ABI 2 the kernel holds only your removes and renames, and on macOS or an older kernel nothing but the text guard holds you, so write nowhere else.

## What none of them holds

- A broker asked by a file or a socket rather than by the call's words: a service's mounts in a compose file that `docker compose up` or `team-stack up` starts, a volume made earlier and mounted by its name, and a daemon of the user's reached by its socket that runs a command outside the confinement.
- What a later unconfined program reads from the places you may write: the worktree's `.git` file, which names the git directory, with its config and hooks, that any later git run in the worktree uses, and the remote-tracking refs, which a later caller that does not fetch first takes as the remote's.

## What you do

- Write only inside your write set, and change the worktree's `.git` file and its remote-tracking refs by nothing but `git fetch`.
- A refused write is a `blocked` report, never another way: no broker, no file another program reads, no other command.
  The one exception is an allowed way a hook's refusal names, where your role's "When something is denied" lets you take it; a kernel refusal names none.
