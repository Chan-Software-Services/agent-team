# shellcheck shell=bash
# A consult for the tests of what cites one, loaded with load helpers/consult after helpers/common.

# A consult the consultant's stop hook records (team hook consult-record), the packet of a choose
# consult with no task and a verdict that ranks A first: recorded_consult prints its ref.
recorded_consult() {
  local transcript=$BATS_TEST_TMPDIR/agent.jsonl packet verdict
  packet=$'Mode: choose\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. "records live in the team home" - CLAUDE.md\n'
  verdict=$'```verdict\nranking: A, B\nmargin: clear\nreason: the first is simpler\nweakest: one quote\n```\n'
  jq -nc --arg packet "$packet" '{type: "user", message: {role: "user", content: $packet}}' >"$transcript"
  jq -nc '{type: "assistant", message: {role: "assistant", model: "claude-opus-5-5", content: [{type: "text", text: "Done."}]}}' >>"$transcript"
  jq -nc --arg t "$transcript" --arg v "$verdict" '{session_id: "0a1b2c3d-4e5f-6789-abcd-ef0123456789", hook_event_name: "SubagentStop",
    agent_id: "a1b2c3", agent_type: "consultant", agent_transcript_path: $t, last_assistant_message: $v}' |
    AGENT_TEAM_ROLE=coordinator TEAM_HOME=$TEAM_HOME "$TEAM_CLI" hook consult-record
  TEAM_HOME=$TEAM_HOME "$TEAM_CLI" consult list --json | jq -r '.[0].reference'
}
