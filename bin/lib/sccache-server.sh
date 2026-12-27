# The team's compile server: sccache's server in a user unit of its own, in agent-team.slice, with
# enough compile jobs to use the slice's cores. sccache counts its jobs once, at its start, from the
# processors it may use, and a CPU quota above it caps that count at the quota's whole cores. A
# client that finds no server starts one in its own session, under that session's limits, and it
# ends with that session: so the team starts the server itself, before the first compile.
# Sourced by bin/lib/teamd.sh, which bin/lib/team.sh sources, and by the rust toolkit's
# SessionStart hook.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/sccache-server.sh"
#
# It provides:
#   team_sccache_ensure
#       starts the team's unit on the caller's port, unless a server is already there. It does
#       nothing for a caller whose RUSTC_WRAPPER does not name sccache, one that reaches its server
#       on a socket (SCCACHE_SERVER_UDS, as a planner or a reviewer does), and a machine with no
#       user manager. A server the unit did not start is left as is. A unit that does not come up
#       is stopped where the user manager says its state, and the build goes on as sccache does by
#       itself. Where a server takes the port between the look and the unit's start, the unit
#       cannot bind it and is restarted until systemd's start limit ends it. Notes go to stderr;
#       it always returns 0. The unit of a port other than 4226 gets the caller's SCCACHE_*
#       settings; the one on 4226 gets none of them, and has sccache's config file and the user
#       manager's environment.
#   team_sccache_jobs <quota percent|none> <processors>
#       prints the jobs the server gets: twice the quota's cores, rounded up, at least 4 and at most
#       the processors; with no quota, the processors.
#   team_sccache_port       prints the caller's port: SCCACHE_SERVER_PORT, else sccache's 4226.
#   team_sccache_unit       prints the unit's name for that port.
#   team_sccache_listening  succeeds when something listens on that port of this machine.
#   team_unit_cpu_quota <unit>
#       prints a user unit's CPU quota as a whole percentage, or "none" for no quota or no answer.
#
# TEAM_SCCACHE_SLICE names the slice the unit goes in, a test's own; unset, agent-team.slice.
# shellcheck shell=bash

team_sccache_port() {
  echo "${SCCACHE_SERVER_PORT:-4226}"
}

team_sccache_unit() {
  local port
  port=$(team_sccache_port)
  if [[ $port == 4226 ]]; then
    echo agent-team-sccache.service
  else
    echo "agent-team-sccache-$port.service"
  fi
}

team_sccache_listening() {
  local fd
  { exec {fd}<>"/dev/tcp/127.0.0.1/$(team_sccache_port)"; } 2>/dev/null || return 1
  exec {fd}>&-
}

team_unit_cpu_quota() {
  local value
  # CPUQuotaPerSecUSec is systemd's time span, as "3.600000s" or "500ms", or "infinity".
  value=$(timeout 2 systemctl --user show -P CPUQuotaPerSecUSec "$1" 2>/dev/null) || value=''
  if [[ -z $value || $value == infinity ]]; then
    echo none
    return 0
  fi
  jq -rn --arg v "$value" '[$v | scan("([0-9.]+)(min|ms|us|s)") | (.[0] | tonumber) * {min: 60e6, s: 1e6, ms: 1e3, us: 1}[.[1]]]
    | if . == [] then "none" else add / 1e4 | round end'
}

team_sccache_jobs() {
  local percent=$1 processors=$2 jobs=$2
  if [[ $percent =~ ^[0-9]+$ ]]; then
    jobs=$(((2 * percent + 99) / 100))
    ((jobs >= 4)) || jobs=4
    ((jobs <= processors)) || jobs=$processors
  fi
  echo "$jobs"
}

# A property of the unit, empty when the user manager does not answer: _team_sccache_show <name>
_team_sccache_show() {
  timeout 2 systemctl --user show -P "$1" "$(team_sccache_unit)" 2>/dev/null </dev/null || true
}

# Stops a unit that did not come up, its restarts with it: _team_sccache_give_up <what it did>
_team_sccache_give_up() {
  echo "sccache: $(team_sccache_unit) $1 and is stopped; the first compile starts a server of its own" >&2
  timeout 3 systemctl --user stop "$(team_sccache_unit)" >/dev/null 2>&1 || true
  timeout 2 systemctl --user reset-failed "$(team_sccache_unit)" >/dev/null 2>&1 || true
}

team_sccache_ensure() {
  [[ ${RUSTC_WRAPPER:-} == sccache || ${RUSTC_WRAPPER:-} == */sccache ]] || return 0
  [[ -z ${SCCACHE_SERVER_UDS:-} ]] || return 0
  local sccache unit port state
  sccache=$(command -v sccache) || return 0
  command -v systemd-run >/dev/null && command -v systemctl >/dev/null || return 0
  unit=$(team_sccache_unit)
  port=$(team_sccache_port)
  # A user manager that does not say the unit is not running is asked for nothing.
  state=$(_team_sccache_show ActiveState)
  [[ $state == inactive || $state == failed ]] || return 0
  if team_sccache_listening; then
    state=$(_team_sccache_show ActiveState)
    [[ $state != inactive && $state != failed ]] ||
      echo "sccache: a server $unit did not start holds port $port and is left as is;" \
        "the next start after that server has ended takes its place" >&2
    return 0
  fi

  local slice=${TEAM_SCCACHE_SLICE:-agent-team.slice} percent processors jobs name out tries
  percent=$(team_unit_cpu_quota "$slice") || percent=none
  processors=$(nproc --all 2>/dev/null) || return 0
  jobs=$(team_sccache_jobs "$percent" "$processors")
  # A server of a port of its own gets its caller's sccache settings, its cache directory among
  # them. The one on the machine's port serves every task and does not idle out, so no caller's
  # settings reach it: it has the machine's, sccache's config file and the user manager's own.
  local setenv_args=()
  while IFS= read -r name; do
    [[ $port == 4226 || $name != SCCACHE_* ]] || setenv_args+=("--setenv=$name")
  done < <(compgen -e)

  # CPUAffinity gives the server its job count, and /sys/fs/cgroup hidden from it, in a user
  # namespace of its own, keeps it from reading the slice's quota and counting fewer; the kernel
  # holds the quota all the same. The last --setenv of a name wins, so the unit's own come after
  # the caller's. Never idle out: the next client would start a server in its own session.
  # MemoryMax is 2G a job: four release compiles of this workspace at once peaked at 1.4 GB for
  # the whole unit, and a heavier crate than any here must not fail its build.
  if ! out=$(timeout 3 systemd-run --user --quiet --collect --service-type=exec --unit="$unit" --slice="$slice" \
    -p CPUAffinity="0-$((jobs - 1))" -p PrivateUsers=yes -p TemporaryFileSystem=/sys/fs/cgroup \
    -p CPUWeight="$((100 * jobs))" -p MemoryMax="$((2 * jobs))G" -p MemorySwapMax=0 -p OOMPolicy=continue \
    -p OOMScoreAdjust=1000 -p Restart=on-failure \
    "${setenv_args[@]}" --setenv=SCCACHE_SERVER_PORT="$port" --setenv=SCCACHE_NO_DAEMON=1 \
    --setenv=SCCACHE_START_SERVER=1 --setenv=SCCACHE_IDLE_TIMEOUT=0 -- "$sccache" 2>&1 </dev/null); then
    # Another caller may have started the unit since it was read: that one is left to run, and so
    # is one whose state is not said, which may be it.
    state=$(_team_sccache_show SubState)
    case $state in
      running | start) ;;
      '')
        echo "sccache: $unit did not start (${out##*$'\n'}); it is not stopped," \
          "since the user manager does not say its state" >&2
        ;;
      *) _team_sccache_give_up "did not start (${out##*$'\n'})" ;;
    esac
    return 0
  fi
  # The server listens a moment after its start, and a client before that would start another.
  for ((tries = 0; tries < 30; tries++)); do
    ! team_sccache_listening || return 0
    sleep 0.1
  done
  # One still running is only slow, and is left to come up, as is one whose state is not said.
  state=$(_team_sccache_show SubState)
  [[ -z $state || $state == running ]] || _team_sccache_give_up "did not listen on port $port"
  return 0
}
