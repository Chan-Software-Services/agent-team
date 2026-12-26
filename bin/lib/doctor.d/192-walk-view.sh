# walk view     A headless host only: what walk-view check says of its Tailscale, the way Daniel's
#               devices reach the walk view. It passes when the check does, and where tailscale is
#               not installed, walks there going over SSH alone; fails on a point the check fails,
#               naming it; and warns, naming each device never tested, or with none of those each
#               that failed and was not tried since, or saying that there is none or that walk-view
#               check did not answer.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and err, the doctor's

if host_headless; then
  walk_fix='sops/machine-setup.md, "A headless host", "The walk view'\''s network"'
  if walk_said=$(bounded 60 "$(dirname "$bin")/toolkits/frontend/scripts/walk-view" check 2>"$err" </dev/null); then
    report 'walk view' PASS "Tailscale serves the walk view to your devices, and none of them answered this host when last tried"
  elif [[ $walk_said == 'Tailscale is not set up here' ]]; then
    report 'walk view' PASS "Tailscale is not set up here, so walks on this host go over SSH alone"
  elif walk_failed=$(grep -m1 '^FAILED: ' <<<"$walk_said"); then
    report 'walk view' FAIL "${walk_failed#FAILED: }" "$walk_fix"
  else
    walk_never=$(sed -n 's/^not tested: \([^:]*\): .* (last ok never)$/\1/p' <<<"$walk_said")
    walk_since=$(sed -n 's/^not tested: \([^:]*\): .*, and failed since)$/\1/p' <<<"$walk_said")
    if [[ -n $walk_never ]]; then
      report 'walk view' WARN "never tested: ${walk_never//$'\n'/, }" "$walk_fix"
    elif [[ -n $walk_since ]]; then
      report 'walk view' WARN "failed when last tried and not tried since: ${walk_since//$'\n'/, }" "$walk_fix"
    elif grep -qx 'not tested: no device of yours is on the tailnet' <<<"$walk_said"; then
      report 'walk view' WARN "no device of yours is on the tailnet" "$walk_fix"
    else
      report 'walk view' WARN "walk-view check did not answer: $(first_error)" "$walk_fix"
    fi
  fi
fi
