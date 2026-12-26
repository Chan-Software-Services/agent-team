# Set up this machine as a host

You are reading this because Daniel said "set up as host" (or the sentence in `README.md`) in a Claude Code session on this machine.
A **host** is a machine that can run Daniel's agent team: `team-doctor` passes, `team-load-check` passes, and it can take the lease whenever Daniel moves the team here.
Setting one up runs `bin/team-bootstrap` stage by stage, and hands Daniel only the steps that are theirs.
Arch Linux and macOS are supported; anything else stops at stage 1 with the reason.
A host is set up in a **team account**, an OS account of the team's own with no administrator right: `sops/own-user.md` makes it, and this file is followed in it.
On a **headless host** (a Linux server that starts no graphical login, reached over SSH), start at `sops/machine-setup.md`, "A headless host": it has Daniel's first steps there and the forms the desktop steps take.

Every stage is idempotent and `team-doctor` decides what is left, so "set up as host" on a half-set-up machine starts here again and picks up where the last run stopped.

## Talking to Daniel

Daniel stays in this conversation and does only what you cannot.
When the next step is Daniel's, stop and ask for that one step: what to do, where to do it, and what you will do once they say it is done.
Each request names one of four places:

- **In this session**, a command Daniel types with the `!` prefix, which runs it here and puts its output in the conversation: give the exact line, for example `! git -C ~/agent-team config core.hooksPath bin/hooks/git`.
  Use it for a short command that asks nothing and is Daniel's by rule.
- **In their own terminal** (Terminal on macOS, Konsole on an Arch desktop, the SSH session on a headless host; in a team account, a shell of that account): anything that asks for a password or a confirmation, or that must keep values away from an agent: `~/agent-team/bin/team-bootstrap --stage <stage>` when the bootstrap says so (`--stage trust` among them, which starts `claude` in each untrusted root in turn for its trust dialog), `~/agent-team/bin/team-secrets restore`, `claude` in the team home or a project root for its trust dialog when only one is untrusted, and `team-resume --steal`.
  Give the exact command to paste.
- **In Daniel's own account**, since a team account has no administrator right: every command that needs `sudo`, and on macOS the Xcode tools and Homebrew.
  The bootstrap and the doctor print each command, which Daniel reads before running it (`sops/own-user.md`, "What changes for Daniel").
  On a headless host the 1Password approver runs there too (the same file, "1Password on a headless host").
  In an account that may use `sudo`, as an old set-up's is, these go in Daniel's own terminal.
- **In a browser or an app**: a login page, a GUI dialog, an app's settings, a Touch ID prompt: say what to click.

Run everything else yourself.
The rules for what you never touch (secrets, `op`, the lease) are in `sops/machine-setup.md`, "Rules for the agent"; read them before stage 2.

## Stage 1: git, gh and the two checkouts

This stage is the one Daniel's sentence describes, so it may be done before you read this file: get `gh`, sign Daniel in, set git's identity, clone the code and the team home, write `agent-team-records` to `~/.config/agent-team/home`, read this file.
The code (`Chan-Software-Services/agent-team`) is public, but the team home (`Chan-Software-Services/agent-team-records`) is private, so its clone needs the GitHub login first.
Skip each step whose check already passes.

1. **macOS only, Xcode Command Line Tools.** Check: `xcode-select -p` prints a path.
   Otherwise run `xcode-select --install` yourself and ask Daniel to click Install in the dialog it opens and say when it finishes.
   In a team account, ask Daniel to run it in their own account instead.
2. **macOS only, Homebrew.** Check: `brew --version` (or `/opt/homebrew/bin/brew --version` on Apple silicon, `/usr/local/bin/brew` on Intel).
   Otherwise ask Daniel to run, in their own terminal, the install command from https://brew.sh (it asks for their admin password), then the `brew shellenv` line it prints to add Homebrew to `~/.zprofile`.
   In a team account, Daniel installs it in their own account, and the `brew shellenv` line goes into the team account's `~/.zprofile`.
   If your own shell still lacks `brew` afterwards, start each command with `eval "$(/opt/homebrew/bin/brew shellenv)" &&`.
3. **git and gh.** Check: `git --version` and `gh --version`.
   macOS: run `brew install bash git gh` yourself (the team's scripts refuse the Bash 3.2 macOS ships).
   Arch: ask Daniel to run `sudo pacman -S --needed git github-cli` in their own terminal.
   In a team account, either command is run in Daniel's own account.
4. **GitHub login.** Check: `gh auth status` says logged in to github.com.
   Otherwise run `gh auth login --web --git-protocol https --hostname github.com` yourself in the background: it prints a one-time code and https://github.com/login/device, then waits.
   Give Daniel the code and the link to open in a browser, and wait for the command to finish.
   Then run `gh auth setup-git`, so git uses the same login.
5. **The git identity.** Check: `git -C ~ config --get user.name` and `git -C ~ config --get user.email` each print a value.
   Otherwise ask Daniel for the name and address their other machines use, and set each missing one with `git config --global user.name '<name>'` and `git config --global user.email '<address>'`.
   The lease, the records and every worker's commit need them: the doctor's `git identity` line fails without them, and `team-resume` stops on it.
6. **The code checkout.** Check: `git -C ~/agent-team remote get-url origin` prints `https://github.com/Chan-Software-Services/agent-team.git`.
   Otherwise run `git clone https://github.com/Chan-Software-Services/agent-team.git ~/agent-team` (exactly this URL: the doctor checks it).
   When the check passes, look at the history too, after `git -C ~/agent-team fetch -q origin`.
   A branch only behind origin's (no local commits, and a common commit) is yours to bring level: `git -C ~/agent-team merge --ff-only @{u}`.
   A branch with no commit in common with origin's, or with local commits origin's lacks, is Daniel's call: show Daniel the ahead and behind counts (`git -C ~/agent-team rev-list --left-right --count HEAD...@{u}`) and whether `git -C ~/agent-team merge-base HEAD @{u}` finds a common commit, and ask before any reset.
7. **The team home checkout.** Check: `git -C ~/agent-team-records remote get-url origin` prints `https://github.com/Chan-Software-Services/agent-team-records.git`.
   Otherwise run `git clone --single-branch --branch dev https://github.com/Chan-Software-Services/agent-team-records.git ~/agent-team-records`, then `git -C ~/agent-team-records remote set-branches --add origin lease` and `git -C ~/agent-team-records fetch origin` (it needs step 4's login, since the repository is private).
   The team home fetches only `dev` and `lease`: its origin's `wip/*` and `salvage/*` branches are whole project histories, which the scripts reach by URL; the doctor's `team home fetch` line checks it, and the bootstrap's machine stage narrows an older clone.
   Its records guard (`core.hooksPath`) is Daniel's to turn on, at `sops/machine-setup.md`'s stage 7, Daniel's steps, since every team session is denied setting it.
   When the check passes, look at its history: `git -C ~/agent-team-records fetch origin dev` (`dev` alone, since an older clone still fetches every branch), then `git -C ~/agent-team-records merge-base HEAD origin/dev`.
   No common commit means the team home's history was rewritten since this clone, and the re-clone is Daniel's, in their own terminal, by `sops/records-rewrite.md` step 10: stop until it is done, and never pull into the old clone.
   The doctor's `team home history` line checks the same, and the bootstrap's machine stage stops on it.
8. **The team home's setting.** Check: the first line of `~/.config/agent-team/home` is `agent-team-records`.
   Otherwise, when the file is missing, run `mkdir -p ~/.config/agent-team && echo agent-team-records > ~/.config/agent-team/home`: it is how every script, hook and session on this machine finds the team home.
   A file naming another path is Daniel's layout: show Daniel what it names and ask before changing it.

Done when every check that applies passes and you are reading `~/agent-team/SETUP.md`.

## Stages 2 to 8, and 9 on Daniel's word

Follow `sops/machine-setup.md` from stage 2: it runs `team-bootstrap` one stage at a time and lists what each stage hands Daniel.
Stage 2's `team-bootstrap` also gives the team home's git the records login, a login of its own limited to the records repository, once that login's file is on this machine; on a new machine it is not there yet, and the stage says so and goes on.
Stage 7's `team-secrets restore`, in Daniel's own terminal, restores two GitHub logins with the other secrets: the worker login, which the team's sessions push branches and open pull requests with once `bin/lib/worker-login` names it, and the records login, which the team home's git takes when `team-bootstrap --stage machine` runs again after it (`sops/machine-setup.md`, "The worker login").
On a headless host with a team account, that restore is approved with one `yes` to `team-op-approve` in Daniel's own account (`sops/own-user.md`, "1Password on a headless host").
Stage 8 ends it with the doctor and the load check passing and one summary for Daniel in this conversation: ready as a standby, where moving the team here is `team-resume --wait` started here first and, once it says this machine is ready, Daniel saying "hand off" to the coordinator on the machine that holds it, or ready to take the team.
Stage 9 takes the team only when Daniel says it should run here.
