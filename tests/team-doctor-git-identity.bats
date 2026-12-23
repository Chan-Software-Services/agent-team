#!/usr/bin/env bats
# team-doctor's git identity line (bin/lib/doctor.d/089-git-identity.sh), on the machine
# tests/helpers/doctor.bash builds: the author name and email git has from the home directory,
# which the sandbox sets in $HOME/.gitconfig.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 089-git-identity.sh
}

LOST="so the lease, the records and every worker's commit fail"
NAME_FIX="git config --global user.name '<your name>'"
EMAIL_FIX="git config --global user.email '<the address the other machines use>'"

# The check alone fails with <what> missing and <fix>, and prints nothing else, so neither value:
# fails_on <what> <fix>
fails_on() {
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL git identity: git has no $1, $LOST; fix: $2"
}

@test "the git identity line passes with an author name and email, and prints neither" {
  run_bin -0 team-doctor
  assert_equal "$output" "PASS git identity: git has an author name and email for the team's commits"
}

@test "the git identity line fails on a missing or blank author name or email, with the command for each one missing" {
  git config --global --unset user.name
  fails_on "author name" "$NAME_FIX"
  git config --global user.name '   '
  fails_on "author name" "$NAME_FIX"
  git config --global user.name 'Team Test'
  git config --global --unset user.email
  fails_on "author email" "$EMAIL_FIX"
  git config --global user.email ''
  fails_on "author email" "$EMAIL_FIX"
  git config --global --unset user.name
  fails_on "author name and email" "$NAME_FIX && $EMAIL_FIX"
}

@test "the git identity line reads from the home directory, so an identity set in the team home's checkout alone fails" {
  git config --global --remove-section user
  git -C "${TEAM_HOME:?}" config user.name 'Team Test'
  git -C "${TEAM_HOME:?}" config user.email team-test@example.invalid
  cd "$TEAM_HOME"
  fails_on "author name and email" "$NAME_FIX && $EMAIL_FIX"
}
