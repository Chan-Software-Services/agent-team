# A warm Python for the tests that judge many inputs with command-guard, which starts python3 on
# its rule table (bin/lib/command_rules.py) for each: on Linux a test's inputs are judged in forks
# of one Python that has the table loaded, through a stand-in python3 on PATH, with the guard
# unchanged.
# A test file calls warm_rules in its setup, after sandbox, and warm_rules_end last in its teardown.
#
# WARM_RULES, which whoever runs the tests may set, says how each input is judged:
#   warm  a test's first input by a fresh python3, its second both ways, the rest by the judge (the
#         default)
#   both  by a fresh python3 and by the warm judge, the fresh answer used (the default in CI for a
#         change of what the answers rest on or of the corpus judged, warm_rules_watched, against
#         HEAD's first parent)
#   real  by a fresh python3
# An input judged both ways with two answers (output, error text or status) fails its test in the
# teardown, whatever the test asserted. A test that judges the literal PID of a live process of the
# user's calls real_rules, since the rules walk the guard's own ancestors there, and the judge's are
# others: judged warm, such an input fails its test too.
#
# The judge (warm-rules/judge.py) is the test's own: its second input starts it (its first, with
# both), and the teardown ends it. It reads its callers from /proc, so on macOS nothing here does
# anything, and each input starts a python3 as the guard does.
#
# The teardown of a file's last test writes one timing: line of how the file's inputs were judged
# and the CPU the judges took, which is in no child's time of the run, a judge being no test's child
# by then. A run of some of a file's tests may write none.
# shellcheck shell=bash

# warm_rules [<lib>]: judge the inputs of the guard whose rule table is <lib>/command_rules.py (this
# checkout's bin/lib) as WARM_RULES says, for the rest of the test. The stand-in goes on PATH after
# the test's stubs, so a test's own python3 comes first.
warm_rules() {
  # WARM_RULES_PROC is a test's: another directory than /proc, for a machine with none.
  [[ -d ${WARM_RULES_PROC:-/proc}/self ]] || return 0
  local stubs=$BATS_TEST_TMPDIR/stubs own=$REPO_ROOT/tests/helpers/warm-rules/python3
  own=${own%/*}
  export WARM_RULES=${WARM_RULES:-$(warm_rules_default)}
  [[ $WARM_RULES == @(both|warm|real) ]] || { echo "warm_rules: WARM_RULES is both, warm or real, not $WARM_RULES" >&2; return 1; }
  [[ $PATH == "$stubs:"* ]] || { echo "warm_rules: call it after sandbox, whose stubs come first on PATH" >&2; return 1; }
  # The stand-in of an earlier call, or of a test this one runs in, is not the real Python.
  PATH=${PATH//"$own:"/}
  WARM_RULES_PYTHON=$(type -P python3) || { echo "warm_rules: no python3 on PATH" >&2; return 1; }
  export WARM_RULES_PYTHON WARM_RULES_LIB=${1:-$REPO_ROOT/bin/lib} WARM_RULES_DIR=$BATS_TEST_TMPDIR/warm-rules
  export WARM_RULES_JUDGE=$REPO_ROOT/tests/helpers/warm-rules/judge.py
  mkdir "$WARM_RULES_DIR"
  PATH=$stubs:$own:${PATH#"$stubs:"}
}

# warm_rules_default: the mode when WARM_RULES names none: warm, but in CI both when HEAD differs
# from its first parent, a pull request's base, in a watched file, or when git cannot tell.
warm_rules_default() {
  local watched
  if [[ ${CI:-} == true ]]; then
    mapfile -t watched < <(warm_rules_watched)
    git -C "${REPO_ROOT:?}" diff --quiet 'HEAD^1' HEAD -- "${watched[@]}" 2>/dev/null || { echo both; return 0; }
  fi
  echo warm
}

# warm_rules_watched: the files whose change CI judges both ways, a line each, a directory for all
# under it: the guard's own script, each module of its rule table, this helper, the test files that
# call warm_rules, but for the helper's own, tests/warm-rules.bats, and the guard corpus and its
# runner, which hold inputs of tests/guard-corpus.bats and tests/guard-injection.bats.
warm_rules_watched() {
  printf '%s\n' bin/hooks/command-guard \
    bin/lib/{command_rules,command_text,broker_rules,delete_rules,fence_rules,kill_rules,outbound}.py \
    tests/helpers/warm-rules.bash tests/helpers/warm-rules/{judge.py,python3} \
    tests/command-guard{,-broker,-delete,-kill}.bats tests/guard-{corpus,injection}.bats \
    tests/fixtures/guard-corpus tests/helpers/guard-corpus.bash
}

# real_rules <reason>: judge the rest of the test's inputs by a fresh python3 alone, whatever
# WARM_RULES says.
real_rules() {
  [[ -n ${1:-} ]] || { echo "real_rules: say why this test needs a real start" >&2; return 1; }
  [[ -z ${WARM_RULES_DIR:-} ]] || WARM_RULES=kept
}

# warm_rules_end: end the test's judge, if it has one, and fail when an input's answers differed or
# judging it warm needed the guard's own ancestors, naming each such input.
warm_rules_end() {
  [[ -d ${WARM_RULES_DIR:-} ]] || return 0
  local dir=$WARM_RULES_DIR failed=0 judge
  if [[ -s $dir/pid ]]; then
    judge=$(<"$dir/pid")
    # Opened for both, so a judge that died leaves no write waiting for a reader.
    echo end 1<>"$dir/ask"
    wait_for_condition 10 "the warm judge, process $judge, to end" warm_judge_ended "$judge" "$dir" || failed=1
  fi
  if [[ -s $dir/faults ]]; then
    cat "$dir/faults" >&2
    failed=1
  fi
  warm_rules_told "$dir"
  return "$failed"
}

# warm_judge_ended <pid> <dir>: the judge is gone, asked of ps only once it has said it ends.
warm_judge_ended() {
  [[ ! -e /proc/$1 ]] || { [[ -e $2/spent ]] && process_ended "$1"; }
}

# warm_rules_told <dir>: add the test's inputs to its file's, and with its last test say them.
warm_rules_told() {
  local dir=$1 told=$BATS_FILE_TMPDIR/warm-rules way n
  local -A ways=()
  mkdir -p "$told"
  [[ ! -e $dir/log ]] || cat "$dir/log" >>"$told/log"
  [[ ! -e $dir/spent ]] || cat "$dir/spent" >>"$told/spent"
  # An input a line, the test's own directory named alike, so one two tests share counts once.
  [[ -z $(compgen -G "$dir/*.in") ]] ||
    { sed -sz "s|$BATS_TEST_TMPDIR|TEST|g" "$dir"/*.in | tr -d '\n' | tr '\0' '\n' && echo; } >>"$told/inputs"
  [[ $BATS_TEST_NUMBER == "${#BATS_TEST_NAMES[@]}" && -e $told/log ]] || return 0
  while read -r n way; do ways[$way]=$n; done < <(sort "$told/log" | uniq -c)
  touch "$told/spent" "$told/inputs"
  echo "timing: warm-rules: ${ways[both]:-0} inputs judged both ways, $(sort -u "$told/inputs" | grep -c .) of them distinct," \
    "${ways[differs]:-0} answered differently; ${ways[warm]:-0} warm alone, ${ways[real]:-0} fresh alone," \
    "${ways[kept]:-0} in tests that keep the real start; the judges took $(awk '{ s += $1 } END { printf "%.2f", s }' "$told/spent") CPU s" >&3
}
