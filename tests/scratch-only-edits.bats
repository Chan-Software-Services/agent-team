#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034,SC2088 # wt, tmp, job and the reasons are
# helpers/scratch-hook.bash's, hook_tmpdir and hook_job its shell's; a ~ is part of a command as an
# agent types it
#
# hooks/scratch-only-edits: the planner's and reviewer's PreToolUse hook lets file edits, and shell
# redirections and tee, write only inside the worktree's .scratch/ directory, and links (ln, link
# and cp) point only to a path there.
# This file holds the edit tools, the judge of a shell target, the commands planners and reviewers
# write most often, the messages and the settings; the grammar the hook reads is in
# scratch-only-edits-grammar.bats, and what it follows (cd and variables) in
# scratch-only-edits-follow.bats.

load helpers/common
load helpers/scratch-hook

setup() {
  scratch_setup
}

@test "an edit inside .scratch/ passes" {
  edit -0 "$wt/.scratch/task/notes.md"
  assert_equal "$output$stderr" ""
  edit -0 "$wt/.scratch/new-dir/new-file.md"
  edit -0 .scratch/task/notes.md
  # Relative to the session's working directory, which may have moved into .scratch/.
  edit -0 task/notes.md "$wt/.scratch"
}

@test "an edit outside .scratch/ is blocked with the reason on stderr" {
  edit -2 "$wt/src/main.sh"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt/src/main.sh); $STOP"$'\n'"$PATH_CHECKS; refused at path:outside."
  edit -2 "$HOME/elsewhere/x"
  edit -2 "$wt/.scratch"-other/x
  assert_contains "$stderr" "(tried $wt/.scratch-other/x)"
}

@test "relative paths and .. escapes are resolved before the check" {
  edit -2 src/main.sh
  assert_contains "$stderr" "(tried $wt/src/main.sh)"
  edit -2 "$wt/.scratch/../src/main.sh"
  assert_contains "$stderr" "(tried $wt/src/main.sh)"
  edit -2 .scratch/task/../../README.md
  assert_contains "$stderr" "(tried $wt/README.md)"
}

@test "a symlink from .scratch/ to outside it is blocked" {
  ln -s "$wt/src" "$wt/.scratch/src"
  edit -2 "$wt/.scratch/src/main.sh"
  assert_contains "$stderr" "(tried $wt/src/main.sh)"
  ln -s "$HOME/elsewhere/target.md" "$wt/.scratch/file.md"
  edit -2 "$wt/.scratch/file.md"
  assert_contains "$stderr" "(tried $HOME/elsewhere/target.md)"
}

@test "the root is the project directory, or the session's working directory without one" {
  mkdir -p "$HOME/project/.scratch"
  CLAUDE_PROJECT_DIR=$HOME/project edit -0 "$HOME/project/.scratch/x"
  CLAUDE_PROJECT_DIR=$HOME/project edit -2 "$wt/.scratch/x"
  assert_contains "$stderr" "only under $HOME/project/.scratch"
  unset CLAUDE_PROJECT_DIR
  edit -0 "$HOME/project/.scratch/x" "$HOME/project"
  edit -2 "$wt/.scratch/x" "$HOME/project"
  assert_contains "$stderr" "only under $HOME/project/.scratch"
}

@test "a notebook edit is checked by its notebook path" {
  run_bin -2 --separate-stderr hooks/scratch-only-edits \
    <<<"$(jq -cn --arg cwd "$wt" '{cwd: $cwd, tool_name: "NotebookEdit", tool_input: {notebook_path: "src/a.ipynb"}}')"
  assert_contains "$stderr" "(tried $wt/src/a.ipynb)"
}

@test "with no team home named, an edit or a shell write is still judged" {
  homeless() {
    TMPDIR=$tmp run --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/scratch-only-edits" <<<"$(jq -cn --arg cwd "$wt" \
      --arg tool "$1" --argjson input "$2" '{hook_event_name: "PreToolUse", cwd: $cwd, tool_name: $tool, tool_input: $input}')"
  }
  [[ ! -e $HOME/.config/agent-team/home ]]
  homeless Write '{"file_path": "src/main.sh", "content": "x"}'
  assert_equal "$status" 2
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt/src/main.sh); $STOP"$'\n'"$PATH_CHECKS; refused at path:outside."
  homeless Write '{"file_path": ".scratch/task/notes.md", "content": "x"}'
  assert_equal "$status:$stderr" 0:
  homeless Bash '{"command": "echo x > src/a"}'
  assert_equal "$status" 2
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may write files only under $wt/.scratch (tried $wt/src/a); the allowed way: write there with the Write tool, not a shell redirection or tee. $GO_BY_IT"$'\n'"$SHELL_CHECKS, targets; refused at targets:outside."
  homeless Bash '{"command": "echo x > .scratch/a"}'
  assert_equal "$status:$stderr" 0:
}

# two_worktrees: the ledger opens T9 in $wt and adds $wt2, in another project, as team-open --task
# T9 --add does; it also opens ticket 01's worktree $wt3 of T9, another task T8's $wt8, and adds
# and returns $wt4 of T9. The session is T9's planner, as its settings' env says.
two_worktrees() {
  wt2=$HOME/wt2 wt3=$HOME/wt3 wt4=$HOME/wt4 wt8=$HOME/wt8
  mkdir -p "$wt2/.scratch/task" "$wt2/src" "$wt3/.scratch/task" "$wt4/.scratch/task" "$wt8/.scratch/task"
  jq -cn --arg wt "$wt" --arg wt2 "$wt2" --arg wt3 "$wt3" --arg wt4 "$wt4" --arg wt8 "$wt8" '"2026-11-18T00:00:00Z" as $ts
    | {ts: $ts, task: "T9", event: "opened", project: "a", branch: "fix/T9-x", worktree: $wt},
      {ts: $ts, task: "T9", event: "worktree-added", project: "b", branch: "fix/T9-x", worktree: $wt2},
      {ts: $ts, task: "T9", event: "worktree-added", project: "a", branch: "fix/T9-x--01", ticket: "01", worktree: $wt3},
      {ts: $ts, task: "T9", event: "worktree-added", project: "c", branch: "fix/T9-x", worktree: $wt4},
      {ts: $ts, task: "T9", event: "worktree-returned", project: "c", worktree: $wt4},
      {ts: $ts, task: "T8", event: "opened", project: "b", branch: "fix/T8-y", worktree: $wt8}' >>"$TEAM_HOME/ledger.jsonl"
  export AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T9
}

# write <status> <file_path>: run the hook on a Write call.
write() {
  run_bin "$1" --separate-stderr hooks/scratch-only-edits \
    <<<"$(jq -cn --arg p "$2" --arg cwd "$wt" '{hook_event_name: "PreToolUse", cwd: $cwd, tool_name: "Write",
      tool_input: {file_path: $p, content: "x"}}')"
}

@test "a planner of a task with two worktrees writes the other worktree's task directory, by an edit tool or the shell" {
  two_worktrees
  write -0 "$wt2/.scratch/task/spec.md"
  assert_equal "$output$stderr" ""
  write -0 "$wt2/.scratch/task/tickets/08-x.md"
  edit -0 "$wt2/.scratch/task/scope.txt"
  passes "echo x > $wt2/.scratch/task/spec.md" "cmd | tee -a ~/wt2/.scratch/task/scope.txt" \
    "cd ~/wt2 && cat > .scratch/task/tickets/08-x.md <<'X'
text
X"
  # Its own .scratch/ is still all its own.
  write -0 "$wt/.scratch/notes.md"
  passes 'echo x > .scratch/x'
}

@test "a planner is still refused the other worktree's code and its .scratch/ outside task/, naming each directory it may write" {
  two_worktrees
  write -2 "$wt2/src/main.sh"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch or $wt2/.scratch/task (tried $wt2/src/main.sh); $STOP"$'\n'"$PATH_CHECKS, task-dirs; refused at path:outside."
  write -2 "$wt2/.scratch/notes.md"
  assert_contains "$stderr" "(tried $wt2/.scratch/notes.md)"
  write -2 "$wt2/.scratch/task-other/x"
  assert_contains "$stderr" "(tried $wt2/.scratch/task-other/x)"
  write -2 "$wt2/.scratch/task/../../src/x"
  assert_contains "$stderr" "(tried $wt2/src/x)"
  shell -2 "echo x > $wt2/src/a; echo y > $wt2/.scratch/task/ok"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may write files only under $wt/.scratch or $wt2/.scratch/task (tried $wt2/src/a); the allowed way: write there with the Write tool, not a shell redirection or tee. $GO_BY_IT"$'\n'"$SHELL_CHECKS, targets, task-dirs; refused at targets:outside."
}

@test "a planner's refusal of a command the hook does not read, or of a target it cannot work out, names each directory it may write" {
  two_worktrees
  shell -2 'cmd | t{e,}e out'
  assert_equal "$stderr" "Blocked by scratch-only-edits: this command holds the command word t{e,}e, which this hook does not read, so it cannot tell where the command writes; the allowed way: rewrite it without that, or write files under $wt/.scratch or $wt2/.scratch/task with the Write tool. $GO_BY_IT"$'\n'"$SHELL_CHECKS, task-dirs; refused at grammar."
  shell -2 'cmd > "$out"'
  assert_equal "$stderr" "Blocked by scratch-only-edits: this hook cannot tell where these targets point: \"\$out\" ($expansion); the allowed way: spell each path out, or write files under $wt/.scratch or $wt2/.scratch/task with the Write tool. $GO_BY_IT"$'\n'"$SHELL_CHECKS, targets, task-dirs; refused at targets:unknown."
}

@test "a planner is refused a ticket worktree's, another task's and a returned worktree's task directory" {
  two_worktrees
  local dir
  for dir in "$wt3" "$wt8" "$wt4"; do
    write -2 "$dir/.scratch/task/spec.md"
    assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch or $wt2/.scratch/task (tried $dir/.scratch/task/spec.md); $STOP"$'\n'"$PATH_CHECKS, task-dirs; refused at path:outside."
    shell -2 "echo x > $dir/.scratch/task/spec.md"
    assert_contains "$stderr" "(tried $dir/.scratch/task/spec.md)"
  done
}

@test "a planner is refused a path through a link into the other worktree, and a task directory that is a link" {
  two_worktrees
  ln -s "$wt2/src" "$wt2/.scratch/task/src"
  write -2 "$wt2/.scratch/task/src/main.sh"
  assert_contains "$stderr" "(tried $wt2/src/main.sh)"
  shell -2 "echo x > $wt2/.scratch/task/src/main.sh"
  assert_contains "$stderr" "(tried $wt2/.scratch/task/src/main.sh)"
  # A task directory that is itself a link is no task directory the planner may write.
  rm -r -- "${wt2:?}/.scratch/task"
  ln -s "$wt2/src" "$wt2/.scratch/task"
  write -2 "$wt2/.scratch/task/spec.md"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt2/src/spec.md); $STOP"$'\n'"$PATH_CHECKS, task-dirs; refused at path:outside."
  # A worktree reached through a link is judged by its real path.
  rm -- "$wt2/.scratch/task"
  mkdir -p "$wt2/.scratch/task"
  ln -s "$wt2" "$HOME/wt2-link"
  write -0 "$HOME/wt2-link/.scratch/task/spec.md"
}

@test "a reviewer, a planner whose root is no worktree of its task, and a planner with no team home keep their own .scratch/ alone" {
  two_worktrees
  AGENT_TEAM_ROLE=reviewer write -2 "$wt2/.scratch/task/spec.md"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt2/.scratch/task/spec.md); $STOP"$'\n'"$PATH_CHECKS; refused at path:outside."
  AGENT_TEAM_ROLE=reviewer shell -2 "echo x > $wt2/.scratch/task/spec.md"
  assert_contains "$stderr" "only under $wt/.scratch (tried"
  AGENT_TEAM_TASK=T8 write -2 "$wt2/.scratch/task/spec.md"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt2/.scratch/task/spec.md); $STOP"$'\n'"$PATH_CHECKS, task-dirs; refused at path:outside."
  CLAUDE_PROJECT_DIR=$wt8 write -2 "$wt2/.scratch/task/spec.md"
  assert_contains "$stderr" "only under $wt8/.scratch (tried"
  CLAUDE_PROJECT_DIR=$wt3 write -2 "$wt2/.scratch/task/spec.md"
  assert_contains "$stderr" "only under $wt3/.scratch (tried"
  TMPDIR=$tmp run --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/scratch-only-edits" <<<"$(jq -cn --arg cwd "$wt" \
    --arg p "$wt2/.scratch/task/spec.md" '{hook_event_name: "PreToolUse", cwd: $cwd, tool_name: "Write", tool_input: {file_path: $p, content: "x"}}')"
  assert_equal "$status:$stderr" "2:Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt2/.scratch/task/spec.md); $STOP"$'\n'"$PATH_CHECKS; refused at path:outside."
  # The ops session's one file stays its one file.
  run_bin -2 --separate-stderr hooks/scratch-only-edits .scratch/answer.md \
    <<<"$(jq -cn --arg p "$wt2/.scratch/task/spec.md" --arg cwd "$wt" '{cwd: $cwd, tool_name: "Write", tool_input: {file_path: $p}}')"
  assert_contains "$stderr" "may edit one file only"
}

@test "input it cannot read is refused, naming why" {
  local input
  for input in 'not json' '' '[]' '{"tool_input": {"file_path": "src/a"}}' '{"tool_name": 5}' '"Write"'; do
    run_bin -2 --separate-stderr hooks/scratch-only-edits <<<"$input"
    [[ $stderr == "Blocked: scratch-only-edits could not read the hook's input (JSON with a tool_name); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."$'\n'"scratch-only-edits checks: arguments, input; could not decide at input." ]] ||
      { printf 'input %s: stderr %s\n' "$input" "$stderr" >&2; return 1; }
  done
}

@test "each refusal ends with its checks line, naming the row that refused, and the report agrees" {
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
  edit -2 "$wt/src/main.sh"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt/src/main.sh); $STOP"$'\n'"$PATH_CHECKS; refused at path:outside."
  one -2 Write "$wt/.scratch/task/notes.md"
  assert_equal "${stderr##*$'\n'}" "$PATH_CHECKS; refused at path:one-file."
  shell -2 'echo x > src/a'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets; refused at targets:outside."
  shell -2 'echo x > "$out"'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets; refused at targets:unknown."
  # Both kinds at once: the unknown target's message comes first, and so does its row.
  shell -2 'echo x > "$out"; echo y > src/a'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets; refused at targets:unknown."
  shell -2 'ln -s ../src .scratch/s'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets; refused at targets:link."
  # A link and a write outside: the write's message comes first, and so does its row.
  shell -2 'ln -s ../src .scratch/s; echo y > src/a'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets; refused at targets:outside."
  shell -2 'cmd | t{e,}e out'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS; refused at grammar."
  # A form the walk refuses unread, once the whole command is read, is the reader's too.
  shell -2 '$cmd > .scratch/a'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS; refused at grammar."
  assert_equal "$(jq -c '[.verdict, .at, (.checks | join(" "))]' "$TEAM_GUARD_REPORT")" \
    '["refused","path:outside","arguments input path"]
["refused","path:one-file","arguments input path"]
["refused","targets:outside","arguments input command triggers grammar targets"]
["refused","targets:unknown","arguments input command triggers grammar targets"]
["refused","targets:unknown","arguments input command triggers grammar targets"]
["refused","targets:link","arguments input command triggers grammar targets"]
["refused","targets:outside","arguments input command triggers grammar targets"]
["refused","grammar","arguments input command triggers grammar"]
["refused","grammar","arguments input command triggers grammar"]'
}

@test "a planner's refusal names the ledger's read among its checks, and stays at its own row" {
  two_worktrees
  write -2 "$wt2/src/main.sh"
  assert_equal "${stderr##*$'\n'}" "$PATH_CHECKS, task-dirs; refused at path:outside."
  shell -2 "echo x > $wt2/src/a"
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, targets, task-dirs; refused at targets:outside."
  shell -2 'cmd | t{e,}e out'
  assert_equal "${stderr##*$'\n'}" "$SHELL_CHECKS, task-dirs; refused at grammar."
  # A ledger it cannot read: could not decide at task-dirs.
  fails_on_call jq open_worktrees
  write -2 "$wt2/src/main.sh"
  assert_equal "${stderr##*$'\n'}" "$PATH_CHECKS, task-dirs; could not decide at task-dirs."
}

@test "a pass prints nothing, and writes its checks to the report only when TEAM_GUARD_REPORT names one" {
  edit -0 "$wt/.scratch/task/notes.md"
  shell -0 ls
  local report=$BATS_TEST_TMPDIR/report.jsonl
  [[ ! -e $report ]]
  TEAM_GUARD_REPORT=$report edit -0 "$wt/.scratch/task/notes.md"
  assert_equal "$output$stderr" ""
  TEAM_GUARD_REPORT=$report shell -0 ls
  TEAM_GUARD_REPORT=$report shell -0 'echo x > .scratch/a'
  assert_equal "$(jq -c . "$report")" \
    '{"guard":"scratch-only-edits","verdict":"pass","checks":["arguments","input","path"],"at":null}
{"guard":"scratch-only-edits","verdict":"pass","checks":["arguments","input","command","triggers"],"at":null}
{"guard":"scratch-only-edits","verdict":"pass","checks":["arguments","input","command","triggers","grammar","targets"],"at":null}'
}

@test "an edit with no path, an empty one or one that is not a string could not decide at path" {
  local tool field input arg
  for tool in Write Edit MultiEdit NotebookEdit; do
    field=file_path
    [[ $tool != NotebookEdit ]] || field=notebook_path
    for input in '{}' "{\"$field\": \"\"}" "{\"$field\": null}" "{\"$field\": 5}" "{\"$field\": [\"src/a\"]}" '"src/a"'; do
      for arg in '' .scratch/answer.md; do
        run_bin -2 --separate-stderr hooks/scratch-only-edits ${arg:+"$arg"} <<<"$(jq -cn --arg cwd "$wt" --arg tool "$tool" \
          --argjson input "$input" '{cwd: $cwd, tool_name: $tool, tool_input: $input}')"
        assert_equal "$stderr" "Blocked: scratch-only-edits could not read the edit's path (tool_input.$field, a string that is not empty); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."$'\n'"$PATH_CHECKS; could not decide at path."
      done
    done
  done
  # A notebook edit is read by its notebook path alone, and any other edit by its file path alone.
  run_bin -2 --separate-stderr hooks/scratch-only-edits \
    <<<"$(jq -cn --arg cwd "$wt" '{cwd: $cwd, tool_name: "NotebookEdit", tool_input: {file_path: ".scratch/a.ipynb"}}')"
  assert_equal "${stderr##*$'\n'}" "$PATH_CHECKS; could not decide at path."
  run_bin -2 --separate-stderr hooks/scratch-only-edits \
    <<<"$(jq -cn --arg cwd "$wt" '{cwd: $cwd, tool_name: "Write", tool_input: {notebook_path: ".scratch/a.md"}}')"
  assert_equal "${stderr##*$'\n'}" "$PATH_CHECKS; could not decide at path."
}

@test "a Bash call with no command, or one that is not a string, could not decide at command" {
  local input
  for input in '{}' '{"command": null}' '{"command": 5}' '{"command": ["tee", "src/a"]}' '"tee src/a"'; do
    run_bin -2 --separate-stderr hooks/scratch-only-edits <<<"$(jq -cn --arg cwd "$wt" --argjson input "$input" \
      '{cwd: $cwd, tool_name: "Bash", tool_input: $input}')"
    assert_equal "$stderr" "Blocked: scratch-only-edits could not read the Bash call's command (tool_input.command, a string); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."$'\n'"scratch-only-edits checks: arguments, input, command; could not decide at command."
  done
  # An empty command is a string, and writes nothing.
  passes ''
}

@test "its --help names its checks" {
  run_bin -0 hooks/scratch-only-edits --help
  assert_contains "$output" "Checks: arguments, input, path, command, triggers, grammar, targets, task-dirs"
}

@test "a command failing inside it is a refusal that names the hook and the exit code" {
  # The read of the call's working directory fails, after its input was read.
  fails_on_call jq .cwd
  edit -2 "$wt/.scratch/task/notes.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked by scratch-only-edits: it failed with exit 5 before it could decide, and a guard that cannot decide refuses; report it as BLOCKED and do not reach it another way."$'\n'"scratch-only-edits checks: arguments, input; could not decide at input."
  assert_equal "$(wc -l <"$STUB_CALLS/jq.failed")" 1
}

@test "a wrong argument on its command line refuses every call" {
  local arg
  for arg in --bogus '' /abs/answer.md .scratch/../answer.md ./.scratch/answer.md .scratch//answer.md \
    .scratch/answer.md/ .scratch/. '.scratch/a b.md' "$(printf '.scratch/a\nb')"; do
    run_bin -2 --separate-stderr hooks/scratch-only-edits "$arg" \
      <<<"$(jq -cn --arg cwd "$wt" '{cwd: $cwd, tool_name: "Write", tool_input: {file_path: ".scratch/answer.md"}}')"
    assert_equal "$stderr" "scratch-only-edits: usage: scratch-only-edits [<the one file a session may write, relative to the worktree>]   (the hook's input on stdin); a wrong argument refuses every call, so report it as BLOCKED and do not reach it another way."$'\n'"scratch-only-edits checks: arguments; could not decide at arguments."
  done
  run_bin -2 --separate-stderr hooks/scratch-only-edits .scratch/answer.md .scratch/other.md \
    <<<"$(jq -cn --arg cwd "$wt" '{cwd: $cwd, tool_name: "Write", tool_input: {file_path: ".scratch/answer.md"}}')"
  assert_contains "$stderr" "usage: scratch-only-edits ["
}

# one <status> <tool> <path> [cwd]: run the hook given the one file .scratch/answer.md on an edit
# tool's call.
one() {
  run_bin "$1" --separate-stderr hooks/scratch-only-edits .scratch/answer.md \
    <<<"$(jq -cn --arg tool "$2" --arg p "$3" --arg cwd "${4:-$wt}" '{hook_event_name: "PreToolUse", cwd: $cwd,
      tool_name: $tool, tool_input: (if $tool == "NotebookEdit" then {notebook_path: $p} else {file_path: $p, content: "x"} end)}')"
}

@test "given one file, an edit tool writes that file and nothing else, elsewhere under .scratch/ included" {
  local tool
  for tool in Write Edit MultiEdit NotebookEdit; do
    one -0 "$tool" "$wt/.scratch/answer.md"
    assert_equal "$output$stderr" ""
    one -0 "$tool" .scratch/answer.md
    one -0 "$tool" answer.md "$wt/.scratch"
    one -0 "$tool" "$wt/.scratch/task/../answer.md"
    one -2 "$tool" "$wt/.scratch/task/notes.md"
    assert_equal "$stderr" "Blocked by scratch-only-edits: this session may edit one file only, $wt/.scratch/answer.md (tried $wt/.scratch/task/notes.md); $STOP"$'\n'"$PATH_CHECKS; refused at path:one-file."
    one -2 "$tool" "$wt/.scratch/answer.md.bak"
    assert_contains "$stderr" "(tried $wt/.scratch/answer.md.bak)"
    one -2 "$tool" "$wt/.scratch/answer.md/x"
    one -2 "$tool" "$wt/src/main.sh"
    assert_contains "$stderr" "only, $wt/.scratch/answer.md (tried $wt/src/main.sh);"
    one -2 "$tool" "$HOME/elsewhere/answer.md"
  done
  # The root is the project directory when set, as without the argument.
  mkdir -p "$HOME/project/.scratch"
  CLAUDE_PROJECT_DIR=$HOME/project one -0 Write "$HOME/project/.scratch/answer.md"
  CLAUDE_PROJECT_DIR=$HOME/project one -2 Write "$wt/.scratch/answer.md"
  assert_contains "$stderr" "only, $HOME/project/.scratch/answer.md (tried"
}

@test "given one file, a symlink to it or from it is blocked" {
  # The file itself a link, to outside or inside .scratch/: the write would land elsewhere.
  ln -s "$HOME/elsewhere/target.md" "$wt/.scratch/answer.md"
  one -2 Write "$wt/.scratch/answer.md"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this session may edit one file only, $wt/.scratch/answer.md (tried $HOME/elsewhere/target.md); $STOP"$'\n'"$PATH_CHECKS; refused at path:one-file."
  rm "$wt/.scratch/answer.md"
  ln -s "$wt/.scratch/task/notes.md" "$wt/.scratch/answer.md"
  one -2 Write "$wt/.scratch/answer.md"
  rm "$wt/.scratch/answer.md"
  # A .scratch/ that is a link.
  mkdir -p "$HOME/wt2"
  ln -s "$wt/.scratch" "$HOME/wt2/.scratch"
  CLAUDE_PROJECT_DIR=$HOME/wt2 one -2 Write "$HOME/wt2/.scratch/answer.md"
  assert_equal "$stderr" "Blocked by scratch-only-edits: this session may edit one file only, $HOME/wt2/.scratch/answer.md (tried $wt/.scratch/answer.md); $STOP"$'\n'"$PATH_CHECKS; refused at path:one-file."
  # A path that links to the one file writes that file.
  ln -s "$wt/.scratch/answer.md" "$wt/.scratch/alias.md"
  one -0 Write "$wt/.scratch/alias.md"
}

@test "a shell append to the team home's records is blocked" {
  blocked 'echo x >> ~/agent-team-records/memory/p/MEMORY.md' "$HOME/agent-team-records/memory/p/MEMORY.md"
}

@test "a shell redirection or tee outside .scratch/ is blocked, naming its target" {
  blocked 'printf x > /home/me/repo/src/a.js' /home/me/repo/src/a.js
  blocked 'cmd 2> notes.txt' "$wt/notes.txt"
  blocked 'cmd | tee -a $HOME/x' "$HOME/x"
  blocked 'cmd &> out.log' "$wt/out.log"
  blocked 'cmd &>> out.log' "$wt/out.log"
  blocked 'cmd >| out.log' "$wt/out.log"
  blocked 'cmd >& out.log' "$wt/out.log"
  blocked 'cmd >out.log' "$wt/out.log"
  blocked 'cmd 1>>${HOME}/x' "$HOME/x"
  blocked 'cmd > "$HOME"/x' "$HOME/x"
  blocked 'cmd > .scratch/../src/x' "$wt/src/x"
  blocked 'cmd > x; echo ok' "$wt/x"
  blocked 'true && cmd > x' "$wt/x"
  blocked 'echo a>x' "$wt/x"
  blocked 'cmd > ../file' "$HOME/file"
  # A relative target is taken from the session's working directory.
  blocked 'cmd > x' "$wt/src/x" "$wt/src"
  # Quoted, a tilde is a file name.
  blocked 'cmd > "~/x"' "$wt/~/x"
}

@test "a blocked shell target is named as written, its symlinks kept, and a symlink out of .scratch/ is still blocked" {
  # On macOS /home resolves to /System/Volumes/Data/home, so a resolved name would not be the
  # one the agent wrote.
  ln -s "$HOME/elsewhere" "$HOME/linked"
  blocked 'cmd > ~/linked/x' "$HOME/linked/x"
  blocked 'cmd > ~/linked/../src/x' "$HOME/src/x"
  ln -s "$HOME/elsewhere" "$wt/.scratch/out"
  blocked 'cmd > .scratch/out/x' "$wt/.scratch/out/x"
  # A write onto a link is judged where the link points.
  ln -s "$HOME/elsewhere/target.md" "$wt/.scratch/file.md"
  blocked 'cmd > .scratch/file.md' "$wt/.scratch/file.md"
  blocked 'cmd | tee .scratch/file.md' "$wt/.scratch/file.md"
  # A link that loops lies under .scratch/ as written, since realpath -m keeps a loop, so a write
  # or a link through it passes as text and the kernel fails it with ELOOP; a .. past the loop is
  # resolved and judged.
  ln -s loop "$wt/.scratch/loop"
  blocked 'cmd > .scratch/loop/../../src/x' "$wt/src/x"
  linked 'ln -s ../../src .scratch/loop/x' "$wt/src"
  passes 'cmd > .scratch/loop/x'
  passes 'ln -s x .scratch/loop/y'
}

@test "a link made under .scratch/ to a path outside it is blocked, naming what it points to" {
  # Symbolic, its relative target from the directory the link is made in, the write through it in
  # the same command included.
  linked 'ln -s ../src .scratch/s && echo x > .scratch/s/main.sh' "$wt/src"
  linked 'ln -s ../src .scratch/s' "$wt/src"
  linked 'ln -sfn "$PWD/src" .scratch/s' "$wt/src"
  linked 'ln -s ~/elsewhere .scratch/e' "$HOME/elsewhere"
  linked 'ln --symbolic ../src .scratch/s' "$wt/src"
  linked 'ln --sym ../src .scratch/s' "$wt/src"
  linked 'ln -s ../src s' "$wt/src" "$wt/.scratch"
  # The last operand may be a directory, the link made in it, or the link itself: both are judged.
  linked 'ln -s ../../src .scratch/task' "$wt/src, $HOME/src"
  linked 'ln -sT ../src .scratch/s' "$wt/src"
  linked 'ln -s task/a task/b ../../src .scratch/task' "$wt/src"
  linked 'ln -s -t .scratch/task ../../src' "$wt/src"
  linked 'ln -st.scratch/task ../../src' "$wt/src"
  linked 'ln -s --target-directory=.scratch/task ../../src' "$wt/src"
  linked 'ln -s --target-directory .scratch/task ../../src' "$wt/src"
  # With -r, the target is taken from the directory the shell is in.
  linked 'ln -rs src .scratch/s' "$wt/src"
  linked 'ln --relative -s src .scratch/s' "$wt/src"
  # A hard link, by ln, link or cp, and a symbolic one by cp, from the directory the shell is in.
  linked 'ln src/main.sh .scratch/main.sh' "$wt/src/main.sh"
  linked 'ln -f src/main.sh .scratch/' "$wt/src/main.sh"
  linked 'link src/main.sh .scratch/main.sh' "$wt/src/main.sh"
  linked 'cp -l src/main.sh .scratch/' "$wt/src/main.sh"
  linked 'cp -al src .scratch/src' "$wt/src"
  linked 'cp --link src/main.sh .scratch/' "$wt/src/main.sh"
  linked 'cp --li src/main.sh .scratch/' "$wt/src/main.sh"
  linked 'cp -t .scratch -l src/main.sh' "$wt/src/main.sh"
  linked 'cp -s "$PWD/src/main.sh" .scratch/main.sh' "$wt/src/main.sh"
  linked 'cp --symbolic-link "$PWD/src/main.sh" .scratch/main.sh' "$wt/src/main.sh"
  linked 'cp -S .bak -l src/main.sh .scratch/' "$wt/src/main.sh"
  # Behind a wrapper, by a path, or spelled with quotes.
  linked 'command ln -s ../src .scratch/s' "$wt/src"
  linked 'env ln -s ../src .scratch/s' "$wt/src"
  linked '/usr/bin/ln -s ../src .scratch/s' "$wt/src"
  linked "l'n' -s ../src .scratch/s" "$wt/src"
  # A link outside .scratch/ is a write outside it.
  linked 'ln -s .scratch/task src/t' "$wt/src/t, $wt/src/t/.scratch/task, $wt/src/.scratch/task"
}

@test "a link inside .scratch/ to a path there, and a plain copy into it, pass" {
  mkdir -p "$tmp" "$job/tmp"
  passes 'ln -s task/review.md .scratch/review.md' \
    'ln -s ../task .scratch/task/up' \
    'ln -sfn "$PWD/.scratch/task" .scratch/t' \
    'ln .scratch/task/a .scratch/b' \
    'cd .scratch && ln -s task/a b' \
    'ln -s -t .scratch/task ../review.md' \
    'ln -rs .scratch/task/a .scratch/b' \
    'cp -l .scratch/task/a .scratch/b' \
    'ln -s "$TMPDIR/x" "$CLAUDE_JOB_DIR/tmp/y"' \
    'ln --help' \
    'cp src/main.sh .scratch/task/' \
    'cp -rp src .scratch/task/src' \
    'cp a -r .scratch/b' \
    'cp --preserve=mode src/main.sh .scratch/' \
    'grep -n println src/Main.java | head -5'
}

@test "a link command the hook cannot read is refused unread" {
  # GNU's ln and cp read a word written -... after an operand as an option, BSD's as an operand.
  unread 'ln src -s .scratch/s' 'the ln word -s'
  unread 'ln -s src -- .scratch/s' 'the ln word --'
  unread 'cp -l src -r .scratch/s' 'the cp word -r'
  unread 'ln -s ../src' 'an ln with one operand'
  # An operand that may be empty, which bash removes, or that may be an option.
  unread 'e=; ln -s ../src .scratch/s $e' 'the ln word $e'
  unread 'ln -s ../src .scratch/s "$e"' 'the ln word "$e"'
  unread 'e=-t; ln -s "$e" .scratch ../src' 'the ln word "$e"'
  unread 'ln -"t"x ../src' 'the ln word -"t"x'
  unread 'x=ln; $x -s ../src .scratch/s' 'the command word $x'
}

@test "every blocked target of one command is named" {
  blocked 'cmd > a 2> .scratch/ok | tee b c' "$wt/a, $wt/b, $wt/c"
}

@test "a shell write into .scratch/, a temporary directory or a device passes" {
  mkdir -p "$tmp" "$job/tmp"
  local commands=()
  mapfile -t commands <<'EOF'
tests/run > .scratch/task/run.log 2>&1
cmd > /dev/null
cmd 2>/dev/null
cmd &>/dev/null
cmd > /dev/stdout
cmd > /dev/stderr
cmd > /dev/fd/3
cmd 2>&1 | tee .scratch/task/out.txt
cmd | tee -a "$HOME/wt/.scratch/task/out.txt" >/dev/null
cmd > "$TMPDIR/x"
cmd > $TMPDIR/x
cmd > ${TMPDIR}/x
cmd > "${TMPDIR}"/x
cmd > "$CLAUDE_JOB_DIR/tmp/x"
cmd > $CLAUDE_JOB_DIR/tmp/x
cmd > ${CLAUDE_JOB_DIR}/tmp/x
cmd > ~/wt/.scratch/x
cmd > $HOME/wt/.scratch/x
cmd > "${HOME}/wt/.scratch/x"
cmd < src/input.txt
cmd > .scratch/task/a\ b.log
cmd > ".scratch/task/a b.log"
EOF
  passes "${commands[@]}"
  # The sandbox's /tmp, which stands for the machine's.
  passes "cmd > $TEAM_SYSTEM_ROOT/tmp/x" "cmd > $tmp/x" "cmd > $job/x"
  # From inside .scratch/, a relative target stays in it.
  shell -0 'cmd > notes.txt' "$wt/.scratch/task"
}

@test "the commands planners and reviewers write most often pass" {
  mkdir -p "$job/tmp"
  local commands=()
  # The shapes a replay of their sessions found most often, with fixture paths and names.
  mapfile -t -d '' commands < <(printf '%s\0' \
    'git fetch origin 2>&1 | tail -2; git log --oneline origin/dev..HEAD 2>/dev/null | head' \
    'cmd >/dev/null 2>&1; echo "exit $?"' \
    'tests/run > .scratch/task/run.log 2>&1; echo "exit $?"; tail -25 .scratch/task/run.log' \
    "cd $wt && tests/run > .scratch/task/run.log 2>&1" \
    'cmd 2>&1 | tee .scratch/task/out.txt | tail -5' \
    "cat > .scratch/task/review.md <<'EOF'"$'\n# Review\n\n1. **blocking** - `cmd > out` writes outside.\nEOF' \
    "cat >> .scratch/task/review.md <<'EOF'"$'\n## Re-review\n\nThe `while IFS= read -r f` loop leaks `f`.\nEOF' \
    "cd .scratch/task && cat > review.md <<'EOF'"$'\n# Review\nEOF' \
    "cd $wt/.scratch/task && cat > review.md <<'EOF'"$'\n# Review\nEOF' \
    "mkdir -p .scratch/task/tickets && cd .scratch/task/tickets && cat > 01-x.md <<'EOF'"$'\n# 01\nEOF' \
    '{ printf "\n"; sed "1s/^# /## /" .scratch/task/rereview.md; } >> .scratch/task/review.md' \
    'git show origin/dev:src/a.sh > $CLAUDE_JOB_DIR/tmp/a.sh; diff $CLAUDE_JOB_DIR/tmp/a.sh src/a.sh' \
    'T=$CLAUDE_JOB_DIR/tmp/probe; mkdir -p $T; cmd > $T/out.log 2>&1; tail $T/out.log' \
    'T="$CLAUDE_JOB_DIR/tmp"; for f in a b; do cmd "$f" > "$T/$f.log"; done' \
    'd=$(mktemp -d) && cmd > "$d/out" && cat "$d/out"' \
    'd=$(mktemp -d -p "$CLAUDE_JOB_DIR/tmp") && git archive HEAD | tar -x -C "$d" && cmd > $d/run.log 2>&1' \
    'cmd > "$TMPDIR/x"; cmd 2>/dev/null >> $TMPDIR/y' \
    'for f in src/a src/b; do echo "== $f"; cmd "$f" 2>&1 | tail -3; done > .scratch/task/all.log' \
    'diff <(git show origin/dev:src/a) <(cat src/a) > .scratch/task/a.diff' \
    'git commit -m "$(cat <<'"'EOF'"$'\nfix: read a > in a message\n\nThe body.\nEOF\n)"' \
    'gh pr create --title "x" --body "$(cat <<'"'EOF'"$'\n## Summary\n\n- a > b\nEOF\n)" 2>&1 | tail -1' \
    'eval "$(~/agent-team/bin/team-stack env)"; ./scripts/seed.sh 2>&1 | tail -5' \
    'eval "$(~/agent-team/bin/team-stack env)" && npx playwright test > .scratch/task/e2e.log 2>&1; echo EXIT=$?' \
    'while IFS= read -r line; do echo "$line"; done < src/list > .scratch/task/list' \
    'n=$(grep -c x src/a); [[ $n -gt 0 ]] && echo "$n" > .scratch/task/count')
  passes "${commands[@]}"
}

@test "a target with an empty value writes nothing" {
  passes "cmd > ''" 'cmd | tee "" .scratch/x'
}

@test "\$TMPDIR and \$CLAUDE_JOB_DIR are unknown when the hook's environment has none, and a mktemp there uses the machine's /tmp" {
  hook_tmpdir='' hook_job=''
  unknown 'cmd > $TMPDIR/x' "\$TMPDIR/x ($expansion)"
  unknown 'cmd > $CLAUDE_JOB_DIR/x' "\$CLAUDE_JOB_DIR/x ($expansion)"
  passes "cmd > $TEAM_SYSTEM_ROOT/tmp/x" 'd=$(mktemp -d) && cmd > $d/x'
}

@test "a target the hook cannot work out is refused, named as written with why" {
  unknown 'cmd > "$out"' "\"\$out\" ($expansion)"
  unknown 'cmd > $HOMEDIR/x' "\$HOMEDIR/x ($expansion)"
  unknown 'cmd | tee -- .scratch/$x/y "$z"' ".scratch/\$x/y ($expansion), \"\$z\" ($expansion)"
}

@test "a command with targets of both kinds gives the unknown-target message first, then the outside one" {
  shell -2 'cmd > "$out" 2> x'
  assert_equal "$stderr" "Blocked by scratch-only-edits: this hook cannot tell where these targets point: \"\$out\" ($expansion); the allowed way: spell each path out, or write files under $wt/.scratch with the Write tool. $GO_BY_IT
Blocked by scratch-only-edits: this role may write files only under $wt/.scratch (tried $wt/x); the allowed way: write there with the Write tool, not a shell redirection or tee. $GO_BY_IT
$SHELL_CHECKS, targets; refused at targets:unknown."
}

@test "a target the hook cannot work out after a cd says whether the cd may have failed or left any directory" {
  shell -2 'cd .scratch/task; cmd > a; cd "$x" && cmd > b; cd /etc && cmd > c'
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked by scratch-only-edits: this hook cannot tell where these targets point: a (a cd before it may have failed; join them with &&), b (a cd before it may have left any directory); the allowed way: spell each path out, or write files under $wt/.scratch with the Write tool. $GO_BY_IT
Blocked by scratch-only-edits: this role may write files only under $wt/.scratch (tried /etc/c); the allowed way: write there with the Write tool, not a shell redirection or tee. $GO_BY_IT
$SHELL_CHECKS, targets; refused at targets:unknown."
}

@test "a target through a variable says the variable is not followed there, or that a mktemp may leave it empty" {
  shell -2 'x=a; x=src; d=$(mktemp -d); cmd > $x/y 2> "$d/z" | tee -- "$out"'
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked by scratch-only-edits: this hook cannot tell where these targets point: \$x/y (\$x is not followed here), \"\$d/z\" (\$d may be empty when mktemp fails; join them with &&), \"\$out\" ($expansion); the allowed way: spell each path out, or write files under $wt/.scratch with the Write tool. $GO_BY_IT"$'\n'"$SHELL_CHECKS, targets; refused at targets:unknown."
}

@test "a refusal unread comes first, whatever else the command writes" {
  unread 'cmd > out; x=`y`' 'a backtick substitution'
  unread 'cmd > "$out"; select x in a; do :; done' 'a select command'
}

# Succeed when the children have used under <seconds> of CPU since <before>: cpu_under <before> <seconds>
cpu_under() {
  cpu_now
  awk -v before="$1" -v now="$CPU" -v max="$2" 'BEGIN { exit !(now - before < max) }' ||
    { echo "used $(awk -v before="$1" -v now="$CPU" 'BEGIN { print now - before }') CPU seconds, not under $2" >&2; return 1; }
}

# <text> once for each i from 1 to <n>, one per line, each @ in it replaced by i, untraced since
# it loops: numbered_lines <n> <text>
numbered_lines() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced numbered_lines "$@"; return; }
  local i
  for ((i = 1; i <= $1; i++)); do echo "${2//@/$i}"; done
}

@test "a long here-document is judged quickly" {
  local body before
  body=$(numbered_lines 3000 'line @ with a > and a | tee x')
  cpu_now
  before=$CPU
  passes "cat > .scratch/task/big.txt <<'EOF'
$body
EOF"
  cpu_under "$before" 5
  # Inside a substitution too, as a commit message is written.
  cpu_now
  before=$CPU
  passes "git commit -m \"\$(cat <<'EOF'
$body
EOF
)\" > .scratch/task/out"
  cpu_under "$before" 5
  # And with its delimiter unquoted, whose body's expansions are read.
  body=$(numbered_lines 1000 'line @ with ${HOME}, $(echo @) and a > and a | tee x')
  cpu_now
  before=$CPU
  passes "cat > .scratch/task/big.txt <<EOF
$body
EOF"
  cpu_under "$before" 5
}

@test "the planner's and reviewer's settings run the hook on Bash and the edit tools; the ops role's on the edit tools only" {
  local role
  for role in planner reviewer; do
    assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.hooks[].command | endswith("/scratch-only-edits")) | .matcher' \
      "$REPO_ROOT/settings/$role.json")" "Edit|Write|MultiEdit|NotebookEdit|Bash"
  done
  assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.hooks[].command | endswith("/scratch-only-edits")) | .matcher' \
    "$REPO_ROOT/settings/ops.json")" "Edit|Write|MultiEdit|NotebookEdit"
}
