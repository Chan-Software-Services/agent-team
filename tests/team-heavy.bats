#!/usr/bin/env bats
# team-heavy: the machine's heavy commands take one flock in turn, in the sandbox's HOME, each in a
# process group (and on Linux a scope) of its own, measured and stoppable; and tests/run,
# team-checks' local checks and the doctor use it.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common

setup() {
  sandbox
  COSTS=$HOME/.local/state/agent-team/capacity/costs.jsonl
  ADMITTED=$HOME/.local/state/agent-team/capacity/admitted.json
  RUNS=$HOME/.local/state/agent-team/capacity/runs
  # A reading of the machine with room for a heavy run, so team-capacity admit takes none.
  capacity_room $((16 * 1073741824))
}

teardown() {
  # Let a holder a test left go, so bats does not wait on it.
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
}

# Note the process just started in the background ($!), for wait_background.
started() {
  echo "$!" >>"$BATS_TEST_TMPDIR/background"
}

# Wait for each process started() noted, and forget them. Never a bare wait, which would wait for
# bats' own time limit countdown too.
wait_background() {
  local pid
  [[ -f $BATS_TEST_TMPDIR/background ]] || return 0
  while read -r pid; do wait "$pid" 2>/dev/null || true; done <"$BATS_TEST_TMPDIR/background"
  : >"$BATS_TEST_TMPDIR/background"
}

# Wait until <file> exists, up to 20 seconds.
wait_for() {
  local i
  for ((i = 0; i < 200; i++)); do
    [[ ! -e $1 ]] || return 0
    sleep 0.1
  done
  echo "wait_for: $1 never appeared" >&2
  return 1
}

# available <KiB>: the memory the sandbox's machine of 32 GiB has available, of which a test run's
# admission keeps 4 GiB free.
available() {
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: %s kB\n' "$1" >"$TEAM_MEMINFO"
}

# Wait until <file> holds <text>, up to 20 seconds.
wait_line() {
  local i
  for ((i = 0; i < 200; i++)); do
    ! grep -qF -- "$2" "$1" 2>/dev/null || return 0
    sleep 0.1
  done
  echo "wait_line: $1 never held '$2': $(cat "$1" 2>/dev/null)" >&2
  return 1
}

# The entries of the run table, whose directory also holds the pass's own file.
entry_ids() {
  ls -A --ignore=pass "$RUNS"
}

# learns_cores <kind> <cores> [<peak GiB>]: 5 cost lines of <kind>, enough to learn that it uses
# <cores> cores, and its memory from a peak of <peak GiB>, else 1.
learns_cores() {
  mkdir -p "${COSTS%/*}"
  for _ in 1 2 3 4 5; do
    jq -cn --arg kind "$1" --argjson cores "$2" --argjson peak "${3:-1}" \
      '{at: "2026-01-01T00:00:00Z", kind: $kind, peak_bytes: ($peak * 1073741824),
        cpu_seconds: ($cores * 60), seconds: 60, measure: "footprint"}'
  done >>"$COSTS"
}

# Wait until the heavy-run lock reads free, up to 20 seconds.
wait_free() {
  local i
  for ((i = 0; i < 200; i++)); do
    [[ $("$REPO_ROOT/bin/team-heavy" status) != free ]] || return 0
    sleep 0.1
  done
  echo "wait_free: never free: $("$REPO_ROOT/bin/team-heavy" status)" >&2
  return 1
}

# settings <json>: the machine's capacity.json.
settings() {
  mkdir -p "$HOME/.config/agent-team"
  echo "$1" >"$HOME/.config/agent-team/capacity.json"
}

# Make the waiting run labelled <label> one that first asked for room 5 minutes ago.
waited_long() {
  local dir
  for dir in "$RUNS"/*/; do
    [[ -f ${dir}entry.json && $(jq -r .label "${dir}entry.json") == "$1" ]] || continue
    # shellcheck disable=SC2016 # expanded by the locked bash
    flock -w 20 "$HOME/.local/state/agent-team/capacity.lock" bash -c '
      jq --arg at "$(date -u -d "5 minutes ago" +%FT%TZ)" ".asked = \$at" "$0" >"$0.new" && mv "$0.new" "$0"' "${dir}entry.json"
    return
  done
  echo "waited_long: no run labelled $1" >&2
  return 1
}

# A copy of this checkout, CODE_CHECKOUT, which run_bin then runs from, whose team-capacity is a
# stub running the Bash read from stdin.
stub_capacity() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  stub_script team-capacity
}

COSTS='' ADMITTED='' RUNS='' CODE_CHECKOUT=''

# Start a run labelled <label> in the background that holds the lock until $BATS_TEST_TMPDIR/release
# exists, and return once it holds it.
hold() {
  "$REPO_ROOT/bin/team-heavy" run --label "$1" -- bash -c '
    touch "$0/held"
    for _ in {1..600}; do [[ -e $0/release ]] && break; sleep 0.1; done
    [[ -e $0/release ]] || { echo "hold: $0/release never appeared" >&2; exit 1; }
    echo "$1" >>"$0/order"' "$BATS_TEST_TMPDIR" "$1" >/dev/null 2>&1 3>&- &
  started
  wait_for "$BATS_TEST_TMPDIR/held"
}

@test "run takes the lock, runs the command with TEAM_HEAVY_HELD set and the lock's descriptor closed, and exits with its status" {
  run_bin -0 team-heavy status
  assert_equal "$output" free
  cd "$HOME"
  run_bin -3 --separate-stderr team-heavy run -- bash -c 'echo "held=$TEAM_HEAVY_HELD"; "$0/bin/team-heavy" status; exit 3' "$REPO_ROOT"
  assert_equal "${lines[0]}" "held=1"
  [[ ${lines[1]} =~ ^held\ by\ bash\ -c\ .*\ in\ ~\ \(pid\ [0-9]+\)\ since\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9:]{8}\ [+-][0-9]{4}$ ]]
  run_bin -0 team-heavy status
  assert_equal "$output" free
}

@test "a second run waits once, naming the holder, and runs when the first ends" {
  hold first
  run_bin -0 team-heavy status
  [[ $output =~ ^held\ by\ first\ \(pid\ [0-9]+\)\ since\ [0-9-]{10}\ [0-9:]{8}\ [+-][0-9]{4}$ ]]
  (sleep 1 && touch "$BATS_TEST_TMPDIR/release") &
  started
  run_bin -0 --separate-stderr team-heavy run --wait 1 --label second -- bash -c 'echo second >>"$0/order"' "$BATS_TEST_TMPDIR"
  assert_equal "$(grep -c waiting <<<"$stderr")" 1
  assert_contains "$stderr" "team-heavy: waiting up to 1 minutes for the heavy-run lock, held by first (pid "
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" "first"$'\n'"second"
}

@test "a run that cannot wait exits 75 naming the holder, and runs nothing" {
  hold first
  run_bin -75 --separate-stderr team-heavy run --wait 0 -- touch "$BATS_TEST_TMPDIR/ran"
  assert_contains "$stderr" "team-heavy: the heavy-run lock is held by first (pid "
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  TEAM_HEAVY_WAIT_MINUTES=0 run_bin -75 --separate-stderr team-heavy run -- touch "$BATS_TEST_TMPDIR/ran"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a reader's shared lock, as status takes for an instant, is no holder: a run that cannot wait waits it out, saying nothing, and runs" {
  local lock=$HOME/.local/state/agent-team/heavy.lock
  mkdir -p "${lock%/*}"
  # A reader that holds its shared lock for 2 seconds, far longer than a status read's instant, so
  # the run tries while it is held.
  bash -c 'exec {fd}<>"$0" && flock -s "$fd" && touch "$1/reading" && sleep 2' "$lock" "$BATS_TEST_TMPDIR" 3>&- &
  started
  wait_for "$BATS_TEST_TMPDIR/reading"
  run_bin -0 team-heavy status
  assert_equal "$output" free
  run_bin -0 --separate-stderr team-heavy run --wait 0 -- echo ran
  assert_equal "$output" ran
  assert_equal "$(grep -c 'heavy-run lock' <<<"$stderr")" 0
}

@test "a nested run runs at once, and what a run leaves running does not keep the lock" {
  hold first
  TEAM_HEAVY_HELD=1 run_bin -0 team-heavy run --wait 0 -- echo nested
  assert_equal "$output" nested
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  run_bin -0 team-heavy run -- bash -c 'sleep 30 >/dev/null 2>&1 & echo $! >"$0/left"' "$BATS_TEST_TMPDIR"
  run_bin -0 team-heavy status
  kill "$(cat "$BATS_TEST_TMPDIR/left")"
  assert_equal "$output" free
}

@test "run and status refuse a malformed command line" {
  run_bin -2 team-heavy
  run_bin -2 team-heavy start
  run_bin -2 team-heavy status --json
  run_bin -2 team-heavy run echo hi
  run_bin -2 team-heavy run --
  run_bin -2 team-heavy run --wait soon -- echo hi
  TEAM_HEAVY_WAIT_MINUTES=soon run_bin -2 team-heavy run -- echo hi
  TEAM_HEAVY_RECHECK_SECONDS=0 run_bin -2 team-heavy run -- echo hi
}

# A root holding this checkout's bin/ and tests/run, whose bats is a stub that logs
# TEAM_HEAVY_HELD and the lock's status to $BATS_TEST_TMPDIR/bats, then takes FAKE_BATS_SECONDS
# (default 0), long enough for a heavy run's memory to be sampled.
fake_suite() {
  local root=$BATS_TEST_TMPDIR/suite
  mkdir -p "$root/tests/vendor/bats-core/bin"
  copy_bin "$root/bin"
  cp "$REPO_ROOT/tests/run" "$root/tests/run"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$root/tests/shards"
  touch "$root/tests/one.bats"
  cat >"$root/tests/vendor/bats-core/bin/bats" <<SH
#!/usr/bin/env bash
echo "held=\$TEAM_HEAVY_HELD \$("$root/bin/team-heavy" status)" >>"$BATS_TEST_TMPDIR/bats"
sleep "\${FAKE_BATS_SECONDS:-0}"
echo "ok 1 one"
SH
  chmod +x "$root/tests/vendor/bats-core/bin/bats"
  echo "$root"
}

@test "tests/run runs its bats under the heavy-run lock, and waits for another holder" {
  root=$(fake_suite)
  run -0 "$root/tests/run" bats
  [[ $(cat "$BATS_TEST_TMPDIR/bats") =~ ^held=1\ held\ by\ tests/run\ bats\ in\ "$root"\ \(pid\ [0-9]+\)\ since\  ]]
  rm "$BATS_TEST_TMPDIR/bats"
  hold first
  TEAM_HEAVY_WAIT_MINUTES=0 run -75 --separate-stderr "$root/tests/run" bats
  assert_contains "$stderr" "team-heavy: the heavy-run lock is held by first (pid "
  [[ ! -e $BATS_TEST_TMPDIR/bats ]]
  # Under a run already, it runs at once.
  TEAM_HEAVY_HELD=1 run -0 "$root/tests/run" bats
  assert_contains "$(cat "$BATS_TEST_TMPDIR/bats")" "held=1 held by first"
}

# fake_suite as a git checkout tagged base, with a shellcheck stub that logs TEAM_HEAVY_HELD and the
# lock's status to $BATS_TEST_TMPDIR/shellcheck; prints the root.
shellcheck_suite() {
  local root
  root=$(fake_suite)
  # shell_scripts looks in all four of these.
  mkdir "$root/servers" "$root/toolkits"
  link_shared tests-shellcheck-passes "$REPO_ROOT/tests/shellcheck-passes" "$root/tests/shellcheck-passes"
  git -C "${root:?}" init -q
  git -C "${root:?}" add -A
  git -C "${root:?}" commit -qm base
  git -C "${root:?}" tag base
  stub_command shellcheck
  cat >"$STUB_FIXTURES/shellcheck.sh" <<SH
if [[ \$1 == --version ]]; then echo 'version: 9.9.9'; exit 0; fi
echo "held=\${TEAM_HEAVY_HELD:-unset} \$("$root/bin/team-heavy" status)" >>"$BATS_TEST_TMPDIR/shellcheck"
sleep 1
SH
  echo "$root"
}

@test "tests/run shellcheck of two scripts runs as a test run, and of three under the heavy-run lock" {
  as_macos
  local root checks=$BATS_TEST_TMPDIR/shellcheck name
  root=$(shellcheck_suite)
  # Each run checks every script it picks, whatever an earlier one passed.
  export CI=true
  for name in one two; do echo '#!/usr/bin/env bash' >"$root/tests/zz-$name.sh"; done
  run -0 "$root/tests/run" shellcheck --changed base
  assert_equal "$(sort -u "$checks")" "held=unset free"
  assert_equal "$(jq -r .kind "$COSTS")" test:agent-team:shellcheck
  # At level none nothing starts: the run ends with team-heavy's line and its status.
  rm "$checks"
  capacity_room $((16 * 1073741824)) none
  run -75 --separate-stderr "$root/tests/run" shellcheck --changed base
  assert_equal "$stderr" "team-heavy: no room for test:agent-team:shellcheck: the team is at level none: nothing starts; room comes when Daniel raises the level; report paused with this line"
  [[ ! -e $checks ]]
  # Inside a test run it asks nothing and writes no cost line.
  TEAM_RUN_ENTRY=- run -0 "$root/tests/run" shellcheck --changed base
  assert_equal "$(wc -l <"$checks")" 2
  assert_equal "$(wc -l <"$COSTS")" 1
  # Three wait for the lock, as a heavy run, level none holding them too.
  rm "$checks"
  echo '#!/usr/bin/env bash' >"$root/tests/zz-three.sh"
  capacity_room $((16 * 1073741824)) full
  run -0 "$root/tests/run" shellcheck --changed base
  assert_regex "$(sort -u "$checks")" "^held=1 held by tests/run shellcheck --changed base in $root "
  assert_equal "$(tail -n 1 "$COSTS" | jq -r .kind)" heavy:tests-run-shellcheck
}

# fake_suite with a second file, two.bats, whose bats stub logs to $BATS_TEST_TMPDIR/at-once how
# many of the two files ran at once: each waits up to 2 seconds for the other to start.
two_file_suite() {
  local root
  root=$(fake_suite)
  touch "$root/tests/two.bats"
  cat >"$root/tests/vendor/bats-core/bin/bats" <<SH
#!/usr/bin/env bash
running=$BATS_TEST_TMPDIR/running
mkdir -p "\$running"
touch "\$running/\$\$"
for _ in {1..40}; do
  [[ \$(find "\$running" -type f | wc -l) -lt 2 ]] || break
  sleep 0.05
done
find "\$running" -type f | wc -l >>"$BATS_TEST_TMPDIR/at-once"
sleep 0.3
rm "\$running/\$\$"
echo "ok 1 one"
SH
  echo "$root"
}

# The most files the last two_file_suite run ran at once, which it then forgets.
most_at_once() {
  sort -n "$BATS_TEST_TMPDIR/at-once" | tail -n 1
  rm "$BATS_TEST_TMPDIR/at-once"
}

@test "tests/run runs TEAM_JOBS bats files at once, else team-capacity jobs' with a team home, else nproc's, and says it on its last line" {
  root=$(two_file_suite)
  TEAM_JOBS=2 run -0 "$root/tests/run" bats
  [[ ${lines[-1]} =~ ^tests/run\ bats:\ 0m\ 0[0-9]s,\ up\ to\ 2\ bats\ files\ at\ once$ ]]
  assert_equal "$(most_at_once)" 2
  TEAM_JOBS=1 run -0 "$root/tests/run" bats
  [[ ${lines[-1]} == *", up to 1 bats file at once" ]]
  assert_equal "$(most_at_once)" 1
  # With a team home, the floor of the level's CPU budget: minor's 30% of 12 cores.
  level=$TEAM_HOME/level.jsonl
  jq -cn '{ts: (now | floor | todate), mode: "manual", level: "minor", by: "Daniel", machine: "home-pc"}' >"$level"
  TEAM_READING_CPUS=12 run -0 "$root/tests/run" bats
  [[ ${lines[-1]} == *", up to 3 bats files at once" ]]
  # With none, as on CI or a fresh clone, nproc's.
  run -0 env -u TEAM_HOME TEAM_READING_CPUS=12 "$root/tests/run" bats
  [[ ${lines[-1]} == *", up to $(nproc) bats file$( (($(nproc) == 1)) || echo s) at once" ]]
  # A TEAM_JOBS that is no count is refused before anything runs.
  rm -f "$BATS_TEST_TMPDIR/at-once"
  for jobs in 0 three -1; do
    TEAM_JOBS=$jobs run -1 --separate-stderr "$root/tests/run" bats
    assert_equal "$stderr" "run: TEAM_JOBS is the count of scripts, bats files or cargo jobs to run at once, a whole number above 0, not '$jobs'"
  done
  [[ ! -e $BATS_TEST_TMPDIR/at-once ]]
}

# The cost lines team-heavy wrote, as [kind, peak_bytes, cpu_seconds] one per line.
costs() {
  jq -c '[.kind, .peak_bytes, .cpu_seconds]' "$COSTS"
}

# Daniel's zone: the holder line's time is their wall time with their zone's offset, UTC's on a bad
# zone.json.
@test "the holder line's time is the wall time in Daniel's zone, and UTC's when zone.json is bad" {
  local epoch at
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  epoch=$(date +%s)
  hold first
  run_bin -0 team-heavy status
  [[ $output =~ ^held\ by\ first\ \(pid\ [0-9]+\)\ since\ ([0-9-]{10}\ [0-9:]{8})\ \+1400$ ]]
  # Read back at the zone's offset, the time is that of the run.
  at=$(date -d "${BASH_REMATCH[1]} +1400" +%s)
  ((at >= epoch && at <= $(date +%s)))
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  rm "$BATS_TEST_TMPDIR/held" "$BATS_TEST_TMPDIR/release"

  printf 'not json\n' >"$TEAM_HOME/zone.json"
  hold second
  run_bin -0 team-heavy status
  [[ $output =~ ^held\ by\ second\ \(pid\ [0-9]+\)\ since\ [0-9-]{10}\ [0-9:]{8}\ \+0000$ ]]
}

@test "the holder line names the task when AGENT_TEAM_TASK is set, and a holder of Conventioner's form is still a holder" {
  AGENT_TEAM_TASK=T7 hold first
  run_bin -0 team-heavy status
  [[ $output =~ ^held\ by\ first\ \(pid\ [0-9]+,\ T7\)\ since\ [0-9-]{10}\ [0-9:]{8}\ [+-][0-9]{4}$ ]]
  touch "$BATS_TEST_TMPDIR/release"
  wait_background

  # Conventioner's scripts/e2e-lock.sh: "<who> since <time>", on the same file.
  exec {held}<>"$HOME/.local/state/agent-team/heavy.lock"
  flock -x "$held"
  echo "e2e conventioner since 2026-11-01 10:00:00 +0000" >"$HOME/.local/state/agent-team/heavy.lock"
  run_bin -0 team-heavy status
  assert_equal "$output" "held by e2e conventioner since 2026-11-01 10:00:00 +0000"
  run_bin -0 team-heavy stop
  assert_equal "$output" "nothing to stop: the heavy-run lock is held by e2e conventioner since 2026-11-01 10:00:00 +0000, not a team-heavy run"
  exec {held}<&-
}

@test "on Linux a run goes through systemd-run in its task's scope and slice, and its scope's working set and CPU are its cost" {
  fake_scopes 3221225472 12500000000
  cd "$HOME"
  AGENT_TEAM_TASK=T7 run_bin -3 --separate-stderr team-heavy run --kind tests-run -- bash -c 'echo "ran held=$TEAM_HEAVY_HELD"; exit 3'
  assert_equal "$output" "ran held=1"
  assert_equal "$stderr" ""
  call=$(stub_calls systemd-run)
  assert_equal "$(jq -c '.[0:4], .[5:9]' <<<"$call")" '["--user","--scope","--collect","--quiet"]'$'\n''["--slice","agent-team-T7.slice","-p","TimeoutStopSec=10"]'
  [[ $(jq -r '.[4]' <<<"$call") =~ ^--unit=agent-team-heavy-[0-9]+\.scope$ ]]
  assert_equal "$(jq -r '.[9]' <<<"$call")" "--description=team-heavy: bash -c echo \"ran held=\$TEAM_HEAVY_HELD\"; exit 3 in ~"
  # The command reaches its shell as written: with expansion on, the default for a scope from
  # systemd 262, systemd-run empties each ${name} in it and reads $$ as $.
  assert_equal "$(jq -r '.[10]' <<<"$call")" --expand-environment=no
  assert_equal "$(costs)" '["heavy:tests-run",3221225472,12.5]'
  jq -e '(.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")) and (.seconds | type == "number")' "$COSTS"

  # Without a task, the team's slice; the kind is the label's first word.
  run_bin -0 team-heavy run --label "e2e of proj" -- true
  assert_equal "$(stub_calls systemd-run | sed -n 2p | jq -r '.[6]')" agent-team.slice
  assert_equal "$(costs | sed -n 2p)" '["heavy:e2e",3221225472,12.5]'
  # A command given by path is its file's name, so no path goes in the kind.
  run_bin -0 team-heavy run -- "$(type -P true)"
  assert_equal "$(costs | sed -n 3p)" '["heavy:true",3221225472,12.5]'
  run_bin -0 team-heavy status
  assert_equal "$output" free
  assert_equal "$(jq -r .measure "$COSTS" | sort -u)" footprint
}

@test "on Linux a run's peak is the highest working set its scope's samples saw, not its last" {
  # The first look reads 5 GiB in use, the last, as the command ends, 1 GiB; the page cache beside
  # them never counts.
  fake_scopes 5368709120 1000000000 1073741824
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- \
    bash -c 'for ((i = 0; i < 200; i++)); do [[ -e $0 ]] && exit 0; sleep 0.1; done; exit 1' "$BATS_TEST_TMPDIR/looked"
  assert_equal "$stderr" ""
  assert_equal "$(costs)" '["heavy:tests-run",5368709120,1]'
}

@test "on Linux a run's peak counts its scope's swap with its working set" {
  # The scope holds 3 GiB in use and 2 GiB swapped out: the run cost 5 GiB, not 3.
  SCOPE_SWAP=2147483648 fake_scopes 3221225472 1000000000
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- \
    bash -c 'for ((i = 0; i < 200; i++)); do [[ -e $0 ]] && exit 0; sleep 0.1; done; exit 1' "$BATS_TEST_TMPDIR/looked"
  assert_equal "$stderr" ""
  assert_equal "$(costs)" '["heavy:tests-run",5368709120,1]'
  assert_equal "$(jq -r .measure "$COSTS")" footprint
}

@test "on Linux a look still reading when the run ends keeps its sample" {
  # The first look reads 5 GiB a second after the command has seen it start and ended, so the run
  # ends while that look is in flight; the sample it reads is still the peak.
  fake_scopes 5368709120 1000000000 1073741824 1
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- \
    bash -c 'for ((i = 0; i < 200; i++)); do [[ -e $0 ]] && exit 0; sleep 0.1; done; exit 1' "$BATS_TEST_TMPDIR/looked"
  assert_equal "$stderr" ""
  assert_equal "$(costs)" '["heavy:tests-run",5368709120,1]'
}

@test "on Linux without a user manager or a scope, a run goes in a process group of its own, says so once, and its sampled peak is its cost" {
  stub_command uname
  stub_reply uname Linux
  # The sandbox's systemctl has no fixture, so the user manager does not answer.
  run_bin -0 --separate-stderr team-heavy run -- bash -c 'echo "$$ $(ps -o pgid= -p $$)"; sleep 1'
  read -r pid pgid <<<"$output"
  assert_equal "$pgid" "$pid"
  assert_equal "$stderr" "team-heavy: systemd's user manager does not answer, so this run has no scope: it runs in a process group of its own"
  assert_equal "$(stub_calls systemd-run)" ""
  jq -e '.kind == "heavy:bash" and .peak_bytes > 0 and (.cpu_seconds | type == "number")' "$COSTS"

  # A user manager that answers but will not start the scope: the same, said once.
  fake_scopes 1 1
  touch "$STUB_FIXTURES/systemd-run-refuse"
  run_bin -0 --separate-stderr team-heavy run --kind checks:proj -- bash -c 'echo "$$ $(ps -o pgid= -p $$)"; sleep 1'
  read -r pid pgid <<<"$output"
  assert_equal "$pgid" "$pid"
  assert_equal "$stderr" "Failed to start transient scope unit: Access denied"$'\n'"team-heavy: systemd-run could not start this run's scope (exit 1), so it runs in a process group of its own"
  assert_equal "$(jq -r .kind "$COSTS" | tail -n 1)" heavy:checks:proj
}

@test "on macOS a run goes in a process group of its own, saying nothing of it, and its sampled peak is its cost" {
  as_macos
  run_bin -4 --separate-stderr team-heavy run --kind tests-run -- bash -c 'echo "$$ $(ps -o pgid= -p $$)"; sleep 1; exit 4'
  read -r pid pgid <<<"$output"
  assert_equal "$pgid" "$pid"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls systemd-run)" ""
  jq -e '.kind == "heavy:tests-run" and .peak_bytes > 0' "$COSTS"
}

@test "a first look that reads no memory looks again soon, so a short run still leaves its sample" {
  as_macos
  # On macOS a process just forked can read as no memory; the first look reads that, every later one
  # the machine.
  local real_ps first_look=$BATS_TEST_TMPDIR/first-look
  real_ps=$(command -v ps)
  stub_command ps
  stub_script ps <<SH
if [[ \$1 == -A && \$* == *rss=* && ! -e "$first_look" ]]; then
  touch "$first_look"
  exit 0
fi
exec "$real_ps" "\$@"
SH
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- bash -c 'sleep 1'
  [[ -e $first_look ]]
  assert_equal "$stderr" ""
  jq -e '.kind == "heavy:tests-run" and .peak_bytes > 0' "$COSTS"
}

@test "with no scope a run's sample counts its whole process tree, a descendant in a process group of its own included" {
  as_macos
  # GNU timeout moves itself and its command into a group of their own, as tests/run's per-file
  # limit does; the hog there holds about 100 MB, its group's leader a few MB. Each look reads
  # nothing until the hog holds its memory, so the first that reads any sees it.
  local real_ps ready=$BATS_TEST_TMPDIR/ready hog=$BATS_TEST_TMPDIR/hog.sh
  real_ps=$(command -v ps)
  stub_command ps
  stub_script ps <<SH
if [[ \$1 == -A && \$* == *rss=* && ! -e "$ready" ]]; then exit 0; fi
exec "$real_ps" "\$@"
SH
  printf '%s\n' 'x=$(head -c 100000000 /dev/zero | tr "\0" a)' ': >"$1"' 'sleep 2' >"$hog"
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- bash -c 'timeout 60 bash "$0" "$1"; true' "$hog" "$ready"
  assert_equal "$stderr" ""
  jq -e '.kind == "heavy:tests-run" and .peak_bytes > 100000000' "$COSTS"
}

@test "on macOS each sample keeps the run's CPU so far, and its cost line names the run" {
  as_macos
  # Its leader has 2 minutes of CPU at the first look and 10 seconds at each later one, as a tree
  # whose processes have ended: the highest stands. Every other process has none.
  local real_ps looks=$BATS_TEST_TMPDIR/looks
  real_ps=$(command -v ps)
  stub_command ps
  stub_script ps <<SH
if [[ \$* != *pgid=*time=* ]]; then exec "$real_ps" "\$@"; fi
time=2:00.00
[[ ! -e "$looks" ]] || time=0:10.00
echo >>"$looks"
"$real_ps" "\$@" | awk -v t="\$time" '{ \$5 = \$1 == \$3 ? t : "0:00.00"; print }'
SH
  # shellcheck disable=SC2016 # expanded by the run's bash
  run_bin -0 --separate-stderr team-heavy run --kind tests-run -- bash -c '
    for _ in {1..100}; do
      [[ ! -e $0/looks ]] || (($(wc -l <"$0/looks") < 3)) || break
      sleep 0.2
    done
    echo "$TEAM_RUN_ENTRY" >"$0/id"
    "$1/bin/team-heavy" runs --json >"$0/listed"' "$BATS_TEST_TMPDIR" "$REPO_ROOT"
  assert_equal "$(jq '.runs[0].cpu_seconds' "$BATS_TEST_TMPDIR/listed")" 120
  assert_equal "$(jq -r .run "$COSTS")" "$(cat "$BATS_TEST_TMPDIR/id")"
}

@test "a cost sample that cannot be written is a line on stderr and the run's status stands" {
  as_macos
  # No team home, so no admission needs the state directory either.
  rm -r "${HOME:?}/.local/state/agent-team/capacity"
  touch "$HOME/.local/state/agent-team/capacity"
  run -5 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/team-heavy" run -- bash -c 'sleep 1; exit 5'
  assert_contains "$stderr" "team-heavy: could not write the cost sample to ~/.local/state/agent-team/capacity/costs.jsonl"
}

# A run's command, run with the allowance record's path and an exit status: the allowance empties as
# it starts, the record written as the level step leaves it then, and it ends 2 seconds later with
# that status.
# shellcheck disable=SC2016 # expanded by the run's bash
EMPTIES='mkdir -p "${0%/*}"
  jq -cn "{burst: {on: false, base_since: (now | floor | todate), base_seconds: 0}}" >"$0"; sleep 2; exit "$1"'

@test "on Linux a run that fails after the limit was the CPU base ends with how long it was slowed, which its cost line holds too" {
  local record=$HOME/.local/state/agent-team/level/allowance.json
  fake_scopes 1 1
  settings '{"base_cores": 4}'
  run_bin -7 --separate-stderr team-heavy run --kind tests-run -- bash -c "$EMPTIES" "$record" 7
  assert_equal "$stderr" "team-heavy: this run was slowed for 1 of its 1 minute, since the allowance was empty: a time limit in it may be what failed, so run it again before you read it as a broken test"
  jq -e '.slowed >= 1 and .slowed <= .seconds' "$COSTS"
}

@test "on Linux a run that fails after the host's limit held it to the base says that, not that the allowance was empty" {
  local record=$HOME/.local/state/agent-team/level/allowance.json
  fake_scopes 1 1
  settings '{"base_cores": 4}'
  # shellcheck disable=SC2016 # expanded by the run's bash
  run_bin -7 --separate-stderr team-heavy run --kind tests-run -- bash -c 'mkdir -p "${0%/*}"
    jq -cn "(now | floor | todate) as \$now | {limited: \$now, burst: {on: false, base_since: \$now, base_seconds: 0}}" >"$0"
    sleep 2; exit 7' "$record"
  local said="team-heavy: this run was slowed for 1 of its 1 minute, since the host limited this machine: a time limit in it may be what failed, so run it again before you read it as a broken test"
  assert_equal "$stderr" "$said"

  # A limit lifted while the run was still going is what slowed it all the same.
  rm "$record"
  # shellcheck disable=SC2016 # expanded by the run's bash
  run_bin -7 --separate-stderr team-heavy run --kind tests-run -- bash -c 'sleep 2
    jq -cn "(now | floor | todate) as \$now | {limited: null, episode: {lifted: \$now}, burst: {on: true, base_since: null, base_seconds: 1}}" >"$0"
    exit 7' "$record"
  assert_equal "$stderr" "$said"
}

@test "on Linux a slowed run that passed, or ended with 75, has no slowed line, and its cost line holds the seconds" {
  local record=$HOME/.local/state/agent-team/level/allowance.json status
  fake_scopes 1 1
  settings '{"base_cores": 4}'
  for status in 0 75; do
    rm -f "$record"
    run_bin "-$status" --separate-stderr team-heavy run --kind tests-run -- bash -c "$EMPTIES" "$record" "$status"
    assert_equal "$stderr" ""
  done
  jq -se 'length == 2 and all(.slowed >= 1)' "$COSTS"
}

@test "on Linux a run that fails with the limit at the CPU ceiling for its whole length says nothing of it, nor does one with no base_cores" {
  local record=$HOME/.local/state/agent-team/level/allowance.json
  fake_scopes 1 1
  mkdir -p "${record%/*}"
  settings '{"base_cores": 4}'
  # Time the limit was the base before the run is not the run's.
  echo '{"burst": {"on": true, "base_since": null, "base_seconds": 500}}' >"$record"
  run_bin -7 --separate-stderr team-heavy run --kind tests-run -- sh -c 'sleep 1; exit 7'
  assert_equal "$stderr" ""
  settings '{}'
  rm "$record"
  run_bin -7 --separate-stderr team-heavy run --kind tests-run -- bash -c "$EMPTIES" "$record" 7
  assert_equal "$stderr" ""
  jq -se 'length == 2 and all(has("slowed") | not)' "$COSTS"
}

@test "the slowed line gives the slowed and the whole minutes of the run" {
  run jq -rn -L "$REPO_ROOT/bin/lib" 'include "capacity"; include "stack"; slowed_line(840; 1200; false)'
  assert_equal "$output" "this run was slowed for 14 of its 20 minutes, since the allowance was empty: a time limit in it may be what failed, so run it again before you read it as a broken test"
}

# Start a run for task <task> in the background whose command starts a sleep child, then holds
# until stopped, or until teardown's release after a failure, and return once it runs: its pid and
# its child's are in $BATS_TEST_TMPDIR/cmd and child, its stderr in run.err and its exit status,
# once it ends, in run.rc. With <ignore> set, the command and its child ignore TERM.
stoppable() {
  local trap=''
  [[ -z ${2:-} ]] || trap="trap '' TERM;"
  (
    rc=0
    AGENT_TEAM_TASK=$1 "$REPO_ROOT/bin/team-heavy" run --label "suite of $1" -- bash -c "$trap"'
      sleep 300 & echo $! >"$0/child"
      echo $$ >"$0/cmd"
      for _ in {1..6000}; do [[ ! -e $0/release ]] || { kill -KILL $!; break; }; sleep 0.1; done' \
      "$BATS_TEST_TMPDIR" >/dev/null 2>"$BATS_TEST_TMPDIR/run.err" 3>&- || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/run.rc"
  ) 3>&- &
  started
  wait_for "$BATS_TEST_TMPDIR/cmd"
}

# Succeed when no process <pid>... is left.
gone() {
  local pid
  for pid; do ! kill -0 "$pid" 2>/dev/null || return 1; done
}

@test "stop --task ends its task's run whole, leaves another task's alone, and says nothing to stop when nothing runs" {
  run_bin -0 team-heavy stop
  assert_equal "$output" "nothing to stop"
  stoppable T7
  cmd=$(cat "$BATS_TEST_TMPDIR/cmd") child=$(cat "$BATS_TEST_TMPDIR/child")
  run_bin -0 team-heavy stop --task T8
  assert_equal "$output" "nothing to stop for T8"
  kill -0 "$cmd" "$child"

  run_bin -0 team-heavy stop --task T7
  assert_equal "$output" "stopped 1 run(s) of T7: suite of T7"
  gone "$cmd" "$child"
  wait_for "$BATS_TEST_TMPDIR/run.rc"
  [[ $(cat "$BATS_TEST_TMPDIR/run.rc") != 0 ]]
  assert_contains "$(cat "$BATS_TEST_TMPDIR/run.err")" "team-heavy: the run was stopped, so it leaves no cost sample"
  # Stopped, its entry is removed.
  assert_equal "$(entry_ids)" ""
  [[ ! -e $COSTS ]]
  run_bin -0 team-heavy status
  assert_equal "$output" free
  run_bin -0 team-heavy stop --task T7
  assert_equal "$output" "nothing to stop for T7"
}

@test "stop returns once its run ends, even when a queued run takes the lock first" {
  local round queued i
  for round in 1 2 3 4 5 6 7 8; do
    rm -f "$BATS_TEST_TMPDIR"/{cmd,child,run.rc,run.err,queued.err,queued.rc,queued.held}
    stoppable T7
    (
      rc=0
      AGENT_TEAM_TASK=T8 "$REPO_ROOT/bin/team-heavy" run --wait 5 --label "queued of T8" -- bash -c '
        touch "$0/queued.held"; sleep 60' "$BATS_TEST_TMPDIR" >/dev/null 2>"$BATS_TEST_TMPDIR/queued.err" 3>&- || rc=$?
      echo "$rc" >"$BATS_TEST_TMPDIR/queued.rc"
    ) 3>&- &
    queued=$!
    for ((i = 0; i < 200; i++)); do
      ! grep -q waiting "$BATS_TEST_TMPDIR/queued.err" 2>/dev/null || break
      sleep 0.1
    done
    assert_contains "$(cat "$BATS_TEST_TMPDIR/queued.err")" "waiting up to 5 minutes for the heavy-run lock"
    SECONDS=0
    run_bin -0 team-heavy stop --task T7
    assert_equal "$output" "stopped 1 run(s) of T7: suite of T7"
    ((SECONDS < 10)) || { echo "round $round: stop took $SECONDS s" && return 1; }
    wait_for "$BATS_TEST_TMPDIR/queued.held"
    run_bin -0 team-heavy status
    [[ $output =~ ^held\ by\ queued\ of\ T8\ \(pid\ [0-9]+,\ T8\)\  ]]
    run_bin -0 team-heavy stop --task T8
    wait "$queued" || true
  done
}

@test "stop kills a run that ignores TERM after the wait, and stops its scope on Linux" {
  fake_scopes 1 1
  export TEAM_HEAVY_KILL_SECONDS=1
  stoppable T7 ignore
  cmd=$(cat "$BATS_TEST_TMPDIR/cmd") child=$(cat "$BATS_TEST_TMPDIR/child")
  run_bin -0 team-heavy stop
  [[ $output =~ ^stopped\ suite\ of\ T7\  ]]
  gone "$cmd" "$child"
  [[ $(stub_calls systemctl | jq -c 'select(.[1] == "stop")') =~ ^\[\"--user\",\"stop\",\"agent-team-heavy-[0-9]+\.scope\"\]$ ]]
}

# Run a command under team-heavy and send team-heavy a TERM as it reaches its <nth> command <at>,
# from a DEBUG trap, so the signal lands there every time; with <after>, once that file is there.
# The command writes its pid and its child's to $BATS_TEST_TMPDIR/pids, then holds until stopped,
# released or 20 seconds have passed; with <ignore> set, it and its child ignore TERM. Sets status
# to team-heavy's: term_at <at> <nth> <after> [<ignore>]
term_at() {
  local ignore_term=''
  [[ -z ${4:-} ]] || ignore_term="trap '' TERM;"
  rm -f "$BATS_TEST_TMPDIR"/{pids,sent}
  cat >"$BATS_TEST_TMPDIR/term-at" <<'SH'
send_term() {
  [[ ! -e $TERM_SENT && $BASH_COMMAND == "$TERM_AT" ]] && ((++seen == TERM_NTH)) || return 0
  : >"$TERM_SENT"
  local tries=0
  until [[ -z $TERM_AFTER || -e $TERM_AFTER ]] || ((++tries > 400)); do sleep 0.05; done
  kill -TERM "$$"
}
[[ $0 != */bin/team-heavy ]] || { seen=0 && set -T && trap send_term DEBUG; }
SH
  status=0
  TERM_AT=$1 TERM_NTH=$2 TERM_AFTER=$3 TERM_SENT=$BATS_TEST_TMPDIR/sent BASH_ENV=$BATS_TEST_TMPDIR/term-at \
    env --default-signal=TERM "$REPO_ROOT/bin/team-heavy" run -- bash -c "$ignore_term"'
      sleep 30 & echo "$$ $!" >"$0/pids.part" && mv "$0/pids.part" "$0/pids"
      for ((i = 0; i < 200; i++)); do [[ ! -e $0/release ]] || break; sleep 0.1; done
      kill -KILL $!' "$BATS_TEST_TMPDIR" >/dev/null 2>"$BATS_TEST_TMPDIR/run.err" 3>&- || status=$?
  [[ -e $BATS_TEST_TMPDIR/sent ]]
}

# Succeed once term_at's command and its child are gone, waiting up to 5 seconds.
command_gone() {
  local i pids
  read -ra pids <"$BATS_TEST_TMPDIR/pids"
  for ((i = 0; i < 50; i++)); do
    ! gone "${pids[@]}" || return 0
    sleep 0.1
  done
  echo "command_gone: ${pids[*]} still run" >&2
  return 1
}

@test "a TERM that lands after the command's start and before team-heavy holds its pid ends the command, and its scope" {
  local started=$BATS_TEST_TMPDIR/pids
  # With no scope: the sandbox's user manager does not answer.
  term_at 'child=$!' 1 "$started"
  command_gone
  assert_equal "$status" 143
  # In a scope.
  fake_scopes 1 1
  term_at 'child=$!' 1 "$started"
  command_gone
  assert_equal "$status" 143
  [[ $(stub_calls systemctl | jq -c 'select(.[1] == "stop")') =~ ^\[\"--user\",\"stop\",\"agent-team-heavy-[0-9]+\.scope\"\]$ ]]
  # In the process group a refused scope falls back to, whose start is the second.
  touch "$STUB_FIXTURES/systemd-run-refuse"
  term_at 'child=$!' 2 "$started"
  command_gone
  assert_equal "$status" 143
}

@test "a run whose scope was never read, its scope's shell killed, ends with its command's status and no cost sample" {
  fake_scopes 1 1
  rm -r "${TEAM_CGROUP_ROOT:?}/sys/fs/cgroup"/heavy-*.scope
  # shellcheck disable=SC2016 # expanded by the command's shell
  run_bin -137 --separate-stderr team-heavy run -- bash -c 'kill -KILL "$PPID"'
  assert_contains "$stderr" "the run's scope was never read, so it leaves no cost sample"
}

@test "a TERM that lands as team-heavy is about to wait still KILLs a command that ignores it" {
  TEAM_HEAVY_KILL_SECONDS=1 term_at 'wait "$child"' 1 "$BATS_TEST_TMPDIR/pids" ignore
  command_gone
  assert_equal "$status" 137
}

@test "a TERM that lands while a refused scope falls back to a process group starts no command" {
  fake_scopes 1 1
  touch "$STUB_FIXTURES/systemd-run-refuse"
  # In the fallback, then before it is chosen.
  local at
  for at in 'rm -f "$tmp/peak"' '[[ ! -e $started ]]'; do
    term_at "$at" 1 ''
    assert_equal "$status" 143
    [[ ! -e $BATS_TEST_TMPDIR/pids ]]
    assert_contains "$(cat "$BATS_TEST_TMPDIR/run.err")" "the run was stopped before its command started"
  done
}

@test "a second TERM to team-heavy's process group does not end it before the command it stops" {
  local pid status=0 i real_ps
  # procps's ps takes a TERM it inherits as ignored: its first listing of the command's group ends
  # as if one had reached it.
  real_ps=$(type -P ps)
  stub_command ps
  stub_script ps <<SH
if [[ \$* == '-A -o pgid= -o stat=' && ! -e "$BATS_TEST_TMPDIR/ps-ended" ]]; then
  : >"$BATS_TEST_TMPDIR/ps-ended"
  exit 143
fi
exec "$real_ps" "\$@"
SH
  # Job control gives team-heavy a group of its own, as a terminal does.
  set -m
  TEAM_HEAVY_KILL_SECONDS=2 env --default-signal=TERM "$REPO_ROOT/bin/team-heavy" run -- bash -c '
    trap "" TERM
    sleep 30 & echo "$$ $!" >"$0/pids.part" && mv "$0/pids.part" "$0/pids"
    wait' "$BATS_TEST_TMPDIR" >/dev/null 2>"$BATS_TEST_TMPDIR/run.err" 3>&- &
  pid=$!
  started
  set +m
  wait_for "$BATS_TEST_TMPDIR/pids"
  for ((i = 0; i < 50; i++)); do
    kill -TERM -- "-${pid:?}" 2>/dev/null || break
    sleep 0.2
  done
  wait "$pid" || status=$?
  [[ -e $BATS_TEST_TMPDIR/ps-ended ]]
  command_gone
  assert_equal "$status" 137
  assert_contains "$(cat "$BATS_TEST_TMPDIR/run.err")" "the run was stopped, so it leaves no cost sample"
}

@test "stop refuses a malformed command line" {
  run_bin -2 team-heavy stop --task
  run_bin -2 team-heavy stop --task 7
  run_bin -2 team-heavy stop now
  run_bin -2 team-heavy run --kind '' -- true
}

@test "a finished tests/run bats leaves a heavy:tests-run-bats cost, which team-capacity costs learns from its fifth" {
  as_macos
  export FAKE_BATS_SECONDS=1
  root=$(fake_suite)
  run -0 "$root/tests/run" bats
  assert_equal "$(jq -r .kind "$COSTS")" heavy:tests-run-bats
  run_bin -0 team-capacity costs
  assert_contains "$output" "heavy:tests-run-bats: 5.0 GiB, the seed: heavy_gib 5 GiB, its default (1 sample of 5)"
  for _ in 1 2 3 4; do run -0 "$root/tests/run" bats; done
  run_bin -0 team-capacity costs
  [[ $(grep '^heavy:tests-run-bats' <<<"$output") =~ ^heavy:tests-run-bats:\ [0-9.]+\ GiB,\ learned\ from\ 5\ samples, ]]
}

# A heavy run's admission: its run table entry, the pass over the table and the heavy-run lock.

@test "a heavy run's first asking with room is admitted at once, its entry carrying that admission's estimate, and admitted.json holds none of it" {
  export TEAM_HEAVY_RECHECK_SECONDS=600
  # A wait of nothing still has time for its one asking.
  AGENT_TEAM_TASK=T7 run_bin -0 --separate-stderr team-heavy run --wait 0 --kind tests-run -- \
    "$REPO_ROOT/bin/team-heavy" runs --json
  assert_equal "$(jq -c '.runs | map([.kind, .seed_kind, .task, .state, .asked, .estimate_bytes > 0])' <<<"$output")" \
    '[["heavy:tests-run",null,"T7","admitted",null,true]]'
  [[ $stderr != *"for room"* ]]
  [[ ! -e $ADMITTED ]]
  # So has a run at the default wait, admitted long before its next asking.
  run -0 --separate-stderr timeout 60 "$REPO_ROOT/bin/team-heavy" run -- echo at-once
  assert_equal "$output" at-once
  [[ $stderr != *"for room"* ]]
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  # Under a run already, and with no team home, it asks nothing.
  capacity_room $((16 * 1073741824)) none
  TEAM_HEAVY_HELD=1 run_bin -0 team-heavy run -- echo nested
  env -u TEAM_HOME "$REPO_ROOT/bin/team-heavy" run --wait 0 -- echo homeless >"$BATS_TEST_TMPDIR/out"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" homeless
}

@test "run --seed-kind writes its kind to the entry, as a heavy run's, and takes one word" {
  run_bin -0 --separate-stderr team-heavy run --kind tests-run-shellcheck --seed-kind tests-run -- \
    "$REPO_ROOT/bin/team-heavy" runs --json
  assert_equal "$(jq -c '.runs | map([.kind, .seed_kind])' <<<"$output")" '[["heavy:tests-run-shellcheck","heavy:tests-run"]]'
  run_bin -2 team-heavy run --seed-kind 'two words' -- true
  assert_contains "$output" "--seed-kind takes one word"
  run_bin -2 team-heavy test --seed-kind tests-run -- true
}

@test "with no room a run lets the lock go, its entry waiting from its first asking, says once why it waits, and runs when room comes" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  local asked fd
  capacity_room $((16 * 1073741824)) none
  start_heavy suite --wait 1 --kind tests-run
  wait_line "$BATS_TEST_TMPDIR/suite.err" 'waiting up to'
  wait_free
  wait_runs '.runs[0] | .state == "waiting" and .asked != null'
  asked=$(runs '.runs[0].asked')
  # Queued while another holds the lock, its first asking's time kept, then and at its next asking.
  exec {fd}<>"$HOME/.local/state/agent-team/heavy.lock"
  flock -w 20 -x "$fd"
  wait_runs '.runs[0].state == "queued"'
  assert_equal "$(runs '.runs[0].asked')" "$asked"
  sleep 1.1
  exec {fd}>&-
  wait_runs '.runs[0].state == "waiting"'
  assert_equal "$(runs '.runs[0].asked')" "$asked"
  [[ ! -e $BATS_TEST_TMPDIR/suite.held ]]
  capacity_room $((16 * 1073741824)) full
  wait_for "$BATS_TEST_TMPDIR/suite.held"
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/suite.rc")" 0
  assert_equal "$(grep -c 'no room' "$BATS_TEST_TMPDIR/suite.err")" 1
  assert_equal "$(head -n 1 "$BATS_TEST_TMPDIR/suite.err")" \
    "team-heavy: waiting up to 1 minutes for room: no room for heavy:tests-run: the team is at level none: nothing starts; room comes when Daniel raises the level; if this call moves to the background it goes on waiting there: do not start it again"
  assert_equal "$(grep -cE '^team-heavy: started after waiting [0-9]+ s for room$' "$BATS_TEST_TMPDIR/suite.err")" 1
}

@test "a run's entry is removed at its end, when its command fails too, and its temporary directory goes" {
  local tmp=$BATS_TEST_TMPDIR/heavy-tmp
  mkdir "$tmp"
  TMPDIR=$tmp run_bin -0 team-heavy run --kind tests-run -- true
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  TMPDIR=$tmp run_bin -3 team-heavy run --kind tests-run -- \
    bash -c '"$0/bin/team-heavy" runs --json | jq -e ".runs | length == 1" >/dev/null && exit 3' "$REPO_ROOT"
  # Only the last pass's file is left in the table.
  assert_equal "$(entry_ids)" ""
  assert_equal "$(ls -A "$tmp")" ""
  [[ ! -e $ADMITTED ]]
}

@test "a run whose wait for room runs out exits 75 with the reason and runs nothing" {
  # A measured kind over the room there is: 30 GiB peaks, so it is held at 33 GiB.
  learns_cores heavy:tests-run 1 30
  local why='no room for heavy:tests-run: it needs 33\.0 GiB, and [0-9.]+ GiB is free for runs now: [^'$'\n'']*'
  run_bin -75 --separate-stderr team-heavy run --wait 0 --kind tests-run -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$stderr" "^team-heavy: $why\$"
  # The wait outlasts the first admission, seconds on a loaded machine: one that does not says no
  # "waiting" line, only the refusal.
  TEAM_HEAVY_RECHECK_SECONDS=1 run_bin -75 --separate-stderr team-heavy run --wait 0.25 --kind tests-run -- touch "$BATS_TEST_TMPDIR/ran"
  local moved='; if this call moves to the background it goes on waiting there: do not start it again'
  assert_regex "$stderr" "^team-heavy: waiting up to 0\.25 minutes for room: $why$moved"$'\n'"team-heavy: still no room after 0\.25 minutes: $why\$"
  # A wait of 2 seconds ends the same way, and leaves no entry.
  run_bin -75 --separate-stderr team-heavy run --wait 0.03 --kind tests-run -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$stderr" "$why\$"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  run_bin -0 team-heavy status
  assert_equal "$output" free
  # An admission that fails otherwise fails the run.
  settings '{"heavy_gib": 0}'
  run_bin -1 --separate-stderr team-heavy run --kind tests-run -- touch "$BATS_TEST_TMPDIR/ran"
  assert_equal "$stderr" "team-heavy: team-capacity admit failed for heavy:tests-run (exit 1): team-capacity: $HOME/.config/agent-team/capacity.json: heavy_gib must be a number above 0, not 0"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a heavy run whose size is not known yet starts alone at the room there is, where its seed would never fit" {
  # 1.9 GiB free for runs, less than the 5 GiB seed (heavy_gib) of a heavy run of an unmeasured
  # kind.
  available 6186598
  # The command lists the run it is, then lives long enough for its memory to be sampled.
  run_bin -0 --separate-stderr team-heavy run --wait 0 --kind tests-run-shellcheck -- \
    bash -c '"$0" runs --json; sleep 1' "$REPO_ROOT/bin/team-heavy"
  assert_equal "$(jq -c '.runs | map([.state, (.estimate_bytes / 1073741824 * 10 | round / 10)])' <<<"$output")" \
    '[["admitted",1.9]]'
  local said='the size of a heavy:tests-run-shellcheck run is not known yet, so it starts alone'
  assert_contains "$stderr" "team-heavy: $said, held at the 1.9 GiB free for runs"
  # Its cost line is what its kind's size is learned from.
  assert_equal "$(jq -r .kind "$COSTS")" heavy:tests-run-shellcheck
}

@test "a heavy run that waits for room is held in a pass a test run asks, so the test run gets the room left, and is admitted at its next asking" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  settings '{"heavy_gib": 2, "test_gib": 1.5}'
  # The heavy run's team-capacity, which makes each of its askings wait while ask-later is missing
  # once stop-asking is there.
  stub_capacity <<EOF
if [[ \$2 == --entry && -e $BATS_TEST_TMPDIR/stop-asking && \$(jq -r .exclusive "$RUNS/\$3/entry.json") == true ]]; then
  touch "$BATS_TEST_TMPDIR/stopped"
  for ((i = 0; i < 600; i++)); do [[ ! -e $BATS_TEST_TMPDIR/ask-later ]] || break; sleep 0.1; done
fi
exec "$REPO_ROOT/bin/team-capacity" "\$@"
EOF
  # Nothing free for runs, so the heavy run waits.
  available $((4 * 1048576))
  start_heavy suite
  wait_line "$BATS_TEST_TMPDIR/suite.err" 'waiting up to'
  touch "$BATS_TEST_TMPDIR/stop-asking"
  wait_for "$BATS_TEST_TMPDIR/stopped"
  # A second apart, so the heavy run has waited longer than the test run.
  sleep 1.1
  available $((7 * 1048576))
  start_test small
  wait_line "$BATS_TEST_TMPDIR/small.err" 'no room for test:small: it needs 1.5 GiB, and 1.0 GiB is free for runs now'
  [[ ! -e $BATS_TEST_TMPDIR/suite.held && ! -e $BATS_TEST_TMPDIR/small.held ]]
  touch "$BATS_TEST_TMPDIR/ask-later"
  wait_for "$BATS_TEST_TMPDIR/suite.held"
  [[ ! -e $BATS_TEST_TMPDIR/small.held ]]
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/suite.rc" "$BATS_TEST_TMPDIR/small.rc")" "0"$'\n'"0"
}

@test "a heavy run's first asking does not pass a test run that has waited over 120 seconds and fits the idle room, and starts after it" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  settings '{"heavy_gib": 0.25, "test_gib": 1.5}'
  # 2 GiB free for runs: room for one test run, and for the heavy run beside it.
  available $((6 * 1048576))
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  start_test second
  wait_line "$BATS_TEST_TMPDIR/second.err" 'waiting up to'
  waited_long second
  start_heavy suite
  wait_line "$BATS_TEST_TMPDIR/suite.err" 'no room for heavy:suite yet: it waits behind second (test:second), which has waited'
  [[ ! -e $BATS_TEST_TMPDIR/second.held && ! -e $BATS_TEST_TMPDIR/suite.held ]]
  touch "$BATS_TEST_TMPDIR/first.release"
  wait_for "$BATS_TEST_TMPDIR/suite.held"
  # Admitted before the heavy run was.
  assert_equal "$(runs '.runs | map(select(.label == "second"))[0].state')" '"admitted"'
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/second.rc" "$BATS_TEST_TMPDIR/suite.rc")" "0"$'\n'"0"
}

@test "a heavy run waiting for the lock is queued and takes no room" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  settings '{"heavy_gib": 1.5, "test_gib": 1.5}'
  # Room for one of the two.
  available $((6 * 1048576))
  mkdir -p "$HOME/.local/state/agent-team"
  # The lock is held by a process of its own, so no run started here inherits its descriptor.
  flock -w 20 -x "$HOME/.local/state/agent-team/heavy.lock" bash -c '
    touch "$0/locked"
    for _ in {1..600}; do [[ -e $0/unlock ]] && exit 0; sleep 0.1; done' "$BATS_TEST_TMPDIR" 3>&- &
  started
  wait_for "$BATS_TEST_TMPDIR/locked"
  start_heavy suite
  wait_runs '.runs[0].state == "queued"'
  start_test small
  wait_for "$BATS_TEST_TMPDIR/small.held"
  [[ $(cat "$BATS_TEST_TMPDIR/small.err") != *"for room"* ]]
  assert_equal "$(runs '.runs | map(select(.label == "suite"))[0] | [.state, .asked, .estimate_bytes]')" '["queued",null,null]'
  touch "$BATS_TEST_TMPDIR/unlock"
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/small.rc" "$BATS_TEST_TMPDIR/suite.rc")" "0"$'\n'"0"
}

@test "a heavy run of two minutes' wait that fits the idle room stops a test run behind it, which starts once the heavy run has" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  settings '{"heavy_gib": 1.5, "test_gib": 1}'
  # 2 GiB free for runs: with a test run live, 1 GiB, which the heavy run does not fit.
  available $((6 * 1048576))
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  start_heavy suite
  wait_line "$BATS_TEST_TMPDIR/suite.err" 'waiting up to'
  waited_long suite
  start_test second
  wait_line "$BATS_TEST_TMPDIR/second.err" 'no room for test:second yet: it waits behind suite (heavy:suite), which has waited'
  [[ ! -e $BATS_TEST_TMPDIR/second.held && ! -e $BATS_TEST_TMPDIR/suite.held ]]
  touch "$BATS_TEST_TMPDIR/first.release"
  wait_for "$BATS_TEST_TMPDIR/suite.held"
  [[ ! -e $BATS_TEST_TMPDIR/second.held ]]
  touch "$BATS_TEST_TMPDIR/suite.release"
  wait_for "$BATS_TEST_TMPDIR/second.held"
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/suite.rc" "$BATS_TEST_TMPDIR/second.rc")" "0"$'\n'"0"
}

# The run table (bin/lib/runs.sh).

# What `team-heavy runs --json` lists, through <jq filter>.
runs() {
  "$REPO_ROOT/bin/team-heavy" runs --json | jq -c "$1"
}

# Wait until <jq filter> holds of what `team-heavy runs --json` lists, up to 20 seconds.
wait_runs() {
  local i
  for ((i = 0; i < 200; i++)); do
    ! runs "$1" | grep -qx true || return 0
    sleep 0.1
  done
  echo "wait_runs: never $1: $(runs .)" >&2
  return 1
}

@test "a running heavy run is listed with its use, its times in Daniel's zone" {
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  run_bin -0 team-heavy runs --json
  assert_equal "$output" '{"schema":"team-heavy-runs/1","runs":[]}'
  AGENT_TEAM_ROLE=builder stoppable T7
  wait_runs '.runs[0].use > 0'

  assert_equal "$(runs '.runs[] | [.kind, .seed_kind, .exclusive, .task, .role, .label, .state, .estimate_bytes > 0, .asked]')" \
    '["heavy:suite",null,true,"T7","builder","suite of T7","admitted",true,null]'
  assert_equal "$(runs '.runs[0].pid')" "$(ps -o ppid= -p "$(cat "$BATS_TEST_TMPDIR/cmd")" | tr -d ' ')"
  assert_equal "$(runs '.runs[0] | .peak >= .use and all(.since, .admitted; test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))')" true
  local id
  id=$(runs '.runs[0].id' | tr -d '"')
  [[ $id =~ ^[0-9a-f]{12}$ ]]
  [[ -f $RUNS/$id/lock && -f $RUNS/$id/entry.json ]]
  [[ $(cat "$RUNS/$id/use") =~ ^[0-9]+\ [0-9]+\ [0-9]+$ ]]
  DANIEL_ZONE=Asia/Kolkata run_bin -0 team-heavy runs
  [[ $output =~ ^running\ heavy:suite\ \(pid\ [0-9]+,\ T7\)\ since\ [0-9-]{10}\ [0-9:]{8}\ \+0530:\ [0-9]+\.[0-9]\ GiB\ of\ 5\.0\ GiB$ ]] ||
    { echo "$output" && return 1; }

  run_bin -0 team-heavy stop
  wait_for "$BATS_TEST_TMPDIR/run.rc"
}

# Succeed once no process <pid>... is left, waiting up to 10 seconds.
wait_gone() {
  local i
  for ((i = 0; i < 100; i++)); do
    ! gone "$@" || return 0
    sleep 0.1
  done
  echo "wait_gone: $* still run" >&2
  return 1
}

@test "a run whose team-heavy got a KILL leaves no process of its command, and no entry, with a team home or none" {
  fake_scopes 1 1
  local home cmd child heavy
  for home in "$TEAM_HOME" ''; do
    [[ -n $home ]] || unset TEAM_HOME
    rm -f "$BATS_TEST_TMPDIR"/{cmd,child,looked,run.rc}
    TEAM_HEAVY_KILL_SECONDS=1 stoppable T7 ignore
    cmd=$(cat "$BATS_TEST_TMPDIR/cmd") child=$(cat "$BATS_TEST_TMPDIR/child")
    # team-heavy is the parent of the scope's shell, the command's parent; the table, read for the
    # PID, lists nothing with no team home.
    heavy=$(ps -o ppid= -p "$(ps -o ppid= -p "$cmd" | tr -d ' ')" | tr -d ' ')
    [[ -z $home ]] || assert_equal "$(runs '.runs[0].pid')" "$heavy"
    kill -KILL "$heavy"
    wait_gone "$cmd" "$child"
    wait_runs '.runs == []'
    assert_equal "$(entry_ids)" ""
  done
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] == "stop")' | wc -l | tr -d ' ')" 2
}

# Succeed once a process below <pid> has <text> in its arguments, waiting up to 20 seconds.
wait_below() {
  local i pid up
  for ((i = 0; i < 200; i++)); do
    for pid in $(own_pids); do
      [[ $(ps -o args= -p "$pid") == *"$2"* ]] || continue
      up=$(ps -o ppid= -p "$pid" | tr -d ' ')
      while ((up > 1)); do
        ((up != $1)) || return 0
        up=$(ps -o ppid= -p "$up" | tr -d ' ')
      done
    done
    sleep 0.1
  done
  echo "wait_below: nothing below $1 ran $2" >&2
  return 1
}

# Succeed when the heavy-run lock and the lock file <path> are free, or are within 5 seconds.
locks_free() {
  flock -w 5 -x "$HOME/.local/state/agent-team/heavy.lock" true && flock -w 5 -x "$1" true
}

@test "a run killed while it waits on capacity.lock frees its own locks at once" {
  local pid entry table
  capacity_room $((16 * 1073741824)) none
  TEAM_HEAVY_RECHECK_SECONDS=3 "$REPO_ROOT/bin/team-heavy" run -- true >/dev/null 2>&1 3>&- &
  pid=$!
  started
  wait_runs '.runs[0].state == "waiting"'
  entry=$RUNS/$(runs '.runs[0].id' | tr -d '"')/lock
  # Its next asking blocks on the table.
  wait_below "$pid" "sleep 3"
  exec {table}>>"$HOME/.local/state/agent-team/capacity.lock"
  flock "$table"
  wait_below "$pid" "flock -w 120"
  kill -KILL "$pid"
  locks_free "$entry"
  exec {table}>&-
}

@test "a run killed while it removes its entry frees its own locks at once" {
  local pid entry table
  "$REPO_ROOT/bin/team-heavy" run -- bash -c '
    for _ in {1..600}; do [[ -e $0/release ]] && break; sleep 0.1; done' "$BATS_TEST_TMPDIR" >/dev/null 2>&1 3>&- &
  pid=$!
  started
  wait_runs '.runs[0].state == "admitted"'
  entry=$RUNS/$(runs '.runs[0].id' | tr -d '"')/lock
  exec {table}>>"$HOME/.local/state/agent-team/capacity.lock"
  flock "$table"
  touch "$BATS_TEST_TMPDIR/release"
  wait_below "$pid" "flock -w 120"
  kill -KILL "$pid"
  locks_free "$entry"
  exec {table}>&-
}

@test "a run killed while team-capacity admit reads the machine frees its own locks at once" {
  local pid entry
  # No stored reading, so admit takes one, which needs a registry and waits on a meminfo nothing
  # has written yet.
  cp "$TESTS_DIR/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl" "$TEAM_MEMINFO"
  mkfifo "$TEAM_MEMINFO"
  "$REPO_ROOT/bin/team-heavy" run -- true >/dev/null 2>&1 3>&- &
  pid=$!
  wait_below "$pid" 'MemAvailable:'
  entry=$(echo "$RUNS"/*/lock)
  kill -KILL "$pid"
  locks_free "$entry"
  # Let the orphaned reading end.
  timeout 10 bash -c 'echo "MemTotal: 1 kB" >"$1"' _ "$TEAM_MEMINFO"
}

@test "a run whose team-heavy got a KILL has its scope stopped though its command's group emptied" {
  local cmd shell heavy i
  fake_scopes 1 1
  TEAM_HEAVY_KILL_SECONDS=1 stoppable T7
  cmd=$(cat "$BATS_TEST_TMPDIR/cmd")
  shell=$(ps -o ppid= -p "$cmd" | tr -d ' ')
  heavy=$(ps -o ppid= -p "$shell" | tr -d ' ')
  # What a scope holds outside that group, such as a timeout's command, lives on.
  kill -KILL -- "$heavy" "-$shell"
  for ((i = 0; i < 100; i++)); do
    ! stub_calls systemctl | jq -e 'select(.[1] == "stop")' >/dev/null || break
    sleep 0.1
  done
  ((i < 100)) || {
    echo "the scope was never stopped" >&2
    false
  }
}

@test "a run whose table stays locked for 2 minutes cannot make its entry, so it fails with exit 1" {
  # The wait for capacity.lock running out, as flock -w 120 ends after 2 minutes.
  fails_on_call flock 120
  run_bin -1 --separate-stderr team-heavy run -- true
  assert_contains "$stderr" "another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  assert_contains "$stderr" "could not make this run's entry in the run table"
}

@test "a run removes its own entry at every end: success, a failed command and a TERM" {
  run_bin -0 team-heavy run -- true
  assert_equal "$(entry_ids)" ""
  run_bin -3 team-heavy run -- bash -c 'exit 3'
  assert_equal "$(entry_ids)" ""
  stoppable T7
  kill -TERM "$(runs '.runs[0].pid')"
  wait_for "$BATS_TEST_TMPDIR/run.rc"
  wait_background
  assert_equal "$(entry_ids)" ""
}

@test "a run queued for the lock is listed so, and killed there it leaves no entry" {
  local pid
  hold first
  # The table keeps times to the second and lists one second's entries by id, so for one run to
  # be the older the second starts a second after the first.
  sleep 1
  "$REPO_ROOT/bin/team-heavy" run --label second -- true >/dev/null 2>&1 3>&- &
  pid=$!
  started
  wait_runs '[.runs[] | [.label, .state]] == [["first", "admitted"], ["second", "queued"]]'
  run_bin -0 team-heavy runs
  [[ ${lines[1]} =~ ^queued\ heavy:second\ \(pid\ $pid\)\ since\ [0-9-]{10}\ [0-9:]{8}\ \+0000:\ waited\ [0-9]+\ s$ ]] ||
    { echo "$output" && return 1; }
  kill -KILL "$pid"
  wait_runs '[.runs[].label] == ["first"]'
}

@test "a run waiting for room is listed so from the first time it asked, then as running" {
  capacity_room $((16 * 1073741824)) none
  TEAM_HEAVY_RECHECK_SECONDS=1 "$REPO_ROOT/bin/team-heavy" run --kind tests-run -- bash -c '
    for _ in {1..600}; do [[ -e $0/release ]] && break; sleep 0.1; done' "$BATS_TEST_TMPDIR" >/dev/null 2>&1 3>&- &
  started
  wait_runs '.runs[0] | .state == "waiting" and .asked != null and .admitted == null'
  local asked
  asked=$(runs '.runs[0].asked')
  run_bin -0 team-heavy runs
  [[ $output =~ ^waiting\ heavy:tests-run\ \(pid\ [0-9]+\)\ since\ [0-9-]{10}\ [0-9:]{8}\ \+0000:\ waited\ [0-9]+\ s$ ]] ||
    { echo "$output" && return 1; }
  capacity_room $((16 * 1073741824)) full
  wait_runs '.runs[0].state == "admitted"'
  assert_equal "$(runs '.runs[0].asked')" "$asked"
}

@test "a run's command has its entry's id in TEAM_RUN_ENTRY, its lock not held, and - with no team home" {
  run_bin -0 --separate-stderr team-heavy run -- bash -c 'echo "$TEAM_RUN_ENTRY"
    "$0" runs --json | jq -r ".runs[].id"
    find /proc/$$/fd -lname "*/capacity/runs/*" 2>/dev/null || true' "$REPO_ROOT/bin/team-heavy"
  [[ ${lines[0]} =~ ^[0-9a-f]{12}$ ]]
  assert_equal "$output" "${lines[0]}"$'\n'"${lines[0]}"
  env -u TEAM_HOME "$REPO_ROOT/bin/team-heavy" run -- bash -c 'echo "$TEAM_RUN_ENTRY"; "$0" runs' \
    "$REPO_ROOT/bin/team-heavy" >"$BATS_TEST_TMPDIR/out"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" $'-\nno run'
}

@test "a run whose entry cannot be made fails, and runs nothing" {
  mkdir -p "${RUNS%/*}"
  touch "$RUNS"
  run_bin -1 --separate-stderr team-heavy run -- touch "$BATS_TEST_TMPDIR/ran"
  assert_contains "$stderr" "team-heavy: could not make this run's entry in the run table, ~/.local/state/agent-team/capacity/runs"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a listing removes a directory with no lock, and skips a held entry.json that is no entry until its lock is free" {
  local bare=$RUNS/000000000000 held=$RUNS/111111111111 fd
  mkdir -p "$bare" "$held"
  echo '{}' >"$bare/entry.json"
  echo '{"kind": 7' >"$held/entry.json"
  exec {fd}>"$held/lock"
  flock -n "$fd"
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  [[ ! -e $bare && -d $held ]]

  # A held entry, with the estimate a later run records.
  jq -nc '{id: "111111111111", kind: "heavy:suite", seed_kind: null, exclusive: true, task: "T7", role: null,
    label: "l", pid: 42, since: "2026-12-22T14:05:10Z", asked: null, state: "admitted",
    estimate_bytes: 536870912, admitted: "2026-12-22T14:05:10Z"}' >"$held/entry.json"
  echo "322122547 400000000" >"$held/use"
  run_bin -0 team-heavy runs
  assert_equal "$output" "running heavy:suite (pid 42, T7) since 2026-12-22 14:05:10 +0000: 0.3 GiB of 0.5 GiB"
  assert_equal "$(runs '.runs[0] | [.use, .peak]')" '[322122547,400000000]'
  # A use file that is no use reads as none.
  echo junk >"$held/use"
  assert_equal "$(runs '.runs[0] | [.use, .peak]')" '[0,0]'

  exec {fd}>&-
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  [[ ! -e $held ]]
  run_bin -2 team-heavy runs --all
  run_bin -2 team-heavy runs --json more
}

# cleaned_by <path>: run <path>'s making (the function make_table) before each of team-heavy runs
# and team-capacity status --stored --json, which clean the run table as they read it, and print
# the commands that left <path> in place, each followed by a semicolon.
cleaned_by() {
  local listing words kept=''
  for listing in "team-heavy runs" "team-capacity status --stored --json"; do
    make_table
    read -ra words <<<"$listing"
    run_bin -0 "${words[@]}"
    [[ ! -e $1 ]] || kept+="$listing;"
  done
  echo "$kept"
}

@test "a listing removes no directory whose name is not an id's, with no lock or a free one" {
  make_table() {
    mkdir -p "$RUNS/keep" "$RUNS/free" "$RUNS/000000000000"
    touch "$RUNS/keep/file" "$RUNS/free/lock"
  }
  local kept
  kept=$(cleaned_by "$RUNS/keep/file")
  assert_equal "$kept" "team-heavy runs;team-capacity status --stored --json;"
  [[ -f $RUNS/free/lock && ! -e $RUNS/000000000000 ]]
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
}

@test "a listing removes nothing from a run table that is a link, an id's name included" {
  local own=$BATS_TEST_TMPDIR/own kept
  make_table() {
    mkdir -p "$own/keep" "$own/222222222222" "${RUNS%/*}"
    touch "$own/keep/file" "$own/222222222222/file"
    ln -sfn "$own" "$RUNS"
  }
  kept=$(cleaned_by "$own/keep/file")
  assert_equal "$kept" "team-heavy runs;team-capacity status --stored --json;"
  kept=$(cleaned_by "$own/222222222222/file")
  assert_equal "$kept" "team-heavy runs;team-capacity status --stored --json;"
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
}

# start_test <label> [<option>...]: start a test run in the background whose command adds <label>
# to $BATS_TEST_TMPDIR/order, makes $BATS_TEST_TMPDIR/<label>.held, and ends once
# $BATS_TEST_TMPDIR/<label>.release or $BATS_TEST_TMPDIR/release exists; the run's output goes to
# <label>.out and <label>.err there, and its exit status, once it ends, to <label>.rc.
start_test() {
  start_form test "$@"
}

# As start_test, a heavy run.
start_heavy() {
  start_form run "$@"
}

# start_form <test or run> <label> [<option>...]
start_form() {
  local form=$1 label=$2
  shift 2
  (
    rc=0
    "${CODE_CHECKOUT:-$REPO_ROOT}/bin/team-heavy" "$form" --label "$label" "$@" -- bash -c '
      echo "$1" >>"$0/order"
      touch "$0/$1.held"
      for _ in {1..600}; do [[ -e $0/release || -e $0/$1.release ]] && exit 0; sleep 0.1; done
      echo "$1: never released" >&2
      exit 1' "$BATS_TEST_TMPDIR" "$label" >"$BATS_TEST_TMPDIR/$label.out" 2>"$BATS_TEST_TMPDIR/$label.err" 3>&- || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/$label.rc"
  ) 3>&- &
  started
}

@test "two test runs hold their commands at once when memory allows, taking no heavy-run lock, each with an entry and a cost line of its kind" {
  fake_scopes 3221225472 12500000000
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  start_test second --kind bats
  wait_for "$BATS_TEST_TMPDIR/second.held"
  run_bin -0 team-heavy status
  assert_equal "$output" free
  assert_equal "$(runs '[.runs[] | [.label, .kind, .exclusive, .state, .asked == .since, .estimate_bytes > 0]] | sort')" \
    '[["first","test:first",false,"admitted",true,true],["second","test:bats",false,"admitted",true,true]]'
  # Admitted at its first asking, neither says it waits.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.err" "$BATS_TEST_TMPDIR/second.err")" ""
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc" "$BATS_TEST_TMPDIR/second.rc")" "0"$'\n'"0"
  assert_equal "$(jq -sc 'map(.kind) | sort' "$COSTS")" '["test:bats","test:first"]'
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
}

@test "with room for one, a second test run starts only once the first has ended, saying that it waits and then that it started" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  fake_scopes 1048576
  # 2 GiB free for runs, and a run of a new kind is estimated at 1.5 GiB.
  available $((6 * 1048576))
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  start_test second
  wait_line "$BATS_TEST_TMPDIR/second.err" 'waiting up to'
  [[ ! -e $BATS_TEST_TMPDIR/second.held ]]
  run_bin -0 team-heavy runs
  assert_regex "$output" 'waiting test:second \(pid [0-9]+\) since '
  touch "$BATS_TEST_TMPDIR/first.release"
  wait_for "$BATS_TEST_TMPDIR/second.held"
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" "first"$'\n'"second"
  assert_regex "$(cat "$BATS_TEST_TMPDIR/second.err")" \
    '^team-heavy: waiting up to 30 minutes for room: no room for test:second: it needs 1\.5 GiB, .*; if this call moves to the background it goes on waiting there: do not start it again'$'\n''team-heavy: started after waiting [0-9]+ s for room$'
}

@test "with the limit on cores filled by a live test run, a second one waits, naming the cores, starts once the first has ended and exits with its command's status" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  fake_scopes 1048576
  # Alone, the first runs, though it alone is more than the limit; memory is free for both.
  learns_cores test:first 100
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  # shellcheck disable=SC2016 # expanded by the command
  "$REPO_ROOT/bin/team-heavy" test --label second -- bash -c 'echo second >>"$0/order"; exit 3' \
    "$BATS_TEST_TMPDIR" 2>"$BATS_TEST_TMPDIR/second.err" 3>&- &
  local second=$! rc=0
  started
  wait_line "$BATS_TEST_TMPDIR/second.err" 'waiting up to'
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" first
  touch "$BATS_TEST_TMPDIR/first.release"
  wait "$second" || rc=$?
  assert_equal "$rc" 3
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" "first"$'\n'"second"
  assert_regex "$(cat "$BATS_TEST_TMPDIR/second.err")" \
    '^team-heavy: waiting up to 30 minutes for room: no room for test:second: it needs 1\.0 core, and 0\.0 of [0-9.]+ are free for runs now: 2 x [0-9.]+ cores, 100\.0 held by 1 live run; room comes when a run ends; if this call moves to the background it goes on waiting there: do not start it again'$'\n''team-heavy: started after waiting [0-9]+ s for room$'
}

# spent_allowance <seconds ago>: a record of an allowance with nothing left, written that long ago,
# so the base has refilled it since: 4 core-hours after an hour.
spent_allowance() {
  local dir=$HOME/.local/state/agent-team/level
  mkdir -p "$dir"
  jq -cn --argjson ago "$1" '{schema: "allowance/1", at: (now - $ago | floor | todate), left: 0,
    shrink: 1, limited: null, burst: {on: true}, counters: {}}' >"$dir/allowance.new"
  mv "$dir/allowance.new" "$dir/allowance.json"
}

@test "a test run waits for allowance, starts once it has refilled and exits with its command's status" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  fake_scopes 1048576
  settings '{"base_cores": 4, "ceiling_cores": 8, "allowance_core_hours": 5}'
  # A reading that says what to count, without which there is no allowance: taken in place of
  # setup's, which a sample of the same minute would leave standing.
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  run_bin -0 --separate-stderr team-capacity sample
  # The record is a minute ahead, so nothing has refilled.
  spent_allowance -60
  "$REPO_ROOT/bin/team-heavy" test --label suite -- bash -c 'touch "$0/ran"; exit 3' \
    "$BATS_TEST_TMPDIR" 2>"$BATS_TEST_TMPDIR/suite.err" 3>&- &
  local suite=$! rc=0
  started
  wait_for_condition --alive "$suite" 20 'the run to wait for allowance' \
    grep -qF 'waiting up to' "$BATS_TEST_TMPDIR/suite.err"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  # The clock an hour on.
  spent_allowance 3600
  wait "$suite" || rc=$?
  assert_equal "$rc" 3
  [[ -e $BATS_TEST_TMPDIR/ran ]]
  assert_regex "$(cat "$BATS_TEST_TMPDIR/suite.err")" \
    '^team-heavy: waiting up to 30 minutes for room: no room for test:suite: waiting for allowance: 0 of 5 core-hours left, 0 of it held by live runs, this run needs 0\.02[^'$'\n'']*do not start it again'$'\n''team-heavy: started after waiting [0-9]+ s for room$'
}

# A machine whose CPU allowance is spent: the record is a minute ahead, so nothing refills it.
spent_machine() {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  fake_scopes 1048576
  settings '{"base_cores": 4, "ceiling_cores": 8, "allowance_core_hours": 5}'
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  run_bin -0 --separate-stderr team-capacity sample
  spent_allowance -60
}

# short_entry: the run table has an entry found short of allowance.
short_entry() {
  grep -qs '"short_since"' "$HOME"/.local/state/agent-team/capacity/runs/*/entry.json
}

# ask_short: the test run labelled suite asked in the background, which gives up after 6 s, found
# short of allowance and made to have waited 30 minutes more.
ask_short() {
  local file
  start_test suite --wait 0.1
  wait_for_condition 20 'the run to be short of allowance' short_entry
  file=$(echo "$HOME"/.local/state/agent-team/capacity/runs/*/entry.json)
  jq -c '.short_since |= (fromdateiso8601 - 1800 | todate)' "$file" >"$file.new"
  mv "$file.new" "$file"
}

# gave_up: that run ends for want of room.
gave_up() {
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/suite.rc")" 75
}

# waited_says: what load --json says of the longest wait for allowance, or "none".
waited_says() {
  run_bin -0 --separate-stderr team-capacity load --json
  jq -r '.allowance_wait.says // "none"' <<<"$output"
}

@test "a run that gives up short of allowance and is asked again adds its waits up" {
  spent_machine
  ask_short
  assert_equal "$(waited_says)" none
  gave_up
  ask_short
  assert_regex "$(waited_says)" '^a run has waited 60 min for the CPU allowance: '
  gave_up
}

@test "a run asked again more than 10 minutes after it gave up waits from nothing" {
  spent_machine
  ask_short
  gave_up
  local waits=$HOME/.local/state/agent-team/capacity/runs/waits.json
  jq -c 'map(.ended -= 660)' "$waits" >"$waits.new"
  mv "$waits.new" "$waits"
  ask_short
  assert_equal "$(waited_says)" none
  gave_up
}

@test "a run that was asked again and started ends what it had waited" {
  spent_machine
  ask_short
  gave_up
  start_test suite --wait 1
  wait_for_condition 20 'the second run to be short of allowance' short_entry
  spent_allowance 3600
  wait_for "$BATS_TEST_TMPDIR/suite.held"
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/suite.rc")" 0
  rm "$BATS_TEST_TMPDIR/release"
  spent_allowance -60
  ask_short
  assert_equal "$(waited_says)" none
  gave_up
}

@test "a test run whose kind uses more cores than the limit starts at once on an idle machine and finishes" {
  fake_scopes 1048576
  learns_cores test:big 100
  run_bin -0 team-capacity status --json
  jq -e '.cores.limit < 100' <<<"$output"
  start_test first --kind big
  wait_for "$BATS_TEST_TMPDIR/first.held"
  assert_equal "$(runs '[.runs[] | [.state, .cores]]')" '[["admitted",100]]'
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc")" 0
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.err")" ""
}

@test "a test run still short of cores at the end of its wait exits 75 with the reason" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  fake_scopes 1048576
  learns_cores test:first 100
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  run_bin -75 team-heavy test --wait 0.05 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  # No newline before it: an asking that outlasts the wait prints no waiting line.
  assert_regex "$output" 'team-heavy: no room after 0\.05 minutes: no room for test:suite: it needs 1\.0 core, and 0\.0 of [0-9.]+ are free for runs now: .*, 100\.0 held by 1 live run; room comes when a run ends; report paused with this line$'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a test run with no room at the end of its wait exits 75, telling its agent to report paused, and leaves no entry" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  # 1 GiB free for runs, under a new kind's 1.5 GiB.
  available $((5 * 1048576))
  run_bin -75 team-heavy test --wait 0.05 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$output" 'team-heavy: no room after 0\.05 minutes: no room for test:suite: it needs 1\.5 GiB, .*; report paused with this line$'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  run_bin -0 team-heavy runs
  [[ $output == "no run" ]]
  # With no --wait, TEAM_TEST_WAIT_MINUTES is the wait.
  TEAM_TEST_WAIT_MINUTES=0 run_bin -75 team-heavy test --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$output" '^team-heavy: no room after 0 minutes: no room for test:suite: '
  TEAM_TEST_WAIT_MINUTES=soon run_bin -2 team-heavy test --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_contains "$output" "TEAM_TEST_WAIT_MINUTES must be a number of minutes, not 'soon'"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a test run at level none exits 75 at once, telling its agent to report paused, and leaves no entry" {
  capacity_room $((8 * 1073741824)) none
  run_bin -75 team-heavy test --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_equal "$output" 'team-heavy: no room for test:suite: the team is at level none: nothing starts; room comes when Daniel raises the level; report paused with this line'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  run_bin -0 team-heavy runs
  [[ $output == "no run" ]]
}

@test "a test run that cannot ask for room warns and runs without admission, its entry admitted with its kind's estimate, and a later pass counts its kind's cores" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{' >"$HOME/.config/agent-team/capacity.json"
  start_test first --wait 0.1
  wait_for "$BATS_TEST_TMPDIR/first.held"
  start_test second --wait 0.1
  wait_for "$BATS_TEST_TMPDIR/second.held"
  # Admitted while its command runs, so a pass counts what it takes: with no estimate to read,
  # the default 1.5 GiB of a test run.
  assert_equal "$(runs '[.runs[] | [.label, .state, .estimate_bytes, .admitted != null]] | sort')" \
    '[["first","admitted",1610612736,true],["second","admitted",1610612736,true]]'
  assert_regex "$(cat "$BATS_TEST_TMPDIR/first.err")" \
    '^team-heavy: warning: could not ask for room \(team-capacity: .*capacity\.json is not JSON: .*\); running without admission'
  # Once a pass can run again, it counts each of them by its kind's cores.
  settings '{}'
  learns_cores test:first 100
  run_bin -75 team-heavy test --wait 0.02 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$output" 'no room for test:suite: it needs 1\.0 core, and 0\.0 of [0-9.]+ are free for runs now: .*, 101\.0 held by 2 live runs'
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc" "$BATS_TEST_TMPDIR/second.rc")" "0"$'\n'"0"
}

@test "a test run that cannot read the machine's memory runs without admission, at the estimate its kind has learned" {
  learns_cores test:suite 1
  echo 'no reading here' >"$TEAM_MEMINFO"
  start_test first --kind suite
  wait_for "$BATS_TEST_TMPDIR/first.held"
  # Five samples of 1 GiB: their 90th percentile and a tenth more.
  assert_equal "$(runs '[.runs[] | [.label, .state, .estimate_bytes]]')" '[["first","admitted",1181116006]]'
  assert_regex "$(cat "$BATS_TEST_TMPDIR/first.err")" \
    '^team-heavy: warning: could not ask for room \(team-capacity: .*\); running without admission'
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc")" 0
}

@test "a test run whose entry cannot be made warns and runs with none, - its TEAM_RUN_ENTRY" {
  mkdir -p "${RUNS%/*}"
  touch "$RUNS"
  # shellcheck disable=SC2016 # expanded by the command
  run_bin -0 --separate-stderr team-heavy test --label suite -- bash -c 'echo "entry=$TEAM_RUN_ENTRY held=${TEAM_HEAVY_HELD:-}"'
  assert_equal "$output" 'entry=- held='
  assert_regex "$stderr" \
    '^team-heavy: warning: could not ask for room \(no entry could be made in the run table, ~/\.local/state/agent-team/capacity/runs: .*\); running without admission'
}

@test "with no team home a test run runs at once, with no entry and nothing asked" {
  rm -rf "${TEAM_HOME:?}"
  # With a scope, so it has nothing of its own to say.
  fake_scopes 1048576
  # shellcheck disable=SC2016 # expanded by the command
  run_bin -0 --separate-stderr team-heavy test --label suite -- bash -c 'echo "entry=$TEAM_RUN_ENTRY"'
  assert_equal "$output" 'entry=-'
  assert_equal "$stderr" ''
  [[ ! -e $RUNS ]]
}

@test "an asking that does not answer in its time is cut, and counts as not now" {
  stub_capacity <<'SH'
exec sleep 60
SH
  export TEAM_HEAVY_ASK_SECONDS=1
  run_bin -75 team-heavy test --wait 0.02 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$output" '^team-heavy: no room after 0\.02 minutes: team-capacity admit gave no answer in [0-9]+ s; report paused with this line$'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "an asking killed from outside, as by the machine's out-of-memory killer, warns and runs without admission" {
  stub_capacity <<<'kill -KILL $$'
  run_bin -0 --separate-stderr team-heavy test --wait 0 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$stderr" '^team-heavy: warning: could not ask for room \(team-capacity admit: exit 137\); running without admission'
  [[ -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a test run that cannot ask for room does not wait on a reading of the learned costs that hangs" {
  # admit fails; costs outlasts the test's wait for the command.
  stub_capacity <<<'[[ $1 == costs ]] || exit 1; exec sleep 45'
  export TEAM_HEAVY_ASK_SECONDS=1
  start_test first --wait 0
  wait_for "$BATS_TEST_TMPDIR/first.held"
  assert_equal "$(runs '[.runs[] | [.state, .estimate_bytes]]')" '[["admitted",1610612736]]'
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc")" 0
}

@test "a test run that cannot wait still has time for one asking, and runs when there is room" {
  run_bin -0 --separate-stderr team-heavy test --wait 0 --label suite -- touch "$BATS_TEST_TMPDIR/ran"
  # Neither waiting, started after waiting nor running without admission.
  [[ $stderr != *'for room'* ]]
  [[ -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a run under a test run takes the heavy-run lock for its command's time, with no entry, sample or admission of its own" {
  fake_scopes 3221225472 12500000000
  # shellcheck disable=SC2016 # expanded by the command
  run_bin -3 --separate-stderr team-heavy test --label suite -- "$REPO_ROOT/bin/team-heavy" run --label e2e -- \
    bash -c 'echo "held=$TEAM_HEAVY_HELD entry=$TEAM_RUN_ENTRY"; "$0" status; "$0" runs; exit 3' "$REPO_ROOT/bin/team-heavy"
  assert_regex "${lines[0]}" '^held=1 entry=[0-9a-f]{12}$'
  assert_regex "${lines[1]}" '^held by e2e \(pid [0-9]+\) since '
  # The test run's entry alone.
  assert_regex "${lines[2]}" '^running test:suite \(pid [0-9]+\) since '
  assert_equal "${#lines[@]}" 3
  assert_equal "$stderr" ''
  assert_equal "$(jq -sc 'map(.kind)' "$COSTS")" '["test:suite"]'
  [[ ! -e $ADMITTED ]]
  run_bin -0 team-heavy status
  assert_equal "$output" free
}

@test "a run under a test run waits for the heavy-run lock another holds" {
  hold first
  TEAM_RUN_ENTRY=- run_bin -75 team-heavy run --wait 0 -- touch "$BATS_TEST_TMPDIR/ran"
  assert_regex "$output" '^team-heavy: the heavy-run lock is held by first \(pid [0-9]+\) since '
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  # Under a run that holds it, at once.
  TEAM_HEAVY_HELD=1 TEAM_RUN_ENTRY=- run_bin -0 team-heavy run --wait 0 -- echo nested
  assert_equal "$output" nested
  TEAM_RUN_ENTRY=- "$REPO_ROOT/bin/team-heavy" run --label second -- touch "$BATS_TEST_TMPDIR/ran" 2>"$BATS_TEST_TMPDIR/second.err" 3>&- &
  started
  wait_line "$BATS_TEST_TMPDIR/second.err" 'waiting up to'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  [[ -e $BATS_TEST_TMPDIR/ran ]]
}

@test "a test run under a run, of either form, runs its command at once with no entry of its own" {
  # No room for any run that asks.
  available 1048576
  TEAM_RUN_ENTRY=- run_bin -3 --separate-stderr team-heavy test --wait 0 -- bash -c 'echo nested; exit 3'
  assert_equal "$output" nested
  assert_equal "$stderr" ''
  [[ ! -e $RUNS ]]

  available $((16 * 1048576))
  # shellcheck disable=SC2016 # expanded by the command
  run_bin -0 --separate-stderr team-heavy test --label outer -- "$REPO_ROOT/bin/team-heavy" test --wait 0 -- \
    bash -c 'echo "$TEAM_RUN_ENTRY"; "$0" runs' "$REPO_ROOT/bin/team-heavy"
  assert_regex "${lines[0]}" '^[0-9a-f]{12}$'
  assert_regex "${lines[1]}" '^running test:outer \(pid [0-9]+\) since '
  assert_equal "${#lines[@]}" 2
}

@test "a run under a test run ends its command's whole tree on a TERM to it, and once it is killed" {
  local signal heavy rc
  for signal in TERM KILL; do
    rm -f "$BATS_TEST_TMPDIR/pids"
    # shellcheck disable=SC2016 # expanded by the command
    TEAM_RUN_ENTRY=- env --default-signal=TERM "$REPO_ROOT/bin/team-heavy" run -- bash -c '
      sleep 30 & echo "$$ $!" >"$0/pids.part" && mv "$0/pids.part" "$0/pids"
      for ((i = 0; i < 200; i++)); do [[ ! -e $0/release ]] || break; sleep 0.1; done
      kill -KILL $!' "$BATS_TEST_TMPDIR" >/dev/null 2>&1 3>&- &
    heavy=$!
    started
    wait_for "$BATS_TEST_TMPDIR/pids"
    kill "-$signal" "$heavy"
    command_gone
    rc=0
    wait "$heavy" || rc=$?
    assert_equal "$rc" "$([[ $signal == TERM ]] && echo 143 || echo 137)"
    run_bin -0 team-heavy status
    assert_equal "$output" free
  done
}

@test "a TERM ends a test run, or a heavy run waiting for room, with exit 143, no command left to start, and it leaves no entry" {
  local heavy rc when form
  for when in running waiting suite asking; do
    rm -f "$BATS_TEST_TMPDIR"/{ran,test.err}
    form='test'
    case $when in
      waiting) available 1048576 ;;
      # A heavy run, its memory still short.
      suite) form='run' ;;
      asking)
        # An asking that outlasts wait_gone, so the TERM cannot wait for its end.
        # shellcheck disable=SC2016 # expanded by the stub
        stub_capacity <<<'touch "$BATS_TEST_TMPDIR/asking"
          for ((i = 0; i < 450; i++)); do [[ ! -e $BATS_TEST_TMPDIR/release ]] || exit 75; sleep 0.1; done'
        ;;
    esac
    # A command that ends well on a TERM.
    # shellcheck disable=SC2016 # expanded by the command
    env --default-signal=TERM "${CODE_CHECKOUT:-$REPO_ROOT}/bin/team-heavy" "$form" -- bash -c '
      trap "exit 0" TERM
      touch "$0/ran"
      for ((i = 0; i < 200; i++)); do [[ ! -e $0/release ]] || break; sleep 0.1; done' \
      "$BATS_TEST_TMPDIR" >/dev/null 2>"$BATS_TEST_TMPDIR/test.err" 3>&- &
    heavy=$!
    started
    case $when in
      running) wait_for "$BATS_TEST_TMPDIR/ran" ;;
      waiting | suite) wait_line "$BATS_TEST_TMPDIR/test.err" 'for room' ;;
      asking) wait_for "$BATS_TEST_TMPDIR/asking" ;;
    esac
    kill -TERM "$heavy"
    wait_gone "$heavy"
    rc=0
    wait "$heavy" || rc=$?
    assert_equal "$rc" 143
    [[ $when == running || ! -e $BATS_TEST_TMPDIR/ran ]]
    assert_equal "$(runs .runs)" '[]'
  done
  # Ends the asking the last TERM left behind.
  touch "$BATS_TEST_TMPDIR/release"
}

@test "a waiting test run killed with a KILL is gone from team-heavy runs" {
  local heavy
  export TEAM_HEAVY_RECHECK_SECONDS=1
  available 1048576
  "$REPO_ROOT/bin/team-heavy" test --label suite -- touch "$BATS_TEST_TMPDIR/ran" >/dev/null 2>"$BATS_TEST_TMPDIR/test.err" 3>&- &
  heavy=$!
  started
  wait_line "$BATS_TEST_TMPDIR/test.err" "waiting up to"
  run_bin -0 team-heavy runs
  assert_regex "$output" '^waiting test:suite '
  kill -KILL "$heavy"
  wait "$heavy" || true
  wait_runs '.runs == []'
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "three waiting test runs ask about once a recheck between them, not once each" {
  local label pids=() asked since calls=$BATS_TEST_TMPDIR/askings
  export TEAM_HEAVY_RECHECK_SECONDS=3
  # A pass that walks every entry and admits none.
  stub_capacity <<'STUB'
echo asked >>"$BATS_TEST_TMPDIR/askings"
runs=$HOME/.local/state/agent-team/capacity/runs
jq -s '{at: (now | floor | todate), level_none: false, reasons: (map({(.id): "no room"}) | add)}' \
  "$runs"/*/entry.json >"$runs/pass.$$"
mv "$runs/pass.$$" "$runs/pass"
echo "no room" >&2
exit 75
STUB
  for label in first second third; do
    "$CODE_CHECKOUT/bin/team-heavy" test --wait 1 --label "$label" -- true >/dev/null 2>"$BATS_TEST_TMPDIR/$label.err" 3>&- &
    pids+=("$!")
    started
    wait_line "$BATS_TEST_TMPDIR/$label.err" "waiting up to"
  done
  asked=$(wc -l <"$calls") since=$SECONDS
  sleep 9
  asked=$(($(wc -l <"$calls") - asked))
  # One a recheck of 3 seconds, whose pass is stale after 2 at the earliest; asking each, three a
  # second.
  ((asked >= 1 && asked <= (SECONDS - since) / 2 + 2)) || { echo "$asked askings in $((SECONDS - since)) s" && return 1; }
  kill -TERM "${pids[@]}"
  wait_background
}

@test "stop --task ends every run of its task, a running test run, a waiting one and a queued heavy run, and no other" {
  export TEAM_HEAVY_RECHECK_SECONDS=1
  local label
  hold holder
  AGENT_TEAM_TASK=T7 start_test running
  wait_for "$BATS_TEST_TMPDIR/running.held"
  available 1048576
  AGENT_TEAM_TASK=T7 start_test waiting --wait 1
  AGENT_TEAM_TASK=T8 start_test other --wait 1
  (
    rc=0
    AGENT_TEAM_TASK=T7 "$REPO_ROOT/bin/team-heavy" run --wait 1 --label queued -- touch "$BATS_TEST_TMPDIR/queued.held" \
      >/dev/null 2>"$BATS_TEST_TMPDIR/queued.err" 3>&- || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/queued.rc"
  ) 3>&- &
  started
  wait_line "$BATS_TEST_TMPDIR/waiting.err" 'for room'
  wait_line "$BATS_TEST_TMPDIR/other.err" 'for room'
  wait_line "$BATS_TEST_TMPDIR/queued.err" 'for the heavy-run lock'

  run_bin -0 team-heavy stop --task T7
  assert_contains "$output" "stopped 3 run(s) of T7: "
  for label in running waiting queued; do
    assert_contains "$output" "$label"
    wait_for "$BATS_TEST_TMPDIR/$label.rc"
    assert_equal "$(cat "$BATS_TEST_TMPDIR/$label.rc")" 143
  done
  [[ ! -e $BATS_TEST_TMPDIR/waiting.held && ! -e $BATS_TEST_TMPDIR/queued.held ]]
  assert_equal "$(runs '[.runs[].label] | sort')" '["holder","other"]'
  run_bin -0 team-heavy stop --task T8
  assert_equal "$output" "stopped 1 run(s) of T8: other"
  assert_equal "$(runs '[.runs[].label]')" '["holder"]'
}

# pressure <word>: the sandbox's memory pressure signal.
pressure() {
  echo "$1" >"$TEAM_PRESSURE"
}

STOPPED='team-heavy: stopped this run to free memory: the machine is under critical memory pressure and'

@test "under critical memory pressure the run furthest over its estimate stops itself with 75, why and a cost line, and the other keeps running" {
  # A test run whose asking failed is admitted at the default 1.5 GiB, and named all the same: the
  # first holds 3 GiB, the second 1 GiB.
  mkdir -p "$HOME/.config/agent-team"
  echo '{' >"$HOME/.config/agent-team/capacity.json"
  fake_scopes 3221225472 12500000000 1073741824
  start_test first
  wait_runs '.runs[0].use == 3221225472'
  start_test second
  wait_for "$BATS_TEST_TMPDIR/second.held"
  pressure critical
  wait_line "$BATS_TEST_TMPDIR/first.rc" 75
  pressure normal
  assert_contains "$(cat "$BATS_TEST_TMPDIR/first.err")" \
    "$STOPPED this run is 1.5 GiB over its estimate of 1.5 GiB; run it again, and it waits for room"
  assert_equal "$(runs '[.runs[] | [.label, .state]]')" '[["second","admitted"]]'
  [[ ! -e $BATS_TEST_TMPDIR/second.rc ]]
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/second.rc")" 0
  # The stopped run's CPU is the scope's too, read before the stop.
  assert_equal "$(jq -sc 'map([.kind, .peak_bytes, .cpu_seconds])' "$COSTS")" \
    '[["test:first",3221225472,12.5],["test:second",1073741824,12.5]]'
}

@test "a heavy run under its estimate that stops itself for critical memory pressure ends with 75 and leaves no cost line" {
  fake_scopes 1073741824 12500000000
  start_heavy first
  wait_runs '.runs[0].use == 1073741824'
  pressure critical
  wait_line "$BATS_TEST_TMPDIR/first.rc" 75
  assert_contains "$(cat "$BATS_TEST_TMPDIR/first.err")" \
    "$STOPPED it was the last admitted; run it again, and it waits for room"
  [[ ! -e $COSTS ]]
  run_bin -0 team-heavy runs
  assert_equal "$output" "no run"
  run_bin -0 team-heavy status
  assert_equal "$output" free
}

@test "a heavy run of a size not known that stops itself for critical memory pressure leaves no cost line, though over what it was held at" {
  # 1.9 GiB free for runs, so a run of no samples is held at that, and its scope reads 2.1 GiB.
  available 6186598
  fake_scopes 2254857830 12500000000
  start_heavy first
  wait_runs '.runs[0].use == 2254857830'
  pressure critical
  wait_line "$BATS_TEST_TMPDIR/first.rc" 75
  assert_contains "$(cat "$BATS_TEST_TMPDIR/first.err")" \
    "$STOPPED this run is 0.2 GiB over its estimate of 1.9 GiB; run it again, and it waits for room"
  # The peak of a run cut short is less than its kind needs, and a kind with no line stays unsized.
  [[ ! -e $COSTS ]]
}

@test "two live runs under critical memory pressure ask team-capacity for one relief in 10 seconds" {
  # The stub admits nobody, so each test run goes on unasked, and its relief names nobody.
  stub_capacity
  stub_script team-capacity <<SH
case \$1 in
  relieve)
    printf '{"at":"%s","id":null,"why":null,"pressure":4}\n' "\$(date -u +%FT%TZ)" >"$RUNS/relief"
    echo relieve >>"$BATS_TEST_TMPDIR/relieves" ;;
  *) exit 1 ;;
esac
SH
  fake_scopes 1073741824 12500000000
  start_test first
  wait_for "$BATS_TEST_TMPDIR/first.held"
  pressure critical
  wait_for "$BATS_TEST_TMPDIR/relieves"
  start_test second
  wait_for "$BATS_TEST_TMPDIR/second.held"
  # Two samples of each, 2 seconds apart, inside the relief's 10 seconds.
  sleep 5
  assert_equal "$(cat "$BATS_TEST_TMPDIR/relieves")" relieve
  touch "$BATS_TEST_TMPDIR/release"
  wait_background
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first.rc" "$BATS_TEST_TMPDIR/second.rc")" "0"$'\n'"0"
}

# The stubs a test command below starts, so a run that is not refused runs one.
runner_stubs() {
  stub_command bats cargo go jest make node npm npx playwright pytest python python3 tsc uv vitest
  local name
  for name in bats cargo go jest make node npm npx playwright pytest python python3 tsc uv vitest; do
    stub_reply "$name" ''
  done
}

# whole_run <example> <command> [<argument>...]: team-heavy test refuses it, naming <example> as
# the way to name a test, and starts nothing.
whole_run() {
  local example=$1
  shift
  run_bin -77 team-heavy test -- "$@"
  assert_regex "$output" '^team-heavy: this runs every test '
  assert_contains "$output" ": name the ones your change reaches, for example $example; for the whole file run: team-heavy test --whole-file \"<why>\" -- <command>"
  [[ -z $(stub_calls "${1##*/}") ]] || { echo "started: $*" >&2 && return 1; }
}

# named_run <command> [<argument>...]: team-heavy test runs it, its words unchanged.
named_run() {
  rm -f "${STUB_CALLS:?}"/*.log
  run_bin -0 --separate-stderr team-heavy test -- "$@"
  assert_equal "$(stub_calls "${1##*/}")" "$(jq -cn '$ARGS.positional' --args -- "${@:2}")"
}

@test "test refuses a bats run that names no test, and says which files and how to name one" {
  runner_stubs
  local how="-f '<part of one name>|<part of another>'"
  run_bin -77 team-heavy test -- bats tests/orders.bats
  assert_equal "$output" "team-heavy: this runs every test of tests/orders.bats: name the ones your change reaches, for example $how; for the whole file run: team-heavy test --whole-file \"<why>\" -- <command>"
  whole_run "$how" tests/vendor/bats-core/bin/bats -j 4 --formatter tap tests/orders.bats
  whole_run "$how" bats -r tests
  run_bin -77 team-heavy test -- bats a.bats b.bats c.bats d.bats
  assert_contains "$output" 'every test of a.bats and 3 more: '
  [[ -z $(stub_calls bats) ]]
  # No entry in the run table, and no cost line.
  [[ ! -e $RUNS && ! -e $COSTS ]]
  named_run bats -f 'totals|rounds' tests/orders.bats
  named_run bats --filter=totals tests/orders.bats
  named_run bats --filter-tags fast tests/orders.bats
  named_run bats --count tests/orders.bats
}

@test "test refuses a node --test run that names no test, and runs one that does" {
  runner_stubs
  local how="--test-name-pattern '<part of its name>'"
  whole_run "$how" node --test tests/orders.test.mjs
  whole_run "$how" node --import tsx --test --test-concurrency 2 tests/orders.test.mjs
  whole_run "$how" node --test
  named_run node --test --test-name-pattern totals tests/orders.test.mjs
  named_run node --test-name-pattern=totals --test tests/orders.test.mjs
  # No test run: node with no --test.
  named_run node scripts/seed.mjs
}

@test "test refuses a pytest run that names no test, and runs one that does" {
  runner_stubs
  local how="-k '<one name> or <another>', or <file>::<test>"
  whole_run "$how" pytest tests/test_orders.py
  whole_run "$how" pytest -x -q -p no:cacheprovider --deselect tests/test_orders.py::test_slow tests
  whole_run "$how" python -m pytest tests/test_orders.py
  whole_run "$how" python3 -m pytest
  whole_run "$how" uv run pytest tests/test_orders.py
  whole_run "$how" uv run python -m pytest tests/test_orders.py
  named_run pytest -k totals tests/test_orders.py
  named_run pytest -xvktotals tests/test_orders.py
  named_run pytest -m fast
  named_run pytest tests/test_orders.py::test_totals
  named_run pytest --lf
  named_run pytest --collect-only tests
  named_run python -m pytest -k totals
  named_run uv run pytest tests/test_orders.py::test_totals
}

@test "test refuses a vitest run that names no test, and runs one that does" {
  runner_stubs
  local how="-t '<part of its name>'"
  whole_run "$how" vitest
  whole_run "$how" vitest run src/orders.test.ts
  assert_contains "$output" 'every test of src/orders.test.ts: '
  whole_run "$how" npx vitest run src/orders.test.ts
  whole_run "$how" npm exec -- vitest run
  # An option's value is no file of the run, and --changed takes an option after it as none.
  whole_run "$how" vitest run --changed origin/dev --pool forks --testTimeout 5000 src/orders.test.ts
  assert_contains "$output" 'every test of src/orders.test.ts: '
  whole_run "$how" vitest --changed origin/dev --pool forks --testTimeout 5000
  assert_contains "$output" 'every test vitest finds: '
  named_run vitest run -t totals src/orders.test.ts
  named_run npx --yes vitest run src/orders.test.ts:12
  named_run vitest --version
  named_run vitest run --changed -t totals
}

@test "test refuses a jest run that names no test, and runs one that does" {
  runner_stubs
  local how="-t '<part of its name>'"
  whole_run "$how" jest src/orders.test.js
  whole_run "$how" npx jest
  whole_run "$how" jest --testTimeout 5000 src/orders.test.js
  assert_contains "$output" 'every test of src/orders.test.js: '
  named_run jest -t totals src/orders.test.js
  named_run npx jest --testNamePattern=totals
  named_run jest --listTests
}

@test "test refuses a playwright test run that names no test, and runs one that does" {
  runner_stubs
  local how="-g '<part of its name>', or <file>:<line>"
  whole_run "$how" playwright test e2e/orders.spec.ts
  whole_run "$how" npx playwright test --project chromium --reporter=line
  named_run playwright test -g totals e2e/orders.spec.ts
  named_run npx playwright test e2e/orders.spec.ts:12
  named_run playwright test --list
  # Not a test run.
  named_run playwright install chromium
}

@test "test refuses a go test run without -run, and runs one with it" {
  runner_stubs
  local how="-run '<one name>|<another>'"
  whole_run "$how" go test ./...
  whole_run "$how" go test -count 1 ./orders
  assert_contains "$output" 'every test of ./orders: '
  whole_run "$how" go test -timeout 5m -tags integration -p 4 -cpu 1,2 -parallel 8 -bench . ./orders
  assert_contains "$output" 'every test of ./orders: '
  named_run go test -run Totals ./orders
  named_run go test -run=Totals ./...
  named_run go test -list . ./orders
  named_run go build ./...
}

@test "test refuses a cargo test run that names no test, and runs one that does" {
  runner_stubs
  local how='<part of its name> after -p <crate> --test <file>'
  whole_run "$how" cargo test
  assert_contains "$output" 'every test cargo test finds: '
  whole_run "$how" cargo test -p orders --test totals
  whole_run "$how" cargo +nightly test --locked --features a,b -- --test-threads 1 --nocapture
  named_run cargo test -p orders --test totals rounds_up
  named_run cargo test totals::rounds
  named_run cargo test -p orders -- --exact totals::rounds_up
  named_run cargo test --no-run
  named_run cargo build --workspace
}

@test "test refuses a cargo nextest run that names no test, and runs one that does" {
  runner_stubs
  local how="-E 'test(<part of its name>)'"
  whole_run "$how" cargo nextest run --workspace --locked
  whole_run "$how" cargo nextest run -p orders --test totals -j 4
  named_run cargo nextest run -E 'test(rounds)'
  named_run cargo nextest run -p orders rounds
  named_run cargo nextest list
}

@test "test --whole-file runs a whole test file and puts its reason on the cost line, which without one is as before" {
  fake_scopes 3221225472 12500000000
  runner_stubs
  run_bin -0 --separate-stderr team-heavy test --whole-file 'a new file, all its tests are mine' --kind whole -- bats tests/orders.bats
  assert_equal "$(stub_calls bats)" '["tests/orders.bats"]'
  run_bin -0 --separate-stderr team-heavy test --kind named -- bats -f totals tests/orders.bats
  assert_equal "$(jq -c '[.kind, .whole_file, has("whole_file")]' "$COSTS")" \
    '["test:whole","a new file, all its tests are mine",true]'$'\n''["test:named",null,false]'
}

@test "test --whole-file takes a reason of one line, and run takes none" {
  runner_stubs
  local bad
  for bad in '' '   ' $'two\nlines'; do
    run_bin -2 team-heavy test --whole-file "$bad" -- bats tests/orders.bats
    assert_contains "$output" '--whole-file takes a reason of one line'
  done
  run_bin -2 team-heavy test --whole-file
  run_bin -2 team-heavy run --whole-file why -- bats tests/orders.bats
  [[ -z $(stub_calls bats) ]]
}

@test "test judges the call's words a router hands over in place of the command" {
  run_bin -77 team-heavy test --call-words 'bats tests/orders.bats' -- touch "$BATS_TEST_TMPDIR/ran"
  assert_contains "$output" 'every test of tests/orders.bats: '
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
  run_bin -0 --separate-stderr team-heavy test --call-words 'bats -f totals tests/orders.bats' -- touch "$BATS_TEST_TMPDIR/ran"
  [[ -e $BATS_TEST_TMPDIR/ran ]]
  # A call the router could not read hands over no word, and nothing is judged.
  run_bin -0 --separate-stderr team-heavy test --call-words '' -- touch "$BATS_TEST_TMPDIR/ran"
}

@test "test judges no command under a run already, one no row knows, or a heavy run" {
  runner_stubs
  TEAM_RUN_ENTRY=- run_bin -0 team-heavy test -- bats tests/orders.bats
  assert_equal "$(stub_calls bats)" '["tests/orders.bats"]'
  named_run npm run test
  named_run npm test
  named_run make test
  named_run python scripts/affected.py
  # A shell's own command line is read by no row.
  rm -f "${STUB_CALLS:?}"/*.log
  run_bin -0 --separate-stderr team-heavy test -- bash -c 'bats tests/orders.bats'
  assert_equal "$(stub_calls bats)" '["tests/orders.bats"]'
  rm -f "${STUB_CALLS:?}"/*.log
  run_bin -0 --separate-stderr team-heavy run -- bats tests/orders.bats
  assert_equal "$(stub_calls bats)" '["tests/orders.bats"]'
}

# data <jq program>: run_bin's checkout becomes a copy whose test-names.json is this one's, changed.
data() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  local file=$CODE_CHECKOUT/bin/lib/test-names.json
  [[ -e $file ]] || { mkdir -p "$CODE_CHECKOUT" && copy_bin "$CODE_CHECKOUT/bin"; }
  # A link to the run's shared copy, so it is replaced and never written through.
  jq "$1" "$REPO_ROOT/bin/lib/test-names.json" >"$file.new"
  mv "$file.new" "$file"
}

@test "test fails with its reason on test-names.json of the wrong shape, and runs nothing" {
  local change
  local -a changes=(
    '.schema = "test-names/0"'
    'del(.runners[0].name_options)'
    '.runners[0].name_option = []'
    '.runners[0].plain_word_names = "no"'
    '.runners[1].words = []'
    '.runners[1].path_mark = "["'
    '.runners = []'
    '.wrappers = ["npx"]'
    '.not_judged = {"npm test": ""}'
  )
  for change in "${changes[@]}"; do
    data "$change"
    run_bin -1 team-heavy test -- touch "$BATS_TEST_TMPDIR/ran"
    assert_contains "$output" 'team-heavy: cannot judge whether this runs a whole test file'
    assert_contains "$output" 'test-names'
    [[ ! -e $BATS_TEST_TMPDIR/ran ]] || { echo "ran with: $change" >&2 && return 1; }
  done
  echo '{' >"$CODE_CHECKOUT/bin/lib/test-names.json.new"
  mv "$CODE_CHECKOUT/bin/lib/test-names.json.new" "$CODE_CHECKOUT/bin/lib/test-names.json"
  run_bin -1 team-heavy test -- touch "$BATS_TEST_TMPDIR/ran"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "every common test command has a runner's row or a reason it is not judged" {
  runner_stubs
  local names=$REPO_ROOT/bin/lib/test-names.json command
  local -a words
  # Commands a project's test_commands may list.
  for command in "cargo test" "cargo nextest" "cargo build" "cargo check" "cargo clippy" bats shellcheck pytest \
    "go test" "npm test" "npm run test" "node --test" vitest jest tsc "make test" "npx vitest" "npx jest" \
    "npx tsc" "python -m pytest" "python3 -m pytest" "uv run pytest"; do
    jq -e --arg command "$command" '.not_judged[$command]' "$names" >/dev/null && continue
    read -ra words <<<"$command"
    # cargo nextest's test run is nextest run.
    [[ $command != 'cargo nextest' ]] || words+=(run)
    run_bin -77 team-heavy test -- "${words[@]}"
  done
}
