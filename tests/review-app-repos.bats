#!/usr/bin/env bats
# The repositories beside the team's own whose agent-review the reviewer App posts,
# bin/lib/review-app-repos, as bin/lib/team.sh reads them (review_app_repos), and the bar each
# registered project is held to from them (own_bar, own_projects, and own_in in bin/lib/ledger.jq
# over own_projects' answer), read from a copy of bin/ with the App on (review_app_on) or off and
# the list the test writes (review_app_lists), over a registry of the team's own project, a listed
# one and an unlisted one.

load helpers/common

setup() {
  sandbox
  # agent-team is the team's own by name; proj is the one a test lists; other is never listed.
  local name repo
  for name in agent-team proj other; do
    case $name in
      agent-team) repo=Chan-Software-Services/agent-team ;;
      *) repo=owner/$name ;;
    esac
    cat >>"$TEAM_HOME/projects.toml" <<TOML
[$name]
repo = "$repo"
path = "projects/$name"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[$name.pool]
provider = "git"
slots = ["slots/$name/1"]

TOML
  done
}

# Run the library's <code> in a fresh bash that sources bin/lib/team.sh from CODE_CHECKOUT, with
# stderr apart: library <code>
library() {
  guard_sandbox
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; eval "$2"' library "$CODE_CHECKOUT" "$1"
}

# The list's path in the copy, as the refusals name it.
list_file() {
  printf '%s\n' "$CODE_CHECKOUT/bin/lib/review-app-repos"
}

# The registry's repo of <project> becomes <repo>: repo_is <project> <repo>
repo_is() {
  sed -i "/^\[$1\]$/,/^repo = /s|^repo = .*|repo = \"$2\"|" "$TEAM_HOME/projects.toml"
}

@test "with no bin/lib/review-app-repos the reader lists nothing, and succeeds" {
  review_app_on
  library 'review_app_repos; echo "status $?"'
  assert_equal "$status" 0
  assert_equal "$output" "status 0"
  assert_equal "$stderr" ""
}

@test "the reader skips comments and blank lines, and prints each repository at the end of its moves" {
  review_app_on
  review_app_lists '' '   # indented, a comment too' owner/proj chanjdaniel/Conventioner '	'
  library review_app_repos
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' owner/proj Chan-Software-Services/Conventioner)"
  assert_equal "$stderr" ""
}

@test "the reader refuses any other line, and a path that is not a regular file, naming the file and printing nothing" {
  review_app_on
  local line
  for line in owner 'owner/proj extra' ' owner/proj' 'owner/proj/x' https://github.com/owner/proj 'owner/pr oj' \
    "owner/proj"$'\r' 'own_er/proj' 'owner/proj # a trailing comment'; do
    review_app_lists owner/other "$line"
    library review_app_repos
    assert_equal "$status" 1
    assert_equal "$output" ""
    assert_equal "$stderr" "library: $(list_file) is not one <owner>/<name> line per repository"
  done
  rm -f "$(list_file)"
  mkdir "$(list_file)"
  library review_app_repos
  assert_equal "$status" 1
  assert_equal "$stderr" "library: $(list_file) is not one <owner>/<name> line per repository"
  rmdir "$(list_file)"
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$(list_file)"
  library review_app_repos
  assert_equal "$status" 1
  assert_equal "$stderr" "library: $(list_file) is not one <owner>/<name> line per repository"
}

@test "the bar: the team's own with the App's id or null, a listed project with the App's id, and false for the rest" {
  review_app_on
  review_app_lists owner/proj
  library 'own_bar agent-team; own_bar proj; own_bar other'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' '{"own":true,"app":123456}' '{"own":false,"app":123456}' false)"
  review_app_off
  library 'own_bar agent-team; own_bar proj; own_bar other'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' '{"own":true,"app":null}' false false)"
  assert_equal "$stderr" ""
}

@test "the bar refuses an unknown project, whatever the list says" {
  review_app_on
  review_app_lists owner/proj
  library 'own_bar nosuch'
  assert_equal "$status" 1
  assert_equal "$output" ""
  assert_contains "$stderr" nosuch
}

@test "the team's own repository listed stays the team's own" {
  review_app_on
  review_app_lists Chan-Software-Services/agent-team owner/proj
  library 'own_bar agent-team; own_projects'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' '{"own":true,"app":123456}' '{"projects":["agent-team"],"listed":["proj"],"app":123456}')"
}

@test "a moved repository matches under either owner, in any case" {
  review_app_on
  repo_is proj chanjdaniel/Conventioner
  review_app_lists Chan-Software-Services/conventioner
  library 'own_bar proj'
  assert_equal "$status" 0
  assert_equal "$output" '{"own":false,"app":123456}'
  repo_is proj chan-software-services/CONVENTIONER
  review_app_lists chanjdaniel/Conventioner
  library 'own_bar proj'
  assert_equal "$output" '{"own":false,"app":123456}'
}

@test "a listed repository no registered project has gives no project the App" {
  review_app_on
  review_app_lists owner/nosuch
  library 'own_bar proj; own_bar other; own_projects'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' false false '{"projects":["agent-team"],"listed":[],"app":123456}')"
}

@test "with the App off the list is never read: a malformed one stops nothing, and a listed project is held as before" {
  review_app_off
  review_app_lists owner/proj 'not a repo'
  library 'own_bar agent-team; own_bar proj; own_projects'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' '{"own":true,"app":null}' false '{"projects":["agent-team"],"listed":[],"app":null}')"
  assert_equal "$stderr" ""
}

@test "with the App on a malformed list fails the bar of every project, the team's own included, and own_projects, naming the file" {
  review_app_on
  review_app_lists owner/proj 'not a repo'
  local project
  for project in proj agent-team other; do
    library "own_bar $project"
    assert_equal "$status" 1
    assert_equal "$output" ""
    assert_equal "$stderr" "library: $(list_file) is not one <owner>/<name> line per repository"
  done
  library 'own_projects'
  assert_equal "$status" 1
  assert_equal "$output" ""
  assert_equal "$stderr" "library: $(list_file) is not one <owner>/<name> line per repository"
}

@test "own_projects lists the team's own and the listed projects, each in the registry's order, listing none while the App is off" {
  review_app_on
  sed -i 's|^repo = "owner/other"$|repo = "owner/other2"|' "$TEAM_HOME/projects.toml"
  review_app_lists owner/other2 owner/proj
  library own_projects
  assert_equal "$status" 0
  assert_equal "$output" '{"projects":["agent-team"],"listed":["proj","other"],"app":123456}'
  review_app_off
  library own_projects
  assert_equal "$output" '{"projects":["agent-team"],"listed":[],"app":null}'
}

@test "projects sharing the code checkout's repository are the team's own too, its owner moved in either place" {
  review_app_on
  git -C "${CODE_CHECKOUT:?}" init -q
  git -C "${CODE_CHECKOUT:?}" remote add origin git@github.com:chanjdaniel/agent-team.git
  repo_is proj Chan-Software-Services/Agent-Team
  repo_is other chanjdaniel/AGENT-TEAM
  library 'own_projects; own_project proj && own_project other && echo both'
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' '{"projects":["agent-team","proj","other"],"listed":[],"app":123456}' both)"
  assert_equal "$stderr" ""
}

@test "own_projects compiles the ledger's definitions once, however many projects are not the team's by name or path" {
  review_app_on
  review_app_lists owner/proj
  command -v jq >"$STUB_FIXTURES/jq.real"
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
exec "$real" "$@"
STUB
  library own_projects
  assert_equal "$status" 0
  assert_equal "$output" '{"projects":["agent-team"],"listed":["proj"],"app":123456}'
  assert_equal "$(grep -cF 'include \"upcast\"' "$STUB_CALLS/jq.log")" 1
}

@test "own_in over own_projects gives own_bar's bar for the team's own, a listed, an unlisted and an App-off project" {
  local project
  for app in on off; do
    "review_app_$app"
    review_app_lists owner/proj
    for project in agent-team proj other; do
      library "own_bar $project"
      assert_equal "$status" 0
      local bar=$output
      library "ledger_jq 'own_in(\$own; \$project)' -nc --argjson own \"\$(own_projects)\" --arg project $project"
      assert_equal "$status" 0
      assert_equal "$output" "$bar"
    done
  done
}

@test "own_in reads an object with no listed, as team-sweep's and inbox-rules' fallbacks write, as listing none" {
  review_app_on
  library "ledger_jq '[own_in(\$own; \"proj\"), own_in(\$own; \"agent-team\"), own_in(\$own2; \"proj\")]' -nc \
    --argjson own '{\"projects\": [], \"app\": null}' --argjson own2 '{\"projects\": [], \"app\": 123456}'"
  assert_equal "$status" 0
  assert_equal "$output" '[false,{"own":true,"app":null},false]'
}
