#!/usr/bin/env bats
# team-log: recording a hand-written event against the ledger contract, and checking a ledger.

load helpers/common

setup() {
  sandbox
  discord_stub
  CONTRACT=$REPO_ROOT/bin/lib/ledger-contract.json
  STRICT_FROM=$(jq -r .strict_from "$CONTRACT")
}

# The ledger's lines without their ts, one per line.
ledger_without_ts() {
  jq -c 'del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# A Discord message id sent a minute from now, Daniel's message in #coordinator on the stub
# Discord the setup started, its low bits a count of the calls so each is its own: soon
soon() {
  local count=$BATS_TEST_TMPDIR/soon-count n=0
  [[ ! -e $count ]] || n=$(<"$count")
  echo $((n + 1)) >"$count"
  local id=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22 | n))
  daniel_said "$id"
  echo "$id"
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

# A thread of the task, as teamd logs it: thread <task> <id>
thread() {
  jq -cn --arg task "$1" --arg id "$2" '{ts: (now | todate), task: $task, event: "conversation", conversation: $id}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# The refusal of a merge word or a plan approval whose message is no message's id:
# ask_in_thread <message> <task>
ask_in_thread() {
  printf '%s' "team-log: message $1 is not a Discord id: a word typed in the coordinator's session is a request, so post what you will do in $2's thread and give the id of Daniel's reply there"
}

# A message in a channel sent a minute from now, its id printed; <n> tells two apart:
# message_in <channel> <n> <author id>
message_in() {
  local id=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22 | $2))
  jq -n --arg id "$id" --arg c "$1" --arg a "$3" \
    '{id: $id, channel_id: $c, content: "yes", author: {id: $a, username: "daniel"}}' >"$DISCORD_STUB_DIR/message-$1-$id.json"
  printf '%s\n' "$id"
}

HEAD_A=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
URL=https://github.com/owner/proj/pull/12

# T7 in proj (registry proj and conv), on feat/T7-x.
open_t7() {
  plan_registry
  opened T7 proj
}

# The ledger's lines after its first <n>, without their ts: logged_after <n>
logged_after() {
  tail -n +"$(($1 + 1))" "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)'
}

# The ruling that the coordinator's plan approval needs first, each worded alone: plan_ruling <task>
plan_ruling() {
  PLAN_RULINGS=$((${PLAN_RULINGS:-0} + 1))
  run_bin -0 team-log "$1" ruling on=plan level=minor "what=Approve the plan ($PLAN_RULINGS)" 'why=It is small' 'cost=A fix round'
}

# Logs the event and checks the events it added, one compact JSON object per line without ts:
# logs_events <expected> <team-log arguments after the task>...
logs_events() {
  local expected=$1 before
  shift
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 team-log T7 "$@"
  assert_equal "$(logged_after "$before")" "$expected"
}

# Refuses the event with the given output, logging nothing: refuses_event <output> <team-log
# arguments after the task>...
refuses_event() {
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
conversation teamd conversation
interview-conversation teamd conversation
launch team-worker role session worktree toolkits
worktree-returned team-close project worktree
closed team-close archive returned kept
merged team-merge pr merge head by
queued team-merge url head
dequeued team-merge url head reason
trial-unmarked team-land url head trial reason since checks
trial-marked team-land url head trial
trial team-log act
history-rewritten team-clean-messages branch old_head head
gate-lane-cleared team-clean-messages branch head tag
caught-up team-catch-up url from head base
done team-log,teamd role session
ticket-done team-log,teamd ticket commits
question team-log,teamd role
asked team-log,teamd id text
answered team-log,teamd id answer
handoff team-assistant id kind from state
ran team-run-approved id exit
pre-merge-check team-merge url head command exit
plan-approved team-log,teamd by
plan-approval-withdrawn team-log message
paused team-log,team-worker,team-timers,teamd reason
blocked team-log,teamd reason
denied team-log,denial-log,content-scan,reply-scan,teamd role what why
held team-log reason
waiting team-log on reason
resumed team-log,team-timers,teamd
pr team-log,teamd url head
review team-log verdict head
gate-run team-log,teamd run head outcome
ci team-log url head outcome
ci-rerun team-log url head check run job
merge-approved teamd url message
merge-preapproved team-log project ask message scope
merge-preapproval-withdrawn team-log project message
merge-standing team-log project message channel
merge-standing-withdrawn team-log project message channel
merge-default-withdrawn team-log scope message channel
merge-default-restored teamd scope message channel
merge-delegated teamd message channel
merge-delegation-withdrawn team-log,team-merge message channel
merge-breaker-tripped team-merge scope url merge merged_at revert reverted_at
merge-word-refused team-merge url head word reasons
branch-renamed team-log,teamd project branch
failed team-log,teamd reason
retro-schedule teamd every_hours message
architecture-schedule teamd every_hours message
retro-change team-log retro proposals
ruling team-log on what why cost level
stowing team-stow machine cause roles
stowed team-stow machine worktrees roles
stow-failed team-stow machine reason
stow-step-failed team-stow machine step reason
worktree-moved team-open project branch from worktree machine
injection team-log,teamd role source text
rehome-failed team-resume project branch machine reason
rehomed team-open project branch worktree machine
walk team-ui state
walk-message team-thread,team-ui
attachment-posted teamd conversation_kind conversation message file
attachment-retracted teamd conversation_kind conversation message
effect-claimed teamd effect target key
effect-settled teamd effect target key outcome
item-opened teamd item kind owes waits text
item-surfaced teamd item place messages
item-reminded teamd item message
item-expired teamd item
item-closed teamd item reason
item-numbered teamd item number
inbox-posted teamd place messages items
word-voided teamd word reason
word-deferred teamd word reason
word-confirmed teamd word
proposal-proposed teamd proposal kind project summary priority size body
proposal-amended teamd proposal
proposal-approved teamd proposal by
proposal-opened teamd proposal
proposal-dropped teamd proposal reason
proposal-expired teamd proposal
queue-reviewed team
finding-recorded teamd finding proposal note design
finding-triaged teamd finding fate
finding-expired teamd finding
consulted teamd outcome mode session
consult-cited teamd record recommends by
ledger-accepted teamd machine epoch anchor ledger
preference teamd id state
TABLE
  )
  actual=$(jq -r '.kinds | to_entries[] | [.key, ([.value.writer] | flatten | join(",")), (.value.required | keys_unsorted[])] | join(" ")' "$CONTRACT")
  assert_equal "$actual" "$expected"
  assert_equal "$(jq -c '.kinds.launch.optional' "$CONTRACT")" '{"project":"string","branch":"string","machine":"string","category":"string","model":"string","model_from":["task","launch","config","registry","settings","default"],"effort":"string","effort_from":["config","settings","default"],"subagent_model":"string","subagent_effort":"string","request":"string","message":"id","brief":"string","template":"string","admission":"string","past_ask":"array","ticket":"string","autocompact":"string","autocompact_arm":"string","rescue":"boolean","tickets":"number"}'
  assert_equal "$(jq -c '.kinds.review.required.verdict' "$CONTRACT")" '["pass","findings"]'
  assert_equal "$(jq -c '.kinds.answered.optional' "$CONTRACT")" '{"message":"id","item":"number","act_key":"string"}'
  assert_equal "$(jq -c '.kinds.asked.optional' "$CONTRACT")" '{"message":"id","script":"string","sha256":"string","tickets":"array"}'
  assert_equal "$(jq -c '.kinds.ran.required' "$CONTRACT")" '{"id":"string","exit":"number"}'
  assert_equal "$(jq -c '.kinds.done.optional' "$CONTRACT")" '{"report":"string","report_chars":"number","relay":"id","review":"object","target":"string","report_id":"string","report_kind":["question","blocked","allowed-way","need-toolkit","paused","failed","injection","ticket-done","review-ready","merged-base","pr","verdict","gate","done"],"report_session":"string"}'
  assert_equal "$(jq -c '.kinds.question | [.optional, .one_of]' "$CONTRACT")" '[{"text":"string","chars":"number","message":"id","report_id":"string","report_kind":["question","blocked","allowed-way","need-toolkit","paused","failed","injection","ticket-done","review-ready","merged-base","pr","verdict","gate","done"],"report_session":"string"},[["text","chars"]]]'
  assert_equal "$(jq -c '[.kinds[] | (.required, .optional // {}) | to_entries[] | select(.key | IN("conversation", "message", "channel")) | .value] | unique' "$CONTRACT")" '["id"]'
  assert_equal "$(jq -c '[.kinds.waiting, .kinds.blocked, .kinds.paused, .kinds.held | .optional.since]' "$CONTRACT")" '["string","string","string","string"]'
  # Each park kind's cause, its choices bin/lib/lifecycle.json's causes of the kind, and the fields
  # beside it: Daniel's message on a held, the ask on a waiting, the worker on a blocked and a
  # paused.
  assert_equal "$(jq -c '[.kinds.held, .kinds.waiting, .kinds.blocked, .kinds.paused | .optional | del(.since)]' "$CONTRACT")" \
    '[{"cause":["daniel-hold"],"message":"id","head":"string"},{"cause":["ask","daniel","outside"],"ask":"string"},{"cause":["task","worker","denial"],"role":"string","session":"string","report_id":"string","report_kind":["question","blocked","allowed-way","need-toolkit","paused","failed","injection","ticket-done","review-ready","merged-base","pr","verdict","gate","done"],"report_session":"string"},{"cause":["worker","room","stow","coordinator-hold","offline","limit","machine","shutdown"],"role":"string","session":"string","brief":"string","report_id":"string","report_kind":["question","blocked","allowed-way","need-toolkit","paused","failed","injection","ticket-done","review-ready","merged-base","pr","verdict","gate","done"],"report_session":"string"}]'
  assert_equal "$(jq -c '[.kinds.closed.required[]]' "$CONTRACT")" '["array","array","array"]'
  assert_equal "$(jq -c '.kinds["merge-preapproved"].required' "$CONTRACT")" '{"project":"string","ask":"string","message":"id","scope":"array"}'
  assert_equal "$(jq -c '[.kinds["merge-standing", "merge-standing-withdrawn"].required]' "$CONTRACT")" \
    '[{"project":"string","message":"id","channel":"id"},{"project":"string","message":"id","channel":"id"}]'
  assert_equal "$(jq -c '[.kinds["merge-default-withdrawn", "merge-default-restored"] | [.required, .push]]' "$CONTRACT")" \
    '[[{"scope":"string","message":"id","channel":"id"},true],[{"scope":"string","message":"id","channel":"id"},true]]'
  assert_equal "$(jq -c '.kinds.review.optional' "$CONTRACT")" '{"agent_review":"string","sent_back":"numbers","findings":"object","change":"numbers","before":"numbers","design":"numbers","user":"numbers","guarded":"array","widening":"numbers","checks":"array","memory":"string","report":"string"}'
  assert_equal "$(jq -c '.kinds.merged.optional.approval' "$CONTRACT")" '["head","default","plan","standing"]'
  assert_equal "$(jq -c '.kinds.walk.required.state' "$CONTRACT")" '["on","off"]'
  assert_equal "$(jq -c '[.kinds.ci | .required.outcome, .optional]' "$CONTRACT")" '[["passed","failed","infrastructure","pending","conflict"],{"failed":"array","look":"boolean"}]'
  assert_equal "$(jq -c '.kinds["ci-rerun"].required' "$CONTRACT")" '{"url":"string","head":"string","check":"string","run":"digits","job":"digits"}'
  assert_equal "$(jq -c '.kinds["plan-approved"] | [.required, .optional]' "$CONTRACT")" \
    '[{"by":["Daniel","coordinator"]},{"ask":"string","message":"id","plan":"object","scope":"array","parallel":"string","act_key":"string"}]'
  # A kind's own note, a finding's, stands in place of the free text every other kind takes.
  assert_equal "$(jq -c 'include "ledger"; include "upcast"; [.kinds["finding-recorded", "finding-triaged"] | field_types(.).note]' \
    -L "$REPO_ROOT/bin/lib" "$CONTRACT")" '[["change","before"],"string"]'
  [[ $STRICT_FROM =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "--help prints the header and the contract as a table" {
  run_bin -0 team-log --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-log")"
  assert_contains "$output" "Ledger contract, strict from $STRICT_FROM"
  # The forms a list and an object take and the whole numbers' type.
  assert_contains "$output" "Usage: team-log T<n> <event> [key=value | key-file=<path>]...
       team-log --check [<file>]
       team-log --check-lifecycle [<file>]"
  grep -Eq 'a comma list \(commits=a0017cce,9e0e3990' <<<"$output"
  grep -Eq 'none is the empty list' <<<"$output"
  grep -Eq 'key:value pairs separated by commas$' <<<"$output"
  grep -Eq '^ *\(findings=blocking:0,correctness:1' <<<"$output"
  grep -Eq 'numbers \(a list of whole numbers\)' <<<"$output"
  [[ $output != *--fix-sent-back* ]]
  # The checks wait's two kinds, by their forms and their rows.
  assert_contains "$output" "team-log T<n> ci url=<url> head=<sha> outcome=<passed|failed|infrastructure|pending>
    [failed=<JSON array>] [look=true]"
  assert_contains "$output" "team-log T<n> ci-rerun url=<url> head=<sha> check=<name> run=<id> job=<id>"
  grep -Eq '^  ci +team-log +url, head, outcome \(passed\|failed\|infrastructure\|pending\|conflict\); optional failed \(list\), look \(boolean\)  \(.*\)$' <<<"$output"
  grep -Eq '^  ci-rerun +team-log +url, head, check, run \(digits\), job \(digits\)  \(.*\)$' <<<"$output"
  local kind
  for kind in $(jq -r '.kinds | keys_unsorted[]' "$CONTRACT"); do
    grep -Eq "^  $kind +[a-z-]+(, [a-z-]+)* " <<<"$output" || {
      echo "no row for $kind" >&2
      return 1
    }
  done
  grep -Eq '^  opened +team-open +project, path, type, title, branch, base, base_sha, worktree; optional story, builder_model, builder_setup \(sonnet\|opus\|lead\), caused_by, message \(id\), channel \(id\)  \(story is the backlog story .*team-merge marks done; builder_model is the task.s builder model, .*default .*; message and channel, on a task of the path topic or optimize alone, are door.s references to Daniel.s message asking for the task .*\)$' <<<"$output"
  grep -Eq '^  review +team-log +verdict \(pass\|findings\), head; optional agent_review, sent_back \(list of whole numbers\), findings \(object\), change \(list of whole numbers\), before \(list of whole numbers\), design \(list of whole numbers\), user \(list of whole numbers\), guarded \(list\), widening \(list of whole numbers\), checks \(list\), memory, report  \(verdict: findings whenever sent_back names a finding, whatever the reviewer.s word, .*sent_back: the numbers of the findings sent back .*findings: the count of each kind.*change: the numbers of the plain notes on lines the PR adds or changes.*before: the numbers of the plain notes .*design: the numbers of the plain notes that name a design smell, each in change or before, queued with the review'"'"'s notes, held where the project'"'"'s design_watch or notes_look is true, for the architecture review'"'"'s triage or the notes look, and never sent back; empty or absent for none; user: the numbers of the plain notes about a fault a user of the product would hit, .*; guarded: the guarded areas.*widening: the numbers of the new findings that sit in what the last fix added for an earlier finding, so reverting that fix would end them, as a rereview marks them; empty for none; checks: the exact commands of the PR body.s check boxes .*team-merge runs on the word that merges the head; empty or absent for none; memory: the file in the task directory of the memories.*; report: the id of the reviewer'"'"'s verdict report the review was handed on from .*\)$' <<<"$output"
  local retired
  for retired in merge-preapproved merge-preapproval-withdrawn merge-standing merge-standing-withdrawn; do
    grep -Eq "^  $retired +team-log +.*; pushed at once  \\(Retired \\(T276\\): .*team-log refuses a new one.*\\)$" <<<"$output"
  done
  grep -Eq '^  merge-default-withdrawn +team-log +scope, message \(id\), channel \(id\); pushed at once  \(Daniel withdrew the default merge word.*task, the task the line is logged under.*the latest of the two whose scope covers it .*decides.*\)$' <<<"$output"
  grep -Eq '^  merge-default-restored +teamd +scope, message \(id\), channel \(id\); optional act_key; pushed at once  \(Daniel gave the default merge word back.*teamd appends it for team word log once its verifier reads the message there as Daniel.s, unedited, and so does team-merge before it acts.*\)$' <<<"$output"
  grep -Eq '^  merged +team-merge +pr \(number\), merge, head, by; optional .*approval \(head\|default\|plan\|standing\), carried, delegation \(id\), phases_left \(list of whole numbers\), check_run \(number\); pushed at once  \(approval: .*\)$' <<<"$output"
  grep -Eq '^  gate-run +team-log, teamd +run, head, outcome \(pushed\|red\|aborted\|stopped-green\); optional cause \(review\|notes\|gate-finding\|load\|tooling\|base-merge\|other\), minutes \(object\), approved \(list\), report_id, report_kind \(question\|blocked\|allowed-way\|need-toolkit\|paused\|failed\|injection\|ticket-done\|review-ready\|merged-base\|pr\|verdict\|gate\|done\), report_session  \(.*approved the ids of the parks the builder approved itself.*\)$' <<<"$output"
  grep -Eq '^  closed +team-close +archive \(list\), returned \(list\), kept \(list\); optional conversations \(list\); pushed at once  \(.*legacy.*conversations: door.s references to the task.s conversations .*bin/lib/threads\.sh.*\)$' <<<"$output"
  grep -Eq '^  walk-message +team-thread, team-ui +-; optional message \(id\)  \(a message of Daniel.s on the walk that is on.*never its words.*\)$' <<<"$output"
  grep -Eq '^  walk +team-ui +state \(on\|off\); optional conversation_kind \(interview\), reseeded \(id\), reseeded_port \(number\)  \(a manual QC walk of the task.*team-ui --walk.*\)$' <<<"$output"
  grep -Eq '^  merge-approved +teamd +url, message \(id\); optional head, item \(number\), act_key; pushed at once  \(.*team-log requires head of every new line.*\)$' <<<"$output"
  grep -Eq '^  launch +team-worker +role \(coordinator\|assistant\|assistant-read\|planner\|builder\|reviewer\|ops\|topic\), session, worktree, toolkits \(list\); optional project, branch, machine, category, model, model_from \(task\|launch\|config\|registry\|settings\|default\), effort, effort_from \(config\|settings\|default\), subagent_model, subagent_effort, request, message \(id\), brief, template, admission, past_ask \(list\), ticket, autocompact, autocompact_arm, rescue \(boolean\), tickets \(number\)  \(request is the link to Daniel.s message, on an ops launch, and message a door.s reference to it, a message no other ops launch ran on \(team-worker refuses one that did\), which only an ops launch carries; category is the session.s category in the team home.s models.toml .*; model is the model the session was launched on, and model_from where it came from: .*config \(the line of models.toml for its category.*; effort is the effort the session was launched on, and effort_from where it came from: config .*; autocompact is the auto-compaction window the builder launched with .*; autocompact_arm is the arm of that trial the builder ran in, which only a launch made during the trial carries; admission is the id of the capacity admission the launch was made on \(team-capacity admit.s first line\), absent on T0, ops and a launch from before 2026-11-11; past_ask is the ids of the open asks the launch went past \(team-worker --past-ask\), which then park nothing, absent when it names none; ticket is the two-digit number of the ticket whose ticket worktree a builder launched in .*\)$' <<<"$output"
  grep -Eq '^  answered +team-log, teamd +id, answer; optional message \(id\), item \(number\), act_key; pushed at once  \(Daniel.s answer to the asked of its id; .*never logged twice for one ask; item: .*team answer --item alone\)$' <<<"$output"
  grep -Eq '^  asked +team-log, teamd +id, text; optional message \(id\), script, sha256, tickets \(list\)  \(a decision put to Daniel, which parks the task by itself until it is answered .*script and sha256: .*together.*team-run-approved.*tickets: .*team ask --tickets.*\)$' <<<"$output"
  grep -Eq '^  ran +team-run-approved +id, exit \(number\); pushed at once  \(.*\)$' <<<"$output"
  grep -Eq '^  waiting +team-log +on, reason; optional cause \(ask\|daniel\|outside\), ask, since  \(.*cause: why, .*daniel when on is Daniel.*\)$' <<<"$output"
  grep -Eq '^  resumed +team-log, team-timers, teamd +-; optional id, all \(boolean\), message \(id\), brief, week_back \(boolean\), act_key +\(ends standing parks, by bin/lib/lifecycle.json.s causes: id, .*all true, .*brief alone, .*ends none; .*\)$' <<<"$output"
  grep -Eq '^  blocked +team-log, teamd +reason; optional cause \(task\|worker\|denial\), role, session, since, report_id, report_kind \(question\|blocked\|allowed-way\|need-toolkit\|paused\|failed\|injection\|ticket-done\|review-ready\|merged-base\|pr\|verdict\|gate\|done\), report_session  \(.*since: when the park began, when it is logged after the fact\)$' <<<"$output"
  grep -Eq '^  held +team-log +reason; optional cause \(daniel-hold\), message \(id\), head, since  \(Daniel.s hold on the task; .*\)$' <<<"$output"
  grep -Eq '^  paused +team-log, team-worker, team-timers, teamd +reason; optional cause \(worker\|room\|stow\|coordinator-hold\|offline\|limit\|machine\|shutdown\), role, session, brief, since, report_id, report_kind \(question\|blocked\|allowed-way\|need-toolkit\|paused\|failed\|injection\|ticket-done\|review-ready\|merged-base\|pr\|verdict\|gate\|done\), report_session  \(.*\)$' <<<"$output"
  grep -Eq '^  denied +team-log, denial-log, content-scan, reply-scan, teamd +role, what, why; optional session, way, report_id, report_kind \(question\|blocked\|allowed-way\|need-toolkit\|paused\|failed\|injection\|ticket-done\|review-ready\|merged-base\|pr\|verdict\|gate\|done\), report_session  \(a denial the worker went past .*parks nothing and clears nothing.*a denial that stops the work is a blocked; denial-log, every worker.s PermissionDenied hook, .*never the tool.s input; content-scan and reply-scan, the outbound content scanner.s fronts, .*never the post.s text\)$' <<<"$output"
  grep -Eq '^  retro-schedule +teamd +every_hours \(number\), message \(id\); optional act_key; pushed at once  \(.*every_hours 0 stops.*\)$' <<<"$output"
  grep -Eq '^  architecture-schedule +teamd +every_hours \(number\), message \(id\); optional act_key; pushed at once  \(Daniel.s word on how often an architecture review runs, .*read by bin/lib/architecture .*every_hours 0 stops the architecture reviews, the Rust steps. included\)$' <<<"$output"
  grep -Eq '^  retro-change +team-log +retro, proposals  \(the task it is logged on builds those proposals of retro T<m>, or, logged on T<m> itself, records were changed in place for them; .*team-retro digest.*\)$' <<<"$output"
  grep -Eq '^  ruling +team-log +on \(question\|plan\|past-ask\|other\), what, why, cost, level \(trivial\|minor\|major\); optional ref  \(a decision the team takes on Daniel.s behalf, .*trivial: if wrong, it is undone inside the task before its merge, by a fix round or the review, and nothing outside the PR changes; minor: if wrong, it costs a follow-up task, a fix after the merge or some of Daniel.s time, and can be undone; major: if wrong, it costs more than a day.s work, or reaches production, users. data, money, security or another project; .*listed for Daniel in the merge ask, the close post and the digest unless trivial.*\)$' <<<"$output"
  grep -Eq '^  injection +team-log, teamd +role, source, text; optional report_id, report_kind \(question\|blocked\|allowed-way\|need-toolkit\|paused\|failed\|injection\|ticket-done\|review-ready\|merged-base\|pr\|verdict\|gate\|done\), report_session  \(.*never the personal details.*\)$' <<<"$output"
  grep -Eq '^  stowed +team-stow +machine, worktrees \(list\), roles \(list\); optional sessions \(list\), cause \(level\|handoff\)  \(one per task team-stow stows, every open task at a handoff .*unfinished_roles.*\)$' <<<"$output"
  grep -Eq '^  stowing +team-stow +machine, cause \(level\|handoff\), roles \(list\)  \(a stow of the task under way on machine, logged by team-stow --begin .*stands until the task.s stowed or stow-failed, or a launch.*\)$' <<<"$output"
  grep -Eq '^  stow-failed +team-stow +machine, reason  \(a stow of the task under way .*the run stopped: <its last error line>.*read as stowed with the stowing.s roles.*\)$' <<<"$output"
  grep -Eq '^  rehome-failed +team-resume +project, branch, machine, reason; optional ticket  \(.*stands until a later opened, worktree-added, worktree-moved, rehomed or worktree-returned.*\)$' <<<"$output"
  assert_equal "$(stub_calls curl)$(stub_calls gh)" ""
}

# teamd reruns the inbox's rules in the background on an append of a kind the contract marks inbox,
# 30 seconds or more after its last such run (keep in crates/teamd/src/inbox.rs), so the test reads
# the inbox on request.
@test "an event of a kind the contract marks inbox changes the inbox teamd keeps, and team-log writes no waiting.md" {
  opened_task T14
  run_bin -0 --separate-stderr team-log T14 failed reason="a crash"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-log T14 asked id=port text="Which port?"
  assert_equal "$stderr" ""
  [[ ! -e $TEAM_HOME/waiting.md ]]
  run_bin -0 team inbox
  assert_contains "$(cat "$TEAM_HOME/waiting.md")" "T14 port: Which port? <#1563000000000000000>"
  run_bin -0 --separate-stderr team-log T14 answered id=port answer=8080
  assert_equal "$stderr" ""
  run_bin -0 team inbox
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
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" '{"task":"T14","event":"resumed","all":true}'
}

@test "a ledger lock that cannot be opened refuses the event, naming the lock, with nothing appended" {
  opened_task T14
  mkdir "$TEAM_HOME/ledger.jsonl.lock"
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-log T14 resumed all=true
  assert_contains "$stderr" "team-log: could not append the event to the ledger under its lock: could not lock $TEAM_HOME/ledger.jsonl.lock: Is a directory (os error 21)"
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
  assert_equal "$(sed -n 3p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    '{"task":"T14","event":"review","verdict":"pass","head":"a1b2c3d","findings":{"blocking":0,"correctness":1,"security":0,"real-data":0,"note-change":2,"note-before":1},"change":[2,3],"before":[4],"guarded":[]}'
  assert_equal "$(sed -n 4p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" "$(sed -n 3p "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')"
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
  local message
  message=$(soon)
  list_everything
  run_bin -0 team-log T14 merge-approved url=https://github.com/Chan-Software-Services/agent-team/pull/5 message="$message" head=1234567
  assert_equal "$(logged_after 2 | jq -c 'select(.event != "inbox-posted") | del(.act_key)')" "$(
    cat <<LINES
{"task":"T14","event":"ticket-done","ticket":"12","commits":["1234567"]}
{"task":"T14","event":"pr","url":"https://github.com/Chan-Software-Services/agent-team/pull/5","head":"1234567","note":"true"}
{"task":"T14","event":"merge-approved","url":"https://github.com/Chan-Software-Services/agent-team/pull/5","message":{"door":"discord","id":"$message"},"head":"1234567"}
LINES
  )"
}

@test "a Discord id is stored as a string, declared or not, and so is any whole number of 16 digits or more" {
  opened_task T14
  run_bin -0 team-log T14 asked id=q1 text=Which? message=1564584780744491089
  run_bin -0 team-log T14 resumed all=true channel=1562486564871995482 ref=1565336870932582522 count=42 big=999999999999999
  assert_equal "$(logged_after 2)" "$(
    cat <<'LINES'
{"task":"T14","event":"asked","id":"q1","text":"Which?","message":{"door":"discord","id":"1564584780744491089"}}
{"task":"T14","event":"resumed","all":true,"channel":{"door":"discord","id":"1562486564871995482"},"ref":"1565336870932582522","count":42,"big":999999999999999}
LINES
  )"
  # A declared id is a string of digits: anything else is refused.
  run_bin -1 team-log T14 asked id=q2 text=Which? message=m1563
  assert_contains "$output" "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string"
  assert_equal "$(logged_after 2 | wc -l)" "2"
}

@test "a key or a kind in version 1's name is refused naming the new one, before anything is read, and nothing is logged" {
  opened_task T14
  printf '%s\n' 1564584780744491089 >"$BATS_TEST_TMPDIR/message"
  for given in "held reason=r discord_message=1564584780744491089:message=:discord_message=" \
    "merge-default-withdrawn scope=task message=1564584780744491089 discord_channel=$COORDINATOR:channel=:discord_channel=" \
    "held reason=r discord_message-file=$BATS_TEST_TMPDIR/message:message=:discord_message=" \
    "walk state=on thread=interview:conversation_kind=:thread=" \
    "closed threads=1563:conversations=:threads=" \
    "thread conversation=1563:conversation:thread" \
    "image-posted conversation=1563:attachment-posted:image-posted" \
    "walk-note:walk-message:walk-note"; do
    IFS=: read -r call new old <<<"$given"
    # shellcheck disable=SC2086 # the call is its words
    run_bin -1 team-log T14 $call
    assert_equal "$output" "team-log: takes $new ($old is version 1's name)"
  done
  assert_equal "$(logged_after 2)" ""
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
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl:5: message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a number
$TEAM_HOME/ledger.jsonl:6: message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a number
$TEAM_HOME/ledger.jsonl:7: message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string
$TEAM_HOME/ledger.jsonl: 3 of 7 lines break the ledger contract"
}

@test "every kind team-log writes is appended with its required fields and a note" {
  # The retired kinds, which team-log refuses, are left out; branch-renamed names a new branch of
  # the task's project that names the task; retro-change a retro Daniel answered;
  # a kind with one_of sets the first field of each (a question its text); a paused its cause, a
  # held or a trial Daniel's message and a resumed all=true, which team-log requires of each;
  # plan-approved the coordinator's, of the task's plan, and plan-approval-withdrawn, after it, its
  # withdrawal;
  # merge-default-withdrawn scope=task, and merge-default-restored, after it, gives it back. The
# granting words teamd writes for team-log's line (team word log) count as team-log's.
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
          elif .key == "on" and $k == "ruling" then "other"
          elif .key == "channel" then $coordinator
          else .value | if type == "array" then .[0] elif . == "array" then "[]" elif . == "number" or . == "digits" then "7" elif . == "id" then $soon else "x y" end end)"),
      (select($k == "merge-approved") | "head=a1b2c3d4"),
      (select($k == "paused") | "cause=limit"), (select($k == "held" or $k == "trial") | "message=\($soon)"),
      (select($k == "resumed") | "all=true"),
      (.kinds[$k].one_of // [] | .[] | "\(.[0])=x y")' "$CONTRACT")
    [[ $kind != merge-approved ]] || list_everything
    [[ $kind != plan-approved ]] || plan_ruling T14
    run_bin -0 team-log T14 "$kind" "${args[@]}" "note=why $kind"
    count=$((count + 1))
    assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '.event + " " + .note')" "$kind why $kind"
  done < <(jq -r '.kinds | to_entries[] | select(([.value.writer] | flatten | index("team-log")) or (.key | IN("merge-approved", "merge-default-restored", "merge-delegated", "retro-schedule", "architecture-schedule"))) | select(.value.retired | not) | .key' "$CONTRACT")
  assert_equal "$count" "31"
  check_passes_unchained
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
  assert_contains "$output" "retro-schedule needs message"
  run_bin -1 team-log T26 retro-schedule message=1563171945980370967
  assert_contains "$output" "retro-schedule needs every_hours"
  run_bin -1 team-log T26 retro-schedule every_hours=often message=1563171945980370967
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
  daniel_said 1563171945980370967
  daniel_said 1563171945980370999
  daniel_said 1563171945980371001
  run_bin -0 team-log T26 retro-schedule every_hours=48 message=1563171945980370967
  run_bin -0 team-log T26 retro-schedule every_hours=0 message=1563171945980370999
  run_bin -0 team-log T26 architecture-schedule every_hours=168 message=1563171945980371001
  run_bin -1 team-log T26 architecture-schedule every_hours=weekly message=1563171945980371001
  assert_contains "$output" "every_hours must be a number, got a string"
  assert_equal "$(logged_after 2 | jq -r '.act_key | sub("/[0-9a-f]{12}$"; "")')" "$(
    cat <<'KEYS'
retro-schedule/T26/1563171945980370967
retro-schedule/T26/1563171945980370999
architecture-schedule/T26/1563171945980371001
KEYS
  )"
  assert_equal "$(logged_after 2 | jq -c 'del(.act_key)')" "$(
    cat <<'LINES'
{"task":"T26","event":"retro-schedule","every_hours":48,"message":{"door":"discord","id":"1563171945980370967"}}
{"task":"T26","event":"retro-schedule","every_hours":0,"message":{"door":"discord","id":"1563171945980370999"}}
{"task":"T26","event":"architecture-schedule","every_hours":168,"message":{"door":"discord","id":"1563171945980371001"}}
LINES
  )"
  run_bin -0 team-log --check
}

@test "plan-approved takes the phases' caps as parallel, a cap from 1 to 3 per phase joined by commas, and refuses any other" {
  plan_task
  local task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task message
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  message=$(soon)
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$message" parallel=2
  echo "# the spec" >"$task_dir/spec.md"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2,1,3
  assert_equal "$(jq -c 'select(.event == "plan-approved") | {by, parallel}' "$TEAM_HOME/ledger.jsonl")" "$(
    cat <<'LINES'
{"by":"Daniel","parallel":"2"}
{"by":"coordinator","parallel":"2,1,3"}
LINES
  )"
  local before value
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for value in 4 0 2,4 "2, 1" "2," ,2 two 12 "[2]"; do
    run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message="$message" "parallel=$value"
    assert_equal "$output" "team-log: parallel takes a cap from 1 to 3 per phase joined by commas (parallel=2 or parallel=2,1), got '$value'"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team-log --check
}

@test "a second plan-approved by the same approver of the same files is taken when it adds, changes or drops the caps, and refused with the same caps" {
  plan_task
  local approved
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  # A cap added to the same files.
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2
  approved=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  # The same cap again is refused.
  plan_ruling T14
  run_bin -1 team-log T14 plan-approved by=coordinator parallel=2
  assert_equal "$output" "team-log: T14's plan is approved already by coordinator, at $approved, with the same files and caps, so a second approval means nothing"
  # A cap changed, then dropped, which returns the task to one ticket at a time.
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator parallel=2,1
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  plan_ruling T14
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_contains "$output" "with the same files and caps, so a second approval means nothing"
  assert_equal "$(jq -c 'select(.event == "plan-approved") | .parallel' "$TEAM_HOME/ledger.jsonl" | paste -sd ,)" 'null,"2","2,1",null'
  run_bin -0 team-log --check
}

# A retro task T<m> as team-open opens it, Daniel's answer to its proposals when given: a_retro
# <task> [answered]
a_retro() {
  jq -cn --arg task "$1" '{ts: (now | todate), task: $task, event: "opened", project: "agent-team", path: "retro",
    type: "research", title: "Retro", branch: "research/\($task)-retro", base: "dev", base_sha: "0123456", worktree: "/w/retro"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  [[ ${2:-} != answered ]] ||
    jq -cn --arg task "$1" '{ts: (now | todate), task: $task, event: "answered", id: "retro", answer: "1 and 3 yes, 2 no"}' \
      >>"$TEAM_HOME/ledger.jsonl"
}

# A worker's question report of the task, as teamd logs it: a_question <task> <report id>
a_question() {
  jq -cn --arg task "$1" --arg id "$2" '{ts: (now | todate), task: $task, event: "question", role: "builder",
    text: "which way?", report_id: $id, report_kind: "question", report_session: "s"}' >>"$TEAM_HOME/ledger.jsonl"
}

# An ask the task logged: an_ask <task> <id>
an_ask() {
  jq -cn --arg task "$1" --arg id "$2" '{ts: (now | todate), task: $task, event: "asked", id: $id, text: "ok?"}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

@test "a ruling is logged with each on, ref only on a question or a past ask, and checks against the contract" {
  opened T165 agent-team
  a_question T165 q-1
  an_ask T165 ask-1
  run_bin -0 team-log T165 ruling on=question ref=q-1 level=minor 'what=Use the existing helper' 'why=The spec names it' 'cost=A follow-up task'
  run_bin -0 team-log T165 ruling on=plan level=trivial 'what=Approve the plan' 'why=It is small' 'cost=A fix round'
  run_bin -0 team-log T165 ruling on=past-ask ref=ask-1 level=major 'what=Launch past the ask' 'why=It is idle' 'cost=Two days'
  run_bin -0 team-log T165 ruling on=other level=minor 'what=Take the default' 'why=Nobody named one' 'cost=Some of Daniel'"'"'s time'
  assert_equal "$(ledger_without_ts | grep '"ruling"')" "$(
    cat <<'LINES'
{"task":"T165","event":"ruling","on":"question","ref":"q-1","level":"minor","what":"Use the existing helper","why":"The spec names it","cost":"A follow-up task"}
{"task":"T165","event":"ruling","on":"plan","level":"trivial","what":"Approve the plan","why":"It is small","cost":"A fix round"}
{"task":"T165","event":"ruling","on":"past-ask","ref":"ask-1","level":"major","what":"Launch past the ask","why":"It is idle","cost":"Two days"}
{"task":"T165","event":"ruling","on":"other","level":"minor","what":"Take the default","why":"Nobody named one","cost":"Some of Daniel's time"}
LINES
  )"
  run_bin -0 team-log --check
}

@test "a ruling takes its text from files, and a file's one trailing newline is dropped" {
  opened T165 agent-team
  printf 'Answer from the file\n' >"$BATS_TEST_TMPDIR/what"
  run_bin -0 team-log T165 ruling on=other level=minor what-file="$BATS_TEST_TMPDIR/what" why=w cost=c
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .what)" "Answer from the file"
}

# A refused ruling whose <field> (what, why or cost) is <value>, the other two fine: ruling_text_is
# <field> <value>
ruling_text_is() {
  local -A text=([what]=a [why]=b [cost]=c)
  text[$1]=$2
  run_bin -1 team-log T165 ruling on=other level=minor "what=${text[what]}" "why=${text[why]}" "cost=${text[cost]}"
}

@test "a ruling's what, why and cost are refused empty, over 150 characters or on two lines, naming the field" {
  opened T165 agent-team
  local before long field
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  printf -v long '%0151d' 0
  for field in what why cost; do
    ruling_text_is "$field" "   "
    assert_contains "$output" "$field is empty: a ruling's what, why and cost are a short line each"
    ruling_text_is "$field" "$long"
    assert_contains "$output" "$field is 151 characters, over 150: a ruling's what, why and cost are a short line each"
    ruling_text_is "$field" $'one\ntwo'
    assert_contains "$output" "$field is on more than one line: a ruling's what, why and cost are a short line each"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  printf -v long '%0150d' 0
  run_bin -0 team-log T165 ruling on=other level=minor "what=$long" why=b cost=c
}

@test "a ruling on a question names a report id the task logged, and a ruling on a past ask an ask it logged" {
  opened T165 agent-team
  a_question T165 q-1
  an_ask T165 ask-1
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T165 ruling on=question level=minor what=a why=b cost=c
  assert_contains "$output" "on=question needs ref"
  run_bin -1 team-log T165 ruling on=question ref=q-9 level=minor what=a why=b cost=c
  assert_contains "$output" "ref q-9 names no question of T165: give the report id team-next named"
  a_question T166 q-9
  run_bin -1 team-log T165 ruling on=question ref=q-9 level=minor what=a why=b cost=c
  assert_contains "$output" "ref q-9 names no question of T165"
  run_bin -1 team-log T165 ruling on=past-ask level=minor what=a why=b cost=c
  assert_contains "$output" "on=past-ask needs ref"
  run_bin -1 team-log T165 ruling on=past-ask ref=ask-9 level=minor what=a why=b cost=c
  assert_contains "$output" "T165 logged no asked with id ask-9"
  an_ask T166 ask-9
  run_bin -1 team-log T165 ruling on=past-ask ref=ask-9 level=minor what=a why=b cost=c
  assert_contains "$output" "T165 logged no asked with id ask-9"
  assert_equal "$(grep -c '"ruling"' "$TEAM_HOME/ledger.jsonl")" 0
  # An asked of the task's, not a question's report id, is no question.
  run_bin -1 team-log T165 ruling on=question ref=ask-1 level=minor what=a why=b cost=c
  assert_contains "$output" "ref ask-1 names no question of T165"
}

@test "a ruling's ref is refused on a plan or other ruling, and its level and on must be one the contract names" {
  opened T165 agent-team
  a_question T165 q-1
  run_bin -1 team-log T165 ruling on=plan ref=q-1 level=minor what=a why=b cost=c
  assert_contains "$output" "a ruling's ref is only for on question or past-ask, not \"plan\""
  run_bin -1 team-log T165 ruling on=other ref=q-1 level=minor what=a why=b cost=c
  assert_contains "$output" "a ruling's ref is only for on question or past-ask, not \"other\""
  run_bin -1 team-log T165 ruling on=plan level=huge what=a why=b cost=c
  assert_contains "$output" "level must be one of trivial, minor, major"
  run_bin -1 team-log T165 ruling on=guess level=minor what=a why=b cost=c
  assert_contains "$output" "on must be one of question, plan, past-ask, other"
  run_bin -1 team-log T165 ruling on=plan level=minor what=a why=b
  assert_contains "$output" "ruling needs cost"
  assert_equal "$(grep -c '"ruling"' "$TEAM_HOME/ledger.jsonl")" 0
}

@test "a ruling logged twice is refused naming its time, and may be logged again after a plan approval or its withdrawal" {
  opened T165 agent-team
  run_bin -0 team-log T165 ruling on=plan level=minor what=a why=b cost=c
  local ts before
  ts=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T165 ruling on=plan level=minor what=a why=b cost=c
  assert_contains "$output" "T165 logged this ruling at $ts"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # Any one field apart makes it another ruling.
  run_bin -0 team-log T165 ruling on=plan level=major what=a why=b cost=c
  run_bin -0 team-log T165 ruling on=plan level=minor what=a why=b cost=d
  # A plan approval or a withdrawal starts the next one's own list of rulings.
  jq -cn '{ts: (now | todate), task: "T165", event: "plan-approved", by: "coordinator"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T165 ruling on=plan level=minor what=a why=b cost=c
  run_bin -1 team-log T165 ruling on=plan level=minor what=a why=b cost=c
  assert_contains "$output" "T165 logged this ruling at"
  jq -cn '{ts: (now | todate), task: "T165", event: "plan-approval-withdrawn", message: "1"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T165 ruling on=plan level=minor what=a why=b cost=c
}

@test "a ruling is refused on a closed task and on team" {
  opened T165 agent-team
  jq -cn '{ts: (now | todate), task: "T165", event: "closed", archive: [], returned: [], kept: []}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log T165 ruling on=other level=minor what=a why=b cost=c
  assert_contains "$output" "T165"
  assert_contains "$output" "closed"
  run_bin -2 team-log team ruling on=other level=minor what=a why=b cost=c
  assert_contains "$output" "task must look like T<n>"
}

@test "retro-change links a task to the approved proposals of a retro it builds, or of its own retro for records" {
  a_retro T150 answered
  opened T165 agent-team
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -0 team-log T165 retro-change retro=T150 'proposals=1, 3'
  run_bin -0 team-log T150 retro-change retro=T150 'proposals=2 and the SOP review'
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" "$(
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
  run_bin -1 team-log T14 merge-approved url=$five message=1563
  assert_contains "$output" "$five is not a PR of T14's pr events; it has none"
  assert_equal "$(logged_after 4)" ""
  run_bin -0 team-log T14 pr url=$five/ head=a1b2c3d
  run_bin -0 team-log T14 pr url=$seven head=e4f5a6b
  run_bin -0 team-log T13 pr url=https://github.com/owner/proj/pull/9 head=0a1b2c3
  run_bin -1 team-log T14 merge-approved url=https://github.com/owner/proj/pull/9 message=1563
  assert_contains "$output" "https://github.com/owner/proj/pull/9 is not a PR of T14's pr events:"
  assert_contains "$output" "  $five/"
  assert_contains "$output" "  $seven"
  run_bin -1 team-log T14 merge-approved pr=5 message=1563
  assert_contains "$output" "merge-approved needs url"
  assert_equal "$(logged_after 4 | wc -l)" "3"
  list_everything
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 merge-approved url=$seven/ message="$(soon)" head=e4f5a6b
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$five"$'\n'"$seven/"
}

@test "merge-approved names the head Daniel was asked on, one a pr event of its PR or a review since logged" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 pr url=$five head=0123456789abcdef0123456789abcdef01234567
  run_bin -0 team-log T14 pr url=https://github.com/owner/proj/pull/6 head=e4f5a6b
  run_bin -1 team-log T14 merge-approved url=$five message=1563
  assert_contains "$output" "merge-approved needs head, the full sha of the PR's head Daniel was asked on"
  run_bin -1 team-log T14 merge-approved url=$five message=1563 head=e4f5a6b7
  assert_equal "$output" "team-log: no logged head of $five begins with e4f5a6b7"
  run_bin -1 team-log T14 merge-approved url=$five message=1563 head=a1b2c3
  assert_equal "$(logged_after 2 | wc -l)" "3"
  list_everything
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=A1B2C3D4E5F60718293A4B5C6D7E8F9012345678
  run_bin -0 team-log T14 merge-approved url=$five/ message="$(soon)" head=0123456789abcdef0123456789abcdef01234567
  check_passes_unchained
}

@test "merge-approved may name a fix head a review logged after the PR's first pr event, with no pr event of its own" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 fix=b2c3d4e5f60718293a4b5c6d7e8f901234567890
  # A review before the PR's first pr event logs no head of it.
  run_bin -0 team-log T14 review verdict=pass head=c3d4e5f
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d
  run_bin -0 team-log T14 review verdict=pass head=$fix
  listed 20 "1 $five b2c3d4e"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$fix
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=c3d4e5f
  assert_contains "$output" "team-log: no logged head of $five begins with c3d4e5f"
}

@test "merge-approved's message must be sent no earlier than the first event that logged its head" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 fix=b2c3d4e5f60718293a4b5c6d7e8f901234567890
  # 1562661774950400000 is 2026-10-22T03:00:00Z; the review of the fix is logged now, later.
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d
  run_bin -0 team-log T14 review verdict=pass head=$fix
  local reviewed
  reviewed=$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts)
  run_bin -1 team-log T14 merge-approved url=$five message=1562661774950400000 head=$fix
  assert_equal "$output" "team-log: Discord message 1562661774950400000 was sent at 2026-10-22T03:00:00Z, before the review event that first logged head $fix at $reviewed, so it is not Daniel's word on that head"
  assert_equal "$(logged_after 2 | wc -l)" "2"
}

@test "a merge word logged again with the same url, head and message logs one line and answers as the first time" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 message
  run_bin -0 team-log T14 pr url=$five head=$HEAD_A
  list_everything
  message=$(soon)
  run_bin -0 team-log T14 merge-approved url=$five message="$message" head=$HEAD_A
  local first=$output
  run_bin -0 team-log T14 merge-approved url=$five message="$message" head=$HEAD_A
  assert_equal "$output" "$first"
  assert_equal "$(jq -c 'select(.event == "merge-approved") | del(.ts, .v, .writer, .prev, .act_key)' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg url $five --arg m "$message" --arg head $HEAD_A \
      '{task: "T14", event: "merge-approved", url: $url, message: {door: "discord", id: $m}, head: $head}')"
}

@test "team-log cannot write act_key, on a word's kind or any other" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5
  run_bin -0 team-log T14 pr url=$five head=$HEAD_A
  list_everything
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$HEAD_A act_key=forged
  assert_contains "$output" "act_key"
  run_bin -1 team-log T14 pr url=$five head=$HEAD_A act_key=forged
  assert_contains "$output" "act_key"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "soon gives a new message id on each call, also within one second" {
  local first second
  first=$(soon)
  second=$(soon)
  [[ $first != "$second" ]]
}

# PR #5 of agent-team, under the owner it moved from and the one it moved to
# (bin/lib/repo-moves.json).
OLD_FIVE=https://github.com/chanjdaniel/agent-team/pull/5
NEW_FIVE=https://github.com/Chan-Software-Services/agent-team/pull/5

@test "a url under a moved repo's old owner is logged under the new one, and one under the new as given, for pr, ci, ci-rerun and merge-approved" {
  opened_task T14
  local head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 url
  listed 20 "1 $NEW_FIVE a1b2c3d"
  for url in $OLD_FIVE https://github.com/ChanJDaniel/Agent-Team/pull/5 $NEW_FIVE; do
    run_bin -0 team-log T14 pr "url=$url" head=$head
    run_bin -0 team-log T14 ci "url=$url" head=$head outcome=passed
    run_bin -0 team-log T14 ci-rerun "url=$url" head=$head check=test run=42 job=43
    run_bin -0 team-log T14 merge-approved "url=$url" message="$(soon)" head=$head
  done
  assert_equal "$(logged_after 2 | jq -r 'select(.event != "inbox-posted") | "\(.event) \(.url)"')" "$(for _ in 1 2 3; do
    printf '%s\n' "pr $NEW_FIVE" "ci $NEW_FIVE" "ci-rerun $NEW_FIVE" "merge-approved $NEW_FIVE"
  done)"
  # A repo no move names, and a name that only begins with a moved one, are logged as given.
  run_bin -0 team-log T14 pr url=https://github.com/chanjdaniel/agent-teamx/pull/5 head=$head
  run_bin -0 team-log T14 pr url=https://github.com/owner/proj/pull/5 head=$head
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" \
    "https://github.com/chanjdaniel/agent-teamx/pull/5"$'\n'"https://github.com/owner/proj/pull/5"
  check_passes_unchained
}

@test "merge-approved under either owner holds on a PR the ledger logged under the other, at a head its pr event logged" {
  opened_task T14
  opened_task T15
  local head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  # T14's PR was logged under the old owner before the move, as the real ledger holds it.
  jq -cn --arg url "$OLD_FIVE" --arg head "$head" '{ts: (now | todate), task: "T14", event: "pr", url: $url, head: $head}' \
    >>"$TEAM_HOME/ledger.jsonl"
  listed 20 "1 $NEW_FIVE a1b2c3d"
  run_bin -0 team-log T14 merge-approved url=$NEW_FIVE message="$(soon)" head=$head
  run_bin -0 team-log T14 merge-approved url=$OLD_FIVE/ message="$(soon)" head=$head
  assert_equal "$(tail -n 2 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$NEW_FIVE"$'\n'"$NEW_FIVE/"
  # T15's, logged under the new owner, takes Daniel's word under the old.
  run_bin -0 team-log T15 pr url=$NEW_FIVE head=$head
  run_bin -0 team-log T15 merge-approved url=$OLD_FIVE message="$(soon)" head=$head
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .url)" "$NEW_FIVE"
  # A head no pr event of the PR logged is refused under either owner, naming the PR under the new.
  run_bin -1 team-log T14 merge-approved url=$OLD_FIVE message="$(soon)" head=e4f5a6b
  assert_equal "$output" "team-log: no logged head of $NEW_FIVE begins with e4f5a6b"
}

# T14 opened in proj, with its worktree at $BATS_TEST_TMPDIR/wt holding the task directory
# .scratch/task, the plan written, and the registry naming proj: plan_task
plan_task() {
  local path=${1:-feature}
  plan_registry
  mkdir -p "$BATS_TEST_TMPDIR/wt/.scratch/task"
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt" --arg path "$path" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: "T14", event: "conversation", conversation: "1563000000000000000"},
      {ts: $ts, task: "T14", event: "opened", project: "proj", path: $path, type: "feat", title: "X",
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
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":{\"tasks/T14/plan.md\":\"$(sha "$TEAM_HOME/tasks/T14/plan.md")\"}}"
  echo "# the spec" >"$task_dir/spec.md"
  printf '%s\n' "bin/team-log" "" "  " "tests/" >"$task_dir/scope.txt"
  plan="{\"tasks/T14/plan.md\":\"$(sha "$TEAM_HOME/tasks/T14/plan.md")\",\".scratch/task/spec.md\":\"$(sha "$task_dir/spec.md")\",\".scratch/task/scope.txt\":\"$(sha "$task_dir/scope.txt")\"}"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":$plan,\"scope\":[\"bin/team-log\",\"tests/\"]}"
  # Daniel's names the ask it answers and their message.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  local message
  message=$(soon)
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$message"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev, .act_key)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"Daniel\",\"ask\":\"plan\",\"message\":{\"door\":\"discord\",\"id\":\"$message\"},\"plan\":$plan,\"scope\":[\"bin/team-log\",\"tests/\"]}"
  run_bin -0 team-log --check
  # The worktree the task moved to is the one read.
  mkdir -p "$BATS_TEST_TMPDIR/wt2/.scratch/task"
  echo "# the moved spec" >"$BATS_TEST_TMPDIR/wt2/.scratch/task/spec.md"
  jq -cn --arg wt "$BATS_TEST_TMPDIR/wt2" '{ts: (now | todate), task: "T14", event: "worktree-moved", project: "proj",
    branch: "feat/T14-x", from: "/w/old", worktree: $wt, machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[.plan | keys_unsorted, .scope]')" \
    '[["tasks/T14/plan.md",".scratch/task/spec.md"],null]'
}

@test "plan-approved by the coordinator is refused on an optimize task, whose plan only Daniel approves, logging nothing, and Daniel's is logged" {
  plan_task optimize
  local before message
  before=$(wc -c <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$stderr" "team-log: T14 is an optimize task, whose plan only Daniel approves: ask them with team ask T14 plan --file <question>, then team-log T14 plan-approved by=Daniel ask=<id> message=<id>"
  assert_equal "$(wc -c <"$TEAM_HOME/ledger.jsonl")" "$before"
  # The coordinator's form is checked first.
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator ask=plan
  assert_contains "$stderr" "the coordinator's approval takes no ask"
  # Daniel's approval is logged.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  message=$(soon)
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$message"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '.by')" Daniel
  run_bin -0 team-log --check
}

@test "plan-approved is refused, logging nothing, for a wrong by, Daniel's missing or bad ask or message, the coordinator's with either, a plan or scope given, a closed task and no plan" {
  plan_task
  plan_ruling T14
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
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel message="$(soon)"
  assert_equal "$output" "team-log: Daniel's approval names the ask it answers and their message: team-log T14 plan-approved by=Daniel ask=<id> message=<id>"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=other message="$(soon)"
  assert_equal "$output" "team-log: T14 logged no asked with id other, so the plan approval answers no ask of it"
  # 1562661774950400000 is 2026-10-22T03:00:00Z, before the ask logged now.
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message=1562661774950400000
  assert_equal "$output" "team-log: Discord message 1562661774950400000 was sent at 2026-10-22T03:00:00Z, before the asked plan at $asked, so it is not Daniel's answer to that ask"
  local message
  for message in 0 01563 15630000000000001234567; do
    run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message=$message
    assert_equal "$output" "$(ask_in_thread "$message" T14)"
  done
  run_bin -1 team-log T14 plan-approved by=coordinator ask=plan
  assert_equal "$output" "team-log: the coordinator's approval takes no ask, which only Daniel's names: team-log T14 plan-approved by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator message="$(soon)"
  assert_equal "$output" "team-log: the coordinator's approval takes no message, which only Daniel's names: team-log T14 plan-approved by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator 'plan={"tasks/T14/plan.md":"0"}'
  assert_equal "$output" "team-log: plan is recorded by team-log itself, from the plan's files and scope.txt: give by=Daniel ask=<id> message=<id>, or by=coordinator"
  run_bin -1 team-log T14 plan-approved by=coordinator scope=src/
  assert_equal "$output" "team-log: scope is recorded by team-log itself, from the plan's files and scope.txt: give by=Daniel ask=<id> message=<id>, or by=coordinator"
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
  run_bin -1 team-log T14 plan-approval-withdrawn message="$(soon)"
  assert_equal "$output" "team-log: T14 is closed, so it takes no plan-approval-withdrawn"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "plan-approved by Daniel answers a plan ask alone: plan, plan<n> or plan-<word>, and refuses any other id, logging nothing" {
  plan_task
  local before plan_id
  run_bin -0 team-log T14 asked id=q1 'text=Which store?'
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=Daniel ask=q1 message="$(soon)"
  assert_equal "$output" "team-log: q1 is not a plan ask (plan, plan<n> or plan-<word>), so the plan was not checked for its consult"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  for plan_id in plan plan2 plan-p5; do
    run_bin -0 team-log T14 asked id=$plan_id 'text=Approve the plan?'
    run_bin -0 team-log T14 plan-approved by=Daniel ask=$plan_id message="$(soon)"
    assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ask)" "$plan_id"
    run_bin -0 team-log T14 plan-approval-withdrawn message="$(soon)"
  done
}

@test "plan-approved refuses a task whose worktree is not on this machine, since its spec and scope.txt cannot be hashed" {
  plan_task
  plan_ruling T14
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
  plan_ruling T14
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
  plan_ruling T14
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14's plan is approved already by coordinator, at $approved, with the same files and caps, so a second approval means nothing"
  # Daniel's approval of the same files stands on its own, and a changed file is a new plan.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$(soon)"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message="$(soon)"
  assert_contains "$output" "team-log: T14's plan is approved already by Daniel, at "
  printf '%s\n' "src/" "docs/" >"$scope"
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$(soon)"
  assert_equal "$(jq -r 'select(.event == "plan-approved") | .by' "$TEAM_HOME/ledger.jsonl" | paste -sd ,)" "coordinator,Daniel,Daniel"
  # An approval logged before T276, with no plan, reads as the coordinator's and never as these
  # files.
  echo '{"ts":"2026-11-01T00:00:00Z","task":"T14","event":"plan-approved","by":"coordinator"}' >>"$TEAM_HOME/ledger.jsonl"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
}

@test "the coordinator's plan approval is refused with no on=plan ruling since the latest approval or withdrawal, logging nothing, and Daniel's needs none" {
  plan_task
  local before refusal
  refusal="team-log: the coordinator's plan approval is a ruling: log it first, team-log T14 ruling on=plan level=<trivial|minor|major> what=<what you approve> why=<why> cost=<what it costs if wrong>"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "$refusal"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # A question's or an other ruling is not the plan's.
  a_question T14 q-1
  run_bin -0 team-log T14 ruling on=question ref=q-1 level=minor what=a why=b cost=c
  run_bin -0 team-log T14 ruling on=other level=minor what=a why=b cost=c
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "$refusal"
  # An on=plan ruling lets it through, as before, with its plan files recorded.
  run_bin -0 team-log T14 ruling on=plan level=minor what=a why=b cost=c
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":{\"tasks/T14/plan.md\":\"$(sha "$TEAM_HOME/tasks/T14/plan.md")\"}}"
  # A rerun of the standing approval asks for no other ruling: it is refused as approved already.
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_contains "$output" "T14's plan is approved already by coordinator, at "
  assert_contains "$output" ", with the same files and caps, so a second approval means nothing"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The next approval needs a new ruling, though the plan changes.
  echo "# the spec" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "$refusal"
  # Daniel's own approval needs no ruling.
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$(soon)"
  run_bin -0 team-log --check
}

@test "after Daniel's withdrawal and re-approval, the coordinator's next plan approval takes a new on=plan ruling, one worded as the one before it" {
  plan_task
  local refusal
  refusal="team-log: the coordinator's plan approval is a ruling: log it first, team-log T14 ruling on=plan level=<trivial|minor|major> what=<what you approve> why=<why> cost=<what it costs if wrong>"
  run_bin -0 team-log T14 ruling on=plan level=minor what=a why=b cost=c
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-log T14 plan-approval-withdrawn message="$(soon)"
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$(soon)"
  echo "# the spec, changed" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  # The ruling before the withdrawal and Daniel's approval does not count.
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "$refusal"
  run_bin -0 team-log T14 ruling on=plan level=minor what=a why=b cost=c
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(jq -r 'select(.event == "plan-approved") | .by' "$TEAM_HOME/ledger.jsonl" | paste -sd ,)" "coordinator,Daniel,coordinator"
  run_bin -0 team-log --check
}

@test "plan-approval-withdrawn withdraws the approval standing, and only Daniel's approval may follow it" {
  plan_task
  run_bin -1 team-log T14 plan-approval-withdrawn message="$(soon)"
  assert_equal "$output" "team-log: T14 has no plan approval standing, so plan-approval-withdrawn withdraws nothing"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -1 team-log T14 plan-approval-withdrawn
  assert_contains "$output" "plan-approval-withdrawn needs message"
  run_bin -1 team-log T14 plan-approval-withdrawn message=01563
  assert_equal "$output" "team-log: message 01563 is not a Discord id"
  local message
  message=$(soon)
  run_bin -0 team-log T14 plan-approval-withdrawn message="$message"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"plan-approval-withdrawn\",\"message\":{\"door\":\"discord\",\"id\":\"$message\"}}"
  run_bin -1 team-log T14 plan-approval-withdrawn message="$(soon)"
  assert_equal "$output" "team-log: T14 has no plan approval standing, so plan-approval-withdrawn withdraws nothing"
  # Only Daniel approves again after their withdrawal: the coordinator alone never undoes it.
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 plan-approved by=coordinator
  assert_equal "$output" "team-log: T14's plan approval was withdrawn at $(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .ts) in Discord message $message, so only Daniel approves it again: team-log T14 plan-approved by=Daniel ask=<id> message=<id>"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The same files approved again by Daniel, after the withdrawal, are a new approval, and the
  # coordinator may approve a changed plan once Daniel's stands.
  run_bin -0 team-log T14 asked id=plan-again 'text=Approve the plan again?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan-again message="$(soon)"
  run_bin -0 team-log T14 plan-approval-withdrawn message="$(soon)"
  run_bin -0 team-log T14 asked id=plan-third 'text=Approve it once more?'
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan-third message="$(soon)"
  echo "# the spec, changed" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-log --check
}

@test "--check takes plan-approved in every shape the real ledger's lines have, and refuses a by but Daniel or coordinator" {
  # The six shapes of the 220 lines on 2026-11-11: coordinator's and Daniel's, each with and with
  # no note, and Daniel's with a message, as a string or a whole number.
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
    [merge-preapproved]="project=proj ask=plan message=$(soon) scope=src/"
    [merge-preapproval-withdrawn]="project=proj message=$(soon)"
    [merge-standing]="project=proj message=$(soon) channel=$COORDINATOR"
    [merge-standing-withdrawn]="project=all message=$(soon) channel=$COORDINATOR"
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
       message: "1563000000000000015", channel: "1563000000000000016"},
      {ts: $ts, task: "T15", event: "interview-conversation", conversation: "1563000000000000017"},
      {ts: $ts, task: "T14", event: "pr", url: $url, head: $head}' \
    --arg url "$URL" --arg head "$HEAD_A" >>"$TEAM_HOME/ledger.jsonl"
  # Even with a plan file and an ask in its records, a topic takes no approval.
  plan_md T15
  run_bin -0 team-log T15 asked id=plan 'text=Approve the plan?'
  local before kind
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  local -A args=(
    [plan-approved]="by=Daniel ask=plan message=$(soon)"
    [plan-approval-withdrawn]="message=$(soon)"
    [merge-approved]="url=$URL message=$(soon) head=$HEAD_A"
    [merge-preapproved]="project=proj ask=plan message=$(soon) scope=src/"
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
  listed 20 "1 $URL ${HEAD_A:0:7}"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-log T14 plan-approval-withdrawn message="$(soon)"
  run_bin -0 team-log T14 merge-approved url="$URL" message="$(soon)" head="$HEAD_A"
  run_bin -1 team-log T14 merge-preapproved project=proj ask=plan message="$(soon)" scope=src/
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
  run_bin -0 --separate-stderr team-log T14 merge-default-withdrawn scope=task message="$message" channel=1563000000000000001
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"merge-default-withdrawn\",\"scope\":\"task\",\"message\":{\"door\":\"discord\",\"id\":\"$message\"},\"channel\":{\"door\":\"discord\",\"id\":\"1563000000000000001\"}}"
  # A project the task's events never name, and every project, in #coordinator.
  run_bin -0 team-log T14 merge-default-withdrawn scope=conv message="$(soon)" channel=$COORDINATOR
  run_bin -0 team-log T14 merge-default-withdrawn scope=all message="$(soon)" channel=$COORDINATOR
  run_bin -0 team-log T14 merge-default-restored scope=all message="$(soon)" channel=$COORDINATOR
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
    run_bin -1 team-log T14 $kind scope=web message="$(soon)" channel=$COORDINATOR
    assert_equal "$output" "team-log: scope web is neither task, the task it is logged under, all, every project, nor a project projects.toml names: proj, conv"
    for message in 0 01566 15660000000000001234567 soon; do
      run_bin -1 team-log T14 $kind scope=proj message=$message channel=$COORDINATOR
      assert_equal "$output" "team-log: message $message is not a Discord id"
      run_bin -1 team-log T14 $kind scope=proj message="$(soon)" channel=$message
      assert_equal "$output" "team-log: channel $message is not a Discord id"
    done
    run_bin -1 team-log T14 $kind scope=proj message="$(soon)" channel=1563000000000000009
    assert_equal "$output" "team-log: channel 1563000000000000009 is neither #coordinator's channel, $COORDINATOR, nor T14's thread: it has none"
  done
  # The task's latest thread, never an earlier one or another task's.
  opened_task T14
  thread T14 1563000000000000001
  thread T14 1563000000000000002
  thread T15 1563000000000000003
  for kind in merge-default-withdrawn merge-default-restored; do
    for channel in 1563000000000000001 1563000000000000003; do
      run_bin -1 team-log T14 $kind scope=all message="$(soon)" channel=$channel
      assert_equal "$output" "team-log: channel $channel is neither #coordinator's channel, $COORDINATOR, nor T14's thread, 1563000000000000002"
    done
  done
  run_bin -1 team-log T14 merge-default-withdrawn message="$(soon)" channel=$COORDINATOR
  assert_contains "$output" "merge-default-withdrawn needs scope"
  run_bin -1 team-log T14 merge-default-withdrawn scope=proj channel=$COORDINATOR
  assert_contains "$output" "merge-default-withdrawn needs message"
  run_bin -1 team-log T14 merge-default-withdrawn scope=proj message="$(soon)"
  assert_contains "$output" "merge-default-withdrawn needs channel"
  assert_equal "$(default_events)" ""
  # A closed task's own PRs merge no more, so scope=task names nothing there; a project or all does.
  run_bin -0 team-log T14 merge-default-withdrawn scope=task message="$(soon)" channel=$COORDINATOR
  echo '{"ts":"2026-11-01T09:00:00Z","task":"T14","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for kind in merge-default-withdrawn merge-default-restored; do
    run_bin -1 team-log T14 $kind scope=task message="$(soon)" channel=$COORDINATOR
    assert_equal "$output" "team-log: T14 is closed, so scope=task names no PR it may still merge: name its project, or all"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 --separate-stderr team-log T14 merge-default-withdrawn scope=proj message="$(soon)" channel=$COORDINATOR
  assert_equal "$stderr" ""
}

@test "merge-default-restored needs a withdrawal standing that its scope covers, the latest that covers a PR deciding" {
  plan_registry "$(plan_project web)"
  opened_task T14
  opened_task T15
  opened T16 conv
  local said=(message="$(soon)" channel="$COORDINATOR") scope
  for scope in task proj all; do
    run_bin -1 team-log T14 merge-default-restored scope=$scope "${said[@]}"
    assert_equal "$output" "team-log: no withdrawal of the default word stands that scope=$scope of T14 covers, so merge-default-restored gives nothing back"
  done
  # A task's withdrawal: given back for that task, its project or all, never another task's or
  # project's.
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

@test "merge-default-restored gives back the default word a trip of the circuit breaker took from its project" {
  plan_registry
  opened_task T14
  local said=(message="$(soon)" channel="$COORDINATOR")
  jq -cn '{ts: (now | todate), task: "T14", event: "merge-breaker-tripped", scope: "proj", url: "https://github.com/owner/proj/pull/3",
    merge: "1111111111111111111111111111111111111111", merged_at: "2026-10-22T03:00:00Z",
    revert: "abcdef0123456789abcdef0123456789abcdef01", reverted_at: "2026-10-22T04:00:00Z"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 merge-default-restored scope=proj "${said[@]}"
  run_bin -1 team-log T14 merge-default-restored scope=proj "${said[@]}"
  assert_equal "$output" "team-log: no withdrawal of the default word stands that scope=proj of T14 covers, so merge-default-restored gives nothing back"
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
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    '{"task":"T14","event":"branch-renamed","project":"proj","branch":"feat/T14-x-fresh"}'
  # The latest one is the task's branch now: renaming it to itself is refused, back again is not.
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh
  assert_equal "$output" "team-log: feat/T14-x-fresh is already T14's branch for proj"
  run_bin -0 team-log T14 branch-renamed project=proj branch=feat/T14-x
  run_bin -0 team-log --check
}

@test "branch-renamed's replaces names one of the task's PRs, which the new branch's PR will replace" {
  opened T14 proj
  local five=https://github.com/Chan-Software-Services/agent-team/pull/5
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh "replaces=$five"
  assert_equal "$output" "team-log: replaces=$five is none of T14's PRs (its pr events), so no branch replaces it"
  run_bin -0 team-log T14 pr "url=$five" head=a1b2c3d
  run_bin -1 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh "replaces=${five/5/6}"
  assert_equal "$output" "team-log: replaces=${five/5/6} is none of T14's PRs (its pr events), so no branch replaces it"
  assert_equal "$(ledger_events | grep -c branch-renamed)" 0

  run_bin -0 team-log T14 branch-renamed project=proj branch=feat/T14-x-fresh "replaces=$five/"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T14\",\"event\":\"branch-renamed\",\"project\":\"proj\",\"branch\":\"feat/T14-x-fresh\",\"replaces\":\"$five/\"}"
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
  # Named beside the before notes, and sent back with the blocking finding as the coordinator gives
  # them.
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
  local verdict="team-log: T14's review counts no blocking, correctness, security or real-data finding, so it is a pass: ask the reviewer to report a pass (and, where it sets agent-review itself, success)"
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
  # A design note is queued, held for the architecture review only where design_watch is true, and
  # never sent back.
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=3,5 sent_back=1,3
  assert_equal "$output" "team-log: sent_back names design note 3: a design note is queued with the notes of its review, held for the architecture review where design_watch is true for the project, and never sent back to the builder"
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=3,5 sent_back=1,3,5
  assert_equal "$output" "team-log: sent_back names design notes 3 and 5: a design note is queued with the notes of its review, held for the architecture review where design_watch is true for the project, and never sent back to the builder"
  assert_equal "$(logged_after 2 | wc -l)" "3"
}

@test "a review logs its user notes by the contract's type, and one goes back like any plain note" {
  opened_task T14
  local notes='findings={"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1}'
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 user=5,7 sent_back=1,5
  assert_equal "$(logged_after 2 | jq -c 'select(.event == "review") | [.user, .sent_back]')" '[[5,7],[1,5]]'
  run_bin -0 team-log --check
  run_bin -1 team-log T14 review verdict=findings head=a1b2c3d user=x
  assert_equal "$output" "team-log: user: x is not a whole number"
}

@test "queued_notes marks each queued note of a logged review by whether it is a design note" {
  opened_task T14
  local notes='findings={"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1}'
  run_bin -0 team-log T14 review verdict=findings head=a1b2c3d "$notes" change=3,5 before=7 design=5,7 sent_back=1,3
  run_bin -0 team-log T14 review verdict=findings head=e4f5a6b "$notes" change=3,5 before=7 sent_back=1
  assert_equal "$(logged_after 2 | jq -L "$REPO_ROOT/bin/lib" -c 'include "ledger"; include "upcast"; select(.event == "review") | [queued_notes]')" \
    '[{"n":5,"scope":"change","design":true},{"n":7,"scope":"before","design":true}]
[{"n":3,"scope":"change","design":false},{"n":5,"scope":"change","design":false},{"n":7,"scope":"before","design":false}]'
}

@test "an answered naming a Discord message is refused, naming team answer; one with no message is logged" {
  open_t7
  # team answer reads the message from Discord and checks it is Daniel's, so a logged message id
  # is always a checked one: team-log never writes one, whatever its value.
  local message
  for message in 1564000000000000001 m1563; do
    run_bin -1 team-log T7 answered id=sign-in answer=five message=$message
    assert_equal "$output" "team-log: an answered that names a Discord message is logged only by team answer, which reads it and checks it is Daniel's: team answer T7 sign-in <the message's id>"
  done
  assert_equal "$(ledger_events)" "opened"
  # A decision Daniel gave at the terminal has no message, and is logged as often as it is given.
  run_bin -0 team-log T7 answered id=sign-in answer=five
  run_bin -0 team-log T7 answered id=sign-in answer=five
  assert_equal "$(jq -c 'select(.event == "answered") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" '{"task":"T7","event":"answered","id":"sign-in","answer":"five"}
{"task":"T7","event":"answered","id":"sign-in","answer":"five"}'
}

@test "an answered naming an item of the waiting list is refused, naming team answer --item" {
  open_t7
  # team answer --item checks Daniel's message names the number, so team-log never writes one.
  run_bin -1 team-log T7 answered id=sign-in answer=five item=3
  assert_equal "$output" "team-log: an answered that names an item of the waiting list is logged only by team answer --item, which reads Daniel's message and checks it names that number: team answer --item 3 <the message's id>"
  run_bin -1 team-log T7 answered id=sign-in answer=five item=3 message=1564000000000000001
  assert_contains "$output" "team answer --item 3 <the message's id>"
  assert_equal "$(ledger_events)" "opened"
  # --check takes the field as a number, and refuses it as anything else.
  echo '{"ts":"2026-11-01T10:00:09Z","task":"T7","event":"answered","id":"sign-in","answer":"3 yes","message":"1564000000000000001","item":3}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log --check
  echo '{"ts":"2026-11-01T10:00:10Z","task":"T7","event":"answered","id":"sign-in","answer":"3 yes","message":"1564000000000000001","item":"3"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "item must be a number, got a string"
}

@test "an asked names no script or sha256: team ask --script is their one writer" {
  opened_task T14
  local hash
  hash=$(printf '%064d' 0 | tr 0 a)
  run_bin -1 team-log T14 asked id=fix text=run-it script=/w/14/fix.sh sha256="$hash"
  assert_equal "$output" "team-log: an asked logs no script or sha256: team ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
  run_bin -1 team-log T14 asked id=fix text=run-it script=/w/14/fix.sh
  assert_equal "$output" "team-log: an asked logs no script or sha256: team ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
  run_bin -1 team-log T14 asked id=fix text=run-it sha256="$hash"
  assert_equal "$output" "team-log: an asked logs no script or sha256: team ask T14 fix --file <question> --script <path> asks Daniel about a script, naming its path and hash in the question"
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
  run_bin -1 team-log T14 conversation conversation=1563
  assert_contains "$output" "conversation events are written by teamd, not team-log"
  # A check's run is team-merge's record, which the next run reads as the box done.
  run_bin -1 team-log T14 pre-merge-check url=https://github.com/owner/proj/pull/5 head=abc1234 command=bin/check exit=0
  assert_contains "$output" "pre-merge-check events are written by team-merge, not team-log"
  assert_ledger_empty
}

@test "a review lists the checks it passed as distinct commands on one line with no backtick" {
  opened_task T14
  # A JSON list, a comma list, none and no list at all.
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d 'checks=["bin/check --url=https://o.test/?a=1,2", "tests/probe"]'
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d checks=bin/check
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d checks=none
  run_bin -0 team-log T14 review verdict=pass head=a1b2c3d
  assert_equal "$(logged_after 2 | jq -c '.checks')" '["bin/check --url=https://o.test/?a=1,2","tests/probe"]
["bin/check"]
[]
null'
  run_bin -0 team-log --check

  local refusal="checks lists the commands of the check boxes the reviewer passed, each once, on one line and with no backtick:"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks=[""]'
  assert_equal "$output" "team-log: $refusal
  \"\": not a command"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks=["bin/a\nb"]'
  assert_equal "$output" "team-log: $refusal
  \"bin/a\nb\": not a command"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks=["bin/a\rb"]'
  assert_equal "$output" "team-log: $refusal
  \"bin/a\rb\": not a command"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks=["bin/`a`"]'
  assert_equal "$output" "team-log: $refusal
  \"bin/\`a\`\": not a command"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks=[7]'
  assert_equal "$output" "team-log: $refusal
  7: not a command"
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d checks=bin/a,bin/a
  assert_equal "$output" "team-log: $refusal
  \"bin/a\": listed twice"
  # A value that is no list is named by its field.
  run_bin -1 team-log T14 review verdict=pass head=a1b2c3d 'checks={"a": 1}'
  assert_contains "$output" "checks must be a list"
  assert_equal "$(logged_after 2 | wc -l)" "4"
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
  run_bin -0 team-log T17 held message=1564000000000000020 reason=x since=2026-10-25T14:58:00Z
  assert_equal "$(tail -n 4 "$TEAM_HOME/ledger.jsonl" | jq -r '[.event, .since] | join(" ")')" "$(
    printf '%s\n' 'blocked 2026-10-25T14:58:00Z' 'waiting 2026-10-25T14:58:00Z' 'paused 2026-10-25T14:51:44Z' 'held 2026-10-25T14:58:00Z'
  )"
  run_bin -0 team-log --check
}

# After a reboot teamd reads Daniel's words again and settles its effects before the coordinator
# logs when the machine stopped: lines that move no task, so none of them bounds a park's since.
@test "a park's since may be earlier than the word and effect lines teamd wrote for the task since it stopped" {
  local task
  for task in T14 T15; do
    opened_task $task
    echo '{"ts":"2026-10-25T14:51:44Z","task":"'$task'","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
  printf '%s\n' \
    '{"ts":"2026-10-25T15:30:00Z","task":"T14","event":"word-deferred","word":"merge-approved/T14/1564000000000000020","reason":"x"}' \
    '{"ts":"2026-10-25T15:30:01Z","task":"T14","event":"word-confirmed","word":"merge-approved/T14/1564000000000000020"}' \
    '{"ts":"2026-10-25T15:30:00Z","task":"T15","event":"effect-claimed","effect":"door-post","target":"t","key":"k"}' \
    '{"ts":"2026-10-25T15:30:01Z","task":"T15","event":"effect-settled","effect":"door-post","target":"t","key":"k","outcome":"done"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  for task in T14 T15; do
    run_bin -0 team-log $task paused cause=shutdown 'reason=the machine rebooted' since=2026-10-25T15:00:00Z
    assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '[.task, .event, .since] | join(" ")')" \
      "$task paused 2026-10-25T15:00:00Z"
  done
  run_bin -0 team-log --check
}

@test "since is refused when it is not a UTC time, later than now, or earlier than the task's latest step" {
  printf '%s\n' '{"ts":"2026-10-25T14:51:44Z","task":"T14","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
    '{"ts":"2026-10-25T15:00:00Z","task":"T14","event":"word-confirmed","word":"merge-approved/T14/1564000000000000020"}' \
    '{"ts":"2026-10-25T15:30:00Z","task":"T15","event":"resumed"}' \
    '{"ts":"2026-10-25T14:51:44Z","task":"T16","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
    '{"ts":"2026-10-25T15:30:00Z","task":"T16","event":"answered","id":"x"}' \
    '{"ts":"2026-10-25T14:51:44Z","task":"T17","event":"launch","role":"builder","session":"s","worktree":"/w","toolkits":[]}' \
    '{"ts":"2026-10-25T15:00:00Z","task":"T17","event":7}' >"$TEAM_HOME/ledger.jsonl"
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
  assert_contains "$output" "since 2026-10-25T14:00:00Z is earlier than T14's latest launch, at 2026-10-25T14:51:44Z"
  run_bin -1 team-log T14 resumed all=true since=2026-10-25T15:00:00Z
  assert_contains "$output" "since is taken only by a park (waiting, blocked, paused, held), not resumed"
  # Daniel's answer moves the task, so it bounds a park's since even when teamd logged it.
  run_bin -1 team-log T16 blocked reason=x since=2026-10-25T15:00:00Z
  assert_contains "$output" "since 2026-10-25T15:00:00Z is earlier than T16's latest answered, at 2026-10-25T15:30:00Z"
  # A corrupt line, its event no string, fails the call.
  run_bin -5 team-log T17 blocked reason=x since=2026-10-25T15:10:00Z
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
{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"conversation","conversation":"1563"}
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
  # parks of opened tasks carry no cause, which the table holds new lines to (252 before typed
  # parks).
  file=$REPO_ROOT/tests/fixtures/ledger-2026-10-23.jsonl
  run_bin -0 team-log --check-lifecycle "$file"
  assert_equal "${lines[0]}" "$file:1: T1 launch: T1 is not opened (no opened event), and it takes only conversation and opened before its opened, not launch"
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
{"ts":"$STRICT_FROM","task":"T14","event":"conversation","conversation":"1563"}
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
  run_bin -0 team-log T14 held message=1564000000000000020 reason="Daniel holds it for the release"
  assert_equal "$(logged_after 2 | jq -r '[.event, .on // "-", .cause] | join(" ")')" "$(printf '%s\n' \
    "waiting Daniel daniel" "waiting daniel daniel" "waiting GitHub outside" "blocked T31 task" "blocked - worker" \
    "blocked - denial" "waiting Daniel outside" "paused - limit" "held - daniel-hold")"
  run_bin -0 team-log --check
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 paused reason="the machine is busy"
  assert_equal "$output" "team-log: a paused needs cause=, one of limit, machine, shutdown, worker"
  run_bin -1 team-log T14 held reason="Daniel holds it"
  assert_equal "$output" "team-log: a held is Daniel's hold, and needs message, the id of Daniel's message saying so"
  # A cause the kind does not take is the contract's refusal.
  run_bin -1 team-log T14 held message=1564000000000000020 cause=limit reason="x"
  assert_contains "$output" "cause must be one of daniel-hold"
  run_bin -1 team-log T14 blocked cause=stow reason="x"
  assert_contains "$output" "cause must be one of task, worker, denial"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "the trial of builder setups is logged act by act: Daniel's message on each but a cause, the setup on a dropped or an ended, the bug and its cause on a cause" {
  opened_task T14 research
  run_bin -0 team-log T14 trial act=started message=1564000000000000020
  run_bin -0 team-log T14 trial act=dropped setup=lead message=1564000000000000021
  run_bin -0 team-log T14 trial act=extended message=1564000000000000022
  run_bin -0 team-log T14 trial act=ended setup=opus message=1564000000000000023
  local cause
  for cause in T31 T31:base T31:production none unknown; do
    run_bin -0 team-log T14 trial act=cause bug=T40 cause="$cause"
  done
  assert_equal "$(logged_after 2 | jq -r '[.event, .act, .setup // .bug // "-", .cause // .message.id] | join(" ")')" "$(printf '%s\n' \
    "trial started - 1564000000000000020" "trial dropped lead 1564000000000000021" \
    "trial extended - 1564000000000000022" "trial ended opus 1564000000000000023" \
    "trial cause T40 T31" "trial cause T40 T31:base" "trial cause T40 T31:production" \
    "trial cause T40 none" "trial cause T40 unknown")"
  run_bin -0 team-log --check
  local before act
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 team-log T14 trial act=paused message=1564000000000000020
  assert_contains "$output" "act must be one of started, dropped, extended, ended, cause"
  for act in started extended; do
    run_bin -1 team-log T14 trial act="$act"
    assert_equal "$output" "team-log: a trial's $act is Daniel's word, and needs message, the id of Daniel's message saying so"
    run_bin -1 team-log T14 trial act="$act" setup=opus message=1564000000000000020
    assert_contains "$output" "a trial's setup is only for act dropped or ended, not \"$act\""
  done
  for act in dropped ended; do
    run_bin -1 team-log T14 trial act="$act" setup=opus
    assert_equal "$output" "team-log: a trial's $act is Daniel's word, and needs message, the id of Daniel's message saying so"
    run_bin -1 team-log T14 trial act="$act" message=1564000000000000020
    assert_equal "$output" "team-log: a trial's $act needs setup=, one of sonnet, opus, lead"
  done
  run_bin -1 team-log T14 trial act=dropped setup=haiku message=1564000000000000020
  assert_contains "$output" "setup must be one of sonnet, opus, lead"
  run_bin -1 team-log T14 trial act=cause cause=T31
  assert_equal "$output" "team-log: a trial's cause needs bug=T<n>, the bug's task"
  run_bin -1 team-log T14 trial act=cause bug=40 cause=T31
  assert_equal "$output" "team-log: a trial's cause needs bug=T<n>, the bug's task"
  for cause in "" cause=31 cause=T31:dev cause=None; do
    run_bin -1 team-log T14 trial act=cause bug=T40 ${cause:+"$cause"}
    assert_equal "$output" "team-log: a trial's cause needs cause=, one of T<n>, T<n>:base, T<n>:production, none, unknown"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an ops answer's relay is logged by hand on the ops session's done, and only there" {
  open_t7
  logs_events '{"task":"T7","event":"done","role":"ops","session":"T7-ops","relay":{"door":"discord","id":"1564000000000000007"}}' \
    'done' role=ops session=T7-ops relay=1564000000000000007
  refuses_event 'team-log: refusing a ledger event: a done'"'"'s relay is only for role ops, not "builder"' \
    'done' role=builder session=b0000001 relay=1564000000000000008
}

@test "a value that starts with -- is logged as text, never read as an option of jq" {
  open_t7
  # T288's ticket 02, whose note began with an option's name.
  logs_events '{"task":"T7","event":"ticket-done","ticket":"02","commits":["a1b2c3d4"],"note":"--json gives each done ticket"}' \
    ticket-done ticket=02 commits=a1b2c3d4 note="--json gives each done ticket"
  logs_events '{"task":"T7","event":"failed","reason":"--"}' failed reason=--
}

@test "a pass that sends findings back is logged as findings, and one that sends none stays a pass" {
  open_t7
  # In either list form: not ready to merge, so findings, whatever the verdict word.
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d sent_back=3
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d 'sent_back=[4]'
  # A pass that sends nothing back stays a pass.
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d sent_back=none
  run_bin -0 team-log T7 review verdict=pass head=a1b2c3d
  assert_equal "$(jq -c 'select(.event == "review") | [.verdict, .sent_back]' "$TEAM_HOME/ledger.jsonl")" \
    '["findings",[3]]
["findings",[4]]
["pass",[]]
["pass",null]'
}

@test "refused in a worker session, whatever its role and form, --check and --check-lifecycle included; --help and the coordinator are not" {
  worker_refused team-log "runs no team-log" T7 review verdict=pass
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
          elif .key == "on" and $k == "ruling" then "other"
          elif .key == "channel" then $coordinator
          else .value | if type == "array" then .[0] elif . == "array" then "[]" elif . == "number" or . == "digits" then "7" elif . == "id" then $soon else "x y" end end)"),
      (select($k == "merge-approved") | "head=a1b2c3d4"),
      (select($k == "paused") | "cause=limit"), (select($k == "held" or $k == "trial") | "message=\($soon)"),
      (select($k == "resumed") | "all=true"),
      (.kinds[$k].one_of // [] | .[] | "\(.[0])=x y")' "$CONTRACT")
    [[ $kind != plan-approved ]] || plan_ruling T14
    [[ $kind != merge-approved ]] || list_everything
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
  done < <(jq -r '.kinds | to_entries[] | select(([.value.writer] | flatten | index("team-log")) or (.key | IN("merge-approved", "merge-default-restored", "merge-delegated", "retro-schedule", "architecture-schedule"))) | select(.value.retired | not) | .key' "$CONTRACT")
  # The answered among them is one given at the terminal, with no message, and the
  # plan-approved the coordinator's, which the plan-approval-withdrawn after it withdraws, and the
  # merge-default-restored gives back the task's default word the merge-default-withdrawn withdrew.
  assert_equal "${pushed[*]}" "answered plan-approved plan-approval-withdrawn merge-approved merge-default-withdrawn merge-default-restored merge-delegated merge-delegation-withdrawn retro-schedule architecture-schedule"
  [[ ! -e $HOME/.local/state/agent-team/last-checkpoint ]]
}

@test "a push that fails leaves the exit and stdout as they were, says why in one line, and the next checkpoint pushes the commit" {
  push_home
  plan_registry
  opened T14 proj
  plan_md T14
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  local tip
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  plan_ruling T14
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
  plan_ruling T14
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
  plan_ruling T14
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" "team-log: home-pc is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence"
  assert_equal "$(logged_after 2)" ""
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
  assert_equal "$(logged_after 2 | jq -r .event)" "plan-approved"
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
  plan_ruling T14
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (GitHub is unreachable since $(date -d 2026-10-22T14:00:00Z +%H:%M), and the team is holding); the next checkpoint pushes it"
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$tip"
  [[ ! -e $HOME/.local/state/agent-team/probe.json ]]

  # A fenced machine says it is fenced, offline or not, and its teamd appends nothing.
  plan_md T14 "# T14 plan, changed"
  plan_ruling T14
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$stderr" "team-log: home-pc is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence"
  assert_equal "$(logged_after 1 | jq -r .event)" "ruling
plan-approved
ruling"
}

@test "a team home with no origin, or that is no git checkout, prints nothing and fails nothing" {
  plan_registry
  opened T14 proj
  plan_md T14
  plan_ruling T14
  run_bin -0 --separate-stderr team-log T14 plan-approved by=coordinator
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  git -C "${TEAM_HOME:?}" init -q -b dev
  run_bin -0 --separate-stderr team-log T14 retro-schedule every_hours=48 message="$(soon)"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-list --all | wc -l)" 0
  assert_equal "$(logged_after 1 | jq -r .event)" "ruling
plan-approved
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
  local unopened="T99 is not opened (no opened event), and it takes only conversation and opened before its opened, not review"
  with_lifecycle_from null
  run_bin -0 --separate-stderr team-log T1 held message=1564000000000000020 reason="after close"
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
  run_bin -1 team-log T1 held message=1564000000000000020 reason="after close"
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $closed held"
  run_bin -1 team-log T1 asked id=late text="asked after close"
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $closed asked"
  run_bin -1 team-log T99 review verdict=pass head=abcdef1234567
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $unopened"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
}

# T14's phase and standing parks' ids, by the fold over the ledger read as task_event_array reads
# it.
T14_state() {
  jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(select(.task == "T14") | wire_upcast) | [phase, (lifecycle.parks | map(.id))]' \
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
    '{"ts":"2026-01-01T00:01:00Z","task":"T14","event":"held","cause":"daniel-hold","message":"1564000000000000020","reason":"hold"}' \
    '{"ts":"2026-01-01T00:02:00Z","task":"T14","event":"asked","id":"door","text":"Which door?"}' \
    '{"ts":"2026-01-01T00:03:00Z","task":"T14","event":"waiting","on":"Daniel","cause":"ask","ask":"door","reason":"ask door"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  local note="(logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)"
  local hold="held-1 is Daniel's hold, which only a resumed with message, Daniel's word, lifts"
  local again="T14 is on Daniel's hold already: held-1 since 2026-01-01T00:01:00Z"
  local none="T14 has no standing park blocked-1; its standing parks: held-1, waiting-1"
  local ask="waiting-1 is the wait on ask door, which ends when the ask is answered (team answer), not with a resumed"
  with_lifecycle_from null
  run_bin -0 --separate-stderr team-log T14 resumed id=held-1
  assert_equal "$stderr" "team-log: lifecycle: $hold $note"
  run_bin -0 --separate-stderr team-log T14 held message=1567157155797139609 reason=again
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
  run_bin -1 team-log T14 held message=1567157155797139609 reason=again
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $again"
  run_bin -1 team-log T14 resumed id=blocked-1
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $none"
  run_bin -1 team-log T14 resumed id=waiting-1
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $ask"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  daniel_said 1567157155797139610
  run_bin -0 --separate-stderr team-log T14 resumed id=held-1 message=1567157155797139610
  assert_equal "$stderr" ""
  assert_equal "$(T14_state)" '["planning",["waiting-1"]]'
}

@test "merge-delegated is Daniel's standing merge word: #coordinator alone, none standing already, and its withdrawal needs one" {
  opened_task T14
  thread T14 1563000000000000001
  local said=(message="$(soon)" channel="$COORDINATOR") first
  run_bin -1 team-log T14 merge-delegated message="$(soon)"
  assert_contains "$output" "merge-delegated needs channel"
  run_bin -1 team-log T14 merge-delegated message=x channel=$COORDINATOR
  assert_contains "$output" "message"
  run_bin -1 team-log T14 merge-delegated message="$(soon)" channel=1563000000000000001
  assert_equal "$output" "team-log: channel 1563000000000000001 is not #coordinator's channel, $COORDINATOR: Daniel's standing merge word counts only there"
  run_bin -1 team-log T14 merge-delegation-withdrawn "${said[@]}"
  assert_equal "$output" "team-log: no standing merge word stands, so merge-delegation-withdrawn withdraws nothing"
  first=$(soon)
  run_bin -0 team-log T14 merge-delegated message="$first" channel=$COORDINATOR
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev, .act_key)')" \
    "{\"task\":\"T14\",\"event\":\"merge-delegated\",\"message\":{\"door\":\"discord\",\"id\":\"$first\"},\"channel\":{\"door\":\"discord\",\"id\":\"$COORDINATOR\"}}"
  # A second word, on any task, while one stands.
  run_bin -1 team-log T14 merge-delegated "${said[@]}"
  assert_contains "$output" "team-log: Daniel's standing merge word already stands, since "
  assert_contains "$output" " in Discord message $first"
  opened_task T15
  run_bin -1 team-log T15 merge-delegated "${said[@]}"
  assert_contains "$output" "in Discord message $first"
  # Its withdrawal counts in #coordinator or the task's latest thread, and no other channel.
  run_bin -1 team-log T14 merge-delegation-withdrawn message="$(soon)" channel=1999
  assert_contains "$output" "channel 1999 is neither #coordinator's channel, $COORDINATOR, nor T14's thread, 1563000000000000001"
  run_bin -1 team-log T15 merge-delegation-withdrawn message="$(soon)" channel=1563000000000000001
  assert_contains "$output" "nor T15's thread, 1563000000000000000"
  run_bin -0 team-log T14 merge-delegation-withdrawn message="$(soon)" channel=1563000000000000001
  run_bin -1 team-log T14 merge-delegation-withdrawn "${said[@]}"
  assert_equal "$output" "team-log: no standing merge word stands, so merge-delegation-withdrawn withdraws nothing"
  # After the withdrawal a new word may stand, and a withdrawal in #coordinator ends it.
  run_bin -0 team-log T14 merge-delegated "${said[@]}"
  run_bin -0 team-log T15 merge-delegation-withdrawn message="$(soon)" channel=$COORDINATOR
  run_bin -1 team-log T15 merge-delegation-withdrawn message="$(soon)" channel=$COORDINATOR
}

@test "merge-approved's item is the waiting list's number, a whole number from 1 to 999 logged as a number" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 bad
  run_bin -0 team-log T14 pr url=$five head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  listed 20 "12 $five a1b2c3d"
  for bad in 0 1000 -1 x 1.5 01; do
    run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 item=$bad
    assert_contains "$output" "item $bad is not a whole number from 1 to 999"
  done
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 item=12
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[.item, (.item | type)]')" '[12,"number"]'
  check_passes_unchained
}

@test "merge-approved's head takes 7 to 40 hex characters and logs the full sha of the one logged head of the PR that begins with them" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 two=a1b2c3d9e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 pr url=$five head=$one
  run_bin -0 team-log T14 review verdict=pass head=$two
  run_bin -0 team-log T14 review verdict=findings head=0123456789abcdef0123456789abcdef01234567
  # one and two share their first 7 characters, the head a list's line shows.
  listed 20 "1 $five a1b2c3d" "2 $five 0123456"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3d4
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .head)" "$one"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=0123456
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .head)" 0123456789abcdef0123456789abcdef01234567
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$two
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r .head)" "$two"
  # Two logged heads begin with the same characters, and none with another's.
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3d
  assert_equal "$output" "team-log: a1b2c3d names more than one logged head of $five: give more characters"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=ffffffff
  assert_equal "$output" "team-log: no logged head of $five begins with ffffffff"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=a1b2c3
  check_passes_unchained
}

# A list the inbox posted <minutes> minutes ago in #coordinator, its first message a Discord id of
# that time (the time the list rule reads), showing each item given, "<number> <url> <head7>": a
# merge item of that PR, its line naming the head, under that number: listed <minutes> <item>...
listed() {
  local minutes=$1 id items=() item number url head7
  shift
  id=$(((($(date -u +%s) - minutes * 60 - 1420070400) * 1000) << 22))
  for item in "$@"; do
    # The number is the first word and the head the last, so the url between them may hold a space.
    number=${item%% *} head7=${item##* } url=${item#* }
    url=${url% *}
    items+=("$(jq -cn --argjson n "$number" --arg url "$url" --arg head "$head7" \
      '{number: $n, item: "request/pr/\($url)", line: "T14 The tooling: ready to merge at \($head) \($url)"}')")
  done
  jq -cn --arg id "$id" --arg channel "$COORDINATOR" --argjson items "$(printf '%s\n' "${items[@]}" | jq -sc .)" \
    '{ts: (now | todate), task: "team", event: "inbox-posted", place: "coordinator",
      messages: [{door: "discord", id: $id, channel: $channel}], items: $items}' >>"$TEAM_HOME/ledger.jsonl"
}

# The ts of the words the list rule's refusals name are the lists' own times: no clock of the
# team's.
@test "merge-approved in #coordinator is held to the lists Daniel may have been reading, by the number it names" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 six=https://github.com/owner/proj/pull/6 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  local two=b1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 pr url=$five head=$one
  run_bin -0 team-log T14 pr url=$six head=$two
  # No list at all.
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
  assert_contains "$output" "no list was posted before Discord message "
  # One list, posted 20 minutes ago: it binds, by its number and with no number.
  listed 20 "1 $five a1b2c3d" "2 $six b1b2c3d"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
  run_bin -0 team-log T14 merge-approved url=$six message="$(soon)" head=$two
  # The number names another PR in that list.
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=2
  assert_contains "$output" "item 2 is not $five at a1b2c3d in every list Daniel may have been reading that numbers it at Discord message "
  # A newer list, 5 minutes ago, that numbers 1 for this PR at another head, and 3 for a new item:
  # Daniel may be reading either.
  listed 5 "1 $five c1b2c3d" "3 $six b1b2c3d"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
  assert_contains "$output" "item 1 is not $five at a1b2c3d in every list Daniel may have been reading that numbers it"
  # A number only the newer list holds binds at once; the older list numbers none such, so it is no
  # list that number could mean.
  run_bin -0 team-log T14 merge-approved url=$six message="$(soon)" head=$two item=3
  # With no number, the PR must be shown at the head in every list, at any number.
  run_bin -0 team-log T14 merge-approved url=$six message="$(soon)" head=$two
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one
  assert_contains "$output" "$five at a1b2c3d is not in every list Daniel may have been reading at Discord message "
}

# An item that left the waiting list and came back ends its id in the second it came back
# (team-model's ItemId::again): that one time is no part of its PR's URL.
@test "merge-approved in #coordinator counts a listed item opened again, and holds it to the rest of the list rule" {
  opened_task T14
  local pulls=https://github.com/owner/proj/pull again=/2026-12-08T01:00:00Z
  local five=$pulls/5 six=$pulls/6 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  local two=b1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 pr url=$five head=$one
  run_bin -0 team-log T14 pr url=$six head=$two
  listed 20 "1 $five$again a1b2c3d" "2 $six$again c1b2c3d"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$one
  # The reopened item shows another head.
  run_bin -1 team-log T14 merge-approved url=$six message="$(soon)" head=$two item=2
  assert_contains "$output" "item 2 is not $six at b1b2c3d in every list Daniel may have been reading"
  # Another number holds the PR.
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=2
  assert_contains "$output" "item 2 is not $five at a1b2c3d in every list Daniel may have been reading"
  # A newer list that gives 1 to another PR.
  listed 5 "1 $six$again b1b2c3d"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
  assert_contains "$output" "item 1 is not $five at a1b2c3d in every list Daniel may have been reading"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$one
  assert_contains "$output" "$five at a1b2c3d is not in every list Daniel may have been reading"
}

@test "merge-approved in #coordinator takes one time off a listed item's id, and nothing else" {
  opened_task T14
  local pulls=https://github.com/owner/proj/pull one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  local again=/2026-12-08T01:00:00Z n
  # The item of another PR, its number starting with this one's.
  run_bin -0 team-log T14 pr url=$pulls/7 head=$one
  local ids=("$pulls/75$again")
  # Two times, a slash after the time, another way to write a time, no such day, and no time.
  local ends=("$again/2026-12-08T02:00:00Z" "$again/" /2026-12-08T01:00:00+00:00
    /2026-12-08T01:00:00.5Z /2026-02-30T01:00:00Z /files)
  for n in "${!ends[@]}"; do
    run_bin -0 team-log T14 pr url="$pulls/$((n + 8))" head=$one
    ids+=("$pulls/$((n + 8))${ends[n]}")
  done
  local items=()
  for n in "${!ids[@]}"; do items+=("$((n + 7)) ${ids[n]} a1b2c3d"); done
  listed 20 "${items[@]}"
  for n in "${!ids[@]}"; do
    n=$((n + 7))
    run_bin -1 team-log T14 merge-approved url="$pulls/$n" message="$(soon)" head=$one item="$n"
    assert_contains "$output" "item $n is not $pulls/$n at a1b2c3d in every list Daniel may have been"
  done
}

@test "merge-approved in #coordinator is held to the latest list posted 15 minutes before it, and the lists after it, never to older ones" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 two=b1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 pr url=$five head=$one
  run_bin -0 team-log T14 review verdict=pass head=$two
  # A list from 2 hours ago showed the old head, one from 40 minutes ago the new head: only the
  # later one is read.
  listed 120 "1 $five a1b2c3d"
  listed 40 "1 $five b1b2c3d"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$two item=1
  # A list posted 3 minutes ago that shows the old head again is one Daniel may be reading.
  listed 3 "1 $five a1b2c3d"
  run_bin -1 team-log T14 merge-approved url=$five message="$(soon)" head=$two item=1
  assert_contains "$output" "item 1 is not $five at b1b2c3d in every list Daniel may have been reading"
}

@test "a word in a task's thread is not held to the lists, and is refused with item" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 id
  run_bin -0 team-log T14 pr url=$five head=$one
  jq -cn '{ts: (now | todate), task: "T14", event: "conversation", conversation: "1563"}' >>"$TEAM_HOME/ledger.jsonl"
  id=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22 | 99))
  daniel_said "$id" 1563
  run_bin -0 team-log T14 merge-approved url=$five message="$id" head=$one
  run_bin -1 team-log T14 merge-approved url=$five message="$id" head=$one item=1
  assert_contains "$output" "item names a number of the list in #coordinator, and this word came in a task's thread"
}

@test "a merge word and Daniel's plan approval refuse what is no message's id, saying to ask in the task's thread, and log nothing" {
  plan_task
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 pr url=$URL head=$HEAD_A
  local before message
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for message in "${NOT_MESSAGES[@]}" 0 01563 15630000000000001234567; do
    run_bin -1 team-log T14 merge-approved url=$URL message="$message" head=$HEAD_A
    assert_equal "$output" "$(ask_in_thread "$message" T14)"
    run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message="$message"
    assert_equal "$output" "$(ask_in_thread "$message" T14)"
  done
  # Before the merge word's URL, its head and its item.
  run_bin -1 team-log T14 merge-approved url=https://github.com/owner/proj/pull/9 message=typed head=e4f5a6b item=0
  assert_equal "$output" "$(ask_in_thread typed T14)"
  # No message at all is the contract's refusal.
  run_bin -1 team-log T14 merge-approved url=$URL head=$HEAD_A
  assert_contains "$output" "merge-approved needs message"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  assert_equal "$(message_reads)" ""
}

@test "a merge word and Daniel's plan approval take Daniel's reply in the task's thread, and refuse the bot's own post there" {
  plan_task
  run_bin -0 team-log T14 asked id=plan 'text=Approve the plan?'
  run_bin -0 team-log T14 pr url=$URL head=$HEAD_A
  local thread=1563000000000000000 before post reply
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  post=$(message_in "$thread" 98 999)
  run_bin -1 team-log T14 merge-approved url=$URL message="$post" head=$HEAD_A
  assert_contains "$output" "message $post is not Daniel's: its author is daniel (999)"
  run_bin -1 team-log T14 plan-approved by=Daniel ask=plan message="$post"
  assert_contains "$output" "message $post is not Daniel's: its author is daniel (999)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  reply=$(message_in "$thread" 99 "$DISCORD_STUB_DANIEL")
  run_bin -0 team-log T14 plan-approved by=Daniel ask=plan message="$reply"
  run_bin -0 team-log T14 merge-approved url=$URL message="$reply" head=$HEAD_A
  assert_equal "$(jq -r 'select(.event == "plan-approved" or .event == "merge-approved") | "\(.event) \(.message.id)"' "$TEAM_HOME/ledger.jsonl")" \
    "plan-approved $reply
merge-approved $reply"
}

# T14 (plan_task) with the words a typed stop ends all standing: the coordinator's plan approval,
# which is the default merge word, and Daniel's standing merge word, a line of the ledger, since
# logging it would start a door that outlives the test's teamd.
words_stand() {
  plan_task
  jq -cn --arg channel "$COORDINATOR" '{ts: "2026-01-01T00:00:00Z", task: "T14", event: "merge-delegated",
    message: "1562999999999999999", channel: $channel}' >>"$TEAM_HOME/ledger.jsonl"
  plan_ruling T14
  run_bin -0 team-log T14 plan-approved by=coordinator
}

# Each stop that sops/merging.md's typed-stop line names, logged on T14 (words_stand) from one
# message, as the coordinator logs what Daniel typed in its session; then T14 is held and no word
# they end stands, by the definitions of bin/lib/ledger.jq: typed_stops <message>
typed_stops() {
  local note="typed in the coordinator's session" thread=1563000000000000000 kind stops fields logged=""
  stops=$(grep -F -- '- A typed "no", hold or withdrawal' "$REPO_ROOT/sops/merging.md" | grep -oE '`(held|[a-z-]+-withdrawn)`' | tr -d '`')
  for kind in $stops; do
    case $kind in
      held) fields=(reason="Daniel holds it") ;;
      plan-approval-withdrawn) fields=() ;;
      merge-default-withdrawn) fields=(scope=task channel="$thread") ;;
      merge-delegation-withdrawn) fields=(channel="$thread") ;;
      *)
        echo "the typed-stop line names $kind, whose fields this test does not know" >&2
        return 1
        ;;
    esac
    run_bin -0 team-log T14 "$kind" message="$1" note="$note" "${fields[@]}"
    logged+="${logged:+$'\n'}$kind $1 $note"
  done
  assert_equal "$(jq -r 'select(.note) | "\(.event) \(.message.id) \(.note)"' "$TEAM_HOME/ledger.jsonl")" "$logged"
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map(wire_upcast)
    | {held: any(lifecycle.parks[]; .kind == "held"), plan: plan_approval.state, standing_word: (delegation != null),
       default_withdrawn: (default_events as $e | task_projects as $p | $e | default_withdrawals($p) | length > 0)}' "$TEAM_HOME/ledger.jsonl")" \
    '{"held":true,"plan":"withdrawn","standing_word":false,"default_withdrawn":true}'
}

@test "each stop typed in the coordinator's session is logged from the bot's post of it in the task's thread, and no word it ends still stands" {
  words_stand
  typed_stops "$(message_in 1563000000000000000 98 999)"
}

@test "each stop typed in the coordinator's session is logged from the thread's own id while the door is down, and no word it ends still stands" {
  words_stand
  # No Discord, and a door started anew that finds none.
  export TEAM_DISCORD_API=http://127.0.0.1:1/api/v10
  teamd_test_stop
  run_bin -75 team word read --kind merge --task T14 "$(soon)"
  typed_stops 1563000000000000000
}

@test "the list rule reads each list's own time from its Discord id, whatever the lines' ts say" {
  opened_task T14
  local five=https://github.com/owner/proj/pull/5 one=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  run_bin -0 team-log T14 pr url=$five head=$one
  listed 20 "1 $five a1b2c3d"
  # The list's line was stamped 8 hours ahead, as home-pc's clock once was: its id still says 20
  # minutes ago.
  jq -c 'if .event == "inbox-posted" then .ts = ((now + 28800) | todate) else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 merge-approved url=$five message="$(soon)" head=$one item=1
}

# One list posted 20 minutes ago in #coordinator that shows every PR the ledger's pr events log, at
# each head they log, so a word of Daniel's in #coordinator is held to a list that shows the head it
# names; a head only a review logged is shown by the test that logs it, with listed: list_everything
list_everything() {
  local item items=()
  while read -r item; do
    items+=("$item")
  done < <(jq -rsc '[.[] | select(.event == "pr" and (.url | type) == "string") | {url, head: (.head | .[0:7])}] | unique | to_entries[]
    | "\(.key + 1) \(.value.url) \(.value.head)"' "$TEAM_HOME/ledger.jsonl")
  listed 20 "${items[@]}"
}

# A wait that the relaunch of a task's stopped workers would go past.

# Lines of T7, stamped <ago> seconds ago: t7 <ago> <jq object>...
t7() {
  local ago=$1 line
  shift
  for line in "$@"; do
    jq -cn --argjson ago "$ago" "{ts: (now - \$ago | todate), task: \"T7\"} + $line" >>"$TEAM_HOME/ledger.jsonl"
  done
}

LAUNCH='{event: "launch", role: "builder", session: "0a0a0a0a", worktree: "/w", toolkits: [], machine: "home-pc"}'
OPS='{event: "launch", role: "ops", session: "0d0d0d0d", toolkits: ["prod-read"], request: "https://discord.com/channels/1/2/3"}'
STOWING='{event: "stowing", machine: "home-pc", cause: "machine", roles: ["builder"]}'
STOWED='{event: "stowed", machine: "home-pc", cause: "machine", worktrees: [], roles: ["builder"]}'
STOW_FAILED='{event: "stow-failed", machine: "home-pc", cause: "machine", reason: "no answer"}'

# T7 with its builder launched on home-pc, this machine, two hours ago.
built_t7() {
  open_t7
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  t7 7200 "$LAUNCH"
}

# This machine restarted an hour ago.
restarted_since() {
  TEAM_BOOT_TIME=$(($(date +%s) - 3600))
  export TEAM_BOOT_TIME
}

# This boot's start, as a refusal names it: boot_at
boot_at() {
  jq -rn --argjson boot "$TEAM_BOOT_TIME" '$boot | todate'
}

# The ts of T7's latest <event>: t7_ts <event>
t7_ts() {
  jq -r --arg event "$1" 'select(.task == "T7" and .event == $event) | .ts' "$TEAM_HOME/ledger.jsonl" | tail -n 1
}

# A wait on <who> is refused, T7's worker <state>, and logs nothing: refuses_wait <who> <state>
refuses_wait() {
  refuses_event "team-log: T7's worker $2, and a wait logged now would not keep it from being relaunched: log Daniel's word as held message=<their message id>, ask Daniel a question with team ask, and log a wait on anyone else after the task's stowed or its worker's next launch" \
    waiting "on=$1" reason=parked
}

takes_wait() {
  run_bin -0 team-log T7 waiting "on=$1" reason=parked
}

@test "a wait after a stow's pause is refused until a launch, a resumed or the task's stowed, and on a closed task as closed" {
  built_t7
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  local state
  state="has stopped (a stow at $(t7_ts paused))"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/paused.jsonl"

  t7 0 "$LAUNCH"
  takes_wait Daniel

  cp "$BATS_TEST_TMPDIR/paused.jsonl" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T7 resumed id=paused-1
  takes_wait Daniel

  cp "$BATS_TEST_TMPDIR/paused.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 0 "$STOWED"
  takes_wait GitHub

  # A closed task takes no wait at all, which the refusal then says in place of the stow's.
  cp "$BATS_TEST_TMPDIR/paused.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 0 '{event: "closed", archive: "tasks/T7", returned: [], kept: []}'
  run_bin -1 team-log T7 waiting on=Daniel reason=parked
  assert_contains "$output" "T7 is closed, and a closed task takes no waiting"
}

@test "a wait after this machine's restart is refused until a launch or a resumed from after the boot, or the task's stowed" {
  built_t7
  restarted_since
  local state
  state="has stopped (this machine's restart at $(boot_at))"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/restarted.jsonl"

  t7 0 "$LAUNCH"
  takes_wait Daniel

  cp "$BATS_TEST_TMPDIR/restarted.jsonl" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T7 resumed all=true
  takes_wait Daniel

  cp "$BATS_TEST_TMPDIR/restarted.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 0 "$STOWED"
  takes_wait GitHub
}

@test "a wait on Daniel is refused on a task that awaits resume, and taken where its stowed names no role" {
  built_t7
  t7 60 "$STOWED"
  local state
  state="has stopped (a stow at $(t7_ts stowed))"
  refuses_wait Daniel "$state"
  refuses_wait daniel "$state"

  t7 0 '{event: "stowed", machine: "home-pc", cause: "machine", worktrees: [], roles: []}'
  takes_wait Daniel
}

@test "a wait on anyone is refused while a stow of the task's workers is under way" {
  built_t7
  t7 90 "$STOWING"
  local state
  state="is being stowed, since $(t7_ts stowing)"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/stowing.jsonl"

  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"

  # A second stow, from another machine.
  cp "$BATS_TEST_TMPDIR/stowing.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 60 "$STOWED"
  t7 30 '{event: "stowing", machine: "laptop", cause: "machine", roles: ["builder"]}'
  state="is being stowed, since $(t7_ts stowing)"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"

  cp "$BATS_TEST_TMPDIR/stowing.jsonl" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T7 resumed all=true
  state="is being stowed, since $(t7_ts stowing)"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"
}

@test "a stow under way takes Daniel's hold and an ask, and one that names no role or a launch ended takes a wait" {
  built_t7
  t7 60 "$STOWING"
  run_bin -0 team-log T7 held message="$(soon)" "reason=Daniel parked it"
  run_bin -0 team-log T7 asked id=a1 "text=Which port?"

  t7 0 "$LAUNCH"
  takes_wait Daniel
  takes_wait GitHub

  t7 0 '{event: "stowing", machine: "home-pc", cause: "machine", roles: []}'
  takes_wait Daniel
  takes_wait GitHub
}

@test "an ops launch ends no stow for a wait, and without a stow takes one" {
  built_t7
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/built.jsonl"
  t7 0 "$OPS"
  takes_wait Daniel
  takes_wait GitHub

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 60 "$STOWED" "$OPS"
  refuses_wait Daniel "has stopped (a stow at $(t7_ts stowed))"
  takes_wait GitHub

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 60 "$STOWING" "$OPS"
  local state
  state="is being stowed, since $(t7_ts stowing)"
  refuses_wait Daniel "$state"
  refuses_wait GitHub "$state"
}

@test "a failed stow and a resumed from before a restart end no refusal" {
  built_t7
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/built.jsonl"
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  t7 0 "$STOW_FAILED"
  refuses_wait Daniel "has stopped (a stow at $(t7_ts stow-failed))"
  refuses_wait GitHub "has stopped (a stow at $(t7_ts stow-failed))"

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 5400 "$STOW_FAILED"
  refuses_wait GitHub "has stopped (a stow at $(t7_ts stow-failed))"
  restarted_since
  refuses_wait GitHub "has stopped (a stow at $(t7_ts stow-failed))"

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 5400 '{event: "resumed", all: true}'
  refuses_wait GitHub "has stopped (this machine's restart at $(boot_at))"
}

@test "the heartbeat's resumed of the week's return ends no refusal, after a restart or a stow's pause" {
  built_t7
  t7 5400 '{event: "paused", cause: "limit", reason: "the week'"'"'s usage is out"}'
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/limit.jsonl"
  restarted_since
  t7 0 '{event: "resumed", id: "paused-1", week_back: true}'
  refuses_wait Daniel "has stopped (this machine's restart at $(boot_at))"

  cp "$BATS_TEST_TMPDIR/limit.jsonl" "$TEAM_HOME/ledger.jsonl"
  TEAM_BOOT_TIME=0
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  t7 0 '{event: "resumed", id: "paused-1", week_back: true}'
  refuses_wait Daniel "has stopped (a stow at $(t7_ts paused))"
}

@test "after a stow that failed and a resumed, a wait on Daniel is refused as of a task that awaits resume" {
  built_t7
  t7 90 "$STOWING"
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  t7 0 "$STOW_FAILED"
  refuses_wait Daniel "has stopped (a stow at $(t7_ts stow-failed))"

  run_bin -0 team-log T7 resumed id=paused-1
  refuses_wait Daniel "awaits resume (the stow that failed at $(t7_ts stow-failed))"
  takes_wait GitHub
}

@test "a restart refuses no wait of a launch elsewhere, of finished work, of one ticket or with the boot unreadable" {
  built_t7
  restarted_since
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/built.jsonl"

  t7 7000 '{event: "launch", role: "builder", session: "0b0b0b0b", worktree: "/w", toolkits: [], machine: "laptop"}'
  takes_wait GitHub

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 7000 '{event: "done", role: "builder", session: "0a0a0a0a", report: "review-ready"}'
  takes_wait GitHub

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  t7 7000 '{event: "launch", role: "builder", ticket: "02", session: "5d5d5d5d", worktree: "/w", toolkits: [], machine: "home-pc"}'
  run_bin -0 team-log T7 waiting on=GitHub reason=parked session=5d5d5d5d

  cp "$BATS_TEST_TMPDIR/built.jsonl" "$TEAM_HOME/ledger.jsonl"
  TEAM_BOOT_TIME=unreadable
  takes_wait GitHub
}

@test "a blocked is taken where a wait is refused" {
  built_t7
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  run_bin -0 team-log T7 blocked "reason=no access"
  t7 0 "$LAUNCH"
  restarted_since
  run_bin -0 team-log T7 blocked "reason=no access"
  t7 60 "$STOWING"
  run_bin -0 team-log T7 blocked "reason=no access"
  t7 0 "$STOWED"
  run_bin -0 team-log T7 blocked on=Daniel "reason=no access"
  t7 0 "$LAUNCH"
  run_bin -0 team-log T7 paused cause=stow role=builder reason=stowed
  t7 0 "$STOW_FAILED"
  run_bin -0 team-log T7 blocked "reason=no access"
}
