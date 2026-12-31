#!/usr/bin/env bats
# tests/run rust, the Rust part of the code's checks: its ten steps in order with their flags, the
# stop at a failing step, the missing tool's line, the jobs and compiler wrapper it sets, that it
# runs as a test run and takes no heavy-run lock, its --tests, --changed and --list forms, and
# plain tests/run running all four parts. Every Rust tool is a logging stub in a checkout of its
# own; tests/run rust itself runs the real ones on the repository, on a builder's machine.

load helpers/common

# Every test runs cargo at 2 jobs but the one that unsets it, with none of the Rust settings a
# worker's session has.
setup() {
  sandbox
  unset CARGO_BUILD_JOBS NEXTEST_TEST_THREADS RUSTC_WRAPPER
  export TEAM_JOBS=2 RUST_FETCH_PAUSE=0
}

# link_script <name> <dest>: <dest> a hard link to the run's shared executable <name>, made the
# first time from stdin, so no test writes an executable of its own, as tests/README.md's macOS
# section says; ln -f replaces a link already there, never writing into the shared file.
link_script() {
  shared_make "tests-run-rust/$1"
  ln -f "$BATS_RUN_TMPDIR/shared/tests-run-rust/$1" "$2"
}

# A checkout of its own at <copy>, committed and tagged base: this checkout's bin/, tests/run,
# tests/crate-rules, tests/rust-tree-rules and tests/rust-reads, and a crate that keeps the Rust
# tree's rules, with a bin/team-heavy that logs to $STUB_CALLS/team-heavy and runs a test run's
# command as the real one does, and refuses a heavy run, so a part that takes the lock shows, and a
# bin/team-capacity whose jobs is 7. The Rust tools are stubs: cargo and cargo-deny log each call,
# and the jobs and wrapper each step sees, to $STUB_CALLS/rust-env;
# cargo-deny refuses the fixture's crate as the real one does (exit 4, naming it and its license)
# when run --offline first, fails its first N fetch calls as a blocked network does (exit 1, naming
# the advisory database) with N the line in $STUB_FIXTURES/fetch-failures (none without one), and
# passes otherwise; cargo metadata prints the crate rules' clean fixture;
# comment-check logs each call and passes.
rust_checkout() {
  local copy=$1
  mkdir -p "$copy/tests" "$copy/crates/team-core/src"
  copy_bin "$copy/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$copy/tests/run"
  link_shared tests-crate-rules "$REPO_ROOT/tests/crate-rules" "$copy/tests/crate-rules"
  link_shared tests-rust-tree-rules "$REPO_ROOT/tests/rust-tree-rules" "$copy/tests/rust-tree-rules"
  link_shared tests-rust-reads "$REPO_ROOT/tests/rust-reads" "$copy/tests/rust-reads"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >>"$STUB_CALLS/team-heavy"' '[[ $1 == test ]] || exit 1' \
    'while [[ $1 != -- ]]; do shift; done' 'shift' 'TEAM_RUN_ENTRY=- exec "$@"' |
    link_script team-heavy-test-only "$copy/bin/team-heavy"
  printf '%s\n' '#!/usr/bin/env bash' '[[ $1 == jobs ]] && echo 7' | link_script team-capacity "$copy/bin/team-capacity"
  echo '# the readme' >"$copy/README.md"
  printf '%s\n' '[package]' 'name = "team-core"' '' '[lints]' 'workspace = true' >"$copy/crates/team-core/Cargo.toml"
  printf '%s\n' '#![forbid(unsafe_code)]' 'pub fn version() {}' >"$copy/crates/team-core/src/lib.rs"
  git -C "${copy:?}" init -q
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm base
  git -C "${copy:?}" tag base
  stub_command cargo cargo-nextest cargo-deny comment-check
  local env_line='echo "${0##*/} $1 jobs=${CARGO_BUILD_JOBS-unset} threads=${NEXTEST_TEST_THREADS-unset} wrapper=${RUSTC_WRAPPER-unset}" >>"$STUB_CALLS/rust-env"; echo "${TMPDIR-unset}" >>"$STUB_CALLS/rust-tmpdir"'
  printf '%s\n' "$env_line" "[[ \$1 != metadata ]] || cat '$REPO_ROOT/tests/fixtures/crate-rules/clean.json'" |
    stub_script cargo
  stub_script cargo-deny <<SH
$env_line
if [[ \$1 == --offline ]]; then
  echo 'error[rejected]: failed to satisfy license requirements'
  echo 'license = "GPL-3.0-only"'
  echo '├ refused-license v0.1.0'
  echo 'licenses FAILED'
  exit 4
fi
if [[ \$* == *' fetch db' ]]; then
  want=0
  [[ ! -e "\$STUB_FIXTURES/fetch-failures" ]] || read -r want <"\$STUB_FIXTURES/fetch-failures"
  if ((\$(grep -c fetch "\$STUB_CALLS/cargo-deny.log") <= want)); then
    echo '[ERROR] failed to fetch database: failed to fetch advisory database https://github.com/RustSec/advisory-db with cli'
    echo "fatal: unable to access 'https://github.com/RustSec/advisory-db/': Failed to connect to github.com port 443"
    exit 1
  fi
  echo 'fetched advisory-db'
  exit 0
fi
echo 'advisories ok, bans ok, licenses ok, sources ok'
SH
  stub_script comment-check <<<':'
}

# A directory of links to every command on PATH but <names>, the first of each name as PATH finds
# it, printed, for a PATH with none of them (the machine's own cargo is under /usr/bin on Arch).
path_without() {
  local links=$BATS_TEST_TMPDIR/path-without dir file name targets=()
  local -A seen=()
  for name; do seen[$name]=1; done
  mkdir -p "$links"
  local IFS=:
  for dir in $PATH; do
    [[ -d $dir ]] || continue
    for file in "$dir"/*; do
      name=${file##*/}
      [[ -z ${seen[$name]:-} && -x $file && ! -d $file ]] || continue
      seen[$name]=1
      targets+=("$file")
    done
  done
  ln -s -t "$links" -- "${targets[@]}"
  echo "$links"
}

@test "tests/run rust runs its ten steps in order, each named first, with their flags, as a test run" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(grep '^rust: ' <<<"$output")" "rust: cargo fmt --all --check
rust: cargo clippy --workspace --all-targets --locked -- -D warnings
rust: cargo nextest run --workspace --locked --no-tests=pass
rust: cargo test --doc --workspace --locked
rust: cargo-deny --locked --config deny.toml check
rust: the policy refuses tests/fixtures/rust-deny's refused-license (GPL-3.0-only)
rust: the crate rules hold
rust: the comment checker holds the Rust tree
rust: every crate takes the workspace's lints
rust: every file a crate reads is a Rust path"
  assert_equal "$(cat "$STUB_CALLS/cargo.log")" '["fmt","--all","--check"]
["clippy","--workspace","--all-targets","--locked","--","-D","warnings"]
["nextest","run","--workspace","--locked","--no-tests=pass"]
["test","--doc","--workspace","--locked"]
["fetch","--locked"]
["metadata","--format-version","1","--offline","--locked","--no-deps"]'
  assert_equal "$(cat "$STUB_CALLS/cargo-deny.log")" '["--locked","--config","deny.toml","fetch","db"]
["--locked","--offline","--config","deny.toml","check"]
["--offline","--manifest-path","tests/fixtures/rust-deny/Cargo.toml","--config","deny.toml","check","licenses"]'
  assert_equal "$(cat "$STUB_CALLS/comment-check.log")" '["check"]'
  [[ $(tail -n 1 <<<"$output") =~ ^tests/run\ rust:\ 0m\ [0-9]{2}s$ ]]
  assert_equal "$(<"$STUB_CALLS/team-heavy")" "test --label tests/run rust in ${copy/#"$HOME"/\~} --kind agent-team:tests-run-rust -- $copy/tests/run rust"
}

# real_admission <copy>: <copy>'s bin/team-heavy and bin/team-capacity are this checkout's own
# again, on a machine with room for any run.
real_admission() {
  rm "$1/bin/team-heavy" "$1/bin/team-capacity"
  link_shared tests-run-rust-team-heavy "$REPO_ROOT/bin/team-heavy" "$1/bin/team-heavy"
  link_shared tests-run-rust-team-capacity "$REPO_ROOT/bin/team-capacity" "$1/bin/team-capacity"
  capacity_room $((16 * 1073741824))
}

@test "tests/run rust waits its turn as a test run, with a cost line of its own, and runs at once inside a test run" {
  local copy=$BATS_TEST_TMPDIR/copy costs=$HOME/.local/state/agent-team/capacity/costs.jsonl
  rust_checkout "$copy"
  real_admission "$copy"
  run -0 "$copy/tests/run" rust
  assert_equal "$(jq -r .kind "$costs")" test:agent-team:tests-run-rust
  # At level none nothing starts: the run ends with team-heavy's line and its status.
  capacity_room $((16 * 1073741824)) none
  rm "$STUB_CALLS/cargo.log"
  run -75 --separate-stderr "$copy/tests/run" rust
  assert_equal "$stderr" "team-heavy: no room for test:agent-team:tests-run-rust: the team is at level none: nothing starts; room comes when Daniel raises the level; report paused with this line"
  [[ ! -e $STUB_CALLS/cargo.log ]]
  # Inside a test run it asks nothing, so level none does not hold it, and it writes no cost line.
  TEAM_RUN_ENTRY=- run -0 "$copy/tests/run" rust
  assert_equal "$(wc -l <"$STUB_CALLS/cargo.log")" 6
  assert_equal "$(wc -l <"$costs")" 1
}

# The advisory database is fetched on its own, tried up to 3 times, before the check reads it
# offline, so a network that fails once costs a retry; one that fails every try ends the step with
# the line team-ci-wait reads as infrastructure, not as the change's fault.
@test "tests/run rust retries the advisory database's fetch, and passes when a later try fetches it" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo 2 >"$STUB_FIXTURES/fetch-failures"
  run -0 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: cargo-deny fetch db: try 1 of 3 failed, trying again"
  assert_contains "$output" "rust: cargo-deny fetch db: try 2 of 3 failed, trying again
fetched advisory-db
advisories ok"
  [[ $output != *"try 3 of 3"* ]]
  # Three fetches, then the one check, offline.
  assert_equal "$(jq -c . "$STUB_CALLS/cargo-deny.log" | head -n 4)" '["--locked","--config","deny.toml","fetch","db"]
["--locked","--config","deny.toml","fetch","db"]
["--locked","--config","deny.toml","fetch","db"]
["--locked","--offline","--config","deny.toml","check"]'
  [[ $output != *"rust: infrastructure"* ]]
}

@test "tests/run rust ends the step with the infrastructure line when every try of the fetch fails" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo 3 >"$STUB_FIXTURES/fetch-failures"
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: cargo-deny fetch db: try 2 of 3 failed, trying again
[ERROR] failed to fetch database: failed to fetch advisory database https://github.com/RustSec/advisory-db with cli
fatal: unable to access 'https://github.com/RustSec/advisory-db/': Failed to connect to github.com port 443
rust: infrastructure: cargo-deny could not fetch the advisory database in 3 tries"
  assert_equal "$(grep -c '"fetch"' "$STUB_CALLS/cargo-deny.log")" 3
  # The check never runs, and no later step does.
  [[ $output != *"rust: the policy refuses"* ]]
  assert_equal "$(grep -c '"check"' "$STUB_CALLS/cargo-deny.log")" 0
}

@test "tests/run rust names a fetch that fails for another reason as the step's own failure, never as infrastructure" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_script cargo-deny <<<'[[ $* != *" fetch db" ]] || { echo "error: failed to parse deny.toml"; exit 1; }'
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "error: failed to parse deny.toml
rust: cargo-deny --locked --config deny.toml check failed"
  [[ $output != *"rust: infrastructure"* ]]
  assert_equal "$(grep -c '"fetch"' "$STUB_CALLS/cargo-deny.log")" 1
}

@test "tests/run rust still fails the check on a real advisory, which the offline check reports" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_script cargo-deny <<<'[[ $* == *" fetch db" ]] || { echo "error[vulnerability]: RUSTSEC-2099-0001"; echo "advisories FAILED"; exit 1; }'
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "error[vulnerability]: RUSTSEC-2099-0001
advisories FAILED
rust: cargo-deny --locked --config deny.toml check failed"
  [[ $output != *"rust: infrastructure"* ]]
}

@test "tests/run rust stops at the first failing step, naming it, and fails" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo '[[ $1 != clippy ]] || { echo "error: a lint"; exit 101; }' >>"$STUB_FIXTURES/cargo.sh"
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "error: a lint
rust: cargo clippy --workspace --all-targets --locked -- -D warnings failed"
  assert_equal "$(jq -r '.[0]' "$STUB_CALLS/cargo.log")" $'fmt\nclippy'
  [[ ! -e $STUB_CALLS/cargo-deny.log ]]
  [[ $output != *"rust: cargo nextest"* ]]
}

# The seventh step runs tests/crate-rules on the workspace's metadata, and a broken rule fails it.
@test "tests/run rust fails the crate rules step when a crate breaks a rule, naming the break" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo "[[ \$1 != metadata ]] || { cat '$REPO_ROOT/tests/fixtures/crate-rules/core.json'; exit; }" >"$STUB_FIXTURES/cargo.sh.new"
  cat "$STUB_FIXTURES/cargo.sh" >>"$STUB_FIXTURES/cargo.sh.new"
  mv "$STUB_FIXTURES/cargo.sh.new" "$STUB_FIXTURES/cargo.sh"
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: the crate rules hold
team-core depends on team-platform-linux: team-core depends on team-model and the ports alone
rust: the crate rules hold failed"
  [[ $output != *"rust: the comment checker"* ]]
}

# The eighth step runs the comment-check on PATH, and its refusal fails the check.
@test "tests/run rust fails the comment checker's step when comment-check refuses the tree, and runs no step after it" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_script comment-check <<<'echo "crates/team-core/src/lib.rs: 1 comment lines, 0 in the baseline"; exit 1'
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: the comment checker holds the Rust tree
crates/team-core/src/lib.rs: 1 comment lines, 0 in the baseline
rust: the comment checker holds the Rust tree failed"
  [[ $output != *"rust: every crate"* ]]
}

# The ninth step runs tests/rust-tree-rules on the checkout's crates/.
@test "tests/run rust fails the lints step on a crate without the workspace's lints, naming it" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo '[package]' >"$copy/crates/team-core/Cargo.toml"
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: every crate takes the workspace's lints
crates/team-core/Cargo.toml: no [lints] with workspace = true, which every crate takes (docs/rust-core.md, Comments and unsafe)
rust: every crate takes the workspace's lints failed"
}

# The last step runs tests/rust-reads on the checkout's crates/ and its list of Rust paths.
@test "tests/run rust fails the last step on a crate that reads a file the Rust paths lack, naming it" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  mkdir -p "$copy/data"
  echo '{}' >"$copy/data/shape.json"
  echo 'pub const SHAPE: &str = include_str!("../../../data/shape.json");' >>"$copy/crates/team-core/src/lib.rs"
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: every file a crate reads is a Rust path
crates/team-core/src/lib.rs:3: reads data/shape.json, which the Rust paths of tests/run do not match
rust: every file a crate reads is a Rust path failed"
}

# The policy step passes only when cargo-deny refuses the fixture naming its crate and its license,
# so a policy that lets GPL-3.0-only through, or a refusal for another reason, fails it.
@test "tests/run rust fails the policy step when cargo-deny lets the fixture through or refuses it for another reason" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_script cargo-deny <<<'echo "licenses ok: refused-license v0.1.0"'
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: the policy refuses tests/fixtures/rust-deny's refused-license (GPL-3.0-only) failed: cargo-deny exited 0, naming refused-license: yes, GPL-3.0-only: no; its output:
licenses ok: refused-license v0.1.0"
  stub_script cargo-deny <<<'[[ $1 != --offline ]] || { echo "error: failed to read Cargo.lock"; exit 1; }'
  run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$output" "rust: the policy refuses tests/fixtures/rust-deny's refused-license (GPL-3.0-only) failed: cargo-deny exited 1, naming refused-license: no, GPL-3.0-only: no; its output:
error: failed to read Cargo.lock"
}

@test "tests/run rust names each missing tool and team-doctor before any step, and runs nothing" {
  local copy=$BATS_TEST_TMPDIR/copy links
  rust_checkout "$copy"
  rm "$BATS_TEST_TMPDIR/stubs/cargo" "$BATS_TEST_TMPDIR/stubs/cargo-deny" "$BATS_TEST_TMPDIR/stubs/comment-check"
  links=$(path_without cargo cargo-deny comment-check)
  PATH=$links run -1 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(grep '^rust' <<<"$output")" "rust: cargo, cargo-deny and comment-check are not on PATH: run team-doctor, whose tool lines name each fix"
  [[ ! -e $STUB_CALLS/cargo-deny.log && ! -e $STUB_CALLS/cargo.log ]]
  stub_command cargo
  PATH=$BATS_TEST_TMPDIR/stubs:$links run -1 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(grep '^rust' <<<"$output")" "rust: cargo-deny and comment-check are not on PATH: run team-doctor, whose tool lines name each fix"
  stub_command cargo-deny
  PATH=$BATS_TEST_TMPDIR/stubs:$links run -1 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(grep '^rust' <<<"$output")" "rust: comment-check is not on PATH: run team-doctor, whose tool lines name each fix"
  [[ ! -e $STUB_CALLS/cargo-deny.log && ! -e $STUB_CALLS/cargo.log ]]
}

# Jobs: TEAM_JOBS, else team-capacity jobs with a team home, else cargo's own default (unset).
@test "tests/run rust holds cargo's jobs and nextest's threads to TEAM_JOBS, else team-capacity jobs, else leaves them" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_command sccache
  # A session with the rust toolkit may export both, which tests/run keeps when it has no count of
  # its own.
  unset CARGO_BUILD_JOBS NEXTEST_TEST_THREADS
  TEAM_JOBS=3 run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f3,4 "$STUB_CALLS/rust-env" | sort -u)" "jobs=3 threads=3"
  rm "$STUB_CALLS/rust-env"
  run -0 --separate-stderr env -u TEAM_JOBS "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f3,4 "$STUB_CALLS/rust-env" | sort -u)" "jobs=7 threads=7"
  rm "$STUB_CALLS/rust-env"
  run -0 --separate-stderr env -u TEAM_JOBS -u TEAM_HOME "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f3,4 "$STUB_CALLS/rust-env" | sort -u)" "jobs=unset threads=unset"
  TEAM_JOBS=0 run -1 --separate-stderr "$copy/tests/run" rust
  assert_contains "$stderr" "TEAM_JOBS is the count of scripts, bats files or cargo jobs to run at once, a whole number above 0, not '0'"
}

# tests/run rust --tests is the crates' tests alone, which CI's rust job runs on a trial commit that
# reaches no Rust path.
@test "tests/run rust --tests runs the nextest step alone, set up as in the whole check, as a test run" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  stub_command sccache
  echo 'echo "${0##*/} $1 TEAM_CLI=${TEAM_CLI-unset}" >>"$STUB_CALLS/team-cli"' >>"$STUB_FIXTURES/cargo.sh"
  unset RUSTC_WRAPPER
  run -0 --separate-stderr env -u TEAM_CLI "$copy/tests/run" rust --tests
  assert_equal "$(grep '^rust: ' <<<"$output")" "rust: cargo nextest run --workspace --locked --no-tests=pass"
  assert_equal "$(cat "$STUB_CALLS/cargo.log")" '["nextest","run","--workspace","--locked","--no-tests=pass"]'
  [[ ! -e $STUB_CALLS/cargo-deny.log && ! -e $STUB_CALLS/comment-check.log ]]
  assert_equal "$(cat "$STUB_CALLS/rust-env")" "cargo nextest jobs=2 threads=2 wrapper=sccache"
  assert_equal "$(cat "$STUB_CALLS/rust-tmpdir")" unset
  assert_equal "$(cat "$STUB_CALLS/team-cli")" "cargo nextest TEAM_CLI=$copy/target/debug/team"
  [[ $(tail -n 1 <<<"$output") =~ ^tests/run\ rust:\ 0m\ [0-9]{2}s$ ]]
  assert_equal "$(<"$STUB_CALLS/team-heavy")" "test --label tests/run rust --tests in ${copy/#"$HOME"/\~} --kind agent-team:tests-run-rust -- $copy/tests/run rust --tests"
}

@test "tests/run rust --tests fails when the crates' tests fail, naming the step" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  echo '[[ $1 != nextest ]] || { echo "error: a test failed"; exit 100; }' >>"$STUB_FIXTURES/cargo.sh"
  run -1 --separate-stderr "$copy/tests/run" rust --tests
  assert_contains "$output" "error: a test failed
rust: cargo nextest run --workspace --locked --no-tests=pass failed"
}

@test "tests/run rust --tests names a missing tool and team-doctor, and runs no test" {
  local copy=$BATS_TEST_TMPDIR/copy links
  rust_checkout "$copy"
  rm "$BATS_TEST_TMPDIR/stubs/cargo-nextest"
  links=$(path_without cargo-nextest)
  PATH=$links run -1 --separate-stderr "$copy/tests/run" rust --tests
  assert_equal "$(grep '^rust' <<<"$output")" "rust: cargo-nextest is not on PATH: run team-doctor, whose tool lines name each fix"
  [[ ! -e $STUB_CALLS/cargo.log ]]
}

@test "tests/run rust --tests with another word, or --tests with another part, is a usage error" {
  local copy=$BATS_TEST_TMPDIR/copy words
  rust_checkout "$copy"
  for words in 'rust --tests more' 'rust --tests --list' 'rust --tests --changed base' 'rust --changed base --tests' 'bats --tests' '--tests'; do
    # shellcheck disable=SC2086 # the words are arguments
    run -2 --separate-stderr "$copy/tests/run" $words
    assert_contains "$stderr" "run: usage: tests/run "
  done
  [[ ! -e $STUB_CALLS/cargo.log ]]
}

# The scripts a Rust test runs read the registry through `team project`, so the step that runs them
# names the workspace's own team.
@test "tests/run rust runs nextest with TEAM_CLI at the checkout's target/debug/team unless one is named" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  printf '%s\n' 'echo "${0##*/} $1 TEAM_CLI=${TEAM_CLI-unset}" >>"$STUB_CALLS/team-cli"' \
    "[[ \$1 != metadata ]] || cat '$REPO_ROOT/tests/fixtures/crate-rules/clean.json'" |
    stub_script cargo
  run -0 --separate-stderr env -u TEAM_CLI "$copy/tests/run" rust
  assert_equal "$(grep '^cargo nextest ' "$STUB_CALLS/team-cli")" "cargo nextest TEAM_CLI=$copy/target/debug/team"
  rm "$STUB_CALLS/team-cli"
  TEAM_CLI=/opt/other/team run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(grep '^cargo nextest ' "$STUB_CALLS/team-cli")" "cargo nextest TEAM_CLI=/opt/other/team"
}

@test "tests/run rust sets RUSTC_WRAPPER to sccache only when it is unset and sccache is on PATH" {
  local copy=$BATS_TEST_TMPDIR/copy links
  rust_checkout "$copy"
  stub_command sccache
  unset RUSTC_WRAPPER
  run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f5 "$STUB_CALLS/rust-env" | sort -u)" "wrapper=sccache"
  rm "$STUB_CALLS/rust-env"
  RUSTC_WRAPPER=/opt/other run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f5 "$STUB_CALLS/rust-env" | sort -u)" "wrapper=/opt/other"
  rm "$STUB_CALLS/rust-env" "$BATS_TEST_TMPDIR/stubs/sccache"
  links=$(path_without sccache)
  PATH=$links run -0 --separate-stderr env -u RUSTC_WRAPPER "$copy/tests/run" rust
  assert_equal "$(cut -d' ' -f5 "$STUB_CALLS/rust-env" | sort -u)" "wrapper=unset"
}

@test "tests/run rust gives its steps no TMPDIR, unless RUSTC_WRAPPER is set empty" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  RUSTC_WRAPPER='' run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(sort -u "$STUB_CALLS/rust-tmpdir")" "$TMPDIR"
  rm "$STUB_CALLS/rust-tmpdir"
  RUSTC_WRAPPER=sccache run -0 --separate-stderr "$copy/tests/run" rust
  assert_equal "$(sort -u "$STUB_CALLS/rust-tmpdir")" unset
}

@test "tests/run rust has the team's compile server started before its steps" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  compile_server_stubs
  RUSTC_WRAPPER=sccache run -0 --separate-stderr "$copy/tests/run" rust
  assert_contains "$(stub_calls systemd-run)" "--unit=agent-team-sccache-$SCCACHE_SERVER_PORT.service"
}

@test "tests/run rust --changed runs nothing on a change to no Rust path, the steps on one, and --list prints the Rust paths" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "rust: no Rust path changed, nothing to check"
  echo 'more' >>"$copy/README.md"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_equal "$(head -n 1 <<<"$output")" "rust: no Rust path changed, nothing to check"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base --list
  assert_equal "$output" ""
  # Nothing to check, or only listing, waits for no room.
  [[ ! -e $STUB_CALLS/cargo.log && ! -e $STUB_CALLS/team-heavy ]]
  # A Rust path among others: --list prints it alone, and runs nothing.
  echo 'pub fn more() {}' >>"$copy/crates/team-core/src/lib.rs"
  mkdir -p "$copy/toolkits/rust" "$copy/toolkits/other"
  echo x >"$copy/toolkits/rust/README.md"
  echo x >"$copy/toolkits/other/README.md"
  git -C "${copy:?}" switch -qc work
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm 'change the crate'
  run -0 --separate-stderr "$copy/tests/run" rust --changed base --list
  assert_equal "$output" $'crates/team-core/src/lib.rs\ntoolkits/rust/README.md'
  [[ ! -e $STUB_CALLS/cargo.log ]]
  # The base defaults to origin/dev, and the steps run after the paths.
  git -C "${copy:?}" update-ref refs/remotes/origin/dev base
  run -0 --separate-stderr "$copy/tests/run" rust --changed
  assert_equal "$(head -n 4 <<<"$output")" "rust --changed origin/dev: 2 Rust paths changed
  crates/team-core/src/lib.rs
  toolkits/rust/README.md
rust: cargo fmt --all --check"
  assert_equal "$(wc -l <"$STUB_CALLS/cargo.log")" 6
  # The comment checker is given the same base, so a baseline raised since it fails.
  assert_equal "$(cat "$STUB_CALLS/comment-check.log")" '["check","--base","origin/dev"]'
  rm "$STUB_CALLS/comment-check.log"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_equal "$(cat "$STUB_CALLS/comment-check.log")" '["check","--base","base"]'
  assert_contains "$(<"$STUB_CALLS/team-heavy")" "--kind agent-team:tests-run-rust -- $copy/tests/run rust --changed base"
}

@test "tests/run rust --changed fails with git's error when its diff fails, a base with no merge base with HEAD, and lists nothing" {
  local copy=$BATS_TEST_TMPDIR/copy orphan
  rust_checkout "$copy"
  echo 'pub fn more() {}' >>"$copy/crates/team-core/src/lib.rs"
  orphan=$(git -C "${copy:?}" commit-tree -m orphan "$(git -C "${copy:?}" rev-parse 'HEAD^{tree}')")
  run -1 --separate-stderr "$copy/tests/run" rust --changed "$orphan" --list
  assert_equal "$output" ""
  assert_contains "$stderr" "no merge base"
  run -1 --separate-stderr "$copy/tests/run" rust --changed "$orphan"
  assert_contains "$stderr" "no merge base"
  [[ ! -e $STUB_CALLS/cargo.log && ! -e $STUB_CALLS/team-heavy ]]
}

# crates/team-model's lifecycle test reads bin/lib/time.jq, so a change to it alone can break it.
@test "tests/run rust --changed runs the steps on a change to bin/lib/time.jq alone" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  rm -f "${copy:?}/bin/lib/time.jq"
  echo '# changed' >"$copy/bin/lib/time.jq"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "  bin/lib/time.jq
rust: cargo fmt --all --check"
}

# team-cli's guard test imports bin/lib/fence_rules.py, which imports bin/lib/command_text.py.
@test "tests/run rust --changed runs the steps on a change to bin/lib/command_text.py alone" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  rm -f "${copy:?}/bin/lib/command_text.py"
  echo '# changed' >"$copy/bin/lib/command_text.py"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "  bin/lib/command_text.py
rust: cargo fmt --all --check"
}

# team-core's report tests run bin/team-tickets, which sources bin/lib/team.sh.
@test "tests/run rust --changed runs the steps on a change to bin/lib/team.sh alone" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  cat "$copy/bin/lib/team.sh" >"$BATS_TEST_TMPDIR/keep"
  rm -f "${copy:?}/bin/lib/team.sh"
  { cat "$BATS_TEST_TMPDIR/keep"; echo '# changed'; } >"$copy/bin/lib/team.sh"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "  bin/lib/team.sh
rust: cargo fmt --all --check"
}

# team-core's report tests run bin/team-tickets --json, which sources bin/lib/chrome.sh.
@test "tests/run rust --changed runs the steps on a change to bin/lib/chrome.sh alone" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  cat "$copy/bin/lib/chrome.sh" >"$BATS_TEST_TMPDIR/keep"
  rm -f "${copy:?}/bin/lib/chrome.sh"
  { cat "$BATS_TEST_TMPDIR/keep"; echo '# changed'; } >"$copy/bin/lib/chrome.sh"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "  bin/lib/chrome.sh
rust: cargo fmt --all --check"
}

# teamd's day-roll tests run bin/lib/content-scan, which sources content-scan.sh, which reads
# content-patterns.json, and, as a guard, guard.sh.
@test "tests/run rust --changed runs the steps on a change to content-scan.sh, content-patterns.json or guard.sh alone" {
  local copy=$BATS_TEST_TMPDIR/copy name
  rust_checkout "$copy"
  for name in content-scan.sh content-patterns.json guard.sh; do
    cat "$copy/bin/lib/$name" >"$BATS_TEST_TMPDIR/keep"
    rm -f "${copy:?}/bin/lib/$name"
    { cat "$BATS_TEST_TMPDIR/keep"; echo; } >"$copy/bin/lib/$name"
    run -0 --separate-stderr "$copy/tests/run" rust --changed base
    assert_contains "$output" "rust --changed base: 1 Rust path changed
  bin/lib/$name
rust: cargo fmt --all --check"
    git -C "${copy:?}" checkout -q -- "bin/lib/$name"
  done
}

# vcs-github reads both files of the reviewer App from the code checkout it is handed, and teamd's
# intake test links the real bin/lib/review-app-repos into the one it serves.
@test "tests/run rust --changed runs the steps on a change to bin/lib/review-app or bin/lib/review-app-repos alone" {
  local copy=$BATS_TEST_TMPDIR/copy name
  rust_checkout "$copy"
  # The copied bin/ has neither file (copy_bin turns the App off), so each is a new one, committed
  # into the base before the next.
  for name in review-app review-app-repos; do
    echo '# changed' >"$copy/bin/lib/$name"
    run -0 --separate-stderr "$copy/tests/run" rust --changed base
    assert_contains "$output" "rust --changed base: 1 Rust path changed
  bin/lib/$name
rust: cargo fmt --all --check"
    git -C "${copy:?}" add -A
    git -C "${copy:?}" commit -qm "add $name"
    git -C "${copy:?}" tag -f base >/dev/null
  done
}

# team-model's toolkit test reads each toolkit's .mcp.json, SKILL.md and agents/ files, which
# tests/rust-reads cannot see behind its read of the directory.
@test "tests/run rust --changed takes a toolkit's MCP servers, skills and agents as Rust paths, and no other file of it" {
  local copy=$BATS_TEST_TMPDIR/copy path
  rust_checkout "$copy"
  for path in toolkits/other/.mcp.json toolkits/other/skills/one/SKILL.md toolkits/other/agents/two.md \
    toolkits/other/README.md toolkits/other/lib/cli.mjs; do
    mkdir -p "$copy/${path%/*}"
    echo x >"$copy/$path"
  done
  run -0 --separate-stderr "$copy/tests/run" rust --changed base --list
  assert_equal "$output" $'toolkits/other/.mcp.json\ntoolkits/other/agents/two.md\ntoolkits/other/skills/one/SKILL.md'
}

# team-core's and teamd's tests embed the fold fixture, so a change to it alone can break them.
@test "tests/run rust --changed runs the steps on a change to the fold fixture alone" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  mkdir -p "$copy/tests/fixtures/fold"
  echo '{}' >"$copy/tests/fixtures/fold/ledger.jsonl"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base
  assert_contains "$output" "  tests/fixtures/fold/ledger.jsonl
rust: cargo fmt --all --check"
  assert_contains "$(cat "$STUB_CALLS/cargo.log")" '["nextest","run","--workspace","--locked","--no-tests=pass"]'
}

@test "tests/run rust --changed takes each Rust path of the list, and refuses a base that is no commit and any other word" {
  local copy=$BATS_TEST_TMPDIR/copy path
  rust_checkout "$copy"
  # A file of the copied bin/ is a link to the run's shared copy, so each is removed, not written
  # into.
  for path in Cargo.toml Cargo.lock clippy.toml deny.toml rust-toolchain.toml .config/nextest.toml .github/workflows/ci.yml \
    .github/workflows/rust-macos.yml crates/new/Cargo.toml tests/fixtures/rust-deny/Cargo.toml toolkits/rust/x \
    tests/toolkits/fixtures/rust-crate/src/lib.rs bin/lib/ledger-contract.json bin/lib/lifecycle.json \
    bin/lib/repo-moves.json bin/lib/fence_rules.py tests/crate-rules tests/rust-tree-rules tests/rust-tree-exceptions tests/rust-reads \
    bin/lib/time.jq bin/lib/ledger.jq bin/lib/stall-limits.json bin/lib/command_text.py bin/lib/team.sh bin/lib/platform.sh bin/lib/github-login.sh bin/lib/temp-files.sh bin/lib/teamd.sh bin/lib/sccache-server.sh bin/lib/inbox-rules bin/team-timers servers/fetch-extract.mjs tests/fixtures/ledger-2026-10-23.jsonl \
    tests/fixtures/ledger-shapes/v0-v1.jsonl tests/fixtures/reports/builder/one.json \
    tests/fixtures/comment-check/baseline/src/lib.rs tests/fixtures/fold/ledger.jsonl \
    comment-check.toml comment-check-baseline.json CONTEXT.md docs/rust-core.md docs/adr/0001-x.md tests/run \
    bin/team-level bin/team-tickets bin/lib/upcast.jq bin/lib/content-scan bin/lib/discord-channels bin/lib/post-checks \
    bin/lib/worker-login bin/lib/tools.lock roles/new.md bin/lib/capacity.jq bin/lib/stack.jq; do
    mkdir -p "$copy/$(dirname "$path")"
    # The script the run is, a shell library it sources and a Python module keep their text and gain
    # a comment line.
    if [[ $path == *.sh || $path == *.py || $path == tests/run ]]; then
      cat "$copy/$path" >"$BATS_TEST_TMPDIR/keep"
      rm -f "${copy:?}/$path"
      { cat "$BATS_TEST_TMPDIR/keep"; echo '# x'; } >"$copy/$path"
      [[ $path != tests/run ]] || chmod +x "$copy/$path"
    else
      rm -f "${copy:?}/$path"
      echo x >"$copy/$path"
    fi
  done
  mkdir -p "$copy/tests/fixtures/rust-denied" "$copy/tests/fixtures/comment-checked" "$copy/toolkits/rusty" "$copy/crates-old"
  echo x >"$copy/tests/fixtures/comment-checked/lib.rs"
  echo x >"$copy/tests/fixtures/rust-denied/Cargo.toml"
  echo x >"$copy/toolkits/rusty/x"
  echo x >"$copy/crates-old/x"
  echo x >"$copy/Cargo.toml.bak"
  echo x >"$copy/comment-check.toml.bak"
  rm -f "${copy:?}/bin/lib/drills.json"
  echo x >"$copy/bin/lib/drills.json"
  echo x >"$copy/bin/lib/lifecycle.json.bak"
  echo x >"$copy/tests/crate-rules.bats"
  echo x >"$copy/tests/rust-tree-rules.bats"
  echo x >"$copy/tests/rust-reads.bats"
  echo x >"$copy/servers.md"
  echo x >"$copy/roles.md"
  echo x >"$copy/bin/team-timers.bak"
  run -0 --separate-stderr "$copy/tests/run" rust --changed base --list
  assert_equal "$output" ".config/nextest.toml
.github/workflows/ci.yml
.github/workflows/rust-macos.yml
CONTEXT.md
Cargo.lock
Cargo.toml
bin/lib/capacity.jq
bin/lib/command_text.py
bin/lib/content-scan
bin/lib/discord-channels
bin/lib/fence_rules.py
bin/lib/github-login.sh
bin/lib/inbox-rules
bin/lib/ledger-contract.json
bin/lib/ledger.jq
bin/lib/lifecycle.json
bin/lib/platform.sh
bin/lib/post-checks
bin/lib/repo-moves.json
bin/lib/sccache-server.sh
bin/lib/stack.jq
bin/lib/stall-limits.json
bin/lib/team.sh
bin/lib/teamd.sh
bin/lib/temp-files.sh
bin/lib/time.jq
bin/lib/tools.lock
bin/lib/upcast.jq
bin/lib/worker-login
bin/team-level
bin/team-tickets
bin/team-timers
clippy.toml
comment-check-baseline.json
comment-check.toml
crates/new/Cargo.toml
deny.toml
docs/adr/0001-x.md
docs/rust-core.md
roles/new.md
rust-toolchain.toml
servers/fetch-extract.mjs
tests/crate-rules
tests/fixtures/comment-check/baseline/src/lib.rs
tests/fixtures/fold/ledger.jsonl
tests/fixtures/ledger-2026-10-23.jsonl
tests/fixtures/ledger-shapes/v0-v1.jsonl
tests/fixtures/reports/builder/one.json
tests/fixtures/rust-deny/Cargo.toml
tests/run
tests/rust-reads
tests/rust-tree-exceptions
tests/rust-tree-rules
tests/toolkits/fixtures/rust-crate/src/lib.rs
toolkits/rust/x"
  run -2 --separate-stderr "$copy/tests/run" rust --changed nocommit
  assert_contains "$stderr" "--changed: no commit nocommit"
  run -2 --separate-stderr "$copy/tests/run" rust --changed base --list more
  run -2 --separate-stderr "$copy/tests/run" rust --list
  run -2 --separate-stderr "$copy/tests/run" rust --shard 1/2
}

# tests/run with no part runs all four, shellcheck, bats, toolkits and rust, under the heavy-run
# lock, here a team-heavy that runs it in place.
@test "plain tests/run runs all four parts, rust last" {
  local copy=$BATS_TEST_TMPDIR/copy
  rust_checkout "$copy"
  printf '%s\n' '#!/usr/bin/env bash' 'while [[ $1 != -- ]]; do shift; done' 'shift' 'TEAM_HEAVY_HELD=1 exec "$@"' |
    link_script team-heavy-in-place "$copy/bin/team-heavy"
  mkdir -p "$copy/tests/vendor/bats-core/bin" "$copy/servers"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "ok 1 a test"' | link_script bats "$copy/tests/vendor/bats-core/bin/bats"
  printf '%s\n' '#!/usr/bin/env bash' 'echo installed' | link_script servers-install "$copy/servers/install"
  echo '@test "one" { true; }' >"$copy/tests/one.bats"
  stub_command shellcheck node
  stub_script shellcheck <<<'[[ $1 != --version ]] || echo "version: 9.9.9"'
  stub_reply node 'node ran'
  run -0 --separate-stderr "$copy/tests/run"
  assert_equal "$(grep -oE '^(shellcheck 9\.9\.9: [0-9]+ scripts|bats: 1 tests passed|installed|node ran|rust: cargo [a-z]+|rust: cargo-deny|rust: the policy|rust: the crate rules hold|rust: the comment checker|rust: every crate)' <<<"$output")" "shellcheck 9.9.9: $(grep -oE '[0-9]+ scripts' <<<"$output")
bats: 1 tests passed
installed
node ran
rust: cargo fmt
rust: cargo clippy
rust: cargo nextest
rust: cargo test
rust: cargo-deny
rust: the policy
rust: the crate rules hold
rust: the comment checker
rust: every crate"
  [[ $(tail -n 1 <<<"$output") =~ ^tests/run\ all: ]]
}
