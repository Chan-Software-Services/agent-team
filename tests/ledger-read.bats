#!/usr/bin/env bats
# bin/lib/ledger-read.sh: ledger_jq gives jq only the definitions of ledger.jq a program reaches,
# with the answers of the whole library, which the tests that compare answers take from jq run on
# the library's own files. The cases where the awk fails, prints nothing or misses a definition are
# reached by a copy of bin/ whose ledger-slice.awk is another. Which load ran is read from jq's
# argument, whose text includes the module ledger only when all of it is loaded.
# ledger_read gives a program's answer over the whole ledger from the lines a text filter keeps, so
# its oracle is the same program over the ledger itself, on lines made to break the filter.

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

# ledger_read of the checkout's team.sh with its arguments: filtered <mode> <program> [options...]
filtered() {
  bash -c 'source "$1/bin/lib/team.sh"; ledger_read "${@:2}"' _ "$REPO_ROOT" "$@"
}

# The lines ledger_read's filter keeps, as they are in the ledger: kept <mode>
kept() {
  filtered "$1" inputs -nRr
}

# The seconds of the time of each line the filter keeps of breaking_ledger's, and the line that is
# not JSON as it is: kept_seconds <mode>
kept_seconds() {
  kept "$1" | sed -E 's/.*2026-12-01T00:00:([0-9]+)Z.*/\1/' | paste -sd ' '
}

# The programs of the reads that use the filter, as <mode>|<program>, for the ledger of
# breaking_ledger: filtered_programs
filtered_programs() {
  local n
  cat <<'ROWS'
open|open_ledger_events
worded|ledger_events | default_events
worded|ledger_events | default_events | map(.scope)
open|ledger_events | [snapshot_facts([range(16) | {name: "T\(.)-builder", id: "\(.)", status: "busy", state: "working"}])]
ROWS
  for n in {1..14}; do
    echo "T$n|[inputs | fromjson? | select(type == \"object\" and .task == \"T$n\") | canonical_event | wire_upcast]"
  done
}

# Write the team home's ledger with lines a text filter may misread: T1's close is torn; T2 closed,
# with a second "task" key, a key in its text and an escaped key on later lines; T4's and T5's
# closes are escaped, one in the task and one in the kind; T6's lines have other key orders and
# spaces; T7 quotes a close; T8, a worded task that closed, has its conversation under the old name
# thread; T9 closes by a second "event" key; T11 closed and has a later event; T12 closed on a line
# that is passed on for its escape; T13, closed too, delegates; T14 is open, with an escaped default
# word.
breaking_ledger() {
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"opened","project":"p","title":"torn close"}
{"ts":"2026-12-01T00:00:01Z","task":"T1","event":"closed","reason":"to
{"ts":"2026-12-01T00:00:02Z","task":"T2","event":"opened","project":"p","title":"closed"}
{"ts":"2026-12-01T00:00:03Z","task":"T2","event":"closed"}
{"ts":"2026-12-01T00:00:04Z","task":"T2","event":"note","task":"T3"}
{"ts":"2026-12-01T00:00:05Z","task":"T4","event":"opened","project":"p","title":"escaped close"}
{"ts":"2026-12-01T00:00:06Z","task":"\u00544","event":"closed"}
{"ts":"2026-12-01T00:00:07Z","task":"T5","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:08Z","task":"T5","event":"clo\u0073ed"}
{"event":"opened","ts":"2026-12-01T00:00:09Z","task":"T6","project":"p"}
{"task": "T6", "event": "closed", "ts": "2026-12-01T00:00:10Z"}
{"ts":"2026-12-01T00:00:11Z","task":"T7","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:12Z","task":"T7","event":"note","text":"{\"task\":\"T7\",\"event\":\"closed\"}"}
{"ts":"2026-12-01T00:00:13Z","task":"T8","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:14Z","task":"T8","event":"merge-default-withdrawn","message":"1","scope":"task"}
{"ts":"2026-12-01T00:00:15Z","task":"T8","event":"thread","discord_thread":"22"}
{"ts":"2026-12-01T00:00:16Z","task":"T8","event":"merge-default-restored","message":"2"}
{"ts":"2026-12-01T00:00:17Z","task":"T8","event":"closed"}
{"ts":"2026-12-01T00:00:18Z","task":"T9","event":"note","task_x":1,"event":"closed"}
{"ts":"2026-12-01T00:00:18Z","task":"T2","event":"note","keys":["task"]}
not json
{"ts":"2026-12-01T00:00:19Z","task":"T2","event":"note","\u0074ask":"T10"}
{"ts":"2026-12-01T00:00:20Z","task":"T11","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:21Z","task":"T11","event":"closed"}
{"ts":"2026-12-01T00:00:22Z","task":"T11","event":"cleaned"}
{"ts":"2026-12-01T00:00:23Z","task":"T12","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:24Z","task":"T12","event":"note","text":"\u00e9"}
{"ts":"2026-12-01T00:00:25Z","task":"T12","event":"closed","text":"\u00e9"}
{"ts":"2026-12-01T00:00:26Z","task":"T13","event":"merge-delegated","message":"3"}
{"ts":"2026-12-01T00:00:27Z","task":"T13","event":"closed"}
{"ts":"2026-12-01T00:00:28Z","task":"T14","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:29Z","task":"T14","event":"merge-default-with\u0064rawn","message":"4","scope":"task"}
{"ts":"2026-12-01T00:00:30Z","task":"team","event":"note"}
LEDGER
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
  # With --as, jq's error names that path for the last file's.
  run -5 --separate-stderr read_with "$REPO_ROOT" --as "/a & b/ledger" '.a | duration | error' "$file"
  assert_equal "$stderr" "jq: error (at /a & b/ledger:1): 0m"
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

@test "a program gives the whole ledger's answer from the lines the filter keeps, over lines made to break it" {
  local mode program answers=0
  breaking_ledger
  while IFS='|' read -r mode program; do
    run -0 whole '' "$program" -nRc "$TEAM_HOME/ledger.jsonl"
    [[ $output == '[]' || $output == null ]] || answers=$((answers + 1))
    local answer=$output
    run -0 --separate-stderr filtered "$mode" "$program" -nRc
    assert_equal "$mode: $output" "$mode: $answer"
    assert_equal "$stderr" ""
  done < <(filtered_programs)
  # T3 and T10 are named by a second key alone, on T2's lines, and each has an answer.
  assert_equal "$answers" 18
}

@test "the filter drops the lines of closed tasks, those a retired merge word names too, and of other tasks" {
  breaking_ledger
  run -0 --separate-stderr kept_seconds open
  assert_equal "$output" "00 01 02 03 04 06 08 09 10 11 12 13 14 15 16 17 18 18 not json 19 21 24 25 27 28 29 30"
  run -0 --separate-stderr kept_seconds worded
  assert_equal "$output" "04 06 08 09 10 13 14 15 16 17 18 not json 19 24 25 28 29 30"
  run -0 --separate-stderr kept_seconds T11
  assert_equal "$output" "06 08 19 20 21 22 24 25 29"
  # The program reads the ledger itself for a name that JSON may spell in more than one way.
  run -0 --separate-stderr kept 'T1/1'
  assert_equal "$output" "$(<"$TEAM_HOME/ledger.jsonl")"
}

@test "launches keeps the lines that hold a launch, a closing or an escape alone, and gives the whole ledger's answers" {
  breaking_ledger
  # T2 closed after its launch; T14, open, is launched by an escaped kind; T6's line has spaces;
  # T7's launch is torn; T14's note has the word as a value.
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-12-01T00:00:31Z","task":"T2","event":"launch","role":"builder","session":"aaaa0001"}
{"ts":"2026-12-01T00:00:32Z","task":"T14","event":"l\u0061unch","role":"planner","session":"aaaa0002"}
{"task": "T6", "event": "launch", "role": "reviewer", "session": "aaaa0003", "ts": "2026-12-01T00:00:33Z"}
{"ts":"2026-12-01T00:00:34Z","task":"T7","event":"launch","role":"builder","session":"aaaa00
{"ts":"2026-12-01T00:00:35Z","task":"T14","event":"note","text":"launch"}
{"ts":"2026-12-01T00:00:36Z","task":"T14","event":"note","text":"a launch"}
LEDGER
  run -0 --separate-stderr kept_seconds launches
  assert_equal "$output" "01 02 03 06 08 10 17 18 19 21 24 25 27 29 31 32 33 34 35"

  # The closed tasks, and each launch with whether its task is open.
  local program
  local programs=(
    '[ledger_events | by_task | to_entries[] | select(.value | is_open | not) | .key]'
    '[ledger_events | (by_task | map_values(is_open)) as $open | .[] | select(.event == "launch") | [.session, .task, $open[.task]]]'
  )
  local answers=(
    '["T11","T12","T13","T2","T4","T5","T6","T8","T9"]'
    '[["aaaa0001","T2",false],["aaaa0002","T14",true],["aaaa0003","T6",false]]'
  )
  for program in "${!programs[@]}"; do
    run -0 whole '' "${programs[program]}" -nRc "$TEAM_HOME/ledger.jsonl"
    assert_equal "$output" "${answers[program]}"
    run -0 --separate-stderr filtered launches "${programs[program]}" -nRc
    assert_equal "$output$stderr" "${answers[program]}"
  done
}

# Each old name upcast.jq of the library <dir> gives a kind the modes sweep and ends keep that is
# not one of those kinds itself, a line each in order: kept_kinds <dir>
kept_kinds() {
  # shellcheck disable=SC2016 # Expanded by the inner shell, and jq's variables.
  jq -L "$1" -nr --rawfile upcast "$1/upcast.jq" --arg kinds "$(bash -c 'source "$1/bin/lib/team.sh"
      echo "${LEDGER_SWEEP_KINDS[*]} ${LEDGER_END_KINDS[*]}"' _ "$REPO_ROOT")" 'include "upcast";
    ($kinds | split(" ")) as $kinds | if ($kinds | length) != 7 then error("the modes keep \($kinds)") else . end
    | [$upcast | scan("\"([a-z][a-z0-9-]*)\"")[] | select(({event: .} | wire_upcast | .event) | IN($kinds[]))]
    | unique - $kinds | .[]'
}

# breaking_ledger, then T15's and T16's lines: each kind the modes sweep and ends keep of a closed
# task, and beside them kinds they drop, T15's of a closed task and T16's of an open one.
closed_kinds_ledger() {
  breaking_ledger
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-12-01T00:00:40Z","task":"T15","event":"opened","project":"p","path":"retro"}
{"ts":"2026-12-01T00:00:41Z","task":"T15","event":"launch","role":"planner","session":"aaaa0001"}
{"ts":"2026-12-01T00:00:42Z","task":"T15","event":"retro-schedule","every_hours":48}
{"ts":"2026-12-01T00:00:43Z","task":"T15","event":"architecture-schedule","every_hours":168}
{"ts":"2026-12-01T00:00:44Z","task":"T15","event":"note","text":"dropped"}
{"ts":"2026-12-01T00:00:45Z","task":"T15","event":"merged","pr":5}
{"ts":"2026-12-01T00:00:46Z","task":"T15","event":"note","text":"kept for its \u00e9"}
{"ts":"2026-12-01T00:00:47Z","task":"T15","event":"closed"}
{"ts":"2026-12-01T00:00:48Z","task":"T15","event":"cleaned"}
{"ts":"2026-12-01T00:00:50Z","task":"T16","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:51Z","task":"T16","event":"merged","pr":6}
{"ts":"2026-12-01T00:00:52Z","task":"T16","event":"note","text":"open"}
LEDGER
}

@test "sweep keeps every line of a task that is open or worded, and of a closed one those of five kinds, and ends the closings and merges" {
  closed_kinds_ledger
  # Gone are T11's and T15's cleaned, T13's retired merge word and T15's plain note and merge; T8,
  # closed, is worded, and T16 is open though it merged. T2's title is the word closed, and a word
  # of a line keeps it.
  run -0 --separate-stderr kept_seconds sweep
  assert_equal "$output$stderr" "00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 18 not json 19 20 21 23 24 25 27 28 29 30 40 41 42 43 46 47 50 51 52"
  run -0 --separate-stderr kept_seconds ends
  assert_equal "$output$stderr" "01 02 03 06 08 10 17 18 19 21 24 25 27 29 45 46 47 51"
}

@test "sweep and ends give the whole ledger's answers to what their callers ask of closed tasks" {
  local row mode program
  closed_kinds_ledger
  local rows=(
    'sweep|open_ledger_events'
    'sweep|ledger_events | default_events'
    'sweep|ledger_events | by_task | map_values(task_status)'
    'sweep|ledger_events | team_sessions(by_task; [{name: "T\(range(20))-builder", id: "aaaa0001", status: "busy"}])'
    'sweep|ledger_events | retro_status'
    'ends|ledger_events | by_task | map_values(select(is_open | not) | {at: (map(select(.event == "closed") | .ts) | last), merged: any(.[]; .event == "merged")})'
  )
  for row in "${rows[@]}"; do
    mode=${row%%|*} program=${row#*|}
    run -0 whole '' "$program" -nRc "$TEAM_HOME/ledger.jsonl"
    local answer=$output
    [[ $answer == *T15* ]] || [[ $program == *open_ledger_events* || $program == *default_events* ]]
    run -0 --separate-stderr filtered "$mode" "$program" -nRc
    assert_equal "$row: $output$stderr" "$row: $answer"
  done
}

@test "no old name of the wire is a kind the modes sweep and ends keep, so a rename of one is caught" {
  # The filter reads the ledger's words before the wire's renames, so a kind that gets an old name
  # needs that name in the modes' lists too.
  run -0 kept_kinds "$lib"
  assert_equal "$output" ""
  copy=$BATS_TEST_TMPDIR/copy
  mkdir "$copy"
  copy_bin "$copy/bin"
  rm "$copy/bin/lib/upcast.jq"
  sed 's/{"thread":"conversation"/{"retro-plan":"retro-schedule","landed":"merged","thread":"conversation"/' \
    "$lib/upcast.jq" >"$copy/bin/lib/upcast.jq"
  run -0 kept_kinds "$copy/bin/lib"
  assert_equal "$output" $'landed\nretro-plan'
}

# breaking_ledger, then the lines the mode threads hangs on, under today's names and the older ones,
# and what it must drop: T17 closed under the rule by both sets of names; T18 closed before it; T19
# is open; T20's thread and interview thread have the older names alone, its closing naming them;
# T21's conversation is an escaped kind; T22's is torn. A note whose text ends in the word
# conversation is kept, and T17's plain note, T19's launch and the lines that end in thread or
# conversations are not.
threads_ledger() {
  breaking_ledger
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-12-01T00:00:40Z","task":"T17","event":"opened","project":"p"}
{"ts":"2026-12-01T00:00:41Z","task":"T17","event":"conversation","conversation":{"door":"discord","id":"1701"}}
{"ts":"2026-12-01T00:00:42Z","task":"T17","event":"interview-conversation","conversation":"1702"}
{"ts":"2026-12-01T00:00:43Z","task":"T17","event":"note","text":"dropped"}
{"ts":"2026-12-01T00:00:44Z","task":"T17","event":"closed","conversations":["1701",{"door":"discord","id":"1702"}]}
{"ts":"2026-12-01T00:00:45Z","task":"T18","event":"conversation","conversation":"1801"}
{"ts":"2026-12-01T00:00:46Z","task":"T18","event":"closed"}
{"ts":"2026-12-01T00:00:47Z","task":"T19","event":"conversation","conversation":"1901"}
{"ts":"2026-12-01T00:00:48Z","task":"T19","event":"launch","role":"builder","session":"aaaa0001"}
{"ts":"2026-12-01T00:00:49Z","task":"T20","event":"thread","discord_thread":"2001"}
{"ts":"2026-12-01T00:00:50Z","task":"T20","event":"interview-thread","discord_thread":2002}
{"ts":"2026-12-01T00:00:51Z","task":"T20","event":"closed","threads":["2001","2002"]}
{"ts":"2026-12-01T00:00:52Z","task":"T21","event":"conversat\u0069on","conversation":"2101"}
{"ts":"2026-12-01T00:00:53Z","task":"T21","event":"closed","conversations":["2101"]}
{"ts":"2026-12-01T00:00:54Z","task":"T22","event":"conversation","conversation":"22
{"ts":"2026-12-01T00:00:55Z","task":"T19","event":"note","text":"a conversation"}
{"ts":"2026-12-01T00:00:56Z","task":"T19","event":"note","text":"a thread"}
{"ts":"2026-12-01T00:00:57Z","task":"T19","event":"cleaned","reason":"conversations"}
LEDGER
}

@test "threads keeps the lines that hold a closing, a conversation's kind by either name or an escape alone, and gives the whole ledger's answers" {
  local program answer
  threads_ledger
  run -0 --separate-stderr kept_seconds threads
  assert_equal "$output$stderr" "01 02 03 06 08 10 15 17 18 19 21 24 25 27 29 41 42 44 45 46 47 49 50 51 52 53 54 55"

  # Every event the thread archive reads, and the threads each task's closing names or leaves out.
  local programs=(
    'ledger_events | map(select(.event | IN("closed", "conversation", "interview-conversation")))'
    'ledger_events | by_task | map_values(select(any(.[]; .event == "closed"))
      | {named: [.[] | .conversations // [] | .[] | door_id], logged: [.[] | .conversation // empty | door_id]}
      | select(.logged != []))'
  )
  for program in "${programs[@]}"; do
    run -0 whole '' "$program" -nRc "$TEAM_HOME/ledger.jsonl"
    answer=$output
    run -0 --separate-stderr filtered threads "$program" -nRc
    assert_equal "$output$stderr" "$answer"
  done
  assert_equal "$answer" '{"T17":{"named":["1701","1702"],"logged":["1701","1702"]},"T18":{"named":[],"logged":["1801"]},"T20":{"named":["2001","2002"],"logged":["2001","2002"]},"T21":{"named":["2101"],"logged":["2101"]},"T8":{"named":[],"logged":["22"]}}'
}

# Each kind the thread archive asks for, and each old name upcast.jq of the library <dir> gives one,
# that holds none of the texts the mode threads looks for, a line each in order: missed_kinds <dir>
missed_kinds() {
  # shellcheck disable=SC2016 # Expanded by the inner shell, and jq's variables.
  jq -L "$1" -nr --rawfile upcast "$1/upcast.jq" 'include "upcast";
    ["closed", "conversation", "interview-conversation"] as $kinds
    | [$upcast | scan("\"([a-z][a-z0-9-]*)\"")[] | select(({event: .} | wire_upcast | .event) | IN($kinds[]))]
    | . + $kinds | unique[] | tojson' |
    grep -vF -f <(bash -c 'source "$1/bin/lib/team.sh"; printf "%s\n" "${LEDGER_THREAD_TEXTS[@]}"' _ "$REPO_ROOT")
}

@test "each name the wire has for a closing or a conversation's kind holds a text of the mode threads, so a rename of one is caught" {
  run -1 missed_kinds "$lib"
  assert_equal "$output" ""
  copy=$BATS_TEST_TMPDIR/copy
  mkdir "$copy"
  copy_bin "$copy/bin"
  rm "$copy/bin/lib/upcast.jq"
  sed 's/{"thread":"conversation"/{"ended":"closed","talk":"conversation","thread":"conversation"/' \
    "$lib/upcast.jq" >"$copy/bin/lib/upcast.jq"
  run -0 missed_kinds "$copy/bin/lib"
  assert_equal "$output" $'"ended"\n"talk"'
}

# The kinds the filter looks for, of the checkout's team.sh, a line each in order: filter_kinds
filter_kinds() {
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  bash -c 'source "$1/bin/lib/team.sh"
    printf "%s\n" "$LEDGER_CLOSE_KIND" "$LEDGER_LAUNCH_KIND" "${LEDGER_DEFAULT_KINDS[@]}"' _ "$REPO_ROOT" | LC_ALL=C sort
}

# The kinds the filter must look for by the tables of the library <dir>, a line each in order: the
# lifecycle table's closing and launching kinds, default_kinds, and each old name upcast.jq gives
# one of them.
#   table_kinds <dir>
table_kinds() {
  # An old name is a string of upcast.jq, so each of its quoted words is asked.
  jq -L "$1" -nr --rawfile upcast "$1/upcast.jq" 'include "ledger"; include "upcast";
    ([lifecycle_table.kinds | to_entries[] | select(.value.effect | IN("close", "launch")) | .key]
      + default_kinds) as $kinds
    | [$upcast | scan("\"([a-z][a-z0-9-]*)\"")[] | select(({event: .} | wire_upcast | .event) | IN($kinds[]))]
    | . + $kinds | unique[]' --slurpfile contract "$1/ledger-contract.json" --arg home "$HOME" | LC_ALL=C sort
}

@test "the filter looks for the closing and launching kinds and default_kinds, with every old name the wire gives one" {
  local kinds
  run -0 --separate-stderr filter_kinds
  kinds=$output
  assert_contains "$kinds" merge-breaker-tripped
  run -0 --separate-stderr table_kinds "$lib"
  assert_equal "$output" "$kinds"

  # A wire that renames one kind to a kind that stops merges and one to a launch gives two words the
  # filter does not look for.
  copy=$BATS_TEST_TMPDIR/copy
  mkdir "$copy"
  copy_bin "$copy/bin"
  rm "$copy/bin/lib/upcast.jq"
  sed 's/{"thread":"conversation"/{"merge-lifted":"merge-default-restored","started":"launch","thread":"conversation"/' \
    "$lib/upcast.jq" >"$copy/bin/lib/upcast.jq"
  run -0 --separate-stderr table_kinds "$copy/bin/lib"
  assert_equal "$(LC_ALL=C comm -13 <(echo "$kinds") <(echo "$output"))" $'merge-lifted\nstarted'
}

@test "a step of the filter that fails is said in one line, and the program reads the ledger itself" {
  local ledger=$TEAM_HOME/ledger.jsonl row mode program whole_ledger said step
  breaking_ledger
  whole_ledger=$(<"$ledger")
  said="_: ledger_read: the filter of the ledger's lines failed: reading all of it"

  # Each mode over the ledger: the lines are all of it, and it is there afterwards as it was.
  reads_all() {
    for mode in "$@"; do
      run -0 --separate-stderr kept "$mode"
      assert_equal "$output" "$whole_ledger"
      assert_equal "$stderr" "$said"
      # A caller without pipefail is told as well.
      # shellcheck disable=SC2016 # Expanded by the inner shell.
      run -0 --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; set +eo pipefail
        ledger_read "$2" inputs -nRr' _ "$REPO_ROOT" "$mode"
      assert_equal "$output" "$whole_ledger"
      assert_equal "$stderr" "$said"
      assert_equal "$(<"$ledger")" "$whole_ledger"
    done
    [[ -z $(find "$TMPDIR" -mindepth 1 2>/dev/null) ]]
  }

  for step in 'awk ledger-lines.awk' 'grep -aF' 'jq $marks' 'stat %s'; do
    fails_on_call "${step% *}" "${step#* }"
    if [[ $step == awk* || $step == jq* ]]; then reads_all open sweep worded; else reads_all open sweep worded launches ends threads T11; fi
    [[ -s $STUB_CALLS/${step% *}.failed ]]
    rm "$BATS_TEST_TMPDIR/stubs/${step% *}"
  done

  # A head that prints half of what it is asked for, then fails.
  command -v head >"$STUB_FIXTURES/head.real"
  stub_command head
  stub_script head <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/head.real"
"$real" -c $(($2 / 2)) "$3"
exit 1
STUB
  reads_all open sweep worded launches ends threads T11
  rm "$BATS_TEST_TMPDIR/stubs/head"

  TMPDIR=$BATS_TEST_TMPDIR/none reads_all open sweep worded launches ends threads T11
}

@test "a filter that finds no line gives the program none, and says nothing" {
  # Neither a close, nor a default word, nor an escape, nor T9 is in it.
  echo '{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"opened","project":"p"}' >"$TEAM_HOME/ledger.jsonl"
  run -0 --separate-stderr filtered T9 '[inputs]' -nRc
  assert_equal "$output$stderr" "[]"
  run -0 --separate-stderr filtered worded '[inputs]' -nRc
  assert_equal "$output$stderr" "[]"
  run -0 --separate-stderr filtered launches '[inputs]' -nRc
  assert_equal "$output$stderr" "[]"
  run -0 --separate-stderr filtered threads '[inputs]' -nRc
  assert_equal "$output$stderr" "[]"
  run -0 --separate-stderr kept open
  assert_equal "$output$stderr" "$(<"$TEAM_HOME/ledger.jsonl")"
  : >"$TEAM_HOME/ledger.jsonl"
  run -0 --separate-stderr filtered open '[inputs]' -nRc
  assert_equal "$output$stderr" "[]"
}

@test "with no ledger the program reads /dev/null, and its exit status is the caller's" {
  local mode
  for mode in open worded launches threads T1; do
    run -0 --separate-stderr filtered "$mode" '[inputs], input_filename' -nRc
    assert_equal "$output$stderr" $'[]\n"/dev/null"'
  done
  breaking_ledger
  run -1 --separate-stderr filtered T1 'null' -ne
  assert_equal "$output$stderr" null
  [[ -z $(find "$TMPDIR" -mindepth 1) ]]
}

@test "a line appended between the filter's two passes leaves the answer as it was when the read began" {
  local ledger=$TEAM_HOME/ledger.jsonl line row mode program answer
  printf '%s\n' '{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"opened","project":"p"}' \
    '{"ts":"2026-12-01T00:00:01Z","task":"T1","event":"note"}' \
    '{"ts":"2026-12-01T00:00:02Z","task":"T1","event":"closed"}' \
    '{"ts":"2026-12-01T00:00:03Z","task":"T2","event":"opened","project":"p"}' >"$BATS_TEST_TMPDIR/before"
  # jq tells of the first pass, then the line is appended, before the second.
  log_jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
[[ "$*" == *'$marks'* ]] || exec "$real" "$@"
"$real" "$@"
cat "$STUB_FIXTURES/appended" >>"$TEAM_HOME/ledger.jsonl"
STUB
  for line in '{"ts":"2026-12-01T00:00:04Z","task":"T2","event":"closed"}' \
    '{"ts":"2026-12-01T00:00:04Z","task":"T1","event":"merge-default-withdrawn","message":"1"}' \
    '{"ts":"2026-12-01T00:00:04Z","task":"T1","event":"merge-default-withdrawn","text":"\u00e9"}'; do
    echo "$line" >"$STUB_FIXTURES/appended"
    for row in 'open|open_ledger_events' 'worded|ledger_events | default_events'; do
      mode=${row%%|*} program=${row#*|}
      cp "$BATS_TEST_TMPDIR/before" "$ledger"
      run -0 whole '' "$program" -nRc "$ledger"
      answer=$output
      run -0 --separate-stderr filtered "$mode" "$program" -nRc
      assert_equal "$output$stderr" "$answer"
      assert_equal "$(tail -n 1 "$ledger")" "$line"
    done
  done
}

@test "count_ledger_reads counts a read through the filter once, as it does one of the whole ledger" {
  local reader=$BATS_TEST_TMPDIR/reader read
  breaking_ledger
  count_ledger_reads
  for read in 'ledger_read open open_ledger_events -nRc' 'default_events_json' 'task_events T1' \
    'task_event_array T1' 'ledger_jq open_ledger_events -nRc "$TEAM_HOME/ledger.jsonl"'; do
    : >"$STUB_CALLS/ledger-reads"
    printf '%s\n' "source '$REPO_ROOT/bin/lib/team.sh'" "$read" >"$reader"
    run -0 --separate-stderr bash "$reader"
    assert_equal "$stderr" ""
    assert_equal "$read: $(ledger_reads reader)" "$read: 1"
  done
}

@test "each line docs/proofs/ledger-reads.md takes as its example changes the answer it is given for, against a blank line" {
  local note word line read ledger=$TEAM_HOME/ledger.jsonl
  local -a lines answers
  mapfile -t lines < <(sed -nE '/^In the second it is an event padded/{s/`/\n/g;p}' \
    "$REPO_ROOT/docs/proofs/ledger-reads.md" | grep '^{')
  assert_equal "${#lines[@]}" 2
  note=${lines[0]} word=${lines[1]}
  for read in "$note|task_events T995" "$note|ledger_read open open_ledger_events -nRc" \
    "$note|ledger_jq ledger_events -nRc \"\$TEAM_HOME/ledger.jsonl\"" "$word|default_events_json"; do
    answers=()
    # The shortest line of the ledger the proof measures is 58 bytes, so its example is that long.
    for line in '' "${read%%|*}"; do
      printf '%s\n%-58s\n' '{"ts":"2026-12-01T00:00:00Z","task":"T995","event":"opened","project":"p"}' "$line" >"$ledger"
      assert_equal "$(tail -n 1 "$ledger" | wc -c)" 59
      run -0 --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; eval "$2"' _ "$REPO_ROOT" "${read#*|}"
      assert_equal "$stderr" ""
      answers+=("$output")
    done
    if [[ ${answers[0]} == "${answers[1]}" ]]; then
      echo "one answer for both ledgers, ${read#*|}: ${answers[0]}"
      return 1
    fi
  done
}
