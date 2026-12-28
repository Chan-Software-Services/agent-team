#!/usr/bin/env bats
# team post from a worker session: the test's teamd takes the post as the launch whose Claude
# process the caller runs under (as_launch), lets a planner or a topic session post only to its own
# task's interview conversation, or retract its image there, reads the text and each image once, and
# runs bin/lib/post-checks on what it read before the content scan; against the stub Discord
# (discord_stub) and the test's door, which team-for-tests starts. A capture's rules are
# tests/team-post-capture.bats'.

load helpers/common

setup() {
  sandbox
  IMAGES=$BATS_TEST_TMPDIR/wt/.scratch/task OTHER_IMAGES=$BATS_TEST_TMPDIR/wt17/.scratch/task
  mkdir -p "$IMAGES" "$OTHER_IMAGES"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[shop]
repo = "owner/shop"
path = "projects/shop"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[shop.pool]
provider = "treehouse"
lease = "scripts/th-lease.sh"
return = "scripts/th-return.sh"
slots = ["wt"]
TOML
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt" --arg wt17 "$BATS_TEST_TMPDIR/wt17" '
    {ts: "2026-10-01T10:00:00Z", task: "T7", event: "opened", project: "shop", branch: "feat/x", base: "main",
     base_sha: "abc1234", worktree: $wt},
    {ts: "2026-10-01T10:00:00Z", task: "T17", event: "opened", project: "shop", branch: "feat/y", base: "main",
     base_sha: "abc1234", worktree: $wt17},
    {ts: "2026-10-01T10:00:01Z", task: "T7", event: "conversation", conversation: "1111"},
    {ts: "2026-10-01T10:00:02Z", task: "T7", event: "interview-conversation", conversation: "5555"},
    {ts: "2026-10-01T10:00:03Z", task: "T17", event: "interview-conversation", conversation: "6666"},
    (["planner", "a0000007"], ["topic", "b0000007"], ["builder", "c0000007"], ["reviewer", "d0000007"],
     ["ops", "e0000007"]) as [$role, $session]
    | {ts: "2026-10-01T10:00:04Z", task: "T7", event: "launch", role: $role, session: $session, worktree: $wt,
       toolkits: []}' >"$TEAM_HOME/ledger.jsonl"
  echo "Tile 1 is the bar as it is, tile 2 the new one." >"$IMAGES/q.md"
  echo "Which of the two sign-in limits stays?" >"$BATS_TEST_TMPDIR/q.md"
  # The content scanner's values files, so a post gets past the scan.
  scan_values_empty
  discord_stub
}

# T7's session of <role> runs a bin command as a process of its launch, run's flags first:
# as_role <role> <-N...> <command...>
as_role() {
  local role=$1 opts=() session
  shift
  while [[ $1 == -* ]]; do opts+=("$1"); shift; done
  session=$(jq -r --arg role "$role" 'select(.event == "launch" and .role == $role) | .session' "$TEAM_HOME/ledger.jsonl")
  guard_sandbox || return 1
  AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run "${opts[@]}" as_launch "$session" "$REPO_ROOT/bin/$1" "${@:2}"
}

# The planner of T7 runs a bin command: as_planner <-N...> <command...>
as_planner() {
  as_role planner "$@"
}

# The stub Discord's calls of <method> on paths matching <regex>, one JSON line each:
# discord_calls <method> <regex>
discord_calls() {
  [[ -e $DISCORD_STUB_DIR/calls.jsonl ]] || return 0
  jq -c --arg method "$1" --arg path "$2" 'select(.method == $method and (.path | test($path)))' \
    "$DISCORD_STUB_DIR/calls.jsonl"
}

# The channel each message went to, one per line.
channels() {
  discord_calls POST '/messages$' | jq -r '.path | capture("channels/(?<c>[0-9]+)/messages$").c'
}

# The ledger's lines of <kind>, with no ts, one per line: logged <kind>
logged() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# A PNG at <path>: png <path>
png() {
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$1"
}

@test "a planner's question with an image posts to its own task's interview conversation, and it may retract the image" {
  png "$IMAGES/tiles.png"
  as_planner -0 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/tiles.png"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$(channels)" "5555"
  assert_equal "$(discord_calls POST /messages$ | jq -c '[.body.content, [.files[]?]]')" \
    '["Tile 1 is the bar as it is, tile 2 the new one.",["tiles.png"]]'
  assert_equal "$(logged attachment-posted | jq -c '[.task, .conversation_kind, .file]')" '["T7","interview","tiles.png"]'

  as_planner -0 team post --interview T7 --retract 1561000000000001001
  assert_equal "$(discord_calls DELETE . | jq -r .path)" "channels/5555/messages/1561000000000001001"
  assert_equal "$(logged attachment-retracted | jq -r .message.id)" "1561000000000001001"
  run_bin -0 team-log --check
}

@test "a planner or a topic session posts nowhere but its own task's interview conversation, in the spec's words" {
  local role args
  for role in planner topic; do
    for args in "--interview T17" "T7" "--coordinator" "--assistant"; do
      # shellcheck disable=SC2086 # the destination's words
      as_role "$role" -1 team post $args --file "$IMAGES/q.md"
      assert_equal "$output" "a $role posts only to its own task's interview conversation"
    done
  done
  as_role topic -0 team post --interview T7 --file "$IMAGES/q.md"
  assert_equal "$(channels)" "5555"
}

@test "a builder's post, or a reviewer's or an ops session's, is refused, its own task's interview conversation's too" {
  local role
  for role in builder reviewer; do
    as_role "$role" -1 team post --interview T7 --file "$IMAGES/q.md"
    assert_equal "$output" "a $role posts only to its own task's interview conversation"
    as_role "$role" -1 team post T7 --file "$IMAGES/q.md"
    assert_equal "$output" "a $role posts only to its own task's interview conversation"
  done
  as_role ops -1 team post --coordinator --file "$IMAGES/q.md"
  assert_equal "$output" "an ops posts only to its own task's interview conversation"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged effect-claimed)" ""
}

@test "a post to another task's interview conversation is refused, the coordinator's posts anywhere" {
  as_planner -1 team post --interview T17 --file "$IMAGES/q.md"
  assert_equal "$output" "a planner posts only to its own task's interview conversation"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]

  # A command line under no launch, the coordinator's or Daniel's own, meets no worker rule.
  run_bin -0 team post --interview T17 --file "$BATS_TEST_TMPDIR/q.md"
  run_bin -0 team post --coordinator --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(channels)" $'6666\n1562486564871995482'
}

@test "a worker's text must be a file of its own task directory, by its real path and no link; another session's may be anywhere" {
  local outside=$BATS_TEST_TMPDIR/q.md refusal="a worker session posts only a file in T7's task directory"
  ln -s "$outside" "$IMAGES/link.md"
  ln -s "$IMAGES/q.md" "$IMAGES/inner.md"
  ln -s "$BATS_TEST_TMPDIR" "$IMAGES/linked-dir"
  echo "named twice" >"$BATS_TEST_TMPDIR/twice.md"
  ln "$BATS_TEST_TMPDIR/twice.md" "$IMAGES/twice.md"
  echo "the other task's" >"$OTHER_IMAGES/q.md"
  echo "the worktree's" >"$BATS_TEST_TMPDIR/wt/q.md"
  local path
  for path in "$outside" "$IMAGES/linked-dir/q.md" "$OTHER_IMAGES/q.md" "$BATS_TEST_TMPDIR/wt/q.md" "$IMAGES/../../q.md"; do
    as_planner -1 team post --interview T7 --file "$path"
    assert_equal "$output" "cannot post $path: $refusal"
  done
  for path in "$IMAGES/link.md" "$IMAGES/inner.md" "$IMAGES/twice.md"; do
    as_planner -1 team post --interview T7 --file "$path"
    assert_equal "$output" "cannot post $path: it is a link"
  done
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]

  as_planner -0 team post --interview T7 --file "$IMAGES/q.md"
  assert_equal "$(discord_calls POST /messages$ | jq -c .body.content)" '"Tile 1 is the bar as it is, tile 2 the new one."'

  # A worktree the task returned is no longer its own.
  echo "{\"ts\":\"2026-10-02T10:00:00Z\",\"task\":\"T7\",\"event\":\"worktree-returned\",\"project\":\"shop\",\"worktree\":\"$BATS_TEST_TMPDIR/wt\"}" >>"$TEAM_HOME/ledger.jsonl"
  as_planner -1 team post --interview T7 --file "$IMAGES/q.md"
  assert_equal "$output" "cannot post $IMAGES/q.md: $refusal"

  run_bin -0 team post --interview T7 --file "$outside"
  # A second name of a file is for a worker's post to mind, a link for every one.
  run_bin -0 team post --interview T7 --file "$BATS_TEST_TMPDIR/twice.md"
  run_bin -1 team post --interview T7 --file "$IMAGES/link.md"
  assert_equal "$output" "cannot post $IMAGES/link.md: it is a link"
}

@test "a worker's attachment must be its task's own image, no link; each refusal names the path and sends nothing" {
  local ui=$TEAM_HOME/tasks/T7/ui outside=$BATS_TEST_TMPDIR/outside q=$IMAGES/q.md
  mkdir -p "$ui/capture-1" "$outside" "$TEAM_HOME/tasks/T17/ui"
  png "$outside/real.png"
  png "$OTHER_IMAGES/theirs.png"
  png "$TEAM_HOME/tasks/T17/ui/theirs.png"
  png "$TEAM_HOME/tasks/T7/beside-ui.png"
  png "$BATS_TEST_TMPDIR/wt/beside-task.png"
  png "$ui/capture-1/page.png"
  png "$IMAGES/fine.png"
  ln -s "$outside/real.png" "$IMAGES/link.png"
  ln -s "$IMAGES/fine.png" "$IMAGES/inner-link.png"
  ln -s "$outside" "$IMAGES/linked-dir"
  # A hard link has its real path here, whatever else names the same file.
  png "$ui/capture-1/element.png"
  ln "$ui/capture-1/element.png" "$IMAGES/hard-link.png"
  # The top of ui/ holds what no one can vouch for: a flat capture an older team-ui left, a file
  # team-ui --attach copied from another channel, and Daniel's own images.
  png "$ui/flat-page.png"
  echo "just text" >"$IMAGES/text.png"
  printf 'BM\0\0\0\0\0\0\0\0\0\0\0\0' >"$IMAGES/bitmap.png"
  printf '\x89PNG not quite' >"$IMAGES/almost.png"
  printf 'RIFF\0\0\0\0WAVEfmt ' >"$IMAGES/sound.png"

  local from="a worker session attaches only from T7's task directory"
  local bytes="not a PNG, JPEG, WebP or GIF by its first bytes"
  local refused=(
    "$ui/flat-page.png|$from" "$IMAGES/hard-link.png|it is a link"
    "$outside/real.png|$from" "$OTHER_IMAGES/theirs.png|$from"
    "$TEAM_HOME/tasks/T17/ui/theirs.png|$from" "$TEAM_HOME/tasks/T7/beside-ui.png|$from"
    "$BATS_TEST_TMPDIR/wt/beside-task.png|$from" "$IMAGES/../../beside-task.png|$from"
    "$IMAGES/linked-dir/real.png|$from"
    "$IMAGES/link.png|it is a link" "$IMAGES/inner-link.png|it is a link"
    "$IMAGES/text.png|$bytes" "$IMAGES/bitmap.png|$bytes"
    "$IMAGES/almost.png|$bytes" "$IMAGES/sound.png|$bytes"
    "$ui/capture-1/page.png|capture-1 holds no ui-page.md, so nothing says where its page came from"
  )
  local case
  for case in "${refused[@]}"; do
    as_planner -1 team post --interview T7 --file "$q" --attach "$IMAGES/fine.png" --attach "${case%%|*}"
    assert_equal "$output" "cannot attach ${case%%|*}: ${case#*|}"
  done
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged attachment-posted)" ""
}

@test "a worker may attach a PNG, JPEG, WebP or GIF from its task directory" {
  mkdir -p "$IMAGES/shots"
  png "$IMAGES/shots/a.png"
  printf '\xff\xd8\xff\xe0\0\x10JFIF' >"$IMAGES/shots/b.jpg"
  printf 'RIFF\x24\0\0\0WEBPVP8 ' >"$IMAGES/shots/c.webp"
  printf 'GIF87a\x01\0\x01\0' >"$IMAGES/shots/d.gif"
  printf 'GIF89a\x01\0\x01\0' >"$IMAGES/shots/e.gif"
  as_planner -0 team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/shots/a.png" \
    --attach "$IMAGES/shots/b.jpg" --attach "$IMAGES/shots/c.webp" --attach "$IMAGES/shots/d.gif" \
    --attach "$IMAGES/shots/e.gif"
  assert_equal "$(discord_calls POST /messages$ | jq -r '.files[]')" $'a.png\nb.jpg\nc.webp\nd.gif\ne.gif'
}

@test "a worker's retract goes only to its own task's interview conversation; teamd's own checks hold the id" {
  jq -cn '{ts: "2026-10-01T10:00:05Z", task: "T17", event: "attachment-posted", conversation_kind: "interview",
    conversation: "6666", message: "900", file: "one.png"}' >>"$TEAM_HOME/ledger.jsonl"
  as_planner -1 team post --interview T17 --retract 900
  assert_equal "$output" "a planner posts only to its own task's interview conversation"
  as_role builder -1 team post --interview T7 --retract 900
  assert_equal "$output" "a builder posts only to its own task's interview conversation"
  as_planner -1 --separate-stderr team post --interview T7 --retract 900
  assert_equal "$stderr" "the ledger records no image post 900 in T7's interview thread, so nothing was retracted"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged attachment-retracted)" ""
}
