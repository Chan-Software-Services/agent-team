#!/usr/bin/env bats
# The guard hooks on the calls they must allow: every PreToolUse hook of every session's settings
# (settings/worker.json with a role's file over it, coordinator.settings.json,
# assistant.settings.json, assistant-read.settings.json and the gate's
# bin/lib/gate-claude-settings.json) is run, as its settings entry writes it, on each call of
# tests/fixtures/guard-corpus/allowed.jsonl that its matcher takes, and must pass it with nothing
# on stderr. The other guard tests hold what a hook refuses; this one fails when a hook starts
# refusing ordinary work.
#
# The corpus is data, one JSON object a line, so another guard implementation can run it too:
#   roles  the sessions that make the call: builder, planner, reviewer, ops, topic, coordinator,
#          assistant, assistant-read (the assistant's read session), gate (a gate's agent, which
#          has no role)
#   tool   the tool's name, and input, its tool_input
#   cwd    the session's working directory, @WORKTREE@ when left out
#   local  true for a call that runs nothing team guard fence holds (no push, GitHub command, CI
#          wait, post, Discord tool, or lease-decided command of the coordinator or the assistant),
#          so it must pass on a fenced machine and while the team holds offline too
# Its commands have the shapes of real ones from the sessions' transcripts, with every value a
# fixture: no real path, name, address, id, task text, token or host. A string holds these
# placeholders, which the test fills: @WORKTREE@ (the session's worktree, and the read session's
# directory for assistant-read), @JOB@ (its CLAUDE_JOB_DIR), @TEAM_HOME@, @TEAM_CODE@ (the code
# checkout), @ASSISTANT_CHANNEL@ and @ASSISTANT_THREAD@ (the assistant's channel and a thread of
# it), @SESSION@ (the session's id, which each hook's input carries as its session_id),
# @CLAUDE_TMP@ (Claude Code's temporary directory, which holds the output of a session's
# background Bash calls) and @GATE_PID@ (the pid of a process the gate's test starts working in
# @WORKTREE@/.scratch/gate/web.Ab12Cd, as a gate agent starts a server in its scratch). @JOB@,
# and the paths under @CLAUDE_TMP@ and ~/.claude/projects that hold @SESSION@, name the session's
# own records, which session-records-guard, on Read, Grep, Glob and Bash (its matcher
# Read|Grep|Glob|Bash), lets the session reach.
#
# To add a case: append a line to allowed.jsonl with the roles that really make the call, and
# local when it holds; each role must have a hook that sees it, and the last test holds the line
# to fixtures.

load helpers/common
load helpers/guard-corpus
load helpers/warm-rules

CORPUS=$GUARD_CORPUS/allowed.jsonl

# The sessions' world (tests/helpers/guard-corpus.bash): this machine holds the lease, a worktree
# with a task directory, the session's job directory, a task's directory in the team home, the read
# session's directory and its log directory, and the assistant's channel, a thread of it in its
# thread list that a fake Discord answers as a thread of that channel, and a report it may attach.
setup() {
  guard_world
  warm_rules
}

# The gate's test stops the process it started, by its pid.
teardown() {
  [[ -z ${GATE_PID:-} ]] || kill "$GATE_PID" 2>/dev/null || true
  warm_rules_end
}

# Every call of the corpus a <role> makes reaches a hook of its settings, and each hook passes it
# in silence, on the machine as it stands; with local, every local call: passes <role> [local]
passes() {
  local role=$1 n file command line payload err status ran=0 failed=0
  while IFS=$'\x1f' read -r n file _ command line payload; do
    if [[ $file == - ]]; then
      echo "allowed.jsonl:$n: no PreToolUse hook of the settings of role $role sees this call, so the line tests nothing for it" >&2
      failed=1
      continue
    fi
    status=0
    guard_probe_now
    # A here-string, written before the hook starts: a hook that ends without reading its input
    # leaves no writer to fail on a closed pipe.
    err=$(bash -c "$line" 2>&1 >/dev/null <<<"$payload") || status=$?
    ran=$((ran + 1))
    if ((status != 0)) || [[ -n $err ]]; then
      printf 'allowed.jsonl:%s: %s (%s) did not pass a call it must allow (role %s), %s: exit %s\n  %s\n  %s\n' \
        "$n" "$command" "$file" "$role" "$MACHINE" "$status" "$(sed -n "${n}p" "$CORPUS")" "$err" >&2
      failed=1
    fi
  done < <(plan "$@")
  ((ran > 0)) || { echo "the corpus holds no call of role $role that a hook sees${2:+, among its local ones}" >&2; return 1; }
  return "$failed"
}

# A <role>'s calls pass on the machine that holds the lease, and its local calls pass on a fenced
# machine and while the team holds offline too; every failure is named, by the corpus line's
# number and the machine's state: allowed_for <role>
allowed_for() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced allowed_for "$@"; return; }
  local state=$HOME/.local/state/agent-team failed=0
  guard_sandbox || return 1
  session "$1"
  MACHINE="with the lease held"
  passes "$1" || failed=1
  MACHINE="on a fenced machine"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
  passes "$1" local || failed=1
  rm "$state/fenced"
  MACHINE="while the team holds offline"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  passes "$1" local || failed=1
  rm "$state/offline"
  return "$failed"
}

# Point the test's corpus at a copy of it whose line <n> holds another session's id in place of
# @SESSION@: another_session_on <n>
another_session_on() {
  sed "${1}s/@SESSION@/11111111-2222-4333-8444-555555555555/" "$CORPUS" >"$BATS_TEST_TMPDIR/allowed.jsonl"
  CORPUS=$BATS_TEST_TMPDIR/allowed.jsonl
}

@test "every line of the corpus is a call: roles the test knows, a tool, its input, and at most a cwd and local" {
  run jq -r '
    def bad: type != "object" or (keys - ["cwd", "input", "local", "roles", "tool"]) != []
      or (.roles | type != "array" or length == 0 or (. - $ARGS.positional) != [] or (unique | length) != length)
      or (.tool | type != "string" or . == "") or (.input | type != "object")
      or (has("cwd") and (.cwd | type != "string")) or (has("local") and .local != true);
    select(bad) | "allowed.jsonl:\(input_line_number): \(tojson)"' "$CORPUS" --args "${GUARD_ROLES[@]}"
  assert_equal "$status" 0
  assert_equal "$output" ""
  [[ -s $CORPUS ]]
}

@test "a builder's allowed calls pass every hook its settings run on them" {
  allowed_for builder
}

@test "a planner's allowed calls pass every hook its settings run on them" {
  allowed_for planner
}

@test "a reviewer's allowed calls pass every hook its settings run on them" {
  allowed_for reviewer
}

@test "a topic session's allowed calls pass every hook its settings run on them" {
  allowed_for topic
}

@test "an ops session's allowed calls pass every hook its settings run on them" {
  allowed_for ops
}

@test "the coordinator's allowed calls pass every hook its settings run on them" {
  allowed_for coordinator
}

@test "the assistant's allowed calls pass every hook its settings run on them" {
  allowed_for assistant
}

@test "the assistant's read session's allowed calls pass every hook its settings run on them" {
  allowed_for assistant-read
}

@test "a gate agent's allowed calls pass every hook its settings run on them" {
  # The server a gate agent started in its scratch, whose kill the corpus holds.
  real_rules "a live PID is judged by the guard's own ancestors"
  (cd "$WT/.scratch/gate/web.Ab12Cd" && exec sleep 300) >/dev/null 2>&1 3>&- &
  GATE_PID=$!
  allowed_for gate
}

# The role tests above are listed by hand, one per role, so a role added to GUARD_ROLES needs one.
@test "every role of GUARD_ROLES has its allowed test" {
  local role missing=''
  for role in "${GUARD_ROLES[@]}"; do
    grep -qx "  allowed_for $role" "$BATS_TEST_FILENAME" || missing+="allowed_for $role"$'\n'
  done
  assert_equal "$missing" ""
}

@test "a hook entry with no matcher sees every call of a role, and is run as its command" {
  # An entry with no matcher is every tool's: the plan's row for it has an empty field.
  echo '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "true"}]}]}}' >"$BATS_TEST_TMPDIR/settings.json"
  settings_of() { echo "$BATS_TEST_TMPDIR/settings.json"; }
  run allowed_for builder
  assert_equal "$output" ""
  assert_equal "$status" 0
  [[ $(plan builder | wc -l) -eq $(jq -c 'select(.roles | index("builder"))' "$CORPUS" | wc -l) ]]
}

@test "a session's read of another session's background output fails, whatever CLAUDE_CODE_TMPDIR the shell set" {
  # The corpus's background-output line, given another session's id: the guard and the test read
  # one temporary directory, so the line now reads another session's records and must be named.
  local n
  n=$(grep -n '"@CLAUDE_TMP@/' "$CORPUS" | cut -d: -f1)
  [[ $n =~ ^[0-9]+$ ]]
  another_session_on "$n"
  export CLAUDE_CODE_TMPDIR=$BATS_TEST_TMPDIR/elsewhere
  run allowed_for builder
  assert_equal "$status" 1
  [[ $output == *"allowed.jsonl:$n: @TEAM_CODE@/bin/hooks/session-records-guard (settings/worker.json) did not pass"* ]]
}

@test "every PreToolUse hook entry of every settings file is run on a call of the corpus" {
  local role file files entries ran
  # The files that hold a PreToolUse hook are the ones a role above loads.
  mapfile -t files < <(guard_settings_files "$REPO_ROOT")
  run bash -c 'cd "$1" && shift && jq -r "select(.hooks.PreToolUse != null) | input_filename" "$@" | sort' _ "$REPO_ROOT" "${files[@]}"
  assert_equal "$status" 0
  assert_equal "$output" "$(for role in "${GUARD_ROLES[@]}"; do settings_of "$role"; done | sort -u |
    while IFS= read -r file; do jq -e '.hooks.PreToolUse != null' "$file" >/dev/null && echo "${file#"$REPO_ROOT"/}"; done)"
  # Both sides are the plan's fields as written, parted by the unit separator.
  entries=$(for file in $output; do
    jq -r --arg file "$file" '.hooks.PreToolUse[] | (.matcher // "") as $m | .hooks[] | [$file, $m, .command] | join("\u001f")' "$REPO_ROOT/$file"
  done | sort -u)
  ran=$(for role in "${GUARD_ROLES[@]}"; do plan "$role" | cut -d $'\x1f' -f 2-4; done | grep -v '^-' | sort -u)
  assert_equal "$ran" "$entries"
}

@test "the corpus holds fixtures only: no home path, no long id, no host or repository but the example ones" {
  run grep -nE '/home/|/Users/|[0-9]{12,}' "$CORPUS"
  assert_equal "$output" ""
  # Each host a call names is the loopback or an example one.
  run bash -c 'grep -oE "https?://[^/\" ]+" "$1" | sort -u | grep -vxE "https?://(127\.0\.0\.1|localhost)(:[0-9]+)?|https://(github\.com|example\.com|registry\.npmjs\.org)"' _ "$CORPUS"
  assert_equal "$output" ""
  run bash -c 'grep -oE "github\.com/[^/\" ]+/[^/\" ]+|--repo [^ \"]+|repos/[^/\" ]+/[^/\" ]+" "$1" | grep -v "example-org/example-repo"' _ "$CORPUS"
  assert_equal "$output" ""
  # Each address is at a fixture domain.
  run bash -c 'grep -oE "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+" "$1" | grep -v "@example\.com$"' _ "$CORPUS"
  assert_equal "$output" ""
}
