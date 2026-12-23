#!/usr/bin/env bats
# team-repo-create: a new project's repository made on Daniel's word, read back from Discord with
# the checks of team answer's reply, in the caller's own channels (#coordinator or a task's thread
# for the coordinator, #assistant or a thread under it for the assistant) and naming the repository,
# or the project for --setup-only; its set-up commit on dev, made the default branch, cloned to the
# path given; the project's empty real-data markers committed to the team home; and the
# projects.toml block printed. gh is a stub whose repositories are bare repositories under $GITHUB,
# so every outward call is seen and none leaves the test.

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
  # Not Found (HTTP 404); the rules of a branch are gh.rules-<branch>, none when that file is
  # absent; a POST of a ruleset keeps its body as gh.posted-<n> and adds its rules, under the id
  # 77 plus <n>, to those of each branch it names; repo create makes an empty repository, repo
  # clone clones it (with git clone's own options after --), and repo edit --default-branch moves
  # its HEAD. A file gh.fails-<first two words> under $STUB_FIXTURES makes that call fail with its
  # text, gh.fails-post-ruleset makes every ruleset's POST fail, gh.fails-post-ruleset-<n> the one
  # that would be kept as gh.posted-<n>, and gh.fails-rules-<branch> the read of that branch's
  # rules.
  stub_script gh <<'EOF'
github=$(<"$STUB_FIXTURES/gh.origins")
if [[ -e $STUB_FIXTURES/gh.fails-$1-$2 ]]; then
  cat "$STUB_FIXTURES/gh.fails-$1-$2" >&2
  exit 1
fi
if [[ $1 == api ]]; then
  case $* in
    'api --method POST repos/'*'/rulesets --input '*)
      n=0
      for posted in "$STUB_FIXTURES"/gh.posted-*; do [[ ! -e $posted ]] || n=$((n + 1)); done
      for fails in "$STUB_FIXTURES/gh.fails-post-ruleset" "$STUB_FIXTURES/gh.fails-post-ruleset-$n"; do
        [[ ! -e $fails ]] || { cat "$fails" >&2; exit 1; }
      done
      cp "${@: -1}" "$STUB_FIXTURES/gh.posted-$n"
      for ref in $(jq -r '.conditions.ref_name.include[]' "${@: -1}"); do
        rules=$STUB_FIXTURES/gh.rules-${ref#refs/heads/}
        had=$(cat "$rules" 2>/dev/null || echo '[]')
        jq -c --argjson had "$had" --argjson id $((77 + n)) '$had + [.rules[] | . + {ruleset_id: $id}]' \
          "${@: -1}" >"$rules"
      done
      echo "{\"id\": $((77 + n))}"
      exit 0 ;;
    'api repos/'*'/rules/branches/'*' --paginate')
      branch=${2##*/}
      [[ ! -e $STUB_FIXTURES/gh.fails-rules-$branch ]] ||
        { cat "$STUB_FIXTURES/gh.fails-rules-$branch" >&2; exit 1; }
      cat "$STUB_FIXTURES/gh.rules-$branch" 2>/dev/null || echo '[]'
      exit 0 ;;
  esac
  [[ $# -ne 2 || ! -e $STUB_FIXTURES/gh.fails-facts ]] ||
    { cat "$STUB_FIXTURES/gh.fails-facts" >&2; exit 1; }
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

# The body of <branch>'s ruleset as the doctor's test reads it too, sorted: fixture_ruleset <branch>
fixture_ruleset() {
  jq -S . "$REPO_ROOT/tests/fixtures/worker-cannot-update-$1-ruleset.json"
}

# The line that says <branch>'s ruleset was added: added_line <branch>
added_line() {
  echo "added the ruleset worker cannot update $1 to $REPO, holding the worker login off $1"
}

# The line that says <branch> is held already, by ruleset <id>: held_line <branch> <id>
held_line() {
  echo "$REPO's $1 has an update rule already (ruleset $2), so no ruleset is added for it"
}

# The line that follows each ruleset --setup-only adds for main.
RELEASE_APP="where a release App advances main, add that App to the bypass list of main's ruleset, or its releases stop"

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

@test "a public organisation repository gets dev's ruleset, exempting the owner, then main's, and the output ends with the steps after registration" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  run_bin -0 team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_equal "$(posts)" 2
  # A new repository holds no rule yet, so the first form reads none.
  assert_equal "$(gh_calls | grep -c 'rules/branches')" 0
  assert_equal "$(gh_calls | grep -c -- "^api --method POST repos/$REPO/rulesets --input ")" 2
  assert_equal "$(posted_ruleset 0)" "$(fixture_ruleset dev)"
  assert_equal "$(posted_ruleset 1)" "$(fixture_ruleset main)"
  assert_equal "$(grep '^added the ruleset' <<<"$output")" "$(added_line dev)"$'\n'"$(added_line main)"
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

@test "a ruleset GitHub refuses stops the posts, leaves the markers and the block printed, names --setup-only on stderr and exits 1" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  echo 'gh: Validation Failed (HTTP 422)' >"$STUB_FIXTURES/gh.fails-post-ruleset"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_contains "$stderr" "team-repo-create: made $REPO, but cannot add the ruleset worker cannot update dev (gh: Validation Failed (HTTP 422)), so main's was not posted either; once it is registered, team-repo-create --setup-only example-repo adds them"
  assert_equal "$(gh_calls | grep -c -- "^api --method POST ")" 1
  made_it public
  assert_equal "$(tail -n 3 <<<"$output")" "$(after_registration)"
}

@test "a first form that cannot read the new repository names the rulesets --setup-only adds" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  echo 'gh: Server Error (HTTP 500)' >"$STUB_FIXTURES/gh.fails-facts"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_contains "$stderr" "team-repo-create: made $REPO, but cannot add the rulesets (gh: Server Error (HTTP 500)); once it is registered, team-repo-create --setup-only example-repo adds them"
  assert_equal "$(posts)" 0
}

@test "after GitHub refuses main's ruleset in the first form, --setup-only adds main's alone" {
  daniel_said "$WORD" "$COORDINATOR" "$ASK"
  echo 'gh: Validation Failed (HTTP 422)' >"$STUB_FIXTURES/gh.fails-post-ruleset-1"
  run_bin -1 --separate-stderr team-repo-create "$REPO" "$CLONE" --public --word "$WORD"
  assert_contains "$stderr" "team-repo-create: made $REPO, but cannot add the ruleset worker cannot update main (gh: Validation Failed (HTTP 422)); once it is registered, team-repo-create --setup-only example-repo adds it"
  assert_equal "$(grep '^added the ruleset' <<<"$output")" "$(added_line dev)"
  made_it public
  assert_equal "$(tail -n 3 <<<"$output")" "$(after_registration)"

  rm "${STUB_FIXTURES:?}/gh.fails-post-ruleset-1"
  block public >>"$TEAM_HOME/projects.toml"
  git -C "${TEAM_HOME:?}" commit -q -am "chore: register example-repo"
  daniel_said $((WORD + 1)) "$COORDINATOR" "Set up example-repo."
  run_bin -0 team-repo-create --setup-only example-repo --word $((WORD + 1))
  assert_equal "$(posts)" 2
  assert_equal "$(posted_ruleset 1)" "$(fixture_ruleset main)"
  assert_contains "$output" "$(held_line dev 77)"
  assert_equal "$(grep '^added the ruleset' <<<"$output")" "$(added_line main)"
}

@test "--setup-only adds both rulesets to a public organisation repository that lacks them, and none on a second run" {
  registered_project
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 2
  assert_equal "$(posted_ruleset 0)" "$(fixture_ruleset dev)"
  assert_equal "$(posted_ruleset 1)" "$(fixture_ruleset main)"
  assert_equal "$(grep -e '^added the ruleset' -e 'release App' <<<"$output")" \
    "$(added_line dev)"$'\n'"$(added_line main)"$'\n'"$RELEASE_APP"
  daniel_said $((WORD + 1)) "$COORDINATOR" "Set up example-repo."
  run_bin -0 team-repo-create --setup-only example-repo --word $((WORD + 1))
  assert_equal "$(posts)" 2
  assert_equal "$(grep -e 'ruleset' -e 'release App' <<<"$output")" \
    "$(held_line dev 77)"$'\n'"$(held_line main 78)"
}

@test "--setup-only on a base of main adds main's ruleset alone, exempting the owner" {
  registered_project main
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 1
  assert_equal "$(posted_ruleset)" \
    "$(fixture_ruleset main | jq -S '.bypass_actors[0].bypass_mode = "exempt"')"
  assert_equal "$(grep -e '^added the ruleset' -e 'release App' <<<"$output")" \
    "$(added_line main)"$'\n'"$RELEASE_APP"
}

@test "--setup-only adds nothing to a repository whose one ruleset holds both branches" {
  registered_project
  local branch
  for branch in dev main; do
    echo '[{"type": "deletion", "ruleset_id": 29}, {"type": "update", "ruleset_id": 29}]' \
      >"$STUB_FIXTURES/gh.rules-$branch"
  done
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 0
  assert_equal "$(grep 'ruleset' <<<"$output")" \
    "$(held_line dev 29)"$'\n'"$(held_line main 29)"
}

@test "--setup-only adds only the base's ruleset where main alone holds an update rule, naming the lowest ruleset" {
  registered_project
  echo '[{"type": "deletion", "ruleset_id": 5}]' >"$STUB_FIXTURES/gh.rules-dev"
  # main's rules come in two pages, an array each, and hold an update rule with no deletion rule.
  printf '%s\n' '[{"type": "update", "ruleset_id": 91}]' '[{"type": "update", "ruleset_id": 12}]' \
    >"$STUB_FIXTURES/gh.rules-main"
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 1
  assert_equal "$(posted_ruleset)" "$(fixture_ruleset dev)"
  assert_equal "$(grep -e 'ruleset' -e 'release App' <<<"$output")" \
    "$(held_line main 12)"$'\n'"$(added_line dev)"
}

@test "--setup-only adds no ruleset to a queued base, says so, and adds main's" {
  registered_project
  echo '[{"type": "merge_queue", "ruleset_id": 31}]' >"$STUB_FIXTURES/gh.rules-dev"
  run_bin -0 team-repo-create --setup-only example-repo --word "$WORD"
  assert_equal "$(posts)" 1
  assert_equal "$(posted_ruleset)" "$(fixture_ruleset main)"
  assert_contains "$output" "$REPO's dev is queued: a pull request, the queue and agent-review hold the worker login off it (sops/machine-setup.md, \"What holds each base and main\"), so no update ruleset is added for it"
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
  assert_contains "$stderr" "team-repo-create: cannot add the ruleset worker cannot update dev to $REPO (gh: Validation Failed (HTTP 422)), so main's was not posted either"
  assert_equal "$(gh_calls | grep -c -- "^api --method POST ")" 1
  assert_equal "$(git --git-dir="${RECORDS:?}" show dev:projects/example-repo/real-data-markers.json | jq -c .)" \
    '{"schema":"team-real-data-markers/1","markers":[]}'
}

@test "--setup-only adds no ruleset when GitHub does not answer a branch's rules, and exits 1" {
  registered_project
  printf '%s\n' 'gh: Server Error (HTTP 500)' 'a second line' >"$STUB_FIXTURES/gh.fails-rules-main"
  run_bin -1 --separate-stderr team-repo-create --setup-only example-repo --word "$WORD"
  assert_contains "$stderr" "team-repo-create: cannot add the rulesets to $REPO (gh: Server Error (HTTP 500))"
  assert_equal "$(posts)" 0
}

@test "--setup-only adds no ruleset when a branch's rules are not JSON or are empty, and exits 1" {
  registered_project
  local word=$WORD case branch body
  for case in 'main <html>' 'main ' 'dev <html>'; do
    branch=${case%% *} body=${case#* }
    rm -f "${STUB_FIXTURES:?}"/gh.rules-*
    printf '%s' "$body" >"$STUB_FIXTURES/gh.rules-$branch"
    run_bin -1 --separate-stderr team-repo-create --setup-only example-repo --word "$word"
    assert_contains "$stderr" "team-repo-create: cannot add the rulesets to $REPO (gh api repos/$REPO/rules/branches/$branch: not JSON)"
    assert_equal "$(posts)" 0
    word=$((word + 1))
    daniel_said "$word" "$COORDINATOR" "Set up example-repo."
  done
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
