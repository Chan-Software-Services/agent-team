#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt, sha, url and primary are helpers/team-next.bash's
# team-next on a ticket builder's ticket-done report from its ticket worktree: the task branch
# fast-forwarded to it under the task's lock, its ticket and notes copied back, the worktree
# returned and the fill run, or the line to send when it cannot be; and a task worktree builder's
# ticket-done at a cap above 1. The sandbox is helpers/team-next's, and each report reaches teamd
# through its sends.

load helpers/common
load helpers/github-api
load helpers/team-next

setup() {
  team_next_sandbox
}

teardown() {
  teamd_test_stop
}

@test "a task worktree builder's DONE <NN> in a phase whose cap is above 1 is logged, then hands off to the fill" {
  fill_ready 2
  # fill_ready logged 01 done; this DONE is 01's own, so take that line back out.
  grep -v '"ticket-done"' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger"
  cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
  ticket 02-second "Blocked by: 01" "Touches: two.txt"
  ticket 03-third "Blocked by: 01" "Touches: three.txt"
  ticket 04-fourth "Blocked by: 02, 03" "Touches: four.txt"
  sha=$(git -C "${wt:?}" rev-parse HEAD)
  sends b0000001 ticket-done ticket=01 commits="[\"${sha:0:8}\"]" "line=the first"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=01 commits=[\"${sha:0:8}\"] note=the first
already logged done role=builder session=b0000001
worktree $HOME/slots/proj/2 for ticket 02
brief $TEAM_HOME/tasks/T7/brief-build-02.md
launched T7-builder-02 c0000001
worktree $HOME/slots/proj/3 for ticket 03
brief $TEAM_HOME/tasks/T7/brief-build-03.md
launched T7-builder-03 c0000002"
  # A DONE with others running and none ready is logged, not refused, and launches nothing.
  launched b0000009 brief-build-09
  ticket 09-ninth "Blocked by: None" "Touches: nine.txt"
  ticket 04-fourth "Blocked by: 02, 03, 09" "Touches: four.txt"
  sends b0000009 ticket-done ticket=09 commits="[\"${sha:0:8}\"]" "line=the ninth"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=09 commits=[\"${sha:0:8}\"] note=the ninth
already logged done role=builder session=b0000009
nothing to launch: 02 running in session c0000001; 03 running in session c0000002; 04 blocked on 02, 03"
  assert_equal "$(bg_calls | wc -l)" 2
}

# Integration: a ticket builder's DONE <NN> from its ticket worktree lands as a fast-forward of the
# task branch in the task worktree, under T7's lock.

# integrate_ready [<NN-slug> <lines>...]: T7 at cap 2 with 02 and 03 ready and 04 blocked on both,
# then --fill having launched 02 (c0000001, slots/proj/2) and 03 (c0000002, slots/proj/3).
integrate_ready() {
  fill_ready 2
  ticket 02-second "Blocked by: 01" "Touches: two.txt"
  ticket 03-third "Blocked by: 01" "Touches: three.txt"
  ticket 04-fourth "Blocked by: 02, 03" "Touches: four.txt"
  run_bin -0 team-next T7 --fill
}

# built <NN> <file>: ticket NN's work in its worktree, <file> committed, its ticket's box ticked
# and its build note written; prints its head.
built() {
  local tw
  tw=$(ticket_wt "$1")
  echo "$1" >"$tw/$2"
  git -C "${tw:?}" add "$2"
  git -C "${tw:?}" commit -q -m "feat: ticket $1"
  sed -i 's/- \[ \] it works/- [x] it works/' "$tw/.scratch/task/tickets/$1"-*.md
  mkdir -p "$tw/.scratch/task/build-notes"
  echo "note $1" >"$tw/.scratch/task/build-notes/$1.md"
  git -C "${tw:?}" rev-parse HEAD
}

# tip_merged <NN>: ticket NN's builder merges the task branch's tip; prints the merged head.
tip_merged() {
  local tw
  tw=$(ticket_wt "$1")
  git -C "${tw:?}" merge -q --no-edit feat/T7-toil
  git -C "${tw:?}" rev-parse HEAD
}

# The refs of proj's repository, which a refusal leaves as they were.
refs() {
  git -C "${primary:?}" for-each-ref --format='%(refname) %(objectname)'
}

@test "a ticket builder's DONE fast-forwards the task branch, copies back its ticket and notes, logs head, returns the worktree and fills" {
  local old head tw count
  integrate_ready
  old=$(git -C "${wt:?}" rev-parse HEAD) tw=$(ticket_wt 02)
  head=$(built 02 two.txt)
  echo "more" >"$tw/.scratch/task/build-notes/02-more.md"
  echo "not 02's" >"$tw/.scratch/task/build-notes/03.md"
  sends builder:02 ticket-done ticket=02 commits="[\"${head:0:8}\"]" "line=the second"
  # teamd logged the report's ticket-done, with no head; the integration logs it again with its
  # head.
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "integrated ticket 02: feat/T7-toil ${old:0:8}..${head:0:8} in $wt
copied back $wt/.scratch/task/tickets/02-second.md
copied back $wt/.scratch/task/build-notes/02.md
copied back $wt/.scratch/task/build-notes/02-more.md
logged ticket-done ticket=02 commits=[\"${head:0:8}\"] note=the second head=$head
already logged done role=builder session=c0000001
returned $tw for ticket 02
nothing to launch: 03 running in session c0000002; 04 blocked on 03"
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$head"
  grep -qF -- '- [x] it works' "$wt/.scratch/task/tickets/02-second.md"
  assert_equal "$(cat "$wt/.scratch/task/build-notes/02.md")" "note 02"
  [[ ! -e $wt/.scratch/task/build-notes/03.md ]]
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "ticket-done" or .event == "worktree-returned")
    | del(.worktree)')" \
    "{\"task\":\"T7\",\"event\":\"ticket-done\",\"ticket\":\"02\",\"commits\":[\"${head:0:8}\"],\"note\":\"the second\",\"head\":\"$head\"}
{\"task\":\"T7\",\"event\":\"worktree-returned\",\"project\":\"proj\",\"branch\":\"feat/T7-toil--02\",\"ticket\":\"02\"}"
  # The worktree is gone with its branch, which the task branch holds, and the archive kept.
  [[ ! -d $tw ]]
  [[ -z $(git -C "${primary:?}" branch --list 'feat/T7-toil--02') ]]
  assert_contains "$stderr" "deleted feat/T7-toil--02"
  [[ -f $TEAM_HOME/tasks/T7/scratch--02/build-notes/02.md ]]
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "rm")')" '["rm","c0000001"]'
  assert_equal "$(bg_calls | wc -l)" 2
  run_bin -0 team-log --check
}

@test "a ticket's picture, which the archive leaves out, is copied back into the task worktree" {
  local head tw rel=.scratch/task/negative-controls/green/diff.png src dst path provider=gmail.com
  integrate_ready
  tw=$(ticket_wt 02)
  head=$(built 02 two.txt)
  src=$tw/.scratch/task dst=$wt/.scratch/task
  mkdir -p "$tw/${rel%/*}" "$src/work/odd"$'\n' "$BATS_TEST_TMPDIR/had"
  printf '\x89PNG\r\n\x1a\n' >"$tw/$rel"
  cp "$tw/$rel" "$BATS_TEST_TMPDIR/diff.png"
  # A file the archive leaves out for its size, one that may hold a secret, one with an address, one
  # in no folder, and one in a folder whose name ends in a line break.
  head -c 1100000 /dev/zero >"$src/work/big.bin"
  echo "TOKEN=1" >"$src/work/.env"
  printf 'from someone@%s\n' "$provider" >"$src/work/contact.md"
  printf '\x89PNG\r\n\x1a\ntop' >"$src/top.png"
  printf '\x89PNG\r\n\x1a\nodd' >"$src/work/odd"$'\n'/a.png
  for path in work/big.bin work/.env work/contact.md top.png work/odd$'\n'/a.png; do
    (cd "$src" && cp --parents "$path" "$BATS_TEST_TMPDIR/had")
  done
  sends builder:02 ticket-done ticket=02 commits="[\"$head\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "returned $tw for ticket 02"
  cmp "$wt/$rel" "$BATS_TEST_TMPDIR/diff.png"
  assert_contains "$output" "copied back $wt/$rel"
  for path in work/big.bin work/.env work/contact.md top.png work/odd$'\n'/a.png; do
    assert_contains "$output" "copied back $dst/$path"
    cmp "$dst/$path" "$BATS_TEST_TMPDIR/had/$path"
  done
  # The archive takes no image, so nothing of it is in the team home.
  [[ -z $(find "$TEAM_HOME" -name '*.png') ]]
  # A later ticket's file of the same name goes beside the first's.
  head=$(built 03 three.txt)
  head=$(tip_merged 03)
  tw=$(ticket_wt 03)
  mkdir -p "$tw/${rel%/*}"
  printf '\x89PNG\r\n\x1a\nthree' >"$tw/$rel"
  sends builder:03 ticket-done ticket=03 commits="[\"$head\"]" "line=three"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  cmp "$wt/$rel" "$BATS_TEST_TMPDIR/diff.png"
  cmp "$wt/${rel%/*}/ticket-03/diff.png" <(printf '\x89PNG\r\n\x1a\nthree')
}

@test "heavy files and links the archive leaves out stay behind, each named, and no link is followed" {
  local head tw src dst i path
  integrate_ready
  tw=$(ticket_wt 02)
  head=$(built 02 two.txt)
  src=$tw/.scratch/task dst=$wt/.scratch/task
  mkdir -p "$src/work/node_modules/pkg" "$src/work/profile"
  echo code >"$src/work/node_modules/pkg/index.js"
  for i in {1..201}; do : >"$src/work/profile/$i"; done
  echo frames >"$src/work/walk.webm"
  echo map >"$src/work/app.js.map"
  echo zip >"$src/work/trace.zip"
  echo outside >"$BATS_TEST_TMPDIR/outside"
  ln -s "$BATS_TEST_TMPDIR/outside" "$src/work/link"
  ln -s "$BATS_TEST_TMPDIR/outside" "$src/build-notes/02-outside"
  sends builder:02 ticket-done ticket=02 commits="[\"$head\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "left behind $src/work/node_modules: dependencies
left behind $src/work/profile: over 200 files, but for its pictures
left behind $src/build-notes/02-outside: link
left behind $src/work/link: link
left behind $src/work/walk.webm: video
left behind $src/work/trace.zip: Playwright output
left behind $src/work/app.js.map: build output"
  for path in work/node_modules work/profile work/link work/walk.webm work/app.js.map work/trace.zip build-notes/02-outside; do
    [[ ! -e $dst/$path && ! -L $dst/$path ]]
  done
}

@test "a folder left out for its many files, or as a UI capture, gives its pictures alone" {
  local head tw src dst i path
  integrate_ready
  tw=$(ticket_wt 02)
  head=$(built 02 two.txt)
  src=$tw/.scratch/task dst=$wt/.scratch/task
  mkdir -p "$src/work/shots/more" "$src/work/shots/node_modules" "$src/ui/capture-1"
  for i in {1..201}; do
    : >"$src/work/shots/$i.png"
    : >"$src/work/shots/more/$i"
  done
  : >"$src/work/shots/more/deep.png"
  : >"$src/work/shots/node_modules/logo.png"
  : >"$src/ui/capture-1/page.png"
  echo page >"$src/ui/capture-1/page.html"
  sends builder:02 ticket-done ticket=02 commits="[\"$head\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "left behind $src/ui: UI capture, but for its pictures"
  assert_contains "$output" "left behind $src/work/shots: over 200 files, but for its pictures"
  assert_contains "$output" "copied back $dst/work/shots/more/deep.png"
  for path in work/shots/1.png work/shots/201.png work/shots/more/deep.png ui/capture-1/page.png; do
    [[ -f $dst/$path ]]
  done
  for path in work/shots/more/1 work/shots/node_modules ui/capture-1/page.html; do
    [[ ! -e $dst/$path ]]
  done
}

@test "a file the task worktree holds with other bytes stays, the ticket's goes beside it, and no link there is written through" {
  local head tw src dst path
  integrate_ready
  tw=$(ticket_wt 02)
  head=$(built 02 two.txt)
  src=$tw/.scratch/task dst=$wt/.scratch/task
  mkdir -p "$src/work/shots" "$src/linked" "$dst/work/shots/ticket-02" "$BATS_TEST_TMPDIR/outside"
  for path in work/shots/a.png work/shots/b.png linked/c.png; do
    printf '\x89PNG\r\n\x1a\nticket %s' "$path" >"$src/$path"
  done
  # a.png is taken, and b.png under its own name and under the ticket's folder.
  for path in work/shots/a.png work/shots/b.png work/shots/ticket-02/b.png; do
    echo "task $path" >"$dst/$path"
  done
  ln -s "$BATS_TEST_TMPDIR/outside" "$dst/linked"
  # A plain file stands where a folder is needed.
  mkdir "$src/filed"
  cp "$src/linked/c.png" "$src/filed/d.png"
  echo task >"$dst/filed"
  # A secret by the whole path under the task directory, which no path beside it ends like.
  mkdir -p "$TEAM_HOME/machine"
  echo '{"secrets": [{"id": "discord-access-json", "target": ".claude/channels/discord/access.json"}]}' \
    >"$TEAM_HOME/machine/secrets.json"
  echo '{"a":1}' >"$src/access.json"
  echo '{}' >"$dst/access.json"
  sends builder:02 ticket-done ticket=02 commits="[\"$head\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "left behind $src/linked/c.png: $dst/linked is not a directory
copied back $dst/work/shots/ticket-02/a.png, keeping $dst/work/shots/a.png as it was
copied back $dst/work/shots/ticket-02-2/b.png, keeping $dst/work/shots/b.png as it was"
  local copied=$output
  assert_contains "$output" "left behind $src/filed/d.png: $dst/filed is not a directory"
  [[ $(<"$dst/filed") == task ]]
  for path in work/shots/a.png work/shots/b.png work/shots/ticket-02/b.png; do
    [[ $(<"$dst/$path") == "task $path" ]]
  done
  cmp "$dst/work/shots/ticket-02/a.png" <(printf '\x89PNG\r\n\x1a\nticket %s' work/shots/a.png)
  cmp "$dst/work/shots/ticket-02-2/b.png" <(printf '\x89PNG\r\n\x1a\nticket %s' work/shots/b.png)
  [[ -z $(find "$BATS_TEST_TMPDIR/outside" -mindepth 1) ]]
  # The next checkpoint mirrors the task directory into the team home.
  run_bin -0 team-checkpoint --force
  [[ -f $TEAM_HOME/tasks/T7/scratch/build-notes/02.md ]]
  run -1 grep -rlF '{"a":1}' "$TEAM_HOME/tasks/T7/scratch"
  assert_contains "$copied" "left behind $src/access.json: may hold a secret"
}

@test "a run again after a copy was cut short keeps no broken file and copies nothing twice" {
  local head tw src dst
  integrate_ready
  # A project that ignores the task directory alone.
  echo ".scratch/task/" >"$wt/.gitignore"
  git -C "${wt:?}" commit -q -m "chore: ignore the task directory alone" .gitignore
  tw=$(ticket_wt 02)
  built 02 two.txt
  head=$(tip_merged 02)
  src=$tw/.scratch/task/work dst=$wt/.scratch/task/work
  mkdir -p "$src" "$dst"
  printf '\x89PNG\r\n\x1a\nticket' >"$src/a.png"
  cp "$src/a.png" "$src/b.png"
  cp "$src/a.png" "$src/z.png"
  echo task >"$dst/a.png"
  sends builder:02 ticket-done ticket=02 commits="[\"$head\"]" "line=two"
  REAL_CP=$(type -P cp)
  export REAL_CP
  stub_command cp
  # The disk fills on z.png, which is left a byte short.
  stub_script cp <<'SH'
"$REAL_CP" "$@" || exit
from=${@: -2:1} into=${!#}
[[ $from == */z.png ]] || exit 0
[[ -d $into ]] && into=$into/z.png
truncate -s -1 "$into"
exit 1
SH
  run_bin -1 team-next T7 --report "$id"
  [[ -f $dst/ticket-02/a.png && -f $dst/b.png && -d $tw ]]
  assert_equal "$(ls -A "$wt/.scratch")" task
  # A kill, which runs no cleanup, as the copy is cut.
  sed -i 's/^exit 1$/kill -9 "$PPID"/' "$STUB_FIXTURES/cp.sh"
  run_bin -137 team-next T7 --report "$id"
  [[ -z $(git -C "${wt:?}" status --porcelain) && ! -e $dst/z.png ]]
  rm "$BATS_TEST_TMPDIR/stubs/cp"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "copied back $dst/z.png"
  [[ $output != *"copied back $dst/b.png"* && $output != *"copied back $dst/ticket-02/"* ]]
  [[ $(<"$dst/a.png") == task && ! -e $dst/ticket-02-2 ]]
  cmp "$dst/z.png" <(printf '\x89PNG\r\n\x1a\nticket')
  assert_equal "$(cd "$dst" && find . -type f | sort)" "./a.png
./b.png
./ticket-02/a.png
./z.png"
}

@test "a DONE whose base moved, whose last sha is not its HEAD, or from a dirty worktree prints the line to send, changing nothing" {
  local h2 h3 tip merged tw before
  integrate_ready
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  h3=$(built 03 three.txt) tw=$(ticket_wt 03) tip=$(git -C "${wt:?}" rev-parse HEAD)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  before=$(state)$'\n'$(refs)

  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "send to T7-builder-03 (c0000002): T7 the task branch moved: merge feat/T7-toil at ${tip:0:8} into your branch, run your checks again on the merged head and report ticket-done 03 again with that head last in its commits"
  assert_equal "$(state)"$'\n'"$(refs)" "$before"

  merged=$(tip_merged 03)
  sends builder:03 ticket-done ticket=03 commits="[\"${h3:0:8}\"]" "line=three"
  before=$(state)$'\n'$(refs)
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "send to T7-builder-03 (c0000002): T7 your ticket-done 03 must list the head you tested last, the HEAD of your worktree, ${merged:0:8}; run your checks on it and report ticket-done 03 again"
  assert_equal "$(state)"$'\n'"$(refs)" "$before"
  sends builder:03 ticket-done ticket=03 commits="[\"abcdef1\",\"$merged\"]" "line=three"
  refused "abcdef1 is not a commit the HEAD of $tw holds, so ticket 03 is not handed off" T7 --report "$id"

  echo "edited" >"$tw/three.txt"
  echo "stray" >"$tw/stray.txt"
  sends builder:03 ticket-done ticket=03 commits="[\"$merged\"]" "line=three"
  before=$(state)$'\n'$(refs)
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "send to T7-builder-03 (c0000002): T7 your worktree has uncommitted changes (three.txt, stray.txt): commit or remove them, run your checks again and report ticket-done 03 again with your head last in its commits"
  assert_equal "$(state)"$'\n'"$(refs)" "$before"

  # Clean, merged and listed last, it lands, and the fill launches 04 in the slot 02 gave back.
  git -C "${tw:?}" checkout -q -- three.txt
  rm "$tw/stray.txt"
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\",\"$merged\"]" "line=three"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(head -n 1 <<<"$output")" "integrated ticket 03: feat/T7-toil ${h2:0:8}..${merged:0:8} in $wt"
  assert_equal "$(tail -n 3 <<<"$output")" "worktree $HOME/slots/proj/2 for ticket 04
brief $TEAM_HOME/tasks/T7/brief-build-04.md
launched T7-builder-04 c0000003"
  # The task branch's history holds each ticket's commit and the builder's merge of the tip.
  assert_equal "$(git -C "${wt:?}" log --format=%s "${tip}..HEAD")" "Merge branch 'feat/T7-toil' into feat/T7-toil--03
feat: ticket 03"
  run_bin -0 team-log --check
}

@test "a DONE refused before the lock's work: the ticket worktree off its branch, the task worktree moved or edited, another ticket's sender" {
  local h2 tw2 before two
  integrate_ready
  h2=$(built 02 two.txt) tw2=$(ticket_wt 02)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  two=$id
  before=$(refs)

  git -C "${tw2:?}" checkout -q -b side
  refused "ticket 02's worktree $tw2 is on side, not its ticket branch feat/T7-toil--02, so nothing is integrated" \
    T7 --report "$two"
  git -C "${tw2:?}" checkout -q feat/T7-toil--02
  git -C "${tw2:?}" branch -q -D side

  echo "edited" >>"$wt/one.txt"
  refused "the task worktree $wt has changes to one.txt, so nothing fast-forwards it" T7 --report "$two"
  git -C "${wt:?}" checkout -q -- one.txt
  git -C "${wt:?}" checkout -q -b elsewhere
  refused "the task worktree $wt is on elsewhere, so nothing fast-forwards it" T7 --report "$two"
  git -C "${wt:?}" checkout -q feat/T7-toil
  git -C "${wt:?}" branch -q -D elsewhere

  sends builder:03 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  refused "T7-builder-03 (c0000002) is ticket 03's builder, so its ticket-done 02 is not integrated" T7 --report "$id"
  assert_equal "$(refs)" "$before"

  # Ticket 02's open worktree, by the ledger, one added on another machine since: its builder's
  # report, still in $tw2, is refused naming that one.
  event worktree-returned "$(jq -cn --arg wt "$tw2" '{project: "proj", worktree: $wt, ticket: "02"}')"
  event worktree-added "$(jq -c --arg wt "$HOME/slots/proj/9" 'select(.event == "worktree-added" and .ticket == "02")
    | del(.ts, .task, .event, .v, .writer, .prev) | .worktree = $wt' "$TEAM_HOME/ledger.jsonl" | tail -n 1)"
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  refused "ticket 02's worktree $HOME/slots/proj/9 is not on this machine, so nothing is integrated" T7 --report "$id"
  assert_equal "$(refs)" "$before"
}

@test "a rerun after the fast-forward finishes the integration; a builder still busy keeps its worktree until a later run returns it" {
  local h2 tw count
  integrate_ready
  h2=$(built 02 two.txt) tw=$(ticket_wt 02)
  # A run that ended after its fast-forward.
  git -C "${wt:?}" merge -q --ff-only "$h2"
  jq -cn '[{id: "c0000001", sessionId: "c0000001-0000", name: "T7-builder-02", kind: "background", status: "busy", state: "working"},
    {id: "c0000002", sessionId: "c0000002-0000", name: "T7-builder-03", kind: "background", status: "idle", state: "blocked"}]' \
    >"$STUB_FIXTURES/agents"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  TEAM_CLOSE_IDLE_SECONDS=0 run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already integrated ticket 02: feat/T7-toil is at ${h2:0:8} in $wt
copied back $wt/.scratch/task/tickets/02-second.md
copied back $wt/.scratch/task/build-notes/02.md
logged ticket-done ticket=02 commits=[\"$h2\"] note=two head=$h2
already logged done role=builder session=c0000001
kept $tw: T7-builder-02 c0000001 is still busy; run this again once it is idle; the next team-next run of T7 returns it
nothing to launch: 03 running in session c0000002; 04 blocked on 03"
  [[ -d $tw ]]

  # Idle now: the same report again logs nothing twice and returns the worktree.
  jq -cn '[{id: "c0000001", sessionId: "c0000001-0000", name: "T7-builder-02", kind: "background", status: "idle", state: "blocked"},
    {id: "c0000002", sessionId: "c0000002-0000", name: "T7-builder-03", kind: "background", status: "idle", state: "blocked"}]' \
    >"$STUB_FIXTURES/agents"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=02 commits=[\"$h2\"] note=two
already logged done role=builder session=c0000001
returned $tw for ticket 02
nothing to launch: 03 running in session c0000002; 04 blocked on 03"
  assert_equal "$(logged_from $((count + 1)) | jq -r '[.event, .head // empty] | join(" ")')" "ticket-done
done
ticket-done $h2
worktree-returned"
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "stop")')" '["stop","c0000001"]'
}

@test "the deliverer is launched after the phase's last integration, once, and a rerun says it is already handed off" {
  local h2 h3
  fill_ready 2
  ticket 02-second "Blocked by: 01" "Touches: two.txt"
  ticket 03-third "Blocked by: 01" "Touches: three.txt"
  rm "$wt/.scratch/task/tickets/04-fourth.md"
  run_bin -0 team-next T7 --fill
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "nothing to launch: 03 running in session c0000002"
  built 03 three.txt >/dev/null
  h3=$(tip_merged 03)
  # 03's builder is still busy, so its worktree is kept.
  jq -cn '[{id: "c0000002", sessionId: "c0000002-0000", name: "T7-builder-03", kind: "background", status: "busy", state: "working"}]' \
    >"$STUB_FIXTURES/agents"
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  TEAM_CLOSE_IDLE_SECONDS=0 run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 3 <<<"$output")" "kept $HOME/slots/proj/3: T7-builder-03 c0000002 is still busy; run this again once it is idle; the next team-next run of T7 returns it
brief $TEAM_HOME/tasks/T7/brief-deliver.md
launched T7-builder c0000003"
  assert_equal "$(jq -c 'select(.event == "launch" and .session == "c0000003") | {brief, ticket, worktree}' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg wt "$wt" '{brief: "brief-deliver", ticket: null, worktree: $wt}')"

  TEAM_CLOSE_IDLE_SECONDS=0 run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(head -n 2 <<<"$output")" "already logged ticket-done ticket=03 commits=[\"$h3\"] note=three
already logged done role=builder session=c0000002"
  [[ $(tail -n 1 <<<"$output") =~ ^"already handed off: T7-builder c0000003 was launched at "[0-9T:-]+Z" on brief-deliver"$ ]]

  # Idle now: the rerun returns the worktree, and the report is still the ledger's to show, a
  # worktree holding none of it; an id no report logged is refused.
  jq -cn '[{id: "c0000002", sessionId: "c0000002-0000", name: "T7-builder-03", kind: "background", status: "idle", state: "blocked"}]' \
    >"$STUB_FIXTURES/agents"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "returned $HOME/slots/proj/3 for ticket 03"
  [[ ! -e $HOME/slots/proj/3 ]]
  run_bin -0 team report show T7 "$id" --json
  assert_equal "$(jq -r .kind <<<"$output")" ticket-done
  run_bin -1 --separate-stderr team-next T7 --report 20261101T000000Z-000000
  assert_equal "$stderr" "no report 20261101T000000Z-000000 is logged in T7: teamd logs a report before its notice names it, and a refused report logs nothing"
  assert_equal "$(bg_calls | wc -l)" 3
  run_bin -0 team-log --check
}

@test "a rerun after the fast-forward finishes the integration though another ticket landed on top since" {
  local h2 h3 tw2 count
  integrate_ready
  h2=$(built 02 two.txt) tw2=$(ticket_wt 02)
  # A run that ended after its fast-forward, then ticket 03 landing on top of it.
  git -C "${wt:?}" merge -q --ff-only "$h2"
  built 03 three.txt >/dev/null
  h3=$(tip_merged 03)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 team-next T7 --report "$id"
  assert_contains "$output" "integrated ticket 03: feat/T7-toil ${h2:0:8}..${h3:0:8} in $wt"
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(sed -n 1,5p <<<"$output")" "already integrated ticket 02: feat/T7-toil at ${h3:0:8} holds ${h2:0:8} in $wt
copied back $wt/.scratch/task/tickets/02-second.md
copied back $wt/.scratch/task/build-notes/02.md
logged ticket-done ticket=02 commits=[\"$h2\"] note=two head=$h2
already logged done role=builder session=c0000001"
  assert_contains "$output" "returned $tw2 for ticket 02"
  assert_contains "$output" "launched T7-builder-04 "
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$h3"
  assert_equal "$(tail -n +$((count + 1)) "$TEAM_HOME/ledger.jsonl" | jq -r 'select(.event == "ticket-done") | .head')" "$h2"
}

@test "a DONE whose ticket worktree was returned is refused naming the ticket's worktree, not the task's" {
  local h2 tw2
  integrate_ready
  h2=$(built 02 two.txt) tw2=$(ticket_wt 02)
  event worktree-returned "$(jq -cn --arg wt "$tw2" '{project: "proj", worktree: $wt, ticket: "02"}')"
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  refused "T7 has no open worktree of ticket 02, so nothing is integrated" T7 --report "$id"
}

@test "an integration finding the task's lock held past its wait is exit 75 with nothing changed, and a malformed wait exit 2" {
  local h2 lock before pid
  integrate_ready
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  lock=$HOME/.local/state/agent-team/integrate/T7.lock
  mkdir -p "${lock%/*}"
  # The holder keeps the lock until the test releases it, at most 60 seconds, so a slow start of
  # team-next under load still finds it held.
  flock "$lock" -c "touch '$BATS_TEST_TMPDIR/held'
    for _ in \$(seq 600); do [[ -e '$BATS_TEST_TMPDIR/release' ]] && break; sleep 0.1; done" 3>&- &
  pid=$!
  wait_for_condition 30 "the lock holder to touch $BATS_TEST_TMPDIR/held" test -e "$BATS_TEST_TMPDIR/held"
  before=$(state)$'\n'$(refs)
  TEAM_NEXT_LOCK_SECONDS=0 run_bin -75 --separate-stderr team-next T7 --report "$id"
  touch "$BATS_TEST_TMPDIR/release"
  wait "$pid"
  assert_equal "$(tail -n 1 <<<"$stderr")" "team-next: another team-next is integrating a ticket of T7 ($lock); run this again"
  assert_equal "$(state)"$'\n'"$(refs)" "$before"
  TEAM_NEXT_LOCK_SECONDS=soon run_bin -2 team-next T7 --report "$id"
  assert_contains "$output" "TEAM_NEXT_LOCK_SECONDS takes a whole number of seconds, got 'soon'"
}

@test "two integrations of one report wait on the lock while it is held, then take it in turn, the second reading the first's ticket-done" {
  local h2 lock before holder first second
  integrate_ready
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  lock=$HOME/.local/state/agent-team/integrate/T7.lock
  mkdir -p "${lock%/*}"
  # Held until the marker goes.
  touch "$BATS_TEST_TMPDIR/hold"
  flock "$lock" -c "touch '$BATS_TEST_TMPDIR/held'; while [[ -e '$BATS_TEST_TMPDIR/hold' ]]; do sleep 0.1; done" 3>&- &
  holder=$!
  wait_for_condition 30 "the lock holder to touch $BATS_TEST_TMPDIR/held" test -e "$BATS_TEST_TMPDIR/held"
  before=$(state)$'\n'$(refs)
  "$REPO_ROOT/bin/team-next" T7 --report "$id" >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  first=$!
  "$REPO_ROOT/bin/team-next" T7 --report "$id" >"$BATS_TEST_TMPDIR/second" 2>&1 3>&- &
  second=$!
  # Both wait while it is held: nothing integrated, nothing logged, both still running.
  sleep 2
  assert_equal "$(state)"$'\n'"$(refs)" "$before"
  kill -0 "$first"
  kill -0 "$second"
  rm "$BATS_TEST_TMPDIR/hold"
  wait "$holder"
  wait "$first"
  wait "$second"
  # One integrated it; the other, taking the lock after, read its ticket-done and logged nothing
  # twice:
  # the ledger holds teamd's ticket-done of the report, with no head, and the one with its head.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first" "$BATS_TEST_TMPDIR/second" | grep -c '^integrated ticket 02: ')" 1
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first" "$BATS_TEST_TMPDIR/second" | grep -c '^already logged ticket-done ')" 1
  assert_equal "$(jq -c 'select(.event == "ticket-done" and .ticket == "02") | .head' "$TEAM_HOME/ledger.jsonl")" "null
\"$h2\""
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$h2"
}

@test "every run of team-next returns each open ticket worktree whose ticket is done before its hand-off" {
  local tw2 tw3
  integrate_ready
  tw2=$(ticket_wt 02) tw3=$(ticket_wt 03)
  event ticket-done '{ticket: "03", commits: ["0123456"], head: "0123456"}'
  sends builder:02 question "text=which file?"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" "returned $tw3 for ticket 03
no hand-off for QUESTION: answer it from the plan and spec and log your answer with team-log T7 ruling on=question ref=$id level=<trivial|minor|major> what=<your answer> why=<why> cost=<what it costs if wrong>, or ask Daniel with team ask T7 <id> --file <question> --from <role>"
  [[ ! -d $tw3 ]]
  # A fill returns a done ticket's worktree before it launches into the slot it frees.
  event ticket-done '{ticket: "02", commits: ["0123456"], head: "0123456"}'
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$output" "returned $tw2 for ticket 02
worktree $tw2 for ticket 04
brief $TEAM_HOME/tasks/T7/brief-build-04.md
launched T7-builder-04 c0000003"
  # Nothing open is done now, so a run returns nothing.
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$output" "nothing to launch: 04 running in session c0000003"
}

# Phases: a later phase's ticket reported while an earlier phase holds the task branch stays built,
# off the branch, until that phase has merged; then --fill asks its builder to bring it on.

# two_phases: T7 at cap 2 in phase 2, whose tickets 02 and 03 --fill launched (c0000001,
# slots/proj/2; c0000002, slots/proj/3) and 04, blocked on both, while phase 1 (ticket 01) has its
# PR up at the task branch's tip (held_tip) and has not merged.
two_phases() {
  fill_ready 1,2
  ticket 02-second "Blocked by: 01" "Phase: 2" "Touches: two.txt"
  ticket 03-third "Blocked by: 01" "Phase: 2" "Touches: three.txt"
  ticket 04-fourth "Blocked by: 02, 03" "Phase: 2" "Touches: four.txt"
  launched b0000005 brief-deliver-p1
  held_tip=$(git -C "${wt:?}" rev-parse HEAD)
  event pr "$(jq -cn --arg url "$url" --arg h "$held_tip" '{url: $url, head: $h}')"
  run_bin -0 team-next T7 --fill
}

# merge_phase_one: phase 1's PR merged into origin's main with a merge commit (merge_tip), phase 2
# left to build.
merge_phase_one() {
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #9 from owner/feat/T7-toil" "$held_tip"
  git -C "${primary:?}" push -q origin main
  merge_tip=$(git -C "${primary:?}" rev-parse HEAD)
  event merged "$(jq -cn --arg url "$url" --arg m "$merge_tip" --arg h "$held_tip" \
    '{pr: 9, url: $url, merge: $m, head: $h, by: "team-merge", project: "proj", phases_left: [2]}')"
}

# ask_line <NN> <session> <tip>: the line --fill sends a built ticket's builder.
ask_line() {
  echo "send to T7-builder-$1 ($2): T7 your ticket $1 is not on the task branch: merge feat/T7-toil at ${3:0:8} into your branch, run your checks again on the merged head and report ticket-done $1 again with that head last in its commits"
}

@test "a later phase's ticket stays off the task branch while an earlier phase holds it, and --fill brings it on once that phase merged, before it launches more" {
  local tw2 tw3 h2 h3 m2 m3 held
  two_phases
  tw2=$(ticket_wt 02) tw3=$(ticket_wt 03)
  held="phase 1 has not merged in proj, and holds the branch until it does; once it has merged, team-next T7 --fill asks for"
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged ticket-done ticket=02 commits=[\"$h2\"] note=two
already logged done role=builder session=c0000001
ticket 02 is built and not on feat/T7-toil: $held it
nothing to launch: 02 built, not on the task branch; 03 running in session c0000002; 04 blocked on 02, 03"
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$held_tip"
  [[ -d $tw2 ]]
  run_bin -0 --separate-stderr team-tickets T7
  assert_contains "$output" "02 built   second: not on the task branch"

  # 03's report, which teamd logs, not handed on: built too, its worktree kept, and nothing asked
  # while phase 1 holds the branch.
  h3=$(built 03 three.txt)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$output" "tickets 02, 03 are built and not on feat/T7-toil: $held them
nothing to launch: 02 built, not on the task branch; 03 built, not on the task branch; 04 blocked on 02, 03"
  [[ -d $tw3 ]]

  # Phase 1 merged, and a ticket added since is ready: the task branch takes the base, the first
  # built ticket's builder is asked, and nothing is launched on a branch without them.
  merge_phase_one
  ticket 05-fifth "Blocked by: None" "Phase: 2" "Touches: five.txt"
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$output" "brought phase 2's task branch to origin/main: feat/T7-toil ${held_tip:0:8}..${merge_tip:0:8} in $wt
$(ask_line 02 c0000001 "$merge_tip")
tickets 02, 03 are built and not on feat/T7-toil, so no ticket of phase 2 is launched in proj until each is: 02 is asked now, the rest in turn"
  assert_equal "$(bg_calls | wc -l)" 2

  m2=$(tip_merged 02)
  sends builder:02 ticket-done ticket=02 commits="[\"$m2\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "integrated ticket 02: feat/T7-toil ${merge_tip:0:8}..${m2:0:8} in $wt
copied back $wt/.scratch/task/tickets/02-second.md
copied back $wt/.scratch/task/build-notes/02.md
logged ticket-done ticket=02 commits=[\"$m2\"] note=two head=$m2
already logged done role=builder session=c0000001
returned $tw2 for ticket 02
$(ask_line 03 c0000002 "$m2")
ticket 03 is built and not on feat/T7-toil, so no ticket of phase 2 is launched in proj until it is"

  m3=$(tip_merged 03)
  sends builder:03 ticket-done ticket=03 commits="[\"$m3\"]" "line=three"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "integrated ticket 03: feat/T7-toil ${m2:0:8}..${m3:0:8} in $wt"
  assert_equal "$(grep '^launched' <<<"$output")" "launched T7-builder-04 c0000003
launched T7-builder-05 c0000004"
  git -C "$(ticket_wt 04)" merge-base --is-ancestor "$m3" HEAD
  git -C "${wt:?}" merge-base --is-ancestor "$h2" HEAD
  git -C "${wt:?}" merge-base --is-ancestor "$h3" HEAD
  check_passes_unchained
}

@test "a ticket built after its phase's merge does not count as merged, though that merge holds its commit" {
  local h2
  two_phases
  h2=$(built 02 two.txt)
  merge_phase_one
  # 05, of phase 1, is logged done in its own worktree, so it is not on the task branch.
  ticket 05-fifth "Blocked by: 01" "Phase: 1"
  event merged "$(jq -cn --arg url "$url" --arg h "$held_tip" \
    '{pr: 9, url: $url, merge: "m1", head: $h, by: "team-merge", project: "proj", phases_left: [1, 2]}')"
  event worktree-added "$(jq -cn --arg wt "$HOME/slots/proj/4" \
    '{project: "proj", worktree: $wt, branch: "feat/T7-toil--05", ticket: "05"}')"
  event ticket-done "$(jq -cn --arg c "$held_tip" '{ticket: "05", commits: [$c]}')"
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$held_tip"
  run_bin -0 --separate-stderr team-tickets T7
  assert_contains "$output" "02 built   second: not on the task branch"
}

@test "cap 1's --fill refused on a held task branch still says which built tickets wait, changing nothing" {
  local h2 h3 held
  two_phases
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  h3=$(built 03 three.txt)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 team-next T7 --report "$id"
  # The cap lowered to 1, a ready ticket's builder would go into the held task worktree.
  event plan-approved '{by: "Daniel", parallel: "1"}'
  ticket 05-fifth "Blocked by: None" "Phase: 2"
  held="phase 1 has not merged in proj, and holds the branch until it does"
  refused "tickets 02, 03 are built and not on feat/T7-toil: $held; once it has merged, team-next T7 --fill asks for them
team-next: phase 2 waits: $held; the task worktree $wt is on that branch, so no ticket of phase 2 is launched there: once it has merged, run team-next T7 --fill again" \
    T7 --fill
}

@test "the last DONE of a held phase launches no deliverer, a rerun of it integrates nothing, and the same report integrates once the branch is free" {
  local h2 h3 two
  two_phases
  rm "$wt/.scratch/task/tickets/04-fourth.md"
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  two=$id
  run_bin -0 team-next T7 --report "$id"
  h3=$(built 03 three.txt)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 team-next T7 --report "$id"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(head -n 2 <<<"$output")" "already logged ticket-done ticket=03 commits=[\"$h3\"] note=three
already logged done role=builder session=c0000002"
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$held_tip"
  assert_equal "$(bg_calls | wc -l)" 2
  # The phase is unfinished, so phase 1's merge names it.
  run_bin -0 --separate-stderr team-tickets T7 --json
  assert_equal "$(jq -c 'map(select(.state != "done") | .phase) | unique' <<<"$output")" "[2]"

  # Merged without a base move (the branch holds the tickets' base already): 02's tested head fast
  # forwards as it is.
  event merged "$(jq -cn --arg url "$url" --arg h "$held_tip" \
    '{pr: 9, url: $url, merge: "m1", head: $h, by: "team-merge", project: "proj", phases_left: [2]}')"
  run_bin -0 --separate-stderr team-next T7 --report "$two"
  assert_equal "$(head -n 1 <<<"$output")" "integrated ticket 02: feat/T7-toil ${held_tip:0:8}..${h2:0:8} in $wt"
  assert_contains "$output" "logged ticket-done ticket=02 commits=[\"$h2\"] note=two head=$h2"
  assert_contains "$output" "$(ask_line 03 c0000002 "$h2")"
}

@test "a later phase's ticket stays built while an earlier phase's own PR is still open after the merge that left only the later one" {
  local h3
  fill_ready 2
  ticket 02-second "Blocked by: 01" "Phase: 2" "Touches: two.txt"
  ticket 03-third "Blocked by: 02" "Phase: 3" "Touches: three.txt"
  rm "$wt/.scratch/task/tickets/04-fourth.md"
  # Phase 2 was built beside phase 1, whose PR merged once 02 was done; phase 2's PR is up.
  event ticket-done '{ticket: "02", commits: ["0123456"]}'
  event merged '{pr: 8, url: "https://github.com/owner/proj/pull/8", merge: "m1", head: "0123456", by: "team-merge", project: "proj", phases_left: [3]}'
  event pr "$(jq -cn --arg url "$url" --arg h "$(git -C "${wt:?}" rev-parse HEAD)" '{url: $url, head: $h}')"
  run_bin -0 team-next T7 --fill
  h3=$(built 03 three.txt)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "ticket 03 is built and not on feat/T7-toil: $url, an earlier PR of proj, is open and holds the branch until it merges; once it has merged, team-next T7 --fill asks for it"
}

@test "once the branch is free --fill asks a built ticket's builder, relaunching first one that was stowed, and names none gone that merely settled" {
  local h2 h3
  two_phases
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  h3=$(built 03 three.txt)
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -0 team-next T7 --report "$id"
  # Claude Code leaves a settled session out of its list, and a message wakes it.
  rm "$STUB_FIXTURES/launches-live" "$STUB_FIXTURES/agents"
  merge_phase_one
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$(sed -n 2p <<<"$output")" "$(ask_line 02 c0000001 "$merge_tip")"
  [[ $output != *"is gone"* ]]
  assert_equal "$(bg_calls | wc -l)" 2

  # Stowed since its launch, it is gone for certain: the first built ticket's builder resumes in its
  # ticket worktree, and the new session is asked.
  event stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], sessions: ["builder"], cause: "level"}'
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$output" "ticket 02's builder c0000001 was stowed at 2026-11-01T10:00:00Z: it resumes in $(ticket_wt 02)
brief $TEAM_HOME/tasks/T7/brief-resume-build-02.md
launched T7-builder-02 c0000003
$(ask_line 02 c0000003 "$merge_tip")
tickets 02, 03 are built and not on feat/T7-toil, so no ticket of phase 2 is launched in proj until each is: 02 is asked now, the rest in turn"
  assert_equal "$(bg_calls | wc -l)" 3
  check_passes_unchained
}


# built_free: T7 after two_phases with 02 built (its report handed on) and phase 1 merged, so the
# task branch is free and --fill is to ask 02's builder; 02's worktree is tw2.
built_free() {
  two_phases
  h2=$(built 02 two.txt)
  tw2=$(ticket_wt 02)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  merge_phase_one
}

@test "--fill names the command that brings back a built ticket's worktree gone from this machine, and launches nothing" {
  local h2 tw2
  built_free
  rm -rf "${tw2:?}"
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_contains "$output" "ticket 02's worktree $tw2 is not on this machine: run team-open --task T7 --resume proj --ticket 02, then team-next T7 --fill again"
  assert_contains "$output" "ticket 02 is built and not on feat/T7-toil, so no ticket of phase 2 is launched in proj until it is"
  [[ $output != *"send to T7-builder-02"* ]]
  assert_equal "$(bg_calls | wc -l)" 2
}

@test "--fill says a built ticket has no builder to ask, and names what to do, when the ledger holds no builder launch for it" {
  local h2 tw2
  built_free
  jq -c 'select(.event != "launch" or .role != "builder" or .ticket != "02")' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger"
  cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_contains "$output" "ticket 02 has no builder to ask: merge its branch into feat/T7-toil in $wt, then run team-close T7 --ticket 02"
  [[ $output != *"send to T7-builder-02"* ]]
  assert_equal "$(bg_calls | wc -l)" 2
}

@test "--fill refuses to ask a built ticket's builder to merge a task branch that is not in the task worktree" {
  local h2 tw2
  built_free
  git -C "${wt:?}" checkout -q --detach
  git -C "${wt:?}" branch -D -q feat/T7-toil
  run_bin -1 --separate-stderr team-next T7 --fill
  assert_contains "$stderr" "the task branch feat/T7-toil is not in $wt, so ticket 02's builder is not asked to merge it"
}

@test "a built ticket's DONE at cap 1 logs its events, then the fill's refusal ends it, exit 1, and a rerun ends the same" {
  local h2 h3 held
  two_phases
  h2=$(built 02 two.txt)
  sends builder:02 ticket-done ticket=02 commits="[\"$h2\"]" "line=two"
  run_bin -0 team-next T7 --report "$id"
  # The cap lowered to 1, and a ready ticket added: 03's builder was running, so 05 would go into
  # the held task worktree.
  event plan-approved '{by: "Daniel", parallel: "1"}'
  ticket 05-fifth "Blocked by: None" "Phase: 2"
  h3=$(built 03 three.txt)
  held="phase 1 has not merged in proj, and holds the branch until it does"
  sends builder:03 ticket-done ticket=03 commits="[\"$h3\"]" "line=three"
  run_bin -1 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "already logged ticket-done ticket=03 commits=[\"$h3\"] note=three"
  assert_contains "$output" "already logged done role=builder session=c0000002"
  assert_contains "$stderr" "team-next: phase 2 waits: $held; the task worktree $wt is on that branch, so no ticket of phase 2 is launched there: once it has merged, run team-next T7 --fill again"
  assert_equal "$(bg_calls | wc -l)" 2
  run_bin -1 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "already logged ticket-done ticket=03 commits=[\"$h3\"] note=three"
  assert_contains "$stderr" "phase 2 waits: $held"
  assert_equal "$(bg_calls | wc -l)" 2
}
