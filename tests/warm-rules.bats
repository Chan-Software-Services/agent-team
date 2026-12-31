#!/usr/bin/env bats
# tests/helpers/warm-rules.bash: command-guard's inputs judged in forks of one warm Python answer as
# a fresh python3 does, through the unchanged guard: nothing carries from one input to the next, a
# different answer, or the literal PID of a live process of the user's own judged warm, fails its
# test, what is not the guard's own call reaches the real Python, each WARM_RULES judges as it says,
# warm by default and, in CI, both ways for a change of what the answers rest on or of the corpus
# judged, and no judge outlives its test.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common
load helpers/warm-rules

# The default mode is a machine's own in each test, whatever commit CI runs them on: a test of CI's
# choice sets CI.
setup() {
  sandbox
  unset CI
  WT=$BATS_TEST_TMPDIR/worktree OUT=$BATS_TEST_TMPDIR/outside
  mkdir -p "$WT/in" "$OUT"
  export CLAUDE_PROJECT_DIR=$WT
}

teardown() {
  warm_rules_end
}

# For a test of the judge, which reads /proc.
needs_proc() {
  [[ -d /proc/self ]] || skip "with no /proc nothing is judged warm"
}

# The hook on a Bash call of <command> run in <dir> (the worktree), as Claude Code sends it:
# guard <status> <command> [<dir>]
guard() {
  run_bin "$1" --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$2" --arg d "${3:-$WT}" \
    '{hook_event_name: "PreToolUse", cwd: $d, tool_name: "Bash", tool_input: {command: $c}}')"
}

# How the test's inputs were judged so far, in order: judged <way>...
judged() {
  assert_equal "$(tr '\n' ' ' <"$WARM_RULES_DIR/log")" "$* "
}

# CODE_CHECKOUT, a code checkout of the test's own whose <file> of bin/lib ends in stdin's lines: a
# rule table's go before its call of main(), and hold in a fork alone under a test of __name__.
# planted <file>
planted() {
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  # The shared hard link is replaced, never written through.
  local file=$CODE_CHECKOUT/bin/lib/$1
  awk -v lines="$(cat)" '/^if __name__ == "__main__"/ { print lines; print ""; done = 1 } { print } END { if (!done) print lines }' \
    "$file" >"$file.new"
  mv -f "$file.new" "$file"
}

# inner_bats <line>...: bats run on a file of those lines, whose tests judge the inputs of
# CODE_CHECKOUT's guard (this checkout's), its run directory made in $BATS_TEST_TMPDIR/inner-tmp.
# The lines are arguments, since bats rewrites a line of this file that begins with @test.
inner_bats() {
  local file=$BATS_TEST_TMPDIR/inner.bats
  {
    printf '%s\n' "load '$TESTS_DIR/helpers/common'" "load '$TESTS_DIR/helpers/warm-rules'" \
      'setup() { sandbox; export CLAUDE_PROJECT_DIR=$BATS_TEST_TMPDIR; WT=$CLAUDE_PROJECT_DIR; warm_rules "${CODE_CHECKOUT:-$REPO_ROOT}/bin/lib"; }' 'teardown() { warm_rules_end; }'
    declare -f guard
    printf '%s\n' "$@"
  } >"$file"
  mkdir "$BATS_TEST_TMPDIR/inner-tmp"
  TMPDIR=$BATS_TEST_TMPDIR/inner-tmp TESTS_LEFTOVER_SECONDS=1 run "$TESTS_DIR/vendor/bats-core/bin/bats" "$file"
}

@test "an input judged again after a link's target moved, from another directory or under another role is answered as a fresh start answers it" {
  needs_proc
  # A table that keeps each path it resolved for as long as its process runs, as a later one may: a
  # judge that judged two inputs in one process would answer the second by the first one's links.
  planted command_rules.py <<<'os.path.realpath = functools.lru_cache(maxsize=None)(os.path.realpath)'
  local mode
  for mode in warm both; do
    export WARM_RULES=$mode
    warm_rules "$CODE_CHECKOUT/bin/lib"
    guard -0 "rm -rf in/x"
    guard -0 "rm -rf in/x"
    ln -sfn "$WT/in" "$WT/link"
    guard -0 "rm -rf link/x"
    ln -sfn "$OUT" "$WT/link"
    guard -2 "rm -rf link/x"
    assert_contains "$stderr" "$OUT/x"
    ln -sfn "$WT/in" "$WT/link"
    guard -0 "rm -rf link/x"
    # The input's directory, then the hook's own, which a worktree given as . is.
    guard -2 "rm -rf in/x" "$OUT"
    cd -- "$OUT"
    CLAUDE_PROJECT_DIR=. guard -0 "rm -rf $OUT/x"
    cd -- "$WT"
    CLAUDE_PROJECT_DIR=. guard -2 "rm -rf $OUT/x"
    AGENT_TEAM_ROLE=planner guard -2 "docker run -v /:/host alpine"
    guard -0 "docker run -v /:/host alpine"
    AGENT_TEAM_ROLE=planner guard -2 "docker run -v /:/host alpine"
    # Another worktree, by the environment alone.
    CLAUDE_PROJECT_DIR=$OUT guard -2 "rm -rf $WT/in/x"
    guard -0 "rm -rf $WT/in/x"
    if [[ $mode == warm ]]; then
      judged real both warm warm warm warm warm warm warm warm warm warm warm
    else
      judged both both both both both both both both both both both both both
    fi
    warm_rules_end
    rm -r "${WARM_RULES_DIR:?}"
    unset WARM_RULES
  done
}

@test "each WARM_RULES judges a test's inputs as it says, warm by default, and any other is refused" {
  needs_proc
  local mode
  for mode in real warm both ''; do
    export WARM_RULES=$mode
    warm_rules
    guard -0 "rm -rf in/x"
    guard -2 "rm -rf $OUT/x"
    guard -0 "rm -rf in/y"
    case $mode in
      real)
        judged real real real
        [[ ! -e $WARM_RULES_DIR/pid ]]
        ;;
      both) judged both both both ;;
      *) judged real both warm ;;
    esac
    warm_rules_end
    rm -r "${WARM_RULES_DIR:?}"
    unset WARM_RULES
  done
  WARM_RULES=ask run -1 warm_rules
  assert_equal "$output" "warm_rules: WARM_RULES is both, warm or real, not ask"
}

# The mode warm_rules chooses with WARM_RULES unset in the checkout <repo>: mode_in <repo>
mode_in() {
  (
    unset WARM_RULES
    REPO_ROOT=$1
    warm_rules
    rm -r "${WARM_RULES_DIR:?}"
    echo "$WARM_RULES"
  )
}

# Commit one more line of each <path> in <repo>: touched <repo> <path>...
touched() {
  local repo=$1 path
  shift
  for path in "$@"; do
    mkdir -p "$repo/$(dirname "$path")"
    echo more >>"$repo/$path"
  done
  git -C "${repo:?}" add -A
  git -C "${repo:?}" commit -q -m "chore: more"
}

@test "CI judges every input both ways when the commit changes a watched file from its first parent, or that cannot be told, and a machine never by itself" {
  needs_proc
  local repo=$BATS_TEST_TMPDIR/repo path watched
  watched=$(warm_rules_watched)
  mapfile -t watched <<<"$watched"
  git init -q -b dev "$repo"
  export CI=true
  # A first commit, and no commit or repository at all, have no first parent.
  assert_equal "$(mode_in "$repo")" both
  touched "$repo" "${watched[@]}" bin/team-x
  assert_equal "$(mode_in "$repo")" both
  assert_equal "$(mode_in "$BATS_TEST_TMPDIR/outside")" both
  touched "$repo" bin/team-x tests/README.md bin/lib/guard.sh
  assert_equal "$(mode_in "$repo")" warm
  for path in bin/hooks/command-guard bin/lib/command_rules.py bin/lib/kill_rules.py \
    tests/helpers/warm-rules.bash tests/helpers/warm-rules/judge.py tests/helpers/warm-rules/python3 \
    tests/command-guard.bats tests/command-guard-broker.bats tests/command-guard-delete.bats tests/command-guard-kill.bats \
    tests/fixtures/guard-corpus tests/helpers/guard-corpus.bash; do
    touched "$repo" "$path"
    assert_equal "$path: $(mode_in "$repo")" "$path: both"
    assert_equal "$(CI='' mode_in "$repo")" warm
  done
  # A pull request's merge commit is judged from its base: by the request's whole change, whatever
  # its last commit holds, and not by what the base changed meanwhile.
  git -C "${repo:?}" checkout -q -b feat
  touched "$repo" bin/lib/delete_rules.py
  touched "$repo" bin/team-x
  git -C "${repo:?}" checkout -q dev
  git -C "${repo:?}" merge -q --no-ff -m "Merge pull request #1" feat
  assert_equal "$(mode_in "$repo")" both
  git -C "${repo:?}" checkout -q -b docs
  touched "$repo" tests/README.md
  git -C "${repo:?}" checkout -q dev
  touched "$repo" bin/lib/delete_rules.py
  git -C "${repo:?}" merge -q --no-ff -m "Merge pull request #2" docs
  assert_equal "$(mode_in "$repo")" warm
  # What whoever runs the tests says comes first.
  export WARM_RULES=real
  warm_rules
  assert_equal "$WARM_RULES" real
}

@test "each module the judge loads, and each test file it judges for, is a file CI watches" {
  needs_proc
  # The judge's own main() notes what is loaded once it has judged, one more module with LATER set.
  planted command_rules.py <<'PLANTED'
if __name__ != "__main__":
    judge_input = main

    def main():
        if "LATER" in os.environ:
            import later_rules
        status = judge_input()
        own = os.path.dirname(os.path.abspath(__file__))
        files = [os.path.abspath(m.__file__) for m in list(sys.modules.values()) if getattr(m, "__file__", None)]
        with open(os.environ["LOADED"], "w") as loaded:
            for name in (os.path.basename(f) for f in files if os.path.dirname(f) == own):
                print(f"bin/lib/{name}", file=loaded)
        return status
PLANTED
  echo 'LATER = 1' >"$CODE_CHECKOUT/bin/lib/later_rules.py"
  export LOADED=$BATS_TEST_TMPDIR/loaded WARM_RULES=both
  warm_rules "$CODE_CHECKOUT/bin/lib"
  local watched path
  watched=$(warm_rules_watched | sort)
  guard -0 "rm -rf in/x"
  assert_contains "$(<"$LOADED")" "bin/lib/command_rules.py"
  assert_contains "$(<"$LOADED")" "bin/lib/command_text.py"
  assert_equal "$(sort "$LOADED" | comm -23 - <(echo "$watched"))" ""
  LATER=1 guard -0 "rm -rf in/x"
  assert_equal "$(sort "$LOADED" | comm -23 - <(echo "$watched"))" "bin/lib/later_rules.py"
  cd "$REPO_ROOT"
  # This file's own tests set each mode themselves.
  assert_equal "$(grep -lE '^ *warm_rules( |$)' tests/*.bats | grep -vxF tests/warm-rules.bats | comm -23 - <(echo "$watched"))" ""
  while read -r path; do [[ -e $path ]] || { echo "watched, and not there: $path" >&2; return 1; }; done <<<"$watched"
}

@test "an input the judge answers otherwise fails its test, naming the input and both answers, though the test's own assertion passes" {
  needs_proc
  planted command_rules.py <<'PLANTED'
if __name__ != "__main__":
    def main():
        print('{"rule": "planted", "reason": "planted"}')
        return 0
PLANTED
  export WARM_RULES
  for WARM_RULES in both ''; do
    # By default, the second input is the one judged both ways.
    inner_bats '@test "passes by its own assertion" {' '  guard -0 "rm -rf first"' '  guard -0 "rm -rf second"' '}'
    assert_equal "$status" 1
    assert_contains "$output" "not ok 1 passes by its own assertion"
    assert_contains "$output" "the warm judge and a fresh python3 answer this input differently:"
    assert_contains "$output" '"tool_input":{"command":"rm -rf second"}}'
    assert_contains "$output" 'fresh, status 0:'
    assert_contains "$output" 'warm, status 0:'
    assert_contains "$output" '{"rule": "planted", "reason": "planted"}'
    [[ $WARM_RULES == both ]] || [[ $output != *'"command":"rm -rf first"'* ]]
    rm -r "${BATS_TEST_TMPDIR:?}/inner-tmp"
  done
}

@test "a literal PID of a live process judged warm fails its test and names real_rules, though the test asserts only a refusal" {
  needs_proc
  local warm='  WARM_RULES=warm; guard -0 "rm -rf in"; guard -0 "rm -rf in"'
  # Each inner test's process works outside its worktree, so the kill is refused either way.
  inner_bats '@test "warm alone" {' "$warm" '  guard -2 "kill $$"' '}' \
    '@test "both ways" {' '  WARM_RULES=both; guard -2 "kill $$"' '}' \
    '@test "the real start" {' "$warm" '  real_rules "the ancestors are the guard'"'"'s"' '  guard -2 "kill $$"' '}' \
    '@test "no reason" {' '  real_rules' '}'
  assert_equal "$status" 1
  assert_contains "$output" "not ok 1 warm alone"
  assert_contains "$output" "not ok 2 both ways"
  assert_contains "$output" "ok 3 the real start"
  assert_contains "$output" "not ok 4 no reason"
  assert_contains "$output" "real_rules: say why this test needs a real start"
  assert_equal "$(grep -cF "so its test calls real_rules <reason> (tests/helpers/warm-rules.bash):" <<<"$output")" 2
  assert_equal "$(grep -c '^# .*"tool_input":{"command":"kill [0-9]*"}}$' <<<"$output")" 3
}

@test "a rule table that cannot be loaded gives the real Python's own error, warm or fresh" {
  needs_proc
  planted broker_rules.py <<<'raise ImportError("planted")'
  export WARM_RULES=warm
  warm_rules "$CODE_CHECKOUT/bin/lib"
  local n
  for n in 1 2 3; do
    guard -2 "rm -rf in/x"
    assert_contains "$stderr" "it could not read the command (bin/lib/command_rules.py: ImportError: planted)"
  done
  judged real both warm
}

@test "an input whose judge's fork is killed ends as one whose python3 is killed" {
  needs_proc
  planted command_rules.py <<'PLANTED'
def main():
    os.kill(os.getpid(), 9)
PLANTED
  export WARM_RULES=warm
  warm_rules "$CODE_CHECKOUT/bin/lib"
  local n
  for n in 1 2 3; do guard -2 "rm -rf in/x"; done
  judged real both warm
  run python3 -I "$CODE_CHECKOUT/bin/lib/command_rules.py" <<<'{}'
  assert_equal "$status" 137
}

@test "two inputs at once each get their own answer" {
  needs_proc
  export WARM_RULES=warm
  warm_rules
  guard -0 "rm -rf in/x"
  guard -0 "rm -rf in/x"
  local n pid pids=()
  for n in 1 2 3 4; do
    # Each refusal names its own path.
    jq -cn --arg c "rm -rf $OUT/$n" --arg d "$WT" '{cwd: $d, tool_name: "Bash", tool_input: {command: $c}}' |
      python3 -I "$REPO_ROOT/bin/lib/command_rules.py" >"$BATS_TEST_TMPDIR/$n.answer" 3>&- &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "$pid"; done
  for n in 1 2 3 4; do assert_contains "$(<"$BATS_TEST_TMPDIR/$n.answer")" "$OUT/$n, "; done
  judged real both warm warm warm warm
}

@test "a test's own python3 comes before the stand-in" {
  needs_proc
  warm_rules
  stub_script python3 <<<'echo "command_rules.py: OSError: no table" >&2; exit 1'
  stub_command python3
  guard -2 "rm -rf in/x"
  assert_contains "$stderr" "(bin/lib/command_rules.py: command_rules.py: OSError: no table)"
  [[ ! -e $WARM_RULES_DIR/log ]]
}

@test "a copied checkout's rule table and every other call of python3 reach the real Python" {
  needs_proc
  warm_rules
  local table=$REPO_ROOT/bin/lib/command_rules.py
  assert_equal "$(command -v python3)" "$REPO_ROOT/tests/helpers/warm-rules/python3"
  planted command_rules.py <<<'print("the copy")'
  run -0 python3 -I "$CODE_CHECKOUT/bin/lib/command_rules.py" <<<'{"tool_input": {"command": "ls"}}'
  assert_equal "$output" "the copy"
  guard -2 "rm -rf in/x"
  assert_contains "$stderr" "the copy"
  run -0 python3 -I -c 'import sys; print(sys.argv[1:], sys.stdin.read())' "$table" <<<'its input'
  assert_equal "$output" "['$table'] its input"
  run -2 python3 -I "$table" more
  run -0 python3 -B "$table" <<<'{"tool_input": {"command": "ls"}}'
  [[ ! -e $WARM_RULES_DIR/log ]]
}

@test "no judge is left after a test that passed or failed, and the file's last test says how its inputs were judged" {
  needs_proc
  export PIDS=$BATS_TEST_TMPDIR/pids WARM_RULES=both
  mkdir "$PIDS"
  inner_bats '@test "passes" {' '  guard -0 "rm -rf in"' '  cp "$WARM_RULES_DIR/pid" "$PIDS/passed"' '}' \
    '@test "fails" {' '  guard -0 "rm -rf in"' '  cp "$WARM_RULES_DIR/pid" "$PIDS/failed"' '  false' '}' \
    '@test "starts none" {' '  real_rules "a reason"' '  guard -0 "rm -rf in"' '}'
  assert_equal "$status" 1
  assert_contains "$output" $'\nok 1 passes'
  assert_contains "$output" "not ok 2 fails"
  assert_contains "$output" "ok 3 starts none"
  assert_regex "$output" 'timing: warm-rules: 2 inputs judged both ways, 1 of them distinct, 0 answered differently; 0 warm alone, 0 fresh alone, 1 in tests that keep the real start; the judges took 0\.[0-9]+ CPU s'
  # The file's own end would name a judge it had to end.
  [[ $output != *"left a process running"* ]]
  local which
  for which in passed failed; do process_ended "$(<"$PIDS/$which")"; done
}

@test "a judge whose test's directory is gone ends by itself" {
  needs_proc
  export WARM_RULES=both
  warm_rules
  guard -0 "rm -rf in/x"
  local judge
  judge=$(<"$WARM_RULES_DIR/pid")
  kill -0 "$judge"
  mv "$WARM_RULES_DIR" "$BATS_TEST_TMPDIR/gone"
  wait_for_condition 20 "the judge to end" process_ended "$judge"
}

@test "with no /proc, as on macOS, the helper changes nothing and the guard starts the python3 it finds" {
  local before=$PATH
  WARM_RULES_PROC=$BATS_TEST_TMPDIR/no-proc warm_rules
  assert_equal "$PATH" "$before"
  assert_equal "$(compgen -v WARM_RULES_ || true)" ""
  real_rules "a reason"
  guard -0 "rm -rf in/x"
  guard -2 "rm -rf $OUT/x"
  assert_contains "$stderr" "$OUT/x"
  warm_rules_end
  [[ ! -e $BATS_TEST_TMPDIR/warm-rules ]]
}
