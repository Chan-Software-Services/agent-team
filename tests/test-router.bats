#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
# bin/lib/test-router (its header says what it routes), run as a session's shell prefix runs it: a
# copy of it beside a stub team-heavy and a stub shell that record what they are given, and some
# cases with the checkout's own router and the real team-heavy test. The composed lines are Claude
# Code's Bash calls, as seen on 2.1.354.

load helpers/common

setup() {
  sandbox
  # The router and the team-heavy it looks for beside it.
  mkdir -p "$BATS_TEST_TMPDIR/code/bin/lib"
  ROUTER=$BATS_TEST_TMPDIR/code/bin/lib/test-router
  link_shared test-router "$REPO_ROOT/bin/lib/test-router" "$ROUTER"
  stub_command team-heavy test-shell
  stub_reply team-heavy ''
  stub_reply test-shell ''
  ln "$BATS_TEST_TMPDIR/stubs/team-heavy" "$BATS_TEST_TMPDIR/code/bin/team-heavy"
  export TEAM_TEST_SHELL=$BATS_TEST_TMPDIR/stubs/test-shell
  # The session running the suite may name its own.
  unset CLAUDE_CODE_SHELL
  export TEAM_TEST_PROJECT=agent-team
  export TEAM_TEST_COMMANDS=$'cargo nextest\ncargo test\nbats\npytest'
  cd "$HOME" || return
}

# composed <command> [<step>]: the line Claude Code composes for a Bash call of <command>, with a
# stand-in for its first steps and <step> before the command's own eval. QUOTE, when set, is how a
# quote in <command> is written.
composed() {
  local quoted=${QUOTE:-"'\"'\"'"}
  printf "source /tmp/snapshot.sh 2>/dev/null || true && %seval '%s' < /dev/null && pwd -P >| %s" \
    "${2-}" "${1//\'/$quoted}" "$BATS_TEST_TMPDIR/cwd"
}

# composed_backslash <command>: the same, with each quote of <command> written '\''.
composed_backslash() {
  local QUOTE="'\\''"
  composed "$1"
}

# composed_with_eval_step <command>: the same, with a step 2.1.354 puts before the command's eval,
# an eval of its own with its words quoted.
composed_with_eval_step() {
  composed "$1" "{ 'eval' 'case \":\${LD_LIBRARY_PATH:-/}:\" in *) ;; esac' 2>/dev/null || :; } && "
}

# real_team_heavy: the checkout's own router, team-heavy behind it and a real shell, with room for
# the run and a stub cargo, whose answer the test sets.
real_team_heavy() {
  fake_scopes 3221225472 12500000000
  capacity_room $((16 * 1073741824))
  ROUTER=$REPO_ROOT/bin/lib/test-router
  export TEAM_TEST_SHELL=bash
  stub_command cargo
}

# handed_over: team-heavy's arguments as recorded, without --call-words and its value.
handed_over() {
  stub_calls team-heavy | jq -c 'index("--call-words") as $at | del(.[$at, $at + 1])'
}

# routed <kind> <pattern> <line>: the router runs <line> under team-heavy test, as that kind, and
# the command reaches the shell through it alone.
routed() {
  rm -f "$STUB_CALLS"/*.log
  run "$ROUTER" "$3"
  [ "$status" -eq 0 ]
  [ "$(handed_over)" = "$(jq -cn --arg kind "$1" --arg label "$2 in ~" --arg shell "$TEAM_TEST_SHELL" --arg line "$3" \
    '["test", "--kind", $kind, "--label", $label, "--", $shell, "-c", $line]')" ]
  [ -z "$(stub_calls test-shell)" ]
}

@test "a composed Bash call that starts with a test command runs under team-heavy test" {
  routed agent-team:cargo-nextest 'cargo nextest' "$(composed 'cargo nextest run -p team-model')"
}

@test "a line that is the command itself routes as the composed call does" {
  routed agent-team:cargo-nextest 'cargo nextest' 'cargo nextest run -p team-model'
}

@test "the command is found after the call's own eval, not after a quoted eval before it" {
  line=$(composed_with_eval_step 'cargo nextest run')
  [[ $line == *"'eval' 'case"*" && eval 'cargo nextest run' < /dev/null"* ]]
  routed agent-team:cargo-nextest 'cargo nextest' "$line"
}

@test "an eval that starts the line starts the command, and a quoted && eval does not" {
  routed agent-team:cargo-nextest 'cargo nextest' "eval 'cargo nextest run'"
  routed agent-team:bats bats "bats tests/x.bats \"a && eval b\" 'c && eval d' e\\ \\&& eval f"
}

@test "settings and one cd <dir> before the command are passed over" {
  routed agent-team:cargo-nextest 'cargo nextest' "$(composed 'cd crates && cargo nextest run')"
  routed agent-team:cargo-nextest 'cargo nextest' "$(composed 'CI=1 cargo nextest run')"
  routed agent-team:cargo-test 'cargo test' "$(composed 'A=1 cd crates && B=2 cargo test')"
  routed agent-team:cargo-test 'cargo test' "$(composed 'cd "$X/a dir" && B="c d" cargo test')"
  routed agent-team:cargo-test 'cargo test' "$(composed $'cd crates &&\ncargo test')"
}

@test "a cd <dir> ended by &&, by ; or by a line end is passed over" {
  local call
  for call in 'cd crates && cargo test' 'cd crates; cargo test' $'cd crates\ncargo test' \
    $'cd crates ;\n\n  A="b c" cargo test'; do
    routed agent-team:cargo-test 'cargo test' "$(composed "$call")"
  done
  # Any other end is another command.
  direct "$(composed 'cd crates || cargo test')"
  direct "$(composed 'cd crates & cargo test')"
  direct "$(composed 'cd crates | cargo test')"
}

@test "a setting's value is read as the shell reads it, so the command after it is found" {
  local call
  local -a calls=(
    'A=$HOME/x B=~/y C+=:z bats x'
    "A='a b; (c)' bats x"
    "A=it\\'s B=a\\ b C= bats x"
    'A="a \" b; c" bats x'
    $'A=$\'a\\\'b c\' bats x'
    'A=$(echo "a b" ")" $(echo c) '\'')'\'') bats x'
    'A=$((1 + (2))) bats x'
    'A=`echo "a )"` bats x'
    'A=${X:-a b} bats x'
    'A=${X:-(} bats x'
    'A="${X:-it'\''s}" bats x'
    'A="${X:-"a b"}" bats x'
    'A="a $(echo "b ) c") d" bats x'
    'A=1 B=2 C="3 4" bats x'
    $'A=1 \\\n  B=2 \\\n  bats x'
  )
  for call in "${calls[@]}"; do
    routed agent-team:bats bats "$(composed "$call")"
  done
}

@test "the call is read out of its eval's quotes, however a quote in it is written" {
  local call="A='a b' TMPDIR=\"\$(cat 'x y')\" bats tests/a.bats"
  [[ $(composed "$call") == *"'\"'\"'a b'\"'\"'"* ]]
  [[ $(composed_backslash "$call") == *"'\\''a b'\\''"* ]]
  routed agent-team:bats bats "$(composed "$call")"
  routed agent-team:bats bats "$(composed_backslash "$call")"
  routed agent-team:bats bats "$(composed_with_eval_step "$call")"
}

@test "a word inside a setting's value is never taken for the command" {
  direct "$(composed 'A="x=1 bats y" git status')"
  direct "$(composed "A='x bats' git status")"
  direct "$(composed 'A=$(bats y) git status')"
  direct "$(composed '"A=1" bats x')"
}

@test "after a setting, a separator, a redirection, a bracket, a comment or a line end runs the call directly" {
  local call
  for call in 'A=1; bats x' 'A=1 && bats x' 'A=1 ; bats x' 'A=1|bats x' 'A=1 | bats x' 'A=1 < f bats x' \
    'A=1 >f bats x' 'A=1) bats x' 'A=(1) bats x' $'A=1\nbats x' $'A=1 \nbats x' 'A=1 # bats' \
    '(cd x && bats y)'; do
    direct "$(composed "$call")"
  done
}

@test "a value whose quote, backtick, brace or \$( is never closed runs the call directly" {
  local call
  for call in 'A="x bats x' "A='x bats x" 'A=`x bats x' 'A=${x bats x' 'A=$(x bats x' 'A="$(x" bats x' \
    "A=$'x bats x"; do
    direct "$(composed "$call")"
    direct "$call"
  done
  # The eval's own quote never closed.
  direct "source /tmp/snapshot.sh && eval 'bats x"
}

@test "the router runs nothing a value holds: only the line does, when it runs" {
  local mark=$BATS_TEST_TMPDIR/mark
  local line="A=\$(touch '$mark') B=\`touch '$mark'\` bats x"
  routed agent-team:bats bats "$line"
  [ ! -e "$mark" ]
  # A team-heavy that runs what it is given, and fails if the value ran before it got here.
  stub_script team-heavy <<<"[ ! -e '$mark' ] || exit 9; shift 8; exec \"\$@\""
  export TEAM_TEST_SHELL=bash
  stub_command bats
  stub_reply bats ''
  run "$ROUTER" "$line"
  [ "$status" -eq 0 ]
  [ -e "$mark" ]
}

@test "a composed call that starts with quoted and substituted settings runs under team-heavy test" {
  routed agent-team:bats bats "$(composed 'PATH="$X/shim:$PATH" TMPDIR=$(cat "$X/dir") bats tests/a.bats')"
  routed agent-team:cargo-test 'cargo test' "$(composed 'RUSTFLAGS="-D warnings" cargo test')"
}

@test "a call is the kind of the first pattern it starts with, so a longer one listed first has its own" {
  export TEAM_TEST_COMMANDS=$'cargo nextest run --workspace\ncargo nextest'
  routed agent-team:cargo-nextest-run---workspace 'cargo nextest run --workspace' "$(composed 'cargo nextest run --workspace')"
  routed agent-team:cargo-nextest 'cargo nextest' "$(composed 'cargo nextest run -p team-model')"
}

@test "a pattern's first word matches a path that ends with it" {
  routed agent-team:bats bats "$(composed 'tests/vendor/bats-core/bin/bats tests/x.bats')"
  routed agent-team:bats bats "$(composed 'tests/vendor/bats-core/bin/bats tests/team-heavy.bats')"
}

@test "a listed npx vitest is its own kind" {
  export TEAM_TEST_COMMANDS=$'npx vitest\nvitest'
  routed agent-team:npx-vitest 'npx vitest' "$(composed 'npx vitest run')"
}

@test "the whole call runs as the one test run, whatever follows its first command" {
  routed agent-team:cargo-nextest 'cargo nextest' "$(composed 'cargo nextest run && git status')"
}

@test "with no project the kind is the pattern alone" {
  unset TEAM_TEST_PROJECT
  routed cargo-nextest 'cargo nextest' "$(composed 'cargo nextest run')"
}

@test "the label names the directory in full outside the home" {
  mkdir "$BATS_TEST_TMPDIR/elsewhere"
  cd "$BATS_TEST_TMPDIR/elsewhere" || return
  run "$ROUTER" 'bats tests/x.bats'
  [ "$status" -eq 0 ]
  [ "$(stub_calls team-heavy | jq -r '.[4]')" = "bats in $BATS_TEST_TMPDIR/elsewhere" ]
}

# direct <line>: the router runs <line> in the shell, unchanged, and asks team-heavy for nothing.
direct() {
  rm -f "$STUB_CALLS"/*.log
  run "$ROUTER" "$1"
  [ "$status" -eq 0 ]
  [ -z "$(stub_calls team-heavy)" ]
  [ "$(stub_calls test-shell)" = "$(jq -cn --arg line "$1" '["-c", $line]')" ]
}

# words <line> <words>: the router hands team-heavy test <words> as the words of <line>'s call.
words() {
  rm -f "${STUB_CALLS:?}"/*.log
  run "$ROUTER" "$1"
  [ "$status" -eq 0 ]
  assert_equal "$(stub_calls team-heavy | jq -r '.[index("--call-words") + 1]')" "$2"
}

@test "a routed call hands team-heavy test the words of its first command, out of their quotes" {
  words "$(composed 'bats tests/a.bats')" 'bats tests/a.bats'
  words "$(composed 'cd crates && CI=1 cargo test -p team-model')" 'cargo test -p team-model'
  words "$(composed "bats -f 'one name|another' \"tests/a b.bats\"")" 'bats -f one_name|another tests/a_b.bats'
  words "$(composed_backslash "bats -f \"it's\" tests/*.bats")" 'bats -f its tests/*.bats'
  words "$(composed $'cargo test \\\n  -p team-model \\\n  orders')" 'cargo test -p team-model orders'
  words 'bats "" $(ls "a b") x' 'bats _ $(ls_a_b) x'
  words "$(composed 'eval "$(team-stack env)" && cargo test orders 2>&1 | tail')" 'cargo test orders'
}

@test "the words of a call leave out redirections, and end where its first command does" {
  local after
  for after in ' 2>&1 | tail -20' ' >log.txt; git status' ' &>>log && git add -A' ' < /dev/null &' \
    ' || true' ' # -f in a comment' $'\ngit status' ' >| "a log" 2> err'; do
    words "$(composed "cargo test$after")" 'cargo test'
  done
  words "$(composed 'cargo test > log.txt orders 2>&1')" 'cargo test orders'
  words 'cargo test 12 2>/dev/null' 'cargo test 12'
}

@test "behind the router a call that runs a whole test file is refused and starts nothing, and one that names a test runs" {
  real_team_heavy
  stub_reply cargo ''
  run -77 --separate-stderr "$ROUTER" "$(composed 'cargo test -p orders --test totals 2>&1 | cat')"
  [[ $stderr == "team-heavy: this runs every test cargo test finds: "* ]]
  [ -z "$(stub_calls cargo)" ]
  run -0 "$ROUTER" "$(composed 'cargo test -p orders --test totals rounds_up 2>&1 | cat')"
  [ "$(stub_calls cargo)" = '["test","-p","orders","--test","totals","rounds_up"]' ]
}

@test "a load of the stack's environment before the test command is passed over, and the line runs unchanged" {
  export TEAM_TEST_COMMANDS='npx playwright'
  local call='eval "$(/code/bin/team-stack env)" && npx playwright test a.ts:12'
  routed agent-team:npx-playwright 'npx playwright' "$(composed "$call")"
  routed agent-team:npx-playwright 'npx playwright' "$call"
}

@test "the load is passed over with either end, however the script's path is written, with env's own options" {
  local load end
  local -a loads=(
    'eval "$(/code/bin/team-stack env)"'
    'eval "$(~/agent-team/bin/team-stack env)"'
    'eval "$("/a dir/bin/team-stack" env)"'
    "eval \"\$('/a dir/bin/team-stack' env)\""
    'eval "$("$HOME/agent-team/bin/team-stack" env)"'
    'eval "$(team-stack env --instance browser)"'
    'eval "$(team-stack env --worktree "$(pwd)")"'
    'eval "$(team-stack env --worktree ~/wt --instance a)"'
  )
  for load in "${loads[@]}"; do
    for end in ' && ' '; ' $'\n'; do
      routed agent-team:cargo-test 'cargo test' "$(composed "$load${end}cargo test orders")"
      routed agent-team:cargo-test 'cargo test' "$load${end}cargo test orders"
    done
  done
}

@test "a cd <dir> and settings are passed over before and after the load" {
  local call load='eval "$(/code/bin/team-stack env)"'
  for call in "cd web && $load && cargo test" "$load && cd web && cargo test" \
    "cd web; $load; CI=1 cargo test" "A=1 $load && B=\"c d\" cargo test"; do
    routed agent-team:cargo-test 'cargo test' "$(composed "$call")"
    routed agent-team:cargo-test 'cargo test' "$call"
  done
}

@test "an eval of anything else is no load of the stack's environment, and its call runs directly" {
  local call load='eval "$(team-stack env)"'
  for call in \
    'eval "$(ssh-agent -s)" && cargo test' \
    'eval "$(bats y)" && cargo test' \
    'eval $(bats y) && cargo test' \
    'eval "$(/code/bin/team-stack ls)" && cargo test' \
    'eval "$(/code/bin/team-stack-x env)" && cargo test' \
    'eval "$(team-stack env --json)" && cargo test' \
    'eval "$(team-stack env --instance)" && cargo test' \
    'eval "$(team-stack env; true)" && cargo test' \
    'eval "$(team-stack env) x" && cargo test' \
    'eval "$(team-stack env" && cargo test' \
    "$load || cargo test" "$load | cargo test" "$load & cargo test" \
    "$load && eval \"\$(ssh-agent)\" && cargo test" \
    "eval \"\$(ssh-agent)\" && eval 'cargo test a'" 'eval $(ssh-agent) && eval "cargo test a"' \
    "cd web && $load && eval 'cargo test a'"; do
    direct "$(composed "$call")"
    direct "$call"
  done
}

@test "a load of the stack's environment with no test command after it runs directly" {
  local call load='eval "$(team-stack env)"'
  for call in "$load" "$load && " "$load && git status" "$load && echo cargo test" \
    "$load && git pull && cargo test"; do
    direct "$(composed "$call")"
    direct "$call"
  done
}

@test "behind the router a named test after the load gets the stack's environment, and a whole file is refused" {
  real_team_heavy
  stub_command team-stack
  stub_reply team-stack 'export TH_API_PORT=4100'
  stub_script cargo <<<'echo "port $TH_API_PORT"'
  local load="eval \"\$($BATS_TEST_TMPDIR/stubs/team-stack env)\""
  run -77 --separate-stderr "$ROUTER" "$(composed "$load && cargo test -p orders --test totals")"
  [[ $stderr == "team-heavy: this runs every test cargo test finds: "* ]]
  run -0 --separate-stderr "$ROUTER" "$(composed "$load && cargo test -p orders --test totals rounds_up")"
  [ "$output" = 'port 4100' ]
  [ "$(jq -r .kind "$HOME/.local/state/agent-team/capacity/costs.jsonl")" = test:agent-team:cargo-test ]
}

@test "a call with no listed command runs directly" {
  direct "$(composed 'git status')"
  direct "$(composed 'cargo fmt')"
  direct "$(composed_with_eval_step 'git status')"
}

@test "a call that only mentions a listed command runs directly" {
  direct "$(composed 'grep -rn "cargo nextest" docs')"
  direct "$(composed 'grep -E "pytest|bats" file')"
  direct "$(composed 'git commit -m "fix the bats case"')"
  direct "$(composed 'git commit -m "fix; bats now passes"')"
}

@test "a listed command behind a wrapper, after another command or on a later line runs directly" {
  direct "$(composed 'timeout 60 bats tests/x.bats')"
  direct "$(composed 'git pull && cargo test')"
  direct "$(composed $'git pull\ncargo test')"
}

@test "a line that names a command that asks for itself runs directly, wherever it names it" {
  export TEAM_TEST_COMMANDS=$'cargo nextest\nbats\nshellcheck\ntests/run\nteam-checks'
  direct "$(composed 'tests/run shellcheck --changed')"
  direct "$(composed 'bin/team-checks agent-team 485551008')"
  direct "$(composed 'tests/run shellcheck --changed && tests/vendor/bats-core/bin/bats tests/x.bats')"
  direct "$(composed 'cargo nextest run; git diff bin/team-heavy')"
  direct "$(composed 'shellcheck bin/team-heavy')"
  direct "$(composed 'bats tests/x.bats; team-heavy status')"
}

@test "under mawk, Ubuntu's awk, a setting and a load read as they do under the machine's own" {
  needs_command mawk 'the router runs on Ubuntu, whose awk it is'
  ln -s "$(command -v mawk)" "$BATS_TEST_TMPDIR/stubs/awk"
  routed agent-team:bats bats "$(composed 'PATH="$X/shim:$PATH" TMPDIR=$(cat "$X/dir") bats tests/a.bats')"
  routed agent-team:bats bats "$(composed_backslash "A=\$'a b' B=\${X:-'c d'} \\"$'\n'"  bats x")"
  direct "$(composed 'A="x=1 bats y" git status')"
  direct "$(composed $'A=1\nbats x')"
  direct "$(composed 'A=$(x bats x')"
  routed agent-team:bats bats "$(composed 'eval "$("/a b/team-stack" env --instance e2e)" && bats x')"
  direct "$(composed 'eval "$(team-stack ls)" && bats x')"
}

@test "a call already part of a run runs directly" {
  export TEAM_RUN_ENTRY=entry
  direct "$(composed 'cargo nextest run')"
}

@test "with no team-heavy beside it the call runs directly" {
  rm "$BATS_TEST_TMPDIR/code/bin/team-heavy"
  direct "$(composed 'cargo nextest run')"
}

@test "with its awk failing the call runs directly" {
  fails_on_call awk
  direct "$(composed 'cargo nextest run')"
}

# argv <word>...: the words as a stub records them.
argv() {
  jq -cn '$ARGS.positional' --args -- "$@"
}

@test "given a program and -- the router runs that program with the line as its last argument, routed or direct" {
  stub_command confine-shell
  stub_reply confine-shell ''
  unset TEAM_TEST_SHELL
  local shell=$BATS_TEST_TMPDIR/stubs/confine-shell
  run "$ROUTER" "$shell" --session /tmp/session -- 'git status -- a'
  [ "$status" -eq 0 ]
  [ "$(stub_calls confine-shell)" = "$(argv --session /tmp/session 'git status -- a')" ]
  [ -z "$(stub_calls team-heavy)" ]
  rm -f "$STUB_CALLS"/*.log
  run "$ROUTER" "$shell" --session /tmp/session -- 'cargo test'
  [ "$status" -eq 0 ]
  [ "$(stub_calls team-heavy)" = "$(argv test --kind agent-team:cargo-test --label 'cargo test in ~' \
    --call-words 'cargo test' -- "$shell" --session /tmp/session 'cargo test')" ]
}

@test "several words that are neither form run joined by spaces, so no call is stopped" {
  run "$ROUTER" git log --oneline
  [ "$status" -eq 0 ]
  [ "$(stub_calls test-shell)" = "$(argv -c 'git log --oneline')" ]
  # A -- that is not before the last word is one more word.
  rm -f "$STUB_CALLS"/*.log
  run "$ROUTER" git log -- a b
  [ "$(stub_calls test-shell)" = "$(argv -c 'git log -- a b')" ]
}

@test "a server's launch with no TEAM_ variable, as claude plugin eval starts a stand-in, keeps its arguments and status" {
  stub_command stand-in
  stub_reply stand-in ready 7
  unset TEAM_TEST_SHELL TEAM_TEST_COMMANDS TEAM_TEST_PROJECT
  export CLAUDE_CODE_SHELL=bash
  run -7 --separate-stderr "$ROUTER" \
    "$BATS_TEST_TMPDIR/stubs/stand-in --eval-mock-server '/tmp/a b/mocks.json' \"c'd \\\$HOME\""
  [ "$output" = ready ]
  [ -z "$stderr" ]
  [ "$(stub_calls stand-in)" = "$(argv --eval-mock-server '/tmp/a b/mocks.json' "c'd \$HOME")" ]
}

@test "without TEAM_TEST_SHELL where it is needed the router names it and exits 127" {
  unset TEAM_TEST_SHELL
  run -127 "$ROUTER" 'git status'
  [[ $output == *TEAM_TEST_SHELL* ]]
  run -127 "$ROUTER" git status
  [[ $output == *TEAM_TEST_SHELL* ]]
}

@test "with no argument the router exits 2, and --help prints its header" {
  run -2 "$ROUTER"
  [[ $output == *test-router* ]]
  run "$ROUTER" --help
  [ "$status" -eq 0 ]
  [[ $output == 'Usage: test-router <line>'* ]]
}

@test "a line with quotes, a newline and a dollar reaches the command byte for byte, routed or direct" {
  local tail=$'"a  b" \'c\' $HOME `d` \\e *\n\tf'
  direct "git log $tail"
  routed agent-team:cargo-test 'cargo test' "cargo test $tail"
}

@test "the router's exit status is the command's, and team-heavy's when the call is routed" {
  stub_reply test-shell '' 3
  run -3 "$ROUTER" 'git status'
  stub_reply team-heavy '' 75
  run -75 "$ROUTER" 'cargo test'
}

@test "a call that runs directly keeps its standard input, which hooks and MCP servers are sent" {
  export TEAM_TEST_SHELL=bash
  run bash -c 'printf payload | "$1" cat' _ "$ROUTER"
  [ "$status" -eq 0 ]
  [ "$output" = payload ]
}

@test "a routed call leaves no router process: team-heavy takes its place" {
  stub_script team-heavy <<<'echo "$$"'
  run bash -c 'echo "$$"; exec "$1" "cargo test"' _ "$ROUTER"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "${lines[1]}" ]
}

@test "behind the router the real team-heavy test gives back the command's output and status, and writes its cost line" {
  real_team_heavy
  stub_reply cargo $'test result: FAILED' 3
  run -3 --separate-stderr "$ROUTER" "$(composed 'cargo test orders')"
  [ "$output" = 'test result: FAILED' ]
  [ "$(stub_calls cargo)" = '["test","orders"]' ]
  [ "$(jq -c '[.kind, .peak_bytes, .cpu_seconds]' "$HOME/.local/state/agent-team/capacity/costs.jsonl")" = \
    '["test:agent-team:cargo-test",3221225472,12.5]' ]
}

@test "a routed composed call that changes directory leaves the new one in Claude Code's pwd capture" {
  real_team_heavy
  stub_reply cargo ''
  mkdir "$HOME/crates"
  run "$ROUTER" "$(composed 'cd crates && cargo test orders')"
  [ "$status" -eq 0 ]
  [ "$(<"$BATS_TEST_TMPDIR/cwd")" = "$(cd "$HOME/crates" && pwd -P)" ]
  [ "$(jq -r .kind "$HOME/.local/state/agent-team/capacity/costs.jsonl")" = test:agent-team:cargo-test ]
}
