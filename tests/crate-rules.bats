#!/usr/bin/env bats
# tests/crate-rules, the crate rules of docs/rust-core.md held to the workspace's dependency graph:
# a clean workspace (with a dev dependency and crates.io dependencies that would break a rule were
# they read) passes, each rule's fixture under tests/fixtures/crate-rules/ is named by crate,
# dependency and rule, cargo metadata is read with its flags in the checkout's root, and a failing
# cargo, a missing file and a malformed command line are refused.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/crate-rules

@test "a workspace that keeps every rule passes with no output, its dev and crates.io dependencies not read" {
  run -0 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/clean.json"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "team-model depending on a member is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/model.json"
  assert_equal "$output" "team-model depends on team-platform: team-model depends on no member"
}

@test "a port depending on an adapter, as a build dependency, is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/port.json"
  assert_equal "$output" "team-clock depends on team-platform-linux: a port depends on no adapter"
}

@test "an adapter depending on another adapter is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/adapter.json"
  assert_equal "$output" \
    "team-platform-linux depends on harness-claude-code: an adapter depends on no other adapter and not on team-core"
}

@test "a fetch adapter depending on another adapter is named, and team-fetch is no adapter" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/fetch.json"
  assert_equal "$output" \
    "fetch-sites depends on harness-claude-code: an adapter depends on no other adapter and not on team-core"
}

@test "an adapter depending on team-core is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/adapter-core.json"
  assert_equal "$output" "vcs-github depends on team-core: an adapter depends on no other adapter and not on team-core"
}

@test "team-core depending on an adapter is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/core.json"
  assert_equal "$output" "team-core depends on team-platform-linux: team-core depends on no adapter"
}

@test "a door depending on a member but team-api is named, once for each" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/door.json"
  assert_equal "$output" "door-discord depends on team-core: a door depends on team-api alone among members
door-discord depends on team-model: a door depends on team-api alone among members"
}

@test "a member but teamd depending on both team-core and an adapter is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/crate-rules" "$fixtures/wiring.json"
  assert_equal "$output" "team-api depends on team-platform-linux: only teamd depends on both team-core and an adapter"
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
  assert_equal "$output" "team-core depends on team-platform-linux: team-core depends on no adapter"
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
