#!/usr/bin/env bats
# tests/crate-rules, the crate rules of docs/rust-core.md held to the workspace's dependency graph:
# a clean workspace (with a dev dependency and crates.io dependencies that would break a rule were
# they read) passes, a fixture under tests/fixtures/crate-rules/ that breaks a row is named by
# crate, dependency and what the crate may depend on, a member that no row names is refused, cargo
# metadata is read with its flags in the checkout's root, and a failing cargo, a missing file and a
# malformed command line are refused.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/crate-rules

# named <fixture> <line>...: the fixture fails with these lines and no other.
named() {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/$1"
  assert_equal "$output" "$(printf '%s\n' "${@:2}")"
  assert_equal "$stderr" ""
}

@test "a workspace that keeps every rule passes with no output, its dev and crates.io dependencies not read" {
  run -0 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/clean.json"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "team-model depending on a member is named" {
  named model.json "team-model depends on team-platform: team-model depends on no member"
}

@test "team-api depending on the core or an adapter is named, once for each" {
  named wiring.json \
    "team-api depends on team-core: team-api depends on team-model alone" \
    "team-api depends on team-platform-linux: team-api depends on team-model alone"
}

@test "team-guard depending on a port is named" {
  named guard.json "team-guard depends on team-platform: team-guard depends on team-model alone"
}

@test "team-harness depending on a port but team-platform is named" {
  named harness.json "team-harness depends on team-vcs: team-harness depends on team-model and team-platform alone"
}

@test "a port depending on an adapter, as a build dependency, is named" {
  named port.json "team-clock depends on team-platform-linux: a port depends on team-model alone"
}

@test "team-core depending on an adapter is named" {
  named core.json "team-core depends on team-platform-linux: team-core depends on team-model and the ports alone"
}

@test "an adapter depending on another adapter is named, a fetch adapter too" {
  named adapter.json \
    "team-platform-linux depends on harness-claude-code: an adapter depends on team-model and the ports alone"
  named fetch.json "fetch-http depends on team-platform-linux: an adapter depends on team-model and the ports alone"
}

@test "an adapter depending on team-core is named" {
  named adapter-core.json "vcs-github depends on team-core: an adapter depends on team-model and the ports alone"
}

@test "a door depending on a member but team-api is named, once for each" {
  named door.json \
    "door-discord depends on team-core: a door depends on team-api alone" \
    "door-discord depends on team-model: a door depends on team-api alone"
}

@test "team-cli depending on teamd is named, with all it may depend on" {
  named cli.json \
    "team-cli depends on teamd: team-cli depends on team-api, team-guard, team-model, team-core, team-platform, team-clock, team-fetch, team-vcs, fetch-sites, harness-claude-code, vcs-github, comment-check and the OS's adapters alone"
}

@test "a member that no row names is refused" {
  named no-row.json "team-extra: no row of the crate rules names it (docs/rust-core.md, Crates and their rules)"
}

@test "comment-check depending on a member is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/comment-check.json"
  assert_equal "$output" "comment-check depends on team-model: comment-check depends on no member"
}

@test "with no file it reads cargo metadata, offline, locked and without dependencies, in the checkout's root" {
  stub_command cargo
  stub_script cargo <<SH
echo "\$PWD" >"\$STUB_CALLS/cargo.pwd"
cat "$fixtures/core.json"
SH
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules"
  assert_equal "$output" "team-core depends on team-platform-linux: team-core depends on team-model and the ports alone"
  assert_equal "$(cat "$STUB_CALLS/cargo.log")" '["metadata","--format-version","1","--offline","--locked","--no-deps"]'
  assert_equal "$(cat "$STUB_CALLS/cargo.pwd")" "$REPO_ROOT"
}

@test "a failing cargo, a missing file, unreadable metadata and a malformed command line are refused" {
  stub_command cargo
  stub_reply cargo 'error: the lock file needs to be updated' 101
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules"
  assert_contains "$stderr" "cargo metadata failed in $REPO_ROOT"
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$BATS_TEST_TMPDIR/none.json"
  assert_contains "$stderr" "no metadata file $BATS_TEST_TMPDIR/none.json"
  echo 'not json' >"$BATS_TEST_TMPDIR/bad.json"
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$BATS_TEST_TMPDIR/bad.json"
  assert_contains "$stderr" "could not read the workspace's metadata"
  run -2 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/clean.json" more
  assert_contains "$stderr" "usage: tests/crate-rules [<metadata.json>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/crate-rules" --list
}
