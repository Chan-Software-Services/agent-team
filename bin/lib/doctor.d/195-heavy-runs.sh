# heavy runs    Who holds the machine's heavy-run lock (team-heavy status): free, or held by
#               the run its line names, which every other heavy run waits for; warns when
#               team-heavy cannot answer (on macOS without Homebrew's GNU tools, say), and on
#               Linux when /proc/pressure/memory cannot be read, so no run is held or stopped for
#               memory pressure.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and err, the doctor's

# One at a time on this machine, so a holder is the queue working, not a problem.
# TEAM_CGROUP_ROOT stands for / (the tests' seam, as team-capacity's). The file is read, not asked
# about: a kernel may give one whose reading fails.
if ! heavy=$("$bin/team-heavy" status 2>"$err"); then
  report "heavy runs" WARN "\`team-heavy status\` did not answer: $(first_error)" "fix what it names, then run team-doctor again"
elif [[ $(uname -s) == Linux ]] && ! { read -r _ <"${TEAM_CGROUP_ROOT:-}/proc/pressure/memory"; } 2>/dev/null; then
  report "heavy runs" WARN "no memory pressure signal on this machine (/proc/pressure/memory), so no run is held or stopped for pressure: only the slice's limits hold" "boot with psi=1"
elif [[ $heavy == free ]]; then
  report "heavy runs" PASS "free (team-heavy queues full test suites and local checks)"
else
  report "heavy runs" PASS "$heavy"
fi
