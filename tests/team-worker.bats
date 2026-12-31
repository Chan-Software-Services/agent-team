#!/usr/bin/env bats
# shellcheck disable=SC2153 # TEAM_HOME is the sandbox's (helpers/common.bash)
# team-worker: starting a worker as a background session, only on the lease holder and in one of
# its task's open worktrees, with its role's settings, and logging the launch.

load helpers/common
load helpers/ops-request
load helpers/approver
load helpers/signals

setup() {
  sandbox
  login_off_checkout
  # This machine, home-pc, holds the lease; make_machine laptop builds the other one.
  hold_lease home-pc >/dev/null
  primary=$(make_repo proj)
  # The base branch has the project's instructions, so a launch has nothing to say of them.
  base_files "$primary" CLAUDE.md "# proj"
  wt1=$HOME/slots/proj/1 wt2=$HOME/slots/proj/2
  git -C "${primary:?}" worktree add -q -b feat/T7-one "$wt1"
  git -C "${primary:?}" worktree add -q -b feat/T8-two "$wt2"
  registry proj other
  # The session list holds the session just launched, its process alive, so team-capacity place
  # (on Linux) places it and says nothing; the session's job tmp is there once its id is printed,
  # unless the test wrote $STUB_FIXTURES/no-job-tmp.
  stub_script claude <<'EOF'
if [[ $* == "agents --json" ]]; then
  jq -cn --arg name "$(cat "$STUB_FIXTURES/launched" 2>/dev/null)" '[{id: "4f2a9c1e", name: $name, pid: 4242}]'
  exit 0
fi
[[ -e $STUB_FIXTURES/no-job-tmp ]] || mkdir -p "$HOME/.claude/jobs/4f2a9c1e/tmp"
printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.cwd"
printf '%s\n' "$PATH" >>"$STUB_CALLS/claude.path"
echo "${*: -2:1}" >"$STUB_FIXTURES/launched"
echo "Started background session 4f2a9c1e (${*: -2:1}). Attach with: claude attach 4f2a9c1e"
EOF
  fake_process 4242 1 - claude --bg
  # A reading of the machine with room for every launch, so team-capacity admit takes none.
  capacity_room $((16 * 1073741824))
  # No browser, whatever the machine has, unless a test names one.
  export TEAM_CHROME=$BATS_TEST_TMPDIR/no-chrome
  # The stub Discord an ops launch reads Daniel's request from, through team word read's door.
  discord_stub
}

# The claude calls that started a session, one JSON array each.
bg_calls() {
  stub_calls claude | jq -c 'select(.[0] == "--bg")'
}

# The first word of each claude call, space-separated, but the session list team-capacity place
# reads right after a launch, which it reads on Linux only.
claude_verbs() {
  stub_calls claude | jq -r '.[0]' | awk 'last == "--bg" && $0 == "agents" { last = ""; next } { print; last = $0 }' | tr '\n' ' '
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for the script
# that writes it.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

thread() {
  ledger_line --arg t "$1" '{ts: (now | todate), task: $t, event: "conversation", conversation: "1563"}'
}

# opened <task> <project> <branch> <worktree> [<more fields as a jq object>]: a feature task opened
# in <worktree>, its plan approved, so its builders and reviewers launch.
opened() {
  local more=${5:-'{}'}
  ledger_line --arg t "$1" --arg p "$2" --arg b "$3" --arg wt "$4" --argjson more "$more" '{ts: (now | todate), task: $t,
    event: "opened", project: $p, path: "feature", type: "feat", title: "A task", branch: $b,
    base: "main", base_sha: "0123456", worktree: $wt} + $more'
  ledger_line --arg t "$1" '{ts: (now | todate), task: $t, event: "plan-approved", by: "coordinator"}'
}

# open_task <task>: <task>'s thread, then its open in proj's worktree, T8's $wt2 and any other's
# $wt1, as team-open leaves a task.
open_task() {
  local wt=$wt1
  [[ $1 != T8 ]] || wt=$wt2
  thread "$1"
  opened "$1" proj "feat/$1-task" "$wt"
}

# registry [--first <TOML line>] <project>...: a registry holding each project, a git pool of
# slots/<project>/1 and 2, listing every toolkit the tests give, with the TOML line, if any, in the
# first project's table.
registry() {
  local extra='' name
  if [[ $1 == --first ]]; then extra=$2 && shift 2; fi
  : >"$TEAM_HOME/projects.toml"
  for name in "$@"; do
    cat >>"$TEAM_HOME/projects.toml" <<TOML
[$name]
repo = "owner/$name"
path = "projects/$name"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = ["prod-read", "prod-write", "vercel-read", "prod-mongo", "browser", "effect", "rust", "lsp", "spec-review", "kit-a", "kit-b", "kit-c"]
$extra
pool = { provider = "git", slots = ["slots/$name/1", "slots/$name/2"] }

TOML
    extra=
  done
}

# unrouted: each project of the registry lists no test command, so a launch gives its shell no test
# route.
unrouted() {
  sed -i '/^\[[a-z]*\]$/a test_commands = []' "$TEAM_HOME/projects.toml"
}

launches() {
  jq -c 'select(.event == "launch") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The id of the admission team-capacity admit made last, as admitted.json keeps it.
admitted_id() {
  jq -r '.[-1].id' "$HOME/.local/state/agent-team/capacity/admitted.json"
}

# generated <settings|mcp> <role>: the file team-worker generated for a T7 launch of <role> on a
# worktree of proj, keyed by the project for every role but ops.
generated() {
  local stem=$2
  [[ $2 == ops ]] || stem+=.proj
  echo "$TEAM_HOME/tasks/T7/$1.$stem.json"
}

# ops_refused <message> <argument>...: the launcher run with those arguments exits 1 with <message>
# and nothing else on stderr, starts no session, reads no session list but teamd's and logs nothing.
ops_refused() {
  run_bin team-worker "${@:2}"
  assert_equal "$status" 1
  assert_equal "$output" "team-worker: $1"
  # teamd lists the sessions (claude agents --json) to tell who reads Daniel's request through team
  # word read; no other claude call is made.
  assert_equal "$(stub_calls claude | jq -c 'select(. != ["agents", "--json"])')" ""
  assert_equal "$(launches)" ""
}

# refused_launch <reason> <argument>...: the launcher run with those arguments exits 1 with
# <reason>, starts no session and logs nothing.
refused_launch() {
  local calls logged
  calls=$(bg_calls | wc -l) logged=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-worker "${@:2}"
  assert_equal "$output" "team-worker: $1"
  assert_equal "$(bg_calls | wc -l)" "$calls"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$logged"
}

# A copy of bin/ in a checkout with roles, settings and toolkits written by the test, so the
# merge of settings and toolkits is checked against known inputs. Sets $code.
fake_checkout() {
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/roles" "$code/settings" "$code/toolkits/kit-a" "$code/toolkits/kit-b" "$code/toolkits/kit-c"
  copy_bin "$code/bin"
  echo "You plan." >"$code/roles/planner.md"
  cat >"$code/settings/worker.json" <<'JSON'
{"disableClaudeAiConnectors": true, "env": {"A": "worker", "B": "worker", "CHROME_DEVTOOLS_AXI_MCP_PATH": "@TEAM_CODE@/chrome.js"},
 "permissions": {"deny": ["Bash(git clean*)", "Bash(gh pr merge*)"], "allow": ["Read"]},
 "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/hooks/w"}]}],
   "Stop": [{"hooks": [{"type": "command", "command": "s"}]}]}}
JSON
  cat >"$code/settings/planner.json" <<'JSON'
{"env": {"B": "planner"}, "permissions": {"deny": ["Bash(git push*)"], "allow": ["Edit"]},
 "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/hooks/x @TEAM_CODE@"}]}]}}
JSON
  echo '{"mcpServers": {"alpha": {"command": "a"}}}' >"$code/toolkits/kit-a/.mcp.json"
  echo '{"mcpServers": {"beta": {"command": "b"}, "gamma": {"command": "c"}}}' >"$code/toolkits/kit-c/.mcp.json"
  # The toolkit every planner's launch gets, skills-only as the real one is.
  mkdir -p "$code/toolkits/look"
  echo "# look" >"$code/toolkits/look/README.md"
}

run_fake() {
  guard_sandbox
  run "$code/bin/team-worker" "$@"
}

@test "a malformed command line is a usage error, with nothing started or logged" {
  open_task T7
  run_bin -2 team-worker T7 builder
  assert_contains "$output" "usage: team-worker <task> <role> <worktree> [--toolkit <name>]... [--model <alias>] [--request <link>] [--past-ask <id>]... -- <first prompt>"
  run_bin -2 team-worker 7 builder "$wt1" -- go
  assert_contains "$output" "task must look like T<n>, got '7'"
  run_bin -2 team-worker T7 builder "$wt1" go
  assert_contains "$output" "unexpected argument 'go'"
  run_bin -2 team-worker T7 builder "$wt1" --toolkit
  assert_contains "$output" "--toolkit needs a name"
  run_bin -2 team-worker T7 builder "$wt1"
  assert_contains "$output" "missing '--' before the first prompt"
  run_bin -2 team-worker T7 builder "$wt1" --
  assert_contains "$output" "missing first prompt"
  run_bin -2 team-worker T7 coordinator "$wt1" -- go
  assert_contains "$output" "unknown role 'coordinator'"
  run_bin -2 team-worker T7 builder "$wt1" --toolkit nope -- go
  assert_contains "$output" "unknown toolkit 'nope'"
  run_bin -2 team-worker T7 builder "$wt1" --toolkit coordinator -- go
  assert_contains "$output" "toolkit 'coordinator' is the coordinator's own"
  local bad
  for bad in "" "-x" "a b"; do
    run_bin -2 team-worker T7 reviewer "$wt1" --model "$bad" -- go
    assert_contains "$output" "--model needs a model alias or name"
  done
  run_bin -2 team-worker T7 reviewer "$wt1" --model
  assert_contains "$output" "--model needs a model alias or name"
  run_bin -2 team-worker T7 ops "$wt1" --toolkit prod-read --model sonnet --request https://discord.com/channels/1/2/3 -- go
  assert_contains "$output" "--model is not for the ops role, which runs on the config's ops line"
  run_bin -2 team-worker T7 builder "$wt1" --past-ask
  assert_contains "$output" "--past-ask needs the id of an unanswered ask"
  run_bin -2 team-worker T0 builder "$wt1" --past-ask q1 -- go
  assert_contains "$output" "--past-ask is not for T0, the load check, which has no asks"

  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "the frontend toolkit, Daniel's own, is refused for every role and for the load check, with nothing started or logged" {
  open_task T7
  local role
  for role in planner builder reviewer ops; do
    run_bin -2 team-worker T7 "$role" "$wt1" --toolkit frontend -- go
    assert_contains "$output" "toolkit 'frontend' is Daniel's own"
    assert_contains "$output" "D1 of T216's report"
  done
  run_bin -2 team-worker T0 planner "$wt1" --toolkit browser --toolkit frontend -- go
  assert_contains "$output" "toolkit 'frontend' is Daniel's own"
  run_bin -2 team-load-check --toolkit frontend
  assert_contains "$output" "toolkit 'frontend' is Daniel's own"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "a task with no Discord thread is refused" {
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "T7 has no Discord thread; open one first with team-thread"
  open_task T8
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "T7 has no Discord thread"
  assert_equal "$(stub_calls claude)" ""
}

@test "a primary checkout or a directory outside git is refused" {
  open_task T7
  # From another directory, so git's relative answers would be read against the wrong one.
  cd "$HOME"
  run_bin -1 team-worker T7 builder "$primary" -- go
  assert_contains "$output" "$primary is a primary checkout, not a linked worktree"
  mkdir "$HOME/plain"
  run_bin -1 team-worker T7 builder "$HOME/plain" -- go
  assert_contains "$output" "$HOME/plain is not a git checkout"
  run_bin -1 team-worker T7 builder "$HOME/missing" -- go
  assert_contains "$output" "$HOME/missing does not exist"
  # A primary checkout however it is spelled (report F6).
  run_bin -1 team-worker T7 builder "$(other_spelling "$primary")" -- go
  assert_contains "$output" "is a primary checkout, not a linked worktree"
  # A worktree of a repository no project registers is no checkout the team works in.
  local loose
  loose=$(make_repo loose)
  git -C "${loose:?}" worktree add -q -b feat/T0-x "$HOME/slots/loose/1"
  run_bin -1 team-worker T0 builder "$HOME/slots/loose/1" -- go
  assert_equal "$output" "team-worker: $HOME/slots/loose/1 is not a git checkout"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "a worktree whose .git file names another git directory is refused for every role before anything is stopped, admitted, logged or started" {
  open_task T7
  local dir role
  dir=$(realpath "$(git -C "${primary:?}" rev-parse --path-format=absolute --git-common-dir)")/worktrees/1
  redirect_worktree_git "$wt1"
  git -C "${wt1:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
  for role in builder planner reviewer; do
    refused_launch "$wt1/.git names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $dir; restore it by hand once you know why it changed: move it aside and write the one line \"gitdir: $dir\" to $wt1/.git, so no session starts there" \
      T7 "$role" "$wt1" -- go
  done
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(stub_calls claude)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  [[ ! -e $TEAM_HOME/tasks/T7/settings.builder.proj.json ]]
  [[ ! -e $HOME/.local/state/agent-team/prompts/T7 ]]
}

@test "every git call a launch makes in the worktree, the fetch and the instructions' reads among them, takes its git directory from the repository's record" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  local sha real dir
  sha=$(origin_files "$primary" CLAUDE.md "PINNED-CLAUDE-MARKER")
  real=$(command -v git)
  mkdir "$BATS_TEST_TMPDIR/git-log"
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "${GIT_DIR-}" "$*" >>"%s"\nexec "%s" "$@"\n' \
    "$BATS_TEST_TMPDIR/git-log/calls" "$real" >"$BATS_TEST_TMPDIR/git-log/git"
  chmod +x "$BATS_TEST_TMPDIR/git-log/git"
  PATH=$BATS_TEST_TMPDIR/git-log:$PATH run_bin -0 team-worker T7 builder "$wt1" -- go
  grep -qxF "# Project instructions: proj, from origin/main at $sha" "$(prompt_file)"
  grep -qxF "PINNED-CLAUDE-MARKER" "$(prompt_file)"
  dir=$(realpath "$(git -C "${primary:?}" rev-parse --path-format=absolute --git-common-dir)")/worktrees/1
  # The fetch, the base's ls-tree and each instruction file's cat-file, at the least.
  grep -F -- "-C $wt1 " "$BATS_TEST_TMPDIR/git-log/calls" | grep -qF ' fetch '
  grep -F -- "-C $wt1 " "$BATS_TEST_TMPDIR/git-log/calls" | grep -qF ' ls-tree '
  grep -F -- "-C $wt1 " "$BATS_TEST_TMPDIR/git-log/calls" | grep -qF ' cat-file '
  assert_equal "$(grep -F -- "-C $wt1 " "$BATS_TEST_TMPDIR/git-log/calls" | grep -vF "$dir|-C $wt1 " || true)" ""
}

@test "the session starts in the worktree with the role's settings, an empty MCP config and the prompt last" {
  open_task T7
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief.md"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- Read your brief "at $TEAM_HOME/tasks/T7/brief.md"
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$wt1"

  local t=$TEAM_HOME/tasks/T7
  assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg prompts "$HOME/.local/state/agent-team/prompts/T7" '["--bg",
    "--setting-sources", "user",
    "--strict-mcp-config", "--mcp-config", "\($t)/mcp.builder.proj.json",
    "--settings", "\($t)/settings.builder.proj.json",
    "--append-system-prompt-file", "\($prompts)/builder.proj.md",
    "--permission-mode", "auto", "--autocompact", "120k", "--name", "T7-builder", "Read your brief at \($t)/brief.md"]')"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$t/mcp.builder.proj.json")" '{"mcpServers":{}}'
}

@test "every planner, builder, reviewer and ops session has the team's MCP server as its own session, a builder's alone told its project and worktree, and is allowed its report tool" {
  open_task T7
  ops_stub
  local role t=$TEAM_HOME/tasks/T7 stem place
  for role in planner builder reviewer ops; do
    place='[]'
    [[ $role != builder ]] || place=$(jq -cn --arg wt "$(realpath "$wt1")" '["--project", "proj", "--worktree", $wt]')
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
      stem=ops
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
      stem=$role.proj
    fi
    assert_equal "$(jq -c .mcpServers.team "$t/mcp.$stem.json")" "$(jq -cn --arg code "$REPO_ROOT" --arg role "$role" --argjson place "$place" \
      '{command: "\($code)/bin/team", args: (["mcp", "--task", "T7", "--session", "T7-\($role)"] + $place)}')"
    jq -e '.permissions.allow | index("mcp__team__report")' "$t/settings.$stem.json" >/dev/null
  done
  # A ticket's builder reports as its own session, from its own worktree.
  ticket_worktree 03
  run_bin -0 team-worker T7 builder "$twt" -- "Read your brief at $(build_brief 03)"
  assert_equal "$(jq -c '.mcpServers.team.args' "$t/mcp.builder.proj--03.json")" \
    "$(jq -cn --arg wt "$(realpath "$twt")" '["mcp", "--task", "T7", "--session", "T7-builder-03", "--project", "proj", "--worktree", $wt]')"
}

@test "a planner, builder or reviewer has the team's server alone, no codegraph call and no word of CodeGraph, though codegraph is on PATH and its index in the worktree" {
  open_task T7
  stub_command codegraph
  stub_script codegraph <<<'jq -cn --arg dir "${!#}" "{initialized: true, projectPath: \$dir}"'
  mkdir "$wt1/.codegraph"
  : >"$wt1/.codegraph/codegraph.db"
  local role t=$TEAM_HOME/tasks/T7
  for role in planner builder reviewer; do
    run_bin -0 --separate-stderr team-worker T7 "$role" "$wt1" -- go
    assert_equal "$role: $(grep -i 'codegraph' <<<"$stderr" || true)" "$role: "
    assert_equal "$role: $(jq -c '.mcpServers | keys' "$t/mcp.$role.proj.json")" "$role: [\"team\"]"
    run -1 grep -iF 'codegraph' "$(prompt_file)"
  done
  assert_equal "$(stub_calls codegraph)" ""
}

@test "a toolkit's server named team is replaced by the launch's built-in one" {
  fake_checkout
  echo '{"mcpServers": {"team": {"command": "kit-team"}, "beta": {"command": "b"}}}' \
    >"$code/toolkits/kit-c/.mcp.json"
  open_task T7
  run_fake T7 planner "$wt1" --toolkit kit-c -- go
  assert_equal "$status" 0
  local mcp=$TEAM_HOME/tasks/T7/mcp.planner.proj.json
  assert_equal "$(jq -c .mcpServers.team "$mcp")" \
    "$(jq -cn --arg code "$code" \
      '{command: "\($code)/bin/team", args: ["mcp", "--task", "T7", "--session", "T7-planner"]}')"
  assert_equal "$(jq -c .mcpServers.beta "$mcp")" '{"command":"b"}'
}

@test "a launch whose built-in servers cannot be rendered dies naming team's last line, with no session started or logged" {
  fake_checkout
  mv "$code/bin/team" "$code/bin/team.real"
  cat >"$code/bin/team" <<'EOF2'
#!/usr/bin/env bash
if [[ $1 == render-config ]]; then
  echo "team: a first line" >&2
  echo "the launcher is not an absolute path" >&2
  exit 1
fi
exec "$(dirname "$0")/team.real" "$@"
EOF2
  chmod +x "$code/bin/team"
  open_task T7
  run_fake T7 planner "$wt1" -- go
  assert_equal "$status" 1
  assert_equal "$(without_no_proc "$output")" "team-worker: could not render the launch's built-in MCP servers: the launcher is not an absolute path"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}


# base_files <repo> <file> <text> [<file> <text>]...: commit each file with its text on the base
# branch main and push it, so origin/main has them; the worktrees keep their own branch's.
base_files() {
  local repo=$1
  shift
  while (($#)); do
    printf '%s\n' "$2" >"$repo/$1"
    git -C "${repo:?}" add -- "$1"
    shift 2
  done
  git -C "${repo:?}" commit -q -m "docs: instructions"
  git -C "${repo:?}" push -q origin main
}

# origin_files <repo> <file> <text> [<file> <text>]...: commit each file with its text on main of
# <repo>'s origin from a clone of its own and push it, as a merge on GitHub lands, so <repo>'s own
# origin/main stays where it stood until something fetches it; prints the new commit.
origin_files() {
  local clone
  clone=$(mktemp -d "$BATS_TEST_TMPDIR/merge.XXXXXX")
  git clone -q "$(git -C "${1:?}" remote get-url origin)" "$clone"
  shift
  while (($#)); do
    printf '%s\n' "$2" >"$clone/$1"
    git -C "${clone:?}" add -- "$1"
    shift 2
  done
  git -C "${clone:?}" commit -q -m "docs: instructions merged on origin"
  git -C "${clone:?}" push -q origin main
  git -C "${clone:?}" rev-parse HEAD
}

# The line a launch of T7's <role> in $wt1 prints when its fetch of origin/main fails, as a regular
# expression, git's reason any text of one line unless one is given: fetch_failed <role> [<reason>]
fetch_failed() {
  echo "^team-worker: could not fetch origin/main in $wt1's repository \\(${2:-[^[:cntrl:]]+}\\), so T7-$1 gets proj's instructions as origin/main last stood here\$"
}

# <text> without confine-session's word that it left /proc out of a write set, which it says on a
# system with no /proc, as a Mac; where there is one, <text> whole: without_no_proc <text>
without_no_proc() {
  if [[ -d /proc ]]; then
    printf '%s\n' "$1"
  else
    grep -vx "confine-session: left /proc out of the .* write set, since it is missing" <<<"$1" || true
  fi
}

# A launch's stderr <stderr> but the lines for the earlier sessions it leaves running, and the one
# without_no_proc drops: notes <stderr>
notes() {
  grep -v '^team-worker: left T7-' <<<"$(without_no_proc "$1")" || true
}

# The system prompt file a launch passed, by its last claude --bg call.
prompt_file() {
  bg_calls | tail -n 1 | jq -r 'index("--append-system-prompt-file") as $i | .[$i + 1]'
}

@test "a planner, builder and reviewer load user settings only, with the project's memory directory and the in-place key; ops keeps its command line" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local role settings
  for role in planner builder reviewer; do
    : >"$STUB_CALLS/claude.log"
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(bg_calls | jq -c '[index("--setting-sources") as $i | .[$i], .[$i + 1]]')" '["--setting-sources","user"]'
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    assert_equal "$(jq -c .worktree "$settings")" '{"bgIsolation":"none"}'
    # By team-config's one definition: the team home's memory/<project>, as ~/... under HOME.
    assert_equal "$(jq -r .autoMemoryDirectory "$settings")" "$TEAM_HOME/memory/proj"
  done
  : >"$STUB_CALLS/claude.log"
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(bg_calls | jq -c 'index("--setting-sources")')" null
  assert_equal "$(bg_calls | jq -r 'index("--append-system-prompt-file") as $i | .[$i + 1]')" "$REPO_ROOT/roles/ops.md"
  settings=$TEAM_HOME/tasks/T7/settings.ops.json
  assert_equal "$(jq -c .worktree "$settings")" '{"bgIsolation":"none"}'
  assert_equal "$(jq -c 'has("autoMemoryDirectory")' "$settings")" false

  # A team home under HOME is named as ~/..., as team-config writes it.
  local moved=$HOME/records
  mv "$TEAM_HOME" "$moved"
  TEAM_HOME=$moved run_bin -0 team-worker T7 builder "$wt1" -- go
  # shellcheck disable=SC2088 # the setting holds the ~ itself, for Claude Code to expand
  assert_equal "$(jq -r .autoMemoryDirectory "$moved/tasks/T7/settings.builder.proj.json")" "~/records/memory/proj"
}

@test "a worker session is given no D-Bus session bus, so its browsers cannot leave its scope, and an ops launch keeps it" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq -r .env.DBUS_SESSION_BUS_ADDRESS "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" disabled:
  done
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(jq '.env | has("DBUS_SESSION_BUS_ADDRESS")' "$TEAM_HOME/tasks/T7/settings.ops.json")" false
}

@test "the system prompt is generated in the machine's state directory: the role, then the base branch's CLAUDE.md and AGENTS.md under the project, the ref and its commit" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  base_files "$primary" CLAUDE.md "BASE-CLAUDE-MARKER" AGENTS.md "BASE-AGENTS-MARKER"
  local sha
  sha=$(git -C "${primary:?}" rev-parse origin/main)
  # The worktree's branch has its own CLAUDE.md, the change a PR would bring.
  echo "WORKTREE-CLAUDE-MARKER" >"$wt1/CLAUDE.md"
  git -C "${wt1:?}" add CLAUDE.md
  git -C "${wt1:?}" commit -q -m "docs: change the instructions"
  local role file
  for role in planner builder reviewer; do
    : >"$STUB_CALLS/claude.log"
    run_bin -0 --separate-stderr team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(notes "$stderr")" ""
    file=$(prompt_file)
    assert_equal "$file" "$HOME/.local/state/agent-team/prompts/T7/$role.proj.md"
    [[ $file != "$TEAM_HOME"/* ]]
    # The role's prompt comes first, whole.
    assert_equal "$(head -n "$(wc -l <"$REPO_ROOT/roles/$role.md")" "$file")" "$(cat "$REPO_ROOT/roles/$role.md")"
    grep -qxF "# Project instructions: proj, from origin/main at $sha" "$file"
    grep -qxF "BASE-CLAUDE-MARKER" "$file"
    grep -qxF "BASE-AGENTS-MARKER" "$file"
    run -1 grep -F "WORKTREE-CLAUDE-MARKER" "$file"
    # CLAUDE.md before AGENTS.md, both after the heading.
    assert_equal "$(grep -nE '^(# Project instructions|BASE-)' "$file" | cut -d: -f2 | cut -c1-12 | tr '\n' ' ')" \
      "# Project in BASE-CLAUDE- BASE-AGENTS- "
  done
  run_bin -0 team-worker --help
  assert_contains "$output" "--setting-sources user"
  assert_contains "$output" "origin/<base>"
}

@test "an identical second file is left out, an @AGENTS.md line stays as text, any other import is named on stderr, and a project with neither file gets no section" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  # Neither file: the role alone, said on stderr.
  git -C "${primary:?}" rm -q CLAUDE.md
  git -C "${primary:?}" commit -q -m "docs: drop the instructions"
  git -C "${primary:?}" push -q origin main
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$stderr" "team-worker: proj has no CLAUDE.md or AGENTS.md at origin/main ($(git -C "${primary:?}" rev-parse origin/main)), so T7-builder gets no project instructions"
  assert_equal "$(cat "$(prompt_file)")" "$(cat "$REPO_ROOT/roles/builder.md")"

  # Two copies: the second is left out, and a line says so.
  base_files "$primary" CLAUDE.md "SAME-MARKER" AGENTS.md "SAME-MARKER"
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(notes "$stderr")" ""
  assert_equal "$(grep -cxF SAME-MARKER "$(prompt_file)")" 1
  grep -qF '`AGENTS.md` at `origin/main` is the same file as `CLAUDE.md`, so it is given once.' "$(prompt_file)"

  # An @AGENTS.md line is the file that follows; any other import line is not inlined, outside a
  # code fence.
  base_files "$primary" CLAUDE.md $'# Proj\n@AGENTS.md\n  @docs/rules.md\n```\n@not/an/import.md\n```\nmail me @ home' \
    AGENTS.md $'AGENTS-MARKER\n@./CLAUDE.md\n@~/.claude/mine.md\n@./'
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(notes "$stderr")" "team-worker: proj's CLAUDE.md at origin/main imports @docs/rules.md (line 3), which is not inlined: T7-builder reads that line as text
team-worker: proj's AGENTS.md at origin/main imports @~/.claude/mine.md (line 3), which is not inlined: T7-builder reads that line as text
team-worker: proj's AGENTS.md at origin/main imports @./ (line 4), which is not inlined: T7-builder reads that line as text"
  grep -qxF "@AGENTS.md" "$(prompt_file)"
  grep -qxF "AGENTS-MARKER" "$(prompt_file)"

  # An @AGENTS.md with no AGENTS.md to follow is named too.
  git -C "${primary:?}" rm -q AGENTS.md
  git -C "${primary:?}" commit -q -m "docs: drop AGENTS.md"
  git -C "${primary:?}" push -q origin main
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_contains "$(notes "$stderr")" "team-worker: proj's CLAUDE.md at origin/main imports @AGENTS.md (line 2), which is not inlined"
}

# base_link <repo> <link> <target>: commit the symbolic link <link> to <target> on the base branch
# main and push it.
base_link() {
  ln -sfn -- "$3" "$1/$2"
  git -C "${1:?}" add -- "$2"
  git -C "${1:?}" commit -q -m "docs: link $2"
  git -C "${1:?}" push -q origin main
}

@test "a root CLAUDE.md or AGENTS.md that links to the other is given once with nothing on stderr; a link inside the base is followed, one leaving it or to no file is named" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  # Conventioner's shape: CLAUDE.md a link to AGENTS.md.
  base_files "$primary" AGENTS.md "LINKED-MARKER"
  base_link "$primary" CLAUDE.md AGENTS.md
  local role file
  for role in planner builder reviewer; do
    : >"$STUB_CALLS/claude.log"
    run_bin -0 --separate-stderr team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(notes "$stderr")" ""
    file=$(prompt_file)
    assert_equal "$(grep -cxF LINKED-MARKER "$file")" 1
    grep -qxF 'Contents of `CLAUDE.md` at `origin/main`, a symbolic link to `AGENTS.md`:' "$file"
    grep -qF '`AGENTS.md` at `origin/main` is the same file as `CLAUDE.md`, so it is given once.' "$file"
  done

  # The other way round: AGENTS.md a link to CLAUDE.md.
  git -C "${primary:?}" rm -q CLAUDE.md AGENTS.md
  base_files "$primary" CLAUDE.md "OTHER-WAY-MARKER"
  base_link "$primary" AGENTS.md ./CLAUDE.md
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(notes "$stderr")" ""
  assert_equal "$(grep -cxF OTHER-WAY-MARKER "$(prompt_file)")" 1
  grep -qF '`AGENTS.md` at `origin/main` is the same file as `CLAUDE.md`, so it is given once.' "$(prompt_file)"

  # A link to a file elsewhere in the base is given that file's text, as the base has it.
  git -C "${primary:?}" rm -q CLAUDE.md AGENTS.md
  mkdir -p "$primary/docs"
  base_files "$primary" docs/instructions.md "DOCS-MARKER"
  base_link "$primary" CLAUDE.md docs/../docs/instructions.md
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(notes "$stderr")" ""
  grep -qxF DOCS-MARKER "$(prompt_file)"
  grep -qxF 'Contents of `CLAUDE.md` at `origin/main`, a symbolic link to `docs/instructions.md`:' "$(prompt_file)"

  # A link that leaves the repository, or names no file of the base, is not followed.
  local target sha
  for target in ../outside.md /etc/hostname missing.md docs; do
    base_link "$primary" CLAUDE.md "$target"
    sha=$(git -C "${primary:?}" rev-parse origin/main)
    : >"$STUB_CALLS/claude.log"
    run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
    case $target in
      ../* | /*) assert_contains "$(notes "$stderr")" "team-worker: proj's CLAUDE.md at origin/main is a symbolic link to $target, outside the repository, so T7-builder is not given it" ;;
      *) assert_contains "$(notes "$stderr")" "team-worker: proj's CLAUDE.md at origin/main is a symbolic link to $target, which is no file at origin/main, so T7-builder is not given it" ;;
    esac
    assert_contains "$(notes "$stderr")" "team-worker: proj has no CLAUDE.md or AGENTS.md at origin/main ($sha), so T7-builder gets no project instructions"
    run -1 grep -F DOCS-MARKER "$(prompt_file)"
  done
}

@test "a launch after origin's base moved reads the new instructions under the new commit, with no fetch in the primary checkout" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  base_files "$primary" CLAUDE.md "OLD-CLAUDE-MARKER"
  local old sha role
  old=$(git -C "${primary:?}" rev-parse origin/main)
  for role in planner builder reviewer; do
    sha=$(origin_files "$primary" CLAUDE.md "NEW-CLAUDE-MARKER-$role")
    assert_equal "$(git -C "${primary:?}" rev-parse origin/main)" "$old"
    : >"$STUB_CALLS/claude.log"
    run_bin -0 --separate-stderr team-worker T7 "$role" "$wt1" -- go
    assert_equal "$output" "4f2a9c1e"
    assert_equal "$(notes "$stderr")" ""
    grep -qxF "# Project instructions: proj, from origin/main at $sha" "$(prompt_file)"
    grep -qxF "NEW-CLAUDE-MARKER-$role" "$(prompt_file)"
    run -1 grep -F "OLD-CLAUDE-MARKER" "$(prompt_file)"
    assert_equal "$(git -C "${primary:?}" rev-parse origin/main)" "$sha"
    old=$sha
  done
}

@test "instruction files a merge added on origin alone are given, and the launch does not say the project has none" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  # The base as the primary checkout last fetched it has neither file.
  git -C "${primary:?}" rm -q CLAUDE.md
  git -C "${primary:?}" commit -q -m "docs: drop the instructions"
  git -C "${primary:?}" push -q origin main
  assert_equal "$(git -C "${primary:?}" ls-tree --name-only origin/main -- CLAUDE.md AGENTS.md)" ""
  local sha
  sha=$(origin_files "$primary" CLAUDE.md "MERGED-CLAUDE-MARKER" AGENTS.md "MERGED-AGENTS-MARKER")
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$stderr" ""
  grep -qxF "# Project instructions: proj, from origin/main at $sha" "$(prompt_file)"
  grep -qxF "MERGED-CLAUDE-MARKER" "$(prompt_file)"
  grep -qxF "MERGED-AGENTS-MARKER" "$(prompt_file)"
}

@test "a fetch that fails is said on stderr, and the launch goes on with origin/<base> as last fetched" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  base_files "$primary" CLAUDE.md "LAST-FETCHED-MARKER"
  local sha
  sha=$(git -C "${primary:?}" rev-parse origin/main)
  origin_files "$primary" CLAUDE.md "UNREACHED-MARKER" >/dev/null
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/no-repository"
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  # Git ends on a hint here ("and the repository exists."), and the reason is its last fatal: line.
  [[ $stderr =~ $(fetch_failed builder 'fatal: [^[:cntrl:]]+') ]] || assert_equal "$stderr" "the fetch line alone, its reason git's fatal: line"
  grep -qxF "# Project instructions: proj, from origin/main at $sha" "$(prompt_file)"
  grep -qxF "LAST-FETCHED-MARKER" "$(prompt_file)"
  run -1 grep -F "UNREACHED-MARKER" "$(prompt_file)"
  assert_equal "$(launches | jq -r .role)" builder
}

@test "an origin/<base> the worktree's repository lacks and cannot fetch refuses the launch after the fetch line, nothing started, stopped or logged" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  # Origin still answers, so the fetch brings a deleted ref back and the launch goes.
  git -C "${primary:?}" update-ref -d refs/remotes/origin/main
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- go
  assert_equal "$(without_no_proc "$stderr")" ""
  git -C "${primary:?}" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null

  rm -r -- "${TEAM_HOME:?}/tasks/T7" "${HOME:?}/.local/state/agent-team/prompts/T7"
  sed -i '/"event":"launch"/d' "$TEAM_HOME/ledger.jsonl"
  : >"$STUB_CALLS/claude.log"
  git -C "${primary:?}" update-ref -d refs/remotes/origin/main
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/no-repository"
  run_bin -1 team-worker T7 reviewer "$wt1" -- go
  assert_equal "${#lines[@]}" 2
  [[ ${lines[0]} =~ $(fetch_failed reviewer) ]] || assert_equal "${lines[0]}" "the fetch line"
  assert_equal "${lines[1]}" "team-worker: $wt1's repository has no origin/main, where proj's instructions for T7-reviewer come from: fetch it (git -C $wt1 fetch origin main) and launch again"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $TEAM_HOME/tasks/T7/settings.reviewer.proj.json ]]
  [[ ! -e $HOME/.local/state/agent-team/prompts/T7 ]]
}

# code_worktree: a worktree, $HOME/slots/loose/1 on feat/T0-x, of a code checkout of the test's own
# (code_checkout of make_repo loose, on main), which run_bin then runs from: a repository whose
# worktrees the scripts trust though no project registers it, so a launch there has no project.
code_worktree() {
  code_checkout "$(make_repo loose)"
  git -C "${CODE_CHECKOUT:?}" worktree add -q -b feat/T0-x "$HOME/slots/loose/1"
}

@test "an ops launch and a launch with no project fetch nothing" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local old loose
  old=$(git -C "${primary:?}" rev-parse origin/main)
  origin_files "$primary" CLAUDE.md "MOVED-MARKER" >/dev/null
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(git -C "${primary:?}" rev-parse origin/main)" "$old"

  code_worktree
  old=$(git -C "${CODE_CHECKOUT:?}" rev-parse origin/main)
  origin_files "$CODE_CHECKOUT" CLAUDE.md "LOOSE-MOVED-MARKER" >/dev/null
  run_bin -0 team-worker T0 planner "$HOME/slots/loose/1" -- go
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse origin/main)" "$old"
}

@test "a launch with no project gets no memory directory and no project instructions, said on stderr, and a team server told no project or worktree" {
  code_worktree
  base_files "$CODE_CHECKOUT" CLAUDE.md "LOOSE-MARKER"
  run_bin -0 --separate-stderr team-worker T0 planner "$HOME/slots/loose/1" -- go
  assert_equal "$(without_no_proc "$stderr")" "team-worker: $HOME/slots/loose/1 is a worktree of $CODE_CHECKOUT, which is no registered project's primary checkout in projects.toml, so T0-planner gets no project instructions and no memory directory"
  assert_equal "$(jq -c 'has("autoMemoryDirectory")' "$TEAM_HOME/tasks/T0/settings.planner.json")" false
  assert_equal "$(jq -c .worktree "$TEAM_HOME/tasks/T0/settings.planner.json")" '{"bgIsolation":"none"}'
  assert_equal "$(jq -c .mcpServers.team.args "$TEAM_HOME/tasks/T0/mcp.planner.json")" '["mcp","--task","T0","--session","T0-planner"]'
  assert_equal "$(prompt_file)" "$HOME/.local/state/agent-team/prompts/T0/planner.md"
  assert_equal "$(cat "$(prompt_file)")" "$(cat "$REPO_ROOT/roles/planner.md")"
}

@test "a prompt naming a brief that is missing or unreadable, or saying 'your brief' with none, is refused: nothing started or logged" {
  open_task T7
  # The empty path a failed pipe into the prompt leaves.
  run_bin -1 team-worker T7 builder "$wt1" -- "Read your brief at "
  assert_contains "$output" "the prompt says 'your brief' but names no brief*.md file"
  run_bin -1 team-worker T7 builder "$wt1" -- "Read YOUR BRIEF and go"
  assert_contains "$output" "names no brief*.md file"
  run_bin -1 team-worker T7 builder "$wt1" -- "Read your brief at ~/x/tasks/T1/brief-nope.md."
  assert_contains "$output" "the prompt's brief $HOME/x/tasks/T1/brief-nope.md does not exist or cannot be read"
  # A relative path is the worktree's, where the session reads it.
  run_bin -1 team-worker T7 builder "$wt1" -- "Read your brief at brief.md"
  assert_contains "$output" "the prompt's brief $wt1/brief.md does not exist or cannot be read"
  # An ops prompt, the brief's text, is checked the same way.
  run_bin -1 team-worker T7 builder "$wt1" -- "$(printf '# T7 brief (ops)\nSee `%s` first.\n' "$TEAM_HOME/tasks/T7/brief-gone.md")"
  assert_contains "$output" "$TEAM_HOME/tasks/T7/brief-gone.md does not exist or cannot be read"
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief.md"
  chmod 000 "$TEAM_HOME/tasks/T7/brief.md"
  run_bin -1 team-worker T7 builder "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief.md"
  assert_contains "$output" "$TEAM_HOME/tasks/T7/brief.md does not exist or cannot be read"
  # A directory named like a brief is no brief either.
  mkdir "$TEAM_HOME/tasks/T7/brief-dir.md"
  run_bin -1 team-worker T7 builder "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-dir.md"
  assert_contains "$output" "brief-dir.md does not exist or cannot be read"
  chmod 644 "$TEAM_HOME/tasks/T7/brief.md"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $TEAM_HOME/tasks/T7/settings.builder.proj.json ]]
}

@test "a launch logs the brief its prompt names under the task's directory, and none for a prompt naming none" {
  open_task T7
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief-rereview-3.md"
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-rereview-3.md"
  assert_equal "$(without_no_proc "$output")" "4f2a9c1e"
  assert_equal "$(bg_calls | jq -r last)" "Read your brief at $TEAM_HOME/tasks/T7/brief-rereview-3.md"
  assert_equal "$(launches)" "$(jq -cn --arg wt "$wt1" --arg a "$(admitted_id)" '{task: "T7", event: "launch", role: "reviewer",
    session: "4f2a9c1e", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T7-task", machine: "home-pc", admission: $a,
    category: "reviewer", model: "default", model_from: "default", effort: "default", effort_from: "default", brief: "brief-rereview-3"}')"
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  # An ops-shaped prompt, the brief's own text, names no brief.
  run_bin -0 team-worker T7 builder "$wt1" -- "$(printf '# T7 brief (ops): a request\nAnswer the request, then stop.\n')"
  assert_equal "$(launches | jq -c 'has("brief")')" "false"
}

@test "a launch logs the template its brief's record names, so a verify is counted as one; a brief with no record logs none" {
  open_task T7
  mkdir -p "$TEAM_HOME/tasks/T7"
  # team-brief writes each brief's record beside it; a verify's brief is named rereview-<k>.
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief-rereview-3.md"
  echo '{"template":"verify","project":"proj","values":{"head":"abc"}}' >"$TEAM_HOME/tasks/T7/brief-rereview-3.json"
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-rereview-3.md"
  assert_equal "$(launches | jq -c '{brief, template}')" '{"brief":"brief-rereview-3","template":"verify"}'
  # A brief written by hand has no record, and one whose record cannot be read names no
  # template: each launches as before, logging none, the second with a warning.
  local record
  for record in none '{"template":' '{"project":"proj"}'; do
    : >"$TEAM_HOME/ledger.jsonl"
    open_task T7
    rm -f "$TEAM_HOME/tasks/T7/brief-rereview-3.json"
    [[ $record == none ]] || printf '%s\n' "$record" >"$TEAM_HOME/tasks/T7/brief-rereview-3.json"
    run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-rereview-3.md"
    assert_equal "$(launches | jq -c '{brief, has: has("template")}')" '{"brief":"brief-rereview-3","has":false}'
    if [[ $record == '{"template":' ]]; then
      assert_contains "$stderr" "team-worker: warning: $TEAM_HOME/tasks/T7/brief-rereview-3.json is no brief record team-brief writes, so the launch logs no template"
    else
      [[ $stderr != *"brief record"* ]]
    fi
  done
}

@test "a brief named with ~/, \$HOME or trailing punctuation is found; another task's brief launches with no brief logged" {
  open_task T7
  mkdir -p "$TEAM_HOME/tasks/T7" "$TEAM_HOME/tasks/T8"
  echo "seven" >"$TEAM_HOME/tasks/T7/brief-build-02.md"
  echo "eight" >"$TEAM_HOME/tasks/T8/brief.md"
  # The team home as a path from HOME (the sandbox's is beside it: ../team).
  local rel
  rel=$(realpath --relative-to="$HOME" "$TEAM_HOME")
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief at ~/$rel/tasks/T7/brief-build-02.md."
  assert_equal "$(launches | jq -r .brief)" "brief-build-02"
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  # shellcheck disable=SC2016 # the prompt names $HOME as written
  run_bin -0 team-worker T7 builder "$wt1" -- 'Read your brief ($HOME/'"$rel"'/tasks/T7/brief-build-02.md),'
  assert_equal "$(launches | jq -r .brief)" "brief-build-02"
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief \`\${HOME}/$rel/tasks/T7/brief-build-02.md\`;"
  assert_equal "$(launches | jq -r .brief)" "brief-build-02"
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief at \"$TEAM_HOME/tasks/T8/brief.md\"."
  assert_equal "$(launches | jq -c 'has("brief")')" "false"
  run_bin -0 team-log --check
}

@test "team-log --check accepts a launch's brief, and --help says what team-worker checks and logs" {
  open_task T7
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief.md"
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief.md"
  assert_equal "$(launches | jq -r .brief)" "brief"
  run_bin -0 team-log --check
  # A brief that is not a string is refused.
  local bad
  bad=$(jq -c 'select(.event == "launch") | .brief = 3' "$TEAM_HOME/ledger.jsonl")
  echo "$bad" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "brief"
  run_bin -0 team-worker --help
  assert_contains "$output" "your brief"
  assert_contains "$output" "brief*.md"
  assert_contains "$output" "logs it as brief"
}

@test "role settings are layered on the worker settings, permission and hook lists concatenated" {
  fake_checkout
  open_task T7
  # The route's variables are its own test's.
  unrouted
  run_fake T7 planner "$wt1" -- go
  assert_equal "$status" "0"
  # A planner is write-confined, so its env adds its session directory's two programs, the
  # session tmp, no rustup install and the tools' folders to the files' own.
  assert_equal "$(jq -cS . "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" "$(jq -cnS --arg code "$code" --arg memory "$TEAM_HOME/memory/proj" \
    --argjson tools "$(tool_env_of T7)" \
    --arg dir "$HOME/.config/agent-team/confine/T7/planner.proj" --arg tmp "$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7" '{
    autoMemoryDirectory: $memory, worktree: {bgIsolation: "none"},
    disableClaudeAiConnectors: true, env: {A: "worker", B: "planner", CLAUDE_CODE_SHELL: "\($dir)/bash",
      CLAUDE_CODE_SHELL_PREFIX: "\($dir)/bash", RUSTUP_AUTO_INSTALL: "0", CLAUDE_CODE_TMPDIR: $tmp,
      CHROME_DEVTOOLS_AXI_MCP_PATH: "\($dir)/chrome-devtools-mcp.mjs"},
    permissions: {deny: ["Bash(git clean*)", "Bash(gh pr merge*)", "Bash(git push*)"], allow: ["Read", "Edit"]},
    hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "\($code)/bin/hooks/w"}]},
        {hooks: [{type: "command", command: "\($code)/bin/hooks/x \($code)"}]}],
      Stop: [{hooks: [{type: "command", command: "s"}]}]}} | .env += $tools')"
}

@test "role autoMode lists are concatenated on the worker settings' own, \"\$defaults\" kept once where it first stands" {
  fake_checkout
  jq '.autoMode = {environment: ["$defaults", "shared fact"], soft_deny: ["$defaults"]}' "$code/settings/worker.json" >"$code/w.json"
  mv "$code/w.json" "$code/settings/worker.json"
  jq '.autoMode = {environment: ["$defaults", "planner fact at @TEAM_CODE@"], allow: ["$defaults", "planner allow"]}' \
    "$code/settings/planner.json" >"$code/p.json"
  mv "$code/p.json" "$code/settings/planner.json"
  open_task T7
  run_fake T7 planner "$wt1" -- go
  assert_equal "$status" 0
  assert_equal "$(jq -cS .autoMode "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" "$(jq -cnS --arg code "$code" '{
    environment: ["$defaults", "shared fact", "planner fact at \($code)"],
    soft_deny: ["$defaults"], allow: ["$defaults", "planner allow"]}')"

  # With no autoMode in either file, the settings have none.
  fake_checkout
  run_fake T7 planner "$wt1" -- go
  assert_equal "$(jq -c 'has("autoMode")' "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" false
}

@test "every role's generated settings hold the worker settings' autoMode lines, \"\$defaults\" once per list" {
  open_task T7
  ops_stub
  local role settings
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    settings=$(generated settings "$role")
    # Each line as the worker settings have it, a line with a registry fact rendered.
    assert_equal "$(jq -c --slurpfile w "$REPO_ROOT/settings/worker.json" '
      [.autoMode.environment, $w[0].autoMode.environment] | transpose
      | all(.[]; (.[1] | test("@PROJECT_[A-Z]+@")) or .[0] == .[1])' "$settings")" true
    assert_equal "$(jq -c '[.autoMode[] | map(select(. == "$defaults")) | length] | unique' "$settings")" '[1]'
    assert_equal "$(jq -c '[.autoMode.environment[] | select(test("@[A-Z_]+@"))]' "$settings")" '[]'
    assert_equal "$(jq '.autoMode.environment | length' "$settings")" \
      "$(jq '.autoMode.environment | length' "$REPO_ROOT/settings/worker.json")"
  done
}

@test "a launched reviewer's and planner's settings carry the five-minute prompt cache, the others' the one-hour" {
  open_task T7
  ops_stub
  local role
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    case $role in
      planner | reviewer) assert_equal "$(jq -c .promptCacheTtl "$(generated settings "$role")")" '"5m"' ;;
      *) assert_equal "$(jq -c .promptCacheTtl "$(generated settings "$role")")" '"1h"' ;;
    esac
  done
}

# The line a worker's autoMode.environment gains on the worker login <login>.
login_line() {
  echo "This session's GitHub login is $1, an account that pushes branches and opens pull requests; merging is team-merge's."
}

@test "on the worker login, a planner's, builder's and reviewer's settings take its variables and its autoMode line" {
  code_checkout
  worker_login_on team-bot-a
  open_task T7
  local role settings
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$(generated settings "$role")
    assert_equal "$(jq -c '.env | with_entries(select(.key | test("^(GH|GITHUB)_")))' "$settings")" \
      "$(jq -cn --arg dir "$HOME/.config/agent-team/gh-worker" '{GH_CONFIG_DIR: $dir, GH_TOKEN: "", GITHUB_TOKEN: ""}')"
    # The worker settings' own env stays beside them.
    assert_equal "$(jq -r .env.AGENT_TEAM_ROLE "$settings")" "$role"
    assert_equal "$(jq -r '.autoMode.environment[-1]' "$settings")" "$(login_line team-bot-a)"
    assert_equal "$(jq -r --arg line "$(login_line team-bot-a)" '[.autoMode.environment[] | select(. == $line)] | length' "$settings")" 1
  done
  # The variables come from the library's worker_login_env, never spelled in the launcher.
  run grep -cE 'GH_CONFIG_DIR|GH_TOKEN|GITHUB_TOKEN' "$CODE_CHECKOUT/bin/team-worker"
  assert_equal "$output" 0
}

@test "with the worker login off, the settings are those of the login on less its variables and its line" {
  code_checkout
  open_task T7
  local role off on
  for role in planner builder reviewer; do
    worker_login_off
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    off=$(cat "$(generated settings "$role")")
    assert_equal "$(jq -c '[.env | keys[] | select(test("^(GH|GITHUB)_"))]' <<<"$off")" '[]'
    assert_equal "$(jq -c '[.autoMode.environment[] | select(test("GitHub login"))]' <<<"$off")" '[]'
    worker_login_on
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    on=$(cat "$(generated settings "$role")")
    assert_equal "$(jq --arg line "$(login_line team-worker-bot)" \
      'del(.env.GH_CONFIG_DIR, .env.GH_TOKEN, .env.GITHUB_TOKEN) | .autoMode.environment -= [$line]' <<<"$on")" \
      "$(jq . <<<"$off")"
  done
}

@test "a worker login named but not on this machine refuses the launch before the lease, the settings or the session" {
  code_checkout
  worker_login_on
  open_task T7
  # With no lease held, a launch the login lets through is refused for the lease instead.
  run_bin -0 team lease release
  : >"$STUB_CALLS/claude.log"
  local dir=$HOME/.config/agent-team/gh-worker shown=\~/.config/agent-team/gh-worker role reason
  for reason in "$shown/hosts.yml is mode 644, not 600" "$shown/hosts.yml is empty" \
    "$shown/hosts.yml is missing" "$shown is missing"; do
    worker_login_on
    case $reason in
      *644*) chmod 644 "$dir/hosts.yml" ;;
      *empty) : >"$dir/hosts.yml" ;;
      *hosts.yml\ is\ missing) rm -f "$dir/hosts.yml" ;;
      *) rm -f "$dir/hosts.yml" && rmdir "$dir" ;;
    esac
    for role in planner builder reviewer; do
      refused_launch "the worker login team-worker-bot is not on this machine ($reason): Daniel's team-secrets restore brings it (the secret worker-github-login)" \
        T7 "$role" "$wt1" -- go
      [[ ! -e $(generated settings "$role") ]]
    done
  done
  assert_equal "$(stub_calls claude)" ""
  # T0, the load check, which asks for no lease, is refused the same way.
  refused_launch "the worker login team-worker-bot is not on this machine ($shown is missing): Daniel's team-secrets restore brings it (the secret worker-github-login)" \
    T0 builder "$wt1" -- go
  assert_equal "$(stub_calls claude)" ""
}

@test "a malformed bin/lib/worker-login refuses the launch with the reader's message" {
  code_checkout
  worker_login_on
  open_task T7
  local role
  printf 'login=a\nlogin=b\n' >"$CODE_CHECKOUT/bin/lib/worker-login"
  for role in planner builder reviewer; do
    refused_launch "$CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line" T7 "$role" "$wt1" -- go
    [[ ! -e $(generated settings "$role") ]]
  done
  assert_equal "$(stub_calls claude)" ""
}

@test "an ops launch gets no worker login and is not refused for one" {
  code_checkout
  worker_login_on
  # No login's file: only a planner's, builder's or reviewer's launch reads it.
  rm -f "$HOME/.config/agent-team/gh-worker/hosts.yml"
  open_task T7
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  local settings
  settings=$(generated settings ops)
  assert_equal "$(jq -c '[.env | keys[] | select(test("^(GH|GITHUB)_"))]' "$settings")" '[]'
  assert_equal "$(jq -c '[.autoMode.environment[] | select(test("GitHub login"))]' "$settings")" '[]'
}

@test "the autoMode lines state the registry's projects: repositories, visibility and base branches" {
  registry --first 'visibility = "private"' proj other
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'
[third]
repo = "someone/Third"
path = "elsewhere/third"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["slots/third/1"] }
TOML
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- go
  local settings=$TEAM_HOME/tasks/T7/settings.builder.proj.json
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Source control**"))' "$settings")" \
    "**Source control**: the team's repositories are on GitHub: its team home, Chan-Software-Services/agent-team-records (~/agent-team-records: the ledger, plans, briefs and memory), and the projects it works on, owner/proj (primary checkout ~/projects/proj), owner/other (primary checkout ~/projects/other) and someone/Third (primary checkout ~/elsewhere/third). agent-team is the team's own code, and no-mistakes is Daniel's fork of the gate, whose pull requests from the team go to the fork itself, never upstream."
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Repository visibility**"))' "$settings")" \
    "**Repository visibility**: other and Third are public, so whatever reaches them is published; proj is private; agent-team-records, the team home, is private."
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Default / protected branches**")) | split(";")[0]' "$settings")" \
    "**Default / protected branches**: the base branch is main for proj and other, and dev for Third"
  # Each repository's own origin, its owner from the registry, another owner's too.
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Trusted repo**"))' "$settings")" \
    "**Trusted repo**: a worker's working directory is a linked git worktree of one of those repositories, on its task's branch, with origin at that repository on GitHub: github.com/owner/proj, github.com/owner/other or github.com/someone/Third; the task's work leaves it as pushes of that branch and one pull request to the project's base branch."

  # One project: one public repository, one base branch.
  registry proj
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Repository visibility**"))' "$settings")" \
    "**Repository visibility**: proj is public, so whatever reaches it is published; agent-team-records, the team home, is private."
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Default / protected branches**")) | split(";")[0]' "$settings")" \
    "**Default / protected branches**: the base branch is main for proj"
  assert_equal "$(jq -r '.autoMode.environment[] | select(startswith("**Trusted repo**")) | split(";")[0]' "$settings")" \
    "**Trusted repo**: a worker's working directory is a linked git worktree of one of those repositories, on its task's branch, with origin at that repository on GitHub: github.com/owner/proj"
}

@test "every role's settings run the fence and command guard hooks on Bash and the session records guard on Read, Grep, Glob and Bash; the planner's and reviewer's add the edit hook" {
  open_task T7
  local role settings
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | [.command] + .args | join(" ")' "$settings")" \
      "$REPO_ROOT/bin/team guard fence
$REPO_ROOT/bin/hooks/command-guard"
    assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Read|Grep|Glob|Bash") | .hooks[].command' "$settings")" \
      "$REPO_ROOT/bin/hooks/session-records-guard"
    if [[ $role == builder ]]; then
      assert_equal "$(jq '.hooks.PreToolUse | length' "$settings")" 2
    else
      assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Edit|Write|MultiEdit|NotebookEdit|Bash") | .hooks[].command' "$settings")" \
        "$REPO_ROOT/bin/hooks/scratch-only-edits"
      assert_equal "$(jq '.hooks.PreToolUse | length' "$settings")" 3
    fi
    assert_equal "$(jq -r '.permissions.deny | index("Bash(gh pr merge*)") != null' "$settings")" true
    # The file checkpoints and Claude Code's cache are the session records guard's, with no deny
    # rule beside it.
    assert_equal "$(jq -c '.permissions.deny | map(select(test("file-history|claude-cli-nodejs")))' "$settings")" '[]'
  done
  [[ -x $REPO_ROOT/bin/hooks/scratch-only-edits && -x $REPO_ROOT/bin/team && -x $REPO_ROOT/bin/hooks/command-guard &&
    -x $REPO_ROOT/bin/hooks/session-records-guard ]]
}

@test "every role's generated settings keep onFailure block and the timeout on each PreToolUse guard hook" {
  open_task T7
  ops_stub
  local role settings expected
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    settings=$(generated settings "$role")
    expected="team guard fence block 60
command-guard block 60
session-records-guard block 60"
    case $role in
      planner | reviewer) expected+=$'\nscratch-only-edits block 30' ;;
      ops) expected+=$'\nscratch-only-edits block 30\nops-log block 30' ;;
    esac
    assert_equal "$(jq -r '.hooks.PreToolUse[].hooks[] | "\(if (.command | endswith("/bin/team")) then [.command | ltrimstr("'"$REPO_ROOT"'/bin/")] + .args | join(" ") else .command | ltrimstr("'"$REPO_ROOT"'/bin/hooks/") end) \(.onFailure) \(.timeout)"' "$settings" | sort)" \
      "$(sort <<<"$expected")"
    # The write hook holds ops to its one file, and planners and reviewers to .scratch/.
    case $role in
      planner | reviewer) expected='[]' ;;
      ops) expected='[".scratch/answer.md"]' ;;
      *) expected='' ;;
    esac
    assert_equal "$(jq -c '.hooks.PreToolUse[].hooks[] | select(.command | endswith("/scratch-only-edits")) | .args' "$settings")" "$expected"
  done
}

@test "toolkits add their plugin directories and only their MCP servers" {
  fake_checkout
  open_task T7
  run_fake T7 planner "$wt1" --toolkit kit-a --toolkit kit-b --toolkit kit-c -- go
  assert_equal "$status" "0"
  assert_equal "$(jq -cS "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.planner.proj.json")" \
    '{"mcpServers":{"alpha":{"command":"a"},"beta":{"command":"b"},"gamma":{"command":"c"}}}'
  assert_equal "$(bg_calls | jq -c '[index("--plugin-dir") as $i | .[$i:$i + 6]]')" \
    "$(jq -cn --arg k "$code/toolkits" '[["--plugin-dir", "\($k)/kit-a", "--plugin-dir", "\($k)/kit-b", "--plugin-dir", "\($k)/kit-c"]]')"
  assert_equal "$(launches | jq -c .toolkits)" '["kit-a","kit-b","kit-c","look"]'
}

# kit_role <kit> <role> <text>: the fake checkout's toolkit <kit> gives <role> the duty <text>, as
# toolkits/<kit>/roles/<role>.md under its toolkit's heading.
kit_role() {
  mkdir -p "$code/toolkits/$1/roles"
  printf '## The %s toolkit\n\n%s\n' "$1" "$3" >"$code/toolkits/$1/roles/$2.md"
}

@test "each launch toolkit's role file follows the role's prompt, in the launch's toolkit order and once each, before the project's instructions; a toolkit with none adds nothing" {
  fake_checkout
  open_task T7
  kit_role kit-a planner "- KIT-A-PLANNER-DUTY"
  kit_role kit-c planner "- KIT-C-PLANNER-DUTY"
  # kit-b has a duty for the builder alone, so the planner gets nothing of it.
  kit_role kit-b builder "- KIT-B-BUILDER-DUTY"
  run_fake T7 planner "$wt1" --toolkit kit-c --toolkit kit-b --toolkit kit-a --toolkit kit-c -- go
  assert_equal "$status" 0
  assert_equal "$(launches | jq -c .toolkits)" '["kit-c","kit-b","kit-a","kit-c","look"]'
  local file sha
  file=$(prompt_file)
  sha=$(git -C "${primary:?}" rev-parse origin/main)
  assert_equal "$(sed -n '1,/^# Project instructions/p' "$file")" "You plan.

## The kit-c toolkit

- KIT-C-PLANNER-DUTY

## The kit-a toolkit

- KIT-A-PLANNER-DUTY

# Project instructions: proj, from origin/main at $sha"
  grep -qxF "# proj" "$file"
  run -1 grep -F "KIT-B-BUILDER-DUTY" "$file"
}

@test "a toolkit's role file reaches a project whose base has no CLAUDE.md or AGENTS.md" {
  fake_checkout
  open_task T7
  kit_role kit-a planner "- KIT-A-PLANNER-DUTY"
  git -C "${primary:?}" rm -q CLAUDE.md
  git -C "${primary:?}" commit -q -m "docs: drop the instructions"
  git -C "${primary:?}" push -q origin main
  run_fake T7 planner "$wt1" --toolkit kit-a -- go
  assert_equal "$status" 0
  assert_equal "$(cat "$(prompt_file)")" "You plan.

## The kit-a toolkit

- KIT-A-PLANNER-DUTY"
}

@test "a toolkit's role file that cannot be read refuses the launch for its system prompt, starting no session and logging nothing" {
  fake_checkout
  open_task T7
  mkdir -p "$code/toolkits/kit-a/roles/planner.md"
  local logged
  logged=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_fake T7 planner "$wt1" --toolkit kit-a -- go
  assert_equal "$status" 1
  assert_contains "$output" "team-worker: could not write T7-planner's system prompt $HOME/.local/state/agent-team/prompts/T7/planner.proj.md"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$logged"
}

@test "a session that started without its prompt, or printed no id, is refused and not logged" {
  open_task T7
  rm "$STUB_FIXTURES/claude.sh"
  stub_reply claude "Started background session 4f2a9c1e. It is waiting: send a prompt to start."
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "the session started without its prompt"
  stub_reply claude "Something went wrong"
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "could not read the session id from: Something went wrong"
  assert_equal "$(launches)" ""
}

@test "a launch whose append teamd warns of still prints its session's id on a stderr that is a pipe nobody reads any more, and an append that fails still ends the launch" {
  local teamd fifo=$BATS_TEST_TMPDIR/stderr.fifo
  # A teamd that says a line on stderr for an append and then makes it, as teamd says a lifecycle
  # warning, or fails that append once the test has written $STUB_FIXTURES/append-fails.
  teamd=$(
    shared teamd-says-of-an-append <<'SH'
#!/usr/bin/env bash
if [[ "${1:-} ${2:-}" == "ledger append" ]]; then
  echo "teamd: lifecycle: a word on this append" >&2
  [[ ! -e $STUB_FIXTURES/append-fails ]] || exit 1
fi
exec "$TEAMD_UNDER" "$@"
SH
  )
  export TEAMD_UNDER=$TEAM_TEAMD TEAM_TEAMD=$teamd
  open_task T7
  # On a stderr somebody reads, the line is said and the launch stands.
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$stderr" "teamd: lifecycle: a word on this append"

  # On one nobody reads, from the launcher's start, the copy of that line fails, and the launch
  # stands all the same: the id is printed and the launch logged.
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  mkfifo "$fifo"
  guard_sandbox
  run -0 "$(unread_stderr)" "$fifo" - "$REPO_ROOT/bin/team-worker" T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$(launches | jq -r .session)" 4f2a9c1e

  # An append that fails ends the launch with teamd's line, as before.
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  : >"$STUB_FIXTURES/append-fails"
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "team-worker: teamd: lifecycle: a word on this append"
  assert_equal "$(launches)" ""
}

@test "on Linux a launch places its new session in its task's slice, and one it cannot place is a warning while the launch stands" {
  stub_command uname
  stub_reply uname Linux
  fake_placement
  open_task T7
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls busctl | jq -r '.[7]')" "agent-team-T7-4f2a9c1e.scope"
  assert_equal "$(cgroup_of 4242)" "$(user_cgroup agent-team-T7-4f2a9c1e.scope agent-team-T7.slice)"

  # The user manager refuses: the session runs on, unheld, and its launch is logged all the same.
  fake_process 4242 1 - claude --bg
  echo 4242 >"$STUB_FIXTURES/busctl-refuse"
  : >"$TEAM_HOME/ledger.jsonl"
  open_task T7
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- go
  assert_equal "$output" "4f2a9c1e"
  assert_equal "$(without_no_proc "$stderr")" "team-worker: warning: could not place T7-reviewer 4f2a9c1e (pid 4242) in agent-team-T7.slice: Call failed: Access denied; the launch stands"
  # Its admission, bound by the logged launch, stays: the failed placement releases nothing.
  assert_equal "$(jq length "$HOME/.local/state/agent-team/capacity/admitted.json")" 2
  assert_equal "$(launches | jq -r .admission)" "$(admitted_id)"
  assert_equal "$(launches | jq -r .role)" reviewer
}

@test "T0, the load check, needs no thread and no lease, and is not logged" {
  # No lease anywhere: no origin to read one from, and no team name to hold one under.
  git -C "${TEAM_HOME:?}" remote remove origin
  rm "$HOME/.config/agent-team/machine"
  run_bin -0 team-worker T0 planner "$wt1" -- go
  assert_equal "$(without_no_proc "$output")" "4f2a9c1e"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "T0's planner, builder and reviewer start with Remote Control off; T0's ops and a task's builder keep their settings' word" {
  files() { jq -r --arg flag "$1" '.[index($flag) + 1]' <<<"$2"; }
  remote_control() { jq -c 'has("remoteControlAtStartup"), .remoteControlAtStartup' "$(files --settings "$(bg_calls | tail -n 1)")" | paste -sd ' '; }
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T0 "$role" "$wt1" -- go
    assert_equal "$(remote_control)" "true false"
  done
  # A real task's builder loads the user settings' word, which no worker settings file sets.
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(remote_control)" "false null"
  # Ops keeps settings/ops.json's true, T0's ops too, as a task starts the role.
  ops_stub
  run_bin -0 team-worker T0 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(remote_control)" "true true"
}

@test "the session gets the library's PATH: the tool directories from tools.lock first" {
  # Arch, where uname says Linux; Bun installed under HOME, which the caller's PATH lacks.
  export TEAM_OS_RELEASE=$BATS_TEST_TMPDIR/os-release
  echo ID=arch >"$TEAM_OS_RELEASE"
  mkdir -p "$HOME/.bun/bin"
  run_bin -0 team-worker T0 planner "$wt1" -- go
  [[ :$(cat "$STUB_CALLS/claude.path"): == *":$HOME/.bun/bin:"*"$BATS_TEST_TMPDIR/stubs:"* ]] ||
    { echo "claude's PATH: $(cat "$STUB_CALLS/claude.path")" >&2; return 1; }
}

@test "a task with no opened event is refused for every role, its thread or not, with nothing started or logged" {
  thread T7
  local role
  for role in planner builder reviewer; do
    run_bin -1 team-worker T7 "$role" "$wt2" -- go
    assert_equal "$output" "team-worker: T7 is not open: the ledger has no opened event for it"
  done
  ops_stub
  run_bin -1 team-worker T7 ops "$wt2" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$output" "team-worker: T7 is not open: the ledger has no opened event for it"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
}

@test "an opened task launches in its own worktree, logging the project and branch" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  # A relative path through a symlink still names the same worktree.
  ln -s "$HOME/slots" "$HOME/link"
  cd "$HOME"
  run_bin -0 team-worker T7 builder link/proj/1 -- go
  assert_equal "$(launches)" "$(jq -cn --arg wt "$wt1" --arg a "$(admitted_id)" '{task: "T7", event: "launch", role: "builder",
    session: "4f2a9c1e", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T7-one", machine: "home-pc", admission: $a,
    category: "builder", model: "default", model_from: "default", effort: "default", effort_from: "default", autocompact: "120k"}')"
  run_bin -0 team-log --check
}

@test "an opened task launches in a worktree added from a second project" {
  local other
  other=$(make_repo other)
  git -C "${other:?}" worktree add -q -b chore/T7-two "$HOME/slots/other/1"
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ledger_line --arg wt "$HOME/slots/other/1" '{ts: (now | todate), task: "T7", event: "worktree-added",
    project: "other", branch: "chore/T7-two", base: "main", base_sha: "0123456", worktree: $wt}'
  run_bin -0 team-worker T7 builder "$HOME/slots/other/1" -- go
  assert_equal "$(launches | jq -c '[.project, .branch, .worktree]')" \
    "$(jq -cn --arg wt "$HOME/slots/other/1" '["other", "chore/T7-two", $wt]')"
}

@test "a builder of a second project's worktree leaves the first project's builder its own settings, MCP config and prompt" {
  local other
  other=$(make_repo other)
  git -C "${other:?}" worktree add -q -b chore/T7-two "$HOME/slots/other/1"
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ledger_line --arg wt "$HOME/slots/other/1" '{ts: (now | todate), task: "T7", event: "worktree-added",
    project: "other", branch: "chore/T7-two", base: "main", base_sha: "0123456", worktree: $wt}'
  run_bin -0 team-worker T7 builder "$wt1" -- go
  local first
  first=$(bg_calls | tail -n 1)
  files() { jq -r --arg flag "$1" '.[index($flag) + 1]' <<<"$2"; }
  run_bin -0 team-worker T7 builder "$HOME/slots/other/1" -- go
  local second t=$TEAM_HOME/tasks/T7
  second=$(bg_calls | tail -n 1)
  # The first session's settings still name its own project's memory folder.
  assert_equal "$(jq -r .autoMemoryDirectory "$(files --settings "$first")")" "$TEAM_HOME/memory/proj"
  assert_equal "$(jq -r .autoMemoryDirectory "$(files --settings "$second")")" "$TEAM_HOME/memory/other"
  # Each launch has files of its own, keyed by role and project, as the prompt file is.
  assert_equal "$(files --settings "$first")" "$t/settings.builder.proj.json"
  assert_equal "$(files --settings "$second")" "$t/settings.builder.other.json"
  assert_equal "$(files --mcp-config "$first")" "$t/mcp.builder.proj.json"
  assert_equal "$(files --mcp-config "$second")" "$t/mcp.builder.other.json"
  assert_equal "$(files --append-system-prompt-file "$first")" "$HOME/.local/state/agent-team/prompts/T7/builder.proj.md"
  assert_equal "$(files --append-system-prompt-file "$second")" "$HOME/.local/state/agent-team/prompts/T7/builder.other.md"
}

# models <TOML line>...: the team home's models.toml holding those lines, under its header.
models() {
  {
    echo "# The model and effort of every session category: sops/models.md."
    printf '%s\n' "$@"
  } >"$TEAM_HOME/models.toml"
}

# brief_record <path of brief*.md> <template> [<values as a jq object>]: the brief and the record
# team-brief writes beside it, naming <template>.
brief_record() {
  mkdir -p "$(dirname "$1")"
  echo "the brief" >"$1"
  jq -cn --arg t "$2" --argjson v "${3:-{\}}" '{template: $t, project: "proj", values: $v}' >"${1%.md}.json"
}

# The --model and --effort each claude --bg call was given, each null when none.
bg_choices() {
  bg_calls | jq -c '[((index("--model") // empty) as $i | .[$i + 1]) // null, ((index("--effort") // empty) as $i | .[$i + 1]) // null]'
}

# Each logged launch's category, model and effort, with where each came from.
logged_choices() {
  launches | jq -c '[.category, .model, .model_from, .effort, .effort_from]'
}

@test "a role's line in models.toml gives the launch its --model and --effort, logged with its category" {
  models '"default" = { model = "opus", effort = "high" }' '"reviewer" = { model = "sonnet", effort = "medium" }' \
    '"builder" = { model = "claude-sonnet-5-5" }'
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -0 team-worker T7 reviewer "$wt1" -- Review it
  local t=$TEAM_HOME/tasks/T7
  assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg prompts "$HOME/.local/state/agent-team/prompts/T7" '["--bg",
    "--setting-sources", "user",
    "--strict-mcp-config", "--mcp-config", "\($t)/mcp.reviewer.proj.json",
    "--settings", "\($t)/settings.reviewer.proj.json",
    "--append-system-prompt-file", "\($prompts)/reviewer.proj.md",
    "--permission-mode", "auto", "--model", "sonnet", "--effort", "medium", "--name", "T7-reviewer", "Review it"]')"
  assert_equal "$(launches)" "$(jq -cn --arg wt "$wt1" --arg a "$(admitted_id)" '{task: "T7", event: "launch", role: "reviewer",
    session: "4f2a9c1e", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T7-one", machine: "home-pc",
    admission: $a, category: "reviewer", model: "sonnet", model_from: "config", effort: "medium", effort_from: "config"}')"
  run_bin -0 team-log --check

  # Each axis falls back on its own: the builder's model is its line's, its effort the default's;
  # the planner has no line, so both are the default's.
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_choices)" $'["sonnet","medium"]\n["claude-sonnet-5-5","high"]\n["opus","high"]'
  assert_equal "$(logged_choices)" \
    $'["reviewer","sonnet","config","medium","config"]\n["builder","claude-sonnet-5-5","config","high","config"]\n["planner","opus","config","high","config"]'
  run_bin -0 team-log --check
}

@test "changing one line of models.toml changes the next launch of its category, an open task's included, and the ledger shows it" {
  models '"default" = { model = "opus", effort = "high" }'
  open_task T7
  run_bin -0 team-worker T7 reviewer "$wt1" -- Review it
  models '"default" = { model = "opus", effort = "high" }' '"reviewer" = { model = "sonnet", effort = "low" }'
  run_bin -0 team-worker T7 reviewer "$wt1" -- Review it again
  # Another category keeps its line.
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_choices)" $'["opus","high"]\n["sonnet","low"]\n["opus","high"]'
  assert_equal "$(launches | jq -c '[.role, .model, .effort]')" \
    $'["reviewer","opus","high"]\n["reviewer","sonnet","low"]\n["planner","opus","high"]'
  run_bin -0 team-log --check
}

@test "a launch's category comes from its brief's template: a re-review, a verify, a review, a small task's builder, a project's line" {
  models '"default" = { model = "opus", effort = "high" }' '"reviewer.rereview" = { model = "haiku" }' \
    '"reviewer.verify" = { model = "haiku", effort = "low" }' '"builder path=small" = { model = "sonnet" }' \
    '"reviewer project=proj" = { effort = "medium" }' '"builder.fix" = { effort = "max" }'
  open_task T7
  local t=$TEAM_HOME/tasks/T7
  brief_record "$t/brief-rereview-1.md" rereview
  brief_record "$t/brief-rereview-2.md" verify
  brief_record "$t/brief-review.md" reviewer
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-rereview-1.md"
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-rereview-2.md"
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-review.md"
  # A brief with no record takes its role's category.
  echo "the brief" >"$t/brief-hand.md"
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-hand.md"
  assert_equal "$(logged_choices)" \
    $'["reviewer.rereview","haiku","config","medium","config"]\n["reviewer.verify","haiku","config","low","config"]\n["reviewer.review","opus","config","medium","config"]\n["reviewer","opus","config","medium","config"]'
  # A small task's builder takes the path's line, a feature's builder the default.
  thread T8
  opened T8 proj feat/T8-small "$wt2" '{"path": "small"}'
  brief_record "$TEAM_HOME/tasks/T8/brief-fix.md" builder-fix
  run_bin -0 team-worker T8 builder "$wt2" -- go
  run_bin -0 team-worker T8 builder "$wt2" -- "Read your brief at $TEAM_HOME/tasks/T8/brief-fix.md"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(logged_choices | tail -n 3)" \
    $'["builder","sonnet","config","high","config"]\n["builder.fix","sonnet","config","max","config"]\n["builder","opus","config","high","config"]'
  assert_equal "$(bg_choices | tail -n 3)" $'["sonnet","high"]\n["sonnet","max"]\n["opus","high"]'
  check_passes_unchained
}

@test "a memory review's planner takes the planner line, with no key of its own" {
  models '"default" = { model = "opus", effort = "high" }' '"planner" = { model = "sonnet", effort = "medium" }'
  thread T7
  opened T7 proj research/T7-memory-review-2026-12-24 "$wt1" '{"path": "memory-review"}'
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_choices)" '["sonnet","medium"]'
  assert_equal "$(logged_choices)" '["planner","sonnet","config","medium","config"]'
  check_passes_unchained
}

@test "a queue audit's planner takes the planner line, with no key of its own" {
  models '"default" = { model = "opus", effort = "high" }' '"planner" = { model = "sonnet", effort = "medium" }'
  thread T7
  opened T7 proj research/T7-queue-audit-2026-12-26 "$wt1" '{"path": "queue-audit"}'
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_choices)" '["sonnet","medium"]'
  assert_equal "$(logged_choices)" '["planner","sonnet","config","medium","config"]'
  check_passes_unchained
}

@test "a notes look's planner takes the planner line, with no key of its own" {
  models '"default" = { model = "opus", effort = "high" }' '"planner" = { model = "sonnet", effort = "medium" }'
  thread T7
  opened T7 proj research/T7-notes-look-2026-12-26 "$wt1" '{"path": "notes-look"}'
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_choices)" '["sonnet","medium"]'
  assert_equal "$(logged_choices)" '["planner","sonnet","config","medium","config"]'
  check_passes_unchained
}

@test "a resume takes the category of the brief it resumes, and with no readable record of it its role's, warned" {
  models '"default" = { model = "opus", effort = "high" }' '"reviewer.rereview" = { model = "haiku", effort = "low" }'
  open_task T7
  local t=$TEAM_HOME/tasks/T7
  brief_record "$t/brief-rereview-2.md" rereview
  brief_record "$t/brief-resume-review.md" resume "$(jq -cn --arg b "$t/brief-rereview-2.md" '{role: "reviewer", brief: $b}')"
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-resume-review.md"
  assert_equal "$(without_no_proc "$stderr")" ""
  # A crash's resume of a brief named from the home directory, as team-brief names it.
  brief_record "$HOME/briefs/brief-rereview-5.md" rereview
  brief_record "$t/brief-resume-crash.md" resume-crash '{"role": "reviewer", "brief": "~/briefs/brief-rereview-5.md"}'
  run_bin -0 team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-resume-crash.md"
  # A resumed brief with no record, or a record naming no template, or a resume naming no brief.
  echo "the brief" >"$t/brief-rereview-3.md"
  brief_record "$t/brief-resume-gone.md" resume "$(jq -cn --arg b "$t/brief-rereview-3.md" '{role: "reviewer", brief: $b}')"
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-resume-gone.md"
  assert_equal "$(grep warning <<<"$stderr")" "team-worker: warning: the brief $t/brief-resume-gone.md resumes $t/brief-rereview-3.md, which has no brief record naming its template, so the launch takes the reviewer category"
  brief_record "$t/brief-resume-none.md" resume '{"role": "reviewer"}'
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-resume-none.md"
  assert_equal "$(grep warning <<<"$stderr")" "team-worker: warning: the brief $t/brief-resume-none.md resumes no brief its record names, so the launch takes the reviewer category"
  assert_equal "$(launches | jq -c '[.template, .category, .model, .effort]')" \
    $'["resume","reviewer.rereview","haiku","low"]\n["resume-crash","reviewer.rereview","haiku","low"]\n["resume","reviewer","opus","high"]\n["resume","reviewer","opus","high"]'
  # A template of another role's takes the launch's role's category, warned.
  brief_record "$t/brief-odd.md" builder-ticket
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $t/brief-odd.md"
  assert_equal "$(grep warning <<<"$stderr")" "team-worker: warning: the template builder-ticket is a builder's, not a reviewer's, so the launch takes the reviewer category"
  assert_equal "$(launches | tail -n 1 | jq -c '[.category, .model]')" '["reviewer","opus"]'
  run_bin -0 team-log --check
}

@test "T0, the load check, launches on its role's load-check line, which falls back to the role's" {
  models '"default" = { model = "opus", effort = "high" }' '"reviewer.load-check" = { model = "haiku", effort = "low" }' \
    '"builder" = { model = "sonnet" }' '"planner.feature" = { model = "fable" }'
  brief_record "$TEAM_HOME/tasks/T0/brief-plan.md" planner-feature
  run_bin -0 team-worker T0 reviewer "$wt1" -- go
  run_bin -0 team-worker T0 builder "$wt1" -- go
  run_bin -0 team-worker T0 planner "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T0/brief-plan.md"
  assert_equal "$(bg_choices)" $'["haiku","low"]\n["sonnet","high"]\n["opus","high"]'
  assert_equal "$(launches)" ""
}

@test "a line's subagent fields go into the generated settings' env, only when a line names them" {
  models '"default" = { model = "opus", effort = "high" }' '"planner" = { subagent_model = "haiku", subagent_effort = "low" }' \
    '"builder" = { subagent_model = "default", subagent_effort = "default" }' '"reviewer" = { subagent_model = "sonnet" }'
  open_task T7
  run_bin -0 team-worker T7 planner "$wt1" -- go
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  subagent_env() { jq -c '.env | with_entries(select(.key | startswith("CLAUDE_CODE_SUBAGENT")))' "$(generated settings "$1")"; }
  assert_equal "$(subagent_env planner)" '{"CLAUDE_CODE_SUBAGENT_MODEL":"haiku","CLAUDE_CODE_SUBAGENT_EFFORT":"low"}'
  assert_equal "$(subagent_env builder)" '{}'
  assert_equal "$(subagent_env reviewer)" '{"CLAUDE_CODE_SUBAGENT_MODEL":"sonnet"}'
  assert_equal "$(launches | jq -c '[.role, .subagent_model, .subagent_effort]')" \
    $'["planner","haiku","low"]\n["builder",null,null]\n["reviewer","sonnet",null]'
  assert_equal "$(launches | jq -c 'select(.role == "builder") | has("subagent_model"), has("subagent_effort")')" $'false\nfalse'
  run_bin -0 team-log --check
}

@test "a models.toml that does not read refuses the launch before the lease, with nothing started or logged" {
  models '"default" = { model = "sonet", effort = "high" }' 'reviewer.rereview = { model = "haiku" }'
  open_task T7
  # With no lease held, a launch the config lets through is refused for the lease instead.
  run_bin -0 team lease release
  : >"$STUB_CALLS/claude.log"
  local role
  for role in planner builder reviewer; do
    refused_launch "models.toml does not read: models.toml: \"default\": model: 'sonet' is not opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default; fix it, then team models --check" \
      T7 "$role" "$wt1" -- go
    [[ ! -e $(generated settings "$role") ]]
  done
  refused_launch "models.toml does not read: models.toml: \"default\": model: 'sonet' is not opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default; fix it, then team models --check" \
    T0 builder "$wt1" -- go
  assert_equal "$(stub_calls claude)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "with no models.toml, a launch passes no --model and no --effort and logs the settings' word for each" {
  open_task T7
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  # The settings' effort: CLAUDE_CODE_EFFORT_LEVEL in the env of the generated settings, then of
  # the user settings, then modelSettings' effortLevel for the model word, then effortLevel.
  echo '{"model": "opus", "effortLevel": "high"}' >"$HOME/.claude/settings.json"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  echo '{"model": "opus", "effortLevel": "high", "modelSettings": {"opus": {"effortLevel": "xhigh"}, "sonnet": {"effortLevel": "low"}}}' \
    >"$HOME/.claude/settings.json"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  echo '{"model": "opus", "effortLevel": "high", "modelSettings": {"opus": {"effortLevel": "xhigh"}}, "env": {"CLAUDE_CODE_EFFORT_LEVEL": "medium"}}' \
    >"$HOME/.claude/settings.json"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  assert_equal "$(bg_choices | sort -u)" '[null,null]'
  assert_equal "$(logged_choices)" \
    $'["reviewer","default","default","default","default"]\n["reviewer","opus","settings","high","settings"]\n["reviewer","opus","settings","xhigh","settings"]\n["reviewer","opus","settings","medium","settings"]'
  run_bin -0 team-log --check
  # The settings a role's launch is given (--settings) outrank the user settings.
  fake_checkout
  jq '.env.CLAUDE_CODE_EFFORT_LEVEL = "low"' "$code/settings/planner.json" >"$code/p.json"
  mv "$code/p.json" "$code/settings/planner.json"
  run_fake T7 planner "$wt1" -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.effort, .effort_from]')" '["low","settings"]'
  # A line's effort of default passes none, and the settings' word is logged.
  models '"default" = { model = "opus", effort = "default" }'
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  assert_equal "$(bg_choices | tail -n 1)" '["opus",null]'
  assert_equal "$(logged_choices | tail -n 1)" '["reviewer","opus","config","medium","settings"]'
}

@test "the config's model is the launch worktree's project's line, but a task's builder model holds across its projects" {
  models '"builder project=other" = { model = "sonnet" }' '"reviewer project=other" = { model = "sonnet" }'
  local other
  other=$(make_repo other)
  git -C "${other:?}" worktree add -q -b chore/T7-two "$HOME/slots/other/1"
  git -C "${other:?}" worktree add -q -b chore/T8-two "$HOME/slots/other/2"
  # A task with no builder model: each worktree's builder reads its project's line.
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ledger_line --arg wt "$HOME/slots/other/1" '{ts: (now | todate), task: "T7", event: "worktree-added",
    project: "other", branch: "chore/T7-two", base: "main", base_sha: "0123456", worktree: $wt}'
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T7 builder "$HOME/slots/other/1" -- go
  assert_equal "$(launches | jq -c '[.project, .model, .model_from]')" $'["proj","default","default"]\n["other","sonnet","config"]'
  # A task that keeps one runs its builders on it in every project's worktree, while its reviewer
  # still reads the worktree's project's line.
  thread T8
  opened T8 proj feat/T8-one "$wt2" '{"builder_model": "haiku"}'
  ledger_line --arg wt "$HOME/slots/other/2" '{ts: (now | todate), task: "T8", event: "worktree-added",
    project: "other", branch: "chore/T8-two", base: "main", base_sha: "0123456", worktree: $wt}'
  run_bin -0 team-worker T8 builder "$HOME/slots/other/2" -- go
  run_bin -0 team-worker T8 reviewer "$HOME/slots/other/2" -- go
  assert_equal "$(launches | tail -n 2 | jq -c '[.project, .role, .model, .model_from]')" \
    $'["other","builder","haiku","task"]\n["other","reviewer","sonnet","config"]'
  check_passes_unchained
}

@test "--model launches on the model it names instead of the config's, and logs it, for T0 too" {
  models '"default" = { model = "opus", effort = "high" }' '"reviewer" = { model = "sonnet" }'
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -0 team-worker T7 reviewer "$wt1" --model opus -- Review it
  open_task T8
  run_bin -0 team-worker T8 planner "$wt2" --model 'sonnet[1m]' -- go
  run_bin -0 team-worker T0 planner "$wt1" --model haiku -- go
  run_bin -0 team-worker T0 builder "$wt1" --model haiku -- go
  # The config's effort still holds: --model names only the model.
  assert_equal "$(bg_calls | jq -c '[(index("--model") // empty) as $i | .[$i + 1], (index("--effort") // empty) as $i | .[$i + 1], .[-2], .[-1]]')" \
    $'["opus","high","T7-reviewer","Review it"]\n["sonnet[1m]","high","T8-planner","go"]\n["haiku","high","T0-planner","go"]\n["haiku","high","T0-builder","go"]'
  assert_equal "$(launches | jq -c '[.task, .model, .model_from, .effort_from]')" $'["T7","opus","launch","config"]\n["T8","sonnet[1m]","launch","config"]'
  check_passes_unchained
}

@test "a task's builder model, its opened event's builder_model, is every builder launch's over the config's; default is none" {
  models '"default" = { model = "opus", effort = "high" }'
  thread T7
  opened T7 proj feat/T7-one "$wt1" '{"builder_model": "sonnet"}'
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T7 builder "$wt1" -- go again
  # The other roles keep the config's.
  run_bin -0 team-worker T7 reviewer "$wt1" -- Review it
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(bg_calls | jq -c '[.[index("--name") + 1], ((index("--model") // empty) as $i | .[$i + 1])]')" \
    $'["T7-builder","sonnet"]\n["T7-builder","sonnet"]\n["T7-reviewer","opus"]\n["T7-planner","opus"]'
  assert_equal "$(launches | jq -c '[.role, .model, .model_from]')" \
    $'["builder","sonnet","task"]\n["builder","sonnet","task"]\n["reviewer","opus","config"]\n["planner","opus","config"]'
  run_bin -0 team-log --check

  # A task whose builder model is default (one opened from T451 to the config with no
  # --builder-model and no registry builder line) names none: its builders take the config, and a
  # launch on the config leaves it none.
  thread T8
  opened T8 proj feat/T8-task "$wt2" '{"builder_model": "default"}'
  run_bin -0 team-worker T8 builder "$wt2" -- go
  models '"default" = { model = "opus", effort = "high" }' '"builder" = { model = "haiku" }'
  run_bin -0 team-worker T8 builder "$wt2" -- go again
  assert_equal "$(launches | tail -n 2 | jq -c '[.task, .model, .model_from]')" $'["T8","opus","config"]\n["T8","haiku","config"]'
}

@test "a task builder's --model becomes its task's builder model until another switches it, and --model default goes back to the config" {
  models '"default" = { model = "opus", effort = "high" }' '"builder" = { model = "haiku" }' '"reviewer" = { model = "haiku" }'
  thread T7
  opened T7 proj feat/T7-one "$wt1" '{"builder_model": "sonnet"}'
  run_bin -0 team-worker T7 builder "$wt1" --model fable -- go
  run_bin -0 team-worker T7 builder "$wt1" -- relaunched
  # A reviewer's or a planner's --model is that launch's alone.
  run_bin -0 team-worker T7 reviewer "$wt1" --model opus -- Review it
  run_bin -0 team-worker T7 builder "$wt1" -- a fix round
  run_bin -0 team-worker T7 builder "$wt1" --model 'sonnet[1m]' -- switched
  run_bin -0 team-worker T7 builder "$wt1" -- relaunched again
  # --model default is the way back to the config: its line passed and logged, and every later
  # builder of the task on it.
  run_bin -0 team-worker T7 builder "$wt1" --model default -- back
  run_bin -0 team-worker T7 builder "$wt1" -- relaunched on the config
  assert_equal "$(bg_calls | jq -c '[.[-1], ((index("--model") // empty) as $i | .[$i + 1])]')" \
    $'["go","fable"]\n["relaunched","fable"]\n["Review it","opus"]\n["a fix round","fable"]\n["switched","sonnet[1m]"]\n["relaunched again","sonnet[1m]"]\n["back","haiku"]\n["relaunched on the config","haiku"]'
  assert_equal "$(launches | jq -c '[.role, .model, .model_from]')" \
    $'["builder","fable","launch"]\n["builder","fable","task"]\n["reviewer","opus","launch"]\n["builder","fable","task"]\n["builder","sonnet[1m]","launch"]\n["builder","sonnet[1m]","task"]\n["builder","haiku","config"]\n["builder","haiku","config"]'
  run_bin -0 team-log --check
  # A planner's or a reviewer's --model default is its launch's alone: the config's word.
  run_bin -0 team-worker T7 reviewer "$wt1" --model default -- Review it
  assert_equal "$(launches | tail -n 1 | jq -c '[.role, .model, .model_from]')" '["reviewer","haiku","config"]'
  # With no line naming a model, --model default is the settings' word, and still clears the task's.
  thread T9
  opened T9 proj feat/T9-task "$wt2" '{"builder_model": "sonnet"}'
  models '"default" = { effort = "high" }'
  run_bin -0 team-worker T9 builder "$wt2" --model default -- back
  run_bin -0 team-worker T9 builder "$wt2" -- relaunched
  assert_equal "$(launches | tail -n 2 | jq -c '[.task, .model, .model_from]')" $'["T9","default","default"]\n["T9","default","default"]'
  assert_equal "$(bg_calls | tail -n 2 | jq -c 'index("--model")')" $'null\nnull'

  # A task opened before tasks kept a builder model: its builder launched on --model before
  # launches logged where a model came from keeps that model too, over the config's.
  thread T8
  opened T8 proj feat/T8-task "$wt2"
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T8", event: "launch", role: "builder",
    session: "f0000001", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T8-task", machine: "home-pc", model: "fable"}'
  run_bin -0 team-worker T8 builder "$wt2" -- relaunched
  assert_equal "$(launches | tail -n 1 | jq -c '[.task, .model, .model_from]')" '["T8","fable","task"]'
  # The latest builder launch decides: a legacy one that logged neither a model nor where it came
  # from ran on the settings' word, and one logged from the registry, each leaves the task none.
  thread T10
  opened T10 proj feat/T10-task "$wt2"
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T10", event: "launch", role: "builder",
    session: "f0000002", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T10-task", machine: "home-pc", model: "fable"}'
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T10", event: "launch", role: "builder",
    session: "f0000003", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T10-task", machine: "home-pc"}'
  run_bin -0 team-worker T10 builder "$wt2" -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.task, .model, .model_from]')" '["T10","default","default"]'
  thread T11
  opened T11 proj feat/T11-task "$wt2" '{"builder_model": "sonnet"}'
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T11", event: "launch", role: "builder",
    session: "f0000004", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T11-task", machine: "home-pc",
    model: "opus", model_from: "registry"}'
  run_bin -0 team-worker T11 builder "$wt2" -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.task, .model, .model_from]')" '["T11","default","default"]'
}

@test "with nothing naming a model, the launch logs the settings' one: --settings' or the user settings' ANTHROPIC_MODEL, then their model, else default" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  mkdir -p "$HOME/.claude"
  echo '{"model": "opus", "effortLevel": "high"}' >"$HOME/.claude/settings.json"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  echo '{"model": "opus", "env": {"ANTHROPIC_MODEL": "claude-opus-5-5"}}' >"$HOME/.claude/settings.json"
  run_bin -0 team-worker T7 planner "$wt1" -- go
  # CLAUDE_CONFIG_DIR moves the user settings, as Claude Code reads them.
  mkdir -p "$BATS_TEST_TMPDIR/config"
  echo '{"model": "fable"}' >"$BATS_TEST_TMPDIR/config/settings.json"
  CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/config run_bin -0 team-worker T7 builder "$wt1" -- go
  # None passes --model: the session takes the settings' word itself.
  assert_equal "$(bg_calls | jq -c 'index("--model")' | sort -u)" "null"
  assert_equal "$(launches | jq -c '[.role, .model, .model_from]')" \
    $'["reviewer","default","default"]\n["reviewer","opus","settings"]\n["planner","claude-opus-5-5","settings"]\n["builder","fable","settings"]'
  run_bin -0 team-log --check

  # T0 with no models.toml passes none either.
  run_bin -0 team-worker T0 reviewer "$wt1" -- go
  run_bin -0 team-worker T0 builder "$wt1" -- go
  assert_equal "$(bg_calls | tail -n 2 | jq -c '[.[-2], index("--model")]')" $'["T0-reviewer",null]\n["T0-builder",null]'

  # The settings a role's launch is given (--settings) outrank the user settings, as for Claude
  # Code.
  fake_checkout
  jq '.env.ANTHROPIC_MODEL = "haiku"' "$code/settings/planner.json" >"$code/p.json"
  mv "$code/p.json" "$code/settings/planner.json"
  run_fake T7 planner "$wt1" -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.model, .model_from]')" '["haiku","settings"]'
}

@test "a project missing from the registry, or a broken registry, refuses the launch: nothing started or logged" {
  # The worktree is the code checkout's, which the scripts trust whatever the registry holds.
  code_worktree
  registry other
  thread T7
  opened T7 proj feat/T0-x "$HOME/slots/loose/1"
  run_bin -1 --separate-stderr team-worker T7 reviewer "$HOME/slots/loose/1" -- go
  assert_contains "$stderr" "unknown project 'proj'"
  registry --first 'confine = "maybe"' proj
  run_bin -1 --separate-stderr team-worker T7 reviewer "$HOME/slots/loose/1" -- go
  assert_contains "$stderr" "proj.confine: must be one of off, on"
  [[ ! -s $STUB_CALLS/claude.log ]]
  assert_equal "$(launches)" ""
}

@test "a builder of a project whose entry holds a key --check refuses is refused, so a misspelt confine never launches it unconfined, and another project's key refuses nothing" {
  open_task T7
  registry --first 'confnie = "on"' proj other
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_contains "$stderr" "proj: unknown key 'confnie'"
  [[ ! -s $STUB_CALLS/claude.log ]]
  assert_equal "$(launches)" ""
  registry proj other
  unrouted
  printf 'confnie = "on"\n' >>"$TEAM_HOME/projects.toml"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
}

@test "an opened task refuses a worktree that is not one of its open worktrees" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -1 team-worker T7 builder "$wt2" -- go
  assert_contains "$output" "$wt2 is not one of T7's open worktrees:"
  assert_contains "$output" "  $wt1 (proj, feat/T7-one)"

  ledger_line --arg wt "$wt1" '{ts: (now | todate), task: "T7", event: "worktree-returned", project: "proj", worktree: $wt}'
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "$wt1 is not one of T7's open worktrees: it has none"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "a worktree the ledger spells otherwise is that open worktree (report F6)" {
  thread T7
  opened T7 proj feat/T7-one "$(other_spelling "$(dirname "$wt1")")/${wt1##*/}"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(launches | jq -c '[.project, .branch]')" '["proj","feat/T7-one"]'
}

@test "a worktree recorded under another home launches as the same path under this HOME" {
  thread T7
  opened T7 proj feat/T7-one /home/someone/slots/proj/1
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(launches | jq -c '[.project, .branch, .worktree]')" \
    "$(jq -cn --arg wt "$wt1" '["proj", "feat/T7-one", $wt]')"
  # Returned on the other machine, under its own home: no longer open here either.
  ledger_line '{ts: (now | todate), task: "T7", event: "worktree-returned", project: "proj",
    worktree: "/Users/someone/slots/proj/1"}'
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "$wt1 is not one of T7's open worktrees: it has none"
  # The recorded events stay as they were written.
  assert_equal "$(head -n 3 "$TEAM_HOME/ledger.jsonl")" "$(cat "$BATS_TEST_TMPDIR/before")"
}

@test "after a worktree-moved the task launches in the new worktree, not the recorded one" {
  thread T7
  opened T7 proj feat/T7-one /home/someone/slots/proj/1
  git -C "${primary:?}" worktree remove "$wt2"
  git -C "${primary:?}" worktree move "$wt1" "$wt2"
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T7", event: "worktree-moved", project: "proj",
    branch: "feat/T7-one", from: "/home/someone/slots/proj/1", worktree: $wt, machine: "home-pc"}'
  run_bin -0 team-worker T7 builder "$wt2" -- go
  assert_equal "$(launches | jq -c '[.project, .branch, .worktree]')" \
    "$(jq -cn --arg wt "$wt2" '["proj", "feat/T7-one", $wt]')"
  git -C "${primary:?}" worktree add -q -b feat/T9-other "$wt1"
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "$wt1 is not one of T7's open worktrees:"$'\n'"  $wt2 (proj, feat/T7-one)"
  run_bin -0 team-log --check
}

@test "the launch names this machine" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(launches | jq -r .machine)" "home-pc"
  run_bin -0 team-log --check
}

@test "with the lease held by the other machine it refuses, naming the holder: no session, no ledger line" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  run_bin -0 team lease release
  # laptop's hold is written to origin's lease branch with no second machine made: its teamd socket
  # would be over macOS's path limit.
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git blob tree
  blob=$(lease_json | jq -c '.holder = "laptop" | .epoch = 2 | .state = "held"' | git -C "${origin:?}" hash-object -w --stdin)
  tree=$(printf '100644 blob %s\tlease.json\n' "$blob" | git -C "${origin:?}" mktree)
  git -C "${origin:?}" update-ref refs/heads/lease "$(git -C "${origin:?}" commit-tree "$tree" -p lease -m "test: laptop takes the lease")"
  : >"$STUB_CALLS/claude.log"
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" ""
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2"
  assert_contains "$stderr" "team-worker: laptop holds the lease: run team-resume --wait here, then hand off there once it says this machine is ready"
  assert_equal "$(stub_calls claude)" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  [[ ! -e $TEAM_HOME/tasks/T7/settings.builder.proj.json ]]
}

@test "with GitHub unreachable it refuses: a worker never starts offline" {
  open_task T7
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -1 --separate-stderr team-worker T7 planner "$wt1" -- go
  assert_equal "$output" ""
  grep -q '^team-worker: GitHub is unreachable (.*; a worker never starts while the lease is unconfirmed$' <<<"$stderr"
  assert_equal "$(stub_calls claude)" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
}

@test "with the lease released, or no team name for this machine, it refuses" {
  open_task T7
  run_bin -0 team lease release
  : >"$STUB_CALLS/claude.log"
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_contains "$stderr" "the lease is released (last held by home-pc, epoch 1)"
  assert_contains "$stderr" "team-worker: a worker starts only on the machine that holds the lease"
  assert_equal "$(stub_calls claude)" ""

  run_bin -0 team lease take
  : >"$STUB_CALLS/claude.log"
  echo Home-PC >"$HOME/.config/agent-team/machine"
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_contains "$stderr" "not a lower-case kebab-case name like home-pc"
  assert_contains "$stderr" "team-worker: a worker starts only on the machine that holds the lease"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

# The role prompt and every brief template written for <role>, by the role its first line names
# (or {{role}}, a brief for any role), with the partials each includes: role_texts <role>
role_texts() {
  local brief partial
  echo "$REPO_ROOT/roles/$1.md"
  for brief in "$REPO_ROOT"/templates/briefs/*.md; do
    head -n 1 "$brief" | grep -qE "\((\{\{role\}\}|$1)\)" || continue
    echo "$brief"
    while IFS= read -r partial; do
      printf '%s\n' "$REPO_ROOT/templates/briefs/$partial"/*.md
    done < <(grep -oE '\{\{> [a-z-]+\}\}' "$brief" | sed -E 's/^\{\{> //; s/\}\}$//')
  done
}

@test "each role's settings parse, layer on the worker settings, and keep every tool and skill its prompt and briefs name" {
  open_task T7
  ops_stub
  local role settings worker=$REPO_ROOT/settings/worker.json texts
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    settings=$(generated settings "$role")
    jq -e . "$settings" >/dev/null
    # The worker settings' rules come first, and its skill overrides hold unless the role's own
    # file overrides the same skill.
    assert_equal "$(jq -c --slurpfile w "$worker" '.permissions.deny[:($w[0].permissions.deny | length)]' "$settings")" \
      "$(jq -c .permissions.deny "$worker")"
    assert_equal "$(jq -c --slurpfile w "$worker" --slurpfile r "$REPO_ROOT/settings/$role.json" \
      '.skillOverrides == ($w[0].skillOverrides * ($r[0].skillOverrides // {}))' "$settings")" true
    # The built-in easel plugin is off in enabledPlugins, so it never registers mcp__easel__chart,
    # an MCP tool from outside the toolkits, nor its prompt section or automatic charts; a deny
    # rule on the tool alone would leave the charts.
    assert_equal "$(jq -c '[.syncClaudeAiPlugins, .syncClaudeAiSkills, .enabledPlugins["cc-plugin-plugin-authoring@builtin"],
      .enabledPlugins["cc-plugin-easel@builtin"]]' "$settings")" '[false,false,false,false]'
    mapfile -t texts < <(role_texts "$role")
    ((${#texts[@]} > 1)) || { echo "no brief template found for $role" >&2; return 1; }
    keeps_named "$settings" "${texts[@]}" || { echo "in $role's settings" >&2; return 1; }
  done
}

@test "every role's settings name its role in AGENT_TEAM_ROLE, print the gh-axi banner at session start and log each denial" {
  open_task T7
  ops_stub
  local role settings
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    settings=$(generated settings "$role")
    assert_equal "$(jq -r .env.AGENT_TEAM_ROLE "$settings")" "$role"
    assert_equal "$(jq -c '[.hooks.SessionStart[].hooks[] | [.command, .timeout]]' "$settings")" \
      "$(jq -cn --arg code "$REPO_ROOT" '[["\($code)/bin/hooks/axi-banner", 10]]')"
    assert_equal "$(jq -c '[.hooks.SessionStart[].hooks[].args]' "$settings")" '[["gh-axi"]]'
    assert_equal "$(jq -c '[.hooks.PermissionDenied[] | [.matcher, (.hooks[] | .command, .timeout)]]' "$settings")" \
      "$(jq -cn --arg code "$REPO_ROOT" '[[null, "\($code)/bin/hooks/denial-log", 10]]')"
  done
  [[ -x $REPO_ROOT/bin/hooks/axi-banner && -x $REPO_ROOT/bin/hooks/denial-log ]]
}

# The settings <file>'s values for the tools whose caches a session keeps on disk, as JSON.
tool_env() { jq -c '.env | [.NODE_COMPILE_CACHE, .PWTEST_CACHE_DIR, .PUPPETEER_TMP_DIR]' "$1"; }

@test "every session's settings keep Node's, Playwright's and Puppeteer's caches in its task's folder on disk, mode 700" {
  open_task T7
  ops_stub
  local role tools=$HOME/.cache/agent-team/sessions/T7/tools
  for role in planner builder reviewer ops; do
    if [[ $role == ops ]]; then
      run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
    else
      run_bin -0 team-worker T7 "$role" "$wt1" -- go
    fi
    assert_equal "$(tool_env "$(generated settings "$role")")" \
      "$(jq -cn --arg tools "$tools" '["\($tools)/node-compile-cache", "\($tools)/playwright-transform", $tools]')"
    # Puppeteer makes no parent for its profile, so the launch does.
    assert_equal "$(stat -c '%F %a' "$tools")" "directory 700"
    rmdir "$tools"
  done
}

# What a launch's settings <file> give its shell commands, as JSON: the shell, the prefix, the
# rustup switch, and the two variables phase 4 named the roots by, which no launch sets now.
confinement() {
  jq -c '[.env.CLAUDE_CODE_SHELL, .env.CLAUDE_CODE_SHELL_PREFIX, .env.RUSTUP_AUTO_INSTALL, .env.AGENT_TEAM_WORKTREE, .env.AGENT_TEAM_GIT_DIR]' "$1"
}

UNCONFINED='[null,null,null,null,null]'

# The session directory of <task>'s launch with the generated files' <stem>: session_directory
# <task> <stem>
session_directory() {
  echo "$HOME/.config/agent-team/confine/$1/$2"
}

# What confinement prints for a confined launch: its session directory's program as the shell
# and the prefix, and no automatic toolchain install: confined_as <task> <stem>
confined_as() {
  jq -cn --arg program "$(session_directory "$1" "$2")/bash" '[$program, $program, "0", null, null]'
}

# Holds <task>'s session directory for <stem> to a launch in <worktree>: the program there, which
# runs the confine-shell of the checkout run_bin ran from, and the session file with the worktree,
# its common git directory as its record gives it, the session tmp team-close removes, the team home
# among the kept directories and the job tmp of the id the launcher printed:
# session_written <task> <stem> <worktree> <session id>
session_written() {
  local dir
  dir=$(session_directory "$1" "$2")
  assert_equal "$(stat -c %a "$dir" "$dir/session.json" "$dir/bash" | tr '\n' ' ')" "700 400 500 "
  assert_equal "$(tail -n 1 "$dir/bash")" "exec '${CODE_CHECKOUT:-$REPO_ROOT}/bin/lib/confine-shell' --session '$dir/session.json' \"\$@\""
  assert_equal "$(jq -c --arg team "$(realpath "$TEAM_HOME")" \
    '[.version, .task, .home, .worktree, .git_dir, .session_tmp, .job_tmp, (.kept | index($team) != null), (.kept | length)]' "$dir/session.json")" \
    "$(jq -cn --arg task "$1" --arg home "$HOME" --arg wt "$(realpath "$3")" \
      --arg git "$(realpath "$(git -C "${3:?}" rev-parse --path-format=absolute --git-common-dir)")" \
      --arg tmp "$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-$1" \
      --arg id "$4" '[1, $task, $home, $wt, $git, $tmp, "\($home)/.claude/jobs/\($id)/tmp", true, 3]')"
}

@test "a project with confine on writes a session directory and renders its program as the shell and the prefix for planner, builder and reviewer, never ops" {
  registry --first 'confine = "on"' proj other
  open_task T7
  ops_stub
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(confinement "$(generated settings "$role")")" "$(confined_as T7 "$role.proj")"
    session_written T7 "$role.proj" "$wt1" "${lines[-1]}"
  done
  # A confined builder may not delete or rename outside its roots, so it is given no folder there.
  assert_equal "$(tool_env "$(generated settings builder)")" '[null,null,null]'
  # The common git directory the repository's record gives: the primary checkout's .git.
  assert_equal "$(jq -r .git_dir "$(session_directory T7 builder.proj)/session.json")" "$(realpath "$primary/.git")"
  # The program runs a line where the session's roots are, as a session's prefix would.
  if (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 2)); then
    mkdir -p "$TEAM_SYSTEM_ROOT/tmp"
    : >"$wt1/in" && : >"$HOME/out"
    run "$(session_directory T7 builder.proj)/bash" "rm $wt1/in $HOME/out"
    [[ $status -ne 0 && ! -e $wt1/in && -e $HOME/out ]]
  fi
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(confinement "$(generated settings ops)")" "$UNCONFINED"
  [[ ! -e $(session_directory T7 ops) ]]
  assert_equal "$(ls "$HOME/.config/agent-team/confine/T7")" "builder.proj
planner.proj
reviewer.proj"
}

@test "a launch's shell starts where another set-up holds the same task's session tmp, since the name holds the user id" {
  (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 2)) || skip "this machine's Landlock ABI has no file rules"
  registry --first 'confine = "on"' proj other
  open_task T7
  # Another user's entry under the name without a user id: a link stands for it, which the shell
  # refuses by the same check.
  mkdir -p "$TEAM_SYSTEM_ROOT/tmp" "$BATS_TEST_TMPDIR/theirs"
  ln -s "$BATS_TEST_TMPDIR/theirs" "$TEAM_SYSTEM_ROOT/tmp/agent-team-T7"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run "$(session_directory T7 builder.proj)/bash" "touch $wt1/ran"
  assert_equal "$status $output" "0 "
  [[ -f $wt1/ran && -d $TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7 && -z $(ls -A "$BATS_TEST_TMPDIR/theirs") ]]
}

@test "a relaunch writes the session directory anew" {
  registry --first 'confine = "on"' proj other
  open_task T7
  local dir
  dir=$(session_directory T7 builder.proj)
  run_bin -0 team-worker T7 builder "$wt1" -- go
  session_written T7 builder.proj "$wt1" 4f2a9c1e
  # What a session left in its file is gone at the next launch.
  chmod u+w "$dir/session.json"
  echo '{"version": 1, "worktree": "/"}' >"$dir/session.json"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  session_written T7 builder.proj "$wt1" 4f2a9c1e
}

@test "a refusal of confine-session ends the launch with its text, and a job tmp that cannot be recorded is a warning, for a builder and a write-confined reviewer" {
  open_task T7
  # The session is running by the time its id is known, so the launch stands: here the session
  # file is gone by then, a directory in its place.
  stub_script claude <<'EOF'
if [[ $1 == agents ]]; then jq -cn --arg name "$(<"$STUB_FIXTURES/name")" '[{id: "4f2a9c1e", name: $name, pid: 4242}]'; exit 0; fi
file=$(<"$STUB_FIXTURES/session-file")
rm -f "${file:?}" && mkdir "$file"
echo "Started background session 4f2a9c1e (${*: -2:1}). Attach with: claude attach 4f2a9c1e"
EOF
  # A builder confined by its project's key, a reviewer whatever the key says.
  registry --first 'confine = "on"' proj other
  local role dir
  mkdir -p "$HOME/.config/agent-team" "$HOME/elsewhere"
  ln -s "$HOME/elsewhere" "$HOME/.config/agent-team/confine"
  for role in builder reviewer; do
    run_bin -1 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$output" "confine-session: $HOME/.config/agent-team/confine is a link, no directory or another user's"
    assert_equal "$(stub_calls claude)" ""
    [[ -z $(ls -A "$HOME/elsewhere") ]]
    registry proj other
  done
  rm "${HOME:?}/.config/agent-team/confine"
  registry --first 'confine = "on"' proj other
  for role in builder reviewer; do
    dir=$(session_directory T7 "$role.proj")
    echo "$dir/session.json" >"$STUB_FIXTURES/session-file"
    echo "T7-$role" >"$STUB_FIXTURES/name"
    run --separate-stderr "$REPO_ROOT/bin/team-worker" T7 "$role" "$wt1" -- go
    assert_equal "$status" 0
    assert_equal "$output" 4f2a9c1e
    assert_contains "$stderr" "team-worker: warning: could not record T7-$role's job tmp ($dir/session.json is no session file of this user's), so its commands cannot remove or rename there"
    registry proj other
  done
}

@test "a write-confined launch whose job tmp is not there once its id is printed warns that its commands cannot write there" {
  open_task T7
  : >"$STUB_FIXTURES/no-job-tmp"
  run --separate-stderr "$REPO_ROOT/bin/team-worker" T7 reviewer "$wt1" -- go
  assert_equal "$status: $output" "0: 4f2a9c1e"
  assert_contains "$stderr" "team-worker: warning: could not add T7-reviewer's job tmp to its write set ($HOME/.claude/jobs/4f2a9c1e/tmp is missing), so its commands cannot write there"
  # Once it is there, a launch says nothing of it.
  rm "$STUB_FIXTURES/no-job-tmp"
  run --separate-stderr "$REPO_ROOT/bin/team-worker" T7 reviewer "$wt1" -- go
  assert_equal "$status" 0
  if [[ $stderr == *"job tmp"* ]]; then return 1; fi
}

@test "a builder of a project with no test command and confine off or no confine key renders no shell, prefix or rustup switch, and writes no session directory" {
  open_task T7
  unrouted
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
  registry --first 'confine = "off"' proj other
  unrouted
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
  registry --first 'confine = "on"' other proj
  unrouted
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
  # Claude Code's temp directory is its own, and axi starts the shared settings' server.
  assert_equal "$(jq -c '[.env.CLAUDE_CODE_TMPDIR, .env.CHROME_DEVTOOLS_AXI_MCP_PATH]' "$(generated settings builder)")" \
    "$(jq -cn --arg server "$REPO_ROOT/servers/node_modules/chrome-devtools-mcp/build/src/bin/chrome-devtools-mcp.js" '[null, $server]')"
  [[ ! -e $HOME/.config/agent-team/confine ]]
}

# What a launch's settings <file> give the test route: the shell the router runs, the list and
# the project.
test_route() {
  jq -c '[.env.TEAM_TEST_SHELL, .env.TEAM_TEST_COMMANDS, .env.TEAM_TEST_PROJECT]' "$1"
}

NO_ROUTE='[null,null,null]'
LISTED='test_commands = ["cargo test", "bats"]'

# The list of LISTED as the settings give it, one command a line.
listed_lines() {
  printf 'cargo test\nbats'
}

# The line <task>'s session program holds for its one-argument form, the router's, or nothing:
# router_line <task> <stem>
router_line() {
  grep -F test-router "$(session_directory "$1" "$2")/bash" || true
}

# launches_routed <commands>: a builder of T7 is launched with the router as its shell's prefix and
# <commands> as the test commands of proj.
launches_routed() {
  local bash
  bash=$(command -v bash)
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -c '[.env.CLAUDE_CODE_SHELL, .env.CLAUDE_CODE_SHELL_PREFIX]' "$(generated settings builder)")" \
    "$(jq -cn --arg bash "$bash" --arg router "${CODE_CHECKOUT:-$REPO_ROOT}/bin/lib/test-router" '[$bash, $router]')"
  assert_equal "$(test_route "$(generated settings builder)")" \
    "$(jq -cn --arg bash "$bash" --arg commands "$1" '[$bash, $commands, "proj"]')"
}

@test "an unconfined builder runs every shell line past the router, with its project's test commands or the default without the key, and not with an empty list" {
  open_task T7
  registry --first "$LISTED" proj other
  launches_routed "$(listed_lines)"
  registry proj other
  # The list in force without the key, which team-cli's tests spell out.
  launches_routed "$("$REPO_ROOT/bin/team" project proj test_commands)"
  [[ ! -e $HOME/.config/agent-team/confine ]]
  registry --first 'test_commands = []' proj other
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
  assert_equal "$(test_route "$(generated settings builder)")" "$NO_ROUTE"
}

@test "a confined session of a project with test commands gets the list, and its program sends a prefixed line to the router" {
  registry --first 'confine = "on"'$'\n'"$LISTED" proj other
  open_task T7
  local role dir
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    dir=$(session_directory T7 "$role.proj")
    assert_equal "$(confinement "$(generated settings "$role")")" "$(confined_as T7 "$role.proj")"
    assert_equal "$(test_route "$(generated settings "$role")")" \
      "$(jq -cn --arg commands "$(listed_lines)" '[null, $commands, "proj"]')"
    assert_equal "$(router_line T7 "$role.proj")" \
      "[ \"\$#\" -ne 1 ] || exec '${CODE_CHECKOUT:-$REPO_ROOT}/bin/lib/test-router' '${CODE_CHECKOUT:-$REPO_ROOT}/bin/lib/confine-shell' --session '$dir/session.json' -- \"\$1\""
  done
}

@test "a topic, ops and T0 session get no test route, whatever their project lists" {
  registry --first "$LISTED" proj other
  open_task T7
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(confinement "$(generated settings ops)")" "$UNCONFINED"
  assert_equal "$(test_route "$(generated settings ops)")" "$NO_ROUTE"
  run_bin -0 team-worker T0 builder "$wt1" -- go
  assert_equal "$(test_route "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" "$NO_ROUTE"
  assert_equal "$(router_line T0 builder.proj)" ""
  : >"$TEAM_HOME/ledger.jsonl"
  open_topic T7
  run_bin -0 team-worker T7 topic "$wt1" -- go
  assert_equal "$(test_route "$(generated settings topic)")" "$NO_ROUTE"
  assert_equal "$(router_line T7 topic.proj)" ""
}

@test "a router path a shell prefix may not hold warns and launches without the test route" {
  fake_checkout
  echo "You build." >"$code/roles/builder.md"
  echo '{}' >"$code/settings/builder.json"
  registry --first "$LISTED" proj other
  open_task T7
  local what checkout=$code moved
  for what in zsh ' -x' "it's"; do
    moved=$BATS_TEST_TMPDIR/$what
    mv "$checkout" "$moved"
    checkout=$moved
    run --separate-stderr "$checkout/bin/team-worker" T7 builder "$wt1" -- go
    assert_equal "$status" 0
    assert_contains "$stderr" "team-worker: warning: $checkout/bin/lib/test-router holds "
    assert_contains "$stderr" ", which a shell prefix may not; launching without the test route"
    assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
    assert_equal "$(test_route "$(generated settings builder)")" "$NO_ROUTE"
  done
}

# pairs <kind> <path>...: the write entries, as a session file lists them.
pairs() {
  jq -cn '$ARGS.positional as $words | [range(0; $words | length; 2) | {kind: $words[.], path: $words[. + 1]}]' --args "$@"
}

# The write set of <role>'s launch named <session> on proj's $wt1 for T7, as bin/lib/confine-writes
# resolves for it, with the other task directories given, and its job tmp:
# role_writes <role> <session> [<task dir>...]
role_writes() {
  local wt tmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7 state=$HOME/.local/state/agent-team entries dir
  wt=$(realpath "$wt1")
  entries=(dir "$wt/.scratch" dir "$tmp" file /dev/null)
  # A Mac has no /proc, and confine-session leaves it out of the set.
  [[ ! -d /proc ]] || entries+=(tree /proc)
  entries+=(dir "$HOME/.chrome-devtools-axi/sessions/$2")
  if [[ $1 == planner ]]; then
    for dir in "${@:3}"; do entries+=(dir "$dir"); done
  fi
  [[ $1 == reviewer ]] || entries+=(dir "$TEAM_HOME/tasks/T7/ui")
  [[ $1 == topic ]] || entries+=(dir "$wt" dir "$state/stacks" dir "$state/capacity" file "$state/stacks.lock"
    file "$state/capacity.lock" file "$state/heavy.lock" dir "$HOME/.cache/agent-team/sessions/T7/$1.proj")
  # The job tmp the stub claude makes, as a running session has, which the launch adds once it has
  # the session's id.
  entries+=(dir "$HOME/.claude/jobs/4f2a9c1e/tmp")
  pairs "${entries[@]}"
}

# Holds the launch of <role> with the generated files' <stem> to the write domain: the shell and
# prefix as any confined launch's, the session file as session_written holds it with the role,
# <writes> and the role's env, the session tmp as Claude Code's temp directory, and axi's server
# the session directory's wrapper of the shared settings' one: write_confined <role> <stem> <writes>
write_confined() {
  local dir settings=$TEAM_HOME/tasks/T7/settings.$2.json tmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7 env
  dir=$(session_directory T7 "$2")
  assert_equal "$(confinement "$settings")" "$(confined_as T7 "$2")"
  session_written T7 "$2" "$wt1" 4f2a9c1e
  env=$(jq -cn --arg tmp "$tmp" '{NODE_COMPILE_CACHE: "\($tmp)/node-compile-cache",
    PWTEST_CACHE_DIR: "\($tmp)/playwright-transform", PUPPETEER_TMP_DIR: $tmp}')
  [[ $1 == topic ]] || env=$(jq -cn --arg tmp "$tmp" --arg cache "$HOME/.cache/agent-team/sessions/T7/$2" --arg home "$HOME" '{XDG_CACHE_HOME: $cache,
    npm_config_cache: "\($cache)/npm", npm_config_store_dir: "\($cache)/pnpm-store", GOMODCACHE: "\($cache)/go-mod",
    CARGO_HOME: "\($cache)/cargo", PIP_CACHE_DIR: "\($cache)/pip", UV_CACHE_DIR: "\($cache)/uv",
    NODE_COMPILE_CACHE: "\($cache)/node-compile-cache", PWTEST_CACHE_DIR: "\($cache)/playwright-transform",
    PUPPETEER_TMP_DIR: $cache, RUSTC_WRAPPER: "",
    SCCACHE_SERVER_UDS: "\($tmp)/sccache.sock", CODEGRAPH_TELEMETRY: "0", DO_NOT_TRACK: "1", PLAYWRIGHT_BROWSERS_PATH: "\($home)/.cache/ms-playwright",
    RUSTUP_HOME: "\($home)/.rustup"}')
  assert_equal "$(jq -c '[.role, .writes, .env // {}]' "$dir/session.json")" "$(jq -cn --arg role "$1" --argjson writes "$3" \
    --argjson env "$env" '[$role, $writes, $env]')"
  assert_equal "$(jq -c '[.env.CLAUDE_CODE_TMPDIR, .env.CHROME_DEVTOOLS_AXI_MCP_PATH]' "$settings")" \
    "$(jq -cn --arg tmp "$tmp" --arg wrapper "$dir/chrome-devtools-mcp.mjs" '[$tmp, $wrapper]')"
  assert_equal "$(stat -c %a "$dir/chrome-devtools-mcp.mjs")" 400
  grep -Fq "process.env.TMPDIR = '$tmp';" "$dir/chrome-devtools-mcp.mjs"
  grep -Fq "pathToFileURL('$REPO_ROOT/servers/node_modules/chrome-devtools-mcp/build/src/bin/chrome-devtools-mcp.js')" "$dir/chrome-devtools-mcp.mjs"
}

@test "a topic, planner and reviewer of a project with confine off each run write-confined: their role's write set, Claude Code's temp directory and axi's server in the session's own places" {
  registry --first 'confine = "off"' proj other
  open_task T7
  local role
  for role in planner reviewer; do
    run_bin -0 --separate-stderr team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(notes "$stderr")" ""
    write_confined "$role" "$role.proj" "$(role_writes "$role" "T7-$role")"
  done
  # The places the launch made for the set: the task directory, the session tmp, the folder of its
  # caches, axi's session directory and the task's ui/, each mode 700.
  local made
  for made in "$wt1/.scratch" "$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7" "$HOME/.cache/agent-team/sessions/T7/planner.proj" \
    "$HOME/.chrome-devtools-axi/sessions/T7-planner" "$TEAM_HOME/tasks/T7/ui"; do
    assert_equal "$(stat -c '%F %a' "$made")" "directory 700"
  done
  # On a kernel that holds writes, the planner's program writes its task directory, its ui/ and the
  # worktree, and is refused the box above the worktree.
  if (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 3)); then
    run "$(session_directory T7 planner.proj)/bash" \
      "echo a >$wt1/.scratch/in; echo b >$TEAM_HOME/tasks/T7/ui/in; echo c >$wt1/in; echo d >$HOME/slots/out"
    [[ $status -ne 0 && $output == *"Permission denied"* ]]
    [[ -f $wt1/.scratch/in && -f $TEAM_HOME/tasks/T7/ui/in && -f $wt1/in && ! -e $HOME/slots/out ]]
  fi
  # And with no confine key, the topic of a topic task.
  registry proj other
  : >"$TEAM_HOME/ledger.jsonl"
  open_topic T7
  run_bin -0 team-worker T7 topic "$wt1" -- go
  write_confined topic topic.proj "$(role_writes topic T7-topic)"
  # A builder beside them keeps the key's word, here none, and with no test command has no route.
  unrouted
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"
  assert_equal "$(ls "$HOME/.config/agent-team/confine/T7")" "planner.proj
reviewer.proj
topic.proj"
}

@test "a planner's other task directories are each other open worktree's, as the ledger names them at the launch" {
  local other own
  other=$(make_repo other)
  git -C "${other:?}" worktree add -q -b chore/T7-two "$HOME/slots/other/1"
  mkdir -p "$HOME/slots/other/1/.scratch/task"
  own=$(realpath "$HOME/slots/other/1/.scratch/task")
  open_task T7
  # One worktree: no other task directory.
  run_bin -0 team-worker T7 planner "$wt1" -- go
  write_confined planner planner.proj "$(role_writes planner T7-planner)"
  # The task adds a second project's worktree: the next launch takes its task directory, but not
  # its own worktree's, which its .scratch holds; a reviewer takes none.
  ledger_line --arg wt "$HOME/slots/other/1" '{ts: (now | todate), task: "T7", event: "worktree-added",
    project: "other", branch: "chore/T7-two", base: "main", base_sha: "0123456", worktree: $wt}'
  run_bin -0 team-worker T7 planner "$wt1" -- go
  write_confined planner planner.proj "$(role_writes planner T7-planner "$own")"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  write_confined reviewer reviewer.proj "$(role_writes reviewer T7-reviewer)"
  # From the second worktree, the first's task directory is the other one, once it is there.
  run_bin -0 --separate-stderr team-worker T7 planner "$HOME/slots/other/1" -- go
  assert_contains "$stderr" "confine-session: left $(realpath "$wt1")/.scratch/task out of the planner's write set, since it is missing"
  mkdir "$wt1/.scratch/task"
  run_bin -0 team-worker T7 planner "$HOME/slots/other/1" -- go
  assert_equal "$(jq -c '[.writes[] | select(.path | endswith("/.scratch/task")) | .path]' \
    "$(session_directory T7 planner.other)/session.json")" "$(jq -cn --arg dir "$(realpath "$wt1")/.scratch/task" '[$dir]')"
}

@test "a shared settings file naming no Chrome server refuses a write-confined launch, nothing started or logged" {
  fake_checkout
  jq 'del(.env.CHROME_DEVTOOLS_AXI_MCP_PATH)' "$code/settings/worker.json" >"$code/w.json"
  mv "$code/w.json" "$code/settings/worker.json"
  open_task T7
  run_fake T7 planner "$wt1" -- go
  assert_equal "$status" 1
  assert_equal "$output" "team-worker: $code/settings/worker.json names no CHROME_DEVTOOLS_AXI_MCP_PATH, the server a write-confined session's wrapper starts"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
}

# Skips below Landlock ABI 3, where no lead launches: needs_write_domain
needs_write_domain() {
  (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 3)) || skip "this machine's kernel holds no lead to a write set"
}

# Opens T7 in $wt1 as a task drawn for <setup>, its builder's model the one the draw logs with it:
# drawn_task <setup>
drawn_task() {
  local model=opus
  [[ $1 != sonnet ]] || model=sonnet
  thread T7
  opened T7 proj feat/T7-task "$wt1" "$(jq -cn --arg setup "$1" --arg model "$model" '{builder_setup: $setup, builder_model: $model}')"
}

@test "a builder of a task drawn for the lead setup starts as the lead: its toolkit, Opus at the builders' window, the guard's hooks in its settings and the lead's write set" {
  needs_write_domain
  registry --first 'confine = "off"' proj other
  drawn_task lead
  run_bin -0 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(notes "$stderr")" ""
  local settings prompt dir
  settings=$(generated settings builder) prompt=$(prompt_file) dir=$(session_directory T7 builder.proj)
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg kit "$REPO_ROOT/toolkits/lead" '[$kit]')"
  assert_equal "$(bg_calls | jq -c '[index("--model") as $i | .[$i + 1]] + [index("--autocompact") as $i | .[$i + 1]]')" '["opus","120k"]'
  assert_equal "$(launches | jq -c '[.toolkits, .model, .autocompact]')" '[["lead"],"opus","120k"]'
  assert_equal "$(jq -r .env.AGENT_TEAM_SETUP "$settings")" lead
  # No tool folder: the lead's shell may write one, and its hooks, outside the confinement, would
  # load the compiled code in it.
  assert_equal "$(tool_env "$settings")" '[null,null,null]'
  # Each of the guard's hooks, with the session's own directory and the prompt file it was given.
  assert_equal "$(jq -c '[.hooks | to_entries[] | .key as $event | .value[] | .matcher as $matcher | .hooks[]
      | select(.args[1] == "lead") | [$event, $matcher, .command, .args[2:], .onFailure]] | sort' "$settings")" \
    "$(jq -cn --arg team "$REPO_ROOT/bin/team" --arg dir "$dir" --arg prompt "$prompt" '["--dir", $dir, "--prompt", $prompt] as $args
      | [["PostToolUse", "Bash|TaskStop"], ["PostToolUseFailure", "Bash"],
         ["PreToolUse", "Edit|Write|MultiEdit|NotebookEdit|Bash|Agent|Monitor"], ["SubagentStart", null], ["SubagentStop", null]]
      | map(. + [$team, $args, "block"])')"
  assert_contains "$(<"$prompt")" "sops/builder-lead.md"
  # The shared hooks and the builder's rules stand beside them.
  assert_equal "$(jq '[.hooks.PreToolUse[].hooks[] | select(.args == ["guard", "fence"])] | length' "$settings")" \
    "$(jq '[.hooks.PreToolUse[].hooks[] | select(.args == ["guard", "fence"])] | length' "$REPO_ROOT/settings/worker.json")"
  # The shell program is the lead's, though its project's confine key is off: each call may bring
  # its own set, and the session's holds neither the worktree nor its git directory.
  assert_equal "$(confinement "$settings")" "$(confined_as T7 builder.proj)"
  assert_equal "$(jq -c --arg wt "$(realpath "$wt1")" '[.role, .calls, ([.writes[].path] | index($wt)), ([.writes[].path] | index("\($wt)/.scratch") != null)]' \
    "$dir/session.json")" '["lead",true,null,true]'
  run "$dir/bash" "echo a >$wt1/.scratch/in; echo b >$wt1/out"
  [[ $status -ne 0 && $output == *"Permission denied"* ]]
  [[ -f $wt1/.scratch/in && ! -e $wt1/out ]]
}

@test "only the builder of a task drawn for the lead setup, with no rescue launched, takes the lead toolkit, and one passed to any other launch is dropped" {
  needs_write_domain
  unrouted
  drawn_task lead
  run_bin -0 team-worker T7 reviewer "$wt1" --toolkit lead -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.role, .toolkits]')" '["reviewer",[]]'
  assert_equal "$(plugin_dirs)" '[]'
  assert_equal "$(jq -r '.env.AGENT_TEAM_SETUP // "none"' "$(generated settings reviewer)")" none
  # Passed as well as drawn, it is taken once.
  run_bin -0 team-worker T7 builder "$wt1" --toolkit lead -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.role, .toolkits]')" '["builder",["lead"]]'
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg kit "$REPO_ROOT/toolkits/lead" '[$kit]')"
  # Once a rescue was launched, a later builder of the task is a plain one too.
  ledger_line --arg wt "$wt1" '{ts: (now | todate), task: "T7", event: "launch", role: "builder", session: "aaaa1111", worktree: $wt, toolkits: [], model: "opus", model_from: "task", rescue: true}'
  run_bin -0 team-worker T7 builder "$wt1" --toolkit lead -- go
  assert_equal "$(launches | tail -n 1 | jq -c '[.role, .toolkits, .model]')" '["builder",[],"opus"]'
  assert_equal "$(plugin_dirs)" '[]'
  assert_equal "$(jq -r '.env.AGENT_TEAM_SETUP // "none"' "$(generated settings builder)")" none
  assert_equal "$(confinement "$(generated settings builder)")" "$UNCONFINED"

  local setup
  for setup in sonnet opus; do
    : >"$TEAM_HOME/ledger.jsonl"
    drawn_task "$setup"
    run_bin -0 team-worker T7 builder "$wt1" --toolkit lead -- go
    assert_equal "$(launches | tail -n 1 | jq -c '[.toolkits, .model]')" "[[],\"$setup\"]"
    assert_equal "$(plugin_dirs)" '[]'
  done
  again T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit lead -- go
  assert_equal "$(launches | tail -n 1 | jq -c .toolkits)" '[]'
}

@test "a machine that cannot hold a lead to a write set refuses its launch, with nothing started or logged" {
  local calls logged reason="this machine cannot hold a lead to writing no code: it takes Linux with Landlock ABI 3 or later"
  drawn_task lead
  # A kernel of Landlock ABI 2, which cannot refuse a truncation.
  fake_checkout
  echo "You build." >"$code/roles/builder.md"
  echo '{}' >"$code/settings/builder.json"
  rm "$code/bin/lib/confine.py"
  echo 'print(2)' >"$code/bin/lib/confine.py"
  calls=$(bg_calls | wc -l) logged=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_fake T7 builder "$wt1" -- go
  assert_equal "$status $output" "1 team-worker: $reason"
  assert_equal "$(bg_calls | wc -l) $(wc -l <"$TEAM_HOME/ledger.jsonl")" "$calls $logged"
  # A Mac, whose Seatbelt this trial does not try.
  as_macos
  refused_launch "$reason" T7 builder "$wt1" -- go
}

@test "lsp is refused on the builder of a task with a builder setup, and on no other launch" {
  fake_checkout
  mkdir "$code/toolkits/lsp"
  echo "You build." >"$code/roles/builder.md"
  echo '{}' >"$code/settings/builder.json"
  local setup
  for setup in sonnet opus lead; do
    : >"$TEAM_HOME/ledger.jsonl"
    drawn_task "$setup"
    run_fake T7 builder "$wt1" --toolkit lsp -- go
    assert_equal "$status $output" "1 team-worker: T7 has a builder setup, $setup, so its builder takes no lsp toolkit: a second trial would confound the setups'"
    assert_equal "$(launches)$(bg_calls)" ""
  done
  sed -i 's/^toolkits = \[/&"lsp", /' "$TEAM_HOME/projects.toml"
  again T7
  run_fake T7 builder "$wt1" --toolkit lsp -- go
  assert_equal "$status" 0
  assert_equal "$(launches | jq -c .toolkits)" '["lsp"]'
}

@test "a T0 builder given the lead toolkit starts as the lead, so the load check can try it" {
  needs_write_domain
  run_bin -0 team-worker T0 builder "$wt1" --toolkit lead -- go
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg kit "$REPO_ROOT/toolkits/lead" '[$kit]')"
  assert_equal "$(t0_writes builder.proj)" "$(jq -cn --arg tmp "$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T0" '["lead", true, $tmp]')"
  assert_equal "$(jq -r .env.AGENT_TEAM_SETUP "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" lead
  assert_equal "$(tool_env "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" '[null,null,null]'
}

@test "only a T0 lead's settings take the team program the load check names" {
  needs_write_domain
  export TEAM_LOAD_CHECK_CLI=/opt/probe/team
  run_bin -0 team-worker T0 builder "$wt1" --toolkit lead -- go
  assert_equal "$(jq -r .env.TEAM_CLI "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" /opt/probe/team
  run_bin -0 team-worker T0 builder "$wt1" -- go
  assert_equal "$(jq -r .env.TEAM_CLI "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" null
  drawn_task lead
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -c '[.env.AGENT_TEAM_SETUP, .env.TEAM_CLI]' "$(generated settings builder)")" '["lead",null]'
}

# What a T0 launch with the generated files' <stem> confines its writes to, as JSON: the session
# file's role and whether it names a write set, and Claude Code's temp directory: t0_writes <stem>
t0_writes() {
  jq -c --slurpfile settings "$TEAM_HOME/tasks/T0/settings.$1.json" '[.role, has("writes"), $settings[0].env.CLAUDE_CODE_TMPDIR]' \
    "$(session_directory T0 "$1")/session.json"
}

@test "T0, the load check, is always confined but for ops, whatever its project says or with none" {
  ops_stub
  local role tmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T0
  for role in topic planner builder reviewer; do
    run_bin -0 team-worker T0 "$role" "$wt1" -- go
    assert_equal "$(confinement "$TEAM_HOME/tasks/T0/settings.$role.proj.json")" "$(confined_as T0 "$role.proj")"
    session_written T0 "$role.proj" "$wt1" "${lines[-1]}"
  done
  # Its topic, planner and reviewer are write-confined, its builder to the roots alone.
  for role in topic planner reviewer; do
    assert_equal "$(t0_writes "$role.proj")" "$(jq -cn --arg role "$role" --arg tmp "$tmp" '[$role, true, $tmp]')"
  done
  assert_equal "$(t0_writes builder.proj)" '[null,false,null]'
  run_bin -0 team-worker T0 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(confinement "$TEAM_HOME/tasks/T0/settings.ops.json")" "$UNCONFINED"
  # A worktree of no registered project (the code checkout's) is confined too.
  code_worktree
  run_bin -0 team-worker T0 builder "$HOME/slots/loose/1" -- go
  assert_equal "$(confinement "$TEAM_HOME/tasks/T0/settings.builder.json")" "$(confined_as T0 builder)"
  session_written T0 builder "$HOME/slots/loose/1" "${lines[-1]}"
  run_bin -0 team-worker T0 reviewer "$HOME/slots/loose/1" -- go
  session_written T0 reviewer "$HOME/slots/loose/1" "${lines[-1]}"
  assert_equal "$(t0_writes reviewer)" "$(jq -cn --arg tmp "$tmp" '["reviewer", true, $tmp]')"
}

@test "every hook of a worker role's settings is in exec form, which Claude Code runs without the shell prefix" {
  local file
  for file in "$REPO_ROOT"/settings/*.json "$REPO_ROOT/toolkits/lead/settings.json"; do
    assert_equal "$file: $(jq -c '[.hooks // {} | .[][] | .hooks[] | select((.args | type) != "array") | .command]' "$file")" "$file: []"
    assert_equal "$file: $(jq -c '[.hooks // {} | .[][] | .hooks[] | select(.command | test("[ \"]")) | .command]' "$file")" "$file: []"
  done
}

@test "the browser toolkit adds its plugin directory and no MCP server" {
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit browser -- go
  assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" \
    "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/browser"]')"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.builder.proj.json")" '{"mcpServers":{}}'
  assert_equal "$(launches | jq -c .toolkits)" '["browser"]'
}

# The Foldkit DevTools server's project root is the session's worktree, by its real path, so the
# wrapper confines it to that worktree's dev servers (tests/toolkits/effect-devtools.test.mjs).
@test "the effect toolkit adds its plugin directory and the Foldkit DevTools server, rooted at the worktree, for all but a planner" {
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit effect -- go
  assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" \
    "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/effect"]')"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.builder.proj.json")" \
    "$(jq -cn --arg code "$REPO_ROOT" --arg wt "$(realpath "$wt1")" '{mcpServers: {"foldkit-devtools": {command: "node",
      args: ["\($code)/toolkits/effect/scripts/foldkit-devtools-mcp.mjs"], env: {FOLDKIT_PROJECT_ROOT: $wt}}}}')"
  assert_equal "$(launches | jq -c .toolkits)" '["effect"]'
  # A reviewer gets it too; a planner, who runs no dev server, gets the plugin and no server, as the
  # toolkit's mcp-roles.json says.
  run_bin -0 team-worker T7 reviewer "$wt1" --toolkit effect -- go
  assert_equal "$(jq -c '.mcpServers | del(.team) | keys' "$TEAM_HOME/tasks/T7/mcp.reviewer.proj.json")" '["foldkit-devtools"]'
  run_bin -0 team-worker T7 planner "$wt1" --toolkit effect -- go
  assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" \
    "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/effect"]')"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.planner.proj.json")" '{"mcpServers":{}}'
}

# rust-analyzer is declared in the plugin's manifest, which Claude Code reads from the plugin
# directory, so the toolkit adds no MCP server for any role (tests/toolkits/rust.test.mjs).
@test "the rust toolkit adds its plugin directory and no MCP server, for the planner, the builder and the reviewer" {
  local role kits
  open_task T7
  for role in planner builder reviewer; do
    echo "role: $role" >&2
    kits='["rust"]'
    [[ $role != planner ]] || kits='["rust","look"]'
    run_bin -0 team-worker T7 "$role" "$wt1" --toolkit rust -- go
    assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" \
      "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/rust"]')"
    assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.$role.proj.json")" '{"mcpServers":{}}'
    assert_equal "$(launches | tail -n 1 | jq -c .toolkits)" "$kits"
  done
}

# The language servers are declared in the plugin's manifest, as rust's is. The user-level installs
# of Anthropic's two language server plugins are off for each role, with the toolkit or without it.
@test "the lsp toolkit adds its plugin directory alone and no MCP server, and the settings turn Anthropic's LSP plugins off, for the planner, the builder and the reviewer" {
  local role kits off='[false,false]'
  local plugins='[.enabledPlugins["typescript-lsp@claude-plugins-official", "pyright-lsp@claude-plugins-official"]]'
  open_task T7
  for role in planner builder reviewer; do
    echo "role: $role" >&2
    kits='["lsp"]'
    [[ $role != planner ]] || kits='["lsp","look"]'
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq -c "$plugins" "$(generated settings "$role")")" "$off"
    run_bin -0 team-worker T7 "$role" "$wt1" --toolkit lsp -- go
    assert_equal "$(bg_calls | tail -n 1 | jq -c '[.[indices("--plugin-dir")[] + 1]]')" \
      "$(jq -cn --arg k "$REPO_ROOT/toolkits" --argjson kits "$kits" '$kits | map("\($k)/\(.)")')"
    assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.$role.proj.json")" '{"mcpServers":{}}'
    assert_equal "$(launches | tail -n 1 | jq -c .toolkits)" "$kits"
    assert_equal "$(jq -c "$plugins" "$(generated settings "$role")")" "$off"
  done
}

@test "the spec-review toolkit adds its plugin directory and no MCP server" {
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit spec-review -- go
  assert_equal "$(bg_calls | tail -n 1 | jq -c '[index("--plugin-dir") as $i | .[$i + 1]]')" \
    "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/toolkits/spec-review"]')"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.builder.proj.json")" '{"mcpServers":{}}'
  assert_equal "$(launches | jq -c .toolkits)" '["spec-review"]'
}

# fixture_projects: the registry fixture (tests/fixtures/projects.toml), in which conventioner lists
# prod-read and prod-write and agent-team none, with a git checkout at both primary checkouts and
# linked worktrees of them: $conv_wt and $conv_wt2 of conventioner's, $at_wt of agent-team's.
fixture_projects() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  conv=$HOME/Documents/projects/personal/Conventioner at=$HOME/agent-team
  conv_wt=$HOME/wt/conventioner-1 conv_wt2=$HOME/wt/conventioner-2 at_wt=$HOME/wt/agent-team-1
  local repo
  for repo in "$conv" "$at"; do
    git init -q -b main "$repo"
    git -C "${repo:?}" commit -q --allow-empty -m "chore: start"
    # The base branches a launch reads the project's instructions from, holding none.
    git -C "${repo:?}" update-ref refs/remotes/origin/dev HEAD
    git -C "${repo:?}" update-ref refs/remotes/origin/main HEAD
  done
  git -C "${conv:?}" worktree add -q -b feat/T8-conv "$conv_wt"
  git -C "${conv:?}" worktree add -q -b feat/T9-conv "$conv_wt2"
  git -C "${at:?}" worktree add -q -b feat/T7-team "$at_wt"
}

# The tail of every refusal of a toolkit its project does not list.
UNLISTED="a new toolkit for a project takes Daniel's yes, then its name in that project's toolkits line in projects.toml"

@test "a toolkit the worktree's project does not list is refused, naming the project, its list and Daniel's yes, with nothing started or logged" {
  fixture_projects
  ops_stub
  thread T7
  opened T7 agent-team feat/T7-team "$at_wt"
  ops_refused "toolkit 'browser' is not one of agent-team's toolkits in projects.toml (it lists none): $UNLISTED" \
    T7 builder "$at_wt" --toolkit browser -- go
  thread T8
  opened T8 conventioner feat/T8-conv "$conv_wt"
  ops_refused "toolkit 'effect' is not one of conventioner's toolkits in projects.toml (prod-read, prod-write): $UNLISTED" \
    T8 reviewer "$conv_wt" --toolkit effect -- go
  # One toolkit listed and one not: the launch is refused, before Discord is read.
  ops_refused "toolkit 'vercel-read' is not one of conventioner's toolkits in projects.toml (prod-read, prod-write): $UNLISTED" \
    T8 ops "$conv_wt" --toolkit prod-read --toolkit vercel-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(message_reads)" ""
  # The project is the one the ledger's open worktree names, whichever checkout the worktree is of.
  thread T9
  opened T9 agent-team feat/T9-conv "$conv_wt2"
  ops_refused "toolkit 'prod-read' is not one of agent-team's toolkits in projects.toml (it lists none): $UNLISTED" \
    T9 ops "$conv_wt2" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  run_bin -0 team-worker --help
  assert_contains "$output" "A worker gets only the toolkits its worktree's project lists in the registry (team project's"
  run_bin -0 team project --help=full
  assert_contains "$output" "an allow list"$'\n'"                   team-worker enforces"
}

@test "a toolkit the worktree's project lists launches as today, and so does a launch with no toolkit" {
  fixture_projects
  ops_stub
  thread T8
  opened T8 conventioner feat/T8-conv "$conv_wt"
  run_bin -0 team-worker T8 ops "$conv_wt" --toolkit prod-read --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(launches | jq -c '{task, role, project, toolkits}')" \
    '{"task":"T8","role":"ops","project":"conventioner","toolkits":["prod-read","prod-write"]}'
  thread T7
  opened T7 agent-team feat/T7-team "$at_wt"
  run_bin -0 team-worker T7 builder "$at_wt" -- go
  assert_equal "$(launches | tail -n 1 | jq -c '{task, role, project, toolkits}')" \
    '{"task":"T7","role":"builder","project":"agent-team","toolkits":[]}'
  assert_equal "$(bg_calls | wc -l)" 2
  check_passes_unchained
}

@test "T0 takes the registered project at the worktree's main checkout; a worktree of no registered project gets no toolkit" {
  fixture_projects
  ops_stub
  # The code checkout's repository is no project of the fixture's.
  code_worktree
  ops_refused "$(realpath "$HOME/slots/loose/1") is a worktree of $CODE_CHECKOUT, which is no registered project's primary checkout in projects.toml, so a worker there gets no toolkit (asked for: browser effect)" \
    T0 builder "$HOME/slots/loose/1" --toolkit browser --toolkit effect -- go
  run_bin -0 team-worker T0 builder "$HOME/slots/loose/1" -- go
  run_bin -0 team-worker T0 ops "$conv_wt" --toolkit prod-read --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(bg_calls | wc -l)" 2
}

@test "T0 takes any toolkit but a production one whatever its worktree's project lists; a production one needs the project to list it" {
  fixture_projects
  ops_stub
  run_bin -0 team-worker T0 builder "$at_wt" --toolkit browser --toolkit effect -- go
  assert_equal "$(bg_calls | jq -c '[.[index("--plugin-dir") + 1], .[index("--plugin-dir") + 3]]')" \
    "$(jq -cn --arg k "$REPO_ROOT/toolkits" '["\($k)/browser", "\($k)/effect"]')"
  : >"$STUB_CALLS/claude.log"
  ops_refused "toolkit 'vercel-read' is not one of agent-team's toolkits in projects.toml (it lists none): $UNLISTED" \
    T0 ops "$at_wt" --toolkit vercel-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  ops_refused "toolkit 'prod-read' is not one of agent-team's toolkits in projects.toml (it lists none): $UNLISTED" \
    T0 ops "$at_wt" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  ops_refused "toolkit 'vercel-read' is not one of agent-team's toolkits in projects.toml (it lists none): $UNLISTED" \
    T0 ops "$at_wt" --toolkit vercel-read --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
}

@test "the existing toolkit refusals come first and unchanged, on a project that lists none" {
  fixture_projects
  ops_stub
  thread T7
  opened T7 agent-team feat/T7-team "$at_wt"
  run_bin -2 team-worker T7 builder "$at_wt" --toolkit coordinator -- go
  assert_contains "$output" "toolkit 'coordinator' is the coordinator's own (claude-coordinator loads it)"
  run_bin -2 team-worker T7 builder "$at_wt" --toolkit frontend -- go
  assert_contains "$output" "toolkit 'frontend' is Daniel's own"
  run_bin -1 team-worker T7 builder "$at_wt" --toolkit prod-read -- go
  assert_equal "$output" "team-worker: toolkit 'prod-read' is for the ops role only"
  run_bin -1 team-worker T7 ops "$at_wt" --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$output" "team-worker: prod-write needs --toolkit prod-read beside it"
  run_bin -1 team-worker T7 ops "$at_wt" --toolkit prod-read -- go
  assert_equal "$output" "team-worker: the ops role needs --request <the link to Daniel's Discord message>"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}
# unlist <toolkit>...: take each toolkit out of every project's toolkits line in the test's
# registry, so the project no longer lists it.
unlist() {
  local kit
  for kit in "$@"; do
    sed -i "s/\"$kit\", //" "$TEAM_HOME/projects.toml"
  done
}

# template_brief <task> <template>: a brief of <task>, brief-work.md, with the record team-brief
# writes beside it naming <template>, and the first prompt that names it in $brief_prompt.
template_brief() {
  mkdir -p "$TEAM_HOME/tasks/$1"
  echo "the brief" >"$TEAM_HOME/tasks/$1/brief-work.md"
  jq -cn --arg template "$2" '{template: $template, project: "proj", values: {}}' >"$TEAM_HOME/tasks/$1/brief-work.json"
  brief_prompt="Read your brief at $TEAM_HOME/tasks/$1/brief-work.md"
}

# The plugin directories of the last session started, in order.
plugin_dirs() {
  bg_calls | tail -n 1 | jq -c '. as $call | [indices("--plugin-dir")[] | $call[. + 1]]'
}

# again <task>: the ledger emptied and <task> opened again, so the next launch is its first.
again() {
  : >"$TEAM_HOME/ledger.jsonl"
  open_task "$1"
}

@test "a delivering builder's launch gets the spec-review toolkit its project does not list, after any given and never twice" {
  unlist spec-review
  local template kits
  kits=$REPO_ROOT/toolkits
  for template in builder-deliver builder-round builder-fix; do
    again T7
    template_brief T7 "$template"
    run_bin -0 team-worker T7 builder "$wt1" -- "$brief_prompt"
    assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/spec-review"]')"
    assert_equal "$(launches | jq -c '{template, toolkits}')" "$(jq -cn --arg t "$template" '{template: $t, toolkits: ["spec-review"]}')"
    assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.builder.proj.json")" '{"mcpServers":{}}'
  done
  # After a toolkit the launch was given, which its project lists.
  again T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit browser -- "$brief_prompt"
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/browser", "\($k)/spec-review"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["browser","spec-review"]'
  # Given by hand or carried from an earlier launch, it is not doubled.
  again T7
  run_bin -0 team-worker T7 builder "$wt1" --toolkit spec-review --toolkit browser -- "$brief_prompt"
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/spec-review", "\($k)/browser"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["spec-review","browser"]'
  run_bin -0 team-log --check
  # A toolkit that is not skills-only still needs the project's line, on a delivery too.
  unlist rust
  again T7
  refused_launch "toolkit 'rust' is not one of proj's toolkits in projects.toml (prod-read, prod-write, vercel-read, prod-mongo, browser, effect, lsp, kit-a, kit-b, kit-c): $UNLISTED" \
    T7 builder "$wt1" --toolkit rust -- "$brief_prompt"
}

@test "a planner's and a topic session's launch gets the look toolkit its project does not list, after any given and never twice" {
  local kits=$REPO_ROOT/toolkits request role
  open_task T7
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/look"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["look"]'
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.planner.proj.json")" '{"mcpServers":{}}'
  # After a toolkit the launch was given, and once when it was given by hand or carried from an
  # earlier launch.
  again T7
  run_bin -0 team-worker T7 planner "$wt1" --toolkit browser -- go
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/browser", "\($k)/look"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["browser","look"]'
  again T7
  run_bin -0 team-worker T7 planner "$wt1" --toolkit look --toolkit browser -- go
  assert_equal "$(launches | jq -c .toolkits)" '["look","browser"]'
  : >"$TEAM_HOME/ledger.jsonl"
  open_topic T7
  run_bin -0 team-worker T7 topic "$wt1" -- go
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/look"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["look"]'
  # No other session gets it unasked: a builder, a reviewer, an ops session, nor T0, the load check.
  for role in builder reviewer; do
    again T7
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$role: $(plugin_dirs)" "$role: []"
  done
  again T7
  ops_stub
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$kits" '["\($k)/prod-read"]')"
  run_bin -0 team-worker T0 planner "$wt1" -- go
  assert_equal "$(plugin_dirs)" '[]'
}

@test "a ticket builder, a launch with no brief record and a reviewer get no delivery toolkit; given spec-review unlisted they launch with it, and another unlisted toolkit is refused as before" {
  unlist spec-review rust
  local unlisted="toolkit 'rust' is not one of proj's toolkits in projects.toml (prod-read, prod-write, vercel-read, prod-mongo, browser, effect, lsp, kit-a, kit-b, kit-c): $UNLISTED"
  # launch: "<role> <template, or none for a prompt naming no brief>"; own: what the role's launch
  # gets unasked, a planner's look.
  local launch role template prompt own
  for launch in "builder builder-ticket" "builder builder-merge-base" "builder resume" "builder none" \
    "reviewer reviewer" "reviewer builder-deliver" "planner builder-deliver"; do
    read -r role template <<<"$launch"
    prompt=go
    own='[]'
    [[ $role != planner ]] || own='["look"]'
    if [[ $template != none ]]; then
      template_brief T7 "$template"
      prompt=$brief_prompt
    fi
    again T7
    run_bin -0 team-worker T7 "$role" "$wt1" -- "$prompt"
    assert_equal "$launch: $(plugin_dirs | jq -c 'map(sub(".*/"; ""))') $(launches | jq -c .toolkits)" "$launch: $own $own"
    # The exemption: a skills-only toolkit needs no line in the project's list, on any launch.
    again T7
    run_bin -0 team-worker T7 "$role" "$wt1" --toolkit spec-review -- "$prompt"
    assert_equal "$launch: $(plugin_dirs)" \
      "$launch: $(jq -cn --arg k "$REPO_ROOT/toolkits" --argjson own "$own" '["spec-review"] + $own | map("\($k)/\(.)")')"
    assert_equal "$launch: $(launches | jq -c .toolkits)" "$launch: $(jq -cn --argjson own "$own" '["spec-review"] + $own')"
    # rust has hooks/, so it is checked against the list, alone or beside spec-review.
    again T7
    refused_launch "$unlisted" T7 "$role" "$wt1" --toolkit rust -- "$prompt"
    refused_launch "$unlisted" T7 "$role" "$wt1" --toolkit spec-review --toolkit rust -- "$prompt"
  done
}

# skills_only_kit <name>: a fixture toolkit of the fake checkout that is skills-only: a plain
# manifest, a README, one agent, one skill, and evals holding what no session loads.
skills_only_kit() {
  local dir=$code/toolkits/$1
  mkdir -p "$dir/.claude-plugin" "$dir/agents" "$dir/skills/look" "$dir/evals/case/hooks"
  echo '{"name": "kit", "version": "0.1.0", "description": "A kit.", "author": {"name": "A"}}' >"$dir/.claude-plugin/plugin.json"
  echo "# kit" >"$dir/README.md"
  printf '%s\n' --- "name: reader" "description: Reads." "tools: [Read]" --- "You read. hooks: none of yours." >"$dir/agents/reader.md"
  printf '%s\n' --- "name: look" "description: Looks." --- "# Look" "mcpServers: this line is prose." >"$dir/skills/look/SKILL.md"
  echo '{"mcpServers": {"x": {"command": "x"}}}' >"$dir/evals/.mcp.json"
  echo '{}' >"$dir/evals/case/hooks/hooks.json"
  echo "echo scaffold" >"$dir/evals/case/scaffold.sh"
}

@test "a skills-only toolkit launches unlisted, whatever its evals hold, and one with a server, hook, script or any other file is refused unlisted" {
  fake_checkout
  skills_only_kit kit-s
  open_task T7
  run_fake T7 planner "$wt1" --toolkit kit-s -- go
  assert_equal "$status" 0
  assert_equal "$(plugin_dirs)" "$(jq -cn --arg k "$code/toolkits" '["\($k)/kit-s", "\($k)/look"]')"
  assert_equal "$(launches | jq -c .toolkits)" '["kit-s","look"]'
  # Nothing but a README is skills-only too, and so is the kit with no evals.
  mkdir "$code/toolkits/kit-r"
  echo "# kit" >"$code/toolkits/kit-r/README.md"
  skills_only_kit kit-n
  rm -r "${code:?}/toolkits/kit-n/evals"
  # Every listed key, a comment, a blank line and a value that goes on over indented lines hold.
  printf '%s\n' $'--- \t' "# an agent" "name: reader" "description: >" "  Reads, and names no hook" "" "  of its own." \
    "tools: [Read]" "model: inherit" "omitClaudeMd: true" --- "You read." >"$code/toolkits/kit-n/agents/reader.md"
  # So do lines that end with a carriage return and a line feed.
  printf '%s\r\n' --- "name: look" "description: Looks." 'argument-hint: "[<dir>]"' --- "# Look" 'Look, then run `id` with $ARGUMENTS and $1.' >"$code/toolkits/kit-n/skills/look/SKILL.md"
  local kit
  for kit in kit-r kit-n; do
    again T7
    run_fake T7 planner "$wt1" --toolkit "$kit" -- go
    assert_equal "$kit: $status $(launches | jq -c .toolkits)" "$kit: 0 [\"$kit\",\"look\"]"
  done

  # Each variant is the skills-only kit with one change, which puts it back under the allow list.
  local change dir calls logged n=0
  local -a changes=(
    'echo "{\"mcpServers\": {}}" >.mcp.json'
    'echo "{}" >.lsp.json'
    'mkdir hooks && echo "{}" >hooks/hooks.json'
    'mkdir scripts'
    'mkdir commands'
    'mkdir bin'
    'echo "{}" >settings.json'
    'echo "notes" >NOTES.md'
    'jq ".mcpServers = {}" .claude-plugin/plugin.json >m && mv m .claude-plugin/plugin.json'
    'jq ".hooks = {}" .claude-plugin/plugin.json >m && mv m .claude-plugin/plugin.json'
    'echo "[]" >.claude-plugin/plugin.json'
    'echo "not json" >.claude-plugin/plugin.json'
    'echo "{}" >.claude-plugin/marketplace.json'
    'sed -i "2i hooks:" agents/reader.md'
    'sed -i "2i mcpServers: {x: {command: x}}" agents/reader.md'
    'sed -i "2i \"hooks\" : {}" skills/look/SKILL.md'
    'sed -i "2i mcpServers:" skills/look/SKILL.md'
    'echo "echo run" >agents/run.sh'
    'mkdir agents/more'
    'echo "echo run" >skills/look/run.sh'
    'mkdir skills/look/scripts'
    'echo "loose" >skills/loose.md'
    # A symbolic link at each level, each to the same entry of a skills-only kit, so only the
    # link is the change.
    'rm README.md && ln -s ../kit-s/README.md README.md'
    'rm -r evals && ln -s ../kit-s/evals evals'
    'rm -r .claude-plugin && ln -s ../kit-s/.claude-plugin .claude-plugin'
    'rm .claude-plugin/plugin.json && ln -s ../../kit-s/.claude-plugin/plugin.json .claude-plugin/plugin.json'
    'rm -r agents && ln -s ../kit-s/agents agents'
    'rm agents/reader.md && ln -s ../../kit-s/agents/reader.md agents/reader.md'
    'rm -r skills && ln -s ../kit-s/skills skills'
    'rm -r skills/look && ln -s ../../kit-s/skills/look skills/look'
    'rm skills/look/SKILL.md && ln -s ../../../kit-s/skills/look/SKILL.md skills/look/SKILL.md'
    # A key of a frontmatter nested under another, in single quotes, as a YAML explicit key, and
    # in a file that opens with a byte order mark.
    'printf "%s\n" --- "name: reader" "meta:" "  hooks: {}" --- "You read." >agents/reader.md'
    "printf '%s\n' --- \"'hooks': {}\" 'name: look' --- '# Look' >skills/look/SKILL.md"
    'printf "%s\n" --- "name: reader" "? hooks" ": {}" --- "You read." >agents/reader.md'
    'printf "%s\n" --- "name: look" "? mcpServers" ": {}" --- "# Look" >skills/look/SKILL.md'
    'sed -i "2i hooks:" agents/reader.md && sed -i "1s/^/\xEF\xBB\xBF/" agents/reader.md'
    'sed -i "2i mcpServers:" skills/look/SKILL.md && sed -i "1s/^/\xEF\xBB\xBF/" skills/look/SKILL.md'
    # A key no text match reads as hooks: one spelled with an escape, and an alias as the key.
    'printf "%s\n" --- "name: reader" "\"h\\x6foks\": {}" --- "You read." >agents/reader.md'
    'printf "%s\n" --- "name: reader" "description: &a hooks" "*a : {}" --- "You read." >agents/reader.md'
    # So a frontmatter line that is not indented, blank or a comment opens with a listed key:
    # any other key, a merge key, a frontmatter indented as a whole and one that never ends are
    # refused.
    'sed -i "2i allowed-tools: Bash" skills/look/SKILL.md'
    'sed -i "2i permissionMode: bypassPermissions" agents/reader.md'
    'sed -i "2i name : reader" agents/reader.md'
    'sed -i "2i <<: {x: 1}" agents/reader.md'
    'printf "%s\n" --- "  name: reader" "  description: Reads." --- "You read." >agents/reader.md'
    'printf "%s\n" --- "name: reader" "You read." >agents/reader.md'
    # A second key on a listed key's line, after a line break that is no line feed: a lone
    # carriage return, U+0085, U+2028 and U+2029.
    'printf "%b\n" --- "name: reader\r\"h\\\\x6foks\": {}" --- "You read." >agents/reader.md'
    'printf "%b\n" --- "name: reader\xC2\x85\"h\\\\x6foks\": {}" --- "You read." >agents/reader.md'
    'printf "%b\n" --- "name: look\xE2\x80\xA8\"h\\\\x6foks\": {}" --- "# Look" >skills/look/SKILL.md'
    'printf "%b\n" --- "name: look\xE2\x80\xA9\"h\\\\x6foks\": {}" --- "# Look" >skills/look/SKILL.md'
    # An opening line Claude Code may take as a frontmatter's and a reader of plain ASCII would
    # not: --- and then a no-break space, a zero width no-break space, a form feed, a vertical tab.
    'printf "%b\n" "---\xC2\xA0" "name: reader" "hooks: {}" --- "You read." >agents/reader.md'
    'printf "%b\n" "---\xEF\xBB\xBF" "name: reader" "hooks: {}" --- "You read." >agents/reader.md'
    'printf "%b\n" "---\f" "name: look" "hooks: {}" --- "# Look" >skills/look/SKILL.md'
    'printf "%b\n" "---\v" "name: look" "hooks: {}" --- "# Look" >skills/look/SKILL.md'
    'printf "%b\n" "---x" "name: reader" --- "You read." >agents/reader.md'
    # A file that does not open with a frontmatter: none at all, an empty file, a blank line or a
    # space before the opening line.
    'echo "You read." >agents/reader.md'
    ': >skills/look/SKILL.md'
    'sed -i "1s/^/\\n/" agents/reader.md'
    'sed -i "1s/^/ /" skills/look/SKILL.md'
    # A byte in a frontmatter that is no printable ASCII: a letter outside ASCII, a no-break
    # space alone on a line, a tab in a value and as an indent, a form feed.
    'printf "%b\n" --- "name: reader" "description: caf\xC3\xA9" --- "You read." >agents/reader.md'
    'printf "%b\n" --- "name: reader" "\xC2\xA0" --- "You read." >agents/reader.md'
    'printf "%b\n" --- "name: look" "description: a\tb" --- "# Look" >skills/look/SKILL.md'
    'printf "%b\n" --- "name: look" "description:" "\tLooks." --- "# Look" >skills/look/SKILL.md'
    'printf "%b\n" --- "name: reader" "description: a\fb" --- "You read." >agents/reader.md'
    # A NUL byte, which an awk that holds a line as a C string would end the line at.
    'printf "%b\n" --- "name: reader" "\0\"h\\\\x6foks\": {}" --- "You read." >agents/reader.md'
    'printf "%b\n" --- "name: reader\0\"h\\\\x6foks\": {}" --- "You read." >agents/reader.md'
    # A command Claude Code would run from a skill's body when the skill is used: an exclamation
    # mark and a command in backticks, and a fence that ends in an exclamation mark.
    'printf "%s\n" "!\`id\`" >>skills/look/SKILL.md'
    'printf "%s\n" "\`\`\`!" "id" "\`\`\`" >>skills/look/SKILL.md'
    # A command only Claude Code's text of the skill holds, once it has filled the arguments in:
    # so an exclamation mark anywhere in a skill file, its frontmatter included, is a doubt.
    'printf "%s\n" "!\$ARGUMENTS\`id\`" >>skills/look/SKILL.md'
    'printf "%s\n" "\`\`\`\$ARGUMENTS!" "id" "\`\`\`" >>skills/look/SKILL.md'
    'printf "%s\n" "!\$1" >>skills/look/SKILL.md'
    'echo "Stop! Then look." >>skills/look/SKILL.md'
    'sed -i "s/^description: Looks\.$/description: Looks!/" skills/look/SKILL.md'
    # A command in a name, which Claude Code's text of a skill opens with: a skill directory or an
    # agent file whose name is not lowercase letters, digits and dashes.
    'printf "%s\n" "id" "\`\`\`" >>skills/look/SKILL.md && mv skills/look "skills/\`\`\`!"'
    'mv skills/look "skills/a !\`id\`"'
    'mv skills/look skills/aside && mv skills/aside skills/Look'
    'mv skills/look skills/look_up'
    'mv skills/look skills/look.v2'
    'mv skills/look "skills/look up"'
    'mv agents/reader.md agents/aside.md && mv agents/aside.md agents/Reader.md'
    'mv agents/reader.md agents/reader_two.md'
    'mv agents/reader.md agents/reader.v2.md'
    'mv agents/reader.md "agents/read er.md"'
    'mv agents/reader.md agents/.md'
  )
  for change in "${changes[@]}"; do
    n=$((n + 1))
    kit=kit-v$n dir=$code/toolkits/kit-v$n
    skills_only_kit "$kit"
    (cd "${dir:?}" && eval "$change")
    again T7
    calls=$(bg_calls | wc -l) logged=$(wc -l <"$TEAM_HOME/ledger.jsonl")
    run_fake T7 planner "$wt1" --toolkit "$kit" -- go
    assert_equal "$change: $status" "$change: 1"
    assert_equal "$change: $output" "$change: team-worker: toolkit '$kit' is not one of proj's toolkits in projects.toml (prod-read, prod-write, vercel-read, prod-mongo, browser, effect, rust, lsp, spec-review, kit-a, kit-b, kit-c): $UNLISTED"
    assert_equal "$change: $(bg_calls | wc -l) $(wc -l <"$TEAM_HOME/ledger.jsonl")" "$change: $calls $logged"
  done
  # The toolkit's own name is in that text too: one that is not lowercase letters, digits and
  # dashes is under the allow list, whatever it holds.
  for kit in kit_u Kit-u kit.u 'kit u' 'kit!u'; do
    skills_only_kit "$kit"
    again T7
    calls=$(bg_calls | wc -l)
    run_fake T7 planner "$wt1" --toolkit "$kit" -- go
    assert_equal "$kit: $status" "$kit: 1"
    assert_contains "$output" "team-worker: toolkit '$kit' is not one of proj's toolkits in projects.toml"
    assert_equal "$kit: $(bg_calls | wc -l)" "$kit: $calls"
  done
}

@test "a toolkit name that is no plain directory name is refused at the command line, a skills-only directory outside toolkits/ included" {
  fake_checkout
  skills_only_kit kit-s
  # A directory outside toolkits/ that reads as skills-only, as one a worker could write.
  mkdir -p "$code/elsewhere/kit"
  echo "# kit" >"$code/elsewhere/kit/README.md"
  open_task T7
  local name calls logged
  calls=$(bg_calls | wc -l) logged=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  for name in ../elsewhere/kit kit-s/ kit-s/evals kit-s/../kit-s ./kit-s . .. ../toolkits/kit-s "$code/toolkits/kit-s" ''; do
    run_fake T7 planner "$wt1" --toolkit "$name" -- go
    assert_equal "'$name': $status" "'$name': 2"
    assert_contains "$output" "unknown toolkit '$name'"
    assert_equal "'$name': $(bg_calls | wc -l) $(wc -l <"$TEAM_HOME/ledger.jsonl")" "'$name': $calls $logged"
  done
  # So a delivery's own toolkit is never passed twice under a second spelling.
  template_brief T7 builder-deliver
  run_bin -2 team-worker T7 builder "$wt1" --toolkit spec-review/ -- "$brief_prompt"
  assert_contains "$output" "unknown toolkit 'spec-review/'"
  assert_equal "$(bg_calls | wc -l) $(wc -l <"$TEAM_HOME/ledger.jsonl")" "$calls $logged"
}

@test "the help states the delivery toolkits, the look toolkit, the skills-only exemption, its reason and the property" {
  run_bin -0 team-worker --help
  assert_contains "$output" "A builder's launch whose brief's template is builder-deliver, builder-round or builder-fix gets"
  assert_contains "$output" "A planner's and a topic session's launch gets the look toolkit the same way, and T0 only by name."
  assert_contains "$output" "A skills-only toolkit needs no line in its project's toolkits list, on any launch"
  assert_contains "$output" "the list keeps MCP servers and
production access per project, and a skills-only toolkit starts"
  assert_contains "$output" "Skills-only is read from the toolkit's own files at each launch"
  assert_contains "$output" "none a symbolic link"
  assert_contains "$output" "a comment or indented opens with name, description,"
  assert_contains "$output" "tools, model, omitClaudeMd or argument-hint and a colon, the first of them not indented, and none"
  assert_contains "$output" "has hooks or mcpServers before a colon or opens with ? (a YAML explicit key), so a file this"
  assert_contains "$output" "each of those files holds no NUL byte and opens with a frontmatter, a"
  assert_contains "$output" "first line of --- and then only spaces and tabs, with nothing before it"
  assert_contains "$output" "holds only printable ASCII, a carriage return at its"
  assert_contains "$output" "end aside, and each of them that is not blank"
  assert_contains "$output" "which no session loads, may hold anything. No"
  assert_contains "$output" "skill file holds an exclamation mark anywhere, since Claude Code runs a command a skill's text"
  assert_contains "$output" "lowercase letters, digits and dashes, since Claude Code's text of a skill opens with the skill"
  assert_contains "$output" "a name that is empty, holds a"$'\n'"slash or is . or .. is a usage error (exit 2)"
}

@test "the worker settings take away the tools and skills no worker uses, and the check notices a named one" {
  open_task T7
  local settings role tool
  # Workflow too: its description allows it only on the user's opt-in to multi-agent
  # orchestration, which no worker has, and a deny rule drops its definition from the context.
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    for tool in Artifact DesignSync ScheduleWakeup CronCreate RemoteTrigger SendFeedback AskUserQuestion EnterWorktree Workflow; do
      jq -e --arg t "$tool" '.permissions.deny | index($t) != null' "$settings" >/dev/null ||
        { echo "the $role settings have no deny rule for $tool" >&2; return 1; }
    done
    for tool in Bash Read Edit Write Agent Skill ToolSearch SendMessage ListAgents Monitor WebFetch WebSearch; do
      if jq -e --arg t "$tool" '.permissions.deny | index($t) != null' "$settings" >/dev/null; then
        echo "the $role settings deny $tool, which workers use" >&2 && return 1
      fi
    done
    # A question of looks is drawn by the look toolkit's skill, so the general one stays off.
    assert_equal "$role: $(jq -r .skillOverrides.prototype "$settings")" "$role: off"
  done
  assert_equal "$(jq -c '.skillOverrides | [.lavish, .loop, .implement, .["code-review"]]' "$settings")" '["off","off","off",null]'
  # A brief that names a skill or tool the settings take away fails the check.
  echo 'Run `/implement` on it.' >"$BATS_TEST_TMPDIR/brief.md"
  run keeps_named "$settings" "$BATS_TEST_TMPDIR/brief.md"
  assert_equal "$status" 1
  echo 'Then post it with ScheduleWakeup.' >"$BATS_TEST_TMPDIR/brief.md"
  run keeps_named "$settings" "$BATS_TEST_TMPDIR/brief.md"
  assert_equal "$status" 1
  echo 'Read `skills/code-review/SKILL.md` and use the `tdd` skill.' >"$BATS_TEST_TMPDIR/brief.md"
  run keeps_named "$settings" "$BATS_TEST_TMPDIR/brief.md"
  assert_equal "$status" 0
}

@test "every role's generated settings isolate peer machines" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq .isolatePeerMachines "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" true
  done
}

# The coordinator runs in bypass mode, and a prompting receiver (auto mode counts) holds a bypass
# sender's message for an approval nobody gives unless crossSessionInbound accepts it: the
# workers' own settings carry it, so no machine's user settings need to.
@test "every role's generated settings accept the coordinator's messages" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq -r .crossSessionInbound "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" accept
  done
}

# A skill's shell command runs as the skill loads, before any hook sees a Bash call, so no worker
# runs one: the worker settings turn them off under every role's own file.
@test "every role's generated settings turn off skill shell commands" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq -c .disableSkillShellExecution "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" true
  done
}

# The deny matrices (sudo and Claude sessions, Docker's prune commands, the 1Password CLI, another
# process's environment and the git hooks setting, team-run-approved, Discord) run on the source
# files in tests/repo.bats; here each role's generated deny list is proved to be those files', and
# one command of each rule family checks that the generated file is the one read.
@test "every role's generated deny list is settings/worker.json's then its role file's, placeholders filled, and denies one command of each rule family" {
  open_task T7
  local role settings command bin=$REPO_ROOT/bin
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    assert_equal "$(jq -c .permissions.deny "$settings")" "$(jq -cs --arg code "$REPO_ROOT" --arg dir "$TEAM_HOME/tasks/T7" \
      --arg role "$role" '.[0].permissions.deny + (.[1].permissions.deny // [])
        | map(gsub("@TEAM_CODE@"; $code) | gsub("@TASK_DIR@"; $dir) | gsub("@TASK@"; "T7") | gsub("@ROLE@"; $role))' \
      "$REPO_ROOT/settings/worker.json" "$REPO_ROOT/settings/$role.json")"
    # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
    for command in "sudo -n true" "claude --bg --name x go" "$HOME/.local/bin/claude agents" \
      "docker --context default volume prune" "op read op://agent-team/discord-bot-env/.env" "cat /proc/1234/environ" \
      "git config --unset core.hooksPath" "git -c core.hooksPath=/dev/null commit -m x" "$bin/team-run-approved T7 fix" \
      "$bin/team ask T7 sign-in --file q.md" "cat ~/.claude/channels/discord/.env" "$bin/team post --coordinator --file q.md"; do
      denied_in "$settings" "$command" || { echo "$role allows: $command" >&2; return 1; }
    done
  done
}

# Whether an allow rule of <settings> matches <command> and no deny rule does, a rule's * matching
# any text as Claude Code's does, untraced: allowed_in <settings> <command>
allowed_in() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced allowed_in "$@"; return; }
  local rule
  denied_in "$1" "$2" && return 1
  while IFS= read -r rule; do
    # shellcheck disable=SC2053 # the rule is a glob
    [[ $2 == $rule ]] && return 0
  done < <(jq -r '.permissions.allow[]? | select(startswith("Bash(")) | .[5:-1]' "$1")
  return 1
}

@test "a planner runs only its own task's interview post and wait, by its generated allow rules, and every role's settings name its task" {
  open_task T7
  local role settings command bin=$REPO_ROOT/bin
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(jq -r .env.AGENT_TEAM_TASK "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" T7
  done
  settings=$TEAM_HOME/tasks/T7/settings.planner.proj.json
  # --attach after --file needs no rule of its own; team post holds what it may send.
  for command in "$bin/team post --interview T7 --file $HOME/w/.scratch/task/q1.md" \
    "$bin/team post --interview T7 --file $HOME/w/.scratch/task/q1.md --attach $HOME/w/.scratch/task/shots/1.png --attach $HOME/w/.scratch/task/shots/2.png" \
    "$bin/team post --interview T7 --retract 1564000000000000001" \
    "$bin/team-thread wait T7" "$bin/team-thread wait T7 --after 1564000000000000001" \
    "$bin/team-ui T7 --capture" "$bin/team-ui T7 --capture --note-file $HOME/w/.scratch/task/note-1.md"; do
    allowed_in "$settings" "$command" || { echo "planner may not: $command" >&2; return 1; }
  done
  for command in "$bin/team post --interview T17 --file q.md" "$bin/team post T7 --file q.md" \
    "$bin/team post --interview T17 --retract 1" "$bin/team post T7 --retract 1" \
    "$bin/team post T7 --retract 1" "$bin/team post --interview T17 --file q.md --attach a.png" \
    "$bin/team post T7 --file q.md --attach a.png" "$bin/team post --coordinator --file q.md --attach a.png" \
    "$bin/team-thread wait T17" "$bin/team-thread wait T7; $bin/team post --coordinator --file q.md" \
    "$bin/team-ui T17 --capture" "$bin/team-ui T17 --capture --note-file n" "$bin/team-ui T7 --walk start" \
    "$bin/team-ui T7 --walk stop" "$bin/team-ui T7 --attach a.png" "$bin/team-ui T7 --attach a.png --capture" \
    "$HOME/agent-team/bin/team-ui T7 --capture"; do
    if allowed_in "$settings" "$command"; then echo "planner may: $command" >&2; return 1; fi
  done
}

# Daniel's decision: a walk's planner captures through team-ui, and its walk gives it no MCP server.
@test "a planner launched while its interview walk is on gets no frontend server, and is still refused the toolkit" {
  open_task T7
  jq -cn '{ts: "2026-10-25T10:02:00Z", task: "T7", event: "walk", state: "on", conversation_kind: "interview"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -2 team-worker T7 planner "$wt1" --toolkit frontend -- go
  assert_contains "$output" "toolkit 'frontend' is Daniel's own"
  run_bin -0 team-worker T7 planner "$wt1" -- go
  assert_equal "$(jq -c '.mcpServers | has("frontend")' "$TEAM_HOME/tasks/T7/mcp.planner.proj.json")" false
}

# T177's builder was refused gh pr ready on its own draft PR, which no rule allowed.
@test "a builder may mark a PR ready for review, never back to a draft, and no other role may" {
  open_task T7
  local role settings command
  run_bin -0 team-worker T7 builder "$wt1" -- go
  settings=$TEAM_HOME/tasks/T7/settings.builder.proj.json
  for command in "gh pr ready https://github.com/me/shop/pull/5" "gh pr ready 5 --repo me/shop" \
    "gh-axi pr ready 5"; do
    allowed_in "$settings" "$command" || { echo "builder may not: $command" >&2; return 1; }
  done
  for command in "gh pr ready https://github.com/me/shop/pull/5 --undo" "gh pr ready --undo 5" \
    "gh-axi pr ready 5 --undo"; do
    denied_in "$settings" "$command" || { echo "builder may: $command" >&2; return 1; }
  done
  for role in planner reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    for command in "gh pr ready https://github.com/me/shop/pull/5" "gh-axi pr ready 5"; do
      if allowed_in "$settings" "$command"; then echo "$role may: $command" >&2; return 1; fi
    done
  done
}

# A branch_ci project's builder ends its round with team-ci-run on the head it pushed, and reruns
# or cancels the run an infrastructure failure's line names; no other role's brief has either.
@test "a builder may run team-ci-run on its branch and rerun or cancel a CI run, never start a workflow by hand, and no other role may" {
  open_task T7
  local role settings command bin=$REPO_ROOT/bin sha=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  local -a ci=("$bin/team-ci-run proj feat/T7-one $sha" "$bin/team-ci-run proj feat/T7-one--03 $sha"
    "gh run rerun 7001 --repo me/proj" "gh run rerun 7001 --job 9001 --repo me/proj" "gh run cancel 7001 --repo me/proj"
    "gh-axi run rerun 7001 --repo me/proj" "gh-axi run cancel 7001 --repo me/proj")
  run_bin -0 team-worker T7 builder "$wt1" -- go
  settings=$TEAM_HOME/tasks/T7/settings.builder.proj.json
  for command in "${ci[@]}"; do
    allowed_in "$settings" "$command" || { echo "builder may not: $command" >&2; return 1; }
  done
  # Only the code checkout's team-ci-run, and only it starts a workflow's run.
  for command in "team-ci-run proj feat/T7-one $sha" "/elsewhere/bin/team-ci-run proj feat/T7-one $sha" \
    "gh workflow run ci.yml --repo me/proj --ref feat/T7-one" "gh-axi workflow run ci.yml --repo me/proj --ref feat/T7-one"; do
    if allowed_in "$settings" "$command"; then echo "builder may: $command" >&2; return 1; fi
  done
  for role in planner reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    settings=$TEAM_HOME/tasks/T7/settings.$role.proj.json
    for command in "${ci[@]}"; do
      if allowed_in "$settings" "$command"; then echo "$role may: $command" >&2; return 1; fi
    done
  done
}

@test "a closed task is refused, opened or legacy" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ledger_line '{ts: (now | todate), task: "T7", event: "closed", archive: [], returned: [], kept: []}'
  run_bin -1 team-worker T7 builder "$wt1" -- go
  assert_contains "$output" "T7 is closed"
  open_task T8
  ledger_line '{ts: "2026-10-01T00:00:00Z", task: "T8", event: "closed"}'
  run_bin -1 team-worker T8 builder "$wt2" -- go
  assert_contains "$output" "T8 is closed"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "launch_refusal's rows refuse a launch with their texts, nothing started or logged: Daniel's hold, an open ask, a feature task's build before its plan" {
  open_task T7
  # Daniel's hold refuses every role but ops, naming the word that lifts it.
  ledger_line '{ts: "2026-11-11T09:00:00Z", task: "T7", event: "held", reason: "Daniel: not before the release",
    cause: "daniel-hold", message: "1563000000000000044"}'
  refused_launch "T7 is on Daniel's hold since 2026-11-11T09:00:00Z (held-1): Daniel: not before the release; only Daniel's word lifts it: team-log T7 resumed id=held-1 message=<their message id>" \
    T7 builder "$wt1" -- go
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(launches | jq -r .role)" ops
  : >"$TEAM_HOME/ledger.jsonl"
  # An open ask refuses unless --past-ask names it; one naming no open ask is refused too.
  open_task T7
  ledger_line '{ts: "2026-11-11T09:30:00Z", task: "T7", event: "asked", id: "scope", text: "Which scope?"}'
  refused_launch "T7 has an unanswered ask, scope, since 2026-11-11T09:30:00Z; launch past it with --past-ask scope" \
    T7 reviewer "$wt1" -- go
  refused_launch "--past-ask nope names no unanswered ask of T7" T7 reviewer "$wt1" --past-ask scope --past-ask nope -- go
  # An id that starts with a dash reaches jq as an id, not an option.
  refused_launch "--past-ask --x names no unanswered ask of T7" T7 reviewer "$wt1" --past-ask scope --past-ask --x -- go
  run_bin -0 team-worker T7 reviewer "$wt1" --past-ask scope --past-ask scope -- go
  assert_equal "$(launches | jq -c .past_ask)" '["scope"]'
  run_bin -0 team-log --check
  # A launch with no --past-ask logs none.
  ledger_line '{ts: "2026-11-11T09:40:00Z", task: "T7", event: "answered", id: "scope", text: "This one.",
    message: "1563000000000000045"}'
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(launches | jq -c 'has("past_ask")')" $'true\nfalse'
}

@test "an ask that names tickets refuses only a builder of one of them, read from its brief, and the task's other launches go" {
  open_task T7
  ledger_line '{ts: "2026-11-11T09:30:00Z", task: "T7", event: "asked", id: "prune", text: "Prune phase 2?", tickets: ["03"]}'
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "Build ticket 03." >"$TEAM_HOME/tasks/T7/brief-build-03.md"
  echo "Build ticket 02." >"$TEAM_HOME/tasks/T7/brief-build-02.md"
  refused_launch "T7 has an unanswered ask, prune, since 2026-11-11T09:30:00Z; launch past it with --past-ask prune" \
    T7 builder "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-build-03.md"
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-build-02.md"
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  run_bin -0 team-worker T7 builder "$wt1" --past-ask prune -- "Read your brief at $TEAM_HOME/tasks/T7/brief-build-03.md"
  assert_equal "$(launches | jq -c '[.brief, .past_ask]')" '["brief-build-02",null]
[null,null]
["brief-build-03",["prune"]]'
  run_bin -0 team-log --check
}

@test "a feature task's builder or reviewer waits for its plan; its planner, and a research or small task's builder, go" {
  thread T7
  ledger_line --arg wt "$wt1" '{ts: (now | todate), task: "T7", event: "opened", project: "proj", path: "feature",
    type: "feat", title: "A task", branch: "feat/T7-one", base: "main", base_sha: "0123456", worktree: $wt}'
  local role
  for role in builder reviewer; do
    refused_launch "T7 is a feature task with no approved plan (no plan-approved), so it takes no $role yet" T7 "$role" "$wt1" -- go
  done
  run_bin -0 team-worker T7 planner "$wt1" -- go
  local path
  for path in research small; do
    : >"$TEAM_HOME/ledger.jsonl"
    thread T7
    ledger_line --arg wt "$wt1" --arg path "$path" '{ts: (now | todate), task: "T7", event: "opened", project: "proj",
      path: $path, type: "feat", title: "A task", branch: "feat/T7-one", base: "main", base_sha: "0123456", worktree: $wt}'
    run_bin -0 team-worker T7 builder "$wt1" -- go
  done
}

# The claude stub for an ops launch: claude agents --json lists $STUB_FIXTURES/agents.json (no
# session by default), and claude --bg starts a session.
ops_stub() {
  echo "${1:-[]}" >"$STUB_FIXTURES/agents.json"
  stub_script claude <<'SH'
if [[ $1 == agents ]]; then cat "$STUB_FIXTURES/agents.json"; exit 0; fi
printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.cwd"
echo "Started background session 5b3c0d2f (${*: -2:1}). Attach with: claude attach 5b3c0d2f"
SH
}

# prod-write's tools in both naming forms: the --mcp-config form and the plugin form.
PROD_WRITE_TOOLS=(insert-many update-many delete-many create-index drop-index)
prod_write_names() {
  local tool
  for tool in "${PROD_WRITE_TOOLS[@]}"; do
    echo "mcp__prod-write__$tool"
    echo "mcp__plugin_prod-write_prod-write__$tool"
  done
}

# assert_prod_write_gated <settings>: an ask rule names every prod-write tool in both forms, the
# glob proven live (T16 ticket 02) covers them all, and no allow rule matches any of them, read
# as a glob the way Claude Code reads a rule's *.
assert_prod_write_gated() {
  local name rule
  while IFS= read -r name; do
    jq -e --arg n "$name" '.permissions.ask | index($n) != null' "$1" >/dev/null ||
      { echo "no ask rule names $name" >&2; return 1; }
    # shellcheck disable=SC2053 # the rules are globs
    [[ $name == mcp__*prod-write* ]] || { echo "the ask glob misses $name" >&2; return 1; }
    while IFS= read -r rule; do
      # shellcheck disable=SC2053
      [[ $name != $rule ]] || { echo "allow rule $rule matches $name" >&2; return 1; }
    done < <(jq -r '.permissions.allow[]?' "$1")
  done < <(prod_write_names)
  jq -e '.permissions.ask | index("mcp__*prod-write*") != null' "$1" >/dev/null
}

@test "an ops launch whose toolkits would ask team-op-approve is refused where nothing answers, naming what Daniel runs, before a session or their message is used" {
  open_task T7
  ops_stub
  local request place=$TEAM_SYSTEM_ROOT/run/agent-team-op
  request=$(ops_request "$OPS_COORDINATOR")
  local -a launch=(T7 ops "$wt1" --toolkit prod-read --request "$request" -- go)
  local run_it="Daniel runs, in their own account and outside tmux, eval \$(op signin) and then ~/.local/bin/team-op-approve"

  # A desktop host asks only where the place is, since the servers then use it.
  mkdir -p "$place"
  ops_refused "nothing answers at $place/approve.sock (No such file or directory): $run_it" "${launch[@]}"

  # A headless host asks with the place or without it.
  rmdir "$place"
  stub_command uname
  stub_reply uname Linux
  stub_reply systemctl multi-user.target
  ops_refused "nothing answers at $place/approve.sock (there is no directory $place): $run_it" "${launch[@]}"
}

@test "an ops launch on a headless host starts where something answers at the place, on the message it was refused on" {
  [[ $(uname -s) == Linux ]] || skip "a socket under a test's directory is over macOS's path limit"
  open_task T7
  ops_stub
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  stub_reply systemctl multi-user.target
  run_bin -1 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  listen_at_the_approvers_place
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(launches | jq -r .session)" 5b3c0d2f
  end_approvers_listener
}

@test "an ops launch is restricted to the allowlisted tools and logs Daniel's request, its link and its message" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 --separate-stderr team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- Answer the request
  assert_equal "$output" "5b3c0d2f"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$wt1"

  local t=$TEAM_HOME/tasks/T7
  assert_equal "$(stub_calls claude | head -n 1)" '["agents","--json"]'
  assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg code "$REPO_ROOT" '["--bg",
    "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
    "--strict-mcp-config", "--mcp-config", "\($t)/mcp.ops.json",
    "--plugin-dir", "\($code)/toolkits/prod-read",
    "--settings", "\($t)/settings.ops.json",
    "--append-system-prompt-file", "\($code)/roles/ops.md",
    "--permission-mode", "auto", "--name", "T7-ops", "Answer the request"]')"
  # The message is read back from #coordinator, the one place its link names, through the door.
  assert_equal "$(message_reads)" "$OPS_COORDINATOR ${request##*/}"
  assert_equal "$(launches)" "$(jq -cn --arg wt "$wt1" --arg r "$request" '{task: "T7", event: "launch",
    role: "ops", session: "5b3c0d2f", worktree: $wt, toolkits: ["prod-read"], project: "proj",
    branch: "feat/T7-one", machine: "home-pc", category: "ops", model: "default", model_from: "default", effort: "default", effort_from: "default", request: $r,
    message: {door: "discord", id: ($r | split("/") | last)}}')"
  run_bin -0 team-log --check
}

@test "an ops launch on Daniel's message in the task's latest thread passes and logs it, one sent just inside the hour too" {
  open_task T7
  ops_stub
  local request
  request=$(ops_request 1563)
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(message_reads)" "1563 ${request##*/}"
  assert_equal "$(launches | jq -c '[.request, .message.id]')" "$(jq -cn --arg r "$request" '[$r, ($r | split("/") | last)]')"
  request=$(ops_request --ago 3540 1563)
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  run_bin -0 team-log --check
}

@test "an ops --request that is not a Discord message link is a malformed command line" {
  open_task T7
  ops_stub
  local bad
  for bad in load-check 3 https://discord.com/channels/1/2 https://discord.com/channels/1/2/3/4 \
    https://discord.com/channels/1/2/x http://discord.com/channels/1/2/3 https://example.com/channels/1/2/3 \
    'https://discord.com/channels/1/2/3?x' ' https://discord.com/channels/1/2/3' https://discord.com/channels/@me/2/3 \
    https://discord.com/channels/1/2/0123; do
    run_bin -2 team-worker T7 ops "$wt1" --toolkit prod-read --request "$bad" -- go
    assert_equal "$output" "team-worker: --request must link Daniel's Discord message, https://discord.com/channels/<guild>/<channel>/<message>, got '$bad'"
  done
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(message_reads)" ""
  assert_equal "$(launches)" ""
}

@test "an ops request outside #coordinator and the task's latest thread is refused naming both; T0's outside #coordinator" {
  open_task T7
  ledger_line '{ts: (now | todate), task: "T7", event: "conversation", conversation: "1564"}'
  ops_stub
  local request
  request=$(ops_request 1565)
  ops_refused "the request links a message in channel 1565, which is neither #coordinator ($OPS_COORDINATOR) nor T7's thread (1564): an ops launch needs Daniel's message in one of them" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  # The task's earlier thread is not its thread now.
  request=$(ops_request 1563)
  ops_refused "the request links a message in channel 1563, which is neither #coordinator ($OPS_COORDINATOR) nor T7's thread (1564): an ops launch needs Daniel's message in one of them" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  ops_refused "the request links a message in channel 1563, not #coordinator ($OPS_COORDINATOR): T0, the load check, has no thread, so its ops launch needs Daniel's message there" T0 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(message_reads)" ""
}

@test "an ops request Discord cannot show, not Daniel's or edited is refused with the verifier's reason" {
  open_task T7
  ops_stub
  local request id
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  rm "$DISCORD_STUB_DIR/message-$OPS_COORDINATOR-$id.json"
  ops_refused "message $id is not in #coordinator or the task's latest conversation" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  request=$(ops_request --author 999 1563)
  id=${request##*/}
  ops_refused "message $id is not Daniel's: its author is daniel (999)" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  request=$(ops_request 1563)
  id=${request##*/}
  jq '.edited_timestamp = "2026-11-01T10:05:00.000000+00:00"' "$DISCORD_STUB_DIR/message-1563-$id.json" >"$DISCORD_STUB_DIR/m"
  mv "$DISCORD_STUB_DIR/m" "$DISCORD_STUB_DIR/message-1563-$id.json"
  ops_refused "message $id was edited, so it is not the text Daniel sent; ask for the word again in a new message" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
}

@test "an ops request sent more than an hour before the launch is refused naming when, before Discord is read" {
  open_task T7
  ops_stub
  local request id sent
  grep -qx 'OPS_REQUEST_MAX_AGE=3600' "$REPO_ROOT/bin/lib/team.sh"
  request=$(ops_request --ago 3660 "$OPS_COORDINATOR")
  id=${request##*/}
  sent=$(date -ud "@$(((id >> 22) / 1000 + 1420070400))" +%FT%TZ)
  ops_refused "Discord message $id was sent at $sent, more than 60 minutes before this launch, the limit for an ops request: ask Daniel for a new message" T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  ops_refused "Discord message $id was sent at $sent, more than 60 minutes before this launch, the limit for an ops request: ask Daniel for a new message" T0 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(message_reads)" ""
}

@test "an ops request another ops launch used is refused naming that launch: in the ledger, an older launch's request, or T0's record" {
  open_task T7
  open_task T5
  ops_stub
  local request id at used
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  at=$(jq -r 'select(.event == "launch") | .ts' "$TEAM_HOME/ledger.jsonl")
  : >"$STUB_CALLS/claude.log"
  # A relaunch, of this task, another or T0, needs a new message.
  used="Discord message $id asked for T7's ops launch 5b3c0d2f at $at already: each ops launch needs a new message of Daniel's"
  run_bin team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$status" 1
  assert_equal "$output" "team-worker: $used"
  run_bin team-worker T5 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$output" "team-worker: $used"
  run_bin team-worker T0 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$output" "team-worker: $used"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(jq -c 'select(.event == "launch") | .session' "$TEAM_HOME/ledger.jsonl")" '"5b3c0d2f"'

  # A launch from before message was logged names the id at the end of its request; a
  # builder's launch, or a request whose id only ends in the same digits, used none.
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  ledger_line --arg r "$request" '{ts: "2026-11-01T10:00:00Z", task: "T5", event: "launch", role: "ops", session: "0d0d0d0d", worktree: "/w", toolkits: ["prod-read"], request: $r}'
  run_bin team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$output" "team-worker: Discord message $id asked for T5's ops launch 0d0d0d0d at 2026-11-01T10:00:00Z already: each ops launch needs a new message of Daniel's"
  # A launch in the new names (version 2's) holds its message as a door reference.
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  ledger_line --arg m "$id" '{ts: "2026-11-01T11:00:00Z", task: "T5", event: "launch", role: "ops", session: "0c0c0c0c", worktree: "/w", toolkits: ["prod-read"], message: {door: "discord", id: $m}}'
  run_bin team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$output" "team-worker: Discord message $id asked for T5's ops launch 0c0c0c0c at 2026-11-01T11:00:00Z already: each ops launch needs a new message of Daniel's"
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  ledger_line --arg r "https://discord.com/channels/1/2/9$id" '{ts: "2026-11-01T10:00:00Z", task: "T5", event: "launch", role: "ops", session: "0e0e0e0e", worktree: "/w", toolkits: ["prod-read"], request: $r}'
  ledger_line --arg r "$request" '{ts: "2026-11-01T10:00:00Z", task: "T5", event: "launch", role: "builder", session: "0f0f0f0f", worktree: "/w", toolkits: [], request: $r}'
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go

  # T0 logs nothing, so its launch records its message in the machine's state, which counts too.
  local record=$HOME/.local/state/agent-team/ops-requests
  request=$(ops_request "$OPS_COORDINATOR")
  id=${request##*/}
  run_bin -0 team-worker T0 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$(wc -l <"$record")" 1
  [[ $(cat "$record") =~ ^$id\ ([0-9T:-]+Z)\ 5b3c0d2f$ ]]
  at=${BASH_REMATCH[1]}
  : >"$STUB_CALLS/claude.log"
  used="Discord message $id asked for T0's ops launch 5b3c0d2f at $at (~/.local/state/agent-team/ops-requests) already: each ops launch needs a new message of Daniel's"
  run_bin team-worker T0 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$status" 1
  assert_equal "$output" "team-worker: $used"
  run_bin team-worker T7 ops "$wt1" --toolkit prod-read --request "$request" -- go
  assert_equal "$output" "team-worker: $used"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(wc -l <"$record")" 1

  run_bin -0 team-worker --help
  assert_contains "$output" "https://discord.com/channels/<guild>/<channel>/<message>"
  assert_contains "$output" "OPS_REQUEST_MAX_AGE seconds (an hour, bin/lib/team.sh)"
  assert_contains "$output" "a line of ~/.local/state/agent-team/ops-requests"
  assert_contains "$output" "so a relaunch"
}

@test "the generated ops MCP config starts the real prod-read launcher with an ops launch's role and holds no secret" {
  open_task T7
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  local mcp=$TEAM_HOME/tasks/T7/mcp.ops.json
  assert_equal "$(jq -c "del(.mcpServers.team)" "$mcp")" "$(jq -cn --arg code "$REPO_ROOT" '{mcpServers: {"prod-read": {command: "node",
    args: ["\($code)/toolkits/prod-read/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "ops"}}}}')"
  run -1 grep -Eq '@TEAM_CODE@|@TASK@|mongodb(\+srv)?://|MDB_MCP|op://|password' "$mcp"
  # The worker settings' deny rules name mongodb+srv:// themselves.
  run -1 grep -Eq 'mongodb(\+srv)?://|MDB_MCP_CONNECTION|op://|password' \
    <(jq 'del(.permissions.deny)' "$TEAM_HOME/tasks/T7/settings.ops.json")
}

@test "the generated ops settings allow only prod-read, vercel-read, prod-mongo and the answer file's edits, ask for every prod-write tool, and deny every outbound tool and the backups folder" {
  open_task T7
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  local s=$TEAM_HOME/tasks/T7/settings.ops.json rule
  assert_equal "$(jq -c .permissions.allow "$s")" '["mcp__team__report","mcp__codegraph__codegraph_explore","mcp__prod-read__*","mcp__vercel-read__*","mcp__prod-mongo__*","Edit(./.scratch/answer.md)"]'
  # The write hook holds the session to that one file, and blocks when it fails.
  assert_equal "$(jq -c '[.hooks.PreToolUse[].hooks[] | select(.command | endswith("/scratch-only-edits"))
    | [.command, .args, .onFailure, .timeout]]' "$s")" \
    "$(jq -cn --arg c "$REPO_ROOT/bin/hooks/scratch-only-edits" '[[$c, [".scratch/answer.md"], "block", 30]]')"
  # The write rules hold even in a read session, where prod-write is not loaded.
  assert_prod_write_gated "$s"
  assert_equal "$(jq '.permissions.ask | length' "$s")" 11
  for rule in Bash WebFetch WebSearch Agent NotebookEdit Artifact ArtifactComments ArtifactData SendUserFile \
    PushNotification SendFeedback DesignSync EnterWorktree CronCreate RemoteTrigger ScheduleWakeup \
    'Read(//proc/**)' 'Bash(op *)' 'Bash(gh pr merge*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$s" >/dev/null ||
      { echo "missing deny rule $rule" >&2; return 1; }
  done
  # A worktree's .env files (Conventioner's back-end/.env among them) at any depth. Claude Code
  # applies Read rules to Grep and Glob too, and never matches a Grep(path) or Glob(path) rule.
  jq -e '.permissions.deny | index("Read(**/.env*)") != null' "$s" >/dev/null
  # Daniel's backups folder holds real data and migration output: the session's file tools never
  # open it, whichever toolkits it has. A Read rule covers Grep and Glob and an Edit rule Write,
  # whose own path rules Claude Code accepts but never matches.
  assert_equal "$(jq -c '[.permissions.deny[] | select(contains("conventioner-backups") and (startswith("Bash(") | not))]' "$s")" \
    '["Read(~/conventioner-backups/**)","Edit(~/conventioner-backups/**)"]'
  assert_equal "$(jq -r '.permissions.deny[] | select(test("^(Grep|Glob|Write)\\("))' "$s")" ""
  assert_equal "$(jq -c .env.MCP_TIMEOUT "$s")" '"120000"'
  # --restricted ignores the user settings, and without this the coordinator's replies (the
  # write protocol's answers) never reach the session (T16 ticket 04's live check).
  assert_equal "$(jq -r .crossSessionInbound "$s")" accept
  # The same for the push of a permission prompt to Daniel's phone: without these no write
  # prompt reached it (T16 ticket 08's first live run).
  assert_equal "$(jq -c '[.remoteControlAtStartup, .inputNeededNotifEnabled]' "$s")" '[true,true]'
  # The Skill tool is there for the toolkits' skills only: without this the bundled skills and the
  # built-in commands the Skill tool reaches (/init, /security-review) came too (T16 ticket 09's
  # live check).
  assert_equal "$(jq -r .disableBundledSkills "$s")" true
  # A skill's inline shell would run a command in a role that has no shell.
  assert_equal "$(jq -r .disableSkillShellExecution "$s")" true
  # disableBundledSkills leaves the built-in plugin that carries the plugin-authoring skill (T16
  # ticket 09's second live check), which the worker settings turn off for every worker, as they
  # do the built-in easel plugin and its chart tool.
  assert_equal "$(jq -c .enabledPlugins "$s")" \
    '{"discord@claude-plugins-official":false,"mongodb-atlas@claude-plugins-official":false,"typescript-lsp@claude-plugins-official":false,"pyright-lsp@claude-plugins-official":false,"cc-plugin-plugin-authoring@builtin":false,"cc-plugin-easel@builtin":false}'
  # The shared hooks come first (team guard fence on Bash, a tool ops lacks, and the session records
  # guard on its reads and on Bash), then the role's own.
  assert_equal "$(jq -r '.hooks.PreToolUse[] | "\(.matcher) \(.hooks[0].command)"' "$s" | sed -n 1,3p)" \
    "Bash $REPO_ROOT/bin/team
Read|Grep|Glob|Bash $REPO_ROOT/bin/hooks/session-records-guard
Edit|Write|MultiEdit|NotebookEdit $REPO_ROOT/bin/hooks/scratch-only-edits"
  # The ops log goes to the team home's task directory, which is not this checkout's in a test.
  local event
  for event in PreToolUse PostToolUse PostToolUseFailure; do
    assert_equal "$(jq -c --arg e "$event" '[.hooks[$e][].hooks[0] | select(.command | endswith("/ops-log"))
      | [.command, .args]]' "$s")" \
      "$(jq -cn --arg c "$REPO_ROOT/bin/hooks/ops-log" --arg t "$TEAM_HOME/tasks/T7" '[[$c, [$t]]]')"
  done
}

@test "a write launch adds prod-write's plugin and server beside prod-read's, every write tool behind an ask rule" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --toolkit prod-write --request "$request" -- Make the change
  local t=$TEAM_HOME/tasks/T7
  assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg code "$REPO_ROOT" '["--bg",
    "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
    "--strict-mcp-config", "--mcp-config", "\($t)/mcp.ops.json",
    "--plugin-dir", "\($code)/toolkits/prod-read", "--plugin-dir", "\($code)/toolkits/prod-write",
    "--settings", "\($t)/settings.ops.json",
    "--append-system-prompt-file", "\($code)/roles/ops.md",
    "--permission-mode", "auto", "--name", "T7-ops", "Make the change"]')"

  local mcp=$t/mcp.ops.json
  assert_equal "$(jq -c "del(.mcpServers.team)" "$mcp")" "$(jq -cn --arg code "$REPO_ROOT" '{mcpServers: {
    "prod-read": {command: "node", args: ["\($code)/toolkits/prod-read/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "ops"}},
    "prod-write": {command: "node", args: ["\($code)/toolkits/prod-write/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "ops"}}}}')"
  run -1 grep -Eq '@TEAM_CODE@|@TASK@|mongodb(\+srv)?://|MDB_MCP|op://|password' "$mcp"

  local s=$t/settings.ops.json
  assert_prod_write_gated "$s"
  assert_equal "$(jq -c .permissions.allow "$s")" '["mcp__team__report","mcp__codegraph__codegraph_explore","mcp__prod-read__*","mcp__vercel-read__*","mcp__prod-mongo__*","Edit(./.scratch/answer.md)"]'
  # The ops log's hooks cover both toolkits' tools, and block a write whose line is lost.
  assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/ops-log"))
    | "\(.matcher) \(.hooks[0].onFailure)"' "$s")" '^mcp__.*(prod-(read|write|mongo)|vercel-read).*__ block'
  run -1 grep -Eq 'mongodb(\+srv)?://|MDB_MCP_CONNECTION|op://|password' <(jq 'del(.permissions.deny)' "$s")

  assert_equal "$(launches | jq -c '[.toolkits, .request]')" "$(jq -cn --arg r "$request" '[["prod-read", "prod-write"], $r]')"
  run_bin -0 team-log --check
}

# The ops log hook's matcher, read from <settings>, matches each <name>: matcher_matches <settings>
# <name>...
matcher_matches() {
  local matcher name
  matcher=$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/ops-log")) | .matcher' "$1")
  for name in "${@:2}"; do
    grep -Eq "$matcher" <<<"$name" || { echo "the ops log matcher $matcher misses $name" >&2; return 1; }
  done
}

@test "a Vercel launch adds vercel-read's plugin and server, alone or beside prod-read's, its tools allowed and logged in both naming forms" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local t=$TEAM_HOME/tasks/T7 set
  for set in vercel-read 'prod-read vercel-read'; do
    : >"$STUB_CALLS/claude.log"
    local kits args=() plugins=() kit
    read -ra kits <<<"$set"
    for kit in "${kits[@]}"; do args+=(--toolkit "$kit"); plugins+=(--plugin-dir "$REPO_ROOT/toolkits/$kit"); done
    run_bin -0 team-worker T7 ops "$wt1" "${args[@]}" --request "$(ops_request "$OPS_COORDINATOR")" -- Answer the request
    assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg code "$REPO_ROOT" \
      --argjson plugins "$(printf '%s\n' "${plugins[@]}" | jq -R . | jq -sc .)" '["--bg",
      "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
      "--strict-mcp-config", "--mcp-config", "\($t)/mcp.ops.json"] + $plugins + [
      "--settings", "\($t)/settings.ops.json",
      "--append-system-prompt-file", "\($code)/roles/ops.md",
      "--permission-mode", "auto", "--name", "T7-ops", "Answer the request"]')"

    # The real launcher, which reads its tokens itself: the config holds no secret.
    local mcp=$t/mcp.ops.json
    assert_equal "$(jq -c '.mcpServers["vercel-read"]' "$mcp")" \
      "$(jq -cn --arg code "$REPO_ROOT" '{command: "node", args: ["\($code)/toolkits/vercel-read/scripts/start-server.mjs"], env: {AGENT_TEAM_ROLE: "ops"}}')"
    assert_equal "$(jq -c '.mcpServers | del(.team) | keys' "$mcp")" "$(jq -cn --args '$ARGS.positional' "${kits[@]}")"
    run -1 grep -Eq '@TEAM_CODE@|@TASK@|vcp_|VERCEL|op://|token|mongodb(\+srv)?://|password' "$mcp"

    local s=$t/settings.ops.json
    assert_equal "$(jq -c .permissions.allow "$s")" '["mcp__team__report","mcp__codegraph__codegraph_explore","mcp__prod-read__*","mcp__vercel-read__*","mcp__prod-mongo__*","Edit(./.scratch/answer.md)"]'
    assert_prod_write_gated "$s"
    matcher_matches "$s" mcp__vercel-read__list-deployments mcp__plugin_vercel-read_vercel-read__runtime-logs \
      mcp__prod-read__find mcp__plugin_prod-write_prod-write__delete-many
    run -1 grep -Eq 'vcp_|op://|password' <(jq 'del(.permissions.deny)' "$s")
    assert_equal "$(launches | tail -n 1 | jq -c .toolkits)" "$(jq -cn --args '$ARGS.positional' "${kits[@]}")"
  done
  run_bin -0 team-log --check
}

@test "a backup launch adds prod-mongo's plugin and server, alone, beside prod-read's or beside prod-read's and prod-write's, its tools allowed, logged and its folder denied the file tools" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ops_stub
  local t=$TEAM_HOME/tasks/T7 set
  for set in prod-mongo 'prod-read prod-mongo' 'prod-read prod-write prod-mongo' 'prod-mongo prod-read'; do
    : >"$STUB_CALLS/claude.log"
    local kits args=() plugins=() kit
    read -ra kits <<<"$set"
    for kit in "${kits[@]}"; do args+=(--toolkit "$kit"); plugins+=(--plugin-dir "$REPO_ROOT/toolkits/$kit"); done
    run_bin -0 team-worker T7 ops "$wt1" "${args[@]}" --request "$(ops_request "$OPS_COORDINATOR")" -- Take a backup
    assert_equal "$(bg_calls)" "$(jq -cn --arg t "$t" --arg code "$REPO_ROOT" \
      --argjson plugins "$(printf '%s\n' "${plugins[@]}" | jq -R . | jq -sc .)" '["--bg",
      "--restricted", "--tools", "Read,Glob,Grep,Edit,Write,ToolSearch,SendMessage,ListAgents,Skill",
      "--strict-mcp-config", "--mcp-config", "\($t)/mcp.ops.json"] + $plugins + [
      "--settings", "\($t)/settings.ops.json",
      "--append-system-prompt-file", "\($code)/roles/ops.md",
      "--permission-mode", "auto", "--name", "T7-ops", "Take a backup"]')"

    # The real launcher, which reads the read user's connection string itself, and the server's
    # own 90-minute timeout for its long calls: the config holds no secret.
    local mcp=$t/mcp.ops.json
    assert_equal "$(jq -c '.mcpServers["prod-mongo"]' "$mcp")" \
      "$(jq -cn --arg code "$REPO_ROOT" '{command: "node", args: ["\($code)/toolkits/prod-mongo/scripts/start-server.mjs"], timeout: 5400000, env: {AGENT_TEAM_ROLE: "ops"}}')"
    assert_equal "$(jq -c '.mcpServers | del(.team) | keys' "$mcp")" "$(printf '%s\n' "${kits[@]}" | jq -R . | jq -sc 'sort')"
    run -1 grep -Eq '@TEAM_CODE@|@TASK@|mongodb(\+srv)?://|MDB_MCP|op://|password' "$mcp"

    local s=$t/settings.ops.json
    assert_equal "$(jq -c .permissions.allow "$s")" '["mcp__team__report","mcp__codegraph__codegraph_explore","mcp__prod-read__*","mcp__vercel-read__*","mcp__prod-mongo__*","Edit(./.scratch/answer.md)"]'
    assert_prod_write_gated "$s"
    assert_equal "$(jq -c '[.permissions.deny[] | select(contains("conventioner-backups") and (startswith("Bash(") | not))]' "$s")" \
      '["Read(~/conventioner-backups/**)","Edit(~/conventioner-backups/**)"]'
    matcher_matches "$s" mcp__prod-mongo__backup mcp__plugin_prod-mongo_prod-mongo__restore-drill \
      mcp__prod-mongo__list-backups mcp__prod-read__find mcp__plugin_prod-write_prod-write__delete-many
    # Every ops-log hook covers prod-mongo, and the one before the call blocks a call it cannot log.
    assert_equal "$(jq -r '[.hooks[][] | select(.hooks[0].command | endswith("/ops-log")) | .matcher] | unique[]' "$s")" \
      '^mcp__.*(prod-(read|write|mongo)|vercel-read).*__'
    assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/ops-log")) | .hooks[0].onFailure' "$s")" block
    run -1 grep -Eq 'mongodb(\+srv)?://|MDB_MCP_CONNECTION|op://|password' <(jq 'del(.permissions.deny)' "$s")
    assert_equal "$(launches | tail -n 1 | jq -c .toolkits)" "$(printf '%s\n' "${kits[@]}" | jq -R . | jq -sc .)"
  done
  run_bin -0 team-log --check
}

@test "an ops launch takes the config's ops line, whatever its task's builder model names, and --model stays refused" {
  models '"default" = { model = "opus", effort = "high" }' '"builder" = { model = "sonnet" }' '"ops" = { model = "haiku", effort = "low" }'
  thread T7
  opened T7 proj feat/T7-one "$wt1" '{"builder_model": "sonnet"}'
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- Answer the request
  assert_equal "$(bg_calls | jq -c '[.[index("--model") + 1], .[index("--effort") + 1]]')" '["haiku","low"]'
  assert_equal "$(launches | jq -c '[.category, .model, .model_from, .effort, .effort_from]')" '["ops","haiku","config","low","config"]'
  run_bin -0 team-log --check
  run_bin -2 team-worker T7 ops "$wt1" --toolkit prod-read --model sonnet --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_contains "$output" "--model is not for the ops role, which runs on the config's ops line"
}

@test "only the ops role is restricted" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    : >"$STUB_CALLS/claude.log"
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg") | map(select(. == "--restricted" or . == "--tools"))')" '[]'
  done
}

@test "production toolkits, vercel-read and prod-mongo among them, are refused for every role but ops, with nothing started or logged" {
  open_task T7
  ops_stub
  local role
  for role in planner builder reviewer; do
    run_bin -1 team-worker T7 "$role" "$wt1" --toolkit prod-read -- go
    assert_contains "$output" "toolkit 'prod-read' is for the ops role only"
    run_bin -1 team-worker T7 "$role" "$wt1" --toolkit prod-write -- go
    assert_contains "$output" "toolkit 'prod-write' is for the ops role only"
    run_bin -1 team-worker T7 "$role" "$wt1" --toolkit vercel-read -- go
    assert_contains "$output" "toolkit 'vercel-read' is for the ops role only"
    run_bin -1 team-worker T7 "$role" "$wt1" --toolkit prod-mongo -- go
    assert_contains "$output" "toolkit 'prod-mongo' is for the ops role only"
  done
  run_bin -2 team-worker T7 builder "$wt1" --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_contains "$output" "--request is for the ops role only"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "an ops launch without prod-read, vercel-read or prod-mongo, prod-write without prod-read or beside vercel-read, prod-mongo beside vercel-read, or a launch without Daniel's request is refused" {
  fake_checkout
  mkdir -p "$code/toolkits/prod-read" "$code/toolkits/prod-write" "$code/toolkits/vercel-read" "$code/toolkits/prod-mongo"
  cp "$REPO_ROOT/roles/ops.md" "$code/roles/" && cp "$REPO_ROOT/settings/ops.json" "$code/settings/"
  open_task T7
  ops_stub
  run_fake T7 ops "$wt1" --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "the ops role needs --toolkit prod-read, --toolkit vercel-read or --toolkit prod-mongo"
  run_fake T7 ops "$wt1" --toolkit kit-a --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "the ops role needs --toolkit prod-read, --toolkit vercel-read or --toolkit prod-mongo"
  run_fake T7 ops "$wt1" --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-write needs --toolkit prod-read beside it"
  run_fake T7 ops "$wt1" --toolkit vercel-read --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-write needs --toolkit prod-read beside it"
  # The ops load check proves no write session with vercel-read, so none launches.
  run_fake T7 ops "$wt1" --toolkit prod-read --toolkit prod-write --toolkit vercel-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-write takes no --toolkit vercel-read beside it"
  run_fake T7 ops "$wt1" --toolkit prod-mongo --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-write needs --toolkit prod-read beside it"
  # Nor does it prove prod-mongo beside vercel-read, with prod-read or without it.
  run_fake T7 ops "$wt1" --toolkit prod-mongo --toolkit vercel-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-mongo takes no --toolkit vercel-read beside it"
  run_fake T7 ops "$wt1" --toolkit vercel-read --toolkit prod-read --toolkit prod-mongo --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$status" 1
  assert_contains "$output" "prod-mongo takes no --toolkit vercel-read beside it"
  run_fake T7 ops "$wt1" --toolkit prod-mongo -- go
  assert_equal "$status" 1
  assert_contains "$output" "the ops role needs --request <the link to Daniel's Discord message>"
  run_fake T7 ops "$wt1" --toolkit vercel-read -- go
  assert_equal "$status" 1
  assert_contains "$output" "the ops role needs --request <the link to Daniel's Discord message>"
  run_fake T7 ops "$wt1" --toolkit prod-read -- go
  assert_equal "$status" 1
  assert_contains "$output" "the ops role needs --request <the link to Daniel's Discord message>"
  run_fake T7 ops "$wt1" --toolkit prod-read --request "" -- go
  assert_equal "$status" 2
  assert_contains "$output" "--request needs Daniel's Discord message link"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
}

@test "an ops launch is refused while any task's ops session is listed" {
  open_task T7
  ops_stub '[{"id": "11111111", "name": "T7-builder"}, {"id": "22222222", "name": "T5-ops", "state": "done"}]'
  run_bin -1 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_contains "$output" "an ops session is already listed: T5-ops (22222222); end it with team-ops-end first"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""

  stub_reply claude "not json"
  rm "$STUB_FIXTURES/claude.sh"
  # teamd's own look-up of who reads Daniel's request lists no session, so the list team-worker
  # cannot read is its own.
  echo '[]' >"$BATS_TEST_TMPDIR/teamd-sessions.json"
  run_bin -1 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_contains "$output" "cannot read the live session list"
  assert_equal "$(bg_calls)" ""
}

@test "no placeholder is left in any role's generated settings and MCP config from this checkout" {
  open_task T7
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    run -1 grep -Eq '@[A-Z_]+@' "$TEAM_HOME/tasks/T7/settings.$role.proj.json" "$TEAM_HOME/tasks/T7/mcp.$role.proj.json"
  done
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --toolkit prod-write --request "$(ops_request "$OPS_COORDINATOR")" -- go
  grep -q "$REPO_ROOT/bin/hooks/ops-log" "$TEAM_HOME/tasks/T7/settings.ops.json"
  grep -q "$REPO_ROOT/toolkits/prod-write/" "$TEAM_HOME/tasks/T7/mcp.ops.json"
  run -1 grep -Eq '@[A-Z_]+@' "$TEAM_HOME/tasks/T7/settings.ops.json" "$TEAM_HOME/tasks/T7/mcp.ops.json"
}

@test "@TEAM_CODE@, @TASK@, @TASK_DIR@, @WORKTREE@, @ROLE@ and @SESSION@ are substituted in the settings and the MCP config" {
  fake_checkout
  echo '{"env": {"WHO": "@ROLE@", "WHERE": "@WORKTREE@", "NAME": "@SESSION@"}, "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/hooks/x @TASK@", "args": ["@TASK_DIR@"]}]}]}}' \
    >"$code/settings/planner.json"
  echo '{"mcpServers": {"alpha": {"command": "@TEAM_CODE@/a", "args": ["--task", "@TASK@", "@TASK_DIR@", "@ROLE@", "@SESSION@"], "env": {"ROOT": "@WORKTREE@"}}}}' >"$code/toolkits/kit-a/.mcp.json"
  open_task T7
  # The worktree by its real path, though the launch names it through a symlink.
  ln -s "$wt1" "$HOME/slot-link"
  run_fake T7 planner "$HOME/slot-link" --toolkit kit-a -- go
  assert_equal "$status" 0
  # The role's hook comes after the shared settings' own.
  assert_equal "$(jq -c '.hooks.PreToolUse[-1].hooks[0] | [.command, .args[0]]' "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" \
    "$(jq -cn --arg code "$code" --arg t "$TEAM_HOME/tasks/T7" '["\($code)/bin/hooks/x T7", $t]')"
  assert_equal "$(jq -r .env.WHO "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" planner
  assert_equal "$(jq -r .env.NAME "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" T7-planner
  assert_equal "$(jq -r .env.WHERE "$TEAM_HOME/tasks/T7/settings.planner.proj.json")" "$(realpath "$wt1")"
  assert_equal "$(jq -c "del(.mcpServers.team)" "$TEAM_HOME/tasks/T7/mcp.planner.proj.json")" \
    "$(jq -cn --arg code "$code" --arg t "$TEAM_HOME/tasks/T7" --arg wt "$(realpath "$wt1")" '{mcpServers: {alpha: {command: "\($code)/a", args: ["--task", "T7", $t, "planner", "T7-planner"], env: {ROOT: $wt}}}}')"
}

# The ledger lines given on stdin, one per line, each "launch <task> <role> <session> <worktree>"
# or "<task> <jq object of the event's other fields>", logged in order.
log_lines() {
  local kind task role session wt more
  while read -r kind more; do
    if [[ $kind == launch ]]; then
      read -r task role session wt <<<"$more"
      ledger_line --arg t "$task" --arg r "$role" --arg s "$session" --arg wt "$wt" '{ts: (now | todate), task: $t,
        event: "launch", role: $r, session: $s, worktree: $wt, toolkits: [], machine: "home-pc"}'
    else
      ledger_line --arg t "$kind" "{ts: (now | todate), task: \$t} + ($more)"
    fi
  done
}

# The claude stub for launches beside a task's earlier workers: claude agents --json lists
# $STUB_FIXTURES/agents.json; claude stop succeeds unless the id is in $STUB_FIXTURES/stop-fails;
# claude --bg starts a session.
stop_stub() {
  : >"$STUB_FIXTURES/stop-fails"
  stub_script claude <<'SH'
if [[ $1 == agents ]]; then cat "$STUB_FIXTURES/agents.json"; exit 0; fi
if [[ $1 == stop ]]; then
  if grep -qx "$2" "$STUB_FIXTURES/stop-fails"; then echo "no such session $2" >&2; exit 1; fi
  echo "Stopped $2"; exit 0
fi
echo "Started background session 9a8b7c6d (${*: -2:1}). Attach with: claude attach 9a8b7c6d"
SH
}

# T9's earlier workers, each listed live by claude agents --json: an idle planner, builder and
# reviewer, a busy second builder, an idle reviewer waiting for input, an idle ops session, an
# idle builder of the second worktree (its launch recorded under another machine's home, as the
# first worktree's builders are), a reviewer with no status and one starting, all handed on by
# the planner's done, a ticket-done and each reviewer's done beside the review; then a reviewer
# and a planner launched after them, idle with no event of their own since (the planner's done
# names another session), and a busy builder of the first worktree with nothing handing it on;
# and T8's idle reviewer, handed on by its done beside T8's review, with a session T9 never
# launched. The busy, handed-on builder is waited on for a second, the bound.
finished_workers() {
  export TEAM_WORKER_IDLE_SECONDS=1
  open_task T8
  open_task T9
  log_lines <<LINES
launch T9 planner 11111111 $wt1
launch T9 builder 22222222 /Users/someone/slots/proj/1
launch T9 reviewer 33333333 $wt1
launch T9 builder 44444444 $wt1
launch T9 reviewer 55555555 $wt1
launch T9 ops 66666666 $wt1
launch T9 builder 99999999 /Users/someone/slots/proj/2
launch T8 reviewer 77777777 $wt1
launch T9 reviewer 3a3a3a3a $wt1
launch T9 reviewer 3b3b3b3b $wt1
T9 {event: "done", role: "planner", session: "11111111"}
T9 {event: "ticket-done", ticket: "01", commits: ["abc1234"]}
T9 {event: "review", verdict: "findings", head: "abc1234"}
T9 {event: "done", role: "reviewer", session: "33333333"}
T9 {event: "done", role: "reviewer", session: "55555555"}
T9 {event: "done", role: "reviewer", session: "3a3a3a3a"}
T9 {event: "done", role: "reviewer", session: "3b3b3b3b"}
T8 {event: "review", verdict: "pass", head: "abc1234"}
T8 {event: "done", role: "reviewer", session: "77777777"}
launch T9 reviewer 5c5c5c5c $wt1
launch T9 planner 1e1e1e1e $wt1
T9 {event: "done", role: "planner", session: "0e0e0e0e"}
launch T9 builder 4c4c4c4c $wt1
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "11111111", "name": "T9-planner", "status": "idle"},
 {"id": "22222222", "name": "T9-builder", "status": "idle"},
 {"id": "33333333", "name": "T9-reviewer", "status": "idle"},
 {"id": "44444444", "name": "T9-builder", "status": "busy"},
 {"id": "55555555", "name": "T9-reviewer", "status": "idle", "state": "blocked"},
 {"id": "66666666", "name": "T9-ops", "status": "idle"},
 {"id": "77777777", "name": "T8-reviewer", "status": "idle"},
 {"id": "88888888", "name": "T9-builder", "status": "idle"},
 {"id": "99999999", "name": "T9-builder", "status": "idle"},
 {"id": "3a3a3a3a", "name": "T9-reviewer"},
 {"id": "3b3b3b3b", "name": "T9-reviewer", "status": "starting"},
 {"id": "5c5c5c5c", "name": "T9-reviewer", "status": "idle"},
 {"id": "1e1e1e1e", "name": "T9-planner", "status": "idle"},
 {"id": "4c4c4c4c", "name": "T9-builder", "status": "busy"}]
JSON
  stop_stub
}

# The ids claude stop was called with, one per line.
stops() {
  stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]'
}

@test "a builder's launch stops the task's idle, handed-on planners, reviewers and builders of its worktree, and leaves the rest" {
  finished_workers
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_equal "$(stops)" $'11111111\n22222222\n33333333'
  assert_contains "$stderr" "team-worker: stopped T9-planner 11111111: its work is handed on"
  assert_contains "$stderr" "team-worker: stopped T9-builder 22222222: its work is handed on"
  assert_contains "$stderr" "team-worker: stopped T9-reviewer 33333333: its work is handed on"
  assert_contains "$stderr" "team-worker: waiting up to 1 s for T9-builder 44444444 to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: left T9-builder 44444444: still busy 1 s after its work was handed on; the heartbeat's finished step stops it once it is idle"
  assert_contains "$stderr" "team-worker: left T9-builder 4c4c4c4c: busy"
  [[ $stderr != *"for T9-builder 4c4c4c4c to go idle"* ]]
  assert_contains "$stderr" "team-worker: left T9-reviewer 55555555: waiting for input"
  assert_contains "$stderr" "team-worker: left T9-reviewer 3a3a3a3a: no status"
  assert_contains "$stderr" "team-worker: left T9-reviewer 3b3b3b3b: status starting"
  assert_contains "$stderr" "team-worker: left T9-reviewer 5c5c5c5c: idle with no event of its own since its launch"
  assert_contains "$stderr" "team-worker: left T9-planner 1e1e1e1e: idle with no event of its own since its launch"
  # An ops session, another task's, one T9 never launched and another worktree's builder go unnamed.
  [[ $stderr != *66666666* && $stderr != *77777777* && $stderr != *88888888* && $stderr != *99999999* ]]
  # The stops and the wait's read come before the launch, which is logged.
  assert_equal "$(claude_verbs)" "agents stop stop stop agents --bg "
  assert_equal "$(launches | jq -r 'select(.task == "T9" and .session == "9a8b7c6d") | .role')" builder
}

@test "a builder is handed on by a stow, and left while nothing of its own follows its launch" {
  open_task T9
  log_lines <<LINES
launch T9 builder 2f2f2f2f $wt1
LINES
  echo '[{"id": "2f2f2f2f", "name": "T9-builder", "status": "idle"}]' >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 reviewer "$wt1" -- go
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: idle with no event of its own since its launch"
  log_lines <<<'T9 {event: "paused", reason: "stowed"}'
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$(stops)" 2f2f2f2f
}

@test "a builder's launch stops an earlier builder idle after the pr it delivered, though Claude Code calls it blocked, and leaves one at a real prompt" {
  # Claude Code calls a session blocked when its last turn's summary says it waits on someone
  # (a builder's "awaiting the merge word" after its PR), with no dialog open: status idle, no
  # waitingFor. team-sweep names no such builder waiting-input, and the launch reads it the same.
  open_task T9
  log_lines <<LINES
launch T9 builder 2f2f2f2f $wt1
T9 {event: "pr", url: "https://github.com/owner/proj/pull/5", head: "1234567"}
launch T9 reviewer 7e7e7e7e $wt1
LINES
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/delivered.jsonl"
  local reviewer='{"id": "7e7e7e7e", "name": "T9-reviewer", "status": "busy", "state": "working"}'
  stop_stub
  # launch_with <builder's session object>: the builder's launch on the delivered ledger, the
  # launch it logs taken out again after, so each case starts from the same ledger.
  launch_with() {
    echo "[$1, $reviewer]" >"$STUB_FIXTURES/agents.json"
    : >"$STUB_CALLS/claude.log"
    run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
    cp "$BATS_TEST_TMPDIR/delivered.jsonl" "$TEAM_HOME/ledger.jsonl"
  }
  launch_with '{"id": "2f2f2f2f", "name": "T9-builder", "status": "idle", "state": "blocked"}'
  assert_equal "$(stops)" 2f2f2f2f
  assert_contains "$stderr" "team-worker: stopped T9-builder 2f2f2f2f: its work is handed on"
  run_bin -0 team-sweep
  # A dialog open (a permission prompt, a question) is still left and named, whatever it
  # delivered, and team-sweep names it waiting-input.
  launch_with '{"id": "2f2f2f2f", "name": "T9-builder", "status": "idle", "state": "blocked", "waitingFor": "dialog open"}'
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: waiting for input"
  run_bin -1 team-sweep
  assert_contains "$output" "T9 waiting-input: T9-builder 2f2f2f2f is waiting for input"
  launch_with '{"id": "2f2f2f2f", "name": "T9-builder", "status": "waiting", "state": "blocked"}'
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: waiting for input"
  run_bin -1 team-sweep
  assert_contains "$output" "T9 waiting-input: T9-builder 2f2f2f2f is waiting for input"
  # So is one blocked once something is asked of it since: the review's findings came back.
  log_lines <<<'T9 {event: "review", verdict: "findings", head: "1234567", findings: {blocking: 1}, sent_back: [1]}'
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/delivered.jsonl"
  launch_with '{"id": "2f2f2f2f", "name": "T9-builder", "status": "idle", "state": "blocked"}'
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: waiting for input"
  run_bin -1 team-sweep
  assert_contains "$output" "T9 waiting-input: T9-builder 2f2f2f2f is waiting for input"
}

@test "a builder busy at a later builder's launch, then idle summary-blocked, is handed on: the sweep names no waiting-input, and the next launch stops it" {
  # The later launch waits on the busy builder whose pr is out and leaves it, for the heartbeat's
  # finished step to stop once it is idle; Claude Code may then call it blocked for its last
  # summary, with no dialog open, and the later builder has taken its worktree.
  export TEAM_WORKER_IDLE_SECONDS=1
  open_task T9
  log_lines <<LINES
launch T9 builder 2f2f2f2f $wt1
T9 {event: "pr", url: "https://github.com/owner/proj/pull/5", head: "1234567"}
launch T9 reviewer 7e7e7e7e $wt1
LINES
  local reviewer='{"id": "7e7e7e7e", "name": "T9-reviewer", "status": "busy", "state": "working"}'
  echo "[{\"id\": \"2f2f2f2f\", \"name\": \"T9-builder\", \"status\": \"busy\"}, $reviewer]" >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" 9a8b7c6d
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: still busy 1 s after its work was handed on"
  local later='{"id": "9a8b7c6d", "name": "T9-builder", "status": "busy", "state": "working"}'
  echo "[{\"id\": \"2f2f2f2f\", \"name\": \"T9-builder\", \"status\": \"idle\", \"state\": \"blocked\"}, $reviewer, $later]" \
    >"$STUB_FIXTURES/agents.json"
  run_bin -0 team-sweep
  [[ $output != *waiting-input* ]]
  # A dialog open is still waiting for input, named by the sweep and left by a launch.
  echo "[{\"id\": \"2f2f2f2f\", \"name\": \"T9-builder\", \"status\": \"idle\", \"state\": \"blocked\", \"waitingFor\": \"dialog open\"}, $reviewer, $later]" \
    >"$STUB_FIXTURES/agents.json"
  run_bin -1 team-sweep
  assert_contains "$output" "T9 waiting-input: T9-builder 2f2f2f2f is waiting for input"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/superseded.jsonl"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-builder 2f2f2f2f: waiting for input"
  cp "$BATS_TEST_TMPDIR/superseded.jsonl" "$TEAM_HOME/ledger.jsonl"
  : >"$STUB_CALLS/claude.log"
  # Summary-blocked, it is stopped by a launch of its worktree's next builder.
  echo "[{\"id\": \"2f2f2f2f\", \"name\": \"T9-builder\", \"status\": \"idle\", \"state\": \"blocked\"}, $reviewer]" >"$STUB_FIXTURES/agents.json"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$(stops)" 2f2f2f2f
  assert_contains "$stderr" "team-worker: stopped T9-builder 2f2f2f2f: its work is handed on"
}

@test "a paused for any reason but stowed leaves an idle reviewer, a resumed after it too" {
  open_task T9
  log_lines <<LINES
launch T9 reviewer 6a6a6a6a $wt1
T9 {event: "paused", reason: "offline"}
LINES
  echo '[{"id": "6a6a6a6a", "name": "T9-reviewer", "status": "idle"}]' >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-reviewer 6a6a6a6a: idle with no event of its own since its launch"
  log_lines <<<'T9 {event: "resumed"}'
  run_bin -0 --separate-stderr team-worker T9 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: left T9-reviewer 6a6a6a6a: idle with no event of its own since its launch"
}

@test "a reviewer is handed on only by a done of its own session, never by another reviewer's review" {
  open_task T9
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T9", event: "worktree-added", project: "proj",
    branch: "feat/T9-second", base: "main", base_sha: "0123456", worktree: $wt}'
  log_lines <<LINES
launch T9 reviewer 6b6b6b6b $wt1
launch T9 reviewer 6c6c6c6c $wt2
T9 {event: "review", verdict: "findings", head: "abc1234"}
T9 {event: "done", role: "reviewer", session: "6c6c6c6c"}
LINES
  echo '[{"id": "6b6b6b6b", "name": "T9-reviewer", "status": "idle"}, {"id": "6c6c6c6c", "name": "T9-reviewer", "status": "idle"}]' \
    >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 builder "$wt2" -- go
  assert_equal "$(stops)" 6c6c6c6c
  assert_contains "$stderr" "team-worker: left T9-reviewer 6b6b6b6b: idle with no event of its own since its launch"
}

@test "a stow hands a planner on once a later planner launch of its worktree follows it, a resumed between them or not" {
  open_task T9
  log_lines <<LINES
launch T9 planner 6d6d6d6d $wt1
T9 {event: "paused", reason: "stowed"}
T9 {event: "resumed"}
launch T9 planner 6e6e6e6e $wt1
LINES
  echo '[{"id": "6d6d6d6d", "name": "T9-planner", "status": "idle"}, {"id": "6e6e6e6e", "name": "T9-planner", "status": "idle"}]' \
    >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 reviewer "$wt1" -- go
  assert_equal "$(stops)" 6d6d6d6d
  assert_contains "$stderr" "team-worker: left T9-planner 6e6e6e6e: idle with no event of its own since its launch"
}

@test "a stow hands on only the launches of the fresh worker's role and worktree, never another worktree's reviewer" {
  open_task T9
  ledger_line --arg wt "$wt2" '{ts: (now | todate), task: "T9", event: "worktree-added", project: "proj",
    branch: "feat/T9-second", base: "main", base_sha: "0123456", worktree: $wt}'
  log_lines <<LINES
launch T9 reviewer 7a7a7a7a $wt1
launch T9 builder 7b7b7b7b $wt2
T9 {event: "paused", reason: "stowed"}
LINES
  echo '[{"id": "7a7a7a7a", "name": "T9-reviewer", "status": "idle"}, {"id": "7b7b7b7b", "name": "T9-builder", "status": "idle"}]' \
    >"$STUB_FIXTURES/agents.json"
  stop_stub
  run_bin -0 --separate-stderr team-worker T9 builder "$wt2" -- go
  assert_equal "$(stops)" 7b7b7b7b
  assert_contains "$stderr" "team-worker: left T9-reviewer 7a7a7a7a: idle with no event of its own since its launch"
  # A later reviewer launch in another worktree does not resume 7a7a7a7a's work; one in its own
  # does.
  echo '[{"id": "7a7a7a7a", "name": "T9-reviewer", "status": "idle"}]' >"$STUB_FIXTURES/agents.json"
  log_lines <<<"launch T9 reviewer 7c7c7c7c $wt2"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt2" -- go
  assert_equal "$(stops)" 7b7b7b7b
  log_lines <<<"launch T9 reviewer 7d7d7d7d $wt1"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt2" -- go
  assert_equal "$(stops)" $'7b7b7b7b\n7a7a7a7a'
}

@test "a reviewer's launch stops the idle reviewers and planner and leaves the idle builder, which holds the task" {
  finished_workers
  run_bin -0 --separate-stderr team-worker T9 reviewer "$wt1" -- go
  assert_equal "$(stops)" $'11111111\n33333333'
  [[ $stderr != *22222222* ]]
}

@test "a stop that fails warns, naming the session, and the launch goes on and is logged" {
  finished_workers
  echo 22222222 >"$STUB_FIXTURES/stop-fails"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_equal "$(stops)" $'11111111\n22222222\n33333333'
  assert_contains "$stderr" "team-worker: warning: could not stop T9-builder 22222222 (no such session 22222222); the launch goes on"
  assert_equal "$(launches | jq -r 'select(.session == "9a8b7c6d") | .task')" T9
}

@test "an unreadable session list warns and the launch goes on, stopping nothing" {
  finished_workers
  echo "not json" >"$STUB_FIXTURES/agents.json"
  run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$(stops)" ""
  assert_contains "$stderr" "team-worker: warning: cannot read the live session list (claude agents --json), so no finished session was stopped"
  assert_equal "$(launches | jq -r 'select(.session == "9a8b7c6d") | .task')" T9
}

@test "an ops launch stops the idle, handed-on planners and reviewers, and no builder" {
  finished_workers
  # The ops session of the fixture has ended.
  jq 'map(select(.id != "66666666"))' "$STUB_FIXTURES/agents.json" >"$STUB_FIXTURES/agents.next"
  mv "$STUB_FIXTURES/agents.next" "$STUB_FIXTURES/agents.json"
  run_bin -0 --separate-stderr team-worker T9 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_equal "$(stops)" $'11111111\n33333333'
  [[ $stderr != *22222222* && $stderr != *44444444* ]]
}

@test "a launch with no earlier worker to stop, and a T0 launch, do not read the session list before the launch" {
  finished_workers
  open_task T7
  run_bin -0 team-worker T0 builder "$wt1" -- go
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(claude_verbs)" "--bg --bg "
}

@test "a launch with no room at the level exits 75 with the reason and launches nothing, and T0 and ops are never asked" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((256 * 1048576))
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief-review.md"
  run_bin -75 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-review.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: no room for session:reviewer at full (90%): 0.0 GiB of 0.3 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $TEAM_HOME/tasks/T7/settings.reviewer.proj.json ]]
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  # T278's A4b: the refusal is logged here, the task's room park, with the admission's line and
  # the refused launch's brief, which the coordinator no longer logs.
  assert_equal "$(jq -c 'select(.event == "paused") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"T7","event":"paused","cause":"room","role":"reviewer","reason":"no room for session:reviewer at full (90%): 0.0 GiB of 0.3 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team'"'"'s work shrinks or the level rises","brief":"brief-review"}'
  run_bin -0 team-log --check

  # At none, nothing starts but the load check and an ops session.
  capacity_room $((16 * 1073741824)) none
  run_bin -75 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$stderr" "team-worker: no room for session:builder: the team is at level none: nothing starts; room comes when Daniel raises the level"
  assert_equal "$(bg_calls)" ""
  # The plan's launch list names both refused roles, by their typed role, whatever the words.
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.launch | map([.task, .roles])' <<<"$output")" '[["T7",["reviewer","builder"]]]'
  assert_equal "$(jq -c 'select(.event == "paused") | [.role, has("brief")]' "$TEAM_HOME/ledger.jsonl")" $'["reviewer",true]\n["builder",false]'
  run_bin -0 team-worker T0 planner "$wt1" -- go
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(launches | jq -c '[.role, has("admission")]')" '["ops",false]'
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]

  # Room again: the launch is admitted and kept as reserved, bound to its session by the id its
  # launch logs.
  capacity_room $((16 * 1073741824)) full
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -c 'map([.kind, .task])' "$HOME/.local/state/agent-team/capacity/admitted.json")" '[["session:builder","T7"]]'
  assert_equal "$(launches | jq -r 'select(.role == "builder") | .admission')" "$(admitted_id)"
}

@test "with the cores full a task's first builder exits 75 naming the CPU, logged as a room refusal, while a reviewer goes, and goes once the load is low" {
  open_task T7
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((16 * 1073741824))
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  local says="no room for session:builder: the machine's cores are full: load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more; room comes when the running work eases"
  run_bin -75 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: $says"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  assert_equal "$(jq -c 'select(.event == "paused") | [.task, .cause, .role, .reason]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg says "$says" '["T7", "room", "builder", $says]')"
  run_bin -0 team-log --check

  # A reviewer of a task not stowed ends work in flight: not held for the CPU.
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
  echo '0 6.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(launches | jq -rs 'map(.role) | join(" ")')" "reviewer builder"
}

@test "a launch whose admission judged nothing exits 75 with its line, parked for room so the sweep names it again" {
  open_task T7
  fake_checkout
  local says="team-capacity: held ~/.local/state/agent-team/capacity.lock past its bound of 30 s; nothing was admitted, try again"
  shared_make capacity-past-bound <<'SH'
#!/usr/bin/env bash
echo 'team-capacity: held ~/.local/state/agent-team/capacity.lock past its bound of 30 s; nothing was admitted, try again' >&2
exit 75
SH
  ln -f "$BATS_RUN_TMPDIR/shared/capacity-past-bound" "$code/bin/team-capacity"
  guard_sandbox
  run -75 --separate-stderr "$code/bin/team-worker" T7 planner "$wt1" -- go
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: $says"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(jq -c 'select(.event == "paused") | [.task, .cause, .role, .reason]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg says "$says" '["T7", "room", "planner", $says]')"
  # The plan's launch list, which level-launch reads, names the refused launch.
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.launch | map([.task, .roles])' <<<"$output")" '[["T7",["planner"]]]'
}

@test "with the week at its reserve a launch exits 75 and is logged as the usage limit" {
  open_task T7
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((16 * 1073741824))
  week_resets_in_3_days
  week_reading 96 0 "$RESETS"
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "the brief" >"$TEAM_HOME/tasks/T7/brief-review.md"
  local says="no room for session:reviewer: the week is at 96%, at its 95% reserve; it resets $RESET"
  run_bin -75 --separate-stderr team-worker T7 reviewer "$wt1" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-review.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-worker: $says"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
  assert_equal "$(jq -c 'select(.event == "paused") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg says "$says" '{task: "T7", event: "paused", cause: "limit", role: "reviewer", reason: $says, brief: "brief-review"}')"
  run_bin -0 team-log --check

  # A log that fails is a warning that names the same cause, and the exit stays 75.
  TEAM_TEAMD=$(type -P false) run_bin -75 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$(tail -n 1 <<<"$stderr")" \
    "team-worker: warning: could not log T7's usage limit refusal; log it with team-log T7 paused cause=limit role=builder reason=<the line above>"

  # A week that is not known admits the launch, saying why it holds no reserve.
  week_reading 96 61 "$RESETS"
  run_bin -0 --separate-stderr team-worker T7 reviewer "$wt1" -- go
  assert_equal "$(grep '^team-capacity: ' <<<"$stderr")" \
    "team-capacity: the week's usage was last read 61 min ago, so its reserve is not held"
  assert_equal "$(launches | jq -r .role)" reviewer
}

@test "the sweep names a launch refused for room only when the launch's own admission would take it" {
  open_task T7
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((256 * 1048576))
  run_bin -75 team-worker T7 reviewer "$wt1" -- go
  # The only stored reading has room, but it is 11 minutes old and other programs have filled the
  # machine since: the admission takes a reading of its own and refuses.
  local reading=$HOME/.local/state/agent-team/capacity/readings.jsonl
  : >"$reading"
  capacity_room $((16 * 1073741824))
  jq -c '.at = (now - 660 | floor | todate)' "$reading" >"$BATS_TEST_TMPDIR/reading"
  cp "$BATS_TEST_TMPDIR/reading" "$reading"
  cp "$TEAM_MEMINFO" "$BATS_TEST_TMPDIR/meminfo.free"
  sed -i "s/^MemAvailable:.*/MemAvailable:   $((2 * 1024 * 1024)) kB/" "$TEAM_MEMINFO"
  run_bin -0 --separate-stderr team-sweep
  assert_equal "$output$stderr" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  run_bin -75 --separate-stderr team-worker T7 reviewer "$wt1" -- go
  assert_equal "$stderr" "team-worker: no room for session:reviewer at full (90%): 0.0 GiB of 0.0 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  # The machine is free again, and its reading old: the sweep names the launch, and it starts.
  cp "$BATS_TEST_TMPDIR/meminfo.free" "$TEAM_MEMINFO"
  cp "$BATS_TEST_TMPDIR/reading" "$reading"
  run_bin -1 team-sweep
  assert_contains "$output" "level: T7 has room again: launch its reviewer, refused for room at "
  run_bin -0 team-worker T7 reviewer "$wt1" -- go
}

# session_reading <task> <role> <session>: the only stored reading, taken now with room for every
# launch, holds <session> of <role> in <task>, using 0.25 GiB.
session_reading() {
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((16 * 1073741824))
  jq -c --arg t "$1" --arg r "$2" --arg s "$3" '.tasks = [{task: $t, memory: 268435456, cpu: null, cpu_nsec: null, stacks: [],
                    sessions: [{id: $s, role: $r, memory: 268435456, cpu_seconds: 1}]}]' \
    "$HOME/.local/state/agent-team/capacity/readings.jsonl" >"$BATS_TEST_TMPDIR/reading"
  mv "$BATS_TEST_TMPDIR/reading" "$HOME/.local/state/agent-team/capacity/readings.jsonl"
}

@test "a launch that dies after its admission releases it, and the relaunch's session is reserved once (E-admission-double)" {
  open_task T7
  # The first launch's claude call fails once the launch is admitted; the relaunch's succeeds.
  stub_script claude <<'EOF'
if [[ $* == "agents --json" ]]; then
  jq -cn '[{id: "4f2a9c1e", name: "T7-builder", pid: 4242}]'
  exit 0
fi
if [[ ! -e $STUB_FIXTURES/failed-once ]]; then
  : >"$STUB_FIXTURES/failed-once"
  exit 1
fi
echo "Started background session 4f2a9c1e (${*: -2:1}). Attach with: claude attach 4f2a9c1e"
EOF
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$stderr" ""
  assert_equal "$(jq -c . "$HOME/.local/state/agent-team/capacity/admitted.json")" "[]"
  assert_equal "$(launches)" ""

  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$output" 4f2a9c1e
  assert_equal "$(jq -c 'map([.kind, .task])' "$HOME/.local/state/agent-team/capacity/admitted.json")" '[["session:builder","T7"]]'
  local id
  id=$(admitted_id)
  assert_equal "$(launches | jq -r .admission)" "$id"
  # The session, once the reading holds it, is reserved at its use, its admission by nothing.
  session_reading T7 builder 4f2a9c1e
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq -c '[.reserved.items[] | [.part, .kind, .task, .name]]' <<<"$output")" \
    '[["sessions_use","session:builder","T7","4f2a9c1e"],["runs","room",null,"kept for runs"]]'
}

@test "a release that fails is a warning, and the launch exits with its own failure" {
  open_task T7
  # The launch fails once admitted, and its admission's file can no longer be rewritten.
  stub_script claude <<'EOF'
chmod a-w "$HOME/.local/state/agent-team/capacity"
exit 1
EOF
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  chmod u+w "$HOME/.local/state/agent-team/capacity"
  local id
  id=$(admitted_id)
  [[ $id =~ ^[0-9a-f]{12}$ ]]
  [[ $stderr == "team-worker: warning: could not release admission $id: "*"Permission denied; it ends 10 minutes after it was made" ]]
  assert_equal "$(grep -c . <<<"$stderr")" 1
  assert_equal "$(launches)" ""
}

@test "the task's finished sessions are stopped before the launch asks for room, and their use leaves the reservations" {
  open_task T9
  log_lines <<LINES
launch T9 reviewer 6c6c6c6c $wt1
T9 {event: "review", verdict: "findings", head: "abc1234"}
T9 {event: "done", role: "reviewer", session: "6c6c6c6c"}
LINES
  echo '[{"id": "6c6c6c6c", "name": "T9-reviewer", "status": "idle"}]' >"$STUB_FIXTURES/agents.json"
  stop_stub
  # The finished reviewer uses 0.4 GiB, reserved with 1.5 GiB of room kept for runs beside it, past
  # the budget of 0.8 GiB; with no session left there is no room, and a reviewer needs 0.5 GiB.
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((819 * 1048576))
  jq -c '.tasks = [{task: "T9", memory: 429496730, cpu: null, cpu_nsec: null, stacks: [],
                    sessions: [{id: "6c6c6c6c", role: "reviewer", memory: 429496730, cpu_seconds: 1}]}]' \
    "$HOME/.local/state/agent-team/capacity/readings.jsonl" >"$BATS_TEST_TMPDIR/reading"
  mv "$BATS_TEST_TMPDIR/reading" "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  run_bin -0 --separate-stderr team-worker T9 reviewer "$wt1" -- go
  assert_equal "$(stops)" 6c6c6c6c
  assert_contains "$stderr" "team-worker: stopped T9-reviewer 6c6c6c6c: its work is handed on"
  assert_equal "$(jq -c 'map([.kind, .task])' "$HOME/.local/state/agent-team/capacity/admitted.json")" '[["session:reviewer","T9"]]'
  # A stop that fails leaves the session's use reserved, so the launch has no room.
  rm "$HOME/.local/state/agent-team/capacity/admitted.json"
  echo 6c6c6c6c >"$STUB_FIXTURES/stop-fails"
  run_bin -75 --separate-stderr team-worker T9 reviewer "$wt1" -- go
  assert_contains "$stderr" "team-worker: no room for session:reviewer at full (90%)"
}

# sequenced_agents <json>...: claude agents --json answers with each list in turn, the last from
# then on; claude stop and a launch answer as stop_stub's do.
sequenced_agents() {
  local n=0 list
  for list; do
    n=$((n + 1))
    printf '%s\n' "$list" >"$STUB_FIXTURES/agents.$n.json"
  done
  : >"$STUB_FIXTURES/stop-fails"
  stub_script claude <<'SH'
if [[ $1 == agents ]]; then
  n=$(($(cat "$STUB_FIXTURES/agents.count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$STUB_FIXTURES/agents.count"
  while ((n > 1)) && [[ ! -f $STUB_FIXTURES/agents.$n.json ]]; do n=$((n - 1)); done
  cat "$STUB_FIXTURES/agents.$n.json"
  exit 0
fi
if [[ $1 == stop ]]; then
  if grep -qx "$2" "$STUB_FIXTURES/stop-fails"; then echo "no such session $2" >&2; exit 1; fi
  echo "Stopped $2"; exit 0
fi
echo "Started background session 9a8b7c6d (${*: -2:1}). Attach with: claude attach 9a8b7c6d"
SH
}

# held_use <session> <role>: a budget of 0.8 GiB, of which the finished session <session> holds
# 0.4 GiB in the stored reading, so a new session of 0.5 GiB fits only once that use is freed.
held_use() {
  : >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_room $((819 * 1048576))
  jq -c --arg id "$1" --arg role "$2" '.tasks = [{task: "T9", memory: 429496730, cpu: null, cpu_nsec: null, stacks: [],
                    sessions: [{id: $id, role: $role, memory: 429496730, cpu_seconds: 1}]}]' \
    "$HOME/.local/state/agent-team/capacity/readings.jsonl" >"$BATS_TEST_TMPDIR/reading"
  mv "$BATS_TEST_TMPDIR/reading" "$HOME/.local/state/agent-team/capacity/readings.jsonl"
}

@test "a handed-on builder still busy is waited on until it goes idle, then stopped before the launch asks for room" {
  open_task T9
  log_lines <<LINES
launch T9 builder 4a4a4a4a $wt1
T9 {event: "ticket-done", ticket: "01", commits: ["abc1234"]}
LINES
  sequenced_agents '[{"id": "4a4a4a4a", "name": "T9-builder", "status": "busy"}]' \
    '[{"id": "4a4a4a4a", "name": "T9-builder", "status": "busy"}]' \
    '[{"id": "4a4a4a4a", "name": "T9-builder", "status": "idle"}]'
  held_use 4a4a4a4a builder
  TEAM_WORKER_IDLE_SECONDS=20 run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_contains "$stderr" "team-worker: waiting up to 20 s for T9-builder 4a4a4a4a to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: stopped T9-builder 4a4a4a4a: its work is handed on"
  [[ $stderr != *"left T9-builder"* ]]
  # The list is read until the builder is idle, and it is stopped before the launch.
  assert_equal "$(claude_verbs)" "agents agents agents stop --bg "
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]')" 4a4a4a4a
  # Its use is left out of the admission, which the budget holds only without it.
  assert_equal "$(jq -c 'map([.kind, .task])' "$HOME/.local/state/agent-team/capacity/admitted.json")" '[["session:builder","T9"]]'
}

@test "a handed-on builder that goes idle while waited on and cannot be stopped is a warning, its use kept, and the launch goes on" {
  open_task T9
  log_lines <<LINES
launch T9 builder 4a4a4a4a $wt1
T9 {event: "ticket-done", ticket: "01", commits: ["abc1234"]}
LINES
  sequenced_agents '[{"id": "4a4a4a4a", "name": "T9-builder", "status": "busy"}]' \
    '[{"id": "4a4a4a4a", "name": "T9-builder", "status": "idle"}]'
  echo 4a4a4a4a >"$STUB_FIXTURES/stop-fails"
  TEAM_WORKER_IDLE_SECONDS=20 run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_contains "$stderr" "team-worker: waiting up to 20 s for T9-builder 4a4a4a4a to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: warning: could not stop T9-builder 4a4a4a4a (no such session 4a4a4a4a); the launch goes on"
  [[ $stderr != *"stopped T9-builder"* ]]
  assert_equal "$(claude_verbs)" "agents agents stop --bg "
  assert_equal "$(launches | jq -r 'select(.session == "9a8b7c6d") | .role')" builder
  # Its use is not freed: with a budget that holds the new session only without it, no room.
  rm "$STUB_FIXTURES/agents.count" "$HOME/.local/state/agent-team/capacity/admitted.json"
  held_use 4a4a4a4a builder
  TEAM_WORKER_IDLE_SECONDS=20 run_bin -75 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_contains "$stderr" "team-worker: warning: could not stop T9-builder 4a4a4a4a (no such session 4a4a4a4a); the launch goes on"
  assert_contains "$stderr" "team-worker: no room for session:builder"
}

@test "a handed-on session still busy at the bound is left and the launch goes on; one that ends while waited on is freed" {
  open_task T9
  log_lines <<LINES
launch T9 builder 4b4b4b4b $wt1
launch T9 planner 4d4d4d4d $wt1
launch T9 reviewer 4e4e4e4e $wt1
T9 {event: "ticket-done", ticket: "01", commits: ["abc1234"]}
T9 {event: "done", role: "planner", session: "4d4d4d4d"}
T9 {event: "done", role: "reviewer", session: "4e4e4e4e"}
LINES
  # At the next read the planner is gone and the reviewer waits for input; the builder stays busy.
  sequenced_agents '[{"id": "4b4b4b4b", "name": "T9-builder", "status": "busy"},
                     {"id": "4d4d4d4d", "name": "T9-planner", "status": "busy"},
                     {"id": "4e4e4e4e", "name": "T9-reviewer", "status": "busy"}]' \
    '[{"id": "4b4b4b4b", "name": "T9-builder", "status": "busy"},
      {"id": "4e4e4e4e", "name": "T9-reviewer", "status": "idle", "state": "blocked"}]'
  held_use 4d4d4d4d planner
  TEAM_WORKER_IDLE_SECONDS=2 run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_contains "$stderr" "team-worker: waiting up to 2 s for T9-builder 4b4b4b4b to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: waiting up to 2 s for T9-planner 4d4d4d4d to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: waiting up to 2 s for T9-reviewer 4e4e4e4e to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: T9-planner 4d4d4d4d ended while waited on: nothing to stop"
  assert_contains "$stderr" "team-worker: left T9-reviewer 4e4e4e4e: waiting for input"
  assert_contains "$stderr" "team-worker: left T9-builder 4b4b4b4b: still busy 2 s after its work was handed on; the heartbeat's finished step stops it once it is idle"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]')" ""
  # The ended planner's use is left out of the admission, which the budget holds only without it.
  assert_equal "$(jq -c 'map([.kind, .task])' "$HOME/.local/state/agent-team/capacity/admitted.json")" '[["session:builder","T9"]]'
  assert_equal "$(launches | jq -r 'select(.session == "9a8b7c6d") | .role')" builder
}

@test "a session list that cannot be read while waiting ends the wait with a warning, and the launch goes on" {
  open_task T9
  log_lines <<LINES
launch T9 builder 4f4f4f4f $wt1
T9 {event: "pr", url: "https://github.com/owner/proj/pull/1", head: "abc1234"}
LINES
  sequenced_agents '[{"id": "4f4f4f4f", "name": "T9-builder", "status": "busy"}]' 'not json'
  TEAM_WORKER_IDLE_SECONDS=20 run_bin -0 --separate-stderr team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "9a8b7c6d"
  assert_contains "$stderr" "team-worker: waiting up to 20 s for T9-builder 4f4f4f4f to go idle: its work is handed on"
  assert_contains "$stderr" "team-worker: warning: cannot read the live session list (claude agents --json), so no finished session was stopped"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]')" ""
  assert_equal "$(launches | jq -r 'select(.session == "9a8b7c6d") | .role')" builder
}

@test "TEAM_WORKER_IDLE_SECONDS must be a whole number of seconds" {
  open_task T9
  TEAM_WORKER_IDLE_SECONDS=soon run_bin -2 team-worker T9 builder "$wt1" -- go
  assert_equal "$output" "team-worker: TEAM_WORKER_IDLE_SECONDS must be a whole number of seconds, not 'soon'"
  assert_equal "$(stub_calls claude)" ""
}

@test "an admission that fails for another reason stops the launch with it" {
  open_task T7
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 0}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -1 --separate-stderr team-worker T7 builder "$wt1" -- go
  assert_equal "$stderr" "team-worker: team-capacity admit failed for T7-builder (exit 1): team-capacity: $HOME/.config/agent-team/capacity.json: session_gib must be a number above 0, not 0"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "refused in a worker session, whatever its role, before any read; --help and the coordinator are not" {
  open_task T7
  worker_refused team-worker "launches no session" T7 builder "$wt1" -- go
  worker_refused team-worker "launches no session" T7 ops "$wt1" --toolkit prod-read --request x -- go
  AGENT_TEAM_ROLE=builder run_bin -0 team-worker --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-worker")"
  AGENT_TEAM_ROLE=coordinator run_bin -2 team-worker T7 builder
  assert_contains "$output" "usage: team-worker <task> <role> <worktree>"
}

# ticket_worktree <NN>: T7 opened in wt1 on feat/T7-one, with ticket NN's worktree
# slots/proj/<NN> on feat/T7-one--NN, logged as team-open --ticket logs it. Sets $twt.
ticket_worktree() {
  twt=$HOME/slots/proj/$1
  git -C "${primary:?}" worktree add -q -b "feat/T7-one--$1" "$twt" feat/T7-one
  ledger_line --arg wt "$twt" --arg n "$1" '{ts: (now | todate), task: "T7", event: "worktree-added",
    project: "proj", branch: "feat/T7-one--\($n)", base: "feat/T7-one", base_sha: "0123456", worktree: $wt, ticket: $n}'
}

# A brief of T7's for ticket <NN>, as team-brief --name build-<NN> writes it; prints its path.
build_brief() {
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "# T7 brief (builder): ticket $1" >"$TEAM_HOME/tasks/T7/brief-build-$1.md"
  echo "$TEAM_HOME/tasks/T7/brief-build-$1.md"
}

@test "a launched worker's chrome-devtools-axi session is its session's name, so two ticket builders never share one" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  local role
  for role in builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" --toolkit browser -- go
    assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_SESSION "$TEAM_HOME/tasks/T7/settings.$role.proj.json")" "T7-$role"
  done
  local n
  for n in 03 07; do
    ticket_worktree "$n"
    run_bin -0 team-worker T7 builder "$twt" --toolkit browser -- "Read your brief at $(build_brief "$n")"
    assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_SESSION "$TEAM_HOME/tasks/T7/settings.builder.proj--$n.json")" "T7-builder-$n"
  done
}

# chromium_alone: the machine's browser is a Chromium, with nothing where chrome-devtools-mcp
# looks for Google Chrome (/opt/google/chrome/chrome).
chromium_alone() {
  stub_command chromium
  export TEAM_CHROME=$BATS_TEST_TMPDIR/stubs/chromium
}

# The browser each of T7's planner, builder and reviewer is launched with, one line a role:
# worker_browsers
worker_browsers() {
  local role
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    jq -r '.env.CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH // "unset"' "$(generated settings "$role")"
  done
}

@test "on Linux with a Chromium and no Google Chrome, every worker's axi is given the Chromium" {
  chromium_alone
  # A Mac is given no browser, so the launch is told it runs on Linux.
  stub_command uname && stub_reply uname Linux
  open_task T7
  local browser=$TEAM_CHROME
  assert_equal "$(worker_browsers)" "$browser"$'\n'"$browser"$'\n'"$browser"
  # A file where Google Chrome would be that is no executable is no Google Chrome.
  mkdir -p "$TEAM_SYSTEM_ROOT/opt/google/chrome"
  touch "$TEAM_SYSTEM_ROOT/opt/google/chrome/chrome"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH "$(generated settings builder)")" "$browser"
}

@test "with Google Chrome where chrome-devtools-mcp looks for it, a worker's axi is given no browser" {
  chromium_alone
  open_task T7
  mkdir -p "$TEAM_SYSTEM_ROOT/opt/google/chrome"
  ln "$TEAM_CHROME" "$TEAM_SYSTEM_ROOT/opt/google/chrome/chrome"
  assert_equal "$(worker_browsers)" $'unset\nunset\nunset'
}

@test "on macOS a worker's axi is given no browser" {
  chromium_alone
  open_task T7
  as_macos
  assert_equal "$(worker_browsers)" $'unset\nunset\nunset'
}

@test "on a machine with no browser a worker's axi is given none" {
  open_task T7
  assert_equal "$(worker_browsers)" $'unset\nunset\nunset'
}

# no_real_browser <what the machine lacks>: ends a test that opens a page in a real browser on a
# machine that cannot: a skip saying <what the machine lacks>, and under AGENT_TEAM_REAL_BROWSER=1,
# which CI's toolkits job sets once it has installed the browser's tools, a failure saying it, so
# a job that lost one of them does not pass by skipping.
no_real_browser() {
  if [[ ${AGENT_TEAM_REAL_BROWSER:-} == 1 ]]; then
    echo "AGENT_TEAM_REAL_BROWSER=1, and this machine has $1" >&2
    return 1
  fi
  skip "$1"
}

# real_axi: the installed chrome-devtools-axi: the one on PATH, as a worker's session finds it,
# else the one servers/install put in the checkout the tests run from; nothing when neither is.
real_axi() {
  command -v chrome-devtools-axi && return
  local installed=$RUN_CHECKOUT/servers/node_modules/.bin/chrome-devtools-axi
  [[ ! -x $installed ]] || echo "$installed"
}

# real_chrome_server <axi>: the installed chrome-devtools-mcp package's directory: the one
# servers/install put in the checkout the tests run from, else the one beside <axi>'s own package,
# where `npm install -g` puts both; nothing when neither is.
real_chrome_server() {
  local package modules
  modules=$(realpath "$1")
  modules=${modules%/chrome-devtools-axi/*}
  for package in "$RUN_CHECKOUT/servers/node_modules/chrome-devtools-mcp" "$modules/chrome-devtools-mcp"; do
    [[ -f $package/build/src/bin/chrome-devtools-mcp.js ]] || continue
    echo "$package"
    return
  done
}

# free_port: a TCP port of this machine's own address that nothing listens on now.
free_port() {
  node -e 'const s = require("node:net").createServer().listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); });'
}

# serve_page <title> <port file>: serves one page with <title> on this machine's own address, at a
# port of the system's choosing that it writes to <port file>, until it is killed. It becomes the
# server, so a caller that starts it in the background has the server's own process id.
serve_page() {
  exec node -e '
    const [title, portFile] = process.argv.slice(1);
    const server = require("node:http").createServer((request, response) => {
      response.writeHead(200, { "content-type": "text/html" });
      response.end(`<!doctype html><title>${title}</title><h1>${title}</h1>`);
    });
    server.listen(0, "127.0.0.1", () => {
      require("node:fs").writeFileSync(`${portFile}.new`, String(server.address().port));
      require("node:fs").renameSync(`${portFile}.new`, portFile);
    });
  ' "$1" "$2"
}

# The one test here with a real browser: every other gives team-worker a stub or none. It reads
# what the machine has by itself and never from team-worker's settings, so on Linux with no
# Chrome at /opt/google/chrome/chrome a team-worker that gives the session no browser fails it
# and does not skip it.
@test "a planner's own browser opens a page of this machine's in its write domain and reads its title" {
  local axi server planner_bash name value page_port page_pid title="A page of this machine's"
  [[ $(uname -s) == Darwin ]] || (($(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) >= 3)) ||
    no_real_browser "no Landlock write domain in its kernel"
  command -v node >/dev/null || no_real_browser "no node on PATH"
  unset TEAM_CHROME
  # shellcheck source=bin/lib/chrome.sh
  source "$REPO_ROOT/bin/lib/chrome.sh"
  [[ -n $(chrome_path) ]] || no_real_browser "no browser"
  axi=$(real_axi)
  [[ -n $axi ]] || no_real_browser "no chrome-devtools-axi"
  server=$(real_chrome_server "$axi")
  [[ -n $server ]] || no_real_browser "no chrome-devtools-mcp"
  # The server where the settings name it, in the test's own copy of the code.
  mkdir -p "$REPO_ROOT/servers/node_modules"
  ln -s "$server" "$REPO_ROOT/servers/node_modules/chrome-devtools-mcp"
  # On a Mac the write domain is Seatbelt's, entered once its switch is on.
  if [[ $(uname -s) == Darwin ]]; then
    mkdir -p "$HOME/.config/agent-team/confine"
    touch "$HOME/.config/agent-team/confine/seatbelt-on"
  fi

  open_task T7
  run_bin -0 team-worker T7 planner "$wt1" -- go
  planner_bash=$(session_directory T7 planner.proj)/bash

  # The browser's CHROME_DEVTOOLS_* variables are the launched session's own: what its settings
  # give it and none of the session the tests run in. The bridge's port is the test's, since the
  # one axi takes from the session's name may be another session's on this machine, and so is its
  # wait for the browser, which a loaded machine's first start can take past axi's 30 seconds.
  unset "${!CHROME_DEVTOOLS_@}"
  while IFS=$'\t' read -r name value; do
    export "$name=$value"
  done < <(jq -r '.env | to_entries[] | select(.key | startswith("CHROME_DEVTOOLS_")) | [.key, .value] | @tsv' \
    "$(generated settings planner)")
  CHROME_DEVTOOLS_AXI_PORT=$(free_port)
  export CHROME_DEVTOOLS_AXI_PORT CHROME_DEVTOOLS_AXI_BRIDGE_TIMEOUT_MS=110000

  serve_page "$title" "$BATS_TEST_TMPDIR/page-port" 3>&- &
  page_pid=$!
  if ! wait_for_condition 10 "the page's server to name its port ($BATS_TEST_TMPDIR/page-port)" test -e "$BATS_TEST_TMPDIR/page-port"; then
    kill "$page_pid"
    return 1
  fi
  page_port=$(<"$BATS_TEST_TMPDIR/page-port")

  cd "$wt1"
  run "$planner_bash" "'$axi' open 'http://127.0.0.1:$page_port/' 2>&1"
  # What the test started ends before an assertion can end the test: the bridge and its browser
  # by the session's own name, and the page's server.
  "$planner_bash" "'$axi' stop" >/dev/null 2>&1 || true
  kill "$page_pid"
  assert_contains "$output" "title: $title"
  assert_equal "$status" 0
}

@test "a builder in ticket NN's worktree is T<n>-builder-NN, logs ticket and the ticket branch, and has files of its own" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ticket_worktree 03
  # On Linux team-capacity place places the session by its name, saying nothing.
  run_bin -0 --separate-stderr team-worker T7 builder "$twt" -- "Read your brief at $(build_brief 03)"
  assert_equal "$stderr" ""
  local call t=$TEAM_HOME/tasks/T7
  call=$(bg_calls | tail -n 1)
  files() { jq -r --arg flag "$1" '.[index($flag) + 1]' <<<"$2"; }
  assert_equal "$(files --name "$call")" T7-builder-03
  assert_equal "$(launches)" "$(jq -cn --arg wt "$twt" --arg a "$(admitted_id)" '{task: "T7", event: "launch", role: "builder",
    session: "4f2a9c1e", worktree: $wt, toolkits: [], project: "proj", branch: "feat/T7-one--03", machine: "home-pc",
    admission: $a, category: "builder", model: "default", model_from: "default", effort: "default", effort_from: "default", autocompact: "120k",
    brief: "brief-build-03", ticket: "03"}')"
  assert_equal "$(files --settings "$call")" "$t/settings.builder.proj--03.json"
  assert_equal "$(files --mcp-config "$call")" "$t/mcp.builder.proj--03.json"
  assert_equal "$(files --append-system-prompt-file "$call")" "$HOME/.local/state/agent-team/prompts/T7/builder.proj--03.md"
  assert_equal "$(jq -r .autoMemoryDirectory "$t/settings.builder.proj--03.json")" "$TEAM_HOME/memory/proj"
  assert_contains "$(cat "$HOME/.local/state/agent-team/prompts/T7/builder.proj--03.md")" "# Role: builder"
  run_bin -0 team-log --check

  # The task worktree's builder keeps its own name and files, and logs no ticket.
  run_bin -0 team-worker T7 builder "$wt1" -- go
  call=$(bg_calls | tail -n 1)
  assert_equal "$(files --name "$call")" T7-builder
  assert_equal "$(files --settings "$call")" "$t/settings.builder.proj.json"
  assert_equal "$(launches | tail -n 1 | jq -c '[.branch, .ticket]')" '["feat/T7-one",null]'
}

@test "a reviewer or planner in a ticket worktree, and another ticket's brief there, are refused with nothing started or logged" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ticket_worktree 03
  local role
  for role in reviewer planner; do
    run_bin -1 team-worker T7 "$role" "$twt" -- go
    assert_equal "$output" "team-worker: $twt is ticket 03's worktree of T7, which takes only that ticket's builder"
  done
  run_bin -1 team-worker T7 builder "$twt" -- "Read your brief at $(build_brief 04)"
  assert_equal "$output" "team-worker: $twt is ticket 03's worktree, but the brief is ticket 04's"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(launches)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  # Ticket 04's brief launches in the task worktree as before, and a brief of another kind in the
  # ticket worktree.
  run_bin -0 team-worker T7 builder "$wt1" -- "Read your brief at $(build_brief 04)"
  echo "# resume" >"$TEAM_HOME/tasks/T7/brief-resume.md"
  run_bin -0 team-worker T7 builder "$twt" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-resume.md"
  assert_equal "$(launches | jq -c '[.worktree == $wt1, .brief, .ticket]' --arg wt1 "$wt1")" '[true,"brief-build-04",null]
[false,"brief-resume","03"]'
}

@test "a ticket builder's launch stops only an earlier builder of its own ticket worktree, never one of another worktree" {
  thread T7
  opened T7 proj feat/T7-one "$wt1"
  ticket_worktree 03
  ticket_worktree 04
  stop_stub
  log_lines <<LINES
launch T7 builder 11111111 $wt1
launch T7 builder 33333333 $twt
launch T7 builder 30303030 $HOME/slots/proj/03
T7 {event: "ticket-done", ticket: "03", commits: ["abc1234"]}
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "11111111", "name": "T7-builder", "status": "idle"},
 {"id": "33333333", "name": "T7-builder-04", "status": "idle"},
 {"id": "30303030", "name": "T7-builder-03", "status": "idle"}]
JSON
  run_bin -0 --separate-stderr team-worker T7 builder "$HOME/slots/proj/03" -- go
  assert_equal "$(stops)" 30303030
  assert_contains "$stderr" "team-worker: stopped T7-builder 30303030: its work is handed on"
  [[ $stderr != *11111111* && $stderr != *33333333* ]]
  assert_equal "$(launches | tail -n 1 | jq -c '[.ticket, .branch]')" '["03","feat/T7-one--03"]'
}

# open_topic <task>: a topic task opened in proj's $wt1 on Daniel's word, with its interview
# thread and no thread under #coordinator, as team-topic open leaves one; with --no-thread, before
# team-thread --interview has run.
open_topic() {
  ledger_line --arg t "$1" --arg wt "$wt1" '{ts: (now | todate), task: $t, event: "opened", project: "proj", path: "topic",
    type: "research", title: "A topic", branch: "research/\($t)-a-topic", base: "main", base_sha: "0123456", worktree: $wt,
    message: "1564000000000000514", channel: "1570000000000000100"}'
  [[ ${2:-} == --no-thread ]] ||
    ledger_line --arg t "$1" '{ts: (now | todate), task: $t, event: "interview-conversation", conversation: "1564"}'
}

@test "a topic task takes only its topic session, and the topic role only a topic task, refused before anything starts" {
  open_topic T7
  open_task T8
  local role
  for role in planner builder reviewer; do
    refused_launch "T7 is a topic, which takes only its topic session" T7 "$role" "$wt1" -- go
  done
  ops_stub
  refused_launch "T7 is a topic, which takes only its topic session" \
    T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  refused_launch "the topic role is only a topic task's: T8 is a feature task" T8 topic "$wt2" -- go
  assert_equal "$(bg_calls)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "a topic launches on its interview thread with no thread under #coordinator, and one with none is refused" {
  open_topic T7 --no-thread
  refused_launch "T7 is a topic with no thread; team-topic open opens it" T7 topic "$wt1" -- go
  ledger_line '{ts: (now | todate), task: "T7", event: "interview-conversation", conversation: "1564"}'
  run_bin -0 team-worker T7 topic "$wt1" -- go
  assert_equal "$(without_no_proc "$output")" "4f2a9c1e"
  assert_equal "$(launches | jq -c '[.role, .session, .project, .branch]')" '["topic","4f2a9c1e","proj","research/T7-a-topic"]'
  assert_equal "$(bg_calls | jq -r 'index("--name") as $i | .[$i + 1]')" "T7-topic"
  run_bin -0 team-log --check
}

@test "a topic's generated settings hold the planner's interview allows, the history read, the edit hook and its own denials" {
  open_topic T7
  run_bin -0 team-worker T7 topic "$wt1" -- go
  local settings=$TEAM_HOME/tasks/T7/settings.topic.proj.json rule code=$REPO_ROOT
  assert_equal "$(jq -r .env.AGENT_TEAM_ROLE "$settings")" topic
  assert_equal "$(jq -r .env.AGENT_TEAM_TASK "$settings")" T7
  assert_equal "$(jq -r '.permissions.allow[] | select(test("team( post|-thread)"))' "$settings")" \
    "Bash($code/bin/team post --interview T7 --file *)
Bash($code/bin/team post --interview T7 --retract *)
Bash($code/bin/team-thread wait T7)
Bash($code/bin/team-thread wait T7 --after *)
Bash($code/bin/team-thread history T7)"
  # Nothing of the planner's tickets or walk.
  assert_equal "$(jq -c '.permissions.allow | map(select(test("team-tickets|team-ui")))' "$settings")" '[]'
  # A topic reports nothing, so it has no team server.
  assert_equal "$(jq -c '.mcpServers | has("team")' "$TEAM_HOME/tasks/T7/mcp.topic.proj.json")" false
  # The planner's denials of #coordinator and the task's thread, the worker settings' first.
  for rule in 'Bash(team post --coordinator*)' 'Bash(*/bin/team post T*)' 'Bash(gh pr merge*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$settings" >/dev/null || { echo "no deny rule $rule" >&2; return 1; }
  done
  # The writes a read-only session never makes, bare and by a path.
  for rule in 'Bash(git push*)' 'Bash(*/git push*)' 'Bash(git commit*)' 'Bash(git merge*)' 'Bash(git rebase*)' \
    'Bash(git reset*)' 'Bash(git checkout -b*)' 'Bash(git switch -c*)' 'Bash(git branch *)' 'Bash(*/git branch *)' \
    'Bash(team-stack*)' 'Bash(*/team-stack*)' 'Bash(docker *)' 'Bash(*/docker *)' 'Bash(npm install*)' 'Bash(npm i *)' \
    'Bash(npm ci*)' 'Bash(pnpm install*)' 'Bash(pnpm add*)' 'Bash(yarn add*)' 'Bash(pip install*)' 'Bash(uv pip install*)' \
    'Bash(cargo install*)' 'Bash(brew install*)' 'Bash(systemctl*)' 'Bash(*/systemctl*)' \
    'Bash(gh pr create*)' 'Bash(gh-axi pr create*)' 'Bash(gh issue comment*)' 'Bash(gh api * -X*)' \
    'Bash(gh api * --method*)' 'Bash(gh api * -f*)' 'Bash(gh api * --input*)' 'Bash(gh workflow run*)' 'Bash(gh release create*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$settings" >/dev/null || { echo "no deny rule $rule" >&2; return 1; }
  done
  # The reads it keeps are denied by no rule, and a write by a path or behind a wrapper is.
  for rule in 'git log --oneline -3' 'git diff origin/dev' 'git status' 'gh pr view 12' 'gh pr list' 'gh pr diff 12' \
    'gh issue view 3' 'gh issue list' 'gh run view 9' 'gh run list' 'gh repo view' 'gh search code foo' \
    'gh api repos/example-org/example-repo/pulls' 'npm info effect' "$code/bin/team-thread history T7"; do
    ! denied_in "$settings" "$rule" || { echo "denied: $rule" >&2; return 1; }
  done
  for rule in 'git branch' 'git branch -m x' '/usr/bin/git push origin x' 'cd x && git commit -m y' 'timeout 5 npm install' \
    "$code/bin/team-stack up" 'docker compose up' 'gh pr comment 3 --body x' 'gh api -X POST repos/o/r/issues' \
    'gh api repos/o/r/issues -f title=x' 'gh-axi issue create --title x'; do
    denied_in "$settings" "$rule" || { echo "not denied: $rule" >&2; return 1; }
  done
  assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Edit|Write|MultiEdit|NotebookEdit|Bash") | .hooks[] | "\(.command) \(.args) \(.onFailure) \(.timeout)"' "$settings")" \
    "$code/bin/hooks/scratch-only-edits [] block 30"
  # The planner's skill overrides, on the worker settings' own.
  assert_equal "$(jq -c .skillOverrides "$settings")" \
    "$(jq -sc '.[0].skillOverrides * .[1].skillOverrides' "$REPO_ROOT/settings/worker.json" "$REPO_ROOT/settings/planner.json")"
  local texts
  mapfile -t texts < <(role_texts topic)
  keeps_named "$settings" "${texts[@]}"
}

@test "T0, the load check, takes the topic role with no thread" {
  run_bin -0 team-worker T0 topic "$wt1" -- go
  assert_equal "$(without_no_proc "$output")" "4f2a9c1e"
  assert_equal "$(jq -r .env.AGENT_TEAM_ROLE "$TEAM_HOME/tasks/T0/settings.topic.proj.json")" topic
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

# Each claude --bg call's --autocompact values, an array a line, empty when the call gives none.
bg_windows() {
  bg_calls | jq -c '[indices("--autocompact")[] as $i | .[$i + 1]]'
}

@test "every builder launch compacts at the 120k window, on every model: --autocompact once and logged, a ticket's, T0's and a resumed one the same, and no other role's" {
  open_task T7
  ticket_worktree 03
  mkdir -p "$TEAM_HOME/tasks/T7"
  echo "# resume" >"$TEAM_HOME/tasks/T7/brief-resume-build-03.md"
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T7 builder "$twt" -- "Read your brief at $(build_brief 03)"
  run_bin -0 team-worker T7 builder "$twt" -- "Read your brief at $TEAM_HOME/tasks/T7/brief-resume-build-03.md"
  run_bin -0 team-worker T0 builder "$wt1" -- go
  local model
  for model in opus sonnet claude-haiku-5-5; do
    run_bin -0 team-worker T7 builder "$wt1" --model "$model" -- go
  done
  run_bin -0 team-worker T7 planner "$wt1" -- go
  run_bin -0 team-worker T7 reviewer "$wt1" -- Review it
  ops_stub
  run_bin -0 team-worker T7 ops "$wt1" --toolkit prod-read --request "$(ops_request "$OPS_COORDINATOR")" -- go
  assert_equal "$(bg_windows)" \
    $'["120k"]\n["120k"]\n["120k"]\n["120k"]\n["120k"]\n["120k"]\n["120k"]\n[]\n[]\n[]'
  # T0 logs nothing, so its builder's launch is the fourth call and has no event.
  assert_equal "$(launches | jq -c '[.role, .autocompact, has("autocompact_arm")]')" \
    "$(printf '["builder","120k",false]\n%.0s' 1 2 3 4 5 6)"$'\n["planner",null,false]\n["reviewer",null,false]\n["ops",null,false]'
  run_bin -0 team-log --check
  # The ledger holds the field to a builder's launch.
  local bad
  bad=$(jq -c 'select(.event == "launch" and .role == "reviewer") | .autocompact = "120k"' "$TEAM_HOME/ledger.jsonl")
  echo "$bad" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "autocompact"
}

@test "a task whose ledger holds an autocompaction arm takes 120k from its next builder launch, and logs no arm" {
  open_task T7
  open_task T8
  local task arm
  for task in T7 T8; do
    arm=250k
    [[ $task == T7 ]] || arm=120k
    ledger_line --arg task "$task" --arg arm "$arm" '{ts: (now | todate), task: $task, event: "launch", role: "builder",
      session: "0a0a0a0a", worktree: "/elsewhere", toolkits: [], machine: "home-pc", autocompact: $arm, autocompact_arm: $arm}'
  done
  run_bin -0 team-worker T7 builder "$wt1" -- go
  run_bin -0 team-worker T8 builder "$wt2" -- go
  assert_equal "$(bg_windows)" $'["120k"]\n["120k"]'
  assert_equal "$(launches | jq -c 'select(.session != "0a0a0a0a") | [.task, .autocompact, has("autocompact_arm")]')" \
    $'["T7","120k",false]\n["T8","120k",false]'
  # The old arms stay readable beside the new launches.
  run_bin -0 team-log --check
}

@test "a builder's window is not the context mark: another mark, or a malformed one, changes nothing at launch" {
  code_checkout
  context_mark_is tokens=300000
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- go
  context_mark_is tokens=abc
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(bg_windows)" $'["120k"]\n["120k"]'
  assert_equal "$(launches | jq -r .autocompact)" $'120k\n120k'
}

# stack_block: proj's registry entry gains a stack block, as a project the team runs stacks of has.
stack_block() {
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[proj.stack]
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["web"]
TOML
}

# stack_labels <settings file>: the TEAM_ variables of the file's env but the test route's, as one
# JSON object.
stack_labels() {
  jq -c '.env | with_entries(select(.key | startswith("TEAM_") and (startswith("TEAM_TEST_") | not)))' "$1"
}

@test "a planner's, builder's, ticket builder's and reviewer's shells carry the labels team-stack up gives the task's stack, on a project with a stack block" {
  stack_block
  open_task T7
  local role want
  want=$(jq -cn --arg wt "$wt1" '{TEAM_OWNER: "agent-team", TEAM_TASK: "T7", TEAM_KIND: "dev", TEAM_WORKTREE: $wt}')
  for role in planner builder reviewer; do
    run_bin -0 team-worker T7 "$role" "$wt1" -- go
    assert_equal "$(stack_labels "$(generated settings "$role")")" "$want"
  done
  ticket_worktree 03
  run_bin -0 team-worker T7 builder "$twt" -- "Read your brief at $(build_brief 03)"
  assert_equal "$(stack_labels "$TEAM_HOME/tasks/T7/settings.builder.proj--03.json")" \
    "$(jq -cn --arg wt "$twt" '{TEAM_OWNER: "agent-team", TEAM_TASK: "T7", TEAM_KIND: "dev", TEAM_WORKTREE: $wt}')"
}

@test "the labels never include TEAM_EXPIRES, which team-stack up sets empty itself" {
  stack_block
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(jq -c '.env | has("TEAM_EXPIRES")' "$(generated settings builder)")" false
}

@test "a project with no stack block, a topic session and T0 carry no stack labels" {
  open_task T7
  run_bin -0 team-worker T7 builder "$wt1" -- go
  assert_equal "$(stack_labels "$(generated settings builder)")" "{}"
  stack_block
  run_bin -0 team-worker T0 builder "$wt1" -- go
  assert_equal "$(stack_labels "$TEAM_HOME/tasks/T0/settings.builder.proj.json")" "{}"
  open_topic T9
  run_bin -0 team-worker T9 topic "$wt1" -- go
  assert_equal "$(stack_labels "$TEAM_HOME/tasks/T9/settings.topic.proj.json")" "{}"
}
