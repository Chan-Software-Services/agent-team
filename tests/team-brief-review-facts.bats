#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt is helpers/common.bash's task_worktree's
# team-brief: the facts of a diff each review brief lists under ## Tests and dependencies, which
# bin/lib/review_facts.py reads from git: the tests a head drops (dropped_tests) and the direct
# dependencies it adds or changes (dependencies). Projects home (direct-pr, base main) and conv
# (no-mistakes, base dev, so its briefs before the PR are the before-pr/ ones); each task's worktree
# is a linked worktree of its project's checkout, with real git.
# team-brief.bats holds the rest of team-brief's tests.

load helpers/common

setup() {
  sandbox
  export TEAM_HOME=$HOME/agent-team-records
  mkdir -p "$TEAM_HOME/tasks"
  : >"$TEAM_HOME/ledger.jsonl"
  # teamd's preferences record with no preference, without which team-brief warns.
  preferences_record
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[conv]
repo = "Chan-Software-Services/Conventioner"
path = "Documents/projects/personal/Conventioner"
base = "dev"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[conv.pool]
provider = "treehouse"
lease = "scripts/th-lease.sh"
return = "scripts/th-return.sh"
slots = [".treehouse/Conventioner-d4c77a/3/Conventioner", ".treehouse/Conventioner-d4c77a/4/Conventioner"]

[home]
repo = "Chan-Software-Services/agent-team"
path = "agent-team"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".work/task"
docs = []
toolkits = []

[home.pool]
provider = "git"
slots = ["agent-team/.claude/worktrees/1", "agent-team/.claude/worktrees/2"]
TOML
  pr=https://github.com/Chan-Software-Services/agent-team/pull/9
}

# event <task> <kind> '<jq object of the other fields>': append one ledger line.
event() {
  jq -cn --arg task "$1" --arg event "$2" "{ts: \"2026-10-22T10:00:00Z\", task: \$task, event: \$event} + $3" \
    >>"$TEAM_HOME/ledger.jsonl"
}

# open_task <task> <project> <branch> <worktree under $HOME> [<path>]: the events team-open writes.
open_task() {
  mkdir -p "$TEAM_HOME/tasks/$1"
  event "$1" opened "$(jq -cn --arg p "$2" --arg b "$3" --arg wt "$HOME/$4" --arg path "${5:-feature}" \
    '{project: $p, path: $path, type: "feat", title: "the tooling", branch: $b, base: "dev",
      base_sha: "aba9d074", worktree: $wt}')"
  event "$1" conversation '{conversation: "1563000000000000012"}'
}

open_t14() { open_task T14 home feat/T14-team-tooling agent-team/.claude/worktrees/2; }
open_t12() { open_task T12 conv fix/T12-rate-limit .treehouse/Conventioner-d4c77a/4/Conventioner; }

# put <file under wt> <line>...: write the lines to the file, making its directory.
put() {
  mkdir -p "$(dirname "$wt/$1")"
  printf '%s\n' "${@:2}" >"$wt/$1"
}

# commit_all <subject>: commit everything in wt, printing the commit's full sha.
commit_all() {
  git -C "${wt:?}" add -A
  git -C "${wt:?}" commit -q -m "$1"
  git -C "${wt:?}" rev-parse HEAD
}

# task_repo <task> <base>: the task's worktree as a linked worktree of its project's checkout,
# <base> with one commit, and the task's branch checked out from it (task_worktree). Sets wt.
task_repo() {
  task_worktree "$@"
}

# on_base <task> <base>: what the caller wrote into wt since task_repo, committed on the task's
# branch, which has no commit of its own yet, and made <base> and origin's <base> too. Call it as
# "task_repo; put...; on_base".
on_base() {
  commit_all "chore: the base's tests" >/dev/null
  git -C "${wt:?}" push -q origin "HEAD:$2"
  git -C "${wt:?}" branch -q -f "$2" HEAD
}

# dropped <brief path>: the value the brief's record holds for dropped_tests.
dropped() {
  jq -r .values.dropped_tests "${1%.md}.json"
}

# deps <brief path>: the value the brief's record holds for dependencies.
deps() {
  jq -r .values.dependencies "${1%.md}.json"
}

# spec <line>...: write T14's spec.md, in the worktree's task directory, which git does not track.
spec() {
  mkdir -p "$wt/.work/task"
  printf '%s\n' "$@" >"$wt/.work/task/spec.md"
}

# review <head>: T14's reviewer brief of <head>, printing its path.
review() {
  run_bin -0 --separate-stderr team-brief T14 reviewer --force --set pr="$pr" --set head="$1" --set checks=c
  assert_equal "$stderr" ""
}

@test "bats: a removed test, a deleted file's and a skip marker added are listed; a test moved between files is not" {
  open_t14
  task_repo T14 main
  put tests/a.bats '@test "one" {' '  true' '}' '@test "two" {' '  true' '}' "@test 'moves' {" '  true' '}'
  put tests/b.bats '@test "stays" {' '  true' '}'
  put tests/gone.bats '@test "goes with its file" {' '  true' '}'
  on_base T14 main
  put tests/a.bats '@test "one" {' '  skip "flaky"' '  true' '}'
  put tests/b.bats '@test "stays" {' '  true' '}' "  @test 'moves' {" '  true' '}'
  rm "$wt/tests/gone.bats"
  head=$(commit_all "test: drop some")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`tests/a.bats\`: \`two\`, removed
- \`tests/a.bats\`: 1 more skip marker, the first \`skip\`
- \`tests/gone.bats\`: \`goes with its file\`, removed with its file"
  assert_contains "$(<"$output")" "$(dropped "$output")"
}

@test "JavaScript and TypeScript: a removed test, a deleted file's, skip and focus markers added; a moved test and a non-test file are not listed" {
  open_t14
  task_repo T14 main
  put web/cart.test.ts 'describe("cart", () => {' '  test("totals the cart", () => {});' "  it('adds', () => {});" \
    '  it.each([1, 2])("moves %d", () => {});' '});'
  put web/list.spec.ts 'it("lists", () => {});'
  put src/old.test.js 'test(`goes`, () => {});'
  put web/cart.ts 'test("not a test file", () => {});'
  on_base T14 main
  put web/cart.test.ts 'describe("cart", () => {' "  it.skip('adds', () => {});" '  xit("waits", () => {});' '});'
  put web/list.spec.ts 'it.only("lists", () => {});' 'it.each([1, 2])("moves %d", () => {});'
  rm "$wt/src/old.test.js"
  put web/cart.ts ''
  head=$(commit_all "test: drop some")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`src/old.test.js\`: \`goes\`, removed with its file
- \`web/cart.test.ts\`: \`totals the cart\`, removed
- \`web/cart.test.ts\`: 2 more skip markers, the first \`it.skip(\`
- \`web/list.spec.ts\`: 1 more focus marker, the first \`it.only(\`"
}

@test "Python: a removed test, a deleted file's and skip markers added are listed; a test moved between files is not" {
  open_t14
  task_repo T14 main
  put back-end/tests/test_auth.py 'def test_login():' '    pass' 'async def test_logout():' '    pass' \
    'def test_moves():' '    pass'
  put back-end/tests/test_other.py 'def test_stays():' '    pass'
  put back-end/legacy_test.py 'def test_legacy():' '    pass'
  on_base T14 main
  # The markers in double quotes: the data check reads a quote, @ and a dotted name as an address.
  put back-end/tests/test_auth.py "@pytest.mark.skip" 'async def test_logout():' '    pass' \
    "@pytest.mark.skipif(True, reason='slow')" 'def test_later():' '    pass'
  put back-end/tests/test_other.py 'def test_stays():' '    pass' '' 'def test_moves():' '    pass'
  rm "$wt/back-end/legacy_test.py"
  head=$(commit_all "test: drop some")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`back-end/legacy_test.py\`: \`test_legacy\`, removed with its file
- \`back-end/tests/test_auth.py\`: \`test_login\`, removed
- \`back-end/tests/test_auth.py\`: 2 more skip markers, the first \`@pytest.mark.skip\`"
}

@test "Go: a removed test, a deleted file's and a skip marker added are listed; a test moved between files is not" {
  open_t14
  task_repo T14 main
  put pkg/cart_test.go 'package pkg' 'func TestTotal(t *testing.T) {}' 'func FuzzParse(f *testing.F) {' '}' \
    'func TestMoves(t *testing.T) {}'
  put pkg/list_test.go 'package pkg' 'func TestList(t *testing.T) {}'
  put pkg/old_test.go 'package pkg' 'func TestOld(t *testing.T) {}'
  on_base T14 main
  put pkg/cart_test.go 'package pkg' 'func FuzzParse(f *testing.F) {' '	t.Skip("flaky")' '}'
  put pkg/list_test.go 'package pkg' 'func TestList(t *testing.T) {}' 'func TestMoves(t *testing.T) {}'
  rm "$wt/pkg/old_test.go"
  head=$(commit_all "test: drop some")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`pkg/cart_test.go\`: \`TestTotal\`, removed
- \`pkg/cart_test.go\`: 1 more skip marker, the first \`t.Skip(\`
- \`pkg/old_test.go\`: \`TestOld\`, removed with its file"
}

@test "Rust: a removed, renamed or deleted file's test, one under src/ and ignore markers added are listed; a test moved between files is not" {
  open_t14
  task_repo T14 main
  # A quote as a character literal first, which opens no string that would hide what follows.
  put crates/a/tests/cart.rs "const QUOTE: char = '\"';" '#[test]' 'fn totals() {}' '#[test]' 'fn old_name() {}' \
    '#[test]' '#[cfg(unix)]' '// Why it runs alone.' '' '#[should_panic(expected = "full")]' 'fn refuses_a_full_cart() {}' \
    '#[test]' 'fn flaky() {}' '#[test]' 'fn moves() {}' \
    '#[tokio::test(flavor = "current_thread")]' 'async fn waits() {}' '#[test] fn one_line() {}'
  put crates/a/tests/list.rs '#[test]' 'fn stays() {}'
  put crates/a/src/lib.rs 'pub fn total() {}' '#[cfg(test)]' 'mod tests {' '    #[tokio::test]' \
    '    pub(crate) async fn adds_up() {}' '}'
  put crates/a/tests/gone.rs '#[test]' 'fn goes_with_its_file() {}'
  put crates/a/tests/parked.rs '#[test]' 'fn parked_total() {}'
  on_base T14 main
  put crates/a/tests/cart.rs "const QUOTE: char = '\"';" '#[test]' 'fn new_name() {}' \
    '#[test]' '#[ignore = "flaky on CI"]' 'fn flaky() {}'
  put crates/a/tests/list.rs '#[test]' '#[cfg_attr(' '    target_os = "macos",' '    ignore' ')]' 'fn stays() {}' \
    '#[test]' 'fn moves() {}'
  put crates/a/src/lib.rs 'pub fn total() {}'
  rm "$wt/crates/a/tests/gone.rs"
  mv "$wt/crates/a/tests/parked.rs" "$wt/crates/a/tests/parked.rs.off"
  head=$(commit_all "test: drop some")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`crates/a/src/lib.rs\`: \`adds_up\`, removed
- \`crates/a/tests/cart.rs\`: \`totals\`, removed
- \`crates/a/tests/cart.rs\`: \`old_name\`, removed
- \`crates/a/tests/cart.rs\`: \`refuses_a_full_cart\`, removed
- \`crates/a/tests/cart.rs\`: \`waits\`, removed
- \`crates/a/tests/cart.rs\`: \`one_line\`, removed
- \`crates/a/tests/cart.rs\`: 1 more skip marker, the first \`#[ignore]\`
- \`crates/a/tests/gone.rs\`: \`goes_with_its_file\`, removed with its file
- \`crates/a/tests/list.rs\`: 1 more skip marker, the first \`#[cfg_attr(.., ignore)]\`
- \`crates/a/tests/parked.rs.off\`: \`parked_total\`, removed"
}

@test "Rust: comments, strings, #[cfg(test)] and a file with no test declare no test and mark nothing" {
  open_t14
  task_repo T14 main
  put crates/a/src/lib.rs 'pub fn total() -> u32 { 1 }' '#[cfg(test)]' 'mod tests {}' \
    '// #[test]' '// fn in_a_line_comment() {}' '/* /* nested */' '#[test]' 'fn in_a_block_comment() {}' '*/' \
    'const SOURCE: &str = r#"' 'one " quote' '#[test]' 'fn in_a_raw_string() {}' '"#;'
  local macro=('macro_rules! written {' '    ($($name:ident),*) => {$(' '        #[test]' '        fn $name() {}' '    )*};' '}')
  put crates/a/tests/written.rs "${macro[@]}" 'written!(adds, drops);'
  on_base T14 main
  put crates/a/tests/written.rs "${macro[@]}" 'written!(adds);'
  put crates/a/src/lib.rs 'pub fn total() -> u32 { 2 }' '// #[ignore]' '/// Not #[ignore = "yet"].' \
    'const HINT: &str = "add \" #[ignore] to skip";'
  head=$(commit_all "refactor: change the code alone")
  review "$head"
  assert_equal "$(dropped "$output")" \
    "\`origin/main...$head\` removes, skips and focuses no test it can read: no \`@test\` (bats), \`it(\` or \`test(\` (JavaScript and TypeScript), \`def test_\` (Python), \`func Test\` (Go) or \`#[test]\` function (Rust) is gone, and no changed test file holds more skip or focus markers than before. A Rust test whose name a macro fills in, or that a use of a macro writes without spelling it out, is not read, so look for one by hand."
}

@test "a test removed while another of its name stays is listed, by each name's count over the changed test files; a move between files still is not" {
  open_t14
  task_repo T14 main
  put web/a.test.ts 'describe("cart", () => {' '  it("works", () => {});' '});' \
    'describe("list", () => {' '  it("works", () => {});' '});'
  put back-end/tests/test_views.py 'class TestCreate:' '    def test_create(self):' '        pass' \
    'class TestUpdate:' '    def test_create(self):' '        pass' '    def test_moves(self):' '        pass'
  put back-end/tests/test_other.py 'def test_stays():' '    pass'
  on_base T14 main
  put web/a.test.ts 'describe("cart", () => {' '  it("works", () => {});' '});'
  put back-end/tests/test_views.py 'class TestCreate:' '    def test_create(self):' '        pass'
  put back-end/tests/test_other.py 'def test_stays():' '    pass' 'def test_moves():' '    pass'
  head=$(commit_all "test: drop the duplicates")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`back-end/tests/test_views.py\`: \`test_create\`, removed
- \`web/a.test.ts\`: \`works\`, removed"
}

@test "a head that drops no test gets one line saying so, and the base's own removals are not the head's" {
  open_t14
  task_repo T14 main
  put tests/a.bats '@test "one" {' '  true' '}'
  on_base T14 main
  put tests/a.bats '@test "one" {' '  true' '}' '@test "two" {' '  true' '}'
  put work.txt work
  head=$(commit_all "test: add one")
  # The base drops its own test after the branch left it.
  git -C "${wt:?}" checkout -q main
  put tests/a.bats ''
  commit_all "test: the base's own removal" >/dev/null
  git -C "${wt:?}" push -q origin main
  git -C "${wt:?}" checkout -q feat/T14-team-tooling
  review "$head"
  assert_equal "$(dropped "$output")" \
    "\`origin/main...$head\` removes, skips and focuses no test it can read: no \`@test\` (bats), \`it(\` or \`test(\` (JavaScript and TypeScript), \`def test_\` (Python), \`func Test\` (Go) or \`#[test]\` function (Rust) is gone, and no changed test file holds more skip or focus markers than before. A Rust test whose name a macro fills in, or that a use of a macro writes without spelling it out, is not read, so look for one by hand."
}

@test "the list holds 30 items, then one line naming how many more and their files" {
  open_t14
  task_repo T14 main
  local n lines=()
  for n in $(seq 1 30); do lines+=("@test \"a$n\" {" '}'); done
  put tests/a.bats "${lines[@]}"
  put tests/b.bats '@test "b1" {' '}'
  put tests/c.bats '@test "c1" {' '}'
  on_base T14 main
  put tests/a.bats ''
  put tests/b.bats ''
  put tests/c.bats ''
  head=$(commit_all "test: drop them all")
  review "$head"
  local value
  value=$(dropped "$output")
  [[ $(grep -c '^- `tests/a.bats`: `a[0-9]*`, removed$' <<<"$value") -eq 30 ]]
  [[ $(grep -c '^- ' <<<"$value") -eq 31 ]]
  assert_equal "$(tail -n 1 <<<"$value")" '- and 2 more in `tests/b.bats`, `tests/c.bats`'
}

@test "a name or path with a backtick is written as a JSON string, and a file that cannot be read is listed for reading by hand" {
  open_t14
  task_repo T14 main
  put tests/a.bats '@test "runs `team-next`" {' '}'
  put 'tests/odd`name.bats' '@test "plain" {' '}'
  put tests/test_bytes.py 'def test_one():' '    pass'
  put $'tests/two\nlines.bats' '@test "split name" {' '}'
  put tests/zz.bats '@test "read after it" {' '}'
  on_base T14 main
  put tests/a.bats ''
  put 'tests/odd`name.bats' ''
  printf 'def test_one():\n    pass # \xff\n' >"$wt/tests/test_bytes.py"
  put $'tests/two\nlines.bats' ''
  put tests/zz.bats ''
  head=$(commit_all "test: odd ones")
  review "$head"
  assert_equal "$(dropped "$output")" "\`origin/main...$head\` drops these tests:

- \`tests/a.bats\`: \`\"runs \\u0060team-next\\u0060\"\`, removed
- \`\"tests/odd\\u0060name.bats\"\`: \`plain\`, removed
- \`tests/test_bytes.py\`: cannot be read at \`${head:0:8}\`: read its diff by hand
- \`\"tests/two\\nlines.bats\"\`: \`split name\`, removed
- \`tests/zz.bats\`: \`read after it\`, removed"
}

@test "dropped_tests is never set, and a list git cannot give is refused with its reason, nothing written" {
  open_t14
  task_repo T14 main
  local head orphan before
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -1 team-brief T14 reviewer --set pr="$pr" --set head="$head" --set checks=c --set "dropped_tests=none"
  assert_equal "$output" "team-brief: dropped_tests is derived by git from the base and the head the brief names; it cannot be set"
  # A head that shares no history with the base, in a template that lists only the dropped tests,
  # so the instruction files' own refusal does not come first.
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/templates/briefs"
  copy_bin "$code/bin"
  printf '%s\n' '{{head}}' '{{dropped_tests}}' >"$code/templates/briefs/x.md"
  git -C "${wt:?}" checkout -q --orphan elsewhere
  put other.txt other
  orphan=$(commit_all "chore: unrelated")
  git -C "${wt:?}" checkout -q -f feat/T14-team-tooling
  before=$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)
  guard_sandbox
  run "$code/bin/team-brief" T14 x --set head="$orphan"
  assert_equal "$status" 1
  assert_contains "$output" "team-brief: cannot list the dropped tests origin/main...$orphan changes in ~/agent-team/.claude/worktrees/2 (fatal: "
  assert_contains "$output" "no merge base)"
  assert_equal "$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)" "$before"
  # With the base in reach, the same template renders.
  run "$code/bin/team-brief" T14 x --set head="$head"
  assert_equal "$status" 0
}

@test "package.json: each section's added and changed dependencies are listed, named or not in spec.md; a move between sections with the same spec is not" {
  open_t14
  task_repo T14 main
  put front-end/package.json '{"name": "web", "version": "1.0.0",' \
    '  "dependencies": {"react": "^18.2.0", "moves": "1.0.0", "bumps-and-moves": "1.0.0"},' \
    '  "devDependencies": {"vitest": "^1.0.0"}}'
  on_base T14 main
  put front-end/package.json '{"name": "web", "version": "2.0.0", "scripts": {"test": "vitest"},' \
    '  "dependencies": {"react": "^18.3.0", "zod": "^3.23.0"},' \
    '  "devDependencies": {"vitest": "^1.0.0", "moves": "1.0.0", "bumps-and-moves": "2.0.0"},' \
    '  "peerDependencies": {"@types/react": "^18"},' \
    '  "optionalDependencies": {"fsevents": "2.3.3"}}'
  head=$(commit_all "feat: new dependencies")
  spec 'The cart validates with Zod, and React moves up a minor.' 'It types against @types/react.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`front-end/package.json\`: \`react\` \`^18.2.0\` to \`^18.3.0\` in \`dependencies\`, named in \`spec.md\`
- \`front-end/package.json\`: \`zod\` added at \`^3.23.0\` in \`dependencies\`, named in \`spec.md\`
- \`front-end/package.json\`: \`bumps-and-moves\` \`1.0.0\` to \`2.0.0\` in \`devDependencies\`, not named in \`spec.md\`
- \`front-end/package.json\`: \`@types/react\` added at \`^18\` in \`peerDependencies\`, named in \`spec.md\`
- \`front-end/package.json\`: \`fsevents\` added at \`2.3.3\` in \`optionalDependencies\`, not named in \`spec.md\`"
  assert_contains "$(<"$output")" "$(deps "$output")"
}

@test "requirements*.txt: names as PEP 503 normalizes them, extras and comments dropped, option lines skipped and an -e or URL line listed whole" {
  open_t14
  task_repo T14 main
  put back-end/requirements.txt '# the service' '-r base.txt' 'requests>=2.31  # http' 'Django_REST..framework==3.14'
  on_base T14 main
  put back-end/requirements.txt '# the service' '-r base.txt' '--index-url https://pypi.example.com/simple' \
    '-c constraints.txt' '' 'requests[security]>=2.32  # http' 'Django_REST..framework==3.14' 'PyYAML' \
    '-e ./libs/shared' 'wheel @ https://files.example.com/wheel-0.43.0-py3-none-any.whl'
  put back-end/requirements-dev.txt 'pytest==8.2.0'
  put back-end/notes.txt 'black==24.1.0'
  head=$(commit_all "feat: new dependencies")
  spec 'Parse the config with pyyaml; requests moves up.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`back-end/requirements-dev.txt\`: \`pytest\` added at \`==8.2.0\`, not named in \`spec.md\`
- \`back-end/requirements.txt\`: \`requests\` \`>=2.31\` to \`>=2.32\`, named in \`spec.md\`
- \`back-end/requirements.txt\`: \`pyyaml\` added with no version, named in \`spec.md\`
- \`back-end/requirements.txt\`: \`-e ./libs/shared\` added, not named in \`spec.md\`
- \`back-end/requirements.txt\`: \`wheel @ https://files.example.com/wheel-0.43.0-py3-none-any.whl\` added, not named in \`spec.md\`"
}

@test "requirements*.txt: an unchanged name keeps its line though its case or punctuation changes, and a URL line that changes is listed whole with its old one" {
  open_t14
  task_repo T14 main
  put requirements.txt 'Flask_Login==0.6.3' 'wheel @ https://files.example.com/wheel-0.42.0-py3-none-any.whl'
  on_base T14 main
  put requirements.txt 'flask-login==0.6.3' 'wheel @ https://files.example.com/wheel-0.43.0-py3-none-any.whl'
  head=$(commit_all "build: tidy")
  spec 'Nothing on dependencies.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`requirements.txt\`: \`wheel @ https://files.example.com/wheel-0.43.0-py3-none-any.whl\` changed from \`wheel @ https://files.example.com/wheel-0.42.0-py3-none-any.whl\`, not named in \`spec.md\`"
}

@test "requirements*.in: a compiled requirements*.txt beside one is a lock file, not read, and its .in's added line is listed" {
  open_t14
  task_repo T14 main
  # The hash is built at run time, so no key-shaped text is written out in the file.
  hash=sha256:$(printf 'lock' | sha256sum | cut -d' ' -f1)
  put back-end/requirements.in 'flask'
  put back-end/requirements.txt '# This file was autogenerated by uv via the following command:' \
    '#    uv pip compile --generate-hashes requirements.in -o requirements.txt' \
    "flask==3.0.0 \\" "    --hash=$hash" '    # via -r requirements.in' \
    "blinker==1.8.0 \\" "    --hash=$hash" '    # via flask'
  on_base T14 main
  put back-end/requirements.in 'flask' 'httpx'
  put back-end/requirements.txt '# This file was autogenerated by uv via the following command:' \
    '#    uv pip compile --generate-hashes requirements.in -o requirements.txt' \
    "anyio==4.4.0 \\" "    --hash=$hash" '    # via httpx' \
    "blinker==1.9.0 \\" "    --hash=$hash" '    # via flask' \
    "flask==3.0.0 \\" "    --hash=$hash" '    # via -r requirements.in' \
    "httpx==0.27.0 \\" "    --hash=$hash" '    # via -r requirements.in'
  head=$(commit_all "feat: fetch with httpx")
  spec 'Fetch the feeds with httpx.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`back-end/requirements.in\`: \`httpx\` added with no version, named in \`spec.md\`"
}

@test "requirements*.txt: one holding --hash options is a lock file, not read, and a line's trailing backslash is no part of its spec" {
  open_t14
  task_repo T14 main
  hash=sha256:$(printf 'lock' | sha256sum | cut -d' ' -f1)
  put tools/requirements.txt "black==24.1.0 \\" "    --hash=$hash"
  put requirements.txt 'requests>=2.31'
  on_base T14 main
  put tools/requirements.txt "black==24.2.0 \\" "    --hash=$hash" "ruff==0.4.0 \\" "    --hash=$hash"
  put requirements.txt "requests>=2.32 \\" '    # pinned for the retry fix'
  head=$(commit_all "build: bump")
  spec 'Nothing on dependencies.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`requirements.txt\`: \`requests\` \`>=2.31\` to \`>=2.32\`, not named in \`spec.md\`"
}

@test "go.mod: single and block require lines are listed, added or changed, but not those marked indirect" {
  open_t14
  task_repo T14 main
  put go.mod 'module example.com/gate' '' 'go 1.22' '' 'require golang.org/x/sync v0.7.0' '' 'require (' \
    '	github.com/spf13/cobra v1.8.0' '	golang.org/x/text v0.14.0 // indirect' ')'
  on_base T14 main
  put go.mod 'module example.com/gate' '' 'go 1.23' '' 'require golang.org/x/sync v0.8.0' '' 'require (' \
    '	github.com/spf13/cobra v1.8.0' '	github.com/stretchr/testify v1.9.0 // tests' \
    '	golang.org/x/text v0.15.0 // indirect' '	golang.org/x/mod v0.17.0 // indirect' ')'
  head=$(commit_all "build: bump sync")
  spec 'Bump golang.org/x/sync for errgroup.SetLimit.'
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`go.mod\`: \`golang.org/x/sync\` \`v0.7.0\` to \`v0.8.0\`, named in \`spec.md\`
- \`go.mod\`: \`github.com/stretchr/testify\` added at \`v1.9.0\`, not named in \`spec.md\`"
}

@test "a package.json that is not JSON at the head is listed for reading by hand, and with no spec.md each item says so" {
  open_t14
  task_repo T14 main
  put package.json '{"dependencies": {"left-pad": "1.0.0"}}'
  put tools/package.json '{"dependencies": {}}'
  on_base T14 main
  put package.json '{"dependencies": {"left-pad": "1.0.0",}}'
  put tools/package.json '{"dependencies": {"esbuild": "0.21.5"}}'
  head=$(commit_all "build: tools")
  review "$head"
  assert_equal "$(deps "$output")" "\`origin/main...$head\` adds or changes these direct dependencies:

- \`package.json\`: cannot be read at \`${head:0:8}\`: read its diff by hand
- \`tools/package.json\`: \`esbuild\` added at \`0.21.5\` in \`dependencies\`, not named: the task directory has no \`spec.md\`"
}

@test "a head that changes no direct dependency gets one line saying so: a lock file, a removal and the base's own changes are not the head's" {
  open_t14
  task_repo T14 main
  put package.json '{"dependencies": {"left-pad": "1.0.0", "goes": "1.0.0"}}'
  put package-lock.json '{"lockfileVersion": 3}'
  on_base T14 main
  put package.json '{"dependencies": {"left-pad": "1.0.0"}}'
  put package-lock.json '{"lockfileVersion": 3, "packages": {}}'
  head=$(commit_all "build: drop one")
  # The base adds its own dependency after the branch left it.
  git -C "${wt:?}" checkout -q main
  put go.mod 'module example.com/x' 'require golang.org/x/sync v0.8.0'
  commit_all "build: the base's own dependency" >/dev/null
  git -C "${wt:?}" push -q origin main
  git -C "${wt:?}" checkout -q feat/T14-team-tooling
  review "$head"
  assert_equal "$(deps "$output")" \
    "\`origin/main...$head\` adds and changes no direct dependency in a \`package.json\`, \`requirements*.in\`, \`requirements*.txt\` or \`go.mod\`, lock files aside."
}

@test "the dependency list holds 30 items, then one line naming how many more and their manifests" {
  open_t14
  task_repo T14 main
  local n lines=()
  for n in $(seq 1 30); do lines+=("dep-$n==1.0"); done
  put requirements.txt "${lines[@]}"
  put web/package.json '{"dependencies": {"zod": "^3.23.0"}}'
  head=$(commit_all "build: many")
  review "$head"
  local value
  value=$(deps "$output")
  [[ $(grep -c '^- `requirements.txt`: `dep-[0-9]*` added at `==1.0`, not named' <<<"$value") -eq 30 ]]
  [[ $(grep -c '^- ' <<<"$value") -eq 31 ]]
  assert_equal "$(tail -n 1 <<<"$value")" '- and 1 more in `web/package.json`'
}

@test "dependencies is never set, and a list git cannot give is refused with its reason, nothing written" {
  open_t14
  task_repo T14 main
  local head orphan before
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -1 team-brief T14 reviewer --set pr="$pr" --set head="$head" --set checks=c --set "dependencies=none"
  assert_equal "$output" "team-brief: dependencies is derived by git from the base and the head the brief names; it cannot be set"
  # A head that shares no history with the base, in a template that lists only the dependencies,
  # so the other derived values' refusals do not come first.
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/templates/briefs"
  copy_bin "$code/bin"
  printf '%s\n' '{{head}}' '{{dependencies}}' >"$code/templates/briefs/x.md"
  git -C "${wt:?}" checkout -q --orphan elsewhere
  put other.txt other
  orphan=$(commit_all "chore: unrelated")
  git -C "${wt:?}" checkout -q -f feat/T14-team-tooling
  before=$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)
  guard_sandbox
  run "$code/bin/team-brief" T14 x --set head="$orphan"
  assert_equal "$status" 1
  assert_contains "$output" "team-brief: cannot list the dependencies origin/main...$orphan changes in ~/agent-team/.claude/worktrees/2 (fatal: "
  assert_contains "$output" "no merge base)"
  assert_equal "$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)" "$before"
  run "$code/bin/team-brief" T14 x --set head="$head"
  assert_equal "$status" 0
}

@test "every review brief holds the Tests and dependencies section right after the instruction files, the re-reviews' sentence their own, ending with the dependencies and their rule" {
  open_t14
  open_t12
  task_repo T12 dev
  put tests/a.bats '@test "one" {' '}'
  on_base T12 dev
  put tests/a.bats ''
  local reviewed12 head12 reviewed14 head14 brief template next section
  reviewed12=$(commit_all "test: the first cut")
  put work.txt fix
  head12=$(commit_all "fix: finding 2")
  event T12 review "$(jq -cn --arg h "$reviewed12" '{verdict: "findings", head: $h, sent_back: [2]}')"
  task_repo T14 main
  reviewed14=$(git -C "${wt:?}" rev-parse HEAD)
  put work.txt fix
  head14=$(commit_all "fix: finding 2")
  event T14 review "$(jq -cn --arg h "$reviewed14" '{verdict: "findings", head: $h, sent_back: [2]}')"
  # T12's are a gated project's briefs before its PR, the before-pr/ ones; T14's a PR's.
  run_bin -0 team-brief T12 reviewer --name review --set head="$head12" --set checks=c
  run_bin -0 team-brief T12 rereview --name rereview --set head="$head12"
  run_bin -0 team-brief T12 verify --name verify --set head="$head12" --set findings=2
  run_bin -0 team-brief T14 reviewer --name review --set pr="$pr" --set head="$head14" --set checks=c
  run_bin -0 team-brief T14 rereview --name rereview --set pr="$pr" --set head="$head14"
  run_bin -0 team-brief T14 verify --name verify --set pr="$pr" --set head="$head14" --set findings=2
  assert_contains "$(<"$TEAM_HOME/tasks/T12/brief-rereview.md")" "No PR yet: reviewed at"
  assert_contains "$(<"$TEAM_HOME/tasks/T12/brief-verify.md")" "No PR yet: reviewed at"
  local rule="Name each listed dependency in \`review.md\` with its version; one \`spec.md\` does not name is \`blocking\`: the builder removes it, or the PR records Daniel's decision to keep it."
  local first="An assertion, test or check the change loosens counts as dropped too (a wider match or tolerance, a test marked to fail, retry or run less, a check turned off), every commit on the branch included, whoever made it: name each dropped test and each loosening in \`review.md\` with the reason the change gives for it; one with no reason is **blocking**"
  for brief in "$TEAM_HOME"/tasks/T1[24]/brief-*.md; do
    template=${brief##*brief-}
    # The next heading after the instruction files is this section, holding the value and the
    # sentence, the re-reviews' with their own ending.
    next=$(sed -n '/^## Instruction and settings files$/,${/^## /p}' "$brief" | sed -n 2p)
    assert_equal "$next" "## Tests and dependencies"
    assert_contains "$(sed -n '/^## Tests and dependencies$/,/^## [^T]/p' "$brief")" "$(dropped "$brief")

$first"
    if [[ $template == review.md ]]; then
      grep -qxF "$first." "$brief"
    else
      grep -qxF "$first, and one an earlier review of this task named needs no new word." "$brief"
    fi
    # The section ends with the dependencies and their rule.
    section=$(sed -n '/^## Tests and dependencies$/,/^## [^T]/p' "$brief" | sed '$d')
    [[ $section == *"$first"*"

$(deps "$brief")

$rule" ]]
  done
  assert_contains "$(dropped "$TEAM_HOME/tasks/T12/brief-review.md")" '- `tests/a.bats`: `one`, removed'
}

@test "a review brief from a task worktree whose .git file names another git directory derives its facts with the recorded one, as from the untouched worktree" {
  local facts
  open_t14
  task_repo T14 main
  put tests/a.bats '@test "one" {' '  true' '}' '@test "two" {' '  true' '}'
  put requirements.txt 'requests==2.31'
  on_base T14 main
  put tests/a.bats '@test "one" {' '  true' '}'
  put requirements.txt 'requests==2.32'
  put CLAUDE.md 'Run the tests.'
  head=$(commit_all "feat: the change")
  review "$head"
  facts=$(jq -c '.values | {instruction_files, dropped_tests, dependencies}' "${output%.md}.json")
  assert_contains "$facts" '- `CLAUDE.md`, added'
  assert_contains "$facts" '- `tests/a.bats`: `two`, removed'
  assert_contains "$facts" '- `requirements.txt`: `requests` `==2.31` to `==2.32`'
  redirect_worktree_git "$wt"
  git -C "${wt:?}" status >/dev/null 2>&1 || true
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
  review "$head"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(jq -c '.values | {instruction_files, dropped_tests, dependencies}' "${output%.md}.json")" "$facts"
}

@test "--help documents dropped_tests and dependencies beside instruction_files" {
  run_bin -0 team-brief --help
  assert_contains "$output" "dropped_tests, in the same templates, is derived the same way and never set:"
  assert_contains "$output" "dependencies, in the same templates, is derived the same way and never set:"
}

# proofs <brief path>: the value the brief's record holds for proofs.
proofs() {
  jq -r .values.proofs "${1%.md}.json"
}

# proof_doc <name> <covers>: write docs/proofs/<name>.md in wt, covering the paths in <covers>.
proof_doc() {
  put "docs/proofs/$1.md" '---' 'kind: proof' "covers: [$2]" 'task: T14' 'verified: 2026-12-17' '---' '' \
    '# A scan reads each byte' '' '## Metric' 'Bytes read.'
}

@test "proofs: a proof whose covered file the range changes, and one whose covered directory holds a changed file, are listed; one the range leaves alone is not" {
  open_t14
  task_repo T14 main
  proof_doc scan 'src/scan.rs'
  proof_doc tree 'other.txt, lib/'
  proof_doc idle 'idle.txt, quiet/'
  put src/scan.rs 'fn scan() {}'
  put lib/deep/a.txt a
  put idle.txt idle
  on_base T14 main
  put src/scan.rs 'fn scan() { read() }'
  put lib/deep/a.txt b
  head=$(commit_all "perf: scan")
  review "$head"
  assert_equal "$(proofs "$output")" "\`origin/main...$head\` touches code these proofs cover, or edits or deletes them:

- \`docs/proofs/scan.md\` covers \`src/scan.rs\`, which this change touches: say in \`review.md\` whether its model, bound and measurement still hold; a proof this change breaks is **blocking**, fixed by updating the proof with a fresh audit, or the change; a proof with a \`## Machine check\` is checked again at the new code, or loses that section and its directory in the same PR, and a recorded blob that differs from the one at the head is **blocking**
- \`docs/proofs/tree.md\` covers \`lib/\`, which this change touches: say in \`review.md\` whether its model, bound and measurement still hold; a proof this change breaks is **blocking**, fixed by updating the proof with a fresh audit, or the change; a proof with a \`## Machine check\` is checked again at the new code, or loses that section and its directory in the same PR, and a recorded blob that differs from the one at the head is **blocking**"
}

@test "proofs: a proof whose covers name several paths the range changes has each of them named in its one line" {
  open_t14
  task_repo T14 main
  proof_doc two 'idle.txt, src/scan.rs, lib/'
  proof_doc three 'src/scan.rs, lib/deep/a.txt, other.txt'
  put src/scan.rs 'fn scan() {}'
  put lib/deep/a.txt a
  put idle.txt idle
  put other.txt o
  on_base T14 main
  put src/scan.rs 'fn scan() { read() }'
  put lib/deep/a.txt b
  put other.txt p
  head=$(commit_all "perf: scan")
  review "$head"
  local value
  value=$(proofs "$output")
  assert_contains "$value" "- \`docs/proofs/two.md\` covers \`src/scan.rs\` and \`lib/\`, which this change touches:"
  assert_contains "$value" "- \`docs/proofs/three.md\` covers \`src/scan.rs\`, \`lib/deep/a.txt\` and \`other.txt\`, which this change touches:"
  [[ $(grep -c '^- ' <<<"$value") -eq 2 ]]
}

@test "proofs: a proof the range edits is listed for a fresh audit, and also as touched when it covers a path the range changes" {
  open_t14
  task_repo T14 main
  proof_doc scan 'src/scan.rs'
  proof_doc kept 'kept.txt'
  put src/scan.rs 'fn scan() {}'
  on_base T14 main
  put src/scan.rs 'fn scan() { read() }'
  proof_doc scan 'src/scan.rs'
  put docs/proofs/scan.md '---' 'kind: proof' 'covers: [src/scan.rs]' 'task: T14' 'verified: 2026-12-18' '---' '' '# A scan' '' '## Metric' 'Bytes.'
  put docs/proofs/new.md '---' 'kind: proof' 'covers: [new.txt]' 'task: T14' 'verified: 2026-12-18' '---' '' '# New' '' '## Metric' 'Bytes.'
  head=$(commit_all "perf: scan and its proof")
  review "$head"
  local value
  value=$(proofs "$output")
  assert_contains "$value" "- \`docs/proofs/new.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)"
  assert_contains "$value" "- \`docs/proofs/scan.md\` covers \`src/scan.rs\`, which this change touches:"
  assert_contains "$value" "- \`docs/proofs/scan.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)"
  [[ $value != *kept.md* ]]
  [[ $(grep -c '^- ' <<<"$value") -eq 3 ]]
  # By proof path, a proof's touched line before its edited one.
  assert_equal "$(grep '^- ' <<<"$value" | sed 's/^- `\([^`]*\)`.*which this change \([a-z]*\).*/\1 \2/')" "docs/proofs/new.md edits
docs/proofs/scan.md touches
docs/proofs/scan.md edits"
}

@test "proofs: a proof the range deletes is listed, and so is one it renames away" {
  open_t14
  task_repo T14 main
  proof_doc gone 'gone.txt'
  proof_doc moved 'moved.txt'
  on_base T14 main
  rm "$wt/docs/proofs/gone.md"
  git -C "${wt:?}" mv docs/proofs/moved.md docs/proofs/renamed.md
  head=$(commit_all "docs: drop a proof")
  review "$head"
  local value
  value=$(proofs "$output")
  assert_contains "$value" "- \`docs/proofs/gone.md\`, which this change deletes: say in \`review.md\` why the bound no longer needs stating, else it is **blocking**"
  assert_contains "$value" "- \`docs/proofs/moved.md\`, which this change deletes: say in \`review.md\` why the bound no longer needs stating, else it is **blocking**"
  assert_contains "$value" "- \`docs/proofs/renamed.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)"
  [[ $(grep -c '^- ' <<<"$value") -eq 3 ]]
}

@test "proofs: a file one level below docs/proofs/<name>.md is no proof, even where the range changes the code it covers" {
  open_t14
  task_repo T14 main
  put src/scan.rs 'fn scan() {}'
  on_base T14 main
  put src/scan.rs 'fn scan() { 1 }'
  mkdir -p "$wt/docs/proofs/sub"
  put docs/proofs/sub/x.md '---' 'kind: proof' 'covers: [src/scan.rs]' 'task: T14' 'verified: 2026-12-17' '---' '' '# Nested'
  head=$(commit_all "perf: change the scan")
  review "$head"
  assert_contains "$(proofs "$output")" "touches no code a proof under \`docs/proofs/\` covers, and edits or deletes no proof."
}

@test "proofs: a proof whose covers cannot be read, and one that is not UTF-8, are listed for reading by hand" {
  open_t14
  task_repo T14 main
  put docs/proofs/nokey.md '---' 'kind: proof' 'task: T14' '---'
  put docs/proofs/nofront.md '# Not a proof'
  put docs/proofs/ok.md '---' 'kind: proof' 'covers: [ok.txt]' 'task: T14' 'verified: 2026-12-17' '---'
  printf -- '---\ncovers: [x.txt] # \xff\n---\n' >"$wt/docs/proofs/bytes.md"
  put docs/proofs/notes.txt 'not a proof, whatever it holds'
  put other.txt other
  head=$(commit_all "docs: proofs")
  review "$head"
  assert_equal "$(proofs "$output")" "\`origin/main...$head\` touches code these proofs cover, or edits or deletes them:

- \`docs/proofs/bytes.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)
- \`docs/proofs/bytes.md\`: cannot be read at \`${head:0:8}\`: read its diff by hand
- \`docs/proofs/nofront.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)
- \`docs/proofs/nofront.md\`: cannot be read at \`${head:0:8}\`: read its diff by hand
- \`docs/proofs/nokey.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)
- \`docs/proofs/nokey.md\`: cannot be read at \`${head:0:8}\`: read its diff by hand
- \`docs/proofs/ok.md\`, which this change edits, so it needs a fresh audit before the merge (\`team proof packet\`)"
}

@test "proofs: a range that touches no covered code and edits no proof gets one line saying so, and the base's own changes are not the head's" {
  open_t14
  task_repo T14 main
  proof_doc scan 'src/scan.rs'
  put src/scan.rs 'fn scan() {}'
  on_base T14 main
  put work.txt work
  head=$(commit_all "feat: unrelated")
  git -C "${wt:?}" checkout -q main
  put src/scan.rs 'fn scan() { read() }'
  commit_all "perf: the base's own change" >/dev/null
  git -C "${wt:?}" push -q origin main
  git -C "${wt:?}" checkout -q feat/T14-team-tooling
  review "$head"
  assert_equal "$(proofs "$output")" \
    "\`origin/main...$head\` touches no code a proof under \`docs/proofs/\` covers, and edits or deletes no proof."
}

@test "a repository with no proof directory gets the one line too" {
  open_t14
  task_repo T14 main
  put work.txt work
  head=$(commit_all "feat: work")
  review "$head"
  assert_equal "$(proofs "$output")" \
    "\`origin/main...$head\` touches no code a proof under \`docs/proofs/\` covers, and edits or deletes no proof."
}

@test "the proofs list holds 30 items, then one line naming how many more and their proofs" {
  open_t14
  task_repo T14 main
  local n
  for n in $(seq 1 32); do
    proof_doc "p$(printf '%02d' "$n")" 'src/'
  done
  put src/a.txt a
  on_base T14 main
  put src/a.txt b
  head=$(commit_all "perf: touch it all")
  review "$head"
  local value
  value=$(proofs "$output")
  [[ $(grep -c '^- `docs/proofs/p[0-9]*.md` covers `src/`, which this change touches' <<<"$value") -eq 30 ]]
  [[ $(grep -c '^- ' <<<"$value") -eq 31 ]]
  assert_equal "$(tail -n 1 <<<"$value")" '- and 2 more in `docs/proofs/p31.md`, `docs/proofs/p32.md`'
}

@test "a proof path with a backtick is written as a JSON string" {
  open_t14
  task_repo T14 main
  put 'docs/proofs/odd`name.md' '---' 'kind: proof' 'covers: [src/]' 'task: T14' 'verified: 2026-12-17' '---'
  put src/a.txt a
  on_base T14 main
  put src/a.txt b
  head=$(commit_all "perf: touch it")
  review "$head"
  assert_contains "$(proofs "$output")" '- `"docs/proofs/odd\u0060name.md"` covers `src/`, which this change touches'
}

@test "proofs is never set, and a list git cannot give is refused with its reason, nothing written" {
  open_t14
  task_repo T14 main
  local head orphan before
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -1 team-brief T14 reviewer --set pr="$pr" --set head="$head" --set checks=c --set "proofs=none"
  assert_equal "$output" "team-brief: proofs is derived by git from the base and the head the brief names; it cannot be set"
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/templates/briefs"
  copy_bin "$code/bin"
  printf '%s\n' '{{head}}' '{{proofs}}' >"$code/templates/briefs/x.md"
  git -C "${wt:?}" checkout -q --orphan elsewhere
  put other.txt other
  orphan=$(commit_all "chore: unrelated")
  git -C "${wt:?}" checkout -q -f feat/T14-team-tooling
  before=$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)
  guard_sandbox
  run "$code/bin/team-brief" T14 x --set head="$orphan"
  assert_equal "$status" 1
  assert_contains "$output" "team-brief: cannot list the proofs origin/main...$orphan changes in ~/agent-team/.claude/worktrees/2 (fatal: "
  assert_contains "$output" "no merge base)"
  assert_equal "$(cd "$TEAM_HOME/tasks" && find . -type f -printf '%P %s\n' | sort)" "$before"
  run "$code/bin/team-brief" T14 x --set head="$head"
  assert_equal "$status" 0
}

@test "review_facts.py proofs refuses a range it cannot read with git's reason, as its other subcommands do" {
  open_t14
  task_repo T14 main
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run python3 -I "$BATS_TEST_DIRNAME/../bin/lib/review_facts.py" proofs "$wt" refs/remotes/origin/main "$head"
  assert_equal "$status" 0
  assert_equal "$output" "[]"
  run python3 -I "$BATS_TEST_DIRNAME/../bin/lib/review_facts.py" proofs "$wt" refs/remotes/origin/main no-such-head
  assert_equal "$status" 1
  assert_contains "$output" "fatal: "
  run python3 -I "$BATS_TEST_DIRNAME/../bin/lib/review_facts.py" proofs "$wt" refs/remotes/origin/main
  assert_equal "$status" 2
}

@test "every review brief holds the Proofs section right after the Tests and dependencies one, and the files outside the scope after it" {
  open_t14
  open_t12
  task_repo T12 dev
  put src/a.txt a
  proof_doc scan 'src/'
  on_base T12 dev
  put src/a.txt b
  local reviewed12 head12 reviewed14 head14 brief next
  reviewed12=$(commit_all "perf: touch it")
  put work.txt fix
  head12=$(commit_all "fix: finding 2")
  event T12 review "$(jq -cn --arg h "$reviewed12" '{verdict: "findings", head: $h, sent_back: [2]}')"
  task_repo T14 main
  reviewed14=$(git -C "${wt:?}" rev-parse HEAD)
  put work.txt fix
  head14=$(commit_all "fix: finding 2")
  event T14 review "$(jq -cn --arg h "$reviewed14" '{verdict: "findings", head: $h, sent_back: [2]}')"
  run_bin -0 team-brief T12 reviewer --name review --set head="$head12" --set checks=c
  run_bin -0 team-brief T12 rereview --name rereview --set head="$head12"
  run_bin -0 team-brief T12 verify --name verify --set head="$head12" --set findings=2
  run_bin -0 team-brief T14 reviewer --name review --set pr="$pr" --set head="$head14" --set checks=c
  run_bin -0 team-brief T14 rereview --name rereview --set pr="$pr" --set head="$head14"
  run_bin -0 team-brief T14 verify --name verify --set pr="$pr" --set head="$head14" --set findings=2
  for brief in "$TEAM_HOME"/tasks/T1[24]/brief-*.md; do
    next=$(sed -n '/^## Tests and dependencies$/,${/^## /p}' "$brief" | sed -n 2p)
    assert_equal "$next" "## Proofs"
    next=$(sed -n '/^## Proofs$/,${/^## /p}' "$brief" | sed -n 2p)
    assert_equal "$next" "## Files outside the approved scope"
    assert_contains "$(sed -n '/^## Proofs$/,/^## [^P]/p' "$brief")" "$(proofs "$brief")"
  done
  assert_contains "$(proofs "$TEAM_HOME/tasks/T12/brief-review.md")" '- `docs/proofs/scan.md` covers `src/`, which this change touches'
}

# approved <scope as JSON>: T14's plan approved with that scope, null for none.
approved() {
  event T14 plan-approved "$(jq -cn --argjson scope "$1" \
    '{by: "coordinator", plan: "f00d"} + (if $scope == null then {} else {scope: $scope} end)')"
}

# outside <brief path>: the value the brief's record holds for outside_scope.
outside() {
  jq -r .values.outside_scope "${1%.md}.json"
}

@test "a review brief lists each changed path outside the approved scope, a rename's old path too, and its record holds them as a list" {
  open_t14
  task_repo T14 main
  put src/kept.txt kept
  put docs/old.md "a page" "of several lines" "that a rename keeps"
  put docs/gone.md gone
  on_base T14 main
  put src/kept.txt changed
  put 'extra/a`b.txt' one
  mkdir -p "$wt/src/pages"
  git -C "${wt:?}" mv docs/old.md src/pages/new.md
  git -C "${wt:?}" rm -q docs/gone.md
  put README.md top
  approved '["src/", "README.md"]'
  local head brief
  head=$(commit_all "feat: more than planned")
  review "$head"
  brief=$output
  assert_equal "$(jq -c '.outside_scope | sort' "${brief%.md}.json")" '["docs/gone.md","docs/old.md","extra/a`b.txt"]'
  assert_contains "$(outside "$brief")" "\`origin/main...$head\` changes these paths outside the approved scope (\`src/\`, \`README.md\`)"
  assert_equal "$(outside "$brief" | grep '^- `' | sort)" "$(printf '%s\n' '- `"extra/a\u0060b.txt"`' '- `docs/gone.md`' '- `docs/old.md`, renamed to `src/pages/new.md`' | sort)"
  assert_contains "$(outside "$brief")" "Answer for each: does the approved change need it, and do the plan's goal and decisions stay as they are?"
  assert_contains "$(sed -n '/^## Files outside the approved scope$/,/^## [^F]/p' "$brief")" "$(outside "$brief")"
}

@test "a review brief says so where no changed path is outside the scope, and where no approval records one" {
  open_t14
  task_repo T14 main
  put src/a.txt a
  local head
  head=$(commit_all "feat: as planned")
  review "$head"
  assert_equal "$(outside "$output")" 'The task has no plan approval that records a scope, so no changed path is outside it: leave `confirmed` out of the report.'
  assert_equal "$(jq -c .outside_scope "${output%.md}.json")" '[]'
  approved null
  review "$head"
  assert_equal "$(jq -c .outside_scope "${output%.md}.json")" '[]'
  approved '["src/"]'
  review "$head"
  assert_equal "$(outside "$output")" "\`origin/main...$head\` changes no path outside the approved scope: leave \`confirmed\` out of the report."
  assert_equal "$(jq -c .outside_scope "${output%.md}.json")" '[]'
}

@test "a review brief lists several thousand paths outside the scope" {
  open_t14
  task_repo T14 main
  local head i dir=generated/a-directory-with-a-name-long-enough-to-fill-an-argument
  mkdir -p "$wt/$dir"
  for ((i = 0; i < 3000; i++)); do : >"$wt/$dir/$i.txt"; done
  approved '["src/"]'
  head=$(commit_all "feat: many files")
  review "$head"
  assert_equal "$(jq '.outside_scope | length' "${output%.md}.json")" 3000
  assert_equal "$(grep -c "^- \`$dir/[0-9]*.txt\`\$" "$output")" 3000
}

@test "outside_scope is never set" {
  open_t14
  task_repo T14 main
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -1 team-brief T14 reviewer --set pr="$pr" --set head="$head" --set checks=c --set "outside_scope=none"
  assert_equal "$output" "team-brief: outside_scope is derived by git from the base and the head the brief names; it cannot be set"
}

@test "an optimize task's review brief holds the reviewer's path partial, a feature task's none" {
  open_task T14 home feat/T14-team-tooling agent-team/.claude/worktrees/2 optimize
  open_task T12 home feat/T12-other agent-team/.claude/worktrees/1
  task_repo T14 main
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -0 team-brief T14 reviewer --set pr="$pr" --set head="$head" --set checks=c
  assert_contains "$(<"$TEAM_HOME/tasks/T14/brief.md")" $'\n\n## This is an optimize task\n\nThe PR must add or change a proof under `docs/proofs/`, in the shape of `'"$(cd "$BATS_TEST_DIRNAME/.." && pwd)"'/templates/proof.md`'
  [[ $(<"$TEAM_HOME/tasks/T14/brief.md") != *$'\n\n\n## Rules'* ]]
  task_repo T12 main
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -0 team-brief T12 reviewer --set pr="$pr" --set head="$head" --set checks=c
  [[ $(<"$TEAM_HOME/tasks/T12/brief.md") != *"optimize task"* ]]
  [[ $(<"$TEAM_HOME/tasks/T12/brief.md") != *$'\n\n\n## Rules'* ]]
}

@test "--help documents proofs and outside_scope beside dropped_tests and dependencies" {
  run_bin -0 team-brief --help
  assert_contains "$output" "proofs, in the same templates, is derived the same way and never set:"
  assert_contains "$output" "a --set of a task fact, of instruction_files, of dropped_tests, of
dependencies, of proofs or of outside_scope, and an existing brief without --force."
  assert_contains "$output" "outside_scope, in the same templates, is derived from the same diff and never set:"
}
