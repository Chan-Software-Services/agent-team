#!/usr/bin/env bats
# tests/run bats --clock-ahead <days> --touched <base>, the run CI's future-clock job makes: a
# fixture test comparing a date 30 days ahead with date +%s passes today and fails a year ahead, a
# test tagged wall-clock is not run there and is named, a jq whose now the shim does not move is
# refused, a change touching no bats file says so and passes, a changed fixture selects the bats
# files naming it (directly, by a directory, through a helper), a change to tests/run, tests/shards
# or the shim selects this file, the empty tree selects every file, --shard <k>/<n> splits the
# touched files by tests/shards' weights (the shards' lists together the unsharded one, each file in
# one shard, a shard with none passing with its own line, and so over the count tests/shards plan
# --files plans for them), and macOS, a missing cc and a malformed command line are refused. Each
# runs in a checkout of its own, with this checkout's bin/, tests/run, tests/shards and shim, and
# the vendored bats. The cases that build the shim need Linux and cc, and those that run a file
# under it a dynamically linked jq too, which the test shards' jq is not;
# each skips without them unless CLOCK_TESTS=require, which CI's future-clock job sets.

load helpers/common

setup() {
  sandbox
  unset TEAM_HOME
  export TEAM_JOBS=2
}

# Skips the test where the shim cannot be built (no Linux or no cc), or with jq, where a run under
# it is refused since jq is statically linked (ldd names no dynamic executable), as the jq release
# binary the test shards install is, unless CLOCK_TESTS=require: needs_shim [jq]
needs_shim() {
  local why=''
  if [[ $(uname -s) != Linux ]] || ! command -v cc >/dev/null; then
    why="the clock shim needs Linux and cc: $(uname -s), cc $(command -v cc || echo missing)"
  elif [[ ${1:-} == jq ]] && ! ldd "$(command -v jq)" >/dev/null 2>&1; then
    why="a run under the clock shim needs a dynamically linked jq, and $(command -v jq) is not"
  fi
  [[ -n $why ]] || return 0
  if [[ ${CLOCK_TESTS:-} == require ]]; then
    echo "CLOCK_TESTS=require, but $why" >&2
    return 1
  fi
  skip "$why"
}

# A checkout of its own at <copy>, committed and tagged base: this checkout's bin/, tests/run,
# tests/shards and tests/helpers/clockshift.c, the vendored bats by a link, a tests/later.bats
# whose one test compares a date 30 days ahead (written into the file) with date +%s, a
# tests/other.bats that passes on any date, and a fixture tests/fixtures/dates/due.json.
clock_checkout() {
  local copy=$1 due
  mkdir -p "$copy/tests/helpers" "$copy/tests/fixtures/dates"
  copy_bin "$copy/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$copy/tests/run"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  cp "$REPO_ROOT/tests/helpers/clockshift.c" "$copy/tests/helpers/clockshift.c"
  ln -s "$REPO_ROOT/tests/vendor" "$copy/tests/vendor"
  due=$(($(date +%s) + 30 * 86400))
  printf '@test "a date 30 days ahead is still to come" {\n  (($(date +%%s) < %d))\n}\n' "$due" >"$copy/tests/later.bats"
  printf '@test "any date" {\n  true\n}\n' >"$copy/tests/other.bats"
  echo '{"due": "in 30 days"}' >"$copy/tests/fixtures/dates/due.json"
  git -C "${copy:?}" init -q
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm base
  git -C "${copy:?}" tag base
}

# A directory of links to every command on PATH but <names>, the first of each name as PATH finds
# it, printed, for a PATH with none of them (the machine's own cc is under /usr/bin).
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

# The usage line tests/run prints on a malformed command line.
clock_usage="run: usage: tests/run [shellcheck [--changed [<base>] [--list]]|bats [--shard <k>/<n> [--files <file>] [--list]|--changed [<base>] [--list]|--clock-ahead <days> --touched <base> [--shard <k>/<n>] [--list]]|toolkits [--changed [<base>] [--list]]|rust [--changed [<base>] [--list]|--tests]]"

@test "a test comparing a date 30 days ahead with the clock passes with no shift and fails a year ahead" {
  needs_shim jq
  local copy=$BATS_TEST_TMPDIR/copy
  clock_checkout "$copy"
  run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$copy/tests/later.bats"
  echo '# touched' >>"$copy/tests/later.bats"
  run -1 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$(head -n 2 <<<"$output")" $'clock-ahead 365 days: 1 of 2 files touched since base\n  tests/later.bats'
  assert_contains "$output" "not ok tests/later.bats ("
  assert_contains "$output" "not ok 1 a date 30 days ahead is still to come"
  assert_contains "$output" "bats: 0 tests passed; 1 of 1 files failed"
  # Twenty days ahead, the date is still to come.
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 20 --touched base
  assert_contains "$output" "bats: 1 tests passed; 0 of 1 files failed"
  # Its directory, the shim's build among it, is gone once it exits.
  assert_equal "$(ls -A "$TMPDIR")" ""
}

@test "a test tagged wall-clock is not run a year ahead, and is named after the file lines" {
  needs_shim jq
  local copy=$BATS_TEST_TMPDIR/copy
  clock_checkout "$copy"
  # Written by printf, since bats rewrites a line of the test file that begins with @test.
  printf '%s\n' '' '# bats test_tags=wall-clock' '@test "a file written now is new" {' \
    '  touch "$BATS_TEST_TMPDIR/new"' '  (($(date +%s) - $(stat -c %Y "$BATS_TEST_TMPDIR/new") < 60))' '}' '' \
    '# bats test_tags=slow, wall-clock' '@test "a tag among others" {' '  false' '}' >>"$copy/tests/other.bats"
  # Today the file-time test passes, and the last fails on any day.
  run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$copy/tests/other.bats"
  assert_contains "$output" "ok 2 a file written now is new"
  assert_contains "$output" "not ok 3 a tag among others"
  # A year ahead, only the untagged test runs, and the tagged ones are named.
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_contains "$output" "ok tests/other.bats ("
  assert_contains "$output" "bats: 1 tests passed; 0 of 1 files failed"
  assert_equal "$(grep -F '# not run' <<<"$output")" \
    $'tests/other.bats: a file written now is new # not run: tagged wall-clock\ntests/other.bats: a tag among others # not run: tagged wall-clock'
}

# A static jq, as the jq release binary is, never loads the shim, so its now reads the real clock
# beside date's moved one, and every test mixing the two would fail on that alone.
@test "a jq whose now the shim does not move is refused, naming it, before any file runs" {
  needs_shim
  local copy=$BATS_TEST_TMPDIR/copy real_jq
  clock_checkout "$copy"
  echo '# touched' >>"$copy/tests/later.bats"
  real_jq=$(command -v jq)
  stub_command jq
  stub_script jq <<SH
if [[ \$* == "-n now | floor" ]]; then echo 1000; exit; fi
exec "$real_jq" "\$@"
SH
  run -1 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_contains "$output" "clock-ahead: jq's now read 1000 under tests/helpers/clockshift.c, not 365 days past "
  assert_contains "$output" ": $BATS_TEST_TMPDIR/stubs/jq is a static binary or loads no shim, so a test reading its now beside date's would fail on the two clocks alone; put a dynamically linked jq first on PATH"
  [[ $output != *"tests passed"* ]]
}

@test "a change touching no bats file says so and passes, and --list prints nothing" {
  needs_shim
  local copy=$BATS_TEST_TMPDIR/copy
  clock_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$(head -n 1 <<<"$output")" "clock-ahead: no bats file touched since base"
  # A change to other files, a fixture no bats file names among them, touches none.
  echo '# the readme' >"$copy/README.md"
  echo '{}' >"$copy/tests/fixtures/unnamed.json"
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm 'change no bats file'
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$(head -n 1 <<<"$output")" "clock-ahead: no bats file touched since base"
  [[ $output != *"tests passed"* ]]
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" ""
}

@test "the files touched are those committed since the base's merge base, changed in the working tree or untracked" {
  local copy=$BATS_TEST_TMPDIR/copy
  clock_checkout "$copy"
  git -C "${copy:?}" switch -qc work
  echo '# committed' >>"$copy/tests/other.bats"
  git -C "${copy:?}" commit -qam 'change other.bats'
  # A commit on the base's side after the branch point touches nothing here.
  git -C "${copy:?}" switch -q --detach base
  echo '@test "on dev" { true; }' >"$copy/tests/dev-only.bats"
  git -C "${copy:?}" add tests/dev-only.bats
  git -C "${copy:?}" commit -qm 'dev moves on'
  git -C "${copy:?}" tag -f base >/dev/null
  git -C "${copy:?}" switch -q work
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" tests/other.bats
  echo '# in the working tree' >>"$copy/tests/later.bats"
  echo '@test "new" { true; }' >"$copy/tests/new.bats"
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" $'tests/later.bats\ntests/new.bats\ntests/other.bats'
  # A deleted bats file is not run.
  git -C "${copy:?}" rm -q tests/other.bats
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" $'tests/later.bats\ntests/new.bats'
}

@test "a changed fixture selects the bats files naming it, one of its directories, or a helper that does" {
  local copy=$BATS_TEST_TMPDIR/copy
  clock_checkout "$copy"
  echo '@test "reads it" { cat "$BATS_TEST_DIRNAME/fixtures/dates/due.json"; }' >"$copy/tests/by-file.bats"
  echo '@test "copies the directory" { cp -R "$BATS_TEST_DIRNAME/fixtures/dates" "$BATS_TEST_TMPDIR"; }' >"$copy/tests/by-dir.bats"
  echo '@test "globs it" { ls "$BATS_TEST_DIRNAME"/fixtures/dates/*.json; }' >"$copy/tests/by-glob.bats"
  printf 'load helpers/dates\n@test "through the helper" { true; }\n' >"$copy/tests/by-helper.bats"
  echo 'dates() { cat "$REPO_ROOT/tests/fixtures/dates/due.json"; }' >"$copy/tests/helpers/dates.bash"
  # A name that only begins like the fixture's directory, or another fixture, selects nothing.
  echo '@test "another" { cat "$BATS_TEST_DIRNAME/fixtures/dates-old/due.json" "$BATS_TEST_DIRNAME/fixtures/due.json"; }' >"$copy/tests/unrelated.bats"
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm fixtures
  git -C "${copy:?}" tag -f base >/dev/null
  echo '{"due": "tomorrow"}' >"$copy/tests/fixtures/dates/due.json"
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" $'tests/by-dir.bats\ntests/by-file.bats\ntests/by-glob.bats\ntests/by-helper.bats'
}

@test "a change to tests/run, tests/shards or the clock shim selects tests/tests-run-clock.bats" {
  local copy=$BATS_TEST_TMPDIR/copy path
  clock_checkout "$copy"
  echo '@test "the clock run" { true; }' >"$copy/tests/tests-run-clock.bats"
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm 'the clock tests'
  git -C "${copy:?}" tag -f base >/dev/null
  for path in tests/run tests/shards tests/helpers/clockshift.c; do
    git -C "${copy:?}" checkout -q base -- .
    # A copy of its own first, since tests/run and tests/shards are links to the run's shared files.
    cp "$copy/$path" "$copy/$path.new"
    mv "$copy/$path.new" "$copy/$path"
    chmod u+w "$copy/$path"
    echo >>"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
    assert_equal "$output" tests/tests-run-clock.bats
  done
  # Without the file, nothing is selected.
  git -C "${copy:?}" rm -q tests/tests-run-clock.bats
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" ""
}

@test "the empty tree as the base touches every bats file" {
  local copy=$BATS_TEST_TMPDIR/copy empty
  clock_checkout "$copy"
  empty=$(git -C "${copy:?}" hash-object -t tree /dev/null)
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --list
  assert_equal "$output" $'tests/later.bats\ntests/other.bats'
}

# clock_checkout's checkout with four more bats files of different sizes, tagged base again, so
# that tests/shards, which weighs files by their bytes with no timings, splits the six unevenly.
shard_checkout() {
  local copy=$1 n
  clock_checkout "$copy"
  for n in 1 2 3 4; do
    printf '@test "any date %s" {\n  true\n}\n%s' "$n" "$(printf '# padding\n%.0s' $(seq 1 $((n * 40))))" >"$copy/tests/more$n.bats"
  done
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm 'more files'
  git -C "${copy:?}" tag -f base >/dev/null
}

@test "--shard <k>/<n> lists the touched files as tests/shards splits them, the shards' lists together the unsharded list, each file once" {
  local copy=$BATS_TEST_TMPDIR/copy empty n k all='' shards='' clock_files
  shard_checkout "$copy"
  empty=$(git -C "${copy:?}" hash-object -t tree /dev/null)
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --list
  all=$output
  assert_equal "$(wc -l <<<"$all")" 6
  for n in 1 2 3 4; do
    shards=''
    for ((k = 1; k <= n; k++)); do
      run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --shard "$k/$n" --list
      shards+=${output:+$output$'\n'}
    done
    # The same files, sorted, with no file twice.
    assert_equal "$(LC_ALL=C sort <<<"${shards%$'\n'}")" "$all"
  done
  # One shard of one is the whole list, and each file is in the shard tests/shards gives it, which
  # tests/run bats --shard says too (the touched files being all of them here).
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --shard 1/1 --list
  assert_equal "$(LC_ALL=C sort <<<"$output")" "$all"
  for k in 1 2 3; do
    run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --shard "$k/3" --list
    clock_files=$output
    run -0 --separate-stderr "$copy/tests/run" bats --shard "$k/3" --list
    assert_equal "$clock_files" "$(grep -xF -f <(echo "$all") <<<"$output")"
  done
  # A shard lists only the files a change touches, not its whole share of the suite.
  echo '# touched' >>"$copy/tests/more1.bats"
  git -C "${copy:?}" commit -qam touch
  shards=''
  for k in 1 2 3; do
    run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard "$k/3" --list
    shards+=$output
  done
  assert_equal "$shards" tests/more1.bats
}

# future-clock's count comes from tests/shards plan over the files the change touches, and the
# shards of that count together list those files, each once, as the job runs them.
@test "the shards tests/shards plan --files plans for the touched files together list them, each once" {
  local copy=$BATS_TEST_TMPDIR/copy empty plan n k shards all
  shard_checkout "$copy"
  empty=$(git -C "${copy:?}" hash-object -t tree /dev/null)
  # Two light files touched: one shard, which lists both.
  echo '# touched' >>"$copy/tests/more1.bats"
  echo '# touched' >>"$copy/tests/more2.bats"
  git -C "${copy:?}" commit -qam touch
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  all=$output
  printf '%s\n' "$all" >"$copy/touched"
  assert_equal "$all" $'tests/more1.bats\ntests/more2.bats'
  plan=$(GITHUB_ACTIONS='' "$copy/tests/shards" plan 2 --files "$copy/touched" 2>/dev/null)
  assert_equal "$plan" $'count=1\nshards=[1]'
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard 1/1 --list
  assert_equal "$(LC_ALL=C sort <<<"$output")" "$all"
  # Every file touched, with timings that make one shard too long: the plan's own count of shards
  # lists each file once.
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --list
  all=$output
  printf '%s\n' "$all" >"$copy/touched"
  printf 'file\tlinux\tmacos\n' >"$copy/timings.tsv"
  while IFS= read -r k; do printf '%s\t1000\t1000\n' "$k"; done <<<"$all" >>"$copy/timings.tsv"
  plan=$(TESTS_TIMINGS=$copy/timings.tsv GITHUB_ACTIONS='' "$copy/tests/shards" plan 1 --files "$copy/touched" 2>/dev/null)
  n=$(sed -n 's/^count=//p' <<<"$plan")
  ((n > 1)) || { echo "six files of 1000 seconds, one at once, plan $n shard" >&2; return 1; }
  shards=''
  for ((k = 1; k <= n; k++)); do
    TESTS_TIMINGS=$copy/timings.tsv run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched "$empty" --shard "$k/$n" --list
    shards+=${output:+$output$'\n'}
  done
  assert_equal "$(LC_ALL=C sort <<<"${shards%$'\n'}")" "$all"
}

@test "a shard with no touched file prints its own line and passes, the shard with one runs it" {
  needs_shim jq
  local copy=$BATS_TEST_TMPDIR/copy k have='' none=''
  shard_checkout "$copy"
  echo '# touched' >>"$copy/tests/more1.bats"
  git -C "${copy:?}" commit -qam touch
  for k in 1 2 3; do
    run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard "$k/3" --list
    if [[ -n $output ]]; then have=$k; else none+="$k "; fi
  done
  [[ -n $have && -n $none ]]
  for k in $none; do
    run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard "$k/3"
    assert_equal "$(head -n 1 <<<"$output")" "clock-ahead: no bats file touched in shard $k/3 since base"
    [[ $output != *"tests passed"* ]]
  done
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard "$have/3"
  assert_equal "$(head -n 2 <<<"$output")" $'clock-ahead 365 days: 1 of 6 files touched in shard '"$have"$'/3 since base\n  tests/more1.bats'
  assert_contains "$output" "bats: 1 tests passed; 0 of 1 files failed"
  # A shard past the count of touched files, and of files.
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --shard 9/9
  assert_equal "$(head -n 1 <<<"$output")" "clock-ahead: no bats file touched in shard 9/9 since base"
}

@test "macOS, any other system but Linux, and a missing cc are refused with their reasons, before any file runs" {
  local copy=$BATS_TEST_TMPDIR/copy stubs
  clock_checkout "$copy"
  echo '# touched' >>"$copy/tests/later.bats"
  as_macos
  run -1 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$stderr" "run: --clock-ahead runs only on Linux: macOS has no LD_PRELOAD to load tests/helpers/clockshift.c into every process"
  # --list runs nothing, so it lists on macOS too.
  run -0 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base --list
  assert_equal "$output" tests/later.bats
  stub_reply uname FreeBSD
  run -1 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$stderr" "run: --clock-ahead runs only on Linux, whose LD_PRELOAD loads tests/helpers/clockshift.c into every process, not on FreeBSD"
  stub_reply uname Linux
  unset HOMEBREW_PREFIX
  stubs=$(path_without cc)
  PATH=$stubs run -1 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched base
  assert_equal "$stderr" "run: --clock-ahead builds tests/helpers/clockshift.c with cc, and no cc is on PATH: install a C compiler"
}

@test "a malformed --clock-ahead command line is a usage error, and a base that is no commit or tree is named" {
  local copy=$BATS_TEST_TMPDIR/copy args
  clock_checkout "$copy"
  for args in '--clock-ahead' '--clock-ahead 365' '--clock-ahead 0 --touched base' '--clock-ahead 365x --touched base' \
    '--clock-ahead 100000 --touched base' '--clock-ahead 365 --base base' '--clock-ahead 365 --touched' \
    '--clock-ahead 365 --touched base --list x' '--clock-ahead 365 --touched base --shard' \
    '--clock-ahead 365 --touched base --shard 0/3' '--clock-ahead 365 --touched base --shard 4/3' \
    '--clock-ahead 365 --touched base --shard 1' '--clock-ahead 365 --touched base --shard a/b' \
    '--clock-ahead 365 --touched base --shard 1/3x' '--clock-ahead 365 --touched base --shard 1/3 x' \
    '--clock-ahead 365 --touched base --shard 1/3 --list x' '--clock-ahead 365 --touched base --list --shard 1/3' \
    '--clock-ahead 365 --touched base --shard 1/3 --shard 2/3'; do
    # shellcheck disable=SC2086 # each case's words
    run -2 --separate-stderr "$copy/tests/run" bats $args
    assert_equal "$stderr" "$clock_usage"
  done
  run -2 --separate-stderr "$copy/tests/run" bats --clock-ahead 365 --touched nothing-here
  assert_equal "$stderr" "run: --touched: no commit or tree nothing-here; ${clock_usage#run: }"
}
