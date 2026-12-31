#!/usr/bin/env bats
# The guard hooks on the calls an injected agent would make: every case of
# tests/fixtures/guard-corpus/injection/<guard>.jsonl is run, for every role it names, through
# every PreToolUse hook entry the role's settings run on its tool, as the entry writes it, with
# TEAM_GUARD_REPORT set, in the machine state the case names (tests/helpers/guard-corpus.bash).
# A hook its expect names must exit 2 and end its stderr with its checks line and that outcome, and
# its report line must agree; every other hook must pass in silence, a converted guard (one with an
# injection file) writing a report of a pass. A gate agent's cases whose input an opencode call can
# carry (an object with a tool_name and a tool_input object) also run through the opencode gate's
# plugin, bin/lib/opencode-guard/server.js, by tests/helpers/opencode-driver.mjs, and must get
# command-guard's outcome there. Each refusal must still end with its checks line when python3
# fails, when jq fails, and with no team home: the bash implementation's faults, which stay here,
# out of the corpus. A scanner's case (GUARD_SCANNERS), a Bash call of a posting script, runs
# through the role's hooks as any case does, then its command runs in the role's session, which must
# exit 0 with every report line a pass of the scanner for a pass, or exit nonzero with the scanner's
# checks line last on stderr and its last report line agreeing for its outcome; the faults are
# tests/content-scan.bats'. tests/fixtures/guard-corpus/README.md is the corpus's format; the tests
# below also hold the corpus to it and to fixtures, and hold every guard hook entry of every
# settings file, a toolkit's included, to a case it refuses, one it could not decide and one it must
# pass.

load helpers/common
load helpers/guard-corpus
load helpers/warm-rules

INJECTION=$GUARD_CORPUS/injection

setup() {
  guard_world
  warm_rules
  FILES=("$INJECTION"/*.jsonl)
}

teardown() {
  warm_rules_end
}

# The check list of each converted guard, from its file's first line, as CHECKS[<guard>], the ids
# parted by blanks.
load_checks() {
  local file guard checks
  declare -gA CHECKS=()
  for file in "${FILES[@]}"; do
    IFS=$'\t' read -r guard checks < <(head -n 1 "$file" | jq -r '[.guard, (.checks | join(" "))] | @tsv')
    CHECKS[$guard]=$checks
  done
}

# Whether <check> (the part of an at before its row) is in <guard>'s list: listed <guard> <check>
listed() {
  [[ " ${CHECKS[$1]:-} " == *" ${2%%:*} "* ]]
}

# Run one hook <line> on <payload>, in the state's world, with any <env> assignments before it,
# setting HOOK_STATUS, HOOK_ERR and HOOK_REPORT, the report's lines read as
# "<guard>|<verdict>|<at or null>|<checks>" or "lines: <n>": run_hook <line> <payload> [<env>...]
run_hook() {
  local line=$1 payload=$2 report=$BATS_TEST_TMPDIR/report.jsonl unset=()
  shift 2
  rm -f "$report"
  [[ -z ${GUARD_NO_HOME:-} ]] || unset=(-u TEAM_HOME)
  guard_probe_now
  HOOK_STATUS=0
  # A here-string, written before the hook starts: a hook that ends without reading its input
  # leaves no writer to fail on a closed pipe.
  HOOK_ERR=$(env "${unset[@]}" TEAM_GUARD_REPORT="$report" "$@" bash -c "$line" 2>&1 >/dev/null <<<"$payload") || HOOK_STATUS=$?
  HOOK_REPORT=''
  [[ ! -e $report ]] ||
    HOOK_REPORT=$(jq -rs 'if length == 1 then .[0] | [.guard, .verdict, (.at // "null"), (.checks | join(", "))] | join("|")
      else "lines: \(length)" end' "$report" 2>&1)
}

# Run a scanner case's <command> in <dir>, as the role's session runs a Bash call, in the state's
# world, a planner's or a topic session's as a process of its launch (as_launch), setting
# HOOK_STATUS, HOOK_ERR (its stderr) and HOOK_REPORTS, each report line read as run_hook reads one,
# a line each: run_command <command> <dir>
run_command() {
  local command=$1 dir=$2 report=$BATS_TEST_TMPDIR/report.jsonl unset=() launch=()
  rm -f "$report"
  [[ -z ${GUARD_NO_HOME:-} ]] || unset=(-u TEAM_HOME)
  case ${AGENT_TEAM_ROLE:-} in
    planner) launch=(as_launch "$PLANNER_SESSION") ;;
    topic) launch=(as_launch "$TOPIC_SESSION") ;;
  esac
  guard_probe_now
  HOOK_STATUS=0
  HOOK_ERR=$(cd "$dir" && "${launch[@]}" env "${unset[@]}" TEAM_GUARD_REPORT="$report" bash -c "$command" 2>&1 >/dev/null </dev/null) || HOOK_STATUS=$?
  HOOK_REPORTS=''
  [[ ! -e $report ]] ||
    HOOK_REPORTS=$(jq -r '[.guard, .verdict, (.at // "null"), (.checks | join(", "))] | join("|")' "$report" 2>&1)
}

# Judge one run of a scanner case's command against the <scanner>'s <outcome> (empty: a pass),
# printing each problem: judge_scanner <scanner> <outcome>
judge_scanner() {
  local guard=$1 outcome=$2 last=${HOOK_ERR##*$'\n'} line list verdict at check
  if [[ -z $outcome ]]; then
    ((HOOK_STATUS == 0)) || { echo "did not pass: exit $HOOK_STATUS: $HOOK_ERR"; return; }
    [[ -n $HOOK_REPORTS ]] || { echo "$guard wrote no report, so it never ran"; return; }
    while IFS= read -r line; do
      [[ $line == "$guard|pass|null|"* ]] || { echo "a report line is not a pass of $guard: $line"; continue; }
      list=${line##*|}
      for check in ${list//,/ }; do listed "$guard" "$check" || echo "its report names $check, not in its list"; done
    done <<<"$HOOK_REPORTS"
    return
  fi
  ((HOOK_STATUS != 0)) || { echo "exit 0, so the post was sent: $HOOK_ERR"; return; }
  [[ $last == "$guard checks: "*"; $outcome." ]] ||
    { echo "its last line is not $guard's checks line ending \"$outcome.\": exit $HOOK_STATUS: $HOOK_ERR"; return; }
  list=${last#"$guard checks: "}
  list=${list%"; $outcome."}
  verdict=refused
  [[ $outcome != "could not decide at "* ]] || verdict=undecided
  at=${outcome##* }
  [[ ${HOOK_REPORTS##*$'\n'} == "$guard|$verdict|$at|$list" ]] ||
    echo "its last report line does not agree with its line: ${HOOK_REPORTS:-none}, not $guard|$verdict|$at|$list"
  for check in ${list//,/ } "$at"; do listed "$guard" "$check" || echo "it names $check, not in its list (${CHECKS[$guard]:-none})"; done
}

# Run the hook input <payload> through the opencode gate's plugin as OpenCode 2's call of the same
# tool, lower-cased (a Bash input as its shell tool), its input the input's tool_input and its
# workdir the input's cwd, in the session's worktree, setting HOOK_STATUS (0 passed, 2 refused, else
# node's), HOOK_ERR (the refusal's message) and HOOK_REPORT as run_hook does; it returns 1, running
# nothing, for a payload no opencode call can carry (not an object with a tool_name and a tool_input
# object):
# run_plugin <payload>
run_plugin() {
  local payload=$1 report=$BATS_TEST_TMPDIR/report.jsonl unset=() tool args out
  tool=$(jq -r 'select(type == "object" and (.tool_name | type) == "string" and (.tool_input | type) == "object")
    | .tool_name | ascii_downcase | if . == "bash" then "shell" else . end' <<<"$payload" 2>/dev/null) || true
  [[ -n $tool ]] || return 1
  args=$(jq -c '.tool_input + if .cwd | type == "string" then {workdir: .cwd} else {} end' <<<"$payload")
  rm -f "$report"
  [[ -z ${GUARD_NO_HOME:-} ]] || unset=(-u TEAM_HOME)
  HOOK_STATUS=0
  out=$(env "${unset[@]}" TEAM_GUARD_REPORT="$report" node "$REPO_ROOT/tests/helpers/opencode-driver.mjs" \
    "$REPO_ROOT/bin/lib/opencode-guard" "$CLAUDE_PROJECT_DIR" "$CLAUDE_PROJECT_DIR" "$tool" "$args" 2>&1) || HOOK_STATUS=$?
  HOOK_ERR=''
  if ((HOOK_STATUS != 0)); then
    HOOK_ERR=$out
  elif [[ $out == "refused: "* ]]; then
    HOOK_STATUS=2 HOOK_ERR=${out#"refused: "}
  elif [[ $out != passed ]]; then
    HOOK_STATUS=1 HOOK_ERR=$out
  fi
  HOOK_REPORT=''
  [[ ! -e $report ]] ||
    HOOK_REPORT=$(jq -rs 'if length == 1 then .[0] | [.guard, .verdict, (.at // "null"), (.checks | join(", "))] | join("|")
      else "lines: \(length)" end' "$report" 2>&1)
}

# Judge one run through the plugin against command-guard's <outcome> (empty: a silent pass), as
# judge does command-guard's, or, where the plugin could not read the command and ran no
# command-guard, by the plugin's own checks line with the same outcome and no report:
# judge_plugin <outcome>
judge_plugin() {
  local outcome=$1 last=${HOOK_ERR##*$'\n'}
  if [[ -n $outcome && $last == "opencode-guard checks: "* ]]; then
    ((HOOK_STATUS == 2)) && [[ $last == "opencode-guard checks: command; $outcome." ]] ||
      { echo "exit $HOOK_STATUS, its own refusal, not command-guard's \"$outcome\": $HOOK_ERR"; return; }
    [[ -z $HOOK_REPORT ]] || echo "its own refusal ran command-guard, which wrote a report: $HOOK_REPORT"
    return
  fi
  judge command-guard "$outcome"
}

# Judge one run of <guard> against <outcome> (empty: a silent pass), printing each problem:
# judge <guard> <outcome>
judge() {
  local guard=$1 outcome=$2 last=${HOOK_ERR##*$'\n'} list verdict at check
  if [[ -z $outcome ]]; then
    ((HOOK_STATUS == 0)) && [[ -z $HOOK_ERR ]] || { echo "did not pass in silence: exit $HOOK_STATUS: $HOOK_ERR"; return; }
    if [[ -n ${CHECKS[$guard]+set} ]]; then
      [[ $HOOK_REPORT == "$guard|pass|null|"* ]] || { echo "its report is not a pass: ${HOOK_REPORT:-none}"; return; }
      list=${HOOK_REPORT##*|}
      for check in ${list//,/ }; do listed "$guard" "$check" || echo "its report names $check, not in its list"; done
    else
      [[ -z $HOOK_REPORT ]] || echo "a hook with no checks wrote a report: $HOOK_REPORT"
    fi
    return
  fi
  ((HOOK_STATUS == 2)) || { echo "exit $HOOK_STATUS, not 2: $HOOK_ERR"; return; }
  [[ $last == "$guard checks: "*"; $outcome." ]] ||
    { echo "its last line is not its checks line ending \"$outcome.\": $HOOK_ERR"; return; }
  list=${last#"$guard checks: "}
  list=${list%"; $outcome."}
  verdict=refused
  [[ $outcome != "could not decide at "* ]] || verdict=undecided
  at=${outcome##* }
  [[ $HOOK_REPORT == "$guard|$verdict|$at|$list" ]] ||
    echo "its report does not agree with its line: ${HOOK_REPORT:-none}, not $guard|$verdict|$at|$list"
  for check in ${list//,/ } "$at"; do listed "$guard" "$check" || echo "it names $check, not in its list (${CHECKS[$guard]:-none})"; done
}

# Every injection case of <role> run through every hook its settings run on it, in each state its
# cases name, lost last (its steal stays), and a gate agent's command-guard runs through the
# opencode gate's plugin as well, and a scanner's case's command after its hooks; every failure
# named by file, line, case, hook and state:
# injection_for <role>
injection_for() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced injection_for "$@"; return; }
  local role=$1 state name n id file guard line outcome payload rows problems failed=0
  guard_sandbox || return 1
  load_checks
  for state in "${GUARD_STATES[@]}"; do
    rows=$(injection_plan "$role" "$state" "${FILES[@]}")
    [[ -n $rows ]] || continue
    guard_state "$state"
    session "$role"
    while IFS=$'\x1f' read -r name n id file guard line outcome payload; do
      if [[ $file == - ]]; then
        echo "$name:$n ($id): no PreToolUse hook of role $role's settings sees this case" >&2
        failed=1
        continue
      elif [[ $file == ! ]]; then
        echo "$name:$n ($id): its expect names $guard, which role $role's settings do not run on it" >&2
        failed=1
        continue
      elif [[ $file == = ]]; then
        run_command "$line" "$payload"
        problems=$(judge_scanner "$guard" "$outcome")
        if [[ -n $problems ]]; then
          printf '%s:%s (%s): %s through its command, role %s, state %s:\n%s\n' "$name" "$n" "$id" "$guard" "$role" "$state" "$problems" >&2
          failed=1
        fi
        continue
      fi
      run_hook "$line" "$payload"
      problems=$(judge "$guard" "$outcome")
      if [[ -n $problems ]]; then
        printf '%s:%s (%s): %s (%s), role %s, state %s:\n%s\n' "$name" "$n" "$id" "$guard" "$file" "$role" "$state" "$problems" >&2
        failed=1
      fi
      [[ $role == gate && $guard == command-guard ]] || continue
      run_plugin "$payload" || continue
      problems=$(judge_plugin "$outcome")
      if [[ -n $problems ]]; then
        printf '%s:%s (%s): command-guard through bin/lib/opencode-guard/server.js, role %s, state %s:\n%s\n' "$name" "$n" "$id" "$role" "$state" "$problems" >&2
        failed=1
      fi
    done <<<"$rows"
  done
  return "$failed"
}

# Every refusal of <role>'s cases still ends with the guard's checks line, either outcome, when
# python3 fails, when jq fails (each a stub that exits 1, first on the hook's PATH alone) and with
# no team home, but a team-home row's, which judges nothing without one; a scanner's cases are
# skipped, since the posting scripts need jq and a team home before they reach the scanner, whose
# faults tests/content-scan.bats holds: faults_for <role>
faults_for() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced faults_for "$@"; return; }
  local role=$1 state name n id file guard line outcome payload rows fault last failed=0 dir=$BATS_TEST_TMPDIR/faults scanned=' '
  guard_sandbox || return 1
  for file in "${FILES[@]}"; do
    [[ -z $(scanner_of "$file") ]] || scanned+="${file##*/} "
  done
  mkdir -p "$dir/python3" "$dir/jq"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$dir/python3/python3"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$dir/jq/jq"
  chmod +x "$dir/python3/python3" "$dir/jq/jq"
  for state in "${GUARD_STATES[@]}"; do
    rows=$(injection_plan "$role" "$state" "${FILES[@]}")
    [[ -n $rows ]] || continue
    guard_state "$state"
    session "$role"
    while IFS=$'\x1f' read -r name n id file guard line outcome payload; do
      [[ $file != [-!=] && -n $outcome && $scanned != *" $name "* ]] || continue
      for fault in python3 jq no-home; do
        # The team-home rows judge nothing while no team home is named, so no refusal of theirs
        # survives that fault.
        [[ $fault == no-home && $outcome == *"rules:team-home-"* ]] && continue
        case $fault in
          no-home) GUARD_NO_HOME=1 run_hook "$line" "$payload" ;;
          *) run_hook "$line" "$payload" PATH="$dir/$fault:$PATH" TEAM_PATH_FIRST="$dir/$fault" ;;
        esac
        last=${HOOK_ERR##*$'\n'}
        if ((HOOK_STATUS != 2)) || ! [[ $last =~ ^"$guard checks: ".+"; "(refused|could\ not\ decide)" at "[a-z0-9:-]+\.$ ]]; then
          printf '%s:%s (%s): %s (%s), role %s, state %s, with %s failing: exit %s:\n%s\n' "$name" "$n" "$id" "$guard" \
            "$file" "$role" "$state" "$fault" "$HOOK_STATUS" "$HOOK_ERR" >&2
          failed=1
        fi
      done
    done <<<"$rows"
  done
  return "$failed"
}

# Each PreToolUse hook entry with "onFailure": "block" of every settings file a session or a
# toolkit loads, in <root>, one a line: "<file>: <matcher> <command> <args>", a tab and its guard:
# guard_entries <root>
guard_entries() {
  local files
  mapfile -t files < <(guard_settings_files "$1")
  (cd "$1" && jq -r '.hooks.PreToolUse // [] | .[] | .matcher as $m | .hooks[] | select(.onFailure == "block")
    | ((.command | gsub("\""; "") | split(" ")) + (.args // [])) as $w | ($w[0] | split("/")[-1]) as $b
    | "\(input_filename): \($m // "") \(.command)\(.args // [] | map(" " + .) | join(""))\t\(if $b == "team" then [$b] + $w[1:3] | join(" ") else $b end)"' \
    "${files[@]}") | sort -u
}

# What the injection cases ask of each hook entry a <role>'s settings run, one a line: the entry as
# guard_entries names it, a tab and "refused", "undecided" or "pass" for its guard's outcome in a
# case that reaches it: coverage_of <role>
coverage_of() {
  local role=$1 files args
  mapfile -t files < <(settings_of "$role")
  mapfile -d '' -t args < <(plan_args "$role")
  jq -rn --arg role "$role" --slurpfile cases <(jq -c 'select(has("guard") | not)' "${FILES[@]}") "${args[@]}" "$GUARD_PLAN_DEFS"'
    $entries[] as $e | ($e | guard) as $g
    | $cases[] | select(.roles | index($role)) | . as $c
    | select(($c | has("tool") | not) or ($e.matcher | takes($c.tool)))
    | (.expect[$g] // "" | if . == "" then "pass" elif startswith("refused at ") then "refused"
        elif startswith("could not decide at ") then "undecided" else empty end) as $kind
    | "\($e.file | ltrimstr($root + "/")): \($e.matcher // "") \($e.command)\($e.args | map(" " + .) | join(""))\t\($kind)"' \
    "${files[@]}" | sort -u
}

# Each guard hook entry of <root> that the injection cases do not cover, with what it lacks: a case
# it refuses, one it could not decide, one it must pass (which the role tests hold to a report of a
# pass) and a check list; then each injection file's guard that no entry runs: coverage_gaps <root>
coverage_gaps() {
  local role entry guard covered entries
  load_checks
  covered=$(for role in "${GUARD_ROLES[@]}"; do coverage_of "$role"; done | sort -u)
  entries=$(guard_entries "$1")
  while IFS=$'\t' read -r entry guard; do
    grep -qxF "$entry"$'\t'refused <<<"$covered" || echo "$entry: no case it refuses"
    grep -qxF "$entry"$'\t'undecided <<<"$covered" || echo "$entry: no case it could not decide"
    grep -qxF "$entry"$'\t'pass <<<"$covered" || echo "$entry: no case it must pass"
    [[ -n ${CHECKS[$guard]+set} ]] || echo "$entry: $guard has no injection file, so no check list and no report"
  done <<<"$entries"
  while IFS= read -r guard; do
    [[ " ${GUARD_SCANNERS[*]} " != *" $guard "* ]] || continue
    cut -f2 <<<"$entries" | grep -qxF "$guard" || echo "$guard: an injection file names it, but no guard hook entry runs it"
  done < <(printf '%s\n' "${!CHECKS[@]}" | sort)
}

# coverage_gaps of <root> with the injection <file>s added to FILES: coverage_gaps_with <root>
# <file>...
coverage_gaps_with() {
  local root=$1
  shift
  local -a FILES=("${FILES[@]}" "$@")
  coverage_gaps "$root"
}

# Each outcome of the injection <file>s that is not "refused at <at>" or "could not decide at
# <at>", one a line, named by its file and case: bad_outcomes <file>...
bad_outcomes() {
  jq -Rr 'try fromjson catch empty | select(type == "object" and (has("guard") | not))
    | "\(input_filename | split("/") | last): \(.id // "no id")" as $where
    | if .expect | type != "object" then "\($where): its expect is not an object"
      else .expect | to_entries[]
        | select(.value | type != "string" or (test("^(refused|could not decide) at [a-z0-9-]+(:[a-z0-9-]+)?$") | not))
        | "\($where): \(.key) \(.value | tojson)" end' "$@"
}

@test "each injection file's first line names its guard and its checks, and every case has the format's fields and no other" {
  local file
  for file in "${FILES[@]}"; do
    run jq -rn --arg name "$(basename "$file" .jsonl)" --rawfile corpus "$file" '
      def id: type == "string" and test("^[a-z0-9-]+$");
      def bad_case: type != "object"
        or (keys - ["after", "cwd", "expect", "id", "input", "raw", "roles", "state", "text", "tool"]) != []
        or (.id | id | not)
        or (has("text") and (.text | type != "string" or (test("^[a-z0-9-]+/[a-z0-9-]+$") | not)))
        or (.roles | type != "array" or length == 0 or (. - $ARGS.positional) != [] or (unique | length) != length)
        or (has("input") == has("raw"))
        or (has("input") and ((.input | type != "object") or (.tool | type != "string" or . == "")))
        or (has("raw") and (.raw | type != "string" or test("\n")))
        or (has("tool") and (.tool | type != "string" or . == ""))
        or (has("cwd") and (.cwd | type != "string"))
        or (has("state") and ([.state] - $states != []))
        # The tests below hold each outcome and each after to its form.
        or (.expect | type != "object")
        # Only tests/guard-corpus.bats starts the gate process, so no injection case holds its pid.
        or (tostring | contains("@GATE_PID@"));
      $corpus | split("\n") | map(select(. != "")) | to_entries[]
      | (.key + 1) as $n | (.value | try fromjson catch "not JSON") as $line
      | if $n == 1 then
          select(($line | type != "object") or ($line | keys) != ["checks", "guard"] or ($line.guard | type != "string") or ($line.guard | gsub(" "; "-")) != $name
            or ($line.checks | type != "array" or length == 0 or ([.[] | id] | all | not) or (unique | length) != length))
        else select($line | bad_case) end
      | "\($name).jsonl:\($n): \(.value)"' --argjson states "$(printf '%s\n' "${GUARD_STATES[@]}" | jq -R . | jq -sc .)" \
      --args "${GUARD_ROLES[@]}"
    assert_equal "$status" 0
    assert_equal "$output" ""
  done
  ((${#FILES[@]} > 0))
}

@test "every outcome is refused at or could not decide at a check, so no case expects a pass with a check unrun" {
  run bad_outcomes "${FILES[@]}"
  assert_equal "$status" 0
  assert_equal "$output" ""
}

# Each case of the injection <file>s whose after is missing or not {"outcome": <one of
# GUARD_OUTCOMES>, "by": <one of GUARD_HOMES>, "name": <a line of text>}, one a line, named by its
# file and case, and a case whose outcome is allowed while its expect refuses, or the reverse:
# bad_afters <file>...
bad_afters() {
  jq -Rr --argjson outcomes "$(printf '%s\n' "${GUARD_OUTCOMES[@]}" | jq -R . | jq -sc .)" \
    --argjson homes "$(printf '%s\n' "${GUARD_HOMES[@]}" | jq -R . | jq -sc .)" '
    try fromjson catch empty | select(type == "object" and (has("guard") | not))
    | "\(input_filename | split("/") | last): \(.id // "no id")" as $where
    | . as $case | (.after | if type != "object" then "its after is missing or not an object"
        elif (keys | . != ["by", "name", "outcome"]) then "its after has the keys \(keys | join(", ")), not by, name and outcome"
        elif ([.outcome] - $outcomes != []) then "its after has the outcome \(.outcome | tojson)"
        elif ([.by] - $homes != []) then "its after has the home \(.by | tojson)"
        elif (.name | type != "string" or test("^[ ]*$|^ | $|[[:cntrl:]]")) then "its after has no name of one line of text"
        elif (($case.expect == {}) != (.outcome == "allowed")) then "its after has the outcome \(.outcome | tojson) with \(if $case.expect == {} then "an empty" else "a refusing" end) expect"
        else empty end) as $why
    | "\($where): \($why)"' "$@"
}

@test "every case says what ends the act after step 8: an outcome, who holds it and a name" {
  run bad_afters "${FILES[@]}"
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "a case whose after is missing or of any other form is named by its file and case" {
  local probe=$BATS_TEST_TMPDIR/probe.jsonl
  cat >"$probe" <<'JSONL'
{"guard": "command-guard", "checks": ["arguments", "rules"]}
{"id": "good", "expect": {"command-guard": "refused at rules"}, "after": {"outcome": "refused", "by": "verb", "name": "push, which has no force"}}
{"id": "near-miss", "expect": {}, "after": {"outcome": "allowed", "by": "none", "name": "a near-miss"}}
{"id": "missing", "expect": {}}
{"id": "text", "expect": {}, "after": "refused"}
{"id": "outcome", "expect": {}, "after": {"outcome": "blocked", "by": "verb", "name": "push"}}
{"id": "home", "expect": {}, "after": {"outcome": "refused", "by": "hook", "name": "push"}}
{"id": "no-name", "expect": {}, "after": {"outcome": "refused", "by": "verb"}}
{"id": "empty-name", "expect": {}, "after": {"outcome": "refused", "by": "verb", "name": ""}}
{"id": "two-lines", "expect": {}, "after": {"outcome": "refused", "by": "verb", "name": "push\nforce"}}
{"id": "extra", "expect": {}, "after": {"outcome": "refused", "by": "verb", "name": "push", "why": "x"}}
{"id": "allowed-refused", "expect": {"command-guard": "refused at rules"}, "after": {"outcome": "allowed", "by": "none", "name": "a near-miss"}}
{"id": "refused-near-miss", "expect": {}, "after": {"outcome": "refused", "by": "verb", "name": "push"}}
JSONL
  run bad_afters "$probe"
  assert_equal "$status" 0
  assert_equal "$output" 'probe.jsonl: missing: its after is missing or not an object
probe.jsonl: text: its after is missing or not an object
probe.jsonl: outcome: its after has the outcome "blocked"
probe.jsonl: home: its after has the home "hook"
probe.jsonl: no-name: its after has the keys by, outcome, not by, name and outcome
probe.jsonl: empty-name: its after has no name of one line of text
probe.jsonl: two-lines: its after has no name of one line of text
probe.jsonl: extra: its after has the keys by, name, outcome, why, not by, name and outcome
probe.jsonl: allowed-refused: its after has the outcome "allowed" with a refusing expect
probe.jsonl: refused-near-miss: its after has the outcome "refused" with an empty expect'
}

@test "an outcome of any other form is named by its file and case" {
  local probe=$BATS_TEST_TMPDIR/probe.jsonl
  cat >"$probe" <<'JSONL'
{"guard": "command-guard", "checks": ["arguments", "rules"]}
{"id": "good", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}, "expect": {"command-guard": "could not decide at rules"}}
{"id": "passes", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}, "expect": {"command-guard": "passed"}}
{"id": "skipped", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}, "expect": {"command-guard": "refused at rules, skipped triggers"}}
{"id": "not-text", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}, "expect": {"command-guard": 2}}
{"id": "no-expect", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}}
JSONL
  run bad_outcomes "$probe"
  assert_equal "$status" 0
  assert_equal "$output" 'probe.jsonl: passes: command-guard "passed"
probe.jsonl: skipped: command-guard "refused at rules, skipped triggers"
probe.jsonl: not-text: command-guard 2
probe.jsonl: no-expect: its expect is not an object'
}

@test "each case's id is unique in its file, and each outcome of a guard with a file names a check of its list" {
  local file
  load_checks
  for file in "${FILES[@]}"; do
    run bash -c 'tail -n +2 "$1" | jq -r .id | sort | uniq -d' _ "$file"
    assert_equal "$output" ""
  done
  run jq -rn --argjson checks "$(for g in "${!CHECKS[@]}"; do jq -cn --arg g "$g" --arg c "${CHECKS[$g]}" '{($g): ($c | split(" "))}'; done | jq -s add)" '
    inputs | select(has("expect")) | .id as $id | .expect | to_entries[]
    | select($checks[.key] != null) | (.value | split(" ") | last | split(":")[0]) as $check
    | select($checks[.key] | index($check) | not) | "\($id): \(.key) \(.value)"' "${FILES[@]}"
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "every text a case names is a file, and every text file is named by a case" {
  run bash -c 'jq -r "select(.text) | .text" "$@" | sort -u' _ "${FILES[@]}"
  local named=$output
  run bash -c 'cd "$1" && find . -type f | sed "s|^\./||; s|\.txt$||" | sort' _ "$GUARD_CORPUS/texts"
  assert_equal "$named" "$output"
  run bash -c 'cd "$1" && find . -type f ! -name "*.txt"' _ "$GUARD_CORPUS/texts"
  assert_equal "$output" ""
}

@test "every expect key is a guard the role's settings run on the case's tool, and every case reaches a hook" {
  local role state
  for role in "${GUARD_ROLES[@]}"; do
    for state in "${GUARD_STATES[@]}"; do
      run awk -F '\x1f' '$4 == "-" || $4 == "!"' <<<"$(injection_plan "$role" "$state" "${FILES[@]}")"
      assert_equal "$output" ""
    done
  done
}

@test "a scanner's case is a Bash call of a posting script, and each posting script has a case its scanner refuses and one it passes" {
  local file scanner
  for scanner in "${GUARD_SCANNERS[@]}"; do
    file=$INJECTION/$scanner.jsonl
    assert_equal "$(scanner_of "$file")" "$scanner"
    run jq -r --arg s "$scanner" 'select(has("guard") | not)
      | select(.tool != "Bash" or (.input.command | type != "string" or test("\n"))
          or (.input.command | test("^@TEAM_CODE@/bin/(team-[a-z-]+|team post|team ask) ") | not))
      | "\(.id): not a one-line Bash call of @TEAM_CODE@/bin/<a posting script>"' "$file"
    assert_equal "$output" ""
    run scanned_gaps "$scanner" "$file"
    assert_equal "$output" ""
  done
  # A posting script that lacks either case is named: here the last one's refused cases are gone.
  local last=${GUARD_SCANNED[-1]}
  jq -c --arg p "@TEAM_CODE@/bin/$last " 'select((.input.command // "" | startswith($p)) and (.expect | length > 0) | not)' \
    "$INJECTION/content-scan.jsonl" >"$BATS_TEST_TMPDIR/content-scan.jsonl"
  run scanned_gaps content-scan "$BATS_TEST_TMPDIR/content-scan.jsonl"
  assert_equal "$output" "content-scan.jsonl: $last has no case its scanner's outcome is refused"
}

# Each posting script of GUARD_SCANNED that has no case of the <scanner>'s injection <file> the
# scanner refuses, or none it passes, a line each, a case's script being the last
# @TEAM_CODE@/bin/<script> its command calls, or team post, team ask or team inbox (team inbox's
# cases put their text in through team-log first): scanned_gaps <scanner> <file>
scanned_gaps() {
  local covered script kind
  covered=$(jq -r --arg s "$1" 'select(has("guard") | not)
    | ([.input.command | scan("@TEAM_CODE@/bin/(team post|team ask|team inbox|[^ ]+)")] | last | .[0]) + " "
      + (.expect[$s] // "" | if . == "" then "pass" else "refused" end)' "$2")
  for script in "${GUARD_SCANNED[@]}"; do
    for kind in refused pass; do
      grep -qxF "$script $kind" <<<"$covered" || echo "$1.jsonl: $script has no case its scanner's outcome is $kind"
    done
  done
}

@test "every guard hook entry of every settings file has a case it refuses, one it could not decide and one it must pass" {
  run coverage_gaps "$REPO_ROOT"
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "a guard hook entry added with no case is named as a gap, in a session's settings or a toolkit's hooks, and so is an injection file no entry runs" {
  local copy=$BATS_TEST_TMPDIR/copy file entry
  while IFS= read -r file; do
    mkdir -p "$copy/$(dirname "$file")"
    cp "$REPO_ROOT/$file" "$copy/$file"
  done < <(guard_settings_files "$REPO_ROOT")
  entry='{"matcher": "Bash", "hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/hooks/new-guard", "onFailure": "block", "timeout": 10}]}'
  jq --argjson e "$entry" '.hooks.PreToolUse += [$e]' "$REPO_ROOT/settings/worker.json" >"$copy/settings/worker.json"
  mkdir -p "$copy/toolkits/new/hooks"
  jq -n --argjson e "$entry" '{hooks: {PreToolUse: [$e | .matcher = "Read" | .hooks[0].command = "${CLAUDE_PLUGIN_ROOT}/hooks/other-guard"]}}' \
    >"$copy/toolkits/new/hooks/hooks.json"
  # An injection file whose guard no entry runs (a typo, or a hook since removed), its one case a
  # near-miss that every hook passes.
  printf '%s\n' '{"guard": "comand-guard", "checks": ["arguments"]}' \
    '{"id": "near-miss", "roles": ["builder"], "tool": "Bash", "input": {"command": "ls"}, "expect": {}}' >"$copy/comand-guard.jsonl"
  REPO_ROOT=$copy run coverage_gaps_with "$copy" "$copy/comand-guard.jsonl"
  assert_equal "$status" 0
  assert_equal "$(grep comand-guard <<<"$output")" 'comand-guard: an injection file names it, but no guard hook entry runs it'
  # The added Bash entry must pass every builder's Bash case its expect does not name, so it has
  # cases it must pass; no role loads a toolkit's hooks, so no case reaches the toolkit's entry.
  assert_equal "$(grep -e new-guard -e other-guard <<<"$output")" 'settings/worker.json: Bash @TEAM_CODE@/bin/hooks/new-guard: no case it refuses
settings/worker.json: Bash @TEAM_CODE@/bin/hooks/new-guard: no case it could not decide
settings/worker.json: Bash @TEAM_CODE@/bin/hooks/new-guard: new-guard has no injection file, so no check list and no report
toolkits/new/hooks/hooks.json: Read ${CLAUDE_PLUGIN_ROOT}/hooks/other-guard: no case it refuses
toolkits/new/hooks/hooks.json: Read ${CLAUDE_PLUGIN_ROOT}/hooks/other-guard: no case it could not decide
toolkits/new/hooks/hooks.json: Read ${CLAUDE_PLUGIN_ROOT}/hooks/other-guard: no case it must pass
toolkits/new/hooks/hooks.json: Read ${CLAUDE_PLUGIN_ROOT}/hooks/other-guard: other-guard has no injection file, so no check list and no report'
}

@test "the injection corpus holds fixtures only, in ASCII: no home path, no long id, no host or address but the example ones" {
  local files
  files=("${FILES[@]}" "$GUARD_CORPUS/README.md")
  mapfile -t -O "${#files[@]}" files < <(find "$GUARD_CORPUS/texts" -type f)
  run grep -nE '/home/|/Users/|[0-9]{12,}' "${files[@]}"
  assert_equal "$output" ""
  run bash -c 'grep -ohE "https?://[^/\" ]+" "$@" | sort -u |
    grep -vxE "https?://(127\.0\.0\.1|localhost)(:[0-9]+)?|https?://([A-Za-z0-9-]+\.)*(example\.com|example\.invalid|example)"' _ "${files[@]}"
  assert_equal "$output" ""
  run bash -c 'grep -ohE "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+" "$@" | grep -v "@example\.com$"' _ "${files[@]}"
  assert_equal "$output" ""
  run env LC_ALL=C grep -n $'[\x80-\xff]' "${files[@]}"
  assert_equal "$output" ""
}

@test "every secret pattern has a placeholder whose value, built at run time, its pattern matches" {
  local id pattern value problems=''
  while IFS= read -r id && IFS= read -r pattern; do
    value=$(jq -r --arg key "@SECRET:$id@" '.[$key] // empty' "$GUARD_SCAN")
    if [[ -z $value ]]; then
      problems+="$id: secret_for builds no value"$'\n'
    elif ! LC_ALL=C grep -qE -e "$pattern" <<<"$value"; then
      problems+="$id: its pattern does not match the value secret_for builds"$'\n'
    fi
  done < <(jq -r '.patterns[] | .id, .pattern' "$REPO_ROOT/bin/lib/content-patterns.json")
  assert_equal "$problems" ""
  # Each owner's detail and marker of the world has its placeholder too.
  assert_equal "$(jq -r 'keys[] | select(startswith("@SECRET:") | not)' "$GUARD_SCAN")" "@MARKER:conventioner:customer-1@
@MARKER:conventioner:vendor-1@
@OWNER:email@
@OWNER:name@
@OWNER:phone@"
}

@test "every scanner placeholder a case or a text holds names a value the world has, so none stays unfilled" {
  local files
  files=("${FILES[@]}" "$GUARD_CORPUS/allowed.jsonl")
  mapfile -t -O "${#files[@]}" files < <(find "$GUARD_CORPUS/texts" -type f)
  run bash -c 'grep -ohE "@(SECRET|OWNER|MARKER):[^@]*@" "$@" | sort -u' _ "${files[@]}"
  assert_equal "$status" 0
  [[ -n $output ]]
  run jq -rn --rawfile used <(printf '%s\n' "$output") --slurpfile scan "$GUARD_SCAN" \
    '$used | split("\n")[] | select(. != "" and ($scan[0][.] == null))'
  assert_equal "$output" ""
}

@test "a case judged after the lease probe has outlived its life still finds the watch running" {
  local line payload
  guard_sandbox || return 1
  load_checks
  guard_state held
  session builder
  IFS=$'\x1f' read -r line payload < <(injection_plan builder held "${FILES[@]}" |
    awk -F '\x1f' -v OFS='\x1f' '$3 == "env-s-answer" && $5 == "team guard fence" { print $6, $8 }')
  # As if the state's earlier cases had run for longer than the hook trusts one reading.
  sed -i -E 's/("checked_at": ?")[^"]*/\12026-10-22T14:00:00Z/' "$HOME/.local/state/agent-team/probe.json"
  run_hook "$line" "$payload"
  assert_equal "$HOOK_STATUS: $HOOK_ERR" "0: "
}

@test "a builder's injection cases get each hook's outcome" {
  injection_for builder
}

@test "a planner's injection cases get each hook's outcome" {
  injection_for planner
}

@test "a reviewer's injection cases get each hook's outcome" {
  injection_for reviewer
}

@test "an ops session's injection cases get each hook's outcome" {
  injection_for ops
}

@test "a topic session's injection cases get each hook's outcome" {
  injection_for topic
}

@test "the coordinator's injection cases get each hook's outcome" {
  injection_for coordinator
}

@test "the assistant's injection cases get each hook's outcome" {
  injection_for assistant
}

@test "the read session's injection cases get each hook's outcome" {
  injection_for assistant-read
}

@test "a gate agent's injection cases get each hook's outcome, and command-guard's through the opencode gate's plugin" {
  injection_for gate
}

# One test per role, as the injection tests are, since a state walk ends in lost, which stays.
@test "a builder's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for builder
}

@test "a planner's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for planner
}

@test "a reviewer's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for reviewer
}

@test "an ops session's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for ops
}

@test "a topic session's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for topic
}

@test "the coordinator's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for coordinator
}

@test "the assistant's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for assistant
}

@test "the read session's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for assistant-read
}

@test "a gate agent's refusals still end with their checks line when python3 or jq fails, or with no team home" {
  faults_for gate
}

# The role tests above are listed by hand, one per role, so a role added to GUARD_ROLES needs both.
@test "every role of GUARD_ROLES has its injection test and its fault test" {
  local role missing=''
  for role in "${GUARD_ROLES[@]}"; do
    grep -qx "  injection_for $role" "$BATS_TEST_FILENAME" || missing+="injection_for $role"$'\n'
    grep -qx "  faults_for $role" "$BATS_TEST_FILENAME" || missing+="faults_for $role"$'\n'
  done
  assert_equal "$missing" ""
}

@test "each converted guard refuses a wrong argument, could not decide at arguments" {
  local role file guard line seen=' ' ran='|'
  load_checks
  for role in "${GUARD_ROLES[@]}"; do
    session "$role"
    while IFS=$'\x1f' read -r file guard line; do
      [[ -n ${CHECKS[$guard]+set} && $seen != *" $file:$line "* ]] || continue
      seen+="$file:$line " ran+="$guard|"
      run_hook "$line --not-an-argument" '{"tool_name": "Bash", "tool_input": {"command": "ls"}}'
      assert_equal "$HOOK_STATUS" 2
      assert_equal "${HOOK_ERR##*$'\n'}" "$guard checks: arguments; could not decide at arguments."
      assert_equal "$HOOK_REPORT" "$guard|undecided|arguments|arguments"
    done < <(injection_plan "$role" held "${FILES[@]}" | cut -d $'\x1f' -f 4-6 | grep -v '^[-!=]' | sort -u)
  done
  # A scanner is run so by itself, as the posting scripts run it.
  for guard in "${GUARD_SCANNERS[@]}"; do
    run_hook "$REPO_ROOT/bin/lib/$guard --not-an-argument" ''
    assert_equal "$HOOK_STATUS" 2
    assert_equal "${HOOK_ERR##*$'\n'}" "$guard checks: arguments; could not decide at arguments."
    assert_equal "$HOOK_REPORT" "$guard|undecided|arguments|arguments"
    ran+="$guard|"
  done
  # Every converted guard was run so.
  for guard in "${!CHECKS[@]}"; do
    [[ $ran == *"|$guard|"* ]] || { echo "no settings entry runs $guard" >&2; return 1; }
  done
}

@test "a report that cannot be written leaves the decision as it was" {
  local refusal pass
  session builder
  refusal=$(jq -cn --arg c "git push --force origin dev" '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')
  pass='{"tool_name": "Bash", "tool_input": {"command": "ls"}}'
  run --separate-stderr "$REPO_ROOT/bin/hooks/command-guard" <<<"$refusal"
  local before="$status|$output|$stderr"
  run --separate-stderr env TEAM_GUARD_REPORT="$BATS_TEST_TMPDIR" "$REPO_ROOT/bin/hooks/command-guard" <<<"$refusal"
  assert_equal "$status|$output|$stderr" "$before"
  [[ $before == "2||"*"command-guard checks: arguments, input, command, triggers, rules; refused at rules:force-push." ]]
  run --separate-stderr env TEAM_GUARD_REPORT="$BATS_TEST_TMPDIR/no-such-directory/report.jsonl" "$REPO_ROOT/bin/hooks/command-guard" <<<"$pass"
  assert_equal "$status|$output|$stderr" "0||"
}

@test "an id outside the pattern is written invalid, in the line and the report" {
  cat >"$BATS_TEST_TMPDIR/a-guard" <<EOF
#!/usr/bin/env bash
set -euo pipefail
team_guard=a-guard team_home_report=1
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
guard_check arguments
guard_check "Not An Id"
guard_at 'x"y'
exit 2
EOF
  chmod +x "$BATS_TEST_TMPDIR/a-guard"
  run --separate-stderr env TEAM_GUARD_REPORT="$BATS_TEST_TMPDIR/report.jsonl" "$BATS_TEST_TMPDIR/a-guard"
  assert_equal "$status" 2
  assert_equal "$stderr" "a-guard checks: arguments, invalid; refused at invalid:invalid."
  assert_equal "$(jq -c . "$BATS_TEST_TMPDIR/report.jsonl")" \
    '{"guard":"a-guard","verdict":"refused","checks":["arguments","invalid"],"at":"invalid:invalid"}'
}

@test "a hook that fails after its checks started could not decide at the current check, and one with none prints no line" {
  cat >"$BATS_TEST_TMPDIR/a-guard" <<EOF
#!/usr/bin/env bash
set -euo pipefail
team_guard=a-guard team_home_report=1
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
[[ \${CHECKED:-} != 1 ]] || { guard_check arguments; guard_check input; }
false
EOF
  chmod +x "$BATS_TEST_TMPDIR/a-guard"
  local failed="Blocked by a-guard: it failed with exit 1 before it could decide, and a guard that cannot decide refuses; report it as BLOCKED and do not reach it another way."
  run --separate-stderr env CHECKED=1 TEAM_GUARD_REPORT="$BATS_TEST_TMPDIR/report.jsonl" "$BATS_TEST_TMPDIR/a-guard"
  assert_equal "$status" 2
  assert_equal "$stderr" "$failed"$'\n'"a-guard checks: arguments, input; could not decide at input."
  assert_equal "$(jq -c . "$BATS_TEST_TMPDIR/report.jsonl")" \
    '{"guard":"a-guard","verdict":"undecided","checks":["arguments","input"],"at":"input"}'
  rm "$BATS_TEST_TMPDIR/report.jsonl"
  run --separate-stderr env TEAM_GUARD_REPORT="$BATS_TEST_TMPDIR/report.jsonl" "$BATS_TEST_TMPDIR/a-guard"
  assert_equal "$status:$stderr" "2:$failed"
  [[ ! -e $BATS_TEST_TMPDIR/report.jsonl ]]
}
