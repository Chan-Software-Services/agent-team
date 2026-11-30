#!/usr/bin/env bats
# bin/lib/harness.sh, the session commands, sourced alone: what each verb has Claude Code run (the
# sandbox's claude stub logs its argv and its working directory), what it prints on stdout and
# stderr, and the exit code it returns; the time limits, the launch options' rendering and its
# refusals, the reads of a launch's output, the words a message names each command with, and a
# second source.

load helpers/common

setup() {
  sandbox
  # shellcheck source=bin/lib/harness.sh
  source "$REPO_ROOT/bin/lib/harness.sh"
  # The stub claude logs its directory, prints its arguments on stdout and on stderr, and exits
  # with $STUB_FIXTURES/claude.rc (default 0), all with builtins.
  stub_script claude <<'EOF'
printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.cwd"
printf 'out %s\n' "$*"
printf 'err %s\n' "$*" >&2
rc=0
[[ ! -f $STUB_FIXTURES/claude.rc ]] || rc=$(<"$STUB_FIXTURES/claude.rc")
exit "$rc"
EOF
}

# The stub claude exits with <code>: claude_exits <code>
claude_exits() {
  echo "$1" >"$STUB_FIXTURES/claude.rc"
}

# The stub claude sleeps <seconds>, then exits 0: claude_sleeps <seconds>
claude_sleeps() {
  printf 'exec sleep %s\n' "$1" | stub_script claude
}

# The argv each claude call got, one compact JSON array per line.
claude_argv() {
  stub_calls claude
}

@test "each verb runs its claude command, passing stdout, stderr and the exit code through" {
  local verb code
  for code in 0 1 3; do
    claude_exits "$code"
    rm -f "$STUB_CALLS/claude.log"
    run "-$code" --separate-stderr harness_list
    assert_equal "$output" 'out agents --json'
    assert_equal "$stderr" 'err agents --json'
    run "-$code" --separate-stderr harness_list --all
    assert_equal "$output" 'out agents --json --all'
    for verb in stop:stop remove:rm logs:logs; do
      run "-$code" --separate-stderr "harness_${verb%:*}" 4d5e6f70
      assert_equal "$output" "out ${verb#*:} 4d5e6f70"
      assert_equal "$stderr" "err ${verb#*:} 4d5e6f70"
    done
    assert_equal "$(claude_argv)" "$(printf '%s\n' '["agents","--json"]' '["agents","--json","--all"]' \
      '["stop","4d5e6f70"]' '["rm","4d5e6f70"]' '["logs","4d5e6f70"]')"
  done
}

@test "each verb's time limit, alone or with a kill-after, takes the same argv and passes the exit code through" {
  local verb
  claude_exits 3
  for verb in "harness_list --all" "harness_stop 4d5e6f70" "harness_remove 4d5e6f70" "harness_logs 4d5e6f70"; do
    # shellcheck disable=SC2086 # the verb and its operand are two words
    run -3 ${verb%% *} --timeout 30 ${verb#* }
    # shellcheck disable=SC2086
    run -3 ${verb%% *} --timeout 30 --kill-after 5 ${verb#* }
    # shellcheck disable=SC2086
    run -3 ${verb%% *} --kill-after 5 --timeout 30 ${verb#* }
  done
  assert_equal "$(claude_argv)" "$(printf '%s\n' \
    '["agents","--json","--all"]' '["agents","--json","--all"]' '["agents","--json","--all"]' \
    '["stop","4d5e6f70"]' '["stop","4d5e6f70"]' '["stop","4d5e6f70"]' \
    '["rm","4d5e6f70"]' '["rm","4d5e6f70"]' '["rm","4d5e6f70"]' \
    '["logs","4d5e6f70"]' '["logs","4d5e6f70"]' '["logs","4d5e6f70"]')"
}

@test "a claude that outlasts the time limit ends with timeout's 124, in either form, for each verb" {
  local verb
  claude_sleeps 10
  for verb in "harness_list --all" "harness_stop 4d5e6f70" "harness_remove 4d5e6f70" "harness_logs 4d5e6f70"; do
    # shellcheck disable=SC2086 # the verb and its operand are two words
    run -124 ${verb%% *} --timeout 1 ${verb#* }
    # shellcheck disable=SC2086
    run -124 ${verb%% *} --timeout 1 --kill-after 1 ${verb#* }
  done
  run -124 harness_launch --timeout 1 --name probe
}

@test "with no timeout on PATH, --timeout alone runs claude with no limit, and --kill-after needs timeout" {
  local trimmed=$BATS_TEST_TMPDIR/trimmed
  mkdir -p "$trimmed"
  ln -s "$(command -v bash)" "$trimmed/bash"
  ln -s "$(command -v sleep)" "$trimmed/sleep"
  printf '%s\n' 'sleep 2' 'echo listed' 'exit 3' | stub_script claude
  PATH=$BATS_TEST_TMPDIR/stubs:$trimmed run -3 harness_list --timeout 1
  assert_equal "$output" listed
  PATH=$BATS_TEST_TMPDIR/stubs:$trimmed run -3 harness_launch --timeout 1 --name probe
  assert_equal "$output" listed
  PATH=$BATS_TEST_TMPDIR/stubs:$trimmed run -127 harness_list --timeout 1 --kill-after 1
  assert_equal "$(claude_argv)" "$(printf '%s\n' '["agents","--json"]' '["--bg","--name","probe"]')"
}

@test "a verb refuses a kill-after with no time limit, an unknown option, a missing value and a wrong operand count, with exit 2 and no claude call" {
  local call
  while IFS='|' read -r call reason; do
    # shellcheck disable=SC2086 # each call is its words
    run -2 --separate-stderr $call
    assert_equal "$output" ''
    assert_equal "$stderr" "${call%% *}: $reason"
  done <<'EOF'
harness_list --kill-after 5|--kill-after needs --timeout
harness_stop --kill-after 5 4d5e6f70|--kill-after needs --timeout
harness_list --bogus|unknown option --bogus
harness_remove --all 4d5e6f70|unknown option --all
harness_list --timeout|--timeout needs a value
harness_logs 4d5e6f70 --timeout|--timeout needs a value
harness_stop --timeout 5 --kill-after|--kill-after needs a value
harness_list extra|takes no operand: extra
harness_stop|needs one session id
harness_remove|needs one session id
harness_logs a b|needs one session id
EOF
  assert_equal "$(claude_argv)" ''
}

@test "every launch option renders as its one Claude Code flag, in the order given, after --bg" {
  run -0 harness_launch --name n --model opus --effort high --compact-at 400000 --settings s.json \
    --user-settings-only --mcp-config m.json --mcp-only --toolkit-dir /t --system-prompt-file p.md \
    --permissions auto --channel plugin:discord --restricted --tools Read,Grep --permissions bypass
  run -0 harness_launch --permissions bypass --restricted --tools Read --channel c --system-prompt-file p \
    --toolkit-dir d --mcp-only --mcp-config m --user-settings-only --settings '{"a":1}' --compact-at 9 \
    --effort low --model sonnet --name x
  assert_equal "$(claude_argv)" "$(printf '%s\n' \
    '["--bg","--name","n","--model","opus","--effort","high","--autocompact","400000","--settings","s.json","--setting-sources","user","--mcp-config","m.json","--strict-mcp-config","--plugin-dir","/t","--append-system-prompt-file","p.md","--permission-mode","auto","--channels","plugin:discord","--restricted","--tools","Read,Grep","--dangerously-skip-permissions"]' \
    '["--bg","--dangerously-skip-permissions","--restricted","--tools","Read","--channels","c","--append-system-prompt-file","p","--plugin-dir","d","--strict-mcp-config","--mcp-config","m","--setting-sources","user","--settings","{\"a\":1}","--autocompact","9","--effort","low","--model","sonnet","--name","x"]')"
}

@test "a launch passes the prompt after --, a blank one too, and none without it, with output and exit code through" {
  claude_exits 3
  run -3 --separate-stderr harness_launch --name n -- 'Read your brief at /x.md'
  assert_equal "$output" 'out --bg --name n Read your brief at /x.md'
  assert_equal "$stderr" 'err --bg --name n Read your brief at /x.md'
  claude_exits 0
  run -0 harness_launch --mcp-config m --name n -- ''
  run -0 harness_launch --name n
  run -0 harness_launch --name n --
  run -0 harness_launch --mcp-config m
  run -0 harness_launch --tools Read
  run -0 harness_launch
  assert_equal "$(claude_argv)" "$(printf '%s\n' '["--bg","--name","n","Read your brief at /x.md"]' \
    '["--bg","--mcp-config","m","--name","n",""]' '["--bg","--name","n"]' '["--bg","--name","n"]' \
    '["--bg","--mcp-config","m"]' '["--bg","--tools","Read"]' '["--bg"]')"
}

@test "--dir runs the launch in that directory wherever it stands before --, leaving the caller's directory as it was" {
  local dir=$BATS_TEST_TMPDIR/work here=$PWD
  mkdir -p "$dir"
  run -0 harness_launch --dir "$dir" --name n
  run -0 harness_launch --name n --timeout 30 --dir "$dir" --model m -- p
  harness_launch --name n --dir "$dir" >/dev/null 2>&1
  assert_equal "$PWD" "$here"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$(printf '%s\n' "$dir" "$dir" "$dir")"
  assert_equal "$(claude_argv)" "$(printf '%s\n' '["--bg","--name","n"]' '["--bg","--name","n","--model","m","p"]' \
    '["--bg","--name","n"]')"
}

@test "--dir on a missing directory returns cd's failure with no claude call" {
  run -1 --separate-stderr harness_launch --dir "$BATS_TEST_TMPDIR/gone" --name n -- p
  assert_equal "$output" ''
  assert_contains "$stderr" "$BATS_TEST_TMPDIR/gone"
  assert_equal "$(claude_argv)" ''
}

@test "a launch refuses an unknown option, a missing value, another permission mode, a second prompt and a multi-value option right before the prompt, with exit 2 and no claude call" {
  local reason
  local -a call
  while IFS='|' read -r reason; do
    read -r -a call <<<"${reason%%:*}"
    run -2 --separate-stderr harness_launch "${call[@]}"
    assert_equal "$output" ''
    assert_equal "$stderr" "harness_launch: ${reason#*: }"
  done <<'EOF'
--name n --model: --model needs a value
--dir: --dir needs a value
--timeout: --timeout needs a value
--name: --name needs a value
--kill-after 5 --name n: unknown option --kill-after
--bg: unknown option --bg
--permission-mode auto: unknown option --permission-mode
--name n stray: unknown option stray
--permissions plan: --permissions takes auto or bypass, not plan
--permissions: --permissions needs a value
--name n -- one two: one prompt after --, not 2
--mcp-config m -- p: --mcp-config and --tools may not come right before the prompt
--tools Read -- p: --mcp-config and --tools may not come right before the prompt
--tools Read --dir /x -- p: --mcp-config and --tools may not come right before the prompt
--name n --mcp-config m --timeout 5 -- p: --mcp-config and --tools may not come right before the prompt
EOF
  assert_equal "$(claude_argv)" ''
}

@test "harness_session_id prints the first standalone 8 hex digits, and fails with none" {
  run -0 harness_session_id 'Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70'
  assert_equal "$output" 4d5e6f70
  run -0 harness_session_id $'banner\nsession a1b2c3d4 started; also 0f0f0f0f'
  assert_equal "$output" a1b2c3d4
  run -0 harness_session_id '4d5e6f70'
  assert_equal "$output" 4d5e6f70
  run -0 harness_session_id 'id:(deadbeef)'
  assert_equal "$output" deadbeef
  run -0 harness_session_id 'x4d5e6f70 4d5e6f701 4d5e6f7 _abcdef01 abcdef01_ 4D5E6F70 then 01234567'
  assert_equal "$output" 01234567
  run -1 harness_session_id 'Workspace not trusted: abcdef012 x1234abcd'
  assert_equal "$output" ''
  run -1 harness_session_id ''
  assert_equal "$output" ''
}

@test "harness_session_id reads what grep -oE '\\b[0-9a-f]{8}\\b' | head -n 1 reads, on every case above" {
  local text
  for text in 'Started background session 4d5e6f70 (assistant).' $'banner\nsession a1b2c3d4 started; also 0f0f0f0f' \
    'id:(deadbeef)' 'x4d5e6f70 4d5e6f701 4d5e6f7 _abcdef01 abcdef01_ 4D5E6F70 then 01234567' 'none here 12345'; do
    assert_equal "$(harness_session_id "$text" || true)" "$(grep -oE '\b[0-9a-f]{8}\b' <<<"$text" | head -n 1 || true)"
  done
}

@test "harness_untrusted and harness_promptless read Claude Code's two refusals" {
  run -0 harness_untrusted $'Error: Workspace not trusted. Run claude in /x first.'
  run -1 harness_untrusted 'Started background session 4d5e6f70'
  run -1 harness_untrusted ''
  run -0 harness_promptless 'Started background session 4d5e6f70; send a prompt to start it'
  run -1 harness_promptless 'Started background session 4d5e6f70'
  run -1 harness_promptless ''
}

@test "the words a message names each command with" {
  assert_equal "$HARNESS_LIST_WORDS" 'claude agents --json'
  assert_equal "$HARNESS_LIST_ALL_WORDS" 'claude agents --json --all'
  assert_equal "$HARNESS_VIEW_WORDS" 'claude agents'
  assert_equal "$HARNESS_STOP_WORDS" 'claude stop'
  assert_equal "$HARNESS_RM_WORDS" 'claude rm'
  assert_equal "$HARNESS_LAUNCH_WORDS" 'claude --bg'
}

@test "the library is sourced alone under set -euo pipefail, twice, with nothing readonly and nothing run" {
  run -0 --separate-stderr bash -c 'set -euo pipefail
    source "$1"; source "$1"
    HARNESS_LIST_WORDS=changed HARNESS_LAUNCH_WORDS=changed
    harness_stop 4d5e6f70 >/dev/null 2>&1
    echo "$HARNESS_LIST_WORDS $HARNESS_STOP_WORDS"' _ "$REPO_ROOT/bin/lib/harness.sh"
  assert_equal "$output" 'changed claude stop'
  assert_equal "$stderr" ''
  assert_equal "$(claude_argv)" '["stop","4d5e6f70"]'
}

@test "the library is a sourced file, mode 644, that sources nothing" {
  assert_equal "$(stat -c %a "$REPO_ROOT/bin/lib/harness.sh")" 644
  run -1 grep -nE '^[[:space:]]*(source|\.)[[:space:]]' "$REPO_ROOT/bin/lib/harness.sh"
}
