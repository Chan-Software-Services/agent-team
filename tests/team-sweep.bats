#!/usr/bin/env bats
# team-sweep: what the coordinator must not leave unattended (a task with no live worker, a
# worker waiting for input or idle without reporting, a busy worker whose transcripts have gone
# unwritten past its limit, a team session outliving its task, the team's stow plan, a retro due,
# the queue's next item and problems, a closed task's current items), from the ledger, the live
# session list, the stored capacity readings, the transcripts' times, team queue list (its
# team-capacity a stub) and team-current check.

load helpers/common

setup() {
  sandbox
  stub_reply claude '[]'
  printf '%s\n' '[proj]' 'repo = "owner/proj"' 'path = "projects/proj"' 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    '[proj.pool]' 'provider = "git"' 'slots = ["slots/proj/1"]' >"$TEAM_HOME/projects.toml"
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# event <task> <kind> [<jq object of more fields>]
event() {
  ledger_line --arg t "$1" --arg e "$2" "{ts: \"2026-10-22T02:00:00Z\", task: \$t, event: \$e} + (${3:-{\}})"
}

opened() {
  event "$1" opened "{project: \"proj\", path: \"feature\", type: \"feat\", title: \"Work\",
    branch: \"feat/$1-work\", base: \"main\", base_sha: \"0123456\", worktree: \"/w/1\"}"
}

# launch <task> <role> <session>
launch() {
  ledger_line --arg t "$1" --arg r "$2" --arg s "$3" \
    '{ts: "2026-10-22T02:10:00Z", task: $t, event: "launch", role: $r, session: $s, worktree: "/w/1",
      toolkits: [], project: "proj", branch: "feat/\($t)-work"}'
}

# session <short id> <name> <status> [<state>] [<startedAt>]: one background session as claude
# agents --json lists it, started at <startedAt> (a JSON value; epoch milliseconds, 2025-10-22
# by default).
session() {
  jq -cn --arg id "$1" --arg name "$2" --arg status "$3" --arg state "${4:-}" --argjson started "${5:-1761098400000}" \
    '{pid: 4242, cwd: "/w/1", kind: "background", startedAt: $started,
      sessionId: "\($id)-1111-4222-8333-444455556666", name: $name, status: $status, id: $id,
      state: (if $state == "" then null else $state end)}'
}

# Transcript lines in Claude Code's shapes, at <minutes> ago, each holding a marker string where
# a tool's output, a message's text or a notification's summary goes, which no finding may carry.
# call <id> <minutes> <tool> [<command>] [background]: an assistant line starting a tool call.
call() {
  jq -cn --arg id "$1" --argjson m "$2" --arg tool "$3" --arg command "${4:-}" --arg bg "${5:-}" '
    {type: "assistant", timestamp: ((now | floor) - $m * 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")),
     message: {role: "assistant", content: [{type: "text", text: "TEXT-MARKER-1"},
       {type: "tool_use", id: $id, name: $tool,
        input: (if $command == "" then {url: "https://example.com/TEXT-MARKER-2"}
          else {command: $command, description: "TEXT-MARKER-3"} + (if $bg == "" then {} else {run_in_background: true} end) end)}]}}'
}

# result <id> <minutes> [background [<task id>]]: the user line with the call's result; with
# background, it carries a background task id, as for a call run in the background or moved there
# at its cap.
result() {
  jq -cn --arg id "$1" --argjson m "$2" --arg bg "${3:-}" --arg task "${4:-b8k2m4q1}" '
    {type: "user", timestamp: ((now | floor) - $m * 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")),
     message: {role: "user", content: [{type: "tool_result", tool_use_id: $id, content: "OUTPUT-MARKER-1", is_error: false}]},
     toolUseResult: ({stdout: "OUTPUT-MARKER-2", stderr: "", interrupted: false}
       + if $bg == "" then {} else {backgroundTaskId: $task, timedOutAfterMs: 600000} end)}'
}

# notified <id> <minutes> [user]: the task notification for a background call, as a queue
# operation, or with user as a user message.
notified() {
  jq -cn --arg id "$1" --argjson m "$2" --arg how "${3:-}" '
    ((now | floor) - $m * 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")) as $ts
    | "<task-notification>\n<task-id>b8k2m4q1</task-id>\n<tool-use-id>\($id)</tool-use-id>\n<status>completed</status>\n<summary>SUMMARY-MARKER</summary>\n</task-notification>" as $text
    | if $how == "user" then {type: "user", timestamp: $ts, message: {role: "user", content: $text}}
      else {type: "queue-operation", operation: "enqueue", timestamp: $ts, content: $text} end'
}

# stopped <id> <minutes> <task id>: the TaskStop call <id> and its result, which names the
# background call it stopped by its task id alone; no notification follows it.
stopped() {
  jq -cn --arg id "$1" --argjson m "$2" --arg task "$3" '
    ((now | floor) - $m * 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")) as $ts
    | {message: "Successfully stopped task: \($task) (OUTPUT-MARKER-3)", task_id: $task, task_type: "local_bash", command: "OUTPUT-MARKER-3"} as $stop
    | {type: "assistant", timestamp: $ts,
       message: {role: "assistant", content: [{type: "tool_use", id: $id, name: "TaskStop", input: {task_id: $task}}]}},
      {type: "user", timestamp: $ts,
       message: {role: "user", content: [{type: "tool_result", tool_use_id: $id, content: ($stop | tojson)}]}, toolUseResult: $stop}'
}

# compacted <minutes>: the boundary and the summary a compaction leaves in the transcript.
compacted() {
  jq -cn --argjson m "$1" '
    ((now | floor) - $m * 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")) as $ts
    | {type: "system", subtype: "compact_boundary", timestamp: $ts, compactMetadata: {trigger: "auto", preTokens: 150000}},
      {type: "user", isCompactSummary: true, timestamp: $ts, message: {role: "user", content: "TEXT-MARKER-4"}}'
}

# with_request_copies: the lines on stdin, each assistant or user line followed by the copy of it
# Claude Code keeps of the request that sent it: its message alone, with no time and no
# toolUseResult.
with_request_copies() {
  jq -c '., (select(.type == "assistant" or .type == "user")
    | {type: "api-request-blob", sessionId: "4f2a9c1e-1111-4222-8333-444455556666", hash: "0f1e2d3c", message})'
}

# no_markers: no marker string reached the output.
no_markers() {
  [[ $output != *MARKER* ]]
}

# sessions <session JSON>...: the live session list.
sessions() {
  stub_reply claude "$(jq -cs . <<<"$*")"
}

# transcript [-] <short id> <minutes> [<agent id>]: the transcript of the session that session
# gives <short id>, or of its subagent <agent id>, under the sandbox HOME as Claude Code keeps
# them, last written <minutes> ago: with -, the lines on stdin, else one user line and one reply.
transcript() {
  local lines=''
  if [[ $1 == - ]]; then
    lines=1
    shift
  fi
  local file=$HOME/.claude/projects/-w-1/$1-1111-4222-8333-444455556666
  if [[ -n ${3:-} ]]; then file=$file/subagents/agent-$3.jsonl; else file=$file.jsonl; fi
  mkdir -p "${file%/*}"
  if [[ -n $lines ]]; then
    cat >"$file"
  else
    jq -cn --arg s "$1-1111-4222-8333-444455556666" '
      {type: "user", timestamp: "2026-10-22T02:10:05Z", sessionId: $s, message: {role: "user", content: "Read your brief"}},
      {type: "assistant", timestamp: "2026-10-22T02:10:09Z", sessionId: $s,
       message: {role: "assistant", content: [{type: "text", text: "Reading it."}]}}' >"$file"
  fi
  touch -d "@$(($(date +%s) - $2 * 60))" "$file"
}

# The first <n> lines of a fixture ledger from the real one, as the sandbox ledger.
fixture_ledger() {
  head -n "$2" "$BATS_TEST_DIRNAME/fixtures/ledger-$1.jsonl" >"$TEAM_HOME/ledger.jsonl"
}

no_github() {
  assert_equal "$(stub_calls gh)$(stub_calls curl)" ""
}

# looks <list>...: the session list claude agents --json gives at each look of --wait, the last one
# kept from then on; the list "fail" is the command failing. The stub sleep moves on to the next
# look and, after 20 looks (20 minutes; LOOK_LIMIT sets another number), stops the watch with exit
# 99, so a watch that never ends shows as that exit. The uname stub keeps the stub sleep ahead of
# Homebrew's GNU sleep on macOS. A script $BATS_TEST_TMPDIR/at-look.<n> runs just before look <n>.
looks() {
  local i=0 list
  for list; do
    printf '%s\n' "$list" >"$BATS_TEST_TMPDIR/look.$i"
    i=$((i + 1))
  done
  echo 0 >"$BATS_TEST_TMPDIR/look"
  stub_script claude <<EOF
n=\$(cat "$BATS_TEST_TMPDIR/look")
((n < $i)) || n=$((i - 1))
list=\$(cat "$BATS_TEST_TMPDIR/look.\$n")
if [[ \$list == fail ]]; then
  echo "cannot reach the daemon" >&2
  exit 1
fi
printf '%s\n' "\$list"
EOF
  stub_command sleep uname
  stub_reply uname Linux
  stub_script sleep <<EOF
n=\$(cat "$BATS_TEST_TMPDIR/look")
((n < ${LOOK_LIMIT:-20})) || exit 99
echo \$((n + 1)) >"$BATS_TEST_TMPDIR/look"
if [[ -f "$BATS_TEST_TMPDIR/at-look.\$((n + 1))" ]]; then source "$BATS_TEST_TMPDIR/at-look.\$((n + 1))"; fi
EOF
}

# The number of waits --wait took, after checking each was 60 s: no number when one was not, so the
# caller's comparison fails, which a failed check inside its $(...) alone would not.
waits() {
  local calls
  calls=$(stub_calls sleep)
  [[ -z $calls ]] || assert_equal "$(sort -u <<<"$calls")" '["60"]' || return
  grep -c . <<<"$calls" || true
}

# schedule <ts> <every_hours>: Daniel's retro schedule, logged on T26.
schedule() {
  ledger_line --arg ts "$1" --argjson every "$2" \
    '{ts: $ts, task: "T26", event: "retro-schedule", every_hours: $every, message: "1563171945980370967"}'
}

# retro <ts> <task>: a retro task opened at <ts>.
retro() {
  ledger_line --arg ts "$1" --arg t "$2" \
    '{ts: $ts, task: $t, event: "opened", project: "agent-team", path: "retro", type: "research",
      title: "Retro", branch: "research/\($t)-retro", base: "dev", base_sha: "0123456", worktree: "/w/2"}'
}

# ago <hours>: the UTC time that many hours before now.
ago() {
  date -u -d "$1 hours ago" +%FT%TZ
}

# plus <time> <hours>: the UTC time that many hours after <time>.
plus() {
  date -u -d "@$(($(date -u -d "$1" +%s) + $2 * 3600))" +%FT%TZ
}

# activity_teamd <<<body: make TEAM_TEAMD a teamd that runs <body> in place of its session
# subcommands and is the run's real teamd for every other call, as a stand-in for a session
# activity that fails, prints the wrong thing or hangs.
activity_teamd() {
  local stub=$BATS_TEST_TMPDIR/stub-teamd
  { printf '#!/usr/bin/env bash\nif [[ ${1:-} != session ]]; then exec %q "$@"; fi\n' "$TEAMD_FOR_TESTS"; cat; } >"$stub"
  chmod +x "$stub"
  export TEAM_TEAMD=$stub
}

# The run's text $output with each age in it, which a minute's turn changes, read as <age>.
no_ages() {
  sed -E 's/\b([0-9]+h)?[0-9]+m\b/<age>/g' <<<"$output"
}

# The findings of a look, "<task> <kind>" each, in KINDS, once the look has said the same, as text
# and as JSON, in three ways: as it is; by the library that folds afresh at each kept fold and stops
# at a difference (check_lifecycle_folds); and over the whole ledger, ledger_read's filter failing.
# No kept fold is in what it says: same_looks <exit code>
same_looks() {
  local form said
  [[ -n ${FOLDS_BIN:-} ]] || check_lifecycle_folds
  [[ -z ${CODE_CHECKOUT:-} ]] || cp -R "$CODE_CHECKOUT/docs" "${FOLDS_BIN%/bin}/"
  for form in text json; do
    local look=(team-sweep)
    [[ $form == text ]] || look+=(--json)
    run_bin "-$1" --separate-stderr "${look[@]}"
    assert_equal "$stderr" ""
    [[ $output != *"kept fold"* ]]
    said=$(no_ages)
    [[ $form == text ]] || KINDS=$(jq -r '.[] | "\(.task // "-") \(.kind)"' <<<"$output")
    run "-$1" --separate-stderr "$FOLDS_BIN/${look[0]}" "${look[@]:1}"
    assert_equal "$(no_ages)" "$said"
    # Every look here has an open task, so a kept fold was given back, and each was fresh.
    assert_contains "$stderr" KEPT
    assert_equal "$(grep -v KEPT <<<"$stderr")" ""
    fails_on_call awk ledger-lines.awk
    run_bin "-$1" --separate-stderr "${look[@]}"
    rm "$BATS_TEST_TMPDIR/stubs/awk"
    assert_equal "$(no_ages)" "$said"
    assert_equal "$stderr" "team-sweep: ledger_read: the filter of the ledger's lines failed: reading all of it"
  done
}

@test "nothing to find is exit 0 with nothing printed, and --json prints an empty list" {
  opened T3
  launch T3 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T3-builder busy working)"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  run_bin -0 team-sweep --json
  assert_equal "$(jq -c . <<<"$output")" "[]"
  assert_equal "$(stub_calls claude)" $'["agents","--json"]\n["agents","--json"]'
}

@test "an empty or absent ledger has nothing to find" {
  run_bin -0 team-sweep
  assert_equal "$output" ""
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "no-worker: an open task with no live session among its launches" {
  opened T3
  opened T4
  launch T4 planner 11111111
  launch T4 builder 22222222
  # T5 is legacy: a launch and no opened.
  launch T5 builder 33333333
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T3 no-worker: opened with no worker launched; next: launch one with team-worker, or log what is known with team-log
T4 no-worker: no live session among its 2 launches (latest T4-builder 22222222); next: read claude logs 22222222 for how it ended, then launch the next worker with team-worker or log what is known with team-log
T5 no-worker: no live session among its 1 launch (latest T5-builder 33333333); next: read claude logs 33333333 for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  # One live session among the launches is enough, whichever it is.
  sessions "$(session 11111111 T4-planner busy working)"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 2
  assert_contains "$output" "T3 no-worker"
  assert_contains "$output" "T5 no-worker"
  no_github
}

@test "no-worker needs an opened or launch event, and a merged task is told to close" {
  event T6 conversation '{conversation: "1563"}'
  event T6 plan-approved '{by: "daniel"}'
  run_bin -0 team-sweep
  opened T7
  launch T7 builder 22222222
  event T7 merged '{pr: 5, merge: "abcdef0", head: "1234567", by: "daniel"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: merged and not closed, with no live worker (latest T7-builder 22222222); next: close it with team-close T7"
  # Blocked after the merge, the task is parked, not to be closed.
  event T7 blocked '{reason: "the second half waits on T31"}'
  run_bin -0 team-sweep
}

@test "no-worker: a merged part is told to launch the next phase, and its last part to close" {
  opened T7
  launch T7 builder 22222222
  event T7 merged '{pr: 5, merge: "abcdef0", head: "1234567", by: "daniel", phases_left: [2, 3]}'
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: a part merged, with phase 2, 3 still to build, with no live worker (latest T7-builder 22222222); next: start the next phase with team-next T7 --fill"
  sessions "$(session 22222222 T7-builder idle working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: a part merged, with phase 2, 3 still to build, with every live worker idle (latest T7-builder 22222222); next: start the next phase with team-next T7 --fill"
  # The next phase's builder at work is enough.
  launch T7 builder 33333333
  sessions "$(session 33333333 T7-builder busy working)"
  run_bin -0 team-sweep
  # Its part merged with every ticket done, the task is merged and told to close.
  event T7 merged '{pr: 6, merge: "abcdef1", head: "2345678", by: "daniel", phases_left: []}'
  sessions "$(session 33333333 T7-builder idle working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: merged and not closed, with every live worker idle (latest T7-builder 33333333); next: close it with team-close T7"
  no_github
}

@test "no-worker: every live worker idle since a report leaves the next step to the coordinator" {
  opened T8
  launch T8 planner 11111111
  sessions "$(session 11111111 T8-planner idle working)"
  event T8 "done" '{role: "planner", session: "11111111"}'
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$output" "T8 no-worker: every live worker is idle with a ledger event since its launch (latest T8-planner 11111111); next: send it its next step or launch the next worker with team-worker, or log why the task waits with team-log"
  # The next worker at work, busy or not yet reporting, is enough.
  launch T8 builder 22222222
  sessions "$(session 11111111 T8-planner idle working)" "$(session 22222222 T8-builder busy working)"
  run_bin -0 team-sweep
  event T8 ticket-done '{ticket: "01", commits: ["abc1234"]}'
  run_bin -0 team-sweep
  # Once it is idle after its report, the coordinator owes the next step again.
  sessions "$(session 11111111 T8-planner idle working)" "$(session 22222222 T8-builder idle working)"
  run_bin -1 team-sweep
  assert_contains "$output" "T8 no-worker: every live worker is idle with a ledger event since its launch (latest T8-builder 22222222)"
  # Merged with idle workers is told to close, as with none.
  event T8 merged '{pr: 5, merge: "abcdef0", head: "1234567", by: "daniel"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T8 no-worker: merged and not closed, with every live worker idle (latest T8-builder 22222222); next: close it with team-close T8"
  # A parked task waits for what it is parked on instead.
  event T8 waiting '{on: "Daniel", reason: "the walkthrough"}'
  run_bin -0 team-sweep
  no_github
}

@test "waiting-input: a live session of an open task that is blocked on input" {
  opened T12
  launch T12 builder 5fcd3daf
  event T12 ticket-done '{ticket: "1", commits: ["abc1234"]}'
  sessions "$(session 5fcd3daf T12-builder idle blocked)"
  run_bin -1 team-sweep
  assert_equal "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input; next: read claude logs 5fcd3daf, then answer it in one line or put the question to Daniel with team-log T12 asked"
  # With no event since its launch it is also idle and quiet, but it is one line, not two.
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf"
}

@test "waiting-input: a pr logged on a pass's behalf is no builder's delivery" {
  opened T12
  launch T12 builder 5fcd3daf
  # A second PR still to be reviewed keeps the task in-review after the pass on the first: of the
  # workers of a task awaiting its merge the sweep reports only an open dialog.
  event T12 pr '{url: "https://github.com/owner/other/pull/6", head: "bbbbbbb"}'
  ledger_line '{ts: "2026-10-22T02:10:00Z", task: "T12", event: "launch", role: "builder", session: "6a6a6a6a",
    worktree: "/w/2", toolkits: [], project: "other", branch: "feat/T12-work"}'
  event T12 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  event T12 review '{verdict: "findings", head: "1234567", findings: {blocking: 1}, sent_back: [1]}'
  # The first builder's round ends as review-ready, which logs no pr.
  event T12 'done' '{role: "builder", session: "5fcd3daf", report_kind: "review-ready"}'
  launch T12 reviewer 7e7e7e7e
  event T12 'done' '{role: "reviewer", session: "7e7e7e7e"}'
  event T12 review '{verdict: "pass", head: "89abcde", findings: {blocking: 0}}'
  event T12 pr '{url: "https://github.com/owner/proj/pull/5", head: "89abcde", on_pass: true}'
  sessions "$(session 6a6a6a6a T12-builder idle blocked)"
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 6a6a6a6a is waiting for input"
}

@test "waiting-input: never for a builder idle after the pr it delivered, while nothing is asked of it since" {
  # Claude Code calls a session blocked when its last turn's summary says it waits on someone
  # (here "awaiting Daniel's go to merge"), with no dialog open: status idle, no waitingFor.
  opened T12
  launch T12 builder 5fcd3daf
  event T12 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  launch T12 reviewer 7e7e7e7e
  sessions "$(session 5fcd3daf T12-builder idle blocked)" "$(session 7e7e7e7e T12-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Nor once a park that is not the builder's has come and gone meanwhile, logged as the scripts
  # write it: a blocked and the resumed that ends it carry no session.
  event T12 blocked '{reason: "a denied read"}'
  event T12 resumed '{all: true}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # The same for every kind that opens a park: the reviewer's pause, with its session or none.
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  event T12 paused '{reason: "GitHub unreachable", cause: "offline", role: "reviewer", session: "7e7e7e7e"}'
  event T12 resumed '{all: true}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  event T12 paused '{reason: "the usage limit", cause: "limit"}'
  event T12 resumed '{all: true}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # A resumed that names a brief sent out is work asked again, as is one after the builder's own
  # blocked.
  event T12 resumed '{brief: "brief-merge-base"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  event T12 blocked '{reason: "a refused push", session: "5fcd3daf"}'
  event T12 resumed '{all: true}'
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
  # With no reviewer at work the next step is the coordinator's, as for any idle worker.
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sed -i '$d' "$TEAM_HOME/ledger.jsonl"
  sessions "$(session 5fcd3daf T12-builder idle blocked)"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T12 no-worker: every live worker is idle with a ledger event since its launch"
  # A dialog open (a permission prompt, a question) is still named, whatever it delivered.
  sessions "$(session 5fcd3daf T12-builder waiting blocked)" "$(session 7e7e7e7e T12-reviewer busy working)"
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
  sessions "$(session 5fcd3daf T12-builder idle blocked | jq -c '. + {waitingFor: "dialog open"}')" \
    "$(session 7e7e7e7e T12-reviewer busy working)"
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
  # So is one blocked once something is asked of it since: the review's findings came back.
  sessions "$(session 5fcd3daf T12-builder idle blocked)"
  event T12 review '{verdict: "findings", head: "1234567", findings: {blocking: 1}, sent_back: [1]}'
  event T12 "done" '{role: "reviewer", session: "7e7e7e7e"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input; next: read claude logs 5fcd3daf, then answer it in one line or put the question to Daniel with team-log T12 asked"
  # And one that delivered nothing, or whose pr came before its launch.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T12
  event T12 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  launch T12 builder 5fcd3daf
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
  # A later builder's launch of its worktree after the pr hands it on: the later builder holds
  # the work, so its summary-blocked state is no prompt, while a dialog open still is.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T12
  launch T12 builder 5fcd3daf
  event T12 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  launch T12 builder 6a6a6a6a
  sessions "$(session 5fcd3daf T12-builder idle blocked)" "$(session 6a6a6a6a T12-builder busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  sessions "$(session 5fcd3daf T12-builder waiting blocked)" "$(session 6a6a6a6a T12-builder busy working)"
  run_bin -1 team-sweep
  assert_contains "$output" "T12 waiting-input: T12-builder 5fcd3daf is waiting for input"
}

@test "waiting-input: an open dialog is found whatever parks the task, and goes to recover-worker" {
  opened T3
  launch T3 builder 11111111
  # An ask nothing settles parks the task, as one did T703's while its builder sat at a prompt.
  event T3 asked '{id: "sender", text: "Which sender?"}'
  sessions "$(session 11111111 T3-builder waiting blocked)"
  run_bin -1 team-sweep
  local next="read claude logs 11111111, then settle it with the recover-worker skill's dialog rung: never answer its dialog or pass it on to Daniel"
  assert_equal "$output" "T3 waiting-input: T3-builder 11111111 is waiting for input, with a dialog open; next: $next"
  # Either sign of a dialog is enough.
  sessions "$(session 11111111 T3-builder idle blocked | jq -c '. + {waitingFor: "dialog open"}')"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .next])' <<<"$output")" \
    "$(jq -cn --arg next "$next" '[["T3", "waiting-input", "11111111", $next]]')"
  # Blocked by its summary alone, with no dialog, it waits with the task.
  sessions "$(session 11111111 T3-builder idle blocked)"
  run_bin -0 team-sweep

  # The other parks hide it no better.
  local kind
  for kind in held blocked paused waiting; do
    : >"$TEAM_HOME/ledger.jsonl"
    opened T3
    launch T3 builder 11111111
    launch T3 reviewer 22222222
    event T3 "$kind" '{on: "Daniel", reason: "the walkthrough"}'
    sessions "$(session 11111111 T3-builder idle)" "$(session 22222222 T3-reviewer waiting blocked)"
    run_bin -1 team-sweep --json
    assert_equal "$(jq -c 'map([.task, .kind, .session])' <<<"$output")" '[["T3","waiting-input","22222222"]]'
  done

  # Nor does a merge due, which stands in for the task's other findings.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer waiting blocked)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session])' <<<"$output")" \
    '[["T3","merge-due",null],["T3","waiting-input","11111111"]]'
  no_github

  # An ops session's write prompt is the one dialog Daniel answers, on their phone.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T3
  launch T3 ops 11111111
  sessions "$(session 11111111 T3-ops waiting blocked)"
  run_bin -1 team-sweep
  next="read claude logs 11111111: a production write's prompt is Daniel's to approve or decline on their phone, so tell them in #coordinator that it waits; settle any other dialog with the recover-worker skill's dialog rung"
  assert_equal "$output" "T3 waiting-input: T3-ops 11111111 is waiting for input, with a dialog open; next: $next"
}

@test "silent: a live, idle session with no ledger event for its task since its launch" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T8 silent: T8-builder 4f2a9c1e is idle with no ledger event since its launch at 2026-10-22T02:10:00Z; next: read claude logs 4f2a9c1e, then send it one line or log what is known with team-log"
  # Busy is not silent.
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  run_bin -0 team-sweep
  # Any event of the task after the launch is a report; another task's event is not.
  sessions "$(session 4f2a9c1e T8-builder idle)"
  opened T9
  launch T9 builder 99999999
  sessions "$(session 4f2a9c1e T8-builder idle)" "$(session 99999999 T9-builder busy working)"
  run_bin -1 team-sweep
  assert_contains "$output" "T8 silent"
  event T8 ticket-done '{ticket: "1", commits: ["abc1234"]}'
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T8 no-worker: every live worker is idle with a ledger event since its launch"
}

@test "T278's B5: a launch past an open ask parks nothing, so the sweep watches its worker; an ask no launch passed parks the task" {
  opened T8
  event T8 plan-approved '{by: "coordinator"}'
  launch T8 builder 4f2a9c1e
  event T8 asked '{id: "q1", text: "which import?"}'
  event T8 waiting '{on: "Daniel", cause: "ask", ask: "q1", reason: "ask q1"}'
  ledger_line '{ts: "2026-10-22T02:20:00Z", task: "T8", event: "launch", role: "builder", session: "5e5e5e5e",
    worktree: "/w/1", toolkits: [], project: "proj", branch: "feat/T8-work"}'
  sessions "$(session 5e5e5e5e T8-builder idle)"
  # A launch that did not name the ask leaves the task parked on it: no finding.
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # One that went past it (team-worker --past-ask q1) is watched: idle with no event, it is silent.
  ledger_line '{ts: "2026-10-22T02:30:00Z", task: "T8", event: "launch", role: "builder", session: "6e6e6e6e",
    worktree: "/w/1", toolkits: [], project: "proj", branch: "feat/T8-work", past_ask: ["q1"]}'
  sessions "$(session 6e6e6e6e T8-builder idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T8 silent: T8-builder 6e6e6e6e is idle with no ledger event since its launch at 2026-10-22T02:30:00Z; next: read claude logs 6e6e6e6e, then send it one line or log what is known with team-log"
}

@test "a denied finds nothing new: it is no report, parks nothing and clears no park" {
  local denied='{role: "builder", session: "4f2a9c1e", what: "Bash", why: "[deny rule] git reset * --hard*"}'
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder idle)"
  run_bin -1 team-sweep
  local silent=$output
  # A denial the worker went past is not a report: an idle session after it is still silent.
  event T8 denied "$denied"
  run_bin -1 team-sweep
  assert_equal "$output" "$silent"
  # Busy, it is at work, as with no denial.
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  run_bin -0 team-sweep
  # After a report, a denial leaves the next step with the coordinator, as before it.
  event T8 ticket-done '{ticket: "1", commits: ["abc1234"]}'
  sessions "$(session 4f2a9c1e T8-builder idle)"
  run_bin -1 team-sweep
  local handed_back=$output
  assert_contains "$handed_back" "T8 no-worker: every live worker is idle with a ledger event since its launch"
  event T8 denied "$denied"
  run_bin -1 team-sweep
  assert_equal "$output" "$handed_back"
  # It clears no park: a blocked task stays parked, and a task with no worker is not parked by it.
  event T8 blocked '{reason: "the push was refused"}'
  event T8 denied "$denied"
  run_bin -0 team-sweep
  opened T9
  launch T9 builder 99999999
  event T9 denied '{role: "builder", what: "Bash", why: "no verdict"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T9 no-worker: no live session among its 1 launch (latest T9-builder 99999999); next: read claude logs 99999999 for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  no_github
}

@test "silent judges each live session by its own latest launch" {
  opened T8
  launch T8 planner 11111111
  event T8 plan-approved '{by: "daniel"}'
  launch T8 builder 22222222
  sessions "$(session 11111111 T8-planner idle)" "$(session 22222222 T8-builder idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T8 silent: T8-builder 22222222 is idle with no ledger event since its launch at 2026-10-22T02:10:00Z; next: read claude logs 22222222, then send it one line or log what is known with team-log"
  # An interactive session has no short id: it is matched by the start of its full session id.
  stub_reply claude "$(jq -cn '[{kind: "interactive", sessionId: "22222222-aaaa-4bbb-8ccc-dddddddddddd",
    name: "T8-builder", status: "idle", cwd: "/w/1"}]')"
  run_bin -1 team-sweep
  assert_contains "$output" "T8 silent: T8-builder 22222222 is idle"
}

@test "a session launched again is judged by its latest launch" {
  opened T8
  launch T8 builder 22222222
  event T8 ticket-done '{ticket: "1", commits: ["abc1234"]}'
  launch T8 builder 22222222
  sessions "$(session 22222222 T8-builder idle)"
  run_bin -1 team-sweep
  assert_contains "$output" "T8 silent: T8-builder 22222222 is idle"
}

@test "stalled: a busy session of an open task whose transcript has not been written for 50 minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  transcript 4f2a9c1e 40
  run_bin -0 team-sweep
  transcript 4f2a9c1e 55
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next: read claude logs 4f2a9c1e, then follow the recover-worker skill's stalled rung"
  transcript 4f2a9c1e 425
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 7h05m with no tool call running; next:"
}

@test "stalled: a subagent's transcript written since counts as the session's progress" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  transcript 4f2a9c1e 120
  transcript 4f2a9c1e 5 a1b2c3d4e5f60718
  run_bin -0 team-sweep
  transcript 4f2a9c1e 60 a1b2c3d4e5f60718
  run_bin -1 team-sweep
  assert_contains "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 1h00m with no tool call running; next:"
}

@test "stalled: never for an idle or blocked session, a parked task, or a session with no transcript" {
  opened T8
  launch T8 builder 4f2a9c1e
  transcript 4f2a9c1e 120
  sessions "$(session 4f2a9c1e T8-builder idle)"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T8 silent: T8-builder 4f2a9c1e"
  sessions "$(session 4f2a9c1e T8-builder busy blocked)"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T8 waiting-input: T8-builder 4f2a9c1e"
  event T8 ticket-done '{ticket: "1", commits: ["abc1234"]}'
  sessions "$(session 4f2a9c1e T8-builder idle)"
  run_bin -1 team-sweep
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T8 no-worker: every live worker is idle"
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  event T8 held '{reason: "waiting on Daniel"}'
  run_bin -0 team-sweep
  # Not held, it is stalled; without its transcript, which cannot be found, it is not.
  event T8 resumed
  run_bin -1 team-sweep
  assert_contains "$output" "T8 stalled"
  rm "$HOME/.claude/projects/-w-1/4f2a9c1e-1111-4222-8333-444455556666.jsonl"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$stderr" ""
}

@test "stalled: --json carries it with its task, kind, session, name and next step" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  transcript 4f2a9c1e 55
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map(del(.text))' <<<"$output")" \
    "[{\"task\":\"T8\",\"kind\":\"stalled\",\"session\":\"4f2a9c1e\",\"name\":\"T8-builder\",\"next\":\"read claude logs 4f2a9c1e, then follow the recover-worker skill's stalled rung\"}]"
  assert_equal "$(jq -r '.[0].text' <<<"$output")" \
    "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next: read claude logs 4f2a9c1e, then follow the recover-worker skill's stalled rung"
}

@test "stalled: --wait ends on a new one once it has stood for three minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  transcript 4f2a9c1e 1
  looks "[$(session 4f2a9c1e T8-builder busy working)]"
  # Written a minute before the first look, it has been quiet for 55 minutes at the second (1:00).
  echo "touch -d @\$((\$(date +%s) - 55 * 60)) '$HOME/.claude/projects/-w-1/4f2a9c1e-1111-4222-8333-444455556666.jsonl'" \
    >"$BATS_TEST_TMPDIR/at-look.1"
  run_bin -0 --separate-stderr team-sweep --wait
  assert_equal "$stderr" ""
  assert_contains "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next:"
  # Seen at the second look (1:00), it has stood three minutes at the fifth (4:00).
  assert_equal "$(waits)" 4
}

@test "stalled: a transcript quieter than the limit is never opened, so a malformed one changes nothing" {
  opened T8
  launch T8 builder 4f2a9c1e
  opened T9
  launch T9 builder 9a8b7c6d
  sessions "$(session 4f2a9c1e T8-builder busy working)" "$(session 9a8b7c6d T9-builder busy working)"
  printf 'not json\n\xff\xfe{"type":\n' | transcript - 4f2a9c1e 40
  printf '{"type":"user","timestamp":\n\xff\n' | transcript - 9a8b7c6d 40
  chmod 000 "$HOME/.claude/projects/-w-1/9a8b7c6d-1111-4222-8333-444455556666.jsonl"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  # Past it, a line that is not JSON is skipped.
  printf 'not json\n\xff\xfe{"type":\n' | transcript - 4f2a9c1e 55
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "${#lines[@]}" 1
  assert_contains "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next:"
}

@test "stalled: T121's watch, moved to the background at its cap 7 hours ago, is named with both times and none of the transcript's content" {
  opened T121
  launch T121 builder 21de9a86
  sessions "$(session 21de9a86 T121-builder busy working)"
  { call toolu_01 435 Bash $'cd /w/1 && gh pr checks 217 --watch\necho done'; result toolu_01 425 background; } |
    transcript - 21de9a86 425
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T121 stalled: T121-builder 21de9a86 has written nothing for 7h05m, waiting on \"gh pr checks 217 --watch\" (Bash, in the background, running 7h15m); next: read claude logs 21de9a86, then follow the recover-worker skill's stalled rung"
  no_markers
  run_bin -1 team-sweep --json
  assert_equal "$(jq -r '.[0].kind' <<<"$output")" stalled
  no_markers
}

@test "stalled: a long test run in the background passes at 40 minutes, and is named at 55" {
  opened T8
  launch T8 builder 4f2a9c1e
  opened T9
  launch T9 builder 9a8b7c6d
  sessions "$(session 4f2a9c1e T8-builder busy working)" "$(session 9a8b7c6d T9-builder busy working)"
  { call toolu_01 41 Bash "npx playwright test" background; result toolu_01 41 background; } | transcript - 4f2a9c1e 40
  call toolu_02 40 Bash "tests/run" | transcript - 9a8b7c6d 40
  run_bin -0 team-sweep
  { call toolu_01 56 Bash "npx playwright test" background; result toolu_01 56 background; } | transcript - 4f2a9c1e 55
  call toolu_02 61 Bash "cd /w/1; tests/run" | transcript - 9a8b7c6d 55
  run_bin -1 team-sweep
  assert_equal "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m, waiting on \"npx playwright test\" (Bash, in the background, running 56m); next: read claude logs 4f2a9c1e, then follow the recover-worker skill's stalled rung
T9 stalled: T9-builder 9a8b7c6d has written nothing for 55m, waiting on \"tests/run\" (Bash, running 1h01m); next: read claude logs 9a8b7c6d, then follow the recover-worker skill's stalled rung"
}

@test "stalled: a gate run passes at 2 hours, and is named at 3 hours 10 minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  local gate='no-mistakes axi run --intent "the wait always ends"'
  { call toolu_01 121 Bash "$gate" background; result toolu_01 121 background; } | transcript - 4f2a9c1e 120
  run_bin -0 team-sweep
  { call toolu_01 191 Bash "$gate" background; result toolu_01 191 background; } | transcript - 4f2a9c1e 190
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 3h10m, waiting on \"$gate\" (Bash, in the background, running 3h11m); next:"
  # A word that only contains it is not the gate.
  { call toolu_01 191 Bash "grep -r no-mistakes-config ." background; result toolu_01 191 background; } |
    transcript - 4f2a9c1e 120
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 2h00m, waiting on \"grep -r no-mistakes-config .\""
}

@test "stalled: a wait on a PR's checks passes past 50 minutes, ending by about 100, and is named at 1 hour 55 minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  local wait='/home/x/agent-team/bin/team-ci-wait https://github.com/owner/proj/pull/217 a1b2c3d'
  { call toolu_01 106 Bash "$wait" background; result toolu_01 106 background; } | transcript - 4f2a9c1e 105
  run_bin -0 team-sweep
  { call toolu_01 116 Bash "$wait" background; result toolu_01 116 background; } | transcript - 4f2a9c1e 115
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 1h55m, waiting on \"$wait\" (Bash, in the background, running 1h56m); next:"
}

@test "stalled: a team-ci-run wait on a branch's CI run, which may sleep 90 minutes through GitHub's rate limit before its wait, passes at 3 hours 20 minutes, and is named at 3 hours 30 minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  local wait='/home/x/agent-team/bin/team-ci-run proj feat/T8-x 5413b8ce777cea7ed3f1ebb0fdf6802072f1d7a3'
  { call toolu_01 201 Bash "$wait" background; result toolu_01 201 background; } | transcript - 4f2a9c1e 200
  run_bin -0 team-sweep
  { call toolu_01 211 Bash "$wait" background; result toolu_01 211 background; } | transcript - 4f2a9c1e 210
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 3h30m, waiting on \"$wait\" (Bash, in the background, running 3h31m); next:"
  # Beside a team-ci-wait, the longer limit holds it.
  { call toolu_01 201 Bash "team-ci-wait --run 7 proj && $wait" background; result toolu_01 201 background; } |
    transcript - 4f2a9c1e 200
  run_bin -0 team-sweep
  # A name that only contains it is no wait on CI: the default limit holds it.
  { call toolu_01 56 Bash "team-ci-runner proj feat/T8-x" background; result toolu_01 56 background; } |
    transcript - 4f2a9c1e 55
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 55m, waiting on \"team-ci-runner proj feat/T8-x\""
}

@test "stalled: the copies a transcript keeps of each request leave a background team-ci-run running, under its own limit, until its notice" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  local wait='/home/x/agent-team/bin/team-ci-run proj feat/T8-x 5413b8ce777cea7ed3f1ebb0fdf6802072f1d7a3'
  { call toolu_01 79 Bash "$wait" background; result toolu_01 79 background; } | with_request_copies | transcript - 4f2a9c1e 78
  run_bin -0 team-sweep
  { call toolu_01 211 Bash "$wait" background; result toolu_01 211 background; } | with_request_copies | transcript - 4f2a9c1e 210
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 3h30m, waiting on \"$wait\" (Bash, in the background, running 3h31m); next:"
  { call toolu_01 79 Bash "$wait" background; result toolu_01 79 background; notified toolu_01 56; } |
    with_request_copies | transcript - 4f2a9c1e 55
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next:"
}

@test "stalled: a background call stopped with TaskStop is not running, with a compaction before the stop or none, and the call still running is named" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  local wait='/home/x/agent-team/bin/team-ci-run proj feat/T8-x 5413b8ce777cea7ed3f1ebb0fdf6802072f1d7a3' compaction
  for compaction in '' 'compacted 240'; do
    { call toolu_01 250 Bash "gh run watch 7" background; result toolu_01 250 background b1watch01
      $compaction
      stopped toolu_02 230 b1watch01; } >"$BATS_TEST_TMPDIR/stopped"
    { cat "$BATS_TEST_TMPDIR/stopped"
      call toolu_03 211 Bash "$wait" background; result toolu_03 211 background b2cirun02; } |
      with_request_copies | transcript - 4f2a9c1e 210
    run_bin -1 team-sweep
    assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 3h30m, waiting on \"$wait\" (Bash, in the background, running 3h31m); next:"
    no_markers
    with_request_copies <"$BATS_TEST_TMPDIR/stopped" | transcript - 4f2a9c1e 55
    run_bin -1 team-sweep
    assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next:"
  done
}

@test "stalled: the gate, team-thread wait, team-ci-wait and team-ci-run limits read the whole command, though only its first line is named" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  call toolu_01 121 Bash $'export A=1\nno-mistakes run' | transcript - 4f2a9c1e 120
  run_bin -0 team-sweep
  call toolu_01 121 Bash "$(printf 'x%.0s' {1..100}) && no-mistakes run" | transcript - 4f2a9c1e 120
  run_bin -0 team-sweep
  call toolu_01 361 Bash $'set -e\nteam-thread wait T8 1563171945980370967' | transcript - 4f2a9c1e 360
  run_bin -0 team-sweep
  call toolu_01 96 Bash $'cd /w/1\nteam-ci-wait https://github.com/owner/proj/pull/217' | transcript - 4f2a9c1e 95
  run_bin -0 team-sweep
  call toolu_01 96 Bash $'cd /w/1\nteam-ci-run proj feat/T8-x 5413b8ce777cea7ed3f1ebb0fdf6802072f1d7a3' | transcript - 4f2a9c1e 95
  run_bin -0 team-sweep
  call toolu_01 191 Bash $'export A=1\nno-mistakes run' | transcript - 4f2a9c1e 190
  run_bin -1 team-sweep
  assert_contains "$output" "T8-builder 4f2a9c1e has written nothing for 3h10m, waiting on \"export A=1\" (Bash, running 3h11m); next:"
}

@test "stalled: never while a call waits on Daniel with team-thread wait, whatever else runs" {
  opened T8
  launch T8 planner 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-planner busy working)"
  { call toolu_01 400 Bash "npx playwright test" background; result toolu_01 400 background
    call toolu_02 361 Bash '/home/x/agent-team/bin/team-thread wait T8 1563171945980370967'; } | transcript - 4f2a9c1e 360
  run_bin -0 team-sweep
}

@test "stalled: a session with nothing running says so, and a call that ended is not running" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  { call toolu_01 60 Bash "tests/run bats"; result toolu_01 56
    call toolu_02 58 Bash "npx playwright test" background; result toolu_02 58 background; notified toolu_02 57
    call toolu_03 57 Bash "team-checks" background; result toolu_03 57 background; notified toolu_03 56 user
    call toolu_04 56 WebFetch; result toolu_04 55; } | transcript - 4f2a9c1e 55
  run_bin -1 team-sweep
  assert_equal "$output" "T8 stalled: T8-builder 4f2a9c1e has written nothing for 55m with no tool call running; next: read claude logs 4f2a9c1e, then follow the recover-worker skill's stalled rung"
  no_markers
}

@test "stalled: a call started before the session's process is not running" {
  opened T8
  launch T8 builder 4f2a9c1e
  # Relaunched 30 minutes ago: the watch an hour ago belongs to the session's earlier process.
  sessions "$(session 4f2a9c1e T8-builder busy working "$((($(date +%s) - 30 * 60) * 1000))")"
  { call toolu_01 60 Bash "gh pr checks 217 --watch" background; result toolu_01 60 background
    call toolu_02 56 Read; } | transcript - 4f2a9c1e 55
  run_bin -1 team-sweep
  assert_contains "$output" "has written nothing for 55m with no tool call running; next:"
}

@test "stalled: a subagent's hung call is named as a subagent's, before the Agent call waiting on it, and other tools by name" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  call toolu_01 70 Agent | transcript - 4f2a9c1e 70
  call toolu_02 65 Bash "cd /w/1 && npm test -- --watch" | transcript - 4f2a9c1e 60 a1b2c3d4e5f60718
  run_bin -1 team-sweep
  assert_contains "$output" "has written nothing for 1h00m, waiting on \"npm test -- --watch\" (Bash in a subagent, running 1h05m), and 1 more running; next:"
  call toolu_02 65 WebFetch | transcript - 4f2a9c1e 60 a1b2c3d4e5f60718
  run_bin -1 team-sweep
  assert_contains "$output" "has written nothing for 1h00m, waiting on WebFetch (in a subagent, running 1h05m), and 1 more running; next:"
  rm "$HOME/.claude/projects/-w-1/4f2a9c1e-1111-4222-8333-444455556666/subagents/agent-a1b2c3d4e5f60718.jsonl"
  run_bin -1 team-sweep
  assert_contains "$output" "has written nothing for 1h10m, waiting on Agent (running 1h10m); next:"
}

@test "stalled: of two running calls the foreground one, which holds the turn, is named" {
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  { call toolu_01 90 Bash "npx playwright test" background; result toolu_01 90 background
    call toolu_02 60 Bash "$(printf 'x%.0s' {1..120})"; } | transcript - 4f2a9c1e 55
  run_bin -1 team-sweep
  assert_contains "$output" "has written nothing for 55m, waiting on \"$(printf 'x%.0s' {1..100})\" (Bash, running 1h00m), and 1 more running; next:"
}

@test "stalled: the reader prints only times, tool names, ids, commands, their limits and the background marks" {
  sessions_json=$(jq -cs . <<<"$(session 4f2a9c1e T8-builder busy working)")
  { call toolu_01 90 Bash "npx playwright test" background; result toolu_01 90 background; notified toolu_01 80
    call toolu_02 70 Bash "tests/run" background; result toolu_02 70 background; notified toolu_02 65 user
    call toolu_03 60 WebFetch; result toolu_03 59
    call toolu_04 58 Bash "gh pr checks 217 --watch" background; result toolu_04 58 background
    call toolu_05 57 Bash $'export A=1\nno-mistakes run' background; result toolu_05 57 background
    call toolu_06 56 Read; } | transcript - 4f2a9c1e 55
  run --separate-stderr "$TEAM_TEAMD" session activity --parse-after 3000 <<<"$sessions_json"
  assert_equal "$status" 0
  assert_equal "$stderr" ""
  no_markers
  assert_equal "$(jq -c '.[] | {quiet: (.quiet / 60 | floor), running: [.running[] | del(.since, .seconds)]}' <<<"$output")" \
    '{"quiet":55,"running":[{"tool":"Bash","command":"gh pr checks 217 --watch","limit":null,"background":true,"subagent":false},{"tool":"Bash","command":"export A=1","limit":"gate","background":true,"subagent":false},{"tool":"Read","command":null,"limit":null,"background":false,"subagent":false}]}'
  assert_equal "$(jq -r '.[].running[0] | "\(.since | test("^[0-9-]+T[0-9:.]+Z$")) \(.seconds / 60 | floor)"' <<<"$output")" "true 58"
}

@test "activity: a reader that fails is a finding naming its reason, and the other findings still come" {
  opened T3
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder busy working)"
  transcript 4f2a9c1e 55
  # A teamd whose session activity fails, naming a path under HOME; every other call is the real
  # teamd's.
  activity_teamd <<EOF
echo "could not read $HOME/.claude/projects: permission denied" >&2
exit 1
EOF
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T3 no-worker: opened with no worker launched; next: launch one with team-worker, or log what is known with team-log
activity: could not read ~/.claude/projects: permission denied, so no busy worker is found stalled: fix what teamd session activity names"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"activity","session":null,"name":null,"next":"fix what teamd session activity names"}'
  # A reader that prints no JSON object is as one that fails.
  activity_teamd <<'EOF'
echo '[]'
EOF
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "${lines[1]}" "activity: teamd session activity printed no JSON object, so no busy worker is found stalled: fix what teamd session activity names"
}

@test "activity: a session with a transcript and no startedAt in epoch milliseconds fails the reader closed" {
  opened T8
  launch T8 builder 4f2a9c1e
  transcript 4f2a9c1e 1
  transcript 9a8b7c6d 1
  local started
  for started in null '"2026-10-22T02:00:00Z"' 1761098400000.5 true -1; do
    sessions "$(session 4f2a9c1e T8-builder busy working)" "$(session 9a8b7c6d other idle '' "$started")"
    run_bin -1 --separate-stderr team-sweep
    assert_equal "$stderr" ""
    assert_equal "$output" "activity: session 9a8b7c6d has no startedAt in epoch milliseconds in the session list, which tells its running tool calls from an earlier process's, so no busy worker is found stalled: fix what teamd session activity names"
  done
  # Missing, it fails the same; a session with no transcript is never read, so it does not matter.
  sessions "$(session 4f2a9c1e T8-builder busy working)" "$(session 9a8b7c6d other idle | jq -c 'del(.startedAt)')"
  run_bin -1 team-sweep
  assert_contains "$output" "activity: session 9a8b7c6d has no startedAt"
  rm "$HOME/.claude/projects/-w-1/9a8b7c6d-1111-4222-8333-444455556666.jsonl"
  run_bin -0 team-sweep
}

@test "activity: --wait ends on a reader that starts failing once it has stood for three minutes" {
  opened T8
  launch T8 builder 4f2a9c1e
  transcript 4f2a9c1e 1
  looks "[$(session 4f2a9c1e T8-builder busy working)]" "[$(session 4f2a9c1e T8-builder busy working null)]"
  run_bin -0 --separate-stderr team-sweep --wait
  assert_equal "$stderr" ""
  assert_contains "$output" "activity: session 4f2a9c1e has no startedAt"
  # Seen at the second look (1:00), it has stood three minutes at the fifth (4:00).
  assert_equal "$(waits)" 4
}

@test "findings come in task number order" {
  opened T10
  opened T9
  launch T9 reviewer 88888888
  launch T9 builder 99999999
  opened T2
  sessions "$(session 33333333 T3-builder idle)" "$(session 99999999 T9-builder idle)" \
    "$(session 88888888 T9-reviewer idle blocked)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" \
    '[["T2","no-worker"],["T3","stray"],["T9","waiting-input"],["T9","silent"],["T10","no-worker"]]'
}

@test "stray: a live team session whose task is closed or not in the ledger" {
  opened T7
  launch T7 builder 77777777
  event T7 closed '{archive: [], returned: [], kept: []}'
  sessions "$(session 77777777 T7-builder idle)" "$(session 88888888 T42-reviewer busy working)" \
    "$(session 3169fcbd coordinator busy working)" "$(session 12345678 T7 idle)" \
    "$(session 23456789 conventioner-2b idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 stray: T7-builder 77777777 is live but T7 is closed; next: read claude logs 77777777 for anything left to log, then stop it with claude stop 77777777
T42 stray: T42-reviewer 88888888 is live but T42 is not in the ledger; next: read claude logs 88888888 for anything left to log, then stop it with claude stop 88888888"
}

@test "coordinator-twin: another session named coordinator on this machine, beside the one the sweep runs in" {
  sessions "$(session 3169fcbd coordinator busy working)" "$(session 5e7b1c04 coordinator idle blocked 1762596000000)" \
    "$(jq -cn '{pid: 5151, cwd: "/home/x", kind: "interactive", startedAt: 1762682400000,
      sessionId: "c0ffee00-1111-4222-8333-444455556666", name: "coordinator", status: "idle"}')"
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -1 team-sweep
  assert_equal "$output" "coordinator-twin: coordinator 5e7b1c04 (background, blocked, started 2025-11-08T10:00:00Z) is a second session named coordinator on this machine; next: read claude logs 5e7b1c04 for anything left to log, then stop it with claude stop 5e7b1c04
coordinator-twin: coordinator c0ffee00 (interactive, idle, started 2025-11-09T10:00:00Z) is a second session named coordinator on this machine; next: ask Daniel to end it, an interactive session, pid 5151"
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name])' <<<"$output")" \
    '[[null,"coordinator-twin","5e7b1c04","coordinator"],[null,"coordinator-twin","c0ffee00","coordinator"]]'
}

@test "coordinator-twin: with no session of its own to tell apart, the sweep names every coordinator, each if it is not you" {
  sessions "$(session 3169fcbd coordinator busy working)" "$(session 5e7b1c04 coordinator idle blocked)"
  run_bin -1 team-sweep
  assert_equal "$output" "coordinator-twin: coordinator 3169fcbd (background, working, started 2025-10-22T02:00:00Z) is one of 2 sessions named coordinator on this machine; next: if it is not you, read claude logs 3169fcbd for anything left to log, then stop it with claude stop 3169fcbd
coordinator-twin: coordinator 5e7b1c04 (background, blocked, started 2025-10-22T02:00:00Z) is one of 2 sessions named coordinator on this machine; next: if it is not you, read claude logs 5e7b1c04 for anything left to log, then stop it with claude stop 5e7b1c04"
}

@test "coordinator-twin: a twin with no startedAt reads as started at an unknown time, and the sweep still runs" {
  sessions "$(session 3169fcbd coordinator busy working)" \
    "$(session 5e7b1c04 coordinator idle blocked | jq -c 'del(.startedAt)')"
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "coordinator-twin: coordinator 5e7b1c04 (background, blocked, started at an unknown time) is a second session named coordinator on this machine; next: read claude logs 5e7b1c04 for anything left to log, then stop it with claude stop 5e7b1c04"
}

@test "coordinator-twin: one coordinator, the sweep's own or another, finds nothing" {
  sessions "$(session 3169fcbd coordinator busy working)"
  run_bin -0 team-sweep
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -0 team-sweep
  CLAUDE_CODE_SESSION_ID=0badf00d-1111-4222-8333-444455556666 run_bin -0 team-sweep
}

@test "the load check's T0 sessions are never stray: T0 is the load check, not a task" {
  sessions "$(session 6f93fe38 T0-ops busy blocked)" "$(session 4f2a9c1e T0-planner idle)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "a closed task finds nothing but its stray sessions" {
  opened T7
  event T7 closed '{archive: [], returned: [], kept: []}'
  run_bin -0 team-sweep
}

@test "parked tasks never find no-worker, silent or a waiting-input with no dialog open" {
  local kind
  for kind in held blocked paused; do
    : >"$TEAM_HOME/ledger.jsonl"
    opened T3
    launch T3 builder 11111111
    event T3 "$kind" '{reason: "waiting on Daniel"}'
    opened T4
    launch T4 builder 22222222
    launch T4 reviewer 33333333
    event T4 "$kind" '{reason: "waiting on Daniel"}'
    sessions "$(session 22222222 T4-builder idle blocked)" "$(session 33333333 T4-reviewer idle)"
    run_bin -0 team-sweep
  done
}

@test "a guard reviewer that is gone leaves its task no worker, and one at work does not" {
  opened T3
  launch T3 builder 11111111
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  launch T3 reviewer 22222222
  # Just now, so the checks wait beside the guard review is not overdue.
  ledger_line --arg ts "$(minutes_ago 1)" '{ts: $ts, task: "T3", event: "review", verdict: "pass", head: "1234567", guarded: ["ci"]}'
  event T3 'done' '{role: "reviewer", session: "22222222"}'
  event T3 launch '{role: "reviewer", session: "33333333", worktree: "/w/1", toolkits: [], project: "proj",
    branch: "feat/T3-work", brief: "brief-guard-review-1"}'
  sessions "$(session 11111111 T3-builder idle blocked)" "$(session 33333333 T3-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  sessions "$(session 11111111 T3-builder idle blocked)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" '[["T3","no-worker"]]'
}

@test "a guard reviewer that is gone leaves its task no worker though a reviewer of its other project was launched later" {
  opened T3
  launch T3 builder 11111111
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "1234567"}'
  launch T3 reviewer 22222222
  ledger_line --arg ts "$(minutes_ago 1)" '{ts: $ts, task: "T3", event: "review", verdict: "pass", head: "1234567", guarded: ["ci"]}'
  event T3 'done' '{role: "reviewer", session: "22222222"}'
  event T3 launch '{role: "reviewer", session: "33333333", worktree: "/w/1", toolkits: [], project: "proj",
    branch: "feat/T3-work", brief: "brief-guard-review-1"}'
  event T3 launch '{role: "reviewer", session: "44444444", worktree: "/w/2", toolkits: [], project: "other",
    branch: "feat/T3-work", brief: "brief-review-2"}'
  ledger_line --arg ts "$(minutes_ago 1)" '{ts: $ts, task: "T3", event: "review", verdict: "pass", head: "7654321", guarded: []}'
  event T3 'done' '{role: "reviewer", session: "44444444"}'
  sessions "$(session 11111111 T3-builder idle blocked)" "$(session 33333333 T3-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  sessions "$(session 11111111 T3-builder idle blocked)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" '[["T3","no-worker"]]'
}

@test "a pending ask parks a task until it is answered" {
  opened T3
  launch T3 builder 11111111
  event T3 asked '{id: "q1", text: "Which bot?"}'
  event T3 asked '{id: "q2", text: "Which channel?"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q1", answer: "Hub"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q2", answer: "general"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker"
}

@test "an ask that names its tickets parks the task only while none of its work is unfinished" {
  opened T3
  launch T3 builder 11111111
  event T3 asked '{id: "prune", text: "Prune phase 2?", tickets: ["03", "04"]}'
  # The builder launched beside it is still watched: gone with no done, the task has no worker.
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker"
  # Once its work is done, what is left waits on the ask: parked.
  event T3 'done' '{role: "builder", session: "11111111"}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Answered, it parks nothing.
  event T3 answered '{id: "prune", answer: "yes"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker"
}

@test "a merge ask settled by a merge-approved naming its URL no longer parks the task, while a script ask naming it does" {
  opened T3
  launch T3 builder 11111111
  event T3 asked '{id: "merge", text: "merge it? https://github.com/o/r/pull/5 at 0123456"}'
  run_bin -0 team-sweep
  event T3 merge-approved '{url: "https://github.com/o/r/pull/5", message: "1563000000000000001"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker"
  event T3 asked '{id: "startup", text: "run it before https://github.com/o/r/pull/5 merges?",
    script: "/w/3/fix.sh", sha256: ("a" * 64)}'
  event T3 merge-approved '{url: "https://github.com/o/r/pull/5", message: "1563000000000000002"}'
  run_bin -0 team-sweep
}

@test "awaiting merge parks a task; a later findings review on the same head does not" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  # Merges stopped for the task, so the sweep names no merge either.
  said T3 merge-default-withdrawn task 1563000000000000005
  run_bin -0 team-sweep
  event T3 review '{verdict: "findings", head: "a1b2c3d"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker"
  no_github
}

# ci <task> <outcome> [<head>] [<ts>]: team-next <task> --ci's end on PR 5 of proj at <head>
# (a1b2c3d4e5 by default), logged at <ts> (02:00 on 2026-10-22 by default).
ci() {
  ledger_line --arg t "$1" --arg o "$2" --arg head "${3:-a1b2c3d4e5}" --arg ts "${4:-2026-10-22T02:00:00Z}" \
    '{ts: $ts, task: $t, event: "ci", url: "https://github.com/owner/proj/pull/5", head: $head, outcome: $o}'
}

# Task <task>'s PR 5 of proj reviewed and passed at its head, and its checks wait ended green,
# with no plan approved.
passed_pr() {
  event "$1" pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  event "$1" review '{verdict: "pass", head: "a1b2c3d4e5", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci "$1" passed
}

# Task <task>'s plan approved by the coordinator, as team-log records it.
approved() {
  event "$1" plan-approved '{by: "coordinator", plan: {"tasks/T3/plan.md": "0000"}, scope: ["src/"]}'
}

# Task <task>'s PR 5 of proj reviewed and passed at its head, its plan approved: its gates
# hold on the ledger.
approved_pr() {
  approved "$1"
  passed_pr "$1"
}

# said <task> <kind> <scope> <message>: Daniel's stop of merges (merge-default-withdrawn) or their
# giving them back (merge-default-restored) for <scope> (task, a project or all), logged under
# <task>, in #coordinator.
said() {
  event "$1" "$2" "{scope: \"$3\", message: \"$4\", channel: \"1562000000000000000\"}"
}

# Register <project> beside proj, at owner/<project>: register <project>
register() {
  printf '%s\n' "[$1]" "repo = \"owner/$1\"" "path = \"projects/$1\"" 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    "[$1.pool]" 'provider = "git"' "slots = [\"slots/$1/1\"]" >>"$TEAM_HOME/projects.toml"
}

# T3's merge-due line for PR 5.
due() {
  echo "T3 merge-due: awaiting the merge of https://github.com/owner/proj/pull/5, whose gates hold; next: run team-merge T3"
}

# T3's merge-held line for PR 5, whose first reason is <reason>: merge_held <reason> [<head7>]
merge_held() {
  echo "T3 merge-held: https://github.com/owner/proj/pull/5 at ${2:-a1b2c3d} does not merge: $1; next: clear it (sops/merging.md, \"When a gate does not hold\"), then run team-merge T3"
}

@test "merge-due: an awaiting-merge task whose gates hold and nothing else parking it" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name, .next])' <<<"$output")" \
    '[["T3","merge-due",null,null,"run team-merge T3"]]'
  no_github

  # An ask naming the PR's URL, as one logged before merges asked nobody, parks it again, until the
  # merge-approved settles it.
  event T3 asked '{id: "merge", text: "Merge https://github.com/owner/proj/pull/5 at a1b2c3d?"}'
  run_bin -0 team-sweep
  event T3 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1563000000000000002", head: "a1b2c3d"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"

  # Merged, it is told to close.
  event T3 merged '{pr: 5, merge: "9999999", head: "a1b2c3d", by: "1563000000000000002", url: "https://github.com/owner/proj/pull/5"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker: merged and not closed"
}

@test "queue-wait: a PR in the merge queue with no team-merge holding the task's lock, and no merge-due for it" {
  local url=https://github.com/owner/proj/pull/5 pid
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 queue-wait: PR $url is in the merge queue since 2026-10-22T03:00:00Z with no team-merge waiting on it; next: run team-merge T3 with Bash run_in_background, which goes on waiting and logs how it ends"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name, .next])' <<<"$output")" \
    '[["T3","queue-wait",null,null,"run team-merge T3 with Bash run_in_background, which goes on waiting and logs how it ends"]]'
  # A lock file nobody holds, as a team-merge that ended leaves it, changes nothing.
  mkdir -p "$HOME/.local/state/agent-team/merge"
  echo 4242 >"$HOME/.local/state/agent-team/merge/T3.lock"
  run_bin -1 team-sweep
  assert_contains "$output" "T3 queue-wait"
  # While a team-merge holds the lock, nothing is found, and the sweep takes no lock of its own:
  # the holder's is still the only one.
  pid=$(hold_merge_lock T3)
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Another task's lock is not this one's.
  release_merge_lock "$pid"
  pid=$(hold_merge_lock T4)
  run_bin -1 team-sweep
  assert_contains "$output" "T3 queue-wait"
  release_merge_lock "$pid"
  # Dropped from the queue, the PR is merge-due again; queued again and merged, it is neither.
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "GitHub gives no reason"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  event T3 merged '{pr: 5, merge: "9999999", head: "a1b2c3d", by: "the approved plan", url: "https://github.com/owner/proj/pull/5"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 no-worker: merged and not closed, with every live worker idle (latest T3-reviewer 11111111); next: close it with team-close T3"
  no_github
}

# T526: a trial commit green on every other check, with no agent-review, held the queue 100
# minutes while nothing said so.
@test "trial-unmarked: a PR in the queue whose trial commit passed every other check with no agent-review, not while they run, nor once marked or out of the queue" {
  local url=https://github.com/owner/proj/pull/5 pid t1=5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e t2=6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f
  local reason="GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute"
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  pid=$(hold_merge_lock T3)
  unmarked() {
    ledger_line --arg url "$url" --arg ts "$1" --arg trial "$2" --arg checks "$3" --arg reason "$reason" \
      '{ts: $ts, task: "T3", event: "trial-unmarked", url: $url, head: "a1b2c3d4e5", trial: $trial, reason: $reason,
        since: "2026-10-22T03:05:00Z", checks: $checks}'
  }
  # Its other checks still running: nothing yet.
  unmarked 2026-10-22T03:15:00Z "$t1" pending
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Green on every other check: named, beside a team-merge still waiting on it.
  unmarked 2026-10-22T03:25:00Z "$t1" passed
  run_bin -1 team-sweep
  assert_equal "$output" "T3 trial-unmarked: PR $url has passed every other check on its merge queue trial commit 5e5e5e5, but has had no agent-review there since 2026-10-22T03:05:00Z: $reason; next: fix what that reason names (team-merge T3 --pr $url --holds a1b2c3d4e5 says it again, and team-land logs each look in ~/.local/state/agent-team/merge/land/owner/proj/5.log), after which team-land posts agent-review at its next look; tell Daniel if it is not yours to fix"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name])' <<<"$output")" '[["T3","trial-unmarked",null,null]]'
  # Marked, on that trial commit or the next one: nothing.
  ledger_line --arg url "$url" --arg trial "$t2" '{ts: "2026-10-22T03:40:00Z", task: "T3", event: "trial-marked", url: $url, head: "a1b2c3d4e5", trial: $trial}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # A later trial commit unmarked and green is named again, until the queue drops the PR.
  unmarked 2026-10-22T04:00:00Z "$t2" passed
  run_bin -1 team-sweep
  assert_contains "$output" "T3 trial-unmarked: PR $url has passed every other check on its merge queue trial commit 6f6f6f6"
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "GitHub gives no reason"}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Queued again, the earlier run's trial-unmarked is not this queued's.
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  release_merge_lock "$pid"
  no_github
}

@test "a queued of a head the task has since moved past stands for no PR in the queue: merge-due again, and no queue-wait" {
  local url=https://github.com/owner/proj/pull/5
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  # A push took the PR out of the queue with no team-merge waiting, so no dequeued was logged;
  # the new head is logged, reviewed and passed, and its checks are green.
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "b2c3d4e5f6"}'
  event T3 review '{verdict: "pass", head: "b2c3d4e5f6", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci T3 passed b2c3d4e5f6
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  # A fix after findings is reviewed at a head no pr event logs: the review alone moves past it.
  jq -c 'select(.event != "pr" or .head != "b2c3d4e5f6")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

@test "trial-failed: a PR the queue dropped for a failure of its own goes to the merge-base round, with no merge-due, until it is reviewed again" {
  local url=https://github.com/owner/proj/pull/5
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "failed checks",
    failed: [{name: "test", class: "pr", kind: "failed", link: "https://github.com/owner/proj/actions/runs/1/job/2", step: "Run tests"},
      {name: "data", class: "infrastructure", kind: "setup", link: "", step: ""},
      {name: "e2e", class: "rules", kind: "missing", link: "", step: ""}]}'
  # Beside a rules failure too, the PR's own failure leads, with no trial-rules: a roll-up whose
  # shards the queue cancelled once test failed reads as the rules' with no run open.
  run_bin -1 team-sweep
  assert_equal "$output" "T3 trial-failed: PR $url failed test on the merge queue's trial merge, which dropped it at 2026-10-22T03:30:00Z; next: run team-next T3 --ci, which names the builder-merge-base step and who takes it, then a rereview; never team-merge T3 on the same head"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name])' <<<"$output")" '[["T3","trial-failed",null,null]]'
  # The round's rereview ends it: the merge is due again.
  event T3 review '{verdict: "pass", head: "c3d4e5f6a7", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci T3 passed c3d4e5f6a7
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  # A drop with no failure of the PR's own is merge-due as before.
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "dequeued", url: $url, head: "c3d4e5f6a7", reason: "the checks timed out",
    failed: [{name: "data", class: "infrastructure", kind: "setup", link: "", step: ""}]}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

# A dequeued of PR 5 at 03:30 whose failed holds rules failures of Analyze (python) and
# Analyze (actions) and an infrastructure one, data: the queue's trial commit missed checks the
# base's rules require.
rules_drop() {
  ledger_line --arg url https://github.com/owner/proj/pull/5 '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5",
    reason: "Analyze (python) never reported on the trial commit, which main'"'"'s rules require",
    failed: [{name: "data", class: "infrastructure", kind: "setup", link: "", step: "Set up job"},
      {name: "Analyze (python)", class: "rules", kind: "missing", link: "", step: ""},
      {name: "Analyze (actions)", class: "rules", kind: "missing", link: "", step: ""}]}'
}

@test "trial-rules: a PR the queue dropped for a check the base's rules require and no workflow made, with no merge-due, trial-failed or queue-wait, until it is queued again" {
  local url=https://github.com/owner/proj/pull/5
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  rules_drop
  run_bin -1 team-sweep
  assert_equal "$output" "T3 trial-rules: Analyze (python) and Analyze (actions) never reported on the trial commit of $url, which main's rules require; next: run team-doctor and tell Daniel; run team-merge T3 once the rules or the workflow are fixed"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name])' <<<"$output")" '[["T3","trial-rules",null,null]]'
  # While a team-merge holds the task's lock, it is that run's to log.
  local pid
  pid=$(hold_merge_lock T3)
  run_bin -0 team-sweep
  assert_equal "$output" ""
  release_merge_lock "$pid"
  # The fixed rules' team-merge enqueues the same head again: queued, it is queue-wait's, and no
  # trial-rules.
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 queue-wait: PR $url is in the merge queue since 2026-10-22T04:00:00Z with no team-merge waiting on it; next: run team-merge T3 with Bash run_in_background, which goes on waiting and logs how it ends"
  # The gates still hold on the same head, with no review or pr event since the rules drop: once the
  # queue drops it for no failure of its own, it is merge-due again.
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "GitHub gives no reason"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

@test "trial-rules: a rules drop of a PR of the task's second project names that project's base, and a pr event of the PR ends it" {
  local url=https://github.com/owner/other/pull/9
  opened T3
  event T3 worktree-added '{project: "other", branch: "feat/T3-work", base: "dev", base_sha: "0123456", worktree: "/w/2"}'
  launch T3 reviewer 11111111
  approved T3
  sessions "$(session 11111111 T3-reviewer idle)"
  event T3 pr "{url: \"$url\", head: \"a1b2c3d\"}"
  event T3 review '{verdict: "pass", head: "a1b2c3d4e5", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T02:00:00Z", task: "T3", event: "ci", url: $url, head: "a1b2c3d4e5", outcome: "passed"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "other"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "lint never reported on the trial commit, which dev'"'"'s rules require",
    failed: [{name: "lint", class: "rules", kind: "missing", link: "", step: ""}]}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 trial-rules: lint never reported on the trial commit of $url, which dev's rules require; next: run team-doctor and tell Daniel; run team-merge T3 once the rules or the workflow are fixed"
  # A new head of the PR ends it: the drop stood for the head it named.
  event T3 pr "{url: \"$url\", head: \"b2c3d4e\"}"
  run_bin team-sweep
  assert_equal "$(grep -c trial-rules <<<"$output")" 0
  # A check the project's required_checks alone require is said as theirs, and its next step
  # names neither team-doctor nor Daniel.
  event T3 review '{verdict: "pass", head: "b2c3d4e5f6", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "queued", url: $url, head: "b2c3d4e5f6", project: "other"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:30:00Z", task: "T3", event: "dequeued", url: $url, head: "b2c3d4e5f6", reason: "data never reported on the trial commit, which the project'"'"'s required_checks require",
    failed: [{name: "data", class: "rules", kind: "missing", link: "", step: "", source: "required_checks"}]}'
  run_bin -1 team-sweep
  assert_equal "$(grep trial-rules <<<"$output")" "T3 trial-rules: data never reported on the trial commit of $url, which the project's required_checks require; next: run team-merge T3 once the project's required_checks or the workflow are fixed"
  # Beside one the rules require, each is said as what requires it.
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:31:00Z", task: "T3", event: "queued", url: $url, head: "b2c3d4e5f6", project: "other"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T06:00:00Z", task: "T3", event: "dequeued", url: $url, head: "b2c3d4e5f6", reason: "",
    failed: [{name: "data", class: "rules", kind: "missing", link: "", step: "", source: "required_checks"},
      {name: "lint", class: "rules", kind: "missing", link: "", step: "", source: "rules"}]}'
  run_bin -1 team-sweep
  assert_equal "$(grep trial-rules <<<"$output")" "T3 trial-rules: lint never reported on the trial commit of $url, which dev's rules require; data never reported on the trial commit of $url, which the project's required_checks require; next: run team-doctor and tell Daniel; run team-merge T3 once the rules, the project's required_checks or the workflow are fixed"
  # With a PR in proj too, logged since and passed, team-merge T3 alone would take that one. Its
  # review would end the drop, so the queue drops the other again after it.
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "c3d4e5f"}'
  event T3 review '{verdict: "pass", head: "c3d4e5f6a7", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T06:01:00Z", task: "T3", event: "queued", url: $url, head: "b2c3d4e5f6", project: "other"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T06:30:00Z", task: "T3", event: "dequeued", url: $url, head: "b2c3d4e5f6", reason: "",
    failed: [{name: "data", class: "rules", kind: "missing", link: "", step: "", source: "required_checks"},
      {name: "lint", class: "rules", kind: "missing", link: "", step: "", source: "rules"}]}'
  run_bin -1 team-sweep
  assert_equal "$(grep trial-rules <<<"$output")" "T3 trial-rules: lint never reported on the trial commit of $url, which dev's rules require; data never reported on the trial commit of $url, which the project's required_checks require; next: run team-doctor and tell Daniel; run team-merge T3 --pr $url once the rules, the project's required_checks or the workflow are fixed"
  no_github
}

@test "merge-due: after a runner backlog drop, says the runners are the wait and names team-merge once they are back, until a queued, and as before after any other drop" {
  local url=https://github.com/owner/proj/pull/5
  local runners="the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of owner/proj's merge queue while the backlog stands, and run team-merge T3 again once they say the runners are back"
  # backlog <time>: merge-due after a runner backlog drop of PR 5 at <time>.
  backlog() {
    echo "T3 merge-due: awaiting the merge of $url, whose gates hold; the merge queue dropped $url at $1; next: $runners"
  }
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "failed_checks",
    failed: [{name: "e2e shard 1/2", class: "infrastructure", kind: "queued", link: "", step: ""}, {name: "e2e", class: "infrastructure", kind: "missing", link: "", step: ""}]}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(backlog 2026-10-22T03:30:00Z)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .next])' <<<"$output")" \
    "$(jq -cn --arg next "$runners" '[["T3", "merge-due", $next]]')"
  # The queue's own check timeout, with no failure read on the trial commit.
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  ledger_line --arg url "$url" '{ts: "2026-10-22T04:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "checks_timed_out"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(backlog 2026-10-22T04:30:00Z)"
  # Queued again, it is queue-wait's alone; dropped for anything else, merge-due as before.
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 queue-wait:"
  [[ $output != *"runners"* ]]
  ledger_line --arg url "$url" '{ts: "2026-10-22T05:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "failed_checks",
    failed: [{name: "data", class: "infrastructure", kind: "setup", link: "", step: "Set up job"}]}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

@test "merge-due: of two PRs, the runners step of one dropped for a runner backlog names team-merge --pr on it, after team-merge --pr on one not dropped" {
  local url=https://github.com/owner/proj/pull/5 other=https://github.com/owner/other/pull/9
  # step <repo> <url>: the runners step for the PR at <url>.
  step() {
    echo "the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of $1's merge queue while the backlog stands, and run team-merge T3 --pr $2 again once they say the runners are back"
  }
  local due="T3 merge-due: awaiting the merge of $url, $other, whose gates hold; the merge queue dropped $url at 2026-10-22T03:30:00Z"
  register other
  opened T3
  event T3 worktree-added '{project: "other", branch: "feat/T3-work", base: "dev", base_sha: "0123456", worktree: "/w/2"}'
  launch T3 reviewer 11111111
  approved_pr T3
  event T3 pr "{url: \"$other\", head: \"a1b2c3d\"}"
  event T3 review '{verdict: "pass", head: "a1b2c3d4e5", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci T3 passed
  sessions "$(session 11111111 T3-reviewer idle)"
  # team-merge T3 alone takes the latest pr event's PR, the other one, so each step names its PR.
  run_bin -1 team-sweep
  assert_equal "$output" "T3 merge-due: awaiting the merge of $url, $other, whose gates hold; next: run team-merge T3 --pr $url; run team-merge T3 --pr $other"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -1 team-sweep
  assert_equal "$(grep queue-wait <<<"$output")" "T3 queue-wait: PR $url is in the merge queue since 2026-10-22T03:00:00Z with no team-merge waiting on it; next: run team-merge T3 --pr $url with Bash run_in_background, which goes on waiting and logs how it ends"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:30:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "checks_timed_out"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$due; next: run team-merge T3 --pr $other; $(step owner/proj "$url")"
  # Both dropped: each its own runners step.
  ledger_line --arg url "$other" '{ts: "2026-10-22T03:40:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "other"}'
  ledger_line --arg url "$other" '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "dequeued", url: $url, head: "a1b2c3d4e5", reason: "checks_timed_out"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$due; the merge queue dropped $other at 2026-10-22T04:00:00Z; next: $(step owner/proj "$url"); $(step owner/other "$other")"
  # The other merged, the dropped one alone is due, and still named with --pr.
  ledger_line --arg url "$other" '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "merged", url: $url, pr: 9, head: "a1b2c3d4e5", project: "other"}'
  run_bin -1 team-sweep
  assert_equal "$(grep merge-due <<<"$output")" "T3 merge-due: awaiting the merge of $url, whose gates hold; the merge queue dropped $url at 2026-10-22T03:30:00Z; next: $(step owner/proj "$url")"
  no_github
}

@test "merge-due: none while a team-merge holds the task's lock, before its queued is logged" {
  local pid
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  pid=$(hold_merge_lock T3)
  run_bin -0 team-sweep
  assert_equal "$output" ""
  release_merge_lock "$pid"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
}

@test "merge-due: none while the latest review, a pass logged through team-log, sent findings back" {
  opened T3
  launch T3 builder 11111111
  approved_pr T3
  local counts=',security:0,real-data:0,note-change:0,note-before:0'
  run_bin -0 team-log T3 review verdict=pass head=a1b2c3d4e5 "findings=blocking:0,correctness:1$counts" sent_back=1 guarded=none
  # The builder's live session holds the fix round.
  sessions "$(session 11111111 T3-builder busy)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # The verify pass that sends nothing back makes it due again.
  run_bin -0 team-log T3 review verdict=pass head=a1b2c3d4e5 "findings=blocking:0,correctness:0$counts" sent_back=none guarded=none
  ci T3 passed
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  no_github
}

@test "merge-held: with no plan approved or the approval withdrawn, and neither it nor merge-due while another park stands or before the review passed" {
  opened T3
  launch T3 builder 11111111
  passed_pr T3
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "T3 has no approved plan: no plan-approved is logged")"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name, .next])' <<<"$output")" \
    '[["T3","merge-held",null,null,"clear it (sops/merging.md, \"When a gate does not hold\"), then run team-merge T3"]]'
  # With no approval, an ask, a pause or Daniel's hold is what the task waits on.
  event T3 asked '{id: "q0", text: "Which name?"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q0", answer: "Kim"}'
  event T3 paused '{reason: "rate limit"}'
  run_bin -0 team-sweep
  event T3 resumed
  # A plan-approved logged before T276, with no plan, is the coordinator's and holds for proj.
  event T3 plan-approved '{by: "Daniel"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"

  event T3 plan-approval-withdrawn '{message: "1563000000000000002"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "T3's plan approval was withdrawn at 2026-10-22T02:00:00Z in Discord message 1563000000000000002: approve the plan again")"
  approved T3
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"

  # A pause, a wait, an open ask, a hold or a block parks it.
  event T3 paused '{reason: "rate limit"}'
  run_bin -0 team-sweep
  event T3 resumed
  event T3 waiting '{on: "Daniel", reason: "a word on the release"}'
  run_bin -0 team-sweep
  event T3 resumed
  event T3 asked '{id: "q1", text: "Which name?"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q1", answer: "Kim"}'
  # So does an ask that names tickets, which may concern a ticket the PR holds.
  event T3 asked '{id: "q2", text: "Keep ticket 03 in?", tickets: ["03"]}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q2", answer: "yes"}'
  for kind in held blocked; do
    event T3 "$kind" '{reason: "OS update"}'
    run_bin -0 team-sweep
    event T3 resumed
  done
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"

  # A new head under review is no merge yet: the task's worker findings come back.
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "b2c3d4e"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 no-worker: no live session among its 1 launch (latest T3-builder 11111111); next: read claude logs 11111111 for how it ended, then launch the next worker with team-worker or log what is known with team-log"
}

@test "merge-due: neither it nor merge-held while merges are stopped for the task, its project or all, by any task, until they are given back" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"

  # A withdrawal of its project, logged under another task, holds it back.
  said T2 merge-default-withdrawn proj 1563000000000000001
  event T2 closed
  run_bin -0 team-sweep
  # Given back for every project (T278's C3), it is due again.
  said T3 merge-default-restored all 1563000000000000002
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  # Withdrawn for another project, or for another task, it still is.
  register conv
  said T3 merge-default-withdrawn conv 1563000000000000003
  said T2 merge-default-withdrawn task 1563000000000000004
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  # Withdrawn for the task, then for all and given back for the project, it is held back, then due.
  said T3 merge-default-withdrawn task 1563000000000000005
  run_bin -0 team-sweep
  said T3 merge-default-withdrawn all 1563000000000000006
  said T3 merge-default-restored proj 1563000000000000007
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

@test "merge-held: the team's own project, by name, repo or path, with no reviewer App, whoever approved the plan" {
  local bar="the team's own project merges unattended only behind the reviewer App's check, which is not set up"
  review_app_off
  register agent-team
  event T3 opened '{project: "agent-team", path: "feature", type: "feat", title: "Work",
    branch: "feat/T3-work", base: "main", base_sha: "0123456", worktree: "/w/1"}'
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$output" "$(merge_held "$bar")"
  assert_equal "$stderr" ""
  event T3 asked '{id: "plan", text: "Approve the plan?"}'
  event T3 answered '{id: "plan", answer: "yes", message: "1563000000000000001"}'
  event T3 plan-approved '{by: "Daniel", ask: "plan", message: "1563000000000000001", plan: {"tasks/T3/plan.md": "0000"}}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "$bar")"

  # proj is the team's own by the code checkout's repo, and conv by its path.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  export CODE_CHECKOUT
  CODE_CHECKOUT=$(make_repo proj)
  copy_bin "$CODE_CHECKOUT/bin"
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:owner/proj.git
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "$bar")"
  # conv is, by its path, the code checkout, whose origin is no project's: its PR is held,
  # while proj's is due.
  register conv
  CODE_CHECKOUT=$(make_repo conv)
  copy_bin "$CODE_CHECKOUT/bin"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  event T3 pr '{url: "https://github.com/owner/conv/pull/7", head: "c3d4e5f", project: "conv"}'
  event T3 review '{verdict: "pass", head: "c3d4e5f", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  event T3 ci '{url: "https://github.com/owner/conv/pull/7", head: "c3d4e5f", outcome: "passed"}'
  event T3 worktree-added '{project: "conv", branch: "feat/T3-work", worktree: "/w/2"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(due | sed 's|run team-merge T3$|& --pr https://github.com/owner/proj/pull/5|')
$(merge_held "$bar" c3d4e5f | sed 's|owner/proj/pull/5|owner/conv/pull/7|; s|run team-merge T3$|& --pr https://github.com/owner/conv/pull/7|')"
}

@test "merge-due: with the registry unreadable, neither it nor merge-held, and stderr says why" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  rm "$TEAM_HOME/projects.toml"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output" ""
  assert_equal "$stderr" "team-sweep: finds no task merge-due or merge-held, since the registry cannot be read: team project: no registry at $TEAM_HOME/projects.toml"
}

@test "a look reads the ledger once, its stow plan's tasks included" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  count_ledger_reads
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "$(due)"
  assert_equal "$(ledger_reads team-sweep team-capacity)" 1
}

@test "a closed task in the ledger adds no lifecycle fold to a look or to team-capacity plan" {
  local look plan task
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  count_lifecycle_folds
  run -1 --separate-stderr "$FOLDS_BIN/team-sweep"
  assert_equal "$output" "$(due)"
  look=$(lifecycle_folds)
  run -0 --separate-stderr "$FOLDS_BIN/team-capacity" plan --json
  plan=$(lifecycle_folds)
  ((look > 0 && plan > 0))
  for task in T21 T22 T23; do
    opened "$task"
    launch "$task" builder 22222222
    event "$task" closed '{archive: [], returned: [], kept: []}'
  done
  run -1 --separate-stderr "$FOLDS_BIN/team-sweep"
  assert_equal "$output" "$(due)"
  assert_equal "$(lifecycle_folds)" "$look"
  run -0 --separate-stderr "$FOLDS_BIN/team-capacity" plan --json
  assert_equal "$(lifecycle_folds)" "$plan"
}

@test "a look folds each open task's events once, and once more for a task with a denied or a walk-message" {
  local task
  for task in T3 T4 T5; do
    opened "$task"
    launch "$task" reviewer 11111111
    approved_pr "$task"
  done
  sessions "$(session 11111111 T3-reviewer idle)"
  count_lifecycle_folds
  run -1 --separate-stderr "$FOLDS_BIN/team-sweep"
  assert_equal "$(grep -c merge-due <<<"$output")" 3
  assert_equal "$(lifecycle_folds)" 3
  # The findings that judge what a worker reported read the events without these two kinds.
  event T4 denied '{role: "reviewer", session: "11111111"}'
  run -1 --separate-stderr "$FOLDS_BIN/team-sweep"
  assert_equal "$(lifecycle_folds)" 4
  event T5 walk-message
  run -1 --separate-stderr "$FOLDS_BIN/team-sweep"
  assert_equal "$(lifecycle_folds)" 5
}

# Every finding that reads a task's state or a closed task's events, but the retro's and the
# architecture review's: T5 is closed and T44 unknown, each with a live session, and T23 merged and
# not closed. T3 has a denied and T19 a walk-message.
state_ledger() {
  local url=https://github.com/owner/proj/pull t
  opened T5
  launch T5 builder 05050505
  event T5 note '{text: "the last word"}'
  ledger_line --arg ts "$(minutes_ago 20)" '{ts: $ts, task: "T5", event: "closed", archive: [], returned: [], kept: []}'
  # T3 awaits its merge, T10's is queued, T11's trial commit unmarked, and the queue dropped T12's
  # and T13's.
  for t in T3 T10 T11 T12 T13; do
    opened "$t"
    launch "$t" reviewer 11111111
    approved "$t"
    ledger_line --arg t "$t" --arg url "$url/${t#T}" '{ts: "2026-10-22T02:20:00Z", $t, $url, head: "a1b2c3d4e5", project: "proj"}
      | del(.t) + {task: $t}
      | . + {event: "pr"},
        . + {event: "review", verdict: "pass", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []},
        . + {event: "ci", outcome: "passed"},
        (select($t != "T3") | . + {event: "queued", ts: "2026-10-22T03:00:00Z"}),
        (select($t == "T11") | . + {event: "trial-unmarked", ts: "2026-10-22T03:10:00Z", trial: "5e5e5e5e5e", reason: "no mark", since: "2026-10-22T03:05:00Z", checks: "passed"}),
        (select($t | IN("T12", "T13")) | . + {event: "dequeued", ts: "2026-10-22T03:30:00Z", reason: "failed checks",
          failed: [{name: "test", class: (if $t == "T12" then "pr" else "rules" end), kind: "missing", link: "", step: ""}]})'
  done
  event T3 denied '{role: "reviewer", session: "11111111"}'
  level_task T14 03:00 builder:14141414
  ledger_line --arg ts "$(minutes_ago 40)" '{ts: $ts, task: "T14", event: "stowing", machine: "home-pc", cause: "level", roles: ["builder"]}'
  opened T15
  walk_at T15 "$(ago 5)"
  opened T16
  launch T16 reviewer 16161616
  event T16 pr "{url: \"$url/16\", head: \"a1b2c3d\"}"
  ledger_line --arg ts "$(minutes_ago 130)" '{ts: $ts, task: "T16", event: "review", verdict: "pass", head: "a1b2c3d4e5"}'
  opened T17
  launch T17 builder 17171717
  event T17 waiting '{on: "T5", reason: "its fix lands first"}'
  opened T18
  opened T19
  launch T19 builder 19191919
  walk_note_at T19 "$(ago 1)"
  opened T20
  launch T20 builder 20202020
  parallel_phase T21 02 03
  ticket_launch T21 02 21212121
  ticket_launch T21 03 31313131
  event T21 ticket-done '{ticket: "03", commits: ["abc1234"], head: "abc1234"}'
  opened T23
  launch T23 builder 23232323
  event T23 pr "{url: \"$url/23\", head: \"a1b2c3d\"}"
  event T23 merged "{url: \"$url/23\", head: \"a1b2c3d\", project: \"proj\"}"
  sessions "$(session 05050505 T5-builder idle)" "$(session 44444444 T44-builder idle)" \
    "$(session 19191919 T19-builder idle blocked)" "$(session 20202020 T20-builder idle)"
}

@test "each finding that reads a task's state or a closed task's events says the same from the filtered lines and a kept fold" {
  local KINDS FOLDS_BIN closed='{archive: [], returned: [], kept: []}'
  state_ledger
  same_looks 1
  assert_equal "$KINDS" "T3 merge-due
T5 stray
T10 queue-wait
T11 queue-wait
T11 trial-unmarked
T12 trial-failed
T13 trial-rules
T14 stowing
T14 no-worker
T15 no-worker
T15 walk-stale
T16 ci-due
T17 park-over
T18 no-worker
T19 waiting-input
T20 silent
T21 ticket-gone
T21 ticket-worktree-left
T23 no-worker
T44 stray"

  # A stop of merges logged under another task, closed since, holds T3's merge back: a withdrawal,
  # then, given back, a trip of the breaker.
  opened T90
  said T90 merge-default-withdrawn proj 1564100000000000001
  event T90 closed "$closed"
  same_looks 1
  [[ $KINDS != *merge-due* && $KINDS == *"T10 queue-wait"* ]]
  opened T91
  said T91 merge-default-restored proj 1564100000000000002
  event T91 closed "$closed"
  same_looks 1
  assert_contains "$KINDS" "T3 merge-due"
  opened T92
  event T92 merge-breaker-tripped '{scope: "proj", url: "https://github.com/owner/proj/pull/92",
    merge: "1111111111111111111111111111111111111111", merged_at: "2026-10-22T01:00:00Z",
    revert: "abcdef0123456789abcdef0123456789abcdef01", reverted_at: "2026-10-22T01:30:00Z"}'
  event T92 closed "$closed"
  same_looks 1
  [[ $KINDS != *merge-due* && $KINDS == *"T10 queue-wait"* ]]
}

@test "a retro and an architecture review due, running and just closed, and a landed step, are the same from the filtered lines" {
  local KINDS FOLDS_BIN CODE_CHECKOUT closed='{archive: [], returned: [], kept: []}'
  steps_checkout
  opened T3
  launch T3 builder 33333333
  # The schedules' own tasks are closed too.
  opened T26
  schedule "$(ago 100)" 48
  event T26 closed "$closed"
  architecture_schedule "$(ago 100)" 48
  event T713 closed "$closed"
  sessions "$(session 33333333 T3-builder busy working)"
  same_looks 1
  assert_equal "$KINDS" $'- retro-due\n- architecture-due'
  # Running: neither is due.
  retro "$(ago 30)" T30
  launch T30 planner 30303030
  architecture_review "$(ago 30)" T31
  launch T31 planner 31313131
  sessions "$(session 33333333 T3-builder busy working)" "$(session 30303030 T30-planner busy working)" \
    "$(session 31313131 T31-planner busy working)"
  same_looks 0
  assert_equal "$KINDS" ""
  # Just closed, their sessions ended: the times run again from them.
  event T30 closed "$closed"
  event T31 closed "$closed"
  sessions "$(session 33333333 T3-builder busy working)"
  same_looks 0
  assert_equal "$KINDS" ""
  # A step landed since the review.
  opened T4
  ledger_line --arg ts "$(ago 2)" '{ts: $ts, task: "T4", event: "closed", archive: [], returned: [], kept: []}'
  same_looks 1
  assert_equal "$KINDS" "- architecture-due"
  # One closed with no launch never ran, so the earlier one stands.
  retro "$(ago 1)" T32
  event T32 closed "$closed"
  same_looks 1
  assert_equal "$KINDS" "- architecture-due"
}

# queued_during_lock_read <url>: a team-merge logs T3's queued of <url> while a look reads the merge
# locks: the realpath that merge_lock_held takes of T3's lock appends it.
queued_during_lock_read() {
  # The one on PATH, for macOS's own, which command -p gives, has no -m.
  local real
  real=$(command -v realpath)
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command realpath
  stub_script realpath <<SH
if [[ \$* == */merge/T3.lock ]]; then
  echo '{"ts":"2026-10-22T03:00:00Z","task":"T3","event":"queued","url":"$1","head":"a1b2c3d4e5","project":"proj"}' >>"$TEAM_HOME/ledger.jsonl"
fi
exec "$real" "\$@"
SH
}

# A queued read before the merge locks is not yet the one logged during their read: judged, it would
# be queue-wait; and a ledger read before the locks would not hold it and would leave T3 merge-due.
@test "a look reads the queued events before the merge locks, and the locks before the ledger" {
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  mkdir -p "$HOME/.local/state/agent-team/merge"
  : >"$HOME/.local/state/agent-team/merge/T3.lock"
  queued_during_lock_read https://github.com/owner/proj/pull/5
  run_bin -0 team-sweep
  assert_equal "$output" ""
  run_bin -1 team-sweep
  assert_contains "$output" "T3 queue-wait"
}

@test "merge-due: a registry that cannot be read is not named while no open task awaits merge" {
  opened T3
  launch T3 reviewer 11111111
  sessions "$(session 11111111 T3-reviewer busy working)"
  rm "$TEAM_HOME/projects.toml"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
}

@test "merge-held: a head whose latest review leaves a gate open, as team-state reads it" {
  opened T3
  launch T3 reviewer 11111111
  sessions "$(session 11111111 T3-reviewer idle)"
  approved T3
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  local counts='{blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}'
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts, guarded: [\"ci\"]}"
  ci T3 passed a1b2c3d4e5
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "the change is guarded (ci) and no guard review has passed a1b2c3d: have the head reviewed again")"
  # A pass that logged no such list, or one that counted a security finding, does.
  local latest="the latest review of the head a1b2c3d, at 2026-10-22T02:00:00Z,"
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts}"
  ci T3 passed a1b2c3d4e5
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "$latest logged no guarded areas, so no reviewer has said the change touches none")"
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts, guarded: []}"
  ci T3 passed a1b2c3d4e5
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: ($counts + {security: 1}), guarded: []}"
  ci T3 passed a1b2c3d4e5
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "$latest counted 1 security finding: fix each and have the head reviewed again")"
  # A second gate is counted behind the first.
  event T3 plan-approval-withdrawn '{message: "1563000000000000002"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "T3's plan approval was withdrawn at 2026-10-22T02:00:00Z in Discord message 1563000000000000002: approve the plan again (and 1 more)")"
  no_github
}

@test "merge-held: none for a guarded change while the head's guard review runs, and merge-due once it passed" {
  opened T3
  launch T3 reviewer 11111111
  approved T3
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  local counts='{blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}'
  event T3 'done' '{role: "reviewer", session: "11111111", report: "report-1"}'
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts, guarded: [\"ci\"], report: \"report-1\"}"
  ci T3 passed a1b2c3d4e5
  sessions
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "the change is guarded (ci) and no guard review has passed a1b2c3d: run team-next T3 --report report-1")"
  event T3 launch '{role: "reviewer", session: "33333333", worktree: "/w/1", toolkits: [], project: "proj",
    branch: "feat/T3-work", brief: "brief-guard-review-1"}'
  sessions "$(session 33333333 T3-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
  event T3 'done' '{role: "reviewer", session: "33333333", report: "report-2"}'
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts, guarded: [], report: \"report-2\"}"
  ci T3 passed a1b2c3d4e5
  sessions
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
}

@test "merge-held: a guard review running for one PR's head hides no other PR of the task" {
  local other=https://github.com/owner/other/pull/9
  local counts='{blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}'
  local step='clear it (sops/merging.md, "When a gate does not hold"), then run team-merge T3 --pr'
  register other
  opened T3
  event T3 worktree-added '{project: "other", branch: "feat/T3-work", base: "dev", base_sha: "0123456", worktree: "/w/2"}'
  approved T3
  launch T3 reviewer 11111111
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  event T3 'done' '{role: "reviewer", session: "11111111", report: "report-1"}'
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d4e5\", findings: $counts, guarded: [\"ci\"], report: \"report-1\"}"
  ci T3 passed a1b2c3d4e5
  event T3 launch '{role: "reviewer", session: "22222222", worktree: "/w/2", toolkits: [], project: "other",
    branch: "feat/T3-work", brief: "brief-review-2"}'
  event T3 pr "{url: \"$other\", head: \"b1b2c3d\", project: \"other\"}"
  event T3 'done' '{role: "reviewer", session: "22222222", report: "report-2"}'
  event T3 review "{verdict: \"pass\", head: \"b1b2c3d4e5\", findings: ($counts + {security: 1}), guarded: [], report: \"report-2\"}"
  event T3 ci "{url: \"$other\", head: \"b1b2c3d4e5\", outcome: \"passed\"}"
  event T3 launch '{role: "reviewer", session: "33333333", worktree: "/w/1", toolkits: [], project: "proj",
    branch: "feat/T3-work", brief: "brief-guard-review-1"}'
  sessions "$(session 33333333 T3-reviewer busy working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T3 merge-held: $other at b1b2c3d does not merge: the latest review of the head b1b2c3d, at 2026-10-22T02:00:00Z, counted 1 security finding: fix each and have the head reviewed again; next: $step $other"
}

@test "merge-held: a PR team-merge refused at its head, in merge-due's place, until a new pass" {
  local url=https://github.com/owner/proj/pull/5 pid
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  local refusal="{url: \"$url\", head: \"a1b2c3d4e5\", word: \"default\", reasons: [\"plan.md changed since its approval\", \"the audit of docs/x.md is split\"]}"
  event T3 merge-word-refused "$refusal"
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "plan.md changed since its approval (and 1 more)")"
  # A team-merge run again holds the task's lock: nothing to clear while it lands the PR.
  pid=$(hold_merge_lock T3)
  run_bin -0 team-sweep
  assert_equal "$output" ""
  release_merge_lock "$pid"
  # The fixed head's pass, with nothing refused of it, is due again.
  event T3 review '{verdict: "pass", head: "c3d4e5f", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci T3 passed c3d4e5f
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

@test "merge-held: none for a refused PR in the merge queue, which is queue-wait's alone" {
  local url=https://github.com/owner/proj/pull/5
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  event T3 merge-word-refused "{url: \"$url\", head: \"a1b2c3d4e5\", word: \"default\", reasons: [\"plan.md changed since its approval\"]}"
  ledger_line --arg url "$url" '{ts: "2026-10-22T03:00:00Z", task: "T3", event: "queued", url: $url, head: "a1b2c3d4e5", project: "proj"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 queue-wait:"
  [[ $output != *merge-held* ]]
  no_github
}

@test "merge-held: none for a refused PR while merges are stopped, or Daniel holds the task" {
  local url=https://github.com/owner/proj/pull/5
  opened T3
  launch T3 reviewer 11111111
  approved_pr T3
  sessions "$(session 11111111 T3-reviewer idle)"
  event T3 merge-word-refused "{url: \"$url\", head: \"a1b2c3d4e5\", word: \"default\", reasons: [\"plan.md changed since its approval\"]}"
  said T3 merge-default-withdrawn proj 1563000000000000001
  run_bin -0 team-sweep
  said T3 merge-default-restored proj 1563000000000000002
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "plan.md changed since its approval")"
  event T3 held '{reason: "after the release", cause: "daniel-hold", message: "1563000000000000003"}'
  run_bin -0 team-sweep
  no_github
}

@test "merge-due: none while a builder is on a merge-base round, until its rereview or its workers are gone" {
  opened T3
  launch T3 builder 11111111
  launch T3 reviewer 22222222
  passed_pr T3
  approved T3
  sessions "$(session 11111111 T3-builder idle)"
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"

  # The holder is sent the brief, and the coordinator logs the resumed naming it. A plain resumed
  # says nothing of a round.
  event T3 resumed
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  event T3 resumed '{brief: "brief-merge-base-2"}'
  sessions "$(session 11111111 T3-builder busy)"
  run_bin -0 team-sweep
  no_github
  # The builder reports its merge, and the rereview is still on it.
  event T3 'done' '{role: "builder", session: "11111111", report: "merged main f00ba47 conflicts: none"}'
  launch T3 reviewer 33333333
  sessions "$(session 11111111 T3-builder idle)" "$(session 33333333 T3-reviewer busy)"
  run_bin -0 team-sweep
  # Its worker gone with no review, the round is over, and the finding comes back.
  sessions "$(session 11111111 T3-builder idle)"
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  # With its reviewer live, its pass ends the round, on the merged head.
  sessions "$(session 33333333 T3-reviewer busy)"
  run_bin -0 team-sweep
  event T3 review '{verdict: "pass", head: "f00ba47", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ci T3 passed f00ba47
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
}

@test "merge-due: a merge-base round is its holder's in the task's worktree, never a later phase's ticket builder launched after it" {
  opened T3
  launch T3 builder 11111111
  launch T3 reviewer 22222222
  passed_pr T3
  approved T3
  # A later phase's ticket 04 builder, in its own worktree, launched after the PR's holder.
  ledger_line '{ts: "2026-10-22T02:20:00Z", task: "T3", event: "launch", role: "builder", session: "44444444",
    worktree: "/w/2", toolkits: [], project: "proj", branch: "feat/T3-work--04", ticket: "04", brief: "brief-build-04"}'
  event T3 resumed '{brief: "brief-merge-base-2"}'
  # The holder works on the round while the ticket builder is gone: the round is in flight.
  sessions "$(session 11111111 T3-builder busy)"
  run_bin -0 team-sweep
  # The holder gone, the round is over though the ticket builder is live, and one launched since.
  ledger_line '{ts: "2026-10-22T02:30:00Z", task: "T3", event: "launch", role: "builder", session: "55555555",
    worktree: "/w/3", toolkits: [], project: "proj", branch: "feat/T3-work--05", ticket: "05", brief: "brief-build-05"}'
  sessions "$(session 44444444 T3-builder-04 busy)" "$(session 55555555 T3-builder-05 busy)"
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  no_github
}

@test "merge-due: judged on the latest review, of a head no pr event logged" {
  opened T3
  launch T3 reviewer 11111111
  sessions "$(session 11111111 T3-reviewer idle)"
  approved T3
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  local counts='{blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}'
  event T3 review "{verdict: \"pass\", head: \"a1b2c3d\", findings: $counts, guarded: []}"
  ci T3 passed a1b2c3d
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  # A review of a newer head sends findings back: the pass on the pr event's head no longer counts.
  event T3 review "{verdict: \"findings\", head: \"b2c3d4e\", findings: ($counts + {correctness: 1}), sent_back: [1], guarded: []}"
  run_bin -0 team-sweep
  # The fix passes with a security finding counted: its gate is the new head's.
  event T3 review "{verdict: \"pass\", head: \"c3d4e5f\", findings: ($counts + {security: 1}), guarded: []}"
  ci T3 passed c3d4e5f
  run_bin -1 team-sweep
  assert_equal "$output" "$(merge_held "the latest review of the head c3d4e5f, at 2026-10-22T02:00:00Z, counted 1 security finding: fix each and have the head reviewed again" c3d4e5f)"
  # The next pass counts none: due again.
  event T3 review "{verdict: \"pass\", head: \"d4e5f6a\", findings: $counts, guarded: []}"
  ci T3 passed d4e5f6a
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
  no_github
}

@test "merge-due: none while a fresh builder launched on a merge-base brief works, nor after team-catch-up's merge is over the hold" {
  opened T3
  launch T3 builder 11111111
  passed_pr T3
  approved T3
  sessions "$(session 44444444 T3-builder busy)"
  ledger_line '{ts: "2026-10-22T02:30:00Z", task: "T3", event: "launch", role: "builder", session: "44444444", worktree: "/w/1",
    toolkits: [], project: "proj", branch: "feat/T3-work", brief: "brief-merge-base"}'
  run_bin -0 team-sweep
  # A clean catch-up settles the base with no round left to wait for.
  event T3 caught-up '{url: "https://github.com/owner/proj/pull/5", from: "a1b2c3d", head: "f00ba47", base: "main"}'
  # Its checks wait on the merge is still to end: no merge yet, until it ends green.
  run_bin -1 team-sweep
  [[ $output != *merge-due* ]]
  ci T3 passed f00ba47
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"
}

@test "merge-due: under a stop for another project, and none under an ask, a pause, a wait or a stop of all" {
  opened T3
  launch T3 builder 11111111
  approved_pr T3
  register conv
  said T3 merge-default-withdrawn conv 1563000000000000001
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"

  # An ask nothing settled, a pause or a wait parks it.
  event T3 asked '{id: "q1", text: "Which name?"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q1", answer: "Kim"}'
  event T3 paused '{reason: "rate limit"}'
  run_bin -0 team-sweep
  event T3 resumed
  event T3 waiting '{on: "Daniel", reason: "a word on the release"}'
  run_bin -0 team-sweep
  event T3 resumed
  run_bin -1 team-sweep
  assert_contains "$output" "T3 merge-due"

  # A stop for every project holds it back.
  said T3 merge-default-withdrawn all 1563000000000000003
  run_bin -0 team-sweep
}

@test "merge-due: none until the checks of the pass passed, as team-next --ci logs it; ci-due while no wait has ended" {
  opened T3
  launch T3 reviewer 11111111
  sessions "$(session 11111111 T3-reviewer idle)"
  approved T3
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  event T3 review '{verdict: "pass", head: "a1b2c3d4e5", findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  # The pass's checks no wait has ended since 2026-10-22: no merge yet, and the wait to arm.
  run_bin -1 team-sweep
  assert_contains "$output" "T3 ci-due: the checks of https://github.com/owner/proj/pull/5 at a1b2c3d4 have had no wait end for "
  [[ $output != *merge-due* ]]
  # A wait that ended at its deadline, or failed, or failed as infrastructure, is no merge either.
  local outcome
  for outcome in pending failed infrastructure; do
    ci T3 "$outcome"
    run_bin team-sweep
    [[ $output != *merge-due* ]]
  done
  # A ci of another head is not the pass's.
  ci T3 passed f00ba47
  run_bin -0 team-sweep
  # The checks of the passed head passed: merge-due, and no ci-due.
  ci T3 passed
  run_bin -1 team-sweep
  assert_equal "$output" "$(due)"
  no_github
}

# T3's ci-due line for PR 5 at a1b2c3d4, no wait ended for <duration>.
ci_due() {
  echo "T3 ci-due: the checks of https://github.com/owner/proj/pull/5 at a1b2c3d4 have had no wait end for $1; next: arm team-next T3 --ci with Bash run_in_background unless it is running"
}

# minutes_ago <n>: the UTC time that many minutes before now.
minutes_ago() {
  date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ
}

# T3's PR 5 passed at a1b2c3d4e5, <minutes> ago, its plan not approved: passed_at <minutes>
passed_at() {
  : >"$TEAM_HOME/ledger.jsonl"
  opened T3
  launch T3 reviewer 11111111
  event T3 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  ledger_line --arg ts "$(minutes_ago "$1")" '{ts: $ts, task: "T3", event: "review", verdict: "pass", head: "a1b2c3d4e5"}'
}

@test "ci-due: a pass whose checks no wait has ended and no check was rerun for 100 minutes, not at 99, with session null" {
  sessions "$(session 11111111 T3-reviewer idle)"
  passed_at 99
  run_bin -0 team-sweep
  passed_at 100
  run_bin -1 team-sweep
  assert_equal "$output" "$(ci_due 1h40m)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name, .next])' <<<"$output")" \
    '[["T3","ci-due",null,null,"arm team-next T3 --ci with Bash run_in_background unless it is running"]]'

  # A wait that ended at its deadline dates it from that end.
  ci T3 pending a1b2c3d4e5 "$(minutes_ago 99)"
  run_bin -0 team-sweep
  passed_at 300
  ci T3 pending a1b2c3d4e5 "$(minutes_ago 125)"
  run_bin -1 team-sweep
  assert_equal "$output" "$(ci_due 2h05m)"

  # A rerun starts the wait again, so it dates it from the rerun.
  passed_at 300
  ledger_line --arg ts "$(minutes_ago 99)" '{ts: $ts, task: "T3", event: "ci-rerun", url: "https://github.com/owner/proj/pull/5",
    head: "a1b2c3d4e5", check: "test-shards (1)", run: "7", job: "10"}'
  run_bin -0 team-sweep
  passed_at 300
  ledger_line --arg ts "$(minutes_ago 100)" '{ts: $ts, task: "T3", event: "ci-rerun", url: "https://github.com/owner/proj/pull/5",
    head: "a1b2c3d4e5", check: "test-shards (1)", run: "7", job: "10"}'
  run_bin -1 team-sweep
  assert_equal "$output" "$(ci_due 1h40m)"

  # A wait that ended red or as infrastructure leaves none to arm, nor does one that ended green,
  # whose PR the task's missing plan holds.
  local outcome
  for outcome in failed infrastructure; do
    passed_at 300
    ci T3 "$outcome" a1b2c3d4e5 "$(minutes_ago 200)"
    run_bin -0 team-sweep
  done
  passed_at 300
  ci T3 passed a1b2c3d4e5 "$(minutes_ago 200)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" '[["T3","merge-held"]]'

  # After a catch-up, the wait on the merge dates from it.
  passed_at 300
  ci T3 passed a1b2c3d4e5 "$(minutes_ago 200)"
  ledger_line --arg ts "$(minutes_ago 100)" \
    '{ts: $ts, task: "T3", event: "caught-up", url: "https://github.com/owner/proj/pull/5", from: "a1b2c3d4e5", head: "f00ba47aa", base: "main"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 ci-due: the checks of https://github.com/owner/proj/pull/5 at f00ba47a have had no wait end for 1h40m; next: arm team-next T3 --ci with Bash run_in_background unless it is running"
  no_github
}

@test "ci-due: none while an ask is unsettled or a park stands, nor once findings went back or the PR merged" {
  sessions "$(session 11111111 T3-reviewer idle)"
  passed_at 300
  event T3 asked '{id: "q1", text: "Which name?"}'
  run_bin -0 team-sweep
  event T3 answered '{id: "q1", answer: "Kim"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T3 ci-due"
  local kind
  for kind in held blocked paused waiting; do
    event T3 "$kind" '{reason: "OS update", on: "Daniel"}'
    run_bin -0 team-sweep
    event T3 resumed
  done
  run_bin -1 team-sweep
  assert_contains "$output" "T3 ci-due"

  # Findings sent back: no pass waits.
  event T3 review '{verdict: "findings", head: "a1b2c3d4e5", sent_back: [1]}'
  run_bin team-sweep
  [[ $output != *ci-due* ]]
  # Merged: no checks wait for a merge.
  passed_at 300
  event T3 merged '{pr: 5, merge: "9999999", head: "a1b2c3d", by: "1563000000000000002", url: "https://github.com/owner/proj/pull/5"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T3 no-worker: merged and not closed, with every live worker idle (latest T3-reviewer 11111111); next: close it with team-close T3"
  no_github
}

@test "--help documents ci-due beside merge-due, and still says the sweep reads no GitHub" {
  run_bin -0 team-sweep --help
  assert_contains "$output" "ci-due"
  assert_contains "$output" "have had no wait end for <h>h<mm>m"
  assert_contains "$output" "arm team-next"
  assert_contains "$output" "never GitHub"
}

@test "a resumed or a later launch ends a pause or a block, and resumed ends a hold" {
  opened T3
  launch T3 builder 11111111
  event T3 paused '{reason: "rate limit"}'
  run_bin -0 team-sweep
  launch T3 builder 22222222
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker: no live session among its 2 launches (latest T3-builder 22222222)"
  event T3 paused '{reason: "rate limit"}'
  run_bin -0 team-sweep
  event T3 resumed
  run_bin -1 team-sweep
  for kind in held blocked; do
    event T3 "$kind" '{reason: "OS update"}'
    run_bin -0 team-sweep
    event T3 resumed
    run_bin -1 team-sweep
  done
  # A later launch ends a block: the relaunched task with no live session has no worker.
  event T3 blocked '{reason: "a denied push"}'
  run_bin -0 team-sweep
  launch T3 builder 33333333
  run_bin -1 team-sweep
  assert_contains "$output" "T3 no-worker: no live session among its 3 launches (latest T3-builder 33333333)"
  # A later launch does not end a hold.
  event T3 held '{reason: "OS update"}'
  launch T3 builder 44444444
  run_bin -0 team-sweep
}

@test "waiting parks a task with no worker until the next launch or resumed" {
  opened T5
  launch T5 builder 11111111
  run_bin -1 team-sweep
  event T5 waiting '{on: "Daniel", reason: "restart the Docker daemons"}'
  run_bin -0 team-sweep
  event T5 "done" '{role: "builder", session: "11111111"}'
  run_bin -0 team-sweep
  launch T5 builder 22222222
  run_bin -1 team-sweep
  assert_contains "$output" "T5 no-worker"
  event T5 waiting '{on: "Daniel", reason: "walkthrough"}'
  run_bin -0 team-sweep
  event T5 resumed
  run_bin -1 team-sweep
  assert_contains "$output" "T5 no-worker"
}

@test "T4's real history: held finds nothing, resumed with no live reviewer is no-worker, merged is told to close, closed only strays" {
  fixture_ledger T4 57
  run_bin -0 team-sweep
  fixture_ledger T4 59
  run_bin -1 team-sweep
  assert_equal "$output" "T4 no-worker: no live session among its 30 launches (latest T4-reviewer 3c409a5e); next: read claude logs 3c409a5e for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  sessions "$(session 3c409a5e T4-reviewer busy working)"
  run_bin -0 team-sweep
  # Merged with its reviewer idle, it is told to close.
  sessions "$(session 3c409a5e T4-reviewer idle)"
  fixture_ledger T4 60
  run_bin -1 team-sweep
  assert_equal "$output" "T4 no-worker: merged and not closed, with every live worker idle (latest T4-reviewer 3c409a5e); next: close it with team-close T4"
  # Closed with its reviewer still live, the reviewer is stray.
  fixture_ledger T4 61
  run_bin -1 team-sweep
  assert_equal "$output" "T4 stray: T4-reviewer 3c409a5e is live but T4 is closed; next: read claude logs 3c409a5e for anything left to log, then stop it with claude stop 3c409a5e"
  sessions
  run_bin -0 team-sweep
  no_github
}

@test "--json prints the findings as a list, each with its task, kind, session, name and next step" {
  opened T3
  opened T8
  launch T8 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T8-builder idle)" "$(session 88888888 T42-reviewer idle)"
  run_bin -1 --separate-stderr team-sweep --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c 'map([.task, .kind, .session, .name])' <<<"$output")" \
    '[["T3","no-worker",null,null],["T8","silent","4f2a9c1e","T8-builder"],["T42","stray","88888888","T42-reviewer"]]'
  assert_equal "$(jq -r '.[1].next' <<<"$output")" "read claude logs 4f2a9c1e, then send it one line or log what is known with team-log"
  local texts
  texts=$(jq -r '.[].text' <<<"$output")
  run_bin -1 team-sweep
  assert_equal "$texts" "$output"
}

@test "lines that are not JSON are skipped, and other kinds of events are read as they are" {
  opened T3
  echo 'not json' >>"$TEAM_HOME/ledger.jsonl"
  event T3 plan-ready
  launch T3 builder 11111111
  sessions "$(session 11111111 T3-builder idle)"
  run_bin -1 team-sweep
  assert_contains "$output" "T3 silent"
}

@test "a session list that cannot be read is exit 1 with the reason and nothing on stdout" {
  opened T3
  stub_reply claude "boom" 1
  run_bin -1 --separate-stderr team-sweep --json
  assert_equal "$output" ""
  assert_equal "$stderr" "team-sweep: cannot read the live session list (claude agents --json)"
}

@test "an unknown option or argument is a usage error" {
  run_bin -2 team-sweep --all
  assert_contains "$output" "usage: team-sweep [--json | --wait]"
  run_bin -2 team-sweep T3
  run_bin -2 team-sweep --wait --json
  run_bin -2 team-sweep --wait --wait
}

@test "--wait ends once a new finding has stood for three minutes, printing every finding and exiting 0" {
  opened T3
  launch T3 builder 4f2a9c1e
  # T42's stray is there at the first look; T3's builder ends right after it.
  local stray
  stray=$(session 88888888 T42-reviewer idle)
  looks "[$(session 4f2a9c1e T3-builder busy working),$stray]" "[$stray]"
  run_bin -0 --separate-stderr team-sweep --wait
  assert_equal "$stderr" ""
  assert_equal "$output" "T3 no-worker: no live session among its 1 launch (latest T3-builder 4f2a9c1e); next: read claude logs 4f2a9c1e for how it ended, then launch the next worker with team-worker or log what is known with team-log
T42 stray: T42-reviewer 88888888 is live but T42 is not in the ledger; next: read claude logs 88888888 for anything left to log, then stop it with claude stop 88888888"
  # Seen at the second look (1:00), it has stood three minutes at the fifth (4:00).
  assert_equal "$(waits)" 4
  assert_equal "$(stub_calls claude | grep -c .)" 5
  no_github
}

@test "--wait never ends before its baseline's time on a finding there at its first look, and one that clears and comes back is new" {
  opened T3
  launch T3 builder 4f2a9c1e
  # The baseline's seam makes it 10 minutes: the watch is stopped at 9:00, its 10th wait.
  LOOK_LIMIT=9 looks '[]'
  TEAM_SWEEP_BASELINE_SECONDS=600 run_bin -99 team-sweep --wait
  assert_equal "$output" ""
  assert_equal "$(waits)" 10

  # Gone at the third look, back at the fourth (3:00): it ends three minutes later.
  : >"$STUB_CALLS/sleep.log"
  looks '[]' '[]' "[$(session 4f2a9c1e T3-builder busy working)]" '[]'
  run_bin -0 team-sweep --wait
  assert_contains "$output" "T3 no-worker: no live session among its 1 launch"
  assert_equal "$(waits)" 6
}

@test "--wait ends on a finding there at its first look once it has stood for its baseline's time" {
  opened T3
  launch T3 builder 4f2a9c1e
  opened T4
  launch T4 builder 5a5a5a5a
  # T3 has no worker from the first look on, as one the coordinator just acted on; T4's goes at
  # 1:00, a new finding, which clears again before it has stood three minutes. The baseline's
  # seam makes it 10 minutes.
  local t4
  t4=$(session 5a5a5a5a T4-builder busy working)
  looks "[$t4]" '[]' '[]' "[$t4]"
  TEAM_SWEEP_BASELINE_SECONDS=600 run_bin -0 team-sweep --wait
  assert_equal "$output" "T3 no-worker: no live session among its 1 launch (latest T3-builder 4f2a9c1e); next: read claude logs 4f2a9c1e for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  assert_equal "$(waits)" 10

  # Cleared at 5:00 and back at 6:00, it is new from then: three minutes later, it ends.
  : >"$STUB_CALLS/sleep.log"
  local -a lists=()
  for _ in $(seq 5); do lists+=("[$t4]"); done
  lists+=("[$t4,$(session 4f2a9c1e T3-builder busy working)]" "[$t4]")
  looks "${lists[@]}"
  TEAM_SWEEP_BASELINE_SECONDS=600 run_bin -0 team-sweep --wait
  assert_contains "$output" "T3 no-worker:"
  assert_equal "$(waits)" 9

  # Without the seam it is 30 minutes: T3 and T4, there at the first look, end it at the 30th wait.
  : >"$STUB_CALLS/sleep.log"
  LOOK_LIMIT=40 looks '[]'
  run_bin -0 team-sweep --wait
  assert_contains "$output" "T3 no-worker:"
  assert_equal "$(waits)" 30

  # The seam takes only a number of seconds.
  TEAM_SWEEP_BASELINE_SECONDS=10m run_bin -2 team-sweep --wait
  assert_contains "$output" "TEAM_SWEEP_BASELINE_SECONDS must be a number of seconds"
}

@test "--wait never ends on a finding that clears within three minutes" {
  opened T3
  launch T3 builder 4f2a9c1e
  local busy
  busy=$(session 4f2a9c1e T3-builder busy working)
  # No worker from 1:00 to 3:00, as between a DONE and the next launch, then one again; the watch
  # is stopped at 7:00, its 8th wait.
  LOOK_LIMIT=7 looks "[$busy]" '[]' '[]' '[]' "[$busy]"
  run_bin -99 team-sweep --wait
  assert_equal "$output" ""
  assert_equal "$(waits)" 8
}

@test "--wait counts a retro coming due like any other finding" {
  local opened
  opened=$(ago 60)
  schedule "$(ago 100)" 48
  retro "$opened" T31
  launch T31 planner 31313131
  looks "[$(session 31313131 T31-planner busy working)]" '[]'
  # The retro task closes just before the second look, its planner gone, and the next retro is due.
  cat >"$BATS_TEST_TMPDIR/at-look.1" <<EOF
echo '{"ts": "$(ago 1)", "task": "T31", "event": "closed", "archive": [], "returned": [], "kept": []}' \
  >>"$TEAM_HOME/ledger.jsonl"
EOF
  run_bin -0 team-sweep --wait
  assert_equal "$output" "retro due since $(plus "$opened" 48) (every 48h, last retro T31): run the retro skill"
  assert_equal "$(waits)" 4
}

@test "--wait exits 1 with the reason once the session list has been unreadable for five minutes running" {
  opened T3
  launch T3 builder 4f2a9c1e
  # Unreadable up to 4:00, read at 5:00, then unreadable from 6:00: it gives up at 11:00.
  looks fail fail fail fail fail "[$(session 4f2a9c1e T3-builder busy working)]" fail
  run_bin -1 --separate-stderr team-sweep --wait
  assert_equal "$output" ""
  assert_equal "$stderr" "team-sweep: cannot read the live session list (claude agents --json), for 5 minutes running"
  assert_equal "$(waits)" 11
}

@test "--wait's unreadable exit names the failing look's last line on stderr, or its exit code with none" {
  opened T3
  # A session list the sweep cannot read fails the look in jq, which says no "team-sweep: " line.
  looks '["x"]'
  run_bin -1 --separate-stderr team-sweep --wait
  assert_equal "$output" ""
  # jq 1.8.2, Homebrew's on macOS, quotes the key as ("name"), which jq before it wrote "name".
  local said='^team-sweep: jq: error \(at <the ledger>:1\): Cannot index string with string ("name"|\("name"\)), for 5 minutes running$'
  [[ ${stderr//"$TEAM_HOME/ledger.jsonl"/<the ledger>} =~ $said ]] || { echo "stderr: $stderr" >&2; false; }
  assert_equal "$(waits)" 5

  # A look that fails with nothing on stderr is named by its exit code.
  code_checkout
  local lib=$BATS_TEST_TMPDIR/code/bin/lib
  rm -f "$lib/ledger.jq"
  { cat "$REPO_ROOT/bin/lib/ledger.jq"; echo 'def sweep_read($a; $b; $c; $d; $e; $f): "" | halt_error(4);'; } >"$lib/ledger.jq"
  looks '[]'
  run_bin -1 --separate-stderr team-sweep --wait
  assert_equal "$stderr" "team-sweep: a look failed with exit 4 and nothing on stderr, for 5 minutes running"
}

@test "--wait ends at once on a failing look once its own code changed under it, naming the files" {
  opened T3
  code_checkout
  looks '[]'
  # A merge replaces the library under the running watch, and its next look fails on the new
  # definitions, as PR 111's change of own_covered's shape did on 2026-11-12.
  local code=$BATS_TEST_TMPDIR/code lib=$BATS_TEST_TMPDIR/code/bin/lib
  printf '%s\n' "{ cat '$lib/ledger.jq'; echo 'def sweep_read(\$a; \$b; \$c; \$d; \$e; \$f): error(\"Cannot index array\");'; } >'$lib/ledger.jq.new'" \
    "mv '$lib/ledger.jq.new' '$lib/ledger.jq'" >"$BATS_TEST_TMPDIR/at-look.2"
  run_bin -1 --separate-stderr team-sweep --wait
  assert_equal "$output" ""
  assert_equal "${stderr//"$TEAM_HOME/ledger.jsonl"/<the ledger>}" "team-sweep: jq: error (at <the ledger>:1): Cannot index array, after its code changed under this watch (bin/lib/ledger.jq): re-arm it to run the new code"
  assert_equal "$(waits)" 2

  # A change the looks still read through leaves the watch looking, until the stub sleep stops it.
  rm -f "$lib/ledger.jq"
  cat "$REPO_ROOT/bin/lib/ledger.jq" >"$lib/ledger.jq"
  printf '%s\n' "{ cat '$code/bin/team-sweep'; echo '# a later line'; } >'$code/bin/team-sweep.new'" \
    "mv '$code/bin/team-sweep.new' '$code/bin/team-sweep'" >"$BATS_TEST_TMPDIR/at-look.2"
  LOOK_LIMIT=4 looks '[]'
  run_bin -99 team-sweep --wait
  # The first watch's two waits, then this one's five.
  assert_equal "$(waits)" 7
}

@test "retro-due: none without a schedule, with every_hours 0, or before the due time" {
  retro "$(ago 200)" T2
  event T2 closed '{archive: [], returned: [], kept: []}'
  run_bin -0 team-sweep
  schedule "$(ago 150)" 48
  schedule "$(ago 100)" 0
  run_bin -0 team-sweep
  schedule "$(ago 47)" 48
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "retro-due: once due, one line after every task finding, alone still exit 1" {
  local since
  since=$(ago 50)
  schedule "$since" 48
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "retro due since $(plus "$since" 48) (every 48h, last retro none): run the retro skill"

  local opened
  opened=$(ago 30)
  retro "$opened" T30
  launch T30 planner 30303030
  event T30 closed '{archive: [], returned: [], kept: []}'
  schedule "$(ago 40)" 24
  opened T3
  sessions "$(session 88888888 T42-reviewer idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T3 no-worker: opened with no worker launched; next: launch one with team-worker, or log what is known with team-log
T42 stray: T42-reviewer 88888888 is live but T42 is not in the ledger; next: read claude logs 88888888 for anything left to log, then stop it with claude stop 88888888
retro due since $(plus "$opened" 24) (every 24h, last retro T30): run the retro skill"
}

@test "retro-due: none while a retro task is open" {
  schedule "$(ago 100)" 48
  retro "$(ago 60)" T31
  launch T31 planner 31313131
  sessions "$(session 31313131 T31-planner busy working)"
  run_bin -0 team-sweep
  # Its own no-worker finding still comes, with no retro-due after it.
  sessions
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" '[["T31","no-worker"]]'
}

@test "retro-due in --json: task, session and name null, the retro skill as its next step" {
  local since
  since=$(ago 50)
  schedule "$since" 48
  opened T3
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1]' <<<"$output")" "$(jq -cn --arg next "$(plus "$since" 48)" '{
    task: null, kind: "retro-due", session: null, name: null, next: "run the retro skill",
    text: "retro due since \($next) (every 48h, last retro none): run the retro skill"}')"
  assert_equal "$(jq -r '.[0].kind' <<<"$output")" "no-worker"
  no_github
}

# architecture_schedule <ts> <every_hours>
architecture_schedule() {
  ledger_line --arg ts "$1" --argjson every "$2" \
    '{ts: $ts, task: "T713", event: "architecture-schedule", every_hours: $every, message: "1563171945980370967"}'
}

# architecture_review <ts> <task>: an architecture review task opened at <ts>.
architecture_review() {
  ledger_line --arg ts "$1" --arg t "$2" \
    '{ts: $ts, task: $t, event: "opened", project: "agent-team", path: "architecture", type: "research",
      title: "Architecture review", branch: "research/\($t)-architecture", base: "dev", base_sha: "0123456", worktree: "/w/2"}'
}

# A copy of bin/ to run, whose checkout's docs/rust-core.md names T3 as step 0's Done by and T4
# as step 1's, so the real doc's steps decide nothing: steps_checkout
steps_checkout() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT/docs"
  copy_bin "$CODE_CHECKOUT/bin"
  printf '%s\n' '<!-- data: steps -->' '| Step | What | Needs | Ends when | Done by |' '| - | - | - | - | - |' \
    '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T4 |' '| 2 | c | 1 | x | - |' '<!-- /data: steps -->' \
    >"$CODE_CHECKOUT/docs/rust-core.md"
}

@test "architecture-due: none without a schedule, with every_hours 0, before the due time, or while a review runs" {
  steps_checkout
  run_bin -0 team-sweep
  architecture_schedule "$(ago 150)" 48
  architecture_schedule "$(ago 100)" 0
  run_bin -0 team-sweep
  architecture_schedule "$(ago 47)" 48
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # A step whose Done by task is open lands nothing.
  ledger_line --arg ts "$(ago 10)" '{ts: $ts, task: "T3", event: "opened", project: "proj", path: "feature", type: "feat",
    title: "Work", branch: "feat/T3-work", base: "main", base_sha: "0123456", worktree: "/w/1"}'
  launch T3 builder 33333333
  sessions "$(session 33333333 T3-builder busy working)"
  run_bin -0 team-sweep
  # Due, but a review is open: its own no-worker finding comes, with no architecture-due.
  architecture_schedule "$(ago 100)" 48
  architecture_review "$(ago 60)" T31
  launch T31 planner 31313131
  sessions "$(session 33333333 T3-builder busy working)" "$(session 31313131 T31-planner busy working)"
  run_bin -0 team-sweep
  sessions "$(session 33333333 T3-builder busy working)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.task, .kind])' <<<"$output")" '[["T31","no-worker"]]'
}

@test "architecture-due: due weekly and on a landed step, one line right after retro-due, alone still exit 1" {
  steps_checkout
  local since
  since=$(ago 50)
  architecture_schedule "$since" 48
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "architecture review due since $(plus "$since" 48) (weekly, every 48h, last review none): run the architecture-review skill"

  # A review that ran resets the weekly time; a step whose task closes after its opening is due
  # again.
  local opened done_at
  opened=$(ago 30)
  architecture_review "$opened" T30
  launch T30 planner 30303030
  event T30 closed '{archive: [], returned: [], kept: []}'
  run_bin -0 team-sweep
  done_at=$(ago 2)
  ledger_line --arg ts "$(ago 3)" '{ts: $ts, task: "T4", event: "opened", project: "proj", path: "feature", type: "feat",
    title: "Work", branch: "feat/T4-work", base: "main", base_sha: "0123456", worktree: "/w/1"}'
  ledger_line --arg ts "$done_at" '{ts: $ts, task: "T4", event: "closed", archive: [], returned: [], kept: []}'
  schedule "$since" 48
  opened T5
  run_bin -1 team-sweep
  assert_equal "$output" "T5 no-worker: opened with no worker launched; next: launch one with team-worker, or log what is known with team-log
retro due since $(plus "$since" 48) (every 48h, last retro none): run the retro skill
architecture review due since $done_at (step 1 (T4), every 48h, last review T30): run the architecture-review skill"
}

@test "architecture-due in --json: task, session and name null, the architecture-review skill as its next step" {
  steps_checkout
  local since
  since=$(ago 50)
  architecture_schedule "$since" 48
  opened T5
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1]' <<<"$output")" "$(jq -cn --arg next "$(plus "$since" 48)" '{
    task: null, kind: "architecture-due", session: null, name: null, next: "run the architecture-review skill",
    text: "architecture review due since \($next) (weekly, every 48h, last review none): run the architecture-review skill"}')"
  # A doc it cannot read still leaves the weekly reason, and the sweep says nothing more.
  rm "$CODE_CHECKOUT/docs/rust-core.md"
  run_bin -1 --separate-stderr team-sweep --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c 'map(.kind)' <<<"$output")" '["no-worker","architecture-due"]'
  no_github
}

@test "no slots finding: more tasks held than any cap, each with a busy worker, find nothing, and --help names no slots" {
  local n sessions=()
  for n in 3 4 5 6 7 8 9; do
    opened "T$n"
    launch "T$n" builder "${n}0000000"
    sessions+=("$(session "${n}0000000" "T$n-builder" busy working)")
  done
  sessions "${sessions[@]}"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  [[ ! -e $HOME/.local/state/agent-team/slots ]]
  run_bin -0 team-sweep --help
  [[ $output != *slots* ]]
}

# jq work that none of the sweep's code has a part in, the timing test's baseline: eight runs of jq,
# each building and grouping 20,000 objects.
baseline() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    jq -n '[range(20000) | {i: ., t: "T\(. % 50)"}] | group_by(.t) | length' >/dev/null
  done
}

# timed <name> <command> [<argument>...]: run <command> and add to $BATS_TEST_TMPDIR/timed the line
# "<name> <CPU before> <CPU after> <time before> <time after>", in seconds, the CPU as cpu_now's.
timed() {
  local name=$1 cpu start end
  shift
  cpu_now
  cpu=$CPU
  start=$(date +%s.%N)
  "$@"
  end=$(date +%s.%N)
  cpu_now
  echo "$name $cpu $CPU $start $end" >>"$BATS_TEST_TMPDIR/timed"
}

@test "a ledger of 1,000 events sweeps within 4 times the CPU and 6 times the wall time of a baseline of jq runs" {
  jq -cn '
    range(1000) as $i | ($i % 50 + 1) as $n | "T\($n)" as $t
    | {ts: "2026-10-22T02:00:00Z", task: $t}
      + if $i < 50 then {event: "opened", project: "proj", path: "feature", type: "feat", title: "W",
          branch: "feat/\($t)-w", base: "main", base_sha: "0123456", worktree: "/w/\($n)"}
        elif $i % 7 == 0 then {event: "launch", role: "builder", session: "\($i + 10000000)",
          worktree: "/w/\($n)", toolkits: []}
        elif $i % 11 == 0 then {event: "pr", url: "https://github.com/o/p/pull/\($n)", head: "a1b2c3d"}
        else {event: "ticket-done", ticket: "\($i)", commits: ["abc1234"]} end' >"$TEAM_HOME/ledger.jsonl"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 1000
  # Ten busy builders, each with a transcript of 20,000 lines (about 6 MB) written a minute ago.
  local busy=() i line
  for i in 56 63 70 77 84 91 98 105 112 119; do
    busy+=("$(session $((i + 10000000)) "T$((i % 50 + 1))-builder" busy working)")
    line=$(jq -cn --arg s "$((i + 10000000))-1111-4222-8333-444455556666" '{type: "assistant",
      timestamp: "2026-10-22T02:10:09Z", sessionId: $s, message: {role: "assistant", content: [{type: "tool_use",
      id: "toolu_01", name: "Bash", input: {command: "tests/run bats"}}, {type: "text", text: ("x" * 60)}]}}')
    # Where SIGPIPE is ignored, as on CI, yes says the pipe broke once head has its lines.
    yes "$line" 2>/dev/null | head -n 20000 | transcript - $((i + 10000000)) 1
  done
  sessions "$(session 10000007 T8-builder idle)" "$(session 10000014 T15-builder idle blocked)" "${busy[@]}"
  # A fixed number of seconds fails on a loaded runner, so the sweep is bounded by a baseline
  # measured beside it, which a slower or busier machine slows too. CPU time moves little with load,
  # so its bound is the tight one, on the sweep's work; wall time moves more, and its looser bound
  # catches a wait only once it takes the sweep's wall time to 6 times the baseline's. Each is the
  # best of three runs, taken in turn, so one stall judges neither. The best-of line goes to fd 3 as
  # a "timing: " line, which tests/run prints for a passed file, so a pass shows how far under each
  # bound it sits.
  for _ in 1 2 3; do
    timed baseline baseline
    timed sweep run_bin -1 team-sweep
    # Every task but the ten busy builders' finds something.
    assert_equal "${#lines[@]}" 40
  done
  awk '{ cpu = $3 - $2; wall = $5 - $4
      if (!($1 in c) || cpu < c[$1]) c[$1] = cpu
      if (!($1 in w) || wall < w[$1]) w[$1] = wall }
    END { printf "timing: best of 3: sweep %.2f s CPU, %.2f s wall; baseline %.2f s CPU, %.2f s wall\n",
        c["sweep"], w["sweep"], c["baseline"], w["baseline"]
      exit !(c["sweep"] < 4 * c["baseline"] && w["sweep"] < 6 * w["baseline"]) }' "$BATS_TEST_TMPDIR/timed" >&3
}

# The walk of <task> turned on at <time>, as team-ui logs it: walk_at <task> <time>
walk_at() {
  ledger_line --arg t "$1" --arg ts "$2" '{ts: $ts, task: $t, event: "walk", state: "on"}'
}

# A message of Daniel's on <task>'s walk at <time>: walk_note_at <task> <time>
walk_note_at() {
  ledger_line --arg t "$1" --arg ts "$2" '{ts: $ts, task: $t, event: "walk-message"}'
}

@test "a stale walk's next step names the form that walk needs to start again" {
  opened T3
  launch T3 planner 4f2a9c1e
  sessions "$(session 4f2a9c1e T3-planner busy working)"
  ledger_line --arg ts "$(ago 6)" '{ts: $ts, task: "T3", event: "walk", state: "on", conversation_kind: "interview"}'
  run_bin -1 team-sweep
  assert_contains "$output" "if so, team-ui T3 --walk stop, then team-ui T3 --walk start --in interview"
  [[ $output != *--reseeded* ]]
  ledger_line --arg ts "$(ago 5)" '{ts: $ts, task: "T3", event: "walk", state: "off"}'
  ledger_line --arg ts "$(ago 5)" '{ts: $ts, task: "T3", event: "walk", state: "on", conversation_kind: "interview", reseeded: "1564000000000000020", reseeded_port: 5173}'
  run_bin -1 team-sweep
  assert_contains "$output" "if so, team-ui T3 --walk stop, then team-ui T3 --walk start --in interview --reseeded <a new message of Daniel's>"
}

@test "a walk with no message from Daniel for over 4 hours is named, from its last message or its start" {
  opened T3
  launch T3 planner 4f2a9c1e
  sessions "$(session 4f2a9c1e T3-planner busy working)"
  local since note
  since=$(ago 6)
  walk_at T3 "$since"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$output" "T3 walk-stale: its walk has had no message from Daniel since $since, over 4 hours, so it no longer keeps its stack up or stows last; next: ask Daniel whether it goes on: if not, team-ui T3 --walk stop; if so, team-ui T3 --walk stop, then team-ui T3 --walk start"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '[.[] | [.task, .kind, .session, .name]]' <<<"$output")" '[["T3","walk-stale",null,null]]'
  # A message 5 hours ago names that time, and one within the 4 hours ends the finding.
  note=$(ago 5)
  walk_note_at T3 "$note"
  run_bin -1 team-sweep
  assert_contains "$output" "no message from Daniel since $note, over 4 hours"
  walk_note_at T3 "$(ago 1)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "a stale walk is named on a parked task too" {
  opened T3
  launch T3 planner 4f2a9c1e
  event T3 waiting '{on: "Daniel", reason: "the walkthrough"}'
  walk_at T3 "$(ago 6)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '[.[] | [.task, .kind]]' <<<"$output")" '[["T3","walk-stale"]]'
}

@test "no walk within its 4 hours, stopped, or of a closed task is named" {
  opened T3
  launch T3 planner 4f2a9c1e
  sessions "$(session 4f2a9c1e T3-planner busy working)"
  walk_at T3 "$(ago 3)"
  run_bin -0 team-sweep
  walk_at T3 "$(ago 8)"
  ledger_line --arg ts "$(ago 7)" '{ts: $ts, task: "T3", event: "walk", state: "off"}'
  run_bin -0 team-sweep
  opened T4
  walk_at T4 "$(ago 6)"
  event T4 closed '{archive: [], returned: [], kept: []}'
  run_bin -0 team-sweep
}

@test "a planner idle with a walk note as its only event since its launch stays silent, not handed back" {
  opened T3
  launch T3 planner 4f2a9c1e
  walk_note_at T3 "$(ago 1)"
  sessions "$(session 4f2a9c1e T3-planner idle)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '[.[] | .kind]' <<<"$output")" '["silent"]'
}

# topic <task>: a topic task opened on Daniel's word, its interview thread opened and its topic
# session launched, as team-topic open logs them.
topic() {
  event "$1" opened "{project: \"proj\", path: \"topic\", type: \"research\", title: \"Interfaces\",
    branch: \"research/$1-interfaces\", base: \"main\", base_sha: \"0123456\", worktree: \"/w/1\",
    message: \"1564000000000000514\", channel: \"1561234567890123456\"}"
  event "$1" interview-conversation '{conversation: "1571111111111111111"}'
  launch "$1" topic 4f2a9c1e
}

@test "a topic session idle on Daniel is never silent, but a crashed one is no-worker and a stowed one nothing" {
  topic T3
  # Idle in its thread's wait for days, with no ledger event since its launch: its talk is in
  # Discord, so nothing is found.
  sessions "$(session 4f2a9c1e T3-topic idle)"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # A planner idle the same way is still silent.
  opened T4
  launch T4 planner 5e5e5e5e
  sessions "$(session 4f2a9c1e T3-topic idle)" "$(session 5e5e5e5e T4-planner idle)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '[.[] | [.task, .kind]]' <<<"$output")" '[["T4","silent"]]'
  : >"$TEAM_HOME/ledger.jsonl"
  topic T3
  # Waiting for input, it is named as any worker is.
  sessions "$(session 4f2a9c1e T3-topic idle blocked)"
  run_bin -1 team-sweep
  assert_equal "$output" "T3 waiting-input: T3-topic 4f2a9c1e is waiting for input; next: read claude logs 4f2a9c1e, then answer it in one line or put the question to Daniel with team-log T3 asked"
  # Crashed, or its machine gone: no live session, so no-worker, for a resume-crash.
  sessions
  run_bin -1 team-sweep
  assert_equal "$output" "T3 no-worker: no live session among its 1 launch (latest T3-topic 4f2a9c1e); next: read claude logs 4f2a9c1e for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  # Stowed, its stop is accounted for: nothing until its resume.
  event T3 paused '{reason: "stowed", cause: "stow", role: "topic", session: "4f2a9c1e"}'
  event T3 stowed '{machine: "home-pc", cause: "handoff", roles: ["topic"], worktrees: []}'
  run_bin -0 team-sweep
  assert_equal "$output" ""
  no_github
}

# level_task<task> <opened at HH:MM> [<role>:<session>]: <task> opened at that time on
# 2026-10-22 in /w/<n>, with its worker launched a minute later.
level_task() {
  ledger_line --arg t "$1" --arg ts "2026-10-22T$2:00Z" '{ts: $ts, task: $t, event: "opened", project: "proj",
    path: "feature", type: "feat", title: "Work", branch: "feat/\($t)-work", base: "main", base_sha: "0123456",
    worktree: "/w/\($t[1:])"}'
  [[ -z ${3:-} ]] || ledger_line --arg t "$1" --arg ts "2026-10-22T${2%:*}:59:00Z" --arg r "${3%%:*}" --arg s "${3#*:}" \
    '{ts: $ts, task: $t, event: "launch", role: $r, session: $s, worktree: "/w/\($t[1:])", toolkits: []}'
}

# capacity_reading <minutes ago> <others GiB> [<task>:<role>:<id>:<GiB>...]: a stored reading of
# the team's capacity, taken that long ago on a 32 GiB machine whose other programs use <others
# GiB>, with each session live.
capacity_reading() {
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl
  mkdir -p "${file%/*}"
  printf '%s\n' "${@:3}" | jq -Rnc --arg at "$(date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ)" --argjson others "$2" '
    1073741824 as $gib
    | [inputs | select(. != "") | split(":") | {task: .[0], role: .[1], id: .[2], memory: (.[3] | tonumber * $gib | round)}] as $s
    | {at: $at, os: "linux", docker: true, cpu: null, systemd: true, sessions: true,
       memory: {total: (32 * $gib), available: ((32 - $others) * $gib | round), team: ([$s[].memory] | add // 0),
                others: ($others * $gib | round)},
       tasks: [$s | group_by(.task)[] | {task: .[0].task, memory: ([.[].memory] | add), cpu: null, cpu_nsec: null,
                sessions: map({id, role, memory, cpu_seconds: 1}), stacks: []}],
       stacks: [], heavy: null, gate: {running: false, memory: 0, cpu_seconds: 0}}' >>"$file"
}

# level_record <level>: the team set to manual <level> an hour ago.
level_record() {
  jq -cn --arg ts "$(date -u -d '1 hour ago' +%FT%TZ)" --arg level "$1" \
    '{ts: $ts, mode: "manual", level: $level, by: "Daniel", machine: "home-pc"}' >"$TEAM_HOME/level.jsonl"
}

@test "level-stow: over budget in two readings names the tasks to stow, newest first" {
  # T1 (opened 03:00) and T2 (04:00) each have a busy builder using 5 GiB; minor leaves 9.6 GiB.
  level_task T1 03:00 builder:1a1a1a1a
  level_task T2 04:00 builder:2b2b2b2b
  sessions "$(session 1a1a1a1a T1-builder busy working)" "$(session 2b2b2b2b T2-builder busy working)"
  level_record minor
  capacity_reading 10 8 T1:builder:1a1a1a1a:1 T2:builder:2b2b2b2b:1
  capacity_reading 5 8 T1:builder:1a1a1a1a:5 T2:builder:2b2b2b2b:5
  # One reading over budget after one within it is not enough.
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  capacity_reading 0 8 T1:builder:1a1a1a1a:5 T2:builder:2b2b2b2b:5
  local before
  before=$(cat "$HOME/.local/state/agent-team/capacity/readings.jsonl")
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "level: over budget at minor (30%): stow T2"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[0]' <<<"$output")" '{"task":null,"kind":"level-stow","session":null,"name":null,"next":"stow T2","text":"level: over budget at minor (30%): stow T2"}'
  # At none every task with a live worker stows, newest first.
  level_record none
  run_bin -1 team-sweep
  assert_equal "$output" "level: over budget at none (0%): stow T2, then T1"
  # With no task waiting for room, the sweep takes no reading.
  assert_equal "$(cat "$HOME/.local/state/agent-team/capacity/readings.jsonl")" "$before"
}

@test "level-resume: the first task stowed, waiting to resume, that fits again, with task null, before retro-due" {
  # T4 was stowed for the level with a builder and a reviewer, T3 later with a planner; each
  # paused stowed, so neither is missing a worker.
  local t
  for t in T3 T4; do level_task "$t" 03:00; done
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T3", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["planner"], cause: "level"}'
  ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T4", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["builder", "reviewer"], cause: "level"}'
  for t in T3 T4; do event "$t" paused '{reason: "stowed"}'; done
  level_record minor
  # Minor leaves 9.6 GiB, a closed task's session uses 7.8 and 1.5 is kept for a test run beside
  # it: neither T3's planner (0.5 GiB) nor T4's two (1 GiB) fit.
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.8
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # At 7.4 GiB of use T3's planner fits, T4's two still do not: the finding names the first that
  # fits.
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.4
  run_bin -1 team-sweep
  assert_equal "$output" "level: T3 fits again: relaunch its planner"
  # With room for both, the oldest stow comes first, after the task findings and before retro-due.
  capacity_reading 0 8
  schedule "$(ago 50)" 48
  opened T5
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map(.kind)' <<<"$output")" '["no-worker","level-resume","retro-due"]'
  assert_equal "$(jq -c '.[1]' <<<"$output")" '{"task":null,"kind":"level-resume","session":null,"name":null,"next":"relaunch its builder and reviewer","text":"level: T4 fits again: relaunch its builder and reviewer"}'
  # At none nothing fits.
  level_record none
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map(.kind)' <<<"$output")" '["no-worker","retro-due"]'
}

@test "level-resume: a task a handoff stowed and the resume could not relaunch is named once it fits" {
  # T6 was stowed by the shutdown with its builder, and the resume at none relaunched nothing.
  level_task T6 03:00 builder:6f6f6f6f
  ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T6", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["builder"], sessions: ["builder"], cause: "handoff"}'
  event T6 paused '{reason: "stowed"}'
  level_record none
  capacity_reading 0 8
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # Daniel raises the level: the finding names it.
  level_record minor
  run_bin -1 team-sweep
  assert_equal "$output" "level: T6 fits again: relaunch its builder"
  # Once its builder is launched again it waits for nothing.
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T6", event: "launch", role: "builder", session: "6e6e6e6e",
    worktree: "/w/6", toolkits: []}'
  sessions "$(session 6e6e6e6e T6-builder busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "stowing: a stow under way 30 minutes with no stowed is named, whatever parks the task, and none at 29" {
  # T7's builder answered its STOW (a paused, so the task is parked) and the run never came.
  level_task T7 03:00 builder:7a7a7a7a
  ledger_line --arg ts "$(date -u -d '30 minutes ago' +%FT%TZ)" '{ts: $ts, task: "T7", event: "stowing",
    machine: "home-pc", cause: "level", roles: ["builder"]}'
  event T7 paused '{reason: "stowed", cause: "stow"}'
  local since
  since=$(jq -r 'select(.event == "stowing") | .ts' "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T7 stowing: stowing since $since (level), with no stowed; next: run team-stow T7, which finishes the stow or logs stow-failed"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | [.task, .kind, .session, .name, .next]' <<<"$output")" \
    '["T7","stowing",null,null,"run team-stow T7, which finishes the stow or logs stow-failed"]'

  # At 29 minutes it is not named yet.
  jq -c --arg ts "$(date -u -d '29 minutes ago' +%FT%TZ)" 'if .event == "stowing" then .ts = $ts else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger.next"
  mv "$BATS_TEST_TMPDIR/ledger.next" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""

  # A stowed, or a stow-failed, ends it.
  for kind in stowed stow-failed; do
    jq -c --arg ts "$(date -u -d '40 minutes ago' +%FT%TZ)" 'if .event == "stowing" then .ts = $ts else . end' \
      "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger.next"
    mv "$BATS_TEST_TMPDIR/ledger.next" "$TEAM_HOME/ledger.jsonl"
    cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
    ledger_line --arg kind "$kind" '{ts: "2026-10-22T04:00:00Z", task: "T7", event: $kind, machine: "home-pc",
      worktrees: [], roles: [], reason: "x"}'
    run_bin -0 --separate-stderr team-sweep
    assert_equal "$output$stderr" ""
    mv "$BATS_TEST_TMPDIR/ledger.before" "$TEAM_HOME/ledger.jsonl"
  done
}

# park_over <kind> <on> <minutes>: the ledger afresh, T7 open with its builder launched, then
# parked by a <kind> (waiting or blocked) on <on>, and T5 opened, then closed <minutes> ago.
park_over() {
  rm -f "$TEAM_HOME/ledger.jsonl"
  opened T5
  opened T7
  launch T7 builder 7a7a7a7a
  event T7 "$1" "{on: \"$2\", reason: \"T5's fix lands first: merge dev then\"}"
  ledger_line --arg ts "$(date -u -d "$3 minutes ago" +%FT%TZ)" \
    '{ts: $ts, task: "T5", event: "closed", archive: [], returned: [], kept: []}'
}

# The sweep's text <text> with each "(<n>m ago)" or "(<h>h<mm>m ago)" read as "(<ago>)", since
# the minute it is counted in may turn during the run: sweep_text <text>
sweep_text() {
  sed -E 's/\(([0-9]+h)?[0-9]+m ago\)/(<ago>)/' <<<"$1"
}

@test "park-over: a waiting or blocked on a task closed 15 minutes or more ago is named with its reason and id" {
  park_over waiting T5 20
  local closed
  closed=$(jq -r 'select(.event == "closed") | .ts' "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  [[ $output == *"(20m ago)"* || $output == *"(21m ago)"* ]]
  assert_equal "$(sweep_text "$output")" "T7 park-over: waits on T5, closed at $closed (<ago>): T5's fix lands first: merge dev then; next: do what it says (tell its holder, or launch its builder), then team-log T7 resumed id=waiting-1"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | [.task, .kind, .session, .name, .next]' <<<"$output")" \
    '["T7","park-over",null,null,"do what it says (tell its holder, or launch its builder), then team-log T7 resumed id=waiting-1"]'

  # A blocked on the task is named as a waiting is, its hours counted.
  park_over blocked T5 90
  closed=$(jq -r 'select(.event == "closed") | .ts' "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-sweep
  [[ $output == *"(1h30m ago)"* || $output == *"(1h31m ago)"* ]]
  assert_equal "$(sweep_text "$output")" "T7 park-over: waits on T5, closed at $closed (<ago>): T5's fix lands first: merge dev then; next: do what it says (tell its holder, or launch its builder), then team-log T7 resumed id=blocked-1"

  run_bin -0 team-sweep --help
  [[ $output == *"park-over      after the task's other findings"* ]]
}

@test "park-over: none before 15 minutes, while the task is open, on CI or Daniel, held, asked, or once resumed" {
  # Closed 10 minutes ago: not yet.
  park_over waiting T5 10
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""

  # T5 still open (on Daniel's hold, so it raises nothing of its own).
  park_over waiting T5 20
  jq -c 'select(.event != "closed")' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger.next"
  mv "$BATS_TEST_TMPDIR/ledger.next" "$TEAM_HOME/ledger.jsonl"
  event T5 held '{reason: "OS update"}'
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""

  # A park on CI or on Daniel names no task.
  for on in CI Daniel; do
    park_over waiting "$on" 20
    run_bin -0 --separate-stderr team-sweep
    assert_equal "$output$stderr" ""
  done

  # Daniel's hold, or an ask nothing settled, standing beside the park.
  park_over waiting T5 20
  event T7 held '{reason: "OS update"}'
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  park_over waiting T5 20
  event T7 asked '{id: "q1", text: "Which bot?"}'
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""

  # A resumed of the park after the close ends it.
  park_over waiting T5 20
  ledger_line --arg ts "$(date -u -d '5 minutes ago' +%FT%TZ)" '{ts: $ts, task: "T7", event: "resumed", id: "waiting-1"}'
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  # With the park gone, T7's builder is a worker the sweep watches again.
  [[ $output == "T7 no-worker: "* ]]
  [[ $output != *park-over* ]]
}

# held_pair [<T3 event>...] -- [<T3 event>...]: the ledger afresh, T3 stowed for the level at 04:00
# with its planner and T4 at 05:00 with its builder, each paused stowed, with each T3 event
# (<kind>:<jq object of more fields>) logged before T3's stow, or after it when it follows the --.
held_pair() {
  local spec at=03:30
  : >"$TEAM_HOME/ledger.jsonl"
  level_task T3 03:00
  level_task T4 03:00
  for spec in "$@"; do
    if [[ $spec == -- ]]; then
      ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "stowed", machine: "home-pc", worktrees: [],
        roles: ["planner"], cause: "level"}'
      ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "paused", reason: "stowed"}'
      at=04:30
    else
      ledger_line --arg e "${spec%%:*}" --arg ts "2026-10-22T$at:00Z" "{ts: \$ts, task: \"T3\", event: \$e} + ${spec#*:}"
    fi
  done
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T4", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["builder"], cause: "level"}'
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T4", event: "paused", reason: "stowed"}'
}

# relaunch_t4: T4's builder launched again since its stow, and live.
relaunch_t4() {
  ledger_line '{ts: "2026-10-22T06:00:00Z", task: "T4", event: "launch", role: "builder", session: "4e4e4e4e",
    worktree: "/w/4", toolkits: []}'
  sessions "$(session 4e4e4e4e T4-builder busy working)"
}

@test "level-resume: a stowed task held, or waiting or blocked since its stow, is never named, until resumed" {
  level_record minor
  # Room for both stowed tasks' roles.
  capacity_reading 0 8
  local hold='{reason: "on hold by Daniel (1500000000000000001)"}'
  # T3 stowed first, then Daniel put it on hold: the finding names T4, the next that fits.
  held_pair -- "waiting:{on: \"Daniel\", reason: \"on hold by Daniel (1500000000000000001)\"}"
  run_bin -1 team-sweep
  assert_equal "$output" "level: T4 fits again: relaunch its builder"
  # With T4 relaunched, T3 is the only one stowed: a held before its stow keeps it stowed.
  held_pair "held:$hold" --
  relaunch_t4
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # So does a block logged after its stow.
  held_pair -- "blocked:{reason: \"the fixture server is down\"}"
  relaunch_t4
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # A wait logged before the stow is the stowed planner's own interview, which its relaunch resumes.
  held_pair "waiting:{on: \"Daniel\", reason: \"interview in <#1563>\"}" --
  relaunch_t4
  run_bin -1 team-sweep
  assert_equal "$output" "level: T3 fits again: relaunch its planner"
  # A resumed lifts the hold (and the stow's pause, so T3's own findings come back too).
  held_pair "held:$hold" -- "resumed:{}"
  relaunch_t4
  run_bin -1 team-sweep --json
  assert_equal "$(jq -r '.[] | select(.task == null) | .text' <<<"$output")" "level: T3 fits again: relaunch its planner"
}

@test "T278's D1: Daniel's typed hold logged before a level stow keeps level-resume quiet; an outside wait before it does not" {
  level_record minor
  capacity_reading 0 8
  # T3 is held by Daniel before its stow, T4 relaunched: T3 is on hold, and nothing is named.
  held_pair 'held:{reason: "Daniel: not before the release", cause: "daniel-hold", message: "1500000000000000001"}' --
  relaunch_t4
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.resume | map([.task, .hold])' <<<"$output")" '[["T3","held: Daniel: not before the release"]]'
  # An outside wait before the stow was the stowed worker's own state, which its relaunch resumes.
  held_pair 'waiting:{on: "CI", cause: "outside", reason: "the runner queue"}' --
  relaunch_t4
  run_bin -1 team-sweep
  assert_equal "$output" "level: T3 fits again: relaunch its planner"
  # An ask before the stow that no launch went past holds it, wherever it was logged.
  held_pair 'asked:{id: "q1", text: "Which name?"}' --
  relaunch_t4
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
}

@test "level-launch: a launch refused for room, not stowed, is named once its role fits again, until it launches" {
  # T5's builder opened its PR; the coordinator's reviewer launch was refused for room at minor.
  level_task T5 03:00 builder:5b5b5b5b
  ledger_line '{ts: "2026-10-22T04:30:00Z", task: "T5", event: "pr", url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  ledger_line '{ts: "2026-10-22T04:40:00Z", task: "T5", event: "paused",
    reason: "team-worker: no room for session:reviewer at minor (30%): 9.3 GiB of 9.6 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team'"'"'s work shrinks or the level rises"}'
  level_record minor
  # A closed task's session, with the room for a test run, leaves 0.3 GiB: no room yet, and T5,
  # paused, finds nothing else.
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.8
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  # Room for a reviewer: the finding names T5's launch.
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.4
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c . <<<"$output")" '[{"task":null,"kind":"level-launch","session":null,"name":null,"next":"launch its reviewer","text":"level: T5 has room again: launch its reviewer, refused for room at 2026-10-22T04:40:00Z"}]'
  # At none nothing fits.
  level_record none
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Once the reviewer launches it waits for nothing.
  level_record minor
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T5", event: "launch", role: "reviewer", session: "5e5e5e5e",
    worktree: "/w/5", toolkits: []}'
  sessions "$(session 5e5e5e5e T5-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "level-launch: a launch refused for the week is named once the plan says it fits, until it launches" {
  level_task T5 03:00 builder:5b5b5b5b
  ledger_line '{ts: "2026-10-22T04:30:00Z", task: "T5", event: "pr", url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  ledger_line '{ts: "2026-10-22T04:40:00Z", task: "T5", event: "paused", cause: "limit", role: "reviewer",
    reason: "no room for session:reviewer: the week is at 96%, at its 95% reserve; it resets Thu 09:00"}'
  level_record minor
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.4
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c . <<<"$output")" '[{"task":null,"kind":"level-launch","session":null,"name":null,"next":"launch its reviewer","text":"level: T5 is under the week'"'"'s reserve again: launch its reviewer, refused for the week at 2026-10-22T04:40:00Z"}]'
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T5", event: "launch", role: "reviewer", session: "5e5e5e5e",
    worktree: "/w/5", toolkits: []}'
  sessions "$(session 5e5e5e5e T5-reviewer busy working)"
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "with the week at its reserve nothing is named to launch, resume or open, and the refused launch is named below it" {
  # The real team-capacity, on a reading with memory free. Only the kinds that name a launch are
  # compared: the week's own reset also makes a queue review due.
  local launching='map(select(.kind | IN("level-resume", "level-launch", "queue-ready")) | [.kind, .text])'
  mkdir -p "$TEAM_HOME/tasks"
  level_record minor
  capacity_reading 0 8
  # A proposal ready to open, with nothing waiting beside it.
  queued_ready top 1 "the fix that matters most"
  week_resets_in_3_days
  week_reading 96 0 "$RESETS"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c "$launching" <<<"$output")" "[]"
  # T3 stowed for the level, and T5's reviewer refused for the week.
  level_task T3 03:00
  ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["planner"], cause: "level"}'
  ledger_line '{ts: "2026-10-22T04:00:00Z", task: "T3", event: "paused", reason: "stowed"}'
  level_task T5 03:00 builder:5b5b5b5b
  ledger_line '{ts: "2026-10-22T04:30:00Z", task: "T5", event: "pr", url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  ledger_line '{ts: "2026-10-22T04:40:00Z", task: "T5", event: "paused", cause: "limit", role: "reviewer",
    reason: "no room for session:reviewer: the week is at 96%, at its 95% reserve; it resets Thu 09:00"}'
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c "$launching" <<<"$output")" "[]"
  local named='[["level-resume","level: T3 fits again: relaunch its planner"],["level-launch","level: T5 is under the week'"'"'s reserve again: launch its reviewer, refused for the week at 2026-10-22T04:40:00Z"]]'
  week_reading 90 0 "$RESETS"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c "$launching" <<<"$output")" "$named"
  # A new week: the reading's reset has passed, so its 96% holds nothing.
  week_reading 96 0 "$(date -u -d '-1 minute' +%FT%TZ)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c "$launching" <<<"$output")" "$named"
  no_github
}

# refused_t5 [<T5 event>...] -- [<T5 event>...]: the ledger afresh, T5's builder launched and its
# PR opened, then its reviewer's launch refused for room at 04:40, with each T5 event
# (<kind>:<jq object of more fields>) logged before the refusal, or after it when it follows the --.
refused_t5() {
  local spec at=04:35
  : >"$TEAM_HOME/ledger.jsonl"
  level_task T5 03:00 builder:5b5b5b5b
  ledger_line '{ts: "2026-10-22T04:30:00Z", task: "T5", event: "pr", url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  for spec in "$@"; do
    if [[ $spec == -- ]]; then
      ledger_line '{ts: "2026-10-22T04:40:00Z", task: "T5", event: "paused",
        reason: "team-worker: no room for session:reviewer at minor (30%): 9.3 GiB of 9.6 GiB reserved, a reviewer needs 0.5 GiB"}'
      at=04:50
    else
      ledger_line --arg e "${spec%%:*}" --arg ts "2026-10-22T$at:00Z" "{ts: \$ts, task: \"T5\", event: \$e} + ${spec#*:}"
    fi
  done
}

@test "level-launch: a refused launch held, or waiting or blocked since its refusal, is never named, until resumed" {
  level_record minor
  # Room for a reviewer.
  capacity_reading 0 8 T9:builder:9c9c9c9c:7.4
  local level='.[] | select(.task == null) | .text'
  # Held after the refusal: no level finding.
  refused_t5 -- 'held:{reason: "on hold by Daniel (1500000000000000001)"}'
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" ""
  # Held before it holds it too, since a held stands wherever it falls.
  refused_t5 'held:{reason: "on hold by Daniel (1500000000000000001)"}' --
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" ""
  # Waiting on Daniel, or blocked, since the refusal: none.
  refused_t5 -- 'waiting:{on: "Daniel", reason: "on hold by Daniel (1500000000000000001)"}'
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" ""
  refused_t5 -- 'blocked:{reason: "the fixture server is down"}'
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" ""
  # A wait before the refusal did not stop the launch tried then, so the finding names T5.
  refused_t5 'waiting:{on: "Daniel", reason: "the merge"}' --
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" "level: T5 has room again: launch its reviewer, refused for room at 2026-10-22T04:40:00Z"
  # A resumed lifts the hold.
  refused_t5 'held:{reason: "on hold by Daniel (1500000000000000001)"}' 'resumed:{}' --
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" "level: T5 has room again: launch its reviewer, refused for room at 2026-10-22T04:40:00Z"
  # A resumed after the refusal ends the refusal too, since the refusal is a standing park and a
  # resumed with no id, all or brief ends every park (T278's A4: parked and refused_launches
  # agree), so nothing is named.
  refused_t5 -- 'held:{reason: "on hold by Daniel (1500000000000000001)"}' 'resumed:{}'
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" ""
}

@test "level: with the cores full no finding names new work, a reviewer refused for room is still named, and new work is once the load is low" {
  level_record minor
  # Oldest refusal first: T7's first builder, new work, then T5's reviewer, work in flight; T6,
  # stowed, waits to resume.
  level_task T7 03:00 planner:7a7a7a7a
  ledger_line '{ts: "2026-10-22T04:30:00Z", task: "T7", event: "paused", cause: "room", role: "builder",
    reason: "no room for session:builder"}'
  level_task T5 03:00 builder:5b5b5b5b
  ledger_line '{ts: "2026-10-22T04:35:00Z", task: "T5", event: "pr", url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d"}'
  ledger_line '{ts: "2026-10-22T04:40:00Z", task: "T5", event: "paused", cause: "room", role: "reviewer",
    reason: "no room for session:reviewer"}'
  level_task T6 03:00 builder:6a6a6a6a
  ledger_line '{ts: "2026-10-22T04:45:00Z", task: "T6", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["builder"], cause: "level"}'
  capacity_reading 0 8
  local level='.[] | select(.task == null) | .text'
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" \
    "level: T5 has room again: launch its reviewer, refused for room at 2026-10-22T04:40:00Z"
  echo '0 6.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin team-sweep --json
  assert_equal "$(jq -r "$level" <<<"$output")" \
    "level: T6 fits again: relaunch its builder
level: T7 has room again: launch its builder, refused for room at 2026-10-22T04:30:00Z"
}

@test "level: a team-capacity plan that fails is one finding naming its reason, and the task findings still come" {
  opened T3
  mkdir -p "$HOME/.config/agent-team"
  echo '{"minor_share": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "T3 no-worker: opened with no worker launched; next: launch one with team-worker, or log what is known with team-log"
  assert_equal "${lines[1]%%:*}" "level"
  assert_contains "${lines[1]}" "level: team-capacity: ~/.config/agent-team/capacity.json"
  assert_contains "${lines[1]}" "minor_share"
  [[ ${lines[1]} == *": fix what team-capacity names" ]]
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"level","session":null,"name":null,"next":"fix what team-capacity names"}'
}

# A parallel phase of <task>: its plan approved at cap 2, and ticket <NN>'s worktree /w/<NN>
# added for each <NN> after it.
parallel_phase() {
  local task=$1 n
  opened "$task"
  event "$task" plan-approved '{by: "Daniel", parallel: "2"}'
  for n in "${@:2}"; do
    event "$task" worktree-added "{project: \"proj\", branch: \"feat/$task-work--$n\", base: \"feat/$task-work\",
      base_sha: \"0123456\", worktree: \"/w/$n\", ticket: \"$n\"}"
  done
}

# ticket_launch <task> <NN> <session> [<ts>]: ticket NN's builder launched in its ticket worktree.
ticket_launch() {
  ledger_line --arg t "$1" --arg n "$2" --arg s "$3" --arg ts "${4:-2026-10-22T02:10:00Z}" \
    '{ts: $ts, task: $t, event: "launch", role: "builder", session: $s, worktree: "/w/\($n)", toolkits: [],
      project: "proj", branch: "feat/\($t)-work--\($n)", brief: "brief-build-\($n)", ticket: $n}'
}

@test "T287: each ticket builder is judged by its own events, silent beside a busy one and at work until its ticket is done" {
  parallel_phase T7 02 03
  ticket_launch T7 03 33333333
  ticket_launch T7 02 22222222 2026-10-22T02:12:00Z
  # T7-builder-03's launch is not the task's last event, but nothing since names it: it is silent.
  sessions "$(session 22222222 T7-builder-02 busy working)" "$(session 33333333 T7-builder-03 idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 silent: T7-builder-03 33333333 is idle with no ledger event since its launch at 2026-10-22T02:10:00Z; next: read claude logs 33333333, then send it one line or log what is known with team-log"
  # Its own pause names it, and parks only its ticket: the task is still watched, and 02 is busy.
  event T7 paused '{reason: "waiting on the gate", cause: "worker", role: "builder", session: "33333333"}'
  run_bin -0 team-sweep
  # T7-builder-02 idle with nothing naming it since its launch is silent in its turn, by its own
  # launch.
  sessions "$(session 22222222 T7-builder-02 idle)" "$(session 33333333 T7-builder-03 idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 silent: T7-builder-02 22222222 is idle with no ledger event since its launch at 2026-10-22T02:12:00Z; next: read claude logs 22222222, then send it one line or log what is known with team-log"
  # Once its pause ends, 03 idle with an event of its own since, but its ticket not done, is still
  # at work, so the task has a worker though every live session is idle.
  event T7 resumed '{id: "paused-1"}'
  event T7 ticket-done '{ticket: "02", commits: ["abc1234"], head: "abc1234"}'
  event T7 worktree-returned '{project: "proj", worktree: "/w/02", ticket: "02"}'
  run_bin -0 team-sweep
  # Its ticket done, it has handed back like any worker.
  event T7 ticket-done '{ticket: "03", commits: ["bcd2345"], head: "bcd2345"}'
  event T7 worktree-returned '{project: "proj", worktree: "/w/03", ticket: "03"}'
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: every live worker is idle with a ledger event since its launch (latest T7-builder-02 22222222); next: send it its next step or launch the next worker with team-worker, or log why the task waits with team-log"
  no_github
}

@test "T287: ticket-gone names a running ticket whose builder's session is gone, in place of no-worker, but not a stowed or parked one" {
  parallel_phase T7 02 03
  ticket_launch T7 02 22222222
  ticket_launch T7 03 33333333
  sessions "$(session 33333333 T7-builder-03 busy working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-gone: ticket 02: its builder T7-builder-02 22222222 is gone with the ticket not done; next: recover it (the recover-worker skill)"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | [.task, .kind, .session, .name]' <<<"$output")" '["T7","ticket-gone","22222222","T7-builder-02"]'
  # Both gone: one line each, and no no-worker beside them.
  sessions
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-gone: ticket 02: its builder T7-builder-02 22222222 is gone with the ticket not done; next: recover it (the recover-worker skill)
T7 ticket-gone: ticket 03: its builder T7-builder-03 33333333 is gone with the ticket not done; next: recover it (the recover-worker skill)"
  # A ticket done is not running; a park naming the session of 03's builder, its answer to STOW,
  # stands for it.
  event T7 ticket-done '{ticket: "02", commits: ["abc1234"], head: "abc1234"}'
  event T7 worktree-returned '{project: "proj", worktree: "/w/02", ticket: "02"}'
  event T7 paused '{reason: "stowed", cause: "stow", role: "builder", session: "33333333"}'
  run_bin -0 team-sweep
  # A stowed after the launch stands for it too, though the park has ended.
  event T7 resumed '{id: "paused-1"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T7 ticket-gone: ticket 03"
  event T7 stowed '{machine: "home-pc", cause: "level", roles: ["builder"], worktrees: []}'
  run_bin -1 team-sweep
  assert_equal "$output" "T7 no-worker: no live session among its 2 launches (latest T7-builder-03 33333333); next: read claude logs 33333333 for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  # The relaunch of ticket 03 after the stow is running again, and gone again once its session is.
  ticket_launch T7 03 34343434
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-gone: ticket 03: its builder T7-builder-03 34343434 is gone with the ticket not done; next: recover it (the recover-worker skill)"
  no_github
}

@test "T287: ticket-worktree-left names a done ticket's worktree still open, until it is returned, but not a stowed or parked one" {
  parallel_phase T7 02 03
  ticket_launch T7 02 22222222
  ticket_launch T7 03 33333333
  # A ticket-done with no head leaves ticket 03 built: its worktree is kept until it is integrated.
  event T7 ticket-done '{ticket: "03", commits: ["abc1234"]}'
  event T7 ticket-done '{ticket: "02", commits: ["abc1234"], head: "abc1234"}'
  sessions "$(session 22222222 T7-builder-02 busy working)" "$(session 33333333 T7-builder-03 busy working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-worktree-left: ticket 02 is done, but its worktree /w/02 is still open; next: team-close T7 --ticket 02"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | [.task, .kind, .session, .name]' <<<"$output")" '["T7","ticket-worktree-left",null,null]'
  # A stow after the ticket-done keeps it with the task's other worktrees.
  event T7 stowed '{machine: "home-pc", cause: "level", roles: ["builder"], worktrees: []}'
  run_bin -0 team-sweep
  # A worktree of ticket 02 added again after its ticket-done is not left until its ticket is done
  # again.
  event T7 worktree-added '{project: "proj", branch: "feat/T7-work--02", base: "feat/T7-work", base_sha: "0123456", worktree: "/w/02", ticket: "02"}'
  run_bin -0 team-sweep
  event T7 ticket-done '{ticket: "02", commits: ["abc1234"], head: "abc1234"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T7 ticket-worktree-left: ticket 02"
  # A park of its ticket standing (a room refusal of its brief) stands for it.
  event T7 paused '{reason: "no room for session:builder", cause: "room", role: "builder", brief: "brief-build-02"}'
  run_bin -0 team-sweep
  event T7 resumed '{id: "paused-1"}'
  run_bin -1 team-sweep
  event T7 worktree-returned '{project: "proj", worktree: "/w/02", ticket: "02"}'
  run_bin -0 team-sweep
  no_github
}

@test "T287: a room refusal of a ticket builder's relaunch parks only its ticket, so the builders beside it are still watched" {
  parallel_phase T7 02 03
  ticket_launch T7 02 22222222
  ticket_launch T7 03 33333333
  event T7 stowed '{machine: "home-pc", cause: "level", roles: ["builder"], worktrees: []}'
  # team-next --fill relaunches 02, and 03's relaunch is refused for room on its resume brief.
  ticket_launch T7 02 24242424 2026-10-22T02:20:00Z
  event T7 paused '{reason: "no room for session:builder", cause: "room", role: "builder", brief: "brief-resume-build-03"}'
  sessions "$(session 24242424 T7-builder-02 idle)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 silent: T7-builder-02 24242424 is idle with no ledger event since its launch at 2026-10-22T02:20:00Z; next: read claude logs 24242424, then send it one line or log what is known with team-log"
  # A later resume brief of the same ticket, -2 after its name, is that ticket's too.
  event T7 resumed '{id: "paused-1"}'
  event T7 paused '{reason: "no room for session:builder", cause: "room", role: "builder", brief: "brief-resume-build-03-2"}'
  run_bin -1 team-sweep
  assert_contains "$output" "T7 silent: T7-builder-02 24242424"
  # Ended only by a launch of ticket 03.
  ticket_launch T7 02 25252525 2026-10-22T02:30:00Z
  sessions "$(session 25252525 T7-builder-02 busy working)"
  run_bin -0 team-sweep
  ticket_launch T7 03 35353535 2026-10-22T02:40:00Z
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-gone: ticket 03: its builder T7-builder-03 35353535 is gone with the ticket not done; next: recover it (the recover-worker skill)"
  no_github
}

@test "T287: a stow where one ticket builder answered and another was stopped parks the task, with no no-worker" {
  parallel_phase T7 02 03
  ticket_launch T7 02 22222222
  ticket_launch T7 03 33333333
  # 02's builder answered STOW; 03's did not in time, and team-stow stopped it as it stood.
  event T7 paused '{reason: "stowed", cause: "stow", role: "builder", session: "22222222"}'
  event T7 stowed '{machine: "home-pc", cause: "level", roles: ["builder"], worktrees: []}'
  sessions
  run_bin -0 team-sweep
  assert_equal "$output" ""
  # Ticket 03 relaunched after the stow is no longer accounted for by it: gone again, it is named.
  ticket_launch T7 03 34343434 2026-10-22T02:20:00Z
  run_bin -1 team-sweep
  assert_equal "$output" "T7 ticket-gone: ticket 03: its builder T7-builder-03 34343434 is gone with the ticket not done; next: recover it (the recover-worker skill)"
  no_github
}

@test "T287: a ticket builder of a closed or unknown task is a stray, by its session's name" {
  parallel_phase T7 02
  ticket_launch T7 02 22222222
  event T7 closed '{archive: [], returned: [], kept: []}'
  sessions "$(session 22222222 T7-builder-02 idle)" "$(session 44444444 T44-builder-03 busy working)"
  run_bin -1 team-sweep
  assert_equal "$output" "T7 stray: T7-builder-02 22222222 is live but T7 is closed; next: read claude logs 22222222 for anything left to log, then stop it with claude stop 22222222
T44 stray: T44-builder-03 44444444 is live but T44 is not in the ledger; next: read claude logs 44444444 for anything left to log, then stop it with claude stop 44444444"
}

GIB=1073741824

# queue_room [<jq update>]: run_bin runs from a copy of bin/ whose team-capacity is the logging
# stub, so the sweep's plan and team queue's costs are fixed: a plan at full (90%) with 11.7 GiB of
# 16.9 GiB free, changed by the jq update given, and a builder needing 1.7 GiB; and the team home
# gets a tasks/.
queue_room() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  if [[ ! -e $CODE_CHECKOUT/bin ]]; then
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
    cp -R "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
    shared_make stub "$REPO_ROOT/tests/helpers/stub"
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
    stub_script team-capacity <<'SH'
case $1 in
  plan) print_file "$STUB_FIXTURES/plan.json" ;;
  costs) print_file "$STUB_FIXTURES/costs.json" ;;
  admit)
    # The task is the last argument; the fixture file refused holds those with no room, one a line.
    if [[ -e $STUB_FIXTURES/admit-broken ]]; then echo "team-capacity: capacity.json is broken" >&2; exit 1; fi
    # admit-timeout exits as a dry run that timeout ended, admit-slow takes 2 s before its answer,
    # and admit-hangs hangs, its pid in admit.pid, as hanging_activity's does.
    if [[ -e $STUB_FIXTURES/admit-timeout ]]; then exit 124; fi
    if [[ -e $STUB_FIXTURES/admit-slow ]]; then "$(command -pv sleep)" 2; fi
    if [[ -e $STUB_FIXTURES/admit-hangs ]]; then
      echo "$$" >"$STUB_FIXTURES/admit.pid.new"
      mv "$STUB_FIXTURES/admit.pid.new" "$STUB_FIXTURES/admit.pid"
      exec "$(command -pv sleep)" 900
    fi
    if grep -qx "${*: -1}" "$STUB_FIXTURES/refused" 2>/dev/null; then echo "no room for $4" >&2; exit 75; fi
    echo "room for $4" ;;
  *) exit 9 ;;
esac
SH
    jq -cn --argjson gib "$GIB" '{schema: "team-capacity-costs/1", costs: [
        {kind: "session:builder", estimate_bytes: (1.7 * $gib | round), source: "learned", samples: 7, range: null, says: "x"}]}' \
      >"$STUB_FIXTURES/costs.json"
  fi
  jq -cn --argjson gib "$GIB" '{schema: "team-capacity-plan/1", mode: "manual", level: "full", share: 0.9,
      budget: (16.9 * $gib | round), reserved: (5.2 * $gib | round), over: false, confirmed: false,
      stop_sessions: [], stop_stacks: [], stow: [], resume: [], launch: []} | '"${1:-.}" >"$STUB_FIXTURES/plan.json"
  mkdir -p "$TEAM_HOME/tasks"
}

# proposed <id> <project> <priority> <summary> [<team queue propose option>]...: <id> proposed,
# size S, and approved by the coordinator, its body "# <id>".
proposed() {
  printf '# %s\n' "$1" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$1" --project "$2" --priority "$3" --summary "$4" --size S \
    --body "$BATS_TEST_TMPDIR/body.md" "${@:5}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
}

# queued_ready <id> <priority> <summary> [<team queue propose option>]...: a proposal of proj.
queued_ready() {
  proposed "$1" proj "$2" "$3" "${@:4}"
}

ROOM="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"

@test "queue-ready: with room, the top ready proposal is named after every other finding, never one waiting, and none with no room" {
  queue_room
  opened T3
  launch T3 builder 4f2a9c1e
  queued_ready low 3 "the polish"
  queued_ready top 1 "the fix that matters most"
  queued_ready mid 2 "the approved work"
  # Priority 1 and first by name, but it waits for a date.
  queued_ready a-waits 1 "the work after a date" --after 2999-01-01
  local no_worker="T3 no-worker: no live session among its 1 launch (latest T3-builder 4f2a9c1e); next: read claude logs 4f2a9c1e for how it ended, then launch the next worker with team-worker or log what is known with team-log"
  local ready="queue: $ROOM: open top (proj, priority 1, S): the fix that matters most; next: team-open --queued top"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "$no_worker
$ready"
  # The queue reads the sweep's own plan, never one of its own.
  assert_equal "$(stub_calls team-capacity | jq -r '.[0]' | sort | uniq -c | awk '{print $2, $1}')" "costs 1
plan 1"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1]' <<<"$output")" "$(jq -cn --arg text "$ready" \
    '{task: null, kind: "queue-ready", session: null, name: null, next: "team-open --queued top", text: $text}')"
  # The watch prints it with the rest once they have stood for its baseline's time.
  looks '[]'
  TEAM_SWEEP_BASELINE_SECONDS=60 run_bin -0 team-sweep --wait
  assert_equal "$output" "$no_worker
$ready"
  # No room: no queue-ready.
  queue_room '.level = "none" | .share = 0 | .budget = 0'
  run_bin -1 team-sweep
  assert_equal "$output" "$no_worker"
  no_github
}

@test "a finding of the queue's check is printed as team queue list gives it, and work waiting on Daniel's approval never wakes the watch" {
  queue_room '.level = "none" | .share = 0 | .budget = 0'
  queued_ready a-waits 1 "the work after T3" --after "T3 merged"
  opened T3
  ledger_line '{ts: "2026-11-02T01:31:49Z", task: "T3", event: "closed", archive: [], returned: [], kept: []}'
  run_bin -0 team queue list --json
  local broken
  broken=$(jq -c '.findings[] | select(.kind == "wait-broken:T3")' <<<"$output")
  assert_contains "$broken" "T3 closed and its whole plan never merged; 1 proposal waits on it: a-waits"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | select(.kind == "wait-broken:T3")' <<<"$output")" "$broken"
  # With that wait gone, a proposal of work that only Daniel approves comes in at the second look.
  run_bin -0 team queue drop a-waits --reason "a test's"
  printf '%q queue propose asked --project proj --priority 1 --summary asked --size S --body %q >/dev/null\n' \
    "$CODE_CHECKOUT/bin/team" "$BATS_TEST_TMPDIR/body.md" >"$BATS_TEST_TMPDIR/at-look.1"
  LOOK_LIMIT=6 looks '[]'
  run_bin -99 --separate-stderr team-sweep --wait
  assert_equal "$output" ""
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.summary, .findings]' <<<"$output")" \
    '["nothing ready; 1 proposal waits on Daniel'"'"'s approval",[]]'
  no_github
}

@test "queue-ready: none while the cores are full, and the top ready proposal is named once the load is low" {
  # The real team-capacity, on a reading with memory free.
  mkdir -p "$TEAM_HOME/tasks"
  level_record minor
  capacity_reading 0 8
  queued_ready top 1 "the fix that matters most"
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin -0 team-sweep --json
  assert_equal "$output" "[]"
  echo '0 6.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map([.kind, .next])' <<<"$output")" '[["queue-ready","team-open --queued top"]]'
  assert_contains "$output" "queue: room for one more task at minor (30%): "
  no_github
}

@test "queue-ready: a proposal whose project's treehouse pool has no free tree is passed over, and none is named when every ready proposal's pool is full" {
  queue_room
  # th, beside proj, on a treehouse pool whose treehouse.toml caps it at one tree, held.
  printf '%s\n' '[th]' 'repo = "owner/th"' 'path = "projects/th"' 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    '[th.pool]' 'provider = "treehouse"' 'lease = "scripts/th-lease.sh"' 'return = "scripts/th-return.sh"' \
    'slots = ["pools/th/1/th"]' >>"$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/projects/th"
  printf 'max_trees = 1\n' >"$HOME/projects/th/treehouse.toml"
  stub_command treehouse
  jq -cn --arg path "$HOME/pools/th/1/th" '[{name: "1", path: $path, status: "leased", branch: "", lease_holder: "T9"}]' \
    >"$STUB_FIXTURES/treehouse.out"
  proposed top th 1 "the work on th"
  queued_ready next 2 "the work on proj"
  local full="th's pool is full (1 of 1 tree, none free)"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "queue: $ROOM; $full: open next (proj, priority 2, S): the work on proj; next: team-open --queued next"
  assert_equal "$(stub_calls treehouse)" '["status","--json"]'
  # With proj's proposal dropped, every ready proposal's pool is full: no finding.
  run_bin -0 team queue drop next --reason "a test's"
  run_bin -0 team-sweep --json
  assert_equal "$output" "[]"
  no_github
}

@test "queue and current-stale: an unranked proposal and a closed task's current items, after queue-ready, each with task null" {
  queue_room
  queued_ready top 2 "the approved work"
  queued_ready gone 3 "dropped later"
  queued_ready bad 2 "after one never proposed" --after never-was
  queued_ready worse 2 "after another never proposed" --after nor-this
  queued_ready worst 2 "after a dropped one" --after gone
  run_bin -0 team queue drop gone --reason "a test's"
  opened T7
  ledger_line '{ts: "2026-11-02T01:31:49Z", task: "T7", event: "closed", archive: [], returned: [], kept: []}'
  opened T8
  ledger_line '{ts: "2026-11-03T04:00:00Z", task: "T8", event: "closed", archive: [], returned: [], kept: []}'
  opened T9
  launch T9 builder 9c9c9c9c
  printf '%s\n' '# Current items' \
    '- next T7 open the follow-up once T7 merges | ledger 2026-11-01T07:08:11Z' \
    '- watch T9 its checks | ledger 2026-11-01T07:08:11Z' \
    '- owe T8 the report on T8 | ledger 2026-11-01T07:08:11Z' >"$TEAM_HOME/tasks/current.md"
  local seven eight problems
  seven=$(printf '%s' 'next T7 open the follow-up once T7 merges | ledger 2026-11-01T07:08:11Z' | sha256sum | cut -c1-6)
  eight=$(printf '%s' 'owe T8 the report on T8 | ledger 2026-11-01T07:08:11Z' | sha256sum | cut -c1-6)
  run_bin -1 team queue check
  problems=$(head -n 2 <<<"$output" | paste -sd ';' | sed 's/;/; /')
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '2,$p' <<<"$output")" "queue: $ROOM: open top (proj, priority 2, S): the approved work; next: team-open --queued top
queue: 3 problems in the queue: $problems; next: fix each proposal team queue check names
queue: the queue cannot see the wait on gone met: gone was dropped or expired; 1 proposal waits on it: worst; next: change the wait with team queue amend or team queue ready
current: 2 items name a closed task: $seven (T7, closed 2026-11-02), $eight (T8, closed 2026-11-03); next: team-current done <id> for each that is done, or add it again under an open task"
  assert_contains "$problems" "bad: after names never-was, which was never proposed"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1:][] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"queue-ready","session":null,"name":null,"next":"team-open --queued top"}
{"task":null,"kind":"queue","session":null,"name":null,"next":"fix each proposal team queue check names"}
{"task":null,"kind":"wait-broken:gone","session":null,"name":null,"next":"change the wait with team queue amend or team queue ready"}
{"task":null,"kind":"current-stale","session":null,"name":null,"next":"team-current done <id> for each that is done, or add it again under an open task"}'
  # One of each is said in the singular.
  run_bin -0 team queue drop worse --reason "a test's"
  run_bin -0 team queue drop worst --reason "a test's"
  printf '%s\n' '# Current items' '- next T7 open the follow-up once T7 merges | ledger 2026-11-01T07:08:11Z' \
    >"$TEAM_HOME/tasks/current.md"
  run_bin -1 team-sweep
  assert_contains "$output" "queue: 1 problem in the queue: bad: after names never-was, which was never proposed; next: "
  assert_contains "$output" "current: 1 item names a closed task: $seven (T7, closed 2026-11-02); next: "
  # With nothing queued wrong and no item of a closed task, neither.
  run_bin -0 team queue drop bad --reason "a test's"
  printf '%s\n' '# Current items' '- watch T9 its checks | ledger 2026-11-01T07:08:11Z' >"$TEAM_HOME/tasks/current.md"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map(.kind)' <<<"$output")" '["no-worker","queue-ready"]'
}

# admissions: each dry-run admission the stub team-capacity was asked for, as its arguments.
admissions() {
  stub_calls team-capacity | jq -r 'select(.[0] == "admit") | .[1:] | join(" ")'
}

@test "level: each waiting task that fits and nothing holds is dry-run admitted until one is, and only that one is named" {
  local entry='{task: ., roles: ["builder"], fits: true, hold: null}'
  queue_room "def entry: $entry;
    .resume = [(\"T1\", \"T2\" | entry + {stowed: \"2026-10-22T04:00:00Z\"})]
    | .launch = [(\"T3\" | entry + {fits: false}), (\"T4\" | entry + {hold: \"held\"}),
                 (\"T5\", \"T6\", \"T7\" | entry + {roles: [\"reviewer\", \"builder\"], refused: \"2026-10-22T04:40:00Z\"})]"
  printf '%s\n' T1 T2 T5 >"$STUB_FIXTURES/refused"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  # A launch names the one role it was admitted for: the other is named once that one launched.
  assert_equal "$output" "level: T6 has room again: launch its reviewer, refused for room at 2026-10-22T04:40:00Z"
  assert_equal "$(admissions)" "--dry-run --kind session:builder --task T1
--dry-run --kind session:builder --task T2
--dry-run --kind session:reviewer --task T5
--dry-run --kind session:reviewer --task T6"
  # A relaunch admitted is named with all its roles, since one launch ends its stow.
  : >"$STUB_CALLS/team-capacity.log"
  queue_room '.resume = [{task: "T1", stowed: "2026-10-22T04:00:00Z", roles: ["builder", "reviewer"], fits: true, hold: null}]'
  : >"$STUB_FIXTURES/refused"
  run_bin -1 team-sweep
  assert_equal "$output" "level: T1 fits again: relaunch its builder and reviewer"
  assert_equal "$(admissions)" "--dry-run --kind session:builder --task T1"
  # An admission that fails, not refuses, is the level finding naming its reason.
  : >"$STUB_FIXTURES/admit-broken"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$output$stderr" "level: team-capacity: capacity.json is broken: fix what team-capacity names"
  # So is one that times out.
  rm "$STUB_FIXTURES/admit-broken"
  : >"$STUB_FIXTURES/admit-timeout"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$output$stderr" "level: team-capacity admit --dry-run timed out after 20 s: fix what team-capacity names"
  no_github
}

@test "level: the dry runs of one look share one time bound, and reaching it is the level finding" {
  queue_room '.launch = [("T1", "T2", "T3") | {task: ., roles: ["reviewer"], fits: true, hold: null, refused: "2026-10-22T04:40:00Z"}]'
  printf '%s\n' T1 T2 T3 >"$STUB_FIXTURES/refused"
  : >"$STUB_FIXTURES/admit-slow"
  # Each refusal takes 2 s, within the bound alone, but not the three of them together.
  TEAM_SWEEP_ADMIT_SECONDS=3 run_bin -1 --separate-stderr team-sweep
  assert_equal "$output$stderr" "level: team-capacity admit --dry-run timed out after 3 s: fix what team-capacity names"
  assert_equal "$(admissions | grep -c 'task T3')" 0
}

@test "a team queue or team-current that fails is its one-line finding, and the sweep still finds the rest" {
  queue_room
  opened T3
  launch T3 builder 4f2a9c1e
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-current"
  # Neither runs when there is nothing for it to read: no proposal in the ledger, no current.md.
  run_bin -1 team-sweep
  assert_equal "$(sed -n '2,$p' <<<"$output")" ""
  assert_equal "$(stub_calls team-current)" ""
  queued_ready top 1 "the fix"
  printf '%s\n' '# Current items' >"$TEAM_HOME/tasks/current.md"
  # The code checkout's team queue list runs as queue.sh says, every other call as this checkout's
  # team does.
  rm "$CODE_CHECKOUT/bin/team"
  printf '#!/bin/sh\nif [ "$1 $2" = "queue list" ]; then . %q; fi\nexec %q "$@"\n' \
    "$BATS_TEST_TMPDIR/queue.sh" "$REPO_ROOT/bin/team" >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  cat >"$BATS_TEST_TMPDIR/queue.sh" <<SH
echo "team queue: something went first" >&2
echo "team queue: cannot read $HOME/queue" >&2
exit 2
SH
  stub_script team-current <<'SH'
echo "team-current: the ledger is not JSON" >&2
exit 2
SH
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '2,$p' <<<"$output")" "queue: team queue: cannot read ~/queue: fix what team queue names
current: team-current: the ledger is not JSON: fix what team-current names"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[1:][] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"queue","session":null,"name":null,"next":"fix what team queue names"}
{"task":null,"kind":"current","session":null,"name":null,"next":"fix what team-current names"}'
  # Exit 0 with no view, or a view of another shape, is a failure too; and a check that names
  # problems (exit 1) but no closed task is no finding, beside a due with none.
  printf 'echo "[]"\nexit 0\n' >"$BATS_TEST_TMPDIR/queue.sh"
  stub_script team-current <<'SH'
if [[ $1 == due ]]; then echo '{"schema":"team-current-due/1","items":[]}'; exit 0; fi
echo '{"schema":"team-current-check/1","problems":[{"line":2,"id":null,"item":"x","reasons":["bad"]}],"closed":[]}'
exit 1
SH
  run_bin -1 team-sweep
  assert_equal "$(sed -n '2,$p' <<<"$output")" "queue: team queue list printed no team-queue/2 view: fix what team queue names"
}

# T886: Linux refuses one argument over 128 KB, and a queue of 131,436 bytes made every sweep exit
# 126 on "jq: Argument list too long".
@test "a team queue view of over 256 KB does not stop the sweep: it ends 1 with the queue's finding, and with none of the queue's when the view has none" {
  queue_room
  opened T3
  launch T3 builder 4f2a9c1e
  queued_ready top 1 "the fix"
  printf '%s\n' '# Current items' >"$TEAM_HOME/tasks/current.md"
  rm "$CODE_CHECKOUT/bin/team"
  printf '#!/bin/sh\nif [ "$1 $2" = "queue list" ]; then . %q; fi\nexec %q "$@"\n' \
    "$BATS_TEST_TMPDIR/queue.sh" "$REPO_ROOT/bin/team" >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  head -c 300000 /dev/zero | tr '\0' x >"$BATS_TEST_TMPDIR/pad"
  jq -cn --rawfile pad "$BATS_TEST_TMPDIR/pad" '{schema: "team-queue/2", ready: [], waiting: [], opened: [], pad: $pad,
    findings: [{task: null, kind: "queue", session: null, name: null, next: "fix each proposal team queue check names",
      text: "queue: 1 problem in the queue: bad: after names never-was; next: fix each proposal team queue check names"}]}' \
    >"$BATS_TEST_TMPDIR/queue.json"
  [[ $(wc -c <"$BATS_TEST_TMPDIR/queue.json") -gt 262144 ]]
  printf 'cat %q\nexit 0\n' "$BATS_TEST_TMPDIR/queue.json" >"$BATS_TEST_TMPDIR/queue.sh"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '2,$p' <<<"$output")" "queue: 1 problem in the queue: bad: after names never-was; next: fix each proposal team queue check names"
  jq -c '.findings = []' "$BATS_TEST_TMPDIR/queue.json" >"$BATS_TEST_TMPDIR/queue2.json"
  printf 'cat %q\nexit 0\n' "$BATS_TEST_TMPDIR/queue2.json" >"$BATS_TEST_TMPDIR/queue.sh"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '2,$p' <<<"$output")" ""
}

# memory_room: queue_room, a team home with a memory/, and a code checkout whose team memory due
# runs as memory.sh says and team queue list as queue.sh says, when it is there, every other call
# as this checkout's team does.
memory_room() {
  queue_room
  mkdir -p "$TEAM_HOME/memory"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team"
  stub_script team <<SH
case "\$1 \${2:-}" in
  "memory due") . "$BATS_TEST_TMPDIR/memory.sh" ;;
  "queue list") [[ ! -e "$BATS_TEST_TMPDIR/queue.sh" ]] || . "$BATS_TEST_TMPDIR/queue.sh" ;;
esac
exec "$REPO_ROOT/bin/team" "\$@"
SH
}

# memory_view <project>...: team memory due prints a view holding one finding for each.
memory_view() {
  jq -cn '{schema: "team-memory-due/1", limits: {}, projects: [], findings: [$ARGS.positional[]
      | {task: null, kind: "memory-due", session: ., name: null, next: "run the memory-review skill",
         text: "memory review due for \(.): 6 due of 9 memories: run the memory-review skill"}]}' \
    --args "$@" >"$BATS_TEST_TMPDIR/memory.json"
  printf 'cat %q\nexit 0\n' "$BATS_TEST_TMPDIR/memory.json" >"$BATS_TEST_TMPDIR/memory.sh"
}

@test "a memory review that is due is a finding for each project, in team memory due's order" {
  memory_room
  memory_view proj
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "memory review due for proj: 6 due of 9 memories: run the memory-review skill"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"memory-due","session":"proj","name":null,"next":"run the memory-review skill"}'
  memory_view zed proj
  run_bin -1 team-sweep
  assert_equal "$output" \
    "memory review due for zed: 6 due of 9 memories: run the memory-review skill
memory review due for proj: 6 due of 9 memories: run the memory-review skill"
  memory_view
  run_bin -0 team-sweep
  assert_equal "$output" ""
}

@test "a team memory due that fails is one finding, after the queue's and before the current items'" {
  memory_room
  opened T3
  launch T3 builder 4f2a9c1e
  queued_ready top 1 "the fix"
  printf '%s\n' '# Current items' >"$TEAM_HOME/tasks/current.md"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-current"
  stub_script team-current <<'SH'
echo "team-current: the ledger is not JSON" >&2
exit 2
SH
  cat >"$BATS_TEST_TMPDIR/queue.sh" <<'SH'
echo "team queue: cannot read the queue" >&2
exit 2
SH
  cat >"$BATS_TEST_TMPDIR/memory.sh" <<'SH'
echo "team memory due: teamd did not answer" >&2
exit 75
SH
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '2,$p' <<<"$output")" \
    "queue: team queue: cannot read the queue: fix what team queue names
memory: team memory due: teamd did not answer: fix what team memory names
current: team-current: the ledger is not JSON: fix what team-current names"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | select(.kind == "memory") | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"memory","session":null,"name":null,"next":"fix what team memory names"}'
  printf 'echo %q\nexit 0\n' '{"schema":"team-queue/2","findings":[]}' >"$BATS_TEST_TMPDIR/memory.sh"
  run_bin -1 team-sweep
  assert_equal "$(sed -n '2,$p' <<<"$output")" \
    "queue: team queue: cannot read the queue: fix what team queue names
memory: team memory due printed no team-memory-due/1 view: fix what team memory names
current: team-current: the ledger is not JSON: fix what team-current names"
}

@test "a team memory due slower than its time bound is the memory finding, and the sweep still finds the rest" {
  memory_room
  opened T3
  launch T3 builder 4f2a9c1e
  queued_ready top 1 "the fix"
  cat >"$BATS_TEST_TMPDIR/queue.sh" <<'SH'
echo "team queue: cannot read the queue" >&2
exit 2
SH
  memory_view proj
  sed -i '1i sleep 6' "$BATS_TEST_TMPDIR/memory.sh"
  TEAM_SWEEP_MEMORY_SECONDS=1 run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_contains "${lines[0]}" "T3"
  assert_equal "$(sed -n '2,$p' <<<"$output")" \
    "queue: team queue: cannot read the queue: fix what team queue names
memory: team memory due timed out after 1 s: fix what team memory names"
}

@test "a memory/ that is a file is the memory finding, in team memory due's words" {
  memory_room
  rmdir "$TEAM_HOME/memory"
  : >"$TEAM_HOME/memory"
  cat >"$BATS_TEST_TMPDIR/memory.sh" <<'SH'
echo "team memory due: cannot read memory/: not a directory" >&2
exit 75
SH
  run_bin -1 team-sweep
  assert_equal "$output" \
    "memory: team memory due: cannot read memory/: not a directory: fix what team memory names"
}

@test "a team home with no memory/ runs no team memory due" {
  memory_room
  memory_view proj
  queued_ready top 1 "the fix"
  rmdir "$TEAM_HOME/memory"
  run_bin -1 team-sweep
  [[ $output != *memory* ]]
  # The stub is the team the sweep runs: it logged the queue's call.
  assert_equal "$(stub_calls team | grep -c '"queue","list"')" 1
  assert_equal "$(stub_calls team | grep -c '"memory"')" 0
}

@test "team-sweep --help names the memory-due finding" {
  run_bin -0 team-sweep --help
  assert_contains "$output" "memory-due"
  assert_contains "$output" "memory review due"
  assert_contains "$output" "run the memory-review skill"
}

@test "assistant-twin: each session named assistant but the one started first, after the coordinator-twin findings" {
  sessions "$(session 3169fcbd coordinator busy working)" "$(session 5e7b1c04 coordinator idle blocked)" \
    "$(session a5515700 assistant idle working 1762596000000)" \
    "$(jq -cn '{pid: 5151, cwd: "/home/x", kind: "interactive", startedAt: 1762682400000,
      sessionId: "c0ffee00-1111-4222-8333-444455556666", name: "assistant", status: "idle"}')" \
    "$(session 6e6e6e6e assistant idle "done" | jq -c 'del(.startedAt)')" \
    "$(session 12345678 T5-assistant-notes idle)"
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -1 team-sweep
  assert_equal "$(grep -v '^T5 stray' <<<"$output")" "coordinator-twin: coordinator 5e7b1c04 (background, blocked, started 2025-10-22T02:00:00Z) is a second session named coordinator on this machine; next: read claude logs 5e7b1c04 for anything left to log, then stop it with claude stop 5e7b1c04
assistant-twin: assistant c0ffee00 (interactive, idle, started 2025-11-09T10:00:00Z) is a second session named assistant on this machine, beside a5515700, started first; next: ask Daniel to end it, an interactive session, pid 5151
assistant-twin: assistant 6e6e6e6e (background, done, started at an unknown time) is a second session named assistant on this machine, beside a5515700, started first; next: read claude logs 6e6e6e6e for anything left to hand off, then stop it with claude stop 6e6e6e6e"
  CLAUDE_CODE_SESSION_ID=3169fcbd-1111-4222-8333-444455556666 run_bin -1 team-sweep --json
  assert_equal "$(jq -c 'map(select(.kind == "assistant-twin") | [.task, .kind, .session, .name])' <<<"$output")" \
    '[[null,"assistant-twin","c0ffee00","assistant"],[null,"assistant-twin","6e6e6e6e","assistant"]]'
  # One assistant beside the coordinator is no twin.
  sessions "$(session 3169fcbd coordinator busy working)" "$(session a5515700 assistant idle working)"
  run_bin -0 team-sweep
}

# Log a hand-off <id> of <kind> from <from> to <to>, sent <minutes> before the sweep's now
# (TEAM_SWEEP_NOW, which the sandbox pins, else the clock's), in assistant/handoffs.jsonl; with
# answered, answered a minute later.
handoff_sent() {
  mkdir -p "$TEAM_HOME/assistant"
  jq -cn --arg id "$1" --arg kind "$2" --arg from "$3" --arg to "$4" --argjson m "$5" --arg at "${TEAM_SWEEP_NOW:-}" \
    '{ts: (($at | if . == "" then now else fromdate end) - $m * 60 | floor | todate), id: $id, event: "sent", kind: $kind, from: $from, to: $to}' \
    >>"$TEAM_HOME/assistant/handoffs.jsonl"
  [[ ${6:-} != answered ]] ||
    jq -cn --arg id "$1" --argjson m "$5" --arg at "${TEAM_SWEEP_NOW:-}" \
      '{ts: (($at | if . == "" then now else fromdate end) - ($m - 1) * 60 | floor | todate), id: $id, event: "answered", by: "coordinator"}' \
      >>"$TEAM_HOME/assistant/handoffs.jsonl"
}

@test "current-stale: an until item on a task merged that closed with no merge is named by that task" {
  opened T8
  ledger_line '{ts: "2026-11-03T04:00:00Z", task: "T8", event: "closed", archive: [], returned: [], kept: []}'
  opened T9
  event T9 held '{reason: "OS update"}'
  local item='next T9 tell its builder to merge dev | ledger 2026-11-01T07:08:11Z | until task T8 merged | added 2026-11-01T07:08:11Z'
  mkdir -p "$TEAM_HOME/tasks"
  printf '%s\n' '# Current items' "- $item" >"$TEAM_HOME/tasks/current.md"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "current: 1 item names a closed task: $(printf '%s' "$item" | sha256sum | cut -c1-6) (T8, closed 2026-11-03); next: team-current done <id> for each that is done, or add it again under an open task"
  # Once T8 has a merged, the until item holds, and reconcile's to close.
  ledger_line '{ts: "2026-11-03T03:00:00Z", task: "T8", event: "merged", url: "https://github.com/owner/proj/pull/8"}'
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
}

@test "current-stale: an item whose own task closed and whose until task closed unmerged is one item, its id listed once per task" {
  opened T8
  ledger_line '{ts: "2026-11-03T04:00:00Z", task: "T8", event: "closed", archive: [], returned: [], kept: []}'
  opened T9
  ledger_line '{ts: "2026-11-04T04:00:00Z", task: "T9", event: "closed", archive: [], returned: [], kept: []}'
  local item='next T9 tell its builder to merge dev | ledger 2026-11-01T07:08:11Z | until task T8 merged | added 2026-11-01T07:08:11Z'
  local id
  id=$(printf '%s' "$item" | sha256sum | cut -c1-6)
  mkdir -p "$TEAM_HOME/tasks"
  printf '%s\n' '# Current items' "- $item" >"$TEAM_HOME/tasks/current.md"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "current: 1 item names a closed task: $id (T9, closed 2026-11-04), $id (T8, closed 2026-11-03); next: team-current done <id> for each that is done, or add it again under an open task"
}

@test "current-stale: an open owe of the coordinator's whose task closed is named as its items are" {
  opened T8
  ledger_line '{ts: "2026-11-03T04:00:00Z", task: "T8", event: "closed", archive: [], returned: [], kept: []}'
  local owe='owe T8 the report on it | ledger 2026-11-01T07:08:11Z | review 2026-11-18 | added 2026-11-15T09:00:00Z'
  mkdir -p "$TEAM_HOME/tasks"
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  run_bin -0 team owe import --list coordinator "- $owe"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "current: 1 item names a closed task: $(printf '%s' "$owe" | sha256sum | cut -c1-6) (T8, closed 2026-11-03); next: team-current done <id> for each that is done, or add it again under an open task"
}

@test "current-due and assistant-handoff: each due item of the coordinator's list and each hand-off to it waiting past 30 minutes, after current-stale" {
  local today past later legacy assistants
  # The sandbox's one now for the sweep's count of a hand-off's wait and for team-current's due
  # day, so 29 and 31 minutes and today hold however long the test takes and whatever the day.
  past="- ask - which login for the docs host | 1563000000000000046 | review 2026-11-13 | added 2026-11-10T12:00:00Z"
  later="- next - the spike report | 1563000000000000047 | review 2026-11-17 | added 2026-11-15T12:00:00Z"
  legacy="- watch T9 its checks | ledger 2026-11-01T07:08:11Z"
  today="- owe - the report | 1563000000000000048 | review 2026-11-15 | added 2026-11-12T12:00:00Z"
  mkdir -p "$TEAM_HOME/tasks" "$TEAM_HOME/assistant"
  printf '%s\n' '# Current items' "$past" "$later" "$today" "$legacy" >"$TEAM_HOME/tasks/current.md"
  # The assistant's due items are its Stop hook's, never the coordinator's sweep's.
  assistants="- owe - the assistant's | 1563000000000000049 | review 2026-11-14 | added 2026-11-12T12:00:00Z"
  printf '%s\n' '# Assistant items' "$assistants" >"$TEAM_HOME/assistant/current.md"
  handoff_sent H1 task assistant coordinator 45
  handoff_sent H2 decision assistant coordinator 29
  handoff_sent H3 note assistant coordinator 90 answered
  handoff_sent H4 walkthrough coordinator assistant 120
  handoff_sent H5 research assistant coordinator 31
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "current item $(printf '%s' "${past#- }" | sha256sum | cut -c1-6) is due for review since 2026-11-13: done it, or renew it with a reason
current item $(printf '%s' "${today#- }" | sha256sum | cut -c1-6) is due for review since 2026-11-15: done it, or renew it with a reason
hand-off H1 (task) from the assistant has waited 45 min: read it with team-assistant show H1, act, and answer it
hand-off H5 (research) from the assistant has waited 31 min: read it with team-assistant show H5, act, and answer it"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | del(.text)' <<<"$output")" \
    "{\"task\":null,\"kind\":\"current-due\",\"session\":\"$(printf '%s' "${past#- }" | sha256sum | cut -c1-6)\",\"name\":null,\"next\":\"done it, or renew it with a reason\"}
{\"task\":null,\"kind\":\"current-due\",\"session\":\"$(printf '%s' "${today#- }" | sha256sum | cut -c1-6)\",\"name\":null,\"next\":\"done it, or renew it with a reason\"}
{\"task\":null,\"kind\":\"assistant-handoff\",\"session\":\"H1\",\"name\":null,\"next\":\"read it with team-assistant show H1, act, and answer it\"}
{\"task\":null,\"kind\":\"assistant-handoff\",\"session\":\"H5\",\"name\":null,\"next\":\"read it with team-assistant show H5, act, and answer it\"}"
  # Once answered, a hand-off is no finding.
  jq -cn '{ts: "2026-11-15T12:00:00Z", id: "H1", event: "answered", by: "coordinator"}' >>"$TEAM_HOME/assistant/handoffs.jsonl"
  jq -cn '{ts: "2026-11-15T12:00:00Z", id: "H5", event: "answered", by: "coordinator"}' >>"$TEAM_HOME/assistant/handoffs.jsonl"
  printf '%s\n' '# Current items' "$later" >"$TEAM_HOME/tasks/current.md"
  run_bin -0 team-sweep
  # The wait is counted to TEAM_SWEEP_NOW: a minute on, the hand-off sent 29 minutes before has
  # waited 30, not past 30, and two on it has waited 31.
  TEAM_SWEEP_NOW=2026-11-15T12:01:00Z run_bin -0 team-sweep
  TEAM_SWEEP_NOW=2026-11-15T12:02:00Z run_bin -1 team-sweep
  assert_equal "$output" "hand-off H2 (decision) from the assistant has waited 31 min: read it with team-assistant show H2, act, and answer it"
  TEAM_SWEEP_NOW=noon run_bin -2 team-sweep
  assert_contains "$output" 'TEAM_SWEEP_NOW "noon" is not a UTC time as 2026-11-15T10:00:00Z'
}

@test "a team-assistant or team-current due that fails is its one-line finding, and current once when check fails too" {
  queue_room
  mkdir -p "$TEAM_HOME/tasks"
  printf '%s\n' '# Current items' >"$TEAM_HOME/tasks/current.md"
  handoff_sent H1 task assistant coordinator 45
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-assistant"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-current"
  stub_script team-assistant <<SH
echo "team-assistant: cannot read $HOME/handoffs" >&2
exit 1
SH
  # check passes; due fails.
  stub_script team-current <<'SH'
if [[ $1 == check ]]; then echo '{"schema":"team-current-check/1","problems":[],"closed":[]}'; exit 0; fi
echo "team-current: TEAM_CURRENT_NOW is bad" >&2
exit 2
SH
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "current: team-current: TEAM_CURRENT_NOW is bad: fix what team-current names
assistant-handoff: team-assistant: cannot read ~/handoffs: fix what team-assistant names"
  run_bin -1 team-sweep --json
  assert_equal "$(jq -c '.[] | del(.text)' <<<"$output")" \
    '{"task":null,"kind":"current","session":null,"name":null,"next":"fix what team-current names"}
{"task":null,"kind":"assistant-handoff","session":null,"name":null,"next":"fix what team-assistant names"}'
  assert_contains "$(stub_calls team-current)" '["due","--json","--list","coordinator"]'
  assert_contains "$(stub_calls team-assistant)" '["list","--open","--to","coordinator","--json"]'
  # Both team-current views failing is one current finding; a team-assistant that prints no list is
  # one.
  stub_script team-current <<<'echo "team-current: the ledger is not JSON" >&2; exit 2'
  stub_script team-assistant <<<'echo "{}"'
  run_bin -1 team-sweep
  assert_equal "$output" "current: team-current: the ledger is not JSON: fix what team-current names
assistant-handoff: team-assistant list printed no list: fix what team-assistant names"
  # team-assistant runs only while the hand-off log exists.
  rm "$TEAM_HOME/assistant/handoffs.jsonl"
  : >"$STUB_CALLS/team-assistant.log"
  run_bin -1 team-sweep
  assert_equal "$(stub_calls team-assistant)" ""
}

# A code checkout whose team-assistant hangs on its list, its pid in $STUB_FIXTURES/assistant.pid,
# so a look stands waiting on its hand-offs' view, every other file of the look made; the hand-off
# log is there, so the look starts that view. Before it hangs it makes a directory in its TMPDIR
# with no trap to remove it, as a script that TERM ends before its trap is set leaves its mktemp,
# and starts a writer, its pid in $STUB_FIXTURES/writer.pid, that makes a file in its TMPDIR
# later, as a script's own background read goes on once TERM has ended the script. The writer's
# sleep is started before either pid is there: one started after the look's end has listed the
# processes below its views would get no TERM and outlive the writer.
hanging_handoffs() {
  queue_room
  handoff_sent H1 task assistant coordinator 45
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-assistant"
  stub_script team-assistant <<'SH'
mktemp -d >/dev/null
("$(command -pv sleep)" 900 &
  echo "$BASHPID" >"$STUB_FIXTURES/writer.pid"
  wait "$!"
  : >"${TMPDIR:-/tmp}/late") &
tries=0
until [[ -s $STUB_FIXTURES/writer.pid ]] || ((++tries > 500)); do "$(command -pv sleep)" 0.02; done
echo "$$" >"$STUB_FIXTURES/assistant.pid.new"
mv "$STUB_FIXTURES/assistant.pid.new" "$STUB_FIXTURES/assistant.pid"
exec "$(command -pv sleep)" 900
SH
}

# A teamd whose session activity hangs, its pid in $STUB_FIXTURES/activity.pid, so a look stands
# waiting on its activity.
hanging_activity() {
  activity_teamd <<'EOF'
echo "$$" >"$STUB_FIXTURES/activity.pid.new"
mv "$STUB_FIXTURES/activity.pid.new" "$STUB_FIXTURES/activity.pid"
exec "$(command -pv sleep)" 900
EOF
}

# A team CLI whose project subcommand hangs, its pid in $STUB_FIXTURES/registry.pid, so a look
# stands waiting on its read of the registry.
hanging_registry() {
  stub_command stub-team
  stub_script stub-team <<SH
if [[ \${1:-} != project ]]; then exec "$TEAM_CLI" "\$@"; fi
echo "\$\$" >"\$STUB_FIXTURES/registry.pid.new"
mv "\$STUB_FIXTURES/registry.pid.new" "\$STUB_FIXTURES/registry.pid"
exec "$(command -pv sleep)" 900
SH
  export TEAM_CLI=$BATS_TEST_TMPDIR/stubs/stub-team
}

# hanging_registry, but its project subcommand takes a second to end once TERM reaches it, as a
# command that cleans up after itself does.
lingering_registry() {
  stub_command stub-team
  stub_script stub-team <<SH
if [[ \${1:-} != project ]]; then exec "$TEAM_CLI" "\$@"; fi
trap '"$(command -pv sleep)" 1; exit 143' TERM
"$(command -pv sleep)" 900 &
echo "\$\$" >"\$STUB_FIXTURES/registry.pid.new"
mv "\$STUB_FIXTURES/registry.pid.new" "\$STUB_FIXTURES/registry.pid"
wait "\$!"
SH
  export TEAM_CLI=$BATS_TEST_TMPDIR/stubs/stub-team
}

# sweep_ended_by_term <pid file> <args>...: run team-sweep <args> in the background until its look
# waits on the hanging command whose pid is in <pid file>, end it with TERM, and check it ended by
# the signal, that its end ended the hung command and the writer that command started
# ($STUB_FIXTURES/writer.pid, when there is one) too, so nothing of the run still writes, and that
# it left nothing under its TMPDIR. A SWEEP_UNDER array is the command team-sweep runs under, which
# TERM is then sent to. Each hanging command, and the writer, lives 15 minutes, past every wait
# here and past the 10 minutes tests/run gives a test by default, so only a signal ends one within
# them.
sweep_ended_by_term() {
  local pid_file=$1 sweep code=0 hung writer
  shift
  rm -f "$pid_file" "$STUB_FIXTURES/writer.pid"
  guard_sandbox
  ${SWEEP_UNDER[@]+"${SWEEP_UNDER[@]}"} "$CODE_CHECKOUT/bin/team-sweep" "$@" >"$BATS_TEST_TMPDIR/sweep.out" 2>&1 3>&- &
  sweep=$!
  if ! wait_for_condition 30 "team-sweep${*:+ $*} to start the command that writes ${pid_file##*/}" test -e "$pid_file"; then
    kill "$sweep" 2>/dev/null || true
    return 1
  fi
  kill -TERM "$sweep"
  wait "$sweep" || code=$?
  hung=$(cat "$pid_file")
  # The look waits for its views, not for a command whose parent, below a view, the same TERM ended
  # first: such a command answers kill -0 until it has exited and the process that took it on has
  # reaped it, so its end is waited for here.
  if ! wait_for_condition 5 "the command that wrote ${pid_file##*/} to end with team-sweep${*:+ $*}, ended by TERM" \
    ! kill -0 "$hung"; then
    kill "$hung" 2>/dev/null || true
    return 1
  fi
  if [[ -e $STUB_FIXTURES/writer.pid ]]; then
    writer=$(cat "$STUB_FIXTURES/writer.pid")
    # Nor does the look wait for the writer, whose end is waited for likewise.
    if ! wait_for_condition 30 "the writer below the hung command to end with team-sweep${*:+ $*}, ended by TERM" \
      ! kill -0 "$writer"; then
      kill "$writer" 2>/dev/null || true
      return 1
    fi
  fi
  assert_equal "$code" 143
  assert_equal "$(find "$TMPDIR" -mindepth 1)" ""
}

@test "a text look, a --json look and a --wait ended by TERM leave no file under their TMPDIR" {
  hanging_handoffs
  sweep_ended_by_term "$STUB_FIXTURES/assistant.pid"
  sweep_ended_by_term "$STUB_FIXTURES/assistant.pid" --json
  sweep_ended_by_term "$STUB_FIXTURES/assistant.pid" --wait
}

# The look's own reads, the activity and the registry's, run beside its views, so its end by TERM
# ends them as it does the views, before it removes the files they write.
@test "a look ended by TERM while teamd session activity reads the transcripts ends it and leaves no file under its TMPDIR, in each mode" {
  queue_room
  hanging_activity
  sweep_ended_by_term "$STUB_FIXTURES/activity.pid"
  sweep_ended_by_term "$STUB_FIXTURES/activity.pid" --json
  sweep_ended_by_term "$STUB_FIXTURES/activity.pid" --wait
}

@test "a look ended by TERM while it reads the registry ends the read and leaves no file under its TMPDIR, in each mode" {
  queue_room
  hanging_registry
  sweep_ended_by_term "$STUB_FIXTURES/registry.pid"
  sweep_ended_by_term "$STUB_FIXTURES/registry.pid" --json
  sweep_ended_by_term "$STUB_FIXTURES/registry.pid" --wait
}

# The look waits for its views, not for a command below one whose parent the same TERM ended first:
# the registry's read runs two command substitutions below its view.
@test "a look ended by TERM has not left its registry read running when the read takes a second to end after its TERM" {
  queue_room
  lingering_registry
  sweep_ended_by_term "$STUB_FIXTURES/registry.pid"
}

@test "a look ended by TERM while it dry-run admits a waiting task ends the admission and leaves no file under its TMPDIR, in each mode" {
  queue_room '.launch = [{task: "T5", refused: "2026-10-22T04:40:00Z", roles: ["reviewer"], fits: true, hold: null}]'
  : >"$STUB_FIXTURES/admit-hangs"
  sweep_ended_by_term "$STUB_FIXTURES/admit.pid"
  sweep_ended_by_term "$STUB_FIXTURES/admit.pid" --json
  sweep_ended_by_term "$STUB_FIXTURES/admit.pid" --wait
  # The heartbeat's TERM is timeout's, which reaches the sweep's whole process group, its view of
  # the dry runs too, but not the group of the timeout that bounds one of them.
  local SWEEP_UNDER=(timeout 60)
  sweep_ended_by_term "$STUB_FIXTURES/admit.pid" --json
}

# timeout, which the heartbeat runs a sweep under, sends its TERM twice, to its child and then to
# the child's group, so the second can reach a sweep that is ending. The ps the end lists the
# views' processes with sends it here.
@test "a second TERM while a look ends does not stop it removing its files" {
  queue_room
  hanging_activity
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command ps
  stub_script ps <<'SH'
if [[ "$*" == "-A -o pid=,ppid=" ]]; then
  # The end's ps runs in a process substitution of the sweep's main shell.
  sweep=$("$(command -pv ps)" -o ppid= -p "$PPID")
  kill -TERM "${sweep// /}"
  : >"$STUB_FIXTURES/second-term"
fi
exec "$(command -pv ps)" "$@"
SH
  sweep_ended_by_term "$STUB_FIXTURES/activity.pid"
  [[ -e $STUB_FIXTURES/second-term ]]
}

@test "a look that ends normally leaves no file under its TMPDIR, in each mode" {
  queue_room
  handoff_sent H1 task assistant coordinator 45
  opened T3
  launch T3 builder 4f2a9c1e
  sessions "$(session 4f2a9c1e T3-builder idle)"
  run_bin -1 --separate-stderr team-sweep
  assert_equal "$stderr" ""
  assert_equal "$output" "T3 silent: T3-builder 4f2a9c1e is idle with no ledger event since its launch at 2026-10-22T02:10:00Z; next: read claude logs 4f2a9c1e, then send it one line or log what is known with team-log
hand-off H1 (task) from the assistant has waited 45 min: read it with team-assistant show H1, act, and answer it"
  assert_equal "$(find "$TMPDIR" -mindepth 1)" ""
  run_bin -1 team-sweep --json
  assert_equal "$(jq -r '.[].kind' <<<"$output")" $'silent\nassistant-handoff'
  assert_equal "$(find "$TMPDIR" -mindepth 1)" ""
  # The watch ends on T3's no-worker, new at its second look, once it has stood three minutes.
  looks "[$(session 4f2a9c1e T3-builder busy working)]" '[]'
  run_bin -0 team-sweep --wait
  assert_contains "$output" "T3 no-worker: "
  assert_equal "$(find "$TMPDIR" -mindepth 1)" ""
}
