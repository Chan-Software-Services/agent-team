#!/usr/bin/env bats
# bin/lib/own-user, the rule of the team's own OS account: `check` passes a clean account and
# names each breach, `admin` and `severity` answer the callers that ask only that. The account,
# its groups and the machine's accounts are stubs of `id`, `getent` and `dscl`; homes are real
# directories with real modes and the Docker socket a real socket under TEAM_SYSTEM_ROOT, so the
# kernel answers each question of access.

load helpers/common

# The account under test is "team", user id 1000, with the sandbox's HOME. Its groups in the
# running process are GROUPS_HERE and by name GROUPS_NAMED, and by a second name of the same user
# id, "alias", only its own; id exits ID_STATUS after naming groups. A call of id the tests do not
# plan goes to the machine's own.
setup() {
  sandbox
  stub_command id getent
  export ME_UID=1000
  groups_are "team users"
  stub_script id <<'EOF'
case "$*" in
  -u) echo "$ME_UID" ;;
  -nG) echo "$GROUPS_HERE"; exit "${ID_STATUS:-0}" ;;
  '-nG team') echo "$GROUPS_NAMED"; exit "${ID_STATUS:-0}" ;;
  '-nG alias') echo "team users" ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF
  HOMES=$BATS_TEST_TMPDIR/homes
  mkdir -p "$HOMES"
  accounts
}

# The account's groups as each reading names them: groups_are <of the process> [<by name>], the
# second the first unless given.
groups_are() {
  export GROUPS_HERE=$1 GROUPS_NAMED=${2-$1}
}

# Homes a test closed are opened again, so bats can remove them.
teardown() {
  local home
  for home in "${HOMES:-/nonexistent}"/*/; do
    [[ ! -d $home ]] || install -d -m 700 "$home"
  done
}

# The machine's accounts as `getent passwd` prints them: root, this one and each <name>:<uid>:<home>
# given: accounts [<name>:<uid>:<home>...]
accounts() {
  local entry name uid home lines="root:x:0:0::/root:/bin/bash
team:x:1000:1000::$HOME:/bin/bash"
  for entry; do
    IFS=: read -r name uid home <<<"$entry"
    lines+="
$name:x:$uid:$uid::$home:/bin/bash"
  done
  stub_reply getent "$lines"
}

# Another person's home, closed to this account unless <mode> says otherwise: home_of <name>
# [<mode>]; prints its path.
home_of() {
  mkdir -p "$HOMES/$1"
  chmod "${2:-000}" "$HOMES/$1"
  echo "$HOMES/$1"
}

@test "a clean account is closed" {
  accounts "other:1001:$(home_of other)"

  run_bin -0 lib/own-user check

  assert_equal "$output" "own user: closed"
}

@test "a group that is root's equal is a breach, whichever reading of the groups names it" {
  local group reading
  for group in docker root disk lxd incus-admin libvirt; do
    for reading in GROUPS_HERE GROUPS_NAMED; do
      groups_are "team users"
      printf -v "$reading" '%s' "team $group users"

      run_bin -1 lib/own-user check

      assert_equal "$output" "own user: this account is in group $group"
    done
  done
}

# GNU id names what it can, prints the number of a group id that has no name and exits 1.
@test "the groups id names count when it fails on a group id that has no name" {
  export ID_STATUS=1
  groups_are "team users 4242"

  run_bin -0 lib/own-user check
  assert_equal "$output" "own user: closed"

  groups_are "team docker wheel 4242"
  run_bin -1 lib/own-user check
  assert_equal "$output" "own user: this account is an administrator (group wheel)
own user: this account is in group docker"
  run_bin -0 lib/own-user admin
}

@test "a group is a breach under any name the list gives this account's user id" {
  stub_reply getent "alias:x:1000:1000::$HOME:/bin/bash
team:x:1000:1000::$HOME:/bin/bash"
  groups_are "team users" "team docker users"

  run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account is in group docker"
}

@test "an administrator is a breach: wheel or sudo on Linux" {
  local group
  for group in wheel sudo; do
    groups_are "team $group" "team users"

    run_bin -1 lib/own-user check

    assert_equal "$output" "own user: this account is an administrator (group $group)"
  done
}

@test "a group that is no one's equal is no breach" {
  groups_are "team users video admin docker-users rootless"

  run_bin -0 lib/own-user check

  assert_equal "$output" "own user: closed"
}

# socket <path> [<mode>]: a real socket at <path>. It is bound from its own directory, since a
# socket's address holds some hundred characters and a test's path may be longer.
socket() {
  mkdir -p "$(dirname "$1")"
  (
    cd "$(dirname "$1")" || return
    python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \
      "$(basename "$1")"
  )
  chmod "${2:-600}" "$1"
}

# The account under test under another user id than the one owning the sandbox's files.
another_owner() {
  ME_UID=$(($(/usr/bin/id -u) + 1))
  accounts_of_me
}

accounts_of_me() {
  stub_reply getent "root:x:0:0::/root:/bin/bash
team:x:$ME_UID:$ME_UID::$HOME:/bin/bash"
}

@test "a Docker socket another account owns is a breach when this one can write it" {
  socket "$TEAM_SYSTEM_ROOT/var/run/docker.sock" 660
  another_owner

  run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account can write the Docker socket \
/var/run/docker.sock, which another account owns"
}

@test "a Docker socket this account owns is no breach, nor a link to one" {
  export ME_UID
  ME_UID=$(/usr/bin/id -u)
  accounts_of_me
  socket "$TEAM_SYSTEM_ROOT/var/run/docker.sock"

  run_bin -0 lib/own-user check
  assert_equal "$output" "own user: closed"

  rm "$TEAM_SYSTEM_ROOT/var/run/docker.sock"
  socket "$HOME/.docker/run/docker.sock"
  ln -s "$HOME/.docker/run/docker.sock" "$TEAM_SYSTEM_ROOT/var/run/docker.sock"
  run_bin -0 lib/own-user check
  assert_equal "$output" "own user: closed"
}

@test "a link to another account's Docker socket is a breach" {
  socket "$BATS_TEST_TMPDIR/engine/docker.sock" 660
  mkdir -p "$TEAM_SYSTEM_ROOT/var/run"
  ln -s "$BATS_TEST_TMPDIR/engine/docker.sock" "$TEAM_SYSTEM_ROOT/var/run/docker.sock"
  another_owner

  run_bin -1 lib/own-user check

  assert_contains "$output" "can write the Docker socket /var/run/docker.sock"
}

@test "a Docker socket this account cannot write is no breach" {
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root writes every file"
  socket "$TEAM_SYSTEM_ROOT/var/run/docker.sock" 400
  another_owner

  run_bin -0 lib/own-user check

  assert_equal "$output" "own user: closed"
}

@test "another person's home this account can read, or only search, is a breach" {
  local mode verb
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root reads every home"
  for mode in 500:read 400:read 100:search; do
    verb=${mode#*:} mode=${mode%:*}
    accounts "other:1001:$(home_of other "$mode")"

    run_bin -1 lib/own-user check

    assert_equal "$output" "own user: this account can $verb the home of other ($HOMES/other)"
    install -d -m 700 "$HOMES/other"
  done
}

@test "only a person's home counts: not a system account's, this account's own, / or none" {
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root reads every home"
  ln -s "$HOME" "$HOMES/mine"
  accounts "daemon:999:$(home_of daemon 755)" "nobody:65534:$(home_of nobody 755)" \
    "dynamic:60514:$(home_of dynamic 755)" "shared:1001:$HOME" "linked:1002:$HOMES/mine" \
    "rooted:1003:/" "gone:1004:$HOMES/none"

  run_bin -0 lib/own-user check

  assert_equal "$output" "own user: closed"
}

@test "a person's user id on Linux runs from 1000 to 60513, this account's own aside" {
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root reads every home"
  accounts "first:1000:$(home_of first 755)" "last:60513:$(home_of last 755)"
  # This account takes another id, so 1000 is another person's.
  ME_UID=2000
  stub_reply getent "team:x:2000:2000::$HOME:/bin/bash
$(cat "$STUB_FIXTURES/getent.out" | grep -v '^team:')"

  run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account can read the home of first ($HOMES/first)
own user: this account can read the home of last ($HOMES/last)"
}

@test "an account list that fails, is empty or lacks this account is a breach, never a pass" {
  local reply status
  for reply in ':2' ':0' 'root:x:0:0::/root:/bin/bash:0'; do
    status=${reply##*:} reply=${reply%:*}
    stub_reply getent "$reply" "$status"

    run_bin -1 lib/own-user check

    assert_equal "$output" "own user: cannot read the machine's account list"
  done
}

@test "groups that cannot be read are a breach, never a pass" {
  local reading
  for reading in GROUPS_HERE GROUPS_NAMED; do
    groups_are "team users"
    printf -v "$reading" '%s' ""

    run_bin -1 lib/own-user check

    assert_equal "$output" "own user: cannot read this account's groups"
  done
}

@test "it opens and lists nothing inside a home, and needs no jq and no team home" {
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root reads every home"
  accounts "other:1001:$(home_of other 700)"
  # A read of the pipe would wait for a writer; jq has no reply, so a call of it fails.
  mkfifo "$HOMES/other/pipe"
  stub_command jq ls find
  stub_script ls <<<'exec /usr/bin/ls "$@"'

  TEAM_HOME=$BATS_TEST_TMPDIR/no-team-home run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account can read the home of other ($HOMES/other)"
  [[ ! -e $STUB_CALLS/jq.log && ! -e $STUB_CALLS/find.log ]]
  [[ $(stub_calls ls) != *"$HOMES"* ]]
}

# mac_accounts [<name>:<uid>:<home>...]: a Mac whose directory holds root, nobody, this account and
# each account given, as `dscl . -list` prints an attribute.
mac_accounts() {
  local entry name uid home
  as_macos
  stub_command dscl
  printf '%-20s %s\n' nobody -2 root 0 team "$(id -u)" >"$STUB_FIXTURES/dscl.ids"
  printf '%-20s %s\n' nobody /var/empty root /var/root team "$HOME" >"$STUB_FIXTURES/dscl.homes"
  for entry; do
    IFS=: read -r name uid home <<<"$entry"
    printf '%-20s %s\n' "$name" "$uid" >>"$STUB_FIXTURES/dscl.ids"
    printf '%-20s %s\n' "$name" "$home" >>"$STUB_FIXTURES/dscl.homes"
  done
  stub_script dscl <<'EOF'
case "$*" in
  '. -list /Users UniqueID') cat "$STUB_FIXTURES/dscl.ids" || exit 1 ;;
  '. -list /Users NFSHomeDirectory') cat "$STUB_FIXTURES/dscl.homes" || exit 1 ;;
  *) echo "dscl stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

@test "on macOS a clean account is closed, and each group of the list is a breach there too" {
  local group reading
  mac_accounts "other:501:$(home_of other)"
  groups_are "team staff everyone _developer"

  run_bin -0 lib/own-user check
  assert_equal "$output" "own user: closed"

  for group in docker root disk lxd incus-admin libvirt; do
    for reading in GROUPS_HERE GROUPS_NAMED; do
      groups_are "team staff everyone _developer"
      printf -v "$reading" '%s' "team staff $group"

      run_bin -1 lib/own-user check

      assert_equal "$output" "own user: this account is in group $group"
    done
  done
}

@test "on macOS a Docker socket another account owns is a breach, one this account owns is none" {
  socket "$TEAM_SYSTEM_ROOT/var/run/docker.sock" 660
  ME_UID=$(/usr/bin/id -u)
  mac_accounts

  run_bin -0 lib/own-user check
  assert_equal "$output" "own user: closed"

  ME_UID=$((ME_UID + 1))
  mac_accounts
  run_bin -1 lib/own-user check
  assert_equal "$output" "own user: this account can write the Docker socket \
/var/run/docker.sock, which another account owns"
}

@test "on macOS an administrator is one in admin, not in wheel or sudo" {
  mac_accounts
  groups_are "team admin" "team wheel sudo"

  run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account is an administrator (group admin)"
}

@test "on macOS a person's user id is 501 or more, and their home counts wherever it is" {
  [[ $(/usr/bin/id -u) != 0 ]] || skip "root reads every home"
  mac_accounts "service:500:$(home_of service 755)" "other:501:$(home_of 'a home' 755)" \
    "quiet:502:$(home_of quiet 100)"

  run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account can read the home of other ($HOMES/a home)
own user: this account can search the home of quiet ($HOMES/quiet)"
}

@test "on macOS an account list that fails or is empty is a breach" {
  local broken
  mac_accounts
  for broken in ids homes; do
    mv "$STUB_FIXTURES/dscl.$broken" "$STUB_FIXTURES/kept"
    run_bin -1 lib/own-user check
    assert_contains "$output" "own user: cannot read the machine's account list"

    : >"$STUB_FIXTURES/dscl.$broken"
    run_bin -1 lib/own-user check
    assert_equal "$output" "own user: cannot read the machine's account list"
    mv "$STUB_FIXTURES/kept" "$STUB_FIXTURES/dscl.$broken"
  done
}

@test "admin answers by its exit status alone: wheel or sudo on Linux, admin on macOS" {
  local group
  run_bin -1 lib/own-user admin
  assert_equal "$output" ""
  GROUPS_HERE="team docker admin" run_bin -1 lib/own-user admin
  for group in wheel sudo; do
    GROUPS_NAMED="team $group" run_bin -0 lib/own-user admin
    assert_equal "$output" ""
  done

  mac_accounts
  GROUPS_HERE="team wheel sudo" run_bin -1 lib/own-user admin
  GROUPS_HERE="team admin" run_bin -0 lib/own-user admin
  assert_equal "$output" ""
}

@test "severity prints the verdict a breach gets" {
  run_bin -0 lib/own-user severity

  assert_equal "$output" "WARN"
}

@test "it helps with --help and refuses any other argument" {
  run_bin -0 lib/own-user --help
  assert_contains "$output" "own-user check"

  run_bin -2 lib/own-user open
  assert_contains "$output" "own-user check"
  run_bin -2 lib/own-user
}

# platform.sh takes that directory off PATH for the library, which this script does not source.
@test "the tests' TEAM_PATH_FIRST stands in for the machine's own commands here too" {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs

  GROUPS_HERE="team docker" run_bin -1 lib/own-user check

  assert_equal "$output" "own user: this account is in group docker"
}
