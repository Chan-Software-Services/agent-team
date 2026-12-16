# confine       Whether this machine's workers can have the kernel layer under the text guard,
#               its two forms: a builder's, which holds removes and renames outside its roots where
#               its project says confine = "on", and a topic, planner or reviewer session's, which
#               holds every write outside its role's write set (bin/lib/confine-writes) on every
#               project. Passes with the kernel's Landlock ABI (bin/lib/confine.py --abi) when it is
#               3 or more and both real runs pass: bin/lib/confine-session write makes a session
#               directory under the doctor's own scratch (its --home there too, so nothing is made
#               under ~/.config or /tmp), and that directory's program bash runs true in both forms,
#               as a session's prefix (bash true) and as its shell (bash -c true); then
#               confine-session write --role planner makes a planner's session directory there at
#               every ABI (its team home there too, so nothing is made in the team home), whose
#               shell must run true below ABI 3 and, at 3 or more, write a file in its session tmp
#               and be refused one outside its write set; then the directory is removed. The line
#               names the projects whose registry entry says confine = "on", whose builders alone
#               run confined, or that none does. Warns, with no fix, at ABI 2, where both runs pass
#               but the kernel cannot hold writes, so topic, planner and reviewer sessions run on
#               the text guard for writes; and on macOS with the Seatbelt switch off or an ABI below
#               2, where both forms are off and the workers run on the text guard alone, once the
#               shell of a planner's session directory, made the same way, has run true, since each
#               command of a write-confined session goes through the wrapper there too. On macOS
#               with the Seatbelt switch on (the file ~/.config/agent-team/confine/seatbelt-on) both
#               real runs are made as on an ABI of 3, and the line passes with Seatbelt in the ABI's
#               place. Fails when confine-session or a program cannot run (no bash or python3 where
#               they look, a session file the wrapper refuses, a domain that cannot be entered),
#               with the last stderr line, or when the planner's shell wrote outside its write set.
#               At ABI 2 a planner's write set the wrapper refuses fails too, since it stops every
#               command of a planner, reviewer or topic session, though the kernel holds no writes
#               there. A failure with nothing on stderr reads "a session's command could not run
#               (exit <n>)".
# reads state from: 010-os.sh
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, scratch, err and TEAM_LIB, the doctor's

# macOS has no Landlock, and the os line's verdict stands for the kernel there, as confine.py reads
# it off Linux; with its Seatbelt switch on, the checks below run as at ABI 3.
confine_abi=0 confine_rc=0 confine_fail='' confine_by='' confine_seatbelt=''
confine_switch=.config/agent-team/confine/seatbelt-on
if [[ $os != macos ]]; then
  confine_abi=$(python3 -I "$TEAM_LIB/confine.py" --abi 2>"$err") || confine_rc=$?
  confine_by="Landlock ABI $confine_abi"
elif [[ -e $HOME/$confine_switch || -L $HOME/$confine_switch ]]; then
  confine_seatbelt=1 confine_abi=3 confine_by=Seatbelt
fi
if ((confine_rc != 0)) || [[ ! $confine_abi =~ ^[0-9]+$ ]]; then
  confine_line=$(grep . "$err" | tail -n 1 || true)
  report confine FAIL "confine.py --abi exited $confine_rc${confine_line:+: $confine_line}" \
    "bin/lib/confine-session's, bin/lib/confine-shell's and bin/lib/confine.py's own --help say what each needs"
else
  # The real pair on session directories of the doctor's own: confine-session writes them under
  # the scratch, with a home there too, so the run makes nothing under ~/.config or /tmp.
  confine_home=$scratch/confine-home
  mkdir -p "$confine_home/worktree" "$confine_home/git" "$confine_home/records"
  # The wrapper reads the switch under the session file's home, the scratch's here.
  if [[ -n $confine_seatbelt ]]; then
    mkdir -p "$confine_home/${confine_switch%/*}"
    : >"$confine_home/$confine_switch"
  fi
  confine_write=("$TEAM_LIB/confine-session" write --task doctor --worktree "$confine_home/worktree"
    --git-dir "$confine_home/git" --home "$confine_home" --session-tmp "$confine_home/tmp")
  # Where the kernel can hold removes: a builder's session directory, whose program runs true as a
  # session's prefix and as its shell, the two forms a session's commands reach it by, with the
  # interpreter and the shell they get.
  if ((confine_abi >= 2)); then
    confine_program=$("${confine_write[@]}" --dir "$confine_home/.config/agent-team/confine/doctor/doctor" \
      --team-home "$TEAM_HOME" 2>"$err") || confine_rc=$?
    if ((confine_rc == 0)); then
      "$confine_program" true >/dev/null 2>"$err" || confine_rc=$?
    fi
    if ((confine_rc == 0)); then
      "$confine_program" -c true >/dev/null 2>"$err" || confine_rc=$?
    fi
  fi
  # A planner's session directory, its team home and its images under the scratch too, at every
  # ABI: the wrapper reads its write set even where the kernel cannot hold it, and a set it refuses
  # stops every command of a session. The Chrome server it names is never started.
  if ((confine_rc == 0)); then
    confine_program=$("${confine_write[@]}" --dir "$confine_home/.config/agent-team/confine/doctor/planner" \
      --team-home "$confine_home/records" --role planner --chrome-mcp "$confine_home/chrome-devtools-mcp.js" \
      --axi-session doctor --ui "$confine_home/records/tasks/doctor/ui" 2>"$err") || confine_rc=$?
  fi
  # Below ABI 3 the wrapper still reads the session's write set, and runs nothing when it refuses
  # it, so the planner's shell must run.
  if ((confine_rc == 0 && confine_abi < 3)); then
    "$confine_program" -c true >/dev/null 2>"$err" || confine_rc=$?
  fi
  # The write domain, where the kernel can hold writes: the planner's shell writes in its session
  # tmp and is refused a file beside the worktree, in no row of its write set.
  if ((confine_rc == 0 && confine_abi >= 3)); then
    "$confine_program" -c "echo inside >$(printf %q "$confine_home/tmp/inside")" >/dev/null 2>"$err" || confine_rc=$?
  fi
  if ((confine_rc == 0 && confine_abi >= 3)); then
    if "$confine_program" -c "echo outside >$(printf %q "$confine_home/outside")" >/dev/null 2>&1 ||
      [[ -e $confine_home/outside ]]; then
      confine_fail="a planner's shell wrote $confine_home/outside, outside its write set, so the kernel does not hold a topic, planner or reviewer session's writes"
    fi
  fi
  rm -rf -- "${confine_home:?}"
  if ((confine_rc != 0)) || [[ -n $confine_fail ]]; then
    confine_line=$confine_fail
    [[ -n $confine_line ]] || confine_line=$(grep . "$err" | tail -n 1 || true)
    [[ -n $confine_line ]] || confine_line="a session's command could not run (exit $confine_rc)"
    report confine FAIL "$confine_line" \
      "bin/lib/confine-session's, bin/lib/confine-shell's and bin/lib/confine.py's own --help say what each needs"
  elif ((confine_abi < 2)); then
    report confine WARN "this machine has no Landlock (ABI $confine_abi), so its workers run on the text guard alone: the kernel holds neither a builder's removes nor a topic, planner or reviewer session's writes (bin/lib/confine.py); a planner's shell ran true, unconfined"
  else
    # What ran proves the builders' layer works here, never that a builder has it: only the
    # projects whose registry entry says confine = "on" do, so the line names them.
    if confine_on=$(team_project --find confine on 2>/dev/null </dev/null); then
      confine_on=${confine_on//$'\n'/, }
      confine_on=${confine_on:+confine is on for $confine_on, whose builders run confined}
      confine_on=${confine_on:-no project has confine on, so every builder runs on the text guard alone}
    else
      confine_on="the registry does not say which projects have confine on"
    fi
    if ((confine_abi >= 3)); then
      report confine PASS "$confine_by; a topic, planner and reviewer session's writes are held by the kernel (a planner's shell wrote its session tmp and was refused outside its write set); a builder's shell commands can run confined (a session's shell and prefix ran true in a sandbox worktree); $confine_on"
    else
      report confine WARN "$confine_by cannot hold writes: topic, planner and reviewer sessions run on the text guard for writes, the kernel holding only their removes and renames; a builder's shell commands can run confined (a session's shell and prefix ran true in a sandbox worktree); $confine_on"
    fi
  fi
fi
