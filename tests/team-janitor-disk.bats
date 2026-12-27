#!/usr/bin/env bats
# team-janitor disk: the sweep of the home directory's caches, run for real against a fixture jobs
# tree under the sandbox's HOME ($JOBS, never the real ~/.claude/jobs). Each job is a directory of
# 8 hex digits with a state.json and a tmp holding a file; the ledger's launches say whose it is,
# and the stub claude answers `agents --json --all` from $BATS_TEST_TMPDIR/sessions.json. Each test
# asserts on what is left on disk, on what the run printed, on the day's file and on the record. A
# live tmp is held by a real background sleep, stopped by its pid.

load helpers/common

setup() {
  sandbox
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  JOBS=$HOME/.claude/jobs
  mkdir -p "$JOBS"
  STATE=$HOME/.local/state/agent-team
  DAY_FILE=$STATE/janitor/disk-$(date +%F).md
  RECORD=$STATE/janitor/disk.json
  # The fixture registry holds no project with the rust toolkit, so the Rust part has nothing to
  # read until rust_registry gives it one.
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The Go build cache is a fixture of the test's own, absent until go_cache makes it.
  GC=$BATS_TEST_TMPDIR/go-build
  export TEAM_GO_CACHE=$GC
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  stub_script claude <<'EOF'
if [[ $* == 'agents --json --all' ]]; then
  if [[ -e $BATS_TEST_TMPDIR/agents.fail ]]; then
    echo "agents: the background service did not answer" >&2
    exit 1
  fi
  cat "$BATS_TEST_TMPDIR/sessions.json"
  exit 0
fi
exit 3
EOF
}

teardown() {
  stop_background
  chmod -R u+rw "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# Note the process just started in the background ($!), for stop_background.
started() {
  echo "$!" >>"$BATS_TEST_TMPDIR/background"
}

# Stop each background process a test noted, by its pid, and wait for it.
stop_background() {
  local pid
  [[ -f $BATS_TEST_TMPDIR/background ]] || return 0
  while read -r pid; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done <"$BATS_TEST_TMPDIR/background"
  rm -f "$BATS_TEST_TMPDIR/background"
}

# running <pid> <text>: wait until the background process <pid> runs the command whose line holds
# <text>, since until then it is still the test's own shell.
running() {
  wait_for_condition 10 "process $1 to run '$2'" runs_command "$1" "$2"
}

# job <id> [<minutes since its last change>]: a job directory whose state.json was updated
# <minutes> ago (5), and whose tmp, mode 700, holds a 2 MB file and a directory with a read-only
# file in it.
job() {
  local dir=$JOBS/$1
  mkdir -p "$dir/tmp/shots"
  chmod 700 "$dir/tmp"
  head -c 2097152 /dev/zero >"$dir/tmp/data"
  echo shot >"$dir/tmp/shots/one.png"
  chmod -R a-w "$dir/tmp/shots"
  jq -n --arg at "$(date -u -d "${2:-5} minutes ago" +%FT%T.000Z)" '{state: "done", updatedAt: $at}' >"$dir/state.json"
}

# launch <task> <role> <id>: the task opened and a launch of <role> with session <id> in the ledger.
launch() {
  grep -q "\"task\":\"$1\",\"event\":\"opened\"" "$TEAM_HOME/ledger.jsonl" || opened_task "$1"
  jq -cn --arg task "$1" --arg role "$2" --arg id "$3" \
    '{ts: "2026-01-02T00:00:00Z", task: $task, event: "launch", role: $role, session: $id, worktree: "/w/\($task)", toolkits: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# closed <task>: the task closed in the ledger.
closed() {
  jq -cn --arg task "$1" '{ts: "2026-01-03T00:00:00Z", task: $task, event: "closed", archive: [], returned: [], kept: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# listed <id> <state> [<pid> [<cwd>]]: Claude Code lists job <id> in <state>, with <pid> when
# given, working in <cwd> (/w).
listed() {
  jq --arg id "$1" --arg state "$2" --arg pid "${3:-}" --arg cwd "${4:-/w}" \
    '. + [{id: $id, cwd: $cwd, kind: "background", startedAt: 1761100000000, sessionId: "\($id)-0000-0000-0000-000000000000",
      state: $state} + (if $pid == "" then {} else {pid: ($pid | tonumber)} end)]' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.new"
  mv "$BATS_TEST_TMPDIR/sessions.new" "$BATS_TEST_TMPDIR/sessions.json"
}

# The kilobytes du counts in the tmps of jobs <id>..., summed, as the run measures them before it
# clears them: kb_of <id>...
kb_of() {
  local id total=0 kb
  for id in "$@"; do
    kb=$(du -sk "$JOBS/$id/tmp" | cut -f 1)
    total=$((total + kb))
  done
  echo "$total"
}

# count_tools <cmd>...: from here on, each run logs its calls of each <cmd>, which still runs.
count_tools() {
  local cmd
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  for cmd in "$@"; do
    printf 'exec %q "$@"\n' "$(command -v "$cmd")" | stub_script "$cmd"
  done
  stub_command "$@"
}

# calls_of_dry_run <cmd>...: how many times a dry run calls each <cmd>, as "<cmd> <n>" lines, its
# output left in $dry.
calls_of_dry_run() {
  local cmd
  for cmd in "$@"; do rm -f "$STUB_CALLS/$cmd.log"; done
  run_bin -0 team-janitor disk --dry-run
  dry=$output
  for cmd in "$@"; do echo "$cmd $(stub_calls "$cmd" | wc -l)"; done
}

# Whether job <id>'s tmp is there, empty, with its mode 700 kept.
cleared() {
  [[ -d $JOBS/$1/tmp && $(stat -c %a "$JOBS/$1/tmp") == 700 ]] || { echo "the tmp of $1 is gone or its mode changed" >&2; return 1; }
  assert_equal "$(find "$JOBS/$1/tmp" -mindepth 1)" ""
}

# Whether job <id>'s tmp still holds its two entries.
kept() {
  [[ -f $JOBS/$1/tmp/data && -f $JOBS/$1/tmp/shots/one.png ]] || { echo "the tmp of $1 lost its entries" >&2; return 1; }
}

# split_dry: take the dry run's last line off $output, into $counts (what it looked at) and $cpu
# (its split, each figure as <s>), so a test compares the lines above it.
split_dry() {
  local last=${lines[-1]}
  counts=${last%%; cpu: *}
  cpu=$(sed -E 's/[0-9]+\.[0-9]{3} s/<s>/g' <<<"${last#"$counts; "}")
  output=${output%"$last"}
  output=${output%$'\n'}
}

@test "team-janitor disk clears the tmp of a closed task's session, keeping the directory, and records it" {
  launch T422 builder 0f178ea8
  closed T422
  job 0f178ea8
  listed 0f178ea8 "done"
  local kb
  kb=$(kb_of 0f178ea8)

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T422's builder 0f178ea8 (2 MB; T422 is closed)"
  assert_equal "$stderr" ""
  cleared 0f178ea8
  # The job's own files are left to Claude Code.
  [[ -f $JOBS/0f178ea8/state.json ]]
  assert_equal "$(head -n 1 "$DAY_FILE")" "# Disk cleared on home-pc, $(date +%F)"
  grep -Eq "^- [0-9]{2}:[0-9]{2} cleared the job tmp of T422's builder 0f178ea8 \(2 MB; T422 is closed\)$" "$DAY_FILE"
  assert_equal "$(jq -c '{schema, ok, go, jobs}' "$RECORD")" \
    '{"schema":"team-disk/1","ok":true,"go":{"path":null,"kb":null,"cap_kb":10485760,"trimmed_today":{"entries":0,"kb":0},"over_cap_said":null},"jobs":{"cleared_today":{"count":1,"kb":'"$kb"'}}}'

  # The next run has nothing to clear and prints nothing.
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
}

@test "team-janitor disk clears an open task's session that is not listed, stopped, or done or failed and idle past 24 hours" {
  launch T9 builder aaaa0001
  launch T9 reviewer aaaa0002
  launch T9 planner aaaa0003
  launch T9 builder aaaa0004
  launch T9 builder aaaa0005
  job aaaa0001
  job aaaa0002
  listed aaaa0002 stopped
  job aaaa0003 $((25 * 60))
  listed aaaa0003 "done"
  job aaaa0004 $((26 * 60 + 10))
  listed aaaa0004 failed
  # Settled 23 hours ago: kept.
  job aaaa0005 $((23 * 60))
  listed aaaa0005 "done"
  local kb
  kb=$(kb_of aaaa0001 aaaa0002 aaaa0003 aaaa0004)

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder aaaa0001 (2 MB; not listed by Claude Code)
cleared the job tmp of T9's reviewer aaaa0002 (2 MB; stopped)
cleared the job tmp of T9's planner aaaa0003 (2 MB; done and idle 25 h)
cleared the job tmp of T9's builder aaaa0004 (2 MB; failed and idle 26 h)"
  assert_equal "$stderr" ""
  cleared aaaa0001
  cleared aaaa0002
  cleared aaaa0003
  cleared aaaa0004
  kept aaaa0005
  assert_equal "$(jq -c .jobs.cleared_today "$RECORD")" '{"count":4,"kb":'"$kb"'}'
}

@test "team-janitor disk keeps a working, blocked, unknown-state, pid-holding or unreadable-state session, whatever its age" {
  launch T9 builder bbbb0001
  launch T9 builder bbbb0002
  launch T9 builder bbbb0003
  launch T9 builder bbbb0004
  launch T9 builder bbbb0005
  launch T8 builder bbbb0006
  closed T8
  local old=$((3 * 24 * 60))
  job bbbb0001 "$old"
  listed bbbb0001 working
  job bbbb0002 "$old"
  listed bbbb0002 blocked
  job bbbb0003 "$old"
  listed bbbb0003 resting
  # Listed with a pid, even settled long ago: a process runs it.
  job bbbb0004 "$old"
  listed bbbb0004 "done" 4242
  # No readable state.json: kept, even unlisted.
  job bbbb0005 "$old"
  rm "$JOBS/bbbb0005/state.json"
  # Even a closed task's session is kept while it has a pid.
  job bbbb0006 "$old"
  listed bbbb0006 "done" 4243

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  for id in bbbb0001 bbbb0002 bbbb0003 bbbb0004 bbbb0005 bbbb0006; do kept "$id"; done
}

@test "team-janitor disk reads a job's last change from state.json's mtime when it has no updatedAt" {
  launch T9 builder cccc0001
  launch T9 builder cccc0002
  job cccc0001
  echo '{"state": "done"}' >"$JOBS/cccc0001/state.json"
  touch -d '30 hours ago' "$JOBS/cccc0001/state.json"
  listed cccc0001 "done"
  job cccc0002
  echo 'not json' >"$JOBS/cccc0002/state.json"
  touch -d '2 hours ago' "$JOBS/cccc0002/state.json"
  listed cccc0002 "done"

  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder cccc0001 (2 MB; done and idle 30 h)"
  kept cccc0002
}

@test "the 24 hours of TEAM_DISK_JOB_IDLE_MINUTES is a whole number of minutes" {
  launch T9 builder cccc0003
  job cccc0003 90
  listed cccc0003 "done"

  TEAM_DISK_JOB_IDLE_MINUTES=60 run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder cccc0003 (2 MB; done and idle 90 min)"

  TEAM_DISK_JOB_IDLE_MINUTES=soon run_bin -1 team-janitor disk
  assert_contains "$output" "TEAM_DISK_JOB_IDLE_MINUTES is 'soon', not a whole number of minutes"
}

@test "team-janitor disk never touches a session no planner, builder or reviewer launch names" {
  # The coordinator's, the assistant's and Daniel's own have no launch; an ops session's is the
  # ops role's, left to team-ops-end.
  launch T7 ops dddd0001
  closed T7
  job dddd0001
  job dddd0002
  job dddd0003
  listed dddd0003 stopped

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  kept dddd0001
  kept dddd0002
  kept dddd0003
}

@test "team-janitor disk keeps a tmp a live process names and clears its twin once the process ended" {
  launch T9 builder eeee0001
  launch T9 builder eeee0002
  job eeee0001 $((2 * 24 * 60))
  listed eeee0001 "done"
  job eeee0002 $((2 * 24 * 60))
  listed eeee0002 "done"
  (cd "$JOBS/eeee0001/tmp" && exec sleep 300) >/dev/null 2>&1 3>&- &
  started
  running "$!" "sleep 300"

  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder eeee0002 (2 MB; done and idle 48 h)"
  kept eeee0001

  stop_background
  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder eeee0001 (2 MB; done and idle 48 h)"
}

@test "team-janitor disk never follows a link and skips a name that is not 8 lowercase hex digits" {
  launch T9 builder ffff0001
  launch T9 builder ffff0002
  launch T9 builder ffff0003
  local target=$BATS_TEST_TMPDIR/target
  mkdir -p "$target/tmp"
  echo keep >"$target/tmp/file"
  echo '{"state": "done", "updatedAt": "2026-01-01T00:00:00Z"}' >"$target/state.json"
  # A job directory that is a link to another directory.
  ln -s "$target" "$JOBS/ffff0001"
  # A tmp that is a link.
  mkdir "$JOBS/ffff0002"
  echo '{"state": "done", "updatedAt": "2026-01-01T00:00:00Z"}' >"$JOBS/ffff0002/state.json"
  ln -s "$target/tmp" "$JOBS/ffff0002/tmp"
  # Names not a job's.
  job FFFF0003
  job ffff00031

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  [[ -f $target/tmp/file ]]
  kept FFFF0003
  kept ffff00031
}

# log_ledger_lines: from here on, each jq that runs a program over the ledger's events logs how many
# lines it is given, the lines of its last argument, to $STUB_CALLS/ledger-lines.
log_ledger_lines() {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  command -v jq >"$STUB_FIXTURES/jq.real"
  stub_command jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
[[ "$*" != *'| ledger_events | '* ]] || wc -l <"${!#}" >>"$STUB_CALLS/ledger-lines"
exec "$real" "$@"
STUB
}

@test "team-janitor disk parses only the ledger's launches and closings, and takes a session's task from its last launch" {
  local id
  launch T41 builder bcbc0001
  launch T42 planner bcbc0002
  launch T43 reviewer bcbc0003
  # Launched for two tasks: one session last for the open T42, the other last for the closed T41.
  launch T41 builder bcbc0004
  launch T42 builder bcbc0004
  launch T42 builder bcbc0005
  launch T41 reviewer bcbc0005
  for id in T41 T42 T43; do
    jq -cn --arg task "$id" 'range(40) | {ts: "2026-01-02T12:00:00Z", task: $task, event: "note", text: "note \(.)"}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
  closed T41
  # A torn closing line closes nothing.
  echo '{"ts":"2026-01-03T00:00:00Z","task":"T43","event":"closed","reason":"to' >>"$TEAM_HOME/ledger.jsonl"
  for id in 1 2 3 4 5; do
    job "bcbc000$id"
    listed "bcbc000$id" working
  done
  log_ledger_lines

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T41's builder bcbc0001 (2 MB; T41 is closed)
cleared the job tmp of T41's reviewer bcbc0005 (2 MB; T41 is closed)"
  assert_equal "$stderr" ""
  for id in 1 5; do cleared "bcbc000$id"; done
  for id in 2 3 4; do kept "bcbc000$id"; done
  # The seven launches and the two closing lines, of 135 lines.
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 135
  assert_equal "$(<"$STUB_CALLS/ledger-lines")" 9
}

@test "team-janitor disk reads the whole ledger when the filter of its lines fails, says so, and clears what it does today" {
  launch T51 builder bdbd0001
  closed T51
  launch T52 builder bdbd0002
  job bdbd0001
  job bdbd0002
  listed bdbd0001 working
  listed bdbd0002 working
  log_ledger_lines
  fails_on_call stat %s
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T51's builder bdbd0001 (2 MB; T51 is closed)"
  assert_equal "$stderr" "team-janitor: ledger_read: the filter of the ledger's lines failed: reading all of it"
  cleared bdbd0001
  kept bdbd0002
  [[ -s $STUB_CALLS/stat.failed ]]
  assert_equal "$(<"$STUB_CALLS/ledger-lines")" 7
}

@test "a session list or ledger that cannot be read clears nothing and exits 1 saying why" {
  launch T9 builder abab0001
  job abab0001
  touch "$BATS_TEST_TMPDIR/agents.fail"

  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" "team-janitor: claude agents --json --all failed: agents: the background service did not answer, so no job tmp was cleared"
  kept abab0001
  assert_equal "$(jq .ok "$RECORD")" false

  # A list that is not one.
  rm "$BATS_TEST_TMPDIR/agents.fail"
  echo '{"error": "nope"}' >"$BATS_TEST_TMPDIR/sessions.json"
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$stderr" "team-janitor: claude agents --json --all printed no list of sessions, so no job tmp was cleared"
  kept abab0001

  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  mv "$TEAM_HOME/ledger.jsonl" "$TEAM_HOME/ledger.moved"
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$stderr" "team-janitor: could not read the ledger, $TEAM_HOME/ledger.jsonl, so no job tmp was cleared"
  kept abab0001

  mv "$TEAM_HOME/ledger.moved" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder abab0001 (2 MB; not listed by Claude Code)"
}

@test "a broken session list or ledger fails the run on a quiet machine too, with nothing to clear" {
  mv "$TEAM_HOME/ledger.jsonl" "$TEAM_HOME/ledger.moved"
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" "team-janitor: could not read the ledger, $TEAM_HOME/ledger.jsonl, so no job tmp was cleared"
  mv "$TEAM_HOME/ledger.moved" "$TEAM_HOME/ledger.jsonl"

  touch "$BATS_TEST_TMPDIR/agents.fail"
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" "team-janitor: claude agents --json --all failed: agents: the background service did not answer, so no job tmp was cleared"
  assert_equal "$(jq .ok "$RECORD")" false
}

@test "a clearing that fails is said on stderr, fails the run, and the other jobs go on" {
  launch T9 builder acac0001
  launch T9 builder acac0002
  job acac0001
  job acac0002
  fails_on_call rm acac0001
  local kb
  kb=$(kb_of acac0002)

  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder acac0002 (2 MB; not listed by Claude Code)"
  assert_equal "$stderr" "team-janitor: could not clear $JOBS/acac0001/tmp: no reason given"
  kept acac0001
  cleared acac0002
  assert_equal "$(jq -c '{ok, jobs}' "$RECORD")" '{"ok":false,"jobs":{"cleared_today":{"count":1,"kb":'"$kb"'}}}'
}

@test "team-janitor disk --dry-run says what it would clear, changes nothing and takes no lock" {
  launch T9 builder adad0001
  job adad0001
  local before
  # What the stub claude logs of its calls aside.
  before=$(files_state | grep -v " $STUB_CALLS/")

  run_bin -0 --separate-stderr team-janitor disk --dry-run
  split_dry
  assert_equal "$output" "would clear the job tmp of T9's builder adad0001 (2 MB; not listed by Claude Code)"
  assert_equal "$stderr" ""
  kept adad0001
  assert_equal "$(files_state | grep -v " $STUB_CALLS/")" "$before"
  [[ ! -e $STATE ]]
}

@test "a dry run of team-janitor disk ends with what it looked at and its CPU split, and a real run says neither" {
  # look <n> <m> <k>: a dry run's last line counts <n>, <m> and <k>.
  look() {
    run_bin -0 --separate-stderr team-janitor disk --dry-run
    assert_equal "$stderr" ""
    split_dry
    assert_equal "$counts" "looked at $1 job directories, asked $2 when they last changed, $3 of them for a done or failed session"
    assert_equal "$cpu" "cpu: ledger <s>, sessions <s>, jobs <s>, stores <s>, rest <s>"
  }
  look 0 0 0
  assert_equal "$output" ""

  # Done a moment ago: only the time keeps it.
  launch T9 builder abcd0001
  job abcd0001
  listed abcd0001 "done"
  look 1 1 1
  assert_equal "$output" ""

  # Looked at and not asked: no session of the team's, and an empty tmp. Not looked at: another
  # name.
  job abcd0002
  launch T9 builder abcd0003
  mkdir -p "$JOBS/abcd0003/tmp"
  job ABCD0004
  look 3 1 1

  # Never asked: a session with a pid, and one of a closed task.
  launch T9 builder abcd0005
  job abcd0005
  listed abcd0005 "done" 4242
  launch T8 builder abcd0006
  closed T8
  job abcd0006
  listed abcd0006 "done"
  look 5 1 1

  launch T9 builder abcd0007
  job abcd0007 $((25 * 60))
  listed abcd0007 failed
  look 6 2 2
  assert_equal "$output" "would clear the job tmp of T8's builder abcd0006 (2 MB; T8 is closed)
would clear the job tmp of T9's builder abcd0007 (2 MB; failed and idle 25 h)"

  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T8's builder abcd0006 (2 MB; T8 is closed)
cleared the job tmp of T9's builder abcd0007 (2 MB; failed and idle 25 h)"

  # A run that fails says it too.
  touch "$BATS_TEST_TMPDIR/agents.fail"
  run_bin -1 --separate-stderr team-janitor disk --dry-run
  split_dry
  assert_equal "$counts" "looked at 6 job directories, asked 0 when they last changed, 0 of them for a done or failed session"
}

@test "team-janitor disk starts no process for a job whose session holds a pid, however many there are" {
  count_tools find stat jq date
  local none i id
  calls_of_dry_run find stat jq date >"$BATS_TEST_TMPDIR/none"
  none=$(cat "$BATS_TEST_TMPDIR/none")
  for i in {10..29}; do
    id=aabbcc$i
    launch T9 builder "$id"
    job "$id" $((3 * 24 * 60))
    listed "$id" "done" 4242
  done

  calls_of_dry_run find stat jq date >"$BATS_TEST_TMPDIR/twenty"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/twenty")" "$none"
  assert_equal "$(stub_calls find | grep -cF "$JOBS")" 2
}

@test "team-janitor disk asks when a job last changed only for a done or failed session" {
  count_tools jq date
  local none
  calls_of_dry_run jq date >"$BATS_TEST_TMPDIR/none"
  none=$(cat "$BATS_TEST_TMPDIR/none")
  # A closed task's, one not listed and one stopped.
  launch T8 builder cdcd0001
  closed T8
  job cdcd0001
  listed cdcd0001 "done"
  launch T9 builder cdcd0002
  job cdcd0002
  launch T9 builder cdcd0003
  job cdcd0003
  listed cdcd0003 stopped
  calls_of_dry_run jq date >"$BATS_TEST_TMPDIR/known"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/known")" "$none"
  assert_equal "$(grep -c '^would clear' <<<"$dry")" 3

  # One done and one failed: one jq and one date each.
  launch T9 builder cdcd0004
  job cdcd0004 $((25 * 60))
  listed cdcd0004 "done"
  launch T9 builder cdcd0005
  job cdcd0005 $((25 * 60))
  listed cdcd0005 failed
  calls_of_dry_run jq date >"$BATS_TEST_TMPDIR/settled"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/settled")" "$(awk '{ print $1, $2 + 2 }' <<<"$none")"
  assert_equal "$(grep -c '^would clear' <<<"$dry")" 5
}

@test "team-janitor disk skips a tmp that is empty, unreadable or a file, and every job of another user's" {
  [[ $(id -u) != 0 ]] || skip "root reads every directory"
  local id
  # A name no array takes as a key, holding a tmp as a job does.
  mkdir -p "$JOBS/@/tmp/shots" "$JOBS/]/tmp/shots"
  for id in cece0001 cece0002 cece0003 cece0004; do
    launch T9 builder "$id"
    job "$id"
  done
  chmod -R u+w "$JOBS/cece0001/tmp" "$JOBS/cece0003/tmp"
  rm -r "${JOBS:?}/cece0001/tmp"/*
  chmod a-r "$JOBS/cece0002/tmp"
  rm -r "${JOBS:?}/cece0003/tmp"
  echo file >"$JOBS/cece0003/tmp"
  run_bin -0 --separate-stderr team-janitor disk --dry-run
  assert_equal "$stderr" ""
  split_dry
  assert_equal "$output" "would clear the job tmp of T9's builder cece0004 (2 MB; not listed by Claude Code)"

  # To another user, each job directory is someone else's.
  printf 'if [[ $* == -u ]]; then echo %s; else exec %q "$@"; fi\n' "$(($(id -u) + 1))" "$(command -v id)" >"$BATS_TEST_TMPDIR/id.sh"
  stub_script id <"$BATS_TEST_TMPDIR/id.sh"
  stub_command id
  run_bin -0 --separate-stderr team-janitor disk --dry-run
  assert_equal "$stderr" ""
  split_dry
  assert_equal "$output" ""
  assert_equal "${counts%%,*}" "looked at 0 job directories"
}

@test "team-janitor disk keeps a job whose state.json is missing, a link or unreadable, whatever its session's state" {
  [[ $(id -u) != 0 ]] || skip "root reads every file"
  local kind state n=0 id
  launch T8 planner cfcf0000
  for kind in missing link unreadable; do
    for state in closed unlisted stopped "done"; do
      n=$((n + 1))
      id=cfcf00$((n + 10))
      launch "$([[ $state == closed ]] && echo T8 || echo T9)" builder "$id"
      job "$id" $((3 * 24 * 60))
      case $state in
        closed) listed "$id" "done" ;;
        stopped | "done") listed "$id" "$state" ;;
      esac
      case $kind in
        missing) rm "$JOBS/$id/state.json" ;;
        link)
          mv "$JOBS/$id/state.json" "$BATS_TEST_TMPDIR/state-$id.json"
          ln -s "$BATS_TEST_TMPDIR/state-$id.json" "$JOBS/$id/state.json"
          ;;
        unreadable) chmod 000 "$JOBS/$id/state.json" ;;
      esac
    done
  done
  closed T8

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  for id in cfcf00{11..22}; do kept "$id"; done
}

@test "a second team-janitor disk while one holds the lock is skipped with exit 0" {
  launch T9 builder aeae0001
  job aeae0001
  mkdir -p "$STATE"
  (exec 9>"$STATE/disk.lock" && flock -n 9 && exec sleep 300) >/dev/null 2>&1 3>&- &
  started
  running "$!" "sleep 300"

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" "another team-janitor disk is running; skipped"
  assert_equal "$stderr" ""
  kept aeae0001
  [[ ! -e $RECORD ]]

  # A dry run only reads, so it waits on no one.
  run_bin -0 team-janitor disk --dry-run
  split_dry
  assert_equal "$output" "would clear the job tmp of T9's builder aeae0001 (2 MB; not listed by Claude Code)"

  stop_background
  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder aeae0001 (2 MB; not listed by Claude Code)"
}

@test "a process claude agents leaves running never holds the lock, so the next run still sweeps" {
  launch T9 builder afaf0001
  launch T9 builder afaf0002
  job afaf0001
  # The stub's agents call starts a process that outlives it with the descriptors it inherited,
  # as a background service Claude Code starts would.
  stub_script claude <<'EOF'
if [[ $* == 'agents --json --all' ]]; then
  sleep 300 >/dev/null 2>&1 3>&- &
  echo "$!" >>"$BATS_TEST_TMPDIR/background"
  echo '[]'
  exit 0
fi
exit 3
EOF

  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder afaf0001 (2 MB; not listed by Claude Code)"

  job afaf0002
  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder afaf0002 (2 MB; not listed by Claude Code)"
}

@test "the record adds up the day's clearings, starts again on a new day, and status reads it back, changing nothing" {
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c . <<<"$output")" \
    "{\"schema\":\"team-disk-status/1\",\"go\":{\"path\":null,\"kb\":null,\"cap_kb\":10485760,\"over_cap\":false,\"trimmed_today\":{\"entries\":0,\"kb\":0},\"none\":\"no Go build cache at $GC\"},"'"rust":{"kb":null,"cap_kb":41943040,"over_cap":false,"worktrees":0,"largest":null,"trimmed_today":{"dirs":0,"kb":0}},"jobs":{"cleared_today":{"count":0,"kb":0}},"last_run":null}'
  [[ ! -e $STATE ]]

  launch T9 builder afaf0001
  launch T9 builder afaf0002
  job afaf0001
  # Both jobs' tmps are alike, so the day's total is twice the first's.
  local kb
  kb=$(($(kb_of afaf0001) * 2))
  run_bin -0 team-janitor disk
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; no Rust build output; 1 job tmp cleared today (2 MB)"
  job afaf0002
  run_bin -0 team-janitor disk
  local at
  at=$(jq -r .at "$RECORD")
  [[ $at =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  local before
  before=$(files_state)
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; no Rust build output; 2 job tmps cleared today (4 MB)"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c '{jobs, last_run}' <<<"$output")" "{\"jobs\":{\"cleared_today\":{\"count\":2,\"kb\":$kb}},\"last_run\":\"$at\"}"
  assert_equal "$(files_state)" "$before"
  # Written whole: no temporary file is left beside it.
  assert_equal "$(find "$STATE/janitor" -name 'disk.json.*')" ""

  # A record of an earlier day counts nothing today.
  jq '.at = "2026-01-01T12:00:00Z"' "$RECORD" >"$RECORD.edit"
  mv "$RECORD.edit" "$RECORD"
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  run_bin -0 team-janitor disk
  assert_equal "$(jq -c .jobs.cleared_today "$RECORD")" '{"count":0,"kb":0}'
}

@test "a run after a half-cleared tmp clears the rest" {
  launch T9 builder baba0001
  job baba0001
  rm "$JOBS/baba0001/tmp/data"

  run_bin -0 team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder baba0001 (0 MB; not listed by Claude Code)"
  cleared baba0001
  jq -e . "$RECORD" >/dev/null
}

@test "team-janitor disk with no jobs root has nothing to do, and refuses an unknown argument" {
  rm -rf "${JOBS:?}"
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
  run_bin -2 team-janitor disk --now
  assert_contains "$output" "usage: team-janitor disk [--dry-run] | team-janitor disk status [--json]"
  run_bin -2 team-janitor disk status --yaml
  assert_contains "$output" "usage: team-janitor disk"
}

@test "team-janitor --help documents the disk subcommand" {
  run_bin -0 team-janitor --help
  assert_contains "$output" "team-janitor disk [--dry-run]"
  assert_contains "$output" "team-janitor disk status [--json]"
  assert_contains "$output" "cleared the job tmp of T422's builder 0f178ea8 (9.5 GiB; done and idle 26 h)"
  assert_contains "$output" "trimmed the Go build cache"
  assert_contains "$output" "TEAM_GO_CACHE_CAP_KB"
  assert_contains "$output" "TEAM_GO_CACHE_KEEP_MINUTES"
}

# The Go build cache part. A fixture cache at $GC holds Go's README and trim.txt and entries made
# by go_entry, each aged with touch -d; its sizes are read with du, as the run reads them.

# go_cache [<README first line>]: the fixture cache, with Go's README unless another first line is
# given, and trim.txt and testexpire.txt, all last modified 30 days ago.
go_cache() {
  mkdir -p "$GC"
  printf '%s\n%s\n' "${1:-This directory holds cached build artifacts from the Go build system.}" \
    'Run "go clean -cache" if the directory is getting too large.' >"$GC/README"
  echo 1763000000 >"$GC/trim.txt"
  echo 1763000000 >"$GC/testexpire.txt"
  touch -d '30 days ago' "$GC/README" "$GC/trim.txt" "$GC/testexpire.txt"
}

# go_entry <path under the cache> <kb> <minutes since last use>: a file of <kb> kilobytes, or with
# a trailing / a directory holding one, last modified <minutes> ago.
go_entry() {
  local path=$GC/${1%/}
  mkdir -p "${path%/*}"
  if [[ $1 == */ ]]; then
    mkdir -p "$path"
    head -c $(($2 * 1024)) /dev/zero >"$path/reapmain"
    touch -d "$3 minutes ago" "$path/reapmain"
  else
    head -c $(($2 * 1024)) /dev/zero >"$path"
  fi
  touch -d "$3 minutes ago" "$path"
}

# go_cap <kb>: the cap the runs of this test take (TEAM_GO_CACHE_CAP_KB).
go_cap() {
  export TEAM_GO_CACHE_CAP_KB=$1
}

# <kilobytes> as the run says a size below 1024 MB.
mb() {
  echo "$((($1 + 512) / 1024)) MB"
}

# The cache's kilobytes, as du counts them.
gc_kb() {
  du -sk "$GC" | cut -f 1
}

# The UTC minute an entry <path under the cache> was last modified, as the trim line names it.
used_at() {
  date -u -d "@$(stat -c %Y "$GC/$1")" +%FT%H:%MZ
}

# ten_old_two_new: ten 400 KB entries used 10 to 1 days ago, the oldest a -d directory, and two
# used in the last hour; and, all old, what is not an entry: a file of another name, an entry
# under a directory that is not two hex digits, an uppercase name, a link to a file outside the
# cache, and a two-hex directory that is a link to one outside it.
ten_old_two_new() {
  local i
  go_cache
  go_entry 0a/0a000001-d/ 400 $((10 * 1440))
  for i in 2 3 4 5 6 7 8 9; do go_entry "0$i/0${i}00000$i-a" 400 $(((11 - i) * 1440)); done
  go_entry 0b/0b000010-d 400 1440
  go_entry ff/ff000011-a 400 30
  go_entry ff/ff000012-d 400 50
  go_entry 0a/notes.txt 1 $((30 * 1440))
  go_entry zz/abcd-a 1 $((30 * 1440))
  go_entry 0a/ABCD-a 1 $((30 * 1440))
  mkdir -p "$BATS_TEST_TMPDIR/outside/dir"
  echo target >"$BATS_TEST_TMPDIR/outside/0c000001-a"
  echo target >"$BATS_TEST_TMPDIR/outside/dir/0d000001-a"
  touch -d '30 days ago' "$BATS_TEST_TMPDIR/outside/0c000001-a" "$BATS_TEST_TMPDIR/outside/dir/0d000001-a"
  mkdir -p "$GC/0c"
  ln -s "$BATS_TEST_TMPDIR/outside/0c000001-a" "$GC/0c/0c000001-a"
  ln -s "$BATS_TEST_TMPDIR/outside/dir" "$GC/0d"
  touch -h -d '30 days ago' "$GC/0c/0c000001-a" "$GC/0d"
}

# Whether what ten_old_two_new made that is not an entry is all there.
not_entries_kept() {
  local path
  for path in README trim.txt testexpire.txt 0a/notes.txt zz/abcd-a 0a/ABCD-a; do
    [[ -f $GC/$path ]] || { echo "$path is gone" >&2; return 1; }
  done
  [[ -L $GC/0c/0c000001-a && -L $GC/0d ]] || { echo "a link is gone" >&2; return 1; }
  [[ -f $BATS_TEST_TMPDIR/outside/0c000001-a && -f $BATS_TEST_TMPDIR/outside/dir/0d000001-a ]] ||
    { echo "a link's target is gone" >&2; return 1; }
}

@test "over its cap, team-janitor disk trims the Go build cache to 80% of it, least recently used first, keeping recent entries and what is not an entry" {
  ten_old_two_new
  local before cap after i
  before=$(gc_kb)
  # 1000 KB over the cap, so the trim to 80% of it takes the five oldest entries.
  cap=$((before - 1000))
  go_cap "$cap"
  # The newest of the five it removes.
  local since
  since=$(used_at 05/05000005-a)

  run_bin -0 --separate-stderr team-janitor disk
  after=$(gc_kb)
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "trimmed the Go build cache $GC from $(mb "$before") to $(mb "$after"): 5 entries unused since $since"
  ((after <= cap * 80 / 100))
  [[ ! -e $GC/0a/0a000001-d ]]
  for i in 2 3 4 5; do [[ ! -e $GC/0$i/0${i}00000$i-a ]]; done
  for i in 6 7 8 9; do [[ -f $GC/0$i/0${i}00000$i-a ]]; done
  [[ -f $GC/0b/0b000010-d && -f $GC/ff/ff000011-a && -f $GC/ff/ff000012-d ]]
  not_entries_kept
  grep -Eq "^- [0-9]{2}:[0-9]{2} trimmed the Go build cache $GC from " "$DAY_FILE"
  assert_equal "$(jq -c .go "$RECORD")" \
    "{\"path\":\"$GC\",\"kb\":$after,\"cap_kb\":$cap,\"trimmed_today\":{\"entries\":5,\"kb\":$((before - after))},\"over_cap_said\":null}"
  assert_equal "$(jq .ok "$RECORD")" true

  run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$after") of its $(mb "$cap") cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c .go <<<"$output")" \
    "{\"path\":\"$GC\",\"kb\":$after,\"cap_kb\":$cap,\"over_cap\":false,\"trimmed_today\":{\"entries\":5,\"kb\":$((before - after))},\"none\":null}"

  # Under the cap now, a second run trims nothing, and the day's total stands.
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
  assert_equal "$(jq -c .go.trimmed_today "$RECORD")" "{\"entries\":5,\"kb\":$((before - after))}"
}

@test "at or under its cap, the Go build cache is left whole and the run prints nothing; status says it against the cap" {
  ten_old_two_new
  local kb
  kb=$(gc_kb)
  go_cap "$kb"

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(gc_kb)" "$kb"
  [[ -d $GC/0a/0a000001-d ]]
  [[ ! -e $DAY_FILE ]]
  assert_equal "$(jq -c .go "$RECORD")" \
    "{\"path\":\"$GC\",\"kb\":$kb,\"cap_kb\":$kb,\"trimmed_today\":{\"entries\":0,\"kb\":0},\"over_cap_said\":null}"

  # Status measures the cache now, so a lower cap reads as over it, changing nothing.
  local before
  before=$(files_state)
  TEAM_GO_CACHE_CAP_KB=1024 run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$kb") of its 1 MB cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  TEAM_GO_CACHE_CAP_KB=1024 run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c '.go | {kb, cap_kb, over_cap}' <<<"$output")" "{\"kb\":$kb,\"cap_kb\":1024,\"over_cap\":true}"
  assert_equal "$(files_state)" "$before"
  assert_equal "$(gc_kb)" "$kb"
  # With its default cap, the line says 10.0 GiB.
  unset TEAM_GO_CACHE_CAP_KB
  run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$kb") of its 10.0 GiB cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
}

@test "when only recently used entries keep the Go build cache over its cap, the run says so once a local day, failing nothing" {
  local i
  go_cache
  go_entry 01/01000001-a 400 $((3 * 1440))
  go_entry 02/02000002-a 400 $((2 * 1440))
  for i in 3 4 5 6 7 8; do go_entry "0$i/0${i}00000$i-a" 400 30; done
  local before cap since after
  before=$(gc_kb)
  # Removing both old entries still leaves it over the cap.
  cap=$((before - 4 * 400))
  go_cap "$cap"
  since=$(used_at 02/02000002-a)

  run_bin -0 --separate-stderr team-janitor disk
  after=$(gc_kb)
  assert_equal "$stderr" ""
  assert_equal "$output" "trimmed the Go build cache $GC from $(mb "$before") to $(mb "$after"): 2 entries unused since $since
the Go build cache $GC holds $(mb "$after"), over its $(mb "$cap") cap, the rest used in the last 2 h; kept"
  for i in 3 4 5 6 7 8; do [[ -f $GC/0$i/0${i}00000$i-a ]]; done
  grep -Fq "over its $(mb "$cap") cap, the rest used in the last 2 h; kept" "$DAY_FILE"
  assert_equal "$(jq -r .go.over_cap_said "$RECORD")" "$(date +%F)"
  assert_equal "$(jq .ok "$RECORD")" true

  # Said once a day: the next run is quiet.
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
  assert_equal "$(jq -r .go.over_cap_said "$RECORD")" "$(date +%F)"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq .go.over_cap <<<"$output")" true

  # Said on an earlier day: said again.
  jq '.go.over_cap_said = "2026-01-01"' "$RECORD" >"$RECORD.edit"
  mv "$RECORD.edit" "$RECORD"
  run_bin -0 team-janitor disk
  assert_equal "$output" "the Go build cache $GC holds $(mb "$after"), over its $(mb "$cap") cap, the rest used in the last 2 h; kept"

  # TEAM_GO_CACHE_KEEP_MINUTES replaces the 2 hours: kept for 10 minutes only, the rest may go.
  TEAM_GO_CACHE_KEEP_MINUTES=10 run_bin -0 team-janitor disk
  assert_contains "$output" "trimmed the Go build cache $GC from "
  (($(gc_kb) <= cap * 80 / 100))
}

@test "a directory without Go's README is not trimmed: the run names it, exits 1, and the job part still runs" {
  launch T9 builder abab0001
  job abab0001
  mkdir -p "$GC/01"
  head -c 409600 /dev/zero >"$GC/01/01000001-a"
  touch -d '3 days ago' "$GC/01/01000001-a"
  go_cap 1

  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" "cleared the job tmp of T9's builder abab0001 (2 MB; not listed by Claude Code)"
  assert_equal "$stderr" "team-janitor: $GC is not a Go build cache (no Go README); not trimmed"
  [[ -f $GC/01/01000001-a ]]
  assert_equal "$(jq -c '{ok, path: .go.path}' "$RECORD")" '{"ok":false,"path":null}'
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC (no Go README); no Rust build output; 1 job tmp cleared today (2 MB)"

  # A README of another first line is no Go README either.
  go_cache "This directory holds something else."
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$stderr" "team-janitor: $GC is not a Go build cache (no Go README); not trimmed"
  [[ -f $GC/01/01000001-a ]]
}

@test "a session list that cannot be read still lets the Go part trim, and the run exits 1" {
  launch T9 builder abab0002
  job abab0002
  touch "$BATS_TEST_TMPDIR/agents.fail"
  go_cache
  go_entry 01/01000001-a 400 $((3 * 1440))
  go_entry 02/02000002-a 400 $((2 * 1440))
  go_cap $(($(gc_kb) - 400))

  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$output" "trimmed the Go build cache $GC from "
  assert_contains "$stderr" "so no job tmp was cleared"
  kept abab0002
  [[ ! -e $GC/01/01000001-a ]]
  assert_equal "$(jq -c '{ok, entries: .go.trimmed_today.entries}' "$RECORD")" '{"ok":false,"entries":2}'
}

@test "team-janitor disk --dry-run says what it would trim and removes nothing" {
  ten_old_two_new
  local before cap old i
  before=$(gc_kb)
  cap=$((before - 1000))
  go_cap "$cap"
  # The five oldest entries' kilobytes, as the trim counts them.
  old=$(du -sk "$GC/0a/0a000001-d" "$GC"/0[2-5]/0[2-5]00000[2-5]-a | awk '{ kb += $1 } END { print kb }')
  local since
  since=$(used_at 05/05000005-a)

  run_bin -0 --separate-stderr team-janitor disk --dry-run
  split_dry
  assert_equal "$stderr" ""
  assert_equal "$output" "would trim the Go build cache $GC from $(mb "$before") to $(mb $((before - old))): 5 entries unused since $since"
  assert_equal "$(gc_kb)" "$before"
  for i in 2 3 4 5; do [[ -f $GC/0$i/0${i}00000$i-a ]]; done
  [[ ! -e $STATE ]]
}

@test "the Go build cache is TEAM_GO_CACHE, else go env GOCACHE, else Go's default; off, empty or missing is no Go build cache and no failure" {
  stub_command go
  stub_script go <<'STUB'
if [[ $* == 'env GOCACHE' ]]; then
  [[ ! -e $BATS_TEST_TMPDIR/go.fail ]] || exit 1
  cat "$BATS_TEST_TMPDIR/gocache"
  exit 0
fi
exit 3
STUB
  go_cache
  echo "$BATS_TEST_TMPDIR/from-go-env" >"$BATS_TEST_TMPDIR/gocache"

  # TEAM_GO_CACHE wins over go env.
  run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$(gc_kb)") of its 10.0 GiB cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  # Set but empty, it is off.
  TEAM_GO_CACHE='' run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache (GOCACHE is off); no Rust build output; 0 job tmps cleared today (0 MB)"

  unset TEAM_GO_CACHE
  echo "$GC" >"$BATS_TEST_TMPDIR/gocache"
  run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$(gc_kb)") of its 10.0 GiB cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  # go env names the cache the run trims too.
  go_entry 01/01000001-a 400 $((3 * 1440))
  go_entry 02/02000002-a 400 $((2 * 1440))
  TEAM_GO_CACHE_CAP_KB=$(($(gc_kb) - 400)) run_bin -0 team-janitor disk
  assert_contains "$output" "trimmed the Go build cache $GC from "
  [[ ! -e $GC/01/01000001-a ]]

  echo off >"$BATS_TEST_TMPDIR/gocache"
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c .go <<<"$output")" \
    '{"path":null,"kb":null,"cap_kb":10485760,"over_cap":false,"trimmed_today":{"entries":2,"kb":'"$(jq .go.trimmed_today.kb "$RECORD")"'},"none":"no Go build cache (GOCACHE is off)"}'
  : >"$BATS_TEST_TMPDIR/gocache"
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache (GOCACHE is off); no Rust build output; 0 job tmps cleared today (0 MB)"

  # Where go env does not answer, Go's own default: GOCACHE, else the user cache directory.
  touch "$BATS_TEST_TMPDIR/go.fail"
  stub_command uname
  stub_reply uname Linux
  GOCACHE=$GC run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(mb "$(gc_kb)") of its 10.0 GiB cap at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
  XDG_CACHE_HOME=$BATS_TEST_TMPDIR/xdg run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $HOME/.cache/go-build; no Rust build output; 0 job tmps cleared today (0 MB)"
  XDG_CACHE_HOME=$BATS_TEST_TMPDIR/xdg run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $BATS_TEST_TMPDIR/xdg/go-build; no Rust build output; 0 job tmps cleared today (0 MB)"
  as_macos
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $HOME/Library/Caches/go-build; no Rust build output; 0 job tmps cleared today (0 MB)"
}

@test "the Go cap and keep window are whole numbers" {
  TEAM_GO_CACHE_CAP_KB=10G run_bin -1 team-janitor disk
  assert_contains "$output" "TEAM_GO_CACHE_CAP_KB is '10G', not a whole number of kilobytes"
  TEAM_GO_CACHE_CAP_KB=10G run_bin -1 team-janitor disk status
  assert_contains "$output" "TEAM_GO_CACHE_CAP_KB is '10G'"
  TEAM_GO_CACHE_KEEP_MINUTES=2h run_bin -1 team-janitor disk
  assert_contains "$output" "TEAM_GO_CACHE_KEEP_MINUTES is '2h', not a whole number of minutes"
}

# The Rust part. The registry is a sandbox one of two projects, rusty (the rust toolkit, a git pool
# of worktrees 1 and 2) and plain (no toolkit), under the sandbox's HOME; a profile directory is a
# fixture of real bytes (head -c, never sparse) under a slot's target/, aged with touch -d, and the
# runs take a cap of a few hundred kilobytes (TEAM_RUST_TARGET_CAP_KB). No build runs.

# rust_registry: the sandbox registry, in place of the fixture one.
rust_registry() {
  local name toolkits
  : >"$TEAM_HOME/projects.toml"
  for name in rusty plain; do
    toolkits='[]'
    [[ $name != rusty ]] || toolkits='["rust"]'
    cat >>"$TEAM_HOME/projects.toml" <<TOML
[$name]
repo = "o/$name"
path = "projects/$name"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = $toolkits

[$name.pool]
provider = "git"
slots = ["projects/$name/.claude/worktrees/1", "projects/$name/.claude/worktrees/2"]

TOML
  done
  RUSTY=$HOME/projects/rusty
}

# rust_dir <worktree> <profile> <kb> <minutes since its last build> [<project>]: the profile
# directory <profile> under the <project>'s (rusty) worktree <worktree>'s target/, with cargo's
# lock file and <kb> kilobytes in deps/, all last modified <minutes> ago.
rust_dir() {
  local dir=$HOME/projects/${5:-rusty}/.claude/worktrees/$1/target/$2
  mkdir -p "$dir/deps"
  : >"$dir/.cargo-lock"
  head -c $(($3 * 1024)) /dev/zero >"$dir/deps/libx.rlib"
  find "$dir" -exec touch -d "$4 minutes ago" {} +
}

# The path of profile directory <profile> in rusty's worktree <worktree>.
rust_path() {
  echo "$RUSTY/.claude/worktrees/$1/target/$2"
}

# rust_kb: the kilobytes du counts in every profile directory of rusty, as the run reads them.
rust_kb() {
  local kb=0 dir
  for dir in "$RUSTY"/.claude/worktrees/*/target/*/; do
    [[ -f $dir/.cargo-lock ]] || continue
    kb=$((kb + $(du -sk "$dir" | cut -f 1)))
  done
  echo "$kb"
}

# rust_cap <kb>: the cap the runs of this test take (TEAM_RUST_TARGET_CAP_KB).
rust_cap() {
  export TEAM_RUST_TARGET_CAP_KB=$1
}

# rust_readlink_killed <link>: builds of worktrees 1 and 2 over their cap, a test run working in
# worktree 1, and a readlink that is killed once it is given a /proc/<pid>/<link>.
rust_readlink_killed() {
  local real
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  rust_cap $(($(rust_kb) * 3 / 4))
  # A test run at the worktree's root: no session lists it and it names no path under target/.
  (cd "$RUSTY/.claude/worktrees/1" && exec sleep 304) >/dev/null 2>&1 3>&- &
  started
  running "$!" 'sleep 304'
  real=$(command -v readlink)
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command readlink
  stub_script readlink <<EOF
for arg in "\$@"; do
  [[ \$arg != /proc/*/$1 ]] || kill -KILL \$\$
done
exec '$real' "\$@"
EOF
}

# The UTC minute profile directory <path> was last built, as the trim line names it.
built_at() {
  date -u -d "@$(find "$1" -maxdepth 3 -printf '%T@\n' | sort -n | tail -n 1 | cut -d . -f 1)" +%FT%H:%MZ
}

# seven_dirs: seven 400 KB profile directories in rusty's two worktrees, built 5, 4, 3 and 2 days
# ago (1/debug, 1/release, 2/debug, 2/release), 1 day ago (2/bench), 30 minutes ago (1/check), and
# one (1/deep) that is 6 days old with every directory in it but holds a file built just now, three
# levels in, so only a search that deep finds it new.
seven_dirs() {
  rust_registry
  rust_dir 1 debug 400 $((5 * 1440))
  rust_dir 1 release 400 $((4 * 1440))
  rust_dir 2 debug 400 $((3 * 1440))
  rust_dir 2 release 400 $((2 * 1440))
  rust_dir 2 bench 400 1440
  rust_dir 1 check 400 30
  rust_dir 1 deep 400 $((6 * 1440))
  mkdir -p "$(rust_path 1 deep)/build/pkg"
  echo new >"$(rust_path 1 deep)/build/pkg/new"
  # Aged with touch -d too, so the file is built just now on the clock the test runs under; the
  # directories last, since writing into them made them new.
  touch -d '1 minute ago' "$(rust_path 1 deep)/build/pkg/new"
  touch -d '6 days ago' "$(rust_path 1 deep)/build/pkg" "$(rust_path 1 deep)/build" "$(rust_path 1 deep)"
}

@test "over its cap, team-janitor disk trims Rust build output to 80% of it, oldest build first, keeping what was built in the last 2 hours" {
  seven_dirs
  local before cap after since paths
  before=$(rust_kb)
  # 1000 KB over the cap, so the trim to 80% of it takes the four oldest profile directories.
  cap=$((before - 1000))
  rust_cap "$cap"
  since=$(built_at "$(rust_path 2 release)")
  paths="$(rust_path 1 debug), $(rust_path 1 release), $(rust_path 2 debug), $(rust_path 2 release)"

  run_bin -0 --separate-stderr team-janitor disk
  after=$(rust_kb)
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "trimmed Rust build output from $(mb "$before") to $(mb "$after"): 4 build directories unused since $since ($paths)"
  ((after <= cap * 80 / 100))
  [[ ! -e $(rust_path 1 debug) && ! -e $(rust_path 1 release) && ! -e $(rust_path 2 debug) && ! -e $(rust_path 2 release) ]]
  # The newest build, the one a file three levels in made newest, and the rest of the old stay.
  [[ -f $(rust_path 2 bench)/.cargo-lock && -f $(rust_path 1 check)/.cargo-lock && -f $(rust_path 1 deep)/build/pkg/new ]]
  # The worktrees and their target/ directories are not entries.
  [[ -d $RUSTY/.claude/worktrees/1/target && -d $RUSTY/.claude/worktrees/2/target ]]
  assert_equal "$(find "$RUSTY" -name '.team-janitor-trim.*')" ""
  grep -Eq "^- [0-9]{2}:[0-9]{2} trimmed Rust build output from " "$DAY_FILE"
  assert_equal "$(jq -c .rust "$RECORD")" \
    "{\"kb\":$after,\"cap_kb\":$cap,\"worktrees\":2,\"largest\":{\"worktree\":\"$RUSTY/.claude/worktrees/1\",\"kb\":$(($(du -sk "$(rust_path 1 check)" | cut -f 1) + $(du -sk "$(rust_path 1 deep)" | cut -f 1)))},\"trimmed_today\":{\"dirs\":4,\"kb\":$((before - after))},\"over_cap_said\":null}"
  assert_equal "$(jq .ok "$RECORD")" true

  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; Rust build output $(mb "$after") of its $(mb "$cap") cap in 2 worktrees; 0 job tmps cleared today (0 MB)"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c .rust <<<"$output")" \
    "{\"kb\":$after,\"cap_kb\":$cap,\"over_cap\":false,\"worktrees\":2,\"largest\":$(jq -c .rust.largest "$RECORD"),\"trimmed_today\":{\"dirs\":4,\"kb\":$((before - after))}}"

  # Under the cap now, a second run trims nothing, and the day's total stands.
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
  assert_equal "$(jq -c .rust.trimmed_today "$RECORD")" "{\"dirs\":4,\"kb\":$((before - after))}"
}

@test "at or under its cap, Rust build output is left whole and the run prints nothing; status says it against the cap" {
  seven_dirs
  local kb
  kb=$(rust_kb)
  rust_cap "$kb"
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(rust_kb)" "$kb"
  assert_equal "$(jq -c '.rust | {kb, cap_kb, trimmed_today}' "$RECORD")" "{\"kb\":$kb,\"cap_kb\":$kb,\"trimmed_today\":{\"dirs\":0,\"kb\":0}}"
  [[ ! -e $DAY_FILE ]]

  TEAM_RUST_TARGET_CAP_KB=1024 run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; Rust build output $(mb "$kb") of its 1 MB cap in 2 worktrees; 0 job tmps cleared today (0 MB)"
  TEAM_RUST_TARGET_CAP_KB=1024 run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c '.rust | {kb, cap_kb, over_cap}' <<<"$output")" "{\"kb\":$kb,\"cap_kb\":1024,\"over_cap\":true}"

  # With its default cap, on a disk with little free, the line says 40.0 GiB.
  unset TEAM_RUST_TARGET_CAP_KB
  disk_free 1048576 1
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; Rust build output $(mb "$kb") of its 40.0 GiB cap in 2 worktrees; 0 job tmps cleared today (0 MB)"
}

@test "when only recent or used Rust build output keeps it over its cap, the run says so once a local day, failing nothing" {
  rust_registry
  rust_dir 1 debug 400 $((3 * 1440))
  rust_dir 1 release 400 $((2 * 1440))
  rust_dir 2 debug 400 30
  rust_dir 2 release 400 30
  rust_dir 2 bench 400 30
  rust_dir 2 check 400 30
  local before cap since after
  before=$(rust_kb)
  # Removing both old directories still leaves it over the cap.
  cap=$((before - 4 * 400))
  rust_cap "$cap"
  since=$(built_at "$(rust_path 1 release)")

  run_bin -0 --separate-stderr team-janitor disk
  after=$(rust_kb)
  assert_equal "$stderr" ""
  assert_equal "$output" "trimmed Rust build output from $(mb "$before") to $(mb "$after"): 2 build directories unused since $since ($(rust_path 1 debug), $(rust_path 1 release))
Rust build output holds $(mb "$after") in 1 worktree, over its $(mb "$cap") cap, the rest built in the last 2 h or in use; kept"
  [[ -f $(rust_path 2 debug)/.cargo-lock && -f $(rust_path 2 check)/.cargo-lock ]]
  grep -Fq "over its $(mb "$cap") cap, the rest built in the last 2 h or in use; kept" "$DAY_FILE"
  assert_equal "$(jq -r .rust.over_cap_said "$RECORD")" "$(date +%F)"
  assert_equal "$(jq .ok "$RECORD")" true

  # Said once a day: the next run is quiet.
  run_bin -0 team-janitor disk
  assert_equal "$output" ""
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq .rust.over_cap <<<"$output")" true

  # Said on an earlier day: said again.
  jq '.rust.over_cap_said = "2026-01-01"' "$RECORD" >"$RECORD.edit"
  mv "$RECORD.edit" "$RECORD"
  run_bin -0 team-janitor disk
  assert_equal "$output" "Rust build output holds $(mb "$after") in 1 worktree, over its $(mb "$cap") cap, the rest built in the last 2 h or in use; kept"

  # TEAM_RUST_TARGET_KEEP_MINUTES replaces the 2 hours: kept for 10 minutes only, the rest may go.
  TEAM_RUST_TARGET_KEEP_MINUTES=10 run_bin -0 team-janitor disk
  assert_contains "$output" "trimmed Rust build output from "
  (($(rust_kb) <= cap * 80 / 100))
}

@test "a profile directory a cargo holds locked, or a live process works in, is kept however old" {
  rust_registry
  rust_dir 1 debug 400 $((5 * 1440))
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 debug 400 $((5 * 1440))
  rust_dir 2 release 400 $((5 * 1440))
  rust_dir 2 bench 400 $((5 * 1440))
  local before
  before=$(rust_kb)
  rust_cap $((before / 4))
  # A build holds the build lock of 1/debug, until the test stops it.
  (
    exec {fd}>"$(rust_path 1 debug)/.cargo-build-lock"
    flock -n "$fd" || exit 9
    touch "$BATS_TEST_TMPDIR/locked"
    exec sleep 300
  ) >/dev/null 2>&1 3>&- &
  started
  wait_for_condition 10 "the build to take its lock ($BATS_TEST_TMPDIR/locked)" test -e "$BATS_TEST_TMPDIR/locked"
  # A shell whose working directory is in 1/release.
  (cd "$(rust_path 1 release)" && exec sleep 301) >/dev/null 2>&1 3>&- &
  started
  running $! "sleep 301"

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  [[ -f $(rust_path 1 debug)/.cargo-lock && -f $(rust_path 1 release)/.cargo-lock ]]
  # Removing every other one is the most it can do: it is still over the cap, the held ones being
  # most of what is left.
  [[ ! -e $(rust_path 2 debug) && ! -e $(rust_path 2 release) && ! -e $(rust_path 2 bench) ]]
  assert_contains "$output" "trimmed Rust build output from $(mb "$before") to "
  assert_contains "$output" "3 build directories"
  assert_contains "$output" "the rest built in the last 2 h or in use; kept"
}

@test "over its cap, team-janitor disk keeps a worktree's old Rust build while a live session works there" {
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  local before
  before=$(rust_kb)
  rust_cap $((before * 3 / 4))
  # The session's process names no path in the worktree: only the session list says where it works.
  sleep 302 >/dev/null 2>&1 3>&- &
  started
  listed aaaa1111 working "$!" "$RUSTY/.claude/worktrees/1"

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  [[ -f $(rust_path 1 release)/.cargo-lock ]]
  [[ ! -e $(rust_path 2 release) ]]
}

@test "over its cap, team-janitor disk keeps the Rust builds of a worktree where a test runs, and trims the least recently built of the rest" {
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  rust_dir 3 release 400 $((3 * 1440))
  local before
  before=$(rust_kb)
  rust_cap $((before * 9 / 10))
  # A test run at the worktree's root: no session lists it and it names no path under target/.
  (cd "$RUSTY/.claude/worktrees/1" && exec sleep 303) >/dev/null 2>&1 3>&- &
  started
  running "$!" 'sleep 303'

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  [[ -f $(rust_path 1 release)/.cargo-lock ]]
  [[ ! -e $(rust_path 2 release) ]]
  [[ -f $(rust_path 3 release)/.cargo-lock ]]
}

@test "over its cap, team-janitor disk trims no Rust build output when the readlink of the working directories is killed, and says so" {
  [[ $(uname -s) == Linux ]] || skip "Linux reads them with readlink; macOS with lsof"
  rust_readlink_killed cwd
  local before
  before=$(rust_kb)
  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$stderr" "team-janitor: could not read this user's processes, so no Rust build output was trimmed: the processes' working directories could not be read"
  assert_equal "$(rust_kb)" "$before"
  assert_equal "$(jq .ok "$RECORD")" false
}

@test "over its cap, team-janitor disk trims no Rust build output when the readlink of the open files is killed, and says so" {
  [[ $(uname -s) == Linux ]] || skip "Linux reads them with readlink; macOS with lsof"
  rust_readlink_killed 'fd/*'
  local before
  before=$(rust_kb)
  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$stderr" "team-janitor: could not read this user's processes, so no Rust build output was trimmed: the processes' open files could not be read"
  assert_equal "$(rust_kb)" "$before"
  assert_equal "$(jq .ok "$RECORD")" false
}

@test "on macOS, over its cap, team-janitor disk keeps the Rust builds of a worktree lsof gives as a working directory" {
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  local before
  before=$(rust_kb)
  rust_cap $((before * 3 / 4))
  as_macos
  # One process works at worktree 1's root; it holds worktree 2's root open, not as its
  # working directory.
  stub_command lsof ps
  stub_reply lsof "p500
fcwd
n$RUSTY/.claude/worktrees/1
f3
n$RUSTY/.claude/worktrees/2"
  stub_reply ps "  500     1 sleep 300"
  # platform.sh reads uname with TEAM_PATH_FIRST off PATH, which would miss uname's stub.
  unset TEAM_PATH_FIRST

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  [[ -f $(rust_path 1 release)/.cargo-lock ]]
  [[ ! -e $(rust_path 2 release) ]]
}

@test "over its cap, team-janitor disk trims no Rust build output when the session list cannot be read, says so and fails" {
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  local before
  before=$(rust_kb)
  rust_cap $((before * 3 / 4))
  touch "$BATS_TEST_TMPDIR/agents.fail"

  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$stderr" "team-janitor: could not read the session list, so no Rust build output was trimmed: claude agents --json --all failed: agents: the background service did not answer"
  assert_equal "$(rust_kb)" "$before"
  assert_equal "$(jq .ok "$RECORD")" false
}

# rust_sizes <kb in worktree 1> <kb in worktree 2>: from here on du says that many kilobytes for
# each profile directory of rusty's worktree, so a few real bytes stand for a large build.
rust_sizes() {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command du
  stub_script du <<EOF
[[ \$* == '-sk --files0-from=-' ]] || exit 2
while IFS= read -r -d '' dir; do
  case \$dir in
    */worktrees/1/*) printf '%s\t%s\n' $1 "\$dir" ;;
    */worktrees/2/*) printf '%s\t%s\n' $2 "\$dir" ;;
  esac
done
EOF
}

# disk_free <kb> <worktree>: from here on df says <kb> kilobytes are free on the file system of
# rusty's worktree <worktree>, and none on any other.
disk_free() {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command df
  stub_script df <<EOF
free=0
[[ \${!#} != '$RUSTY/.claude/worktrees/$2' ]] || free=$1
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/x 999999999 0 %s 0%% /\n' "\$free"
EOF
}

@test "the Rust cap is a quarter of the disk free of builds, or 40 GiB when that is more: the same builds stay on a large disk and are trimmed on a small one" {
  rust_registry
  rust_dir 2 release 400 $((5 * 1440))
  rust_dir 1 release 400 $((4 * 1440))
  # 60 GiB of builds, 40 GiB of them in worktree 2, whose file system is the one asked about.
  rust_sizes $((20 * 1048576)) $((40 * 1048576))
  # 340 GiB free: 400 GiB without the builds, a quarter of it 100 GiB.
  disk_free $((340 * 1048576)) 2

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  assert_equal "$output" ""
  [[ -f $(rust_path 1 release)/.cargo-lock && -f $(rust_path 2 release)/.cargo-lock ]]
  assert_equal "$(jq .rust.cap_kb "$RECORD")" 104857600
  run_bin -0 team-janitor disk status
  assert_contains "$output" "Rust build output 60.0 GiB of its 100.0 GiB cap in 2 worktrees"
  run_bin -0 team-janitor disk status --json
  assert_equal "$(jq -c '.rust | {cap_kb, over_cap}' <<<"$output")" '{"cap_kb":104857600,"over_cap":false}'

  # 40 GiB free: a quarter of the 100 GiB without the builds is under the 40 GiB every disk gets,
  # so the oldest goes and the 20 GiB left are under 80% of it.
  disk_free $((40 * 1048576)) 2
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  assert_contains "$output" "trimmed Rust build output from 60.0 GiB to 20.0 GiB: 1 build directories unused since "
  [[ -f $(rust_path 1 release)/.cargo-lock && ! -e $(rust_path 2 release) ]]
  assert_equal "$(jq .rust.cap_kb "$RECORD")" 41943040
}

@test "when the free space cannot be read, team-janitor disk trims no Rust build output, says so and fails, and status shows the 40 GiB every disk gets" {
  rust_registry
  rust_dir 1 release 400 $((5 * 1440))
  rust_dir 2 release 400 $((4 * 1440))
  rust_sizes $((30 * 1048576)) $((30 * 1048576))
  stub_command df
  stub_script df <<'EOF'
echo 'df: the file system did not answer' >&2
exit 1
EOF
  local said="team-janitor: could not read the free space of $RUSTY/.claude/worktrees/1"

  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$stderr" "$said, so no Rust build output was trimmed: df: the file system did not answer"
  assert_equal "$output" ""
  [[ -f $(rust_path 1 release)/.cargo-lock && -f $(rust_path 2 release)/.cargo-lock ]]
  assert_equal "$(jq .ok "$RECORD")" false

  run_bin -0 --separate-stderr team-janitor disk status
  assert_contains "$stderr" "$said: df: the file system did not answer"
  assert_contains "$output" "Rust build output 60.0 GiB of its 40.0 GiB cap in 2 worktrees"

  # A cap set by TEAM_RUST_TARGET_CAP_KB needs no free space.
  rust_cap $((100 * 1048576))
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
}

@test "Rust build output of a project without the rust toolkit, of a primary checkout, of a link and through a link is never touched" {
  rust_registry
  rust_dir 1 debug 400 $((5 * 1440))
  rust_dir 2 debug 400 $((5 * 1440))
  # A project without the rust toolkit, its worktree's profile directory old and big.
  rust_dir 1 debug 400 $((5 * 1440)) plain
  # The primary checkout's own target/.
  mkdir -p "$RUSTY/target/debug"
  : >"$RUSTY/target/debug/.cargo-lock"
  head -c 409600 /dev/zero >"$RUSTY/target/debug/libx.rlib"
  touch -d '5 days ago' "$RUSTY/target/debug" "$RUSTY/target/debug/.cargo-lock" "$RUSTY/target/debug/libx.rlib"
  # A worktree whose target is a link to a directory outside it, and an entry that is a link.
  mkdir -p "$BATS_TEST_TMPDIR/outside/target-dir/debug" "$BATS_TEST_TMPDIR/outside/entry"
  : >"$BATS_TEST_TMPDIR/outside/target-dir/debug/.cargo-lock"
  head -c 409600 /dev/zero >"$BATS_TEST_TMPDIR/outside/target-dir/debug/libx.rlib"
  : >"$BATS_TEST_TMPDIR/outside/entry/.cargo-lock"
  head -c 409600 /dev/zero >"$BATS_TEST_TMPDIR/outside/entry/libx.rlib"
  find "$BATS_TEST_TMPDIR/outside" -exec touch -d '5 days ago' {} +
  mkdir -p "$RUSTY/.claude/worktrees/3"
  ln -s "$BATS_TEST_TMPDIR/outside/target-dir" "$RUSTY/.claude/worktrees/3/target"
  ln -s "$BATS_TEST_TMPDIR/outside/entry" "$RUSTY/.claude/worktrees/2/target/linked"
  # A worktree that is itself a link to one outside the project.
  mkdir -p "$BATS_TEST_TMPDIR/outside/slot/target"
  cp -a "$BATS_TEST_TMPDIR/outside/entry" "$BATS_TEST_TMPDIR/outside/slot/target/debug"
  ln -s "$BATS_TEST_TMPDIR/outside/slot" "$RUSTY/.claude/worktrees/4"
  # A directory with no .cargo-lock is no profile directory.
  mkdir -p "$RUSTY/.claude/worktrees/1/target/notes"
  head -c 409600 /dev/zero >"$RUSTY/.claude/worktrees/1/target/notes/data"
  touch -d '5 days ago' "$RUSTY/.claude/worktrees/1/target/notes" "$RUSTY/.claude/worktrees/1/target/notes/data"
  rust_cap 100

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$stderr" ""
  # Only the two real profile directories of the rust project's worktrees were its to trim.
  [[ ! -e $(rust_path 1 debug) && ! -e $(rust_path 2 debug) ]]
  assert_contains "$output" "2 build directories"
  [[ -f $HOME/projects/plain/.claude/worktrees/1/target/debug/deps/libx.rlib ]]
  [[ -f $RUSTY/target/debug/libx.rlib ]]
  [[ -f $BATS_TEST_TMPDIR/outside/target-dir/debug/libx.rlib && -f $BATS_TEST_TMPDIR/outside/entry/libx.rlib ]]
  [[ -L $RUSTY/.claude/worktrees/3/target && -L $RUSTY/.claude/worktrees/2/target/linked && -L $RUSTY/.claude/worktrees/4 ]]
  [[ -f $BATS_TEST_TMPDIR/outside/slot/target/debug/libx.rlib && -f $RUSTY/.claude/worktrees/1/target/notes/data ]]
}

@test "a .team-janitor-trim directory a stopped run left is removed and counted, a link of that name is left" {
  seven_dirs
  local left=$RUSTY/.claude/worktrees/1/target/.team-janitor-trim.4242.debug
  mkdir -p "$left/deps"
  head -c 204800 /dev/zero >"$left/deps/libx.rlib"
  chmod -R a-w "$left"
  ln -s "$BATS_TEST_TMPDIR/outside" "$RUSTY/.claude/worktrees/2/target/.team-janitor-trim.1.link"
  mkdir -p "$BATS_TEST_TMPDIR/outside"
  echo keep >"$BATS_TEST_TMPDIR/outside/file"
  rust_cap $(($(rust_kb) * 2))

  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  [[ ! -e $left ]]
  [[ -L $RUSTY/.claude/worktrees/2/target/.team-janitor-trim.1.link && -f $BATS_TEST_TMPDIR/outside/file ]]
  assert_equal "$(jq -c '.rust.trimmed_today | {dirs}' "$RECORD")" '{"dirs":1}'
  # The leftover is not part of what stands.
  assert_equal "$(jq .rust.kb "$RECORD")" "$(rust_kb)"
}

@test "team-janitor disk --dry-run says what it would trim in Rust build output and removes nothing" {
  seven_dirs
  local before cap old since
  before=$(rust_kb)
  cap=$((before - 1000))
  rust_cap "$cap"
  old=$(du -sk "$(rust_path 1 debug)" "$(rust_path 1 release)" "$(rust_path 2 debug)" "$(rust_path 2 release)" | awk '{ kb += $1 } END { print kb }')
  since=$(built_at "$(rust_path 2 release)")

  run_bin -0 --separate-stderr team-janitor disk --dry-run
  split_dry
  assert_equal "$stderr" ""
  assert_equal "$output" "would trim Rust build output from $(mb "$before") to $(mb $((before - old))): 4 build directories unused since $since ($(rust_path 1 debug), $(rust_path 1 release), $(rust_path 2 debug), $(rust_path 2 release))"
  assert_equal "$(rust_kb)" "$before"
  assert_equal "$(find "$RUSTY" -name '.team-janitor-trim.*')" ""
  [[ ! -e $STATE ]]
}

@test "a project registry that cannot be read fails the Rust part alone: the Go part still trims and the run exits 1" {
  go_cache
  go_entry 01/01000001-a 400 $((3 * 1440))
  go_entry 02/02000002-a 400 $((2 * 1440))
  go_cap $(($(gc_kb) - 400))
  echo 'this is = = not toml' >"$TEAM_HOME/projects.toml"

  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$output" "trimmed the Go build cache $GC from "
  [[ $stderr == "team-janitor: cannot read the project registry: "* ]]
  assert_equal "$(wc -l <<<"$stderr")" 1
  [[ ! -e $GC/01/01000001-a ]]
  assert_equal "$(jq -c '{ok, kb: .rust.kb}' "$RECORD")" '{"ok":false,"kb":null}'

  # With no registry at all, the same.
  rm "$TEAM_HOME/projects.toml"
  run_bin -1 --separate-stderr team-janitor disk
  [[ $stderr == "team-janitor: cannot read the project registry: "* ]]
  # Status reads the same, saying so on stderr and no Rust build output on stdout.
  run_bin -0 --separate-stderr team-janitor disk status
  [[ $stderr == "team-janitor: cannot read the project registry: "* ]]
  assert_contains "$output" "; no Rust build output; "
}

@test "when the processes cannot be read, no Rust build output is removed and the run exits 1 saying why" {
  seven_dirs
  rust_cap $(($(rust_kb) - 1000))
  # What the reading of the processes runs on each platform: tr over /proc's text on Linux, lsof
  # on macOS.
  if [[ $(uname -s) == Darwin ]]; then fails_on_call lsof; else fails_on_call tr '\0'; fi
  run_bin -1 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  [[ $stderr == "team-janitor: could not read this user's processes, so no Rust build output was trimmed: "* ]]
  [[ -f $(rust_path 1 debug)/.cargo-lock && -f $(rust_path 2 release)/.cargo-lock ]]
  [[ ! -e $DAY_FILE ]]
  assert_equal "$(jq .ok "$RECORD")" false
}

@test "a removal that fails is said on stderr, fails the run, and the other directories go on" {
  seven_dirs
  rust_cap $(($(rust_kb) - 1000))
  # The rename of 1/debug fails, whoever asks for it.
  stub_command mv
  stub_script mv <<'STUB'
if [[ $* == *"/worktrees/1/target/debug"* ]]; then
  echo "mv: cannot move: Device or resource busy" >&2
  exit 1
fi
exec "$(command -v -p mv)" "$@"
STUB
  run_bin -1 --separate-stderr team-janitor disk
  assert_contains "$stderr" "team-janitor: could not trim $(rust_path 1 debug): mv: cannot move: Device or resource busy"
  [[ -f $(rust_path 1 debug)/.cargo-lock ]]
  [[ ! -e $(rust_path 1 release) && ! -e $(rust_path 2 debug) ]]
  assert_equal "$(jq .ok "$RECORD")" false
  # The trim line, the day's file and the record name and count the three that went, not 1/debug.
  assert_contains "$output" "3 build directories unused since"
  assert_contains "$output" "($(rust_path 1 release), $(rust_path 2 debug), $(rust_path 2 release))"
  [[ $output != *"$(rust_path 1 debug)"* ]]
  grep -Fq "3 build directories unused since" "$DAY_FILE"
  assert_equal "$(grep -cF -- "$(rust_path 1 debug)" "$DAY_FILE" || true)" 0
  assert_equal "$(jq .rust.trimmed_today.dirs "$RECORD")" 3
}

@test "the Rust cap and keep window are whole numbers" {
  rust_registry
  TEAM_RUST_TARGET_CAP_KB=40G run_bin -1 team-janitor disk
  assert_contains "$output" "TEAM_RUST_TARGET_CAP_KB is '40G', not a whole number of kilobytes"
  TEAM_RUST_TARGET_CAP_KB=40G run_bin -1 team-janitor disk status
  assert_contains "$output" "TEAM_RUST_TARGET_CAP_KB is '40G'"
  TEAM_RUST_TARGET_KEEP_MINUTES=2h run_bin -1 team-janitor disk
  assert_contains "$output" "TEAM_RUST_TARGET_KEEP_MINUTES is '2h', not a whole number of minutes"
}

@test "with no Rust project, status says there is no Rust build output and the record holds a null total" {
  run_bin -0 --separate-stderr team-janitor disk
  assert_equal "$output" ""
  assert_equal "$(jq -c .rust "$RECORD")" \
    '{"kb":null,"cap_kb":41943040,"worktrees":0,"largest":null,"trimmed_today":{"dirs":0,"kb":0},"over_cap_said":null}'
  rust_registry
  run_bin -0 team-janitor disk status
  assert_equal "$output" "no Go build cache at $GC; no Rust build output; 0 job tmps cleared today (0 MB)"
}
