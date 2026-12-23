# gate uv       The PATH the gate's daemon started with (the last "daemon environment ready" line
#               of ~/.no-mistakes/logs/daemon.log), which a project's gate step runs under, as
#               Conventioner's lint runs ruff with uv, finds the very uv the tool uv line checked
#               (command -v on the library's PATH; the same file, -ef). None fails and another
#               warns, each with Daniel putting the checked uv's directory on their login shell's
#               PATH and no-mistakes daemon restart (never --force) once no gate runs, a command
#               that starts with "Daniel", so the tools stage, which restarts a running daemon
#               itself while this line fails, runs it as no command of its own. A daemon that
#               no-mistakes daemon status does not say runs, whose log is an old start's, or
#               that logged no start warns, as does uv not installed.
# shellcheck shell=bash
# shellcheck disable=SC2154 # installed and gate_restart, the doctor's, what gate_daemon sets, and
# gate_status, the gate daemon line's.
# reads state from: 030-tools.sh 172-gate-daemon.sh

gate_checked=$(command -v uv 2>/dev/null) || gate_checked=''
if [[ -z ${installed[uv]:-} || -z $gate_checked ]]; then
  report "gate uv" WARN "unknown, since uv is not installed" "the tool uv line's fix"
else
  gate_daemon
  gate_found=$( (PATH=$gate_daemon_path; type -P uv) 2>/dev/null || true)
  if [[ ! $gate_status =~ daemon\ running\ \(pid\ [0-9]+\) ]]; then
    report "gate uv" WARN "no-mistakes daemon status does not say the gate's daemon runs, so the PATH its gate steps will run under is unknown" "$gate_restart"
  elif ((!gate_daemon_ok)); then
    report "gate uv" WARN "the gate's daemon has logged no start (no \"daemon environment ready\" line in ~/.no-mistakes/logs/daemon.log), so whether its PATH finds uv is unknown" "$gate_restart"
  elif [[ -z $gate_found ]]; then
    report "gate uv" FAIL "the gate's daemon started with a PATH that finds no uv, so a gate step that runs it, such as Conventioner's lint with ruff, fails" \
      "Daniel puts $(tilde "${gate_checked%/*}") on the PATH their login shell sets, then $gate_restart"
  elif [[ ! $gate_found -ef $gate_checked ]]; then
    report "gate uv" WARN "the gate's daemon started with a PATH that finds $(tilde "$gate_found"), not the uv the tool uv line checked, $(tilde "$gate_checked"), so a gate step runs another one" \
      "Daniel puts $(tilde "${gate_checked%/*}") before $(tilde "${gate_found%/*}") on the PATH their login shell sets, then $gate_restart"
  else
    report "gate uv" PASS "the PATH the gate's daemon started with finds the uv the tool uv line checked, $(tilde "$gate_checked")"
  fi
fi
