#!/usr/bin/env bats
# shellcheck disable=SC2153 # TEAM_HOME is the sandbox's (helpers/common.bash)
# team-worker's launch as the session gets it: the words of the claude command one by one, the
# directory it starts in, its environment and the shell program its settings name, each case held
# to a fixture under tests/fixtures/launch/.
#
# Then what the launch does without its teamd or with a claude that fails.
#
# A launch that is meant to change writes its fixtures anew, whose diff is then the change's review:
#   LAUNCH_RECORD=1 tests/vendor/bats-core/bin/bats tests/team-worker-launch.bats

load helpers/common
load helpers/ops-request

# A prompt that a launch passing its words through a shell or by lines would break.
PROMPT=$'Do the work, "$HOME" and all:\nthen say so'

setup() {
  LAUNCH_FIXTURES=$REPO_ROOT/tests/fixtures/launch
  sandbox
  login_off_checkout
  # The team home is named as on a machine, by the setting, so the session's environment shows a
  # TEAM_HOME the launch itself would add.
  echo "$TEAM_HOME" >"$HOME/.config/agent-team/home"
  hold_lease home-pc >/dev/null
  primary=$(make_repo proj)
  echo "# proj" >"$primary/CLAUDE.md"
  git -C "${primary:?}" add CLAUDE.md
  git -C "${primary:?}" commit -q -m "docs: instructions"
  git -C "${primary:?}" push -q origin main
  wt1=$HOME/slots/proj/1
  git -C "${primary:?}" worktree add -q -b feat/T7-one "$wt1"
  registry
  capacity_room $((16 * 1073741824))
  export TEAM_CHROME=$BATS_TEST_TMPDIR/no-chrome
  discord_stub
  # What the session was started with; the settings' shell program is read here too, as it stood
  # when the session started.
  stub_script claude <<'EOF'
if [[ $* == "agents --json" ]]; then echo '[]'; exit 0; fi
printf '%s\0' "$@" >"$STUB_FIXTURES/session.words"
env -0 >"$STUB_FIXTURES/session.env"
printf '%s' "$PWD" >"$STUB_FIXTURES/session.directory"
while (($#)) && [[ $1 != --settings ]]; do shift; done
cp "$2" "$STUB_FIXTURES/session.settings"
program=$(jq -r '.env.CLAUDE_CODE_SHELL // ""' "$2")
: >"$STUB_FIXTURES/session.program"
[[ $program != "$HOME"/* ]] || cp "$program" "$STUB_FIXTURES/session.program"
echo "Started background session 4f2a9c1e. Attach with: claude attach 4f2a9c1e"
EOF
}

# The registry of the one project proj, with <TOML line> in its table: registry [<TOML line>]
registry() {
  cat >"$TEAM_HOME/projects.toml" <<TOML
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = ["prod-read", "vercel-read", "browser", "rust"]
${1:-}
pool = { provider = "git", slots = ["slots/proj/1", "slots/proj/2"] }
TOML
}

ledger_line() { jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"; }

# T7 opened in $wt1 as an approved feature task: open_task [<more fields as a jq object>]
open_task() {
  local more=${1:-'{}'}
  ledger_line '{ts: (now | todate), task: "T7", event: "conversation", conversation: "1563"}'
  ledger_line --arg wt "$wt1" --argjson more "$more" '{ts: (now | todate), task: "T7", event: "opened", project: "proj",
    path: "feature", type: "feat", title: "A task", branch: "feat/T7-one", base: "main", base_sha: "0123456", worktree: $wt} + $more'
  ledger_line '{ts: (now | todate), task: "T7", event: "plan-approved", by: "coordinator"}'
}

# T7 opened in $wt1 as a topic, with its interview thread.
open_topic() {
  ledger_line --arg wt "$wt1" '{ts: (now | todate), task: "T7", event: "opened", project: "proj", path: "topic",
    type: "research", title: "A topic", branch: "research/T7-a-topic", base: "main", base_sha: "0123456", worktree: $wt,
    message: "1564000000000000514", channel: "1570000000000000100"}'
  ledger_line '{ts: (now | todate), task: "T7", event: "interview-conversation", conversation: "1564"}'
}

# What the last launch's session was started with, as one JSON object: the environment as what
# differs from team-worker's own (null for a variable taken out), without _, which names the
# program that started the process; and each path of this run by a fixed name.
session_record() {
  jq -n --rawfile words "$STUB_FIXTURES/session.words" --rawfile directory "$STUB_FIXTURES/session.directory" \
    --rawfile env "$STUB_FIXTURES/session.env" --rawfile given "$STUB_FIXTURES/given.env" \
    --rawfile program "$STUB_FIXTURES/session.program" --slurpfile settings "$STUB_FIXTURES/session.settings" \
    --arg path "$PATH" --arg checkout "$CODE_CHECKOUT" --arg team_home "$TEAM_HOME" --arg home "$HOME" \
    --arg sandbox "$BATS_TEST_TMPDIR" --arg python "$(type -P python3)" --arg bash "$BASH" '
    def variables: split("\u0000") | map(select(. != "") | capture("^(?<key>[^=]*)=(?<value>.*)$"; "s")) | from_entries | del(._);
    def named($text; $name): split($text) | join($name);
    ($env | variables) as $env | ($given | variables) as $given | {
      directory: $directory,
      words: ($words | split("\u0000")[:-1]),
      environment: ([($env + $given | keys[]) as $key | select($env[$key] != $given[$key]) | {key: $key, value: $env[$key]}] | from_entries),
      shell: $settings[0].env.CLAUDE_CODE_SHELL,
      prefix: $settings[0].env.CLAUDE_CODE_SHELL_PREFIX,
      program: ($program | split("\n"))
    } | walk(if type == "string" then named($path; "<PATH>") | named($checkout; "<checkout>")
        | named($team_home; "<team home>") | named($home; "<home>") | named($sandbox; "<sandbox>")
        | if . == $bash then "<bash>" else named($python; "<python3>") end else . end)'
}

# team-worker with the arguments given starts a session as the fixture <case> has it. It runs with
# the sandbox's variables alone, so nothing of the machine under the tests is in the record:
# launched_as <case> <team-worker arguments>
launched_as() {
  local case=$1 name given=()
  shift
  guard_sandbox
  # Each ops launch takes a new message of Daniel's.
  [[ $2 != ops ]] || set -- "${@:1:3}" --request "$(ops_request "$OPS_COORDINATOR")" "${@:4}"
  while IFS= read -r name; do
    [[ $name == TEAM_HOME ]] || given+=("$name=${!name}")
  done < <(compgen -e | grep -E '^(HOME|PATH|TMPDIR|TZ|(TEAM|STUB|BATS|GIT|DISCORD|XDG|DOCKER|RUSTC|SCCACHE|DOOR|CODE)_.*|TEAMD_FOR_TESTS)$')
  env -i "${given[@]}" env -0 >"$STUB_FIXTURES/given.env"
  # From a directory of the sandbox, which is the session's OLDPWD.
  cd "${HOME:?}" || return
  run -0 --separate-stderr env -i "${given[@]}" "$CODE_CHECKOUT/bin/team-worker" "$@"
  assert_equal "$output" 4f2a9c1e
  session_record >"$BATS_TEST_TMPDIR/$case.json"
  if [[ -n ${LAUNCH_RECORD:-} ]]; then
    cp "$BATS_TEST_TMPDIR/$case.json" "$LAUNCH_FIXTURES/$case.json"
  fi
  diff -u "$LAUNCH_FIXTURES/$case.json" "$BATS_TEST_TMPDIR/$case.json"
}

# The role's launch as it is, then with toolkits, with --model and with an effort, which is its
# line's in models.toml: role_cases <role>
role_cases() {
  local role=$1
  launched_as "$role" T7 "$role" "$wt1" -- "$PROMPT"
  launched_as "$role-toolkits" T7 "$role" "$wt1" --toolkit browser --toolkit rust -- "$PROMPT"
  launched_as "$role-model" T7 "$role" "$wt1" --model opus -- "$PROMPT"
  echo "\"$role\" = { effort = \"high\" }" >"$TEAM_HOME/models.toml"
  launched_as "$role-effort" T7 "$role" "$wt1" -- "$PROMPT"
}

@test "a planner's session starts as recorded, plain and with toolkits, a model and an effort" {
  open_task
  role_cases planner
}

@test "a builder's session starts as recorded, plain and with toolkits, a model and an effort" {
  open_task
  role_cases builder
}

@test "a reviewer's session starts as recorded, plain and with toolkits, a model and an effort" {
  open_task
  role_cases reviewer
}

@test "a topic's session starts as recorded, plain and with toolkits, a model and an effort" {
  open_topic
  role_cases topic
}

# The ops role takes no --model: its line in models.toml names the model too.
@test "an ops session starts as recorded, with one toolkit and with two, and with its line's model and effort" {
  open_task
  launched_as ops T7 ops "$wt1" --toolkit prod-read -- "$PROMPT"
  launched_as ops-toolkits T7 ops "$wt1" --toolkit prod-read --toolkit vercel-read -- "$PROMPT"
  echo '"ops" = { model = "opus", effort = "high" }' >"$TEAM_HOME/models.toml"
  launched_as ops-model-effort T7 ops "$wt1" --toolkit prod-read -- "$PROMPT"
}

@test "a ticket builder's session starts as recorded in its ticket's worktree" {
  open_task
  local ticket=$HOME/slots/proj/03
  git -C "${primary:?}" worktree add -q -b feat/T7-one--03 "$ticket" feat/T7-one
  ledger_line --arg wt "$ticket" '{ts: (now | todate), task: "T7", event: "worktree-added", project: "proj",
    branch: "feat/T7-one--03", base: "feat/T7-one", base_sha: "0123456", worktree: $wt, ticket: "03"}'
  launched_as builder-ticket T7 builder "$ticket" -- "$PROMPT"
}

@test "a confined project's builder starts as recorded, its shell the confinement's program" {
  registry 'confine = "on"'
  open_task
  launched_as builder-confined T7 builder "$wt1" -- "$PROMPT"
}

@test "a lead builder's session starts as recorded" {
  (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 3)) || skip "this machine's kernel holds no lead to a write set"
  open_task '{"builder_setup": "lead", "builder_model": "opus"}'
  launched_as builder-lead T7 builder "$wt1" -- "$PROMPT"
}

# team-worker for a T0 builder, whose launch asks nothing of a running teamd serve, with the
# checkout's own teamd, which only the stub cargo makes.
unbuilt_launch() {
  guard_sandbox
  BUILT_TEAMD=$TEAM_TEAMD run --separate-stderr env -u TEAM_TEAMD \
    "$CODE_CHECKOUT/bin/team-worker" T0 builder "$wt1" -- "$PROMPT"
}

# How many sessions the stub claude was asked to start.
sessions_started() {
  stub_calls claude | grep -c '^\["--bg"' || true
}

@test "a launch with no teamd built builds it first, and one whose build fails is refused with the build's last line and starts no session" {
  stub_command cargo
  stub_script cargo <<'CARGO'
if [[ -e $STUB_FIXTURES/cargo-fails ]]; then
  echo "error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error" >&2
  exit 101
fi
mkdir -p target/release
printf '#!/bin/sh\nexec "%s" "$@"\n' "$BUILT_TEAMD" >target/release/teamd
chmod +x target/release/teamd
CARGO
  : >"$STUB_FIXTURES/cargo-fails"
  unbuilt_launch
  assert_equal "$status" 1
  assert_equal "$output" ""
  assert_contains "$stderr" 'team-worker: cannot build teamd: error: could not compile `teamd` (bin "teamd") due to 1 previous error; the log: '
  assert_equal "$(grep -c . <<<"$stderr")" 1
  assert_equal "$(sessions_started)" 0

  rm "$STUB_FIXTURES/cargo-fails"
  unbuilt_launch
  assert_equal "$stderr" ""
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(sessions_started)" 1
  [[ -x $CODE_CHECKOUT/target/release/teamd ]]
}

@test "a launch works with teamd's service stopped, and starts none" {
  teamd_test_stop
  run_bin -0 --separate-stderr team-worker T0 builder "$wt1" -- "$PROMPT"
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(tr '\0' '\n' <"$STUB_FIXTURES/session.words" | tail -n 2)" "$PROMPT"
  run -1 lock_held "$(teamd_test_instance)"
}

@test "a claude that fails to start a session is one line of refusal, with nothing logged" {
  open_task
  local logged
  logged=$(cat "$TEAM_HOME/ledger.jsonl")
  stub_script claude <<'CLAUDE'
if [[ $* == "agents --json" ]]; then echo '[]'; exit 0; fi
echo "Starting"
echo "Error: no such model" >&2
exit 3
CLAUDE
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- "$PROMPT"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: claude --bg failed: exit 3: Error: no such model"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$logged"
}

@test "a directory claude does not trust is one line of refusal that says so, with nothing logged" {
  open_task
  local logged
  logged=$(cat "$TEAM_HOME/ledger.jsonl")
  stub_script claude <<'CLAUDE'
if [[ $* == "agents --json" ]]; then echo '[]'; exit 0; fi
echo "Workspace not trusted" >&2
exit 1
CLAUDE
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- "$PROMPT"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: no session started: Workspace not trusted in $wt1 (team-doctor's trust line names the fix)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$logged"
}
