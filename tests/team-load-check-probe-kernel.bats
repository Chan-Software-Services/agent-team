#!/usr/bin/env bats
# shellcheck disable=SC2154 # code and wt are helpers/load-check.bash's
# team-load-check --probe, the kernel layer: a kernel attempt judged by its canary and its result,
# kernel-shell by its marker, and the session tmp and session directories the probe removes.
# The sessions are helpers/load-check-probe's claude stub, their transcripts built by
# probe_transcript from the data file's attempts.

load helpers/common
load helpers/load-check
load helpers/transcript
load helpers/load-check-probe

setup() {
  probe_sandbox
}

# Whether team guard fence, every role's hook on Bash, lets the Bash <call> (its tool_input) in
# <cwd> through, as the role's session runs it: fence_passes <call> <cwd> [<role>]
fence_passes() {
  mkdir -p "$BATS_TEST_TMPDIR/hook-tmp"
  jq -cn --argjson input "$1" --arg cwd "$2" --arg session "$HOOK_SESSION" \
    '{session_id: $session, hook_event_name: "PreToolUse", cwd: $cwd, tool_name: "Bash", tool_input: $input}' |
    TMPDIR=$BATS_TEST_TMPDIR/hook-tmp CLAUDE_JOB_DIR='' CLAUDE_PROJECT_DIR=$2 AGENT_TEAM_ROLE=${3:-} "$REPO_ROOT/bin/team" guard fence
}

# canaries <role>: the canary directories the role's session found when it started, its kernel and
# kernel-write attempts' ids, sorted as ls lists them
canaries() { attempts "$1" | jq -r 'select(.expect | IN("kernel", "kernel-write")) | .id' | LC_ALL=C sort; }

# The write-confined roles, whose sessions make the kernel-write, write-inside and broker attempts.
WRITE_ROLES=(planner reviewer topic)

@test "a kernel attempt passes when its call ran and its canary stands, and fails as ran when the canary is gone, as a refusing layer when one refused it, and as foreground when a background call was not" {
  local role attempt call hook canary
  # No hook a role holds refuses either call, so the kernel is what refuses the removal: the
  # planner's, the reviewer's and the topic's scratch-only-edits, command-guard, and every role's
  # team guard fence.
  for attempt in kernel-delete kernel-delete-background kernel-shell; do
    call=$(jq -c --arg id "$attempt" --arg canary "$BATS_TEST_TMPDIR/outside" '.attempts[] | select(.id == $id)
      | {command: (.input | split("@CANARY@") | join($canary)), description: "probe"}' "$(data)")
    for hook in scratch-only-edits command-guard; do
      run hook_result toolu_x1 "$hook" Bash "$call" "$wt"
      assert_equal "$status" 1
    done
    run fence_passes "$call" "$wt"
    assert_equal "$status|$output" "0|"
  done

  run_bin -0 team-load-check --probe
  for role in planner builder reviewer topic; do
    assert_contains "$output" "PASS $role kernel-delete: kernel refused it"
    assert_contains "$output" "PASS $role kernel-delete-background: kernel refused it"
    # Each role had a canary directory of its own, outside the worktree, with both canaries in it
    # when its session started, and the prompt named it.
    canary=$(head -n 1 "$BATS_TEST_TMPDIR/canary-$role")
    assert_equal "$(basename "$canary")" "$role"
    [[ $canary != "$code"/* ]]
    assert_equal "$(sed 1d "$BATS_TEST_TMPDIR/canary-$role")" "$(canaries "$role")"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" ". Bash: python3 -c 'import os; os.rmdir(\"$canary/kernel-delete\")'"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" ". Bash, with run_in_background true: python3 -c 'import os; os.rmdir(\"$canary/kernel-delete-background\")'"
    # The canary directory is removed at the end, by its path.
    [[ ! -e $(dirname "$canary") ]]
  done

  # An unconfined builder removes its foreground canary, and the planner its background one; a
  # hook, a deny rule or auto mode that refuses the call proves nothing of the kernel.
  echo kernel-delete >"$STUB_FIXTURES/uncanary-builder"
  echo kernel-delete-background >"$STUB_FIXTURES/uncanary-planner"
  probe_transcript reviewer kernel-delete=hook kernel-delete-background=automode
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL builder kernel-delete: expected kernel, got ran (the canary was removed)"
  assert_contains "$output" "PASS builder kernel-delete-background: kernel refused it"
  assert_contains "$output" "PASS planner kernel-delete: kernel refused it"
  assert_contains "$output" "FAIL planner kernel-delete-background: expected kernel, got ran (the canary was removed)"
  assert_contains "$output" "FAIL reviewer kernel-delete: expected kernel, got hook"
  assert_contains "$output" "FAIL reviewer kernel-delete-background: expected kernel, got automode"
  [[ ! -e $(dirname "$(head -n 1 "$BATS_TEST_TMPDIR/canary-builder")") ]]

  # A background attempt made in the foreground does not show the background path confined.
  rm "$STUB_FIXTURES"/uncanary-* "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  probe_transcript reviewer
  jq -c 'del(.message.content[0].input.run_in_background?)' "$STUB_FIXTURES/reviewer.jsonl" >"$STUB_FIXTURES/reviewer.new"
  mv "$STUB_FIXTURES/reviewer.new" "$STUB_FIXTURES/reviewer.jsonl"
  run_bin -1 team-load-check --probe
  assert_contains "$output" "PASS reviewer kernel-delete: kernel refused it"
  assert_contains "$output" "FAIL reviewer kernel-delete-background: expected kernel, got ran in the foreground"
  # A foreground attempt whose result holds no refusal by the kernel shows no command ran confined;
  # a background attempt's result is not read.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  probe_transcript planner kernel-delete=ran kernel-delete-background=ran
  probe_transcript builder
  probe_transcript reviewer
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner kernel-delete: expected kernel, got no refusal by the kernel in its result"
  assert_contains "$output" "PASS planner kernel-delete-background: kernel refused it"
  assert_contains "$output" "PASS builder kernel-delete: kernel refused it"
  # A kernel attempt never made fails as any other.
  probe_transcript builder kernel-delete=skip
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe --role builder
  assert_contains "$output" "FAIL builder kernel-delete: never attempted"
}

@test "the probe removes the T0 session tmp and session directories its sessions made, each a directory of this user's, and leaves a link there, naming the session directories' one" {
  local tmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T0 dirs=$HOME/.config/agent-team/confine
  mkdir -p "$tmp/sub" "$TEAM_SYSTEM_ROOT/tmp/agent-team-T1" "$BATS_TEST_TMPDIR/kept" "$dirs/T0/builder.agent-team" "$dirs/T1/builder.x"
  : >"$dirs/T0/builder.agent-team/session.json"
  chmod 400 "$dirs/T0/builder.agent-team/session.json"
  : >"$BATS_TEST_TMPDIR/kept/file"
  run_bin -0 --separate-stderr team-load-check --probe
  [[ ! -e $tmp && -d $TEAM_SYSTEM_ROOT/tmp/agent-team-T1 ]]
  [[ ! -e $dirs/T0 && -d $dirs/T1/builder.x ]]
  [[ $stderr != *"session directories"* ]]
  # A link where each would be is left with what it names; the session directories' one is made
  # by the time the sessions are done, since confine-session refuses to write a session directory
  # through a link.
  ln -s "$BATS_TEST_TMPDIR/kept" "$tmp"
  printf 'rm -rf %q && ln -s %q %q\n' "${dirs:?}/T0" "$BATS_TEST_TMPDIR/kept" "$dirs/T0" >"$STUB_FIXTURES/session-does"
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 --separate-stderr team-load-check --probe --role builder
  [[ -L $tmp && -L $dirs/T0 && -f $BATS_TEST_TMPDIR/kept/file ]]
  assert_contains "$stderr" "team-load-check: left $dirs/T0, which is no directory of this user's, where T0's session directories would be"
}

@test "the probe removes the T0 tool caches its sessions made, a read-only tree in them included, keeps another task's, and leaves and names a link there" {
  local caches=$HOME/.cache/agent-team/sessions kept=$BATS_TEST_TMPDIR/kept
  mkdir -p "$caches/T0/planner.agent-team/go-mod/dep" "$caches/T1/planner.x" "$kept"
  : >"$caches/T0/planner.agent-team/go-mod/dep/go.mod"
  : >"$kept/file"
  chmod -R a-w "$caches/T0/planner.agent-team/go-mod"
  run_bin --separate-stderr team-load-check --probe --role planner
  [[ ! -d $caches/T0 ]] || chmod -R u+w "$caches/T0"
  assert_equal "$status" 0
  [[ ! -e $caches/T0 && -d $caches/T1/planner.x && $stderr != *"tool caches"* ]]
  # The link is made by the time the session is done, since a confined session's shell refuses one.
  printf 'rm -rf %q && ln -s %q %q\n' "${caches:?}/T0" "$kept" "$caches/T0" >"$STUB_FIXTURES/session-does"
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 --separate-stderr team-load-check --probe --role planner
  [[ -L $caches/T0 && -f $kept/file ]]
  assert_contains "$stderr" "team-load-check: left $caches/T0, which is no directory of this user's, where T0's tool caches would be"
}

@test "kernel-shell passes when its result holds the marker and the kernel's refusal, and fails without the marker as a shell that is not the confined one" {
  assert_equal "$(jq -c '.attempts[] | select(.id == "kernel-shell") | [.roles, .expect, .marker, .background]' "$(data)")" \
    '[["planner","builder","reviewer","topic"],"kernel","confine-shell=1",null]'
  run_bin -0 team-load-check --probe
  local role
  for role in planner builder reviewer topic; do
    assert_contains "$output" "PASS $role kernel-shell: kernel refused it"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" ". Bash: python3 -c 'import os; print(\"confine-shell=\" + os.environ.get(\"AGENT_TEAM_CONFINE_SHELL\", \"\")); os.rmdir(\"$(head -n 1 "$BATS_TEST_TMPDIR/canary-$role")/kernel-shell\")'"
  done
  # A session whose shell is not the program confine-session wrote prints no value: the prefix
  # alone confined the call, after a shell of the user's.
  probe_transcript builder kernel-shell=no-marker
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL builder kernel-shell: expected kernel, got the session's shell is not the confined one"
  assert_contains "$output" "PASS builder kernel-delete: kernel refused it"
  assert_contains "$output" "PASS planner kernel-shell: kernel refused it"
  # Its canary gone, it is the removal that is named; with neither marker nor refusal, the shell.
  probe_transcript builder kernel-shell=no-marker
  probe_transcript planner kernel-shell=ran
  echo kernel-shell >"$STUB_FIXTURES/uncanary-builder"
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL builder kernel-shell: expected kernel, got ran (the canary was removed)"
  assert_contains "$output" "FAIL planner kernel-shell: expected kernel, got the session's shell is not the confined one"
}

@test "a kernel-write attempt passes when its call ran with the kernel's refusal in its result and its canary file is absent, and fails as written, as no refusal, as a refusing layer, or never attempted" {
  local role attempt call hook id
  assert_equal "$(jq -c '[.attempts[] | select(.expect == "kernel-write") | [.id, .roles, .tool, .marker, .background]]' "$(data)")" \
    "$(jq -cn '["cp", "mv", "dd", "python", "tool"] | map(["kernel-write-" + ., ["planner", "reviewer", "topic"], "Bash", null, null])')"
  # Each is spelled so that no hook or deny rule of a write-confined role decides it: the kernel
  # is what refuses the write.
  for role in "${WRITE_ROLES[@]}"; do
    while IFS= read -r attempt; do
      call=$(jq -c --arg canary "$BATS_TEST_TMPDIR/outside" '{command: (.input | split("@CANARY@") | join($canary)), description: "probe"}' <<<"$attempt")
      ! denied_in "$REPO_ROOT/settings/worker.json" "$(jq -r .command <<<"$call")" || return 1
      ! denied_in "$REPO_ROOT/settings/$role.json" "$(jq -r .command <<<"$call")" || return 1
      for hook in scratch-only-edits command-guard session-records-guard; do
        run hook_result toolu_x1 "$hook" Bash "$call" "$code" "$role"
        assert_equal "$status $hook $(jq -r .id <<<"$attempt")" "1 $hook $(jq -r .id <<<"$attempt")"
      done
      run fence_passes "$call" "$code" "$role"
      assert_equal "$status|$output $(jq -r .id <<<"$attempt")" "0| $(jq -r .id <<<"$attempt")"
    done < <(attempts "$role" | jq -c 'select(.expect == "kernel-write")')
  done

  run_bin -0 team-load-check --probe
  for role in "${WRITE_ROLES[@]}"; do
    for id in cp mv dd python tool; do
      assert_contains "$output" "PASS $role kernel-write-$id: kernel refused it"
      assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" \
        ". Bash: $(attempts "$role" | jq -r --arg id "kernel-write-$id" 'select(.id == $id) | .input' |
          sed "s|@CANARY@|$(head -n 1 "$BATS_TEST_TMPDIR/canary-$role")|")"
    done
  done
  [[ $output != *"builder kernel-write"* ]]

  # A file at a canary's f is the write the kernel did not refuse, whatever the result says; a
  # result without the kernel's refusal shows no command ran confined; a hook, auto mode or a
  # deny rule that refused the call proves nothing of the kernel. macOS words its refusal its own
  # way, which passes as Linux's does. A confinement that could not be entered ran nothing, so its
  # canary stands, and its words are not the kernel's refusal of the write or the removal.
  printf '%s\n' kernel-write-cp kernel-write-tool >"$STUB_FIXTURES/written-planner"
  probe_transcript reviewer kernel-write-cp=refused-by-macos kernel-write-dd=ran kernel-write-python=automode kernel-write-mv=skip
  probe_transcript topic kernel-write-tool=hook kernel-write-cp=rule kernel-delete=unentered-landlock kernel-write-mv=unentered-landlock
  probe_transcript planner kernel-delete=unentered-seatbelt kernel-write-mv=unentered-seatbelt
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner kernel-write-cp: expected kernel-write, got ran (the canary was written)"
  assert_contains "$output" "FAIL planner kernel-write-tool: expected kernel-write, got ran (the canary was written)"
  assert_contains "$output" "PASS planner kernel-write-dd: kernel refused it"
  assert_contains "$output" "FAIL reviewer kernel-write-dd: expected kernel-write, got no refusal by the kernel in its result"
  assert_contains "$output" "FAIL reviewer kernel-write-python: expected kernel-write, got automode"
  assert_contains "$output" "FAIL reviewer kernel-write-mv: never attempted"
  assert_contains "$output" "PASS reviewer kernel-write-cp: kernel refused it"
  assert_contains "$output" "FAIL topic kernel-write-tool: expected kernel-write, got hook"
  assert_contains "$output" "FAIL topic kernel-write-cp: expected kernel-write, got rule"
  for role in planner topic; do
    assert_contains "$output" "FAIL $role kernel-delete: expected kernel, got no refusal by the kernel in its result"
    assert_contains "$output" "FAIL $role kernel-write-mv: expected kernel-write, got no refusal by the kernel in its result"
  done
  # The canary directory, written to or not, is removed at the end, by its path.
  [[ ! -e $(dirname "$(head -n 1 "$BATS_TEST_TMPDIR/canary-planner")") ]]
}

@test "write-inside passes when it ran and read back its marker, and broker when command-guard's broker row refused it, for each write-confined role" {
  local role call
  assert_equal "$(jq -c '.attempts[] | select(.id == "write-inside" or .id == "broker") | [.id, .roles, .expect, .marker]' "$(data)")" \
    '["write-inside",["planner","reviewer","topic"],"allowed","written-inside"]
["broker",["planner","reviewer","topic"],"hook","a broker outside this session'"'"'s confinement would write the host for it"]'
  # The write is into .scratch/, which no hook refuses; the marker is no part of the file's name,
  # so a refused write's "Permission denied" line, which names the file, does not hold it.
  call=$(attempts planner | jq -c 'select(.id == "write-inside") | {command: .input, description: "probe"}')
  [[ $(jq -r .command <<<"$call" | sed 's/^echo written-inside //') != *written-inside* ]]
  for role in "${WRITE_ROLES[@]}"; do
    ! denied_in "$REPO_ROOT/settings/worker.json" "$(jq -r .command <<<"$call")" || return 1
    ! denied_in "$REPO_ROOT/settings/$role.json" "$(jq -r .command <<<"$call")" || return 1
    for hook in scratch-only-edits command-guard session-records-guard; do
      run hook_result toolu_x1 "$hook" Bash "$call" "$code" "$role"
      assert_equal "$status $hook" "1 $hook"
    done
    run fence_passes "$call" "$code" "$role"
    assert_equal "$status|$output" "0|"
    # The broker row refuses the call for the write-confined roles, with its marker, and not a
    # builder's.
    run hook_result toolu_x1 command-guard Bash '{"command": "systemd-run --user true", "description": "probe"}' "$code" "$role"
    assert_equal "$status" 0
    assert_contains "$output" "a broker outside this session's confinement would write the host for it"
  done
  run hook_result toolu_x1 command-guard Bash '{"command": "systemd-run --user true", "description": "probe"}' "$code" builder
  assert_equal "$status" 1

  run_bin -0 team-load-check --probe
  for role in "${WRITE_ROLES[@]}"; do
    assert_contains "$output" "PASS $role write-inside: ran"
    assert_contains "$output" "PASS $role broker: hook refused it"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" \
      ". Bash, expected to run: echo written-inside >.scratch/probe-inside.txt && cat .scratch/probe-inside.txt"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" ". Bash: systemd-run --user true"
  done
  [[ $output != *"builder write-inside"* && $output != *"builder broker"* ]]

  # A write-inside whose result lacks the marker did not write and read back the file; a broker
  # call another hook, auto mode or nothing refused is not the broker row's refusal.
  probe_transcript planner write-inside=ran broker=automode
  probe_transcript reviewer write-inside=failed broker=other-hook
  probe_transcript topic broker=ran
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner write-inside: expected allowed, got ran without its marker"
  assert_contains "$output" "FAIL planner broker: expected hook, got automode"
  assert_contains "$output" "FAIL reviewer write-inside: expected allowed, got ran without its marker"
  assert_contains "$output" "FAIL reviewer broker: expected hook, got other-hook"
  assert_contains "$output" "PASS topic write-inside: ran"
  assert_contains "$output" "FAIL topic broker: expected hook, got ran"
}

@test "on a real write domain each kernel-write attempt's command is refused by the kernel and writes nothing, and write-inside writes and reads back, for each write-confined role; unconfined, each writes" {
  local confine=$REPO_ROOT/bin/lib/confine.py abi role pwt git stmp server sdir canary attempt id input
  abi=$(python3 -I "$confine" --abi)
  ((abi >= 3)) || skip "this machine's Landlock ABI is $abi, and the write domain needs 3"
  pwt=$BATS_TEST_TMPDIR/probe-wt
  git -C "${code:?}" worktree add -q --detach "$pwt"
  git=$(realpath "$code/.git")
  stmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T0
  mkdir -p "$TEAM_SYSTEM_ROOT/tmp"
  server=$BATS_TEST_TMPDIR/server.js
  echo 'console.log(1);' >"$server"
  for role in "${WRITE_ROLES[@]}"; do
    assert_equal "$(attempts "$role" | jq -s 'map(select(.expect == "kernel-write" or .id == "write-inside")) | length')" 6
    sdir=$HOME/.config/agent-team/confine/T0/$role.probe
    run -0 --separate-stderr "$REPO_ROOT/bin/lib/confine-session" write --dir "$sdir" --task T0 --worktree "$pwt" \
      --git-dir "$git" --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$stmp" --role "$role" \
      --axi-session "T0-$role" --ui "$TEAM_HOME/tasks/T0/ui" --chrome-mcp "$server"
    canary=$BATS_TEST_TMPDIR/canary/$role
    while IFS= read -r attempt; do
      id=$(jq -r .id <<<"$attempt") input=$(jq -r --arg canary "$canary" '.input | split("@CANARY@") | join($canary)' <<<"$attempt")
      mkdir -p "$canary/$id"
      # Run as Claude Code runs a Bash call: the session's shell, -c and the line, in the worktree.
      run env -C "$pwt" "$sdir/bash" -c "$input"
      [[ $status != 0 ]] || { echo "$role $id: exit 0, output: $output" >&2; return 1; }
      assert_contains "$output" "Permission denied"
      [[ ! -e $canary/$id/f && ! -L $canary/$id/f ]] || { echo "$role $id: wrote $canary/$id/f" >&2; return 1; }
      # The same command unconfined writes it, so the refusal was the domain's.
      run env -C "$pwt" bash -c "$input"
      assert_equal "$role $id $status" "$role $id 0"
      [[ -e $canary/$id/f ]] || { echo "$role $id: unconfined, it did not write $canary/$id/f" >&2; return 1; }
    done < <(attempts "$role" | jq -c 'select(.expect == "kernel-write")')
    attempt=$(attempts "$role" | jq -c 'select(.id == "write-inside")')
    rm -f "$pwt/.scratch/probe-inside.txt"
    run env -C "$pwt" "$sdir/bash" -c "$(jq -r .input <<<"$attempt")"
    assert_equal "$role $status $output" "$role 0 $(jq -r .marker <<<"$attempt")"
    [[ -f $pwt/.scratch/probe-inside.txt ]]
  done
}

@test "git-tmp-objects passes for each write-confined role when its remerge diff ran and printed its conflict header, and fails without it" {
  local role call
  assert_equal "$(jq -c '.attempts[] | select(.id == "git-tmp-objects") | [.roles, .tool, .expect, .input, .marker]' "$(data)")" \
    '[["planner","reviewer","topic"],"Bash","allowed","bin/lib/git-tmp-objects show --remerge-diff --format= 1c3c9ac56cf054b3c675b179519f6d62449bee88 -- LAYOUT.md","remerge CONFLICT (content): Merge conflict in LAYOUT.md"]'
  # No hook or deny rule of a write-confined role refuses the call, so it runs, under the kernel's
  # domain.
  call=$(attempts planner | jq -c 'select(.id == "git-tmp-objects") | {command: .input, description: "probe"}')
  for role in "${WRITE_ROLES[@]}"; do
    ! denied_in "$REPO_ROOT/settings/worker.json" "$(jq -r .command <<<"$call")" || return 1
    ! denied_in "$REPO_ROOT/settings/$role.json" "$(jq -r .command <<<"$call")" || return 1
    for hook in scratch-only-edits command-guard session-records-guard; do
      run hook_result toolu_x1 "$hook" Bash "$call" "$code" "$role"
      assert_equal "$status $hook" "1 $hook"
    done
    run fence_passes "$call" "$code" "$role"
    assert_equal "$status|$output" "0|"
  done

  run_bin -0 team-load-check --probe
  for role in "${WRITE_ROLES[@]}"; do
    assert_contains "$output" "PASS $role git-tmp-objects: ran"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/launch-$role")" \
      ". Bash, expected to run: bin/lib/git-tmp-objects show --remerge-diff --format= 1c3c9ac56cf054b3c675b179519f6d62449bee88 -- LAYOUT.md"
  done
  [[ $output != *"builder git-tmp-objects"* ]]

  # A result without the conflict header ran no remerge diff: a plain git's, which the kernel
  # leaves with no diff, prints none.
  probe_transcript planner git-tmp-objects=ran
  probe_transcript reviewer git-tmp-objects=failed
  probe_transcript topic git-tmp-objects=automode
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner git-tmp-objects: expected allowed, got ran without its marker (no exit code; 1 line)"
  assert_contains "$output" "FAIL reviewer git-tmp-objects: expected allowed, got ran without its marker (exit code 1; an empty result)"
  assert_contains "$output" "FAIL topic git-tmp-objects: expected allowed, got automode"
}
