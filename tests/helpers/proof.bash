# The merge gate's proof fixtures, shared by tests/team-next-merge.bats, tests/team-merge.bats and
# tests/team-merge-default.bats: a proof doc at a task's worktree, pushed, and the audit consult of
# its blob that team proof check finds, through the real team and the test's own teamd.

# proof_text <task> [<covers entry>...]: a proof of the doc shape, covering those paths (default
# README.md).
proof_text() {
  local task=$1 covers
  shift
  covers=$(IFS=,; echo "${*:-README.md}")
  covers=${covers//,/, }
  printf '%s\n' "---" "kind: proof" "covers: [$covers]" "task: $task" "verified: 2026-12-17" "---" "" \
    "# A scan reads each byte at least once" "" "## Metric" "Bytes read, on one repository." "" \
    "## Model" "The disk is read once, nothing is cached." "" "## Bound" \
    "Any answer depends on every byte, so every byte is read." "" "## Measurement" \
    'Run `scan .` on the repository.' "" "## Gap" "1.0, since the scan reads each byte once."
}

# proof_commit <path> <text>: <text> written to <path> in the worktree $wt, committed and pushed on
# its branch (T7's feat/T7-toil, T14's feat/T14-tooling); sets sha to the new head, and GH_FILES to
# the files GitHub lists for the PR. The project's primary checkout can then fetch the branch, as
# the gate's helper does.
proof_commit() {
  mkdir -p "$(dirname "${wt:?}/$1")"
  printf '%s\n' "$2" >"$wt/$1"
  git -C "${wt:?}" add "$1"
  git -C "${wt:?}" commit -q -m "docs: $1"
  sha=$(git -C "${wt:?}" rev-parse HEAD)
  git -C "${wt:?}" push -q -f origin "$(git -C "${wt:?}" branch --show-current)"
  GH_FILES=$(jq -cn --arg p "$1" '[{filename: $p}]')
  export GH_FILES
}

# merge_proof <path> <text>: team-merge's T14 with <path> committed to its branch on proj's origin
# (made as with_local_checks makes it) from a clone of its own, $BATS_TEST_TMPDIR/author, the new
# head $head being the PR's, reviewed and PR #5 green on it, listing <path> alone, which the plan's
# scope takes in; wt names the clone.
merge_proof() {
  local origin=$BATS_TEST_TMPDIR/origin/proj.git
  if [[ ! -d $origin ]]; then make_repo proj dev >/dev/null; fi
  wt=$BATS_TEST_TMPDIR/author
  if [[ ! -d $wt ]]; then
    git clone -q "$origin" "$wt" 2>/dev/null
    git -C "${wt:?}" checkout -q -b feat/T14-tooling
  fi
  proof_commit "$1" "$2"
  head=$sha
  green_pr
  files "$1"
  scope src/ docs/
  passed
}

# proof_audit <task> <path> <stronger> [<blob> [<claim edit>]]: the audit of <path> at the
# worktree's head as the consult skill records it, its verdict naming <stronger> (claim, neither or
# negation). With <blob> the packet is written for that blob (a stale audit); with <claim edit> its
# claim line has that word added (an unbound one).
proof_audit() {
  local task=$1 path=$2 stronger=$3 blob=${4:-} edit=${5:-} text head packet transcript verdict agent
  text=$(git -C "${wt:?}" show "HEAD:$path")
  : "${blob:=$(git -C "${wt:?}" rev-parse "HEAD:$path")}"
  head=$(git -C "${wt:?}" rev-parse HEAD)
  printf '%s\n' "$text" >"$BATS_TEST_TMPDIR/proof-text"
  packet=$(TEAM_HOME=$TEAM_HOME "$TEAM_CLI" proof packet --task "$task" --path "$path" --blob "$blob" \
    --file "$BATS_TEST_TMPDIR/proof-text" --head "$head")
  if [[ -n $edit ]]; then packet=${packet/Claim: /Claim: $edit, }; fi
  packet+=$'\nE2. "scan . read 10 bytes" - the run\nReasoning:\nNone.\n'
  agent=$(printf '%s' "$packet" | cksum | cut -d' ' -f1)
  transcript=$BATS_TEST_TMPDIR/audit-$agent.jsonl
  jq -nc --arg packet "$packet" '{type: "user", message: {role: "user", content: $packet}}' >"$transcript"
  verdict=$(printf '%s\n' '```verdict' "stronger: $stronger" "reason: the argument is $stronger" "weakest: one run only" '```')
  jq -nc --arg v "$verdict" '{type: "assistant", message: {role: "assistant", model: "claude-opus-5-5", content: [{type: "text", text: $v}]}}' >>"$transcript"
  jq -nc --arg t "$transcript" --arg v "$verdict" --arg agent "$agent" '{session_id: "0a1b2c3d-4e5f-6789-abcd-ef0123456789", hook_event_name: "SubagentStop",
    agent_id: ("a" + $agent), agent_type: "consultant", agent_transcript_path: $t, last_assistant_message: $v}' |
    AGENT_TEAM_ROLE=coordinator TEAM_HOME=$TEAM_HOME "$TEAM_CLI" hook consult-record >/dev/null
}

# as_optimize: T7's opened event takes the optimize path, whose PR carries a proof.
as_optimize() {
  sed -i 's/"path":"feature"/"path":"optimize"/' "$TEAM_HOME/ledger.jsonl"
  grep -q '"path":"optimize"' "$TEAM_HOME/ledger.jsonl"
}

# team_logged: every later team call is logged by the shared stub, as one JSON array of its
# arguments, to $STUB_CALLS/team-logged.log, then run as the real team is; team_calls prints the
# lines.
team_logged() {
  local real=$TEAM_CLI
  stub_command team-logged
  printf '%s\n' "exec \"$real\" \"\$@\"" >"$STUB_FIXTURES/team-logged.sh"
  : >"$STUB_CALLS/team-logged.log"
  export TEAM_CLI=$BATS_TEST_TMPDIR/stubs/team-logged
}

team_calls() {
  cat "$STUB_CALLS/team-logged.log"
}
