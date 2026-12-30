#!/usr/bin/env bats
# team-open: opening a task for a project with a git worktree pool.

load helpers/common

setup() {
  sandbox
  primary=$(make_repo proj)
  echo ".scratch/" >"$primary/.gitignore"
  git -C "${primary:?}" add .gitignore
  git -C "${primary:?}" commit -q -m "chore: ignore scratch"
  git -C "${primary:?}" push -q origin main
  slots=$HOME/slots/proj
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
slots = ["slots/proj/1", "slots/proj/2"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  # The task's thread opens through the door on the stub Discord, as 1563000000000000001 and on.
  discord_stub 1563000000000000001
}

# The events of one kind in the sandbox ledger, one compact object per line.
events() {
  jq -c --arg e "$1" 'select(.event == $e)' "$TEAM_HOME/ledger.jsonl"
}

# Push a commit to origin's main from a second clone, so the primary checkout falls behind.
advance_origin() {
  local other=$BATS_TEST_TMPDIR/other
  [[ -d $other ]] || git clone -q "$BATS_TEST_TMPDIR/origin/proj.git" "$other" 2>/dev/null
  git -C "${other:?}" pull -q
  git -C "${other:?}" commit -q --allow-empty -m "feat: $1"
  git -C "${other:?}" push -q origin main
  git -C "${other:?}" rev-parse HEAD
}

@test "a task opens in the first slot, on a new branch from the fetched base" {
  run_bin -0 --separate-stderr team-open proj feature feat team-tooling "The team's own tooling"
  local worktree=$slots/1 base_sha
  base_sha=$(git -C "${primary:?}" rev-parse origin/main)

  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg wt "$worktree" --arg sha "$base_sha" --arg home "$TEAM_HOME" '{
    task: "T1", project: "proj", path: "feature", title: "The team'"'"'s own tooling",
    branch: "feat/T1-team-tooling", base: "main", base_sha: $sha, worktree: $wt,
    task_dir: "\($wt)/.scratch/task", thread: "1563000000000000001", plan: "\($home)/tasks/T1/plan.md",
    builder_model: "default"}')"

  assert_equal "$(git -C "${worktree:?}" rev-parse --abbrev-ref HEAD)" "feat/T1-team-tooling"
  assert_equal "$(git -C "${worktree:?}" rev-parse HEAD)" "$base_sha"
  run -128 git -C "${worktree:?}" rev-parse --abbrev-ref '@{upstream}'
  [[ -d $worktree/.scratch/task ]]
  assert_equal "$(git -C "${worktree:?}" status --porcelain)" ""

  assert_equal "$(thread_opens | wc -l)" "1"
  assert_equal "$(thread_opens | jq -r .name)" \
    "T1 · proj · The team's own tooling"
  assert_equal "$(events conversation | jq -r .conversation.id)" "1563000000000000001"
  assert_equal "$(events opened | jq -c 'del(.ts, .v, .writer, .prev)')" "$(jq -cn --arg wt "$worktree" --arg sha "$base_sha" '{
    task: "T1", event: "opened", project: "proj", path: "feature", type: "feat",
    title: "The team'"'"'s own tooling", branch: "feat/T1-team-tooling", base: "main",
    base_sha: $sha, worktree: $wt}')"
  run_bin -0 team-log --check
}

# Daniel's zone: the plan's date is the day there. +14 and -11 are 25 hours apart, so their dates
# always differ and the machine's (UTC) is at most one of them.
@test "the plan's date is the day in Daniel's zone, and UTC's when zone.json is bad" {
  local plan1=$TEAM_HOME/tasks/T1/plan.md plan2=$TEAM_HOME/tasks/T2/plan.md plan3=$TEAM_HOME/tasks/T3/plan.md
  local east west
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  east=$(TZ=Pacific/Kiritimati date +%F)
  run_bin -0 team-open proj bug fix one "First"
  assert_equal "$(sed -n 3p "$plan1")" "High-level plan, by the coordinator, $east."
  printf '{"zone": "Pacific/Pago_Pago"}\n' >"$TEAM_HOME/zone.json"
  west=$(TZ=Pacific/Pago_Pago date +%F)
  run_bin -0 team-open proj bug fix two "Second"
  assert_equal "$(sed -n 3p "$plan2")" "High-level plan, by the coordinator, $west."
  [[ $east != "$west" ]]
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-open proj bug fix three "Third"
  assert_equal "$(sed -n 3p "$plan3")" "High-level plan, by the coordinator, $(date -u +%F)."
}

@test "the plan is written from the template with the task's facts" {
  run_bin -0 team-open proj bug fix sign-in-limit "Rate-limit sign-in & codes"
  local plan=$TEAM_HOME/tasks/T1/plan.md
  assert_equal "$(sed -n 1p "$plan")" "# T1: Rate-limit sign-in & codes"
  assert_equal "$(sed -n 3p "$plan")" "High-level plan, by the coordinator, $(date +%F)."
  assert_equal "$(sed -n 4p "$plan")" 'Project: proj, base `main`, branch `fix/T1-sign-in-limit`.'
  assert_equal "$(sed -n 5p "$plan")" 'Path: bug.'
  assert_equal "$(grep '^## ' "$plan")" "$(printf '%s\n' '## Goal' '## Why' '## Scope' '## Acceptance criteria' '## Not in scope' '## Disclosure')"
  # Another project's plan has nothing, a blank line included, where the Rust core section goes.
  assert_contains "$(cat "$plan")" "observable behaviour. -->

## Not in scope"
  run grep -c '{{' "$plan"
  assert_equal "$output" "0"
}

@test "the plan of the team's own project gets the Rust core section, before Not in scope, and another project's none" {
  sed -i 's/^\[proj/[agent-team/' "$TEAM_HOME/projects.toml"
  scan_values_empty
  run_bin -0 team-open agent-team feature feat port-step "A port step"
  local plan=$TEAM_HOME/tasks/T1/plan.md
  assert_equal "$(grep '^## ' "$plan")" "$(printf '%s\n' '## Goal' '## Why' '## Scope' '## Acceptance criteria' '## Rust core' '## Not in scope' '## Disclosure')"
  # The section's words are its own template's, followed by one blank line.
  assert_contains "$(cat "$plan")" "observable behaviour. -->

$(cat "$REPO_ROOT/templates/plan-rust-core.md")

## Not in scope"
  assert_contains "$(cat "$plan")" "## Rust core

<!-- Where the change lands in the Rust core by the code's \`docs/rust-core.md\`"
  run grep -c '{{' "$plan"
  assert_equal "$output" "0"
}

@test "a retro opens with the retro path on a research branch" {
  run_bin -0 --separate-stderr team-open proj retro research retro-2026-10-25 "Retro 2026-10-25"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "retro research/T1-retro-2026-10-25"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "retro research Retro 2026-10-25"
  assert_equal "$(sed -n 5p "$TEAM_HOME/tasks/T1/plan.md")" 'Path: retro.'
  run_bin -0 team-log --check
}

@test "an architecture review opens with the architecture path on a research branch, in planning" {
  run_bin -0 --separate-stderr team-open proj architecture research architecture-2026-12-07 "Architecture review 2026-12-07"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "architecture research/T1-architecture-2026-12-07"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "architecture research Architecture review 2026-12-07"
  assert_equal "$(sed -n 5p "$TEAM_HOME/tasks/T1/plan.md")" 'Path: architecture.'
  # ledger.jq's fold starts it in planning, by bin/lib/lifecycle.json's paths table.
  assert_equal "$(jq -rs -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; map(select(.task == "T1")) | [lifecycle.path, phase] | join(" ")' \
    "$TEAM_HOME/ledger.jsonl")" "architecture planning"
  run_bin -0 team-log --check
}

@test "a memory review opens with the memory-review path on a research branch, in planning with no plan to approve" {
  run_bin -0 --separate-stderr team-open proj memory-review research memory-review-2026-12-24 "Memory review 2026-12-24"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "memory-review research/T1-memory-review-2026-12-24"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "memory-review research Memory review 2026-12-24"
  assert_equal "$(sed -n 5p "$TEAM_HOME/tasks/T1/plan.md")" 'Path: memory-review.'
  assert_equal "$(jq -rs -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; map(select(.task == "T1")) |
    [lifecycle.path, phase, lifecycle_table.paths[lifecycle.path].plan] | join(" ")' "$TEAM_HOME/ledger.jsonl")" \
    "memory-review planning none"
  run_bin -0 team-log --check
}

@test "a notes look opens with the notes-look path in a project of its own, in planning with no plan to approve" {
  run_bin -0 --separate-stderr team-open proj notes-look research notes-look-2026-12-26 "Notes look 2026-12-26"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "notes-look research/T1-notes-look-2026-12-26"
  assert_equal "$(events opened | jq -r '[.path, .project, .title] | join(" ")')" "notes-look proj Notes look 2026-12-26"
  assert_equal "$(sed -n 5p "$TEAM_HOME/tasks/T1/plan.md")" 'Path: notes-look.'
  assert_equal "$(jq -rs -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; map(select(.task == "T1")) |
    [lifecycle.path, phase, lifecycle_table.paths[lifecycle.path].plan] | join(" ")' "$TEAM_HOME/ledger.jsonl")" \
    "notes-look planning none"
  run_bin -0 team-log --check
}

@test "a queue audit opens with the queue-audit path on a research branch, in planning with no plan to approve" {
  run_bin -0 --separate-stderr team-open proj queue-audit research queue-audit-2026-12-26 "Queue audit 2026-12-26"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "queue-audit research/T1-queue-audit-2026-12-26"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "queue-audit research Queue audit 2026-12-26"
  assert_equal "$(sed -n 5p "$TEAM_HOME/tasks/T1/plan.md")" 'Path: queue-audit.'
  assert_equal "$(jq -rs -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; map(select(.task == "T1")) |
    [lifecycle.path, phase, lifecycle_table.paths[lifecycle.path].plan] | join(" ")' "$TEAM_HOME/ledger.jsonl")" \
    "queue-audit planning none"
  run_bin -0 team-log --check
}

@test "the plan is filled in one pass, so a title is never read for placeholders itself" {
  run_bin -0 team-open proj small chore q-and-a 'Q&A {{date}} and {{task}}'
  assert_equal "$(sed -n 1p "$TEAM_HOME/tasks/T1/plan.md")" '# T1: Q&A {{date}} and {{task}}'
}

@test "two runs in a row take the next two numbers and the next two slots" {
  printf '%s\n' '{"ts":"2026-10-01T00:00:00Z","task":"T7","event":"done","role":"builder","session":"s"}' >"$TEAM_HOME/ledger.jsonl"
  mkdir -p "$TEAM_HOME/tasks/T9" "$TEAM_HOME/tasks/T0"
  run_bin -0 --separate-stderr team-open proj feature feat first "First"
  assert_equal "$(jq -r '"\(.task) \(.branch) \(.worktree)"' <<<"$output")" "T10 feat/T10-first $slots/1"
  run_bin -0 --separate-stderr team-open proj small chore second "Second"
  assert_equal "$(jq -r '"\(.task) \(.branch) \(.worktree) \(.thread)"' <<<"$output")" \
    "T11 chore/T11-second $slots/2 1563000000000000002"
  [[ -d $TEAM_HOME/tasks/T10 && -d $TEAM_HOME/tasks/T11 ]]
  assert_equal "$(events opened | jq -r .task | paste -sd ' ')" "T10 T11"
}

@test "--task opens that number and keeps its existing plan" {
  mkdir -p "$TEAM_HOME/tasks/T13"
  echo "# T13: written by hand" >"$TEAM_HOME/tasks/T13/plan.md"
  run_bin -0 --separate-stderr team-open --task T13 proj feature feat fixes "Fixes from T4"
  assert_equal "$(jq -r '"\(.task) \(.branch) \(.plan)"' <<<"$output")" \
    "T13 feat/T13-fixes $TEAM_HOME/tasks/T13/plan.md"
  assert_equal "$(cat "$TEAM_HOME/tasks/T13/plan.md")" "# T13: written by hand"
  assert_equal "$(events opened | jq -r .task)" "T13"
}

@test "--story logs the backlog story on opened; one with no backlog file is refused before anything is taken" {
  backlog_story proj E40-history/F01-the-markets/S02-every-write.md E40/F01/S02
  run_bin -0 --separate-stderr team-open --story E40/F01/S02 proj feature feat history "Every write records"
  assert_equal "$(jq -r .story <<<"$output")" E40/F01/S02
  assert_equal "$(events opened | jq -r .story)" E40/F01/S02
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check

  # A story file whose front matter names another id is no match either.
  backlog_story proj E40-history/F01-the-markets/S03-the-page.md E40/F01/S04
  run_bin -1 --separate-stderr team-open --task T7 --story E40/F01/S03 proj feature feat page "The page"
  assert_equal "$stderr" "team-open: proj's backlog has no story E40/F01/S03 (a file projects/proj/backlog/E40-*/F01-*/S03-*.md whose id is E40/F01/S03)"
  assert_equal "$(events opened | wc -l)" 1
  [[ ! -e $TEAM_HOME/tasks/T7 ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" 2

  run_bin -2 team-open --story E40-F01 proj feature feat page "The page"
  assert_contains "$output" "story must look like E<nn>/F<nn>/S<nn>, got 'E40-F01'"
  run_bin -2 team-open --task T1 --story E40/F01/S02 --add proj feat more
  assert_contains "$output" "--story goes only with a new task"
  # Without --story, opened names no story.
  run_bin -0 team-open proj feature feat other "Other"
  assert_equal "$(events opened | jq -c 'has("story")' | paste -sd ' ')" "true false"
}

@test "--builder-model logs the task's builder model on opened; with none, opened names none and the config's builder line prints; one is refused where it does not fit" {
  run_bin -0 --separate-stderr team-open --builder-model sonnet proj small fix one "One"
  assert_equal "$(jq -r .builder_model <<<"$output")" sonnet
  assert_equal "$(events opened | jq -r .builder_model)" sonnet
  # With none named and no models.toml, opened names no builder model, and the printed facts the
  # settings' word.
  run_bin -0 --separate-stderr team-open proj small fix two "Two"
  assert_equal "$(jq -r .builder_model <<<"$output")" default
  [[ $stderr != *models.toml* ]]
  # With none named, the config's builder line for the project and path prints, the most specific
  # one, but opened names none, so the task's builders follow the config at each launch.
  cat >"$TEAM_HOME/models.toml" <<'TOML'
"default" = { model = "opus", effort = "high" }
"builder path=small" = { model = "claude-sonnet-5-5" }
"builder project=proj path=feature" = { model = "haiku" }
"reviewer" = { model = "sonnet" }
TOML
  run_bin -0 --separate-stderr team-open proj small fix three "Three"
  assert_equal "$(jq -r .builder_model <<<"$output")" claude-sonnet-5-5
  run_bin -0 --separate-stderr team-open proj feature feat four "Four"
  assert_equal "$(jq -r .builder_model <<<"$output")" haiku
  run_bin -0 --separate-stderr team-open proj bug fix five "Five"
  assert_equal "$(jq -r .builder_model <<<"$output")" opus
  # A line of default names none, so the settings' word prints.
  echo '"builder path=research" = { model = "default" }' >>"$TEAM_HOME/models.toml"
  run_bin -0 --separate-stderr team-open proj research research six "Six"
  assert_equal "$(jq -r .builder_model <<<"$output")" default
  # Named, it is the task's over the config's; with --task too.
  run_bin -0 --separate-stderr team-open --task T9 --builder-model opus proj small fix seven "Seven"
  assert_equal "$(jq -r .builder_model <<<"$output")" opus
  assert_equal "$(events opened | jq -c '[.task, .builder_model]')" \
    $'["T1","sonnet"]\n["T2",null]\n["T3",null]\n["T4",null]\n["T5",null]\n["T6",null]\n["T9","opus"]'
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check

  # A models.toml that does not read opens the task all the same, saying so, and prints the
  # settings' word.
  echo '"builder" = { model = "gpt" }' >>"$TEAM_HOME/models.toml"
  run_bin -0 --separate-stderr team-open proj small fix eight "Eight"
  assert_equal "$(jq -r .builder_model <<<"$output")" default
  assert_contains "$stderr" "team-open: models.toml does not read: models.toml: "
  assert_contains "$stderr" "; the task opens, but its builders launch only once team models --check passes"
  assert_equal "$(events opened | jq -c 'select(.task == "T10") | has("builder_model")')" false
  rm "$TEAM_HOME/models.toml"

  local opened
  opened=$(events opened | wc -l)
  run_bin -2 team-open --builder-model 'so net' proj small fix nine "Nine"
  assert_contains "$output" "--builder-model needs a model alias or name, got 'so net'"
  run_bin -2 team-open --builder-model
  run_bin -2 team-open --task T1 --builder-model sonnet --add proj feat more
  assert_contains "$output" "--builder-model goes only with a new task, not with --add, --resume or --ticket"
  run_bin -2 team-open --task T1 --builder-model sonnet --resume proj
  run_bin -2 team-open --task T1 --builder-model sonnet --ticket 01
  assert_equal "$(events opened | wc -l)" "$opened"
}

@test "--task refuses a task that is already open" {
  run_bin -0 team-open --task T5 proj feature feat one "One"
  run_bin -1 team-open --task T5 proj feature feat one "One"
  assert_contains "$output" "T5 is already open"
  assert_equal "$(events opened | wc -l)" "1"
  assert_equal "$(thread_opens | wc -l)" "1"
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
}

@test "malformed arguments are usage errors that change nothing" {
  run_bin -2 team-open proj feature feat slug
  assert_contains "$output" "usage: team-open [--task T<n>] [--story E<nn>/F<nn>/S<nn>] [--builder-model <model>] <project> <path> <type> <slug> <title...>"
  run_bin -2 team-open proj feature feat slug "  "
  run_bin -2 team-open --task
  run_bin -2 team-open --task 13 proj feature feat slug "Title"
  assert_contains "$output" "task must look like T<n>, got '13'"
  run_bin -2 team-open proj hotfix feat slug "Title"
  assert_contains "$output" "path must be feature, bug, small, research, retro, architecture, memory-review, queue-audit, notes-look, topic or optimize, got 'hotfix'"
  run_bin -2 team-open proj feature feature slug "Title"
  assert_contains "$output" "type must be feat, fix, docs, chore, build, ci, test, refactor, perf or research, got 'feature'"
  local slug
  for slug in Upper under_score -lead trail- double--dash "with space" "$(printf 'a%.0s' {1..41})"; do
    run_bin -2 team-open proj feature feat "$slug" "Title"
    assert_contains "$output" "slug must be lower-case kebab case of at most 40 characters"
  done
  run_bin -0 team-open proj feature feat "$(printf 'a%.0s' {1..40})" "Title"
  run_bin -2 team-open nope feature feat slug "Title"
  assert_contains "$output" "unknown project 'nope'; known: proj"
  assert_equal "$(events opened | wc -l)" "1"
  assert_equal "$(find "$TEAM_HOME/tasks" -mindepth 1 -printf '%P\n' | sort | paste -sd ' ')" "T1 T1/plan.md"
}

@test "a broken registry is refused" {
  echo 'junk = [' >>"$TEAM_HOME/projects.toml"
  run_bin -1 team-open proj feature feat slug "Title"
  assert_equal "$(thread_opens)" ""
  [[ ! -e $TEAM_HOME/tasks/T1 ]]
}

@test "the branch starts at the fetched origin base even when the local base is behind" {
  local ahead
  ahead=$(advance_origin "moved on")
  [[ $(git -C "${primary:?}" rev-parse main) != "$ahead" ]]
  run_bin -0 --separate-stderr team-open proj feature feat late "Late"
  assert_equal "$(jq -r .base_sha <<<"$output")" "$ahead"
  assert_equal "$(git -C "${slots:?}/1" rev-parse HEAD)" "$ahead"
  assert_equal "$(git -C "${primary:?}" rev-parse origin/main)" "$ahead"
  run -128 git -C "${slots:?}/1" rev-parse --abbrev-ref '@{upstream}'
}

@test "a primary checkout on the base, clean and behind, is fast-forwarded to origin's, untracked files aside" {
  local ahead
  ahead=$(advance_origin "moved on")
  touch "$primary/notes.txt"
  run_bin -0 --separate-stderr team-open proj feature feat late "Late"
  assert_contains "$stderr" "team-open: the primary checkout $primary: main fast-forwarded to ${ahead:0:7}"
  assert_equal "$(grep -c 'primary checkout' <<<"$stderr")" 1
  assert_equal "$(git -C "${primary:?}" rev-parse main)" "$ahead"
  assert_equal "$(git -C "${primary:?}" status --porcelain)" "?? notes.txt"
  # Level with origin's, there is nothing to say.
  run_bin -0 --separate-stderr team-open proj feature feat later "Later"
  assert_equal "$(grep -c 'primary checkout' <<<"$stderr")" 0
}

@test "a primary checkout off the base, with local changes or ahead of origin's is left as it is, with the reason" {
  local ahead before
  sed -i 's|^slots = .*|slots = ["slots/proj/1", "slots/proj/2", "slots/proj/3"]|' "$TEAM_HOME/projects.toml"
  ahead=$(advance_origin "moved on")
  before=$(git -C "${primary:?}" rev-parse main)
  git -C "${primary:?}" switch -q -c elsewhere
  run_bin -0 --separate-stderr team-open proj feature feat one "One"
  assert_contains "$stderr" "team-open: the primary checkout $primary is left as it is: it is on elsewhere, not main"
  git -C "${primary:?}" switch -q main
  echo changed >"$primary/README.md"
  run_bin -0 --separate-stderr team-open proj feature feat two "Two"
  assert_contains "$stderr" "team-open: the primary checkout $primary is left as it is: it has local changes to README.md"
  assert_equal "$(git -C "${primary:?}" rev-parse main)" "$before"
  git -C "${primary:?}" checkout -q README.md
  git -C "${primary:?}" merge -q --ff-only origin/main
  git -C "${primary:?}" commit -q --allow-empty -m "feat: only here"
  before=$(git -C "${primary:?}" rev-parse main)
  run_bin -0 --separate-stderr team-open proj feature feat three "Three"
  assert_contains "$stderr" "team-open: the primary checkout $primary is left as it is: main has 1 commit origin's lacks"
  assert_equal "$(git -C "${primary:?}" rev-parse main)" "$before"
  [[ $ahead == "$(git -C "${primary:?}" rev-parse origin/main)" ]]
}

@test "with branch.autoSetupMerge=always the branch still has no upstream" {
  git config --global branch.autoSetupMerge always
  run_bin -0 team-open proj feature feat track "Track"
  run -128 git -C "${slots:?}/1" rev-parse --abbrev-ref '@{upstream}'
}

@test "a slot that is already a registered worktree is skipped" {
  git -C "${primary:?}" worktree add -q "$slots/1" -b someone-else origin/main
  run_bin -0 --separate-stderr team-open proj feature feat next "Next"
  assert_equal "$(jq -r .worktree <<<"$output")" "$slots/2"
  assert_equal "$(git -C "${slots:?}/1" rev-parse --abbrev-ref HEAD)" "someone-else"
}

@test "slots the registry spells otherwise than git lists them are the same slots (report F6)" {
  mkdir -p "$slots"
  local other
  other=$(other_spelling "$HOME/slots")
  sed -i "s#\"slots/proj/#\"${other##*/}/proj/#g" "$TEAM_HOME/projects.toml"
  # git lists slot 1 as it was added, by the other spelling.
  git -C "${primary:?}" worktree add -q "$slots/1" -b feat/T3-busy origin/main
  run_bin -0 --separate-stderr team-open proj feature feat next "Next"
  assert_equal "$(jq -r .worktree <<<"$output")" "$other/proj/2"
  # Both listed slots held, by either spelling: the next opens on demand.
  run_bin -0 --separate-stderr team-open proj feature feat late "Late"
  assert_equal "$(jq -r .worktree <<<"$output")" "$primary/.claude/worktrees/1"

  # A half-open task is finished in the slot holding its branch.
  git -C "${primary:?}" worktree remove "$slots/1"
  thread_refused
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky"
  run_bin -0 --separate-stderr team-open --task T3 proj feature feat flaky "Flaky"
  assert_equal "$(jq -r .worktree <<<"$output")" "$other/proj/1"
}

@test "with every listed slot taken a task opens in the lowest numbered worktree, and the next in the one after" {
  git -C "${primary:?}" worktree add -q "$slots/1" -b feat/T3-busy origin/main
  git -C "${primary:?}" worktree add -q --detach "$slots/2" origin/main
  git -C "${primary:?}" worktree add -q "$HOME/elsewhere" -b spare origin/main
  local made=$primary/.claude/worktrees base_sha
  base_sha=$(git -C "${primary:?}" rev-parse origin/main)
  run_bin -0 --separate-stderr team-open proj feature feat late "Late"
  assert_equal "$(jq -c '{task, branch, base_sha, worktree, task_dir}' <<<"$output")" \
    "$(jq -cn --arg wt "$made/1" --arg sha "$base_sha" \
      '{task: "T1", branch: "feat/T1-late", base_sha: $sha, worktree: $wt, task_dir: "\($wt)/.scratch/task"}')"
  assert_equal "$(git -C "${made:?}/1" rev-parse --abbrev-ref HEAD)" "feat/T1-late"
  assert_equal "$(git -C "${made:?}/1" rev-parse --path-format=absolute --git-common-dir)" "$primary/.git"
  assert_equal "$(events opened | jq -r .worktree)" "$made/1"
  assert_equal "$(git -C "${HOME:?}/elsewhere" rev-parse --abbrev-ref HEAD)" "spare"

  run_bin -0 --separate-stderr team-open proj feature feat later "Later"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T2 $made/2"
  run_bin -0 team-log --check

  # A closed task's worktree, removed, is the lowest free number again.
  git -C "${primary:?}" worktree remove "$made/1"
  run_bin -0 --separate-stderr team-open proj feature feat again "Again"
  assert_equal "$(jq -r .worktree <<<"$output")" "$made/1"
}

@test "a folder in the way that holds files but is no worktree is skipped with one line, and an empty one is taken" {
  git -C "${primary:?}" worktree add -q "$slots/1" -b feat/T3-busy origin/main
  git -C "${primary:?}" worktree add -q "$slots/2" -b feat/T4-busy origin/main
  local made=$primary/.claude/worktrees
  mkdir -p "$made/1" "$made/2"
  echo left >"$made/1/notes.txt"
  run_bin -0 --separate-stderr team-open proj feature feat next "Next"
  assert_equal "$(jq -r .worktree <<<"$output")" "$made/2"
  assert_equal "$stderr" "team-open: $made/1 is skipped: it holds files but is no worktree of $primary"
  assert_equal "$(cat "$made/1/notes.txt")" "left"
}

@test "a listed slot that holds files but is no worktree is skipped too" {
  mkdir -p "$slots/1"
  echo left >"$slots/1/notes.txt"
  run_bin -0 --separate-stderr team-open proj feature feat next "Next"
  assert_equal "$(jq -r .worktree <<<"$output")" "$slots/2"
  assert_equal "$stderr" "team-open: $slots/1 is skipped: it holds files but is no worktree of $primary"
}

@test "a listed slot in .claude/worktrees that holds files is skipped with one line, not again as a numbered one" {
  sed -i 's|^slots = .*|slots = ["projects/proj/.claude/worktrees/1", "projects/proj/.claude/worktrees/2"]|' \
    "$TEAM_HOME/projects.toml"
  local made=$primary/.claude/worktrees
  mkdir -p "$made/1"
  echo left >"$made/1/notes.txt"
  run_bin -0 --separate-stderr team-open proj feature feat next "Next"
  assert_equal "$(jq -r .worktree <<<"$output")" "$made/2"
  assert_equal "$stderr" "team-open: $made/1 is skipped: it holds files but is no worktree of $primary"
  # With /2 held too, the walk goes on past both listed slots to /3, still naming /1 once.
  run_bin -0 --separate-stderr team-open proj feature feat third "Third"
  assert_equal "$(jq -r .worktree <<<"$output")" "$made/3"
  assert_equal "$(grep 'is skipped' <<<"$stderr")" \
    "team-open: $made/1 is skipped: it holds files but is no worktree of $primary"
}

@test "a half-open task in an on-demand worktree is finished there" {
  git -C "${primary:?}" worktree add -q "$slots/1" -b feat/T3-busy origin/main
  git -C "${primary:?}" worktree add -q "$slots/2" -b feat/T4-busy origin/main
  local made=$primary/.claude/worktrees
  thread_refused
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky"
  assert_contains "$stderr" "T1 is half open in $made/1; finish it with: team-open --task T1 proj feature feat flaky Flaky"
  # Another task takes the next number meanwhile.
  run_bin -0 --separate-stderr team-open proj feature feat other "Other"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T2 $made/2"
  run_bin -0 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky"
  assert_equal "$(jq -r .worktree <<<"$output")" "$made/1"
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "5"
}

@test "the task's branch checked out outside the slots is refused" {
  git -C "${primary:?}" worktree add -q "$HOME/elsewhere" -b feat/T4-x origin/main
  run_bin -1 team-open --task T4 proj feature feat x "X"
  assert_contains "$output" "feat/T4-x is checked out in $HOME/elsewhere, which is not one of proj's slots"
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
}

@test "a task directory git does not ignore is refused and the slot removed again" {
  git -C "${primary:?}" rm -q .gitignore
  git -C "${primary:?}" commit -q -m "chore: stop ignoring scratch"
  git -C "${primary:?}" push -q origin main
  run_bin -1 team-open proj feature feat leak "Leak"
  assert_contains "$output" "git does not ignore .scratch/task in proj"
  [[ ! -e $slots/1 ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  run git -C "${primary:?}" branch --list 'feat/T1-leak'
  assert_equal "$output" ""
  [[ ! -e $TEAM_HOME/tasks/T1 ]]
  assert_equal "$(thread_opens)" ""
}

@test "re-running with --task after the thread failed finishes the task in the same slot" {
  thread_refused
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky Discord"
  assert_contains "$stderr" "door-discord could not do the opening of T1's thread: Discord refused POST channels/1562486564871995482/threads (403 Forbidden): Missing Access"
  assert_contains "$stderr" "T1 is half open in $slots/1; finish it with: team-open --task T1 proj feature feat flaky Flaky\\ Discord"
  assert_equal "$(git -C "${slots:?}/1" rev-parse --abbrev-ref HEAD)" "feat/T1-flaky"
  echo "# T1: edited before the retry" >"$TEAM_HOME/tasks/T1/plan.md"
  advance_origin "moved on" >/dev/null
  local start
  start=$(git -C "${slots:?}/1" rev-parse HEAD)

  run_bin -0 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky Discord"
  assert_equal "$(jq -r '"\(.worktree) \(.thread) \(.base_sha)"' <<<"$output")" "$slots/1 1563000000000000001 $start"
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
  [[ ! -e $slots/2 ]]
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "# T1: edited before the retry"
  assert_equal "$(thread_opens | wc -l)" "2"
  assert_equal "$(events conversation | wc -l)" "1"
  assert_equal "$(events opened | jq -r '"\(.worktree) \(.base_sha)"')" "$slots/1 $start"
}

@test "a half-open task's slot whose .git file names another git directory is refused, and not taken" {
  thread_refused
  run_bin -1 team-open proj feature feat flaky "Flaky"
  local slot=$slots/1 gitdir
  gitdir=$(sed -n 's/^gitdir: //p' "$slot/.git")
  redirect_worktree_git "$slot"
  git -C "${slot:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"

  run_bin -1 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky"
  local why="$slot/.git names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $gitdir; restore it by hand"
  why+=" once you know why it changed: move it aside and write the one line \"gitdir: $gitdir\" to $slot/.git"
  assert_contains "$stderr" "team-open: $why, so team-open does not take it"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
  assert_equal "$(thread_opens | wc -l)" "1"
  assert_equal "$(events opened)" ""
}

@test "stderr lists the other open tasks in the same project only, with paths on this machine" {
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-22T02:00:00Z","task":"T2","event":"opened","project":"proj","path":"small","type":"fix","title":"Still going","branch":"fix/T2-going","base":"main","base_sha":"abc1234","worktree":"/Users/someone/w/2"}
{"ts":"2026-10-22T02:00:01Z","task":"T3","event":"opened","project":"proj","path":"small","type":"fix","title":"Done now","branch":"fix/T3-done","base":"main","base_sha":"abc1234","worktree":"/w/3"}
{"ts":"2026-10-22T02:00:02Z","task":"T4","event":"opened","project":"other","path":"small","type":"fix","title":"Elsewhere","branch":"fix/T4-x","base":"main","base_sha":"abc1234","worktree":"/w/4"}
{"ts":"2026-10-22T02:00:03Z","task":"T4","event":"worktree-added","project":"proj","branch":"chore/T4-y","base":"main","base_sha":"abc1234","worktree":"/w/5"}
{"ts":"2026-10-22T02:00:04Z","task":"T3","event":"closed","archive":[],"returned":[],"kept":[]}
LEDGER
  run_bin -0 --separate-stderr team-open proj feature feat new "New"
  assert_equal "$(jq -r .task <<<"$output")" "T5"
  assert_equal "$stderr" "$(printf '%s\n' "team-open: other open tasks in proj:" \
    "  T2 fix/T2-going in $HOME/w/2: Still going" "    no branch yet" \
    "  T4 chore/T4-y in /w/5: Elsewhere" "    no branch yet")"
}

@test "under each other open task, stderr lists the files its branch changes against the base" {
  # T2 pushed its branch, then made a commit it has not pushed; T3 has only a local branch;
  # T4 has no branch; T5's branch changes nothing yet. The base then moves on.
  git -C "${primary:?}" branch -q --no-track fix/T3-local origin/main
  git -C "${primary:?}" branch -q --no-track fix/T5-same origin/main
  local clone=$BATS_TEST_TMPDIR/work
  git clone -q "$BATS_TEST_TMPDIR/origin/proj.git" "$clone" 2>/dev/null
  git -C "${clone:?}" switch -q -c fix/T2-pushed
  mkdir -p "$clone/bin" "$clone/docs"
  echo a >"$clone/bin/a" && echo b >"$clone/docs/b"
  git -C "${clone:?}" add bin/a docs/b && git -C "${clone:?}" commit -q -m "fix: a and b"
  git -C "${clone:?}" push -q origin fix/T2-pushed
  git -C "${clone:?}" push -q origin origin/main:refs/heads/fix/T5-same
  git -C "${primary:?}" fetch -q origin "+refs/heads/fix/T2-pushed:refs/heads/fix/T2-pushed"
  git -C "${primary:?}" worktree add -q "$BATS_TEST_TMPDIR/t2" fix/T2-pushed
  echo c >"$BATS_TEST_TMPDIR/t2/unpushed"
  git -C "${BATS_TEST_TMPDIR:?}/t2" add unpushed && git -C "${BATS_TEST_TMPDIR:?}/t2" commit -q -m "fix: unpushed"
  git -C "${primary:?}" worktree add -q "$BATS_TEST_TMPDIR/t3" fix/T3-local
  echo d >"$BATS_TEST_TMPDIR/t3/local"
  git -C "${BATS_TEST_TMPDIR:?}/t3" add local && git -C "${BATS_TEST_TMPDIR:?}/t3" commit -q -m "fix: local"
  git -C "${clone:?}" switch -q main
  echo e >"$clone/base-only" && git -C "${clone:?}" add base-only && git -C "${clone:?}" commit -q -m "feat: base"
  git -C "${clone:?}" push -q origin main
  local base
  base=$(git -C "${clone:?}" rev-parse HEAD)
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-22T02:00:00Z","task":"T2","event":"opened","project":"proj","path":"small","type":"fix","title":"Pushed","branch":"fix/T2-pushed","base":"main","base_sha":"abc1234","worktree":"/w/2"}
{"ts":"2026-10-22T02:00:01Z","task":"T3","event":"opened","project":"proj","path":"small","type":"fix","title":"Local","branch":"fix/T3-local","base":"main","base_sha":"abc1234","worktree":"/w/3"}
{"ts":"2026-10-22T02:00:02Z","task":"T4","event":"opened","project":"proj","path":"small","type":"fix","title":"Not yet","branch":"fix/T4-none","base":"main","base_sha":"abc1234","worktree":"/w/4"}
{"ts":"2026-10-22T02:00:03Z","task":"T5","event":"opened","project":"proj","path":"small","type":"fix","title":"Same","branch":"fix/T5-same","base":"main","base_sha":"abc1234","worktree":"/w/5"}
LEDGER
  run_bin -0 --separate-stderr team-open proj feature feat new "New"
  # The primary checkout follows the moved base before the listing.
  assert_equal "$stderr" "$(printf '%s\n' "team-open: the primary checkout $primary: main fast-forwarded to ${base:0:7}" \
    "team-open: other open tasks in proj:" \
    "  T2 fix/T2-pushed in /w/2: Pushed" "    changes against main (origin's branch):" "      bin/a" "      docs/b" \
    "  T3 fix/T3-local in /w/3: Local" "    changes against main (the local branch, not pushed):" "      local" \
    "  T4 fix/T4-none in /w/4: Not yet" "    no branch yet" \
    "  T5 fix/T5-same in /w/5: Same" "    no changes against main yet")"
}

@test "the other tasks' local branches are listed when origin cannot be read after the open" {
  git -C "${primary:?}" branch -q --no-track fix/T2-local origin/main
  git -C "${primary:?}" worktree add -q "$BATS_TEST_TMPDIR/t2" fix/T2-local
  echo a >"$BATS_TEST_TMPDIR/t2/a"
  git -C "${BATS_TEST_TMPDIR:?}/t2" add a && git -C "${BATS_TEST_TMPDIR:?}/t2" commit -q -m "fix: a"
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-22T02:00:00Z","task":"T2","event":"opened","project":"proj","path":"small","type":"fix","title":"Local","branch":"fix/T2-local","base":"main","base_sha":"abc1234","worktree":"/w/2"}
LEDGER
  # Origin goes away while the thread is made, after the base was fetched: team conversation open
  # moves it first.
  cat >"$BATS_TEST_TMPDIR/team-cli" <<SH
#!/usr/bin/env bash
[[ \$1 != conversation ]] || mv "$BATS_TEST_TMPDIR/origin/proj.git" "$BATS_TEST_TMPDIR/origin/gone.git" 2>/dev/null || true
exec "$TEAM_CLI" "\$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/team-cli"
  export TEAM_CLI=$BATS_TEST_TMPDIR/team-cli
  run_bin -0 --separate-stderr team-open proj feature feat new "New"
  assert_equal "$(jq -r .task <<<"$output")" "T3"
  assert_contains "$stderr" "team-open: cannot read the other tasks' branches from origin; their local branches are shown"
  assert_contains "$stderr" "$(printf '%s\n' "  T2 fix/T2-local in /w/2: Local" \
    "    changes against main (the local branch, not pushed):" "      a")"
}

@test "the Discord token never reaches the output" {
  run_bin -0 team-open proj feature feat secret "Secret"
  [[ $output != *"$FAKE_DISCORD_TOKEN"* ]]
  thread_refused
  run_bin -1 team-open proj feature feat secret-two "Secret"
  [[ $output != *"$FAKE_DISCORD_TOKEN"* ]]
}

@test "the task's branch existing with no worktree is refused" {
  git -C "${primary:?}" branch feat/T6-x origin/main
  run_bin -1 team-open --task T6 proj feature feat x "X"
  assert_contains "$output" "branch feat/T6-x already exists in $primary but no slot holds it"
  [[ ! -e $slots/1 ]]
}

# holding <project> <first> <last>: the open tasks T<first> to T<last> of <project>, each holding
# a worktree in the ledger at ~/elsewhere/<project>/<n>.
holding() {
  local n
  for ((n = $2; n <= $3; n++)); do
    jq -cn --arg task "T$n" --arg p "$1" --arg wt "$HOME/elsewhere/$1/$n" \
      '{ts: "2026-10-29T10:00:00Z", task: $task, event: "opened", project: $p, path: "feature", type: "feat",
        title: "Held", branch: "feat/\($task)-held", base: "main", base_sha: "abc1234", worktree: $wt}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
}

@test "a task opens whatever the machine holds while the level has room for a builder, keeping no admission" {
  holding proj 1 9
  run_bin -0 --separate-stderr team-open proj feature feat tenth "Tenth"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T10 $slots/1"
  [[ $stderr != *"task slot"* && $stderr != *"effective cap"* && $stderr != *room* ]]
  [[ -s $HOME/.local/state/agent-team/capacity/readings.jsonl ]]
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "with no room for a builder a new task exits 75 with team-capacity's reason, claiming no number and taking no worktree" {
  capacity_room $((256 * 1048576)) full
  run_bin -75 --separate-stderr team-open proj feature feat crowded "Crowded"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:builder at full (90%): 0.0 GiB of 0.3 GiB reserved, a builder needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 && ! -e $primary/.claude/worktrees ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
  assert_equal "$(thread_opens)" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  # --task is refused the same way, before its task directory is made.
  run_bin -75 --separate-stderr team-open --task T5 proj feature feat crowded "Crowded"
  assert_contains "$stderr" "team-open: no room to open a task: no room for session:builder at full"
  [[ ! -e $TEAM_HOME/tasks/T5 ]]
  # At level none nothing opens, with the level's own reason.
  capacity_room $((16 * 1073741824)) none
  run_bin -75 --separate-stderr team-open proj feature feat crowded "Crowded"
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:builder: the team is at level none: nothing starts; room comes when Daniel raises the level"
  [[ ! -e $TEAM_HOME/tasks/T1 ]]
  # Room again: it opens, the listed slots held so on demand.
  git -C "${primary:?}" worktree add -q "$slots/1" -b feat/T3-busy origin/main
  git -C "${primary:?}" worktree add -q "$slots/2" -b feat/T4-busy origin/main
  capacity_room $((16 * 1073741824)) full
  run_bin -0 --separate-stderr team-open proj feature feat roomy "Roomy"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T1 $primary/.claude/worktrees/1"
}

@test "with memory free and the cores full a new task exits 75 naming the CPU, claiming nothing, and opens once the load is low" {
  capacity_room $((16 * 1073741824)) full
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin -75 --separate-stderr team-open proj feature feat crowded "Crowded"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:builder: the machine's cores are full: load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more; room comes when the running work eases"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 && ! -e $primary/.claude/worktrees ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  echo '0 6.00 0 1/200 4242' >"$TEAM_LOADAVG"
  run_bin -0 --separate-stderr team-open proj feature feat roomy "Roomy"
  assert_equal "$(jq -r .task <<<"$output")" T1
}

@test "with room for a topic and none for a builder, a feature is refused and a topic opens" {
  topic_discord
  local word
  word=$(topic_word "$TOPIC_THREAD")
  # A builder's learned cost, its sessions' average use, is 2.1 GiB, a topic's its seed, 0.5 GiB.
  capacity_room $((768 * 1048576)) full
  for _ in 1 2 3 4 5; do
    jq -cn '{at: "2026-11-01T09:00:00Z", kind: "session:builder", peak_bytes: (3000 * 1048576),
      mean_bytes: (2000 * 1048576), cpu_seconds: 1, seconds: 60, measure: "footprint"}' \
      >>"$HOME/.local/state/agent-team/capacity/costs.jsonl"
  done
  run_bin -75 --separate-stderr team-open proj feature feat crowded "Crowded"
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:builder at full (90%): 0.0 GiB of 0.8 GiB reserved, a builder needs 2.1 GiB; room comes when the team's work shrinks or the level rises"
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$(jq -r '"\(.task) \(.path)"' <<<"$output")" "T1 topic"
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "with no room for a topic, a topic exits 75 naming session:topic, taking nothing" {
  topic_discord
  local word before
  word=$(topic_word "$TOPIC_THREAD")
  capacity_room $((256 * 1048576)) full
  before=$(taken_state)
  run_bin -75 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:topic at full (90%): 0.0 GiB of 0.3 GiB reserved, a topic needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  assert_equal "$(taken_state)" "$before"
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "each path of the lifecycle table asks for the room of its own kind of session" {
  optimize_discord
  local word path word_args asked=''
  word=$(topic_word "$TOPIC_THREAD")
  # At level none every kind is refused, by its name.
  capacity_room $((16 * 1073741824)) none
  while read -r path; do
    word_args=()
    [[ $path != topic && $path != optimize ]] || word_args=(--daniel "$word" --channel "$TOPIC_THREAD")
    run_bin -75 --separate-stderr team-open "${word_args[@]}" proj "$path" research crowded "Crowded"
    asked+="$path $(sed -nE 's/^team-open: no room to open a task: no room for (session:[a-z]+): .*/\1/p' <<<"$stderr")"$'\n'
  done < <(jq -r '.paths | keys_unsorted[]' "$REPO_ROOT/bin/lib/lifecycle.json")
  # A path the table gains fails here until it is listed with the kind it asks for.
  assert_equal "$asked" "feature session:builder
bug session:builder
small session:builder
research session:planner
retro session:planner
architecture session:planner
memory-review session:planner
queue-audit session:planner
notes-look session:planner
topic session:topic
optimize session:planner
"
}

@test "when team-capacity cannot tell whether a task fits, a new task is refused, exit 1, claiming nothing" {
  capacity_room $((16 * 1073741824)) full
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  printf 'MemTotal:       33554432 kB\n' >"$TEAM_MEMINFO"
  run_bin -1 --separate-stderr team-open proj feature feat blind "Blind"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-open: cannot tell whether a task fits: team-capacity: no reading of the machine's load, so no budget to admit session:builder by: team-capacity sample says why it takes none"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 ]]
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "when capacity.lock stays held, a new task exits 75 saying it cannot tell yet whether a task fits, claiming nothing" {
  capacity_room $((16 * 1073741824)) full
  # team-capacity's wait for capacity.lock running out, as flock -w 120 ends after 2 minutes.
  fails_on_call flock 120
  run_bin -75 --separate-stderr team-open proj feature feat busy "Busy"
  assert_equal "$output" ""
  assert_equal "$stderr" "team-open: cannot tell yet whether a task fits: team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 && ! -e $primary/.claude/worktrees ]]
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
}

@test "with the week at its reserve a new task exits 75, claiming no number and taking no worktree" {
  capacity_room $((16 * 1073741824)) full
  week_resets_in_3_days
  week_reading 96 0 "$RESETS"
  run_bin -75 --separate-stderr team-open proj feature feat crowded "Crowded"
  assert_equal "$stderr" "team-open: no room to open a task: no room for session:builder: the week is at 96%, at its 95% reserve; it resets $RESET"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 && ! -e $primary/.claude/worktrees ]]
}

@test "finishing a half-open task asks for no room" {
  thread_refused
  run_bin -1 team-open proj feature feat flaky "Flaky"
  # At level none, a room check would refuse; none runs, so team-capacity keeps no state at all.
  # The test's teamd serve, whose instance lock is there too, is stopped first, and the next append
  # starts another, whose lock is the one name left; the door's token and log stay.
  teamd_test_stop
  find "${HOME:?}/.local/state/agent-team" -mindepth 1 -maxdepth 1 ! -name doors ! -name door-discord -exec rm -rf {} +
  jq -cn '{ts: (now | floor | todate), mode: "manual", level: "none", by: "Daniel", machine: "home-pc"}' >>"$TEAM_HOME/level.jsonl"
  run_bin -0 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T1 $slots/1"
  assert_equal "$(state_but_teamd)" ""
}

# Run team-open proj twice at once, the first run's `git worktree add` held until the second run
# reaches its own (or 3 seconds pass, as when the second waits on the pool's lock), so the second
# picks its slot while the first has not added one yet. Each run's exit code, stdout and stderr
# land in $BATS_TEST_TMPDIR/race/<n>.{rc,out,err}.
open_two_at_once() {
  local race=$BATS_TEST_TMPDIR/race real_git wrapper n pids=()
  mkdir -p "$race"
  real_git=$(command -v git)
  wrapper=$(shared race-git <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == -C && ${3:-} == worktree && ${4:-} == add ]]; then
  if mkdir "$RACE_DIR/first" 2>/dev/null; then
    for ((i = 0; i < 30; i++)); do
      [[ ! -e $RACE_DIR/second ]] || break
      sleep 0.1
    done
  else
    : >"$RACE_DIR/second"
  fi
fi
exec "$RACE_REAL_GIT" "$@"
EOF
)
  ln -f "$wrapper" "$BATS_TEST_TMPDIR/stubs/git"
  guard_sandbox
  for n in 1 2; do
    RACE_DIR=$race RACE_REAL_GIT=$real_git "$REPO_ROOT/bin/team-open" proj feature feat "race-$n" "Race $n" \
      >"$race/$n.out" 2>"$race/$n.err" &
    pids+=($!)
  done
  for n in 1 2; do
    rc=0
    wait "${pids[n - 1]}" || rc=$?
    echo "$rc" >"$race/$n.rc"
    # Shown only when the test fails, which is when the reason is needed.
    ((rc == 0)) || echo "run $n exited $rc: $(cat "$race/$n.err")" >&2
  done
  rm "$BATS_TEST_TMPDIR/stubs/git"
}

@test "two runs at once for one git pool take its two slots, never the same one" {
  open_two_at_once
  local race=$BATS_TEST_TMPDIR/race
  assert_equal "$(cat "$race/1.rc") $(cat "$race/2.rc")" "0 0"
  assert_equal "$(jq -r .worktree "$race/1.out" "$race/2.out" | sort)" "$(printf '%s\n' "$slots/1" "$slots/2")"
  local n
  for n in 1 2; do
    assert_equal "$(git -C "$(jq -r .worktree "$race/$n.out")" rev-parse --abbrev-ref HEAD)" "$(jq -r .branch "$race/$n.out")"
  done
}

@test "two runs at once for a git pool with one free slot: one takes it, the other the first on-demand worktree" {
  git -C "${primary:?}" worktree add -q "$slots/2" -b feat/T9-busy origin/main
  open_two_at_once
  local race=$BATS_TEST_TMPDIR/race
  assert_equal "$(cat "$race/1.rc") $(cat "$race/2.rc")" "0 0"
  assert_equal "$(jq -r .worktree "$race/1.out" "$race/2.out" | sort)" \
    "$(printf '%s\n' "$primary/.claude/worktrees/1" "$slots/1" | sort)"
  local n
  for n in 1 2; do
    assert_equal "$(git -C "$(jq -r .worktree "$race/$n.out")" rev-parse --abbrev-ref HEAD)" "$(jq -r .branch "$race/$n.out")"
  done
}

@test "a run that waits out the pool's lock exits 75 naming it, and gives the number back" {
  local lock=$primary/.git/team-open-pool.lock fd
  exec {fd}<>"$lock"
  flock -x "$fd"
  TEAM_OPEN_POOL_WAIT_SECONDS=1 run_bin -75 --separate-stderr team-open proj feature feat late "Late"
  exec {fd}>&-
  assert_equal "$stderr" "team-open: another run held the pool lock $lock of $primary for 1 seconds; run this again"
  [[ ! -e $TEAM_HOME/tasks/T1 && ! -e $slots/1 ]]
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "--help names the memory-review path and what it marks" {
  run_bin -0 team-open --help
  assert_contains "$output" "memory-review marks a memory review's task for team memory due"
}

@test "--help names the notes-look path and what it marks" {
  run_bin -0 team-open --help
  assert_contains "$output" "notes-look marks a look's task for team findings look"
}

@test "--help names the queue-audit path and what it marks" {
  run_bin -0 team-open --help
  assert_contains "$output" "queue-audit marks a queue audit's task for team queue audit"
}

@test "--help says a git pool makes its worktrees on demand, that the level bounds new tasks, and what each exit 75 means" {
  run_bin -0 team-open --help
  # Read as one line, so a rewrap of the header never decides this case.
  local help=${output//$'\n'/ }
  assert_contains "$help" "made on demand"
  assert_contains "$help" "a git pool's only exit 75 is its lock"
  assert_contains "$help" "team-capacity admit --kind session:<role> --dry-run"
  assert_contains "$help" "no room to open a task"
  assert_contains "$help" "cannot tell yet whether a task fits"
  [[ $help != *"never refuses an open"* ]]
  [[ $help != *"every slot is taken"* && $help != *"slot lock"* && $help != *"machine's cap"* ]]
}

@test "refused in a worker session, whatever its role and form, before any read; --help and the coordinator are not" {
  worker_refused team-open "opens no task" proj feature feat tooling "The team's own tooling"
  worker_refused team-open "opens no task" --task T7 --add proj fix x
  worker_refused team-open "opens no task" --task T7 --resume proj
  AGENT_TEAM_ROLE=planner run_bin -0 team-open --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-open")"
  AGENT_TEAM_ROLE=coordinator run_bin -0 --separate-stderr team-open proj feature feat tooling "The team's own tooling"
  assert_equal "$(jq -r .task <<<"$output")" T1
}

# Propose <id> for proj and approve it by the coordinator, its body "# <id>", then save the ledger
# as nothing_taken reads it: queued_item <id> <summary> <priority> <size> [<team queue propose
# option>]...
queued_item() {
  printf '# %s\n' "$1" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$1" --project proj --summary "$2" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority "$3" --size "$4" "${@:5}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
}

# Nothing taken since the test began, or since its last queued_item: no task number, slot, thread
# or event.
nothing_taken() {
  [[ -z $(find "$TEAM_HOME/tasks" -mindepth 1 -maxdepth 1 -name 'T*') ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  assert_equal "$(thread_opens | wc -l)" "0"
  if [[ -f $BATS_TEST_TMPDIR/ledger.before ]]; then
    cmp "$BATS_TEST_TMPDIR/ledger.before" "$TEAM_HOME/ledger.jsonl"
  else
    assert_equal "$(wc -c <"$TEAM_HOME/ledger.jsonl")" "0"
  fi
}

# The proposals each task opened, one "<task> <proposal>" line each, in the ledger's order.
taken() {
  jq -r 'select(.event == "proposal-opened") | "\(.task) \(.proposal)"' "$TEAM_HOME/ledger.jsonl"
}

@test "each cause findings look --apply approves is a queue item of its own, and --queued on one takes no other" {
  sed -i 's/^toolkits = \[\]$/toolkits = []\nnotes_look = true/' "$TEAM_HOME/projects.toml"
  opened_task T7
  local at=2026-11-15T10:00:00Z review=$BATS_TEST_TMPDIR/review.md look=$BATS_TEST_TMPDIR/look
  printf '%s\n' '1. **note**, scope `change`: the doc line is wrong.' \
    '2. **note**, scope `change`: a reply is lost.' >"$review"
  jq -cn --arg at "$at" '{ts: $at, task: "T7", event: "review", verdict: "pass",
    head: "abcdef1234567890abcdef1234567890abcdef12", change: [1, 2]}' >>"$TEAM_HOME/ledger.jsonl"
  jq -cn '{ts: "2026-11-15T11:00:00Z", task: "T7", event: "merged", pr: 1, merge: "1", head: "2", by: "daniel"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  run_bin -0 team findings record T7 proj "$at" "$review"
  opened_task T8

  mkdir -p "$look/causes"
  run_bin -0 --separate-stderr team findings look proj --list
  printf '%s\n' "$output" >"$look/list.tsv"
  printf '%s\tpatch\t%s\t-\t-\tit still stands\n' "T7/$at/1" doc-line "T7/$at/2" lost-reply >"$look/rows.tsv"
  printf '%s\tS\tsmall\t3\t-\t%s\n' doc-line 'fix the doc line' lost-reply 'keep the reply' >"$look/causes.tsv"
  printf 'Fix the doc line.\n' >"$look/causes/doc-line.md"
  printf 'Keep the reply.\n' >"$look/causes/lost-reply.md"
  run_bin -0 team findings look proj --apply "$look" --task T8

  run_bin -0 team queue list
  assert_contains "$output" "proj-notes-doc-line-t8 (proj, priority 3, S, path: small): fix the doc line"
  assert_contains "$output" "proj-notes-lost-reply-t8 (proj, priority 3, S, path: small): keep the reply"
  run_bin -0 --separate-stderr team-open --queued proj-notes-doc-line-t8
  assert_equal "$(taken)" "T9 proj-notes-doc-line-t8"
  run_bin -0 team queue list
  assert_contains "$output" "proj-notes-lost-reply-t8 (proj, priority 3, S, path: small): keep the reply"
}

@test "--queued <id> opens the proposal's task with the arguments it derives, says so in the plan and takes the proposal" {
  queued_item fix-the-sign-in-limit "Fix the sign-in limit" 1 S
  run_bin -0 --separate-stderr team-open --queued fix-the-sign-in-limit
  assert_equal "$(jq -r '[.task, .project, .path, .branch, .title] | join(" ")' <<<"$output")" \
    "T1 proj small fix/T1-fix-the-sign-in-limit Fix the sign-in limit"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "small fix Fix the sign-in limit"
  local plan=$TEAM_HOME/tasks/T1/plan.md
  assert_equal "$(sed -n '/^## Why$/,/^## Scope$/p' "$plan")" "## Why

$(sed -n '/^## Why$/{n;n;p}' "$REPO_ROOT/templates/plan.md")

From the queue: \`fix-the-sign-in-limit\`: Fix the sign-in limit

## Scope"
  assert_equal "$(taken)" "T1 fix-the-sign-in-limit"
  assert_contains "$stderr" "team-open: took fix-the-sign-in-limit for T1"
  run_bin -0 team-log --check
}

@test "a notes_look project's review gives a user notes proposal that --queued opens after the merge, and one that waits for the notes look" {
  sed -i 's/^toolkits = \[\]$/toolkits = []\nnotes_look = true/' "$TEAM_HOME/projects.toml"
  opened_task T7
  local at=2026-11-15T10:00:00Z review=$BATS_TEST_TMPDIR/review.md
  cat >"$review" <<'MD'
3. **note**, scope `change`: a user would hit this.

5. **note**, scope `change`: a plain note.

7. **note**, scope `change`: a design note.
MD
  jq -cn --arg at "$at" '{ts: $at, task: "T7", event: "review", verdict: "pass",
    head: "abcdef1234567890abcdef1234567890abcdef12", change: [3, 5, 7], design: [7], user: [3]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  run_bin -0 --separate-stderr team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-user-notes
recorded notes 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"
  assert_equal "$(events finding-recorded | jq -c '[.proposal, .design, .user]')" '["proj-t7-user-notes",false,true]
["proj-t7-review-notes",false,null]
["proj-t7-review-notes",true,null]'
  run_bin -0 team findings list
  assert_contains "$output" "T7/$at/3 kept"
  assert_contains "$output" "(change, user) in proj-t7-user-notes"
  assert_contains "$output" "T7/$at/5 pending (change) in proj-t7-review-notes"
  assert_contains "$output" "T7/$at/7 pending (change, design) in proj-t7-review-notes"
  run_bin -0 team queue list
  assert_contains "$output" "proj-t7-user-notes (proj, priority 2, S): proj: T7's user notes, faults a user would hit that its reviews left; waits for T7 merged after $at"
  assert_contains "$output" "proj: T7's review notes, the plain notes its PR merged with, for a follow-up; waits for T7 merged, the next notes look"
  jq -cn '{ts: "2026-11-15T11:00:00Z", task: "T7", event: "merged", pr: 1, merge: "1", head: "2", by: "daniel"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  run_bin -0 team queue list
  assert_contains "$output" "1. proj-t7-user-notes (proj, priority 2, S):"
  assert_contains "$output" "waits for the next notes look"
  run_bin -0 --separate-stderr team-open --queued proj-t7-user-notes
  assert_equal "$(taken)" "T8 proj-t7-user-notes"
  run_bin -0 team queue list
  assert_contains "$output" "- proj-t7-review-notes (proj, priority 3, S):"
  assert_contains "$output" "waits for the next notes look"
}

# Propose <id> for proj with the body text $2 and the team queue propose options after it, approve
# it by the coordinator and save the ledger as nothing_taken reads it.
queued_body() {
  printf '%s\n' "$2" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$1" --project proj --summary "A read-only review" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority 2 "${@:3}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
}

@test "--queued opens a proposal that carries its path on that path, a research one on research with the type research" {
  queued_body design-review 'A `research`-path task in proj, read-only.' --size S --path research
  run_bin -0 --separate-stderr team-open --queued design-review
  assert_equal "$(jq -r '[.task, .path, .branch, .title] | join(" ")' <<<"$output")" \
    "T1 research research/T1-design-review A read-only review"
  assert_equal "$(events opened | jq -r '[.path, .type] | join(" ")')" "research research"
  queued_body bug-item 'Fix it.' --size M --path bug
  run_bin -0 --separate-stderr team-open --queued bug-item
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "bug fix/T2-bug-item"
  # The path amended in is the one taken; amended away, the size's.
  queued_body feature-item 'Build it.' --size S
  run_bin -0 team queue amend feature-item --path feature
  run_bin -0 --separate-stderr team-open --queued feature-item
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "feature feat/T3-feature-item"
  queued_body cleared-item 'Fix it.' --size S --path research
  run_bin -0 team queue amend cleared-item --path=
  run_bin -0 --separate-stderr team-open --queued cleared-item
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "small fix/T4-cleared-item"
}

@test "--queued refuses a proposal with no path whose body names a research task, telling to pass the path, before anything is taken; a path or every argument opens it" {
  queued_body asks-research 'Wanted: a research task in proj, read-only.' --size S
  run_bin -1 --separate-stderr team-open --queued asks-research
  assert_equal "$stderr" "team-open: asks-research's body names a research task and it carries no path, so the size would pick small: pass the path (team queue amend asks-research --path research, or --path feature for a build), or give every argument: team-open --queued asks-research <project> <path> <type> <slug> <title...>"
  nothing_taken
  queued_body asks-research-path 'Wanted: a `research`-path task in proj.' --size M
  run_bin -1 --separate-stderr team-open --queued asks-research-path
  assert_contains "$stderr" "asks-research-path's body names a research task and it carries no path"
  nothing_taken
  # Given every argument, the body is not read.
  run_bin -0 --separate-stderr team-open --queued asks-research proj research research given-slug "Given"
  assert_equal "$(jq -r '[.path, .branch] | join(" ")' <<<"$output")" "research research/T1-given-slug"
  # A path, even a feature one, settles it.
  run_bin -0 team queue amend asks-research-path --path feature
  run_bin -0 --separate-stderr team-open --queued asks-research-path
  assert_equal "$(jq -r .path <<<"$output")" feature
  # A body that does not name one opens as before.
  queued_body plain 'Research into the market is not a task here.' --size S
  run_bin -0 --separate-stderr team-open --queued plain
  assert_equal "$(jq -r .path <<<"$output")" small
}

@test "--queued <id> takes path feature and type feat for sizes M and L, a long id's slug cut at its last dash" {
  # 41 characters, the 41st no "-": cut to 40 at its last "-" within them, so "-setup" goes.
  queued_item queue-priority-and-diagnosis-of-the-setup "Medium" 2 M
  run_bin -0 --separate-stderr team-open --queued queue-priority-and-diagnosis-of-the-setup
  assert_equal "$(jq -r '[.path, .branch, .title] | join(" ")' <<<"$output")" \
    "feature feat/T1-queue-priority-and-diagnosis-of-the Medium"
  # A "-" as the 41st character cuts at 40, keeping the whole word before it.
  queued_item queue-priority-and-diagnosis-of-the-abcd-ef "Large" 2 L
  run_bin -0 --separate-stderr team-open --queued queue-priority-and-diagnosis-of-the-abcd-ef
  assert_equal "$(jq -r '[.path, .branch, .title] | join(" ")' <<<"$output")" \
    "feature feat/T2-queue-priority-and-diagnosis-of-the-abcd Large"
}

@test "--queued with every argument takes them as given, and --task and --story combine with both forms" {
  backlog_story proj E40-history/F01-the-markets/S02-every-write.md E40/F01/S02
  queued_item given "Given" 2 S
  run_bin -0 --separate-stderr team-open --task T13 --story E40/F01/S02 --queued given proj bug fix own-slug "Its own title"
  assert_equal "$(jq -r '[.task, .path, .branch, .title, .story] | join(" ")' <<<"$output")" \
    "T13 bug fix/T13-own-slug Its own title E40/F01/S02"
  queued_item short "Short" 2 M
  run_bin -0 --separate-stderr team-open --queued short --task T14 --story E40/F01/S02
  assert_equal "$(jq -r '[.task, .path, .branch, .story] | join(" ")' <<<"$output")" "T14 feature feat/T14-short E40/F01/S02"
  assert_equal "$(taken)" "T13 given
T14 short"
}

@test "--queued on a review-notes proposal takes every other ready review-notes proposal of its project with it, and nothing more on another proposal" {
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[other]
repo = "owner/other"
path = "projects/other"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[other.pool]
provider = "git"
slots = ["slots/other/1"]
TOML
  scan_values_empty
  queued_item proj-t1-review-notes "First notes" 3 S --kind review-notes
  queued_item proj-t2-review-notes-2 "Second notes" 4 S --kind review-notes
  queued_item proj-t3-review-notes "Waiting notes" 3 S --kind review-notes --after 2999-01-01
  queued_item proj-t5-review-notes "Held notes" 3 S --kind review-notes --waits "Daniel's word"
  printf '# other-t4-review-notes\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose other-t4-review-notes --project other --summary "Another project's notes" \
    --body "$BATS_TEST_TMPDIR/body.md" --priority 3 --size S --kind review-notes
  run_bin -0 team queue approve other-t4-review-notes --by coordinator --reason "a test's"
  queued_item review-notes-tool "No notes proposal" 1 S

  # A proposal that is no review-notes one takes nothing with it.
  run_bin -0 --separate-stderr team-open --queued review-notes-tool
  assert_equal "$(taken)" "T1 review-notes-tool"

  run_bin -0 --separate-stderr team-open --queued proj-t1-review-notes
  assert_equal "$(jq -r .task <<<"$output")" "T2"
  assert_contains "$stderr" "team-open: took proj-t1-review-notes for T2
team-open: took proj-t2-review-notes-2 for T2"
  assert_equal "$(grep '^From the queue:' "$TEAM_HOME/tasks/T2/plan.md")" \
    "From the queue: \`proj-t1-review-notes\`: First notes
From the queue: \`proj-t2-review-notes-2\`: Second notes"
  assert_equal "$(taken)" "T1 review-notes-tool
T2 proj-t1-review-notes
T2 proj-t2-review-notes-2"
}

@test "--queued refuses a proposal that is not ready, and a project that is not the proposal's, before anything is taken" {
  opened_task T4
  teamd_test_stop
  queued_item ready "Ready" 2 S
  queued_item unranked "Unranked" 2 S --after never-was
  queued_item waiting "Waiting" 2 S --after "T4 merged, 2999-01-01" --waits "Daniel's word"
  queued_item opened "Opened" 2 S
  queued_item bundle "Bundle" 2 M --takes taken
  queued_item taken "Taken" 2 S
  queued_item dropped "Dropped" 2 S
  printf '# unapproved\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose unapproved --project proj --summary "Unapproved" --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue drop dropped --reason "a test's"
  run_bin -0 team queue take T4 opened
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  run_bin -1 --separate-stderr team-open --queued gone
  assert_equal "$stderr" "team-open: gone is not queued (team queue list)"
  run_bin -1 --separate-stderr team-open --queued dropped
  assert_equal "$stderr" "team-open: dropped is not queued (team queue list)"
  run_bin -1 --separate-stderr team-open --queued unranked
  assert_equal "$stderr" "team-open: unranked is unranked: after names never-was, which was never proposed; fix it first (team queue check names it)"
  run_bin -1 --separate-stderr team-open --queued taken
  assert_equal "$stderr" "team-open: taken is taken by bundle: open its taker instead"
  run_bin -1 --separate-stderr team-open --queued ready other feature feat ready "Ready"
  assert_equal "$stderr" "team-open: ready is proj's, not other's"
  run_bin -1 --separate-stderr team-open --queued waiting
  assert_equal "$stderr" "team-open: waiting waits for Daniel's word, T4 merged, 2999-01-01; open it without --queued and link it with team queue take when that is meant"
  run_bin -1 --separate-stderr team-open --queued unapproved
  assert_equal "$stderr" "team-open: unapproved waits for its approval; open it without --queued and link it with team queue take when that is meant"
  run_bin -1 --separate-stderr team-open --queued opened
  assert_equal "$stderr" "team-open: opened is opened by T4, which builds it"
  nothing_taken
}

@test "--queued refuses a derived slug that is no valid one, naming the form with every argument, before anything is taken" {
  queued_item Big_Item "Big" 2 S
  run_bin -1 --separate-stderr team-open --queued Big_Item
  assert_equal "$stderr" "team-open: the slug \"Big_Item\" from Big_Item is not lower-case kebab case of at most 40 characters; give every argument: team-open --queued Big_Item <project> <path> <type> <slug> <title...>"
  nothing_taken
  run_bin -0 team-open --queued Big_Item proj small fix big-item "Big"
  assert_equal "$(taken)" "T1 Big_Item"
}

@test "a slug a worker Bash deny rule matches is refused, naming the rule and a slug without the word, before anything is taken; a clean one opens as before" {
  local refused='team-open: the worker deny rule Bash(*agent-team-proto*) (settings/worker.json) matches a command naming'
  local every='so its workers would be refused every such call, the push included'
  run_bin -1 --separate-stderr team-open proj small fix agent-team-proto-x "Proto"
  assert_equal "$stderr" "$refused the branch fix/T<n>-agent-team-proto-x, $every; give a slug without it, such as \"x\""
  assert_equal "$output" ""
  # --add too, whose task is not read first.
  run_bin -1 --separate-stderr team-open --task T7 --add proj fix switch-agent-team-proto-flake
  assert_equal "$stderr" "$refused the branch fix/T7-switch-agent-team-proto-flake, $every; give a slug without it, such as \"switch-flake\""
  # A word left in the slug by the first removal is removed too, and a slug that is only the word
  # has no suggestion.
  run_bin -1 --separate-stderr team-open proj small fix agent-agent-team-prototeam-proto-end "Twice"
  assert_contains "$stderr" '; give a slug without it, such as "end"'
  run_bin -1 --separate-stderr team-open proj small fix agent-team-proto "Only"
  assert_equal "$stderr" "$refused the branch fix/T<n>-agent-team-proto, $every; give another slug"
  nothing_taken
  # Part of the word is no match.
  run_bin -0 --separate-stderr team-open proj small fix proto-switch-agent-team "Clean"
  assert_equal "$(jq -r .branch <<<"$output")" fix/T1-proto-switch-agent-team
}

@test "every role's deny rules count, matched as Claude Code matches them; one that refuses a call whatever it names refuses no slug, and settings that do not read refuse the open" {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$REPO_ROOT/templates" "$CODE_CHECKOUT/"
  local reviewer=$CODE_CHECKOUT/settings/reviewer.json
  jq '.permissions.deny += ["Bash(git push *)", "Bash(git push -u origin *-lease)", "Bash(git ls-remote origin refs/heads/fix/T7-bare *)",
    "Bash(*plain\\**)"]' "$reviewer" >"$reviewer.new"
  mv "$reviewer.new" "$reviewer"
  # A rule anchored at both ends: the branch's push ends in -lease.
  run_bin -1 --separate-stderr team-open proj small fix drop-lease "Drop"
  assert_contains "$stderr" 'the worker deny rule Bash(git push -u origin *-lease) (settings/reviewer.json) matches'
  assert_contains "$stderr" '; give a slug without it, such as "drop"'
  # A rule whose one * ends it after a space matches the command with nothing there.
  run_bin -1 --separate-stderr team-open --task T7 --add proj fix bare
  assert_contains "$stderr" 'the worker deny rule Bash(git ls-remote origin refs/heads/fix/T7-bare *) (settings/reviewer.json) matches'
  nothing_taken
  # A rule that matches the task's own number is not answered with the slug it refused.
  jq '.permissions.deny += ["Bash(*T7-numbered*)"]' "$reviewer" >"$reviewer.new"
  mv "$reviewer.new" "$reviewer"
  run_bin -1 --separate-stderr team-open --task T7 --add proj fix numbered
  assert_contains "$stderr" 'the worker deny rule Bash(*T7-numbered*) (settings/reviewer.json) matches'
  assert_contains "$stderr" '; give another slug'
  # A task's workers get worker.json and their role's rules: a topic's rules count for a topic
  # alone, and the other roles' for every other task.
  local topic=$CODE_CHECKOUT/settings/topic.json
  jq '.permissions.deny += ["Bash(*talk-only*)"]' "$topic" >"$topic.new"
  mv "$topic.new" "$topic"
  run_bin -1 --separate-stderr team-open --daniel 1 --channel 2 proj topic research talk-only-x "Talk"
  assert_contains "$stderr" 'the worker deny rule Bash(*talk-only*) (settings/topic.json) matches'
  nothing_taken
  # The reviewer's rule is no topic's: this open goes on to read Daniel's message.
  run_bin -1 --separate-stderr team-open --daniel 1 --channel 2 proj topic research drop-lease "Talk"
  assert_contains "$stderr" "Discord message 1 in channel 2"
  # \* is a literal asterisk, and a rule refusing every push is not the slug's doing.
  run_bin -0 --separate-stderr team-open proj small fix plain "Plain"
  assert_equal "$(jq -r .branch <<<"$output")" fix/T1-plain
  run_bin -0 --separate-stderr team-open proj small fix talk-only "Talk"
  assert_equal "$(jq -r .branch <<<"$output")" fix/T2-talk-only
  # The ops session is a task's worker too.
  local ops=$CODE_CHECKOUT/settings/ops.json
  jq '.permissions.deny += ["Bash(*ops-only*)"]' "$ops" >"$ops.new"
  mv "$ops.new" "$ops"
  run_bin -1 --separate-stderr team-open proj small fix ops-only-x "Ops"
  assert_contains "$stderr" 'the worker deny rule Bash(*ops-only*) (settings/ops.json) matches'
  printf '{' >"$reviewer"
  run_bin -1 --separate-stderr team-open proj small fix other "Other"
  assert_contains "$stderr" "team-open: cannot read the workers' deny rules in $CODE_CHECKOUT/settings"
  assert_equal "$(events opened | wc -l)" 2
}

@test "a take that fails after the open is one line on stderr naming the command, and the open succeeds" {
  queued_item take-refused "Take refused" 2 S
  # A code checkout whose team refuses the take and runs every other call as this checkout's does.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$REPO_ROOT/templates" "$CODE_CHECKOUT/"
  rm "$CODE_CHECKOUT/bin/team"
  printf '#!/bin/sh\nif [ "$1 $2" = "queue take" ]; then echo "refused by the test" >&2; exit 1; fi\nexec %q "$@"\n' \
    "$REPO_ROOT/bin/team" >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  run_bin -0 --separate-stderr team-open --queued take-refused
  assert_equal "$(jq -r .task <<<"$output")" "T1"
  assert_equal "$(grep -c 'team queue take' <<<"$stderr")" "1"
  assert_contains "$stderr" "team-open: team queue take T1 take-refused failed (refused by the test); run it to link the proposal: team queue take T1 take-refused"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "From the queue: \`take-refused\`: Take refused"
  assert_equal "$(taken)" ""
}

@test "a --queued open that fails after the slot is taken names the command that finishes it, --queued kept, and that command takes the proposal" {
  queued_item half-open "Half open" 2 S
  thread_refused
  run_bin -1 --separate-stderr team-open --queued half-open
  assert_contains "$stderr" "T1 is half open in $slots/1; finish it with: team-open --task T1 --queued half-open proj small fix half-open Half\\ open"
  assert_equal "$(taken)" ""

  local finish
  finish=$(sed -n 's/^team-open: T1 is half open in .*; finish it with: //p' <<<"$stderr")
  eval "run_bin -0 --separate-stderr $finish"
  assert_equal "$(jq -r '[.task, .worktree] | join(" ")' <<<"$output")" "T1 $slots/1"
  assert_equal "$(taken)" "T1 half-open"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "From the queue: \`half-open\`: Half open"
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.ready[].proposal]' <<<"$output")" "[]"
}

@test "--queued goes only with a new task, and takes the id alone or every argument" {
  run_bin -2 team-open --queued
  run_bin -2 team-open --queued a.md proj feature feat slug
  assert_contains "$output" "usage: team-open [--task T<n>] [--story E<nn>/F<nn>/S<nn>] [--builder-model <model>] --queued <id> [<project> <path> <type> <slug> <title...>]"
  run_bin -2 team-open --queued a.md --queued b.md
  run_bin -2 team-open --task T1 --queued a.md --add proj feat more
  assert_contains "$output" "--queued goes only with a new task, not with --add, --resume or --ticket"
  run_bin -2 team-open --task T1 --queued a.md --resume proj
  run_bin -2 team-open --task T1 --queued a.md --ticket 01
  assert_equal "$(wc -c <"$TEAM_HOME/ledger.jsonl")" "0"
}

# A topic's word: #assistant, a thread under it and one under another channel, as Discord answers
# them.
TOPIC_ASSISTANT=1570965039278596199
TOPIC_THREAD=1571000000000000001
TOPIC_OTHER=1571000000000000002

# The Discord of a topic's open. team-open's own read of the channel (assistant_place, with the
# bot token) goes to the curl stub: GET channels/<c> answers $DISCORD_STUB_DIR/channel-<c>.json,
# anything else fails as curl -f does on a 404. Daniel's word is read through the door from the
# stub Discord (discord_stub), which answers the same channel files: topic_discord
topic_discord() {
  export TEAM_ASSISTANT_CHANNEL=$TOPIC_ASSISTANT
  stub_script curl <<'STUB'
url=${*: -1}
if [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json"
else
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
STUB
  jq -n --arg id "$TOPIC_THREAD" --arg p "$TOPIC_ASSISTANT" '{id: $id, type: 11, parent_id: $p}' \
    >"$DISCORD_STUB_DIR/channel-$TOPIC_THREAD.json"
  jq -n --arg id "$TOPIC_OTHER" '{id: $id, type: 11, parent_id: "1562486564871995482"}' \
    >"$DISCORD_STUB_DIR/channel-$TOPIC_OTHER.json"
}

# The stub Discord's file of message <id> in channel <channel>: topic_message <channel> <id>
topic_message() {
  echo "$DISCORD_STUB_DIR/message-$1-$2.json"
}

# Print the id of a new message in <channel> by <author> (757, Daniel, by default), sent <seconds>
# ago (60 by default), whose id holds that time as Discord's ids do:
# topic_word [--author <id>] [--ago <seconds>] <channel>
topic_word() {
  local author=757 ago=60 n ms id
  while [[ $1 == --* ]]; do
    case $1 in
      --author) author=$2 ;;
      --ago) ago=$2 ;;
    esac
    shift 2
  done
  n=$(($(cat "$DISCORD_STUB_DIR/count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$DISCORD_STUB_DIR/count"
  ms=$(($(date +%s%3N) - ago * 1000))
  id=$((((ms - 1420070400000) << 22) | n))
  jq -n --arg c "$1" --arg id "$id" --arg a "$author" \
    '{id: $id, channel_id: $c, content: "Open a topic on the checklist.", author: {id: $a, username: "daniel"}, edited_timestamp: null}' \
    >"$(topic_message "$1" "$id")"
  echo "$id"
}

# What an open takes: the task directories, the ledger and the primary checkout's worktrees.
taken_state() {
  ls "$TEAM_HOME/tasks" 2>/dev/null || true
  cat "$TEAM_HOME/ledger.jsonl" 2>/dev/null || true
  git -C "${primary:?}" worktree list --porcelain
}

# Log open topic task <task>, opened on message <id>: topic_open_logged <task> <id>
topic_open_logged() {
  jq -cn --arg task "$1" --arg m "$2" --arg c "$TOPIC_ASSISTANT" '{ts: "2026-11-24T00:00:00Z", task: $task, event: "opened",
    project: "proj", path: "topic", type: "research", title: "A topic", branch: "research/\($task)-a-topic", base: "main",
    base_sha: "0123456", worktree: "/w/\($task)", message: $m, channel: $c}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "a topic opens on Daniel's word with no thread under #coordinator and no plan, its word on opened" {
  topic_discord
  local word worktree=$slots/1 base_sha
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research release-checklist "The release checklist"
  base_sha=$(git -C "${primary:?}" rev-parse origin/main)
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg wt "$worktree" --arg sha "$base_sha" --arg home "$TEAM_HOME" \
    --arg m "$word" --arg c "$TOPIC_THREAD" '{
    task: "T1", project: "proj", path: "topic", title: "The release checklist",
    branch: "research/T1-release-checklist", base: "main", base_sha: $sha, worktree: $wt,
    task_dir: "\($wt)/.scratch/task", plan: "\($home)/tasks/T1/plan.md", builder_model: "default",
    message: $m, channel: $c}')"
  assert_equal "$(events opened | jq -c '{path, type, message, channel}')" \
    "{\"path\":\"topic\",\"type\":\"research\",\"message\":{\"door\":\"discord\",\"id\":\"$word\"},\"channel\":{\"door\":\"discord\",\"id\":\"$TOPIC_THREAD\"}}"
  # No thread: no thread opened or POST to Discord, no thread event, and team-open's plan left to
  # team-topic open.
  assert_equal "$(events conversation)" ""
  assert_equal "$(thread_opens)" ""
  [[ $(stub_calls curl) != *POST* ]]
  [[ ! -e $TEAM_HOME/tasks/T1/plan.md ]]
  # The word is read from Discord: the thread's parent by team-open, then the message in it through
  # the door, never with the bot token by team-open.
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "https://discord.com/api/v10/channels/$TOPIC_THREAD"
  assert_equal "$(message_reads)" "$TOPIC_THREAD $word"
  run_bin -0 team-log --check
  # In #assistant itself too, its channel known without asking Discord.
  word=$(topic_word "$TOPIC_ASSISTANT")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_ASSISTANT" proj topic research toolkits "Toolkits"
  assert_equal "$(jq -r '"\(.task) \(.channel)"' <<<"$output")" "T2 $TOPIC_ASSISTANT"
}

@test "the topic path needs Daniel's word, which goes with no other path, nor --queued or another type" {
  topic_discord
  local word before
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -2 --separate-stderr team-open proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: a topic needs Daniel's message asking for it: usage: team-open [--task T<n>] --daniel <message id> --channel <channel id> <project> topic research <slug> <title...>"
  run_bin -2 --separate-stderr team-open --daniel "$word" proj topic research ingest "Ingest"
  assert_contains "$stderr" "a topic needs Daniel's message asking for it"
  run_bin -2 --separate-stderr team-open --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_contains "$stderr" "a topic needs Daniel's message asking for it"
  run_bin -2 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj feature feat ingest "Ingest"
  assert_equal "$stderr" "team-open: --daniel and --channel go only with the paths topic and optimize: usage: team-open [--task T<n>] --daniel <message id> --channel <channel id> <project> topic research <slug> <title...>, or usage: team-open [--task T<n>] --daniel <message id> --channel <channel id> <project> optimize <type> <slug> <title...>"
  run_bin -2 --separate-stderr team-open --daniel "$word" proj research research ingest "Ingest"
  assert_contains "$stderr" "--daniel and --channel go only with the paths topic and optimize"
  run_bin -2 --separate-stderr team-open --task T7 --daniel "$word" --channel "$TOPIC_THREAD" --add proj research more
  assert_contains "$stderr" "--daniel and --channel go only with the paths topic and optimize"
  run_bin -2 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic feat ingest "Ingest"
  assert_equal "$stderr" "team-open: a topic's type is research, got 'feat'"
  run_bin -2 --separate-stderr team-open --daniel abc --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: --daniel needs a Discord id, got 'abc'"
  queued_item ingest "Ingest" 2 M
  before=$(taken_state)
  run_bin -2 --separate-stderr team-open --queued ingest --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: a topic opens on Daniel's word alone, with team-topic open"
  assert_equal "$(taken_state)" "$before"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(message_reads)" ""
}

@test "a word not Daniel's, edited, outside #assistant and its threads, over an hour old or used is refused before anything is taken" {
  topic_discord
  local word before
  before=$(taken_state)
  word=$(topic_word --author 999 "$TOPIC_THREAD")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: message $word is not Daniel's: its author is daniel (999)"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_THREAD")
  jq '.edited_timestamp = "2026-11-24T10:05:00+00:00"' "$(topic_message "$TOPIC_THREAD" "$word")" >"$DISCORD_STUB_DIR/edited.json"
  mv "$DISCORD_STUB_DIR/edited.json" "$(topic_message "$TOPIC_THREAD" "$word")"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: message $word was edited, so it is not the text Daniel sent; ask for the word again in a new message"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_OTHER")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_OTHER" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_OTHER cannot open a topic: channel $TOPIC_OTHER is neither #assistant ($TOPIC_ASSISTANT) nor a thread under it, so Daniel's word there is not for the assistant"
  word=$(topic_word 1562486564871995482)
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel 1562486564871995482 proj topic research ingest "Ingest"
  assert_contains "$stderr" "cannot open a topic: channel 1562486564871995482 cannot be read from Discord, so it is not known to be under #assistant"
  word=$(topic_word "$TOPIC_THREAD")
  rm "$(topic_message "$TOPIC_THREAD" "$word")"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: message $word is not in #assistant or a conversation under it"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word --ago 3700 "$TOPIC_THREAD")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_contains "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD was sent at "
  assert_contains "$stderr" ", more than 60 minutes before this open, the limit for a topic's request: ask Daniel for a new message"
  # The age is read from the id, before Discord's message is.
  [[ $(message_reads) != *" $word"* ]]
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_THREAD")
  topic_open_logged T4 "$word"
  echo '{"ts":"2026-11-24T00:00:01Z","task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(taken_state)
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: message $word already opened T4"
  assert_equal "$(taken_state)" "$before"
}

@test "a third open topic is refused with the cap's line, a closed one not counted, and no other path capped" {
  topic_discord
  local word before
  topic_open_logged T3 1571000000000000301
  topic_open_logged T5 1571000000000000302
  word=$(topic_word "$TOPIC_THREAD")
  before=$(taken_state)
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: two topic sessions are open (T3, T5), the most at once; close one with team-topic close first"
  assert_equal "$(taken_state)" "$before"
  run_bin -0 --separate-stderr team-open proj feature feat other "Other"
  echo '{"ts":"2026-11-24T00:00:01Z","task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$(jq -r '"\(.task) \(.path)"' <<<"$output")" "T7 topic"
  # A task whose latest opened is of another path is no topic, as is_topic reads it everywhere, so
  # T3 opened again as a feature task frees its place.
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research more "More"
  assert_contains "$stderr" "two topic sessions are open (T3, T7)"
  jq -cn '{ts: "2026-11-24T00:00:02Z", task: "T3", event: "opened", project: "proj", path: "feature", type: "feat",
    title: "A topic", branch: "feat/T3-a-topic", base: "main", base_sha: "0123456", worktree: "/w/T3"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research more "More"
  assert_equal "$(jq -r .path <<<"$output")" "topic"
}

@test "two topic opens at once with one place left: one opens, the other is refused with the cap's line" {
  topic_discord
  local first second pid_a pid_b status_a=0 status_b=0
  topic_open_logged T3 1571000000000000301
  first=$(topic_word "$TOPIC_THREAD")
  second=$(topic_word "$TOPIC_ASSISTANT")
  "$REPO_ROOT/bin/team-open" --daniel "$first" --channel "$TOPIC_THREAD" proj topic research first "First" \
    >"$BATS_TEST_TMPDIR/a.out" 2>"$BATS_TEST_TMPDIR/a.err" &
  pid_a=$!
  "$REPO_ROOT/bin/team-open" --daniel "$second" --channel "$TOPIC_ASSISTANT" proj topic research second "Second" \
    >"$BATS_TEST_TMPDIR/b.out" 2>"$BATS_TEST_TMPDIR/b.err" &
  pid_b=$!
  wait "$pid_a" || status_a=$?
  wait "$pid_b" || status_b=$?
  assert_equal "$(printf '%s\n' "$status_a" "$status_b" | sort | paste -sd ' ')" "0 1"
  assert_equal "$(events opened | jq -r 'select(.path == "topic") | .task' | wc -l)" "2"
  assert_contains "$(cat "$BATS_TEST_TMPDIR/a.err" "$BATS_TEST_TMPDIR/b.err")" \
    "cannot open a topic: two topic sessions are open (T3, T"
  run_bin -0 team-log --check
}

@test "a topic open with Daniel's word unreadable exits 75, taking nothing, and opens once it can be read" {
  topic_discord
  local word before
  word=$(topic_word "$TOPIC_THREAD")
  before=$(taken_state)
  mv "$HOME/.claude/channels/discord/access.json" "$BATS_TEST_TMPDIR/access.json"
  run_bin -75 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_contains "$stderr" "cannot read allowFrom"
  assert_equal "$(taken_state)" "$before"
  mv "$BATS_TEST_TMPDIR/access.json" "$HOME/.claude/channels/discord/access.json"
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
}

@test "a topic open waits on the open lock, then exits 75, taking nothing" {
  topic_discord
  local word before held
  word=$(topic_word "$TOPIC_THREAD")
  before=$(taken_state)
  mkdir -p "$HOME/.local/state/agent-team"
  exec {held}<>"$HOME/.local/state/agent-team/topic-open.lock"
  flock -x "$held"
  TEAM_TOPIC_OPEN_WAIT_SECONDS=1 run_bin -75 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  exec {held}>&-
  assert_equal "$stderr" "team-open: another open held ~/.local/state/agent-team/topic-open.lock for 1 seconds; run this again"
  assert_equal "$(taken_state)" "$before"
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
}

@test "a topic left half open says its rerun reads Daniel's word again, so past the hour it needs a new message, which finishes it" {
  topic_discord
  local word new
  word=$(topic_word "$TOPIC_THREAD")
  # The opened append fails once the slot holds the branch: the ledger cannot be written.
  : >>"$TEAM_HOME/ledger.jsonl"
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research release-checklist "The release checklist"
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_contains "$stderr" "team-open: T1 is half open in $slots/1; finish it with: team-open --task T1 --daniel $word --channel $TOPIC_THREAD proj topic research release-checklist The\\ release\\ checklist"
  assert_contains "$stderr" "team-open: that rerun reads Daniel's message $word again, so once it is over an hour old it is refused: ask Daniel for a new message asking for the topic, and give its id and channel to --daniel and --channel"
  assert_equal "$(events opened)" ""
  # A new message of Daniel's finishes it, on the same task and slot.
  new=$(topic_word "$TOPIC_THREAD")
  run_bin -0 --separate-stderr team-open --task T1 --daniel "$new" --channel "$TOPIC_THREAD" proj topic research release-checklist "The release checklist"
  assert_equal "$(jq -r '"\(.task) \(.worktree) \(.message)"' <<<"$output")" "T1 $slots/1 $new"
  assert_equal "$(events opened | jq -r .message.id)" "$new"
}

# An optimize task's word: #coordinator (the stub's default channel for daniel_said and
# TEAM_COORDINATOR_CHANNEL, which a sandbox leaves unset) or #assistant and the threads under it.
OPTIMIZE_COORDINATOR=1562486564871995482

optimize_discord() {
  topic_discord
  export TEAM_COORDINATOR_CHANNEL=$OPTIMIZE_COORDINATOR
}

@test "an optimize task opens in planning on Daniel's word in #assistant's thread, with its plan, thread and the word on opened" {
  optimize_discord
  local word worktree=$slots/1 base_sha
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut-startup "Cut the startup cost"
  base_sha=$(git -C "${primary:?}" rev-parse origin/main)
  assert_equal "$(jq -c 'del(.thread)' <<<"$output")" "$(jq -cn --arg wt "$worktree" --arg sha "$base_sha" --arg home "$TEAM_HOME" \
    --arg m "$word" --arg c "$TOPIC_THREAD" '{
    task: "T1", project: "proj", path: "optimize", title: "Cut the startup cost",
    branch: "perf/T1-cut-startup", base: "main", base_sha: $sha, worktree: $wt,
    task_dir: "\($wt)/.scratch/task", plan: "\($home)/tasks/T1/plan.md", builder_model: "default",
    message: $m, channel: $c}')"
  assert_equal "$(events opened | jq -c '{path, type, message, channel}')" \
    "{\"path\":\"optimize\",\"type\":\"perf\",\"message\":{\"door\":\"discord\",\"id\":\"$word\"},\"channel\":{\"door\":\"discord\",\"id\":\"$TOPIC_THREAD\"}}"
  assert_equal "$(thread_opens | jq -r .parent)" "$OPTIMIZE_COORDINATOR"
  assert_equal "$(message_reads)" "$TOPIC_THREAD $word"
  run_bin -0 team-log --check
  # The plan holds the metric and the proof before Not in scope, none of its sections unfilled.
  local plan=$TEAM_HOME/tasks/T1/plan.md
  assert_equal "$(grep '^## ' "$plan")" "$(printf '%s\n' '## Goal' '## Why' '## Scope' '## Acceptance criteria' '## Metric and cost model' '## Proof' '## Not in scope' '## Disclosure')"
  assert_contains "$(cat "$plan")" "$(cat "$REPO_ROOT/templates/plan-path/optimize.md")

## Not in scope"
  run grep -c '{{' "$plan"
  assert_equal "$output" "0"
}

@test "an optimize task opens on Daniel's word in #coordinator, and the plan of the team's own project has the Rust core after its proof" {
  optimize_discord
  sed -i 's/^\[proj/[agent-team/' "$TEAM_HOME/projects.toml"
  scan_values_empty
  local word
  word=$(topic_word "$OPTIMIZE_COORDINATOR")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$OPTIMIZE_COORDINATOR" agent-team optimize perf cut-startup "Cut the startup cost"
  assert_equal "$(jq -r '"\(.task) \(.path) \(.channel)"' <<<"$output")" "T1 optimize $OPTIMIZE_COORDINATOR"
  assert_equal "$(message_reads)" "$OPTIMIZE_COORDINATOR $word"
  assert_equal "$(grep '^## ' "$TEAM_HOME/tasks/T1/plan.md")" \
    "$(printf '%s\n' '## Goal' '## Why' '## Scope' '## Acceptance criteria' '## Metric and cost model' '## Proof' '## Rust core' '## Not in scope' '## Disclosure')"
  run_bin -0 team-log --check
}

@test "a feature plan holds neither the metric section nor the proof" {
  run_bin -0 team-open proj feature feat plain "Plain"
  run grep -c 'Metric and cost model\|## Proof' "$TEAM_HOME/tasks/T1/plan.md"
  assert_equal "$output" "0"
}

@test "an optimize open without Daniel's message or channel is refused with its usage, taking nothing" {
  optimize_discord
  local word
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -2 --separate-stderr team-open proj optimize perf cut-startup "Cut"
  assert_equal "$stderr" "team-open: an optimize task needs Daniel's message asking for it: usage: team-open [--task T<n>] --daniel <message id> --channel <channel id> <project> optimize <type> <slug> <title...>"
  run_bin -2 --separate-stderr team-open --daniel "$word" proj optimize perf cut-startup "Cut"
  assert_contains "$stderr" "an optimize task needs Daniel's message asking for it"
  run_bin -2 --separate-stderr team-open --channel "$TOPIC_THREAD" proj optimize perf cut-startup "Cut"
  assert_contains "$stderr" "an optimize task needs Daniel's message asking for it"
  assert_equal "$(ls "$TEAM_HOME/tasks" 2>/dev/null)" ""
}

@test "an optimize word not Daniel's, edited, in another channel or used is refused before anything is taken" {
  optimize_discord
  local word before
  before=$(taken_state)
  word=$(topic_word --author 999 "$OPTIMIZE_COORDINATOR")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$OPTIMIZE_COORDINATOR" proj optimize perf cut "Cut"
  assert_equal "$stderr" "team-open: Discord message $word in channel $OPTIMIZE_COORDINATOR cannot open an optimize task: message $word is not Daniel's: its author is daniel (999)"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_THREAD")
  jq '.edited_timestamp = "2026-11-24T10:05:00+00:00"' "$(topic_message "$TOPIC_THREAD" "$word")" >"$DISCORD_STUB_DIR/edited.json"
  mv "$DISCORD_STUB_DIR/edited.json" "$(topic_message "$TOPIC_THREAD" "$word")"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
  assert_contains "$stderr" "cannot open an optimize task: message $word was edited"
  assert_equal "$(taken_state)" "$before"

  # A channel that is neither #coordinator nor under #assistant.
  word=$(topic_word "$TOPIC_OTHER")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_OTHER" proj optimize perf cut "Cut"
  assert_contains "$stderr" "cannot open an optimize task: channel $TOPIC_OTHER is neither #assistant ($TOPIC_ASSISTANT) nor a thread under it"
  assert_equal "$(taken_state)" "$before"

  # The message is not where it was said to be sent.
  word=$(topic_word "$TOPIC_THREAD")
  rm "$(topic_message "$TOPIC_THREAD" "$word")"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
  assert_contains "$stderr" "cannot open an optimize task: message $word is not in"
  assert_equal "$(taken_state)" "$before"

  # A message another task's opened names, here a topic's.
  word=$(topic_word "$TOPIC_THREAD")
  topic_open_logged T4 "$word"
  before=$(taken_state)
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open an optimize task: message $word already opened T4"
  assert_equal "$(taken_state)" "$before"
}

@test "an optimize open with Daniel's word unreadable exits 75, taking nothing, and a word older than an hour is no refusal" {
  optimize_discord
  local word before
  word=$(topic_word --ago 7200 "$TOPIC_THREAD")
  before=$(taken_state)
  mv "$HOME/.claude/channels/discord/access.json" "$BATS_TEST_TMPDIR/access.json"
  run_bin -75 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
  assert_contains "$stderr" "cannot read allowFrom"
  assert_equal "$(taken_state)" "$before"
  mv "$BATS_TEST_TMPDIR/access.json" "$HOME/.claude/channels/discord/access.json"
  # No age limit: a word two hours old opens it.
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
}

@test "an optimize task's worktree made again on this machine with --resume reads no word of Daniel's and refuses nothing" {
  optimize_discord
  local word reads
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut-startup "Cut the startup cost"
  reads=$(message_reads)
  git -C "${primary:?}" worktree remove --force "$slots/1"
  run_bin -0 --separate-stderr team-open --task T1 --resume proj
  assert_equal "$(jq -r '"\(.task) \(.branch)"' <<<"$output")" "T1 perf/T1-cut-startup"
  assert_equal "$(git -C "${slots:?}/1" rev-parse --abbrev-ref HEAD)" "perf/T1-cut-startup"
  assert_equal "$(message_reads)" "$reads"
  [[ $stderr != *"message"* ]]
}

@test "an optimize task counts against no cap of topics, and a topic's cap counts no optimize task" {
  optimize_discord
  local word
  topic_open_logged T3 1571000000000000301
  topic_open_logged T5 1571000000000000302
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut "Cut"
  word=$(topic_word "$TOPIC_THREAD")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_contains "$stderr" "two topic sessions are open (T3, T5)"
}

@test "an optimize task left half open says its rerun reads Daniel's word again, and finishes with it" {
  optimize_discord
  local word
  word=$(topic_word "$TOPIC_THREAD")
  : >>"$TEAM_HOME/ledger.jsonl"
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  # The ledger cannot be written, which an optimize task meets at its thread (a topic has none):
  # exit 75.
  run_bin -75 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut-startup "Cut the startup cost"
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_contains "$stderr" "team-open: T1 is half open in $slots/1; finish it with: team-open --task T1 --daniel $word --channel $TOPIC_THREAD proj optimize perf cut-startup Cut\\ the\\ startup\\ cost"
  assert_contains "$stderr" "that rerun reads Daniel's message $word again"
  [[ $stderr != *"over an hour old"* ]]
  run_bin -0 --separate-stderr team-open --task T1 --daniel "$word" --channel "$TOPIC_THREAD" proj optimize perf cut-startup "Cut the startup cost"
  assert_equal "$(jq -r '"\(.task) \(.worktree)"' <<<"$output")" "T1 $slots/1"
  assert_equal "$(events opened | jq -r .message.id)" "$word"
}
