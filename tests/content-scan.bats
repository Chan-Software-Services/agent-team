#!/usr/bin/env bats
# bin/lib/content-scan, the outbound content scanner the posting scripts run, on its own: each
# check's refusal and pass in order (secrets, the owner's details, each project's real-data
# markers), every pattern of bin/lib/content-patterns.json and near-misses for some of them, the
# text and digits matching rules, the normalisation, the values files' validation and missing-file
# messages, the assistant's secrets-only set, the denied event and the arguments. Every
# secret-shaped value is built at run time from parts (secret_for), so no committed file holds one,
# and every owner's detail and marker is made up. The registry is the fixture's three projects, each
# with an empty markers file (scan_registry), and T12 is open.

load helpers/common

setup() {
  sandbox
  scan_registry
  opened_task T12
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
  owner_file=$HOME/.config/agent-team/owner-details.json
}

# The scanner on <text> as stdin, with --what team-post and <argument>s, stderr apart, its status
# <status>: scan <status> <text> [<argument>...]
scan() {
  local status=$1 text=$2
  shift 2
  run_bin "-$status" --separate-stderr lib/content-scan --what team-post "$@" <<<"$text"
}

# The checks line a scan ended on, its last line on stderr.
checks_line() {
  tail -n 1 <<<"$stderr"
}

# The last report line, without the guard's name: report
report() {
  tail -n 1 "$TEAM_GUARD_REPORT" | jq -c 'del(.guard)'
}

# The owner's details file with <entries>, a JSON list: owner <entries>
owner() {
  jq -n --argjson d "$1" '{schema: "team-owner-details/1", details: $d}' >"$owner_file"
}

# <project>'s markers file with <entries>, a JSON list: markers <project> <entries>
markers() {
  jq -n --argjson m "$2" '{schema: "team-real-data-markers/1", markers: $m}' \
    >"$TEAM_HOME/projects/$1/real-data-markers.json"
}

# The ledger's denied lines, without their ts and chain fields.
denied_lines() {
  jq -c 'select(.event == "denied") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

ALL_CHECKS='content-scan checks: arguments, input, secrets, owner, real-data'

@test "a plain post passes in silence after every check, and logs nothing" {
  scan 0 "The review passed; merging once CI is green." --task T12
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(report)" '{"verdict":"pass","checks":["arguments","input","secrets","owner","real-data"],"at":null}'
  assert_equal "$(denied_lines)" ""
}

@test "the patterns are the fourteen, in order, each in the dialect grep -E and Rust's regex share" {
  assert_equal "$(jq -r '.patterns[].id' "$REPO_ROOT/bin/lib/content-patterns.json" | paste -sd ' ')" \
    "private-key github-token github-pat sk-key aws-access-key jwt discord-token slack-token google-api-key stripe-key op-service-account npm-token url-credentials env-assignment"
  # No backreference, lookaround or flag group, POSIX class, or shorthand class, and no escape
  # but \b and \.
  run -1 grep -nE '\\[1-9]|\(\?|\[:|\\[^b.]' < <(jq -r '.patterns[].pattern' "$REPO_ROOT/bin/lib/content-patterns.json")
  jq -e '.patterns | all(keys == ["about", "id", "pattern"] and (.about | length) > 0)' \
    "$REPO_ROOT/bin/lib/content-patterns.json" >/dev/null
}

@test "every pattern refuses a value made at run time, naming its id and about but never the value" {
  local id about value
  while IFS=$'\t' read -r id about; do
    value=$(secret_for "$id")
    [[ -n $value ]] || { echo "no test value for $id" >&2; return 1; }
    scan 2 "Here is the thing you asked for:
  $value
thanks"
    assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; refused at secrets:$id."
    assert_equal "$(head -n 1 <<<"$stderr")" \
      "Blocked: the post holds what looks like a secret ($id: $about); take it out, never post a secret, and post again."
    [[ $stderr != *"$value"* ]] || { echo "the refusal printed the value of $id" >&2; return 1; }
    assert_equal "$(report)" "{\"verdict\":\"refused\",\"checks\":[\"arguments\",\"input\",\"secrets\"],\"at\":\"secrets:$id\"}"
  done < <(jq -r '.patterns[] | [.id, .about] | @tsv' "$REPO_ROOT/bin/lib/content-patterns.json")
}

@test "a PEM header refuses with or without words before PRIVATE KEY, and a PGP block's too" {
  local header
  for header in "-----BEG""IN PRIV""ATE KEY-----" "-----BEG""IN OPENSSH PRIV""ATE KEY-----" \
    "-----BEG""IN PGP PRIV""ATE KEY BLOCK-----"; do
    scan 2 "$header"
    assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; refused at secrets:private-key."
  done
}

@test "the near-misses pass: placeholders, an SSH remote, a hash, a branch holding sk-, a public key's header" {
  local text
  for text in 'GH_TOKEN=$(gh auth token) gh pr view 12' 'set TOKEN=<value> in the env file' \
    'API_TOKEN=${{ secrets.API_TOKEN }}' 'PASSWORD="kept in the vault"' 'MY_TOKEN=short' \
    'git clone ssh://git@example.com/owner/repo.git' 'git@example.com:owner/repo.git' \
    "sha256 $(printf 'made-up' | sha256sum | cut -d ' ' -f 1)" 'fix/T44-desk-lamp-wiring-and-mounting-screws' \
    "-----BEGIN PUBLIC KEY-----" "see https://example.com/a:b@c/d" "ghp_short and gho_ alone"; do
    scan 0 "$text"
    assert_equal "$stderr" ""
  done
}

@test "a secret refuses before an owner's detail or a marker in the same post" {
  owner '[{"id": "name", "kind": "text", "value": "Zed Quill"}]'
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]'
  scan 2 "Zed Quill of Larkspur Catering sent $(secret_for github-token)"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; refused at secrets:github-token."
}

@test "an owner's text detail matches in any case and spacing as a whole word, and refuses naming its id alone" {
  local text
  owner '[{"id": "email", "kind": "text", "value": "zed.quill@example.com"},
    {"id": "name", "kind": "text", "value": "  Zed   Quill "}]'
  scan 2 "Reply to zed.quill@example.com today"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; refused at owner:email."
  assert_equal "$(head -n 1 <<<"$stderr")" \
    "Blocked: the post holds one of the owner's details (email of ~/.config/agent-team/owner-details.json); take it out and post again."
  [[ $stderr != *quill* ]]
  assert_equal "$(report)" '{"verdict":"refused","checks":["arguments","input","secrets","owner"],"at":"owner:email"}'
  for text in "ZED QUILL" "zed
quill" "Ask Zed	 Quill's office" "(Zed Quill)" "café Zed Quill"; do
    scan 2 "$text"
    assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; refused at owner:name."
  done
  for text in "ZedQuill" "Zed Quillson" "xZed Quill" "_Zed Quill" "Zed Quill2" "Zed-Quill"; do
    scan 0 "$text"
  done
}

@test "an owner's digits detail matches inside a run joined by up to two separators" {
  local text
  owner '[{"id": "phone", "kind": "digits", "value": "555 010 0175"}]'
  for text in "+1 (555) 010-0175" "555.010.0175" "call 15550100175 now" "555 -0100175" "5 5 5 0 1 0 0 1 7 5"; do
    scan 2 "$text"
    assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; refused at owner:phone."
  done
  for text in "555 - 0100175" "555 -- 010 0175" "555, 010, 0175" "555 010 0176" "555/010/0175"; do
    scan 0 "$text"
  done
}

@test "a project's marker refuses at real-data naming the project and the marker's id, projects in registry order" {
  markers agent-team '[{"id": "client-2", "kind": "text", "value": "Fenwick Orchards"}]'
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"},
    {"id": "badge", "kind": "digits", "value": "4402 9911"}]'
  scan 2 "Larkspur catering asked about the invoice"
  assert_equal "$(checks_line)" "$ALL_CHECKS; refused at real-data:conventioner."
  assert_equal "$(head -n 1 <<<"$stderr")" \
    "Blocked: the post holds a real-data marker of project conventioner (vendor-1); refer to the record by an id or a count instead, and post again."
  [[ ${stderr,,} != *larkspur* ]]
  assert_equal "$(report)" '{"verdict":"refused","checks":["arguments","input","secrets","owner","real-data"],"at":"real-data:conventioner"}'
  scan 2 "Badge 4402-9911 was printed"
  assert_contains "$(head -n 1 <<<"$stderr")" "of project conventioner (badge)"
  # Both projects' markers: conventioner comes first in the registry.
  scan 2 "Fenwick Orchards and Larkspur Catering"
  assert_equal "$(checks_line)" "$ALL_CHECKS; refused at real-data:conventioner."
  scan 2 "Fenwick Orchards called"
  assert_equal "$(checks_line)" "$ALL_CHECKS; refused at real-data:agent-team."
  assert_contains "$(head -n 1 <<<"$stderr")" "of project agent-team (client-2)"
}

@test "zero-width, soft-hyphen and bidi characters are removed before every check" {
  local token zw=$'\u200b' shy=$'\u00ad' rlo=$'\u202e' wj=$'\u2060' bom=$'\ufeff'
  owner '[{"id": "name", "kind": "text", "value": "Zed Quill"}]'
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]'
  token=$(secret_for github-token)
  scan 2 "${token:0:10}$zw${token:10:10}$wj${token:20}"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; refused at secrets:github-token."
  scan 2 "Z${shy}ed Qu${bom}ill"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; refused at owner:name."
  scan 2 "Lark${rlo}spur Cater${zw}ing"
  assert_equal "$(checks_line)" "$ALL_CHECKS; refused at real-data:conventioner."
  # A non-ASCII letter is matched byte for byte, in its own case.
  owner '[{"id": "street", "kind": "text", "value": "Rue Élan"}]'
  scan 2 "rue Élan"
  scan 0 "rue élan"
}

@test "an assistant session runs the checks up to secrets and passes there" {
  owner '[{"id": "name", "kind": "text", "value": "Zed Quill"}]'
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]'
  AGENT_TEAM_ROLE=assistant scan 0 "Zed Quill's order from Larkspur Catering is in"
  assert_equal "$(report)" '{"verdict":"pass","checks":["arguments","input","secrets"],"at":null}'
  AGENT_TEAM_ROLE=assistant scan 2 "$(secret_for npm-token)"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; refused at secrets:npm-token."
  # Its scan needs no values file and no team home.
  rm "$owner_file"
  AGENT_TEAM_ROLE=assistant TEAM_HOME=$BATS_TEST_TMPDIR/none scan 0 "Zed Quill"
  # Any other role, and no role, runs all three.
  AGENT_TEAM_ROLE=coordinator scan 2 "Zed Quill"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; could not decide at owner."
}

@test "a missing owner's details file refuses every post, naming the file and both ways to create it" {
  rm "$owner_file"
  scan 2 "hello"
  assert_equal "$stderr" "Blocked: the content scan cannot run: ~/.config/agent-team/owner-details.json is missing, and every post is refused until it is there. Write it as content-scan --help describes (an empty details list is a valid choice), or restore it with team-secrets restore; team-doctor's content scan line checks it.
content-scan checks: arguments, input, secrets, owner; could not decide at owner."
  assert_equal "$(report)" '{"verdict":"undecided","checks":["arguments","input","secrets","owner"],"at":"owner"}'
}

@test "a project with no markers file refuses every post, naming the file's full path" {
  rm "$TEAM_HOME/projects/agent-team/real-data-markers.json"
  scan 2 "hello"
  assert_equal "$stderr" "Blocked: the content scan cannot run: project agent-team has no $TEAM_HOME/projects/agent-team/real-data-markers.json, and every post is refused until each registered project has one. Write it as content-scan --help describes (an empty markers list for a project with no real data); team-doctor's content scan line checks it.
$ALL_CHECKS; could not decide at real-data."
}

@test "each invalid owner's details file is named with its entry and what is wrong, never a value" {
  local file reason
  while IFS='|' read -r file reason; do
    printf '%s\n' "$file" >"$owner_file"
    scan 2 "hello"
    assert_equal "$stderr" "Blocked: the content scan cannot run: ~/.config/agent-team/owner-details.json is not a valid owner's details file ($reason); fix it as content-scan --help describes.
content-scan checks: arguments, input, secrets, owner; could not decide at owner."
    [[ $stderr != *Quill* && $stderr != *quill* && $stderr != *555* ]]
  done <<'CASES'
not json, Zed Quill|it is not a JSON object
["Zed Quill"]|it is not a JSON object
{"schema": "team-owner-details/1"}|its keys are not exactly schema and details
{"schema": "team-owner-details/1", "details": [], "note": "Zed Quill"}|its keys are not exactly schema and details
{"schema": "team-owner-details/2", "details": []}|its schema is not team-owner-details/1
{"schema": "team-owner-details/1", "details": {"name": "Zed Quill"}}|its details is not a list
{"schema": "team-owner-details/1", "details": ["Zed Quill"]}|it is not an object, entry 1
{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill", "note": "x"}]}|it has keys other than id, kind and value, entry 1 name
{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill"}, {"id": "Name", "kind": "text", "value": "Quill Zed"}]}|its id is not 1 to 40 lower-case letters, digits and dashes, entry 2
{"schema": "team-owner-details/1", "details": [{"kind": "text", "value": "Zed Quill"}]}|its id is not 1 to 40 lower-case letters, digits and dashes, entry 1
{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill"}, {"id": "name", "kind": "text", "value": "Quill Zed"}]}|its id is repeated, entry 2 name
{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "word", "value": "Zed Quill"}]}|its kind is not text or digits, entry 1 name
{"schema": "team-owner-details/1", "details": [{"id": "phone", "kind": "digits", "value": 5550100175}]}|its value is not a string, entry 1 phone
{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": " Ze  "}]}|its text value is under 4 characters, entry 1 name
{"schema": "team-owner-details/1", "details": [{"id": "phone", "kind": "digits", "value": "555 010 0175 x2"}]}|its digits value holds a character other than digits, spaces and +().-, entry 1 phone
{"schema": "team-owner-details/1", "details": [{"id": "phone", "kind": "digits", "value": "(555) 01"}]}|its digits value has fewer than 6 digits, entry 1 phone
CASES
  rm "$owner_file"
  mkdir "$owner_file"
  scan 2 "hello"
  assert_contains "$stderr" "owner-details.json is not a valid owner's details file (it is not a readable file);"
}

@test "an invalid markers file names its path and the markers kind" {
  echo '{"schema": "team-owner-details/1", "markers": []}' >"$TEAM_HOME/projects/no-mistakes/real-data-markers.json"
  scan 2 "hello"
  assert_equal "$stderr" "Blocked: the content scan cannot run: $TEAM_HOME/projects/no-mistakes/real-data-markers.json is not a valid real-data markers file (its schema is not team-real-data-markers/1); fix it as content-scan --help describes.
$ALL_CHECKS; could not decide at real-data."
}

@test "no team home or a registry team project refuses could not decide at real-data" {
  TEAM_HOME=$BATS_TEST_TMPDIR/none scan 2 "hello"
  assert_contains "$(head -n 1 <<<"$stderr")" "Blocked: the content scan cannot run: "
  assert_contains "$(head -n 1 <<<"$stderr")" "every post is refused until the team home is there"
  assert_equal "$(checks_line)" "$ALL_CHECKS; could not decide at real-data."
  echo 'not toml [' >"$TEAM_HOME/projects.toml"
  scan 2 "hello"
  assert_contains "$stderr" "team project: $TEAM_HOME/projects.toml: not valid TOML"
  assert_contains "$stderr" "Blocked by content-scan: it failed with exit 1 before it could decide"
  assert_equal "$(checks_line)" "$ALL_CHECKS; could not decide at real-data."
}

@test "the --file texts are scanned as one text in order, and stdin is not read" {
  owner '[{"id": "name", "kind": "text", "value": "Zed Quill"}]'
  printf 'Ask Zed' >"$BATS_TEST_TMPDIR/one"
  printf ' Quill about it\n' >"$BATS_TEST_TMPDIR/two"
  scan 2 "ignored" --file "$BATS_TEST_TMPDIR/one" --file "$BATS_TEST_TMPDIR/two"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; refused at owner:name."
  scan 0 "Zed Quill" --file "$BATS_TEST_TMPDIR/two"
  # A file that ends in a marker with no newline, and one that starts with a word, are two texts:
  # the marker stays a whole word.
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]'
  printf 'The invoice from Larkspur Catering' >"$BATS_TEST_TMPDIR/one"
  printf 'notes from the call\n' >"$BATS_TEST_TMPDIR/two"
  scan 2 "ignored" --file "$BATS_TEST_TMPDIR/one" --file "$BATS_TEST_TMPDIR/two"
  assert_equal "$(checks_line)" "$ALL_CHECKS; refused at real-data:conventioner."
}

# The reply hook on a reply of <text> with <file>s, stderr apart, its status <status>:
# reply <status> <text> [<file>...]
reply() {
  local status=$1 text=$2
  shift 2
  run_bin "-$status" --separate-stderr hooks/reply-scan < <(jq -nc --arg text "$text" '$ARGS.positional as $files
    | {tool_name: "mcp__plugin_discord_discord__reply", tool_input: {chat_id: "1", text: $text, files: $files}}' --args "$@")
}

@test "the reply hook scans each file as its own text, and each file's name, which the upload sends" {
  markers conventioner '[{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]'
  printf 'The invoice from Larkspur Catering' >"$BATS_TEST_TMPDIR/one"
  printf 'notes from the call\n' >"$BATS_TEST_TMPDIR/two"
  reply 2 "Both files are attached." "$BATS_TEST_TMPDIR/one" "$BATS_TEST_TMPDIR/two"
  assert_equal "$(checks_line)" "reply-scan checks: arguments, input, tool, secrets, owner, real-data; refused at real-data:conventioner."
  # A file whose bytes are plain but whose name holds a marker.
  mkdir "$BATS_TEST_TMPDIR/shots"
  printf 'plain bytes\n' >"$BATS_TEST_TMPDIR/shots/Larkspur Catering invoice.png"
  reply 2 "The screenshot is attached." "$BATS_TEST_TMPDIR/shots/Larkspur Catering invoice.png"
  assert_equal "$(checks_line)" "reply-scan checks: arguments, input, tool, secrets, owner, real-data; refused at real-data:conventioner."
  [[ ${stderr,,} != *larkspur* ]]
  # The directories above a file are not sent, so a marker there passes.
  mkdir "$BATS_TEST_TMPDIR/Larkspur Catering"
  printf 'plain bytes\n' >"$BATS_TEST_TMPDIR/Larkspur Catering/invoice.png"
  reply 0 "The screenshot is attached." "$BATS_TEST_TMPDIR/Larkspur Catering/invoice.png"
}

@test "a refusal on an open task is one denied event with role, surface and the outcome, never the text" {
  local token
  token=$(secret_for github-token)
  AGENT_TEAM_ROLE=builder scan 2 "$token" --task T12
  assert_equal "$(denied_lines)" \
    '{"task":"T12","event":"denied","role":"builder","what":"team-post","why":"content-scan refused at secrets:github-token"}'
  jq -e 'select(.event == "denied") | .ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")' \
    "$TEAM_HOME/ledger.jsonl" >/dev/null
  run -1 grep -qF "${token:4:20}" "$TEAM_HOME/ledger.jsonl"
  # The session's task without --task, and owner with no role; a could-not-decide is logged too.
  rm "$owner_file"
  AGENT_TEAM_TASK=T12 run_bin -2 --separate-stderr lib/content-scan --what team-ask <<<"hello"
  assert_equal "$(denied_lines | tail -n 1)" \
    '{"task":"T12","event":"denied","role":"owner","what":"team-ask","why":"content-scan could not decide at owner"}'
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets, owner; could not decide at owner."
  # The contract takes both lines.
  run_bin -0 team-log --check
}

@test "a pass, a post on no open task and a refusal at arguments log nothing" {
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  scan 0 "hello" --task T12
  scan 2 "$(secret_for jwt)"
  AGENT_TEAM_TASK=T99 scan 2 "$(secret_for jwt)"
  AGENT_TEAM_TASK=not-a-task scan 2 "$(secret_for jwt)"
  scan 2 "$(secret_for jwt)" --task T404
  AGENT_TEAM_TASK=T12 run_bin -2 --separate-stderr lib/content-scan --what nothing <<<"x"
  AGENT_TEAM_TASK=T12 run_bin -2 --separate-stderr lib/content-scan --what team-post --task T1x <<<"x"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # A closed task is not placed either.
  jq -cn '{ts: "2026-01-02T00:00:00Z", task: "T12", event: "closed", outcome: "done"}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  scan 2 "$(secret_for jwt)" --task T12
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an append that fails says the refusal is not in the ledger, before the checks line, and still refuses" {
  local holder
  bash -c 'exec 9>>"$1" && flock -x 9 && exec sleep 30' _ "$TEAM_HOME/ledger.jsonl.lock" 3>&- &
  holder=$!
  until ! flock -n "$TEAM_HOME/ledger.jsonl.lock" true; do :; done
  scan 2 "$(secret_for slack-token)" --task T12
  kill "$holder"
  wait "$holder" || true
  assert_equal "$(tail -n 2 <<<"$stderr")" "content-scan: the refusal is not in the ledger (could not take the ledger's lock within 1s)
content-scan checks: arguments, input, secrets; refused at secrets:slack-token."
  assert_equal "$(denied_lines)" ""
}

@test "a failing jq could not decide at the check it was running, whatever its exit, even 2" {
  fails_on_call jq content-patterns.json
  scan 2 "hello"
  assert_contains "$stderr" "Blocked by content-scan: it failed with exit 5 before it could decide"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; could not decide at secrets."
  assert_equal "$(report)" '{"verdict":"undecided","checks":["arguments","input","secrets"],"at":"secrets"}'
  # A jq that exits 2, the guard's own refusal status, is still a failure, never a refusal.
  rm "$BATS_TEST_TMPDIR/stubs/jq"
  printf '#!/usr/bin/env bash\nexit 2\n' >"$BATS_TEST_TMPDIR/stubs/jq"
  chmod +x "$BATS_TEST_TMPDIR/stubs/jq"
  scan 2 "hello"
  assert_contains "$stderr" "Blocked by content-scan: it failed with exit 2 before it could decide"
  assert_equal "$(checks_line)" "content-scan checks: arguments, input, secrets; could not decide at secrets."
}

@test "a preference proposal's surface is taken, and its refusal is a denied event under it" {
  run_bin -0 --separate-stderr lib/content-scan --what team-preference <<<"Ask before a new dependency."
  AGENT_TEAM_ROLE=coordinator run_bin -2 --separate-stderr lib/content-scan --what team-preference \
    --task T12 <<<"$(secret_for github-token)"
  assert_equal "$(denied_lines)" \
    '{"task":"T12","event":"denied","role":"coordinator","what":"team-preference","why":"content-scan refused at secrets:github-token"}'
}

@test "a malformed command line could not decide at arguments, and an unreadable file at input" {
  local args
  for args in "" "--what" "--what team-posts" "--what team-post --task 12" "--what team-post --task T0" \
    "--what team-post extra" "--what team-post --file"; do
    # shellcheck disable=SC2086 # each case's words
    run_bin -2 --separate-stderr lib/content-scan $args <<<"x"
    assert_equal "$(checks_line)" "content-scan checks: arguments; could not decide at arguments."
  done
  for args in "$BATS_TEST_TMPDIR/missing" "$BATS_TEST_TMPDIR"; do
    scan 2 "x" --file "$args"
    assert_equal "$(head -n 1 <<<"$stderr")" \
      "Blocked: content-scan cannot read $args, which is not a readable regular file; a guard that cannot decide refuses, so post nothing and fix the call."
    assert_equal "$(checks_line)" "content-scan checks: arguments, input; could not decide at input."
  done
}

@test "--help documents both values files, their schemas, paths, the empty-list choice and what not to list" {
  run_bin -0 lib/content-scan --help
  assert_contains "$output" "Usage: content-scan --what <surface> [--task T<n>] [--file <path>]..."
  # shellcheck disable=SC2088 # the help's own words
  assert_contains "$output" "~/.config/agent-team/owner-details.json, mode 600"
  assert_contains "$output" '{"schema": "team-owner-details/1", "details": []}'
  assert_contains "$output" "projects/<project>/real-data-markers.json in the team home"
  assert_contains "$output" '{"schema": "team-real-data-markers/1", "markers": []}'
  assert_contains "$output" "team-secrets restore"
  assert_contains "$output" "an empty list is valid"
  assert_contains "$output" "such as the owner's chat user id that"
  assert_contains "$output" "the owner's details"
}

@test "the scanner, its checks and its patterns are guardrails of the team's own, not secrets files" {
  local path area pattern areas
  for path in bin/lib/content-scan bin/lib/content-scan.sh bin/lib/content-patterns.json; do
    areas=''
    while read -r area pattern; do
      if grep -Eiqx -e "$pattern" <<<"$path"; then areas+="${areas:+ }$area"; fi
    done < <(grep -v -e '^#' -e '^$' "$REPO_ROOT/bin/lib/guarded")
    assert_equal "$path: $areas" "$path: guardrails@own"
  done
}
