#!/usr/bin/env bats
# team-doctor's own user line, from bin/lib/own-user (whose own tests are own-user.bats): PASS on
# the clean account of the machine tests/helpers/doctor.bash builds, else the helper's verdict
# with every breach and the SOP that gives the team an account of its own.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  tools_at arch
  only_checks 010-os.sh 038-own-user.sh
}

@test "a clean account passes, on Linux and on a Mac" {
  run_bin -0 team-doctor
  assert_equal "$(line_of 'own user')" "PASS own user: this account administers nothing and \
reaches no other person's home"

  on_macos
  run_bin -0 team-doctor
  assert_equal "$(line_of 'own user')" "PASS own user: this account administers nothing and \
reaches no other person's home"
}

@test "a breach warns, naming each one and the SOP, and fails no run" {
  stub_script id <<'EOF'
case "$*" in
  -nG*) echo "team docker wheel" ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF

  run_bin -0 team-doctor

  assert_equal "$(line_of 'own user')" "WARN own user: this account is an administrator (group \
wheel); this account is in group docker; fix: give the team an account of its own, as \
sops/own-user.md says"
}
