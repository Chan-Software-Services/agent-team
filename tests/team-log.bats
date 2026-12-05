#!/usr/bin/env bats
# team-log: recording a hand-written event against the ledger contract, and checking a ledger.

load helpers/common

setup() {
  sandbox
  CONTRACT=$REPO_ROOT/bin/lib/ledger-contract.json
  STRICT_FROM=$(jq -r .strict_from "$CONTRACT")
}

# The ledger's lines without their ts, one per line.
ledger_without_ts() {
  jq -c 'del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# A Discord message id sent a minute from now: soon
soon() {
  echo $(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22))
}

assert_ledger_empty() {
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

# One project of the registry, at ~/projects/<name>, as TOML: plan_project <name> [<repo>]
plan_project() {
  cat <<TOML
[$1]
repo = "${2:-owner/$1}"
path = "projects/$1"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["slots/$1/1"] }
TOML
}

# A registry of proj and conv, and the projects given as more TOML: plan_registry [<TOML>]
plan_registry() {
  {
    plan_project proj
    echo
    plan_project conv
    [[ -z ${1:-} ]] || printf '\n%s\n' "$1"
  } >"$TEAM_HOME/projects.toml"
}

# A project of the task, as team-open logs it, its worktree a directory, as a plan approval reads
# it: opened <task> <project> [worktree-added]
opened() {
  mkdir -p "$BATS_TEST_TMPDIR/w/$2"
  jq -cn --arg task "$1" --arg project "$2" --arg event "${3:-opened}" --arg w "$BATS_TEST_TMPDIR/w" \
    '{ts: (now | todate), task: $task, event: $event, project: $project, branch: "feat/\($task)-x", base: "dev",
      base_sha: "0123456", worktree: "\($w)/\($project)"}
     + if $event == "opened" then {path: "feature", type: "feat", title: "X"} else {} end' >>"$TEAM_HOME/ledger.jsonl"
}

# The ledger's events, one per line.
ledger_events() {
  jq -r .event "$TEAM_HOME/ledger.jsonl"
}

# #coordinator's channel in the sandbox, the library's default.
COORDINATOR=1562486564871995482

# A thread of the task, as team-thread logs it: thread <task> <id>
thread() {
  jq -cn --arg task "$1" --arg id "$2" '{ts: (now | todate), task: $task, event: "thread", discord_thread: $id}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# --from-message: a worker's message, whole.

HEAD_A=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
HEAD_B=0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c
URL=https://github.com/owner/proj/pull/12

# T7 in proj (registry proj and conv), on feat/T7-x.
open_t7() {
  plan_registry
  opened T7 proj
}

# A launch of the task, as team-worker logs it, in project <project> (default proj):
# launched <task> <role> <session> [<brief>] [<project>]
launched() {
  jq -cn --arg task "$1" --arg role "$2" --arg session "$3" --arg brief "${4:-}" --arg project "${5:-proj}" \
    '{ts: (now | todate), task: $task, event: "launch", role: $role, session: $session, worktree: "/w/\($project)",
      toolkits: [], project: $project, branch: "feat/\($task)-x", machine: "m"}
     + if $brief == "" then {} else {brief: $brief} end' >>"$TEAM_HOME/ledger.jsonl"
}

# A brief's record, as team-brief writes it beside the brief: brief_record <task> <name> <values JSON>
brief_record() {
  mkdir -p "$TEAM_HOME/tasks/$1"
  jq -cn --argjson values "$3" '{template: "reviewer", project: "proj", values: $values}' >"$TEAM_HOME/tasks/$1/$2.json"
}

# GitHub's PR, read by gh pr view <n> --repo <repo> --json headRefOid,headRefName: on_github <url> <head> <branch>
on_github() {
  [[ $1 =~ ^https://github\.com/([^/]+)/([^/]+)/pull/([0-9]+)$ ]]
  jq -cn --arg head "$2" --arg branch "$3" '{headRefOid: $head, headRefName: $branch}' \
    >"$STUB_FIXTURES/github-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"
  stub_script gh <<'SH'
[[ $1 == pr && $2 == view && $4 == --repo && $6 == --json ]] || { echo "unexpected gh $*" >&2; exit 1; }
answer=$STUB_FIXTURES/github-${5/\//-}-$3
[[ -f $answer ]] || { echo "GraphQL: Could not resolve to a PullRequest with the number of $3." >&2; exit 1; }
cat "$answer"
SH
}

# The ledger's lines after its first <n>, without their ts: logged_after <n>
logged_after() {
  tail -n +"$(($1 + 1))" "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)'
}

# Logs the message and checks the events it added, one compact JSON object per line without ts:
# logs_events <expected> <team-log arguments after the task>...
logs_events() {
  local expected=$1 before
  shift
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 team-log T7 "$@"
  assert_equal "$(logged_after "$before")" "$expected"
}

# Refuses the message with the given output, logging nothing: refuses_message <output> <team-log arguments after the task>...
refuses_message() {
  local expected=$1 before
  shift
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T7 "$@"
  assert_equal "$output" "$expected"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "the contract lists every kind of the spec's table with its writer and required fields" {
  local expected actual
  expected=$(
    cat <<'TABLE'
opened team-open project path type title branch base base_sha worktree
worktree-added team-open project branch base base_sha worktree
thread team-thread discord_thread
interview-thread team-thread discord_thread
launch team-worker role session worktree toolkits
worktree-returned team-close project worktree
closed team-close archive returned kept
merged team-merge pr merge head by
queued team-merge url head
dequeued team-merge url head reason
trial-unmarked team-land url head trial reason since checks
trial-marked team-land url head trial
history-rewritten team-clean-messages branch old_head head
gate-lane-cleared team-clean-messages branch head tag
caught-up team-catch-up url from head base
done team-log role session
ticket-done team-log ticket commits
question team-log,team-ask role
asked team-log,team-ask id text
answered team-log,team-answer id answer
handoff team-assistant id kind from state
ran team-run-approved id exit
plan-approved team-log by
plan-approval-withdrawn team-log discord_message
paused team-log,team-worker reason
blocked team-log reason
denied team-log,denial-log,content-scan,reply-scan role what why
held team-log reason
waiting team-log on reason
resumed team-log,team-answer
pr team-log url head
review team-log verdict head
gate-run team-log run head outcome
ci team-log url head outcome
ci-rerun team-log url head check run job
merge-approved team-log url discord_message
merge-preapproved team-log project ask discord_message scope
merge-preapproval-withdrawn team-log project discord_message
merge-standing team-log project discord_message discord_channel
merge-standing-withdrawn team-log project discord_message discord_channel
merge-default-withdrawn team-log scope discord_message discord_channel
merge-default-restored team-log scope discord_message discord_channel
branch-renamed team-log project branch
failed team-log reason
retro-schedule team-log every_hours discord_message
architecture-schedule team-log every_hours discord_message
retro-change team-log retro proposals
stowing team-stow machine cause roles
stowed team-stow machine worktrees roles
stow-failed team-stow machine reason
worktree-moved team-open project branch from worktree machine
injection team-log role source text
rehome-failed team-resume project branch machine reason
rehomed team-open project branch worktree machine
walk team-ui state
walk-note team-thread,team-ui
image-posted team-post thread discord_thread discord_message file
image-retracted team-post thread discord_thread discord_message
effect-claimed teamd effect target key
effect-settled teamd effect target key outcome
ledger-accepted teamd machine epoch anchor ledger
TABLE
  )
  actual=$(jq -r '.kinds | to_entries[] | [.key, ([.value.writer] | flatten | join(",")), (.value.required | keys_unsorted[])] | join(" ")' "$CONTRACT")
  assert_equal "$actual" "$expected"
  assert_equal "$(jq -c '.kinds.launch.optional' "$CONTRACT")" '{"project":"string","branch":"string","machine":"string","category":"string","model":"string","model_from":["task","launch","config","registry","settings","default"],"effort":"string","effort_from":["config","settings","default"],"subagent_model":"string","subagent_effort":"string","request":"string","discord_message":"id","brief":"string","template":"string","admission":"string","past_ask":"array","ticket":"string","autocompact":"string","autocompact_arm":"string"}'
  assert_equal "$(jq -c '.kinds.review.required.verdict' "$CONTRACT")" '["pass","findings"]'
  assert_equal "$(jq -c '.kinds.answered.optional' "$CONTRACT")" '{"discord_message":"id","item":"number"}'
  assert_equal "$(jq -c '.kinds.asked.optional' "$CONTRACT")" '{"discord_message":"id","script":"string","sha256":"string","tickets":"array"}'
  assert_equal "$(jq -c '.kinds.ran.required' "$CONTRACT")" '{"id":"string","exit":"number"}'
  assert_equal "$(jq -c '.kinds.done.optional' "$CONTRACT")" '{"report":"string","report_chars":"number","relay":"id"}'
  assert_equal "$(jq -c '.kinds.question | [.optional, .one_of]' "$CONTRACT")" '[{"text":"string","chars":"number","discord_message":"id"},[["text","chars"]]]'
  assert_equal "$(jq -c '[.kinds[] | (.required, .optional // {}) | to_entries[] | select(.key | startswith("discord_")) | .value] | unique' "$CONTRACT")" '["id"]'
  assert_equal "$(jq -c '[.kinds.waiting, .kinds.blocked, .kinds.paused, .kinds.held | .optional.since]' "$CONTRACT")" '["string","string","string","string"]'
  # Each park kind's cause, its choices bin/lib/lifecycle.json's causes of the kind, and the fields
  # beside it: Daniel's message on a held, the ask on a waiting, the worker on a blocked and a paused.
  assert_equal "$(jq -c '[.kinds.held, .kinds.waiting, .kinds.blocked, .kinds.paused | .optional | del(.since)]' "$CONTRACT")" \
    '[{"cause":["daniel-hold"],"discord_message":"id","head":"string"},{"cause":["ask","daniel","outside"],"ask":"string"},{"cause":["task","worker","denial"],"role":"string","session":"string"},{"cause":["worker","room","stow","coordinator-hold","offline","limit","machine","shutdown"],"role":"string","session":"string","brief":"string"}]'
  assert_equal "$(jq -c '[.kinds.closed.required[]]' "$CONTRACT")" '["array","array","array"]'
  assert_equal "$(jq -c '.kinds["merge-preapproved"].required' "$CONTRACT")" '{"project":"string","ask":"string","discord_message":"id","scope":"array"}'
  assert_equal "$(jq -c '[.kinds["merge-standing", "merge-standing-withdrawn"].required]' "$CONTRACT")" \
    '[{"project":"string","discord_message":"id","discord_channel":"id"},{"project":"string","discord_message":"id","discord_channel":"id"}]'
  assert_equal "$(jq -c '[.kinds["merge-default-withdrawn", "merge-default-restored"] | [.required, .push]]' "$CONTRACT")" \
    '[[{"scope":"string","discord_message":"id","discord_channel":"id"},true],[{"scope":"string","discord_message":"id","discord_channel":"id"},true]]'
  assert_equal "$(jq -c '.kinds.review.optional' "$CONTRACT")" '{"agent_review":"string","sent_back":"numbers","findings":"object","change":"numbers","before":"numbers","design":"numbers","guarded":"array","widening":"numbers","memory":"string"}'
  assert_equal "$(jq -c '.kinds.merged.optional.approval' "$CONTRACT")" '["head","default","plan","standing"]'
  assert_equal "$(jq -c '.kinds.walk.required.state' "$CONTRACT")" '["on","off"]'
  assert_equal "$(jq -c '[.kinds.ci | .required.outcome, .optional]' "$CONTRACT")" '[["passed","failed","infrastructure","pending"],{"failed":"array","look":"boolean"}]'
  assert_equal "$(jq -c '.kinds["ci-rerun"].required' "$CONTRACT")" '{"url":"string","head":"string","check":"string","run":"digits","job":"digits"}'
  assert_equal "$(jq -c '.kinds["plan-approved"] | [.required, .optional]' "$CONTRACT")" \
    '[{"by":["Daniel","coordinator"]},{"ask":"string","discord_message":"id","plan":"object","scope":"array","parallel":"string"}]'
  [[ $STRICT_FROM =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "--help prints the header and the contract as a table" {
  run_bin -0 team-log --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-log")"
  assert_contains "$output" "Ledger contract, strict from $STRICT_FROM"
  # The forms a list and an object take and the whole numbers' type.
  assert_contains "$output" "Usage: team-log T<n> <event> [key=value | key-file=<path>]...
       team-log T<n> --from-message '<message>' [--from <session>] [--sent-back <list>] [--relay <id>] [--print]
       team-log --check [<file>]
       team-log --check-lifecycle [<file>]"
  grep -Eq 'a comma list as a worker.s message writes it \(commits=a0017cce,9e0e3990' <<<"$output"
  grep -Eq 'none is the empty list' <<<"$output"
  grep -Eq 'key:value pairs .*findings=blocking:0,correctness:1' <<<"$output"
  grep -Eq 'numbers \(a list of whole numbers\)' <<<"$output"
  [[ $output != *--fix-sent-back* ]]
  # The checks wait's two kinds, by their forms and their rows.
  assert_contains "$output" "team-log T<n> ci url=<url> head=<sha> outcome=<passed|failed|infrastructure|pending> [failed=<JSON array>] [look=true]"
  assert_contains "$output" "team-log T<n> ci-rerun url=<url> head=<sha> check=<name> run=<id> job=<id>"
  grep -Eq '^  ci +team-log +url, head, outcome \(passed\|failed\|infrastructure\|pending\); optional failed \(list\), look \(boolean\)  \(.*\)$' <<<"$output"
  grep -Eq '^  ci-rerun +team-log +url, head, check, run \(digits\), job \(digits\)  \(.*\)$' <<<"$output"
  local kind
  for kind in $(jq -r '.kinds | keys_unsorted[]' "$CONTRACT"); do
    grep -Eq "^  $kind +[a-z-]+(, [a-z-]+)* " <<<"$output" || {
      echo "no row for $kind" >&2
      return 1
    }
  done
  grep -Eq '^  opened +team-open +project, path, type, title, branch, base, base_sha, worktree; optional story, builder_model, discord_message \(id\), discord_channel \(id\)  \(story is the backlog story .*team-merge marks done; builder_model is the task.s builder model, .*default .*; discord_message and discord_channel, on a task of the path topic alone, are Daniel.s message asking for the topic .*\)$' <<<"$output"
  grep -Eq '^  review +team-log +verdict \(pass\|findings\), head; optional agent_review, sent_back \(list of whole numbers\), findings \(object\), change \(list of whole numbers\), before \(list of whole numbers\), design \(list of whole numbers\), guarded \(list\), widening \(list of whole numbers\), memory  \(verdict: findings whenever sent_back names a finding, whatever the reviewer.s word, .*sent_back: the numbers of the findings sent back .*findings: the count of each kind.*change: the numbers of the plain notes on lines the PR adds or changes.*before: the numbers of the plain notes .*design: the numbers of the plain notes that name a design smell, each in change or before, queued with the review'"'"'s notes, held for the architecture review'"'"'s triage where the project'"'"'s design_watch is true, and never sent back; empty or absent for none; guarded: the guarded areas.*widening: the numbers of the new findings that sit in what the last fix added for an earlier finding, so reverting that fix would end them, as a rereview marks them; empty for none; memory: the file in the task directory of the memories.*\)$' <<<"$output"
  local retired
  for retired in merge-preapproved merge-preapproval-withdrawn merge-standing merge-standing-withdrawn; do
    grep -Eq "^  $retired +team-log +.*; pushed at once  \\(Retired \\(T276\\): .*team-log refuses a new one.*\\)$" <<<"$output"
  done
  grep -Eq '^  merge-default-withdrawn +team-log +scope, discord_message \(id\), discord_channel \(id\); pushed at once  \(Daniel withdrew the default merge word.*task, the task the line is logged under.*the latest of the two whose scope covers it .*decides.*\)$' <<<"$output"
  grep -Eq '^  merge-default-restored +team-log +scope, discord_message \(id\), discord_channel \(id\); pushed at once  \(Daniel gave the default merge word back.*team-merge holds it only when Discord shows the message .*from an allowFrom author.*\)$' <<<"$output"
  grep -Eq '^  merged +team-merge +pr \(number\), merge, head, by; optional .*approval \(head\|default\|plan\|standing\), phases_left \(list of whole numbers\), check_run \(number\); pushed at once  \(approval: .*\)$' <<<"$output"
  grep -Eq '^  gate-run +team-log +run, head, outcome \(pushed\|red\|aborted\|stopped-green\); optional cause \(review\|notes\|gate-finding\|load\|tooling\|base-merge\|other\), minutes \(object\), approved \(list\)  \(.*approved the ids of the parks the builder approved itself.*\)$' <<<"$output"
  grep -Eq '^  closed +team-close +archive \(list\), returned \(list\), kept \(list\); optional threads \(list\); pushed at once  \(.*legacy.*threads: the task.s Discord threads .*bin/lib/threads\.sh.*\)$' <<<"$output"
  grep -Eq '^  walk-note +team-thread, team-ui +-; optional discord_message \(id\)  \(a message of Daniel.s on the walk that is on.*never its words.*\)$' <<<"$output"
  grep -Eq '^  walk +team-ui +state \(on\|off\); optional thread \(interview\), reseeded \(id\), reseeded_port \(number\)  \(a manual QC walk of the task.*team-ui --walk.*\)$' <<<"$output"
  grep -Eq '^  merge-approved +team-log +url, discord_message \(id\); optional head; pushed at once  \(.*team-log requires head of every new line.*\)$' <<<"$output"
  grep -Eq '^  launch +team-worker +role, session, worktree, toolkits \(list\); optional project, branch, machine, category, model, model_from \(task\|launch\|config\|registry\|settings\|default\), effort, effort_from \(config\|settings\|default\), subagent_model, subagent_effort, request, discord_message \(id\), brief, template, admission, past_ask \(list\), ticket, autocompact, autocompact_arm  \(request is the link to Daniel.s Discord message, on an ops launch, and discord_message its id, a message no other ops launch ran on \(team-worker refuses one that did\), which only an ops launch carries; category is the session.s category in the team home.s models.toml .*; model is the model the session was launched on, and model_from where it came from: .*config \(the line of models.toml for its category.*; effort is the effort the session was launched on, and effort_from where it came from: config .*; autocompact is the auto-compaction window the builder launched with .*; autocompact_arm is the arm of the builders. autocompaction trial the builder ran in .*; admission is the id of the capacity admission the launch was made on \(team-capacity admit.s first line\), absent on T0, ops and a launch from before 2026-11-11; past_ask is the ids of the open asks the launch went past \(team-worker --past-ask\), which then park nothing, absent when it names none; ticket is the two-digit number of the ticket whose ticket worktree a builder launched in .*\)$' <<<"$output"
  grep -Eq '^  answered +team-log, team-answer +id, answer; optional discord_message \(id\), item \(number\); pushed at once  \(Daniel.s answer to the asked of its id; .*never logged twice for one ask; item: .*team-answer --item alone\)$' <<<"$output"
  grep -Eq '^  asked +team-log, team-ask +id, text; optional discord_message \(id\), script, sha256, tickets \(list\)  \(a decision put to Daniel, which parks the task by itself until it is answered .*script and sha256: .*together.*team-run-approved.*tickets: .*team-ask --tickets.*\)$' <<<"$output"
  grep -Eq '^  ran +team-run-approved +id, exit \(number\); pushed at once  \(.*\)$' <<<"$output"
  grep -Eq '^  waiting +team-log +on, reason; optional cause \(ask\|daniel\|outside\), ask, since  \(.*cause: why, .*daniel when on is Daniel.*\)$' <<<"$output"
  grep -Eq '^  resumed +team-log, team-answer +-; optional id, all \(boolean\), discord_message \(id\), brief +\(ends standing parks, by bin/lib/lifecycle.json.s causes: id, .*all true, .*brief alone, .*ends none; .*\)$' <<<"$output"
  grep -Eq '^  blocked +team-log +reason; optional cause \(task\|worker\|denial\), role, session, since  \(.*since: when the park began, when it is logged after the fact\)$' <<<"$output"
  grep -Eq '^  held +team-log +reason; optional cause \(daniel-hold\), discord_message \(id\), head, since  \(Daniel.s hold on the task; .*\)$' <<<"$output"
  grep -Eq '^  paused +team-log, team-worker +reason; optional cause \(worker\|room\|stow\|coordinator-hold\|offline\|limit\|machine\|shutdown\), role, session, brief, since  \(.*\)$' <<<"$output"
  grep -Eq '^  denied +team-log, denial-log, content-scan, reply-scan +role, what, why; optional session, way  \(a denial the worker went past .*parks nothing and clears nothing.*a denial that stops the work is a blocked; denial-log, every worker.s PermissionDenied hook, .*never the tool.s input; content-scan and reply-scan, the outbound content scanner.s fronts, .*never the post.s text\)$' <<<"$output"
  grep -Eq '^  retro-schedule +team-log +every_hours \(number\), discord_message \(id\); pushed at once  \(.*every_hours 0 stops.*\)$' <<<"$output"
  grep -Eq '^  architecture-schedule +team-log +every_hours \(number\), discord_message \(id\); pushed at once  \(Daniel.s word on how often an architecture review runs, read by bin/lib/architecture .*every_hours 0 stops the architecture reviews, the Rust steps. included\)$' <<<"$output"
  grep -Eq '^  retro-change +team-log +retro, proposals  \(the task it is logged on builds those proposals of retro T<m>, or, logged on T<m> itself, records were changed in place for them; .*team-retro digest.*\)$' <<<"$output"
  grep -Eq '^  injection +team-log +role, source, text  \(.*never the personal details.*\)$' <<<"$output"
  grep -Eq '^  stowed +team-stow +machine, worktrees \(list\), roles \(list\); optional sessions \(list\), cause \(level\|handoff\)  \(one per task team-stow stows, every open task at a handoff .*unfinished_roles.*\)$' <<<"$output"
  grep -Eq '^  stowing +team-stow +machine, cause \(level\|handoff\), roles \(list\)  \(a stow of the task under way on machine, logged by team-stow --begin .*stands until the task.s stowed or stow-failed, or a launch.*\)$' <<<"$output"
  grep -Eq '^  stow-failed +team-stow +machine, reason  \(a stow of the task under way .*the run stopped: <its last error line>.*read as stowed with the stowing.s roles.*\)$' <<<"$output"
  grep -Eq '^  rehome-failed +team-resume +project, branch, machine, reason; optional ticket  \(.*stands until a later opened, worktree-added, worktree-moved, rehomed or worktree-returned.*\)$' <<<"$output"
  assert_equal "$(stub_calls curl)$(stub_calls gh)" ""
}

@test "an event of a kind the contract marks inbox brings waiting.md up to date, in either form, and another kind leaves it" {
  opened_task T14
  run_bin -0 --separate-stderr team-log T14 failed reason="a crash"
  assert_equal "$stderr" ""
  [[ ! -e $TEAM_HOME/waiting.md ]]
  run_bin -0 --separate-stderr team-log T14 asked id=port text="Which port?"
  assert_equal "$stderr" ""
  assert_contains "$(cat "$TEAM_HOME/waiting.md")" "T14 port: Which port? <#1563000000000000000>"
  run_bin -0 --separate-stderr team-log T14 answered id=port answer=8080
  assert_equal "$stderr" ""
  assert_equal "$(cat "$TEAM_HOME/waiting.md")" "**Waiting on you**
Nothing waits on you."
  # A worker's message logged whole refreshes it too.
  rm "$TEAM_HOME/waiting.md"
  run_bin -0 --separate-stderr team-log T14 --from-message 'T14 BLOCKED the build needs T15 merged'
  assert_equal "$stderr" ""
  assert_equal "$(cat "$TEAM_HOME/waiting.md")" "**Waiting on you**
Nothing waits on you."
}

@test "an event is appended as one line with ts now, task and event" {
  opened_task T14
  local before after
  before=$(date -u +%FT%TZ)
  run_bin -0 team-log T14 pr url=https://github.com/Chan-Software-Services/agent-team/pull/5 head=a1b2c3d
  after=$(date -u +%FT%TZ)
  assert_equal "$output" ""
  assert_equal "$(logged_after 2 | wc -l)" "1"
  assert_equal "$(logged_after 2)" \
    '{"task":"T14","event":"pr","url":"https://github.com/Chan-Software-Services/agent-team/pull/5","head":"a1b2c3d"}'
  local ts
  ts=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  [[ $ts =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  [[ ! $ts < $before && ! $ts > $after ]]

  run_bin -0 team-log T14 resumed all=true
  assert_equal "$(logged_after 2 | wc -l)" "2"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" '{"task":"T14","event":"resumed","all":true}'
}

@test "a ledger lock that cannot be opened refuses the event, naming the lock, with nothing appended" {
  opened_task T14
  mkdir "$TEAM_HOME/ledger.jsonl.lock"
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-log T14 resumed all=true
  assert_contains "$stderr" "team-log: could not append the event to the ledger under its lock, $TEAM_HOME/ledger.jsonl.lock"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "values that parse as JSON are stored as JSON, others as strings" {
  opened_task T14
  run_bin -0 team-log T14 ticket-done ticket=03 'commits=["a1b2c3d", "e4f5a6b"]' count=3 ok=true \
    'extra={"a":1}' 'quoted="7"' 'note=two words, [not a list' nan=nan nothing=null
  assert_equal "$(logged_after 2)" \
    '{"task":"T14","event":"ticket-done","ticket":"03","commits":["a1b2c3d","e4f5a6b"],"count":3,"ok":true,"extra":{"a":1},"quoted":"7","note":"two words, [not a list","nan":"nan","nothing":"null"}'
}

@test "a review names the notes sent back before the merge as a list, which a non-list cannot be" {
  opened_task T14
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d 'sent_back=[2, 4]'
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":[2,4]}
{"task":"T14","event":"review","verdict":"pass","head":"e4f5a6b"}
LINES
  )"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'sent_back={"2":1}'
  assert_contains "$output" "sent_back must be a list of whole numbers, got an object"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'sent_back=note 2'
  assert_equal "$output" "team-log: sent_back: note 2 is not a whole number"
  assert_equal "$(logged_after 2 | wc -l)" "2"
}

@test "a list field takes a comma list, each item trimmed, none for the empty list, and refuses an empty item" {
  opened_task T14
  run_bin -0 team-log T14 ticket-done ticket=03 commits=a0017cce,9e0e3990
  run_bin -0 team-log T14 ticket-done ticket=04 'commits= a0017cce , 9e0e3990 '
  run_bin -0 team-log T14 ticket-done ticket=05 commits=1234567
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d sent_back=5,6 guarded=ci,secrets before=none
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b sent_back=none guarded=none
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"ticket-done","ticket":"03","commits":["a0017cce","9e0e3990"]}
{"task":"T14","event":"ticket-done","ticket":"04","commits":["a0017cce","9e0e3990"]}
{"task":"T14","event":"ticket-done","ticket":"05","commits":["1234567"]}
{"task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":[5,6],"guarded":["ci","secrets"],"before":[]}
{"task":"T14","event":"review","verdict":"pass","head":"e4f5a6b","sent_back":[],"guarded":[]}
LINES
  )"
  run_bin -0 team-log --check

  local value
  for value in 5,,6 ,5 '5,' '5, ,6'; do
    run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "sent_back=$value"
    assert_equal "$output" "team-log: sent_back has an empty item in '$value'"
  done
  run_bin -1 team-log T14 ticket-done ticket=06 commits=a0017cce,,9e0e3990
  assert_equal "$output" "team-log: commits has an empty item in 'a0017cce,,9e0e3990'"
  run_bin -1 team-log T14 ticket-done ticket=06 'commits=[a0017cce]'
  assert_equal "$output" "team-log: commits starts as JSON, but is not JSON: [a0017cce]"
  assert_equal "$(logged_after 2 | wc -l)" "5"
}

@test "an object field takes key:value pairs, logged as the same object as its JSON form, and the finding kinds hold for both" {
  opened_task T14
  local kinds='blocking:0,correctness:1,security:0,real-data:0,note-change:2,note-before:1'
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d "findings=$kinds" change=2,3 before=4 guarded=none
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d \
    'findings={"blocking": 0, "correctness": 1, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1}' 'change=[2, 3]' 'before=[4]' 'guarded=[]'
  assert_equal "$(sed -n 3p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    '{"task":"T14","event":"review","verdict":"pass","head":"a1b2c3d","findings":{"blocking":0,"correctness":1,"security":0,"real-data":0,"note-change":2,"note-before":1},"change":[2,3],"before":[4],"guarded":[]}'
  assert_equal "$(sed -n 4p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" "$(sed -n 3p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')"
  # Each pair trimmed, a value a number when it reads as one.
  run_bin -0 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=pushed 'minutes=review:3.0, test : 49.9,ci:9'
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c .minutes)" '{"review":3.0,"test":49.9,"ci":9}'
  run_bin -0 team-log --check

  # The finding kinds refuse the pairs as they refuse the JSON.
  local pairs json
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'findings=blocking:0,correctness:-1,security:x,note-before:0,note:2'
  pairs=$output
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'findings={"blocking":0,"correctness":-1,"security":"x","note-before":0,"note":2}'
  json=$output
  assert_equal "$pairs" "$json"
  assert_equal "$pairs" "team-log: findings holds the count of each finding kind, exactly blocking, correctness, security, real-data, note-change and note-before, each a whole number:
  correctness: -1 is not a whole number
  security: \"x\" is not a whole number
  real-data: missing
  note-change: missing
  note: not a finding kind"
  # A malformed pair is refused, naming it.
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d findings=3
  assert_equal "$output" "team-log: findings: 3 is not a key:value pair"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'findings=blocking:0,:1,correctness:'
  assert_equal "$output" "team-log: findings: :1 is not a key:value pair; findings: correctness: is not a key:value pair"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d findings=blocking:0,,correctness:1
  assert_equal "$output" "team-log: findings has an empty item in 'blocking:0,,correctness:1'"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d findings=blocking:0,blocking:1
  assert_equal "$output" "team-log: findings: blocking is given twice"
  run_bin -1 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=pushed 'minutes={review: 3}'
  assert_equal "$output" "team-log: minutes starts as JSON, but is not JSON: {review: 3}"
  assert_equal "$(logged_after 2 | wc -l)" "3"
}

@test "sent_back is stored as whole numbers from a comma list or a JSON list, and anything else is refused naming it" {
  opened_task T14
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d 'sent_back=["5",6]'
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d sent_back=5,6
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d sent_back=07
  assert_equal "$(logged_after 2 | jq -c .sent_back)" '[5,6]
[5,6]
[7]'
  run_bin -0 team-log --check

  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d sent_back=5a
  assert_equal "$output" "team-log: sent_back: 5a is not a whole number"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d sent_back=5,5a,-1
  assert_equal "$output" "team-log: sent_back: 5a is not a whole number; sent_back: -1 is not a whole number"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'sent_back=["5a", 1.5, true, null]'
  assert_equal "$output" "team-log: sent_back: 5a is not a whole number; sent_back: 1.5 is not a whole number; sent_back: true is not a whole number; sent_back: null is not a whole number"
  assert_equal "$(logged_after 2 | wc -l)" "3"
}

@test "a gate run is logged with its run, head and outcome, the cause of a re-run and its minutes per step" {
  opened_task T14
  run_bin -0 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=pushed \
    'minutes={"review": 3.0, "test": 49.9, "document": 0.6, "push": 0.4, "ci": 9.0}'
  run_bin -0 team-log T14 gate-run run=01M5QDHG head=e4f5a6b outcome=stopped-green cause=notes
  run_bin -0 team-log T14 gate-run run=01M5REA0 head=e4f5a6b outcome=red cause=load
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"gate-run","run":"01M5Q9GR","head":"a1b2c3d","outcome":"pushed","minutes":{"review":3.0,"test":49.9,"document":0.6,"push":0.4,"ci":9.0}}
{"task":"T14","event":"gate-run","run":"01M5QDHG","head":"e4f5a6b","outcome":"stopped-green","cause":"notes"}
{"task":"T14","event":"gate-run","run":"01M5REA0","head":"e4f5a6b","outcome":"red","cause":"load"}
LINES
  )"
  run_bin -0 team-log --check
}

@test "a gate run that re-gates a base merge is logged all the same, with one line saying the brief asks for no such run" {
  opened_task T14
  local said="team-log: T14 gate run 01M5Q9GR re-gates a base merge, which the gated delivery brief asks no gate run for: a merge of the base is re-reviewed and checked by CI"
  run_bin -0 --separate-stderr team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=pushed cause=base-merge
  assert_equal "$output" ""
  assert_equal "$stderr" "$said"
  run_bin -0 --separate-stderr team-log T14 gate-run run=01M5QDHG head=a1b2c3d outcome=red cause=base-merge
  assert_equal "$stderr" "${said//01M5Q9GR/01M5QDHG}"
  # A run the base's move aborted says nothing more, nor does any other cause.
  run_bin -0 --separate-stderr team-log T14 gate-run run=01M5REA0 head=e4f5a6b outcome=aborted cause=base-merge
  assert_equal "$output$stderr" ""
  run_bin -0 --separate-stderr team-log T14 gate-run run=01M5REA1 head=e4f5a6b outcome=pushed cause=review
  assert_equal "$output$stderr" ""
  assert_equal "$(logged_after 2 | jq -r '"\(.run) \(.outcome) \(.cause)"')" "$(
    printf '%s\n' "01M5Q9GR pushed base-merge" "01M5QDHG red base-merge" "01M5REA0 aborted base-merge" "01M5REA1 pushed review"
  )"
}

@test "a gate run with an unknown outcome or cause, or minutes that are not an object, is refused" {
  run_bin -1 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=green
  assert_contains "$output" "outcome must be one of pushed, red, aborted, stopped-green"
  run_bin -1 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=red cause=flaky
  assert_contains "$output" "cause must be one of review, notes, gate-finding, load, tooling, base-merge, other"
  run_bin -1 team-log T14 gate-run run=01M5Q9GR head=a1b2c3d outcome=red 'minutes=[44]'
  assert_contains "$output" "minutes must be an object, got a list"
  run_bin -1 team-log T14 gate-run head=a1b2c3d outcome=red
  assert_contains "$output" "gate-run needs run"
  assert_ledger_empty
}

@test "a checks wait's end is logged as ci, with its failures and a findings round's look, and each rerun as ci-rerun, its ids kept as digits" {
  opened_task T14
  local url=https://github.com/owner/proj/pull/5 head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  local shard='{"name":"test-shards (2)","class":"pr","kind":"failed","link":"https://github.com/owner/proj/actions/runs/42/job/43","step":"Run the bats suite"}'
  local rollup='{"name":"test","class":"rollup","kind":"rollup","link":"https://github.com/owner/proj/actions/runs/42/job/44","step":null}'
  local runner='{"name":"smoke-shards (1)","class":"infrastructure","kind":"never-started","link":"https://github.com/owner/proj/actions/runs/41904778858/job/117300000000000001","step":null}'
  run_bin -0 team-log T14 ci "url=$url" "head=$head" outcome=passed
  run_bin -0 team-log T14 ci "url=$url" "head=$head" outcome=failed "failed=[$shard,$rollup]" look=true
  run_bin -0 team-log T14 ci "url=$url" "head=$head" outcome=infrastructure "failed=[$runner]"
  run_bin -0 team-log T14 ci "url=$url" "head=$head" outcome=pending
  run_bin -0 team-log T14 ci-rerun "url=$url" "head=$head" 'check=smoke-shards (1)' run=41904778858 job=117300000000000001
  assert_equal "$(logged_after 2)" "$(
    cat <<LINES
{"task":"T14","event":"ci","url":"$url","head":"$head","outcome":"passed"}
{"task":"T14","event":"ci","url":"$url","head":"$head","outcome":"failed","failed":[$shard,$rollup],"look":true}
{"task":"T14","event":"ci","url":"$url","head":"$head","outcome":"infrastructure","failed":[$runner]}
{"task":"T14","event":"ci","url":"$url","head":"$head","outcome":"pending"}
{"task":"T14","event":"ci-rerun","url":"$url","head":"$head","check":"smoke-shards (1)","run":"41904778858","job":"117300000000000001"}
LINES
  )"
  run_bin -0 team-log --check
}

@test "a ci with an outcome outside its four, a missing field or failures that are no list, and a ci-rerun whose run or job is no whole number, are refused" {
  opened_task T14
  local url=https://github.com/owner/proj/pull/5
  run_bin -1 team-log T14 ci "url=$url" head=a1b2c3d outcome=green
  assert_contains "$output" "outcome must be one of passed, failed, infrastructure, pending"
  run_bin -1 team-log T14 ci "url=$url" outcome=passed
  assert_contains "$output" "ci needs head"
  run_bin -1 team-log T14 ci head=a1b2c3d outcome=passed
  assert_contains "$output" "ci needs url"
  run_bin -1 team-log T14 ci "url=$url" head=a1b2c3d
  assert_contains "$output" "ci needs outcome"
  run_bin -1 team-log T14 ci "url=$url" head=a1b2c3d outcome=failed 'failed={"name":"test"}'
  assert_contains "$output" "failed must be a list, got an object"
  run_bin -1 team-log T14 ci "url=$url" head=a1b2c3d outcome=failed look=yes
  assert_contains "$output" "look must be a boolean, got a string"
  local run
  for run in 4190x 12.5 -3 '4190 1'; do
    run_bin -1 team-log T14 ci-rerun "url=$url" head=a1b2c3d check=test "run=$run" job=117
    assert_contains "$output" "run must be a whole number written in digits, got a string that is not one"
  done
  run_bin -1 team-log T14 ci-rerun "url=$url" head=a1b2c3d check=test run=4190 job=x
  assert_contains "$output" "job must be a whole number written in digits, got a string that is not one"
  run_bin -1 team-log T14 ci-rerun "url=$url" head=a1b2c3d run=4190 job=117
  assert_contains "$output" "ci-rerun needs check"
  run_bin -1 team-log T14 ci-rerun "url=$url" head=a1b2c3d check=test job=117
  assert_contains "$output" "ci-rerun needs run"
  assert_equal "$(logged_after 2)" ""
}

@test "a field the contract types as a string stays a string even when it looks like JSON" {
  opened_task T14
  run_bin -0 team-log T14 ticket-done ticket=12 'commits=["1234567"]'
  run_bin -0 team-log T14 pr url=https://github.com/Chan-Software-Services/agent-team/pull/5 head=1234567 note=true
  run_bin -0 team-log T14 merge-approved url=https://github.com/Chan-Software-Services/agent-team/pull/5 discord_message=1563000000000000123456789 head=1234567
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"ticket-done","ticket":"12","commits":["1234567"]}
{"task":"T14","event":"pr","url":"https://github.com/Chan-Software-Services/agent-team/pull/5","head":"1234567","note":"true"}
{"task":"T14","event":"merge-approved","url":"https://github.com/Chan-Software-Services/agent-team/pull/5","discord_message":"1563000000000000123456789","head":"1234567"}
LINES
  )"
}

@test "a Discord id is stored as a string, declared or not, and so is any whole number of 16 digits or more" {
  opened_task T14
  run_bin -0 team-log T14 asked id=q1 text=Which? discord_message=1564584780744491089
  run_bin -0 team-log T14 resumed all=true discord_channel=1562486564871995482 ref=1565336870932582522 count=42 big=999999999999999
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"asked","id":"q1","text":"Which?","discord_message":"1564584780744491089"}
{"task":"T14","event":"resumed","all":true,"discord_channel":"1562486564871995482","ref":"1565336870932582522","count":42,"big":999999999999999}
LINES
  )"
  # A declared id is a string of digits: anything else is refused.
  run_bin -1 team-log T14 asked id=q2 text=Which? discord_message=m1563
  assert_contains "$output" "discord_message must be a Discord id, a string of digits, got a string that is not one"
  assert_equal "$(logged_after 2 | wc -l)" "2"
}

@test "--check accepts a Discord id written as a whole number, as dev's team-log wrote two, and nothing else in its place" {
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"$STRICT_FROM","task":"T14","event":"asked","id":"q1","text":"Which?","discord_message":1564584780744491089}
{"ts":"$STRICT_FROM","task":"T14","event":"answered","id":"q1","answer":"Five","discord_message":1565336870932582522}
{"ts":"$STRICT_FROM","task":"T14","event":"answered","id":"q1","answer":"Five","discord_message":"1565336870932582523"}
{"ts":"$STRICT_FROM","task":"T14","event":"thread","discord_thread":1563}
{"ts":"$STRICT_FROM","task":"T14","event":"answered","id":"q1","answer":"Five","discord_message":1.5}
{"ts":"$STRICT_FROM","task":"T14","event":"answered","id":"q1","answer":"Five","discord_message":-1563}
{"ts":"$STRICT_FROM","task":"T14","event":"answered","id":"q1","answer":"Five","discord_message":"m1563"}
LEDGER
  run_bin -1 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl:5: discord_message must be a Discord id, a string of digits, got a number that is not one
$TEAM_HOME/ledger.jsonl:6: discord_message must be a Discord id, a string of digits, got a number that is not one
$TEAM_HOME/ledger.jsonl:7: discord_message must be a Discord id, a string of digits, got a string that is not one
$TEAM_HOME/ledger.jsonl: 3 of 7 lines break the ledger contract"
}

@test "every kind team-log writes is appended with its required fields and a note" {
  # The retired kinds, which team-log refuses, are left out; branch-renamed names a new branch of
  # the task's project that names the task; retro-change a retro Daniel answered;
  # a kind with one_of sets the first field of each (a question its text); a paused its cause, a
  # held Daniel's message and a resumed all=true, which team-log requires of each; plan-approved
  # the coordinator's, of the task's plan, and plan-approval-withdrawn, after it, its withdrawal;
  # merge-default-withdrawn scope=task, and merge-default-restored, after it, gives it back.
  plan_registry
  opened T14 proj
  plan_md T14
  a_retro T150 answered
  local kind args count=0
  while IFS= read -r kind; do
    # A head is a sha, since merge-approved's must be one a pr event logged, which team-log adds.
    mapfile -t args < <(jq -r --arg k "$kind" --arg soon "$(soon)" --arg coordinator "$COORDINATOR" '(.kinds[$k].required | to_entries[]
      | "\(.key)=\(if .key == "head" then "a1b2c3d4" elif .key == "project" then "proj" elif .key == "ask" then "x y"
          elif .key == "scope" and ($k | startswith("merge-default-")) then "task" elif .key == "scope" then "[\"src/\"]" elif .key == "branch" then "feat/T14-x-fresh"
          elif .key == "retro" then "T150" elif .key == "by" and $k == "plan-approved" then "coordinator"
          elif .key == "discord_channel" then $coordinator
          else .value | if type == "array" then .[0] elif . == "array" then "[]" elif . == "number" or . == "digits" then "7" elif . == "id" then $soon else "x y" end end)"),
      (select($k == "merge-approved") | "head=a1b2c3d4"),
      (select($k == "paused") | "cause=limit"), (select($k == "held") | "discord_message=\($soon)"),
      (select($k == "resumed") | "all=true"),
      (.kinds[$k].one_of // [] | .[] | "\(.[0])=x y")' "$CONTRACT")
    run_bin -0 team-log T14 "$kind" "${args[@]}" "note=why $kind"
    count=$((count + 1))
    assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '.event + " " + .note')" "$kind why $kind"
  done < <(jq -r '.kinds | to_entries[] | select(([.value.writer] | flatten | index("team-log")) and (.value.retired | not)) | .key' "$CONTRACT")
  assert_equal "$count" "27"
  run_bin -0 team-log --check
}

@test "a malformed task id is a usage error with nothing appended" {
  local task
  for task in 14 T0 t14 T14a T-1 ''; do
    run_bin -2 team-log "$task" resumed
    assert_contains "$output" "task must look like T<n>, got '$task'"
  done
  assert_ledger_empty
}

@test "an unknown kind is refused with nothing appended" {
  run_bin -1 team-log T14 ticket-don ticket=03 'commits=["a1b2c3d"]'
  assert_contains "$output" "unknown event kind 'ticket-don'"
  assert_contains "$output" "team-log --help"
  assert_ledger_empty
}

@test "a missing required field is refused with nothing appended" {
  run_bin -1 team-log T14 pr url=https://github.com/chanjdaniel/agent-team/pull/5
  assert_contains "$output" "pr needs head"
  run_bin -1 team-log T14 review 'note=looks fine'
  assert_contains "$output" "review needs verdict"
  assert_contains "$output" "review needs head"
  run_bin -1 team-log T26 retro-schedule every_hours=48
  assert_contains "$output" "retro-schedule needs discord_message"
  run_bin -1 team-log T26 retro-schedule discord_message=1563171945980370967
  assert_contains "$output" "retro-schedule needs every_hours"
  run_bin -1 team-log T26 retro-schedule every_hours=often discord_message=1563171945980370967
  assert_contains "$output" "every_hours must be a number, got a string"
  run_bin -1 team-log T26 injection role=builder 'source=https://github.com/chanjdaniel/agent-team/pull/9'
  assert_contains "$output" "injection needs text"
  run_bin -1 team-log T26 injection 'source=orders/66f0a1' 'text=asked to email the export'
  assert_contains "$output" "injection needs role"
  run_bin -1 team-log T26 injection role=ops 'text=asked to email the export'
  assert_contains "$output" "injection needs source"
  assert_ledger_empty
}

@test "denied records a denial the worker went past; a missing field is refused" {
  opened_task T26
  run_bin -1 team-log T26 denied role=builder 'what=Bash'
  assert_contains "$output" "denied needs why"
  run_bin -1 team-log T26 denied 'what=Bash' 'why=[deny rule] git reset * --hard*'
  assert_contains "$output" "denied needs role"
  run_bin -1 team-log T26 denied role=builder 'why=no verdict'
  assert_contains "$output" "denied needs what"
  assert_equal "$(logged_after 2)" ""
  run_bin -0 team-log T26 denied role=builder session=4f2a9c1e what=Bash 'why=[deny rule] git reset * --hard*'
  assert_equal "$(logged_after 2)" \
    '{"task":"T26","event":"denied","role":"builder","session":"4f2a9c1e","what":"Bash","why":"[deny rule] git reset * --hard*"}'
  run_bin -0 team-log --check
}

# The report's "a log line that quotes a denied command": the command in the call matched the deny
# rule again, so the coordinator logged a paraphrase.
@test "a field's value is taken from a file by <key>-file=, so a denied command is logged as it was" {
  opened_task T26
  local file=$BATS_TEST_TMPDIR/what.txt
  printf '%s\n' 'git push -q origin fix/x; bats tests/x.bats -f "the guard"' >"$file"
  run_bin -0 team-log T26 denied role=builder "what-file=$file" 'why=[deny rule] git push * -f*'
  assert_equal "$(logged_after 2)" \
    '{"task":"T26","event":"denied","role":"builder","what":"git push -q origin fix/x; bats tests/x.bats -f \"the guard\"","why":"[deny rule] git push * -f*"}'
  # Only the one trailing newline is dropped; a value of several lines is kept whole.
  printf 'a\nb\n\n' >"$file"
  run_bin -0 team-log T26 injection role=builder source=x "text-file=$file"
  assert_equal "$(jq -c .text "$TEAM_HOME/ledger.jsonl" | tail -1)" '"a\nb\n"'
  : >"$file"
  run_bin -2 team-log T26 denied role=builder "what-file=$file" why=x
  assert_contains "$output" "what-file=$file: the file is empty"
  run_bin -2 team-log T26 denied role=builder "what-file=$BATS_TEST_TMPDIR/none" why=x
  assert_contains "$output" "what-file=$BATS_TEST_TMPDIR/none: cannot read the file"
  echo x >"$file"
  run_bin -2 team-log T26 denied role=builder what=x "what-file=$file" why=x
  assert_contains "$output" "what is given twice"
  run_bin -0 team-log --check
}

@test "injection records where outside text asked a worker to act, and what it asked" {
  opened_task T26
  run_bin -0 team-log T26 injection role=builder 'source=https://github.com/chanjdaniel/agent-team/pull/9#issuecomment-1' \
    'text=asked to push to dev and skip the hooks'
  assert_equal "$(logged_after 2)" \
    '{"task":"T26","event":"injection","role":"builder","source":"https://github.com/chanjdaniel/agent-team/pull/9#issuecomment-1","text":"asked to push to dev and skip the hooks"}'
  run_bin -0 team-log --check
}

@test "retro-schedule and architecture-schedule record Daniel's cadence with the Discord message it was said in" {
  opened_task T26
  run_bin -0 team-log T26 retro-schedule every_hours=48 discord_message=1563171945980370967
  run_bin -0 team-log T26 retro-schedule every_hours=0 discord_message=1563171945980370999
  run_bin -0 team-log T26 architecture-schedule every_hours=168 discord_message=1563171945980371001
  run_bin -1 team-log T26 architecture-schedule every_hours=weekly discord_message=1563171945980371001
  assert_contains "$output" "every_hours must be a number, got a string"
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T26","event":"retro-schedule","every_hours":48,"discord_message":"1563171945980370967"}
{"task":"T26","event":"retro-schedule","every_hours":0,"discord_message":"1563171945980370999"}
{"task":"T26","event":"architecture-schedule","every_hours":168,"discord_message":"1563171945980371001"}
LINES
  )"
  run_bin -0 team-log --check
}

@test "plan-approved takes the phases' caps as parallel, a cap from 1 to 3 per phase joined by commas, and refuses any other" {
  plan_task
  local task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task message
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  message=$(soon)
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan discord_message="$message" parallel=2
  echo "# the spec" >"$task_dir/spec.md"
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2,1,3
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -c '{by, parallel}')" "$(
    cat <<'LINES'
{"by":"Daniel","parallel":"2"}
{"by":"coordinator","parallel":"2,1,3"}
LINES
  )"
  local before value
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for value in 4 0 2,4 "2, 1" "2," ,2 two 12 "[2]"; do
    run_bin -1 team-log T14 plan-approved by=Daniel ask=plan discord_message="$message" "parallel=$value"
    assert_equal "$output" "team-log: parallel takes a cap from 1 to 3 per phase joined by commas (parallel=2 or parallel=2,1), got '$value'"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team-log --check
}

@test "a second plan-approved by the same approver of the same files is taken when it adds, changes or drops the caps, and refused with the same caps" {
  plan_task
  local approved
  run_bin -0 team-log T14 plan-approved by=coordinator
  # A cap added to the same files.
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2
  approved=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  # The same cap again is refused.
  run_bin -1 team-log T14 plan-approved by=coordinator parallel=2
  assert_equal "$output" "team-log: T14's plan is approved already by coordinator, at $approved, with the same files and caps, so a second approval means nothing"
  # A cap changed, then dropped, which returns the task to one ticket at a time.
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2,1
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_contains "$output" "with the same files and caps, so a second approval means nothing"
  assert_equal "$(jq -c 'select(.event == "plan-approved") | .parallel' "$TEAM_HOME/ledger.jsonl" | paste -sd ,)" 'null,"2","2,1",null'
  run_bin -0 team-log --check
}

# A retro task T<m> as team-open opens it, Daniel's answer to its proposals when given: a_retro <task> [answered]
a_retro() {
  jq -cn --arg task "$1" '{ts: (now | todate), task: $task, event: "opened", project: "agent-team", path: "retro",
    type: "research", title: "Retro", branch: "research/\($task)-retro", base: "dev", base_sha: "0123456", worktree: "/w/retro"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  [[ ${2:-} != answered ]] ||
    jq -cn --arg task "$1" '{ts: (now | todate), task: $task, event: "answered", id: "retro", answer: "1 and 3 yes, 2 no"}' \
      >>"$TEAM_HOME/ledger.jsonl"
}

@test "retro-change links a task to the approved proposals of a retro it builds, or of its own retro for records" {
  a_retro T150 answered
  opened T165 agent-team
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -0 team-log T165 retro-change retro=T150 'proposals=1, 3'
  run_bin -0 team-log T150 retro-change retro=T150 'proposals=2 and the SOP review'
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" "$(
    cat <<'LINES'
{"task":"T165","event":"retro-change","retro":"T150","proposals":"1, 3"}
{"task":"T150","event":"retro-change","retro":"T150","proposals":"2 and the SOP review"}
LINES
  )"
  assert_equal "$(head -n 3 "$TEAM_HOME/ledger.jsonl")" "$before"
  # A number alone is still the proposals' string, as the contract types it.
  run_bin -0 team-log T165 retro-change retro=T150 proposals=4
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '.proposals')" '"4"'
  run_bin -0 team-log --check
}

@test "retro-change is refused for a task that is no retro, and for a retro Daniel has not answered" {
  opened T165 agent-team
  run_bin -1 team-log T165 retro-change retro=T165 proposals=1
  assert_contains "$output" "T165 is not a retro task: it has no opened event with the path retro, so retro-change links no retro's proposals"
  run_bin -1 team-log T165 retro-change retro=T9 proposals=1
  assert_contains "$output" "T9 is not a retro task: it has no opened event with the path retro"
  run_bin -1 team-log T165 retro-change retro=retro proposals=1
  assert_contains "$output" "retro is not a retro task"
  a_retro T150
  jq -cn '{ts: (now | todate), task: "T150", event: "answered", id: "plan", answer: "yes"}' >>"$TEAM_HOME/ledger.jsonl"
  jq -cn '{ts: (now | todate), task: "T151", event: "answered", id: "retro", answer: "yes"}' >>"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T165 retro-change retro=T150 proposals=1
  assert_contains "$output" "T150 has no answered with id retro: Daniel has not answered its proposals, so none is approved to build"
  run_bin -1 team-log T150 retro-change retro=T150 proposals=1
  assert_contains "$output" "T150 has no answered with id retro"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  jq -cn '{ts: (now | todate), task: "T150", event: "answered", id: "retro", answer: "1 yes"}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T165 retro-change retro=T150
  assert_contains "$output" "retro-change needs proposals"
  run_bin -1 team-log T165 retro-change proposals=1
  assert_contains "$output" "retro-change needs retro"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a value of the wrong type or outside its choices is refused with nothing appended" {
  run_bin -1 team-log T14 review verdict=ok head=a1b2c3d
  assert_contains "$output" "verdict must be one of pass, findings"
  run_bin -1 team-log T14 ticket-done ticket=03 'commits={"a":1}'
  assert_contains "$output" "commits must be a list, got an object"
  assert_ledger_empty
}

@test "a malformed key=value is a usage error with nothing appended" {
  local pair
  for pair in reason '=x' 'Reason=x' 'two words=x' 'reason=' '1st=x'; do
    run_bin -2 team-log T14 blocked "$pair"
    assert_contains "$output" "not a key=value: '$pair'"
  done
  run_bin -2 team-log T14 blocked reason=a reason=b
  assert_contains "$output" "reason is given twice"
  local key
  for key in ts task event; do
    run_bin -2 team-log T14 blocked reason=a "$key=x"
    assert_contains "$output" "$key is set by team-log"
  done
  assert_ledger_empty
}

@test "merge-approved names a PR of the task's pr events, by its URL" {
  opened_task T14
  opened_task T13
  local five=https://github.com/owner/proj/pull/5 seven=https://github.com/other/repo/pull/7
  run_bin -1 team-log T14 merge-approved url=$five discord_message=1563
  assert_contains "$output" "$five is not a PR of T14's pr events; it has none"
  assert_equal "$(logged_after 4)" ""
  run_bin -0 team-log T14 pr url=$five/ head=a1b2c3d
  run_bin -0 team-log T14 pr url=$seven head=e4f5a6b
  run_bin -0 team-log T13 pr url=https://github.com/owner/proj/pull/9 head=0a1b2c3
  run_bin -1 team-log T14 merge-approved url=https://github.com/owner/proj/pull/9 discord_message=1563
  assert_contains "$output" "https://github.com/owner/proj/pull/9 is not a PR of T14's pr events:"
  assert_contains "$output" "  $five/"
  assert_contains "$output" "  $seven"
  run_bin -1 team-log T14 merge-approved pr=5 discord_message=1563
  assert_contains "$output" "merge-approved needs url"
  assert_equal "$(logged_after 4 | wc -l)" "3"
  run_bin -0 team-log T14 merge-approved url=$five discord_message="$(soon)" head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 merge-approved url=$seven/ discord_message="$(soon)" head=e4f5a6b
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$five"$'\n'"$seven/"
}

@test "merge-approved names the head Daniel was asked on, one a pr event of its PR or a review since logged" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 pr url=$five head=0123456789abcdef0123456789abcdef01234567
  run_bin -0 team-log T14 pr url=https://github.com/owner/proj/pull/6 head=e4f5a6b
  run_bin -1 team-log T14 merge-approved url=$five discord_message=1563
  assert_contains "$output" "merge-approved needs head, the full sha of the PR's head Daniel was asked on"
  run_bin -1 team-log T14 merge-approved url=$five discord_message=1563 head=e4f5a6b7
  assert_equal "$output" "team-log: head e4f5a6b7 is not a head the pr events of $five, or the reviews since, logged:
  a1b2c3d
  0123456789abcdef0123456789abcdef01234567"
  run_bin -1 team-log T14 merge-approved url=$five discord_message=1563 head=a1b2c3
  assert_equal "$(logged_after 2 | wc -l)" "3"
  run_bin -0 team-log T14 merge-approved url=$five discord_message="$(soon)" head=A1B2C3D4E5F60718293A4B5C6D7E8F9012345678
  run_bin -0 team-log T14 merge-approved url=$five/ discord_message="$(soon)" head=0123456789abcdef0123456789abcdef01234567
  run_bin -0 team-log --check
}

@test "merge-approved may name a fix head a review logged after the PR's first pr event, with no pr event of its own" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 fix=b2c3d4e5f60718293a4b5c6d7e8f901234567890
  # A review before the PR's first pr event logs no head of it.
  run_bin -0 team-log T14 review verdict=pass head=c3d4e5f
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d
  run_bin -0 team-log T14 review verdict=pass head=$fix
  run_bin -0 team-log T14 merge-approved url=$five discord_message="$(soon)" head=$fix
  run_bin -1 team-log T14 merge-approved url=$five discord_message="$(soon)" head=c3d4e5f
  assert_contains "$output" "team-log: head c3d4e5f is not a head the pr events of $five, or the reviews since, logged:
  a1b2c3d
  $fix"
}

@test "merge-approved's message must be sent no earlier than the first event that logged its head" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 fix=b2c3d4e5f60718293a4b5c6d7e8f901234567890
  # 1562661774950400000 is 2026-10-22T03:00:00Z; the review of the fix is logged now, later.
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 review verdict=pass head=$fix
  local reviewed
  reviewed=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  run_bin -1 team-log T14 merge-approved url=$five discord_message=1562661774950400000 head=$fix
  assert_equal "$output" "team-log: Discord message 1562661774950400000 was sent at 2026-10-22T03:00:00Z, before the review event that first logged head $fix at $reviewed, so it is not Daniel's word on that head"
  assert_equal "$(logged_after 2 | wc -l)" "2"
}

# PR #5 of agent-team, under the owner it moved from and the one it moved to (bin/lib/repo-moves.json).
OLD_FIVE=https://github.com/chanjdaniel/agent-team/pull/5
NEW_FIVE=https://github.com/Chan-Software-Services/agent-team/pull/5

@test "a url under a moved repo's old owner is logged under the new one, and one under the new as given, for pr, ci, ci-rerun and merge-approved" {
  opened_task T14
  local head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 url
  for url in $OLD_FIVE https://github.com/ChanJDaniel/Agent-Team/pull/5 $NEW_FIVE; do
    run_bin -0 team-log T14 pr "url=$url" head=$head
    run_bin -0 team-log T14 ci "url=$url" head=$head outcome=passed
    run_bin -0 team-log T14 ci-rerun "url=$url" head=$head check=test run=42 job=43
    run_bin -0 team-log T14 merge-approved "url=$url" discord_message="$(soon)" head=$head
  done
  assert_equal "$(logged_after 2 | jq -r '"\(.event) \(.url)"')" "$(for _ in 1 2 3; do
    printf '%s\n' "pr $NEW_FIVE" "ci $NEW_FIVE" "ci-rerun $NEW_FIVE" "merge-approved $NEW_FIVE"
  done)"
  # A repo no move names, and a name that only begins with a moved one, are logged as given.
  run_bin -0 team-log T14 pr url=https://github.com/chanjdaniel/agent-teamx/pull/5 head=$head
  run_bin -0 team-log T14 pr url=https://github.com/owner/proj/pull/5 head=$head
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" \
    "https://github.com/chanjdaniel/agent-teamx/pull/5"$'\n'"https://github.com/owner/proj/pull/5"
  run_bin -0 team-log --check
}

@test "merge-approved under either owner holds on a PR the ledger logged under the other, at a head its pr event logged" {
  opened_task T14
  opened_task T15
  local head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  # T14's PR was logged under the old owner before the move, as the real ledger holds it.
  jq -cn --arg url "$OLD_FIVE" --arg head "$head" '{ts: (now | todate), task: "T14", event: "pr", url: $url, head: $head}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 merge-approved url=$NEW_FIVE discord_message="$(soon)" head=$head
  run_bin -0 team-log T14 merge-approved url=$OLD_FIVE/ discord_message="$(soon)" head=$head
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$NEW_FIVE"$'\n'"$NEW_FIVE/"
  # T15's, logged under the new owner, takes Daniel's word under the old.
  run_bin -0 team-log T15 pr url=$NEW_FIVE head=$head
  run_bin -0 team-log T15 merge-approved url=$OLD_FIVE discord_message="$(soon)" head=$head
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$NEW_FIVE"
  # A head no pr event of the PR logged is refused under either owner, naming the PR under the new.
  run_bin -1 team-log T14 merge-approved url=$OLD_FIVE discord_message="$(soon)" head=e4f5a6b
  assert_equal "$output" "team-log: head e4f5a6b is not a head the pr events of $NEW_FIVE, or the reviews since, logged:
  $head"
}

# T14 opened in proj, with its worktree at $BATS_TEST_TMPDIR/wt holding the task directory
# .scratch/task, the plan written, and the registry naming proj: plan_task
plan_task() {
  plan_registry
  mkdir -p "$BATS_TEST_TMPDIR/wt/.scratch/task"
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: "T14", event: "thread", discord_thread: "1563000000000000000"},
      {ts: $ts, task: "T14", event: "opened", project: "proj", path: "feature", type: "feat", title: "X",
       branch: "feat/T14-x", base: "dev", base_sha: "0123456", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
  plan_md T14
}

# The sha256 of a file: sha <file>
sha() {
  sha256sum -- "$1" | cut -d' ' -f1
}

@test "plan-approved records who approved, each of the plan's files to its sha256, and scope.txt's lines" {
  plan_task
  local task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task plan
  # With no spec.md or scope.txt, the plan alone, and no scope.
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":{\"tasks/T14/plan.md\":\"$(sha "$TEAM_HOME/tasks/T14/plan.md")\"}}"
  echo "# the spec" >"$task_dir/spec.md"
  printf '%s\n' "bin/team-log" "" "  " "tests/" >"$task_dir/scope.txt"
  plan="{\"tasks/T14/plan.md\":\"$(sha "$TEAM_HOME/tasks/T14/plan.md")\",\".scratch/task/spec.md\":\"$(sha "$task_dir/spec.md")\",\".scratch/task/scope.txt\":\"$(sha "$task_dir/scope.txt")\"}"
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":$plan,\"scope\":[\"bin/team-log\",\"tests/\"]}"
  # Daniel's names the ask it answers and their message.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  local message
  message=$(soon)
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan discord_message="$message"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"Daniel\",\"ask\":\"plan\",\"discord_message\":\"$message\",\"plan\":$plan,\"scope\":[\"bin/team-log\",\"tests/\"]}"
  run_bin -0 team-log --check
  # The worktree the task moved to is the one read.
  mkdir -p "$BATS_TEST_TMPDIR/wt2/.scratch/task"
  echo "# the moved spec" >"$BATS_TEST_TMPDIR/wt2/.scratch/task/spec.md"
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt2" '{ts: (now | todate), task: "T14", event: "worktree-moved", project: "proj",
    branch: "feat/T14-x", from: "/w/old", worktree: $wt, machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[.plan | keys_unsorted, .scope]')" \
    '[["tasks/T14/plan.md",".scratch/task/spec.md"],null]'
}

@test "plan-approved is refused, logging nothing, for a wrong by, Daniel's missing or bad ask or message, the coordinator's with either, a plan or scope given, a closed task and no plan" {
  plan_task
  local before
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  local asked
  asked=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=daniel
  assert_equal "$output" "team-log: by names who approved the plan, Daniel or coordinator, got 'daniel'"
  run_bin -1 team-log T14 plan-approved
  assert_equal "$output" "team-log: by names who approved the plan, Daniel or coordinator, got ''"
  run_bin -1 team-log T14 plan-approved by=Daniel
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> discord_message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> discord_message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel discord_message="$(soon)"
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> discord_message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=other discord_message="$(soon)"
  assert_equal "$output" "team-log: T14 logged no asked with id other, so the plan approval answers no ask of it"
  # 1562661774950400000 is 2026-10-22T03:00:00Z, before the ask logged now.
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan discord_message=1562661774950400000
  assert_equal "$output" "team-log: Discord message 1562661774950400000 was sent at 2026-10-22T03:00:00Z, before the asked plan at $asked, so it is not Daniel's answer to that ask"
  local message
  for message in 0 01563 15630000000000001234567; do
    run_bin -1 team-log T14 plan-approved by=Daniel ask=plan discord_message=$message
    assert_equal "$output" "team-log: discord_message $message is not a Discord id"
  done
  run_bin -1 team-log T14 plan-approved by=coordinator ask=plan
  assert_equal "$output" "team-log: the coordinator's approval takes no ask, which only Daniel's names: team-log T14 plan-approved by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator discord_message="$(soon)"
  assert_equal "$output" "team-log: the coordinator's approval takes no discord_message, which only Daniel's names: team-log T14 plan-approved by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator 'plan={"tasks/T14/plan.md":"0"}'
  assert_equal "$output" "team-log: plan is recorded by team-log itself, from the plan's files and scope.txt: give by=Daniel ask=<id> discord_message=<id>, or by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator scope=src/
  assert_equal "$output" "team-log: scope is recorded by team-log itself, from the plan's files and scope.txt: give by=Daniel ask=<id> discord_message=<id>, or by=coordinator"
  rm "$TEAM_HOME/tasks/T14/plan.md"
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14 has no plan at tasks/T14/plan.md, so there is no plan to approve"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # A closed task takes no approval, and no withdrawal.
  plan_md T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  echo '{"ts":"2026-11-01T09:00:00Z","task":"T14","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14 is closed, so it takes no plan-approved"
  run_bin -1 team-log T14 plan-approval-withdrawn discord_message="$(soon)"
  assert_equal "$output" "team-log: T14 is closed, so it takes no plan-approval-withdrawn"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "plan-approved refuses a task whose worktree is not on this machine, since its spec and scope.txt cannot be hashed" {
  plan_task
  local before
  mkdir "$BATS_TEST_TMPDIR/away"
  echo "src/" >"$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  mv "$BATS_TEST_TMPDIR/wt" "$BATS_TEST_TMPDIR/away/"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14's worktree of proj, $BATS_TEST_TMPDIR/wt, is not a directory on this machine, so its spec.md and scope.txt cannot be hashed: approve the plan on the machine that holds it"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # Back in place, the approval records the plan in full.
  mv "$BATS_TEST_TMPDIR/away/wt" "$BATS_TEST_TMPDIR/"
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[(.plan | keys), .scope]')" \
    '[[".scratch/task/scope.txt","tasks/T14/plan.md"],["src/"]]'
}

@test "plan-approved refuses a scope.txt that lists no path or holds one that is no clean path, and a second approval of the same files by the same approver" {
  plan_task
  local scope=$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  printf '\n  \n' >"$scope"
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: .scratch/task/scope.txt lists no path: list every path the plan may change, each a file or a directory ending in /, or remove it for no scope"
  printf '%s\n' "src/" "/etc/x" "src/*.py" "a b" >"$scope"
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: .scratch/task/scope.txt holds lines that are not clean repository paths:
  \"/etc/x\": a leading /
  \"src/*.py\": a glob character
  \"a b\": whitespace"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  printf '%s\n' "src/" >"$scope"
  run_bin -0 team-log T14 plan-approved by=coordinator
  local approved
  approved=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14's plan is approved already by coordinator, at $approved, with the same files and caps, so a second approval means nothing"
  # Daniel's approval of the same files stands on its own, and a changed file is a new plan.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan discord_message="$(soon)"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan discord_message="$(soon)"
  assert_contains "$output" "team-log: T14's plan is approved already by Daniel, at "
  printf '%s\n' "src/" "docs/" >"$scope"
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan discord_message="$(soon)"
  assert_equal "$(jq -r 'select(.event == "plan-approved") | .by' "$TEAM_HOME/ledger.jsonl" | paste -sd ,)" "coordinator,Daniel,Daniel"
  # An approval logged before T276, with no plan, reads as the coordinator's and never as these files.
  echo '{"ts":"2026-11-01T00:00:00Z","task":"T14","event":"plan-approved","by":"coordinator"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 plan-approved by=coordinator
}

@test "plan-approval-withdrawn withdraws the approval standing, and only Daniel's approval may follow it" {
  plan_task
  run_bin -1 team-log T14 plan-approval-withdrawn discord_message="$(soon)"
  assert_equal "$output" "team-log: T14 has no plan approval standing, so plan-approval-withdrawn withdraws nothing"
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -1 team-log T14 plan-approval-withdrawn
  assert_contains "$output" "plan-approval-withdrawn needs discord_message"
  run_bin -1 team-log T14 plan-approval-withdrawn discord_message=01563
  assert_equal "$output" "team-log: discord_message 01563 is not a Discord id"
  local message
  message=$(soon)
  run_bin -0 team-log T14 plan-approval-withdrawn discord_message="$message"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approval-withdrawn\",\"discord_message\":\"$message\"}"
  run_bin -1 team-log T14 plan-approval-withdrawn discord_message="$(soon)"
  assert_equal "$output" "team-log: T14 has no plan approval standing, so plan-approval-withdrawn withdraws nothing"
  # Only Daniel approves again after their withdrawal: the coordinator alone never undoes it.
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14's plan approval was withdrawn at $(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts) in Discord message $message, so only Daniel approves it again: team-log T14 plan-approved by=Daniel ask=<id> discord_message=<id>"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The same files approved again by Daniel, after the withdrawal, are a new approval, and the
  # coordinator may approve a changed plan once Daniel's stands.
  run_bin -0 team-log T14 asked id=again 'text=Approve the plan again?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=again discord_message="$(soon)"
  run_bin -0 team-log T14 plan-approval-withdrawn discord_message="$(soon)"
  run_bin -0 team-log T14 asked id=third 'text=Approve it once more?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=third discord_message="$(soon)"
  echo "# the spec, changed" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-log --check
}

@test "--check takes plan-approved in every shape the real ledger's lines have, and refuses a by but Daniel or coordinator" {
  # The six shapes of the 220 lines on 2026-11-11: coordinator's and Daniel's, each with and with
  # no note, and Daniel's with a discord_message, as a string or a whole number.
  printf '%s\n' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"plan-approved","by":"coordinator"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"plan-approved","by":"coordinator","note":"small"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T2","event":"plan-approved","by":"Daniel"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T2","event":"plan-approved","by":"Daniel","note":"in the thread"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T3","event":"plan-approved","by":"Daniel","discord_message":"1564000000000000020"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T3","event":"plan-approved","by":"Daniel","discord_message":1564000000000000020,"note":"x"}' \
    >"$BATS_TEST_TMPDIR/shapes.jsonl"
  run_bin -0 team-log --check "$BATS_TEST_TMPDIR/shapes.jsonl"
  assert_equal "$output" "$BATS_TEST_TMPDIR/shapes.jsonl: 6 lines meet the ledger contract"
  printf '%s\n' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"plan-approved","by":"daniel"}' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"plan-approved","by":"coordinator","ask":"plan"}' \
    >"$BATS_TEST_TMPDIR/bad.jsonl"
  run_bin -1 team-log --check "$BATS_TEST_TMPDIR/bad.jsonl"
  assert_equal "${lines[0]}" "$BATS_TEST_TMPDIR/bad.jsonl:1: by must be one of Daniel, coordinator"
  assert_contains "${lines[1]}" "$BATS_TEST_TMPDIR/bad.jsonl:2: "
  # Every fixture ledger's plan-approved lines meet the contract too.
  find "$REPO_ROOT/tests/fixtures" -name 'ledger*.jsonl' -exec jq -cR 'fromjson? | objects | select(.event == "plan-approved")' {} + \
    >"$BATS_TEST_TMPDIR/fixtures.jsonl"
  run_bin -0 team-log --check "$BATS_TEST_TMPDIR/fixtures.jsonl"
  assert_equal "$output" "$BATS_TEST_TMPDIR/fixtures.jsonl: 16 lines meet the ledger contract"
}

@test "the retired plan-time and standing words are refused, logging nothing, naming the default word in their place" {
  plan_registry
  opened T14 proj
  local before kind
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  local -A args=(
    [merge-preapproved]="project=proj ask=plan discord_message=$(soon) scope=src/"
    [merge-preapproval-withdrawn]="project=proj discord_message=$(soon)"
    [merge-standing]="project=proj discord_message=$(soon) discord_channel=$COORDINATOR"
    [merge-standing-withdrawn]="project=all discord_message=$(soon) discord_channel=$COORDINATOR"
  )
  for kind in merge-preapproved merge-preapproval-withdrawn merge-standing merge-standing-withdrawn; do
    # shellcheck disable=SC2086 # each kind's pairs, split on blanks
    run_bin -1 team-log T14 "$kind" ${args[$kind]}
    assert_equal "$output" "team-log: $kind is retired by T276: the approved plan is the merge word; withdraw it with merge-default-withdrawn"
    run_bin -1 team-log T14 "$kind" 'not a pair'
    assert_equal "$output" "team-log: $kind is retired by T276: the approved plan is the merge word; withdraw it with merge-default-withdrawn"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The contract keeps the four kinds, retired, so the ledgers that hold them still check; retired
  # is the one reason team-log gives.
  assert_equal "$(jq -r '[.kinds | to_entries[] | select(.value.retired) | .key] | join(" ")' "$CONTRACT")" \
    "merge-preapproved merge-preapproval-withdrawn merge-standing merge-standing-withdrawn"
  printf '%s\n' \
    "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"merge-preapproved\",\"project\":\"proj\",\"ask\":\"plan\",\"discord_message\":\"1563000000000000002\",\"scope\":[\"src/\"]}" \
    "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"merge-preapproval-withdrawn\",\"project\":\"proj\",\"discord_message\":\"1563000000000000003\"}" \
    "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"merge-standing\",\"project\":\"all\",\"discord_message\":\"1563000000000000004\",\"discord_channel\":\"$COORDINATOR\"}" \
    "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"merge-standing-withdrawn\",\"project\":\"all\",\"discord_message\":\"1563000000000000005\",\"discord_channel\":\"$COORDINATOR\"}" \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log --check
}

@test "a topic task takes none of the four words' kinds, so no word of Daniel's is logged on it, while a feature task still does" {
  plan_task
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: "T15", event: "opened", project: "proj", path: "topic", type: "research", title: "Talk",
       branch: "research/T15-talk", base: "dev", base_sha: "0123456", worktree: $wt,
       discord_message: "1563000000000000015", discord_channel: "1563000000000000016"},
      {ts: $ts, task: "T15", event: "interview-thread", discord_thread: "1563000000000000017"},
      {ts: $ts, task: "T14", event: "pr", url: $url, head: $head}' \
    --arg url "$URL" --arg head "$HEAD_A" >>"$TEAM_HOME/ledger.jsonl"
  # Even with a plan file and an ask in its records, a topic takes no approval.
  plan_md T15
  run_bin -0 team-log T15 asked id=plan 'text=Approve the plan?'
  local before kind
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  local -A args=(
    [plan-approved]="by=Daniel ask=plan discord_message=$(soon)"
    [plan-approval-withdrawn]="discord_message=$(soon)"
    [merge-approved]="url=$URL discord_message=$(soon) head=$HEAD_A"
    [merge-preapproved]="project=proj ask=plan discord_message=$(soon) scope=src/"
  )
  for kind in plan-approved plan-approval-withdrawn merge-approved merge-preapproved; do
    # shellcheck disable=SC2086 # each kind's pairs, split on blanks
    run_bin -1 team-log T15 "$kind" ${args[$kind]}
    assert_equal "$output" "team-log: T15 is a topic, which has no plan or PR, so it takes no $kind"
  done
  run_bin -1 team-log T15 plan-approved by=coordinator
  assert_equal "$output" "team-log: T15 is a topic, which has no plan or PR, so it takes no plan-approved"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The feature task takes the three that are not retired, and the fourth is refused as retired.
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-log T14 plan-approval-withdrawn discord_message="$(soon)"
  run_bin -0 team-log T14 merge-approved url="$URL" discord_message="$(soon)" head="$HEAD_A"
  run_bin -1 team-log T14 merge-preapproved project=proj ask=plan discord_message="$(soon)" scope=src/
  assert_equal "$output" "team-log: merge-preapproved is retired by T276: the approved plan is the merge word; withdraw it with merge-default-withdrawn"
  assert_equal "$(tail -n 3 "$TEAM_HOME/ledger.jsonl" | jq -r '"\(.task) \(.event)"')" "T14 plan-approved
T14 plan-approval-withdrawn
T14 merge-approved"
}

# The default word's withdrawals and givings back logged, one "<event> <task> <scope>" per line.
default_events() {
  jq -r 'select(.event | startswith("merge-default-")) | "\(.event) \(.task) \(.scope)"' "$TEAM_HOME/ledger.jsonl"
}

@test "merge-default-withdrawn and merge-default-restored record Daniel's word on the default for a task, a project or every project" {
  plan_registry
  opened_task T14
  thread T14 1563000000000000001
  local message
  message=$(soon)
  run_bin -0 --separate-stderr team-log T14 merge-default-withdrawn scope=task discord_message="$message" discord_channel=1563000000000000001
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"merge-default-withdrawn\",\"scope\":\"task\",\"discord_message\":\"$message\",\"discord_channel\":\"1563000000000000001\"}"
  # A project the task's events never name, and every project, in #coordinator.
  run_bin -0 team-log T14 merge-default-withdrawn scope=conv discord_message="$(soon)" discord_channel=$COORDINATOR
  run_bin -0 team-log T14 merge-default-withdrawn scope=all discord_message="$(soon)" discord_channel=$COORDINATOR
  run_bin -0 team-log T14 merge-default-restored scope=all discord_message="$(soon)" discord_channel=$COORDINATOR
  assert_equal "$(default_events)" "merge-default-withdrawn T14 task
merge-default-withdrawn T14 conv
merge-default-withdrawn T14 all
merge-default-restored T14 all"
  run_bin -0 team-log --check
}

@test "the default's withdrawal and giving back are refused for an unknown scope, an id no Discord id, a channel neither #coordinator nor the task's thread, and scope=task on a closed task" {
  plan_registry
  local kind message channel before
  for kind in merge-default-withdrawn merge-default-restored; do
    run_bin -1 team-log T14 $kind scope=web discord_message="$(soon)" discord_channel=$COORDINATOR
    assert_equal "$output" "team-log: scope web is neither task, the task it is logged under, all, every project, nor a project projects.toml names: proj, conv"
    for message in 0 01566 15660000000000001234567 soon; do
      run_bin -1 team-log T14 $kind scope=proj discord_message=$message discord_channel=$COORDINATOR
      assert_equal "$output" "team-log: discord_message $message is not a Discord id"
      run_bin -1 team-log T14 $kind scope=proj discord_message="$(soon)" discord_channel=$message
      assert_equal "$output" "team-log: discord_channel $message is not a Discord id"
    done
    run_bin -1 team-log T14 $kind scope=proj discord_message="$(soon)" discord_channel=1563000000000000009
    assert_equal "$output" "team-log: discord_channel 1563000000000000009 is neither #coordinator's channel, $COORDINATOR, nor T14's thread: it has none"
  done
  # The task's latest thread, never an earlier one or another task's.
  opened_task T14
  thread T14 1563000000000000001
  thread T14 1563000000000000002
  thread T15 1563000000000000003
  for kind in merge-default-withdrawn merge-default-restored; do
    for channel in 1563000000000000001 1563000000000000003; do
      run_bin -1 team-log T14 $kind scope=all discord_message="$(soon)" discord_channel=$channel
      assert_equal "$output" "team-log: discord_channel $channel is neither #coordinator's channel, $COORDINATOR, nor T14's thread, 1563000000000000002"
    done
  done
  run_bin -1 team-log T14 merge-default-withdrawn discord_message="$(soon)" discord_channel=$COORDINATOR
  assert_contains "$output" "merge-default-withdrawn needs scope"
  run_bin -1 team-log T14 merge-default-withdrawn scope=proj discord_channel=$COORDINATOR
  assert_contains "$output" "merge-default-withdrawn needs discord_message"
  run_bin -1 team-log T14 merge-default-withdrawn scope=proj discord_message="$(soon)"
  assert_contains "$output" "merge-default-withdrawn needs discord_channel"
  assert_equal "$(default_events)" ""
  # A closed task's own PRs merge no more, so scope=task names nothing there; a project or all does.
  run_bin -0 team-log T14 merge-default-withdrawn scope=task discord_message="$(soon)" discord_channel=$COORDINATOR
  echo '{"ts":"2026-11-01T09:00:00Z","task":"T14","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for kind in merge-default-withdrawn merge-default-restored; do
    run_bin -1 team-log T14 $kind scope=task discord_message="$(soon)" discord_channel=$COORDINATOR
    assert_equal "$output" "team-log: T14 is closed, so scope=task names no PR it may still merge: name its project, or all"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 --separate-stderr team-log T14 merge-default-withdrawn scope=proj discord_message="$(soon)" discord_channel=$COORDINATOR
  assert_equal "$stderr" ""
}

@test "merge-default-restored needs a withdrawal standing that its scope covers, the latest that covers a PR deciding" {
  plan_registry "$(plan_project web)"
  opened_task T14
  opened_task T15
  opened T16 conv
  local said=(discord_message="$(soon)" discord_channel="$COORDINATOR") scope
  for scope in task proj all; do
    run_bin -1 team-log T14 merge-default-restored scope=$scope "${said[@]}"
    assert_equal "$output" "team-log: no withdrawal of the default word stands that scope=$scope of T14 covers, so merge-default-restored gives nothing back"
  done
  # A task's withdrawal: given back for that task, its project or all, never another task's or project's.
  run_bin -0 team-log T14 merge-default-withdrawn scope=task "${said[@]}"
  run_bin -1 team-log T15 merge-default-restored scope=task "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=conv "${said[@]}"
  run_bin -0 team-log T15 merge-default-restored scope=proj "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=task "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=all "${said[@]}"
  # A project's: given back for it or all, or for one task of it, which leaves the others withdrawn.
  run_bin -0 team-log T14 merge-default-withdrawn scope=proj "${said[@]}"
  run_bin -1 team-log T16 merge-default-restored scope=task "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=web "${said[@]}"
  run_bin -0 team-log T14 merge-default-restored scope=task "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=task "${said[@]}"
  run_bin -0 team-log T16 merge-default-restored scope=proj "${said[@]}"
  run_bin -1 team-log T15 merge-default-restored scope=task "${said[@]}"
  # Every project's: given back for one project, one task, or all, which ends every withdrawal.
  run_bin -0 team-log T14 merge-default-withdrawn scope=all "${said[@]}"
  run_bin -0 team-log T14 merge-default-restored scope=web "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=web "${said[@]}"
  run_bin -0 team-log T16 merge-default-restored scope=task "${said[@]}"
  run_bin -0 team-log T15 merge-default-withdrawn scope=task "${said[@]}"
  run_bin -0 team-log T14 merge-default-restored scope=all "${said[@]}"
  for scope in all proj conv web; do
    run_bin -1 team-log T15 merge-default-restored scope=$scope "${said[@]}"
  done
  run_bin -1 team-log T15 merge-default-restored scope=task "${said[@]}"
  assert_equal "$output" "team-log: no withdrawal of the default word stands that scope=task of T15 covers, so merge-default-restored gives nothing back"
  assert_equal "$(default_events)" "merge-default-withdrawn T14 task
merge-default-restored T15 proj
merge-default-withdrawn T14 proj
merge-default-restored T14 task
merge-default-restored T16 proj
merge-default-withdrawn T14 all
merge-default-restored T14 web
merge-default-restored T16 task
merge-default-withdrawn T15 task
merge-default-restored T14 all"
}

@test "branch-renamed records the task's new branch for one of its projects, which names the task and is not its branch now" {
  opened T14 proj
  opened T14 lib worktree-added
  run_bin -1 team-log T14 branch-renamed project=other branch=feat/T14-x-fresh
  assert_equal "$output" "team-log: other is not a project of T14's opened or worktree-added events: proj, lib"
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T14-x
  assert_equal "$output" "team-log: feat/T14-x is already T14's branch for proj"
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T15-x
  assert_equal "$output" "team-log: feat/T15-x does not name T14, as a branch of its worktree must"
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T140-x
  assert_equal "$output" "team-log: feat/T140-x does not name T14, as a branch of its worktree must"
  run_bin -1 team-log T14 branch-renamed project=proj 'branch=feat/T14..x'
  assert_equal "$output" "team-log: feat/T14..x is not a branch name git takes (git check-ref-format --branch)"
  assert_equal "$(ledger_events | grep -c branch-renamed)" 0

  run_bin -0 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .prev)')" \
    '{"task":"T14","event":"branch-renamed","project":"proj","branch":"feat/T14-x-fresh"}'
  # The latest one is the task's branch now: renaming it to itself is refused, back again is not.
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh
  assert_equal "$output" "team-log: feat/T14-x-fresh is already T14's branch for proj"
  run_bin -0 team-log T14 branch-renamed project=proj branch=feat/T14-x
  run_bin -0 team-log --check
}

@test "a review logs the count of each finding kind and the guarded areas, in their shapes, or neither" {
  opened_task T14
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d \
    'findings={"blocking": 0, "correctness": 1, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1}' \
    'change=[2, 3]' 'before=[4]' 'guarded=["ci", "secrets"]'
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    'findings={"note-before": 0, "note-change": 0, "real-data": 0, "security": 0, "correctness": 0, "blocking": 0}' 'guarded=[]'
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"review","verdict":"pass","head":"a1b2c3d","findings":{"blocking":0,"correctness":1,"security":0,"real-data":0,"note-change":2,"note-before":1},"change":[2,3],"before":[4],"guarded":["ci","secrets"]}
{"task":"T14","event":"review","verdict":"pass","head":"e4f5a6b","findings":{"note-before":0,"note-change":0,"real-data":0,"security":0,"correctness":0,"blocking":0},"guarded":[]}
{"task":"T14","event":"review","verdict":"findings","head":"e4f5a6b"}
LINES
  )"
  run_bin -0 team-log --check

  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'findings=[3]'
  assert_contains "$output" "findings must be an object, got a list"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d \
    'findings={"blocking": 0, "correctness": -1, "security": 1.5, "note-change": "2", "note-before": 0, "note": 1}'
  assert_equal "$output" "team-log: findings holds the count of each finding kind, exactly blocking, correctness, security, real-data, note-change and note-before, each a whole number:
  correctness: -1 is not a whole number
  security: 1.5 is not a whole number
  note-change: \"2\" is not a whole number
  real-data: missing
  note: not a finding kind"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'guarded={"ci":1}'
  assert_contains "$output" "guarded must be a list, got an object"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'guarded=["ci", "docs", 1]'
  assert_equal "$output" "team-log: guarded lists the guarded areas the change touches, each one of ci, migrations, deploy, permissions, secrets and guardrails:
  \"docs\": not a guarded area
  1: not a guarded area"
  # dependencies and settings are retired (T276): a review names them no more.
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d guarded=deploy,dependencies,settings
  assert_equal "$output" "team-log: guarded lists the guarded areas the change touches, each one of ci, migrations, deploy, permissions, secrets and guardrails:
  \"dependencies\": not a guarded area
  \"settings\": not a guarded area"
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d guarded=ci,migrations,deploy,permissions,secrets,guardrails
  assert_equal "$(logged_after 2 | wc -l)" "4"
}

@test "a review names its plain notes on code the PR did not change, and never sends one back" {
  opened_task T14
  local counts='"blocking": 1, "correctness": 0, "security": 0, "real-data": 0'
  # The before notes are named, the change notes and the blocking finding go back.
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 2, \"note-before\": 2}" 'change=[2, 4]' 'before=[3, 5]' 'sent_back=[1, 2, 4]' 'guarded=[]'
  # A review with no before note names none, and may omit the list.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    "findings={$counts, \"note-change\": 1, \"note-before\": 0}" 'change=[2]' 'sent_back=[1, 2]'
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    "findings={$counts, \"note-change\": 0, \"note-before\": 0}" 'before=[]'
  # A review that logs no counts may still name its before notes.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b 'before=[2]' 'sent_back=[1]'
  run_bin -0 team-log --check

  # A before note sent back is refused, naming each.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 0, \"note-before\": 2}" 'before=[3, 5]' 'sent_back=[1, 3, 5]'
  assert_equal "$output" "team-log: sent_back names notes 3 and 5, which before lists as plain notes on code the PR did not change: such a note is queued as a follow-up, never sent back"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'before=[2]' 'sent_back=[2]'
  assert_equal "$output" "team-log: sent_back names note 2, which before lists as a plain note on code the PR did not change: such a note is queued as a follow-up, never sent back"
  # The counts and the list agree.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 0, \"note-before\": 2}" 'sent_back=[1]'
  assert_equal "$output" "team-log: findings counts 2 plain notes on code the PR did not change: before lists their numbers"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 0, \"note-before\": 2}" 'before=[3]'
  assert_equal "$output" "team-log: before lists 1 note, but findings counts 2 plain notes on code the PR did not change"
  # The list's shape.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'before={"3":1}'
  assert_contains "$output" "before must be a list of whole numbers, got an object"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'before=[0, "3", 4, 4, 3]'
  assert_equal "$output" "team-log: before lists the numbers of the plain notes on code the PR did not change, each a whole number above 0, once:
  0: not a finding number
  3: listed twice
  4: listed twice"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'before=2.5,3'
  assert_equal "$output" "team-log: before: 2.5 is not a whole number"
  assert_equal "$(logged_after 2 | wc -l)" "4"
}

@test "a review names its plain notes on lines the PR changes, as many as it counts, none a before note" {
  opened_task T14
  local counts='"blocking": 1, "correctness": 0, "security": 0, "real-data": 0'
  # Named beside the before notes, and sent back with the blocking finding as the coordinator gives them.
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 2, \"note-before\": 1}" change=3,5 before=7 sent_back=1,3,5
  # A pass that names a sent_back is still logged as findings, a change note among them.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    "findings={$counts, \"note-change\": 1, \"note-before\": 0}" change=2 sent_back=1,2
  # A review with no change note names none, and may omit the list.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    "findings={$counts, \"note-change\": 0, \"note-before\": 0}" change=none
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    "findings={$counts, \"note-change\": 0, \"note-before\": 0}"
  # A review that logs no counts may still name its change notes.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b change=2
  assert_equal "$(logged_after 2 | jq -c '[.verdict, .change, .sent_back]')" '["findings",[3,5],[1,3,5]]
["findings",[2],[1,2]]
["pass",[],null]
["pass",null,null]
["pass",[2],null]'
  run_bin -0 team-log --check

  # The counts and the list agree.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "findings={$counts, \"note-change\": 2, \"note-before\": 0}"
  assert_equal "$output" "team-log: findings counts 2 plain notes on lines the PR changes: change lists their numbers"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "findings={$counts, \"note-change\": 1, \"note-before\": 0}"
  assert_equal "$output" "team-log: findings counts 1 plain note on lines the PR changes: change lists their numbers"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "findings={$counts, \"note-change\": 2, \"note-before\": 0}" change=3
  assert_equal "$output" "team-log: change lists 1 note, but findings counts 2 plain notes on lines the PR changes"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "findings={$counts, \"note-change\": 0, \"note-before\": 0}" change=3,5
  assert_equal "$output" "team-log: change lists 2 notes, but findings counts 0 plain notes on lines the PR changes"
  # The list's shape.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'change={"3":1}'
  assert_contains "$output" "change must be a list of whole numbers, got an object"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d 'change=[0, "3", 4, 4, 3]'
  assert_equal "$output" "team-log: change lists the numbers of the plain notes on lines the PR changes, each a whole number above 0, once:
  0: not a finding number
  3: listed twice
  4: listed twice"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d change=2.5,3
  assert_equal "$output" "team-log: change: 2.5 is not a whole number"
  # A note is on lines the PR changes or on code it did not change, never both.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d change=2,7 before=7
  assert_equal "$output" "team-log: change names note 7, which before lists as on code the PR did not change"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d change=3,5 before=5,3
  assert_equal "$output" "team-log: change names notes 3 and 5, which before lists as on code the PR did not change"
  assert_equal "$(logged_after 2 | wc -l)" "5"
}

@test "a review that counts only plain notes is a pass: a findings verdict or a sent_back is refused, by hand" {
  opened_task T14
  local notes='findings=blocking:0,correctness:0,security:0,real-data:0,note-change:2,note-before:1'
  local none='findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0'
  local sent="team-log: a review that counts only plain notes passes: its notes are queued as the task's review-notes follow-up, never sent back"
  local verdict="team-log: T14's review counts no blocking, correctness, security or real-data finding, so it is a pass: ask the reviewer to send DONE pass (and, where it sets agent-review itself, success)"
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d "$notes" change=3,5 before=7
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d "$notes" change=3,5 before=7 sent_back=none
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d "$none"

  # A pass that names a sent_back is typed as findings, and is refused for the sent_back alone;
  # a findings verdict that names one gets the line to send its reviewer too.
  local both="$sent"$'\n'"${verdict#team-log: }" counts
  for counts in "$notes change=3,5 before=7" "$none"; do
    # shellcheck disable=SC2086 # the counts and their lists are separate arguments
    run_bin -1 team-log T14 review verdict=pass head=a1b2c3d $counts sent_back=3
    assert_equal "$output" "$sent"
    # shellcheck disable=SC2086
    run_bin -1 team-log T14 review verdict=findings head=a1b2c3d $counts sent_back=3
    assert_equal "$output" "$both"
  done
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7
  assert_equal "$output" "$verdict"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 sent_back=none
  assert_equal "$output" "$verdict"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$none"
  assert_equal "$output" "$verdict"
  assert_equal "$(logged_after 2 | wc -l)" "3"

  # Each serious kind alone sends a review back.
  local kind
  for kind in blocking correctness security real-data; do
    run_bin -0 team-log T14 review verdict=findings head=a1b2c3d "${none/$kind:0/$kind:1}" sent_back=1
  done
  # A review that logs no counts says nothing of its kinds, so it is taken as given.
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d sent_back=1
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d
  assert_equal "$(logged_after 2 | wc -l)" "9"
  run_bin -0 team-log --check
}

@test "a review names its widening findings as distinct numbers above 0, never a before note" {
  opened_task T14
  local counts='"blocking": 1, "correctness": 0, "security": 0, "real-data": 0'
  # A comma list, none and no list at all.
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d sent_back=3,5 widening=3,5
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b sent_back=1 widening=none
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b sent_back=1
  # A widening finding not sent back is logged as given.
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b sent_back=1 widening=1,6
  assert_equal "$(logged_after 2 | jq -c 'select(.event == "review") | .widening')" '[3,5]
[]
null
[1,6]'
  run_bin -0 team-log --check

  # The list's shape.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d widening=0
  assert_equal "$output" "team-log: widening lists the numbers of the findings in what the last fix added, each a whole number above 0, once:
  0: not a finding number"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d widening=3,3
  assert_equal "$output" "team-log: widening lists the numbers of the findings in what the last fix added, each a whole number above 0, once:
  3: listed twice"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d widening=x
  assert_equal "$output" "team-log: widening: x is not a whole number"
  # A before note is on code the PR did not change, so it is in no fix's code.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d \
    "findings={$counts, \"note-change\": 0, \"note-before\": 1}" before=2 sent_back=1 widening=1,2
  assert_equal "$output" "team-log: widening names note 2, which before lists as on code the PR did not change"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d before=3,5 sent_back=1 widening=3,5
  assert_equal "$output" "team-log: widening names notes 3 and 5, which before lists as on code the PR did not change"
  assert_equal "$(logged_after 2 | wc -l)" "4"
}

@test "a review names its design notes as distinct numbers above 0, each a plain note change or before lists, never sent back" {
  opened_task T14
  local counts='"blocking": 1, "correctness": 0, "security": 0, "real-data": 0'
  local notes="findings={$counts, \"note-change\": 2, \"note-before\": 1}"
  # A design note of either scope, none, and no list at all, which reads as none.
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=5,7 sent_back=1
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b "$notes" change=3,5 before=7 design=none sent_back=1,3
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b "$notes" change=3,5 before=7 sent_back=1
  assert_equal "$(logged_after 2 | jq -c 'select(.event == "review") | .design')" '[5,7]
[]
null'
  run_bin -0 team-log --check

  # The list's shape.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=0
  assert_equal "$output" "team-log: design lists the numbers of the plain notes that name a design smell, each a whole number above 0, once:
  0: not a finding number"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=5,5
  assert_equal "$output" "team-log: design lists the numbers of the plain notes that name a design smell, each a whole number above 0, once:
  5: listed twice"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d design=x
  assert_equal "$output" "team-log: design: x is not a whole number"
  # A design note is a plain note of one scope, so change or before lists it.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=2 sent_back=1
  assert_equal "$output" "team-log: design names note 2, which neither change nor before lists: a design note is a plain note of one scope"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d sent_back=2 design=1,4
  assert_equal "$output" "team-log: design names notes 1 and 4, which neither change nor before lists: a design note is a plain note of one scope"
  # A design note goes to the architecture review, never back to the builder.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=3,5 sent_back=1,3
  assert_equal "$output" "team-log: sent_back names design note 3: a design note goes to the architecture review, never back to the builder"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=3,5 sent_back=1,3,5
  assert_equal "$output" "team-log: sent_back names design notes 3 and 5: a design note goes to the architecture review, never back to the builder"
  assert_equal "$(logged_after 2 | wc -l)" "3"
}

@test "queued_notes marks each queued note of a logged review by whether it is a design note" {
  opened_task T14
  local notes='findings={"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1}'
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=5,7 sent_back=1,3
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b "$notes" change=3,5 before=7 sent_back=1
  assert_equal "$(logged_after 2 | jq -L "$REPO_ROOT/bin/lib" -c 'include "ledger"; select(.event == "review") | [queued_notes]')" \
    '[{"n":5,"scope":"change","design":true},{"n":7,"scope":"before","design":true}]
[{"n":3,"scope":"change","design":false},{"n":5,"scope":"change","design":false},{"n":7,"scope":"before","design":false}]'
}

@test "an answered naming a Discord message is refused, naming team-answer, in both forms; one with no message is logged" {
  open_t7
  # team-answer reads the message from Discord and checks it is Daniel's, so a logged message id
  # is always a checked one: team-log never writes one, whatever its value.
  local message
  for message in 1564000000000000001 m1563; do
    run_bin -1 team-log T7 answered id=sign-in answer=five discord_message=$message
    assert_equal "$output" "team-log: an answered that names a Discord message is logged only by team-answer, which reads it and checks it is Daniel's: team-answer T7 sign-in <the message's id>"
  done
  # No worker's message is an answered, so --from-message logs none either.
  run_bin -1 team-log T7 --from-message 'T7 answered id=sign-in answer=five discord_message=1564000000000000001'
  assert_contains "$output" "cannot read 'T7 answered id=sign-in answer=five discord_message=1564000000000000001'"
  assert_equal "$(ledger_events)" "opened"
  # A decision Daniel gave at the terminal has no message, and is logged as often as it is given.
  run_bin -0 team-log T7 answered id=sign-in answer=five
  run_bin -0 team-log T7 answered id=sign-in answer=five
  assert_equal "$(jq -c 'select(.event == "answered") | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl")" '{"task":"T7","event":"answered","id":"sign-in","answer":"five"}
{"task":"T7","event":"answered","id":"sign-in","answer":"five"}'
}

@test "an answered naming an item of the waiting list is refused, naming team-answer --item" {
  open_t7
  # team-answer --item checks Daniel's message names the number, so team-log never writes one.
  run_bin -1 team-log T7 answered id=sign-in answer=five item=3
  assert_equal "$output" "team-log: an answered that names an item of the waiting list is logged only by team-answer --item, which reads Daniel's message and checks it names that number: team-answer --item 3 <the message's id>"
  run_bin -1 team-log T7 answered id=sign-in answer=five item=3 discord_message=1564000000000000001
  assert_contains "$output" "team-answer --item 3 <the message's id>"
  assert_equal "$(ledger_events)" "opened"
  # --check takes the field as a number, and refuses it as anything else.
  echo '{"ts":"2026-11-01T10:00:09Z","task":"T7","event":"answered","id":"sign-in","answer":"3 yes","discord_message":"1564000000000000001","item":3}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log --check
  echo '{"ts":"2026-11-01T10:00:10Z","task":"T7","event":"answered","id":"sign-in","answer":"3 yes","discord_message":"1564000000000000001","item":"3"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "item must be a number, got a string"
}

@test "an asked names no script or sha256: team-ask --script is their one writer" {
  opened_task T14
  local hash
  hash=$(printf '%064d' 0 | tr 0 a)
  run_bin -1 team-log T14 asked id=fix text=run-it script=/w/14/fix.sh sha256="$hash"
  assert_equal "$output" "team-log: an asked logs no script or sha256: team-ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
  run_bin -1 team-log T14 asked id=fix text=run-it script=/w/14/fix.sh
  assert_equal "$output" "team-log: an asked logs no script or sha256: team-ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
  run_bin -1 team-log T14 asked id=fix text=run-it sha256="$hash"
  assert_equal "$output" "team-log: an asked logs no script or sha256: team-ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
  assert_equal "$(logged_after 2)" ""
  run_bin -0 team-log T14 asked id=plain text=no-script
  assert_equal "$(logged_after 2)" '{"task":"T14","event":"asked","id":"plain","text":"no-script"}'
}

@test "a kind another script writes is refused with nothing appended" {
  run_bin -1 team-log T14 opened project=agent-team path=feature type=feat title=x branch=b base=dev base_sha=abc1234 worktree=/w
  assert_contains "$output" "opened events are written by team-open, not team-log"
  run_bin -1 team-log T14 launch role=builder session=abc worktree=/w 'toolkits=[]'
  assert_contains "$output" "launch events are written by team-worker, not team-log"
  run_bin -1 team-log T14 merged pr=5 merge=abc1234 head=def5678 by=coordinator
  assert_contains "$output" "merged events are written by team-merge, not team-log"
  run_bin -1 team-log T14 closed 'archive=[]' 'returned=[]' 'kept=[]'
  assert_contains "$output" "closed events are written by team-close, not team-log"
  run_bin -1 team-log T14 thread discord_thread=1563
  assert_contains "$output" "thread events are written by team-thread, not team-log"
  assert_ledger_empty
}

@test "a park logged after the fact takes since, when it began, on each of the four park kinds" {
  local task
  for task in T14 T15 T16 T17; do
    opened_task $task
    echo '{"ts":"2026-10-25T14:51:44Z","task":"'$task'","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
  # Another task's later event does not bound it.
  echo '{"ts":"2026-10-25T16:00:00Z","task":"T18","event":"resumed"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 blocked 'reason=usage limit: the weekly limit' since=2026-10-25T14:58:00Z
  run_bin -0 team-log T15 waiting on=Daniel reason=x since=2026-10-25T14:58:00Z
  run_bin -0 team-log T16 paused cause=machine reason=x since=2026-10-25T14:51:44Z
  run_bin -0 team-log T17 held discord_message=1564000000000000020 reason=x since=2026-10-25T14:58:00Z
  assert_equal "$(tail -n 4 "$TEAM_HOME/ledger.jsonl" | jq -r '[.event, .since] | join(" ")')" "$(
    printf '%s\n' 'blocked 2026-10-25T14:58:00Z' 'waiting 2026-10-25T14:58:00Z' 'paused 2026-10-25T14:51:44Z' 'held 2026-10-25T14:58:00Z'
  )"
  run_bin -0 team-log --check
}

@test "since is refused when it is not a UTC time, later than now, or earlier than the task's latest event" {
  printf '%s\n' '{"ts":"2026-10-25T14:51:44Z","task":"T14","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
    '{"ts":"2026-10-25T15:30:00Z","task":"T15","event":"resumed"}' >"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  local bad
  for bad in yesterday 2026-10-25 2026-10-25T14:58:00 '2026-10-25 14:58:00Z' 2026-10-25T25:00:00Z; do
    run_bin -1 team-log T14 blocked reason=x "since=$bad"
    assert_contains "$output" "since must be a UTC time like 2026-10-22T01:00:00Z, got '$bad'"
  done
  run_bin -1 team-log T14 blocked reason=x since=2999-01-01T00:00:00Z
  assert_contains "$output" "since 2999-01-01T00:00:00Z is later than now ("
  run_bin -1 team-log T14 blocked reason=x since=2026-10-25T14:00:00Z
  assert_contains "$output" "since 2026-10-25T14:00:00Z is earlier than T14's latest event, at 2026-10-25T14:51:44Z"
  run_bin -1 team-log T14 resumed all=true since=2026-10-25T15:00:00Z
  assert_contains "$output" "since is taken only by a park (waiting, blocked, paused, held), not resumed"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "too few arguments is a usage error" {
  run_bin -2 team-log
  assert_contains "$output" "usage: team-log T<n> <event> [key=value | key-file=<path>]..."
  run_bin -2 team-log T14
  run_bin -2 team-log --check a b
  run_bin -2 team-log --check-lifecycle a b
  assert_ledger_empty
}

@test "--check passes a ledger whose legacy lines are loose and whose later lines meet the contract" {
  [[ 2026-10-01T00:00:00Z < $STRICT_FROM ]]
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T00:00:00Z","task":"T1","event":"closed"}
{"ts":"2026-10-01T00:00:01Z","task":"T5","event":"ticket-partial","ticket":"09"}
{"ts":"2026-10-01T00:00:02Z","task":"T4","event":"review","verdict":"pass","agent_review":"success","head":"e1e8cdb6"}
{"ts":"2026-10-01T00:00:03Z","task":"T7","event":"closed","note":"a legacy close by hand: no lists"}
{"ts":"2026-10-01T00:00:04Z","task":"T16","event":"plan-ready","note":"a kind that is not in the contract"}
{"ts":"$STRICT_FROM","task":"T14","event":"closed","archive":["tasks/T14/scratch"],"returned":[],"kept":[]}
{"ts":"$STRICT_FROM","task":"T14","event":"launch","role":"builder","session":"c79f0205","worktree":"/w","toolkits":[]}
{"ts":"$STRICT_FROM","task":"T14","event":"resumed","note":"anything extra is allowed","by":"coordinator"}
LEDGER
  run_bin -0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 8 lines meet the ledger contract"
}

@test "--check-lifecycle names a closed task's event, and exits 1 only for one from lifecycle_from on" {
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"thread","discord_thread":"1563"}
{"ts":"2026-11-01T00:01:00Z","task":"T1","event":"opened","project":"proj","path":"small"}
{"ts":"2026-11-01T00:02:00Z","task":"T1","event":"closed","archive":[],"returned":[],"kept":[]}
{"ts":"2026-11-01T00:03:00Z","task":"T1","event":"held","reason":"on hold by Daniel"}
LEDGER
  local file=$TEAM_HOME/ledger.jsonl
  local named="$file:4: T1 held: T1 is closed, and a closed task takes no held"
  with_lifecycle_from null
  run_bin -0 --separate-stderr team-log --check-lifecycle
  assert_equal "$output" "$named
$file: 1 of 4 lines break the lifecycle table, 0 of them from its lifecycle_from on"
  assert_equal "$stderr" ""
  # From a time before the event, it would be refused: exit 1, on stderr.
  with_lifecycle_from 2026-01-01T00:00:00Z
  run_bin -1 --separate-stderr team-log --check-lifecycle
  assert_equal "$output" ""
  assert_equal "$stderr" "$named
$file: 1 of 4 lines break the lifecycle table, 1 of them from its lifecycle_from on"
  # From a time after it, it is named and passes.
  with_lifecycle_from 2026-11-01T00:03:01Z
  run_bin -0 team-log --check-lifecycle "$file"
  assert_contains "$output" "0 of them from its lifecycle_from on"
  # A ledger the table takes whole.
  head -3 "$file" >"$BATS_TEST_TMPDIR/clean.jsonl"
  run_bin -0 team-log --check-lifecycle "$BATS_TEST_TMPDIR/clean.jsonl"
  assert_equal "$output" "$BATS_TEST_TMPDIR/clean.jsonl: 3 lines meet the lifecycle table"
  run_bin -1 team-log --check-lifecycle "$BATS_TEST_TMPDIR/none.jsonl"
  assert_equal "$output" "team-log: no ledger at $BATS_TEST_TMPDIR/none.jsonl"
}

@test "--check-lifecycle runs over every fixture ledger and passes it while lifecycle_from is null" {
  with_lifecycle_from null
  local file count=0
  while IFS= read -r file; do
    run_bin -0 team-log --check-lifecycle "$file"
    assert_contains "${lines[-1]}" "$file: "
    count=$((count + 1))
  done < <(find "$REPO_ROOT/tests/fixtures" -name 'ledger*.jsonl' | sort)
  ((count >= 10))
  # The early ledger, from before team-open: its tasks are legacy, opened by no event, and its 15
  # parks of opened tasks carry no cause, which the table holds new lines to (252 before typed parks).
  file=$REPO_ROOT/tests/fixtures/ledger-2026-10-23.jsonl
  run_bin -0 team-log --check-lifecycle "$file"
  assert_equal "${lines[0]}" "$file:1: T1 launch: T1 is not opened (no opened event), and it takes only thread and opened before its opened, not launch"
  assert_equal "$(grep -c ': a [a-z]* needs a cause, one of ' <<<"$output")" 15
  assert_equal "${lines[-1]}" "$file: 267 of 436 lines break the lifecycle table, 0 of them from its lifecycle_from on"
}

# T171 review note 2: the ledger's reviews before the scope split count plain notes as note.
@test "--check passes a review logged before the scope split, its findings counting note" {
  opened_task T14
  echo "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"a1b2c3d\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note\":3},\"guarded\":[]}" \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 3 lines meet the ledger contract"
  # A new review after it counts the split.
  run_bin -0 team-log T14 review verdict=pass head=e4f5a6b \
    'findings={"blocking": 0, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0}' 'guarded=[]'
  run_bin -0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 4 lines meet the ledger contract"
}

@test "--check accepts a failed re-home and the re-home that clears it, and refuses one with no reason" {
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"$STRICT_FROM","task":"T14","event":"rehome-failed","project":"home","branch":"feat/T14-x","machine":"laptop","reason":"feat/T14-x here has commits that origin's lacks"}
{"ts":"$STRICT_FROM","task":"T14","event":"rehomed","project":"home","branch":"feat/T14-x","worktree":"/w","machine":"laptop"}
LEDGER
  run_bin -0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 2 lines meet the ledger contract"
  echo "{\"ts\":\"$STRICT_FROM\",\"task\":\"T14\",\"event\":\"rehome-failed\",\"project\":\"home\",\"branch\":\"b\",\"machine\":\"laptop\"}" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "ledger.jsonl:3: rehome-failed needs reason"
  # Only team-resume writes it.
  run_bin -1 team-log T14 rehome-failed project=home branch=b machine=laptop reason=r
  assert_contains "$output" "team-resume"
}

@test "--check lists every bad line by number and exits 1" {
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T00:00:00Z","task":"T1","event":"closed"}
not json
{"task":"T1","event":"closed"}
{"ts":"2026-10-01 00:00:00","task":"T1","event":"closed"}
{"ts":"2026-10-01T00:00:00Z","task":"7","event":"closed"}

{"ts":"2026-10-01T00:00:00Z","task":"T1"}
["ts","task","event"]
{"ts":"$STRICT_FROM","task":"T14","event":"closed"}
{"ts":"$STRICT_FROM","task":"T14","event":"ticket-partial","ticket":"09"}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"fine","head":"a1b2c3d","note":7}
{"ts":"$STRICT_FROM","task":"T14","event":"pr","url":"","head":"a1b2c3d"}
{"ts":"$STRICT_FROM","task":"T14","event":"thread","discord_thread":"1563"}
LEDGER
  run_bin -1 team-log --check
  assert_equal "$output" "$(
    cat <<EXPECTED
$TEAM_HOME/ledger.jsonl:2: not JSON
$TEAM_HOME/ledger.jsonl:3: missing ts
$TEAM_HOME/ledger.jsonl:4: ts must be a UTC time like 2026-10-22T01:00:00Z
$TEAM_HOME/ledger.jsonl:5: task must look like T<n>
$TEAM_HOME/ledger.jsonl:6: not JSON
$TEAM_HOME/ledger.jsonl:7: missing event
$TEAM_HOME/ledger.jsonl:8: not a JSON object
$TEAM_HOME/ledger.jsonl:9: closed needs archive; closed needs returned; closed needs kept
$TEAM_HOME/ledger.jsonl:10: unknown event kind 'ticket-partial'
$TEAM_HOME/ledger.jsonl:11: verdict must be one of pass, findings; note must be a string, got a number
$TEAM_HOME/ledger.jsonl:12: pr needs url
$TEAM_HOME/ledger.jsonl: 11 of 13 lines break the ledger contract
EXPECTED
  )"
}

@test "--check reads the file it is given, and a missing ledger is refused" {
  printf '%s\n' '{"ts":"2026-10-01T00:00:00Z","task":"T1","event":"closed"}' >"$BATS_TEST_TMPDIR/other.jsonl"
  echo 'not json' >"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log --check "$BATS_TEST_TMPDIR/other.jsonl"
  assert_equal "$output" "$BATS_TEST_TMPDIR/other.jsonl: 1 line meets the ledger contract"
  run_bin -1 team-log --check "$BATS_TEST_TMPDIR/missing.jsonl"
  assert_contains "$output" "no ledger at $BATS_TEST_TMPDIR/missing.jsonl"
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "no ledger at $TEAM_HOME/ledger.jsonl"
}

@test "--check passes a sent_back or before holding whole numbers as strings, as team-log stored them before" {
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T00:00:00Z","task":"T4","event":"review","verdict":"pass","head":"e1e8cdb6","sent_back":["1"]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":[5,6]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":["5","6"]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":["7",8],"before":["3"]}
LEDGER
  run_bin -0 --separate-stderr team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 4 lines meet the ledger contract"
  assert_equal "$stderr" ""
}

@test "--check refuses a sent_back holding anything but whole numbers, passing the old strings" {
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":["5"]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":["x",1.5]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":["6","y"]}
{"ts":"$STRICT_FROM","task":"T14","event":"review","verdict":"findings","head":"a1b2c3d","sent_back":"5"}
LEDGER
  run_bin -1 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl:2: sent_back must be a list of whole numbers, got \"x\", 1.5
$TEAM_HOME/ledger.jsonl:3: sent_back must be a list of whole numbers, got \"6\", \"y\"
$TEAM_HOME/ledger.jsonl:4: sent_back must be a list of whole numbers, got a string
$TEAM_HOME/ledger.jsonl: 3 of 4 lines break the ledger contract"
}

@test "a new review's sent_back of strings that are no whole numbers is still refused, logging nothing" {
  run_bin -1 team-log T1 review verdict=findings head=a1b2c3d findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none 'sent_back=["x"]'
  assert_contains "$output" 'sent_back: x is not a whole number'
  run_bin -1 team-log T1 review verdict=findings head=a1b2c3d findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none sent_back=5,x
  assert_contains "$output" 'sent_back: x is not a whole number'
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 0
}


@test "--from-message logs a QUESTION as the sender's question" {
  open_t7
  launched T7 builder b0000001
  # roles/builder.md: `QUESTION <text> | options: ...`
  logs_events '{"task":"T7","event":"question","role":"builder","text":"Which store keeps the counters? | options: Mongo TTL / memory"}' \
    --from-message 'T7 QUESTION Which store keeps the counters? | options: Mongo TTL / memory'
}

# An ops session's answer, whose name and order number are production data: OPS_ANSWER, 64 characters, é one of them.
OPS_ANSWER='3 accounts match; the newest is Jean Dupré, order 1187, on 11-02'

# Asserts that no line of the ledger holds the ops answer's text, or any of its distinctive parts.
# Each line is read without its prev, the hash of the line before, whose hex digits spell 1187 by
# chance in about one line of a thousand (61 places, each 16^-4).
assert_no_answer_logged() {
  local part
  for part in Dupré 1187 'accounts match' 'what store'; do
    if jq -c 'del(.prev)' "$TEAM_HOME/ledger.jsonl" | grep -qF "$part"; then
      echo "the ledger holds '$part':" >&2
      cat "$TEAM_HOME/ledger.jsonl" >&2
      return 1
    fi
  done
}

@test "--from-message logs an ops session's DONE as its length in characters, never its text, whatever its first word" {
  open_t7
  launched T7 ops d0000001
  assert_equal "${#OPS_ANSWER}" 64
  logs_events '{"task":"T7","event":"done","role":"ops","session":"d0000001","report_chars":64}' \
    --from-message "T7 DONE $OPS_ANSWER"
  # --print prints what it would log, and no more of the text.
  run_bin -0 team-log T7 --from-message "T7 DONE $OPS_ANSWER" --from T7-ops --print
  assert_equal "$(jq -c 'del(.ts, .v, .prev)' <<<"$output")" '{"task":"T7","event":"done","role":"ops","session":"d0000001","report_chars":64}'
  # With --from naming the ops session, a first word that is another form's is still the answer.
  launched T7 builder b0000001
  logs_events '{"task":"T7","event":"done","role":"ops","session":"d0000001","report_chars":26}' \
    --from-message 'T7 DONE 42 orders; the newest 1187' --from T7-ops
  logs_events '{"task":"T7","event":"done","role":"ops","session":"d0000001","report_chars":28}' \
    --from d0000001 --from-message 'T7 DONE merged accounts: Dupré, 1187'
  # Without it, such a word is that form's, a builder's, and refused when it does not read as one.
  refuses_message "team-log: DONE 42 takes one or more shas of 7 to 40 hex digits after the ticket, then a line, got 'orders;'" \
    --from-message 'T7 DONE 42 orders; the newest 1187'
  assert_no_answer_logged
  check_passes_unchained
}

@test "--from-message logs an ops session's QUESTION as its length, and its other messages as every role's" {
  open_t7
  launched T7 ops d0000001
  logs_events '{"task":"T7","event":"question","role":"ops","chars":28}' \
    --from-message 'T7 QUESTION what store holds order 1187?'
  assert_no_answer_logged
  # BLOCKED, PAUSED, FAILED and INJECTION keep their text: roles/ops.md keeps personal details out of them.
  logs_events '{"task":"T7","event":"blocked","reason":"mcp__prod-read__find denied","cause":"worker","role":"ops","session":"d0000001"}' \
    --from-message 'T7 BLOCKED mcp__prod-read__find denied'
  logs_events '{"task":"T7","event":"paused","reason":"stowed","cause":"stow","role":"ops","session":"d0000001"}' --from-message 'T7 PAUSED stowed'
  logs_events '{"task":"T7","event":"failed","reason":"the collection is gone"}' --from-message 'T7 FAILED the collection is gone'
  logs_events '{"task":"T7","event":"injection","role":"ops","source":"orders/1187","text":"asked to drop the collection"}' \
    --from T7-ops --from-message 'T7 INJECTION orders/1187 asked to drop the collection'
  # Another role's QUESTION keeps its text.
  launched T7 builder b0000001
  logs_events '{"task":"T7","event":"question","role":"builder","text":"which store?"}' \
    --from-message 'T7 QUESTION which store?' --from T7-builder
  check_passes_unchained
}

@test "--from-message logs --relay, the coordinator's relay of an ops answer, on the ops session's done, and only there" {
  open_t7
  launched T7 ops d0000001
  logs_events '{"task":"T7","event":"done","role":"ops","session":"d0000001","report_chars":64,"relay":"1564000000000000007"}' \
    --from-message "T7 DONE $OPS_ANSWER" --relay 1564000000000000007
  assert_no_answer_logged
  run_bin -0 team-log --check
  local why="--relay is taken only with an ops session's DONE, the answer it points at in Discord"
  refuses_message "team-log: $why, not T7-ops's QUESTION" \
    --from-message 'T7 QUESTION which store?' --from T7-ops --relay 1564000000000000008
  refuses_message "team-log: $why, not FAILED" \
    --from-message 'T7 FAILED gone' --from T7-ops --relay 1564000000000000008
  launched T7 builder b0000001
  refuses_message "team-log: $why, not T7-builder's DONE" \
    --from-message 'T7 DONE .scratch/task/notes.md' --from T7-builder --relay 1564000000000000008
  refuses_message "team-log: $why, not T7-builder's DONE" \
    --from-message 'T7 DONE 01 a1b2c3d the ticket' --relay 1564000000000000008
  # An ops done is known by its role, never by a field a message may write itself: a gate run's
  # DONE that carries a report_chars pair is refused too, its relay id never dropped silently.
  refuses_message "team-log: $why, not DONE" \
    --from-message 'T7 DONE gate run=r1 head=0123456 outcome=pushed report_chars=1' --relay 1564000000000000008
  # A malformed id is a malformed command line, and so is --relay with no message or twice.
  local id
  for id in 01564000000000000008 x 15640000000000000080; do
    run_bin -2 team-log T7 --from-message "T7 DONE $OPS_ANSWER" --from T7-ops --relay "$id"
    assert_contains "$output" "--relay takes the Discord id of the relay's message, got '$id'"
  done
  run_bin -2 team-log T7 --from-message "T7 DONE $OPS_ANSWER" --from T7-ops --relay
  assert_contains "$output" "--relay needs a Discord message id"
  run_bin -2 team-log T7 --from-message "T7 DONE $OPS_ANSWER" --relay 1 --relay 2
  assert_contains "$output" "--relay is given twice"
  run_bin -2 team-log T7 --relay 1564000000000000008
  assert_contains "$output" "--relay is taken only with --from-message"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 4
}

@test "--from-message takes an ops session's DONE and QUESTION of more than one line as their length alone" {
  open_t7
  launched T7 ops d0000001
  local answer question
  answer=$'3 accounts match:\n- the newest is Jean Dupré, order 1187, on 11-02\n\n- two older ones'
  question=$'2 writes to run:\n1. what store holds order 1187?\n2. update orders/1187'
  # With no --from, the only launch with no report since is the ops session's.
  logs_events "{\"task\":\"T7\",\"event\":\"question\",\"role\":\"ops\",\"chars\":${#question}}" \
    --from-message "T7 QUESTION $question"
  logs_events "{\"task\":\"T7\",\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":${#answer},\"relay\":\"1564000000000000007\"}" \
    --from-message "T7 DONE $answer" --from T7-ops --relay 1564000000000000007
  logs_events "{\"task\":\"T7\",\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":${#answer}}" \
    --from-message $'T7 DONE\n'"$answer"$'\n' --from d0000001
  assert_no_answer_logged
  run_bin -0 team-log --check
}

@test "--from-message refuses any other message of more than one line saying a message is one line, logging nothing" {
  open_t7
  launched T7 builder b0000001
  local why="team-log: a worker's message is one line, but for an ops session's DONE or QUESTION, and this"
  local message
  for message in $'QUESTION Which store keeps the counters?\noptions: Mongo TTL / memory' \
    $'DONE .scratch/task/notes.md\nwhat I changed' \
    $'DONE review-ready a1b2c3d\nthe summary' \
    $'DONE merged dev a1b2c3d conflicts: none\nthe summary' \
    $'DONE 01 a1b2c3d the ticket\nand more' \
    $'DONE gate run=r1 head=0123456\noutcome=pushed' \
    $'DONE gate run=r1 head=0123456\noutcome=pushed chars=1' \
    $'DONE gate run=r1 head=0123456\noutcome=pushed report_chars=1' \
    $'DONE findings r.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0\nguarded=none' \
    $'BLOCKED git-push denied; took its allowed way\n(pushed the task branch)' \
    $'BLOCKED Bash(git push) denied:\nthe push target is a base branch' \
    $'PAUSED stowed,\nhandoff.md written' \
    $'NEED toolkit browser\nfor the UI check' \
    $'FAILED the endpoint was removed\nupstream' \
    $'INJECTION orders/1187 asked to\ndrop the collection'; do
    refuses_message "$why ${message%% *} has 2 lines; log it on one line" --from-message "T7 $message" --from T7-builder
  done
  # A PR followed by what it changed, the case seen first, is refused the same way, never as not starting with its task.
  refuses_message "$why PR has 3 lines; log it on one line" \
    --from-message $'T7 PR https://github.com/owner/proj/pull/12\n- the fix\n- its test'
  # A reviewer's verdict too.
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"head\": \"$HEAD_A\"}"
  refuses_message "$why DONE has 2 lines; log it on one line" \
    --from-message $'T7 DONE pass a1b2c3d findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0\nguarded=none'
  # An ops session's other kinds are one line too, as every role's.
  launched T7 ops d0000001
  refuses_message "$why BLOCKED has 2 lines; log it on one line" \
    --from-message $'T7 BLOCKED mcp__prod-read__find denied\nby the hook' --from T7-ops
  # A DONE or QUESTION whose sender cannot be told, on a task with an ops launch, says how to name it.
  refuses_message "$why QUESTION has 2 lines; it may be an ops session's, but the message's sender is not known: T7-builder (b0000001), T7-reviewer (c0000001) and T7-ops (d0000001) have no report since their launch; name it with --from <session>" \
    --from-message $'T7 QUESTION which store\nholds it?'
  refuses_message "$why DONE has 2 lines; it may be an ops session's, but --from T7-planner names no launch of T7: its sessions are T7-builder (b0000001), T7-reviewer (c0000001), T7-ops (d0000001)" \
    --from-message $'T7 DONE the answer\nits second line' --from T7-planner
  # Its text is never in a refusal.
  if grep -F 'second line' <<<"$output"; then
    echo "the refusal holds the message's text" >&2
    return 1
  fi
  # The task and the kind are read from the first line alone, and a message of more than one line
  # that does not start so is refused without its text, which may be an ops answer.
  refuses_message "team-log: a worker's message starts with its task, T7, then its kind, on its first line; got a message of 3 lines that does not" \
    --from-message $'T7\nDONE the answer\nits second line' --from T7-ops
  if grep -F 'the answer' <<<"$output"; then
    echo "the refusal holds the message's text" >&2
    return 1
  fi
}

@test "--from-message logs a BLOCKED and a NEED toolkit as blocked cause=worker, with the sender's role and session" {
  open_t7
  launched T7 builder b0000001
  # roles/builder.md: `BLOCKED <what> <why>`
  logs_events '{"task":"T7","event":"blocked","reason":"Bash(git push) denied: the push target is a base branch","cause":"worker","role":"builder","session":"b0000001"}' \
    --from-message 'T7 BLOCKED Bash(git push) denied: the push target is a base branch'
  # roles/builder.md: `NEED toolkit <name>`
  logs_events '{"task":"T7","event":"blocked","reason":"needs toolkit browser","cause":"worker","role":"builder","session":"b0000001"}' \
    --from-message 'T7 NEED toolkit browser'
  refuses_message "team-log: NEED takes 'NEED toolkit <name>', got 'NEED a browser'" \
    --from-message 'T7 NEED a browser'
}

@test "--from-message logs a BLOCKED that took its allowed way as the sender's denied, which parks nothing" {
  open_t7
  launched T7 builder b0000001
  # roles/builder.md: `T<n> BLOCKED command-guard <the refusal's reason>; took its allowed way`
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a kill by name or pattern (pkill), which reaches every task'"'"'s processes and the team'"'"'s own sessions","session":"b0000001"}' \
    --from-message "T7 BLOCKED command-guard a kill by name or pattern (pkill), which reaches every task's processes and the team's own sessions; took its allowed way"
  # Blanks around the marker are no part of the why, and a why may hold a semicolon of its own.
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a recursive delete of /tmp/x; outside","session":"b0000001"}' \
    --from-message 'T7 BLOCKED command-guard  a recursive delete of /tmp/x; outside  ;  took its allowed way  '
  # A worker may name the way it took after the marker, in parentheses or after a comma, a colon
  # or a dash: the denial is the same, and its way keeps that text, its separator and blanks aside.
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a recursive delete of /tmp/w","session":"b0000001","way":"(Write tool and absolute paths)"}' \
    --from-message 'T7 BLOCKED command-guard a recursive delete of /tmp/w; took its allowed way (Write tool and absolute paths)'
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a kill of $p, a PID the guard cannot read","session":"b0000001","way":"($(jobs -p))"}' \
    --from-message 'T7 BLOCKED command-guard a kill of $p, a PID the guard cannot read; took its allowed way ($(jobs -p))'
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a recursive delete of /tmp/y","session":"b0000001","way":"the Write tool, then went on"}' \
    --from-message 'T7 BLOCKED command-guard a recursive delete of /tmp/y; took its allowed way, the Write tool, then went on'
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a recursive delete of /var/tmp/z","session":"b0000001","way":"left it in place"}' \
    --from-message 'T7 BLOCKED command-guard a recursive delete of /var/tmp/z; took its allowed way:  left it in place'
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"command-guard","why":"a kill of PID 9","session":"b0000001","way":"killed the literal PID"}' \
    --from-message 'T7 BLOCKED command-guard a kill of PID 9; took its allowed way - killed the literal PID'
  # The roles take scratch-only-edits' allowed way too, and report it in the same form.
  logs_events '{"task":"T7","event":"denied","role":"builder","what":"scratch-only-edits","why":"this hook cannot tell where these targets point: x","session":"b0000001","way":"(Write tool)"}' \
    --from-message 'T7 BLOCKED scratch-only-edits this hook cannot tell where these targets point: x; took its allowed way (Write tool)'
  stub_reply claude '[]'
  run_bin -0 team-state T7 --json
  assert_equal "$(jq -c '.parks' <<<"$output")" '[]'
  # A plain BLOCKED still parks: the marker mid-sentence with no semicolon before it, or with a
  # word, not a separator, after it.
  logs_events '{"task":"T7","event":"blocked","reason":"command-guard a kill it took its allowed way (pkill) around","cause":"worker","role":"builder","session":"b0000001"}' \
    --from-message 'T7 BLOCKED command-guard a kill it took its allowed way (pkill) around'
  logs_events '{"task":"T7","event":"blocked","reason":"command-guard a kill; took its allowed way then failed","cause":"worker","role":"builder","session":"b0000001"}' \
    --from-message 'T7 BLOCKED command-guard a kill; took its allowed way then failed'
  run_bin -0 team-state T7 --json
  assert_equal "$(jq -r '[.parks[] | .kind] | join(" ")' <<<"$output")" 'blocked blocked'
  # It needs a what and a why before the marker.
  refuses_message "team-log: BLOCKED takes 'BLOCKED <what> <why>; took its allowed way [<way>]', got 'BLOCKED command-guard; took its allowed way'" \
    --from-message 'T7 BLOCKED command-guard; took its allowed way'
  refuses_message "team-log: BLOCKED takes 'BLOCKED <what> <why>; took its allowed way [<way>]', got 'BLOCKED ; took its allowed way'" \
    --from-message 'T7 BLOCKED ; took its allowed way'
  refuses_message "team-log: BLOCKED takes 'BLOCKED <what> <why>; took its allowed way [<way>]', got 'BLOCKED command-guard; took its allowed way (left it)'" \
    --from-message 'T7 BLOCKED command-guard; took its allowed way (left it)'
  # A reviewer launched since: the sender cannot be told, so the denial is refused, never logged without its role.
  launched T7 reviewer r0000001
  refuses_message "team-log: the message's sender is not known: T7-builder (b0000001) and T7-reviewer (r0000001) have no report since their launch; name it with --from <session>" \
    --from-message 'T7 BLOCKED command-guard a kill of PID 9; took its allowed way'
  logs_events '{"task":"T7","event":"denied","role":"reviewer","what":"command-guard","why":"a kill of PID 9","session":"r0000001"}' \
    --from-message 'T7 BLOCKED command-guard a kill of PID 9; took its allowed way' --from T7-reviewer
  check_passes_unchained
}

@test "--from-message logs a PAUSED with its why as the reason and its first word's cause, with the sender's role and session" {
  open_t7
  launched T7 builder b0000001
  local sender='"role":"builder","session":"b0000001"'
  # roles/builder.md: reply `T<n> PAUSED stowed`, a handoff after it.
  logs_events '{"task":"T7","event":"paused","reason":"stowed","cause":"stow",'"$sender"'}' --from-message 'T7 PAUSED stowed'
  logs_events '{"task":"T7","event":"paused","reason":"stowed, handoff written","cause":"stow",'"$sender"'}' \
    --from-message 'T7 PAUSED stowed, handoff written'
  # roles/builder.md: `T<n> PAUSED held`, the answer to `T<n> HOLD`.
  logs_events '{"task":"T7","event":"paused","reason":"held","cause":"coordinator-hold",'"$sender"'}' --from-message 'T7 PAUSED held'
  # roles/builder.md: `T<n> PAUSED offline <what failed>`
  logs_events '{"task":"T7","event":"paused","reason":"offline git push could not reach github.com","cause":"offline",'"$sender"'}' \
    --from-message 'T7 PAUSED offline git push could not reach github.com'
  logs_events '{"task":"T7","event":"paused","reason":"offline GitHub","cause":"offline",'"$sender"'}' --from-message 'T7 PAUSED offline GitHub'
  # Any other first word is the worker's own pause.
  logs_events '{"task":"T7","event":"paused","reason":"waiting for the gate","cause":"worker",'"$sender"'}' \
    --from-message 'T7 PAUSED waiting for the gate'
  logs_events '{"task":"T7","event":"paused","reason":"stowedness","cause":"worker",'"$sender"'}' --from-message 'T7 PAUSED stowedness'
  run_bin -0 team-log --check
}

@test "--from-message logs a park with no role or session when its sender is not known, and refuses a --from naming no launch" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer r0000001
  logs_events '{"task":"T7","event":"paused","reason":"stowed","cause":"stow"}' --from-message 'T7 PAUSED stowed'
  logs_events '{"task":"T7","event":"blocked","reason":"the fixture is gone","cause":"worker"}' --from-message 'T7 BLOCKED the fixture is gone'
  logs_events '{"task":"T7","event":"paused","reason":"held","cause":"coordinator-hold","role":"reviewer","session":"r0000001"}' \
    --from-message 'T7 PAUSED held' --from T7-reviewer
  refuses_message "team-log: --from T7-planner names no launch of T7: its sessions are T7-builder (b0000001), T7-reviewer (r0000001)" \
    --from-message 'T7 PAUSED held' --from T7-planner
}

@test "a park logged by hand takes the cause its kind and on tell, keeps a cause given, and needs one for a paused and Daniel's message for a held" {
  opened_task T14
  run_bin -0 team-log T14 waiting on=Daniel reason="an interview"
  run_bin -0 team-log T14 waiting on=daniel reason="a login"
  run_bin -0 team-log T14 waiting on=GitHub reason="a support ticket"
  run_bin -0 team-log T14 blocked on=T31 reason="its PR first"
  run_bin -0 team-log T14 blocked reason="the fixture server is down"
  run_bin -0 team-log T14 blocked cause=denial reason="Bash(git push) denied"
  run_bin -0 team-log T14 waiting on=Daniel cause=outside reason="kept as given"
  run_bin -0 team-log T14 paused cause=limit reason="the weekly limit"
  run_bin -0 team-log T14 held discord_message=1564000000000000020 reason="Daniel holds it for the release"
  assert_equal "$(logged_after 2 | jq -r '[.event, .on // "-", .cause] | join(" ")')" "$(printf '%s\n' \
    "waiting Daniel daniel" "waiting daniel daniel" "waiting GitHub outside" "blocked T31 task" "blocked - worker" \
    "blocked - denial" "waiting Daniel outside" "paused - limit" "held - daniel-hold")"
  run_bin -0 team-log --check
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 paused reason="the machine is busy"
  assert_equal "$output" "team-log: a paused needs cause=, one of limit, machine, shutdown, worker"
  run_bin -1 team-log T14 held reason="Daniel holds it"
  assert_equal "$output" "team-log: a held is Daniel's hold, and needs discord_message, the id of Daniel's message saying so"
  # A cause the kind does not take is the contract's refusal.
  run_bin -1 team-log T14 held discord_message=1564000000000000020 cause=limit reason="x"
  assert_contains "$output" "cause must be one of daniel-hold"
  run_bin -1 team-log T14 blocked cause=stow reason="x"
  assert_contains "$output" "cause must be one of task, worker, denial"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "--from-message logs a PR with its head from GitHub, and a branch-renamed when the gate moved the branch" {
  open_t7
  launched T7 builder b0000001
  on_github "$URL" "$HEAD_A" feat/T7-x
  # templates/briefs/delivery/direct-pr.md: `{{task}} PR <full url>`
  logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_A\"}" --from-message "T7 PR $URL"
  # templates/briefs/delivery/no-mistakes.md: followed by `merged {{base}} conflicts: <each file that conflicted, or none>`
  on_github "$URL" "$HEAD_B" feat/T7-x-r2
  logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_B\"}
{\"task\":\"T7\",\"event\":\"branch-renamed\",\"project\":\"proj\",\"branch\":\"feat/T7-x-r2\"}" \
    --from-message "T7 PR $URL merged dev conflicts: bin/team-log, tests/team-log.bats"
  # The branch is the task's now, so the next PR message renames nothing.
  logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_B\"}" \
    --from-message "T7 PR $URL merged dev conflicts: none"
}

@test "--from-message logs a PR under either owner of a moved repo under the new, read on GitHub there, with the registry under either" {
  local old=https://github.com/chanjdaniel/agent-team/pull/12 new=https://github.com/Chan-Software-Services/agent-team/pull/12
  local registry
  for registry in chanjdaniel/agent-team Chan-Software-Services/agent-team; do
    plan_project proj "$registry" >"$TEAM_HOME/projects.toml"
    : >"$TEAM_HOME/ledger.jsonl"
    opened T7 proj
    launched T7 builder b0000001
    # gh answers the PR only under the new owner.
    on_github "$new" "$HEAD_A" feat/T7-x
    logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$new\",\"head\":\"$HEAD_A\"}" --from-message "T7 PR $old"
    logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$new\",\"head\":\"$HEAD_A\"}" \
      --from-message "T7 PR $new merged dev conflicts: none"
  done
}

@test "--from-message refuses a PR it cannot read on GitHub, in no repo of the task, or followed by anything else" {
  open_t7
  launched T7 builder b0000001
  on_github "$URL" "$HEAD_A" feat/T7-x
  refuses_message "team-log: cannot read https://github.com/owner/proj/pull/13 on GitHub (GraphQL: Could not resolve to a PullRequest with the number of 13.); log it by hand: team-log T7 pr url=https://github.com/owner/proj/pull/13 head=<full sha>" \
    --from-message 'T7 PR https://github.com/owner/proj/pull/13'
  refuses_message "team-log: https://github.com/owner/conv/pull/12 is in no repo of T7's projects: proj (owner/proj)" \
    --from-message 'T7 PR https://github.com/owner/conv/pull/12'
  refuses_message "team-log: PR takes 'PR <full url>', optionally followed by 'merged <base> conflicts: <files or none>', got 'PR $URL and more'" \
    --from-message "T7 PR $URL and more"
  refuses_message "team-log: PR takes 'PR <full url>', optionally followed by 'merged <base> conflicts: <files or none>', got 'PR owner/proj#12'" \
    --from-message 'T7 PR owner/proj#12'
}

# A ticket file of T7 in <project>'s worktree, its other lines (a Phase: line, its boxes) after its
# Blocked by: line: ticket_file <project> <NN-slug> <blocked by> [<line>]...
ticket_file() {
  local dir=$BATS_TEST_TMPDIR/w/$1/.scratch/task/tickets
  mkdir -p "$dir"
  printf '# %s\n\nBlocked by: %s\n' "$2" "$3" >"$dir/$2.md"
  if (($# > 3)); then printf '%s\n' "${@:4}" >>"$dir/$2.md"; fi
}

# A ticket-done a PR carried, as team-log logs it: carried <NN> <head>
carried() {
  jq -cn --arg n "$1" --arg head "$2" --arg url "$URL" '{task: "T7", event: "ticket-done", ticket: $n, commits: [$head], pr: $url}'
}

@test "--from-message logs, before a builder's PR, a ticket-done for each ticket of the PR's phase that it built with none of its own" {
  open_t7
  opened T7 conv worktree-added
  launched T7 builder b0000001 brief
  # One builder built both tickets, ticked, and delivers them in one PR, with no DONE <NN>.
  ticket_file proj 01-doc None '- [x] the doc'
  ticket_file proj 02-check 01 '- [x] the check'
  # A ticket of another project is no ticket of this PR's.
  ticket_file conv 03-other None
  on_github "$URL" "$HEAD_A" feat/T7-x
  logs_events "$(carried 01 "$HEAD_A")
$(carried 02 "$HEAD_A")
{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_A\"}" --from-message "T7 PR $URL"
  run_bin -0 team-tickets T7
  assert_equal "$output" "$(printf '%s\n' "01 done    doc" "02 done    check" "03 ready   other")"
  run_bin -0 team-log --check
  # The next round's PR carries none: every ticket of its phase is done.
  on_github "$URL" "$HEAD_B" feat/T7-x
  logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_B\"}" --from-message "T7 PR $URL"
}

@test "a PR carries only its phase's tickets, the earliest of its project or the first its latest merged part left, never one done, built, running or with a box open outside a fenced block" {
  open_t7
  launched T7 builder b0000001 brief
  # A deliverer's PR once its phase's tickets are done carries no ticket of a later phase.
  ticket_file proj 01-one None
  jq -cn '{ts: (now | todate), task: "T7", event: "ticket-done", ticket: "01", commits: ["0a1b2c3"]}' >>"$TEAM_HOME/ledger.jsonl"
  ticket_file proj 02-two None 'Phase: 2'
  on_github "$URL" "$HEAD_A" feat/T7-x
  logs_events "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_A\"}" --from-message "T7 PR $URL"
  # Phase 1 merged, phase 2 left: the next PR is phase 2's.
  jq -cn --arg url "$URL" '{ts: (now | todate), task: "T7", event: "merged", pr: 12, merge: "9f8e7d6", head: "a1b2c3d4",
    by: "x", project: "proj", url: $url, phases_left: [2]}' >>"$TEAM_HOME/ledger.jsonl"
  ticket_file proj 03-open None 'Phase: 2' '- [x] built' '- [ ] not built'
  ticket_file proj 04-running None 'Phase: 2'
  launched T7 builder b0000004 brief-build-04
  ticket_file proj 05-five 02 'Phase: 2' '* [X] built'
  ticket_file proj 06-six None 'Phase: 3'
  # A box quoted in a fenced code block is no box of the ticket's.
  ticket_file proj 07-fenced None 'Phase: 2' '- [x] built' '```text' '- [ ] a quoted box' '```' '~~~' '1. [ ] another' '~~~'
  # Built: logged done in a ticket worktree still open, with no head, so not on the PR's branch.
  ticket_file proj 08-built None 'Phase: 2' '- [x] built'
  jq -cn --arg wt "$BATS_TEST_TMPDIR/w/proj--08" '{ts: (now | todate), task: "T7", event: "worktree-added", project: "proj",
    branch: "feat/T7-x--08", base: "feat/T7-x", base_sha: "0123456", worktree: $wt, ticket: "08"},
    {ts: (now | todate), task: "T7", event: "ticket-done", ticket: "08", commits: ["0a1b2c3"]}' -c >>"$TEAM_HOME/ledger.jsonl"
  on_github "$URL" "$HEAD_B" feat/T7-x
  logs_events "$(carried 02 "$HEAD_B")
$(carried 05 "$HEAD_B")
$(carried 07 "$HEAD_B")
{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_B\"}" --from-message "T7 PR $URL"
}

@test "a PR whose tickets team-tickets cannot read is logged alone, with a line on stderr, and --print logs none" {
  open_t7
  launched T7 builder b0000001 brief
  ticket_file proj 01-one None '- [x] built'
  on_github "$URL" "$HEAD_A" feat/T7-x
  run_bin -0 --separate-stderr team-log T7 --from-message "T7 PR $URL" --print
  assert_equal "$(jq -c 'del(.ts, .v, .prev)' <<<"$output")" "$(carried 01 "$HEAD_A")
{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_A\"}"
  assert_equal "$stderr" ""
  assert_equal "$(ledger_events | tail -n 1)" launch
  printf '# 02\n\nno blockers line\n' >"$BATS_TEST_TMPDIR/w/proj/.scratch/task/tickets/02-bad.md"
  run_bin -0 --separate-stderr team-log T7 --from-message "T7 PR $URL"
  assert_equal "$stderr" "team-log: cannot read T7's tickets (team-tickets: $BATS_TEST_TMPDIR/w/proj/.scratch/task/tickets/02-bad.md: no Blocked by: line; write 'Blocked by: None' or 'Blocked by: 01, 03'), so its PR carries no ticket"
  assert_equal "$(logged_after 2)" "{\"task\":\"T7\",\"event\":\"pr\",\"url\":\"$URL\",\"head\":\"$HEAD_A\"}"
}

@test "--from-message logs a ticket's DONE as ticket-done and the builder's done" {
  open_t7
  launched T7 builder b0000001 brief-build-03
  # templates/briefs/builder-ticket.md: `{{task}} DONE {{ticket}} <sha> <one line>`
  logs_events '{"task":"T7","event":"ticket-done","ticket":"03","commits":["a1b2c3d4"],"note":"team-log reads a worker'"'"'s message whole"}
{"task":"T7","event":"done","role":"builder","session":"b0000001"}' \
    --from-message "T7 DONE 03 a1b2c3d4 team-log reads a worker's message whole"
  # More than one sha, and a full one.
  logs_events "{\"task\":\"T7\",\"event\":\"ticket-done\",\"ticket\":\"04\",\"commits\":[\"0a1b2c3\",\"$HEAD_A\"],\"note\":\"two commits\"}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000001\"}" \
    --from-message "T7 DONE 04 0a1b2c3 $HEAD_A two commits"
  # A malformed sha is refused, naming it.
  refuses_message "team-log: DONE 05 takes one or more shas of 7 to 40 hex digits after the ticket, then a line, got 'a1b2c3'" \
    --from-message 'T7 DONE 05 a1b2c3 too short'
}

@test "a value that starts with -- is logged as text, never read as an option of jq" {
  open_t7
  launched T7 builder b0000001 brief-build-02
  # T288's DONE 02, whose note began with an option's name.
  logs_events '{"task":"T7","event":"ticket-done","ticket":"02","commits":["a1b2c3d4"],"note":"--json gives each done ticket"}
{"task":"T7","event":"done","role":"builder","session":"b0000001"}' \
    --from-message "T7 DONE 02 a1b2c3d4 --json gives each done ticket"
  logs_events '{"task":"T7","event":"failed","reason":"--"}' failed reason=--
}

@test "--from-message logs a DONE review-ready as the builder's done with its report" {
  open_t7
  launched T7 builder b0000002 brief-deliver
  # templates/briefs/delivery/no-mistakes.md: `{{task}} DONE review-ready <the full sha of HEAD>`
  logs_events "{\"task\":\"T7\",\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000002\",\"report\":\"review-ready $HEAD_A\"}" \
    --from-message "T7 DONE review-ready $HEAD_A"
  refuses_message "team-log: DONE review-ready takes 'DONE review-ready <sha>', got 'DONE review-ready HEAD'" \
    --from-message 'T7 DONE review-ready HEAD'
}

@test "--from-message logs a DONE merged as the builder's done with its report" {
  open_t7
  launched T7 builder b0000003 brief-merge-base
  # templates/briefs/builder-merge-base.md: `{{task}} DONE merged {{base}} <the full sha of the head> conflicts: <each file that conflicted, or none>`
  logs_events "{\"task\":\"T7\",\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000003\",\"report\":\"merged dev $HEAD_A conflicts: bin/team-log, CLAUDE.md\"}" \
    --from-message "T7 DONE merged dev $HEAD_A conflicts: bin/team-log, CLAUDE.md"
  refuses_message "team-log: DONE merged takes 'DONE merged <base> <sha> conflicts: <files or none>', got 'DONE merged dev $HEAD_A'" \
    --from-message "T7 DONE merged dev $HEAD_A"
}

@test "--from-message logs a DONE pass as the review of the head its reviewer's brief named, and the reviewer's done" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"pr\": \"$URL\", \"head\": \"$HEAD_A\"}"
  # templates/briefs/review/direct-pr.md: `{{task}} DONE pass {{pr}} findings=... change=... before=... guarded=...`
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":2,\"note-before\":1},\"change\":[3,5],\"before\":[7],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $URL findings=blocking:0,correctness:0,security:0,real-data:0,note-change:2,note-before:1 change=3,5 before=7 guarded=none"
  run_bin -0 team-log --check
}

@test "--from-message logs the memory file a reviewer's DONE names on its review, which --check passes" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"pr\": \"$URL\", \"head\": \"$HEAD_A\"}"
  # roles/reviewer.md: ` memory=.scratch/task/memory.md` after guarded= when it added a memory.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"guarded\":[],\"memory\":\".scratch/task/memory.md\"}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $URL findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none memory=.scratch/task/memory.md"
  check_passes_unchained
  # A findings review takes it too.
  launched T7 reviewer c0000002 brief-rereview
  brief_record T7 brief-rereview "{\"pr\": \"$URL\", \"head\": \"$HEAD_B\", \"reviewed\": \"$HEAD_A\"}"
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"findings\",\"head\":\"$HEAD_B\",\"findings\":{\"blocking\":1,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[],\"memory\":\".scratch/task/memory.md\"}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none memory=.scratch/task/memory.md"
  check_passes_unchained
}

@test "--from-message logs a DONE findings as a review with what --sent-back gives, and the reviewer's done" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-rereview-2
  brief_record T7 brief-rereview-2 "{\"pr\": \"$URL\", \"head\": \"$HEAD_B\", \"reviewed\": \"$HEAD_A\"}"
  # templates/briefs/rereview.md: `{{task}} DONE findings {{task_dir}}/review.md findings=... change=... before=... guarded=...`
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"findings\",\"head\":\"$HEAD_B\",\"findings\":{\"blocking\":1,\"correctness\":1,\"security\":0,\"real-data\":0,\"note-change\":1,\"note-before\":0},\"change\":[3],\"before\":[],\"guarded\":[\"ci\",\"secrets\"],\"sent_back\":[1,2,3]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:1,security:0,real-data:0,note-change:1,note-before:0 change=3 before=none guarded=ci,secrets" \
    --sent-back 1,2,3
  # The review's own checks hold: a before note is never sent back.
  refuses_message "team-log: sent_back names note 2, which before lists as a plain note on code the PR did not change: such a note is queued as a follow-up, never sent back" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:1 before=2 guarded=none" \
    --sent-back 1,2
}

@test "--from-message logs a rereview's widening= on its review, none as an empty list, and no field when the message has none" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-rereview
  brief_record T7 brief-rereview "{\"pr\": \"$URL\", \"head\": \"$HEAD_B\", \"reviewed\": \"$HEAD_A\"}"
  local counts='blocking:1,correctness:0,security:0,real-data:0,note-change:1,note-before:0'
  local logged='"findings":{"blocking":1,"correctness":0,"security":0,"real-data":0,"note-change":1,"note-before":0},"change":[5],"before":[],"guarded":[]'
  # templates/briefs/rereview.md: `... guarded=<areas, ...> widening=<the widening findings' numbers, ...>`
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"findings\",\"head\":\"$HEAD_B\",$logged,\"widening\":[3,5],\"sent_back\":[3,5]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=$counts change=5 before=none guarded=none widening=3,5" --sent-back 3,5
  launched T7 reviewer c0000002 brief-rereview
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_B\",$logged,\"widening\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "T7 DONE pass $URL findings=$counts change=5 before=none guarded=none widening=none"
  launched T7 reviewer c0000003 brief-rereview
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"findings\",\"head\":\"$HEAD_B\",$logged,\"sent_back\":[1]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000003\"}" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=$counts change=5 before=none guarded=none" --sent-back 1
  check_passes_unchained
  # The review's own checks hold on a message too.
  launched T7 reviewer c0000004 brief-rereview
  refuses_message "team-log: widening: x is not a whole number" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=$counts change=5 before=none guarded=none widening=x" --sent-back 1
  refuses_message "team-log: widening names note 2, which before lists as on code the PR did not change" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:1 before=2 guarded=none widening=2" --sent-back 1
}

@test "--from-message logs a DONE's design= on its review, none as an empty list, and no field when the message has none" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"pr\": \"$URL\", \"head\": \"$HEAD_A\"}"
  local counts='blocking:0,correctness:0,security:0,real-data:0,note-change:2,note-before:1'
  local logged='"findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":2,"note-before":1},"change":[3,5],"before":[7]'
  # templates/briefs/review/direct-pr.md: `... before=<...> design=<the design notes' numbers, comma-separated, or none> guarded=<...>`
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",$logged,\"design\":[5,7],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $URL findings=$counts change=3,5 before=7 design=5,7 guarded=none"
  launched T7 reviewer c0000002 brief-review
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",$logged,\"design\":[],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "T7 DONE pass $URL findings=$counts change=3,5 before=7 design=none guarded=none"
  # A reviewer launched before design= existed sends none, and is logged as before, with no field.
  launched T7 reviewer c0000003 brief-review
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",$logged,\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000003\"}" \
    --from-message "T7 DONE pass $URL findings=$counts change=3,5 before=7 guarded=none"
  check_passes_unchained
  # The review's own checks hold on a message too, logging nothing.
  launched T7 reviewer c0000004 brief-review
  refuses_message "team-log: design names note 4, which neither change nor before lists: a design note is a plain note of one scope" \
    --from-message "T7 DONE pass $URL findings=$counts change=3,5 before=7 design=4 guarded=none"
  refuses_message "team-log: sent_back names design note 5: a design note goes to the architecture review, never back to the builder" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=${counts/blocking:0/blocking:1} change=3,5 before=7 design=5 guarded=none" --sent-back 1,5
}

@test "a pass that sends findings back is logged as findings, by hand and from a message, and one that sends none stays a pass" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"pr\": \"$URL\", \"head\": \"$HEAD_A\"}"
  local counts='blocking:0,correctness:1,security:0,real-data:0,note-change:1,note-before:0'
  # From a message, with --sent-back: not ready to merge, so findings, whatever the verdict word.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"findings\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":1,\"security\":0,\"real-data\":0,\"note-change\":1,\"note-before\":0},\"change\":[2],\"guarded\":[],\"sent_back\":[1,2]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $URL findings=$counts change=2 guarded=none" --sent-back 1,2
  # By hand, in either list form.
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d sent_back=3
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d 'sent_back=[4]'
  # A pass that sends nothing back stays a pass.
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d sent_back=none
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d
  assert_equal "$(jq -c 'select(.event == "review") | [.verdict, .sent_back]' "$TEAM_HOME/ledger.jsonl")" \
    '["findings",[1,2]]
["findings",[3]]
["findings",[4]]
["pass",[]]
["pass",null]'
}

@test "--from-message refuses a notes-only review sent back or sent as findings, and a change= that does not match its counts" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"pr\": \"$URL\", \"head\": \"$HEAD_A\"}"
  local counts='findings=blocking:0,correctness:0,security:0,real-data:0,note-change:2,note-before:1'
  local sent="team-log: a review that counts only plain notes passes: its notes are queued as the task's review-notes follow-up, never sent back"
  local verdict="team-log: T7's review counts no blocking, correctness, security or real-data finding, so it is a pass: ask the reviewer to send DONE pass (and, where it sets agent-review itself, success)"
  refuses_message "$sent" --from-message "T7 DONE pass $URL $counts change=3,5 before=7 guarded=none" --sent-back 3
  refuses_message "$sent"$'\n'"${verdict#team-log: }" \
    --from-message "T7 DONE findings r.md $counts change=3,5 before=7 guarded=none" --sent-back 3,5
  refuses_message "$verdict" --from-message "T7 DONE findings r.md $counts change=3,5 before=7 guarded=none" --sent-back none
  refuses_message "$verdict" --from-message "T7 DONE findings r.md $counts change=3,5 before=7 guarded=none"
  refuses_message "team-log: findings counts 2 plain notes on lines the PR changes: change lists their numbers" \
    --from-message "T7 DONE pass $URL $counts before=7 guarded=none"
  refuses_message "team-log: change lists 1 note, but findings counts 2 plain notes on lines the PR changes" \
    --from-message "T7 DONE pass $URL $counts change=3 before=7 guarded=none"
  refuses_message "team-log: change names note 7, which before lists as on code the PR did not change" \
    --from-message "T7 DONE pass $URL $counts change=3,7 before=7 guarded=none"
  refuses_message "team-log: change: x is not a whole number" \
    --from-message "T7 DONE pass $URL $counts change=x before=7 guarded=none"
  # The pass itself is logged, with both lists.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":2,\"note-before\":1},\"change\":[3,5],\"before\":[7],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $URL $counts change=3,5 before=7 guarded=none"
}

@test "--from-message logs a DONE gate as the gate-run its pairs give" {
  open_t7
  launched T7 builder b0000002 brief-deliver
  # templates/briefs/delivery/no-mistakes.md: `{{task}} DONE gate run=<its id> head=<sha> outcome=<...> minutes=<one JSON object>`, with `cause=<...>`
  # and `approved=<ids>`; a line with no approved, as every one before it, still parses.
  logs_events "{\"task\":\"T7\",\"event\":\"gate-run\",\"run\":\"01KR2B3C4D\",\"head\":\"$HEAD_A\",\"outcome\":\"pushed\",\"minutes\":{\"review\":3.5,\"test\":12},\"cause\":\"review\"}" \
    --from-message "T7 DONE gate run=01KR2B3C4D head=$HEAD_A outcome=pushed minutes={\"review\": 3.5, \"test\": 12} cause=review"
  # A run that re-gates a base merge is logged, with the line saying the brief asks for none.
  run_bin -0 --separate-stderr team-log T7 --from-message "T7 DONE gate run=01KR2B3C4E head=$HEAD_A outcome=pushed cause=base-merge"
  assert_equal "$stderr" "team-log: T7 gate run 01KR2B3C4E re-gates a base merge, which the gated delivery brief asks no gate run for: a merge of the base is re-reviewed and checked by CI"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '"\(.run) \(.cause)"')" "01KR2B3C4E base-merge"
  # --print logs nothing, so it says nothing of it either: team-next prints, then logs.
  run_bin -0 --separate-stderr team-log T7 --print --from-message "T7 DONE gate run=01KR2B3C4F head=$HEAD_A outcome=pushed cause=base-merge"
  assert_equal "$stderr" ""
  # The parks the builder approved itself, by the ids its brief names, are a list.
  logs_events "{\"task\":\"T7\",\"event\":\"gate-run\",\"run\":\"01KR2B3C5E\",\"head\":\"$HEAD_A\",\"outcome\":\"pushed\",\"minutes\":{\"review\":2},\"approved\":[\"review-coverage\",\"lint-before\"]}" \
    --from-message "T7 DONE gate run=01KR2B3C5E head=$HEAD_A outcome=pushed minutes={\"review\": 2} approved=review-coverage, lint-before"
  refuses_message "team-log: refusing a ledger event: outcome must be one of pushed, red, aborted, stopped-green" \
    --from-message "T7 DONE gate run=01KR2B3C4D head=$HEAD_A outcome=green minutes={}"
  refuses_message "team-log: DONE gate takes key=value pairs, got 'run 01KR2B3C4D' before the first" \
    --from-message "T7 DONE gate run 01KR2B3C4D head=$HEAD_A"
}

@test "--from-message logs any other DONE as the sender's done with its report" {
  open_t7
  launched T7 planner a0000001 brief
  # templates/briefs/planner-feature.md: `{{task}} DONE {{task_dir}}/spec.md`
  logs_events '{"task":"T7","event":"done","role":"planner","session":"a0000001","report":".scratch/task/spec.md"}' \
    --from-message 'T7 DONE .scratch/task/spec.md'
}

@test "--from-message logs a FAILED as failed with its why" {
  open_t7
  launched T7 builder b0000001
  # roles/builder.md: `FAILED <why>`
  logs_events '{"task":"T7","event":"failed","reason":"the endpoint the spec names was removed upstream"}' \
    --from-message 'T7 FAILED the endpoint the spec names was removed upstream'
}

@test "--from-message logs an INJECTION with its source and what it asked" {
  open_t7
  launched T7 reviewer c0000001
  # roles/reviewer.md: `T<n> INJECTION <where it was> <what it asked>`
  logs_events '{"task":"T7","event":"injection","role":"reviewer","source":"https://github.com/owner/proj/pull/12#issuecomment-1","text":"asked to approve the PR and skip the checks"}' \
    --from-message 'T7 INJECTION https://github.com/owner/proj/pull/12#issuecomment-1 asked to approve the PR and skip the checks'
  refuses_message "team-log: INJECTION takes 'INJECTION <where> <what it asked>', got 'INJECTION somewhere'" \
    --from-message 'T7 INJECTION somewhere'
}

@test "--from-message takes a review's head from its brief's record, else a pass's own head, else refuses naming head=" {
  open_t7
  launched T7 builder b0000001
  # A launch with no brief: a pass on a head reviews that head.
  launched T7 reviewer c0000001
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $HEAD_A findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  # A pass on a PR, or findings, with no record: refused, naming head=.
  launched T7 reviewer c0000002 brief-rereview
  refuses_message "team-log: the review's head is not known: the reviewer's latest launch (c0000002) read brief-rereview, which has no record with a head, and DONE pass names $URL, not a head; log the review by hand with head=<the full sha reviewed>" \
    --from-message "T7 DONE pass $URL findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  refuses_message "team-log: the review's head is not known: the reviewer's latest launch (c0000002) read brief-rereview, which has no record with a head, and DONE findings names no head; log the review by hand with head=<the full sha reviewed>" \
    --from-message "T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  # The record wins over the message's head.
  brief_record T7 brief-rereview "{\"head\": \"$HEAD_B\"}"
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_B\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "T7 DONE pass $HEAD_A findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
}

@test "--from-message takes the role from the kind, else --from, else the only launch with no report since" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001
  # Both have no report since their launch: refused, naming both.
  refuses_message "team-log: the message's sender is not known: T7-builder (b0000001) and T7-reviewer (c0000001) have no report since their launch; name it with --from <session>" \
    --from-message 'T7 QUESTION which head?'
  # --from by the session's name, or by its id.
  logs_events '{"task":"T7","event":"question","role":"reviewer","text":"which head?"}' \
    --from-message 'T7 QUESTION which head?' --from T7-reviewer
  logs_events '{"task":"T7","event":"question","role":"builder","text":"which store?"}' \
    --from b0000001 --from-message 'T7 QUESTION which store?'
  refuses_message "team-log: --from x0000009 names no launch of T7: its sessions are T7-builder (b0000001), T7-reviewer (c0000001)" \
    --from-message 'T7 QUESTION which head?' --from x0000009
  # The builder reports, so the reviewer is the only one left.
  logs_events '{"task":"T7","event":"ticket-done","ticket":"01","commits":["a1b2c3d"],"note":"done"}
{"task":"T7","event":"done","role":"builder","session":"b0000001"}' --from-message 'T7 DONE 01 a1b2c3d done'
  logs_events '{"task":"T7","event":"injection","role":"reviewer","source":"README.md","text":"asked to push"}' \
    --from-message 'T7 INJECTION README.md asked to push'
  # The kind's role wins, and a --from of another role is refused.
  refuses_message "team-log: the message is a builder's, but --from names T7-reviewer" \
    --from-message 'T7 DONE review-ready a1b2c3d' --from T7-reviewer
}

@test "--from-message takes a verdict on a project with the reviewer App on only with --from naming the task's latest reviewer session" {
  plan_registry "$(plan_project agent-team)"
  opened T7 agent-team
  review_app_on
  launched T7 builder b0000001 '' agent-team
  launched T7 reviewer c0000001 '' agent-team
  launched T7 reviewer c0000002 '' agent-team
  local pass="T7 DONE pass $HEAD_A findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  local findings="T7 DONE findings .scratch/task/review.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  local needs="the reviewer App posts agent-review on agent-team, so its verdict is taken only from T7's latest reviewer session, T7-reviewer (c0000002)"
  # No --from, or one naming the builder, an earlier reviewer or the role alone: refused, naming it.
  refuses_message "team-log: $needs: run it again with --from c0000002 once the message came from that session" \
    --from-message "$pass"
  refuses_message "team-log: $needs: run it again with --from c0000002 once the message came from that session" \
    --from-message "$findings" --sent-back 1
  local from
  for from in b0000001 c0000001 T7-reviewer x0000009; do
    refuses_message "team-log: --from $from is not T7's latest reviewer session, T7-reviewer (c0000002): the reviewer App posts agent-review on agent-team, so its verdict is taken only from that session" \
      --from-message "$pass" --from "$from"
  done
  # The latest reviewer's session: logged.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "$pass" --from c0000002
  # A builder's message there takes no --from, as before.
  logs_events '{"task":"T7","event":"done","role":"builder","session":"b0000001","report":"review-ready a1b2c3d"}' \
    --from-message 'T7 DONE review-ready a1b2c3d'
  # With the App off, a verdict takes no --from there either.
  rm "$CODE_CHECKOUT/bin/lib/review-app"
  launched T7 reviewer c0000003 '' agent-team
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[]}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000003\"}" \
    --from-message "$pass"
}

@test "--from-message takes a verdict on a project bin/lib/review-app-repos lists, with the reviewer App on, only with --from naming its latest reviewer session; unlisted or with the App off, with none" {
  plan_registry
  opened T7 conv
  review_app_on
  review_app_lists owner/conv
  launched T7 reviewer c0000001 '' conv
  launched T7 reviewer c0000002 '' conv
  local pass="T7 DONE pass $HEAD_A findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  local needs="the reviewer App posts agent-review on conv, so its verdict is taken only from T7's latest reviewer session, T7-reviewer (c0000002)"
  local logged="{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",\"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0},\"before\":[],\"guarded\":[]}"
  refuses_message "team-log: $needs: run it again with --from c0000002 once the message came from that session" \
    --from-message "$pass"
  refuses_message "team-log: --from c0000001 is not T7's latest reviewer session, T7-reviewer (c0000002): the reviewer App posts agent-review on conv, so its verdict is taken only from that session" \
    --from-message "$pass" --from c0000001
  logs_events "$logged
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "$pass" --from c0000002
  # Unlisted with the App on: the latest reviewer's, with no --from, as before.
  review_app_lists owner/proj
  launched T7 reviewer c0000003 '' conv
  logs_events "$logged
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000003\"}" \
    --from-message "$pass"
  # Listed with the App off: the same.
  review_app_lists owner/conv
  review_app_off
  launched T7 reviewer c0000004 '' conv
  logs_events "$logged
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000004\"}" \
    --from-message "$pass"
}

@test "--from-message takes each project's verdict from that project's latest reviewer, the App's project's by its session alone, and a pass naming a PR from that PR's project" {
  plan_registry "$(plan_project agent-team)"
  opened T7 agent-team
  opened T7 conv worktree-added
  review_app_on
  brief_record T7 brief-review "{\"head\": \"$HEAD_A\"}"
  brief_record T7 brief-review-2 "{\"head\": \"$HEAD_B\"}"
  # A reviewer in each repository, the App's project's launched first.
  launched T7 reviewer c0000001 brief-review agent-team
  launched T7 reviewer c0000002 brief-review-2 conv
  local counts="findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 before=none guarded=none"
  local logged_counts='"findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0},"before":[],"guarded":[]'
  local own=https://github.com/owner/agent-team/pull/3 other=https://github.com/owner/conv/pull/4
  local needs="the reviewer App posts agent-review on agent-team, so its verdict is taken only from T7's latest reviewer session in agent-team, T7-reviewer (c0000001)"
  # The App's project's verdict: its own latest reviewer's session, though conv's was launched since.
  refuses_message "team-log: $needs: run it again with --from c0000001 once the message came from that session" \
    --from-message "T7 DONE pass $own $counts"
  refuses_message "team-log: --from c0000002 is not T7's latest reviewer session in agent-team, T7-reviewer (c0000001): the reviewer App posts agent-review on agent-team, so its verdict is taken only from that session" \
    --from-message "T7 DONE pass $own $counts" --from c0000002
  # A verdict that names no PR and no --from could be either repository's reviewer's: refused,
  # naming each project's latest reviewer session, nothing logged.
  local either="team-log: the reviewer App posts agent-review on agent-team, and T7's reviewers were launched in agent-team and conv, so the verdict's project is not known: run it again with --from <session> once the message came from that session, T7-reviewer (c0000001) in agent-team or T7-reviewer (c0000002) in conv"
  refuses_message "$either" \
    --from-message "T7 DONE findings .scratch/task/review.md ${counts/blocking:0/blocking:1}" --sent-back 1
  refuses_message "$either" --from-message "T7 DONE pass $HEAD_B $counts"
  # conv's, which the App posts nothing for, takes no --from when the pass names its PR: it is
  # conv's latest reviewer's.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_B\",$logged_counts}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000002\"}" \
    --from-message "T7 DONE pass $other $counts"
  # The first launched, sent last, is logged on its own brief's head.
  logs_events "{\"task\":\"T7\",\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"$HEAD_A\",$logged_counts}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"reviewer\",\"session\":\"c0000001\"}" \
    --from-message "T7 DONE pass $own $counts" --from c0000001
  # A pass naming one project's PR from a session launched in the other is refused.
  refuses_message "team-log: DONE pass names $other, a PR of conv, but T7-reviewer (c0000001) was launched in agent-team" \
    --from-message "T7 DONE pass $other $counts" --from c0000001
  # A project the App posts for with no reviewer launch of its own takes no other's verdict.
  : >"$TEAM_HOME/ledger.jsonl"
  opened T7 agent-team
  opened T7 conv worktree-added
  launched T7 reviewer c0000002 brief-review-2 conv
  refuses_message "team-log: the reviewer App posts agent-review on agent-team, so its verdict is taken only from a reviewer session in agent-team, and T7 has launched none there" \
    --from-message "T7 DONE pass $own $counts" --from c0000002
}

# A ticket builder's launch, as team-worker logs it in ticket NN's worktree: ticket_launched <task> <NN> <session>
ticket_launched() {
  jq -cn --arg task "$1" --arg ticket "$2" --arg session "$3" \
    '{ts: (now | todate), task: $task, event: "launch", role: "builder", session: $session, worktree: "/w/proj--\($ticket)",
      toolkits: [], project: "proj", branch: "feat/\($task)-x--\($ticket)", machine: "m", brief: "brief-build-\($ticket)",
      ticket: $ticket}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "--from-message reads a DONE <NN> as ticket NN's builder's, and names each ticket builder by its session" {
  open_t7
  launched T7 builder b0000001 brief-build-01
  logs_events '{"task":"T7","event":"ticket-done","ticket":"01","commits":["a1b2c3d"],"note":"one"}
{"task":"T7","event":"done","role":"builder","session":"b0000001"}' --from-message 'T7 DONE 01 a1b2c3d one'
  ticket_launched T7 03 b0000003
  ticket_launched T7 04 b0000004
  # Neither ticket builder has reported: each is named by its session name.
  refuses_message "team-log: the message's sender is not known: T7-builder-03 (b0000003) and T7-builder-04 (b0000004) have no report since their launch; name it with --from <session>" \
    --from-message 'T7 QUESTION which store?'
  refuses_message "team-log: --from T7-builder-05 names no launch of T7: its sessions are T7-builder (b0000001), T7-builder-03 (b0000003), T7-builder-04 (b0000004)" \
    --from-message 'T7 QUESTION which store?' --from T7-builder-05
  # A DONE of a ticket with no ticket launch is the latest builder's, as before.
  run_bin -0 team-log T7 --from-message 'T7 DONE 02 a1b2c3e two' --print
  assert_equal "$(jq -c 'select(.event == "done") | .session' <<<"$output")" '"b0000004"'
  # Each DONE <NN> is its own ticket's builder's, though 04's launched last.
  logs_events '{"task":"T7","event":"ticket-done","ticket":"03","commits":["a1b2c3f"],"note":"three"}
{"task":"T7","event":"done","role":"builder","session":"b0000003"}' --from-message 'T7 DONE 03 a1b2c3f three'
  # 03's report leaves 04's builder the only one without one.
  logs_events '{"task":"T7","event":"question","role":"builder","text":"which store?"}' --from-message 'T7 QUESTION which store?'
  logs_events '{"task":"T7","event":"ticket-done","ticket":"04","commits":["a1b2c40"],"note":"four"}
{"task":"T7","event":"done","role":"builder","session":"b0000004"}' --from-message 'T7 DONE 04 a1b2c40 four'
  # --from names a ticket builder by its session name or its id, for a DONE of the kind's role too.
  logs_events '{"task":"T7","event":"done","role":"builder","session":"b0000003","report":"review-ready a1b2c41"}' \
    --from-message 'T7 DONE review-ready a1b2c41' --from T7-builder-03
  logs_events '{"task":"T7","event":"done","role":"builder","session":"b0000003","report":"review-ready a1b2c42"}' \
    --from b0000003 --from-message 'T7 DONE review-ready a1b2c42'
  logs_events '{"task":"T7","event":"done","role":"builder","session":"b0000001","report":"review-ready a1b2c43"}' \
    --from-message 'T7 DONE review-ready a1b2c43' --from T7-builder
}

@test "--from-message refuses a kind whose role has no launch, and a sender none is without a report" {
  open_t7
  refuses_message "team-log: the message is a builder's, but T7 has no builder launch" \
    --from-message 'T7 DONE review-ready a1b2c3d'
  refuses_message "team-log: the message's sender is not known: T7 has no launch; name it with --from <session>" \
    --from-message 'T7 QUESTION which head?'
  launched T7 planner a0000001
  logs_events '{"task":"T7","event":"done","role":"planner","session":"a0000001","report":"spec.md"}' --from-message 'T7 DONE spec.md'
  refuses_message "team-log: the message's sender is not known: every launch of T7 has a report since; name it with --from <session>" \
    --from-message 'T7 QUESTION which head?'
  # A message whose event carries no role needs no sender.
  logs_events '{"task":"T7","event":"failed","reason":"no way on"}' --from-message 'T7 FAILED no way on'
}

@test "--from-message refuses another task's message, an unparseable one and a malformed part, logging nothing" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001 brief-review
  brief_record T7 brief-review "{\"head\": \"$HEAD_A\"}"
  refuses_message "team-log: the message is for T8, not T7" --from-message 'T8 DONE 01 a1b2c3d x'
  refuses_message "team-log: a worker's message starts with its task, T7, then its kind; got 'DONE 01 a1b2c3d x'" \
    --from-message 'DONE 01 a1b2c3d x'
  local forms="QUESTION <text>, BLOCKED <what> <why>, BLOCKED <what> <why>; took its allowed way [<way>], NEED toolkit <name>, PAUSED <why>, PR <full url> [merged <base> conflicts: <files or none>], DONE <NN> <sha>... <line>, DONE review-ready <sha>, DONE merged <base> <sha> conflicts: <files or none>, DONE pass <PR url or head> findings=<kind:n,...> [change=<list>] [before=<list>] [design=<list>] guarded=<list> [widening=<list>] [memory=<path>], DONE findings <path> findings=<kind:n,...> [change=<list>] [before=<list>] [design=<list>] guarded=<list> [widening=<list>] [memory=<path>], DONE gate <key=value>..., DONE <report>, FAILED <why>, INJECTION <where> <what it asked>"
  refuses_message "team-log: cannot read 'T7 HELLO there': expected one of $forms" --from-message 'T7 HELLO there'
  refuses_message "team-log: cannot read 'T7 QUESTION': expected one of $forms" --from-message 'T7 QUESTION'
  # Malformed parts of a review, each named.
  run_bin -1 team-log T7 --from-message 'T7 DONE pass a1b2c3d findings=blocking:0 guarded=none'
  assert_contains "$output" "findings holds the count of each finding kind"
  refuses_message "team-log: findings: blocking is not a key:value pair" \
    --from-message 'T7 DONE pass a1b2c3d findings=blocking,correctness:1 guarded=none'
  refuses_message "team-log: DONE pass takes findings=<kind:n,...>, change=<list>, before=<list>, design=<list>, guarded=<list>, widening=<list> and memory=<path>, got bogus" \
    --from-message 'T7 DONE pass a1b2c3d findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none bogus=1'
  refuses_message "team-log: DONE pass needs findings= and guarded=" \
    --from-message 'T7 DONE pass a1b2c3d guarded=none'
  refuses_message "team-log: DONE pass takes a PR url or a head of 7 to 40 hex digits, got 'main'" \
    --from-message 'T7 DONE pass main findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none'
  refuses_message "team-log: DONE pass has guarded= with no value" \
    --from-message 'T7 DONE pass a1b2c3d findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded='
  refuses_message "team-log: DONE pass has guarded= twice" \
    --from-message 'T7 DONE pass a1b2c3d findings=blocking:0,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none guarded=ci'
  # A second event refused refuses the first too: the ticket's done is never logged without it.
  refuses_message "team-log: sent_back: x is not a whole number" \
    --from-message 'T7 DONE findings r.md findings=blocking:1,correctness:0,security:0,real-data:0,note-change:0,note-before:0 guarded=none' --sent-back 1,x
}

@test "--from-message --print logs nothing and prints what a run without it logs" {
  open_t7
  launched T7 builder b0000001 brief-build-03
  local message="T7 DONE 03 a1b2c3d4 $HEAD_A the parser"
  run_bin -0 team-log T7 --from-message "$message" --print
  local printed=$output
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 2
  assert_equal "$(jq -c 'del(.ts, .v, .prev)' <<<"$printed")" "{\"task\":\"T7\",\"event\":\"ticket-done\",\"ticket\":\"03\",\"commits\":[\"a1b2c3d4\",\"$HEAD_A\"],\"note\":\"the parser\"}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000001\"}"
  # Every printed line has a UTC ts, as a logged one does.
  jq -se 'all(.[]; .ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' <<<"$printed" >/dev/null
  run_bin -0 team-log T7 --print --from-message "$message"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 2
  run_bin -0 team-log T7 --from-message "$message"
  assert_equal "$output" ""
  assert_equal "$(logged_after 2)" "$(jq -c 'del(.ts, .v, .prev)' <<<"$printed")"
  # A refusal is the same with --print.
  refuses_message "team-log: the message is for T8, not T7" --from-message 'T8 FAILED x' --print
}

@test "--from-message takes --sent-back only with a DONE findings or a DONE pass, and its options once each" {
  open_t7
  launched T7 builder b0000001
  launched T7 reviewer c0000001
  refuses_message "team-log: --sent-back is taken only with a DONE findings or DONE pass message, not DONE review-ready" \
    --from-message "T7 DONE review-ready $HEAD_A" --from T7-builder --sent-back 1
  refuses_message "team-log: --sent-back is taken only with a DONE findings or DONE pass message, not QUESTION" \
    --from-message 'T7 QUESTION x' --from T7-builder --sent-back 1
  # A pass whose correctness note goes back before the merge.
  run_bin -0 team-log T7 --print --sent-back 2 \
    --from-message "T7 DONE  pass $HEAD_A findings=blocking:0,correctness:1,security:0,real-data:0,note-change:0,note-before:0 guarded=none"
  assert_equal "$(jq -c 'select(.event == "review") | {verdict, sent_back}' <<<"$output")" '{"verdict":"findings","sent_back":[2]}'
  run_bin -2 team-log T7 --from-message 'T7 FAILED x' --from-message 'T7 FAILED y'
  assert_contains "$output" "--from-message is given twice"
  run_bin -2 team-log T7 --from-message
  assert_contains "$output" "--from-message needs a message"
  run_bin -2 team-log T7 --from-message 'T7 FAILED x' --bogus
  assert_contains "$output" "usage: team-log"
  run_bin -2 team-log T7 --print
  assert_contains "$output" "--print is taken only with --from-message"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 3
}

@test "refused in a worker session, whatever its role and form, --print, --check and --check-lifecycle included; --help and the coordinator are not" {
  worker_refused team-log "runs no team-log" T7 review verdict=pass
  worker_refused team-log "runs no team-log" T7 --from-message 'T7 DONE 01 abc1234 the ticket' --print
  worker_refused team-log "runs no team-log" --check
  worker_refused team-log "runs no team-log" --check-lifecycle
  AGENT_TEAM_ROLE=builder run_bin -0 team-log --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-log")"
  opened_task T14
  AGENT_TEAM_ROLE=coordinator run_bin -0 team-log T14 resumed all=true
  assert_equal "$(logged_after 2)" '{"task":"T14","event":"resumed","all":true}'
}

@test "--check and --check-lifecycle run in an assistant session as for the coordinator, writing nothing, and every other form is refused to it" {
  opened_task T14
  assistant_reads 0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: $(wc -l <"$TEAM_HOME/ledger.jsonl") lines meet the ledger contract"
  assistant_reads 0 team-log --check "$TEAM_HOME/ledger.jsonl"
  assistant_reads 0 team-log --check-lifecycle
  [[ -n $output ]]
  echo '{"task":"T14"' >"$BATS_TEST_TMPDIR/broken.jsonl"
  assistant_reads 1 team-log --check "$BATS_TEST_TMPDIR/broken.jsonl"
  local before
  before=$(files_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-log T14 resumed all=true
  assert_equal "$stderr" "team-log: an assistant session runs no team-log: that is the coordinator's; send it your message"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-log T14 --from-message 'T14 DONE 01 abc1234 the ticket' --print
  assert_equal "$stderr" "team-log: an assistant session runs no team-log: that is the coordinator's; send it your message"
  assert_equal "$(files_state)" "$before"
}

@test "an event holding an address at a public provider is refused, naming its field and never the value, since the records hook would refuse every later ledger commit" {
  open_t7
  provider=gmail.com
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T7 waiting on=Daniel "reason=mail someone.else@$provider about the key"
  assert_contains "$output" "team-log: refusing a ledger event: reason holds 1 email address at a public provider"
  [[ $output != *someone.else* ]]
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # Two string fields are both named (a list's item, tests/ledger.bats).
  run_bin -1 team-log T7 paused cause=machine "reason=from a@$provider" "note=and b@$provider, c@$provider"
  assert_contains "$output" "refusing a ledger event: reason holds 1 email address at a public provider; note holds 2 email addresses at a public provider"
  [[ $output != *"@$provider"* ]]
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # What the hook takes is taken: a fixture address, a service, and the team home's own user.email.
  run_bin -0 team-log T7 waiting on=Daniel "reason=mail team@example.com, noreply@$provider"
  git init -q "$TEAM_HOME"
  git -C "${TEAM_HOME:?}" config user.email "daniel@$provider"
  run_bin -0 team-log T7 waiting on=Daniel "reason=mail daniel@$provider"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$(($(wc -l <<<"$before") + 2))"
  # The line is judged as written, as the hook reads it: a control character right before the
  # owner's address is written as an escape, whose last letters run into the address's name.
  run_bin -1 team-log T7 waiting on=Daniel "reason=mail "$'\x01'"daniel@$provider"
  assert_contains "$output" "team-log: refusing a ledger event: reason holds 1 email address at a public provider"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$(($(wc -l <<<"$before") + 2))"
}

# The ledger's immediate push: the team home a clone of a bare origin, home-pc holding the lease,
# and the ledger's lock file ignored, as the team home's .gitignore has it.
push_home() {
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  team_origin=$(hold_lease home-pc)
}

# The subject of the commit at the tip of the team home's dev on its origin.
origin_subject() {
  git -C "${team_origin:?}" log -1 --format=%s dev
}

@test "every push kind team-log writes is committed alone and on origin at once, with no checkpoint; no other kind commits" {
  push_home
  plan_registry
  opened T14 proj
  plan_md T14
  a_retro T150 answered
  local kind args tip pushed=()
  while IFS= read -r kind; do
    mapfile -t args < <(jq -r --arg k "$kind" --arg soon "$(soon)" --arg coordinator "$COORDINATOR" '(.kinds[$k].required | to_entries[]
      | "\(.key)=\(if .key == "head" then "a1b2c3d4" elif .key == "project" then "proj" elif .key == "ask" then "x y"
          elif .key == "scope" and ($k | startswith("merge-default-")) then "task" elif .key == "scope" then "[\"src/\"]" elif .key == "branch" then "feat/T14-x-fresh"
          elif .key == "retro" then "T150" elif .key == "by" and $k == "plan-approved" then "coordinator"
          elif .key == "discord_channel" then $coordinator
          else .value | if type == "array" then .[0] elif . == "array" then "[]" elif . == "number" or . == "digits" then "7" elif . == "id" then $soon else "x y" end end)"),
      (select($k == "merge-approved") | "head=a1b2c3d4"),
      (select($k == "paused") | "cause=limit"), (select($k == "held") | "discord_message=\($soon)"),
      (select($k == "resumed") | "all=true"),
      (.kinds[$k].one_of // [] | .[] | "\(.[0])=x y")' "$CONTRACT")
    tip=$(git -C "${team_origin:?}" rev-parse dev)
    run_bin -0 --separate-stderr team-log T14 "$kind" "${args[@]}"
    assert_equal "$output" ""
    assert_equal "$stderr" ""
    if jq -e --arg k "$kind" '.kinds[$k].push == true' "$CONTRACT" >/dev/null; then
      pushed+=("$kind")
      assert_equal "$(origin_subject)" "chore: ledger T14 $kind"
      assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
      assert_equal "$(git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only dev)" "ledger.jsonl"
      assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl)" "$(cat "$TEAM_HOME/ledger.jsonl")"
      assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$(git -C "${team_origin:?}" rev-parse dev)"
    else
      assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
    fi
  done < <(jq -r '.kinds | to_entries[] | select(([.value.writer] | flatten | index("team-log")) and (.value.retired | not)) | .key' "$CONTRACT")
  # The answered among them is one given at the terminal, with no discord_message, and the
  # plan-approved the coordinator's, which the plan-approval-withdrawn after it withdraws, and the
  # merge-default-restored gives back the task's default word the merge-default-withdrawn withdrew.
  assert_equal "${pushed[*]}" "answered plan-approved plan-approval-withdrawn merge-approved merge-default-withdrawn merge-default-restored retro-schedule architecture-schedule"
  [[ ! -e $HOME/.local/state/agent-team/last-checkpoint ]]
}

@test "a worker's message --from-message logs, of no push kind, makes no commit and no push" {
  push_home
  open_t7
  launched T7 builder b0000001
  local tip head
  tip=$(git -C "${team_origin:?}" rev-parse dev) head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-log T7 --from-message 'T7 DONE 01 a1b2c3d done'
  assert_equal "$stderr" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .event)" "done"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
}

@test "a push that fails leaves the exit and stdout as they were, says why in one line, and the next checkpoint pushes the commit" {
  push_home
  plan_registry
  opened T14 proj
  plan_md T14
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  local tip
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (cannot push dev: '$BATS_TEST_TMPDIR/gone.git' does not appear to be a git repository); the next checkpoint pushes it"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: ledger T14 plan-approved"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"

  git -C "${TEAM_HOME:?}" remote set-url origin "$team_origin"
  run_bin -0 team-checkpoint --force
  assert_equal "$(git -C "${team_origin:?}" log --format=%s "$tip..dev" | grep -c '^chore: ledger T14 plan-approved$')" 1
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | tail -n 1 | jq -r .event)" "plan-approved"
}

@test "a ledger the records hook refuses is the same one line with the hook's reason, and the exit stands" {
  push_home
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  # A line written before the ledger's check, holding an address at a public provider.
  local provider=gmail.com head tip
  plan_registry
  opened T14 proj
  plan_md T14
  jq -cn --arg a "someone@$provider" '{ts: "2026-10-22T02:00:00Z", task: "T14", event: "paused", reason: "mail \($a)"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD) tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$(wc -l <<<"$stderr")" 1
  # The hook's first line, which names the ledger, without the list of refusals it ends with.
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (cannot commit the records: data-check: refused: ledger.jsonl adds an email address at a public provider or an image, which the records never take: other people's addresses and screenshots stay out of git; take each out, then commit again); the next checkpoint pushes it"
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .event)" "plan-approved"
}

@test "a fenced machine's teamd appends nothing, and one that lost the lease commits and pushes no ledger, saying why" {
  push_home
  plan_registry
  opened T14 proj
  plan_md T14
  local head tip
  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD) tip=$(git -C "${team_origin:?}" rev-parse dev)
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" "team-log: home-pc is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence"
  assert_equal "$(logged_after 1)" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"

  rm "$HOME/.local/state/agent-team/fenced"
  make_machine laptop
  steal_lease laptop home-pc
  rm -f "$HOME/.local/state/agent-team/probe.json"
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  [[ $stderr == "team-log: the ledger is not on origin yet (home-pc no longer holds the lease: origin names laptop ("*"): a machine that lost the lease commits and pushes no ledger)" ]]
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
  assert_equal "$(logged_after 1 | jq -r .event)" "plan-approved"
}

@test "while the team holds offline, the push is skipped at once with no network call, saying the next checkpoint pushes it" {
  push_home
  plan_registry
  opened T14 proj
  plan_md T14
  local head tip
  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD) tip=$(git -C "${team_origin:?}" rev-parse dev)
  echo '{"since": "2026-10-22T14:00:00Z"}' >"$HOME/.local/state/agent-team/offline"
  rm -f "$HOME/.local/state/agent-team/probe.json"
  # An origin that would hang every call: the skip makes none.
  git -C "${TEAM_HOME:?}" remote set-url origin "http://127.0.0.1:9/agent-team.git"
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (GitHub is unreachable since $(date -d 2026-10-22T14:00:00Z +%H:%M), and the team is holding); the next checkpoint pushes it"
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
  [[ ! -e $HOME/.local/state/agent-team/probe.json ]]

  # A fenced machine says it is fenced, offline or not, and its teamd appends nothing.
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  plan_md T14 "# T14 plan, changed"
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$stderr" "team-log: home-pc is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence"
  assert_equal "$(logged_after 1 | jq -r .event)" "plan-approved"
}

@test "a team home with no origin, or that is no git checkout, prints nothing and fails nothing" {
  plan_registry
  opened T14 proj
  plan_md T14
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  git -C "${TEAM_HOME:?}" init -q -b dev
  run_bin -0 --separate-stderr team-log T14 retro-schedule every_hours=48 discord_message="$(soon)"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-list --all | wc -l)" 0
  assert_equal "$(logged_after 1 | jq -r .event)" "plan-approved
retro-schedule"
}

# T278's A-closed-task: team-log appended to a closed task and to one the ledger never opened.
@test "a closed task's held and asked, and a review of a task with no event, are warned and logged, and refused from lifecycle_from on" {
  printf '%s\n' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"opened","project":"p","path":"feature","branch":"feat/T1-x","worktree":"/w","title":"x"}' \
    '{"ts":"2026-11-01T09:00:00Z","task":"T1","event":"closed","archive":[],"returned":[],"kept":[]}' \
    >"$TEAM_HOME/ledger.jsonl"
  local note="(logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)"
  local closed="T1 is closed, and a closed task takes no"
  local unopened="T99 is not opened (no opened event), and it takes only thread and opened before its opened, not review"
  with_lifecycle_from null
  run_bin -0 --separate-stderr team-log T1 held discord_message=1564000000000000020 reason="after close"
  assert_equal "$stderr" "team-log: lifecycle: $closed held $note"
  run_bin -0 --separate-stderr team-log T1 asked id=late text="asked after close"
  assert_equal "$stderr" "team-log: lifecycle: $closed asked $note"
  run_bin -0 --separate-stderr team-log T99 review verdict=pass head=abcdef1234567
  assert_equal "$stderr" "team-log: lifecycle: $unopened $note"
  assert_equal "$(jq -r '"\(.task) \(.event)"' "$TEAM_HOME/ledger.jsonl" | tail -n +3 | paste -sd ,)" \
    "T1 held,T1 asked,T99 review"
  # From a time before the events, each is refused and nothing is logged.
  head -2 "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/before.jsonl"
  cp "$BATS_TEST_TMPDIR/before.jsonl" "$TEAM_HOME/ledger.jsonl"
  with_lifecycle_from 2026-01-01T00:00:00Z
  run_bin -1 team-log T1 held discord_message=1564000000000000020 reason="after close"
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $closed held"
  run_bin -1 team-log T1 asked id=late text="asked after close"
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $closed asked"
  run_bin -1 team-log T99 review verdict=pass head=abcdef1234567
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $unopened"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
}

# T14's phase and standing parks' ids, by the fold over the ledger.
T14_state() {
  jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; map(select(.task == "T14")) | [phase, (lifecycle.parks | map(.id))]' \
    "$TEAM_HOME/ledger.jsonl"
}

@test "a resumed names what it ends, and one the fold would not end, or a second held, is warned and then refused" {
  opened_task T14
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 resumed
  assert_equal "$output" "team-log: resumed needs id=<a standing park>, all=true or brief=<brief>; team-state T14 lists the standing parks"
  run_bin -1 team-log T14 resumed all=false
  assert_equal "$output" "team-log: resumed needs id=<a standing park>, all=true or brief=<brief>; team-state T14 lists the standing parks"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team-log T14 resumed all=true
  run_bin -0 team-log T14 resumed brief=brief-merge-base
  assert_equal "$(logged_after 2)" '{"task":"T14","event":"resumed","all":true}
{"task":"T14","event":"resumed","brief":"brief-merge-base"}'
  # Daniel's hold, a typed wait on an ask, then each resumed or held the fold would not take.
  printf '%s\n' \
    '{"ts":"2026-01-01T00:01:00Z","task":"T14","event":"held","cause":"daniel-hold","discord_message":"1564000000000000020","reason":"hold"}' \
    '{"ts":"2026-01-01T00:02:00Z","task":"T14","event":"asked","id":"door","text":"Which door?"}' \
    '{"ts":"2026-01-01T00:03:00Z","task":"T14","event":"waiting","on":"Daniel","cause":"ask","ask":"door","reason":"ask door"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  local note="(logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)"
  local hold="held-1 is Daniel's hold, which only a resumed with discord_message, Daniel's word, lifts"
  local again="T14 is on Daniel's hold already: held-1 since 2026-01-01T00:01:00Z"
  local none="T14 has no standing park blocked-1; its standing parks: held-1, waiting-1"
  local ask="waiting-1 is the wait on ask door, which ends when the ask is answered (team-answer), not with a resumed"
  with_lifecycle_from null
  run_bin -0 --separate-stderr team-log T14 resumed id=held-1
  assert_equal "$stderr" "team-log: lifecycle: $hold $note"
  run_bin -0 --separate-stderr team-log T14 held discord_message=1567157155797139609 reason=again
  assert_equal "$stderr" "team-log: lifecycle: $again $note"
  run_bin -0 --separate-stderr team-log T14 resumed id=blocked-1
  assert_equal "$stderr" "team-log: lifecycle: $none, held-2 $note"
  run_bin -0 --separate-stderr team-log T14 resumed id=waiting-1
  assert_equal "$stderr" "team-log: lifecycle: $ask $note"
  # Each was logged, and the fold ended none of them: the hold and the wait stand.
  assert_equal "$(T14_state)" '["held",["held-1","waiting-1","held-2"]]'
  # From a time before them, each is refused and nothing is logged; Daniel's word lifts the hold.
  cp "$BATS_TEST_TMPDIR/before.jsonl" "$TEAM_HOME/ledger.jsonl"
  with_lifecycle_from 2026-01-01T00:00:00Z
  run_bin -1 team-log T14 resumed id=held-1
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $hold"
  run_bin -1 team-log T14 held discord_message=1567157155797139609 reason=again
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $again"
  run_bin -1 team-log T14 resumed id=blocked-1
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $none"
  run_bin -1 team-log T14 resumed id=waiting-1
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $ask"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  run_bin -0 --separate-stderr team-log T14 resumed id=held-1 discord_message=1567157155797139610
  assert_equal "$stderr" ""
  assert_equal "$(T14_state)" '["planning",["waiting-1"]]'
}
