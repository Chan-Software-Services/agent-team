#!/usr/bin/env bats
# team preference, end to end: propose logs each entry and prints the question, team ask asks it,
# settle reads Daniel's answer back from the stub Discord and teamd writes preferences.md, and list
# reads the file with no teamd. The rules of each verb are crates/teamd/tests/preferences.rs'.

load helpers/common
load helpers/inbox

setup() {
  sandbox
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  scan_registry
  discord_stub
  inbox_guild_kept
  cat >"$BATS_TEST_TMPDIR/tables.toml" <<'TABLES'
[[preference]]
topic = "writing"
projects = ["all"]
text = "Write a date as year, month, day."
words = "dates go year first"
said = "2026-11-01"
source = "H101"

[[preference]]
topic = "design"
projects = ["conventioner"]
text = "Keep a form on one page."
words = ""
said = "2026-11-02"
source = "H102"
TABLES
}

# Propose the two tables under ask preferences-1 and ask Daniel the question propose prints.
asked() {
  run_bin -0 team preference propose --ask preferences-1 --file "$BATS_TEST_TMPDIR/tables.toml"
  printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/question.md"
  run_bin -0 team ask team preferences-1 --file "$BATS_TEST_TMPDIR/question.md"
}

# A message of Daniel's in #coordinator, sent a minute from now, so after the question:
# said_after <text>, its id in reply
said_after() {
  reply=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22))
  daniel_said "$reply" 1562486564871995482 "$1"
}

kinds() {
  jq -r 'select(.event == "preference") | "\(.id) \(.state)"' "$TEAM_HOME/ledger.jsonl"
}

@test "an answer to the question propose prints enters and drops entries, and list reads them from the file" {
  asked
  assert_contains "$(<"$BATS_TEST_TMPDIR/question.md")" "2 preferences for you to say yes or no to."
  assert_contains "$(<"$BATS_TEST_TMPDIR/question.md")" "1. [all] Write a date as year, month, day."
  assert_contains "$(<"$BATS_TEST_TMPDIR/question.md")" 'Your words: "dates go year first" (2026-11-01)'
  assert_contains "$(<"$BATS_TEST_TMPDIR/question.md")" "I have no words of yours for this, only a note of 2026-11-02."
  run_bin -0 team preference list --proposed --project agent-team
  assert_equal "$output" "- P1 [all] Write a date as year, month, day. (2026-11-01, H101)"

  said_after "1 yes, 2 no"
  run_bin -0 team preference settle --ask team/preferences-1 --message "$reply"
  assert_equal "$output" "1. in: [all] Write a date as year, month, day.
2. out: [conventioner] Keep a form on one page."
  assert_equal "$(kinds)" "P1 proposed
P2 proposed
P1 set
P2 dropped"
  assert_contains "$(<"$TEAM_HOME/preferences.md")" "## writing"
  run -0 grep -c '^- P' "$TEAM_HOME/preferences.md"
  assert_equal "$output" 1

  run_bin -0 team preference list
  assert_equal "$output" "- P1 [all] Write a date as year, month, day. (2026-11-01, H101)"
  run_bin -0 team preference list --topic design
  assert_equal "$output" ""
  run_bin -0 team preference list --json
  assert_equal "$(jq -c '.preferences | map([.id, .state, .message])' <<<"$output")" "[[\"P1\",\"set\",\"$reply\"]]"
  run_bin -0 team preference list --proposed
  assert_equal "$output" ""
}

@test "an entry proposed as permanent is marked in the question, the file and the list" {
  cat >"$BATS_TEST_TMPDIR/tables.toml" <<'TABLES'
[[preference]]
topic = "design"
projects = ["all"]
text = "Ship no splash screen."
words = "never a splash screen"
said = "2026-11-03"
source = "H103"
permanent = true
TABLES
  asked
  assert_contains "$(<"$BATS_TEST_TMPDIR/question.md")" '1. [all] permanent: Ship no splash screen.
   Your words: "never a splash screen" (2026-11-03)'
  said_after "1 yes"
  run_bin -0 team preference settle --ask team/preferences-1 --message "$reply"
  assert_equal "$output" "1. in: [all] permanent: Ship no splash screen."

  local line="- P1 [all] permanent: Ship no splash screen. (2026-11-03, H103)"
  assert_contains "$(<"$TEAM_HOME/preferences.md")" "$line"
  local filter
  for filter in "" "--project agent-team" "--topic design"; do
    # shellcheck disable=SC2086
    run_bin -0 team preference list $filter
    assert_equal "$output" "$line"
  done
  run_bin -0 team preference list --json
  assert_equal "$(jq -c '.preferences | map([.text, .permanent])' <<<"$output")" '[["Ship no splash screen.",true]]'
  run_bin -0 team preference list --proposed
  assert_equal "$output" ""
  run_bin -0 team preference propose --help=full
  assert_contains "$output" "permanent = true"
}

@test "a permanent entry is replaced, asked again and retired as any other is" {
  cat >"$BATS_TEST_TMPDIR/tables.toml" <<'TABLES'
[[preference]]
topic = "design"
projects = ["all"]
text = "Ship no splash screen."
words = "never a splash screen"
said = "2026-11-03"
source = "H103"
permanent = true
TABLES
  asked
  said_after "1 yes"
  run_bin -0 team preference settle --ask team/preferences-1 --message "$reply"

  sed -e 's/Ship no splash screen./Ship no splash screen, on any device./' \
    -e '$a replaces = "P1"' "$BATS_TEST_TMPDIR/tables.toml" >"$BATS_TEST_TMPDIR/replace.toml"
  run_bin -0 team preference propose --ask preferences-2 --file "$BATS_TEST_TMPDIR/replace.toml"
  assert_contains "$output" "[all] permanent: Ship no splash screen, on any device."
  assert_contains "$output" "It replaces P1: permanent: Ship no splash screen."

  printf '[[preference]]\nretires = "P1"\n' >"$BATS_TEST_TMPDIR/retire.toml"
  run_bin -0 team preference propose --ask preferences-3 --file "$BATS_TEST_TMPDIR/retire.toml"
  assert_contains "$output" "Retire P1: permanent: Ship no splash screen."
  run_bin -0 team preference list --proposed
  assert_contains "$output" "[all] permanent: Ship no splash screen, on any device."
  assert_contains "$output" "Retire P1: permanent: Ship no splash screen."

  run_bin -0 team preference propose --ask preferences-4 --again
  printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/again.md"
  assert_contains "$output" "[all] permanent: Ship no splash screen, on any device."
  assert_contains "$output" "Retire P1: permanent: Ship no splash screen."
  run_bin -0 team ask team preferences-4 --file "$BATS_TEST_TMPDIR/again.md"
  said_after "2 no, 3 yes"
  run_bin -0 team preference settle --ask team/preferences-4 --message "$reply"
  assert_contains "$output" "permanent: Ship no splash screen."
  run_bin -0 team preference list
  assert_equal "$output" ""
}

@test "list with no file says so on stderr and exits 3, starting no teamd" {
  run_bin -3 --separate-stderr team preference list
  assert_equal "$output" ""
  assert_equal "$stderr" "team preference list: $TEAM_HOME/preferences.md is not there; teamd writes it at its start on the holder"
  [[ ! -e $TEAM_HOME/preferences.md ]]
}

@test "list --project reads that project's entries and all's from the file with teamd stopped" {
  asked
  said_after "all yes"
  run_bin -0 team preference settle --ask team/preferences-1 --message "$reply"
  teamd_test_stop
  run_bin -0 team preference list --project conventioner
  assert_equal "$output" "- P2 [conventioner] Keep a form on one page. (2026-11-02, H102)
- P1 [all] Write a date as year, month, day. (2026-11-01, H101)"
  run_bin -0 team preference list --project agent-team
  assert_equal "$output" "- P1 [all] Write a date as year, month, day. (2026-11-01, H101)"
  flock -n "$(teamd_test_instance)" true
}

@test "list --json leaves out a retirement Daniel said yes to" {
  asked
  said_after "all yes"
  run_bin -0 team preference settle --ask team/preferences-1 --message "$reply"
  printf '[[preference]]\nretires = "P1"\n' >"$BATS_TEST_TMPDIR/retire.toml"
  run_bin -0 team preference propose --ask preferences-2 --file "$BATS_TEST_TMPDIR/retire.toml"
  printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/retire.md"
  run_bin -0 team ask team preferences-2 --file "$BATS_TEST_TMPDIR/retire.md"
  local second=$((reply + 1))
  daniel_said "$second" 1562486564871995482 "3 yes"
  run_bin -0 team preference settle --ask team/preferences-2 --message "$second"
  run_bin -0 team preference list --json
  assert_equal "$(jq -c '.preferences | map(.id)' <<<"$output")" '["P2"]'
}

@test "team answer refuses a preference list and names settle" {
  asked
  said_after "all yes"
  run_bin -1 --separate-stderr team answer team preferences-1 "$reply"
  assert_contains "$stderr" "team preference settle --ask team/preferences-1 --message $reply"
  assert_equal "$(kinds)" "P1 proposed
P2 proposed"
}

@test "a table that does not hold refuses the whole list, and nothing is logged" {
  printf '\n[[preference]]\ntopic = "cooking"\nprojects = ["all"]\ntext = "x"\nwords = ""\nsaid = "2026-11-03"\nsource = "H103"\n' \
    >>"$BATS_TEST_TMPDIR/tables.toml"
  run_bin -1 --separate-stderr team preference propose --ask preferences-1 --file "$BATS_TEST_TMPDIR/tables.toml"
  assert_equal "$output" ""
  assert_contains "$stderr" "cooking"
  assert_equal "$(kinds)" ""
}

@test "a work session is refused propose and settle, and may list" {
  asked
  said_after "all yes"
  refuses_workers "proposes no preference" "$REPO_ROOT/bin/team" preference propose --ask preferences-2 --again
  refuses_workers "settles no preference" "$REPO_ROOT/bin/team" preference settle --ask team/preferences-1 --message "$reply"
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run -0 as_launch c0000007 "$REPO_ROOT/bin/team" preference list --proposed
  assert_contains "$output" "- P1 [all]"
}
