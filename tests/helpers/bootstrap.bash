# shellcheck shell=bash
# shellcheck disable=SC2153 # TOOL_STUBS, CONVENTIONER and the other globals are
# helpers/doctor.bash's
#
# team-bootstrap*.bats' machine: a fresh machine set up stage by stage, on the machine
# tests/helpers/doctor.bash builds. Every installer is a stub that installs by making the tool's
# version stub answer its pin or min (mark_installed): brew, pacman (behind a sudo stub that runs
# nothing else), npm, the
# curl | bash installers and nvm's, the release archives (curl, sha256sum or shasum, tar), the
# downloads' archives (the same, unzip, and the install of their binary into ~/.local/bin), the
# fork's build (its clone, checkout, make build and install, logged to fork-build.log), the clones
# (git clone of a GitHub URL comes from the test's bare origin of the same name), the no-mistakes
# gate and claude's plugin commands. Nothing reaches this machine's own HOME, package managers or
# GitHub.
# Load it after helpers/common and helpers/doctor, and call bootstrap_machine after sandbox.

# The doctor's machine (doctor_machine) with the installers' stubs, in an account that may
# administer it.
bootstrap_machine() {
  doctor_machine
  export REPO_ROOT
  installers
  account_groups team users wheel admin
}

# The groups id gives the account: <group>... In wheel (Arch) or admin (a Mac) it may administer
# the machine, as bin/lib/own-user reads it; without either (not_an_administrator) it may not.
account_groups() {
  stub_script id <<EOF
case \$* in
  -nG | '-nG '*) echo "$*" ;;
  *) exec /usr/bin/id "\$@" ;;
esac
EOF
}

not_an_administrator() {
  account_groups team users
}

# A stand-in for bin/lib/rootless-docker, which rootless-docker.bats tests: it logs each call to
# $STUB_CALLS/rootless-docker.log, and refuses, saying the file's words, while
# $STUB_FIXTURES/rootless-docker-refusal is there.
stand_in_rootless_docker() {
  local helper=$CODE_CHECKOUT/bin/lib/rootless-docker
  rm -f "${helper:?}"
  ln "$(shared rootless-docker-stand-in <<'EOF'
#!/bin/sh
echo "$*" >>"$STUB_CALLS/rootless-docker.log"
[ ! -e "$STUB_FIXTURES/rootless-docker-refusal" ] ||
  { cat "$STUB_FIXTURES/rootless-docker-refusal" >&2; exit 1; }
EOF
  )" "$helper"
}

# The installers' stubs (see the header).
installers() {
  local origins
  origins=$BATS_TEST_TMPDIR/origin
  stub_command brew pacman npm sudo xcode-select
  stub_reply xcode-select /Library/Developer/CommandLineTools

  # A package manager installs each tool of the lock whose packages it was given, all of them.
  stub_script pacman <<'EOF'
source "$REPO_ROOT/tests/helpers/doctor.bash"
[[ $1 == -S && $2 == --needed && $3 == --noconfirm ]] || { echo "pacman stub: unplanned call: $*" >&2; exit 1; }
installed_from "sudo pacman -S --needed " "${@:4}"
EOF
  # brew lists what it installed (brew-formulae and brew-casks in the fixtures, one "<name>
  # <version>" each), and upgrades only that, as Homebrew does.
  stub_script brew <<'EOF'
source "$REPO_ROOT/tests/helpers/doctor.bash"
kind=formulae
if [[ ${2:-} == --cask ]]; then kind=casks; set -- "$1" "${@:3}"; fi
case $1 in
  list)
    [[ $2 == --versions && $# == 3 ]] || { echo "brew stub: unplanned call: $*" >&2; exit 1; }
    grep -m1 "^$3 " "$STUB_FIXTURES/brew-$kind" 2>/dev/null || exit 1
    exit 0
    ;;
  install) printf '%s 1.0\n' "${@:2}" >>"$STUB_FIXTURES/brew-$kind" ;;
  upgrade)
    for package in "${@:2}"; do
      grep -q "^$package " "$STUB_FIXTURES/brew-formulae" "$STUB_FIXTURES/brew-casks" 2>/dev/null ||
        { echo "Error: $package not installed" >&2; exit 1; }
    done
    ;;
  *) echo "brew stub: unplanned call: $*" >&2; exit 1 ;;
esac
if [[ $kind == casks ]]; then installed_from "brew install --cask " "${@:2}"; exit 0; fi
installed_from "brew install " "${@:2}"
# Homebrew's GNU tools, where bin/lib/platform.sh looks for them.
for package in "${@:2}"; do
  case $package in
    coreutils | findutils | gnu-sed | grep) mkdir -p "$HOMEBREW_PREFIX/opt/$package/libexec/gnubin" ;;
    flock) mkdir -p "$HOMEBREW_PREFIX/opt/flock/bin" ;;
  esac
done
EOF
  stub_script npm <<'EOF'
source "$REPO_ROOT/tests/helpers/doctor.bash"
# An uninstall of a package the machine may not hold (OpenCode 1's) removes nothing here.
[[ $1 == uninstall && $2 == -g ]] && exit 0
[[ $1 == install && $2 == -g ]] || { echo "npm stub: unplanned call: $*" >&2; exit 1; }
installed_from "npm install -g " "$3"
EOF
  # sudo runs pacman and installs what tar or unzip would unpack; it runs nothing else.
  stub_script sudo <<'EOF'
source "$REPO_ROOT/tests/helpers/doctor.bash"
case $1 in
  pacman) exec pacman "${@:2}" ;;
  tar | unzip) mark_installed "${!#}" ;;
esac
EOF

  # curl: the installers' scripts, and nothing for an archive (sha256sum and tar never read it);
  # anything else is the doctor's clock.
  mv "$STUB_FIXTURES/curl.sh" "$STUB_FIXTURES/curl-doctor.sh"
  stub_script curl <<'EOF'
case $* in
  '-fsSL https://claude.ai/install.sh') echo 'source "$REPO_ROOT/tests/helpers/doctor.bash"; mark_installed claude' ;;
  '-fsSL https://bun.sh/install') echo 'source "$REPO_ROOT/tests/helpers/doctor.bash"; mark_installed bun' ;;
  '-fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh')
    cat <<'NVM'
mkdir -p "$NVM_DIR"
cat >"$NVM_DIR/nvm.sh" <<'SH'
nvm() {
  echo "nvm $*" >>"$STUB_CALLS/nvm.log"
  if [[ $1 == install ]]; then source "$REPO_ROOT/tests/helpers/doctor.bash"; mark_installed node; fi
}
SH
NVM
    ;;
  # rustup-init installs rustup and its cargo proxy in ~/.cargo/bin, logging its arguments.
  -fsSLo\ */rustup-init\ https://static.rust-lang.org/rustup/archive/*)
    printf '%s\n' 'echo "rustup-init $*" >>"$STUB_CALLS/rustup-init.log"' 'source "$REPO_ROOT/tests/helpers/doctor.bash"' \
      'mark_installed rustup' 'answer "rustup toolchain list" "no installed toolchains"' \
      'mkdir -p "$HOME/.cargo/bin" && printf "#!/bin/sh\n" >"$HOME/.cargo/bin/cargo" && chmod +x "$HOME/.cargo/bin/cargo"' >"$2" ;;
  -fsSLo\ * | --retry\ 5\ --retry-all-errors\ -fsSLo\ *) ;;
  *) source "$STUB_FIXTURES/curl-doctor.sh" ;;
esac
EOF

  # claude's plugin commands change what it lists, and an interactive claude in a terminal shows
  # the trust dialog Daniel accepts (logged to claude-session.pwd): the root leaves
  # $STUB_FIXTURES/untrusted unless it is listed in $STUB_FIXTURES/declined.
  mv "$STUB_FIXTURES/claude.sh" "$STUB_FIXTURES/claude-doctor.sh"
  stub_script claude <<'EOF'
case $* in
  '')
    [[ -t 0 && -t 1 ]] || { echo "claude stub: an interactive session needs a terminal" >&2; exit 1; }
    echo "$PWD" >>"$STUB_CALLS/claude-session.pwd"
    echo "Do you trust the files in this folder? $PWD"
    if ! grep -qxF "$PWD" "$STUB_FIXTURES/declined" 2>/dev/null; then
      grep -vxF "$PWD" "$STUB_FIXTURES/untrusted" >"$STUB_FIXTURES/untrusted.new" || true
      mv "$STUB_FIXTURES/untrusted.new" "$STUB_FIXTURES/untrusted"
    fi ;;
  'plugin marketplace add '*)
    jq --arg repo "$4" '. + [{name: ($repo | split("/")[1]), source: "github", repo: $repo}]' \
      "$STUB_FIXTURES/marketplaces.json" >"$STUB_FIXTURES/m.json"
    mv "$STUB_FIXTURES/m.json" "$STUB_FIXTURES/marketplaces.json" ;;
  'plugin install '*' --scope user')
    jq --arg id "$3" '. + [{id: $id, scope: "user", enabled: true}]' "$STUB_FIXTURES/plugins.json" >"$STUB_FIXTURES/p.json"
    mv "$STUB_FIXTURES/p.json" "$STUB_FIXTURES/plugins.json" ;;
  'plugin disable '*' --scope user')
    jq --arg id "$3" 'map(if .id == $id then .enabled = false else . end)' "$STUB_FIXTURES/plugins.json" >"$STUB_FIXTURES/p.json"
    mv "$STUB_FIXTURES/p.json" "$STUB_FIXTURES/plugins.json" ;;
  *) source "$STUB_FIXTURES/claude-doctor.sh" ;;
esac
EOF

  # no-mistakes init gives the checkout a gate.
  cat >"$TOOL_ANSWERS/no-mistakes/init.sh" <<'EOF'
echo "$PWD" >>"$STUB_FIXTURES/gates"
echo "$PWD" >>"$STUB_CALLS/no-mistakes-init.log"
EOF

  # no-mistakes daemon restart restarts nothing, and logs the call (never the real daemon's).
  printf '%s\n' 'echo "$*" >>"$STUB_CALLS/no-mistakes-daemon.log"' >"$TOOL_ANSWERS/no-mistakes/daemon_restart.sh"

  # Version stubs that also stand in for what the release archives' commands and the fork's
  # build do: the fork's clone is an empty directory its checkout and make build go along with.
  wrapper git <<EOF
if [[ \${1:-} == clone && \${5:-} == https://github.com/Chan-Software-Services/no-mistakes ]]; then
  echo "\$*" >>"\$STUB_CALLS/fork-build.log"
  mkdir -p "\${!#}" && : >"\${!#}/.fork"
  exit
fi
if [[ \${1:-} == -C && -f \${2:-}/.fork ]]; then
  echo "git \${*:3}" >>"\$STUB_CALLS/fork-build.log"
  exit
fi
if [[ \${1:-} == clone && \${3:-} == https://github.com/* ]]; then
  echo "\$*" >>"\$STUB_CALLS/git-clone.log"
  url=\$3
  "\$real" clone -q "$origins/\${url##*/}" "\${!#}" && "\$real" -C "\${!#}" remote set-url origin "\$url"
  exit
fi
EOF
  # tar unpacks the member it is named, under a top directory it strips or not.
  wrapper tar <<'EOF'
if [[ $1 == -xzf ]]; then member=${!#} && mark_installed "${member##*/}"; exit 0; fi
EOF
  wrapper make <<'EOF'
if [[ $1 == -C && -f $2/.fork ]]; then echo "make ${*:3}" >>"$STUB_CALLS/fork-build.log"; exit 0; fi
EOF
  wrapper install <<'EOF'
if [[ ${!#} == "$HOME/.no-mistakes/bin/no-mistakes" ]]; then
  echo "install $*" >>"$STUB_CALLS/fork-build.log"
  mark_installed no-mistakes
  exit 0
fi
# A download's binary, from the archive tar or unzip left unpacked.
target=${!#}
if [[ $target == "$HOME/.local/bin/"* ]]; then mark_installed "${target##*/}"; exit 0; fi
EOF
  wrapper unzip <<'EOF'
if [[ $1 == -q ]]; then exit 0; fi
EOF
  wrapper sha256sum <<'EOF'
if [[ $1 == -c ]]; then cat >/dev/null; echo "-: OK"; exit 0; fi
EOF
  wrapper shasum <<'EOF'
if [[ " $* " == *" -c "* ]]; then cat >/dev/null; echo "-: OK"; exit 0; fi
EOF
}

# wrapper <command>: the version stub for <command> (tool_stub) first runs the Bash on stdin,
# which may handle the call and exit; $real is the real command.
wrapper() {
  tool_stub "$1"
  cat >"$TOOL_ANSWERS/$1.wrap.sh"
}

# A machine fresh from Daniel's first steps, running <os> (arch or macos): no tool of the lock, no
# team name or team home setting, no lease record or heartbeat, none of the team's Claude config or
# plugins, no project cloned, no secret, no 1Password app or browser, and the Docker daemon not
# reachable.
# The team home is cloned with its dev guard on, and home-pc holds the lease.
fresh() {
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  rm -rf "${HOME:?}/.local/state/agent-team" "${HOME:?}/.config/agent-team/machine" "${HOME:?}/.config/agent-team/home"
  if [[ $1 == macos ]]; then
    on_macos
    "$REPO_ROOT/bin/team-timers" disable >/dev/null
    export SHELL=${SHELL%/*}/zsh
  fi
  tools_at "$1" -
  rm -rf "${HOME:?}/.claude/settings.json" "${HOME:?}/.claude/skills" "${HOME:?}/.no-mistakes" "${CONVENTIONER:?}" "${SITE:?}"
  rm -rf "${CODE_CHECKOUT:?}/servers/node_modules"
  echo '[]' >"$STUB_FIXTURES/plugins.json"
  echo '[]' >"$STUB_FIXTURES/marketplaces.json"
  : >"$STUB_FIXTURES/gates"
  local target
  while IFS= read -r target; do rm -f "$HOME/$target"; done < <(jq -r '.secrets[].target' "$TEAM_HOME/machine/secrets.json")
  rm -f "$TEAM_1PASSWORD_APP" "$TEAM_CHROME"
  printf 'echo %q >&2\nexit 1\n' "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" \
    >"$TOOL_ANSWERS/docker/info_--format_{{.ServerVersion}}_{{.SecurityOptions}}.sh"
  printf '%s\n' "$TEAM_HOME" "$CONVENTIONER" "$SITE" >"$STUB_FIXTURES/untrusted"
}

# Every call an installer stub logged, one per line: what a run that installs nothing leaves empty.
install_calls() {
  local cmd
  # brew list only reads what Homebrew has.
  for cmd in brew pacman npm sudo; do stub_calls "$cmd" | { grep -v '^\["list",' || true; } | sed "s/^/$cmd /"; done
  # The clock line's HEAD and the interview channel line's Discord reads change nothing.
  stub_calls curl | grep -v -e '"-sSI"' -e '"https://discord.com/api/v10/' | sed 's/^/curl /' || true
  stub_calls claude | grep -E '^\["plugin","(marketplace","add|install|disable)"' | sed 's/^/claude /' || true
  cat "$STUB_CALLS"/{git-clone,fork-build,no-mistakes-init,nvm,servers-install,rustup-init}.log 2>/dev/null || true
}

# What a run may change, listed with each file's size and modification time: HOME (the stubs'
# own logs and fixtures aside) and the team home. A directory is listed by its path alone, since
# the files under it say what changed there. teamd's own state is left out: every team lease status
# rewrites its lease probe, that cache of origin's lease, as the doctor's lease line runs, and the
# test's teamd, which exits after its idle seconds, takes its instance lock and logs afresh when the
# next team lease starts it again. So are the logs of the services the fake service managers run,
# where the door says again and again that no teamd answers it: a start or a restart shows in its
# service's MainPID file.
footprint() {
  local state=$HOME/.local/state/agent-team
  find "$HOME" "$TEAM_HOME" -path "$TEAM_HOME/.git" -prune \
    -o -path "$state/probe.json" -prune -o -path "$state/teamd" -prune -o -path "$state/teamd-*.lock" -prune \
    -o -path "$state/door-discord/door-discord.log.*" -prune -o -path "$HOME/.fake-*/*-main.log" -prune \
    -o -type d -printf '%p/\n' -o -printf '%p %s %T@\n' | sort
  git -C "${TEAM_HOME:?}" status --porcelain
}

# The install of no-mistakes: a build of Daniel's fork at the lock's commit, on either OS.
# shellcheck disable=SC2034 # read by the tests
FORK_BUILD='d=$(mktemp -d) && git clone -q -c core.abbrev=7 https://github.com/Chan-Software-Services/no-mistakes "$d" && git -C "$d" checkout -q '$(lock_of no-mistakes .fork.commit)' && make -C "$d" build && mkdir -p ~/.no-mistakes/bin && install -m 755 "$d/bin/no-mistakes" ~/.no-mistakes/bin/no-mistakes && rm -rf "$d"'

# The lines of <stage> in the output, without the prefix, but for the doctor's own user warning that
# the account is an administrator, which bootstrap_machine's is.
stage_lines() {
  # shellcheck disable=SC2154 # bats' run sets output
  sed -n -e "/^$1: doctor: WARN own user: this account is an administrator /d" -e "s/^$1: //p" <<<"$output"
}

# The Arch packages of the lock, in its order.
# shellcheck disable=SC2034 # read by the tests
ARCH_PACKAGES="git jq tmux github-cli rsync docker docker-compose python bash go gcc make unzip"

# run_in_terminal [-<status>] -- <command...>: bats' run in a pseudo-terminal, as Daniel's own.
run_in_terminal() {
  local opts=()
  while [[ $1 == -[0-9]* ]]; do opts+=("$1"); shift; done
  guard_sandbox || return 1
  run "${opts[@]}" python3 -I "$REPO_ROOT/tests/helpers/terminal.py" "$@"
}
