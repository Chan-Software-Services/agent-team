#!/usr/bin/env bats
# hooks/command-guard's delete rows (bin/lib/delete_rules.py): a recursive delete (rm -r in every
# spelling, find -delete and find -exec rm) passes only when every path it deletes resolves
# strictly inside the worktree or the job's tmp, never one of them, the worktree's .scratch/task or
# a directory holding one, nor a repository's .git, wherever it runs (behind a wrapper, in a string
# a shell or eval runs, in a heredoc or here-string a shell reads, piped into a shell); a variable
# the command leaves empty, a find with no start path and a path the guard cannot read before it
# runs are refused; and git rm, a single file's rm, rmdir and text that only names a delete pass.

load helpers/common
load helpers/warm-rules

# Each test's worktree (CLAUDE_PROJECT_DIR, the input's cwd), its job tmp ($CLAUDE_JOB_DIR/tmp),
# a directory outside both, and a link in the worktree to that directory.
setup() {
  sandbox
  warm_rules
  WT=$BATS_TEST_TMPDIR/worktree JOB=$BATS_TEST_TMPDIR/job OUT=$BATS_TEST_TMPDIR/outside
  mkdir -p "$WT/src/sub" "$WT/build" "$WT/.scratch/task/work/old" "$JOB/tmp/check" "$OUT"
  ln -s "$OUT" "$WT/link"
  export CLAUDE_PROJECT_DIR=$WT CLAUDE_JOB_DIR=$JOB
  CWD=$WT
  TMP=$(cd -P /tmp && pwd)
}

teardown() {
  warm_rules_end
}

OUTSIDE="which is outside your worktree and your job's tmp"
KEPT="which is your worktree, its .scratch/task or your job's tmp, or holds one"
UNREAD="a path the guard cannot read before it runs (a variable or substitution this command does not set, a ~user, a brace range, or a relative path after a cd it cannot follow)"
FIND="a recursive delete (find -delete or find -exec rm) under"
# shellcheck disable=SC2016 # the allowed ways name $CLAUDE_JOB_DIR as the worker writes it
DELETE_WAY='delete only inside your worktree (never it or its .scratch/task, which team-close archives) or inside $CLAUDE_JOB_DIR/tmp, by a path spelled out in the command; make scratch with mktemp -d "$CLAUDE_JOB_DIR/tmp/<name>.XXXXXX"'
# shellcheck disable=SC2016
EMPTY="which the command leaves empty, so the delete reaches another path or none"
NO_START="a recursive delete (find -delete or find -exec rm) with no start path, which find takes as the directory it runs in"
GIT="which is a repository's .git"
EMPTY_WAY='name each path to delete, spelled out or in a variable the same command sets to it, and give find its start path (find build -delete)'
# shellcheck disable=SC2016
GIT_WAY='leave a repository'"'"'s .git in place; to drop a scratch repository, delete its whole directory inside your worktree or $CLAUDE_JOB_DIR/tmp'
# shellcheck disable=SC2016
CD_WAY="write the delete's path absolute, or run the delete in a call of its own with no cd before it; $DELETE_WAY"
# shellcheck disable=SC2016
UNREAD_WAY='spell the path out, or set the variable in the same command (T=$(mktemp -d "$CLAUDE_JOB_DIR/tmp/<name>.XXXXXX")), inside your worktree or your job'"'"'s tmp'

# The hook on a Bash call of <command> run in CWD, as Claude Code sends it: guard <status> <command>
guard() {
  run_bin "$1" --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$2" --arg d "$CWD" \
    '{hook_event_name: "PreToolUse", cwd: $d, tool_name: "Bash", tool_input: {command: $c}}')"
}

# The hook refuses each <command> with <reason> and <allowed> way, as a gate agent sees it (no
# AGENT_TEAM_ROLE): refuses <reason> <allowed> <command>...
refuses() {
  local reason=$1 allowed=$2 command
  shift 2
  for command; do
    guard -2 "$command"
    [[ ${stderr%%$'\n'*} == "Blocked by command-guard: $reason; the allowed way: $allowed. A guardrail: do not reach it another way." ]] ||
      { printf 'not refused with: %s\ncommand: %s\nstderr: %s\n' "$reason" "$command" "$stderr" >&2; return 1; }
  done
}

# Neither the hook nor the worker deny list refuses each <command>: passes <command>...
passes() {
  local command
  for command; do
    guard -0 "$command"
    [[ -z $stderr ]] || { printf 'stderr for %s: %s\n' "$command" "$stderr" >&2; return 1; }
    if denied_in "$REPO_ROOT/settings/worker.json" "$command"; then echo "settings/worker.json denies: $command" >&2; return 1; fi
  done
}

# Each form of a simple <command> (holding no single quote) the hook must read alike: itself, in a
# shell's -c string, eval's string, a heredoc and a here-string a shell reads, piped into a shell,
# and behind sudo, env, nohup and timeout, one per line of FORMS: wrapped <command>
wrapped() {
  FORMS=("$1" "bash -c '$1'" "eval '$1'" $'bash <<\'EOF\'\n'"$1"$'\nEOF' "bash <<< '$1'" "echo '$1' | bash"
    "sudo $1" "env A=1 $1" "nohup $1" "timeout 5 $1")
}

# The hook refuses <command> in each of its wrapped forms: refuses_wrapped <reason> <allowed>
# <command>
refuses_wrapped() {
  wrapped "$3"
  refuses "$1" "$2" "${FORMS[@]}"
}

@test "a recursive delete inside the worktree or the job's tmp passes, in every wrapped form" {
  local command
  for command in "rm -rf build" "rm -r src/sub" "rm -rf .scratch/task/work/old" "rm -rf $WT/build/x" \
    'rm -rf "$CLAUDE_JOB_DIR/tmp/check"' "rm -rf $JOB/tmp/check" 'rm -rf "$PWD/build"' "rm -rf build/*" \
    "rm -rf build/{a,b}" "rm -rf src/{sub,x/{y,z}}" "rm -rf ./build" "rm -rf src/../build" \
    "find build -name x -delete" "find build -exec rm -rf {} +"; do
    wrapped "$command"
    # The worker settings deny sudo, so its form is the hook's alone, refused or not.
    unset 'FORMS[6]'
    passes "${FORMS[@]}"
    guard -0 "sudo $command"
  done
  passes "cd src && rm -rf sub" "pushd src && rm -rf sub" "rm -fr build" "rm -Rf build" \
    "rm --recursive --force build" "rm -rf -- build" "rm build -rf" "/bin/rm -rf build" '"rm" -rf build' \
    "xargs -r echo < list; rm -rf build" "rm -rf" "find src -depth -okdir rm -rf {} \\;" \
    "find -L build -delete" "rm -rf \"\"" "rm -rf \"\$CLAUDE_JOB_DIR/tmp/a b\""
}

@test "a variable the command sets passes when every value it is given passes" {
  # shellcheck disable=SC2016
  passes 'T=$(mktemp -d "$CLAUDE_JOB_DIR/tmp/x.XXXXXX"); ls "$T"; rm -rf "$T"' \
    'T=$(mktemp -d "$CLAUDE_JOB_DIR/tmp/x.XXXXXX") && trap '"'"'rm -rf "$T"'"'"' EXIT && ls "$T"' \
    'T=`mktemp -d -p "$CLAUDE_JOB_DIR/tmp" x.XXXXXX`; rm -rf "${T}"' \
    'T="$(mktemp -d --tmpdir="$CLAUDE_JOB_DIR/tmp")"; rm -rf "$T"' \
    'T=$(mktemp -d build/x.XXXXXX); rm -rf "$T"' \
    'D=build; rm -rf "$D"' 'D="$CLAUDE_JOB_DIR/tmp/check"; rm -rf "$D/x"' 'D=build/x; rm -rf $D' \
    'export D=build; rm -rf "$D"' 'D=build; E="$D/x"; rm -rf "$E"' 'D=build; [ -d "$D" ] && rm -rf "$D"' \
    'D=build; rm -rf "${D}" && D=src/sub && rm -rf "$D"' \
    "bash -c 'D=build; rm -rf \"\$D\"'" $'D=build && \\\n  rm -rf "$D"' \
    $'D="$CLAUDE_JOB_DIR/tmp/check" && \\\n  rm -rf "$D/x"' $'cd build && \\\n  rm -rf ../src/sub'
}

# An assignment holds at the delete only where Bash surely still holds it there: one at the top
# level of the delete's text, in no pipeline of more than one command and not in the background,
# that begins its and-or list, or that stands in the delete's own list joined to it by && alone;
# trap's action reads those before the trap, and a shell's string its own, but for a script the
# shell around expands first (an unquoted heredoc, a here-string or piped text holding a $ outside
# single quotes). Anywhere else the variable is unread.
@test "a variable is read as set only where its assignment surely holds at the delete" {
  # shellcheck disable=SC2016 # the call's own variables
  refuses "a recursive delete of \$W/fix, $UNREAD" "$UNREAD_WAY" "(W=$WT/a); rm -rf \$W/fix" \
    "W=$WT/a | cat; rm -rf \$W/fix" "cat f | W=$WT/a; rm -rf \$W/fix" "true || W=$WT/a; rm -rf \$W/fix" \
    "false && W=$WT/a; rm -rf \$W/fix" "true || W=$WT/a && rm -rf \$W/fix" "W=$WT/a & rm -rf \$W/fix" \
    $'false &&\n'"W=$WT/a; rm -rf \$W/fix" "if false; then W=$WT/a; fi; rm -rf \$W/fix" \
    "f() { W=$WT/a; }; rm -rf \$W/fix" "export() { W=$WT/a; }; rm -rf \$W/fix" \
    "{ coproc W=$WT/a; }; rm -rf \$W/fix" "echo \$(W=$WT/a); rm -rf \$W/fix" \
    "bash -c 'W=$WT/a'; rm -rf \$W/fix" "W=$WT/a; bash -c 'rm -rf \$W/fix'" "rm -rf \$W/fix; W=$WT/a" \
    "W=$WT/a && true & rm -rf \$W/fix" "W=$WT/a || true & rm -rf \$W/fix" \
    "export -q W=$WT/a; rm -rf \$W/fix" "declare -Z W=$WT/a; rm -rf \$W/fix" "declare -u W=$WT/a; rm -rf \$W/fix" \
    $'bash <<EOF\n'"W=$WT/a"$'\nrm -rf $W/fix\nEOF' "bash <<< \"W=$WT/a; rm -rf \$W/fix\"" \
    "echo \"W=$WT/a; rm -rf \$W/fix\" | bash" "bash -c \"W=$WT/a; rm -rf \$W/fix\"" \
    "eval \"W=$WT/a; rm -rf \$W/fix\"" "trap \"W=$WT/a; rm -rf \$W/fix\" EXIT" \
    "bash -c \"bash -c 'W=$WT/a; rm -rf \$W/fix'\"" "bash -c 'W=$WT/a; rm -rf '\"\$W/fix\"" \
    "bash <<< ''\"W=$WT/a; rm -rf \$W/fix\"" "echo 'x'; eval \"W=$WT/a; rm -rf \$W/fix\"" \
    "W=$WT/a; echo \$W; \"bash\" -c 'rm -rf \$W/fix'" "W=$WT/a; echo \$W; flock --command 'rm -rf \$W/fix' $WT/l" \
    "W=$WT/a; \"bash\" -c \"rm -rf \\\$W/fix; echo \$HOME\""
  # An assignment that may not hold leaves the variable unread in a value, a cd target and find's
  # start path too.
  refuses "a recursive delete of \$E, $UNREAD" "$UNREAD_WAY" "(W=$WT/a); E=\$W/fix; rm -rf \$E"
  refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" "(W=$WT/src); cd \$W; rm -rf x"
  refuses "$FIND \$W/fix, $UNREAD" "$UNREAD_WAY" "(W=$WT/a); find \$W/fix -delete"
  passes "W=$WT/a; rm -rf \$W/fix" "W=$WT/a && rm -rf \$W/fix" "true && W=$WT/a && rm -rf \$W/fix" \
    "W=$WT/a; (rm -rf \$W/fix)" "W=$WT/a; true || rm -rf \$W/fix" "W=$WT/a; if true; then rm -rf \$W/fix; fi" \
    "W=$WT/a; trap 'rm -rf \$W/fix' EXIT" "bash -c 'W=$WT/a && rm -rf \$W/fix'" "W=$WT/a; E=\$W/fix; rm -rf \$E" \
    "W=$WT/src; cd \$W && rm -rf x" "W=$WT/a; find \$W/fix -delete" $'W='"$WT/a"$'\nrm -rf $W/fix' \
    "W=$WT/a; true & rm -rf \$W/fix" "W=$WT/a && rm -rf \$W/fix &" "declare -gx W=$WT/a; rm -rf \$W/fix" \
    "export A=1 W=$WT/a; rm -rf \$W/fix" $'bash <<\'EOF\'\n'"W=$WT/a"$'\nrm -rf $W/fix\nEOF' \
    "bash <<< 'W=$WT/a; rm -rf \$W/fix'" "echo 'W=$WT/a; rm -rf \$W/fix' | bash" \
    "bash -c \"W=$WT/a; rm -rf \\\$W/fix\"" "eval \"W=$WT/a; rm -rf \\\$W/fix\"" \
    "trap \"W=$WT/a; rm -rf \\\$W/fix\" EXIT" "W=$WT/a; trap \"rm -rf \$W/fix\" EXIT"
  # Bash keeps its own value of a dynamic variable, whatever the command assigns it.
  refuses "a recursive delete of \$FUNCNAME/fix, $UNREAD" "$UNREAD_WAY" "FUNCNAME=$WT/a; rm -rf \$FUNCNAME/fix"
  refuses "a recursive delete of \$DIRSTACK, $UNREAD" "$UNREAD_WAY" "DIRSTACK=$WT/a; rm -rf \$DIRSTACK"
  # A read-only one keeps its value through a declarer, which fails and lets the shell go on.
  refuses "a recursive delete of \$UID/fix, $UNREAD" "$UNREAD_WAY" "export UID=$WT/a; rm -rf \$UID/fix"
  refuses "a recursive delete of \$PPID/fix, $UNREAD" "$UNREAD_WAY" "declare PPID=$WT/a; rm -rf \$PPID/fix"
}

# Bash runs local only in a function: at the call's top level, or in eval's string there, it
# assigns nothing, so the variable it names is unread.
@test "local outside a function assigns nothing, so its variable is unread" {
  # shellcheck disable=SC2016 # the call's own variables
  refuses "a recursive delete of \$D, $UNREAD" "$UNREAD_WAY" 'local D=build/x; rm -rf $D'
  refuses "a recursive delete of \$W/fix, $UNREAD" "$UNREAD_WAY" "local W=$WT/a; rm -rf \$W/fix" \
    "eval 'local W=$WT/a; rm -rf \$W/fix'"
}

# A word Bash decodes from $'...' is unread, however often the same call deletes the path it
# decodes to by its plain spelling.
@test "an operand decoded from ANSI-C quoting is unread beside the same path spelled plainly" {
  refuses "a recursive delete of \\x79, $UNREAD" "$UNREAD_WAY" "cd $WT; rm -rf \$'\\x79'" \
    "cd $WT; rm -rf y; rm -rf \$'\\x79'" "rm -rf y; rm -rf \$'\\x79'"
}

@test "a recursive delete outside the worktree and the job's tmp is refused, naming the path" {
  refuses_wrapped "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" "rm -rf /tmp/x"
  refuses_wrapped "a recursive delete of $HOME/x, $OUTSIDE" "$DELETE_WAY" 'rm -rf "$HOME/x"'
  refuses_wrapped "a recursive delete of $HOME/x, $OUTSIDE" "$DELETE_WAY" "rm -rf ~/x"
  refuses_wrapped "a recursive delete of $TEAM_HOME/tasks, $OUTSIDE" "$DELETE_WAY" "rm -rf $TEAM_HOME/tasks"
  refuses_wrapped "a recursive delete of $BATS_TEST_TMPDIR/x, $OUTSIDE" "$DELETE_WAY" "rm -rf ../x"
  refuses "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" "rm --recursive /tmp/x" "rm --rec -f /tmp/x" \
    "rm -Rf /tmp/x" "rm -r -f -- /tmp/x" "/usr/bin/rm -rf /tmp/x" "'rm' -rf /tmp/x" "rm -rf build /tmp/x" \
    "rm -rf /tmp/x \"\$T\"" "xargs -r echo; rm -rf /tmp/x" "sudo -u root rm -rf /tmp/x" "nice -n 5 rm -rf /tmp/x" \
    "rm -rf {build,/tmp/x}" "rm -rf /tmp/x/../x" "command rm -rf /tmp/x" "D=/tmp/x; rm -rf \"\$D\"" \
    "D=build; D=/tmp/x; rm -rf \"\$D\"" $'true && \\\n  rm -rf /tmp/x' $'D=build; true && \\\n  D=/tmp; rm -rf "$D/x"'
  refuses "a recursive delete of $TMP/*, $OUTSIDE" "$DELETE_WAY" "rm -rf /tmp/*"
  refuses "a recursive delete of $TMP/[ab]*, $OUTSIDE" "$DELETE_WAY" "rm -rf /tmp/[ab]*"
  refuses "a recursive delete of /, $OUTSIDE" "$DELETE_WAY" "rm -rf /" "rm -rf --no-preserve-root /"
}

@test "a link out of the worktree is followed before the check" {
  refuses_wrapped "a recursive delete of $OUT, $OUTSIDE" "$DELETE_WAY" "rm -rf link"
  refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "rm -rf link/x" "rm -rf $WT/link/x"
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd link leaves the call" \
    "$CD_WAY" "cd link && rm -rf x"
  refuses "a recursive delete of $BATS_TEST_TMPDIR/x, $OUTSIDE" "$DELETE_WAY" "rm -rf link/../x"
  refuses "a recursive delete of $OUT/*, $OUTSIDE" "$DELETE_WAY" "rm -rf link/*"
}

@test "a relative delete is checked against every directory the command may be in" {
  local up=$BATS_TEST_TMPDIR
  refuses "a recursive delete of $up/x, $OUTSIDE: x is relative, read from $up, where cd .. may leave the call" \
    "$CD_WAY" "(cd ..); rm -rf x"
  refuses "a recursive delete of $up/x, $OUTSIDE: x is relative, read from $up, where cd .. leaves the call" \
    "$CD_WAY" "cd .. && rm -rf x"
  refuses "a recursive delete of $up/x, $OUTSIDE: x is relative, read from $up, where cd src/../.. leaves the call" \
    "$CD_WAY" "cd src/../.. && rm -rf x"
  # The cwd's own reading is outside first, so no cd is named.
  refuses "a recursive delete of $(dirname "$up")/x, $OUTSIDE" "$DELETE_WAY" "(cd src); rm -rf ../../x"
  refuses "a recursive delete of $TMP/x, $OUTSIDE: x is relative, read from $TMP, where cd /tmp may leave the call" \
    "$CD_WAY" "(cd /tmp); rm -rf x"
  refuses "a recursive delete of $TMP/x, $OUTSIDE: x is relative, read from $TMP, where cd tmp leaves the call" \
    "$CD_WAY" "cd /tmp; cd ..; cd tmp; rm -rf x"
  refuses "a recursive delete of $TMP/x, $OUTSIDE: x is relative, read from $TMP, where cd /tmp leaves the call" \
    "$CD_WAY" "true && cd /tmp && rm -rf x" $'true && \\\n  cd /tmp && rm -rf x'
  # A cd with no operand beginning its list is never taken as run, so the call may still be in the
  # cwd.
  refuses "a recursive delete of $HOME/x, $OUTSIDE: x is relative, read from $HOME, where cd may leave the call" \
    "$CD_WAY" "cd; rm -rf x"
  refuses "a recursive delete of $HOME/x, $OUTSIDE: x is relative, read from $HOME, where cd -- leaves the call" \
    "$CD_WAY" "cd -- && rm -rf x"
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd $OUT may leave the call" \
    "$CD_WAY" "bash -c 'cd $OUT' && rm -rf x"
}

# The report's section A: a relative delete in the worktree with a cd elsewhere in the call, which
# the guard read against every cd target whatever their order.
@test "in a plain sequence a relative delete is read against the cds before it alone" {
  local up=$BATS_TEST_TMPDIR
  # The delete stands before the closing cd .. (a cleanup after a Playwright run).
  passes "cd $WT/src && rm -rf sub && cd .." "cd src && rm -rf sub && cd .." "rm -rf build; cd .." \
    $'cd src\nrm -rf sub\ncd ..'
  # A cd to a directory that is there, beginning its list, is taken as run: the cd .. ends in the
  # worktree.
  passes "cd $WT/src; ls; cd ..; rm -rf build" "cd src || exit 1; cd ..; rm -rf build" "cd src && ls; cd ..; rm -rf build"
  CWD=$up passes "cd worktree && rm -rf build && cd .." "cd worktree; rm -rf build" "cd worktree || exit 1; rm -rf build"
  # A cd that may not run (after && or || in its list), may fail (no such directory now), runs
  # after a delete or a move that may take its directory, or whose failure runs the delete (||),
  # adds its directory to those the call may be in.
  CWD=$up refuses "a recursive delete of $up/x, $OUTSIDE" "$DELETE_WAY" "true && cd worktree; rm -rf x" \
    "cd worktree/none; rm -rf x" "rm -rf worktree/build; cd worktree; rm -rf x" "mv worktree/build b; cd worktree; rm -rf x" \
    "cd worktree || rm -rf x"
  refuses "a recursive delete of $up/x, $OUTSIDE: x is relative, read from $up, where cd .. leaves the call" \
    "$CD_WAY" "true && cd src; cd ..; rm -rf x"
  # A cd after || is skipped when what stands before it succeeds, && after it or not: (a || cd) &&
  # rm.
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd $OUT may leave the call" \
    "$CD_WAY" "cd $OUT; true || cd $JOB/tmp && rm -rf x" "cd $OUT; true && false || cd $JOB/tmp && rm -rf x"
  passes "cd $OUT; true || true && cd $JOB/tmp && rm -rf x"
  # A cd beginning its list fails on a directory that is there with a second operand or an option it
  # does not take, and pushd -n moves nothing: each adds its directory, and the option and pushd -n
  # forms with && after them too, where a second operand's failure runs no delete.
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd $OUT may leave the call" \
    "$CD_WAY" "cd $OUT; cd $JOB/tmp extra; rm -rf x" "cd $OUT; cd -Z $JOB/tmp; rm -rf x" \
    "cd $OUT; cd -@ $JOB/tmp; rm -rf x" "cd $OUT; pushd -n $JOB/tmp && rm -rf x" "cd $OUT; pushd -n $JOB/tmp; rm -rf x"
  passes "cd $OUT; cd -LPe -- $JOB/tmp; rm -rf x" "cd $OUT; pushd -- $JOB/tmp; rm -rf x" "cd $OUT; cd $JOB/tmp extra && rm -rf x"
  # A cd behind an external wrapper, or by a path, runs a cd program in a child and never moves
  # the shell, and command -v only prints, so each adds its directory; a bare command or builtin
  # runs the builtin in the shell. time is the keyword only unquoted at a pipeline's start, else the
  # time program, so a timed cd adds its directory too.
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd $OUT may leave the call" \
    "$CD_WAY" "cd $OUT; env cd $JOB/tmp; rm -rf x" "cd $OUT; nice cd $JOB/tmp; rm -rf x" \
    "cd $OUT; /usr/bin/cd $JOB/tmp; rm -rf x" "cd $OUT; env cd $JOB/tmp && rm -rf x" \
    "cd $OUT; timeout 5 cd $JOB/tmp && rm -rf x" "cd $OUT; nohup pushd $JOB/tmp && rm -rf x" \
    "cd $OUT; command -v cd $JOB/tmp && rm -rf x" "cd $OUT; X=1 time cd $JOB/tmp; rm -rf x" \
    "cd $OUT; \"time\" cd $JOB/tmp; rm -rf x" "cd $OUT; command time cd $JOB/tmp; rm -rf x" \
    "cd $OUT; time cd $JOB/tmp; rm -rf x"
  passes "cd $OUT; command cd $JOB/tmp; rm -rf x" "cd $OUT; builtin cd $JOB/tmp && rm -rf x"
  # A relative cd after a link is read from the link's path too, as Bash's logical PWD holds it.
  mkdir "$JOB/tmp/d"
  ln -s "$JOB/tmp/d" "$OUT/link"
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd .. leaves the call" \
    "$CD_WAY" "cd $OUT/link && cd .. && rm -rf x" "cd $OUT/link; cd ..; rm -rf x"
  passes "cd $OUT/link && rm -rf x" "cd -P $OUT/link && rm -rf x"
  # A call that is no plain sequence keeps every cd target anywhere in it.
  refuses "a recursive delete of $up/sub, $OUTSIDE: sub is relative, read from $up, where cd .. may leave the call" \
    "$CD_WAY" "{ cd src && rm -rf sub; }; cd .." "cd src && rm -rf sub & cd .." \
    "for d in x; do cd src && rm -rf sub; done; cd .." "f() { cd ..; }; cd src && rm -rf sub" \
    "cd src && rm -rf sub; echo \$(cd ..)" "! cd src && rm -rf sub; cd .."
  # A pipeline of simple commands keeps the sequence plain, each command in its place, so a cd
  # after the delete is never read for it.
  passes "cd src && rm -rf sub; cd .. | cat" "ls | cat; cd src && rm -rf sub; cd .."
  # A cd in a pipeline of more than one command runs in a subshell (the last one, under lastpipe,
  # maybe in the shell), so it adds its directory and is never where the call surely is.
  refuses "a recursive delete of $OUT/x, $OUTSIDE: x is relative, read from $OUT, where cd $OUT may leave the call" \
    "$CD_WAY" "cd $OUT; true | cd $JOB/tmp && rm -rf x" "cd $OUT; cd $JOB/tmp | cat; rm -rf x" \
    "cd $OUT; cd $JOB/tmp |& cat && rm -rf x"
  CWD=$OUT refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "cd $JOB/tmp | true; rm -rf x" \
    "true | cd $JOB/tmp; rm -rf x"
  # An absolute path passes with any cd beside it.
  passes "cd ..; rm -rf $WT/build; cd /tmp"
}

# A chained build call: a cd into the worktree, a variable set from $PWD, a delete under it, a
# mkdir, a tar pipe, and a cd into the deleted path by that variable, which the guard once read in
# a loop.
@test "a variable set from \$PWD holds the directories where it is set, and a cd to it is followed" {
  # shellcheck disable=SC2016 # the call's own variables
  local bundle='W=$PWD/.scratch/task/work/copy; rm -rf $W/app; mkdir -p $W/app; tar -cf - app | tar -x -C $W/app; cd $W/app && make'
  passes "cd $WT; $bundle" "$bundle"
  refuses "a recursive delete of $OUT/.scratch/task/work/copy/app, $OUTSIDE" "$DELETE_WAY" "cd $OUT; $bundle"
  # $PWD in a value is where the call is when the variable is set, and in an operand where the
  # delete runs.
  passes "W=\$PWD/build; cd $OUT && rm -rf \$W" "cd $OUT; cd $WT && W=\$PWD/build && rm -rf \$W" \
    "cd $OUT; cd $WT && rm -rf \"\$PWD/build\""
  refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "cd $OUT; W=\$PWD/x; cd $WT && rm -rf \$W" \
    "cd $WT; cd $OUT && rm -rf \"\$PWD/x\"" "cd $OUT; W=\$PWD/x; cd $WT; rm -rf \$W"
  refuses "a recursive delete of $OUT/tmp.XXXXXXXXXX, $OUTSIDE" "$DELETE_WAY" \
    "cd $OUT; T=\$(mktemp -d -p \"\$PWD\"); cd $WT && rm -rf \$T"
  # A cd whose target reads $PWD, directly or by a variable set from it where that cd's own
  # directories are still being read, is one the guard cannot follow.
  refuses "a recursive delete of y, $UNREAD" "$UNREAD_WAY" 'cd "${PWD}"; rm -rf y' 'cd $PWD/src; rm -rf y' \
    'cd "${PWD}/src" | cat; rm -rf y'
  refuses "a recursive delete of \$W/x, $UNREAD" "$UNREAD_WAY" 'W=$PWD; cd $W/src; W=$PWD/sub; rm -rf $W/x' \
    '{ W=$PWD/src; cd $W; }; rm -rf $W/x'
  passes 'W=$PWD/src; cd $W | cat; rm -rf $W/x' 'W=$PWD/src; cd $W && rm -rf $W/x'
  # A long chain of cds, each to a path set from $PWD after the one before, nests the guard's
  # readings no deeper, and reads each cd once.
  local chain='W0=$PWD' k
  for ((k = 1; k <= 200; k++)); do chain+=" && cd \$W$((k - 1))/src && W$k=\$PWD"; done
  passes "$chain && rm -rf \$W200/x"
  refuses "a recursive delete of $OUT/$(printf 'src/%.0s' {1..200})x, $OUTSIDE" "$DELETE_WAY" "cd $OUT && $chain && rm -rf \$W200/x"
}

@test "the worktree, its .scratch/task, the job's tmp and a directory holding one are refused" {
  refuses_wrapped "a recursive delete of $WT, $KEPT" "$DELETE_WAY" "rm -rf $WT"
  refuses_wrapped "a recursive delete of $WT, $KEPT" "$DELETE_WAY" "rm -rf ."
  refuses_wrapped "a recursive delete of $WT/.scratch/task, $KEPT" "$DELETE_WAY" "rm -rf .scratch/task"
  refuses_wrapped "a recursive delete of $JOB/tmp, $KEPT" "$DELETE_WAY" 'rm -rf "$CLAUDE_JOB_DIR/tmp"'
  refuses "a recursive delete of $WT, $KEPT" "$DELETE_WAY" "rm -rf ./" "rm -rf src/.." 'rm -rf "$PWD"'
  refuses "a recursive delete of $WT/.scratch, $KEPT" "$DELETE_WAY" "rm -rf .scratch" "rm -rf .scratch/task/.."
  refuses "a recursive delete of $WT/.scratch/task, $KEPT" "$DELETE_WAY" "rm -rf .scratch/task/" \
    "rm -rf $WT/.scratch/task"
  refuses "a recursive delete of $JOB/tmp, $KEPT" "$DELETE_WAY" "rm -rf $JOB/tmp" "rm -rf \"\$CLAUDE_JOB_DIR/tmp/\""
}

@test "a glob passes only under a directory that passes, holding no kept path, never starting with a dot" {
  refuses_wrapped "a recursive delete of $WT/*, $KEPT" "$DELETE_WAY" "rm -rf ./*"
  refuses "a recursive delete of $WT/*, $KEPT" "$DELETE_WAY" "rm -rf *" "rm -rf $WT/*"
  # The glob matches link, whose build is outside, and the outside row comes first.
  refuses "a recursive delete of $OUT/build, $OUTSIDE" "$DELETE_WAY" "rm -rf */build"
  rm "$WT/link"
  refuses "a recursive delete of $WT/*/build, $KEPT" "$DELETE_WAY" "rm -rf */build"
  refuses "a recursive delete of $WT/.scratch/*, $KEPT" "$DELETE_WAY" "rm -rf .scratch/*"
  refuses "a recursive delete of $WT/.*, $KEPT" "$DELETE_WAY" "rm -rf .*"
  refuses "a recursive delete of $WT/build/.*, $KEPT" "$DELETE_WAY" "rm -rf build/.*"
  refuses "a recursive delete of $WT/.s*, $KEPT" "$DELETE_WAY" "rm -rf .s*"
  refuses "a recursive delete of $JOB/tmp/*, $KEPT" "$DELETE_WAY" 'rm -rf "$CLAUDE_JOB_DIR"/tmp/*'
  passes "rm -rf build/*" "rm -rf src/*/x" "rm -rf build/x?" "rm -rf build/[ab]" "rm -rf .scratch/task/work/*"
}

@test "a path the guard cannot read before it runs is refused, naming the word" {
  refuses_wrapped "a recursive delete of \$T, $UNREAD" "$UNREAD_WAY" 'rm -rf "$T"'
  refuses "a recursive delete of \$T, $UNREAD" "$UNREAD_WAY" 'rm -rf $T' 'rm -rf "$T"; T=build' \
    'T=build; read T; rm -rf "$T"' 'T=build; T+=x; rm -rf "$T"' 'for T in a b; do rm -rf "$T"; done' \
    'T=build; printf -v T /tmp; rm -rf "$T"' 'T=build; unset T; rm -rf "$T"' 'T=(/tmp); rm -rf $T' \
    'declare -n T=X; rm -rf "$T"' 'T=$(cat list); rm -rf "$T"' 'T=$(mktemp -d; echo /tmp); rm -rf "$T"' \
    'T="a b"; rm -rf $T' 'T=build rm -rf "$T"' 'env T=build rm -rf "$T"'
  refuses "a recursive delete of \${T}, $UNREAD" "$UNREAD_WAY" 'rm -rf "${T}"'
  refuses "a recursive delete of \${T:-build}, $UNREAD" "$UNREAD_WAY" 'rm -rf "${T:-build}"'
  refuses "a recursive delete of \$TMPDIR, $UNREAD" "$UNREAD_WAY" "TMPDIR=$WT/x rm -rf \"\$TMPDIR\""
  refuses "a recursive delete of \$1, $UNREAD" "$UNREAD_WAY" "bash -c 'rm -rf \"\$1\"' _ /tmp"
  refuses "a recursive delete of \$(pwd)/x, $UNREAD" "$UNREAD_WAY" 'rm -rf "$(pwd)/x"'
  refuses "a recursive delete of \`pwd\`/x, $UNREAD" "$UNREAD_WAY" 'rm -rf `pwd`/x'
  refuses "a recursive delete of <(ls), $UNREAD" "$UNREAD_WAY" 'rm -rf <(ls)'
  refuses "a recursive delete of ~other/x, $UNREAD" "$UNREAD_WAY" "rm -rf ~other/x"
  refuses "a recursive delete of ~+/x, $UNREAD" "$UNREAD_WAY" "rm -rf ~+/x"
  refuses "a recursive delete of build/{1..3}, $UNREAD" "$UNREAD_WAY" "rm -rf build/{1..3}"
  refuses "a recursive delete of \\x2ftmp, $UNREAD" "$UNREAD_WAY" "rm -rf \$'\\x2ftmp'"
  refuses "a recursive delete of ~/x, $UNREAD" "$UNREAD_WAY" "HOME=$WT; rm -rf ~/x"
  refuses "a recursive delete of \$HOME/x, $UNREAD" "$UNREAD_WAY" "HOME=$WT rm -rf \"\$HOME/x\""
  refuses "a recursive delete of \$CLAUDE_JOB_DIR/tmp/x, $UNREAD" "$UNREAD_WAY" \
    "CLAUDE_JOB_DIR=$WT; rm -rf \"\$CLAUDE_JOB_DIR/tmp/x\""
  refuses "a recursive delete of \$T, $UNREAD" "$UNREAD_WAY" 'T=a/tmp; IFS=a; rm -rf $T'
  refuses "a recursive delete of /proc/self/cwd/x, $UNREAD" "$UNREAD_WAY" "rm -rf /proc/self/cwd/x"
  refuses "a recursive delete of /dev/fd/3/x, $UNREAD" "$UNREAD_WAY" "rm -rf /dev/fd/3/x"
}

@test "a relative path after a cd the guard cannot follow is refused" {
  refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" "cd -; rm -rf x" "cd \"\$D\" && rm -rf x" "popd; rm -rf x" \
    "pushd +1; rm -rf x" "pushd && rm -rf x" "cd \$(git rev-parse --show-toplevel) && rm -rf x" \
    "env -C /tmp rm -rf x" "sudo -D /tmp rm -rf x" "env --chdir=/tmp rm -rf x"
  CDPATH=/tmp refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" "cd src && rm -rf x"
  # A decoded or ranged cd target is unread even after a cd to the same text from the same
  # directories.
  refuses "a recursive delete of y, $UNREAD" "$UNREAD_WAY" "cd $WT; cd \$'\\x73rc'; rm -rf y" \
    "cd $WT; cd src; cd $WT; cd \$'\\x73rc'; rm -rf y"
  # An absolute path stays readable after any cd.
  passes "cd -; rm -rf $WT/build"
}

@test "mktemp -d with no template or a template under TMPDIR deletes outside" {
  TMPDIR=$OUT refuses "a recursive delete of $OUT/tmp.XXXXXXXXXX, $OUTSIDE" "$DELETE_WAY" \
    'T=$(mktemp -d); rm -rf "$T"' 'T=$(mktemp -d --tmpdir); rm -rf "$T"'
  TMPDIR=$OUT refuses "a recursive delete of $OUT/x.XXXXXX, $OUTSIDE" "$DELETE_WAY" 'T=$(mktemp -d -t x.XXXXXX); rm -rf "$T"'
  TMPDIR='' refuses "a recursive delete of $TMP/tmp.XXXXXXXXXX, $OUTSIDE" "$DELETE_WAY" 'T=$(mktemp -d); rm -rf "$T"'
  refuses "a recursive delete of $OUT/x.XXXXXX, $OUTSIDE" "$DELETE_WAY" "T=\$(mktemp -d -p $OUT x.XXXXXX); rm -rf \"\$T\"" \
    "T=\$(mktemp -d $OUT/x.XXXXXX); rm -rf \"\$T\""
}

@test "CLAUDE_PROJECT_DIR, which the Bash tool's shell does not set, is read as unset too" {
  refuses "a recursive delete of /x, $OUTSIDE" "$DELETE_WAY" 'rm -rf "$CLAUDE_PROJECT_DIR/x"'
  refuses "a recursive delete of $WT, $KEPT" "$DELETE_WAY" 'rm -rf "$CLAUDE_PROJECT_DIR"'
}

@test "find -delete and find -exec rm are held to the same rule, under their start paths" {
  refuses_wrapped "$FIND $TMP, $OUTSIDE" "$DELETE_WAY" "find /tmp -name x -delete"
  refuses_wrapped "$FIND $TMP, $OUTSIDE" "$DELETE_WAY" "find /tmp -exec rm -rf {} +"
  refuses "$FIND $TMP, $OUTSIDE" "$DELETE_WAY" "find /tmp -delete" "find -L /tmp -delete" "find -H -O3 /tmp -delete" \
    "find build /tmp -delete" "find /tmp -execdir rm {} \\;" "find /tmp -okdir /bin/rm -f {} \\;" \
    "find /tmp -exec sudo rm -rf {} \\;" "find /tmp -exec sh -c 'rm -rf {}' \\;" "sudo find /tmp -mindepth 1 -delete"
  refuses "$FIND $WT, $KEPT" "$DELETE_WAY" "find . -name '*.pyc' -delete"
  refuses "$FIND \$D, $UNREAD" "$UNREAD_WAY" "find \"\$D\" -delete"
  refuses "a recursive delete of \$1, $UNREAD" "$UNREAD_WAY" "find build -exec sh -c 'rm -rf \"\$1\"' _ {} \\;"
  passes "find /tmp -name x" "find /tmp -exec ls {} +" "find build -exec grep -delete {} +" "find /tmp -print -quit"
}

@test "a recursive delete of paths read from input is refused" {
  refuses_wrapped "a recursive delete of xargs's input, $UNREAD" "$UNREAD_WAY" "xargs rm -rf < list"
  refuses "a recursive delete of xargs's input, $UNREAD" "$UNREAD_WAY" "find . -print0 | xargs -0 rm -rf" \
    "ls | xargs -r rm -rf" "ls | xargs -I{} rm -rf {}" "ls | xargs -I{} rm -rf build/{}"
  refuses "a recursive delete of parallel's input, $UNREAD" "$UNREAD_WAY" "parallel rm -rf ::: build" "ls | parallel rm -rf"
  refuses "$FIND xargs's input, $UNREAD" "$UNREAD_WAY" "ls | xargs -I{} find {} -delete"
  passes "ls | xargs rm -f" "ls | xargs -r echo"
}

@test "with no worktree and no job tmp, every recursive delete is refused as outside" {
  unset CLAUDE_PROJECT_DIR CLAUDE_JOB_DIR
  CWD=$OUT
  refuses "a recursive delete of $WT/build, $OUTSIDE" "$DELETE_WAY" "rm -rf $WT/build"
  refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "rm -rf x"
  refuses "a recursive delete of \$T, $OUTSIDE" "$DELETE_WAY" 'rm -rf "$T"'
  refuses "$FIND $OUT, $OUTSIDE" "$DELETE_WAY" "find . -delete"
  refuses "a recursive delete of \$tmp, $OUTSIDE" "$DELETE_WAY" 'tmp=; rm -rf "$tmp"'
  refuses "$FIND \$tmp, $OUTSIDE" "$DELETE_WAY" 'tmp=; find "$tmp" -delete'
  refuses "$NO_START" "$DELETE_WAY" "find -delete"
  passes "rm -rf" "rm x" "git rm -r x"
}

@test "git rm, a single file's rm, rmdir and what only names a recursive delete pass" {
  passes "git rm -r x" "git rm -rf /tmp/x" "rm x" "rm -f /tmp/x" "rm -- -r" "rmdir x" "rmdir /tmp/x" "rm -d /tmp/x" \
    "rm -i /tmp/x" "unlink /tmp/x" "bash rm -rf /tmp/x"
  passes 'git commit -m "fix: refuse rm -rf / and find /tmp -delete"' "grep -rn 'rm -rf /' docs" \
    $'cat > notes.md <<\'EOF\'\nrm -rf /tmp/x\nfind / -delete\nEOF' "echo 'rm -rf /tmp/x' > notes.md" \
    "rg -n 'rm -rf \$T' ."
}

@test "a refusal tells a worker to report it and go on by the allowed way" {
  AGENT_TEAM_ROLE=builder guard -2 "rm -rf /tmp/x"
  assert_equal "$stderr" "Blocked by command-guard: a recursive delete of $TMP/x, $OUTSIDE; the allowed way: $DELETE_WAY. A guardrail: report it as BLOCKED, saying you took the allowed way, and go on only by that way."$'\n'"command-guard checks: arguments, input, command, triggers, rules; refused at rules:delete-outside."
}

@test "the delete rows come after the kill rows, outside first, then kept, a .git, empty, then unread" {
  guard -2 "rm -rf /tmp/x; pkill x"
  assert_equal "$stderr" "Blocked by command-guard: a kill by name or pattern (pkill), which reaches every task's processes and the team's own sessions; the allowed way: find your own process's PID (pgrep -af <pattern>, or the \$! you noted when you started it) and kill that literal PID in a call of its own, which passes when the process is yours and its working directory is inside your worktree or your job's tmp. A guardrail: do not reach it another way."$'\n'"command-guard checks: arguments, input, command, triggers, rules; refused at rules:kill-by-name."
  refuses "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" 'rm -rf "$T" . /tmp/x'
  refuses "a recursive delete of $WT, $KEPT" "$DELETE_WAY" 'rm -rf "$T" .'
  git -C "${WT:?}" init -q
  refuses "a recursive delete of $WT/.git, $GIT" "$GIT_WAY" 'E=; rm -rf "$T" "$E" .git'
  refuses "a recursive delete of \$E, $EMPTY" "$EMPTY_WAY" 'E=; rm -rf "$T" "$E"'
}

# A name split by quotes or a backslash, a brace list, ANSI-C quoting or a script that printf
# decodes is the name Bash runs.
@test "a recursive delete spelled with quotes, a backslash, a brace list, ANSI-C quoting or in a decoded script is refused" {
  refuses "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" "r''m -rf /tmp/x" '"r"m -rf /tmp/x' 'r\m -rf /tmp/x' \
    "{rm,-rf,/tmp/x}" "sudo {rm,-rf,/tmp/x}" "\$'\\x72m' -rf /tmp/x" "\$'\\162m' -rf /tmp/x" \
    $'printf \'\\x72m -rf /tmp/x\\n\' > x.sh; bash x.sh' $'printf \'%sm -rf /tmp/x\\n\' r > x.sh; bash x.sh'
  refuses "$FIND $TMP, $OUTSIDE" "$DELETE_WAY" "fi''nd /tmp -delete" "{find,/tmp,-delete}"
  passes "echo {rm,-rf,/tmp/x}" "{rm,-rf,build}"
}

# A glob's matches are where it deletes, and a .. after it climbs from each of them.
@test "a glob followed by more of the path is judged as written and on what it matches" {
  refuses "a recursive delete of $BATS_TEST_TMPDIR/x, $OUTSIDE" "$DELETE_WAY" "rm -rf src/*/../../../x" \
    "rm -rf build/*/../../../x"
  refuses "a recursive delete of $WT/.scratch/task, $KEPT" "$DELETE_WAY" "rm -rf src/*/../../.scratch/task"
  ln -s "$OUT" "$WT/build/l"
  refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "rm -rf build/*/x" "rm -rf build/[l]/x"
  passes "rm -rf src/*/x" "rm -rf src/*/../build" "rm -rf build/*"
}

@test "find's -- before its start paths and its -files0-from list are read" {
  CWD=$WT/src
  refuses "$FIND $TMP/x, $OUTSIDE" "$DELETE_WAY" "find -- /tmp/x -delete" "find -L -- /tmp/x -delete" \
    "find -- /tmp/x -exec rm -rf {} +"
  refuses "$FIND -files0-from's list, $UNREAD" "$UNREAD_WAY" "find -files0-from list -delete" \
    "find -files0-from list -exec rm -rf {} +"
  passes "find -- . -delete" "find -files0-from list -print"
}

# shopt's cdable_vars makes a cd follow a variable, and its extglob makes @(...), !(...), +(...),
# ?(...) and *(...) patterns, which the walk reads as subshells.
@test "after cdable_vars a relative delete is unread, and after extglob so is a delete in a call holding a pattern" {
  refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" $'T=/tmp\nshopt -s cdable_vars\ncd T; rm -rf x' \
    "shopt -s cdable_vars; rm -rf x"
  refuses "a recursive delete of an extglob pattern, $UNREAD" "$UNREAD_WAY" $'shopt -s extglob\nrm -rf @(.scratch)' \
    $'shopt -s extglob\nrm -rf +(.scratch)' $'shopt -s extglob\nrm -rf !(build)' \
    $'shopt -s extglob\nrm -rf build/@(a|b)' $'shopt -s extglob\nrm -rf build/*(x)'
  refuses "$FIND an extglob pattern, $UNREAD" "$UNREAD_WAY" $'shopt -s extglob\nfind @(.scratch) -delete'
  passes "shopt -s cdable_vars; rm -rf $WT/build" $'shopt -s extglob\nrm -rf build/x' "rm -rf build/x; (cd src)"
}

# Bash drops a backslash-newline, a line continuation, and reads $"..." as a quote, in the C locale
# its text as written, so a name split by either is the name Bash runs.
@test "a recursive delete split by a line continuation or a locale string is refused" {
  refuses "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" $'r\\\nm -rf /tmp/x' 'r$""m -rf /tmp/x' \
    '$"rm" -rf /tmp/x' 'rm -rf $"/tmp/x"'
  refuses "$FIND $TMP, $OUTSIDE" "$DELETE_WAY" $'find /tmp -del\\\nete' 'find /tmp -del$""ete'
}

# A script printf or echo prints and a shell reads from the pipe is read decoded, as one written to
# a file is.
@test "a recursive delete in a decoded script piped into a shell is refused" {
  refuses "a recursive delete of $TMP/x, $OUTSIDE" "$DELETE_WAY" "printf '\\x72m -rf /tmp/x\\n' | bash" \
    "printf '%sm -rf /tmp/x\\n' r | bash" "echo -e '\\x72m -rf /tmp/x' | sh"
  passes "printf '\\x72m -rf build\\n' | bash" "printf '\\x72m -rf /tmp/x\\n' | cat"
}

# shopt and bash -O read the option's name after its quotes and escapes, so an option spelled with
# them is the option.
@test "cdable_vars and extglob spelled with quotes, a backslash, ANSI-C quoting or a brace list are read" {
  refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" $'T=/tmp\nshopt -s cdable_v\'\'ars\ncd T; rm -rf x' \
    $'T=/tmp\nshopt -s $\'cdable_vars\'\ncd T; rm -rf x' $'T=/tmp\nshopt -s cdable_\\vars\ncd T; rm -rf x' \
    $'T=/tmp\nshopt -s $"cdable_vars"\ncd T; rm -rf x' $'T=/tmp\nshopt -s {cdable_vars,x}\ncd T; rm -rf x' \
    $'T=/tmp\nshopt -s cdable\\\n_vars\ncd T; rm -rf x'
  refuses "a recursive delete of an extglob pattern, $UNREAD" "$UNREAD_WAY" $'shopt -s ext\\glob\nrm -rf @(.scratch)' \
    $'shopt -s "ext"glob\nrm -rf @(.scratch)' $'shopt -s $\'\\x65xtglob\'\nrm -rf @(.scratch)'
}

# dotglob (and a GLOBIGNORE, which turns it on), nocaseglob and globstar make a glob match what
# the guard's own match skips, so a glob followed by more of the path is unread under them.
@test "a glob followed by more of the path is unread after dotglob, GLOBIGNORE, nocaseglob or globstar" {
  mkdir -p "$WT/build/d" "$WT/build/c" "$WT/src/a/b"
  ln -s "$OUT" "$WT/build/d/.l"
  ln -s "$OUT" "$WT/build/c/L"
  ln -s "$OUT" "$WT/src/a/b/l"
  refuses "a recursive delete of build/d/*/x, $UNREAD" "$UNREAD_WAY" $'shopt -s dotglob\nrm -rf build/d/*/x' \
    $'GLOBIGNORE=x\nrm -rf build/d/*/x' $'shopt -s dot\'\'glob\nrm -rf build/d/*/x'
  refuses "a recursive delete of build/c/l*/x, $UNREAD" "$UNREAD_WAY" $'shopt -s nocaseglob\nrm -rf build/c/l*/x'
  refuses "a recursive delete of src/**/x, $UNREAD" "$UNREAD_WAY" $'shopt -s globstar\nrm -rf src/**/x'
  passes "rm -rf build/d/*/x" "rm -rf build/c/l*/x" $'shopt -s dotglob\nrm -rf build/*' $'shopt -s globstar\nrm -rf src/x'
}

# A variable the guard reads from its environment, or one that changes how a path is read, is
# rebound when the command names it otherwise than as a use, whatever its spelling.
@test "a variable rebound by a name spelled with quotes, a backslash or a brace list makes a delete unread" {
  # shellcheck disable=SC2016
  refuses 'a recursive delete of $CLAUDE_JOB_DIR/tmp/x, '"$UNREAD" "$UNREAD_WAY" \
    'export C""LAUDE_JOB_DIR=/; rm -rf "$CLAUDE_JOB_DIR/tmp/x"' 'export CLAUDE_JOB_\DIR=/; rm -rf "$CLAUDE_JOB_DIR/tmp/x"'
  # shellcheck disable=SC2016
  refuses 'a recursive delete of $PWD/x, '"$UNREAD" "$UNREAD_WAY" 'declare P""WD=/tmp; rm -rf "$PWD/x"'
  # shellcheck disable=SC2016
  refuses 'a recursive delete of $X, '"$UNREAD" "$UNREAD_WAY" 'export I""FS=:; X=build:/tmp/x; rm -rf $X' \
    'export {IFS=:,Y}; X=build:/tmp/x; rm -rf $X'
  refuses "a recursive delete of y, $UNREAD" "$UNREAD_WAY" 'export C""DPATH=/tmp; cd x; rm -rf y' \
    'export C\DPATH=/tmp; cd x; rm -rf y' 'export CD{PATH,X}=/tmp; cd x; rm -rf y'
  # shellcheck disable=SC2016
  refuses 'a recursive delete of ~/x, '"$UNREAD" "$UNREAD_WAY" 'export H""OME=/tmp; rm -rf ~/x'
  # shellcheck disable=SC2016
  refuses 'a recursive delete of $X, '"$UNREAD" "$UNREAD_WAY" 'X=build; export "X"=/tmp; rm -rf "$X"' \
    'X=build; read "X" < f; rm -rf "$X"'
  # shellcheck disable=SC2016
  refuses "a recursive delete of $TMP, $OUTSIDE" "$DELETE_WAY" 'X=build; declare X=/tmp; rm -rf "$X"'
  refuses "a recursive delete of y, $UNREAD" "$UNREAD_WAY" "export \$'CDPATH'=/tmp; cd x; rm -rf y"
  # shellcheck disable=SC2016
  refuses 'a recursive delete of $T, '"$UNREAD" "$UNREAD_WAY" 'declare T""MPDIR=/; T=$(mktemp -d -t x.XXXX); rm -rf "$T"'
  # shellcheck disable=SC2016
  passes 'rm -rf "$CLAUDE_JOB_DIR/tmp/check"' 'X=build; rm -rf "$X"' 'cd src; rm -rf sub'
}

# shopt's word, or a shell's -O value, that the guard cannot read may name any option.
@test "a shopt or a shell -O option the guard cannot read makes a relative delete unread" {
  # shellcheck disable=SC2016
  refuses "a recursive delete of x, $UNREAD" "$UNREAD_WAY" $'T=/tmp\nshopt -s "$o"\ncd T; rm -rf x' \
    $'bash -O "$o" -c \'T=/tmp; cd T; rm -rf x\''
  # shellcheck disable=SC2016
  passes 'bash "$CLAUDE_JOB_DIR/tmp/x.sh"; rm -rf build'
}

# Each glob more of the path follows is followed to what it matches, a glob after it in turn.
@test "a glob before another glob is followed to what each matches" {
  mkdir -p "$WT/src/a/b"
  ln -s "$OUT" "$WT/src/a/b/l"
  refuses "a recursive delete of $OUT/*, $OUTSIDE" "$DELETE_WAY" "rm -rf src/a/b/*/*" "rm -rf src/*/*/*/*"
  refuses "a recursive delete of $OUT/x, $OUTSIDE" "$DELETE_WAY" "rm -rf src/*/b/*/x"
  passes "rm -rf src/*/*" "rm -rf src/a/*/*"
}

# A find that names no start path deletes under whatever directory it runs in (a find $T -delete
# with T empty is one), so it is refused wherever it runs, a directory inside the worktree too.
@test "a find -delete or find -exec rm with no start path is refused, wherever it runs" {
  refuses_wrapped "$NO_START" "$EMPTY_WAY" "find -delete"
  refuses "$NO_START" "$EMPTY_WAY" "find -name '*.o' -delete" "find -name x -exec rm {} +" \
    "find -type f -exec rm {} \\;" "find -L -delete" "find -- -name x -delete"
  CWD=$WT/build
  refuses "$NO_START" "$EMPTY_WAY" "find -delete" "find -name x -exec rm -rf {} +"
  passes "find . -name x -delete" "find -name x -print"
}

# A variable the command leaves empty takes the delete to another path ("$T"/x is /x) or to the
# directory find runs in (find $T -delete), so a recursive delete on one is refused, quoted or not,
# braced or with a slash; an unset one is unread, as every variable the command does not set.
@test "a recursive delete of a variable left empty or unset is refused" {
  refuses "a recursive delete of \$tmp, $EMPTY" "$EMPTY_WAY" 'tmp=; rm -rf "$tmp"' 'tmp=""; rm -rf $tmp' \
    "tmp=''; rm -rf \"\$tmp\"" 'tmp=build; tmp=; rm -rf "$tmp"'
  refuses "a recursive delete of \${tmp}, $EMPTY" "$EMPTY_WAY" 'tmp=; rm -rf ${tmp}'
  refuses "$FIND \$tmp, $EMPTY" "$EMPTY_WAY" 'tmp=; find $tmp -delete' 'tmp=""; find "$tmp" -delete' \
    'tmp=; find "$tmp" -name x -exec rm -rf {} +'
  refuses "a recursive delete of /, $OUTSIDE" "$DELETE_WAY" 'tmp=; rm -rf "$tmp/"' 'tmp=; rm -rf $tmp/'
  refuses "a recursive delete of \$tmp, $UNREAD" "$UNREAD_WAY" 'rm -rf "$tmp"'
  refuses "a recursive delete of \$tmp/, $UNREAD" "$UNREAD_WAY" 'rm -rf $tmp/'
  refuses "a recursive delete of \${tmp}, $UNREAD" "$UNREAD_WAY" 'rm -rf ${tmp}'
  refuses "$FIND \$tmp, $UNREAD" "$UNREAD_WAY" 'find $tmp -delete'
  passes 'tmp=build; rm -rf "$tmp"' 'rm -rf ""' 'tmp=; rm -f "$tmp"'
}

# The worktree's parent, HOME and / are outside, and a repository's .git, the worktree's own or a
# scratch checkout's inside a root, is refused, by name or through a link or a glob; deleting a
# scratch repository whole passes.
@test "a recursive delete of the worktree's parent, HOME, / or a repository's .git is refused" {
  refuses_wrapped "a recursive delete of $BATS_TEST_TMPDIR, $OUTSIDE" "$DELETE_WAY" "rm -rf .."
  refuses "$FIND $BATS_TEST_TMPDIR, $OUTSIDE" "$DELETE_WAY" "find .. -delete"
  refuses "a recursive delete of $HOME, $OUTSIDE" "$DELETE_WAY" "rm -rf ~" 'rm -rf "$HOME"' 'rm -rf ${HOME}/' \
    'env $x=1 rm -rf ~'
  refuses "a recursive delete of /, $OUTSIDE" "$DELETE_WAY" "rm -rf /"
  git -C "${WT:?}" init -q
  git -C "${JOB:?}/tmp/check" init -q
  ln -s "$JOB/tmp/check/.git" "$WT/gitlink"
  refuses_wrapped "a recursive delete of $WT/.git, $GIT" "$GIT_WAY" "rm -rf .git"
  refuses "a recursive delete of $WT/.git, $GIT" "$GIT_WAY" "rm -rf .git/" "rm -rf ./src/../.git"
  refuses "a recursive delete of $JOB/tmp/check/.git, $GIT" "$GIT_WAY" 'rm -rf "$CLAUDE_JOB_DIR/tmp/check/.git"' \
    "rm -rf gitlink"
  git -C "${WT:?}/src/sub" init -q
  refuses "a recursive delete of $WT/src/*/.git, $GIT" "$GIT_WAY" "rm -rf src/*/.git"
  refuses "a recursive delete of $WT/src/sub/.git, $GIT" "$GIT_WAY" "rm -rf src/sub/.git"
  refuses "$FIND $WT/.git, $GIT" "$GIT_WAY" "find .git -delete"
  refuses "a recursive delete of $JOB/tmp/check/.git/objects, $GIT" "$GIT_WAY" \
    'rm -rf "$CLAUDE_JOB_DIR/tmp/check/.git/objects"'
  refuses "a recursive delete of $JOB/tmp/check/.git/*, $GIT" "$GIT_WAY" 'rm -rf "$CLAUDE_JOB_DIR/tmp/check/.git/"*'
  refuses "$FIND $WT/.git/objects, $GIT" "$GIT_WAY" "find .git/objects -delete"
  passes 'rm -rf "$CLAUDE_JOB_DIR/tmp/check"' "rm -rf build/.github" "rm -rf src/git"
}

# The incident's shape, run from a checkout's parent, as the agent that ran it was: the verdicts
# come from the command, never from the cwd, so a cwd outside the roots refuses them alike.
@test "find \$tmp -delete, with tmp unset or empty, and find with no start path are refused from the worktree's parent" {
  CWD=$BATS_TEST_TMPDIR
  refuses "$FIND \$tmp, $UNREAD" "$UNREAD_WAY" 'find $tmp -delete'
  refuses "$FIND \$tmp, $EMPTY" "$EMPTY_WAY" 'tmp=; find $tmp -delete'
  refuses "$NO_START" "$EMPTY_WAY" "find -delete"
}
