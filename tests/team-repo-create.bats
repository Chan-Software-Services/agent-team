#!/usr/bin/env bats
# team-repo-create: a new project's repository made on Daniel's word, read back from Discord with
# the checks of team answer's reply, in the caller's own channels (#coordinator or a task's thread
# for the coordinator, #assistant or a thread under it for the assistant) and naming the
# repository, or the project for --setup-only; its set-up commit on dev, made
# the default branch, cloned to the path given; the project's empty real-data markers committed to
# the team home; and the projects.toml block printed. gh is a stub whose repositories are bare
# repositories under $GITHUB, so every outward call is seen and none leaves the test.

load helpers/common

COORDINATOR=1562486564871995482
THREAD=1563000000000000000
ASSISTANT=1570965039278596199
ASSISTANT_THREAD=1571000000000000001
REPO=example-org/example-repo
WORD=1579600000000000001
ASK="Yes, make $REPO."

setup() {
  sandbox
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  cp "$REPO_ROOT/tests/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  RECORDS=$(make_team_home)
  discord_stub
  GITHUB=$BATS_TEST_TMPDIR/github
  mkdir -p "$GITHUB"
  echo "$GITHUB" >"$STUB_FIXTURES/gh.origins"
  # gh as GitHub would answer the script's calls: api repos/<name> finds a repository (private as
  # it was made, owned by gh.owner-type, Organization unless that file says another) or says
  # Not Found (HTTP 404); the rulesets list is gh.rulesets and a POST of one adds it, keeping its
  # body as gh.posted-<n>; the rules of a branch are gh.rules; repo create makes an empty
  # repository, repo clone clones it (with git clone's own options after --), and repo edit
  # --default-branch moves its HEAD. A file gh.fails-<first two words> under $STUB_FIXTURES makes
  # that call fail with its text, and gh.fails-post-ruleset makes the ruleset's POST fail.
  stub_script gh <<'EOF'
github=$(<"$STUB_FIXTURES/gh.origins")
if [[ -e $STUB_FIXTURES/gh.fails-$1-$2 ]]; then
  cat "$STUB_FIXTURES/gh.fails-$1-$2" >&2
  exit 1
fi
if [[ $1 == api ]]; then
  case $* in
    'api --method POST repos/'*'/rulesets --input '*)
      if [[ -e $STUB_FIXTURES/gh.fails-post-ruleset ]]; then
        cat "$STUB_FIXTURES/gh.fails-post-ruleset" >&2
        exit 1
      fi
      cp "${@: -1}" "$STUB_FIXTURES/gh.posted-$(ls "$STUB_FIXTURES" | grep -c '^gh.posted-')"
      jq -c '[{id: 77, name: .name}]' "${@: -1}" >"$STUB_FIXTURES/gh.rulesets"
      echo '{"id": 77}'
      exit 0 ;;
    'api repos/'*'/rulesets --paginate')
      cat "$STUB_FIXTURES/gh.rulesets" 2>/dev/null || echo '[]'
      exit 0 ;;
    'api repos/'*'/rules/branches/'*' --paginate')
      cat "$STUB_FIXTURES/gh.rules" 2>/dev/null || echo '[]'
      exit 0 ;;
  esac
  repo=${2#repos/}
  [[ -d $github/$repo.git ]] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
  jq -n --arg visibility "$(cat "$github/$repo.git/visibility" 2>/dev/null)" \
    --arg type "$(cat "$STUB_FIXTURES/gh.owner-type" 2>/dev/null || echo Organization)" \
    '{private: ($visibility == "private"), owner: {type: $type}}'
  exit 0
fi
case "$1 $2" in
  'repo create') mkdir -p "$github/${3%/*}" && git init -q --bare "$github/$3.git" && echo "${4#--}" >"$github/$3.git/visibility" ;;
  'repo edit') git -C "$github/$3.git" symbolic-ref HEAD "refs/heads/$5" ;;
  'repo clone')
    repo=$3 dest=$4
    shift 4
    [[ ${1:-} != -- ]] || shift
    git clone -q "$@" "$github/$repo.git" "$dest" 2>/dev/null ;;
  *) echo "gh stub: no answer for $*" >&2; exit 1 ;;
esac
EOF
  CLONE=$HOME/projects/example
}

# The gh calls made, one line of arguments each.
gh_calls() {
  stub_calls gh | jq -r 'join(" ")'
}

# The fake GitHub's <repo> as a git directory: origin_of <repo>
origin_of() {
  echo "$GITHUB/$1.git"
}

# The block the script prints for example-repo, made <visibility>, at projects/example.
block() {
  cat <<EOF
[example-repo]
repo = "$REPO"
path = "projects/example"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
visibility = "$1"

[example-repo.pool]
provider = "git"
EOF
}

# The run made the repository: dev holds the one set-up commit and is GitHub's default branch, the
# clone at $CLONE is on it, the team home's origin holds the empty markers, and the block printed.
made_it() {
  local origin
  origin=$(origin_of "$REPO")
  assert_equal "$(git -C "${origin:?}" symbolic-ref HEAD)" refs/heads/dev
  assert_equal "$(git -C "${origin:?}" log --format=%s dev)" "chore: ignore the team's scratch and worktrees"
  assert_equal "$(git -C "${origin:?}" show dev:.gitignore)" $'.scratch/\n.claude/worktrees/'
  assert_equal "$(git -C "${origin:?}" for-each-ref --format='%(refname)')" refs/heads/dev
  assert_equal "$(git -C "${CLONE:?}" symbolic-ref --short HEAD)" dev
  assert_equal "$(git -C "${CLONE:?}" rev-parse HEAD)" "$(git -C "${origin:?}" rev-parse dev)"
  assert_equal "$(git --git-dir="${RECORDS:?}" show dev:projects/example-repo/real-data-markers.json | jq -c .)" \
    '{"schema":"team-real-data-markers/1","markers":[]}'
  assert_contains "$output" "$(block "$1")"
}

# A run refused before any outward call but the word's read: exit 1, <text> in its words, and gh
# never called: refused_before_github <text> <argument>...
refused_before_github() {
  local text=$1
  shift
  run_bin -1 --separate-stderr team-repo-create "$@"
  assert_contains "$stderr" "$text"
  assert_equal "$(gh_calls)" ""
  [[ ! -e $CLONE ]]
}

@test "the coordinator, on Daniel's word in #coordinator, makes the repository, its dev, its clone and its markers" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_equal "$(gh_calls)" "api repos/$REPO --silent
repo create $REPO --private
repo clone $REPO $CLONE
repo edit $REPO --default-branch dev
api repos/$REPO"
  made_it private
}

@test "a public repository at a path relative to HOME is printed public" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  cd "$HOME"
  run_bin -0 team-repo-create "$REPO" projects/example --public --word "$WORD"
  assert_contains "$(gh_calls)" "repo create $REPO --public"
  made_it public
}

@test "it is refused before any call to GitHub with no word, a word not Daniel's, a word in #assistant, or a path that is taken" {
  run_bin -2 team-repo-create "$REPO" "$CLONE" --private
  run_bin -2 team-repo-create "$REPO" "$CLONE" --word "$WORD"
  run_bin -2 team-repo-create "$REPO" "$CLONE" --private --public --word "$WORD"
  run_bin -2 team-repo-create "not-a-name" "$CLONE" --private --word "$WORD"
  jq -n --arg id "$WORD" --arg c "$COORDINATOR" \
    '{id: $id, channel_id: $c, content: "yes", author: {id: "999", username: "someone"}}' \
    >"$DISCORD_STUB_DIR/message-$COORDINATOR-$WORD.json"
  refused_before_github "is not Daniel's" "$REPO" "$CLONE" --private --word "$WORD"
  daniel_said $((WORD + 1)) "$ASSISTANT" "$ASK"
  refused_before_github "is not in" "$REPO" "$CLONE" --private --word $((WORD + 1))
  daniel_said $((WORD + 2)) "$COORDINATOR" "$ASK"
  mkdir -p "$HOME/taken"
  refused_before_github "$HOME/taken exists" "$REPO" "$HOME/taken" --private --word $((WORD + 2))
  refused_before_github "outside" "$REPO" "$BATS_TEST_TMPDIR/elsewhere" --private --word $((WORD + 2))
  refused_before_github "projects.toml already has agent-team" Chan-Software-Services/agent-team "$CLONE" --private \
    --word $((WORD + 2))
  assert_equal "$(git -C "${TEAM_HOME:?}" log --oneline | wc -l)" 1
}

@test "a reserved or registered project name, and no assistant channel, are refused before any call to GitHub" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  refused_before_github "all is a name projects.toml reserves" "$REPO" "$CLONE" --private --word "$WORD" --project all
  refused_before_github "projects.toml already has conventioner" "$REPO" "$CLONE" --private --word "$WORD" \
    --project conventioner
  TEAM_ASSISTANT_CHANNEL='' AGENT_TEAM_ROLE=assistant refused_before_github "no assistant channel is set" \
    "$REPO" "$CLONE" --private --word "$WORD"
}

@test "GitHub's answer on the name that is neither the repository nor Not Found is refused before anything is made" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  mkdir -p "$STUB_FIXTURES/gh.fails-api-repos/${REPO%/*}"
  echo 'gh: Server Error (HTTP 502)' >"$STUB_FIXTURES/gh.fails-api-repos/$REPO"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_contains "$stderr" "cannot tell whether GitHub has $REPO: gh: Server Error (HTTP 502)"
  assert_equal "$(gh_calls)" "api repos/$REPO --silent"
  [[ ! -e $CLONE ]]
}

@test "a step that fails after the repository is made says what was made and what is left" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  echo 'gh: could not clone' >"$STUB_FIXTURES/gh.fails-repo-clone"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_contains "$stderr" "made $REPO, but cannot clone it to $CLONE (gh: could not clone); left to do by hand: push the set-up commit on dev"
  assert_contains "$stderr" "then register example-repo in projects.toml with a [example-repo] block for $REPO, then team-repo-create --setup-only example-repo"
  rm "$STUB_FIXTURES/gh.fails-repo-clone"
  rm -rf "$(origin_of "$REPO")"
  echo 'gh: forbidden' >"$STUB_FIXTURES/gh.fails-repo-edit"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_contains "$stderr" "made $REPO, but cannot make dev its default branch; left to do by hand: gh repo edit $REPO --default-branch dev"
  assert_equal "$(git -C "$(origin_of "$REPO")" log --format=%s dev)" "chore: ignore the team's scratch and worktrees"
}

@test "a name GitHub already has is refused before anything is made" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  git init -q --bare "$(origin_of "$REPO")"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_contains "$stderr" "GitHub already has $REPO"
  assert_equal "$(gh_calls)" "api repos/$REPO --silent"
  [[ ! -e $CLONE ]]
}

@test "the coordinator's word in a task's thread counts with --channel, and a channel no task names is refused" {
  opened_task T7
  daniel_said "$WORD" "$THREAD" "$ASK"
  refused_before_github "is not in" "$REPO" "$CLONE" --private --word "$WORD"
  refused_before_github "no task's conversation is channel 1999" "$REPO" "$CLONE" --private --word "$WORD" \
    --channel 1999
  run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word "$WORD" --channel "$THREAD"
  made_it private
}

@test "a word of Daniel's that does not name the repository is refused before any call to GitHub" {
  daniel_said "$WORD" "$COORDINATOR" yes
  refused_before_github "does not name $REPO" "$REPO" "$CLONE" --private --word "$WORD"
  daniel_said $((WORD + 1)) "$COORDINATOR" "make $REPO-2"
  refused_before_github "does not name $REPO" "$REPO" "$CLONE" --private --word $((WORD + 1))
  daniel_said $((WORD + 2)) "$COORDINATOR" "make example-repo"
  refused_before_github "does not name $REPO" "$REPO" "$CLONE" --private --word $((WORD + 2))
  daniel_said $((WORD + 3)) "$COORDINATOR" "Yes, make \`Example-Org/Example-Repo\`."
  run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word $((WORD + 3))
  made_it private
}

@test "a worker session is refused" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  worker_refused team-repo-create "makes no repository" "$REPO" "$CLONE" --private --word "$WORD"
}

@test "the assistant makes it on Daniel's word in #assistant or a thread under it, never in #coordinator" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  AGENT_TEAM_ROLE=assistant refused_before_github "is not in" "$REPO" "$CLONE" --private --word "$WORD"
  jq -n --arg id "$ASSISTANT_THREAD" --arg p "$ASSISTANT" '{id: $id, type: 11, parent_id: $p}' \
    >"$DISCORD_STUB_DIR/channel-$ASSISTANT_THREAD.json"
  daniel_said $((WORD + 1)) "$ASSISTANT_THREAD" "$ASK"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word $((WORD + 1)) \
    --channel "$ASSISTANT_THREAD"
  made_it private
}

@test "the assistant is refused a word in #coordinator or a task's thread that --channel names" {
  opened_task T7
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  AGENT_TEAM_ROLE=assistant refused_before_github "counts only in #assistant" "$REPO" "$CLONE" --private --word "$WORD" \
    --channel "$COORDINATOR"
  daniel_said $((WORD + 1)) "$THREAD" "$ASK"
  AGENT_TEAM_ROLE=assistant refused_before_github "counts only in #assistant" "$REPO" "$CLONE" --private --word $((WORD + 1)) \
    --channel "$THREAD"
}

@test "the assistant's word in #assistant counts with no --channel" {
  daniel_said "$WORD" "$ASSISTANT" "$ASK"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  made_it private
}

@test "--setup-only adds to a registered project's dev only the ignore lines it lacks, and nothing on a second run" {
  local origin seed
  origin=$(origin_of "$REPO")
  seed=$BATS_TEST_TMPDIR/seed
  git init -q --bare -b dev "$origin"
  git init -q -b dev "$seed"
  printf 'node_modules/\n.scratch/\n' >"$seed/.gitignore"
  git -C "${seed:?}" add .gitignore
  git -C "${seed:?}" commit -q -m "feat: start"
  git -C "${seed:?}" push -q "$origin" dev
  block private >>"$TEAM_HOME/projects.toml"
  git -C "${TEAM_HOME:?}" commit -q -am "chore: register example-repo"
  daniel_said "$WORD" "$COORDINATOR" "Set up example-repo."
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(git -C "${origin:?}" log --format=%s dev)" "chore: ignore the team's scratch and worktrees
feat: start"
  assert_equal "$(git -C "${origin:?}" show dev:.gitignore)" $'node_modules/\n.scratch/\n.claude/worktrees/'
  assert_equal "$(git --git-dir="${RECORDS:?}" show dev:projects/example-repo/real-data-markers.json | jq -c .)" \
    '{"schema":"team-real-data-markers/1","markers":[]}'
  assert_equal "$(gh_calls | grep -c 'repo create\|repo edit')" 0
  daniel_said $((WORD + 1)) "$COORDINATOR" "Set up example-repo."
  run_bin -0 team-repo-create --setup-only example-repo --word $((WORD + 1))
  assert_contains "$output" "nothing to add"
  assert_equal "$(git -C "${origin:?}" rev-list --count dev)" 2
}

@test "--setup-only on a word of Daniel's that does not name the project is refused before any call to GitHub" {
  block private >>"$TEAM_HOME/projects.toml"
  git -C "${TEAM_HOME:?}" commit -q -am "chore: register example-repo"
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  refused_before_github "does not name example-repo" --setup-only example-repo --word "$WORD"
  [[ ! -e $TEAM_HOME/projects/example-repo/real-data-markers.json ]]
}

@test "--setup-only is refused for a project the registry lacks, and on no word" {
  daniel_said "$WORD" "$COORDINATOR" "Set up example-repo."
  run_bin -1 --separate-stderr team-repo-create --setup-only example-repo --word "$WORD"
  assert_contains "$stderr" "example-repo"
  run_bin -2 team-repo-create --setup-only example-repo
  assert_equal "$(gh_calls)" ""
}

# The ruleset the script posted, the file number <n> (0 by default), sorted: posted_ruleset [<n>]
posted_ruleset() {
  jq -S . "$STUB_FIXTURES/gh.posted-${1:-0}"
}

# The number of rulesets posted.
posts() {
  find "$STUB_FIXTURES" -maxdepth 1 -name 'gh.posted-*' | wc -l
}

# The ruleset's one definition as the doctor's test reads it too, sorted.
fixture_ruleset() {
  jq -S . "$REPO_ROOT/tests/fixtures/worker-cannot-update-base-ruleset.json"
}

# The lines the first form ends with, naming the two steps after registration.
after_registration() {
  printf '%s\n' "Once the block is in projects.toml:" \
    "- on this machine, team-config apply, which points $HOME/projects/example's auto memory at the team home's memory/example-repo/" \
    "- Daniel accepts Claude Code's trust dialog in $HOME/projects/example (team-bootstrap --stage trust in their own terminal, or cd $HOME/projects/example && claude, then /exit): send it as a walkthrough (team-assistant send walkthrough)"
}

# A project registered before the script, its <base> (dev by default) holding a .gitignore with the
# set-up lines, and Daniel's word for it: registered_project [<base>]
registered_project() {
  local base=${1:-dev} origin seed
  origin=$(origin_of "$REPO")
  seed=$BATS_TEST_TMPDIR/seed
  git init -q --bare -b "$base" "$origin"
  git init -q -b "$base" "$seed"
  printf '.scratch/\n.claude/worktrees/\n' >"$seed/.gitignore"
  git -C "${seed:?}" add .gitignore
  git -C "${seed:?}" commit -q -m "feat: start"
  git -C "${seed:?}" push -q "$origin" "$base"
  block private | sed "s/^base = .*/base = \"$base\"/" >>"$TEAM_HOME/projects.toml"
  git -C "${TEAM_HOME:?}" commit -q -am "chore: register example-repo"
  daniel_said "$WORD" "$COORDINATOR" "Set up example-repo."
}

@test "a public organisation repository gets the ruleset worker cannot update base, once, and the output ends with the steps after registration" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  run_bin -0 team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_equal "$(posts)" 1
  assert_equal "$(gh_calls | grep -c -- "^api --method POST repos/$REPO/rulesets --input ")" 1
  assert_equal "$(posted_ruleset)" "$(fixture_ruleset)"
  assert_contains "$output" "added the ruleset worker cannot update base to $REPO"
  made_it public
  assert_equal "$(tail -n 3 <<<"$output")" "$(after_registration)"
}

@test "a private repository and a personal account's public one get no ruleset, and the output says why" {
  local why="no ruleset: GitHub cannot restrict a branch of $REPO (a private repository, or a personal account's), so the doctor's worker login line warns on it"
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  run_bin -0 team-repo-create "$REPO" "$CLONE" --private --word "$WORD"
  assert_equal "$(posts)" 0
  assert_contains "$output" "$why"
  made_it private
  rm -rf "${CLONE:?}" "$(origin_of "$REPO")"
  echo User >"$STUB_FIXTURES/gh.owner-type"
  run_bin -0 team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_equal "$(posts)" 0
  assert_contains "$output" "$why"
  made_it public
  assert_equal "$(tail -n 3 <<<"$output")" "$(after_registration)"
}

@test "a ruleset GitHub refuses leaves the markers and the block printed, names --setup-only on stderr and exits 1" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  echo 'gh: Validation Failed (HTTP 422)' >"$STUB_FIXTURES/gh.fails-post-ruleset"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_contains "$stderr" "team-repo-create: made $REPO, but cannot add the ruleset worker cannot update base (gh: Validation Failed (HTTP 422)); once it is registered, team-repo-create --setup-only example-repo adds it"
  made_it public
  assert_equal "$(tail -n 3 <<<"$output")" "$(after_registration)"
}

@test "--setup-only adds the ruleset to a public organisation repository that lacks it, and leaves it on a second run" {
  registered_project
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 1
  assert_equal "$(posted_ruleset)" "$(fixture_ruleset)"
  assert_contains "$output" "added the ruleset worker cannot update base to $REPO"
  assert_contains "$output" "where a release App advances main, add that App to the ruleset's bypass list, or its releases stop"
  jq .rules "$REPO_ROOT/tests/fixtures/worker-cannot-update-base-ruleset.json" >"$STUB_FIXTURES/gh.rules"
  daniel_said $((WORD + 1)) "$COORDINATOR" "Set up example-repo."
  run_bin -0 team-repo-create --setup-only example-repo --word $((WORD + 1))
  assert_equal "$(posts)" 1
  assert_equal "$(grep 'ruleset' <<<"$output")" "$REPO: has the ruleset worker cannot update base already"
  # One of that name that does not hold the branches, disabled or short of a rule, is left as it
  # is and said to be.
  local rules word=$((WORD + 2))
  for rules in '[]' '[{"type": "update"}]' '[{"type": "deletion"}]'; do
    echo "$rules" >"$STUB_FIXTURES/gh.rules"
    daniel_said "$word" "$COORDINATOR" "Set up example-repo."
    run_bin -0 team-repo-create --setup-only example-repo --word $((word++))
    assert_contains "$output" "$REPO: has the ruleset worker cannot update base already, but GitHub does not apply both a deletion rule and an update rule to dev and main, which the doctor's worker login line asks for; it is left as it is"
  done
  assert_equal "$(posts)" 1
}

@test "--setup-only on a base of main names that branch alone in the ruleset" {
  registered_project main
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posted_ruleset | jq -c .conditions.ref_name)" '{"exclude":[],"include":["refs/heads/main"]}'
}

@test "--setup-only adds no ruleset to a queued base, and says so" {
  registered_project
  echo '[{"type": "merge_queue", "ruleset_id": 31}]' >"$STUB_FIXTURES/gh.rules"
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 0
  assert_contains "$output" "$REPO's dev is queued: a pull request, the queue and agent-review hold the worker login off it (sops/machine-setup.md, \"What holds each base and main\"), so no update ruleset is added"
}

@test "--setup-only adds no ruleset to a private repository or a personal account's, and says why" {
  registered_project
  echo User >"$STUB_FIXTURES/gh.owner-type"
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 0
  assert_contains "$output" "no ruleset: GitHub cannot restrict a branch of $REPO (a private repository, or a personal account's), so the doctor's worker login line warns on it"
}

@test "--setup-only exits 1 after the markers when GitHub refuses the ruleset" {
  registered_project
  echo 'gh: Validation Failed (HTTP 422)' >"$STUB_FIXTURES/gh.fails-post-ruleset"
  run_bin -1 --separate-stderr team-repo-create --setup-only example-repo --word "$WORD"
  assert_contains "$stderr" "team-repo-create: cannot add the ruleset worker cannot update base to $REPO (gh: Validation Failed (HTTP 422))"
  assert_equal "$(git --git-dir="${RECORDS:?}" show dev:projects/example-repo/real-data-markers.json | jq -c .)" \
    '{"schema":"team-real-data-markers/1","markers":[]}'
}

# A session reaches gh repo create only through the script: command-guard's repo-create row holds
# every role it runs on (tests/command-guard.bats), and these deny rules the coordinator, which it
# does not run on.
@test "coordinator.settings.json denies each gh call that makes a repository, and no settings file allows one" {
  local command
  for command in "gh repo create example-owner/example-repo --private" "gh repo fork example-owner/example-repo" \
    "gh-axi repo create example-owner/example-repo --public" "gh-axi repo fork example-owner/example-repo" \
    "gh api -X POST user/repos -f name=example-repo" "gh api --method POST /orgs/example-owner/repos -f name=x" \
    "gh api -X POST repos/example-owner/template/generate -f name=x" "gh api -X POST repos/example-owner/example-repo/forks" \
    "gh api graphql -f query='mutation { createRepository(input: {}) { clientMutationId } }'" \
    "gh api graphql -f query='mutation { cloneTemplateRepository(input: {}) { clientMutationId } }'" \
    "gh api graphql -f query='mutation { forkRepository(input: {}) { clientMutationId } }'"; do
    denied_in "$REPO_ROOT/coordinator.settings.json" "$command" || { echo "allows: $command" >&2; return 1; }
  done
  local file
  for file in "$REPO_ROOT"/*.settings.json "$REPO_ROOT"/settings/*.json; do
    jq -e '[.permissions.allow[]? | select(test("repo (create|fork)|createRepository"))] == []' "$file"
  done
}
