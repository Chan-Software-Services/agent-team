#!/usr/bin/env bats
# hooks/codegraph-sync: every planner's, builder's and reviewer's SessionStart step that brings the
# worktree's CodeGraph index up to date (init, a full rebuild or a sync), printing nothing on a
# fresh index and one line when it is stale or a command failed, on a stub codegraph that answers
# status --json from files in the project's .codegraph/.
# Two last cases run the machine's own codegraph, when one is installed: on a small project, and on
# a linked worktree inside an indexed git checkout.
# team-worker runs the same step before a launch, as codegraph-sync --before-launch <worktree>.

load helpers/common

setup() {
  sandbox
  PROJECT=$BATS_TEST_TMPDIR/project
  stub_command codegraph
  # The stub logs each call's telemetry variables, prints on stdout and stderr (which the hook
  # must keep out of the session), and answers status --json from the project's .codegraph/: a
  # codegraph.db once initialised, `stale` for an older engine's index, `state` for the last index
  # run's state and `pending` for the count of files changed since the last sync. init and index
  # build the index (but `sticky` keeps it stale), sync takes in the pending files, and the call
  # whose subcommand $STUB_FIXTURES/fail names exits with its code, or sleeps 30 seconds for `hang`.
  stub_script codegraph <<'EOF'
printf '%s %s\n' "${CODEGRAPH_TELEMETRY:--}" "${DO_NOT_TRACK:--}" >>"$STUB_FIXTURES/codegraph.env"
dir=${!#}
cg=$dir/.codegraph
[[ $1 == status ]] || echo "stub $1 output"
echo "stub $1 error" >&2
if [[ -f $STUB_FIXTURES/fail ]]; then
  read -r sub code <"$STUB_FIXTURES/fail"
  if [[ $sub == "$1" ]]; then
    [[ $code != hang ]] || sleep 30
    exit "$code"
  fi
fi
case $1 in
  status)
    if [[ ! -f $cg/codegraph.db ]]; then
      jq -cn --arg dir "$dir" '{initialized: false, projectPath: $dir, lastIndexed: null}'
    else
      jq -cn --arg dir "$dir" --argjson stale "$([[ -f $cg/stale ]] && echo true || echo false)" \
        --arg state "$(cat "$cg/state" 2>/dev/null || echo complete)" --argjson pending "$(cat "$cg/pending" 2>/dev/null || echo 0)" \
        '{initialized: true, projectPath: $dir, pendingChanges: {added: $pending, modified: 0, removed: 0},
          rebuildInProgress: false, index: {reindexRecommended: $stale, state: $state}}'
    fi ;;
  init | index)
    : >"$cg/codegraph.db"
    [[ -f $cg/sticky ]] || rm -f "$cg/stale" "$cg/state" "$cg/pending" ;;
  sync) rm -f "$cg/pending" ;;
esac
exit 0
EOF
}

# project [indexed] [<file> <content>]...: the project directory, $PROJECT, whose .codegraph/ holds only its
# tracked .gitignore, or an index too, and each further file named, for the stub to read.
project() {
  mkdir -p "$PROJECT/.codegraph"
  echo '*' >"$PROJECT/.codegraph/.gitignore"
  if [[ ${1:-} == indexed ]]; then
    : >"$PROJECT/.codegraph/codegraph.db"
    shift
  fi
  while (($#)); do
    printf '%s\n' "$2" >"$PROJECT/.codegraph/$1"
    shift 2
  done
}

# sync_hook [<role>] [<cwd of the event>]: run the hook as Claude Code runs a SessionStart hook,
# the event on stdin, from the project directory, as <role> (default builder; "" for none).
sync_hook() {
  local role=${1-builder} cwd=${2-$PROJECT} event
  event=$(jq -cn --arg cwd "$cwd" '{session_id: "3169fcbd-0000-4000-8000-000000000000", hook_event_name: "SessionStart",
    source: "startup"} + (if $cwd == "" then {} else {cwd: $cwd} end)')
  cd "${PROJECT:?}" || return
  AGENT_TEAM_ROLE=$role run_bin -0 --separate-stderr hooks/codegraph-sync <<<"$event"
}

# The subcommands the stub was called with, one call a line, the project path shown as <dir>.
calls() {
  stub_calls codegraph | jq -r 'join(" ")' | sed "s|$PROJECT|<dir>|g"
}

@test "for a planner, a builder and a reviewer it builds an uninitialised index and prints nothing" {
  local role
  for role in planner builder reviewer; do
    rm -rf "${PROJECT:?}"
    rm -f "$STUB_CALLS/codegraph.log"
    project
    sync_hook "$role"
    assert_equal "$output$stderr" ""
    assert_equal "$(calls)" "status --json <dir>
init <dir>
status --json <dir>"
  done
  # Each call runs with CodeGraph's telemetry off, whatever the machine's setting.
  assert_equal "$(sort -u "$STUB_FIXTURES/codegraph.env")" "0 1"
}

@test "it syncs a current index and prints nothing" {
  project indexed pending 3
  CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 sync_hook reviewer
  assert_equal "$output$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
sync <dir>
status --json <dir>"
  assert_equal "$(sort -u "$STUB_FIXTURES/codegraph.env")" "0 1"
}

@test "an index an older CodeGraph built, or whose last index run did not complete, is rebuilt in full" {
  local state
  project indexed stale 1
  sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
index <dir>
status --json <dir>"
  for state in indexing partial failed; do
    rm -f "$STUB_CALLS/codegraph.log"
    project indexed state "$state"
    sync_hook
    assert_equal "$output$stderr" ""
    assert_equal "$(calls)" "status --json <dir>
index <dir>
status --json <dir>"
  done
}

@test "a worktree inside an indexed checkout gets an index of its own, and the checkout's is never synced" {
  project
  # As CodeGraph 1.6.5 does: status and sync of a directory with no index of its own read the
  # nearest indexed ancestor's, here the project's parent, while init indexes the directory named.
  # A codegraph.db without CodeGraph's schema, as an interrupted init leaves, is no index to it.
  stub_script codegraph <<'EOF'
dir=${!#}
case $1 in
  status)
    root=$dir
    [[ -s $dir/.codegraph/codegraph.db ]] || root=${dir%/*}
    jq -cn --arg root "$root" '{initialized: true, projectPath: $root, pendingChanges: {added: 0, modified: 0, removed: 0},
      rebuildInProgress: false, index: {reindexRecommended: false, state: "complete"}}' ;;
  init) [[ -f $STUB_FIXTURES/no-build ]] || echo schema >"$dir/.codegraph/codegraph.db" ;;
esac
EOF
  sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
init <dir>
status --json <dir>"
  [[ -s $PROJECT/.codegraph/codegraph.db ]]
  # The empty database of an interrupted init is built over, never taken for the worktree's index.
  : >"$PROJECT/.codegraph/codegraph.db"
  rm "$STUB_CALLS/codegraph.log"
  sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
init <dir>
status --json <dir>"
  [[ -s $PROJECT/.codegraph/codegraph.db ]]
  # An init that leaves the worktree with no index of its own leaves it stale, whatever the
  # ancestor's index says of itself.
  : >"$STUB_FIXTURES/no-build"
  local db
  for db in none empty; do
    rm "$PROJECT/.codegraph/codegraph.db"
    [[ $db == none ]] || : >"$PROJECT/.codegraph/codegraph.db"
    sync_hook
    assert_equal "$stderr" ""
    assert_equal "$output" "CodeGraph: this worktree's index is stale (it is not built), so its answers may miss or misplace code; check them against the files, or locate code as usual."
    : >"$PROJECT/.codegraph/codegraph.db"
  done
}

# A stub codegraph as CodeGraph 1.6.5 answers a codegraph.db that is no SQLite file: status reads the
# nearest indexed ancestor, here the project's parent, and init exits 1 until the file is moved
# away, then builds a database with SQLite's header. A file of no bytes is an interrupted init's,
# which init builds over.
unopenable_db_stub() {
  stub_script codegraph <<'EOF'
dir=${!#}
db=$dir/.codegraph/codegraph.db
sqlite=false
[[ $(head -c 15 "$db" 2>/dev/null) != "SQLite format 3" ]] || sqlite=true
case $1 in
  status)
    root=$dir
    [[ $sqlite == true ]] || root=${dir%/*}
    jq -cn --arg root "$root" '{initialized: true, projectPath: $root, pendingChanges: {added: 0, modified: 0, removed: 0},
      rebuildInProgress: false, index: {reindexRecommended: false, state: "complete"}}' ;;
  init)
    if [[ -s $db && $sqlite == false ]]; then
      echo "$db is not a SQLite database, so it cannot be rebuilt in place. Move or delete that file" >&2
      exit 1
    fi
    printf 'SQLite format 3\0rest' >"$db" ;;
esac
EOF
}

@test "a codegraph.db that is no SQLite file is moved aside with its wal and shm files, and the index is built again" {
  project
  unopenable_db_stub
  printf 'not a database, though long enough to be one\n' >"$PROJECT/.codegraph/codegraph.db"
  echo wal >"$PROJECT/.codegraph/codegraph.db-wal"
  echo shm >"$PROJECT/.codegraph/codegraph.db-shm"
  # Older moved-aside files are replaced.
  echo old >"$PROJECT/.codegraph/codegraph.db.unreadable"
  echo old >"$PROJECT/.codegraph/codegraph.db-wal.unreadable"
  sync_hook
  assert_equal "$stderr" ""
  assert_equal "$output" "CodeGraph: this worktree's index could not be opened, so it was moved aside to .codegraph/codegraph.db.unreadable and is built again."
  assert_equal "$(calls)" "status --json <dir>
init <dir>
status --json <dir>"
  assert_equal "$(head -c 15 "$PROJECT/.codegraph/codegraph.db")" "SQLite format 3"
  assert_equal "$(cat "$PROJECT/.codegraph/codegraph.db.unreadable")" "not a database, though long enough to be one"
  assert_equal "$(cat "$PROJECT/.codegraph/codegraph.db-wal.unreadable")" wal
  assert_equal "$(cat "$PROJECT/.codegraph/codegraph.db-shm.unreadable")" shm
  [[ ! -e $PROJECT/.codegraph/codegraph.db-wal && ! -e $PROJECT/.codegraph/codegraph.db-shm ]]
  # The index it built is read as it is, with nothing moved and nothing said.
  sync_hook
  assert_equal "$output$stderr" ""
  [[ -s $PROJECT/.codegraph/codegraph.db.unreadable ]]
}

@test "a database with SQLite's header, and one of no bytes, is never moved aside" {
  project
  unopenable_db_stub
  printf 'SQLite format 3\0a database another session'"'"'s init is still building' >"$PROJECT/.codegraph/codegraph.db"
  echo wal >"$PROJECT/.codegraph/codegraph.db-wal"
  sync_hook
  assert_equal "$output$stderr" ""
  [[ -s $PROJECT/.codegraph/codegraph.db && -s $PROJECT/.codegraph/codegraph.db-wal ]]
  [[ ! -e $PROJECT/.codegraph/codegraph.db.unreadable && ! -e $PROJECT/.codegraph/codegraph.db-wal.unreadable ]]
  : >"$PROJECT/.codegraph/codegraph.db"
  sync_hook
  assert_equal "$output$stderr" ""
  [[ ! -e $PROJECT/.codegraph/codegraph.db.unreadable ]]
}

@test "a rename that fails in a read-only .codegraph/ is the failed line, and init is not run" {
  [[ $EUID != 0 ]] || skip "root writes into a read-only directory"
  project
  unopenable_db_stub
  printf 'not a database, though long enough to be one\n' >"$PROJECT/.codegraph/codegraph.db"
  chmod a-w "$PROJECT/.codegraph"
  sync_hook
  chmod u+w "$PROJECT/.codegraph"
  assert_equal "$stderr" ""
  assert_equal "$output" "CodeGraph: \`mv $PROJECT/.codegraph/codegraph.db $PROJECT/.codegraph/codegraph.db.unreadable\` exited 1, so this worktree's index may be stale or missing; locate code as usual."
  assert_equal "$(calls)" "status --json <dir>"
  [[ -s $PROJECT/.codegraph/codegraph.db && ! -e $PROJECT/.codegraph/codegraph.db.unreadable ]]
}

@test "while another process rebuilds the index it runs no step, and says the index is stale because of that rebuild" {
  project indexed
  # As 1.6.5 does: status reports the running rebuild, and a second index is refused at its lock.
  stub_script codegraph <<'EOF'
if [[ $1 == status ]]; then
  jq -cn --arg dir "${!#}" '{initialized: true, projectPath: $dir, pendingChanges: {added: 0, modified: 0, removed: 0}, rebuildInProgress: true,
    index: {reindexRecommended: false, state: "indexing"}}'
elif [[ $1 == index ]]; then
  echo "Another index rebuild is already in progress." >&2
  exit 1
fi
EOF
  sync_hook
  assert_equal "$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
status --json <dir>"
  assert_equal "$output" "CodeGraph: this worktree's index is stale (another rebuild is running; its last index run is indexing), so its answers may miss or misplace code; check them against the files, or locate code as usual."
}

@test "its status calls and its step together stay under the time limit settings/worker.json gives the hook" {
  local entry step status_calls status_seconds
  entry=$(jq '[.hooks.SessionStart[].hooks[] | select(.command | endswith("/bin/hooks/codegraph-sync")) | .timeout] | .[0]' \
    "$REPO_ROOT/settings/worker.json")
  step=$(sed -n 's/^step_seconds=\${TEAM_CODEGRAPH_STEP_SECONDS:-\([0-9]*\)}$/\1/p' "$REPO_ROOT/bin/hooks/codegraph-sync")
  status_seconds=$(sed -n 's/.*\$(timeout \([0-9]*\) codegraph status --json .*/\1/p' "$REPO_ROOT/bin/hooks/codegraph-sync")
  status_calls=$(grep -c '^read_status$' "$REPO_ROOT/bin/hooks/codegraph-sync")
  [[ $entry =~ ^[0-9]+$ && $step =~ ^[0-9]+$ && $status_seconds =~ ^[0-9]+$ ]]
  assert_equal "$status_calls" 2
  # 5 seconds left for bash, the library, jq and the reaping of a stopped command.
  ((2 * status_seconds + step + 5 <= entry))
}

@test "an index still stale after its step gets one line saying why" {
  project indexed stale 1 sticky 1
  sync_hook
  assert_equal "$stderr" ""
  assert_equal "$output" "CodeGraph: this worktree's index is stale (an older CodeGraph built it), so its answers may miss or misplace code; check them against the files, or locate code as usual."
  project indexed stale 1 sticky 1 state partial pending 1
  sync_hook
  assert_equal "$output" "CodeGraph: this worktree's index is stale (an older CodeGraph built it; its last index run is partial; 1 file changed since it was synced), so its answers may miss or misplace code; check them against the files, or locate code as usual."
  rm "$PROJECT/.codegraph/stale" "$PROJECT/.codegraph/state"
  echo 2 >"$PROJECT/.codegraph/pending"
  # A sync that leaves files behind: the stub's sync takes them all in, so a sync here fails to.
  stub_script codegraph <<'EOF'
[[ $1 != status ]] || jq -cn --arg dir "${!#}" '{initialized: true, projectPath: $dir, pendingChanges: {added: 1, modified: 1, removed: 0}, index: {reindexRecommended: false, state: "complete"}}'
EOF
  sync_hook
  assert_equal "$output" "CodeGraph: this worktree's index is stale (2 files changed since it was synced), so its answers may miss or misplace code; check them against the files, or locate code as usual."
}

@test "a status it cannot read after its step is a stale index" {
  project indexed
  stub_script codegraph <<'EOF'
[[ $1 != status ]] || { [[ -f $STUB_FIXTURES/read ]] && echo 'not json' || { : >"$STUB_FIXTURES/read"; jq -cn --arg dir "${!#}" '{initialized: true, projectPath: $dir}'; }; }
EOF
  sync_hook
  assert_equal "$output" "CodeGraph: this worktree's index is stale (its status could not be read), so its answers may miss or misplace code; check them against the files, or locate code as usual."
}

@test "a failing codegraph command prints one line naming it and its exit status, and runs nothing after it" {
  local sub code index expected
  for sub in status init index sync; do
    rm -f "$STUB_CALLS/codegraph.log"
    rm -rf "${PROJECT:?}"
    case $sub in
      init) project; code=3 expected="status --json <dir>
init <dir>" ;;
      index) project indexed stale 1; code=4 expected="status --json <dir>
index <dir>" ;;
      sync) project indexed; code=5 expected="status --json <dir>
sync <dir>" ;;
      status) project indexed; code=6 expected="status --json <dir>" ;;
    esac
    echo "$sub $code" >"$STUB_FIXTURES/fail"
    index=$sub
    [[ $sub != status ]] || index="status --json"
    sync_hook
    assert_equal "$stderr" ""
    assert_equal "$output" "CodeGraph: \`codegraph $index $PROJECT\` exited $code, so this worktree's index may be stale or missing; locate code as usual."
    assert_equal "$(calls)" "$expected"
  done
}

@test "a status that fails after its step is named too" {
  project indexed
  stub_script codegraph <<'EOF'
if [[ $1 == status ]]; then
  [[ ! -f $STUB_FIXTURES/read ]] || exit 7
  : >"$STUB_FIXTURES/read"
  jq -cn --arg dir "${!#}" '{initialized: true, projectPath: $dir}'
fi
EOF
  sync_hook
  assert_equal "$output" "CodeGraph: \`codegraph status --json $PROJECT\` exited 7, so this worktree's index may be stale or missing; locate code as usual."
}

@test "a step that runs past its time limit is stopped and named, exit 124" {
  project indexed
  echo "sync hang" >"$STUB_FIXTURES/fail"
  TEAM_CODEGRAPH_STEP_SECONDS=1 sync_hook
  assert_equal "$output" "CodeGraph: \`codegraph sync $PROJECT\` exited 124, so this worktree's index may be stale or missing; locate code as usual."
}

@test "the event's cwd wins over the hook's working directory, which is the fallback" {
  project indexed
  local elsewhere=$BATS_TEST_TMPDIR/elsewhere
  mkdir -p "$elsewhere/.codegraph"
  : >"$elsewhere/.codegraph/codegraph.db"
  sync_hook builder "$elsewhere"
  assert_equal "$(stub_calls codegraph | jq -r 'join(" ")')" "status --json $elsewhere
sync $elsewhere
status --json $elsewhere"
  rm "$STUB_CALLS/codegraph.log"
  sync_hook builder ""
  assert_equal "$(calls)" "status --json <dir>
sync <dir>
status --json <dir>"
}

@test "with no .codegraph/ directory, for another role, or with no codegraph on PATH, it prints nothing and calls nothing" {
  local role tools
  project indexed
  for role in ops coordinator assistant ""; do
    sync_hook "$role"
    assert_equal "$output$stderr" ""
  done
  rm -rf "${PROJECT:?}/.codegraph"
  sync_hook
  assert_equal "$output$stderr" ""
  : >"$PROJECT/.codegraph"
  sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(stub_calls codegraph)" ""
  # A PATH of the system's directories and the hook's Bash and jq alone holds no codegraph.
  [[ ! -e /usr/bin/codegraph && ! -e /bin/codegraph ]]
  tools=$BATS_TEST_TMPDIR/tools
  mkdir -p "$tools"
  ln -s "$(command -v bash)" "$tools/bash"
  ln -s "$(command -v jq)" "$tools/jq"
  rm "$PROJECT/.codegraph"
  project indexed
  PATH=$tools:/usr/bin:/bin sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(stub_calls codegraph)" ""
}

@test "any argument but --before-launch <worktree> is a usage error" {
  project indexed
  run_bin -2 hooks/codegraph-sync extra </dev/null
  run_bin -2 hooks/codegraph-sync --before-launch </dev/null
  run_bin -2 hooks/codegraph-sync --before-launch "$PROJECT" extra </dev/null
  assert_equal "$(stub_calls codegraph)" ""
}

@test "--before-launch runs the same step on the worktree it names, for any role, and exits 1 only when that leaves no index to serve" {
  project
  AGENT_TEAM_ROLE='' run_bin -0 --separate-stderr hooks/codegraph-sync --before-launch "$PROJECT" </dev/null
  assert_equal "$output$stderr" ""
  assert_equal "$(calls)" "status --json <dir>
init <dir>
status --json <dir>"
  # A stale index is still one to serve, so it is said and passes.
  project indexed stale 1 sticky 1
  run_bin -0 hooks/codegraph-sync --before-launch "$PROJECT" </dev/null
  assert_contains "$output" "this worktree's index is stale (an older CodeGraph built it)"
  # A build that fails or runs out of time is not, though it may leave a codegraph.db behind.
  rm -rf "${PROJECT:?}"
  project
  echo "init 3" >"$STUB_FIXTURES/fail"
  run_bin -1 hooks/codegraph-sync --before-launch "$PROJECT" </dev/null
  assert_contains "$output" "\`codegraph init $PROJECT\` exited 3"
  echo "init hang" >"$STUB_FIXTURES/fail"
  TEAM_CODEGRAPH_STEP_SECONDS=1 run_bin -1 hooks/codegraph-sync --before-launch "$PROJECT" </dev/null
  assert_contains "$output" "\`codegraph init $PROJECT\` exited 124"
  # A project that did not choose CodeGraph has nothing to build.
  rm -rf "${PROJECT:?}/.codegraph"
  rm "$STUB_CALLS/codegraph.log"
  run_bin -0 hooks/codegraph-sync --before-launch "$PROJECT" </dev/null
  assert_equal "$output" ""
  assert_equal "$(stub_calls codegraph)" ""
}

@test "on the real codegraph it builds a small project's index, then syncs an edit" {
  # The machine's own codegraph, the one the sandbox's stub hides, else the test is skipped.
  rm "$BATS_TEST_TMPDIR/stubs/codegraph"
  command -v codegraph >/dev/null || skip "no codegraph installed"
  local status_json
  export CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1
  project
  printf '%s\n' 'export function hello() {' '  return 1;' '}' 'export function world() {' '  return hello();' '}' \
    >"$PROJECT/greet.ts"
  sync_hook
  assert_equal "$output$stderr" ""
  [[ -s $PROJECT/.codegraph/codegraph.db ]]
  status_json=$(codegraph status --json "$PROJECT")
  assert_equal "$(jq -c '[.initialized, .fileCount, .index.reindexRecommended]' <<<"$status_json")" '[true,1,false]'
  [[ $(codegraph explore --path "$PROJECT" world) == *greet.ts* ]]
  echo 'export const more = 2;' >"$PROJECT/more.ts"
  sync_hook
  assert_equal "$output$stderr" ""
  status_json=$(codegraph status --json "$PROJECT")
  assert_equal "$(jq -c '[.fileCount, .pendingChanges]' <<<"$status_json")" '[2,{"added":0,"modified":0,"removed":0}]'
  # Each subcommand the hook runs is one the real CLI has.
  local help sub
  help=$(codegraph --help)
  for sub in status init index sync; do
    [[ $help =~ (^|$'\n')[[:space:]]+${sub}[[:space:]] ]] || { echo "codegraph --help lists no $sub" >&2; return 1; }
  done
}

@test "on the real codegraph a linked worktree inside an indexed checkout gets an index of its own" {
  # agent-team's pool slots are linked worktrees under the indexed checkout's .claude/worktrees/,
  # where codegraph status and sync read the checkout's index; the launch adds CodeGraph's server
  # only when the worktree's own .codegraph/codegraph.db is there.
  rm "$BATS_TEST_TMPDIR/stubs/codegraph"
  command -v codegraph >/dev/null || skip "no codegraph installed"
  local checkout=$BATS_TEST_TMPDIR/checkout before
  # As agent-team does, the checkout tracks .codegraph/.gitignore alone, and ignores the worktrees.
  mkdir -p "$checkout/.codegraph"
  printf '%s\n' '*' '!.gitignore' >"$checkout/.codegraph/.gitignore"
  echo '.claude/' >"$checkout/.gitignore"
  printf '%s\n' 'export function hello() {' '  return 1;' '}' >"$checkout/greet.ts"
  git -C "${checkout:?}" init -q -b dev
  git -C "${checkout:?}" add -A
  git -C "${checkout:?}" commit -q -m init
  CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph init "$checkout" >/dev/null 2>&1 </dev/null
  before=$(stat -c %Y "$checkout/.codegraph/codegraph.db")
  PROJECT=$checkout/.claude/worktrees/1
  git -C "${checkout:?}" worktree add -q --detach "$PROJECT"
  [[ -d $PROJECT/.codegraph && ! -e $PROJECT/.codegraph/codegraph.db ]]
  echo 'export const more = 2;' >"$PROJECT/more.ts"
  sync_hook
  assert_equal "$output$stderr" ""
  [[ -s $PROJECT/.codegraph/codegraph.db ]]
  assert_equal "$(CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph status --json "$PROJECT" | jq -c '[.projectPath, .fileCount]')" "[\"$PROJECT\",2]"
  # The empty database an interrupted init leaves is built over, in the worktree alone.
  rm "$PROJECT"/.codegraph/codegraph.db*
  : >"$PROJECT/.codegraph/codegraph.db"
  sync_hook
  assert_equal "$output$stderr" ""
  assert_equal "$(CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph status --json "$PROJECT" | jq -c '[.projectPath, .fileCount]')" "[\"$PROJECT\",2]"
  assert_equal "$(stat -c %Y "$checkout/.codegraph/codegraph.db")" "$before"
}

@test "on the real codegraph a worktree whose codegraph.db is no SQLite file has it moved aside and an index built again" {
  # CodeGraph 1.6.5: status then reads the nearest indexed ancestor, and init exits 1 saying the
  # file cannot be rebuilt in place.
  rm "$BATS_TEST_TMPDIR/stubs/codegraph"
  command -v codegraph >/dev/null || skip "no codegraph installed"
  local checkout=$BATS_TEST_TMPDIR/checkout
  mkdir -p "$checkout/sub"
  printf '%s\n' 'export function hello() {' '  return 1;' '}' >"$checkout/greet.ts"
  printf '%s\n' 'export function more() {' '  return 2;' '}' >"$checkout/sub/more.ts"
  CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph init "$checkout" >/dev/null 2>&1 </dev/null
  PROJECT=$checkout/sub
  mkdir -p "$PROJECT/.codegraph"
  CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph init "$PROJECT" >/dev/null 2>&1 </dev/null
  head -c 4096 /dev/urandom >"$PROJECT/.codegraph/codegraph.db"
  head -c 2048 /dev/urandom >"$PROJECT/.codegraph/codegraph.db-wal"
  cd "$PROJECT"
  AGENT_TEAM_ROLE=builder run_bin -0 --separate-stderr hooks/codegraph-sync --before-launch "$PROJECT"
  assert_equal "$output" "CodeGraph: this worktree's index could not be opened, so it was moved aside to .codegraph/codegraph.db.unreadable and is built again."
  [[ -s $PROJECT/.codegraph/codegraph.db.unreadable && -s $PROJECT/.codegraph/codegraph.db-wal.unreadable ]]
  assert_equal "$(CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1 codegraph status --json "$PROJECT" | jq -c '[.projectPath, .fileCount]')" "[\"$PROJECT\",1]"
}
