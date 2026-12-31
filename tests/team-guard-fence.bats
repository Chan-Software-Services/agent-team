#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031 # guard_run moves a refusal's checks line out of bats' stderr;
# each test is a subshell of its own, so what one sets is its own
#
# team guard fence (crates/team-guard): the PreToolUse hook that keeps a machine that lost the
# lease quiet. It blocks the coordinator's Discord posts, and its git push, team-merge, team-land,
# team-catch-up, team-open and team-close, when this machine is fenced or the lease on origin names
# another holder, the assistant's git push, team-assistant and team-current then too, a worker's
# git push when fenced, and a worker's git push, gh and team-thread wait, and the assistant's git
# push and gh, while the team holds offline. It reads only this machine's records: origin's lease
# comes from the probe teamd's lease watch writes, which probe (team lease status) refreshes here,
# since the test teamd runs no watch. A call the lease decides is refused, could not decide at
# lease, when the hook cannot read the lease: a probe missing, unreadable, over 180 seconds old or
# stamped more than 60 seconds ahead of the clock, origin unreachable at the probe, no machine name,
# a lease commit whose lease.json teamd could not read, or, with origin naming this machine, a lease
# record that exists but cannot be read. Every refusal ends with its checks line, which guard_run
# moves to checks. home-pc holds the lease on a bare origin; laptop is the other machine.

load helpers/common

setup() {
  sandbox
  hold_lease home-pc >/dev/null
  make_machine laptop
  state=$HOME/.local/state/agent-team
  # The take wrote origin's lease to the probe, which the hook reads. Every git call, teamd's reads
  # of origin included, goes through this wrapper, which logs each ls-remote and fetch.
  local real_git
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  case \$arg in ls-remote | fetch) echo "\$arg" >>"$STUB_CALLS/git-net.log" ;; esac
done
exec "$real_git" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"
}

# A run of the hook, judged as a guard's: a pass prints nothing, and a refusal's last stderr line is
# its checks line, which is moved to checks, leaving the hook's message in stderr: guard_run
# <args>...
guard_run() {
  run_bin "$@"
  checks=''
  if ((status == 0)); then
    [[ -z $stderr ]] || { echo "a pass printed: $stderr" >&2; return 1; }
  elif ((status == 2)); then
    checks=${stderr##*$'\n'}
    [[ $checks == "team guard fence checks: "* ]] || { echo "a refusal with no checks line: $stderr" >&2; return 1; }
    if [[ $stderr == *$'\n'* ]]; then stderr=${stderr%$'\n'*}; else stderr=''; fi
  fi
}

# The hook on a call to <tool> with <input> (JSON), as Claude Code sends it:
# hook <status> <tool> [<input>] [<argument>]
hook() {
  guard_run "$1" --separate-stderr team guard fence ${4:+"$4"} <<<"$(jq -cn --arg tool "$2" --argjson input "${3:-"{}"}" \
    '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: $tool, tool_input: $input}')"
}

reply() {
  hook "$1" mcp__plugin_discord_discord__reply '{"chat_id": "1563", "text": "on it"}'
}

bash_call() {
  hook "$1" Bash "$(jq -cn --arg c "$2" '{command: $c}')"
}

# The hook on the coordinator's Bash call <command>, with --coordinator: coordinator_call <status>
# <command>
coordinator_call() {
  guard_run "$1" --separate-stderr team guard fence --coordinator <<<"$(jq -cn --arg c "$2" \
    '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: $c}}')"
}

fence() {
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
}

# How many times origin was reached with git ls-remote, which the hook itself never does.
probes() {
  cat "$STUB_CALLS/git-net.log" 2>/dev/null | grep -c ls-remote || true
}

# Read origin's lease into the probe, as teamd's lease watch does, through team lease status, whose
# own verdict is no matter here.
probe() {
  "${CODE_CHECKOUT:-$REPO_ROOT}/bin/team" lease status >/dev/null 2>&1 || true
}

# Hand the lease to laptop, as a handoff does: home-pc releases it and laptop takes it. home-pc's
# record then shows it released, so the probe that reads laptop's lease leaves home-pc unfenced
# and the hook refuses on the holder alone; after a steal, that reading fences home-pc.
hand_lease() {
  "$REPO_ROOT/bin/team" lease release >/dev/null
  on_machine laptop "$REPO_ROOT/bin/team" lease take >/dev/null
}

# Make the probe <seconds> old.
age_probe() {
  jq --argjson s "$1" '.checked_at = (now - $s | floor | todate)' "$state/probe.json" >"$state/probe.json.new"
  mv "$state/probe.json.new" "$state/probe.json"
}

@test "a fenced machine's Discord reply, react and edit are blocked, with the reason on stderr" {
  fence
  reply -2
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
  hook -2 mcp__plugin_discord_discord__react '{"chat_id": "1563", "message_id": "9", "emoji": "x"}'
  hook -2 mcp__plugin_discord_discord__edit_message '{"chat_id": "1563", "message_id": "9", "text": "x"}'
  # The fence alone decides: neither origin nor the probe is read.
  rm "$state/probe.json"
  reply -2
  assert_equal "$(probes)" 0
}

@test "a reply is allowed while the lease on origin is this machine's own last write, its release included" {
  reply -0
  assert_equal "$stderr" ""
  run -0 "$REPO_ROOT/bin/team" lease renew
  reply -0
  probe
  reply -0
  run -0 "$REPO_ROOT/bin/team" lease release
  reply -0
  probe
  reply -0
}

@test "a reply is blocked when the lease on origin names another holder, before any fence" {
  hand_lease
  # laptop's take is seen once the probe reads origin's new lease.
  reply -0
  probe
  reply -2
  assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there."
  [[ ! -e $state/fenced ]]

  # Taken by laptop and released there: the epoch moved past this machine's.
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease release
  probe
  reply -2
  assert_contains "$stderr" "origin names laptop (released, epoch 2)"
}

@test "without its lease record the holder named decides; without a machine name the fence still refuses first" {
  hand_lease
  probe
  rm "$state/lease.json"
  reply -2
  assert_contains "$stderr" "home-pc no longer holds the lease: origin names laptop (held, epoch 2)"
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; refused at lease:post."

  rm "$HOME/.config/agent-team/machine" "$state/probe.json"
  fence
  reply -2
  assert_contains "$stderr" "Blocked: this machine is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2)"
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; refused at lease:post."
}

# What the hook says when it cannot read the lease for <cause>, on <machine> (home-pc), with the
# tail <then> (waiting for GitHub): unread <cause> [<machine>] [<then>]
unread() {
  echo "Blocked: team guard fence cannot read the lease ($1), so it cannot tell whether ${2:-home-pc} still holds it; a guard that cannot decide refuses, so ${3:-wait for GitHub to answer and do not reach it another way.}"
}

# Every call the lease decides that the coordinator and the assistant make while GitHub is down,
# each refused, could not decide at lease, with <message>; and the others, which read no lease,
# passing: lease_decided_refused <message>
lease_decided_refused() {
  local tool
  for tool in reply react edit_message; do
    hook -2 "mcp__plugin_discord_discord__$tool" '{"chat_id": "1563", "message_id": "9", "text": "on it"}' --coordinator
    assert_equal "$stderr:$checks" "$1:team guard fence checks: arguments, input, lease; could not decide at lease."
    hook -2 "mcp__plugin_discord_discord__$tool" '{"chat_id": "1563", "message_id": "9", "text": "on it"}' --assistant
    assert_equal "$stderr" "$1"
  done
  coordinator_call -2 "team post --coordinator --file q.md"
  assert_equal "$stderr:$checks" "$1:team guard fence checks: arguments, input, command, triggers, classes, lease; could not decide at lease."
  coordinator_call -2 "team-merge T7"
  assert_equal "$stderr:$checks" "$1:team guard fence checks: arguments, input, command, triggers, classes, lease; could not decide at lease."
  coordinator_call -2 "team answer T7 sign-in 1564000000000000001"
  assert_equal "$stderr" "$1"
  assistant_call -2 "git push"
  assert_equal "$stderr:$checks" "$1:team guard fence checks: arguments, input, command, triggers, classes, lease; could not decide at lease."
  bash_call -2 "team post T7 --file q.md"
  assert_equal "$stderr" "$1"
  # A worker's push and gh read only the fence and the offline hold, and the rest no lease.
  bash_call -0 "git push"
  bash_call -0 "gh pr view 6"
  coordinator_call -0 "git status"
  assistant_call -0 "gh pr view 6"
}

@test "with origin unreachable at the probe, every call the lease decides is refused, naming the probe's time; it passed before" {
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  reply -0
  probe
  jq -e '.reachable == false' "$state/probe.json"
  local checked
  checked=$(jq -r .checked_at "$state/probe.json")
  : >"$STUB_CALLS/git-net.log"
  lease_decided_refused "$(unread "origin did not answer its probe at $checked, which is asked again at most once a minute")"
  # The hook reads the probe alone: origin is not asked.
  assert_equal "$(probes)" 0
  # Once origin answers a probe again, the calls pass.
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/origin/agent-team.git"
  probe
  reply -0
  coordinator_call -0 "team-merge T7"
}

@test "a probe over 180 seconds old, stamped ahead of the clock, missing or unreadable is refused, naming the probe, with or without a teamd; a fresh one still decides" {
  teamd_test_stop
  # A probe of the last 180 seconds, as teamd's watch writes, needs no teamd.
  age_probe 179
  reply -0
  coordinator_call -0 "team-merge T7"
  age_probe 181
  local checked
  checked=$(jq -r .checked_at "$state/probe.json")
  lease_decided_refused "$(unread "this machine's lease probe $state/probe.json was last written at $checked, over 180 seconds ago, so teamd's lease watch is not running" home-pc "report it as BLOCKED and do not reach it another way.")"
  # A clock that jumped ahead and back leaves a probe from the future, which no dead watch may pass
  # on.
  age_probe -30
  reply -0
  age_probe -28800
  checked=$(jq -r .checked_at "$state/probe.json")
  lease_decided_refused "$(unread "this machine's lease probe $state/probe.json was last written at $checked, ahead of this machine's clock, so teamd's lease watch has not written it since the clock went back" home-pc "report it as BLOCKED and do not reach it another way.")"
  echo 'not json' >"$state/probe.json"
  lease_decided_refused "$(unread "this machine's lease probe $state/probe.json could not be read" home-pc "report it as BLOCKED and do not reach it another way.")"
  jq -n '{checked_at: "yesterday", reachable: true, tip: ""}' >"$state/probe.json"
  reply -2
  assert_equal "$stderr" "$(unread "this machine's lease probe $state/probe.json could not be read" home-pc "report it as BLOCKED and do not reach it another way.")"
  rm "$state/probe.json"
  lease_decided_refused "$(unread "this machine's lease probe $state/probe.json is missing" home-pc "report it as BLOCKED and do not reach it another way.")"
  assert_equal "$(probes)" 0
}

@test "with no origin remote the last probe decides until it is old; with no machine name every call the lease decides is refused, naming the cause" {
  git -C "${TEAM_HOME:?}" remote remove origin
  probe
  : >"$STUB_CALLS/git-net.log"
  reply -0
  age_probe 181
  reply -2
  assert_contains "$stderr" "was last written at"
  assert_equal "$(probes)" 0
  git -C "${TEAM_HOME:?}" remote add origin "$BATS_TEST_TMPDIR/origin/agent-team.git"
  probe
  reply -0
  rm "$HOME/.config/agent-team/machine"
  lease_decided_refused "$(unread "this machine has no team name" "this machine" "report it as BLOCKED and do not reach it another way.")"
}

@test "a lease commit whose lease.json teamd could not read is refused, naming the commit; it passed before" {
  local dev
  # Origin's tip, by a probe of the last minute, is a commit whose lease teamd could not read, as
  # one with no lease.json.
  dev=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  jq -n --arg tip "$dev" '{checked_at: (now | floor | todate), reachable: true, tip: $tip, lease: null}' >"$state/probe.json"
  reply -2
  assert_equal "$stderr" "$(unread "origin's lease commit ${dev:0:12} holds no lease.json it can read")"
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; could not decide at lease."
  coordinator_call -2 "team post --coordinator --file q.md"
  assert_equal "$stderr" "$(unread "origin's lease commit ${dev:0:12} holds no lease.json it can read")"
  # Probed afresh, origin's real tip is fetched and read: held.
  probe
  reply -0
}

@test "a lease record that exists but cannot be read is refused, could not decide at lease; with no record the holder named decides" {
  # The record names an older epoch than origin's, so the lease is read as lost.
  jq -c '.epoch = 0 | .commit = ""' "$state/lease.json" >"$state/lease.json.new"
  mv "$state/lease.json.new" "$state/lease.json"
  reply -2
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; refused at lease:post."
  # The record's read failing is no record to judge by, so the hook cannot decide.
  chmod 000 "$state/lease.json"
  reply -2
  assert_equal "$stderr" "$(unread "this machine's lease record $state/lease.json could not be read" home-pc "report it as BLOCKED and do not reach it another way.")"
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; could not decide at lease."
  # A damaged record, and one that is not an object, are refused the same way.
  rm -f "$state/lease.json"
  printf '{"holder": "home-pc", "ep' >"$state/lease.json"
  reply -2
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; could not decide at lease."
  echo '[]' >"$state/lease.json"
  reply -2
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; could not decide at lease."
  # No record at all is a reading: the holder origin names decides, and it is this machine.
  rm "$state/lease.json"
  reply -0
  # Origin naming another holder is refused as lost, whatever the record.
  steal_lease laptop home-pc
  probe
  echo '[]' >"$state/lease.json"
  reply -2
  assert_contains "$stderr" "home-pc no longer holds the lease: origin names laptop (held, epoch 2)"
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; refused at lease:post."
}

@test "a reachable origin with no lease branch reads as released, and a call the lease decides passes in silence" {
  # Released here first: a record that still shows the lease held reads that released lease as lost.
  run_bin -0 team lease release
  git clone -q --bare --single-branch --branch dev "$BATS_TEST_TMPDIR/origin/agent-team.git" "$BATS_TEST_TMPDIR/no-lease.git"
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/no-lease.git"
  run git ls-remote "$BATS_TEST_TMPDIR/no-lease.git" refs/heads/lease
  assert_equal "$output" ""
  probe
  reply -0
  coordinator_call -0 "team-merge T7"
  assistant_call -0 "git push"
  jq -e '.reachable == true and (.tip // "") == "" and .lease.state == "released"' "$state/probe.json"
}

@test "with no team home named, a call the lease decides is blocked, saying the hook cannot tell; the others are judged as ever" {
  homeless() {
    run --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/team" guard fence "${@:3}" <<<"$(jq -cn --arg tool "$1" \
      --argjson input "$2" '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: $tool, tool_input: $input}')"
  }
  local cannot="Blocked: team guard fence cannot tell whether home-pc holds the lease, since neither TEAM_HOME nor ~/.config/agent-team/home names the team home; "
  [[ ! -e $HOME/.config/agent-team/home ]]
  homeless mcp__plugin_discord_discord__reply '{"chat_id": "1563", "text": "on it"}'
  assert_equal "$status" 2
  assert_contains "$stderr" "$cannot"
  assert_contains "$stderr" "; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
  homeless Bash '{"command": "team post T1 hi"}'
  assert_equal "$status" 2
  assert_contains "$stderr" "$cannot"
  homeless Bash '{"command": "git push"}' --coordinator
  assert_equal "$status" 2
  assert_contains "$stderr" "$cannot"
  homeless Bash '{"command": "team-current"}' --assistant
  assert_equal "$status" 2
  assert_contains "$stderr" "$cannot"
  # The assistant's gh reads only the offline hold.
  homeless Bash '{"command": "gh pr view 6"}' --assistant
  assert_equal "$status:$stderr" 0:
  # A worker's push reads only this machine's fence, and other calls nothing.
  homeless Bash '{"command": "git push"}'
  assert_equal "$status:$stderr" 0:
  homeless Bash '{"command": "ls"}' --coordinator
  assert_equal "$status:$stderr" 0:
  fence
  homeless Bash '{"command": "git push"}'
  assert_equal "$status" 2
  assert_contains "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z"
  # A team home that is not a directory is named so.
  run --separate-stderr env TEAM_HOME="$BATS_TEST_TMPDIR/gone" "$REPO_ROOT/bin/team" guard fence \
    <<<'{"tool_name": "mcp__plugin_discord_discord__react", "tool_input": {}}'
  assert_equal "$status" 2
  assert_contains "$stderr" "since the team home $BATS_TEST_TMPDIR/gone is not a directory; a guard"
}

@test "input it cannot read is refused, naming why, could not decide at input" {
  local input
  for input in 'not json' '' '[]' '{}' '{"tool_input": {"command": "git push"}}' '{"tool_name": 5}' '"Bash"'; do
    guard_run -2 --separate-stderr team guard fence <<<"$input"
    [[ $stderr == "Blocked: team guard fence could not read the hook's input (JSON with a tool_name); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way." &&
      $checks == "team guard fence checks: arguments, input; could not decide at input." ]] ||
      { printf 'input %s: stderr %s, %s\n' "$input" "$stderr" "$checks" >&2; return 1; }
  done
}

@test "a Bash call whose command is missing or not a string is refused, could not decide at command; it passed before" {
  local input
  for input in '{}' '{"command": null}' '{"command": ["git", "push"]}' '{"command": 5}' '{"command": {"run": "team post"}}'; do
    hook -2 Bash "$input" --coordinator
    assert_equal "$stderr" "Blocked: team guard fence could not read the Bash call's command (a string at tool_input.command); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
    assert_equal "$checks" "team guard fence checks: arguments, input, command; could not decide at command."
    hook -2 Bash "$input"
  done
  # An empty command is a string, and runs nothing.
  hook -0 Bash '{"command": ""}'
}

@test "a wrong argument on its command line refuses every call, could not decide at arguments" {
  guard_run -2 --separate-stderr team guard fence --bogus <<<'{"tool_name": "Read", "tool_input": {}}'
  assert_equal "$stderr" "team guard fence: usage: team guard fence [--coordinator | --assistant]"
  assert_equal "$checks" "team guard fence checks: arguments; could not decide at arguments."
}

@test "its --help names its checks, and each refusal ends with its checks line, at the row that refused" {
  run_bin -0 team guard fence --help=full
  assert_contains "$output" "Checks: arguments, input, command, triggers, classes, lease, fence, offline, in the order they"
  local lease="team guard fence checks: arguments, input, command, triggers, classes, lease; refused at"
  fence
  reply -2
  assert_equal "$checks" "team guard fence checks: arguments, input, lease; refused at lease:post."
  bash_call -2 "team post T7 --file q.md"
  assert_equal "$checks" "$lease lease:post."
  coordinator_call -2 "team answer T7 sign-in 1564000000000000001"
  assert_equal "$checks" "$lease lease:answer."
  coordinator_call -2 "team-thread wait T7"
  assert_equal "$checks" "$lease lease:wait."
  coordinator_call -2 "team-thread archive"
  assert_equal "$checks" "$lease lease:archive."
  coordinator_call -2 "team-merge T7"
  assert_equal "$checks" "$lease lease:push."
  assistant_call -2 "team-current"
  assert_equal "$checks" "$lease lease:push."
  bash_call -2 "git push"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes, fence; refused at fence:push."
  rm "$state/fenced"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  local offline="team guard fence checks: arguments, input, command, triggers, classes, fence, offline; refused at"
  bash_call -2 "git push"
  assert_equal "$checks" "$offline offline:push."
  bash_call -2 "gh pr view 6"
  assert_equal "$checks" "$offline offline:gh."
  bash_call -2 "team-ci-wait https://github.com/o/p/pull/6"
  assert_equal "$checks" "$offline offline:ci-wait."
  bash_call -2 "team-thread wait T7"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes, lease, fence, offline; refused at offline:wait."
  assistant_call -2 "gh pr view 6"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes, offline; refused at offline:gh."
  assistant_call -2 "git push"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes, lease, offline; refused at offline:push."
  # The reader failing, could not decide at classes.
  bash_call -2 "gh pr view {1..5000}"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes."
}

@test "a pass prints nothing and writes its checks to the report only when TEAM_GUARD_REPORT names one" {
  local report=$BATS_TEST_TMPDIR/report.jsonl
  bash_call -0 "ls"
  [[ ! -e $report ]]
  export TEAM_GUARD_REPORT=$report
  bash_call -0 "ls"
  reply -0
  hook -0 Read '{"file_path": "/etc/hosts"}'
  coordinator_call -0 "team-merge T7"
  bash_call -0 "git push"
  assert_equal "$(jq -c '[.guard, .verdict, (.checks | join(" ")), .at]' "$report")" "$(printf '%s\n' \
    '["team guard fence","pass","arguments input command triggers",null]' \
    '["team guard fence","pass","arguments input lease",null]' \
    '["team guard fence","pass","arguments input",null]' \
    '["team guard fence","pass","arguments input command triggers classes lease",null]' \
    '["team guard fence","pass","arguments input command triggers classes fence offline",null]')"
  fence
  reply -2
  assert_equal "$(tail -n 1 "$report" | jq -c .)" '{"guard":"team guard fence","verdict":"refused","checks":["arguments","input","lease"],"at":"lease:post"}'
}

@test "origin is never asked by the hook: a steal goes unseen until the probe reads it, then every call is refused" {
  reply -0
  steal_lease laptop home-pc
  : >"$STUB_CALLS/git-net.log"
  reply -0
  coordinator_call -0 "team-merge T7"
  assert_equal "$(probes)" 0
  probe
  : >"$STUB_CALLS/git-net.log"
  reply -2
  coordinator_call -2 "team-merge T7"
  assert_equal "$(probes)" 0
}

@test "a fenced worker's git push is blocked, in every form; other commands pass" {
  local command pushes=("git push" "git push -u origin feat/T7-x" "git -C /home/x/wt push origin HEAD"
    "cd wt && git push" "/usr/bin/git push" "git --no-pager push" $'git add -A\ngit push')
  for command in "${pushes[@]}"; do
    bash_call -0 "$command"
  done
  fence
  for command in "${pushes[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine pushes nothing; commit locally and stop."
  done
  for command in "git status" "git commit -m 'push it later'" "git log --oneline origin/push" \
    "grep -rn 'git push' bin" "git stash push -m wip" "gh pr view 6"; do
    bash_call -0 "$command"
  done
  assert_equal "$(probes)" 0
}

@test "while the team holds offline, a worker's git push, gh and gh-axi are blocked with the hold; other commands pass" {
  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  local command hold
  hold="Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  for command in "git push" "git -C /home/x/wt push origin HEAD" "cd wt && git push" "gh pr create --fill" \
    "gh-axi pr view 6" "cd wt && gh pr checks 6 --watch" "GH_REPO=a/b gh issue list" "/usr/bin/gh api user" \
    $'git commit -m wip\ngh pr view' "echo x | gh pr comment 6 -F -" "(gh pr view)" '$(gh api user)' \
    "{ gh pr view 6; }" "if true; then gh pr view 6; fi" "! gh pr view 6" "for n in 6; do gh pr view \$n; done"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "$hold"
  done
  for command in "git status" "git commit -m 'gh pr later'" "grep -rn 'gh pr' bin" "ls ~/.config/gh" \
    "cat high.txt" "git log --grep gh" "ghost run" "echo gh-axi" "git commit -m 'then gh later'"; do
    bash_call -0 "$command"
  done
  # The hold is read from the flag alone: origin is never asked.
  assert_equal "$(probes)" 0
  rm "$state/offline"
  bash_call -0 "gh pr view 6"
}

# Daniel's zone: the hold's time is their wall time, and the UTC time with UTC after it when
# zone.json is bad.
@test "the offline hold names its time in Daniel's zone, read at each call, and in UTC marked when zone.json is bad" {
  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  local hold="; the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  bash_call -2 "git push"
  assert_equal "$stderr" "Blocked: GitHub is unreachable (since 03:05)$hold"
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  bash_call -2 "git push"
  assert_equal "$stderr" "Blocked: GitHub is unreachable (since 18:35)$hold"
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  bash_call -2 "git push"
  assert_equal "$stderr" "Blocked: GitHub is unreachable (since 13:05 UTC)$hold"
}

@test "while the team holds offline, a worker's team-ci-wait is blocked with the hold, as gh is; otherwise it passes" {
  local command pr=https://github.com/me/shop/pull/6
  local waits=("team-ci-wait $pr" "/home/x/agent-team/bin/team-ci-wait $pr" "cd wt && team-ci-wait $pr"
    "GH_REPO=a/b team-ci-wait $pr" $'git commit -m wip\nteam-ci-wait '"$pr" "(team-ci-wait $pr)")
  local others=("echo team-ci-wait" "grep -rn 'team-ci-wait' bin" "team-ci-waiter $pr" "cat bin/team-ci-wait")
  for command in "${waits[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done
  # A fenced machine's hold is on its pushes only.
  fence
  for command in "${waits[@]}"; do bash_call -0 "$command"; done
  rm "$state/fenced"

  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  for command in "${waits[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
    coordinator_call -0 "$command"
  done
  for command in "${others[@]}"; do bash_call -0 "$command"; done
  assert_equal "$(probes)" 0
}

@test "while the team holds offline, a worker's team-ci-run is blocked with the hold, as team-ci-wait is; otherwise it passes" {
  local command head=5413b8ce777cea7ed3f1ebb0fdf6802072f1d7a3
  local runs=("team-ci-run shop feat/x $head" "/home/x/agent-team/bin/team-ci-run shop feat/x $head"
    "cd wt && team-ci-run shop feat/x $head" "TEAM_HOME=x team-ci-run shop feat/x $head"
    $'git commit -m wip\nteam-ci-run shop feat/x '"$head" "(team-ci-run shop feat/x $head)")
  local others=("echo team-ci-run" "grep -rn 'team-ci-run' bin" "team-ci-runner shop feat/x $head" "cat bin/team-ci-run")
  for command in "${runs[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done
  # A fenced machine's hold is on its pushes only.
  fence
  for command in "${runs[@]}"; do bash_call -0 "$command"; done
  rm "$state/fenced"

  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  for command in "${runs[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
    coordinator_call -0 "$command"
  done
  for command in "${others[@]}"; do bash_call -0 "$command"; done
  assert_equal "$(probes)" 0
}

@test "the coordinator's push, team-merge, team-land, team-catch-up, team-open and team-close are blocked when fenced or when origin names another holder" {
  local command writes=("git push origin dev" "git -C ~/agent-team push" "team-merge T7" "team-catch-up T7"
    "team-land https://github.com/o/p/pull/6 a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
    "/home/x/agent-team/bin/team-land --task T7 https://github.com/o/p/pull/6 a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
    "/home/x/agent-team/bin/team-catch-up T7 --pr https://github.com/o/p/pull/6"
    "/home/x/agent-team/bin/team-merge T7 --method merge" "TEAM_HOME=x team-open conv feature feat x 'X'"
    "cd ~/agent-team && team-close T7" $'team-log T7 merged\nteam-close T7 --force')
  local others=("git status" "team-log T7 note" "team-snapshot" "gh pr view 6" "echo team-merge"
    "grep -rn 'team-open' bin" "team-opener" "git log --grep push" "team-catch-upper T7" "echo team-catch-up"
    "echo team-land" "team-lander T7" "tests/merge-queue-drill org/scratch")
  # Held here: everything passes, origin never asked.
  for command in "${writes[@]}" "${others[@]}"; do
    coordinator_call -0 "$command"
  done
  assert_equal "$(probes)" 0

  # laptop takes the lease: once the probe reads it, the writes are blocked; the rest pass.
  run_bin -0 team lease release
  on_machine laptop run_bin -0 team lease take
  probe
  for command in "${writes[@]}"; do
    coordinator_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease pushes, merges, opens and closes nothing; the coordinator on the holder does."
  done
  for command in "${others[@]}"; do
    coordinator_call -0 "$command"
  done

  # Fenced: blocked from the fence alone, before origin is asked.
  fence
  probe
  : >"$STUB_CALLS/git-net.log"
  coordinator_call -2 "team-catch-up T7"
  assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine pushes, merges, opens and closes nothing; the coordinator on the holder does."
  coordinator_call -2 "team-merge T7"
  assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine pushes, merges, opens and closes nothing; the coordinator on the holder does."
  assert_equal "$(probes)" 0

  # A worker's Bash is not the coordinator's: its team commands are not its own to gate.
  rm "$state/fenced"
  bash_call -0 "team-merge T7"
  bash_call -0 "team-catch-up T7"
}

@test "every other tool passes at once, fenced or not, and never asks origin" {
  fence
  hook -0 Read '{"file_path": "/etc/hosts"}'
  hook -0 mcp__plugin_discord_discord__fetch_messages '{"channel": "1563"}'
  hook -0 Edit '{"file_path": "x", "old_string": "a", "new_string": "b"}'
  rm "$state/fenced"
  hook -0 Bash '{"command": "git push"}'
  assert_equal "$(probes)" 0
}

@test "team post, team ask and team inbox --post are blocked for workers and the coordinator alike when fenced or when origin names another holder" {
  # shellcheck disable=SC2016 # the command as an agent types it
  local command posts=("team post T7 --file q.md" "/home/x/agent-team/bin/team post --coordinator --file q.md"
    "cd wt && team post T7 --file q.md" $'team-log T7 note\nteam post T7 --file q.md'
    "team post --interview T7 --file q.md --attach a.png --attach b.png"
    "/home/x/agent-team/bin/team post --interview T7 --retract 1564000000000000001"
    "team ask T7 sign-in --file q.md" "TZ=UTC ~/agent-team/bin/team ask T7 sign-in --file q.md --from planner"
    "team inbox --post" "/home/x/agent-team/bin/team inbox --post --assistant --head h.md --tail t.md"
    "team inbox --adopt" 'X=--post; team inbox $X' 'team inbox "$(cat f)"' 'team inbox --item 3 "$X"'
    'cat f | xargs team inbox')
  local others=("echo team post" "grep -rn 'team post' bin" "team poster T7" "team-log T7 note"
    "team asked T7" "team inbox" "team inbox --json" "team inbox --lines"
    "team inbox --item 3" "team inbox --help" "team-inboxes" "cat bin/team-inbox" "team status --json > tasks/T7/ask.md")
  for command in "${posts[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done

  hand_lease
  probe
  for command in "${posts[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there."
    coordinator_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there."
  done
  for command in "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done

  fence
  for command in "${posts[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine posts nothing to Discord; the coordinator on the holder answers there."
    coordinator_call -2 "$command"
  done
}

@test "team answer is blocked for workers and the coordinator alike when fenced or when origin names another holder" {
  local command answers=("team answer T7 sign-in 1564000000000000001"
    "/home/x/agent-team/bin/team answer T7 sign-in 1564000000000000001"
    "cd wt && TZ=UTC ~/agent-team/bin/team answer --item 3 1564000000000000001")
  local others=("echo team answer" "grep -rn 'team answer' bin" "team answered T7" "cat bin/team")
  for command in "${answers[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done

  hand_lease
  probe
  for command in "${answers[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease logs no answer; the coordinator on the holder takes Daniel's answers."
    coordinator_call -2 "$command"
  done
  for command in "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done

  fence
  for command in "${answers[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine logs no answer; the coordinator on the holder takes Daniel's answers."
    coordinator_call -2 "$command"
  done
}

@test "team-thread wait is blocked when fenced or when origin names another holder, and a worker's while the team holds offline" {
  local command waits=("team-thread wait T7" "/home/x/agent-team/bin/team-thread wait T7 --after 1564000000000000001"
    "cd wt && team-thread  wait T7" $'team-log T7 note\nteam-thread wait T7')
  local others=("team-thread T7 --interview" "team-thread T7 conventioner 'wait for it'" "echo team-thread wait"
    "grep -rn 'team-thread wait' bin" "team-threads wait T7")
  for command in "${waits[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done

  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  for command in "${waits[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  done
  for command in "${others[@]}"; do bash_call -0 "$command"; done
  rm "$state/offline"

  hand_lease
  probe
  for command in "${waits[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease waits on no interview; stop, since the coordinator on the holder takes the task on."
    coordinator_call -2 "$command"
  done
  for command in "${others[@]}"; do bash_call -0 "$command"; done

  fence
  for command in "${waits[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine waits on no interview; stop, since the coordinator on the holder takes the task on."
  done
}

@test "team-thread archive and team conversation archive are blocked for every role when fenced or when origin names another holder, and pass on the holder" {
  local command archives=("team-thread archive" "/home/x/agent-team/bin/team-thread archive --all --dry-run"
    "cd wt && team-thread  archive --dry-run" $'team-log T7 note\nteam-thread archive'
    "team conversation archive 1561000000000000300" "/home/x/agent-team/bin/team conversation archive 1561000000000000300")
  local others=("team-thread T7 conventioner 'archive it'" "echo team-thread archive" "grep -rn 'team-thread archive' bin"
    "team conversation open T7 --name x" "echo team conversation archive 1")
  for command in "${archives[@]}" "${others[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
  done
  # The team holding offline is no fence: archiving reaches Discord, never GitHub.
  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  for command in "${archives[@]}"; do bash_call -0 "$command"; done
  rm "$state/offline"

  hand_lease
  probe
  for command in "${archives[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease archives no thread; the coordinator on the holder does."
    coordinator_call -2 "$command"
  done
  for command in "${others[@]}"; do bash_call -0 "$command"; done

  fence
  for command in "${archives[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine archives no thread; the coordinator on the holder does."
    coordinator_call -2 "$command"
  done
}

# The hook on the assistant's Bash call <command>, with --assistant: assistant_call <status>
# <command>
assistant_call() {
  guard_run "$1" --separate-stderr team guard fence --assistant <<<"$(jq -cn --arg c "$2" \
    '{hook_event_name: "PreToolUse", cwd: env.TEAM_HOME, tool_name: "Bash", tool_input: {command: $c}}')"
}

@test "the assistant's push, team-assistant and team-current are blocked when fenced or when origin names another holder" {
  local command lost fenced writes=("git push" "git -C ~/agent-team-records push origin dev" "cd x && git push"
    "team-assistant note --file n.md" "/home/x/agent-team/bin/team-assistant thread 'A topic'"
    "TZ=UTC ~/agent-team/bin/team-current add --file x.md" $'team-log T7 note\nteam-current' "(team-assistant list)")
  local others=("git status" "git log --grep push" "echo team-assistant" "grep -rn 'team-current' bin"
    "team-assistants list" "cat bin/team-current" "gh pr view 6" "team lease status")
  for command in "${writes[@]}" "${others[@]}"; do
    assistant_call -0 "$command"
  done
  assert_equal "$(probes)" 0

  lost="Blocked: home-pc no longer holds the lease: origin names laptop (held, epoch 2): a machine that lost the lease pushes, hands off and keeps no list; another machine runs the team now, and the assistant there takes Daniel's messages."
  hand_lease
  probe
  for command in "${writes[@]}"; do
    assistant_call -2 "$command"
    assert_equal "$stderr" "$lost"
  done
  for command in "${others[@]}"; do assistant_call -0 "$command"; done

  # Fenced: blocked from the fence alone, before origin is asked.
  fenced="Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine pushes, hands off and keeps no list; another machine runs the team now, and the assistant there takes Daniel's messages."
  fence
  probe
  : >"$STUB_CALLS/git-net.log"
  for command in "${writes[@]}"; do
    assistant_call -2 "$command"
    assert_equal "$stderr" "$fenced"
  done
  for command in "${others[@]}"; do assistant_call -0 "$command"; done
  assert_equal "$(probes)" 0
  # The posts every role is held to hold for the assistant too, saying who answers #assistant.
  assistant_call -2 "team post --coordinator --file q.md"
  assert_contains "$stderr" "a fenced machine posts nothing to Discord; the assistant on the holder answers #assistant."
  # Its Discord posts, with its settings' --assistant, say the same.
  local tool
  for tool in reply react edit_message; do
    guard_run -2 --separate-stderr team guard fence --assistant <<<"$(jq -cn --arg tool "mcp__plugin_discord_discord__$tool" \
      '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: $tool, tool_input: {chat_id: "1563", text: "x"}}')"
    assert_equal "$stderr" "Blocked: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine posts nothing to Discord; the assistant on the holder answers #assistant."
  done

  # A worker's and the coordinator's Bash are not the assistant's: its scripts are not theirs to
  # gate.
  rm "$state/fenced"
  bash_call -0 "team-current"
  coordinator_call -0 "team-assistant list"
}

@test "while the team holds offline, the assistant's gh, gh-axi and git push are blocked with the hold; other commands pass" {
  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  local command hold
  # Its own hold: it has no task to send a PAUSED for, and keeps talking with Daniel.
  hold="Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: keep talking with Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held."
  for command in "git push" "git -C ~/agent-team-records push" "gh pr view 6" "gh-axi pr list" \
    "cd x && gh api repos/o/p" "GH_REPO=a/b gh issue list" "(gh pr view 6)"; do
    assistant_call -2 "$command"
    assert_equal "$stderr" "$hold"
  done
  for command in "git status" "grep -rn 'gh pr' bin" "echo gh-axi" "ghost run" "team-assistant list" \
    "team-current" "team-ci-wait https://github.com/o/p/pull/6"; do
    assistant_call -0 "$command"
  done
  # Origin is unreachable while offline, so the lease part passes; the hold is read from the flag.
  rm "$state/offline"
  assistant_call -0 "gh pr view 6"
  assistant_call -0 "git push"
}

# Calls that only write or search text naming a fenced command, or look one up, and run none.
text_only_calls() {
  calls=(
    $'cat > handoff.md <<\'EOF\'\nNext:\ngh pr create --fill\ngit push origin HEAD\nteam-ci-run shop feat/x abc\nteam-thread wait T7\nteam post --coordinator --file q.md\nteam-merge T7\nteam-current\nEOF'
    $'cat > handoff.md <<EOF\nNext:\ngh pr create --fill\n  git push\nEOF'
    $'python3 - <<\'PY\'\nimport pathlib\npathlib.Path("note.md").write_text("""\ngh pr create --fill\ngit push\nteam answer T7 yes 1\n""")\nPY'
    $'echo \'next: run\ngh pr create\ngit push\' > note.md'
    'printf "%s\n" "then; gh pr create" "and; git push" >> notes.md'
    "echo 'run \`gh pr view 6\` and \`git push\`, then \`team-ci-wait\`' >> notes.md"
    "git commit -m 'fix the fence; git push later (gh pr create)'"
    "grep -rn '^gh \\|(git push)\\|; team-inbox' bin"
    $'tee -a notes.md <<\'EOF\' >/dev/null\n$(gh api user)\n`git push`\nEOF'
    # A lookup of the tool, which runs none.
    "command -v gh" "command -V gh-axi >/dev/null && echo found"
  )
}

@test "a file write, a search or a lookup that names gh, git push or a team command passes, fenced and held offline, for every role" {
  local command calls
  text_only_calls
  fence
  for command in "${calls[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
    assistant_call -0 "$command"
  done
  rm "$state/fenced"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  for command in "${calls[@]}"; do
    bash_call -0 "$command"
    assistant_call -0 "$command"
  done
  rm "$state/offline"
  steal_lease laptop home-pc
  : >"$STUB_CALLS/git-net.log"
  for command in "${calls[@]}"; do
    bash_call -0 "$command"
    coordinator_call -0 "$command"
    assistant_call -0 "$command"
  done
  # None is a call the lease decides, so origin is never asked.
  assert_equal "$(probes)" 0
}

@test "gh and git push behind a wrapper, in a string a shell runs, in a substitution or piped into a shell, and a push behind any command, are blocked as when run directly" {
  local command hold runs=("env gh pr view 6" "env -u GH_TOKEN git push" "bash -c 'gh pr view 6'" 'sh -c "cd wt && git push"'
    "echo 6 | xargs gh pr view" "(cd wt; git push)" "eval 'gh pr view 6'" "git log -1 | gh pr comment 6 -F -"
    "command gh pr view 6" "/usr/bin/gh pr view 6" "/usr/bin/git push" "git -C wt push origin HEAD" "git -c http.version=HTTP/1.1 push"
    "git --git-dir wt/.git push" "timeout 30 gh pr checks 6" "nohup git push &" 'echo "$(gh api user)"' 'user=`gh api user`'
    "echo 'gh pr view 6' | bash" $'sh <<\'EOF\'\ngit push\nEOF' $'cat > note.md <<EOF\n$(gh api user)\nEOF'
    "find . -name x -exec gh pr view {} ;" "f() { gh pr view 6; }; f" "coproc gh pr view 6" "time git push"
    $'cat > handoff.md <<\'EOF\'\ngh pr create\nEOF\ngit push' "g''h pr view 6" 'git "push"'
    # A push behind a command the walk knows as no wrapper, and one eval runs from a substitution.
    "strace -f -o out git push" "ssh-agent git push" "op run -- git -C wt push" "ssh host git push"
    $'eval "$(cat <<EOF\ngit push origin HEAD\nEOF\n)"' 'eval "$(echo git push)"'
    # A push among echo's or printf's unquoted words, which something else may run.
    'sh -c "$(echo git push origin)"' '$(echo git push origin HEAD)' 'bash <(echo git push origin)'
    'x=`echo git push origin`; $x' "echo then run git push >> notes.md")
  for command in "${runs[@]}"; do
    bash_call -0 "$command"
  done
  mkdir -p "$state"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline"
  hold="Blocked: GitHub is unreachable (since $(date -d 2026-10-22T13:05:00Z +%H:%M)); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  for command in "${runs[@]}"; do
    bash_call -2 "$command"
    assert_equal "$stderr" "$hold"
  done
  rm "$state/offline"
  fence
  for command in "${runs[@]}"; do
    [[ $command == *push* ]] || continue
    bash_call -2 "$command"
    assert_contains "$stderr" "a fenced machine pushes nothing; commit locally and stop."
    coordinator_call -2 "$command"
    assistant_call -2 "$command"
  done
  assert_equal "$(probes)" 0
}

@test "a command it cannot read is refused, naming the reader's error; one naming no fenced command never reaches the reader" {
  # A brace range of more words than the walk expands.
  bash_call -2 "gh pr view {1..5000}"
  assert_contains "$stderr" "Blocked: team guard fence could not read the command (fence_rules.py: ValueError: "
  assert_contains "$stderr" "); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
  # With a python3 that fails, a call naming none of the reader's words still passes at once.
  printf '#!/usr/bin/env bash\necho "python3: broken" >&2\nexit 1\n' >"$BATS_TEST_TMPDIR/stubs/python3"
  chmod +x "$BATS_TEST_TMPDIR/stubs/python3"
  # macOS puts Homebrew's python3 ahead of the rest of PATH.
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  bash_call -0 "ls -la && git status"
  bash_call -2 "git stash push -m wip"
  assert_equal "$stderr" "Blocked: team guard fence could not read the command (python3: broken); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
}

# A code checkout of the test's own whose bin/lib/fence_rules.py is <script> (Python).
reader_is() {
  [[ -d $BATS_TEST_TMPDIR/code ]] || { mkdir "$BATS_TEST_TMPDIR/code" && copy_bin "$BATS_TEST_TMPDIR/code/bin"; }
  rm "$BATS_TEST_TMPDIR/code/bin/lib/fence_rules.py"
  printf '%s\n' "$1" >"$BATS_TEST_TMPDIR/code/bin/lib/fence_rules.py"
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
}

@test "a slow fence_rules.py is waited for, and one that exits silently or hangs is refused, could not decide at classes, naming why" {
  local checks_line="team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes."
  reader_is 'import sys; sys.exit(3)'
  assistant_call -2 "gh pr view 6"
  assert_equal "$stderr:$checks" "Blocked: team guard fence could not read the command (fence_rules.py exited exit status: 3); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.:$checks_line"
  bash_call -0 "git status"
  # A loaded machine slows the reader past ten seconds: a harmless call still passes.
  reader_is 'import time; time.sleep(15); print("end")'
  bash_call -0 "gh pr view 6"
  # A reader that hangs is stopped inside the hook's own 60 seconds, and since it judged nothing
  # its words ask for the call once more.
  reader_is 'import time; time.sleep(90)'
  SECONDS=0
  bash_call -2 "git push"
  assert_equal "$stderr:$checks" "Blocked: team guard fence could not read the command (fence_rules.py gave no answer within 45 seconds); a guard that ran out of time judged nothing, so make the same call once more after your own heavy run ends, report a second timeout as BLOCKED, and do not reach it another way.:$checks_line"
  ((SECONDS < 60))
}

@test "a fenced machine refuses a push when its reader ends no answer, empty or with a class and no end line" {
  local why="Blocked: team guard fence could not read the command (fence_rules.py ended its answer without its end line); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
  fence
  reader_is ''
  bash_call -2 "git push"
  assert_equal "$stderr" "$why"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes."
  reader_is 'print("push")'
  bash_call -2 "git push"
  assert_equal "$stderr" "$why"
  reader_is 'print("push"); print("end")'
  bash_call -2 "git push"
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes, fence; refused at fence:push."
}

unknown_class_refusal() {
  assert_equal "$stderr" "Blocked: team guard fence could not read the command (fence_rules.py named a class this team does not know, \"force_push\", so the team binary and bin/lib are not of one version); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
  assert_equal "$checks" "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes."
}

@test "a fenced machine refuses a command whose reader names only a class this team does not know" {
  fence
  reader_is 'print("force_push"); print("end")'
  bash_call -2 "git push"
  unknown_class_refusal
}

@test "the machine holding the lease refuses a class this team does not know, beside one it does" {
  reader_is 'print("push"); print("force_push"); print("end")'
  coordinator_call -2 "git push"
  unknown_class_refusal
}

@test "a team it cannot run is refused at once, could not decide at arguments, for every role, and reported" {
  local role
  touch "$BATS_TEST_TMPDIR/team-not-run"
  for role in "" --coordinator --assistant; do
    TEAM_CLI=$BATS_TEST_TMPDIR/team-not-run guard_run -2 --separate-stderr team guard fence $role <<<'{"tool_name": "Read", "tool_input": {}}'
    assert_equal "$stderr" "Blocked: team guard fence cannot run team (TEAM_CLI names $BATS_TEST_TMPDIR/team-not-run, which is not an executable file); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
    assert_equal "$checks" "team guard fence checks: arguments; could not decide at arguments."
  done
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
  TEAM_CLI=$BATS_TEST_TMPDIR/team-gone guard_run -2 --separate-stderr team guard fence <<<'{"tool_name": "Read", "tool_input": {}}'
  assert_contains "$stderr" "Blocked: team guard fence cannot run team (TEAM_CLI names $BATS_TEST_TMPDIR/team-gone,"
  assert_equal "$(jq -c . "$TEAM_GUARD_REPORT")" '{"guard":"team guard fence","verdict":"undecided","checks":["arguments"],"at":"arguments"}'
}

@test "the lead's guard that cannot run team refuses in its own name, and lets a helper stop" {
  local hook=(team guard lead --dir "$BATS_TEST_TMPDIR" --prompt "$BATS_TEST_TMPDIR/prompt.md")
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
  TEAM_CLI=$BATS_TEST_TMPDIR/team-gone run_bin -2 --separate-stderr "${hook[@]}" \
    <<<'{"hook_event_name": "PreToolUse", "tool_name": "Edit", "tool_input": {"file_path": "a"}}'
  assert_contains "$stderr" "Blocked: team guard lead cannot run team (TEAM_CLI names $BATS_TEST_TMPDIR/team-gone,"
  assert_contains "$stderr" "team guard lead checks: arguments; could not decide at arguments."
  assert_equal "$(jq -r .guard "$TEAM_GUARD_REPORT")" "team guard lead"
  TEAM_CLI=$BATS_TEST_TMPDIR/team-gone run_bin -1 --separate-stderr "${hook[@]}" \
    <<<'{"hook_event_name": "SubagentStop", "agent_id": "a1", "agent_type": "lead:helper"}'
  assert_contains "$stderr" "Blocked: team guard lead cannot run team"
  TEAM_CLI=$BATS_TEST_TMPDIR/team-gone run_bin -2 --separate-stderr "${hook[@]}" <<<'no json'
}

@test "a stale team is refused, could not decide at arguments, and never built" {
  # A code checkout with no team built, and no TEAM_CLI to stand in for it.
  mkdir "$BATS_TEST_TMPDIR/code"
  copy_bin "$BATS_TEST_TMPDIR/code/bin"
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  printf '#!/usr/bin/env bash\necho "cargo $*" >>"%s"\nexit 1\n' "$STUB_CALLS/cargo.log" >"$BATS_TEST_TMPDIR/stubs/cargo"
  chmod +x "$BATS_TEST_TMPDIR/stubs/cargo"
  TEAM_CLI='' guard_run -2 --separate-stderr team guard fence --coordinator <<<'{"tool_name": "Read", "tool_input": {}}'
  assert_equal "$stderr" "Blocked: team guard fence cannot run team (team is stale: target/release/team is not built; a script with no wait builds it, or run cargo build --release --locked --bin team in $BATS_TEST_TMPDIR/code); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
  assert_equal "$checks" "team guard fence checks: arguments; could not decide at arguments."
  [[ ! -e $STUB_CALLS/cargo.log ]]
}

@test "both role flags at once are refused, could not decide at arguments" {
  guard_run -2 --separate-stderr team guard fence --coordinator --assistant <<<'{"tool_name": "Read", "tool_input": {}}'
  assert_equal "$stderr" "team guard fence: usage: team guard fence [--coordinator | --assistant]"
  assert_equal "$checks" "team guard fence checks: arguments; could not decide at arguments."
}
