#!/usr/bin/env bats
# team-doctor's confine line (bin/lib/doctor.d/093-confine.sh), on the machine
# tests/helpers/doctor.bash builds: it runs the real pair, bin/lib/confine-session and the program
# it writes, which runs bin/lib/confine-shell and bin/lib/confine.py, with and without a role's
# write set (bin/lib/confine-writes), on this machine's kernel for the pass, which is skipped,
# naming the ABI, where the kernel's Landlock is below 3, and, since the wrapper has no seam,
# through tests/helpers/confine-seams.py in the wrapper's place (CONFINE_TEST_ABI,
# CONFINE_TEST_FAIL) and a stubbed macOS for the warnings and the failures, where it runs a
# planner's shell through the wrapper. The pass, and the failures, of a Mac whose Seatbelt switch
# is on are on that stubbed macOS too, with a stand-in for sandbox-exec, so no case shows what a
# Mac's kernel refuses.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 093-confine.sh
}

# The kernel's Landlock ABI, as the wrapper reads it.
abi() { python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi; }

# Skip a test that needs the domain, or with writes the write domain, on a machine without it.
needs_landlock() {
  local n
  n=$(abi)
  ((n >= 2)) || skip "this kernel's Landlock ABI is $n, below 2"
}
needs_writes() {
  local n
  n=$(abi)
  ((n >= 3)) || skip "this kernel's Landlock ABI is $n, below 3"
}

# The confine line's pass on this kernel, ending with what it says of the builders: pass_line <end>
pass_line() {
  echo "PASS confine: Landlock ABI $(abi); a topic, planner and reviewer session's writes are held by the kernel (a planner's shell wrote its session tmp and was refused outside its write set); a builder's shell commands can run confined (a session's shell and prefix ran true in a sandbox worktree); $1"
}

# Puts tests/helpers/confine-seams.py where the doctor's checkout has the wrapper, loading the real
# one, so CONFINE_TEST_ABI and CONFINE_TEST_FAIL decide what the doctor's run of it reads.
seams() {
  rm "$CODE_CHECKOUT/bin/lib/confine.py"
  cp "$BATS_TEST_DIRNAME/helpers/confine-seams.py" "$CODE_CHECKOUT/bin/lib/confine.py"
  export CONFINE_REAL=$REPO_ROOT/bin/lib/confine.py
}

FIX="fix: bin/lib/confine-session's, bin/lib/confine-shell's and bin/lib/confine.py's own --help say what each needs"

@test "the confine line passes with the kernel's ABI where the real pair runs a session's shell and prefix confined, and leaves no directory behind" {
  needs_writes
  tools_at arch
  # A task or a session named in the doctor's environment names no session tmp for its run.
  local task="T$((7100000000 + $$))"
  AGENT_TEAM_TASK=$task CLAUDE_CODE_SESSION_ID=abcdef0123456789 run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "$(pass_line 'no project has confine on, so every builder runs on the text guard alone')"
  [[ ! -e /tmp/agent-team-$EUID-$task && ! -e /tmp/agent-team-gate-abcdef01 && ! -e /tmp/agent-team-$EUID-doctor ]]
  # A default session tmp of the run's own would be under the sandbox's system root.
  assert_equal "$(compgen -G "$TEAM_SYSTEM_ROOT/tmp/agent-team-*")" ""
  # Nothing under the home directory's ~/.config, and nothing left of the doctor's own scratch.
  [[ ! -e $HOME/.config/agent-team/confine ]]
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
  run_bin -0 --separate-stderr team-doctor --json
  jq -e '.[] | select(.check == "confine") | .verdict == "PASS" and .fix == ""' <<<"$output"
}

@test "a doctor scratch whose random name holds \"zsh\", which a session's shell path may not, is made again, so the confine line still passes" {
  needs_writes
  tools_at arch
  # mktemp's first scratch holds "zsh", as one in a few tens of thousands of its names does.
  shared_make mktemp-zsh <<'STUB'
#!/usr/bin/env bash
if [[ $* == -d && ! -e $BATS_TEST_TMPDIR/mktemp-zsh-made ]]; then
  : >"$BATS_TEST_TMPDIR/mktemp-zsh-made"
  mkdir "${TMPDIR:-/tmp}/tmp.96tSnTzshi" && echo "${TMPDIR:-/tmp}/tmp.96tSnTzshi"
  exit
fi
for real in $(type -ap mktemp); do
  [[ $real -ef $0 ]] || exec "$real" "$@"
done
exit 1
STUB
  ln -f "$BATS_RUN_TMPDIR/shared/mktemp-zsh" "$BATS_TEST_TMPDIR/stubs/mktemp"
  run_bin -0 team-doctor
  [[ -e $BATS_TEST_TMPDIR/mktemp-zsh-made ]]
  assert_equal "$(line_of confine)" "$(pass_line 'no project has confine on, so every builder runs on the text guard alone')"
  [[ ! -e ${TMPDIR:-/tmp}/tmp.96tSnTzshi ]]
}

@test "the confine line's pass names the projects whose builders run confined, those with confine on" {
  needs_writes
  tools_at arch
  local project
  for project in $(TEAM_HOME=$TEAM_HOME "$CODE_CHECKOUT/bin/team" project --list); do
    sed -i "s/^\\[$project\\]\$/&\\nconfine = \"on\"/" "$TEAM_HOME/projects.toml"
  done
  run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "$(pass_line "confine is on for $(TEAM_HOME=$TEAM_HOME "$CODE_CHECKOUT/bin/team" project --list | paste -sd, | sed 's/,/, /g'), whose builders run confined")"
}

@test "the confine line warns, with no fix, that both forms are off, once a planner's shell has run, on macOS and on a kernel with no Landlock or ABI 1" {
  tools_at arch
  seams
  local off="so its workers run on the text guard alone: the kernel holds neither a builder's removes nor a topic, planner or reviewer session's writes (bin/lib/confine.py); a planner's shell ran true, unconfined"
  CONFINE_TEST_ABI=0 run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "WARN confine: this machine has no Landlock (ABI 0), $off"
  CONFINE_TEST_ABI=1 run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "WARN confine: this machine has no Landlock (ABI 1), $off"
  CONFINE_TEST_ABI=0 run_bin -0 --separate-stderr team-doctor --json
  jq -e '.[] | select(.check == "confine") | .verdict == "WARN" and .fix == ""' <<<"$output"
  # macOS, whatever the kernel under the test: the doctor reads no ABI there, and the wrapper it
  # runs reads none.
  on_macos
  tools_at macos
  CONFINE_TEST_ABI=0 run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "WARN confine: this machine has no Landlock (ABI 0), $off"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
  grep -qF 'Where the kernel has no Landlock' "$REPO_ROOT/bin/lib/confine.py"
}

@test "the confine line fails with the wrapper's refusal when a planner's shell does not run, on macOS and on a kernel with Landlock ABI 0, 1 or 2" {
  tools_at arch
  seams
  # The planner's write set holds a row the wrapper refuses, as its /proc row was on macOS.
  sed -i 's| tree /proc$| tree /usr|' "$CODE_CHECKOUT/bin/lib/confine-writes"
  grep -q ' tree /usr$' "$CODE_CHECKOUT/bin/lib/confine-writes"
  local refused="/confine-home/.config/agent-team/confine/doctor/planner/session.json names the write path /usr, which is no /proc tree; $FIX"
  CONFINE_TEST_ABI=0 run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: confine: the session file "
  assert_contains "$(line_of confine)" "$refused"
  # At ABI 2, where the kernel cannot hold writes, the wrapper still reads the planner's write set
  # and refuses it, which stops every planner, reviewer and topic command: a failure, not a warning.
  CONFINE_TEST_ABI=2 run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: confine: the session file "
  assert_contains "$(line_of confine)" "$refused"
  on_macos
  tools_at macos
  CONFINE_TEST_ABI=0 run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: confine: the session file "
  assert_contains "$(line_of confine)" "$refused"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
}

@test "the confine line warns, with no fix, at ABI 2, where a builder's removes are held but a topic, planner or reviewer session's writes are not" {
  needs_landlock
  tools_at arch
  seams
  CONFINE_TEST_ABI=2 run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "WARN confine: Landlock ABI 2 cannot hold writes: topic, planner and reviewer sessions run on the text guard for writes, the kernel holding only their removes and renames; a builder's shell commands can run confined (a session's shell and prefix ran true in a sandbox worktree); no project has confine on, so every builder runs on the text guard alone"
  CONFINE_TEST_ABI=2 run_bin -0 --separate-stderr team-doctor --json
  jq -e '.[] | select(.check == "confine") | .verdict == "WARN" and .fix == ""' <<<"$output"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
}

@test "the confine line fails when a planner's shell writes outside its write set, as where the domain is never entered" {
  needs_writes
  tools_at arch
  # The doctor's wrapper says this kernel's ABI but runs each command as ABI 0 would, unconfined.
  rm "$CODE_CHECKOUT/bin/lib/confine.py"
  cat >"$CODE_CHECKOUT/bin/lib/confine.py" <<'PY'
import importlib.util, os, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("confine", os.environ["CONFINE_REAL"])
confine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(confine)
if "--abi" not in sys.argv:
    confine.abi = lambda: 0
sys.exit(confine.main(sys.argv[1:]))
PY
  export CONFINE_REAL=$REPO_ROOT/bin/lib/confine.py
  run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: a planner's shell wrote "
  assert_contains "$(line_of confine)" "/confine-home/outside, outside its write set, so the kernel does not hold a topic, planner or reviewer session's writes; $FIX"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
}

@test "the confine line fails with the kernel's refusal when a planner's shell cannot write its own session tmp" {
  needs_writes
  tools_at arch
  # The doctor's write sets name no session tmp.
  sed -i '/ dir @SESSION_TMP@$/d' "$CODE_CHECKOUT/bin/lib/confine-writes"
  run -1 grep ' dir @SESSION_TMP@$' "$CODE_CHECKOUT/bin/lib/confine-writes"
  run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: "
  assert_contains "$(line_of confine)" "/confine-home/tmp/inside: Permission denied; $FIX"
}

@test "the confine line fails with the wrapper's last line when it cannot enter the domain where Landlock is" {
  needs_landlock
  tools_at arch
  seams
  CONFINE_TEST_FAIL=restrict run_bin -1 team-doctor
  assert_equal "$(line_of confine)" "FAIL confine: confine: cannot enter the domain: Operation not permitted; $FIX"
}

@test "the confine line fails with the prefix's own line when it finds no python3 where a session's commands look" {
  needs_landlock
  tools_at arch
  # The doctor's copy of the prefix looks where no python3 is, as on a machine whose only one is
  # elsewhere on PATH.
  sed -i 's|^for candidate in .*; do$|for candidate in /no-such-directory/python3; do|' "$CODE_CHECKOUT/bin/lib/confine-shell"
  grep -q '^for candidate in /no-such-directory/python3; do$' "$CODE_CHECKOUT/bin/lib/confine-shell"
  run_bin -1 team-doctor
  assert_equal "$(line_of confine)" "FAIL confine: confine-shell: no python3 in /usr/bin, /usr/local/bin or /opt/homebrew/bin, so the command does not run; $FIX"
}

@test "the confine line fails, naming the last stderr line, when confine-session cannot write the session directory or cannot run" {
  needs_landlock
  tools_at arch
  # No bash where confine-session looks for the session's shell.
  sed -i 's|^for candidate in /opt/homebrew/bin/bash .*; do$|for candidate in /no-such-directory/bash; do|' "$CODE_CHECKOUT/bin/lib/confine-session"
  grep -q '^for candidate in /no-such-directory/bash; do$' "$CODE_CHECKOUT/bin/lib/confine-session"
  run_bin -1 team-doctor
  assert_equal "$(line_of confine)" "FAIL confine: confine-session: no bash in /opt/homebrew/bin, /usr/local/bin, /usr/bin or /bin; $FIX"
  rm "$CODE_CHECKOUT/bin/lib/confine-session"
  run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: "
  assert_contains "$(line_of confine)" "confine-session: No such file or directory; $FIX"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
}

@test "the confine line fails with the exit status when a session's command stops with nothing on stderr" {
  needs_landlock
  tools_at arch
  rm "$CODE_CHECKOUT/bin/lib/confine-session"
  printf '#!/usr/bin/env bash\nexit 3\n' >"$CODE_CHECKOUT/bin/lib/confine-session"
  chmod +x "$CODE_CHECKOUT/bin/lib/confine-session"
  run_bin -1 team-doctor
  assert_equal "$(line_of confine)" "FAIL confine: a session's command could not run (exit 3); $FIX"
}

@test "the confine line fails when the wrapper cannot say the ABI" {
  tools_at arch
  rm "$CODE_CHECKOUT/bin/lib/confine.py"
  run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "FAIL confine: confine.py --abi exited 2: "
  assert_contains "$(line_of confine)" "; $FIX"
}

@test "team-doctor --help lists the confine line after the guard hooks line" {
  run_bin -0 team-doctor --help
  assert_contains "$output" "  confine       Whether this machine's workers can have the kernel layer under the text guard,"
  local guard confine records
  guard=$(grep -n '^  guard hooks ' <<<"$output" | cut -d: -f1)
  confine=$(grep -n '^  confine ' <<<"$output" | cut -d: -f1)
  records=$(grep -n '^  records hooks ' <<<"$output" | cut -d: -f1)
  ((guard < confine && confine < records))
}

# A Mac whose switch is on, to the doctor's copy of the wrapper, with a stand-in for its
# sandbox-exec, since no test runs on a Mac's kernel, which does <what>: refuses the write the
# doctor makes outside, as a Mac's kernel should; open confines nothing; unentered cannot enter a
# profile.
# seatbelt_on refuses|open|unentered
seatbelt_on() {
  on_macos
  tools_at macos
  seams
  mkdir -p "$HOME/.config/agent-team/confine"
  touch "$HOME/.config/agent-team/confine/seatbelt-on"
  CONFINE_TEST_SEATBELT=$(shared doctor-confine/sandbox-exec <<'STUB'
#!/usr/bin/env bash
shift 2
if [[ $SEATBELT_DOES == unentered ]]; then
  echo "sandbox-exec: sandbox_apply: Operation not permitted" >&2
  exit 71
elif [[ $SEATBELT_DOES == refuses && $* == *"echo outside"* ]]; then
  echo "Operation not permitted" >&2
  exit 1
fi
export CONFINE_TEST_SANDBOXED=1
exec "$@"
STUB
  )
  export CONFINE_TEST_SEATBELT SEATBELT_DOES=$1
}

@test "on macOS with the Seatbelt switch on, the confine line passes only where the planner's shell is refused outside its write set, and fails where it wrote or nothing entered" {
  seatbelt_on refuses
  run_bin -0 team-doctor
  assert_equal "$(line_of confine)" "PASS confine: Seatbelt; a topic, planner and reviewer session's writes are held by the kernel (a planner's shell wrote its session tmp and was refused outside its write set); a builder's shell commands can run confined (a session's shell and prefix ran true in a sandbox worktree); no project has confine on, so every builder runs on the text guard alone"
  seatbelt_on open
  run_bin -1 team-doctor
  assert_contains "$(line_of confine)" "/confine-home/outside, outside its write set, so the kernel does not hold a topic, planner or reviewer session's writes; $FIX"
  seatbelt_on unentered
  run_bin -1 team-doctor
  assert_equal "$(line_of confine)" "FAIL confine: sandbox-exec: sandbox_apply: Operation not permitted; $FIX"
  assert_equal "$(find "${TMPDIR:-/tmp}" -maxdepth 4 -name confine-home -user "$(id -un)" 2>/dev/null)" ""
}
