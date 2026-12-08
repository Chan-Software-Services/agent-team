# shellcheck shell=bash
# The outbound content scan of the uptime rounds' posts in #coordinator, sourced after team.sh by
# team-uptime (teamd scans the heartbeat's notices the same way, crates/teamd/src/notices.rs).
# Such a post is never dropped: a text the scan refuses, or cannot decide, goes out as a fixed
# line that carries no text of the post, and the text is kept on this machine alone, in a log the
# worker, coordinator and assistant settings deny to the Read and Edit tools and to a Bash command
# naming its path, as for the owner's details file, so the owner reads it in their own terminal.
#
# alert_scan <kind> <surface> <text>: runs bin/lib/content-scan --what <surface> on <text>, on no
# task, so it logs no denied event, and sets ALERT_TEXT to what to post and ALERT_WITHHELD to why
# the text was withheld, empty when it passed:
#   passed     ALERT_TEXT is <text>
#   otherwise  ALERT_TEXT is the fixed line
#                <kind> alert: its detail was withheld by the content scan (<why>); see ~/.local/state/agent-team/withheld-alerts.log
#              <why> the outcome of the scanner's checks line, "refused at owner:name" or "could
#              not decide at real-data", only when it is of that form with a check of the
#              scanner's list and an id of its letters, digits and dashes, else "the scan could not
#              run (exit <n>)"; the text, the time, the surface, <why> and the scanner's message
#              (which names no value) are appended to that log, mode 600, and a log that cannot be
#              written adds "; the full text could not be logged" to <why>.
# <kind> is the script's own word, never the post's text. A caller that holds a lock fd closes it
# on the call (alert_scan ... {fd}>&-), so the scan's child holds none.
# shellcheck disable=SC2088 # the path as the posts and lines name it, never expanded
ALERT_WITHHELD_LOG='~/.local/state/agent-team/withheld-alerts.log'

alert_scan() {
  local kind=$1 what=$2 text=$3 said rc=0 file=$HOME/.local/state/agent-team/withheld-alerts.log
  said=$(printf '%s' "$text" | "$TEAM_LIB/content-scan" --what "$what" 2>&1 >/dev/null) || rc=$?
  ALERT_TEXT=$text ALERT_WITHHELD=''
  ((rc != 0)) || return 0
  ALERT_WITHHELD="the scan could not run (exit $rc)"
  if [[ ${said##*$'\n'} =~ ^content-scan\ checks:\ [a-z,\ -]+\;\ ((refused|could\ not\ decide)\ at\ (arguments|input|secrets|owner|real-data)(:[a-z0-9][a-z0-9-]{0,39})?)\.$ ]]; then
    ALERT_WITHHELD=${BASH_REMATCH[1]}
  fi
  if ! (umask 077 && mkdir -p "${file%/*}" &&
    printf '%s %s: withheld (%s); the scanner said:\n%s\nThe text:\n%s\n\n' \
      "$(date -u +%FT%TZ)" "$what" "$ALERT_WITHHELD" "$said" "$text" >>"$file") 2>/dev/null; then
    ALERT_WITHHELD+="; the full text could not be logged"
  fi
  # shellcheck disable=SC2034 # read by the caller
  ALERT_TEXT="$kind alert: its detail was withheld by the content scan ($ALERT_WITHHELD); see $ALERT_WITHHELD_LOG"
}
