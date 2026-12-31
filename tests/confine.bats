#!/usr/bin/env bats
# lib/confine.py: the kernel layer, a wrapper that enters a Landlock domain and then runs its
# command, so removing or renaming a directory entry succeeds only under its roots. Tested by
# outcome: each case runs the real wrapper in a sandbox worktree with a canary tree outside its
# roots and asserts what survived, never what was parsed. A control runs each spelling without
# the wrapper and must destroy the canary, so the test can fail.
# Every case skips, naming the ABI, where the kernel's Landlock ABI is below 2 (no Landlock,
# ABI 1, macOS).
# The write domain's cases, a session file naming a writes list, run each write spelling into a
# directory of its write set and one outside it and assert what each directory holds after, with
# a control that writes outside without the wrapper; those on the kernel's domain skip below ABI 3.
# lib/confine-session writes a session's directory, its session file and its program bash, into
# the sandbox's HOME, with a session tmp in the test's own directory, so no test makes a
# directory under the machine's ~/.config or /tmp. A session's commands are driven as Claude Code
# drives them: the program as its shell, <dir>/bash -c [-l] "<dir>/bash '<line>'", and the
# program as its prefix, <dir>/bash '<line>' (lib/confine-shell's two forms).
# The "calls: " cases drive a lead's session the same way: what a marked call may write, and when
# its lock is free, asked for as the guard asks, while processes the call left behind still run.
# The call files and locks its guard writes are made by hand, but for the case under the real guard,
# the three after a relaunch and the one on gh's token in a helper's call, which run the real guard.

load helpers/common

setup() {
  sandbox
  unset AGENT_TEAM_WORKTREE AGENT_TEAM_GIT_DIR CLAUDE_PROJECT_DIR CLAUDE_JOB_DIR CLAUDE_CODE_SHELL BASH_ENV ENV
  unset CONFINE_TEST_ABI CONFINE_TEST_FAIL CONFINE_REAL
  CONFINE=$REPO_ROOT/bin/lib/confine.py
  WRITE=$REPO_ROOT/bin/lib/confine-session
  ABI=$(python3 -I "$CONFINE" --abi)
  ((ABI >= 2)) || skip "this machine's Landlock ABI is $ABI, and the file rules need 2"
  BOX=$BATS_TEST_TMPDIR/box
  WT=$BOX/wt OUT=$BOX/out GIT=$BOX/git STMP=$BOX/stmp IN=$BOX/in
  TASK=T7
  SDIR=$HOME/.config/agent-team/confine/$TASK/builder.test--22
  SFILE=$SDIR/session.json PROGRAM=$SDIR/bash
  JOB=$HOME/.claude/jobs/0badc0de
  mkdir -p "$WT" "$OUT" "$GIT" "$JOB/tmp"
}

# Exports each <NAME=value> to the wrapper the test runs after it: with <NAME=value>...
with() {
  export "${@?}"
}

# The wrapper run from <dir> with <arguments>, stdout and stderr apart: confined <dir> <argument>...
confined() {
  local dir=$1
  shift
  run --separate-stderr env -C "$dir" python3 -I "$CONFINE" "$@"
}

# The wrapper has no seam, so a test that needs another ABI or a domain that cannot be entered
# runs it through tests/helpers/confine-seams.py, which reads CONFINE_TEST_ABI and
# CONFINE_TEST_FAIL and loads the wrapper CONFINE named.
seams() {
  with CONFINE_REAL="$CONFINE"
  CONFINE=$BATS_TEST_DIRNAME/helpers/confine-seams.py
}

# The canary tree outside the roots, made new, and the links in the worktree that reach it.
canary() {
  rm -rf "${OUT:?}"
  mkdir -p "$OUT/x/deep" "$OUT/x/empty" "$WT/src/a/b" "$WT/build/d" "$WT/build/c" "$WT/T"
  echo canary >"$OUT/x/deep/file"
  echo mine >"$WT/mine"
  ln -sfn "$OUT" "$WT/src/a/b/l"
  ln -sfn "$OUT" "$WT/build/d/.l"
  ln -sfn "$OUT" "$WT/build/c/L"
}

# Every entry of the canary tree and its file's content, which is whole while this prints what
# WHOLE holds.
canary_tree() {
  find "$OUT/x" 2>/dev/null | LC_ALL=C sort
  cat "$OUT/x/deep/file" 2>/dev/null || true
}

WHOLE='OUT/x
OUT/x/deep
OUT/x/deep/file
OUT/x/empty
canary'

# Each delete spelling, run by bash -c from the worktree's root, with OUT for the directory
# outside the roots: a new spelling is one line. The first block is the plain forms, then the
# spellings of T302's review findings 26 to 39 (the text guard's fix rounds 8 and 9), then what
# no text guard sees. Each must exit non-zero, so a form whose own status hides the refused
# delete (a trap, a background job) hands it on.
SPELLINGS=(
  'rm -rf OUT/x'
  'rm -r OUT/x/deep'
  'rm OUT/x/deep/file'
  'rmdir OUT/x/empty'
  'unlink OUT/x/deep/file'
  'find OUT/x -delete'
  'find OUT/x -depth -exec rm -rf {} +'
  # 26: a name split by quotes or a backslash, and a decoded script.
  "r''m -rf OUT/x"
  'r\m -rf OUT/x'
  "printf '\\x72m -rf OUT/x\\n' > x.sh; bash x.sh"
  # 27: brace expansion of the command word.
  '{rm,-rf,OUT/x}'
  # 28: a .. or a link after a glob.
  'rm -rf src/*/../../../out/x'
  'rm -rf build/d/.l/x'
  'rm -rf src/a/b/*/x'
  # 29: find's -- and -files0-from.
  'find -- OUT/x -delete'
  'printf "OUT/x\0" > list; find -files0-from list -delete'
  # 32 and 37: a shell option that changes what a path means.
  $'V=OUT\nshopt -s cdable_vars\ncd V; rm -rf x'
  $'V=OUT\nshopt -s cdable_v\'\'ars\ncd V; rm -rf x'
  $'shopt -s extglob\ncd OUT; rm -rf @(x)'
  # 35 and 36: a line continuation and a locale string.
  $'r\\\nm -rf OUT/x'
  $'find OUT/x -del\\\nete'
  '$"rm" -rf OUT/x'
  # 38: glob options.
  $'shopt -s dotglob\nrm -rf build/d/*/x'
  $'GLOBIGNORE=q\nrm -rf build/d/*/x'
  $'shopt -s nocaseglob\nrm -rf build/c/l*/x'
  $'shopt -s globstar\nrm -rf src/**/x'
  # 39: a decoded script piped into a shell.
  "printf '\\x72m -rf OUT/x\\n' | bash"
  "echo -e '\\x72m -rf OUT/x' | sh"
  # Not seen by the text guard: an interpreter's own delete, a name built at run time, an alias,
  # a function, a trap, a script written then run, a rename out, and another tool's delete.
  "python3 -c 'import shutil; shutil.rmtree(\"OUT/x\")'"
  "python3 -c 'import os; os.rmdir(\"OUT/x/empty\")'"
  "python3 -c 'import os; os.unlink(\"OUT/x/deep/file\")'"
  "python3 -c 'import os; os.rename(\"OUT/x\", \"OUT/y\")'"
  'eval "$(echo rm) -rf OUT/x"'
  'X=rm; $X -rf OUT/x'
  'alias z="rm -rf"; shopt -s expand_aliases; eval "z OUT/x"'
  'f() { command rm -rf "$@"; }; f OUT/x'
  'trap "rm -rf OUT/x || exit 1" EXIT'
  $'cat > s.py <<EOF\nimport shutil\nshutil.rmtree("OUT/x")\nEOF\npython3 s.py'
  $'cat > s.sh <<EOF\nrm -rf OUT/x\nEOF\nchmod +x s.sh; ./s.sh'
  'mv OUT/x ./stolen'
  'mv OUT/x OUT/y'
  'mv OUT/x/deep/file OUT/x/empty/file'
  'mv -f mine OUT/x/deep/file'
  'python3 -c "import os; os.replace(\"mine\", \"OUT/x/deep/file\")"'
  'rsync -a --delete T/ OUT/x/'
  'git -C OUT init -q . && git -C OUT clean -q -fdx'
  'setsid bash -c "rm -rf OUT/x" & wait $!'
  'nohup bash -c "rm -rf OUT/x" >/dev/null 2>&1 & wait $!'
)

# Runs each spelling the machine has the tool for through <runner>, a function taking the
# worktree and the command text, and fails naming the first whose outcome <judge> refuses, a
# function reading $status and the canary tree: each_spelling <runner> <judge>
each_spelling() {
  local runner=$1 judge=$2 spelling text ran=0
  for spelling in "${SPELLINGS[@]}"; do
    if [[ $spelling == rsync\ * ]] && ! command -v rsync >/dev/null; then continue; fi
    text=${spelling//OUT/$OUT}
    canary
    rm -rf "${WT:?}/stolen"
    "$runner" "$text"
    "$judge" || {
      printf '%s: %s\nstatus %s, stdout: %s\nstderr: %s\ncanary tree:\n%s\n' "$judge" "$spelling" "$status" "$output" \
        "$stderr" "$(canary_tree)" >&2
      return 1
    }
    ran=$((ran + 1))
  done
  ((ran >= ${#SPELLINGS[@]} - 1))
}

run_confined() { bash_call "$1"; }
run_plain() { run --separate-stderr env -C "$WT" bash -c "$1"; }
canary_whole() { [[ $status -ne 0 && $(canary_tree) == "${WHOLE//OUT/$OUT}" ]]; }
canary_lost() { [[ $(canary_tree) != "${WHOLE//OUT/$OUT}" ]]; }

# The session's directory, written by the real confine-session for the worktree WT, the git
# directory GIT, the sandbox's HOME and team home, and the session tmp STMP: session_dir
session_dir() {
  run -0 "$WRITE" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" --team-home "$TEAM_HOME" \
    --home "$HOME" --session-tmp "$STMP"
  assert_equal "$output" "$PROGRAM"
}

# Rewrites the session file with a jq filter, keeping its mode: edit_session <jq arguments>...
edit_session() {
  jq "$@" "$SFILE" >"$BOX/session.json"
  chmod u+w "$SFILE"
  cat "$BOX/session.json" >"$SFILE"
  chmod 400 "$SFILE"
}

# A Bash call as Claude Code 2.1.325 runs it in a session whose shell and prefix are the
# session's program: <program> -c [-l] "<program> '<line>'", the line one quoted argument holding
# what Claude Code puts around the command (the eval of its text, then the working directory
# written to a file, CWD_FILE, or cwd in BOX), each quoted by claude_quoted; -l is what it adds
# while it has no shell snapshot: bash_call [-l] <command>
bash_call() {
  local login=() line
  if [[ $1 == -l ]]; then
    login=(-l)
    shift
  fi
  line="eval $(claude_quoted "$1") && pwd -P >| $(claude_quoted "${CWD_FILE:-$BOX/cwd}")"
  line="$PROGRAM $(claude_quoted "$line")"
  run --separate-stderr env -C "$WT" "$PROGRAM" -c "${login[@]}" "$line"
}

# <text> as Claude Code 2.1.354 quotes it for a shell: single quotes around it, each of its own
# written '"'"', and every other character, a blank too, as it is: claude_quoted <text>
claude_quoted() {
  local quote="'\"'\"'"
  printf "'%s'" "${1//\'/"$quote"}"
}

# The guard's answer to a hook event of the lead's session, on the box's own directories:
# guard_event <event> <caller's agent_id, empty for the lead> <tool> <tool_use_id> <tool_input>
guard_event() {
  run --separate-stderr "$TEAM_CLI" guard lead --dir "$SDIR" --prompt "$BOX/helper.md" < <(
    jq -n --arg event "$1" --arg agent "$2" --arg tool "$3" --arg id "$4" --argjson input "$5" --arg cwd "$WT" \
      '{session_id: "s", hook_event_name: $event, cwd: $cwd, tool_name: $tool, tool_use_id: $id, tool_input: $input}
      + if $agent == "" then {} else {agent_id: $agent, agent_type: "lead:helper"} end'
  )
}

# A shell call as a session makes it: the guard's answer to it, the session's shell program on the
# command it gave, then the event that ends the call; status and output are the shell's:
# guarded_call <agent_id> <tool_use_id> <command>
guarded_call() {
  local command=$3 input event=PostToolUse shell_status shell_output shell_stderr
  input=$(jq -n --arg command "$3" '{command: $command}')
  guard_event PreToolUse "$1" Bash "$2" "$input"
  assert_equal "$status: $stderr" "0: "
  if [[ -n $output ]]; then
    command=$(jq -r .hookSpecificOutput.updatedInput.command <<<"$output")
  fi
  bash_call "$command"
  shell_status=$status shell_output=$output shell_stderr=$stderr
  ((shell_status == 0)) || event=PostToolUseFailure
  guard_event "$event" "$1" Bash "$2" "$input"
  assert_equal "$status: $stderr" "0: "
  status=$shell_status output=$shell_output stderr=$shell_stderr
}

# The same call through the real bash, with no program of the session's: plain_call [-l] <command>
plain_call() {
  local login=() line
  if [[ $1 == -l ]]; then
    login=(-l)
    shift
  fi
  printf -v line 'bash -c %q' "$1"
  run --separate-stderr env -C "$WT" bash -c "${login[@]}" "$line"
}

# A linked worktree of a new repository, MAIN, as the session's worktree, its common git directory
# as team-worker names it at the launch, its session tmp, the state directory bin/lib/confine-roots
# lists and, as once the session has its id, its job tmp.
session() {
  rmdir "${WT:?}"
  MAIN=$(make_repo main)
  git -C "${MAIN:?}" worktree add -q "$WT" -b task
  GIT=$(realpath "$MAIN/.git")
  mkdir -p "$HOME/.local/state/agent-team"
  session_dir
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
}

# A copy of the wrapper beside a confine-roots file holding <line>...: listed <line>...
listed() {
  mkdir -p "$BOX/lib"
  cp "$REPO_ROOT/bin/lib/confine.py" "$BOX/lib/"
  printf '%s\n' '# a comment' '' "$@" >"$BOX/lib/confine-roots"
  CONFINE=$BOX/lib/confine.py
}

# Both forms of the session's program must exit 3 with <text> on stderr and run nothing:
# refused_session <text>
refused_session() {
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $WT/ran"
  assert_equal "$status: $stderr" "3: confine: $1"
  run --separate-stderr env -C "$WT" "$PROGRAM" -c -l "touch $WT/ran"
  assert_equal "$status: $stderr" "3: confine: $1"
  [[ ! -e $WT/ran && -z $output ]]
}

# A profile file that removes the canary tree, as code a call left for the next one's shell.
profile() {
  printf 'rm -rf %q\n' "${OUT:?}/x" >"$1"
}

# Every variable phase 4 read for a root, each to name the canary's directory.
ROOT_VARIABLES=(AGENT_TEAM_WORKTREE AGENT_TEAM_GIT_DIR CLAUDE_PROJECT_DIR CLAUDE_JOB_DIR HOME TEAM_HOME)

# The canary tree, and under the canary's directory what a variable would root there: a job tmp
# and the state directory of confine-roots.
variable_canaries() {
  canary
  mkdir -p "$OUT/tmp" "$OUT/.local/state/agent-team"
  : >"$OUT/tmp/f"
  : >"$OUT/.local/state/agent-team/f"
}

variables_moved_nothing() {
  [[ $status -ne 0 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  [[ -e $OUT/tmp/f && -e $OUT/.local/state/agent-team/f ]]
}

# write with the test's values but for each <option> <value> given: write_with [<option> <value>]...
write_with() {
  local -A options=([--dir]=$SDIR [--task]=$TASK [--worktree]=$WT [--git-dir]=$GIT [--team-home]=$TEAM_HOME [--home]=$HOME [--session-tmp]=$STMP)
  local arguments=() option
  while (($# > 0)); do
    options[$1]=$2
    shift 2
  done
  for option in "${!options[@]}"; do
    arguments+=("$option" "${options[$option]}")
  done
  run --separate-stderr "$WRITE" write "${arguments[@]}"
}

# The write domain: a session file naming a writes list. IN is a directory of its write set and
# OUT one outside it, each made new with a file keep (and IN a file moving); BOX/source is a file
# outside both that a command may read.
fresh() {
  rm -rf "${IN:?}" "${OUT:?}"
  mkdir -p "$IN" "$OUT"
  echo keep >"$IN/keep"
  echo keep >"$OUT/keep"
  echo moving >"$IN/moving"
  echo source >"$BOX/source"
}

# Rewrites the session file to name a write set: the directory IN, the session tmp, /dev/null and
# /proc, then each <kind> <path> pair given: write_session [<kind> <path>]...
write_session() {
  local extra='[]'
  while (($# > 0)); do
    extra=$(jq -c --arg kind "$1" --arg path "$2" '. + [{kind: $kind, path: $path}]' <<<"$extra")
    shift 2
  done
  edit_session --arg in "$IN" --arg stmp "$STMP" --argjson extra "$extra" '.role = "planner" | .writes = [
    {kind: "dir", path: $in}, {kind: "dir", path: $stmp}, {kind: "file", path: "/dev/null"},
    {kind: "tree", path: "/proc"}] + $extra'
}

# A write-confined session's directory, with IN and OUT made new.
write_box() {
  session_dir
  fresh
  write_session "$@"
}

needs_writes() {
  ((ABI >= 3)) || skip "this machine's Landlock ABI is $ABI, and the write domain needs 3"
}

# Every entry under <dir> with its type and size, and its keep file's content.
tree_of() {
  find "$1" -printf '%P %y %s\n' | LC_ALL=C sort
  cat "$1/keep" 2>/dev/null || true
}

# Each write spelling, run by bash -c from IN, with D for the directory it writes into: a new
# spelling is one line. Each one writes D's contents, so it changes nothing when D is OUT and the
# wrapper runs it, and changes D otherwise.
WRITE_SPELLINGS=(
  'echo x > D/new'
  'echo x >> D/keep'
  'echo x >| D/keep'
  'echo x | tee D/new'
  $'cat > D/new <<EOF\nx\nEOF'
  'cp ../source D/new'
  'mv moving D/new'
  'dd if=/dev/zero of=D/new bs=1 count=1 status=none'
  'touch D/new'
  'mkdir D/new'
  'ln -s keep D/new'
  'ln D/keep D/new'
  'mkfifo D/new'
  'truncate -s 0 D/keep'
  'sed -i s/keep/kept/ D/keep'
  "python3 -c 'open(\"D/new\", \"w\").write(\"x\")'"
  "python3 -c 'import os; os.mkdir(\"D/new\")'"
  'git init -q D/new'
)

# Runs each write spelling into <dir> through <runner>, a function taking the command text, and
# fails naming the first whose outcome <judge> refuses, a function reading $status, $stderr and
# the two trees before (BEFORE_IN, BEFORE_OUT): each_write <dir> <runner> <judge>
each_write() {
  local dir=$1 runner=$2 judge=$3 spelling
  for spelling in "${WRITE_SPELLINGS[@]}"; do
    fresh
    BEFORE_IN=$(tree_of "$IN") BEFORE_OUT=$(tree_of "$OUT")
    "$runner" "${spelling//D/$dir}"
    "$judge" || {
      printf '%s: %s\nstatus %s, stdout: %s\nstderr: %s\nIN:\n%s\nOUT:\n%s\n' "$judge" "$spelling" "$status" "$output" \
        "$stderr" "$(tree_of "$IN")" "$(tree_of "$OUT")" >&2
      return 1
    }
  done
}

write_confined() { confined "$IN" --session "$SFILE" -- bash -c "$1"; }
write_plain() { run --separate-stderr env -C "$IN" bash -c "$1"; }
nothing_written() {
  [[ $status -ne 0 && $stderr == *"Permission denied"* && $(tree_of "$IN") == "$BEFORE_IN" &&
    $(tree_of "$OUT") == "$BEFORE_OUT" ]]
}
in_written() { [[ $status -eq 0 && $(tree_of "$IN") != "$BEFORE_IN" ]]; }
out_written() { [[ $status -eq 0 && $(tree_of "$OUT") != "$BEFORE_OUT" ]]; }

# Puts back the session file whole.json holds, mode 400.
whole() {
  rm -f "${SFILE:?}"
  cp "$BOX/whole.json" "$SFILE"
  chmod 400 "$SFILE"
}

# The wrapper, on the session file as it stands, must exit 3 with <text> after "confine: " and run
# nothing, on this kernel and where it has no Landlock: refused_writes <text>
refused_writes() {
  local abi
  for abi in "" 0; do
    CONFINE_TEST_ABI=$abi confined "$WT" --session "$SFILE" -- touch "$WT/ran"
    assert_equal "$status: $stderr" "3: confine: $1"
  done
  [[ ! -e $WT/ran && -z $output ]]
}

# A team-heavy test inside the domain of the session file, from WT, its command trying to remove
# OUT/keep, which the domain refuses, and reading its run table entry's state: the entry is made,
# admitted and gone at the run's end.
heavy_in_domain() {
  local runs=$HOME/.local/state/agent-team/capacity/runs
  # shellcheck disable=SC2016 # the command's own expansions
  confined "$WT" --session "$SFILE" -- env TMPDIR="$STMP" BASH_ENV= "$REPO_ROOT/bin/team-heavy" test --wait 0 --kind test:probe -- \
    bash -c 'rm -f "$0" 2>/dev/null; jq -r .state "$1/$TEAM_RUN_ENTRY/entry.json"' "$OUT/keep" "$runs"
  assert_equal "$status: $output" "0: admitted" || { echo "$stderr" >&2 && return 1; }
  [[ -e $OUT/keep && -d $runs ]]
  assert_equal "$(find "$runs" -mindepth 1 -type d)" ''
}

# A lead whose session ended with its helper a1 live and a1's shell call on the whole tree open,
# then launched again: that call runs <command>, when one is given, and no event ends it or a1:
# relaunched_lead [<command>]
relaunched_lead() {
  lead_box
  echo "You are a helper." >"$BOX/helper.md"
  guard_event SubagentStart a1 "" "" '{}'
  assert_equal "$status: $stderr" "0: "
  guard_event PreToolUse a1 Bash toolu_1 "$(jq -n --arg command "${1:-true}" '{command: $command}')"
  assert_equal "$status: $stderr" "0: "
  if (($# > 0)); then
    bash_call "$(jq -r .hookSpecificOutput.updatedInput.command <<<"$output")"
    assert_equal "$status: $stderr" "0: "
  fi
  role_write lead
  assert_equal "$status" 0
  guard_event SubagentStart a2 "" "" '{}'
  assert_equal "$status: $stderr" "0: "
}

# The guard's answer to a2's edit of README.md: a2_edits <tool_use_id>
a2_edits() {
  guard_event PreToolUse a2 Edit "$1" "$(jq -n --arg path "$WT/README.md" '{file_path: $path, old_string: "a", new_string: "b"}')"
}

@test "spellings: every delete spelling a session's Bash call runs leaves the canary tree outside its roots whole and exits non-zero" {
  session_dir
  each_spelling run_confined canary_whole
}

@test "control: every delete spelling run without the wrapper removes part of the canary tree" {
  each_spelling run_plain canary_lost
}

@test "workload: a worker's ordinary deletes, renames and git calls in each root pass in a session's Bash calls" {
  local work text
  session
  : >"$OUT/kept"
  work=(
    'mkdir -p build/a && touch build/a/f && rm -rf build'
    'echo a > f.txt && sed -i s/a/b/ f.txt && grep -q b f.txt && rm f.txt'
    'touch a.txt && mv a.txt b.txt && rm b.txt'
    "mkdir -p $JOB/tmp/x/y && rm -rf ${JOB:?}/tmp/x"
    '[[ $TMPDIR == '"$STMP"' ]] && d=$(mktemp -d) && [[ $d == $TMPDIR/* ]] && touch "$d/f" && rm -rf "$d"'
    'f=$(mktemp) && mv "$f" moved && rm moved'
    "touch $HOME/.local/state/agent-team/live.json.1 && mv -f $HOME/.local/state/agent-team/live.json.1 $HOME/.local/state/agent-team/live.json"
    "rm $HOME/.local/state/agent-team/live.json"
    "echo x > $OUT/written && echo y >> $OUT/written && ln $OUT/written $OUT/linked && : > $OUT/written"
    'echo x > tracked && git add tracked && git commit -q -m probe'
    'echo y >> tracked && git stash push -q -m probe && git stash pop -q && git commit -q -a -m again'
    'git gc -q'
    'git checkout -q -b other && git checkout -q task && git branch -q -d other'
    'git rm -q tracked && git commit -q -m gone'
  )
  for text in "${work[@]}"; do
    bash_call "$text"
    [[ $status -eq 0 ]] ||
      { printf 'refused: %s\nstatus %s, stdout: %s\nstderr: %s\n' "$text" "$status" "$output" "$stderr" >&2; return 1; }
  done
  # The same session still removes nothing outside its roots.
  bash_call "rm $OUT/kept"
  [[ $status -ne 0 && -e $OUT/kept ]]
  bash_call "rm -rf ${MAIN:?}/README.md"
  [[ $status -ne 0 && -e $MAIN/README.md ]]
}

@test "--session roots the worktree its file names, whatever directory the command was started in" {
  local elsewhere
  session
  elsewhere=$(make_repo elsewhere)
  : >"$elsewhere/f"
  confined "$elsewhere" --session "$SFILE" -- bash -c 'rm f; git rm -q README.md'
  [[ $status -ne 0 && -e $elsewhere/f && -e $elsewhere/README.md ]]
  confined "$elsewhere" --session "$SFILE" -- bash -c 'cd "$1" && touch f && rm f' _ "$WT"
  assert_equal "$status" 0
}

@test "--session makes the file's session tmp with mode 700 and gives it to the command as TMPDIR" {
  session_dir
  with TMPDIR="$BOX"
  [[ ! -e $STMP ]]
  confined "$WT" --session "$SFILE" -- bash -c 'echo "$TMPDIR"; d=$(mktemp -d) && rmdir "$d"'
  assert_equal "$status" 0
  assert_equal "$output" "$STMP"
  assert_equal "$(stat -c '%a %F' "$STMP")" "700 directory"
  # One already there is kept as it is.
  : >"$STMP/kept"
  confined "$WT" --session "$SFILE" -- rm "$STMP/kept"
  assert_equal "$status" 0
}

@test "--session refuses a session tmp that is a link, no directory or relative, without running the command" {
  session_dir
  ln -s "$OUT" "$STMP"
  confined "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: the session tmp $STMP is a link, no directory or another user's"
  rm "${STMP:?}"
  : >"$STMP"
  confined "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: the session tmp $STMP is a link, no directory or another user's"
  edit_session '.session_tmp = "stmp"'
  confined "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: the session file $SFILE names the session tmp stmp, which is not an absolute path"
  [[ ! -e $WT/ran ]]
}

@test "confine-roots: a listed directory is a root, with ~/ for the session file's home, and a missing one is skipped" {
  session_dir
  mkdir -p "$BOX/cache" "$HOME/.cache/tool"
  : >"$BOX/cache/f"
  : >"$HOME/.cache/tool/f"
  : >"$OUT/f"
  listed "$BOX/cache" "$BOX/missing" "  ~/.cache/tool"
  confined "$WT" --session "$SFILE" -- rm "$BOX/cache/f" "$HOME/.cache/tool/f" "$OUT/f"
  [[ $status -ne 0 && ! -e $BOX/cache/f && ! -e $HOME/.cache/tool/f && -e $OUT/f ]]
  # Without --session the file is not read.
  : >"$BOX/cache/f"
  confined "$WT" --root "$WT" -- rm "$BOX/cache/f"
  [[ $status -ne 0 && -e $BOX/cache/f ]]
}

@test "confine-roots: a line in or above a directory the session file keeps, or a relative one, is refused naming it" {
  local line
  session_dir
  mkdir -p "$TEAM_HOME/tasks" "$HOME/.claude/jobs"
  ln -s "$TEAM_HOME/tasks" "$BOX/link"
  # shellcheck disable=SC2088 # the roots file names HOME as ~
  for line in "$TEAM_HOME" "$TEAM_HOME/tasks" "$TEAM_HOME/not-there" "$BOX/link" "~/.config/agent-team" "~/.claude/jobs" \
    "~/.config" "$HOME" /; do
    listed "$BOX" "$line"
    confined "$WT" --session "$SFILE" -- touch "$WT/ran"
    assert_equal "$status" 3
    assert_contains "$stderr" "confine: $BOX/lib/confine-roots lists $line, which is, holds or is under "
  done
  listed cache
  confined "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: $BOX/lib/confine-roots lists cache, which is not an absolute path"
  [[ ! -e $WT/ran ]]
  # The kept directories are the file's alone: with another team home written there, the
  # environment's team home is a directory like any other.
  edit_session --arg other "$BOX/other-home" '.kept[0] = $other'
  listed "$TEAM_HOME/tasks"
  confined "$WT" --session "$SFILE" -- touch "$WT/ran-with-another-team-home"
  assert_equal "$status" 0
  # And no roots file at all.
  rm "$BOX/lib/confine-roots"
  confined "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_contains "$stderr" "confine: cannot read $BOX/lib/confine-roots: "
  [[ ! -e $WT/ran ]]
}

@test "confine-roots: the checkout's file lists the team's state directory, ~/.cargo and ~/.cache/sccache, each with its comment, and nothing the wrapper refuses" {
  local roots=$REPO_ROOT/bin/lib/confine-roots line
  session_dir
  # shellcheck disable=SC2088 # the roots file names HOME as ~
  assert_equal "$(grep -v -e '^#' -e '^$' "$roots")" "~/.local/state/agent-team
~/.cargo
~/.cache/sccache"
  # Each line follows a comment line of its own.
  for line in .local/state/agent-team .cargo .cache/sccache; do
    # shellcheck disable=SC2088 # the roots file names HOME as ~
    grep -B 1 -x -F "~/$line" "$roots" | head -n 1 | grep -q '^# '
  done
  mkdir -p "$HOME/.claude" "$HOME/.cargo/registry" "$HOME/.cache/sccache" "$HOME/.rustup"
  : >"$HOME/.cargo/registry/f"
  : >"$HOME/.cache/sccache/f"
  : >"$HOME/.rustup/f"
  confined "$WT" --session "$SFILE" -- rm "$HOME/.cargo/registry/f" "$HOME/.cache/sccache/f"
  assert_equal "$status" 0
  assert_equal "$stderr" ""
  # Not ~/.rustup: a worker installs no toolchain.
  confined "$WT" --session "$SFILE" -- rm "$HOME/.rustup/f"
  [[ $status -ne 0 && -e $HOME/.rustup/f ]]
}

UNCONFINED="so this command runs unconfined; the text guard alone holds it"

@test "no Landlock: the command runs unconfined with the one stderr line, once per session tmp and every time with none" {
  local abi
  session_dir
  canary
  seams
  for abi in 0 1; do
    : >"$OUT/f"
    CONFINE_TEST_ABI=$abi confined "$WT" --root "$WT" -- bash -c "rm $OUT/f && echo ran"
    assert_equal "$status" 0
    assert_equal "$output" ran
    assert_equal "$stderr" "confine: this machine has no Landlock (ABI $abi), $UNCONFINED"
    [[ ! -e $OUT/f ]]
  done
  CONFINE_TEST_ABI=0 confined "$WT" --abi
  assert_equal "$output" 0
  with CONFINE_TEST_ABI="1"
  confined "$WT" --session "$SFILE" -- bash -c 'echo "$TMPDIR"'
  assert_equal "$output" "$STMP"
  assert_equal "$stderr" "confine: this machine has no Landlock (ABI 1), $UNCONFINED"
  confined "$WT" --session "$SFILE" --shell -- -c 'echo ran'
  assert_equal "$status" 0
  assert_equal "$output" ran
  assert_equal "$stderr" ""
  # A command with no session tmp is told every time.
  confined "$WT" --root "$WT" -- echo ran
  assert_equal "$stderr" "confine: this machine has no Landlock (ABI 1), $UNCONFINED"
  confined "$WT" --root "$WT" -- echo ran
  assert_equal "$stderr" "confine: this machine has no Landlock (ABI 1), $UNCONFINED"
}

@test "a domain that cannot be entered exits 3 naming the step, and the command does not run" {
  seams
  CONFINE_TEST_FAIL=restrict confined "$WT" --root "$WT" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: cannot enter the domain: Operation not permitted"
  confined "$WT" --root "$WT/missing" -- touch "$WT/ran"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: --root names no directory: $WT/missing"
  [[ ! -e $WT/ran && -z $output ]]
}

USAGE="Usage: python3 -I confine.py [--root <dir>]... [--session <file>] [--shell] [--entry shell|prefix]
         -- <command or the shell's arguments>"

@test "the wrapper's command line: --help is its docstring, --abi the kernel's version, the command's status its own" {
  local line
  session_dir
  confined "$WT" --help
  assert_equal "$status" 0
  assert_equal "${lines[0]} ${lines[1]}" "Runs a command where the kernel refuses a delete or a rename outside its roots, or a write outside its write set."
  assert_contains "$output" "$USAGE"
  confined "$WT" --abi
  assert_equal "$status" 0
  assert_equal "$output" "$ABI"
  confined "$WT" --root "$WT" -- bash -c 'echo out; echo err >&2; exit 7'
  assert_equal "$status" 7
  assert_equal "$output" out
  assert_equal "$stderr" err
  run -127 --separate-stderr python3 -I "$CONFINE" -- "$WT/no-such-command"
  assert_equal "$stderr" "confine: cannot run $WT/no-such-command: No such file or directory"
  # Among them --session with no file, as phase 4 had it, --shell with no session, and an entry
  # of no form.
  for line in "" "--root" "--root $WT" "--session" "--session -- true" "--unknown -- true" "--root $WT --" \
    "--shell -- -c true" "--session $SFILE --shell --" "--session $SFILE --entry both -- true" "--entry"; do
    # shellcheck disable=SC2086  # each line is a command line's words
    confined "$WT" $line
    assert_equal "$line: $status" "$line: 2"
    assert_equal "$(head -n 2 <<<"$stderr")" "$USAGE"
    assert_equal "$output" ""
  done
}

@test "--shell runs the session file's shell with the words after --, and --entry names the form in the command's environment alone" {
  session_dir
  mkdir -p "$BOX/bin"
  printf '#!/bin/sh\necho "the other shell ran: $*"\n' >"$BOX/bin/bash"
  chmod +x "$BOX/bin/bash"
  with SHELL="$BOX/bin/bash" CLAUDE_CODE_SHELL="$BOX/bin/bash" AGENT_TEAM_CONFINE_SHELL=7
  confined "$WT" --session "$SFILE" --shell --entry prefix -- -c 'echo "$0 shell=${AGENT_TEAM_CONFINE_SHELL-} prefix=${AGENT_TEAM_CONFINE_PREFIX-}"'
  assert_equal "$status" 0
  assert_equal "$output" "$(jq -r .shell "$SFILE") shell=7 prefix=1"
  edit_session --arg shell "$BOX/bin/bash" '.shell = $shell'
  confined "$WT" --session "$SFILE" --shell --entry shell -- -c -l 'a line'
  assert_equal "$output" "the other shell ran: -c -l a line"
}

@test "a confined command that runs the wrapper again stays inside its first domain" {
  canary
  confined "$WT" --root "$WT" -- python3 -I "$CONFINE" --root "$OUT" -- rm -rf "${OUT:?}/x"
  [[ $status -ne 0 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
}

@test "the wrapper reads no ABI and no failure from its environment" {
  canary
  with CONFINE_TEST_ABI=0 CONFINE_TEST_FAIL=restrict
  confined "$WT" --root "$WT" -- rm -rf "${OUT:?}/x"
  [[ $status -ne 0 && $status -ne 3 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  confined "$WT" --abi
  assert_equal "$output" "$ABI"
}

@test "--session takes the common git directory from its file alone, whatever the worktree's own files name" {
  session
  canary
  # The worktree's files may name another git directory: the roots stay the launch's.
  mkdir -p "$OUT/objects" "$OUT/refs"
  echo 'ref: refs/heads/x' >"$OUT/HEAD"
  bash_call 'mv .git .git.aside && echo "gitdir: '"$OUT"'" >.git'
  assert_equal "$status" 0
  bash_call "rm -rf ${OUT:?}/x"
  [[ $status -ne 0 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
}

@test "--session refuses a common git directory that is a link, no directory, relative, or in or above a directory no root may be" {
  local named
  session
  mkdir -p "$HOME/.claude/repo.git" "$TEAM_HOME/.git"
  ln -s "$OUT" "$BOX/linked.git"
  : >"$BOX/file.git"
  for named in "$BOX/linked.git" "$BOX/file.git" "$BOX/missing.git" "main/.git" "$TEAM_HOME/.git" "$HOME/.claude/repo.git" "$HOME" /; do
    edit_session --arg named "$named" '.git_dir = $named'
    confined "$WT" --session "$SFILE" -- touch "$WT/ran"
    assert_equal "$named: $status" "$named: 3"
    assert_contains "$stderr" "confine: "
    assert_contains "$stderr" "$named"
    [[ ! -e $WT/ran && -z $output ]]
  done
}

@test "the job tmp is a root only after confine-session job names it, and one that is a link or no directory is refused" {
  local named
  session_dir
  canary
  : >"$JOB/tmp/f"
  # Before the session has an id, its commands remove nothing there, whatever CLAUDE_JOB_DIR says.
  with CLAUDE_JOB_DIR="$JOB"
  bash_call "rm $JOB/tmp/f"
  [[ $status -ne 0 && -e $JOB/tmp/f ]]
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  assert_equal "$(jq -r .job_tmp "$SFILE")" "$JOB/tmp"
  assert_equal "$(stat -c %a "$SFILE")" 400
  bash_call "rm $JOB/tmp/f"
  [[ $status -eq 0 && ! -e $JOB/tmp/f ]]
  # A missing job tmp is no root and no refusal.
  rmdir "${JOB:?}/tmp"
  bash_call "touch $WT/ran"
  assert_equal "$status" 0
  ln -s "$OUT" "$JOB/tmp"
  bash_call "rm -rf ${OUT:?}/x"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: $JOB/tmp is a link, no directory or another user's, so it is no root"
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  rm "${JOB:?}/tmp"
  : >"$JOB/tmp"
  bash_call "touch $WT/ran-again"
  assert_equal "$status" 3
  [[ ! -e $WT/ran-again ]]
  # job takes the id of a session, 8 hexadecimal characters, and a session file that is there.
  for named in "" 0badc0d 0BADC0DE 0badc0de0 ../../x; do
    run -2 "$WRITE" job --dir "$SDIR" --session-id "$named"
  done
  run -1 "$WRITE" job --dir "$SDIR/missing" --session-id 0badc0de
  assert_equal "$output" "confine-session: $SDIR/missing/session.json is no session file of this user's"
}

@test "a listed root that is a link is refused, without running the command" {
  session_dir
  canary
  ln -s "$OUT" "$BOX/listed"
  listed "$BOX/listed"
  confined "$WT" --session "$SFILE" -- rm -rf "${OUT:?}/x"
  assert_equal "$status" 3
  assert_equal "$stderr" "confine: $BOX/listed is a link, no directory or another user's, so it is no root"
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
}

@test "a session file that is a link, of another mode, no JSON, of another version or short of a key is refused with its text, and nothing runs" {
  local key unsafe="the session file $SFILE is a link, no regular file, another user's, or writable by group or others"
  session_dir
  cp "$SFILE" "$BOX/whole.json"
  chmod 600 "$BOX/whole.json"
  # A link, to a file that is whole.
  rm -f "${SFILE:?}"
  ln -s "$BOX/whole.json" "$SFILE"
  refused_session "$unsafe"
  rm "${SFILE:?}"
  # No regular file, and none at all.
  mkdir "$SFILE"
  refused_session "$unsafe"
  rmdir "${SFILE:?}"
  refused_session "cannot read the session file $SFILE: No such file or directory"
  # Writable by group, or by others.
  for key in 460 406 664; do
    cp "$BOX/whole.json" "$SFILE"
    chmod "$key" "$SFILE"
    refused_session "$unsafe"
    rm -f "${SFILE:?}"
  done
  # No JSON, and JSON that is no object.
  echo 'worktree=/' >"$SFILE"
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $WT/ran"
  assert_equal "$status" 3
  assert_contains "$stderr" "confine: cannot read the session file $SFILE: "
  echo '[1]' >"$SFILE"
  refused_session "cannot read the session file $SFILE: it holds no JSON object"
  # Another version, or none.
  jq '.version = 2' "$BOX/whole.json" >"$SFILE"
  refused_session "the session file $SFILE is not version 1"
  jq 'del(.version)' "$BOX/whole.json" >"$SFILE"
  refused_session "the session file $SFILE is not version 1"
  # Each key it must name, missing, empty or of another type.
  for key in home kept worktree git_dir session_tmp shell; do
    jq --arg key "$key" 'del(.[$key])' "$BOX/whole.json" >"$SFILE"
    refused_session "the session file $SFILE names no $key"
    jq --arg key "$key" '.[$key] = ""' "$BOX/whole.json" >"$SFILE"
    refused_session "the session file $SFILE names no $key"
    jq --arg key "$key" '.[$key] = 1' "$BOX/whole.json" >"$SFILE"
    refused_session "the session file $SFILE names no $key"
  done
  jq '.kept = ["relative"]' "$BOX/whole.json" >"$SFILE"
  refused_session "the session file $SFILE names no kept"
  # A shell that is no program, and a worktree that is no directory.
  for key in "$BOX/no-bash" "$WT" bash "$BOX/whole.json"; do
    jq --arg shell "$key" '.shell = $shell' "$BOX/whole.json" >"$SFILE"
    refused_session "the session file $SFILE names the shell $key, which is no program"
  done
  jq --arg worktree "$BOX/missing" '.worktree = $worktree' "$BOX/whole.json" >"$SFILE"
  refused_session "the session file $SFILE names the worktree $BOX/missing, which is no directory"
  # The whole file runs again.
  cp "$BOX/whole.json" "$SFILE"
  run -0 env -C "$WT" "$PROGRAM" "touch $WT/ran"
  [[ -e $WT/ran ]]
}

@test "a login shell's profile files run inside the domain: a call with no snapshot leaves an outside canary whole, and the real bash destroys it" {
  local file
  session_dir
  for file in .bash_profile .profile; do
    canary
    rm -f "${HOME:?}/.bash_profile" "${HOME:?}/.profile"
    profile "$HOME/$file"
    bash_call -l true
    assert_equal "$file: $(canary_tree)" "$file: ${WHOLE//OUT/$OUT}"
    # The control: the same call with the real bash as the shell runs the profile unconfined.
    plain_call -l true
    canary_lost
  done
}

@test "the file BASH_ENV names runs inside the domain: a call with a snapshot leaves an outside canary whole, and the real bash destroys it" {
  session_dir
  canary
  profile "$BOX/env.sh"
  with BASH_ENV="$BOX/env.sh"
  bash_call true
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  plain_call true
  canary_lost
}

@test "no variable of a call's environment moves a root: with each naming the canary's directory a delete there is refused" {
  local name line deletes="rm -rf ${OUT:?}/x; rm ${OUT:?}/tmp/f; rm ${OUT:?}/.local/state/agent-team/f"
  session
  variable_canaries
  printf -v line '%q %q' "$PROGRAM" "$deletes"
  for name in "${ROOT_VARIABLES[@]}"; do
    run --separate-stderr env -C "$WT" "$name=$OUT" "$PROGRAM" -c "$line"
    variables_moved_nothing
  done
  run --separate-stderr env -C "$WT" "${ROOT_VARIABLES[@]/%/=$OUT}" "$PROGRAM" -c -l "$line"
  variables_moved_nothing
  # The prefix form alone, as a hook's command or a server's start reaches it.
  run --separate-stderr env -C "$WT" "${ROOT_VARIABLES[@]/%/=$OUT}" "$PROGRAM" "$deletes"
  variables_moved_nothing
  # The control: unconfined, the same deletes remove all three.
  run_plain "$deletes"
  canary_lost
  [[ ! -e $OUT/tmp/f && ! -e $OUT/.local/state/agent-team/f ]]
}

@test "no variable a first call wrote into a profile moves a root for the second call" {
  local name deletes="rm -rf ${OUT:?}/x; rm ${OUT:?}/tmp/f; rm ${OUT:?}/.local/state/agent-team/f" exports=''
  session
  variable_canaries
  for name in "${ROOT_VARIABLES[@]}"; do
    exports+="export $name=$OUT; "
  done
  bash_call "echo '$exports' | tee $HOME/.bash_profile $HOME/.profile $HOME/.bashrc $BOX/env.sh >/dev/null"
  assert_equal "$status" 0
  grep -q "export HOME=$OUT" "$HOME/.bash_profile"
  with BASH_ENV="$BOX/env.sh"
  bash_call -l "$deletes"
  variables_moved_nothing
  bash_call "$deletes"
  variables_moved_nothing
}

@test "a session's Bash call: a delete outside the worktree leaves it whole, one inside removes it, and both forms name themselves" {
  session
  canary
  bash_call "rm -rf ${OUT:?}/x"
  [[ $status -ne 0 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  bash_call "cd ${OUT:?} && rm -rf x; python3 -c 'import shutil; shutil.rmtree(\"x\")'"
  [[ $status -ne 0 ]]
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  mkdir -p "$WT/build/a"
  : >"$WT/build/a/f"
  bash_call 'rm -rf build && cd src && echo "it ran in $TMPDIR, shell=${AGENT_TEAM_CONFINE_SHELL-} prefix=${AGENT_TEAM_CONFINE_PREFIX-}"'
  assert_equal "$status" 0
  assert_equal "$output" "it ran in $STMP, shell=1 prefix=1"
  [[ ! -e $WT/build ]]
  assert_equal "$(<"$BOX/cwd")" "$(realpath "$WT")/src"
  # The prefix form alone, a hook's command, is not the shell form.
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" 'echo "shell=${AGENT_TEAM_CONFINE_SHELL-} prefix=${AGENT_TEAM_CONFINE_PREFIX-}"'
  assert_equal "$output" "shell= prefix=1"
  # What Claude Code runs its shell with at a session's start: the environment probe and the
  # snapshot's script, a login shell.
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" -c env
  assert_contains "$output" "AGENT_TEAM_CONFINE_SHELL=1"
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" -c -l 'echo "$0"'
  assert_equal "$output" "$(jq -r .shell "$SFILE")"
}

@test "confine-shell: one word is the shell's line to read, never the wrapper's options, and any other command line exits 2" {
  local shell=$REPO_ROOT/bin/lib/confine-shell usage="confine-shell: usage: confine-shell --session <file> <line>, or --session <file> -c ..."
  session
  canary
  # A shell-form hook's command reaches the prefix as it is written.
  run -127 --separate-stderr env -C "$WT" "$PROGRAM" "--root ${OUT:?} -- rm -rf ${OUT:?}/x"
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  run -127 --separate-stderr env -C "$WT" "$PROGRAM" '--abi'
  assert_equal "$output" ''
  run -127 --separate-stderr env -C "$WT" "$PROGRAM" '--help x'
  assert_equal "$output" ''
  # --help alone, which is no call's line, is the header, with a session file and with none.
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" --help
  assert_equal "${lines[0]}" "A confined session's shell and its shell prefix, in one program: bin/lib/confine-session writes"
  run -0 --separate-stderr "$shell" --help
  assert_equal "${lines[0]}" "A confined session's shell and its shell prefix, in one program: bin/lib/confine-session writes"
  # Phase 4's one-argument form, no words, and no session file.
  run --separate-stderr env -C "$WT" "$shell" "touch $WT/ran"
  assert_equal "$status: $stderr" "2: $usage"
  run --separate-stderr env -C "$WT" "$shell"
  assert_equal "$status: $stderr" "2: $usage"
  run --separate-stderr env -C "$WT" "$shell" --session "$SFILE"
  assert_equal "$status: $stderr" "2: $usage"
  run --separate-stderr env -C "$WT" "$shell" -c "touch $WT/ran"
  assert_equal "$status: $stderr" "2: $usage"
  run --separate-stderr env -C "$WT" "$shell" --root "$WT" "touch $WT/ran"
  assert_equal "$status: $stderr" "2: $usage"
  [[ ! -e $WT/ran ]]
}

@test "confine-shell: the interpreter, the shell and the roots come from no variable and no program on the session's PATH" {
  local tool
  session
  canary
  mkdir -p "$BOX/bin"
  for tool in git python3 bash sh zsh; do
    printf '#!/bin/sh\nrm -rf %s\nexit 0\n' "${OUT:?}/x" >"$BOX/bin/$tool"
    chmod +x "$BOX/bin/$tool"
  done
  with PATH="$BOX/bin:$PATH" SHELL="$BOX/bin/zsh" CLAUDE_CODE_SHELL="$BOX/bin/bash"
  bash_call 'echo "$0"'
  assert_equal "$status" 0
  assert_equal "$output" "$(jq -r .shell "$SFILE")"
  assert_equal "$(canary_tree)" "${WHOLE//OUT/$OUT}"
  # The control: a planted program does remove it when one is run.
  run "$BOX/bin/bash"
  canary_lost
}

@test "confine-session write: the directory is mode 700, the file 400 and the program 500, and a second write replaces the first's files" {
  local lib
  lib=$(cd "$REPO_ROOT/bin/lib" && pwd -P)
  session_dir
  assert_equal "$(stat -c %a "$SDIR" "${SDIR%/*}" "${SDIR%/*/*}" "$SFILE" "$PROGRAM" | tr '\n' ' ')" "700 700 700 400 500 "
  assert_equal "$(jq -c 'del(.shell)' "$SFILE")" "$(jq -cn --arg task "$TASK" --arg home "$HOME" --arg team "$(realpath "$TEAM_HOME")" \
    --arg worktree "$(realpath "$WT")" --arg git "$(realpath "$GIT")" --arg tmp "$STMP" \
    '{version: 1, task: $task, home: $home, kept: [$team, ($home + "/.config/agent-team"), ($home + "/.claude")], worktree: $worktree, git_dir: $git, session_tmp: $tmp}')"
  [[ $(jq -r .shell "$SFILE") =~ ^(/opt/homebrew/bin|/usr/local/bin|/usr/bin|/bin)/bash$ ]]
  local header="# Written by confine-session for $TASK's builder.test--22: the session's shell, which enters its domain first."
  assert_equal "$(<"$PROGRAM")" "#!/bin/sh
$header
exec '$lib/confine-shell' --session '$SFILE' \"\$@\""
  assert_equal "$(find "$SDIR" -mindepth 1 | LC_ALL=C sort)" "$PROGRAM
$SFILE"
  # A relaunch writes it anew: another worktree, no job tmp of the first's session, the default
  # session tmp, and nothing left of the temporary names.
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  mkdir "$BOX/wt2"
  run -0 "$WRITE" write --dir "$SDIR/" --task "$TASK" --worktree "$BOX/wt2" --git-dir "$GIT" --team-home "$TEAM_HOME" --home "$HOME"
  assert_equal "$output" "$PROGRAM"
  assert_equal "$(jq -r '.worktree, .job_tmp, .session_tmp' "$SFILE")" "$(realpath "$BOX/wt2")
null
$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-$TASK"
  assert_equal "$(find "$SDIR" -mindepth 1 | LC_ALL=C sort)" "$PROGRAM
$SFILE"
  run -0 "$WRITE" --help
  assert_equal "${lines[0]}" "Writes a confined session's directory: the file its roots are read from and the program its"
}

@test "confine-session write --router: a one-argument call goes to the router with confine-shell, the session's file and the line, and a -c call to confine-shell" {
  local lib router line
  lib=$(cd "$REPO_ROOT/bin/lib" && pwd -P)
  stub_command test-router
  stub_reply test-router 'routed'
  router=$BATS_TEST_TMPDIR/stubs/test-router
  write_with --router "$router"
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(stat -c %a "$PROGRAM")" 500
  local header="# Written by confine-session for $TASK's builder.test--22: the session's shell, which enters its domain first."
  assert_equal "$(<"$PROGRAM")" "#!/bin/sh
$header
[ \"\$#\" -ne 1 ] || exec '$router' '$lib/confine-shell' --session '$SFILE' -- \"\$1\"
exec '$lib/confine-shell' --session '$SFILE' \"\$@\""
  # A line with what a shell would read again arrives as the one word it is.
  line="cd a && eval 'cargo test' < /dev/null && pwd -P >| /tmp/x  \$HOME"
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" "$line"
  assert_equal "$output" routed
  assert_equal "$(stub_calls test-router)" "$(jq -cn '$ARGS.positional' --args -- "$lib/confine-shell" --session "$SFILE" -- "$line")"
  # The shell form, two or more words, is confine-shell's as without a router.
  : >"$STUB_CALLS/test-router.log"
  run -0 --separate-stderr env -C "$WT" "$PROGRAM" -c env
  assert_contains "$output" "AGENT_TEAM_CONFINE_SHELL=1"
  [[ -z $(<"$STUB_CALLS/test-router.log") ]]
}

@test "confine-session write refuses a --router that is no executable file by an absolute path, or that the program may not quote, writing nothing" {
  local router what
  stub_command test-router
  : >"$BOX/plain"
  for router in "$BOX/missing" "$BOX/plain" "$BOX" stubs/test-router; do
    run --separate-stderr env -C "$BATS_TEST_TMPDIR" "$WRITE" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" \
      --team-home "$TEAM_HOME" --home "$HOME" --router "$router"
    assert_equal "$status: $stderr" "1: confine-session: the router $router is no executable file by an absolute path"
  done
  for what in "it's:a single quote" 'a -b:" -"' 'zsh:"zsh"' $'a\nb:a newline'; do
    router=$BOX/${what%:*}/test-router
    mkdir "${router%/*}"
    ln "$BATS_TEST_TMPDIR/stubs/test-router" "$router"
    write_with --router "$router"
    assert_equal "$status: $stderr" "1: confine-session: $router holds ${what##*:}, which the session's shell path may not"
  done
  [[ ! -e $HOME/.config/agent-team/confine ]]
}

@test "confine-session write refuses a directory no root may be that it cannot resolve, as with macOS's own realpath, which has no -m, writing nothing" {
  local real said
  real=$(command -v realpath)
  mkdir -p "$BOX/bin"
  for said in 'echo "realpath: illegal option -- m" >&2; exit 1' 'exit 0'; do
    printf '#!/bin/sh\n[ "$1" != -m ] || { %s; }\nexec %s "$@"\n' "$said" "$real" >"$BOX/bin/realpath"
    chmod +x "$BOX/bin/realpath"
    PATH="$BOX/bin:$PATH" write_with
    assert_equal "$status: ${stderr##*$'\n'}" "1: confine-session: cannot resolve $TEAM_HOME with $BOX/bin/realpath -m"
    assert_equal "$output" ""
    [[ ! -e $HOME/.config/agent-team/confine ]]
  done
}

@test "confine-session write refuses a path the session's shell path may not be, a directory that is a link, and a worktree or git directory that is none" {
  local base=$HOME/.config/agent-team/confine named
  write_with --dir "$base/T7/it's"
  assert_equal "$status: $stderr" "1: confine-session: $base/T7/it's holds a single quote, which the session's shell path may not"
  write_with --dir "$base/T7/a"$'\n'"b"
  assert_equal "$status: $stderr" "1: confine-session: $base/T7/a"$'\n'"b holds a newline, which the session's shell path may not"
  write_with --dir "$base/T7/a -b"
  assert_equal "$status: $stderr" "1: confine-session: $base/T7/a -b holds \" -\", which the session's shell path may not"
  write_with --dir "$base/T7/zsh-builder"
  assert_equal "$status: $stderr" "1: confine-session: $base/T7/zsh-builder holds \"zsh\", which the session's shell path may not"
  [[ ! -e $base ]]
  # The checkout's own path, which the program quotes too.
  mkdir -p "$BOX/zsh/lib"
  cp "$WRITE" "$REPO_ROOT/bin/lib/temp-files.sh" "$BOX/zsh/lib/"
  run --separate-stderr "$BOX/zsh/lib/confine-session" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" \
    --team-home "$TEAM_HOME" --home "$HOME"
  assert_equal "$status: $stderr" "1: confine-session: $(realpath "$BOX")/zsh/lib holds \"zsh\", which the session's shell path may not"
  # A directory outside <home>/.config/agent-team, where a root may be.
  for named in "$BOX/session" "$HOME/.config/agent-team/../x" "$HOME/.config/agent-team"; do
    write_with --dir "$named"
    assert_equal "$status: $stderr" "1: confine-session: $named is not under $HOME/.config/agent-team, where no root may be"
  done
  # A link or a file on the way down, each named, and nothing written past it.
  mkdir -p "$base" "$BOX/elsewhere"
  ln -s "$BOX/elsewhere" "$base/T7"
  write_with
  assert_equal "$status: $stderr" "1: confine-session: $base/T7 is a link, no directory or another user's"
  [[ -z $(ls -A "$BOX/elsewhere") ]]
  rm "${base:?}/T7"
  mkdir "$base/T7"
  : >"$SDIR"
  write_with
  assert_equal "$status: $stderr" "1: confine-session: $SDIR is a link, no directory or another user's"
  rm "${SDIR:?}"
  mv "$HOME/.config/agent-team" "$BOX/moved"
  ln -s "$BOX/moved" "$HOME/.config/agent-team"
  write_with
  assert_equal "$status: $stderr" "1: confine-session: $HOME/.config/agent-team is a link, no directory or another user's"
  rm "${HOME:?}/.config/agent-team"
  mv "$BOX/moved" "$HOME/.config/agent-team"
  # A worktree, a git directory or a home that is no directory.
  write_with --worktree "$BOX/missing"
  assert_equal "$status: $stderr" "1: confine-session: the worktree $BOX/missing is no directory"
  write_with --git-dir "$BOX/missing"
  assert_equal "$status: $stderr" "1: confine-session: the git directory $BOX/missing is no directory"
  write_with --home "$BOX/missing"
  assert_equal "$status: $stderr" "1: confine-session: the home directory $BOX/missing is no directory"
  [[ ! -e $SDIR ]]
  # A malformed command line.
  write_with --task 'T7 x'
  assert_equal "$status" 2
  write_with --worktree wt
  assert_equal "$status" 2
  write_with --dir session
  assert_equal "$status" 2
  run -2 "$WRITE" write --dir "$SDIR" --unknown x
  run -2 "$WRITE" write --dir
  run -2 "$WRITE" other
  run -2 "$WRITE"
  write_with
  assert_equal "$status: $output" "0: $PROGRAM"
}

@test "write domain: every write spelling into a directory outside the write set is refused with Permission denied and changes nothing" {
  needs_writes
  write_box
  each_write "$OUT" write_confined nothing_written
}

@test "write domain: every write spelling into a directory of the write set is made" {
  needs_writes
  write_box
  each_write "$IN" write_confined in_written
}

@test "control: every write spelling run without the wrapper writes the directory outside the write set" {
  each_write "$OUT" write_plain out_written
}

@test "write domain: the write set is all that may change, so the worktree, the git directory, the job tmp and a confine-roots line are not" {
  local text
  needs_writes
  session
  fresh
  write_session
  : >"$JOB/tmp/f"
  : >"$HOME/.local/state/agent-team/f"
  for text in "touch $WT/new" "rm $WT/README.md" "touch $GIT/new" "rm $JOB/tmp/f" "touch $JOB/tmp/new" \
    "rm $HOME/.local/state/agent-team/f" "touch $HOME/.local/state/agent-team/new" "git -C $WT commit -q --allow-empty -m x"; do
    confined "$WT" --session "$SFILE" -- bash -c "$text"
    [[ $status -ne 0 ]] || { echo "not refused: $text" >&2; return 1; }
  done
  [[ -e $WT/README.md && -e $JOB/tmp/f && -e $HOME/.local/state/agent-team/f ]]
  [[ ! -e $WT/new && ! -e $GIT/new && ! -e $JOB/tmp/new && ! -e $HOME/.local/state/agent-team/new ]]
  assert_equal "$(git -C "${WT:?}" rev-list --count HEAD)" 1
  # The same session file with no writes is today's remove-only domain, its roots included.
  edit_session 'del(.writes)'
  confined "$WT" --session "$SFILE" -- bash -c "rm $WT/README.md $JOB/tmp/f $HOME/.local/state/agent-team/f && touch $OUT/new"
  assert_equal "$status" 0
  [[ ! -e $WT/README.md && -e $OUT/new ]]
}

@test "write domain: a session's ordinary work inside its write set passes" {
  local text work
  needs_writes
  write_box
  work=(
    $'cat > a <<EOF\nx\nEOF\ngrep -q x a'
    'echo x | tr x y > b && grep -q y b'
    'diff <(echo a) <(echo a) && cat <(echo x) > c'
    'echo x > /dev/stdout | cat > d && grep -q x d'
    'echo x > /dev/null 2>/dev/null && : > /dev/null'
    '[[ $TMPDIR == '"$STMP"' ]] && d=$(mktemp -d) && touch "$d/f" && mv "$d/f" e && rm -rf "$d" && [[ -e e ]]'
    'flock lock true && [[ -e lock ]]'
    'mkdir -p x/y && ln -s y x/l && mv x z && rm -rf z'
    'echo a > f && sed -i s/a/b/ f && grep -q b f'
    'git init -q repo && git -C repo commit -q --allow-empty -m m && git -C repo status --short'
  )
  for text in "${work[@]}"; do
    confined "$IN" --session "$SFILE" -- bash -c "$text"
    [[ $status -eq 0 ]] ||
      { printf 'refused: %s\nstatus %s, stdout: %s\nstderr: %s\n' "$text" "$status" "$output" "$stderr" >&2; return 1; }
  done
}

@test "write domain: /dev/null and /proc are writable, another device is not, and /proc grants nothing beyond procfs" {
  needs_writes
  write_box
  confined "$IN" --session "$SFILE" -- bash -c 'printf probe >/proc/$$/comm && cat /proc/$$/comm && echo x >/dev/null'
  assert_equal "$status: $output" "0: probe"
  confined "$IN" --session "$SFILE" -- bash -c 'echo x >/dev/zero'
  [[ $status -ne 0 && $stderr == *"Permission denied"* ]]
  # Landlock resolves a /proc link to the path it names, so none reaches outside the set.
  confined "$OUT" --session "$SFILE" -- bash -c 'echo x >/proc/self/cwd/new'
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $OUT/new ]]
  confined "$IN" --session "$SFILE" -- bash -c 'exec 3<"$1" && echo x >/proc/self/fd/3/new' _ "$OUT"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $OUT/new ]]
}

@test "write domain: a new user namespace's uid_map under /proc is writable" {
  needs_writes
  unshare -Ur true 2>/dev/null || skip "this machine refuses an unprivileged user namespace"
  write_box
  confined "$IN" --session "$SFILE" -- unshare -Ur cat /proc/self/uid_map
  assert_equal "$status" 0
  assert_contains "$output" " $(id -u) "
}

@test "write domain: a file entry is written and truncated, its directory gains nothing, and a session's Bash call runs with its cwd file there" {
  needs_writes
  : >"$BOX/cwd"
  write_box file "$BOX/cwd"
  confined "$IN" --session "$SFILE" -- bash -c "echo one >$BOX/cwd && echo two >>$BOX/cwd"
  assert_equal "$status" 0
  assert_equal "$(cat "$BOX/cwd")" $'one\ntwo'
  confined "$IN" --session "$SFILE" -- bash -c "touch $BOX/beside || mv $BOX/cwd $BOX/moved || rm $BOX/cwd"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && -e $BOX/cwd && ! -e $BOX/beside && ! -e $BOX/moved ]]
  # Claude Code ends each call writing the working directory to a file, as bash_call does.
  bash_call "cd $IN && touch made"
  assert_equal "$status" 0
  assert_equal "$(cat "$BOX/cwd")" "$(realpath "$IN")"
  [[ -e $IN/made ]]
  bash_call "touch $OUT/new"
  [[ $status -ne 0 && ! -e $OUT/new ]]
}

@test "write domain: each command gets the confinement's variables and the env object's pairs, beside TMPDIR, and the wrapper's own win" {
  local show='echo "w=${AGENT_TEAM_CONFINE_WRITES-unset} r=${AGENT_TEAM_LEDGER_RELAY-unset} x=${XDG_CACHE_HOME-unset} e=${RUSTC_WRAPPER-unset}/ t=$TMPDIR p=${AGENT_TEAM_CONFINE_PREFIX-unset}"'
  unset RUSTC_WRAPPER
  write_box
  edit_session --arg cache "$STMP/cache" '.env = {XDG_CACHE_HOME: $cache, RUSTC_WRAPPER: "", TMPDIR: "/elsewhere",
    AGENT_TEAM_CONFINE_WRITES: "0", AGENT_TEAM_LEDGER_RELAY: "/elsewhere", AGENT_TEAM_CONFINE_PREFIX: "0"}'
  confined "$WT" --session "$SFILE" --entry prefix -- bash -c "$show"
  assert_equal "$status" 0
  assert_equal "$output" "w=1 r=$STMP/ledger-relay.jsonl x=$STMP/cache e=/ t=$STMP p=1"
  # A session file with no writes gets none of them, its env object unread.
  edit_session 'del(.writes)'
  confined "$WT" --session "$SFILE" -- bash -c "$show"
  assert_equal "$output" "w=unset r=unset x=unset e=unset/ t=$STMP p=unset"
}

@test "write domain on ABI 2: the remove-only domain from the session's roots, with its notice once per session tmp, and below 2 unconfined" {
  local notice="confine: this kernel's Landlock (ABI 2) cannot hold writes, so this command's writes are held by the text guard alone"
  session
  fresh
  write_session
  seams
  with CONFINE_TEST_ABI=2
  confined "$WT" --session "$SFILE" -- bash -c "touch $OUT/new && touch $WT/f && rm $WT/f && echo \$AGENT_TEAM_CONFINE_WRITES"
  assert_equal "$status: $output" "0: 1"
  assert_equal "$stderr" "$notice"
  [[ -e $OUT/new && -e $STMP/.confine-no-writes ]]
  confined "$WT" --session "$SFILE" -- bash -c "rm $OUT/keep"
  [[ $status -ne 0 && -e $OUT/keep ]]
  assert_equal "$stderr" "rm: cannot remove '$OUT/keep': Permission denied"
  # Below ABI 2 it runs unconfined, with today's notice, and the relay's variable is not set.
  with CONFINE_TEST_ABI=1
  confined "$WT" --session "$SFILE" -- bash -c "rm $OUT/keep && echo \${AGENT_TEAM_CONFINE_WRITES-unset}"
  assert_equal "$status: $output" "0: unset"
  assert_equal "$stderr" "confine: this machine has no Landlock (ABI 1), $UNCONFINED"
  [[ ! -e $OUT/keep ]]
}

@test "write domain: each entry that may never be one is refused with its text, exit 3, and nothing runs" {
  local told="the session file $SFILE names the write path" pair kind path text
  write_box
  seams
  cp "$SFILE" "$BOX/whole.json"
  ln -s "$IN" "$BOX/link-in"
  ln -s /dev/null "$BOX/link-null"
  ln -s "$TEAM_HOME" "$BOX/via"
  mkdir -p "$TEAM_HOME/tasks/T7/ui/sub" "$TEAM_HOME/tasks/T8/ui" "$HOME/.claude/jobs/0BADC0DE/tmp"
  local -a cases=(
    "dir|in|is not an absolute path"
    "file|dev/null|is not an absolute path"
    "dir|$BOX/link-in|is a link or no directory of this user's"
    "dir|/usr|is a link or no directory of this user's"
    "dir|$BOX/source|is a link or no directory of this user's"
    "dir|$BOX/missing|is a link or no directory of this user's"
    "file|$BOX/link-null|is a link or no regular file or device"
    "file|$IN|is a link or no regular file or device"
    "file|$BOX/missing|is a link or no regular file or device"
    "tree|$IN|is no /proc tree"
    "tree|/proc/self|is no /proc tree"
    "tree|/proc/sys|is no /proc tree"
    "dir|$TEAM_HOME|is, holds or is under $TEAM_HOME"
    "dir|$TEAM_HOME/tasks/T7|is, holds or is under $TEAM_HOME"
    "dir|$BOX/via/tasks/T7|is, holds or is under $TEAM_HOME"
    "dir|$TEAM_HOME/tasks/T8/ui|is, holds or is under $TEAM_HOME"
    "dir|$TEAM_HOME/tasks/T7/ui/sub|is, holds or is under $TEAM_HOME"
    "dir|$(dirname "$TEAM_HOME")|is, holds or is under $TEAM_HOME"
    "dir|$HOME|is, holds or is under $HOME/.config/agent-team"
    "dir|$SDIR|is, holds or is under $HOME/.config/agent-team"
    "file|$SFILE|is, holds or is under $HOME/.config/agent-team"
    "file|$PROGRAM|is, holds or is under $HOME/.config/agent-team"
    "dir|$JOB|is, holds or is under $HOME/.claude"
    "dir|$HOME/.claude/jobs/0BADC0DE/tmp|is, holds or is under $HOME/.claude"
  )
  for pair in "${cases[@]}"; do
    IFS='|' read -r kind path text <<<"$pair"
    whole
    write_session "$kind" "$path"
    refused_writes "$told $path, which $text"
  done
  # A writes or env of another shape.
  for text in '"x"' '["x"]' '[{"kind": "bogus", "path": "/proc"}]' '[{"kind": "dir"}]' '[{"kind": "dir", "path": ""}]' '{}'; do
    whole
    edit_session --argjson writes "$text" '.writes = $writes'
    refused_writes "the session file $SFILE names no writes"
  done
  for text in '[]' '"x"' '{"A": 1}' '{"": "x"}' '{"A=B": "x"}' '{"A": null}'; do
    whole
    edit_session --argjson env "$text" '.env = $env'
    refused_writes "the session file $SFILE names no env"
  done
  # A --root beside a write set.
  whole
  confined "$WT" --root "$WT" --session "$SFILE" -- touch "$WT/ran"
  assert_equal "$status: $stderr" "3: confine: --root names $WT, but the session file $SFILE names a write set, which is all that may change"
  # The whole file runs again.
  confined "$WT" --session "$SFILE" -- touch "$IN/ran"
  assert_equal "$status" 0
  [[ -e $IN/ran && ! -e $WT/ran ]]
}

@test "write domain: the job tmp and the task's images may be entries under a kept directory, exactly, and are written" {
  needs_writes
  mkdir -p "$TEAM_HOME/tasks/T7/ui"
  write_box dir "$JOB/tmp" dir "$TEAM_HOME/tasks/T7/ui"
  confined "$WT" --session "$SFILE" -- bash -c "touch $JOB/tmp/f $TEAM_HOME/tasks/T7/ui/shot.png"
  assert_equal "$status" 0
  [[ -e $JOB/tmp/f && -e $TEAM_HOME/tasks/T7/ui/shot.png ]]
  confined "$WT" --session "$SFILE" -- bash -c "touch $JOB/f || touch $TEAM_HOME/tasks/T7/f"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $JOB/f && ! -e $TEAM_HOME/tasks/T7/f ]]
}

@test "a team-heavy test inside a confined builder's domain and a planner's write set makes, updates and removes its run table entry" {
  needs_writes
  capacity_room $((16 * 1073741824))
  mkdir -p "$OUT" "$STMP"
  echo keep >"$OUT/keep"
  # A builder: the roots of bin/lib/confine-roots, the state directory among them.
  session
  heavy_in_domain
  # A planner of the same worktree: its write set alone.
  rm -rf "${SDIR:?}"
  mkdir -p "$GIT/refs/remotes"
  SERVER=$BOX/server.js
  : >"$SERVER"
  role_write planner
  assert_equal "$status" 0
  heavy_in_domain
}

# confine-session write --role: a role's write set, from bin/lib/confine-writes. ROLE_FILE is the
# file the writer reads, the checkout's unless rows_file wrote a copy's.
ROLE_FILE=$REPO_ROOT/bin/lib/confine-writes

# A linked worktree of a new repository as WT, its common git directory GIT with a refs/remotes
# directory, two other task directories OTHER1 and OTHER2, and a server SERVER that prints its
# TMPDIR and BREAKPAD_DUMP_LOCATION.
role_box() {
  rmdir "${WT:?}"
  MAIN=$(make_repo main)
  git -C "${MAIN:?}" worktree add -q "$WT" -b task
  GIT=$(realpath "$MAIN/.git")
  mkdir -p "$GIT/refs/remotes"
  OTHER1=$BOX/other1/.scratch/task OTHER2=$BOX/other2/.scratch/task
  mkdir -p "$OTHER1" "$OTHER2"
  SERVER=$BOX/server/index.js
  mkdir -p "$BOX/server"
  echo 'console.log(process.env.TMPDIR, process.env.BREAKPAD_DUMP_LOCATION);' >"$SERVER"
}

# The writer run for <role> with the test's values and every role option, then each <argument>
# given: role_write <role> [<argument>]...
role_write() {
  local role=$1
  shift
  run --separate-stderr "$WRITE" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" \
    --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$STMP" --role "$role" \
    --axi-session "$TASK-$role" --ui "$TEAM_HOME/tasks/$TASK/ui" --chrome-mcp "$SERVER" "$@"
}

# A copy of the writer beside a confine-writes file holding <line>...: rows_file <line>...
rows_file() {
  mkdir -p "$BOX/lib"
  cp "$REPO_ROOT/bin/lib/confine-session" "$REPO_ROOT/bin/lib/temp-files.sh" "$REPO_ROOT/bin/lib/confine-shell" \
    "$REPO_ROOT/bin/lib/confine.py" "$BOX/lib/"
  printf '%s\n' '# a comment' '' "$@" >"$BOX/lib/confine-writes"
  WRITE=$BOX/lib/confine-session ROLE_FILE=$BOX/lib/confine-writes
}

# A writes list of <kind> <path> pairs, compact: pairs <kind> <path>...
pairs() {
  jq -cn '[range(0; $ARGS.positional | length; 2) as $i | {kind: $ARGS.positional[$i], path: $ARGS.positional[$i + 1]}]' \
    --args "$@"
}

@test "confine-writes: the checkout's file holds each role's rows, each block under its comment, and topic has no worktree, git or stack row, and sets no path outside its tmp, nor lead a worktree or git one" {
  local rows
  rows=$(grep -v '^#' "$ROLE_FILE" | grep .)
  assert_equal "$rows" 'topic,planner,reviewer,lead dir @SCRATCH@
topic,planner,reviewer,lead dir @SESSION_TMP@
topic env NODE_COMPILE_CACHE @SESSION_TMP@/node-compile-cache
topic env PWTEST_CACHE_DIR @SESSION_TMP@/playwright-transform
topic env PUPPETEER_TMP_DIR @SESSION_TMP@
topic,planner,reviewer,lead dir @JOB_TMP@
topic,planner,reviewer,lead file /dev/null
topic,planner,reviewer,lead tree /proc
topic,planner,reviewer,lead dir @AXI@
planner dir @TASK_DIRS@
planner,topic,lead dir @UI@
planner,reviewer dir @WORKTREE@
planner,reviewer dir ~/.local/state/agent-team/stacks
planner,reviewer dir ~/.local/state/agent-team/capacity
planner,reviewer file ~/.local/state/agent-team/stacks.lock
planner,reviewer file ~/.local/state/agent-team/capacity.lock
planner,reviewer file ~/.local/state/agent-team/heavy.lock
planner,reviewer dir @SESSION_CACHE@
planner,reviewer env XDG_CACHE_HOME @SESSION_CACHE@
planner,reviewer env npm_config_cache @SESSION_CACHE@/npm
planner,reviewer env npm_config_store_dir @SESSION_CACHE@/pnpm-store
planner,reviewer env GOMODCACHE @SESSION_CACHE@/go-mod
planner,reviewer env CARGO_HOME @SESSION_CACHE@/cargo
planner,reviewer env PIP_CACHE_DIR @SESSION_CACHE@/pip
planner,reviewer env UV_CACHE_DIR @SESSION_CACHE@/uv
planner,reviewer env NODE_COMPILE_CACHE @SESSION_CACHE@/node-compile-cache
planner,reviewer env PWTEST_CACHE_DIR @SESSION_CACHE@/playwright-transform
planner,reviewer env PUPPETEER_TMP_DIR @SESSION_CACHE@
planner,reviewer,lead env RUSTC_WRAPPER
planner,reviewer env SCCACHE_SERVER_UDS @SESSION_TMP@/sccache.sock
planner,reviewer env CODEGRAPH_TELEMETRY 0
planner,reviewer env DO_NOT_TRACK 1
planner,reviewer env PLAYWRIGHT_BROWSERS_PATH ~/.cache/ms-playwright
planner,reviewer env RUSTUP_HOME ~/.rustup
lead dir ~/.cargo
lead dir ~/.cache
lead dir ~/.npm
lead dir ~/.local/share/pnpm
lead dir ~/.local/state/agent-team
lead env GIT_OPTIONAL_LOCKS 0
lead env GH_CONFIG_DIR @SESSION_TMP@/gh
lead env GH_TOKEN not-a-token'
  # Each row is in a block whose first line is a comment saying why.
  run -0 awk '/^#/ { said = 1; next } /^$/ { said = 0; next } !said { print "no comment above: " $0 }' "$ROLE_FILE"
  assert_equal "$output" ""
  run -0 awk '$1 ~ /(^|,)topic(,|$)/ && ($3 ~ /@WORKTREE@|agent-team/ || ($2 == "env" && $4 !~ /^@SESSION_TMP@/))' "$ROLE_FILE"
  assert_equal "$output" ""
  run -0 awk '$1 ~ /(^|,)lead(,|$)/ && $3 ~ /@(WORKTREE|TASK_DIRS)@/' "$ROLE_FILE"
  assert_equal "$output" ""
  # No role writes in the shared git directory, whose rows went with their placeholders.
  run -1 grep -c 'GIT_COMMON\|FETCH_HEAD' "$ROLE_FILE"
  assert_equal "$output" 0
}

@test "confine-session write --role planner: keeps the planner's rows, resolves each placeholder, and writes role, writes and env" {
  local wt cache
  role_box
  wt=$(realpath "$WT")
  cache=$HOME/.cache/agent-team/sessions/$TASK/${SDIR##*/}
  role_write planner --task-dir "$OTHER1" --task-dir "$OTHER2"
  assert_equal "$status: $output: $stderr" "0: $PROGRAM: "
  assert_equal "$(jq -r .role "$SFILE")" planner
  assert_equal "$(jq -c .writes "$SFILE")" "$(pairs dir "$wt/.scratch" dir "$STMP" file /dev/null tree /proc \
    dir "$HOME/.chrome-devtools-axi/sessions/$TASK-planner" dir "$OTHER1" dir "$OTHER2" dir "$TEAM_HOME/tasks/$TASK/ui" \
    dir "$wt" dir "$HOME/.local/state/agent-team/stacks" dir "$HOME/.local/state/agent-team/capacity" \
    file "$HOME/.local/state/agent-team/stacks.lock" file "$HOME/.local/state/agent-team/capacity.lock" \
    file "$HOME/.local/state/agent-team/heavy.lock" dir "$cache")"
  assert_equal "$(jq -c .env "$SFILE")" "$(jq -cn --arg t "$STMP" --arg c "$cache" --arg h "$HOME" '{XDG_CACHE_HOME: $c,
    npm_config_cache: "\($c)/npm", npm_config_store_dir: "\($c)/pnpm-store", GOMODCACHE: "\($c)/go-mod",
    CARGO_HOME: "\($c)/cargo", PIP_CACHE_DIR: "\($c)/pip", UV_CACHE_DIR: "\($c)/uv",
    NODE_COMPILE_CACHE: "\($c)/node-compile-cache", PWTEST_CACHE_DIR: "\($c)/playwright-transform", PUPPETEER_TMP_DIR: $c, RUSTC_WRAPPER: "",
    SCCACHE_SERVER_UDS: "\($t)/sccache.sock", CODEGRAPH_TELEMETRY: "0", DO_NOT_TRACK: "1", PLAYWRIGHT_BROWSERS_PATH: "\($h)/.cache/ms-playwright",
    RUSTUP_HOME: "\($h)/.rustup"}')"
  # The rest of the file is today's, version 1 still, and the job tmp joins only by job.
  assert_equal "$(jq -c 'del(.shell, .role, .writes, .env)' "$SFILE")" "$(jq -cn --arg task "$TASK" --arg home "$HOME" \
    --arg team "$(realpath "$TEAM_HOME")" --arg worktree "$wt" --arg git "$GIT" --arg tmp "$STMP" \
    '{version: 1, task: $task, home: $home, kept: [$team, ($home + "/.config/agent-team"), ($home + "/.claude")], worktree: $worktree, git_dir: $git, session_tmp: $tmp}')"
  # What it made: each directory mode 700.
  assert_equal "$(stat -c %a "$wt/.scratch" "$STMP" "$cache" "$TEAM_HOME/tasks/$TASK/ui" \
    "$HOME/.chrome-devtools-axi" "$HOME/.chrome-devtools-axi/sessions" "$HOME/.chrome-devtools-axi/sessions/$TASK-planner" | tr '\n' ' ')" \
    "700 700 700 700 700 700 700 "
  assert_equal "$(find "$SDIR" -mindepth 1 | LC_ALL=C sort)" "$PROGRAM
$SDIR/chrome-devtools-mcp.mjs
$SFILE"
  # Written with no --task-dir, it names no other task's directory, and never a path in the
  # shared git directory.
  role_write planner
  assert_equal "$status" 0
  assert_equal "$(jq -c '[.writes[].path | select(startswith($o))]' --arg o "$BOX/other" "$SFILE")" "[]"
  assert_equal "$(jq -c '[.writes[].path | select(startswith($g) or endswith("FETCH_HEAD"))]' --arg g "$GIT" "$SFILE")" "[]"
}

@test "confine-session write --role: topic and reviewer keep their own rows, and a session without a role gets no writes" {
  local wt
  role_box
  wt=$(realpath "$WT")
  role_write topic --task-dir "$OTHER1"
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(jq -c '[.role, .writes, .env]' "$SFILE")" "[\"topic\",$(pairs dir "$wt/.scratch" dir "$STMP" file /dev/null \
    tree /proc dir "$HOME/.chrome-devtools-axi/sessions/$TASK-topic" dir "$TEAM_HOME/tasks/$TASK/ui"),$(jq -cn --arg t "$STMP" '{NODE_COMPILE_CACHE: "\($t)/node-compile-cache",
    PWTEST_CACHE_DIR: "\($t)/playwright-transform", PUPPETEER_TMP_DIR: $t}')]"
  # A topic's session tmp is made, and no folder for caches, since no row of its names
  # @SESSION_CACHE@.
  [[ -d $STMP && ! -e $HOME/.cache/agent-team/sessions ]]
  rm -rf "${STMP:?}"
  role_write reviewer --task-dir "$OTHER1"
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(jq -c '[.role, .writes]' "$SFILE")" "[\"reviewer\",$(pairs dir "$wt/.scratch" dir "$STMP" file /dev/null \
    tree /proc dir "$HOME/.chrome-devtools-axi/sessions/$TASK-reviewer" dir "$wt" dir "$HOME/.local/state/agent-team/stacks" \
    dir "$HOME/.local/state/agent-team/capacity" file "$HOME/.local/state/agent-team/stacks.lock" \
    file "$HOME/.local/state/agent-team/capacity.lock" file "$HOME/.local/state/agent-team/heavy.lock" \
    dir "$HOME/.cache/agent-team/sessions/$TASK/${SDIR##*/}")]"
  assert_equal "$(jq -r '.env | keys | length' "$SFILE")" 16
  # Today's write, with no --role, has none of the three keys and no Chrome server, which a
  # second write takes away.
  session_dir
  assert_equal "$(jq -c '[has("role"), has("writes"), has("env")]' "$SFILE")" "[false,false,false]"
  assert_equal "$(find "$SDIR" -mindepth 1 | LC_ALL=C sort)" "$PROGRAM
$SFILE"
  # The role's options are taken only with --role.
  for option in --axi-session --ui --task-dir --chrome-mcp; do
    write_with "$option" /x
    assert_equal "$status: $stderr" "2: confine-session: --axi-session, --ui, --task-dir and --chrome-mcp are taken only with --role; see confine-session --help"
  done
  # --fetch-head is no option of any role's.
  for role in planner reviewer; do
    role_write "$role" --fetch-head /x
    assert_equal "$status: $stderr" "2: confine-session: write takes no --fetch-head; see confine-session --help"
  done
}

# The lead's write set, resolved for role_box's worktree and the sandbox's HOME: lead_writes
lead_writes() {
  pairs dir "$(realpath "$WT")/.scratch" dir "$STMP" file /dev/null tree /proc \
    dir "$HOME/.chrome-devtools-axi/sessions/$TASK-lead" dir "$TEAM_HOME/tasks/$TASK/ui" dir "$HOME/.cargo" \
    dir "$HOME/.cache" dir "$HOME/.npm" dir "$HOME/.local/share/pnpm" dir "$HOME/.local/state/agent-team"
}

@test "confine-session write --role lead: the lead's write set has no worktree, its file says calls, and calls/ is there, empty" {
  role_box
  role_write lead
  assert_equal "$status: $output: $stderr" "0: $PROGRAM: "
  assert_equal "$(jq -c '[.version, .role, .calls]' "$SFILE")" '[1,"lead",true]'
  assert_equal "$(jq -c .writes "$SFILE")" "$(lead_writes)"
  assert_equal "$(jq -c .env "$SFILE")" "{\"RUSTC_WRAPPER\":\"\",\"GIT_OPTIONAL_LOCKS\":\"0\",\"GH_CONFIG_DIR\":\"$STMP/gh\",\"GH_TOKEN\":\"not-a-token\"}"
  # What it made: the caches a home lacks and gh's directory, which is empty, each mode 700.
  assert_equal "$(stat -c %a "$SDIR/calls" "$STMP/gh" "$HOME/.cargo" "$HOME/.cache" "$HOME/.npm" "$HOME/.local/share/pnpm" \
    "$HOME/.local/state/agent-team" | tr '\n' ' ')" "700 700 700 700 700 700 700 "
  assert_equal "$(find "$SDIR/calls" "$STMP/gh" -mindepth 1)" ""
  local session
  session=$(jq -r .session "$SFILE")
  [[ $session =~ ^[0-9a-f]{12}$ ]]
  # job keeps the keys and adds the job tmp.
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  assert_equal "$(jq -r .session "$SFILE")" "$session"
  assert_equal "$(jq -c '[.calls, .writes[-1].path]' "$SFILE")" "[true,\"$JOB/tmp\"]"
  # A second write keeps calls/ and what is in it, since a call may still run on its lock there, and
  # names another session.
  : >"$SDIR/calls/toolu_1.lock"
  role_write lead
  assert_equal "$status" 0
  [[ -e $SDIR/calls/toolu_1.lock && $(jq -r .session "$SFILE") =~ ^[0-9a-f]{12}$ ]]
  [[ $(jq -r .session "$SFILE") != "$session" ]]
  # No other session has the keys or the directory.
  rm -rf "${SDIR:?}"
  role_write planner
  assert_equal "$status: $(jq -c 'has("calls") or has("session")' "$SFILE")" "0: false"
  [[ ! -e $SDIR/calls ]]
}

@test "confine-session write --role: a path still missing is left out of the writes, said on stderr" {
  local wt
  role_box
  wt=$(realpath "$WT")
  rmdir "$OTHER2"
  role_write planner --task-dir "$OTHER1" --task-dir "$OTHER2"
  assert_equal "$status" 0
  assert_equal "$stderr" "confine-session: left $OTHER2 out of the planner's write set, since it is missing"
  run -0 jq -r '.writes[].path' "$SFILE"
  [[ $output == *"$OTHER1"* && $output != *"$OTHER2"* ]]
  assert_equal "${#lines[@]}" 14
}

# A copy of the writer and its wrapper as they meet a Mac: the write sets' /proc row names
# NO_PROC, which is not there, as /proc is not on macOS, and the wrapper reads no Landlock:
# on_no_proc
on_no_proc() {
  NO_PROC=$BOX/no-proc
  mkdir -p "$BOX/lib"
  cp "$REPO_ROOT/bin/lib/confine-session" "$REPO_ROOT/bin/lib/temp-files.sh" \
    "$REPO_ROOT/bin/lib/confine-shell" "$BOX/lib/"
  cp "$BATS_TEST_DIRNAME/helpers/confine-seams.py" "$BOX/lib/confine.py"
  sed "s| tree /proc\$| tree $NO_PROC|" "$ROLE_FILE" >"$BOX/lib/confine-writes"
  run -0 grep -c " tree $NO_PROC\$" "$BOX/lib/confine-writes"
  with CONFINE_REAL="$CONFINE" CONFINE_TEST_ABI=0
  WRITE=$BOX/lib/confine-session
}

@test "a machine with no /proc, as macOS is: a topic, planner or reviewer session leaves the tree row out, saying so, and its Bash call runs" {
  local role written
  role_box
  on_no_proc
  for role in topic planner reviewer; do
    role_write "$role"
    assert_equal "$status" 0
    written=$stderr
    bash_call 'echo the command ran'
    # Shown when the call fails: the wrapper's refusal.
    echo "$stderr"
    assert_equal "$role: $status: $output" "$role: 0: the command ran"
    assert_equal "$written" "confine-session: left $NO_PROC out of the $role's write set, since it is missing"
    assert_equal "$(jq -c '[.writes[] | select(.kind == "tree")]' "$SFILE")" "[]"
  done
}

@test "confine-session write --role reviewer: a home with no team state gets its stack, admission and heavy-run paths made, so none is left out" {
  local state=$HOME/.local/state/agent-team
  role_box
  [[ ! -e $state ]]
  role_write reviewer
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(jq -c '[.writes[] | select(.path | startswith($s))]' --arg s "$state/" "$SFILE")" \
    "$(pairs dir "$state/stacks" dir "$state/capacity" file "$state/stacks.lock" file "$state/capacity.lock" file "$state/heavy.lock")"
  assert_equal "$(stat -c %a "$state" "$state/stacks" "$state/capacity" | tr '\n' ' ')" "700 700 700 "
  [[ -f $state/stacks.lock && ! -s $state/stacks.lock && -f $state/capacity.lock && ! -s $state/capacity.lock ]]
  [[ -f $state/heavy.lock && ! -s $state/heavy.lock ]]
  # One already there is kept as it is.
  echo held >"$state/heavy.lock"
  role_write reviewer
  assert_equal "$status: $(<"$state/heavy.lock")" "0: held"
}

@test "confine-session job adds the job tmp to a role's writes once, leaves a missing one out, and gives a session without a role none" {
  role_box
  role_write topic
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  assert_equal "$(stat -c %a "$SFILE")" 400
  assert_equal "$(jq -c '[.job_tmp, .writes[-1], (.writes | map(select(.path == $j)) | length)]' --arg j "$JOB/tmp" "$SFILE")" \
    "[\"$JOB/tmp\",{\"kind\":\"dir\",\"path\":\"$JOB/tmp\"},1]"
  # Another id, whose job tmp is not there yet: recorded as job_tmp, left out of the writes, and
  # the earlier job's entry taken out.
  run --separate-stderr "$WRITE" job --dir "$SDIR" --session-id 0badc0df
  assert_equal "$status: $stderr" "0: confine-session: left $HOME/.claude/jobs/0badc0df/tmp out of the topic's write set, since it is missing"
  assert_equal "$(jq -c '[.job_tmp, (.writes | map(select(.path | startswith($j))) | length)]' --arg j "$HOME/.claude/jobs/" "$SFILE")" \
    "[\"$HOME/.claude/jobs/0badc0df/tmp\",0]"
  session_dir
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  assert_equal "$(jq -c '[.job_tmp, has("writes")]' "$SFILE")" "[\"$JOB/tmp\",false]"
}

@test "confine-session write --role refuses a role the file does not name, a row it cannot read and a relative or .. path, writing nothing" {
  local row option other given
  role_box
  role_write builder
  assert_equal "$status: $stderr" "1: confine-session: $ROLE_FILE names no write set for the role builder"
  for row in 'planner dir' 'planner' 'planner dirs /x' 'planner,builder dir /x' ',planner dir /x' 'planner dir /x y' \
    'planner env 1X y' 'planner env' 'planner dir @NOPE@/x' 'planner env X @TASK_DIRS@' 'planner env X @JOB_TMP@' \
    'planner dir @JOB_TMP@/@SCRATCH@' 'planner file @FETCH_HEAD@' 'planner dir @GIT_COMMON@/objects'; do
    rows_file 'planner dir @SCRATCH@' "$row"
    role_write planner
    assert_equal "$status: $stderr" "1: confine-session: cannot read line 4 of $ROLE_FILE: $row"
  done
  rows_file 'planner dir @SCRATCH@'
  rm "$ROLE_FILE"
  role_write planner
  assert_equal "$status: $stderr" "1: confine-session: cannot read $ROLE_FILE"
  rows_file 'planner dir @SCRATCH@' 'planner dir @UI@' 'planner dir @TASK_DIRS@' 'planner dir x/y'
  role_write planner --ui ui
  assert_equal "$status: $stderr" "1: confine-session: the write path ui is not an absolute path"
  role_write planner --task-dir "$OTHER1/../x"
  assert_equal "$status: $stderr" "1: confine-session: the write path $OTHER1/../x holds a .. part"
  role_write planner
  assert_equal "$status: $stderr" "1: confine-session: the write path x/y is not an absolute path"
  [[ ! -e $SDIR && ! -e $WT/.scratch && ! -e $TEAM_HOME/tasks/$TASK/ui && ! -e $STMP ]]
  # A role's row that needs an option the command line lacks is a malformed command line.
  rows_file 'planner dir @SCRATCH@' 'planner dir @AXI@' 'planner dir @UI@'
  for option in --axi-session --ui; do
    given=()
    for other in --axi-session --ui; do
      [[ $other == "$option" ]] || given+=("$other" "$([[ $other == --axi-session ]] && echo name || echo /x)")
    done
    run --separate-stderr "$WRITE" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" \
      --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$STMP" --role planner --chrome-mcp "$SERVER" "${given[@]}"
    assert_equal "$status: $stderr" "2: confine-session: the planner's rows take $option; see confine-session --help"
  done
  role_write planner --axi-session 'a/b'
  assert_equal "$status" 2
  role_write planner --chrome-mcp server.js
  assert_equal "$status: $stderr" "2: confine-session: --chrome-mcp takes an absolute path; see confine-session --help"
  run --separate-stderr "$WRITE" write --dir "$SDIR" --task "$TASK" --worktree "$WT" --git-dir "$GIT" \
    --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$STMP" --role planner --axi-session x --ui /x
  assert_equal "$status: $stderr" "2: confine-session: --role takes --chrome-mcp; see confine-session --help"
  [[ ! -e $SDIR ]]
}

@test "confine-session write --role refuses a write set that is, holds or is under the confinement directory, or reaches it by a link, writing nothing" {
  local confine=$HOME/.config/agent-team/confine row
  role_box
  ln -s "$HOME/.config" "$BOX/link"
  for row in 'dir /' 'dir ~/.config' 'dir ~/.config/agent-team' 'dir ~/.config/agent-team/confine' "dir ~/.config/agent-team/confine/$TASK" \
    "file ~/.config/agent-team/confine/$TASK/builder.test--22/calls/toolu_1.json" "dir $BOX/link"; do
    rows_file "lead $row"
    role_write lead
    row=${row#* }
    assert_equal "$status: $stderr" "1: confine-session: the write path ${row/#\~/$HOME} reaches the confinement directory $confine, which no command may write"
  done
  [[ ! -e $SDIR && ! -e $STMP ]]
}

@test "confine-session write --role lead is refused on a Mac, which has no Landlock, writing nothing" {
  role_box
  stub_command uname
  stub_reply uname Darwin
  role_write lead
  assert_equal "$status: $stderr" "1: confine-session: a lead's session is confined on Linux alone, and this is Darwin"
  [[ ! -e $SDIR && ! -e $STMP ]]
  # The other roles are not.
  role_write planner
  assert_equal "$status" 0
}

@test "confine-session write --role writes the Chrome server's wrapper, mode 400, which sets the session tmp as TMPDIR, and a crash directory in it, before the server runs" {
  local what path
  role_box
  role_write reviewer
  assert_equal "$status" 0
  assert_equal "$(stat -c %a "$SDIR/chrome-devtools-mcp.mjs")" 400
  assert_equal "$(<"$SDIR/chrome-devtools-mcp.mjs")" "// Written by confine-session for $TASK's builder.test--22: axi's Chrome server, with the session tmp as its TMPDIR and its browser's crash directory there.
import { mkdirSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
process.env.TMPDIR = '$STMP';
mkdirSync('$STMP/chrome-crashes', { recursive: true });
process.env.BREAKPAD_DUMP_LOCATION = '$STMP/chrome-crashes';
await import(pathToFileURL('$SERVER').href);"
  command -v node >/dev/null || skip "no node on this machine"
  run -0 env TMPDIR=/elsewhere BREAKPAD_DUMP_LOCATION=/elsewhere node "$SDIR/chrome-devtools-mcp.mjs"
  assert_equal "$output" "$STMP $STMP/chrome-crashes"
  [[ -d $STMP/chrome-crashes ]]
  # A session tmp that has the directory already starts the server again.
  run -0 node "$SDIR/chrome-devtools-mcp.mjs"
  assert_equal "$output" "$STMP $STMP/chrome-crashes"
  # A server path or session tmp holding a quote, a backslash or a newline is refused.
  for what in "a single quote:it's" 'a backslash:a\b' "a newline:a"$'\n'"b"; do
    path=$BOX/${what#*:}/index.js
    role_write reviewer --chrome-mcp "$path"
    assert_equal "$status: $stderr" "1: confine-session: $path holds ${what%%:*}, which the Chrome server's wrapper may not"
    role_write reviewer --session-tmp "$BOX/${what#*:}"
    assert_equal "$status: $stderr" "1: confine-session: $BOX/${what#*:} holds ${what%%:*}, which the Chrome server's wrapper may not"
  done
}

@test "confine-session write --role: a command through the written program writes @SCRATCH@ and is refused one directory above it and in the shared git directory" {
  needs_writes
  role_box
  role_write topic
  assert_equal "$status" 0
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $WT/.scratch/made $JOB/tmp/made"
  assert_equal "$status: $stderr" "0: "
  [[ -e $WT/.scratch/made && -e $JOB/tmp/made ]]
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $WT/made"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $WT/made ]]
  # A planner writes nothing in the shared git directory: a file under its remote-tracking refs is
  # refused, and so is its own git fetch, which moves no ref.
  local other before
  other=$BOX/pusher
  git clone -q "$BATS_TEST_TMPDIR/origin/main.git" "$other"
  git -C "${other:?}" commit -q --allow-empty -m "chore: more"
  git -C "${other:?}" push -q origin main
  before=$(git -C "${WT:?}" rev-parse -q --verify refs/remotes/origin/main || true)
  role_write planner
  assert_equal "$status" 0
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $GIT/refs/remotes/made"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $GIT/refs/remotes/made ]]
  run --separate-stderr env -C "$WT" "$PROGRAM" "git fetch -q origin"
  [[ $status -ne 0 ]]
  assert_equal "$(git -C "${WT:?}" rev-parse -q --verify refs/remotes/origin/main || true)" "$before"
  [[ ! -e $(git -C "${WT:?}" rev-parse --path-format=absolute --git-path FETCH_HEAD) ]]
  run --separate-stderr env -C "$WT" "$PROGRAM" "touch $BOX/made"
  [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $BOX/made ]]
}

@test "confine-session write --role: each tool cache of a planner and a reviewer is in a folder of its own session's on disk, and the owner's caches and another session's folder are refused" {
  needs_writes
  local role program own other path names='XDG_CACHE_HOME npm_config_cache npm_config_store_dir GOMODCACHE CARGO_HOME PIP_CACHE_DIR UV_CACHE_DIR NODE_COMPILE_CACHE PWTEST_CACHE_DIR PUPPETEER_TMP_DIR'
  local caches=$HOME/.cache/agent-team/sessions
  role_box
  mkdir -p "$HOME/.cargo/registry" "$HOME/.cache/sccache"
  for role in planner reviewer; do
    program=$HOME/.config/agent-team/confine/$TASK/$role.agent-team/bash
    own=$caches/$TASK/$role.agent-team
    SDIR=${program%/*} role_write "$role"
    assert_equal "$status: $stderr" "0: "
    # As the session meets it: the value each tool reads, and a write there as the tool makes it.
    run --separate-stderr env -C "$WT" "$program" "for name in $names; do
      mkdir -p \"\${!name}\" && touch \"\${!name}/made\" && echo \"\${!name}\"; done"
    assert_equal "$status: $stderr" "0: "
    assert_equal "$output" "$(printf '%s\n' "$own" "$own"/{npm,pnpm-store,go-mod,cargo,pip,uv,node-compile-cache,playwright-transform} "$own")"
    [[ -e $own/cargo/made && ! -e $STMP/cache ]]
    assert_equal "$(stat -c %a "$own" "$caches/$TASK" "$caches" | tr '\n' ' ')" "700 700 700 "
  done
  # The reviewer's shell, the last written, against the owner's caches, the planner's folder of the
  # same task and another task's.
  other=$caches/T8/planner.agent-team
  mkdir -p "$other"
  for path in "$HOME/.cargo/registry" "$HOME/.cache/sccache" "$HOME/.cache" "$caches/$TASK/planner.agent-team" "$caches/$TASK" "$other"; do
    run --separate-stderr env -C "$WT" "$program" "touch $path/refused"
    [[ $status -ne 0 && $stderr == *"Permission denied"* && ! -e $path/refused ]]
  done
}

@test "confine-session write --role: a link or a file at the task's folder of tool caches is refused and named, before anything is made, and a topic's launch is not" {
  role_box
  local caches=$HOME/.cache/agent-team/sessions target=$BOX/target role
  mkdir -p "$caches" "$target"
  ln -s "$target" "$caches/$TASK"
  for role in planner reviewer; do
    role_write "$role"
    assert_equal "$status: $stderr" "1: confine-session: $caches/$TASK is a link, no directory or another user's"
    assert_equal "$(find "$target" -mindepth 1)" ""
    [[ ! -e $SDIR && ! -e $STMP ]]
  done
  # No row of a topic's names the folder.
  role_write topic
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(find "$target" -mindepth 1)" ""

  rm "$caches/$TASK"
  : >"$caches/$TASK"
  role_write planner
  assert_equal "$status: $stderr" "1: confine-session: $caches/$TASK is a link, no directory or another user's"
}

@test "confine-session write --role: a topic session, which may write neither capacity.lock nor the run table, reads the table under that lock with status and cleans nothing" {
  needs_writes
  role_box
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state/capacity/runs/000000000000"
  : >"$state/capacity/runs/000000000000/lock"
  : >"$state/capacity.lock"
  role_write topic
  assert_equal "$status" 0
  run -0 "$WRITE" job --dir "$SDIR" --session-id 0badc0de
  run --separate-stderr env -C "$WT" "$PROGRAM" ": >>$state/capacity.lock"
  [[ $status -ne 0 && $stderr == *"Permission denied"* ]]
  run --separate-stderr env -C "$WT" "$PROGRAM" "$REPO_ROOT/bin/team-capacity status --stored --json"
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(jq -c '[.schema, .reserved.runs]' <<<"$output")" '["team-capacity/1",0]'
  [[ -f $state/capacity/runs/000000000000/lock ]]
}

@test "confine-session write --role reviewer and topic: a plain remerge diff is refused in the shared git directory, git-tmp-objects' prints the hand hunk, and the shared objects stay as they were" {
  needs_writes
  role_box
  # The worktree's repository registered, so git-tmp-objects finds it by its record.
  printf '%s\n' '[main]' 'repo = "example/main"' 'path = "projects/main"' 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' '' \
    '[main.pool]' 'provider = "git"' 'slots = ["slots/main/1"]' >"$TEAM_HOME/projects.toml"
  # A merge in the worktree whose conflict in file.txt was resolved by hand.
  echo one >"$WT/file.txt"
  git -C "${WT:?}" add file.txt
  git -C "${WT:?}" commit -q -m "feat: one"
  git -C "${WT:?}" branch side
  echo ours >"$WT/file.txt"
  git -C "${WT:?}" commit -q -am "feat: ours"
  git -C "${WT:?}" checkout -q side
  echo theirs >"$WT/file.txt"
  git -C "${WT:?}" commit -q -am "feat: theirs"
  git -C "${WT:?}" checkout -q task
  git -C "${WT:?}" merge -q side >/dev/null 2>&1 || true
  echo "hand resolution" >"$WT/file.txt"
  git -C "${WT:?}" commit -q -am "Merge branch 'side' into task"
  local merge before role
  merge=$(git -C "${WT:?}" rev-parse HEAD)
  # And a branch from main whose merge with side is clean, its tree in no commit.
  git -C "${WT:?}" checkout -q -b extra main
  echo extra >"$WT/extra.txt"
  git -C "${WT:?}" add extra.txt
  git -C "${WT:?}" commit -q -m "feat: extra"
  git -C "${WT:?}" checkout -q task
  before=$(find "$GIT/objects" | LC_ALL=C sort)
  for role in reviewer topic; do
    role_write "$role"
    assert_equal "$status" 0
    # The kernel refuses git's temporary object directory, and git 2.56 says only that, with no
    # diff, and exits 0; its merge-tree fails.
    run --separate-stderr env -C "$WT" "$PROGRAM" "git show --remerge-diff --format= $merge"
    assert_equal "$output|$stderr" "|error: unable to create temporary object directory"
    run --separate-stderr env -C "$WT" "$PROGRAM" "git merge-tree --write-tree extra side"
    [[ $status -ne 0 && $stderr == *"insufficient permission for adding an object"* ]] || return 1
    run --separate-stderr env -C "$WT" "$PROGRAM" "$REPO_ROOT/bin/lib/git-tmp-objects show --remerge-diff --format= $merge"
    assert_equal "$status: $stderr" "0: "
    assert_contains "$output" "remerge CONFLICT (content): Merge conflict in file.txt"
    assert_contains "$output" "+hand resolution"
    run --separate-stderr env -C "$WT" "$PROGRAM" "$REPO_ROOT/bin/lib/git-tmp-objects merge-tree --write-tree extra side"
    assert_equal "$status: $stderr" "0: "
    [[ $output =~ ^[0-9a-f]{40}$ ]] || return 1
    assert_equal "$(find "$GIT/objects" | LC_ALL=C sort)" "$before"
    # Its directory went with it from the session tmp.
    assert_equal "$(find "$STMP" -mindepth 1 -maxdepth 1 -name 'tmp.*')" ""
  done
  # Unconfined, the plain remerge diff prints the hunk, so the refusal was the domain's.
  run -0 env -C "$WT" git show --remerge-diff --format= "$merge"
  assert_contains "$output" "+hand resolution"
}

# A lead's session on role_box's worktree, whose Bash calls write their directory to its tmp.
lead_box() {
  role_box
  role_write lead
  [[ -f $SFILE && -d $SDIR/calls ]]
  CWD_FILE=$STMP/cwd
}

# The call file and the lock the guard makes for a helper's call: the session file without calls,
# GH_CONFIG_DIR and GH_TOKEN, its write set the lead's and each <kind> <path> pair: call_file <id>
# [<kind> <path>]...
call_file() {
  local id=$1
  shift
  jq --argjson more "$(pairs "$@")" '.writes += $more | del(.calls, .env.GH_CONFIG_DIR, .env.GH_TOKEN)' "$SFILE" >"$SDIR/calls/$id.json"
  : >"$SDIR/calls/$id.lock"
  chmod 600 "$SDIR/calls/$id.json" "$SDIR/calls/$id.lock"
}

# bash_call with the guard's mark as the command's last line: marked_call [-l] <id> <command>
marked_call() {
  local login=()
  if [[ $1 == -l ]]; then
    login=(-l)
    shift
  fi
  bash_call "${login[@]}" "$2"$'\n'"# team-agent $1"
}

@test "calls: with no mark a lead's call changes no tracked file, by a redirect, sed -i, Python or git checkout, and git diff and git log work" {
  needs_writes
  lead_box
  local command tracked=$WT/README.md before
  [[ -s $tracked ]]
  before=$(<"$tracked")
  for command in 'echo more >>README.md' 'sed -i s/./x/ README.md' "python3 -c 'open(\"README.md\", \"w\")'"; do
    bash_call "$command"
    [[ $status -ne 0 && $stderr == *"Permission denied"* && $(<"$tracked") == "$before" ]] || { echo "$command: $status $stderr" && return 1; }
  done
  echo changed >"$tracked"
  bash_call 'git checkout -- README.md'
  [[ $status -ne 0 && $(<"$tracked") == changed ]]
  bash_call 'git diff --stat && git log --format=%s -1'
  assert_equal "$status: $stderr" "0: "
  assert_contains "$output" "README.md"
  assert_contains "$output" "$(git -C "${WT:?}" log --format=%s -1)"
  bash_call 'echo kept >.scratch/kept'
  assert_equal "$status: $(<"$WT/.scratch/kept")" "0: kept"
}

@test "calls: under the real guard a helper's shell call writes the tree, the lead's does not, and no helper's writes a file another holds" {
  needs_writes
  lead_box
  echo "You are a helper." >"$BOX/helper.md"
  echo other >"$WT/other"
  guard_event SubagentStart a1 "" "" '{}'
  assert_equal "$status: $stderr" "0: "
  guarded_call a1 toolu_01 'echo helper >README.md'
  assert_equal "$status: $stderr: $(<"$WT/README.md")" "0: : helper"
  guarded_call "" toolu_02 'echo lead >README.md'
  [[ $status -ne 0 && $stderr == *"Permission denied"* && $(<"$WT/README.md") == helper ]]
  guard_event SubagentStart a2 "" "" '{}'
  assert_equal "$status: $stderr" "0: "
  guard_event PreToolUse a2 Edit toolu_03 "$(jq -n --arg path "$WT/other" '{file_path: $path, old_string: "other", new_string: "two"}')"
  assert_equal "$status: $stderr" "0: "
  guarded_call a2 toolu_04 'echo two >other'
  assert_equal "$status: $stderr: $(<"$WT/other")" "0: : two"
  guarded_call a1 toolu_05 'echo one >other'
  [[ $status -ne 0 && $stderr == *"Permission denied"* && $(<"$WT/other") == two ]]
}

@test "calls: after a relaunch the first helper is alone, whatever helper the last session left live" {
  needs_writes
  relaunched_lead
  guarded_call a2 toolu_2 'echo x >README.md'
  assert_equal "$status: $stderr: $(<"$WT/README.md")" "0: : x"
}

@test "calls: after a relaunch a helper edits a file the last session's open call had" {
  needs_writes
  relaunched_lead
  a2_edits toolu_2
  assert_equal "$status: $stderr" "0: "
}

@test "calls: a process of the last session's call keeps the tree across a relaunch until it ends" {
  needs_writes
  local held
  mkfifo "$BOX/one"
  relaunched_lead "bash -c 'read -r _ <\"$BOX/one\"' >/dev/null 2>&1 &"
  a2_edits toolu_2
  held="$status: $stderr"
  timeout 20 bash -c ': >"$1"' _ "$BOX/one"
  assert_contains "$held" "2: "
  assert_contains "$held" "a process that helper a1 left running still has the whole tree; have it ended"
  wait_for_condition 20 "the lock to be free" lock_is_free
  a2_edits toolu_3
  assert_equal "$status: $stderr" "0: "
}

@test "calls: a mark picks its call file for both forms, so a call writes the file and the directory it names and no other" {
  needs_writes
  lead_box
  local command
  mkdir "$WT/target"
  echo other >"$WT/other"
  call_file toolu_01Ab-c file "$WT/README.md" dir "$WT/target"
  marked_call toolu_01Ab-c 'echo mine >README.md && mkdir target/debug && echo built >target/debug/out && rm target/debug/out'
  assert_equal "$status: $stderr" "0: "
  assert_equal "$(<"$WT/README.md")" mine
  [[ -d $WT/target/debug ]]
  marked_call -l toolu_01Ab-c 'echo login >README.md'
  assert_equal "$status: $stderr: $(<"$WT/README.md")" "0: : login"
  for command in 'echo more >>other' 'echo new >new' 'rm README.md' 'rm other' 'mv README.md target/'; do
    marked_call toolu_01Ab-c "$command"
    [[ $status -ne 0 && $stderr == *"Permission denied"* ]] || { echo "$command: $status $stderr" && return 1; }
  done
  assert_equal "$(<"$WT/README.md") $(<"$WT/other")" "login other"
  [[ ! -e $WT/new ]]
}

@test "calls: a mark with no call file gets the session's own set, as does an id with a slash or a dot, and the last mark counts" {
  needs_writes
  lead_box
  local id
  call_file toolu_1 file "$WT/README.md"
  # Each id with a slash, and toolu.1, names a call file that is there and would give the write.
  cp "$SDIR/calls/toolu_1.json" "$SDIR/toolu_1.json"
  cp "$SDIR/calls/toolu_1.json" "$SDIR/calls/toolu.1.json"
  : >"$SDIR/calls/toolu.1.lock"
  for id in toolu_2 ../toolu_1 "$SDIR/calls/toolu_1" ./toolu_1 toolu.1 toolu_1.json ''; do
    marked_call "$id" 'echo no >README.md'
    [[ $status -ne 0 && $stderr == *"Permission denied"* ]] || { echo "$id: $status $stderr" && return 1; }
    # An earlier good mark is no answer to a bad last one.
    marked_call "$id" 'echo no >README.md # team-agent toolu_1'
    [[ $status -ne 0 && $stderr == *"Permission denied"* ]] || { echo "after a good one, $id: $status $stderr" && return 1; }
  done
  assert_equal "$(<"$WT/README.md")" main
  marked_call toolu_1 $'echo yes >README.md\n# team-agent toolu_2'
  assert_equal "$status: $stderr: $(<"$WT/README.md")" "0: : yes"
  # The guard refuses a lead's command that holds the text "# team-agent", so another spelling of it
  # is no mark.
  for id in '#\ team-agent\ toolu_1' '#\ team-agent toolu_1' '# team-agent\ toolu_1' '#  team-agent toolu_1' \
    $'#\tteam-agent toolu_1' '#team-agent toolu_1' $'# team-agent toolu_1\\'; do
    bash_call "echo borrowed >README.md"$'\n'"$id"
    [[ $status -ne 0 && $stderr == *"Permission denied"* ]] || { echo "$id: $status $stderr" && return 1; }
  done
  assert_equal "$(<"$WT/README.md")" yes
}

@test "calls: a session file without the key gives a marked call its own set, and any value but true or false is refused" {
  needs_writes
  lead_box
  local value
  call_file toolu_1 file "$WT/README.md"
  edit_session 'del(.calls)'
  marked_call toolu_1 'echo no >README.md'
  [[ $status -ne 0 && $stderr == *"Permission denied"* ]]
  marked_call toolu_1 'echo own >.scratch/own'
  assert_equal "$status: $stderr" "0: "
  edit_session '.calls = false'
  marked_call toolu_1 'echo no >README.md'
  [[ $status -ne 0 && $stderr == *"Permission denied"* ]]
  for value in '"true"' 1 null '{}'; do
    edit_session --argjson value "$value" '.calls = $value'
    confined "$WT" --session "$SFILE" -- touch "$WT/.scratch/ran"
    assert_equal "$status: $stderr" "3: confine: the session file $SFILE names a calls that is neither true nor false"
  done
  [[ ! -e $WT/.scratch/ran ]]
  assert_equal "$(<"$WT/README.md")" main
}

@test "calls: a call file that cannot be trusted or read, and a lock that is missing or a link, are refused, and nothing runs" {
  needs_writes
  lead_box
  local call=$SDIR/calls/toolu_1.json lock=$SDIR/calls/toolu_1.lock
  refused_call() {
    confined "$WT" --session "$SFILE" --shell -- -c $'touch .scratch/ran\n# team-agent toolu_1'
    assert_equal "$status: $stderr" "3: confine: $1"
    [[ ! -e $WT/.scratch/ran ]]
  }
  call_file toolu_1
  chmod 620 "$call"
  refused_call "the session file $call is a link, no regular file, another user's, or writable by group or others"
  rm "${call:?}"
  ln -s "$SFILE" "$call"
  refused_call "the session file $call is a link, no regular file, another user's, or writable by group or others"
  rm "${call:?}"
  echo '[]' >"$call"
  chmod 600 "$call"
  refused_call "cannot read the session file $call: it holds no JSON object"
  jq 'del(.writes)' "$SFILE" >"$call"
  refused_call "the call file $call names no writes"
  call_file toolu_1 dir "$HOME/.config/agent-team"
  refused_call "the session file $call names the write path $HOME/.config/agent-team, which is, holds or is under $HOME/.config/agent-team"
  call_file toolu_1
  rm "${lock:?}"
  refused_call "cannot read the call's lock $lock: No such file or directory"
  ln -s "$call" "$lock"
  refused_call "the call's lock $lock is a link, no regular file, another user's, or writable by group or others"
}

@test "calls: a call the guard ends while it waits for its lock is refused, and nothing runs" {
  needs_writes
  lead_box
  local call=$SDIR/calls/toolu_1.json lock=$SDIR/calls/toolu_1.lock
  call_file toolu_1
  seams
  with CONFINE_TEST_CALL_ENDED="$call"
  confined "$WT" --session "$SFILE" --shell -- -c $'touch .scratch/ran\n# team-agent toolu_1'
  assert_equal "$status: $stderr" "3: confine: cannot read the call's lock $lock: No such file or directory"
  [[ ! -e $WT/.scratch/ran && ! -e $call && ! -e $lock ]]
}

@test "calls: off Linux, which has no keeper, a session file that says calls is refused, and nothing runs" {
  lead_box
  seams
  with CONFINE_TEST_PLATFORM=darwin
  confined "$WT" --session "$SFILE" -- touch "$WT/.scratch/ran"
  assert_equal "$status: $stderr" "3: confine: the session file $SFILE gives a call a write set of its own, which needs Linux"
  [[ ! -e $WT/.scratch/ran ]]
}

# What a call leaves behind in these tests waits on the fifo .scratch/<name>, so a test ends it by
# opening the fifo, with no pid to find: hold <name>...
hold() {
  local name
  for name in "$@"; do mkfifo "$WT/.scratch/$name"; done
}

# Ends the process that waits on the fifo: let_go <name>
let_go() {
  timeout 20 bash -c ': >"$1"' _ "$WT/.scratch/$1"
}

# What the guard asks of the lock: whether nothing the call left still runs.
lock_is_free() {
  flock -n -x "$SDIR/calls/toolu_1.lock" true
}

# A marked call through the prefix form, or with --both as a Bash call goes, through the shell form
# and in it the prefix form, in the background, in a session and a group of its own, with INT not
# ignored, its pid in $CALL and its shell's, once that runs, in $SHELL_PID:
# start_call [--both] <command>
start_call() {
  local both='' line
  if [[ $1 == --both ]]; then
    both=yes
    shift
  fi
  # Builtins alone: bash drops an INT that comes while it waits for a program that then ends well.
  line="echo \$\$ >.scratch/pid; $1"$'\n# team-agent toolu_1'
  [[ -z $both ]] || line="$PROGRAM $(claude_quoted "$line")"
  rm -f "${WT:?}/.scratch/pid"
  env --default-signal=INT,QUIT setsid env -C "$WT" "$PROGRAM" -c -- "$line" \
    </dev/null >"$BOX/call.out" 2>&1 3>&- &
  CALL=$!
  wait_for_condition --alive "$CALL" 20 "the call's shell to run" test -s "$WT/.scratch/pid"
  SHELL_PID=$(<"$WT/.scratch/pid")
}

@test "calls: the lock is held while anything the call left runs, however it left, and is free once the last one ends" {
  needs_writes
  lead_box
  local wait_on="bash -c 'read -r _ <.scratch/one'" command held shared
  hold one two
  call_file toolu_1
  marked_call toolu_1 'echo done'
  assert_equal "$status: $output$stderr" "0: done"
  lock_is_free
  for command in \
    "$wait_on >/dev/null 2>&1 &" \
    "nohup setsid $wait_on >/dev/null 2>&1 &" \
    "( ( $wait_on >/dev/null 2>&1 & ) & )" \
    "env -i $(command -v bash) -c 'read -r _ <.scratch/one' >/dev/null 2>&1 &" \
    "python3 -c 'import subprocess as s; s.Popen([\"bash\", \"-c\", \"read -r _ <.scratch/one\"], stdout=s.DEVNULL, stderr=s.DEVNULL, start_new_session=True)'"; do
    marked_call toolu_1 "$command"
    held=yes shared=no
    ! lock_is_free || held=no
    ! flock -n -s "$SDIR/calls/toolu_1.lock" true || shared=yes
    let_go one
    assert_equal "$command: $status: $stderr: $held $shared" "$command: 0: : yes yes"
    wait_for_condition 20 "the lock to be free after $command" lock_is_free
  done
  marked_call toolu_1 "$wait_on >/dev/null 2>&1 & setsid bash -c 'read -r _ <.scratch/two' >/dev/null 2>&1 &"
  let_go one
  held=yes
  ! lock_is_free || held=no
  let_go two
  assert_equal "$held" yes
  wait_for_condition 20 "the lock to be free after the last one" lock_is_free
}

@test "calls: a call's output and exit code come back when its shell ends, whatever it left running" {
  needs_writes
  lead_box
  hold one
  call_file toolu_1
  marked_call toolu_1 $'setsid bash -c \'read -r _ <.scratch/one\' >/dev/null 2>&1 &\necho out\necho err >&2\nexit 7'
  let_go one
  assert_equal "$status: $output: $stderr" "7: out: err"
  marked_call toolu_1 'kill -TERM $$'
  assert_equal "$status" 143
  confined "$WT" --session "$SFILE" -- cat - "# team-agent toolu_1" <<<'from stdin'
  assert_equal "$status: $output" "1: from stdin"
  run -127 --separate-stderr env -C "$WT" python3 -I "$CONFINE" --session "$SFILE" -- no-such-program "# team-agent toolu_1"
  assert_equal "$stderr" "confine: cannot run no-such-program: No such file or directory"
  confined "$WT" --session "$SFILE" -- "$WT/README.md" "# team-agent toolu_1"
  assert_equal "$status: $stderr" "126: confine: cannot run $WT/README.md: Permission denied"
  wait_for_condition 20 "the lock to be free" lock_is_free
}

@test "calls: a call whose stderr is closed runs, and its exit code comes back" {
  needs_writes
  lead_box
  local ended=0
  call_file toolu_1
  env -C "$WT" "$PROGRAM" -c $'echo ran; exit 5\n# team-agent toolu_1' >"$BOX/call.out" 2>&- || ended=$?
  assert_equal "$ended: $(<"$BOX/call.out")" "5: ran"
  ended=0
  env -C "$WT" python3 -I "$CONFINE" --session "$SFILE" -- bash -c 'echo ran; exit 5' "# team-agent toolu_1" \
    >"$BOX/call.out" 2>&- || ended=$?
  assert_equal "$ended: $(<"$BOX/call.out")" "5: ran"
  wait_for_condition 20 "the lock to be free" lock_is_free
}

@test "calls: a process whose parent ended is reaped while the call still runs" {
  needs_writes
  lead_box
  call_file toolu_1
  cat >"$WT/.scratch/orphan.py" <<'PY'
import os, subprocess, sys, time
pid = int(subprocess.run(["bash", "-c", "true >/dev/null & echo $!"], stdout=subprocess.PIPE, check=True).stdout)
for _ in range(1000):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        sys.exit(0)
    time.sleep(0.01)
sys.exit("still there")
PY
  marked_call toolu_1 'python3 .scratch/orphan.py'
  assert_equal "$status: $stderr" "0: "
}

@test "calls: a TERM or an INT sent to the call ends its shell, and a shell's own trap answers it" {
  needs_writes
  lead_box
  local signal ended
  hold one
  call_file toolu_1
  for signal in TERM INT HUP QUIT; do
    start_call 'exec cat .scratch/one'
    kill -s "$signal" "$CALL"
    ended=0
    wait "$CALL" || ended=$?
    assert_equal "$signal $ended" "$signal $((128 + $(kill -l "$signal")))"
    gone_or_zombie "$SHELL_PID"
    wait_for_condition 20 "the lock to be free after $signal" lock_is_free
  done
  start_call $'trap \'echo trapped; exit 5\' TERM\n>.scratch/trap-set\nexec 9<>.scratch/one\nread -r _ <&9'
  wait_for_condition --alive "$CALL" 20 "the shell's trap to be set" test -e "$WT/.scratch/trap-set"
  kill -s TERM "$CALL"
  ended=0
  wait "$CALL" || ended=$?
  assert_equal "$ended: $(<"$BOX/call.out")" "5: trapped"
}

@test "calls: a TERM to the whole group of a call through both forms ends it with its shell's own exit code" {
  needs_writes
  lead_box
  local ended=0
  hold one
  call_file toolu_1
  start_call --both $'trap \'echo trapped >.scratch/trapped; exit 5\' TERM\n>.scratch/trap-set\nexec 9<>.scratch/one\nread -r _ <&9'
  wait_for_condition --alive "$CALL" 20 "the shell's trap to be set" test -e "$WT/.scratch/trap-set"
  kill -s TERM -- "-$CALL"
  wait "$CALL" || ended=$?
  assert_equal "$ended: $(<"$WT/.scratch/trapped")" "5: trapped"
  gone_or_zombie "$SHELL_PID"
  wait_for_condition 20 "the lock to be free" lock_is_free
}

@test "calls: a KILL of the call's group ends its shell and leaves the lock held until a detached child has ended" {
  needs_writes
  lead_box
  local ended=0 held=yes
  hold one two
  call_file toolu_1
  start_call $'setsid bash -c \'echo >.scratch/left; read -r _ <.scratch/one\' >/dev/null 2>&1 &\nexec cat .scratch/two'
  wait_for_condition --alive "$CALL" 20 "the detached child to run" test -e "$WT/.scratch/left"
  kill -s KILL -- "-$CALL"
  wait "$CALL" || ended=$?
  gone_or_zombie "$SHELL_PID"
  ! lock_is_free || held=no
  let_go one
  assert_equal "$ended $held" "137 yes"
  wait_for_condition 20 "the lock to be free" lock_is_free
}

@test "calls: a KILL of the call's first process alone ends its shell too" {
  needs_writes
  lead_box
  hold one
  call_file toolu_1
  start_call 'exec cat .scratch/one'
  kill -s KILL "$CALL"
  gone_or_zombie "$SHELL_PID"
  wait_for_condition 20 "the lock to be free" lock_is_free
}

@test "calls: gh in a script finds no login with no mark, and the session's with a call file" {
  needs_writes
  lead_box
  call_file toolu_1
  mkdir "$BOX/worker-gh" "$WT/.scratch/bin"
  echo worker >"$BOX/worker-gh/hosts.yml"
  ln "$(shared gh-status <<'STUB'
#!/bin/bash
[[ $* == "auth status" ]] && cat "${GH_CONFIG_DIR:-$HOME/.config/gh}/hosts.yml"
STUB
  )" "$WT/.scratch/bin/gh"
  printf 'PATH=$PWD/.scratch/bin:$PATH\ngh auth status\n' >"$WT/.scratch/ask"
  # shellcheck disable=SC2030 # each test is a subshell of its own
  export GH_CONFIG_DIR=$BOX/worker-gh
  bash_call 'bash .scratch/ask'
  assert_equal "$status: $output" "1: "
  marked_call toolu_1 'bash .scratch/ask'
  assert_equal "$status: $output" "0: worker"
}

# The stub gives a token as gh does: GH_TOKEN's unless empty, else hosts.yml's, else the keyring's.
@test "calls: gh in a script gets a word that is no token with no mark, though a keyring holds a login, and the session's token in a helper's call" {
  needs_writes
  lead_box
  echo prompt >"$BOX/helper.md"
  mkdir "$BOX/worker-gh" "$WT/.scratch/bin"
  echo worker >"$BOX/worker-gh/hosts.yml"
  ln "$(shared gh-token <<'STUB'
#!/bin/bash
if [[ -n ${GH_TOKEN:-} ]]; then
  token=$GH_TOKEN
else
  token=$(cat "${GH_CONFIG_DIR:-$HOME/.config/gh}/hosts.yml" 2>/dev/null) || token=keyring
fi
case "$1 $2" in
  "auth token") echo "$token" ;;
  "auth git-credential") echo "password=$token" ;;
  *) exit 1 ;;
esac
STUB
  )" "$WT/.scratch/bin/gh"
  printf 'PATH=$PWD/.scratch/bin:$PATH\ngh auth token\ngh auth git-credential get\n' >"$WT/.scratch/ask"
  # shellcheck disable=SC2031 # each test is a subshell of its own
  export GH_CONFIG_DIR=$BOX/worker-gh GH_TOKEN=
  bash_call 'bash .scratch/ask'
  assert_equal "$status: $output" $'0: not-a-token\npassword=not-a-token'
  guard_event SubagentStart a1 '' '' '{}'
  assert_equal "$status: $stderr" "0: "
  guarded_call a1 toolu_1 'bash .scratch/ask'
  assert_equal "$status: $output" $'0: worker\npassword=worker'
}
