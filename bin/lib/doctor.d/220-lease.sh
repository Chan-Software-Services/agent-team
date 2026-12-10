# lease         `team lease status`: passes held here, warns held elsewhere or released, fails
#               when GitHub is unreachable, no teamd answers (naming the client's reason) or
#               team lease refuses, and fails on a fenced machine ("fenced since <time> (holder
#               seen <name>, epoch <n>)"), reachable or not, also when its own status read
#               has just fenced it. A holder elsewhere whose renewal is stamped more than a
#               minute ahead of this machine's clock warns saying by how much, to check both
#               clocks.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and err, the doctor's
# shellcheck disable=SC2034 # holding, for the heartbeat check
# reads state from: 070-machine.sh

# team lease needs the machine's name, whose own line says how to write it.
rc=0
if [[ -z $machine ]]; then
  rc=no-name
elif fenced=$(fence_reason); then
  rc=fenced
else
  lease=$(TEAM_HOME=$TEAM_HOME "$bin/team" lease status --json 2>"$err" </dev/null) || rc=$?
  # A status that reads the lease lost fences the machine and still exits 0.
  if [[ $rc == 0 ]] && jq -e '.fenced != null' <<<"$lease" >/dev/null && fenced=$(fence_reason); then
    rc=fenced
  fi
fi
case $rc in
  no-name) report lease FAIL "this machine has no team name to read the lease with" "the machine line's fix, then run team-doctor again" ;;
  fenced)
    holding=no
    report lease FAIL "$fenced" "team-resume --wait here, then hand off on the machine that holds the lease once it says this machine is ready (its take clears the fence)"
    ;;
  0)
    # ahead: renewed more than a minute ahead of this machine's clock, which status reads as stale.
    read -r state holder epoch age mine ahead < <(jq -r '[.state, .holder // "-", .epoch, .age_minutes // "-", .mine,
      (.stale == true and .age_minutes < 0)] | map(tostring) | join(" ")' <<<"$lease")
    holding=no
    if [[ $state == held && $mine == true ]]; then
      holding=yes
      report lease PASS "held here, epoch $epoch"
    elif [[ $state == held && $ahead == true ]]; then
      report lease WARN "held by $holder, epoch $epoch, but $holder's clock is ahead of this machine's: its last renewal is stamped $((-age)) minutes ahead" "check both clocks, then team-resume --wait here, then hand off on $holder once it says this machine is ready"
    elif [[ $state == held ]]; then
      report lease WARN "held by $holder, epoch $epoch, renewed $((age > 0 ? age : 0)) minutes ago" "team-resume --wait here, then hand off on $holder once it says this machine is ready"
    else
      report lease WARN "released, epoch $epoch" "team lease take, with Daniel's yes"
    fi
    ;;
  75)
    if [[ $(first_error) == "GitHub is unreachable"* ]]; then
      report lease FAIL "GitHub unreachable, so the lease is unconfirmed" "check the network, then run team-doctor again"
    else
      report lease FAIL "the lease is unconfirmed: $(first_error)" "the teamd line's fix, then run team-doctor again"
    fi
    ;;
  *) report lease FAIL "$(first_error)" "fix what team lease names, then run team-doctor again" ;;
esac
