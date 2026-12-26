#!/usr/bin/env bats
# bin/lib/rootless-docker against stubbed machine tools: curl hands it an archive the test builds,
# whose programs are fakes, sha256sum answers the pinned hash, the docker stub answers as the
# context selected and the daemon the fake set-up tool starts would, and /etc and /proc are the
# sandbox's. tests/rootless-docker-drill checks the same helper on a real daemon.

load helpers/common

version=29.10.2
x86_hash=6d5c1ca19b94d47a7fe07af0156fb1a228728880d2a45baaa013afa39bf2d200
arm_hash=9cdadfde2a77c27308ed06d0b610e9ddaf8b21449cb38f99f674020de91fc932

setup() {
  sandbox
  dir=$HOME/.local/share/agent-team/docker-rootless
  archive
  machine
}

# The archive Docker publishes, its programs fakes: the set-up tool logs its arguments to
# $STUB_CALLS/setuptool.log and starts the daemon the docker stub answers for, unless
# $STUB_FIXTURES/setuptool-fails is there.
archive() {
  local stage=$BATS_TEST_TMPDIR/stage name=docker-rootless-extras noop
  mkdir -p "$stage/$name"
  ln "$(shared rootless-setuptool <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$STUB_CALLS/setuptool.log"
cat "$HOME/.config/systemd/user/docker.service.d/agent-team.conf" >"$STUB_CALLS/drop-in-at-setup" 2>/dev/null || true
[[ ! -e $STUB_FIXTURES/setuptool-sleeps ]] || sleep 1
# The real tool looks for these on PATH.
command -v dockerd-rootless.sh rootlesskit >/dev/null
if [[ -e $STUB_FIXTURES/setuptool-fails ]]; then
  echo '[ERROR] Missing system requirements. Run the following commands'
  echo '[ERROR] modprobe nf_tables'
  echo
  exit 1
fi
: >"$STUB_FIXTURES/daemon"
EOF
)" "$stage/$name/dockerd-rootless-setuptool.sh"
  noop=$(shared rootless-noop <<<'#!/bin/sh')
  ln "$noop" "$stage/$name/dockerd-rootless.sh"
  ln "$noop" "$stage/$name/rootlesskit"
  tar -czf "$BATS_TEST_TMPDIR/archive.tgz" -C "$stage" "$name"
}

# A Linux x86_64 account named agents, in no group but its own, with every requirement met and no
# daemon yet.
machine() {
  stub_command uname id sha256sum docker dockerd newuidmap sleep
  stub_script uname <<'EOF'
case $1 in -s) cat "$STUB_FIXTURES/kernel" ;; -m) cat "$STUB_FIXTURES/arch" ;; *) exit 1 ;; esac
EOF
  echo Linux >"$STUB_FIXTURES/kernel"
  echo x86_64 >"$STUB_FIXTURES/arch"
  stub_script id <<'EOF'
case "$*" in
  -u) echo 1001 ;;
  -un) echo agents ;;
  -nG) cat "$STUB_FIXTURES/groups-now"; [[ ! -e $STUB_FIXTURES/nameless-group ]] || exit 1 ;;
  '-nG agents') cat "$STUB_FIXTURES/groups"; [[ ! -e $STUB_FIXTURES/nameless-group ]] || exit 1 ;;
  *) exit 1 ;;
esac
EOF
  echo agents >"$STUB_FIXTURES/groups-now"
  echo agents >"$STUB_FIXTURES/groups"
  stub_script curl <<EOF
[[ ! -e \$STUB_FIXTURES/curl-fails ]] || exit 22
while ((\$#)); do
  if [[ \$1 == -o ]]; then cat "$BATS_TEST_TMPDIR/archive.tgz" >"\$2"; exit 0; fi
  shift
done
exit 1
EOF
  stub_script sha256sum <<'EOF'
printf '%s  %s\n' "$(cat "$STUB_FIXTURES/hash")" "$1"
EOF
  echo "$x86_hash" >"$STUB_FIXTURES/hash"
  # The rootless daemon answers once it is up and the rootless context is selected; until then
  # the machine's daemon is asked, which is closed to this account.
  stub_script docker <<'EOF'
case "$*" in
  'info --format {{.SecurityOptions}}')
    if [[ -e $STUB_FIXTURES/context && -e $STUB_FIXTURES/daemon ]]; then
      echo '[name=seccomp,profile=builtin name=rootless name=cgroupns]'
    else
      echo 'permission denied while trying to connect to the Docker daemon' >&2
      exit 1
    fi ;;
  'context use rootless')
    [[ ! -e $STUB_FIXTURES/context-fails ]] || exit 1
    : >"$STUB_FIXTURES/context" ;;
  *) exit 1 ;;
esac
EOF
  stub_script systemctl <<'EOF'
case "$*" in
  '--user show-environment') [[ ! -e $STUB_FIXTURES/no-systemd ]] ;;
  '--user daemon-reload') ;;
  '--user restart docker.service') [[ ! -e $STUB_FIXTURES/restart-fails ]] ;;
  *) exit 1 ;;
esac
EOF
  stub_reply sleep ''
  mkdir -p "$TEAM_SYSTEM_ROOT/etc" "$TEAM_CGROUP_ROOT/proc/sys/kernel"
  echo agents:100000:65536 >"$TEAM_SYSTEM_ROOT/etc/subuid"
  echo agents:100000:65536 >"$TEAM_SYSTEM_ROOT/etc/subgid"
}

# rootless_docker <status> <arg>...: runs rootless-docker <arg>..., expecting <status>.
rootless_docker() {
  run_bin "-$1" lib/rootless-docker "${@:2}"
}

# How many times <name> was called.
calls() {
  [[ -e $STUB_CALLS/$1.log ]] || { echo 0; return; }
  grep -c "${2:-}" "$STUB_CALLS/$1.log" || true
}

restarts() {
  calls systemctl restart
}

# Nothing of an install is there, whole or part.
assert_nothing_installed() {
  run find "$HOME/.local" -mindepth 1 -name 'docker-rootless*' ! -name docker-rootless.lock
  assert_equal "$output" ''
}

# A command on PATH is hidden by a PATH of links to every other one.
path_without() {
  local links=$BATS_TEST_TMPDIR/path-without dir file name targets=()
  local -A seen=()
  for name; do seen[$name]=1; done
  mkdir -p "$links"
  local IFS=:
  for dir in $PATH; do
    [[ -d $dir ]] || continue
    for file in "$dir"/*; do
      name=${file##*/}
      [[ -z ${seen[$name]:-} && -x $file && ! -d $file ]] || continue
      seen[$name]=1
      targets+=("$file")
    done
  done
  ln -s -t "$links" -- "${targets[@]}"
  echo "$links"
}

# refused <line>: install exits 1 printing <line> alone, having fetched, unpacked and set up
# nothing.
refused() {
  rootless_docker 1 install
  assert_equal "$output" "rootless-docker: $1"
  assert_equal "$(calls curl) $(calls setuptool) $(calls docker 'context')" "0 0 0"
  [ ! -e "$HOME/.local" ]
}

@test "install downloads the pinned archive, unpacks it, runs Docker's set-up tool and selects the rootless context" {
  rootless_docker 0 install
  assert_equal "${lines[-1]}" \
    "rootless-docker: rootless Docker $version is set up: this account's daemon answers"
  run cat "$STUB_CALLS/curl.log"
  assert_contains "$output" "https://download.docker.com/linux/static/stable/x86_64/docker-rootless-extras-$version.tgz"
  run cat "$STUB_CALLS/setuptool.log"
  assert_equal "$output" install
  assert_equal "$(cd "${dir:?}" && echo *)" \
    "docker dockerd-rootless-setuptool.sh dockerd-rootless.sh ready rootlesskit version"
  assert_equal "$(readlink "$dir/docker")" "$BATS_TEST_TMPDIR/stubs/docker"
  assert_equal "$(cat "$dir/version")" "$version"
  assert_equal "$(restarts) $(calls docker 'context')" "1 1"
  run find "${dir%/*}" -mindepth 1 -maxdepth 1 -printf '%f\n'
  assert_equal "$(sort <<<"$output")" $'docker-rootless\ndocker-rootless.lock'
}

@test "install keeps the daemon in RootlessKit's network namespace, set before anything starts it" {
  rootless_docker 0 install
  assert_equal "$(cat "$STUB_CALLS/drop-in-at-setup")" \
    $'[Service]\nEnvironment=DOCKERD_ROOTLESS_ROOTLESSKIT_DETACH_NETNS=false'
  # The set-up tool reloads nothing where an earlier run left the service's file.
  run grep -o -e daemon-reload -e restart "$STUB_CALLS/systemctl.log"
  assert_equal "$output" $'daemon-reload\nrestart'
}

@test "install takes the aarch64 archive and its hash on aarch64, and no other architecture" {
  echo aarch64 >"$STUB_FIXTURES/arch"
  echo "$arm_hash" >"$STUB_FIXTURES/hash"
  rootless_docker 0 install
  run cat "$STUB_CALLS/curl.log"
  assert_contains "$output" "https://download.docker.com/linux/static/stable/aarch64/docker-rootless-extras-$version.tgz"
  echo armv7l >"$STUB_FIXTURES/arch"
  rootless_docker 1 install
  assert_equal "$output" "rootless-docker: Docker's rootless archive has no pinned hash for armv7l"
}

@test "a second install changes nothing" {
  rootless_docker 0 install
  : >"$dir/untouched"
  rootless_docker 0 install
  assert_equal "$output" "rootless-docker: rootless Docker $version is set up: this account's daemon answers"
  assert_equal "$(calls curl) $(calls setuptool) $(restarts) $(calls docker 'context')" "1 1 1 1"
  [ -e "$dir/untouched" ]
}

@test "install finishes after a stop at any step" {
  : >"$STUB_FIXTURES/curl-fails"
  rootless_docker 1 install
  assert_equal "$output" "rootless-docker: could not download https://download.docker.com/linux/static/stable/x86_64/docker-rootless-extras-$version.tgz"
  assert_nothing_installed
  rm "$STUB_FIXTURES/curl-fails"

  : >"$STUB_FIXTURES/setuptool-fails"
  rootless_docker 1 install
  assert_equal "${lines[-1]}" \
    "rootless-docker: Docker's set-up tool failed: [ERROR] modprobe nf_tables"
  assert_contains "$output" "[ERROR] Missing system requirements. Run the following commands"
  rm "$STUB_FIXTURES/setuptool-fails"

  : >"$STUB_FIXTURES/restart-fails"
  rootless_docker 1 install
  assert_equal "${lines[-1]}" \
    "rootless-docker: systemctl --user restart docker.service failed: journalctl --user -u docker.service says why"
  rm "$STUB_FIXTURES/restart-fails"

  : >"$STUB_FIXTURES/context-fails"
  rootless_docker 1 install
  assert_equal "${lines[-1]}" "rootless-docker: docker context use rootless failed"
  rm "$STUB_FIXTURES/context-fails"

  rootless_docker 0 install
  # The archive unpacked by the run the set-up tool failed is not fetched again.
  assert_equal "$(calls curl)" 2
  [ -e "$dir/ready" ]
}

@test "install fails when the daemon does not answer in 60 s, and the next run finishes" {
  # A daemon that never comes up: the set-up tool's start is undone before anyone asks.
  stub_script systemctl <<'EOF'
case "$*" in
  '--user restart docker.service') rm -f "$STUB_FIXTURES/daemon" ;;
  *) exit 0 ;;
esac
EOF
  rootless_docker 1 install
  assert_equal "${lines[-1]}" \
    "rootless-docker: the daemon did not answer as rootless within 60 s: journalctl --user -u docker.service says why"
  [ ! -e "$dir/ready" ]
  # One sleep between two asks, the first ask of an unfinished run among them.
  assert_equal "$(calls sleep)" 59
  stub_script systemctl <<<'exit 0'
  rootless_docker 0 install
  [ -e "$dir/ready" ]
}

@test "install leaves nothing on a wrong hash" {
  echo 0000 >"$STUB_FIXTURES/hash"
  rootless_docker 1 install
  assert_equal "$output" "rootless-docker: https://download.docker.com/linux/static/stable/x86_64/docker-rootless-extras-$version.tgz has the SHA-256 0000, not $x86_hash: nothing is installed"
  assert_nothing_installed
  assert_equal "$(calls setuptool)" 0
  run find "$TMPDIR" -type f -name 'tmp.*'
  assert_equal "$output" ''
}

@test "install replaces another version and restarts the service" {
  mkdir -p "$dir"
  echo 29.0.0 >"$dir/version"
  : >"$dir/ready"
  : >"$dir/old-file"
  : >"$STUB_FIXTURES/context"
  : >"$STUB_FIXTURES/daemon"
  rootless_docker 0 install
  assert_equal "$(cat "$dir/version")" "$version"
  [ ! -e "$dir/old-file" ]
  assert_equal "$(restarts)" 1
  run find "${dir%/*}" -mindepth 1 -maxdepth 1 -printf '%f\n'
  assert_equal "$(sort <<<"$output")" $'docker-rootless\ndocker-rootless.lock'
}

@test "two installs at once end as one" {
  # The set-up tool of the first is still running while the second starts.
  rm "$BATS_TEST_TMPDIR/stubs/sleep"
  : >"$STUB_FIXTURES/setuptool-sleeps"
  "$REPO_ROOT/bin/lib/rootless-docker" install >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$! second=0
  "$REPO_ROOT/bin/lib/rootless-docker" install >"$BATS_TEST_TMPDIR/second" 2>&1 3>&- || second=$?
  wait "$first"
  assert_equal "$second" 0
  assert_equal "$(calls curl) $(calls setuptool) $(restarts)" "1 1 1"
}

@test "install refuses an OS other than Linux, saying what Daniel does" {
  echo Darwin >"$STUB_FIXTURES/kernel"
  refused "rootless Docker is set up on Linux only: on macOS Daniel opens Docker Desktop in this account's desktop session"
}

@test "install refuses without docker or dockerd, saying what Daniel runs" {
  local bare
  for name in docker dockerd; do
    bare=$(path_without "$name")
    PATH=$bare refused "$name is not installed: Daniel runs sudo pacman -S docker"
    rm -rf "${bare:?}"
  done
}

@test "install refuses an account in the docker group, saying what Daniel runs" {
  local line="this account is in the docker group, which is root's equal: Daniel runs sudo gpasswd -d agents docker, then this account logs out and in"
  # The running session's groups, and then the account list's alone.
  echo 'agents docker' >"$STUB_FIXTURES/groups-now"
  refused "$line"
  echo agents >"$STUB_FIXTURES/groups-now"
  echo 'agents docker' >"$STUB_FIXTURES/groups"
  refused "$line"
}

@test "install goes by the groups id names where id fails on a group with no name" {
  # GNU id prints such a group's number, the rest by name, and exits 1.
  touch "$STUB_FIXTURES/nameless-group"
  echo 'agents docker 4242' >"$STUB_FIXTURES/groups-now"
  echo 'agents docker 4242' >"$STUB_FIXTURES/groups"
  refused "this account is in the docker group, which is root's equal: Daniel runs sudo gpasswd -d agents docker, then this account logs out and in"
  echo 'agents 4242' >"$STUB_FIXTURES/groups-now"
  echo 'agents 4242' >"$STUB_FIXTURES/groups"
  rootless_docker 0 install
}

@test "install refuses without newuidmap, saying what Daniel runs" {
  local bare
  bare=$(path_without newuidmap)
  PATH=$bare refused "newuidmap is missing: Daniel runs sudo pacman -S shadow"
}

@test "install refuses a kernel that keeps user namespaces from the account, saying what Daniel runs" {
  local sys=$TEAM_CGROUP_ROOT/proc/sys/kernel name value
  echo 1 >"$sys/unprivileged_userns_clone"
  echo 0 >"$sys/apparmor_restrict_unprivileged_userns"
  rootless_docker 0 install
  rm -rf "${HOME:?}/.local" "${STUB_CALLS:?}"/*
  for name in unprivileged_userns_clone:0:1 apparmor_restrict_unprivileged_userns:1:0; do
    IFS=: read -r name value want <<<"$name"
    echo "$value" >"$sys/$name"
    refused "the kernel keeps user namespaces from this account: Daniel runs echo kernel.$name=$want | sudo tee /etc/sysctl.d/90-agent-team-userns.conf && sudo sysctl --system"
    rm "$sys/$name"
  done
}

@test "install refuses an account with no subordinate ids, naming a range no account has" {
  echo other:165536:65536 >"$TEAM_SYSTEM_ROOT/etc/subuid"
  refused "/etc/subuid has no range for this account: Daniel runs sudo usermod --add-subuids 231072-296607 agents"
  echo agents:100000:65536 >"$TEAM_SYSTEM_ROOT/etc/subuid"
  rm "$TEAM_SYSTEM_ROOT/etc/subgid"
  refused "/etc/subgid has no range for this account: Daniel runs sudo usermod --add-subgids 165536-231071 agents"
}

@test "install takes a subordinate id range listed by the account's number" {
  echo 1001:100000:65536 >"$TEAM_SYSTEM_ROOT/etc/subuid"
  rootless_docker 0 install
}

@test "install refuses while the user's systemd does not answer, saying what Daniel runs" {
  : >"$STUB_FIXTURES/no-systemd"
  refused "the user's systemd does not answer: log in to this account itself (ssh agents@localhost, not su), or Daniel runs sudo loginctl enable-linger agents"
}

@test "install says every thing Daniel runs at once" {
  echo 'agents docker' >"$STUB_FIXTURES/groups"
  : >"$STUB_FIXTURES/no-systemd"
  rootless_docker 1 install
  assert_equal "${#lines[@]}" 2
}

@test "anything but install is a usage error" {
  rootless_docker 2 remove
  assert_contains "$output" "Usage: rootless-docker install"
  rootless_docker 2 install --force
  assert_equal "$(calls curl)" 0
}
