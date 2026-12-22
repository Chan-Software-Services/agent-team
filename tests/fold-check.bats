#!/usr/bin/env bats
# tests/fold-check: the Rust fold (teamd ledger fold, check-lifecycle and replay-check, on the
# suite's teamd, TEAM_TEAMD) against the jq oracle's over tests/fixtures/fold/ledger.jsonl, a
# synthetic ledger of every schema version reaching every effect, cause and path of the lifecycle
# table, and over tests/fixtures/ledger-shapes/v0-v1.jsonl, one line of each shape of versions 0 and
# 1: the two agree, and an oracle copy with one line changed is named by task and path, never by an
# event's content, and exits 1;
# tests/fixtures/fold/teamd-rewriting-replay-check stands in for teamd to make replay-check alone
# differ, break a plan or fail. With TEAM_TEAMD unset, as a session runs it, it folds with the
# teamd its own checkout built. The fixture's chain is checked with sha256sum, by no team code.

load helpers/common

setup() {
  sandbox
  fixture=$REPO_ROOT/tests/fixtures/fold/ledger.jsonl
  oracle=$BATS_TEST_TMPDIR/oracle
  cp -R "$REPO_ROOT/bin/lib" "$oracle"
}

@test "the Rust fold, check-lifecycle and replay-check agree with the jq oracle on the fixture" {
  run -0 --separate-stderr "$REPO_ROOT/tests/fold-check" "$fixture"
  assert_equal "$output" "$fixture: 12 tasks: the Rust fold agrees with the jq fold
$fixture: check-lifecycle agrees, 34 of 149 lines break the table
$fixture: replay-check agrees, 34 of 149 lines break a table"
  assert_equal "$stderr" ""
}

@test "the Rust fold, check-lifecycle and replay-check agree with the jq oracle on the ledger shapes of versions 0 and 1" {
  local shapes=$REPO_ROOT/tests/fixtures/ledger-shapes/v0-v1.jsonl
  run -0 --separate-stderr "$REPO_ROOT/tests/fold-check" "$shapes"
  assert_equal "$output" "$shapes: 48 tasks: the Rust fold agrees with the jq fold
$shapes: check-lifecycle agrees, 46 of 48 lines break the table
$shapes: replay-check agrees, 46 of 48 lines break a table"
  assert_equal "$stderr" ""
}

@test "each chained line of the fixture names the sha256sum of what its prev covers" {
  local ledger i expected chained=0 previous_chained=0
  mapfile -t ledger <"$fixture"
  for i in "${!ledger[@]}"; do
    if [[ ${ledger[i]} == '{'* ]] && jq -e 'has("v")' >/dev/null 2>&1 <<<"${ledger[i]}"; then
      if ((previous_chained)); then
        expected=$(printf '%s' "${ledger[i - 1]}" | sha256sum)
      else
        expected=$(printf '%s\n' "${ledger[@]:0:i}" | sha256sum)
      fi
      assert_equal "line $((i + 1)): $(jq -r .prev <<<"${ledger[i]}")" "line $((i + 1)): ${expected%% *}"
      chained=$((chained + 1))
      previous_chained=1
    else
      previous_chained=0
    fi
  done
  assert_equal "$chained" 21
}

@test "with no seam set it folds with the teamd built in the checkout it is run from" {
  local checkout=$BATS_TEST_TMPDIR/checkout
  mkdir -p "$checkout/tests" "$checkout/target/release"
  copy_bin "$checkout/bin"
  cp "$REPO_ROOT/tests/fold-check" "$checkout/tests/"
  printf '#!/bin/sh\necho "$2" >>"%s"\nexec "%s" "$@"\n' "$BATS_TEST_TMPDIR/ran" "$TEAMD_FOR_TESTS" \
    >"$checkout/target/release/teamd"
  chmod +x "$checkout/target/release/teamd"
  unset TEAM_TEAMD
  run -0 --separate-stderr "$checkout/tests/fold-check" "$fixture"
  assert_equal "${lines[0]}" "$fixture: 12 tasks: the Rust fold agrees with the jq fold"
  assert_equal "$(<"$BATS_TEST_TMPDIR/ran")" "fold
check-lifecycle
replay-check"
}

@test "an oracle whose table starts the bug path elsewhere names the one task and its first differing path" {
  sed -i '/^    "bug": {$/,/^    },$/ s/"start": "building"/"start": "planning"/' "$oracle/lifecycle.json"
  run -1 cmp -s "$REPO_ROOT/bin/lib/lifecycle.json" "$oracle/lifecycle.json"
  run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" --oracle "$oracle" "$fixture"
  assert_equal "$output" "$fixture: the Rust fold differs from the jq fold for 1 of 12 tasks
T5: .lifecycle.since
$fixture: check-lifecycle agrees, 34 of 149 lines break the table
$fixture: replay-check agrees, 34 of 149 lines break a table"
}

@test "a difference in every task names the first five, in the ledger's order" {
  sed -i 's/counts: {}, seen: 0};$/counts: {}, seen: 1};/' "$oracle/ledger.jq"
  run -1 cmp -s "$REPO_ROOT/bin/lib/ledger.jq" "$oracle/ledger.jq"
  run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" --oracle "$oracle" "$fixture"
  assert_equal "$output" "$fixture: the Rust fold differs from the jq fold for 12 of 12 tasks
T1: .lifecycle.seen
T2: .lifecycle.seen
T3: .lifecycle.asks[0].i
T4: .lifecycle.seen
T5: .lifecycle.seen
$fixture: check-lifecycle agrees, 34 of 149 lines break the table
$fixture: replay-check agrees, 34 of 149 lines break a table"
}

@test "a check-lifecycle and replay-check difference is named by its path and both counts" {
  sed -i 's/is not opened (no opened event), and it takes only/is not open, and takes only/' "$oracle/ledger.jq"
  run -1 cmp -s "$REPO_ROOT/bin/lib/ledger.jq" "$oracle/ledger.jq"
  run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" --oracle "$oracle" "$fixture"
  assert_equal "${#lines[@]}" 3
  assert_equal "${lines[0]}" "$fixture: 12 tasks: the Rust fold agrees with the jq fold"
  [[ ${lines[1]} =~ ^"$fixture: check-lifecycle differs at .bad["[0-9]+"].problems[0]: teamd finds 34 of 149 lines break the table, the jq oracle 34 of 149"$ ]]
  [[ ${lines[2]} =~ ^"$fixture: replay-check differs at .bad["[0-9]+"].problems[0]: teamd finds 34 of 149 lines break the lifecycle table, the jq oracle 34 of 149"$ ]]
}

@test "a replay-check that alone differs is named by its path and exits 1" {
  local teamd=$TEAM_TEAMD
  FOLD_TEAMD=$teamd FOLD_REWRITE=differ TEAM_TEAMD=$REPO_ROOT/tests/fixtures/fold/teamd-rewriting-replay-check \
    run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" "$fixture"
  assert_equal "${#lines[@]}" 3
  assert_equal "${lines[0]}" "$fixture: 12 tasks: the Rust fold agrees with the jq fold"
  assert_equal "${lines[1]}" "$fixture: check-lifecycle agrees, 34 of 149 lines break the table"
  assert_equal "${lines[2]}" "$fixture: replay-check differs at .bad[0].problems[0]: teamd finds 34 of 149 lines break the lifecycle table, the jq oracle 34 of 149"
  assert_equal "$stderr" ""
}

@test "a plan break counts among the lines that break a table and leaves replay-check agreeing" {
  local teamd=$TEAM_TEAMD
  FOLD_TEAMD=$teamd FOLD_REWRITE=plan TEAM_TEAMD=$REPO_ROOT/tests/fixtures/fold/teamd-rewriting-replay-check \
    run -0 --separate-stderr "$REPO_ROOT/tests/fold-check" "$fixture"
  assert_equal "${lines[2]}" "$fixture: replay-check agrees, 35 of 149 lines break a table"
}

@test "a failing replay-check stops the check with its reason" {
  local teamd=$TEAM_TEAMD
  FOLD_TEAMD=$teamd FOLD_REWRITE=fail TEAM_TEAMD=$REPO_ROOT/tests/fixtures/fold/teamd-rewriting-replay-check \
    run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" "$fixture"
  assert_equal "$stderr" "fold-check: teamd ledger replay-check failed on $fixture"
  assert_equal "$output" ""
}

@test "a malformed command line, a missing ledger and an incomplete oracle are refused" {
  run -2 --separate-stderr "$REPO_ROOT/tests/fold-check"
  assert_equal "$stderr" "fold-check: usage: tests/fold-check [--oracle <lib dir>] <ledger>"
  run -2 --separate-stderr "$REPO_ROOT/tests/fold-check" "$fixture" "$fixture"
  run -2 --separate-stderr "$REPO_ROOT/tests/fold-check" --oracle
  run -2 --separate-stderr "$REPO_ROOT/tests/fold-check" --nope "$fixture"
  run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" "$BATS_TEST_TMPDIR/none.jsonl"
  assert_equal "$stderr" "fold-check: no ledger $BATS_TEST_TMPDIR/none.jsonl"
  rm "$oracle/repo-moves.json"
  run -1 --separate-stderr "$REPO_ROOT/tests/fold-check" --oracle "$oracle" "$fixture"
  assert_equal "$stderr" "fold-check: the oracle $oracle has no repo-moves.json"
  assert_equal "$output" ""
}
