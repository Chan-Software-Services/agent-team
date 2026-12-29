#!/usr/bin/env bats
# The test harness itself: the sandbox, its guard, the stubs, the git helper, the vendored
# bats' run directory and a bats file outside tests/ loading the helpers.

load helpers/common

setup() {
  sandbox
}

# A session probes one guard as a role this way, from its task directory, since command-guard
# refuses a role assigned in a Bash call.
@test "a bats file outside tests/ loads the helpers by their path and probes a guard as a role its own code sets" {
  local dir=$BATS_TEST_TMPDIR/task/work
  mkdir -p "$dir"
  printf '%s\n' \
    "load '$REPO_ROOT/tests/helpers/common'" \
    'setup() { sandbox; scan_registry; rm "$HOME/.config/agent-team/owner-details.json"; }' \
    '@test "probe" {' \
    '  AGENT_TEAM_ROLE=builder run -2 "$REPO_ROOT/bin/lib/content-scan" --what team-post <<<words' \
    '  assert_contains "$output" "could not decide at owner"' \
    '  AGENT_TEAM_ROLE=assistant run -0 "$REPO_ROOT/bin/lib/content-scan" --what team-post <<<words' \
    '  AGENT_TEAM_ROLE=builder run -0 "$REPO_ROOT/bin/team" guard fence <<<'"'"'{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'"'" \
    '}' >"$dir/probe.bats"
  run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$dir/probe.bats"
  assert_contains "$output" "ok 1 probe"
}

@test "the sandbox drops the waits the session running the suite has set for its own heavy and test runs" {
  local probe=$BATS_TEST_TMPDIR/probe.bats
  printf '%s\n' \
    "load '$REPO_ROOT/tests/helpers/common'" \
    'setup() { sandbox; }' \
    '@test "probe" {' \
    '  assert_equal "${TEAM_TEST_WAIT_MINUTES-unset} ${TEAM_HEAVY_ASK_SECONDS-unset} ${TEAM_HEAVY_RECHECK_SECONDS-unset}" "unset unset unset"' \
    '}' >"$probe"
  TEAM_TEST_WAIT_MINUTES=1 TEAM_HEAVY_ASK_SECONDS=1 TEAM_HEAVY_RECHECK_SECONDS=1 \
    run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$probe"
  assert_contains "$output" "ok 1 probe"
}

@test "an event a test logs stays in its sandbox when the suite runs in a write-confined session" {
  local probe=$BATS_TEST_TMPDIR/probe.bats spool=$BATS_TEST_TMPDIR/session/ledger-relay.jsonl
  # A script's name is the writer of what it logs, and team-thread writes walk-message.
  local logger=$BATS_TEST_TMPDIR/team-thread
  local event='{"ts":"2026-10-01T11:00:00Z","task":"T7","event":"walk-message","message":"901"}'
  mkdir -p "${spool%/*}"
  printf 'source %q\nledger_append "$1"\n' "$REPO_ROOT/bin/lib/team.sh" >"$logger"
  printf '%s\n' \
    "load '$REPO_ROOT/tests/helpers/common'" \
    'setup() { sandbox; }' \
    '@test "probe" {' \
    "  run -0 bash '$logger' '$event'" \
    '  assert_equal "$(jq -r .message.id "$TEAM_HOME/ledger.jsonl")" 901' \
    '}' >"$probe"
  # As confine.py sets them for a planner's or a reviewer's commands: the spool is the session's
  # own, which its hook appends to the team's ledger.
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$spool \
    run "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$probe"
  if [[ -e $spool ]]; then
    echo "the probe's event reached the session's relay spool: $(<"$spool")" >&2
    return 1
  fi
  assert_contains "$output" "ok 1 probe"
}

@test "the sandbox guard stops a test whose HOME or TEAM_HOME escapes its directory" {
  run -0 guard_sandbox
  HOME=/tmp/elsewhere run -1 guard_sandbox
  assert_contains "$output" "HOME=/tmp/elsewhere is outside"
  TEAM_HOME=$REPO_ROOT run -1 run_bin team-thread --help
  assert_contains "$output" "TEAM_HOME=$REPO_ROOT is outside"
}

@test "the sandbox guard follows a symlink or a .. out of the test's directory, and starts no process for the sandbox's own paths" {
  ln -s /tmp "$BATS_TEST_TMPDIR/out"
  HOME=$BATS_TEST_TMPDIR/out/home run -1 guard_sandbox
  assert_contains "$output" "HOME=$BATS_TEST_TMPDIR/out/home is outside"
  TEAM_HOME=$BATS_TEST_TMPDIR/team/../.. run -1 guard_sandbox
  assert_contains "$output" "TEAM_HOME=$BATS_TEST_TMPDIR/team/../.. is outside"
  HOME=$BATS_TEST_TMPDIR run -1 guard_sandbox
  HOME=$BATS_TEST_TMPDIR/.. run -1 guard_sandbox
  # The sandbox's own paths, and another one part below its directory, there or not yet, pass
  # with no command on PATH to start.
  PATH=/nonexistent guard_sandbox
  HOME=$BATS_TEST_TMPDIR/state PATH=/nonexistent guard_sandbox
  # Deeper paths, a trailing slash and a symlink that stays inside pass through realpath.
  HOME=$BATS_TEST_TMPDIR/machines/a/home TEAM_HOME=$BATS_TEST_TMPDIR/team/ run -0 guard_sandbox
  ln -s "$BATS_TEST_TMPDIR/home" "$BATS_TEST_TMPDIR/home-link"
  HOME=$BATS_TEST_TMPDIR/home-link run -0 guard_sandbox
}

@test "the sandbox's stubs are hard links to the run's one shared stub, and stub_command adds one" {
  local stub=$BATS_RUN_TMPDIR/shared/stub cmd stubs=("$BATS_TEST_TMPDIR"/stubs/*)
  assert_equal "${stubs[*]##*/}" "busctl claude curl gh launchctl op systemctl systemd-run"
  for cmd in "${stubs[@]}"; do
    [[ $cmd -ef $stub && -x $cmd && ! -w $cmd ]] || { echo "$cmd is not the shared stub" >&2; return 1; }
  done
  stub_command docker tmux
  [[ $BATS_TEST_TMPDIR/stubs/docker -ef $stub && $BATS_TEST_TMPDIR/stubs/tmux -ef $stub ]]
  # A test may remove its own link, never the run's stub.
  rm "$BATS_TEST_TMPDIR/stubs/gh"
  [[ -x $stub && -x $BATS_TEST_TMPDIR/stubs/curl ]]
}

@test "a sandboxed test's mktemp, and a script's it runs, make their paths inside the test's own directory" {
  local tmp=$BATS_TEST_TMPDIR/tmp mine
  assert_equal "$TMPDIR" "$tmp"
  mine=$(mktemp)
  [[ $mine == "$tmp"/* ]]
  run -0 bash -c 'mktemp && mktemp -d'
  assert_equal "${#lines[@]}" 2
  [[ ${lines[0]} == "$tmp"/* && -f ${lines[0]} && ${lines[1]} == "$tmp"/* && -d ${lines[1]} ]]
}

@test "the sandbox's git config is the file git config --global writes" {
  assert_equal "$(cat "$HOME/.gitconfig")" "$(printf '[user]\n\tname = Team Test\n\temail = team-test@example.invalid\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n[maintenance]\n\tauto = false')"
  assert_equal "$(git config --global --list)" "$(printf '%s\n' user.name='Team Test' user.email=team-test@example.invalid init.defaultbranch=main advice.detachedhead=false maintenance.auto=false)"
}

# git's automatic maintenance detaches and writes on after the git command that started it has
# returned, so a test that reads each file of a repository could list one that is then gone.
@test "a commit, a push received and a fetch in the sandbox start no automatic git maintenance" {
  local repo=$BATS_TEST_TMPDIR/repo bare=$BATS_TEST_TMPDIR/bare.git
  git init -q "${repo:?}"
  git init -q --bare "${bare:?}"
  GIT_TRACE=1 run -0 git -C "${repo:?}" commit --allow-empty -m one
  [[ $output != *"maintenance run"* ]] || { echo "$output" >&2; return 1; }
  GIT_TRACE=1 run -0 git -C "${repo:?}" push "$bare" main
  [[ $output != *"maintenance run"* ]] || { echo "$output" >&2; return 1; }
  GIT_TRACE=1 run -0 git -C "${bare:?}" fetch "$repo" main
  [[ $output != *"maintenance run"* ]] || { echo "$output" >&2; return 1; }
}

@test "the sandbox's systemd-run runs the command after --, or fails as a refused scope" {
  run -0 systemd-run --user --scope --quiet -- printf '%s|' 'a b' c
  assert_equal "$output" 'a b|c|'
  touch "$STUB_FIXTURES/systemd-run-refuse"
  run -1 systemd-run --user --scope -- true
  assert_equal "$output" "Failed to start transient scope unit: Access denied"
}

@test "stubs log every call and answer from the test's fixtures" {
  run -127 gh pr view 4
  assert_contains "$output" "stub gh: no fixture for this call: pr view 4"
  stub_reply gh '{"state":"OPEN"}' 3
  run -3 gh pr view 4 --json state
  assert_equal "$output" '{"state":"OPEN"}'
  stub_script claude <<'FIXTURE'
[[ $1 == agents ]] && echo '[]'
FIXTURE
  run -0 claude agents --json
  assert_equal "$output" "[]"
  assert_equal "$(stub_calls gh)" $'["pr","view","4"]\n["pr","view","4","--json","state"]'
  assert_equal "$(stub_calls claude)" '["agents","--json"]'
  assert_equal "$(stub_calls curl)" ""
}

@test "the sandbox has an empty ledger and a fake Discord token" {
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
  assert_equal "$(cat "$HOME/.claude/channels/discord/.env")" "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN"
}

@test "make_repo builds a bare origin and a primary clone that tracks it" {
  run -0 make_repo shop dev
  assert_equal "$output" "$HOME/projects/shop"
  assert_equal "$(git -C "${output:?}" rev-parse --abbrev-ref HEAD)" "dev"
  assert_equal "$(git -C "${output:?}" rev-parse --abbrev-ref origin/HEAD)" "origin/dev"
  assert_equal "$(git -C "${output:?}" rev-parse HEAD)" "$(git -C "${BATS_TEST_TMPDIR:?}/origin/shop.git" rev-parse dev)"
  assert_equal "$(git -C "${output:?}" log -1 --format='%an <%ae>')" "Team Test <team-test@example.invalid>"
}

@test "untraced returns its command's status, for a function and a command, with the trap lifted only inside" {
  local before status
  before=$(trap -p DEBUG)
  assert_contains "$before" bats_debug_trap
  probe() { PROBE_TRAP=$(trap -p DEBUG) && return 3; }
  status=0
  untraced probe || status=$?
  assert_equal "$status" 3
  assert_equal "$PROBE_TRAP" ""
  assert_equal "$(trap -p DEBUG)" "$before"
  status=0
  untraced bash -c 'exit 4' || status=$?
  assert_equal "$status" 4
  untraced true
  assert_equal "$(untraced printf '%s|' 'a b' c)" 'a b|c|'
  # Within untraced, untraced runs its command as it is, and the trap comes back only at the end.
  status=0
  untraced untraced probe || status=$?
  assert_equal "$status" 3
  assert_equal "$PROBE_TRAP" ""
  assert_equal "$(trap -p DEBUG)" "$before"
}

@test "a failure inside untraced fails the test at the line that called it, and a later failure at its own line" {
  local dir=$BATS_TEST_TMPDIR/fixture
  mkdir -p "$dir/tests"
  ln -s "$REPO_ROOT/bin" "$dir/bin"
  ln -s "$REPO_ROOT/tests/helpers" "$dir/tests/helpers"
  cat >"$dir/tests/fixture.bats" <<'FIXTURE'
load helpers/common
fails() { return 1; }
@test "inside" {
  true
  untraced fails
  true
}
@test "after" {
  untraced true
  untraced fails || true
  false
}
FIXTURE
  run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$dir/tests/fixture.bats"
  assert_equal "$(grep -E '^(not )?ok|line [0-9]+|failed' <<<"$output" | sed -E 's#[^ ]*/(tests/[^ ]*)#\1#; s#(common\.bash), line [0-9]+#\1#')" "$(cat <<'TAP'
not ok 1 inside
# (from function `untraced' in file tests/helpers/common.bash,
#  in test file tests/fixture.bats, line 5)
#   `untraced fails' failed
not ok 2 after
# (in test file tests/fixture.bats, line 11)
#   `false' failed
TAP
)"
}

@test "the vendored bats makes its run directory again while its random name holds zsh, which a confined session's path may not, and still fails when mktemp does" {
  # mktemp gives the run directory two names holding "zsh", then the machine's own mktemp runs.
  command -v mktemp >"$STUB_FIXTURES/mktemp.real"
  stub_command mktemp
  stub_script mktemp <<'SH'
if [[ ${2-} == */bats-run-XXXXXX && -e $STUB_FIXTURES/mktemp.fail ]]; then exit 1; fi
if [[ ${2-} == */bats-run-XXXXXX ]]; then
  for name in zsh9Qx a1zshb; do
    if [[ ! -e $STUB_FIXTURES/mktemp.$name ]]; then
      : >"$STUB_FIXTURES/mktemp.$name"
      mkdir -- "${2%XXXXXX}$name"
      printf '%s\n' "${2%XXXXXX}$name"
      exit 0
    fi
  done
fi
exec "$(<"$STUB_FIXTURES/mktemp.real")" "$@"
SH
  local dir=$BATS_TEST_TMPDIR/fixture
  mkdir -p "$dir"
  printf '%s\n' '@test "records its run directory" { printf "%s\n" "$BATS_RUN_TMPDIR" >"$RUN_DIR_FILE"; }' >"$dir/fixture.bats"
  RUN_DIR_FILE=$BATS_TEST_TMPDIR/run-dir run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$dir/fixture.bats"
  local run_dir
  run_dir=$(<"$BATS_TEST_TMPDIR/run-dir")
  [[ $run_dir == "$TMPDIR"/bats-run-?????? && $run_dir != *zsh* ]] || { echo "the run directory is $run_dir" >&2; return 1; }
  # Each name holding "zsh" was asked for and removed, before the third call's.
  assert_equal "$(grep -c 'bats-run-XXXXXX' "$STUB_CALLS/mktemp.log")" 3
  [[ ! -e $TMPDIR/bats-run-zsh9Qx && ! -e $TMPDIR/bats-run-a1zshb ]] || { echo "a run directory holding zsh is left" >&2; return 1; }
  : >"$STUB_FIXTURES/mktemp.fail"
  run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$dir/fixture.bats"
  assert_contains "$output" "Failed to create BATS_RUN_TMPDIR ($TMPDIR/bats-run-XXXXXX) with mktemp"
}

# A fake checkout the run starts from: the helpers and bin/ of this one, no door-discord, and a
# cargo that logs its arguments up to --locked, and where and with what HOME it ran, and builds it.
door_discord_run_checkout() {
  local fake=$1 cargo_dir=$1-cargo
  mkdir -p "$fake/target/release" "$cargo_dir"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/tests" "$fake/"
  rm -rf "${fake:?}/tests/vendor"
  printf '%s\n' target/ >"$fake/.gitignore"
  git -C "${fake:?}" init -q -b dev
  printf '%s\n' '#!/bin/sh' 'echo "$HOME $PWD" >>"$CARGO_LOG"' \
    'args=$*; echo "${args%% --locked*}" >>"$CARGO_LOG.args"' \
    'built=target/release; [ "$2" != --profile ] || built=target/$3; mkdir -p "$built"' \
    'printf "#!/bin/sh\nexit 0\n" >"$built/door-discord"' 'chmod +x "$built/door-discord"' >"$cargo_dir/cargo"
  chmod +x "$cargo_dir/cargo"
  printf '%s\n' "load '$fake/tests/helpers/common'" \
    'setup() { sandbox; login_off_checkout; }' \
    '@test "resolves" {' \
    '  [[ ! -e $CARGO_LOG ]]' \
    '  assert_equal "$(prebuilt_for_tests door-discord TEAM_DOOR_DISCORD door_discord_path)" "'"$fake"'/target/release/door-discord"' \
    '  assert_equal "$(prebuilt_for_tests door-discord TEAM_DOOR_DISCORD door_discord_path)" "'"$fake"'/target/release/door-discord"' \
    '  [[ ! -e $CODE_CHECKOUT/target ]]' \
    '}' >"$fake.bats"
}

# Give a checkout what a linked worktree has: a .git that is a file naming the git directory.
as_linked_worktree() {
  git -C "${1:?}" init -q --separate-git-dir "$BATS_TEST_TMPDIR/git"
  [[ -f $1/.git ]]
}

@test "door-discord is the starting checkout's, built there once with the home the run started with, though a test moved REPO_ROOT and HOME" {
  local fake=$BATS_TEST_TMPDIR/fake home=$BATS_TEST_TMPDIR/run-home
  mkdir -p "$home"
  door_discord_run_checkout "$fake"
  CARGO_LOG=$BATS_TEST_TMPDIR/cargo.log HOME=$home PATH=$fake-cargo:$PATH TEAM_DOOR_DISCORD='' \
    run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fake.bats"
  assert_equal "$(<"$BATS_TEST_TMPDIR/cargo.log")" "$home $fake"
  # A plain clone's build is the released one.
  assert_equal "$(<"$BATS_TEST_TMPDIR/cargo.log.args")" "build --release"
}

@test "a run builds the programs with the profile bats in a linked worktree, and as released in a directory with no .git" {
  local fake=$BATS_TEST_TMPDIR/fake kind
  door_discord_run_checkout "$fake"
  printf '%s\n' "load '$fake/tests/helpers/common'" '@test "resolves" {' \
    '  assert_equal "$(prebuilt_for_tests door-discord TEAM_DOOR_DISCORD door_discord_path)" "'"$fake"'/target/release/door-discord"' \
    '}' >"$fake.bats"
  for kind in worktree archive; do
    case $kind in
      worktree) as_linked_worktree "$fake" ;;
      archive) rm "$fake/.git" ;;
    esac
    rm -f "$fake/target/release/door-discord" "$BATS_TEST_TMPDIR/cargo.log"
    CARGO_LOG=$BATS_TEST_TMPDIR/cargo.log PATH=$fake-cargo:$PATH TEAM_DOOR_DISCORD='' \
      run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fake.bats"
  done
  assert_equal "$(<"$BATS_TEST_TMPDIR/cargo.log.args")" "build --profile bats
build --release"
}

@test "each program is its variable's when the run was started with it, in a linked worktree too, and nothing is built" {
  local fake=$BATS_TEST_TMPDIR/fake prebuilt=$BATS_TEST_TMPDIR/door-discord
  printf '#!/bin/sh\nexit 0\n' >"$prebuilt"
  chmod +x "$prebuilt"
  door_discord_run_checkout "$fake"
  as_linked_worktree "$fake"
  sed -i "s|\"$fake/target/release/door-discord\"|\"$prebuilt\"|" "$fake.bats"
  # teamd and team resolve as the helpers load.
  printf '%s\n' '@test "resolved" {' \
    "  assert_equal \"\$TEAMD_FOR_TESTS \$TEAM_CLI_FOR_TESTS\" '$prebuilt $prebuilt'" '}' >>"$fake.bats"
  CARGO_LOG=$BATS_TEST_TMPDIR/cargo.log PATH=$fake-cargo:$PATH TEAM_TEAMD=$prebuilt TEAM_CLI=$prebuilt TEAM_DOOR_DISCORD=$prebuilt \
    run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fake.bats"
  [[ ! -e $BATS_TEST_TMPDIR/cargo.log ]]
}

@test "login_off_checkout adds a test only the repository's files, their directories and a packed .git" {
  local checkout=$REPO_ROOT
  login_off_checkout
  # Each entry takes an inode of a tmpfs, a hard link too, and a run has hundreds of tests.
  local packed extra
  # A packed .git has as many entries however much the repository holds.
  packed=$(find "$CODE_CHECKOUT/.git" | wc -l)
  ((packed <= 60)) || { echo "the copy's .git holds $packed entries: it is not packed" >&2; return 1; }
  git -C "${checkout:?}" ls-files -z --cached --others --exclude-standard | tr '\0' '\n' |
    awk -F/ '{ path = $1; print path; for (i = 2; i <= NF; i++) { path = path "/" $i; print path } }' |
    LC_ALL=C sort -u >"$BATS_TEST_TMPDIR/held"
  find "$CODE_CHECKOUT" -mindepth 1 -path "$CODE_CHECKOUT/.git" -prune -o -printf '%P\n' |
    LC_ALL=C sort >"$BATS_TEST_TMPDIR/copied"
  extra=$(LC_ALL=C comm -13 "$BATS_TEST_TMPDIR/held" "$BATS_TEST_TMPDIR/copied")
  [[ -z $extra ]] || { printf 'the copy holds what the repository does not:\n%s\n' "$extra" >&2; return 1; }
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" status --porcelain)" ""
}

@test "login_off_checkout copies a file named like an option, and leaves out one deleted from the checkout but not from its index" {
  local fixture=$BATS_TEST_TMPDIR/fixture
  git init -q -b dev "$fixture"
  printf 'kept\n' >"$fixture/-C"
  printf 'gone\n' >"$fixture/gone"
  git -C "${fixture:?}" add -A
  git -C "${fixture:?}" commit -q -m "test: two files"
  rm "$fixture/gone"
  # A shared copy of its own: the run's is of this checkout.
  REPO_ROOT=$fixture BATS_RUN_TMPDIR=$BATS_TEST_TMPDIR/run login_off_checkout
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" ls-files)" "-C"
}

@test "a test's copy of the checkout goes when the test ends, after the file's own teardown, unless the run keeps its directories" {
  local fixture=$BATS_TEST_TMPDIR/copies.bats
  cat >"$fixture" <<FIXTURE
load '$REPO_ROOT/tests/helpers/common'
setup() { sandbox; login_off_checkout; }
teardown() {
  [[ ! -d \$CODE_CHECKOUT/bin ]] || echo "\$BATS_TEST_NUMBER" >>"\$TEARDOWNS"
  ((BATS_TEST_NUMBER != 1)) || echo "\$status" >"\$LAST_STATUS"
  run false
  ((BATS_TEST_NUMBER != 2))
}
@test "passes" { run false; }
@test "fails in its teardown" { true; }
@test "fails" { false; }
@test "counts the copies" { find "\$BATS_RUN_TMPDIR/test" -maxdepth 2 -name login-off >"\$COPIES"; }
FIXTURE
  local results
  results=$(printf '%s\n' 'ok 1 passes' 'not ok 2 fails in its teardown' 'not ok 3 fails' 'ok 4 counts the copies')
  TEARDOWNS=$BATS_TEST_TMPDIR/teardowns COPIES=$BATS_TEST_TMPDIR/copies LAST_STATUS=$BATS_TEST_TMPDIR/last-status \
    run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fixture"
  assert_equal "$(grep -E '^(not )?ok' <<<"$output")" "$results"
  # The file's teardown reads the status of the test's last run, and what it runs itself fails no
  # test.
  assert_equal "$(<"$BATS_TEST_TMPDIR/last-status")" 1
  # The file's teardown ran for each test while its copy was there, and only the last test's is
  # left.
  assert_equal "$(<"$BATS_TEST_TMPDIR/teardowns")" "$(printf '%s\n' 1 2 3 4)"
  [[ $(<"$BATS_TEST_TMPDIR/copies") == */test/4/login-off ]] || { cat "$BATS_TEST_TMPDIR/copies" >&2; return 1; }

  TEARDOWNS=$BATS_TEST_TMPDIR/teardowns COPIES=$BATS_TEST_TMPDIR/copies LAST_STATUS=$BATS_TEST_TMPDIR/last-status \
    run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" --no-tempdir-cleanup "$fixture"
  assert_equal "$(grep -E '^(not )?ok' <<<"$output")" "$results"
  assert_equal "$(wc -l <"$BATS_TEST_TMPDIR/copies")" 4
}

@test "a copy of the checkout that fails half way goes when its test ends" {
  local fixture=$BATS_TEST_TMPDIR/half.bats
  cat >"$fixture" <<FIXTURE
load '$REPO_ROOT/tests/helpers/common'
setup() { sandbox; }
@test "its copy fails half way" {
  cp() { mkdir -p "\${!#}/bin" && : >"\$HALF"; return 1; }
  login_off_checkout
}
@test "finds the copies left" { find "\$BATS_RUN_TMPDIR/test" -maxdepth 2 -name login-off >"\$COPIES"; }
FIXTURE
  HALF=$BATS_TEST_TMPDIR/half COPIES=$BATS_TEST_TMPDIR/copies \
    run -1 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fixture"
  assert_equal "$(grep -E '^(not )?ok' <<<"$output")" \
    "$(printf '%s\n' 'not ok 1 its copy fails half way' 'ok 2 finds the copies left')"
  [[ -e $BATS_TEST_TMPDIR/half ]]
  assert_equal "$(<"$BATS_TEST_TMPDIR/copies")" ""
}
