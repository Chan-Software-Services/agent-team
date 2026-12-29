#!/usr/bin/env bats
# tests/lease-spec, the check of the lease's Quint spec: its --changed selection and --list, the
# refusal of a missing quint or java, the typecheck then one quint verify run per invariant, each
# on a port of its own at the bound, a violation's line and output, the bound's override, its
# usage errors, and the driver after them. quint, java and cargo are logging stubs in a
# checkout of its own; the real run needs quint 0.35.0 and a Java, as CI installs them.

load helpers/common
load helpers/signals

setup() {
  sandbox
  export TEAM_JOBS=3
}

# The TERM tests' quint stub writes its own pid and its child's to children, so a failing run of
# one leaves neither behind.
teardown() {
  local pids
  [[ -f $BATS_TEST_TMPDIR/children ]] || return 0
  while read -ra pids; do kill "${pids[@]}" 2>/dev/null || true; done <"$BATS_TEST_TMPDIR/children"
}

invariants=(epochNeverDecreases oneHolderPerEpoch fencedMakesNoEffect noEffectBelowReadEpoch anchorOnOrigin takeExtendsAnchor successorWaitsOrSteals)

# A checkout of its own at <copy>, committed and tagged base: this checkout's bin/ and
# tests/lease-spec, a spec file and a readme, with quint, java and cargo as logging stubs; cargo
# passes, and quint passes each call, but a verify run of the invariant named in
# $STUB_FIXTURES/violated, which prints a counterexample and fails.
lease_checkout() {
  local copy=$1
  mkdir -p "$copy/tests" "$copy/crates/team-core/spec"
  copy_bin "$copy/bin"
  link_shared tests-lease-spec "$REPO_ROOT/tests/lease-spec" "$copy/tests/lease-spec"
  echo 'module lease {}' >"$copy/crates/team-core/spec/lease.qnt"
  echo '# the readme' >"$copy/README.md"
  git -C "${copy:?}" init -q
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm base
  git -C "${copy:?}" tag base
  stub_command quint java cargo
  stub_reply cargo ''
  stub_script quint <<'SH'
if [[ $1 == verify && -f $STUB_FIXTURES/violated && " $* " == *" --invariant=$(<"$STUB_FIXTURES/violated") "* ]]; then
  echo '[violation] Found an issue'
  echo 'State 3: the counterexample'
  exit 1
fi
SH
}

# A directory of links to every command on PATH but <names>, the first of each name as PATH finds
# it, printed, for a PATH with none of them (the machine may have its own java).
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

# The verify calls' arguments, one sorted line each, from quint's call log.
verify_calls() {
  grep '^\["verify"' "$STUB_CALLS/quint.log" | LC_ALL=C sort
}

@test "tests/lease-spec typechecks the spec, then verifies each invariant in a run of its own at 6 steps, each with its own port, and passes" {
  local copy=$BATS_TEST_TMPDIR/copy name
  lease_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$(head -n 1 "$STUB_CALLS/quint.log")" "[\"typecheck\",\"$copy/crates/team-core/spec/lease.qnt\"]"
  assert_equal "$(head -n 1 <<<"$output")" "lease-spec: quint typecheck passed"
  assert_equal "$(verify_calls | wc -l)" 7
  for name in "${invariants[@]}"; do
    assert_equal "$(grep -c "\"--invariant=$name\"" "$STUB_CALLS/quint.log")" 1
    [[ $(grep -F "\"--invariant=$name\"" "$STUB_CALLS/quint.log") =~ ^\[\"verify\",\"--max-steps=6\",\"--invariant=$name\",\"--server-endpoint=localhost:[0-9]+\",\"$copy/crates/team-core/spec/lease.qnt\"\]$ ]]
    [[ $output =~ lease-spec:\ $name\ holds\ at\ 6\ steps\ \([0-9]+s\) ]]
  done
  assert_equal "$(grep -o 'localhost:[0-9]*' "$STUB_CALLS/quint.log" | sort -u | wc -l)" 7
  assert_equal "$(grep -c ' holds at ' <<<"$output")" 7
  assert_equal "$stderr" ""
  # No run leaves its _apalache-out/ in the checkout.
  [[ ! -e $copy/_apalache-out && ! -e $copy/tests/_apalache-out ]]
  assert_equal "$(tail -n 1 <<<"$output")" "lease-spec: the driver"
}

@test "tests/lease-spec names a violated invariant, prints its run's output, still reports the others, and fails" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  echo noEffectBelowReadEpoch >"$STUB_FIXTURES/violated"
  run -1 --separate-stderr "$copy/tests/lease-spec"
  local failed='lease-spec: noEffectBelowReadEpoch failed at 6 steps \([0-9]+s\)'
  [[ $output =~ $failed$'\n''[violation] Found an issue'$'\n''State 3: the counterexample' ]]
  assert_equal "$(grep -c ' holds at ' <<<"$output")" 6
  assert_equal "$(verify_calls | wc -l)" 7
  assert_equal "$stderr" "lease-spec: an invariant failed its check"
  [[ ! -e $STUB_CALLS/cargo.log ]]
}

@test "tests/lease-spec refuses a failed typecheck before it verifies anything" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  stub_script quint <<<'[[ $1 != typecheck ]] || exit 1'
  run -1 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$stderr" "lease-spec: quint typecheck failed on $copy/crates/team-core/spec/lease.qnt"
  assert_equal "$(wc -l <"$STUB_CALLS/quint.log")" 1
}

@test "tests/lease-spec takes its bound from LEASE_SPEC_STEPS, and refuses one that is no whole number from 1 to 99, and a bad TEAM_JOBS" {
  local copy=$BATS_TEST_TMPDIR/copy value
  lease_checkout "$copy"
  LEASE_SPEC_STEPS=3 run -0 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$(verify_calls | grep -c '"--max-steps=3"')" 7
  assert_equal "$(grep -c ' holds at 3 steps ' <<<"$output")" 7
  for value in 0 100 x 08 ' 3'; do
    LEASE_SPEC_STEPS=$value run -2 --separate-stderr "$copy/tests/lease-spec"
    assert_contains "$stderr" "LEASE_SPEC_STEPS: a whole number from 1 to 99, not $value"
  done
  TEAM_JOBS=0 run -2 --separate-stderr "$copy/tests/lease-spec"
  assert_contains "$stderr" "TEAM_JOBS: a whole number above 0, not 0"
  assert_equal "$(verify_calls | wc -l)" 7
}

@test "tests/lease-spec at one job at a time runs every invariant in turn" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  TEAM_JOBS=1 run -0 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$(grep ' holds at ' <<<"$output" | cut -d' ' -f2)" "$(printf '%s\n' "${invariants[@]}")"
}

# A quint whose every verify run starts a child, as quint starts its Apalache server, writes both
# pids to children, makes started and waits in the stub.
stalled_runs() {
  {
    echo 'if [[ $1 == verify ]]; then'
    echo '  sleep 60 &'
    printf '  echo "$$" "$!" >>%q\n' "$BATS_TEST_TMPDIR/children"
    stalled "$BATS_TEST_TMPDIR/started"
    echo 'fi'
  } | stub_script quint
}

# Each process in children has ended, or does within 5 seconds.
assert_runs_ended() {
  local pid
  [[ -s $BATS_TEST_TMPDIR/children ]]
  for pid in $(<"$BATS_TEST_TMPDIR/children"); do
    wait_for_condition 5 "the run's process $pid to end with tests/lease-spec" ! kill -0 "$pid" || return 1
  done
}

@test "tests/lease-spec, ended by TERM, ends each run it started with the processes below it, and leaves no temporary file" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  stalled_runs
  signalled TERM "$BATS_TEST_TMPDIR/started" "$copy/tests/lease-spec"
  ((status != 0))
  assert_runs_ended
  assert_equal "$(leftovers)" ""
}

@test "tests/lease-spec, ended by TERM as soon as it has started a run, ends that run too" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  stalled_runs
  mkfifo "$BATS_TEST_TMPDIR/signalled.fifo"
  # On a loaded machine a TERM can reach tests/lease-spec just after a run's start. This one does:
  # at the script's first "set +m", which follows that start, once the run waits in the stub.
  cat >"$BATS_TEST_TMPDIR/term-after-a-start" <<'SH'
term_after_a_start() {
  [[ $BASH_COMMAND == 'set +m' ]] || return 0
  local tries=0
  until [[ -e $STARTED ]] || ((++tries > 400)); do sleep 0.05; done
  kill -TERM "$$"
}
[[ $0 != */tests/lease-spec ]] || trap term_after_a_start DEBUG
SH
  STARTED=$BATS_TEST_TMPDIR/started BASH_ENV=$BATS_TEST_TMPDIR/term-after-a-start \
    run -143 env --default-signal=TERM "$copy/tests/lease-spec" 3>&-
  assert_runs_ended
  assert_equal "$(leftovers)" ""
}

@test "tests/lease-spec, ended by TERM while it makes a run's directory, leaves no temporary file" {
  local copy=$BATS_TEST_TMPDIR/copy mkdir
  lease_checkout "$copy"
  stalled_runs
  mkfifo "$BATS_TEST_TMPDIR/signalled.fifo"
  mkdir=$(type -P mkdir)
  stub_command mkdir
  # The third run's mkdir sends the TERM, then makes its directory late: once the temporary
  # directory is gone, or after a second of it staying, as it does while the script waits for this.
  {
    printf 'real=%q\n' "$mkdir"
    cat <<'SH'
last=${!#}
if [[ $last == */fencedMakesNoEffect ]]; then
  kill -TERM "$PPID"
  tries=0
  while [[ -d ${last%/*} ]] && ((++tries <= 20)); do sleep 0.05; done
  exec "$real" -p "$last"
fi
exec "$real" "$@"
SH
  } | stub_script mkdir
  run -143 env --default-signal=TERM "$copy/tests/lease-spec" 3>&-
  assert_equal "$(leftovers)" ""
}

@test "tests/lease-spec refuses, naming each, when quint or java is missing" {
  local copy=$BATS_TEST_TMPDIR/copy bare
  lease_checkout "$copy"
  rm "$BATS_TEST_TMPDIR/stubs/quint" "$BATS_TEST_TMPDIR/stubs/java"
  bare=$(path_without quint java)
  PATH=$bare run -1 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$stderr" "lease-spec: needs quint java on PATH (quint 0.35.0 and a Java of 17 or later)"
  stub_command java
  PATH=$BATS_TEST_TMPDIR/stubs:$bare run -1 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$stderr" "lease-spec: needs quint on PATH (quint 0.35.0 and a Java of 17 or later)"
  rm "$BATS_TEST_TMPDIR/stubs/java"
  stub_command quint
  PATH=$BATS_TEST_TMPDIR/stubs:$bare run -1 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$stderr" "lease-spec: needs java on PATH (quint 0.35.0 and a Java of 17 or later)"
  [[ ! -e $STUB_CALLS/quint.log ]]
}

@test "tests/lease-spec --changed checks nothing, needing no tool, on a change to no lease path, and checks on one, which --list prints" {
  local copy=$BATS_TEST_TMPDIR/copy bare
  lease_checkout "$copy"
  rm "$BATS_TEST_TMPDIR/stubs/quint" "$BATS_TEST_TMPDIR/stubs/java"
  bare=$(path_without quint java)
  PATH=$bare run -0 --separate-stderr "$copy/tests/lease-spec" --changed base
  assert_equal "$output" "lease-spec: no lease path changed since base, nothing to check"
  echo 'more' >>"$copy/README.md"
  mkdir -p "$copy/crates/team-core/src/leases" "$copy/crates/team-model/src" "$copy/crates/team-core/specs"
  echo x >"$copy/crates/team-model/src/lib.rs"
  echo x >"$copy/crates/team-core/specs/lease.qnt"
  echo x >"$copy/crates/team-core/src/release.rs"
  echo x >"$copy/crates/team-core/src/writer.rs.orig"
  echo x >"$copy/tests/lease-spec.bats"
  mkdir -p "$copy/crates/team-core/tests"
  echo x >"$copy/crates/team-core/tests/lease_spec.rs.orig"
  echo x >"$copy/crates/team-core/tests/contract.rs"
  PATH=$bare run -0 --separate-stderr "$copy/tests/lease-spec" --changed base
  assert_equal "$output" "lease-spec: no lease path changed since base, nothing to check"
  PATH=$bare run -0 --separate-stderr "$copy/tests/lease-spec" --changed base --list
  assert_equal "$output" ""
  # Each lease path, committed or only in the working tree, untracked included; --list prints them
  # alone and checks nothing.
  echo x >"$copy/crates/team-core/src/lease.rs"
  echo x >"$copy/crates/team-core/src/leases/mod.rs"
  echo x >"$copy/crates/team-core/src/writer.rs"
  git -C "${copy:?}" switch -qc work
  git -C "${copy:?}" add crates/team-core/src/lease.rs
  git -C "${copy:?}" commit -qm 'change the lease'
  echo x >"$copy/crates/team-model/src/lease.rs"
  echo 'module lease { val x = 1 }' >"$copy/crates/team-core/spec/lease.qnt"
  echo x >"$copy/crates/team-core/spec/notes.md"
  echo x >"$copy/crates/team-core/tests/lease_spec.rs"
  PATH=$bare run -0 --separate-stderr "$copy/tests/lease-spec" --changed base --list
  assert_equal "$output" "crates/team-core/spec/lease.qnt
crates/team-core/spec/notes.md
crates/team-core/src/lease.rs
crates/team-core/src/leases/mod.rs
crates/team-core/src/writer.rs
crates/team-core/tests/lease_spec.rs
crates/team-model/src/lease.rs"
  # The script itself is a lease path: here a link to a shared changed copy, since a file of the
  # copied tests/ is a link to the run's shared copy, never written into, and no test writes an
  # executable of its own.
  git -C "${copy:?}" checkout -q -- .
  git -C "${copy:?}" clean -qfd
  shared_make tests-lease-spec-changed < <(cat "$REPO_ROOT/tests/lease-spec" && echo '# more')
  ln -f "$BATS_RUN_TMPDIR/shared/tests-lease-spec-changed" "$copy/tests/lease-spec"
  run -0 --separate-stderr "$copy/tests/lease-spec" --changed base --list
  assert_equal "$output" "crates/team-core/src/lease.rs
tests/lease-spec"
  # The base defaults to origin/dev, and the check runs after the paths.
  stub_command quint java
  git -C "${copy:?}" update-ref refs/remotes/origin/dev base
  run -0 --separate-stderr "$copy/tests/lease-spec" --changed
  assert_equal "$(head -n 3 <<<"$output")" "lease-spec: crates/team-core/src/lease.rs changed
lease-spec: tests/lease-spec changed
lease-spec: quint typecheck passed"
  assert_equal "$(verify_calls | wc -l)" 7
}

@test "tests/lease-spec refuses a base that is no commit, a missing origin/dev, and any other word" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  run -2 --separate-stderr "$copy/tests/lease-spec" --changed nocommit
  assert_contains "$stderr" "--changed: no commit nocommit"
  run -1 --separate-stderr "$copy/tests/lease-spec" --changed
  assert_equal "$stderr" "lease-spec: no origin/dev to compare with in $copy: fetch it, or name a base (tests/lease-spec --changed <base>)"
  run -2 --separate-stderr "$copy/tests/lease-spec" --changed base --list more
  run -2 --separate-stderr "$copy/tests/lease-spec" --changed base --other
  run -2 --separate-stderr "$copy/tests/lease-spec" --list
  run -2 --separate-stderr "$copy/tests/lease-spec" check
  [[ ! -e $STUB_CALLS/quint.log ]]
}

@test "tests/lease-spec runs the driver with AGENT_TEAM_QUINT=1 from the checkout after the invariants, and fails with it" {
  local copy=$BATS_TEST_TMPDIR/copy
  lease_checkout "$copy"
  stub_script cargo <<<'echo "quint=${AGENT_TEAM_QUINT-unset} cwd=$PWD" >>"$STUB_CALLS/cargo-env"'
  run -0 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$(tail -n 1 <<<"$output")" "lease-spec: the driver"
  assert_equal "$(cat "$STUB_CALLS/cargo.log")" '["nextest","run","-p","team-core","--test","lease_spec"]'
  assert_equal "$(cat "$STUB_CALLS/cargo-env")" "quint=1 cwd=$copy"
  stub_reply cargo '' 1
  rm "$STUB_FIXTURES/cargo.sh"
  run -1 --separate-stderr "$copy/tests/lease-spec"
  assert_equal "$stderr" "lease-spec: the driver failed"
}
