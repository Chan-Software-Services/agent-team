#!/usr/bin/env bats
# tests/rust-tree-rules, the Rust tree's rules of docs/rust-core.md ("Comments and unsafe") held to
# the fixture trees under tests/fixtures/rust-tree-rules/: a clean tree (a string holding //, a
# division and a trailing comment, which stays review's) passes; a whole-line comment, a doc comment
# and a block comment are each named by path and line; the two allowed forms pass only in their
# places; a crate without the workspace's lints and one whose root lacks #![forbid(unsafe_code)] as
# its first inner attribute, or has no root, are named; with no argument it reads the checkout's own
# tree, which passes; and a missing tree and a malformed command line are refused.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/rust-tree-rules
why="(docs/rust-core.md, Comments and unsafe)"

@test "a clean tree passes with no output, a string holding // and a trailing comment not read as comments" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a whole-line comment, indented or bare, is named by path and line" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/line-comment"
  assert_equal "$output" "crates/alpha/src/lib.rs:4: a comment, which the Rust tree never holds $why
crates/alpha/src/lib.rs:7: a comment, which the Rust tree never holds $why"
}

@test "doc comments, outer and inner, are named in each file of a crate, files in path order" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/doc-comment"
  assert_equal "$output" "crates/alpha/src/inner.rs:1: a comment, which the Rust tree never holds $why
crates/alpha/src/inner.rs:3: a comment, which the Rust tree never holds $why
crates/alpha/src/lib.rs:5: a comment, which the Rust tree never holds $why"
}

@test "a block comment is named by its first line" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/block-comment"
  assert_equal "$output" "crates/alpha/src/lib.rs:3: a comment, which the Rust tree never holds $why
crates/alpha/src/lib.rs:5: a comment, which the Rust tree never holds $why"
}

@test "an SPDX first line and an @generated line among the first three pass" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/allowed"
  assert_equal "$output" ""
}

@test "the allowed forms out of their places, indented or without their text are named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/misplaced"
  assert_equal "$output" "crates/alpha/src/lib.rs:2: a comment, which the Rust tree never holds $why
crates/alpha/src/lib.rs:4: a comment, which the Rust tree never holds $why
crates/alpha/src/lib.rs:5: a comment, which the Rust tree never holds $why
crates/alpha/src/made.rs:1: a comment, which the Rust tree never holds $why
crates/alpha/src/made.rs:2: a comment, which the Rust tree never holds $why"
}

@test "a crate without [lints] workspace = true is named, a lints table of its own and workspace = false included" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-lints"
  assert_equal "$output" "crates/alpha/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/beta/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/gamma/Cargo.toml: no [lints] with workspace = true, which every crate takes $why"
}

@test "a root without #![forbid(unsafe_code)] first among its inner attributes, or no root, is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-forbid"
  assert_equal "$output" "crates/alpha/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/beta/src/main.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/delta: no src/lib.rs or src/main.rs, the root that holds #![forbid(unsafe_code)] $why
crates/gamma/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why"
}

@test "with no argument it reads the checkout's own Rust tree, which passes" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a tree with no crates directory and a malformed command line are refused" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$BATS_TEST_TMPDIR"
  assert_contains "$stderr" "no crates directory under $BATS_TEST_TMPDIR"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean" more
  assert_contains "$stderr" "usage: tests/rust-tree-rules [<tree>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" --list
}
