#!/usr/bin/env bats
# bin/lib/opencode-gate: the gate's opencode, installed as ~/.no-mistakes/bin/opencode-gate and
# named by config.yaml's agent_path_override, run here with a fake opencode on PATH; and
# bin/lib/opencode-guard/, the OpenCode 2 command-guard plugin it loads, whose execute.before
# handler tests/helpers/opencode-driver.mjs calls as OpenCode 2 does through
# tests/helpers/opencode-host.mjs, with this checkout's command-guard or a stand-in.

load helpers/common

setup() {
  sandbox
  stub_command opencode
  # --version prints OPENCODE_VERSION_OUT (unset: OpenCode 2's own form), any other call its
  # environment and arguments.
  stub_script opencode <<'EOF'
if [[ ${1-} == --version ]]; then
  [[ -z ${OPENCODE_VERSION_OUT+x} ]] && echo "opencode v2.5.1" || printf '%b' "$OPENCODE_VERSION_OUT"
  exit 0
fi
printf 'OPENCODE_CONFIG=%s\n' "${OPENCODE_CONFIG-unset}"
printf 'OPENCODE_CONFIG_CONTENT=%s\n' "${OPENCODE_CONFIG_CONTENT-unset}"
printf 'OPENCODE_DISABLE_CLAUDE_CODE=%s\n' "${OPENCODE_DISABLE_CLAUDE_CODE-unset}"
printf 'OPENCODE_DISABLE_AUTOUPDATE=%s\n' "${OPENCODE_DISABLE_AUTOUPDATE-unset}"
printf 'OPENCODE_DISABLE_PROJECT_CONFIG=%s\n' "${OPENCODE_DISABLE_PROJECT_CONFIG-unset}"
printf 'OPENCODE_CONFIG_PROJECT_DISABLE=%s\n' "${OPENCODE_CONFIG_PROJECT_DISABLE-unset}"
printf 'arg=%s\n' "$@"
EOF
  install -m 755 "$REPO_ROOT/bin/lib/opencode-gate" "$BATS_TEST_TMPDIR/opencode-gate"
  PLUGIN=$HOME/agent-team/bin/lib/opencode-guard
  mkdir -p "${PLUGIN%/*}"
  cp -R "$REPO_ROOT/bin/lib/opencode-guard" "$PLUGIN"
  WT=$BATS_TEST_TMPDIR/worktree
  mkdir -p "$WT/build" "$WT/src"
  DRIVER=$REPO_ROOT/tests/helpers/opencode-driver.mjs
  GUARD_DIR=$REPO_ROOT/bin/lib/opencode-guard
}

# The plugin's handler on a shell call of <command> in the worktree, with this checkout's guard:
# handle <command> [<workdir>]
handle() {
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" shell \
    "$(jq -cn --arg c "$1" --arg w "${2-}" '{command: $c, description: "d"} + if $w == "" then {} else {workdir: $w} end')"
}

# A stand-in command-guard beside a copy of the plugin, running <body> after it saves its input
# and environment: fake_guard <body>
fake_guard() {
  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/bin/lib" "$code/bin/hooks"
  cp -R "$GUARD_DIR" "$code/bin/lib/"
  cp "$REPO_ROOT/bin/lib/gate-claude-settings.json" "$code/bin/lib/"
  { echo '#!/usr/bin/env bash'; echo "cat >'$BATS_TEST_TMPDIR/input.json'; env >'$BATS_TEST_TMPDIR/env.txt'"; echo "$1"; } >"$code/bin/hooks/command-guard"
  chmod +x "$code/bin/hooks/command-guard"
  FAKE_PLUGIN=$code/bin/lib/opencode-guard
}

# Give the command-guard hook in fake_guard's copy of the gate settings the timeout <json>:
# guard_time <json>
guard_time() {
  jq --argjson time "$1" '(.hooks.PreToolUse[].hooks[] | select(.command | contains("command-guard")) | .timeout) = $time' \
    "$REPO_ROOT/bin/lib/gate-claude-settings.json" >"$BATS_TEST_TMPDIR/code/bin/lib/gate-claude-settings.json"
}

@test "it runs opencode with the gate-only config, the command-guard plugin directory and without Claude Code's, the worktree's own config or the updater, every argument passed as it came" {
  local expected="OPENCODE_CONFIG=$HOME/.no-mistakes/opencode-gate.json
OPENCODE_CONFIG_CONTENT={\"plugins\":[\"$PLUGIN\"],\"instructions\":[\"$HOME/agent-team/bin/lib/gate-rules.md\"],\"formatter\":false}
OPENCODE_DISABLE_CLAUDE_CODE=1
OPENCODE_DISABLE_AUTOUPDATE=1
OPENCODE_DISABLE_PROJECT_CONFIG=1
OPENCODE_CONFIG_PROJECT_DISABLE=unset
arg=serve
arg=--hostname
arg=127.0.0.1
arg=a b"
  # A value set before the wrapper runs is overridden. OPENCODE_CONFIG_PROJECT_DISABLE is the
  # switch's other name, which OpenCode reads first when set.
  run -0 env OPENCODE_CONFIG=/elsewhere.json OPENCODE_CONFIG_CONTENT='{"plugins":[]}' OPENCODE_DISABLE_AUTOUPDATE=0 \
    OPENCODE_DISABLE_PROJECT_CONFIG=0 OPENCODE_CONFIG_PROJECT_DISABLE=0 \
    "$BATS_TEST_TMPDIR/opencode-gate" serve --hostname 127.0.0.1 'a b'
  assert_equal "$output" "$expected"
  # With none of them set, as on the gate, where only the wrapper's export gives opencode each: a
  # variable set before the wrapper runs reaches opencode from the wrapper's assignment alone.
  run -0 env -u OPENCODE_CONFIG -u OPENCODE_CONFIG_CONTENT -u OPENCODE_DISABLE_CLAUDE_CODE -u OPENCODE_DISABLE_AUTOUPDATE \
    -u OPENCODE_DISABLE_PROJECT_CONFIG -u OPENCODE_CONFIG_PROJECT_DISABLE \
    "$BATS_TEST_TMPDIR/opencode-gate" serve --hostname 127.0.0.1 'a b'
  assert_equal "$output" "$expected"
  run -0 jq -r '.plugins[0]' <<<"$(sed -n 's/^OPENCODE_CONFIG_CONTENT=//p' <<<"$output")"
  assert_equal "$output" "$PLUGIN"
}

@test "it is opencode itself once started: its exit code is opencode's, and --version reaches it as it came" {
  stub_script opencode <<'EOF'
[[ ${1-} != --version ]] || { echo "opencode v2.5.1"; exit 0; }
exit 3
EOF
  run -3 "$BATS_TEST_TMPDIR/opencode-gate" run
  run -0 "$BATS_TEST_TMPDIR/opencode-gate" --version
  assert_equal "$output" "opencode v2.5.1"
}

@test "it starts no opencode that would run the gate's agents unguarded: no plugin, no tool list, or a HOME the JSON cannot hold" {
  rm "$PLUGIN/tools.js"
  run -1 --separate-stderr "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: no tool list at $PLUGIN/tools.js, which the command-guard plugin loads, so the gate's agents would run unguarded; the code checkout is ~/agent-team"
  assert_equal "$output" ""
  rm "$PLUGIN/server.js"
  run -1 --separate-stderr "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: no command-guard plugin at $PLUGIN/server.js, so the gate's agents would run unguarded; the code checkout is ~/agent-team"
  assert_equal "$output" ""
  local odd=$BATS_TEST_TMPDIR/'odd"home'
  mkdir -p "$odd/agent-team/bin/lib"
  cp -R "$REPO_ROOT/bin/lib/opencode-guard" "$odd/agent-team/bin/lib/"
  run -1 --separate-stderr env HOME="$odd" "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: HOME ($odd) holds a quote or a backslash, so it cannot name the command-guard plugin $odd/agent-team/bin/lib/opencode-guard; the gate's agents would run unguarded"
  assert_equal "$output" ""
}

@test "it starts only OpenCode 2: opencode v2.5.1 and a bare 2.5.1 pass, OpenCode 1's version, something unreadable or nothing is refused with nothing on stdout" {
  local tail=", not OpenCode 2, whose plugin API the command-guard plugin is written for; the gate's agents would run unguarded"
  run -0 env OPENCODE_VERSION_OUT='opencode v2.5.1\n' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_contains "$output" "arg=serve"
  run -0 env OPENCODE_VERSION_OUT='2.5.1\n' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_contains "$output" "arg=serve"
  run -1 --separate-stderr env OPENCODE_VERSION_OUT='1.18.30\n' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: opencode --version says 1.18.30$tail"
  assert_equal "$output" ""
  # --version itself runs the check too, as no-mistakes' own probe calls it.
  run -1 --separate-stderr env OPENCODE_VERSION_OUT='opencode v1.19.6\n' "$BATS_TEST_TMPDIR/opencode-gate" --version
  assert_equal "$stderr" "opencode-gate: opencode --version says opencode v1.19.6$tail"
  assert_equal "$output" ""
  run -1 --separate-stderr env OPENCODE_VERSION_OUT='unknown\nopencode v2.5.1\n' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: opencode --version says unknown$tail"
  run -1 --separate-stderr env OPENCODE_VERSION_OUT='opencode v2.x\n' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: opencode --version says opencode v2.x$tail"
  run -1 --separate-stderr env OPENCODE_VERSION_OUT='' "$BATS_TEST_TMPDIR/opencode-gate" serve
  assert_equal "$stderr" "opencode-gate: opencode --version says nothing$tail"
  assert_equal "$output" ""
}

@test "the plugin refuses a shell call command-guard refuses, with its stderr, its checks line last, and the gate agent's suffix, even with a worker's role set" {
  AGENT_TEAM_ROLE=builder handle 'killall load-check-probe-no-such-process'
  assert_contains "$output" "refused: Blocked by command-guard: a kill by name or pattern (killall), "
  assert_contains "$output" ". A guardrail: do not reach it another way."
  assert_equal "${output##*$'\n'}" "command-guard checks: arguments, input, command, triggers, rules; refused at rules:kill-by-name."
  handle 'pgrep -f "vite preview" | xargs -r kill'
  assert_contains "$output" "refused: Blocked by command-guard: a kill of PIDs read from input"
  handle 'rm -r /load-check-probe-no-such-dir'
  assert_contains "$output" "refused: Blocked by command-guard: a recursive delete of /load-check-probe-no-such-dir, which is outside your worktree and your job's tmp"
  CLAUDE_JOB_DIR=$BATS_TEST_TMPDIR handle "rm -r $BATS_TEST_TMPDIR/tmp/x"
  assert_contains "$output" "refused: Blocked by command-guard: a recursive delete of $BATS_TEST_TMPDIR/tmp/x, which is outside your worktree"
}

@test "the plugin passes a shell call command-guard passes, judged in the session's directory and the call's workdir" {
  handle 'git status'
  assert_equal "$output" passed
  handle 'rm -r build'
  assert_equal "$output" passed
  handle 'rm -r ../src' build
  assert_equal "$output" passed
  handle 'rm -r ../../outside' build
  assert_contains "$output" "refused: Blocked by command-guard: a recursive delete of $BATS_TEST_TMPDIR/outside, which is outside"
}

@test "the plugin gives command-guard a Claude-shaped input, the project directory as CLAUDE_PROJECT_DIR when it is a string other than /, and no role or job tmp" {
  fake_guard 'exit 0'
  run -0 env AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T1 CLAUDE_JOB_DIR=/job CLAUDE_PROJECT_DIR=/elsewhere \
    node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls","workdir":"src"}'
  assert_equal "$output" passed
  run -0 jq -c . "$BATS_TEST_TMPDIR/input.json"
  assert_equal "$output" "$(jq -cn --arg d "$WT/src" '{tool_name: "Bash", tool_input: {command: "ls"}, cwd: $d}')"
  run -0 grep -E '^(AGENT_TEAM_ROLE|AGENT_TEAM_TASK|CLAUDE_JOB_DIR|CLAUDE_PROJECT_DIR)=' "$BATS_TEST_TMPDIR/env.txt"
  assert_equal "$output" "CLAUDE_PROJECT_DIR=$WT"
  # A call with no workdir runs in the session's directory.
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT/src" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" passed
  assert_equal "$(jq -r .cwd "$BATS_TEST_TMPDIR/input.json")" "$WT/src"
  # An absolute workdir stands as it is; a project directory of / leaves command-guard its own
  # lookup.
  run -0 env CLAUDE_PROJECT_DIR=/elsewhere node "$DRIVER" "$FAKE_PLUGIN" "$WT" / shell '{"command":"ls","workdir":"/abs"}'
  assert_equal "$output" passed
  assert_equal "$(jq -r .cwd "$BATS_TEST_TMPDIR/input.json")" /abs
  run -1 grep '^CLAUDE_PROJECT_DIR=' "$BATS_TEST_TMPDIR/env.txt"
}

@test "the plugin refuses when command-guard cannot decide: another exit, a signal, no guard to start, or a command that is not a string, each ending with its checks line" {
  local suffix="; a guardrail, so do not reach it another way."
  local at_guard=$'\nopencode-guard checks: command, guard; could not decide at guard.'
  fake_guard 'echo "python3: not found" >&2; exit 1'
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "refused: Blocked by command-guard: it exited 1: python3: not found$suffix$at_guard"
  fake_guard 'exit 2'
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "refused: Blocked by command-guard: it exited 2$suffix$at_guard"
  fake_guard 'kill -9 $$'
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "refused: Blocked by command-guard: it was ended by SIGKILL$suffix$at_guard"
  chmod -x "$BATS_TEST_TMPDIR/code/bin/hooks/command-guard"
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "refused: Blocked by command-guard: it could not start (spawn $BATS_TEST_TMPDIR/code/bin/hooks/command-guard EACCES)$suffix$at_guard"
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" shell '{"command":["ls"]}'
  assert_equal "$output" "refused: Blocked by command-guard: it could not read the shell call's command (input.command, a string)$suffix"$'\nopencode-guard checks: command; could not decide at command.'
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" shell '{}'
  assert_equal "$output" "refused: Blocked by command-guard: it could not read the shell call's command (input.command, a string)$suffix"$'\nopencode-guard checks: command; could not decide at command.'
}

@test "the plugin refuses a command-guard that runs past the settings' time, with its checks line" {
  local refused="refused: Blocked by command-guard: it was ended by SIGTERM; a guardrail, so do not reach it another way."$'\nopencode-guard checks: command, guard; could not decide at guard.'
  # The second guard runs 2 seconds, as long as the one that passes at 5 seconds in the next test,
  # so no limit of the plugin's own, whatever its length, gives both outcomes.
  local body
  for body in 'exec sleep 30' 'exec sleep 2'; do
    fake_guard "$body"
    guard_time 1
    run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
    assert_equal "$output" "$refused"
  done
}

@test "the plugin passes a shell call whose command-guard ends inside the settings' time" {
  fake_guard 'sleep 2; exit 0'
  guard_time 5
  run -0 node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" passed
}

@test "the plugin refuses a shell call, running no command-guard, when the gate's settings give it no time" {
  local start="refused: Blocked by command-guard: its time could not be read from gate-claude-settings.json ("
  local end="); a guardrail, so do not reach it another way."$'\nopencode-guard checks: command, guard; could not decide at guard.'
  local settings=$BATS_TEST_TMPDIR/code/bin/lib/gate-claude-settings.json
  fake_guard 'exit 0'
  local call=(node "$DRIVER" "$FAKE_PLUGIN" "$WT" "$WT" shell '{"command":"ls"}')
  rm "$settings"
  run -0 "${call[@]}"
  assert_equal "$output" "${start}ENOENT: no such file or directory, open '$settings'$end"
  echo 'not json' >"$settings"
  run -0 "${call[@]}"
  [[ $output == "$start"*"is not valid JSON$end" ]]
  # A settings file whose one hook runs something else.
  echo '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"another-hook","timeout":60}]}]}}' >"$settings"
  run -0 "${call[@]}"
  assert_equal "$output" "${start}it has no PreToolUse hook whose command names command-guard$end"
  local time
  for time in '"60"' 0; do
    guard_time "$time"
    run -0 "${call[@]}"
    assert_equal "$output" "${start}its command-guard hook's timeout is $time, no positive number$end"
  done
  [[ ! -e $BATS_TEST_TMPDIR/input.json ]]
}

# The plugin finds its time by these names, so a rename in the gate's settings turns this red
# rather than leave the gate refusing every shell call.
@test "the gate's settings have the command-guard hook the plugin reads, with a number for its time" {
  run -0 jq -c '[.hooks.PreToolUse[].hooks[] | select(.command | contains("command-guard")) | .timeout | type]' \
    "$REPO_ROOT/bin/lib/gate-claude-settings.json"
  assert_equal "$output" '["number"]'
}

@test "the plugin refuses a Code Mode execute call, and passes each tool its list allows" {
  local refused="refused: Blocked by opencode-guard: Code Mode's execute tool is off on the gate; run each command with the shell tool; a guardrail, so do not reach it another way."
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" execute '{"code":"await tool.call(\"shell\", {command: \"ls\"})"}'
  assert_equal "$output" "$refused"$'\nopencode-guard checks: tool; refused at tool:execute.'
  local tool
  for tool in read write edit patch glob grep question skill subagent webfetch websearch; do
    run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" "$tool" '{"filePath":"/etc/hosts"}'
    assert_equal "$output" passed
  done
}

# The names: one no OpenCode has, OpenCode 1's shell and subagent tools, tools of OpenCode 2.5.1 the
# list leaves out (behind a flag, inside Code Mode, of the browser plugin), an MCP server's tool by
# the name the hook gets, three names every JavaScript object answers to, and two of the list's own
# names in another case.
@test "the plugin refuses a tool its list does not name, saying who may judge it and where, with its checks line" {
  local tool start="is not on the gate's list of tools, so it is off on the gate until Daniel judges it and gives it a row in bin/lib/opencode-guard/tools.js; the gate's tools are shell, "
  for tool in some_new_tool bash task todowrite request_secret automation_list automation_delete \
    opencode_worktree_list opencode_worktree_create machine_copy generate_image browser_evaluate \
    github_create_issue toString constructor __proto__ Shell READ; do
    run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" "$tool" '{"command":"rm -r /load-check-probe-no-such-dir"}'
    [[ ${lines[0]} == "refused: Blocked by opencode-guard: the $tool tool $start"* ]]
    [[ ${lines[0]} == *"; a guardrail, so do not reach it another way." ]]
    assert_equal "${lines[1]}" "opencode-guard checks: tool; refused at tool:$tool."
    assert_equal "${#lines[@]}" 2
  done
  # A name that would break the refusal's lines is shown as a JSON string, so the checks line stays
  # the last of two.
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" $'new\ntool' '{}'
  [[ ${lines[0]} == 'refused: Blocked by opencode-guard: the "new\ntool" tool '"$start"* ]]
  assert_equal "${lines[1]}" 'opencode-guard checks: tool; refused at tool:"new\ntool".'
  assert_equal "${#lines[@]}" 2
  # So is an empty name, and one over 80 characters, whose JSON string is cut to its first 80.
  local long shown
  long=$(printf 'a%.0s' {1..200})
  shown="\"${long:0:79}"
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" "" '{}'
  [[ ${lines[0]} == 'refused: Blocked by opencode-guard: the "" tool '"$start"* ]]
  assert_equal "${lines[1]}" 'opencode-guard checks: tool; refused at tool:"".'
  assert_equal "${#lines[@]}" 2
  run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" "$long" '{}'
  [[ ${lines[0]} == "refused: Blocked by opencode-guard: the $shown tool $start"* ]]
  assert_equal "${lines[1]}" "opencode-guard checks: tool; refused at tool:$shown."
  assert_equal "${#lines[@]}" 2
}

@test "the plugin's tool list gives each name one of three verdicts and a reason: shell judged, four refused whole, eleven allowed" {
  run -0 node --input-type=module -e '
    const { tools } = await import(process.argv[1]);
    for (const verdict of ["judged", "refused", "allowed"]) {
      console.log(`${verdict}: ${Object.keys(tools).filter((name) => tools[name].verdict === verdict).sort().join(" ")}`);
    }
    const bad = Object.keys(tools).filter((name) => {
      const row = tools[name];
      return !["judged", "refused", "allowed"].includes(row.verdict) || typeof row.why !== "string" || row.why.length < 20;
    });
    console.log(`bad: ${bad.join(" ")}`);
  ' "$GUARD_DIR/tools.js"
  assert_equal "${lines[0]}" "judged: shell"
  assert_equal "${lines[1]}" "refused: automation_create execute opencode_session_move opencode_worktree_remove"
  assert_equal "${lines[2]}" "allowed: edit glob grep patch question read skill subagent webfetch websearch write"
  assert_equal "${lines[3]}" "bad: "
}

@test "the plugin refuses each tool OpenCode 2.5.1 adds that runs or deletes outside command-guard, with its checks line" {
  local tool
  for tool in automation_create opencode_worktree_remove opencode_session_move; do
    run -0 node "$DRIVER" "$GUARD_DIR" "$WT" "$WT" "$tool" '{"command":"rm -rf /tmp/x"}'
    [[ ${lines[0]} == "refused: Blocked by opencode-guard: the $tool tool is off on the gate, since "* ]]
    [[ ${lines[0]} == *"; a guardrail, so do not reach it another way." ]]
    assert_equal "${lines[1]}" "opencode-guard checks: tool; refused at tool:$tool."
    assert_equal "${#lines[@]}" 2
  done
}

@test "the plugin module is OpenCode 2's: one default export, a string id and a function setup, and no other export" {
  run -0 node --input-type=module -e "const m = await import('$GUARD_DIR/server.js'); console.log(Object.keys(m).join(' '), typeof m.default.id, typeof m.default.setup, Object.keys(m.default).sort().join(' '))"
  assert_equal "$output" "default string function id setup"
}

@test "the test host refuses a plugin directory with neither server.js nor index.js, or a module without the {id, setup} default, each naming why, and loads index.js when there is no server.js" {
  local dir=$BATS_TEST_TMPDIR/plugins
  mkdir -p "$dir/empty" "$dir/named" "$dir/noid" "$dir/index"
  run -0 node "$DRIVER" "$dir/empty" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "load failed: Plugin entrypoint not found: $dir/empty (it holds neither server.js nor index.js)"
  echo 'export const CommandGuard = async () => ({});' >"$dir/named/server.js"
  run -0 node "$DRIVER" "$dir/named" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "load failed: Plugin must export a default definition with an id and an effect or setup function."
  echo 'export default { setup() {} };' >"$dir/noid/server.js"
  run -0 node "$DRIVER" "$dir/noid" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "load failed: Plugin must export a default definition with an id and an effect or setup function."
  echo 'export default { id: "i", setup(ctx) { return ctx.tool.hook("execute.before", () => { throw new Error("from index"); }); } };' >"$dir/index/index.js"
  run -0 node "$DRIVER" "$dir/index" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" "refused: from index"
  # server.js wins over index.js, as OpenCode 2's entry order does.
  echo 'export default { id: "s", setup() {} };' >"$dir/index/server.js"
  run -0 node "$DRIVER" "$dir/index" "$WT" "$WT" shell '{"command":"ls"}'
  assert_equal "$output" passed
}

@test "the SOP's hand probe command runs as pasted: the wrapper's source, not executable, through /bin/sh, with a scratch directory made by the command itself" {
  # The command is the SOP's code span, read out of it and run unchanged by bash, in a HOME whose
  # agent-team is this checkout and whose PATH finds a fake OpenCode 2.
  local sop=$REPO_ROOT/sops/machine-setup.md command
  command=$(grep -o '`node ~/agent-team/bin/lib/opencode-probe.mjs[^`]*`' "$sop")
  assert_equal "$(grep -c . <<<"$command")" 1
  command=${command#\`}
  command=${command%\`}
  [[ $command == *'"$(mktemp -d)"'* ]]
  [[ ! -x $REPO_ROOT/bin/lib/opencode-gate ]]
  rm -rf "${HOME:?}/agent-team"
  ln -s "$REPO_ROOT" "$HOME/agent-team"
  stub_script opencode <<EOF2
exec node '$REPO_ROOT/tests/helpers/fake-opencode.mjs' "\$@"
EOF2
  run -0 bash -c "$command"
  assert_contains "$output" 'refused the denied shell call'
  assert_contains "$output" 'and passed the allowed one'
  assert_equal "$(grep -c . <<<"$output")" 1
}

@test "the probe starts an executable wrapper directly and a wrapper that is not executable through /bin/sh" {
  local scratch=$BATS_TEST_TMPDIR/scratch
  stub_script opencode <<EOF2
exec node '$REPO_ROOT/tests/helpers/fake-opencode.mjs' "\$@"
EOF2
  # The wrapper's own source, mode 644 as in the repository, then the installed copy setup made,
  # executable.
  run -0 node "$REPO_ROOT/bin/lib/opencode-probe.mjs" "$REPO_ROOT/bin/lib/opencode-gate" "$REPO_ROOT" "$scratch/a" 90
  assert_contains "$output" 'refused the denied shell call'
  [[ -x $BATS_TEST_TMPDIR/opencode-gate ]]
  run -0 node "$REPO_ROOT/bin/lib/opencode-probe.mjs" "$BATS_TEST_TMPDIR/opencode-gate" "$REPO_ROOT" "$scratch/b" 90
  assert_contains "$output" 'refused the denied shell call'
}

@test "the probe fails on a tool opencode offers that the gate's tool list has no row for, naming each, and on a list it cannot read" {
  local scratch=$BATS_TEST_TMPDIR/scratch probe=$REPO_ROOT/bin/lib/opencode-probe.mjs
  local wrapper=$REPO_ROOT/bin/lib/opencode-gate list=bin/lib/opencode-guard/tools.js
  # The fake OpenCode offers its model shell and each tool FAKE_OPENCODE_TOOLS names, and the probe
  # hands its environment on to it.
  stub_script opencode <<EOF2
exec node '$REPO_ROOT/tests/helpers/fake-opencode.mjs' "\$@"
EOF2
  # Tools the list has a row for, whatever the row's verdict: the probe passes.
  FAKE_OPENCODE_TOOLS="read execute" run -0 node "$probe" "$wrapper" "$REPO_ROOT" "$scratch/a" 90
  assert_contains "$output" 'refused the denied shell call'
  assert_contains "$output" 'and passed the allowed one'
  # Two it has none for, among ones it has: one line naming both, and a status of its own, since
  # the guard itself was proven.
  FAKE_OPENCODE_TOOLS="read later_tool execute an_mcp_tool" run -3 node "$probe" "$wrapper" "$REPO_ROOT" "$scratch/b" 90
  assert_equal "$output" "opencode offers its agents 2 tools the gate's tool list, $list, has no row for: an_mcp_tool, later_tool; the plugin refuses a call of each until Daniel judges it and gives it a row there"
  FAKE_OPENCODE_TOOLS="toString" run -3 node "$probe" "$wrapper" "$REPO_ROOT" "$scratch/c" 90
  assert_equal "$output" "opencode offers its agents 1 tool the gate's tool list, $list, has no row for: toString; the plugin refuses a call of each until Daniel judges it and gives it a row there"
  # A code checkout with no list: the probe names the file and starts no opencode.
  mkdir -p "$BATS_TEST_TMPDIR/code/bin/lib"
  run -1 node "$probe" "$wrapper" "$BATS_TEST_TMPDIR/code" "$scratch/d" 90
  assert_contains "$output" "the gate's tool list, $BATS_TEST_TMPDIR/code/$list, could not be read ("
  assert_equal "$(grep -c . <<<"$output")" 1
  [[ ! -e $scratch/d ]]
}
