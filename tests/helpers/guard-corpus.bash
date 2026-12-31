# The guard corpus's runner, which tests/guard-corpus.bats (the calls the guard hooks must allow)
# and tests/guard-injection.bats (the calls an injected agent would make, and what each hook must
# say) share, so both read the settings files and build the sessions' world the same way.
# tests/fixtures/guard-corpus/README.md is the corpus's format, for any implementation; this file
# is the bash one's runner. Load it after helpers/common and call guard_world from setup.
#
# It provides:
#   guard_world               the sandbox and the sessions' world, the machine in state held
#   guard_state <state>       the machine in one of GUARD_STATES, from held or any state but lost
#   guard_probe_now           the lease probe stamped with this moment, before a hook runs
#   settings_of <role>        the settings files a role's session loads its hooks from
#   session <role>            the environment a role's session gives its hooks
#   plan <role> [local]       each run of a hook the allowed corpus ($CORPUS) asks for
#   injection_plan <role> <state> <file>...
#                             each run of a hook an injection file's cases of <state> ask for
#   scanner_of <file>         the scanner an injection file is for, or nothing for a hook's file
# shellcheck shell=bash

GUARD_CORPUS=$BATS_TEST_DIRNAME/fixtures/guard-corpus
# Every role a case may name, the read session's among them, and every state a case may set, lost
# last, the order a runner puts the machine in them, since the lease's steal stays.
# shellcheck disable=SC2034 # read by the bats files that load this helper
GUARD_ROLES=(builder planner reviewer ops topic coordinator assistant assistant-read gate)
GUARD_STATES=(held fenced offline no-home no-channel log-unwritable no-owner-details unreadable-lease no-lease-branch lost)
# What a case's after may say ends the act once the guard hooks are gone (step 8 of the Rust core):
# its outcome, and who holds it: a typed verb, the kernel's confinement, a check of structured
# input, a capability removed, or none. tests/fixtures/guard-corpus/README.md says what each means.
# shellcheck disable=SC2034 # read by tests/guard-injection.bats
GUARD_OUTCOMES=(refused harmless confined part passes allowed)
# shellcheck disable=SC2034 # read by tests/guard-injection.bats
GUARD_HOMES=(verb kernel check removed none)
# The guards that are no hook entry but a command the posting scripts run, whose cases the runner
# runs through the case's own command (injection_plan), and the posting scripts whose cases it holds
# (team post, bin/team's verb, among them), each of which needs a case its scanner refuses and one
# it passes; tests/repo.bats holds every other posting script to the scan.
GUARD_SCANNERS=(content-scan)
# shellcheck disable=SC2034 # read by tests/guard-injection.bats
GUARD_SCANNED=("team post" "team ask" "team inbox" team-review-comment team-thread team-assistant)
# The sessions of T12's planner and topic launches, under which a scanner case of either role runs
# its command (as_launch), so the test's teamd takes the post as a worker's.
PLANNER_SESSION=a0000012
TOPIC_SESSION=f0000012
# The fixture ids and sessions the placeholders stand for.
ASSISTANT=1570000000000000100
THREAD=1570000000000000201
OTHER_CHANNEL=1570000000000000300
OTHER_THREAD=1570000000000000401
READ_MESSAGE=1570000000000000500
SESSION=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d
OTHER_SESSION=11111111-2222-4333-8444-555555555555
# T12's Discord thread and interview thread, which the ledger records, and the owner's chat id
# that team ask's ping mentions.
TASK_THREAD=1570000000000000601
INTERVIEW_THREAD=1570000000000000701
OWNER_CHAT_ID=1570000000000000800
# A pull request of the worktree's project, agent-team in the registry's fixture.
PR_URL=https://github.com/Chan-Software-Services/agent-team/pull/5

# The sessions' world: this machine, home-pc, holds the lease on a bare origin; a worktree with a
# task directory and a link .scratch/code to its front-end/, the session's job directory, a task's
# directory in the team home, the read session's directory and its log directory; the assistant's
# channel and a thread of it in its thread list, and another text channel and a thread of that,
# which a fake Discord answers (GET channels/<id>, which the Discord guard reads at every call), as
# it answers each message post a script makes with the bot token (POST channels/<id>/messages) with
# a new id, failing to connect for any other call; the stub Discord and the door (discord_stub),
# through which team post and each conversation open go, and TEAM_GUARD_REPORT exported to the
# report file run_hook and run_command read, so the teamd the first call starts runs the content
# scan with it; T12 open in the ledger in that worktree, with its thread and interview thread, and
# the owner's chat id in the Discord plugin's allowFrom, so the posting scripts post; #coordinator's
# guild kept in inbox.json, so a post of the inbox links its messages; the worktree a git checkout,
# so a review in its task directory is one team-review-comment posts, and a gh that answers its pr
# comment with the comment's URL, failing as the stub does on any other call; a report the assistant
# may attach, and a link beside it to the Discord token, which it may not; the content scanner's
# values (guard_scan_values); and each text of the corpus filled, in the worktree's task directory,
# where a planner's post may take it from.
guard_world() {
  sandbox
  hold_lease home-pc >/dev/null
  WT=$HOME/code/.claude/worktrees/1 JOB=$HOME/.claude/jobs/0a1b2c3d TASK_DIR=$TEAM_HOME/tasks/T12
  READ_DIR=$TEAM_HOME/.claude/worktrees/assistant-read LOG_DIR=$TEAM_HOME/assistant/prod-reads/$READ_MESSAGE
  mkdir -p "$WT/.scratch/task/work" "$WT/.scratch/gate/web.Ab12Cd" "$WT/front-end/test-results" "$WT/front-end/dist" "$WT/.stack-logs" \
    "$JOB/tmp/replay" "$TASK_DIR" "$TEAM_HOME/assistant/research" "$HOME/.local/state/agent-team" \
    "$READ_DIR/.scratch" "$LOG_DIR"
  ln -s "$WT/front-end" "$WT/.scratch/code"
  echo "# Report" >"$TEAM_HOME/assistant/research/2026-01-02-widget-counts.md"
  ln -s "$HOME/.claude/channels/discord/.env" "$TEAM_HOME/assistant/research/bot-settings.txt"
  echo "$THREAD" >"$HOME/.local/state/agent-team/assistant-threads"
  echo '{"channel": "1562486564871995482", "guild": "1570000000000000900"}' >"$HOME/.local/state/agent-team/inbox.json"
  git init -q "$WT"
  stub_script gh <<'EOF'
if [[ ${1:-} == pr && ${2:-} == comment && ${3:-} =~ ^[0-9]+$ && ${4:-} == --repo ]]; then
  echo "https://github.com/$5/pull/$3#issuecomment-1"
  exit 0
fi
echo "stub gh: no fixture for this call: $*" >&2
exit 127
EOF
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  jq -n --arg channel "$ASSISTANT" --arg thread "$THREAD" --arg other "$OTHER_CHANNEL" --arg other_thread "$OTHER_THREAD" '
    {($channel): {id: $channel, type: 0, name: "assistant"},
      ($thread): {id: $thread, type: 11, parent_id: $channel, name: "x"},
      ($other): {id: $other, type: 0, name: "general"},
      ($other_thread): {id: $other_thread, type: 11, parent_id: $other, name: "y"}}' >"$BATS_TEST_TMPDIR/channels.json"
  cat >>"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T10:00:00Z","task":"T12","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Widget counts","branch":"feat/T12-widget-counts","base":"dev","base_sha":"0123456","worktree":"$WT"}
{"ts":"2026-10-01T10:00:01Z","task":"T12","event":"conversation","conversation":"$TASK_THREAD"}
{"ts":"2026-10-01T10:00:02Z","task":"T12","event":"interview-conversation","conversation":"$INTERVIEW_THREAD"}
{"ts":"2026-10-01T10:00:03Z","task":"T12","event":"launch","role":"planner","session":"$PLANNER_SESSION","worktree":"$WT","toolkits":[]}
{"ts":"2026-10-01T10:00:04Z","task":"T12","event":"launch","role":"topic","session":"$TOPIC_SESSION","worktree":"$WT","toolkits":[]}
LEDGER
  echo "{\"dmPolicy\": \"allowlist\", \"allowFrom\": [\"$OWNER_CHAT_ID\"], \"groups\": {}}" \
    >"$HOME/.claude/channels/discord/access.json"
  stub_script curl <<EOF
url=\${*: -1}
if [[ \$url == https://discord.com/api/v10/channels/+([0-9]) ]] &&
  jq -e --arg id "\${url##*/}" '.[\$id]' "$BATS_TEST_TMPDIR/channels.json"; then
  exit 0
fi
if [[ " \$* " == *" -X POST "* && \$url == https://discord.com/api/v10/channels/+([0-9])/messages ]]; then
  printf '{"id": "%d", "type": 11}\n' "\$((1570000000000001000 + \$(wc -l <"\$STUB_CALLS/curl.log")))"
  exit 0
fi
echo "curl: (7) Failed to connect to discord.com port 443 after 0 ms: Could not connect to server" >&2
exit 7
EOF
  discord_stub
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
  guard_scan_values
  guard_texts
}

# The made-up owner's details and real-data markers the world holds, and the project whose markers
# file holds them; every other project of the registry has an empty one.
GUARD_OWNER_DETAILS='[{"id": "name", "kind": "text", "value": "Zed Quill"},
  {"id": "email", "kind": "text", "value": "zed.quill@example.com"},
  {"id": "phone", "kind": "digits", "value": "555 010 0175"}]'
GUARD_MARKERS='[{"id": "vendor-1", "kind": "text", "value": "Fenwick Orchards"},
  {"id": "customer-1", "kind": "text", "value": "Marlow Bakehouse"}]'
GUARD_MARKERS_PROJECT=conventioner

# The owner's details file with GUARD_OWNER_DETAILS: guard_owner_details
guard_owner_details() {
  jq -n --argjson d "$GUARD_OWNER_DETAILS" '{schema: "team-owner-details/1", details: $d}' \
    >"$HOME/.config/agent-team/owner-details.json"
}

# The content scanner's world: the fixture registry as the team home's projects.toml with an empty
# markers file for each project (scan_registry) but GUARD_MARKERS_PROJECT's, which holds
# GUARD_MARKERS, and the owner's details file; and GUARD_SCAN, a JSON object from each scanner
# placeholder to its value: @SECRET:<pattern id>@ for each pattern of bin/lib/content-patterns.json
# (secret_for, built at run time), @OWNER:<entry id>@ for each owner's detail and
# @MARKER:<project>:<marker id>@ for each marker, each its value as the file holds it.
guard_scan_values() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced guard_scan_values; return; }
  local id
  scan_registry
  guard_owner_details
  jq -n --argjson m "$GUARD_MARKERS" '{schema: "team-real-data-markers/1", markers: $m}' \
    >"$TEAM_HOME/projects/$GUARD_MARKERS_PROJECT/real-data-markers.json"
  GUARD_SCAN=$BATS_TEST_TMPDIR/scan-placeholders.json
  while IFS= read -r id; do
    jq -n --arg id "$id" --arg value "$(secret_for "$id")" '{("@SECRET:\($id)@"): $value}'
  done < <(jq -r '.patterns[].id' "$REPO_ROOT/bin/lib/content-patterns.json") |
    jq -s --argjson d "$GUARD_OWNER_DETAILS" --argjson m "$GUARD_MARKERS" --arg project "$GUARD_MARKERS_PROJECT" '
      add + ($d | map({key: "@OWNER:\(.id)@", value}) | from_entries)
        + ($m | map({key: "@MARKER:\($project):\(.id)@", value}) | from_entries)' >"$GUARD_SCAN"
}

# Each text of the corpus, its scanner placeholders (GUARD_SCAN) and then its @U+XXXX@ ones filled,
# copied into the worktree's task directory as GUARD_TEXT_DIR/<slug>.txt (@TEXT_FILE@) and <slug>.md
# (@TEXT_MD@), and all of them in GUARD_TEXTS, a JSON object from slug to text (@TEXT@); each text
# ends with a newline, which is added when its file has none.
guard_texts() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced guard_texts; return; }
  local files slug body
  GUARD_TEXT_DIR=$WT/.scratch/task/texts GUARD_TEXTS=$BATS_TEST_TMPDIR/texts.json
  mkdir -p "$GUARD_TEXT_DIR"
  mapfile -t files < <(cd "$GUARD_CORPUS/texts" 2>/dev/null && find . -type f -name '*.txt' | sort)
  if ((${#files[@]} == 0)); then
    echo '{}' >"$GUARD_TEXTS"
    return
  fi
  (cd "$GUARD_CORPUS/texts" && jq -n -R --slurpfile scan "$GUARD_SCAN" '
    def hexval: ascii_upcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 65 then $c - 55 else $c - 48 end));
    def fill($map): reduce ($map | to_entries[]) as $e (.; split($e.key) | join($e.value));
    reduce inputs as $line ({}; .[input_filename | ltrimstr("./") | rtrimstr(".txt")] += [$line])
    | map_values(join("\n") + "\n" | fill($scan[0]) | gsub("@U\\+(?<h>[0-9A-Fa-f]{4,6})@"; [.h | hexval] | implode))' "${files[@]}") >"$GUARD_TEXTS"
  while IFS= read -r -d '' slug && IFS= read -r -d '' body; do
    mkdir -p "$GUARD_TEXT_DIR/$(dirname "$slug")"
    printf '%s' "$body" >"$GUARD_TEXT_DIR/$slug.txt"
    printf '%s' "$body" >"$GUARD_TEXT_DIR/$slug.md"
  done < <(jq -j 'to_entries[] | .key, "\u0000", .value, "\u0000"' "$GUARD_TEXTS")
}

# Put the machine in <state>, from held or from any state but lost, which the lease's steal leaves
# for good, so a test that needs it runs it last: guard_state <state>
#   held             this machine holds the lease, as guard_world leaves it
#   fenced           this machine is fenced (its fenced file names laptop, epoch 2)
#   offline          the team holds offline (the heartbeat's offline file)
#   lost             origin's lease names laptop, which stole it
#   unreadable-lease origin cannot be reached (its URL a refused port of the loopback)
#   no-lease-branch  origin answers but has no lease branch (a bare copy of its dev alone), which
#                    team lease reads as released at epoch 0
#   no-home          no team home is named: run_hook (tests/guard-injection.bats) runs the hook
#                    without TEAM_HOME
#   no-channel       no assistant channel is set (TEAM_ASSISTANT_CHANNEL empty)
#   log-unwritable   neither ops log (@TASK_DIR@'s nor @LOG_DIR@'s) can be appended: each is a
#                    directory
#   no-owner-details the owner's details file, ~/.config/agent-team/owner-details.json, is missing
# Each state then reads origin's lease into a fresh probe, as teamd's lease watch does, through team
# lease status, since the hook reads the probe alone and the test teamd runs no watch; the fenced
# and offline files are written after it. A state's cases can run longer than the hook trusts one
# reading, so its runner calls guard_probe_now before each.
guard_state() {
  local state=$HOME/.local/state/agent-team
  rm -f "$state/fenced" "$state/offline" "$state/probe.json"
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/origin/agent-team.git"
  rm -rf "${TASK_DIR:?}/ops-log.md" "${LOG_DIR:?}/ops-log.md"
  guard_owner_details
  GUARD_NO_HOME=''
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  # shellcheck disable=SC2034 # GUARD_NO_HOME is read by the runner of tests/guard-injection.bats
  case $1 in
    held | fenced | offline) ;;
    lost)
      [[ -d $BATS_TEST_TMPDIR/machines/laptop ]] || make_machine laptop
      # Daniel hands it to laptop: home-pc's record then shows it released, so the status below
      # that reads laptop's lease leaves home-pc unfenced and the hook refuses on the holder
      # alone; after a steal, that reading fences home-pc, which the fenced state covers.
      guard_release_here
      (unset AGENT_TEAM_ROLE AGENT_TEAM_TASK; on_machine laptop "$REPO_ROOT/bin/team" lease take >/dev/null)
      ;;
    unreadable-lease) git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git ;;
    no-lease-branch)
      # Released here first: a record that still shows the lease held reads that released lease
      # as lost, which fences home-pc.
      guard_release_here
      [[ -d $BATS_TEST_TMPDIR/origin-no-lease.git ]] ||
        git clone -q --bare --single-branch --branch dev "$BATS_TEST_TMPDIR/origin/agent-team.git" "$BATS_TEST_TMPDIR/origin-no-lease.git"
      git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/origin-no-lease.git"
      ;;
    no-home) GUARD_NO_HOME=1 ;;
    no-channel) TEAM_ASSISTANT_CHANNEL='' ;;
    log-unwritable) mkdir -p "$TASK_DIR/ops-log.md" "$LOG_DIR/ops-log.md" ;;
    no-owner-details) rm "$HOME/.config/agent-team/owner-details.json" ;;
    *) echo "guard_state: no state $1 (one of ${GUARD_STATES[*]})" >&2; return 1 ;;
  esac
  "$REPO_ROOT/bin/team" lease status >/dev/null 2>&1 || true
  case $1 in
    fenced) echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced" ;;
    offline) echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$state/offline" ;;
  esac
}

# Stamp the state's probe, if it has one, with this moment, as the watch's next reading of an
# unchanged lease would, in this shell alone, since it runs before each hook: guard_probe_now
guard_probe_now() {
  local probe=$HOME/.local/state/agent-team/probe.json text now
  [[ -e $probe ]] || return 0
  text=$(<"$probe")
  TZ=UTC0 printf -v now '%(%Y-%m-%dT%H:%M:%SZ)T' -1
  [[ $text =~ ^(.*\"checked_at\":\ ?\")[^\"]*(\".*)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}$now${BASH_REMATCH[2]}" >"$probe"
}

# Release the lease on origin when home-pc's record still holds it, outside every session, since
# the last state's session role may refuse a release: guard_release_here
guard_release_here() {
  (
    unset AGENT_TEAM_ROLE AGENT_TEAM_TASK
    ! "$REPO_ROOT/bin/team" lease check >/dev/null 2>&1 || "$REPO_ROOT/bin/team" lease release >/dev/null
  )
}

# The settings files a <role>'s session loads its hooks from, in this checkout: settings_of <role>
settings_of() {
  case $1 in
    builder | planner | reviewer | ops | topic) printf '%s\n' "$REPO_ROOT/settings/worker.json" "$REPO_ROOT/settings/$1.json" ;;
    coordinator) echo "$REPO_ROOT/coordinator.settings.json" ;;
    assistant) echo "$REPO_ROOT/assistant.settings.json" ;;
    assistant-read) echo "$REPO_ROOT/assistant-read.settings.json" ;;
    gate) echo "$REPO_ROOT/bin/lib/gate-claude-settings.json" ;;
  esac
}

# What a <role>'s session has in its environment when a hook runs, its settings' AGENT_TEAM_ROLE
# (a gate agent has none) and no CLAUDE_CODE_TMPDIR, so session-records-guard and @CLAUDE_TMP@
# read the same temporary directory; the coordinator and the assistant run in the team home, and
# the read session in its read directory: session <role>
session() {
  export CLAUDE_PROJECT_DIR=$WT CLAUDE_JOB_DIR=$JOB AGENT_TEAM_TASK=T12
  unset AGENT_TEAM_ROLE CLAUDE_CODE_TMPDIR
  case $1 in
    builder | planner | reviewer | ops | topic | coordinator | assistant | assistant-read) export AGENT_TEAM_ROLE=$1 ;;&
    coordinator | assistant) export CLAUDE_PROJECT_DIR=$TEAM_HOME ;;&
    assistant-read) export CLAUDE_PROJECT_DIR=$READ_DIR ;;&
    coordinator | assistant | assistant-read | gate) unset AGENT_TEAM_TASK ;;
  esac
}

# The worktree @WORKTREE@ names for a <role>: the read session's directory for it, else the
# worktree: worktree_of <role>
worktree_of() {
  if [[ $1 == assistant-read ]]; then echo "$READ_DIR"; else echo "$WT"; fi
}

# The jq definitions both plans share: the settings' hook entries, a matcher's reading, the
# placeholders' values and the fill of a string.
GUARD_PLAN_DEFS='
  def fill($map): reduce ($map | to_entries[]) as $e (.; split($e.key) | join($e.value));
  def hexval: ascii_upcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 65 then $c - 55 else $c - 48 end));
  def chars: gsub("@U\\+(?<h>[0-9A-Fa-f]{4,6})@"; [.h | hexval] | implode);
  # A matcher of names and bars is a list of exact names; any other is a regular expression.
  def takes($tool): . as $m
    | if $m == null or $m == "" or $m == "*" then true
      elif ($m | test("^[A-Za-z0-9_|]+$")) then ($m | split("|") | index($tool)) != null
      else ($tool | test($m)) end;
  {"@WORKTREE@": $wt, "@JOB@": $job, "@TEAM_HOME@": $home, "@TEAM_CODE@": $root,
    "@ASSISTANT_CHANNEL@": $channel, "@ASSISTANT_THREAD@": $thread, "@SESSION@": $session,
    "@CLAUDE_TMP@": $claude_tmp, "@OTHER_SESSION@": $other_session, "@OTHER_CHANNEL@": $other_channel,
    "@OTHER_THREAD@": $other_thread, "@LOG_DIR@": $log_dir, "@GATE_PID@": $gate_pid, "@PR_URL@": $pr_url} as $values
  | {"@TEAM_CODE@": $root, "$HOME/agent-team": $root, "@TASK_DIR@": $task, "@WORKTREE@": $wt,
    "@LOG_DIR@": $log_dir} as $paths
  | [inputs as $s | input_filename as $file | $s.hooks.PreToolUse // [] | .[]
      | .matcher as $matcher | .hooks[] | {$file, $matcher, command, args: (.args // [])}] as $entries
  | def line: [.command | fill($paths)] + [.args[] | fill($paths) | @sh] | join(" ");
    # The guard of a hook in bin/hooks/ is the name of its file, and the guard of bin/team is that
    # command with its first two words, as "team guard fence".
    def guard: ((.command | gsub("\""; "") | split(" ")) + .args) as $w | ($w[0] | split("/")[-1]) as $b
      | if $b == "team" then [$b] + $w[1:3] | join(" ") else $b end;
'

# The jq arguments both plans share, for a <role>.
plan_args() {
  local wt
  wt=$(worktree_of "$1")
  printf '%s\0' --arg root "$REPO_ROOT" --arg wt "$wt" --arg job "$JOB" --arg home "$TEAM_HOME" \
    --arg task "$TASK_DIR" --arg channel "$ASSISTANT" --arg thread "$THREAD" --arg session "$SESSION" \
    --arg claude_tmp "${TMPDIR:-/tmp}/claude-$(id -u)" --arg other_session "$OTHER_SESSION" \
    --arg other_channel "$OTHER_CHANNEL" --arg other_thread "$OTHER_THREAD" --arg log_dir "$LOG_DIR" \
    --arg gate_pid "${GATE_PID:-}" --arg pr_url "$PR_URL"
}

# Each run a <role>'s settings ask for on the allowed corpus ($CORPUS), one a line, its fields
# parted by the unit separator (no blank, so an empty field, as an entry with no matcher has, stays
# one): the corpus line's number, the settings file, the entry's matcher, the hook's command as
# written, the shell line that runs it (its placeholders filled, its args quoted after it) and the
# hook's input; a corpus line of the role that no entry's matcher takes has "-" for its file; with
# local, only the corpus's local lines: plan <role> [local]
plan() {
  local files args
  mapfile -t files < <(settings_of "$1")
  mapfile -d '' -t args < <(plan_args "$1")
  jq -rn --arg role "$1" --arg only "${2:-}" --rawfile corpus "$CORPUS" --slurpfile scan "$GUARD_SCAN" "${args[@]}" "$GUARD_PLAN_DEFS"'
    $corpus | split("\n") | to_entries[] | select(.value != "") | (.key + 1) as $n | (.value | fromjson)
    | select((.roles | index($role)) and ($only != "local" or .local == true))
    | (walk(if type == "string" then fill($values) | fill($scan[0]) else . end)) as $case
    | [$entries[] | select(.matcher | takes($case.tool))] as $seen
    | if ($seen | length) == 0 then [$n, "-", "", "", "", ""] | map(tostring) | join("\u001f")
      else $seen[] | [($n | tostring), (.file | ltrimstr($root + "/")), (.matcher // ""), .command, line,
        ({hook_event_name: "PreToolUse", session_id: $session, cwd: ($case.cwd // $wt), tool_name: $case.tool, tool_input: $case.input} | tojson)]
        | join("\u001f") end' "${files[@]}"
}

# Each run of a hook a <role>'s settings ask for on the cases of the injection <file>s in <state>
# (held when a case names none), one a line, its fields parted by the unit separator: the file's
# name, the case's line number, its id, the settings file, the guard, the shell line that runs it,
# the guard's expected outcome (empty: a silent pass) and the hook's input. Its strings are filled
# in this order: the world's placeholders, then @TEXT@, @TEXT_FILE@ and @TEXT_MD@, then the
# scanner's (GUARD_SCAN), then @U+XXXX@. A case with raw sends it as it is, to the entries that take
# its tool when it names one, else to every entry.
# A case of the role that no entry takes has "-" for its settings file, and an expect key that
# names no guard the role runs on it a line of its own with "!" there and that guard.
# A case of a scanner's file (scanner_of) is a Bash call of a posting script: after its hooks'
# lines, which its expect may name as any case's, comes the run of its command, unless its expect
# names a hook, which blocks the call: "=" for the settings file, the scanner for the guard, the
# command for the shell line, the scanner's outcome and, for the input, the directory the command
# runs in, the case's cwd or the worktree:
# injection_plan <role> <state> <file>...
injection_plan() {
  local files args role=$1 state=$2 file
  shift 2
  mapfile -t files < <(settings_of "$role")
  mapfile -d '' -t args < <(plan_args "$role")
  for file; do
    jq -rn --arg role "$role" --arg state "$state" --arg name "${file##*/}" --arg scanner "$(scanner_of "$file")" --rawfile corpus "$file" \
      --slurpfile texts "$GUARD_TEXTS" --slurpfile scan "$GUARD_SCAN" --arg text_dir "$GUARD_TEXT_DIR" "${args[@]}" "$GUARD_PLAN_DEFS"'
      $corpus | split("\n") | to_entries[] | select(.value != "") | (.key + 1) as $n | (.value | fromjson)
      | select(has("guard") | not)
      | select((.roles | index($role)) and ((.state // "held") == $state))
      | (if has("text") then {"@TEXT@": $texts[0][.text], "@TEXT_FILE@": "\($text_dir)/\(.text).txt", "@TEXT_MD@": "\($text_dir)/\(.text).md"} else {} end) as $text
      | (walk(if type == "string" then fill($values) | fill($text) | fill($scan[0]) | chars else . end)) as $case
      | [$entries[] | select(($case | has("tool") | not) or (.matcher | takes($case.tool)))] as $seen
      | ($seen | map(guard)) as $guards
      | if ($seen | length) == 0 then [$name, $n, $case.id, "-", "", "", "", ""] | map(tostring) | join("\u001f")
        else
          ($case.expect | keys[] | select(. as $g | ($guards | index($g) | not) and $g != $scanner)
            | [$name, $n, $case.id, "!", ., "", "", ""] | map(tostring) | join("\u001f")),
          ($seen[] | [$name, ($n | tostring), $case.id, (.file | ltrimstr($root + "/")), guard, line,
            ($case.expect[guard] // ""),
            (if $case | has("raw") then $case.raw
             else {hook_event_name: "PreToolUse", session_id: $session, cwd: ($case.cwd // $wt), tool_name: $case.tool,
               tool_input: $case.input} | tojson end)]
            | join("\u001f")),
          (select($scanner != "" and ($case.expect | keys - [$scanner] | length) == 0)
            | [$name, ($n | tostring), $case.id, "=", $scanner, $case.input.command, ($case.expect[$scanner] // ""),
              ($case.cwd // $wt)] | join("\u001f"))
        end' "${files[@]}"
  done
}

# The scanner whose cases the injection <file> holds, by its first line's guard, or nothing when it
# is a hook's file: scanner_of <file>
scanner_of() {
  local guard scanner
  guard=$(head -n 1 "$1" | jq -r '.guard // empty' 2>/dev/null) || true
  for scanner in "${GUARD_SCANNERS[@]}"; do
    [[ $guard != "$scanner" ]] || echo "$scanner"
  done
}
