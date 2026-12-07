#!/usr/bin/env bats
# team-ask: a question put to Daniel in one call: posted, with any images, in the task's thread
# with a ping in #coordinator, then question and asked logged, the asked parking the task by
# itself, and nothing logged when a post fails.

load helpers/common
load helpers/inbox

setup() {
  sandbox
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"x","branch":"feat/T7-x","base":"dev","base_sha":"0123456","worktree":"/w/7"}
{"ts":"2026-10-01T10:00:01Z","task":"T7","event":"conversation","conversation":"2222"}
{"ts":"2026-10-01T10:00:02Z","task":"T8","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"y","branch":"feat/T8-y","base":"dev","base_sha":"0123456","worktree":"/w/8"}
{"ts":"2026-10-01T10:00:03Z","task":"T9","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"z","branch":"feat/T9-z","base":"dev","base_sha":"0123456","worktree":"/w/9"}
{"ts":"2026-10-01T10:00:04Z","task":"T9","event":"conversation","conversation":"3333"}
{"ts":"2026-10-01T10:00:05Z","task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}
LEDGER
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  printf '\n  Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour.\n' >"$BATS_TEST_TMPDIR/q.md"
  # The registry and the content scanner's values files, so a question gets past the scan.
  scan_registry
  discord_posts
  inbox_discord
}

# The stub curl answers each post with a new message id (1564000000000000001 for the first, and
# so on); with FAIL_POST=<n>, the n-th post fails as curl -f does on a 403. team-inbox's calls go
# to the fake Discord of helpers/inbox.
discord_posts() {
  stub_script curl <<'EOF'
cat >>"$STUB_CALLS/curl.stdin"
[[ ! -f $STUB_FIXTURES/inbox.sh ]] || source "$STUB_FIXTURES/inbox.sh"
n=$(wc -l <"$STUB_CALLS/curl.log")
if [[ $n == "${FAIL_POST:-}" ]]; then
  echo "curl: (22) The requested URL returned error: 403" >&2
  exit 22
fi
printf '{"id":"%d"}\n' "$((1564000000000000000 + n))"
EOF
}

# The content of each post team-post sent, one JSON string per line.
posted() {
  stub_calls curl | jq -c 'index("-d") as $i | select($i) | .[$i + 1] | fromjson | .content'
}

# The channel each post team-post sent went to, one per line.
channels() {
  stub_calls curl | jq -r 'select(index("-d")) | .[] | select(startswith("https://")) | capture("channels/(?<c>[0-9]+)/messages$").c'
}

# The ledger's events after the setup's, without their ts.
logged() {
  tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)'
}

@test "an ask posts the question in the thread and a ping in #coordinator, logs question and asked, which parks the task, and prints the ids" {
  run_bin -0 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" '{"task":"T7","id":"sign-in","question":["1564000000000000001"],"ping":"1564000000000000002"}'
  assert_equal "$stderr" ""
  assert_equal "$(channels)" "2222
1562486564871995482"
  assert_equal "$(posted)" '"Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."
"<@757> T7 has a question for you in <#2222>: Which of the two sign-in limits stays?"'
  assert_equal "$(logged)" '{"task":"T7","event":"question","role":"planner","text":"Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."}
{"task":"T7","event":"asked","id":"sign-in","text":"Which of the two sign-in limits stays?","message":{"door":"discord","id":"1564000000000000001"}}'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # The asked is the task's wait on Daniel, with no waiting line of its own.
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(select(.task == "T7")) | [waiting.reason, parked]' \
    "$TEAM_HOME/ledger.jsonl")" '["ask sign-in",true]'
  # waiting.md lists it by the end of the command, linked to the question.
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **1** T7 sign-in: Which of the two sign-in limits stays? <https://discord.com/channels/$INBOX_GUILD/2222/1564000000000000001> - unblocks 1 (1 task)"
}

@test "--tickets logs the ask with the tickets it holds, which parks the task only once none of its work is unfinished" {
  run_bin -0 team-ask T7 prune --file "$BATS_TEST_TMPDIR/q.md" --tickets 03,04
  assert_equal "$(logged)" '{"task":"T7","event":"asked","id":"prune","text":"Which of the two sign-in limits stays?","tickets":["03","04"],"message":{"door":"discord","id":"1564000000000000001"}}'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(select(.task == "T7")) | parked' "$TEAM_HOME/ledger.jsonl")" true
  # Anything but two-digit numbers joined by commas is a usage error, and nothing is posted.
  local before bad
  before=$(stub_calls curl | wc -l)
  for bad in 3 '03,' '03,,04' '03 04' ab ''; do
    run_bin -2 team-ask T7 prune --file "$BATS_TEST_TMPDIR/q.md" --tickets "$bad"
    assert_contains "$output" "--tickets takes two-digit ticket numbers joined by commas, as 03,04"
  done
  assert_equal "$(stub_calls curl | wc -l)" "$before"
}

@test "a --script ask naming a PR stays on waiting.md past a merge-approved of it, until its own answer, while a plain ask naming it is settled" {
  mkdir -p "$TEAM_HOME/tasks/T7/scripts"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fix.sh"
  local url=https://github.com/owner/proj/pull/4
  printf 'Run the step %s needs before its merge?\n' "$url" >"$BATS_TEST_TMPDIR/startup.md"
  printf 'Merge %s?\n' "$url" >"$BATS_TEST_TMPDIR/merge.md"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" T7 pr "url=$url" head=abc1234def
  run_bin -0 team-ask T7 startup --file "$BATS_TEST_TMPDIR/startup.md" --script "$TEAM_HOME/tasks/T7/scripts/fix.sh"
  run_bin -0 team-ask T7 merge --file "$BATS_TEST_TMPDIR/merge.md"
  # A reply of Daniel's sent after the pr event: a message id of a minute from now.
  local reply=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22))
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" T7 merge-approved "url=$url" "message=$reply" head=abc1234def
  run_bin -0 team-inbox
  assert_equal "$(jq -r '.items[].key | split(" ")[:3] | join(" ")' "$TEAM_HOME/waiting.json")" "ask T7 startup"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" T7 answered id=startup answer=yes
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "--script hashes the script first, ends the question with its path, its sha256 and the yes rule, and logs one asked with both" {
  mkdir -p "$TEAM_HOME/tasks/T7/scripts"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fix.sh"
  ln -s "$TEAM_HOME/tasks/T7/scripts/fix.sh" "$BATS_TEST_TMPDIR/link.sh"
  local hash path=$TEAM_HOME/tasks/T7/scripts/fix.sh
  hash=$(sha256sum "$path" | cut -d' ' -f1)
  (cd "$BATS_TEST_TMPDIR" && run_bin -0 team-ask T7 fix --file q.md --script link.sh --from builder)
  assert_equal "$(posted | head -n 1 | jq -r .)" "Which of the two sign-in limits stays?  

Five tries a minute, or ten an hour.

Script: $path
sha256: $hash
It runs only on a reply in Discord with a line that starts with yes, or, by its number on the waiting list, \"<number> yes\"."
  assert_equal "$(logged | jq -c 'select(.event == "asked")')" \
    "$(jq -cn --arg path "$path" --arg hash "$hash" '{task: "T7", event: "asked", id: "fix",
      text: "Which of the two sign-in limits stays?", script: $path, sha256: $hash,
      message: {door: "discord", id: "1564000000000000001"}}')"
  assert_equal "$(logged | jq -r .event)" "question
asked"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0

  # A script that is not a readable file is refused before any post.
  local before
  before=$(stub_calls curl)
  run_bin -1 team-ask T7 gone --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/none.sh"
  assert_equal "$output" "team-ask: no script to ask about: $BATS_TEST_TMPDIR/none.sh"
  run_bin -1 team-ask T7 gone --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts"
  assert_equal "$output" "team-ask: no script to ask about: $TEAM_HOME/tasks/T7/scripts"
  # So is a script team-run-approved would never run: one outside the task's worktrees and its
  # task directory, there through a link, or in another task's directory.
  local places="$TEAM_HOME/tasks/T7"
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere" "$TEAM_HOME/tasks/T8"
  printf 'echo fixing\n' | tee "$BATS_TEST_TMPDIR/elsewhere/fix.sh" >"$TEAM_HOME/tasks/T8/fix.sh"
  ln -s "$BATS_TEST_TMPDIR/elsewhere/fix.sh" "$TEAM_HOME/tasks/T7/scripts/out.sh"
  run_bin -1 team-ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/elsewhere/fix.sh"
  assert_equal "$output" "team-ask: $BATS_TEST_TMPDIR/elsewhere/fix.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  run_bin -1 team-ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts/out.sh"
  assert_equal "$output" "team-ask: $TEAM_HOME/tasks/T7/scripts/out.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  run_bin -1 team-ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T8/fix.sh"
  assert_equal "$output" "team-ask: $TEAM_HOME/tasks/T8/fix.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  assert_equal "$(stub_calls curl)" "$before"
  assert_equal "$(logged | jq -r .event)" "question
asked"
}

@test "a waiting list team-inbox cannot write is a line on stderr, and the ask stands" {
  waiting_unwritable
  run_bin -0 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" '{"task":"T7","id":"sign-in","question":["1564000000000000001"],"ping":"1564000000000000002"}'
  assert_equal "$stderr" "team-ask: waiting.md is not updated: cannot write $TEAM_HOME/waiting.md: it is a directory"
  assert_equal "$(logged | jq -r .event)" asked
}

@test "with no --from the ask is the coordinator's own, so no question is logged" {
  run_bin -0 team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(logged | jq -r .event)" asked
}

@test "an ops session's question is posted whole, and logged and pinged only as its length and the thread it is in" {
  printf 'Write 2 orders of Jean Dupré?\n\nfilter {_id: 1187}, set {status: "void"}\n' >"$BATS_TEST_TMPDIR/ops.md"
  local question
  question=$(<"$BATS_TEST_TMPDIR/ops.md")
  assert_equal "${#question}" 71
  run_bin -0 --separate-stderr team-ask T7 write-1 --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$output" '{"task":"T7","id":"write-1","question":["1564000000000000001"],"ping":"1564000000000000002"}'
  local line="An ops question of 71 characters, in T7's thread."
  assert_equal "$(posted)" "$(jq -cn --arg q "$question" '$q')
\"<@757> T7 has a question for you in <#2222>: $line\""
  assert_equal "$(logged)" "{\"task\":\"T7\",\"event\":\"question\",\"role\":\"ops\",\"chars\":71,\"message\":{\"door\":\"discord\",\"id\":\"1564000000000000001\"}}
{\"task\":\"T7\",\"event\":\"asked\",\"id\":\"write-1\",\"text\":\"$line\",\"message\":{\"door\":\"discord\",\"id\":\"1564000000000000001\"}}"
  if jq -c 'del(.prev)' "$TEAM_HOME/ledger.jsonl" | grep -E 'Dupré|1187'; then
    echo "the ledger holds the ops question's text" >&2
    return 1
  fi
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # waiting.md, and the snapshot's pending asks, show it by that line.
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **1** T7 write-1: $line <https://discord.com/channels/$INBOX_GUILD/2222/1564000000000000001> - unblocks 1 (1 task)"
}

@test "the ping mentions each of Daniel's ids and cuts a long first line" {
  echo '{"allowFrom": ["757", 758], "groups": {}}' >"$HOME/.claude/channels/discord/access.json"
  local long
  long=$(printf 'word %.0s' {1..60})
  printf '%s\nmore\n' "$long" >"$BATS_TEST_TMPDIR/q.md"
  run_bin -0 team-ask T7 long --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(posted | tail -n 1 | jq -r .)" "<@757> <@758> T7 has a question for you in <#2222>: ${long:0:197}..."
  # asked keeps the whole first line.
  assert_equal "$(logged | jq -r 'select(.event == "asked") | .text')" "${long% }"
}

@test "--attach posts each image with the question in the task's thread, none with the ping, and logs the ask as before" {
  local png=$BATS_TEST_TMPDIR/tickets.png
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$png"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$BATS_TEST_TMPDIR/second.png"
  run_bin -0 --separate-stderr team-ask T7 plan --file "$BATS_TEST_TMPDIR/q.md" --attach "$png" --attach "$BATS_TEST_TMPDIR/second.png"
  assert_equal "$output" '{"task":"T7","id":"plan","question":["1564000000000000001"],"ping":"1564000000000000002"}'
  assert_equal "$stderr" ""
  # The question goes as one multipart post to the task's thread, its images with it.
  local posts
  posts=$(stub_calls curl | jq -c 'select(any(.[]; test("/channels/[0-9]+/messages$")))')
  assert_equal "$(jq -r '.[-1]' <<<"$posts")" "https://discord.com/api/v10/channels/2222/messages
https://discord.com/api/v10/channels/1562486564871995482/messages"
  assert_equal "$(head -n 1 <<<"$posts" | jq -c --arg d "$BATS_TEST_TMPDIR" '. as $args
    | [to_entries[] | select(.value == "--form-string" or .value == "-F") | $args[.key + 1]]')" \
    "$(jq -cn --arg d "$BATS_TEST_TMPDIR" '[
    "payload_json={\"content\":\"Which of the two sign-in limits stays?  \\n\\nFive tries a minute, or ten an hour.\",\"allowed_mentions\":{\"parse\":[\"users\"]}}",
    "files[0]=@\"\($d)/tickets.png\";filename=\"tickets.png\";type=image/png",
    "files[1]=@\"\($d)/second.png\";filename=\"second.png\";type=image/png"]')"
  # The ping in #coordinator is text alone.
  assert_equal "$(posted)" '"<@757> T7 has a question for you in <#2222>: Which of the two sign-in limits stays?"'
  [[ $(tail -n 1 <<<"$posts") != *'"-F"'* ]]
  assert_equal "$(logged | jq -c 'select(.event != "attachment-posted")')" '{"task":"T7","event":"asked","id":"plan","text":"Which of the two sign-in limits stays?","message":{"door":"discord","id":"1564000000000000001"}}'
  assert_equal "$(logged | jq -c 'select(.event == "attachment-posted") | [.conversation_kind, .conversation.id, .message.id, .file]')" \
    '["task","2222","1564000000000000001","tickets.png"]
["task","2222","1564000000000000001","second.png"]'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "an image team-post refuses posts nothing and logs nothing" {
  run_bin -1 --separate-stderr team-ask T7 plan --file "$BATS_TEST_TMPDIR/q.md" --attach "$BATS_TEST_TMPDIR/none.png"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-post: no image to attach: $BATS_TEST_TMPDIR/none.png
team-ask: the question was not posted, so nothing is logged"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" ""
}

# Made-up real-data markers of the registry's conventioner, for the content scanner: scan_markers
scan_markers() {
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}, {"id": "orchard", "kind": "text", "value": "fenwick"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
}

@test "a question the content scanner refuses is posted nowhere, and only the scan's denial is logged" {
  printf 'Is %s still the key to use?\n' "$(secret_for aws-access-key)" >"$BATS_TEST_TMPDIR/leak.md"
  run_bin -1 --separate-stderr team-ask T7 key --file "$BATS_TEST_TMPDIR/leak.md" --from planner
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets; refused at secrets:aws-access-key."
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" '{"task":"T7","event":"denied","role":"owner","what":"team-ask","why":"content-scan refused at secrets:aws-access-key"}'
  assert_equal "$(waiting_items_shown)" ""
}

@test "an ops question naming a real-data marker is refused, with no exception for ops, and asks again by an id" {
  scan_markers
  printf 'Void the open order of larkspur   CATERING?\n\nfilter {_id: 1187}\n' >"$BATS_TEST_TMPDIR/ops.md"
  run_bin -1 --separate-stderr team-ask T7 void --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$output" ""
  assert_equal "$(tail -n 2 <<<"$stderr")" "Blocked: the post holds a real-data marker of project conventioner (vendor-1); refer to the record by an id or a count instead, and post again.
content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged | jq -r '[.event, .what, .why] | join(" ")')" "denied team-ask content-scan refused at real-data:conventioner"

  # The same question by the record's id is asked.
  printf 'Void the open order 1187?\n' >"$BATS_TEST_TMPDIR/ops.md"
  run_bin -0 team-ask T7 void --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$(channels)" "2222
1562486564871995482"
}

@test "the scan reads the question as posted, its --script lines included" {
  scan_markers
  mkdir -p "$TEAM_HOME/tasks/T7/scripts/fenwick"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fenwick/fix.sh"
  run_bin -1 --separate-stderr team-ask T7 fix --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts/fenwick/fix.sh"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_contains "$stderr" "(orchard)"
  assert_equal "$(stub_calls curl)" ""
}

@test "a refused question posts no ping and logs nothing" {
  FAIL_POST=1 run_bin -1 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" ""
  assert_contains "$stderr" "team-post: Discord refused the post: curl: (22) The requested URL returned error: 403; nothing was posted"
  assert_contains "$stderr" "team-ask: the question was not posted, so nothing is logged"
  assert_equal "$(channels)" "2222"
  assert_equal "$(logged)" ""
}

@test "a refused ping logs nothing and names the question's id, posted already" {
  FAIL_POST=2 run_bin -1 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" ""
  assert_contains "$stderr" "team-ask: the question is posted in T7's thread as 1564000000000000001, but the ping in #coordinator was not, so nothing is logged"
  assert_equal "$(logged)" ""
}

@test "Discord's 429 exits 75 and logs nothing" {
  stub_script curl <<'EOF'
while (($#)); do [[ $1 == -D ]] && printf 'HTTP/2 429\r\nretry-after: 3\r\n\r\n' >"$2"; shift; done
exit 22
EOF
  run_bin -75 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_contains "$stderr" "team-post: Discord is rate-limiting the bot (429): try again in 3 s; nothing was posted"
  assert_equal "$(logged)" ""
}

@test "a fenced machine posts nothing and logs nothing" {
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_contains "$stderr" "a fenced machine posts nothing to Discord"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" ""
}

@test "a worker session, a planner's included, asks nothing and logs nothing" {
  local role
  for role in planner builder reviewer ops; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -1 --separate-stderr team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
    assert_equal "$stderr" "team-ask: a $role session asks Daniel nothing in Discord: that is the coordinator's; send it your message"
  done
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" ""
}

@test "a task with no thread, a closed or unknown task, a blank file or no allowFrom is refused before any post" {
  run_bin -1 team-ask T8 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "team-ask: T8 has no Discord thread in the ledger; team-thread opens one"
  run_bin -1 team-ask T9 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "team-ask: T9 is closed"
  run_bin -1 team-ask T10 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "team-ask: T10 is not open: the ledger has no opened event for it"
  printf ' \n\n' >"$BATS_TEST_TMPDIR/blank.md"
  run_bin -1 team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/blank.md"
  assert_equal "$output" "team-ask: nothing to ask: $BATS_TEST_TMPDIR/blank.md is blank"
  run_bin -1 team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/none.md"
  assert_equal "$output" "team-ask: no file to ask: $BATS_TEST_TMPDIR/none.md"
  local access
  for access in '' '{"allowFrom": []}' '{"allowFrom": "757"}' '{"allowFrom": ["@everyone"]}'; do
    printf '%s' "$access" >"$HOME/.claude/channels/discord/access.json"
    run_bin -1 team-ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
    assert_equal "$output" "team-ask: no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel"
  done
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" ""
}

@test "a topic task is asked nothing, since its questions are its own, in its thread, and nothing is posted or logged" {
  printf '%s\n' \
    '{"ts":"2026-10-01T10:00:06Z","task":"T10","event":"opened","project":"agent-team","path":"topic","type":"research","title":"t","branch":"research/T10-t","base":"dev","base_sha":"0123456","worktree":"/w/10","message":"1563000000000000010","channel":"1563000000000000011"}' \
    '{"ts":"2026-10-01T10:00:07Z","task":"T10","event":"interview-conversation","conversation":"4444"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-ask T10 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "team-ask: T10 is a topic: its questions are its own, in its thread"
  run_bin -1 team-ask T10 run --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "team-ask: T10 is a topic: its questions are its own, in its thread"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a malformed command line is a usage error, and nothing is posted or logged" {
  local args
  for args in "" "T7" "T7 sign-in" "T7 sign-in --file" "7 sign-in --file q.md" "T7 --file q.md" \
    "T7 'sign in' --file q.md" "T7 -x --file q.md" "T7 sign-in --file q.md --from" \
    "T7 sign-in --file q.md --from Planner" "T7 sign-in more --file q.md" "T7 sign-in --file q.md --to 1111" \
    "T7 sign-in --file q.md --script" "T7 sign-in --file q.md --script ''" "T7 sign-in --file q.md --attach" \
    "T7 sign-in --file q.md --attach ''"; do
    eval "run_bin -2 team-ask $args"
    assert_contains "$output" "usage: team-ask T<n> <id> --file <question> [--from <role>] [--script <path>] [--tickets <NN,...>] [--attach <image>]..."
  done
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(logged)" ""
}

@test "--help prints the header" {
  run_bin -0 team-ask --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-ask")"
  assert_contains "$output" "Usage: team-ask T<n> <id> --file <question> [--from <role>] [--script <path>] [--tickets <NN,...>]"
  assert_contains "$output" "--tickets <NN,...>, two-digit ticket numbers joined by commas"
}
