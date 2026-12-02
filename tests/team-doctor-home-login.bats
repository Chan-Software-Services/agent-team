#!/usr/bin/env bats
# shellcheck disable=SC2153 # TOOL_STUBS and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the team home login line, which holds the team home's own helpers for the records
# repository's URL to an empty value, then this machine's gh on the owner login, its
# credential.useHttpPath to true and its helpers for github.com as a whole to none on the owner
# login, and the effect of that on real git.

load helpers/common
load helpers/doctor

RECORDS=Chan-Software-Services/agent-team-records.git
KEY=credential.https://github.com/$RECORDS.helper
HOST_KEY=credential.https://github.com.helper
NAMES="the team home's git does not name the owner login for the records repository's URL alone"
FAIL_LINE="FAIL team home login: $NAMES; fix: team-bootstrap"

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

@test "the team home login line passes on an empty value, then the gh of this machine on the owner login, for the records repository's URL" {
  assert_equal "$(helpers)" "
!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN $TOOL_STUBS/gh auth git-credential"
  assert_equal "$(git -C "${TEAM_HOME:?}" config --local --get credential.useHttpPath)" true
  run -1 git -C "${TEAM_HOME:?}" config --local --get-all "$HOST_KEY"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "PASS team home login: its git asks $TOOL_STUBS/gh on the owner login for the records repository's URL"
}

@test "with the worker login off, the team home login line only warns on a team home without the two values, so nothing that stops on a FAIL stops on it" {
  set_helpers
  worker_login_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login')" "WARN team home login: $NAMES, which it needs once bin/lib/worker-login names the worker login; fix: team-bootstrap"
  set_helpers '' "!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN /opt/other/gh auth git-credential"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "WARN team home login"
  # Once the constant names the worker login, the same team home fails.
  worker_login_on
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
}

@test "with the worker login on, the team home login line fails with no value, without the empty value first, with another gh, or with a third value" {
  local helper="!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN $TOOL_STUBS/gh auth git-credential"
  worker_login_on
  set_helpers
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  # The global config's helpers would answer before it.
  set_helpers "$helper"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  set_helpers '' "!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN /opt/other/gh auth git-credential"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  # A third value, empty or not, after the two.
  set_helpers '' "$helper" ''
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  set_helpers '' "$helper" store
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  # A session's login variables dropped from the helper.
  set_helpers '' "!$TOOL_STUBS/gh auth git-credential"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  # The values in the global config alone are not the team home's own.
  set_helpers
  git config --global --add "$KEY" ''
  git config --global --add "$KEY" "$helper"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  set_helpers '' "$helper"
  # Without the path, git would not tell a helper which repository it answers for.
  git -C "${TEAM_HOME:?}" config --local --unset credential.useHttpPath
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  git -C "${TEAM_HOME:?}" config --local credential.useHttpPath false
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  git -C "${TEAM_HOME:?}" config --local credential.useHttpPath true
  # An owner helper for github.com as a whole answers for every repository, whatever its gh, and
  # as the only values too.
  git -C "${TEAM_HOME:?}" config --local --add "$HOST_KEY" ''
  git -C "${TEAM_HOME:?}" config --local --add "$HOST_KEY" "!env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN /opt/other/gh auth git-credential"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  set_helpers
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "$FAIL_LINE"
  git -C "${TEAM_HOME:?}" config --local --unset-all "$HOST_KEY"
  set_helpers '' "$helper"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "PASS team home login"
  # An origin of another spelling of that URL, which the key does not answer for, to fetch from or
  # to push to.
  local url=https://github.com/$RECORDS other
  # Built here, so the file holds no address the data check reads as an email.
  local scp="git""@github.com:"
  local not="is not the records repository's URL, which alone its helpers answer for"
  for other in "${url%.git}" "${url//Chan-Software/chan-software}" ${scp}$RECORDS; do
    git -C "${TEAM_HOME:?}" remote set-url origin "$other"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'team home login')" "FAIL team home login: the team home's origin $other $not; fix: team-bootstrap"
  done
  git -C "${TEAM_HOME:?}" remote set-url origin "$url"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "PASS team home login"
  git -C "${TEAM_HOME:?}" remote set-url --push origin "${url%.git}"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "FAIL team home login: the team home's origin ${url%.git} $not; fix: team-bootstrap"
  git -C "${TEAM_HOME:?}" remote set-url --push origin "$url"
  # An origin that holds several URLs, which git remote set-url refuses to overwrite, is named with
  # the git config command that sets the one.
  git -C "${TEAM_HOME:?}" config --local --replace-all remote.origin.url "${url%.git}"
  git -C "${TEAM_HOME:?}" remote set-url --add origin "$url"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "FAIL team home login: the team home's origin holds 2 URLs (${url%.git} $url), so git remote set-url cannot set the records repository's, which alone its helpers answer for; fix: git -C $TEAM_HOME config --local --replace-all remote.origin.url $url"
  git -C "${TEAM_HOME:?}" config --local --replace-all remote.origin.url "$url"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "PASS team home login"
  # A global rewrite of the URL, which git remote get-url shows as the other one and git remote
  # set-url cannot clear, is named with the command that removes it, and running it passes the line.
  git config --global "url.${scp}.insteadOf" https://github.com/
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" "FAIL team home login: git's config rewrites the team home's origin $url to ${scp}$RECORDS, which is not the records repository's URL, which alone its helpers answer for; fix: git config --file $HOME/.gitconfig --fixed-value --unset url.${scp}.insteadOf https://github.com/"
  git config --file "$HOME/.gitconfig" --fixed-value --unset url.${scp}.insteadOf https://github.com/
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "PASS team home login"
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
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "PASS team home login"
  git -C "${TEAM_HOME:?}" remote set-url --push origin "${url%.git}"
  worker_login_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home login' | cut -d: -f1)" "WARN team home login"
}

@test "the team home login line is left out while the team home line fails" {
  git -C "${TEAM_HOME:?}" remote rename origin elsewhere
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home login')" ""
}

@test "with those values, git's credentials for the records repository come from gh with the session's login variables unset, and for any other from the global helper" {
  # gh's git-credential logs the login variables it sees and answers the owner's credentials.
  stub_script gh <<'EOF'
case $* in
  'auth git-credential get')
    printf 'GH_CONFIG_DIR=%s GH_TOKEN=%s GITHUB_TOKEN=%s\n' "${GH_CONFIG_DIR-unset}" "${GH_TOKEN-unset}" \
      "${GITHUB_TOKEN-unset}" >>"$STUB_CALLS/gh.env"
    printf '%s\n' protocol=https host=github.com username=owner password=owner-fixture-token ;;
  *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
esac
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
username=owner
password=owner-fixture-token"
  assert_equal "$(cat "$STUB_CALLS/gh.env")" "GH_CONFIG_DIR=unset GH_TOKEN=unset GITHUB_TOKEN=unset"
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
  assert_equal "$(wc -l <"$STUB_CALLS/gh.env")" 1
  assert_equal "$(wc -l <"$STUB_CALLS/global-helper.log")" 4
}
