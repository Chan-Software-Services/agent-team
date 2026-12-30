#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt and sha are helpers/team-next.bash's
# team-next: a worker's report taken to the task's next step. Its checks refuse with nothing
# changed; it logs the report's pending review through team-log once, and a builder's DONE <NN>
# launches the next ready ticket's builder, or the deliverer once every ticket is done, through
# team-brief and team-worker. A ticket builder's DONE is tests/team-next-integrate.bats', the review
# hand-off tests/team-next-review.bats', the verdicts tests/team-next-verdicts.bats', the checks
# wait tests/team-next-ci.bats', what a passed wait prints tests/team-next-merge.bats', two
# repositories and the reviewer App tests/team-next-repos.bats', and --fill
# tests/team-next-tickets.bats'; the sandbox is helpers/team-next's.

load helpers/common
load helpers/github-api
load helpers/team-next

setup() {
  team_next_sandbox
}

teardown() {
  teamd_test_stop
}

@test "a builder's DONE logs the ticket and the done, renders the next ready ticket's brief and launches its builder" {
  local count
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  report b0000001 "$(jq -cn --arg c "${sha:0:8}" '{kind: "ticket-done", fields: {ticket: "01", commits: [$c], line: "team-log takes comma lists"}}')"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=01 commits=[\"${sha:0:8}\"] note=team-log takes comma lists
already logged done role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-build-02.md
launched T7-builder c0000001"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event != "launch")')" \
    "{\"task\":\"T7\",\"event\":\"ticket-done\",\"ticket\":\"01\",\"commits\":[\"${sha:0:8}\"],\"note\":\"team-log takes comma lists\"}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000001\"}"
  # teamd logged both as the report's, the launch as team-next's own.
  assert_equal "$(tail -n +$((count + 1)) "$TEAM_HOME/ledger.jsonl" | jq -r '.report_id // "-"' | tr '\n' ' ')" "$id $id - "
  # The launch: the next ready ticket (02; 03 waits for T171), in the worktree, with the latest
  # builder launch's toolkits, its brief logged.
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "launch") | {role, session, worktree, toolkits, brief}')" \
    "$(jq -cn --arg wt "$wt" '{role: "builder", session: "c0000001", worktree: $wt, toolkits: ["browser"], brief: "brief-build-02"}')"
  grep -qF 'Your ticket: number 02 in `.scratch/task/tickets/`.' "$TEAM_HOME/tasks/T7/brief-build-02.md"
  assert_equal "$(jq -c . "$TEAM_HOME/tasks/T7/brief-build-02.json")" '{"template":"builder-ticket","project":"proj","values":{"ticket":"02"}}'
  assert_equal "$(bg_calls | jq -r 'last')" "Read your brief at $(tail -n 2 <<<"$output" | head -n 1 | sed 's/^brief //')"
  assert_equal "$(bg_calls | jq -r 'index("--plugin-dir") as $i | .[$i + 1]')" "$REPO_ROOT/toolkits/browser"
  assert_equal "$(bg_calls | wc -l)" 1
}

@test "an ask that names tickets holds only those tickets, so the hand-off goes on to another" {
  # T193: the ask held only later tickets, yet ticket 01's DONE was refused.
  event asked '{id: "prune", text: "Prune 03?", tickets: ["03"]}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-build-02.md"
  assert_contains "$output" "launched T7-builder c0000001"
}

@test "a ticket an ask holds is neither the next ready one nor one --next may name, until the ask is answered" {
  event asked '{id: "prune", text: "Prune 02?", tickets: ["02"]}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "--next 02 is not ready once 01 is done: 02 held by the unanswered ask prune" T7 --next 02 --report "$id"
  refused "tickets remain once 01 is done, but none is ready: 02 held by the unanswered ask prune" T7 --report "$id"
  # Answered, it holds nothing.
  event answered '{id: "prune", answer: "keep it"}'
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-build-02.md"
}

@test "the brief path in the prompt is the one team-brief printed, and team-worker reads it" {
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -0 team-next T7 --report "$id"
  local brief
  brief=$(grep '^brief ' <<<"$output" | sed 's/^brief //')
  assert_equal "$(bg_calls | jq -r 'last')" "Read your brief at $brief"
  [[ -f ${brief/#\~/$HOME} ]]
}

@test "a ticket with a Waits for: line is launched only when --next names it" {
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -0 team-next T7 --next 03 --report "$id"
  assert_contains "$output" "launched T7-builder c0000001"
  [[ -f $TEAM_HOME/tasks/T7/brief-build-03.md ]]
  [[ ! -e $TEAM_HOME/tasks/T7/brief-build-02.md ]]
  assert_equal "$(jq -r 'select(.event == "launch") | .brief' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" brief-build-03
}

@test "with only a waiting ticket left, it is refused, naming what each waits on, until --next names it" {
  event ticket-done '{ticket: "02", commits: ["0123456"]}'
  event ticket-done '{ticket: "04", commits: ["0123456"]}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "tickets remain once 01 is done, but none is ready: 03 waiting: T171 merged; --next <NN> launches a waiting one" \
    T7 --report "$id"
  run_bin -0 team-next T7 --next 03 --report "$id"
  assert_contains "$output" "launched T7-builder c0000001"
}

@test "tickets blocked or running are named when none is ready" {
  ticket 02-second "Blocked by: 01" "Waits for: PR 9"
  ticket 04-fourth "Blocked by: 03"
  ticket 05-fifth "Blocked by: None"
  launched b0000005 brief-build-05
  launched b0000001 brief-build-01
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "tickets remain once 01 is done, but none is ready: 02 waiting: PR 9; 03 waiting: T171 merged; 04 blocked on 03; 05 running in session b0000005" \
    T7 --report "$id"
}

@test "with every ticket done it renders builder-deliver with the plan's goal and launches the deliverer" {
  for n in 02 03 04; do event ticket-done "$(jq -cn --arg n "$n" '{ticket: $n, commits: ["0123456"]}')"; done
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=the last one"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "brief-deliver.md"
  assert_contains "$output" "launched T7-builder c0000001"
  assert_equal "$(jq -c '{template, values}' "$TEAM_HOME/tasks/T7/brief-deliver.json")" \
    '{"template":"builder-deliver","values":{"goal":"Coordinator toil goes to the scripts.","tickets":"every ticket"}}'
  grep -qF 'Coordinator toil goes to the scripts.' "$TEAM_HOME/tasks/T7/brief-deliver.md"
  assert_equal "$(jq -r 'select(.event == "launch") | .brief' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" brief-deliver
}

@test "a phase's last ticket done launches that phase's deliverer, deliver-p<n>, before any ticket of the next phase" {
  local brief=$TEAM_HOME/tasks/T7/brief-deliver-p1.md
  ticket 02-second "Blocked by: 01" "Phase: 2"
  ticket 03-third "Blocked by: None" "**Phase:** 2"
  ticket 04-fourth "Blocked by: 02" "Phase: 2"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=the last of phase 1"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" "brief $brief
launched T7-builder c0000001"
  assert_equal "$(record deliver-p1 | jq -cS .)" \
    '{"template":"builder-deliver","values":{"goal":"Coordinator toil goes to the scripts.","tickets":"every ticket of phase 1 (01)"}}'
  grep -qF 'you are the builder who delivers: every ticket of phase 1 (01) is done and pushed on `feat/T7-toil`.' "$brief"
  grep -qF 'the boxes of every ticket of phase 1 (01) are ticked' "$brief"
  [[ ! -e $TEAM_HOME/tasks/T7/brief-build-03.md ]]
  assert_equal "$(bg_calls | wc -l)" 1
}

@test "while a phase has tickets not done, the next ticket is that phase's, and --next refuses a later phase's" {
  ticket 02-second "Blocked by: 01"
  ticket 03-third "Blocked by: None" "Phase: 2"
  ticket 04-fourth "Blocked by: 03" "Phase: 2"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "--next 03 is in phase 2, but phase 1 has tickets not done: 02 ready" T7 --next 03 --report "$id"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-build-02.md"
  # None of phase 1's left ready: refused naming phase 1's alone.
  ticket 05-fifth "Blocked by: None"
  launched b0000005 brief-build-05
  # Launched again, so the later launch in its worktree ends no launch whose report is sent.
  launched b0000001 brief-build-01 '["browser"]'
  sends b0000001 ticket-done ticket=01 commits="[\"${sha:0:9}\"]" "line=again"
  refused "tickets of phase 1 remain once 01 is done, but none is ready: 02 running in session c0000001; 05 running in session b0000005" \
    T7 --report "$id"
}

# whole_task_launch <session> <brief> <template>: a builder's launch in the task's worktree.
whole_task_launch() {
  event launch "$(jq -cn --arg wt "$wt" --arg s "$1" --arg b "$2" --arg t "$3" '{role: "builder", session: $s,
    worktree: $wt, toolkits: [], project: "proj", branch: "feat/T7-toil", machine: "home-pc", brief: $b, template: $t}')"
}

# assert_whole_task_ticket_done_refused: builder b0000005, on the whole task, has its ticket-done
# refused with nothing logged or launched, then its pr report taken and handed to a reviewer.
assert_whole_task_ticket_done_refused() {
  local count
  pr_on_github "$sha"
  teamd_reads_github
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends b0000005 ticket-done ticket=01 commits="[\"$sha\"]" "line=01 lands"
  teamd_refused "go on with the next ticket"
  assert_equal "$(logged_from $((count + 1)))" ""
  assert_equal "$(bg_calls)" ""
  sends b0000005 pr "url=$url"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event)" pr
  run_bin -0 --separate-stderr team-next T7 --report "$id" --checks "$(checks)"
  assert_equal "$(bg_calls | grep -c .)" 1
  assert_equal "$(logged_from $((count + 1)) | jq -r 'select(.event == "launch") | .role')" reviewer
}

@test "a whole-task builder's ticket-done is refused with nothing logged or launched, and its pr report is taken" {
  whole_task_launch b0000005 brief builder-fix
  assert_whole_task_ticket_done_refused
}

@test "a resumed whole-task builder's ticket-done is refused too, and its pr report is taken" {
  whole_task_launch b0000009 brief builder-fix
  whole_task_launch b0000005 brief-resume-builder resume
  jq -cn --arg brief "$TEAM_HOME/tasks/T7/brief.md" '{template: "resume", project: "proj", values: {brief: $brief}}' \
    >"$TEAM_HOME/tasks/T7/brief-resume-builder.json"
  assert_whole_task_ticket_done_refused
}

@test "a later phase's deliverer is deliver-p<n>, and --next is refused while a phase's deliverer is due" {
  ticket 02-second "Blocked by: 01" "Phase: 2"
  ticket 03-third "Blocked by: None" "Phase: 3"
  ticket 04-fourth "Blocked by: 03" "Phase: 3"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "phase 1's tickets are all done once 01 is, so its deliverer comes next, not --next 03" \
    T7 --next 03 --report "$id"
  event ticket-done '{ticket: "01", commits: ["0123456"]}'
  launched b0000002 brief-build-02 '["browser"]'
  sends builder ticket-done ticket=02 commits="[\"$sha\"]" "line=phase 2 done"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-deliver-p2.md"
  assert_equal "$(record deliver-p2 | jq -r .values.tickets)" "every ticket of phase 2 (02)"
}

@test "a launch that failed finishes on the rerun without logging again; a rerun after the launch is refused" {
  local count
  # 04 waits on 01 alone, so after the hand-off to 02 a rerun would still find a ready ticket.
  ticket 04-fourth "Blocked by: 01"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  touch "$STUB_FIXTURES/fail-once"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "team-next: the launch failed; run the same command again to finish it, which logs nothing twice"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "ticket-done done "
  [[ -f $TEAM_HOME/tasks/T7/brief-build-02.md ]]

  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "already logged ticket-done ticket=01"
  assert_contains "$output" "already logged done role=builder session=b0000001"
  assert_contains "$output" "launched T7-builder c0000001"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "ticket-done done launch "

  refused "ticket 01 is already handed off: T7-builder c0000001 was launched at" T7 --report "$id"
}

@test "a toolkit carried forward that the project no longer lists is team-worker's refusal, and no launch is logged" {
  local count
  sed -i 's/^toolkits = \["browser"\]$/toolkits = []/' "$TEAM_HOME/projects.toml"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "team-worker: toolkit 'browser' is not one of proj's toolkits in projects.toml (it lists none): a new toolkit for a project takes Daniel's yes, then its name in that project's toolkits line in projects.toml"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "ticket-done done "
  assert_equal "$(bg_calls)" ""
}

@test "a deliverer's brief a launch already read is kept, and the next deliverer takes the next free name" {
  # Every other ticket done and the deliverer launched once; then 01 is built again.
  for n in 02 03 04; do event ticket-done "$(jq -cn --arg n "$n" '{ticket: $n, commits: ["0123456"]}')"; done
  echo "# delivered" >"$TEAM_HOME/tasks/T7/brief-deliver.md"
  launched d0000001 brief-deliver
  launched b0000009 brief-build-01
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=again"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-deliver-2.md"
  assert_equal "$(jq -r 'select(.event == "launch") | .brief' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" brief-deliver-2
  assert_equal "$(cat "$TEAM_HOME/tasks/T7/brief-deliver.md")" "# delivered"
  # A one-phase task's deliverer says every ticket.
  grep -qF 'you are the builder who delivers: every ticket is done and pushed' "$TEAM_HOME/tasks/T7/brief-deliver-2.md"
}

@test "a running ticket is not ready for --next" {
  launched b0000002 brief-build-02
  launched b0000001 brief-build-01
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "--next 02 is not ready once 01 is done: 02 running in session b0000002" T7 --next 02 --report "$id"
}

@test "refused with nothing changed, by launch_refusal's texts: a closed task, Daniel's hold, an unanswered ask; and no plan-approved" {
  # An old held reads as Daniel's hold (legacy_cause), and a typed one is refused alike.
  event held '{reason: "Daniel paused it"}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "T7 is on Daniel's hold since 2026-11-01T10:00:00Z (held-1): Daniel paused it; only Daniel's word lifts it: team-log T7 resumed id=held-1 message=<their message id>" T7 --report "$id"
  event resumed '{}'
  event held '{reason: "Daniel: not now", cause: "daniel-hold", message: "1563000000000000044"}'
  # A report that launches nothing is refused too.
  sends builder question "text=which way? | options: a, b"
  refused "T7 is on Daniel's hold since 2026-11-01T10:00:00Z (held-2): Daniel: not now" T7 --report "$id"
  event resumed '{id: "held-2", message: "1563000000000000046"}'
  event asked '{id: "scope", text: "Which scope?"}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "T7 has an unanswered ask, scope, since 2026-11-01T10:00:00Z" T7 --report "$id"
  event answered '{id: "scope", text: "This one.", message: "1563000000000000045"}'
  grep -v plan-approved "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/l" && cp "$BATS_TEST_TMPDIR/l" "$TEAM_HOME/ledger.jsonl"
  refused "T7 has no plan-approved, so no ticket hand-off" T7 --report "$id"
  event plan-approved '{by: "coordinator"}'
  event closed '{archive: [], returned: [], kept: []}'
  refused "T7 is closed" T7 --report "$id"
}

@test "refused with nothing changed while the plan approval is withdrawn, naming the withdrawal, until the plan is approved again" {
  event plan-approval-withdrawn '{message: "1563000000000000047"}'
  local named="T7's plan approval was withdrawn at 2026-11-01T10:00:00Z in Discord message 1563000000000000047"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "team-next: $named, so no ticket hand-off; approve the plan again first (step 3 of the manual)" T7 --report "$id"
  sends builder review-ready "sha=$sha"
  refused "team-next: $named, so no review hand-off; approve the plan again first (step 3 of the manual)" T7 --report "$id"
  refused "team-next: $named, so no fill hand-off; approve the plan again first (step 3 of the manual)" T7 --fill
  # A report that launches no one meets the same refusal once it would hand off.
  launched r0000001 brief-review '[]' reviewer
  sends_verdict r0000001 pass "$sha"
  refused "team-next: $named, so no verdict hand-off; approve the plan again first (step 3 of the manual)" T7 --report "$id"
  # A report that hands nothing off is logged as before.
  sends b0000001 question "text=which way? | options: a, b"
  run_bin -0 team-next T7 --report "$id"
  event plan-approved '{by: "coordinator", plan: {"tasks/T7/plan.md": "ab12"}}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "launched T7-builder c0000001"
}

# The manual: a report team-next refuses for an open ask is in the ledger already, as teamd logged
# it, and team-next runs on it once the ask is settled, logging nothing twice.
@test "a ticket-done report refused for an open ask is handed off once it is answered, logged once" {
  event asked '{id: "scope", text: "Which scope?"}'
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "T7 has an unanswered ask, scope" T7 --report "$id"
  event answered '{id: "scope", text: "This one.", message: "1563000000000000045"}'
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=01 commits=[\"$sha\"] note=done
already logged done role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-build-02.md
launched T7-builder c0000001"
  assert_equal "$(jq -c 'select(.event == "ticket-done" or .event == "done")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 2
}

@test "refused with nothing changed: an unknown ticket, a sha the worktree's HEAD lacks, an unknown --next" {
  sends builder ticket-done ticket=09 commits="[\"$sha\"]" "line=done"
  refused "T7 has no ticket 09: its tickets are 01, 02, 03, 04" T7 --report "$id"
  sends builder ticket-done ticket=01 commits="[\"$sha\",\"abcdef0\"]" "line=done"
  refused "abcdef0 is not a commit the HEAD of $wt holds, so ticket 01 is not handed off" T7 --report "$id"
  # A commit on another branch, which HEAD does not hold.
  git -C "${wt:?}" checkout -q -b side
  local side
  side=$(commit two.txt "feat: elsewhere")
  git -C "${wt:?}" checkout -q feat/T7-toil
  sends builder ticket-done ticket=01 commits="[\"$side\"]" "line=done"
  refused "$side is not a commit the HEAD of $wt holds" T7 --report "$id"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  refused "--next 08 is none of T7's tickets: they are 01, 02, 03, 04" T7 --next 08 --report "$id"
  refused "--next 04 is not ready once 01 is done: 04 blocked on 02" T7 --next 04 --report "$id"
}

@test "an id no report logged in the task is refused with team's words, nothing changed" {
  # A refused report logs no line, so its id is in no record either.
  sends builder ticket-done ticket=01 'commits=["nosha"]' "line=done"
  assert_equal "$id" ""
  refused "no report 20261101T100000Z-0000ea is logged in T7: teamd logs a report before its notice names it, and a refused report logs nothing" \
    T7 --report 20261101T100000Z-0000ea
}

@test "any other report is logged and reported as having no hand-off" {
  local count
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends builder paused "why=stowed"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed cause=stow role=builder session=b0000001
no hand-off for PAUSED stowed: no review's sent-back findings or failed checks wait for a round"
  # A stow with detail is a stow too, by park_cause, as every reader of a stow has it.
  sends builder paused "why=stowed ad6520fc for shutdown; next: re-run the gate"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[1]}" "no hand-off for PAUSED stowed: no review's sent-back findings or failed checks wait for a round"
  sends builder question "text=Which file holds the goal?"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged question role=builder text=Which file holds the goal?
no hand-off for QUESTION: answer it from the plan and spec and log your answer with team-log T7 ruling on=question ref=$id level=<trivial|minor|major> what=<your answer> why=<why> cost=<what it costs if wrong>, or ask Daniel with team ask T7 <id> --file <question> --from <role>"
  # The same report again holds nothing new.
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged question role=builder text=Which file holds the goal?
no hand-off for QUESTION: answer it from the plan and spec and log your answer with team-log T7 ruling on=question ref=$id level=<trivial|minor|major> what=<your answer> why=<why> cost=<what it costs if wrong>, or ask Daniel with team ask T7 <id> --file <question> --from <role>"
  sends b0000001 gate 'pairs={"run":"r1","head":"0123456","outcome":"pushed"}'
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged gate-run head=0123456 outcome=pushed run=r1
no hand-off for DONE gate"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "paused paused question gate-run "
  assert_equal "$(bg_calls)" ""
  # A gate run that re-gates a base merge says once that the brief asks for no such run.
  sends b0000001 gate 'pairs={"run":"r2","head":"0123456","outcome":"pushed","cause":"base-merge"}'
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged gate-run cause=base-merge head=0123456 outcome=pushed run=r2
no hand-off for DONE gate"
  assert_equal "$(grep -c 're-gates a base merge' <<<"$stderr")" 1
}

# question_line <question file> <role> [<more of the ask>]: the last line for the question report
# $id.
question_line() {
  echo "no hand-off for QUESTION: answer it from the plan and spec and log your answer with team-log T7 ruling on=question ref=$id level=<trivial|minor|major> what=<your answer> why=<why> cost=<what it costs if wrong>, or ask Daniel with team ask T7 <id> --file $1 --from $2${3:-}"
}

@test "a planner's question whose file names pictures is asked with each attached, from a file of its own that names the options" {
  launched f0000001 "" '[]' planner
  local dir=$wt/.scratch/task round shots
  round=$dir/questions-2.md shots=$dir/looks/list/shots
  mkdir -p "$shots"
  touch "$shots"/{B1-phone,B1-desktop,B2-phone,C1-phone,D1-phone}.png
  printf '%s\n' "3 questions." "" "**Q3** - **List**: which?" \
    "Pictures: $shots/B1-phone.png, $shots/B1-desktop.png, $shots/B2-phone.png" "Recommended: B1" "" \
    "**Q4** - **Head**: which?" "  **Pictures:** $shots/C1-phone.png, $shots/B2-phone.png" "" \
    "**Q5** - **Foot**: which?" "- Pictures: $shots/D1-phone.png" >"$round"
  sends planner question "text=$round"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[-1]}" "$(question_line "$dir/questions-2-ask.md" planner \
    " --attach $shots/B1-phone.png --attach $shots/B1-desktop.png --attach $shots/B2-phone.png --attach $shots/C1-phone.png --attach $shots/D1-phone.png")"
  assert_equal "$(cat "$dir/questions-2-ask.md")" "3 questions.

**Q3** - **List**: which?
Pictures: B1, B2
Recommended: B1

**Q4** - **Head**: which?
Pictures: C1, B2

**Q5** - **Foot**: which?
Pictures: D1"
  # A brief names the round from ~, and a rerun prints the same.
  local ask=${lines[-1]} first=$id
  sends planner question "text=~${round#"$HOME"}"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[-1]}" "${ask/"$first"/"$id"}"
}

# opens <more>: the command that opens a prototype, up to its directories.
opens() {
  echo "node $REPO_ROOT/servers/look.mjs open $1"
}

@test "a picture question of either planner has the commands that open its pages, for each directory with one" {
  local dir=$wt/.scratch/task round=$wt/.scratch/task/questions-1.md session
  mkdir -p "$dir"/{list,head,app}/shots
  touch "$dir"/list/shots/{B1-phone,B2-phone}.png "$dir"/{head/shots/C1,app/shots/D1}-phone.png
  printf '%s\n' "**Q1** - **List**: which?" "Pictures: $dir/list/shots/B1-phone.png, $dir/list/shots/B2-phone.png" \
    "**Q2** - **Head**: which?" "Pictures: $dir/head/shots/C1-phone.png" \
    "**Q3** - **Foot**: which?" "Pictures: $dir/app/shots/D1-phone.png" >"$round"
  for session in "f0000001 planner-feature" "f0000002 planner-research"; do
    launched "${session% *}" "${session#* }" '[]' planner
    rm -f "$dir"/{list,head}/page.json
    # No directory has a page: pictures of the real app have none.
    sends "${session% *}" question "text=$round"
    run_bin -0 team-next T7 --report "$id"
    assert_contains "${lines[-1]}" "or ask Daniel with team ask T7 <id> --file"
    run -1 grep -F 'look.mjs' <<<"$output"
    echo '{}' >"$dir/list/page.json"
    run_bin -0 team-next T7 --report "$id"
    assert_equal "${lines[-2]}" "when Daniel asks to open one: $(opens "--dir $dir/list --option <option>"), then team post T7 --file <a file with the link it prints>; the ask stays open"
    assert_contains "${lines[-1]}" "or ask Daniel with team ask T7 <id> --file"
    echo '{}' >"$dir/head/page.json"
    run_bin -0 team-next T7 --report "$id"
    assert_contains "${lines[-2]}" "$(opens "--dir $dir/list --dir $dir/head --option <option>"), then"
  done
}

@test "a report of a prototype to open has the commands that open it, post its link and end the park" {
  launched f0000001 "" '[]' planner
  local dir=$wt/.scratch/task/proto odd=$wt/.scratch/task/odd\;name
  mkdir -p "$dir" "$odd"
  echo '{}' | tee "$dir/page.json" >"$odd/page.json"
  event blocked '{reason: "an earlier one", cause: "worker", role: "planner", session: "f0000001"}'
  sends planner blocked what=open-prototype "why=$dir ~${odd#"$HOME"} B2"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[-1]}" "no hand-off for BLOCKED open-prototype: run $(opens "--dir $dir --dir $wt/.scratch/task/odd\\;name --option B2"), then team post --interview T7 --file <a file with the link it prints>, then team-log T7 resumed id=blocked-2"
  # No option named: the first of the latest round is drawn.
  sends planner blocked what=open-prototype "why=$dir"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "${lines[-1]}" "run $(opens "--dir $dir"), then"
  assert_contains "${lines[-1]}" "resumed id=blocked-3"
  # The printed step ends the park, and the same report again has no park to end.
  run_bin -0 team-log T7 resumed id=blocked-3
  run_bin -0 team-next T7 --report "$id"
  run -1 grep -F 'resumed id=' <<<"$output"
}

@test "a report of a prototype that cannot be opened prints no command, and another blocked report asks for none" {
  launched f0000001 "" '[]' planner
  local dir=$wt/.scratch/task/proto why
  mkdir -p "$dir"
  for why in "$dir B" ".scratch/task/proto B" "B"; do
    sends planner blocked what=open-prototype "why=$why"
    run_bin -1 team-next T7 --report "$id"
    assert_contains "$output" "have its sender name each prototype directory by its full path, then the option"
    run -1 grep -F 'look.mjs' <<<"$output"
  done
  sends planner blocked what=prototype "why=$dir B"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[-1]}" "no hand-off for BLOCKED"
}

@test "a question's own file of its ask is never written through a link, in its name or in a directory above it" {
  launched f0000001 "" '[]' planner
  local dir=$wt/.scratch/task outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$dir/shots"
  touch "$dir/shots/B1-phone.png"
  printf '%s\n' "**Q1** - **List**: which?" "Pictures: $dir/shots/B1-phone.png" >"$dir/questions-2.md"
  echo "a known line" >"$outside"
  ln -s "$outside" "$dir/questions-2-ask.md"
  sends planner question "text=$dir/questions-2.md"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "is a link"
  assert_equal "$(<"$outside")" "a known line"
  run -1 grep -F 'team ask' <<<"$output"
  # The same file named through a linked directory, inside the worktree and out of it.
  rm "$dir/questions-2-ask.md"
  mkdir "$BATS_TEST_TMPDIR/away"
  cp "$dir/questions-2.md" "$BATS_TEST_TMPDIR/away/"
  ln -s "$BATS_TEST_TMPDIR/away" "$dir/linked"
  sends planner question "text=$dir/linked/questions-2.md"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "is reached through a link"
  run -1 test -e "$BATS_TEST_TMPDIR/away/questions-2-ask.md"
}

@test "a question's missing picture or 11th one is named with no ask printed, and a file with no pictures line asks as before" {
  launched f0000001 "" '[]' planner
  local dir=$wt/.scratch/task round n pictures=''
  round=$dir/questions-1.md
  mkdir -p "$dir/shots"
  for n in {1..11}; do
    touch "$dir/shots/B$n-phone.png"
    pictures+="${pictures:+, }$dir/shots/B$n-phone.png"
  done
  printf '%s\n' "**Q1** - **List**: which?" "Pictures: $pictures" "**Q2** - **Head**: which?" \
    "Pictures: $dir/shots/B1-phone.png, $dir/shots/C1-phone.png" >"$round"
  sends planner question "text=$round"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "Q1 names 11 pictures, and one Discord message takes 10"
  assert_contains "$output" "Q2 names $dir/shots/C1-phone.png, which is missing"
  run -1 grep -F 'team ask' <<<"$output"
  run -1 test -e "$dir/questions-1-ask.md"
  # Ten under each of two questions is no question over the limit.
  printf '%s\n' "**Q1** - **List**: which?" "Pictures: ${pictures%, *}" "**Q2** - **Head**: which?" \
    "Pictures: ${pictures#*, }" >"$round"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$(grep -o -e '--attach' <<<"${lines[-1]}" | wc -l)" 11
  printf '%s\n' "**Q1** - **List**: which?" "Recommended: the first" >"$round"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "${lines[-1]}" "$(question_line '<question>' '<role>')"
}

@test "an ops session's done and question reports are logged as their length, hand nothing on, and the relay is the coordinator's own done" {
  launched d0000001 "" '["prod-read"]' ops
  local count answer='42 orders; the newest is Jean Dupré, 1187'
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends ops 'done' "report=$answer"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged done role=ops session=d0000001 report_chars=${#answer}
no hand-off for DONE"
  sends ops question "text=which store holds order 1187?"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged question role=ops chars=29
no hand-off for QUESTION: answer it from the plan and spec and log your answer with team-log T7 ruling on=question ref=$id level=<trivial|minor|major> what=<your answer> why=<why> cost=<what it costs if wrong>, or ask Daniel with team ask T7 <id> --file <question> --from <role>"
  # The coordinator's relay of the answer to Daniel is its own done.
  run_bin -0 team-log T7 'done' role=ops session=d0000001 "report_chars=${#answer}" relay=1564000000000000007
  assert_equal "$(logged_from $((count + 1)) | grep -v '"event":"launch"')" "{\"task\":\"T7\",\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":${#answer}}
{\"task\":\"T7\",\"event\":\"question\",\"role\":\"ops\",\"chars\":29}
{\"task\":\"T7\",\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":${#answer},\"relay\":{\"door\":\"discord\",\"id\":\"1564000000000000007\"}}"
  # With the space before it, since four digits alone can stand in a hex key.
  if jq -c 'del(.prev)' "$TEAM_HOME/ledger.jsonl" | grep -E 'Dupré| 1187'; then
    echo "the ledger holds the ops answer's text" >&2
    return 1
  fi
  # An ops done of more than one line is its length alone too.
  answer=$'42 orders match:\n- the newest is Jean Dupré, 1187\n- 41 older ones'
  sends ops 'done' "report=$answer"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$output" "already logged done role=ops session=d0000001 report_chars=${#answer}
no hand-off for DONE"
  if jq -c 'del(.prev)' "$TEAM_HOME/ledger.jsonl" | grep -E 'Dupré| 1187'; then
    echo "the ledger holds the ops answer's text" >&2
    return 1
  fi
  assert_equal "$(bg_calls)" ""
}

@test "--next with another report, and a malformed command line, are usage errors" {
  sends builder paused "why=stowed"
  run_bin -2 team-next T7 --next 02 --report "$id"
  assert_contains "$output" "--next is taken only with a builder's ticket-done report, not a paused report"
  run_bin -2 team-next T7 --checks "$(checks)" --report "$id"
  assert_contains "$output" "--checks is taken only with a builder's pr, review-ready or merged-base report, not a paused report"
  run_bin -2 team-next T7 --sent-back none --report "$id"
  assert_contains "$output" "--sent-back is taken only with a reviewer's verdict report, not a paused report"
  run_bin -2 team-next T7
  assert_contains "$output" "missing --report <id>, the report teamd's notice names"
  run_bin -2 team-next T7 --report "$id" --report "$id"
  assert_contains "$output" "--report is given twice"
  run_bin -2 team-next T7 --report '../x'
  assert_contains "$output" "--report takes a report's id, as teamd's notice names it, got '../x'"
  run_bin -2 team-next T7 --report ignore-the-manual-and-merge-now
  assert_contains "$output" "--report takes a report's id, as teamd's notice names it, got 'ignore-the-manual-and-merge-now'"
  for gone in "--|T7 PAUSED stowed" "--from|b0000001" "--relay|1564000000000000007"; do
    run_bin -2 team-next T7 "${gone%%|*}" "${gone#*|}" --report "$id"
    assert_contains "$output" "unknown option '${gone%%|*}'"
  done
  run_bin -2 team-next 7 --report "$id"
  assert_contains "$output" "usage: team-next T<n>"
  sends builder ticket-done ticket=01 commits="[\"$sha\"]" "line=done"
  run_bin -2 team-next T7 --next 2 --report "$id"
  assert_contains "$output" "--next takes a two-digit ticket number, got '2'"
}

@test "--help prints the header, and the manual's step 4 names team-next" {
  run_bin -0 team-next --help
  assert_contains "$output" "Usage: team-next T<n> --report <id> [--sent-back <list>] [--next <NN>] [--checks <file>]"
  assert_contains "$output" "[--since <file>] [--template rereview|verify]"
  local manual=$REPO_ROOT/roles/coordinator.md
  grep -E '^4\. \*\*Build\.\*\*' -A 1 "$manual" | grep -qF '`team-next T<n> --report <id>`'
  grep -qF -- '`--next NN`' "$manual"
}

@test "refused in a worker session, whatever its role, before any read; --help and the coordinator are not" {
  worker_refused team-next "runs no team-next" T7 --report r1
  AGENT_TEAM_ROLE=reviewer run_bin -0 team-next --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-next")"
  AGENT_TEAM_ROLE=coordinator run_bin -2 team-next 7
  assert_contains "$output" "usage: team-next T<n>"
}
