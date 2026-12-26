# shellcheck shell=bash
# Where a test's teamd serve keeps its instance lock and its socket, by the rules teamd names them
# with, in one place for the helpers that read them: common.bash (teamd_test_instance,
# teamd_test_socket, teamd_test_stop), the launcher (teamd-start.bash) and the tests that check a
# socket. Sourced by common.bash and teamd-start.bash; it defines functions only.

# teamd_test_key <home>: the key teamd names the home's lock and socket by, the first 12 hex of the
# sha256 of the home's resolved path; a failure when the home cannot be resolved.
teamd_test_key() {
  local resolved key
  [[ -n ${1-} ]] || return 1
  resolved=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
  read -r key _ < <(printf %s "$resolved" | sha256sum)
  printf '%s\n' "${key:0:12}"
}

# teamd_test_instance_path <key>: the path of the instance lock of the teamd serve with that key,
# under HOME's state directory.
teamd_test_instance_path() {
  printf '%s\n' "$HOME/.local/state/agent-team/teamd-$1.lock"
}

# teamd_test_runtime_dir: the directory teamd serves its socket in, by the launcher's rule: under
# XDG_RUNTIME_DIR when it is absolute on a Linux kernel (teamd reads it there alone, by the
# machine's own kernel, whatever uname a test stubs), else under ~/.local/state/agent-team/run/.
# door-for-tests names it to the door as TEAM_RUNTIME_DIR, as teamd service ensure does in the
# door's unit. A failure when XDG_RUNTIME_DIR is not set.
teamd_test_runtime_dir() {
  local runtime=${XDG_RUNTIME_DIR:-}
  if [[ -z $runtime ]]; then
    echo "teamd-start: XDG_RUNTIME_DIR is not set" >&2
    return 1
  fi
  if [[ $(command -p uname -s) == Linux && $runtime == /* ]]; then
    printf '%s\n' "$runtime/agent-team"
  else
    printf '%s\n' "$HOME/.local/state/agent-team/run"
  fi
}

# teamd_test_socket_path <key>: the path of the socket of the teamd serve with that key, in
# teamd_test_runtime_dir; a failure when that has none.
teamd_test_socket_path() {
  local runtime
  runtime=$(teamd_test_runtime_dir) || return 1
  printf '%s\n' "$runtime/teamd-$1.sock"
}

# teamd_test_instance: the path of the instance lock of TEAM_HOME's teamd serve (a test for another
# home sets TEAM_HOME for the call); a failure when the home cannot be resolved.
teamd_test_instance() {
  local key
  key=$(teamd_test_key "${TEAM_HOME:-}") || return 1
  teamd_test_instance_path "$key"
}

# teamd_test_socket: the path of the socket of TEAM_HOME's teamd serve (a test for another home sets
# TEAM_HOME for the call); a failure when the home cannot be resolved.
teamd_test_socket() {
  local key
  key=$(teamd_test_key "${TEAM_HOME:-}") || return 1
  teamd_test_socket_path "$key"
}
