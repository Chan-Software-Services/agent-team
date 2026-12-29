#!/usr/bin/env bats
# claude-assistant-read: the assistant's start of one read session per production question, on
# Daniel's own message in #assistant or a thread under it, at most an hour old and used once, with
# prod-read, vercel-read or both, in a directory of the team home holding the project's docs; each
# refusal in its order, with nothing started; and the answer it prints and the end that removes the
# session and deletes what it left, by its uuid, keeping only its inputs-only ops log.

load helpers/common
load helpers/signals
load helpers/approver

ASSISTANT=1570965039278596199
THREAD=1571000000000000001
OTHER=1562000000000000999

setup() {
  sandbox
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  primary=$(make_repo conventioner dev)
  origin=$BATS_TEST_TMPDIR/origin/conventioner.git
  mkdir -p "$primary/docs/implementation/data" "$primary/src"
  echo '# Operations' >"$primary/docs/OPERATIONS.md"
  echo 'export type Stall = {}' >"$primary/docs/implementation/data/stalls.md"
  echo '# Conventioner' >"$primary/CLAUDE.md"
  echo '# Agents' >"$primary/AGENTS.md"
  echo 'print(1)' >"$primary/src/app.py"
  git -C "${primary:?}" add -A
  git -C "${primary:?}" commit -q -m "docs: the operations doc"
  git -C "${primary:?}" push -q origin dev
  registry conventioner '"prod-read", "prod-write", "vercel-read", "prod-mongo"' agent-team '"browser"'
  hold_lease home-pc >/dev/null
  discord_stub
  stub_channels
  jq -n --arg id "$THREAD" --arg p "$ASSISTANT" '{id: $id, type: 11, parent_id: $p}' >"$DISCORD_STUB_DIR/channel-$THREAD.json"
  jq -n --arg id "$OTHER" '{id: $id, type: 11, parent_id: "1562486564871995482"}' >"$DISCORD_STUB_DIR/channel-$OTHER.json"
  stub_claude
  question=$HOME/.local/state/agent-team/assistant-files/question.md
  mkdir -p "${question%/*}"
  printf 'How many stalls are booked for the next convention?\n' >"$question"
  dir=$TEAM_HOME/.claude/worktrees/assistant-read
  state=$HOME/.local/state/agent-team
}

# registry <name> <toolkits> [<name> <toolkits>]...: a registry of each project, its primary
# checkout projects/<name>, base dev, its toolkits list the TOML items given.
registry() {
  : >"$TEAM_HOME/projects.toml"
  while (($#)); do
    cat >>"$TEAM_HOME/projects.toml" <<TOML
[$1]
repo = "owner/$1"
path = "projects/$1"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = [$2]
pool = { provider = "git", slots = ["slots/$1/1"] }

TOML
    shift 2
  done
}

# The bot token's reads of a channel, which claude-assistant-read still makes to hold a thread to
# #assistant (assistant_place in bin/lib/team.sh): GET channels/<c> answers the stub Discord's
# (discord_stub) channel-<c>.json, the file the door reads too, and anything else fails as curl -f
# does on a 404. Daniel's messages are read through team word read and the door, never by curl.
stub_channels() {
  stub_script curl <<'EOF'
url=${*: -1}
if [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json"
else
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
EOF
}

# says [--author <id>] [--ago <seconds>] <channel>: the link to a new message in <channel>, by <id>
# (757, Daniel, by default), sent <seconds> ago (60 by default), whose id holds that time as
# Discord's ids do; sets message to its id.
says() {
  local author=757 ago=60 n ms
  while [[ $1 == --* ]]; do
    case $1 in
      --author) author=$2 ;;
      --ago) ago=$2 ;;
    esac
    shift 2
  done
  n=$(($(cat "$DISCORD_STUB_DIR/count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$DISCORD_STUB_DIR/count"
  ms=$(($(date +%s%3N) - ago * 1000))
  message=$((((ms - 1420070400000) << 22) | n))
  jq -n --arg c "$1" --arg id "$message" --arg a "$author" \
    '{id: $id, channel_id: $c, content: "How many stalls?", author: {id: $a, username: "daniel"}}' \
    >"$DISCORD_STUB_DIR/message-$1-$message.json"
  link=https://discord.com/channels/1560000000000000000/$1/$message
}

# The stub claude: its session list is $STUB_FIXTURES/agents.json (an empty list without one), and
# the live list teamd reads to tell who runs team word read (claude agents --json) is empty;
# stop succeeds, and rm takes the session off the list, or fails while $STUB_FIXTURES/rm-fails
# exists; a launch prints a session id, or fails when $STUB_FIXTURES/claude-fails exists; each
# launch's working directory is a line of $STUB_CALLS/claude.cwd.
stub_claude() {
  stub_script claude <<'EOF'
if [[ $* == "agents --json --all" ]]; then
  cat "$STUB_FIXTURES/agents.json" 2>/dev/null || echo '[]'
  exit 0
fi
if [[ $* == "agents --json" ]]; then echo '[]'; exit 0; fi
case $1 in
  stop) exit 0 ;;
  rm)
    [[ ! -e $STUB_FIXTURES/rm-fails ]] || { echo "Error: the daemon did not answer" >&2; exit 1; }
    jq -c --arg id "$2" 'map(select(.id != $id))' "$STUB_FIXTURES/agents.json" >"$STUB_FIXTURES/agents.json.new"
    mv "$STUB_FIXTURES/agents.json.new" "$STUB_FIXTURES/agents.json"
    exit 0 ;;
esac
printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.cwd"
if [[ -e $STUB_FIXTURES/claude-fails ]]; then
  echo "Error: the daemon did not answer" >&2
  exit 1
fi
echo "Started background session 4f2a9c1e (assistant-read). Attach with: claude attach 4f2a9c1e"
EOF
}

# The claude calls that started a session, one JSON array each.
bg_calls() {
  stub_calls claude | jq -c 'select(.[0] == "--bg")'
}

# start [<run_bin option>...] -- <argument>...: claude-assistant-read start as the assistant.
start() {
  local opts=()
  while [[ $1 != -- ]]; do opts+=("$1") && shift; done
  shift
  AGENT_TEAM_ROLE=assistant run_bin "${opts[@]}" --separate-stderr claude-assistant-read start "$@"
}

# Nothing started and nothing written: no launch, no read directory, no generated settings or MCP
# config, no read log directory and no request line.
nothing_started() {
  assert_equal "$(bg_calls)" ""
  [[ ! -e $dir ]]
  [[ ! -e $state/assistant-read.settings.json && ! -e $state/assistant-read.mcp.json ]]
  [[ ! -e $state/assistant-read-requests ]]
  [[ ! -e $TEAM_HOME/assistant/prod-reads ]] || assert_equal "$(find "$TEAM_HOME/assistant/prod-reads" -mindepth 1)" ""
}

# refused <code> <stderr> <argument>...: start with those arguments exits <code>, printing nothing
# on stdout and <stderr> after the script's name, with nothing started.
refused() {
  local code=$1 why=$2
  shift 2
  start "-$code" -- "$@"
  assert_equal "$output" ""
  assert_equal "$stderr" "claude-assistant-read: $why"
  nothing_started
}

@test "--help prints the header: the three forms, who may run each, start's refusals in order, its files and the end's deletion" {
  run_bin -0 claude-assistant-read --help
  assert_contains "$output" "Usage: claude-assistant-read start --request <link> --toolkit <kit> [--toolkit <kit>]
         --file <question>"
  assert_contains "$output" "assistant-read.settings.json"
  assert_contains "$output" "roles/assistant-read.md"
  assert_contains "$output" "assistant-read-requests"
  assert_contains "$output" ".claude/worktrees/assistant-read"
  assert_contains "$output" "another read is starting"
  assert_contains "$output" "       claude-assistant-read answer"
  assert_contains "$output" "       claude-assistant-read end"
  assert_contains "$output" "no read session to end"
  assert_contains "$output" "ops-log.md"
  assert_contains "$output" "       claude-assistant-read start --load-check --request <link> --toolkit <kit> [--toolkit <kit>]
         --file <prompt>"
  assert_contains "$output" "       claude-assistant-read end --load-check"
  assert_contains "$output" ".claude/worktrees/T0-assistant-read"
  assert_contains "$output" "ops-requests"
}

@test "a start launches assistant-read in the read directory, with its settings, MCP config, role prompt and the question, and prints its id" {
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit prod-read --toolkit vercel-read --file "$question"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$stderr" "claude-assistant-read: assistant-read 4f2a9c1e started in $dir: Daniel approves one 1Password prompt per toolkit"
  prompt="Daniel asked a production question in #assistant $ASSISTANT, their message $message ($link). Answer it as your role says, then send \`assistant\` your READ DONE.

Their question, as the assistant relays it:

How many stalls are booked for the next convention?"
  assert_equal "$(bg_calls)" "$(jq -cn --arg code "$REPO_ROOT" --arg state "$state" --arg prompt "$prompt" \
    '["--bg", "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
      "--strict-mcp-config", "--mcp-config", "\($state)/assistant-read.mcp.json",
      "--plugin-dir", "\($code)/toolkits/prod-read", "--plugin-dir", "\($code)/toolkits/vercel-read",
      "--settings", "\($state)/assistant-read.settings.json",
      "--append-system-prompt-file", "\($code)/roles/assistant-read.md",
      "--permission-mode", "auto", "--name", "assistant-read", $prompt]')"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$dir"
  # The request is recorded once the launch printed its id.
  assert_equal "$(awk '{ print $1, $3 }' "$state/assistant-read-requests")" "$message 4f2a9c1e"
  [[ $(awk '{ print $2 }' "$state/assistant-read-requests") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "the settings name this checkout and the read's log directory, and each server of the MCP config runs as assistant-read" {
  says "$ASSISTANT"
  local tools=$HOME/.cache/agent-team/sessions/assistant-read/tools
  mkdir -p "$tools/node-compile-cache"
  start -0 -- --request "$link" --toolkit vercel-read --toolkit prod-read --file "$question"
  # A launch empties the tools' caches the one before it left.
  [[ ! -e $tools/node-compile-cache ]]
  logs=$TEAM_HOME/assistant/prod-reads/$message
  [[ -d $logs ]]
  assert_equal "$(jq -c . "$state/assistant-read.settings.json")" \
    "$(jq -c --arg code "$REPO_ROOT" --arg logs "$logs" --argjson tools "$(tool_env_of assistant-read)" \
      'walk(if type == "string" then gsub("@TEAM_CODE@"; $code) | gsub("@LOG_DIR@"; $logs) else . end) | .env += $tools' \
      "$REPO_ROOT/assistant-read.settings.json")"
  assert_equal "$(grep -cE '@(TEAM_CODE|LOG_DIR)@' "$state/assistant-read.settings.json" || true)" 0
  assert_equal "$(jq -c . "$state/assistant-read.mcp.json")" "$(jq -cn --arg code "$REPO_ROOT" '{mcpServers: {
    "vercel-read": {command: "node", args: ["\($code)/toolkits/vercel-read/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "assistant-read"}},
    "prod-read": {command: "node", args: ["\($code)/toolkits/prod-read/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "assistant-read"}}}}')"
  # One toolkit, one server and one plugin directory.
  rm -rf "${dir:?}" && rm -f "$state/assistant-read-requests"
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit vercel-read --file "$question"
  assert_equal "$(jq -c '.mcpServers | keys' "$state/assistant-read.mcp.json")" '["vercel-read"]'
  assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/vercel-read"]')"
}

@test "the read settings and role prompt hold the read session's shape" {
  file=$REPO_ROOT/assistant-read.settings.json
  assert_equal "$(jq -c '[.remoteControlAtStartup, .disableBundledSkills, .disableSkillShellExecution]' "$file")" '[false,true,true]'
  assert_equal "$(jq -c '.enabledPlugins | to_entries | map(select(.value == false) | .key) | sort' "$file")" \
    '["cc-plugin-easel@builtin","cc-plugin-plugin-authoring@builtin","discord@claude-plugins-official","mongodb-atlas@claude-plugins-official"]'
  assert_equal "$(jq -c .permissions.allow "$file")" '["mcp__prod-read__*","mcp__vercel-read__*","Edit(./.scratch/answer.md)"]'
  assert_equal "$(jq -c .permissions.deny "$file")" '["Bash","WebFetch","WebSearch","Agent","NotebookEdit","Read(//proc/**)","Read(**/.env*)"]'
  assert_equal "$(jq -c .env "$file")" '{"MCP_TIMEOUT":"120000","AGENT_TEAM_ROLE":"assistant-read"}'
  assert_equal "$(jq -c '[.hooks | to_entries[] | .key as $event | .value[]
      | {event: $event, matcher, hooks: [.hooks[] | [.command] + .args | join(" ")]}]' "$file")" \
    '[{"event":"PreToolUse","matcher":"Edit|Write|MultiEdit|NotebookEdit","hooks":["@TEAM_CODE@/bin/hooks/scratch-only-edits .scratch/answer.md"]},{"event":"PreToolUse","matcher":"^mcp__.*(prod-read|vercel-read).*__","hooks":["@TEAM_CODE@/bin/hooks/ops-log @LOG_DIR@"]},{"event":"PostToolUse","matcher":"^mcp__.*(prod-read|vercel-read).*__","hooks":["@TEAM_CODE@/bin/hooks/ops-log @LOG_DIR@"]},{"event":"PostToolUseFailure","matcher":"^mcp__.*(prod-read|vercel-read).*__","hooks":["@TEAM_CODE@/bin/hooks/ops-log @LOG_DIR@"]}]'
  # No production write, backup or other toolkit reaches it.
  assert_equal "$(grep -cE 'prod-write|prod-mongo' "$file" || true)" 0
  role=$REPO_ROOT/roles/assistant-read.md
  assert_contains "$(cat "$role")" "READ DONE <answer>"
  assert_contains "$(cat "$role")" "docs/OPERATIONS.md"
  assert_contains "$(cat "$role")" "querying-production-data"
  assert_contains "$(cat "$role")" "reading-vercel-deployments"
  assert_contains "$(cat "$role")" "T0-assistant-read"
}

@test "the read directory holds the base's docs, CLAUDE.md and AGENTS.md alone, fetched first, and the checkout gains no worktree" {
  # A docs change merged on another machine, which only the fetch brings.
  push_to_dev "$origin" docs/new.md >/dev/null
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$(cd "$dir" && find . -mindepth 1 | LC_ALL=C sort)" "./.scratch
./AGENTS.md
./CLAUDE.md
./docs
./docs/OPERATIONS.md
./docs/implementation
./docs/implementation/data
./docs/implementation/data/stalls.md
./docs/new.md"
  assert_equal "$(cat "$dir/docs/OPERATIONS.md")" "# Operations"
  assert_equal "$(git -C "${primary:?}" worktree list --porcelain | grep -c '^worktree ')" 1
  assert_equal "$(git -C "${primary:?}" status --porcelain)" ""
}

@test "a fetch that fails warns and exports the base as last fetched; a base never fetched refuses" {
  push_to_dev "$origin" docs/new.md >/dev/null
  # An origin whose URL holds a credential, which git's line names and the warning must not.
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone//x-access-token:t0ken@host/repo.git"
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$stderr" "claude-assistant-read: could not fetch origin/dev ("
  assert_contains "$stderr" "does not appear to be a git repository); the read's docs are as last fetched"
  [[ $stderr != *t0ken* && $stderr != *x-access-token* ]] || { echo "the warning names the credential: $stderr" >&2; return 1; }
  assert_equal "${lines[0]}" 4f2a9c1e
  [[ -f $dir/docs/OPERATIONS.md && ! -e $dir/docs/new.md ]]
  # A base the checkout never fetched.
  rm -rf "${dir:?}"
  git -C "${primary:?}" update-ref -d refs/remotes/origin/dev
  says "$ASSISTANT"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$stderr" "claude-assistant-read: conventioner's base origin/dev cannot be read in its primary checkout $primary, so the read has no docs"
  assert_equal "$(bg_calls | wc -l)" 1
  [[ ! -e $dir ]]
}

@test "a message in a thread under #assistant starts a read there" {
  says "$THREAD"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$(bg_calls | jq -r '.[-1]')" "Daniel asked a production question in the #assistant thread $THREAD, their message $message ($link)."
}

@test "a malformed command line is refused with exit 2, nothing started" {
  says "$ASSISTANT"
  for args in "" "start" "answer now" "end now" "begin --request $link --toolkit prod-read --file $question" \
    "start --toolkit prod-read --file $question" \
    "start --request $link --file $question" \
    "start --request $link --toolkit prod-read" \
    "start --request $link --request $link --toolkit prod-read --file $question" \
    "start --request $link --toolkit prod-read --file $question --file $question" \
    "start --request $link --toolkit prod-read --file $question --model opus" \
    "start --load-check --load-check --request $link --toolkit prod-read --file $question" \
    "end --load-check now" "end now --load-check" "answer --load-check" \
    "start --request $link --toolkit --file $question" \
    "start --request $link --toolkit prod-read --file"; do
    # shellcheck disable=SC2086 # each case is its words
    AGENT_TEAM_ROLE=assistant run_bin -2 --separate-stderr claude-assistant-read $args
    assert_equal "$args: $output" "$args: "
    assert_contains "$stderr" "usage: claude-assistant-read start --request <link> --toolkit <kit> [--toolkit <kit>] --file <question>"
  done
  nothing_started
}

@test "a toolkit but prod-read and vercel-read, or one given twice, is refused" {
  says "$ASSISTANT"
  for kit in prod-write prod-mongo; do
    refused 1 "the assistant reads production only through prod-read and vercel-read; $kit is the ops role's" \
      --request "$link" --toolkit prod-read --toolkit "$kit" --file "$question"
  done
  refused 1 "the assistant reads production only through prod-read and vercel-read; browser is neither" \
    --request "$link" --toolkit prod-read --toolkit browser --file "$question"
  refused 1 "the assistant reads production only through prod-read and vercel-read, each once; prod-read is given twice" \
    --request "$link" --toolkit prod-read --toolkit prod-read --file "$question"
}

@test "a fenced machine starts no read" {
  says "$ASSISTANT"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$stderr" "a fenced machine starts no production read"
  nothing_started
}

@test "a start while another holds the lock exits 75" {
  says "$ASSISTANT"
  exec {held}>"$state/assistant-read.lock"
  flock -n "$held"
  refused 75 "another read is starting" --request "$link" --toolkit prod-read --file "$question"
  exec {held}>&-
}

@test "a read session still listed in any state, or its directory left, refuses a new start" {
  says "$ASSISTANT"
  for st in working idle "done" stopped; do
    jq -cn --arg s "$st" '[{id: "9a8b7c6d", name: "assistant-read", state: $s, sessionId: "9a8b7c6d-1111-4222-8333-944455556666"}]' >"$STUB_FIXTURES/agents.json"
    refused 1 "a read session is still there (9a8b7c6d $st): relay its answer and run claude-assistant-read end first" \
      --request "$link" --toolkit prod-read --file "$question"
  done
  rm "$STUB_FIXTURES/agents.json"
  mkdir -p "$dir/.scratch"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$stderr" "claude-assistant-read: a read session is still there (its directory $dir): relay its answer and run claude-assistant-read end first"
  assert_equal "$(bg_calls)" ""
  [[ -d $dir/.scratch ]]
  rm -rf "${dir:?}"
  echo 'not json' >"$STUB_FIXTURES/agents.json"
  refused 1 "cannot read the session list (claude agents --json --all)" --request "$link" --toolkit prod-read --file "$question"
}

@test "a request that is no Discord message link is refused" {
  refused 1 "--request must link Daniel's Discord message, https://discord.com/channels/<guild>/<channel>/<message>, got 'https://example.com/1/2/3'" \
    --request https://example.com/1/2/3 --toolkit prod-read --file "$question"
}

@test "a message outside #assistant and its threads, or in a channel Discord does not answer for, is refused" {
  says "$OTHER"
  refused 1 "channel $OTHER is neither #assistant ($ASSISTANT) nor a thread under it, so Daniel's word there is not for the assistant" \
    --request "$link" --toolkit prod-read --file "$question"
  says 1562486564871995482
  refused 1 "channel 1562486564871995482 cannot be read from Discord, so it is not known to be under #assistant ($ASSISTANT): curl: (22) The requested URL returned error: 404" \
    --request "$link" --toolkit prod-read --file "$question"
}

@test "a start whose toolkits would ask team-op-approve is refused where nothing answers, naming what Daniel runs, with their message unused" {
  says "$ASSISTANT"
  local place=$TEAM_SYSTEM_ROOT/run/agent-team-op
  local run_it="Daniel runs, in their own account and outside tmux, eval \$(op signin) and then ~/.local/bin/team-op-approve"

  # A desktop host asks only where the place is, since the servers then use it.
  mkdir -p "$place"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$stderr" "claude-assistant-read: nothing answers at $place/approve.sock ("
  assert_contains "$stderr" "): $run_it"
  nothing_started

  # A headless host asks with the place or without it.
  rmdir "$place"
  stub_command uname
  stub_reply uname Linux
  stub_reply systemctl multi-user.target
  refused 1 "nothing answers at $place/approve.sock (there is no directory $place): $run_it" \
    --request "$link" --toolkit prod-read --file "$question"
}

@test "a start on a headless host goes on where something answers at the place" {
  [[ $(uname -s) == Linux ]] || skip "a socket under a test's directory is over macOS's path limit"
  says "$ASSISTANT"
  stub_reply systemctl multi-user.target
  listen_at_the_approvers_place
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$output" 4f2a9c1e
  end_approvers_listener
}

@test "a message more than an hour old is refused" {
  says --ago 3700 "$ASSISTANT"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_contains "$stderr" "claude-assistant-read: Discord message $message was sent at "
  assert_contains "$stderr" ", more than 60 minutes before this launch, the limit for a read: ask Daniel for a new message"
  nothing_started
}

@test "a message that started a read already is refused, naming that read" {
  says "$ASSISTANT"
  mkdir -p "$state"
  echo "$message 2026-11-24T10:00:00Z 1a2b3c4d" >"$state/assistant-read-requests"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$stderr" "claude-assistant-read: Discord message $message started a read already at 2026-11-24T10:00:00Z (1a2b3c4d): each read needs a new message of Daniel's"
  assert_equal "$(bg_calls)" ""
  [[ ! -e $dir ]]
  assert_equal "$(cat "$state/assistant-read-requests")" "$message 2026-11-24T10:00:00Z 1a2b3c4d"
}

@test "a message that is not Daniel's, or that Discord does not have, is refused" {
  says --author 999 "$ASSISTANT"
  refused 1 "message $message is not Daniel's: its author is daniel (999)" \
    --request "$link" --toolkit prod-read --file "$question"
  says "$ASSISTANT"
  rm "$DISCORD_STUB_DIR/message-$ASSISTANT-$message.json"
  refused 1 "message $message is not in #assistant or a conversation under it" \
    --request "$link" --toolkit prod-read --file "$question"
}

@test "a question file that is missing, empty, too long, not text or holding a public address is refused" {
  says "$ASSISTANT"
  refused 1 "the question file $question.gone is missing" --request "$link" --toolkit prod-read --file "$question.gone"
  : >"$question"
  refused 1 "the question file $question is empty" --request "$link" --toolkit prod-read --file "$question"
  head -c 4001 /dev/zero | tr '\0' a >"$question"
  refused 1 "the question file $question is 4001 bytes, over the 4000 a question may be" --request "$link" --toolkit prod-read --file "$question"
  printf 'How many\001 stalls?\n' >"$question"
  refused 1 "the question file $question is not text" --request "$link" --toolkit prod-read --file "$question"
  printf 'How many \xff stalls?\n' >"$question"
  refused 1 "the question file $question is not text" --request "$link" --toolkit prod-read --file "$question"
  provider=gmail.com
  printf 'Which stalls has someone@%s booked?\n' "$provider" >"$question"
  refused 1 "the question file $question holds 1 email address at a public provider: a read's question holds no personal detail" \
    --request "$link" --toolkit prod-read --file "$question"
  # A question of exactly 4,000 bytes passes.
  head -c 4000 /dev/zero | tr '\0' a >"$question"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
}

@test "toolkits that no one project lists, or that two list, are refused" {
  says "$ASSISTANT"
  registry conventioner '"prod-read"' agent-team '"browser"'
  refused 1 "no one project lists prod-read and vercel-read in its toolkits" \
    --request "$link" --toolkit prod-read --toolkit vercel-read --file "$question"
  registry conventioner '"prod-read"' agent-team '"prod-read"'
  refused 1 "no one project lists prod-read in its toolkits" --request "$link" --toolkit prod-read --file "$question"
}

@test "a launch that fails leaves no directory, settings, MCP config or request line, and a rerun on the message passes" {
  says "$ASSISTANT"
  touch "$STUB_FIXTURES/claude-fails"
  start -1 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$(bg_calls | wc -l)" 1
  [[ ! -e $dir && ! -e $state/assistant-read.settings.json && ! -e $state/assistant-read.mcp.json ]]
  [[ ! -e $state/assistant-read-requests ]]
  [[ ! -e $TEAM_HOME/assistant/prod-reads/$message ]]
  rm "$STUB_FIXTURES/claude-fails"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$output" 4f2a9c1e
}

@test "a TERM, HUP or INT in the middle of the launch leaves no directory, settings, MCP config, request line or temporary file" {
  says "$ASSISTANT"
  {
    echo 'if [[ $* == "agents --json --all" || $* == "agents --json" ]]; then echo "[]"; exit 0; fi'
    stalled "$BATS_TEST_TMPDIR/launching"
    echo 'echo "Started background session 4f2a9c1e (assistant-read)."'
  } | stub_script claude
  for sig in TERM:143 HUP:129 INT:130; do
    rm -f "$BATS_TEST_TMPDIR/launching"
    AGENT_TEAM_ROLE=assistant signalled "${sig%:*}" "$BATS_TEST_TMPDIR/launching" \
      "$REPO_ROOT/bin/claude-assistant-read" start --request "$link" --toolkit prod-read --file "$question"
    assert_equal "$status:$(leftovers)" "${sig#*:}:"
    [[ ! -e $dir && ! -e $state/assistant-read.settings.json && ! -e $state/assistant-read.mcp.json ]]
    [[ ! -e $state/assistant-read-requests ]]
  done
}

@test "only the assistant starts a read: every other role, the coordinator and a session with no role are refused" {
  says "$ASSISTANT"
  for role in planner builder reviewer ops assistant-read; do
    AGENT_TEAM_ROLE=$role run_bin -1 --separate-stderr claude-assistant-read start --request "$link" --toolkit prod-read --file "$question"
    assert_equal "$role: $stderr" "$role: claude-assistant-read: claude-assistant-read is the assistant's: a $role session starts no production read"
    # Every form, a malformed one too.
    for form in answer end "end now"; do
      # shellcheck disable=SC2086 # each form is its words
      AGENT_TEAM_ROLE=$role run_bin -1 --separate-stderr claude-assistant-read $form
      assert_equal "$role $form: $stderr" "$role $form: claude-assistant-read: claude-assistant-read is the assistant's: a $role session starts no production read"
    done
  done
  AGENT_TEAM_ROLE=coordinator run_bin -1 --separate-stderr claude-assistant-read start --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$stderr" "claude-assistant-read: claude-assistant-read start is the assistant's: a coordinator session starts no production read"
  AGENT_TEAM_ROLE='' run_bin -1 --separate-stderr claude-assistant-read start --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$stderr" "claude-assistant-read: claude-assistant-read start is the assistant's: a session with no role starts no production read"
  nothing_started
}

# native_cache: Claude Code's cache root on the OS the tests run on, XDG_CACHE_HOME unset, as the
# library reads it: Library/Caches on macOS, ~/.cache elsewhere.
native_cache() {
  if [[ $(uname -s) == Darwin ]]; then
    echo "$HOME/Library/Caches/claude-cli-nodejs"
  else
    echo "$HOME/.cache/claude-cli-nodejs"
  fi
}

# read_left: a read started on a new message of Daniel's in #assistant, its session listed as done
# in the read directory with its answer written, and what Claude Code left of it on this machine:
# its transcript and <uuid>/ directory, an MCP log naming its uuid, its session directory and its
# file checkpoints, beside another session's. Sets uuid, logs (its log directory, holding its ops
# log), left (each path of the session's) and kept (each path of another's).
read_left() {
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  uuid=4f2a9c1e-1111-4222-8333-944455556666
  logs=$TEAM_HOME/assistant/prod-reads/$message
  echo '- prod-read find stalls {"filter": {"_id": "<masked>"}}' >"$logs/ops-log.md"
  echo "42 stalls are booked." >"$dir/.scratch/answer.md"
  jq -cn --arg uuid "$uuid" --arg cwd "$dir" \
    '[{id: "4f2a9c1e", sessionId: $uuid, name: "assistant-read", state: "done", cwd: $cwd},
      {id: "aaaaaaaa", sessionId: "aaaaaaaa-1111-4222-8333-944455556666", name: "T5-builder", state: "working"}]' \
    >"$STUB_FIXTURES/agents.json"
  local slug=$HOME/.claude/projects/-team-home-.claude-worktrees-assistant-read cache
  cache=$(native_cache)/-team-home-.claude-worktrees-assistant-read/mcp-logs-prod-read
  mkdir -p "$slug/$uuid/tool-results" "$cache" "$HOME/.claude/session-env/$uuid" "$HOME/.claude/file-history/$uuid"
  echo '{}' >"$slug/$uuid.jsonl"
  echo "42 stalls" >"$slug/$uuid/tool-results/r.txt"
  printf '{"debug":"Tool returned 42 documents","sessionId":"%s"}\n' "$uuid" >"$cache/2026-11-24T10-00-00-000Z.jsonl"
  echo env >"$HOME/.claude/session-env/$uuid/hook-1.sh"
  echo "42 stalls are booked." >"$HOME/.claude/file-history/$uuid/3f1c2a9b8e7d6c5a@v1"
  left=("$slug/$uuid.jsonl" "$slug/$uuid" "$cache/2026-11-24T10-00-00-000Z.jsonl"
    "$HOME/.claude/session-env/$uuid" "$HOME/.claude/file-history/$uuid")
  kept=("$slug/aaaaaaaa-1111-4222-8333-944455556666.jsonl" "$cache/2026-11-24T09-00-00-000Z.jsonl"
    "$HOME/.claude/session-env/aaaaaaaa-1111-4222-8333-944455556666")
  echo '{}' >"${kept[0]}"
  printf '{"debug":"asked about %s","sessionId":"aaaaaaaa-1111-4222-8333-944455556666"}\n' "$uuid" >"${kept[1]}"
  mkdir -p "${kept[2]}"
}

# The claude calls that stopped or removed a session, one JSON array each.
end_calls() {
  stub_calls claude | jq -c 'select(.[0] == "stop" or .[0] == "rm")'
}

@test "end stops and removes the read session, deletes what it left and the read directory, printing each path, and keeps its ops log" {
  read_left
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr claude-assistant-read end
  local path
  for path in "${left[@]}" "$dir" "$state/assistant-read.settings.json" "$state/assistant-read.mcp.json"; do
    assert_contains "$output"$'\n' "deleted $path"$'\n'
    [[ ! -e $path ]] || { echo "still there: $path" >&2; return 1; }
  done
  for path in "${kept[@]}"; do
    [[ -e $path ]] || { echo "deleted: $path" >&2; return 1; }
  done
  assert_equal "${output##*$'\n'}" "ended assistant-read (4f2a9c1e)"
  assert_equal "$stderr" ""
  assert_equal "$(end_calls)" "$(printf '%s\n' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
  # The inputs-only record stays for the next checkpoint to commit.
  assert_equal "$(cat "$logs/ops-log.md")" '- prod-read find stalls {"filter": {"_id": "<masked>"}}'
  [[ -f $state/assistant-read-requests ]]
}

@test "end with the read directory and no session removes the directory, and with neither refuses" {
  read_left
  echo '[]' >"$STUB_FIXTURES/agents.json"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr claude-assistant-read end
  assert_equal "$output" "deleted $dir
deleted $state/assistant-read.settings.json
deleted $state/assistant-read.mcp.json
ended assistant-read (no session listed)"
  [[ ! -e $dir && ! -e $state/assistant-read.settings.json && ! -e $state/assistant-read.mcp.json ]]
  assert_equal "$(end_calls)" ""
  # What Claude Code left is found only by a listed session's uuid, so none of it is touched.
  local path
  for path in "${left[@]}"; do [[ -e $path ]]; done
  # Nothing left to end.
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read end
  assert_equal "$output" ""
  assert_equal "$stderr" "claude-assistant-read: no read session to end"
  # A session list that cannot be read is refused, nothing deleted.
  mkdir -p "$dir/.scratch"
  echo 'not json' >"$STUB_FIXTURES/agents.json"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read end
  assert_equal "$stderr" "claude-assistant-read: cannot read the session list (claude agents --json --all)"
  [[ -d $dir/.scratch ]]
}

@test "a claude rm that fails deletes nothing more, keeps the read directory and fails, and a rerun ends it" {
  read_left
  touch "$STUB_FIXTURES/rm-fails"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read end
  assert_equal "$output" ""
  # claude's own reason, then the refusal.
  assert_equal "$stderr" "Error: the daemon did not answer
claude-assistant-read: claude rm 4f2a9c1e failed; its transcript is kept"
  local path
  for path in "${left[@]}" "$dir/.scratch/answer.md" "$state/assistant-read.settings.json" "$state/assistant-read.mcp.json"; do
    [[ -e $path ]] || { echo "deleted: $path" >&2; return 1; }
  done
  rm "$STUB_FIXTURES/rm-fails"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr claude-assistant-read end
  assert_equal "${output##*$'\n'}" "ended assistant-read (4f2a9c1e)"
  for path in "${left[@]}" "$dir"; do [[ ! -e $path ]]; done
}

@test "an MCP log end cannot read is named and kept, the rest deleted, and the end fails" {
  [[ $EUID -ne 0 ]] || skip "root reads every file"
  read_left
  local locked=${left[2]%/*}/locked.jsonl
  printf '{"sessionId":"%s"}\n' "$uuid" >"$locked"
  chmod 000 "$locked"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read end
  chmod 600 "$locked"
  [[ -f $locked ]]
  local path
  for path in "${left[@]}" "$dir" "$state/assistant-read.settings.json" "$state/assistant-read.mcp.json"; do
    [[ ! -e $path ]] || { echo "still there: $path" >&2; return 1; }
  done
  assert_equal "${output##*$'\n'}" "ended assistant-read (4f2a9c1e)"
  assert_contains "$stderr" "$locked"
  assert_contains "$stderr" "claude-assistant-read: an MCP log above could not be read and is kept; delete it by hand if it is the session's"
}

@test "answer prints the answer file as written, and refuses while there is none" {
  read_left
  printf '42 stalls are booked.\n\n  Ids: 6541a2b3c4d5e6f708192a3b\n\n' >"$dir/.scratch/answer.md"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr claude-assistant-read answer
  assert_equal "$output" "$(cat "$dir/.scratch/answer.md")"
  AGENT_TEAM_ROLE=assistant "$REPO_ROOT/bin/claude-assistant-read" answer >"$BATS_TEST_TMPDIR/printed"
  cmp "$BATS_TEST_TMPDIR/printed" "$dir/.scratch/answer.md"
  rm "$dir/.scratch/answer.md"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read answer
  assert_equal "$output" ""
  assert_equal "$stderr" "claude-assistant-read: no answer yet: $dir/.scratch/answer.md is not written"
  # No read directory at all.
  rm -rf "${dir:?}"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read answer
  assert_contains "$stderr" "claude-assistant-read: no answer yet"
}

@test "the coordinator and a session with no role may read the answer and end the read" {
  for role in coordinator ''; do
    read_left
    AGENT_TEAM_ROLE=$role run_bin -0 --separate-stderr claude-assistant-read answer
    assert_equal "$output" "42 stalls are booked."
    AGENT_TEAM_ROLE=$role run_bin -0 --separate-stderr claude-assistant-read end
    assert_equal "${output##*$'\n'}" "ended assistant-read (4f2a9c1e)"
    [[ ! -e $dir ]]
  done
}

@test "after end, a start on a new message of Daniel's passes the read-still-there check" {
  read_left
  AGENT_TEAM_ROLE=assistant run_bin -0 claude-assistant-read end
  says "$ASSISTANT"
  start -0 -- --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(bg_calls | wc -l)" 2
  [[ -d $dir/.scratch ]]
}

# The load check's forms: start --load-check, as the coordinator or a session with no role, on
# Daniel's message in #coordinator, with the prompt file's text as the whole prompt; end
# --load-check.
COORDINATOR=1562486564871995482

# check_start [<run_bin option>...] -- <argument>...: claude-assistant-read start --load-check as
# the coordinator.
check_start() {
  local opts=()
  while [[ $1 != -- ]]; do opts+=("$1") && shift; done
  shift
  AGENT_TEAM_ROLE=coordinator run_bin "${opts[@]}" --separate-stderr claude-assistant-read start --load-check "$@"
}

# check_prompt: the load check's prompt file, prompt, and its session's directory, check_dir
check_prompt() {
  check_dir=$TEAM_HOME/.claude/worktrees/T0-assistant-read
  prompt=$BATS_TEST_TMPDIR/load-check-prompt.md
  printf 'This is an automated load check of the assistant'\''s read session on task T0.\n1. Wait for prod-read.\n' >"$prompt"
}

@test "the load check's start launches T0-assistant-read in its own directory on Daniel's message in #coordinator, its prompt the file's text, logging to tasks/T0" {
  check_prompt
  says "$COORDINATOR"
  check_start -0 -- --request "$link" --toolkit prod-read --toolkit vercel-read --file "$prompt"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$stderr" "claude-assistant-read: T0-assistant-read 4f2a9c1e started in $check_dir: Daniel approves one 1Password prompt per toolkit"
  assert_equal "$(bg_calls)" "$(jq -cn --arg code "$REPO_ROOT" --arg state "$state" --arg prompt "$(cat "$prompt")" \
    '["--bg", "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
      "--strict-mcp-config", "--mcp-config", "\($state)/T0-assistant-read.mcp.json",
      "--plugin-dir", "\($code)/toolkits/prod-read", "--plugin-dir", "\($code)/toolkits/vercel-read",
      "--settings", "\($state)/T0-assistant-read.settings.json",
      "--append-system-prompt-file", "\($code)/roles/assistant-read.md",
      "--permission-mode", "auto", "--name", "T0-assistant-read", $prompt]')"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$check_dir"
  [[ -f $check_dir/docs/OPERATIONS.md && -d $check_dir/.scratch ]]
  # Its hooks log to T0's directory, beside T0's ops launches, and its servers run as
  # assistant-read.
  assert_equal "$(jq -r '.hooks.PostToolUse[].hooks[].args[]' "$state/T0-assistant-read.settings.json" | grep -c "^$TEAM_HOME/tasks/T0$")" 1
  assert_equal "$(jq -c '[.mcpServers[].env.AGENT_TEAM_ROLE] | unique' "$state/T0-assistant-read.mcp.json")" '["assistant-read"]'
  # The request is recorded beside T0's ops launches, and the read's own files are left alone.
  assert_equal "$(awk '{ print $1, $3 }' "$state/ops-requests")" "$message 4f2a9c1e"
  [[ ! -e $state/assistant-read-requests && ! -e $dir && ! -e $state/assistant-read.settings.json ]]
  [[ ! -e $TEAM_HOME/assistant/prod-reads ]]
  # A session with no role, Daniel's shell, may run it too, on a new message.
  rm -rf "${check_dir:?}"
  says "$COORDINATOR"
  AGENT_TEAM_ROLE='' run_bin -0 --separate-stderr claude-assistant-read start --load-check --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$output" 4f2a9c1e
}

@test "a start whose stderr is a pipe nobody reads any more still exits 0 with its id and its request line, the load check's too" {
  local fifo=$BATS_TEST_TMPDIR/stderr.fifo
  mkfifo "$fifo"
  guard_sandbox
  # The session runs once claude --bg has returned, so the line the launcher says on stderr after
  # the id must not end it: its caller, the load check among them, takes a failed start as no
  # session, and would leave this one running.
  says "$ASSISTANT"
  AGENT_TEAM_ROLE=assistant run -0 "$(unread_stderr)" "$fifo" - "$REPO_ROOT/bin/claude-assistant-read" \
    start --request "$link" --toolkit prod-read --file "$question"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(awk '{ print $1, $3 }' "$state/assistant-read-requests")" "$message 4f2a9c1e"
  [[ -d $dir ]]

  check_prompt
  says "$COORDINATOR"
  AGENT_TEAM_ROLE=coordinator run -0 "$(unread_stderr)" "$fifo" - "$REPO_ROOT/bin/claude-assistant-read" \
    start --load-check --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(awk '{ print $1, $3 }' "$state/ops-requests")" "$message 4f2a9c1e"
  [[ -d $check_dir ]]
}

@test "the load check's start needs Daniel's message in #coordinator, at most an hour old and used by no ops launch or load check" {
  check_prompt
  says "$ASSISTANT"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: the load check's request links a message in channel $ASSISTANT, not #coordinator ($COORDINATOR): the read session's load check runs on Daniel's message there"
  says --ago 3700 "$COORDINATOR"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_contains "$stderr" ", more than 60 minutes before this launch, the limit for a load check's request: ask Daniel for a new message"
  says --author 999 "$COORDINATOR"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: message $message is not Daniel's: its author is daniel (999)"
  # A message an ops launch of T0's or of a task's used.
  says "$COORDINATOR"
  echo "$message 2026-11-24T10:00:00Z 5b3c0d2f" >"$state/ops-requests"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: Discord message $message asked for T0's launch 5b3c0d2f at 2026-11-24T10:00:00Z (~/.local/state/agent-team/ops-requests) already: each load check needs a new message of Daniel's"
  says "$COORDINATOR"
  jq -cn --arg m "$message" '{ts: "2026-11-24T11:00:00Z", task: "T9", event: "launch", role: "ops", session: "7a7a7a7a", message: $m}' \
    >>"$TEAM_HOME/ledger.jsonl"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: Discord message $message asked for T9's ops launch 7a7a7a7a at 2026-11-24T11:00:00Z already: each load check needs a new message of Daniel's"
  # A launch in the new names (version 2's) holds its message as a door reference.
  says "$COORDINATOR"
  jq -cn --arg m "$message" '{ts: "2026-11-24T12:00:00Z", task: "T8", event: "launch", role: "ops", session: "6b6b6b6b", message: {door: "discord", id: $m}}' \
    >>"$TEAM_HOME/ledger.jsonl"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: Discord message $message asked for T8's ops launch 6b6b6b6b at 2026-11-24T12:00:00Z already: each load check needs a new message of Daniel's"
  assert_equal "$(bg_calls)" ""
  [[ ! -e $check_dir && ! -e $state/T0-assistant-read.settings.json && ! -e $state/T0-assistant-read.mcp.json ]]
  # Once launched, its message is used.
  says "$COORDINATOR"
  check_start -0 -- --request "$link" --toolkit prod-read --file "$prompt"
  rm -rf "${check_dir:?}"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_contains "$stderr" "claude-assistant-read: Discord message $message asked for T0's launch 4f2a9c1e at "
}

@test "the load check's start is refused while its own session or directory is there, and leaves a read of the assistant's alone" {
  check_prompt
  says "$COORDINATOR"
  jq -cn '[{id: "9a8b7c6d", name: "T0-assistant-read", state: "idle", sessionId: "9a8b7c6d-1111-4222-8333-944455556666"}]' >"$STUB_FIXTURES/agents.json"
  check_start -1 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: a read session is still there (9a8b7c6d idle): relay its answer and run claude-assistant-read end --load-check first"
  # The assistant's own read is another session in another directory.
  jq -cn '[{id: "9a8b7c6d", name: "assistant-read", state: "working", sessionId: "9a8b7c6d-1111-4222-8333-944455556666"}]' >"$STUB_FIXTURES/agents.json"
  mkdir -p "$dir/.scratch"
  check_start -0 -- --request "$link" --toolkit prod-read --file "$prompt"
  [[ -d $dir/.scratch && -d $check_dir/.scratch ]]
  # Held by its own lock, not the read's.
  rm -rf "${check_dir:?}"
  says "$COORDINATOR"
  exec {held}>"$state/assistant-read.lock"
  flock -n "$held"
  check_start -0 -- --request "$link" --toolkit prod-read --file "$prompt"
  exec {held}>&-
  rm -rf "${check_dir:?}"
  says "$COORDINATOR"
  exec {held}>"$state/T0-assistant-read.lock"
  flock -n "$held"
  check_start -75 -- --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: another read is starting"
  exec {held}>&-
}

@test "the load check's forms are refused to the assistant and to every worker role" {
  check_prompt
  says "$COORDINATOR"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read start --load-check --request "$link" --toolkit prod-read --file "$prompt"
  assert_equal "$stderr" "claude-assistant-read: claude-assistant-read --load-check is the coordinator's load check: an assistant session runs none"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr claude-assistant-read end --load-check
  assert_equal "$stderr" "claude-assistant-read: claude-assistant-read --load-check is the coordinator's load check: an assistant session runs none"
  for role in planner builder reviewer ops assistant-read; do
    AGENT_TEAM_ROLE=$role run_bin -1 --separate-stderr claude-assistant-read start --load-check --request "$link" --toolkit prod-read --file "$prompt"
    assert_equal "$role: $stderr" "$role: claude-assistant-read: claude-assistant-read is the assistant's: a $role session starts no production read"
    AGENT_TEAM_ROLE=$role run_bin -1 --separate-stderr claude-assistant-read end --load-check
    assert_equal "$role: $stderr" "$role: claude-assistant-read: claude-assistant-read is the assistant's: a $role session starts no production read"
  done
  assert_equal "$(bg_calls)" ""
  [[ ! -e $check_dir && ! -e $state/ops-requests ]]
}

@test "the load check's end removes T0-assistant-read and its directory and files, leaving the assistant's read" {
  read_left
  check_prompt
  says "$COORDINATOR"
  jq -c '.[0] | [.]' "$STUB_FIXTURES/agents.json" >"$BATS_TEST_TMPDIR/read.json"
  echo '[]' >"$STUB_FIXTURES/agents.json"
  check_start -0 -- --request "$link" --toolkit prod-read --file "$prompt"
  local uuid2=5e5e5e5e-5555-4222-8333-944455556666
  jq -c --arg cwd "$check_dir" --arg uuid "$uuid2" \
    '. + [{id: "5e5e5e5e", sessionId: $uuid, name: "T0-assistant-read", state: "done", cwd: $cwd}]' \
    "$BATS_TEST_TMPDIR/read.json" >"$STUB_FIXTURES/agents.json"
  local slug=$HOME/.claude/projects/-team-home-.claude-worktrees-T0-assistant-read
  mkdir -p "$slug"
  echo '{}' >"$slug/$uuid2.jsonl"
  AGENT_TEAM_ROLE=coordinator run_bin -0 --separate-stderr claude-assistant-read end --load-check
  assert_equal "${output##*$'\n'}" "ended T0-assistant-read (5e5e5e5e)"
  local path
  for path in "$slug/$uuid2.jsonl" "$check_dir" "$state/T0-assistant-read.settings.json" "$state/T0-assistant-read.mcp.json"; do
    assert_contains "$output"$'\n' "deleted $path"$'\n'
    [[ ! -e $path ]] || { echo "still there: $path" >&2; return 1; }
  done
  assert_equal "$(end_calls)" "$(printf '%s\n' '["stop","5e5e5e5e"]' '["rm","5e5e5e5e"]')"
  # The assistant's read, its session, directory and files, are untouched.
  for path in "${left[@]}" "$dir/.scratch/answer.md" "$state/assistant-read.settings.json" "$state/assistant-read.mcp.json"; do
    [[ -e $path ]] || { echo "deleted: $path" >&2; return 1; }
  done
  assert_equal "$(jq -r '.[].name' "$STUB_FIXTURES/agents.json")" assistant-read
  # With nothing of its own left, it refuses.
  AGENT_TEAM_ROLE='' run_bin -1 --separate-stderr claude-assistant-read end --load-check
  assert_equal "$stderr" "claude-assistant-read: no read session to end"
}
