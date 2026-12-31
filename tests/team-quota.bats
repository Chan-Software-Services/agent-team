#!/usr/bin/env bats
# team-quota: the status line every session runs, which records Claude Code's rate_limits reading
# when it changes, and the status that reads the newest reading across machines.

load helpers/common

setup() {
  sandbox
  login_off_checkout
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  fixtures=$REPO_ROOT/tests/fixtures/quota
  state=$HOME/.local/state/agent-team/quota.json
  # Times are shown in Daniel's zone: UTC here with no zone.json, so the text is the same
  # everywhere.
  export TZ=UTC
}

# The status line for the fixture <name>: line <name>
line() {
  run_bin -0 --separate-stderr team-quota line <"$fixtures/$1.json"
}

# The day files of <machine>'s readings, one path per line under the team home.
day_files() {
  (cd "$TEAM_HOME" && find usage -path "usage/$1/quota/*" -type f | sort)
}

# Every reading of this machine's day files, without its time, one compact line each.
readings() {
  cat "$TEAM_HOME"/usage/home-pc/quota/*.jsonl 2>/dev/null | jq -c 'del(.at)'
}

# ago <minutes>: the UTC time that many minutes before now.
ago() {
  date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ
}

# from_now <hours>: the UTC time that many hours after now.
from_now() {
  date -u -d "@$(($(date +%s) + $1 * 3600))" +%FT%TZ
}

# week <jq filter>: <jq filter> of the week in the status's object on $output, one compact line.
week() {
  jq -c ".week | $1" <<<"$output"
}

# utc <epoch>: <epoch> as a reading's time is written.
utc() {
  date -u -d "@$1" +%FT%TZ
}

# forecast_is <JSON>: status --json's forecast, on one compact line, with nothing on stderr.
forecast_is() {
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c 'if has("forecast") then .forecast else "no key" end' <<<"$output")" "$1"
}

# week_from <used a day before> <used now> <hours to the reset>: day files holding those two
# readings of one week, and no other.
week_from() {
  local now resets
  now=$(date +%s) resets=$(utc $(($(date +%s) + $3 * 3600)))
  rm -rf "${TEAM_HOME:?}/usage"
  day_reading vps $((now - 60 - 86400)) "$1" "$resets"
  day_reading vps $((now - 60)) "$2" "$resets"
}

# day_file <machine> <at>: the path of <machine>'s day file of the time <at>, the file team-quota
# line appends a reading taken then to, its directory made.
day_file() {
  mkdir -p "$TEAM_HOME/usage/$1/quota"
  echo "$TEAM_HOME/usage/$1/quota/${2%%T*}.jsonl"
}

# reading <machine> <at> <seven_day used> [<five_hour used> [<Fable used>]]: a reading as team-quota
# line writes one, appended to <machine>'s day file of <at>, its windows resetting in a day.
reading() {
  local file reset
  file=$(day_file "$1" "$2") reset=$(from_now 24)
  jq -cn --arg m "$1" --arg at "$2" --argjson week "$3" --arg hour "${4:-}" --arg fable "${5:-}" --arg reset "$reset" \
    '{at: $at, machine: $m, windows: ({seven_day: {used: $week, resets_at: $reset}}
      + if $hour == "" then {} else {five_hour: {used: ($hour | tonumber), resets_at: $reset}} end),
      models: (if $fable == "" then [] else [{name: "Fable", used: ($fable | tonumber), resets_at: $reset}] end)}' \
    >>"$file"
}

# usage_reading <machine> <at> [<Fable used>]: a reading as team-quota usage writes one, appended
# to <machine>'s day file of <at> (or to the file <file> when given as a fourth argument), its
# windows and its Fable window, with no Fable window when <Fable used> is empty, resetting in a day.
usage_reading() {
  local file=${4:-} reset
  [[ -n $file ]] || file=$(day_file "$1" "$2")
  reset=$(from_now 24)
  jq -cn --arg m "$1" --arg at "$2" --arg fable "${3-96}" --arg reset "$reset" \
    '{at: $at, machine: $m, source: "usage", windows: {five_hour: {used: 23, resets_at: $reset}, seven_day: {used: 77, resets_at: $reset}},
      models: (if $fable == "" then [] else [{name: "Fable", used: ($fable | tonumber), resets_at: $reset}] end)}' \
    >>"$file"
}

# five_hour_reading <machine> <at> <five_hour used> [<source>]: a reading with no week and no model
# window, appended to <machine>'s day file of <at>, its window resetting in a day.
five_hour_reading() {
  jq -cn --arg m "$1" --arg at "$2" --argjson hour "$3" --arg source "${4:-}" --arg reset "$(from_now 24)" \
    '{at: $at, machine: $m} + (if $source == "" then {} else {source: $source} end)
      + {windows: {five_hour: {used: $hour, resets_at: $reset}}, models: []}' >>"$(day_file "$1" "$2")"
}

# status_says <reading> <model> <week>: status --json gives the windows reading and the model
# reading that <reading> and <model> name, each as "<machine> <at>", and the week that <week> does,
# as "<source> <used> <at>", or null for none; and status prints the lines that go with them. They
# are named by their times, as an age in minutes may move on while a loaded machine runs the test.
status_says() {
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -r '((.reading, .model_reading) | if . == null then "null" else "\(.machine) \(.at)" end),
    (.week | if . == null then "null" else "\(.source) \(.used) \(.at)" end)' <<<"$output")" "$1"$'\n'"$2"$'\n'"$3"
  run_bin -0 --separate-stderr team-quota status
  assert_equal "$stderr" ""
  assert_contains "${lines[0]}" "read on ${1% *} "
  assert_contains "$output" "model windows: none$([[ $2 != null ]] || echo " read yet")"
}

# claude_stub: put on PATH a claude that answers as Claude Code's stream-json control protocol does:
# it prints a line of its own and one that is not JSON, then, for each line read on stdin, answers
# an initialize with a success and a get_usage with the fixture $QUOTA_ANSWER (a control_response's
# response member) given the request's id. It records its start's epoch second in
# $STUB_CALLS/claude.started, then waits $QUOTA_STUB_DELAY seconds (none unless set), its open
# descriptors in claude.fds (where there is a /proc), its working directory and how many entries
# that held in claude.cwd and claude.entries, and each stdin line in claude.stdin; the stub records
# its arguments in claude.log.
claude_stub() {
  stub_script claude <<'EOF'
date -u +%s >"$STUB_CALLS/claude.started"
sleep "${QUOTA_STUB_DELAY:-0}"
pwd >"$STUB_CALLS/claude.cwd"
if [[ -d /proc/$$/fd ]]; then ls -l "/proc/$$/fd" >"$STUB_CALLS/claude.fds"; fi
shopt -s nullglob dotglob
entries=(*)
echo "${#entries[@]}" >"$STUB_CALLS/claude.entries"
echo '{"type":"system","subtype":"status","status":null}'
echo 'not json'
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$STUB_CALLS/claude.stdin"
  case $(jq -r .request.subtype <<<"$line") in
    initialize)
      jq -c '{type: "control_response", response: {subtype: "success", request_id, response: {commands: [], models: []}}}' <<<"$line"
      ;;
    get_usage)
      jq -c --slurpfile answer "$QUOTA_ANSWER" '{type: "control_response", response: ($answer[0] + {request_id})}' <<<"$line"
      ;;
  esac
done
EOF
}

# usage <fixture> [<arg>...]: team-quota usage <arg>..., with the stub claude answering the fixture
# <fixture>.
usage() {
  claude_stub
  QUOTA_ANSWER=$fixtures/$1.json run_bin --separate-stderr team-quota usage "${@:2}"
}

# usage_failed <why>: the last usage call failed as the spec words <why>: exit 1, its line, nothing
# on stderr, and the attempt record ok false with that why.
usage_failed() {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  assert_equal "$status" 1
  assert_equal "$output" "model windows not read: $1"
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '{ok, why}' "$attempt")" "$(jq -cn --arg why "$1" '{ok: false, why: $why}')"
  [[ $(jq -r .at "$attempt") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  [[ ! -e $attempt.tmp ]]
}

# aged_attempt <minutes> [<seconds>]: the attempt record's at moved to that many minutes (and
# seconds) ago.
aged_attempt() {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  jq -c --arg at "$(date -u -d "@$(($(date +%s) - $1 * 60 - ${2:-0}))" +%FT%TZ)" '.at = $at' "$attempt" >"$attempt.aged"
  mv "$attempt.aged" "$attempt"
}

# path_without <cmd>: PATH with each of its directories that holds <cmd> replaced by a directory
# of this test's own linking every other entry of it, so <cmd> is on it nowhere.
path_without() {
  local dir out='' i=0 entry
  local -a dirs
  IFS=: read -r -a dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    if [[ -e $dir/$1 ]]; then
      i=$((i + 1))
      mkdir -p "$BATS_TEST_TMPDIR/path-without/$i"
      for entry in "$dir"/*; do
        [[ ${entry##*/} == "$1" ]] || ln -s "$entry" "$BATS_TEST_TMPDIR/path-without/$i/"
      done
      dir=$BATS_TEST_TMPDIR/path-without/$i
    fi
    out+=:$dir
  done
  printf '%s\n' "${out#:}"
}

@test "--help prints the header" {
  run_bin -0 team-quota --help
  assert_contains "$output" "Usage: team-quota line"
  assert_contains "$output" "team-quota usage"
  assert_contains "$output" "model_reading"
  assert_contains "$output" "week is how much of the week is used"
  # The failures' whys, the attempt record, --if-due, the exit codes and the test seam.
  local part
  for part in "team-quota usage [--if-due]" "claude is not on the PATH" "Claude Code gave no get_usage answer" \
    "Claude Code exited <rc> before its get_usage answer" "refused get_usage: <its
error text>" "[redacted]" \
    "holds no rate limits" "holds no model_scoped" "know (<field>)" "quota-usage.json" \
    "ok false with why" "QUOTA_USAGE_EVERY_MINUTES" "another usage read is running" "75 another usage read" \
    "TEAM_QUOTA_USAGE_SECONDS, a test seam"; do
    assert_contains "$output" "$part"
  done
  # The status line gives no model window, so the header no longer waits for it to.
  [[ $output != *"models stays empty until"* ]]
}

@test "a malformed command line is a usage error" {
  run_bin -2 team-quota
  run_bin -2 team-quota sideways
  run_bin -2 team-quota status --yaml
  run_bin -2 team-quota usage --sideways
  run_bin -2 team-quota usage --if-due --if-due
  run_bin -2 team-quota usage --if-due now
  [[ ! -e $STUB_CALLS/claude.log ]]
}

@test "reproduction: the status line's reading holds no model window, and team-quota usage reads Fable's own week" {
  # The status line input as Claude Code 2.1.325 gives it: the week alone, no model window.
  line week-only
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '.windows | map(.name)' <<<"$output")" '["seven_day"]'
  # Claude Code's get_usage answer, as /usage reads it, gives Fable's own week.
  usage usage-good
  assert_equal "$status" 0
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '.windows | map({name, used})' <<<"$output")" \
    '[{"name":"five_hour","used":23},{"name":"seven_day","used":77},{"name":"model:Fable","used":96}]'
}

@test "usage records a good answer's five-hour and weekly windows and its model windows, and nothing else" {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  # The status line's state file, which usage never writes.
  line full
  local before today
  before=$(<"$state") today=$(date -u +%F)
  rm "$TEAM_HOME/usage/home-pc/quota/$today.jsonl"
  usage usage-good
  assert_equal "$status" 0
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00)"
  assert_equal "$stderr" ""
  # One reading, in today's day file.
  assert_equal "$(day_files home-pc)" "usage/home-pc/quota/$today.jsonl"
  assert_equal "$(readings)" '{"machine":"home-pc","source":"usage","windows":{"five_hour":{"used":23,"resets_at":"2036-11-10T14:00:00Z"},"seven_day":{"used":77,"resets_at":"2036-11-14T18:00:00Z"}},"models":[{"name":"Fable","used":96,"resets_at":"2036-11-17T14:00:00Z"}]}'
  local file=$TEAM_HOME/usage/home-pc/quota/$today.jsonl
  [[ $(jq -r .at "$file") =~ ^${today}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  assert_equal "$(jq -r 'keys_unsorted | join(" ")' "$file")" "at machine source windows models"
  # No spend figure, no other window, no account data.
  local text
  text=$(<"$file")
  for figure in 1234.5 987.65 5000 seven_day_sonnet extra_usage max; do
    [[ $text != *"$figure"* ]] || { echo "the reading holds $figure" >&2; return 1; }
  done
  # The attempt record holds the same reading.
  assert_equal "$(jq -c '{ok, why}' "$attempt")" '{"ok":true,"why":null}'
  assert_equal "$(jq -c .reading "$attempt")" "$(jq -c . "$file")"
  [[ $(jq -r .at "$attempt") =~ ^${today}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  [[ ! -e $attempt.tmp ]]
  # The status line's state file is untouched.
  assert_equal "$(<"$state")" "$before"
}

@test "usage starts one headless Claude Code with the spec's flags, in an empty directory it removes, and asks get_usage after initialize" {
  # The stub waits a second after its start, so an at taken after the exchange is a later second.
  QUOTA_STUB_DELAY=1 usage usage-good
  assert_equal "$status" 0
  assert_equal "$(wc -l <"$STUB_CALLS/claude.log")" 1
  assert_equal "$(<"$STUB_CALLS/claude.log")" \
    '["-p","--input-format","stream-json","--output-format","stream-json","--verbose","--no-session-persistence","--strict-mcp-config","--settings","{\"disableAllHooks\": true, \"remoteControlAtStartup\": false}"]'
  local cwd
  cwd=$(<"$STUB_CALLS/claude.cwd")
  assert_equal "$(<"$STUB_CALLS/claude.entries")" 0
  [[ $cwd != "$PWD" && $cwd != "$HOME" ]]
  [[ ! -e $cwd ]]
  assert_equal "$(jq -c . "$STUB_CALLS/claude.stdin")" \
    "$(printf '%s\n' '{"type":"control_request","request_id":"team-quota-init","request":{"subtype":"initialize"}}' \
      '{"type":"control_request","request_id":"team-quota-usage","request":{"subtype":"get_usage","skip_behaviors":true}}')"
  # The attempt's at is the time the read began, never after Claude Code started.
  (($(jq -r '.at | fromdateiso8601' "$HOME/.local/state/agent-team/quota-usage.json") <= $(<"$STUB_CALLS/claude.started")))
  # Claude Code inherits no descriptor of the usage lock, so nothing it leaves running holds the
  # lock past the read (read from /proc, where there is one).
  if [[ -e $STUB_CALLS/claude.fds ]]; then
    ! grep -F quota-usage.lock "$STUB_CALLS/claude.fds" || { echo "Claude Code holds the usage lock" >&2; return 1; }
  fi
}

@test "usage records an answer with model_scoped empty as a reading with no model window, and status says so" {
  usage usage-no-models
  assert_equal "$status" 0
  assert_equal "$output" "model windows read: none, Claude Code's answer gives no model's own week"
  assert_equal "$(readings)" '{"machine":"home-pc","source":"usage","windows":{"seven_day":{"used":77,"resets_at":"2036-11-14T18:00:00Z"}},"models":[]}'
  local note="model windows: none, Claude Code's usage read 0 min ago on home-pc gives no model's own week; a rule on a model's week falls back to seven_day"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map(.name)), model_fresh, model_note}' <<<"$output")" \
    "{\"windows\":[\"seven_day\"],\"model_fresh\":true,\"model_note\":\"$note\"}"
  run_bin -0 team-quota status
  assert_equal "${lines[-1]}" "$note"
}

@test "with no team home, or no machine name, the usage reading is in the attempt record alone and status shows it" {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  rm -rf "${TEAM_HOME:?}"
  usage usage-good
  assert_equal "$status" 0
  assert_equal "$stderr" ""
  [[ ! -e $TEAM_HOME ]]
  assert_equal "$(jq -r '.reading.machine, .reading.source' "$attempt")" $'home-pc\nusage'
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '{machine: .reading.machine, model_fresh, windows: (.windows | map(.name))}' <<<"$output")" \
    '{"machine":"home-pc","model_fresh":true,"windows":["five_hour","seven_day","model:Fable"]}'
  # No machine name: the reading's machine is null, and no team home file is written.
  mkdir -p "$TEAM_HOME"
  rm "$HOME/.config/agent-team/machine" "$attempt"
  usage usage-good
  assert_equal "$status" 0
  assert_equal "$(jq -r .reading.machine "$attempt")" null
  assert_equal "$(find "$TEAM_HOME" -path '*/quota/*')" ""
  run_bin -0 team-quota status
  assert_equal "${lines[0]}" "read on an unnamed machine 0 min ago"
  assert_equal "${lines[-1]}" "model:Fable 96% (resets Mon 14:00), past 90%; read 0 min ago"
}

@test "status shows a fresh model reading beside a newer status line reading, the model window with its own age" {
  usage_reading home-pc "$(ago 4)"
  reading home-pc "$(ago 1)" 61 25
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{machine: .reading.machine, source: .reading.source, age_minutes, model_age_minutes, model_fresh, model_problem, model_note}' <<<"$output")" \
    '{"machine":"home-pc","source":null,"age_minutes":1,"model_age_minutes":4,"model_fresh":true,"model_problem":null,"model_note":null}'
  assert_equal "$(jq -c '.model_reading | {source, models: (.models | map(.name))}' <<<"$output")" '{"source":"usage","models":["Fable"]}'
  assert_equal "$(jq -c '.windows | map({name, used})' <<<"$output")" \
    '[{"name":"five_hour","used":25},{"name":"seven_day","used":61},{"name":"model:Fable","used":96}]'
  local week fable
  week=$(TZ=UTC date -d "$(jq -r '.windows[1].resets_at' <<<"$output")" '+%a %H:%M')
  fable=$(TZ=UTC date -d "$(jq -r '.windows[2].resets_at' <<<"$output")" '+%a %H:%M')
  run_bin -0 team-quota status
  assert_equal "${#lines[@]}" 4
  assert_equal "${lines[0]}" "read on home-pc 1 min ago"
  assert_equal "${lines[2]}" "seven_day 61% (resets $week)"
  assert_equal "${lines[3]}" "model:Fable 96% (resets $fable), past 90%; read 4 min ago"
}

@test "status gives as usage_reading the newest usage reading, never a status line's, and null once it is over 30 minutes old" {
  usage_reading home-pc "$(ago 30)"
  # A newer status line reading, even one holding a model window, is not the usage read.
  reading home-pc "$(ago 1)" 61 25 40
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '.usage_reading | {source, week: .windows.seven_day.used, models: (.models | map(.used))}' <<<"$output")" \
    '{"source":"usage","week":77,"models":[96]}'

  rm -r "${TEAM_HOME:?}/usage"
  usage_reading home-pc "$(ago 31)"
  reading home-pc "$(ago 1)" 61
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c .usage_reading <<<"$output")" null
}

@test "status leaves out a model reading over 30 minutes old, and finds one in a machine's previous day file" {
  usage_reading home-pc "$(ago 40)"
  reading home-pc "$(ago 1)" 61
  local note="model windows: none fresh, the last read 40 min ago on home-pc; a rule on a model's week falls back to seven_day"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map(.name)), model_age_minutes, model_fresh, model_note}' <<<"$output")" \
    "{\"windows\":[\"seven_day\"],\"model_age_minutes\":40,\"model_fresh\":false,\"model_note\":\"$note\"}"
  assert_equal "$(jq -r '.model_reading.source' <<<"$output")" usage
  run_bin -0 team-quota status
  assert_equal "${#lines[@]}" 3
  assert_equal "${lines[2]}" "$note"
  # At 30 minutes it is still fresh.
  usage_reading home-pc "$(ago 30)"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map(.name)), model_age_minutes, model_fresh, model_note}' <<<"$output")" \
    '{"windows":["seven_day","model:Fable"],"model_age_minutes":30,"model_fresh":true,"model_note":null}'
  # A model reading in yesterday's day file, once the status line has opened today's, is found.
  rm -r "${TEAM_HOME:?}/usage"
  # The days before the status line reading's own, whatever the time of day the test runs at.
  local at day
  at=$(ago 1) day=$(date -u -d "$at" +%F)
  reading laptop "$at" 61
  usage_reading laptop "$(ago 20)" 96 "$(day_file laptop "$(date -u -d "$day - 1 day" +%F)T23:59:00Z")"
  # And the file before it, though its reading is newer, gives way: the walk stops at the newest
  # day file holding a model reading.
  usage_reading laptop "$(ago 10)" 50 "$(day_file laptop "$(date -u -d "$day - 2 days" +%F)T12:00:00Z")"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map({name, used})), model_age_minutes}' <<<"$output")" \
    '{"windows":[{"name":"seven_day","used":61},{"name":"model:Fable","used":96}],"model_age_minutes":20}'
  # With the latest two day files holding status line readings alone, a fresh usage reading in the
  # file before them is not read: the walk stops at two files, not at the first holding a reading.
  rm -r "${TEAM_HOME:?}/usage"
  reading laptop "$at" 61
  reading laptop "$(date -u -d "$day - 1 day" +%F)T23:59:00Z" 60
  usage_reading laptop "$(ago 10)" 50 "$(day_file laptop "$(date -u -d "$day - 2 days" +%F)T12:00:00Z")"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map({name, used})), model_reading}' <<<"$output")" \
    '{"windows":[{"name":"seven_day","used":61}],"model_reading":null}'
  assert_equal "$(jq -r '.model_note' <<<"$output")" \
    "model windows: none read yet (team-quota usage reads them from Claude Code, every 10 minutes on the heartbeat); a rule on a model's week falls back to seven_day"
}

@test "each answer usage cannot take records no reading, keeps the last good one and gives the spec's why" {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  usage usage-good
  assert_equal "$status" 0
  local good before
  good=$(jq -c .reading "$attempt") before=$(readings)
  local -A whys=(
    [usage-no-model-scoped]="Claude Code's answer holds no model_scoped, so it could not tell the model windows"
    [usage-changed]="Claude Code's answer is in a shape team-quota does not know (model_scoped entry)"
    [usage-null-limits]="Claude Code's answer holds no rate limits (its usage fetch failed, or this login has no claude.ai plan)"
    [usage-error]="Claude Code refused get_usage: Unknown control request subtype: get_usage (an older Claude Code)"
  )
  local fixture
  for fixture in "${!whys[@]}"; do
    usage "$fixture"
    usage_failed "${whys[$fixture]}"
    assert_equal "$(readings)" "$before"
    assert_equal "$(jq -c .reading "$attempt")" "$good"
    # The earlier reading is still fresh, so its model window shows with no note, and the why is
    # the status's model_problem.
    run_bin -0 team-quota status --json
    assert_equal "$(jq -c '{windows: (.windows | map(.name)), model_fresh, model_note}' <<<"$output")" \
      '{"windows":["five_hour","seven_day","model:Fable"],"model_fresh":true,"model_note":null}'
    assert_equal "$(jq -r .model_problem <<<"$output")" "${whys[$fixture]}"
  done
  # A good read clears the problem.
  usage usage-good
  assert_equal "$status" 0
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c .model_problem <<<"$output")" null
}

@test "a Claude Code that never answers is killed after the timeout and its kill, leaving no process behind" {
  # A Claude Code that ignores TERM and never answers: only the kill after the timeout ends it.
  stub_script claude <<'EOF'
echo "$$" >"$STUB_CALLS/claude.pid"
pwd >"$STUB_CALLS/claude.cwd"
trap '' TERM
exec sleep 60
EOF
  local start pid
  start=$EPOCHREALTIME
  TEAM_QUOTA_USAGE_SECONDS=1 run_bin --separate-stderr team-quota usage
  under_seconds 9 "$start"
  usage_failed "Claude Code gave no get_usage answer within 1 s"
  assert_equal "$(readings)" ""
  assert_equal "$(jq -c .reading "$HOME/.local/state/agent-team/quota-usage.json")" null
  pid=$(<"$STUB_CALLS/claude.pid")
  gone_or_zombie "$pid"
  # The directory it ran in is removed all the same.
  [[ ! -e $(<"$STUB_CALLS/claude.cwd") ]]
}

@test "a Claude Code that exits before its answer, or no claude on the PATH, records no reading and says why" {
  stub_script claude <<'EOF'
exit 3
EOF
  run_bin --separate-stderr team-quota usage
  usage_failed "Claude Code exited 3 before its get_usage answer"
  assert_equal "$(readings)" ""
  rm "$STUB_CALLS/claude.log"
  local path
  path=$(path_without claude)
  PATH=$path run_bin --separate-stderr team-quota usage
  usage_failed "claude is not on the PATH"
  [[ ! -e $STUB_CALLS/claude.log ]]
  assert_equal "$(readings)" ""
}

@test "after a failed read, status ends the note with it when no fresh model window is shown" {
  local why="Claude Code refused get_usage: Unknown control request subtype: get_usage (an older Claude Code)"
  local fallback="a rule on a model's week falls back to seven_day; the last read here failed: $why"
  # No reading anywhere: the problem is still given, with the note.
  usage usage-error
  usage_failed "$why"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{reading, model_reading, model_fresh, model_problem}' <<<"$output")" \
    "$(jq -cn --arg why "$why" '{reading: null, model_reading: null, model_fresh: false, model_problem: $why}')"
  assert_equal "$(jq -r .model_note <<<"$output")" \
    "model windows: none read yet (team-quota usage reads them from Claude Code, every 10 minutes on the heartbeat); $fallback"
  run_bin -0 team-quota status
  assert_equal "${lines[-1]}" \
    "model windows: none read yet (team-quota usage reads them from Claude Code, every 10 minutes on the heartbeat); $fallback"
  # A stale model reading: the note says how old, then the failure.
  usage_reading home-pc "$(ago 40)"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map(.name)), model_fresh}' <<<"$output")" \
    '{"windows":["five_hour","seven_day"],"model_fresh":false}'
  assert_equal "$(jq -r .model_note <<<"$output")" "model windows: none fresh, the last read 40 min ago on home-pc; $fallback"
  run_bin -0 team-quota status
  assert_equal "${lines[-1]}" "model windows: none fresh, the last read 40 min ago on home-pc; $fallback"
}

@test "no token in an answer reaches a reading, a record or any output" {
  local attempt=$HOME/.local/state/agent-team/quota-usage.json
  # Token-shaped strings, built here so no file holds one: Claude Code's own prefix, and a long run.
  local token long
  token="sk-""ant-oat01-$(printf '%s' {A..Z} {0..9} {a..z})"
  long=$(printf '%s' {a..z} {0..9} {A..F})
  jq --arg t "$token" '.response.rate_limits.token = $t | .response.session.token = $t
    | .response.rate_limits.model_scoped[0].token = $t' "$fixtures/usage-good.json" >"$BATS_TEST_TMPDIR/good-token.json"
  jq -n --arg t "$token" --arg l "$long" '{subtype: "error", error: ("refused for \($t) and \($l):" + (" x" * 150))}' \
    >"$BATS_TEST_TMPDIR/error-token.json"
  claude_stub
  local outputs=''
  QUOTA_ANSWER=$BATS_TEST_TMPDIR/good-token.json run_bin -0 --separate-stderr team-quota usage
  outputs+=$output$stderr
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00)"
  QUOTA_ANSWER=$BATS_TEST_TMPDIR/error-token.json run_bin -1 --separate-stderr team-quota usage
  outputs+=$output$stderr
  local why prefix="Claude Code refused get_usage: "
  why=$(jq -r .why "$attempt")
  [[ $why == "${prefix}refused for [redacted] and [redacted]: x x"* ]] || { echo "the why is $why" >&2; return 1; }
  # The error's text is cut at 200 characters, after the redaction.
  assert_equal "${#why}" $((${#prefix} + 200))
  run_bin -0 --separate-stderr team-quota status
  outputs+=$output$stderr
  run_bin -0 --separate-stderr team-quota status --json
  outputs+=$output$stderr
  assert_contains "$output" "[redacted]"
  local secret files
  files=$(find "$TEAM_HOME/usage" "$HOME/.local/state/agent-team" -type f)
  [[ -n $files ]]
  for secret in "$token" "$long" "oat01"; do
    [[ $outputs != *"$secret"* ]] || { echo "an output holds $secret" >&2; return 1; }
    ! grep -rlF -- "$secret" "$TEAM_HOME/usage" "$HOME/.local/state/agent-team" || { echo "a file holds $secret" >&2; return 1; }
  done
}

@test "usage --if-due reads at most every 10 minutes, less the heartbeat's minute of slack, and prints its line only when the outcome changes" {
  local count
  # A first read prints its line.
  usage usage-good --if-due
  assert_equal "$status" 0
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00)"
  # 5 minutes after it, not due: no Claude Code, no output.
  rm "$STUB_CALLS/claude.log"
  aged_attempt 5
  usage usage-good --if-due
  assert_equal "$status" 0
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  [[ ! -e $STUB_CALLS/claude.log ]]
  assert_equal "$(readings | wc -l)" 1
  # 8 minutes 50 seconds after it, still not due.
  aged_attempt 8 50
  usage usage-good --if-due
  assert_equal "$status" 0
  [[ ! -e $STUB_CALLS/claude.log ]]
  # At 9 minutes 30 seconds, within the heartbeat's minute of slack, it reads, and a good read
  # after a good one prints nothing, whatever its numbers.
  aged_attempt 9 30
  usage usage-no-models --if-due
  assert_equal "$status" 0
  assert_equal "$output" ""
  [[ -e $STUB_CALLS/claude.log ]]
  assert_equal "$(readings | wc -l)" 2
  # Good to failed prints.
  aged_attempt 11
  usage usage-error --if-due
  usage_failed "Claude Code refused get_usage: Unknown control request subtype: get_usage (an older Claude Code)"
  # The same failure again prints nothing, still exit 1.
  aged_attempt 11
  usage usage-error --if-due
  assert_equal "$status" 1
  assert_equal "$output" ""
  # One why to another prints.
  aged_attempt 11
  usage usage-null-limits --if-due
  usage_failed "Claude Code's answer holds no rate limits (its usage fetch failed, or this login has no claude.ai plan)"
  # Failed to good prints.
  aged_attempt 11
  usage usage-good --if-due
  assert_equal "$status" 0
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00)"
  count=$(wc -l <"$STUB_CALLS/claude.log")
  assert_equal "$count" 5
  # An attempt record that is no JSON object is no attempt: due, and the line printed.
  echo 'not json' >"$HOME/.local/state/agent-team/quota-usage.json"
  usage usage-good --if-due
  assert_equal "$status" 0
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00)"
}

@test "while another usage read holds the lock, usage exits 75 and changes nothing" {
  usage usage-good
  aged_attempt 11
  rm "$STUB_CALLS/claude.log"
  local dir=$HOME/.local/state/agent-team fd before
  exec {fd}>"$dir/quota-usage.lock"
  flock -n "$fd"
  before=$(files_state)
  usage usage-error
  assert_equal "$status" 75
  assert_equal "$output" ""
  assert_equal "$stderr" "another usage read is running"
  usage usage-error --if-due
  assert_equal "$status" 75
  assert_equal "$stderr" "another usage read is running"
  exec {fd}>&-
  assert_equal "$(files_state)" "$before"
  [[ ! -e $STUB_CALLS/claude.log ]]
  # Once it is free, the read runs.
  usage usage-error
  assert_equal "$status" 1
}

@test "the line gives the model, the context, the 5-hour and weekly use, each model's week and the weekly reset, in that order" {
  line full
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00"
  assert_equal "$stderr" ""
}

@test "the reset is in Daniel's zone, whatever the machine's, and UTC with UTC after it when zone.json is bad" {
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  line full
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 23:30"
  # The machine's own zone changes nothing.
  TZ=Pacific/Kiritimati line full
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 23:30"
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  TZ=Asia/Kolkata line full
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while a bare touch writes the real one.
# bats test_tags=wall-clock
@test "the line builds no team: with a missing or a stale binary it shows the reset in UTC with UTC after it" {
  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/crates/team-cli/src"
  copy_bin "$code/bin"
  echo 'fn main() {}' >"$code/crates/team-cli/src/main.rs"
  echo '[workspace]' >"$code/Cargo.toml"
  stub_command cargo
  unset TEAM_CLI
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  run --separate-stderr "$code/bin/team-quota" line <"$fixtures/full.json"
  assert_equal "$status $output" "0 Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
  mkdir -p "$code/target/release"
  ln -f "$(shared team-says-kolkata <<'EOF'
#!/bin/sh
echo Asia/Kolkata
EOF
  )" "$code/target/release/team"
  touch -d '1 hour ago' "$code/target/release/team"
  run --separate-stderr "$code/bin/team-quota" line <"$fixtures/full.json"
  assert_equal "$status $output" "0 Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
  assert_equal "$(stub_calls cargo)" ""
}

@test "status and usage show the resets in Daniel's zone, and in UTC with UTC after each when zone.json is bad" {
  usage_reading home-pc "$(ago 4)"
  reading home-pc "$(ago 1)" 61 25
  run_bin -0 team-quota status --json
  local at_week at_fable week fable
  at_week=$(jq -r '.windows[1].resets_at' <<<"$output")
  at_fable=$(jq -r '.windows[2].resets_at' <<<"$output")

  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  week=$(TZ=Pacific/Kiritimati date -d "$at_week" '+%a %H:%M')
  fable=$(TZ=Pacific/Kiritimati date -d "$at_fable" '+%a %H:%M')
  [[ $week != "$(TZ=UTC date -d "$at_week" '+%a %H:%M')" ]]
  run_bin -0 team-quota status --json
  assert_equal "$(jq -r '.windows[1].reset_text, .windows[2].reset_text' <<<"$output")" "resets $week
resets $fable"
  run_bin -0 team-quota status
  assert_equal "${lines[2]}" "seven_day 61% (resets $week)"
  assert_equal "${lines[3]}" "model:Fable 96% (resets $fable), past 90%; read 4 min ago"

  printf 'not json\n' >"$TEAM_HOME/zone.json"
  week=$(TZ=UTC date -d "$at_week" '+%a %H:%M')
  fable=$(TZ=UTC date -d "$at_fable" '+%a %H:%M')
  run_bin -0 team-quota status --json
  assert_equal "$(jq -r '.windows[1].reset_text, .windows[2].reset_text' <<<"$output")" "resets $week UTC
resets $fable UTC"
  run_bin -0 team-quota status
  assert_equal "${lines[2]}" "seven_day 61% (resets $week UTC)"
  assert_equal "${lines[3]}" "model:Fable 96% (resets $fable UTC), past 90%; read 4 min ago"
  # The usage call reads the model windows again, so it comes last.
  usage usage-good
  assert_equal "$output" "model windows read: Fable 96% (resets Mon 14:00 UTC)"
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  usage usage-good
  assert_equal "$output" "model windows read: Fable 96% (resets Tue 04:00)"
}

@test "with no rate limits, the line is the model alone and nothing is written" {
  line no-limits
  assert_equal "$output" "Opus 5.5"
  [[ ! -e $state ]]
  assert_equal "$(day_files home-pc)" ""
}

@test "with malformed JSON, the line is the model alone, exit 0, and nothing is written" {
  line malformed
  assert_equal "$output" "Opus 5.5"
  [[ ! -e $state ]]
  assert_equal "$(day_files home-pc)" ""
  run_bin -0 --separate-stderr team-quota line </dev/null
  assert_equal "$output" ""
  run_bin -0 team-quota line <<<'[1, 2'
  run_bin -0 team-quota line <<<'"text"'
  run_bin -0 team-quota line <<<'{"model": {"display_name": 5}, "rate_limits": [1]}'
  [[ ! -e $state ]]
}

@test "a window or model window with a missing or wrongly typed field is left out, never the whole reading" {
  line bad-fields
  assert_equal "$output" "Opus 5.5 · week 61% · Haiku 5% · resets Fri 18:00"
  assert_equal "$(readings)" '{"machine":"home-pc","windows":{"seven_day":{"used":61.9,"resets_at":"2036-11-14T18:00:00Z"}},"models":[{"name":"Haiku","used":5.5,"resets_at":"2036-11-17T09:00:00Z"}]}'
}

@test "a reading is written to the state file and the team home's day file, with every window under its own name" {
  line full
  local today
  # The day of the reading the line wrote, so midnight UTC passing after the line changes nothing.
  today=$(jq -r '.at[:10]' "$state")
  assert_equal "$(day_files home-pc)" "usage/home-pc/quota/$today.jsonl"
  assert_equal "$(readings)" '{"machine":"home-pc","windows":{"five_hour":{"used":23.4,"resets_at":"2036-11-10T14:00:00Z"},"seven_day":{"used":61.9,"resets_at":"2036-11-14T18:00:00Z"},"seven_day_sonnet":{"used":12,"resets_at":"2036-11-14T18:00:00Z"}},"models":[{"name":"Fable","used":91.2,"resets_at":"2036-11-17T09:00:00Z"}]}'
  assert_equal "$(jq -c . "$state")" "$(jq -c . "$TEAM_HOME/usage/home-pc/quota/$today.jsonl")"
  [[ $(jq -r .at "$state") =~ ^${today}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "a reading is written again only when a whole percent, a reset or the set of windows changed" {
  local input=$BATS_TEST_TMPDIR/input.json
  # change <jq filter>: the line run on the full fixture changed by <filter>.
  change() {
    jq "$1" "$fixtures/full.json" >"$input"
    run_bin -0 team-quota line <"$input"
  }
  line full
  line full
  # Within the same whole percent, everywhere.
  change '.rate_limits.seven_day.used_percentage = 61.1 | .rate_limits.model_scoped[0].utilization = 91.9
    | .context_window.used_percentage = 80'
  assert_equal "$(readings | wc -l)" 1
  change '.rate_limits.seven_day.used_percentage = 62'
  assert_equal "$(readings | wc -l)" 2
  change '.rate_limits.seven_day.used_percentage = 62 | .rate_limits.five_hour.resets_at = 2109956400'
  assert_equal "$(readings | wc -l)" 3
  change '.rate_limits.seven_day.used_percentage = 62 | .rate_limits.five_hour.resets_at = 2109956400
    | .rate_limits.model_scoped[0].utilization = 92'
  assert_equal "$(readings | wc -l)" 4
  # A window that went, and one that came back.
  change '.rate_limits.seven_day.used_percentage = 62 | .rate_limits.five_hour.resets_at = 2109956400
    | .rate_limits.model_scoped[0].utilization = 92 | del(.rate_limits.seven_day_sonnet)'
  assert_equal "$(readings | wc -l)" 5
  change '.rate_limits.seven_day.used_percentage = 62 | .rate_limits.five_hour.resets_at = 2109956400
    | .rate_limits.model_scoped[0].utilization = 92'
  assert_equal "$(readings | wc -l)" 6
  assert_equal "$(readings | jq -sc 'map(.windows.seven_day.used)')" '[61.9,62,62,62,62,62]'
  # The state file is the machine's latest.
  assert_equal "$(jq -c 'del(.at)' "$state")" "$(readings | tail -n 1)"
}

@test "with no team home, only the machine's state file is written" {
  rm -rf "${TEAM_HOME:?}"
  line full
  # The zone cannot be read (team zone refuses a TEAM_HOME that names no directory), so the time
  # is UTC with " UTC" after it.
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
  assert_equal "$stderr" ""
  assert_equal "$(jq -r '.machine, .windows.seven_day.used' "$state")" $'home-pc\n61.9'
  [[ ! -e $TEAM_HOME ]]
  # Nor when no setting names one. Then the zone cannot be read either (team zone refuses with no
  # team home, and with no team binary the zone is not asked at all), so the time is marked the
  # same, whichever of the two it is.
  rm -f "$state"
  run -0 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/team-quota" line <"$fixtures/full.json"
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
  rm -f "$state"
  run -0 --separate-stderr env -u TEAM_HOME TEAM_CLI=/nonexistent/team "$REPO_ROOT/bin/team-quota" line <"$fixtures/full.json"
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00 UTC"
  assert_equal "$(jq -r .windows.seven_day.used "$state")" 61.9
}

@test "with no machine name, the reading goes to the state file only, its machine null" {
  rm "$HOME/.config/agent-team/machine"
  line full
  assert_equal "$stderr" ""
  assert_equal "$(jq -r .machine "$state")" null
  assert_equal "$(find "$TEAM_HOME" -path '*/quota/*')" ""
}

@test "a held lock skips the write without waiting" {
  mkdir -p "${state%/*}"
  local fd start
  exec {fd}>"${state%/*}/quota.lock"
  flock -n "$fd"
  start=$EPOCHREALTIME
  line full
  exec {fd}>&-
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00"
  [[ ! -e $state ]]
  assert_equal "$(day_files home-pc)" ""
  under_seconds 2 "$start"
  # Once the lock is free, the same reading is written.
  line full
  [[ -e $state ]]
}

@test "an input that never ends is cut short: the line ends at once, with exit 0" {
  local start=$EPOCHREALTIME
  run_bin -0 team-quota line < <(cat "$fixtures/full.json"; exec 3>&-; sleep 3)
  under_seconds 2 "$start"
}

@test "an unwritable team home loses only that write: the line prints and the state is kept for the next try" {
  mkdir -p "$TEAM_HOME/usage/home-pc"
  echo "not a directory" >"$TEAM_HOME/usage/home-pc/quota"
  line full
  assert_equal "$output" "Opus 5.5 · ctx 42% · 5h 23% · week 61% · Fable 91% · resets Fri 18:00"
  # The state is left as it was, so the next line tries the team home again.
  [[ ! -e $state ]]
  rm "$TEAM_HOME/usage/home-pc/quota"
  line full
  assert_equal "$(readings | wc -l)" 1
}

@test "status with no reading anywhere says so, exit 0" {
  run_bin -0 team-quota status
  assert_equal "$output" "no quota reading yet: no session has shown a status line since team-quota was set up"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c . <<<"$output")" '{"schema":"team-quota/1","reading":null,"age_minutes":null,"fresh":false,"windows":[],"week":null,"forecast":null,"model_reading":null,"model_age_minutes":null,"model_fresh":false,"model_problem":null,"model_note":null,"usage_reading":null}'
}

@test "status gives the newest reading across machines' day files and the state file" {
  reading home-pc "$(ago 300)" 40
  reading home-pc "$(ago 50)" 41
  reading laptop "$(ago 20)" 52 95 93
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{machine: .reading.machine, age_minutes, fresh}' <<<"$output")" '{"machine":"laptop","age_minutes":20,"fresh":true}'
  assert_equal "$(jq -c '.windows | map({name, used, crossed})' <<<"$output")" \
    '[{"name":"five_hour","used":95,"crossed":[90]},{"name":"seven_day","used":52,"crossed":[]},{"name":"model:Fable","used":93,"crossed":[90]}]'
  assert_equal "$(jq -r '.windows | map(.resets_at) | unique | length' <<<"$output")" 1
  # This machine's state file, when newer than every day file, gives the windows; the model window
  # is still laptop's, the newest reading that holds one, while it is fresh.
  mkdir -p "${state%/*}"
  jq -cn --arg at "$(ago 5)" --arg reset "$(from_now 24)" \
    '{at: $at, machine: "home-pc", windows: {seven_day: {used: 91.5, resets_at: $reset}}, models: []}' >"$state"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{machine: .reading.machine, age_minutes, windows: (.windows | map({name, crossed}))}' <<<"$output")" \
    '{"machine":"home-pc","age_minutes":5,"windows":[{"name":"seven_day","crossed":[70,90]},{"name":"model:Fable","crossed":[90]}]}'
  assert_equal "$(jq -c '{machine: .model_reading.machine, model_age_minutes}' <<<"$output")" '{"machine":"laptop","model_age_minutes":20}'
  run_bin -0 team-quota status
  assert_equal "${lines[0]}" "read on home-pc 5 min ago"
  assert_equal "${lines[1]}" "seven_day 91% (resets $(TZ=UTC date -d "$(jq -r .windows.seven_day.resets_at "$state")" '+%a %H:%M')), past 70% and 90%"
}

@test "status names a stale reading, over 180 minutes old" {
  reading laptop "$(ago 181)" 75
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{age_minutes, fresh, crossed: .windows[0].crossed}' <<<"$output")" '{"age_minutes":181,"fresh":false,"crossed":[70]}'
  run_bin -0 team-quota status
  assert_equal "${lines[0]}" "read on laptop 181 min ago: stale, over 180 minutes old"
  reading laptop "$(ago 180)" 75
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{age_minutes, fresh}' <<<"$output")" '{"age_minutes":180,"fresh":true}'
}

@test "status reads a window that has reset since the reading as crossing nothing" {
  local at
  at=$(ago 30)
  jq -cn --arg at "$at" --arg past "$(ago 10)" --arg reset "$(from_now 2)" \
    '{at: $at, machine: "laptop", windows: {five_hour: {used: 97, resets_at: $past}, seven_day: {used: 72, resets_at: $reset}}, models: []}' \
    >"$(day_file laptop "$at")"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '.windows | map({name, crossed})' <<<"$output")" '[{"name":"five_hour","crossed":[]},{"name":"seven_day","crossed":[70]}]'
  # Each window says whether it has reset and its reset in the words every reader shows.
  local past reset
  past=$(TZ=UTC date -d "$(jq -r .windows[0].resets_at <<<"$output")" '+%a %H:%M')
  reset=$(TZ=UTC date -d "$(jq -r .windows[1].resets_at <<<"$output")" '+%a %H:%M')
  assert_equal "$(jq -c '.windows | map({reset, reset_text})' <<<"$output")" \
    "[{\"reset\":true,\"reset_text\":\"reset at $past, since this reading\"},{\"reset\":false,\"reset_text\":\"resets $reset\"}]"
  run_bin -0 team-quota status
  assert_contains "${lines[1]}" "five_hour 97% (reset at "
  assert_contains "${lines[1]}" ", since this reading)"
}

@test "status says the week of a usage reading at most 60 minutes old, over a newer and lower line reading" {
  local at resets
  at=$(ago 60)
  usage_reading laptop "$at"
  reading home-pc "$(ago 5)" 52
  run_bin -0 team-quota status --json
  resets=$(jq -r .windows.seven_day.resets_at "$(day_file laptop "$at")")
  assert_equal "$(week .)" \
    "{\"used\":77,\"resets_at\":\"$resets\",\"reset\":false,\"reset_text\":\"resets $(TZ=UTC date -d "$resets" '+%a %H:%M')\",\"at\":\"$at\",\"age_minutes\":60,\"fresh\":true,\"source\":\"usage\"}"
  # The windows are still the newest reading's.
  assert_equal "$(jq -c '{machine: .reading.machine, used: .windows[0].used}' <<<"$output")" '{"machine":"home-pc","used":52}'
}

@test "status says the week of the newest reading of any kind once the usage reading is over 60 minutes old" {
  reading home-pc "$(ago 90)" 52
  usage_reading laptop "$(ago 61)"
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, fresh, source}')" '{"used":77,"age_minutes":61,"fresh":false,"source":"usage"}'
  reading home-pc "$(ago 5)" 40
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, fresh, source}')" '{"used":40,"age_minutes":5,"fresh":true,"source":"line"}'
}

@test "status passes over a usage reading with no week" {
  local at
  at=$(ago 5)
  jq -cn --arg at "$at" --arg reset "$(from_now 24)" \
    '{at: $at, machine: "laptop", source: "usage", windows: {five_hour: {used: 23, resets_at: $reset}}, models: []}' \
    >>"$(day_file laptop "$at")"
  # Nothing holds the week: it is null, though there is a reading.
  run_bin -0 team-quota status --json
  assert_equal "$(week .)" null
  assert_equal "$(jq -c .reading.machine <<<"$output")" '"laptop"'
  reading home-pc "$(ago 10)" 52
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, source}')" '{"used":52,"age_minutes":10,"source":"line"}'
  # The newest usage reading that holds a week, not the newest usage reading.
  usage_reading laptop "$(ago 30)"
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, source}')" '{"used":77,"age_minutes":30,"source":"usage"}'
}

@test "status says the week of the newest line reading when no usage was ever read" {
  reading home-pc "$(ago 200)" 40
  reading laptop "$(ago 90)" 52
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, fresh, source}')" '{"used":52,"age_minutes":90,"fresh":false,"source":"line"}'
}

@test "status says the week of this machine's own usage reading, which only its attempt record holds" {
  mkdir -p "${state%/*}"
  jq -cn --arg at "$(ago 20)" --arg reset "$(from_now 24)" \
    '{at: $at, ok: true, why: null, reading: {at: $at, machine: "home-pc", source: "usage",
      windows: {seven_day: {used: 96.4, resets_at: $reset}}, models: []}}' >"${state%/*}/quota-usage.json"
  reading laptop "$(ago 5)" 52
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, age_minutes, source}')" '{"used":96.4,"age_minutes":20,"source":"usage"}'
}

@test "status says a week whose window has reset since the reading is reset" {
  local at past
  at=$(ago 30) past=$(ago 10)
  jq -cn --arg at "$at" --arg past "$past" \
    '{at: $at, machine: "laptop", source: "usage", windows: {seven_day: {used: 100, resets_at: $past}}, models: []}' \
    >>"$(day_file laptop "$at")"
  run_bin -0 team-quota status --json
  assert_equal "$(week '{used, reset, reset_text}')" \
    "{\"used\":100,\"reset\":true,\"reset_text\":\"reset at $(TZ=UTC date -d "$past" '+%a %H:%M'), since this reading\"}"
}

@test "status skips a line that is not a reading" {
  local at file
  at=$(ago 40)
  # The day file the reading went to, which just after midnight UTC is yesterday's, not today's.
  file=$(day_file laptop "$at")
  reading laptop "$at" 30
  echo 'not json' >>"$file"
  echo '{"at": 5}' >>"$file"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{age_minutes, used: .windows[0].used}' <<<"$output")" '{"age_minutes":40,"used":30}'
}

@test "status falls back to a machine's older day file when its newest holds no reading" {
  local before yesterday today
  before=$(ago 2880) yesterday=$(ago 1440) today=$(ago 0)
  reading laptop "$before" 20
  reading laptop "$yesterday" 30
  echo 'not json' >"$(day_file laptop "$today")"
  # The walk stops at the newest day file that holds a reading, and says nothing on stderr.
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '{machine: .reading.machine, at: .reading.at, used: .windows[0].used}' <<<"$output")" \
    "{\"machine\":\"laptop\",\"at\":\"$yesterday\",\"used\":30}"
  # A machine none of whose day files holds a reading reads as none.
  echo 'not json' >"$(day_file laptop "$yesterday")"
  echo 'not json' >"$(day_file laptop "$before")"
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c .reading <<<"$output")" null
}

@test "status leaves out a stored window or model window with a field missing or of another type, and a line left with none" {
  local at file reset
  at=$(ago 40) reset=$(from_now 24)
  # Every line goes to the first reading's day file, which status reads as the newest one even when
  # a later line's time falls on the next day, just after midnight UTC.
  file=$(day_file laptop "$at")
  reading laptop "$at" 30
  # A newer line whose every window is bad is no reading: the older one stands.
  jq -cn --arg at "$(ago 30)" --arg reset "$reset" \
    '{at: $at, machine: "laptop", windows: {seven_day: {used: 50}, five_hour: {used: "95", resets_at: $reset}},
      models: [{name: "Fable", used: 95}]}' >>"$file"
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '{age_minutes, windows: (.windows | map({name, used, crossed}))}' <<<"$output")" \
    '{"age_minutes":40,"windows":[{"name":"seven_day","used":30,"crossed":[]}]}'
  # A newer line with one good window gives that window alone.
  jq -cn --arg at "$(ago 20)" --arg reset "$reset" \
    '{at: $at, machine: "laptop", windows: {seven_day: {used: 72, resets_at: $reset}, five_hour: {used: "95", resets_at: $reset},
      seven_day_opus: {used: 10, resets_at: "soon"}},
      models: [{name: "Fable", used: 95, resets_at: 5}, {name: "", used: 95, resets_at: $reset}, {name: "Sol", used: 91, resets_at: $reset}]}' >>"$file"
  run_bin -0 --separate-stderr team-quota status --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '{age_minutes, windows: (.windows | map({name, used, crossed}))}' <<<"$output")" \
    '{"age_minutes":20,"windows":[{"name":"seven_day","used":72,"crossed":[70]},{"name":"model:Sol","used":91,"crossed":[90]}]}'
  run_bin -0 --separate-stderr team-quota status
  assert_equal "$stderr" ""
  assert_equal "${#lines[@]}" 3
}

@test "status forecasts when a week that runs out before its reset reaches quota_reserve" {
  local read_at resets
  read_at=$(($(date +%s) - 60)) resets=$(from_now 120)
  # 40 points in a day, so the 45 left before the 95 of capacity.jq's quota_reserve last 27 hours.
  day_reading vps $((read_at - 86400)) 10 "$resets"
  day_reading vps "$read_at" 50 "$resets"
  forecast_is "{\"at\":\"$(utc $((read_at + 97200)))\"}"

  # A reserve of this machine's own: the 40 left before 90 last a day.
  mkdir -p "$HOME/.config/agent-team"
  echo '{"quota_reserve": 90}' >"$HOME/.config/agent-team/capacity.json"
  forecast_is "{\"at\":\"$(utc $((read_at + 86400)))\"}"

  # The file is judged with this machine's cores, as team-capacity judges it: a base over the 6 that
  # 8 cores give as the default ceiling is refused, so there is no reserve to forecast to.
  export TEAM_READING_CPUS=8
  echo '{"quota_reserve": 90, "base_cores": 6}' >"$HOME/.config/agent-team/capacity.json"
  forecast_is "{\"at\":\"$(utc $((read_at + 86400)))\"}"
  echo '{"quota_reserve": 90, "base_cores": 7}' >"$HOME/.config/agent-team/capacity.json"
  forecast_is null
}

@test "status forecasts from the week's start while that is less than a day ago" {
  local now read_at resets
  # The week began 12 hours ago, so 30 points are those of the 43140 seconds up to the reading, and
  # the 65 left last 93470.
  now=$(date +%s)
  read_at=$((now - 60)) resets=$(utc $((now + 156 * 3600)))
  day_reading vps "$read_at" 30 "$resets"
  forecast_is "{\"at\":\"$(utc $((read_at + 93470)))\"}"
}

@test "status gives no forecast for a week that lasts, a stale reading, a week just reset or too little to go on" {
  # 10 points a day with 80 left and 5 days to the reset.
  week_from 10 20 120
  forecast_is null
  # No rise, though the use is high.
  week_from 50 50 120
  forecast_is null
  # The stop is reached already.
  week_from 10 96 120
  forecast_is null

  # A week that would run out, by a reading 90 minutes old.
  local now resets
  now=$(date +%s) resets=$(from_now 120)
  rm -rf "${TEAM_HOME:?}/usage"
  day_reading vps $((now - 5400 - 86400)) 10 "$resets"
  day_reading vps $((now - 5400)) 50 "$resets"
  forecast_is null

  # The reading's week has reset since.
  rm -rf "${TEAM_HOME:?}/usage"
  day_reading vps $((now - 1800 - 86400)) 10 "$(utc $((now - 600)))"
  day_reading vps $((now - 1800)) 90 "$(utc $((now - 600)))"
  forecast_is null

  # A week that has just begun, unused, after one that ended high.
  rm -rf "${TEAM_HOME:?}/usage"
  day_reading vps $((now - 7200)) 90 "$(utc $((now - 3600)))"
  day_reading vps $((now - 60)) 0 "$(utc $((now - 3600 + 7 * 86400)))"
  forecast_is null

  # No reading of the running week from a day ago: the older one is the week before's.
  rm -rf "${TEAM_HOME:?}/usage"
  day_reading vps $((now - 30 * 3600)) 5 "$(utc $((now - 29 * 3600)))"
  day_reading vps $((now - 60)) 50 "$(utc $((now + 120 * 3600)))"
  forecast_is null

  # Settings it cannot read, or with no reserve to reach, over a week that would run out.
  week_from 10 50 120
  mkdir -p "$HOME/.config/agent-team"
  echo '{"quota_reserve": 100}' >"$HOME/.config/agent-team/capacity.json"
  forecast_is null
  echo '{"quota_reserve": ' >"$HOME/.config/agent-team/capacity.json"
  forecast_is null
}

@test "status takes each hour's highest use for the forecast, so an idle session's old reading lowers none" {
  local read_at hour resets
  read_at=$(($(date +%s) - 60)) resets=$(from_now 120)
  # The start of the hour that holds the time a day before the reading.
  hour=$(((read_at - 86400) / 3600 * 3600))
  # In that hour an idle session repeats 10 after a reading of 30, and at the end one repeats 20
  # after a reading of 50.
  day_reading vps "$hour" 30 "$resets"
  day_reading vps $((hour + 1)) 10 "$resets"
  day_reading vps $((read_at - 1)) 50 "$resets"
  day_reading vps "$read_at" 20 "$resets"
  # 20 points since that hour, so the 45 left last 9/4 of that time.
  forecast_is "{\"at\":\"$(utc $((read_at + (read_at - hour) * 9 / 4)))\"}"
}

@test "status reads two machines' day files together for the forecast, past a line it cannot read" {
  local read_at resets
  read_at=$(($(date +%s) - 60)) resets=$(from_now 120)
  # The two readers of a week give its reset a second apart.
  day_reading vps $((read_at - 86400)) 10 "$(utc $(($(date -d "$resets" +%s) + 1)))"
  echo '{"at": 5}' >>"$(day_file vps "$(utc $((read_at - 86400)))")"
  echo 'not a reading' >>"$(day_file vps "$(utc $((read_at - 86400)))")"
  day_reading home-pc "$read_at" 50 "$resets"
  printf '{"at": ' >>"$(day_file home-pc "$(utc "$read_at")")"
  forecast_is "{\"at\":\"$(utc $((read_at + 97200)))\"}"
}

@test "status forecasts from the good readings alone past one whose time cannot be parsed" {
  local read_at resets
  read_at=$(($(date +%s) - 60)) resets=$(from_now 120)
  week_of_two() {
    rm -rf "${TEAM_HOME:?}/usage"
    day_reading vps $((read_at - 86400)) 10 "$resets"
    day_reading vps "$read_at" 50 "$resets"
  }
  # A reading 3 hours old whose reset is in month 13.
  week_of_two
  day_reading vps $((read_at - 10800)) 20 "${resets:0:4}-13${resets:7}"
  forecast_is "{\"at\":\"$(utc $((read_at + 97200)))\"}"

  # A reading of the hour a day before, of a higher use, taken at minute 61.
  week_of_two
  local at
  at=$(utc $((read_at - 86400)))
  jq -cn --arg at "${at:0:14}61${at:16}" --arg reset "$resets" \
    '{at: $at, machine: "vps", windows: {seven_day: {used: 11, resets_at: $reset}}, models: []}' \
    >>"$(day_file vps "$at")"
  forecast_is "{\"at\":\"$(utc $((read_at + 97200)))\"}"
}

@test "status reads each day file's lines as its own, past an older one that ends mid-line" {
  local read_at today resets
  # A minute old, or less just after midnight UTC, so that it is in today's file.
  read_at=$(($(date +%s) - 60)) today=$(($(date +%s) / 86400 * 86400))
  ((read_at >= today)) || read_at=$today
  resets=$(from_now 120)
  day_reading vps $((read_at - 86400)) 10 "$resets"
  printf '{"at": "' >>"$(day_file vps "$(utc $((read_at - 86400)))")"
  day_reading vps "$read_at" 50 "$resets"
  forecast_is "{\"at\":\"$(utc $((read_at + 97200)))\"}"
  assert_equal "$(week .at)" "\"$(utc "$read_at")\""
}

@test "status opens each day file at most once, and one older than the forecast's hours only while a question that may look at it has no answer" {
  local machine day at=()
  # The first two are of the forecast's hours at any time of day, and the last two of them never.
  for day in 0 1 2 3; do at[day]=$(ago $(((day < 2 ? day : day + 1) * 1440))); done
  # Each day file starts with a line that is no reading and names it, so the jq below, which copies
  # what each run was given, shows how often each file was read.
  for machine in home-pc laptop vps; do
    for day in 0 1 2 3; do
      echo "marker $machine $day" >"$(day_file "$machine" "${at[day]}")"
    done
  done
  # home-pc's newest holds no reading, the next no week, the third the week.
  five_hour_reading home-pc "${at[1]}" 11
  reading home-pc "${at[2]}" 12
  reading home-pc "${at[3]}" 13
  # laptop's newest answers every question, and the one before is read with it, for the forecast.
  for day in 0 1 2 3; do usage_reading laptop "${at[day]}"; done
  # vps's newest holds no usage reading, and nor does the next, the last that may be asked for one.
  for day in 0 1 2; do reading vps "${at[day]}" 2; done
  usage_reading vps "${at[3]}"
  command -v jq >"$STUB_FIXTURES/jq.real"
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command jq
  stub_script jq <<'EOF'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
for arg in "${@-}"; do
  if [[ $arg == "$TEAM_HOME"/usage/* ]]; then cat -- "$arg" >>"$STUB_CALLS/jq.given"; fi
done
tee -a "$STUB_CALLS/jq.given" | "$real" "$@"
EOF
  run_bin -0 team-quota status --json </dev/null
  assert_equal "$(grep '^marker ' "$STUB_CALLS/jq.given" | sort)" "marker home-pc 0
marker home-pc 1
marker home-pc 2
marker laptop 0
marker laptop 1
marker vps 0
marker vps 1"
}

@test "status reads each machine's newest reading from whichever day file holds it" {
  local now day1 day2
  now=$(ago 0) day1=$(ago 1440) day2=$(ago 2880)
  # home-pc's is in its third day file, behind a torn line with no line end and a file with no
  # reading.
  reading home-pc "$day2" 20
  echo '{"at": 5}' >"$(day_file home-pc "$day1")"
  printf '{"at":"%s","machine":"home-pc","windows":{"seven' "$now" >"$(day_file home-pc "$now")"
  status_says "home-pc $day2" null "line 20 $day2"
  # laptop's is in its second, a usage reading, whose model window is read there too.
  usage_reading laptop "$day1"
  printf '{"at":"%s","machine":"laptop","windows":{"seven' "$now" >"$(day_file laptop "$now")"
  status_says "laptop $day1" "laptop $day1" "usage 77 $day1"
  # vps's is in its newest, and holds no week, so the week is still laptop's.
  five_hour_reading vps "$now" 31
  status_says "vps $now" "laptop $day1" "usage 77 $day1"
  reading vps "$now" 32
  status_says "vps $now" "laptop $day1" "line 32 $now"
}

@test "status finds no model or usage reading past a machine's two newest day files, and still a window and a week there" {
  local at line_at second third
  at=$(ago 40) line_at=$(ago 5) second=$(day_file laptop "$(ago 1440)") third=$(day_file laptop "$(ago 2880)")
  echo 'not json' >"$(day_file laptop "$(ago 0)")"
  echo 'not json' >"$second"
  # A reading of 40 minutes ago, so that only the file it is in keeps it from being the week's.
  usage_reading laptop "$at" 96 "$third"
  status_says "laptop $at" null "usage 77 $at"
  # Another machine's newer line reading: the week is that one's, as no usage reading is found.
  reading vps "$line_at" 52
  status_says "vps $line_at" null "line 52 $line_at"
  # In the second day file it is found.
  cp "$third" "$second"
  status_says "vps $line_at" "laptop $at" "usage 77 $at"
  # The forecast has more than two of a machine's day files read together, and still the model and
  # usage readings are of its two newest, the newer of them first. A file dated tomorrow makes three
  # read together at any time of day.
  local now_at today yesterday older_at newer_at
  now_at=$(ago 0) older_at=$(ago 40) newer_at=$(ago 35)
  today=$(day_file laptop "$now_at") yesterday=$(day_file laptop "$(ago 1440)")
  rm -r "${TEAM_HOME:?}/usage"
  echo 'not json' >"$(day_file laptop "$(ago -1440)")"
  usage_reading laptop "$older_at" 96 "$today"
  usage_reading laptop "$newer_at" 50 "$yesterday"
  status_says "laptop $older_at" "laptop $older_at" "usage 77 $older_at"
  rm "$today"
  reading laptop "$now_at" 61
  status_says "laptop $now_at" null "line 61 $now_at"
}

@test "status looks past a usage reading with no week for a week in an older day file" {
  local now day1 day2
  now=$(ago 0) day1=$(ago 1440) day2=$(ago 2880)
  five_hour_reading laptop "$now" 23 usage
  usage_reading laptop "$day1"
  status_says "laptop $now" "laptop $now" "usage 77 $day1"
  # With none in the second day file, the week is the third's.
  reading laptop "$day2" 41
  : >"$(day_file laptop "$day1")"
  status_says "laptop $now" "laptop $now" "line 41 $day2"
}

@test "of readings of the same time status takes the last: in a file, then by machine, then the state file's, then the attempt record's" {
  local at dir=${state%/*}
  at=$(ago 10)
  reading laptop "$at" 1 "" 1
  reading laptop "$at" 2 "" 2
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '[.reading.windows.seven_day.used, .model_reading.models[0].used, .week.used]' <<<"$output")" '[2,2,2]'
  reading vps "$at" 3 "" 3
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '[.reading.windows.seven_day.used, .model_reading.models[0].used, .week.used]' <<<"$output")" '[3,3,3]'
  mkdir -p "$dir"
  jq -c '.windows.seven_day.used = 4 | .models[0].used = 4' "$(day_file vps "$at")" >"$state"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '[.reading.windows.seven_day.used, .model_reading.models[0].used, .week.used]' <<<"$output")" '[4,4,4]'
  jq -c '{at, ok: true, why: null, reading: (.windows.seven_day.used = 5 | .models[0].used = 5)}' "$state" >"$dir/quota-usage.json"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '[.reading.windows.seven_day.used, .model_reading.models[0].used, .week.used]' <<<"$output")" '[5,5,5]'
  run_bin -0 team-quota status
  assert_contains "${lines[1]}" "seven_day 5% "
  assert_contains "${lines[2]}" "model:Fable 5% "
}

@test "status reads the state file alone, and the usage attempt record alone" {
  local dir=${state%/*} at
  mkdir -p "$dir"
  at=$(ago 7)
  reading home-pc "$at" 44
  mv "$(day_file home-pc "$at")" "$state"
  status_says "home-pc $at" null "line 44 $at"
  at=$(ago 40)
  usage_reading home-pc "$at" 96 "$dir/usage-reading"
  jq -c '{at, ok: true, why: null, reading: .}' "$dir/usage-reading" >"$dir/quota-usage.json"
  mv "$state" "$dir/set-aside"
  status_says "home-pc $at" "home-pc $at" "usage 77 $at"
}

@test "a reading team-quota line wrote is the one status reads" {
  line full
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{machine: .reading.machine, age_minutes, fresh, windows: (.windows | map({name, used, resets_at, crossed}))}' <<<"$output")" \
    '{"machine":"home-pc","age_minutes":0,"fresh":true,"windows":[{"name":"five_hour","used":23.4,"resets_at":"2036-11-10T14:00:00Z","crossed":[]},{"name":"seven_day","used":61.9,"resets_at":"2036-11-14T18:00:00Z","crossed":[]},{"name":"seven_day_sonnet","used":12,"resets_at":"2036-11-14T18:00:00Z","crossed":[]},{"name":"model:Fable","used":91.2,"resets_at":"2036-11-17T09:00:00Z","crossed":[90]}]}'
}

@test "status says plainly that no model window is read yet, and that a rule on a model's week falls back to the week" {
  # The status line input as Claude Code 2.1.325 gives it: its rate_limits holds the week alone.
  line week-only
  assert_equal "$output" "Opus 5.5 · ctx 42% · week 77% · resets Fri 18:00"
  local note="model windows: none read yet (team-quota usage reads them from Claude Code, every 10 minutes on the heartbeat); a rule on a model's week falls back to seven_day"
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{windows: (.windows | map({name, used})), model_reading, model_fresh, model_note}' <<<"$output")" \
    "{\"windows\":[{\"name\":\"seven_day\",\"used\":77}],\"model_reading\":null,\"model_fresh\":false,\"model_note\":\"$note\"}"
  run_bin -0 team-quota status
  assert_equal "${#lines[@]}" 3
  assert_equal "${lines[1]}" "seven_day 77% (resets Fri 18:00), past 70%"
  assert_equal "${lines[2]}" "$note"
}

@test "status shows each model window a reading holds beside the week, with its age and no note" {
  line full
  run_bin -0 team-quota status --json
  assert_equal "$(jq -c '{model_age_minutes, model_fresh, model_note}' <<<"$output")" '{"model_age_minutes":0,"model_fresh":true,"model_note":null}'
  run_bin -0 team-quota status
  assert_equal "${#lines[@]}" 5
  assert_equal "${lines[2]}" "seven_day 61% (resets Fri 18:00)"
  assert_equal "${lines[4]}" "model:Fable 91% (resets Mon 09:00), past 90%; read 0 min ago"
}

@test "the workers' and the coordinator's settings run team-quota line as their status line" {
  local file
  for file in settings/worker.json coordinator.settings.json; do
    assert_equal "$(jq -c .statusLine "$REPO_ROOT/$file")" '{"type":"command","command":"@TEAM_CODE@/bin/team-quota line","padding":0}'
  done
}

@test "a launched worker's settings name this checkout's team-quota line" {
  hold_lease home-pc >/dev/null
  local primary wt
  primary=$(make_repo proj)
  wt=$HOME/slots/proj/1
  git -C "${primary:?}" worktree add -q -b feat/T7-task "$wt"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["slots/proj/1"] }
TOML
  stub_script claude <<'EOF'
if [[ $* == "agents --json" ]]; then
  echo '[{"id": "4f2a9c1e", "name": "T7-builder", "pid": 4242}]'
  exit 0
fi
echo "Started background session 4f2a9c1e (T7-builder). Attach with: claude attach 4f2a9c1e"
EOF
  fake_process 4242 1 - claude --bg
  capacity_room $((16 * 1073741824))
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T7", event: "conversation", conversation: "1563"},
    {ts: (now | todate), task: "T7", event: "opened", project: "proj", path: "feature", type: "feat", title: "A task",
      branch: "feat/T7-task", base: "main", base_sha: "0123456", worktree: $wt},
    {ts: (now | todate), task: "T7", event: "plan-approved", by: "coordinator"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-worker T7 builder "$wt" -- go
  assert_equal "$(jq -c .statusLine "$TEAM_HOME/tasks/T7/settings.builder.proj.json")" \
    "$(jq -cn --arg code "$REPO_ROOT" '{type: "command", command: "\($code)/bin/team-quota line", padding: 0}')"
}
