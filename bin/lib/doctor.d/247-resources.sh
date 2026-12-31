# resources     `team-capacity check --json`: whether this machine can hold the team's work in its
#               slice at its level, the level's words first ("manual, minor (30%): 9.2 GiB and 3.6
#               cores for the team; 6.1 GiB reserved; load 0.4 per core"). On any OS it warns when
#               the load average cannot be read, fix team-capacity load says why, fails when the
#               cores cannot be counted, and never warns on full cores, which are the team at work.
#               On Linux it fails when systemctl --user
#               does not answer or the user manager's cgroup does not delegate the cpu and memory
#               controllers, since the level's limits need the slice; it warns when
#               agent-team.slice is not installed, a gate daemon unit lacks its drop-in, a running
#               gate daemon is outside the slice, a live team session runs outside its task's
#               slice, the slice of the coordinator, the assistant and teamd is not set up or not
#               in effect (team-capacity --help, under check, lists each case), or the limits
#               applied are not the recorded level's or the slice's CPU quota not theirs, each
#               naming its fix (such as team-capacity install, Daniel's yes, team-capacity
#               place, team-level apply, a restart of teamd or of a session, a reload of the
#               user manager, or the root step in sops/resources.md); else passes, naming
#               the live team sessions in it ("systemd backend: agent-team.slice holds the
#               team, 2 live team sessions in it"). On macOS
#               passes with "macOS backend, admission and stow only: no
#               cgroups, so no hard CPU or memory limit holds the team's sessions, heavy runs or
#               gate; the team's containers' CPU is held with docker update, and their memory
#               within Docker Desktop's VM". On any OS, fails on a malformed capacity.json or
#               level.jsonl line, naming it, or on a check that prints no JSON verdict, warns on
#               what the task slots left (~/.config/agent-team/slots.json,
#               ~/.local/state/agent-team/slots/ and ~/.local/state/agent-team/slots.lock), no
#               longer read since levels replaced them, warns while capacity.json sets no
#               base_cores, and on the full_share, reserve_cores and reserve_gib it still sets that
#               the machine's own figures replace, and warns while this machine holds the lease
#               (on the lease line's answer) and has no reading of the machine's load of the last 15
#               minutes, which its heartbeat's capacity step takes.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and err, the doctor's; os, holding and heartbeat, from the os,
# lease and heartbeat checks
#
# reads state from: 010-os.sh 220-lease.sh 240-heartbeat.sh

# On a supported OS.
if [[ -n $os ]]; then
  rc=0 resources_args=(--json --heartbeat "${heartbeat:-enabled}")
  [[ ${holding:-} != yes ]] || resources_args+=(--holding)
  resources=$(TEAM_HOME=$TEAM_HOME "$bin/team-capacity" check "${resources_args[@]}" 2>"$err" </dev/null) || rc=$?
  if ((rc)); then
    report resources FAIL "team-capacity failed: $(first_error)" "fix what team-capacity names, then run team-doctor again"
  else
    verdict='' reason='' fix=''
    json_vars verdict='.verdict | tostring' reason='.reason | tostring' fix='.fix | tostring' <<<"$resources" 2>/dev/null ||
      verdict=FAIL reason='team-capacity check printed no JSON verdict' \
        fix='run team-capacity check --json and fix what it names, then run team-doctor again'
    report resources "$verdict" "$reason" "$fix"
  fi
fi
