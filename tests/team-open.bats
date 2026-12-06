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
  stub_reply curl '{"id":"1563000000000000001"}'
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

  assert_equal "$(stub_calls curl | wc -l)" "1"
  assert_equal "$(stub_calls curl | jq -r 'index("-d") as $i | .[$i + 1] | fromjson | .name')" \
    "T1 · proj · The team's own tooling"
  assert_equal "$(events conversation | jq -r .conversation.id)" "1563000000000000001"
  assert_equal "$(events opened | jq -c 'del(.ts, .v, .prev)')" "$(jq -cn --arg wt "$worktree" --arg sha "$base_sha" '{
    task: "T1", event: "opened", project: "proj", path: "feature", type: "feat",
    title: "The team'"'"'s own tooling", branch: "feat/T1-team-tooling", base: "main",
    base_sha: $sha, worktree: $wt}')"
  run_bin -0 team-log --check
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
  # ledger.jq's fold starts it in planning, by bin/lib/lifecycle.json's start.
  assert_equal "$(jq -rs -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; map(select(.task == "T1")) | [lifecycle.path, phase] | join(" ")' \
    "$TEAM_HOME/ledger.jsonl")" "architecture planning"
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
  stub_reply curl '{"id":"1563000000000000002"}'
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
  assert_contains "$stderr" "; the task opens, but its builders launch only once team-models --check passes"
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
  assert_equal "$(stub_calls curl | wc -l)" "1"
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
  assert_contains "$output" "path must be feature, bug, small, research, retro, architecture or topic, got 'hotfix'"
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
  assert_equal "$(stub_calls curl)" ""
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
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky"
  stub_reply curl '{"id":"1563000000000000009"}'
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
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky"
  assert_contains "$stderr" "T1 is half open in $made/1; finish it with: team-open --task T1 proj feature feat flaky Flaky"
  # Another task takes the next number meanwhile.
  stub_reply curl '{"id":"1563000000000000009"}'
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
  assert_equal "$(stub_calls curl)" ""
}

@test "re-running with --task after the thread failed finishes the task in the same slot" {
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 --separate-stderr team-open proj feature feat flaky "Flaky Discord"
  assert_contains "$stderr" "Discord did not return a thread id"
  assert_contains "$stderr" "T1 is half open in $slots/1; finish it with: team-open --task T1 proj feature feat flaky Flaky\\ Discord"
  assert_equal "$(git -C "${slots:?}/1" rev-parse --abbrev-ref HEAD)" "feat/T1-flaky"
  echo "# T1: edited before the retry" >"$TEAM_HOME/tasks/T1/plan.md"
  advance_origin "moved on" >/dev/null
  local start
  start=$(git -C "${slots:?}/1" rev-parse HEAD)

  stub_reply curl '{"id":"1563000000000000009"}'
  run_bin -0 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky Discord"
  assert_equal "$(jq -r '"\(.worktree) \(.thread) \(.base_sha)"' <<<"$output")" "$slots/1 1563000000000000009 $start"
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
  [[ ! -e $slots/2 ]]
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "# T1: edited before the retry"
  assert_equal "$(stub_calls curl | wc -l)" "2"
  assert_equal "$(events conversation | wc -l)" "1"
  assert_equal "$(events opened | jq -r '"\(.worktree) \(.base_sha)"')" "$slots/1 $start"
}

@test "a half-open task's slot whose .git file names another git directory is refused, and not taken" {
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 team-open proj feature feat flaky "Flaky"
  local slot=$slots/1 gitdir
  gitdir=$(sed -n 's/^gitdir: //p' "$slot/.git")
  redirect_worktree_git "$slot"
  git -C "${slot:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"

  stub_reply curl '{"id":"1563000000000000009"}'
  run_bin -1 --separate-stderr team-open --task T1 proj feature feat flaky "Flaky"
  local why="$slot/.git names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $gitdir; restore it by hand"
  why+=" once you know why it changed: move it aside and write the one line \"gitdir: $gitdir\" to $slot/.git"
  assert_contains "$stderr" "team-open: $why, so team-open does not take it"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "2"
  assert_equal "$(stub_calls curl | wc -l)" "1"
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
  # Origin goes away while the thread is made, after the base was fetched.
  cat >"$STUB_FIXTURES/curl.sh" <<FIXTURE
mv "$BATS_TEST_TMPDIR/origin/proj.git" "$BATS_TEST_TMPDIR/origin/gone.git" 2>/dev/null || true
cat "\$STUB_FIXTURES/curl.out"
FIXTURE
  run_bin -0 --separate-stderr team-open proj feature feat new "New"
  assert_equal "$(jq -r .task <<<"$output")" "T3"
  assert_contains "$stderr" "team-open: cannot read the other tasks' branches from origin; their local branches are shown"
  assert_contains "$stderr" "$(printf '%s\n' "  T2 fix/T2-local in /w/2: Local" \
    "    changes against main (the local branch, not pushed):" "      a")"
}

@test "the Discord token never reaches the output" {
  run_bin -0 team-open proj feature feat secret "Secret"
  [[ $output != *"$FAKE_DISCORD_TOKEN"* ]]
  stub_reply curl '' 22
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
  assert_equal "$(stub_calls curl)" ""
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

@test "finishing a half-open task asks for no room" {
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 team-open proj feature feat flaky "Flaky"
  # At level none, a room check would refuse; none runs, so team-capacity keeps no state at all.
  # The test's teamd serve, whose instance lock is there too, is stopped first, and the next append
  # starts another, whose lock is the one name left.
  teamd_test_stop
  rm -rf "${HOME:?}/.local/state/agent-team"
  jq -cn '{ts: (now | floor | todate), mode: "manual", level: "none", by: "Daniel", machine: "home-pc"}' >>"$TEAM_HOME/level.jsonl"
  stub_reply curl '{"id":"1563000000000000009"}'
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

@test "--help says a git pool makes its worktrees on demand, that the level bounds new tasks, and what each exit 75 means" {
  run_bin -0 team-open --help
  assert_contains "$output" "made on demand"
  assert_contains "$output" "a git pool's only exit 75 is its lock"
  assert_contains "$output" "team-capacity admit --kind session:builder --dry-run"
  assert_contains "$output" "no room to open a task"
  assert_contains "$output" "cannot tell yet whether a task fits"
  [[ $output != *"never refuses an open"* ]]
  [[ $output != *"every slot is taken"* && $output != *"slot lock"* && $output != *"machine's cap"* ]]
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

# Write tasks/queued/<name>, a ready item of proj with the front matter lines given after its
# summary, then a title line when <title> is not empty, and make the team home a git checkout
# that ignores the ledger's lock, so team-queue take commits: queued_item <name> <title> [<key>: <value>]...
queued_item() {
  local name=$1 title=$2
  shift 2
  mkdir -p "$TEAM_HOME/tasks/queued"
  { echo ---; echo "summary: the summary of $name"; printf '%s\n' "$@"; echo ---; [[ -z $title ]] || echo "# $title"; } \
    >"$TEAM_HOME/tasks/queued/$name"
  if [[ ! -d $TEAM_HOME/.git ]]; then
    printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
    make_team_home >/dev/null
  fi
}

# Nothing taken since the test began: no task number, slot, thread or event.
nothing_taken() {
  [[ -z $(find "$TEAM_HOME/tasks" -mindepth 1 -maxdepth 1 -name 'T*') ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  assert_equal "$(stub_calls curl | wc -l)" "0"
  assert_equal "$(wc -c <"$TEAM_HOME/ledger.jsonl")" "0"
}

@test "--queued <file> opens the item's task with the arguments it derives, says so in the plan and links the item" {
  queued_item fix-the-sign-in-limit.md "Fix the sign-in limit" "project: proj" "priority: 1" "size: S"
  run_bin -0 --separate-stderr team-open --queued fix-the-sign-in-limit.md
  assert_equal "$(jq -r '[.task, .project, .path, .branch, .title] | join(" ")' <<<"$output")" \
    "T1 proj small fix/T1-fix-the-sign-in-limit Fix the sign-in limit"
  assert_equal "$(events opened | jq -r '[.path, .type, .title] | join(" ")')" "small fix Fix the sign-in limit"
  local plan=$TEAM_HOME/tasks/T1/plan.md
  assert_equal "$(sed -n '/^## Why$/,/^## Scope$/p' "$plan")" "## Why

$(sed -n '/^## Why$/{n;n;p}' "$REPO_ROOT/templates/plan.md")

From the queue: \`tasks/queued/fix-the-sign-in-limit.md\`: the summary of fix-the-sign-in-limit.md

## Scope"
  assert_equal "$(grep '^opened:' "$TEAM_HOME/tasks/queued/fix-the-sign-in-limit.md")" "opened: T1"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: queued take T1"
  assert_contains "$stderr" "team-open: took fix-the-sign-in-limit.md for T1"
  run_bin -0 team-log --check
}

@test "--queued <file> takes path feature and type feat for sizes M and L, a long name's slug cut at its last dash, and the summary for a missing title" {
  # 41 characters, the 41st no "-": cut to 40 at its last "-" within them, so "-setup" goes.
  queued_item queue-priority-and-diagnosis-of-the-setup.md "" "project: proj" "priority: 2" "size: M"
  run_bin -0 --separate-stderr team-open --queued queue-priority-and-diagnosis-of-the-setup.md
  assert_equal "$(jq -r '[.path, .branch, .title] | join(" ")' <<<"$output")" \
    "feature feat/T1-queue-priority-and-diagnosis-of-the the summary of queue-priority-and-diagnosis-of-the-setup.md"
  # A "-" as the 41st character cuts at 40, keeping the whole word before it.
  queued_item queue-priority-and-diagnosis-of-the-abcd-ef.md "Large" "project: proj" "priority: 2" "size: L"
  stub_reply curl '{"id":"1563000000000000002"}'
  run_bin -0 --separate-stderr team-open --queued queue-priority-and-diagnosis-of-the-abcd-ef.md
  assert_equal "$(jq -r '[.path, .branch, .title] | join(" ")' <<<"$output")" \
    "feature feat/T2-queue-priority-and-diagnosis-of-the-abcd Large"
}

@test "--queued with every argument takes them as given, and --task and --story combine with both forms" {
  backlog_story proj E40-history/F01-the-markets/S02-every-write.md E40/F01/S02
  queued_item given.md "Given" "project: proj" "priority: 2" "size: S"
  run_bin -0 --separate-stderr team-open --task T13 --story E40/F01/S02 --queued given.md proj bug fix own-slug "Its own title"
  assert_equal "$(jq -r '[.task, .path, .branch, .title, .story] | join(" ")' <<<"$output")" \
    "T13 bug fix/T13-own-slug Its own title E40/F01/S02"
  assert_equal "$(grep '^opened:' "$TEAM_HOME/tasks/queued/given.md")" "opened: T13"
  queued_item short.md "Short" "project: proj" "priority: 2" "size: M"
  stub_reply curl '{"id":"1563000000000000002"}'
  run_bin -0 --separate-stderr team-open --queued short.md --task T14 --story E40/F01/S02
  assert_equal "$(jq -r '[.task, .path, .branch, .story] | join(" ")' <<<"$output")" "T14 feature feat/T14-short E40/F01/S02"
  assert_equal "$(grep '^opened:' "$TEAM_HOME/tasks/queued/short.md")" "opened: T14"
}

@test "--queued on a review-notes item takes every other ready review-notes item of its project with it, and nothing more on another item" {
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
  queued_item proj-t1-review-notes.md "First notes" "project: proj" "priority: 3" "size: S"
  queued_item proj-t2-review-notes-2.md "Second notes" "project: proj" "priority: 4" "size: S"
  queued_item proj-t3-review-notes.md "Waiting notes" "project: proj" "priority: 3" "size: S" "after: 2999-01-01"
  queued_item proj-t5-review-notes.md "Held notes" "project: proj" "priority: 3" "size: S" "waits: Daniel's word"
  queued_item other-t4-review-notes.md "Another project's notes" "project: other" "priority: 3" "size: S"
  queued_item review-notes-tool.md "No notes item" "project: proj" "priority: 1" "size: S"

  # An item that is no review-notes item takes nothing with it.
  run_bin -0 --separate-stderr team-open --queued review-notes-tool.md
  assert_equal "$(grep -l '^opened:' "$TEAM_HOME"/tasks/queued/*.md)" "$TEAM_HOME/tasks/queued/review-notes-tool.md"

  stub_reply curl '{"id":"1563000000000000002"}'
  run_bin -0 --separate-stderr team-open --queued proj-t1-review-notes.md
  assert_equal "$(jq -r .task <<<"$output")" "T2"
  assert_contains "$stderr" "team-open: took proj-t1-review-notes.md for T2
team-open: took proj-t2-review-notes-2.md for T2"
  assert_equal "$(grep '^From the queue:' "$TEAM_HOME/tasks/T2/plan.md")" \
    "From the queue: \`tasks/queued/proj-t1-review-notes.md\`: the summary of proj-t1-review-notes.md
From the queue: \`tasks/queued/proj-t2-review-notes-2.md\`: the summary of proj-t2-review-notes-2.md"
  assert_equal "$(cd "${TEAM_HOME:?}/tasks/queued" && grep '^opened: T2' ./*.md)" \
    "./proj-t1-review-notes.md:opened: T2
./proj-t2-review-notes-2.md:opened: T2"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: queued take T2"
}

@test "--queued refuses an item that is not ready, and a project that is not the item's, before anything is taken" {
  printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","task":"T4","event":"opened","project":"proj","path":"feature","type":"feat","title":"X","branch":"feat/T4-x","base":"main","base_sha":"0000000000000000000000000000000000000000","worktree":"/w/T4"}' \
    >"$BATS_TEST_TMPDIR/t4.jsonl"
  queued_item ready.md "Ready" "project: proj" "priority: 2" "size: S"
  queued_item unranked.md "Unranked" "project: proj" "priority: 5" "size: S"
  queued_item waiting.md "Waiting" "project: proj" "priority: 2" "size: S" "after: T4 merged, 2999-01-01" "waits: Daniel's word"
  queued_item opened.md "Opened" "project: proj" "priority: 2" "size: S" "opened: T4"
  queued_item bundle.md "Bundle" "project: proj" "priority: 2" "size: M" "takes: taken.md"
  queued_item taken.md "Taken" "project: proj" "priority: 2" "size: S"
  # T4 is only in a copy of the ledger until the refusals that read it, so nothing_taken holds.
  run_bin -1 --separate-stderr team-open --queued gone.md
  assert_equal "$stderr" "team-open: gone.md is not queued (team-queue list)"
  run_bin -1 --separate-stderr team-open --queued index.md
  assert_equal "$stderr" "team-open: index.md is not queued (team-queue list)"
  run_bin -1 --separate-stderr team-open --queued unranked.md
  assert_equal "$stderr" "team-open: unranked.md is unranked: priority \"5\" is not 1, 2, 3 or 4; fix it first (team-queue index --check names it)"
  run_bin -1 --separate-stderr team-open --queued taken.md
  assert_equal "$stderr" "team-open: taken.md is taken by bundle.md: open its taker instead"
  run_bin -1 --separate-stderr team-open --queued ready.md other feature feat ready "Ready"
  assert_equal "$stderr" "team-open: ready.md is proj's, not other's"
  nothing_taken
  cp "$BATS_TEST_TMPDIR/t4.jsonl" "$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-open --queued waiting.md
  assert_equal "$stderr" "team-open: waiting.md waits for Daniel's word, T4 merged, 2999-01-01; open it without --queued and link it with team-queue take when that is meant"
  run_bin -1 --separate-stderr team-open --queued opened.md
  assert_equal "$stderr" "team-open: opened.md is opened by T4, which builds it"
  [[ -z $(find "$TEAM_HOME/tasks" -mindepth 1 -maxdepth 1 -name 'T*') ]]
  assert_equal "$(git -C "${primary:?}" worktree list | wc -l)" "1"
  assert_equal "$(stub_calls curl | wc -l)" "0"
  cmp "$BATS_TEST_TMPDIR/t4.jsonl" "$TEAM_HOME/ledger.jsonl"
  assert_equal "$(grep -c '^opened:' "$TEAM_HOME/tasks/queued/ready.md")" "0"
}

@test "--queued refuses a derived slug that is no valid one, naming the form with every argument, before anything is taken" {
  queued_item Big_Item.md "Big" "project: proj" "priority: 2" "size: S"
  run_bin -1 --separate-stderr team-open --queued Big_Item.md
  assert_equal "$stderr" "team-open: the slug \"Big_Item\" from Big_Item.md is not lower-case kebab case of at most 40 characters; give every argument: team-open --queued Big_Item.md <project> <path> <type> <slug> <title...>"
  nothing_taken
  run_bin -0 team-open --queued Big_Item.md proj small fix big-item "Big"
  assert_equal "$(grep '^opened:' "$TEAM_HOME/tasks/queued/Big_Item.md")" "opened: T1"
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
  # A queued item's file name is judged too, which its task's workers read, whatever slug is given.
  queued_item agent-team-proto-flake.md "Flake" "project: proj" "priority: 2" "size: S"
  local file="$refused tasks/queued/agent-team-proto-flake.md, so its workers would be refused every such call; rename it, such as to flake.md"
  run_bin -1 --separate-stderr team-open --queued agent-team-proto-flake.md proj small fix flake "Flake"
  assert_equal "$stderr" "$file"
  run_bin -1 --separate-stderr team-open --queued agent-team-proto-flake.md
  assert_equal "$stderr" "$file"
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
  jq '.permissions.deny += ["Bash(git push *)", "Bash(git push -u origin *-lease)", "Bash(cat tasks/queued/bare.md *)",
    "Bash(*plain\\**)"]' "$reviewer" >"$reviewer.new"
  mv "$reviewer.new" "$reviewer"
  # A rule anchored at both ends: the branch's push ends in -lease.
  run_bin -1 --separate-stderr team-open proj small fix drop-lease "Drop"
  assert_contains "$stderr" 'the worker deny rule Bash(git push -u origin *-lease) (settings/reviewer.json) matches'
  assert_contains "$stderr" '; give a slug without it, such as "drop"'
  # A rule whose one * ends it after a space matches the command with nothing there.
  run_bin -1 --separate-stderr team-open proj small fix bare "Bare"
  assert_contains "$stderr" 'the worker deny rule Bash(cat tasks/queued/bare.md *) (settings/reviewer.json) matches'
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
  queued_item hook-refused.md "Hook refused" "project: proj" "priority: 2" "size: S"
  printf '#!/bin/sh\necho "refused by the test hook" >&2\nexit 1\n' >"$TEAM_HOME/.git/hooks/pre-commit"
  chmod +x "$TEAM_HOME/.git/hooks/pre-commit"
  run_bin -0 --separate-stderr team-open --queued hook-refused.md
  assert_equal "$(jq -r .task <<<"$output")" "T1"
  assert_equal "$(grep -c 'team-queue take' <<<"$stderr")" "1"
  assert_contains "$stderr" "team-open: team-queue take T1 hook-refused.md failed (team-queue: team home: cannot commit the records: refused by the test hook); run it to link the item: team-queue take T1 hook-refused.md"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "From the queue: \`tasks/queued/hook-refused.md\`: the summary of hook-refused.md"
}

@test "a --queued open that fails after the slot is taken names the command that finishes it, --queued kept, and that command links the item" {
  queued_item half-open.md "Half open" "project: proj" "priority: 2" "size: S"
  stub_reply curl '{"message":"Missing Access"}'
  run_bin -1 --separate-stderr team-open --queued half-open.md
  assert_contains "$stderr" "T1 is half open in $slots/1; finish it with: team-open --task T1 --queued half-open.md proj small fix half-open Half\\ open"
  assert_equal "$(grep -c '^opened:' "$TEAM_HOME/tasks/queued/half-open.md" || true)" 0

  local finish
  finish=$(sed -n 's/^team-open: T1 is half open in .*; finish it with: //p' <<<"$stderr")
  stub_reply curl '{"id":"1563000000000000009"}'
  eval "run_bin -0 --separate-stderr $finish"
  assert_equal "$(jq -r '[.task, .worktree] | join(" ")' <<<"$output")" "T1 $slots/1"
  assert_equal "$(grep '^opened:' "$TEAM_HOME/tasks/queued/half-open.md")" "opened: T1"
  assert_contains "$(cat "$TEAM_HOME/tasks/T1/plan.md")" "From the queue: \`tasks/queued/half-open.md\`: the summary of half-open.md"
  run_bin -0 team-queue list --json
  assert_equal "$(jq -c '[.ready[].file]' <<<"$output")" "[]"
}

@test "--queued goes only with a new task, and takes the file alone or every argument" {
  run_bin -2 team-open --queued
  run_bin -2 team-open --queued a.md proj feature feat slug
  assert_contains "$output" "usage: team-open [--task T<n>] [--story E<nn>/F<nn>/S<nn>] [--builder-model <model>] --queued <file> [<project> <path> <type> <slug> <title...>]"
  run_bin -2 team-open --queued a.md --queued b.md
  run_bin -2 team-open --task T1 --queued a.md --add proj feat more
  assert_contains "$output" "--queued goes only with a new task, not with --add, --resume or --ticket"
  run_bin -2 team-open --task T1 --queued a.md --resume proj
  run_bin -2 team-open --task T1 --queued a.md --ticket 01
  assert_equal "$(wc -c <"$TEAM_HOME/ledger.jsonl")" "0"
}

# A topic's word: #assistant, a thread under it and one under another channel, as Discord answers
# them, and Daniel (757) in the plugin's allowFrom.
TOPIC_ASSISTANT=1570965039278596199
TOPIC_THREAD=1571000000000000001
TOPIC_OTHER=1571000000000000002

# The fake Discord of a topic's open: GET channels/<c>/messages/<m> answers
# $DISCORD_DIR/<c>-<m>.json, GET channels/<c> answers $DISCORD_DIR/channel-<c>.json, a POST of a
# thread answers a new id; anything else fails as curl -f does on a 404: topic_discord
topic_discord() {
  export TEAM_ASSISTANT_CHANNEL=$TOPIC_ASSISTANT DISCORD_DIR=$BATS_TEST_TMPDIR/discord
  mkdir -p "$DISCORD_DIR"
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  stub_script curl <<'STUB'
url=${*: -1}
if [[ $url =~ ^https://discord\.com/api/v10/channels/[0-9]+/threads$ ]]; then
  echo '{"id": "1563000000000000001"}'
elif [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)/messages/([0-9]+)$ &&
  -f $DISCORD_DIR/${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.json ]]; then
  cat "$DISCORD_DIR/${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.json"
elif [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_DIR/channel-${BASH_REMATCH[1]}.json"
else
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
STUB
  jq -n --arg id "$TOPIC_THREAD" --arg p "$TOPIC_ASSISTANT" '{id: $id, type: 11, parent_id: $p}' \
    >"$DISCORD_DIR/channel-$TOPIC_THREAD.json"
  jq -n --arg id "$TOPIC_OTHER" '{id: $id, type: 11, parent_id: "1562486564871995482"}' \
    >"$DISCORD_DIR/channel-$TOPIC_OTHER.json"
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
  n=$(($(cat "$DISCORD_DIR/count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$DISCORD_DIR/count"
  ms=$(($(date +%s%3N) - ago * 1000))
  id=$((((ms - 1420070400000) << 22) | n))
  jq -n --arg c "$1" --arg id "$id" --arg a "$author" \
    '{id: $id, channel_id: $c, content: "Open a topic on the checklist.", author: {id: $a, username: "daniel"}, edited_timestamp: null}' \
    >"$DISCORD_DIR/$1-$id.json"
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
    base_sha: "0123456", worktree: "/w/\($task)", discord_message: $m, discord_channel: $c}' >>"$TEAM_HOME/ledger.jsonl"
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
    discord_message: $m, discord_channel: $c}')"
  assert_equal "$(events opened | jq -c '{path, type, message, channel}')" \
    "{\"path\":\"topic\",\"type\":\"research\",\"message\":{\"door\":\"discord\",\"id\":\"$word\"},\"channel\":{\"door\":\"discord\",\"id\":\"$TOPIC_THREAD\"}}"
  # No thread: no POST to Discord, no thread event, and team-open's plan left to team-topic open.
  assert_equal "$(events conversation)" ""
  [[ $(stub_calls curl) != *POST* && $(stub_calls curl) != *"/threads\""* ]]
  [[ ! -e $TEAM_HOME/tasks/T1/plan.md ]]
  # The word is read from Discord: the thread's parent, then the message in it.
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" \
    "$(printf '%s\n' "https://discord.com/api/v10/channels/$TOPIC_THREAD" "https://discord.com/api/v10/channels/$TOPIC_THREAD/messages/$word")"
  run_bin -0 team-log --check
  # In #assistant itself too, its channel known without asking Discord.
  word=$(topic_word "$TOPIC_ASSISTANT")
  run_bin -0 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_ASSISTANT" proj topic research toolkits "Toolkits"
  assert_equal "$(jq -r '"\(.task) \(.discord_channel)"' <<<"$output")" "T2 $TOPIC_ASSISTANT"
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
  assert_equal "$stderr" "team-open: --daniel and --channel go only with the path topic: usage: team-open [--task T<n>] --daniel <message id> --channel <channel id> <project> topic research <slug> <title...>"
  run_bin -2 --separate-stderr team-open --daniel "$word" proj research research ingest "Ingest"
  assert_contains "$stderr" "--daniel and --channel go only with the path topic"
  run_bin -2 --separate-stderr team-open --task T7 --daniel "$word" --channel "$TOPIC_THREAD" --add proj research more
  assert_contains "$stderr" "--daniel and --channel go only with the path topic"
  run_bin -2 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic feat ingest "Ingest"
  assert_equal "$stderr" "team-open: a topic's type is research, got 'feat'"
  run_bin -2 --separate-stderr team-open --daniel abc --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: --daniel needs a Discord id, got 'abc'"
  queued_item ingest.md "Ingest" "project: proj" "priority: 2" "size: M"
  before=$(taken_state)
  run_bin -2 --separate-stderr team-open --queued ingest.md --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: a topic opens on Daniel's word alone, with team-topic open"
  assert_equal "$(taken_state)" "$before"
  assert_equal "$(stub_calls curl)" ""
}

@test "a word not Daniel's, edited, outside #assistant and its threads, over an hour old or used is refused before anything is taken" {
  topic_discord
  local word before
  before=$(taken_state)
  word=$(topic_word --author 999 "$TOPIC_THREAD")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: Discord message $word is by daniel (999), who is not in allowFrom of ~/.claude/channels/discord/access.json"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_THREAD")
  jq '.edited_timestamp = "2026-11-24T10:05:00+00:00"' "$DISCORD_DIR/$TOPIC_THREAD-$word.json" >"$DISCORD_DIR/edited.json"
  mv "$DISCORD_DIR/edited.json" "$DISCORD_DIR/$TOPIC_THREAD-$word.json"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD was edited at 2026-11-24T10:05:00+00:00, so its text may not be what Daniel first sent: ask them to say it again as a new message"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word "$TOPIC_OTHER")
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_OTHER" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_OTHER cannot open a topic: channel $TOPIC_OTHER is neither #assistant ($TOPIC_ASSISTANT) nor a thread under it, so Daniel's word there is not for the assistant"
  word=$(topic_word 1562486564871995482)
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel 1562486564871995482 proj topic research ingest "Ingest"
  assert_contains "$stderr" "cannot open a topic: channel 1562486564871995482 cannot be read from Discord, so it is not known to be under #assistant"
  word=$(topic_word "$TOPIC_THREAD")
  rm "$DISCORD_DIR/$TOPIC_THREAD-$word.json"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_equal "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD cannot open a topic: Discord message $word cannot be fetched from the #assistant thread $TOPIC_THREAD: curl: (22) The requested URL returned error: 404"
  assert_equal "$(taken_state)" "$before"

  word=$(topic_word --ago 3700 "$TOPIC_THREAD")
  : >"$STUB_CALLS/curl.log"
  run_bin -1 --separate-stderr team-open --daniel "$word" --channel "$TOPIC_THREAD" proj topic research ingest "Ingest"
  assert_contains "$stderr" "team-open: Discord message $word in channel $TOPIC_THREAD was sent at "
  assert_contains "$stderr" ", more than 60 minutes before this open, the limit for a topic's request: ask Daniel for a new message"
  # The age is read from the id, before Discord's message is.
  [[ $(stub_calls curl) != *"/messages/"* ]]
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
  assert_equal "$(jq -r '"\(.task) \(.worktree) \(.discord_message)"' <<<"$output")" "T1 $slots/1 $new"
  assert_equal "$(events opened | jq -r .message.id)" "$new"
}
