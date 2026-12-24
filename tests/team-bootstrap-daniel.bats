#!/usr/bin/env bats
# shellcheck disable=SC2153 # TOOL_STUBS, CONVENTIONER and the other globals are
# helpers/doctor.bash's
#
# team-bootstrap: a fresh machine set up stage by stage, on the machine tests/helpers/bootstrap.bash
# builds. This file: Daniel's steps, sudo among them, and --home.

load helpers/common
load helpers/doctor
load helpers/bootstrap
load helpers/approver

setup() {
  sandbox
  bootstrap_machine
}

@test "on Arch a step needing sudo is Daniel's without a terminal: one line naming it, exit 1, nothing tried" {
  fresh arch
  run_bin -1 team-bootstrap --name laptop
  assert_equal "$(tail -n1 <<<"$output")" "packages: Daniel: in your own terminal run $CODE_CHECKOUT/bin/team-bootstrap --stage packages, which runs pacman -S --needed $ARCH_PACKAGES with sudo and asks for your password; then team-bootstrap again"
  assert_equal "$(install_calls)" ""

  # Once Daniel has run it, the tools stage installs what needs no sudo and stops the same way
  # at what does: treehouse goes to /usr/local/bin, and op is 1Password's zip.
  # shellcheck disable=SC2086 # the list splits into packages
  installed_from "sudo pacman -S --needed " $ARCH_PACKAGES
  run_bin -1 team-bootstrap
  assert_equal "$(tail -n1 <<<"$output")" "tools: Daniel: in your own terminal run $CODE_CHECKOUT/bin/team-bootstrap --stage tools, which installs treehouse op with sudo and asks for your password; then team-bootstrap again"
  # Five installs, and OpenCode's move runs npm twice: the uninstall of OpenCode 1's package, then
  # its install.
  assert_equal "$(stub_calls npm | wc -l)" 6
  assert_contains "$output" "tools: running: $FORK_BUILD"
  # MongoDB's Database Tools go to ~/.local/bin, with no sudo.
  assert_contains "$output" "tools: running: $(download_fix mongodump linux-amd64 'sha256sum -c -' tar)"
  assert_contains "$output" "tools: running: $(download_fix mongorestore linux-amd64 'sha256sum -c -' tar)"
  assert_contains "$output" "tools: running: $(download_fix mongoimport linux-amd64 'sha256sum -c -' tar)"
  assert_equal "$(stub_calls sudo)" ""
  [[ $output != *projects:* ]]
}

@test "on a fresh Arch without jq or Python the preflight asks for them first, before anything needs jq" {
  fresh arch
  local bin=$BATS_TEST_TMPDIR/without-jq dir dirs
  mkdir -p "$bin"
  IFS=: read -ra dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [[ -d $dir ]] && ln -s "$dir"/* "$bin/" 2>/dev/null || true
  done
  rm -f "$bin/jq" "$bin"/python3* "$bin/uname"
  # The sandbox's uname logs its calls with jq; this one only answers.
  printf '#!/bin/sh\necho Linux\n' >"$bin/uname"
  chmod +x "$bin/uname"
  PATH=$bin run_bin -1 team-bootstrap --name laptop
  assert_equal "$output" "preflight: Arch Linux
preflight: Daniel: in your own terminal run $CODE_CHECKOUT/bin/team-bootstrap --stage preflight, which runs pacman -S --needed jq python with sudo and asks for your password; then team-bootstrap again"
  assert_equal "$(install_calls)" ""
}

@test "on a fresh Mac without jq or Python the preflight installs them with brew, Python as the lock's formula" {
  fresh macos
  local bin=$BATS_TEST_TMPDIR/without-jq dir dirs formula
  mkdir -p "$bin"
  IFS=: read -ra dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [[ -d $dir ]] && ln -s "$dir"/* "$bin/" 2>/dev/null || true
  done
  rm -f "$bin/jq" "$bin"/python3* "$bin/uname" "$bin/xcode-select"
  # The sandbox's stubs log their calls with jq; these only answer.
  printf '#!/bin/sh\necho Darwin\n' >"$bin/uname"
  printf '#!/bin/sh\necho /Library/Developer/CommandLineTools\n' >"$bin/xcode-select"
  chmod +x "$bin/uname" "$bin/xcode-select"
  formula=$(jq -r '.tools[] | select(.name == "python") | .source.macos | ltrimstr("brew install ")' "$LOCK")
  PATH=$bin run_bin -1 team-bootstrap --name laptop --dry-run
  assert_equal "$(head -n2 <<<"$output")" "preflight: macOS
preflight: would run: brew install jq $formula"
  assert_equal "$(install_calls)" ""
}

@test "in Daniel's own terminal the sudo steps run, sudo asking for the password" {
  fresh arch
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap" --name laptop
  assert_contains "$output" "packages: running: sudo pacman -S --needed --noconfirm $ARCH_PACKAGES"
  assert_equal "$(stub_calls sudo | jq -r '.[0]' | uniq | paste -sd ' ' -)" "pacman mkdir tar unzip groupadd chgrp chmod"
  assert_equal "$(stub_calls sudo | jq -c 'select(.[0] == "tar") | .[3:]')" '["-C","/usr/local/bin","treehouse"]'
  # Every tool line passes now; what is left is Daniel's own.
  assert_contains "$output" "check: summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
  [[ $output != *"FAIL tool "* ]]
  # With no ~/agent-team-records there is nothing to name yet: the doctor's team home line says to
  # clone it.
  [[ $output != *"team home: name"* ]]
  assert_contains "$output" "check: Daniel 1: docker: Daniel runs sudo systemctl enable --now docker.service ("
}

@test "each of Daniel's steps stops the run where it falls, with one line, without trying it" {
  # The Xcode tools, before anything else (the doctor is not even asked).
  fresh macos
  stub_reply xcode-select "xcode-select: error: unable to get active developer directory" 2
  : >"$STUB_CALLS/claude.log"
  run_bin -1 team-bootstrap --name laptop
  assert_equal "$output" "preflight: macOS
preflight: Daniel: install the Xcode Command Line Tools: run xcode-select --install and accept its dialog; then team-bootstrap again"
  assert_equal "$(stub_calls claude)" ""

  # Homebrew, where no brew is on PATH.
  stub_reply xcode-select /Library/Developer/CommandLineTools
  rm "$BATS_TEST_TMPDIR/stubs/brew"
  if ! command -v brew >/dev/null; then
    run_bin -1 team-bootstrap --name laptop
    assert_equal "$(tail -n1 <<<"$output")" "preflight: Daniel: install Homebrew as https://brew.sh says (it asks for your admin password), add the brew shellenv line it prints to ~/.zprofile, open a new terminal, then team-bootstrap again"
  fi
  stub_command brew

  # The machine's name.
  run_bin -1 team-bootstrap
  assert_equal "$(tail -n1 <<<"$output")" "machine: Daniel: name this machine for the team (laptop, home-pc: never the hostname), then run team-bootstrap --name <name>"
  assert_equal "$(install_calls)" ""

  # The GitHub login the clones need; the stages before it still run.
  stub_script gh <<'EOF2'
exit 1
EOF2
  run_bin -1 team-bootstrap --name laptop
  assert_equal "$(tail -n1 <<<"$output")" "projects: Daniel: sign gh in to GitHub, which the clones need: gh auth login --hostname github.com --git-protocol https --web, then gh auth setup-git; then team-bootstrap again"
  assert_contains "$output" "tools: running: "
  [[ ! -e $STUB_CALLS/git-clone.log ]]

  # A folder in a project's way.
  stub_script gh <<'EOF2'
echo "  - Token: gho_fakefakefakefake"
EOF2
  mkdir -p "$CONVENTIONER"
  run_bin -1 team-bootstrap
  assert_equal "$(tail -n1 <<<"$output")" "projects: Daniel: move it aside, then git clone https://github.com/Chan-Software-Services/Conventioner.git ~/projects/Conventioner (~/projects/Conventioner is not a git checkout)"
  [[ ! -e $STUB_CALLS/git-clone.log ]]
}

@test "an untrusted team home, where the coordinator starts, is one of Daniel's steps, and the only one" {
  tools_at arch
  echo "$TEAM_HOME" >"$STUB_FIXTURES/untrusted"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: trust team home: Daniel runs claude once in $TEAM_HOME and accepts the trust dialog (claude --bg in $TEAM_HOME says Workspace not trusted)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
  # Every project root was probed too, and trusted.
  assert_equal "$(cat "$STUB_CALLS/claude-bg.pwd")" "$TEAM_HOME
$CONVENTIONER
$SITE"
}

@test "a new Docker veth getting an IPv6 link-local address is Daniel's sysctl step, right after Docker's, and leaves the machine set up" {
  tools_at arch
  veth_addr_gen_mode 0
  run_bin -0 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: docker veth: Daniel runs echo 'net.ipv6.conf.default.addr_gen_mode = 1' | sudo tee /etc/sysctl.d/90-docker-no-ll6.conf, then sudo sysctl --system (net.ipv6.conf.default.addr_gen_mode is 0, so each new Docker veth gets an IPv6 link-local address, and Chromium beside a container that starts or stops can fail with net::ERR_NETWORK_CHANGED)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: set up, and this machine holds the lease"
  # After the daemon's own step, which the sysctl is no use without.
  printf '%s\n' 'echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2' \
    'exit 1' >"$TOOL_ANSWERS/docker/info_--format_{{.ServerVersion}}_{{.SecurityOptions}}.sh"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel' | cut -d: -f1-2)" "Daniel 1: docker
Daniel 2: docker veth"
}

@test "the dev guard and the records guard, off, are Daniel's steps, in that order" {
  tools_at arch
  git -C "${CODE_CHECKOUT:?}" config --unset core.hooksPath
  git -C "${TEAM_HOME:?}" config --unset core.hooksPath
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: git hooks: Daniel runs git -C $CODE_CHECKOUT config core.hooksPath bin/hooks/git (core.hooksPath is unset, so git runs none of bin/hooks/git)
Daniel 2: records hooks: Daniel runs git -C $TEAM_HOME config core.hooksPath $CODE_CHECKOUT/bin/hooks/records-git (the team home's core.hooksPath is unset, so git runs no data check on its commits)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
}

@test "two or more untrusted roots are one of Daniel's steps: the trust stage in their own terminal (report F2)" {
  tools_at arch
  printf '%s\n' "$TEAM_HOME" "$CONVENTIONER" >"$STUB_FIXTURES/untrusted"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: trust: in your own terminal run $CODE_CHECKOUT/bin/team-bootstrap --stage trust, which starts claude in each untrusted root in turn for you to accept its trust dialog (trust team home, trust conventioner)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
}

@test "the trust stage refuses unless stdin and stdout are a terminal, before the doctor runs" {
  tools_at arch
  printf '%s\n' "$TEAM_HOME" "$CONVENTIONER" >"$STUB_FIXTURES/untrusted"
  : >"$STUB_CALLS/claude.log"
  run_bin -1 team-bootstrap --stage trust
  assert_equal "$output" "team-bootstrap: --stage trust runs only in Daniel's own terminal (stdin and stdout a terminal), never in an agent's shell: type $CODE_CHECKOUT/bin/team-bootstrap --stage trust there"
  # stdin a terminal, stdout not.
  run_in_terminal -1 -- bash -c '"$0" --stage trust >"$1"' "$CODE_CHECKOUT/bin/team-bootstrap" "$BATS_TEST_TMPDIR/out"
  assert_contains "$output" "--stage trust runs only in Daniel's own terminal"
  assert_equal "$(stub_calls claude)" ""
  # A dry run only says which roots it would start claude in.
  run_bin -0 team-bootstrap --stage trust --dry-run
  assert_equal "$output" "trust: would start claude in $TEAM_HOME (trust team home) for you to accept its trust dialog
trust: would start claude in ~/projects/Conventioner (trust conventioner) for you to accept its trust dialog"
  [[ ! -e $STUB_CALLS/claude-session.pwd ]]
}

@test "the trust stage starts claude in each untrusted root once, in the doctor's order, and ends done (report F2)" {
  tools_at arch
  printf '%s\n' "$SITE" "$TEAM_HOME" "$CONVENTIONER" >"$STUB_FIXTURES/untrusted"
  run_in_terminal -0 -- "$CODE_CHECKOUT/bin/team-bootstrap" --stage trust
  assert_equal "$(cat "$STUB_CALLS/claude-session.pwd")" "$TEAM_HOME
$CONVENTIONER
$SITE"
  assert_equal "$(stage_lines trust)" "1 of 3: $TEAM_HOME (trust team home): accept Claude Code's trust dialog, then type /exit
trusted: $TEAM_HOME
2 of 3: ~/projects/Conventioner (trust conventioner): accept Claude Code's trust dialog, then type /exit
trusted: ~/projects/Conventioner
3 of 3: ~/projects/site (trust site): accept Claude Code's trust dialog, then type /exit
trusted: ~/projects/site
done: claude trusts the team home and every project root"
  assert_equal "$(tail -n1 <<<"$output")" "trust: done: claude trusts the team home and every project root"
  # Each probe session is removed: the doctor's names, the re-probes after it.
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "--bg") | .[2]' | sort | uniq -c | awk '{ print $1, $2 }')" "2 team-doctor-home-trust
2 team-doctor-trust-conventioner
2 team-doctor-trust-site"

  # With every root trusted it starts no session, terminal or not.
  rm "$STUB_CALLS/claude-session.pwd"
  run_in_terminal -0 -- "$CODE_CHECKOUT/bin/team-bootstrap" --stage trust
  assert_equal "$output" "trust: done: claude trusts the team home and every project root"
  [[ ! -e $STUB_CALLS/claude-session.pwd ]]
}

@test "a root still untrusted after its session is said, the stage goes on, and exits 1" {
  tools_at arch
  printf '%s\n' "$TEAM_HOME" "$CONVENTIONER" "$SITE" >"$STUB_FIXTURES/untrusted"
  echo "$CONVENTIONER" >"$STUB_FIXTURES/declined"
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap" --stage trust
  assert_equal "$(cat "$STUB_CALLS/claude-session.pwd")" "$TEAM_HOME
$CONVENTIONER
$SITE"
  assert_contains "$output" "trust: still not trusted: ~/projects/Conventioner (claude --bg in ~/projects/Conventioner says Workspace not trusted); on to the next"
  assert_contains "$output" "trust: trusted: ~/projects/site"
  assert_equal "$(tail -n1 <<<"$output")" "trust: not done: claude does not trust ~/projects/Conventioner yet; run $CODE_CHECKOUT/bin/team-bootstrap --stage trust again and accept its dialog"
}

@test "a trust line failing otherwise is said with the doctor's fix and left, and no session starts there" {
  tools_at arch
  printf '%s\n' "$TEAM_HOME" >"$STUB_FIXTURES/untrusted"
  echo "$SITE" >"$STUB_FIXTURES/no-session"
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap" --stage trust
  assert_equal "$(cat "$STUB_CALLS/claude-session.pwd")" "$TEAM_HOME"
  assert_equal "$(stage_lines trust | head -n1)" "left: trust site: \`claude --bg\` in ~/projects/site printed no session id (exit 1): Error: something else went wrong; fix: the tool claude and claude login lines"
  assert_contains "$output" "trust: trusted: $TEAM_HOME"
  assert_equal "$(tail -n1 <<<"$output")" "trust: not done: claude does not trust ~/projects/site yet; run $CODE_CHECKOUT/bin/team-bootstrap --stage trust again and accept its dialog"
}

@test "check lists the team home's re-clone as Daniel's first step while its history line fails, ahead of the logins" {
  tools_at arch
  rewrite_origin_dev
  git -C "${TEAM_HOME:?}" fetch -q origin
  stub_script gh <<'EOF2'
exit 1
EOF2
  run_bin -1 team-bootstrap --stage check
  local reason="$TEAM_HOME shares no history with origin's dev, so its history was rewritten since it was cloned (the records rewrite of 2026-10-28, say), and nothing should read or pull it"
  local fix="re-clone it, keeping this one aside, as sops/records-rewrite.md step 10 says: mv $TEAM_HOME $TEAM_HOME.pre-rewrite, a fresh clone of dev with lease added, its records guard, team-bootstrap --stage machine, and the ignored files carried over; never git pull into this clone"
  assert_equal "$(stage_lines check | grep -m1 '^Daniel 1: ')" "Daniel 1: team home history: $fix ($reason)"
  assert_contains "$(stage_lines check | grep '^Daniel 2: ')" "Daniel 2: github login: "
  assert_contains "$output" "check: doctor: FAIL team home history: $reason; fix: $fix"
}

@test "check lists a git with no author name or email as Daniel's step, right after the team home's re-clone and ahead of the logins" {
  tools_at arch
  rewrite_origin_dev
  git -C "${TEAM_HOME:?}" fetch -q origin
  git config --global --remove-section user
  stub_script gh <<'EOF2'
exit 1
EOF2
  run_bin -1 team-bootstrap --stage check
  assert_contains "$(stage_lines check | grep -m1 '^Daniel 1: ')" "Daniel 1: team home history: "
  assert_equal "$(stage_lines check | grep '^Daniel 2: ')" "Daniel 2: git identity: git config --global user.name '<your name>' && git config --global user.email '<the address the other machines use>' (git has no author name and email, so the lease, the records and every worker's commit fail)"
  assert_contains "$(stage_lines check | grep '^Daniel 3: ')" "Daniel 3: github login: "
}

@test "--home writes the team home's setting once, relative to HOME, and never over another or for a missing checkout" {
  fresh arch
  # Until ~/agent-team-records is cloned the check stage asks for no setting, which --home would
  # refuse.
  run_bin -1 team-bootstrap --stage check
  [[ $output != *"team home: name"* ]]
  run_bin -1 team-bootstrap --stage machine --name laptop --home agent-team-records
  assert_equal "$output" "machine: named this machine laptop (~/.config/agent-team/machine)
machine: ~/agent-team-records is not a directory: clone the team home there first, then team-bootstrap --home agent-team-records again"
  [[ ! -e $HOME/.config/agent-team/home ]]
  mkdir "$HOME/agent-team-records"
  run_bin -1 team-bootstrap --stage check
  assert_contains "$output" ": team home: name the team home's checkout for this machine: team-bootstrap --home agent-team-records (~/.config/agent-team/home is missing)"
  run_bin -0 team-bootstrap --stage machine --home agent-team-records
  assert_equal "$output" "machine: done: this machine is laptop
machine: named the team home ~/agent-team-records (~/.config/agent-team/home)
machine: done: the team home fetches only dev and lease
machine: running: git -C $TEAM_HOME fetch origin
machine: done: the team home shares history with origin's dev"
  assert_equal "$(cat "$HOME/.config/agent-team/home")" agent-team-records
  # Once written, the same checkout (however named) is done, and another is left unused.
  run_bin -0 team-bootstrap --stage machine --home "$HOME/agent-team-records"
  assert_equal "$(stage_lines machine | sed -n 2p)" "done: ~/.config/agent-team/home names ~/agent-team-records"
  run_bin -0 team-bootstrap --stage machine --home "$(other_spelling "$HOME/agent-team-records")"
  assert_equal "$(stage_lines machine | sed -n 2p)" "done: ~/.config/agent-team/home names ~/agent-team-records"
  mkdir "$HOME/elsewhere"
  run_bin -0 team-bootstrap --stage machine --home elsewhere
  assert_equal "$(stage_lines machine | sed -n 2p)" "done: ~/.config/agent-team/home already names ~/agent-team-records; --home elsewhere is left unused"
  assert_equal "$(cat "$HOME/.config/agent-team/home")" agent-team-records
  # The check stage no longer lists it.
  run_bin -1 team-bootstrap --stage check
  [[ $output != *"team home: name"* ]]
}

@test "the setting --home writes is the team home for the rest of the run when TEAM_HOME is unset" {
  fresh arch
  tools_at arch
  echo laptop >"$HOME/.config/agent-team/machine"
  mv "$TEAM_HOME" "$HOME/agent-team-records"
  unset TEAM_HOME
  run -1 "$CODE_CHECKOUT/bin/team-bootstrap" --home agent-team-records
  assert_contains "$output" "machine: named the team home ~/agent-team-records (~/.config/agent-team/home)"
  assert_contains "$output" "check: doctor: "
  # The stages after it read the doctor on that team home: its projects are cloned.
  assert_equal "$(cat "$STUB_CALLS/git-clone.log")" "clone -q https://github.com/Chan-Software-Services/Conventioner.git $CONVENTIONER
clone -q https://github.com/owner/site.git $SITE"
  assert_contains "$output" "check: doctor: "
  [[ $output != *" team home: "* && $output != *" records: "* && $output != *"FAIL checkout "* ]]
}

@test "with nothing naming the team home, the machine stage stops on Daniel's step to clone and name it" {
  fresh arch
  tools_at arch
  echo laptop >"$HOME/.config/agent-team/machine"
  unset TEAM_HOME
  run -1 "$CODE_CHECKOUT/bin/team-bootstrap"
  assert_equal "$(tail -n1 <<<"$output")" "machine: Daniel: clone the team home, then name it for this machine: git clone --single-branch --branch dev https://github.com/Chan-Software-Services/agent-team-records.git ~/agent-team-records && git -C ~/agent-team-records remote set-branches --add origin lease && git -C ~/agent-team-records config core.hooksPath ~/agent-team/bin/hooks/records-git && team-bootstrap --home agent-team-records"
  [[ ! -e $STUB_CALLS/git-clone.log ]]
  # Once it is cloned, only naming it is left; the check stage says the same.
  mkdir "$HOME/agent-team-records"
  run -1 "$CODE_CHECKOUT/bin/team-bootstrap"
  assert_equal "$(tail -n1 <<<"$output")" "machine: Daniel: name the team home's checkout for this machine: team-bootstrap --home agent-team-records"
  rmdir "$HOME/agent-team-records"
  run -1 "$CODE_CHECKOUT/bin/team-bootstrap" --stage check
  assert_contains "$output" "check: Daniel 1: team home: clone the team home, then name it for this machine: git clone --single-branch --branch dev https://github.com/Chan-Software-Services/agent-team-records.git ~/agent-team-records && git -C ~/agent-team-records remote set-branches --add origin lease && git -C ~/agent-team-records config core.hooksPath ~/agent-team/bin/hooks/records-git && team-bootstrap --home agent-team-records (~/.config/agent-team/home is missing)"
  [[ $output != *"these failed: "*"team home"* ]]
}

# headless: the machine's default target is multi-user.target, a host with no graphical login; the
# fake service managers' systemctl answers every other call.
headless() {
  local script=$STUB_FIXTURES/systemctl.sh rest
  rest=$(<"$script")
  {
    # shellcheck disable=SC2016 # the stub expands it
    echo 'if [[ $* == get-default ]]; then echo multi-user.target; exit 0; fi'
    printf '%s\n' "$rest"
  } >"$script"
}

@test "on a headless host the preflight says there is no graphical login" {
  tools_at arch
  headless
  run_bin -0 team-bootstrap --stage preflight
  assert_equal "$output" "preflight: Arch Linux
preflight: headless: no graphical login
preflight: done: jq, git and Python 3.11 are installed"
}

@test "on a headless host a user who does not linger is Daniel's step, before Docker's" {
  tools_at arch
  headless
  printf '%s\n' 'echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2' \
    'exit 1' >"$TOOL_ANSWERS/docker/info_--format_{{.ServerVersion}}_{{.SecurityOptions}}.sh"
  local user
  user=$(id -un)
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel' | cut -d: -f1-2)" "Daniel 1: linger
Daniel 2: docker"
  assert_contains "$(stage_lines check)" "Daniel 1: linger: Daniel: sudo loginctl enable-linger $user ($user does not linger, so teamd, the Discord door and the heartbeat stop when the last login ends and do not start at boot)"
}

@test "on a headless host the secrets step signs op in from the SSH session, with no 1Password app" {
  tools_at arch
  headless
  rm "$HOME/.claude/channels/discord/access.json" "$TEAM_1PASSWORD_APP"
  mkdir -p "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger"
  touch "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger/$(id -un)"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: in your own terminal (your SSH session), not through an agent: eval \$(op signin) (the first time, op account add), then $CODE_CHECKOUT/bin/team-secrets restore (discord-access-json: missing)"
}

@test "on a headless host an account that may not administer the machine gets the secrets through Daniel's approver" {
  tools_at arch
  headless
  not_an_administrator
  rm "$HOME/.claude/channels/discord/access.json" "$TEAM_1PASSWORD_APP"
  mkdir -p "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger"
  touch "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger/$(id -un)"
  local restore="$CODE_CHECKOUT/bin/team-secrets restore (discord-access-json: missing)"

  # With no place for the approver, the secrets step names who makes it, once.
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: Daniel's 1Password approver has no place on this machine, which an administrator makes: sops/own-user.md, \"Make the way for 1Password\"; then $restore"

  approvers_place
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: with team-op-approve waiting in Daniel's own account (sops/own-user.md, \"1Password on a headless host\"), in your own terminal, not through an agent: $restore, and Daniel says yes there"
}

@test "on a headless host with no secret to restore, a missing approver's place is still Daniel's step" {
  tools_at arch
  headless
  not_an_administrator
  mkdir -p "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger"
  touch "$TEAM_SYSTEM_ROOT/var/lib/systemd/linger/$(id -un)"
  run_bin team-bootstrap --stage check
  assert_contains "$(stage_lines check)" "1password: Daniel: make it in their own account, as that step says (Daniel's 1Password approver has no place on this machine, which an administrator makes: sops/own-user.md, \"Make the way for 1Password\")"
}

# The step the bootstrap prints for <command> at <stage>, in an account that may not administer the
# machine: admin_line <stage> <command>
admin_line() {
  echo "$1: Daniel: in an account that may administer this machine, run $2; then team-bootstrap again"
}

# The lock's command for op on Arch, which needs sudo.
op_fix() {
  lock_of op .source.arch
}

# A PATH like this one but with no jq and no python3, in $BATS_TEST_TMPDIR/without-jq.
path_without_jq() {
  local path=$BATS_TEST_TMPDIR/without-jq dir dirs
  mkdir -p "$path"
  IFS=: read -ra dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [[ -d $dir ]] && ln -s "$dir"/* "$path/" 2>/dev/null || true
  done
  rm -f "$path/jq" "$path"/python3*
  echo "$path"
}

@test "on Arch in an account with no administrator right the preflight prints pacman's command and stops, in a terminal too" {
  fresh arch
  not_an_administrator
  local path line
  path=$(path_without_jq)
  line=$(admin_line preflight "sudo pacman -S --needed --noconfirm jq python")
  PATH=$path run_bin -1 team-bootstrap --name laptop
  assert_equal "$output" "preflight: Arch Linux
$line"
  # env sets the bootstrap's PATH alone: the terminal itself needs python3.
  run_in_terminal -1 -- env PATH="$path" "$CODE_CHECKOUT/bin/team-bootstrap" --name laptop
  assert_contains "$output" "$line"
  assert_equal "$(install_calls)" ""
}

@test "on a Mac in an account with no administrator right the preflight prints brew's command and stops, in a terminal too" {
  fresh macos
  not_an_administrator
  local path line formula
  path=$(path_without_jq)
  formula=$(lock_of python '.source.macos | ltrimstr("brew install ")')
  line=$(admin_line preflight "brew install jq $formula")
  PATH=$path run_bin -1 team-bootstrap --name laptop
  assert_equal "$output" "preflight: macOS
$line"
  run_in_terminal -1 -- env PATH="$path" "$CODE_CHECKOUT/bin/team-bootstrap" --name laptop
  assert_contains "$output" "$line"
  assert_equal "$(install_calls)" ""
}

@test "on Arch in an account with no administrator right the packages and tools stages print each command and stop, and the run goes on once they ran" {
  fresh arch
  not_an_administrator
  local line
  line=$(admin_line packages "sudo pacman -S --needed --noconfirm $ARCH_PACKAGES")
  run_bin -1 team-bootstrap --name laptop
  assert_equal "$(tail -n1 <<<"$output")" "$line"
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap"
  assert_contains "$output" "$line"
  # A dry run says the same.
  run_bin team-bootstrap --stage packages --dry-run
  assert_equal "$output" "$line"
  assert_equal "$(install_calls)" ""

  # Once an administrator ran it, the tools stage installs what needs none, then prints treehouse's
  # and op's commands, each whole on its own line, after a rootless Docker that refuses too.
  stand_in_rootless_docker
  echo "rootless-docker: a refusal" >"$STUB_FIXTURES/rootless-docker-refusal"
  # shellcheck disable=SC2086 # the list splits into packages
  installed_from "sudo pacman -S --needed " $ARCH_PACKAGES
  local treehouse
  run_bin -1 team-bootstrap
  assert_equal "$(tail -n1 <<<"$output")" "$(admin_line tools "$(op_fix)")"
  treehouse=$(tail -n2 <<<"$output" | head -n1)
  assert_contains "$treehouse" "tools: Daniel: in an account that may administer this machine, run f=\$(mktemp) && curl"
  assert_contains "$treehouse" "sudo tar -xzf \"\$f\" -C /usr/local/bin treehouse && rm -f \"\$f\"; then team-bootstrap again"
  assert_contains "$output" "tools: running: $FORK_BUILD"
  assert_contains "$output" "tools: running: $(download_fix mongodump linux-amd64 'sha256sum -c -' tar)"
  assert_contains "$(cat "$HOME/.bashrc")" 'export PATH="$HOME/.local/bin:$PATH" # team-bootstrap'
  # The run stops there, as at any step of Daniel's; the stages that need no administrator run.
  [[ $output != *"projects: "* ]]
  local stage
  for stage in projects config; do
    run_bin team-bootstrap --stage "$stage"
    assert_contains "$output" "$stage: "
    [[ $output != *"Daniel: in an account"* ]]
  done
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap" --stage tools
  assert_contains "$output" "$(admin_line tools "$(op_fix)")"
  assert_equal "$(stub_calls sudo)" ""

  mark_installed treehouse
  mark_installed op
  rm "$STUB_FIXTURES/rootless-docker-refusal"
  run_bin team-bootstrap
  [[ $output != *"Daniel: in an account"* ]]
  assert_contains "$output" "tools: running: "
  assert_equal "$(tail -n1 "$STUB_CALLS/rootless-docker.log")" "install"
  assert_contains "$output" "check: "
  assert_equal "$(stub_calls sudo)" ""
}

@test "on a Mac in an account with no administrator right the packages stage prints each brew command on a line of its own and stops, and the run goes on once they ran" {
  fresh macos
  not_an_administrator
  # An old git from Homebrew makes a command of its own, to upgrade it.
  answer "git --version" "git version 2.30.0"
  echo "git 2.30.0" >"$STUB_FIXTURES/brew-formulae"
  run_bin -1 team-bootstrap --name laptop
  local install lines
  lines=$(grep '^packages: ' <<<"$output")
  install=$(head -n1 <<<"$lines")
  assert_contains "$install" "packages: Daniel: in an account that may administer this machine, run brew install 1password-cli"
  assert_equal "$(tail -n +2 <<<"$lines")" "$(admin_line packages "brew upgrade git")
$(admin_line packages "brew install --cask docker-desktop")"
  run_in_terminal -1 -- "$CODE_CHECKOUT/bin/team-bootstrap"
  assert_contains "$output" "$(admin_line packages "brew upgrade git")"
  assert_equal "$(install_calls)" ""

  # Once an administrator ran them, the tools stage asks nothing of one on a Mac.
  install=${install#*, run brew install }
  # shellcheck disable=SC2086 # the list splits into formulae
  installed_from "brew install " ${install%; then team-bootstrap again}
  installed_from "brew install --cask " docker-desktop
  answer "git --version" "git version 2.50.0"
  run_bin team-bootstrap
  [[ $output != *"Daniel: in an account"* ]]
  assert_contains "$output" "tools: running: $FORK_BUILD"
  assert_contains "$output" "check: "
  assert_equal "$(install_calls | grep -E '^(brew|sudo) ')" ""
}

@test "the 1Password CLI's command on Arch downloads to a file of its own, which it removes" {
  fresh arch
  local tmp=$BATS_TEST_TMPDIR/op-tmp
  mkdir -p "$tmp"
  TMPDIR=$tmp bash -c "$(op_fix)"
  assert_contains "$(stub_calls curl)" "$tmp/"
  assert_contains "$(stub_calls sudo)" "$tmp/"
  assert_equal "$(ls -A "$tmp")" ""
}

@test "on a Mac in an account with no administrator right the Xcode tools and Homebrew are installed in an administrator's" {
  fresh macos
  not_an_administrator
  stub_reply xcode-select "xcode-select: error: unable to get active developer directory" 2
  run_bin -1 team-bootstrap --name laptop
  assert_equal "$output" "preflight: macOS
preflight: Daniel: install the Xcode Command Line Tools in an account that may administer this machine: run xcode-select --install and accept its dialog; then team-bootstrap again"

  # Homebrew, where no brew is on PATH.
  stub_reply xcode-select /Library/Developer/CommandLineTools
  rm "$BATS_TEST_TMPDIR/stubs/brew"
  if ! command -v brew >/dev/null; then
    run_bin -1 team-bootstrap --name laptop
    assert_equal "$(tail -n1 <<<"$output")" "preflight: Daniel: install Homebrew in an account that may administer this machine, as https://brew.sh says; then in this account add the brew shellenv line it prints to ~/.zprofile, open a new terminal, then team-bootstrap again"
    # A dry run goes on past a step of Daniel's, and still names the one step.
    run_bin team-bootstrap --dry-run --name laptop --stage preflight
    assert_equal "$(grep -c 'install Homebrew' <<<"$output")" 1
  fi
}

@test "in an account with no administrator right the tools stage prints its commands for one even when it stops earlier" {
  fresh arch
  not_an_administrator
  # shellcheck disable=SC2086 # the list splits into packages
  installed_from "sudo pacman -S --needed " $ARCH_PACKAGES
  local line
  line=$(admin_line tools "$(op_fix)")
  # A step of Daniel's: a shell the bootstrap does not know.
  SHELL=/usr/bin/fish run_bin -1 team-bootstrap --stage tools
  assert_contains "$output" "tools: Daniel: put ~/.local/bin on PATH"
  assert_equal "$(tail -n1 <<<"$output")" "$line"
  # An install that fails.
  fresh arch
  # shellcheck disable=SC2086 # the list splits into packages
  installed_from "sudo pacman -S --needed " $ARCH_PACKAGES
  stub_script curl <<<'exit 22'
  run_bin -1 team-bootstrap --stage tools
  assert_contains "$output" "tools: failed (exit "
  assert_equal "$(tail -n1 <<<"$output")" "$line"
}

@test "the Bootstrap workflow's Arch drill plays Daniel in an account that may administer its machine" {
  fresh arch
  local groups
  groups=$(sed -n 's/.*useradd -m -G \([a-z,]*\) daniel .*/\1/p' "$REPO_ROOT/.github/workflows/bootstrap.yml")
  # shellcheck disable=SC2086 # the list splits into groups
  account_groups daniel ${groups//,/ }
  run -0 "$REPO_ROOT/bin/lib/own-user" admin
}
