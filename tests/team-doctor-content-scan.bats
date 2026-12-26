#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the content scan lines, one per values file of the outbound content scanner (the
# owner's details, then each registered project's real-data markers), read through
# bin/lib/content-scan.sh's reader; tests/content-scan.bats covers the reader's rules themselves.
# Every value here is made up.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 175-content-scan.sh
  tools_at arch
  OWNER_FILE=$HOME/.config/agent-team/owner-details.json
  HELP="$CODE_CHECKOUT/bin/lib/content-scan --help"
}

# The content scan lines of the output.
scan_lines() {
  grep -E '^(PASS|FAIL) content scan ' <<<"$output"
}

# Write <project>'s markers file from stdin: markers <project>
markers() {
  cat >"$TEAM_HOME/projects/$1/real-data-markers.json"
}

@test "the content scan lines pass on valid files, counting their entries, and print no value" {
  echo '{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill"},
    {"id": "phone", "kind": "digits", "value": "+1 (555) 010-0175"}]}' >"$OWNER_FILE"
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]}' |
    markers conventioner
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Fenwick Orchards"},
    {"id": "customer-1", "kind": "text", "value": "Marigold Vance"}]}' | markers site
  run_bin -0 team-doctor
  assert_equal "$(scan_lines)" "PASS content scan owner's details: 2 details
PASS content scan conventioner: 1 marker
PASS content scan site: 2 markers"
  # --json gives the lines too, with no fix.
  run_bin -0 --separate-stderr team-doctor --json
  assert_equal "$(jq -r '.[] | select(.check | startswith("content scan")) | [.check, .verdict, .reason, .fix] | join("|")' <<<"$output")" \
    "content scan owner's details|PASS|2 details|
content scan conventioner|PASS|1 marker|
content scan site|PASS|2 markers|"
  local value
  for value in Zed Quill 555 0175 Larkspur Fenwick Marigold; do
    [[ $output != *"$value"* ]] || {
      echo "the output holds $value" >&2
      return 1
    }
  done
}

@test "the content scan lines pass on empty lists, an explicit choice" {
  # The doctor's machine writes the empty files, as the sandbox's scan_values_empty does.
  run_bin -0 team-doctor
  assert_equal "$(scan_lines)" "PASS content scan owner's details: no details, by choice
PASS content scan conventioner: no markers, by choice
PASS content scan site: no markers, by choice"
}

@test "a missing owner's details file fails naming the path and content-scan --help, and team-secrets restore when the manifest lists it" {
  rm "$OWNER_FILE"
  run_bin -1 team-doctor
  # shellcheck disable=SC2088 # the path as the line shows it
  local shown='~/.config/agent-team/owner-details.json'
  local fix="write $shown as $HELP describes (an empty details list is a valid choice), then chmod 600 $shown"
  assert_equal "$(line_of "content scan owner's details")" \
    "FAIL content scan owner's details: $shown is missing, and every post is refused until it is there; fix: $fix"
  # The projects' lines still decide on their own.
  assert_equal "$(line_of 'content scan conventioner')" "PASS content scan conventioner: no markers, by choice"
  # A team that keeps it in 1Password lists it in its manifest, and the fix offers the restore.
  jq '.secrets += [{id: "owner-details", target: ".config/agent-team/owner-details.json", mode: "600",
    ref: "op://agent-team/owner-details/owner-details.json", about: "The owner'"'"'s details the content scan looks for"}]' \
    "$TEAM_HOME/machine/secrets.json" >"$BATS_TEST_TMPDIR/secrets.json"
  mv "$BATS_TEST_TMPDIR/secrets.json" "$TEAM_HOME/machine/secrets.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "content scan owner's details")" \
    "FAIL content scan owner's details: $shown is missing, and every post is refused until it is there; fix: $fix, or the owner runs team-secrets restore in their own terminal"
  # Disabled, it is no secret team-secrets restores, and the fix leaves the restore out.
  jq '(.secrets[] | select(.id == "owner-details")).enabled = false' "$TEAM_HOME/machine/secrets.json" >"$BATS_TEST_TMPDIR/secrets.json"
  mv "$BATS_TEST_TMPDIR/secrets.json" "$TEAM_HOME/machine/secrets.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "content scan owner's details")" \
    "FAIL content scan owner's details: $shown is missing, and every post is refused until it is there; fix: $fix"
}

@test "an invalid owner's details file fails with the scanner's reason, never its value" {
  # shellcheck disable=SC2088 # the path as the line shows it
  local shown='~/.config/agent-team/owner-details.json'
  echo '{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill"},
    {"id": "nick", "kind": "text", "value": "Z#q"}]}' >"$OWNER_FILE"
  run_bin -1 team-doctor
  assert_equal "$(line_of "content scan owner's details")" \
    "FAIL content scan owner's details: $shown is not a valid owner's details file (its text value is under 4 characters, entry 2 nick), and every post is refused until it is; fix: fix $shown as $HELP describes"
  # A "#" is in no temporary path, so the output holds the value only if a line shows it.
  [[ $output != *'Z#q'* && $output != *Quill* ]]
  # Not JSON at all, with the restore listed: the fix moves it aside first, since a restore leaves
  # a file in place.
  jq '.secrets += [{id: "owner-details", target: ".config/agent-team/owner-details.json", mode: "600",
    ref: "op://agent-team/owner-details/owner-details.json", about: "The owner details"}]' \
    "$TEAM_HOME/machine/secrets.json" >"$BATS_TEST_TMPDIR/secrets.json"
  mv "$BATS_TEST_TMPDIR/secrets.json" "$TEAM_HOME/machine/secrets.json"
  echo 'not json' >"$OWNER_FILE"
  run_bin -1 team-doctor
  assert_equal "$(line_of "content scan owner's details")" \
    "FAIL content scan owner's details: $shown is not a valid owner's details file (it is not a JSON object), and every post is refused until it is; fix: fix $shown as $HELP describes, or move it aside and the owner runs team-secrets restore in their own terminal"
}

@test "a project without its markers file fails naming the path and content-scan --help; the others still pass" {
  rm "$TEAM_HOME/projects/site/real-data-markers.json"
  run_bin -1 team-doctor
  local file=$TEAM_HOME/projects/site/real-data-markers.json
  assert_equal "$(scan_lines)" "PASS content scan owner's details: no details, by choice
PASS content scan conventioner: no markers, by choice
FAIL content scan site: project site has no $file, and every post is refused until each registered project has one; fix: write $file as $HELP describes (an empty markers list for a project with no real data) and commit it with the records"
}

@test "an invalid markers file fails with the scanner's reason, never its value" {
  local file=$TEAM_HOME/projects/conventioner/real-data-markers.json
  echo '{"schema": "team-real-data-markers/2", "markers": []}' | markers conventioner
  run_bin -1 team-doctor
  assert_equal "$(line_of 'content scan conventioner')" \
    "FAIL content scan conventioner: $file is not a valid real-data markers file (its schema is not team-real-data-markers/1), and every post is refused until it is; fix: fix $file as $HELP describes"
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"},
    {"id": "vendor-1", "kind": "text", "value": "Fenwick Orchards"}]}' | markers conventioner
  run_bin -1 team-doctor
  assert_equal "$(line_of 'content scan conventioner')" \
    "FAIL content scan conventioner: $file is not a valid real-data markers file (its id is repeated, entry 2 vendor-1), and every post is refused until it is; fix: fix $file as $HELP describes"
  [[ $output != *Larkspur* && $output != *Fenwick* ]]
}

@test "a registry team project refuses fails one content scan markers line with its reason" {
  rm "$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$(scan_lines)" "PASS content scan owner's details: no details, by choice
FAIL content scan markers: no registry at $TEAM_HOME/projects.toml, so no project's real-data markers can be read and every post is refused; fix: the projects line's fix"
}

@test "team-doctor --help lists the content scan lines" {
  run_bin -0 team-doctor --help
  assert_contains "$output" "  content scan owner's details
                The outbound content scanner's values files,"
  assert_contains "$output" "    content scan <project>"
}
