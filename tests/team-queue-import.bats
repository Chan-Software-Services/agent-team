#!/usr/bin/env bats
# team queue import: the queue files of tasks/queued/, tests/fixtures/queue/ here, logged once as
# proposals under the key import/<file>, each with its approval (but a review-notes file waiting
# on the triage), its opening and its review notes' findings, then removed with index.md; a file
# it cannot read stays, named, and the rest are imported.

load helpers/common

setup() {
  sandbox
  mkdir -p "$TEAM_HOME/tasks"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[proj.pool]
provider = "git"
slots = ["slots/proj/1"]
TOML
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  opened_task T2
  opened_task T5
  queued=$TEAM_HOME/tasks/queued
  mkdir -p "$queued"
  cp "$REPO_ROOT"/tests/fixtures/queue/*.md "$queued/"
}

# The queue events in the ledger, one compact line each: [task, event, proposal or finding].
logged() {
  jq -c 'select(.event | test("^(proposal|finding)-")) | [.task, .event, (.finding // .proposal)]' "$TEAM_HOME/ledger.jsonl"
}

@test "import logs each file's proposal, approval, opening and findings under import/<file>, then removes the files and index.md" {
  run_bin -0 --separate-stderr team queue import
  assert_equal "$stderr" ""
  assert_equal "$output" "imported tasks/queued/bootstrap-drill.md as proposal bootstrap-drill, approved
imported tasks/queued/drill-notes.md as proposal drill-notes, approved
imported tasks/queued/in-building.md as proposal in-building, opened by T5
imported tasks/queued/node-pin.md as proposal node-pin, approved
imported tasks/queued/t2-review-notes.md as proposal t2-review-notes, approved, with 2 findings
tasks/queued/t2-review-notes.md: note 3's scope is not change or before, so it is no finding; the body keeps it
imported tasks/queued/t5-review-notes-2.md as proposal t5-review-notes-2, proposed, for the architecture review's triage, with 1 finding
removed 6 files from tasks/queued/"
  [[ ! -e $queued/index.md ]]
  assert_equal "$(find "$queued" -type f)" ""
  # Each file's events, keyed by the file; an approved review-notes file's findings are triaged
  # patch, and one waiting on the triage is left proposed, its findings recorded.
  assert_equal "$(jq -c 'select(.event | test("^(proposal|finding)-")) | [.event, (.finding // .proposal), .by, .fate, .note, .design]' "$TEAM_HOME/ledger.jsonl")" \
    '["proposal-proposed","bootstrap-drill",null,null,null,null]
["proposal-approved","bootstrap-drill","import",null,null,null]
["proposal-proposed","drill-notes",null,null,null,null]
["proposal-approved","drill-notes","import",null,null,null]
["proposal-proposed","in-building",null,null,null,null]
["proposal-approved","in-building","import",null,null,null]
["proposal-opened","in-building",null,null,null,null]
["proposal-proposed","node-pin",null,null,null,null]
["proposal-approved","node-pin","import",null,null,null]
["proposal-proposed","t2-review-notes",null,null,null,null]
["proposal-approved","t2-review-notes","import",null,null,null]
["finding-recorded","T2/2026-11-30T10:00:00Z/1",null,null,"change",false]
["finding-triaged","T2/2026-11-30T10:00:00Z/1",null,"patch",null,null]
["finding-recorded","T2/2026-11-30T10:00:00Z/2",null,null,"before",true]
["finding-triaged","T2/2026-11-30T10:00:00Z/2",null,"patch",null,null]
["proposal-proposed","t5-review-notes-2",null,null,null,null]
["finding-recorded","T5/2026-12-01T09:30:00Z/1",null,null,"change",true]'
  # The front matter's fields, the .md left off a proposal named in after or takes.
  assert_equal "$(jq -c 'select(.event == "proposal-proposed" and .proposal == "bootstrap-drill") | del(.ts, .prev, .v, .writer, .body)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"team","event":"proposal-proposed","proposal":"bootstrap-drill","kind":"work","project":"proj","summary":"drill the bootstrap on a clean machine","priority":3,"size":"M","after":["T2 merged","node-pin"],"waits":"Daniel'"'"'s spare laptop","guarded":"ci, deploy","alone":true,"takes":["drill-notes"]}'
  assert_equal "$(jq -c 'select(.event == "proposal-proposed") | [.proposal, .kind, .from]' "$TEAM_HOME/ledger.jsonl")" \
    '["bootstrap-drill","work",null]
["drill-notes","work",null]
["in-building","work",null]
["node-pin","work",["T2"]]
["t2-review-notes","review-notes",["T2"]]
["t5-review-notes-2","review-notes",null]'
  # Each body is the file past its front matter, kept under its hash.
  local hash
  hash=$(jq -r 'select(.event == "proposal-proposed" and .proposal == "node-pin") | .body' "$TEAM_HOME/ledger.jsonl")
  assert_equal "$(cat "$TEAM_HOME/proposals/$hash.md")" "$(awk 'seen >= 2; /^---$/ { seen++ }' "$REPO_ROOT/tests/fixtures/queue/node-pin.md")"
  # The queue reads them as the files said.
  run_bin -0 team queue check
  CODE_CHECKOUT=$REPO_ROOT run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.ready[].proposal], [.waiting[].proposal], [.opened[].proposal]' <<<"$output")" '["node-pin","t2-review-notes"]
["t5-review-notes-2","bootstrap-drill"]
["in-building"]'
}

@test "a rerun logs nothing twice: a file imported already is removed, and nothing else is logged" {
  run_bin -0 team queue import
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  # The files come back, as from a checkout that still had them: the same teamd knows each by its
  # key, and one started since by the proposal the ledger holds, approved by the import or, for a
  # review-notes file left to the triage, with the file's body.
  cp "$REPO_ROOT"/tests/fixtures/queue/node-pin.md "$REPO_ROOT"/tests/fixtures/queue/index.md "$queued/"
  run_bin -0 --separate-stderr team queue import
  assert_equal "$output" "tasks/queued/node-pin.md was imported already
removed 1 file from tasks/queued/"
  cp "$REPO_ROOT"/tests/fixtures/queue/{node-pin,t5-review-notes-2,index}.md "$queued/"
  teamd_test_stop
  run_bin -0 --separate-stderr team queue import
  assert_equal "$stderr" ""
  assert_equal "$output" "tasks/queued/node-pin.md was imported already
tasks/queued/t5-review-notes-2.md was imported already
removed 2 files from tasks/queued/"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
  assert_equal "$(find "$queued" -type f)" ""
  # With nothing left, it says nothing.
  run_bin -0 --separate-stderr team queue import
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  rmdir "$queued"
  run_bin -0 team queue import
  assert_equal "$output" ""
}

@test "a file it cannot import stays, named, with index.md, the rest imported, and it exits 1; fixed, a rerun imports it" {
  rm "$queued"/{bootstrap-drill,drill-notes,in-building,t2-review-notes,t5-review-notes-2}.md
  printf '# no front matter\n' >"$queued/bare.md"
  printf -- '---\nsummary: x\nproject: proj\npriority: 5\nsize: S\n---\n# x\n' >"$queued/bad-priority.md"
  printf -- '---\nsummary: x\nproject: proj\npriority: 2\n---\n# x\n' >"$queued/no-size.md"
  printf -- '---\nsummary: x\nowner: kim\n---\n# x\n' >"$queued/odd-key.md"
  printf -- '---\nsummary: x\nproject: proj\npriority: 2\nsize: S\n' >"$queued/unclosed.md"
  # Its problems follow its lines on stdout.
  run_bin -1 --separate-stderr team queue import
  assert_equal "$stderr" ""
  assert_equal "$output" "imported tasks/queued/node-pin.md as proposal node-pin, approved
removed 1 file from tasks/queued/
tasks/queued/bad-priority.md: priority 5 is not 1, 2, 3 or 4, so it is not imported: fix it and run team queue import again
tasks/queued/bare.md: it opens with no front matter, a \"---\" line, so it is not imported: fix it and run team queue import again
tasks/queued/no-size.md: its front matter has no size, so it is not imported: fix it and run team queue import again
tasks/queued/odd-key.md: front matter key owner is no key of a queue file, so it is not imported: fix it and run team queue import again
tasks/queued/unclosed.md: its front matter has no closing \"---\" line, so it is not imported: fix it and run team queue import again"
  assert_equal "$(cd "$queued" && ls)" "bad-priority.md
bare.md
index.md
no-size.md
odd-key.md
unclosed.md"
  assert_equal "$(logged)" '["team","proposal-proposed","node-pin"]
["team","proposal-approved","node-pin"]'
  rm "$queued"/{bare,no-size,odd-key,unclosed}.md
  sed -i 's/^priority: 5$/priority: 4/' "$queued/bad-priority.md"
  run_bin -0 team queue import
  assert_equal "$output" "imported tasks/queued/bad-priority.md as proposal bad-priority, approved
removed 1 file from tasks/queued/"
  [[ ! -e $queued/index.md ]]
}

@test "a file whose id a proposal took already stays, named, and nothing of it is logged" {
  rm "$queued"/{bootstrap-drill,drill-notes,in-building,t2-review-notes,t5-review-notes-2}.md
  printf '# a body\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose node-pin --project proj --summary "proposed first" --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -1 --separate-stderr team queue import
  assert_equal "$stderr" ""
  assert_equal "$output" "tasks/queued/node-pin.md: proposal node-pin was proposed already; its id is taken for good; remove or rename the file, so it is not imported: fix it and run team queue import again"
  [[ -e $queued/node-pin.md && -e $queued/index.md ]]
  assert_equal "$(logged)" '["team","proposal-proposed","node-pin"]'
}

@test "import takes no argument" {
  run_bin -2 team queue import now
  run_bin -2 team queue import --all
  [[ -e $queued/node-pin.md ]]
}
