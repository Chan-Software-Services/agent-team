#!/usr/bin/env bats
# team-thread: opening a task's Discord thread through team conversation open, which teamd has the
# door do against the stub Discord, and recording it in the ledger.

load helpers/common

setup() {
  sandbox
  # The registry and the content scanner's values files, so a thread's name gets past the scan.
  scan_registry
  discord_stub
}

# The stub Discord's calls, one JSON line each.
discord_calls() {
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]] || jq -c . "$DISCORD_STUB_DIR/calls.jsonl"
}

# Made-up real-data markers of the registry's conventioner, for the content scanner: scan_markers
scan_markers() {
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
}

# The ledger's lines with no stamps, one JSON line each, an effect's settle with no detail.
logged_lines() {
  jq -c 'del(.ts, .v, .writer, .prev) | if .event == "effect-settled" then del(.detail) else . end' "$TEAM_HOME/ledger.jsonl"
}

# The details of the ledger's effect settles, one a line.
settle_details() {
  jq -r 'select(.event == "effect-settled") | .detail' "$TEAM_HOME/ledger.jsonl"
}

@test "a wrong number of arguments is a usage error" {
  run_bin -2 team-thread T7 conventioner
  assert_contains "$output" "usage: team-thread <task> <project> <title>"
  assert_equal "$(discord_calls)" ""
}

@test "a task id that is not T<n> is a usage error" {
  run_bin -2 team-thread 7 conventioner "Sign-in limits"
  assert_contains "$output" "task must look like T<n>, got '7'"
  run_bin -2 team-thread T0 conventioner "Sign-in limits"
  assert_equal "$(discord_calls)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an existing thread is printed without calling Discord" {
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"conversation","conversation":"1111"}
{"ts":"2026-10-01T10:00:01Z","task":"T17","event":"conversation","conversation":"9999"}
LEDGER
  run_bin -0 team-thread T7 conventioner "Sign-in limits"
  assert_equal "$output" "1111"
  assert_equal "$(discord_calls)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "2"
}

@test "a new thread is opened under #coordinator through the door and recorded once" {
  run_bin -0 --separate-stderr team-thread T7 conventioner "Sign-in limits"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$stderr" ""
  assert_equal "$(discord_calls)" \
    '{"method":"POST","path":"channels/1562486564871995482/threads","authorized":true,"body":{"name":"T7 · conventioner · Sign-in limits","type":11,"auto_archive_duration":1440}}'

  assert_equal "$(logged_lines)" \
    '{"task":"T7","event":"effect-claimed","effect":"conversation-open","target":"coordinator","key":"open-T7-task"}
{"task":"T7","event":"effect-settled","effect":"conversation-open","target":"coordinator","key":"open-T7-task","outcome":"done"}
{"task":"T7","event":"conversation","conversation":{"door":"discord","id":"1561000000000001001"}}'
  jq -e '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")' "$TEAM_HOME/ledger.jsonl"
  [[ $(<"$BATS_TEST_TMPDIR/door-discord.out") != *"$FAKE_DISCORD_TOKEN"* ]]

  run_bin -0 team-thread T7 conventioner "Sign-in limits"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$(discord_calls | wc -l)" "1"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "3"
}

@test "the thread name is cut to 100 characters" {
  run_bin -0 team-thread T7 conventioner "$(printf '%0150d' 0)"
  assert_equal "$(discord_calls | jq -r .body.name)" "T7 · conventioner · $(printf '%080d' 0)"
}

@test "an open the door cannot do is refused with its reason, settled failed with it, and logs no thread" {
  echo '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_1562486564871995482_threads.json"
  run_bin -1 --separate-stderr team-thread T7 conventioner "Sign-in limits"
  assert_equal "$stderr" "door-discord could not do the opening of T7's thread: Discord refused POST channels/1562486564871995482/threads (403 Forbidden): Missing Access"
  # An answer with no thread id is the door's to retry later.
  echo '{"status": 200, "body": {"id": "abc"}}' >"$DISCORD_STUB_DIR/answer-POST-channels_1562486564871995482_threads.json"
  run_bin -75 --separate-stderr team-thread T7 conventioner "Sign-in limits"
  assert_equal "$stderr" "door-discord could not do the opening of T7's thread: Discord's answer to opening a thread held no thread id"
  assert_equal "$(jq -r '"\(.event) \(.outcome // "-")"' "$TEAM_HOME/ledger.jsonl")" \
    "effect-claimed -
effect-settled failed
effect-claimed -
effect-settled failed"
  assert_equal "$(settle_details)" \
    "Discord refused POST channels/1562486564871995482/threads (403 Forbidden): Missing Access
Discord's answer to opening a thread held no thread id"
}

@test "a name the content scanner refuses opens no thread, its checks line last, and only the scan's denial is logged" {
  scan_markers
  echo '{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"conventioner","path":"feature","type":"feat","title":"x","branch":"feat/T7-x","base":"dev","base_sha":"0123456","worktree":"/w/7"}' \
    >"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-thread T7 conventioner "Refund larkspur CATERING's order"
  assert_equal "$output" ""
  assert_equal "$(tail -n 2 <<<"$stderr")" "Blocked: the post holds a real-data marker of project conventioner (vendor-1); refer to the record by an id or a count instead, and post again.
content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_equal "$(discord_calls)" ""
  assert_equal "$(jq -c 'select(.task == "T7" and .event != "opened") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"T7","event":"denied","role":"owner","what":"team-thread","why":"content-scan refused at real-data:conventioner"}'

  # The name as sent is what is scanned: a marker past the cut at 100 characters is never sent.
  run_bin -0 team-thread T7 conventioner "$(printf '%0080d' 0) Larkspur Catering"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$(discord_calls | wc -l)" 1
}

@test "a thread already logged is printed with no scan" {
  echo '{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"conversation","conversation":"1111"}' >"$TEAM_HOME/ledger.jsonl"
  rm "$HOME/.config/agent-team/owner-details.json"
  run_bin -0 --separate-stderr team-thread T7 conventioner "Sign-in limits"
  assert_equal "$output" "1111"
  assert_equal "$stderr" ""
  # A new one is refused by the scan that cannot run.
  run_bin -1 --separate-stderr team-thread T8 conventioner "Sign-in limits"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner; could not decide at owner."
  assert_equal "$(discord_calls)" ""
}
