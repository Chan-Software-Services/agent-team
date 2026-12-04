#!/usr/bin/env bats
# A whole task's life with the scripts alone, the way roles/coordinator.md runs it: opened,
# briefed, launched, logged, reviewed, merged on a recorded word and closed. Every ledger line is
# written by a script; the test only plays the workers (their commits, pushes and session states),
# GitHub (gh, merging for real into the bare origin) and Discord (curl).
# After each step, team-state says the phase and team-sweep finds exactly what the coordinator
# would have to act on.
# The last life takes each worker's report through team-next alone, from the first ticket's
# DONE to the merge ask, as the manual's steps 4 to 6 do.

load helpers/common
load helpers/treehouse
load helpers/github-api

setup() {
  sandbox
  login_off_checkout
  # #coordinator's guild, as team-inbox keeps it after its first read, so team-log's refresh of the
  # waiting list calls Discord for nothing.
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"channel":"1562486564871995482","guild":"1560000000000000000"}' >"$HOME/.local/state/agent-team/inbox.json"
  home=$(make_repo home dev)
  conv=$(make_repo conv dev)
  ignore_scratch "$home"
  ignore_scratch "$conv"
  conv_slots=("$HOME/.treehouse/conv-abc123/1/conv" "$HOME/.treehouse/conv-abc123/2/conv")
  local slot
  for slot in "${conv_slots[@]}"; do git -C "${conv:?}" worktree add -q --detach "$slot" origin/dev; done
  printf '%s\n' "${conv_slots[@]}" >"$BATS_TEST_TMPDIR/free"
  fake_pool_commands "$conv"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[home]
repo = "owner/home"
path = "projects/home"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[home.pool]
provider = "git"
slots = ["slots/home/1", "slots/home/2"]

[conv]
repo = "owner/conv"
path = "projects/conv"
base = "dev"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[conv.pool]
provider = "treehouse"
lease = "scripts/th-lease.sh"
return = "scripts/th-return.sh"
slots = [".treehouse/conv-abc123/1/conv", ".treehouse/conv-abc123/2/conv"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  # The team runs on this machine: its team home has an origin, and it holds the lease.
  hold_lease >/dev/null
  export GH_DIR=$BATS_TEST_TMPDIR/gh ORIGINS=$BATS_TEST_TMPDIR/origin
  mkdir -p "$GH_DIR/checks"
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  printf '%s\n' 1a2b3c4d 4f2a9c1e 9c8b7a6d 5e6f7a8b 2b3c4d5e 6c7d8e9f >"$BATS_TEST_TMPDIR/ids"
  fake_claude
  fake_github
  teamd_reads_github
  fake_discord
}

# Commit and push a .gitignore with .scratch/ in the primary checkout <path>.
ignore_scratch() {
  echo ".scratch/" >"$1/.gitignore"
  git -C "${1:?}" add .gitignore
  git -C "${1:?}" commit -q -m "chore: ignore scratch"
  git -C "${1:?}" push -q origin dev
}

# claude: --bg starts a session (the next id of $BATS_TEST_TMPDIR/ids, busy and working) and lists
# it; agents --json prints the list; stop and rm take a session off it.
fake_claude() {
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case $1 in
  agents) cat "$list" ;;
  --bg)
    name='' prev=''
    for arg in "$@"; do
      if [[ $prev == --name ]]; then name=$arg; fi
      prev=$arg
    done
    id=$(head -n 1 "$BATS_TEST_TMPDIR/ids")
    sed -i 1d "$BATS_TEST_TMPDIR/ids"
    jq --arg id "$id" --arg name "$name" --arg cwd "$PWD" '. + [{pid: 4242, cwd: $cwd, kind: "background",
      startedAt: 1761098400000, sessionId: "\($id)-1111-4222-8333-444455556666", name: $name,
      status: "busy", id: $id, state: "working"}]' "$list" >"$list.next" && mv "$list.next" "$list"
    echo "Started background session $id ($name). Attach with: claude attach $id"
    ;;
  stop | rm) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  *) echo "unplanned claude call: $*" >&2; exit 64 ;;
esac
SH
}

# A session's status and state change as the worker works: session_is <id> <status> <state>
session_is() {
  local list=$BATS_TEST_TMPDIR/sessions.json
  jq --arg id "$1" --arg status "$2" --arg state "$3" \
    'map(if .id == $id then .status = $status | .state = $state else . end)' "$list" >"$list.next"
  mv "$list.next" "$list"
}

# gh: GitHub as the PRs under $GH_DIR (<owner>_<repo>-<n>.json, with the checks on the head in
# checks/<owner>_<repo>-<n>.json), with no workflow run of any head, and the bare origins. pr
# merge merges the PR's branch into its base on the origin for real, with a merge commit.
# team-ci-wait's reads (gh api -i, through bin/lib/github-api.sh) are answered through
# tests/helpers/github-api.bash: a PR as pulls/<n> shows it, and a head's checks as its commit
# statuses, with no check run.
fake_github() {
  github_stub_setup
  # No time passes between two looks of the test, which read GitHub again each time.
  export TEAM_GITHUB_FRESH_SECONDS=0
  stub_script gh <<'SH'
pr_file() { echo "$GH_DIR/${1//\//_}-$2.json"; }
if [[ $1 == api && $2 == -i ]]; then
  source "$GITHUB_STUB_HELPER"
  github_request "$@"
  if [[ $GITHUB_ENDPOINT =~ ^repos/([^/]+/[^/]+)/pulls/([0-9]+)$ ]]; then
    file=$(pr_file "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
    [[ -f $file ]] || github_answer 404 '{"message": "Not Found"}'
    github_answer 200 "$(jq -c '{number, state: (if .state == "OPEN" then "open" else "closed" end),
      merged: (.state == "MERGED"), head: {sha: .headRefOid, ref: .headRefName}, base: {ref: .baseRefName}}' "$file")"
  elif [[ $GITHUB_ENDPOINT =~ ^repos/[^/]+/[^/]+/commits/[0-9a-f]+/check-runs\? ]]; then
    github_answer 200 '{"total_count": 0, "check_runs": []}'
  elif [[ $GITHUB_ENDPOINT =~ ^repos/([^/]+/[^/]+)/commits/([0-9a-f]+)/status\? ]]; then
    # The checks of the PR whose head the commit is.
    sha=${BASH_REMATCH[2]} checks='[]'
    for file in "$GH_DIR/${BASH_REMATCH[1]//\//_}"-*.json; do
      [[ -f $file && $(jq -r .headRefOid "$file") == "$sha" ]] || continue
      checks=$(cat "$GH_DIR/checks/${file##*/}")
    done
    github_answer 200 "$(jq -c '{state: "pending", statuses: [.[] | {context: .name, state: (.state | ascii_downcase),
      target_url: (.link // null)}]}' <<<"$checks")"
  elif [[ $GITHUB_ENDPOINT =~ ^repos/[^/]+/[^/]+/actions/runs\?(head_sha=[0-9a-f]+|status=in_progress)\& ]]; then
    # No workflow runs, and none in progress: this GitHub runs no Actions.
    github_answer 200 '{"total_count": 0, "workflow_runs": []}'
  fi
  echo "unplanned gh call: $*" >&2
  exit 1
fi
case "$1 $2" in
  "pr view")
    jq --arg fields "$7" '. as $pr | $fields | split(",") | map({key: ., value: $pr[.]}) | from_entries' "$(pr_file "$5" "$3")" ;;
  "pr checks")
    if [[ $6 == --required ]]; then
      echo "no required checks reported on the '$(jq -r .headRefName "$(pr_file "$5" "$3")")' branch" >&2
      exit 1
    fi
    cat "$GH_DIR/checks/${5//\//_}-$3.json" ;;
  "pr list")
    shopt -s nullglob
    files=("$GH_DIR/${4//\//_}"-*.json)
    jq -s '[.[] | select(.state == "OPEN") | {number, title, url, headRefName, baseRefName, isDraft}]' "${files[@]}" /dev/null ;;
  "pr merge")
    file=$(pr_file "$5" "$3")
    [[ $6 == --merge && $7 == --match-head-commit && $8 == $(jq -r .headRefOid "$file") ]] || exit 1
    clone=$BATS_TEST_TMPDIR/merging
    rm -rf "$clone"
    git clone -q "$ORIGINS/${5#*/}.git" "$clone" 2>/dev/null
    git -C "$clone" checkout -q "$(jq -r .baseRefName "$file")"
    git -C "$clone" merge -q --no-ff -m "Merge pull request #$3 from $(jq -r .headRefName "$file")" "origin/$(jq -r .headRefName "$file")"
    git -C "$clone" push -q origin HEAD
    jq --arg m "$(git -C "$clone" rev-parse HEAD)" '.state = "MERGED" | .mergeCommit = {oid: $m}' "$file" >"$file.next"
    mv "$file.next" "$file"
    echo "✓ Merged pull request $5#$3" >&2 ;;
  "api repos/"*)
    if [[ $2 =~ ^repos/([^/]+/[^/]+)/branches/(.+)$ ]]; then
      jq -n --arg b "${BASH_REMATCH[2]}" '{name: $b, protected: false}'
    elif [[ $2 =~ ^repos/[^/]+/[^/]+/rules/branches/ && $3 == --paginate ]]; then
      # No ruleset covers a base.
      echo '[]'
    elif [[ $2 =~ ^repos/[^/]+/([^/]+)/compare/([^.]+)\.\.\.(.+)$ && $3 == --jq && $4 == .behind_by ]]; then
      # How many commits the base has that the head lacks.
      git --git-dir "${ORIGINS:?}/${BASH_REMATCH[1]}.git" rev-list --count "${BASH_REMATCH[3]}..${BASH_REMATCH[2]}"
    elif [[ $2 =~ ^repos/([^/]+/([^/]+))/pulls/([0-9]+)/commits$ ]]; then
      file=$(pr_file "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}")
      git=(git --git-dir "${ORIGINS:?}/${BASH_REMATCH[2]}.git")
      for sha in $("${git[@]}" rev-list --reverse "$(jq -r .baseRefName "$file")..$(jq -r .headRefOid "$file")"); do
        jq -n --arg sha "$sha" --arg message "$("${git[@]}" log -1 --format=%B "$sha")" '{sha: $sha, commit: {message: $message}}'
      done | jq -s .
    else
      exit 1
    fi ;;
  *) echo "unplanned gh call: $*" >&2; exit 1 ;;
esac
SH
}

# curl: Discord opens thread 1563 under #coordinator and holds the messages daniel_says posted
# in it; anything else is a 404.
fake_discord() {
  export DISCORD_MESSAGES=$BATS_TEST_TMPDIR/messages
  mkdir -p "$DISCORD_MESSAGES"
  stub_script curl <<'SH'
url=${*: -1}
case $url in
  https://discord.com/api/v10/channels/*/threads) echo '{"id": "1563"}' ;;
  https://discord.com/api/v10/channels/1563/messages/*)
    if [[ -f $DISCORD_MESSAGES/${url##*/} ]]; then cat "$DISCORD_MESSAGES/${url##*/}"; else
      echo "curl: (22) The requested URL returned error: 404" >&2; exit 22
    fi ;;
  *) echo "curl: (22) The requested URL returned error: 404" >&2; exit 22 ;;
esac
SH
}

# Daniel (757) says <text> in the thread now; sets message to its id, which holds the time sent.
daniel_says() {
  message=$((($(date +%s%3N) - 1420070400000) << 22 | $(find "$DISCORD_MESSAGES" -type f | wc -l)))
  jq -n --arg id "$message" --arg text "$1" '{id: $id, channel_id: "1563", content: $text,
    author: {id: "757", username: "daniel"}}' >"$DISCORD_MESSAGES/$message"
}

# The worker's part: a commit of <file> in <worktree>, pushed to its branch on origin; prints the
# full head.
commit_and_push() {
  echo "$2" >"$1/$2"
  git -C "${1:?}" add "$2"
  git -C "${1:?}" commit -q -m "feat: add $2"
  git -C "${1:?}" push -q origin HEAD
  git -C "${1:?}" rev-parse HEAD
}

# The delivering builder opens PR <n> of <repo> for <worktree>'s branch; CI's test check passes
# on it. Prints the PR's URL.
open_pr() {
  local repo=$1 number=$2 worktree=$3 file
  file=$GH_DIR/${repo//\//_}-$number
  jq -n --arg repo "$repo" --argjson n "$number" --arg branch "$(git -C "${worktree:?}" branch --show-current)" \
    --arg head "$(git -C "${worktree:?}" rev-parse HEAD)" '{number: $n, title: "The work",
      url: "https://github.com/\($repo)/pull/\($n)", state: "OPEN", isDraft: false, mergeable: "MERGEABLE",
      baseRefName: "dev", headRefName: $branch, headRefOid: $head, mergeCommit: null, autoMergeRequest: null}' \
    >"$file.json"
  echo '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}]' >"$GH_DIR/checks/${repo//\//_}-$number.json"
  jq -r .url "$file.json"
}

# The builder pushed <head> to PR <n> of <repo>: GitHub's head moves there.
pr_moves() {
  local file=$GH_DIR/${1//\//_}-$2.json
  jq --arg head "$3" '.headRefOid = $head' "$file" >"$file.next"
  mv "$file.next" "$file"
}

# The reviewer sets agent-review to success on PR <n> of <repo>'s head.
agent_review_passes() {
  local file=$GH_DIR/checks/${1//\//_}-$2.json
  jq '. + [{name: "agent-review", bucket: "pass", state: "SUCCESS"}]' "$file" >"$file.next"
  mv "$file.next" "$file"
}

# After a step: team-state says <phase>, and team-sweep finds exactly the <kind>:<session>
# findings given (none when only the phase is given).
step() {
  local phase=$1 found
  shift
  run_bin -0 --separate-stderr team-state T1 --json
  assert_equal "$(jq -r .phase <<<"$output")" "$phase"
  run_bin --separate-stderr team-sweep --json
  found=$(jq -r '.[] | "\(.kind):\(.session // "-")"' <<<"$output")
  assert_equal "$found" "$(printf '%s\n' "$@")"
  assert_equal "$status" "$(($# > 0))"
}

# Run a script that must succeed, keeping its stdout as $output and showing its stderr on failure.
ok() {
  run_bin -0 --separate-stderr "$@"
}

# The end of every life: the ledger meets its contract, the task is closed with its archive, its
# slots are free, and the snapshot shows nothing open and no session left.
assert_closed_and_clean() {
  run_bin -0 team-log --check
  step closed
  run_bin -0 --separate-stderr team-snapshot --json
  assert_equal "$(jq -c '[.tasks, .sessions, .strays, .pending_asks]' <<<"$output")" '[[],[],[],[]]'
  assert_equal "$(jq -c '[.prs[] | .prs[]]' <<<"$output")" '[]'
}

# A stored reading, taken now, of a 32 GiB machine whose other programs use 8 GiB, with each
# <session> ("<task> <role> <id> <GiB>") live: level_reading <session>...
level_reading() {
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl
  mkdir -p "${file%/*}"
  printf '%s\n' "$@" | jq -Rnc '1073741824 as $gib
    | [inputs | select(. != "") | split(" ") | {task: .[0], role: .[1], id: .[2], memory: (.[3] | tonumber * $gib | round)}] as $s
    | {at: (now | floor | todate), os: "linux", docker: true, cpu: null, systemd: true, sessions: true,
       memory: {total: (32 * $gib), available: (24 * $gib - ([$s[].memory] | add // 0)), team: ([$s[].memory] | add // 0),
                others: (8 * $gib)},
       tasks: [$s | group_by(.task)[] | {task: .[0].task, memory: ([.[].memory] | add), cpu: null, cpu_nsec: null,
                sessions: map({id, role, memory, cpu_seconds: 1}), stacks: []}],
       stacks: [], heavy: null, gate: {running: false, memory: 0, cpu_seconds: 0}}' >>"$file"
}

teardown() {
  teamd_test_stop
}

# teamd_reads_github: teamd, whose start takes the stubs off its PATH, finds a gh of its own after
# them that answers its read of a pr report's PR from fake_github's file of it under $GH_DIR, and
# fails any other call.
teamd_reads_github() {
  local dir=$BATS_TEST_TMPDIR/teamd-stubs
  mkdir -p "$dir"
  cat >"$dir/gh" <<'SH'
#!/usr/bin/env bash
[[ $# == 2 && $1 == api && $2 =~ ^repos/([^/]+)/([^/]+)/pulls/([0-9]+)$ ]] || { echo "unplanned teamd gh call: $*" >&2; exit 1; }
file=$GH_DIR/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}-${BASH_REMATCH[3]}.json
[[ -f $file ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
jq -c '{html_url: .url, number, state: (if .state == "OPEN" then "open" else "closed" end),
  merged_at: (if .state == "MERGED" then "2026-01-01T00:00:00Z" else null end),
  head: {sha: .headRefOid, ref: .headRefName}, base: {ref: .baseRefName, repo: {full_name: (.url | split("/")[3:5] | join("/"))}}}' "$file"
SH
  chmod +x "$dir/gh"
  PATH=${PATH/"$BATS_TEST_TMPDIR/stubs:"/"$BATS_TEST_TMPDIR/stubs:$dir:"}
}

# reports <session> <kind> [<field>=<value>]...: the T1 worker of <session> reports <kind> with
# those fields through the team CLI's MCP server, into its launch worktree's outbox, as a worker's
# report tool does; a value that starts with [ or { is read as JSON, any other a string. Sets id to
# the report's id.
reports() {
  local launch box before field fields='{}'
  launch=$(jq -c --arg s "$1" 'select(.task == "T1" and .event == "launch" and .session == $s)' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  [[ -n $launch ]]
  for field in "${@:3}"; do
    fields=$(jq -c --arg k "${field%%=*}" --arg v "${field#*=}" '.[$k] = (if ($v | test("^[[{]")) then ($v | fromjson) else $v end)' <<<"$fields")
  done
  box=$(jq -r .worktree <<<"$launch")/.scratch/task/outbox
  mkdir -p "$box"
  before=$(cd "$box" && ls)
  # teamd reads the ledger at its start and then only at its own appends, so the lines the scripts
  # wrote since the last report reach it through a fresh start.
  teamd_test_stop
  "$TEAM_CLI" status >/dev/null
  run -0 --separate-stderr env CLAUDE_CODE_SESSION_ID="$1-0000-4000-8000-000000000000" \
    "$TEAM_CLI" mcp --task T1 --session "T1-$(jq -r .role <<<"$launch")" --outbox "$box" < <(
      echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bats","version":"1"}}}'
      echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
      jq -cn --arg kind "$2" --argjson fields "$fields" '{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: "report", arguments: {kind: $kind, fields: $fields}}}'
    )
  assert_equal "$(grep -c '' <<<"$output")" 2
  id=$(cd "$box" && comm -13 <(echo "$before") <(ls) | sed -n 's/\.verdict\.json$//p')
  [[ $id =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]
}

# The ledger's T1 events from the n-th line on, each as its kind and the fields a hand-off reads.
events_from() {
  tail -n +"$1" "$TEAM_HOME/ledger.jsonl" |
    jq -c '[.event, (.role // .ticket // .verdict // .by // empty), (.brief // .session // empty)] | map(tostring) | join(" ")' | jq -r .
}

@test "a task stowed for the level and resumed: Daniel lowers the level, the task stows, and comes back once the level rises" {
  load helpers/docker
  docker_stub
  ok team-open home feature feat tooling "The tooling"
  local wt
  wt=$(jq -r .worktree <<<"$output")
  ok team-log T1 plan-approved by=coordinator
  ok team-brief T1 builder-ticket --set ticket=01 --name build-01
  local builder_brief=$output
  # A builder here has peaked at 10 GiB five times, so its learned estimate is 11 GiB; full's 20
  # GiB has room for its launch.
  local _
  mkdir -p "$HOME/.local/state/agent-team/capacity"
  for _ in 1 2 3 4 5; do
    jq -cn '{at: (now | floor | todate), kind: "session:builder", peak_bytes: (10 * 1073741824), cpu_seconds: 60, seconds: 600,
      measure: "working_set"}' \
      >>"$HOME/.local/state/agent-team/capacity/costs.jsonl"
  done
  level_reading
  ok team-worker T1 builder "$wt" -- "Read your brief at $builder_brief"
  local builder=$output
  commit_and_push "$wt" thing.txt >/dev/null
  step building

  # The builder now uses 10 GiB; Daniel says "level minor", whose 9.6 GiB it does not fit.
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  level_reading "T1 builder $builder 10"
  ok team-level minor
  assert_contains "$output" "Resources: manual, minor (30%): "
  assert_contains "$output" "; T1 stow"
  step building level-stow:-

  # The coordinator's STOW: the builder answers PAUSED stowed, then team-stow stows the task.
  ok team-log T1 paused cause=stow reason=stowed
  ok team-stow T1
  assert_equal "$(jq -c 'select(.event == "stowed") | [.task, .roles, .cause]' "$TEAM_HOME/ledger.jsonl")" '["T1",["builder"],"level"]'
  assert_equal "$(jq -c 'map(.id)' "$BATS_TEST_TMPDIR/sessions.json")" '[]'
  # The stored reading still holds the builder, but the plan names nothing more to stow.
  step building

  # The level rises, but T1 does not fit until the readings no longer hold its builder and the
  # builder's admission is past its 10 minutes.
  ok team-level full
  step building
  level_reading
  local admitted=$HOME/.local/state/agent-team/capacity/admitted.json
  jq -c 'map(.at |= (fromdateiso8601 - 660 | todate))' "$admitted" >"$admitted.next"
  mv "$admitted.next" "$admitted"
  # Then the sweep names T1 to relaunch, and the coordinator briefs and relaunches it.
  step building level-resume:-
  ok team-brief T1 resume --name resume-builder --force --set role=builder --set brief="$builder_brief" \
    --set from="the stow for the level at $(jq -r 'select(.event == "stowed") | .ts' "$TEAM_HOME/ledger.jsonl")" \
    --set snapshot="none: your worktree stayed in place, as you left it"
  local resume_brief=$output
  assert_contains "$(cat "$resume_brief")" "resuming the task after the stow for the level at "
  ok team-worker T1 builder "$wt" -- "Read your brief at $resume_brief"
  ok team-log T1 resumed all=true
  step building
  run_bin -0 team-log --check
}

@test "a task's life, from team-open to team-close, runs on the scripts alone: opened in a git pool, a treehouse worktree added, two PRs merged, both worktrees closed" {
  # 1. Open in home, then add conv's worktree from its treehouse pool.
  ok team-open home feature feat tooling "The tooling"
  local home_wt conv_wt plan
  home_wt=$(jq -r .worktree <<<"$output") plan=$(jq -r .plan <<<"$output")
  assert_equal "$home_wt" "$HOME/slots/home/1"
  assert_equal "$(jq -r .thread <<<"$output")" "1563"
  # The coordinator has a worker to launch.
  step planning no-worker:-
  ok team-open --task T1 --add conv feat tooling
  conv_wt=$(jq -r .worktree <<<"$output")
  assert_equal "$conv_wt" "${conv_slots[0]}"
  assert_equal "$(git -C "${conv_wt:?}" branch --show-current)" feat/T1-tooling
  step planning no-worker:-

  # 2. Plan in home: brief and launch the planner; a brief needs the project once the task has two.
  echo "- The idea: \`$TEAM_HOME/tasks/T1/idea.md\`." >"$BATS_TEST_TMPDIR/read"
  run_bin -2 team-brief T1 planner-feature --set-file read="$BATS_TEST_TMPDIR/read"
  ok team-brief T1 planner-feature --project home --set-file read="$BATS_TEST_TMPDIR/read"
  local brief=$output
  assert_contains "$(cat "$brief")" "Worktree: \`~/slots/home/1\`, branch \`feat/T1-tooling\` from \`origin/dev\`."
  step planning no-worker:-
  ok team-worker T1 planner "$home_wt" -- "Read your brief at $brief"
  local planner=$output
  assert_equal "$planner" 1a2b3c4d
  step planning

  # The planner writes its spec and goes idle without reporting: the coordinator must look.
  mkdir -p "$home_wt/.scratch/task/tickets"
  echo "# Spec" >"$home_wt/.scratch/task/spec.md"
  echo "# 01" >"$home_wt/.scratch/task/tickets/01-thing.md"
  session_is "$planner" idle working
  step planning silent:"$planner"

  # 3. Approve: the planner's DONE, then the approval.
  # Its DONE logged, the next step is the coordinator's until a builder is at work.
  ok team-log T1 "done" role=planner session="$planner"
  step planning no-worker:"$planner"
  ok team-log T1 plan-approved by=coordinator
  step building no-worker:"$planner"

  # 4. Build: one builder per ticket, one ticket in each project.
  ok team-brief T1 builder-ticket --project home --set ticket=01 --name build-01
  local home_brief=$output
  step building no-worker:"$planner"
  ok team-worker T1 builder "$home_wt" -- "Read your brief at $home_brief"
  local home_builder=$output home_head
  step building

  # The builder asks for a permission: the coordinator must answer it.
  session_is "$home_builder" idle blocked
  step building waiting-input:"$home_builder"
  session_is "$home_builder" busy working
  home_head=$(commit_and_push "$home_wt" home.txt)
  # Pushed and idle, but not reported yet: the coordinator must look.
  session_is "$home_builder" idle working
  step building silent:"$home_builder"
  ok team-log T1 ticket-done ticket=01 commits="[\"${home_head:0:7}\"]"
  step building no-worker:"$home_builder"
  ok team-brief T1 builder-ticket --project conv --set ticket=02 --name build-02
  assert_contains "$(cat "$output")" "Worktree: \`~/.treehouse/conv-abc123/1/conv\`"
  ok team-worker T1 builder "$conv_wt" -- "Read your brief at $output"
  local conv_builder=$output conv_head
  step building
  mkdir -p "$conv_wt/.scratch/task/build-notes"
  echo "# 02" >"$conv_wt/.scratch/task/build-notes/02.md"
  conv_head=$(commit_and_push "$conv_wt" conv.txt)
  session_is "$conv_builder" idle working
  ok team-log T1 ticket-done ticket=02 commits="[\"${conv_head:0:7}\"]"
  step building no-worker:"$conv_builder"

  # The builders deliver: a PR in each repo, CI green on it, agent-review not yet there.
  local home_url conv_url
  home_url=$(open_pr owner/home 7 "$home_wt")
  conv_url=$(open_pr owner/conv 3 "$conv_wt")
  ok team-log T1 pr url="$home_url" head="$home_head"
  ok team-log T1 pr url="$conv_url" head="$conv_head"
  step in-review no-worker:"$conv_builder"
  ok team-state T1
  # The home builder's launch stopped the finished planner. The line names each builder's brief and
  # the two ticket-dones with no total, and its PR part is the latest pr event's, conv's.
  assert_equal "$output" "T1 home feature in-review | T1-builder idle on build-01, T1-builder idle on build-02 | tickets 2 done | PR #3 ${conv_head:0:7} checks 1/1 agent-review missing"

  # 5. Review: each PR by its own fresh reviewer; conv's review lands first.
  echo "- The tests run the real scripts." >"$BATS_TEST_TMPDIR/checks"
  ok team-brief T1 reviewer --project home --name review-home --set pr="$home_url" --set head="$home_head" \
    --set-file checks="$BATS_TEST_TMPDIR/checks"
  local review_brief=$output
  assert_contains "$(cat "$review_brief")" "; review \`origin/dev...$home_head\`."
  assert_contains "$(cat "$review_brief")" "The comment on PR $home_url is that file"
  step in-review no-worker:"$conv_builder"
  ok team-worker T1 reviewer "$home_wt" -- "Read your brief at $review_brief"
  local home_reviewer=$output
  # conv is gated: its first review read the local head before the gate ran, so its PR gets the
  # re-review of what the gate added.
  ok team-brief T1 rereview --project conv --name rereview-conv --set pr="$conv_url" --set head="$conv_head" \
    --set reviewed="$conv_head" --set "since=the gate's run"
  ok team-worker T1 reviewer "$conv_wt" -- "Read your brief at $output"
  local conv_reviewer=$output
  step in-review
  agent_review_passes owner/conv 3
  session_is "$conv_reviewer" idle working
  ok team-log T1 review verdict=pass head="$conv_head"
  # home's PR is still under review.
  step in-review
  agent_review_passes owner/home 7
  session_is "$home_reviewer" idle working
  ok team-log T1 review verdict=pass head="$home_head"
  step awaiting-merge

  # 6. Merge on Daniel's word in the thread, one word for each PR; each merges on its own.
  daniel_says "merge home's"
  ok team-log T1 merge-approved url="$home_url" discord_message="$message" head="$home_head"
  local home_message=$message
  daniel_says "merge conv's"
  ok team-log T1 merge-approved url="$conv_url" discord_message="$message" head="$conv_head"
  step awaiting-merge
  ok team-merge T1 --pr "$home_url"
  local merge
  merge=$(git --git-dir "${BATS_TEST_TMPDIR:?}/origin/home.git" rev-parse dev)
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg url "$home_url" --arg merge "$merge" --arg head "$home_head" \
    '{task: "T1", pr: $url, merge: $merge, head: $head, by: "Discord message \($message) in the task'"'"'s thread 1563, from daniel (757)"}' --arg message "$home_message")"
  # conv's PR still waits for its merge.
  step awaiting-merge
  ok team-merge T1 --pr "$conv_url"
  # Merged with its workers idle: the coordinator closes it.
  step merged no-worker:"$conv_reviewer"

  # 7. Close: the idle workers are stopped, every worker removed, both worktrees archived and
  # returned, each through its own pool.
  ok team-close T1
  assert_equal "$(jq -c '[.archive, .returned, .kept]' <<<"$output")" \
    "$(jq -cn --arg h "$home_wt" --arg c "$conv_wt" '[["tasks/T1/scratch", "tasks/T1/scratch-conv"], [$h, $c], []]')"
  # home's builder's launch stopped the planner, and conv's builder left home's, which holds its
  # own worktree's work; the close stops the other four and removes all five.
  assert_equal "$(jq -c '[.stopped, .removed]' <<<"$output")" \
    "$(jq -cn --arg p "$planner" --arg hb "$home_builder" --arg cb "$conv_builder" --arg hr "$home_reviewer" \
      --arg cr "$conv_reviewer" '[[$hb, $cb, $hr, $cr], [$p, $hb, $cb, $hr, $cr]]')"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "# Spec"
  [[ -f $TEAM_HOME/tasks/T1/scratch/tickets/01-thing.md ]]
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch-conv/build-notes/02.md")" "# 02"
  [[ ! -e $home_wt ]]
  [[ $(git -C "${home:?}" worktree list) != *"$home_wt"* ]]
  [[ -f $plan ]]
  # The treehouse slot is back in its pool, detached and empty of the task.
  assert_equal "$(git -C "${conv_wt:?}" branch --show-current)" ""
  [[ ! -e $conv_wt/.scratch/task/build-notes ]]
  assert_contains "$(cat "$BATS_TEST_TMPDIR/free")" "$conv_wt"
  assert_closed_and_clean

  # Every line came from a script, in the order the life ran.
  assert_equal "$(jq -r .event "$TEAM_HOME/ledger.jsonl" | paste -sd ' ')" \
    "thread opened worktree-added launch done plan-approved launch ticket-done launch ticket-done pr pr launch launch review review merge-approved merge-approved merged merged worktree-returned worktree-returned closed"
}

@test "a task driven through team-next alone, from its first ticket's DONE to the merge ask, leaves every turn in the ledger" {
  ok team-open home feature feat tooling "The tooling"
  local wt plan
  wt=$(jq -r .worktree <<<"$output") plan=$(jq -r .plan <<<"$output")
  printf '%s\n' "# T1 plan" "" "## Goal" "" "The tooling runs on its own." "" "## Why" "" "Turns." >"$plan"

  # The planner's report goes through team-next too, which finds it logged and has no hand-off.
  echo "- The idea." >"$BATS_TEST_TMPDIR/read"
  ok team-brief T1 planner-feature --set-file read="$BATS_TEST_TMPDIR/read"
  ok team-worker T1 planner "$wt" -- "Read your brief at $output"
  local planner=$output
  mkdir -p "$wt/.scratch/task/tickets"
  echo "# Spec" >"$wt/.scratch/task/spec.md"
  printf '%s\n' "# 01: one" "" "Blocked by: None" >"$wt/.scratch/task/tickets/01-one.md"
  printf '%s\n' "# 02: two" "" "Blocked by: 01" >"$wt/.scratch/task/tickets/02-two.md"
  session_is "$planner" idle working
  reports "$planner" 'done' report=.scratch/task/spec.md
  ok team-next T1 --report "$id"
  assert_equal "$output" "already logged done role=planner session=$planner report=.scratch/task/spec.md
no hand-off for DONE"
  ok team-log T1 plan-approved by=coordinator
  step building no-worker:"$planner"

  # The first ticket's builder, launched by hand as the manual's step 4 says.
  ok team-brief T1 builder-ticket --set ticket=01 --name build-01
  ok team-worker T1 builder "$wt" -- "Read your brief at $output"
  local first=$output one
  one=$(commit_and_push "$wt" one.txt)
  session_is "$first" idle working

  # Its DONE launches the second ticket's builder.
  reports "$first" ticket-done ticket=01 commits="[\"${one:0:8}\"]" "line=the first thing"
  ok team-next T1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "launched T1-builder 9c8b7a6d"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/brief-build-02.md")" 'Your ticket: number 02 in `.scratch/task/tickets/`.'
  step building
  ok team-state T1
  assert_contains "$output" "T1-builder busy on build-02 | tickets 1/2"
  local second=9c8b7a6d two
  two=$(commit_and_push "$wt" two.txt)
  session_is "$second" idle working

  # Every ticket done: the deliverer, its goal the plan's.
  reports "$second" ticket-done ticket=02 commits="[\"${two:0:8}\"]" "line=the second thing"
  ok team-next T1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "launched T1-builder 5e6f7a8b"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/brief-deliver.md")" "The tooling runs on its own."
  local deliverer=5e6f7a8b url
  url=$(open_pr owner/home 7 "$wt")
  session_is "$deliverer" idle working

  # The PR launches the first reviewer on the coordinator's checks.
  echo "- The tests run the real scripts." >"$BATS_TEST_TMPDIR/checks"
  reports "$deliverer" pr url="$url"
  ok team-next T1 --checks "$BATS_TEST_TMPDIR/checks" --report "$id"
  assert_equal "$output" "already logged pr url=$url head=$two
brief $TEAM_HOME/tasks/T1/brief-review.md
launched T1-reviewer 2b3c4d5e"
  step in-review
  local reviewer=2b3c4d5e zero='{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}'
  session_is "$reviewer" idle working

  # Its findings go back to the deliverer, which still holds the context.
  reports "$reviewer" verdict verdict=findings target=.scratch/task/review.md findings="${zero/\"blocking\":0/\"blocking\":1}" guarded='[]'
  ok team-next T1 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T1-builder ($deliverer, context unknown): T1 fix findings 1 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T1 QUESTION first), then deliver again as your brief says; before you start, bring the branch to the PR's head with \`git fetch origin && git merge --ff-only origin/feat/T1-tooling\`, and send T1 BLOCKED <git's reason> if it fails"

  # The holder fixes and reports the PR again: the rereview, from the reviewed head.
  session_is "$deliverer" busy working
  local fix
  fix=$(commit_and_push "$wt" fix.txt)
  pr_moves owner/home 7 "$fix"
  session_is "$deliverer" idle working
  reports "$deliverer" pr url="$url"
  ok team-next T1 --report "$id"
  assert_equal "$output" "already logged pr url=$url head=$fix
brief $TEAM_HOME/tasks/T1/brief-rereview-2.md
launched T1-reviewer 6c7d8e9f"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/brief-rereview-2.md")" "- \`${fix:0:8}\` feat: add fix.txt"
  local rereviewer=6c7d8e9f
  agent_review_passes owner/home 7
  session_is "$rereviewer" idle working

  # The pass arms the checks wait, which on green prints the default word's merge line, the plan
  # being approved, and nothing posted or merged.
  reports "$rereviewer" verdict verdict=pass target="$url" findings="$zero" guarded='[]'
  ok team-next T1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "checks: arm team-next T1 --ci with Bash run_in_background unless it is already running: it waits on the checks of $url at ${fix:0:8}, then prints the merge ask or hands a red check back as a round"
  ci_wait_ends passed "$fix"
  ok team-next T1 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge on the default word: run team-merge T1 for $url at $fix, agent-review success, checks green"
  # The sweep sends the coordinator to that merge.
  step awaiting-merge merge-due:-
  [[ $(git --git-dir "${BATS_TEST_TMPDIR:?}/origin/home.git" rev-parse dev) != "$fix" ]]

  # The ledger holds every turn, each written by a script, and meets its contract.
  run_bin -0 team-log --check
  assert_equal "$(events_from 1)" "thread
opened
launch planner brief
done planner $planner
plan-approved coordinator
launch builder brief-build-01
ticket-done 01
done builder $first
launch builder brief-build-02
ticket-done 02
done builder $second
launch builder brief-deliver
pr
launch reviewer brief-review
done reviewer $reviewer
review findings
pr
launch reviewer brief-rereview-2
done reviewer $rereviewer
review pass
ci"
  assert_equal "$(jq -c 'select(.event == "ticket-done") | [.ticket, .commits, .note]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg one "${one:0:8}" --arg two "${two:0:8}" '["01", [$one], "the first thing"], ["02", [$two], "the second thing"]' | jq -c .)"
  assert_equal "$(jq -c 'select(.event == "review") | [.verdict, .head, .sent_back, .findings.blocking]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg two "$two" --arg fix "$fix" '["findings", $two, [1], 1], ["pass", $fix, null, 0]' | jq -c .)"
  assert_equal "$(jq -c 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl" | jq -rs 'join(" ")')" "$two $fix"
  # Nothing reached Discord but the thread team-open made, and nothing merged on GitHub.
  assert_equal "$(stub_calls curl | jq -r 'last' | sed -E 's/[0-9]{17,20}/<id>/')" "https://discord.com/api/v10/channels/<id>/threads"
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] == "merge")')" ""
}
