# A machine as team-doctor sees it, for the tests of the doctor and of what acts on its lines
# (team-bootstrap): load it after helpers/common, and call doctor_machine after sandbox. run_bin
# then runs a copy of bin/ in a code checkout of its own ($CODE_CHECKOUT), whose git config the git
# hooks line reads, never this checkout's. Every tool in bin/lib/tools.lock is then a version stub
# on PATH ($TOOL_STUBS) that answers its version_cmd as the real tool does and hands every other
# call to the real command (or the sandbox's logging stub), so the doctor's own git, jq and date
# keep working while a tool reads as missing or old. A stubbed uname picks the OS: Linux with an
# Arch os-release file, or Darwin with a fake Homebrew prefix. The stubs' own scripts may source
# this file too, for mark_installed.
# shellcheck shell=bash

LOCK=$REPO_ROOT/bin/lib/tools.lock

# What each tool prints for its version_cmd, %s being the version, as the real tool does.
declare -gA FORMAT=(
  [claude]='%s (Claude Code)'
  [node]='v%s'
  [gh-axi]='%s'
  [chrome-devtools-axi]='%s'
  [chrome-devtools-mcp]='%s'
  [lavish-axi]='%s'
  [opencode]='opencode v%s'
  [bun]='%s'
  [treehouse]='v%s'
  [comment-check]='comment-check %s'
  # The real build also names its commit in parentheses after the version, which the pattern
  # skips; a stub at any version leaves it out.
  [no-mistakes]='no-mistakes version v%s 2026-10-31T01:47:41Z'
  # rustup's line in the form of its source, its commit and date placeholders, then its notes on
  # stderr; the cargo tools' lines as the pinned releases print them on home-pc.
  [rustup]=$'rustup %s (0000000000 2026-11-04)\ninfo: This is the version for the rustup toolchain manager, not the rustc compiler.'
  [cargo-nextest]=$'cargo-nextest %s (26ebeda79 2026-11-13)\nrelease: %s\ncommit-hash: 26ebeda79b9ae1d008cf64ddb01984bcaa6e1239'
  [sccache]='sccache %s'
  [cargo-deny]='cargo-deny %s'
  [mongodump]=$'mongodump version: %s\ngit version: 99fd6bc7140e31e0287a9b4ef7e03194d834c7f0\nGo version: go1.27.3'
  [mongorestore]=$'mongorestore version: %s\ngit version: 99fd6bc7140e31e0287a9b4ef7e03194d834c7f0\nGo version: go1.27.3'
  [mongoimport]=$'mongoimport version: %s\ngit version: 99fd6bc7140e31e0287a9b4ef7e03194d834c7f0\nGo version: go1.27.3'
  [shellcheck]=$'ShellCheck - shell script analysis tool\nversion: %s\nlicense: GNU General Public License, version 3\nwebsite: https://www.shellcheck.net'
  [uv]='uv %s (x86_64-unknown-linux-gnu)'
  [uvx]='uvx %s (x86_64-unknown-linux-gnu)'
  [gitleaks]='%s'
  [op]='%s'
  [git]='git version %s'
  [jq]='jq-%s'
  [tmux]='tmux %s'
  [gh]=$'gh version %s (2026-09-30)\nhttps://github.com/cli/cli/releases/tag/v%s'
  [rsync]='rsync  version %s  protocol version 33'
  [docker]='Docker version %s, build a82e528901'
  [docker-compose]='Docker Compose version v%s'
  [python]='Python %s'
  [bash]='GNU bash, version %s(1)-release (x86_64-pc-linux-gnu)'
  [go]='go version go%s linux/amd64'
  [gcc]='gcc (GCC) %s 20260810'
  [make]=$'GNU Make %s\nBuilt for x86_64-pc-linux-gnu'
  [unzip]=$'UnZip %s of 20 April 2009, by Debian. Original by Info-ZIP.\n\nLatest sources and executables are at ftp://ftp.info-zip.org/pub/infozip/ ;'
  [coreutils]='date (GNU coreutils) %s'
  [findutils]='find (GNU findutils) %s'
  [gnu-sed]='sed (GNU sed) %s'
  [grep]='grep (GNU grep) %s'
  [flock]='flock %s'
)

# Set up the doctor's machine (team-doctor*.bats' every test starts here): home-pc holds the lease
# with its heartbeat enabled, every tool answers nothing yet (tools_at gives them versions), the
# team's Claude config and plugins are installed, so are the pinned MCP servers, every secret is in
# place (access.json letting only Daniel's fixture id in #coordinator), the gate's opencode wrapper
# is installed and config.yaml runs the gate on it, as this machine's code checkout says it runs
# (gate_runs_on opencode), two projects are registered and cloned as the bootstrap clones them,
# ~/.config/agent-team/home names the team home, and its core.hooksPath the code's records-git;
# the user manager delegates cpu and memory and the team's slice is installed (team-capacity);
# /tmp is a memory file system a tenth full (tmp_reading); the Go build cache is the sandbox's
# ~/.cache/go-build, absent until a test makes it (TEAM_GO_CACHE), never what the go stub says;
# the hardware clock keeps UTC and this boot's journal shows no step back (timedatectl and
# journalctl stubs);
# zone.json sets Daniel's zone and home-pc's to Asia/Taipei, the zone this machine keeps
# (machine_zone);
# and a reading of the machine's load and one of the model windows were just taken, as a good
# heartbeat run just ended.
doctor_machine() {
  # The whole doctor, until a test names its checks (only_checks).
  unset TEAM_DOCTOR_CHECKS
  export TEAM_GO_CACHE=$HOME/.cache/go-build
  hold_lease home-pc >/dev/null
  fake_service_managers
  # shellcheck disable=SC2153 # sandbox sets TEAM_HOME
  echo "$TEAM_HOME" >"$HOME/.config/agent-team/home"
  # The machine's CPU figures, which the resources line wants set: on these 12 cores a base of 10
  # is full's budget with no figure.
  echo '{"base_cores": 10, "ceiling_cores": 12}' >"$HOME/.config/agent-team/capacity.json"
  # The team home's git ignores UI captures, as its .gitignore says (a record, so excluded here).
  echo 'tasks/*/ui/' >>"$TEAM_HOME/.git/info/exclude"
  # The code checkout, with the dev guard on, as Daniel turns it on.
  export CODE_CHECKOUT
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  # The pinned MCP servers and language servers, installed: servers/install here is a stub that
  # stamps the install as the real one does (its own tests are servers-install.bats) and logs that
  # it ran.
  mkdir -p "$CODE_CHECKOUT/servers/lsp"
  cp "$REPO_ROOT/servers/package.json" "$REPO_ROOT/servers/package-lock.json" "$CODE_CHECKOUT/servers/"
  cp "$REPO_ROOT/servers/lsp/package.json" "$REPO_ROOT/servers/lsp/package-lock.json" "$CODE_CHECKOUT/servers/lsp/"
  cat >"$CODE_CHECKOUT/servers/install" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$dir/node_modules" "$dir/lsp/node_modules"
cat "$dir/package.json" "$dir/package-lock.json" "$dir/lsp/package.json" "$dir/lsp/package-lock.json" |
  sha256sum | cut -d' ' -f1 >"$dir/node_modules/.installed-from"
echo "servers/install $*" >>"$STUB_CALLS/servers-install.log"
EOF
  chmod +x "$CODE_CHECKOUT/servers/install"
  "$CODE_CHECKOUT/servers/install"
  rm "$STUB_CALLS/servers-install.log"
  git init -q "$CODE_CHECKOUT"
  git -C "${CODE_CHECKOUT:?}" config core.hooksPath bin/hooks/git
  # Its first commit, CODE_START, with no file, and every drill passed on it today, so the drills
  # line passes. Made with git's plumbing, as code_commit makes the later ones: the dev guard's
  # pre-commit refuses a commit on main.
  export CODE_START
  CODE_START=$(git -C "${CODE_CHECKOUT:?}" commit-tree -m 'chore: start the code' 4b825dc642cb6eb9a060e54bf8d69288fbee4904)
  git -C "${CODE_CHECKOUT:?}" update-ref HEAD "$CODE_START"
  jq -c --arg at "$(date -u +%FT%TZ)" --arg commit "$CODE_START" '.drills[] | {at: $at, drill: .name,
    machine: "home-pc", commit: $commit, dirty: false, claude: "2.1.321", verdict: "pass", detail: ""}' \
    "$REPO_ROOT/bin/lib/drills.json" >"$TEAM_HOME/drills.jsonl"
  # The model config, the shipped one, so the models line passes.
  cp "$REPO_ROOT/tests/fixtures/models.toml" "$TEAM_HOME/models.toml"
  # The team home, with the records guard on, as Daniel turns it on.
  git -C "${TEAM_HOME:?}" config core.hooksPath "$CODE_CHECKOUT/bin/hooks/records-git"

  # The OS: Linux, from an Arch os-release file, until a test says Darwin.
  stub_command uname
  stub_reply uname Linux
  # uname -m answers the machine type (x86_64 until a test says otherwise), anything else the OS;
  # read with builtins, as every script's start runs uname.
  stub_script uname <<'EOF'
if [[ ${1:-} == -m ]]; then
  if [[ -f $STUB_FIXTURES/uname-m.out ]]; then echo "$(<"$STUB_FIXTURES/uname-m.out")"; else echo x86_64; fi
else
  echo "$(<"$STUB_FIXTURES/uname.out")"
fi
EOF
  export TEAM_OS_RELEASE=$BATS_TEST_TMPDIR/os-release
  printf '%s\n' 'NAME="Arch Linux"' 'PRETTY_NAME="Arch Linux"' 'ID=arch' >"$TEAM_OS_RELEASE"
  clean_account

  # Version stubs go first on PATH; anything else they are asked goes to what PATH had before.
  export TOOL_STUBS=$BATS_TEST_TMPDIR/tools
  mkdir -p "$TOOL_STUBS/answers"
  export REAL_PATH=$PATH TOOL_ANSWERS=$TOOL_STUBS/answers PATH=$TOOL_STUBS:$PATH
  # A test's own commit in the code checkout runs pre-commit, which runs comment-check width when
  # the version it reads is the pinned one, as tools_at answers: width is answered too, so no commit
  # meets the machine's own comment-check, or its absence.
  answer "comment-check width --staged" ""

  # The gate's opencode wrapper, installed and named by config.yaml as the install step says, on
  # a code checkout that says the gate runs on opencode, on no named model.
  gate_runs_on opencode
  mkdir -p "$HOME/.no-mistakes/bin"
  install -m 755 "$REPO_ROOT/bin/lib/opencode-gate" "$HOME/.no-mistakes/bin/opencode-gate"
  printf '%s\n' 'agent: opencode' 'agent_path_override:' "  opencode: $HOME/.no-mistakes/bin/opencode-gate" \
    'log_level: info' >"$HOME/.no-mistakes/config.yaml"
  # opencode's run, which the gate-agent line's probe makes through that wrapper: the fake of
  # helpers/fake-opencode.mjs, which runs the wrapper's plugins as OpenCode 2 does.
  tool_stub opencode
  printf '[[ ${1:-} != run ]] || exec node %q "$@"\n' "$REPO_ROOT/tests/helpers/fake-opencode.mjs" >"$TOOL_ANSWERS/opencode.wrap.sh"

  # Daniel's login shell, a stub under the test's directory ($SHELL), which prints the PATH the
  # doctor has, or the one $STUB_FIXTURES/login-path holds (login_path), and the gate's daemon
  # logging that PATH as its start (daemon_path), so both find the same fake agents as the library
  # PATH does and no real rc file is read.
  export SHELL=$BATS_TEST_TMPDIR/shell/bash
  mkdir -p "${SHELL%/*}"
  ln "$(shared login-shell <<'EOF2'
#!/usr/bin/env bash
[[ ! -f $STUB_FIXTURES/login-path ]] || PATH=$(<"$STUB_FIXTURES/login-path")
noise() { [[ ! -f $STUB_FIXTURES/login-noise ]] || cat "$STUB_FIXTURES/login-noise"; }
[[ ! -f $STUB_FIXTURES/login-decoy ]] || cat "$STUB_FIXTURES/login-decoy"
noise
[[ ! -f $STUB_FIXTURES/login-hang ]] || exec sleep 1000
[[ -f $STUB_FIXTURES/login-silent ]] || bash -c "${@: -1}"
noise
EOF2
)" "$SHELL"
  ln "$SHELL" "${SHELL%/*}/zsh"
  daemon_path "$PATH"

  # The team home's Claude config, installed here; the plugins with Discord off.
  mkdir -p "$TEAM_HOME/machine/claude/skills/tdd" "$HOME/.claude/skills"
  echo '{"model": "opus"}' >"$TEAM_HOME/machine/claude/settings.json"
  echo "Red, green, refactor." >"$TEAM_HOME/machine/claude/skills/tdd/SKILL.md"
  printf '%s\n' 'marketplace anthropics/claude-plugins-official' 'plugin discord@claude-plugins-official' \
    'plugin mongodb-atlas@claude-plugins-official' >"$TEAM_HOME/machine/claude/plugins.txt"
  echo '{"model": "opus", "autoMode": {"environment": ["**Organization**: None configured"]}}' \
    >"$HOME/.claude/settings.json"
  cp -R "$TEAM_HOME/machine/claude/skills/tdd" "$HOME/.claude/skills/"
  echo '[{"id": "discord@claude-plugins-official", "scope": "user", "enabled": false},
    {"id": "mongodb-atlas@claude-plugins-official", "scope": "user", "enabled": true}]' >"$STUB_FIXTURES/plugins.json"
  echo '[{"name": "claude-plugins-official", "source": "github", "repo": "anthropics/claude-plugins-official"}]' \
    >"$STUB_FIXTURES/marketplaces.json"

  # Signed in everywhere, the clock right.
  stub_script claude <<'EOF'
case $* in
  'auth status --json')
    echo '{"loggedIn": true, "authMethod": "claude.ai", "email": "daniel@example.invalid", "orgId": "org-secret-0000", "subscriptionType": "pro"}' ;;
  'plugin list --json') print_file "$STUB_FIXTURES/plugins.json" ;;
  'plugin marketplace list --json') print_file "$STUB_FIXTURES/marketplaces.json" ;;
  '--bg --name team-doctor-'*)
    # A promptless background session: refused in a root listed in $STUB_FIXTURES/untrusted, and
    # failing otherwise in one listed in $STUB_FIXTURES/no-session.
    echo "$PWD" >>"$STUB_CALLS/claude-bg.pwd"
    if grep -qxF "$PWD" "$STUB_FIXTURES/no-session" 2>/dev/null; then
      echo "Error: something else went wrong" >&2
      exit 1
    fi
    if grep -qxF "$PWD" "$STUB_FIXTURES/untrusted" 2>/dev/null; then
      echo "Error: Workspace not trusted. Run claude here once and accept the trust dialog." >&2
      exit 1
    fi
    echo "Started background session $(printf '%s' "$PWD" | sha256sum | cut -c1-8). It is waiting: send a prompt to start." ;;
  'agents --json') print_file "$STUB_FIXTURES/agents.json" 2>/dev/null || echo '[]' ;;
  'stop '* | 'rm '*) ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
  stub_script gh <<'EOF'
case $* in
  'auth status --hostname github.com') echo "  - Token: gho_fakefakefakefake" ;;
  'api repos/'*)
    # A base's rules (base_rules), from $STUB_FIXTURES/github/<owner>/<name>/: branch.json,
    # rules.json and ruleset-<id>.json, or as an unprotected base with no ruleset (queue_on in
    # tests/team-doctor-projects.bats writes them); branch.err fails the branch read with its text.
    # The repository's CodeQL default setup from default-setup.json (default_setup there writes
    # it), else not configured; default-setup.err fails its read with its text.
    dir=$STUB_FIXTURES/github/$(cut -d/ -f2,3 <<<"$2")
    case ${2#repos/*/*/} in
      branches/*)
        if [[ -f $dir/branch.err ]]; then cat "$dir/branch.err" >&2; exit 1; fi
        cat "$dir/branch.json" 2>/dev/null || printf '{"name": "%s", "protected": false}\n' "${2##*/}" ;;
      rules/branches/*) cat "$dir/rules.json" 2>/dev/null || echo '[]' ;;
      rulesets/*) cat "$dir/ruleset-${2##*/}.json" ;;
      code-scanning/default-setup)
        if [[ -f $dir/default-setup.err ]]; then cat "$dir/default-setup.err" >&2; exit 1; fi
        cat "$dir/default-setup.json" 2>/dev/null || echo '{"state": "not-configured", "languages": []}' ;;
      *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
    esac ;;
  # The team home push line's questions, each answered as gh --paginate --jq '.[]'-style does, one
  # object a line: an owner's App installations from $STUB_FIXTURES/github/<owner>/installations.json
  # and a repository's deploy keys from $STUB_FIXTURES/github/<owner>/<name>/keys.json (JSON arrays,
  # none when absent); a .err file beside either fails the read with its text.
  'api --paginate orgs/'*'/installations --jq .installations[]')
    dir=$STUB_FIXTURES/github/$(cut -d/ -f2 <<<"$3")
    if [[ -f $dir/installations.err ]]; then cat "$dir/installations.err" >&2; exit 1; fi
    jq -c '.[]' "$dir/installations.json" 2>/dev/null || true ;;
  'api --paginate repos/'*'/keys --jq .[]')
    dir=$STUB_FIXTURES/github/$(cut -d/ -f2,3 <<<"$3")
    if [[ -f $dir/keys.err ]]; then cat "$dir/keys.err" >&2; exit 1; fi
    jq -c '.[]' "$dir/keys.json" 2>/dev/null || true ;;
  *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
  clock_offset 0
  # The hardware clock keeps UTC, and this boot's journal shows no step back.
  stub_command timedatectl journalctl
  stub_reply timedatectl no
  stub_reply journalctl '{"__REALTIME_TIMESTAMP":"1767225601000000","__MONOTONIC_TIMESTAMP":"1000000"}
{"__REALTIME_TIMESTAMP":"1767225602000000","__MONOTONIC_TIMESTAMP":"2000000"}'
  # Daniel's zone is set, and this machine keeps the zone zone.json intends for it.
  printf '%s\n' '{"zone": "Asia/Taipei", "machines": {"home-pc": "Asia/Taipei"}}' >"$TEAM_HOME/zone.json"
  machine_zone Asia/Taipei
  # The team home's secrets manifest and its description (fixtures shaped like the real ones),
  # every secret in place with its mode, holding a dummy value; the 1Password app installed.
  cp "$BATS_TEST_DIRNAME/fixtures/secrets.json" "$BATS_TEST_DIRNAME/fixtures/secrets.md" "$TEAM_HOME/machine/"
  local target
  while IFS= read -r target; do
    mkdir -p "$(dirname "$HOME/$target")"
    echo "TOKEN=dummy-secret-value" >"$HOME/$target"
    chmod 600 "$HOME/$target"
  done < <(jq -r '.secrets[] | select(.enabled != false) | .target' "$TEAM_HOME/machine/secrets.json")
  access_json "[\"$DANIEL_ID\"]" "[\"$DANIEL_ID\"]"
  # The bot token is the one line the Discord API reads; the interview channel and #assistant let
  # the bot in.
  echo "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN" >"$HOME/.claude/channels/discord/.env"
  export TEAM_INTERVIEW_CHANNEL=$INTERVIEW_ID TEAM_ASSISTANT_CHANNEL=$ASSISTANT_ID
  interview_server "$(interview_bits 6 10 11 15 16 35 38)" '[]'
  assistant_channel '[]'
  export TEAM_1PASSWORD_APP=$BATS_TEST_TMPDIR/1Password
  touch "$TEAM_1PASSWORD_APP"
  # The Docker daemon answers, a new veth gets no IPv6 link-local address, as home-pc's sysctl.d
  # sets (veth_addr_gen_mode), and a browser is installed.
  answer "docker info --format {{.ServerVersion}} {{.SecurityOptions}}" "28.3.3"
  veth_addr_gen_mode 1
  # The kernel counts memory pressure (PSI), as the heavy runs line needs on Linux.
  mkdir -p "$TEAM_CGROUP_ROOT/proc/pressure"
  echo 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0' >"$TEAM_CGROUP_ROOT/proc/pressure/memory"
  export TEAM_CHROME=$BATS_TEST_TMPDIR/chrome
  touch "$TEAM_CHROME"
  chmod +x "$TEAM_CHROME"
  # The heartbeat runs, as it should on the holder.
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
  # The user manager delegates cpu and memory, as home-pc's does, the team's slice is installed,
  # and the level's limits applied, as team-level apply leaves them: manual full, its CPU quota
  # on the slice.
  user_controllers cpu memory pids
  "$REPO_ROOT/bin/team-capacity" install >/dev/null
  level_applied manual full 1000

  # Two projects, cloned as the bootstrap clones them: Conventioner gated by no-mistakes with a
  # treehouse pool, site with a git pool; no-mistakes has a gate for each checkout listed in
  # $STUB_FIXTURES/gates, and each keeps its auto memory in the team home.
  register conventioner Chan-Software-Services/Conventioner no-mistakes treehouse \
    .treehouse/Conventioner-3930b8/1/Conventioner .treehouse/Conventioner-3930b8/2/Conventioner
  register site owner/site direct-pr git projects/site-slots/1
  # shellcheck disable=SC2034 # read by the tests
  CONVENTIONER=$HOME/projects/Conventioner SITE=$HOME/projects/site
  echo "$CONVENTIONER" >"$STUB_FIXTURES/gates"
  # treehouse status --json answers with $STUB_FIXTURES/pool.json: nothing leased, until a test
  # writes it (leased_slots).
  echo '[]' >"$STUB_FIXTURES/pool.json"
  tool_stub treehouse
  echo 'cat "$STUB_FIXTURES/pool.json"' >"$TOOL_ANSWERS/treehouse/status_--json.sh"
  tool_stub no-mistakes
  tool_stub gh
  # The team home's git takes the records login for the records repository's URL, as
  # team-bootstrap sets it.
  team_home_login
  cat >"$TOOL_ANSWERS/no-mistakes/status.sh" <<'EOF'
if grep -qxF "$PWD" "$STUB_FIXTURES/gates"; then
  printf '    repo:  %s\n  remote:  %s\n    gate:  %s\n  daemon:  ● running\n\n  no active run\n' \
    "$PWD" "$(git remote get-url origin)" "$HOME/.no-mistakes/repos/af267dfa548d.git"
else
  echo "repo not initialized (run 'no-mistakes init' first)"
fi
EOF
  # The gate's daemon runs this machine's no-mistakes, since its start, as the gate daemon line
  # wants.
  gate_daemon_runs
  # From the test's own code checkout when it has one, so the code's real claude/ files are not
  # installed here.
  "${CODE_CHECKOUT:-$REPO_ROOT}/bin/team-config" apply >/dev/null
  # /tmp, under the sandbox's system root: a tmpfs, a tenth full.
  mkdir -p "$TEAM_SYSTEM_ROOT/tmp"
  export TEAM_TMP_DF=$BATS_TEST_TMPDIR/tmp-df
  tmp_reading 10
  # A reading of the machine's load just taken, as its heartbeat takes one.
  capacity_reading 0
  # And a good heartbeat run just ended, with its checkpoint and its read of the model windows.
  good_heartbeat_run
  good_usage_read
}

# gate_runs_on [<agent> [<steps model> <review model>]]: the test's code checkout says the gate
# runs on <agent>, and on those models when given (bin/lib/gate-models.json); with no argument, as
# this checkout ships the file. A file of the test's own, since copy_bin's is a link to the run's
# shared copy.
gate_runs_on() {
  local file=$CODE_CHECKOUT/bin/lib/gate-models.json
  rm -f "$file"
  if (($# == 0)); then
    cp "$REPO_ROOT/bin/lib/gate-models.json" "$file"
  else
    jq -n --arg agent "$1" --arg steps "${2:-}" --arg review "${3:-}" '{agent: $agent}
      + (if $steps == "" then {} else {steps_model: $steps} end)
      + (if $review == "" then {} else {review_model: $review} end)' >"$file"
  fi
}

# fake_agent <file> <version>: an executable at <file> whose --version, and any other call, prints
# <version>, as OpenCode 1 or another Claude Code that shadows the pinned agent does.
fake_agent() {
  mkdir -p "$(dirname "$1")"
  ln "$(shared "fake-agent-${2//[^[:alnum:]]/_}" <<EOF
#!/usr/bin/env bash
echo '$2'
EOF
)" "$1"
}

# login_path <PATH>: Daniel's login shell (the stub of doctor_machine) prints <PATH> as its PATH;
# its login-noise fixture's lines come before and after that and its login-decoy's before,
# login-silent leaves the marker out and login-hang never ends.
login_path() {
  printf '%s' "$1" >"$STUB_FIXTURES/login-path"
}

# daemon_path <PATH>: the gate's daemon logged <PATH> as its environment at its last start, in
# slog's text form: bare, or quoted with \" and \\ escaped when the value holds a space or a quote.
daemon_path() {
  local value=$1 log=$HOME/.no-mistakes/logs/daemon.log
  mkdir -p "${log%/*}"
  if [[ $value == *[[:space:]\"]* ]]; then
    value=${value//\\/\\\\}
    value=\"${value//\"/\\\"}\"
  fi
  printf '%s\n' 'time=2026-12-17T10:00:00.000Z level=INFO msg="daemon starting"' \
    "time=2026-12-17T10:00:01.000Z level=INFO msg=\"daemon environment ready\" shell=$SHELL path=$value" >"$log"
}

# gate_daemon_runs [<pid> [<exe>]]: the gate's daemon runs as process <pid> (default 4242), as
# no-mistakes daemon status says; on Linux /proc/<pid>/exe under TEAM_CGROUP_ROOT is a link to <exe>
# (default the tool stub the tool no-mistakes line checks; "$exe (deleted)" is a deleted binary's
# link), and on macOS ps gives its elapsed time (daemon_started <seconds>, default 60 after the
# binary was written).
gate_daemon_runs() {
  local pid=${1:-4242} exe=${2:-$TOOL_STUBS/no-mistakes}
  tool_stub no-mistakes
  printf 'echo "daemon running (pid %s)"\n' "$pid" >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  rm -rf "${TEAM_CGROUP_ROOT:?}/proc/$pid"
  mkdir -p "$TEAM_CGROUP_ROOT/proc/$pid"
  ln -s "$exe" "$TEAM_CGROUP_ROOT/proc/$pid/exe"
  [[ -f $STUB_FIXTURES/daemon-start-delta ]] || daemon_started 60
  # macOS's ps (on_macos stubs it) answers etime for that pid, as ps -o etime= -p does,
  # [[dd-]hh:]mm:ss.
  mkdir -p "$TOOL_ANSWERS/ps"
  printf '%s\n' 'delta=$(<"$STUB_FIXTURES/daemon-start-delta")' \
    'secs=$((EPOCHSECONDS - $(stat -L -c %Y "$TOOL_STUBS/no-mistakes") - delta))' \
    '((secs >= 0)) || secs=0' \
    'if ((secs >= 86400)); then printf "%d-%02d:%02d:%02d\n" $((secs / 86400)) $((secs % 86400 / 3600)) $((secs % 3600 / 60)) $((secs % 60))' \
    'elif ((secs >= 3600)); then printf "%02d:%02d:%02d\n" $((secs / 3600)) $((secs % 3600 / 60)) $((secs % 60))' \
    'else printf "%02d:%02d\n" $((secs / 60)) $((secs % 60)); fi' >"$TOOL_ANSWERS/ps/-o_etime=_-p_$pid.sh"
}

# daemon_started <seconds>: on macOS the gate's daemon started <seconds> after the no-mistakes
# binary was last written (negative: before).
daemon_started() {
  echo "$1" >"$STUB_FIXTURES/daemon-start-delta"
}

# The attempt record a good team-quota usage read on home-pc leaves, just now: Fable's week at
# 40%, so the quota model line passes.
good_usage_read() {
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  jq -n --arg now "$(date -u +%FT%TZ)" '{at: $now, ok: true, why: null, reading: {at: $now, machine: "home-pc",
    source: "usage", windows: {seven_day: {used: 30, resets_at: "2036-01-07T14:00:00Z"}},
    models: [{name: "Fable", used: 40, resets_at: "2036-01-07T14:00:00Z"}]}}' >"$state/quota-usage.json"
}

# The health record a good heartbeat run on the holder home-pc leaves, just now, with its
# checkpoint and a live coordinator, folded by the health module as team-timers run folds one.
good_heartbeat_run() {
  local state=$HOME/.local/state/agent-team now
  now=$(date -u +%FT%TZ)
  mkdir -p "$state"
  touch "$state/last-checkpoint"
  jq -n -L "$REPO_ROOT/bin/lib" --arg now "$now" 'include "health";
    null | health_fold({machine: "home-pc", id: "doctor-machine", start: $now, now: $now, ended: "ok",
      last_checkpoint: $now, offline: null, login_refused: null}; [{holding: true}, {lease_renewed: $now}, {coordinator_live: true}];
      health_limits)' \
    >"$state/health.json"
}

# tmp_reading <percent> [<type>]: /tmp's file system, as TEAM_TMP_DF gives team-janitor tmp in
# place of findmnt and df: 16 GiB, <percent> of it used (rounded up to a whole byte), a tmpfs
# mounted with usrquota unless <type> names another.
tmp_reading() {
  local size=17179869184
  printf '%s %s %s %s\n' "${2:-tmpfs}" "$size" "$(((size * $1 + 99) / 100))" rw,nosuid,nodev,size=16777216k,usrquota \
    >"$TEAM_TMP_DF"
}

# capacity_reading <minutes>: append a reading of the machine's load with the team's use per task,
# as team-capacity sample writes it, taken <minutes> ago on a machine shaped like home-pc, other
# programs using 8 GiB and no team work.
capacity_reading() {
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl
  mkdir -p "${file%/*}"
  jq -cn --arg at "$(date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ)" '
    (30.6 * 1073741824 | floor) as $total | (8 * 1073741824) as $others
    | {at: $at, os: "linux", docker: true,
       memory: {total: $total, available: ($total - $others - 1073741824), team: 1073741824, others: $others},
       cpu: {cpus: 12, seconds: 300, team: 0.5, others: 1}, systemd: true, sessions: true, tasks: [], stacks: [],
       gate: {running: false, memory: 0, cpu_seconds: 0}}' >>"$file"
}

# register <project> <repo> <delivery> <provider> [<slot>...]: a project in projects.toml whose
# primary checkout is ~/projects/<repo's name>, a clone of a bare origin (make_repo) with its
# origin set to the URL the bootstrap clones from, https://github.com/<repo>.git (its
# remote-tracking branches stay), and git ignoring its task directory; each registered project gets
# an empty real-data markers file (scan_values_empty), so reply-scan, which the guard hooks line
# runs, passes its harmless reply.
register() {
  local project=$1 repo=$2 delivery=$3 provider=$4 clone slot slots=''
  clone=$(make_repo "${repo#*/}")
  git -C "${clone:?}" remote set-url origin "https://github.com/$repo.git"
  echo /.scratch/task/ >>"$clone/.git/info/exclude"
  for slot in "${@:5}"; do slots+="\"$slot\", "; done
  {
    printf '[%s]\n' "$project"
    printf '%s\n' "repo = \"$repo\"" "path = \"projects/${repo#*/}\"" 'base = "main"' "delivery = \"$delivery\"" \
      'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []'
    printf '[%s.pool]\nprovider = "%s"\n' "$project" "$provider"
    [[ $provider != treehouse ]] || printf '%s\n' 'lease = "scripts/th-lease.sh"' 'return = "scripts/th-return.sh"'
    printf 'slots = [%s]\n' "${slots%, }"
  } >>"$TEAM_HOME/projects.toml"
  scan_values_empty
}

# The project lines of the setup's two projects, one check name per line, in order.
project_checks() {
  printf '%s conventioner\n' checkout origin 'task dir' gate slots leases trust branches changes
  printf '%s site\n' checkout origin 'task dir' trust branches changes
}

# leased_slots <slot> <holder>...: treehouse status --json reports each Conventioner slot <slot>
# (relative to HOME) leased to its <holder>, and nothing else.
leased_slots() {
  while (($#)); do
    jq -cn --arg path "$HOME/$1" --arg holder "$2" \
      '{name: ($path | split("/") | .[-2]), path: $path, status: "leased", branch: "", lease_holder: $holder}'
    shift 2
  done | jq -s . >"$STUB_FIXTURES/pool.json"
}

# GitHub's API answers HEAD with a Date header <seconds> away from this clock; the Discord API
# answers a GET of <path> with $STUB_FIXTURES/discord/<path>.json (interview_server's), and 404
# without one.
clock_offset() {
  echo "$1" >"$STUB_FIXTURES/clock-offset"
  stub_script curl <<'EOF'
url=${*: -1}
if [[ $url == https://discord.com/api/v10/* ]]; then
  discord=$STUB_FIXTURES/discord/${url#https://discord.com/api/v10/}.json
  if [[ -f $discord ]]; then print_file "$discord"; exit 0; fi
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
offset=$(<"$STUB_FIXTURES/clock-offset")
printf 'HTTP/2 200\r\ndate: %s\r\nserver: github.com\r\n\r\n' \
  "$(LC_ALL=C date -u -d "@$(($(date +%s) + offset))" '+%a, %d %b %Y %H:%M:%S GMT')"
EOF
}

# The version stub for <command>, made once: it answers an argument list it has an answer for (an
# <args>.sh answer is a script, sourced), exits 127 as a missing command for one marked missing, and
# runs the real command otherwise, after $TOOL_ANSWERS/<command>.wrap.sh when there is one
# (helpers/bootstrap.bash's wrappers), which may handle the call itself. Every version stub is one
# shared script (helpers/common's shared), named as its command.
tool_stub() {
  [[ ! -e $TOOL_STUBS/$1 ]] || return 0
  [[ -d $TOOL_ANSWERS/$1 ]] || mkdir -p "$TOOL_ANSWERS/$1"
  ln "$(shared tool-stub <<EOF
#!$(PATH=$REAL_PATH command -v bash)
name=\${0##*/}
key=\$*
answer=\$TOOL_ANSWERS/\$name/\${key// /_}
if [[ -f \$answer.missing ]]; then echo "\$name: command not found" >&2; exit 127; fi
if [[ -f \$answer.sh ]]; then source "\$answer.sh"; exit 0; fi
if [[ -f \$answer ]]; then IFS= read -r -d '' body <"\$answer" || true; printf '%s' "\$body"; exit 0; fi
# The real command: the first executable file of its name on REAL_PATH, as command -v finds it,
# looked up with builtins, since every tool call of the doctor's tests comes through here.
real=''
IFS=: read -ra dirs <<<"\$REAL_PATH"
for dir in "\${dirs[@]}"; do
  if [[ -f \$dir/\$name && -x \$dir/\$name ]]; then real=\$dir/\$name && break; fi
done
if [[ -f \$TOOL_ANSWERS/\$name.wrap.sh ]]; then
  source "\$REPO_ROOT/tests/helpers/doctor.bash"
  source "\$TOOL_ANSWERS/\$name.wrap.sh"
fi
[[ -n \$real ]] || { echo "\$name: command not found" >&2; exit 127; }
exec "\$real" "\$@"
EOF
)" "$TOOL_STUBS/$1"
}

# answer <version_cmd> <output>: the command answers those words with <output>; with no output
# it is missing for them.
answer() {
  local words key file
  read -ra words <<<"$1"
  tool_stub "${words[0]}"
  key=${1#* }
  file=$TOOL_ANSWERS/${words[0]}/${key// /_}
  # Only what is there is removed: tools_at answers every tool, often twice a test.
  [[ ! -e $file && ! -e $file.missing && ! -e $file.sh ]] || rm -f "$file" "$file.missing" "$file.sh"
  if (($# > 1)); then printf '%s\n' "$2" >"$file"; else : >"$file.missing"; fi
}

# The tools of <os> (arch, macos) on this machine type, one "name<TAB>version_cmd<TAB>pin, else
# min<TAB>source" each, as bin/lib/tools.jq resolves them for the doctor.
lock_tools() {
  local machine
  machine=$(cat "$STUB_FIXTURES/uname-m.out" 2>/dev/null || echo x86_64)
  jq -L "$REPO_ROOT/bin/lib" -r --arg os "$1" --arg machine "$machine" \
    'include "tools"; tools_for($os; $machine) | [.name, .version_cmd, (if .pin != "" then .pin else .min end), .source] | @tsv' "$LOCK"
}

# <filter> of <name>'s first entry in bin/lib/tools.lock, raw: what a test builds its expected
# pins and fix commands from, so a pin bump touches only the lock.
lock_of() {
  jq -r --arg name "$1" "first(.tools[] | select(.name == \$name)) | $2" "$LOCK"
}

# The version <name> is pinned to in bin/lib/tools.lock: its pin, its fork's or download's
# version, or its release's tag without the v and any <name>- before it.
lock_pin() {
  lock_of "$1" 'if .from == "fork" then .fork.version elif .from == "download" then .download.version
    elif .from == "release" then .release.tag | ltrimstr("\($name)-") | ltrimstr("v") else .pin end'
}

# The fix of release tool <name>, one installed into ~/.local/bin, on <platform> (the lock's
# <os>-<arch> name): its archive of the lock's release, checked with <check>, and the tool's binary
# unpacked from it: release_fix <name> <platform> <check>.
release_fix() {
  local name=$1 platform=$2 check=$3 repo tag sha
  repo=$(lock_of "$name" .release.repo)
  tag=$(lock_of "$name" .release.tag)
  sha=$(lock_of "$name" ".release.sha256[\"$platform\"]")
  echo "f=\$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"\$f\" https://github.com/$repo/releases/download/$tag/$name-${tag#"$name-"}-$platform.tar.gz && echo \"$sha  \$f\" | $check && mkdir -p ~/.local/bin && tar -xzf \"\$f\" -C ~/.local/bin $name && rm -f \"\$f\""
}

# The fix of download tool <name> on <platform> (the lock's <os>-<arch> name): its archive of the
# lock, a failed download retried, checked with <check>, unpacked with <unpack> (tar or unzip), the
# tool's binary, the archive's member the lock names, installed into ~/.local/bin:
# download_fix <name> <platform> <check> <unpack>.
download_fix() {
  local name=$1 platform=$2 check=$3 url sha member unpack
  url=$(lock_of "$name" ".download.archives[\"$platform\"].url")
  sha=$(lock_of "$name" ".download.archives[\"$platform\"].sha256")
  member=$(lock_of "$name" ".download.archives[\"$platform\"].member")
  case $4 in
    tar) unpack="tar -xzf \"\$f\" -C \"\$d\" $member" ;;
    unzip) unpack="unzip -q \"\$f\" $member -d \"\$d\"" ;;
  esac
  echo "f=\$(mktemp) && d=\$(mktemp -d) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"\$f\" $url && echo \"$sha  \$f\" | $check && $unpack && mkdir -p ~/.local/bin && install -m 755 \"\$d/$member\" ~/.local/bin/$name && rm -rf \"\$f\" \"\$d\""
}

# Every tool of <os> answers at <version> (default its pin or min), or is missing (version "-").
tools_at() {
  local os=$1 name cmd version rows dirs=()
  rows=$(lock_tools "$os")
  # Every tool's answers directory in one mkdir.
  while IFS=$'\t' read -r name cmd _; do
    [[ -z $name || -d $TOOL_ANSWERS/${cmd%% *} ]] || dirs+=("$TOOL_ANSWERS/${cmd%% *}")
  done <<<"$rows"
  ((${#dirs[@]} == 0)) || mkdir -p "${dirs[@]}"
  while IFS=$'\t' read -r name cmd version _; do
    [[ -n $name ]] || continue
    version=${2:-$version}
    if [[ $version == - ]]; then
      answer "$cmd"
    else
      answer "$cmd" "${FORMAT[$name]//%s/$version}"
    fi
  done <<<"$rows"
}

# The sandbox runs as macOS (as_macos), with the heartbeat enabled (team-timers enable: teamd's
# service and agent-team.caffeinate).
on_macos() {
  as_macos
  echo arm64 >"$STUB_FIXTURES/uname-m.out"
  tool_stub ps
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
}

# The kernel's net.ipv6.conf.default.addr_gen_mode, as /proc/sys under TEAM_CGROUP_ROOT gives it to
# the docker veth line: veth_addr_gen_mode <value>, or none for a kernel with IPv6 off, which has no
# /proc/sys/net/ipv6.
veth_addr_gen_mode() {
  local dir=$TEAM_CGROUP_ROOT/proc/sys/net/ipv6/conf/default
  if [[ $1 == none ]]; then
    rm -rf "${TEAM_CGROUP_ROOT:?}/proc/sys/net/ipv6"
  else
    mkdir -p "$dir"
    echo "$1" >"$dir/addr_gen_mode"
  fi
}

# The ids of the manifest's enabled secrets, in order.
secret_ids() {
  jq -r '.secrets[] | select(.enabled != false) | .id' "$BATS_TEST_DIRNAME/fixtures/secrets.json"
}

# This machine's zone, as the zone line reads it: the stubbed timedatectl answers <zone> to show -p
# Timezone --value (and what stub_reply set to any other question, "no" as doctor_machine stubs it),
# and /etc/localtime under TEAM_SYSTEM_ROOT is a link into a zoneinfo/ directory at <zone>, as macOS
# keeps it: machine_zone <zone>
machine_zone() {
  printf '%s\n' "$1" >"$STUB_FIXTURES/timezone"
  stub_script timedatectl <<'STUB'
if [[ $* == 'show -p Timezone --value' ]]; then echo "$(<"$STUB_FIXTURES/timezone")"; else cat "$STUB_FIXTURES/timedatectl.out"; exit "$(<"$STUB_FIXTURES/timedatectl.status")"; fi
STUB
  mkdir -p "$TEAM_SYSTEM_ROOT/etc"
  rm -f "$TEAM_SYSTEM_ROOT/etc/localtime"
  ln -s "/var/db/timezone/zoneinfo/$1" "$TEAM_SYSTEM_ROOT/etc/localtime"
}

# The doctor runs only the checks <file>... of bin/lib/doctor.d/ ("040-docker.sh") and those they
# read state from, for the rest of the test (its TEAM_DOCTOR_CHECKS seam): for a test that asserts
# only their lines, so it pays for those checks and not the whole doctor; a run whose assertion
# reads every line (grep -v '^PASS ' of the output) is the whole doctor's again with
# TEAM_DOCTOR_CHECKS='' before it. only_checks <file>...
only_checks() {
  export TEAM_DOCTOR_CHECKS="$*"
}

# Replace dev on the team home's origin (make_team_home) with a history of its own, sharing no
# commit with the team home's, as the records rewrite of 2026-10-28 did: rewrite_origin_dev
rewrite_origin_dev() {
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git blob tree commit
  blob=$(echo rewritten | git -C "${origin:?}" hash-object -w --stdin)
  tree=$(printf '100644 blob %s\tledger.jsonl\n' "$blob" | git -C "${origin:?}" mktree)
  commit=$(git -C "${origin:?}" commit-tree "$tree" -m "chore: the rewritten records")
  git -C "${origin:?}" update-ref refs/heads/dev "$commit"
}

# The team's account on this machine, clean as the own user line asks: its groups, and an account
# list holding root and itself (getent's on Linux, dscl's on a Mac). Anything else asked of id,
# getent or dscl is answered by the machine's own.
clean_account() {
  stub_command id getent dscl
  stub_script id <<'EOF'
case $* in
  -nG | '-nG '*) echo "team users" ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF
  stub_script getent <<'EOF'
if [[ $* == passwd ]]; then
  printf 'root:x:0:0::/root:/bin/bash\n%s:x:%s:100::%s:/bin/bash\n' "$(/usr/bin/id -un)" "$(/usr/bin/id -u)" "$HOME"
else
  exec /usr/bin/getent "$@"
fi
EOF
  stub_script dscl <<'EOF'
case $* in
  '. -list /Users UniqueID') printf 'root 0\n%s %s\n' "$(/usr/bin/id -un)" "$(/usr/bin/id -u)" ;;
  '. -list /Users NFSHomeDirectory') printf 'root /var/root\n%s %s\n' "$(/usr/bin/id -un)" "$HOME" ;;
  *) exec /usr/bin/dscl "$@" ;;
esac
EOF
}

# The output's lines that did not pass, but for the team home push line's WARN while the worker
# login is off, which doctor_machine's machine has (tests/team-doctor-home-push.bats holds that
# line), and on a Mac the confine line's WARN that the machine has no Landlock, since confine.py
# asks the running kernel, whatever the stubbed uname says (tests/team-doctor-confine.bats holds
# that line): for a test asserting what else a whole doctor run reports. Nothing when all else
# passed.
unpassed() {
  local skip=(-e '^PASS ' -e '^WARN team home push: the worker login is off, ')
  [[ $OSTYPE != darwin* ]] || skip+=(-e '^WARN confine: this machine has no Landlock (ABI 0), ')
  # shellcheck disable=SC2154 # bats' run sets output
  grep -v "${skip[@]}" <<<"$output" || true
}

# The line of check <name> in the output.
line_of() {
  # shellcheck disable=SC2154 # bats' run sets output
  grep -E "^(PASS|WARN|FAIL) $1: " <<<"$output"
}

# The Discord plugin's access.json, as /discord:access writes it, with the top-level allowFrom
# <allow> and #coordinator's group allowFrom <group> (JSON arrays): access_json <allow> <group>.
# Daniel's fixture id is DANIEL_ID, another member's OTHER_ID.
# shellcheck disable=SC2034 # read by the tests
DANIEL_ID=700000000000000001 OTHER_ID=700000000000000002
access_json() {
  jq -n --argjson allow "$1" --argjson group "$2" '{dmPolicy: "allowlist", allowFrom: $allow,
    groups: {"1562486564871995482": {requireMention: false, allowFrom: $group}}, pending: {}}' \
    >"$HOME/.claude/channels/discord/access.json"
}

# The interview channel's fixture ids: its own, its server's (also @everyone's role), the bot's
# and the bot's role; and #assistant's, in the same server.
# shellcheck disable=SC2034 # read by the tests
INTERVIEW_ID=700000000000000040 GUILD_ID=700000000000000041 BOT_ID=700000000000000042 BOT_ROLE=700000000000000043
# shellcheck disable=SC2034 # read by the tests
ASSISTANT_ID=700000000000000044

# The permission number with each bit <n> set: interview_bits <n>...
interview_bits() {
  local bits=0 n
  for n; do bits=$((bits | (1 << n))); done
  echo "$bits"
}

# The Discord server the doctor's interview channel line reads: the bot's role has the permissions
# <role perms> (a number), @everyone none, and the channel the overwrites <overwrites> (a JSON
# array): interview_server <role perms> <overwrites>
interview_server() {
  local api=$STUB_FIXTURES/discord
  mkdir -p "$api/channels" "$api/users" "$api/guilds/$GUILD_ID/members"
  jq -n --arg id "$INTERVIEW_ID" --arg guild "$GUILD_ID" --argjson overwrites "$2" \
    '{id: $id, type: 0, guild_id: $guild, name: "interviews", permission_overwrites: $overwrites}' >"$api/channels/$INTERVIEW_ID.json"
  jq -n --arg id "$BOT_ID" '{id: $id, username: "team-bot", bot: true}' >"$api/users/@me.json"
  jq -n --arg role "$BOT_ROLE" '{roles: [$role]}' >"$api/guilds/$GUILD_ID/members/$BOT_ID.json"
  jq -n --arg guild "$GUILD_ID" --arg role "$BOT_ROLE" --arg perms "$1" \
    '[{id: $guild, name: "@everyone", permissions: "0"}, {id: $role, name: "team-bot", permissions: $perms}]' >"$api/guilds/$GUILD_ID/roles.json"
}

# #assistant in interview_server's server, with the channel overwrites <overwrites> (a JSON
# array), the bot's role keeping the permissions interview_server gave it: assistant_channel
# <overwrites>
assistant_channel() {
  jq -n --arg id "$ASSISTANT_ID" --arg guild "$GUILD_ID" --argjson overwrites "$1" \
    '{id: $id, type: 0, guild_id: $guild, name: "assistant", permission_overwrites: $overwrites}' \
    >"$STUB_FIXTURES/discord/channels/$ASSISTANT_ID.json"
}

# The checks of the output, one name per line.
checks() {
  sed -E 's/^(PASS|WARN|FAIL) ([^:]+): .*/\2/' <<<"$output"
}

# Whether <word> is one of the other arguments: among <word> <word>...
# A loop, not printf | grep -q: under pipefail, grep leaving at its match can kill printf with
# SIGPIPE before it is done, which reads as no match on a busy machine.
among() {
  local word
  for word in "${@:2}"; do [[ $word != "$1" ]] || return 0; done
  return 1
}

# The tool <name> of the sandbox's OS (Darwin or not, by the uname stub) answers its version_cmd
# at its pin or min from now on, as if just installed: mark_installed <name>...
mark_installed() {
  local os=arch name cmd version
  [[ $(cat "$STUB_FIXTURES/uname.out" 2>/dev/null) != Darwin ]] || os=macos
  while IFS=$'\t' read -r name cmd version _; do
    if among "$name" "$@"; then answer "$cmd" "${FORMAT[$name]//%s/$version}"; fi
  done < <(lock_tools "$os")
}

# Each tool of the sandbox's OS whose lock source is <prefix> and packages all among <package>...
# answers as installed (mark_installed), as a package manager given those packages would leave
# it: installed_from <prefix> <package>...
installed_from() {
  local prefix=$1 os=arch name source pkg all
  shift
  [[ $(cat "$STUB_FIXTURES/uname.out" 2>/dev/null) != Darwin ]] || os=macos
  while IFS=$'\t' read -r name _ _ source; do
    # A move from another package (npm uninstall -g <old> && npm install -g <new>) is its install.
    [[ $source != 'npm uninstall -g '* ]] || source=${source#* && }
    [[ $source == "$prefix"* ]] || continue
    all=1
    for pkg in ${source#"$prefix"}; do among "$pkg" "$@" || all=0; done
    ((!all)) || mark_installed "$name"
  done < <(lock_tools "$os")
}
