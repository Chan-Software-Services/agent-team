#!/usr/bin/env bats
# team post: posting a file's text through the door to a task's Discord thread, its interview
# thread, #coordinator or #assistant, with images in either of the task's threads, and retracting an
# interview image; teamd scans the text, claims door-post, has the door post it, and logs the
# settle with each attachment-posted, against the stub Discord (discord_stub) and the test's door,
# which team-for-tests starts. The door's own cutting and multipart rules are crates/door-discord's
# tests; a worker session's post is tests/team-post-worker.bats', its capture rules
# tests/team-post-capture.bats'.

load helpers/common

setup() {
  sandbox
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"conversation","conversation":"1111"}
{"ts":"2026-10-01T10:00:01Z","task":"T17","event":"conversation","conversation":"9999"}
{"ts":"2026-10-01T10:00:02Z","task":"T7","event":"conversation","conversation":"2222"}
LEDGER
  echo "Which of the two sign-in limits stays?" >"$BATS_TEST_TMPDIR/q.md"
  # The registry and the content scanner's values files, so a post gets past the scan.
  scan_registry
  discord_stub
}

# The stub Discord's calls of <method> on paths matching <regex>, one JSON line each:
# discord_calls <method> <regex>
discord_calls() {
  [[ -e $DISCORD_STUB_DIR/calls.jsonl ]] || return 0
  jq -c --arg method "$1" --arg path "$2" 'select(.method == $method and (.path | test($path)))' \
    "$DISCORD_STUB_DIR/calls.jsonl"
}

# The content of each message posted, one JSON string per line.
posted() {
  discord_calls POST '/messages$' | jq -c '.body.content'
}

# The channel each message went to, one per line.
channels() {
  discord_calls POST '/messages$' | jq -r '.path | capture("channels/(?<c>[0-9]+)/messages$").c'
}

# The ledger's lines of <kind>, with no ts, one per line: logged <kind>
logged() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The ledger's events from line <n> on, one kind per line: kinds_from <n>
kinds_from() {
  tail -n "+$1" "$TEAM_HOME/ledger.jsonl" | jq -r .event
}

# T7's and T17's interview threads, 5555 and 6666, and T7's task directory, IMAGES, with a
# question in it.
interview_task() {
  IMAGES=$BATS_TEST_TMPDIR/wt/.scratch/task
  mkdir -p "$IMAGES"
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:03Z","task":"T7","event":"interview-conversation","conversation":"5555"}
{"ts":"2026-10-01T10:00:04Z","task":"T17","event":"interview-conversation","conversation":"6666"}
LEDGER
  echo "Tile 1 is the bar as it is, tile 2 the new one." >"$IMAGES/q.md"
  scan_values_empty
}

# A PNG at <path>, of <size> bytes when given (a sparse file): png <path> [<size>]
png() {
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$1"
  [[ -z ${2:-} ]] || truncate -s "$2" "$1"
}

# The stub Discord answers the next <method> of channels/<channel>/messages with <answer>, its
# {status, body, retry_after?}, and every one after it too when <keep> is given:
# discord_answers <method> <channel> <answer> [keep]
discord_answers() {
  local answer=$3
  [[ -z ${4:-} ]] || answer=$(jq -c '. + {keep: true}' <<<"$answer")
  printf '%s\n' "$answer" >"$DISCORD_STUB_DIR/answer-$1-channels_$2_messages.json"
}

# A file holding <text> exactly, no line break added: body <text>
body() {
  printf '%s' "$1" >"$BATS_TEST_TMPDIR/body.md"
}

# <n> copies of the character <c>: run_of <c> <n>
run_of() {
  local s
  printf -v s '%*s' "$2" ''
  printf '%s' "${s// /$1}"
}

@test "a post goes to the task's latest thread, the message id printed, its claim logged under the post's key and its done settle with the message" {
  local before
  before=$(($(wc -l <"$TEAM_HOME/ledger.jsonl") + 1))
  run_bin -0 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$stderr" ""
  assert_equal "$(channels)" "2222"
  assert_equal "$(discord_calls POST /messages$ | jq -c '[.authorized, (.body | del(.nonce, .enforce_nonce))]')" \
    '[true,{"content":"Which of the two sign-in limits stays?","allowed_mentions":{"parse":["users"]}}]'
  assert_equal "$(kinds_from "$before" | paste -sd ' ')" "effect-claimed effect-settled"
  assert_equal "$(logged effect-claimed | jq -c 'del(.key)')" '{"task":"T7","event":"effect-claimed","effect":"door-post","target":"2222"}'
  assert_equal "$(logged effect-settled | jq -c 'del(.key)')" '{"task":"T7","event":"effect-settled","effect":"door-post","target":"2222","outcome":"done","messages":[{"door":"discord","id":"1561000000000001001"}]}'
  assert_equal "$(jq -r 'select(.event == "effect-claimed") | .key' "$TEAM_HOME/ledger.jsonl" | grep -cE '^post-[0-9a-f]{32}$')" 1
  assert_equal "$(logged effect-settled | jq -r .key)" "$(logged effect-claimed | jq -r .key)"
  run_bin -0 team-log --check
}

@test "--coordinator and --assistant post to their channels, logged under the team" {
  run_bin -0 team post --coordinator --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001001"
  run_bin -0 team post --assistant --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001002"
  assert_equal "$(channels)" $'1562486564871995482\n1570965039278596199'
  assert_equal "$(logged effect-settled | jq -r '[.task, .target, .outcome] | join(" ")')" $'team coordinator done\nteam assistant done'
}

@test "a release line goes to #assistant or its thread once the lease is released, with no ledger line, and a plain post stays refused" {
  hold_lease >/dev/null
  run_bin -0 team lease release
  local before
  before=$(<"$TEAM_HOME/ledger.jsonl")
  # The ledger's writer appends nothing once the lease is released, which is why the line is not
  # logged.
  run_bin -1 --separate-stderr team post --assistant --file "$BATS_TEST_TMPDIR/q.md"
  assert_contains "$stderr" "home-pc released the lease"
  assert_equal "$(channels)" ""

  run_bin -0 team post --assistant --release --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001001"
  run_bin -0 team post --assistant --release --thread 7777 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001002"
  assert_equal "$(channels)" $'1570965039278596199\n7777'
  assert_equal "$(posted | sort -u)" '"Which of the two sign-in limits stays?"'
  assert_equal "$(<"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a release line is refused from a machine that did not just release the lease, and from one with no lease record" {
  run_bin -1 --separate-stderr team post --assistant --release --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "a release line is posted only by the machine whose lease record says it released the lease"
  hold_lease >/dev/null
  run_bin -1 --separate-stderr team post --assistant --release --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "a release line is posted only by the machine whose lease record says it released the lease"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
}

@test "a task with no thread is refused, naming the command that opens one, and nothing is posted or logged" {
  run_bin -1 --separate-stderr team post T8 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "T8 has no Discord thread in the ledger; team conversation open T8 opens one"
  assert_equal "$(channels)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 3
}

@test "--interview posts to the task's interview thread, never its task thread" {
  run_bin -1 --separate-stderr team post --interview T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "T7 has no interview thread in the ledger; team conversation open T7 --interview opens one"
  assert_equal "$(channels)" ""

  interview_task
  run_bin -0 team post --interview T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" "1561000000000001001"
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(channels)" $'5555\n2222'
}

@test "a malformed command line is a usage error, and nothing is posted" {
  local args
  for args in "" "T7" "--file q.md --retract 1" "T7 --coordinator --file q.md" "T7 --assistant --file q.md" \
    "--coordinator --assistant --file q.md" "T7 --interview T7 --file q.md" "T7 --file" "T7 T8 --file q.md" \
    "--coordinator --file q.md --attach s.png" "--assistant --file q.md --attach s.png" "T7 --retract 1" \
    "--coordinator --retract 1" "--interview T7 --retract" "--interview T7 --retract 1 --file q.md" \
    "--interview T7 --retract 1 --attach s.png" "T7 --file q.md --thread task" "--release --file q.md" \
    "--coordinator --release --file q.md" "T7 --release --file q.md" "--assistant --file q.md --thread 7" \
    "--assistant --release --file q.md --attach s.png" "--assistant --release --retract 1"; do
    # shellcheck disable=SC2086 # each case is its words
    run_bin -2 --separate-stderr team post $args
    [[ $stderr == "error: "* ]]
  done
  for args in "7 --file q.md" "T0 --file q.md" "--interview 7 --file q.md"; do
    # shellcheck disable=SC2086 # each case is its words
    run_bin -1 --separate-stderr team post $args
    assert_contains "$stderr" "is not a task id, which looks like T<n>"
  done
  assert_equal "$(channels)" ""
}

@test "a missing, empty or blank file is refused, and nothing is posted or logged" {
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/none.md"
  assert_equal "$stderr" "no file to post: $BATS_TEST_TMPDIR/none.md"
  body ""
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$stderr" "nothing to post: $BATS_TEST_TMPDIR/body.md is blank"
  body $'\n  \n\n'
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$stderr" "nothing to post: $BATS_TEST_TMPDIR/body.md is blank"
  # A relative path is read from where team runs.
  cd "$BATS_TEST_TMPDIR"
  run_bin -1 --separate-stderr team post T7 --file none.md
  assert_equal "$stderr" "no file to post: $BATS_TEST_TMPDIR/none.md"
  assert_equal "$(channels)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 3
}

@test "trailing blank lines and spaces are dropped; the rest is posted as written" {
  body $'  Two lines,\n\n*kept* as `written` <@123>  \n\n\n'
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$(posted)" '"  Two lines,\n\n*kept* as `written` <@123>"'
}

@test "a body over 2000 characters is posted as several messages, in order, each id printed" {
  body "$(run_of a 1500)"$'\n\n'"$(run_of b 1500)"$'\n\n'"$(run_of c 1500)"$'\n'
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$output" $'1561000000000001001\n1561000000000001002\n1561000000000001003'
  assert_equal "$(posted | jq -r .)" "$(run_of a 1500)"$'\n'"$(run_of b 1500)"$'\n'"$(run_of c 1500)"
  # One post is one claim and one settle, whatever its parts.
  assert_equal "$(logged effect-settled | wc -l)" 1
}

@test "a fenced machine posts, attaches, retracts and archives nothing" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAMD_TEST_PROBE=none
  interview_task
  png "$IMAGES/one.png"
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  local fenced="this machine is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2)"
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "$fenced: a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
  run_bin -1 --separate-stderr team post --coordinator --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$stderr" "$fenced: a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/one.png"
  assert_equal "$stderr" "$fenced: a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
  echo '{"ts":"2026-10-01T10:00:05Z","task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":"5555","message":"900","file":"one.png"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team post --interview T7 --retract 900
  assert_equal "$stderr" "$fenced: a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
  run_bin -1 --separate-stderr team conversation archive 5555
  assert_equal "$stderr" "$fenced: a fenced machine archives no thread; the coordinator on the holder does."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 6
}

@test "a machine whose probe is ten minutes old posts and logs nothing until team lease status reads origin again" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAMD_TEST_PROBE=none
  hold_lease >/dev/null
  local probe=$HOME/.local/state/agent-team/probe.json old before
  old=$(date -u -d '10 minutes ago' +%FT%TZ)
  jq -c --arg at "$old" '.checked_at = $at' "$probe" >"$BATS_TEST_TMPDIR/probe.json"
  mv "$BATS_TEST_TMPDIR/probe.json" "$probe"
  before=$(<"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "home-pc cannot tell whether it still holds the lease (this machine's lease probe $probe was last written at $old, over 180 seconds ago, so teamd's lease watch is not running), and until it can it posts nothing to Discord; the coordinator on the holder answers there. Run \`team lease status\`, which reads origin's lease again and says what is wrong, then try again."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(<"$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team lease status
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(channels)" 2222
}

@test "a refusal from Discord exits 1 with the door's reason and settles the claim failed; no output holds the token" {
  discord_answers POST 2222 '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post to T7's thread: Discord refused POST channels/2222/messages (403 Forbidden): Missing Access; nothing was posted"
  assert_equal "$(logged effect-settled | jq -c '[.target, .outcome, .detail]')" \
    '["2222","failed","Discord refused POST channels/2222/messages (403 Forbidden): Missing Access; nothing was posted"]'
  [[ $stderr != *"$FAKE_DISCORD_TOKEN"* ]]
  [[ $(<"$TEAM_HOME/ledger.jsonl") != *"$FAKE_DISCORD_TOKEN"* ]]
  # The answer was once only: the next post goes, the bot's token on it.
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(discord_calls POST /messages$ | jq -r .authorized | uniq)" true
}

@test "a 429 on a later part exits 1, final, naming the part posted and its id, and logs only its settle and its images" {
  interview_task
  png "$IMAGES/one.png"
  body "$(run_of a 1500)"$'\n\n'"$(run_of b 1500)"$'\n\n'"$(run_of c 1500)"
  discord_answers POST 2222 '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600, "after": 1}'
  local before
  before=$(($(wc -l <"$TEAM_HOME/ledger.jsonl") + 1))
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/body.md" --attach "$IMAGES/one.png"
  # The part posted is named with its id in the reason; nothing goes to stdout.
  local reason="Discord is rate-limiting the bot (429) on POST channels/2222/messages: try again in 3600 s, past the job's deadline; 1 of 3 parts was posted: 1561000000000001001"
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post to T7's thread: $reason"
  assert_equal "$(discord_calls POST /messages$ | wc -l)" 2
  assert_equal "$(kinds_from "$before" | paste -sd ' ')" "effect-claimed effect-settled attachment-posted"
  assert_equal "$(logged effect-settled | jq -c '[.outcome, .detail]')" "$(jq -cn --arg reason "$reason" '["failed", $reason]')"
  assert_equal "$(logged attachment-posted | jq -r '.message.id + " " + .file')" "1561000000000001001 one.png"
  run_bin -0 team-log --check
}

@test "Discord rate-limiting past the job's deadline exits 75, the claim settled failed" {
  discord_answers POST 2222 '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600}'
  run_bin -75 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_contains "$stderr" "door-discord could not do the post to T7's thread: Discord is rate-limiting the bot (429)"
  assert_equal "$(logged effect-settled | jq -r .outcome)" failed
  assert_equal "$(logged attachment-posted)" ""
}

@test "a post the content scanner refuses sends nothing and claims nothing, its checks line last; a refusal on an open task is logged" {
  printf 'The key is %s, paste it in.\n' "$(secret_for github-token)" >"$BATS_TEST_TMPDIR/leak.md"
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/leak.md"
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets; refused at secrets:github-token."
  run_bin -1 --separate-stderr team post --coordinator --file "$BATS_TEST_TMPDIR/leak.md"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets; refused at secrets:github-token."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  # Neither T7 of the setup, which the ledger shows no open, nor a #coordinator post is logged.
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 3

  # A post on an open task is logged as one denied event, the scan's surface team-post.
  interview_task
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
TOML
  echo "{\"ts\":\"2026-10-01T10:00:05Z\",\"task\":\"T7\",\"event\":\"opened\",\"project\":\"shop\",\"branch\":\"feat/x\",\"base\":\"main\",\"base_sha\":\"abc1234\",\"worktree\":\"$BATS_TEST_TMPDIR/wt\"}" \
    >>"$TEAM_HOME/ledger.jsonl"
  printf 'Ask %s about it.\n' "$(secret_for slack-token)" >"$IMAGES/leak.md"
  AGENT_TEAM_ROLE=coordinator run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/leak.md"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets; refused at secrets:slack-token."
  assert_equal "$(logged denied | jq -c 'del(.role)')" \
    '{"task":"T7","event":"denied","what":"team-post","why":"content-scan refused at secrets:slack-token"}'

  # An image's name goes with the post as its file name, so it is scanned with the text.
  jq -n '{schema: "team-owner-details/1", details: [{id: "name", kind: "text", value: "Zed Quill"}]}' \
    >"$HOME/.config/agent-team/owner-details.json"
  png "$IMAGES/Zed Quill.png"
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/Zed Quill.png"
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner; refused at owner:name."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged effect-claimed)" ""
}

@test "a content scanner that fails in any way refuses the post, exit 1, and nothing is sent or claimed" {
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  # The copy's content-scan is a hard link to the run's shared copy, so it is removed, not written.
  rm -f "$CODE_CHECKOUT/bin/lib/content-scan"
  printf '#!/usr/bin/env bash\nexit 9\n' >"$CODE_CHECKOUT/bin/lib/content-scan"
  chmod +x "$CODE_CHECKOUT/bin/lib/content-scan"
  run_bin -1 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "bin/lib/content-scan exited 9 and said nothing"
  run_bin -1 --separate-stderr team post --coordinator --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged effect-claimed)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 3
}

@test "only the file's base name reaches Discord, whatever the path" {
  interview_task
  mkdir -p "$IMAGES/dir/sub"
  png "$IMAGES/dir/sub/shot.png"
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/dir/sub/shot.png"
  assert_equal "$(discord_calls POST /messages$ | jq -c .files)" '["shot.png"]'
  assert_equal "$(logged attachment-posted | jq -r .file)" shot.png
  if grep -qF "$IMAGES" "$DISCORD_STUB_DIR/calls.jsonl"; then
    echo "the path reached Discord" >&2
    return 1
  fi
}

@test "each image posted is one ledger line, with its thread, message and name, under the contract, in the settle's batch" {
  interview_task
  local i files=()
  for i in {1..11}; do
    png "$IMAGES/$i.png"
    files+=(--attach "$IMAGES/$i.png")
  done
  local before
  before=$(($(wc -l <"$TEAM_HOME/ledger.jsonl") + 1))
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md" "${files[@]}"
  assert_equal "${#lines[@]}" 2
  local first=${lines[0]} second=${lines[1]}
  assert_equal "$(discord_calls POST /messages$ | jq -c '[.path, (.files | length)]')" \
    $'["channels/5555/messages",10]\n["channels/5555/messages",1]'
  assert_equal "$(logged attachment-posted | jq -c 'select(.file == "1.png" or .file == "11.png")')" \
    '{"task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":{"door":"discord","id":"5555"},"message":{"door":"discord","id":"'"$first"'"},"file":"1.png"}
{"task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":{"door":"discord","id":"5555"},"message":{"door":"discord","id":"'"$second"'"},"file":"11.png"}'
  assert_equal "$(kinds_from "$before" | uniq -c | awk '{print $1, $2}' | paste -sd ' ')" \
    "1 effect-claimed 1 effect-settled 11 attachment-posted"
  # The settle and the images are one append: one timestamp.
  assert_equal "$(tail -n 12 "$TEAM_HOME/ledger.jsonl" | jq -r .ts | sort -u | wc -l)" 1
  run_bin -0 team-log --check

  # A post with no image logs no image.
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md"
  assert_equal "$(logged attachment-posted | wc -l)" 11
}

@test "--attach on the task's thread posts there with the image and logs it with conversation kind task" {
  interview_task
  png "$IMAGES/tickets.png"
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/q.md" --attach "$IMAGES/tickets.png"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$(discord_calls POST /messages$ | jq -c '[.path, .files]')" '["channels/2222/messages",["tickets.png"]]'
  assert_equal "$(logged attachment-posted)" \
    '{"task":"T7","event":"attachment-posted","conversation_kind":"task","conversation":{"door":"discord","id":"2222"},"message":{"door":"discord","id":"1561000000000001001"},"file":"tickets.png"}'
  run_bin -0 team-log --check
}

@test "an attachment over 20 MiB, empty, missing or with a control character in its name is refused before anything is sent" {
  interview_task
  png "$IMAGES/four.png" 4M
  png "$IMAGES/over.png" $((20 * 1024 * 1024 + 1))
  local bad=$IMAGES/$'two\nlines.png'
  png "$bad"
  : >"$IMAGES/empty.png"
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/four.png" --attach "$IMAGES/over.png"
  assert_equal "$stderr" "cannot attach $IMAGES/over.png: 20971521 bytes is over Discord's 20971520 on one file"
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$bad"
  assert_equal "$stderr" "cannot attach $bad: its name holds a control character"
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/empty.png"
  assert_equal "$stderr" "cannot attach $IMAGES/empty.png: it is empty"
  run_bin -1 --separate-stderr team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/none.png"
  assert_equal "$stderr" "no image to attach: $IMAGES/none.png"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged effect-claimed)" ""
}

@test "--retract deletes an image post of the interview thread, once, and logs it; the record of what left stays" {
  interview_task
  png "$IMAGES/one.png"
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/one.png"
  local id=$output
  run_bin -0 team post --interview T7 --retract "$id"
  assert_equal "$output" "retracted $id"
  assert_equal "$(discord_calls DELETE . | jq -r .path)" "channels/5555/messages/$id"
  assert_equal "$(logged attachment-retracted)" \
    "{\"task\":\"T7\",\"event\":\"attachment-retracted\",\"conversation_kind\":\"interview\",\"conversation\":{\"door\":\"discord\",\"id\":\"5555\"},\"message\":{\"door\":\"discord\",\"id\":\"$id\"}}"
  assert_equal "$(logged attachment-posted | wc -l)" 1
  run_bin -0 team-log --check

  run_bin -1 --separate-stderr team post --interview T7 --retract "$id"
  assert_equal "$stderr" "message $id of T7 is already retracted"
  assert_equal "$(discord_calls DELETE . | wc -l)" 1
}

@test "--retract goes to the interview thread that holds the post, not the task's latest" {
  interview_task
  png "$IMAGES/one.png"
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md" --attach "$IMAGES/one.png"
  local id=$output
  echo '{"ts":"2026-10-01T10:00:06Z","task":"T7","event":"interview-conversation","conversation":"7777"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team post --interview T7 --retract "$id"
  assert_equal "$output" "retracted $id"
  assert_equal "$(discord_calls DELETE . | jq -r .path)" "channels/5555/messages/$id"
  assert_equal "$(logged attachment-retracted | jq -r .conversation.id)" 5555
}

@test "--retract refuses any other id: a text post, an image of the task's thread, another task's image, an unknown one" {
  interview_task
  png "$IMAGES/tickets.png"
  run_bin -0 team post T7 --file "$BATS_TEST_TMPDIR/q.md" --attach "$IMAGES/tickets.png"
  local task_image=$output
  run_bin -0 team post --interview T7 --file "$IMAGES/q.md"
  local text_post=$output
  echo '{"ts":"2026-10-01T10:00:05Z","task":"T17","event":"attachment-posted","conversation_kind":"interview","conversation":"6666","message":"900","file":"one.png"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local id
  for id in "$task_image" "$text_post" 900 123; do
    run_bin -1 --separate-stderr team post --interview T7 --retract "$id"
    assert_equal "$stderr" "the ledger records no image post $id in T7's interview thread, so nothing was retracted"
  done
  assert_equal "$(discord_calls DELETE .)" ""
  assert_equal "$(logged attachment-retracted)" ""
}

@test "a retract the door refuses is settled failed, logs no retract and can be run again" {
  interview_task
  echo '{"ts":"2026-10-01T10:00:05Z","task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":"5555","message":"900","file":"one.png"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  # Discord shows message 900 as someone else's, so the door deletes nothing.
  jq -n '{id: "900", channel_id: "5555", author: {id: "42"}, attachments: [{id: "1", filename: "one.png"}]}' \
    >"$DISCORD_STUB_DIR/message-5555-900.json"
  run_bin -1 --separate-stderr team post --interview T7 --retract 900
  assert_contains "$stderr" "door-discord could not do the retract of message 900 in T7's interview thread"
  assert_equal "$(discord_calls DELETE .)" ""
  assert_equal "$(logged attachment-retracted)" ""
  assert_equal "$(logged effect-settled | jq -r '"\(.effect) \(.key) \(.outcome)"')" "attachment-retract retract-900 failed"

  jq -n '{id: "900", channel_id: "5555", author: {id: "1561000000000000002"}, attachments: [{id: "1", filename: "one.png"}]}' \
    >"$DISCORD_STUB_DIR/message-5555-900.json"
  run_bin -0 team post --interview T7 --retract 900
  assert_equal "$output" "retracted 900"
  assert_equal "$(logged attachment-retracted | wc -l)" 1
}

@test "a retract of a recorded image Discord no longer shows is logged as retracted, with nothing deleted" {
  interview_task
  echo '{"ts":"2026-10-01T10:00:05Z","task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":"5555","message":"900","file":"one.png"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team post --interview T7 --retract 900
  assert_equal "$output" "retracted 900"
  assert_equal "$(discord_calls DELETE .)" ""
  assert_equal "$(logged attachment-retracted | wc -l)" 1
  assert_equal "$(logged effect-settled | jq -r '"\(.effect) \(.key) \(.outcome)"')" "attachment-retract retract-900 done"
}

@test "with no door running, a post waits its deadline and exits 75, nothing logged but its claim and failed settle" {
  # The test's door starts only where discord_stub's base is set.
  unset TEAM_DISCORD_API
  local before
  before=$(($(wc -l <"$TEAM_HOME/ledger.jsonl") + 1))
  SECONDS=0
  run_bin -75 --separate-stderr team post T7 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord is not connected: the post to T7's thread was not done; nothing is logged"
  ((SECONDS >= 29))
  assert_equal "$(kinds_from "$before" | paste -sd ' ')" "effect-claimed effect-settled"
  assert_equal "$(logged effect-settled | jq -c '[.outcome, .detail]')" \
    '["failed","door-discord is not connected: the post to T7'\''s thread was not done; nothing is logged"]'
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
}

@test "--help prints the usage" {
  run_bin -0 team post --help
  assert_contains "$output" "team post [--coordinator] [--assistant] [--interview <TASK>] [--file <TEXT>]"
  run_bin -0 team post --help=full
  assert_contains "$output" "or the command's own wait for the answer, 245 s for a post, passes with none), the command sends the post again under its call id"
  assert_contains "$output" "A send begun within those 60 s waits out its own 245 s before the command gives up"
}
