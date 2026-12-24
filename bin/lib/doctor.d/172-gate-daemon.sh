# gate daemon   The gate's daemon (no-mistakes daemon status, bounded to 30 s, its line "daemon
#               running (pid <n>)") runs the no-mistakes the tool no-mistakes line checked, so a pin
#               move that replaced the binary leaves no gate running the old one (and, with it, an
#               old agent adapter): on Linux the link /proc/<pid>/exe (under TEAM_CGROUP_ROOT, the
#               tests' seam for /) must be the very file command -v no-mistakes gives (the same
#               file, -ef) and not end " (deleted)"; on macOS, with no /proc, the daemon's elapsed
#               time (ps -o etime=) must not reach back before the binary was last written. A binary
#               replaced, or another no-mistakes, fails with no-mistakes daemon restart (never
#               --force) once no gate runs, which starts with "Daniel or the coordinator", so the
#               tools stage, which restarts a running daemon itself after it installs no-mistakes or
#               while this line fails, runs it as no command of its own. A daemon that is not
#               running passes; no-mistakes missing, a status that does not answer in 30
#               (TEAM_DOCTOR_DAEMON_SECONDS, for the tests) or gives no pid, a link that cannot be
#               read (the process ended, or is another user's) or an elapsed time that does not
#               parse warns.
# shellcheck shell=bash
# shellcheck disable=SC2154 # installed, os, scratch and gate_restart, the doctor's
# reads state from: 010-os.sh 030-tools.sh

# The elapsed seconds of ps's etime, [[dd-]hh:]mm:ss, or nothing for any other shape: etime_seconds
# <etime>
etime_seconds() {
  local days h m s rest=${1//[[:space:]]/}
  [[ $rest =~ ^(([0-9]+)-)?(([0-9]+):)?([0-9]+):([0-9]+)$ ]] || return 0
  days=${BASH_REMATCH[2]:-0} h=${BASH_REMATCH[4]:-0} m=${BASH_REMATCH[5]} s=${BASH_REMATCH[6]}
  echo $((((10#$days * 24 + 10#$h) * 60 + 10#$m) * 60 + 10#$s))
}

# Reports the line for the daemon <pid>: whether it runs the tool line's <checked> no-mistakes.
# daemon_exe <pid> <checked>
daemon_exe() {
  local pid=$1 checked=$2 link exe mtime etime elapsed now
  local who="the gate's daemon (pid $pid)"
  if [[ $os == macos ]]; then
    etime=$(ps -o etime= -p "$pid" 2>/dev/null) || etime=''
    elapsed=$(etime_seconds "$etime")
    mtime=$(stat -L -c %Y "$checked" 2>/dev/null) || mtime=''
    if [[ -z $elapsed || -z $mtime ]]; then
      report "gate daemon" WARN "unknown: ps gave no elapsed time for pid $pid, or $(tilde "$checked") cannot be read" "run team-doctor again"
      return
    fi
    printf -v now '%(%s)T' -1
    if ((mtime > now - elapsed)); then
      report "gate daemon" FAIL "$who started before $(tilde "$checked") was last written, so it may run the old binary" "$gate_restart"
    else
      report "gate daemon" PASS "$who runs $(tilde "$checked")"
    fi
    return
  fi
  link=${TEAM_CGROUP_ROOT:-}/proc/$pid/exe
  if ! exe=$(readlink "$link" 2>/dev/null) || [[ -z $exe ]]; then
    report "gate daemon" WARN "unknown: /proc/$pid/exe cannot be read" "run team-doctor again"
  elif [[ $exe == *' (deleted)' ]]; then
    report "gate daemon" FAIL "$who still runs $(tilde "${exe% (deleted)}"), deleted since it started, so its gate runs are not the no-mistakes the tool no-mistakes line checked" "$gate_restart"
  elif [[ ! $link -ef $checked ]]; then
    report "gate daemon" FAIL "$who runs $(tilde "$exe"), not $(tilde "$checked")" "$gate_restart"
  else
    report "gate daemon" PASS "$who runs $(tilde "$checked")"
  fi
}

# What no-mistakes daemon status said, which the gate uv line reads too.
gate_status=''
gate_checked=$(command -v no-mistakes 2>/dev/null) || gate_checked=''
if [[ -z ${installed[no-mistakes]:-} || -z $gate_checked ]]; then
  report "gate daemon" WARN "unknown, since no-mistakes is not installed" "the tool no-mistakes line's fix"
else
  gate_rc=0
  gate_status=$(bounded "${TEAM_DOCTOR_DAEMON_SECONDS:-30}" no-mistakes daemon status 2>&1 </dev/null) || gate_rc=$?
  if [[ $gate_status =~ daemon\ running\ \(pid\ ([0-9]+)\) ]]; then
    daemon_exe "${BASH_REMATCH[1]}" "$gate_checked"
  elif ((gate_rc == 124)); then
    report "gate daemon" WARN "unknown: no-mistakes daemon status did not answer within ${TEAM_DOCTOR_DAEMON_SECONDS:-30} s" "run team-doctor again"
  elif [[ $gate_status == *'not running'* ]]; then
    report "gate daemon" PASS "the gate's daemon is not running, so it runs no old no-mistakes"
  else
    report "gate daemon" WARN "unknown: no-mistakes daemon status said: $(grep -m1 . <<<"$gate_status" || echo "nothing (exit $gate_rc)")" "run team-doctor again"
  fi
fi
