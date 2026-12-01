#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the teamd line, whether the code checkout's target/release/teamd is built and not
# older than its sources; tests/teamd-build.bats covers bin/lib/teamd.sh itself.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 036-teamd.sh
  tools_at arch
  # The code checkout's sources, each a file of the test's own, so a test sets its time.
  mkdir -p "$CODE_CHECKOUT/crates/teamd/src"
  echo 'fn main() {}' >"$CODE_CHECKOUT/crates/teamd/src/main.rs"
  echo '[workspace]' >"$CODE_CHECKOUT/Cargo.toml"
  echo '# lock' >"$CODE_CHECKOUT/Cargo.lock"
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  rm "$CODE_CHECKOUT/bin/lib/repo-moves.json"
  cp "$REPO_ROOT/bin/lib/repo-moves.json" "$CODE_CHECKOUT/bin/lib/repo-moves.json"
  find "$CODE_CHECKOUT/crates" "$CODE_CHECKOUT/Cargo.toml" "$CODE_CHECKOUT/Cargo.lock" \
    "$CODE_CHECKOUT/rust-toolchain.toml" "$CODE_CHECKOUT/bin/lib/repo-moves.json" -exec touch -d '2 hours ago' {} +
  fix="cd $CODE_CHECKOUT && cargo build --release --locked --bin teamd"
}

# The checkout's teamd, built an hour ago.
built() {
  mkdir -p "$CODE_CHECKOUT/target/release"
  printf '#!/bin/sh\n' >"$CODE_CHECKOUT/target/release/teamd"
  chmod +x "$CODE_CHECKOUT/target/release/teamd"
  touch -d '1 hour ago' "$CODE_CHECKOUT/target/release/teamd"
}

@test "the teamd line passes when target/release/teamd is not older than its sources" {
  built
  run_bin -0 team-doctor
  assert_equal "$output" "PASS teamd: target/release/teamd is not older than its sources"
  # Whatever TEAM_TEAMD names: the line is the code checkout's binary.
  TEAM_TEAMD=/nowhere/teamd run_bin -0 team-doctor
  assert_equal "$output" "PASS teamd: target/release/teamd is not older than its sources"
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while a bare touch writes the real one.
# bats test_tags=wall-clock
@test "the teamd line fails on a missing or stale binary, naming the build command, and builds nothing" {
  stub_command cargo
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is not built; fix: $fix"
  built
  touch "$CODE_CHECKOUT/Cargo.lock"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than Cargo.lock; fix: $fix"
  touch -d '3 hours ago' "$CODE_CHECKOUT/Cargo.lock"
  touch "$CODE_CHECKOUT/crates/teamd/src/main.rs"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than crates/teamd/src/main.rs; fix: $fix"
  assert_equal "$(stub_calls cargo)" ""
  # The code checkout under HOME is named by ~, as on a machine.
  mv "$CODE_CHECKOUT" "$HOME/agent-team"
  CODE_CHECKOUT=$HOME/agent-team run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than crates/teamd/src/main.rs; fix: cd ~/agent-team && cargo build --release --locked --bin teamd"
}

@test "the teamd line is skipped without a rust-toolchain.toml" {
  rm "$CODE_CHECKOUT/rust-toolchain.toml"
  run_bin -0 team-doctor
  assert_equal "$output" ""
}
