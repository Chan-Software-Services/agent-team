# content scan owner's details
#               The outbound content scanner's values files, read by bin/lib/content-scan.sh's
#               own reader, so this line and the scanner never disagree on a file, and no value
#               is printed: the owner's details, ~/.config/agent-team/owner-details.json, passes
#               with its count of details ("no details, by choice" for an empty list) and fails
#               when it is missing or invalid, naming the reason the scanner gives and the fix,
#               written as bin/lib/content-scan --help describes; when the team home's
#               machine/secrets.json lists it as owner-details (the secrets line's reading),
#               the fix also offers team-secrets restore, the owner's, in their own terminal.
#               While the file fails, every post and every coordinator reply is refused, but for the
#               heartbeat's and the uptime rounds' posts, which go out withheld, and an assistant
#               session's, whose scan stops after secrets.
#   content scan <project>
#               For each project team project --list names, in its order, its real-data markers,
#               projects/<project>/real-data-markers.json in the team home, passes with its
#               count of markers ("no markers, by choice" for an empty list) and fails when it is
#               missing or invalid, as the owner's line does; a registry team project refuses is
#               one line, content scan markers, failing with its reason.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's, and secrets and secrets_read, from the secrets
# check
#
# reads state from: 160-secrets.sh

# shellcheck source=bin/lib/content-scan.sh
source "$TEAM_LIB/content-scan.sh"
content_help="$(tilde "$TEAM_LIB")/content-scan --help"

# The line <check> of the values file <path> of <kind> (owner or markers), shown as <shown>,
# whose entries are <noun>s: when it is missing, the reason <missing>, as the scanner words it,
# and the fix of writing it with the words <empty> on an empty list and <then> after; and, when
# not empty, <restore> as another way to put it in place:
# content_scan_line <check> <kind> <path> <shown> <noun> <missing> <empty> <then> <restore>
content_scan_line() {
  local check=$1 kind=$2 path=$3 shown=$4 noun=$5 missing=$6 empty=$7 then=$8 restore=$9 what="real-data markers" count
  [[ $kind == markers ]] || what="owner's details"
  content_values_read "$kind" "$path" || true
  case $CONTENT_STATE in
    ok)
      count=${#CONTENT_IDS[@]}
      if ((count == 0)); then
        report "$check" PASS "no ${noun}s, by choice"
      else
        report "$check" PASS "$count $noun$( ((count == 1)) || echo s)"
      fi
      ;;
    missing)
      report "$check" FAIL "$missing" "write $shown as $content_help describes ($empty)$then${restore:+, or $restore}"
      ;;
    invalid)
      report "$check" FAIL "$shown is not a valid $what file ($CONTENT_PROBLEM), and every post is refused until it is" \
        "fix $shown as $content_help describes${restore:+, or move it aside and $restore}"
      ;;
    *)
      report "$check" FAIL "jq failed with exit $CONTENT_STATUS reading $shown, and every post is refused until it reads" \
        "the tool jq line's fix, then run team-doctor again"
      ;;
  esac
}

# The owner's details, with team-secrets restore as another way when the manifest lists them.
content_restore=''
if ((secrets_read)) && jq -e 'any(.[]; .id == "owner-details")' <<<"$secrets" >/dev/null; then
  content_restore="the owner runs team-secrets restore in their own terminal"
fi
content_scan_line "content scan owner's details" owner "$CONTENT_OWNER_FILE" "$CONTENT_OWNER_SHOWN" detail \
  "$CONTENT_OWNER_SHOWN is missing, and every post is refused until it is there" \
  "an empty details list is a valid choice" ", then chmod 600 $CONTENT_OWNER_SHOWN" "$content_restore"

# Each registered project's real-data markers.
if project_registry --list 2>"$err"; then
  while IFS= read -r project; do
    [[ -n $project ]] || continue
    content_file=$(content_markers_file "$project") content_shown=$(tilde "$(content_markers_file "$project")")
    content_scan_line "content scan $project" markers "$content_file" "$content_shown" marker \
      "project $project has no $content_shown, and every post is refused until each registered project has one" \
      "an empty markers list for a project with no real data" " and commit it with the records" ''
  done <<<"$registry_reply"
else
  report "content scan markers" FAIL "$(first_error), so no project's real-data markers can be read and every post is refused" \
    "the projects line's fix"
fi
