#!/usr/bin/env bats
# team ask: a question put to Daniel in one call: teamd's ask verb posts it, with any images, in
# the task's thread with a ping in #coordinator, both through the test's door to the stub Discord
# (discord_stub), then logs question, asked, the two item-surfaced lines and the settle in one
# batch, the asked parking the task by itself, and nothing but the claim when a post fails.

load helpers/common
load helpers/consult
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
  discord_stub
  # #coordinator's guild, which the inbox's rules read for an ask's link.
  inbox_guild_kept
  # Nothing reaches curl: each call fails as curl -f does on a 404.
  stub_script curl <<'EOF'
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
EOF
}

# The stub Discord's posts of messages, one JSON line each.
discord_posts() {
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]] || jq -c 'select(.method == "POST" and (.path | test("/messages$")))' "$DISCORD_STUB_DIR/calls.jsonl"
}

# The content of each message posted, one JSON string per line.
posted() {
  discord_posts | jq -c '.body.content'
}

# The channel each message went to, one per line.
channels() {
  discord_posts | jq -r '.path | capture("channels/(?<c>[0-9]+)/messages$").c'
}

# The stub Discord answers the next post to channel <channel> with <answer>, its {status, body,
# retry_after?}: refuse_post <channel> <answer>
refuse_post() {
  printf '%s\n' "$2" >"$DISCORD_STUB_DIR/answer-POST-channels_$1_messages.json"
}

# The ledger's events after the setup's, without their ts, but for the posts' effect lines and the
# item-surfaced lines (surfaced).
logged() {
  tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -c 'select((.event | startswith("effect-")) or .event == "item-surfaced" | not) | del(.ts, .v, .writer, .prev)'
}

# The item-surfaced lines after the setup's, each [its task, its item's kind, task and id, its
# place, its messages' ids], one per line.
surfaced() {
  tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -c 'select(.event == "item-surfaced")
    | [.task, (.item | split("/")[:3] | join("/")), .place, [.messages[].id]]'
}

@test "an ask posts the question in the thread and a ping in #coordinator, logs question and asked, which parks the task, and prints the ids" {
  run_bin -0 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" '{"task":"T7","id":"sign-in","question":["1561000000000001001"],"ping":"1561000000000001002"}'
  assert_equal "$stderr" ""
  assert_equal "$(channels)" "2222
1562486564871995482"
  assert_equal "$(posted)" '"Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."
"<@757> T7 has a question for you in <#2222>: Which of the two sign-in limits stays?"'
  assert_equal "$(logged)" '{"task":"T7","event":"question","role":"planner","text":"Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."}
{"task":"T7","event":"asked","id":"sign-in","text":"Which of the two sign-in limits stays?","message":{"door":"discord","id":"1561000000000001001"}}'
  # The request item is surfaced where it was posted: the question in the task's thread, the ping in
  # #coordinator, both in the asked's batch, which the settle of the post's claim ends.
  assert_equal "$(surfaced)" '["T7","request/T7/sign-in","conversation",["1561000000000001001"]]
["T7","request/T7/sign-in","coordinator",["1561000000000001002"]]'
  assert_equal "$(tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -r .event | tr '\n' ' ')" \
    "effect-claimed question asked item-surfaced item-surfaced effect-settled "
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # The asked is the task's wait on Daniel, with no waiting line of its own.
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(select(.task == "T7")) | [waiting.reason, parked]' \
    "$TEAM_HOME/ledger.jsonl")" '["ask sign-in",true]'
  # The inbox teamd writes to waiting.md lists it, linked to the question.
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **1** T7 sign-in: Which of the two sign-in limits stays? <https://discord.com/channels/$INBOX_GUILD/2222/1561000000000001001> - unblocks 1 (1 task)"
}

@test "--tickets logs the ask with the tickets it holds, which parks the task only once none of its work is unfinished" {
  run_bin -0 team ask T7 prune --file "$BATS_TEST_TMPDIR/q.md" --tickets 03,04
  assert_equal "$(logged)" '{"task":"T7","event":"asked","id":"prune","text":"Which of the two sign-in limits stays?","message":{"door":"discord","id":"1561000000000001001"},"tickets":["03","04"]}'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(select(.task == "T7")) | parked' "$TEAM_HOME/ledger.jsonl")" true
  # Anything but two-digit numbers joined by commas is a usage error, and nothing is posted.
  local before bad
  before=$(discord_posts | wc -l)
  for bad in 3 '03,' '03,,04' '03 04' ab ''; do
    run_bin -2 team ask T7 prune --file "$BATS_TEST_TMPDIR/q.md" --tickets "$bad"
    assert_contains "$output" "--tickets takes two-digit ticket numbers joined by commas, as 03,04"
  done
  assert_equal "$(discord_posts | wc -l)" "$before"
}

@test "a --script ask naming a PR stays on waiting.md past a merge-approved of it, until its own answer, while a plain ask naming it is settled" {
  mkdir -p "$TEAM_HOME/tasks/T7/scripts"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fix.sh"
  local url=https://github.com/owner/proj/pull/4
  printf 'Run the step %s needs before its merge?\n' "$url" >"$BATS_TEST_TMPDIR/startup.md"
  printf 'Merge %s?\n' "$url" >"$BATS_TEST_TMPDIR/merge.md"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" T7 pr "url=$url" head=abc1234def
  run_bin -0 team ask T7 startup --file "$BATS_TEST_TMPDIR/startup.md" --script "$TEAM_HOME/tasks/T7/scripts/fix.sh"
  run_bin -0 team ask T7 merge --file "$BATS_TEST_TMPDIR/merge.md"
  # A kind team-log takes no more, so an old line of it is written here.
  jq -cn --arg url "$url" --arg ts "$(date -u +%FT%TZ)" '
    {ts: $ts, task: "T7", event: "merge-approved", url: $url, message: "1563000000000000001", head: "abc1234def"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team inbox --json
  assert_equal "$(jq -r '.items[].key | split(" ")[:3] | join(" ")' <<<"$output")" "ask T7 startup"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" T7 answered id=startup answer=yes
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "--script hashes the script first, ends the question with its path, its sha256 and what runs it, and logs one asked with both" {
  mkdir -p "$TEAM_HOME/tasks/T7/scripts"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fix.sh"
  ln -s "$TEAM_HOME/tasks/T7/scripts/fix.sh" "$BATS_TEST_TMPDIR/link.sh"
  local hash path=$TEAM_HOME/tasks/T7/scripts/fix.sh
  hash=$(sha256sum "$path" | cut -d' ' -f1)
  (cd "$BATS_TEST_TMPDIR" && run_bin -0 team ask T7 fix --file q.md --script link.sh --from builder)
  assert_equal "$(posted | head -n 1 | jq -r .)" "Which of the two sign-in limits stays?  

Five tries a minute, or ten an hour.

Script: $path
sha256: $hash
It runs only on a reply in Discord that plainly approves it, such as \"yes\", \"approved\" or \"do it as recommended\", or, by its number on the waiting list, \"<number> yes\"."
  assert_equal "$(logged | jq -c 'select(.event == "asked")')" \
    "$(jq -cn --arg path "$path" --arg hash "$hash" '{task: "T7", event: "asked", id: "fix",
      text: "Which of the two sign-in limits stays?",
      message: {door: "discord", id: "1561000000000001001"}, script: $path, sha256: $hash}')"
  assert_equal "$(logged | jq -r .event)" "question
asked"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0

  # A script that is not a readable file is refused before any post.
  local before
  before=$(discord_posts)
  run_bin -1 team ask T7 gone --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/none.sh"
  assert_equal "$output" "no script to ask about: $BATS_TEST_TMPDIR/none.sh"
  run_bin -1 team ask T7 gone --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts"
  assert_equal "$output" "no script to ask about: $TEAM_HOME/tasks/T7/scripts"
  # So is a script team-run-approved would never run: one outside the task's worktrees and its
  # task directory, there through a link, or in another task's directory.
  local places="$TEAM_HOME/tasks/T7"
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere" "$TEAM_HOME/tasks/T8"
  printf 'echo fixing\n' | tee "$BATS_TEST_TMPDIR/elsewhere/fix.sh" >"$TEAM_HOME/tasks/T8/fix.sh"
  ln -s "$BATS_TEST_TMPDIR/elsewhere/fix.sh" "$TEAM_HOME/tasks/T7/scripts/out.sh"
  run_bin -1 team ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/elsewhere/fix.sh"
  assert_equal "$output" "$BATS_TEST_TMPDIR/elsewhere/fix.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  run_bin -1 team ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts/out.sh"
  assert_equal "$output" "$TEAM_HOME/tasks/T7/scripts/out.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  run_bin -1 team ask T7 out --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T8/fix.sh"
  assert_equal "$output" "$TEAM_HOME/tasks/T8/fix.sh is not under T7's worktrees or its task directory, so team-run-approved would never run it: $places"
  assert_equal "$(discord_posts)" "$before"
  assert_equal "$(logged | jq -r .event)" "question
asked"
}

@test "--script refuses a question that recommends anything but running it, posting and logging nothing, and takes one that recommends running it" {
  mkdir -p "$TEAM_HOME/tasks/T7/scripts"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fix.sh"
  local script=$TEAM_HOME/tasks/T7/scripts/fix.sh recommended
  for recommended in 'Recommended: (a), since it is cheaper' 'Recommended: wait for the release' \
    'Recommended: run it after the release' '**Recommended:** wait for the release'; do
    printf 'Run the fix?\n%s\n' "$recommended" >"$BATS_TEST_TMPDIR/r.md"
    run_bin -1 team ask T7 fix --file "$BATS_TEST_TMPDIR/r.md" --script "$script"
    assert_equal "$output" "a script's ask recommends running it: write its Recommended: line as \"run it, since <why>\", or ask what else it holds in an ask of its own"
  done
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" ""
  local ref
  ref=$(recorded_consult)
  printf 'Run the fix?\nRecommended: run it, since it only reads\nConsult: %s recommends A\n' "$ref" >"$BATS_TEST_TMPDIR/r.md"
  run_bin -0 team ask T7 fix --file "$BATS_TEST_TMPDIR/r.md" --script "$script"
  assert_equal "$(logged | jq -r 'select(.event == "asked") | .id')" fix
}

@test "the ask writes no waiting.md, which teamd keeps, so one that cannot be written leaves the ask standing and unsaid" {
  waiting_unwritable
  run_bin -0 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" '{"task":"T7","id":"sign-in","question":["1561000000000001001"],"ping":"1561000000000001002"}'
  assert_equal "$stderr" ""
  assert_equal "$(logged | jq -r .event)" asked
  [[ -d $TEAM_HOME/waiting.md ]]
}

@test "with no --from the ask is the coordinator's own, so no question is logged" {
  run_bin -0 team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(logged | jq -r .event)" asked
}

@test "an ops session's question is posted whole, and logged and pinged only as its length and the thread it is in" {
  printf 'Write 2 orders of Jean Dupré?\n\nfilter {_id: 1187}, set {status: "void"}\n' >"$BATS_TEST_TMPDIR/ops.md"
  local question
  question=$(<"$BATS_TEST_TMPDIR/ops.md")
  assert_equal "${#question}" 71
  run_bin -0 --separate-stderr team ask T7 write-1 --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$output" '{"task":"T7","id":"write-1","question":["1561000000000001001"],"ping":"1561000000000001002"}'
  local line="An ops question of 71 characters, in T7's thread."
  assert_equal "$(posted)" "$(jq -cn --arg q "$question" '$q')
\"<@757> T7 has a question for you in <#2222>: $line\""
  assert_equal "$(logged)" "{\"task\":\"T7\",\"event\":\"question\",\"role\":\"ops\",\"chars\":71,\"message\":{\"door\":\"discord\",\"id\":\"1561000000000001001\"}}
{\"task\":\"T7\",\"event\":\"asked\",\"id\":\"write-1\",\"text\":\"$line\",\"message\":{\"door\":\"discord\",\"id\":\"1561000000000001001\"}}"
  # The id as the question writes it, since four digits alone can stand in an effect's hex key.
  if jq -c 'del(.prev)' "$TEAM_HOME/ledger.jsonl" | grep -E 'Dupré|_id: 1187'; then
    echo "the ledger holds the ops question's text" >&2
    return 1
  fi
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # waiting.md, and the snapshot's pending asks, show it by that line.
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **1** T7 write-1: $line <https://discord.com/channels/$INBOX_GUILD/2222/1561000000000001001> - unblocks 1 (1 task)"
}

@test "the ping mentions each of Daniel's ids and cuts a long first line" {
  echo '{"allowFrom": ["757", 758], "groups": {}}' >"$HOME/.claude/channels/discord/access.json"
  local long
  long=$(printf 'word %.0s' {1..60})
  printf '%s\nmore\n' "$long" >"$BATS_TEST_TMPDIR/q.md"
  run_bin -0 team ask T7 long --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(posted | tail -n 1 | jq -r .)" "<@757> <@758> T7 has a question for you in <#2222>: ${long:0:197}..."
  # asked keeps the whole first line.
  assert_equal "$(logged | jq -r 'select(.event == "asked") | .text')" "${long% }"
}

@test "a team's ask posts its question in #coordinator with Daniel's mentions first" {
  echo '{"allowFrom": ["757", 758], "groups": {}}' >"$HOME/.claude/channels/discord/access.json"
  run_bin -0 team ask team sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(channels)" "1562486564871995482"
  assert_equal "$(posted)" '"<@757> <@758> Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."'
}

@test "a team's ask with no owner on the door's record sends nothing and settles its claim failed, and asks once an owner is on record" {
  local no_owner="no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel"
  echo '{"allowFrom": []}' >"$HOME/.claude/channels/discord/access.json"
  run_bin -1 --separate-stderr team ask team sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post to #coordinator: $no_owner"
  assert_equal "$(discord_posts)" ""
  assert_equal "$(tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -r '[.task, .event, .effect, .target, .outcome // "-", .detail // "-"] | join(" | ")')" \
    "team | effect-claimed | door-post | coordinator | - | -
team | effect-settled | door-post | coordinator | failed | $no_owner"
  echo '{"allowFrom": ["757"]}' >"$HOME/.claude/channels/discord/access.json"
  run_bin -0 --separate-stderr team ask team sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" ""
  assert_equal "$(posted)" '"<@757> Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour."'
  assert_equal "$(tail -n +9 "$TEAM_HOME/ledger.jsonl" | jq -r '[.task, .event, .outcome // .kind // "-"] | join(" ")')" \
    "team effect-claimed -
team item-opened request
team item-surfaced -
team effect-settled done"
}

@test "--attach posts each image with the question in the task's thread, none with the ping, and logs the ask as before" {
  local png=$BATS_TEST_TMPDIR/tickets.png
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$png"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$BATS_TEST_TMPDIR/second.png"
  run_bin -0 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --attach "$png" --attach "$BATS_TEST_TMPDIR/second.png"
  assert_equal "$(jq -c 'del(.ping)' <<<"$output")" '{"task":"T7","id":"sign-in","question":["1561000000000001001"]}'
  # The stub Discord's ids count each image too, so the ping's is a later one.
  [[ $(jq -r .ping <<<"$output") =~ ^15610000000000010[0-9][0-9]$ && $(jq -r .ping <<<"$output") != 1561000000000001001 ]]
  assert_equal "$stderr" ""
  # The question goes as one multipart post to the task's thread, its images with it; the ping in
  # #coordinator is text alone.
  assert_equal "$(discord_posts | jq -c '[.path, .body.content, .files]')" \
    '["channels/2222/messages","Which of the two sign-in limits stays?  \n\nFive tries a minute, or ten an hour.",["tickets.png","second.png"]]
["channels/1562486564871995482/messages","<@757> T7 has a question for you in <#2222>: Which of the two sign-in limits stays?",null]'
  assert_equal "$(logged | jq -c 'select(.event != "attachment-posted")')" '{"task":"T7","event":"asked","id":"sign-in","text":"Which of the two sign-in limits stays?","message":{"door":"discord","id":"1561000000000001001"}}'
  assert_equal "$(logged | jq -c 'select(.event == "attachment-posted") | [.conversation_kind, .conversation.id, .message.id, .file]')" \
    '["task","2222","1561000000000001001","tickets.png"]
["task","2222","1561000000000001001","second.png"]'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "an image team post refuses posts nothing and logs nothing" {
  run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --attach "$BATS_TEST_TMPDIR/none.png"
  assert_equal "$output" ""
  assert_equal "$stderr" "no image to attach: $BATS_TEST_TMPDIR/none.png"
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" ""
}

# Made-up real-data markers of the registry's conventioner, for the content scanner: scan_markers
scan_markers() {
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}, {"id": "orchard", "kind": "text", "value": "fenwick"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
}

@test "a question the content scanner refuses is posted nowhere, and only the scan's denial is logged" {
  printf 'Is %s still the key to use?\n' "$(secret_for aws-access-key)" >"$BATS_TEST_TMPDIR/leak.md"
  run_bin -1 --separate-stderr team ask T7 key --file "$BATS_TEST_TMPDIR/leak.md" --from planner
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets; refused at secrets:aws-access-key."
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" '{"task":"T7","event":"denied","role":"owner","what":"team-ask","why":"content-scan refused at secrets:aws-access-key"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "an ops question naming a real-data marker is refused, with no exception for ops, and asks again by an id" {
  scan_markers
  printf 'Void the open order of larkspur   CATERING?\n\nfilter {_id: 1187}\n' >"$BATS_TEST_TMPDIR/ops.md"
  run_bin -1 --separate-stderr team ask T7 void --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$output" ""
  assert_equal "$(tail -n 2 <<<"$stderr")" "Blocked: the post holds a real-data marker of project conventioner (vendor-1); refer to the record by an id or a count instead, and post again.
content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged | jq -r '[.event, .what, .why] | join(" ")')" "denied team-ask content-scan refused at real-data:conventioner"

  # The same question by the record's id is asked.
  printf 'Void the open order 1187?\n' >"$BATS_TEST_TMPDIR/ops.md"
  run_bin -0 team ask T7 void --file "$BATS_TEST_TMPDIR/ops.md" --from ops
  assert_equal "$(channels)" "2222
1562486564871995482"
}

@test "the scan reads the question as posted, its --script lines included" {
  scan_markers
  mkdir -p "$TEAM_HOME/tasks/T7/scripts/fenwick"
  printf 'echo fixing\n' >"$TEAM_HOME/tasks/T7/scripts/fenwick/fix.sh"
  run_bin -1 --separate-stderr team ask T7 fix --file "$BATS_TEST_TMPDIR/q.md" --script "$TEAM_HOME/tasks/T7/scripts/fenwick/fix.sh"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_contains "$stderr" "(orchard)"
  assert_equal "$(discord_posts)" ""
}

@test "a refused question posts no ping and logs nothing" {
  refuse_post 2222 '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post to T7's thread: Discord refused POST channels/2222/messages (403 Forbidden): Missing Access; nothing was posted"
  assert_equal "$(channels)" "2222"
  assert_equal "$(logged)" ""
}

@test "a refused ping logs nothing and names the question's id, posted already" {
  refuse_post 1562486564871995482 '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post to #coordinator: Discord refused POST channels/1562486564871995482/messages (403 Forbidden): Missing Access; nothing was posted; the question is posted in T7's thread as 1561000000000001001, but the ping in #coordinator was not, so nothing is logged"
  assert_equal "$(logged)" ""
}

@test "a ping Discord rate-limits past the door's deadline exits 1, final, naming the question's id, posted already" {
  refuse_post 1562486564871995482 '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600}'
  run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_equal "$output" ""
  assert_contains "$stderr" "door-discord could not do the post to #coordinator: Discord is rate-limiting the bot (429)"
  assert_contains "$stderr" "; the question is posted in T7's thread as 1561000000000001001, but the ping in #coordinator was not, so nothing is logged"
  assert_equal "$(logged)" ""
}

@test "Discord's 429 past the door's deadline exits 75 and logs nothing" {
  refuse_post 2222 '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600}'
  run_bin -75 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_contains "$stderr" "door-discord could not do the post to T7's thread: Discord is rate-limiting the bot (429)"
  assert_equal "$(logged)" ""
}

@test "a fenced machine posts nothing and logs nothing" {
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
  assert_contains "$stderr" "a fenced machine posts nothing to Discord"
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" ""
}

@test "a worker session, a planner's included, asks nothing and logs nothing" {
  local role session before
  jq -cn '(["planner", "a0000007"], ["builder", "c0000007"], ["reviewer", "d0000007"], ["ops", "e0000007"]) as [$role, $session]
    | {ts: "2026-10-01T10:00:06Z", task: "T7", event: "launch", role: $role, session: $session, worktree: "/w/7", toolkits: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  for role in planner builder reviewer ops; do
    session=$(jq -r --arg role "$role" 'select(.event == "launch" and .role == $role) | .session' "$TEAM_HOME/ledger.jsonl")
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run -1 --separate-stderr as_launch "$session" "$REPO_ROOT/bin/team" ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md"
    assert_equal "$stderr" "$([[ $role == ops ]] && echo an || echo a) $role session asks Daniel nothing in Discord: that is the coordinator's; send it your message"
  done
  assert_equal "$(discord_posts)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a task with no thread, a closed or unknown task or a blank file is refused before any post" {
  run_bin -1 team ask T8 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "T8 has no Discord thread in the ledger; team conversation open T8 opens one"
  run_bin -1 team ask T9 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "T9 is closed"
  run_bin -1 team ask T10 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "T10 is not open: the ledger has no opened event for it"
  printf ' \n\n' >"$BATS_TEST_TMPDIR/blank.md"
  run_bin -1 team ask T7 sign-in --file "$BATS_TEST_TMPDIR/blank.md"
  assert_equal "$output" "nothing to ask: $BATS_TEST_TMPDIR/blank.md is blank"
  run_bin -1 team ask T7 sign-in --file "$BATS_TEST_TMPDIR/none.md"
  assert_equal "$output" "no file to ask: $BATS_TEST_TMPDIR/none.md"
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" ""
}

@test "with no owner on the door's record the ping sends nothing, and the ask fails naming the question, posted already, its claim settled failed" {
  local access question=1561000000000001000
  for access in '' '{"allowFrom": []}' '{"allowFrom": "757"}' '{"allowFrom": ["@everyone"]}'; do
    printf '%s' "$access" >"$HOME/.claude/channels/discord/access.json"
    rm -f "$DISCORD_STUB_DIR/calls.jsonl"
    question=$((question + 1))
    run_bin -1 --separate-stderr team ask T7 sign-in --file "$BATS_TEST_TMPDIR/q.md" --from planner
    assert_equal "$output" ""
    assert_equal "$stderr" "door-discord could not do the post to #coordinator: no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel; the question is posted in T7's thread as $question, but the ping in #coordinator was not, so nothing is logged"
    assert_equal "$(channels)" "2222"
  done
  assert_equal "$(logged)" ""
  # Each claim is settled failed in the door's words, naming the question that went.
  assert_equal "$(tail -n +7 "$TEAM_HOME/ledger.jsonl" | jq -r 'select(.event == "effect-settled") | [.task, .effect, .target, .outcome, .detail] | join(" ")')" \
    "$(printf 'T7 door-post 2222 failed no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel: 156100000000000100%s\n' 1 2 3 4)"
}

@test "a topic task is asked nothing, since its questions are its own, in its thread, and nothing is posted or logged" {
  printf '%s\n' \
    '{"ts":"2026-10-01T10:00:06Z","task":"T10","event":"opened","project":"agent-team","path":"topic","type":"research","title":"t","branch":"research/T10-t","base":"dev","base_sha":"0123456","worktree":"/w/10","message":"1563000000000000010","channel":"1563000000000000011"}' \
    '{"ts":"2026-10-01T10:00:07Z","task":"T10","event":"interview-conversation","conversation":"4444"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team ask T10 sign-in --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "T10 is a topic: its questions are its own, in its thread"
  run_bin -1 team ask T10 run --file "$BATS_TEST_TMPDIR/q.md" --script "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "T10 is a topic: its questions are its own, in its thread"
  assert_equal "$(discord_posts)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a malformed command line is a usage error, and nothing is posted or logged" {
  local args
  for args in "" "T7" "T7 sign-in" "T7 sign-in --file" "7 sign-in --file q.md" "T7 --file q.md" \
    "T7 'sign in' --file q.md" "T7 -x --file q.md" "T7 sign-in --file q.md --from" \
    "T7 sign-in --file q.md --from Planner" "T7 sign-in more --file q.md" "T7 sign-in --file q.md --to 1111" \
    "T7 sign-in --file q.md --script" "T7 sign-in --file q.md --script ''" "T7 sign-in --file q.md --attach" \
    "T7 sign-in --file q.md --attach ''"; do
    eval "run_bin -2 team ask $args"
    [[ ${lines[0]} == error:* ]]
  done
  assert_equal "$(discord_posts)" ""
  assert_equal "$(logged)" ""
}

@test "--help prints what the ask does and its options" {
  run_bin -0 team ask --help
  assert_equal "${lines[0]}" "Ask Daniel a question in the task's conversation and ping #coordinator"
  assert_contains "$output" "team ask --file <QUESTION> [--from <ROLE>] [--script <PATH>] [--tickets <NN,...>] [--attach <IMAGE>]... <TASK> <ID>"
  assert_contains "$output" "--tickets <NN,...>"
  run_bin -0 team ask --help=full
  assert_contains "$output" "or teamd misses three checks in a row, or an hour passes with no answer), the command sends the ask again under its call id after 1, 2, 4, 8 and 15 s"
  assert_contains "$output" "A send begun within those 60 s waits as long as the first before the command gives up"
  assert_contains "$output" "Exits 1 refused, or when 60 s pass with the answer still lost (\"teamd has not answered the ask in <n>s"
  assert_contains "$output" "75 when the first connection to teamd fails, sending nothing"
}
