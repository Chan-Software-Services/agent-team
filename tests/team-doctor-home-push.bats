#!/usr/bin/env bats
# shellcheck disable=SC2153 # CODE_CHECKOUT and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the team home push line, whether a worker's GitHub credential may write to the
# records repository, on a stub gh that answers as GitHub would for the login each call runs on
# (the worker login's directory or the owner's) and logs the login variables beside each call.

load helpers/common
load helpers/doctor

RECORDS=Chan-Software-Services/agent-team-records
DOC='sops/machine-setup.md, "The worker login"'

setup() {
  sandbox
  doctor_machine
  only_checks 114-team-home-push.sh
  worker_login_on
  review_app_on
  # Everything right: the records repository answers the worker login 404, the reviewer App's
  # installation holds checks write and metadata read alone, and the repository has no deploy key.
  echo 404 >"$STUB_FIXTURES/records-status"
  installations '{"checks": "write", "metadata": "read"}'
  echo '[]' >"$STUB_FIXTURES/keys.json"
  stub_script gh <<'EOF'
printf '%s GH_CONFIG_DIR=<%s> GH_TOKEN=<%s> GITHUB_TOKEN=<%s>\n' "$*" "${GH_CONFIG_DIR-unset}" "${GH_TOKEN-unset}" \
  "${GITHUB_TOKEN-unset}" >>"$STUB_CALLS/gh.env"
# What the worker login may do on the records repository: a status of 404, 403, 401, 502, limit
# (GitHub's rate limit, a 403), none (no answer),
# raw (an answer that is not GitHub's JSON) or a role (push, pull), whose permissions GitHub
# answers. A .raw fixture is printed as it is, a page that is not GitHub's JSON.
case $* in
  'api repos/Chan-Software-Services/agent-team-records')
    case $(cat "$STUB_FIXTURES/records-status") in
      404) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
      403) echo "gh: Resource not accessible by personal access token (HTTP 403)" >&2; exit 1 ;;
      401) echo "gh: Bad credentials (HTTP 401)" >&2; exit 1 ;;
      502) echo "gh: Server Error (HTTP 502)" >&2; exit 1 ;;
      limit) echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1 ;;
      raw) echo '<html>a proxy page</html>' ;;
      none) echo "error connecting to api.github.com" >&2; exit 1 ;;
      push) echo '{"permissions": {"admin": false, "maintain": false, "push": true, "triage": true, "pull": true}}' ;;
      pull) echo '{"permissions": {"admin": false, "maintain": false, "push": false, "triage": false, "pull": true}}' ;;
    esac ;;
  'api --paginate orgs/Chan-Software-Services/installations --jq .installations[]')
    if [[ -f $STUB_FIXTURES/installations.err ]]; then cat "$STUB_FIXTURES/installations.err" >&2; exit 1; fi
    if [[ -f $STUB_FIXTURES/installations.raw ]]; then cat "$STUB_FIXTURES/installations.raw"; exit 0; fi
    jq -c '.[]' "$STUB_FIXTURES/installations.json" ;;
  'api --paginate repos/Chan-Software-Services/agent-team-records/keys --jq .[]')
    if [[ -f $STUB_FIXTURES/keys.err ]]; then cat "$STUB_FIXTURES/keys.err" >&2; exit 1; fi
    if [[ -f $STUB_FIXTURES/keys.raw ]]; then cat "$STUB_FIXTURES/keys.raw"; exit 0; fi
    jq -c '.[]' "$STUB_FIXTURES/keys.json" ;;
  *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# The owner's App installations, as GitHub lists them on the owner login: the reviewer App's
# (review_app_on's id 123456) with the permissions <reviewer> (a JSON object, or null for no
# installation of it), then another App's with contents write on the repositories it chose,
# whose list the owner login cannot read: installations <reviewer>
installations() {
  jq -n --argjson reviewer "$1" '[
    if $reviewer == null then empty else {id: 1, app_id: 123456, app_slug: "team-reviewer",
      repository_selection: "all", permissions: $reviewer} end,
    {id: 2, app_id: 654321, app_slug: "other-app", repository_selection: "selected",
      permissions: {contents: "write", metadata: "read", workflows: "write"}}]' >"$STUB_FIXTURES/installations.json"
}

# The team home push line's FAIL with <reason> and <fix>.
fails_with() {
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home push')" "FAIL team home push: $1; fix: $2"
}

@test "the team home push line passes when no worker credential may push to the records repository, asking each on its login" {
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push')" "PASS team home push: no worker credential may push to $RECORDS: the worker login team-worker-bot cannot see it, the reviewer App's installation holds no contents or administration write, and no deploy key writes"
  local worker="GH_CONFIG_DIR=<$HOME/.config/agent-team/gh-worker> GH_TOKEN=<> GITHUB_TOKEN=<>"
  local owner='GH_CONFIG_DIR=<unset> GH_TOKEN=<unset> GITHUB_TOKEN=<unset>'
  assert_equal "$(cat "$STUB_CALLS/gh.env")" "api repos/$RECORDS $worker
api --paginate orgs/Chan-Software-Services/installations --jq .installations[] $owner
api --paginate repos/$RECORDS/keys --jq .[] $owner"
}

@test "the team home push line passes when the reviewer App is not installed on the owner" {
  installations null
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push')" "PASS team home push: no worker credential may push to $RECORDS: the worker login team-worker-bot cannot see it, the reviewer App's installation holds no contents or administration write, and no deploy key writes"
}

@test "the team home push line fails when the worker login reaches the records repository by any answer but 404, as the worker login line does" {
  local status
  for status in push pull 403 raw; do
    echo "$status" >"$STUB_FIXTURES/records-status"
    fails_with "the worker login team-worker-bot reaches $RECORDS, which it must not see at all" \
      "Daniel removes team-worker-bot's access to $RECORDS on GitHub"
  done
}

@test "the team home push line fails as unanswered, never as reaching, when GitHub refuses the worker login's token, errs or is rate limited" {
  local status error
  for status in 401 502 limit; do
    echo "$status" >"$STUB_FIXTURES/records-status"
    case $status in
      401) error="gh: Bad credentials (HTTP 401)" ;;
      502) error="gh: Server Error (HTTP 502)" ;;
      limit) error="gh: API rate limit exceeded for user ID 1. (HTTP 403)" ;;
    esac
    fails_with "GitHub did not answer whether the worker login reaches $RECORDS: $error" \
      "run team-doctor again once GitHub answers"
  done
}

@test "the team home push line fails when GitHub gives no answer for the worker login" {
  echo none >"$STUB_FIXTURES/records-status"
  fails_with "GitHub did not answer whether the worker login reaches $RECORDS: error connecting to api.github.com" \
    "run team-doctor again once GitHub answers"
}

@test "the team home push line fails when the reviewer App's installation holds contents or administration write" {
  local fix="leaving checks write and metadata read"
  installations '{"checks": "write", "metadata": "read", "contents": "write"}'
  fails_with "the reviewer App's installation on Chan-Software-Services holds contents write, which may push to $RECORDS" \
    "Daniel takes contents back to no access in the App's permissions, $fix"
  installations '{"checks": "write", "metadata": "read", "administration": "write"}'
  fails_with "the reviewer App's installation on Chan-Software-Services holds administration write, which may push to $RECORDS" \
    "Daniel takes administration back to no access in the App's permissions, $fix"
  installations '{"checks": "write", "contents": "write", "administration": "write"}'
  fails_with "the reviewer App's installation on Chan-Software-Services holds contents and administration write, which may push to $RECORDS" \
    "Daniel takes contents and administration back to no access in the App's permissions, $fix"
  # Read access writes nothing.
  installations '{"checks": "write", "contents": "read", "administration": "read"}'
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push' | cut -d: -f1)" "PASS team home push"
}

@test "the team home push line fails when GitHub does not list the owner's App installations" {
  echo "gh: Must have admin rights to Repository. (HTTP 403)" >"$STUB_FIXTURES/installations.err"
  fails_with "GitHub did not answer what the reviewer App may do on Chan-Software-Services: gh: Must have admin rights to Repository. (HTTP 403)" \
    "the github login line's fix, then run team-doctor again"
}

@test "the team home push line fails on a deploy key that is not read-only, and passes a read-only one" {
  echo '[{"id": 7, "title": "backup", "read_only": true}, {"id": 8, "title": "laptop", "read_only": false}]' >"$STUB_FIXTURES/keys.json"
  fails_with "the deploy key laptop (8) may push to $RECORDS" "Daniel removes that deploy key of $RECORDS on GitHub"
  echo '[{"id": 7, "title": "backup", "read_only": true}]' >"$STUB_FIXTURES/keys.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push' | cut -d: -f1)" "PASS team home push"
}

@test "the team home push line fails when GitHub does not list the records repository's deploy keys" {
  echo "gh: Not Found (HTTP 404)" >"$STUB_FIXTURES/keys.err"
  fails_with "GitHub did not answer which deploy keys $RECORDS has: gh: Not Found (HTTP 404)" \
    "the github login line's fix, then run team-doctor again"
}

@test "with the worker login off the team home push line warns, still judging the App and the deploy keys" {
  worker_login_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push')" "WARN team home push: the worker login is off, so every session runs on the machine's own GitHub login, the owner's, which the team home's own pushes need; fix: Daniel sets up the worker login, as $DOC says"
  assert_equal "$(grep -c "^api repos/$RECORDS " "$STUB_CALLS/gh.env")" 0
  echo '[{"id": 8, "title": "laptop", "read_only": false}]' >"$STUB_FIXTURES/keys.json"
  fails_with "the deploy key laptop (8) may push to $RECORDS" "Daniel removes that deploy key of $RECORDS on GitHub"
}

@test "with the reviewer App off the team home push line asks nothing of App installations" {
  review_app_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home push')" "PASS team home push: no worker credential may push to $RECORDS: the worker login team-worker-bot cannot see it, and no deploy key writes"
  assert_equal "$(grep -c installations "$STUB_CALLS/gh.env")" 0
}

@test "the team home push line is left out, asking GitHub nothing, while bin/lib/worker-login or bin/lib/review-app is malformed" {
  echo 'login=' >"$CODE_CHECKOUT/bin/lib/worker-login"
  run_bin team-doctor
  assert_equal "$(line_of 'team home push')" ""
  worker_login_on
  echo 'id=' >"$CODE_CHECKOUT/bin/lib/review-app"
  run_bin team-doctor
  assert_equal "$(line_of 'team home push')" ""
  assert_equal "$(stub_calls gh)" ""
}

@test "the team home push line is left out, asking GitHub nothing, while the worker login's file is not usable here" {
  rm "$HOME/.config/agent-team/gh-worker/hosts.yml"
  run_bin team-doctor
  assert_equal "$(line_of 'team home push')" ""
  assert_equal "$(stub_calls gh)" ""
}

@test "the team home push line fails when GitHub's list of installations or deploy keys is not JSON" {
  echo '<html>a proxy page</html>' >"$STUB_FIXTURES/installations.raw"
  fails_with "GitHub's list of the App installations on Chan-Software-Services is not JSON" \
    "the github login line's fix, then run team-doctor again"
  rm "$STUB_FIXTURES/installations.raw"
  echo '<html>a proxy page</html>' >"$STUB_FIXTURES/keys.raw"
  fails_with "GitHub's list of the deploy keys of $RECORDS is not JSON" \
    "the github login line's fix, then run team-doctor again"
}
