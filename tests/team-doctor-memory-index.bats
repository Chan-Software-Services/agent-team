#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the memory index line, which words what team memory check finds in each
# memory/*/MEMORY.md of the team home: the load cap of 200 lines or 25,000 characters, the headroom
# below it, every memory reached, every link whole, every topic note within 4,096 bytes.

load helpers/common
load helpers/doctor

FIX_ONE="move its lines into topic notes with team memory regroup conventioner --print-map, then --map"

setup() {
  sandbox
  doctor_machine
  only_checks 125-memory-index.sh
  tools_at arch
}

# Write memory/<project>/MEMORY.md with <lines> lines of <width> characters each (9 at least),
# every one marked SECRET-, as an index's pointers are a memory's text:
# index_of <project> <lines> <width>
index_of() {
  mkdir -p "$TEAM_HOME/memory/$1"
  awk -v n="$2" -v w="$3" 'BEGIN {
    line = "- SECRET-"; while (length(line) < w) line = line "x"
    for (i = 1; i <= n; i++) print line
  }' >"$TEAM_HOME/memory/$1/MEMORY.md"
}

@test "an index past 200 lines warns, naming it, its lines and characters, and the line the cut falls at" {
  index_of conventioner 201 10
  index_of coordinator 20 50
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's MEMORY.md is 201 lines and 2,210 characters, past Claude Code's load cap of 200 lines or 25,000 characters, so its sessions load lines 1 to 200 and the cut falls at line 201; fix: $FIX_ONE"
  [[ $output != *SECRET-* ]]
}

@test "an index past 25,000 characters in fewer than 200 lines warns, the cut falling at the last whole line" {
  # 100 lines of 249 characters and their newlines end at 24,999, then line 101 is one character:
  # 25,001 once the last newline is trimmed, as Claude Code trims the index. The cut falls at the
  # last newline within 25,000, after line 100.
  index_of conventioner 100 249
  printf 'y\n' >>"$TEAM_HOME/memory/conventioner/MEMORY.md"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's MEMORY.md is 101 lines and 25,001 characters, past Claude Code's load cap of 200 lines or 25,000 characters, so its sessions load lines 1 to 100 and the cut falls at line 101; fix: $FIX_ONE"
  # One character more on each line ends line 100 at 25,099, which moves the cut to it.
  index_of conventioner 100 250
  printf 'y\n' >>"$TEAM_HOME/memory/conventioner/MEMORY.md"
  run_bin -0 team-doctor
  assert_contains "$output" "is 101 lines and 25,101 characters, past Claude Code's load cap of 200 lines or 25,000 characters, so its sessions load lines 1 to 99 and the cut falls at line 100;"
  [[ $output != *SECRET-* ]]
}

@test "a first line past 25,000 characters loads only part of line 1" {
  index_of conventioner 1 25001
  run_bin -0 team-doctor
  assert_contains "$output" "WARN memory index: conventioner's MEMORY.md is 1 line and 25,001 characters, past Claude Code's load cap of 200 lines or 25,000 characters, so its sessions load part of line 1 and the cut falls inside it;"
}

@test "a character outside the Basic Multilingual Plane counts twice, as Claude Code counts it" {
  # 24,999 characters, then an emoji Claude Code's JavaScript counts as two: 25,001.
  index_of conventioner 1 24999
  printf '\xf0\x9f\x98\x80\n' >>"$TEAM_HOME/memory/conventioner/MEMORY.md"
  run_bin -0 team-doctor
  assert_contains "$output" "conventioner's MEMORY.md is 2 lines and 25,002 characters"
  assert_contains "$output" "so its sessions load line 1 and the cut falls at line 2;"
}

@test "each index past the cap is named, and the fix names each" {
  index_of conventioner 201 10
  index_of agent-team 210 10
  index_of coordinator 20 50
  run_bin -0 --separate-stderr team-doctor --json
  assert_equal "$(jq -r '.[0].reason' <<<"$output")" "agent-team's MEMORY.md is 210 lines and 2,309 characters, past Claude Code's load cap of 200 lines or 25,000 characters, so its sessions load lines 1 to 200 and the cut falls at line 201; conventioner's MEMORY.md is 201 lines and 2,210 characters, past it too, so its sessions load lines 1 to 200 and the cut falls at line 201"
  assert_equal "$(jq -r '.[0].fix' <<<"$output")" \
    "move its lines into topic notes with team memory regroup agent-team --print-map, then --map; move its lines into topic notes with team memory regroup conventioner --print-map, then --map"
}

@test "with every index within the headroom it passes, naming the fullest" {
  # 150 lines is within the headroom (150 of 124 characters and their newlines, the last trimmed,
  # is 18,749), and so is one line of 18,750 characters; the first as full, by name, is the fullest.
  index_of conventioner 150 124
  index_of coordinator 1 18750
  index_of agent-team 20 50
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: 3 memory indexes, each within Claude Code's load cap of 200 lines and 25,000 characters; the fullest, conventioner's, is 150 lines and 18,749 characters"
  rm -r "${TEAM_HOME:?}/memory/conventioner" "${TEAM_HOME:?}/memory/coordinator"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: 1 memory index, within Claude Code's load cap of 200 lines and 25,000 characters; agent-team's is 20 lines and 1,019 characters"
}

@test "an index of 151 lines warns past the headroom, where 150 passes" {
  index_of conventioner 151 10
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's MEMORY.md is 151 lines and 1,660 characters, past the headroom of 150 lines or 18,750 characters; fix: $FIX_ONE"
  index_of conventioner 1 18751
  run_bin -0 team-doctor
  assert_contains "$output" "conventioner's MEMORY.md is 1 line and 18,751 characters, past the headroom of 150 lines or 18,750 characters;"
  [[ $output != *SECRET-* ]]
}

# A project whose index links its one topic note, which holds its two memories:
# project_of <project>
project_of() {
  local dir=$TEAM_HOME/memory/$1 name
  mkdir -p "$dir"
  for name in a b; do
    printf -- '---\nname: %s\ndescription: the %s\nmetadata:\n  type: fact\n---\n\nSECRET-%s\n' "$name" "$name" "$name" >"$dir/$name.md"
  done
  printf -- '- [Things](topic-things.md)\n' >"$dir/MEMORY.md"
  printf -- '---\nname: topic-things\ndescription: "Things"\nmetadata:\n  type: reference\n---\n\n- [the a](a.md)\n- [the b](b.md)\n' >"$dir/topic-things.md"
}

@test "a project whose memories are all reached through its notes passes" {
  project_of conventioner
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: 1 memory index, within Claude Code's load cap of 200 lines and 25,000 characters; conventioner's is 1 line and 27 characters"
}

@test "a memory file no index line reaches warns, naming the first three and counting the rest" {
  project_of conventioner
  for name in c d e f; do cp "$TEAM_HOME/memory/conventioner/a.md" "$TEAM_HOME/memory/conventioner/$name.md"; done
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner has 4 memory files no index line reaches: c.md, d.md, e.md and 1 more; fix: list each in a topic note or MEMORY.md with team memory regroup conventioner"
  rm "$TEAM_HOME"/memory/conventioner/{d,e,f}.md
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner has 1 memory file no index line reaches: c.md; fix: list each in a topic note or MEMORY.md with team memory regroup conventioner"
  [[ $output != *SECRET-* ]]
}

@test "a topic note the index does not link is unreachable too" {
  project_of conventioner
  printf -- '- [the a](a.md)\n- [the b](b.md)\n' >"$TEAM_HOME/memory/conventioner/MEMORY.md"
  run_bin -0 team-doctor
  assert_contains "$output" "conventioner has 1 memory file no index line reaches: topic-things.md;"
}

@test "a link to a file that is not there warns, naming the file and the target" {
  project_of conventioner
  rm "$TEAM_HOME/memory/conventioner/b.md"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's topic-things.md links b.md, which is missing; fix: remove the line or restore the file"
}

@test "an index line with no whole link warns, naming the file and the line" {
  project_of conventioner
  printf -- '- [the cut](cut-is-aga...\n' >>"$TEAM_HOME/memory/conventioner/MEMORY.md"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's MEMORY.md line 2 is an index line with no whole link; fix: rebuild it with team memory regroup conventioner --print-map, then --map"
}

@test "a topic note of 4,097 bytes warns, and one of 4,096 passes" {
  project_of conventioner
  note=$TEAM_HOME/memory/conventioner/topic-things.md
  size=$(wc -c <"$note")
  # A third link line, its text padded to bring the note to the size wanted.
  pad() { printf -- '- [%s](a.md)\n' "$(head -c "$(($1 - size - 11))" /dev/zero | tr '\0' x)" >>"$note"; }
  pad 4096
  [[ $(wc -c <"$note") -eq 4096 ]]
  run_bin -0 team-doctor
  assert_contains "$output" "PASS memory index"
  project_of conventioner
  pad 4097
  [[ $(wc -c <"$note") -eq 4097 ]]
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: conventioner's topic-things.md is 4,097 bytes, past the 4,096 bytes Claude Code's recall shows; fix: split it into two topics with team memory regroup conventioner"
}

# A team the line runs as TEAM_CLI, which prints <stdout> and <stderr> and exits <status>, as a
# script shared by every such test, linked in:
# fake_team <status> <stdout> <stderr>
fake_team() {
  local script
  script=$(shared memory-fake-team <<'FAKE'
#!/usr/bin/env bash
printf %s "$FAKE_STDOUT"
printf %s "$FAKE_STDERR" >&2
exit "$FAKE_STATUS"
FAKE
  )
  ln -sf "$script" "$BATS_TEST_TMPDIR/fake-team"
  export TEAM_CLI=$BATS_TEST_TMPDIR/fake-team FAKE_STATUS=$1 FAKE_STDOUT=$2 FAKE_STDERR=$3
}

@test "a team that exits 2 warns, naming its stderr's first line, and the doctor goes on" {
  only_checks 125-memory-index.sh 249-tmp.sh
  fake_team 2 "" $'team memory: the team home is gone\nsecond line'
  run_bin -0 team-doctor
  assert_equal "${lines[0]}" "WARN memory index: team memory check did not answer: team memory: the team home is gone; fix: build the team binary (team-doctor's teamd line), then run team-doctor again"
  assert_contains "$output" "tmp"
}

@test "a team that exits 1 with no JSON warns the same way, and one that prints nothing says so" {
  fake_team 1 "not json" "team memory: it broke"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: team memory check did not answer: team memory: it broke; fix: build the team binary (team-doctor's teamd line), then run team-doctor again"
  fake_team 1 "" ""
  run_bin -0 team-doctor
  assert_contains "$output" "team memory check did not answer: it exited 1 with no answer;"
}

@test "a team that exits 1 with findings JSON is worded as findings" {
  fake_team 1 '{"limits":{"lines":200,"characters":25000,"headroom_lines":150,"headroom_characters":18750,"note_bytes":4096},"projects":[{"project":"conventioner","index":{"lines":3,"characters":30,"kept":3,"past_cap":false,"past_headroom":false},"unreachable":["x.md"],"missing":[],"broken":[],"large":[],"unread":[]}]}' ""
  run_bin -0 team-doctor
  assert_contains "$output" "WARN memory index: conventioner has 1 memory file no index line reaches: x.md;"
}

@test "every number of the line's text follows the limits team memory check gives" {
  fake_team 1 '{"limits":{"lines":50,"characters":1000,"headroom_lines":30,"headroom_characters":700,"note_bytes":99},"projects":[
    {"project":"alpha","index":{"lines":60,"characters":1500,"kept":47,"past_cap":true,"past_headroom":true},"unreachable":[],"missing":[],"broken":[],"large":[{"file":"topic-x.md","bytes":120}],"unread":[]},
    {"project":"beta","index":{"lines":40,"characters":800,"kept":40,"past_cap":false,"past_headroom":true},"unreachable":[],"missing":[],"broken":[],"large":[],"unread":[]}]}' ""
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: alpha's MEMORY.md is 60 lines and 1,500 characters, past Claude Code's load cap of 50 lines or 1,000 characters, so its sessions load lines 1 to 47 and the cut falls at line 48; alpha's topic-x.md is 120 bytes, past the 99 bytes Claude Code's recall shows; beta's MEMORY.md is 40 lines and 800 characters, past the headroom of 30 lines or 700 characters; fix: move its lines into topic notes with team memory regroup alpha --print-map, then --map; split it into two topics with team memory regroup alpha; move its lines into topic notes with team memory regroup beta --print-map, then --map"
  fake_team 0 '{"limits":{"lines":50,"characters":1000,"headroom_lines":30,"headroom_characters":700,"note_bytes":99},"projects":[{"project":"alpha","index":{"lines":10,"characters":200,"kept":10,"past_cap":false,"past_headroom":false},"unreachable":[],"missing":[],"broken":[],"large":[],"unread":[]}]}' ""
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: 1 memory index, within Claude Code's load cap of 50 lines and 1,000 characters; alpha's is 10 lines and 200 characters"
}

@test "the line's script holds no limit of its own and no cut" {
  run grep -nE '\b(200|25000|150|18750|4096)\b|25,000|18,750|4,096|explode|units|foreach' "$REPO_ROOT/bin/lib/doctor.d/125-memory-index.sh"
  assert_equal "$status" 1
}

@test "with no memory directory, or none holding an index, it passes and says there is none" {
  rm -rf "${TEAM_HOME:?}/memory"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: the team home has no memory/*/MEMORY.md, so no index to load"
  mkdir -p "$TEAM_HOME/memory/conventioner"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS memory index: the team home has no memory/*/MEMORY.md, so no index to load"
}

@test "an index it cannot read warns, naming it" {
  index_of conventioner 20 50
  index_of coordinator 20 50
  chmod 000 "$TEAM_HOME/memory/conventioner/MEMORY.md"
  if [[ -r $TEAM_HOME/memory/conventioner/MEMORY.md ]]; then
    skip "this user reads a file of mode 000"
  fi
  run_bin -0 team-doctor
  chmod 600 "$TEAM_HOME/memory/conventioner/MEMORY.md"
  assert_equal "$output" "WARN memory index: memory/conventioner/MEMORY.md cannot be read; fix: make memory/conventioner/MEMORY.md readable, then run team-doctor again"
}

@test "an index that is a link warns, naming it, though the file it leads to is a good one" {
  project_of conventioner
  index=$TEAM_HOME/memory/conventioner/MEMORY.md
  mv "$index" "$BATS_TEST_TMPDIR/index.md"
  ln -s "$BATS_TEST_TMPDIR/index.md" "$index"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: team memory check did not answer: could not read $index: it is no plain file, so the memories are not checked: put a plain file there; fix: make what it names readable, then run team-doctor again"
}

@test "a memory directory it cannot read warns, naming it, with a fix for that" {
  # Empty, so the sandbox's removal needs no mode given back.
  mkdir "$TEAM_HOME/memory"
  chmod 000 "$TEAM_HOME/memory"
  if [[ -r $TEAM_HOME/memory ]]; then
    skip "this user reads a directory of mode 000"
  fi
  run_bin -0 team-doctor
  assert_equal "$output" "WARN memory index: team memory check did not answer: could not read $TEAM_HOME/memory: Permission denied (os error 13); fix: make what it names readable, then run team-doctor again"
}

@test "with no team home it warns, pointing at the team home line" {
  rm "$HOME/.config/agent-team/home"
  unset TEAM_HOME
  run -0 "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$output" \
    "WARN memory index: no team home to read the memory indexes from (the team home line); fix: the team home line's fix, then run team-doctor again"
}
