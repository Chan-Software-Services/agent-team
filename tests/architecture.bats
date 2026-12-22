#!/usr/bin/env bats
# shellcheck disable=SC2153 # TEAM_HOME is the sandbox's (helpers/common.bash)
# bin/lib/architecture: when the weekly architecture review is due, from the ledger and the steps
# table of its own checkout's docs/rust-core.md, and the digest of a review's window, from the
# ledger, the queue, that checkout's ADRs and port map, and its git history. Each test but the
# last runs a copy of bin/ whose checkout holds a fixture doc, so the real doc's steps decide none
# of them; the last runs the real checkout.

load helpers/common

setup() {
  sandbox
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT/docs"
  copy_bin "$CODE_CHECKOUT/bin"
  steps_doc '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T4 |' '| 2 | c | 1 | x | - |'
}

# steps_doc <row>...: the copy's docs/rust-core.md, a steps table of these rows between its markers.
steps_doc() {
  printf '%s\n' '# Doc' '' '<!-- data: steps -->' '' '| Step | What | Needs | Ends when | Done by |' '| - | - | - | - | - |' \
    "$@" '' '<!-- /data: steps -->' '' '## After' >"$CODE_CHECKOUT/docs/rust-core.md"
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# event <ts> <task> <kind> [<jq object of more fields>]
event() {
  ledger_line --arg ts "$1" --arg t "$2" --arg e "$3" "{ts: \$ts, task: \$t, event: \$e} + (${4:-{\}})"
}

# opened <ts> <task> <path> [<title>]
opened() {
  event "$1" "$2" opened "{project: \"agent-team\", path: \"$3\", type: \"research\", title: \"${4:-Work}\",
    branch: \"research/$2-work\", base: \"dev\", base_sha: \"0123456\", worktree: \"/w/1\"}"
}

closed() {
  event "$1" "$2" closed '{archive: [], returned: [], kept: []}'
}

# launched <ts> <task>: the task's planner launch, which a review that ran has.
launched() {
  event "$1" "$2" launch "{role: \"planner\", session: \"0000000${2#T}\", worktree: \"/w/1\", toolkits: []}"
}

# schedule <ts> <every_hours>
schedule() {
  event "$1" T713 architecture-schedule "{every_hours: $2, message: \"1563171945980370967\"}"
}

# ago <hours>: the UTC time that many hours before now.
ago() {
  date -u -d "$1 hours ago" +%FT%TZ
}

# plus <time> <hours>: the UTC time that many hours after <time>.
plus() {
  date -u -d "@$(($(date -u -d "$1" +%s) + $2 * 3600))" +%FT%TZ
}

# status_json: architecture status --json's fields that decide, on one line.
status_json() {
  run_bin -0 lib/architecture status --json
  jq -c '[.schema, (.schedule | if . == null then null else .every_hours end), .last.task, .running, .steps,
    .steps_error, .next, .due, .reasons, .since]' <<<"$output"
}

@test "--help prints the header, and a command line it does not take is a usage error" {
  run_bin -0 lib/architecture --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/lib/architecture")"
  assert_contains "$output" "architecture status [--json]"
  assert_contains "$output" "architecture digest [T<n>] [--json]"
  assert_contains "$output" "architecture render <html>"
  assert_contains "$output" "team-architecture-digest/2"
  run_bin -2 lib/architecture
  run_bin -2 lib/architecture status --text
  run_bin -2 lib/architecture status T3
  run_bin -2 lib/architecture due
  run_bin -2 lib/architecture digest T3 T4
  run_bin -2 lib/architecture digest 3
  run_bin -2 lib/architecture digest --json --json
}

@test "status: not scheduled with no architecture-schedule, nor with every_hours 0, even with a landed step" {
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled."
  assert_equal "$(status_json)" '["team-architecture-status/2",null,null,null,[],null,null,false,[],null]'

  schedule "$(ago 400)" 168
  schedule "$(ago 300)" 0
  local done_at
  done_at=$(ago 10)
  opened "$(ago 20)" T3 feature
  closed "$done_at" T3
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled. Landed: step 0 (T3, closed $done_at)."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/2\",null,null,null,[{\"step\":0,\"task\":\"T3\",\"closed\":\"$done_at\"}],null,null,false,[],null]"
}

@test "status: due weekly once every_hours have passed since the later of the schedule and the last review's opening" {
  local since
  since=$(ago 100)
  schedule "$since" 168
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Next due $(plus "$since" 168)."
  assert_equal "$(status_json)" "[\"team-architecture-status/2\",168,null,null,[],null,\"$(plus "$since" 168)\",false,[],null]"

  schedule "$since" 48
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). No review yet. Due since $(plus "$since" 48) (weekly)."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/2\",48,null,null,[],null,\"$(plus "$since" 48)\",true,[\"weekly\"],\"$(plus "$since" 48)\"]"

  # A review that ran counts from its opening; one closed with no launch never ran, so it does not.
  local opened_at
  opened_at=$(ago 60)
  opened "$opened_at" T9 architecture
  launched "$opened_at" T9
  closed "$(ago 59)" T9
  opened "$(ago 5)" T10 architecture
  closed "$(ago 4)" T10
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). Last: T9, opened $opened_at, closed. Due since $(plus "$opened_at" 48) (weekly)."
  # A task of another path is no review.
  opened "$(ago 2)" T11 retro
  launched "$(ago 2)" T11
  closed "$(ago 1)" T11
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/2\",48,\"T9\",null,[],null,\"$(plus "$opened_at" 48)\",true,[\"weekly\"],\"$(plus "$opened_at" 48)\"]"
}

@test "status: due when a step's Done by task closes after the last review's opening, before the weekly time" {
  local since done_at
  since=$(ago 30)
  schedule "$since" 168
  opened "$(ago 50)" T3 feature
  done_at=$(ago 20)
  closed "$done_at" T3
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Landed: step 0 (T3, closed $done_at). Due since $done_at (step 0 (T3))."
  assert_equal "$(status_json)" \
    "[\"team-architecture-status/2\",168,null,null,[{\"step\":0,\"task\":\"T3\",\"closed\":\"$done_at\"}],null,\"$(plus "$since" 168)\",true,[\"step 0 (T3)\"],\"$done_at\"]"

  # A step that landed before the schedule was logged is due from the schedule's time.
  local later
  later=$(ago 10)
  schedule "$later" 168
  assert_equal "$(status_json | jq -c '.[-1]')" "\"$later\""

  # A review opened after it takes that step; a step landing after the review's opening is due
  # again.
  local opened_at
  opened_at=$(ago 8)
  opened "$opened_at" T9 architecture
  launched "$opened_at" T9
  closed "$(ago 7)" T9
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8]]')" '[[],false,[]]'
  local t4_done
  t4_done=$(ago 3)
  opened "$(ago 9)" T4 feature
  closed "$t4_done" T4
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8], .[9]]')" \
    "[[{\"step\":1,\"task\":\"T4\",\"closed\":\"$t4_done\"}],true,[\"step 1 (T4)\"],\"$t4_done\"]"

  # Past the weekly time too, both reasons are given, and it is due since the earlier.
  schedule "$(ago 200)" 2
  run_bin -0 lib/architecture status
  assert_contains "$output" "Due since $(plus "$opened_at" 2) (weekly, step 1 (T4))."
}

@test "status: a step whose Done by task is still open, or never opened, does not land" {
  schedule "$(ago 30)" 168
  opened "$(ago 20)" T3 feature
  launched "$(ago 20)" T3
  steps_doc '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T5 |' '| 2 | c | 1 | x | - |'
  assert_equal "$(status_json | jq -c '[.[4], .[7], .[8]]')" '[[],false,[]]'
  closed "$(ago 1)" T3
  assert_equal "$(status_json | jq -c '[(.[4] | map(.task)), .[7], .[8]]')" '[["T3"],true,["step 0 (T3)"]]'
}

@test "status: not due while an architecture review is open, or two are, and running names the later" {
  local since
  since=$(ago 300)
  schedule "$since" 48
  opened "$(ago 40)" T3 feature
  closed "$(ago 30)" T3
  opened "$(ago 100)" T8 architecture
  launched "$(ago 100)" T8
  closed "$(ago 99)" T8
  local opened_at
  opened_at=$(ago 1)
  opened "$opened_at" T9 architecture
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). Last: T9, opened $opened_at, open. Running T9."
  assert_equal "$(status_json | jq -c '[.[2], .[3], .[4], .[7], .[8], .[9]]')" '["T9","T9",[],false,[],null]'

  # Two reviews open at once, neither closed: running names the later.
  local later_at
  later_at=$(ago 0)
  opened "$later_at" T10 architecture
  run_bin -0 lib/architecture status
  assert_equal "$output" \
    "Architecture reviews every 48h since $since (Discord 1563171945980370967). Last: T10, opened $later_at, open. Running T10."
  assert_equal "$(status_json | jq -c '[.[2], .[3], .[7], .[8], .[9]]')" '["T10","T10",false,[],null]'

  # A step whose Done by task closes after the later review's opening lands, and still nothing is
  # due while a review runs.
  local t4_done
  t4_done=$(plus "$later_at" 1)
  opened "$later_at" T4 feature
  closed "$t4_done" T4
  assert_equal "$(status_json | jq -c '[.[3], .[4], .[7], .[8], .[9]]')" \
    "[\"T10\",[{\"step\":1,\"task\":\"T4\",\"closed\":\"$t4_done\"}],false,[],null]"
}

@test "status: a doc it cannot read gives no steps and a steps_error line, and the weekly reason still decides" {
  local since
  since=$(ago 200)
  schedule "$since" 168
  opened "$(ago 40)" T3 feature
  closed "$(ago 30)" T3
  rm "$CODE_CHECKOUT/docs/rust-core.md"
  run_bin -0 --separate-stderr lib/architecture status
  assert_equal "$stderr" ""
  assert_equal "$output" \
    "Architecture reviews every 168h since $since (Discord 1563171945980370967). No review yet. Due since $(plus "$since" 168) (weekly).
steps_error: cannot read docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5], .[7], .[8]]')" '[[],"cannot read docs/rust-core.md",true,["weekly"]]'

  printf '%s\n' '# Doc' '| Step | Done by |' '| 0 | T3 |' >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md has no <!-- data: steps --> marker"]'
  printf '%s\n' '<!-- data: steps -->' '| Step | Done by |' '| - | - |' '| 0 | T3 |' >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md'"'"'s steps table has no closing marker"]'
  printf '%s\n' '<!-- data: steps -->' '| Step | Needs |' '| - | - |' '| 0 | T3 |' '<!-- /data: steps -->' \
    >"$CODE_CHECKOUT/docs/rust-core.md"
  assert_equal "$(status_json | jq -c '[.[4], .[5]]')" '[[],"docs/rust-core.md'"'"'s steps table has no Done by column"]'

  # Not scheduled, it is still no failure.
  schedule "$(ago 1)" 0
  rm "$CODE_CHECKOUT/docs/rust-core.md"
  run_bin -0 lib/architecture status
  assert_equal "$output" "Architecture reviews are not scheduled.
steps_error: cannot read docs/rust-core.md"
}

# The digest's fixtures: the registry naming agent-team's base, the port map tables of the copy's
# doc, a git history of its checkout, ADRs, taken queue items and proposals.

# registry: the fixture registry, whose agent-team's base is dev.
registry() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
}

# port_map <commands row>... -- <library row>...: append the port map's commands and library
# tables to the copy's doc, the hooks table empty.
port_map() {
  local doc=$CODE_CHECKOUT/docs/rust-core.md commands=() library=()
  while (($#)) && [[ $1 != -- ]]; do commands+=("$1"); shift; done
  [[ ${1:-} != -- ]] || shift
  library=("$@")
  printf '%s\n' '' '<!-- data: port-map-commands -->' '' '| Script | Crate | Seam | Step | Note |' '| - | - | - | - | - |' \
    "${commands[@]}" '' '<!-- /data: port-map-commands -->' '' '<!-- data: port-map-hooks -->' '' \
    '| Script | Crate | Seam | Step | Note |' '| - | - | - | - | - |' '' '<!-- /data: port-map-hooks -->' '' \
    '<!-- data: port-map-library -->' '' '| Path | Crate | Seam | Step | Note |' '| - | - | - | - | - |' \
    "${library[@]}" '' '<!-- /data: port-map-library -->' >>"$doc"
}

# commit_at <time> <subject> <path>...: a commit at <time> adding a line to each path, origin/dev
# moved to it, in a repository apart, since the copy's bin/ is links, whose git directory the first
# one names as the copy's checkout's.
commit_at() {
  local at=$1 subject=$2 path repo=$BATS_TEST_TMPDIR/history
  shift 2
  if [[ ! -d $repo/.git ]]; then
    git init -q -b dev "$repo"
    printf 'gitdir: %s\n' "$repo/.git" >"$CODE_CHECKOUT/.git"
  fi
  for path in "$@"; do
    mkdir -p "$repo/$(dirname "$path")"
    echo "$subject" >>"$repo/$path"
  done
  git -C "${repo:?}" add -- "$@"
  GIT_AUTHOR_DATE=$at GIT_COMMITTER_DATE=$at git -C "${repo:?}" commit -q -m "$subject"
  git -C "${repo:?}" update-ref refs/remotes/origin/dev HEAD
}

# adr <file> <status> <describes> <title>: an ADR of the copy's checkout.
adr() {
  mkdir -p "$CODE_CHECKOUT/docs/adr"
  printf '%s\n' --- 'layer: implementation' 'kind: adr' "describes: [$3]" 'verified: 2026-12-03' 'sources: [T1]' \
    "status: $2" --- '' "# $4" '' 'Why.' >"$CODE_CHECKOUT/docs/adr/$1"
}

# item <path under tasks/> <front matter line>... -- <body line>...: a queue item in the team home,
# as a task's tasks/T<n>/queued/ holds one taken before proposals.
item() {
  local file=$TEAM_HOME/tasks/$1 front=() body=()
  shift
  while (($#)) && [[ $1 != -- ]]; do front+=("$1"); shift; done
  [[ ${1:-} != -- ]] || shift
  body=("$@")
  mkdir -p "$(dirname "$file")"
  printf '%s\n' --- 'project: agent-team' 'priority: 3' 'size: S' "${front[@]}" --- '' '# Item' '' "${body[@]}" >"$file"
}

# proposed <ts> <proposal> <kind> <summary> [<body line>...]: a proposal by hand, its body, the
# lines given, in the proposals store.
proposed() {
  local body hash
  body=$(printf '%s\n' '# Proposal' "${@:5}")
  hash=$(printf '%s' "$body" | sha256sum | cut -d' ' -f1)
  mkdir -p "$TEAM_HOME/proposals"
  printf '%s' "$body" >"$TEAM_HOME/proposals/$hash.md"
  event "$1" team proposal-proposed "$(jq -cn --arg p "$2" --arg k "$3" --arg s "$4" --arg h "$hash" \
    '{proposal: $p, kind: $k, project: "agent-team", summary: $s, priority: 3, size: "S", body: $h}')"
}

# amended <ts> <proposal> <jq object of fields>: an amend of a proposal by hand.
amended() {
  event "$1" team proposal-amended "$(jq -cn --arg p "$2" "{proposal: \$p} + $3")"
}

# notes <ts> <proposal> <from task>...: a review-notes proposal by hand, from those tasks.
notes() {
  proposed "$1" "$2" review-notes "$2"
  amended "$1" "$2" "$(jq -cn '{from: $ARGS.positional}' --args "${@:3}")"
}

# finding <ts> <finding> <proposal> <note> [design]: a finding recorded by hand.
finding() {
  event "$1" "${2%%/*}" finding-recorded "$(jq -cn --arg f "$2" --arg p "$3" --arg n "$4" --arg d "${5:-}" \
    '{finding: $f, proposal: $p, note: $n, design: ($d == "design")}')"
}

# review <ts> <task>, asked <ts> <task> <id> <text>, answered <ts> <task> <id>
review() {
  event "$1" "$2" review '{verdict: "findings", head: "0123456789abcdef"}'
}
asked() {
  ledger_line --arg ts "$1" --arg t "$2" --arg id "$3" --arg text "$4" '{ts: $ts, task: $t, event: "asked", id: $id, text: $text}'
}
answered() {
  ledger_line --arg ts "$1" --arg t "$2" --arg id "$3" '{ts: $ts, task: $t, event: "answered", id: $id, answer: "1"}'
}

# digest_json <filter> [<argument>...]: digest --json's output through <filter>, on one line, and
# a failure when digest fails. It leaves bats' output alone, as it runs in a command substitution.
digest_json() {
  local json
  json=$("$CODE_CHECKOUT/bin/lib/architecture" digest "${@:2}" --json) || return
  jq -c "$1" <<<"$json"
}

# A window of reviews: T50, an architecture review that ran 200 hours ago, and T60, this one, opened
# 10 hours ago; the ledger starts 900 hours ago.
# previous_review sets PREVIOUS_AT; this_review, logged after the window's events, THIS_AT.
previous_review() {
  PREVIOUS_AT=$(ago 200)
  opened "$(ago 900)" T1 feature
  opened "$PREVIOUS_AT" T50 architecture "Architecture review 1"
  launched "$PREVIOUS_AT" T50
  closed "$(ago 199)" T50
}
this_review() {
  THIS_AT=$(ago 10)
  opened "$THIS_AT" T60 architecture "Architecture review 2"
  launched "$THIS_AT" T60
}

@test "digest: a task that is no architecture review is a usage error, and the window runs from the last review that ran to T<n>'s opening, or to now" {
  registry
  local start first never second
  start=$(ago 300) first=$(ago 200) never=$(ago 150) second=$(ago 100)
  opened "$start" T3 feature
  run_bin -2 lib/architecture digest T3
  assert_contains "$output" "T3 is not an architecture review task: it has no opened event with the path architecture"
  run_bin -2 lib/architecture digest T99
  assert_contains "$output" "T99 is not an architecture review task"

  opened "$first" T5 architecture
  launched "$first" T5
  closed "$(ago 199)" T5
  # T6 closed with no launch: it never ran, so it is no window's previous review.
  opened "$never" T6 architecture
  closed "$(ago 149)" T6
  opened "$second" T7 architecture
  launched "$second" T7
  assert_equal "$(digest_json '[.schema, .window]' T7)" \
    "[\"team-architecture-digest/2\",{\"task\":\"T7\",\"previous\":\"T5\",\"since\":\"$first\",\"until\":\"$second\"}]"
  assert_equal "$(digest_json .window T5)" "{\"task\":\"T5\",\"previous\":null,\"since\":\"$start\",\"until\":\"$first\"}"
  assert_equal "$(digest_json .window T6)" "{\"task\":\"T6\",\"previous\":\"T5\",\"since\":\"$first\",\"until\":\"$never\"}"
  # A dry run runs from the latest review that ran to now.
  local before
  before=$(date -u +%s)
  assert_equal "$(digest_json '[.window.task, .window.previous, .window.since]')" "[null,\"T7\",\"$second\"]"
  (($(date -u -d "$(digest_json .window.until | jq -r .)" +%s) >= before))
}

@test "digest: the four numbers, each against its baseline, from hand-counted fixtures" {
  registry
  # Before the window, in ledger order: the tasks' openings, T3's first review, and T2's 9 reviews,
  # close and pause.
  local t
  for t in T2 T3 T4 T5 T6 T8 T10; do opened "$(ago 400)" "$t" feature; done
  review "$(ago 300)" T3
  for t in 1 2 3 4 5 6 7 8 9; do review "$(ago 260)" T2; done
  asked "$(ago 255)" T2 design-dddd4444 "T2 is paused for a design look: the churn alarm: findings 1 of the review of dddd4444 sit in what the fix since the last review added, as findings 1 of the review of eeee5555 did."
  closed "$(ago 250)" T2
  previous_review
  # Reviews per task: of the tasks that closed in the window with a review, T3 has 2 (one from
  # before the window), T4 5 and T5 3, a median of 3; T6 closed with none, T2 closed before the
  # window and T8 never closed.
  review "$(ago 160)" T3
  closed "$(ago 150)" T3
  for t in 1 2 3 4 5; do review "$(ago 145)" T4; done
  closed "$(ago 140)" T4
  for t in 1 2 3; do review "$(ago 135)" T5; done
  closed "$(ago 130)" T5
  closed "$(ago 125)" T6
  for t in 1 2 3 4; do review "$(ago 120)" T8; done
  # The review-notes share: of the tasks opened in the window but topics, T60 included, T11, T12 and
  # T13 are review notes by their titles, in any case, and T14 and T60 are not: 3 of 5.
  opened "$(ago 110)" T11 small "T10's review notes"
  opened "$(ago 100)" T12 small "T11's Review Notes"
  opened "$(ago 90)" T13 small "The review notes of the week"
  opened "$(ago 80)" T14 feature "Something else"
  opened "$(ago 70)" T15 topic "Talk about review notes"
  # The fix-chain depth: T11 took T10's notes item before proposals, T12 T11's notes proposal, and
  # T13 a batch with T12's and T4's, so a chain of four tasks ends in T13; T14's item from T13 is no
  # review-notes item, nor T15's proposal a review-notes one, and T13's own notes proposal is not
  # opened yet.
  item T11/queued/agent-team-t10-review-notes.md 'from: T10' 'opened: T11'
  notes "$(ago 101)" agent-team-t11-review-notes T11
  event "$(ago 100)" T12 proposal-opened '{proposal: "agent-team-t11-review-notes"}'
  item T13/queued/agent-team-review-notes-2026-12-01.md 'from: T12, T4' 'opened: T13'
  item T14/queued/agent-team-t13-follow-up.md 'from: T13' 'opened: T14'
  proposed "$(ago 75)" agent-team-t13-work work "Work from T13"
  amended "$(ago 75)" agent-team-t13-work '{from: ["T13"]}'
  event "$(ago 70)" T15 proposal-opened '{proposal: "agent-team-t13-work"}'
  notes "$(ago 70)" agent-team-t13-review-notes T13
  # The pauses: T4's at its 3rd review with findings, T5's at its 6th and the churn alarm.
  asked "$(ago 144)" T4 design-aaaa1111 "T4 is paused for a design look: its PR's 3rd review with findings."
  asked "$(ago 134)" T5 design-bbbb2222 "T5 is paused for a design look: its PR's 6th review with findings; and the churn alarm: findings 1 of the review of bbbb2222 sit in what the fix since the last review added, as findings 2 of the review of cccc3333 did."
  asked "$(ago 133)" T5 plan "T5's plan is ready for your approval."
  # A planner's design question of an id other than design-<head8> is no pause.
  asked "$(ago 132)" T5 design-1 "T5: six design choices from the planner, each with its recommendation."
  this_review

  assert_equal "$(digest_json .numbers T60)" \
    '{"reviews_per_task":{"value":3,"tasks":3,"baseline":3},"notes_share":{"value":60,"notes":3,"opened":5,"baseline":26},"fix_chain":{"value":4,"chain":["T10","T11","T12","T13"],"baseline":3},"pauses":{"value":2,"reviews":2,"churn":1,"baseline":0}}'
  run_bin -0 lib/architecture digest T60
  assert_equal "$(sed -n 1,7p <<<"$output")" \
    "Numbers, $PREVIOUS_AT to $THIS_AT, architecture review T60, previous review T50:
| Number | Now | Baseline |
| - | - | - |
| Reviews per task, the median over 3 tasks closed with a review | 3 | 3 |
| Review-notes share, 3 of 5 tasks opened but topics | 60% | 26% |
| Fix-chain depth, T10 > T11 > T12 > T13 | 4 | 3 |
| Design pauses, 2 at a review count and 1 at the churn alarm | 2 | 0 |"

  # The depth counts tasks, as the baseline's chains three deep do: with T13's batch gone, the chain
  # of a root, its follow-up and that one's, T10 > T11 > T12, ending in T12 opened in the window, is
  # 3.
  rm -- "${TEAM_HOME:?}/tasks/T13/queued/agent-team-review-notes-2026-12-01.md"
  assert_equal "$(digest_json .numbers.fix_chain T60)" '{"value":3,"chain":["T10","T11","T12"],"baseline":3}'
  item T13/queued/agent-team-review-notes-2026-12-01.md 'from: T12, T4' 'opened: T13'

  # A dry run runs after T60's opening: T8 (4 reviews) and T9 (3) closing in it give the mean of the
  # middle two, 3.5, and nothing opened or paused in it.
  for t in 1 2 3; do review "$(ago 5)" T9; done
  closed "$(ago 4)" T8
  closed "$(ago 3)" T9
  assert_equal "$(digest_json '.numbers | map_values(.value)')" \
    '{"reviews_per_task":3.5,"notes_share":null,"fix_chain":0,"pauses":0}'
  run_bin -0 lib/architecture digest
  assert_contains "$output" "Numbers, $THIS_AT to "
  assert_contains "$output" ", dry run, previous review T60:"
  assert_contains "$output" "| Reviews per task, the median over 2 tasks closed with a review | 3.5 | 3 |"
  assert_contains "$output" "| Review-notes share, 0 of 0 tasks opened but topics | - | 26% |"
  assert_contains "$output" "| Fix-chain depth, no follow-up | 0 | 3 |"
  assert_contains "$output" "| Design pauses, 0 at a review count and 0 at the churn alarm | 0 | 0 |"
}

@test "digest: the hot spots and the guard family's commits, from the code checkout's history of origin/dev" {
  registry
  previous_review
  this_review
  steps_doc '| 0 | a | - | x | T3 |' '| 8 | g | 7 | x | - |'
  port_map '| `bin/team-a` | `team-core` | `none` | 5 | |' -- '| `bin/lib/b` | `team-core` | `none` | after | |' \
    '| `bin/lib/c` | `team-core` | `none` | - | |' '| `bin/hooks/` | `team-guard` | `harness` | 8 | Every hook |' \
    '| `bin/lib/command_rules.py` | `team-guard` | `harness` | 8 | |'
  adr 0014-guard-fixes.md accepted 'bin/hooks/command-guard, bin/lib/command_rules.py' 'Guard fixes close only real holes'
  # Before the 30 days to the window's end; in those 30 days, before the window; in the window;
  # after it.
  commit_at "$(ago 800)" "feat: start" bin/team-a bin/lib/b bin/lib/c crates/x/src/lib.rs docs/d.md \
    bin/hooks/command-guard bin/lib/command_rules.py
  commit_at "$(ago 500)" "fix: guard" bin/hooks/command-guard docs/d.md
  commit_at "$(ago 150)" "feat: b" bin/lib/b crates/x/src/lib.rs
  commit_at "$(ago 120)" "fix: b again" bin/lib/b bin/team-a
  commit_at "$(ago 100)" "fix(guard): c" bin/hooks/command-guard bin/lib/c
  commit_at "$(ago 5)" "fix: late" bin/lib/c bin/lib/command_rules.py

  # In scope: crates/, a step of - or after, or no row; bin/team-a (5) and the hooks (8) are
  # counted.
  assert_equal "$(digest_json '[.hot_spots, .git_error]' T60)" \
    '[{"base":"dev","files":[{"path":"bin/lib/b","window":2,"days_30":2,"step":"after"},{"path":"bin/lib/c","window":1,"days_30":1,"step":"-"},{"path":"crates/x/src/lib.rs","window":1,"days_30":1,"step":null}],"out_of_scope":{"files":2,"commits":2},"largest":[{"path":"bin/lib/b","lines":3,"step":"after"},{"path":"bin/lib/c","lines":3,"step":"-"},{"path":"crates/x/src/lib.rs","lines":2,"step":null},{"path":"docs/d.md","lines":2,"step":null}]},null]'
  # The guard family is ADR 0014's paths: one commit in the window, a fix, and three to the window's
  # end, two of them fixes.
  assert_equal "$(digest_json .guard T60)" \
    '{"paths":["bin/hooks/command-guard","bin/lib/command_rules.py"],"window":{"commits":1,"fixes":1},"all":{"commits":3,"fixes":2}}'
  run_bin -0 lib/architecture digest T60
  assert_contains "$output" "Hot spots on origin/dev, 3 in scope; 2 files out of scope, in 2 commits:
  bin/lib/b: 2 in the window, 2 in 30 days, step after
  bin/lib/c: 1 in the window, 1 in 30 days, step -
  crates/x/src/lib.rs: 1 in the window, 1 in 30 days, no port map row
Largest in scope:
  bin/lib/b: 3 lines, step after
  bin/lib/c: 3 lines, step -
  crates/x/src/lib.rs: 2 lines, no port map row
  docs/d.md: 2 lines, no port map row"
  assert_contains "$output" "Guard, until step 8 lands (bin/hooks/command-guard, bin/lib/command_rules.py):
  the window: 1 commit, 1 fix; to the window's end: 3 commits, 2 fixes"

  # Once step 8's Done by names its task, the guard is no longer the standing focus.
  steps_doc '| 0 | a | - | x | T3 |' '| 8 | g | 7 | x | T9 |'
  assert_equal "$(digest_json .guard T60)" null
  run_bin -0 lib/architecture digest T60
  assert_contains "$output" "Guard: none, since step 8's Done by names its task"

  # A step 8 split in parts ends the guard with its first part, the confinement.
  steps_doc '| 0 | a | - | x | T3 |' '| 8a | g | 7 | x | T9 |' '| 8b | h | 8a | x | - |'
  assert_equal "$(digest_json .guard T60)" null
  steps_doc '| 0 | a | - | x | T3 |' '| 8a | g | 7 | x | - |' '| 8b | h | 8a | x | T9 |'
  assert_equal "$(digest_json .guard T60 | jq -r .paths[0])" bin/hooks/command-guard
}

@test "digest: the pending findings, the ones expired in the window, the open rules, the redesigns, the pauses, the merged PRs, the ADRs and the previous review" {
  registry
  previous_review
  opened "$(ago 190)" T4 feature "Fix the thing"
  event "$(ago 185)" T4 pr '{url: "https://github.com/Chan-Software-Services/agent-team/pull/12", head: "0123456789abcdef"}'
  asked "$(ago 180)" T4 design-aaaa1111 "T4 is paused for a design look: its PR's 3rd review with findings."
  opened "$(ago 175)" T5 small "Another"
  asked "$(ago 170)" T5 design-bbbb2222 "T5 is paused for a design look: its PR's 3rd review with findings."
  event "$(ago 160)" T4 merged '{pr: 12, merge: "abcdef0", head: "0123456", by: "someone",
    url: "https://github.com/Chan-Software-Services/agent-team/pull/12"}'
  this_review
  answered "$(ago 5)" T4 design-aaaa1111
  # T7's notes of two reviews wait on the triage, its proposal named by teamd; T8's one was let go;
  # of T6's, one expired in the window and one before it, which the previous review listed.
  local r1 r2 r3 e1 e2
  r1=$(ago 150) r2=$(ago 140) r3=$(ago 400) e1=$(ago 250) e2=$(ago 50)
  proposed "$(ago 150)" agent-team-t7-review-notes review-notes "agent-team: T7's review notes" \
    '' '## The review of 01234567, pass' '' "Review: $r1, head 0123456789abcdef, -" '' \
    '- Note 2 (change): Rename the helper' '    More of note 2.' '- Note 3 (before, design): A special case the lifecycle would remove' \
    '' '## The review of 89abcdef, findings' '' "Review: $r2, head 89abcdef01234567, -" '' "- Note 2 (change): The later review's note 2"
  finding "$(ago 150)" "T7/$r1/2" agent-team-t7-review-notes change
  finding "$(ago 150)" "T7/$r1/3" agent-team-t7-review-notes before design
  finding "$(ago 140)" "T7/$r2/2" agent-team-t7-review-notes change
  proposed "$(ago 150)" agent-team-t8-review-notes review-notes "agent-team: T8's review notes"
  finding "$(ago 150)" "T8/$r1/1" agent-team-t8-review-notes change
  event "$(ago 120)" T8 finding-triaged "{finding: \"T8/$r1/1\", fate: \"drop\"}"
  proposed "$(ago 400)" agent-team-t6-review-notes review-notes "agent-team: T6's review notes"
  finding "$(ago 400)" "T6/$r3/4" agent-team-t6-review-notes change
  finding "$(ago 400)" "T6/$r3/5" agent-team-t6-review-notes before
  event "$e1" T6 finding-expired "{finding: \"T6/$r3/5\"}"
  event "$e2" T6 finding-expired "{finding: \"T6/$r3/4\"}"
  # The open rule proposals, in the order proposed: one proposed and one a fact amended to a rule;
  # an approved rule, filed as a memory, a dropped rule and a fact are not.
  proposed "$(ago 142)" memory-one rule "Run the suite before a push"
  proposed "$(ago 141)" memory-two rule "Name each test by what it holds"
  event "$(ago 130)" team proposal-approved '{proposal: "memory-two", by: "coordinator", reason: "a rule"}'
  proposed "$(ago 140)" memory-three fact "A fact turned rule"
  amended "$(ago 130)" memory-three '{kind: "rule", summary: "Keep one writer"}'
  proposed "$(ago 140)" memory-four rule "A rule let go"
  event "$(ago 130)" team proposal-dropped '{proposal: "memory-four", reason: "not one"}'
  proposed "$(ago 140)" memory-five fact "Only a fact"
  # The redesigns waiting on the architecture review; one waiting on Daniel is not.
  proposed "$(ago 139)" agent-team-redesign-t9 redesign "T9 redesigned in the architecture review"
  amended "$(ago 139)" agent-team-redesign-t9 \
    '{from: ["T9"], waits: "the next architecture review'"'"'s triage (bin/lib/architecture)"}'
  proposed "$(ago 139)" agent-team-other redesign "Another"
  amended "$(ago 139)" agent-team-other '{from: ["T3"], waits: "Daniel'"'"'s word"}'
  adr 0001-one-log.md accepted 'crates/team-model/, bin/lib/ledger.jq' 'One log'
  adr 0002-old.md 'superseded by 0003' 'bin/lib/x' 'An old rule'
  adr 0003-new.md accepted 'bin/lib/x' 'A new rule'
  adr 2026-12-16-dated.md accepted 'bin/lib/x' 'A dated rule'

  assert_equal "$(digest_json .notes T60)" "$(jq -cn --arg r1 "$r1" --arg r2 "$r2" --arg r3 "$r3" --arg ended "$e2" '
    {items: [{proposal: "agent-team-t7-review-notes", from: ["T7"], notes: [
      {finding: "T7/\($r1)/2", n: 2, scope: "change", design: false, text: "Rename the helper", review: "01234567"},
      {finding: "T7/\($r1)/3", n: 3, scope: "before", design: true, text: "A special case the lifecycle would remove", review: "01234567"},
      {finding: "T7/\($r2)/2", n: 2, scope: "change", design: false, text: "The later review'"'"'s note 2", review: "89abcdef"}]}],
     expired: [{finding: "T6/\($r3)/4", task: "T6", n: 4, scope: "change", ended: $ended, proposal: "agent-team-t6-review-notes"}],
     redesigns: [{proposal: "agent-team-redesign-t9", from: ["T9"], summary: "T9 redesigned in the architecture review"}]}')"
  assert_equal "$(digest_json '[.rules, .findings_error, .queue_error]' T60)" \
    '[[{"proposal":"memory-one","project":"agent-team","summary":"Run the suite before a push","state":"proposed"},{"proposal":"memory-three","project":"agent-team","summary":"Keep one writer","state":"proposed"}],null,null]'
  assert_equal "$(digest_json '[.pauses[] | [.task, .title, .id, .answered, .pr]]' T60)" \
    '[["T4","Fix the thing","design-aaaa1111",true,"https://github.com/Chan-Software-Services/agent-team/pull/12"],["T5","Another","design-bbbb2222",false,null]]'
  assert_equal "$(digest_json '[.merged[] | [.task, .title, .pr, .url]]' T60)" \
    '[["T4","Fix the thing",12,"https://github.com/Chan-Software-Services/agent-team/pull/12"]]'
  assert_equal "$(digest_json .adrs T60)" \
    '[{"number":"0001","title":"One log","status":"accepted","describes":["crates/team-model/","bin/lib/ledger.jq"]},{"number":"0002","title":"An old rule","status":"superseded by 0003","describes":["bin/lib/x"]},{"number":"0003","title":"A new rule","status":"accepted","describes":["bin/lib/x"]},{"number":"2026-12-16-dated","title":"A dated rule","status":"accepted","describes":["bin/lib/x"]}]'
  # T50's report is not there, nor Daniel's answer to its architecture ask.
  assert_equal "$(digest_json .previous T60)" '{"task":"T50","report":null,"answered":false}'

  run_bin -0 lib/architecture digest T60
  assert_contains "$output" "Notes, 1 proposal waiting on the triage:
  agent-team-t7-review-notes, from T7:
    T7/$r1/2, note 2 (change), review 01234567: Rename the helper
    T7/$r1/3, note 3 (before, design), review 01234567: A special case the lifecycle would remove
    T7/$r2/2, note 2 (change), review 89abcdef: The later review's note 2
Expired since the last review (1):
  T6/$r3/4, note 4 (change), expired $e2, in agent-team-t6-review-notes
Rules (2):
  memory-one (proposed, agent-team): Run the suite before a push
  memory-three (proposed, agent-team): Keep one writer
Redesigns, 1 proposal waiting on the triage:
  agent-team-redesign-t9, from T9: T9 redesigned in the architecture review
Pauses (2):
  $(jq -r 'select(.event == "asked" and .id == "design-aaaa1111") | .ts' "$TEAM_HOME/ledger.jsonl") T4 design-aaaa1111 (Fix the thing), answered, https://github.com/Chan-Software-Services/agent-team/pull/12
  $(jq -r 'select(.event == "asked" and .id == "design-bbbb2222") | .ts' "$TEAM_HOME/ledger.jsonl") T5 design-bbbb2222 (Another), awaiting Daniel's answer, no PR
Merged (1):
  $(jq -r 'select(.event == "merged") | .ts' "$TEAM_HOME/ledger.jsonl") T4 (Fix the thing): https://github.com/Chan-Software-Services/agent-team/pull/12
ADRs (4):
  0001, accepted: One log (crates/team-model/, bin/lib/ledger.jq)
  0002, superseded by 0003: An old rule (bin/lib/x)
  0003, accepted: A new rule (bin/lib/x)
  2026-12-16-dated, accepted: A dated rule (bin/lib/x)"
  assert_contains "$output" "Previous review: T50, no report at tasks/T50/scratch/report.md, Daniel did not answer its architecture ask"

  mkdir -p "$TEAM_HOME/tasks/T50/scratch"
  echo '# Report' >"$TEAM_HOME/tasks/T50/scratch/report.md"
  answered "$(ago 199)" T50 architecture
  assert_equal "$(digest_json .previous T60)" \
    "{\"task\":\"T50\",\"report\":\"$TEAM_HOME/tasks/T50/scratch/report.md\",\"answered\":true}"
  run_bin -0 lib/architecture digest T60
  assert_contains "$output" "Previous review: T50, its report $TEAM_HOME/tasks/T50/scratch/report.md, Daniel answered its architecture ask"

  # With no previous review, no redesign waiting and none paused or merged, each section says none;
  # the findings pending are those of now, and the one expired in T50's window is T50's.
  event "$(ago 1)" team proposal-dropped '{proposal: "agent-team-redesign-t9", reason: "triaged"}'
  rm -r "${CODE_CHECKOUT:?}/docs/adr"
  run_bin -0 lib/architecture digest T50
  assert_contains "$output" "Expired since the last review (1):
  T6/$r3/5, note 5 (before), expired $e1, in agent-team-t6-review-notes
Rules (2):"
  assert_contains "$output" "Redesigns: none
Pauses: none
Merged: none
ADRs: none"
  assert_contains "$output" "Previous review: none"
  assert_equal "$(digest_json '[.notes.redesigns, .pauses, .merged, .adrs, .previous, (.notes.items | length)]' T50)" '[[],[],[],[],null,1]'
}

@test "digest: findings teamd cannot list give notes and expired not read, and a findings_error line" {
  registry
  previous_review
  this_review
  rm -f "$CODE_CHECKOUT/bin/team"
  printf '%s\n' '#!/bin/sh' 'echo "team: a warning first" >&2' 'echo "team: teamd did not answer" >&2' 'exit 75' >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  assert_equal "$(digest_json '[.notes.items, .notes.expired, .findings_error]' T60)" \
    '[null,null,"team findings list failed: team: teamd did not answer"]'
  run_bin -0 lib/architecture digest T60
  assert_contains "$output" "Notes: not read
Expired: not read
findings_error: team findings list failed: team: teamd did not answer
Rules: not read
Redesigns: not read
queue_error: team queue list failed: team: teamd did not answer"
}

@test "digest: a code checkout that is no repository gives no hot spots and no guard counts, and a git_error line" {
  registry
  previous_review
  opened "$(ago 100)" T11 small "T10's review notes"
  this_review
  steps_doc '| 8 | g | 7 | x | - |'
  adr 0014-guard-fixes.md accepted 'bin/hooks/command-guard' 'Guard fixes close only real holes'
  run_bin -0 --separate-stderr lib/architecture digest T60 --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '[.hot_spots, .guard, .numbers.notes_share.value, (.adrs | length)]' <<<"$output")" \
    '[{"base":"dev","files":[],"out_of_scope":null,"largest":[]},{"paths":["bin/hooks/command-guard"],"window":null,"all":null},50,1]'
  # git's own words after "not a git repository" differ with GIT_DISCOVERY_ACROSS_FILESYSTEM.
  assert_contains "$(jq -r .git_error <<<"$output")" \
    "cannot read origin/dev in $CODE_CHECKOUT: fatal: not a git repository"
  run_bin -0 --separate-stderr lib/architecture digest T60
  assert_contains "$output" "Hot spots on origin/dev: not read
Largest in scope: not read
git_error: cannot read origin/dev in $CODE_CHECKOUT: fatal: not a git repository"
  assert_contains "$output" "Guard, until step 8 lands (bin/hooks/command-guard): not read"
  assert_contains "$output" "| Review-notes share, 1 of 2 tasks opened but topics | 50% | 26% |"

  # A registry with no agent-team says so in git_error.
  rm "$TEAM_HOME/projects.toml"
  assert_equal "$(digest_json '[.hot_spots.base, (.git_error | startswith("cannot read agent-team'"'"'s base from the registry: "))]' T60)" \
    '[null,true]'
}

# The stub Chrome render runs through TEAM_CHROME: its --dump-dom call prints the page as dumped,
# the height the added script wrote ($STUB_FIXTURES/height, 2400 unless set) on its root element,
# and its --screenshot call writes a PNG's signature. Each call's arguments are a line of
# $STUB_CALLS/chrome.log, and the page the dump read is copied to $STUB_CALLS/dumped.html.
stub_chrome() {
  stub_command chrome
  export TEAM_CHROME=$BATS_TEST_TMPDIR/stubs/chrome
  stub_script chrome <<'SH'
height=$(cat "$STUB_FIXTURES/height" 2>/dev/null || echo 2400)
for arg; do
  case $arg in
    --dump-dom) dump=1 ;;
    --screenshot=*) printf '\x89PNG\r\n\x1a\n' >"${arg#*=}" ;;
    file://*) page=${arg#file://} ;;
  esac
done
if [[ -n ${dump:-} ]]; then
  cp "${page//%20/ }" "$STUB_CALLS/dumped.html"
  printf '<html lang="en" data-team-render-height="%s"><head></head><body></body></html>\n' "$height"
fi
SH
}

# chrome_call <n> <name>: the value of the stub Chrome's call <n>'s --<name>=<value>.
chrome_call() {
  sed -n "$1p" "$STUB_CALLS/chrome.log" | jq -r --arg name "--$2=" '.[] | select(startswith($name)) | .[($name | length):]'
}

# chrome_flags <n>: the stub Chrome's call <n>'s arguments but its profile, window size,
# screenshot and page.
chrome_flags() {
  sed -n "$1p" "$STUB_CALLS/chrome.log" | jq -r '[.[] | select(test("^--(user-data-dir|window-size|screenshot)=") | not)] | .[:-1] | join(" ")'
}

# report_page: a report page in a directory whose name has a space, printing its path.
report_page() {
  local dir="$BATS_TEST_TMPDIR/task dir"
  mkdir -p "$dir"
  printf '%s\n' '<!doctype html>' '<html><head><title>Report</title></head>' '<body><h1>Candidates</h1></body>' '</html>' \
    >"$dir/report.html"
  printf '%s\n' "$dir/report.html"
}

@test "render: a dump of a copy that reads the page's height, then a 1280-pixel-wide screenshot of it, beside the page" {
  stub_chrome
  local page dir
  page=$(report_page)
  dir=${page%/*}
  cp "$page" "$BATS_TEST_TMPDIR/before.html"
  run_bin -0 --separate-stderr lib/architecture render "$page"
  assert_equal "$output" "$dir/report.png"
  assert_equal "$stderr" ""
  assert_equal "$(head -c 8 "$dir/report.png" | od -An -tx1 | tr -d ' \n')" "89504e470d0a1a0a"
  cmp "$page" "$BATS_TEST_TMPDIR/before.html"
  assert_equal "$(wc -l <"$STUB_CALLS/chrome.log")" 2
  # The first pass dumps a copy of the page, beside it, whose added script writes its height.
  assert_equal "$(chrome_flags 1)" \
    "--headless=new --disable-gpu --hide-scrollbars --no-first-run --no-default-browser-check --disable-extensions --disable-background-networking --disable-component-update --disable-sync --mute-audio --force-device-scale-factor=1 --virtual-time-budget=10000 --dump-dom"
  assert_equal "$(chrome_call 1 window-size)" "1280,800"
  local copy
  copy=$(sed -n 1p "$STUB_CALLS/chrome.log" | jq -r 'last')
  [[ $copy == "file://${dir// /%20}/."*.html ]]
  assert_equal "$(grep -c 'data-team-render-height\|teamRenderHeight' "$STUB_CALLS/dumped.html")" 1
  assert_equal "$(grep -n '</body>' "$STUB_CALLS/dumped.html" | cut -d: -f1)" 3
  [[ $(sed -n 3p "$STUB_CALLS/dumped.html") == '<body><h1>Candidates</h1><script>'*'</script></body>' ]]
  # The second pass screenshots the page itself at that height, beside it.
  assert_equal "$(chrome_flags 2)" \
    "--headless=new --disable-gpu --hide-scrollbars --no-first-run --no-default-browser-check --disable-extensions --disable-background-networking --disable-component-update --disable-sync --mute-audio --force-device-scale-factor=1 --virtual-time-budget=10000"
  assert_equal "$(chrome_call 2 window-size)" "1280,2400"
  assert_equal "$(sed -n 2p "$STUB_CALLS/chrome.log" | jq -r 'last')" "file://${dir// /%20}/report.html"
  [[ $(chrome_call 2 screenshot) == "$dir/."*.png ]]
  # Each run had a fresh profile, and nothing but the page and its PNG is left.
  [[ ! -e $(chrome_call 1 user-data-dir) && ! -e $(chrome_call 2 user-data-dir) ]]
  assert_equal "$(ls -A "$dir")" "report.html
report.png"
}

@test "render: a page taller than 16,000 pixels is cut there, stderr saying so" {
  stub_chrome
  local page dir
  page=$(report_page)
  dir=${page%/*}
  echo 23456 >"$STUB_FIXTURES/height"
  run_bin -0 --separate-stderr lib/architecture render "$page"
  assert_equal "$output" "$dir/report.png"
  assert_equal "$stderr" "architecture: $page is 23456 pixels tall; its PNG holds the first 16000"
  assert_equal "$(chrome_call 2 window-size)" "1280,16000"
  echo 16000 >"$STUB_FIXTURES/height"
  run_bin -0 --separate-stderr lib/architecture render "$page"
  assert_equal "$stderr" ""
  assert_equal "$(chrome_call 4 window-size)" "1280,16000"
}

@test "render: each Chrome run is bounded by 90 seconds, then killed 5 seconds after its TERM" {
  stub_chrome
  local page
  page=$(report_page)
  # The machine's timeout runs each call, through a stub that logs it, ahead of macOS's GNU tools.
  command -v timeout >"$STUB_FIXTURES/timeout.real"
  printf '%s\n' 'exec "$(<"$STUB_FIXTURES/timeout.real")" "$@"' >"$STUB_FIXTURES/timeout.sh"
  stub_command timeout
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  run_bin -0 lib/architecture render "$page"
  assert_equal "$(jq -r --arg chrome "$TEAM_CHROME" 'select(.[3] == $chrome) | .[:3] | join(" ")' "$STUB_CALLS/timeout.log")" "-k 5 90
-k 5 90"
}

@test "render: with no Chrome, a failed run or no PNG, stderr says why, the old PNG goes, the page stays, exit 1" {
  stub_chrome
  local page dir fixture reason chrome
  page=$(report_page)
  dir=${page%/*}
  cp "$page" "$BATS_TEST_TMPDIR/before.html"
  while IFS='|' read -r fixture reason; do
    echo old >"$dir/report.png"
    case $fixture in
      missing) chrome=$BATS_TEST_TMPDIR/no-chrome ;;
      *) chrome=$BATS_TEST_TMPDIR/stubs/chrome
         printf '%s\n' "$fixture" >"$STUB_FIXTURES/chrome.sh" ;;
    esac
    TEAM_CHROME=$chrome run_bin -1 --separate-stderr lib/architecture render "$page"
    assert_equal "$output" ""
    assert_equal "$stderr" "architecture: no PNG of $page: $reason"
    cmp "$page" "$BATS_TEST_TMPDIR/before.html"
    assert_equal "$(ls -A "$dir")" "report.html"
  done <<'CASES'
missing|no Chrome found; set TEAM_CHROME or install Google Chrome
printf 'starting\n[ERROR] no display\n\n' >&2; exit 3|Chrome exited 3 reading the page's height: [ERROR] no display
exit 124|Chrome timed out after 90 s reading the page's height
echo '<html><body></body></html>'|Chrome gave no height for the page
echo '<html data-team-render-height="0"><body></body></html>'|Chrome gave no height for the page
for a; do if [[ $a == --dump-dom ]]; then echo '<html data-team-render-height="900">'; exit 0; fi; done; echo shot failed >&2; exit 9|Chrome exited 9 taking the screenshot: shot failed
for a; do if [[ $a == --dump-dom ]]; then echo '<html data-team-render-height="900">'; exit 0; fi; done; exit 124|Chrome timed out after 90 s taking the screenshot
for a; do if [[ $a == --dump-dom ]]; then echo '<html data-team-render-height="900">'; exit 0; fi; if [[ $a == --screenshot=* ]]; then echo text >"${a#*=}"; fi; done|Chrome exited 0 and wrote no PNG
CASES
}

@test "render: a Chrome that says it wrote the screenshot whole, then hangs in its teardown, still gives the PNG" {
  stub_chrome
  local page dir
  page=$(report_page)
  dir=${page%/*}
  cat >"$STUB_FIXTURES/chrome.sh" <<'SH'
for a; do
  [[ $a != --dump-dom ]] || { echo '<html data-team-render-height="900">'; exit 0; }
  [[ $a != --screenshot=* ]] || s=${a#*=}
done
printf '\x89PNG\r\n\x1a\n' >"$s"
echo "8 bytes written to file $s" >&2
echo "Teardown watchdog expired; recording dump and terminating." >&2
exit 2
SH
  run_bin -0 --separate-stderr lib/architecture render "$page"
  assert_equal "$output" "$dir/report.png"
  assert_equal "$stderr" ""
}

@test "render: a page that is no .html file is refused" {
  stub_chrome
  run_bin -2 lib/architecture render
  run_bin -2 lib/architecture render a.html b.html
  run_bin -2 lib/architecture render --json
  run_bin -1 --separate-stderr lib/architecture render "$BATS_TEST_TMPDIR/report.txt"
  assert_equal "$stderr" "architecture: $BATS_TEST_TMPDIR/report.txt is no .html file"
  run_bin -1 --separate-stderr lib/architecture render "$BATS_TEST_TMPDIR/missing.html"
  assert_equal "$stderr" "architecture: $BATS_TEST_TMPDIR/missing.html is no .html file"
  [[ ! -e $STUB_CALLS/chrome.log ]]
}

# Last in the file, since it runs the real checkout: shellcheck reads its blank CODE_CHECKOUT as
# reaching every function after it.
@test "status and digest read the checkout they run from, whose real docs fill the steps and the ADRs" {
  CODE_CHECKOUT=''
  opened "$(ago 40)" T359 feature
  closed "$(ago 30)" T359
  schedule "$(ago 50)" 168
  run_bin -0 lib/architecture status --json
  assert_equal "$(jq -c '[.steps[0].step, .steps[0].task, .steps_error, .reasons]' <<<"$output")" '[0,"T359",null,["step 0 (T359)"]]'
  # ADR numbers are never reused, so the first 15 stay; CI's checkout may hold no origin/dev.
  run_bin -0 lib/architecture digest --json
  assert_equal "$(jq -c '[.adrs[:15][] | .number], .adrs[0].title, .steps_error' <<<"$output")" \
    "$(printf '%s\n' '["0001","0002","0003","0004","0005","0006","0007","0008","0009","0010","0011","0012","0013","0014","0015"]' \
      "\"$(sed -n 's/^# //p' "$REPO_ROOT"/docs/adr/0001-*.md | head -1)\"" null)"
}
