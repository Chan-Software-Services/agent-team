# The outbound content scanner's checks, sourced by its two fronts, bin/lib/content-scan (the
# posting scripts' scanner) and bin/hooks/reply-scan (the Discord replies' hook), and by
# team-doctor's content scan line, which reads the values files through the same readers so the two
# never disagree on a file. It is no guard itself: each front sets team_guard before it sources
# bin/lib/team.sh, so bin/lib/guard.sh's checks line, report and exit trap are the front's.
# bin/lib/content-scan's header documents the values files' schemas, the patterns and the rules
# this file holds them to.
#
#   source "$TEAM_LIB/content-scan.sh"
#
# It provides, for any caller (no guard function in them):
#   content_markers_file <project>
#                       prints the path of <project>'s real-data markers file in the team home.
#   content_values_read owner|markers <path>
#                       reads and checks a values file, setting CONTENT_STATE: ok (the entries in
#                       CONTENT_IDS, CONTENT_KINDS and CONTENT_VALUES, each value normalised, in
#                       file order), missing (nothing at <path>), invalid (CONTENT_PROBLEM says
#                       what is wrong, as "<what>" or "<what>, entry <n> <id>", never a value) or
#                       failed (a command it ran failed, with CONTENT_STATUS); returns 0 for ok
#                       alone. An empty list is ok, an explicit choice; a missing file is never
#                       read as empty.
# and, for a front, which has set team_guard and calls guard_check input before:
#   content_scan <file> the checks on the text whose bytes are <file>: it normalises the text,
#                       under the front's input check, then runs secrets, owner and real-data, each
#                       started with guard_check, and refuses (exit 2) at the first match, with
#                       guard_at naming the pattern, entry or project, or could not decide when a
#                       file or the team home cannot be read, and returns 0 when every check
#                       passes. A session whose AGENT_TEAM_ROLE is assistant, and the
#                       team-assistant surface (content_denial's <what>), pass after secrets.
#   content_block <reason> [<row>], content_undecided <reason>
#                       print "Blocked: <reason>" and exit 2, refused at the current check (or at
#                       its <row>), or could not decide there.
#   content_denial <what> <task>
#                       sets the front's exit action, which, on any exit but 0, appends one denied
#                       event (role, what <what>, why the guard's outcome as its checks line words
#                       it) to the ledger when <task> is a task the ledger shows open, then runs
#                       bin/lib/guard.sh's guard_exit. An append that fails prints one line,
#                       "<guard>: the refusal is not in the ledger (<why>)", before the checks line,
#                       and changes no decision; no task, no team home or a task not open logs
#                       nothing.
#
# The text's normalisation: the Unicode format and invisible characters (U+00AD, U+200B to
# U+200F, U+202A to U+202E, U+2060 to U+2064, U+FEFF) are removed by their UTF-8 bytes before any
# check. For the owner's details and the markers only, ASCII letters are then folded to lower case
# and each run of whitespace, line breaks included, becomes one space, in the text and in each
# value alike; the secrets check reads the text with its case and line breaks kept. Every match
# runs under LC_ALL=C, so a non-ASCII letter is matched byte for byte, and its bytes are no word
# characters.
# shellcheck shell=bash
# shellcheck disable=SC2154 # team_guard is the front's, set before it sources bin/lib/team.sh

# The owner's details file, and its path as every message shows it.
CONTENT_OWNER_FILE=$HOME/.config/agent-team/owner-details.json
# shellcheck disable=SC2088 # shown to the reader, never expanded
CONTENT_OWNER_SHOWN='~/.config/agent-team/owner-details.json'
CONTENT_PATTERNS=$TEAM_LIB/content-patterns.json
CONTENT_STATE='' CONTENT_PROBLEM='' CONTENT_STATUS=0 CONTENT_IDS=() CONTENT_KINDS=() CONTENT_VALUES=()

content_markers_file() {
  printf '%s\n' "$TEAM_HOME/projects/$1/real-data-markers.json"
}

# A values file's checks and its entries, in one jq run on the file's raw text: a first line ok or
# invalid, then, for ok, three lines per entry (its id, kind and normalised value, which
# content_values_read keeps as its digits alone for a digits value), and for invalid one line saying
# what is wrong. A value is normalised as the text is: the invisible characters dropped by code
# point, ASCII letters folded, each run of ASCII whitespace one space, and the ends trimmed.
# shellcheck disable=SC2016 # jq's own variables
CONTENT_VALUES_JQ='
  def norm: explode
    | map(select(. != 173 and (. < 8203 or . > 8207) and (. < 8234 or . > 8238)
        and (. < 8288 or . > 8292) and . != 65279)
      | if . == 9 or . == 10 or . == 11 or . == 12 or . == 13 then 32 else . end)
    | implode | ascii_downcase | gsub(" +"; " ") | ltrimstr(" ") | rtrimstr(" ");
  def entry_problem($ids):
    if type != "object" then "it is not an object"
    elif (keys - ["id", "kind", "value"]) != [] then "it has keys other than id, kind and value"
    elif (.id | type) != "string" or (.id | test("^[a-z0-9-]{1,40}$") | not)
      then "its id is not 1 to 40 lower-case letters, digits and dashes"
    elif .id as $id | any($ids[]; . == $id) then "its id is repeated"
    elif .kind != "text" and .kind != "digits" then "its kind is not text or digits"
    elif (.value | type) != "string" then "its value is not a string"
    elif .kind == "text" and (.value | norm | length) < 4 then "its text value is under 4 characters"
    elif .kind == "digits" and (.value | norm | test("^[0-9 +().-]*$") | not)
      then "its digits value holds a character other than digits, spaces and +().-"
    elif .kind == "digits" and (.value | gsub("[^0-9]"; "") | length) < 6
      then "its digits value has fewer than 6 digits"
    else empty end;
  (try fromjson catch null) as $doc
  | if ($doc | type) != "object" then "invalid", "it is not a JSON object"
    elif ($doc | keys) != (["schema", $list] | sort) then "invalid", "its keys are not exactly schema and \($list)"
    elif $doc.schema != $schema then "invalid", "its schema is not \($schema)"
    elif ($doc[$list] | type) != "array" then "invalid", "its \($list) is not a list"
    else
      (reduce range($doc[$list] | length) as $n ({ids: [], problem: null};
        if .problem != null then .
        else .ids as $ids | ($doc[$list][$n]) as $e
          | ([$e | entry_problem($ids)] | first) as $why
          | if $why == null then .ids += [$e.id]
            else .problem = "\($why), entry \($n + 1)"
              + (if ($e | type) == "object" and ($e.id | type) == "string"
                  and ($e.id | test("^[a-z0-9-]{1,40}$")) then " \($e.id)" else "" end) end end)) as $read
      | if $read.problem != null then "invalid", $read.problem
        else "ok", ($doc[$list][] | .id, .kind, (.value | norm)) end end'

content_values_read() {
  local kind=$1 path=$2 list schema out status=0 lines=() i
  CONTENT_STATE='' CONTENT_PROBLEM='' CONTENT_STATUS=0 CONTENT_IDS=() CONTENT_KINDS=() CONTENT_VALUES=()
  case $kind in
    owner) list=details schema=team-owner-details/1 ;;
    markers) list=markers schema=team-real-data-markers/1 ;;
  esac
  if [[ ! -e $path && ! -L $path ]]; then
    CONTENT_STATE=missing
    return 1
  fi
  if [[ ! -f $path || ! -r $path ]]; then
    CONTENT_STATE=invalid CONTENT_PROBLEM="it is not a readable file"
    return 1
  fi
  out=$(jq -Rsr --arg list "$list" --arg schema "$schema" "$CONTENT_VALUES_JQ" "$path") || status=$?
  if ((status)); then
    CONTENT_STATE=failed CONTENT_STATUS=$status
    return 1
  fi
  mapfile -t lines <<<"$out"
  if [[ ${lines[0]} == invalid ]]; then
    CONTENT_STATE=invalid CONTENT_PROBLEM=${lines[1]}
    return 1
  fi
  for ((i = 1; i + 2 < ${#lines[@]}; i += 3)); do
    CONTENT_IDS+=("${lines[i]}") CONTENT_KINDS+=("${lines[i + 1]}")
    if [[ ${lines[i + 1]} == digits ]]; then
      CONTENT_VALUES+=("${lines[i + 2]//[!0-9]/}")
    else
      CONTENT_VALUES+=("${lines[i + 2]}")
    fi
  done
  CONTENT_STATE=ok
}

content_block() {
  if [[ -n ${2:-} ]]; then guard_at "$2"; fi
  echo "Blocked: $1" >&2
  exit 2
}

content_undecided() {
  guard_undecided
  content_block "$1"
}

# The text normalised for the secrets check into <norm>, and folded for the values into <folded>
# with its digit runs, the separators dropped, one per line into <runs>:
# content_normalise <raw> <norm> <folded> <runs>
content_normalise() {
  local status=0
  LC_ALL=C sed -e 's/\xc2\xad//g; s/\xe2\x80[\x8b-\x8f\xaa-\xae]//g; s/\xe2\x81[\xa0-\xa4]//g; s/\xef\xbb\xbf//g' \
    -- "$1" >"$2" || guard_failed $?
  LC_ALL=C tr 'A-Z\t\n\v\f\r' 'a-z     ' <"$2" | LC_ALL=C tr -s ' ' >"$3" || guard_failed $?
  # A digit run: digits joined by at most two of space . ( ) + - between each pair.
  LC_ALL=C grep -aoE -e '[0-9]([ .()+-]{0,2}[0-9])*' -- "$3" >"$4" || status=$?
  ((status <= 1)) || guard_failed "$status"
  LC_ALL=C sed -i -e 's/[ .()+-]//g' -- "$4" || guard_failed $?
}

# The first entry of CONTENT_IDS, in order, whose value occurs in the folded text <folded> (a text
# value as a whole word, a digits value in one of the digit runs <runs>), in CONTENT_MATCH; returns
# 1 when none does: content_match <folded> <runs>
content_match() {
  local i status
  CONTENT_MATCH=''
  for i in "${!CONTENT_IDS[@]}"; do
    status=0
    # The value goes to grep through a pipe, never its command line.
    if [[ ${CONTENT_KINDS[i]} == text ]]; then
      LC_ALL=C grep -aqFw -f <(printf '%s\n' "${CONTENT_VALUES[i]}") -- "$1" || status=$?
    else
      LC_ALL=C grep -aqF -f <(printf '%s\n' "${CONTENT_VALUES[i]}") -- "$2" || status=$?
    fi
    ((status <= 1)) || guard_failed "$status"
    if ((status == 0)); then
      CONTENT_MATCH=${CONTENT_IDS[i]}
      return 0
    fi
  done
  return 1
}

# The secrets check: each pattern of content-patterns.json, in file order, against <norm>.
content_secrets() {
  local out status=0 lines=() i
  # shellcheck disable=SC2016 # jq's own variables
  out=$(jq -Rsr 'def entry: type == "object" and keys == ["about", "id", "pattern"]
        and (.id | type) == "string" and (.id | test("^[a-z0-9-]+$"))
        and (.about | type) == "string" and (.about | test("^[^\n]+$"))
        and (.pattern | type) == "string" and (.pattern | test("^[^\n]+$"));
      (try fromjson catch null) as $doc
      | if ($doc | type) == "object" and ($doc.patterns | type) == "array" and $doc.patterns != [] then
          (first($doc.patterns | to_entries[] | select(.value | entry | not) | .key) // null) as $bad
          | if $bad != null then "invalid", "entry \($bad + 1) is not {id, about, pattern} with a valid id"
            else "ok", ($doc.patterns[] | .id, .about, .pattern) end
        else "invalid", "it is not a JSON object with a list of patterns" end' "$CONTENT_PATTERNS") || status=$?
  ((status == 0)) || guard_failed "$status"
  mapfile -t lines <<<"$out"
  [[ ${lines[0]} == ok ]] ||
    content_undecided "the content scan cannot run: $CONTENT_PATTERNS is not a valid patterns file (${lines[1]}), and every post is refused until it is; report it as BLOCKED."
  for ((i = 1; i + 2 < ${#lines[@]}; i += 3)); do
    status=0
    LC_ALL=C grep -aqE -e "${lines[i + 2]}" -- "$1" || status=$?
    ((status <= 1)) || guard_failed "$status"
    ((status == 1)) ||
      content_block "the post holds what looks like a secret (${lines[i]}: ${lines[i + 1]}); take it out, never post a secret, and post again." "${lines[i]}"
  done
}

# Refuse as the values file <path> of <kind> (owner or markers) needs, unless it read ok:
# content_values_refuse <kind> <path> <missing message>
content_values_refuse() {
  case $CONTENT_STATE in
    ok) return 0 ;;
    failed) guard_failed "$CONTENT_STATUS" ;;
    missing) content_undecided "$3" ;;
  esac
  local what="owner's details" shown=$2
  if [[ $1 == markers ]]; then what="real-data markers"; else shown=$CONTENT_OWNER_SHOWN; fi
  content_undecided "the content scan cannot run: $shown is not a valid $what file ($CONTENT_PROBLEM); fix it as content-scan --help describes."
}

content_scan() {
  local norm folded runs projects project file status=0
  norm=$(team_mktemp) folded=$(team_mktemp) runs=$(team_mktemp)
  content_normalise "$1" "$norm" "$folded" "$runs"

  guard_check secrets
  content_secrets "$norm"
  [[ ${AGENT_TEAM_ROLE:-} != assistant && ${CONTENT_WHAT:-} != team-assistant ]] || return 0

  guard_check owner
  content_values_read owner "$CONTENT_OWNER_FILE" ||
    content_values_refuse owner "$CONTENT_OWNER_FILE" "the content scan cannot run: $CONTENT_OWNER_SHOWN is missing, and every post is refused until it is there. Write it as content-scan --help describes (an empty details list is a valid choice), or restore it with team-secrets restore; team-doctor's content scan line checks it."
  ! content_match "$folded" "$runs" ||
    content_block "the post holds one of the owner's details ($CONTENT_MATCH of $CONTENT_OWNER_SHOWN); take it out and post again." "$CONTENT_MATCH"

  guard_check real-data
  [[ -z $TEAM_HOME_PROBLEM && -d $TEAM_HOME ]] ||
    content_undecided "the content scan cannot run: ${TEAM_HOME_PROBLEM:-the team home $TEAM_HOME is not a directory}; every post is refused until the team home is there, since each project's real-data markers live in it."
  projects=$(team_project --list) || status=$?
  ((status == 0)) || guard_failed "$status"
  while IFS= read -r project; do
    [[ -n $project ]] || continue
    file=$(content_markers_file "$project")
    content_values_read markers "$file" ||
      content_values_refuse markers "$file" "the content scan cannot run: project $project has no $file, and every post is refused until each registered project has one. Write it as content-scan --help describes (an empty markers list for a project with no real data); team-doctor's content scan line checks it."
    ! content_match "$folded" "$runs" ||
      content_block "the post holds a real-data marker of project $project ($CONTENT_MATCH); refer to the record by an id or a count instead, and post again." "$project"
  done <<<"$projects"
}

content_denial() {
  CONTENT_WHAT=$1 CONTENT_TASK=$2
  team_exit_trap 'content_exit $?'
}

# The front's exit action: the denied event of a refusal, then the guard's own: content_exit
# <status>
content_exit() {
  local status=$1 why events state event error
  if ((status != 0)) && [[ $CONTENT_TASK =~ ^T[1-9][0-9]*$ && -z $TEAM_HOME_PROBLEM && -d $TEAM_HOME ]]; then
    why=$(guard_outcome "$status")
    if ! error=$( (
      events=$(task_event_array "$CONTENT_TASK") && state=$(task_status "$events") ||
        die "cannot read $CONTENT_TASK's state from the ledger"
      [[ $state == open ]] || exit 0
      event=$(jq -cn --arg task "$CONTENT_TASK" --arg role "${AGENT_TEAM_ROLE:-owner}" --arg what "$CONTENT_WHAT" \
        --arg why "$why" '{ts: (now | todate), task: $task, event: "denied", role: $role, what: $what, why: $why}') ||
        die "cannot build the event"
      ledger_append "$event" 1
    ) 2>&1 >/dev/null); then
      error=$(grep -m1 . <<<"$error" || echo "no reason given")
      echo "$team_guard: the refusal is not in the ledger (${error#"$team_guard: "})" >&2 || true
    fi
  fi
  guard_exit "$status"
}
