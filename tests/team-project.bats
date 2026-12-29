#!/usr/bin/env bats
# shellcheck disable=SC2154 # lines is bats' run's
# The project registry reader, projects.toml: team project (crates/team-cli), run through the helper
# project, with $PREFIX its refusals' prefix. The cases were first run against bin/team-project, the
# Python reader, as well (ticket 09 of T768): where the two differed, a case here holds the Rust
# reader's word, as a file that is not TOML, named with its line and column and the toml crate's
# words, a pattern that does not compile, named with the regex crate's, and an unknown key or a
# retired one, which only --check refuses.
# The two own_project cases are the shell library's, which asks team_project (bin/lib/team.sh).

load helpers/common

setup() {
  sandbox
  PREFIX="team project"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[alpha]
repo = "owner/alpha"
path = "projects/alpha"
base = "main"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = ["AGENTS.md"]
toolkits = []

[alpha.pool]
provider = "treehouse"
lease = "scripts/lease.sh"
return = "scripts/return.sh"
slots = [".treehouse/alpha/1/alpha", ".treehouse/alpha/2/alpha"]

[beta]
repo = "owner/beta"
path = "beta"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["shellcheck", "test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[beta.pool]
provider = "git"
slots = ["beta/.claude/worktrees/1"]
TOML
}

# project [-N] [--separate-stderr] <argument>...: run team project, as run_bin does.
project() {
  local opts=()
  while [[ ${1:-} == @(-[0-9]|--separate-stderr) ]]; do opts+=("$1"); shift; done
  run_bin "${opts[@]}" team project "$@"
}

# project_bare [-N] <argument>...: run the one team binary as it is, with the environment the test
# left, so no team home is named unless the test names one.
project_bare() {
  local opts=()
  while [[ ${1:-} == @(-[0-9]|--separate-stderr) ]]; do opts+=("$1"); shift; done
  run "${opts[@]}" "$TEAM_CLI_FOR_TESTS" project "$@"
}

# Replace the fixture registry with the TOML on stdin.
registry() {
  cat >"$TEAM_HOME/projects.toml"
}

case_0() {
  project -0 alpha
  assert_equal "$(jq -r .path <<<"$output")" "$HOME/projects/alpha"
  assert_equal "$(jq -c .pool.slots <<<"$output")" "[\"$HOME/.treehouse/alpha/1/alpha\",\"$HOME/.treehouse/alpha/2/alpha\"]"
  assert_equal "$(jq -r .pool.lease <<<"$output")" "$HOME/projects/alpha/scripts/lease.sh"
  assert_equal "$(jq -r .pool.return <<<"$output")" "$HOME/projects/alpha/scripts/return.sh"
  assert_equal "$(jq -r '[.repo, .base, .delivery, .merge_method, .task_dir] | join(" ")' <<<"$output")" \
    "owner/alpha main no-mistakes merge .scratch/task"
  assert_equal "$(jq -c '[.docs, .required_checks, .toolkits]' <<<"$output")" '[["AGENTS.md"],[],[]]'
}

case_1() {
  project -0 beta pool.provider
  assert_equal "$output" "git"
  project -0 beta path
  assert_equal "$output" "$HOME/beta"
  project -0 beta pool.slots
  assert_equal "$(jq -c . <<<"$output")" "[\"$HOME/beta/.claude/worktrees/1\"]"
  project -0 beta pool
  assert_equal "$(jq -c . <<<"$output")" "{\"provider\":\"git\",\"slots\":[\"$HOME/beta/.claude/worktrees/1\"]}"
}

case_2() {
  project -0 --list
  assert_equal "$output" $'alpha\nbeta'
}

case_3() {
  project -1 --separate-stderr gamma
  assert_equal "$output" ""
  assert_contains "$stderr" "unknown project 'gamma'; known: alpha, beta"
}

case_4() {
  project -1 --separate-stderr alpha pool.size
  assert_equal "$output" ""
  assert_contains "$stderr" "alpha has no key 'pool.size'; pool has: provider, lease, return, slots"
  project -1 --separate-stderr alpha owner
  assert_contains "$stderr" "alpha has no key 'owner'; alpha has: repo, path, base, delivery"
  project -1 --separate-stderr alpha base.name
  assert_contains "$stderr" "alpha has no key 'base.name'; base is not a table"
}

case_5() {
  project -0 --find repo owner/beta
  assert_equal "$output" beta
  project -0 --find repo Owner/ALPHA
  assert_equal "$output" alpha
  project -0 --find repo owner/gamma
  assert_equal "$output" ""
  project -0 --find base dev
  assert_equal "$output" beta
  project -0 --find required_checks test
  assert_equal "$output" beta
  project -0 --find delivery merge
  assert_equal "$output" ""

  # Paths: the primary checkout, a slot, a lease command, through a symlink and a trailing slash.
  mkdir -p "$HOME/projects/alpha" "$HOME/.treehouse/alpha/2/alpha"
  ln -s "$HOME/.treehouse/alpha" "$HOME/th"
  project -0 --find path "$HOME/projects/alpha/"
  assert_equal "$output" alpha
  project -0 --find pool.slots "$HOME/th/2/alpha"
  assert_equal "$output" alpha
  project -0 --find pool.slots "$HOME/beta/.claude/worktrees/1"
  assert_equal "$output" beta
  project -0 --find pool.lease "$HOME/projects/alpha/scripts/lease.sh"
  assert_equal "$output" alpha
  # A primary checkout is not a slot.
  project -0 --find pool.slots "$HOME/projects/alpha"
  assert_equal "$output" ""
  # Another spelling of one directory is that directory, and a slot not made yet is the slot of
  # that name in another spelling of the directory it will be in (report F6).
  project -0 --find path "$(other_spelling "$HOME/projects/alpha")"
  assert_equal "$output" alpha
  project -0 --find pool.slots "$(other_spelling "$HOME/.treehouse")/alpha/1/alpha"
  assert_equal "$output" alpha
  project -0 --find pool.slots "$HOME/.treehouse/alpha/1/other"
  assert_equal "$output" ""

  project -1 --find pool.color red
  assert_contains "$output" "no project has a key 'pool.color'"
}

case_6() {
  sed -i 's#^repo = "owner/alpha"#repo = "chanjdaniel/Conventioner"#; s#^repo = "owner/beta"#repo = "Chan-Software-Services/agent-team"#' \
    "$TEAM_HOME/projects.toml"
  # The registry under the old owner, found by the new and by the old in another case.
  project -0 --find repo Chan-Software-Services/Conventioner
  assert_equal "$output" alpha
  project -0 --find repo CHANJDANIEL/conventioner
  assert_equal "$output" alpha
  # The registry under the new owner, found by the old and by the new in another case.
  project -0 --find repo chanjdaniel/agent-team
  assert_equal "$output" beta
  project -0 --find repo chan-software-services/AGENT-TEAM
  assert_equal "$output" beta
  # A repo of the old owner that never moved is no moved one's.
  project -0 --find repo chanjdaniel/site
  assert_equal "$output" ""
}

case_7() {
  sed -i 's#^repo = "owner/alpha"#repo = "chanjdaniel/Conventioner"#; s#^repo = "owner/beta"#repo = "CHANJDANIEL/agent-team"#' \
    "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_equal "$output" ""
  assert_equal "$stderr" "$PREFIX: $TEAM_HOME/projects.toml: alpha: repo chanjdaniel/Conventioner moved to Chan-Software-Services/Conventioner (bin/lib/repo-moves.json): set repo = \"Chan-Software-Services/Conventioner\"
$PREFIX: $TEAM_HOME/projects.toml: beta: repo CHANJDANIEL/agent-team moved to Chan-Software-Services/agent-team (bin/lib/repo-moves.json): set repo = \"Chan-Software-Services/agent-team\"
$PREFIX: $TEAM_HOME/projects.toml: 2 problems"
  project -0 alpha repo
  assert_equal "$output" chanjdaniel/Conventioner
  project -0 --list
  assert_equal "$output" $'alpha\nbeta'
  # Under the new owner, it passes.
  sed -i 's#^repo = "chanjdaniel/Conventioner"#repo = "Chan-Software-Services/Conventioner"#; s#^repo = "CHANJDANIEL/agent-team"#repo = "Chan-Software-Services/agent-team"#' \
    "$TEAM_HOME/projects.toml"
  project -0 --check
  assert_contains "$output" "2 projects ok"
}

case_8() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  sed -i 's#^repo = "Chan-Software-Services/no-mistakes"#repo = "chanjdaniel/no-mistakes"#' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_equal "$output" ""
  assert_equal "$stderr" "$PREFIX: $TEAM_HOME/projects.toml: no-mistakes: repo chanjdaniel/no-mistakes moved to Chan-Software-Services/no-mistakes (bin/lib/repo-moves.json): set repo = \"Chan-Software-Services/no-mistakes\"
$PREFIX: $TEAM_HOME/projects.toml: 1 problem"
  local repo
  for repo in chanjdaniel/no-mistakes Chan-Software-Services/no-mistakes; do
    project -0 --find repo "$repo"
    assert_equal "$output" no-mistakes
  done
}

case_9() {
  sed -i 's#^repo = "owner/alpha"#repo = "chanjdaniel/Conventioner"#' "$TEAM_HOME/projects.toml"
  printf '%s\n' '[beta.bogus]' 'x = 1' >>"$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_equal "$output" ""
  assert_equal "$stderr" "$PREFIX: $TEAM_HOME/projects.toml: beta: unknown key 'bogus'
$PREFIX: $TEAM_HOME/projects.toml: alpha: repo chanjdaniel/Conventioner moved to Chan-Software-Services/Conventioner (bin/lib/repo-moves.json): set repo = \"Chan-Software-Services/Conventioner\"
$PREFIX: $TEAM_HOME/projects.toml: 2 problems"
  # An unknown key is refused by --check alone.
  project -0 alpha repo
  assert_equal "$output" chanjdaniel/Conventioner
}

case_10() {
  project -2
  assert_contains "$output" "usage: $PREFIX"
  project -2 alpha path extra
  assert_contains "$output" "usage: $PREFIX"
  project -2 --bogus
  assert_contains "$output" "usage: $PREFIX"
  project -2 --list extra
  assert_contains "$output" "usage: $PREFIX"
  project -2 --find repo
  assert_contains "$output" "usage: $PREFIX"
  project -2 --find repo a b
}

case_11() {
  project -0 --help
  assert_equal "${lines[0]}" "Read and check the project registry, projects.toml in the team home"
  project -0 -h
  assert_equal "${lines[0]}" "Read and check the project registry, projects.toml in the team home"
  project -0 --help=full
  assert_contains "$output" "$PREFIX --check"
}

case_12() {
  project -0 --check
  assert_contains "$output" "2 projects"
}

case_13() {
  registry <<'TOML'
[alpha]
repo = "owner/alpha"
path = "projects/alpha"
delivery = "by-hand"
merge_method = "fast-forward"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
colour = "blue"

[alpha.pool]
provider = "treehouse"
slots = ["shared/1", "shared/1"]

[beta]
repo = "owner/beta"
path = "beta"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[beta.pool]
provider = "docker"
slots = ["shared/1"]
size = 2
TOML
  project -1 --separate-stderr --check
  assert_equal "$output" ""
  local expected
  for expected in \
    "alpha: missing required key 'base'" \
    "alpha: unknown key 'colour'" \
    "alpha.delivery: 'by-hand' is not one of no-mistakes, direct-pr" \
    "alpha.merge_method: 'fast-forward' is not one of merge, squash, rebase" \
    "alpha.pool: a treehouse pool needs 'lease'" \
    "alpha.pool: a treehouse pool needs 'return'" \
    "alpha.pool.slots: 'shared/1' is listed twice" \
    "beta.pool.slots: 'shared/1' is already a slot of alpha" \
    "beta.pool.provider: 'docker' is not one of treehouse, git" \
    "beta.pool: unknown key 'size'"; do
    assert_contains "$stderr" "$expected"
  done
}

case_14() {
  registry <<'TOML'
[alpha]
repo = "alpha"
path = "/home/someone/alpha"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = "test"
task_dir = "../task"
docs = [1]
toolkits = []
pool = { provider = "git", lease = "scripts/lease.sh", slots = ["~/alpha/1"] }
TOML
  project -1 --separate-stderr --check
  local expected
  for expected in \
    "alpha.repo: 'alpha' is not owner/name" \
    "alpha.path: '/home/someone/alpha' must be a relative path" \
    "alpha.required_checks: must be a list of strings" \
    "alpha.task_dir: '../task' must be a relative path" \
    "alpha.docs: must be a list of strings" \
    "alpha.pool: 'lease' is for treehouse pools only" \
    "alpha.pool.slots: '~/alpha/1' must be a relative path"; do
    assert_contains "$stderr" "$expected"
  done
}

case_15() {
  sed '/^slots = \["beta/d' "$TEAM_HOME/projects.toml" >"$BATS_TEST_TMPDIR/projects.toml"
  registry <"$BATS_TEST_TMPDIR/projects.toml"
  project -0 --check
  project -0 beta pool
  assert_equal "$(jq -c . <<<"$output")" '{"provider":"git","slots":[]}'
  project -0 beta pool.slots
  assert_equal "$output" "[]"
  sed '/^slots = \[".treehouse/d' "$TEAM_HOME/projects.toml" >"$BATS_TEST_TMPDIR/projects.toml"
  registry <"$BATS_TEST_TMPDIR/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.pool: a treehouse pool needs 'slots'"
}

case_16() {
  sed 's/^\[beta/[coordinator/' "$TEAM_HOME/projects.toml" >"$BATS_TEST_TMPDIR/projects.toml"
  registry <"$BATS_TEST_TMPDIR/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "coordinator: the name is reserved for the team home's auto memory, memory/coordinator/"
  [[ $stderr != *alpha* ]]
}

case_17() {
  local name
  cp "$TEAM_HOME/projects.toml" "$BATS_TEST_TMPDIR/registered.toml"
  for name in task all own; do
    sed "s/^\\[beta/[$name/" "$BATS_TEST_TMPDIR/registered.toml" >"$BATS_TEST_TMPDIR/projects.toml"
    registry <"$BATS_TEST_TMPDIR/projects.toml"
    project -1 --separate-stderr --check
    assert_contains "$stderr" "$name: the name is reserved for"
    [[ $stderr != *alpha* ]]
  done
  assert_contains "$stderr" "own: the name is reserved for the team's own project in bin/lib/guarded's @own lines"
}

case_18() {
  registry <<<'[alpha'
  project -1 --separate-stderr --check
  assert_contains "$stderr" "projects.toml"
  # Its line, its column and the parser's own words.
  assert_contains "$stderr" "$PREFIX: $TEAM_HOME/projects.toml: not valid TOML at line 1, column "
  rm "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "no registry at $TEAM_HOME/projects.toml"
}

case_19() {
  registry <<'TOML'
[alpha]
repo = "owner/alpha"
TOML
  project -1 --separate-stderr alpha repo
  assert_equal "$output" ""
  assert_contains "$stderr" "alpha: missing required key 'base'"
}

# Go to a directory of its own, $BATS_TEST_TMPDIR/beside, with the fixture registry in it, where no
# team home is, so a read of the current directory's registry would show.
beside_registry() {
  mkdir -p "$BATS_TEST_TMPDIR/beside"
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$BATS_TEST_TMPDIR/beside/"
  cd "$BATS_TEST_TMPDIR/beside" || return 1
}

# The team home this machine names: home_setting <first line>
home_setting() {
  mkdir -p "$HOME/.config/agent-team"
  printf '%s\nignored\n' "$1" >"$HOME/.config/agent-team/home"
}

case_20() {
  beside_registry
  mkdir -p "$HOME/agent-team-records"
  mv "$TEAM_HOME/projects.toml" "$HOME/agent-team-records/"
  home_setting agent-team-records
  unset TEAM_HOME
  project_bare -0 --list
  assert_equal "$output" $'alpha\nbeta'
  home_setting "$HOME/agent-team-records"
  project_bare -0 --list
  assert_equal "$output" $'alpha\nbeta'
}

case_21() {
  beside_registry
  home_setting agent-team-records
  project_bare -0 --list
  assert_equal "$output" $'alpha\nbeta'
}

case_22() {
  beside_registry
  unset TEAM_HOME
  project_bare -1 --list
  assert_equal "$output" "$PREFIX: neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  TEAM_HOME='' project_bare -1 --list
  assert_contains "$output" "$PREFIX: neither TEAM_HOME nor ~/.config/agent-team/home names the team home"
  project_bare -0 --help
}

case_23() {
  beside_registry
  unset TEAM_HOME
  home_setting agent-team-records
  project_bare -1 --list
  assert_equal "$output" "$PREFIX: the team home $HOME/agent-team-records, named by ~/.config/agent-team/home, is not a directory; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  home_setting ''
  project_bare -1 --list
  assert_equal "$output" "$PREFIX: the setting ~/.config/agent-team/home names no team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
}

case_24() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 --list
  assert_equal "$output" $'conventioner\nagent-team\nno-mistakes'

  project -0 conventioner
  assert_equal "$(jq -r '[.repo, .base, .delivery, .merge_method, .task_dir, .pool.provider] | join(" ")' <<<"$output")" \
    "Chan-Software-Services/Conventioner dev no-mistakes merge .scratch/task treehouse"
  assert_equal "$(jq -r .path <<<"$output")" "$HOME/Documents/projects/personal/Conventioner"
  assert_equal "$(jq -r '.pool.slots | length' <<<"$output")" "4"

  project -0 agent-team
  assert_equal "$(jq -r '[.repo, .base, .delivery, .merge_method, .pool.provider] | join(" ")' <<<"$output")" \
    "Chan-Software-Services/agent-team dev direct-pr merge git"
  assert_equal "$(jq -c .pool.slots <<<"$output")" \
    "[\"$HOME/agent-team/.claude/worktrees/1\",\"$HOME/agent-team/.claude/worktrees/2\",\"$HOME/agent-team/.claude/worktrees/3\",\"$HOME/agent-team/.claude/worktrees/4\",\"$HOME/agent-team/.claude/worktrees/5\"]"

  # Daniel's no-mistakes fork: merge commits keep upstream's history, so the next update is a merge.
  project -0 no-mistakes
  assert_equal "$(jq -r '[.repo, .base, .delivery, .merge_method, .task_dir, .pool.provider] | join(" ")' <<<"$output")" \
    "Chan-Software-Services/no-mistakes main direct-pr merge .scratch/task git"
  assert_equal "$(jq -r .path <<<"$output")" "$HOME/Documents/projects/personal/no-mistakes"
  assert_equal "$(jq -c '[.required_checks, .docs, .toolkits]' <<<"$output")" '[[],["AGENTS.md"],[]]'
  assert_equal "$(jq -c .local_checks <<<"$output")" \
    '["test -z \"$(gofmt -l .)\"","make lint","go test -race ./...","bash scripts/e2e.sh"]'
  assert_equal "$(jq -c .pool.slots <<<"$output")" \
    "[\"$HOME/Documents/projects/personal/no-mistakes/.claude/worktrees/1\",\"$HOME/Documents/projects/personal/no-mistakes/.claude/worktrees/2\",\"$HOME/Documents/projects/personal/no-mistakes/.claude/worktrees/3\"]"

  # Each project with CI, or the local checks a reviewer and team-merge run, names the tests a
  # builder's change reaches.
  local project
  for project in conventioner agent-team no-mistakes; do
    project -0 "$project" changed_tests
    [[ -n $output ]]
  done
  project -0 agent-team changed_tests
  assert_equal "$output" \
    '`shellcheck -x <script>` for each shell script you changed (CI'"'"'s `shellcheck` job checks those that source it), and each test file you wrote or changed, alone: `tests/vendor/bats-core/bin/bats tests/<name>.bats` (add `-f '"'<part of its name>'"'` for one test) or `node --test tests/toolkits/<name>.test.mjs`'

  # agent-team's builders run CI on their branch; no other project's do.
  project -0 agent-team branch_ci
  assert_equal "$output" ci.yml
  for project in conventioner no-mistakes; do
    project -0 "$project" branch_ci
    assert_equal "$output" ''
  done
}

case_25() {
  project -0 alpha local_checks
  assert_equal "$(jq -c . <<<"$output")" '[]'
  sed -i 's|^toolkits = \[\]$|toolkits = []\nlocal_checks = ["tests/run", "make lint"]|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 beta local_checks
  assert_equal "$(jq -c . <<<"$output")" '["tests/run","make lint"]'
  project -0 --find local_checks "make lint"
  assert_equal "$output" $'alpha\nbeta'

  registry <<'TOML'
[alpha]
repo = "owner/alpha"
path = "alpha"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
local_checks = "tests/run"
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["alpha/1"] }

[beta]
repo = "owner/beta"
path = "beta"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
local_checks = ["tests/run", " ", "a\nb"]
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["beta/1"] }
TOML
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.local_checks: must be a list of strings"
  assert_contains "$stderr" "beta.local_checks: each command must be one line, not empty"
}

# The problem lines of a --check's stderr on stdin, each without its "$PREFIX: <registry>: "
# prefix and with the count line left out, so a test compares them whole: problems <<<"$stderr"
problems() {
  sed -n "s|^$PREFIX: $TEAM_HOME/projects.toml: ||p" | grep -Ev '^[0-9]+ problems?$'
}

case_26() {
  project -0 alpha uptime
  assert_equal "$(jq -c . <<<"$output")" '[]'
  project -0 alpha
  assert_equal "$(jq -c .uptime <<<"$output")" '[]'

  # Conventioner's two checks, as the coordinator adds them, and the tests' stub server on each
  # loopback name; an expect of 200 characters is the longest that fits.
  local long
  long=$(printf 'x%.0s' {1..200})
  cat >>"$TEAM_HOME/projects.toml" <<TOML

[[alpha.uptime]]
name = "api"
url = "https://api.conventioner.io/healthz"
expect = '"status":"ok"'

[[alpha.uptime]]
name = "front-end"
url = "https://conventioner.io/markets"
expect = '<div id="app">'

[[beta.uptime]]
name = "stub-1"
url = "http://127.0.0.1:43210/x"
expect = "ok"

[[beta.uptime]]
name = "stub-2"
url = "http://localhost:43210/x"
expect = "ok"

[[beta.uptime]]
name = "api"
url = "http://[::1]:43210/x"
expect = "$long"
TOML
  project -0 --check
  project -0 alpha uptime
  assert_equal "$(jq -c . <<<"$output")" \
    '[{"name":"api","url":"https://api.conventioner.io/healthz","expect":"\"status\":\"ok\""},{"name":"front-end","url":"https://conventioner.io/markets","expect":"<div id=\"app\">"}]'
  project -0 beta
  assert_equal "$(jq -r '.uptime | map(.name) | join(" ")' <<<"$output")" "stub-1 stub-2 api"
  # A list of tables holds no string, so --find finds nothing in it.
  project -0 --find uptime api
  assert_equal "$output" ""
}

case_27() {
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[[alpha.uptime]]
name = "api"
url = "https://a.example.com/"
expect = "ok"
method = "HEAD"

[[alpha.uptime]]
name = "web"
url = "https://b.example.com/"

[[alpha.uptime]]
name = 1
url = "https://c.example.com/"
expect = "ok"

[[alpha.uptime]]
name = "Api_1"
url = "https://d.example.com/"
expect = "ok"

[[alpha.uptime]]
name = "api"
url = "https://e.example.com/"
expect = "ok"

[[alpha.uptime]]
name = "plain"
url = "http://example.com/x"
expect = "ok"

[[alpha.uptime]]
name = "ftp"
url = "ftp://example.com/"
expect = "ok"

[[alpha.uptime]]
name = "secret"
url = "https://user:pw@example.com/"
expect = "ok"

[[alpha.uptime]]
name = "spaced"
url = "https://example.com/a b"
expect = "ok"

[[alpha.uptime]]
name = "empty"
url = "https://example.com/"
expect = ""
TOML
  project -1 --separate-stderr --check
  assert_equal "$(problems <<<"$stderr")" "alpha.uptime[0]: unknown key 'method'
alpha.uptime[1]: missing required key 'expect'
alpha.uptime[2].name: must be a string
alpha.uptime[3].name: 'Api_1' is lowercase letters, digits and dashes
alpha.uptime[4].name: 'api' is listed twice
alpha.uptime[5].url: 'http://example.com/x' must be https://, or http:// to this machine's loopback
alpha.uptime[6].url: 'ftp://example.com/' must be https://, or http:// to this machine's loopback
alpha.uptime[7].url: must carry no user name or password
alpha.uptime[8].url: must be one line with no spaces
alpha.uptime[9].expect: must be one line, 1 to 200 characters"

  # A long or multi-line expect, a user name alone, an https URL with no host, a control
  # character, and a non-string url and expect.
  local long
  long=$(printf 'x%.0s' {1..201})
  cat >"$TEAM_HOME/extra.toml" <<TOML

[[beta.uptime]]
name = "long"
url = "https://example.com/"
expect = "$long"

[[beta.uptime]]
name = "lines"
url = "https://example.com/"
expect = "a\nb"

[[beta.uptime]]
name = "user"
url = "https://user@example.com/"
expect = "ok"

[[beta.uptime]]
name = "nohost"
url = "https:///healthz"
expect = "ok"

[[beta.uptime]]
name = "tab"
url = "https://example.com/\t"
expect = "ok"

[[beta.uptime]]
name = "types"
url = ["https://example.com/"]
expect = 200
TOML
  sed -i '/^\[\[alpha.uptime\]\]$/,$d' "$TEAM_HOME/projects.toml"
  cat "$TEAM_HOME/extra.toml" >>"$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_equal "$(problems <<<"$stderr")" "beta.uptime[0].expect: must be one line, 1 to 200 characters
beta.uptime[1].expect: must be one line, 1 to 200 characters
beta.uptime[2].url: must carry no user name or password
beta.uptime[3].url: 'https:///healthz' must be https://, or http:// to this machine's loopback
beta.uptime[4].url: must be one line with no spaces
beta.uptime[5].url: must be a string
beta.uptime[5].expect: must be a string"
}

case_28() {
  sed -i 's|^toolkits = \[\]$|toolkits = []\nuptime = "https://example.com/"|' "$TEAM_HOME/projects.toml"
  sed -i '0,/^uptime = .*$/s||uptime = [1, { name = "api", url = "https://example.com/", expect = "ok" }]|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_equal "$(problems <<<"$stderr")" "alpha.uptime: must be a list of tables
beta.uptime: must be a list of tables"
}

case_29() {
  local n project
  for n in $(seq 1 11); do
    project=alpha
    ((n > 6)) && project=beta
    cat >>"$TEAM_HOME/projects.toml" <<TOML

[[$project.uptime]]
name = "check-$n"
url = "https://example.com/$n"
expect = "ok"
TOML
  done
  project -1 --separate-stderr --check
  assert_equal "$(problems <<<"$stderr")" "uptime: 11 checks in all; at most 10 fit one round of teamd's production checks"
  # Ten fit: the last check's five lines go.
  head -n -5 "$TEAM_HOME/projects.toml" >"$TEAM_HOME/ten.toml"
  mv "$TEAM_HOME/ten.toml" "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 beta uptime
  assert_equal "$(jq length <<<"$output")" 4
}

case_30() {
  sed -i 's|^toolkits = \[\]$|toolkits = []\nmodels = { reviewer = "sonnet" }|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.models: moved to the team home's models.toml (sops/models.md)"
  assert_contains "$stderr" "beta.models: moved to the team home's models.toml (sops/models.md)"
  [[ $stderr != *"unknown key"* ]]
  # Only --check refuses the key; every other command reads the project with it.
  project -0 alpha
  assert_equal "$(jq -c .models <<<"$output")" '{"reviewer":"sonnet"}'
  project -0 --find models.reviewer sonnet
  assert_equal "$output" $'alpha\nbeta'
  # An empty table is refused as much: the key itself is retired.
  sed -i 's|^models = .*$|models = {}|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.models: moved to the team home's models.toml (sops/models.md)"
  sed -i '/^models = /d' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha
  assert_equal "$(jq 'has("models")' <<<"$output")" false
  project -1 --separate-stderr alpha models
  assert_contains "$stderr" "alpha has no key 'models'; alpha has: "
  [[ $stderr != *models,* && $stderr != *", models"* ]]
}

case_31() {
  project -0 alpha visibility
  assert_equal "$output" public
  project -0 alpha
  assert_equal "$(jq -r .visibility <<<"$output")" public
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\nvisibility = "private"|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha visibility
  assert_equal "$output" private
  project -0 beta visibility
  assert_equal "$output" public
  project -0 --find visibility private
  assert_equal "$output" alpha

  sed -i 's|^visibility = "private"$|visibility = "internal"|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.visibility: must be one of public, private"
}

case_32() {
  project -0 alpha confine
  assert_equal "$output" off
  project -0 alpha
  assert_equal "$(jq -r .confine <<<"$output")" off
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\nconfine = "on"|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha confine
  assert_equal "$output" on
  project -0 beta confine
  assert_equal "$output" off
  project -0 --find confine on
  assert_equal "$output" alpha

  sed -i 's|^confine = "on"$|confine = "yes"|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.confine: must be one of off, on"
}

case_33() {
  project -0 alpha design_watch
  assert_equal "$output" false
  project -0 alpha
  assert_equal "$(jq -r .design_watch <<<"$output")" false
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\ndesign_watch = true|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha design_watch
  assert_equal "$output" true
  project -0 beta design_watch
  assert_equal "$output" false
  project -0 --find design_watch true
  assert_equal "$output" alpha

  sed -i 's|^design_watch = true$|design_watch = "yes"|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.design_watch: must be true or false"
}

case_34() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  project -0 --find confine on
  assert_equal "$output" agent-team
}

case_35() {
  project -0 alpha changed_tests
  assert_equal "$output" ''
  project -0 alpha
  assert_equal "$(jq -r .changed_tests <<<"$output")" ''
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\nchanged_tests = "`make test-changed` on the packages you changed"|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha changed_tests
  assert_equal "$output" '`make test-changed` on the packages you changed'
  project -0 beta changed_tests
  assert_equal "$output" ''

  local bad
  for bad in '""' '"  "' '"a\\nb"' '["make test"]' '1'; do
    sed -i "s|^changed_tests = .*|changed_tests = $bad|" "$TEAM_HOME/projects.toml"
    project -1 --separate-stderr --check
    assert_contains "$stderr" "alpha.changed_tests: must be one line of text, not empty"
  done
}

case_36() {
  project -0 beta branch_ci
  assert_equal "$output" ''
  project -0 beta
  assert_equal "$(jq -r .branch_ci <<<"$output")" ''
  # beta delivers by direct PR.
  sed -i '/^\[beta\]$/,/^\[beta.pool\]$/s|^toolkits = \[\]$|toolkits = []\nchanged_tests = "`make test-changed`"\nbranch_ci = "ci.yml"|' \
    "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 beta branch_ci
  assert_equal "$output" ci.yml
  project -0 alpha branch_ci
  assert_equal "$output" ''

  local good bad
  for good in '"test.yaml"' '"CI_2-a.b.yml"'; do
    sed -i "s|^branch_ci = .*|branch_ci = $good|" "$TEAM_HOME/projects.toml"
    project -0 --check
  done
  for bad in '""' '"ci"' '"ci.yml "' '".github/workflows/ci.yml"' '"ci.yml\\n"' '"ci.toml"' '"c i.yml"' '["ci.yml"]' '1' 'true'; do
    sed -i "s|^branch_ci = .*|branch_ci = $bad|" "$TEAM_HOME/projects.toml"
    project -1 --separate-stderr --check
    assert_contains "$stderr" "beta.branch_ci: must be a workflow's file name under .github/workflows/, such as \"ci.yml\""
  done
  sed -i 's|^branch_ci = .*|branch_ci = "ci.yml"|' "$TEAM_HOME/projects.toml"

  # Without changed_tests the briefs have no local tests to name.
  sed -i '/^changed_tests = /d' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "beta.branch_ci: needs changed_tests, the tests a builder still runs on the machine"
  [[ $stderr != *delivery* ]]

  # The gate pushes and opens the PR itself, so a gated project runs no CI on a branch.
  sed -i '/^\[alpha\]$/,/^\[alpha.pool\]$/s|^toolkits = \[\]$|toolkits = []\nchanged_tests = "`make test-changed`"|' \
    "$TEAM_HOME/projects.toml"
  sed -i '/^\[beta\]$/,/^\[beta.pool\]$/{/^branch_ci = /d}' "$TEAM_HOME/projects.toml"
  sed -i '/^\[alpha\]$/,/^\[alpha.pool\]$/s|^toolkits = \[\]$|toolkits = []\nbranch_ci = "ci.yml"|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" 'alpha.branch_ci: needs delivery = "direct-pr", not "no-mistakes"'
  [[ $stderr != *changed_tests* ]]
}

case_37() {
  sed -i 's|^docs = \[\]$|docs = []\nmerge_with_plan = true|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "beta.merge_with_plan: retired by T276, since the approved plan is every project's merge word: remove the key"
  [[ $stderr != *"unknown key"* ]]
  project -0 beta
  assert_equal "$(jq -c .merge_with_plan <<<"$output")" true
  sed -i 's|^merge_with_plan = true$|merge_with_plan = false|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "beta.merge_with_plan: retired by T276"
  sed -i '/^merge_with_plan = /d' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha
  assert_equal "$(jq 'has("merge_with_plan")' <<<"$output")" false
}

# A registry of one project, <name>, at <path> under HOME: own_registry <name> <path> [<repo>]
own_registry() {
  registry <<TOML
[$1]
repo = "${3:-owner/$1}"
path = "$2"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["$2/1"] }
TOML
}

# A code checkout of the test's own at ~/projects/tools, a clone with this checkout's bin/ in it,
# which run_bin runs from: own_checkout
own_checkout() {
  export CODE_CHECKOUT
  CODE_CHECKOUT=$(make_repo tools dev)
  copy_bin "$CODE_CHECKOUT/bin"
}

own_case_0() {
  own_checkout
  cat >"$CODE_CHECKOUT/bin/team-own" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/team.sh" "$@"
if own_project "$1"; then echo own; else echo other; fi
SCRIPT
  chmod +x "$CODE_CHECKOUT/bin/team-own"

  own_registry agent-team elsewhere
  run_bin -0 team-own agent-team
  assert_equal "$output" own
  own_registry tools projects/tools
  run_bin -0 team-own tools
  assert_equal "$output" own
  own_registry beta beta
  run_bin -0 team-own beta
  assert_equal "$output" other

  # By repo: the owner/name of the code checkout's origin, in any case, however the URL is spelled.
  local url
  for url in git@github.com:Owner/Code.git https://github.com/owner/code https://github.com/OWNER/code.git/ \
    ssh://git@github.com/owner/Code.git; do
    git -C "${CODE_CHECKOUT:?}" remote set-url origin "$url"
    own_registry beta beta owner/CODE
    run_bin -0 team-own beta
    assert_equal "$output" own
    own_registry beta beta owner/codex
    run_bin -0 team-own beta
    assert_equal "$output" other
  done

  run_bin -1 --separate-stderr team-own gamma
  assert_contains "$stderr" "unknown project 'gamma'"
}

# A worktree of the test's code checkout at ~/projects/tools-wt, with this checkout's bin/ in it,
# which run_bin then runs from: own_worktree
own_worktree() {
  local wt=$HOME/projects/tools-wt
  git -C "${CODE_CHECKOUT:?}" worktree add -q --detach "$wt"
  copy_bin "$wt/bin"
  CODE_CHECKOUT=$wt
}

own_case_1() {
  own_checkout
  local main=$CODE_CHECKOUT
  own_worktree
  cat >"$CODE_CHECKOUT/bin/team-own" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/team.sh" "$@"
if own_project "$1"; then echo own; else echo other; fi
SCRIPT
  chmod +x "$CODE_CHECKOUT/bin/team-own"
  git -C "${main:?}" remote set-url origin git@github.com:owner/tools.git
  own_registry tools projects/tools owner/elsewhere
  run_bin -0 team-own tools
  assert_equal "$output" own
  own_registry tools projects/other owner/elsewhere
  run_bin -0 team-own tools
  assert_equal "$output" other
}

case_38() {
  local known documented
  # The keys from the reader's own lists: a project's, its optional ones, and its pool's and
  # stack's.
  known=$(awk '/^const (PROJECT_STRINGS|PROJECT_LISTS|PROJECT_OPTIONAL|POOL_KEYS|STACK_KEYS): / { inside = 1 }
    inside { while (match($0, /"[a-z_]+"/)) { print substr($0, RSTART + 1, RLENGTH - 2); $0 = substr($0, RSTART + RLENGTH) } }
    inside && /\];/ { inside = 0 }' "$REPO_ROOT/crates/team-model/src/registry.rs" | sort -u)
  project -0 --help=full
  # Each key is a word at the start of a line indented two spaces ("lease, return" names two).
  documented=$(grep -E '^  [a-z_]+(, [a-z_]+)* {2,}' <<<"$output" | sed -E 's/^  //; s/ {2,}.*//; s/, /\n/g' | sort)
  assert_equal "$documented" "$known"
  [[ $(wc -l <<<"$known") -ge 20 ]]
}

# The stack block of the registry shaped like the team home's, on alpha: stack_block <TOML lines>
# appended after its pool, so a test can add or change keys.
stack_block() {
  cat >>"$TEAM_HOME/projects.toml" <<TOML

[alpha.stack]
$(cat)
TOML
}

case_39() {
  stack_block <<'TOML'
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["backend", "frontend"]
TOML
  project -0 --check
  project -0 alpha stack.compose
  assert_equal "$output" "scripts/compose.sh"
  project -0 alpha stack
  assert_equal "$(jq -c . <<<"$output")" \
    '{"compose":"scripts/compose.sh","seed":"scripts/seed.sh","log_services":["backend","frontend"],"images":[],"legacy_images":[]}'
  # A project without one has none.
  project -0 beta
  assert_equal "$(jq -c 'has("stack")' <<<"$output")" false
  project -0 --find stack.compose scripts/compose.sh
  assert_equal "$output" alpha
}

case_40() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 conventioner stack
  assert_equal "$(jq -c . <<<"$output")" \
    '{"compose":"scripts/th-compose.sh","seed":"scripts/seed_fixture.sh","log_services":["backend","frontend"],"images":["conventioner/backend","conventioner/frontend"],"legacy_images":["nmtest-[0-9]+-(backend|frontend)","nmfix-.*","nmtest-t12-.*","conventioner-[0-9]+-(backend|frontend)"],"legacy_gate":"nmtest-[0-9]+"}'
}

case_41() {
  stack_block <<'TOML'
compose = "/opt/compose.sh"
log_services = "backend"
images = [1]
legacy_gate = ["nmtest-[0-9]+"]
ports = "auto"
TOML
  sed -i 's|^\[beta.pool\]$|stack = "compose.sh"\n\n[beta.pool]|' "$TEAM_HOME/projects.toml"
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[gamma]
repo = "owner/gamma"
path = "gamma"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["gamma/1"] }
stack = { compose = 7, seed = "../seed.sh", log_services = [], legacy_images = "nmfix-.*" }
TOML
  project -1 --separate-stderr --check
  assert_equal "$output" ""
  local expected
  for expected in \
    "alpha.stack: missing required key 'seed'" \
    "alpha.stack: unknown key 'ports'" \
    "alpha.stack.compose: '/opt/compose.sh' must be a relative path" \
    "alpha.stack.log_services: must be a list of strings" \
    "alpha.stack.images: must be a list of strings" \
    "alpha.stack.legacy_gate: must be a string" \
    "beta.stack: must be a table" \
    "gamma.stack.compose: must be a string" \
    "gamma.stack.seed: '../seed.sh' must be a relative path" \
    "gamma.stack.legacy_images: must be a list of strings"; do
    assert_contains "$stderr" "$expected"
  done
}

case_42() {
  stack_block <<'TOML'
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = []
images = ["conventioner/backend"]
legacy_images = ["nmtest-(backend", 'nmtest-\d+', 'nmfix-\.old', "nmtest-(?!t12).*", "conventioner-[0-9]+-(backend|frontend)"]
legacy_gate = 'nmtest-\w+'
TOML
  project -1 --separate-stderr --check
  # The regex crate's words for a pattern that does not compile.
  local expected unclosed="unclosed group"
  for expected in \
    "alpha.stack.legacy_images: 'nmtest-(backend' is not a valid pattern: $unclosed" \
    "alpha.stack.legacy_images: 'nmtest-\\d+' uses a backslash class, which Bash and jq read differently; use a bracket expression such as [0-9]" \
    "alpha.stack.legacy_images: 'nmtest-(?!t12).*' uses a (?...) group, a lookaround or another extension Bash does not read" \
    "alpha.stack.legacy_gate: 'nmtest-\\w+' uses a backslash class, which Bash and jq read differently; use a bracket expression such as [0-9]"; do
    assert_contains "$stderr" "$expected"
  done
  # An escaped literal and the plain forms pass.
  [[ $stderr != *"nmfix-"* && $stderr != *"conventioner-"* ]]
  assert_contains "$stderr" "4 problems"
}

# The moves table is the one of the checkout the caller runs from, TEAM_LIB's repo-moves.json, so a
# test's own copy of bin/ may move a repo that the built-in table does not.
case_43() {
  local lib=$BATS_TEST_TMPDIR/lib
  mkdir -p "$lib"
  echo '{"moves": [{"from": "old-owner/alpha", "to": "owner/alpha", "on": "2026-11-14"}]}' >"$lib/repo-moves.json"
  sed -i 's#^repo = "owner/alpha"#repo = "old-owner/alpha"#' "$TEAM_HOME/projects.toml"
  project_bare -0 --find repo owner/alpha
  assert_equal "$output" ""
  TEAM_LIB=$lib project_bare -0 --find repo owner/alpha
  assert_equal "$output" alpha
  TEAM_LIB=$lib project_bare -1 --separate-stderr --check
  assert_contains "$stderr" "alpha: repo old-owner/alpha moved to owner/alpha"
}

case_44() {
  project -0 alpha docs_check
  assert_equal "$output" ''
  project -0 alpha
  assert_equal "$(jq -r .docs_check <<<"$output")" ''
  assert_contains "$(jq -r 'keys_unsorted | join(" ")' <<<"$output")" "changed_tests docs_check branch_ci"
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\ndocs_check = "git fetch -q origin main \&\& scripts/docs-check"|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha docs_check
  assert_equal "$output" 'git fetch -q origin main && scripts/docs-check'
  project -0 beta docs_check
  assert_equal "$output" ''

  local bad
  for bad in '""' '"  "' '"a\\nb"' '["scripts/docs-check"]' '1'; do
    sed -i "s|^docs_check = .*|docs_check = $bad|" "$TEAM_HOME/projects.toml"
    project -1 --separate-stderr --check
    assert_contains "$stderr" "alpha.docs_check: must be one line of text, not empty"
  done
}

case_45() {
  project -0 alpha notes_look
  assert_equal "$output" false
  sed -i '0,/^toolkits = \[\]$/s||toolkits = []\nnotes_look = true|' "$TEAM_HOME/projects.toml"
  project -0 --check
  project -0 alpha notes_look
  assert_equal "$output" true
  project -0 beta notes_look
  assert_equal "$output" false
  project -0 --find notes_look true
  assert_equal "$output" alpha

  sed -i 's|^notes_look = true$|notes_look = "yes"|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha.notes_look: must be true or false"

  sed -i 's|^notes_look = "yes"$|notes_look = true\ndesign_watch = true|' "$TEAM_HOME/projects.toml"
  project -1 --separate-stderr --check
  assert_contains "$stderr" "alpha: design_watch and notes_look are both true"
  project -0 alpha notes_look
  assert_equal "$output" true
}

CASES=(
  'case_0|a project prints as JSON with every rooted path absolute'
  'case_1|one dotted key prints strings bare and lists and tables as JSON'
  'case_2|--list prints the project names in file order'
  'case_3|an unknown project is refused naming the known ones'
  'case_4|an unknown key is refused naming the keys that exist where it was looked up'
  'case_5|--find names the projects whose key holds a value: repo in any case, paths as the same file however spelled'
  'case_6|--find repo matches across a move of bin/lib/repo-moves.json both ways, in any case'
  'case_7|--check names a repo that is a move'\''s from with the repo to set, which every other command still reads'
  'case_8|--check names the no-mistakes fork under its old owner with the repo to set, and --find repo finds it by either'
  'case_9|--check lists a moved repo with the registry'\''s other problems, in one run'
  'case_10|a malformed command line is a usage error'
  'case_11|--help prints the header'
  'case_12|--check passes a valid registry'
  'case_13|--check reports every problem at once'
  'case_14|--check refuses wrong types, rooted paths and git pools with treehouse keys'
  'case_15|a git pool may list no slots, and a treehouse pool may not'
  'case_16|--check refuses a project named coordinator, the team home'\''s memory folder'
  'case_17|--check refuses a project named task, all or own, which the default word'\''s withdrawals and the short list read as scopes'
  'case_18|--check refuses TOML that does not parse and a registry that is missing'
  'case_19|reading a broken registry is refused with its problems'
  'case_20|with TEAM_HOME unset it reads the registry of the team home ~/.config/agent-team/home names'
  'case_21|TEAM_HOME, when set, wins over ~/.config/agent-team/home'
  'case_22|with neither TEAM_HOME nor ~/.config/agent-team/home it refuses with the setting'\''s fix, never reading the checkout'\''s registry'
  'case_23|a setting naming a missing directory, or none, is refused with the path and the file it came from'
  'case_24|a registry shaped like the team home'\''s passes --check and holds every project'
  'case_25|local_checks is optional, defaults to none, and must be one-line commands'
  'case_26|uptime is optional, defaults to none, and reads back as the project'\''s production checks'
  'case_27|--check refuses a malformed uptime check with a line naming the project, the check and the rule'
  'case_28|--check refuses an uptime that is not a list of tables'
  'case_29|--check refuses more than 10 uptime checks across the registry, the limit of one round'
  'case_30|--check refuses models as moved to the team home'\''s models.toml, which every other command reads'
  'case_31|visibility is optional, public by default, and public or private'
  'case_32|confine is optional, off by default, and off or on'
  'case_33|design_watch is optional, false by default, and true or false'
  'case_34|the fixture registry confines one project'
  'case_35|changed_tests is optional, empty by default, and one line of text'
  'case_36|branch_ci is optional, none by default, and a workflow file name on a direct-pr project with changed_tests'
  'case_37|--check refuses merge_with_plan as retired by T276, which every other command reads'
  'case_38|--help documents every key the registry may hold, and no other'
  'case_39|an optional stack block reads whole and by dotted key, with its optional lists empty'
  'case_40|the fixture registry'\''s conventioner stack block passes --check and reads back'
  'case_41|--check refuses a stack block'\''s missing and unknown keys, wrong types and rooted paths'
  'case_42|--check refuses a stack pattern that does not compile, uses a backslash class or a lookaround'
  'case_43|the moves table is the running checkout'\''s (TEAM_LIB), else the built-in one'
  'case_44|docs_check is optional, empty by default, and one line of text'
  'case_45|notes_look is optional, false by default, true or false, and not true beside design_watch'
)
for entry in "${CASES[@]}"; do
  bats_test_function --description "${entry#*|}" -- "${entry%%|*}"
done

# The two cases of the shell library's own_project, which asks team_project.
bats_test_function --description 'own_project is true for the team'\''s own project, by name, by path or by repo, and false for another' -- own_case_0
bats_test_function --description 'run from a worktree of the code checkout, the project at the checkout'\''s main worktree is the team'\''s own' -- own_case_1
