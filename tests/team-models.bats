#!/usr/bin/env bats
# shellcheck disable=SC2154 # lines and stderr are bats' run's
# The model config reader, models.toml in the team home: team models (crates/team-cli), run through
# the helper reader, with $PREFIX its refusals' prefix. The cases were first run against
# bin/team-models, the Python reader, as well (ticket 11 of T768): where the two differed, a case
# here holds the Rust reader's word, as a file that is not TOML, named with the toml crate's words,
# and an unknown field, which only --check refuses.

load helpers/common

setup() {
  sandbox
  PREFIX="team models"
  cp "$REPO_ROOT/tests/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
}

# reader [-N] [--separate-stderr] <argument>...: run team models, as run_bin does.
reader() {
  local opts=()
  while [[ ${1:-} == @(-[0-9]|--separate-stderr) ]]; do opts+=("$1"); shift; done
  run_bin "${opts[@]}" team models "$@"
}

# The templates command's output, which needs no team home.
templates() {
  "$TEAM_CLI_FOR_TESTS" models templates
}

# Replace the team home's models.toml with the TOML on stdin.
models() {
  cat >"$TEAM_HOME/models.toml"
}

# The one field of resolve's JSON, as jq -r prints it: field <name>
field() {
  jq -r ".$1" <<<"$output"
}

# The templates of the brief directory <dir> that the table does not map, one per line, the two
# resumes and the partial guards.md aside: unmapped_templates <dir>
unmapped_templates() {
  local template mapped
  mapped=$(templates | cut -d' ' -f1)
  for template in "$1"/*.md; do
    template=$(basename "$template" .md)
    [[ $template == @(resume|resume-crash|guards) ]] && continue
    grep -qxF "$template" <<<"$mapped" || echo "$template"
  done
}

case_0() {
  reader -0 --help
  assert_equal "${lines[0]}" "Read the model config, models.toml in the team home: which model and effort each session category launches on."
  reader -0 --help=full
  assert_contains "$output" '"builder path=small" = { model = "sonnet", effort = "high" }'
  assert_contains "$output" "reviewer.rereview          rereview"
  assert_contains "$output" "planner.retro              retro"
  assert_contains "$output" "planner.architecture       architecture"
  assert_contains "$output" "planner.queue-audit        queue-audit"
  assert_contains "$output" "planner.notes-look         notes-look"
  assert_contains "$output" "a path is a row of bin/lib/lifecycle.json's paths, as
team-open's header lists them. A bare dotted key"
  assert_contains "$output" "Specificity is compared in order: the category's depth"
}

case_1() {
  cp "$REPO_ROOT/tests/fixtures/models.toml" "$TEAM_HOME/models.toml"
  reader -0 --separate-stderr --check
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

case_2() {
  assert_equal "$(cat "$REPO_ROOT/tests/fixtures/models.toml")" '# The model and effort of every session category: sops/models.md.
"default" = { model = "opus", effort = "high" }'
}

case_3() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"reviewer.rereview" = { model = "sonnet" }
"builder path=small" = { model = "sonnet", effort = "high" }
"planner" = { subagent_model = "haiku", subagent_effort = "low" }
"default project=conventioner" = { model = "claude-sonnet-5-5[1m]" }
"builder.fix project=agent-team path=bug" = { model = "default", effort = "default" }
"coordinator" = { model = "fable", effort = "xhigh" }
TOML
  reader -0 --separate-stderr --check
  assert_equal "$stderr" ""
}

case_4() {
  models <<'TOML'
"default" = { model = "opus" }
"reviewer" = { model = }
TOML
  reader -1 --separate-stderr --check
  assert_equal "$output" ""
  assert_equal "$stderr" "models.toml: line 2, column 24: not valid TOML: invalid literal string, expected \`'\`"
}

case_5() {
  models <<'TOML'
"default" = { model = "opus" }
reviewer.rereview = { model = "sonnet" }
TOML
  reader -1 --separate-stderr --check
  assert_equal "$stderr" 'models.toml: reviewer.rereview: quote the key: "reviewer.rereview"'
}

case_6() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"reviewr" = { model = "sonnet" }
"builder team=x" = { model = "sonnet" }
"builder path=small project=agent-team" = { model = "sonnet" }
"builder project=nowhere" = { model = "sonnet" }
"builder path=huge" = { model = "sonnet" }
"planner" = { modle = "sonnet" }
"reviewer" = { model = "sonet", effort = "hgh" }
"ops" = "opus"
"ops.load-check" = { subagent_model = "claude-", subagent_effort = 3 }
"builder  path=small" = { model = "sonnet" }
"coordinator project=agent-team" = { model = "sonnet" }
"consultant path=small" = { model = "sonnet" }
"builder.ticket" = {}
TOML
  reader -1 --separate-stderr --check
  assert_equal "$output" ""
  local known="default, coordinator, coordinator.compaction-drill, assistant, assistant.load-check, planner, planner.feature, planner.research, planner.interview, planner.walk, planner.retro, planner.architecture, planner.queue-audit, planner.notes-look, planner.load-check, builder, builder.ticket, builder.deliver, builder.fix, builder.round, builder.merge-base, builder.load-check, reviewer, reviewer.review, reviewer.rereview, reviewer.verify, reviewer.load-check, ops, ops.load-check, topic, topic.load-check, consultant"
  assert_equal "$stderr" "models.toml: \"reviewr\": unknown category 'reviewr'; known: $known
models.toml: \"builder team=x\": unknown qualifier 'team'; one of project, path
models.toml: \"builder path=small project=agent-team\": the qualifiers go project= first, then path=, each at most once
models.toml: \"builder project=nowhere\": project 'nowhere' is not in the registry; known: conventioner, agent-team, no-mistakes
models.toml: \"builder path=huge\": unknown path 'huge'; one of feature, bug, small, research, retro, architecture, memory-review, queue-audit, notes-look, topic, optimize
models.toml: \"planner\": unknown field 'modle'; one of model, effort, subagent_model, subagent_effort
models.toml: \"reviewer\": model: 'sonet' is not opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default
models.toml: \"reviewer\": effort: 'hgh' is not one of low, medium, high, xhigh, max, default
models.toml: \"ops\": must be an inline table, such as { model = \"opus\", effort = \"high\" }
models.toml: \"ops.load-check\": subagent_model: 'claude-' is not opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default
models.toml: \"ops.load-check\": subagent_effort: must be a string
models.toml: \"builder  path=small\": single spaces between the category and each qualifier, none around them
models.toml: \"coordinator project=agent-team\": a coordinator launch has no project and no path, so this line would never match
models.toml: \"consultant path=small\": a consultant launch has no project and no path, so this line would never match
models.toml: \"builder.ticket\": names no field; one of model, effort, subagent_model, subagent_effort"
}

case_7() {
  rm "$TEAM_HOME/projects.toml"
  models <<<'"builder project=agent-team" = { model = "sonnet" }'
  reader -1 --separate-stderr --check
  assert_contains "$stderr" "models.toml: \"builder project=agent-team\": cannot check project 'agent-team': team project --list failed: team project: no registry at $TEAM_HOME/projects.toml"
}

case_8() {
  reader -1 --separate-stderr --check
  assert_equal "$stderr" "$PREFIX: no models.toml in $TEAM_HOME"
  reader -1 --separate-stderr --check --file "$BATS_TEST_TMPDIR/staged.toml"
  assert_equal "$stderr" "$PREFIX: no file $BATS_TEST_TMPDIR/staged.toml"
}

case_9() {
  models <<<'"reviewr" = { model = "sonnet" }'
  cp "$REPO_ROOT/tests/fixtures/models.toml" "$BATS_TEST_TMPDIR/staged.toml"
  reader -0 --check --file "$BATS_TEST_TMPDIR/staged.toml"
  printf '"default" = { model = "sonet" }\n' >"$BATS_TEST_TMPDIR/staged.toml"
  reader -1 --separate-stderr --check --file "$BATS_TEST_TMPDIR/staged.toml"
  assert_contains "$stderr" "models.toml: \"default\": model: 'sonet' is not"
}

case_10() {
  cp "$REPO_ROOT/tests/fixtures/models.toml" "$TEAM_HOME/models.toml"
  reader -0 resolve --category reviewer.rereview
  assert_equal "$(jq -c . <<<"$output")" '{"category":"reviewer.rereview","present":true,"model":"opus","model_line":"default","effort":"high","effort_line":"default","subagent_model":null,"subagent_line":null,"subagent_effort":null,"subagent_effort_line":null}'
}

case_11() {
  models <<'TOML'
"default" = { model = "opus" }
"reviewer" = { model = "sonnet" }
"reviewer.rereview" = { model = "haiku" }
TOML
  reader -0 resolve --category reviewer.rereview
  assert_equal "$(field model) $(field model_line)" "haiku reviewer.rereview"
  reader -0 resolve --category reviewer.verify
  assert_equal "$(field model) $(field model_line)" "sonnet reviewer"
  reader -0 resolve --category builder.ticket
  assert_equal "$(field model) $(field model_line)" "opus default"
}

case_12() {
  models <<'TOML'
"builder" = { model = "opus" }
"builder project=conventioner" = { model = "sonnet" }
"reviewer" = { model = "opus" }
"reviewer path=small" = { model = "haiku" }
TOML
  reader -0 resolve --category builder.ticket --project conventioner
  assert_equal "$(field model) $(field model_line)" "sonnet builder project=conventioner"
  reader -0 resolve --category builder.ticket --project agent-team
  assert_equal "$(field model_line)" "builder"
  reader -0 resolve --category builder.ticket
  assert_equal "$(field model_line)" "builder"
  reader -0 resolve --category reviewer.review --path small
  assert_equal "$(field model) $(field model_line)" "haiku reviewer path=small"
  reader -0 resolve --category reviewer.review --path feature
  assert_equal "$(field model_line)" "reviewer"
}

case_13() {
  models <<'TOML'
"planner" = { model = "opus" }
"planner path=architecture" = { model = "sonnet", effort = "max" }
TOML
  reader -0 --separate-stderr --check
  assert_equal "$stderr" ""
  reader -0 resolve --role planner --project agent-team --path architecture
  assert_equal "$(field model) $(field model_line) $(field effort)" "sonnet planner path=architecture max"
  reader -0 resolve --role planner --project agent-team --path retro
  assert_equal "$(field model_line)" "planner"
}

case_14() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"topic" = { model = "sonnet" }
"topic project=agent-team" = { effort = "medium" }
"topic.load-check" = { model = "haiku" }
TOML
  reader -0 --check
  reader -0 resolve --role topic --template topic --project agent-team --path topic
  assert_equal "$(field category) $(field model) $(field model_line) $(field effort) $(field effort_line)" \
    "topic sonnet topic medium topic project=agent-team"
  reader -0 resolve --role topic --load-check
  assert_equal "$(field category) $(field model) $(field model_line)" "topic.load-check haiku topic.load-check"
}

case_15() {
  models <<'TOML'
"default project=conventioner" = { model = "sonnet", effort = "low" }
"builder" = { model = "opus" }
"builder path=small" = { model = "haiku", effort = "medium" }
"builder project=conventioner" = { effort = "max" }
TOML
  reader -0 resolve --category builder.ticket --project conventioner --path small
  assert_equal "$(field model) $(field model_line)" "haiku builder path=small"
  assert_equal "$(field effort) $(field effort_line)" "max builder project=conventioner"
  reader -0 resolve --category reviewer --project conventioner --path small
  assert_equal "$(field model_line) $(field effort_line)" "default project=conventioner default project=conventioner"
}

case_16() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"planner" = { subagent_model = "haiku", subagent_effort = "low" }
"planner.research" = { model = "sonnet", subagent_effort = "medium" }
TOML
  reader -0 resolve --category planner.research
  assert_equal "$(jq -c . <<<"$output")" '{"category":"planner.research","present":true,"model":"sonnet","model_line":"planner.research","effort":"high","effort_line":"default","subagent_model":"haiku","subagent_line":"planner","subagent_effort":"medium","subagent_effort_line":"planner.research"}'
}

case_17() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"ops" = { model = "default", effort = "default" }
TOML
  reader -0 resolve --role ops
  assert_equal "$(field model) $(field model_line) $(field effort) $(field effort_line)" "default ops default ops"
}

case_18() {
  reader -0 resolve --role builder --template builder-ticket --project agent-team --path small
  assert_equal "$(jq -c . <<<"$output")" '{"category":"builder.ticket","present":false,"model":null,"model_line":null,"effort":null,"effort_line":null,"subagent_model":null,"subagent_line":null,"subagent_effort":null,"subagent_effort_line":null}'
}

case_19() {
  models <<<'"default" = { model = "sonet" }'
  reader -1 --separate-stderr resolve --role builder
  assert_equal "$output" ""
  assert_equal "$stderr" "models.toml: \"default\": model: 'sonet' is not opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default"
}

case_20() {
  local template category role
  cp "$REPO_ROOT/tests/fixtures/models.toml" "$TEAM_HOME/models.toml"
  while read -r template category; do
    role=${category%%.*}
    reader -0 resolve --role "$role" --template "$template"
    assert_equal "$template $(field category)" "$template $category"
  done < <(templates)
  for role in planner builder reviewer ops topic coordinator assistant; do
    reader -0 resolve --role "$role"
    assert_equal "$(field category)" "$role"
  done
  reader -0 resolve --role reviewer --template verify
  assert_equal "$(field category)" "reviewer.verify"
  reader -0 resolve --role planner --template retro
  assert_equal "$(field category)" "planner.retro"
  reader -0 resolve --role planner --template architecture
  assert_equal "$(field category)" "planner.architecture"
  # With no line of its own, the queue audit launches on the planner line.
  models <<'TOML'
"default" = { model = "sonnet", effort = "low" }
"planner" = { model = "opus", effort = "high" }
"planner.architecture" = { model = "haiku", effort = "low" }
TOML
  reader -0 resolve --role planner --template queue-audit
  assert_equal "$(field category) $(field model) $(field model_line) $(field effort_line)" "planner.queue-audit opus planner planner"
  reader -0 resolve --role planner --template notes-look
  assert_equal "$(field category) $(field model) $(field model_line) $(field effort_line)" "planner.notes-look opus planner planner"
}

case_consultant() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
TOML
  reader -0 resolve --category consultant
  assert_equal "$(field category) $(field model) $(field model_line) $(field effort) $(field effort_line)" "consultant opus default high default"
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"consultant" = { model = "sonnet" }
TOML
  reader -0 resolve --category consultant
  assert_equal "$(field model) $(field model_line) $(field effort_line)" "sonnet consultant default"
  reader -2 --separate-stderr resolve --role consultant
  assert_contains "$stderr" "unknown role 'consultant'"
}

case_21() {
  local role
  for role in planner builder reviewer ops topic assistant; do
    reader -0 resolve --role "$role" --load-check
    assert_equal "$(field category)" "$role.load-check"
  done
  reader -0 resolve --role reviewer --template rereview --load-check
  assert_equal "$(field category)" "reviewer.load-check"
}

case_22() {
  models <<'TOML'
"default" = { model = "opus" }
"reviewer" = { model = "sonnet" }
TOML
  reader -0 resolve --role reviewer --load-check
  assert_equal "$(field model) $(field model_line)" "sonnet reviewer"
}

case_23() {
  reader -2 --separate-stderr resolve --category reviewer.again
  assert_contains "$stderr" "unknown category 'reviewer.again'; known: default, coordinator,"
  reader -2 --separate-stderr resolve --role tester
  assert_contains "$stderr" "unknown role 'tester'; one of coordinator, assistant, planner, builder, reviewer, ops, topic"
  reader -2 --separate-stderr resolve --role builder --template builder-nap
  assert_contains "$stderr" "unknown template 'builder-nap'; known: planner-feature,"
  reader -2 --separate-stderr resolve --role builder --template resume
  assert_contains "$stderr" "the template resume takes the category of the brief it resumes"
  reader -2 --separate-stderr resolve --role builder --template rereview
  assert_contains "$stderr" "the template rereview is a reviewer's, not a builder's"
  reader -2 --separate-stderr resolve --role coordinator --load-check
  assert_contains "$stderr" "the role coordinator has no load-check category"
  reader -2 --separate-stderr resolve --category builder --role builder
  assert_contains "$stderr" "give --category or --role, not both"
  reader -2 --separate-stderr resolve --role builder --path huge
  assert_contains "$stderr" "--path 'huge' is not one of feature, bug, small, research, retro, architecture, memory-review, queue-audit, notes-look, topic, optimize"
  reader -2 --separate-stderr resolve
  assert_contains "$stderr" "give --category or --role, not both"
}

case_24() {
  reader -2 --separate-stderr
  assert_contains "$stderr" "usage: $PREFIX --check"
  reader -2 --separate-stderr frobnicate
  assert_contains "$stderr" "unknown command 'frobnicate'"
  reader -2 --separate-stderr --check --project agent-team
  assert_contains "$stderr" "--check takes only --file"
  reader -2 --separate-stderr resolve --role builder --file
  assert_contains "$stderr" "--file needs a value"
}

case_25() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"reviewer.rereview" = { model = "sonnet" }
"planner" = { subagent_model = "haiku" }
TOML
  reader -0 list
  assert_equal "${lines[0]}" "category                      model   from               effort  from"
  assert_equal "${lines[1]}" "default                       opus    default            high    default"
  assert_equal "${lines[6]}" "planner                       opus    default            high    default  subagent_model haiku from planner"
  assert_equal "${lines[25]}" "reviewer.rereview             sonnet  reviewer.rereview  high    default"
  assert_equal "${#lines[@]}" 33
  assert_equal "$(printf '%s\n' "${lines[@]:1}" | cut -d' ' -f1 | tr '\n' ' ')" \
    "default coordinator coordinator.compaction-drill assistant assistant.load-check planner planner.feature planner.research planner.interview planner.walk planner.retro planner.architecture planner.queue-audit planner.notes-look planner.load-check builder builder.ticket builder.deliver builder.fix builder.round builder.merge-base builder.load-check reviewer reviewer.review reviewer.rereview reviewer.verify reviewer.load-check ops ops.load-check topic topic.load-check consultant "
}

case_26() {
  local category
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"builder path=small" = { model = "sonnet" }
TOML
  reader -0 list --json --project agent-team --path small
  local listed=$output
  assert_equal "$(jq length <<<"$listed")" 31
  while read -r category; do
    reader -0 resolve --category "$category" --project agent-team --path small
    assert_equal "$(jq -c --arg c "$category" '.[] | select(.category == $c)' <<<"$listed")" "$(jq -c . <<<"$output")"
  done < <(jq -r '.[].category' <<<"$listed")
  assert_equal "$(jq -r '.[] | select(.category == "builder.ticket") | .model' <<<"$listed")" "sonnet"
}

case_27() {
  reader -0 --separate-stderr list
  assert_equal "$stderr" "$PREFIX: no models.toml at $TEAM_HOME/models.toml: every category on the user settings' model and effort"
  assert_equal "${lines[1]}" "default                       -      -     -       -"
}

case_28() {
  run -0 unmapped_templates "$REPO_ROOT/templates/briefs"
  assert_equal "$output" ""
}

case_29() {
  local copy=$BATS_TEST_TMPDIR/briefs
  mkdir "$copy"
  cp "$REPO_ROOT"/templates/briefs/*.md "$copy/"
  touch "$copy/builder-nap.md"
  run -0 unmapped_templates "$copy"
  assert_equal "$output" "builder-nap"
}

case_30() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"planner" = { modle = "sonnet", model = "haiku" }
TOML
  reader -1 --separate-stderr --check
  assert_equal "$stderr" "models.toml: \"planner\": unknown field 'modle'; one of model, effort, subagent_model, subagent_effort"
  reader -0 --separate-stderr resolve --role planner
  assert_equal "$stderr" ""
  assert_equal "$(field model) $(field model_line)" "haiku planner"
  reader -0 --separate-stderr list --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -r '.[] | select(.category == "planner.feature") | .model' <<<"$output")" "haiku"
}

case_31() {
  mkdir "$BATS_TEST_TMPDIR/dir.toml"
  reader -1 --separate-stderr --check --file "$BATS_TEST_TMPDIR/dir.toml"
  assert_equal "$output" ""
  assert_equal "$stderr" "models.toml: cannot be read: Is a directory"
  reader -1 --separate-stderr resolve --role builder --file "$BATS_TEST_TMPDIR/dir.toml"
  assert_equal "$stderr" "models.toml: cannot be read: Is a directory"
}

case_32() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"builder project=agent-team" = { model = "sonnet" }
TOML
  rm "$TEAM_HOME/projects.toml"
  reader -1 --separate-stderr resolve --role builder
  assert_contains "$stderr" "models.toml: \"builder project=agent-team\": cannot check project 'agent-team': team project --list failed: team project: no registry at $TEAM_HOME/projects.toml"
  reader -1 --separate-stderr list
  assert_contains "$stderr" "cannot check project 'agent-team'"
}

case_33() {
  models <<'TOML'
"default" = { model = "opus", effort = "high" }
"planner" = { subagent_model = "haiku", subagent_effort = "low" }
"builder.ticket" = { model = "claude-sonnet-5-5[1m]" }
TOML
  reader -0 --separate-stderr list
  assert_equal "$stderr" ""
  assert_equal "$(tr -s ' ' <<<"${lines[6]}")" "planner opus default high default subagent_model haiku from planner, subagent_effort low from planner"
  assert_equal "$(tr -s ' ' <<<"${lines[16]}")" "builder.ticket claude-sonnet-5-5[1m] builder.ticket high default"
}

CASES=(
  'case_0|--help prints the header, which documents the line form, the categories, the templates and the precedence'
  'case_1|--check passes the shipped file with no output'
  'case_2|the shipped file is its header comment and Opus at high for default'
  'case_3|--check passes a file of every kind of line, a registered project included'
  'case_4|--check names a TOML syntax error with its line'
  'case_5|--check names a bare dotted key, saying to quote it'
  'case_6|--check names each problem on its own line, and exits 1'
  'case_7|--check names a project= it cannot check when the registry does not read'
  'case_8|--check of a missing file is exit 1 naming the team home, and --file'\''s names the file'
  'case_9|--check --file reads that file, not the team home'\''s'
  'case_10|resolve prints every axis and the line that chose it, in the spec'\''s order'
  'case_11|resolve takes a category'\''s own line over its parent'\''s, and a parent'\''s over default'\''s'
  'case_12|resolve takes project= over none and path= over none, and only for a launch of that project or path'
  'case_13|an architecture review'\''s planner takes a path=architecture line, which --check accepts'
  'case_14|a topic session resolves as team-worker launches it, its template, project and the path topic, to the topic category'
  'case_15|resolve takes the deeper category over a project, and a project over a path'
  'case_16|resolve takes each axis from its own most specific line'
  'case_17|resolve gives a default value as default, with the line that says it'
  'case_18|resolve of a missing file gives present false and every axis null'
  'case_19|resolve of an invalid file is exit 1 with --check'\''s lines'
  'case_20|resolve --role maps each template through the table, and gives the role'\''s own category alone'
  'case_21|resolve --load-check gives the role'\''s load-check category, whatever the template'
  'case_22|a load-check line falls back to its role'\''s'
  'case_23|resolve refuses an unknown category, role or template, a resume template and a template of another role, exit 2'
  'case_24|a malformed command line is exit 2 with the usage'
  'case_25|list prints one row per category in the table'\''s order, each axis with its line, and subagent fields where set'
  'case_26|list --json is the array of resolve'\''s objects, for the project and path given'
  'case_27|list of a missing file says so on stderr and shows every axis unset'
  'case_28|every brief template but the two resumes and the partial has a category in the table'
  'case_consultant|the consultant resolves through default and its own line, and is no launch role'
  'case_29|a brief template the table does not map is named'
  'case_30|--check names an unknown field, which only --check refuses'
  'case_31|a file that cannot be read is named'
  'case_32|a project= the registry cannot check refuses every command that reads the file'
  'case_33|list names a line'\''s subagent fields and a long model name'
)
for entry in "${CASES[@]}"; do
  bats_test_function --description "${entry#*|}" -- "${entry%%|*}"
done
