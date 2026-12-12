#!/usr/bin/env bats
# tests/rust-reads, the check that the Rust paths of tests/run (its rust_paths) match each file the
# crates read from outside crates/, held to the fixture tree under tests/fixtures/rust-reads/: a
# clean tree passes, and a comment or a bare name that is no read is no read; a source that embeds
# a file, joins one on its crate's directory or names one through the root helper, where the paths
# lack it, is named by its file, line and the path; a directory read is held to one matched file
# under it; with no argument it reads the checkout's own tree, which passes, and a copy of that tree
# with any one of the paths it was written for left out of the list fails naming it; and a
# missing tree, a tree without a list and a malformed command line are refused.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/rust-reads
miss="which the Rust paths of tests/run do not match"

# A copy of the clean fixture, at $tree, for a test to write sources into.
clean_copy() {
  tree=$BATS_TEST_TMPDIR/tree
  cp -R "$fixtures/clean" "$tree"
}

@test "tests/rust-reads passes a tree whose reads the paths match, and a comment and a bare name are no read" {
  clean_copy
  # A bare name is a read only as the argument of an embed or of the root helper.
  printf '%s\n' 'pub const NAME: &str = "uncovered.json";' 'pub const OTHER: &str = "data/uncovered";' \
    >"$tree/crates/a/src/names.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" ""
}

@test "tests/rust-reads names a source that embeds a file the paths lack, by file, line and path" {
  clean_copy
  printf '%s\n' '// one' 'pub const X: &str = include_str!("../../../data/uncovered.json");' >"$tree/crates/a/src/more.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/more.rs:2: reads data/uncovered.json, $miss"
}

@test "tests/rust-reads names a join on the crate's directory and a read through the root helper" {
  clean_copy
  printf '%s\n' 'fn a() { let _ = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data/uncovered.json"); }' \
    >"$tree/crates/a/src/join.rs"
  printf '%s\n' 'fn b() { let _ = repo_file("data/uncovered.json"); }' >"$tree/crates/a/src/helper.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/helper.rs:1: reads data/uncovered.json, $miss
crates/a/src/join.rs:1: reads data/uncovered.json, $miss"
}

@test "tests/rust-reads reads on past a string that ends on a later line, a raw string that holds a quote, and a concat! on the crate's directory, on one line or several" {
  clean_copy
  printf '%s\n' 'const S: &str = "a' 'b"; const X: &str = include_str!("../../../data/uncovered.json");' >"$tree/crates/a/src/multi.rs"
  printf '%s\n' 'const P: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/uncovered.json");' >"$tree/crates/a/src/concat.rs"
  printf '%s\n' 'const R: &str = r#"say "hi" and "#; const X: &str = include_str!("../../../data/uncovered.json");' \
    >"$tree/crates/a/src/raw.rs"
  printf '%s\n' 'const P: &str = concat!(' '    env!("CARGO_MANIFEST_DIR"),' '    "/../../data/uncovered.json"' ');' \
    >"$tree/crates/a/src/wrapped.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/concat.rs:1: reads data/uncovered.json, $miss
crates/a/src/multi.rs:2: reads data/uncovered.json, $miss
crates/a/src/raw.rs:1: reads data/uncovered.json, $miss
crates/a/src/wrapped.rs:3: reads data/uncovered.json, $miss"
}

@test "tests/rust-reads takes a call of .code() for no root helper, and a bare code() for one" {
  clean_copy
  printf '%s\n' 'fn a(s: std::process::ExitStatus) { let _ = s.code(); let _ = "data/uncovered.json"; }' >"$tree/crates/a/src/status.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" ""
  printf '%s\n' 'fn a() { let _ = code().join("data/uncovered.json"); }' >"$tree/crates/a/src/status.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/status.rs:1: reads data/uncovered.json, $miss"
}

@test "tests/rust-reads passes a read the paths match, of a file and of a directory with one matched file" {
  clean_copy
  printf '%s\n' 'fn a() { let _ = repo_file("data/covered.json"); let _ = repo_file("lib"); }' >"$tree/crates/a/src/ok.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" ""
}

@test "tests/rust-reads names a directory read none of whose files the paths match" {
  clean_copy
  printf '%s\n' 'fn a() { let _ = repo_file("dir"); }' >"$tree/crates/a/src/dir.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/dir.rs:1: reads dir/, none of whose 2 files, the first dir/one.txt, is matched by the Rust paths of tests/run"
}

@test "tests/rust-reads names each read, in order of file and line, and a read inside a crate is none" {
  clean_copy
  printf '%s\n' 'const A: &str = include_str!("../../../data/uncovered.json");' 'const B: &str = include_str!("lib.rs");' \
    'const C: &str = include_str!("../../../dir/two.txt");' >"$tree/crates/a/src/z.rs"
  printf '%s\n' 'const A: &str = include_str!("../../../dir/one.txt");' >"$tree/crates/a/src/b.rs"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_equal "$output" "crates/a/src/b.rs:1: reads dir/one.txt, $miss
crates/a/src/z.rs:1: reads data/uncovered.json, $miss
crates/a/src/z.rs:3: reads dir/two.txt, $miss"
}

@test "tests/rust-reads reads the checkout's own tree with no argument, which passes" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-reads"
  assert_equal "$output" ""
}

# One copy of the checkout's tracked and new files, whose tests/run drops each path in turn.
# Each row is the text of rust_paths to take out, what to put in its place, and the path named.
# A path the check cannot see has no row: ledger.jq and stall-limits.json (a jq -L bin/lib read, hidden by the
# directory's matched files), bin/team-level, content-scan, post-checks (run or read by teamd at run time) and
# the sourced libraries (a source is no literal).
@test "tests/rust-reads fails the checkout's tree naming each path it was written for, once the list lacks it" {
  local copy=$BATS_TEST_TMPDIR/checkout
  mkdir "$copy"
  git -C "${REPO_ROOT:?}" ls-files -co --exclude-standard -z | grep -zv '^\.scratch/' |
    (cd "$REPO_ROOT" && xargs -0 cp --parents -t "$copy")
  local paths from to want
  paths=$(sed -n "s/^rust_paths='\(.*\)'\$/\1/p" "$copy/tests/run")
  while IFS='|' read -r from to want; do
    # The rows split on |, so the alternation bar is written as @ and put back.
    from=${from//@/|}
    to=${to//@/|}
    [[ $paths == *"$from"* ]] || { echo "the list has no $from"; false; }
    NEW=${paths/"$from"/"$to"} awk '/^rust_paths=/ { print "rust_paths=\047" ENVIRON["NEW"] "\047"; next } 1' \
      "$REPO_ROOT/tests/run" >"$copy/tests/run"
    run --separate-stderr "$copy/tests/rust-reads" "$copy"
    ((status == 1)) || { echo "without $want: status $status"; false; }
    [[ $output == *"reads $want"* ]] || { echo "without $want: $output"; false; }
  done <<'EOF'
(ledger@time@upcast)\.jq|(ledger@upcast)\.jq|bin/lib/time.jq
(ledger@time@upcast)\.jq|(ledger@time)\.jq|bin/lib/upcast.jq
2026-10-23\.jsonl@||tests/fixtures/ledger-2026-10-23.jsonl
@shapes/.+||tests/fixtures/ledger-shapes/v0-v1.jsonl
@reports/builder||tests/fixtures/reports/builder/
servers@||servers/
-(level@project@tickets@timers)|-(level@project@tickets)|bin/team-timers
-(level@project@tickets@timers)|-(level@project@timers)|bin/team-tickets
-(level@project@tickets@timers)|-(level@tickets@timers)|bin/team-project
@discord-channels||bin/lib/discord-channels
@inbox-rules||bin/lib/inbox-rules
@worker-login||bin/lib/worker-login
EOF
}

@test "tests/rust-reads refuses a missing tree, a tree without a list, and a malformed command line" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$BATS_TEST_TMPDIR/none"
  assert_contains "$stderr" "no crates directory under $BATS_TEST_TMPDIR/none"
  clean_copy
  printf '%s\n' '# no list' >"$tree/tests/run"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-reads" "$tree"
  assert_contains "$stderr" "tests/run has no one line of rust_paths='...' under $tree"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-reads" --bad
  assert_contains "$stderr" "usage: tests/rust-reads [<tree>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-reads" one two
  assert_contains "$stderr" "usage: tests/rust-reads [<tree>]"
}
