#!/usr/bin/env bats
# tests/rust-tree-rules, the rules of docs/rust-core.md that the Rust tree's text can show, held to
# the fixture trees under tests/fixtures/rust-tree-rules/: a clean tree passes; a crate without the
# workspace's lints and one whose root lacks #![forbid(unsafe_code)] as its first inner attribute,
# or has no root, are named; a number of 17 digits or more under crates/ or in a .toml file of the
# root is named by its path and line, never quoted; the direct calls and outside names of team-core,
# the direct calls of team-model, the direct file calls of teamd and what it starts, tests apart,
# the lines of any crate that write a ledger event's key by name, team-model's event module apart,
# the impls of Platform, Vcs or Harness written in a crate's tests, and the lines of a teamd test
# file that build a home or start an engine of its own, outside crates/teamd/tests/home/, are held
# to the tree's list of exceptions, both ways, and a bad line of that list is named; with no
# argument it reads the checkout's own tree, which passes; and a missing tree and a malformed
# command line are refused.
# Each long number is built as its test runs, so no file of the repository holds one.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/rust-tree-rules
why="(docs/rust-core.md, Comments and unsafe)"
long="a number of 17 digits or more, which could be a real id (docs/rust-core.md, Crates and their rules)"

# A number of <n> digits, and the same with an underscore between each two.
digits() {
  local n=$1 number
  printf -v number '%*s' "$n" ''
  echo "${number// /7}"
}
underscored() {
  local number
  number=$(digits "$1" | sed 's/./_&/g')
  echo "${number#_}"
}

# A copy of the clean fixture, at $tree, for a test to write numbers into.
clean_copy() {
  tree=$BATS_TEST_TMPDIR/tree
  cp -R "$fixtures/clean" "$tree"
}

list=tests/rust-tree-exceptions
cite="(docs/rust-core.md, Crates and their rules)"
port="reach the machine through a port $cite"
outside="the core names no outside system $cite"
unlisted="start a background job as an entry of the list in crates/teamd/src/background.rs $cite"
housed="start the engine from the test home of crates/teamd/tests/home/, which has both starts $cite"
scripted="script the port's fake instead, adding a switch to it if it lacks one (docs/rust-core.md, Ports and adapters)"

# A copy of the listed fixture, at $tree, whose crates hold just what its list says.
listed_copy() {
  tree=$BATS_TEST_TMPDIR/tree
  cp -R "$fixtures/listed" "$tree"
}

# The check names exactly <output> on $tree.
named() {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" "$1"
  assert_equal "$stderr" ""
}

@test "a tree whose crates take the workspace's lints and forbid unsafe code passes with no output" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a crate without [lints] workspace = true is named, a lints table of its own and workspace = false included" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-lints"
  assert_equal "$output" "crates/alpha/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/beta/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/gamma/Cargo.toml: no [lints] with workspace = true, which every crate takes $why"
}

@test "a root without #![forbid(unsafe_code)] first among its inner attributes, or no root, is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-forbid"
  assert_equal "$output" "crates/alpha/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/beta/src/main.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/delta: no src/lib.rs or src/main.rs, the root that holds #![forbid(unsafe_code)] $why
crates/gamma/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why"
}

@test "a number of 17 digits or more, underscores between them or not, is named by path and line in any file under crates/ and any .toml at the root, never quoted" {
  clean_copy
  mkdir -p "$tree/crates/alpha/tests/fixtures"
  printf '%s\n' 'const SHORT: u64 = 1001;' "const ID: u64 = $(digits 17);" >"$tree/crates/alpha/src/ids.rs"
  printf '%s\n' "const GROUPED: u64 = $(underscored 17);" >"$tree/crates/alpha/src/grouped.rs"
  printf '%s\n' '{}' '{}' "{\"id\": \"x$(digits 40)y\"}" >"$tree/crates/alpha/tests/fixtures/lines.jsonl"
  printf '%s\n' '[workspace]' "# $(digits 19)" >"$tree/Cargo.toml"
  printf '\0\n%s\n' "$(digits 17)" >"$tree/crates/beta/blob.bin"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" "Cargo.toml:2: $long
crates/alpha/src/grouped.rs:1: $long
crates/alpha/src/ids.rs:2: $long
crates/alpha/tests/fixtures/lines.jsonl:3: $long
crates/beta/blob.bin:2: $long"
  assert_equal "$stderr" ""
}

@test "a number of 16 digits passes, as do a longer one in Cargo.lock and one outside crates/ and the root's .toml files" {
  clean_copy
  mkdir -p "$tree/docs"
  printf '%s\n' "const ID: u64 = $(digits 16);" "const GROUPED: u64 = $(underscored 16);" \
    "const PARTED: &str = \"$(digits 16)__$(digits 16) $(digits 16)-$(digits 16)\";" >"$tree/crates/alpha/src/ids.rs"
  echo "checksum = \"$(digits 64)\"" >"$tree/Cargo.lock"
  digits 19 >"$tree/README.md"
  digits 19 >"$tree/docs/settings.toml"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a tree whose crates hold just what its list says passes: test modules, tests.rs, teamd's other kinds, team-model's names and look-alike words are not counted" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/listed"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a raw string's closing brace in column 1 does not end the test module that holds it" {
  listed_copy
  printf '%s\n' '#[cfg(test)]' 'mod tests {' '    const LINE: &str = r#"{' '  "a": 1' '}"#;' '' \
    '    #[test]' '    fn reaches_the_machine() {' '        let _ = std::fs::read("x");' '    }' '}' \
    >"$tree/crates/team-core/src/raw.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a tree with no list is held to an empty one, and the code after a test module is read" {
  listed_copy
  rm "${tree:?}/$list"
  named "crates/team-core/src/ledger.rs: 1 lines of clock, 0 in $list: $port
  crates/team-core/src/ledger.rs:20
crates/team-core/src/ledger.rs: 1 lines of files, 0 in $list: $port
  crates/team-core/src/ledger.rs:2
crates/team-core/src/lib.rs: 1 lines of names, 0 in $list: $outside
  crates/team-core/src/lib.rs:9
crates/teamd/src/main.rs: 2 lines of files, 0 in $list: $port
  crates/teamd/src/main.rs:11
  crates/teamd/src/main.rs:12"
}

@test "each kind's words are counted a line once: all but spawn in team-core, all but names and spawn in team-model, files and spawn in teamd" {
  listed_copy
  local -A words=(
    [clock]='SystemTime::now();
Instant::now();
jiff::Timestamp::now();
Zoned::now();
at.unwrap_or_else(Instant::now);
TimeZone::system();
SystemClock.read();
start.elapsed();'
    [env]='use std::env;
env::var(name);'
    [files]='use std::fs;
fs::read(path);
File::open(path);
File::create(path);
File::options();
OpenOptions::new();
DirBuilder::new();
path.is_dir();
path.is_file();
path.is_symlink();
path.exists();
path.try_exists();
path.metadata();
path.symlink_metadata();
path.canonicalize();
path.read_dir();
path.read_link();
Path::is_dir(path);
let check = std::path::Path::is_dir;
paths.filter(Path::exists);
paths.map_or(Path::is_file, other);
std::fs::File::open(std::fs::canonicalize(path));'
    [names]='"Discord";
"claude";
"GitHub";
"opencode";
"systemd";
"LAUNCHD";
"macOS";
"a discord on linux";'
    [net]='use std::net;
net::Shutdown::Both;
UnixStream::pair();
UnixListener::bind(path);
UnixDatagram::unbound();
TcpStream::connect(address);
TcpListener::bind(address);'
    [os]='use std::os::fd::AsFd;
rustix::io::dup(file);'
    [process]='use std::process;
process::id();
Command::new(program);'
    [spawn]='tokio::spawn(work());
tokio::task::spawn(work());
spawn(work());
thread::spawn(move || watch());
runs.map(tokio::spawn);
use tokio::task::{spawn, yield_now};
tokio::task::spawn_local(work());
use tokio::task::{JoinHandle, JoinSet};
let mut fetches = tokio::task::JoinSet::new();
thread::Builder::new();'
  )
  local crate kind path number expected=""
  for crate in team-core team-model teamd; do
    mkdir -p "$tree/crates/$crate/src/every"
    for kind in clock env files names net os process spawn; do
      path=crates/$crate/src/every/$kind.rs
      echo "${words[$kind]}" >"$tree/$path"
      case $crate:$kind in
        teamd:files | teamd:spawn) ;;
        teamd:* | *:spawn | team-model:names) continue ;;
      esac
      local count reason=$port
      [[ $kind != names ]] || reason=$outside
      [[ $kind != spawn ]] || reason=$unlisted
      count=$(wc -l <"$tree/$path")
      expected+="$path: $((count)) lines of $kind, 0 in $list: $reason"$'\n'
      for ((number = 1; number <= count; number++)); do expected+="  $path:$number"$'\n'; done
    done
  done
  named "${expected%$'\n'}"
}

@test "a test item of each shape the check reads is skipped to its own end, and the code after it is read" {
  listed_copy
  local -A items=(
    [attributes]='#[expect(
    dead_code,
    reason = "only some tests use it"
)]
mod support;'
    [declaration]='mod tests;'
    [empty_function]='fn helper() {}'
    [empty_module]='mod tests {}'
    [empty_struct]='struct Probe {}'
    [signature]='fn helper(
    path: &Path,
) -> bool {
    path.exists()
}'
    [table]='const CASES: &[Case] = &[
    Case {
        name: "a case with a long name",
    },
];'
    [value]='const PROBE: Probe = Probe {
    read: std::fs::read,
};'
    [where_clause]='fn helper<T>()
where
    T: Copy,
{
    std::fs::read("x");
}'
    [wrapped]='const LONG: &str =
    "a constant too long for one line";'
  )
  mkdir "$tree/crates/team-core/src/after"
  local name path expected=""
  for name in attributes declaration empty_function empty_module empty_struct signature table value where_clause wrapped; do
    path=crates/team-core/src/after/$name.rs
    printf '%s\n' '#[cfg(test)]' "${items[$name]}" '' 'pub fn real() {' '    std::fs::read("x");' '}' >"$tree/$path"
    expected+="$path: 1 lines of files, 0 in $list: $port"$'\n'"  $path:$(($(wc -l <"$tree/$path") - 1))"$'\n'
  done
  named "${expected%$'\n'}"
}

@test "one line more than the list says is refused, naming each line of that kind in the file" {
  listed_copy
  echo 'pub fn more(path: &Path) -> bool { path.exists() }' >>"$tree/crates/team-core/src/ledger.rs"
  named "crates/team-core/src/ledger.rs: 2 lines of files, 1 in $list: $port
  crates/team-core/src/ledger.rs:2
  crates/team-core/src/ledger.rs:22"
}

@test "a file with calls and no line of the list is refused, as is an outside name in team-core" {
  listed_copy
  echo 'pub const HOST: &str = "github.com";' >"$tree/crates/team-core/src/host.rs"
  echo 'pub fn home() { std::env::var("HOME"); }' >"$tree/crates/team-core/src/home.rs"
  named "crates/team-core/src/home.rs: 1 lines of env, 0 in $list: $port
  crates/team-core/src/home.rs:1
crates/team-core/src/host.rs: 1 lines of names, 0 in $list: $outside
  crates/team-core/src/host.rs:1"
}

@test "a ledger event's key written by name is refused in any crate's sources, but in team-model's event module and in test code" {
  listed_copy
  mkdir -p "$tree/crates/tool/src" "$tree/crates/team-model/src/event" "$tree/crates/tool/tests"
  cp "$tree/crates/team-core/Cargo.toml" "$tree/crates/tool/Cargo.toml"
  printf '%s\n' '#![forbid(unsafe_code)]' '' 'pub fn line() -> Value { json!({"ts": at, "event": "closed"}) }' \
    'pub fn text() -> &str { "{\"event\" : \"closed\"}" }' \
    'pub fn kind(line: &Value) -> bool { line["event"] == "closed" && KEYS.contains(&"event") }' \
    'pub fn home() { std::env::var("HOME"); }' '#[cfg(test)]' 'mod tests {' '    const LINE: Value = json!({"event": "closed"});' '}' \
    >"$tree/crates/tool/src/lib.rs"
  echo '    line.insert("event".to_owned(), json!("asked"));' >"$tree/crates/teamd/src/asks.rs"
  echo '    json!({"event": "asked"})' | tee "$tree/crates/team-model/src/event.rs" "$tree/crates/team-model/src/event/line.rs" \
    "$tree/crates/tool/tests/one.rs" >"$tree/crates/team-model/src/events.rs"
  local typed="build the line as a typed event, team-model's NewEvent (docs/rust-core.md, The record)"
  named "crates/team-model/src/events.rs: 1 lines of event-key, 0 in $list: $typed
  crates/team-model/src/events.rs:1
crates/teamd/src/asks.rs: 1 lines of event-key, 0 in $list: $typed
  crates/teamd/src/asks.rs:1
crates/tool/src/lib.rs: 2 lines of event-key, 0 in $list: $typed
  crates/tool/src/lib.rs:3
  crates/tool/src/lib.rs:4"
}

@test "a hand-written impl of a port in a crate's tests is named with its port, and one in an adapter's source passes" {
  listed_copy
  mkdir -p "$tree/crates/adapter/src" "$tree/crates/adapter/tests/common"
  cp "$tree/crates/team-core/Cargo.toml" "$tree/crates/adapter/Cargo.toml"
  printf '%s\n' '#![forbid(unsafe_code)]' '' 'impl Platform for Mine {}' >"$tree/crates/adapter/src/lib.rs"
  printf '%s\n' 'struct Mine;' 'impl Platform for Mine {' '}' 'impl Drop for Mine {}' >"$tree/crates/adapter/tests/one.rs"
  printf '%s\n' "impl Vcs for Wrapped<'_> {}" 'impl<T: Fn() -> bool> team_harness::Harness for Slow<T> {}' \
    '    impl Vcs for Nested {}' 'impl Harness' '    for Long {}' >"$tree/crates/adapter/tests/common/mod.rs"
  printf '%s\n' 'impl<P: Platform> Drop for Installed<P> {}' 'impl Platforms for Mine {}' 'impl MyVcs for Mine {}' \
    'impl From<Harness> for Mine {}' 'fn takes(port: impl Harness) {}' >"$tree/crates/adapter/tests/other.rs"
  named "crates/adapter/tests/common/mod.rs: 4 lines of stand-in, 0 in $list: a stand-in for Vcs, Harness: $scripted
  crates/adapter/tests/common/mod.rs:1
  crates/adapter/tests/common/mod.rs:2
  crates/adapter/tests/common/mod.rs:3
  crates/adapter/tests/common/mod.rs:4
crates/adapter/tests/one.rs: 1 lines of stand-in, 0 in $list: a stand-in for Platform: $scripted
  crates/adapter/tests/one.rs:2"
}

@test "a test file at its listed count of stand-ins passes, and one over it or under it is refused" {
  listed_copy
  mkdir "$tree/crates/team-core/tests"
  echo 'impl Vcs for Broken {}' >"$tree/crates/team-core/tests/facts.rs"
  sed -i '/^crates\/teamd/i crates/team-core/tests/facts.rs stand-in 1' "$tree/$list"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  echo 'impl Vcs for Other {}' >>"$tree/crates/team-core/tests/facts.rs"
  named "crates/team-core/tests/facts.rs: 2 lines of stand-in, 1 in $list: a stand-in for Vcs: $scripted
  crates/team-core/tests/facts.rs:1
  crates/team-core/tests/facts.rs:2"
  rm "$tree/crates/team-core/tests/facts.rs"
  named "crates/team-core/tests/facts.rs: 0 lines of stand-in, 1 in $list: take its line out"
}

@test "a file of teamd at its listed count of starts passes, one over it or with no line in the list is refused, and words that start nothing by themselves are not counted" {
  listed_copy
  echo 'pub fn start() { tokio::spawn(work()); }' >"$tree/crates/teamd/src/background.rs"
  sed -i '/^crates\/teamd/i crates/teamd/src/background.rs spawn 1' "$tree/$list"
  printf '%s\n' 'pub fn reads() { tokio::task::spawn_blocking(read); }' 'pub fn child() { command.spawn(); }' \
    'pub fn on() { handle.spawn(work()); }' 'pub fn respawn() { spawned(MyJoinSet, JoinSets); }' \
    '#[cfg(test)]' 'mod tests {' '    fn starts() { tokio::spawn(work()); }' '}' >"$tree/crates/teamd/src/calls.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  echo 'pub fn more() { tokio::spawn(work()); }' | tee -a "$tree/crates/teamd/src/background.rs" >"$tree/crates/teamd/src/loose.rs"
  named "crates/teamd/src/background.rs: 2 lines of spawn, 1 in $list: $unlisted
  crates/teamd/src/background.rs:1
  crates/teamd/src/background.rs:2
crates/teamd/src/loose.rs: 1 lines of spawn, 0 in $list: $unlisted
  crates/teamd/src/loose.rs:1"
}

@test "a test file of teamd that builds a home or starts an engine of its own is held to the list, and the home's own files are not read" {
  listed_copy
  mkdir -p "$tree/crates/teamd/tests/home" "$tree/crates/teamd/tests/served" "$tree/crates/team-core/tests"
  local own=('pub(crate) struct Home {' '    let running = serve_on(parts);'
    '    let program = env!("CARGO_BIN_EXE_teamd");' 'struct Home; fn f() { serve_on(env!("CARGO_BIN_EXE_teamd")) }')
  printf '%s\n' "${own[@]}" >"$tree/crates/teamd/tests/home/mod.rs"
  printf '%s\n' "${own[@]}" >"$tree/crates/team-core/tests/elsewhere.rs"
  printf '%s\n' 'mod home;' 'use home::Home;' 'impl Home {}' 'struct HomeDir;' 'struct Homes;' \
    'fn serve_once() { preserve_on(); can_serve_on(); }' 'const EXE: &str = env!("CARGO_BIN_EXE_teamdoor");' \
    >"$tree/crates/teamd/tests/words.rs"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  printf '%s\n' "${own[@]}" >"$tree/crates/teamd/tests/served/mod.rs"
  named "crates/teamd/tests/served/mod.rs: 4 lines of home, 0 in $list: $housed
  crates/teamd/tests/served/mod.rs:1
  crates/teamd/tests/served/mod.rs:2
  crates/teamd/tests/served/mod.rs:3
  crates/teamd/tests/served/mod.rs:4"
  sed -i '/^crates\/teamd\/src/a crates/teamd/tests/served/mod.rs home 4' "$tree/$list"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
}

@test "fewer lines than the list says are refused until the count is lowered or its line taken out, a file that is gone included" {
  listed_copy
  sed -i '/is_dir/d' "$tree/crates/teamd/src/main.rs"
  named "crates/teamd/src/main.rs: 1 lines of files, 2 in $list: lower its count there"
  sed -i '/std::fs/d' "$tree/crates/teamd/src/main.rs"
  named "crates/teamd/src/main.rs: 0 lines of files, 2 in $list: take its line out"
  rm "${tree:?}/crates/team-core/src/ledger.rs"
  named "crates/team-core/src/ledger.rs: 0 lines of clock, 1 in $list: take its line out
crates/team-core/src/ledger.rs: 0 lines of files, 1 in $list: take its line out
crates/teamd/src/main.rs: 0 lines of files, 2 in $list: take its line out"
}

@test "I/O in team-model is refused, and so is a line of the list that would excuse it" {
  listed_copy
  echo 'pub fn read() { std::fs::read("x"); }' >>"$tree/crates/team-model/src/lib.rs"
  local refused="crates/team-model/src/lib.rs: 1 lines of files, 0 in $list: $port
  crates/team-model/src/lib.rs:19"
  named "$refused"
  sed -i '/^crates\/teamd/i crates/team-model/src/lib.rs files 1' "$tree/$list"
  named "$list:6: team-model does no I/O, so it has no exception
$refused"
}

@test "a malformed, repeated, unsorted or zero line of the list is named by its number" {
  listed_copy
  printf '%s\n' '# the list' \
    'crates/team-core/src/ledger.rs clock 1' \
    'crates/team-core/src/ledger.rs clock 1' \
    'crates/team-core/src/lib.rs names 1' \
    'crates/team-core/src/ledger.rs files 1' \
    'crates/team-core/src/near.rs files 0' \
    'crates/teamd/src/main.rs files 2' \
    '' \
    'crates/teamd/src/main.rs files two' \
    'crates/teamd/src/main.rs disk 1' \
    'crates/teamd/src/main.rs files 1 more' \
    '# a comment below the top' >"$tree/$list"
  local form='not "<path> <kind> <count>"'
  named "$list:3: listed twice
$list:5: out of order
$list:6: a count of 0
$list:8: $form
$list:9: $form
$list:10: $form
$list:11: $form
$list:12: $form"
}

@test "with no argument it reads the checkout's own Rust tree, which passes" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a tree with no crates directory and a malformed command line are refused" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$BATS_TEST_TMPDIR"
  assert_contains "$stderr" "no crates directory under $BATS_TEST_TMPDIR"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean" more
  assert_contains "$stderr" "usage: tests/rust-tree-rules [<tree>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" --list
}
