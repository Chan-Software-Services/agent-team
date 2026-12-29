#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
# lib/confine.py on macOS: Seatbelt, behind the switch ~/.config/agent-team/confine/seatbelt-on.
# No case runs on a Mac's kernel: tests/helpers/confine-seams.py makes this machine a Mac to the
# wrapper, with a stand-in for /usr/bin/sandbox-exec that records each profile it is given, confines
# nothing and then runs the command, as one already inside a sandbox to the wrapper. So what is held
# here is which commands reach sandbox-exec, with which profile and which variables, and never that
# the kernel refuses a write.
# The session directories are the real confine-session's, and a session's commands are driven as
# Claude Code drives them (tests/confine.bats says how).

load helpers/common

setup() {
  sandbox
  unset AGENT_TEAM_WORKTREE AGENT_TEAM_GIT_DIR CLAUDE_PROJECT_DIR CLAUDE_JOB_DIR CLAUDE_CODE_SHELL BASH_ENV ENV
  unset CONFINE_TEST_ABI CONFINE_TEST_FAIL CONFINE_TEST_SANDBOXED CONFINE_TEST_PLATFORM
  # Two tool directories a confined session's commands name: tests here say which commands are to
  # have no CARGO_HOME, and which no PLAYWRIGHT_BROWSERS_PATH.
  unset CARGO_HOME PLAYWRIGHT_BROWSERS_PATH
  BOX=$(realpath "$BATS_TEST_TMPDIR")/box
  HOME=$(realpath "$HOME") TEAM_HOME=$(realpath "$TEAM_HOME")
  WT=$BOX/wt GIT=$BOX/git STMP=$BOX/stmp LOG=$BOX/entries
  SDIR=$HOME/.config/agent-team/confine/T7/session.test
  SFILE=$SDIR/session.json PROGRAM=$SDIR/bash
  SWITCH=$HOME/.config/agent-team/confine/seatbelt-on
  mkdir -p "$WT" "$GIT" "$LOG" "$BOX/lib" "$HOME/.claude/jobs/0badc0de/tmp"
  # The writer and its wrapper as a Mac has them: its write sets' /proc row names a path that is
  # not there, as /proc is not on macOS.
  local file
  for file in confine-session confine-shell temp-files.sh; do
    link_shared "confine-seatbelt/$file" "$REPO_ROOT/bin/lib/$file" "$BOX/lib/$file"
  done
  cp "$BATS_TEST_DIRNAME/helpers/confine-seams.py" "$BOX/lib/confine.py"
  sed "s| tree /proc\$| tree $BOX/no-proc|" "$REPO_ROOT/bin/lib/confine-writes" >"$BOX/lib/confine-writes"
  # Each entry's profile is <n>.profile in LOG, and the command it was given <n>.command.
  CONFINE_TEST_SEATBELT=$(shared confine-seatbelt/sandbox-exec <<'STUB'
#!/usr/bin/env bash
[[ $1 == -p ]] || exit 64
n=$(($(find "$SEATBELT_LOG" -name '*.profile' | wc -l) + 1))
printf '%s' "$2" >"$SEATBELT_LOG/$n.profile"
printf '%s\n' "${@:3}" >"$SEATBELT_LOG/$n.command"
if [[ -n ${SEATBELT_REFUSES:-} ]]; then
  echo "sandbox-exec: sandbox_apply: Operation not permitted" >&2
  exit 71
fi
export CONFINE_TEST_SANDBOXED=1
exec "${@:3}"
STUB
  )
  export CONFINE_REAL=$REPO_ROOT/bin/lib/confine.py CONFINE_TEST_SEATBELT SEATBELT_LOG=$LOG
}

# A session's directory: session <role or builder> [<worktree>]
session() {
  local role=() worktree=${2:-$WT}
  [[ $1 == builder ]] ||
    role=(--role "$1" --axi-session "T7-$1" --ui "$TEAM_HOME/tasks/T7/ui" --chrome-mcp "$BOX/server.js")
  run -0 --separate-stderr "$BOX/lib/confine-session" write --dir "$SDIR" --task T7 --worktree "$worktree" \
    --git-dir "$GIT" --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$STMP" "${role[@]}"
  run -0 --separate-stderr "$BOX/lib/confine-session" job --dir "$SDIR" --session-id 0badc0de
}

# A Bash call as Claude Code runs it: <program> -c "<program> '<line>'": bash_call <command>
bash_call() {
  local line
  printf -v line '%q %q' "$PROGRAM" "$1"
  run --separate-stderr env -C "$WT" "$PROGRAM" -c "$line"
}

# How many times a command was given to sandbox-exec.
entries() { find "$LOG" -name '*.profile' | wc -l; }

UNCONFINED="confine: this machine has no Landlock (ABI 0), so this command runs unconfined; the text guard alone holds it"

@test "the switch on: a session's Bash call enters its profile once, by the shell form, and the prefix form then only runs the line" {
  session planner
  touch "$SWITCH"
  bash_call 'echo "$AGENT_TEAM_CONFINE_SHELL $AGENT_TEAM_CONFINE_PREFIX"'
  assert_equal "$status: $output: $stderr" "0: 1 1: "
  assert_equal "$(entries)" 1
  assert_equal "$(head -n 3 "$LOG/1.command")" "$(jq -r .shell "$SFILE")
--noprofile
-c"
}

@test "the switch off, as with no file: no command reaches sandbox-exec, and each runs unconfined with today's notice and variables" {
  local role
  for role in planner builder; do
    session "$role"
    rm -rf "${STMP:?}"
    bash_call 'echo "$TMPDIR [${AGENT_TEAM_CONFINE_WRITES-}${AGENT_TEAM_LEDGER_RELAY-}${MAC_CHROMIUM_TMPDIR-}${CARGO_HOME-}${CHROME_DEVTOOLS_AXI_CHROME_ARGS-}]"; touch "$HOME/outside"'
    assert_equal "$role: $status: $output" "$role: 0: $STMP []"
    assert_equal "$stderr" "$UNCONFINED"
    rm "$HOME/outside"
  done
  assert_equal "$(entries)" 0
}

@test "a session's login shell on a Mac reads no profile, so its commands find what the PATH it was launched with finds first" {
  local line switch launched=$PATH
  session planner
  # As macOS's /etc/profile does by path_helper, a login file puts a directory holding an older
  # bash ahead of the PATH the session was launched with.
  mkdir "$BOX/system"
  printf '#!/bin/sh\necho "bash 3.2"\n' >"$BOX/system/bash"
  chmod +x "$BOX/system/bash"
  echo "PATH=$BOX/system:\$PATH" >"$HOME/.bash_profile"
  printf -v line '%q %q' "$PROGRAM" 'echo "$PATH"'
  for switch in on off; do
    rm -f "$SWITCH"
    [[ $switch == off ]] || touch "$SWITCH"
    run --separate-stderr env -C "$WT" "$PROGRAM" -c -l "$line"
    assert_equal "$switch: $status: $output" "$switch: 0: $launched"
  done
  assert_equal "$(entries)" 1
  # Linux's login shell still reads it, as the user's own bash does; /etc/profile may add after.
  CONFINE_TEST_PLATFORM=linux CONFINE_TEST_ABI=0 run --separate-stderr env -C "$WT" "$PROGRAM" -c -l "$line"
  assert_equal "$status: ${output%%:"$launched"*}" "0: $BOX/system"
}

@test "the switch is macOS's alone: with it on, Linux's wrapper runs no sandbox-exec" {
  session planner
  touch "$SWITCH"
  # Linux's name whatever machine runs this, with the stand-in still where a Mac has sandbox-exec.
  CONFINE_TEST_PLATFORM=linux CONFINE_TEST_ABI=0 run --separate-stderr "$PROGRAM" -c 'echo "ran ${CHROME_DEVTOOLS_AXI_CHROME_ARGS-unset}"'
  assert_equal "$status: $output: $stderr" "0: ran unset: $UNCONFINED"
  assert_equal "$(entries)" 0
}

@test "the switch on: no variable says a session is inside its profile, only the kernel does" {
  session planner
  touch "$SWITCH"
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_CONFINE_SHELL=1 AGENT_TEAM_CONFINE_PREFIX=1 APP_SANDBOX_CONTAINER_ID=x \
    run --separate-stderr "$PROGRAM" 'echo ran'
  assert_equal "$status: $output: $stderr" "0: ran: "
  assert_equal "$(entries)" 1
  # Inside, the session's file still says what the command is and what it gets.
  CONFINE_TEST_SANDBOXED=1 run --separate-stderr "$PROGRAM" 'echo "$AGENT_TEAM_CONFINE_WRITES $TMPDIR"'
  assert_equal "$status: $output: $stderr" "0: 1 $STMP: "
  assert_equal "$(entries)" 1
}

@test "the switch on: a command gets its domain's variables, with macOS's paths, and a builder's no write set's" {
  session planner
  touch "$SWITCH"
  run --separate-stderr "$PROGRAM" 'echo "$AGENT_TEAM_CONFINE_WRITES|$AGENT_TEAM_LEDGER_RELAY|$TMPDIR|$MAC_CHROMIUM_TMPDIR|$CARGO_HOME|$PLAYWRIGHT_BROWSERS_PATH|$RUSTUP_HOME"'
  assert_equal "$status: $stderr" "0: "
  assert_equal "$output" "1|$STMP/ledger-relay.jsonl|$STMP|$STMP|$HOME/.cache/agent-team/sessions/T7/${SDIR##*/}/cargo|$HOME/Library/Caches/ms-playwright|$HOME/.rustup"
  # A topic's env object names no browsers, so it gets none.
  session topic
  run --separate-stderr "$PROGRAM" 'echo "$AGENT_TEAM_CONFINE_WRITES|$TMPDIR|${PLAYWRIGHT_BROWSERS_PATH-none}"'
  assert_equal "$status: $output: $stderr" "0: 1|$STMP|none: "
  session builder
  run --separate-stderr "$PROGRAM" 'echo "${AGENT_TEAM_CONFINE_WRITES-none}|$TMPDIR|$MAC_CHROMIUM_TMPDIR|${CARGO_HOME-none}"'
  assert_equal "$status: $output: $stderr" "0: none|$STMP|$STMP|none: "
}

@test "the switch on: Chrome is told to start no sandbox of its own only by the command that enters a write domain's profile" {
  local role chrome_args='echo "${CHROME_DEVTOOLS_AXI_CHROME_ARGS-unset}"'
  mkdir -p "$HOME/.config/agent-team/confine"
  touch "$SWITCH"
  for role in topic planner reviewer; do
    session "$role"
    bash_call "$chrome_args"
    assert_equal "$role: $status: $output: $stderr" "$role: 0: --no-sandbox: "
  done
  # Beside what the command already has, and once.
  CHROME_DEVTOOLS_AXI_CHROME_ARGS='--mute-audio --no-sandbox-and-elevated' bash_call "$chrome_args"
  assert_equal "$status: $output: $stderr" "0: --mute-audio --no-sandbox-and-elevated --no-sandbox: "
  CHROME_DEVTOOLS_AXI_CHROME_ARGS='--no-sandbox --mute-audio' bash_call "$chrome_args"
  assert_equal "$status: $output: $stderr" "0: --no-sandbox --mute-audio: "
  # A command some other sandbox holds is not known to be in this profile.
  CONFINE_TEST_SANDBOXED=1 bash_call "$chrome_args"
  assert_equal "$status: $output: $stderr" "0: unset: "
  # A builder's profile bounds no write of Chrome's but a removal.
  session builder
  bash_call "$chrome_args"
  assert_equal "$status: $output: $stderr" "0: unset: "
}

# What the write domain's profile holds after its own paths.
DEVICES_AND_BROKERS='(allow file-write-data (literal "/dev/zero") (literal "/dev/dtracehelper") (literal "/dev/tty"))
(allow file-write-data (regex #"^/dev/fd/[0-9]+$"))
(deny lsopen)
(deny appleevent-send)
(if (defined? '\''job-creation) (deny job-creation))
(if (defined? '\''user-preference-write) (deny user-preference-write))'

@test "a planner's and a reviewer's profile denies every write, then allows its write set's directories and, for their content alone, its files" {
  local role ui
  mkdir -p "$HOME/.config/agent-team/confine"
  touch "$SWITCH"
  for role in planner reviewer; do
    session "$role"
    rm -f "${LOG:?}"/*
    run -0 --separate-stderr "$PROGRAM" true
    ui=''
    [[ $role == reviewer ]] || ui="
(allow file-write* (subpath \"$TEAM_HOME/tasks/T7/ui\"))"
    assert_equal "$(<"$LOG/1.profile")" "(version 1)
(allow default)
(allow process-exec (with no-sandbox) (literal \"/bin/ps\"))
(deny file-write*)
(allow file-write* (subpath \"$WT/.scratch\"))
(allow file-write* (subpath \"$STMP\"))
(allow file-write* (subpath \"$HOME/.chrome-devtools-axi/sessions/T7-$role\"))$ui
(allow file-write* (subpath \"$WT\"))
(allow file-write* (subpath \"$HOME/.local/state/agent-team/stacks\"))
(allow file-write* (subpath \"$HOME/.local/state/agent-team/capacity\"))
(allow file-write* (subpath \"$HOME/.cache/agent-team/sessions/T7/${SDIR##*/}\"))
(allow file-write* (subpath \"$HOME/.claude/jobs/0badc0de/tmp\"))
(deny file-write-unlink (literal \"$STMP\"))
(deny file-write-unlink (literal \"$HOME/.chrome-devtools-axi/sessions/T7-$role\"))${ui/allow file-write\* (subpath/deny file-write-unlink (literal}
(deny file-write-unlink (literal \"$WT\"))
(deny file-write-unlink (literal \"$HOME/.local/state/agent-team/stacks\"))
(deny file-write-unlink (literal \"$HOME/.local/state/agent-team/capacity\"))
(deny file-write-unlink (literal \"$HOME/.cache/agent-team/sessions/T7/${SDIR##*/}\"))
(deny file-write-unlink (literal \"$HOME/.claude/jobs/0badc0de/tmp\"))
(allow file-write-data (literal \"/dev/null\"))
(allow file-write-data (literal \"$HOME/.local/state/agent-team/stacks.lock\"))
(allow file-write-data (literal \"$HOME/.local/state/agent-team/capacity.lock\"))
(allow file-write-data (literal \"$HOME/.local/state/agent-team/heavy.lock\"))
$DEVICES_AND_BROKERS"
  done
}

@test "a topic's profile allows its task directory, its tmps, its images and Chrome's state alone" {
  session topic
  touch "$SWITCH"
  run -0 --separate-stderr "$PROGRAM" true
  assert_equal "$(<"$LOG/1.profile")" "(version 1)
(allow default)
(allow process-exec (with no-sandbox) (literal \"/bin/ps\"))
(deny file-write*)
(allow file-write* (subpath \"$WT/.scratch\"))
(allow file-write* (subpath \"$STMP\"))
(allow file-write* (subpath \"$HOME/.chrome-devtools-axi/sessions/T7-topic\"))
(allow file-write* (subpath \"$TEAM_HOME/tasks/T7/ui\"))
(allow file-write* (subpath \"$HOME/.claude/jobs/0badc0de/tmp\"))
(deny file-write-unlink (literal \"$WT/.scratch\"))
(deny file-write-unlink (literal \"$STMP\"))
(deny file-write-unlink (literal \"$HOME/.chrome-devtools-axi/sessions/T7-topic\"))
(deny file-write-unlink (literal \"$TEAM_HOME/tasks/T7/ui\"))
(deny file-write-unlink (literal \"$HOME/.claude/jobs/0badc0de/tmp\"))
(allow file-write-data (literal \"/dev/null\"))
$DEVICES_AND_BROKERS"
}

@test "a builder's profile denies only removes and renames, and allows them beneath each of its roots" {
  mkdir -p "$HOME/.local/state/agent-team" "$HOME/.cargo"
  session builder
  touch "$SWITCH"
  run -0 --separate-stderr "$PROGRAM" true
  assert_equal "$(<"$LOG/1.profile")" "(version 1)
(allow default)
(allow process-exec (with no-sandbox) (literal \"/bin/ps\"))
(deny file-write-unlink)
(allow file-write-unlink (subpath \"$WT\"))
(allow file-write-unlink (subpath \"$GIT\"))
(allow file-write-unlink (subpath \"$HOME/.claude/jobs/0badc0de/tmp\"))
(allow file-write-unlink (subpath \"$STMP\"))
(allow file-write-unlink (subpath \"$HOME/.local/state/agent-team\"))
(allow file-write-unlink (subpath \"$HOME/.cargo\"))
(deny file-write-unlink (literal \"$WT\"))
(deny file-write-unlink (literal \"$GIT\"))
(deny file-write-unlink (literal \"$HOME/.claude/jobs/0badc0de/tmp\"))
(deny file-write-unlink (literal \"$STMP\"))
(deny file-write-unlink (literal \"$HOME/.local/state/agent-team\"))
(deny file-write-unlink (literal \"$HOME/.cargo\"))"
}

@test "a profile's paths are resolved through links, and a quote or a backslash in one stays inside its string" {
  # shellcheck disable=SC1003 # the last backslash is the path's own
  local odd=$BOX'/real/a"))(allow file-write*)(x "\b\'
  mkdir -p "$odd"
  ln -s "$BOX/real" "$BOX/link"
  session builder "$BOX/link/${odd##*/}"
  STMP=$BOX/link/stmp session planner "$BOX/link/${odd##*/}"
  touch "$SWITCH"
  run -0 --separate-stderr "$PROGRAM" true
  assert_contains "$(<"$LOG/1.profile")" "(allow file-write* (subpath \"$BOX"'/real/a\"))(allow file-write*)(x \"\\b\\"))'
  assert_contains "$(<"$LOG/1.profile")" "(allow file-write* (subpath \"$BOX/real/stmp\"))"
  run -1 grep -F "$BOX/link" "$LOG/1.profile"
}

# The program must end with <status> and <text> as its stderr, and the command not run: nothing_ran
# <status> <text>
nothing_ran() {
  local form
  for form in prefix shell; do
    if [[ $form == prefix ]]; then
      run --separate-stderr "$PROGRAM" "touch $WT/ran"
    else
      run --separate-stderr "$PROGRAM" -c "touch $WT/ran"
    fi
    assert_equal "$form: $status: $output: $stderr" "$form: $1: : $2"
    [[ ! -e $WT/ran ]]
  done
}

@test "the switch on: a profile that cannot be built or entered, or a kernel that cannot say whether one holds, runs nothing" {
  local odd=$BOX/a$'\n'b broken
  session planner
  touch "$SWITCH"
  SEATBELT_REFUSES=1 nothing_ran 71 "sandbox-exec: sandbox_apply: Operation not permitted"
  assert_equal "$(entries)" 2
  CONFINE_TEST_SEATBELT=$BOX/missing nothing_ran 3 "confine: cannot enter the Seatbelt profile: $BOX/missing is no program"
  broken=$(shared confine-seatbelt/broken <<<'#!/missing/interpreter')
  CONFINE_TEST_SEATBELT=$broken nothing_ran 3 "confine: cannot enter the Seatbelt profile: cannot run $broken: No such file or directory"
  # A sandbox-exec the command itself names, not put in front by the wrapper, is a command like any
  # other.
  CONFINE_TEST_SEATBELT=$broken CONFINE_TEST_SANDBOXED=1 \
    run -127 --separate-stderr python3 -I "$BOX/lib/confine.py" --session "$SFILE" -- "$broken" -p x true
  assert_equal "$output: $stderr" ": confine: cannot run $broken: No such file or directory"
  CONFINE_TEST_SANDBOXED=missing nothing_ran 3 "confine: cannot ask the kernel whether this process is sandboxed: this system has no sandbox_check"
  CONFINE_TEST_SANDBOXED=-1 nothing_ran 3 "confine: cannot ask the kernel whether this process is sandboxed: sandbox_check answered -1"
  # A first word that sandbox-exec would read as its own option, such as a second profile.
  run --separate-stderr python3 -I "$BOX/lib/confine.py" --session "$SFILE" -- -p '(version 1)(allow default)' touch "$WT/ran"
  assert_equal "$status: $output: $stderr" "3: : confine: cannot run -p: sandbox-exec would read it as an option"
  mkdir "$odd"
  session planner "$odd"
  nothing_ran 3 "confine: cannot build the Seatbelt profile: the path '$BOX/a\\nb/.scratch' holds a control character"
  assert_equal "$(entries)" 2
  [[ ! -e $WT/ran ]]
}

@test "a switch that cannot be looked up runs nothing, and one that is there with any content is on" {
  session planner
  echo off >"$SWITCH"
  run --separate-stderr "$PROGRAM" 'echo ran'
  assert_equal "$status: $output: $stderr" "0: ran: "
  assert_equal "$(entries)" 1
  # The session file, read from elsewhere, names a home whose ~/.config/agent-team is a file.
  mkdir -p "$BOX/home/.config"
  : >"$BOX/home/.config/agent-team"
  jq --arg home "$BOX/home" '.home = $home' "$SFILE" >"$BOX/session.json"
  chmod 400 "$BOX/session.json"
  run --separate-stderr python3 -I "$BOX/lib/confine.py" --session "$BOX/session.json" -- touch "$WT/ran"
  assert_equal "$status: $stderr" "3: confine: cannot read the switch $BOX/home/.config/agent-team/confine/seatbelt-on: Not a directory"
  [[ ! -e $WT/ran ]]
}

@test "the tool directories a session running the suite names reach no command here that is to have none" {
  CARGO_HOME=$BATS_TEST_TMPDIR/outer/cargo PLAYWRIGHT_BROWSERS_PATH=$BATS_TEST_TMPDIR/outer/browsers \
    run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" \
    -f 'a command gets its domain' "$BATS_TEST_FILENAME"
  assert_contains "$output" "ok 1 "
}
