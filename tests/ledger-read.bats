#!/usr/bin/env bats
# bin/lib/ledger-read.sh: ledger_jq gives jq only the definitions of ledger.jq a program reaches,
# with the answers of the whole library, which each test takes from the whole library as its oracle:
# jq run on the library's own files. The cases where the whole library is loaded after all are
# reached by a copy of bin/ whose ledger-slice.awk is another. Which load ran is read from jq's
# argument, whose text includes the module ledger only when all of it is loaded.

load helpers/common

setup() {
  sandbox
  lib=$REPO_ROOT/bin/lib
  export TEAM_HOME=$BATS_TEST_TMPDIR/home
  mkdir -p "$TEAM_HOME"
}

# ledger_jq of the checkout at <root> with the arguments after it: read_with <root> <arg>...
read_with() {
  bash -c 'source "$1/bin/lib/team.sh"; ledger_jq "${@:2}"' _ "$@"
}

# The oracle: <program> on the whole library, <includes> ahead of it:
# whole <includes> <program> [jq options and files...]
whole() {
  jq -L "$lib" --slurpfile contract "$lib/ledger-contract.json" --arg home "$HOME" \
    "$1 include \"ledger\"; include \"upcast\"; \$contract[0] as \$contract | $2" "${@:3}"
}

# A copy of the checkout's bin/ at $copy whose ledger-slice.awk is stdin: slice_with
slice_with() {
  copy=$BATS_TEST_TMPDIR/copy
  rm -rf "${copy:?}"
  mkdir -p "$copy"
  copy_bin "$copy/bin"
  rm "$copy/bin/lib/ledger-slice.awk"
  cat >"$copy/bin/lib/ledger-slice.awk"
}

# Log each jq call's arguments, one JSON array a line, and run the machine's own jq: log_jq
log_jq() {
  command -v jq >"$STUB_FIXTURES/jq.real"
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
exec "$real" "$@"
STUB
}

# The loads of ledger.jq since the last call, "cut" or "whole" each, in order: loads
loads() {
  local line all=()
  while IFS= read -r line; do
    case $line in
      *'include \"ledger\"'*) all+=(whole) ;;
      *'import \"lifecycle\"'*) all+=(cut) ;;
    esac
  done <"$STUB_CALLS/jq.log"
  : >"$STUB_CALLS/jq.log"
  echo "${all[*]}"
}

# Each definition jq finds in the module <dir>/<name>.jq, name/arity: module_defs <dir> <name>
module_defs() {
  jq -L "$1" -nr --arg module "$2" '$module | modulemeta | .defs[]' | LC_ALL=C sort
}

# Each definition the awk finds in the module <dir>/<name>.jq, name/arity: those its text for a
# program of one name defines with that name, over every name jq finds there.
#   slice_defs <dir> <name>
slice_defs() {
  local name
  module_defs "$1" "$2" | sed 's|/.*||' | uniq | while IFS= read -r name; do
    PROGRAM=$name awk -f "$lib/ledger-slice.awk" "$1/$2.jq" | NAME=$name awk '
      match($0, /^def [A-Za-z0-9_]+/) && substr($0, 5, RLENGTH - 4) == ENVIRON["NAME"] {
        rest = substr($0, RLENGTH + 1)
        arity = 0
        if (rest ~ /^\(/) { sub(/\).*/, "", rest); arity = gsub(/;/, "", rest) + 1 }
        print ENVIRON["NAME"] "/" arity
      }'
  done | LC_ALL=C sort
}

@test "the definitions the awk finds in ledger.jq are jq's, and one indented or sharing a line is not found" {
  run -0 module_defs "$lib" ledger
  local defs=$output
  assert_contains "$defs" "lifecycle/0"
  run -0 slice_defs "$lib" ledger
  assert_equal "$output" "$defs"

  # What a later change of ledger.jq must not do, so the comparison above names it.
  local dir=$BATS_TEST_TMPDIR/module
  mkdir "$dir"
  cat >"$dir/bad.jq" <<'JQ'
def first_one($a; $b): $a + $b;
def first_one: 1;
  def indented: 2;
def leads: 3; def shares: 4;
JQ
  run -0 module_defs "$dir" bad
  assert_equal "$output" $'first_one/0\nfirst_one/2\nindented/0\nleads/0\nshares/0'
  run -0 slice_defs "$dir" bad
  assert_equal "$output" $'first_one/0\nfirst_one/2\nleads/0'
}

@test "each definition of ledger.jq and of architecture.jq compiles alone from its cut-down text" {
  # A text that lacks a definition is said on stderr, in ledger_jq's line about the whole library.
  module_defs "$lib" ledger >"$BATS_TEST_TMPDIR/ledger"
  module_defs "$lib" architecture >"$BATS_TEST_TMPDIR/architecture"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  run -0 --separate-stderr bash -c '
    source "$1/bin/lib/team.sh"
    # Call each definition of the list <file>, never run: calls <file> [--include <module>]
    calls() {
      local def args count=0
      while IFS=/ read -r def args; do
        ((args == 0)) || def+="($(printf "null%.0s;" $(seq "$args")))" def=${def/;)/)}
        ledger_jq "${@:2}" "empty | $def" -n || echo "$def: exit $?"
        count=$((count + 1))
      done <"$1"
      echo "$count"
    }
    calls "$2/ledger"
    calls "$2/architecture" --include architecture' _ "$REPO_ROOT" "$BATS_TEST_TMPDIR"
  assert_equal "$stderr" ""
  assert_equal "$output" "$(wc -l <"$BATS_TEST_TMPDIR/ledger")
$(wc -l <"$BATS_TEST_TMPDIR/architecture")"
}

@test "no definition of ledger.jq has the name and arity of a jq builtin, or of one of the modules loaded after it" {
  # The awk takes a builtin's name for ledger.jq's, and a module after it would win a shared name.
  local module
  module_defs "$lib" ledger >"$BATS_TEST_TMPDIR/ledger"
  LC_ALL=C run -0 comm -12 "$BATS_TEST_TMPDIR/ledger" <(jq -nr 'builtins[]' | LC_ALL=C sort)
  assert_equal "$output" ""
  for module in upcast architecture; do
    module_defs "$lib" "$module" >"$BATS_TEST_TMPDIR/$module"
    [[ -s $BATS_TEST_TMPDIR/$module ]]
    LC_ALL=C run -0 comm -12 "$BATS_TEST_TMPDIR/ledger" "$BATS_TEST_TMPDIR/$module"
    assert_equal "$output" ""
  done
}

@test "no script ends jq with exit 3, by which ledger_jq knows a program that did not compile" {
  run -1 grep -rnE 'halt_error\( *3 *\)' "$REPO_ROOT/bin"
}

@test "no script but team-time loads all of ledger.jq in a program of its own, or gives jq its own contract" {
  # team-time's modules define names ledger.jq also defines, so it names the library itself.
  run -0 grep -rlE --exclude='*.jq' 'include \\?"ledger\\?"' "$REPO_ROOT/bin"
  assert_equal "$(LC_ALL=C sort <<<"$output")" "$lib/ledger-read.sh
$REPO_ROOT/bin/team-time"
  run -0 grep -rlE -e '--(slurpfile|rawfile|argjson|arg) contract ' "$REPO_ROOT/bin"
  assert_equal "$output" "$lib/ledger-read.sh"
}

@test "a program gives the whole library's answer with and without the module it includes, in both loads" {
  local fixture=$REPO_ROOT/tests/fixtures/fold/ledger.jsonl includes program root row
  slice_with <<<'BEGIN { exit 1 }'
  log_jq
  # The modules ahead of the program, then the program, which reads the fixture's ledger.
  local rows=(
    '|ledger_events | by_task | map_values(lifecycle)'
    'architecture|ledger_events | architecture_status({steps: [{step: 1, task: "T1"}], error: null}) | ., architecture_status_text'
    'capacity stack|[ledger_events] | length, ([{}] | capacity_settings), (90 | memory_size)'
    'stack|(5400, 45) | duration'
  )
  for row in "${rows[@]}"; do
    includes=${row%%|*} program=${row#*|}
    local options=() oracle='' module
    for module in $includes; do
      options+=(--include "$module")
      oracle+="include \"$module\"; "
    done
    run -0 whole "$oracle" "$program" -nRc "$fixture"
    local answer=$output
    [[ -n $answer ]]
    loads >/dev/null
    for root in "$REPO_ROOT" "$copy"; do
      run -0 --separate-stderr read_with "$root" "${options[@]}" "$program" -nRc "$fixture"
      assert_equal "$output" "$answer"
      assert_equal "$stderr" ""
    done
    assert_equal "$(loads)" "cut whole"
  done
  # The last row's answer is ledger.jq's duration, not stack.jq's, which says 1h and 45s.
  assert_equal "$answer" $'"1h30m"\n"0m"'
}

@test "the options, files and stdin after the program reach jq, and jq's exit codes and stderr the caller" {
  local file=$BATS_TEST_TMPDIR/file
  echo '{"a": 1}' >"$file"
  run -0 --separate-stderr read_with "$REPO_ROOT" '$ARGS.positional + [(60 | duration), $home, ($contract | type)] | join(" ")' -nr --args a "b c"
  assert_equal "$output" "a b c 1m $HOME object"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  run -0 --separate-stderr bash -c 'source "$1/bin/lib/team.sh"
    ledger_jq "[\$x[], .a, (60 | duration)]" -c --slurpfile x <(echo 5; echo 6) "$2"
    ledger_jq ".a, (60 | duration)" -c <"$2"
    ledger_jq "# a comment ends it, or tells \(\$contract)
      .a # and here" -c - <"$2"' _ "$REPO_ROOT" "$file"
  assert_equal "$output" $'[5,6,1,"1m"]\n1\n"1m"\n1'
  assert_equal "$stderr" ""
  run -1 --separate-stderr read_with "$REPO_ROOT" .b -e "$file"
  assert_equal "$output" null
  run -4 --separate-stderr read_with "$REPO_ROOT" '"no newline" | halt_error(4)' -n
  assert_equal "$stderr" "no newline"
  # To the byte, the blank lines at its end too.
  local program='1, ("two\nlines\n\n" | error)' status=0
  read_with "$REPO_ROOT" "$program" -n >"$file.out" 2>"$file.err" || status=$?
  assert_equal "$status $(<"$file.out")" "5 1"
  whole '' "$program" -n >"$file.out" 2>"$file.whole" || true
  assert_contains "$(<"$file.whole")" lines
  cmp "$file.err" "$file.whole"
  # A program that is wrong itself fails as it does on the whole library, after ledger_jq's line.
  run -3 --separate-stderr read_with "$REPO_ROOT" 'no_such_definition' -n
  assert_contains "$stderr" "no_such_definition/0 is not defined"
}

@test "a program whose text lacks a definition runs again on the whole library, or says so where a pipe may be spent" {
  # The awk of a copy misses the definition the program names.
  slice_with < <(cat "$lib/ledger-slice.awk"; echo '/^def duration/ { delete defs["duration"] }')
  local file=$BATS_TEST_TMPDIR/file said
  printf '%s\n' 60 7200 >"$file"
  said="ledger_jq: ledger-slice.awk left out a definition this program needs, or the program is wrong"
  log_jq
  run -0 --separate-stderr read_with "$copy" duration -r "$file"
  assert_equal "$output" $'1m\n2h00m'
  assert_equal "$stderr" "_: $said: running it on the whole ledger.jq"
  assert_equal "$(loads)" "cut whole"
  run -0 --separate-stderr read_with "$copy" duration -r < <(cat "$file")
  assert_equal "$output" $'1m\n2h00m'
  assert_equal "$stderr" "_: $said: running it on the whole ledger.jq"

  loads >/dev/null
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  run -3 --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; ledger_jq "\$x[] | duration" -nr --slurpfile x <(cat "$2")' _ "$copy" "$file"
  assert_equal "$output" ""
  assert_contains "$stderr" "duration/0 is not defined"
  assert_equal "${stderr##*$'\n'}" "_: $said: not run again, since an argument is a pipe the first run may have read"
  assert_equal "$(loads)" cut
}

@test "the whole library is loaded when the awk fails or prints nothing, and for a text over 100,000 bytes" {
  log_jq
  local awk text
  for awk in 'BEGIN { print "null"; exit 1 }' 'BEGIN { exit 0 }' 'BEGIN {'; do
    slice_with <<<"$awk"
    run -0 --separate-stderr read_with "$copy" '60 | duration' -nr
    assert_equal "$output" 1m
    assert_equal "$(loads)" whole
  done
  # 60,000 characters of one byte and of two, each in a program that is otherwise the same.
  printf -v text '%060000d' 0
  run -0 --separate-stderr read_with "$REPO_ROOT" "\"$text\" | length" -n
  assert_equal "$output" 60000
  assert_equal "$(loads)" cut
  LC_ALL=C.UTF-8 run -0 --separate-stderr read_with "$REPO_ROOT" "\"${text//0/é}\" | length" -n
  assert_equal "$output" 60000
  assert_equal "$stderr" ""
  assert_equal "$(loads)" whole
}
