#!/usr/bin/env bats
# tests/docker-hub-mirror, which CI's toolkits job runs before its first pull, on a stub sudo
# (which runs the command it is given, as the runner's passwordless sudo does), a stub systemctl
# and a stub docker, with the daemon's settings file inside the test's own directory
# (DOCKER_HUB_MIRROR_DAEMON_JSON): what the script writes into it, what it keeps of what the file
# held, when it restarts the daemon, and what it does when the daemon does not report the mirror.
# Nothing here reaches Docker or needs root.

load helpers/common

MIRROR=https://mirror.gcr.io
SCRIPT=''

setup() {
  sandbox
  SCRIPT=$REPO_ROOT/tests/docker-hub-mirror
  export DOCKER_HUB_MIRROR_DAEMON_JSON=$BATS_TEST_TMPDIR/etc/docker/daemon.json GITHUB_ACTIONS=true
  stub_command sudo systemctl docker
  # sudo -n, as the script calls it: it never asks for a password.
  stub_script sudo <<'EOF'
[[ $1 == -n ]] || { echo "sudo called without -n: $*" >&2; exit 1; }
shift
"$@"
EOF
  : >"$STUB_FIXTURES/systemctl.out"
  # docker info, as a daemon that took up the settings file reports its mirrors: each with a
  # trailing slash.
  stub_script docker <<'EOF'
jq -r '."registry-mirrors"[]? | . + "/"' "$DOCKER_HUB_MIRROR_DAEMON_JSON"
EOF
}

@test "a runner with no settings file gets one naming the mirror, and its daemon is restarted" {
  run "$SCRIPT"
  assert_equal "$status" 0
  assert_equal "$(jq -c . "$DOCKER_HUB_MIRROR_DAEMON_JSON")" "{\"registry-mirrors\":[\"$MIRROR\"]}"
  assert_equal "$(stub_calls systemctl)" '["restart","docker"]'
  assert_contains "$output" "pulled through $MIRROR first"
}

@test "the mirror goes first, and the other settings and mirrors the file held stay" {
  mkdir -p "${DOCKER_HUB_MIRROR_DAEMON_JSON%/*}"
  echo '{"log-driver":"local","registry-mirrors":["https://other.example","'"$MIRROR"'"]}' \
    >"$DOCKER_HUB_MIRROR_DAEMON_JSON"
  run "$SCRIPT"
  assert_equal "$status" 0
  assert_equal "$(jq -c . "$DOCKER_HUB_MIRROR_DAEMON_JSON")" \
    "{\"log-driver\":\"local\",\"registry-mirrors\":[\"$MIRROR\",\"https://other.example\"]}"
}

@test "running it twice leaves the mirror once" {
  "$SCRIPT"
  run "$SCRIPT"
  assert_equal "$status" 0
  assert_equal "$(jq -c '."registry-mirrors"' "$DOCKER_HUB_MIRROR_DAEMON_JSON")" "[\"$MIRROR\"]"
}

@test "a daemon that does not report the mirror fails the step, naming what it reports" {
  stub_script docker <<'EOF'
echo https://other.example/
EOF
  run "$SCRIPT"
  assert_equal "$status" 1
  assert_contains "$output" "does not report $MIRROR as a registry mirror (it reports: https://other.example/"
}

@test "a daemon that reports no mirror at all fails the step" {
  stub_script docker <<'EOF'
:
EOF
  run "$SCRIPT"
  assert_equal "$status" 1
  assert_contains "$output" "(it reports: none)"
}

@test "a daemon that does not restart fails the step with systemctl's status, before Docker is asked" {
  stub_script systemctl <<'EOF'
echo 'Job for docker.service failed.' >&2
exit 3
EOF
  run "$SCRIPT"
  assert_equal "$status" 3
  assert_contains "$output" 'Job for docker.service failed.'
  [[ $output != *"are pulled through"* ]]
  [[ ! -e $STUB_CALLS/docker.log ]]
}

@test "a daemon that does not answer after its restart fails the step with docker info's status and words" {
  stub_script docker <<'EOF'
echo 'Cannot connect to the Docker daemon' >&2
exit 1
EOF
  run "$SCRIPT"
  assert_equal "$status" 1
  assert_contains "$output" 'Cannot connect to the Docker daemon'
  [[ $output != *"are pulled through"* && $output != *"does not report"* ]]
  assert_equal "$(stub_calls systemctl)" '["restart","docker"]'
}

@test "a settings file that is not JSON is left as it was, and the daemon is not restarted" {
  mkdir -p "${DOCKER_HUB_MIRROR_DAEMON_JSON%/*}"
  echo 'not json' >"$DOCKER_HUB_MIRROR_DAEMON_JSON"
  run "$SCRIPT"
  assert_equal "$status" 1
  assert_contains "$output" "could not be added to"
  assert_equal "$(<"$DOCKER_HUB_MIRROR_DAEMON_JSON")" 'not json'
  [[ ! -e $STUB_CALLS/systemctl.log ]]
}

@test "outside a GitHub Actions runner it refuses before it runs sudo, restarts Docker or writes a file" {
  unset GITHUB_ACTIONS
  run "$SCRIPT"
  assert_equal "$status" 1
  assert_contains "$output" "runs only on a GitHub Actions runner"
  [[ ! -e $STUB_CALLS/sudo.log && ! -e $STUB_CALLS/systemctl.log && ! -e $STUB_CALLS/docker.log ]]
  [[ ! -e $DOCKER_HUB_MIRROR_DAEMON_JSON ]]
}

@test "--help prints the header and an argument is refused" {
  run "$SCRIPT" --help
  assert_equal "$status" 0
  assert_contains "$output" "Usage: tests/docker-hub-mirror"
  run "$SCRIPT" extra
  assert_equal "$status" 2
  assert_contains "$output" "usage: tests/docker-hub-mirror"
}
