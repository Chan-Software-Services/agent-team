#!/usr/bin/env bats
# hooks/git/pre-commit and pre-merge-commit: with core.hooksPath set to bin/hooks/git, the code
# repository changes only through pull requests and never takes records: every commit on dev or
# main is refused, and on any other branch a commit that adds or changes a records path
# (bin/lib/records). They refuse a secret-shaped line where gitleaks is on PATH, a staged doc that
# team check refuses, and staged tests that tests/guard-paths --check, tests/bound-kills,
# tests/bare-negations, tests/bounded-waits or tests/test-executables --staged refuses (the doc's
# rules are team check's own, so a stub team stands for it but in one test), and a commit that
# stages Rust or the comment checker's settings, where comment-check check and cargo fmt --all
# --check are on PATH and fail. And they refuse what comment-check width --staged refuses, by a
# comment-check of the version tools.lock pins, which a stub stands for in every test. They refuse,
# too, a staged LAYOUT.md whose Layout section breaks the form tests/layout-lines holds it to.
# tests/pre-push.bats covers the commits that skip these hooks.

# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
load helpers/common

setup() {
  sandbox
  comment_check_stub
  repo=$(make_repo home dev)
  git -C "${repo:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/git"
}

# Write and stage each path, under the repo: stage <path>...
stage() {
  local path
  for path; do
    mkdir -p "$(dirname "$repo/$path")"
    echo "$path $RANDOM" >>"$repo/$path"
    git -C "${repo:?}" add -- "$path"
  done
}

# Commit what is staged, with bats' run: commit <status> [git commit options...]
commit() {
  run "$1" --separate-stderr git -C "${repo:?}" commit -q -m "chore: test" "${@:2}"
}

# Refused for the records named, one per line: assert_records <path>...
assert_records() {
  assert_equal "$stderr" "pre-commit: refused: records (ledger.jsonl, level.jsonl, drills.jsonl, sessions.jsonl, waiting.md, waiting.json, manual-steps.md, preferences.md, \
assistant/, projects.toml, models.toml, zone.json, tasks/, projects/, memory/, machine/, usage/, proposals/, consults/) live in the team home, never in the code \
repository; unstage them (git restore --staged -- <path>):$(printf '\n  %s' "$@")"
}

@test "on dev, every commit is refused, code or records, naming the way dev changes" {
  local head
  head=$(git -C "${repo:?}" rev-parse HEAD)
  stage bin/team-open
  commit -1
  assert_equal "$stderr" "pre-commit: refused: nothing is committed on dev, which changes only \
through a pull request; commit on a task branch and open a PR to dev"
  stage tasks/T1/plan.md
  commit -1 -- tasks/T1/plan.md
  assert_contains "$stderr" "nothing is committed on dev"
  assert_equal "$(git -C "${repo:?}" rev-parse HEAD)" "$head"
}

@test "on main, every commit is refused, records too" {
  git -C "${repo:?}" checkout -q -b main
  stage tasks/T1/plan.md
  commit -1
  assert_equal "$stderr" "pre-commit: refused: nothing is committed on main; a release reaches it \
by fast-forward from dev"
}

@test "on any other branch, and on a detached HEAD, code commits freely" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage bin/team-open coordinator.settings.json "a dir/with space.md"
  commit -0
  assert_equal "$stderr" ""
  git -C "${repo:?}" checkout -q --detach
  stage bin/team-close
  commit -0
}

@test "on any branch, a commit that adds or changes a record is refused, naming each record" {
  local head
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  head=$(git -C "${repo:?}" rev-parse HEAD)
  stage bin/team-open ledger.jsonl level.jsonl manual-steps.md preferences.md projects.toml tasks/T1/plan.md \
    projects/shop/backlog.md "memory/agent-team/a note.md" machine/claude/settings.json proposals/a.md
  commit -1
  assert_records ledger.jsonl level.jsonl machine/claude/settings.json manual-steps.md "memory/agent-team/a note.md" \
    preferences.md projects.toml projects/shop/backlog.md proposals/a.md tasks/T1/plan.md
  assert_equal "$(git -C "${repo:?}" rev-parse HEAD)" "$head"
  # A detached HEAD too.
  git -C "${repo:?}" checkout -q --detach
  commit -1
  assert_contains "$stderr" "pre-commit: refused: records ("
}

@test "a commit is judged by what it commits: by pathspec, and a record deleted or renamed away goes through" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage bin/team-open tasks/T1/plan.md
  commit -0 -- bin/team-open
  assert_equal "$(git -C "${repo:?}" diff --cached --name-only)" "tasks/T1/plan.md"
  commit -1
  assert_records tasks/T1/plan.md
  git -C "${repo:?}" restore --staged -- tasks/T1/plan.md
  # A record already in the tree, from before the split, may leave it.
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: old records" --allow-empty
  stage ledger.jsonl projects.toml
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: old records"
  git -C "${repo:?}" rm -q ledger.jsonl
  mkdir "$repo/sops"
  git -C "${repo:?}" mv projects.toml sops/projects.md
  commit -0
  # A code path renamed into the records is refused by its new name.
  git -C "${repo:?}" mv sops/projects.md tasks/projects.md
  commit -1
  assert_records tasks/projects.md
}

@test "a merge commit on a task branch is judged by the records it brings in; on dev and main it is refused" {
  git -C "${repo:?}" checkout -q -b feat/T1-records
  stage tasks/T1/plan.md
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: records"
  git -C "${repo:?}" checkout -q -b feat/T1-code dev
  stage bin/team-open
  commit -0
  git -C "${repo:?}" checkout -q -b feat/T1-work dev
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff -m "Merge feat/T1-records" feat/T1-records
  assert_equal "${stderr%$'\n'Not committing merge*}" "pre-merge-commit: refused: records (ledger.jsonl, level.jsonl, drills.jsonl, sessions.jsonl, waiting.md, waiting.json, manual-steps.md, preferences.md, \
assistant/, projects.toml, models.toml, zone.json, tasks/, projects/, memory/, machine/, usage/, proposals/, consults/) live in the team home, never in the code \
repository; unstage them (git restore --staged -- <path>):
  tasks/T1/plan.md"
  git -C "${repo:?}" merge --abort
  run -0 git -C "${repo:?}" merge -q --no-ff -m "Merge feat/T1-code" feat/T1-code
  git -C "${repo:?}" checkout -q dev
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff -m "Merge feat/T1-code" feat/T1-code
  assert_equal "${stderr%$'\n'Not committing merge*}" "pre-merge-commit: refused: nothing is committed on dev, which changes \
only through a pull request; commit on a task branch and open a PR to dev, or, to bring in \
origin/dev, fast-forward to it (git pull --ff-only)"
  git -C "${repo:?}" merge --abort
  git -C "${repo:?}" checkout -q -b main feat/T1-code
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff -m "Merge dev" feat/T1-work
  assert_contains "$stderr" "pre-merge-commit: refused: nothing is committed on main"
}

@test "a conflicted merge on dev, committed through pre-commit, gets the merge's advice too" {
  git -C "${repo:?}" checkout -q -b feat/T1-code
  stage bin/team-open sops/plan.md
  commit -0
  git -C "${repo:?}" checkout -q dev
  stage sops/plan.md
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: on dev"
  run -1 git -C "${repo:?}" merge -q feat/T1-code
  echo merged >"$repo/sops/plan.md"
  git -C "${repo:?}" add sops/plan.md
  run -1 --separate-stderr git -C "${repo:?}" commit -q --no-edit
  assert_equal "$stderr" "pre-commit: refused: nothing is committed on dev, which changes only \
through a pull request; commit on a task branch and open a PR to dev, or, to bring in origin/dev, \
fast-forward to it (git pull --ff-only)"
}

@test "the documented setup, a relative hooks path, holds in every worktree with its own checkout's hooks" {
  local wt=$HOME/projects/home-wt
  git -C "${repo:?}" config --unset core.hooksPath
  cp -R "$REPO_ROOT/bin" "$repo/bin"
  git -C "${repo:?}" add bin
  commit -0
  git -C "${repo:?}" branch main
  git -C "${repo:?}" config core.hooksPath bin/hooks/git
  stage bin/team-open
  commit -1
  assert_contains "$stderr" "nothing is committed on dev"
  git -C "${repo:?}" worktree add -q "$wt" main
  echo x >"$wt/tasks.md"
  git -C "${wt:?}" add tasks.md
  run -1 --separate-stderr git -C "${wt:?}" commit -q -m "chore: test"
  assert_contains "$stderr" "nothing is committed on main"
  git -C "${wt:?}" switch -q -c feat/T1-x
  mkdir "$wt/tasks"
  echo x >"$wt/tasks/plan.md"
  git -C "${wt:?}" add tasks
  run -1 --separate-stderr git -C "${wt:?}" commit -q -m "chore: test"
  assert_contains "$stderr" $'\n  tasks/plan.md'
}

@test "with no team home named, the hooks still guard the code" {
  unset TEAM_HOME
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage bin/team-open
  commit -0
  stage tasks/T1/plan.md
  commit -1
  assert_records tasks/T1/plan.md
  git -C "${repo:?}" checkout -q dev
  commit -1
  assert_contains "$stderr" "nothing is committed on dev"
}

# Stage a file holding a GitHub-token-shaped line, built here from parts at run time so no
# committed file holds one: stage_token <path>
stage_token() {
  mkdir -p "$(dirname "$repo/$1")"
  echo "token = $(secret_for github-token)" >"$repo/$1"
  git -C "${repo:?}" add -- "$1"
}

@test "with gitleaks on PATH, the hook runs it on the staged change and refuses on its finding" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stub_command gitleaks
  stub_reply gitleaks "Finding: token = REDACTED" 3
  stage bin/team-open
  mkdir "$repo/sub"
  run -1 --separate-stderr git -C "${repo:?}/sub" commit -q -m "chore: test"
  assert_equal "$stderr" "Finding: token = REDACTED
pre-commit: refused: the staged change holds a secret-shaped line, which CI's data job refuses in every \
commit of a PR; build the fixture from parts at run time (as fixture addresses use the fixture domains), \
then stage it again"
  assert_equal "$(stub_calls gitleaks)" '["git","--pre-commit","--staged","--no-banner","--verbose","--exit-code","3","--redact=100","."]'
  # A gitleaks that stops with another status is no verdict on the change, and says so: its own
  # fatal errors exit 1, which is no finding.
  stub_reply gitleaks "boom" 126
  commit -1
  assert_equal "$stderr" "boom
pre-commit: refused: gitleaks stopped with status 126 before judging the staged change"
  stub_reply gitleaks "unknown command" 1
  commit -1
  assert_equal "$stderr" "unknown command
pre-commit: refused: gitleaks stopped with status 1 before judging the staged change"
  stub_reply gitleaks "" 0
  commit -0
}

@test "a staged token-shaped line is refused with the real gitleaks, and a plain change commits" {
  needs_command gitleaks "the case runs the real one on a staged token"
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_token config.txt
  commit -1
  assert_contains "$stderr" "pre-commit: refused: the staged change holds a secret-shaped line, which CI's data job refuses"
  assert_contains "$stderr" "build the fixture from parts at run time"
  assert_contains "$stderr" "config.txt"
  assert_contains "$stderr" "REDACTED"
  [[ $stderr != *"$(secret_for github-token)"* ]]
  git -C "${repo:?}" restore --staged -- config.txt
  stage bin/team-open
  commit -0
}

@test "with no gitleaks on PATH, a token-shaped line commits, as on a machine without it" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_token config.txt
  without_command gitleaks
  run -127 gitleaks
  commit -0
  assert_equal "$stderr" ""
}

@test "a merge commit that stops for nothing meets the gitleaks check too" {
  stub_command gitleaks
  stub_reply gitleaks "Finding: token = REDACTED" 3
  git -C "${repo:?}" checkout -q -b feat/T1-a
  stage bin/team-open
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: a"
  git -C "${repo:?}" checkout -q -b feat/T1-b dev
  stage bin/team-close
  git -C "${repo:?}" -c core.hooksPath= commit -q -m "chore: b"
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff -m "Merge feat/T1-a" feat/T1-a
  assert_contains "$stderr" "pre-merge-commit: refused: the staged change holds a secret-shaped line"
}

# Stage a file under the repo holding what stdin gives: stage_text <path>
stage_text() {
  mkdir -p "$(dirname "$repo/$1")"
  cat >"$repo/$1"
  git -C "${repo:?}" add -- "$1"
}

# What each of the tests' static checks refuses with, ahead of its own lines.
UNGUARDED="refused: a test hands git or rm -r a path variable that may be empty; tests/guard-paths <file> rewrites it:"
UNBOUND="refused: a test may kill a process it did not start:"
UNNEGATED="refused: a test has a ! command errexit ignores:"
UNBOUNDED="refused: a test's polling loop has no deadline:"
OWN_EXECUTABLE="refused: a test makes an executable of its own:"
EXECUTABLE_FIX='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
WAIT_FIX='a until loop that sleeps has no deadline, so a wait that never ends hangs until the test'"'"'s time limit (none in a bats run by hand); wait with wait_for_condition (tests/helpers/common.bash), which bounds the wait and fails naming what it waited for, or, where the loop cannot call it, bound it, as "until <cond> || ((++tries > <n>)); do sleep <s>; done", and fail after it naming what it waited for'
NEGATION_FIX='errexit ignores a ! command whose status nothing reads, so the test cannot fail on it; write "! <cmd> || return 1" (saying on stderr what failed), "run ! <cmd>", or make it the block'"'"'s last command'

@test "a staged test that hands git an unguarded path variable is refused by file and line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bats <<'EOF'
look() {
  git -C "$dir" status
}
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $UNGUARDED
  tests/a.bats:2:   git -C \"\$dir\" status"
}

@test "a staged test with an unbound pkill is refused by file and line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/helpers/stop.bash <<'EOF'
stop() {
  pkill -f server
}
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $UNBOUND
  tests/helpers/stop.bash:2: pkill -f server: bound by neither its owner (-u or -U) nor the test's own temporary directory (\$BATS_TEST_TMPDIR or \$BATS_FILE_TMPDIR in a word of its pipeline), and its pids may reach the kill at tests/helpers/stop.bash:2"
}

@test "a staged test with a ! command errexit ignores is refused by file and line, and one that reads it commits" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bats <<'EOF'
asserts_nothing() {
  ! grep -q x file
  true
}
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $UNNEGATED
  tests/a.bats:2: ! grep -q: $NEGATION_FIX"
  stage_text tests/a.bats <<'EOF'
asserts() {
  ! grep -q x file || return 1
  if ! grep -q y file; then :; fi
  run ! grep -q z file
  ! grep -q w file
}
EOF
  commit -0
}

@test "a staged test with a polling loop that has no deadline is refused by file and line, and one that waits with wait_for_condition or bounds its own loop commits" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bats <<'EOF'
waits() {
  until [[ -e "$1" ]]; do sleep 0.1; done
}
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $UNBOUNDED
  tests/a.bats:2: $WAIT_FIX"
  stage_text tests/a.bats <<'EOF'
waits() {
  wait_for_condition 30 "$1 to appear" test -e "$1"
}
bounds_its_own() {
  local tries=0
  until [[ -e "$1" ]] || ((++tries > 300)); do sleep 0.1; done
  [[ -e "$1" ]] || { echo "$1 never appeared" >&2; return 1; }
}
EOF
  commit -0
}

@test "a staged test that makes an executable of its own is refused by file and line, and a moved or renamed one commits" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bats <<'EOF'
helper() {
  chmod +x "$stub"
}
EOF
  git -C "${repo:?}" commit -q --no-verify -m "chore: an old executable"
  # A new line that makes one is refused, as the index holds it and not the working tree.
  stage_text tests/b.bats <<'EOF'
make() {
  chmod +x "$stub"
}
EOF
  echo changed >>"$repo/tests/b.bats"
  commit -1
  assert_equal "$stderr" "pre-commit: $OWN_EXECUTABLE
  tests/b.bats:2: chmod: $EXECUTABLE_FIX"
  # The same function moved to another file, its name unchanged: a move, which commits.
  stage_text tests/a.bats <<'EOF'
true
EOF
  stage_text tests/b.bats <<'EOF'
helper() {
  chmod +x "$stub"
}
EOF
  commit -0
  # A renamed file adds no line.
  git -C "${repo:?}" mv tests/b.bats tests/c.bats
  commit -0
}

@test "a commit that breaks both rules is told of both at once" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
pkill -f server
EOF
  commit -1
  assert_contains "$stderr" "pre-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status
pre-commit: $UNBOUND
  tests/a.bash:2: pkill -f server: "
}

@test "a shell script under tests/ with no extension is checked too, each of its findings named" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/tidy <<'EOF'
#!/usr/bin/env bash
rm -rf "$out"
git -C "$dir" status
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $UNGUARDED
  tests/tidy:2: rm -rf \"\$out\"
  tests/tidy:3: git -C \"\$dir\" status"
}

@test "the staged content is what is judged, whatever the worktree holds" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
EOF
  printf 'git -C "${dir:?}" status\n' >"$repo/tests/a.bash"
  commit -1
  assert_equal "$stderr" "pre-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status"

  git -C "${repo:?}" add tests/a.bash
  printf 'git -C "$dir" status\n' >"$repo/tests/a.bash"
  commit -0
}

@test "a commit by pathspec is judged by the files it names" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
EOF
  stage notes.txt
  commit -0 -- notes.txt
  commit -1 -- tests/a.bash
  assert_equal "$stderr" "pre-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status"
}

@test "the same forms guarded and bound, and the same text where no test's shell runs it, commit" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bats <<'EOF'
look() {
  git -C "${dir:?}" status
  rm -rf "${out:?}"
}
stop() {
  pkill -u "$UID" -f "$BATS_TEST_TMPDIR/server"
}
quoted() {
  echo 'git -C "$dir" status; pkill -f server'
  cat >script <<'END'
git -C "$dir" status
pkill -f server
END
}
EOF
  # A planted fixture, vendored code and a file that is no shell script are not the checks' to read.
  local path
  for path in tests/fixtures/planted.sh tests/vendor/lib.sh tests/notes.md scripts/a.sh; do
    stage_text "$path" <<'EOF'
git -C "$dir" status
pkill -f server
EOF
  done
  commit -0
}

@test "a commit that touches no test commits over a bad one already there, and so does deleting it" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/old.bash <<'EOF'
git -C "$dir" status
EOF
  git -C "${repo:?}" commit -q --no-verify -m "chore: an old test"
  stage src/a.txt
  commit -0
  git -C "${repo:?}" rm -q tests/old.bash
  commit -0
}

@test "a checkout without the checks commits a test they would refuse" {
  git -C "${repo:?}" config --unset core.hooksPath
  cp -R "$REPO_ROOT/bin" "$repo/bin"
  git -C "${repo:?}" add bin
  git -C "${repo:?}" commit -q --no-verify -m "chore: the hooks"
  git -C "${repo:?}" config core.hooksPath bin/hooks/git
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
pkill -f server
EOF
  commit -0
}

@test "a merge commit that stops for nothing meets the tests' checks too" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage a.txt
  commit -0
  git -C "${repo:?}" checkout -q -b side dev
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
EOF
  git -C "${repo:?}" commit -q --no-verify -m "chore: side"
  git -C "${repo:?}" checkout -q feat/T1-thing
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff --no-edit side
  assert_contains "$stderr" "pre-merge-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status"
}

@test "a commit with no staged test makes no temporary file, whatever TMPDIR names" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage src/a.txt
  TMPDIR=$BATS_TEST_TMPDIR/no-such-dir commit -0
  assert_equal "$stderr" ""
}

@test "a staged test no check can read is refused by both, naming each stop and no finding" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  printf '\xff\xfe not utf-8\n' | stage_text tests/a.bash
  commit -1
  assert_contains "$stderr" $'\npre-commit: refused: guard-paths stopped with status 1 before judging the staged tests\n'
  assert_contains "$stderr" $'\npre-commit: refused: bound-kills stopped with status 1 before judging the staged tests'
  assert_contains "$stderr" $'\npre-commit: refused: bare-negations stopped with status 1 before judging the staged tests'
  assert_contains "$stderr" $'\npre-commit: refused: bounded-waits stopped with status 1 before judging the staged tests'
  [[ $stderr != *"$UNGUARDED"* && $stderr != *"$UNBOUND"* && $stderr != *"$UNNEGATED"* && $stderr != *"$UNBOUNDED"* ]]
}

@test "a staged test whose executables check stops is told so, with no finding" {
  local check
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  copy_bin "$repo/bin"
  mkdir "$repo/tests"
  for check in guard-paths bound-kills bare-negations bounded-waits; do
    ln -s "$REPO_ROOT/tests/$check" "$repo/tests/$check"
  done
  ln -s "$REPO_ROOT/tests/helpers" "$repo/tests/helpers"
  ln -s "$(shared test-executables-stops <<<$'#!/bin/sh\nexit 2')" "$repo/tests/test-executables"
  git -C "${repo:?}" config core.hooksPath bin/hooks/git
  stage_text tests/a.bash <<'EOF'
true
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: refused: test-executables stopped with status 2 before judging the staged tests"
}

@test "a staged dangling symlink under tests/ commits" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  mkdir "$repo/tests"
  ln -s nowhere "$repo/tests/link.sh"
  git -C "${repo:?}" add tests/link.sh
  commit -0
}

@test "a staged test whose path holds a space is refused by its whole path and line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text "tests/a b.bash" <<'EOT'
git -C "$dir" status
EOT
  commit -1
  assert_equal "$stderr" "pre-commit: $UNGUARDED
  tests/a b.bash:1: git -C \"\$dir\" status"
}

# A team of the test's own, as TEAM_CLI: it appends its arguments as a line to
# $BATS_TEST_TMPDIR/team-ran and prints what stdin gives, as team check's problems, then exits as
# <status> says: team_stub <status> <<<problems
team_stub() {
  local lines
  lines=$(cat)
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nprintf "%%s" %q\nexit %s\n' \
    "$BATS_TEST_TMPDIR/team-ran" "${lines:+$lines$'\n'}" "$1" >"$BATS_TEST_TMPDIR/team-stub"
  chmod +x "$BATS_TEST_TMPDIR/team-stub"
  export TEAM_CLI=$BATS_TEST_TMPDIR/team-stub
}

CHECK_REFUSAL="refused: team check finds a broken rule, which CI's tests/team-check.bats refuses too:"

@test "a staged doc that cites a task with no row of the decisions index is refused, by team check's line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  team_stub 1 <<<'docs/rust-core.md:7: doc.decisions-index: T802 is cited, but no row of the decisions index has it'
  stage docs/rust-core.md
  commit -1
  assert_equal "$stderr" "pre-commit: $CHECK_REFUSAL
  docs/rust-core.md:7: doc.decisions-index: T802 is cited, but no row of the decisions index has it"
  assert_equal "$(<"$BATS_TEST_TMPDIR/team-ran")" "check --root $(git -C "${repo:?}" rev-parse --show-toplevel)"
}

@test "team check's own refusal of a staged doc, through the real team, names the line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text docs/rust-core.md <<'EOF'
# Doc
[R:registry.nope] words
EOF
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  commit -1
  # The fixture repository holds no registry, so team check names every rule's missing home too.
  assert_contains "$stderr" "pre-commit: $CHECK_REFUSAL"
  assert_contains "$stderr" "  docs/rust-core.md:2: registry.nope: a citation names no rule of the registry"
}

@test "a staged doc that team check passes commits, and so does each other path its rules read" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  team_stub 0 </dev/null
  stage docs/rust-core.md
  commit -0
  assert_equal "$stderr" ""
  stage CONTEXT.md docs/adr/0001-a.md crates/team-model/rules/doc.toml
  commit -0
  assert_equal "$(grep -c . "$BATS_TEST_TMPDIR/team-ran")" 2
  # A deleted ADR is a change the doc's decisions may name.
  git -C "${repo:?}" rm -q docs/adr/0001-a.md
  commit -0
  assert_equal "$(grep -c . "$BATS_TEST_TMPDIR/team-ran")" 3
  # A merged edition of the guide, which guide.editions-kept reads.
  stage docs/guide/2026-01-01/index.html
  commit -0
  assert_equal "$(grep -c . "$BATS_TEST_TMPDIR/team-ran")" 4
}

@test "a commit that stages none of the paths team check's rules read does not run it" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  team_stub 1 <<<'docs/rust-core.md:1: doc.steps: refused'
  stage bin/team-open docs/other.md crates/team-model/Cargo.toml
  commit -0
  assert_equal "$stderr" ""
  [[ ! -e $BATS_TEST_TMPDIR/team-ran ]]
}

@test "with no team built and current, team check is skipped with a line on stderr and the commit goes through" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  unset TEAM_CLI
  git -C "${repo:?}" config --unset core.hooksPath
  cp -R "$REPO_ROOT/bin" "$repo/bin"
  git -C "${repo:?}" add bin
  git -C "${repo:?}" commit -q --no-verify -m "chore: the hooks"
  git -C "${repo:?}" config core.hooksPath bin/hooks/git
  stage docs/rust-core.md
  commit -0
  local skipped="skipped team check, which holds the rules of docs/rust-core.md and the guide's kept editions:"
  assert_contains "$stderr" "pre-commit: $skipped team is stale: target/release/team is not built"
  assert_contains "$stderr" "build it with cargo build --release --locked --bin team"
  # A TEAM_CLI that is no executable is no team either.
  export TEAM_CLI=$BATS_TEST_TMPDIR/no-team
  stage docs/rust-core.md
  commit -0
  assert_contains "$stderr" "$skipped TEAM_CLI names $BATS_TEST_TMPDIR/no-team, which is not an executable file"
}

@test "a team check that stops with another status is no verdict on the doc, and says so" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  team_stub 75 </dev/null
  stage docs/rust-core.md
  commit -1
  assert_equal "$stderr" "pre-commit: refused: team check stopped with status 75 before judging its rules"
}

@test "a refused doc and a refused test are both told, and a merge commit that stops for nothing meets team check too" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  team_stub 1 <<<'CONTEXT.md:3: doc.no-retired-name: a retired name'
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
EOF
  stage CONTEXT.md
  commit -1
  assert_contains "$stderr" "pre-commit: $CHECK_REFUSAL
  CONTEXT.md:3: doc.no-retired-name: a retired name"
  assert_contains "$stderr" "pre-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status"
  git -C "${repo:?}" reset -q
  git -C "${repo:?}" checkout -q -b side dev
  stage docs/adr/0002-b.md
  git -C "${repo:?}" commit -q --no-verify -m "chore: side"
  git -C "${repo:?}" checkout -q feat/T1-thing
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff --no-edit side
  assert_contains "$stderr" "pre-merge-commit: $CHECK_REFUSAL"
}

WIDTH_REFUSAL="refused: a comment line is over 100 characters or cut short mid-sentence; \
comment-check width --fix <file> rewraps it"
NO_WIDTH="skipped comment-check width, which holds the width of bin/ and tests/ comment lines:"

@test "a commit the comment checker's width refuses is refused by its findings, staging no test" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage bin/team-open
  local found="bin/team-open:3: 120 characters, over the 100 a comment line may hold; comment-check \
width --fix bin/team-open rewraps it"
  width_reply "$found
bin/team-open:9: cut short mid-sentence; rewrap it by hand" 1
  commit -1
  assert_equal "$stderr" "pre-commit: $WIDTH_REFUSAL:
  $found
  bin/team-open:9: cut short mid-sentence; rewrap it by hand"
  assert_equal "$(stub_calls comment-check)" '["--version"]
["width","--staged"]'
  width_reply "" 0
  commit -0
  assert_equal "$stderr" ""
}

@test "a refused width and a refused test are both told, and a merge commit meets the width too" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text tests/a.bash <<'EOF'
git -C "$dir" status
EOF
  width_reply "tests/a.bash:1: a finding" 1
  commit -1
  assert_contains "$stderr" "pre-commit: $WIDTH_REFUSAL:
  tests/a.bash:1: a finding"
  assert_contains "$stderr" "pre-commit: $UNGUARDED
  tests/a.bash:1: git -C \"\$dir\" status"
  git -C "${repo:?}" reset -q
  git -C "${repo:?}" checkout -q -b side dev
  stage bin/team-close
  git -C "${repo:?}" commit -q --no-verify -m "chore: side"
  git -C "${repo:?}" checkout -q feat/T1-thing
  run -1 --separate-stderr git -C "${repo:?}" merge -q --no-ff --no-edit side
  assert_contains "$stderr" "pre-merge-commit: $WIDTH_REFUSAL"
}

@test "a comment checker that stops before judging the staged files refuses the commit, and says so" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage bin/team-open
  width_reply "" 2
  commit -1
  assert_equal "$stderr" "pre-commit: refused: comment-check width stopped with status 2 before \
judging the staged files"
}

@test "with no comment-check of the pinned version on PATH, the width is skipped with a line on stderr and the commit goes through" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  local pinned
  pinned=$(comment_check_pin)
  comment_check_stub 0.1.0
  width_reply "a finding" 1
  stage bin/team-open
  commit -0
  assert_equal "$stderr" "pre-commit: $NO_WIDTH comment-check 0.1.0, not the pinned $pinned; \
team-doctor names the install"
  assert_equal "$(stub_calls comment-check)" '["--version"]'
  without_command comment-check
  stage bin/team-open
  commit -0
  assert_equal "$stderr" "pre-commit: $NO_WIDTH no comment-check on PATH, not the pinned $pinned; \
team-doctor names the install"
}

# The Rust tree's two checks: comment-check check and cargo fmt --all --check, each a stub that logs
# its call and answers as stub_reply says, unless a test installs the real ones.
rust_stubs() {
  stub_command cargo
  stub_reply cargo "" 0
}

# The comment checker's calls but the two the width's run makes on every commit.
check_calls() {
  stub_calls comment-check | grep -vxF -e '["--version"]' -e '["width","--staged"]' || true
}

RUST_REFUSAL="refused: comment-check check fails:"

@test "a commit that stages a Rust file runs both checks and passes with them" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  rust_stubs
  stage crates/a/src/lib.rs
  commit -0
  assert_equal "$stderr" ""
  assert_equal "$(check_calls)" '["check"]'
  assert_equal "$(stub_calls cargo)" '["fmt","--all","--check"]'
}

@test "a failing comment checker or cargo fmt refuses the commit with its lines, and both are told at once" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  rust_stubs
  stage crates/a/src/lib.rs
  stub_reply comment-check "crates/a/src/lib.rs: 3 comment lines, 0 allowed" 1
  commit -1
  assert_equal "$stderr" "pre-commit: $RUST_REFUSAL
  crates/a/src/lib.rs: 3 comment lines, 0 allowed"
  stub_reply comment-check "" 0
  stub_reply cargo "Diff in crates/a/src/lib.rs:1:" 1
  commit -1
  assert_equal "$stderr" "pre-commit: refused: cargo fmt --all --check fails:
  Diff in crates/a/src/lib.rs:1:"
  stub_reply comment-check "comments" 1
  commit -1
  assert_contains "$stderr" "pre-commit: $RUST_REFUSAL
  comments"
  assert_contains "$stderr" "pre-commit: refused: cargo fmt --all --check fails:"
  stub_reply comment-check "" 0
  stub_reply cargo "" 0
  commit -0
}

@test "the comment checker's own settings and a Rust file anywhere stage the checks; no other path does" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  rust_stubs
  stage bin/team-open docs/other.md crates/a/Cargo.toml src/rust.txt "a dir/lib.rs.md"
  commit -0
  assert_equal "$stderr" ""
  assert_equal "$(check_calls)$(stub_calls cargo)" ""
  stage comment-check.toml
  commit -0
  assert_equal "$(check_calls)" '["check"]'
  stage comment-check-baseline.json
  commit -0
  assert_equal "$(check_calls | wc -l)" 2
  stage "a dir/lib.rs"
  commit -0
  assert_equal "$(stub_calls cargo | wc -l)" 3
  # A deleted Rust file is no staged Rust.
  git -C "${repo:?}" rm -q "a dir/lib.rs"
  commit -0
  assert_equal "$(stub_calls cargo | wc -l)" 3
}

@test "with no comment-check or no cargo on PATH, that check is skipped with a line on stderr and the commit goes through" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  rust_stubs
  without_command comment-check
  stage crates/a/src/lib.rs
  commit -0
  assert_equal "$stderr" "pre-commit: $NO_WIDTH no comment-check on PATH, not the pinned $(comment_check_pin); team-doctor names the install
pre-commit: skipped comment-check check, which CI's rust job runs: no comment-check on PATH"
  assert_equal "$(stub_calls cargo)" '["fmt","--all","--check"]'
  stub_reply cargo "" 0
  without_command cargo
  stage crates/a/src/lib.rs
  commit -0
  assert_contains "$stderr" "pre-commit: skipped cargo fmt --all --check, which CI's rust job runs: no cargo on PATH"
}

@test "a staged Rust file sorting first among thousands of paths still runs both checks" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  rust_stubs
  local dir=$repo/bulk i
  mkdir -p "$dir"
  for i in $(seq 3000); do
    : >"$dir/a-path-of-more-than-forty-characters-number-$i"
  done
  : >"$repo/a.rs"
  git -C "${repo:?}" add -A -- bulk a.rs
  commit -0
  assert_equal "$stderr" ""
  assert_equal "$(check_calls)" '["check"]'
  assert_equal "$(stub_calls cargo)" '["fmt","--all","--check"]'
}

# The refusal of a staged LAYOUT.md whose Layout section breaks its form, ahead of its own lines.
LAYOUT_REFUSAL="refused: LAYOUT.md's Layout section holds one thing per line of at most 300 characters, alphabetical within each list, which CI's tests/repo.bats refuses too:"

@test "a staged LAYOUT.md with a line over 300 characters or a bullet out of order is refused by its line" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  local head long
  head=$(git -C "${repo:?}" rev-parse HEAD)
  long=$(printf 'x%.0s' {1..294})
  stage_text LAYOUT.md <<EOF
# Repo
## Layout

- \`b/\`: x
- \`c\`: $long
- \`a/\`: x
EOF
  commit -1
  assert_equal "$stderr" "pre-commit: $LAYOUT_REFUSAL
  5: 301 characters
  6: a/ after b/"
  assert_equal "$(git -C "${repo:?}" rev-parse HEAD)" "$head"
}

@test "a staged LAYOUT.md that keeps its form commits, whatever the worktree's copy holds, and so does a commit that leaves the file alone" {
  git -C "${repo:?}" checkout -q -b feat/T1-thing
  stage_text LAYOUT.md <<'EOF'
# Repo
## Layout

- `a/`: x
- `b/`: x
EOF
  printf '%s\n' '| a | row |' >>"$repo/LAYOUT.md"
  commit -0
  assert_equal "$stderr" ""
  git -C "${repo:?}" add LAYOUT.md
  git -C "${repo:?}" commit -q --no-verify -m "chore: a broken layout already there"
  stage src/a.txt
  GIT_TRACE=$BATS_TEST_TMPDIR/trace commit -0
  assert_equal "$stderr" ""
  # a commit that leaves the file alone starts the one call that says so, and no other for it
  run -0 grep -c 'built-in: git .*LAYOUT\.md' "$BATS_TEST_TMPDIR/trace"
  assert_equal "$output" 1
  git -C "${repo:?}" rm -q LAYOUT.md
  commit -0
  assert_equal "$stderr" ""
}
