#!/usr/bin/env bats
# What tests/run shellcheck --changed reuses, and when it checks a script again: tests/run and
# tests/shellcheck-passes in a small repository of the test's own, whose shellcheck is a stub,
# version 9.9.9, that logs the arguments of each check and finds nothing until a test says what it
# does (check_does). Two cases run the real shellcheck.
# What a pass's key holds is asked of tests/shellcheck-passes itself (state), which takes a tenth of
# a run's time; the rest runs tests/run.
# Every case sets CI empty, since a run with CI=true, as on a runner, reuses and keeps nothing.

load helpers/common

setup() {
  sandbox
  unset TEAM_HOME SHELLCHECK_OPTS
  # A run inside a test run, which asks for no lock when it checks one or two scripts, and so does
  # not start itself again: the cases on the lock unset it.
  export TEAM_RUN_ENTRY=-
  export CI='' TEAM_JOBS=2 XDG_CACHE_HOME=$BATS_TEST_TMPDIR/cache
  store=$XDG_CACHE_HOME/agent-team/shellcheck
  repo=$BATS_TEST_TMPDIR/repo
  # Each case has a copy of the file's one repository, with the programs linked in, not copied.
  [[ -d $BATS_FILE_TMPDIR/repo ]] || small_repository "$BATS_FILE_TMPDIR/repo"
  cp -R "$BATS_FILE_TMPDIR/repo" "$repo"
  link_programs "$repo"
  stub_command shellcheck
  check_does ':'
}

# A repository at <dir>: what tests/run sources and, changed since the base, toolkits/one, which
# sources bin/lib/mid.sh, which sources bin/lib/low.sh. Its programs (link_programs) are committed
# and then taken out of <dir>.
small_repository() {
  local dir=$1
  mkdir -p "$dir/bin/lib" "$dir/tests" "$dir/servers"
  cp "$REPO_ROOT"/bin/lib/{{team,platform,github-login,temp-files,teamd,ledger-read,shell-files}.sh,tools.jq,tools.lock,tool-dirs} "$dir/bin/lib/"
  link_programs "$dir"
  echo 'low() { true; }' >"$dir/bin/lib/low.sh"
  echo 'source "$(dirname "${BASH_SOURCE[0]}")/low.sh"' >"$dir/bin/lib/mid.sh"
  echo 'disable=SC2016' >"$dir/.shellcheckrc"
  echo 'ignored/' >"$dir/.gitignore"
  git -C "${dir:?}" init -q
  git -C "${dir:?}" add -A
  git -C "${dir:?}" commit -qm base
  git -C "${dir:?}" tag base
  rm "$dir/tests/run" "$dir/tests/shellcheck-passes" "$dir/bin/team-heavy"
  script one 'source "$(dirname "$0")/../bin/lib/mid.sh"' "$dir"
}

# tests/run, tests/shellcheck-passes and a team-heavy that logs "run" or "test", does what
# $STUB_FIXTURES/while-waiting says and runs its command, in the repository at <dir>.
link_programs() {
  link_shared passes-run "$REPO_ROOT/tests/run" "$1/tests/run"
  link_shared passes-program "$REPO_ROOT/tests/shellcheck-passes" "$1/tests/shellcheck-passes"
  ln "$(shared passes-heavy <<'SH'
#!/usr/bin/env bash
echo "$1" >>"$STUB_CALLS/team-heavy"
[[ $1 == test ]] || export TEAM_HEAVY_HELD=1
[[ ! -e $STUB_FIXTURES/while-waiting ]] || . "$STUB_FIXTURES/while-waiting"
while [[ $1 != -- ]]; do shift; done
shift
TEAM_RUN_ENTRY=- exec "$@"
SH
)" "$1/bin/team-heavy"
}

# script <name> <line> [<repository>]: a script toolkits/<name> of that one line.
script() {
  mkdir -p "${3:-$repo}/toolkits"
  printf '%s\n' '#!/usr/bin/env bash' "$2" >"${3:-$repo}/toolkits/$1"
}

# check_does <bash>: what the stub does for each check, the script's path in $script.
check_does() {
  printf 'if [[ $1 == --version ]]; then echo "version: 9.9.9"; exit 0; fi\nscript=${!#}\n%s\n' "$1" >"$STUB_FIXTURES/shellcheck.sh"
}

# checked [<repository>]: runs the check of what changed since the base, which must pass, its output
# in $BATS_TEST_TMPDIR/out, and prints the scripts it started shellcheck for, sorted, on one line.
checked() {
  rm -f "$STUB_CALLS/shellcheck.log"
  "${1:-$repo}/tests/run" shellcheck --changed base >"$BATS_TEST_TMPDIR/out" 2>&1 || { cat "$BATS_TEST_TMPDIR/out" >&2; return 1; }
  started
}
started() {
  jq -r 'select(.[-1] != "--version") | .[-1]' "$STUB_CALLS/shellcheck.log" | LC_ALL=C sort | paste -sd' ' -
}

# state [<script> [<flag>...]]: "reused" when a pass is kept for the script, "check" when none is,
# "always" when it has no key, so none can be.
state() {
  local flags=("${@:2}")
  (cd "$repo" && tests/shellcheck-passes find "${flags[@]:--x}" <<<"${1:-toolkits/one}" |
    awk -F'\t' '{ print $1 == "check" && $2 == "-" ? "always" : $1 }')
}
# Keeps a pass for each script named, toolkits/one when none is.
pass() {
  local scripts=("$@")
  (cd "$repo" && printf '%s\n' "${scripts[@]:-toolkits/one}" | tests/shellcheck-passes find -x | tests/shellcheck-passes keep -x)
}
# A pass kept for toolkits/one, for the one change after it to undo.
passed() {
  local kept
  pass
  kept=("$store"/*)
  [[ ${#kept[@]} == 1 && -f ${kept[0]} ]]
}

@test "a second run with nothing changed starts shellcheck for no script" {
  unset TEAM_RUN_ENTRY
  assert_equal "$(checked)" toolkits/one
  rm "$STUB_CALLS/team-heavy"
  assert_equal "$(checked)" ""
  # With none to check it takes no lock.
  [[ ! -e $STUB_CALLS/team-heavy ]]
}

@test "a changed script is checked again" {
  passed
  echo '# more' >>"$repo/toolkits/one"
  assert_equal "$(state)" check
}

@test "the same text at another path is checked" {
  passed
  cat "$repo/toolkits/one" >"$repo/toolkits/two"
  assert_equal "$(state toolkits/two)" check
  # Two scripts that source each other are checked with the same files, yet each on its own.
  script ping '. toolkits/pong'
  script pong '. toolkits/ping'
  pass toolkits/ping
  assert_equal "$(state toolkits/ping) $(state toolkits/pong)" 'reused check'
}

@test "a change to a file a script sources checks it again" {
  passed
  echo '# more' >>"$repo/bin/lib/mid.sh"
  assert_equal "$(state)" check
}

@test "a change two files down the chain checks the script again" {
  passed
  echo '# more' >>"$repo/bin/lib/low.sh"
  assert_equal "$(state)" check
}

@test "a new file with a sourced file's name checks the script again" {
  passed
  echo 'low() { false; }' >"$repo/servers/low.sh"
  assert_equal "$(state)" check
}

@test "a sourced file that goes checks the script again" {
  passed
  rm "$repo/bin/lib/low.sh"
  assert_equal "$(state)" check
}

# The files the script follows are in the same order before and after the move, so only the path
# tells.
@test "a sourced file that moves checks the script again" {
  passed
  mkdir "$repo/bin/alt"
  mv "$repo/bin/lib/low.sh" "$repo/bin/alt/low.sh"
  assert_equal "$(state)" check
}

@test "a change to the settings file checks the script again" {
  passed
  echo '# more' >>"$repo/.shellcheckrc"
  assert_equal "$(state)" check
}

@test "a settings file nearer the script checks it again, with the same text too" {
  passed
  cp "$repo/.shellcheckrc" "$repo/toolkits/shellcheckrc"
  assert_equal "$(state)" check
}

@test "another SHELLCHECK_OPTS checks the script again" {
  passed
  assert_equal "$(SHELLCHECK_OPTS='-e SC2154' state)" check
}

@test "another flag checks the script again" {
  passed
  assert_equal "$(state toolkits/one -x -a)" check
}

@test "another text of shellcheck --version checks the script again, its number the same" {
  passed
  sed -i 's/version: 9.9.9/&\\nbuilt again/; s/echo "version/printf "version/' "$STUB_FIXTURES/shellcheck.sh"
  assert_equal "$(shellcheck --version | head -n 1)" 'version: 9.9.9'
  assert_equal "$(state)" check
}

@test "a script with findings, with output and exit 0, or whose check was killed is checked again" {
  local name
  for name in finds prints killed; do script "$name" "echo $name"; done
  check_does 'case $script in *finds) echo a finding; exit 1 ;; *prints) echo a word ;; *killed) kill -KILL $$ ;; esac'
  run -1 "$repo/tests/run" shellcheck --changed base
  assert_contains "$output" 'a finding'
  assert_contains "$output" 'a word'
  assert_contains "$output" 'shellcheck: toolkits/killed ended 137'
  check_does ':'
  assert_equal "$(checked)" 'toolkits/finds toolkits/killed toolkits/prints'
}

# What a check reads there may change with nothing in the tree to show it.
@test "a script that names a path outside the tree or none the rule can read, or follows a file that does, is always checked" {
  local name always=() reused=()
  mkdir "$repo/ignored"
  echo 'x=1' >"$repo/ignored/hidden.sh"
  ln -s low.sh "$repo/bin/lib/link.sh"
  script absolute '. /etc/hidden.sh'
  script home '. ~/hidden.sh'
  script parent '. ../../hidden.sh'
  script ignored '. ignored/hidden.sh'
  script link '. bin/lib/link.sh'
  script directive $'# shellcheck source=/etc/hidden.sh\n. "$1"'
  script search $'# shellcheck source-path=/etc\n. low.sh'
  script escaped ". \$'\\x2fetc/hidden.sh'"
  script follows '. toolkits/absolute'
  script option '. -p /etc bin/lib/low.sh'
  script unread '. "$(echo "(")/bin/lib/low.sh"'
  script after '. toolkits/unread'
  for name in absolute home parent ignored link directive search escaped follows option unread after; do always+=("toolkits/$name"); done
  script null $'# shellcheck source=/dev/null\n. "$1"'
  script inside $'# shellcheck source-path=SCRIPTDIR/../bin/lib\n. low.sh'
  script unknown '. "$1/low.sh"'
  for name in null inside unknown; do reused+=("toolkits/$name"); done
  pass "${always[@]}" "${reused[@]}"
  assert_equal "$(state "$(printf '%s\n' "${always[@]}")" | sort | uniq -c | xargs)" '12 always'
  assert_equal "$(state "$(printf '%s\n' "${reused[@]}")" | sort | uniq -c | xargs)" '3 reused'
}

@test "every script is checked when the settings file names a search path outside the tree, or SHELLCHECK_OPTS any file or path" {
  local line
  for line in source-path=/etc source-path=.. 'source-path="SCRIPTDIR/../.."' source=/etc/hidden.sh; do
    echo "$line" >"$repo/.shellcheckrc"
    assert_equal "$line $(state)" "$line always"
  done
  echo 'source-path=SCRIPTDIR/../bin' >"$repo/.shellcheckrc"
  passed
  echo 'echo extra' >"$repo/extra"
  for line in '-P /etc' '-x -P..' '--source-path=/etc' '--rcfile rules' extra '-x extra'; do
    assert_equal "$line $(SHELLCHECK_OPTS=$line state)" "$line always"
  done
}

# The second script is written during its check and has its old text again before the check ends.
@test "a file edited while its script is checked keeps no pass" {
  script two 'echo two'
  check_does 'case $script in
    *one) echo "# more" >>bin/lib/low.sh ;;
    *two) text=$(<"$script"); echo "# more" >>"$script"; echo "$text" >"$script" ;;
  esac'
  assert_equal "$(checked)" 'toolkits/one toolkits/two'
  assert_equal "$(state $'toolkits/one\ntoolkits/two' | xargs)" 'check check'
}

@test "CI, tests/run shellcheck and tests/run check every script, and read and write no pass" {
  local every
  assert_equal "$(CI=true checked)" toolkits/one
  [[ ! -e $XDG_CACHE_HOME ]]
  pass
  touch -d 2020-01-01 "$store"/*
  assert_equal "$(CI=true checked)" toolkits/one
  assert_contains "$(<"$BATS_TEST_TMPDIR/out")" ' 0 reused, 1 checked'
  every=$(cd "$repo" && find bin tests toolkits -type f ! -name shellcheck-passes ! -name 'tools.*' ! -name tool-dirs | LC_ALL=C sort | paste -sd' ' -)
  rm "$STUB_CALLS/shellcheck.log"
  "$repo/tests/run" shellcheck
  assert_equal "$(started)" "$every"
  rm "$STUB_CALLS/shellcheck.log"
  # The whole suite fails here, where there are no toolkit tests, after its shellcheck part.
  "$repo/tests/run" || true
  assert_equal "$(started)" "$every"
  # A run that read the store would have removed the old pass.
  assert_equal "$(find "$store" -type f ! -newermt 2020-01-02 | wc -l | xargs)" 1
}

@test "the store is the home's, or XDG_CACHE_HOME's alone when a session has its own" {
  local home=$HOME/.cache/agent-team/shellcheck kept
  (unset XDG_CACHE_HOME && pass)
  kept=$(ls "$home")
  [[ $kept =~ ^[0-9a-f]{64}$ ]]
  touch -d 2020-01-01 "$home/$kept"
  assert_equal "$(state)" check
  pass
  assert_equal "$(ls "$store")" "$kept"
  assert_equal "$(ls "$home")" "$kept"
  [[ ! $home/$kept -nt $STUB_FIXTURES/shellcheck.sh ]]
}

@test "a run removes the passes unused for 14 days, and a use renews one" {
  local day=86400 now
  now=$(date +%s)
  passed
  touch -d "@$((now - 13 * day))" "$store"/*
  : >"$store/$(printf '%064d' 1)"
  touch -d "@$((now - 15 * day))" "$store/$(printf '%064d' 1)"
  assert_equal "$(state)" reused
  assert_equal "$(find "$store" -type f | wc -l | xargs)" 1
  assert_equal "$(find "$store" -type f -newermt "@$((now - day))" | wc -l | xargs)" 1
}

@test "with a store that cannot be made, read or written, every script is checked and one line says why" {
  [[ $EUID -ne 0 ]] || skip "root reads and writes every directory"
  : >"$BATS_TEST_TMPDIR/file"
  assert_equal "$(XDG_CACHE_HOME=$BATS_TEST_TMPDIR/file checked)" toolkits/one
  assert_equal "$(grep -c 'no pass is reused or kept' "$BATS_TEST_TMPDIR/out")" 1
  assert_contains "$(<"$BATS_TEST_TMPDIR/out")" "shellcheck: no pass is reused or kept: $BATS_TEST_TMPDIR/file/agent-team/shellcheck: Not a directory"
  passed
  chmod u-w "$store"
  assert_equal "$(checked)" toolkits/one
  assert_contains "$(<"$BATS_TEST_TMPDIR/out")" "no pass is reused or kept: $store: it cannot be read and written"
  chmod u+w,u-r "$store"
  assert_regex "$(state)" '^unusable'
  chmod u+r "$store"
}

@test "a pass kept in one worktree is reused in another that holds the same files" {
  local other=$BATS_TEST_TMPDIR/elsewhere/other
  passed
  git -C "${repo:?}" worktree add -q "$other" base
  script one 'source "$(dirname "$0")/../bin/lib/mid.sh"' "$other"
  assert_equal "$(checked "$other")" ''
  echo '# more' >>"$other/bin/lib/low.sh"
  assert_equal "$(repo=$other state)" check
}

# The first run is one that ends while this one waits, as team-heavy's stub plays it.
@test "a run that waited for the heavy-run lock reuses the passes kept meanwhile" {
  unset TEAM_RUN_ENTRY
  script two 'echo two'
  script three 'echo three'
  cat >"$STUB_FIXTURES/while-waiting" <<'SH'
rm "$STUB_FIXTURES/while-waiting"
TEAM_RUN_ENTRY=- "$BATS_TEST_TMPDIR/repo/tests/run" shellcheck --changed base >"$BATS_TEST_TMPDIR/first" 2>&1
SH
  assert_equal "$(checked)" 'toolkits/one toolkits/three toolkits/two'
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" '3 of 14 scripts picked, 0 reused, 3 checked'
  assert_contains "$(<"$BATS_TEST_TMPDIR/out")" '3 of 14 scripts picked, 3 reused, 0 checked'
}

@test "two runs at once leave a whole store" {
  local first
  script two 'echo two'
  check_does 'sleep 0.3'
  "$repo/tests/run" shellcheck --changed base >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  first=$!
  checked
  wait "$first"
  assert_equal "$(find "$store" -type f -empty | wc -l | xargs) of $(find "$store" -mindepth 1 | wc -l | xargs)" '2 of 2'
  assert_equal "$(state $'toolkits/one\ntoolkits/two' | xargs)" 'reused reused'
}

@test "the first line counts the passes reused, the list marks them, and the lock goes by the scripts left" {
  unset TEAM_RUN_ENTRY
  pass
  script two 'echo two'
  script three 'echo three'
  assert_equal "$(checked)" 'toolkits/three toolkits/two'
  assert_equal "$(<"$STUB_CALLS/team-heavy")" 'test'
  assert_equal "$(head -n 4 "$BATS_TEST_TMPDIR/out")" "shellcheck 9.9.9 --changed base: 3 of 14 scripts picked, 1 reused, 2 checked
  toolkits/one (reused)
  toolkits/three
  toolkits/two"
  rm "$STUB_CALLS/team-heavy"
  script four 'echo four'
  script five 'echo five'
  script six 'echo six'
  assert_equal "$(checked)" 'toolkits/five toolkits/four toolkits/six'
  assert_equal "$(<"$STUB_CALLS/team-heavy")" 'run'
}

@test "the real shellcheck finds a mistake planted in a library through a script whose pass was kept" {
  rm "$BATS_TEST_TMPDIR/stubs/shellcheck"
  needs_command shellcheck "a pass must never hide what it finds"
  echo 'low_value=1' >"$repo/bin/lib/low.sh"
  printf '%s\n' '# shellcheck source=bin/lib/low.sh' 'source "$(dirname "${BASH_SOURCE[0]}")/low.sh"' >"$repo/bin/lib/mid.sh"
  git -C "${repo:?}" add bin/lib
  git -C "${repo:?}" commit -qm 'a value'
  git -C "${repo:?}" tag -f base >/dev/null
  script one $'# shellcheck source=bin/lib/mid.sh\nsource "$(dirname "$0")/../bin/lib/mid.sh"\necho "$low_value"'
  run -0 "$repo/tests/run" shellcheck --changed base
  run -0 "$repo/tests/run" shellcheck --changed base
  assert_contains "$output" '1 reused, 0 checked'
  echo 'low_valeu=1' >"$repo/bin/lib/low.sh"
  run -1 "$repo/tests/run" shellcheck --changed base
  assert_contains "$output" 'In toolkits/one line 4:'
  assert_contains "$output" 'low_value is referenced but not assigned'
}

# Each form sources a file that does not exist, so shellcheck names each one it tried to read. A
# form it follows and the rule does not would let a pass outlive a change to the file.
# The rule picks one it cannot read by the file's name in it, and keeps no pass of it. The last form
# stands for those its header names as its limit: whoever lifts that changes the header too.
@test "the rule follows a file by each listed form the real shellcheck follows it by, and misses the one its header names" {
  local forms=() at followed picked missed
  rm "$BATS_TEST_TMPDIR/stubs/shellcheck"
  needs_command shellcheck "the rule must follow each file it reads"
  forms=(
    'source lib/m.sh' '. lib/m.sh' 'source "$(dirname "$0")/lib/m.sh"' '. "$(cd "$(dirname "$0")" && pwd)/lib/m.sh"'
    '. `dirname $0`/lib/m.sh' $'. "$(\ndirname "$0")/lib/m.sh"' '. "$x/lib/m.sh"' '. $x"/lib/m.sh"' '. "${x:-$(a "b c")}/lib/m.sh"'
    '(. lib/m.sh)' 'x=$(. lib/m.sh)' 'echo "$(. lib/m.sh)"' 'echo `. lib/m.sh`' 'cat <(. lib/m.sh)' $'cat <<E\n$(. lib/m.sh)\nE'
    $'cat <<E\n# $(a; . lib/m.sh)\nE' $'cat <<E\n# `. lib/m.sh`\nE'
    'case $1 in x). lib/m.sh ;; esac' 'a && . lib/m.sh' 'a &&. lib/m.sh' 'a | . lib/m.sh' 'a & . lib/m.sh' 'a;. lib/m.sh'
    '{ . lib/m.sh; }' 'a() { . lib/m.sh; }' '! . lib/m.sh' 'if . lib/m.sh; then a; fi' 'if a; then . lib/m.sh; else . b; fi'
    'while a; do . lib/m.sh; done' 'time . lib/m.sh' 'time -p . lib/m.sh' 'coproc . lib/m.sh'
    'X=1 . lib/m.sh' 'X="a "b . lib/m.sh' '<x . lib/m.sh' '> x . lib/m.sh' '. <x lib/m.sh' '.<x lib/m.sh' $'<<E . lib/m.sh\nE'
    '. -- lib/m.sh' '\. lib/m.sh' $'. \\\nlib/m.sh' $'sour\\\nce lib/m.sh' $'.\tlib/m.sh'
    "trap '. lib/m.sh' EXIT" "trap 'a; . lib/m.sh' EXIT" 'trap ". lib/m.sh" EXIT' 'trap "a; source lib/m.sh" EXIT'
    ". 'lib/m.sh'" 'a=(b); n=${#a[@]}; . lib/m.sh' $'# shellcheck source=lib/m.sh\n. "$x"' $'# shellcheck disable=SC2034 source=lib/m.sh\n. "$x"'
    $'# shellcheck source="lib/m.sh"\n. "$x"' 'echo `. "$x/lib/m.sh"`; echo `b`'
    '. &>x lib/m.sh' '. {fd}<x lib/m.sh' '. >|x lib/m.sh' $'true # x\\\n. lib/m.sh' $'true # x\\\nsource lib/m.sh'
    $'x="a\n# b"; . lib/m.sh' "trap \$'a\\n. lib/m.sh' EXIT" "trap '. '\\''lib/m.sh'\\''' EXIT" '. $(echo "(")/lib/m.sh'
    's\ource lib/m.sh' $'. "$(cat <<E\n)\nE\n)/lib/m.sh"'
    $'case "a\n# b" in x). lib/m.sh ;; esac' $'case a in "a\n# b"). lib/m.sh ;; esac' $'case a in "\n# b") a ;; x\\ y). lib/m.sh ;; esac' $'case a in "a\n# b" | c). lib/m.sh ;; esac'
    $'echo a\\\\\n. lib/m.sh' $'echo a\\\\\nsource lib/m.sh' $'echo a\\\\\ntrap $\'a\\n. lib/m.sh\' EXIT'
    $'# a\\\n# b\necho a\\\\\n. lib/m.sh' $'trap "sour\\\\\nce lib/m.sh" EXIT' $'x=`. \\\\\nlib/m.sh`'
  )
  # The tests' CI jobs have the runner's own shellcheck, and one before 0.11.0 reads no -p.
  if printf '%s\n' 0.11.0 "$(shellcheck --version | sed -n 's/^version: //p')" | sort -VC; then
    forms+=('. -p a lib/m.sh' '. "-p" "a b" lib/m.sh')
  fi
  mkdir "$BATS_TEST_TMPDIR/forms"
  cd "$BATS_TEST_TMPDIR/forms"
  for at in "${!forms[@]}"; do printf '#!/usr/bin/env bash\n%s\n' "${forms[at]}" >"$at"; done
  followed=$(shellcheck -x -f gcc -- * | sed -n 's/^\([0-9]*\):.*Not following: \(\.\/\)\{0,1\}lib\/m\.sh: .*/\1/p' | LC_ALL=C sort -u)
  missed=${#forms[@]}
  printf '#!/usr/bin/env bash\n%s\n' $'trap "source\\\\\n lib/m.sh" EXIT' >"$missed"
  assert_contains "$(shellcheck -x -f gcc "$missed")" 'Not following: '
  assert_equal "$(printf '%s\n' lib/m.sh '' "$missed" | "$REPO_ROOT/tests/shellcheck-passes" pick)" ''
  rm "$missed"
  picked=$({ printf '%s\n' lib/m.sh ''; printf '%s\n' *; } | "$REPO_ROOT/tests/shellcheck-passes" pick)
  for at in "${!forms[@]}"; do
    grep -qx "$at" <<<"$followed" || echo "shellcheck does not follow: ${forms[at]}" >&2
    grep -qx "$at" <<<"$picked" || echo "the rule does not follow: ${forms[at]}" >&2
  done
  assert_equal "$followed" "$(printf '%s\n' * | LC_ALL=C sort)"
  assert_equal "$picked" "$followed"
  assert_equal "$({ printf '%s\n' lib/other.sh ''; printf '%s\n' *; } | "$REPO_ROOT/tests/shellcheck-passes" pick)" ''
  assert_equal "$({ printf '%s\n' m lib/sh ''; printf '%s\n' *; } | "$REPO_ROOT/tests/shellcheck-passes" pick)" ''
  # A comment's sentence that ends in a parenthesis is no command.
  printf '%s\n' "# It's read (once the" "# lock's own holder ends). m.sh names it" >prose
  assert_equal "$(printf '%s\n' lib/m.sh '' prose | "$REPO_ROOT/tests/shellcheck-passes" pick)" ''
}
