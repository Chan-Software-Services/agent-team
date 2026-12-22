#!/usr/bin/env bats
# The assistant's skills plugin (plugins/assistant-skills): its manifest and its skills, day, walk
# and zone, as Claude Code is given them (frontmatter, steps in order, the commands each step runs,
# checked against bin/'s and team's --help), the role sections each points at and copies no line of,
# the commands the assistant's guard refuses, their prose rules, and team-load-check failing a
# worker that sees the plugin.
load helpers/common

setup() {
  sandbox
  plugin=$REPO_ROOT/plugins/assistant-skills
  walk=$plugin/skills/walk/SKILL.md
  day=$plugin/skills/day/SKILL.md
  zone=$plugin/skills/zone/SKILL.md
  skills=("$walk" "$day" "$zone")
  role=$REPO_ROOT/roles/assistant.md
}

# The role's lines under its "## <heading>", up to the next heading, blank lines dropped.
role_section() {
  awk -v h="## $1" '$0 == h { on = 1; next } /^## / { on = 0 } on && NF' "$role"
}

# The code spans of the skill file $1, one per line, without their backticks.
code_spans() {
  grep -oE '`[^`]+`' "$1" | tr -d '`'
}

# The lines of skill file $1's step named $2, from its numbered bold line to the next step or
# heading.
step() {
  awk -v s="$2" '$0 ~ ("^[0-9]+\\. \\*\\*" s "\\.\\*\\*") { on = 1; print; next }
    /^[0-9]+\. \*\*|^## / { on = 0 } on' "$1"
}

# The names of skill file $1's numbered bold steps, comma-joined.
step_names() {
  grep -oE '^[0-9]+\. \*\*[A-Za-z ]+\.\*\*' "$1" | sed -E 's/^[0-9]+\. \*\*(.*)\.\*\*$/\1/' | paste -sd ,
}

# The description of skill file $1, its frontmatter checked: named $2, one description line, and
# neither invoker turned off. Sets the caller's `description` to it.
frontmatter() {
  assert_equal "$(sed -n 1p "$1")" ---
  assert_equal "$(sed -n 2p "$1")" "name: $2"
  assert_equal "$(awk 'NR > 1 && /^---$/ { print NR; exit }' "$1")" 4
  if grep -nE '^(disable-model-invocation|user-invocable):' "$1"; then
    echo "the $2 skill turns an invoker off" >&2
    return 1
  fi
  description=$(sed -n '3s/^description: //p' "$1")
  [[ -n $description ]]
  # One plain YAML value, which a ": " would end.
  [[ $description != *": "* ]]
}

# Fails when the skill file $1 lacks one of the code spans that follow it.
holds_spans() {
  local file=$1 spans span missing=()
  shift
  spans=$(code_spans "$file")
  for span in "$@"; do
    grep -qxF -- "$span" <<<"$spans" || missing+=("$span")
  done
  assert_equal "$(printf '%s\n' "${missing[@]}")" ""
}

@test "the manifest is named assistant-skills, takes ./skills/, and names bin/claude-assistant as its loader" {
  local manifest=$plugin/.claude-plugin/plugin.json
  assert_equal "$(jq -r .name "$manifest")" assistant-skills
  assert_equal "$(jq -r .version "$manifest")" 1.0.0
  assert_equal "$(jq -r .skills "$manifest")" ./skills/
  jq -r .description "$manifest" | grep -qF 'Loaded only by bin/claude-assistant.'
}

@test "skills/ holds day, walk and zone, walk's frontmatter named walk with a trigger description and both invokers left on" {
  assert_equal "$(cd "$plugin/skills" && find . -mindepth 1 -maxdepth 1 -printf '%P\n' | sort | paste -sd ' ')" 'day walk zone'
  local description
  frontmatter "$walk" walk
  assert_contains "$description" /walk
  assert_contains "$description" "walk me through what's waiting"
}

@test "the day skill's frontmatter is named day and triggers on the list, an add, a done and the 3-day question" {
  local description word
  frontmatter "$day" day
  for word in "day's list" to-dos add 'done' "3-day question" "keep, drop or a date"; do
    assert_contains "$description" "$word"
  done
}

@test "the zone skill's frontmatter is named zone and triggers on a move, travel and seeing or changing the zone" {
  local description word
  frontmatter "$zone" zone
  for word in moved travel "see or change their zone"; do
    assert_contains "$description" "$word"
  done
}

@test "its first sentence says the walk goes through what waits on Daniel, apart from a manual QC walk" {
  local first
  first=$(awk '/^# Walk$/ { on = 1; next } on && NF { print; exit }' "$walk")
  assert_contains "$first" 'Daniel through every item waiting on them'
  assert_contains "$first" 'no manual QC walk'
}

@test "its numbered bold steps are, in order, Sync, Collect, Order, Present, Route and Track" {
  local steps
  steps=$(grep -oE '^[0-9]+\. \*\*[A-Za-z ]+\.\*\*' "$walk" | sed -E 's/^[0-9]+\. \*\*(.*)\.\*\*$/\1/' | paste -sd ,)
  assert_equal "$steps" Sync,Collect,Order,Present,Route,Track
  assert_equal "$(grep -oE '^[0-9]+\.' "$walk" | paste -sd ' ')" '1. 2. 3. 4. 5. 6.'
}

@test "the steps hold the commands and fields the spec gives them, and the Order step's fallback" {
  local span spans missing=()
  spans=$(code_spans "$walk")
  for span in 'team-snapshot --json' 'team-state T<n> --json' 'team-current reconcile' \
    "team-assistant thread \"Walk: <n> items waiting on you\" --from <Daniel's message id>" \
    'team-assistant send decision' '--daniel <their message id>' \
    "--channel <the walk's thread id>" 'team-assistant show H<n>' \
    "team owe add - \"the summary of a walk of <n> waiting items (<their short names>)\" --where <the walk's thread id> --review" \
    "team owe add T<n> \"Tell Daniel what H<n> (<item>) became\" --where <the walk's thread id> --until \"handoff H<n> answered\"" \
    'team owe done' 'team-assistant thread --close' 'ASSISTANT H<n> decision' \
    'team inbox --json' merge-ready pending_asks pr.state pr.merge_authority.words[0].facts.approval.ts unblocks interview walk fetch_messages; do
    grep -qF -- "$span" <<<"$spans" || missing+=("$span")
  done
  assert_equal "$(printf '%s\n' "${missing[@]}")" ""
  grep -qxF "   When \`team inbox --json\` fails, the coordinator's items go oldest first." "$walk"
  grep -qF "one hand-off per message of Daniel's: a message answering items of two tasks is one hand-off" "$walk"
  grep -qF "A hand-off's body leaves out every item whose answer is one of those words" "$walk"
  grep -qF 'closes the items of both lists whose condition holds' "$walk"
  # An interview is re-checked by team-state's interview, interview_under_way's rule, never by its
  # phase, which stays planning after a planner's done and reads blocked or held under a park.
  grep -qF 'for an interview, while its `interview` is not null' "$walk"
  if grep -nF '`planning`' "$walk"; then
    echo "the skill re-checks an interview by its phase" >&2
    return 1
  fi
  # A PR is re-checked by when its latest word was given, never by merge_approved, which stays true
  # once any word is given, though a review since asks for it again.
  if grep -nF merge_approved "$walk"; then
    echo "the skill re-checks a PR on merge_approved" >&2
    return 1
  fi
  grep -qx '## Starting again' "$walk"
  grep -qF 'over Remote Control gets the answer to say it in `#assistant`' "$walk"
  grep -qF 'With no item, reply where Daniel wrote that nothing waits on them' "$walk"
}

@test "the walk's due manual steps are those whose day has come in Daniel's zone" {
  grep -qF "(a date today or earlier in Daniel's zone, \`team zone --json\`'s \`day\`)" "$walk"
  if grep -nF UTC "$walk"; then
    echo "the walk dates a manual step in UTC" >&2
    return 1
  fi
}

@test "the day skill's numbered bold steps are, in order, Read, Retire, Add, Change and Answer" {
  assert_equal "$(step_names "$day")" Read,Retire,Add,Change,Answer
  assert_equal "$(grep -oE '^[0-9]+\.' "$day" | paste -sd ' ')" '1. 2. 3. 4. 5.'
}

@test "the day skill's steps hold the commands the spec gives them" {
  holds_spans "$day" 'team day' "team day add '<text>' --item <k> --from <their message id>" \
    'team day done <n> --from <their message id>' 'team day keep <n> --from <their message id>' \
    'team day drop <n> --from <their message id>' 'team day date <n> <YYYY-MM-DD> --from <their message id>' \
    'team zone --json' 'assistant/today.md'
  grep -qF 'run `team day` first' "$day"
}

@test "the day skill gives each item of a message its own --item, the same on a retry, and names each to-do added" {
  local add
  add=$(step "$day" Add)
  assert_contains "$add" 'Add only an item Daniel asked for'
  assert_contains "$add" "Each item Daniel names in one message gets its own \`--item <k>\`, in their order in it."
  assert_contains "$add" 'A retry passes the same `k`'
  assert_contains "$add" 'Name each to-do you added in your reply'
  assert_contains "$add" 'A suggestion of yours is said, never added'
  assert_contains "$add" 'Never put a team item'
  # In single quotes the shell expands nothing of Daniel's words, as it would a $ or a backtick.
  assert_contains "$add" "inside the single quotes, writing each \`'\` in them as \`'\\''\`"
  if grep -nF 'team day add "' "$day"; then
    echo "the skill quotes Daniel's words so that the shell expands them" >&2
    return 1
  fi
}

@test "the day skill retires assistant/today.md on a fresh message of Daniel's, deleting it only after the adds" {
  local retire add_line delete_line
  retire=$(step "$day" Retire)
  assert_contains "$retire" 'When `assistant/today.md` exists'
  assert_contains "$retire" 'Show Daniel its open items'
  assert_contains "$retire" 'ask for a fresh message naming those to keep, before any `team day add`'
  assert_contains "$retire" 'Never cite an older message'
  assert_contains "$retire" "the team's checkpoint commits it, so you run no \`git commit\`"
  add_line=$(grep -n 'team day add' <<<"$retire" | tail -n 1 | cut -d: -f1)
  delete_line=$(grep -n 'delete the file' <<<"$retire" | cut -d: -f1)
  ((add_line < delete_line))
}

@test "the zone skill's numbered bold steps are, in order, Name, Set and Tell, with the spec's commands" {
  assert_equal "$(step_names "$zone")" Name,Set,Tell
  assert_equal "$(grep -oE '^[0-9]+\.' "$zone" | paste -sd ' ')" '1. 2. 3.'
  holds_spans "$zone" 'team zone' 'team zone --json' 'team zone set <zone> --from <their message id>' \
    'team zone set <zone> --machine <name> --from <their message id>' 'team-digest next'
  assert_contains "$(step "$zone" Name)" 'IANA name'
  assert_contains "$(step "$zone" Name)" 'say it back'
  assert_contains "$(step "$zone" Tell)" 'the time now, the day and the digest'"'"'s next slots'
  # Each of those lines gives its UTC time too, which the time rule below keeps from Daniel.
  assert_contains "$(step "$zone" Tell)" "leaving out each line's UTC time"
}

@test "the day and zone skills say a time told to Daniel is in their zone, from team zone --json's now and offset" {
  local file
  for file in "$day" "$zone"; do
    grep -qF "A time you tell Daniel is in Daniel's zone, from \`team zone --json\`'s \`now\` and \`offset\`, never the machine's clock or UTC." "$file"
  done
}

@test "the walk takes the queue review's items as a fourth group, after the assistant's asks, and answers the hand-off" {
  local collect order sync route
  sync=$(grep -F 'A queue item stands while' "$walk")
  assert_contains "$sync" '`team queue list --json`'
  assert_contains "$sync" 'still waiting'
  assert_contains "$(grep -F 'Every item waiting on Daniel' "$walk")" 'in four groups'
  collect=$(grep -F "The queue's: each item" "$walk")
  assert_contains "$collect" '`## Waits on you`'
  assert_contains "$collect" 'whose body'"'"'s first line starts `# Queue review`'
  assert_contains "$collect" '`team-assistant list --open --to assistant --json`'
  assert_contains "$collect" '`team-assistant show H<n>`'
  grep -qF "A proposal named in two such hand-offs is one item, the later hand-off's line winning." "$walk"
  order=$(grep -F 'Then your asks, then' "$walk")
  assert_equal "$order" "   Then your asks, then the queue's items in their list's order, then the due manual steps, each in the order their file lists them."
  route=$(grep -F 'Hand on an answer to a queue item' "$walk")
  assert_contains "$route" '`team-assistant send decision --file <body> --daniel <their message id> --channel <the walk'"'"'s thread id>`'
  assert_contains "$route" 'no `--task`'
  assert_contains "$route" 'naming each proposal id'
  route=$(grep -F 'Once every item of a queue-review hand-off' "$walk")
  assert_contains "$route" 'answered or skipped twice'
  assert_contains "$route" '`team-assistant answer H<n> --file <answer>`'
  assert_contains "$route" '`H<m>` or "skipped"'
  assert_contains "$route" '`coordinator` `ASSISTANT ANSWER H<n>`'
}

@test "the assistant's Hand-offs lines hold a queue review for the walk and send the hand-off ids bare" {
  local body
  body=$(role_section Hand-offs)
  grep -qxF -- '- On `COORDINATOR H<n> <kind>`, read it the same way, run it with Daniel in a thread of its own (a queue review at their next walk), answer with `team-assistant answer H<n> --file <answer>` and send `coordinator` `ASSISTANT ANSWER H<n>`.' <<<"$body"
  grep -qxF -- '- Write the body to a file, run `team-assistant send <kind> --file <body>`, then send `coordinator` `ASSISTANT H<n> <kind>`, its id.' <<<"$body"
}

# Fails unless the skill file $1 names each role section that follows it and copies no line of it.
points_at_role() {
  local file=$1 heading line found=()
  shift
  grep -qF '`roles/assistant.md`' "$file"
  for heading in "$@"; do
    grep -qF "\"$heading\"" "$file" || found+=("names no \"$heading\"")
    [[ -n $(role_section "$heading") ]] || found+=("the role has no section \"$heading\"")
    while IFS= read -r line; do
      line=${line#- }
      grep -qF -- "$line" "$file" && found+=("$heading: $line")
    done < <(role_section "$heading")
  done
  assert_equal "$(printf '%s\n' "${found[@]}")" ""
}

@test "each skill points at its sections of roles/assistant.md and holds no line of them" {
  points_at_role "$walk" "Daniel's words" Hand-offs "Your list" Discord
  points_at_role "$day" "What you do" Discord Hand-offs "Your list" "Your files"
  points_at_role "$zone" Discord "Machine changes"
}

# Adds to the caller's `problems` each option the code span $1 gives that $3, the --help of the
# command $2, names nowhere.
unnamed_options() {
  local option
  while IFS= read -r option; do
    [[ -z $option ]] || grep -qF -- "$option" <<<"$3" ||
      problems+=("\`$1\`: $2 --help names no $option")
  done < <(grep -oE -- '(^| )--[a-z]+(-[a-z]+)*' <<<"$1" | tr -d ' ')
}

@test "every team-* command in a code span is a script in bin/ whose --help names each option the span gives it" {
  local span cmd checked=0 problems=()
  while IFS= read -r span; do
    cmd=${span%% *}
    if [[ ! -x $REPO_ROOT/bin/$cmd ]]; then
      problems+=("$cmd is no script in bin/")
      continue
    fi
    run_bin -0 "$cmd" --help
    checked=$((checked + 1))
    unnamed_options "$span" "$cmd" "$output"
  done < <(grep -ohE '`team-[a-z]+(-[a-z]+)*( [^`]*)?`' "${skills[@]}" | tr -d '`')
  assert_equal "$(printf '%s\n' "${problems[@]}")" ""
  ((checked > 10))
}

@test "every team day and team zone command in a code span is a form, with each option, that the command's --help gives" {
  local span sub verb checked=0 problems=()
  while IFS= read -r span; do
    read -r _ sub verb _ <<<"$span"
    run_bin -0 team "$sub" --help=full
    checked=$((checked + 1))
    [[ $verb =~ ^[a-z]+$ ]] || verb=""
    grep -qE -- "team $sub${verb:+ (([a-z]+\|)*)$verb}" <<<"$output" ||
      problems+=("\`$span\`: team $sub --help gives no $verb form")
    unnamed_options "$span" "team $sub" "$output"
  done < <(grep -ohE '`team (day|zone)( [^`]*)?`' "${skills[@]}" | tr -d '`')
  assert_equal "$(printf '%s\n' "${problems[@]}")" ""
  ((checked > 10))
}

@test "every team command in a code span, its placeholders filled in, is one command bash parses" {
  local span filled problems=()
  while IFS= read -r span; do
    filled=$(sed -E 's/<[^>]*>/x/g' <<<"$span")
    bash -n <<<"$filled" 2>/dev/null || problems+=("\`$span\` does not parse as $filled")
  done < <(grep -ohE '`team(-[a-z]+)*( [^`]*)?`' "${skills[@]}" | tr -d '`')
  assert_equal "$(printf '%s\n' "${problems[@]}")" ""
}

@test "it names none of the commands the assistant's guard refuses, and team inbox only as a read" {
  local refused inbox
  refused=$(grep -nE '(^|[^[:alnum:]_/-])team-(ask|answer|log|run-approved|merge|thread)([^[:alnum:]_-]|$)' "${skills[@]}" || true)
  assert_equal "$refused" ""
  inbox=$(grep -nE 'team inbox[^`]*--(post|adopt)' "${skills[@]}" || true)
  assert_equal "$inbox" ""
}

@test "it puts one sentence on each line, uses the plain dash and calls Daniel they" {
  # A sentence ends in ". " after a word and before a capital, outside code spans; the
  # description is one YAML value, so it may hold two.
  local joined file
  for file in "${skills[@]}"; do
    joined=$(sed -E 's/`[^`]*`//g' "$file" | grep -vE '^description: ' | grep -nE '[a-z)][.!?] +[A-Z]' || true)
    assert_equal "$joined" ""
  done
  joined=$(grep -nEiw 'he|him|his|she|her|hers' "${skills[@]}" || true)
  assert_equal "$joined" ""
  joined=$(grep -n $'—' "${skills[@]}" "$plugin/.claude-plugin/plugin.json" || true)
  assert_equal "$joined" ""
}

@test "team-load-check's worker check fails a worker that sees assistant-skills" {
  # The forbidden pattern is the one grep -Ei line that fails a production or role-only plugin.
  grep -E "grep -Eiq '[^']*\bassistant-skills\b[^']*'" "$REPO_ROOT/bin/team-load-check"
}
