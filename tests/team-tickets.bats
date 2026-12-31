#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt, task_dir and tickets are helpers/tickets.bash's
# team-tickets: a task's tickets read from each open worktree's task directory, with their strict
# Blocked by:, Waits for:, Phase: and Touches: lines and spec.md's Parallel: line, each said done,
# running, ready, waiting or blocked from the ledger; --check refuses a malformed set, a Touches:
# path outside scope.txt, two tickets that may build at once and share a path, and a spec without
# one ## Failure modes and assumptions section holding an item, a spec of the team's own project
# without one ## Rust core section holding one (and one ## Standing text section when its scope.txt
# names a role prompt), a spec of a project with design_watch whose worktree keeps docs/adr/ without
# one ## Design section holding one, and a spec of an optimize task without one ## Metric and cost
# model section holding an item and a docs/proofs/ path, and it holds the spec's Pick: line to the
# task directory's pick/pick.json. The fixture tickets are T172's as planned
# (tests/fixtures/tickets-T172/), with no builder's ticks or notes, beside a stand-in spec.md
# holding that section, and a small set with Touches: lines, its scope.txt and spec.md
# (tests/fixtures/tickets-touches/); each test's ledger says which are done.

load helpers/common
load helpers/tickets
load helpers/pick

setup() {
  sandbox
  tickets_sandbox
  cp "$REPO_ROOT"/tests/fixtures/tickets-T172/[0-9][0-9]-*.md "$tickets/"
  cp "$REPO_ROOT"/tests/fixtures/tickets-T172/spec.md "$task_dir/"
}

@test "lists each fixture ticket with its state, and what a blocked one waits on" {
  ticket_done 01 02 03 04 05 06 07 08 09
  build_launch 10 a1b2c3d4
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" "01 done    team-log-comma-lists-and-numeric-sent-back
02 done    the-denied-kind
03 done    team-log-from-message
04 done    team-worker-checks-the-brief
05 done    rereview-facts-from-the-ledger
06 done    project-review-rules
07 done    builder-round-and-deliver-defaults
08 done    checkpoint-every-record
09 done    team-current
10 running team-tickets: session a1b2c3d4
11 blocked progress-in-team-state: on 10
12 blocked team-next-ticket-hand-off: on 10
13 blocked team-next-review-launch: on 12
14 blocked team-next-verdict-and-fix-round: on 11, 13
15 blocked the-manual-in-the-team-next-era: on 14
16 blocked deny-git-reset-with-options: on 15
17 blocked team-automode-block: on 16
18 blocked denial-log-hook: on 17
19 blocked team-run-approved: on 15"
}

@test "a ticket whose blockers are done is ready, or waiting with its Waits for: text" {
  ticket_done 01 02 03 04 05 06 07 08 09 10
  run_bin -0 team-tickets T172
  assert_contains "$output" "10 done    team-tickets"
  assert_contains "$output" "11 ready   progress-in-team-state"
  assert_contains "$output" '12 waiting team-next-ticket-hand-off: T171 merged (both edit `roles/coordinator.md`).'
  assert_contains "$output" "13 blocked team-next-review-launch: on 12"
}

@test "--json prints the same as a list of objects, each done ticket with its build minutes" {
  build_launch 01 0a0a0a0a 2026-11-01T09:00:00Z
  ticket_done --at 2026-11-01T09:42:10Z 01
  ticket_done 02 03 04 05 06 07 08 09
  build_launch 10 a1b2c3d4
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq length <<<"$output")" 19
  assert_equal "$(jq -c '.[9]' <<<"$output")" "$(jq -cn --arg f "$tickets/10-team-tickets.md" \
    '{ticket: "10", slug: "team-tickets", state: "running", project: "proj", file: $f, phase: 1, blocked_by: ["04"],
      waits_for: null, on: [], session: "a1b2c3d4", touches: null, minutes: null}')"
  assert_equal "$(jq -c '.[11] | [.state, .blocked_by, .on, .waits_for, .session, .minutes]' <<<"$output")" \
    '["blocked",["03","05","07","10"],["10"],"T171 merged (both edit `roles/coordinator.md`).",null,null]'
  # Done after a launch: its minutes, last; done by hand with no launch: null.
  assert_equal "$(jq -c '.[0] | [.state, .on, .session, .minutes]' <<<"$output")" '["done",[],null,42]'
  assert_equal "$(jq -c '.[0] | keys_unsorted | last' <<<"$output")" '"minutes"'
  assert_equal "$(jq -c '.[1] | [.state, .minutes]' <<<"$output")" '["done",null]'
}

@test "a ticket logged done from a ticket worktree still open is built until a ticket-done names a head or a pr, its minutes the build's" {
  local n
  for n in 01 02; do
    event T172 worktree-added "$(jq -cn --arg wt "$wt--$n" --arg n "$n" \
      '{project: "proj", branch: "feat/T172-x--\($n)", base: "feat/T172-x", base_sha: "1f2f4a1", worktree: $wt, ticket: $n}')"
  done
  build_launch 01 0a0a0a0a 2026-11-01T09:00:00Z
  ticket_done --at 2026-11-01T09:42:10Z 01
  event T172 ticket-done '{ticket: "02", commits: ["1f2f4a1"], pr: "https://github.com/owner/proj/pull/1"}'
  ticket_done 03 04 05 06 07 08 09 10
  run_bin -0 team-tickets T172
  assert_contains "$output" "01 built   team-log-comma-lists-and-numeric-sent-back: not on the task branch"
  assert_contains "$output" "02 done    the-denied-kind"
  # No worktree of its own: done as logged.
  assert_contains "$output" "03 done    team-log-from-message"
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c '.[0] | [.state, .minutes]' <<<"$output")" '["built",null]'
  # Integrated hours later: done, its minutes still those to the first ticket-done after its launch.
  event T172 ticket-done '{ticket: "01", commits: ["1f2f4a1"], head: "1f2f4a1"}' 2026-11-01T15:00:00Z
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c '.[0] | [.state, .minutes]' <<<"$output")" '["done",42]'
}

@test "running needs a builder launch on brief-build-NN with no ticket-done of NN since" {
  ticket_done 01 02 03 04 05 06 07 08 09
  # Not this ticket's build brief, or not a builder: none of these runs ticket 11.
  build_launch 10b 11111111
  event T172 launch "$(jq -cn --arg wt "$wt" '{role: "reviewer", session: "22222222", worktree: $wt, toolkits: [],
    brief: "brief-build-11"}')"
  event T172 launch "$(jq -cn --arg wt "$wt" '{role: "builder", session: "33333333", worktree: $wt, toolkits: []}')"
  # Another task's launch on the same brief name.
  event T9 launch "$(jq -cn --arg wt "$wt" '{role: "builder", session: "44444444", worktree: $wt, toolkits: [],
    brief: "brief-build-10"}')"
  run_bin -0 team-tickets T172
  assert_contains "$output" "10 ready   team-tickets"$'\n'
  assert_contains "$output" "11 blocked progress-in-team-state: on 10"
  # Launched, then done: done. Launched again after its ticket-done (a rerun): running, on the
  # latest launch's session.
  build_launch 10 55555555
  ticket_done 10
  run_bin -0 team-tickets T172
  assert_contains "$output" "10 done    team-tickets"
  build_launch 10 66666666
  run_bin -0 team-tickets T172
  assert_contains "$output" "10 running team-tickets: session 66666666"
  # A running ticket's blocker is not done for the tickets it blocks.
  assert_contains "$output" "11 blocked progress-in-team-state: on 10"
}

@test "--check passes the fixture set and says how many tickets it read" {
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
}

@test "the bold and the plain labels both parse" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  ticket 02-second "**Blocked by:** 01" "**Waits for:** T9 merged"
  ticket 03-third "Blocked by: 01, 02" "Waits for: PR 7"
  ticket_done 01
  run_bin -0 team-tickets T172 --check
  run_bin -0 team-tickets T172
  assert_equal "$output" "01 done    first
02 waiting second: T9 merged
03 blocked third: on 02"
}

@test "--check refuses a missing line, naming the file" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  ticket 02-second "Waits for: T9 merged"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/02-second.md: no Blocked by: line; write 'Blocked by: None' or 'Blocked by: 01, 03'"
  # The listing refuses the same set, with the same reasons.
  run_bin -1 --separate-stderr team-tickets T172
  assert_equal "$output" ""
  assert_contains "$stderr" "$tickets/02-second.md: no Blocked by: line"
}

@test "a Phase: line, plain or bold, sets the ticket's phase, 1 without one; Phase in prose is none" {
  fresh_tickets
  ticket 01-one "Blocked by: None"
  ticket 02-two "**Blocked by:** 01" "**Phase:** 2"
  ticket 03-three "Blocked by: 02" "Phase: 2  " "Phase 2 is the merge ask." "- [ ] phase: three works"
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c 'map([.ticket, .phase])' <<<"$output")" '[["01",1],["02",2],["03",2]]'
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 3 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
}

@test "--check refuses a malformed or second Phase: line, and a blocker in a later phase than its ticket" {
  fresh_tickets
  ticket 01-one "Blocked by: 02"
  ticket 02-two "Blocked by: None" "Phase: 2"
  ticket 03-three "Blocked by: None" "Phase: two"
  ticket 04-four "Blocked by: None" "Phase: 1" "**Phase:** 2"
  ticket 05-five "Blocked by: None" "Phase: 0"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/01-one.md:3: blocker 02 is in phase 2, after this ticket's phase 1
team-tickets: $tickets/03-three.md:4: a malformed Phase: line; write 'Phase: 2', a whole number from 1, the label optionally bold, nothing else on the line
team-tickets: $tickets/04-four.md:5: a second Phase: line (the first is line 4)
team-tickets: $tickets/05-five.md:4: a malformed Phase: line; write 'Phase: 2', a whole number from 1, the label optionally bold, nothing else on the line"
}

@test "--check refuses two Blocked by: lines and two Waits for: lines, naming each second line" {
  fresh_tickets
  ticket 01-first "Blocked by: None" "**Blocked by:** None"
  ticket 02-second "Blocked by: 01" "Waits for: T9 merged" "Waits for: PR 7"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "$tickets/01-first.md:4: a second Blocked by: line (the first is line 3)"
  assert_contains "$stderr" "$tickets/02-second.md:5: a second Waits for: line (the first is line 4)"
}

@test "None is read in any letter case, plain or bold, as no blocker" {
  fresh_tickets
  ticket 01-first "Blocked by: none"
  ticket 02-second "**Blocked by:** NONE"
  ticket 03-third "Blocked by: nOnE  "
  run_bin -0 --separate-stderr team-tickets T172 --check
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c 'map([.ticket, .state, .blocked_by])' <<<"$output")" \
    '[["01","ready",[]],["02","ready",[]],["03","ready",[]]]'
}

@test "--check refuses a Blocked by: line with anything else on it" {
  fresh_tickets
  ticket 01-first "Blocked by: None. Do it next"
  ticket 02-second "Blocked by: 01,03"
  ticket 03-third "- **Blocked by:** 1"
  ticket 04-fourth "blocked by: none"
  ticket 05-fifth "**Waits for:**"
  run_bin -1 --separate-stderr team-tickets T172 --check
  local form="write 'Blocked by: None' or 'Blocked by: 01, 03', the label optionally bold, nothing else on the line"
  assert_contains "$stderr" "$tickets/01-first.md:3: a malformed Blocked by: line; $form"
  assert_contains "$stderr" "$tickets/02-second.md:3: a malformed Blocked by: line; $form"
  assert_contains "$stderr" "$tickets/03-third.md:3: a malformed Blocked by: line; $form"
  assert_contains "$stderr" "$tickets/04-fourth.md:3: a malformed Blocked by: line; $form"
  assert_contains "$stderr" "$tickets/05-fifth.md:3: a malformed Waits for: line; write 'Waits for: <an outside condition>', the label optionally bold"
  # 05 has no Blocked by: line either.
  assert_contains "$stderr" "$tickets/05-fifth.md: no Blocked by: line"
}

@test "a Blocked by: mentioned inside a sentence, a list item or a code block is not a ticket's line" {
  fresh_tickets
  ticket 01-first "Blocked by: None" "It parses the \`Blocked by:\` line." \
    "- [ ] two \`Blocked by:\` lines are refused" '```' "Blocked by: 07" '```'
  run_bin -0 team-tickets T172 --check
}

@test "--check refuses a blocker that is no ticket, and a ticket number twice" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  ticket 02-second "Blocked by: 01, 07"
  ticket 03-third "Blocked by: 01, 01"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/02-second.md:3: blocker 07 is no ticket of T172
team-tickets: $tickets/03-third.md:3: blocker 01 is named twice"
}

@test "--check refuses a cycle, naming the Blocked by: line of its lowest ticket" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  ticket 02-second "Blocked by: 01, 04"
  ticket 03-third "Blocked by: 02"
  ticket 04-fourth "Blocked by: 03"
  ticket 05-fifth "Blocked by: 05"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/02-second.md:3: a cycle of blockers: 02 -> 04 -> 03 -> 02
team-tickets: $tickets/05-fifth.md:3: a cycle of blockers: 05 -> 05"
}

@test "--check refuses a file in tickets/ not named NN-<slug>.md" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  printf '# notes\n' >"$tickets/notes.md"
  printf '# third\n\nBlocked by: None\n' >"$tickets/3-third.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "$tickets/3-third.md: not named NN-<slug>.md, NN the ticket's two-digit number"
  assert_contains "$stderr" "$tickets/notes.md: not named NN-<slug>.md"
}

@test "reads the tickets of every open worktree of the task, each project's task_dir, as one set" {
  fresh_tickets
  ticket 01-first "Blocked by: None"
  local wt2=$BATS_TEST_TMPDIR/wt2
  mkdir -p "$wt2/.work/task/tickets"
  printf '# 02: second\n\n**Blocked by:** 01\n' >"$wt2/.work/task/tickets/02-second.md"
  event T172 worktree-added "$(jq -cn --arg wt "$wt2" \
    '{project: "other", branch: "feat/T172-other", base: "main", base_sha: "644a76b", worktree: $wt}')"
  ticket_done 01
  run_bin -0 team-tickets T172
  assert_equal "$output" "01 done    first
02 ready   second"
  run_bin -0 team-tickets T172 --json
  assert_equal "$(jq -c 'map(.project)' <<<"$output")" '["proj","other"]'
  # A number in both is refused.
  printf '# 01: again\n\nBlocked by: None\n' >"$wt2/.work/task/tickets/01-again.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "$wt2/.work/task/tickets/01-again.md: ticket 01 is also $tickets/01-first.md"
  # A returned worktree is no longer read.
  rm "$wt2/.work/task/tickets/01-again.md"
  event T172 worktree-returned "$(jq -cn --arg wt "$wt2" '{project: "other", worktree: $wt}')"
  run_bin -0 team-tickets T172
  assert_equal "$output" "01 done    first"
}

# touches_set: the task directory holds the Touches: fixture set, its tickets, scope.txt and
# spec.md.
touches_set() {
  fresh_tickets
  cp "$REPO_ROOT"/tests/fixtures/tickets-touches/tickets/*.md "$tickets/"
  cp "$REPO_ROOT"/tests/fixtures/tickets-touches/scope.txt "$REPO_ROOT"/tests/fixtures/tickets-touches/spec.md "$task_dir/"
}

@test "--check passes a set with Touches: lines and a Parallel: line; --json gives each ticket's touches" {
  touches_set
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 7 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c 'map([.ticket, .touches])' <<<"$output")" \
    '[["01",["bin/team-a","tests/team-a.bats"]],["02",["bin/lib/one.jq","tests/team-b.bats"]],["03",["bin/lib/","docs/manual.md"]],["04",["bin/team-a","docs/manual.md"]],["05",["docs/manual.md"]],["06",["bin/team-a"]],["07",null]]'
  # The text listing does not change.
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" "01 ready   team-a
02 ready   lib-one
03 blocked lib-and-manual: on 01, 02
04 ready   team-a-again
05 blocked manual: on 04
06 blocked team-a-last: on 05
07 ready   unbounded"
}

@test "--check refuses a malformed or second Touches: line; one in prose, a list item or a fence is none" {
  fresh_tickets
  printf '%s\n' bin/team-a tests/team-a.bats docs/manual.md >"$task_dir/scope.txt"
  local form="a malformed Touches: line; write 'Touches: bin/team-next, tests/team-next.bats', repository paths as scope.txt has them (a directory ending in /) joined by ', ', with no leading /, no . or .., no glob and no space, the label optionally bold"
  ticket 01-lead "Blocked by: None" "Touches: /bin/team-a"
  ticket 02-dots "Blocked by: None" "Touches: bin/../team-a"
  ticket 03-dot "Blocked by: None" "Touches: ./bin/team-a"
  ticket 04-glob "Blocked by: None" "Touches: bin/*.sh"
  ticket 05-question "Blocked by: None" "Touches: bin/team-?"
  ticket 06-bracket "Blocked by: None" "Touches: bin/team-[ab]"
  ticket 07-comma "Blocked by: None" "Touches: bin/team-a,tests/team-a.bats"
  ticket 08-space "Blocked by: None" "Touches: bin/team-a tests/team-a.bats"
  ticket 09-empty "Blocked by: None" "**Touches:**"
  ticket 10-listed "Blocked by: None" "- Touches: bin/team-a"
  ticket 11-lower "Blocked by: None" "touches: bin/team-a"
  ticket 12-double "Blocked by: None" "Touches: bin//team-a"
  ticket 13-trailing "Blocked by: None" "Touches: bin/team-a, "
  ticket 14-second "Blocked by: None" "Touches: bin/team-a" "**Touches:** tests/team-a.bats"
  ticket 15-prose "Blocked by: None" "It reads the \`Touches:\` line." "- [ ] touches: every path" \
    '```' "Touches: /nowhere" '```' "Touches: docs/manual.md"
  ticket 16-backtick "Blocked by: None" "Touches: \`bin/team-a\`, \`docs/manual.md\`"
  run_bin -1 --separate-stderr team-tickets T172 --check
  local n
  for n in 01-lead 02-dots 03-dot 04-glob 05-question 06-bracket 07-comma 08-space 09-empty 10-listed 11-lower 12-double 13-trailing 16-backtick; do
    assert_contains "$stderr" "team-tickets: $tickets/$n.md:4: $form"
  done
  assert_contains "$stderr" "team-tickets: $tickets/14-second.md:5: a second Touches: line (the first is line 4)"
  [[ $stderr != *"15-prose"* ]]
  [[ $stderr != *'`bin/team-a`'* ]]
  # A directory ending in / is a well-formed path.
  fresh_tickets
  printf '%s\n' bin/lib/ tests/team-a.bats >"$task_dir/scope.txt"
  ticket 01-dir "Blocked by: None" "**Touches:** bin/lib/, tests/team-a.bats  "
  run_bin -0 --separate-stderr team-tickets T172 --check
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$(jq -c '.[0].touches' <<<"$output")" '["bin/lib/","tests/team-a.bats"]'
}

@test "--check refuses a Touches: path in no line of scope.txt, and a Touches: line with no scope.txt" {
  touches_set
  ticket 08-outside "Phase: 2" "Blocked by: 07" "Touches: bin/team-b, bin/lib/two.jq, bin/lib, tests/"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/08-outside.md:5: bin/team-b is in no line of scope.txt
team-tickets: $tickets/08-outside.md:5: bin/lib is in no line of scope.txt
team-tickets: $tickets/08-outside.md:5: tests/ is in no line of scope.txt"
  rm "$task_dir/scope.txt"
  rm "$tickets/08-outside.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "team-tickets: $tickets/01-team-a.md:5: a Touches: line splits the task directory's scope.txt, and there is none"
  assert_contains "$stderr" "team-tickets: $tickets/06-team-a-last.md:7: a Touches: line splits the task directory's scope.txt, and there is none"
  [[ $stderr != *"07-unbounded"* ]]
  # With no Touches: line in any ticket, no scope.txt is needed.
  fresh_tickets
  spec_file "$task_dir/spec.md"
  ticket 01-plain "Blocked by: None"
  run_bin -0 --separate-stderr team-tickets T172 --check
}

@test "when every ticket has a Touches: line, a scope.txt line none covers is named" {
  touches_set
  printf '%s\n' "" "templates/" "docs/manual.md" >>"$task_dir/scope.txt"
  # 07 has no Touches: line, so the scope is not held to the tickets.
  run_bin -0 --separate-stderr team-tickets T172 --check
  ticket 07-unbounded "Phase: 2" "Blocked by: 06" "Touches: tests/team-b.bats"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/scope.txt:7: templates/ is in no ticket's Touches: line"
  # A Touches: path under a directory line covers it.
  ticket 07-unbounded "Phase: 2" "Blocked by: 06" "Touches: templates/briefs/build.md"
  run_bin -0 --separate-stderr team-tickets T172 --check
}

@test "--check refuses two tickets that may build at once and share a path, once at the higher one's Touches: line" {
  touches_set
  # 08 may build at once with 01, 02 and 03, none of which it blocks or is blocked by: it shares a
  # file with 01, a directory holding 02's file (which both touch) and the very directory with 03.
  ticket 08-shares "Blocked by: None" "Touches: tests/team-a.bats, bin/lib/"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/08-shares.md:4: tickets 01 and 08 may build at once (phase 1, neither blocks the other) and both touch tests/team-a.bats; block one on the other, or split the path
team-tickets: $tickets/08-shares.md:4: tickets 02 and 08 may build at once (phase 1, neither blocks the other) and both touch bin/lib/one.jq; block one on the other, or split the path
team-tickets: $tickets/08-shares.md:4: tickets 03 and 08 may build at once (phase 1, neither blocks the other) and both touch bin/lib/; block one on the other, or split the path"
  # Blocked through a chain, 08 builds after both: nothing is named.
  ticket 08-shares "Blocked by: 03" "Touches: tests/team-a.bats, bin/lib/"
  run_bin -0 --separate-stderr team-tickets T172 --check
  # In phase 2, 08 shares bin/team-a with 04 and 06; 06 is ordered after 04, but neither orders 08.
  ticket 08-shares "Phase: 2" "Blocked by: None" "Touches: bin/team-a"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/08-shares.md:5: tickets 04 and 08 may build at once (phase 2, neither blocks the other) and both touch bin/team-a; block one on the other, or split the path
team-tickets: $tickets/08-shares.md:5: tickets 06 and 08 may build at once (phase 2, neither blocks the other) and both touch bin/team-a; block one on the other, or split the path"
  # 07 has no Touches: line: it is never named, beside any ticket.
  [[ $stderr != *"tickets 07"* ]]
  [[ $stderr != *"and 07 "* ]]
}

@test "--check refuses a malformed or second Parallel: line in spec.md, and more caps than the tickets' phases" {
  touches_set
  local form="a malformed Parallel: line; write 'Parallel: 2' or 'Parallel: 2, 1', a cap from 1 to 3 per phase, the label optionally bold, nothing else on the line"
  local value
  for value in "Parallel: 0" "Parallel: 4" "Parallel: 2,1" "Parallel: two" "Parallel: 2, 1 for now" "- Parallel: 2" "parallel: 2" "**Parallel:**"; do
    spec_file "$task_dir/spec.md" "$value"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $task_dir/spec.md:3: $form"
  done
  spec_file "$task_dir/spec.md" "**Parallel:** 3" "Parallel: 1, 2"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md:4: a second Parallel: line (the first is line 3)"
  spec_file "$task_dir/spec.md" "Parallel: 2, 1, 3"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md:3: Parallel: names 3 caps, but the tickets have 2 phases"
  # Fewer caps than phases are fine (the last holds for later ones), and so is no Parallel: line.
  spec_file "$task_dir/spec.md" "**Parallel:** 3  " "The Parallel: line is the planner's."
  run_bin -0 --separate-stderr team-tickets T172 --check
  spec_file "$task_dir/spec.md"
  run_bin -0 --separate-stderr team-tickets T172 --check
  # A Parallel: line in a ticket is no spec's line.
  ticket 08-parallel "Phase: 2" "Blocked by: 07" "Parallel: 9"
  run_bin -0 --separate-stderr team-tickets T172 --check
}

@test "--check holds the spec's Pick: line to pick/pick.json, each picked option by one ticket" {
  touches_set
  # pick_line <line>...: the spec with those lines, then --check, refused.
  pick_line() {
    spec_file "$task_dir/spec.md" "$@"
    run_bin -1 --separate-stderr team-tickets T172 --check
  }
  local spec=$task_dir/spec.md no_hash
  no_hash=$(printf 'f%.0s' {1..64})
  pick_line "Pick: $no_hash; B2 by 06"
  assert_equal "$stderr" "team-tickets: $spec:3: a Pick: line, and no $task_dir/pick/pick.json: keep the pick with look pick, or cut the line"

  make_pick "$task_dir" B2 C1
  pick_line "no such line"
  assert_equal "$stderr" "team-tickets: $spec: no Pick: line, and $task_dir/pick/pick.json is there: write 'Pick: $pick_hash', then '; B2 by 06, C1 by 08', each picked option by the ticket that finishes its screen"
  pick_line "Pick: $no_hash; B2 by 02, C1 by 03"
  assert_equal "$stderr" "team-tickets: $spec:3: the Pick: line names another pick: $task_dir/pick/pick.json is $pick_hash"
  local line form="a malformed Pick: line; write 'Pick: <sha256 of pick/pick.json>; B2 by 06, C1 by 08', each picked option by one ticket, the label optionally bold, nothing else on the line, and the hash alone for a task with no tickets"
  for line in "Pick: B2" "Pick: $pick_hash;" "Pick: $pick_hash; B2 by 2, C1 by 03" "Pick: $pick_hash, B2 by 02" "- Pick: $pick_hash"; do
    pick_line "$line"
    assert_equal "$stderr" "team-tickets: $spec:3: $form"
  done
  pick_line "Pick: $pick_hash; B2 by 02, C1 by 03" "Pick: $pick_hash; B2 by 02, C1 by 03"
  assert_equal "$stderr" "team-tickets: $spec:4: a second Pick: line (the first is line 3)"

  pick_line "Pick: $pick_hash"
  assert_equal "$stderr" "team-tickets: $spec:3: picked option B2 is by no ticket
team-tickets: $spec:3: picked option C1 is by no ticket"
  pick_line "Pick: $pick_hash; B2 by 02, C1 by 03, B2 by 04"
  assert_equal "$stderr" "team-tickets: $spec:3: picked option B2 is by 2 tickets (02, 04): name the one that finishes its screen"
  pick_line "Pick: $pick_hash; B2 by 02, C1 by 44"
  assert_equal "$stderr" "team-tickets: $spec:3: C1 is by 44, which is no ticket of T172"
  pick_line "Pick: $pick_hash; B2 by 02, C1 by 03, A1 by 03"
  assert_equal "$stderr" "team-tickets: $spec:3: A1 is not a picked option"

  spec_file "$spec" "**Pick:** $pick_hash; B2 by 02, C1 by 03"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_contains "$output" "7 tickets, every Blocked by:"
  # A name from an ask of several questions has its question's number before the letter.
  make_pick "$task_dir" 1B 12A3
  spec_file "$spec" "Pick: $pick_hash; 1B by 02, 12A3 by 03"
  run_bin -0 --separate-stderr team-tickets T172 --check
  # The listing is no check of the plan: it reads on.
  spec_file "$spec" "Pick: $no_hash"
  run_bin -0 --separate-stderr team-tickets T172
}

@test "--check holds the Pick: line of a task with no tickets, which writes the hash alone" {
  rm -r "${tickets:?}"
  make_pick "$task_dir" B2
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "$task_dir/spec.md: no Pick: line"
  spec_file "$task_dir/spec.md" "Pick: $pick_hash; B2 by 02"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md:3: B2 is by 02, which is no ticket of T172"
  spec_file "$task_dir/spec.md" "Pick: $pick_hash"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: T172 has no tickets in its open worktrees"
}

@test "--check refuses a task directory with no spec.md, no failure modes section, a second one or an empty one" {
  local section="## Failure modes and assumptions"
  rm "$task_dir/spec.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$output" ""
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md: no spec.md beside the tickets: write it, with a $section section"
  # No section, a level-3 heading of its name, or the name in prose or a heading of another name.
  printf '%s\n' "# spec" "" "### Failure modes and assumptions" "" "- a crash" "" \
    "The ## Failure modes and assumptions section is required." "## Failure modes" "- a crash" >"$task_dir/spec.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md: no $section section: list each failure mode the change must handle with its handling and the test that proves it, and each assumption not verified that would change the design, or none"
  # A second section is named at its line, after the first.
  spec_file "$task_dir/spec.md" "## Testing Decisions" "" "- tests" "" "$section" "" "- again"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md:11: a second $section section (the first is line 7)"
  # An empty one: nothing before the next heading of level 1 or 2, prose, a subsection with
  # nothing, a list marker with no text, or an item only inside a fence.
  # Each body's lines are joined by |.
  local body lines
  for body in "" "Nothing here." "### Failure modes|" "-" "- " "1." '```|- a crash|```' "nothing" "none of these"; do
    IFS='|' read -ra lines <<<"$body"
    printf '%s\n' "# spec" "" "$section" "" "${lines[@]}" "" "## Testing Decisions" "" "- tests" >"$task_dir/spec.md"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $task_dir/spec.md:3: the $section section is empty: list its items, or write none"
  done
  printf '%s\n' "# spec" "" "$section" >"$task_dir/spec.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $task_dir/spec.md:3: the $section section is empty: list its items, or write none"
  # Each task directory with tickets is held to its own spec.md.
  spec_file "$task_dir/spec.md"
  local wt2=$BATS_TEST_TMPDIR/wt2
  mkdir -p "$wt2/.work/task/tickets"
  printf '# 20: other\n\nBlocked by: None\n' >"$wt2/.work/task/tickets/20-other.md"
  event T172 worktree-added "$(jq -cn --arg wt "$wt2" \
    '{project: "other", branch: "feat/T172-other", base: "main", base_sha: "644a76b", worktree: $wt}')"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $wt2/.work/task/spec.md: no spec.md beside the tickets: write it, with a $section section"
  spec_file "$wt2/.work/task/spec.md"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 20 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
}

@test "the failure modes section is found in any case, with ### subsections, a list item or none, never inside a fence" {
  local section="## Failure modes and assumptions"
  local clean="T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
  local heading body
  for heading in "$section" "## failure Modes AND assumptions  " "## FAILURE MODES AND ASSUMPTIONS"; do
    for body in "- a crash: rerun" "* a crash" "+ a crash" "1. a crash" "  - an indented item" "none" "None." "NONE" "- none"; do
      printf '%s\n' "# spec" "" "$heading" "" "$body" "" "## Testing Decisions" >"$task_dir/spec.md"
      run_bin -0 --separate-stderr team-tickets T172 --check
      assert_equal "$output" "$clean"
    done
  done
  # Its ### subsections are inside it, and the item may be under one, after prose.
  printf '%s\n' "# spec" "" "$section" "" "Each is handled." "" "### Failure modes" "" "### Assumptions" "" "- one" "" "# Appendix" >"$task_dir/spec.md"
  run_bin -0 --separate-stderr team-tickets T172 --check
  # A heading inside a fenced block is no section, and ends none: the item after it counts.
  printf '%s\n' "# spec" "" '```markdown' "$section" "" "- in the fence" '```' "" "$section" "" '~~~' "## Testing Decisions" '~~~' "- a crash" >"$task_dir/spec.md"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$clean"
  printf '%s\n' "# spec" "" '```markdown' "$section" "" "- in the fence" '```' >"$task_dir/spec.md"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "team-tickets: $task_dir/spec.md: no $section section"
}

@test "--check holds a spec of the team's own project to one ## Rust core section, and no other project's spec" {
  local section="## Rust core" own=$BATS_TEST_TMPDIR/own spec
  local clean="T172: 20 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present, and the Rust core section on the team's own project"
  local missing="no $section section: on the team's own project, say where the change lands in docs/rust-core.md (its crate, seam and config) and the lines of that doc it adds or changes, or none"
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[agent-team]
repo = "owner/agent-team"
path = "projects/agent-team"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[agent-team.pool]
provider = "git"
slots = ["projects/agent-team-slots/1"]
TOML
  mkdir -p "$own/.scratch/task/tickets"
  printf '# 20: own

Blocked by: None
' >"$own/.scratch/task/tickets/20-own.md"
  event T172 worktree-added "$(jq -cn --arg wt "$own"     '{project: "agent-team", branch: "feat/T172-own", base: "dev", base_sha: "644a76b", worktree: $wt}')"
  spec=$own/.scratch/task/spec.md
  # The failure modes section alone, a level-3 heading of its name, or the name in prose or in a
  # fence.
  spec_file "$spec" "### Rust core" "" "- team-model" "" "The ## Rust core section is required." '```' "$section" "- in the fence" '```'
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec: $missing"
  # A second section is named at its line, after the first.
  spec_file "$spec" "$section" "" "- team-cli" "" "$section" "" "- again"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec:7: a second $section section (the first is line 3)"
  # An empty one: prose alone, or nothing before the next heading of level 1 or 2.
  local body
  for body in "" "Nothing here." "-"; do
    spec_file "$spec" "$section" "" "$body"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $spec:3: the $section section is empty: list its items, or write none"
  done
  # Both rules hold at once, each named.
  printf '%s
' "# spec" >"$spec"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_contains "$stderr" "team-tickets: $spec: no ## Failure modes and assumptions section"
  assert_contains "$stderr" "team-tickets: $spec: $missing"
  # Found in any case, holding a list item or none; the other project's spec, which has none,
  # passes.
  for body in "## Rust core|- team-core, vcs: the docs/rust-core.md line of bin/team-merge" "## rust CORE  |none" "## RUST CORE|### Crates|1. team-model"; do
    local lines
    IFS='|' read -ra lines <<<"$body"
    spec_file "$spec" "${lines[@]}"
    run_bin -0 --separate-stderr team-tickets T172 --check
    assert_equal "$output" "$clean"
  done
  assert_equal "$(grep -c 'Rust core' "$task_dir/spec.md")" 0
  # With no task directory of the team's own project, the line is as before.
  rm -r "${own:?}/.scratch/task/tickets"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
}

@test "--check holds a spec of the team's own project whose scope.txt names a role prompt to one ## Standing text section, and asks nothing of any other" {
  local section="## Standing text" own=$BATS_TEST_TMPDIR/own spec scope
  local missing="no $section section: a spec whose scope.txt names a role prompt says, for each role prompt it changes, its bytes at the base, its cap in tests/coordinator-manual.bats (ROLE_CAPS, or manual_bytes and manual_lines for roles/coordinator.md), the bytes the change adds and cuts, and where it goes over, the cut that pays for it, or the raise: covered by a line Daniel approved for that prompt, or asked of Daniel"
  local clean="T172: 20 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present, and the Rust core section on the team's own project"
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[agent-team]
repo = "owner/agent-team"
path = "projects/agent-team"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[agent-team.pool]
provider = "git"
slots = ["projects/agent-team-slots/1"]
TOML
  mkdir -p "$own/.scratch/task/tickets"
  printf '# 20: own

Blocked by: None
' >"$own/.scratch/task/tickets/20-own.md"
  event T172 worktree-added "$(jq -cn --arg wt "$own" '{project: "agent-team", branch: "feat/T172-own", base: "dev", base_sha: "644a76b", worktree: $wt}')"
  spec=$own/.scratch/task/spec.md scope=$own/.scratch/task/scope.txt
  # A scope.txt naming roles/builder.md, and a spec with the Rust core section but no Standing text.
  printf '%s\n' "bin/team-tickets" "roles/builder.md" >"$scope"
  spec_file "$spec" "## Rust core" "" "none"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec: $missing"
  # The same with the section holding a list item, or none, passes.
  spec_file "$spec" "## Rust core" "" "none" "" "$section" "" "- roles/builder.md: 11000 bytes of 12000, adds 300 and cuts 0, stays under"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$clean"
  spec_file "$spec" "## Rust core" "" "none" "" "$section" "" "none"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$clean"
  # An empty section is named at its line.
  spec_file "$spec" "## Rust core" "" "none" "" "$section"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec:7: the $section section is empty: list its items, or write none"
  # The directory roles/ alone names every role prompt.
  printf '%s\n' "bin/team-tickets" "roles/" >"$scope"
  spec_file "$spec" "## Rust core" "" "none"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec: $missing"
  # A scope.txt naming no role prompt needs none.
  printf '%s\n' "bin/team-tickets" "tests/coordinator-manual.bats" >"$scope"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$clean"
  # Another project's task directory naming roles/x.md needs none.
  rm -r "${own:?}/.scratch/task/tickets"
  printf '%s\n' "roles/x.md" >"$task_dir/scope.txt"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
}

@test "--check holds a spec of a project with design_watch whose worktree keeps docs/adr/ to one ## Design section, and asks nothing of one without either" {
  local section="## Design" spec=$task_dir/spec.md listing json body lines
  local plain="T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present"
  local missing="no $section section: the project keeps ADRs (docs/adr/): answer the design question, and name the ADRs the plan follows, contradicts or adds, or none"
  # No docs/adr/ directory, or a file of that name: no Design section is asked for.
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$plain"
  mkdir -p "$wt/docs"
  : >"$wt/docs/adr"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$plain"
  run_bin -0 --separate-stderr team-tickets T172
  listing=$output
  run_bin -0 --separate-stderr team-tickets T172 --json
  json=$output
  rm "$wt/docs/adr"
  mkdir "$wt/docs/adr"
  # A project without design_watch needs none, though its worktree keeps docs/adr/.
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$plain"
  sed -i '/^\[proj\]$/a design_watch = true' "$TEAM_HOME/projects.toml"
  # A level-3 heading of its name, the name in prose, a heading of a longer name or one in a fence.
  spec_file "$spec" "### Design" "" "- follows ADR 0001" "" "The ## Design section is required." \
    "## Design notes" "- a note" '```' "$section" "- in the fence" '```'
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$output" ""
  assert_equal "$stderr" "team-tickets: $spec: $missing"
  # The listing and --json read it as before.
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" "$listing"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$output" "$json"
  # A second section is named at its line, after the first.
  spec_file "$spec" "$section" "" "- follows ADR 0001" "" "$section" "" "- again"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec:7: a second $section section (the first is line 3)"
  # An empty one: nothing, prose alone, or a list marker with no text, before the next heading.
  for body in "" "Nothing here." "-"; do
    spec_file "$spec" "$section" "" "$body"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $spec:3: the $section section is empty: list its items, or write none"
  done
  # Found in any case, with trailing blanks, holding a list item (under a ### subsection too) or
  # none.
  for body in "## Design|- No special case. Follows ADR 0001." "## design  |none" "## DESIGN|### ADRs|1. follows 0003"; do
    IFS='|' read -ra lines <<<"$body"
    spec_file "$spec" "${lines[@]}"
    run_bin -0 --separate-stderr team-tickets T172 --check
    assert_equal "$output" "$plain, and the Design section where the project keeps ADRs"
  done
  # Each task directory is held by its own worktree and project: another one without docs/adr/
  # needs none, nor one keeping it in a project without design_watch, and once both hold its spec
  # is refused too.
  local wt2=$BATS_TEST_TMPDIR/wt2
  mkdir -p "$wt2/.work/task/tickets"
  printf '# 20: other\n\nBlocked by: None\n' >"$wt2/.work/task/tickets/20-other.md"
  spec_file "$wt2/.work/task/spec.md"
  event T172 worktree-added "$(jq -cn --arg wt "$wt2" \
    '{project: "other", branch: "feat/T172-other", base: "main", base_sha: "644a76b", worktree: $wt}')"
  run_bin -0 --separate-stderr team-tickets T172 --check
  mkdir -p "$wt2/docs/adr"
  run_bin -0 --separate-stderr team-tickets T172 --check
  sed -i '/^\[other\]$/a design_watch = true' "$TEAM_HOME/projects.toml"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $wt2/.work/task/spec.md: $missing"
}

@test "the listing and --json read a task whose spec lacks the failure modes section, or has no spec, as before" {
  local listing json
  run_bin -0 --separate-stderr team-tickets T172
  listing=$output
  run_bin -0 --separate-stderr team-tickets T172 --json
  json=$output
  printf '%s\n' "# spec" "" "Parallel: 2" >"$task_dir/spec.md"
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" "$listing"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$output" "$json"
  assert_equal "$(jq length <<<"$output")" 19
  rm "$task_dir/spec.md"
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" "$listing"
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$output" "$json"
}

@test "each task directory's tickets are held to its own scope.txt, and tickets of two projects never share a path" {
  fresh_tickets
  printf '%s\n' bin/team-a >"$task_dir/scope.txt"
  ticket 01-first "Blocked by: None" "Touches: bin/team-a"
  local wt2=$BATS_TEST_TMPDIR/wt2
  mkdir -p "$wt2/.work/task/tickets"
  printf '%s\n' bin/team-a bin/team-b >"$wt2/.work/task/scope.txt"
  spec_file "$wt2/.work/task/spec.md"
  printf '# 02: second\n\nBlocked by: None\n\nTouches: bin/team-a, bin/team-b\n' >"$wt2/.work/task/tickets/02-second.md"
  event T172 worktree-added "$(jq -cn --arg wt "$wt2" \
    '{project: "other", branch: "feat/T172-other", base: "main", base_sha: "644a76b", worktree: $wt}')"
  run_bin -0 --separate-stderr team-tickets T172 --check
  # 01's directory has no bin/team-b, and the other's scope line is named at its own scope.txt.
  ticket 01-first "Blocked by: None" "Touches: bin/team-b"
  printf '%s\n' bin/team-c >>"$wt2/.work/task/scope.txt"
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $tickets/01-first.md:4: bin/team-b is in no line of scope.txt
team-tickets: $task_dir/scope.txt:1: bin/team-a is in no ticket's Touches: line
team-tickets: $wt2/.work/task/scope.txt:3: bin/team-c is in no ticket's Touches: line"
}

@test "a task with no tickets lists none; an unknown task is refused" {
  rm -r "${tickets:?}"
  run_bin -0 --separate-stderr team-tickets T172
  assert_equal "$output" ""
  assert_equal "$stderr" "team-tickets: T172 has no tickets in its open worktrees"
  run_bin -0 --separate-stderr team-tickets T172 --json
  assert_equal "$output" "[]"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" ""
  assert_equal "$stderr" "team-tickets: T172 has no tickets in its open worktrees"
  run_bin -1 --separate-stderr team-tickets T404
  assert_contains "$stderr" "unknown task T404"
}

@test "a malformed command line is a usage error" {
  run_bin -2 team-tickets
  run_bin -2 team-tickets 172
  run_bin -2 team-tickets T172 --bogus
  run_bin -2 team-tickets T172 T173
  run_bin -2 team-tickets T172 --check --json
}

@test "it never writes: the ledger and the tickets are unchanged" {
  ticket_done 01
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl"; cat "$tickets"/*.md)
  run_bin -0 team-tickets T172
  run_bin -0 team-tickets T172 --check
  run_bin -0 team-tickets T172 --json
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl"; cat "$tickets"/*.md)" "$before"
}

@test "--help prints the header with both line formats and the failure modes check" {
  run_bin -0 team-tickets --help
  assert_contains "$output" "Usage: team-tickets T<n> [--check | --json"
  assert_contains "$output" "Blocked by: None"
  assert_contains "$output" "Waits for:"
  assert_contains "$output" '"## Failure
modes and assumptions" section in its spec.md'
  assert_contains "$output" "a task directory with no spec.md, a spec with no such"
  assert_contains "$output" 'one "## Rust
core" section as well'
  assert_contains "$output" '"## Standing text" section as well: each role prompt
it changes'
  assert_contains "$output" 'A task directory of a project whose design_watch is true'
  assert_contains "$output" 'section, saying the project keeps ADRs'
}

# The two briefs that write tickets give the formats, so the planner's role, which every planner
# session loads, leaves them to the briefs (Daniel's rule, 2026-11-23).
@test "the planner's briefs give the line formats, the Phase:, Touches: and Parallel: lines, each repository's task directory and the check, and the manual names team-tickets" {
  local file
  if grep -nF 'Blocked by:' "$REPO_ROOT/roles/planner.md"; then return 1; fi
  for file in templates/briefs/planner-feature.md templates/briefs/planner-interview.md; do
    assert_contains "$(cat "$REPO_ROOT/$file")" '`Blocked by: None` or `Blocked by: 01, 03`'
    assert_contains "$(cat "$REPO_ROOT/$file")" '`Waits for: <an outside condition>`'
    assert_contains "$(cat "$REPO_ROOT/$file")" 'optionally bold'
    assert_contains "$(cat "$REPO_ROOT/$file")" 'team-tickets'
    assert_contains "$(cat "$REPO_ROOT/$file")" '`Phase: <n>` line'
    assert_contains "$(cat "$REPO_ROOT/$file")" '`Touches: bin/team-next, tests/team-next.bats`'
    assert_contains "$(cat "$REPO_ROOT/$file")" 'keep tickets that may build at once disjoint'
    assert_contains "$(cat "$REPO_ROOT/$file")" '`Parallel:` line in `spec.md`, a cap from 1 to 3 per phase'
    # A task with worktrees in two repositories has each one's tickets in its own worktree.
    assert_contains "$(cat "$REPO_ROOT/$file")" "each repository's tickets, its own \`scope.txt\` and a \`spec.md\`"
  done
  assert_contains "$(cat "$REPO_ROOT/templates/briefs/planner-feature.md")" '`{{team_bin}}/team-tickets {{task}} --check`'
  assert_contains "$(cat "$REPO_ROOT/templates/briefs/planner-interview.md")" '`{{team_bin}}/team-tickets {{task}} --check`'
  # The planner may run that check for its own task, and only that.
  assert_contains "$(jq -r '.permissions.allow[]' "$REPO_ROOT/settings/planner.json")" \
    'Bash(@TEAM_CODE@/bin/team-tickets @TASK@ --check)'
  assert_contains "$(cat "$REPO_ROOT/roles/coordinator.md")" '`team-tickets T<n> --check`'
  assert_contains "$(cat "$REPO_ROOT/roles/coordinator.md")" '`team-tickets T<n>` shows'
}

@test "each build-path planner brief asks for the failure modes section, right after the decisions line, and, on the team's own project alone, the Rust core and Standing text sections" {
  mkdir -p "$TEAM_HOME/tasks/T172"
  # teamd's preferences record with no preference, without which team-brief warns.
  preferences_record
  event T172 conversation '{conversation: "1563000000000000012"}'
  event T172 interview-conversation '{conversation: "1565400000000000012"}'
  local template decisions failure rust standing
  decisions='and end with the line `Left to the builder: none`, or each choice left open and why.'
  failure='   Between its Implementation Decisions and its Testing Decisions it has a `## Failure modes and assumptions` section, which `team-tickets --check` requires: each way the change can fail that it must handle (a crash mid-step, a rerun, two runs at once, a record or a service missing), with its handling and the test that proves it, and each assumption you could not verify that would change the design if wrong, or `none`; leave out what would change nothing.'
  rust='   On agent-team, the team'"'"'s own project, read `docs/rust-core.md` first, and give the spec a `## Rust core` section, which `team-tickets --check` requires there: where the change lands in the Rust core (its crate, seam and config) and the design statements and table rows of `docs/rust-core.md` it adds or changes, which a ticket changes in the doc, or `none`, which is the answer for behaviour a test names.'
  standing='   On agent-team, when `scope.txt` names a role prompt (`roles/<name>.md`), give the spec a `## Standing text` section, which `team-tickets --check` requires there: each such prompt'"'"'s bytes now against its cap in `tests/coordinator-manual.bats` (`ROLE_CAPS`, or manual_bytes and manual_lines for roles/coordinator.md), the bytes the change adds and cuts, and where it goes over, the cut that pays for it or the cap raise: growth by exactly a line Daniel already approved in a plan, spec or hand-off that named that prompt is written here as covered, quoting the line and saying where they approved it and that it named the prompt, and is asked of nobody, a cap it would go over set to the prompt'"'"'s size at the head; any other raise, a line approved for another file included, you put to Daniel as a question before you report `done`.'
  # The project's own spec sections come from one file (templates/briefs/spec-sections/): proj,
  # which is not the team's own project, gets the failure modes line and no Rust core or Standing
  # text line.
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[agent-team]
repo = "owner/agent-team"
path = "projects/agent-team"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[agent-team.pool]
provider = "git"
slots = ["projects/agent-team-slots/1"]
TOML
  mkdir -p "$TEAM_HOME/tasks/T173"
  event T173 opened "$(jq -cn --arg wt "$BATS_TEST_TMPDIR/own" '{project: "agent-team", path: "feature", type: "feat", title: "own",
    branch: "feat/T173-own", base: "dev", base_sha: "aba9d074", worktree: $wt}')"
  event T173 conversation '{conversation: "1563000000000000013"}'
  event T173 interview-conversation '{conversation: "1565400000000000013"}'
  for template in planner-feature planner-interview; do
    run_bin -0 team-brief T172 "$template" --name "$template" --set 'read=- `AGENTS.md`.'
    grep -A1 -F -- "$decisions" "$output" | tail -n 1 | grep -qxF -- "$failure" ||
      { echo "$template lacks the failure modes line after the decisions line" >&2; cat "$output" >&2; return 1; }
    if grep -qF -e "## Rust core" -e "## Standing text" "$output"; then
      echo "$template names the team's own sections on another project" >&2; return 1
    fi
    run_bin -0 team-brief T173 "$template" --name "$template" --set 'read=- `AGENTS.md`.'
    grep -A1 -F -- "$decisions" "$output" | tail -n 1 | grep -qxF -- "$failure" ||
      { echo "$template lacks the failure modes line after the decisions line" >&2; cat "$output" >&2; return 1; }
    grep -qxF -- "$rust" "$output" || { echo "$template lacks the Rust core line" >&2; cat "$output" >&2; return 1; }
    grep -A1 -xF -- "$rust" "$output" | tail -n 1 | grep -qxF -- "$standing" ||
      { echo "$template lacks the Standing text line after the Rust core line" >&2; cat "$output" >&2; return 1; }
  done
}

@test "--check holds an optimize task's spec to one ## Metric and cost model section naming a docs/proofs/ path, and asks nothing of a feature spec" {
  local section="## Metric and cost model" spec=$task_dir/spec.md
  local clean="T172: 19 tickets, every Blocked by:, Waits for:, Phase:, Touches: and Parallel: line well-formed, and the spec's failure modes section present, and the Metric and cost model section of an optimize task"
  local holds="what the section holds: the metric (what is counted and in what unit), the cost model (the model the bound is proved under), the code the proof covers and the proof doc's path under docs/proofs/ in a code span"
  # A feature spec is asked nothing, with or without the section.
  run_bin -0 --separate-stderr team-tickets T172 --check
  [[ $output != *"Metric and cost model"* ]]
  event T172 opened "$(jq -cn --arg wt "$wt" '{project: "proj", path: "optimize", type: "perf", title: "toil",
    branch: "feat/T172-toil", base: "dev", base_sha: "aba9d074", worktree: $wt, message: "1", channel: "2"}')" 2026-11-01T11:00:00Z
  # Missing: the section only in prose or in a fence, or as a level-3 heading.
  spec_file "$spec" "### Metric and cost model" "" "- steps" "" "The ## Metric and cost model section is required." '```' "$section" "- in the fence" '```'
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec: no $section section: an optimize task's spec says $holds"
  # A second section is named at its line, after the first.
  spec_file "$spec" "$section" "" '- steps, in `docs/proofs/a.md`' "" "$section" "" '- again, in `docs/proofs/b.md`'
  run_bin -1 --separate-stderr team-tickets T172 --check
  assert_equal "$stderr" "team-tickets: $spec:7: a second $section section (the first is line 3)"
  # An empty one: prose, a none line (no answer here), or nothing before the next heading.
  local body
  for body in "" "Nothing here." "none" "-"; do
    spec_file "$spec" "$section" "" "$body"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $spec:3: the $section section is empty: list $holds"
  done
  # A list with no docs/proofs/ path in a code span: a bare path, or another directory's.
  for body in "- steps, in docs/proofs/a.md" '- steps, in `docs/adr/a.md`' '- steps, in `docs/proofs/`'; do
    spec_file "$spec" "$section" "" "$body"
    run_bin -1 --separate-stderr team-tickets T172 --check
    assert_equal "$stderr" "team-tickets: $spec:3: the $section section names no docs/proofs/ path: name the proof doc the plan will write in a code span, as \`docs/proofs/<name>.md\`"
  done
  # A good one, in any case, with the path in a later line or a later item.
  spec_file "$spec" "## METRIC and cost MODEL  " "" "- steps counted per call, in calls" "- the proof: \`docs/proofs/steps.md\`"
  run_bin -0 --separate-stderr team-tickets T172 --check
  assert_equal "$output" "$clean"
  # Another path's task, whose later opened line is a feature's, is asked nothing again.
  event T172 opened "$(jq -cn --arg wt "$wt" '{project: "proj", path: "feature", type: "feat", title: "toil",
    branch: "feat/T172-toil", base: "dev", base_sha: "aba9d074", worktree: $wt}')" 2026-11-01T12:00:00Z
  spec_file "$spec"
  run_bin -0 --separate-stderr team-tickets T172 --check
  [[ $output != *"Metric and cost model"* ]]
}

@test "--json --events prints what --json reads from the ledger, reading no ledger, and refuses each malformed use" {
  build_launch 10 a1b2c3d4
  ticket_done 01 02 03 04 05 06 07 08 09
  local events=$BATS_TEST_TMPDIR/events listed
  run_bin -0 --separate-stderr team-tickets T172 --json
  listed=$output
  jq -cs . "$TEAM_HOME/ledger.jsonl" >"$events"
  count_ledger_reads
  run_bin -0 --separate-stderr team-tickets T172 --json --events "$events"
  assert_equal "$output" "$listed"
  assert_equal "$stderr" ""
  assert_equal "$(ledger_reads team-tickets)" 0
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-tickets T172 --events "$events" --json
  assert_equal "$output" "$listed"

  local args
  for args in "--events $events" "--check --events $events" "--graph --events $events" \
    "--html $BATS_TEST_TMPDIR/page --events $events" "--json --events $events --events $events" "--json --events"; do
    # shellcheck disable=SC2086 # the words are the arguments
    run_bin -2 --separate-stderr team-tickets T172 $args
    assert_equal "$output" ""
  done
  run_bin -2 --separate-stderr team-tickets T172 --json --events ""
  assert_equal "$output" ""
  local held
  for held in '[]' '{}' 'not JSON' '[1]' '[{"task":"T172"}] [{"task":"T172"}]' ''; do
    printf '%s' "$held" >"$events"
    run_bin -1 --separate-stderr team-tickets T172 --json --events "$events"
    assert_equal "$output" ""
    assert_equal "$stderr" "team-tickets: $events holds no events of T172 (a JSON array)"
  done
  run_bin -1 --separate-stderr team-tickets T172 --json --events "$BATS_TEST_TMPDIR/nowhere"
  assert_equal "$stderr" "team-tickets: $BATS_TEST_TMPDIR/nowhere holds no events of T172 (a JSON array)"
}
