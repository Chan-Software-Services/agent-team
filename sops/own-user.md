# SOP: the team account

The team runs in an OS account of its own on each host, the **team account**, never in a person's.
It has no administrator right and no way into another person's home, so what its sessions can reach is what that account holds.
The decision and what it rejected are in `docs/adr/2026-12-23-the-team-runs-in-an-os-account-of-its-own.md`.

This SOP makes the account, moves the team into it, takes the team back if the move fails, and retires the old set-up.
Every step in it is Daniel's, but for those it gives to the set-up session.
In the commands the account is `team`; any other name works, since nothing in the code names it.

## What the account is

- An ordinary account: not in `wheel`, `sudo` or `docker` on Linux, a Standard account on macOS.
- To the team's scripts it is another machine: it has its own machine name (`vps-team`, `laptop-team`), its own checkouts, secrets, services and lease record.
  The team moves into it as between any two machines, by a handoff (`sops/portability.md`).
  Never give it the old set-up's machine name: two set-ups of one name would both take themselves for the lease's holder.
- On Linux it runs a Docker of its own, with no root behind it (`bin/lib/rootless-docker`), since a member of the `docker` group is root's equal.
- `team-doctor`'s `own user` line and `team-load-check --probe`'s `own-user` attempt check it.
- It signs in to Daniel's own GitHub and Claude accounts, each by a sign-in of its own, which can be ended alone.
  On a headless host it never signs in to 1Password: Daniel does, in their own account, and only what they approve crosses over ("1Password on a headless host").

## What changes for Daniel

- The sessions are the team account's, so `claude agents` in Daniel's own account no longer lists them.
  Daniel opens a shell in the team account by SSH and has everything there as before: `claude agents`, `team`, `team-resume`, pinning, the logs.
  That is `ssh team@<host>` from any machine whose key is in the account's `~/.ssh/authorized_keys`.
- Discord and Remote Control work as before.
- A step that needs `sudo`, or Homebrew on a Mac, is run in Daniel's own account: the bootstrap and the doctor print the command.
  Read each before running it, since it comes from the team's account and runs as root.
  Only these kinds are expected: `pacman -S --needed` or `brew install` and `brew upgrade` with package names, the installs of `treehouse` and `op` into `/usr/local/bin`, `loginctl enable-linger`, the doctor's clock, time zone and Docker veth settings, on a Linux host that lacks one the id range or the user-namespace setting that `rootless-docker` names, `gpasswd -d` that takes the account out of the `docker` group, the lead slice's root step (`sops/resources.md`, "The root step"), and what this SOP itself says.
  A package is judged by its name, and one that is not known is asked about.
  A program for `/usr/local/bin` comes from its maker alone: `op` from `https://cache.agilebits.com/`, `treehouse` from `https://github.com/kunchenguid/treehouse/releases/`; where the old set-up has put both there already, no such command is due.
  Run nothing else, and do not take a command for right because the team's own code holds it.
- Run nothing with `sudo` or from Daniel's own account that lies in the team account's home: a file there is the team's to change.
- Never forward an SSH agent into the account (`ForwardAgent no`): while it is forwarded, every program there can use its keys.
- On the Mac the team account must be logged in to its own desktop while the Mac holds the team, beside Daniel's.
  Agent Chrome, UI walks and 1Password's prompts open on that desktop, so switch to it before asking for a production session: a prompt nobody answers in 90 seconds ends it.
  Docker Desktop runs there, and not in Daniel's own account at the same time.

## The VPS

### 1. Make the account

In Daniel's own account on the VPS:

1. `sudo useradd -m -s /bin/bash team`
2. `sudo chmod 700 /home/team && chmod 700 ~`
3. `sudo loginctl enable-linger team`
4. `grep '^team:' /etc/subuid /etc/subgid` prints one line for each file.
   When it prints none, give it 65536 ids that no line of either file holds, such as `sudo usermod --add-subuids 165536-231071 --add-subgids 165536-231071 team` where the only other line is `100000:65536`.
5. `sudo install -d -m 700 -o team -g team /home/team/.ssh`
6. `sudo install -m 600 -o team -g team ~/.ssh/authorized_keys /home/team/.ssh/authorized_keys`
7. `id team` names the group `team` alone, and `sudo -l -U team` says the user is not allowed to run sudo.

On the machine Daniel works from, add to `~/.ssh/config`, with the VPS's own address:

```
Host vps-team
  HostName <the VPS's address>
  User team
  ForwardAgent no
```

Then `ssh vps-team` opens a shell there.
When the server refuses the key, look for an `AllowUsers` line in its SSH configuration, and add `team` to it.

### 2. Make the way for 1Password

In Daniel's own account on the VPS:

1. The place both accounts reach, made again at each boot:
   `echo "d /run/agent-team-op 2750 $USER team -" | sudo tee /etc/tmpfiles.d/agent-team-op.conf`, then `sudo systemd-tmpfiles --create agent-team-op.conf`.
   `ls -ld /run/agent-team-op` shows `drwxr-s---`, Daniel's own account and the group `team`.
2. Daniel's copy of the approver, from GitHub and never from the team account's home:
   `mkdir -p ~/.local/bin && curl -fsSL https://raw.githubusercontent.com/Chan-Software-Services/agent-team/dev/bin/team-op-approve -o ~/.local/bin/team-op-approve.new`, read it whole, then `chmod 755 ~/.local/bin/team-op-approve.new && mv ~/.local/bin/team-op-approve.new ~/.local/bin/team-op-approve`.
   When it later says that it is out of date, fetch it the same way and read `diff ~/.local/bin/team-op-approve ~/.local/bin/team-op-approve.new` before the `mv`.
3. `op whoami` after `eval $(op signin)` names Daniel's account (the first time, `op account add`), then `op signout`.

### 3. Set it up as a host

In the team account's shell (`ssh vps-team`):

1. `tmux new -A -s team`, and everything below inside it.
2. Install Claude Code: `curl -fsSL https://claude.ai/install.sh | bash`, then a new shell, `claude auth login --claudeai`, and open its URL on another machine.
3. `claude`, and send the sentence in `README.md`, "Set up this machine as a host for my agent team".
   That session follows `SETUP.md` and `sops/machine-setup.md` stage by stage, with the machine name `vps-team`.
   Each `sudo` command it prints is run in Daniel's own account.
4. Its secrets step, once Daniel's approver waits ("1Password on a headless host"): `~/agent-team/bin/team-secrets restore`, in a second window of the same `tmux`, and one `yes` to the approver for all the files.
   When a file still fails, `team-secrets restore` offers a paste: that file's content is then typed in the team account, where it is kept anyway.
5. Its last stages: `~/agent-team/bin/team zone set <Daniel's zone>` and the steps of `sops/machine-setup.md`, "The team's resources, once it runs here", as on any headless host.

### 4. Rehearse

The team still runs in the old account, so nothing here is hurried.
Before it, Conventioner's containers must run as the owner of their checkout, a task of that project's own: ask the coordinator whether it has merged.
The set-up session runs these, and each must pass before the move:

1. `~/agent-team/tests/rootless-docker-drill`
2. `~/agent-team/bin/team-doctor`: no FAIL, and `PASS own user`.
   When that line names another person's home, that account closes it: `chmod 700 ~` there.
3. `~/agent-team/bin/team-load-check`
4. `~/agent-team/bin/team-load-check --probe`: each role's `own-user` line is a PASS, not a WARN, and so is the builder's `docker-reach`.
5. In Conventioner's checkout, `scripts/nm-test.sh`, which runs its suites and its browser tests on a stack of its own.

### 5. Move, and try the way back

This is the `handoff` drill (`sops/drills.md`), with the old account as the primary host and the team account as the second machine:

1. In the team account: `~/agent-team/bin/team-resume --wait`, until it says "this machine is ready".
2. On Discord, to the coordinator: "hand off".
3. The team comes up in the team account; do the drill's checks there.
   Beside the drill's own trivial task the coordinator opens one on Conventioner, whose builder runs `team-stack up` and one browser test there, so a real builder is seen to run a whole stack on the account's Docker.
   When it does not, step 4 takes the team back and step 5 waits.
4. Take it back the same way: `team-resume --wait` in the old account, "hand off" on Discord, the drill's checks.
   This is the way back, tried.
5. Move for good: steps 1 to 3 again.

The team is down from "hand off" until the coordinator posts from the other account, once for each of the three moves.

### 6. The trial

The old set-up stays whole for 14 days, with its heartbeat off.
Within them, in the team account, do:

- First the `steal` drill, which tries the way back from a team account that cannot hand off, with the old account as the primary host.
  The two share one network, so its step 3 is "Stop the team account" below, and its step 4 is left out.
  In place of its step 9: "Start the team account again".
  Then the team moves back to the team account by a handoff.
- The `host-reboot` drill.
- The `load-check-ops-prod-write` and `load-check-ops-vercel-read` drills, each with `team-op-approve` waiting ("1Password on a headless host"), one of them after the `host-reboot` drill.
- A restore drill of the `prod-mongo` toolkit, in a production session, since it runs a container.

A drill that fails is told to the coordinator, and the old set-up stays until it passes.

**The way back**, at any time in the trial:

- The team account works well enough to hand off: `~/agent-team/bin/team-resume --wait` in the old account, then "hand off" on Discord.
- It does not: first "Stop the team account", then `~/agent-team/bin/team-resume --steal` in the old account, and type `vps-team`.
  What the team account had not checkpointed waits there, as after any crash (`sops/portability.md`, "A crash").

**Stop the team account**, in Daniel's own account, since a steal stops none of its sessions or stacks by itself, and both accounts share the machine's ports:
`sudo loginctl disable-linger team && sudo systemctl stop user-$(id -u team).slice`.
Nothing of it runs then, after a restart of the machine too, until someone logs in to it.

**Start the team account again**, once the old account holds the team:

1. `sudo loginctl enable-linger team`, in Daniel's own account.
2. In the team account, stop the containers that came back, whose data stays: `docker ps -q | xargs -r docker stop`.
3. Its heartbeat finds the new holder and fences the account; `~/agent-team/bin/team-doctor` there then names what to salvage.

Work done in the team account comes back with the move, since the records and every worktree travel by git.
After 14 days in which nothing but a drill sent the team back, retire the old set-up ("Retire an old set-up").

## The MacBook

The Mac moves after the VPS's trial.
What is said here of a second account's Docker, its keychain over SSH and Homebrew comes from documentation, and no one has tried it: a step that fails stops the move, and the undo below gives the Mac back to the old set-up.

1. In Daniel's own account: `chmod 700 ~`.
2. System Settings, Users & Groups, Add User: a Standard account, account name `team`.
3. System Settings, General, Sharing, Remote Login: on, for `team` among the allowed users.
4. Log in as `team` by fast user switching, and in Terminal there: `chmod 700 ~`.
5. In Daniel's own account: `sudo -l -U team` says the user is not allowed to run sudo; `ssh-copy-id team@localhost`, then `ssh team@localhost` opens a shell with no password.
   For Daniel's other machines: `ssh team@localhost 'cat >>~/.ssh/authorized_keys' <~/.ssh/authorized_keys`, which adds the keys Daniel's own account accepts.
6. Docker: quit Docker Desktop in Daniel's own account, and open it on the team's desktop, with "Start Docker Desktop when you sign in" on there and off in Daniel's.
   When it does not start for the second account, stop here and tell the coordinator.
7. 1Password: open the app on the team's desktop, sign in, and turn on Settings, Developer, "Integrate with 1Password CLI".
   What is typed there is typed in the team account; to keep 1Password off it, leave this out, paste each file at the restore, and start no production session on the Mac.
8. On the team account's desktop, follow "Set it up as a host" from its step 2, with the machine name `laptop-team`; its secrets step is `~/agent-team/bin/team-secrets restore`, approved in the 1Password app.
   Each `brew` command the bootstrap prints is run in Daniel's own account.
9. Claude Code over SSH may say it is not signed in, since macOS locks the login keychain there: `security unlock-keychain` in that shell opens it.
10. Rehearse as on the VPS, but for `tests/rootless-docker-drill`, which is Linux's.
11. Do the `handoff` drill from the VPS's team account to the Mac's and back.

The old set-up on the Mac is retired once that drill has passed; it needs no trial, since the VPS's team account is what the team falls back to.

**The undo**, when a step from 6 on fails: quit Docker Desktop on the team's desktop and turn "Start Docker Desktop when you sign in" off there, open it in Daniel's own account and turn that on again, and run `~/agent-team/bin/team-doctor` there: no FAIL.
If the Mac's team account holds the team by then, hand off to the VPS first.

When a step fails, Daniel chooses: wait for a task that fixes it, or let the Mac stop being a host, as the home PC does below.
In the second case the home PC can stay the second host, in a team account of its own.

After a restart of the Mac, log in to both accounts before the Mac takes the team.

## The home PC

It stops being a host once the MacBook's `handoff` drill has passed: retire its set-up ("Retire an old set-up"), and it stays a client by SSH, Discord and Remote Control.
To make it a host again, follow "The VPS" there, with the machine name `home-pc-team`.
"Make the way for 1Password" is done there only when the PC is a headless host; with a desktop, 1Password is as on the MacBook (its step 7).

## 1Password on a headless host

A headless host has no 1Password app.
Before a restore of the team's secrets there, and before asking for a production session, Daniel does this in their own account on that host, in a terminal outside `tmux`.
The place the approver listens at and Daniel's copy of it are made once, before the first time ("Make the way for 1Password").

1. `eval $(op signin)`
2. `~/.local/bin/team-op-approve`

It waits, shows each request of the team account (what asks, and each reference), and reads nothing until Daniel types `yes`.
The values go to the team account; the password, the Secret Key and the sign-in do not.

- Say yes only right after a launch the coordinator or the assistant announced, or a restore Daniel started, and only to what that needs.
- An answer is due within 75 seconds of the request.
  After one that lapsed, press Enter to see the next.
- It ends after 30 minutes, with Ctrl-C or when the connection drops, and signs out of 1Password as it ends.
- Never sign in to 1Password in the team account on such a host.

With no approver waiting, a production launch, and a restore with a file to fetch, are refused and say what Daniel runs.

A secret that is rotated goes into 1Password from Daniel's own account, and then to the host by a restore: `team-secrets save` is refused there.

On a desktop host nothing of this is needed: the 1Password app's prompt comes up on the team account's desktop.

## Retire an old set-up

In the old account, once its trial has ended:

1. `~/agent-team/bin/team lease status` names another machine, and `~/agent-team/bin/team-doctor` shows no `salvage` line that fails.
   `git worktree list` in each project shows no work Daniel wants to keep.
2. `~/agent-team/bin/team-timers disable`
3. Linux: `systemctl --user disable --now agent-team-teamd agent-team-door-discord`, then `rm ~/.config/systemd/user/agent-team-*.service`.
   macOS: `launchctl bootout gui/$(id -u)/agent-team-teamd`, the same for `agent-team-door-discord`, then `rm ~/Library/LaunchAgents/agent-team*.plist`.
4. Remove each secret file `~/agent-team/bin/team-secrets check` lists, but one Daniel uses for their own work, such as a project's `.env`.
5. Remove `~/.config/agent-team`, `~/.local/state/agent-team`, `~/agent-team-records` and `~/agent-team`, in that order.
6. Remove the project checkouts, the treehouse pools in `~/.treehouse` and `~/.no-mistakes`, unless Daniel uses them.
7. Remove what the team's sessions left elsewhere: their transcripts, the directories in `~/.claude/projects` named after the removed paths; `/tmp/agent-team-*` of this account's; the tool caches in `~/.cache/agent-team/sessions`; and the containers and volumes of the team's stacks (`docker ps -a`, `docker volume ls`), but not a project Daniel runs there.
   On the Mac this needs Docker Desktop in Daniel's own account, so do it while the VPS holds the team, with Docker Desktop quit on the team's desktop, and swap them back after.
8. Look through what starts by itself or is found first in this account, and remove what Daniel does not know: `~/.bashrc`, `~/.bash_profile`, `~/.profile` and `~/.zshrc`; `~/.ssh/authorized_keys` and `~/.ssh/config`; `crontab -l`; `~/.config/systemd/user` or `~/Library/LaunchAgents`; `~/.local/bin`; and `type -a op sudo ssh git curl python3 diff`, which should name only the system's own.
   Then open a new login shell.
9. On a headless host, fetch the approver afresh ("Make the way for 1Password", step 2) and read it whole, since the old set-up's sessions ran in the account that keeps it.
10. Daniel may then change the 1Password password, so that none typed beside the old set-up is still good.
11. Tell the coordinator, so the machine's row in the records' `zone.json` goes.

Daniel's own `gh`, Claude Code and 1Password sign-ins in their account stay as they are.
So does `~/conventioner-backups` there, where it exists: the dumps are Daniel's to keep or delete, and the team account starts with none.

## What it does not hold

- `/tmp`, the process list with its command lines, and the network are shared by every account of a machine.
- A disk mounted open to every account, such as a second system's, is as open to the team account.
- The accounts share the machine's CPU, memory, disk and ports.
- The `own user` line reads groups, the machine's Docker socket and the homes themselves.
  It cannot see a `sudoers` line that names the account, which `sudo -l -U team` shows as the account is made, nor a group that gives root's rights by a way it does not list: put the account in no group but its own.
- What Daniel types or signs in to in a shell or on a desktop of the team account is inside that account, not apart from it.
- A value Daniel approves is the team account's from then on, and any program there may ask the approver: the `yes` is what guards it.
- A command the team account prints for Daniel to run as root is only as safe as Daniel's reading of it.
