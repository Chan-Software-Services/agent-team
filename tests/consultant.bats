#!/usr/bin/env bats
# The consultant's definition and the consult skill under claude/: the definition's frontmatter (a
# tool-less subagent with no instruction files, whose Stop hook records the consult), its prompt's
# points and the verdict block's form, the skill's sections in order, and each packet example of
# the skill recorded by the hook with no packet refusal.

load helpers/common

AGENT=$BATS_TEST_DIRNAME/../claude/agents/consultant.md
SKILL=$BATS_TEST_DIRNAME/../claude/skills/consult/SKILL.md

setup() {
  sandbox
  cp "$REPO_ROOT/tests/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"x","branch":"feat/T7-x","base":"dev","base_sha":"0123456","worktree":"/w/7"}
LEDGER
  make_team_home home-pc >/dev/null
}

# A file's frontmatter, the lines between its first two --- lines, or its body, the lines after.
frontmatter() { awk '/^---$/ { n++; next } n == 1' "$1"; }
body() { awk '/^---$/ && n < 2 { n++; next } n >= 2' "$1"; }

# The skill's nth fenced block with the info string $1, counting from 1.
fenced() {
  awk -v info="$1" -v want="$2" '
    $0 == "```" info { n++; on = (n == want); next }
    /^```/ { on = 0 }
    on' "$SKILL"
}

# The consult the consultant's stop hook records from packet $1 and verdict $2 (team hook
# consult-record), run as the coordinator does; prints the consult's outcome line.
record() {
  local transcript=$BATS_TEST_TMPDIR/agent.jsonl
  jq -nc --arg packet "$1" '{type: "user", message: {role: "user", content: $packet}}' >"$transcript"
  jq -nc '{type: "assistant", message: {role: "assistant", model: "claude-opus-5-5", content: [{type: "text", text: "Done."}]}}' >>"$transcript"
  jq -nc --arg t "$transcript" --arg v "$2" '{session_id: "0a1b2c3d-4e5f-6789-abcd-ef0123456789", hook_event_name: "SubagentStop",
    agent_id: "a1b2c3", agent_type: "consultant", agent_transcript_path: $t, last_assistant_message: $v}' |
    AGENT_TEAM_ROLE=coordinator TEAM_HOME=$TEAM_HOME "$TEAM_CLI" hook consult-record
  TEAM_HOME=$TEAM_HOME "$TEAM_CLI" consult list --json | jq -r '.[0].outcome'
}

# The same, for a consultant of a background session: it ends by calling the harness's hand-back
# tool with the verdict as its report, and the stop event's last message is empty.
record_handback() {
  local transcript=$BATS_TEST_TMPDIR/agent.jsonl
  jq -nc --arg packet "$1" '{type: "user", message: {role: "user", content: $packet}}' >"$transcript"
  jq -nc --arg v "$2" '{type: "assistant", message: {role: "assistant", model: "claude-opus-5-5", content: [{type: "tool_use", id: "h1", name: "SubagentHandback", input: {message: $v, kind: "report"}}]}}' >>"$transcript"
  jq -nc '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: "h1", content: "sent"}]}}' >>"$transcript"
  jq -nc --arg t "$transcript" '{session_id: "0a1b2c3d-4e5f-6789-abcd-ef0123456789", hook_event_name: "SubagentStop",
    agent_id: "a1b2c3", agent_type: "consultant", agent_transcript_path: $t, last_assistant_message: ""}' |
    AGENT_TEAM_ROLE=coordinator TEAM_HOME=$TEAM_HOME "$TEAM_CLI" hook consult-record
  TEAM_HOME=$TEAM_HOME "$TEAM_CLI" consult list --json | jq -r '.[0].outcome'
}

@test "the definition is a tool-less subagent with no instruction files, a Stop hook recording the consult" {
  fm=$(frontmatter "$AGENT")
  [ "$(printf '%s\n' "$fm" | grep -c '^name: consultant$')" = 1 ]
  printf '%s\n' "$fm" | grep -qx 'tools: \[\]'
  printf '%s\n' "$fm" | grep -qx 'omitClaudeMd: true'
  printf '%s\n' "$fm" | grep -qx 'model: @MODEL@'
  printf '%s\n' "$fm" | grep -qx 'effort: @EFFORT@'
  printf '%s\n' "$fm" | grep -q '^description: .'
  hook=$(printf '%s\n' "$fm" | sed -n '/^hooks:$/,$p')
  printf '%s\n' "$hook" | grep -qx '  Stop:'
  printf '%s\n' "$hook" | grep -qx '        - type: command'
  printf '%s\n' "$hook" | grep -qx '          command: "@TEAM_CODE@/bin/team"'
  printf '%s\n' "$hook" | grep -qx '          args: \[hook, consult-record\]'
}

@test "the definition's body holds none of the placeholders team-config renders" {
  run ! grep -E '@(MODEL|EFFORT|TEAM_CODE)@' <(body "$AGENT")
}

@test "the prompt carries each point of decision 32" {
  b=$(body "$AGENT")
  for point in \
    'Judge the packet alone' \
    'rank every option' \
    'judging each option on its own' \
    'order the options come in carries no meaning' \
    'weigh the claim and the negation side by side' \
    '`direct`, `indirect`, `anecdotal` or `none`, with one line why' \
    'weakest premise' \
    'evidence that would flip your verdict' \
    'loaded wording' \
    'findings first, with no praise' \
    'one fenced block whose info string is `verdict`'; do
    printf '%s\n' "$b" | grep -qF -- "$point" || { echo "missing: $point"; return 1; }
  done
}

@test "the prompt's verdict blocks have decision 9's keys and values" {
  choose=$(awk '/^```verdict$/ { n++; on = (n == 1); next } /^```$/ { on = 0 } on' "$AGENT")
  audit=$(awk '/^```verdict$/ { n++; on = (n == 2); next } /^```$/ { on = 0 } on' "$AGENT")
  assert_equal "$choose" "ranking: B, A, C
margin: clear
reason: <one line>
weakest: <one line>
version: @VERSION@"
  assert_equal "$audit" "stronger: claim
reason: <one line>
weakest: <one line>
version: @VERSION@"
  grep -qF '`margin` is `clear` or `close`.' "$AGENT"
  grep -qF '`stronger` is `claim`, `negation` or `neither`.' "$AGENT"
}

@test "the skill's frontmatter names consult and has a description" {
  fm=$(frontmatter "$SKILL")
  printf '%s\n' "$fm" | grep -qx 'name: consult'
  printf '%s\n' "$fm" | grep -q '^description: .'
}

@test "the skill's sections are decision 35's, in its order" {
  run grep '^## ' "$SKILL"
  assert_equal "$output" "## When
## Choose or audit
## Write the packet
## Call the consultant
## Read the result
## Cite it
## Act on it
## \"Are you sure?\""
}

@test "the skill names the list command, the citing line and the call's form" {
  grep -qF '`team consult list --mine`' "$SKILL"
  grep -qF '`Consult: <ref> recommends <label>`' "$SKILL"
  grep -qF '`subagent_type: consultant`' "$SKILL"
  grep -qF 'a plan for approval' "$SKILL"
  grep -qF 'The plan of T<n>' "$SKILL"
}

@test "the skill's choose packet is recorded with a verdict, no packet refusal" {
  packet=$(fenced packet 1)
  [ -n "$packet" ]
  run -0 record "$packet"$'\n' $'```verdict\nranking: A, B, C\nmargin: clear\nreason: r\nweakest: w\n```\n'
  echo "$output" | grep -qx recorded || { echo "got: $output"; return 1; }
}

@test "the skill's audit packet is recorded with a verdict, no packet refusal" {
  packet=$(fenced packet 2)
  [ -n "$packet" ]
  run -0 record "$packet"$'\n' $'```verdict\nstronger: claim\nreason: r\nweakest: w\n```\n'
  echo "$output" | grep -qx recorded || { echo "got: $output"; return 1; }
}

@test "the skill's packet for a question to Daniel is recorded with a verdict, no packet refusal" {
  packet=$(fenced packet 3)
  [ -n "$packet" ]
  run -0 record "$packet"$'\n' $'```verdict\nranking: B, A\nmargin: clear\nreason: r\nweakest: w\ndaniel: no\nreplaces: none\nrests: D1, P3\nversion: 0123456789ab\n```\n'
  echo "$output" | grep -qx recorded || { echo "got: $output"; return 1; }
}

@test "a background consultant that ends in a hand-back call is recorded from the report it handed back" {
  packet=$(fenced packet 1)
  [ -n "$packet" ]
  run -0 record_handback "$packet"$'\n' $'```verdict\nranking: A, B, C\nmargin: clear\nreason: r\nweakest: w\n```\n'
  echo "$output" | grep -qx recorded || { echo "got: $output"; return 1; }
}
