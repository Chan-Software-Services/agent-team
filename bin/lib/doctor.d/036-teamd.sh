# teamd        The code checkout's target/release/teamd, the binary the scripts run
#               (bin/lib/teamd.sh): it passes when it is built and not older than any of its
#               sources (crates/, Cargo.toml, Cargo.lock, rust-toolchain.toml and
#               bin/lib/repo-moves.json), and fails when it is missing or older than one, naming
#               which, the fix `cd <code checkout> && cargo build --release --locked --bin teamd`.
#               It never builds, and TEAM_TEAMD does not change it. No line without a
#               rust-toolchain.toml, as the toolchain's own line.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin, the doctor's

teamd_code=$(dirname "$bin")
if [[ -f $teamd_code/rust-toolchain.toml ]]; then
  if teamd_why=$(teamd_stale); then
    report teamd FAIL "$teamd_why" "cd $(tilde "$teamd_code") && cargo build --release --locked --bin teamd"
  else
    report teamd PASS "target/release/teamd is not older than its sources"
  fi
fi
