#!/usr/bin/env bats
# shellcheck disable=SC2154 # head, merge, gh_dir are helpers/merge.bash's
# team-merge's pre-merge checks: the check boxes of a PR's body that the word merging its head
# runs, in a fresh checkout of that head.

load helpers/common
load helpers/inbox
load helpers/merge

URL=https://github.com/owner/proj/pull/5

# PR #5's head becomes a real commit on origin's feat/T14-tooling holding bin/check and check.sh
# (executable), notes (not) and dir/, with Daniel's per-head word and the pr event naming it.
# bin/check appends "<pwd> <head> <arguments>" to $GH_DIR/ran, sources $GH_DIR/check.extra when a
# test wrote one and exits with $GH_DIR/check.status (default 0); the head's gh-dir file names that
# directory, for a run whose environment holds no GH_DIR: real_head
real_head() {
  local primary check
  primary=$(make_repo proj dev)
  git -C "${primary:?}" checkout -q -b feat/T14-tooling
  mkdir "$primary/bin" "$primary/dir"
  check=$(shared checks/check <<'SH'
#!/usr/bin/env bash
gh_dir=$(cat gh-dir)
echo "$PWD $(git rev-parse HEAD) $*" >>"$gh_dir/ran"
echo "checking the head"
if [[ -f $gh_dir/check.extra ]]; then source "$gh_dir/check.extra"; fi
exit "$(cat "$gh_dir/check.status" 2>/dev/null || echo 0)"
SH
  )
  ln "$check" "$primary/bin/check"
  ln "$check" "$primary/check.sh"
  echo "$gh_dir" >"$primary/gh-dir"
  echo notes >"$primary/notes"
  echo kept >"$primary/dir/kept"
  git -C "${primary:?}" add bin check.sh gh-dir notes dir
  git -C "${primary:?}" commit -q -m "feat: a check of its own"
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  head=$(git -C "${primary:?}" rev-parse feat/T14-tooling)
  green_pr
  worded "$head"
}

# The pr event and Daniel's per-head word both name <head>: worded <head>
worded() {
  jq -c 'select(.event != "pr" and .event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 pr "{url: \"$URL\", head: \"$1\", project: \"proj\"}"
  event T14 merge-approved "{url: \"$URL\", message: \"1562661774950400000\", head: \"$1\"}"
}

# PR #5's body holds <line>... under "## Before the merge word": body <line>...
body() {
  BODY=$(printf '%s\n' "## What" "text" "" "## Before the merge word" "" "$@") pr_field '.body = env.BODY'
}

# The check box of <command>, open: box <command>
box() {
  printf -- '- [ ] check: `%s` shows it passes\n' "$1"
}

# A review of <head> with <verdict> that lists <command>... in its checks:
# listing <head> <verdict> [<command>...]
listing() {
  event T14 review "{verdict: \"$2\", head: \"$1\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: [],
    checks: $(jq -cn '$ARGS.positional' --args -- "${@:3}")}"
}

# A passing review of the PR's head that lists <command>...: reviewed [<command>...]
reviewed() {
  listing "$head" pass "$@"
}

# PR #5 with one check box for each <command>, each listed by the review of its head:
# with_checks <command>...
with_checks() {
  local command lines=()
  real_head
  for command in "$@"; do lines+=("$(box "$command")"); done
  body "${lines[@]}"
  reviewed "$@"
}

# The ledger's pre-merge-check events, one {url, head, command, exit} per line.
check_events() {
  jq -c 'select(.event == "pre-merge-check") | {url, head, command, exit}' "$TEAM_HOME/ledger.jsonl"
}

ran() {
  cat "$gh_dir/ran" 2>/dev/null || true
}

pr_body() {
  jq -r .body "$gh_dir/pr.json"
}

@test "a listed check runs once in a fresh checkout of the head, is logged and ticked, and the PR merges" {
  with_checks "bin/check one"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(ran | wc -l)" 1
  assert_equal "$(ran | cut -d' ' -f2-)" "$head one"
  # Its checkout is gone after the run.
  [[ ! -e $(ran | cut -d' ' -f1) ]]
  assert_equal "$(proj_worktrees)" "$HOME/projects/proj"
  assert_equal "$(check_events)" "$(jq -cn --arg u "$URL" --arg h "$head" '{url: $u, head: $h, command: "bin/check one", exit: 0}')"
  assert_contains "$(pr_body)" '- [x] check: `bin/check one` shows it passes'
  assert_equal "$(merged_events | jq -r .head)" "$head"
  # A passed check keeps no log.
  [[ ! -e $HOME/.cache/agent-team/pre-merge/T14/$head ]]
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check
}

# The command of bin/check's next runs: check_does <line>...
check_does() {
  printf '%s\n' "$@" >"$gh_dir/check.extra"
}

# The log of the <n>th check box, <slug>, on the head.
check_log() {
  echo "$HOME/.cache/agent-team/pre-merge/T14/$head/$1-$2.log"
}

# The arguments of every run of bin/check, one run per line, in order.
runs() {
  ran | cut -d' ' -f3-
}

not_merged() {
  no_merge_call
  assert_equal "$(merged_events)" ""
}

# A further commit on the PR's branch, the PR's head then, with Daniel's word on it: new_head
new_head() {
  local primary=$HOME/projects/proj
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" commit -q --allow-empty -m "fix: one more"
  moved_head
  worded "$head"
}

# PR #5's head becomes the checked-out feat/T14-tooling's, pushed, and dev is checked out:
# moved_head
moved_head() {
  local primary=$HOME/projects/proj
  git -C "${primary:?}" push -q origin feat/T14-tooling
  head=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" checkout -q dev
  pr_field ".headRefOid = \"$head\""
  jq --arg h "$head" '.[-1].sha = $h' "$gh_dir/commits.json" >"$gh_dir/commits.next"
  mv "$gh_dir/commits.next" "$gh_dir/commits.json"
}

# team-merge T14 in a process group of its own, in the background, its stderr in
# $BATS_TEST_TMPDIR/bg.err; sets bg to its pid once bin/check runs: in_background
in_background() {
  local tries=0
  check_does ': >"$gh_dir/started"' 'for ((i = 0; i < 1200; i++)); do [[ ! -e $gh_dir/go ]] || break; sleep 0.05; done'
  guard_sandbox || return 1
  set -m
  "${CODE_CHECKOUT:-$REPO_ROOT}/bin/team-merge" T14 >"$BATS_TEST_TMPDIR/bg.out" 2>"$BATS_TEST_TMPDIR/bg.err" 3>&- &
  bg=$!
  set +m
  until [[ -e $gh_dir/started ]] || ((++tries > 600)); do sleep 0.05; done
  [[ -e $gh_dir/started ]] || { cat "$BATS_TEST_TMPDIR/bg.err" >&2 && return 1; }
}

@test "a second run does not run a passed check again, and ticks a box whose tick failed" {
  with_checks "bin/check one" "bin/check two"
  check_does '[[ $1 != two ]] || exit 1'
  echo "nope" >"$gh_dir/edit.error"
  run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "team-merge: PR #5's check box \`bin/check one\` passed on ${head:0:7}, but cannot be ticked (gh: nope); a later run ticks it if the PR is still unmerged"
  assert_contains "$(pr_body)" '- [ ] check: `bin/check one`'
  rm "$gh_dir/edit.error" "$gh_dir/check.extra"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(runs)" $'one\ntwo\ntwo'
  assert_contains "$(pr_body)" '- [x] check: `bin/check one`'
  assert_contains "$(pr_body)" '- [x] check: `bin/check two`'
  assert_equal "$(check_events | jq -r '"\(.command) \(.exit)"')" $'bin/check one 0\nbin/check two 1\nbin/check two 0'
}

@test "a tick that fails is said and the merge goes on" {
  with_checks "bin/check one"
  echo "nope" >"$gh_dir/edit.error"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "passed on ${head:0:7}, but cannot be ticked (gh: nope)"
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "a tick is not sent for a body the content scan refuses" {
  with_checks "bin/check one"
  # Built here, so the file holds no token-shaped text.
  local token
  token=ghp_$(printf 'a%.0s' {1..36})
  BODY="$(pr_body)
$token" pr_field '.body = env.BODY'
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "passed on ${head:0:7}, but cannot be ticked (Blocked: the post holds what looks like a secret"
  assert_contains "$(pr_body)" '- [ ] check: `bin/check one`'
}

@test "a new head runs a passed check again" {
  with_checks "bin/check one" "bin/check two"
  check_does '[[ $1 != two ]] || exit 1'
  run_bin -1 --separate-stderr team-merge T14
  local first=$head
  new_head
  body "$(box "bin/check one")" "$(box "bin/check two")"
  reviewed "bin/check one" "bin/check two"
  rm "$gh_dir/check.extra"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(ran | cut -d' ' -f2-)" "$first one"$'\n'"$first two"$'\n'"$head one"$'\n'"$head two"
}

@test "a check that fails merges nothing, runs no later one, and shows the log, its failure lines and its last lines" {
  with_checks "bin/check one" "bin/check two"
  check_does 'echo "--- FAIL: TestKept (0.00s)"' 'seq 30' 'mkdir -p ro "$TMPDIR/cache"; : >ro/f; : >"$TMPDIR/cache/f"; chmod a-w ro "$TMPDIR/cache"' 'exit 3'
  run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "team-merge: T14 cannot merge PR #5, so nothing changed:
  PR #5's pre-merge check \`bin/check one\` failed at ${head:0:7} (exit 3); its whole log: ~/.cache/agent-team/pre-merge/T14/$head/1-bin-check-one.log
    its earlier lines that name a failure:
      --- FAIL: TestKept (0.00s)
    its last lines:
      "
  assert_contains "$stderr" "      30"
  assert_equal "$(runs)" one
  assert_equal "$(check_events | jq -r .exit)" 3
  assert_contains "$(<"$(check_log 1 bin-check-one)")" "--- FAIL: TestKept"
  assert_equal "$(stat -c %a "$(check_log 1 bin-check-one)")" 600
  # The check's checkout is gone, what it made read-only with it.
  assert_equal "$(proj_worktrees)" "$HOME/projects/proj"
  [[ ! -e $(ran | cut -d' ' -f1) && $stderr != *"could not remove"* ]]
}

@test "a check that runs past TEAM_MERGE_CHECK_SECONDS is stopped and logged with exit 124" {
  with_checks "bin/check one"
  check_does 'sleep 30'
  TEAM_MERGE_CHECK_SECONDS=1 run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "failed at ${head:0:7} (exit 124)"
  assert_equal "$(check_events | jq -r .exit)" 124
}

@test "logs over 30 days old are removed" {
  with_checks "bin/check one"
  local old=$HOME/.cache/agent-team/pre-merge/T9/abc/1-x.log
  mkdir -p "${old%/*}"
  : >"$old"
  touch -d '40 days ago' "$old"
  run_bin -0 --separate-stderr team-merge T14
  [[ ! -e $old && ! -e ${old%/*} ]]
}

# The refusal of a box the review of the head did not list: unlisted <command>
unlisted() {
  echo "PR #5's check box \`$1\` was not passed by the review of its head ${head:0:7}: a rereview or a verify that lists it in \`checks\` covers it"
}

@test "a box the head's review did not list refuses the merge and runs nothing" {
  real_head
  body "$(box "bin/check one")" "$(box "bin/check two")"
  reviewed "bin/check two"
  refused "$(unlisted "bin/check one")"
  [[ $stderr != *"$(unlisted "bin/check two")"* ]]
  assert_equal "$(ran)" ""
}

@test "a review of an older head listing the command covers nothing" {
  real_head
  body "$(box "bin/check one")"
  listing "$(git -C "${HOME:?}/projects/proj" rev-parse dev)" pass "bin/check one"
  refused "$(unlisted "bin/check one")"
  reviewed
  refused "$(unlisted "bin/check one")"
  assert_equal "$(ran)" ""
}

@test "a findings review of the head lists nothing that runs" {
  real_head
  body "$(box "bin/check one")"
  reviewed "bin/check one"
  listing "$head" findings "bin/check one"
  refused "$(unlisted "bin/check one")"
  assert_equal "$(ran)" ""
}

@test "a head team-catch-up made stands on the review of the head it was made from" {
  with_checks "bin/check one"
  local primary=$HOME/projects/proj from=$head
  git -C "${primary:?}" commit -q --allow-empty -m "feat: another task on dev"
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" merge -q --no-ff -m "Merge origin/dev" dev
  moved_head
  caught_up "$from" "$head"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(ran | cut -d' ' -f2-)" "$head one"
}

@test "a command of another form refuses, naming the form, and runs nothing" {
  local bad=('bin/check "a b"' 'bin/check >out' 'bin/check; true' 'bin/check $HOME' 'bin/check  two' 'X=1 bin/check'
    '/bin/true' '-x' 'bin/../bin/check' 'notes' 'dir' 'missing.sh' '')
  local command lines=() reasons=()
  real_head
  for command in "${bad[@]}"; do
    lines+=("$(box "$command")")
    reasons+=("PR #5's check box \`$command\` is not a command team-merge runs: plain words, the first an executable file of the PR's tree; write it so, or as a step Daniel ticks")
  done
  body "${lines[@]}"
  reviewed "${bad[@]}"
  refused "${reasons[@]}"
  assert_equal "$(ran)" ""
}

@test "a command's words reach the file of the head's tree as they are, one without a slash included" {
  with_checks "check.sh a:b=c,@+%?&#~- ./x" "./bin/check two"
  # A check.sh on PATH is never run in its place.
  stub_command check.sh
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(runs)" $'a:b=c,@+%?&#~- ./x\ntwo'
  assert_equal "$(stub_calls check.sh)" ""
}

@test "a ticked box runs too, the ledger alone saying a check passed, and a box above the section never runs" {
  real_head
  BODY=$'- [ ] check: `bin/check above`\n\n## Before the merge word\n\n- [X] check: `bin/check one`' pr_field '.body = env.BODY'
  reviewed "bin/check one"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(runs)" one
}

@test "a plain open box still refuses, and no check runs" {
  real_head
  body "$(box "bin/check one")" "- [ ] check the UI by hand"
  reviewed "bin/check one"
  refused "PR #5's body has steps before the merge word not done: - [ ] check the UI by hand; when each is done, tick it in the body and run team-merge again"
  assert_equal "$(ran)" ""
}

@test "a PR with no check box merges as before, with no check's lock or log" {
  real_head
  body "- [x] looked at by hand"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
  assert_equal "$(check_events)" ""
  [[ ! -e $HOME/.local/state/agent-team/merge/checks && ! -e $HOME/.cache/agent-team/pre-merge ]]
}

@test "a check runs on no head whose word is missing" {
  with_checks "bin/check one"
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "no merge-approved event for $URL: Daniel's word is not recorded"
  assert_equal "$(ran)" ""
}

@test "an untracked file of the task's worktree is not seen by the check" {
  with_checks "bin/check one"
  git -C "${HOME:?}/projects/proj" worktree add -q "$BATS_TEST_TMPDIR/task-wt" feat/T14-tooling
  : >"$BATS_TEST_TMPDIR/task-wt/built"
  : >"$HOME/projects/proj/built"
  check_does '[[ ! -e built && -z $(git status --porcelain --ignored | grep -v "^ M") ]] || exit 9'
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(check_events | jq -r .exit)" 0
}

@test "a head that moves while a check runs refuses, the run logged and no box ticked" {
  with_checks "bin/check one"
  check_does 'jq ".headRefOid = \"0000000000000000000000000000000000000000\"" "$gh_dir/pr.json" >"$gh_dir/moved" && mv "$gh_dir/moved" "$gh_dir/pr.json"'
  run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "  the PR's head moved while the check \`bin/check one\` ran; run team-merge T14 again"
  assert_equal "$(check_events | jq -r .exit)" 0
  assert_contains "$(pr_body)" '- [ ] check: `bin/check one`'
  # A passed check keeps no log, whatever refuses after it.
  [[ ! -e $(check_log 1 bin-check-one) ]]
}

@test "a findings review of the head logged while a check runs refuses, the pass standing" {
  with_checks "bin/check one"
  check_does "jq -cn '{ts: \"2026-10-22T04:00:00Z\", task: \"T14\", event: \"review\", verdict: \"findings\", head: \"$head\"}' >>'$TEAM_HOME/ledger.jsonl'"
  run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "  a review of ${head:0:7} logged while the checks ran no longer passes them; run team-merge T14 again"
  assert_equal "$(check_events | jq -r .exit)" 0
}

@test "a default word withdrawn while a check runs merges nothing, the pass standing" {
  with_checks "bin/check one"
  default_word
  reviewed "bin/check one"
  check_does "jq -cn '{ts: \"2026-10-22T04:00:00Z\", task: \"T14\", event: \"merge-default-withdrawn\", scope: \"task\", message: \"1562676874444800000\", channel: \"1563\"}' >>'$TEAM_HOME/ledger.jsonl'"
  run_bin -1 --separate-stderr team-merge T14
  not_merged
  assert_contains "$stderr" "the default word was withdrawn for T14 at 2026-10-22T04:00:00Z in Discord message 1562676874444800000, and not given back since"
  assert_equal "$(check_events | jq -r .exit)" 0
}

@test "a check's directory that cannot be removed is named, the check logged and the PR merged" {
  with_checks "bin/check one"
  fails_on_call rm no-path-yet
  # The check keeps git from removing its checkout, and has rm fail on it from here.
  check_does 'echo "$PWD" >"$STUB_FIXTURES/rm.fail-on"' 'rm .git'
  run_bin -0 --separate-stderr team-merge T14
  local checkout
  checkout=$(ran | cut -d' ' -f1)
  assert_equal "$(check_events | jq -r .exit)" 0
  assert_contains "$(pr_body)" '- [x] check: `bin/check one` shows it passes'
  assert_equal "$(merged_events | jq -r .head)" "$head"
  assert_contains "$stderr" "team-merge: could not remove $checkout"
}

# bin/check writes its environment's facts to $GH_DIR/env and its variables' names to $GH_DIR/names,
# with team-merge run holding a variable of its own and a global git credential.helper: record_env
record_env() {
  git config --global credential.helper store
  export TEAM_TEST_MARK=owner
  check_does '{ echo "home=$HOME"; echo "mark=${TEAM_TEST_MARK-unset}"; echo "helper=$(git config --get-all credential.helper || echo none)"
    echo "ssh=${GIT_SSH_COMMAND-unset}"; echo "claude=${CLAUDE_CONFIG_DIR-unset}"; echo "cargo=${CARGO_HOME-unset}"
    echo "rustup=${RUSTUP_HOME-unset}"; echo "tmp=$TMPDIR"; echo "config=${XDG_CONFIG_HOME-unset}"; } >"$gh_dir/env"' \
    'env | cut -d= -f1 | sort >"$gh_dir/names"'
}

# The value of <name> in $GH_DIR/env: seen <name>
seen() {
  sed -n "s/^$1=//p" "$gh_dir/env"
}

@test "under Daniel's per-head word a check sees the owner's home and variables, its TMPDIR fresh" {
  with_checks "bin/check one"
  record_env
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(seen home)" "$HOME"
  assert_equal "$(seen mark)" owner
  assert_equal "$(seen helper)" store
  [[ $(seen tmp) != "${TMPDIR:-/tmp}" && ! -e $(seen tmp) ]]
}

@test "under the default word a check sees a cleaned environment with a fresh home" {
  with_checks "bin/check one"
  default_word
  reviewed "bin/check one"
  record_env
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
  local fresh
  fresh=$(seen home)
  [[ $fresh != "$HOME" && ! -e $fresh && ! -e $(seen tmp) ]]
  assert_equal "$(seen mark)" unset
  assert_equal "$(seen helper)" none
  assert_equal "$(seen ssh)" false
  assert_equal "$(seen claude)" "$fresh/.claude"
  assert_equal "$(seen cargo)" "$fresh/.cargo"
  assert_equal "$(seen config)" "$fresh/.config"
  assert_equal "$(seen rustup)" "$HOME/.rustup"
  assert_equal "$(grep -vxE 'PATH|LANG|USER|TMPDIR|HOME|XDG_(CONFIG|CACHE|DATA|STATE)_HOME|GIT_CONFIG_(NOSYSTEM|GLOBAL)|GIT_TERMINAL_PROMPT|GIT_SSH_COMMAND|CLAUDE_CONFIG_DIR|RUSTUP_HOME|CARGO_HOME|PWD|SHLVL|_' "$gh_dir/names")" ""
}

@test "on a carried word a check sees the cleaned environment, and its failure asks for the per-head word on that head" {
  real_head
  approved=$head
  as_project agent-team
  app_on
  passed "$approved"
  own_commit src/fix.py
  body "$(box "bin/check one")"
  reviewed "bin/check one"
  record_env
  echo 1 >"$gh_dir/check.status"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "its check ran in the cleaned environment, since ${head:0:7} is not the head Daniel's word named"
  assert_contains "$stderr" "ask Daniel for the per-head word on ${head:0:7} with team ask in the task's thread, naming $URL"
  [[ $(seen home) != "$HOME" ]]
  assert_equal "$(seen mark)" unset
  assert_equal "$(seen helper)" none
  # Daniel's word on that head gives the next run the owner's environment.
  event T14 merge-approved "{url: \"$URL\", message: \"1562661774950400000\", head: \"$head\"}"
  rm "$gh_dir/check.status"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(seen home)" "$HOME"
  assert_equal "$(seen mark)" owner
}

# dev moves on and is merged into the PR's branch, clean, the PR's head then: merged_base
merged_base() {
  local primary=$HOME/projects/proj
  git -C "${primary:?}" commit -q --allow-empty -m "chore: base moves"
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" merge -q --no-ff -m "merge dev" dev
  git -C "${primary:?}" push -q origin feat/T14-tooling
  head=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" checkout -q dev
  green_pr
}

@test "a per-head word keeps the owner's environment on a head that adds a clean merge of the base alone" {
  real_head
  merged_base
  body "$(box "bin/check one")"
  reviewed "bin/check one"
  record_env
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(seen home)" "$HOME"
  assert_equal "$(seen mark)" owner
}

@test "a second run while a check runs exits 75, naming the first run's pid, and runs nothing" {
  with_checks "bin/check one"
  in_background
  run_bin -75 --separate-stderr team-merge T14
  assert_equal "$stderr" "team-merge is already running T14's pre-merge checks (pid $bg); run it again once that run ends"
  : >"$gh_dir/go"
  wait "$bg"
  assert_equal "$(runs)" one
}

@test "a run killed while a check runs leaves no checkout and logs nothing, and the next runs it" {
  with_checks "bin/check one"
  in_background
  kill -TERM -- "-$bg"
  wait "$bg" || true
  assert_equal "$(proj_worktrees)" "$HOME/projects/proj"
  assert_equal "$(check_events)" ""
  not_merged
  rm "$gh_dir/check.extra"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(runs)" $'one\none'
}

@test "with the heavy-run lock held a check ends the run in exit 75 and logs nothing" {
  with_checks "bin/check one"
  mkdir -p "$HOME/.local/state/agent-team"
  exec {held}<>"$HOME/.local/state/agent-team/heavy.lock"
  echo "first (pid 1) since 2026-10-25 10:00:00 +0000" >"$HOME/.local/state/agent-team/heavy.lock"
  flock -x "$held"
  TEAM_HEAVY_WAIT_MINUTES=0 run_bin -75 --separate-stderr team-merge T14
  exec {held}<&-
  assert_contains "$stderr" "the heavy-run lock is held by first (pid 1)"
  assert_equal "$(ran)$(check_events)" ""
  not_merged
}

@test "a check that itself exits 75 is a failure, logged" {
  with_checks "bin/check one"
  check_does 'exit 75'
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(check_events | jq -r .exit)" 75
}

@test "--holds refuses a listed check that has not passed and runs none, and holds once it has" {
  with_checks "bin/check one"
  run_bin -1 --separate-stderr team-merge T14 --holds "$head"
  assert_contains "$stderr" "PR #5's check box \`bin/check one\` has not passed on the head ${head:0:7}"
  assert_equal "$(ran)" ""
  event T14 pre-merge-check "{url: \"$URL\", head: \"$head\", command: \"bin/check one\", exit: 0}"
  run_bin -0 --separate-stderr team-merge T14 --holds "$head"
  assert_equal "$(ran)" ""
}

@test "on a base with a merge queue the checks run before the PR is enqueued" {
  with_checks "bin/check one"
  with_queue
  check_does "[[ ! -e \$gh_dir/land.calls ]] && ! grep -q '\"event\":\"queued\"' '$TEAM_HOME/ledger.jsonl' || exit 9"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(check_events | jq -r .exit)" 0
  assert_equal "$(wc -l <"$gh_dir/land.calls")" 1
}

@test "a PR the queue landed runs no check" {
  with_checks "bin/check one"
  with_queue
  event T14 queued "{url: \"$URL\", head: \"$head\", project: \"proj\"}"
  in_queue merged
  pr_field '.state = "MERGED" | .mergeCommit = {oid: env.MERGE_SHA}'
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(ran)$(check_events)" ""
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "a head that cannot be fetched refuses with git's reason and runs nothing" {
  with_checks "bin/check one"
  git -C "${HOME:?}/projects/proj" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  refused "the head ${head:0:7} cannot be fetched into $HOME/projects/proj for the pre-merge checks: fatal: "
  assert_equal "$(ran)" ""
}

@test "a checkout that cannot be made refuses with git's reason and runs nothing" {
  with_checks "bin/check one"
  : >"$HOME/projects/proj/.git/worktrees"
  refused "PR #5's pre-merge check \`bin/check one\` was not run: its checkout of ${head:0:7} cannot be made: fatal: "
  assert_equal "$(ran)" ""
}
