#!/usr/bin/env bats
# team-tokens: this machine's usage exported into the team home, one line per reply, no content;
# and the report over every machine's usage, joined to the ledger.

load helpers/common

# fixtures/team-tokens/projects/ is a ~/.claude/projects holding, with every string of message
# content, thinking, tool input and output, working directory and branch marked CONTENT-:
# - -home-dan-agent-team/aaaaaaaa-...: req_A1 (two lines, a thinking and a text block, across
#   midnight UTC, with cache_creation and thinking tokens), req_A2 (an older version's line, no
#   cache_creation, no thinking), a tool result, a <synthetic> error with no request id, and a
#   last line cut short;
# - its subagents/agent-abc123.jsonl: req_S1, two lines whose output grows from 5 to 120, no
#   cache_creation;
# - -home-dan-agent-team--claude-worktrees-1/bbbbbbbb-...: a copy of req_A1's second line (as a
#   fork carries it) and req_B1 on Sonnet 5.5, its cache write split between the lifetimes.
setup() {
  sandbox
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  usage=$TEAM_HOME/usage/home-pc
  scan=$HOME/.local/state/agent-team/usage-scan.json
  aaaa=aaaaaaaa-1111-4111-8111-111111111111
  bbbb=bbbbbbbb-2222-4222-8222-222222222222
}

# Each file under <dir> with its modification time and checksum, one per line, for a before and
# after: fingerprint <dir>...
fingerprint() {
  find "$@" -type f -printf '%p %T@ ' -exec md5sum {} \; | sort
}

# Append to the main fixture transcript an assistant reply, request <id>, at <ts>, with <output>
# tokens: add_reply <id> <ts> <output>
add_reply() {
  printf '{"type":"assistant","isSidechain":false,"message":{"id":"msg_%s","model":"claude-opus-5-5","content":[{"type":"text","text":"CONTENT-LATER"}],"usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":500,"output_tokens":%s}},"requestId":"%s","timestamp":"%s","sessionId":"%s"}\n' \
    "$1" "$3" "$1" "$2" "$aaaa" >>"$HOME/.claude/projects/-home-dan-agent-team/$aaaa.jsonl"
}

# The report's fixture, fixtures/team-tokens/report/: its ledger, and day files from two machines
# (no transcripts, so nothing is read live), every reply's $w chosen to add up by hand (Opus 5.5:
# $8 a million for a one-hour write, $5 a five-minute one, $0.20 a read, $20 an output):
# - home-pc, 2026-10-20: the coordinator c0 in the team home (~/agent-team-records, as this
#   machine's setting names it): 0.34, 0.14, a rebuild (150k of a 200k context written anew,
#   130 minutes on) of 1.23 and a compaction to 40k of 0.34, and its subagent's 0.14 (a five-minute
#   write); T1's planner p1 (0.5, 0.19), builder b1 (0.5, its subagent's 0.3), builder b2 (0.5,
#   0.12; its launch, a relaunch after a stow, names no machine), builder b3 (0.5), reviewer r1 on
#   Sonnet 5.5 (0.25, its launch naming the model sonnet) and reviewer r2 (0.5), whose pass after
#   r1's findings is a re-review; T0's
#   builder t0, a load-check session k0 and an unlaunched worktree's u0 (0.08 each); and
#   Daniel's own d0 on Haiku 5.5, a 200k input at its long-prompt price (0.105);
# - laptop, 2026-10-21: the coordinator c1 (0.34) and T2's builder l1 (0.5, then 0.12 at 15:30,
#   opening a fourth 5-hour block); T2's reviewer l2 was launched and has no replies.
# In all 21 replies, 6.855 $w, in 13 sessions; 17 ledger events from the first reply on.
report_fixture() {
  rm -r "${HOME:?}/.claude/projects"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/report/usage" "$TEAM_HOME/usage"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/report/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
  echo agent-team-records >"$HOME/.config/agent-team/home"
}

# The report fixture's day files with fixtures/team-tokens/report/ledger-toolkits.jsonl, a second
# ledger over the same sessions whose builder and reviewer launches carry toolkits, in T1
# (agent-team) and T2 (conventioner):
# - T2's builder t0 ([effect], 0.08) delivers ticket 01 and its reviewer k0 ([browser], 0.08)
#   writes findings, on 2026-10-20;
# - T1's builder u0 ([effect], 0.08) delivers nothing: b1 ([browser], 0.8), launched after it,
#   delivers ticket 01; b2 ([effect, browser, effect], no project, 0.62) ticket 02; b3 (no
#   toolkits field, 0.5) ticket 03; reviewers r1 ([browser], 0.25) findings and r2 ([], 0.5) a pass;
#   its planner p1 carries [browser] and is in neither list;
# - on 2026-10-21, T2's builder l1 ([effect], no project, 0.62) delivers ticket 02, and its
#   reviewer l2 ([browser]) has no replies and writes findings;
# - after the window's end (16:00): T2's ticket 03 (l1's) and T1's second pass (r2's).
toolkits_fixture() {
  report_fixture
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/report/ledger-toolkits.jsonl" "$TEAM_HOME/ledger.jsonl"
}

# The fixture's report as JSON, its window ending in its last block: report_json [<flag>...]
report_json() {
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z --json "$@"
  assert_equal "$stderr" ""
  json=$output
}

# jq -c <filter> over the last report_json: q <filter>
q() {
  jq -c "$1" <<<"$json"
}

# A launched builder's session, c2000000-..., that starts team-ci-wait in the background (its result
# at 10:00:05.500 announcing the id bgwatch01, as a string or as text blocks), calls <stopper> with
# {<argument>: <id>} at 10:01:05 (its result 0.5 s later), ends its turn at 10:01:10 and idles until
# the coordinator's message at 11:01:10: stopped_session <stopper> <argument> <id> [blocks
# [quoted]].
# With quoted, a foreground cat at 10:00:30 (its result 1 s later) reads the watch's output, whose
# text quotes the announcement again. Its time row's keys, one per line, are in $keys.
stopped_session() {
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  local session=c2000000-0000-4000-8000-000000000000
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"builder","session":"c2000000","worktree":"/home/dan/agent-team/.claude/worktrees/1","toolkits":[]}\n' >"$TEAM_HOME/ledger.jsonl"
  jq -nc --arg session "$session" --arg stopper "$1" --arg argument "$2" --arg id "$3" --arg form "${4:-string}" \
    --arg quoted "${5:-}" '
    "Command running in background with ID: bgwatch01. Output is being written to: /tmp/CONTENT-out" as $started
    | {type: "user", timestamp: "2026-10-20T10:00:00.000Z", sessionId: $session, message: {content: "CONTENT-brief"}},
    {type: "assistant", timestamp: "2026-10-20T10:00:05.000Z", sessionId: $session, requestId: "req_1",
     message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_watch", name: "Bash",
       input: {command: "team-ci-wait https://github.com/o/r/pull/1 CONTENT-sha", run_in_background: true}}]}},
    {type: "user", timestamp: "2026-10-20T10:00:05.500Z", sessionId: $session,
     message: {content: [{type: "tool_result", tool_use_id: "toolu_watch",
       content: (if $form == "blocks" then [{type: "text", text: $started}] else $started end)}]}},
    (select($quoted == "quoted")
     | {type: "assistant", timestamp: "2026-10-20T10:00:30.000Z", sessionId: $session, requestId: "req_q",
        message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_cat", name: "Bash",
          input: {command: "cat /tmp/CONTENT-out"}}]}},
       {type: "user", timestamp: "2026-10-20T10:00:31.000Z", sessionId: $session,
        message: {content: [{type: "tool_result", tool_use_id: "toolu_cat", content: "CONTENT-log: \($started)"}]}}),
    {type: "assistant", timestamp: "2026-10-20T10:01:05.000Z", sessionId: $session, requestId: "req_2",
     message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_stop", name: $stopper, input: {($argument): $id}}]}},
    {type: "user", timestamp: "2026-10-20T10:01:05.500Z", sessionId: $session,
     message: {content: [{type: "tool_result", tool_use_id: "toolu_stop", content: "CONTENT-stopped"}]}},
    {type: "assistant", timestamp: "2026-10-20T10:01:10.000Z", sessionId: $session, requestId: "req_3",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-held"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T10:01:10.000Z", sessionId: $session},
    {type: "user", timestamp: "2026-10-20T11:01:10.000Z", sessionId: $session,
     message: {content: "<cross-session-message from=\"coordinator\">CONTENT-resume</cross-session-message>"}},
    {type: "assistant", timestamp: "2026-10-20T11:01:15.000Z", sessionId: $session, requestId: "req_4",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-done"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T11:01:15.000Z", sessionId: $session}' >"$projects/$session.jsonl"
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
  keys=$(jq -r '.keys | to_entries[] | "\(.key): \(.value.seconds + 0) \(.value.calls) \(.value.longest + 0)"' <<<"$output")
}

# The export's chains: transcripts that grow between exports while TEAM_TOKENS_NOW moves. Each
# helper appends one line to the transcript <file>, a path under ~/.claude/projects.
chain_dir=-home-dan-agent-team--claude-worktrees-2

# One line of a transcript, its session the file's name: entry <file> <ts> <JSON to add>
entry() {
  local file=$HOME/.claude/projects/$1 session=${1##*/}
  mkdir -p "${file%/*}"
  jq -nc --arg ts "$2" --arg session "${session%.jsonl}" '{timestamp: $ts, sessionId: $session} + ($ARGS.positional[0] | fromjson)' --args "$3" >>"$file"
}

# A prompt, a turn's end, and a background call's final notification: ask <file> <ts> [<text>],
# turn_end <file> <ts>, notify <file> <ts> <call>
ask() { entry "$1" "$2" '{"type":"user","message":{"content":"'"${3:-go}"'"}}'; }
turn_end() { entry "$1" "$2" '{"type":"system","subtype":"turn_duration"}'; }
notify() { entry "$1" "$2" '{"type":"queue-operation","operation":"enqueue","content":"<task-notification><tool-use-id>'"$3"'</tool-use-id><status>completed</status></task-notification>"}'; }

# A reply's line: say <file> <ts> <request> <output> [<content block>] [<JSON to add>]
say() {
  entry "$1" "$2" "$(jq -nc --arg request "$3" --argjson output "$4" --argjson content "[${5:-}]" --argjson more "${6:-null}" \
    '{type: "assistant", requestId: $request, message: {model: "claude-opus-5-5", content: $content, usage: {input_tokens: 1, output_tokens: $output}}} * ($more // {})')"
}

# A call's block, in the background with a third word, and its result: call <id> <command>
# [background], returned <file> <ts> <id>
call() { jq -nc --arg id "$1" --arg command "$2" --arg where "${3:-}" '{type: "tool_use", id: $id, name: "Bash", input: {command: $command, run_in_background: ($where == "background")}}'; }
returned() { entry "$1" "$2" '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"'"$3"'","content":"done"}]}}'; }

# Launch the session <session> in the team home's ledger: launch_session <session>
launch_session() {
  printf '{"ts":"2026-11-14T00:00:00Z","task":"T1","event":"launch","role":"builder","session":"%s"}\n' "${1:0:8}" >>"$TEAM_HOME/ledger.jsonl"
}

# Hold usage/ to what an export with no scan state writes from the same transcripts into an empty
# team home, whose own state is then put away: same_as_no_state
same_as_no_state() {
  local clean=$BATS_TEST_TMPDIR/clean-$((clean_runs = ${clean_runs:-0} + 1))
  mkdir -p "$TEAM_HOME/usage" "$clean/usage"
  [[ ! -e $TEAM_HOME/ledger.jsonl ]] || cp "$TEAM_HOME/ledger.jsonl" "$clean/"
  mv "$scan" "$clean/scan"
  # shellcheck disable=SC2154 # each test that calls this sets transcripts, how many there are.
  TEAM_HOME=$clean run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read $transcripts of $transcripts transcripts"
  mv "$clean/scan" "$scan"
  run -0 diff -r "$clean/usage" "$TEAM_HOME/usage"
}

@test "--help prints the header" {
  run_bin -0 team-tokens --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-tokens")"
  assert_contains "$output" "Usage: team-tokens [--since <ISO>] [--until <ISO>] [--task T<n>] [--machine <name>] [--json]"
  assert_contains "$output" "team-tokens export [--through-now]"
  assert_contains "$output" "team-tokens time [--since <ISO>] [--until <ISO>]"
  assert_contains "$output" "time prints where each launched worker session's time went"
  assert_contains "$output" "usage/<machine>/time/"
  assert_contains "$output" "a rolling seven days; then the newest quota reading"
  assert_contains "$output" "schema team-tokens/1"
  assert_contains "$output" "coordinator turns"
  assert_contains "$output" "Daniel's waits"
}

@test "a malformed command line is exit 2" {
  for args in "export --nope" "export --through-now --through-now" "export now" "report" "--json --nope" "--since" \
    "time --json" "time --since" "time --task T1" "time --until 2026-10-20T00:00Z --until 2026-10-21T00:00Z"; do
    # shellcheck disable=SC2086 # each case is its words
    run_bin -2 --separate-stderr team-tokens $args
    assert_equal "$stderr" "team-tokens: usage: team-tokens [--since <ISO>] [--until <ISO>] [--task T<n>] [--machine <name>] [--json] | team-tokens export [--through-now] | team-tokens time [--since <ISO>] [--until <ISO>]"
  done
  run_bin -2 --separate-stderr team-tokens --since 2026-10-20
  assert_equal "$stderr" "team-tokens: --since must be a UTC time like 2026-10-22T01:00Z or 2026-10-22T01:00:00Z"
  run_bin -2 --separate-stderr team-tokens --until 2026-10-20T08:00:00.5Z
  assert_equal "$stderr" "team-tokens: --until must be a UTC time like 2026-10-22T01:00Z or 2026-10-22T01:00:00Z"
  run_bin -2 --separate-stderr team-tokens --task T0
  assert_equal "$stderr" "team-tokens: task must look like T<n>, got 'T0'"
  run_bin -2 --separate-stderr team-tokens --machine Home_PC
  assert_equal "$stderr" "team-tokens: --machine must be a machine's team name like home-pc, got 'Home_PC'"
  run_bin -2 --separate-stderr team-tokens --since 2026-10-21T00:00Z --until 2026-10-21T00:00:00Z
  assert_equal "$stderr" "team-tokens: --since must come before --until"
  run_bin -2 --separate-stderr team-tokens time --since 2026-10-20
  assert_equal "$stderr" "team-tokens: --since must be a UTC time like 2026-10-22T01:00Z or 2026-10-22T01:00:00Z"
  run_bin -2 --separate-stderr team-tokens time --since 2026-10-21T00:00Z --until 2026-10-20T00:00Z
  assert_equal "$stderr" "team-tokens: --since must come before --until"
}

@test "the export writes one line per reply, deduplicated by request id, in a file per UTC day" {
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-20.jsonl: 1 reply, 1 new
usage/home-pc/2026-10-21.jsonl: 3 replies, 3 new
read 3 of 3 transcripts; wrote 2 day files"
  assert_equal "$(ls "$usage")" "2026-10-20.jsonl
2026-10-21.jsonl"
  assert_equal "$(cat "$usage/2026-10-20.jsonl")" \
    '{"ts":"2026-10-20T23:59:59.500Z","machine":"home-pc","session":"'"$aaaa"'","project_dir":"-home-dan-agent-team","model":"claude-opus-5-5","request":"req_A1","input":3,"cache_write_1h":1000,"cache_write_5m":0,"cache_read":20000,"output":50,"thinking":7}'
  assert_equal "$(cat "$usage/2026-10-21.jsonl")" \
    '{"ts":"2026-10-21T00:00:10.000Z","machine":"home-pc","session":"'"$aaaa"'","project_dir":"-home-dan-agent-team","model":"claude-opus-5-5","request":"req_A2","input":1,"cache_write_1h":300,"cache_write_5m":0,"cache_read":21000,"output":40}
{"ts":"2026-10-21T01:00:00.000Z","machine":"home-pc","session":"'"$aaaa"'","agent":"abc123","project_dir":"-home-dan-agent-team","model":"claude-opus-5-5","request":"req_S1","input":2,"cache_write_1h":0,"cache_write_5m":2000,"cache_read":0,"output":120}
{"ts":"2026-10-21T10:00:00.000Z","machine":"home-pc","session":"'"$bbbb"'","project_dir":"-home-dan-agent-team--claude-worktrees-1","model":"claude-sonnet-5-5","request":"req_B1","input":5,"cache_write_1h":3000,"cache_write_5m":1000,"cache_read":8000,"output":90,"thinking":0}'
}

@test "no content reaches the export: every line has only the listed fields, and no fixture string" {
  run_bin -0 team-tokens export
  run grep -r CONTENT "$TEAM_HOME/usage" "$scan"
  assert_equal "$status" 1
  assert_equal "$(cat "$usage"/*.jsonl | jq -r 'keys_unsorted[]' | sort -u | paste -sd ' ')" \
    "agent cache_read cache_write_1h cache_write_5m input machine model output project_dir request session thinking ts"
  assert_equal "$(jq -s 'all(.[]; (to_entries | map(.value | type) | unique) - ["number", "string"] == [])' "$usage"/*.jsonl)" true
}

@test "the export keeps the name of a session named assistant on its replies, and no other name" {
  # The assistant's session in the team home's directory, as claude-assistant names it, and a
  # worker's under another name.
  local assistant=a5a5a5a5-5555-4555-8555-555555555555 dir=$HOME/.claude/projects/-home-dan-agent-team-records
  mkdir -p "$dir"
  {
    printf '{"type":"agent-name","agentName":"assistant","sessionId":"%s"}\n' "$assistant"
    grep req_A2 "$HOME/.claude/projects/-home-dan-agent-team/$aaaa.jsonl" | jq -c --arg s "$assistant" '.sessionId = $s | .requestId = "req_AS1"'
  } >"$dir/$assistant.jsonl"
  sed -i "1i {\"type\":\"agent-name\",\"agentName\":\"CONTENT-T1-builder\",\"sessionId\":\"$bbbb\"}" \
    "$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1/$bbbb.jsonl"
  run_bin -0 team-tokens export
  assert_equal "$(grep req_AS1 "$usage/2026-10-21.jsonl")" \
    '{"ts":"2026-10-21T00:00:10.000Z","machine":"home-pc","session":"'"$assistant"'","name":"assistant","project_dir":"-home-dan-agent-team-records","model":"claude-opus-5-5","request":"req_AS1","input":1,"cache_write_1h":300,"cache_write_5m":0,"cache_read":21000,"output":40}'
  assert_equal "$(cat "$usage"/*.jsonl | jq -c 'select(.name) | [.request, .name]')" '["req_AS1","assistant"]'
  run grep -r CONTENT "$TEAM_HOME/usage" "$scan"
  assert_equal "$status" 1
  # A line an older export wrote without the name gains it at the next full read, and nothing else.
  jq -c 'del(.name)' "$usage/2026-10-21.jsonl" >"$BATS_TEST_TMPDIR/day" && mv "$BATS_TEST_TMPDIR/day" "$usage/2026-10-21.jsonl"
  jq ".version = 4" "$scan" >"$BATS_TEST_TMPDIR/scan" && mv "$BATS_TEST_TMPDIR/scan" "$scan"
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-21.jsonl: 4 replies, 0 new
read 4 of 4 transcripts; wrote 1 day file"
  assert_equal "$(cat "$usage"/*.jsonl | jq -c 'select(.name) | [.request, .name]')" '["req_AS1","assistant"]'
}

@test "a rerun with nothing new changes no file, the scan state included" {
  run_bin -0 team-tokens export
  local before
  before=$(fingerprint "$TEAM_HOME" "$scan")
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 3 transcripts; no day file changed"
  assert_equal "$(fingerprint "$TEAM_HOME" "$scan")" "$before"
}

@test "it rereads only the transcripts whose size or modification time changed" {
  run_bin -0 team-tokens export
  local worker=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1/$bbbb.jsonl day20
  day20=$(fingerprint "$usage/2026-10-20.jsonl")
  # The worker's transcript, its output count changed in place with its size and time kept, is not
  # read again; the main one, which gained a reply, is.
  touch -r "$worker" "$BATS_TEST_TMPDIR/stamp"
  sed -i 's/"output_tokens":90/"output_tokens":99/' "$worker"
  touch -r "$BATS_TEST_TMPDIR/stamp" "$worker"
  add_reply req_A4 2026-10-21T12:00:00.000Z 7
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-21.jsonl: 4 replies, 1 new
read 1 of 3 transcripts; wrote 1 day file"
  assert_equal "$(jq -r '"\(.request) \(.output)"' "$usage/2026-10-21.jsonl")" "req_A2 40
req_S1 120
req_B1 90
req_A4 7"
  assert_equal "$(fingerprint "$usage/2026-10-20.jsonl")" "$day20"
}

@test "today is written only with --through-now, and a later export still finds its replies" {
  local today=${TEAM_TOKENS_NOW%T*}
  add_reply req_T1 "${today}T00:00:01.000Z" 11
  run_bin -0 team-tokens export
  assert_equal "${lines[2]}" "read 3 of 3 transcripts; wrote 2 day files; 1 transcript holds today's replies or time, left for a later export"
  [[ ! -e $usage/$today.jsonl ]]
  # Unchanged, the transcript holding today's reply is not read again until today is written.
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 3 transcripts; no day file changed; 1 transcript holds today's replies or time, left for a later export"
  run_bin -0 team-tokens export --through-now
  assert_equal "$output" "usage/home-pc/$today.jsonl: 1 reply, 1 new
read 1 of 3 transcripts; wrote 1 day file"
  assert_equal "$(jq -r .request "$usage/$today.jsonl")" req_T1
  # Today's file gains the replies made since.
  add_reply req_T2 "${today}T00:00:02.000Z" 12
  # A plain export between finds them left for later, and leaves today's file as it is.
  run_bin -0 team-tokens export
  assert_equal "$output" "read 1 of 3 transcripts; no day file changed; 1 transcript holds today's replies or time, left for a later export"
  assert_equal "$(jq -r .request "$usage/$today.jsonl")" req_T1
  run_bin -0 team-tokens export --through-now
  assert_equal "$(jq -r .request "$usage/$today.jsonl" | paste -sd ' ')" "req_T1 req_T2"
  run_bin -0 team-tokens export --through-now
  assert_equal "$output" "read 0 of 3 transcripts; no day file changed"
}

@test "a reply already in a day file keeps its line, and gains only what grew" {
  run_bin -0 team-tokens export
  # req_A2 copied, its output grown, into a new session's transcript under another directory.
  mkdir -p "$HOME/.claude/projects/-home-dan-other"
  grep req_A2 "$HOME/.claude/projects/-home-dan-agent-team/$aaaa.jsonl" |
    jq -c '.sessionId = "cccccccc" | .message.usage.output_tokens = 41' >"$HOME/.claude/projects/-home-dan-other/cccccccc.jsonl"
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-21.jsonl: 3 replies, 0 new
read 1 of 4 transcripts; wrote 1 day file"
  assert_equal "$(jq -c 'select(.request == "req_A2") | [.session, .project_dir, .output]' "$usage/2026-10-21.jsonl")" \
    "[\"$aaaa\",\"-home-dan-agent-team\",41]"
}

@test "an export into another team home reads every transcript again, and the first home's next export too" {
  run_bin -0 team-tokens export
  local other=$BATS_TEST_TMPDIR/other
  mkdir "$other"
  TEAM_HOME=$other run_bin -0 team-tokens export
  assert_equal "${lines[2]}" "read 3 of 3 transcripts; wrote 2 day files"
  assert_equal "$(cat "$other/usage/home-pc"/*.jsonl)" "$(cat "$usage"/*.jsonl)"
  add_reply req_A4 2026-10-21T12:00:00.000Z 7
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-21.jsonl: 4 replies, 1 new
read 3 of 3 transcripts; wrote 1 day file"
}

@test "a transcript whose entry in the scan state has another shape is read again, and its entry written right" {
  run_bin -0 team-tokens export
  local main=$HOME/.claude/projects/-home-dan-agent-team/$aaaa.jsonl before entry
  before=$(cat "$scan")
  for entry in null '"text"' '{}' '[]' '[1]' '["1", 2]' '[1, 2.5]' '[1, 2, "2026-11-14"]' \
    '[1, 2, 20261114, true]' '[1, 2, "today", true]' '[1, 2, "2026-11-14", "yes"]' '[1, 2, "2026-11-14", true, 3]'; do
    jq -c --arg main "$main" --argjson entry "$entry" '.files[$main] = $entry' <<<"$before" >"$scan"
    run_bin -0 team-tokens export
    assert_equal "$entry: $output" "$entry: read 1 of 3 transcripts; no day file changed"
    assert_equal "$entry: $(cat "$scan")" "$entry: $before"
  done
}

@test "a transcript Claude Code cleaned up leaves the scan state, and its days stay" {
  run_bin -0 team-tokens export
  rm "$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1/$bbbb.jsonl"
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 2 transcripts; no day file changed"
  assert_equal "$(jq -r '.files | keys[]' "$scan" | grep -c bbbbbbbb)" 0
  assert_equal "$(grep -c req_B1 "$usage/2026-10-21.jsonl")" 1
}

@test "with no transcripts it writes nothing" {
  rm -r "${HOME:?}/.claude/projects"
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 0 transcripts; no day file changed"
  [[ ! -e $TEAM_HOME/usage ]]
}

@test "a machine with no team name is refused" {
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 --separate-stderr team-tokens export
  assert_equal "$stderr" "team-tokens: this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine"
  echo Home_PC >"$HOME/.config/agent-team/machine"
  run_bin -1 --separate-stderr team-tokens export
  assert_contains "$stderr" "names 'Home_PC', not a lower-case kebab-case name like home-pc"
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 --separate-stderr team-tokens time
  assert_equal "$stderr" "team-tokens: this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine"
  [[ ! -e $TEAM_HOME/usage ]]
}

@test "with neither TEAM_HOME nor ~/.config/agent-team/home it refuses, never writing into its code checkout" {
  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/bin/lib"
  cp "$REPO_ROOT/bin/team-tokens" "$code/bin/"
  cp "$REPO_ROOT/bin/lib/prices.json" "$REPO_ROOT/bin/lib/command_text.py" "$code/bin/lib/"
  unset TEAM_HOME
  local verb
  for verb in export time ""; do
    run -1 --separate-stderr "$code/bin/team-tokens" ${verb:+"$verb"}
    assert_equal "$stderr" "team-tokens: neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  done
  [[ ! -e $code/usage && ! -e $code/bin/lib/__pycache__ ]]
  run -0 "$code/bin/team-tokens" --help
}

@test "every subcommand refuses Python older than 3.11, naming the fix" {
  local old='' candidate verb
  for candidate in /usr/bin/python3 python3.10 python3.9; do
    candidate=$(command -v "$candidate") || continue
    if "$candidate" -c 'import sys; sys.exit(sys.version_info >= (3, 11))' 2>/dev/null; then
      old=$candidate && break
    fi
  done
  [[ -n $old ]] || skip "no Python older than 3.11 here (macOS has 3.9 at /usr/bin/python3)"
  for verb in export time ""; do
    run -1 --separate-stderr "$old" -I "$REPO_ROOT/bin/team-tokens" ${verb:+"$verb"}
    assert_equal "$output" ""
    assert_contains "$stderr" "team-tokens: needs Python 3.11 or later, but runs under Python "
  done
  [[ ! -e $TEAM_HOME/usage ]]
}

@test "the prices file holds each model's five prices, the date read and the source" {
  local prices=$REPO_ROOT/bin/lib/prices.json
  assert_equal "$(jq -r '.source' "$prices")" "https://platform.claude.com/docs/en/about-claude/pricing"
  [[ $(jq -r '.read' "$prices") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]
  assert_equal "$(jq -r '.models | keys[]' "$prices" | paste -sd ' ')" \
    "<synthetic> claude-fable-5-1 claude-fable-5-2 claude-haiku-5-5 claude-opus-4-8 claude-opus-5 claude-opus-5-5 claude-opus-5-6 claude-sonnet-5-5 claude-sonnet-5-6"
  assert_equal "$(jq '[.models[] | ., (.above // empty) | del(.tokens, .above) | keys == ["cache_read", "cache_write_1h", "cache_write_5m", "input", "output"] and all(.[]; type == "number")] | all' "$prices")" true
  assert_equal "$(jq -c '.models["<synthetic>"] | [.[]] | unique' "$prices")" "[0]"
}

@test "the report weighs every machine's replies by token type, model and machine" {
  report_fixture
  report_json
  assert_equal "$(q '[.schema, .since, .until, .filters, .sources, .live, .ledger_events]')" \
    '["team-tokens/1","2026-10-20T08:00:00Z","2026-10-21T16:00:00Z",{"task":null,"machine":null},{"home-pc":"2026-10-20","laptop":"2026-10-21"},0,17]'
  assert_equal "$(q .totals)" '{"replies":21,"sessions":13,"tokens":1494000,"w":6.855}'
  assert_equal "$(q '.token_types[] | [.type, .tokens, .w]' | paste -sd ' ')" \
    '["input",200000,0.1] ["cache_write_1h",670000,5.16] ["cache_write_5m",60000,0.3] ["cache_read",500000,0.1] ["output",64000,1.195]'
  assert_equal "$(q '.models[] | [.model, .replies, .tokens, .w, .first, .last]' | paste -sd ' ')" \
    '["claude-haiku-5-5",1,202000,0.105,"2026-10-20","2026-10-20"] ["claude-opus-5-5",19,1237000,6.5,"2026-10-20","2026-10-21"] ["claude-sonnet-5-5",1,55000,0.25,"2026-10-20","2026-10-20"]'
  assert_equal "$(q '.machines[] | [.machine, .replies, .tokens, .w]' | paste -sd ' ')" \
    '["home-pc",18,1293000,5.895] ["laptop",3,201000,0.96]'
}

@test "the report classes each session by its launch or its directory, a subagent under its parent" {
  report_fixture
  report_json
  assert_equal "$(q '.roles[] | [.role, .sessions, .replies, .w, .subagent_w]' | paste -sd ' ')" \
    '["coordinator",2,6,2.53,0.14] ["planner",1,2,0.69,0] ["builder",4,7,2.54,0.3] ["reviewer",2,2,0.75,0] ["unlaunched",1,1,0.08,0] ["team-test",2,2,0.16,0] ["daniel",1,1,0.105,0]'
  assert_equal "$(q '.roles[0] | [.cache_write_1h, .cache_write_5m, .cache_read, .output]')" '[280000,20000,250000,7000]'
  assert_equal "$(q '.projects[] | [.project, .w]' | paste -sd ' ')" \
    '["agent-team",3.36] ["(coordinator)",2.53] ["conventioner",0.62] ["(none: team-test)",0.16] ["(none: daniel)",0.105] ["(none: unlaunched)",0.08]'
  assert_equal "$(q '.tasks[]' | paste -sd ' ')" \
    '{"task":"T1","project":"agent-team","tokens":545000,"w":3.36,"plan_w":0.69,"build_w":1.92,"review_w":0.75,"launches":{"home-pc":6},"merged":1,"tickets_done":1,"reviews":2,"closed":true} {"task":"T2","project":"conventioner","tokens":160000,"w":0.62,"plan_w":0,"build_w":0.62,"review_w":0,"launches":{"laptop":2},"merged":0,"tickets_done":1,"reviews":0,"closed":false}'
  assert_equal "$(q '.days[] | [.day, .w, .roles]' | paste -sd ' ')" \
    '["2026-10-20",5.895,{"coordinator":2.19,"assistant":0,"planner":0.69,"builder":1.92,"reviewer":0.75,"ops":0,"topic":0}] ["2026-10-21",0.96,{"coordinator":0.34,"assistant":0,"planner":0,"builder":0.62,"reviewer":0,"ops":0,"topic":0}]'
}

# Append to home-pc's day file of the report fixture a reply of 0.08 $w at 09:<minute>, request
# req_<request>, of <session> in <directory>, with <more> fields (JSON): usage_row <minute>
# <request> <session> <directory> <more>
usage_row() {
  jq -nc --arg ts "2026-10-20T09:$1:00.000Z" --arg request "req_$2" --arg session "$3" --arg dir "$4" --argjson more "$5" \
    '{ts: $ts, machine: "home-pc", session: $session, project_dir: $dir, model: "claude-opus-5-5", request: $request,
      input: 0, cache_write_1h: 10000, cache_write_5m: 0, cache_read: 0, output: 0} + $more' >>"$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
}

@test "a session named assistant is classed assistant, in the team home or not, after a launch and before its directory" {
  report_fixture
  local home_one=a5a5a5a5-0000-4000-8000-000000000000 other=a6a6a6a6-0000-4000-8000-000000000000
  # In the team home, where its directory alone would class it coordinator, with a subagent.
  usage_row 01 as_1 "$home_one" -home-dan-agent-team-records '{"name":"assistant"}'
  usage_row 02 as_2 "$home_one" -home-dan-agent-team-records '{"agent":"sub1","cache_write_1h":0,"cache_write_5m":16000}'
  # Anywhere else, where its directory would class it daniel.
  usage_row 03 as_3 "$other" -home-dan-elsewhere '{"name":"assistant"}'
  # A launched session keeps its launch's role, whatever it is named.
  sed -i '/"request":"req_b3_1"/s/"project_dir"/"name":"assistant","project_dir"/' "$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
  assert_equal "$(grep -c '"name":"assistant".*"request":"req_b3_1"' "$TEAM_HOME/usage/home-pc/2026-10-20.jsonl")" 1
  report_json
  assert_equal "$(q '.roles[] | [.role, .sessions, .replies, .w, .subagent_w]' | paste -sd ' ')" \
    '["coordinator",2,6,2.53,0.14] ["assistant",2,3,0.24,0.08] ["planner",1,2,0.69,0] ["builder",4,7,2.54,0.3] ["reviewer",2,2,0.75,0] ["unlaunched",1,1,0.08,0] ["team-test",2,2,0.16,0] ["daniel",1,1,0.105,0]'
  assert_equal "$(q '.projects[] | select(.project | test("assistant")) | [.project, .w]')" '["(none: assistant)",0.24]'
  assert_equal "$(q '.days[0] | [.day, .roles]')" \
    '["2026-10-20",{"coordinator":2.19,"assistant":0.24,"planner":0.69,"builder":1.92,"reviewer":0.75,"ops":0,"topic":0}]'
  assert_equal "$(q '.sessions[] | select(.role == "assistant") | [.sessions, .max_replies, .max_context]')" '[2,1,10000]'
  assert_equal "$(q '.rebuilds.roles[] | select(.role == "assistant") | [.rebuilds, .role_w, .compactions]')" '[0,0.16,0]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| assistant | 2 | 3 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | 0.24 | 3.4% | 33.3% |"
  assert_contains "$output" "| Day | Tokens (M) | \$w | Coordinator | Assistant | Planner | Builder | Reviewer | Ops | Topic |"
}

@test "a topic session is classed topic by its launch, a worker role of its own in the roles, days and sessions" {
  report_fixture
  local topic=e5e5e5e5-0000-4000-8000-000000000000
  printf '{"ts":"2026-10-20T08:30:00Z","task":"T3","event":"launch","role":"topic","session":"e5e5e5e5","worktree":"/home/dan/agent-team/.claude/worktrees/3","toolkits":[]}\n' >>"$TEAM_HOME/ledger.jsonl"
  usage_row 01 tp_1 "$topic" -home-dan-agent-team--claude-worktrees-3 '{}'
  usage_row 02 tp_2 "$topic" -home-dan-agent-team--claude-worktrees-3 '{}'
  report_json
  assert_equal "$(q '.roles[] | select(.role == "topic") | [.sessions, .replies, .w]')" '[1,2,0.16]'
  assert_equal "$(q '.days[0].roles.topic')" 0.16
  assert_equal "$(q '.sessions[] | select(.role == "topic") | [.sessions, .max_replies]')" '[1,2]'
  assert_equal "$(q '.outcomes.sessions[] | select(.role == "topic") | [.sessions, .w]')" '[1,0.16]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| Day | Tokens (M) | \$w | Coordinator | Assistant | Planner | Builder | Reviewer | Ops | Topic |"
}

@test "the report gives each role's sessions, starting context, context buckets and cache rebuilds" {
  report_fixture
  report_json
  assert_equal "$(q '.sessions[]' | paste -sd ' ')" \
    '{"role":"coordinator","sessions":2,"median_replies":2.5,"p90_replies":4,"max_replies":4,"median_w":1.195,"mean_w":1.195,"p90_w":2.05,"started":2,"median_start_context":40000,"median_context":40000,"p90_context":210000,"max_context":210000} {"role":"planner","sessions":1,"median_replies":2,"p90_replies":2,"max_replies":2,"median_w":0.69,"mean_w":0.69,"p90_w":0.69,"started":1,"median_start_context":50000,"median_context":55000,"p90_context":60000,"max_context":60000} {"role":"builder","sessions":4,"median_replies":1.5,"p90_replies":2,"max_replies":2,"median_w":0.56,"mean_w":0.56,"p90_w":0.62,"started":4,"median_start_context":50000,"median_context":50000,"p90_context":100000,"max_context":100000} {"role":"reviewer","sessions":2,"median_replies":1,"p90_replies":1,"max_replies":1,"median_w":0.375,"mean_w":0.375,"p90_w":0.5,"started":2,"median_start_context":50000,"median_context":50000,"p90_context":50000,"max_context":50000}'
  assert_equal "$(q '.context[] | [.from, .to, .replies, .w]' | paste -sd ' ')" \
    '[0,50000,6,1.26] [50000,100000,8,3.44] [100000,200000,2,0.24] [200000,400000,3,1.475]'
  assert_equal "$(q '.rebuilds')" \
    '{"roles":[{"role":"coordinator","rebuilds":1,"extra_w":1.17,"role_w":2.39,"compactions":1},{"role":"planner","rebuilds":0,"extra_w":0,"role_w":0.69,"compactions":0},{"role":"builder","rebuilds":0,"extra_w":0,"role_w":2.24,"compactions":0},{"role":"reviewer","rebuilds":0,"extra_w":0,"role_w":0.75,"compactions":0}],"gap_minutes":{"count":1,"median":130,"over_hour":1,"five_to_sixty":0}}'
}

# A report of its own for the long sessions, in the day file of home-pc on 2026-10-20, each reply on
# Opus 5.5 ($8 a million for a one-hour write, $0.20 a read, $20 an output):
# - T5's builder a5 peaks at 300k: a 100k reply (0.82), then one of 300k (0.236), past 250k; its
#   subagent's 400k reply (0.1) is no main conversation's, so it counts in neither;
# - T5's builder b5 peaks at 100k (0.82), and T5 has two tickets done;
# - T6's reviewer c6 has one reply of 260k (0.15).
long_fixture() {
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  jq -nc '
    {ts: "2026-10-20T07:00:00Z", task: "T5", event: "opened", project: "agent-team"},
    {ts: "2026-10-20T07:00:01Z", task: "T6", event: "opened", project: "conventioner"},
    ({ts: "2026-10-20T07:01:00Z", event: "launch", worktree: "/home/dan/agent-team/.claude/worktrees/1", toolkits: [],
      machine: "home-pc"} | (.task = "T5" | .role = "builder" | .session = "a5a5a5a5"),
     (.task = "T5" | .role = "builder" | .session = "b5b5b5b5"), (.task = "T6" | .role = "reviewer" | .session = "c6c6c6c6")),
    {ts: "2026-10-20T09:00:00Z", task: "T5", event: "ticket-done", ticket: "01", commits: ["1111111"]},
    {ts: "2026-10-20T10:00:00Z", task: "T5", event: "ticket-done", ticket: "02", commits: ["2222222"]}' >"$TEAM_HOME/ledger.jsonl"
  jq -nc '
    def reply($ts; $s; $req; $w1h; $read):
      {ts: $ts, machine: "home-pc", session: "\($s)-0000-4000-8000-000000000000", project_dir: "-home-dan-agent-team--claude-worktrees-1",
       model: "claude-opus-5-5", request: $req, input: 0, cache_write_1h: $w1h, cache_write_5m: 0, cache_read: $read, output: 1000};
    reply("2026-10-20T08:00:00.000Z"; "a5a5a5a5"; "req_a5_1"; 100000; 0),
    (reply("2026-10-20T08:05:00.000Z"; "a5a5a5a5"; "req_a5_s"; 0; 400000) | .agent = "agent-x"),
    reply("2026-10-20T08:10:00.000Z"; "a5a5a5a5"; "req_a5_2"; 20000; 280000),
    reply("2026-10-20T08:20:00.000Z"; "b5b5b5b5"; "req_b5_1"; 100000; 0),
    reply("2026-10-20T08:30:00.000Z"; "c6c6c6c6"; "req_c6_1"; 10000; 250000)' >"$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
}

@test "the report gives each worker role's sessions past the context mark, and each task's" {
  long_fixture
  report_json
  assert_equal "$(q '.long_sessions.threshold')" 250000
  assert_equal "$(q '.long_sessions.roles[]' | paste -sd ' ')" \
    '{"role":"builder","sessions":2,"long":1,"w":1.056,"role_w":1.876,"past_w":0.236} {"role":"reviewer","sessions":1,"long":1,"w":0.15,"role_w":0.15,"past_w":0.15}'
  assert_equal "$(q '.long_sessions.tasks[]' | paste -sd ' ')" \
    '{"task":"T5","project":"agent-team","role":"builder","sessions":1,"w":1.056,"past_w":0.236,"max_context":300000,"tickets_done":2} {"task":"T6","project":"conventioner","role":"reviewer","sessions":1,"w":0.15,"past_w":0.15,"max_context":260000,"tickets_done":0}'
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" $'\n'"## Long sessions"$'\n'
  assert_contains "$output" "| builder | 1 | 2 | 1.1 | 56.3% | 0.24 |"
  assert_contains "$output" "| T5 | agent-team | builder | 1 | 1.1 | 0.24 | 300k | 2 |"
  assert_contains "$output" "| T6 | conventioner | reviewer | 1 | 0.15 | 0.15 | 260k | 0 |"
  # --task keeps that task's rows alone.
  report_json --task T6
  assert_equal "$(q '[.long_sessions.roles[].role, .long_sessions.tasks[].task]')" '["reviewer","T6"]'
}

@test "the long sessions table shows the top 15 tasks by \$w, and says how many more there are" {
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  # Seventeen tasks, T1 to T17, each a builder of one 300k reply whose $w grows with its number.
  jq -nc 'range(1; 18) as $n
    | {ts: "2026-10-20T07:00:00Z", task: "T\($n)", event: "launch", role: "builder", session: "\($n + 10000000)",
       worktree: "/home/dan/agent-team/.claude/worktrees/1", toolkits: [], machine: "home-pc"}' >"$TEAM_HOME/ledger.jsonl"
  jq -nc 'range(1; 18) as $n
    | {ts: "2026-10-20T08:00:00.000Z", machine: "home-pc", session: "\($n + 10000000)-0000-4000-8000-000000000000",
       project_dir: "-home-dan-agent-team--claude-worktrees-1", model: "claude-opus-5-5", request: "req_\($n)", input: 0,
       cache_write_1h: 0, cache_write_5m: 0, cache_read: 300000, output: ($n * 1000)}' >"$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
  report_json
  assert_equal "$(q '[.long_sessions.tasks | length, .[0].task, .[-1].task]')" '[17,"T17","T1"]'
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| T3 | (unknown) | builder |"
  [[ $output != *"| T2 | (unknown) | builder |"* ]]
  assert_contains "$output" "The 15 of 17 rows with the most \$w; --json gives every one."
}

# The long sessions' threshold is bin/lib/context-mark's: under another, the long sessions table
# names that one.
@test "the long sessions threshold is bin/lib/context-mark's" {
  long_fixture
  context_mark_is tokens=300000
  report_json
  # a5's largest context is 300k and c6's 260k: neither passes 300k.
  assert_equal "$(q '[.long_sessions.threshold, .long_sessions.tasks]')" '[300000,[]]'
  assert_equal "$(q '.long_sessions.roles[] | [.role, .long, .past_w]' | paste -sd ' ')" '["builder",0,0] ["reviewer",0,0]'
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "whose largest context passed 300k,"
  context_mark_is tokens=299000
  report_json
  assert_equal "$(q '[.long_sessions.threshold, [.long_sessions.tasks[] | [.task, .past_w]]]')" '[299000,[["T5",0.236]]]'
}

@test "a malformed context mark fails the report, and neither export nor time" {
  context_mark_is tokens=250000
  local mark=$CODE_CHECKOUT/bin/lib/context-mark bad
  for bad in tokens=250 tokens=250500 tokens=99000 tokens=0250000 tokens=1000000000 tokens=abc "tokens=250000 " window=250000 \
    $'tokens=250000\r' $'tokens=250000\ntokens=250000' $'tokens=250000\nother=1' '' unreadable missing; do
    echo "mark: $bad"
    case $bad in
      missing) rm -f "$mark" ;;
      unreadable) context_mark_is tokens=250000 && chmod 000 "$mark" ;;
      *) context_mark_is "$bad" ;;
    esac
    run_bin -1 --separate-stderr team-tokens --json
    assert_equal "$stderr" "team-tokens: $(context_mark_refusal)"
    assert_equal "$output" ""
  done
  run_bin -1 --separate-stderr team-tokens
  assert_equal "$stderr" "team-tokens: $(context_mark_refusal)"
  run_bin -0 team-tokens export
  assert_contains "$output" "wrote 2 day files"
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
}

# One reply of <session>'s main conversation on home-pc's day file at 2026-10-20T<time>, request
# req_<request>, reading <read> tokens of cache on Opus 5.5 ($0.20 a million) and writing no output:
# $w is read * 0.2 / 1e6. With <agent>, a subagent's; on <model> when given:
# compact_row <time> <request> <session> <read> [<agent> [<model>]]
compact_row() {
  jq -nc --arg ts "2026-10-20T$1.000Z" --arg request "req_$2" --arg session "$3-0000-4000-8000-000000000000" \
    --argjson read "$4" --arg agent "${5:-}" --arg model "${6:-claude-opus-5-5}" \
    '{ts: $ts, machine: "home-pc", session: $session, project_dir: "-home-dan-agent-team--claude-worktrees-1",
      model: $model, request: $request, input: 0, cache_write_1h: 0, cache_write_5m: 0, cache_read: $read, output: 0}
     + (if $agent == "" then {} else {agent: $agent} end)' >>"$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
}

# The compaction a transcript records at 2026-10-20T<time>, as the export carries it on the reply of
# compact_row's <request>: add_compaction <request> <time> <pre-tokens>
add_compaction() {
  local day=$TEAM_HOME/usage/home-pc/2026-10-20.jsonl
  jq -c --arg request "req_$1" --arg at "2026-10-20T$2.000Z" --argjson before "$3" \
    'if .request == $request then .compacted[.session][$at] = $before else . end' "$day" >"$day.new"
  mv "$day.new" "$day"
}

# A ledger line of 2026-10-20, its other fields a JSON object's: ledger_row <time> <task> <event>
# [<more>]
ledger_row() {
  local more=${4:-}
  jq -nc --arg ts "2026-10-20T$1Z" --arg task "$2" --arg event "$3" --argjson more "${more:-null}" \
    '{ts: $ts, task: $task, event: $event} + $more' >>"$TEAM_HOME/ledger.jsonl"
}

# A launch of <role>: launch_row <time> <task> <role> <session> [<more>]
launch_row() {
  local more=${5:-}
  ledger_row "$1" "$2" launch "$(jq -nc --arg role "$3" --arg session "$4" --argjson more "${more:-null}" \
    '{role: $role, session: $session, worktree: "/home/dan/agent-team/.claude/worktrees/1", toolkits: [], machine: "home-pc"} + $more')"
}

# One reply of <session>'s main conversation as its transcript writes it, at 2026-10-20T<time>,
# request <request>, reading <read> tokens of cache on Opus 5.5: reply_line <session> <time>
# <request> <read>
reply_line() {
  jq -nc --arg s "$1-0000-4000-8000-000000000000" --arg ts "2026-10-20T$2.000Z" --arg request "$3" \
    --argjson read "$4" \
    '{type: "assistant", isSidechain: false, sessionId: $s, requestId: $request, timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {input_tokens: 0, cache_read_input_tokens: $read, output_tokens: 0}}}'
}

# <session>'s transcript in the folder <dir>: a reply, a compaction at 88,500 tokens and a reply:
# builder_transcript <session> <dir>
builder_transcript() {
  mkdir -p "$2"
  {
    reply_line "$1" 08:00:00 req_live_1 88000
    compaction_record "$1" 08:01:00 88500
    reply_line "$1" 08:02:00 req_live_2 48000
  } >"$2/$1-0000-4000-8000-000000000000.jsonl"
}

@test "a builder's compaction at about 88k is counted, by the transcript's own compaction record" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  builder_transcript a7a7a7a7 "$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | [.session, .compactions, .max_before, .replies_after]]')" \
    '[["a7a7a7a7",1,88500,1]]'
  assert_equal "$(q '[.rebuilds.roles[] | [.role, .compactions]]')" '[["builder",1]]'
  # The export carries the record, so the count outlives the transcript.
  run_bin -0 team-tokens export
  rm -r "${HOME:?}/.claude/projects"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | [.session, .compactions, .max_before, .replies_after]]')" \
    '[["a7a7a7a7",1,88500,1]]'
}

# A compaction's record as a line of <session>'s transcript, a subagent's with <agent>:
# compaction_record <session> <time> <pre-tokens> [<agent>]
compaction_record() {
  jq -nc --arg s "$1-0000-4000-8000-000000000000" --arg ts "2026-10-20T$2.000Z" --argjson before "$3" \
    --arg agent "${4:-}" \
    '{type: "system", subtype: "compact_boundary", isSidechain: ($agent != ""), sessionId: $s, timestamp: $ts,
      compactMetadata: {trigger: "auto", preTokens: $before}} + (if $agent == "" then {} else {agentId: $agent} end)'
}

@test "a compaction recorded after its reply was exported joins that reply's day file, two with no reply between both count, and a subagent's is not kept" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  local transcript=$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl
  builder_transcript a7a7a7a7 "$dir"
  run_bin -0 team-tokens export
  # The session then compacts twice and ends, and its subagent, which replied once, compacted too.
  {
    compaction_record a7a7a7a7 08:03:00 87000
    compaction_record a7a7a7a7 08:04:00 86000
  } >>"$transcript"
  mkdir -p "$dir/a7a7a7a7-0000-4000-8000-000000000000/subagents"
  {
    jq -nc '{type: "assistant", isSidechain: true, agentId: "x1", sessionId: "a7a7a7a7-0000-4000-8000-000000000000",
      requestId: "req_sub_1", timestamp: "2026-10-20T08:00:30.000Z",
      message: {model: "claude-opus-5-5", usage: {input_tokens: 0, cache_read_input_tokens: 99000, output_tokens: 0}}}'
    compaction_record a7a7a7a7 08:00:45 99000 x1
  } >"$dir/a7a7a7a7-0000-4000-8000-000000000000/subagents/agent-x1.jsonl"
  local expected='[["a7a7a7a7",3,88500,1]]'
  local got='[.builder_compactions.sessions[] | [.session, .compactions, .max_before, .replies_after]]'
  # Live, before the next export, and then from the day files alone.
  report_json
  assert_equal "$(q "$got")" "$expected"
  run_bin -0 team-tokens export
  rm -r "${HOME:?}/.claude/projects"
  report_json
  assert_equal "$(q "$got")" "$expected"
  run -0 jq -sc '[.[] | select(.compacted) | [.request, [.compacted[][]]]] | sort' "$TEAM_HOME"/usage/*/2026-10-20.jsonl
  assert_equal "$output" '[["req_live_1",[88500]],["req_live_2",[87000,86000]]]'
}

@test "a compaction is counted by its record's time: with no reply of its session in the window, and before the first reply of all" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  mkdir -p "$dir"
  {
    compaction_record a7a7a7a7 07:59:00 90000
    reply_line a7a7a7a7 08:00:00 req_live_1 88000
    compaction_record a7a7a7a7 08:10:00 110000
  } >"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | .compactions]')" '[2]'
  report_json --since 2026-10-20T08:05Z
  assert_equal "$(q '[.builder_compactions.sessions[] | [.task, .session, .compactions, .max_before, .replies_after]]')" \
    '[["T5","a7a7a7a7",1,110000,0]]'
  assert_equal "$(q '[.rebuilds.roles[] | [.role, .compactions]]')" '[["builder",1]]'
  report_json --since 2026-10-20T08:05Z --task T6
  assert_equal "$(q '.builder_compactions.sessions')" '[]'
  report_json --until 2026-10-20T08:05Z
  assert_equal "$(q '[.builder_compactions.sessions[] | [.compactions, .max_before]]')" '[[1,90000]]'
  report_json --machine work-mac
  assert_equal "$(q '.builder_compactions.sessions')" '[]'
}

@test "a forked session's compaction is its own, not that of the session whose reply it copied" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  launch_row 07:02:00 T5 builder b8b8b8b8 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  mkdir -p "$dir"
  reply_line a7a7a7a7 08:00:00 req_live_1 88000 >"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  {
    reply_line b8b8b8b8 08:00:00 req_live_1 88000
    compaction_record b8b8b8b8 09:00:00 90000
    reply_line b8b8b8b8 09:01:00 req_live_2 48000
  } >"$dir/b8b8b8b8-0000-4000-8000-000000000000.jsonl"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | [.session, .compactions]]')" '[["b8b8b8b8",1]]'
}

@test "a compaction a fork copies counts once, for the session that compacted" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  launch_row 07:02:00 T5 builder b8b8b8b8 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  builder_transcript a7a7a7a7 "$dir"
  builder_transcript b8b8b8b8 "$dir"
  reply_line b8b8b8b8 09:00:00 req_live_3 48000 >>"$dir/b8b8b8b8-0000-4000-8000-000000000000.jsonl"
  local got='[.builder_compactions.sessions[] | [.session, .compactions]]'
  report_json
  assert_equal "$(q "$got")" '[["a7a7a7a7",1]]'
  run_bin -0 team-tokens export
  rm -r "${HOME:?}/.claude/projects"
  report_json
  assert_equal "$(q "$got")" '[["a7a7a7a7",1]]'
}

@test "a forked session with no reply of its own yet still counts its compaction" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  launch_row 07:02:00 T5 builder b8b8b8b8 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  mkdir -p "$dir"
  reply_line a7a7a7a7 08:00:00 req_live_1 88000 >"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  {
    reply_line b8b8b8b8 08:00:00 req_live_1 88000
    compaction_record b8b8b8b8 09:00:00 90000
  } >"$dir/b8b8b8b8-0000-4000-8000-000000000000.jsonl"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | [.task, .session, .compactions]]')" '[["T5","b8b8b8b8",1]]'
}

@test "a compaction two unlaunched sessions name counts for the one with replies of its own" {
  rm -r "${HOME:?}/.claude/projects"
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees
  mkdir -p "$projects-1" "$projects-2"
  {
    printf '{"type":"agent-name","agentName":"assistant","sessionId":"b8b8b8b8-0000-4000-8000-000000000000"}\n'
    reply_line b8b8b8b8 08:00:00 req_live_1 88000
    compaction_record b8b8b8b8 08:01:00 88500
  } >"$projects-1/b8b8b8b8-0000-4000-8000-000000000000.jsonl"
  # The fork holds copies alone, under its own name, which sorts before the original's.
  {
    reply_line a7a7a7a7 08:00:00 req_live_1 88000
    compaction_record a7a7a7a7 08:01:00 88500
  } >"$projects-2/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  report_json
  assert_equal "$(q '[.rebuilds.roles[] | [.role, .compactions]]')" '[["assistant",1]]'
}

@test "a subagent's compaction right after a reply copied from its parent is no main conversation's" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  mkdir -p "$dir/a7a7a7a7-0000-4000-8000-000000000000/subagents"
  reply_line a7a7a7a7 08:00:00 req_live_1 88000 >"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  {
    reply_line a7a7a7a7 08:00:00 req_live_1 88000 | jq -c '.isSidechain = true | .agentId = "x1"'
    compaction_record a7a7a7a7 08:05:00 99000 x1
  } >"$dir/a7a7a7a7-0000-4000-8000-000000000000/subagents/agent-x1.jsonl"
  report_json
  assert_equal "$(q '.builder_compactions.sessions')" '[]'
  run_bin -0 team-tokens export
  rm -r "${HOME:?}/.claude/projects"
  report_json
  assert_equal "$(q '.builder_compactions.sessions')" '[]'
}

@test "a compaction record with no time is passed over, and one with no token count counts with 0" {
  rm -r "${HOME:?}/.claude/projects"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a7a7a7a7 '{"autocompact":"120k"}'
  local dir=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  builder_transcript a7a7a7a7 "$dir"
  compaction_record a7a7a7a7 08:03:00 87000 |
    jq -c 'del(.compactMetadata)' >>"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  compaction_record a7a7a7a7 08:04:00 99000 |
    jq -c 'del(.timestamp)' >>"$dir/a7a7a7a7-0000-4000-8000-000000000000.jsonl"
  report_json
  assert_equal "$(q '[.builder_compactions.sessions[] | [.compactions, .max_before]]')" '[[2,88500]]'
}

# A report of its own for the builder compactions, on 2026-10-20 from 08:00, each reply's $w its
# cache read's ($0.20 a million):
# - T5's builder a5, launched on a brief with the 250k window: 120k, 215k, 40k, 60k, one
#   compaction at 08:20 from 215k, then two replies (0.008, 0.012: 0.02 $w); its subagent's own
#   compaction, from 400k, is no main conversation's. After 08:20 the ledger says it asked a
#   question (not shown), paused for a stow, was blocked and finished; at 08:20 itself it was
#   blocked and before it done (neither shown); another session's done at 08:25 (not shown).
#   Claude Code's own error reply at 08:15, with no usage, is between 215k and 40k;
# - T5's builder b5, no brief and no window logged: 150k, 70k (a compaction between them, at
#   09:05), 140k, 60k (a second, from 140k), then 200k and 90k (a third, from 200k): its first at
#   09:05 starts the count, so five replies after, 0.112 $w; no event after;
# - T6's builder c6: 300k, an error reply with no usage, then 400k, past the mark with no drop:
#   long, not compacted;
# - T6's builder d6: 90k then 20k and 150k then 75k, drops its transcript records no compaction at:
#   none counted;
# - T6's reviewer e6, which compacts: not a builder's;
# - T0's builder f0, the load check's, which compacts: team-test's.
compaction_fixture() {
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  : >"$TEAM_HOME/ledger.jsonl"
  ledger_row 07:00:00 T5 opened '{"project":"agent-team"}'
  launch_row 07:01:00 T5 builder a5a5a5a5 '{"brief":"brief-build-01","autocompact":"250k"}'
  launch_row 07:02:00 T5 builder b5b5b5b5
  launch_row 07:03:00 T6 builder c6c6c6c6 '{"autocompact":"250k"}'
  launch_row 07:04:00 T6 builder d6d6d6d6 '{"autocompact":"250k"}'
  launch_row 07:05:00 T6 reviewer e6e6e6e6
  launch_row 07:06:00 T0 builder f0f0f0f0 '{"autocompact":"250k"}'
  compact_row 08:00:00 a5_1 a5a5a5a5 120000
  compact_row 08:10:00 a5_2 a5a5a5a5 215000
  compact_row 08:12:00 a5_s1 a5a5a5a5 400000 agent-x
  compact_row 08:13:00 a5_s2 a5a5a5a5 10000 agent-x
  compact_row 08:15:30 a5_e a5a5a5a5 0 "" "<synthetic>"
  compact_row 08:20:30 a5_3 a5a5a5a5 40000
  compact_row 08:30:00 a5_4 a5a5a5a5 60000
  compact_row 09:00:00 b5_1 b5b5b5b5 150000
  compact_row 09:10:00 b5_2 b5b5b5b5 70000
  compact_row 09:20:00 b5_3 b5b5b5b5 140000
  compact_row 09:30:00 b5_4 b5b5b5b5 60000
  compact_row 09:40:00 b5_5 b5b5b5b5 200000
  compact_row 09:50:00 b5_6 b5b5b5b5 90000
  compact_row 09:00:00 c6_1 c6c6c6c6 300000
  compact_row 09:05:00 c6_e c6c6c6c6 0 "" "<synthetic>"
  compact_row 09:10:00 c6_2 c6c6c6c6 400000
  compact_row 09:00:00 d6_1 d6d6d6d6 90000
  compact_row 09:10:00 d6_2 d6d6d6d6 20000
  compact_row 09:20:00 d6_3 d6d6d6d6 150000
  compact_row 09:30:00 d6_4 d6d6d6d6 75000
  compact_row 09:00:00 e6_1 e6e6e6e6 200000
  compact_row 09:10:00 e6_2 e6e6e6e6 20000
  compact_row 09:00:00 f0_1 f0f0f0f0 200000
  compact_row 09:10:00 f0_2 f0f0f0f0 20000
  add_compaction a5_2 08:20:00 215000
  add_compaction a5_s1 08:12:30 400000
  add_compaction b5_1 09:05:00 150000
  add_compaction b5_3 09:25:00 140000
  add_compaction b5_5 09:45:00 200000
  add_compaction e6_1 09:05:00 200000
  add_compaction f0_1 09:05:00 200000
  ledger_row 08:15:00 T5 'done' '{"role":"builder","session":"a5a5a5a5"}'
  ledger_row 08:20:00 T5 blocked '{"role":"builder","session":"a5a5a5a5","reason":"at the compaction"}'
  ledger_row 08:22:00 T5 question '{"role":"builder","session":"a5a5a5a5","text":"which?"}'
  ledger_row 08:23:00 T5 paused '{"role":"builder","session":"a5a5a5a5","reason":"stowed","cause":"stow"}'
  ledger_row 08:25:00 T6 'done' '{"role":"builder","session":"c6c6c6c6"}'
  ledger_row 08:40:00 T5 blocked '{"role":"builder","session":"a5a5a5a5","reason":"no network","cause":"worker"}'
  ledger_row 08:50:00 T5 'done' '{"role":"builder","session":"a5a5a5a5"}'
}

@test "the report names each builder session that compacted, with what came after its first compaction" {
  compaction_fixture
  report_json
  assert_equal "$(q '.builder_compactions.sessions[]' | paste -sd ' ')" \
    '{"task":"T5","session":"b5b5b5b5","brief":null,"autocompact":"default","compactions":3,"max_before":200000,"replies_after":5,"w_after":0.112,"after":[]} {"task":"T5","session":"a5a5a5a5","brief":"brief-build-01","autocompact":"250k","compactions":1,"max_before":215000,"replies_after":2,"w_after":0.02,"after":[{"event":"paused","cause":"stow"},{"event":"blocked"},{"event":"done"}]}'
  # The cache rebuilds table counts the same compactions: a5's one and b5's three, and e6's.
  assert_equal "$(q '[.rebuilds.roles[] | [.role, .compactions]]')" '[["builder",4],["reviewer",1]]'
  # c6 grew past the mark with no drop: long, not compacted.
  assert_equal "$(q '[.long_sessions.tasks[] | select(.role == "builder") | [.task, .max_context]]')" '[["T6",400000]]'
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" $'\n'"## Builder compactions"$'\n'
  section=${output#*$'\n'"## Builder compactions"$'\n'}
  section=${section%%$'\n'"## Cache rebuilds"$'\n'*}
  assert_contains "$section" "| Task | Session | Brief | Window | Compactions | Largest before | Replies after | \$w after | Events after |"
  assert_contains "$section" "| T5 | b5b5b5b5 | none | default | 3 | 200k | 5 | 0.11 | none yet |"
  assert_contains "$section" "| T5 | a5a5a5a5 | brief-build-01 | 250k | 1 | 215k | 2 | 0.02 | paused (stow), blocked, done |"
  [[ $section == *b5b5b5b5*a5a5a5a5* ]]
  [[ $section != *d6d6d6d6* && $section != *e6e6e6e6* && $section != *f0f0f0f0* && $section != *" more"* ]]
  # --until stops the events with the replies, and --task keeps that task's sessions.
  run_bin -0 team-tokens --until 2026-10-20T08:30Z --json
  assert_equal "$(jq -c '[.builder_compactions.sessions[] | [.session, .replies_after, [.after[].event]]]' <<<"$output")" \
    '[["a5a5a5a5",2,["paused"]]]'
  report_json --task T6
  assert_equal "$(q '.builder_compactions.sessions')" '[]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z --task T6
  assert_contains "$output" "## Builder compactions"$'\n\n'"No builder session compacted in the window."
  run_bin -0 team-tokens --help
  assert_contains "$output" "builder compactions"
  assert_contains "$output" "builder_compactions {sessions"
}

@test "the builder compactions table shows the top 15 sessions by \$w after the first, and says how many more" {
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  : >"$TEAM_HOME/ledger.jsonl"
  # Seventeen builders, T1 to T17, each compacting once from 200k, the $w after growing with its
  # number; T18, T19 and a second builder of T17 tie with T17's, which the task and then the session
  # order. The later a task, the earlier its first builder's replies, and T17's second builder
  # replies before all, so the ties' order is not the order of the replies.
  local n minute
  for n in {1..19}; do
    minute=$((59 - n))
    launch_row 07:00:00 "T$n" builder "$((n + 10000000))"
    compact_row "08:$minute:00" "${n}_1" "$((n + 10000000))" 200000
    add_compaction "${n}_1" "08:$minute:30" 200000
    compact_row "09:$minute:00" "${n}_2" "$((n + 10000000))" "$(((n < 18 ? n : 17) * 1000))"
  done
  launch_row 07:00:00 T17 builder 20000017
  compact_row 08:00:00 second_1 20000017 200000
  add_compaction second_1 08:30:00 200000
  compact_row 09:00:00 second_2 20000017 17000
  report_json
  assert_equal "$(q '.builder_compactions.sessions | [length, (map(.session) | .[0:5]), .[-1].task]')" \
    '[20,["10000017","20000017","10000018","10000019","10000016"],"T1"]'
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z
  section=${output#*$'\n'"## Builder compactions"$'\n'}
  section=${section%%$'\n'"## Cache rebuilds"$'\n'*}
  assert_contains "$section" "| T6 | 10000006 |"
  [[ $section != *"| T5 | 10000005 |"* ]]
  assert_contains "$section" "and 5 more; --json gives every one."
}

@test "the report gives cost per outcome, relaunches and re-reviews from the ledger" {
  report_fixture
  report_json
  assert_equal "$(q '.outcomes | del(.reviewer_models, .builder_models, .builder_toolkits, .reviewer_toolkits, .language_servers, .language_servers_note)')" \
    '{"sessions":[{"role":"planner","sessions":1,"w":0.69,"median_w":0.69,"mean_w":0.69,"p90_w":0.69},{"role":"builder","sessions":4,"w":2.54,"median_w":0.62,"mean_w":0.635,"p90_w":0.8},{"role":"reviewer","sessions":2,"w":0.75,"median_w":0.375,"mean_w":0.375,"p90_w":0.5}],"counts":{"merged":1,"tickets_done":2,"reviews":2,"pass":1,"findings":1,"launches":9},"complete_tasks":{"count":1,"merged":1,"tickets_done":1,"reviews":2,"without_ticket_done":{"count":0,"worker_w":0,"builder_w":0}},"measures":{"worker_w_per_merge":3.36,"worker_w_per_ticket":3.36,"builder_w_per_ticket":1.92,"reviewer_w_per_review":0.375,"coordinator_w_per_merge":2.53,"coordinator_w_per_launch":0.281111}}'
  assert_equal "$(q '.relaunches')" \
    '{"reasons":[{"reason":"stow or handoff","count":1,"with_replies":1,"warmup_w":0.62,"median_w":0.62}],"all":1,"warmup_w":0.62}'
  assert_equal "$(q '.rereviews')" '{"count":1,"complete":1,"w":1,"median_w":1,"mean_w":1}'
}

@test "\$w per ticket done is over the tasks that logged one, the others' \$w and number apart" {
  report_fixture
  # T3 is a fix of one commit: its builder opens a PR and logs no ticket-done.
  launch_row 09:20:00 T3 builder f3f3f3f3
  ledger_row 09:40:00 T3 pr '{"url":"https://github.com/o/r/pull/2","head":"5555555"}'
  usage_row 30 f3_1 f3f3f3f3-0000-4000-8000-000000000000 -home-dan-agent-team--claude-worktrees-1 '{"cache_write_1h":50000}'
  report_json
  # T1's worker $w (3.36, its builders' 1.92) over its ticket; T3's 0.40 apart. Per merge stays
  # over both.
  assert_equal "$(q '.outcomes | [.measures.worker_w_per_ticket, .measures.builder_w_per_ticket, .measures.worker_w_per_merge, .complete_tasks.without_ticket_done]')" \
    '[3.36,1.92,3.76,{"count":1,"worker_w":0.4,"builder_w":0.4}]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| Worker \$w per ticket done, over the tasks that logged one | 3.4 |"
  assert_contains "$output" "| Builder \$w per ticket done, over the tasks that logged one | 1.9 |"
  assert_contains "$output" "| Tasks with no ticket done in the window, in neither per-ticket figure | 1 task: worker \$w 0.40, builder \$w 0.40 |"
  # From after T1's ticket was done, no complete task logged one (T2 did, but has a launch with no
  # replies): T1 is left out too.
  report_json --since 2026-10-20T11:05Z
  assert_equal "$(q '.outcomes | [.measures.worker_w_per_ticket, .measures.builder_w_per_ticket, .complete_tasks.without_ticket_done]')" \
    '[null,null,{"count":1,"worker_w":1.25,"builder_w":0.5}]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z --since 2026-10-20T11:05Z
  assert_contains "$output" "| Worker \$w per ticket done, over the tasks that logged one | - |"
  assert_contains "$output" "| Tasks with no ticket done in the window, in neither per-ticket figure | 1 task: worker \$w 1.2, builder \$w 0.50 |"
}

@test "the report gives each reviewer launch model's reviews and \$w per review, a launch with no model on the default" {
  report_fixture
  report_json
  # r1 (sonnet) wrote T1's findings; r2 (no model) its pass; l2 (no model) no reply and no review.
  assert_equal "$(q '.outcomes.reviewer_models[]' | paste -sd ' ')" \
    '{"model":"default","launches":2,"with_replies":1,"reviews":1,"findings":0,"w":0.5,"w_per_review":0.5,"reply_models":{"claude-opus-5-5":0.5}} {"model":"sonnet","launches":1,"with_replies":1,"reviews":1,"findings":1,"w":0.25,"w_per_review":0.25,"reply_models":{"claude-sonnet-5-5":0.25}}'
  # A review after --until is not counted; a launch before --since is not either.
  report_json --since 2026-10-20T12:00Z
  assert_equal "$(q '[.outcomes.reviewer_models[] | [.model, .launches, .reviews]]')" '[["default",2,1]]'
  run_bin -0 team-tokens --until 2026-10-20T11:30Z --json
  assert_equal "$(jq -c '[.outcomes.reviewer_models[] | [.model, .launches, .reviews, .w_per_review]]' <<<"$output")" '[["sonnet",1,0,null]]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| Launch model | Reviewer launches | With replies | Reviews | With findings | \$w | \$w per review | Reply models |"
  assert_contains "$output" "| default | 2 | 1 | 1 | 0 | 0.50 | 0.50 | claude-opus-5-5 0.50 |"
  assert_contains "$output" "| sonnet | 1 | 1 | 1 | 1 | 0.25 | 0.25 | claude-sonnet-5-5 0.25 |"
}

@test "the report gives each builder launch model's tasks, tickets done, PRs and \$w per task, a launch with no model on the default" {
  report_fixture
  # b3 launched on sonnet, its task's builder model, and its PR came after it, delivered at two
  # heads, which is one PR; T0's builder, the load check's, is in no row.
  jq -c 'if .session == "b3b3b3b3" then .model = "sonnet" | .model_from = "task" else . end,
    if .session == "b3b3b3b3" then {ts: "2026-10-20T12:00:00Z", task: "T1", event: "pr", url: "https://github.com/o/r/pull/1", head: "2222222"},
      {ts: "2026-10-20T12:10:00Z", task: "T1", event: "pr", url: "https://github.com/o/r/pull/1", head: "3333333"} else empty end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.next"
  mv "$TEAM_HOME/ledger.next" "$TEAM_HOME/ledger.jsonl"
  report_json
  # b2 delivered T1's ticket 01 and l1 T2's; b1 nothing; b3 the PR. b3's replies ran on Opus,
  # whatever its launch named, which reply_models shows.
  assert_equal "$(q '.outcomes.builder_models[]' | paste -sd ' ')" \
    '{"model":"default","launches":3,"with_replies":3,"tasks":2,"tickets_done":2,"prs":0,"w":2.04,"w_per_task":1.02,"reply_models":{"claude-opus-5-5":2.04}} {"model":"sonnet","launches":1,"with_replies":1,"tasks":1,"tickets_done":0,"prs":1,"w":0.5,"w_per_task":0.5,"reply_models":{"claude-opus-5-5":0.5}}'
  # Each builder launch is in one row, so the rows add up to the builders' $w.
  assert_equal "$(q '[(.outcomes.builder_models | map(.w) | add), (.outcomes.sessions[] | select(.role == "builder") | .w)]')" '[2.54,2.54]'
  # A PR after --until is not counted.
  run_bin -0 team-tokens --until 2026-10-20T11:50Z --json
  assert_equal "$(jq -c '[.outcomes.builder_models[] | [.model, .launches, .prs]]' <<<"$output")" '[["default",2,0],["sonnet",1,0]]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| Launch model | Builder launches | With replies | Tasks | Tickets done | PRs | \$w | \$w per task | Reply models |"
  assert_contains "$output" "| default | 3 | 3 | 2 | 2 | 0 | 2.0 | 1.0 | claude-opus-5-5 2.0 |"
  assert_contains "$output" "| sonnet | 1 | 1 | 1 | 0 | 1 | 0.50 | 0.50 | claude-opus-5-5 0.50 |"
  run_bin -0 team-tokens --help
  assert_contains "$output" "the window's builder launches by the model each launched on"
}

@test "with no toolkit given, the toolkit lists add up to the report's builder and reviewer figures" {
  report_fixture
  report_json
  # T0's builder launch (t0t0t0t0) is the load check, team-test's, so it is in no row.
  assert_equal "$(q '[.outcomes.builder_toolkits[].toolkits, .outcomes.reviewer_toolkits[].toolkits] | unique')" '[[]]'
  assert_equal "$(q '[.outcomes.builder_toolkits[].project] | unique')" '["agent-team","conventioner"]'
  assert_equal "$(q '[(.outcomes.builder_toolkits | map(.tickets_done) | add), .outcomes.counts.tickets_done]')" '[2,2]'
  assert_equal "$(q '[(.outcomes.builder_toolkits | map(.w) | add), (.outcomes.sessions[] | select(.role == "builder") | .w)]')" '[2.54,2.54]'
  assert_equal "$(q '[(.outcomes.reviewer_toolkits | map(.reviews) | add), .outcomes.counts.reviews]')" '[2,2]'
  assert_equal "$(q '[(.outcomes.reviewer_toolkits | map(.w) | add), (.outcomes.sessions[] | select(.role == "reviewer") | .w)]')" '[0.75,0.75]'
}

@test "the report gives builder and reviewer launches by project and toolkits, each with its outcomes and \$w" {
  toolkits_fixture
  report_json
  # u0 launched before b1, so T1's ticket 01 is b1's; l1's ticket 03 and r2's second pass come after
  # --until; l2 has no replies, so its findings are not counted; t0 and l1 take T2's project.
  assert_equal "$(q '.outcomes.builder_toolkits[]' | paste -sd ' ')" \
    '{"project":"agent-team","toolkits":[],"launches":1,"with_replies":1,"tickets_done":1,"w":0.5,"w_per_ticket":0.5} {"project":"agent-team","toolkits":["browser"],"launches":1,"with_replies":1,"tickets_done":1,"w":0.8,"w_per_ticket":0.8} {"project":"agent-team","toolkits":["browser","effect"],"launches":1,"with_replies":1,"tickets_done":1,"w":0.62,"w_per_ticket":0.62} {"project":"agent-team","toolkits":["effect"],"launches":1,"with_replies":1,"tickets_done":0,"w":0.08,"w_per_ticket":null} {"project":"conventioner","toolkits":["effect"],"launches":2,"with_replies":2,"tickets_done":2,"w":0.7,"w_per_ticket":0.35}'
  assert_equal "$(q '.outcomes.reviewer_toolkits[]' | paste -sd ' ')" \
    '{"project":"agent-team","toolkits":[],"launches":1,"with_replies":1,"reviews":1,"findings":0,"w":0.5,"w_per_review":0.5} {"project":"agent-team","toolkits":["browser"],"launches":1,"with_replies":1,"reviews":1,"findings":1,"w":0.25,"w_per_review":0.25} {"project":"conventioner","toolkits":["browser"],"launches":2,"with_replies":1,"reviews":1,"findings":1,"w":0.08,"w_per_review":0.08}'
  # The same rule credits reviews by model.
  assert_equal "$(q '[.outcomes.reviewer_models[] | [.model, .launches, .reviews, .findings]]')" '[["default",3,2,1],["sonnet",1,1,1]]'
  # With a later --until, the outcomes after the first window's end count.
  report_json --until 2026-10-21T18:00Z
  assert_equal "$(q '[(.outcomes.builder_toolkits[] | select(.project == "conventioner") | .tickets_done), (.outcomes.reviewer_toolkits[] | select(.toolkits == []) | .reviews)]')" '[3,2]'
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "| Project | Toolkits | Builder launches | With replies | Tickets done | \$w | \$w per ticket |"
  assert_contains "$output" "| agent-team | none | 1 | 1 | 1 | 0.50 | 0.50 |"
  assert_contains "$output" "| agent-team | browser+effect | 1 | 1 | 1 | 0.62 | 0.62 |"
  assert_contains "$output" "| agent-team | effect | 1 | 1 | 0 | 0.08 | - |"
  assert_contains "$output" "| conventioner | effect | 2 | 2 | 2 | 0.70 | 0.35 |"
  assert_contains "$output" "| Project | Toolkits | Reviewer launches | With replies | Reviews | With findings | \$w | \$w per review |"
  assert_contains "$output" "| agent-team | none | 1 | 1 | 1 | 0 | 0.50 | 0.50 |"
  assert_contains "$output" "| conventioner | browser | 2 | 1 | 1 | 1 | 0.08 | 0.08 |"
  # Both tables come after the reviewer-model table, in the cost per outcome section.
  section=${output#*$'\n'"## Cost per outcome"$'\n'}
  section=${section%%$'\n'"## Relaunches"$'\n'*}
  [[ $section == *"| Launch model |"*"Builder launches by toolkits"*"| Project | Toolkits | Builder launches |"*"Reviewer launches by toolkits"*"| Project | Toolkits | Reviewer launches |"* ]]
}

@test "--task, --since and --until narrow the toolkit lists as they narrow the report" {
  toolkits_fixture
  report_json --task T2
  assert_equal "$(q '[.outcomes.builder_toolkits[], .outcomes.reviewer_toolkits[] | [.project, .toolkits, .launches]]')" \
    '[["conventioner",["effect"],2],["conventioner",["browser"],2]]'
  report_json --since 2026-10-21T00:00Z
  assert_equal "$(q '[.outcomes.builder_toolkits, .outcomes.reviewer_toolkits]')" \
    '[[{"project":"conventioner","toolkits":["effect"],"launches":1,"with_replies":1,"tickets_done":1,"w":0.62,"w_per_ticket":0.62}],[{"project":"conventioner","toolkits":["browser"],"launches":1,"with_replies":0,"reviews":0,"findings":0,"w":0,"w_per_review":null}]]'
  run_bin -0 team-tokens --until 2026-10-20T09:00Z --json
  assert_equal "$(jq -c '[.outcomes.builder_toolkits[] | [.project, .toolkits, .tickets_done]]' <<<"$output")" \
    '[["agent-team",["effect"],0],["conventioner",["effect"],1]]'
  # With no builder or reviewer launch in the window, each table says none.
  run_bin -0 team-tokens --until 2026-10-20T08:20Z
  assert_contains "$output" "Builder launches by toolkits (their project, and the toolkits each launch carried), the tickets done and \$w over those with replies:"$'\n\n'"None in the window."
  assert_contains "$output" "Reviewer launches by toolkits, the reviews and \$w over those with replies:"$'\n\n'"None in the window."
}

@test "the report gives the 5-hour blocks with the current one, and the last seven days per machine" {
  report_fixture
  report_json
  assert_equal "$(q '.blocks[]' | paste -sd ' ')" \
    '{"start":"2026-10-20T08:00:00Z","end":"2026-10-20T13:00:00Z","w":5.79,"replies":17,"machines":{"home-pc":5.79},"current":false} {"start":"2026-10-20T13:00:00Z","end":"2026-10-20T18:00:00Z","w":0.105,"replies":1,"machines":{"home-pc":0.105},"current":false} {"start":"2026-10-21T09:00:00Z","end":"2026-10-21T14:00:00Z","w":0.84,"replies":2,"machines":{"laptop":0.84},"current":false} {"start":"2026-10-21T15:30:00Z","end":"2026-10-21T20:30:00Z","w":0.12,"replies":1,"machines":{"laptop":0.12},"current":true}'
  assert_equal "$(q '.current_block.start')" '"2026-10-21T15:30:00Z"'
  assert_equal "$(q '.seven_days')" \
    '{"from":"2026-10-14T16:00:00Z","to":"2026-10-21T16:00:00Z","machines":[{"machine":"home-pc","replies":18,"tokens":1293000,"w":5.895},{"machine":"laptop","replies":3,"tokens":201000,"w":0.96}],"all":{"replies":21,"tokens":1494000,"w":6.855}}'
  # Between blocks, none is current.
  run_bin -0 team-tokens --until 2026-10-21T15:00Z --json
  assert_equal "$(jq -c '[.current_block, ([.blocks[] | .current] | any)]' <<<"$output")" '[null,false]'
  run_bin -0 team-tokens --until 2026-10-21T15:00Z
  assert_contains "$output" "No block is open at 2026-10-21T15:00:00Z: the next opens at the next reply."
}

@test "--since, --task and --machine narrow the tables, and the limits still count every reply" {
  report_fixture
  report_json --since 2026-10-21T00:00Z
  assert_equal "$(q '[.since, .totals.w, ([.roles[].role] | join(" ")), (.blocks | length), .seven_days.all.w]')" \
    '["2026-10-21T00:00:00Z",0.96,"coordinator builder",4,6.855]'
  # Only replies after --since count, and only events after it: T2's two launches.
  assert_equal "$(q '[.ledger_events, .outcomes.counts.launches]')" '[3,2]'
  report_json --task T1
  assert_equal "$(q '[.filters.task, .totals.w, ([.roles[].role] | join(" ")), ([.tasks[].task] | join(" ")), .outcomes.counts.launches, .seven_days.all.w]')" \
    '["T1",3.36,"planner builder reviewer","T1",6,6.855]'
  report_json --machine laptop
  assert_equal "$(q '[.filters.machine, .totals.w, ([.machines[].machine] | join(" ")), (.blocks | map(.start) | join(" ")), .seven_days.all.w]')" \
    '["laptop",0.96,"laptop","2026-10-21T09:00:00Z 2026-10-21T15:30:00Z",0.96]'
}

@test "the report prints each table as text, its header and the seven days' quota reading" {
  report_fixture
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_equal "${lines[0]}" "# Claude usage, 2026-10-20T08:00:00Z to 2026-10-21T16:00:00Z"
  assert_contains "$output" "21 replies in 13 sessions, 1.5M tokens, 6.9 \$w; 17 ledger events in the window."
  assert_contains "$output" "Day files: home-pc through 2026-10-20, laptop through 2026-10-21; and 0 replies from this machine's transcripts since its last."
  for heading in "Token types" "Models" "Machines" "Roles" "Projects and tasks" "Days (UTC)" "Sessions and context" "Context" \
    "Long sessions" "Builder compactions" "Cache rebuilds" "Cost per outcome" "Relaunches" "5-hour blocks" "The last seven days"; do
    assert_contains "$output" $'\n'"## $heading"$'\n'
  done
  assert_contains "$output" "| cache_write_1h | 0.7 | 44.8% | 5.2 | 75.3% |"
  assert_contains "$output" "| coordinator | 2 | 6 | 0.0 | 0.3 | 0.2 | 0.0 | 0.6 | 2.5 | 36.9% | 5.5% |"
  assert_contains "$output" "| T1 | agent-team | 0.5 | 3.4 | 0.69 | 1.9 | 0.75 | 6 | 0 | 1 | 1 | 2 | yes |"
  assert_contains "$output" "| coordinator | 1 | 1.2 | 49.0% | 1 |"
  assert_contains "$output" "| stow or handoff | 1 | 1 | 0.62 | 0.62 |"
  assert_contains "$output" "| 2026-10-21T15:30:00Z (current) | 2026-10-21T20:30:00Z | 0.12 | 1 | 0.00 | 0.12 |"
  assert_contains "$output" "The current block opened 2026-10-21T15:30:00Z and ends 2026-10-21T20:30:00Z: 0.12 \$w so far."
  assert_contains "$output" "2026-10-14T16:00:00Z to 2026-10-21T16:00:00Z, a rolling seven days; the quota reading below is the week Claude counts."
  assert_contains "$output" "No quota reading yet: no session has shown a status line since team-quota was set up."
  assert_contains "$output" "| **all** | 21 | 1.5 | **6.9** | 100% |"
}

@test "the report reads this machine's transcripts from its last day file on, a reply in both counted once" {
  run_bin -0 team-tokens export
  add_reply req_L1 2026-10-21T13:00:00.000Z 10
  # The day files hold four replies; the transcripts hold those of 2026-10-21 again, and one more.
  run_bin -0 team-tokens --until 2026-10-21T16:00Z --json
  assert_equal "$(jq -c '[.sources, .live, .totals.replies, ([.models[] | [.model, .replies]])]' <<<"$output")" \
    '[{"home-pc":"2026-10-21"},1,5,[["claude-opus-5-5",4],["claude-sonnet-5-5",1]]]'
  # With no day file, every transcript is read.
  rm -r "${TEAM_HOME:?}/usage"
  run_bin -0 team-tokens --until 2026-10-21T16:00Z --json
  assert_equal "$(jq -c '[.sources, .live, .totals.replies]' <<<"$output")" '[{"home-pc":null},5,5]'
}

@test "an Opus 4.8 reply is weighed at its own price, with no warning" {
  report_fixture
  sed -i 's/claude-sonnet-5-5/claude-opus-4-8/' "$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
  report_json
  assert_equal "$(q '.models[] | select(.model == "claude-opus-4-8") | [.replies, .w]')" '[1,0.625]'
}

@test "a Fable 5.2 reply is weighed at its own price on every token type, with no warning" {
  report_fixture
  # r1's reply on Fable 5.2, with every type: 10k input at $8 a million (0.08), 50k one-hour writes
  # at $16 (0.8), 20k five-minute writes at $10 (0.2), 100k reads at $0.20 (0.02) and 5k output at
  # $40 (0.2); at Opus 5.6's prices it would weigh 0.66.
  local day=$TEAM_HOME/usage/home-pc/2026-10-20.jsonl fable
  fable=$(jq -c 'select(.request == "req_r1_1")
    | .model = "claude-fable-5-2" | .input = 10000 | .cache_write_5m = 20000 | .cache_read = 100000' "$day")
  jq -c 'select(.request != "req_r1_1")' "$day" >"$day.rest"
  { cat "$day.rest" && echo "$fable"; } >"$day"
  rm "$day.rest"
  report_json
  assert_equal "$(q '.models[] | select(.model == "claude-fable-5-2") | [.replies, .w]')" '[1,1.3]'
}

@test "an Opus 5.6 and a Sonnet 5.6 reply are each weighed at their own price on every token type, with no warning" {
  report_fixture
  # r1's reply once on each, with every type, at 10k input, 50k one-hour writes, 20k five-minute
  # writes, 100k reads and 5k output. Opus 5.6, $4, $8, $5, $0.20 and $20 a million: 0.66. Sonnet
  # 5.6, $2, $4, $2.50, $0.10 and $10: 0.33, half what the unknown-model weight would give.
  local day=$TEAM_HOME/usage/home-pc/2026-10-20.jsonl new
  new=$(jq -c 'select(.request == "req_r1_1")
    | .input = 10000 | .cache_write_5m = 20000 | .cache_read = 100000
    | (.model = "claude-opus-5-6" | .request = "req_opus56"),
      (.model = "claude-sonnet-5-6" | .request = "req_sonnet56")' "$day")
  echo "$new" >>"$day"
  report_json
  assert_equal "$(q '.models[] | select(.model | endswith("-5-6")) | [.model, .replies, .w]' | paste -sd ' ')" \
    '["claude-opus-5-6",1,0.66] ["claude-sonnet-5-6",1,0.33]'
}

@test "a model with no price is weighed as Opus 5.6, with a warning" {
  report_fixture
  sed -i 's/claude-sonnet-5-5/claude-mystery-1/' "$TEAM_HOME/usage/home-pc/2026-10-20.jsonl"
  run_bin -0 --separate-stderr team-tokens --until 2026-10-21T16:00Z --json
  assert_equal "$stderr" "team-tokens: bin/lib/prices.json has no price for the model 'claude-mystery-1'; weighed as claude-opus-5-6"
  assert_equal "$(jq -c '.models[] | select(.model == "claude-mystery-1") | .w' <<<"$output")" 0.5
}

@test "a day file line that is no usage line is refused in one line" {
  report_fixture
  echo 'not json' >>"$TEAM_HOME/usage/laptop/2026-10-21.jsonl"
  run_bin -1 --separate-stderr team-tokens
  assert_equal "$stderr" "team-tokens: cannot read the usage: $TEAM_HOME/usage/laptop/2026-10-21.jsonl holds a line that is no usage line; fix or remove it"
  echo '{"request":"req_x"}' >"$TEAM_HOME/usage/laptop/2026-10-21.jsonl"
  run_bin -1 --separate-stderr team-tokens
  assert_equal "$stderr" "team-tokens: cannot read the usage: the reply req_x has no time, machine, session or project_dir"
}

@test "with no usage and an empty ledger the report says none in each table" {
  rm -r "${HOME:?}/.claude/projects"
  run_bin -0 team-tokens --until 2026-10-21T16:00Z
  assert_contains "$output" "0 replies in 0 sessions, 0.0M tokens, 0.00 \$w; 0 ledger events in the window."
  assert_contains "$output" "## Roles"$'\n\n'"None in the window."
  assert_contains "$output" "## Builder compactions"$'\n\n'"No builder session compacted in the window."
  run_bin -0 team-tokens --until 2026-10-21T16:00Z --json
  assert_equal "$(jq -c '[.since, .totals, .blocks, .current_block]' <<<"$output")" \
    '["2026-10-21T16:00:00Z",{"replies":0,"sessions":0,"tokens":0,"w":0},[],null]'
}

# fixtures/team-tokens/coordinator/ holds a coordinator's transcript, a session claude-coordinator
# named coordinator, in the team home's directory under ~/.claude/projects, every string of message
# content, tool input and output marked CONTENT-; each reply's $w is its output alone, 0.1 for
# 5,000 tokens. Before the window, a worker's PR at 2026-10-21T08:00Z; in it, on 2026-10-22:
# - 10:00 Daniel's D1 in channel A, idle: team-snapshot, a reply to A 20 s after it was sent, text
#   (3 calls, 0.3, 30 s); answered only;
# - 10:10 a worker's DONE: team-log, then a reply to B over two lines of one request (2 calls,
#   0.3, 40 s); Daniel's D2 in B arrives mid-turn (25 s to the reply), and a skill's meta entry
#   inside the turn starts none;
# - 10:20 Daniel's D3 in A, idle: SendMessage, a reply to A 60 s on (2 calls, 0.2, 60 s); acted;
#   then the Stop hook's feedback starts a turn (1 call, 0.1, 10 s);
# - 10:30 Daniel's D4 in C, idle: `grep -c team-log`, a reply to B (2 calls, 0.2, 20 s);
#   answered only, and C never gets a reply;
# - 10:40 a compaction, then the turn after it (1 call, 15,000 output, 0.3, 30 s);
# - 10:50 a watch ends (1 call, 0.1, 5 s); Daniel's D5 in A arrives during it at 10:50:02 and
#   starts its own turn at its end: team-open, a reply to A 58 s after it was sent (2 calls, 0.2,
#   54 s); acted;
# - 11:00 a reminder, a meta entry while idle (1 call, 0.1, 10 s): other;
# - 11:10 Daniel's D6 in A, idle: text only (1 call, 0.1, 5 s); neither, and never replied to;
# and on 2026-10-23, a compaction at 01:00 and its turn (1 call, 0.1, 10 s), then a worker's
# message of no known kind (1 call, 0.1, 4 s).
coordinator_fixture() {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/coordinator/." "$HOME/.claude/projects/"
  echo agent-team-records >"$HOME/.config/agent-team/home"
}

@test "the coordinator's turns: by what woke it, with calls, \$w, the median turn, and what Daniel's turns did" {
  coordinator_fixture
  report_json --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z
  assert_equal "$(q '.coordinator | [.machine, .sessions, .unread_replies]')" '["home-pc",1,0]'
  assert_equal "$(q '.coordinator.turns[]' | paste -sd ' ')" \
    '{"trigger":"daniel","turns":5,"calls":10,"calls_per_turn":2,"w":1,"median_s":30} {"trigger":"compaction","turns":2,"calls":2,"calls_per_turn":1,"w":0.4,"median_s":20} {"trigger":"worker:DONE","turns":1,"calls":2,"calls_per_turn":2,"w":0.3,"median_s":40} {"trigger":"other","turns":1,"calls":1,"calls_per_turn":1,"w":0.1,"median_s":10} {"trigger":"stop-hook","turns":1,"calls":1,"calls_per_turn":1,"w":0.1,"median_s":10} {"trigger":"watch","turns":1,"calls":1,"calls_per_turn":1,"w":0.1,"median_s":5} {"trigger":"worker:other","turns":1,"calls":1,"calls_per_turn":1,"w":0.1,"median_s":4}'
  assert_equal "$(q '.coordinator.all')" '{"turns":12,"calls":18,"calls_per_turn":1.5,"w":2.1,"median_s":15}'
  assert_equal "$(q '.coordinator.daniel_turns')" '{"turns":5,"acted":2,"answered":2,"neither":1}'
  # The turn before the window is in the tables once --since takes it in.
  report_json --since 2026-10-21T00:00Z --until 2026-10-23T12:00Z
  assert_equal "$(q '[.coordinator.all.turns, (.coordinator.turns[] | select(.trigger == "worker:PR") | .w)]')" '[13,0.1]'
}

@test "Daniel's waits: from each message's id time to the first reply in its channel, idle or mid-turn, and the compactions per day" {
  coordinator_fixture
  report_json --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z
  assert_equal "$(q '.coordinator.waits')" \
    '{"all":{"messages":6,"replied":4,"median_s":41.5,"p75_s":58,"p90_s":60,"max_s":60},"idle":{"messages":4,"replied":2,"median_s":40,"p75_s":60,"p90_s":60,"max_s":60},"mid_turn":{"messages":2,"replied":2,"median_s":41.5,"p75_s":58,"p90_s":58,"max_s":58}}'
  assert_equal "$(q '.coordinator.compactions')" '[{"day":"2026-10-22","count":1},{"day":"2026-10-23","count":1}]'
  # A message is in the window by its id's time: D1 to D4 only.
  report_json --since 2026-10-22T00:00Z --until 2026-10-22T10:45Z
  assert_equal "$(q '.coordinator.waits.all | [.messages, .replied]')" '[4,3]'
}

@test "the coordinator tables read only sessions named coordinator, and count the coordinator's replies they leave out" {
  coordinator_fixture
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/report/usage" "$TEAM_HOME/usage"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/report/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
  # A session of Daniel's own in the team home's directory: the coordinator's by its directory,
  # never named.
  local own=$HOME/.claude/projects/-home-dan-agent-team-records/dddddddd-4444-4444-8444-444444444444.jsonl
  jq -c 'select(.type != "agent-name" and .type != "custom-title") | .sessionId = "dddddddd-4444-4444-8444-444444444444"
    | if .requestId then .requestId += "-own" else . end' \
    "$HOME/.claude/projects/-home-dan-agent-team-records/cccccccc-3333-4333-8333-333333333333.jsonl" >"$own"
  report_json --since 2026-10-20T00:00Z --until 2026-10-23T12:00Z
  # c0's four main replies on home-pc and c1's on laptop come from day files, the own session's 19
  # from its transcript: none is in a session read.
  assert_equal "$(q '.coordinator | [.sessions, .unread_replies, .all.turns]')" '[1,24,13]'
  run_bin -0 team-tokens --since 2026-10-20T00:00Z --until 2026-10-23T12:00Z
  assert_contains "$output" "24 of the coordinator's replies in the window are in sessions these tables do not read"
}

@test "the coordinator tables leave out a session named assistant in the team home, which the roles table shows" {
  coordinator_fixture
  report_json --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z
  local before
  before=$(q .coordinator)
  # The coordinator's transcript again as the assistant's, beside it in the team home's directory.
  local dir=$HOME/.claude/projects/-home-dan-agent-team-records
  jq -c '.sessionId = "a5a5a5a5-5555-4555-8555-555555555555" | if .type == "agent-name" then .agentName = "assistant" else . end
    | if .requestId then .requestId += "-as" else . end' \
    "$dir/cccccccc-3333-4333-8333-333333333333.jsonl" >"$dir/a5a5a5a5-5555-4555-8555-555555555555.jsonl"
  report_json --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z
  assert_equal "$(q .coordinator)" "$before"
  assert_equal "$(q '[.roles[] | [.role, .sessions]]')" '[["coordinator",1],["assistant",1]]'
  assert_equal "$(q '.roles | map(.replies) | .[0] == .[1]')" true
}

@test "the coordinator tables print as text, never a message's text, and --task leaves them out" {
  coordinator_fixture
  run_bin -0 team-tokens --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z
  assert_contains "$output" $'\n'"## Coordinator turns"$'\n'
  assert_contains "$output" $'\n'"## Daniel's waits"$'\n'
  assert_contains "$output" "| A message from Daniel | 5 | 10 | 2.0 | 1.0 | 47.6% | 30 s |"
  assert_contains "$output" "| A worker's DONE | 1 | 2 | 2.0 | 0.30 | 14.3% | 40 s |"
  assert_contains "$output" "| A worker's message of another kind | 1 | 1 | 1.0 | 0.10 | 4.8% | 4 s |"
  assert_contains "$output" "| The first turn after a compaction | 2 | 2 | 1.0 | 0.40 | 19.0% | 20 s |"
  assert_contains "$output" "| **all** | 12 | 18 | 1.5 | **2.1** | 100% | 15 s |"
  assert_contains "$output" "Daniel's 5 turns: 2 acted (a team script that writes, or SendMessage), 2 only answered, 1 did neither."
  assert_contains "$output" "| Mid-turn | 2 | 2 | 42 s | 58 s | 58 s | 58 s |"
  assert_contains "$output" "| **all** | 6 | 4 | 42 s | 58 s | 60 s | 60 s |"
  assert_contains "$output" "2 of Daniel's 6 messages had no reply in their channel."
  assert_contains "$output" "| 2026-10-22 | 1 |"
  local printed=$output
  run_bin -0 team-tokens --since 2026-10-22T00:00Z --until 2026-10-23T12:00Z --json
  printed+=$output
  # No fixture string, channel id or user id.
  run grep -c -e CONTENT -e 1300000000000000001 -e 1400000000000000001 <<<"$printed"
  assert_equal "$output" 0
  report_json --task T5
  assert_equal "$(q .coordinator)" null
  run_bin -0 team-tokens --task T5
  assert_contains "$output" "## Coordinator turns"$'\n\n'"Not with --task: the coordinator is no task's."
  run_bin -0 team-tokens --machine laptop
  assert_contains "$output" "## Coordinator turns"$'\n\n'"Not with --machine laptop: these tables read this machine's transcripts."
}

@test "every script the coordinator table counts as only reading is in bin/, and the header names each" {
  local names name
  names=$(sed -n '/^READERS = {/,/^}/p' "$REPO_ROOT/bin/team-tokens" | grep -o 'team-[a-z-]*')
  assert_equal "$(wc -l <<<"$names")" 12
  for name in $names; do
    # team-project is `team project` now; the set keeps its name since older transcripts ran it.
    [[ $name == team-project ]] || [[ -x $REPO_ROOT/bin/$name ]]
    assert_contains "$(sed -n '/^#   coordinator turns/,/^#   Daniel/p' "$REPO_ROOT/bin/team-tokens")" "$name"
  done
}

# The time rows' fixture, fixtures/team-tokens/time/: its ledger launches the builder dddddddd (and
# holds a line that is no event, skipped), and its projects/ holds, every content string marked
# CONTENT-:
# - -home-dan-agent-team--claude-worktrees-2/dddddddd-...: the builder's transcript, whose
#   stretches, computed by hand, are:
#   2026-10-20, 10:00:00.000 the brief; tests/run 10 s (10:00:05 to :15); Read 3 s; a parallel
#   batch at 10:00:22 of npx playwright test and Grep, Grep's result at :25 and playwright's at :40
#   (Grep 3 s, playwright the 15 s tail); a background gh pr checks (0.5 s to its result), the turn
#   ending at 10:00:44.100, then 300 s idle on it until its task-notification at 10:05:44.100;
#   npm test from 10:05:50 with no result when its turn ends at 10:06:00 (10 s); idle, an
#   away_summary and a subagent's line between, until a coordinator's <cross-session-message at
#   10:36:00 (wait message, 1800 s); bats 60 s; team-stack up 60 s; a compact_boundary at
#   10:38:42.200 whose durationMs, 25000, comes out of the 30 s model stretch before it; the turn
#   ending at 10:38:50.400, then Daniel's prompt at 23:59:50.000 (wait other, 48059.6 s); the model
#   from 23:59:50 to an api-request line at midnight (10 s, its day's last stretch);
#   so model 53.9 s in 9 replies, its longest run 13.2 s (the 5 s left of the compacted stretch
#   and the 8.2 s after it), and the day 50400 s, 10:00:00 to midnight;
#   2026-10-21, the model on to 00:00:10 (10 s); ./scripts/seed.sh 30 s; a Monitor (0.5 s to its
#   result) idle 120 s to an interim event (no tool-use-id, no status) and 120 s more to its
#   completed notification, two stretches of background monitor tail; SendMessage 1 s; model
#   31.8 s in 6 replies, its longest run 10.1 s; the day 303.3 s, to 00:05:03.300;
# - its subagents/agent-def456.jsonl and eeeeeeee-..., an unlaunched session: no row.
time_fixture() {
  rm -r "${HOME:?}/.claude/projects"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/time/projects" "$HOME/.claude/projects"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/time/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
  dddd=dddddddd-4444-4444-8444-444444444444
}

@test "time prints one row per launched session and UTC day, from this machine's transcripts, and writes nothing" {
  time_fixture
  local before
  before=$(find "$TEAM_HOME" "$HOME" -printf '%p %T@\n' | sort)
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
  assert_equal "${#lines[@]}" 2
  assert_equal "$(jq -c '{day, machine, session, first, last, waits}' <<<"${lines[0]}")" \
    '{"day":"2026-10-20","machine":"home-pc","session":"'"$dddd"'","first":"2026-10-20T10:00:00.000Z","last":"2026-10-21T00:00:00.000Z","waits":[{"from":"2026-10-20T10:06:00.000Z","to":"2026-10-20T10:36:00.000Z","key":"wait message"},{"from":"2026-10-20T10:38:50.400Z","to":"2026-10-20T23:59:50.000Z","key":"wait other"}]}'
  assert_equal "$(jq -r '.keys | to_entries[] | "\(.key): \(.value.seconds + 0) \(.value.calls) \(.value.longest + 0)"' <<<"${lines[0]}")" \
    "background bash gh pr checks: 300 1 300
bash bats: 60 1 60
bash gh pr checks: 0.5 1 0.5
bash npm test: 10 1 10
bash npx playwright test: 15 1 15
bash team-stack up: 60 1 60
bash tests/run: 10 1 10
compaction: 25 1 25
model: 53.9 9 13.2
tool Grep: 3 1 3
tool Read: 3 1 3
wait message: 1800 1 1800
wait other: 48059.6 1 48059.6"
  assert_equal "$(jq -c '{day, first, last, waits}' <<<"${lines[1]}")" \
    '{"day":"2026-10-21","first":"2026-10-21T00:00:00.000Z","last":"2026-10-21T00:05:03.300Z","waits":[]}'
  assert_equal "$(jq -r '.keys | to_entries[] | "\(.key): \(.value.seconds + 0) \(.value.calls) \(.value.longest + 0)"' <<<"${lines[1]}")" \
    "background monitor tail: 240 2 120
bash ./scripts/seed.sh: 30 1 30
model: 31.8 6 10.1
monitor tail: 0.5 1 0.5
tool SendMessage: 1 1 1"
  assert_equal "$(find "$TEAM_HOME" "$HOME" -printf '%p %T@\n' | sort)" "$before"
}

@test "time's keys add up to each day's span, parallel calls sharing the wall time" {
  time_fixture
  run_bin -0 team-tokens time
  # 10:00:00 to midnight, and midnight to 00:05:03.300.
  assert_equal "$(jq -c '[.day, ([.keys[].seconds] | add * 1000 | round)]' <<<"$output")" '["2026-10-20",50400000]
["2026-10-21",303300]'
}

@test "no content reaches a time row: every row has only the listed fields, and no fixture string" {
  time_fixture
  run_bin -0 team-tokens time
  if grep CONTENT <<<"$output"; then false; fi
  assert_equal "$(jq -sc 'map(keys_unsorted) | unique' <<<"$output")" '[["day","machine","session","first","last","keys","waits","counts"]]'
  assert_equal "$(jq -sc 'map(.keys[] | keys_unsorted) | unique' <<<"$output")" '[["seconds","calls","longest"]]'
  assert_equal "$(jq -sc 'map(.waits[] | keys_unsorted) | unique' <<<"$output")" '[["from","to","key"]]'
  assert_equal "$(jq -sc '[.[] | .day, .machine, .session, .first, .last, .waits[].from, .waits[].to | type] | unique' <<<"$output")" '["string"]'
  assert_equal "$(jq -sc '[.[].keys[][] | type] | unique' <<<"$output")" '["number"]'
  counts_fixture
  run_bin -0 team-tokens time
  if grep CONTENT <<<"$output"; then false; fi
  assert_equal "$(jq -sc 'map(.counts | keys_unsorted) | unique' <<<"$output")" \
    '[["search_calls","edits","diagnostic_sets","diagnostic_sets_acted","error_sets","error_sets_acted"]]'
  assert_equal "$(jq -sc '[.[].counts | (del(.edits) | .[]), .edits[] | . == floor] | unique' <<<"$output")" '[true]'
}

# The counts' fixture, fixtures/team-tokens/counts/: a builder abababab's transcript, its paths,
# texts and commands marked CONTENT- but /w/Makefile and /w/.gitignore, whose lines are:
# - 2026-10-20: an edit of a.py, then a first diagnostics attachment, on a.py (a warning and an
#   Error), b b.ts (its uri's space encoded; severity 1), c.js (no error), i.py (an Error),
#   p.py (a warning) and clean.py (no diagnostic); edits of a.py, b b.ts and p.py; a second
#   attachment, on c.js (ERROR) and on i.py with nothing left, so an edit of each then acts on the
#   second's c.js alone; a third, on d.py (error), plain.mjs (a plain path, no uri; 1), f.py (1),
#   g.py twice (an Error and a hint) and h.py (severities true, "1", null and 1.5: no error); d.py
#   read, and edited only by a subagent; plain.mjs edited; malformed attachments (no files, files a
#   string, a file with no uri or a number for one, one that is no object, diagnostics missing, a
#   string or holding none), an attachment that is no object, a subagent's, a line cut short; and a
#   Bash call that searches twice;
# - 2026-10-21: g.py's edit, a day after its diagnostics; a Write per extension case; a NotebookEdit
#   and an Edit with no path; an attachment on n.ipynb (an Error, then only a NotebookEdit) and
#   o.py; and f.py's edit, the session's last line, which acts on nothing.
counts_fixture() {
  rm -rf "${HOME:?}/.claude/projects"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/counts/projects" "$HOME/.claude/projects"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/counts/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
}

@test "a time row counts edits by extension, and the files diagnosed, with an error, and edited after, on the diagnostics' day" {
  counts_fixture
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '[.day, .counts]' <<<"$output")" \
    '["2026-10-20",{"search_calls":1,"edits":{".js":1,".mjs":1,".py":4,".ts":1},"diagnostic_sets":11,"diagnostic_sets_acted":6,"error_sets":8,"error_sets_acted":5}]
["2026-10-21",{"search_calls":0,"edits":{"":6,".cjs":1,".gz":1,".ipynb":2,".py":2},"diagnostic_sets":2,"diagnostic_sets_acted":0,"error_sets":1,"error_sets_acted":0}]'
}

@test "a time row counts a Bash call that runs a search program, once, and no other call" {
  # Each command, then the search calls it counts as.
  local cases=(
    'grep -rn x .' 1
    'egrep x f' 1
    'fgrep x f' 1
    '/usr/bin/rg x' 1
    'ag x' 1
    'ack x' 1
    'find . -name x' 1
    'fd x' 1
    'cat f | grep x | grep -v y; rg z' 1
    'cd d && timeout 60 env LC_ALL=C nice -n 5 rg x' 1
    'if ! grep -q x f; then echo no; fi' 1
    'n=$(grep -c x f)' 1
    'git grep x' 1
    'git -C d --no-pager -c color.ui=never grep x' 1
    'git --git-dir=d/.git grep x' 1
    $'cat > f <<\'EOF\'\ngrep x f\nEOF' 0
    $'cat > f <<\'EOF\'\ngrep x f\nEOF\nrg y f' 1
    'git log --grep x' 0
    'git -C grep status' 0
    'git commit -m grep' 0
    'echo "x; grep y"' 0
    'pgrep x' 0
    'ls find' 0
    '# grep x' 0
    '' 0
  )
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1 i session expected=
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  : >"$TEAM_HOME/ledger.jsonl"
  for ((i = 0; i < ${#cases[@]}; i += 2)); do
    session=$(printf 'c%07d-0000-4000-8000-000000000000' "$i")
    printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"builder","session":"%s"}\n' "${session:0:8}" >>"$TEAM_HOME/ledger.jsonl"
    # A Monitor's command and a Grep call are no Bash search.
    jq -nc --arg command "${cases[i]}" --arg session "$session" '
      {type: "assistant", timestamp: "2026-10-20T10:00:01.000Z", sessionId: $session, requestId: "req",
       message: {stop_reason: "tool_use", content: [
         {type: "tool_use", id: "toolu_1", name: "Bash", input: {command: $command}},
         {type: "tool_use", id: "toolu_2", name: "Monitor", input: {command: "grep x f"}},
         {type: "tool_use", id: "toolu_3", name: "Grep", input: {pattern: "x"}}]}},
      {type: "user", timestamp: "2026-10-20T10:00:03.000Z", sessionId: $session,
       message: {content: [{type: "tool_result", tool_use_id: "toolu_1", content: "out"}]}}' >"$projects/$session.jsonl"
    expected+="${cases[i + 1]} ${cases[i]@Q}"$'\n'
  done
  run_bin -0 team-tokens time
  local got=
  i=0
  while read -r count; do
    got+="$count ${cases[i]@Q}"$'\n'
    i=$((i + 2))
  done < <(jq .counts.search_calls <<<"$output")
  assert_equal "$got" "$expected"
}

@test "time keeps the rows of the days --since and --until name, and with no launch prints none" {
  time_fixture
  run_bin -0 team-tokens time --since 2026-10-20T23:00Z
  assert_equal "$(jq -r .day <<<"$output" | paste -sd ' ')" "2026-10-20 2026-10-21"
  run_bin -0 team-tokens time --since 2026-10-21T00:00Z
  assert_equal "$(jq -r .day <<<"$output")" "2026-10-21"
  run_bin -0 team-tokens time --until 2026-10-20T23:59:59Z
  assert_equal "$(jq -r .day <<<"$output")" "2026-10-20"
  run_bin -0 team-tokens time --since 2026-10-22T00:00Z
  assert_equal "$output" ""
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-tokens time
  assert_equal "$output" ""
}

@test "a turn that ends on an API error reply with no turn_duration waits from there, as wait error, whatever wakes it" {
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  local session=c1000000-0000-4000-8000-000000000000
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"builder","session":"c1000000","worktree":"/home/dan/agent-team/.claude/worktrees/1","toolkits":[]}\n' >"$TEAM_HOME/ledger.jsonl"
  # The brief at 10:00:00, the session limit's reply at 10:00:05 and no turn_duration, then the
  # coordinator's message queued 3 hours later and the turn it starts: model 5 s, then 10800 s
  # waiting after the error, then model 5 s.
  jq -nc --arg session "$session" '
    {type: "user", timestamp: "2026-10-20T10:00:00.000Z", sessionId: $session, message: {content: "CONTENT-brief"}},
    {type: "assistant", timestamp: "2026-10-20T10:00:05.000Z", sessionId: $session, isApiErrorMessage: true,
     message: {model: "<synthetic>", stop_reason: "stop_sequence", content: [{type: "text", text: "CONTENT-limit"}]}},
    {type: "queue-operation", operation: "enqueue", timestamp: "2026-10-20T13:00:05.000Z", sessionId: $session,
     content: "<cross-session-message from=\"coordinator\">CONTENT-resume</cross-session-message>"},
    {type: "user", timestamp: "2026-10-20T13:00:05.000Z", sessionId: $session,
     message: {content: "<cross-session-message from=\"coordinator\">CONTENT-resume</cross-session-message>"}},
    {type: "assistant", timestamp: "2026-10-20T13:00:10.000Z", sessionId: $session, requestId: "req_2",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-done"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T13:00:10.000Z", sessionId: $session}' >"$projects/$session.jsonl"
  run_bin -0 team-tokens time
  assert_equal "$(jq -r '.keys | to_entries[] | "\(.key): \(.value.seconds + 0) \(.value.calls) \(.value.longest + 0)"' <<<"$output")" \
    "model: 10 1 5
wait error: 10800 1 10800"
  assert_equal "$(jq -c .waits <<<"$output")" '[{"from":"2026-10-20T10:00:05.000Z","to":"2026-10-20T13:00:05.000Z","key":"wait error"}]'
}

@test "a background call a TaskStop ends stops at the stop's result, so the idle hour after it waits for a message" {
  stopped_session TaskStop task_id bgwatch01
  assert_equal "$keys" "bash team-ci-wait: 0.5 1 0.5
model: 74 4 59.5
tool TaskStop: 0.5 1 0.5
wait message: 3600 1 3600"
  assert_equal "$(jq -c .waits <<<"$output")" '[{"from":"2026-10-20T10:01:10.000Z","to":"2026-10-20T11:01:10.000Z","key":"wait message"}]'
}

@test "a KillShell or KillBash ends the background call it names, its id read from text blocks too" {
  stopped_session KillShell shell_id bgwatch01 blocks
  assert_equal "$keys" "bash team-ci-wait: 0.5 1 0.5
model: 74 4 59.5
tool KillShell: 0.5 1 0.5
wait message: 3600 1 3600"
  stopped_session KillBash bash_id bgwatch01
  assert_equal "$keys" "bash team-ci-wait: 0.5 1 0.5
model: 74 4 59.5
tool KillBash: 0.5 1 0.5
wait message: 3600 1 3600"
}

@test "a later foreground result quoting a background call's announcement leaves the stop ending the background call" {
  stopped_session TaskStop task_id bgwatch01 string quoted
  assert_equal "$keys" "bash cat: 1 1 1
bash team-ci-wait: 0.5 1 0.5
model: 73 5 34
tool TaskStop: 0.5 1 0.5
wait message: 3600 1 3600"
}

@test "a TaskStop naming an id no background call announced leaves the background call outstanding" {
  stopped_session TaskStop task_id bgother99
  assert_equal "$keys" "background bash team-ci-wait: 3600 1 3600
bash team-ci-wait: 0.5 1 0.5
model: 74 4 59.5
tool TaskStop: 0.5 1 0.5"
}

@test "a background call that ends with its own completed notification counts to it, as before" {
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  local session=c3000000-0000-4000-8000-000000000000
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"builder","session":"c3000000","worktree":"/home/dan/agent-team/.claude/worktrees/1","toolkits":[]}\n' >"$TEAM_HOME/ledger.jsonl"
  # The watch starts at 10:00:05, the turn ends at 10:00:10, the watch's completed notification
  # wakes it at 10:30:10 for 5 s of the model, and it idles until the coordinator's message at
  # 11:30:15: background 1800 s, then wait message 3600 s.
  jq -nc --arg session "$session" '
    "<task-notification><task-id>bgwatch01</task-id><tool-use-id>toolu_watch</tool-use-id><status>completed</status><summary>CONTENT-done</summary></task-notification>" as $note
    | {type: "user", timestamp: "2026-10-20T10:00:00.000Z", sessionId: $session, message: {content: "CONTENT-brief"}},
    {type: "assistant", timestamp: "2026-10-20T10:00:05.000Z", sessionId: $session, requestId: "req_1",
     message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_watch", name: "Bash",
       input: {command: "team-ci-wait https://github.com/o/r/pull/1 CONTENT-sha", run_in_background: true}}]}},
    {type: "user", timestamp: "2026-10-20T10:00:05.500Z", sessionId: $session,
     message: {content: [{type: "tool_result", tool_use_id: "toolu_watch", content: "Command running in background with ID: bgwatch01."}]}},
    {type: "assistant", timestamp: "2026-10-20T10:00:10.000Z", sessionId: $session, requestId: "req_2",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-waiting"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T10:00:10.000Z", sessionId: $session},
    {type: "queue-operation", operation: "enqueue", timestamp: "2026-10-20T10:30:10.000Z", sessionId: $session, content: $note},
    {type: "user", timestamp: "2026-10-20T10:30:10.000Z", sessionId: $session, message: {content: $note}},
    {type: "assistant", timestamp: "2026-10-20T10:30:15.000Z", sessionId: $session, requestId: "req_3",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-green"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T10:30:15.000Z", sessionId: $session},
    {type: "user", timestamp: "2026-10-20T11:30:15.000Z", sessionId: $session,
     message: {content: "<cross-session-message from=\"coordinator\">CONTENT-next</cross-session-message>"}},
    {type: "assistant", timestamp: "2026-10-20T11:30:20.000Z", sessionId: $session, requestId: "req_4",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-done"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T11:30:20.000Z", sessionId: $session}' >"$projects/$session.jsonl"
  run_bin -0 team-tokens time
  assert_equal "$(jq -r '.keys | to_entries[] | "\(.key): \(.value.seconds + 0) \(.value.calls) \(.value.longest + 0)"' <<<"$output")" \
    "background bash team-ci-wait: 1800 1 1800
bash team-ci-wait: 0.5 1 0.5
model: 19.5 4 5
wait message: 3600 1 3600"
}

@test "a background call that writes a heredoc and then waits on Daniel is keyed by its wait" {
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1
  local session=c4000000-0000-4000-8000-000000000000
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"planner","session":"c4000000","worktree":"/home/dan/agent-team/.claude/worktrees/1","toolkits":[]}\n' >"$TEAM_HOME/ledger.jsonl"
  jq -nc --arg session "$session" --arg command $'cd CONTENT-dir; cat >> interview.md <<\'EOF\'\nCONTENT-note\nEOF\nteam-thread wait T1' '
    "<task-notification><task-id>bgwait01</task-id><tool-use-id>toolu_wait</tool-use-id><status>completed</status><summary>CONTENT-done</summary></task-notification>" as $note
    | {type: "user", timestamp: "2026-10-20T10:00:00.000Z", sessionId: $session, message: {content: "CONTENT-brief"}},
    {type: "assistant", timestamp: "2026-10-20T10:00:05.000Z", sessionId: $session, requestId: "req_1",
     message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_wait", name: "Bash",
       input: {command: $command, run_in_background: true}}]}},
    {type: "user", timestamp: "2026-10-20T10:00:05.500Z", sessionId: $session,
     message: {content: [{type: "tool_result", tool_use_id: "toolu_wait", content: "Command running in background with ID: bgwait01."}]}},
    {type: "assistant", timestamp: "2026-10-20T10:00:10.000Z", sessionId: $session, requestId: "req_2",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-waiting"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T10:00:10.000Z", sessionId: $session},
    {type: "queue-operation", operation: "enqueue", timestamp: "2026-10-20T10:30:10.000Z", sessionId: $session, content: $note},
    {type: "user", timestamp: "2026-10-20T10:30:10.000Z", sessionId: $session, message: {content: $note}},
    {type: "assistant", timestamp: "2026-10-20T10:30:15.000Z", sessionId: $session, requestId: "req_3",
     message: {stop_reason: "end_turn", content: [{type: "text", text: "CONTENT-done"}]}},
    {type: "system", subtype: "turn_duration", timestamp: "2026-10-20T10:30:15.000Z", sessionId: $session}' >"$projects/$session.jsonl"
  run_bin -0 team-tokens time
  assert_equal "$(jq -r '.keys | keys[] | select(contains("bash"))' <<<"$output")" "background bash team-thread wait
bash team-thread wait"
  if grep CONTENT <<<"$output"; then false; fi
}

@test "a call is named by its command's first program that is not plumbing, with its subcommand words" {
  # Each command, then the name it gets.
  local cases=(
    'cd CONTENT-dir && tests/run' 'tests/run'
    'npx playwright test CONTENT-spec | tail -5' 'npx playwright test'
    'until gh pr checks 33; do sleep 30; done' 'gh pr checks'
    $'git commit -F - <<\'EOF\'\nCONTENT-subject; rm -rf CONTENT-dir\nEOF' 'git commit'
    'FOO=CONTENT-x npm test' 'npm test'
    'timeout 600 bats tests/CONTENT-x.bats' 'bats'
    '/home/x/agent-team/bin/team-stack up' 'team-stack up'
    './scripts/seed.sh CONTENT-arg' './scripts/seed.sh'
    'git push no-mistakes' 'git push no-mistakes'
    'no-mistakes axi run --intent "CONTENT-intent"' 'no-mistakes axi run'
    '"CONTENT-quoted prog" --flag' 'other'
    'cat CONTENT-x | grep CONTENT-y' 'cat'
    'echo "CONTENT-a; CONTENT-b | CONTENT-c" && make check' 'make check'
    'npm run test:e2e 2>&1 | tee CONTENT-log' 'npm run test:e2e'
    'for f in CONTENT-a CONTENT-b; do tests/run "$f"; done' 'tests/run'
    '[[ -f CONTENT-x ]] && ~/agent-team/bin/team-checks CONTENT-x' 'team-checks'
    $'# CONTENT-comment; CONTENT-rm\ndocker compose up -d' 'docker compose up'
    'echo $(git rev-parse HEAD)' 'git rev-parse'
    'env -u CONTENT-x' 'other'
    'env -i PATH=/CONTENT-bin stdbuf -o L nice -n 5 make CONTENT-target' 'make'
    '../CONTENT/run.sh' 'other'
    'cd CONTENT-dir' 'cd'
    '' 'other'
    'git show deadbeef1234' 'git show'
    'git diff main' 'git diff'
    'git grep searchterm' 'git grep'
    'docker exec web-1 sh' 'docker exec'
    'git stash pop' 'git stash pop'
    'uv run pytest -x' 'uv run pytest'
    'team-checks agent-team cafe123' 'team-checks agent-team'
    'gh-axi pr checks 35' 'gh-axi pr checks'
    '/home/x/agent-team/bin/team-ci-wait https://github.com/CONTENT/x/pull/35 cafe123' 'team-ci-wait'
    # A heredoc's body is left out, and what follows it counts: its closing line, then the next
    # command, past a <<- and a quoted marker, and over two heredocs.
    $'cd CONTENT-dir; cat > CONTENT-f <<\'EOF\'\nCONTENT-line; rm -rf CONTENT-x\nEOF\nteam-thread wait T1' 'team-thread wait'
    $'cd CONTENT-dir; cat <<-"EOF" | tee CONTENT-f\n\tCONTENT-line\n\tEOF\ntests/run' 'tests/run'
    $'cat > CONTENT-a <<A\nCONTENT-a\nA\ncat > CONTENT-b <<B\nCONTENT-b\nB\nmake check' 'make check'
    # A here-string is no heredoc, and a heredoc never closed is cut at its marker: both as before.
    $'cd CONTENT-dir; cat <<<CONTENT-here\ntests/run' 'cd'
    $'cd CONTENT-dir; cat > CONTENT-f <<EOF\nCONTENT-line\ntests/run' 'cd'
  )
  local projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-1 i session expected=
  rm -r "${HOME:?}/.claude/projects"
  mkdir -p "$projects"
  : >"$TEAM_HOME/ledger.jsonl"
  for ((i = 0; i < ${#cases[@]}; i += 2)); do
    session=$(printf 'c%07d-0000-4000-8000-000000000000' "$i")
    printf '{"ts":"2026-10-20T09:00:00Z","task":"T1","event":"launch","role":"builder","session":"%s","worktree":"/home/dan/agent-team/.claude/worktrees/1","toolkits":[]}\n' "${session:0:8}" >>"$TEAM_HOME/ledger.jsonl"
    jq -nc --arg command "${cases[i]}" --arg session "$session" '
      {type: "user", timestamp: "2026-10-20T10:00:00.000Z", sessionId: $session, message: {content: "go"}},
      {type: "assistant", timestamp: "2026-10-20T10:00:01.000Z", sessionId: $session, requestId: "req",
       message: {stop_reason: "tool_use", content: [{type: "tool_use", id: "toolu_1", name: "Bash", input: {command: $command}}]}},
      {type: "user", timestamp: "2026-10-20T10:00:03.000Z", sessionId: $session,
       message: {content: [{type: "tool_result", tool_use_id: "toolu_1", content: "out"}]}}' >"$projects/$session.jsonl"
    expected+="bash ${cases[i + 1]}"$'\n'
  done
  run_bin -0 team-tokens time
  assert_equal "$(jq -r '.keys | keys[] | select(startswith("bash "))' <<<"$output")" "${expected%$'\n'}"
}

# The time day files: the export writes the time fixture's rows into usage/home-pc/time/, and
# time reads them back with this machine's live rows.
time_day=usage/home-pc/time

# A time row of one model stretch: time_row <machine> <session> <day> <first> <model seconds>
time_row() {
  printf '{"day":"%s","machine":"%s","session":"%s","first":"%s","last":"%s","keys":{"model":{"seconds":%s,"calls":1,"longest":%s}},"waits":[]}\n' \
    "$3" "$1" "$2" "$4" "$4" "$5" "$5"
}

@test "the export writes each launched session's time rows into a day file per complete UTC day" {
  time_fixture
  run_bin -0 team-tokens time
  local live=$output
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-20.jsonl: 10 replies, 10 new
usage/home-pc/2026-10-21.jsonl: 6 replies, 6 new
usage/home-pc/time/2026-10-20.jsonl: 1 session, 1 new
usage/home-pc/time/2026-10-21.jsonl: 1 session, 1 new
read 3 of 3 transcripts; wrote 2 day files and 2 time files"
  assert_equal "$(ls "$TEAM_HOME/$time_day")" "2026-10-20.jsonl
2026-10-21.jsonl"
  assert_equal "$(cat "$TEAM_HOME/$time_day"/*.jsonl)" "$live"
  if grep -r CONTENT "$TEAM_HOME/usage"; then false; fi
}

@test "the usage day files come out byte for byte as with no launch, and with no ledger there are no time rows" {
  time_fixture
  run_bin -0 team-tokens export
  local other=$BATS_TEST_TMPDIR/other
  mkdir "$other"
  TEAM_HOME=$other run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/2026-10-20.jsonl: 10 replies, 10 new
usage/home-pc/2026-10-21.jsonl: 6 replies, 6 new
read 3 of 3 transcripts; wrote 2 day files"
  [[ ! -e $other/$time_day ]]
  assert_equal "$(cd "$other/usage/home-pc" && md5sum ./*.jsonl)" "$(cd "$TEAM_HOME/usage/home-pc" && md5sum ./*.jsonl)"
}

@test "a time day file keeps the row of a transcript not read again, and changes only when a row does" {
  time_fixture
  run_bin -0 team-tokens export
  local before day20 projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-2
  before=$(fingerprint "$TEAM_HOME" "$scan")
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 3 transcripts; no day file changed"
  assert_equal "$(fingerprint "$TEAM_HOME" "$scan")" "$before"
  # Read again with its rows unchanged, the transcript rewrites no time file.
  day20=$(fingerprint "$TEAM_HOME/$time_day/2026-10-20.jsonl")
  touch "$projects/$dddd.jsonl"
  run_bin -0 team-tokens export
  assert_equal "$output" "read 1 of 3 transcripts; no day file changed"
  assert_equal "$(fingerprint "$TEAM_HOME/$time_day/2026-10-20.jsonl")" "$day20"
  # Cleaned up, its row stays beside a new launched session's, the copy of its first day's lines.
  local ffff=ffffffff-6666-4666-8666-666666666666
  printf '{"ts":"2026-10-20T09:59:30Z","task":"T2","event":"launch","role":"builder","session":"ffffffff","worktree":"/home/dan/agent-team/.claude/worktrees/3","toolkits":[]}\n' >>"$TEAM_HOME/ledger.jsonl"
  jq -c 'select(.timestamp < "2026-10-20T10:30") | .sessionId = "'"$ffff"'" | del(.requestId)' "$projects/$dddd.jsonl" >"$projects/$ffff.jsonl"
  rm "$projects/$dddd.jsonl"
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/time/2026-10-20.jsonl: 2 sessions, 1 new
read 1 of 3 transcripts; wrote 1 time file"
  assert_equal "$(jq -r '"\(.session) \(.first)"' "$TEAM_HOME/$time_day/2026-10-20.jsonl")" "$dddd 2026-10-20T10:00:00.000Z
$ffff 2026-10-20T10:00:00.000Z"
  assert_equal "$(grep -c "$dddd" "$TEAM_HOME/$time_day/2026-10-21.jsonl")" 1
}

@test "today's time rows are written only with --through-now, and the transcript is read again then" {
  time_fixture
  local today=${TEAM_TOKENS_NOW%T*} session=cccccccc-3333-4333-8333-333333333333 projects=$HOME/.claude/projects/-home-dan-agent-team--claude-worktrees-2
  printf '{"ts":"%sT00:00:00Z","task":"T3","event":"launch","role":"reviewer","session":"cccccccc","worktree":"/home/dan/agent-team/.claude/worktrees/2","toolkits":[]}\n' "$today" >>"$TEAM_HOME/ledger.jsonl"
  # A turn of one second with no reply, so only its time row holds the transcript back.
  jq -nc --arg day "$today" --arg session "$session" '
    {type: "user", timestamp: "\($day)T00:00:01.000Z", sessionId: $session, message: {content: "CONTENT-go"}},
    {type: "system", subtype: "turn_duration", timestamp: "\($day)T00:00:02.000Z", sessionId: $session}' >"$projects/$session.jsonl"
  run_bin -0 team-tokens export
  assert_equal "${lines[-1]}" "read 4 of 4 transcripts; wrote 2 day files and 2 time files; 1 transcript holds today's replies or time, left for a later export"
  [[ ! -e $TEAM_HOME/$time_day/$today.jsonl ]]
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 4 transcripts; no day file changed; 1 transcript holds today's replies or time, left for a later export"
  run_bin -0 team-tokens export --through-now
  assert_equal "$output" "usage/home-pc/time/$today.jsonl: 1 session, 1 new
read 1 of 4 transcripts; wrote 1 time file"
  assert_equal "$(jq -c '[.session, .keys.model.seconds + 0]' "$TEAM_HOME/$time_day/$today.jsonl")" "[\"$session\",1]"
  run_bin -0 team-tokens export --through-now
  assert_equal "$output" "read 0 of 4 transcripts; no day file changed"
}

@test "a scan state of an old version leads to a full read, which fills in the time rows and leaves the usage alone" {
  time_fixture
  # The export before the time rows: the usage only, as with no ledger.
  mv "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.jsonl"
  run_bin -0 team-tokens export
  mv "$BATS_TEST_TMPDIR/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
  local version usage_before
  version=$(jq .version "$scan")
  assert_equal "$version" 8
  # Version 3's scan state, written before a heredoc's body was left out of a command's name.
  jq ".version = 3" "$scan" >"$BATS_TEST_TMPDIR/scan" && mv "$BATS_TEST_TMPDIR/scan" "$scan"
  usage_before=$(fingerprint "$usage"/*.jsonl)
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/time/2026-10-20.jsonl: 1 session, 1 new
usage/home-pc/time/2026-10-21.jsonl: 1 session, 1 new
read 3 of 3 transcripts; wrote 2 time files"
  assert_equal "$(fingerprint "$usage"/*.jsonl)" "$usage_before"
  assert_equal "$(jq .version "$scan")" "$version"
}

@test "a chain of exports over two midnights leaves the day files an export with no state writes" {
  rm -r "${HOME:?}/.claude/projects"
  local calls=$chain_dir/c1c1c1c1-0000-4000-8000-000000000001.jsonl \
    background=$chain_dir/c2c2c2c2-0000-4000-8000-000000000002.jsonl \
    idle=$chain_dir/c3c3c3c3-0000-4000-8000-000000000003.jsonl \
    no_turn_end=$chain_dir/c4c4c4c4-0000-4000-8000-000000000004.jsonl \
    grows=$chain_dir/c5c5c5c5-0000-4000-8000-000000000005.jsonl \
    subagent=$chain_dir/c5c5c5c5-0000-4000-8000-000000000005/subagents/agent-a1.jsonl \
    diagnosed=$chain_dir/c6c6c6c6-0000-4000-8000-000000000006.jsonl \
    d=2026-11-14 next=2026-11-15 transcripts=7 side='{"isSidechain":true,"agentId":"a1"}' file n=0
  for file in "$calls" "$background" "$idle" "$no_turn_end" "$diagnosed"; do
    launch_session "${file##*/}"
  done

  # Before midnight: two calls open; two background calls open and the session idle; a session
  # idle; one idle after a turn no turn_duration line ended; one idle with a file diagnosed and not
  # edited since; and a reply and a subagent's, each with its first line only.
  ask "$calls" "${d}T23:50:00.000Z"
  say "$calls" "${d}T23:59:00.000Z" req_c1 5 "$(call toolu_a "make a"),$(call toolu_b "make b")"
  ask "$background" "${d}T23:50:00.000Z"
  say "$background" "${d}T23:58:00.000Z" req_b1 5 "$(call toolu_x "make x" background),$(call toolu_y "make y" background)"
  returned "$background" "${d}T23:58:01.000Z" toolu_x
  returned "$background" "${d}T23:58:02.000Z" toolu_y
  turn_end "$background" "${d}T23:58:10.000Z"
  ask "$idle" "${d}T23:50:00.000Z"
  say "$idle" "${d}T23:58:00.000Z" req_i1 5
  turn_end "$idle" "${d}T23:59:00.000Z"
  ask "$no_turn_end" "${d}T23:50:00.000Z"
  say "$no_turn_end" "${d}T23:59:00.000Z" req_n1 5 "" '{"message":{"stop_reason":"end_turn"}}'
  ask "$diagnosed" "${d}T23:50:00.000Z"
  entry "$diagnosed" "${d}T23:57:00.000Z" '{"type":"attachment","attachment":{"type":"diagnostics","files":[{"uri":"file:///w/a.py","diagnostics":[{"severity":"Error"}]}]}}'
  say "$diagnosed" "${d}T23:58:00.000Z" req_d1 5
  turn_end "$diagnosed" "${d}T23:59:00.000Z"
  say "$grows" "${d}T23:59:59.000Z" req_g1 5
  say "$subagent" "${d}T23:59:59.000Z" req_s1 5 "" "$side"
  TEAM_TOKENS_NOW=${d}T23:59:59Z run_bin -0 team-tokens export
  assert_equal "$output" "read 7 of 7 transcripts; no day file changed; 7 transcripts hold today's replies or time, left for a later export"
  TEAM_TOKENS_NOW=${next}T00:00:01Z
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 7 of 7 transcripts; wrote 1 day file and 1 time file"
  same_as_no_state

  # After it, each meets every part of the settled rule but its own: the calls' turn ended with no
  # result and a new one replied; so did the background calls' session; the idle one has only a
  # subagent's line, an older version's, and is idle still; the fourth has a new turn and still no
  # turn_duration line; the diagnosed one has a new turn and no edit; and the two replies have
  # grown, with no request after them.
  turn_end "$calls" "${next}T00:00:05.000Z"
  ask "$calls" "${next}T00:00:10.000Z"
  say "$calls" "${next}T00:00:20.000Z" req_c2 7
  ask "$background" "${next}T00:00:10.000Z"
  say "$background" "${next}T00:00:20.000Z" req_b2 7
  say "$idle" "${next}T00:00:20.000Z" req_i2 7 "" "$side"
  ask "$no_turn_end" "${next}T00:00:10.000Z"
  say "$no_turn_end" "${next}T00:00:20.000Z" req_n2 7
  ask "$diagnosed" "${next}T00:00:10.000Z"
  say "$diagnosed" "${next}T00:00:20.000Z" req_d2 7
  say "$grows" "${next}T00:00:02.000Z" req_g1 60
  say "$subagent" "${next}T00:00:02.000Z" req_s1 60 "" "$side"
  TEAM_TOKENS_NOW=${next}T00:01:00Z
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 7 of 7 transcripts"
  same_as_no_state

  # What each waited for comes, and changes its first day's row or reply.
  returned "$calls" "${next}T00:02:00.000Z" toolu_b
  returned "$calls" "${next}T00:02:01.000Z" toolu_a
  notify "$background" "${next}T00:02:00.000Z" toolu_y
  notify "$background" "${next}T00:02:01.000Z" toolu_x
  ask "$idle" "${next}T00:02:00.000Z" "<cross-session-message from=x>go"
  turn_end "$no_turn_end" "${next}T00:02:00.000Z"
  ask "$no_turn_end" "${next}T00:02:20.000Z"
  say "$diagnosed" "${next}T00:02:00.000Z" req_d3 7 '{"type":"tool_use","id":"toolu_e","name":"Edit","input":{"file_path":"/w/a.py"}}'
  returned "$diagnosed" "${next}T00:02:01.000Z" toolu_e
  say "$grows" "${next}T00:02:00.000Z" req_g1 120
  say "$grows" "${next}T00:02:10.000Z" req_g2 9
  say "$subagent" "${next}T00:02:00.000Z" req_s1 120 "" "$side"
  say "$subagent" "${next}T00:02:10.000Z" req_s2 9 "" "$side"
  cp -R "$usage" "$BATS_TEST_TMPDIR/before"
  TEAM_TOKENS_NOW=${next}T00:03:00Z
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 7 of 7 transcripts; wrote 1 day file and 1 time file"
  # Each of the five launched sessions' rows changed, and both replies.
  assert_equal "$(diff <(jq -c . "$BATS_TEST_TMPDIR/before/time/$d.jsonl") <(jq -c . "$usage/time/$d.jsonl") | grep -c '^>')" 5
  assert_equal "$(jq -r 'select(.output == 120) | .request' "$usage/$d.jsonl" | paste -sd ' ')" "req_g1 req_s1"
  same_as_no_state

  # Now all seven are settled: more turns are not read, and the first day's files stay right.
  for file in "$calls" "$background" "$idle" "$no_turn_end" "$diagnosed" "$grows" "$subagent"; do
    n=$((n + 1))
    ask "$file" "${next}T00:05:00.000Z"
    say "$file" "${next}T00:05:10.000Z" "req_z$n" 11 "" "$([[ $file != "$subagent" ]] || echo "$side")"
    turn_end "$file" "${next}T00:05:20.000Z"
  done
  TEAM_TOKENS_NOW=${next}T00:06:00Z
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 7 transcripts; no day file changed; 7 transcripts hold today's replies or time, left for a later export"
  same_as_no_state

  # The next day's first export writes the second day, and the one after it reads none.
  TEAM_TOKENS_NOW=2026-11-16T00:00:01Z
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 7 of 7 transcripts; wrote 1 day file and 1 time file"
  same_as_no_state
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 7 transcripts; no day file changed"
}

@test "a transcript holding today's replies is read again when unsettled and changed, or smaller, or the day moves on" {
  local file=$chain_dir/c5c5c5c5-0000-4000-8000-000000000005.jsonl today=2026-11-15 hold="1 transcript holds today's replies or time, left for a later export"
  say "$file" 2026-11-14T23:59:59.000Z req_g1 5
  say "$file" "${today}T00:00:01.000Z" req_g1 60
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 4 of 4 transcripts"
  # Unsettled: unchanged, then changed.
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 4 transcripts; no day file changed; $hold"
  say "$file" "${today}T00:00:10.000Z" req_g2 9
  run_bin -0 team-tokens export
  assert_equal "$output" "read 1 of 4 transcripts; no day file changed; $hold"
  # Settled: unchanged, then changed.
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 4 transcripts; no day file changed; $hold"
  cp "$HOME/.claude/projects/$file" "$BATS_TEST_TMPDIR/read"
  say "$file" "${today}T00:00:20.000Z" req_g3 9
  say "$file" "${today}T00:00:30.000Z" req_g4 9
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 4 transcripts; no day file changed; $hold"
  # Smaller than when it was last looked at, though not than when it was last read.
  { cat "$BATS_TEST_TMPDIR/read" && tail -n 1 "$HOME/.claude/projects/$file"; } >"$BATS_TEST_TMPDIR/shrunk"
  cp "$BATS_TEST_TMPDIR/shrunk" "$HOME/.claude/projects/$file"
  run_bin -0 team-tokens export
  assert_equal "$output" "read 1 of 4 transcripts; no day file changed; $hold"
  # The day to write moved on, by --through-now and by the clock.
  run_bin -0 team-tokens export --through-now
  assert_equal "$output" "usage/home-pc/$today.jsonl: 2 replies, 2 new
read 1 of 4 transcripts; wrote 1 day file"
  say "$file" "${today}T12:00:01.000Z" req_g5 9
  run_bin -0 team-tokens export
  assert_equal "$output" "read 1 of 4 transcripts; no day file changed; $hold"
  TEAM_TOKENS_NOW=2026-11-16T00:00:01Z run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/$today.jsonl: 3 replies, 1 new
read 1 of 4 transcripts; wrote 1 day file"
}

@test "an older line and a name added to a settled transcript are in its day's file after the next day's first export" {
  local session=c5c5c5c5-0000-4000-8000-000000000005 d=2026-11-14 today=2026-11-15
  local file=$chain_dir/$session.jsonl transcripts=4
  say "$file" "${d}T10:00:00.000Z" req_g1 5
  say "$file" "${today}T00:00:10.000Z" req_g2 9
  run_bin -0 team-tokens export
  say "$file" "${d}T11:00:00.000Z" req_late 7
  entry "$file" "${today}T00:00:20.000Z" '{"type":"agent-name","agentName":"assistant"}'
  run_bin -0 team-tokens export
  assert_contains "$output" "read 0 of 4 transcripts; no day file changed"
  assert_equal "$(jq -c '[.request, .name]' "$usage/$d.jsonl")" '["req_g1",null]'
  TEAM_TOKENS_NOW=2026-11-16T00:00:01Z
  run_bin -0 team-tokens export
  assert_equal "$(jq -c '[.request, .name]' "$usage/$d.jsonl")" '["req_g1","assistant"]
["req_late","assistant"]'
  same_as_no_state
}

@test "an export stopped before it writes its state, then run again, leaves the files of one clean run" {
  local file=$chain_dir/c1c1c1c1-0000-4000-8000-000000000001.jsonl transcripts=4
  launch_session "${file##*/}"
  ask "$file" 2026-11-14T10:00:00.000Z
  say "$file" 2026-11-14T10:00:10.000Z req_c1 5
  turn_end "$file" 2026-11-14T10:00:20.000Z
  TEAM_TOKENS_NOW=2026-11-14T12:00:00Z run_bin -0 team-tokens export
  # The day files are written, and the state's directory refuses the state.
  chmod a-w "${scan%/*}"
  run_bin -1 --separate-stderr team-tokens export
  chmod u+w "${scan%/*}"
  assert_contains "$stderr" "team-tokens: cannot export: "
  [[ -e $usage/2026-11-14.jsonl && -e $usage/time/2026-11-14.jsonl ]]
  say "$file" 2026-11-14T10:00:20.000Z req_c2 6
  run_bin -0 team-tokens export
  assert_contains "${lines[-1]}" "read 1 of 4 transcripts; wrote 1 day file"
  same_as_no_state
}

@test "a ledger line with no \"launch\" in it is not parsed, and the sessions launched are the same" {
  time_fixture
  run_bin -0 team-tokens time
  local rows=$output
  [[ $rows == *"$dddd"* ]]
  # A line nested too deep for the parser stops an export that parses it; and lines that hold the
  # word but launch nothing, with a launch spaced as another writer's.
  python3 -c 'print("[" * 200000)' >>"$TEAM_HOME/ledger.jsonl"
  printf '%s\n' '{"task":"T1","event":"note","text":"launch","session":"eeeeeeee"}' \
    '{"task":"T1","event":"note","kind":"launch","session":"eeeeeeee"}' >>"$TEAM_HOME/ledger.jsonl"
  sed -i 's/"event":"launch"/"event" : "launch"/' "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$output" "$rows"
}

@test "TEAM_TOKENS_NOW that is no UTC time is refused" {
  local now
  for now in yesterday 2026-13-01T00:00:00Z; do
    TEAM_TOKENS_NOW=$now run_bin -2 --separate-stderr team-tokens export
    assert_equal "$stderr" "team-tokens: TEAM_TOKENS_NOW \"$now\" is not a UTC time like 2026-10-22T01:00:00Z"
  done
  [[ ! -e $TEAM_HOME/usage ]]
}

@test "a time day file written before the counts reads as having none, until the next export fills them in, once" {
  counts_fixture
  run_bin -0 team-tokens export
  local after day
  after=$(cat "$TEAM_HOME/$time_day"/*.jsonl)
  for day in 2026-10-20 2026-10-21; do
    jq -c 'del(.counts)' "$TEAM_HOME/$time_day/$day.jsonl" >"$BATS_TEST_TMPDIR/day"
    mv "$BATS_TEST_TMPDIR/day" "$TEAM_HOME/$time_day/$day.jsonl"
  done
  jq '.version = 7' "$scan" >"$BATS_TEST_TMPDIR/scan" && mv "$BATS_TEST_TMPDIR/scan" "$scan"
  # The 20th's row stands as its file has it; the 21st, the last file's day, is read live.
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '[.day, has("counts")]' <<<"$output")" '["2026-10-20",false]
["2026-10-21",true]'
  run_bin -0 team-tokens export
  assert_equal "$output" "usage/home-pc/time/2026-10-20.jsonl: 1 session, 0 new
usage/home-pc/time/2026-10-21.jsonl: 1 session, 0 new
read 1 of 1 transcripts; wrote 2 time files"
  assert_equal "$(cat "$TEAM_HOME/$time_day"/*.jsonl)" "$after"
  local before
  before=$(fingerprint "$TEAM_HOME" "$scan")
  run_bin -0 team-tokens export
  assert_equal "$output" "read 0 of 1 transcripts; no day file changed"
  assert_equal "$(fingerprint "$TEAM_HOME" "$scan")" "$before"
}

@test "time prints every machine's time day files and this machine's live rows from its last one on" {
  time_fixture
  local ffff=ffffffff-6666-4666-8666-666666666666
  mkdir -p "$TEAM_HOME/usage/laptop/time" "$TEAM_HOME/$time_day"
  time_row laptop "$ffff" 2026-10-19 2026-10-19T08:00:00.000Z 7 >"$TEAM_HOME/usage/laptop/time/2026-10-19.jsonl"
  # This machine's files: the 20th's row of dddddddd, before its last file, stands as written; the
  # 21st's is replaced by the live one, and a session with no transcript left keeps its row.
  time_row home-pc "$dddd" 2026-10-20 2026-10-20T10:00:00.000Z 1 >"$TEAM_HOME/$time_day/2026-10-20.jsonl"
  { time_row home-pc "$dddd" 2026-10-21 2026-10-21T00:00:00.000Z 2 && time_row home-pc "$ffff" 2026-10-21 2026-10-21T01:00:00.000Z 3; } >"$TEAM_HOME/$time_day/2026-10-21.jsonl"
  run_bin -0 --separate-stderr team-tokens time
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '[.day, .machine, .session[:8], .keys.model.seconds]' <<<"$output")" '["2026-10-19","laptop","ffffffff",7]
["2026-10-20","home-pc","dddddddd",1]
["2026-10-21","home-pc","dddddddd",31.8]
["2026-10-21","home-pc","ffffffff",3]'
  run_bin -0 team-tokens time --since 2026-10-20T12:00Z --until 2026-10-21T00:00Z
  assert_equal "$(jq -c '[.day, .session[:8]]' <<<"$output")" '["2026-10-20","dddddddd"]
["2026-10-21","dddddddd"]
["2026-10-21","ffffffff"]'
  run_bin -0 team-tokens time --until 2026-10-19T23:59Z
  assert_equal "$(jq -c '[.day, .machine]' <<<"$output")" '["2026-10-19","laptop"]'
  # With no file of its own, this machine's rows are all live.
  rm -r "${TEAM_HOME:?}/$time_day"
  run_bin -0 team-tokens time
  assert_equal "$(jq -c '[.day, .machine, .keys.model.seconds]' <<<"$output")" '["2026-10-19","laptop",7]
["2026-10-20","home-pc",53.9]
["2026-10-21","home-pc",31.8]'
}

@test "a time day file line that is no time row is refused in one line" {
  time_fixture
  mkdir -p "$TEAM_HOME/$time_day"
  echo '{"day":"2026-10-20"}' >"$TEAM_HOME/$time_day/2026-10-20.jsonl"
  run_bin -1 --separate-stderr team-tokens time
  assert_equal "$stderr" "team-tokens: cannot read the time: $TEAM_HOME/$time_day/2026-10-20.jsonl holds a line that is no time row; fix or remove it"
  run_bin -1 --separate-stderr team-tokens export
  assert_equal "$stderr" "team-tokens: cannot export: $TEAM_HOME/$time_day/2026-10-20.jsonl holds a line that is no time row; fix or remove it"
  # The report reads the ledger strictly, so it gets one with no line that is no event.
  : >"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-tokens
  assert_equal "$stderr" "team-tokens: cannot read the time: $TEAM_HOME/$time_day/2026-10-20.jsonl holds a line that is no time row; fix or remove it"
}

@test "a time day file's rows change no table of the report but the language servers one" {
  report_fixture
  report_json
  local without=$json
  mkdir -p "$TEAM_HOME/usage/home-pc/time"
  printf '{"day":"2026-10-20","machine":"home-pc","session":"b1b1b1b1","first":"2026-10-20T09:10:00.000Z","last":"2026-10-20T09:50:00.000Z","keys":{"tool Read":{"seconds":1,"calls":3,"longest":1}},"waits":[],"counts":{"search_calls":2}}\n' >"$TEAM_HOME/usage/home-pc/time/2026-10-20.jsonl"
  report_json
  assert_equal "$(q '[.outcomes.language_servers[] | [.role, .read_calls_per_session, .search_calls_per_session]]')" '[["builder",3,2]]'
  assert_equal "$(q 'del(.outcomes.language_servers)')" "$(jq -c 'del(.outcomes.language_servers)' <<<"$without")"
}

# The language servers table's fixture, fixtures/team-tokens/language-servers/: a ledger, two
# machines' time day files and this machine's costs.jsonl, with no transcript and no reply, so a
# report of it names its --since. In the window, agent-team's but for T4 (conventioner):
# - T1's planner a1 ([lsp]): 5 LSP, 4 Read and 3 search calls, and a second day's row from before
#   the counts (9 LSP, 90 Read), which counts nothing; its cost line, by its full id, 1.5 GiB;
# - [lsp] builders: T1's b1 over two days (3 LSP, 6 Read, 1 search, .py and .sh edits, 5 sets, 3
#   acted on, 2 with an error, 1 acted on; cost lines of 1, 2 and 1 GiB), T1's b3 (1 LSP, edits of
#   .sh and of no extension; 4 GiB) and b4 (3 Read, 1 search; 9 GiB) and, on the laptop, T3's b2
#   (3 Read, 2 searches, a .ts edit, no diagnostic, no cost line);
# - T2's builders with no toolkit: c1 (10 Read, 8 searches, a .md edit, 2 sets; a cost line whose
#   peak is no number), c2, whose one row is from before the counts, and c3, with no row;
# - T4's reviewer d1 ([lsp, browser, lsp], 6 Read, 2 searches); and T0's builder e1 and T1's ops
#   e2, in no row.
# costs.jsonl also has lines naming no session: a builder's, one from before the window and an ops
# session's; a gate's; and two that are no cost line.
servers_fixture() {
  rm -r "${HOME:?}/.claude/projects"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/language-servers/usage" "$TEAM_HOME/usage"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/language-servers/ledger.jsonl" "$TEAM_HOME/ledger.jsonl"
  costs=$HOME/.local/state/agent-team/capacity/costs.jsonl
  mkdir -p "${costs%/*}"
  cp "$BATS_TEST_DIRNAME/fixtures/team-tokens/language-servers/costs.jsonl" "$costs"
}

# The rows of the last report_json's language servers list, each as [role, project, toolkits,
# sessions], one per line.
servers_rows() {
  q '.outcomes.language_servers[] | [.role, .project, (.toolkits | join("+")), .sessions]'
}

@test "the report gives each role, project and toolkits' use of the language servers, its diagnostics and memory" {
  servers_fixture
  report_json --since 2026-10-20T00:00Z
  assert_equal "$(q '.outcomes.language_servers[]')" \
    '{"role":"builder","project":"agent-team","toolkits":[],"sessions":1,"lsp_sessions":0,"lsp_share":0,"lsp_calls":0,"lsp_calls_per_session":0,"read_calls_per_session":10,"search_calls_per_session":8,"served_edit_sessions":0,"diagnosed_sessions":0,"diagnosed_share":null,"diagnostic_sets":2,"diagnostic_sets_per_session":2,"diagnostic_sets_acted":0,"diagnostic_sets_acted_per_session":0,"error_sets":0,"error_sets_per_session":0,"error_sets_acted":0,"error_sets_acted_per_session":0,"memory_sessions":0,"memory_median_gib":null,"memory_max_gib":null}
{"role":"builder","project":"agent-team","toolkits":["lsp"],"sessions":4,"lsp_sessions":2,"lsp_share":0.5,"lsp_calls":4,"lsp_calls_per_session":1,"read_calls_per_session":3,"search_calls_per_session":1,"served_edit_sessions":2,"diagnosed_sessions":1,"diagnosed_share":0.5,"diagnostic_sets":5,"diagnostic_sets_per_session":1.25,"diagnostic_sets_acted":3,"diagnostic_sets_acted_per_session":0.75,"error_sets":2,"error_sets_per_session":0.5,"error_sets_acted":1,"error_sets_acted_per_session":0.25,"memory_sessions":3,"memory_median_gib":4,"memory_max_gib":9}
{"role":"planner","project":"agent-team","toolkits":["lsp"],"sessions":1,"lsp_sessions":1,"lsp_share":1,"lsp_calls":5,"lsp_calls_per_session":5,"read_calls_per_session":4,"search_calls_per_session":3,"served_edit_sessions":0,"diagnosed_sessions":0,"diagnosed_share":null,"diagnostic_sets":0,"diagnostic_sets_per_session":0,"diagnostic_sets_acted":0,"diagnostic_sets_acted_per_session":0,"error_sets":0,"error_sets_per_session":0,"error_sets_acted":0,"error_sets_acted_per_session":0,"memory_sessions":1,"memory_median_gib":1.5,"memory_max_gib":1.5}
{"role":"reviewer","project":"conventioner","toolkits":["browser","lsp"],"sessions":1,"lsp_sessions":0,"lsp_share":0,"lsp_calls":0,"lsp_calls_per_session":0,"read_calls_per_session":6,"search_calls_per_session":2,"served_edit_sessions":0,"diagnosed_sessions":0,"diagnosed_share":null,"diagnostic_sets":0,"diagnostic_sets_per_session":0,"diagnostic_sets_acted":0,"diagnostic_sets_acted_per_session":0,"error_sets":0,"error_sets_per_session":0,"error_sets_acted":0,"error_sets_acted_per_session":0,"memory_sessions":0,"memory_median_gib":null,"memory_max_gib":null}'
  assert_equal "$(q '.outcomes.language_servers_note')" '{"without_counts":1,"unnamed_costs":1,"costs_error":null}'
}

@test "the language servers table prints as text after the reviewer toolkits table, its notes under it" {
  servers_fixture
  run_bin -0 team-tokens --since 2026-10-20T00:00Z --until 2026-10-21T16:00Z
  section=${output#*$'\n'"Reviewer launches by toolkits"}
  section=${section%%$'\n\n'"## Relaunches"$'\n'*}
  section=${section#*$'\n'"Language servers by toolkits"}
  assert_contains "${section%%$'\n\n'*}" "acted on when edited after, an upper bound, since that edit may have been for something else; a diagnostic's shape was read from Claude Code's binary and never seen in a real transcript;"
  assert_equal "${section#*$'\n\n'}" "| Role | Project | Toolkits | Sessions | LSP sessions | LSP share | LSP calls | Per session | Reads per session | Searches per session | Served edits | Diagnosed | Diagnosed share | Sets | Per session | Acted | Per session | Error sets | Per session | Errors acted | Per session | Memory of | Median GiB | Max GiB |
| - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - | - |
| builder | agent-team | none | 1 | 0 | 0.0% | 0 | 0.00 | 10.0 | 8.0 | 0 | 0 | - | 2 | 2.0 | 0 | 0.00 | 0 | 0.00 | 0 | 0.00 | 0 | - | - |
| builder | agent-team | lsp | 4 | 2 | 50.0% | 4 | 1.0 | 3.0 | 1.0 | 2 | 1 | 50.0% | 5 | 1.2 | 3 | 0.75 | 2 | 0.50 | 1 | 0.25 | 3 | 4.0 | 9.0 |
| planner | agent-team | lsp | 1 | 1 | 100.0% | 5 | 5.0 | 4.0 | 3.0 | 0 | 0 | - | 0 | 0.00 | 0 | 0.00 | 0 | 0.00 | 0 | 0.00 | 1 | 1.5 | 1.5 |
| reviewer | conventioner | browser+lsp | 1 | 0 | 0.0% | 0 | 0.00 | 6.0 | 2.0 | 0 | 0 | - | 0 | 0.00 | 0 | 0.00 | 0 | 0.00 | 0 | 0.00 | 0 | - | - |

Left out: 1 session whose time rows were exported before they had counts.
No memory for the sessions of 1 cost line that names no session."
  # Every session of the table has its memory, so the line that names none is no matter.
  run_bin -0 team-tokens --since 2026-10-21T00:00Z --until 2026-10-21T16:00Z --task T1
  assert_contains "$output" "| builder | agent-team | lsp | 2 |"
  [[ $output != *"No memory"* ]]
  # With nothing to leave out and every cost line naming its session, no note.
  rm "$TEAM_HOME/usage/home-pc/time/2026-10-20.jsonl"
  sed -i '/"counts":/!d' "$TEAM_HOME/usage/home-pc/time/2026-10-21.jsonl"
  sed -i '/"kind":"session/!d; /"session":/!d' "$costs"
  run_bin -0 team-tokens --since 2026-10-20T00:00Z --until 2026-10-21T16:00Z
  assert_contains "$output" "| builder | agent-team | lsp | 4 |"
  [[ $output != *"Left out:"* && $output != *"No memory"* ]]
  run_bin -0 team-tokens --help
  assert_contains "$output" $'\n'"  Language servers by toolkits"$'\n'
  assert_contains "$output" "language_servers [{role,"
  # The header wraps its lines.
  output=$(tr -s '# \n' ' ' <<<"$output")
  assert_contains "$output" "those acted on (edited again after, an upper bound, since that edit may have been for something else)"
  assert_contains "$output" "A diagnostic's shape was read from Claude Code's binary and never seen in a real transcript"
}

@test "with costs.jsonl missing or unreadable the language servers table has no memory, and says so" {
  servers_fixture
  rm "$costs"
  report_json --since 2026-10-20T00:00Z
  assert_equal "$(q '[.outcomes.language_servers[] | .memory_sessions, .memory_median_gib, .memory_max_gib] | unique')" '[null,0]'
  assert_equal "$(q '.outcomes.language_servers_note')" '{"without_counts":1,"unnamed_costs":0,"costs_error":"No such file or directory"}'
  run_bin -0 team-tokens --since 2026-10-20T00:00Z --until 2026-10-21T16:00Z
  assert_contains "$output" $'\n'"No memory: cannot read ~/.local/state/agent-team/capacity/costs.jsonl (No such file or directory)."
  # A directory in its place cannot be read either, whoever runs the test.
  mkdir "$costs"
  report_json --since 2026-10-20T00:00Z
  assert_equal "$(q '.outcomes.language_servers_note.costs_error')" '"Is a directory"'
}

@test "--task, --since, --until and --machine narrow the language servers table" {
  servers_fixture
  report_json --since 2026-10-20T00:00Z --task T1
  assert_equal "$(servers_rows)" '["builder","agent-team","lsp",3]
["planner","agent-team","lsp",1]'
  assert_equal "$(q '.outcomes.language_servers_note.without_counts')" 0
  report_json --since 2026-10-20T00:00Z --machine laptop
  assert_equal "$(servers_rows)" '["builder","agent-team","lsp",1]'
  # b1 and the planner launched before --since.
  report_json --since 2026-10-21T00:00Z
  assert_equal "$(servers_rows)" '["builder","agent-team","lsp",3]
["reviewer","conventioner","browser+lsp",1]'
  # b1's second day is after --until, and so are the launches of the 21st.
  report_json --since 2026-10-20T00:00Z --until 2026-10-20T23:00Z
  assert_equal "$(servers_rows)" '["builder","agent-team","",1]
["builder","agent-team","lsp",1]
["planner","agent-team","lsp",1]'
  assert_equal "$(q '.outcomes.language_servers[1] | [.lsp_calls, .diagnostic_sets]')" '[2,4]'
  report_json --since 2026-10-20T00:00Z --task T9
  assert_equal "$(q '.outcomes.language_servers')" '[]'
}

@test "the language servers table reads this machine's transcripts from its last time day file on" {
  # The fixture's replies name no model, which the report warns of on stderr.
  counts_fixture
  run_bin -0 --separate-stderr team-tokens --since 2026-10-20T00:00Z --json
  json=$output
  # Both days are live: 13 files diagnosed, 6 of them edited after.
  assert_equal "$(q '.outcomes.language_servers[] | [.role, .toolkits, .sessions, .served_edit_sessions, .diagnosed_share, .diagnostic_sets, .diagnostic_sets_acted, .error_sets, .error_sets_acted]')" \
    '["builder",["lsp"],1,1,1,13,6,9,5]'
  run_bin -0 team-tokens export
  jq -c '.counts.diagnostic_sets = 1' "$TEAM_HOME/$time_day/2026-10-20.jsonl" >"$BATS_TEST_TMPDIR/day"
  mv "$BATS_TEST_TMPDIR/day" "$TEAM_HOME/$time_day/2026-10-20.jsonl"
  run_bin -0 --separate-stderr team-tokens --since 2026-10-20T00:00Z --json
  json=$output
  assert_equal "$(q '.outcomes.language_servers[].diagnostic_sets')" 3
}

@test "the served extensions are those of every toolkit of the checkout that declares a language server" {
  servers_fixture
  code_checkout
  local kit
  # The checkout's own toolkits, and one of each other form; .sh, .rst, .yml and .toml are only
  # theirs.
  for kit in file-form path-form array-form empty; do
    cp -R "$BATS_TEST_DIRNAME/fixtures/load-check-lsp/$kit" "$CODE_CHECKOUT/toolkits/$kit"
  done
  mkdir -p "$CODE_CHECKOUT/toolkits/broken/.claude-plugin"
  echo '{"lspServers":' >"$CODE_CHECKOUT/toolkits/broken/.claude-plugin/plugin.json"
  echo '{"a":{"extensionToLanguage":5},"b":{"extensionToLanguage":[7]},"c":3}' >"$CODE_CHECKOUT/toolkits/broken/.lsp.json"
  served() {
    jq -c --arg ext "$1" 'if .session[:4] == "c1c1" then .counts.edits = {($ext): 1} else . end' \
      "$BATS_TEST_DIRNAME/fixtures/team-tokens/language-servers/usage/home-pc/time/2026-10-20.jsonl" >"$TEAM_HOME/usage/home-pc/time/2026-10-20.jsonl"
    report_json --since 2026-10-20T00:00Z --task T2
    q '.outcomes.language_servers[].served_edit_sessions'
  }
  local ext
  for ext in .py .tsx .rs .sh .rst .yml .toml; do
    assert_equal "$ext $(served "$ext")" "$ext 1"
  done
  assert_equal "$(served .go)" 0
  assert_equal "$(served "")" 0
  rm -r "${CODE_CHECKOUT:?}/toolkits/file-form"
  assert_equal "$(served .sh)" 0
}
