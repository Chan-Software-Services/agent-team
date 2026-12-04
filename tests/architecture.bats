#!/usr/bin/env bats
# bin/lib/architecture: when the weekly architecture review is due, from the ledger and the steps
# table of its own checkout's docs/rust-core.md. Each test runs a copy of bin/ whose checkout holds
# a fixture doc, so the real doc's steps never decide one.

load helpers/common

setup() {
  sandbox
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT/docs"
  copy_bin "$CODE_CHECKOUT/bin"
  steps_doc '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T4 |' '| 2 | c | 1 | x | - |'
}

# steps_doc <row>...: the copy's docs/rust-core.md, a steps table of these rows between its markers.
steps_doc() {
  printf '%s\n' '# Doc' '' '<!-- data: steps -->' '' '| Step | What | Needs | Ends when | Done by |' '| - | - | - | - | - |' \
    "$@" '' '<!-- /data: steps -->' '' '## After' >"$CODE_CHECKOUT/docs/rust-core.md"
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# event <ts> <task> <kind> [<jq object of more fields>]
event() {
  ledger_line --arg ts "$1" --arg t "$2" --arg e "$3" "{ts: \$ts, task: \$t, event: \$e} + (${4:-{\}})"
}

# opened <ts> <task> <path>
opened() {
  event "$1" "$2" opened "{project: \"agent-team\", path: \"$3\", type: \"research\", title: \"Work\",
    branch: \"research/$2-work\", base: \"dev\", base_sha: \"0123456\", worktree: \"/w/1\"}"
}

closed() {
  event "$1" "$2" closed '{archive: [], returned: [], kept: []}'
}

# launched <ts> <task>: the task's planner launch, which a review that ran has.
launched() {
  event "$1" "$2" launch "{role: \"planner\", session: \"0000000${2#T}\", worktree: \"/w/1\", toolkits: []}"
}

# schedule <ts> <every_hours>
schedule() {
  event "$1" T713 architecture-schedule "{every_hours: $2, discord_message: \"1563171945980370967\"}"
}

# ago <hours>: the UTC time that many hours before now.
ago() {
  date -u -d "$1 hours ago" +%FT%TZ
}

# plus <time> <hours>: the UTC time that many hours after <time>.
plus() {
  date -u -d "@$(($(date -u -d "$1" +%s) + $2 * 3600))" +%FT%TZ
}

# status_json: architecture status --json's fields that decide, on one line.
status_json() {
  run_bin -0 lib/architecture status --json
  jq -c '[.schema, (.schedule | if . == null then null else .every_hours end), .last.task, .running, .steps,
    .steps_error, .next, .due, .reasons, .since]' <<<"$output"
}

@test "--help prints the header, and a command line it does not take is a usage error" {
  run_bin -0 lib/architecture --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/lib/architecture")"
  assert_contains "$output" "architecture status [--json]"
  run_bin -2 lib/architecture
  run_bin -2 lib/architecture status --text
  run_bin -2 lib/architecture due
}

@test "status: not scheduled with no architecture-schedule, nor with every_hours 0, even with a landed step" {
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled."
  assert_equal "$(status_json)" '["team-architecture-status/1",null,null,null,[],null,null,false,[],null]'

  schedule "$(ago 400)" 168
  schedule "$(ago 300)" 0
  local done_at
  done_at=$(ago 10)
  opened "$(ago 20)" T3 feature
  closed "$done_at" T3
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled. Landed: step 0 (T3, closed $done_at)."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/1\",null,null,null,[{\"step\":0,\"task\":\"T3\",\"closed\":\"$done_at\"}],null,null,false,[],null]"
}

@test "status: due weekly once every_hours have passed since the later of the schedule and the last review's opening" {
  local since
  since=$(ago 100)
  schedule "$since" 168
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Next due $(plus "$since" 168)."
  assert_equal "$(status_json)" "[\"team-architecture-status/1\",168,null,null,[],null,\"$(plus "$since" 168)\",false,[],null]"

  schedule "$since" 48
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). No review yet. Due since $(plus "$since" 48) (weekly)."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/1\",48,null,null,[],null,\"$(plus "$since" 48)\",true,[\"weekly\"],\"$(plus "$since" 48)\"]"

  # A review that ran counts from its opening; one closed with no launch never ran, so it does not.
  local opened_at
  opened_at=$(ago 60)
  opened "$opened_at" T9 architecture
  launched "$opened_at" T9
  closed "$(ago 59)" T9
  opened "$(ago 5)" T10 architecture
  closed "$(ago 4)" T10
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). Last: T9, opened $opened_at, closed. Due since $(plus "$opened_at" 48) (weekly)."
  # A task of another path is no review.
  opened "$(ago 2)" T11 retro
  launched "$(ago 2)" T11
  closed "$(ago 1)" T11
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/1\",48,\"T9\",null,[],null,\"$(plus "$opened_at" 48)\",true,[\"weekly\"],\"$(plus "$opened_at" 48)\"]"
}

@test "status: due when a step's Done by task closes after the last review's opening, before the weekly time" {
  local since done_at
  since=$(ago 30)
  schedule "$since" 168
  opened "$(ago 50)" T3 feature
  done_at=$(ago 20)
  closed "$done_at" T3
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Landed: step 0 (T3, closed $done_at). Due since $done_at (step 0 (T3))."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/1\",168,null,null,[{\"step\":0,\"task\":\"T3\",\"closed\":\"$done_at\"}],null,\"$(plus "$since" 168)\",true,[\"step 0 (T3)\"],\"$done_at\"]"

  # A step that landed before the schedule was logged is due from the schedule's time.
  local later
  later=$(ago 10)
  schedule "$later" 168
  assert_equal "$(status_json | jq -c '.[-1]')" "\"$later\""

  # A review opened after it takes that step; a step landing after the review's opening is due again.
  local opened_at
  opened_at=$(ago 8)
  opened "$opened_at" T9 architecture
  launched "$opened_at" T9
  closed "$(ago 7)" T9
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8]]')" '[[],false,[]]'
  local t4_done
  t4_done=$(ago 3)
  opened "$(ago 9)" T4 feature
  closed "$t4_done" T4
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8], .[9]]')" \
    "[[{\"step\":1,\"task\":\"T4\",\"closed\":\"$t4_done\"}],true,[\"step 1 (T4)\"],\"$t4_done\"]"

  # Past the weekly time too, both reasons are given, and it is due since the earlier.
  schedule "$(ago 200)" 2
  run_bin -0 lib/architecture status
  assert_contains "$output" "Due since $(plus "$opened_at" 2) (weekly, step 1 (T4))."
}

@test "status: a step whose Done by task is still open, or never opened, does not land" {
  schedule "$(ago 30)" 168
  opened "$(ago 20)" T3 feature
  launched "$(ago 20)" T3
  steps_doc '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T5 |' '| 2 | c | 1 | x | - |'
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8]]')" '[[],false,[]]'
  closed "$(ago 1)" T3
  assert_equal "$(status_json | jq -c '[(.[4] | map(.task)), .[7], .[8]]')" '[["T3"],true,["step 0 (T3)"]]'
}

@test "status: not due while an architecture review is open, and running names it" {
  local since
  since=$(ago 300)
  schedule "$since" 48
  opened "$(ago 40)" T3 feature
  closed "$(ago 30)" T3
  opened "$(ago 100)" T8 architecture
  launched "$(ago 100)" T8
  closed "$(ago 99)" T8
  local opened_at
  opened_at=$(ago 1)
  opened "$opened_at" T9 architecture
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). Last: T9, opened $opened_at, open. Running T9."
  assert_equal "$(status_json | jq -c '[.[2], .[3], .[4], .[7], .[8], .[9]]')" '["T9","T9",[],false,[],null]'
}

@test "status: a doc it cannot read gives no steps and a steps_error line, and the weekly reason still decides" {
  local since
  since=$(ago 200)
  schedule "$since" 168
  opened "$(ago 40)" T3 feature
  closed "$(ago 30)" T3
  rm "$CODE_CHECKOUT/docs/rust-core.md"
  run_bin -0 --separate-stderr lib/architecture status
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Due since $(plus "$since" 168) (weekly).
steps_error: cannot read docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5], .[7], .[8]]')" '[[],"cannot read docs/rust-core.md",true,["weekly"]]'

  printf '%s\n' '# Doc' '| Step | Done by |' '| 0 | T3 |' >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md has no <!-- data: steps --> marker"]'
  printf '%s\n' '<!-- data: steps -->' '| Step | Done by |' '| - | - |' '| 0 | T3 |' >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md'"'"'s steps table has no closing marker"]'
  printf '%s\n' '<!-- data: steps -->' '| Step | Needs |' '| - | - |' '| 0 | T3 |' '<!-- /data: steps -->' \
    >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md'"'"'s steps table has no Done by column"]'

  # Not scheduled, it is still no failure.
  schedule "$(ago 1)" 0
  rm "$CODE_CHECKOUT/docs/rust-core.md"
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled.
steps_error: cannot read docs/rust-core.md"
}

@test "status reads the steps of the checkout it runs from, which the real doc fills" {
  CODE_CHECKOUT=''
  opened "$(ago 40)" T359 feature
  closed "$(ago 30)" T359
  schedule "$(ago 50)" 168
  run_bin -0 lib/architecture status --json
  assert_equal "$(jq -c '[.steps[0].step, .steps[0].task, .steps_error, .reasons]' <<<"$output")" '[0,"T359",null,["step 0 (T359)"]]'
}
