#!/usr/bin/env bats
# shellcheck disable=SC2153 # TOOL_STUBS, CONVENTIONER and the other globals are
# helpers/doctor.bash's
#
# team-bootstrap: a fresh machine set up stage by stage, on the machine tests/helpers/bootstrap.bash
# builds. This file: the tools stage's gate config, Rust tools and rootless Docker, and the teamd,
# projects, config and heartbeat stages.

load helpers/common
load helpers/doctor
load helpers/bootstrap

setup() {
  sandbox
  bootstrap_machine
}

@test "tools: config.yaml's agent_path_override names the gate's wrapper by its full path, that key alone, its mode kept and none of it printed (report F7)" {
  tools_at arch
  local config=$HOME/.no-mistakes/config.yaml wrapper=$HOME/.no-mistakes/bin/opencode-gate stamp
  # The config restored from home-pc's 1Password document: its path, and a token.
  printf '%s\n' 'agent: opencode' 'api_key: fake-gate-token-123' 'agent_path_override:' \
    '  opencode: /home/danielc/.no-mistakes/bin/opencode-gate  # the gate' 'log_level: info' >"$config"
  chmod 640 "$config"
  cp -p "$config" "$BATS_TEST_TMPDIR/before"
  sed "4s#/home/danielc/.no-mistakes/bin/opencode-gate#$wrapper#" "$config" >"$BATS_TEST_TMPDIR/expected"

  # The check stage leaves it to the tools stage, not to Daniel.
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep -c '^Daniel' || true)" 0
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: besides Daniel's steps above, these failed: gate-agent; fix them as their doctor lines say, then team-bootstrap again"
  assert_contains "$output" "fix: $CODE_CHECKOUT/bin/team-bootstrap --stage tools, which sets agent_path_override: {opencode: $wrapper} in ~/.no-mistakes/config.yaml, that key alone"

  run_bin -0 team-bootstrap --stage tools --dry-run
  assert_equal "$output" "tools: would set agent_path_override.opencode in ~/.no-mistakes/config.yaml to $wrapper"
  cmp "$BATS_TEST_TMPDIR/before" "$config"

  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: set agent_path_override.opencode in ~/.no-mistakes/config.yaml to $wrapper, that key alone"
  cmp "$BATS_TEST_TMPDIR/expected" "$config"
  assert_equal "$(stat -c %a "$config")" 640
  assert_equal "$(find "$HOME/.no-mistakes" -name '.config.yaml.*')" ""
  ! grep -rqF fake-gate-token "$HOME/.local/state" 2>/dev/null || { echo "a log carries the token" >&2; return 1; }
  run_bin -0 team-bootstrap --stage check
  assert_equal "$(stage_lines check | tail -n1)" "summary: set up, and this machine holds the lease"

  # A config already naming the wrapper is left untouched.
  stamp=$(stat -c '%i %s %Y %a' "$config")
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(stat -c '%i %s %Y %a' "$config")" "$stamp"

  # A link stays a link, the file it names edited; one without the key and a last newline gains it.
  mkdir -p "$HOME/dotfiles"
  printf 'agent: opencode\napi_key: fake-gate-token-123' >"$HOME/dotfiles/config.yaml"
  ln -sf "$HOME/dotfiles/config.yaml" "$config"
  run_bin -0 team-bootstrap --stage tools
  [[ -L $config ]]
  assert_equal "$(cat "$HOME/dotfiles/config.yaml")" "agent: opencode
api_key: fake-gate-token-123
agent_path_override:
  opencode: $wrapper"

  # A form it does not edit is Daniel's, the file untouched.
  printf '%s\n' 'agent_path_override: {codex: /x,' '  opencode: /old}' >"$HOME/dotfiles/config.yaml"
  cp "$HOME/dotfiles/config.yaml" "$BATS_TEST_TMPDIR/before"
  run_bin -1 team-bootstrap --stage tools
  assert_equal "$output" "tools: Daniel: set agent_path_override.opencode in ~/.no-mistakes/config.yaml to $wrapper by hand: its agent_path_override is in a form team-bootstrap does not edit (a flow mapping over several lines, or a scalar); then team-bootstrap again"
  cmp "$BATS_TEST_TMPDIR/before" "$HOME/dotfiles/config.yaml"
  assert_equal "$(find "$HOME/dotfiles" "$HOME/.no-mistakes" -name '.config.yaml.*')" ""

  # A missing config is team-secrets restore's: the tools stage is done, and check lists it.
  rm "$config"
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: gate-agent: Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config), then $CODE_CHECKOUT/bin/team-bootstrap --stage tools sets agent_path_override: {opencode: $wrapper} in it (~/.no-mistakes/config.yaml is not there)"
}

@test "tools: a gate-agent line failing on a login shell's or the daemon's PATH is Daniel's or the coordinator's step, run as no command and listed by the check stage" {
  tools_at arch
  local shadow=$BATS_TEST_TMPDIR/curl-bin
  fake_agent "$shadow/opencode" 1.18.30
  local pass
  for pass in login daemon; do
    rm -f "$STUB_FIXTURES/login-path"
    if [[ $pass == login ]]; then login_path "$shadow:$PATH"; else daemon_path "$shadow:$PATH"; fi
    run_bin -0 team-bootstrap --stage tools --dry-run
    assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
    run_bin -0 team-bootstrap --stage tools
    assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
    run_bin -1 team-bootstrap --stage check
    assert_contains "$(stage_lines check | grep '^Daniel')" "gate-agent: Daniel"
    assert_contains "$(stage_lines check | grep '^Daniel')" "no-mistakes daemon restart (never --force) once no gate runs"
  done
}

@test "tools: where the code names claude for the gate, no opencode wrapper is installed and the gate's config is Daniel's step" {
  tools_at arch
  gate_runs_on
  local config=$HOME/.no-mistakes/config.yaml wrapper=$HOME/.no-mistakes/bin/opencode-gate
  local done="tools: done: every tool is at its pin or above its minimum"
  # The old config come back, on opencode, and no wrapper on the machine: the stage installs none
  # and leaves the file, and the check stage lists the config as Daniel's.
  rm "$wrapper"
  printf '%s\n' 'agent: opencode' 'api_key: fake-gate-token-123' >"$config"
  cp -p "$config" "$BATS_TEST_TMPDIR/before"
  run_bin -0 team-bootstrap --stage tools --dry-run
  assert_equal "$output" "$done"
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "$done"
  [[ ! -e $wrapper ]]
  cmp "$BATS_TEST_TMPDIR/before" "$config"
  run_bin -1 team-bootstrap --stage check
  assert_contains "$(stage_lines check | grep '^Daniel')" "gate-agent: Daniel sets agent: claude in ~/.no-mistakes/config.yaml, with agent_args_override: {claude: ["
  [[ $output != *fake-gate-token* ]]
  # A missing config is team-secrets restore's alone, with no key for the tools stage to set after.
  rm "$config"
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "$done"
  [[ ! -e $wrapper ]]
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: gate-agent: Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config) (~/.no-mistakes/config.yaml is not there)"
  # A file of the code's that names an agent the doctor checks no setup of is no command to run.
  gate_runs_on codex
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "$done"
  [[ ! -e $wrapper ]]
}

# The gate's daemon answers no-mistakes daemon restart: it logs the call, and refuses it as a
# daemon running a pipeline does (exit 1) while $STUB_FIXTURES/restart-refused is there, and fails
# it for another reason while $STUB_FIXTURES/restart-fails is.
daemon_restart_logged() {
  printf '%s\n' 'echo "$*" >>"$STUB_CALLS/no-mistakes-daemon.log"' \
    'cat "$HOME/.bashrc" >"$STUB_CALLS/bashrc-at-restart" 2>/dev/null || true' \
    'if [[ -f $STUB_FIXTURES/restart-refused ]]; then' \
    '  echo "daemon is running a pipeline: wait for it to finish or pass --force" >&2' \
    '  exit 1' \
    'fi' \
    'if [[ -f $STUB_FIXTURES/restart-fails ]]; then' \
    '  echo "Error: the unit did not start" >&2' \
    '  exit 1' \
    'fi' >"$TOOL_ANSWERS/no-mistakes/daemon_restart.sh"
}

@test "tools: the stage restarts a running gate daemon onto the no-mistakes it installs, never with --force, and a dry run says so" {
  tools_at arch
  daemon_restart_logged
  answer "$(lock_of no-mistakes .version_cmd)"
  local restart="no-mistakes daemon restart"

  run_bin -0 team-bootstrap --stage tools --dry-run
  assert_contains "$output" "tools: would run: $restart"
  [[ ! -e $STUB_CALLS/no-mistakes-daemon.log ]]

  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "tools: running: $restart"
  assert_contains "$output" "tools: restarted the gate's daemon, so it runs the installed no-mistakes and reads your login shell's PATH again"
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" "daemon restart"
  assert_contains "$(tail -n3 "$HOME/.local/state/agent-team/bootstrap.log")" "tools: $restart"
  # The restarted daemon reads the login shell's PATH, so the rc lines are there before it starts.
  assert_contains "$(cat "$STUB_CALLS/bashrc-at-restart")" 'export PATH="$HOME/.no-mistakes/bin:$PATH" # team-bootstrap'

  # A rerun with nothing to install and the gate daemon line passing restarts nothing.
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(wc -l <"$STUB_CALLS/no-mistakes-daemon.log")" 1
}

@test "tools: a failing gate daemon line restarts the daemon with nothing to install, one not running is left, and a refused restart is said and the stage goes on" {
  tools_at arch
  daemon_restart_logged

  # A daemon still running the binary the tools stage replaced, which the doctor's line fails on.
  gate_daemon_runs 4242 "$TOOL_STUBS/no-mistakes (deleted)"
  run_bin -1 team-bootstrap --stage check
  assert_contains "$(stage_lines check | grep '^doctor: FAIL')" "FAIL gate daemon: the gate's daemon (pid 4242) still runs $TOOL_STUBS/no-mistakes, deleted since it started, so its gate runs are not the no-mistakes the tool no-mistakes line checked; fix: Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "tools: running: no-mistakes daemon restart"
  assert_contains "$output" "tools: restarted the gate's daemon, so it runs the installed no-mistakes and reads your login shell's PATH again"
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" "daemon restart"

  # A pipeline refuses the restart: said with the step to take, the stage done, --force never
  # passed.
  touch "$STUB_FIXTURES/restart-refused"
  : >"$STUB_CALLS/no-mistakes-daemon.log"
  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "tools: the gate's daemon runs a pipeline (no-mistakes daemon restart: daemon is running a pipeline: wait for it to finish or pass --force), so it runs as it started until it restarts: once no gate runs, run no-mistakes daemon restart (never --force)"
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" "daemon restart"

  # A restart that fails for any other reason names no pipeline, and the stage goes on too.
  rm "$STUB_FIXTURES/restart-refused"
  touch "$STUB_FIXTURES/restart-fails"
  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "tools: the gate's daemon did not restart (no-mistakes daemon restart: Error: the unit did not start), so it may run as it started until it does: once no gate runs, run no-mistakes daemon restart (never --force)"
  [[ $output != *"runs a pipeline"* ]]
  rm "$STUB_FIXTURES/restart-fails"

  # A daemon that is not running is not restarted, installing or not.
  : >"$STUB_CALLS/no-mistakes-daemon.log"
  echo 'echo "daemon not running"' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  answer "$(lock_of no-mistakes .version_cmd)"
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" ""
  [[ $output != *"daemon restart"* ]]
}

@test "tools: a failing gate uv line or a uv install restarts the daemon, so it takes the login shell's PATH again" {
  tools_at arch
  daemon_restart_logged
  mkdir -p "$BATS_TEST_TMPDIR/no-uv"
  daemon_path "$BATS_TEST_TMPDIR/no-uv"
  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "tools: running: no-mistakes daemon restart"
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" "daemon restart"

  # With no uv the gate uv line only warns: the run that installs uv restarts the daemon too.
  : >"$STUB_CALLS/no-mistakes-daemon.log"
  answer "$(lock_of uv .version_cmd)"
  run_bin -0 team-bootstrap --stage tools
  assert_contains "$output" "uv/releases/download"
  assert_equal "$(cat "$STUB_CALLS/no-mistakes-daemon.log")" "daemon restart"
}

# rustup default <channel> logs its call and makes <channel> the default rustup toolchain list
# shows, as rustup 1.28 on marks it: rust_default_sets <channel>
rust_default_sets() {
  printf '%s\n' 'echo "rustup default $2" >>"$STUB_CALLS/rustup-init.log"' \
    'source "$REPO_ROOT/tests/helpers/doctor.bash"' \
    "answer 'rustup toolchain list' '$1-x86_64-unknown-linux-gnu (active, default)'" \
    >"$TOOL_ANSWERS/rustup/default_$1.sh"
}

@test "tools: the Rust tools install under ~/.cargo/bin in the doctor's order, the toolchain after rustup, and ~/.cargo/bin gets its rc line" {
  tools_at arch
  local name channel expected
  channel=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$REPO_ROOT/rust-toolchain.toml")
  for name in rustup cargo-nextest sccache cargo-deny; do answer "$(lock_of "$name" .version_cmd)"; done
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  answer "rustup toolchain list"
  # rustup toolchain install, run in the code checkout, installs the toolchain and its components.
  printf '%s\n' 'echo "rustup toolchain install in $PWD" >>"$STUB_CALLS/rustup-init.log"' \
    'source "$REPO_ROOT/tests/helpers/doctor.bash"' \
    "answer 'rustup toolchain list' '$channel-x86_64-unknown-linux-gnu (active)'" \
    "answer 'rustup component list --installed --toolchain $channel' \"\$(printf '%s\\n' clippy-x86_64-unknown-linux-gnu rust-analyzer-x86_64-unknown-linux-gnu rust-src rustfmt-x86_64-unknown-linux-gnu)\"" \
    >"$TOOL_ANSWERS/rustup/toolchain_install.sh"
  rust_default_sets "$channel"
  expected=$(for name in rustup cargo-nextest sccache cargo-deny; do echo "tools: would run: $(lock_of "$name" .source.arch)"; done
    echo "tools: would run: cd $CODE_CHECKOUT && rustup toolchain install"
    echo "tools: would run: rustup default $channel")
  # ~/.no-mistakes/bin is the sandbox's, off PATH; ~/.cargo/bin is there only once installed.
  run_bin -0 team-bootstrap --stage tools --dry-run
  assert_equal "$output" "$expected
tools: would run: add ~/.no-mistakes/bin to PATH in ~/.bashrc"
  assert_equal "$(install_calls)" ""

  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "${expected//would run/running}
tools: running: add ~/.no-mistakes/bin to PATH in ~/.bashrc
tools: running: add ~/.cargo/bin to PATH in ~/.bashrc"
  assert_equal "$(cat "$STUB_CALLS/rustup-init.log")" "rustup-init -y --no-modify-path --default-toolchain none --profile minimal
rustup toolchain install in $CODE_CHECKOUT
rustup default $channel"
  grep -qxF 'export PATH="$HOME/.cargo/bin:$PATH" # team-bootstrap' "$HOME/.bashrc"
  # The teamd stage's build and service, which its own test covers.
  mkdir -p "$CODE_CHECKOUT/target/release"
  printf '#!/bin/sh\necho %s\n' "'{\"installed\":true,\"active\":true,\"binary_current\":true,\"door_discord\":{\"installed\":true,\"active\":true,\"binary_current\":true}}'" >"$CODE_CHECKOUT/target/release/teamd"
  chmod +x "$CODE_CHECKOUT/target/release/teamd"
  run_bin -0 team-bootstrap --stage check
  assert_equal "$(stage_lines check | tail -n1)" "summary: set up, and this machine holds the lease"
  # Once it is on PATH, the rc file gains no second line.
  PATH=$HOME/.cargo/bin:$PATH run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(grep -c cargo "$HOME/.bashrc")" 1
}

@test "teamd: a failing teamd line builds it and ensures its service, a failing service alone is ensured, a failed build stops the run, and a passing line or none is done" {
  tools_at arch
  only_checks 036-teamd.sh
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  stub_command cargo
  # The built teamd's service is installed and current once its ensure has run.
  stub_script cargo <<'SH'
if [[ -e $STUB_FIXTURES/cargo-fails ]]; then
  echo "error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error" >&2
  exit 101
fi
mkdir -p target/release
cat >target/release/teamd <<'TEAMD'
#!/bin/sh
echo "TEAM_HOME=$TEAM_HOME $*" >>"$STUB_CALLS/teamd.log"
case $* in
  'service ensure') touch "$STUB_FIXTURES/ensured"; rm -f "$STUB_FIXTURES/door-gone"
    echo "teamd installed and started as agent-team-teamd"
    echo "door-discord installed and started as agent-team-door-discord" ;;
  'service status --json')
    up='{"installed":true,"active":true,"binary_current":true}'
    down='{"installed":false,"active":false,"binary_current":null}'
    door=$up
    if [ -e "$STUB_FIXTURES/door-gone" ]; then door=$down; fi
    if [ -e "$STUB_FIXTURES/ensured" ]; then echo "{\"installed\":true,\"active\":true,\"binary_current\":true,\"door_discord\":$door}"
    else echo "{\"installed\":false,\"active\":false,\"binary_current\":null,\"door_discord\":$down}"; fi ;;
esac
TEAMD
chmod +x target/release/teamd
echo "$PWD" >>"$STUB_CALLS/cargo.pwd"
SH
  local build="cargo build --release --locked --bin teamd --bin team --bin door-discord in $CODE_CHECKOUT"
  local ensure="$CODE_CHECKOUT/target/release/teamd service ensure"
  run_bin -0 team-bootstrap --stage teamd --dry-run
  assert_equal "$output" "teamd: would run: $build (target/release/teamd is not built)
teamd: would run: $ensure"
  assert_equal "$(stub_calls cargo)" ""

  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: running: $build (target/release/teamd is not built)
teamd: running: $ensure"
  assert_equal "$(stub_calls cargo)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  assert_equal "$(cat "$STUB_CALLS/cargo.pwd")" "$CODE_CHECKOUT"
  assert_equal "$(cat "$STUB_CALLS/teamd.log")" "TEAM_HOME=$TEAM_HOME service ensure"
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: done: target/release/teamd is not older than its sources, and agent-team-teamd and agent-team-door-discord are active and run their binaries"
  assert_equal "$(stub_calls cargo | wc -l)" 1

  # A service that is not installed, its binary current: only the ensure runs.
  rm "$STUB_FIXTURES/ensured" "$STUB_CALLS/teamd.log"
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: running: $ensure (the user service agent-team-teamd is not installed)"
  assert_equal "$(stub_calls cargo | wc -l)" 1
  assert_equal "$(grep -c 'service ensure' "$STUB_CALLS/teamd.log")" 1

  # teamd current, the door's unit gone: the same ensure puts it back.
  touch "$STUB_FIXTURES/door-gone"
  : >"$STUB_CALLS/teamd.log"
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: running: $ensure (the user service agent-team-door-discord is not installed)"
  assert_equal "$(grep -c 'service ensure' "$STUB_CALLS/teamd.log")" 1
  [[ ! -e $STUB_FIXTURES/door-gone ]]

  # A source newer than the binary, and a build that fails: the run stops with the log's lines,
  # and no ensure runs.
  : >"$STUB_CALLS/teamd.log"
  touch -d '+1 minute' "$CODE_CHECKOUT/rust-toolchain.toml"
  touch "$STUB_FIXTURES/cargo-fails"
  run_bin -1 team-bootstrap --stage teamd
  assert_contains "$output" "teamd: running: $build (target/release/teamd is older than rust-toolchain.toml)
teamd: failed (exit 1): $build (target/release/teamd is older than rust-toolchain.toml); the last lines of ~/.local/state/agent-team/bootstrap.log:"
  assert_contains "$output" "cannot build teamd: error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error; the log: $CODE_CHECKOUT/target/teamd-build.log; run cargo build --release --locked --bin teamd in $CODE_CHECKOUT"
  [[ $output != *"teamd: running: $ensure"* ]]
  assert_equal "$(grep -c 'service ensure' "$STUB_CALLS/teamd.log")" 0

  rm "$CODE_CHECKOUT/rust-toolchain.toml"
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: done: the code checkout has no rust-toolchain.toml, so no teamd to build"
}

@test "teamd: on macOS the stage builds teamd and ensures its LaunchAgent as on Linux" {
  on_macos
  tools_at macos
  only_checks 036-teamd.sh
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  stub_command cargo
  stub_script cargo <<'SH'
mkdir -p target/release
cat >target/release/teamd <<'TEAMD'
#!/bin/sh
echo "TEAM_HOME=$TEAM_HOME $*" >>"$STUB_CALLS/teamd.log"
case $* in
  'service ensure') touch "$STUB_FIXTURES/ensured"; rm -f "$STUB_FIXTURES/door-gone"
    echo "teamd installed and started as agent-team-teamd"
    echo "door-discord installed and started as agent-team-door-discord" ;;
  'service status --json')
    up='{"installed":true,"active":true,"binary_current":true}'
    down='{"installed":false,"active":false,"binary_current":null}'
    door=$up
    if [ -e "$STUB_FIXTURES/door-gone" ]; then door=$down; fi
    if [ -e "$STUB_FIXTURES/ensured" ]; then echo "{\"installed\":true,\"active\":true,\"binary_current\":true,\"door_discord\":$door}"
    else echo "{\"installed\":false,\"active\":false,\"binary_current\":null,\"door_discord\":$down}"; fi ;;
esac
TEAMD
chmod +x target/release/teamd
SH
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: running: cargo build --release --locked --bin teamd --bin team --bin door-discord in $CODE_CHECKOUT (target/release/teamd is not built)
teamd: running: $CODE_CHECKOUT/target/release/teamd service ensure"
  assert_equal "$(grep -v 'status --json' "$STUB_CALLS/teamd.log")" "TEAM_HOME=$TEAM_HOME service ensure"
  run_bin -0 team-bootstrap --stage teamd
  assert_equal "$output" "teamd: done: target/release/teamd is not older than its sources, and agent-team-teamd and agent-team-door-discord are active and run their binaries"
}

@test "tools: rustup with no default toolchain gets rust-toolchain.toml's channel as its default, and a default already set is left" {
  tools_at arch
  local channel
  channel=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$REPO_ROOT/rust-toolchain.toml")
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  mkdir -p "$HOME/.cargo/bin"
  ln "$(shared rust-cargo-proxy <<<'#!/bin/sh')" "$HOME/.cargo/bin/cargo"
  answer "rustup toolchain list" "$channel-x86_64-unknown-linux-gnu (active)"
  answer "rustup component list --installed --toolchain $channel" "$(printf '%s\n' clippy-x86_64-unknown-linux-gnu \
    rust-analyzer-x86_64-unknown-linux-gnu rust-src rustfmt-x86_64-unknown-linux-gnu)"
  rust_default_sets "$channel"
  # Every tool passes, and rustup has the pinned toolchain but no default.
  PATH=$HOME/.cargo/bin:$PATH run_bin -0 team-bootstrap --stage tools --dry-run
  assert_equal "$output" "tools: would run: rustup default $channel
tools: done: every tool is at its pin or above its minimum"
  PATH=$HOME/.cargo/bin:$PATH run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: running: rustup default $channel
tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(cat "$STUB_CALLS/rustup-init.log")" "rustup default $channel"
  # Then, or with another default Daniel set, nothing changes it.
  PATH=$HOME/.cargo/bin:$PATH run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  answer "rustup toolchain list" "stable-x86_64-unknown-linux-gnu (default)
$channel-x86_64-unknown-linux-gnu (active)"
  PATH=$HOME/.cargo/bin:$PATH run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(cat "$STUB_CALLS/rustup-init.log")" "rustup default $channel"
}

@test "tools: a Linux account that is no administrator gets rootless Docker from its helper, and an administrator or a Mac never does" {
  local helper=$CODE_CHECKOUT/bin/lib/rootless-docker shown
  shown=$helper
  [[ $helper != "$HOME"/* ]] || shown="~${helper#"$HOME"}"
  stand_in_rootless_docker
  tools_at arch
  printf 'exit 1\n' >"$TOOL_ANSWERS/docker/info_--format_{{.ServerVersion}}_{{.SecurityOptions}}.sh"
  # An administrator's daemon is theirs to start.
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  not_an_administrator
  run_bin -0 team-bootstrap --stage tools --dry-run
  assert_equal "$(tail -n1 <<<"$output")" "tools: would run: $shown install"
  [ ! -e "$STUB_CALLS/rootless-docker.log" ]
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$(tail -n1 <<<"$output")" "tools: running: $shown install"
  assert_equal "$(cat "$STUB_CALLS/rootless-docker.log")" "install"
  # The check stage lists it as no step of Daniel's.
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep -c '^Daniel [0-9]*: docker:')" 0
  assert_contains "$(stage_lines check)" "; fix: $shown install"
  # A Mac's account that is no administrator has Docker Desktop, daemon answering or not.
  on_macos
  tools_at macos
  account_groups team staff
  run_bin -0 team-bootstrap --stage tools
  assert_equal "$output" "tools: done: every tool is at its pin or above its minimum"
  assert_equal "$(cat "$STUB_CALLS/rootless-docker.log")" "install"
}

@test "check lists each failing secret with its reason, so a wrong mode is never called missing" {
  tools_at arch
  chmod 644 "$HOME/$(jq -r '.secrets[0].target' "$TEAM_HOME/machine/secrets.json")"
  rm "$HOME/$(jq -r '.secrets[1].target' "$TEAM_HOME/machine/secrets.json")"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: with the 1Password app signed in and its CLI integration on, in your own terminal, not through an agent: $CODE_CHECKOUT/bin/team-secrets restore (discord-bot-env: mode 644; discord-access-json: missing)"
}

@test "check puts a worker login whose file is not on this machine in the secrets step, beside any failing secret" {
  tools_at arch
  worker_login_on team-bot
  rm "$HOME/.config/agent-team/gh-worker/hosts.yml"
  run_bin -1 team-bootstrap --stage check
  # shellcheck disable=SC2088 # ~ is part of the step as the script prints it
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: with the 1Password app signed in and its CLI integration on, in your own terminal, not through an agent: $CODE_CHECKOUT/bin/team-secrets restore (worker-github-login: ~/.config/agent-team/gh-worker/hosts.yml is missing)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
  # Named once, beside another failing secret.
  rm "$HOME/$(jq -r '.secrets[1].target' "$TEAM_HOME/machine/secrets.json")"
  run_bin -1 team-bootstrap --stage check
  # shellcheck disable=SC2088 # ~ is part of the step as the script prints it
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: with the 1Password app signed in and its CLI integration on, in your own terminal, not through an agent: $CODE_CHECKOUT/bin/team-secrets restore (discord-access-json: missing; worker-github-login: ~/.config/agent-team/gh-worker/hosts.yml is missing)"
}

@test "check puts a records login whose file is not usable in the secrets step, named once, and no other FAIL of its line" {
  tools_at arch
  local token=$HOME/.config/agent-team/records-token manifest=$TEAM_HOME/machine/secrets.json step
  step="Daniel 1: secrets: with the 1Password app signed in and its CLI integration on, in your own terminal, not through an agent: $CODE_CHECKOUT/bin/team-secrets restore"
  rm "$token"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "$step (records-token: missing)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
  # The secrets line finds an empty file too, so the step still names it once.
  : >"$token"
  chmod 600 "$token"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "$step (records-token: empty)"
  # A manifest with no entry of that name yet has no such line: the reason is the login line's.
  rm "$token"
  jq '.secrets |= map(select(.id != "records-token"))' "$manifest" >"$BATS_TEST_TMPDIR/manifest"
  cp "$BATS_TEST_TMPDIR/manifest" "$manifest"
  run_bin -1 team-bootstrap --stage check
  # shellcheck disable=SC2088 # ~ is part of the step as the script prints it
  assert_contains "$(stage_lines check | grep '^Daniel')" "records-token: the records login is not usable here: ~/.config/agent-team/records-token is missing)"
  # A config that is not the records login's is the machine stage's, not Daniel's.
  records_login_on
  git -C "${TEAM_HOME:?}" config --local --unset credential.useHttpPath
  run_bin -1 team-bootstrap --stage check
  [[ $(stage_lines check | grep '^Daniel') != *records-token* ]]
  assert_contains "$output" "check: doctor: FAIL team home login: "
}

@test "check leaves any other FAIL of the worker login line out of the secrets step, and names it with the other failures" {
  tools_at arch
  worker_login_on team-bot
  # The file is there, so the line fails at an earlier step than the one the secrets step answers.
  # teamd serves CODE_CHECKOUT and its lease reads the same constant, so the lease line fails too.
  printf '%s\n' 'login=team-bot' 'login=other' >"$CODE_CHECKOUT/bin/lib/worker-login"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" ""
  assert_contains "$output" "check: doctor: FAIL worker login: "
  assert_contains "$output" "; fix: give bin/lib/worker-login its one line through a PR to dev"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: besides Daniel's steps above, these failed: worker login, lease; fix them as their doctor lines say, then team-bootstrap again"
}

@test "check names Daniel's /discord:access step while #coordinator lets in others; a missing access.json is the secrets step's alone" {
  tools_at arch
  access_json "[\"$DANIEL_ID\"]" '[]'
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: discord access: Daniel runs /discord:access group add 1562486564871995482 --no-mention --allow <their id> in their own Claude Code session (#coordinator's group allowFrom is empty, so any server member's message there or in a task thread reaches the coordinator)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
  rm "$HOME/.claude/channels/discord/access.json"
  run_bin -1 team-bootstrap --stage check
  assert_equal "$(stage_lines check | grep '^Daniel')" "Daniel 1: secrets: with the 1Password app signed in and its CLI integration on, in your own terminal, not through an agent: $CODE_CHECKOUT/bin/team-secrets restore (discord-access-json: missing)"
  assert_equal "$(stage_lines check | tail -n1)" "summary: not set up yet: only Daniel's steps above are left; then team-bootstrap again"
}

@test "projects are cloned from https://github.com/<repo>.git to their registry paths; a task directory git ignores is left alone; the gate and its scratch exclude are only no-mistakes'" {
  tools_at arch
  # site ignores its task directory itself.
  local work=$BATS_TEST_TMPDIR/site-work
  git clone -q "$BATS_TEST_TMPDIR/origin/site.git" "$work"
  echo /.scratch/ >"$work/.gitignore"
  git -C "${work:?}" add .gitignore
  git -C "${work:?}" commit -q -m "chore: ignore the task directory"
  git -C "${work:?}" push -q origin HEAD
  rm -rf "${CONVENTIONER:?}" "${SITE:?}"
  : >"$STUB_FIXTURES/gates"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines projects)" "running: git clone -q https://github.com/Chan-Software-Services/Conventioner.git ~/projects/Conventioner
running: echo /.scratch/task/ >>~/projects/Conventioner/.git/info/exclude
running: echo /.scratch/gate/ >>~/projects/Conventioner/.git/info/exclude
running: cd ~/projects/Conventioner && no-mistakes init
conventioner is set up in ~/projects/Conventioner
running: git clone -q https://github.com/owner/site.git ~/projects/site
running: echo /.claude/worktrees/ >>~/projects/site/.git/info/exclude
site is set up in ~/projects/site"
  assert_equal "$(git -C "${CONVENTIONER:?}" remote get-url origin)" https://github.com/Chan-Software-Services/Conventioner.git
  assert_equal "$(git -C "${SITE:?}" remote get-url origin)" https://github.com/owner/site.git
  assert_equal "$(cat "$SITE/.git/info/exclude" | grep -c scratch)" 0
  # A gate agent's leftover scratch is no untracked file a gate commit could take.
  mkdir -p "$CONVENTIONER/.scratch/gate/web.Ab12Cd"
  touch "$CONVENTIONER/.scratch/gate/web.Ab12Cd/file"
  assert_equal "$(git -C "${CONVENTIONER:?}" status --porcelain)$(git -C "${SITE:?}" status --porcelain)" ""
  # The new clones keep their auto memory in the team home, which the config stage sets up.
  assert_equal "$(stage_lines config)" "running: team-config apply"
  assert_equal "$(jq -r .autoMemoryDirectory "$SITE/.claude/settings.local.json")" "$TEAM_HOME/memory/site"
  [[ $output != *"WARN memory"* ]]

  # An origin set elsewhere is put back to the exact URL treehouse names its pool from.
  git -C "${SITE:?}" remote set-url origin git@github.com:owner/site.git
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines projects)" "running: git -C ~/projects/site remote set-url origin https://github.com/owner/site.git
site is set up in ~/projects/site"
}

@test "an origin on a moved repository's old owner is set to the new one, but a treehouse project's stops the run as Daniel's pool move" {
  tools_at arch
  register intone Chan-Software-Services/intone_app direct-pr git
  local intone=$HOME/projects/intone_app old=https://github.com/chanjdaniel/Conventioner.git
  # Its git pool's exclude is in place, as an earlier run left it, so only the origin is set up.
  echo /.claude/worktrees/ >>"$intone/.git/info/exclude"
  git -C "${intone:?}" remote set-url origin git@github.com:chanjdaniel/intone_app.git
  run_bin -0 team-bootstrap --stage projects
  assert_equal "$(stage_lines projects)" "running: git -C ~/projects/intone_app remote set-url origin https://github.com/Chan-Software-Services/intone_app.git
intone is set up in ~/projects/intone_app"
  assert_equal "$(git -C "${intone:?}" remote get-url origin)" https://github.com/Chan-Software-Services/intone_app.git

  # Conventioner's pool is named from its origin, so its origin is left for the pool move.
  git -C "${CONVENTIONER:?}" remote set-url origin "$old"
  run_bin -1 team-bootstrap --stage projects
  assert_equal "$(stage_lines projects)" "Daniel: move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git (origin $old, a repository that moved to Chan-Software-Services/Conventioner)"
  assert_equal "$(git -C "${CONVENTIONER:?}" remote get-url origin)" "$old"
  # Another origin of a treehouse project, on no moved repository, is set as before.
  git -C "${CONVENTIONER:?}" remote set-url origin git@github.com:Chan-Software-Services/Conventioner.git
  run_bin -0 team-bootstrap --stage projects
  assert_equal "$(stage_lines projects | head -n1)" "running: git -C ~/projects/Conventioner remote set-url origin https://github.com/Chan-Software-Services/Conventioner.git"
}

@test "an origin already on the new owner of a repository the registry still names by its old one is left as it is, naming the registry edit" {
  tools_at arch
  register intone chanjdaniel/intone_app direct-pr git
  local intone=$HOME/projects/intone_app url
  # Its git pool's exclude is in place, as an earlier run left it, so only the origin is set up.
  echo /.claude/worktrees/ >>"$intone/.git/info/exclude"
  for url in https://github.com/Chan-Software-Services/intone_app.git git@github.com:chan-software-services/intone_app.git; do
    git -C "${intone:?}" remote set-url origin "$url"
    run_bin -0 team-bootstrap --stage projects
    assert_equal "$(stage_lines projects)" "left the origin $url as it is: it is on Chan-Software-Services/intone_app, where the registry's chanjdaniel/intone_app moved; set intone's repo = \"Chan-Software-Services/intone_app\" in projects.toml, as team project --check names it
intone is set up in ~/projects/intone_app"
    assert_equal "$(git -C "${intone:?}" remote get-url origin)" "$url"
  done
  # An origin still on the old owner, in another form than the registry's URL, is no origin on the
  # new one: a treehouse project's stops the run as Daniel's pool move, as before.
  sed -i 's#^repo = "Chan-Software-Services/Conventioner"$#repo = "chanjdaniel/Conventioner"#' "$TEAM_HOME/projects.toml"
  for url in git@github.com:chanjdaniel/Conventioner.git https://github.com/chanjdaniel/Conventioner; do
    git -C "${CONVENTIONER:?}" remote set-url origin "$url"
    run_bin -1 team-bootstrap --stage projects
    assert_equal "$(stage_lines projects)" "Daniel: move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git (origin $url, a repository that moved to Chan-Software-Services/Conventioner)"
    assert_equal "$(git -C "${CONVENTIONER:?}" remote get-url origin)" "$url"
  done
}

@test "a git pool's slots inside the checkout are ignored there once, so they never show as untracked in it" {
  tools_at arch
  register fork owner/fork direct-pr git projects/fork/.claude/worktrees/1 projects/fork/.claude/worktrees/2
  local fork=$HOME/projects/fork
  rm -rf "${fork:?}"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines projects)" "running: git clone -q https://github.com/owner/fork.git ~/projects/fork
running: echo /.scratch/task/ >>~/projects/fork/.git/info/exclude
running: echo /.claude/worktrees/ >>~/projects/fork/.git/info/exclude
fork is set up in ~/projects/fork"
  git -C "${fork:?}" worktree add -q "$fork/.claude/worktrees/1"
  assert_equal "$(git -C "${fork:?}" status --porcelain)" ""
  # A dry run says so before the clone.
  rm -rf "${fork:?}"
  run_bin -1 team-bootstrap --dry-run
  assert_contains "$output" "projects: would then set up fork's task directory exclude, its pool's exclude"
}

@test "a git pool that lists no slots still has .claude/worktrees/ ignored, where team-open makes its worktrees" {
  tools_at arch
  register bare owner/bare direct-pr git
  local bare=$HOME/projects/bare
  rm -rf "${bare:?}"
  run_bin -1 team-bootstrap --dry-run
  assert_contains "$output" "projects: would then set up bare's task directory exclude, its pool's exclude"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines projects)" "running: git clone -q https://github.com/owner/bare.git ~/projects/bare
running: echo /.scratch/task/ >>~/projects/bare/.git/info/exclude
running: echo /.claude/worktrees/ >>~/projects/bare/.git/info/exclude
bare is set up in ~/projects/bare"
  git -C "${bare:?}" worktree add -q "$bare/.claude/worktrees/1"
  assert_equal "$(git -C "${bare:?}" status --porcelain)" ""
  # A treehouse pool's checkout gets no such line.
  assert_equal "$(grep -c worktrees "$CONVENTIONER/.git/info/exclude" || true)" 0
}

@test "config: the plugins first, apply only to add what is missing, and Discord off; a file changed here is Daniel's call" {
  tools_at arch
  # Discord on, mongodb-atlas missing.
  echo '[{"id": "discord@claude-plugins-official", "scope": "user", "enabled": true}]' >"$STUB_FIXTURES/plugins.json"
  rm -rf "${HOME:?}/.claude/skills/tdd"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines config)" "running: claude plugin install mongodb-atlas@claude-plugins-official --scope user
running: team-config apply
running: claude plugin disable discord@claude-plugins-official --scope user"
  [[ -f $HOME/.claude/skills/tdd/SKILL.md ]]
  assert_contains "$output" "check: Daniel 1: restart: exit this Claude Code session"

  # settings.json changed here: apply would replace it, so nothing is applied and it is listed.
  echo '{"model": "sonnet"}' >"$HOME/.claude/settings.json"
  rm -rf "${HOME:?}/.claude/skills/tdd"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines config)" "left as it is: settings.json differs here, and whether to apply or capture is Daniel's call
nothing to add: what differs is Daniel's call (the check stage lists it)"
  [[ ! -e $HOME/.claude/skills/tdd ]]
  assert_equal "$(jq -r .model "$HOME/.claude/settings.json")" sonnet
  assert_contains "$output" "check: Daniel 2: config: team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's) (settings.json differs, skill tdd missing)"
}

@test "the heartbeat is left disabled on a machine that does not hold the lease, and the lease is never taken" {
  tools_at arch
  make_machine laptop
  "$REPO_ROOT/bin/team" lease release >/dev/null
  on_machine laptop "$REPO_ROOT/bin/team" lease take >/dev/null
  local lease
  lease=$(git -C "${BATS_TEST_TMPDIR:?}/origin/agent-team.git" rev-parse lease)
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines heartbeat)" "running: team-timers disable"
  [[ ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  assert_equal "$(tail -n1 <<<"$output")" "check: summary: ready as a standby; team-load-check proves a worker here, and to move the team here run team-resume --wait here, then say \"hand off\" to the coordinator on laptop once it says this machine is ready"
  run_bin -0 team-bootstrap
  assert_equal "$(stage_lines heartbeat)" "done: disabled until this machine takes the lease (team-resume enables it)"
  assert_equal "$(git -C "${BATS_TEST_TMPDIR:?}/origin/agent-team.git" rev-parse lease)" "$lease"
}

# The team home history line's reason and fix for the sandbox's team home, as the doctor says them.
history_reason() {
  echo "$TEAM_HOME shares no history with origin's dev, so its history was rewritten since it was cloned (the records rewrite of 2026-10-28, say), and nothing should read or pull it"
}
history_fix() {
  echo "re-clone it, keeping this one aside, as sops/records-rewrite.md step 10 says: mv $TEAM_HOME $TEAM_HOME.pre-rewrite, a fresh clone of dev with lease added, its records guard, team-bootstrap --stage machine, and the ignored files carried over; never git pull into this clone"
}

@test "machine: the team home is fetched and the doctor asked for its history line alone; no common history stops the run as Daniel's re-clone, before any later stage" {
  tools_at arch
  local home=$TEAM_HOME before logins
  rewrite_origin_dev
  before=$(git -C "${home:?}" rev-parse refs/remotes/origin/dev)
  # A dry run fetches nothing, so the line reads origin's dev as last fetched.
  run_bin -0 team-bootstrap --stage machine --dry-run
  assert_equal "$(stage_lines machine | tail -n2)" "would run: git -C $home fetch origin
done: the team home shares history with origin's dev"
  assert_equal "$(git -C "${home:?}" rev-parse refs/remotes/origin/dev)" "$before"
  # A run fetches the rewritten dev and stops there, so no later stage (config's apply above all)
  # reads the old records.
  logins=$(grep -c '"auth","status","--json"' "$STUB_CALLS/claude.log")
  run_bin -1 team-bootstrap
  assert_equal "$(stage_lines machine | tail -n2)" "running: git -C $home fetch origin
Daniel: $(history_fix) ($(history_reason)); then team-bootstrap again"
  assert_equal "$(tail -n1 <<<"$output")" "machine: Daniel: $(history_fix) ($(history_reason)); then team-bootstrap again"
  [[ $output != *"packages: "* && $output != *"config: "* ]]
  assert_equal "$(git -C "${home:?}" rev-parse refs/remotes/origin/dev)" "$(git -C "${BATS_TEST_TMPDIR:?}/origin/agent-team.git" rev-parse dev)"
  # The whole doctor ran once, before the stages; the history line's doctor asked no login.
  assert_equal "$(grep -c '"auth","status","--json"' "$STUB_CALLS/claude.log")" "$((logins + 1))"
  assert_equal "$(install_calls)" ""
}

@test "machine: a fetch of the team home that fails is said on one line, and its history read as last fetched" {
  tools_at arch
  local home=$TEAM_HOME gone=$BATS_TEST_TMPDIR/gone.git
  git -C "${home:?}" remote set-url origin "$gone"
  run_bin -0 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | tail -n3)" "running: git -C $home fetch origin
could not fetch the team home (fatal: '$gone' does not appear to be a git repository), so its history is read as it was last fetched
done: the team home shares history with origin's dev"
  # A rewrite fetched before the fetch failed still stops the stage.
  git -C "${home:?}" remote set-url origin "$BATS_TEST_TMPDIR/origin/agent-team.git"
  rewrite_origin_dev
  git -C "${home:?}" fetch -q origin
  git -C "${home:?}" remote set-url origin "$gone"
  run_bin -1 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | tail -n3)" "running: git -C $home fetch origin
could not fetch the team home (fatal: '$gone' does not appear to be a git repository), so its history is read as it was last fetched
Daniel: $(history_fix) ($(history_reason)); then team-bootstrap again"
}

@test "machine: the team home's own helpers for the records repository's URL are set to the records login's, worker login on or off, and a second run says nothing of them" {
  tools_at arch
  local home=$TEAM_HOME key=credential.https://github.com/Chan-Software-Services/agent-team-records.git.helper
  local host=credential.https://github.com.helper helper set_them
  helper=$(git -C "${home:?}" config --local --get-all "$key" | tail -n1)
  set_them="{ git -C $home config --local --unset-all $host || [ \$? = 5 ]; } && { git -C $home config --local --unset-all $key || [ \$? = 5 ]; } && git -C $home config --local --add $key '' && git -C $home config --local --add $key ${helper@Q} && git -C $home config --local credential.useHttpPath true"
  # A team home with helpers of its own for github.com as a whole and one for the URL, and the
  # global config's, which stays.
  git -C "${home:?}" config --local --unset-all "$key"
  git -C "${home:?}" config --local --unset credential.useHttpPath
  git -C "${home:?}" config --local --add "$host" ''
  git -C "${home:?}" config --local --add "$host" "$helper"
  git -C "${home:?}" config --local --add "$key" store
  git config --global --add "$host" '!gh auth git-credential'
  run_bin -0 team-bootstrap --stage machine --dry-run
  assert_equal "$(stage_lines machine | grep -F "$key")" "would run: $set_them"
  assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" store
  run_bin -0 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | grep -F "$key")" "running: $set_them"
  assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" "
$helper"
  run -1 git -C "${home:?}" config --local --get-all "$host"
  assert_equal "$(git -C "${home:?}" config --local --get credential.useHttpPath)" true
  assert_equal "$(git config --global --get-all "$host")" '!gh auth git-credential'
  # A second run changes nothing and says nothing of them.
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *"$key"* && $output != *"team home login"* ]]
  # With no value at all, and with the worker login on, the stage sets them the same way.
  git -C "${home:?}" config --local --unset-all "$key"
  git -C "${home:?}" config --local --unset credential.useHttpPath
  worker_login_on
  run_bin -0 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | grep -F "$key")" "running: $set_them"
  assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" "
$helper"
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *"$key"* ]]
  # A half-set config: the two values there, but a host-wide helper of its own, then no
  # credential.useHttpPath, then a third value.
  local half
  for half in "--add $host store" "--unset credential.useHttpPath" "--add $key store"; do
    # shellcheck disable=SC2086 # the words of a git config call
    git -C "${home:?}" config --local $half
    run_bin -0 team-bootstrap --stage machine
    assert_equal "$(stage_lines machine | grep -F "$key")" "running: $set_them"
    assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" "
$helper"
    run -1 git -C "${home:?}" config --local --get-all "$host"
    assert_equal "$(git -C "${home:?}" config --local --get credential.useHttpPath)" true
  done
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *"$key"* ]]
  # A push URL of origin that spells the records repository's URL another way is set to that URL.
  local url=https://github.com/Chan-Software-Services/agent-team-records.git
  git -C "${home:?}" remote set-url --push origin "${url%.git}"
  run_bin -0 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | grep -F 'remote set-url')" "running: git -C $home remote set-url --push origin $url"
  assert_equal "$(git -C "${home:?}" remote get-url --push origin)" "$url"
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *'remote set-url'* && $output != *"$key"* ]]
  # An origin that holds several push URLs, which git remote set-url refuses to overwrite, is named
  # as Daniel's step with the command that sets the one, after the helpers are set, not before them.
  git -C "${home:?}" config --local --unset-all "$key"
  git -C "${home:?}" config --local --unset credential.useHttpPath
  git -C "${home:?}" config --local --replace-all remote.origin.pushurl "${url%.git}"
  git -C "${home:?}" config --local --add remote.origin.pushurl "$url"
  run_bin -1 team-bootstrap --stage machine
  assert_equal "$(stage_lines machine | grep -F -e "$key" -e Daniel:)" "running: $set_them
Daniel: the team home's origin holds 2 push URLs (${url%.git} $url), so git remote set-url cannot set the records repository's, which alone its helpers answer for: git -C $home config --local --replace-all remote.origin.pushurl $url; then team-bootstrap again"
  assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" "
$helper"
  assert_equal "$(git -C "${home:?}" config --local --get-all remote.origin.pushurl | wc -l)" 2
  git -C "${home:?}" config --local --replace-all remote.origin.pushurl "$url"
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *'Daniel:'* ]]
  # A global rewrite of that URL, which git remote set-url cannot clear, is named as Daniel's step
  # with the command that removes it.
  local scp="git""@github.com:"
  git config --global "url.${scp}.insteadOf" https://github.com/
  run_bin -1 team-bootstrap --stage machine
  [[ $(stage_lines machine | grep -F Daniel:) == "Daniel: git's config rewrites the team home's origin $url to ${scp}${url#https://github.com/}, "*": git config --file $HOME/.gitconfig --fixed-value --unset url.${scp}.insteadOf https://github.com/; then team-bootstrap again" ]]
  git config --file "$HOME/.gitconfig" --fixed-value --unset "url.${scp}.insteadOf" https://github.com/
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *'Daniel:'* ]]
}

@test "machine: with the records login's file not usable, the team home's git login is left as it is and the stage says why" {
  tools_at arch
  local home=$TEAM_HOME key=credential.https://github.com/Chan-Software-Services/agent-team-records.git.helper
  local host=credential.https://github.com.helper token=$HOME/.config/agent-team/records-token before
  local restore="Daniel's own terminal: team-secrets restore, then team-bootstrap --stage machine"
  local url=https://github.com/Chan-Software-Services/agent-team-records.git
  git -C "${home:?}" config --local --unset-all "$key"
  git -C "${home:?}" config --local --add "$key" store
  git -C "${home:?}" config --local --add "$host" store
  git -C "${home:?}" config --local --unset credential.useHttpPath
  before=$(git -C "${home:?}" config --local --list)
  chmod 644 "$token"
  run_bin -0 team-bootstrap --stage machine
  # shellcheck disable=SC2088 # ~ is part of the line as the script prints it
  assert_equal "$(stage_lines machine | grep -F 'git login')" "the team home's git login is left as it is: ~/.config/agent-team/records-token is mode 644, not 600; $restore"
  assert_equal "$(git -C "${home:?}" config --local --list)" "$before"
  # An origin spelled another way is set all the same.
  rm "$token"
  git -C "${home:?}" remote set-url --push origin "${url%.git}"
  run_bin -0 team-bootstrap --stage machine
  # shellcheck disable=SC2088 # ~ is part of the line as the script prints it
  assert_equal "$(stage_lines machine | grep -F -e 'git login' -e set-url)" "the team home's git login is left as it is: ~/.config/agent-team/records-token is missing; $restore
running: git -C $home remote set-url --push origin $url"
  assert_equal "$(git -C "${home:?}" config --local --get-all "$key")" store
  assert_equal "$(git -C "${home:?}" config --local --get-all "$host")" store
  # With the two values there already and the file gone, the stage has nothing to say of them.
  records_login_on
  run_bin -0 team-bootstrap --stage machine
  rm "$token"
  run_bin -0 team-bootstrap --stage machine
  [[ $output != *"git login is left"* && $output != *"$key"* ]]
}
