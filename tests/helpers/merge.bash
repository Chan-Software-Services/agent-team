# The setup and helpers of team-merge's tests, shared by every file that tests it
# (tests/team-merge.bats, and the files split from it): load it after helpers/common and
# helpers/inbox, whose inbox_discord its setup calls, and it defines setup itself.
#
# setup gives the sandbox the project proj (owner/proj, base dev, squash, required check test),
# Daniel (user 757) in allowFrom, PR #5 green on the head $head (green_pr) with Daniel's word in
# message 1562661774950400000 in T14's thread 1563 on the stub Discord (approved_by), the stub gh
# (stub_gh) answering from $GH_DIR, the bot-token Discord calls' curl stub (stub_discord,
# inbox_discord), the stub Discord (discord_stub) that team post's door posts to and team word read
# reads from, and T14 open with its thread, its pr event and its merge-approved (open_task). Each
# helper below says what it sets or checks.
# shellcheck shell=bash

setup() {
  sandbox
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[proj.pool]
provider = "git"
slots = ["slots/proj/1", "slots/proj/2"]
TOML
  # The content scanner's values files, so team-merge's posts get past the scan (team post).
  scan_values_empty
  discord_stub
  head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  merge=9f8e7d6c5b4a39281706f5e4d3c2b1a098765432
  gh_dir=$BATS_TEST_TMPDIR/gh
  mkdir -p "$gh_dir"
  export GH_DIR=$gh_dir MERGE_SHA=$merge
  green_pr
  approved_by 757
  stub_gh
  stub_discord
  inbox_discord
  open_task
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# event <task> <kind> [<jq object of more fields>]
event() {
  ledger_line --arg t "$1" --arg e "$2" "{ts: \"2026-10-22T02:00:00Z\", task: \$t, event: \$e} + (${3:-{\}})"
}

# T14 of proj with its thread 1563, PR #5 at the head and Daniel's word in message
# 1562661774950400000, sent at 03:00, an hour after the pr event.
open_task() {
  event T14 opened '{project: "proj", path: "feature", type: "feat", title: "The tooling",
    branch: "feat/T14-tooling", base: "dev", base_sha: "0123456", worktree: "/w/1"}'
  event T14 conversation '{conversation: "1563"}'
  event T14 pr '{url: "https://github.com/owner/proj/pull/5", head: "a1b2c3d4", project: "proj"}'
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000"}'
}

# A second PR of T14, in another repository unless <url> names one, logged after PR #5, so
# team-merge T14 alone would act on it: second_pr [<url>]
second_pr() {
  event T14 pr "{url: \"${1:-https://github.com/owner/other/pull/3}\", head: \"0123456\"}"
}

# PR #5 as GitHub shows it: open, mergeable, on dev, every check green on the head, two
# commits with clean messages and two changed files under src/; edit the files under $GH_DIR to
# break one fact.
green_pr() {
  jq -n --arg head "$head" '{number: 5, state: "OPEN", isDraft: false, mergeable: "MERGEABLE",
    baseRefName: "dev", headRefName: "feat/T14-tooling", headRefOid: $head,
    mergeCommit: null, autoMergeRequest: null}' >"$gh_dir/pr.json"
  echo '[
    {"name": "test", "bucket": "pass", "state": "SUCCESS"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "docs", "bucket": "skipping", "state": "SKIPPED"},
    {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}
  ]' >"$gh_dir/checks.json"
  echo '[{"name": "lint", "bucket": "pass", "state": "SUCCESS"}]' >"$gh_dir/required.json"
  echo '{"name": "dev", "protected": true, "protection": {"enabled": true,
    "required_status_checks": {"contexts": ["lint", "agent-review"]}}}' >"$gh_dir/branch.json"
  echo '[]' >"$gh_dir/rules.json"
  jq -n --arg head "$head" '[
    {sha: "1111111111111111111111111111111111111111", commit: {message: "feat: one\n\nBody."}},
    {sha: $head, commit: {message: "test: two"}}]' >"$gh_dir/commits.json"
  files src/tooling.py src/tooling_test.py
}

# The primary checkout the circuit breaker reads on the team's own project, unless the case made
# one:
# $primary on dev, with the task's branch and one commit of it on origin.
proj_checkout() {
  [[ ! -d $HOME/projects/proj ]] || return 0
  primary=$(make_repo proj dev)
  git -C "${primary:?}" checkout -q -b feat/T14-tooling
  echo tooling >"${primary:?}/tool.py"
  git -C "${primary:?}" add tool.py
  git -C "${primary:?}" commit -q -m "feat: the tooling"
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
}

# PR #5's changed files as GitHub lists them, one page, and its changed-file count to match:
# files <path>... (<old>=><new> is a rename)
files() {
  printf '%s\n' "$@" | jq -sR 'split("\n")[:-1] | map(if test("=>") then split("=>")
    | {filename: .[1], previous_filename: .[0], status: "renamed"} else {filename: ., status: "modified"} end)' \
    >"$gh_dir/files.json"
  pr_field ".changedFiles = $#"
}

# Set one field of the PR as GitHub shows it: pr_field <jq assignment>
pr_field() {
  jq "$1" "$gh_dir/pr.json" >"$gh_dir/pr.next" && mv "$gh_dir/pr.next" "$gh_dir/pr.json"
}

# Set the checks on the head: checks '<json list>'
checks() {
  echo "$1" >"$gh_dir/checks.json"
}

# gh answers from the files under $GH_DIR (the second read of the PR from pr-again.json when a
# test wrote one; the head's agent-review check runs from check-runs.json and its commit statuses
# from status.json, which app_on writes; the commits of the base the head lacks, compare's
# behind_by, from behind_by when a test wrote it, else that read fails as unplanned; the base's
# classic protection, any base's, from branch.json, its rulesets' rules from rules.json and
# ruleset <id> from ruleset-<id>.json, which pinned and with_queue write; the GraphQL read of the
# PR's queue entry from entry.json, which with_queue and in_queue write, after running entry.sh
# when a test wrote one; a dequeue is kept in $GH_DIR/dequeues, its last argument, and fails with
# dequeue.error's text when a test wrote one). pr edit keeps the body it was given (or fails with
# edit.error's text when a test wrote one). pr merge marks the PR merged (or runs merge.sh when
# a test wrote one); anything unplanned fails.
stub_gh() {
  stub_script gh <<'EOF'
case "$*" in
  "pr view 5 --repo owner/proj --json isDraft,"*) cat "$GH_DIR/pr-again.json" 2>/dev/null || cat "$GH_DIR/pr.json" ;;
  "pr view 5 --repo owner/proj "*) cat "$GH_DIR/pr.json" ;;
  "pr checks 5 --repo owner/proj --required "*) cat "$GH_DIR/required.json" ;;
  "pr checks 5 --repo owner/proj "*) cat "$GH_DIR/checks.json" ;;
  "api repos/owner/proj/branches/"*) cat "$GH_DIR/branch.json" ;;
  "api repos/owner/proj/rules/branches/"*" --paginate") cat "$GH_DIR/rules.json" ;;
  "api repos/owner/proj/rulesets/"*) cat "$GH_DIR/ruleset-${2##*/}.json" ;;
  "api repos/owner/proj/pulls/5/commits --paginate") cat "$GH_DIR/commits.json" ;;
  "api repos/owner/proj/pulls/5/files --paginate") cat "$GH_DIR/files.json" ;;
  "api repos/owner/proj/commits/"*"/check-runs?check_name=agent-review&filter=latest&per_page=100") cat "$GH_DIR/check-runs.json" ;;
  "api repos/owner/proj/commits/"*"/status") cat "$GH_DIR/status.json" ;;
  "api repos/owner/proj/compare/"*" --jq .behind_by")
    if [[ -f $GH_DIR/behind_by ]]; then cat "$GH_DIR/behind_by"; else echo "unplanned gh call: $*" >&2; exit 1; fi ;;
  "api graphql "*dequeuePullRequest*)
    printf '%s\n' "${*: -1}" >>"$GH_DIR/dequeues"
    if [[ -f $GH_DIR/dequeue.error ]]; then echo "gh: $(<"$GH_DIR/dequeue.error")" >&2; exit 1; fi
    echo '{"data": {"dequeuePullRequest": {"mergeQueueEntry": {"id": "MQE_1"}}}}' ;;
  "api graphql "*)
    if [[ -f $GH_DIR/entry.sh ]]; then source "$GH_DIR/entry.sh"; fi
    cat "$GH_DIR/entry.json" ;;
  "pr edit 5 --repo owner/proj --body-file "*)
    if [[ -f $GH_DIR/edit.error ]]; then echo "gh: $(<"$GH_DIR/edit.error")" >&2; exit 1; fi
    jq --rawfile body "${*: -1}" '.body = $body' "$GH_DIR/pr.json" >"$GH_DIR/pr.next"
    mv "$GH_DIR/pr.next" "$GH_DIR/pr.json" ;;
  "pr merge 5 --repo owner/proj "*)
    if [[ -f $GH_DIR/merge.sh ]]; then source "$GH_DIR/merge.sh"; exit; fi
    jq --arg m "$MERGE_SHA" '.state = "MERGED" | .mergeCommit = {oid: $m}' "$GH_DIR/pr.json" >"$GH_DIR/pr.next"
    mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
    echo "✓ Squashed and merged pull request owner/proj#5" >&2 ;;
  *) echo "unplanned gh call: $*" >&2; exit 1 ;;
esac
EOF
}

# The fake Discord API of the bot-token calls: team-merge's read of #coordinator's guild goes to the
# fake Discord of helpers/inbox, and any other fails as curl -f does on a 404. team post's go
# through the door to the stub Discord (posted says what it took), as team word read's reads do.
stub_discord() {
  stub_script curl <<'EOF'
[[ ! -f $STUB_FIXTURES/inbox.sh ]] || source "$STUB_FIXTURES/inbox.sh"
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
EOF
}

# The stub Discord's reads of a message by id (message_reads).
reads() {
  message_reads
}

# What the stub Discord holds of team post, one {channel, content} per message the bot posted, in
# order: Daniel's words a test wrote there are left out.
posted() {
  local files=("$DISCORD_STUB_DIR"/message-*.json)
  [[ -f ${files[0]} ]] || return 0
  jq -sc 'map(select(.author.bot == true)) | sort_by(.id | tonumber)[] | {channel: .channel_id, content}' "${files[@]}"
}

# What team post sent, one "<channel> <content as JSON>" per line.
posts() {
  posted | jq -r '"\(.channel) \(.content | @json)"'
}

# Whether each post's claim came after the ledger's one merged event, never before it.
posted_after_merged() {
  jq -sr 'to_entries | (map(select(.value.event == "merged")) | map(.key)) as $merged
    | map(select(.value.event == "effect-claimed" and .value.effect == "door-post") | .key) as $posts
    | if ($merged | length) == 1 and ($posts | length) > 0 and all($posts[]; . > $merged[0])
      then "after" else "merged \($merged) posts \($posts)" end' "$TEAM_HOME/ledger.jsonl"
}

# Undo a merge for the test's next run: the merged event, the posts and gh's calls gone, PR #5
# open and green again.
merge_again() {
  jq -c 'select(.event != "merged")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  rm -f "$STUB_CALLS/gh.log"
  grep -lZ '"bot": *true' "$DISCORD_STUB_DIR"/message-*.json 2>/dev/null | xargs -0r rm -f
  green_pr
}

# Message 1562661774950400000 on the stub Discord, which team-merge reads back through team word
# read, in the task's thread (or the channel given), written by the user id given.
approved_by() {
  rm -f "$DISCORD_STUB_DIR"/message-*-1562661774950400000.json
  jq -n --arg author "$1" --arg channel "${2:-1563}" '{id: "1562661774950400000", channel_id: $channel,
    content: "merge it", author: {id: $author, username: "daniel"}}' >"$DISCORD_STUB_DIR/message-${2:-1563}-1562661774950400000.json"
}

# Run team-merge expecting a refusal: exit 1, stderr naming every reason given, gh pr merge never
# called and nothing appended to the ledger but what a refusal of the default word or of a carried
# word logs (ledger_but_refusals), whose merge-word-refused lines it keeps in $refusals and takes
# out.
# shellcheck disable=SC2154,SC2034 # bats' run sets output and stderr; the tests read refusals
refused() {
  local before reason
  before=$(ledger_but_refusals)
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$output" ""
  assert_contains "$stderr" "team-merge: T14 cannot merge PR #5, so nothing changed:"
  for reason in "$@"; do assert_contains "$stderr" "  $reason"; done
  no_merge_call
  assert_equal "$(ledger_but_refusals)" "$before"
  # The refusals this run logged, kept in $refusals, and dropped, so a refusal that follows on the
  # same head is as the first was (the ledger shows a standing refusal as a reason of its own).
  refusals=$(word_refusals)
  jq -c 'select(.event != "merge-word-refused")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
}

no_merge_call() {
  if stub_calls gh | jq -e 'select(.[0:2] == ["pr", "merge"])' >/dev/null; then
    echo "gh pr merge was called:" >&2
    stub_calls gh >&2
    return 1
  fi
}

merged_events() {
  jq -c 'select(.event == "merged") | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# proj gets local_checks ./check.sh, and PR #5's head becomes a real commit on origin's
# feat/T14-tooling holding check.sh, which logs where it ran to $GH_DIR/ran, prints its output
# and exits with $GH_DIR/check.status (default 0), sourcing $GH_DIR/check.extra first when a test
# wrote one.
with_local_checks() {
  local primary
  primary=$(make_repo proj dev)
  git -C "${primary:?}" checkout -q -b feat/T14-tooling
  cat >"$primary/check.sh" <<'SH'
#!/usr/bin/env bash
echo "$PWD $(git rev-parse HEAD)" >>"$GH_DIR/ran"
echo "checking the head"
if [[ -f $GH_DIR/check.extra ]]; then source "$GH_DIR/check.extra"; fi
exit "$(cat "$GH_DIR/check.status" 2>/dev/null || echo 0)"
SH
  chmod +x "$primary/check.sh"
  git -C "${primary:?}" add check.sh
  git -C "${primary:?}" commit -q -m "test: the local check"
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  head=$(git -C "${primary:?}" rev-parse feat/T14-tooling)
  sed -i 's|^toolkits = \[\]$|toolkits = []\nlocal_checks = ["./check.sh"]|' "$TEAM_HOME/projects.toml"
  green_pr
}

# PR #5's branch is real on proj's origin: commit A, writing a.txt, its head when Daniel was asked,
# then what the arguments add, in order: "base" (a commit on origin's dev merged into the branch
# cleanly), "conflict" (a commit on origin's dev writing a.txt otherwise, merged into the branch
# with the conflict resolved), "evil" (a commit on origin's dev merged into the branch with a
# change of the merge's own, evil.txt) or "own" (a commit of the branch's own). The ledger's pr
# event and Daniel's word name A, the PR's head is the branch's tip, and $approved is A, $own the
# first commit of its own after A.
# shellcheck disable=SC2120 # the test files pass the steps
moved_head() {
  local primary step n=0
  primary=$(make_repo proj dev)
  git -C "${primary:?}" checkout -q -b feat/T14-tooling
  echo A >"$primary/a.txt"
  git -C "${primary:?}" add a.txt
  git -C "${primary:?}" commit -q -m "feat: A"
  approved=$(git -C "${primary:?}" rev-parse HEAD) own=''
  for step in "$@"; do
    n=$((n + 1))
    if [[ $step == own ]]; then
      git -C "${primary:?}" commit -q --allow-empty -m "fix: after the ask"
      own=${own:-$(git -C "${primary:?}" rev-parse HEAD)}
      continue
    fi
    git -C "${primary:?}" checkout -q dev
    if [[ $step == conflict ]]; then
      echo "dev $n" >"$primary/a.txt"
      git -C "${primary:?}" add a.txt
      git -C "${primary:?}" commit -q -m "feat: another task on dev, on a.txt"
    else
      git -C "${primary:?}" commit -q --allow-empty -m "feat: another task on dev"
    fi
    git -C "${primary:?}" push -q origin dev
    git -C "${primary:?}" checkout -q feat/T14-tooling
    case $step in
      base) git -C "${primary:?}" merge -q --no-ff -m "Merge origin/dev" dev ;;
      conflict)
        git -C "${primary:?}" merge -q --no-ff -m "Merge origin/dev" dev >/dev/null 2>&1 || true
        echo "resolved $n" >"$primary/a.txt"
        git -C "${primary:?}" add a.txt
        git -C "${primary:?}" commit -q --no-edit
        ;;
      evil)
        git -C "${primary:?}" merge -q --no-ff --no-commit dev >/dev/null 2>&1
        echo evil >"$primary/evil.txt"
        git -C "${primary:?}" add evil.txt
        git -C "${primary:?}" commit -q -m "Merge origin/dev"
        ;;
    esac
  done
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  head=$(git -C "${primary:?}" rev-parse feat/T14-tooling)
  green_pr
  jq -c 'select(.event != "pr" and .event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$approved\", project: \"proj\"}"
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$approved\"}"
}

# team-catch-up's caught-up event of PR #5, from <from> (A) to <head> (the PR's), the base dev's tip
# on origin: caught_up [<from>] [<head>]
caught_up() {
  event T14 caught-up "{url: \"https://github.com/owner/proj/pull/5\", from: \"${1:-$approved}\", head: \"${2:-$head}\",
    base: \"$(git -C "${HOME:?}/projects/proj" rev-parse origin/dev)\"}"
}

# A review of PR #5 at <head> with <verdict>, logged now: review <head> <verdict>
review() {
  event T14 review "{verdict: \"$2\", head: \"$1\"}"
}

# A commit of the branch's own writing <line> (fix) to <file>, pushed, the PR's head from then on,
# PR #5 green on it behind the reviewer App's check, listing a.txt and <file>, $own the first such
# commit: own_commit <file> [<line>]
own_commit() {
  local primary=$HOME/projects/proj
  git -C "${primary:?}" checkout -q feat/T14-tooling
  mkdir -p "$(dirname "$primary/$1")"
  echo "${2:-fix}" >>"$primary/$1"
  git -C "${primary:?}" add "$1"
  git -C "${primary:?}" commit -q -m "fix: after the ask"
  local tip
  tip=$(git -C "${primary:?}" rev-parse HEAD)
  own=${own:-$tip}
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  pr_head "$tip" a.txt "$1"
}

# <sha> is PR #5's head from then on, the PR green on it behind the reviewer App's check, listing
# <path>...: pr_head <sha> <path>...
pr_head() {
  head=$1
  shift
  green_pr
  files "$@"
  app_runs "$(app_run 4242 success)"
  pinned 123456 everyone
}

# T14's PR of agent-team (by name) with the reviewer App on, Daniel's word on the head A, which a
# review passed clean, then a commit of the branch's own writing <file> (src/fix.py), not yet
# reviewed: worded_fix [<file>]
worded_fix() {
  moved_head
  as_project agent-team
  app_on
  passed "$approved"
  own_commit "${1:-src/fix.py}"
}

# worded_fix, the fix's review passed clean: carry_case [<file>]
carry_case() {
  worded_fix "$@"
  passed
}

# A review of <head> with <verdict>, its findings counted and no guarded area, and <jq object> of
# fields in place of those: reviewed <head> <verdict> [<jq object>]
reviewed() {
  event T14 review "{verdict: \"$2\", head: \"$1\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: []} + (${3:-{\}})"
}

# team-merge refuses the carry, naming each <reason> and then the commit of the branch's own, and
# logs the refusal of the carried word: carry_refused <reason>...
carry_refused() {
  refused "$@" "the head moved past Daniel's word with ${own:0:7}: ask again"
  assert_equal "$(jq -r .word <<<"$refusals")" carried
}

# Drop the reviews the ledger holds: unreviewed
unreviewed() {
  jq -c 'select(.event != "review")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
}

# <sha> is the head Daniel's word names, $approved, from then on, with no commit of the branch's own
# past it yet: word_names <sha>
word_names() { approved=$1 own=''; }

# Daniel's word on A, logged after what the ledger holds: word_again
word_again() {
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$approved\"}"
}

# The worktrees of proj's primary checkout, one path per line.
proj_worktrees() {
  git -C "${HOME:?}/projects/proj" worktree list --porcelain | sed -n 's/^worktree //p'
}

# proj is the code: a bare origin whose dev is proj's base, named https://github.com/owner/proj.git
# (git's url.insteadOf leads there), and its primary checkout at $HOME/agent-team, a clone of it,
# is the code checkout team-merge runs from. PR #5's head is a real commit on origin's
# feat/T14-tooling, and gh pr merge merges it on origin with a merge commit that GitHub then names
# as PR #5's. cargo is the logging stub, building target/release/teamd in the directory it runs
# in, or failing as a build that does not compile once $STUB_FIXTURES/cargo-fails exists, and
# fencing the machine as it builds once $STUB_FIXTURES/fence-at-build exists. The OS is Linux and
# systemctl the sandbox's fake systemd (fake_service_managers), for teamd service ensure.
merging_the_code() {
  local pr_clone=$BATS_TEST_TMPDIR/pr start=$BATS_TEST_TMPDIR/start
  export PROJ_ORIGIN=$BATS_TEST_TMPDIR/origin/proj.git
  git init -q --bare -b dev "$PROJ_ORIGIN"
  git clone -q "$PROJ_ORIGIN" "$start" 2>/dev/null
  git -C "${start:?}" checkout -q -B dev
  echo "code" >"$start/README.md"
  git -C "${start:?}" add README.md
  git -C "${start:?}" commit -q -m "chore: start the code"
  git -C "${start:?}" push -q origin dev
  git config --global url."$PROJ_ORIGIN".insteadOf https://github.com/owner/proj.git
  sed -i 's|^path = "projects/proj"$|path = "agent-team"|' "$TEAM_HOME/projects.toml"
  git clone -q https://github.com/owner/proj.git "$HOME/agent-team"
  code_checkout "$HOME/agent-team"
  # shellcheck disable=SC2034 # the tests read code
  code=$CODE_CHECKOUT
  git clone -q "$PROJ_ORIGIN" "$pr_clone"
  git -C "${pr_clone:?}" checkout -q -b feat/T14-tooling
  echo "tool" >"$pr_clone/tool.sh"
  git -C "${pr_clone:?}" add tool.sh
  git -C "${pr_clone:?}" commit -q -m "feat: the tooling"
  git -C "${pr_clone:?}" push -q origin feat/T14-tooling
  head=$(git -C "${pr_clone:?}" rev-parse HEAD)
  green_pr
  cat >"$GH_DIR/merge.sh" <<'SH'
clone=$GH_DIR/merging
rm -rf "$clone"
git clone -q "$PROJ_ORIGIN" "$clone"
git -C "$clone" checkout -q dev
git -C "$clone" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" origin/feat/T14-tooling
git -C "$clone" push -q origin dev
m=$(git -C "$clone" rev-parse HEAD)
jq --arg m "$m" '.state = "MERGED" | .mergeCommit = {oid: $m}' "$GH_DIR/pr.json" >"$GH_DIR/pr.next"
mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
SH
  stub_command uname
  stub_reply uname Linux
  fake_service_managers
  stub_command cargo
  stub_script cargo <<'SH'
if [[ -e $STUB_FIXTURES/fence-at-build ]]; then
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-12-01T00:00:00Z", "holder": "box-2", "epoch": 4}' >"$HOME/.local/state/agent-team/fenced"
fi
if [[ -e $STUB_FIXTURES/cargo-fails ]]; then
  echo "error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error" >&2
  exit 101
fi
mkdir -p target/release
printf '#!/bin/sh\n' >target/release/teamd
chmod +x target/release/teamd
SH
}

# hold_code_lock <-s|-x>: a process that holds ~/.local/state/agent-team/merge/code-follow.lock
# shared, as a team-merge does from its start, or exclusive, as one does while it follows, until
# the test kills it (release_merge_lock); prints its pid once the lock is held.
hold_code_lock() {
  local lock=$HOME/.local/state/agent-team/merge/code-follow.lock pid tries=0
  mkdir -p "${lock%/*}"
  rm -f "$lock.held"
  # shellcheck disable=SC2016
  bash -c 'exec 9>>"$1" && flock "$2" -n 9 && : >"$1.held" && exec sleep 600' _ "$lock" "$1" >/dev/null 2>&1 3>&- &
  pid=$!
  until [[ -e $lock.held ]] || ((++tries > 600)); do
    kill -0 "$pid" 2>/dev/null || return 1
    sleep 0.05
  done
  [[ -e $lock.held ]] || { echo "hold_code_lock: $lock.held never appeared" >&2; return 1; }
  echo "$pid"
}

# A reference-transaction hook in the code checkout that holds each update of a remote-tracking
# ref for 3 seconds once git has locked it (the "prepared" state), so two fetches of one ref
# at once always meet, where they would otherwise meet by chance: slow_ref_updates
slow_ref_updates() {
  local hook=${code:?}/.git/hooks/reference-transaction
  mkdir -p "${hook%/*}"
  cat >"$hook" <<'SH'
#!/usr/bin/env bash
if [[ $1 == prepared ]] && grep -q ' refs/remotes/origin/' ; then sleep 3; fi
exit 0
SH
  chmod +x "$hook"
}

# Two team-merge T14 runs at once, from the code checkout, each past gh pr merge only once both
# have called it, so both reach the follow together: the first merges PR #5, the second finds it
# merged on origin already and merges nothing more. Each run's stdout and stderr are kept in
# $BATS_TEST_TMPDIR/run-<n>.out and run-<n>.err, and its exit in run-<n>.exit: two_merges_at_once
two_merges_at_once() {
  local n pids=()
  cat >"$GH_DIR/merge.sh" <<'SH'
: >"$GH_DIR/arrived.$$"
for ((wait = 0; wait < 400; wait++)); do
  (($(find "$GH_DIR" -maxdepth 1 -name 'arrived.*' | wc -l) >= 2)) && break
  sleep 0.05
done
exec 8>>"$GH_DIR/merging.lock"
flock -x 8
clone=$GH_DIR/merging.$$
git clone -q "$PROJ_ORIGIN" "$clone"
git -C "$clone" checkout -q dev
git -C "$clone" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" origin/feat/T14-tooling
git -C "$clone" push -q origin dev
m=$(git -C "$clone" rev-parse HEAD)
jq --arg m "$m" '.state = "MERGED" | .mergeCommit = {oid: $m}' "$GH_DIR/pr.json" >"$GH_DIR/pr.next"
mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
SH
  guard_sandbox || return 1
  for n in 1 2; do
    { rc=0
      "$CODE_CHECKOUT/bin/team-merge" T14 >"$BATS_TEST_TMPDIR/run-$n.out" 2>"$BATS_TEST_TMPDIR/run-$n.err" || rc=$?
      echo "$rc" >"$BATS_TEST_TMPDIR/run-$n.exit"; } 3>&- &
    pids+=($!)
  done
  wait "${pids[@]}"
}

# The default word in place of the per-head one: the merge-approved gone, T14's worktree a real
# directory ($BATS_TEST_TMPDIR/wt, its task directory .scratch/task holding spec.md and a scope.txt
# of src/), its plan.md in the team home, the plan approved by <by> (coordinator, or Daniel
# answering the ask plan-T14 in message 1562661774950400000, 03:00) with the plan's files and
# scope as team-log records them, and a passing review of the head, its findings counted and no
# guarded area: default_word [coordinator|Daniel]
default_word() {
  jq -c --arg wt "$BATS_TEST_TMPDIR/wt" 'select(.event != "merge-approved")
    | if .event == "opened" then .worktree = $wt else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  mkdir -p "$BATS_TEST_TMPDIR/wt/.scratch/task"
  echo "# T14 spec" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  plan_md T14
  if [[ ${1:-coordinator} == Daniel ]]; then
    event T14 asked '{id: "plan-T14", text: "Approve the plan?"}'
  fi
  echo src/ >"$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  plan_approved "${1:-coordinator}"
  passed
}

# The approved plan's scope.txt, one entry per argument (none: no scope.txt), and the plan
# approved again over it, by whoever approved it last: scope [<entry>...]
scope() {
  local file=$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt
  if (($#)); then printf '%s\n' "$@" >"$file"; else rm -f "$file"; fi
  plan_approved "$(jq -r 'select(.event == "plan-approved") | .by' "$TEAM_HOME/ledger.jsonl" | tail -n 1)"
}

# A plan-approved of T14 by <by> (coordinator, or Daniel in <message>, default
# 1562661774950400000, answering plan-T14), its plan the files' sha256 now and its scope
# scope.txt's lines, as team-log writes it: plan_approved <by> [<message>]
plan_approved() {
  local task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task by=${1:-coordinator} plan
  plan=$(jq -cn --arg p "$(sha256sum "$TEAM_HOME/tasks/T14/plan.md" | cut -d' ' -f1)" '{"tasks/T14/plan.md": $p}')
  if [[ -f $task_dir/spec.md ]]; then
    plan=$(jq -c --arg s "$(sha256sum "$task_dir/spec.md" | cut -d' ' -f1)" '. + {".scratch/task/spec.md": $s}' <<<"$plan")
  fi
  if [[ -f $task_dir/scope.txt ]]; then
    plan=$(jq -c --arg s "$(sha256sum "$task_dir/scope.txt" | cut -d' ' -f1)" '. + {".scratch/task/scope.txt": $s}' <<<"$plan")
  fi
  ledger_line --arg by "$by" --arg m "${2:-1562661774950400000}" --argjson plan "$plan" \
    --argjson scope "$(if [[ -f $task_dir/scope.txt ]]; then jq -Rsc 'split("\n") | map(select(. != ""))' "$task_dir/scope.txt"; else echo null; fi)" \
    '{ts: "2026-10-22T02:00:00Z", task: "T14", event: "plan-approved", by: $by, plan: $plan}
      + if $by == "Daniel" then {ask: "plan-T14", message: $m} else {} end
      + if $scope == null then {} else {scope: $scope} end'
}

# A passing review of <head> (the PR's by default), its findings counted, logged now: passed
# [<head>]
passed() {
  event T14 review "{verdict: \"pass\", head: \"${1:-$head}\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: []}"
}

# The line a refusal on the default word ends with: ask_per_head [<kind>], kind logged (the default,
# a refusal only team-merge could see, which it logged as merge-word-refused), ledger (a reason the
# ledger shows, which every reader already asks for), holds (a --holds run, which logs nothing),
# unlogged (the append failed) or untold (every reason of the default word cannot be told now).
ask_per_head() {
  case ${1:-logged} in
    logged) echo "(Daniel's default word does not hold: the refusal is logged, so https://github.com/owner/proj/pull/5 at ${head:0:7} joins the waiting list, which asks Daniel for the per-head word; ask nothing in the thread)" ;;
    ledger) echo "(Daniel's default word does not hold: the ledger says so, so https://github.com/owner/proj/pull/5 at ${head:0:7} is on the waiting list, which asks Daniel for the per-head word; ask nothing in the thread)" ;;
    holds) echo "(Daniel's default word does not hold: a run without --holds logs the refusal, so https://github.com/owner/proj/pull/5 at ${head:0:7} joins the waiting list, which asks Daniel for the per-head word; ask nothing in the thread)" ;;
    unlogged) echo "(Daniel's default word does not hold, and its refusal was not logged (" ;;
    untold) echo "(whether Daniel's default word holds cannot be told now: run team-merge T14 again once it can; ask nothing)" ;;
  esac
}

# The refusals team-merge logged, as merge-word-refused lines without their ts, one per line:
# word_refusals
word_refusals() {
  jq -c 'select(.event == "merge-word-refused") | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The ledger without the lines a refusal of the default word or of a carried word logs
# (merge-word-refused, and merge-delegation-withdrawn with a reason, which only team-merge writes):
# the lines a refusal leaves no other trace in.
ledger_but_refusals() {
  jq -c 'select(.event != "merge-word-refused" and (.event != "merge-delegation-withdrawn" or .reason == null))' "$TEAM_HOME/ledger.jsonl"
}

# The post after a default merge on the plan <on> ("the coordinator approved at <ts>", or for
# Daniel's "you approved, <link>"), and <revert> the revert on dev: merge_post <on> <revert>
merge_post() {
  printf '%s\n' "T14 The tooling: merged https://github.com/owner/proj/pull/5 on the plan $1" \
    "Merge commit: $MERGE_SHA on dev." \
    "To revert: the Revert button on the PR's page opens a revert PR; or, on dev, $2."
}

# The coordinator's approval, as the posts and the merged event's by name it.
# shellcheck disable=SC2034 # the tests read it
COORDINATOR_PLAN="the coordinator approved at 2026-10-22T02:00:00Z"

# Rename proj to <name> in the registry and the ledger, its repo and PR left as they are, so a
# test reads bin/lib/guarded's lines for that project, with its empty markers file for the content
# scanner: as_project <name>
as_project() {
  sed -i "s/^\[proj/[$1/" "$TEAM_HOME/projects.toml"
  scan_values_empty
  jq -c --arg p "$1" 'if .project == "proj" then .project = $p else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
}

# Run team-merge on the default word with PR #5 changing <entry>..., each <path>:<areas> or a
# plain <path>, its scope covering every path, and check each guarded path is named with its
# areas, a plain one is not, and nothing else is a guarded path: guarded_case <entry>...
guarded_case() {
  local entry paths=() reasons=() plain=()
  for entry in "$@"; do
    paths+=("${entry%%:*}")
    if [[ $entry == *:* ]]; then
      reasons+=("${entry%%:*} is a guarded path (${entry#*:}): a change there comes back to Daniel")
    else
      plain+=("$entry")
    fi
  done
  files "${paths[@]}"
  scope "${paths[@]}"
  run_bin -1 --separate-stderr team-merge T14
  for entry in "${reasons[@]}"; do assert_contains "$stderr" "  $entry"; done
  for entry in "${plain[@]}"; do [[ $stderr != *"$entry is a guarded path"* ]]; done
  assert_equal "$(grep -c 'is a guarded path' <<<"$stderr" || true)" "${#reasons[@]}"
  no_merge_call
}

# The default word, the plan the coordinator approved, beside Daniel's per-head word: default_word,
# then the merge-approved again, naming <head> (none: a legacy one) in <message> (Daniel's
# 1562661774950400000 at 03:00): both_words [<message>] [<head>]
both_words() {
  default_word
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"${1:-1562661774950400000}\"}
    + if \"${2:-}\" == \"\" then {} else {head: \"${2:-}\"} end"
}

# The reviewer App on, App 123456 (team-reviewer): a copy of bin/ holding bin/lib/review-app and
# the stub team-review-check (review_app_on), run in place of this checkout's (CODE_CHECKOUT), with
# the App's successful agent-review check run 4242 on the head, no commit status of that name, and
# dev's protection pinning agent-review to the App, enforced for everyone: app_on
app_on() {
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  review_app_on
  app_runs "$(app_run 4242 success)"
  echo '{"state": "pending", "statuses": []}' >"$gh_dir/status.json"
  pinned 123456 everyone
}

# One agent-review check run as GitHub lists it, completed with <conclusion> by App <app> (default
# the reviewer App, 123456) on <sha> (default the head): app_run <id> <conclusion> [<app>] [<sha>]
app_run() {
  local slug=team-reviewer
  if [[ ${3:-123456} != 123456 ]]; then slug=github-actions; fi
  jq -cn --argjson id "$1" --arg conclusion "$2" --argjson app "${3:-123456}" --arg slug "$slug" --arg sha "${4:-$head}" \
    '{id: $id, name: "agent-review", head_sha: $sha, status: "completed", conclusion: $conclusion, app: {id: $app, slug: $slug}}'
}

# The head's agent-review check runs, as GitHub's check-runs list answers: app_runs [<app_run>...]
app_runs() {
  printf '%s\n' "$@" | jq -s 'map(select(. != null)) | {total_count: length, check_runs: .}' >"$gh_dir/check-runs.json"
}

# The head's commit statuses, an agent-review <state> by <login> (default chanjdaniel), as
# GitHub's combined status answers: agent_review_status <state> [<login>]
agent_review_status() {
  jq -n --arg state "$1" --arg login "${2:-chanjdaniel}" \
    '{state: $state, statuses: [{context: "agent-review", state: $state, creator: {login: $login}}]}' >"$gh_dir/status.json"
}

# dev's protection requires its contexts, agent-review pinned to App <app> (none: agent-review
# left out of the checks with an app) and the others to GitHub Actions, enforced for <level>:
# pinned <app or none> <level>
# Or the ruleset form: ruleset 42 (dev) requires lint from GitHub Actions and agent-review from
# App <app> (none: from any source), with each <actor> a bypass actor of it, a "<type> <id>" (an
# id of - for none) always allowed to bypass, and classic protection left as it is:
# pinned --ruleset <app or none> [<actor>...]
pinned() {
  if [[ $1 == --ruleset ]]; then
    jq -n --arg app "$2" '[{type: "required_status_checks", ruleset_source_type: "Repository", ruleset_source: "owner/proj",
        ruleset_id: 42, parameters: {strict_required_status_checks_policy: false, do_not_enforce_on_create: false,
          required_status_checks: [{context: "lint", integration_id: 15368},
            ({context: "agent-review"} + if $app == "none" then {} else {integration_id: ($app | tonumber)} end)]}}]' \
      >"$gh_dir/rules.json"
    printf '%s\n' "${@:3}" | jq -R 'select(. != "") | split(" ") | {actor_id: (if .[1] == "-" then null else .[1] | tonumber end),
        actor_type: .[0], bypass_mode: "always"}' | jq -s '{id: 42, name: "dev", target: "branch", enforcement: "active",
        bypass_actors: .}' >"$gh_dir/ruleset-42.json"
    return
  fi
  jq --arg app "$1" --arg level "$2" '.protection.required_status_checks += {enforcement_level: $level,
      checks: [.protection.required_status_checks.contexts[] | {context: ., app_id: (if . != "agent-review" then 15368
        elif $app == "none" then null else ($app | tonumber) end)}]}' "$gh_dir/branch.json" >"$gh_dir/branch.next"
  mv "$gh_dir/branch.next" "$gh_dir/branch.json"
}

# dev with no classic protection, as the branches API answers a branch only rulesets cover:
# unprotected
unprotected() {
  echo '{"name": "dev", "protected": true, "protection": {"enabled": false,
    "required_status_checks": {"enforcement_level": "off", "contexts": [], "checks": []}}}' >"$gh_dir/branch.json"
}

# dev merges through a merge queue: ruleset 42 holds its merge_queue rule, with no bypass actor,
# proj merges with a merge commit, as a queued project does, PR #5 is in no queue, and the scripts
# run from a copy of bin/ (CODE_CHECKOUT, made here when the test made none) whose team-land is a
# stub: it adds its arguments to $GH_DIR/land.calls and ends as land says (merged by default).
with_queue() {
  sed -i 's/^merge_method = "squash"$/merge_method = "merge"/' "$TEAM_HOME/projects.toml"
  queue_rule
  in_queue no
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  rm -f "$CODE_CHECKOUT/bin/team-land"
  cat >"$CODE_CHECKOUT/bin/team-land" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_DIR/land.calls"
[[ $1 != --task ]] || shift 2
source "$GH_DIR/land.sh"
SH
  chmod +x "$CODE_CHECKOUT/bin/team-land"
  land merged
}

# dev's rules hold the merge queue rule of ruleset 42, which has no bypass actor; green_pr and
# merge_again take it away again: queue_rule
queue_rule() {
  jq -n '[{type: "merge_queue", ruleset_source_type: "Repository", ruleset_source: "owner/proj", ruleset_id: 42,
      parameters: {merge_method: "MERGE", grouping_strategy: "ALLGREEN", max_entries_to_build: 5, max_entries_to_merge: 5,
        min_entries_to_merge: 1, min_entries_to_merge_wait_minutes: 0, check_response_timeout_minutes: 180}}]' >"$gh_dir/rules.json"
  echo '{"id": 42, "name": "dev", "target": "branch", "enforcement": "active", "bypass_actors": []}' >"$gh_dir/ruleset-42.json"
}

# PR #5's queue entry as GitHub's GraphQL answers team-merge's read, the PR open, or with merged,
# out of the queue and merged, or with a state, its entry in that state and not AWAITING_CHECKS:
# in_queue [no|merged|<state>]
in_queue() {
  case ${1:-} in
    no) echo '{"data": {"repository": {"pullRequest": {"id": "PR_kwDOtest5", "state": "OPEN", "mergeQueueEntry": null}}}}' ;;
    merged) echo '{"data": {"repository": {"pullRequest": {"id": "PR_kwDOtest5", "state": "MERGED", "mergeQueueEntry": null}}}}' ;;
    *) echo '{"data": {"repository": {"pullRequest": {"id": "PR_kwDOtest5", "state": "OPEN",
      "mergeQueueEntry": {"state": "'"${1:-AWAITING_CHECKS}"'"}}}}}' ;;
  esac >"$gh_dir/entry.json"
}

# The dequeues gh was asked for, the PR's node id of each.
dequeues() {
  cat "$gh_dir/dequeues" 2>/dev/null || true
}

# How the stub team-land ends, after one line of progress, its last line team-land's JSON and its
# exit team-land's for the outcome (merged 0, waiting 75, else 1); a merged one marks PR #5 merged
# as $MERGE_SHA: land <outcome> [<reason> [<failed, a JSON list>]]
land() {
  local code=1
  case $1 in
    merged) code=0 ;;
    waiting) code=75 ;;
  esac
  {
    echo 'echo "team-land: at work on $1"'
    if [[ $1 == merged ]]; then
      echo 'jq --arg m "$MERGE_SHA" '"'"'.state = "MERGED" | .mergeCommit = {oid: $m}'"'"' "$GH_DIR/pr.json" >"$GH_DIR/pr.next"'
      echo 'mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"'
    fi
    printf 'jq -cn --arg outcome %q --arg url "$1" --arg head "$2" --arg reason %q --argjson failed %q \\\n' "$1" "${2:-}" "${3:-[]}"
    echo '  '"'"'{schema: "team-land/1", outcome: $outcome, url: $url, head: $head,'
    echo '    merge: (if $outcome == "merged" then env.MERGE_SHA else null end),'
    echo '    reason: (if $reason == "" then null else $reason end), failed: $failed}'"'"
    echo "exit $code"
  } >"$gh_dir/land.sh"
}

# The ledger's queue events and merges of T14, in order, their times left out.
queue_events() {
  jq -c 'select(.event | IN("queued", "dequeued", "merged")) | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl"
}
