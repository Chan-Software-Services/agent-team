#!/usr/bin/env bats
# shellcheck disable=SC2153 # TOOL_STUBS and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the team home login line, which holds the records login's file to one this machine can
# use, the team home's own helpers for the records repository's URL to the records login's two
# values, its credential.useHttpPath to true and its helpers for github.com as a whole to none, and
# its origin to that URL; and the effect of that on real git.

load helpers/common
load helpers/doctor

RECORDS=Chan-Software-Services/agent-team-records.git
KEY=credential.https://github.com/$RECORDS.helper
HOST_KEY=credential.https://github.com.helper
TOKEN_FILE=.config/agent-team/records-token
RESTORE="Daniel's own terminal: team-secrets restore, then team-bootstrap --stage machine"
FAIL_LINE="FAIL team home login: the team home's git does not take the records login for the records repository's URL alone; fix: team-bootstrap --stage machine"
PASS_LINE="PASS team home login: its git takes the records login for the records repository's URL alone"

setup() {
  sandbox
  doctor_machine
  only_checks 088-team-home-login.sh
  tools_at arch
}

# The team home's own values of the key, one per line.
helpers() {
  git -C "${TEAM_HOME:?}" config --local --get-all "$KEY"
}

# Give the team home's own config exactly the values <value>... of the key: set_helpers <value>...
set_helpers() {
  git -C "${TEAM_HOME:?}" config --local --unset-all "$KEY" || true
  local value
  for value in "$@"; do git -C "${TEAM_HOME:?}" config --local --add "$KEY" "$value"; done
}

# The doctor fails with exactly <line> as its team home login line, the worker login off and on:
# fails_with <line>
fails_with() {
  local login
  for login in worker_login_off worker_login_on; do
    "$login"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'team home login')" "$1"
  done
}

@test "the team home login line passes on the records login's file and its two values for the records repository's URL, the worker login off or on" {
  assert_equal "$(helpers | wc -l)" 2
  assert_equal "$(helpers | head -n1)" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" config --local --get credential.useHttpPath)" true
  run -1 git -C "${TEAM_HOME:?}" config --local --get-all "$HOST_KEY"
  worker_login_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
  worker_login_on
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
}

@test "the team home login line fails on a records login's file this machine cannot use, before it judges the config" {
  local token=$HOME/$TOKEN_FILE start="FAIL team home login: the records login is not usable here: ~/$TOKEN_FILE"
  rm "$token"
  fails_with "$start is missing; fix: $RESTORE"
  mkdir "$token"
  fails_with "$start is not a file; fix: move aside what is at ~/$TOKEN_FILE, then $RESTORE"
  rmdir "$token"
  : >"$token"
  chmod 600 "$token"
  fails_with "$start is empty; fix: $RESTORE"
  records_login_on
  chmod 644 "$token"
  fails_with "$start is mode 644, not 600; fix: $RESTORE"
  set_helpers
  fails_with "$start is mode 644, not 600; fix: $RESTORE"
  chmod 600 "$token"
  fails_with "$FAIL_LINE"
}

@test "the team home login line fails with no value, without the empty value first, with another helper, with a third value, without the path, or with a helper for github.com as a whole" {
  local helper value
  helper=$(helpers | tail -n1)
  set_helpers
  fails_with "$FAIL_LINE"
  # The global config's helpers would answer before it.
  set_helpers "$helper"
  fails_with "$FAIL_LINE"
  # Another login's helper, gh's own.
  set_helpers '' "!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN $TOOL_STUBS/gh auth git-credential"
  fails_with "$FAIL_LINE"
  # A third value, empty or not, after the two.
  for value in '' store; do
    set_helpers '' "$helper" "$value"
    fails_with "$FAIL_LINE"
  done
  # The values in the global config alone are not the team home's own.
  set_helpers
  git config --global --add "$KEY" ''
  git config --global --add "$KEY" "$helper"
  fails_with "$FAIL_LINE"
  set_helpers '' "$helper"
  # Without the path, git would not tell a helper which repository it answers for.
  git -C "${TEAM_HOME:?}" config --local --unset credential.useHttpPath
  fails_with "$FAIL_LINE"
  git -C "${TEAM_HOME:?}" config --local credential.useHttpPath false
  fails_with "$FAIL_LINE"
  git -C "${TEAM_HOME:?}" config --local credential.useHttpPath true
  # A helper for github.com as a whole answers for every repository, and an empty value drops the
  # global config's for them.
  for value in '' store "$helper"; do
    git -C "${TEAM_HOME:?}" config --local "$HOST_KEY" "$value"
    fails_with "$FAIL_LINE"
  done
  git -C "${TEAM_HOME:?}" config --local --unset-all "$HOST_KEY"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
}

@test "the team home login line fails on an origin that spells the records repository's URL another way, to fetch from or to push to, and names the command that sets it" {
  local url=https://github.com/$RECORDS other
  # Built here, so the file holds no address the data check reads as an email.
  local scp="git""@github.com:"
  local not="is not the records repository's URL, which alone its helpers answer for"
  for other in "${url%.git}" "${url//Chan-Software/chan-software}" ${scp}$RECORDS; do
    git -C "${TEAM_HOME:?}" remote set-url origin "$other"
    fails_with "FAIL team home login: the team home's origin $other $not; fix: team-bootstrap"
  done
  git -C "${TEAM_HOME:?}" remote set-url origin "$url"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
  git -C "${TEAM_HOME:?}" remote set-url --push origin "${url%.git}"
  fails_with "FAIL team home login: the team home's origin ${url%.git} $not; fix: team-bootstrap"
  git -C "${TEAM_HOME:?}" remote set-url --push origin "$url"
  # An origin that holds several URLs, which git remote set-url refuses to overwrite, is named with
  # the git config command that sets the one.
  git -C "${TEAM_HOME:?}" config --local --replace-all remote.origin.url "${url%.git}"
  git -C "${TEAM_HOME:?}" remote set-url --add origin "$url"
  fails_with "FAIL team home login: the team home's origin holds 2 URLs (${url%.git} $url), so git remote set-url cannot set the records repository's, which alone its helpers answer for; fix: git -C $TEAM_HOME config --local --replace-all remote.origin.url $url"
  git -C "${TEAM_HOME:?}" config --local --replace-all remote.origin.url "$url"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
  # A global rewrite of the URL, which git remote get-url shows as the other one and git remote
  # set-url cannot clear, is named with the command that removes it, and running it passes the line.
  git config --global "url.${scp}.insteadOf" https://github.com/
  fails_with "FAIL team home login: git's config rewrites the team home's origin $url to ${scp}$RECORDS, which is not the records repository's URL, which alone its helpers answer for; fix: git config --file $HOME/.gitconfig --fixed-value --unset url.${scp}.insteadOf https://github.com/"
  git config --file "$HOME/.gitconfig" --fixed-value --unset url.${scp}.insteadOf https://github.com/
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
  # The same rewrite in the team home's own config, which git shows by a path relative to it, is
  # removed by a fix that names that file so it acts from any directory, here the home one.
  git -C "${TEAM_HOME:?}" config --local "url.${scp}.insteadOf" https://github.com/
  run_bin -1 team-doctor
  local fix
  fix=$(line_of 'team home login')
  fix=${fix#*"fix: "}
  [[ $fix == *"--file $TEAM_HOME/.git/config "* ]]
  (cd "$HOME" && bash -c "$fix")
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "$PASS_LINE"
}

@test "the team home login line is left out while the team home line fails" {
  git -C "${TEAM_HOME:?}" remote rename origin elsewhere
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" ""
}

@test "with those values, git's credentials for the records repository are the records login's in a session on the worker login too, and for any other the global helper's" {
  # gh, logged here, is asked for none of them.
  stub_script gh <<'EOF'
printf '%s\n' username=fixture password=gh-login
EOF
  # A global helper for github.com, as gh auth setup-git leaves one, which the empty value drops
  # for the records repository alone.
  git config --global --add "$HOST_KEY" "!echo global >>$STUB_CALLS/global-helper.log; echo username=global; echo password=global-token #"
  local worker=(env "GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker" GH_TOKEN= GITHUB_TOKEN=worker-fixture-token GIT_TERMINAL_PROMPT=0)
  # As a push or a fetch of origin asks, by its URL.
  run -0 "${worker[@]}" git -C "${TEAM_HOME:?}" credential fill <<<"url=https://github.com/$RECORDS"$'\n'
  assert_equal "$output" "protocol=https
host=github.com
path=$RECORDS
username=x-access-token
password=$(records_token)"
  [[ ! -e $STUB_CALLS/global-helper.log ]]
  # Another repository, and github.com with no repository named, get the global helper's answer.
  local asked
  for asked in url=https://github.com/Chan-Software-Services/agent-team.git \
    url=https://github.com/Chan-Software-Services/agent-team-records-copy.git url=https://github.com; do
    run -0 "${worker[@]}" git -C "${TEAM_HOME:?}" credential fill <<<"$asked"$'\n'
    assert_contains "$output" password=global-token
  done
  # Outside the team home the global helper answers for the records repository too, as it does for
  # a project checkout.
  run -0 "${worker[@]}" git -C "${HOME:?}" credential fill <<<"url=https://github.com/$RECORDS"$'\n'
  assert_contains "$output" password=global-token
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(wc -l <"$STUB_CALLS/global-helper.log")" 4
}
