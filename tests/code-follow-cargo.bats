#!/usr/bin/env bats
# A follow of the code checkout with the real cargo, on a copy of this repository: what the binaries
# it installs take for their code directory, which the stub cargo of every other test cannot show.
# It builds the workspace from nothing, a minute or more, so it runs only with
# AGENT_TEAM_REAL_CARGO=1 set, as CI's toolkits job sets it.

# The helpers would build this checkout's teamd and team for the other tests; this one runs only
# the binaries it builds itself.
TEAM_TEAMD=${TEAM_TEAMD:-$(type -P false)} TEAM_CLI=${TEAM_CLI:-$(type -P false)}
export TEAM_TEAMD TEAM_CLI

load helpers/common

setup() {
  [[ ${AGENT_TEAM_REAL_CARGO:-} == 1 ]] || skip "it builds with the real cargo; set AGENT_TEAM_REAL_CARGO=1"
  local rustup=${RUSTUP_HOME:-$HOME/.rustup} cargo_home=${CARGO_HOME:-$HOME/.cargo}
  sandbox
  export RUSTUP_HOME=$rustup CARGO_HOME=$cargo_home
  fake_service_managers

  code=$HOME/agent-team
  mkdir -p "$code"
  git -C "${REPO_ROOT:?}" ls-files -z | tar -C "$REPO_ROOT" --null -T - -cf - | tar -C "$code" -xf -
  git -C "${code:?}" init -q -b dev
  git -C "${code:?}" add -A
  git -C "${code:?}" commit -q -m "chore: the repository"
  echo >>"$code/crates/teamd/src/main.rs"
  git -C "${code:?}" commit -q -am "feat: change teamd"
  to_come=$(git -C "${code:?}" rev-parse HEAD)
  git -C "${code:?}" reset -q --hard HEAD~1
}

@test "binaries a follow installs take the checkout for their code directory, not the copy they were built in" {
  run -0 bash -c 'source "$1/bin/lib/teamd.sh" && teamd_prebuild "$2" && teamd_move "$2" 1' _ "$code" "$to_come"
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$to_come"

  # The units the ensure writes name the checkout's own binaries.
  env -u TEAM_TEAMD "$code/target/release/teamd" service ensure
  local units=$HOME/.config/systemd/user
  assert_equal "$(grep -h '^ExecStart=' "$units/agent-team-teamd.service" "$units/agent-team-door-discord.service")" \
    "ExecStart=$code/target/release/teamd serve
ExecStart=$code/target/release/door-discord serve"

  # No binary holds the copy's path: teamd's scripts and worker login, door-discord's channels and
  # team's library are all the checkout's.
  local binary
  for binary in teamd team door-discord; do
    run grep -acF "$code/target/next" "$code/target/release/$binary"
    assert_equal "$binary $output" "$binary 0"
  done
}
