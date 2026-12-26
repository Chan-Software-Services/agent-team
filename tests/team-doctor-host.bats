#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: a headless host, one with no graphical login, as a stubbed systemctl tells it, and
# the lines that read it: os, linger and 1password.

load helpers/common
load helpers/doctor
load helpers/approver

setup() {
  sandbox
  doctor_machine
  tools_at arch
  only_checks 010-os.sh 037-linger.sh 150-1password.sh
  linger_dir=$TEAM_SYSTEM_ROOT/var/lib/systemd/linger
  user=$(id -un)
}

# boots_to <target> [<state>]: systemd's default target is <target>, and it answers <state> to the
# LoadState of display-manager.service.
boots_to() {
  printf '%s\n' "$1" >"$STUB_FIXTURES/default-target"
  printf '%s\n' "${2:-loaded}" >"$STUB_FIXTURES/display-manager"
  # The doctor's machine started the team's services through the systemctl this replaces.
  rm -f "$STUB_CALLS/systemctl.log"
  stub_script systemctl <<'EOF'
case "$*" in
  get-default) cat "$STUB_FIXTURES/default-target" ;;
  "show -p LoadState --value display-manager.service") cat "$STUB_FIXTURES/display-manager" ;;
  *) echo "systemctl stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

lingers() {
  mkdir -p "$linger_dir"
  touch "$linger_dir/$user"
}

desktop_1password="PASS 1password: op and the 1Password app are installed (the vault is not asked)"
headless_1password="PASS 1password: op is installed; on a headless host team-secrets restore uses op signin, with no 1Password app"
headless_os="PASS os: Arch Linux, headless (no graphical login)"
# In an account that may not administer the machine, which never signs in to 1Password.
approvers_1password="PASS 1password: on a headless host team-secrets restore asks Daniel's approver, and Daniel says yes in their own account"
no_place_1password="WARN 1password: Daniel's 1Password approver has no place on this machine, which an administrator makes: sops/own-user.md, \"Make the way for 1Password\"; fix: Daniel: make it in their own account, as that step says"

# The three lines a desktop host reads with its user not lingering.
assert_desktop() {
  assert_equal "$(line_of os)" "PASS os: Arch Linux"
  assert_equal "$(line_of linger)" "PASS linger: $user does not linger: on a desktop host the team's services run while Daniel is logged in"
  assert_equal "$(line_of 1password)" "$desktop_1password"
}

@test "a default target of multi-user.target is a headless host, and a user who does not linger fails it" {
  account_groups "$user" wheel
  boots_to multi-user.target
  rm "$TEAM_1PASSWORD_APP"
  run_bin -1 team-doctor
  assert_equal "$(line_of os)" "$headless_os"
  assert_equal "$(line_of linger)" "FAIL linger: $user does not linger, so teamd, the Discord door and the heartbeat stop when the last login ends and do not start at boot; fix: Daniel: sudo loginctl enable-linger $user"
  assert_equal "$(line_of 1password)" "$headless_1password"
  assert_equal "$(stub_calls systemctl)" '["get-default"]'
}

@test "graphical.target with no display manager is a headless host, asked of systemd once" {
  account_groups "$user" wheel
  boots_to graphical.target not-found
  lingers
  run_bin -0 team-doctor
  assert_equal "$(line_of os)" "$headless_os"
  assert_equal "$(line_of linger)" "PASS linger: systemd starts $user's services at boot, with nobody logged in"
  assert_equal "$(line_of 1password)" "$headless_1password"
  assert_equal "$(stub_calls systemctl)" '["get-default"]
["show","-p","LoadState","--value","display-manager.service"]'
}

@test "graphical.target with a display manager is a desktop, lingering or not" {
  boots_to graphical.target loaded
  run_bin -0 team-doctor
  assert_desktop
  lingers
  run_bin -0 team-doctor
  assert_equal "$(line_of linger)" "PASS linger: systemd starts $user's services at boot, with nobody logged in"
}

@test "a systemctl that says nothing, fails or answers something else leaves the host a desktop" {
  run_bin -0 team-doctor
  assert_desktop
  boots_to rescue.target not-found
  run_bin -0 team-doctor
  assert_desktop
  stub_script systemctl <<'EOF'
echo multi-user.target
exit 1
EOF
  run_bin -0 team-doctor
  assert_desktop
  stub_script systemctl <<'EOF'
case $1 in
  get-default) echo graphical.target ;;
  *) echo not-found; exit 1 ;;
esac
EOF
  run_bin -0 team-doctor
  assert_desktop
}

@test "each systemctl call is bounded at 10 s, and one that runs into it leaves the host a desktop" {
  command -v timeout >"$STUB_FIXTURES/timeout.real"
  stub_command timeout
  # What timeout does to a call it had to end: exit 124, after whatever the call had printed.
  stub_script timeout <<'EOF'
if [[ $2 == systemctl ]]; then
  echo "$1" >>"$STUB_FIXTURES/bounds"
  if [[ ! -e $STUB_FIXTURES/graphical ]]; then
    echo multi-user.target
  elif [[ $3 == get-default ]]; then
    echo graphical.target
    exit 0
  else
    echo not-found
  fi
  exit 124
fi
exec "$(<"$STUB_FIXTURES/timeout.real")" "$@"
EOF
  # Ahead of the GNU timeout the library puts first on macOS, and of no other stub.
  mkdir "$BATS_TEST_TMPDIR/bound"
  mv "$BATS_TEST_TMPDIR/stubs/timeout" "$BATS_TEST_TMPDIR/bound/"
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/bound PATH=$BATS_TEST_TMPDIR/bound:$PATH
  run_bin -0 team-doctor
  assert_desktop
  assert_equal "$(<"$STUB_FIXTURES/bounds")" 10
  # The second call, made only under graphical.target.
  : >"$STUB_FIXTURES/graphical"
  : >"$STUB_FIXTURES/bounds"
  run_bin -0 team-doctor
  assert_desktop
  assert_equal "$(<"$STUB_FIXTURES/bounds")" $'10\n10'
}

@test "on a headless host with op missing, the 1password line names op alone" {
  account_groups "$user" wheel
  boots_to multi-user.target
  lingers
  answer "op --version"
  rm "$TEAM_1PASSWORD_APP"
  run_bin team-doctor
  assert_equal "$(line_of 1password)" "WARN 1password: op is not installed, so team-secrets restore can only ask for each secret to be pasted; fix: the tool op line's fix"
}

@test "on a headless host an account that may not administer the machine is sent to the approver, never to a sign-in" {
  boots_to multi-user.target
  lingers
  account_groups "$user" users
  run_bin team-doctor
  assert_equal "$(line_of 1password)" "$no_place_1password"
  approvers_place
  run_bin team-doctor
  assert_equal "$(line_of 1password)" "$approvers_1password"
  # Daniel's own account does the reading, so this one needs no op.
  answer "op --version"
  run_bin team-doctor
  assert_equal "$(line_of 1password)" "$approvers_1password"
}

@test "on macOS systemd is not asked, and there is no linger line" {
  on_macos
  boots_to multi-user.target
  rm -f "$STUB_CALLS/systemctl.log"
  run_bin team-doctor
  assert_equal "$(line_of os | grep -c headless)" 0
  assert_equal "$(line_of linger)" ""
  assert_equal "$(line_of 1password | grep -c headless)" 0
  assert_equal "$(stub_calls systemctl)" ""
}
