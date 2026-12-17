# zone          Daniel's zone and this machine's, as `team zone --json` reads Daniel's (zone.json,
#               else assistant/digest.json, else UTC; sops/zone.md) and zone.json's machines name
#               this machine's intended one. This machine's zone is timedatectl's Timezone on
#               Linux, the target of /etc/localtime after its zoneinfo/ part on macOS; unreadable,
#               it warns naming what failed. Fails when `team zone` refuses (a zone.json or a
#               digest zone that breaks a rule, or a team with no zone command), naming its line.
#               Warns when Daniel's zone is still read from assistant/digest.json (fix
#               `team zone set <that zone>`) or is not set at all, so every time shows UTC (fix
#               `team zone set <Daniel's zone>`), either way the one fix, since a `--machine` set
#               refuses until zone.json exists; when zone.json names no zone for this machine (fix
#               `team zone set <its zone> --machine <name>`); and when this machine's zone differs
#               from the intended one, naming both (fix `sudo timedatectl set-timezone <zone>` on
#               Linux, `sudo systemsetup -settimezone <zone>` on macOS). It changes nothing.
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, machine and err, the doctor's
# reads state from: 010-os.sh 070-machine.sh

# This machine's zone: zone_of_machine sets zone_machine, or zone_unread to what failed.
zone_of_machine() {
  local target
  zone_machine='' zone_unread=''
  if [[ $os == macos ]]; then
    local link=${TEAM_SYSTEM_ROOT:-}/etc/localtime
    if [[ ! -e $link && ! -L $link ]]; then
      zone_unread="/etc/localtime is missing"
    elif [[ ! -L $link ]]; then
      zone_unread="/etc/localtime is no link"
    else
      target=$(readlink "$link")
      if [[ $target != *zoneinfo/?* ]]; then
        zone_unread="/etc/localtime links to $target, not into a zoneinfo/ directory"
      else
        zone_machine=${target#*zoneinfo/}
      fi
    fi
  elif ! zone_machine=$(bounded 10 timedatectl show -p Timezone --value 2>"$err" </dev/null); then
    zone_unread=$(grep . "$err" | tail -n 1 || true)
    zone_unread=${zone_unread:-timedatectl failed and said nothing}
  elif [[ -z $zone_machine ]]; then
    zone_unread="timedatectl printed no zone"
  fi
  [[ -z $zone_unread ]] || zone_machine=''
}

if [[ $os == arch || $os == macos ]]; then
  zone_fix_unread="check that timedatectl show -p Timezone answers, then run team-doctor again"
  [[ $os != macos ]] || zone_fix_unread="check that /etc/localtime is a link into a zoneinfo/ directory, then run team-doctor again"
  if ! zone_cli=$(team_cli_path 2>"$err") ||
    ! zone_json=$(TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB bounded 10 "$zone_cli" zone --json 2>>"$err" </dev/null); then
    zone_line=$(first_error)
    [[ $zone_line == "team zone: "* ]] || zone_line="team zone: $zone_line"
    report zone FAIL "$zone_line" "fix what team zone names (sops/zone.md), then run team-doctor again"
  else
    zone_daniel=$(jq -r '.zone' <<<"$zone_json")
    zone_source=$(jq -r '.source' <<<"$zone_json")
    zone_of_machine
    if [[ $zone_source == default ]]; then
      report zone WARN "Daniel's zone is not set, so every time shows UTC" "team zone set <Daniel's zone>"
    elif [[ $zone_source == assistant/digest.json ]]; then
      report zone WARN "Daniel's zone is still read from assistant/digest.json ($zone_daniel), not zone.json" \
        "team zone set $zone_daniel"
    elif [[ -n $zone_unread ]]; then
      report zone WARN "cannot read this machine's zone: $zone_unread" "$zone_fix_unread"
    elif [[ -z $machine ]]; then
      report zone WARN "this machine has no team name, so the zone zone.json intends for it cannot be read" \
        "give it one as the machine line says, then run team-doctor again"
    elif ! zone_intended=$(jq -er --arg machine "$machine" '.machines[$machine] // empty' <<<"$zone_json"); then
      report zone WARN "zone.json names no zone for this machine ($machine), whose zone is $zone_machine" \
        "team zone set $zone_machine --machine $machine"
    elif [[ $zone_machine != "$zone_intended" ]]; then
      zone_fix="sudo timedatectl set-timezone $zone_intended"
      [[ $os != macos ]] || zone_fix="sudo systemsetup -settimezone $zone_intended"
      report zone WARN "this machine's zone is $zone_machine, but zone.json intends $zone_intended for $machine" "$zone_fix"
    else
      report zone PASS "this machine's zone is $zone_machine, as intended; Daniel's zone is $zone_daniel"
    fi
  fi
fi
