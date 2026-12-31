# Shared setup for the team home's bats tests: load it with `load helpers/common` and call
# `sandbox` from `setup`. Every test then runs real scripts from this checkout's bin/ against a
# temporary team home and HOME, with claude, gh, curl, op, systemctl, launchctl, busctl and
# systemd-run replaced by logging stubs, so no test reaches this machine's own service managers,
# cgroups or 1Password. A test of a script that runs Docker adds a stub docker with `load
# helpers/docker` (tests/helpers/docker.bash documents it), and never reaches this machine's
# Docker, which DOCKER_HOST points away from.
# The sandbox's TMPDIR is the test's own $BATS_TEST_TMPDIR/tmp, made empty, so a test's mktemp,
# each script's under test and each inner bats' run directory land where bats removes them, and
# a test run leaves nothing in /tmp; a test that needs the TMPDIR the suite started with saves it
# before calling `sandbox`.
# The outbound content scanner (bin/lib/content-scan) refuses every post while a values file is
# missing, so the sandbox writes the owner's details file, ~/.config/agent-team/owner-details.json,
# with an empty list, and an empty markers file for each project of the team home's registry, of
# which a fresh sandbox has none, so the scanner's real-data check refuses there, as it does with
# no registry; a test whose script reaches the scanner calls `scan_registry` (below), which writes
# the fixture registry and its empty markers files, and a test that writes its own registry, or
# needs the files empty again, calls `scan_values_empty` (below) after.
# Bats runs a DEBUG trap before every command of the test's own shell, its functions included,
# which makes code that loops there (a matrix of commands, a parse in bash) 20 or more times
# slower than the same code in a script: wrap such code in `untraced` (below), as the deny-rule
# model and the sandbox do, never around a `run`, whose own bookkeeping needs the trap.
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

# The checkout under test, whichever worktree it is: the one these helpers are in, never found
# from the test file, so a bats file anywhere (a probe in a task directory) may load them.
# TESTS_DIR is its tests/, whatever a test names REPO_ROOT later.
REPO_ROOT=$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)
TESTS_DIR=$REPO_ROOT/tests
# The checkout these helpers are in (REPO_ROOT at load) and the home bats was started with, which a
# binary built for the run is resolved with, whatever a test later does to REPO_ROOT
# (login_off_checkout) and HOME (sandbox).
RUN_CHECKOUT=$REPO_ROOT RUN_HOME=$HOME

# The scripts' platform rules apply to the tests too: on macOS, .bats files get the GNU tools.
# shellcheck source=bin/lib/platform.sh
source "$REPO_ROOT/bin/lib/platform.sh"
# The teardown_file of every bats file, which ends what its tests left running.
# shellcheck source=tests/helpers/leftovers.bash
source "$TESTS_DIR/helpers/leftovers.bash"
# Where a test's teamd serve keeps its lock and socket (teamd_test_key, teamd_test_instance,
# teamd_test_socket).
# shellcheck source=tests/helpers/teamd-paths.bash
source "$TESTS_DIR/helpers/teamd-paths.bash"
PAUSE_SLEEP=$(type -P sleep)
FAKE_DISCORD_TOKEN=fake-discord-token-for-tests

# The one teamd and the one team every test runs, which the sandbox exports as TEAMD_FOR_TESTS and
# TEAM_CLI_FOR_TESTS (behind TEAM_TEAMD's and TEAM_CLI's launchers), so no test builds them and no
# copy of bin/ looks for a target/: each variable as the suite was started with, when it names an
# executable (CI's shard-plan job's binaries), else teamd_path or team_cli_path in this checkout
# with the real home, building both under their lock when the one asked for is missing or stale
# (bin/lib/teamd.sh): in a linked worktree, whose .git is a file, unoptimised, by Cargo.toml's
# profile bats, where the machine's store has no build of the same sources to take, and as released
# in any other checkout. Each is resolved once per bats run, by the first file to load this one, and
# kept in the run's directory. door-discord is resolved at the first discord_stub, which resolves it
# as teamd and team are, in the checkout these helpers are in (RUN_CHECKOUT) with the home bats was
# started with (RUN_HOME), never a test's copy of the checkout (login_off_checkout) or its sandbox's
# home, so no test builds one in its copy and the run builds it at most once. When one cannot be,
# its TEAMD_FOR_TESTS or TEAM_CLI_FOR_TESTS is a stand-in that fails naming why, so only the tests
# that run it fail.
# prebuilt_for_tests <binary> <variable> <path function>: prints the path.
prebuilt_for_tests() {
  local kept=$BATS_RUN_TMPDIR/$1-for-tests prebuilt=${!2:-} path new
  if [[ -n $prebuilt && -f $prebuilt && -x $prebuilt ]]; then
    printf '%s\n' "$prebuilt"
    return
  fi
  if [[ -s $kept ]]; then
    printf '%s\n' "$(<"$kept")"
    return
  fi
  # shellcheck source=bin/lib/teamd.sh
  source "$RUN_CHECKOUT/bin/lib/teamd.sh"
  # shellcheck disable=SC2034 # read by teamd.sh's build
  [[ ! -f $RUN_CHECKOUT/.git ]] || _teamd_profile=bats
  new=$(mktemp "$BATS_RUN_TMPDIR/.$1.XXXXXX")
  if ! path=$(HOME=$RUN_HOME "$3" 2>"$new"); then
    path=$BATS_RUN_TMPDIR/$1-unbuilt
    echo "tests/helpers/common.bash: no $1 for the tests: $(tail -n 1 "$new")" >"$path.why"
    printf '#!/bin/sh\ncat "%s" >&2\nexit 1\n' "$path.why" >"$path.new"
    chmod +x "$path.new"
    mv -f "$path.new" "$path"
  fi
  printf '%s\n' "$path" >"$new"
  mv -f "$new" "$kept"
  printf '%s\n' "$path"
}
# An inner bats, started from a sandboxed test, keeps the outer run's binaries, never the launchers.
if [[ ${TEAM_TEAMD:-} != "$REPO_ROOT/tests/helpers/teamd-for-tests" || ! -x ${TEAMD_FOR_TESTS:-} ]]; then
  TEAMD_FOR_TESTS=$(prebuilt_for_tests teamd TEAM_TEAMD teamd_path)
fi
if [[ ${TEAM_CLI:-} != "$REPO_ROOT/tests/helpers/team-for-tests" || ! -x ${TEAM_CLI_FOR_TESTS:-} ]]; then
  TEAM_CLI_FOR_TESTS=$(prebuilt_for_tests team TEAM_CLI team_cli_path)
fi

# untraced <command> [<argument>...]: run <command> in this shell with bats's DEBUG trap lifted,
# put the trap back after, and return the command's status. A command that fails where `set -e`
# holds still fails the test, reported at the line that called untraced; one called within
# untraced runs as it is, so a helper may route itself through it on every call:
# `[[ -n ${UNTRACED_DEBUG+set} ]] || { untraced <helper> "$@"; return; }`.
untraced() {
  if [[ -n ${UNTRACED_DEBUG+set} ]]; then
    "$@"
    return
  fi
  local UNTRACED_DEBUG
  UNTRACED_DEBUG=$(trap -p DEBUG)
  trap - DEBUG; "$@"
  set -- "$?"
  eval "$UNTRACED_DEBUG"
  return "$1"
}

# own_pids: the pids, one per line, of the processes still running that this test started: this
# user's whose environment holds this test's BATS_TEST_TMPDIR, which bats exports and every
# process a test starts inherits, but one started with an emptied environment or another
# BATS_TEST_TMPDIR (a bats run of its own, whose processes a test binds by their command line's
# path). The test's own shell is left out, but bats' countdown, a subshell and this pipeline are
# among them, so a caller narrows them by what it looks for (its arguments, read with ps -o args=
# -p) before it kills one. A test kills a process it cannot name by the pid it started only from
# here, or from a search bound as tests/bound-kills holds.
own_pids() {
  local me environment=e
  me=$(id -u)
  [[ $BATS_TEST_TMPDIR == /*/* ]] || { echo "own_pids: $BATS_TEST_TMPDIR is no test's directory" >&2 && return 1; }
  # ps shows the environment after the arguments: procps with e, macOS's with -E.
  [[ $(command -p uname) != Darwin ]] || environment=-E
  command -p ps -U "$me" -ww -o pid=,args= "$environment" |
    OWN="BATS_TEST_TMPDIR=$BATS_TEST_TMPDIR" SELF=$$ awk '$1 != ENVIRON["SELF"] && index($0 " ", " " ENVIRON["OWN"] " ") { print $1 }'
}

# gone_or_zombie <pid>: within 5 s, process <pid> is gone, or at most a zombie its parent has yet
# to reap, as a process another killed is for a moment.
gone_or_zombie() {
  local stat i
  for ((i = 0; i < 50; i++)); do
    stat=$(ps -o stat= -p "$1" || true)
    [[ -n $stat && $stat != Z* ]] || return 0
    sleep 0.1
  done
  echo "process $1 is still running: $stat" >&2
  return 1
}

# under_seconds <seconds> <start>: less than <seconds> have passed since <start>, an EPOCHREALTIME.
under_seconds() {
  local now=$EPOCHREALTIME
  (((${now/[.,]/} - ${2/[.,]/}) < $1 * 1000000)) || { echo "started at $2, still running at $now" >&2; return 1; }
}

# macOS assesses every new executable file on its first run, a quarter of a second each, so a
# test that wrote its stubs or copied bin/ afresh spent most of its time waiting on that. The
# executables tests share are therefore made once per bats run, read-only, under
# $BATS_RUN_TMPDIR/shared, and each test hard-links them in (link_shared): the same file to macOS,
# a file of its own to the test, which may replace or remove it but never write into it.

# shared <name> [<source>]: the path of the run's read-only <name>, made the first time from
# <source> (a file or a directory, copied) or, without one, from stdin as an executable.
shared() {
  shared_make "$@"
  echo "$BATS_RUN_TMPDIR/shared/$1"
}

# shared_make <name> [<source>]: make the run's read-only <name> as shared does, printing nothing,
# for a caller that names its path itself and so needs no subshell to read it.
shared_make() {
  local dir=$BATS_RUN_TMPDIR/shared new
  [[ ! -e $dir/$1 ]] || return 0
  mkdir -p "$dir/$(dirname "$1")"
  new=$(mktemp -d "$dir/.new.XXXXXX")
  if (($# > 1)); then cp -R "$2" "$new/it"; else cat >"$new/it" && chmod +x "$new/it"; fi
  find "$new/it" -type f -exec chmod a-w {} +
  # A file or directory another test made meanwhile stays: either is the same, and a file is
  # linked in, never moved over one already there, which would part it from its hard links.
  if [[ -d $new/it ]]; then
    mv -T "$new/it" "$dir/$1" 2>/dev/null || true
  else
    ln "$new/it" "$dir/$1" 2>/dev/null || true
  fi
  rm -rf "${new:?}"
}

# link_shared <name> <source> <dest>: <dest> as `cp -R <source> <dest>` makes it, but each file
# a hard link to the run's shared copy <name> of <source>.
link_shared() {
  shared_make "$1" "$2"
  cp -Rl "$BATS_RUN_TMPDIR/shared/$1" "$3"
}

# needs_command <command> <why>: for a test that needs a tool CI installs. With <command> on PATH it
# returns; else under CI=true it fails the test with "<command> is not on PATH, and CI installs it:
# <why>", so a job that lost the install shows a failure and not a skip; else it skips with "no
# <command> on PATH", as on a developer's machine without the tool.
needs_command() {
  command -v "$1" >/dev/null && return 0
  if [[ ${CI:-} == true ]]; then
    echo "$1 is not on PATH, and CI installs it: $2" >&2
    return 1
  fi
  skip "no $1 on PATH"
}

# without_command <command>: PATH with no <command> on it, each directory that holds one linked
# into a copy without it.
without_command() {
  local dir copy n=0 path=''
  local -a parts
  IFS=: read -ra parts <<<"$PATH"
  for dir in "${parts[@]}"; do
    if [[ -x $dir/$1 ]]; then
      copy=$BATS_TEST_TMPDIR/no-$1/$((n++))
      mkdir -p "$copy"
      find "$dir" -mindepth 1 -maxdepth 1 ! -name "$1" -exec ln -s {} "$copy"/ \;
      dir=$copy
    fi
    path+=${path:+:}$dir
  done
  PATH=$path
}

# stub_command <cmd>...: each <cmd> on the sandbox's PATH is the logging stub, tests/helpers/stub.
stub_command() {
  local cmd
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  for cmd; do ln -f "$BATS_RUN_TMPDIR/shared/stub" "$BATS_TEST_TMPDIR/stubs/$cmd"; done
}

# The commands every sandbox stubs, and the run's shared directory of them, made once: each file
# a hard link to the shared stub, so a sandbox links them all in with one cp, as stub_command
# would one by one.
SANDBOX_STUBS=(busctl claude curl gh launchctl op systemctl systemd-run)
shared_stubs() {
  local dir=$BATS_RUN_TMPDIR/shared new cmd
  [[ ! -e $dir/stubs ]] || return 0
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  new=$(mktemp -d "$dir/.new.XXXXXX")
  mkdir "$new/it"
  for cmd in "${SANDBOX_STUBS[@]}"; do ln "$dir/stub" "$new/it/$cmd"; done
  # A directory another test made meanwhile stays: either is the same.
  mv -T "$new/it" "$dir/stubs" 2>/dev/null || true
  rm -rf "${new:?}"
}

# check_passes_unchained: team-log --check passes the team home's ledger read with v, writer and
# prev deleted, for a test that writes fixture lines by hand after appended ones, outside the Rust
# append, which the chain would name; its output names the copy, unchained.jsonl.
check_passes_unchained() {
  jq -c 'del(.v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/unchained.jsonl"
  run_bin -0 team-log --check "$BATS_TEST_TMPDIR/unchained.jsonl"
}

# schema_version: the ledger's current schema version, one per step of the checkout's upcast
# chain (crates/team-model/src/upcast.rs), so a test need not change when it is raised.
schema_version() {
  sed -n 's/^const STEPS: \[Step; \([0-9][0-9]*\)\].*/\1/p' "$REPO_ROOT/crates/team-model/src/upcast.rs"
}

# copy_bin <dest>: a copy of this checkout's bin/ at <dest>, its files linked to the run's shared
# copy (link_shared), but for bin/lib/review-app, bin/lib/review-app-repos and
# bin/lib/worker-login: a copy has the reviewer App and the worker login off, and lists no
# repository for the App, until the test turns them on (review_app_on, review_app_lists,
# worker_login_on), whatever this checkout commits.
copy_bin() {
  link_shared bin "$REPO_ROOT/bin" "$1"
  rm -f "$1/lib/review-app" "$1/lib/review-app-repos" "$1/lib/worker-login"
}

# Build the test's sandbox and point TEAM_HOME, HOME and PATH into it, untraced. A sandbox runs
# in every test's setup, so it starts as few processes as it can: builtins write its files, one
# mkdir makes its directories and one cp links its stubs in.
sandbox() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced sandbox "$@"; return; }
  # macOS keeps temporary directories under /var, a symlink to /private/var, and the scripts see
  # the resolved path (from pwd, git or realpath): resolve it once, so every path a test builds
  # from BATS_TEST_TMPDIR is the one the scripts print, on Linux and macOS alike. cd -P resolves
  # it as realpath does, with no process, and the test's directory and OLDPWD are put back.
  local here=$PWD back=${OLDPWD-}
  cd -P -- "$BATS_TEST_TMPDIR" || return
  BATS_TEST_TMPDIR=$PWD
  cd -- "$here" || return
  OLDPWD=$back
  # The resolved directory, which spares guard_sandbox a realpath of it.
  SANDBOX_ROOT=$BATS_TEST_TMPDIR
  local root=$BATS_TEST_TMPDIR
  # The ledger reads a path under /home/<user>/ or /Users/<user>/ as under some machine's HOME
  # (local_path in bin/lib/ledger.jq), so a sandbox there would see its own paths moved.
  if [[ $root =~ ^/(home|Users)/[^/]+/ ]]; then
    echo "sandbox: the test's directory $root is under a home directory, whose paths the ledger" \
      "reads as any machine's HOME; run the tests with TMPDIR outside /home and /Users (e.g. TMPDIR=/tmp)" >&2
    return 1
  fi
  export TEAM_HOME=$root/team HOME=$root/home
  export STUB_CALLS=$root/calls STUB_FIXTURES=$root/fixtures
  # The run's one teamd and one team (prebuilt_for_tests, above), whichever code checkout a test
  # runs, each through a launcher that starts the test's own teamd serve on its first append or
  # team status (tests/helpers/teamd-for-tests and team-for-tests). The service's socket is under
  # the test's own runtime directory.
  export TEAMD_FOR_TESTS TEAM_TEAMD=$REPO_ROOT/tests/helpers/teamd-for-tests XDG_RUNTIME_DIR=$root/run
  export TEAM_CLI_FOR_TESTS TEAM_CLI=$REPO_ROOT/tests/helpers/team-for-tests
  # The library's system tool directories (treehouse's /usr/local/bin on Arch) are under this
  # directory, so a PATH a test trims never gets the machine's own tools back, its 1Password CLI
  # above all (tool_dirs in bin/lib/team.sh).
  export TEAM_SYSTEM_ROOT=$root/system
  export TEAM_CGROUP_ROOT=$root/cgroup-root
  # Every script under test and every inner bats makes its temporary files in the test's own
  # directory, which bats removes, never in the TMPDIR the suite was started with.
  export TMPDIR=$root/tmp
  # Its HOME goes with the test too, so a real cargo in one starts no compiler cache server, which
  # would keep both.
  export RUSTC_WRAPPER=
  # A test that does set it reaches for a server on a port nothing listens on, never the
  # machine's, nor the socket or slice a session gave its own.
  export SCCACHE_SERVER_PORT=1
  unset SCCACHE_SERVER_UDS TEAM_SCCACHE_SLICE
  mkdir -p "$TEAM_HOME" "$HOME/.claude/channels/discord" "$HOME/.config/agent-team" "$STUB_CALLS" "$STUB_FIXTURES" \
    "$TEAM_CGROUP_ROOT/proc" "$TMPDIR" "$XDG_RUNTIME_DIR"
  : >"$TEAM_HOME/ledger.jsonl"
  echo "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN" >"$HOME/.claude/channels/discord/.env"
  # The content scanner's owner's details, an empty list (scan_values_empty), written by a builtin:
  # the sandbox's team home has no registry yet, so no markers file.
  echo "$SCAN_OWNER_EMPTY" >"$HOME/.config/agent-team/owner-details.json"

  # claude, gh, curl, op, systemctl, launchctl, busctl and systemd-run are the logging stub, as
  # stub_command makes it, all linked in at once from the run's shared directory of them.
  shared_stubs
  cp -Rl "$BATS_RUN_TMPDIR/shared/stubs" "$root/stubs"
  export PATH=$root/stubs:$PATH
  # The user manager's D-Bus answers every call with a job (fake_placement makes it move the
  # processes), and the cgroup tree and /proc team-capacity reads are under TEAM_CGROUP_ROOT, empty
  # until a test writes them (user_controllers, fake_process), never the machine's own.
  # team-capacity place <id> waits for nothing, as with no ids, unless a test of the wait sets
  # its seconds: most launches' stubs never list the session they start.
  stub_reply busctl 'o "/org/freedesktop/systemd1/job/1"'
  export TEAM_CAPACITY_PLACE_SECONDS=0
  # systemd-run starts no scope: it runs the command after --, in place, as `--scope` does, or, once
  # $STUB_FIXTURES/systemd-run-refuse exists, fails as one the user manager refused. Its fixture is
  # the file stub_script would write, written by printf, which starts no cat.
  printf '%s\n' 'if [[ -e $STUB_FIXTURES/systemd-run-refuse ]]; then' \
    '  echo "Failed to start transient scope unit: Access denied" >&2' \
    '  exit 1' \
    'fi' \
    'while (($#)) && [[ $1 != -- ]]; do shift; done' \
    'shift' \
    'exec "$@"' >"$STUB_FIXTURES/systemd-run.sh"

  # The machine team-capacity reads its load from (its seams): no process, 12 cores and 24 GiB of 32
  # available, and a Docker socket nothing listens on, so no reading depends on the machine the
  # suite runs on, macOS (whose sysctl and vm_stat TEAM_MEMINFO stands for too) or Linux, and no
  # test reaches its Docker unless it stubs one (helpers/docker).
  export TEAM_READING_PROCS=$root/procs TEAM_READING_CPUS=12 TEAM_MEMINFO=$root/meminfo
  # A 5-minute load of 6.00, 0.5 per core on the 12: never the cores full, whatever the machine's.
  export TEAM_LOADAVG=$root/loadavg
  echo '6.00 6.00 6.00 1/200 4242' >"$TEAM_LOADAVG"
  # This boot's start (boot_time): the epoch's, so no launch or job is from before it, whenever
  # the machine under the tests started; a test of a restart sets its own.
  export TEAM_BOOT_TIME=0
  export DOCKER_HOST=unix://$root/no-docker.sock
  # The memory pressure signal, a file not written: normal, whatever the machine's is. A test of the
  # signal writes its word there, or unsets this and writes the files under TEAM_CGROUP_ROOT.
  export TEAM_PRESSURE=$root/pressure
  : >"$TEAM_READING_PROCS"
  printf 'MemTotal:       %s kB\nMemFree:         1048576 kB\nMemAvailable:   %s kB\n' $((32 * 1024 * 1024)) \
    $((24 * 1024 * 1024)) >"$TEAM_MEMINFO"

  # The scripts' clock seams stand at one instant, 2026-11-15T12:00:00Z, so no fixture date (a
  # review date, an until, an age, a queue item's after:) falls due on the real clock:
  # team-current's, team-sweep's, the nightly suite's, team-tokens export's, the compact hold's and
  # team-digest's, the last two in epoch seconds as compact-hold.sh and team-digest read them.
  # A test of the real clock unsets one; tests/repo.bats holds that every TEAM_*_NOW and
  # TEAM_*_TODAY seam of bin/ is here. The time zone is UTC, as CI's is, so that instant is
  # noon on every machine, outside the hours from 01:00 to 03:59 local time in which the
  # heartbeat's suite step starts a run.
  export TZ=UTC0
  export TEAM_CURRENT_NOW=2026-11-15T12:00:00Z TEAM_SWEEP_NOW=2026-11-15T12:00:00Z
  export TEAM_NIGHTLY_SUITE_NOW=2026-11-15T12:00:00Z TEAM_TOKENS_NOW=2026-11-15T12:00:00Z
  export TEAM_COMPACT_HOLD_NOW=1794744000 TEAM_DIGEST_NOW=1794744000

  # git reads only the sandbox's config: user.name "Team Test", user.email
  # team-test@example.invalid, init.defaultBranch main, advice.detachedHead false and
  # maintenance.auto false, written as the file five `git config --global` calls would write.
  # Automatic maintenance detaches and writes on after its git command returned, under a test that
  # reads each file of the repository, as files_state does.
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
  printf '[user]\n\tname = Team Test\n\temail = team-test@example.invalid\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n[maintenance]\n\tauto = false\n' \
    >"$HOME/.gitconfig"

  # nvm lives under HOME unless NVM_DIR says otherwise: the real one must not leak in, nor the
  # heavy run tests/run holds (team-heavy), nor the session's waits for its own runs, nor the role
  # and task of the session running the suite (worker_refusal), nor the parallelism team-checks
  # gives the suite (TEAM_JOBS), nor a bound on Docker's answers (TEAM_DOCKER_SECONDS), nor the
  # heartbeat job's mark (TEAM_HEARTBEAT_JOB), nor the id of the Claude session running the suite
  # (CLAUDE_CODE_SESSION_ID, team-sweep's own), nor the timings CI's shard splits by
  # (TESTS_TIMINGS).
  unset TEAM_COORDINATOR_CHANNEL TEAM_INTERVIEW_CHANNEL TEAM_ASSISTANT_CHANNEL TEAM_TOPIC_CHANNEL TEAM_DISCORD_API CLAUDE_PROJECT_DIR NVM_DIR TEAM_HEAVY_HELD TEAM_HEAVY_WAIT_MINUTES TEAM_HEAVY_ASK_SECONDS TEAM_HEAVY_RECHECK_SECONDS TEAM_TEST_WAIT_MINUTES TEAM_RUN_ENTRY
  unset AGENT_TEAM_ROLE AGENT_TEAM_TASK TEAM_JOBS TEAM_DOCKER_SECONDS TEAM_HEARTBEAT_JOB CLAUDE_CODE_SESSION_ID TESTS_TIMINGS
  # The config, state and cache directories and Claude Code's config directory are HOME's, as the
  # sandbox's HOME is, and so is Go's build cache (GOCACHE, or one an env file GOENV names sets),
  # which every heartbeat run's team-janitor disk trims.
  unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME CLAUDE_CONFIG_DIR GOCACHE GOENV
  # A write-confined session running the suite gives its commands variables of its own
  # (bin/lib/confine.py) that mark them as confined, name a path of that session or change how
  # Chrome starts: with them a test's ledger_append would spool to that session's real relay. The
  # toolchain and tool cache directories it also names stay, but for XDG_CACHE_HOME, unset above.
  unset AGENT_TEAM_CONFINE_WRITES AGENT_TEAM_CONFINE_SHELL AGENT_TEAM_CONFINE_PREFIX AGENT_TEAM_LEDGER_RELAY MAC_CHROMIUM_TMPDIR CHROME_DEVTOOLS_AXI_CHROME_ARGS
  guard_sandbox
}

# The content scanner's values files with nothing to look for (bin/lib/content-scan's header):
# the owner's details file, and a markers file for each project of the team home's projects.toml,
# none when it has none: scan_values_empty
SCAN_OWNER_EMPTY='{"schema": "team-owner-details/1", "details": []}'
scan_values_empty() {
  local project
  mkdir -p "$HOME/.config/agent-team"
  echo "$SCAN_OWNER_EMPTY" >"$HOME/.config/agent-team/owner-details.json"
  [[ -e $TEAM_HOME/projects.toml ]] || return 0
  while IFS= read -r project; do
    mkdir -p "$TEAM_HOME/projects/$project"
    echo '{"schema": "team-real-data-markers/1", "markers": []}' >"$TEAM_HOME/projects/$project/real-data-markers.json"
  done < <(TEAM_HOME=$TEAM_HOME "$TEAM_CLI_FOR_TESTS" project --list)
}

# <n> characters of a fixed mix of letters and digits (or of <alphabet>), for a made-up secret:
# secret_chars <n> [<alphabet>]
secret_chars() {
  local set=${2:-aZ3kQ9mW2xR7tY5uP8nB4vC6hJ1} out=''
  while ((${#out} < $1)); do out+=$set; done
  printf '%s' "${out:0:$1}"
}

# A value the pattern <id> of bin/lib/content-patterns.json matches, built at run time from parts,
# so no committed file holds one that gitleaks or the data job would read; it prints nothing for an
# id it has no builder for: secret_for <id>
secret_for() {
  case $1 in
    private-key) printf '%s' "-----BEG""IN RSA PRIV""ATE KEY-----" ;;
    github-token) printf '%s' "gh""p_$(secret_chars 36)" ;;
    github-pat) printf '%s' "github""_pat_$(secret_chars 22)_$(secret_chars 30)" ;;
    sk-key) printf '%s' "sk""-ant-api03-$(secret_chars 40)" ;;
    aws-access-key) printf '%s' "AK""IA$(secret_chars 16 ABCDEFGHJ234567)" ;;
    jwt) printf '%s' "ey""J$(secret_chars 20).ey""J$(secret_chars 30).$(secret_chars 25)" ;;
    discord-token) printf '%s' "$(secret_chars 26).$(secret_chars 6).$(secret_chars 38)" ;;
    slack-token) printf '%s' "xo""xb-$(secret_chars 12 0123456789)-$(secret_chars 24)" ;;
    google-api-key) printf '%s' "AI""za$(secret_chars 35)" ;;
    stripe-key) printf '%s' "sk""_live_$(secret_chars 24)" ;;
    op-service-account) printf '%s' "op""s_$(secret_chars 60)" ;;
    npm-token) printf '%s' "np""m_$(secret_chars 36)" ;;
    url-credentials) printf '%s' "https://deploy:$(secret_chars 12)@example.com/x" ;;
    env-assignment) printf '%s' "API_""TOKEN=$(secret_chars 20)" ;;
  esac
}

# The fixture registry (tests/fixtures/projects.toml) as the team home's projects.toml, and the
# content scanner's values files with nothing to look for (scan_values_empty), so a script that
# reaches the scanner gets past its real-data check: scan_registry
scan_registry() {
  cp "$TESTS_DIR/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  scan_values_empty
}

# Fail unless TEAM_HOME and HOME are inside this test's temporary directory, so no test can
# reach the real team home or the real HOME, each path judged as `realpath -m` resolves it.
# run_bin guards every script a test runs, so the sandbox's own case is one test that starts no
# process: each path one part below the sandbox's resolved directory, neither . nor .. nor a
# symlink, which realpath would leave as it is. One test, since bats traces each command a test's
# functions run, at about a tenth of a millisecond: a builtin walk of a deeper path costs more
# than the realpath it would spare.
guard_sandbox() {
  local root=${SANDBOX_ROOT:-} var path
  [[ -n $root && $root == "$BATS_TEST_TMPDIR" ]] || root=$(realpath "$BATS_TEST_TMPDIR")
  [[ ${TEAM_HOME:-} == "$root"/+([!/]) && ${HOME:-} == "$root"/+([!/]) && ${TEAM_HOME##*/} != @(.|..) &&
    ${HOME##*/} != @(.|..) && ! -L $TEAM_HOME && ! -L $HOME ]] && return 0
  for var in TEAM_HOME HOME; do
    path=$(realpath -m -- "${!var:-/}")
    if [[ $path != "$root"/* ]]; then
      echo "sandbox guard: $var=${!var:-} is outside the test's directory $root" >&2
      return 1
    fi
  done
}

# Run a script from this checkout's bin/ (or from CODE_CHECKOUT's, when a test made a code
# checkout of its own) with bats' `run`, after the sandbox guard.
# Leading options go to `run` (e.g. `run_bin -2 team-thread`, `run_bin --separate-stderr ...`).
# team-resume fast-forwards the checkout it runs from, so it runs only from a code checkout of the
# test's own (code_checkout), but for --help.
run_bin() {
  local opts=()
  while [[ $1 == -* ]]; do opts+=("$1"); shift; done
  guard_sandbox || return 1
  if [[ $1 == team-resume && ${2:-} != --help && -z ${CODE_CHECKOUT:-} ]]; then
    echo "run_bin: team-resume fast-forwards its code checkout, so it runs only from the test's own: call code_checkout first" >&2
    return 1
  fi
  run "${opts[@]}" "${CODE_CHECKOUT:-$REPO_ROOT}/bin/$1" "${@:2}"
}

# Make CODE_CHECKOUT, a code checkout of the test's own for run_bin to run from, so a script that
# fast-forwards its code checkout never touches this one: <checkout> when given (a clone with an
# origin), else a clone on dev of a bare origin standing in for GitHub, CODE_ORIGIN
# ($BATS_TEST_TMPDIR/code-origin.git), with one commit. Either way it gets a copy of the code the
# scripts read from their checkout (bin/, roles/, settings/, templates/, plugins/, toolkits/,
# coordinator.settings.json and assistant.settings.json), which git ignores there: code_checkout
# [<checkout>]
code_checkout() {
  export CODE_CHECKOUT CODE_ORIGIN
  if [[ -n ${1:-} ]]; then
    CODE_CHECKOUT=$(realpath "$1")
  else
    CODE_ORIGIN=$BATS_TEST_TMPDIR/code-origin.git
    CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    git init -q --bare -b dev "$CODE_ORIGIN"
    git clone -q "$CODE_ORIGIN" "$CODE_CHECKOUT" 2>/dev/null
    git -C "${CODE_CHECKOUT:?}" checkout -q -B dev
    echo "code" >"$CODE_CHECKOUT/README.md"
    git -C "${CODE_CHECKOUT:?}" add README.md
    git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: start the code"
    git -C "${CODE_CHECKOUT:?}" push -q -u origin dev
  fi
  local path exclude
  exclude=$(git -C "${CODE_CHECKOUT:?}" rev-parse --path-format=absolute --git-path info/exclude)
  copy_bin "$CODE_CHECKOUT/bin"
  for path in roles settings templates plugins toolkits coordinator.settings.json assistant.settings.json; do
    cp -R "$REPO_ROOT/$path" "$CODE_CHECKOUT/$path"
  done
  printf '/%s\n' bin roles settings templates plugins toolkits coordinator.settings.json assistant.settings.json >>"$exclude"
}

# with_lifecycle_from <time|null>: the lifecycle table's cutover for the rest of the test, as
# TEAM_LIFECYCLE_FROM, which teamd reads in place of the table's lifecycle_from: <time> refuses
# from it on (2026-01-01T00:00:00Z refuses every test event), null warns only, whatever
# bin/lib/lifecycle.json says, so a test that asserts a mode holds through the cutover. teamd serve
# reads it at its start, so the test's service is stopped and the next append starts one that
# reads it.
with_lifecycle_from() {
  export TEAM_LIFECYCLE_FROM=$1
  teamd_test_stop
}

# pause <seconds>: wait that long with the machine's sleep, PAUSE_SLEEP, taken as this file loads,
# before a test stubs sleep, so a helper's wait holds in a test that does.
pause() {
  "$PAUSE_SLEEP" "$1"
}

# wait_for_condition [--alive <pid>] <seconds> <what> [!] <command>...: the tests' shared bounded
# wait. It asks <command> (with !, whether it fails) until it holds, pausing 0.05 seconds after
# each ask that finds it does not, and returns 1 saying "waited <seconds> s for <what>" on stderr
# once <seconds> of pauses have passed, so a wait that runs out fails where it is and names what
# never happened. The bound is a count of pauses and no clock: a loaded machine stretches each
# ask, so the wait is at least <seconds> long and only turns a hang into a failure.
# <command> is a function, a builtin or a program, run in the caller's shell at each ask with its
# output dropped: a function may set the caller's variables, and a [[ ]], a pipeline or a
# substitution to read afresh at each ask goes in a function. The ask is a condition, so errexit
# is off inside such a function and its last status is the answer: an earlier command of it that
# must hold is chained with && or followed by "|| return 1". With --alive the wait also ends
# once process <pid> has ended without the condition holding, returning 1 and naming it. It
# pauses with pause, so a test's sleep stub does not reach it, and returns 2 on a usage error.
wait_for_condition() {
  local _wait_alive='' _wait_paused=0 _wait_refused=''
  if [[ ${1-} == --alive ]]; then
    [[ ${2-} =~ ^[0-9]+$ ]] || _wait_refused="--alive takes a process id, got '${2-}'"
    _wait_alive=${2-}
    shift "$(($# < 2 ? $# : 2))"
  fi
  local _wait_seconds=${1-} _wait_what=${2-}
  shift "$(($# < 2 ? $# : 2))"
  local _wait_command=${1-}
  [[ $_wait_command != '!' ]] || _wait_command=${2-}
  if [[ -n $_wait_refused ]]; then
    :
  elif [[ ! $_wait_seconds =~ ^[1-9][0-9]*$ ]]; then
    _wait_refused="<seconds> is a whole number from 1, got '$_wait_seconds'"
  elif [[ -z $_wait_command ]]; then
    _wait_refused="no command to ask"
  elif [[ ! $(type -t -- "$_wait_command") =~ ^(function|builtin|file)$ ]]; then
    # Under ! a command that cannot run would read as one that failed, and the wait would pass.
    _wait_refused="$_wait_command is no function, builtin or program (a [[ ]] or a pipeline goes in a function)"
  fi
  if [[ -n $_wait_refused ]]; then
    printf '%s\n' "wait_for_condition: $_wait_refused" \
      "usage: wait_for_condition [--alive <pid>] <seconds> <what> [!] <command>..." >&2
    return 2
  fi
  until _wait_holds "$@"; do
    if [[ -n $_wait_alive ]] && ! kill -0 "$_wait_alive" 2>/dev/null; then
      # The process may have made the condition true as its last act.
      if _wait_holds "$@"; then return 0; fi
      echo "stopped waiting for $_wait_what: process $_wait_alive ended" >&2
      return 1
    fi
    if ((_wait_paused++ >= _wait_seconds * 20)); then
      echo "waited $_wait_seconds s for $_wait_what" >&2
      return 1
    fi
    pause 0.05
  done
}

# _wait_holds [!] <command>...: one ask of wait_for_condition's: whether <command> succeeds, with
# ! whether it fails, its output dropped.
_wait_holds() {
  if [[ $1 == '!' ]]; then
    if "${@:2}"; then return 1; fi
  else
    "$@"
  fi
} >/dev/null 2>&1

# lock_held <file>: whether <file> is there and a process holds a lock on it.
lock_held() {
  [[ -e $1 ]] && ! flock -n "$1" true
}

# runs_command <pid> <text>: whether process <pid>'s command line holds <text>.
runs_command() {
  [[ $(ps -o args= -p "$1") == *"$2"* ]]
}

# process_ended <pid>: whether process <pid> is gone, or at most a zombie its parent has yet to
# reap, as a process another killed is for a moment; read with the machine's ps (command -p),
# since a test's ps stub answers for every pid.
process_ended() {
  local stat
  stat=$(command -p ps -o stat= -p "$1" || true)
  [[ -z $stat || $stat == Z* ]]
}

# teamd_test_stop: end TEAM_HOME's teamd serve, which the test's first append started
# (tests/helpers/teamd-for-tests), at once: TERM to the pid its instance lock names, then wait for
# it to let the lock go and then for the process to be gone (or a zombie its parent has yet to
# reap), which it is not the moment the lock is free, read with the machine's ps (command -p), which
# a test's ps stub, answering every pid as a live process, would keep waiting. The waits are on
# those events and on no clock: teamd's own stop may take as long as the bounds on its drain, loops,
# writer, lease watch, connections and runtime allow, and a loaded machine stretches it, so the wait
# on the process has a bound of 30 seconds that only turns a hang into a failure, saying what it
# waited for. Nothing when none serves the home.
teamd_test_stop() {
  local instance pid
  instance=$(teamd_test_instance) || return 0
  lock_held "$instance" || return 0
  read -r pid <"$instance" || return 0
  kill -TERM "$pid" 2>/dev/null || return 0
  flock "$instance" true
  wait_for_condition 30 "teamd (pid $pid) to end after its TERM" process_ended "$pid"
}

# One heartbeat of teamd's own, as the machine runs it: a teamd that finds the health record's last
# run over five minutes old starts team-timers run at once, as its child. Returns when that run has
# ended and that teamd has stopped; its lines are the last in heartbeat.log. The test has made
# heartbeat-enabled, which is away while the run is under way, so that no five-minute mark starts a
# second one; a run that reads the flag or removes it finds none, so no test of that uses this.
teamd_heartbeat() {
  local tick started ended state=$HOME/.local/state/agent-team record flag
  record=$state/health.json flag=$state/heartbeat-enabled
  teamd_test_stop
  if [[ -e $record ]]; then
    jq '.last_run.start = (now - 6 * 60 | floor | todate)' "$record" >"$record.new"
    mv "$record.new" "$record"
  fi
  started=$(heartbeats_started) ended=$(heartbeats_ended)
  TEAMD_TEST_HEARTBEAT=1 TEAMD_TEST_IDLE_EXIT=60 run_bin -0 team status
  for ((tick = 0; tick < 600; tick++)); do
    if [[ -e $flag ]] && (($(heartbeats_started) > started)); then
      mv "$flag" "$BATS_TEST_TMPDIR/heartbeat-enabled"
    fi
    if (($(heartbeats_ended) > ended)); then
      teamd_test_stop
      [[ -e $flag ]] || mv "$BATS_TEST_TMPDIR/heartbeat-enabled" "$flag"
      return 0
    fi
    pause 0.1
  done
  echo "teamd's heartbeat did not end in a minute" >&2
  return 1
}

# How many heartbeat runs the test's teamds have logged the start of.
heartbeats_started() {
  teamd_logged 'heartbeat: team-timers run started at'
}

# How many heartbeats the test's teamds have logged the end of.
heartbeats_ended() {
  teamd_logged 'heartbeat: the run started at .* ended at'
}

# How many lines of the test's teamds' logs match <pattern>.
teamd_logged() {
  cat "$HOME"/.local/state/agent-team/teamd/teamd.log.* 2>/dev/null | grep -c "$1" || true
}

# as_launch <session> <command>...: runs <command> as a process of the launch of <session> (its 8
# hex), under the shell that calls it, which the test's teamd serve lists for the while as that
# launch's Claude process (tests/helpers/teamd-bin/claude), its session id
# <session>-0000-4000-8000-000000000000, as CLAUDE_CODE_SESSION_ID says too: so teamd takes a report
# the command's team mcp sends over its socket, or its team lease command, as that launch's. Run it
# under run, whose subshell is a new process each time, so no listing teamd cached names it for
# another launch:
# run [-N] as_launch <session> <command>...
as_launch() {
  local list=$BATS_TEST_TMPDIR/teamd-sessions.json session=$1 status=0
  jq -cn --arg s "$session" --argjson pid "$BASHPID" \
    '[{id: $s, sessionId: "\($s)-0000-4000-8000-000000000000", pid: $pid, kind: "background", status: "busy", state: "working"}]' \
    >"$list.next"
  mv "$list.next" "$list"
  CLAUDE_CODE_SESSION_ID=$session-0000-4000-8000-000000000000 "${@:2}" || status=$?
  rm -f "$list"
  return "$status"
}

# refuses_workers <does> <command>...: runs <command> as a planner, a builder, a reviewer and an ops
# worker of T7 (as_launch), and holds that it exits 1, says that such a session <does>, and adds
# nothing to the ledger but the launches this logs on its first call in a test.
refuses_workers() {
  local ledger=$TEAM_HOME/ledger.jsonl role session before launches
  launches='["planner", "a0000007"], ["builder", "c0000007"], ["reviewer", "d0000007"], ["ops", "e0000007"]'
  if ! grep -qs '"session":"a0000007"' "$ledger"; then
    jq -cn "($launches) as [\$role, \$session]
      | {ts: \"2026-10-01T10:00:06Z\", task: \"T7\", event: \"launch\", role: \$role, session: \$session, worktree: \"/w/7\", toolkits: []}" \
      >>"$ledger"
    # Lines written outside teamd are known to its sessions only once a job of its writer replays
    # them, which a read of the queue sends, so no refusal below waits on a pass of teamd's own.
    "$REPO_ROOT/bin/team" queue list >/dev/null 2>&1 || true
  fi
  before=$(cat "$ledger")
  while read -r role session; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run -1 --separate-stderr as_launch "$session" "${@:2}"
    # shellcheck disable=SC2154 # stderr is bats' run's
    assert_equal "$stderr" "$([[ $role == ops ]] && echo an || echo a) $role session $1: that is the coordinator's; send it your message"
  done < <(jq -rn "($launches) | join(\" \")")
  assert_equal "$(cat "$ledger")" "$before"
}

# mcp_report <task> <session> <name> <arguments JSON>: one report tool call as the launch of
# <session> (as_launch) named <name>, through team mcp on stdin to the test's teamd serve, which it
# starts when none runs; leaves team mcp's answer in ANSWER, the id of the report in id, the one
# report_id of the ledger's lines the call added, and its record, as team report show --json
# answers it from the ledger, in VERDICT; both empty for a refused report, which logs no line, and
# a failure for any other answer that adds no line.
mcp_report() {
  local ledger=$TEAM_HOME/ledger.jsonl count
  "$TEAM_CLI" status >/dev/null
  count=$(wc -l <"$ledger")
  run -0 --separate-stderr as_launch "$2" "$TEAM_CLI" mcp --task "$1" --session "$3" < <(
    echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bats","version":"1"}}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    jq -c '{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: "report", arguments: .}}' <<<"$4"
  )
  # shellcheck disable=SC2154 # lines is bats' run's
  assert_equal "${#lines[@]}" 2
  ANSWER=${lines[1]}
  id=$(tail -n +"$((count + 1))" "$ledger" | jq -r '.report_id // empty' | sort -u)
  VERDICT=
  if [[ -z $id ]]; then
    jq -e '.result.isError and (.result.content[0].text | startswith("refused: "))' <<<"$ANSWER" >/dev/null || {
      echo "mcp_report: the ledger has no new report line, and team mcp answered $ANSWER" >&2
      return 1
    }
    return 0
  fi
  [[ $id =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || {
    echo "mcp_report: not one report id in the ledger's new lines: $id; team mcp answered $ANSWER" >&2
    return 1
  }
  # shellcheck disable=SC2034 # VERDICT is the caller's
  VERDICT=$("$TEAM_CLI" report show "$1" "$id" --json) || {
    echo "mcp_report: team report show $1 $id --json failed" >&2
    return 1
  }
}

# seeded_probe: the path of the lease watch's probe when tests/helpers/team-for-tests wrote it,
# which it does afresh at each call of teamd's gate; nothing when there is none or the test wrote
# it.
seeded_probe() {
  local probe=$HOME/.local/state/agent-team/probe.json
  if [[ -e $probe && $(<"$probe") =~ '"seeded":'\ ?true ]]; then printf '%s\n' "$probe"; fi
}

# state_but_teamd: the names in ~/.local/state/agent-team, one a line, but those of the teamd
# serve the test's appends start: TEAM_HOME's instance lock and the teamd directory of its logs,
# those of its door (discord_stub): doors/ of its token and door-discord/ of its logs, and the
# seeded_probe; nothing when the directory is gone. For a test that a script keeps no state of its
# own there: assert_equal "$(state_but_teamd)" "".
state_but_teamd() {
  local state=$HOME/.local/state/agent-team instance
  [[ -d $state ]] || return 0
  instance=$(teamd_test_instance) || instance=''
  find "$state" -mindepth 1 -maxdepth 1 ! -path "$instance" ! -path "$state/teamd" ! -path "$state/doors" \
    ! -path "$state/door-discord" ! -path "$(seeded_probe)" -printf '%f\n' | sort
}

# ci_wait_ends <outcome> <head> [<status>] [<text>] [<failures as JSON>]: run_bin runs from a code
# checkout whose team-ci-wait is the logging stub, printing team-ci-wait --json's object of that
# end (schema team-ci-wait/1; text "team-ci-wait: <outcome>" by default, failures [] by default)
# and exiting <status> (default 0) on every call, for a test of a script that waits with it
# (team-next T<n> --ci). It is CODE_CHECKOUT when a test made one (code_checkout first), else a
# copy of bin/ made here, as with_lifecycle_from's; its calls are stub_calls team-ci-wait.
# The checkout's team-merge, which a passed end runs, is the logging stub too, silent with exit 0
# until the test gives it a reply (stub_reply or stub_script team-merge), its calls stub_calls
# team-merge; REAL_TEAM_MERGE=1 leaves the checkout its own.
ci_wait_ends() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/ci-wait-code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-ci-wait"
  if [[ -z ${REAL_TEAM_MERGE:-} ]]; then
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-merge"
    [[ -e $STUB_FIXTURES/team-merge.status || -e $STUB_FIXTURES/team-merge.sh ]] || echo 0 >"$STUB_FIXTURES/team-merge.status"
  fi
  stub_reply team-ci-wait "$(jq -cn --arg o "$1" --arg h "$2" --arg t "${4:-team-ci-wait: $1}" --argjson f "${5:-[]}" \
    '{schema: "team-ci-wait/1", outcome: $o, head: (if $h == "" then null else $h end), text: $t, failures: $f}')" "${3:-0}"
}

# review_app_on: the reviewer App on for the scripts run_bin runs: CODE_CHECKOUT (a copy of bin/
# made here when the test made none) gets bin/lib/review-app, id 123456 and slug team-reviewer,
# and its bin/team-review-check is the logging stub (tests/helpers/stub), its calls in
# $STUB_CALLS/team-review-check.log, printing check run 4242 until the test gives it another
# fixture (stub_reply or stub_script team-review-check).
review_app_on() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  rm -f "$CODE_CHECKOUT/bin/lib/review-app" "$CODE_CHECKOUT/bin/team-review-check"
  printf 'id=123456\nslug=team-reviewer\n' >"$CODE_CHECKOUT/bin/lib/review-app"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-review-check"
  stub_reply team-review-check 4242
}

# review_app_lists <owner/name>...: bin/lib/review-app-repos of CODE_CHECKOUT (a copy of bin/
# made here when the test made none, which lists no repository) names those repositories, one per
# line under a comment, as the ones whose agent-review the reviewer App posts beside the team's
# own; none given, the file holds the comment alone. The shared hard link is replaced, never
# written through. It turns the App on no more than the list does: a test that needs it on calls
# review_app_on too.
review_app_lists() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  local list=$CODE_CHECKOUT/bin/lib/review-app-repos
  rm -f "$list"
  printf '%s\n' "# the test's own list" "$@" >"$list"
}

# review_app_off: the reviewer App off for the scripts run_bin runs, whatever this checkout's
# bin/lib/review-app says: CODE_CHECKOUT (a copy of bin/ made here when the test made none, which
# copy_bin makes with the App off) has no bin/lib/review-app. A test that makes its own code
# checkout (code_checkout) makes it first, since that copies bin/ with the App off too.
review_app_off() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  rm -f "$CODE_CHECKOUT/bin/lib/review-app"
}

# context_mark_is <line>...: the bin/lib/context-mark of CODE_CHECKOUT (a copy of bin/ made here
# when the test made none) holds those lines under a comment, so run_bin reads that mark. The
# shared hard link is replaced, never written through. A test that makes its own code checkout
# (code_checkout) makes it first.
context_mark_is() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  local mark=$CODE_CHECKOUT/bin/lib/context-mark
  rm -f "$mark"
  printf '%s\n' "# a mark of the test's own" "$@" >"$mark"
}

# context_mark_refusal: what a script says of CODE_CHECKOUT's bin/lib/context-mark when it does
# not read, after its own name.
context_mark_refusal() {
  echo "${CODE_CHECKOUT:?}/bin/lib/context-mark is malformed: it needs one tokens=<n> line, a whole number of tokens of six to nine digits with no leading zero, a multiple of 1000"
}

# worker_login_on [<login>]: the worker login on for the scripts run_bin runs: CODE_CHECKOUT (a
# copy of bin/ made here when the test made none) gets bin/lib/worker-login naming <login>
# (default team-worker-bot), and the sandbox's HOME gets the login's file,
# ~/.config/agent-team/gh-worker/hosts.yml (the directory mode 700, the file mode 600), of fixture
# text in gh's own format, holding no real token.
worker_login_on() {
  local login=${1:-team-worker-bot} dir=$HOME/.config/agent-team/gh-worker
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  rm -f "$CODE_CHECKOUT/bin/lib/worker-login"
  printf 'login=%s\n' "$login" >"$CODE_CHECKOUT/bin/lib/worker-login"
  mkdir -p "$dir"
  chmod 700 "$dir"
  printf '%s\n' 'github.com:' '    users:' "        $login:" "            oauth_token: fixture-token-of-$login" \
    '    git_protocol: https' "    oauth_token: fixture-token-of-$login" "    user: $login" >"$dir/hosts.yml"
  chmod 600 "$dir/hosts.yml"
}

# login_off_checkout: for the setup of a test file whose scripts read bin/lib/worker-login, so they
# run with the worker login off although this checkout commits it: CODE_CHECKOUT, and REPO_ROOT with
# it, become a copy of this checkout's files without that constant, one commit of its own on dev, so
# run_bin runs from it and every path a test reads or expects is the copy's. The files are hard
# links to the run's shared copy: replace a file, never write into it. On a tmpfs a hard link takes
# an inode as a file does, so the copy's repository is packed and the copy goes when the test ends.
# Call it after sandbox; worker_login_on then turns the login on in the copy.
login_off_checkout() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced login_off_checkout; return; }
  local shared=$BATS_RUN_TMPDIR/shared/login-off new file
  if [[ ! -d $shared ]]; then
    mkdir -p "$BATS_RUN_TMPDIR/shared"
    new=$(mktemp -d "$BATS_RUN_TMPDIR/shared/.new.XXXXXX")
    mkdir "$new/it"
    # Either tar, macOS's BSD one too: --null takes each name as it stands, and a tracked file
    # deleted from the working tree is left out here.
    git -C "${REPO_ROOT:?}" ls-files -z --cached --others --exclude-standard |
      (cd "${REPO_ROOT:?}" && while IFS= read -r -d '' file; do
        [[ ! -e $file && ! -L $file ]] || printf '%s\0' "$file"
      done | tar --null -T - -cf -) | tar -xf - -C "$new/it"
    rm -f "$new/it/bin/lib/worker-login"
    git -C "${new:?}/it" init -q -b dev
    git -C "${new:?}/it" add -A
    git -C "${new:?}/it" commit -q -m "test: this checkout with the worker login off"
    git -C "${new:?}/it" repack -adq
    # A copy another test made meanwhile stays: either is the same.
    mv -T "$new/it" "$shared" 2>/dev/null || true
    rm -rf "${new:?}"
  fi
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/login-off
  remove_checkout_at_teardown
  cp -Rl "$shared" "$CODE_CHECKOUT"
  REPO_ROOT=$CODE_CHECKOUT
}

# remove_checkout_at_teardown: makes the file's teardown, or bats' empty one, remove the test's
# login_off_checkout copy after its own work, since bats keeps a test's directory until the whole
# run ends. A run with --no-tempdir-cleanup keeps the copy.
remove_checkout_at_teardown() {
  ! declare -F teardown_before_removal >/dev/null || return 0
  local own
  own=$(declare -f teardown)
  eval "${own/#teardown/teardown_before_removal}"
  # shellcheck disable=SC2329 # bats calls it when the test ends
  teardown() {
    # Not `status`, which a `run` in the file's teardown would write.
    local teardown_status=0
    teardown_before_removal || teardown_status=$?
    [[ -z $BATS_TEMPDIR_CLEANUP ]] || rm -rf "${BATS_TEST_TMPDIR:?}/login-off"
    return "$teardown_status"
  }
}

# worker_login_off: the worker login off for the scripts run_bin runs, whatever this checkout's
# bin/lib/worker-login says: CODE_CHECKOUT (a copy of bin/ made here when the test made none, which
# copy_bin makes with the login off) has no bin/lib/worker-login. The login's file in the
# sandbox's HOME, if a test wrote one, stays, since off means no session is pointed at it.
worker_login_off() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  rm -f "$CODE_CHECKOUT/bin/lib/worker-login"
}

# The fixture records login, put together here so that no file holds one written out: records_token
records_token() {
  printf 'github%s_fixture%s\n' _pat 0Records
}

# The records login's file in the sandbox's HOME, holding records_token alone, mode 600:
# records_login_on
records_login_on() {
  local file=$HOME/.config/agent-team/records-token
  mkdir -p "${file%/*}"
  records_token >"$file"
  chmod 600 "$file"
}

# The team home's git on the records login, as team-bootstrap's machine stage sets it: the login's
# file (records_login_on), the helpers for the records repository's URL and credential.useHttpPath:
# team_home_login
team_home_login() {
  local key=credential.https://github.com/Chan-Software-Services/agent-team-records.git.helper value
  records_login_on
  git -C "${TEAM_HOME:?}" config --local --unset-all "$key" || true
  while IFS= read -r value; do
    git -C "${TEAM_HOME:?}" config --local --add "$key" "$value"
  done < <(bash -c 'source "$1/bin/lib/team.sh"; records_git_helpers' bash "$REPO_ROOT")
  git -C "${TEAM_HOME:?}" config --local credential.useHttpPath true
}

# records_over_https: the team home's origin as a clone names the records repository, its helpers
# the records login's (team_home_login), git's global github.com helper another login's, a gh that
# answers the owner login to a call with no GH_CONFIG_DIR and the session's login to any other, and
# the session on the worker login's directory. Each later clone, ls-remote, fetch or push of that
# repository logs "<subcommand> <login> <branches>" to $STUB_CALLS/records-logins, which
# records_logins prints once each, sorted: <login> is the one git has for that URL, asked with the
# call's own -C, --git-dir and -c options (records-login, owner-login, session-login, or none), and
# <branches> those of dev, lease and wip the call names, joined by commas, or -. It is then answered
# by the origin the team home had, or, with no login, fails as git does there, with what its helper
# and git say; once records_answer is called, a call on a login fails with that answer. The git stub
# is one shared file, as fails_on_call's is, reading this test's values from
# $STUB_FIXTURES/git.records-*.
records_over_https() {
  local url=https://github.com/Chan-Software-Services/agent-team-records.git origin real
  origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  # A version stub of git (tests/helpers/doctor.bash) hands its calls back to this one.
  real=$(PATH=${REAL_PATH:-$PATH} command -v git)
  git -C "${TEAM_HOME:?}" remote set-url origin "$url"
  stub_script gh <<'EOF'
[[ $* == 'auth git-credential get' ]] || return 0
if [[ -z ${GH_CONFIG_DIR+set} ]]; then password=owner-login; else password=session-login; fi
printf 'username=fixture\npassword=%s\n' "$password"
EOF
  team_home_login
  git config --global --add credential.https://github.com.helper '!echo username=fixture; echo password=session-login #'
  export GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker GH_TOKEN='' GITHUB_TOKEN=''
  printf '%s\n' "$url" >"$STUB_FIXTURES/git.records-url"
  printf '%s\n' "$origin" >"$STUB_FIXTURES/git.records-origin"
  printf '%s\n' "$real" >"$STUB_FIXTURES/git.records-real"
  printf '%s\n' "$TEAM_HOME" >"$STUB_FIXTURES/git.records-home"
  shared_make records-over-https-git <<'STUB'
#!/usr/bin/env bash
IFS= read -r url <"$STUB_FIXTURES/git.records-url"
IFS= read -r origin <"$STUB_FIXTURES/git.records-origin"
IFS= read -r real <"$STUB_FIXTURES/git.records-real"
IFS= read -r home <"$STUB_FIXTURES/git.records-home"
i=1 asked=()
while [[ ${!i:-} == -* ]]; do
  case ${!i} in
    -C | -c) asked+=("${@:i:2}") i=$((i + 2)) ;;
    --git-dir=*) asked+=("${!i}") i=$((i + 1)) ;;
    *) i=$((i + 1)) ;;
  esac
done
case ${!i:-} in
  clone | ls-remote | fetch | push)
    if [[ " $* " == *" $url "* || (" $* " == *" -C $home "* && " $* " == *" origin "*) ]]; then
      branches=''
      for branch in dev lease wip; do
        for word in "${@:i+1}"; do
          [[ $word =~ (^|[:/+=])$branch($|[:/]) ]] || continue
          branches+=${branches:+,}$branch
          break
        done
      done
      said=$(printf 'url=%s\n\n' "$url" | GIT_TERMINAL_PROMPT=0 "$real" "${asked[@]}" credential fill)
      case $said in
        *password=github_pat_*) login=records-login ;;
        *password=*) login=${said##*password=} ;;
        *) login=none ;;
      esac
      echo "${!i} $login ${branches:--}" >>"$STUB_CALLS/records-logins"
      [[ $login != none ]] || exit 128
      if [[ -e $STUB_FIXTURES/git.records-answer ]]; then
        cat "$STUB_FIXTURES/git.records-answer" >&2
        exit 128
      fi
    fi
    exec "$real" -c "url.$origin.insteadOf=$url" "$@"
    ;;
esac
exec "$real" "$@"
STUB
  ln -f "$BATS_RUN_TMPDIR/shared/records-over-https-git" "$BATS_TEST_TMPDIR/stubs/git"
}

# What a call on a login gets from GitHub after records_over_https, on stderr with git's exit 128:
# records_answer <answer>, where 401 refuses the token, 403 refuses the write, 500 is a server error
# and unreachable is no answer.
records_answer() {
  local url=https://github.com/Chan-Software-Services/agent-team-records.git
  case $1 in
    401)
      printf '%s\n' 'remote: Invalid username or token. Password authentication is not supported for Git operations.' \
        "fatal: Authentication failed for '$url/'" ;;
    403)
      printf '%s\n' 'remote: Write access to repository not granted.' \
        "fatal: unable to access '$url/': The requested URL returned error: 403" ;;
    500) echo "fatal: unable to access '$url/': The requested URL returned error: 500" ;;
    unreachable) echo "fatal: unable to access '$url/': Could not resolve host: github.com" ;;
    *) echo "records_answer: no answer is called $1" >&2; return 1 ;;
  esac >"$STUB_FIXTURES/git.records-answer"
}

records_logins() {
  sort -u "$STUB_CALLS/records-logins"
}

# An askpass that answers askpass-login and logs each question (stub_calls askpass), named to git
# in <way> and in no other: GIT_ASKPASS or SSH_ASKPASS, exported, or core.askPass, in git's global
# config: askpass_named <way>
askpass_named() {
  local askpass=$BATS_TEST_TMPDIR/stubs/askpass
  stub_command askpass
  stub_script askpass <<<'echo askpass-login'
  unset GIT_ASKPASS SSH_ASKPASS
  git config --global --unset-all core.askPass || true
  case $1 in
    GIT_ASKPASS | SSH_ASKPASS) export "$1=$askpass" ;;
    core.askPass) git config --global core.askPass "$askpass" ;;
    *) echo "askpass_named: git takes no askpass from $1" >&2; return 1 ;;
  esac
}

# plan_md T<n> [<text>]: write the task's plan, tasks/T<n>/plan.md in the sandbox's team home,
# which team-log takes a plan-approved of only when it exists.
plan_md() {
  mkdir -p "$TEAM_HOME/tasks/$1"
  printf '%s\n' "${2:-# $1 plan}" >"$TEAM_HOME/tasks/$1/plan.md"
}

# queued_line <id>...: for each proposal, the line team-open --queued writes into a plan, by which
# the plan cites it.
queued_line() {
  # shellcheck disable=SC2016 # the backticks are the line's own.
  printf 'From the queue: `%s`: a summary\n' "$@"
}

# queue_proposal <ts> <id> [<jq object of fields>]: a proposal logged by hand at <ts>, a work item
# of project proj, "the <id>", priority 1, size S, but for the fields given, its body "# <id>" in
# the proposals store; then the test's teamd stops, so the next call starts one that reads it.
queue_proposal() {
  local body hash
  body="# $2"
  hash=$(printf '%s\n' "$body" | sha256sum | cut -d' ' -f1)
  mkdir -p "$TEAM_HOME/proposals"
  printf '%s\n' "$body" >"$TEAM_HOME/proposals/$hash.md"
  queue_event "$1" team proposal-proposed "$2" "$(jq -cn --arg id "$2" --arg hash "$hash" \
    '{kind: "work", project: "proj", summary: "the \($id)", priority: 1, size: "S", body: $hash} + '"${3:-{\}}")"
}

# queue_event <ts> <task> <event> <id> [<jq object of fields>]: a proposal event logged by hand at
# <ts>, as queue_proposal: queue_event 2026-11-01T00:00:00Z team proposal-approved node-pin
# '{by: "coordinator", note: "a fix"}'.
queue_event() {
  jq -cn --arg ts "$1" --arg task "$2" --arg event "$3" --arg id "$4" \
    '{ts: $ts, task: $task, event: $event, proposal: $id} + '"${5:-{\}}" >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# opened_task T<n> [<path>]: append the task's thread and opened (project proj, path <path>,
# default feature) to the sandbox's ledger, as team-open logs them, so a test whose events a
# refusing writer (bin/lib/lifecycle.json's refusing_writers) appends has the open task the
# lifecycle table takes them on; the table is never loosened to fit a fixture. Both are dated
# 2026-01-01T00:00:00Z, before every test event, so no rule that reads the task's latest ts (a
# park's since, a Discord message's age) reads them.
opened_task() {
  jq -cn --arg task "$1" --arg path "${2:-feature}" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: $task, event: "conversation", conversation: "1563000000000000000"},
      {ts: $ts, task: $task, event: "opened", project: "proj", path: $path, type: "feat", title: "X",
       branch: "feat/\($task)-x", base: "dev", base_sha: "0000000000000000000000000000000000000000",
       worktree: "/w/\($task)"}' >>"$TEAM_HOME/ledger.jsonl"
}

# Push a commit touching <path> to <origin>'s dev from a clone of its own, as another machine's
# merge would; prints the new commit: push_to_dev <origin> <path>
push_to_dev() {
  local clone
  clone=$(mktemp -d "$BATS_TEST_TMPDIR/push.XXXXXX")
  git clone -q "$1" "$clone"
  git -C "${clone:?}" checkout -q dev
  mkdir -p "$(dirname "$clone/$2")"
  echo "$RANDOM" >>"$clone/$2"
  git -C "${clone:?}" add "$2"
  git -C "${clone:?}" commit -q -m "feat: change $2"
  git -C "${clone:?}" push -q origin dev
  git -C "${clone:?}" rev-parse HEAD
}

# Daniel's Discord id in the stub Discord's access.json (discord_stub).
DISCORD_STUB_DANIEL=757

# discord_stub [<first id>]: the test's Discord for door-discord, tests/helpers/discord-stub,
# started on a free port, its ids counting up from <first id> when given, with its fixture directory
# DISCORD_STUB_DIR ($BATS_TEST_TMPDIR/discord-api), its calls in $DISCORD_STUB_DIR/calls.jsonl, its
# base exported as TEAM_DISCORD_API, the sandbox's fake bot token as DISCORD_STUB_TOKEN; the Discord
# plugin's access.json with allowFrom [DISCORD_STUB_DANIEL]; the door's token written by teamd door
# token --door discord; and the run's door-discord, DOOR_DISCORD_FOR_TESTS (prebuilt_for_tests,
# TEAM_DOOR_DISCORD's when set). The stub exits with the shell that called discord_stub, the test's
# own (never a command substitution's), or with the test's directory, so a test may go any time
# between its calls. tests/helpers/door-for-tests then starts the door against it. A second call in
# a test keeps the stub the first started, its ids and fixtures with it.
discord_stub() {
  export DISCORD_STUB_DIR=$BATS_TEST_TMPDIR/discord-api DISCORD_STUB_TOKEN=$FAKE_DISCORD_TOKEN
  [[ -z ${TEAM_DISCORD_API:-} || ! -s $DISCORD_STUB_DIR/port ]] || return 0
  local tick port='' test_shell=$BASHPID
  # The door first, which a run builds once, so the stub's idle clock starts with the test. teamd
  # serve reads a door's token at its start, so a service the test started already is stopped, and
  # the next call starts one that reads it.
  DOOR_DISCORD_FOR_TESTS=$(prebuilt_for_tests door-discord TEAM_DOOR_DISCORD door_discord_path)
  export DOOR_DISCORD_FOR_TESTS
  "$TEAMD_FOR_TESTS" door token --door discord >/dev/null
  teamd_test_stop
  mkdir -p "$DISCORD_STUB_DIR"
  rm -f "$DISCORD_STUB_DIR/port"
  (
    for open in /dev/fd/*; do
      fd=${open##*/}
      if ((fd > 2)); then { exec {fd}>&- ; } 2>/dev/null || true; fi
    done
    exec "$REPO_ROOT/tests/helpers/discord-stub" "$DISCORD_STUB_DIR" --while "$test_shell" ${1:+--first-id "$1"}
  ) </dev/null >>"$BATS_TEST_TMPDIR/discord-stub.log" 2>&1 &
  for ((tick = 0; tick < 100; tick++)); do
    [[ ! -s $DISCORD_STUB_DIR/port ]] || { read -r port <"$DISCORD_STUB_DIR/port" && break; }
    pause 0.05
  done
  [[ -n $port ]] || { echo "discord_stub: the stub Discord did not listen within 5 seconds" >&2 && return 1; }
  export TEAM_DISCORD_API=http://127.0.0.1:$port/api/v10
  echo "{\"allowFrom\": [\"$DISCORD_STUB_DANIEL\"], \"groups\": {}}" >"$HOME/.claude/channels/discord/access.json"
}

# daniel_said <id> [<channel>] [<content>]: message <id> on the stub Discord (discord_stub, called
# first in the test's own shell), in <channel> (#coordinator's when not given), from Daniel
# (DISCORD_STUB_DANIEL), saying <content> ("yes" when not given): the word a script reads back
# through team word read or team word log. The door times it by its id.
daniel_said() {
  local channel=${2:-1562486564871995482}
  jq -n --arg id "$1" --arg c "$channel" --arg text "${3:-yes}" --arg a "$DISCORD_STUB_DANIEL" \
    '{id: $id, channel_id: $c, content: $text, author: {id: $a, username: "daniel"}}' >"$DISCORD_STUB_DIR/message-$channel-$1.json"
}

# What a session may hold in place of the id of Daniel's message: each is refused as the message of
# a plan approval and a script's yes.
# shellcheck disable=SC2034 # read by the tests
NOT_MESSAGES=(typed terminal 3f0c2a51-7b1e-4d0a-9c58-2f6f0e1d7a90 coordinator
  uds:/run/user/1000/cc-socks/1.sock task-notification hook H508)

# message_reads: the stub Discord's (discord_stub) reads of a message by id, through the door for
# team word read, one "<channel> <message>" per line, in order.
message_reads() {
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]] ||
    jq -r 'select(.method == "GET") | .path | capture("^channels/(?<c>[0-9]+)/messages/(?<m>[0-9]+)$") | "\(.c) \(.m)"' "$DISCORD_STUB_DIR/calls.jsonl"
}

# thread_opens: the threads the stub Discord was asked to open, one {parent, name} per line in
# order.
thread_opens() {
  jq -c 'select(.method == "POST" and (.path | endswith("/threads")))
    | {parent: (.path | split("/")[1]), name: .body.name}' "$DISCORD_STUB_DIR/calls.jsonl" 2>/dev/null || true
}

# thread_refused [<parent>]: the stub Discord refuses the next thread open under <parent>
# (#coordinator's channel when not given) with a 403, Missing Access, and opens the ones after.
thread_refused() {
  jq -n '{status: 403, body: {message: "Missing Access", code: 50001}}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_${1:-1562486564871995482}_threads.json"
}

# The stub <cmd> prints <stdout> and exits with <status> (default 0).
stub_reply() {
  printf '%s\n' "$2" >"$STUB_FIXTURES/$1.out"
  echo "${3:-0}" >"$STUB_FIXTURES/$1.status"
}

# account_groups <group>...: the groups `id -nG` names for this account, which bin/lib/own-user
# reads to say whether it may administer the machine (wheel or sudo on Linux, admin on macOS).
account_groups() {
  stub_command id
  stub_script id <<EOF
case \$* in
  -nG | '-nG '*) echo "$*" ;;
  *) exec /usr/bin/id "\$@" ;;
esac
EOF
}

# comment_check_stub [<version>]: comment-check as a stub answering --version with <version>, the
# one tools.lock pins by default, width as width_reply says and every other call as stub_reply does,
# each with nothing and exit 0 until a test says otherwise, so no commit a test makes meets the
# machine's own comment-check.
comment_check_stub() {
  local version=${1:-$(comment_check_pin)}
  stub_command comment-check
  stub_script comment-check <<EOF
[[ \${1:-} != --version ]] || { echo 'comment-check $version'; exit 0; }
[[ \${1:-} != width ]] || fixture+=.width
print_file "\$fixture.out"
exit "\$(<"\$fixture.status")"
EOF
  stub_reply comment-check "" 0
  width_reply ""
}

# The stub comment-check's width prints <stdout> and exits with <status> (default 0).
width_reply() {
  stub_reply comment-check.width "$@"
}

# The version of comment-check tools.lock pins.
comment_check_pin() {
  jq -L "$REPO_ROOT/bin/lib" -r \
    'include "tools"; .tools[] | select(.name == "comment-check") | release_version | ltrimstr("v")' \
    "$REPO_ROOT/bin/lib/tools.lock"
}

# The stub <cmd> runs the Bash read from stdin, with the call's arguments as "$@".
stub_script() {
  cat >"$STUB_FIXTURES/$1.sh"
}

# compile_server_stubs: what bin/lib/sccache-server.sh starts the team's unit with, stubbed: a
# sccache on PATH, a user manager that shows the files of $HOME/.fake-systemd (user_unit_shows) and
# has the unit of the sandbox's port not running, a systemd-run that only logs its call, and a
# sleep that returns at once, so a wait for a server that never listens takes no time.
compile_server_stubs() {
  stub_command sccache sleep
  stub_script sleep <<<':'
  stub_script systemd-run <<<':'
  stub_script systemctl <<'SH'
[[ $2 != show || ! -f $HOME/.fake-systemd/$5.$4 ]] || print_file "$HOME/.fake-systemd/$5.$4"
SH
  user_unit_shows "agent-team-sccache-$SCCACHE_SERVER_PORT.service" ActiveState inactive
}

# user_unit_shows <unit> <property> <value>: what the stubbed user manager shows of the unit.
user_unit_shows() {
  mkdir -p "$HOME/.fake-systemd"
  echo "$3" >"$HOME/.fake-systemd/$1.$2"
}

# listen_on_a_port: a listener on a free port of this machine's loopback, which ends with the test
# at the latest. It sets PORT to the port and LISTENER to the process's id.
listen_on_a_port() {
  python3 -I -c 'import socket, time
server = socket.create_server(("127.0.0.1", 0))
print(server.getsockname()[1], flush=True)
time.sleep(60)' >"$BATS_TEST_TMPDIR/port" 3>&- &
  LISTENER=$!
  echo "$LISTENER" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition 10 "the listener's port" test -s "$BATS_TEST_TMPDIR/port"
  # shellcheck disable=SC2034 # read by the tests
  PORT=$(<"$BATS_TEST_TMPDIR/port")
}

# fails_on_call <cmd> [<text>]: put on PATH a <cmd> that exits 5, printing nothing, on every call
# one of whose arguments holds <text> (on every call, without one) and runs the machine's own <cmd>
# otherwise, for a test of what a script does when a command inside it fails unexpectedly. Each
# call it failed is one line of its arguments in $STUB_CALLS/<cmd>.failed. It exports the stubs'
# directory as TEAM_PATH_FIRST, so the stand-in wins on macOS too, where the library puts
# Homebrew's GNU tools (cat, among them) ahead of the rest of PATH.
fails_on_call() {
  command -v "$1" >"$STUB_FIXTURES/$1.real"
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  printf '%s\n' "${2-}" >"$STUB_FIXTURES/$1.fail-on"
  shared_make fails-on-call <<'EOF'
#!/usr/bin/env bash
name=${0##*/} text='' real=''
IFS= read -r text <"$STUB_FIXTURES/$name.fail-on" || true
for arg in "${@-}"; do
  if [[ $arg == *"$text"* ]]; then
    printf '%s\n' "$*" >>"$STUB_CALLS/$name.failed"
    exit 5
  fi
done
IFS= read -r real <"$STUB_FIXTURES/$name.real"
exec "$real" "$@"
EOF
  ln -f "$BATS_RUN_TMPDIR/shared/fails-on-call" "$BATS_TEST_TMPDIR/stubs/$1"
}

# count_ledger_reads: put on PATH, as fails_on_call does, a jq and a stat that log to
# $STUB_CALLS/ledger-reads the command of the script that started each run given the team home's
# ledger.jsonl as an argument, then run the machine's own. ledger_read's filter hands the ledger to
# no jq and takes its size with stat once a read, so that call stands for the read. A ledger handed
# to jq on stdin is not seen otherwise. ledger_reads prints how many of the runs logged since the
# named scripts made: ledger_reads <script>...
count_ledger_reads() {
  local name
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  : >"$STUB_CALLS/ledger-reads"
  shared_make counts-ledger-reads <<'EOF'
#!/usr/bin/env bash
for arg in "${@-}"; do
  if [[ $arg == "${TEAM_HOME:-}/ledger.jsonl" ]]; then
    ps -ww -o args= -p "$PPID" >>"$STUB_CALLS/ledger-reads"
    break
  fi
done
IFS= read -r real <"$STUB_FIXTURES/${0##*/}.real"
exec "$real" "$@"
EOF
  for name in jq stat; do
    command -v "$name" >"$STUB_FIXTURES/$name.real"
    ln -f "$BATS_RUN_TMPDIR/shared/counts-ledger-reads" "$BATS_TEST_TMPDIR/stubs/$name"
  done
}

ledger_reads() {
  local IFS='|'
  grep -cE -- "/($*)( |\$)" "$STUB_CALLS/ledger-reads" || true
}

# folds_bin <sed script>: make FOLDS_BIN, a copy of bin/ (copy_bin) whose bin/lib/ledger.jq is
# <sed script>'s edit of this checkout's, and fail when the edit changes nothing.
folds_bin() {
  FOLDS_BIN=$BATS_TEST_TMPDIR/folds/bin
  mkdir -p "${FOLDS_BIN%/bin}"
  copy_bin "$FOLDS_BIN"
  # copy_bin links its files, so this one is written anew and never edited in place.
  sed "$1" "$REPO_ROOT/bin/lib/ledger.jq" >"$FOLDS_BIN/lib/ledger.jq.new"
  mv -f "$FOLDS_BIN/lib/ledger.jq.new" "$FOLDS_BIN/lib/ledger.jq"
  ! cmp -s "$REPO_ROOT/bin/lib/ledger.jq" "$FOLDS_BIN/lib/ledger.jq" ||
    { echo "folds_bin: bin/lib/ledger.jq has no line that $1 edits" >&2; return 1; }
}

# count_lifecycle_folds: make FOLDS_BIN (folds_bin) a copy whose lifecycle_fold def says FOLD on
# stderr at each fold, and not where a kept fold is given back, so a script run from it shows a
# repeat inside one jq run, which a count of reads cannot see. lifecycle_folds prints how many folds
# the last run's $stderr names. A script's folds in a child whose stderr it keeps are not there.
count_lifecycle_folds() {
  folds_bin 's/^def lifecycle_fold: /def lifecycle_fold: debug("FOLD") | /'
}

# check_lifecycle_folds: make FOLDS_BIN (folds_bin) a copy that folds afresh wherever it gives a
# kept fold back, says KEPT on stderr when the two are the same, and else ends jq with "a kept fold
# is stale".
check_lifecycle_folds() {
  # shellcheck disable=SC2016 # jq's variables.
  local fresh='(map(del(.["kept fold"])) | lifecycle_fold) as $fresh | if $kept.state == $fresh'
  # shellcheck disable=SC2016 # jq's variables.
  fresh+=' then $kept.state | debug("KEPT") else error("a kept fold is stale") end'
  folds_bin 's/ then \$kept\.state else lifecycle_fold end;/ then '"$fresh"' else lifecycle_fold end;/'
}

lifecycle_folds() {
  grep -c '"FOLD"' <<<"$stderr" || true
}

# A git on PATH whose every fetch leaves a process behind, holding every descriptor the fetch was
# given but its standard streams and bats' fd 3, its pid in $GH_DIR/left-behind:
# leave_behind_on_fetch
leave_behind_on_fetch() {
  command -v git >"$STUB_FIXTURES/git.real"
  # shellcheck disable=SC2030 # each test's own, read by the scripts it runs
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  shared_make leave-behind-on-fetch <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" fetch "* ]]; then
  sleep 300 >/dev/null 2>&1 3>&- &
  echo $! >>"$GH_DIR/left-behind"
fi
IFS= read -r real <"$STUB_FIXTURES/git.real"
exec "$real" "$@"
EOF
  ln -f "$BATS_RUN_TMPDIR/shared/leave-behind-on-fetch" "$BATS_TEST_TMPDIR/stubs/git"
}

# Each file under <dir>... with its sha256, one per line, so two listings show whether a run between
# them changed a file, but those that change whatever it does: what teamd writes for itself, its
# daily logs under HOME and TEAM_HOME's instance lock (teamd_test_instance), since a test's service
# logs and stops when it has been idle, however long the run takes, and the next one takes the lock
# afresh; the test door's daily logs (tests/helpers/door-for-tests), which logs and exits when idle
# too; the seeded_probe; and the log of a uname stub, which the library calls as it is sourced
# (bin/lib/platform.sh):
# files_under <dir>...
files_under() {
  local instance state=$HOME/.local/state/agent-team
  instance=$(teamd_test_instance) || instance=''
  find "$@" -type f ! -path "$state/teamd/teamd.log.*" \
    ! -path "$state/door-discord/door-discord.log.*" ! -path "$instance" \
    ! -path "$STUB_CALLS/uname.log" ! -path "$(seeded_probe)" -print0 | sort -z | xargs -0r sha256sum
}

# files_under of the team home and HOME, for a run that may call stubs: home_files
home_files() {
  files_under "$TEAM_HOME" "$HOME"
}

# files_under of the team home, HOME and the stubs' call logs, so a test can show a run read and
# changed nothing: files_state
files_state() {
  files_under "$TEAM_HOME" "$HOME" "$STUB_CALLS"
}

# <script> <arg>... refuses a worker session of each role, planner, builder, reviewer and ops, of
# task T7: exit 1, nothing on stdout, and on stderr worker_refusal's sentence, "<script>: a <role>
# session <does>: that is the coordinator's; send it your message", with no file of the team home
# or HOME changed and no stub called (files_state): worker_refused <script> <does> [<arg>...]
worker_refused() {
  local script=$1 does=$2 role before
  shift 2
  before=$(files_state)
  for role in planner builder reviewer ops; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin --separate-stderr "$script" "$@"
    # shellcheck disable=SC2154 # status, output and stderr are bats' run's
    [[ $status == 1 && -z $output &&
      $stderr == "$script: a $role session $does: that is the coordinator's; send it your message" ]] ||
      { printf '%s %s as a %s: exit %s\nstdout: %s\nstderr: %s\n' "$script" "$*" "$role" "$status" "$output" "$stderr" >&2; return 1; }
  done
  assert_equal "$(files_state)" "$before"
}

# <script> <arg>... runs in an assistant session, a read the coordinator's commands let it make
# (worker_refusal's --read), exiting <code> and printing on stdout and stderr what the coordinator's
# run prints, with no file of the team home (its git state among them) or HOME changed by either
# run (home_files); the assistant's run is bats' last, for the caller's checks:
# assistant_reads <code> <script> [<arg>...]
assistant_reads() {
  local code=$1 script=$2 before printed
  shift 2
  before=$(home_files)
  AGENT_TEAM_ROLE=coordinator run_bin "-$code" --separate-stderr "$script" "$@"
  printed=$output$'\n--\n'$stderr
  AGENT_TEAM_ROLE=assistant run_bin "-$code" --separate-stderr "$script" "$@"
  assert_equal "$output"$'\n--\n'"$stderr" "$printed"
  assert_equal "$(home_files)" "$before"
}

# The CPU seconds the shell's waited-for children have used so far, in CPU: cpu_now. Read with the
# times builtin in this shell (a subshell would read its own), so a bound on a script's CPU holds on
# a loaded machine, where its wall time does not.
cpu_now() {
  times >"$BATS_TEST_TMPDIR/times"
  # shellcheck disable=SC2034 # CPU is the caller's
  CPU=$(awk 'NR == 2 { split($1, u, /[ms]/); split($2, s, /[ms]/); print u[1] * 60 + u[2] + s[1] * 60 + s[2] }' \
    "$BATS_TEST_TMPDIR/times")
}

# The calls made to stub <cmd>, one JSON array of arguments per line (nothing if never called).
stub_calls() {
  cat "$STUB_CALLS/$1.log" 2>/dev/null || true
}

# fake_has_main <name>: whether service <name>, with or without .service, is one the fake service
# managers give a main process, teamd's or the door's. Both service manager stubs run this,
# fake_main_start and fake_main_stop, copied into them.
fake_has_main() {
  [[ ${1%.service} == agent-team-teamd || ${1%.service} == agent-team-door-discord ]]
}

# fake_main_start <state> <name> <program> [<home>]: give service <name>, one fake_has_main
# accepts, a main process that runs <program> (none when <program> is empty), and keep its pid in
# <state>/<name>.MainPID. The process is the program's own serve (a program that is no binary, a
# test's stub, leaves a main process that is gone). It ends with the test that started it, by a
# watcher of the test's shell, so a test that never stops it leaves none running beside the next
# one. Its own idle exit comes after fifteen minutes without a request, longer than any test takes
# on a loaded machine: the unit still reads active once its process is gone, and teamd then calls
# its service not current.
# teamd serves <home>, its unit's, as the machine's own would, or a home of its own under <state>
# when the unit names none: first the test's own teamd serve of that home is ended
# (teamd_test_stop), which the unit's would otherwise refuse to serve beside, and it runs as that
# one does (tests/helpers/teamd-start.bash). It serves <n> seconds late when the test wrote <n> to
# <state>/serves-after, its pid the same before and after. The door serves the home under <state>,
# with <state>/run its runtime directory, where no teamd answers it, so it runs no job of the
# test's.
fake_main_start() {
  local serving=(serve --idle-exit 900) late=() session=() setsid home=$1/teamd-home path=$PATH
  local runtime=$1/run
  [[ -n $3 ]] || return 0
  if [[ ${2%.service} == agent-team-teamd ]]; then
    serving+=(--no-heartbeat --no-inbox --no-lease-watch ${CODE_CHECKOUT:+--code "$CODE_CHECKOUT"})
    home=${4:-$home} path=$TESTS_DIR/helpers/teamd-bin:$PATH
    if [[ -e $1/serves-after ]]; then
      late=(bash -c '"$1" "$2"; exec "${@:3}"' late "$PAUSE_SLEEP" "$(<"$1/serves-after")")
    fi
    TEAM_HOME=$home teamd_test_stop
  fi
  # macOS has no setsid.
  if setsid=$(command -v setsid); then session=("$setsid"); fi
  mkdir -p "$home"
  PATH=$path TEAM_HOME=$home TEAM_RUNTIME_DIR=$runtime ${session[@]+"${session[@]}"} ${late[@]+"${late[@]}"} "$3" "${serving[@]}" \
    </dev/null >"$1/${2%.service}-main.log" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
  local pid=$!
  echo "$pid" >"$1/$2.MainPID"
  # The watcher ends it once the test's shell is gone, in a session of its own where there is a
  # setsid (macOS has none), so that a run killed with its process group still ends it there.
  ${session[@]+"${session[@]}"} "$BASH" -c '
    while kill -0 "$1" 2>/dev/null; do kill -0 "$2" 2>/dev/null || exit 0; "$3" 1; done
    kill "$2" 2>/dev/null' watch "$FAKE_TEST_SHELL" "$pid" "$PAUSE_SLEEP" \
    </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
}

# fake_main_stop <state> <name>: end the main process fake_main_start gave service <name>, if any,
# and return once it is gone (or a zombie its parent has yet to reap), as systemd's stop does: a new
# teamd is refused the home while the old one holds it. The wait is on that event and on no clock,
# as teamd_test_stop's is, since a loaded machine stretches a process's stop: a bound of 30 seconds
# only turns a hang into a failure.
fake_main_stop() {
  local pid
  pid=$(cat "$1/$2.MainPID" 2>/dev/null) || return 0
  rm -f "$1/$2.MainPID"
  [[ $pid =~ ^[0-9]+$ ]] && kill "$pid" 2>/dev/null || return 0
  wait_for_condition 30 "process $pid of $2 to end after its TERM" process_ended "$pid"
}

# fake_service_lines: what both service manager stubs start with, the functions above and what they
# call and read.
fake_service_lines() {
  declare -p PAUSE_SLEEP TESTS_DIR
  # The stubs' own $$ is not the test's shell.
  printf 'FAKE_TEST_SHELL=%s\n' "$$"
  declare -f pause wait_for_condition _wait_holds lock_held process_ended teamd_test_key teamd_test_instance_path teamd_test_instance \
    teamd_test_stop fake_has_main fake_main_start fake_main_stop
}

# Make the systemctl and launchctl stubs behave as the user's systemd and launchd would, each
# machine's units kept under its own HOME: systemctl --user daemon-reload, enable, disable (with
# --now), start, stop, restart, is-enabled and is-active on unit files under ~/.config/systemd/user
# (start and restart keeping the time as ExecMainStartTimestamp), show -P <property> [<unit>], which
# answers the manager's Version as 262 and a unit's property from ~/.fake-systemd/<unit>.<property>
# (empty without one), a test's to write, and show -p <property>,... <unit>..., one block of
# <property>=<value> lines per unit as systemd prints
# them, a blank line between (the units before -p or after it, --timestamp=unix ignored), Id the
# unit's name and a property with no file LoadState loaded or not-found by its unit file,
# ActiveState active or inactive by enable --now, start and stop, NeedDaemonReload yes when the unit
# file differs from the copy the last daemon-reload kept in ~/.fake-systemd/<unit>.loaded, else no
# (a test changes that copy to stand for a unit replaced and never reloaded), UnitFileState enabled
# or disabled by enable and disable, "[not set]" for a Memory or CPU one (a unit that is not
# running), else empty, and set-property --runtime <unit>
# <property>=<value>... on a unit file there, which keeps each value for show (CPUQuota=<n>% as
# CPUQuotaPerSecUSec, in systemd's form: 360% is 3.600000s); every call fails as a user manager that
# does not answer once ~/.fake-systemd/down exists; launchctl bootstrap gui/<uid> <plist>, bootout
# gui/<uid>/<label>, print gui/<uid> and print gui/<uid>/<label>, refusing as launchctl does a
# bootstrap of a loaded job or a bootout or print of one not loaded, and keeping in
# ~/.fake-launchd/heartbeat-calls, for each bootstrap and bootout of agent-team.heartbeat, whether
# the run's lock was held then and the heartbeat's plist there.
# A started teamd or door-discord has a main process (fake_main_start), whose pid is the unit's
# MainPID (0 once that process ended, as systemd says it) and the job's print's; any other
# loaded job's print gives 4242.
fake_service_managers() {
  { fake_service_lines && cat <<'EOF'; } | stub_script systemctl
units=$HOME/.config/systemd/user state=$HOME/.fake-systemd
mkdir -p "$state"
[[ ${1:-} == --user ]] || { echo "systemctl stub: only --user calls are planned: $*" >&2; exit 1; }
if [[ -e $state/down ]]; then echo "Failed to connect to user scope bus via local transport: No such file or directory" >&2; exit 1; fi
if [[ ${2:-} == show && ${3:-} == -P ]]; then
  if [[ -z ${5:-} ]]; then
    [[ $4 == Version ]] || { echo "systemctl stub: unplanned manager property: $4" >&2; exit 127; }
    echo 262
  else
    cat "$state/$5.$4" 2>/dev/null || echo
  fi
  exit 0
fi
if [[ ${2:-} == show && " ${*:3} " == *" -p "* ]]; then
  props=() names=() next=''
  for arg in "${@:3}"; do
    if [[ $next == props ]]; then IFS=, read -ra props <<<"$arg"; next=''
    elif [[ $arg == -p ]]; then next=props
    elif [[ $arg != --timestamp=* ]]; then names+=("$arg"); fi
  done
  first=1
  for name in "${names[@]}"; do
    ((first)) || echo
    first=0
    for prop in "${props[@]}"; do
      if [[ $prop == Id ]]; then echo "Id=$name"
      elif [[ $prop == MainPID ]] && fake_has_main "$name" && ! kill -0 "$(cat "$state/$name.MainPID" 2>/dev/null)" 2>/dev/null; then echo MainPID=0
      elif [[ -e $state/$name.$prop ]]; then echo "$prop=$(cat "$state/$name.$prop")"
      elif [[ $prop == LoadState ]]; then if [[ -f $units/$name ]]; then echo LoadState=loaded; else echo LoadState=not-found; fi
      elif [[ $prop == ActiveState ]]; then if [[ -e $state/$name.active ]]; then echo ActiveState=active; else echo ActiveState=inactive; fi
      elif [[ $prop == NeedDaemonReload ]]; then if [[ -e $state/$name.loaded ]] && ! cmp -s "$units/$name" "$state/$name.loaded"; then echo NeedDaemonReload=yes; else echo NeedDaemonReload=no; fi
      elif [[ $prop == UnitFileState ]]; then if [[ ! -f $units/$name ]]; then echo UnitFileState=; elif [[ -e $state/$name.enabled ]]; then echo UnitFileState=enabled; else echo UnitFileState=disabled; fi
      elif [[ $prop == Memory* || $prop == CPU* ]]; then echo "$prop=[not set]"
      else echo "$prop="; fi
    done
  done
  exit 0
fi
if [[ ${2:-} == set-property && ${3:-} == --runtime ]]; then
  # Each property kept as show reads it: CPUQuota=<n>% as CPUQuotaPerSecUSec in systemd's timespan.
  [[ -f $units/$4 ]] || { echo "Failed to set unit properties on $4: Unit $4 not found." >&2; exit 1; }
  for assignment in "${@:5}"; do
    prop=${assignment%%=*} value=${assignment#*=}
    if [[ $prop == CPUQuota ]]; then
      percent=${value%\%}
      if ((percent % 100 == 0)); then value="$((percent / 100))s"
      elif ((percent < 100)); then value="$((percent * 10))ms"
      else value=$(printf '%d.%06ds' $((percent / 100)) $((percent % 100 * 10000))); fi
      prop=CPUQuotaPerSecUSec
    fi
    echo "$value" >"$state/$4.$prop"
  done
  exit 0
fi
main_start() {
  fake_has_main "$1" || return 0
  fake_main_start "$state" "$1" "$(sed -n 's/^ExecStart=\([^ ]*\) serve$/\1/p' "$units/$1")" \
    "$(sed -n 's/^Environment="\{0,1\}TEAM_HOME=\([^"]*\)"\{0,1\}$/\1/p' "$units/$1")"
}
verb=${2:-} now=0 quiet=0 names=()
for arg in "${@:3}"; do
  case $arg in
    --now) now=1 ;;
    --quiet) quiet=1 ;;
    *) names+=("$arg") ;;
  esac
done
for name in "${names[@]}"; do
  if [[ $verb != is-* && ! -f $units/$name ]]; then
    echo "Failed to $verb unit: Unit file $name does not exist." >&2
    exit 1
  fi
done
case $verb in
  daemon-reload)
    for loaded in "$state"/*.loaded; do [[ ! -e $loaded || -f $units/$(basename "$loaded" .loaded) ]] || rm -f "$loaded"; done
    for unit in "$units"/*; do [[ ! -f $unit ]] || cp "$unit" "$state/${unit##*/}.loaded"; done ;;
  enable) for name in "${names[@]}"; do touch "$state/$name.enabled"; if ((now)); then touch "$state/$name.active"; fake_main_stop "$state" "$name"; main_start "$name"; fi; done ;;
  disable) for name in "${names[@]}"; do rm -f "$state/$name.enabled"; if ((now)); then rm -f "$state/$name.active"; fake_main_stop "$state" "$name"; fi; done ;;
  start | restart) for name in "${names[@]}"; do
    touch "$state/$name.active"; echo "@$(date +%s)" >"$state/$name.ExecMainStartTimestamp"
    fake_main_stop "$state" "$name"
    main_start "$name"
  done ;;
  stop) for name in "${names[@]}"; do rm -f "$state/$name.active" "$state/$name.ExecMainStartTimestamp"; fake_main_stop "$state" "$name"; done ;;
  is-enabled)
    if [[ -e $state/${names[0]}.enabled ]]; then ((quiet)) || echo enabled; exit 0; fi
    ((quiet)) || echo disabled
    exit 1 ;;
  is-active)
    if [[ -e $state/${names[0]}.active ]]; then ((quiet)) || echo active; exit 0; fi
    ((quiet)) || echo inactive
    exit 3 ;;
  *) echo "systemctl stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
  { fake_service_lines && cat <<'EOF'; } | stub_script launchctl
state=$HOME/.fake-launchd domain=gui/$(id -u)
mkdir -p "$state"
# The program is the first of the loaded plist's ProgramArguments.
main_start() {
  fake_has_main "$1" || return 0
  fake_main_start "$state" "$1" "$(sed -n '/<key>ProgramArguments<\/key>/{n;n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$state/$1")" \
    "$(sed -n '/<key>TEAM_HOME<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$state/$1")"
}
# Each bootstrap and bootout of the heartbeat, as whether the run's lock was held and its plist
# was there: "<verb> lock <held|free> plist <present|absent>".
if [[ ${1:-} == bootstrap || ${1:-} == bootout ]] && [[ ${2:-}${3:-} == *agent-team.heartbeat* ]]; then
  lock=$HOME/.local/state/agent-team/heartbeat.lock held=free there=absent
  [[ ! -e $lock ]] || flock -n "$lock" true || held=held
  [[ ! -e $HOME/Library/LaunchAgents/agent-team.heartbeat.plist ]] || there=present
  echo "$1 lock $held plist $there" >>"$state/heartbeat-calls"
fi
case ${1:-} in
  bootstrap)
    [[ $2 == "$domain" && -f $3 ]] || { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
    label=$(sed -n '/<key>Label<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$3")
    [[ ! -e $state/$label ]] || { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
    cp "$3" "$state/$label"
    main_start "$label" ;;
  print) [[ ${2:-} != "$domain" ]] || { echo "$domain = {"; echo "}"; exit 0; } ;;&
  bootout | print)
    target=${*: -1} label=${target#"$domain"/}
    if [[ $target != "$domain/$label" || ! -e $state/$label ]]; then
      echo "Could not find service \"$label\" in domain for user gui: $(id -u)" >&2
      exit 113
    fi
    pid=4242
    if fake_has_main "$label"; then
      pid=$(cat "$state/$label.MainPID" 2>/dev/null) && kill -0 "$pid" 2>/dev/null || pid=''
    fi
    case $1 in
      bootout) fake_main_stop "$state" "$label"; rm "$state/$label" ;;
      print)
        echo "$target = {"
        if [[ -n $pid ]]; then echo "	state = running"; echo "	pid = $pid"; else echo "	state = not running"; fi
        # The one variable teamd service ensure reads back, from the plist as it was loaded.
        mark=$(sed -n '/<key>AGENT_TEAM_DEFINITION<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$state/$label")
        [[ -z $mark ]] || printf '\tenvironment = {\n\t\tAGENT_TEAM_DEFINITION => %s\n\t}\n' "$mark"
        echo "}" ;;
    esac ;;
  *) echo "launchctl stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# The user manager's cgroup delegates the controllers <controller>... (cpu memory pids on home-pc),
# as its cgroup.controllers under TEAM_CGROUP_ROOT says; none given writes an empty list.
user_controllers() {
  local dir
  dir=$TEAM_CGROUP_ROOT/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service
  mkdir -p "$dir"
  echo "$*" >"$dir/cgroup.controllers"
}

# user_cgroup <unit> [<slice>]: the cgroup path of the user manager's <unit>, in <slice> when it is
# a scope or service (app.slice without one), as systemd nests a slice under each dash prefix of
# its name: agent-team-T7.slice is agent.slice/agent-team.slice/agent-team-T7.slice.
user_cgroup() {
  local unit=$1 name path='' prefix='' part
  if [[ $unit == *.slice ]]; then name=${unit%.slice}; else name=${2:-app.slice} && name=${name%.slice}; fi
  for part in ${name//-/ }; do
    prefix+=${prefix:+-}$part
    path+=/$prefix.slice
  done
  [[ $unit == *.slice ]] || path+=/$unit
  echo "/user.slice/user-$(id -u).slice/user@$(id -u).service$path"
}

# fake_process <pid> <ppid> <cgroup> [<arg>...]: a process under TEAM_CGROUP_ROOT's /proc, its
# parent <ppid>, in the cgroup <cgroup> (a path, or - for the Konsole tab's scope the claude
# daemon's sessions are in on home-pc), running <arg>... (default sleep).
fake_process() {
  local dir=$TEAM_CGROUP_ROOT/proc/$1 cgroup=$3
  [[ $cgroup != - ]] || cgroup="/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/app-org.kde.konsole-2626.scope/tab(305042).scope"
  mkdir -p "$dir"
  printf 'Name:\t%s\nPid:\t%s\nPPid:\t%s\n' "$(basename "${4:-sleep}")" "$1" "$2" >"$dir/status"
  echo "0::$cgroup" >"$dir/cgroup"
  if (($# > 3)); then printf '%s\0' "${@:4}" >"$dir/cmdline"; else printf 'sleep\0' >"$dir/cmdline"; fi
}

# The cgroup the fake process <pid> is in.
cgroup_of() {
  sed -n 's/^0:://p' "$TEAM_CGROUP_ROOT/proc/$1/cgroup"
}

# Make the busctl stub do what the user manager does for StartTransientUnit: move each of its PIDs
# into the scope, under its Slice, and answer with a job; a call naming a pid listed in
# $STUB_FIXTURES/busctl-refuse is refused and moves nothing, and so is one naming a pid listed in
# $STUB_FIXTURES/busctl-gone, whose process then exits (its /proc entry goes), as one that ends
# between the read of the tree and the call, and one naming a scope listed in
# $STUB_FIXTURES/busctl-loaded, a unit still loaded, refused in systemd's words.
fake_placement() {
  stub_script busctl <<'EOF'
[[ ${2:-} == call && ${6:-} == StartTransientUnit ]] || { echo "busctl stub: unplanned call: $*" >&2; exit 127; }
scope=$8 args=("${@:11}") pids=() slice=''
while ((${#args[@]})); do
  case ${args[0]} in
    PIDs) n=${args[2]} && pids=("${args[@]:3:n}") && args=("${args[@]:3+n}") ;;
    Slice) slice=${args[2]} && args=("${args[@]:3}") ;;
    0) args=("${args[@]:1}") ;;
    *) args=("${args[@]:3}") ;;
  esac
done
if grep -qxF "$scope" "$STUB_FIXTURES/busctl-loaded" 2>/dev/null; then
  echo "Call failed: Unit $scope was already loaded or has a fragment file." >&2
  exit 1
fi
for pid in "${pids[@]}"; do
  if grep -qxF "$pid" "$STUB_FIXTURES/busctl-gone" 2>/dev/null; then
    rm -rf "${TEAM_CGROUP_ROOT:?}/proc/$pid"
    echo "Call failed: Failed to add PID $pid to scope unit: No such process" >&2
    exit 1
  fi
  if grep -qxF "$pid" "$STUB_FIXTURES/busctl-refuse" 2>/dev/null; then
    echo "Call failed: Access denied" >&2
    exit 1
  fi
done
path='' prefix='' name=${slice%.slice}
for part in ${name//-/ }; do prefix+=${prefix:+-}$part && path+=/$prefix.slice; done
for pid in "${pids[@]}"; do
  echo "0::/user.slice/user-$(id -u).slice/user@$(id -u).service$path/$scope" >"$TEAM_CGROUP_ROOT/proc/$pid/cgroup"
done
echo 'o "/org/freedesktop/systemd1/job/7"'
EOF
}

# level_applied <mode> <level> <percent>: the limits team-level apply last set, as it keeps them,
# and the CPU quota of <percent> on the team's slice as systemd reports it.
level_applied() {
  mkdir -p "$HOME/.local/state/agent-team/level" "$HOME/.fake-systemd"
  jq -cn --arg mode "$1" --arg level "$2" --argjson percent "$3" '{at: (now | floor | todate), mode: $mode, level: $level,
    cpu_quota_percent: $percent, cpus: ($percent / 100), memory_high: 2147483648, memory_max: 3221225472}' \
    >"$HOME/.local/state/agent-team/level/applied.json"
  printf '%d.%06ds\n' $(($3 / 100)) $(($3 % 100 * 10000)) >"$HOME/.fake-systemd/agent-team.slice.CPUQuotaPerSecUSec"
}

# The user manager on Linux, as the systemctl stub: it answers, every scope's cgroup holds a
# working set of <bytes> beside 3 GiB of page cache, and its CPUUsageNSec is <nsec>; with <end
# bytes>, the first look at its cgroup reads <bytes>, which makes $BATS_TEST_TMPDIR/looked, and
# every later one <end bytes>, the first taking <seconds> more after it makes looked. A stop of a
# unit is logged and stops nothing (the run's process group is what a stop ends here):
# fake_scopes <bytes> <nsec> [<end bytes> [<seconds>]]
fake_scopes() {
  local name bytes cache=3221225472 dir
  stub_command uname
  stub_reply uname Linux
  for name in first end; do
    bytes=$1
    [[ $name == first || -z ${3:-} ]] || bytes=$3
    dir=$TEAM_CGROUP_ROOT/sys/fs/cgroup/heavy-$name.scope
    mkdir -p "$dir"
    echo $((bytes + cache)) >"$dir/memory.current"
    printf 'anon %d\nfile %d\nshmem 0\n' "$bytes" "$cache" >"$dir/memory.stat"
    # With SCOPE_SWAP set, each scope's cgroup also holds that much swap.
    [[ -z ${SCOPE_SWAP:-} ]] || echo "$SCOPE_SWAP" >"$dir/memory.swap.current"
  done
  stub_script systemctl <<SH
case \$2 in
  show)
    if [[ \$3 == -P && \$4 == Version ]]; then echo 262
    elif [[ \$3 == -P && \$4 == ControlGroup ]]; then
      if [[ -e $BATS_TEST_TMPDIR/looked ]]; then echo /heavy-end.scope
      else touch $BATS_TEST_TMPDIR/looked; sleep ${4:-0}; echo /heavy-first.scope; fi
    else printf 'CPUUsageNSec=%s\\n' $2; fi ;;
  stop) ;;
  *) echo "systemctl stub: unplanned call: \$*" >&2; exit 127 ;;
esac
SH
}

# capacity_room <bytes> [<level>]: a stored reading, taken now, of a 32 GiB machine whose other
# programs leave the team exactly <bytes> at full (no share bound under 28.8 GiB) and with none of
# the team's work in it, so team-capacity admit reads it instead of taking one; with <level>, a
# level record of manual mode at that level too. It also writes week_reading 10, a week far under
# its reserve.
capacity_room() {
  local dir=$HOME/.local/state/agent-team/capacity
  mkdir -p "$dir"
  week_reading 10
  jq -cn --argjson room "$1" '(32 * 1073741824) as $total | ($total - 4 * 1073741824 - $room) as $others
    | {at: (now | floor | todate), os: "linux", docker: true,
       memory: {total: $total, available: ($total - $others), team: 0, others: $others}, cpu: null,
       systemd: true, sessions: true, tasks: [], stacks: [], heavy: null, gate: {running: false, memory: 0, cpu_seconds: 0}}' \
    >>"$dir/readings.jsonl"
  [[ -z ${2:-} ]] || jq -cn --arg level "$2" '{ts: (now | floor | todate), mode: "manual", level: $level, by: "Daniel", machine: "home-pc"}' \
    >>"$TEAM_HOME/level.jsonl"
}

# fake_gate [<worktree>...]: no-mistakes as the logging stub, each call also logged as "<its
# directory> <its arguments>" to $STUB_CALLS/no-mistakes.cwd; a run is active on the branch of
# each <worktree>: `no-mistakes axi` (the gate's state for the directory's branch) prints an
# active_run there, else no run, and `no-mistakes axi abort` there cancels it (the worktree taken
# off the list), or fails as the gate does with no active run; any other call fails.
fake_gate() {
  stub_command no-mistakes
  printf '%s\n' "$@" >"$STUB_FIXTURES/gate-active"
  stub_script no-mistakes <<'EOF'
printf '%s %s\n' "$PWD" "$*" >>"$STUB_CALLS/no-mistakes.cwd"
active=$STUB_FIXTURES/gate-active
case "$*" in
  axi)
    printf 'current_branch: %s\n' "$(git branch --show-current)"
    if grep -qxF "$PWD" "$active"; then
      printf 'active_run:\n  id: "01M6BQBP2M6M383BDZR6QDPMWS"\n  status: running\n'
    else
      echo 'runs_on_current_branch: 0'
    fi
    ;;
  'axi abort')
    if ! grep -qxF "$PWD" "$active"; then
      echo 'error: no active run on this branch'
      exit 1
    fi
    { grep -vxF "$PWD" "$active" || true; } >"$active.next"
    mv "$active.next" "$active"
    echo 'outcome: cancelled'
    ;;
  *) echo "no-mistakes stub: unplanned call: $*" >&2; exit 64 ;;
esac
EOF
}

# Run the sandbox as macOS: uname stubbed to say Darwin, pmset stubbed to say the Mac draws from
# AC power (the doctor's power line; a test of that line rewrites its reply), and a fake Homebrew
# (HOMEBREW_PREFIX) with the directories of the GNU tools bin/lib/platform.sh puts first on PATH.
as_macos() {
  [[ -e $BATS_TEST_TMPDIR/stubs/uname ]] || stub_command uname
  stub_reply uname Darwin
  [[ -e $BATS_TEST_TMPDIR/stubs/pmset ]] || stub_command pmset
  stub_reply pmset "Now drawing from 'AC Power'
 -InternalBattery-0 (id=4653155)	100%; charged; 0:00 remaining present: true"
  export HOMEBREW_PREFIX=$BATS_TEST_TMPDIR/brew
  local dir
  for dir in coreutils/libexec/gnubin findutils/libexec/gnubin gnu-sed/libexec/gnubin \
    grep/libexec/gnubin flock/bin; do
    mkdir -p "$HOMEBREW_PREFIX/opt/$dir"
  done
}

# one_long_line <text>...: print about 1 MB in one line: 10 runs of 100,000 characters that an
# address may hold, with each <text> after one of the first of them. A search that tries each
# character of a run as the start of an address takes minutes on it.
one_long_line() {
  local run=QmFzZTY0 n
  while ((${#run} < 100000)); do run+=$run; done
  run=${run:0:100000}
  for ((n = 1; n <= 10; n++)); do
    printf '"%s",' "$run"
    ((n > $#)) || printf '"%s",' "${!n}"
  done
  echo
}

# Build a bare repo as origin and a primary clone at $HOME/projects/<name>, with one commit on
# <branch> (default main) pushed; prints the clone's path.
make_repo() {
  local name=$1 branch=${2:-main}
  local origin=$BATS_TEST_TMPDIR/origin/$name.git clone=$HOME/projects/$name
  git init -q --bare -b "$branch" "$origin"
  git clone -q "$origin" "$clone" 2>/dev/null
  git -C "${clone:?}" checkout -q -B "$branch"
  echo "$name" >"$clone/README.md"
  git -C "${clone:?}" add README.md
  git -C "${clone:?}" commit -q -m "chore: start $name"
  git -C "${clone:?}" push -q -u origin "$branch"
  git -C "${clone:?}" remote set-head origin "$branch"
  echo "$clone"
}

# task_worktree <task> <base>: the task's worktree (its opened event's, in $TEAM_HOME/ledger.jsonl)
# as a linked worktree of its project's checkout, $HOME/<the project's path in projects.toml>, on
# the task's branch from <base>. The project's first call makes the checkout, with a bare origin at
# $BATS_TEST_TMPDIR/origin/<project>.git and <base> holding one commit (base.txt) pushed, and
# detaches it, so the worktree can check <base> out. Sets wt to the worktree.
task_worktree() {
  local opened project branch primary origin
  opened=$(jq -c --arg t "$1" 'select(.task == $t and .event == "opened")' "$TEAM_HOME/ledger.jsonl")
  project=$(jq -r .project <<<"$opened") branch=$(jq -r .branch <<<"$opened") wt=$(jq -r .worktree <<<"$opened")
  primary=$HOME/$(awk -v s="[$project]" '$0 == s { on = 1; next } /^\[/ { on = 0 }
    on && $1 == "path" { gsub(/"/, "", $3); print $3 }' "$TEAM_HOME/projects.toml")
  origin=$BATS_TEST_TMPDIR/origin/$project.git
  if [[ ! -d $origin ]]; then
    mkdir -p "${origin%/*}"
    git init -q --bare -b "$2" "$origin"
    git init -q -b "$2" "$primary"
    git -C "${primary:?}" remote add origin "$origin"
    echo start >"$primary/base.txt"
    git -C "${primary:?}" add base.txt
    git -C "${primary:?}" commit -q -m "chore: start"
    git -C "${primary:?}" push -q -u origin "$2"
    git -C "${primary:?}" checkout -q --detach
  fi
  git -C "${primary:?}" worktree add -q -b "$branch" "$wt" "$2"
}

# redirect_worktree_git <worktree>: rewrite the linked <worktree>'s .git file to name the git
# directory of a second repository, $BATS_TEST_TMPDIR/redirect (made on the first call), whose
# config runs a script that touches $BATS_TEST_TMPDIR/marker as its core.fsmonitor and as its
# post-checkout, pre-commit and reference-transaction hooks (core.hooksPath). A git call that
# reads the worktree's .git file runs that repository's config and makes the marker; one that
# takes the worktree's git directory from the repository's record does not. A marker test proves
# the fixture live first: one plain `git -C <worktree> status` makes the marker, the test removes
# it, runs the script, and asserts the marker absent.
redirect_worktree_git() {
  local repo=$BATS_TEST_TMPDIR/redirect hook
  if [[ ! -d $repo ]]; then
    git init -q "$repo"
    mkdir -p "$repo/.git/marker-hooks"
    printf '#!/bin/sh\ntouch "%s"\n' "$BATS_TEST_TMPDIR/marker" >"$repo/.git/touch-marker"
    chmod +x "$repo/.git/touch-marker"
    for hook in post-checkout pre-commit reference-transaction; do
      ln -s ../touch-marker "$repo/.git/marker-hooks/$hook"
    done
    git -C "${repo:?}" config core.fsmonitor "$repo/.git/touch-marker"
    git -C "${repo:?}" config core.hooksPath "$repo/.git/marker-hooks"
  fi
  printf 'gitdir: %s\n' "$repo/.git" >"$1/.git"
}

# other_spelling <path>: another spelling of the existing <path>, its last part upper-cased, which
# names the same directory: by itself on a case-insensitive filesystem (APFS, as on a Mac), where
# realpath keeps the case it is given, else through a symlink so named.
other_spelling() {
  local other
  other=$(dirname "$1")/$(basename "$1" | tr '[:lower:]' '[:upper:]')
  [[ $other != "$1" ]] || other=$1-OTHER
  [[ $other -ef $1 ]] || ln -s "$(basename "$1")" "$other"
  echo "$other"
}

# preferences_record [<line>...]: the record of Daniel's preferences in the sandbox's team home, as
# teamd writes it, with these lines.
# shellcheck disable=SC2120 # the test files pass the lines
preferences_record() {
  printf '%s\n' '`teamd` writes this file from the ledger, and a hand edit is overwritten.' "$@" \
    >"${TEAM_HOME:?}/preferences.md"
}

# Make the sandbox's team home a clone of a bare origin standing in for GitHub (at
# $BATS_TEST_TMPDIR/origin/agent-team.git), fetching only dev and lease as SETUP.md clones it,
# with its files committed on dev and pushed, and name this machine <name> (default home-pc);
# prints the origin's path.
# preferences.md is among the files, as teamd writes it with no preference: a teamd that starts
# on the holder writes it, so without it a test would see the file appear whenever one started.
make_team_home() {
  local origin
  origin=$BATS_TEST_TMPDIR/origin/agent-team.git
  git init -q --bare -b dev "$origin"
  preferences_record
  git -C "${TEAM_HOME:?}" init -q -b dev
  git -C "${TEAM_HOME:?}" remote add origin "$origin"
  git -C "${TEAM_HOME:?}" remote set-branches origin dev lease
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -q -m "chore: start the team home"
  git -C "${TEAM_HOME:?}" push -q -u origin dev
  mkdir -p "$HOME/.config/agent-team"
  echo "${1:-home-pc}" >"$HOME/.config/agent-team/machine"
  echo "$origin"
}

# Make the sandbox's team home a clone of a bare origin (make_team_home) and take the lease as
# this machine, named <name> (default home-pc), so the team's sessions may launch here; prints
# the origin's path.
hold_lease() {
  local origin
  origin=$(make_team_home "${1:-home-pc}")
  "$REPO_ROOT/bin/team" lease take >/dev/null
  echo "$origin"
}

# A usage read of just now in this machine's attempt record, which read no model window, so the
# heartbeat's quota step finds team-quota usage --if-due not due for 9 minutes (10 less the
# heartbeat's minute of slack) and starts no headless Claude Code from the sandbox's stub claude:
# for a test of the heartbeat on the holder that is not about the usage read
# (tests/team-timers-quota.bats tests the read with a fake).
usage_read_now() {
  mkdir -p "$HOME/.local/state/agent-team"
  jq -cn --arg at "$(date -u +%FT%TZ)" '{at: $at, ok: true, why: null, reading: null}' \
    >"$HOME/.local/state/agent-team/quota-usage.json"
}

# The resets quota_reading gives its windows, both far ahead.
WEEK_RESETS=2036-11-17T09:00:00Z
HOUR_RESETS=2036-11-14T18:00:00Z

# Write this machine's quota reading, as team-quota line writes it:
# quota_reading <week used> [<5-hour used> [<Fable's used>]], read now, the week resetting at
# $WEEK_RESETS (or $week_resets when set) and the 5-hour window at $HOUR_RESETS (or $hour_resets).
quota_reading() {
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  jq -cn --arg at "$(date -u +%FT%TZ)" --argjson week "$1" --argjson hour "${2:-10}" --arg fable "${3:-}" \
    --arg week_resets "${week_resets:-$WEEK_RESETS}" --arg hour_resets "${hour_resets:-$HOUR_RESETS}" \
    '{at: $at, machine: "home-pc",
      windows: {five_hour: {used: $hour, resets_at: $hour_resets}, seven_day: {used: $week, resets_at: $week_resets}},
      models: (if $fable == "" then [] else [{name: "Fable", used: ($fable | tonumber), resets_at: $week_resets}] end)}' \
    >"$state/quota.json"
}

# Write this machine's usage attempt record with a usage reading that holds only the week, as
# team-quota usage writes one: week_reading <used> [<minutes ago>] [<resets_at>], by default read
# now and resetting in 3 days. team-capacity admit judges the week's reserve from it.
week_reading() {
  local state=$HOME/.local/state/agent-team at resets
  mkdir -p "$state"
  at=$(date -u -d "-${2:-0} minutes" +%FT%TZ)
  resets=${3:-$(date -u -d '+3 days' +%FT%TZ)}
  jq -cn --arg at "$at" --argjson used "$1" --arg resets "$resets" \
    '{at: $at, ok: true, why: null,
      reading: {at: $at, machine: "home-pc", source: "usage", windows: {seven_day: {used: $used, resets_at: $resets}}, models: []}}' \
    >"$state/quota-usage.json"
}

# day_reading <machine> <at epoch> <week used> <resets_at>: a reading of the week alone, appended
# to <machine>'s quota day file of <at> in the team home.
day_reading() {
  local at
  at=$(date -u -d "@$2" +%FT%TZ)
  mkdir -p "$TEAM_HOME/usage/$1/quota"
  jq -cn --arg m "$1" --arg at "$at" --argjson used "$3" --arg reset "$4" \
    '{at: $at, machine: $m, windows: {seven_day: {used: $used, resets_at: $reset}}, models: []}' \
    >>"$TEAM_HOME/usage/$1/quota/${at%%T*}.jsonl"
}

# week_resets_in_3_days: RESETS, the week's reset 3 days from now, and RESET, as the texts say it.
week_resets_in_3_days() {
  RESETS=$(date -u -d '+3 days' +%FT%TZ)
  # shellcheck disable=SC2034 # RESET is the caller's
  RESET=$(date -d "$RESETS" '+%a %H:%M')
}

# A backlog story of <project> in the team home, its front matter as the backlog writes it:
# backlog_story <project> <path under backlog/> <id> [<status> [<pr list>]]
backlog_story() {
  local file=$TEAM_HOME/projects/$1/backlog/$2
  mkdir -p "${file%/*}"
  printf -- '---\nid: %s\ntitle: A story\ntype: story\nstatus: %s\nblocked_by: []\npr: %s\n---\n\n## What to build\n\nstatus: ready\npr: []\n' \
    "$3" "${4:-ready}" "${5:-[]}" >"$file"
}

# add_loose <n> [--unreachable]: <n> new loose blobs in the team home, kept reachable by a commit
# of them (one more tree and commit) at a refs/keep/ ref of their own, or with --unreachable, none;
# untraced, since it loops <n> times.
add_loose() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced add_loose "$@"; return; }
  local dir i shas tree commit
  dir=$(mktemp -d "$BATS_TEST_TMPDIR/loose.XXXXXX")
  for ((i = 1; i <= $1; i++)); do echo "$dir $i" >"$dir/$i"; done
  shas=$(find "$dir" -type f | git -C "${TEAM_HOME:?}" hash-object -w --stdin-paths)
  [[ ${2:-} != --unreachable ]] || return 0
  tree=$(awk '{printf "100644 blob %s\tf%d\n", $1, NR}' <<<"$shas" | git -C "${TEAM_HOME:?}" mktree)
  commit=$(git -C "${TEAM_HOME:?}" commit-tree "$tree" -m "test: loose objects")
  git -C "${TEAM_HOME:?}" update-ref "refs/keep/${dir##*.}" "$commit"
}

# The team home's loose objects, as git counts them.
loose_count() {
  git -C "${TEAM_HOME:?}" count-objects -v | sed -n 's/^count: //p'
}

# lease_json [<git dir>]: the lease on the lease branch of the team home's origin (make_team_home),
# or of <git dir>.
lease_json() {
  local origin=${1:-$BATS_TEST_TMPDIR/origin/agent-team.git}
  git -C "${origin:?}" show lease:lease.json
}

# date_ledger <minutes> [<filter>]: date every event of the ledger <minutes> ago, as if it had
# always been so, with the jq <filter> applied to each, $at that time: the lease's anchor (on
# origin's lease branch and in probe.json) moves to the rewritten ledger, so teamd still appends to
# it.
date_ledger() {
  local file=$TEAM_HOME/ledger.jsonl probe=$HOME/.local/state/agent-team/probe.json anchor origin blob tree commit
  [[ -s $file ]] || return 0
  jq -c --argjson m "$1" "(now - \$m * 60 | floor | todate) as \$at | .ts = \$at | ${2:-.}" "$file" >"$file.new"
  mv "$file.new" "$file"
  anchor=$(jq -cn --argjson lines "$(grep -c '' "$file")" --arg head "$(tail -n 1 "$file" | tr -d '\n' | sha256sum | cut -d ' ' -f 1)" \
    '{lines: $lines, head: $head}')
  origin=$BATS_TEST_TMPDIR/origin/agent-team.git
  if lease_json | jq -e '.anchor | objects' >/dev/null; then
    blob=$(lease_json | jq -c --argjson a "$anchor" '.anchor = $a' | git -C "${origin:?}" hash-object -w --stdin)
    tree=$(printf '100644 blob %s\tlease.json\n' "$blob" | git -C "${origin:?}" mktree)
    commit=$(git -C "${origin:?}" commit-tree "$tree" -p lease -m "test: date the ledger")
    git -C "${origin:?}" update-ref refs/heads/lease "$commit"
  fi
  if jq -e '.lease.anchor | objects' "$probe" >/dev/null 2>&1; then
    jq --argjson a "$anchor" '.lease.anchor = $a' "$probe" >"$probe.new"
    mv "$probe.new" "$probe"
  fi
}

# ledger_anchor <rev>: the anchor the lease takes from ledger.jsonl at <rev> on the team home's
# origin (make_team_home), compact as lease.json holds it: {"lines":<its line count>,"head":<the
# sha256 of its last line, without the newline>}.
ledger_anchor() {
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git ledger
  ledger=$(git -C "${origin:?}" show "$1:ledger.jsonl")
  jq -cn --argjson lines "$(grep -c '' <<<"$ledger")" --arg head "$(printf %s "${ledger##*$'\n'}" | sha256sum | cut -d ' ' -f 1)" \
    '{lines: $lines, head: $head}'
}

# lease_commit <filter>: a commit after the lease branch's head on the team home's origin, with the
# jq <filter> applied to lease.json, which the branch does not yet point at.
lease_commit() {
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git blob tree
  blob=$(lease_json | jq -c "$1" | git -C "${origin:?}" hash-object -w --stdin)
  tree=$(printf '100644 blob %s\tlease.json\n' "$blob" | git -C "${origin:?}" mktree)
  git -C "${origin:?}" commit-tree "$tree" -p lease -m "test: rewrite the lease"
}

# Rewrite the lease on the team home's origin as if its holder last renewed <minutes> ago, or, for
# `null`, with no renewal time at all, as a lease edited by hand may be: a new commit on the
# branch, so a renewal, which makes the lease stale on no machine (unrenewed does).
age_lease() {
  local commit
  commit=$(lease_commit "$1 as \$m | .renewed_at = if \$m == null then null else (now - \$m * 60 | floor | todate) end")
  git -C "${BATS_TEST_TMPDIR:?}/origin/agent-team.git" update-ref refs/heads/lease "$commit"
}

# Make this machine have seen the lease on the team home's origin unrenewed for <minutes>: it reads
# the lease, then its probe counts those minutes, e.g. `on_machine laptop unrenewed 75`. The count
# ends at the next commit of the lease, so call it after age_lease.
unrenewed() {
  local probe=$HOME/.local/state/agent-team/probe.json
  "$REPO_ROOT/bin/team" lease status >/dev/null
  jq -c --argjson m "$1" '.unchanged_seconds = $m * 60' "$probe" >"$probe.next"
  mv "$probe.next" "$probe"
}

# Build a second machine named <name> (make_team_home first): its own HOME, with this HOME's git
# identity and Discord token and its own machine name, its own team home cloned from the team home's
# origin as SETUP.md clones it (dev and lease only), and a clone at <its HOME>/projects/<repo> of
# every other bare origin made so far (make_repo). Run commands there with on_machine.
make_machine() {
  local name=$1 root origin repo
  root=$BATS_TEST_TMPDIR/machines/$name
  mkdir -p "$root/home/.config/agent-team" "$root/home/.claude/channels/discord"
  cp "$HOME/.gitconfig" "$root/home/.gitconfig"
  cp "$HOME/.claude/channels/discord/.env" "$root/home/.claude/channels/discord/.env"
  echo "$name" >"$root/home/.config/agent-team/machine"
  git clone -q --single-branch --branch dev "$BATS_TEST_TMPDIR/origin/agent-team.git" "$root/team"
  git -C "${root:?}/team" remote set-branches --add origin lease
  for origin in "$BATS_TEST_TMPDIR"/origin/*.git; do
    repo=${origin##*/}
    repo=${repo%.git}
    [[ $repo != agent-team ]] || continue
    git clone -q "$origin" "$root/home/projects/$repo" 2>/dev/null
  done
}

# Run <command...> on the machine make_machine built: with its HOME and its team home, e.g.
# `on_machine laptop run_bin -0 team lease take`.
on_machine() {
  local root
  root=$BATS_TEST_TMPDIR/machines/$1
  [[ -d $root ]] || { echo "on_machine: no machine $1 (make_machine $1 first)" >&2; return 1; }
  HOME=$root/home TEAM_HOME=$root/team "${@:2}"
}

# typed [<expect> <line>]... -- <command> [<arg>...]: runs <command>, a program and never a
# function, on a pseudo-terminal of its own (tests/helpers/terminal.py), which its /dev/tty opens,
# and types each <line> once the terminal shows its <expect>. What the terminal showed is left in
# $BATS_TEST_TMPDIR/terminal, and the command's own stdout, stderr and exit code are typed's, so a
# test runs it under run and reads the two apart. A command with no terminal is setsid --wait's.
typed() {
  local steps=() status=0 out=$BATS_TEST_TMPDIR/typed-stdout err=$BATS_TEST_TMPDIR/typed-stderr
  guard_sandbox || return 1
  while [[ $1 != -- ]]; do
    steps+=(--expect "$1" --send "$2"$'\n')
    shift 2
  done
  shift
  : >"$out"
  : >"$err"
  # shellcheck disable=SC2016 # the inner bash expands them
  python3 -I "$REPO_ROOT/tests/helpers/terminal.py" "${steps[@]}" -- bash -c '
    out=$1 err=$2
    shift 2
    exec "$@" >"$out" 2>"$err"
  ' typed "$out" "$err" "$@" >"$BATS_TEST_TMPDIR/terminal" || status=$?
  cat "$out"
  cat "$err" >&2
  return "$status"
}

# What a steal asks on the terminal: typed's <expect> for one.
STEAL_PROMPT="Type the holder's name to steal the lease: "

# Steal the lease on machine <name> (make_machine) from its holder <holder>, typing the holder's
# name on the steal's terminal as Daniel would: steal_lease <name> <holder>
steal_lease() {
  on_machine "$1" typed "$STEAL_PROMPT" "$2" -- "$REPO_ROOT/bin/team" lease take --steal >/dev/null
}

# Resume on laptop by stealing home-pc's lease, as Daniel would: team-resume --steal, from the
# test's own code checkout (code_checkout), with home-pc's name typed on its terminal. It leaves
# bats's run's output and stderr, and fails unless it exits 0.
resume_by_stealing() {
  on_machine laptop run -0 --separate-stderr typed "$STEAL_PROMPT" home-pc -- "${CODE_CHECKOUT:?}/bin/team-resume" --steal
}

# The subcommands of <command>, one per line and trimmed: its parts between the ;, &, && , | and
# || that stand outside quotes, as Claude Code splits a chain before it matches each part against
# the deny rules: subcommands <command>
subcommands() {
  local command=$1 part='' quote='' c i
  for ((i = 0; i < ${#command}; i++)); do
    c=${command:i:1}
    if [[ -n $quote ]]; then
      [[ $c != "$quote" ]] || quote=''
    elif [[ $c == "'" || $c == '"' ]]; then
      quote=$c
    elif [[ $c == ';' || $c == '&' || $c == '|' ]]; then
      printf '%s\n' "$part"
      part=''
      continue
    fi
    part+=$c
  done
  printf '%s\n' "$part"
}

# The command <text> runs behind its first word when that word is a wrapper Claude Code strips
# before it matches a deny or ask rule (env, sudo, nohup, timeout, command, exec, time, nice and
# builtin, by any path), past the wrapper's options, the value of each option that takes one,
# env's variable assignments and timeout's duration; fail when it is no wrapper, when nothing
# follows it, and for `command -v` or `-V`, a lookup, which Claude Code leaves: unwrapped <text>
unwrapped() {
  local rest=$1 name word takes='' timed=''
  name=${rest%%[[:space:]]*}
  name=${name##*/}
  case $name in
    env) takes=' -u -C --unset --chdir ' ;;
    sudo) takes=' -u -g -U -C -D -h -p -r -R -t -T -a --user --group --other-user --close-from --chdir --host --prompt --role --chroot --type --command-timeout --auth-type ' ;;
    timeout) takes=' -k -s --kill-after --signal ' timed=yes ;;
    nice) takes=' -n ' ;;
    nohup | command | exec | time | builtin) ;;
    *) return 1 ;;
  esac
  [[ $rest =~ ^[^[:space:]]+[[:space:]]+(.*)$ ]] || return 1
  rest=${BASH_REMATCH[1]}
  while [[ -n $rest ]]; do
    word=${rest%%[[:space:]]*}
    if [[ $word == -- ]]; then
      rest=${rest#--}
      rest=${rest#"${rest%%[![:space:]]*}"}
      continue
    elif [[ $name == command && ($word == -v || $word == -V) ]]; then
      return 1
    elif [[ $word == -?* ]]; then
      rest=${rest#"$word"}
      if [[ $takes == *" $word "* ]]; then
        rest=${rest#"${rest%%[![:space:]]*}"}
        rest=${rest#"${rest%%[[:space:]]*}"}
      fi
      rest=${rest#"${rest%%[![:space:]]*}"}
      continue
    elif [[ $name == env && $word =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      rest=${rest#"$word"}
      rest=${rest#"${rest%%[![:space:]]*}"}
      continue
    elif [[ -n $timed && $word =~ ^[0-9]+(\.[0-9]+)?[smhd]?$ ]]; then
      rest=${rest#"$word"} timed=''
    elif [[ -n $timed ]]; then
      return 1
    fi
    break
  done
  rest=${rest#"${rest%%[![:space:]]*}"}
  [[ -z $timed && -n $rest ]] || return 1
  printf '%s' "$rest"
}

# The texts Claude Code 2.1.316 matches a Bash deny or ask rule against for <command>, one per line,
# so a test can tell what it refuses: the command, and each of its subcommands (split as subcommands
# says), each also with its leading variable assignments and wrappers (as unwrapped says) stripped
# one at a time, each step a text of its own, and the last with its first word's directory dropped,
# so a rule naming a bare command also matches it run by path or behind `nohup`, `timeout 5`,
# `command`, `sudo` or `env A=1`. Allow rules strip less; this models deny rules.
# Not modelled: an assignment's quoted value holding a space (`A="x y" cmd`), the quotes Claude Code
# drops when it rejoins a stripped command's words, the redirections it drops before matching, and
# the rarer wrappers it also strips (doas, pkexec, watch, ionice, setsid, taskset, chrt, strace,
# ltrace, flock, script, unshare, nsenter, stdbuf, noglob, and the command string of `env -S` or
# `flock -c`); a "stays allowed" test of such a form proves nothing: deny_forms <command>
deny_forms() {
  local whole=$1 part command next
  printf '%s\n' "$whole"
  while IFS= read -r part; do
    part=${part#"${part%%[![:space:]]*}"} part=${part%"${part##*[![:space:]]}"}
    [[ -n $part ]] || continue
    command=$part
    printf '%s\n' "$part"
    while true; do
      if [[ $command =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+(.*)$ ]]; then
        command=${BASH_REMATCH[1]}
      elif next=$(unwrapped "$command"); then
        command=$next
      else
        break
      fi
      printf '%s\n' "$command"
    done
    if [[ $command =~ ^[^[:space:]]*/([^[:space:]/]+)(.*)$ ]]; then
      printf '%s\n' "${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
    fi
  done < <(subcommands "$whole")
}

# Whether the Bash rule's content <pattern> matches <text> as Claude Code 2.1.314 did: each
# * matches any text, and a rule whose one * ends it after a space also matches the text before
# that space alone, so `git config core.hooksPath *` matches `git config core.hooksPath`, a read,
# while a rule of two stars never drops its last: rule_text_matches <pattern> <text>
rule_text_matches() {
  local stars=${1//[^*]/}
  # shellcheck disable=SC2053 # the rule is a glob
  [[ $2 == $1 ]] || [[ ${#stars} -eq 1 && $1 == *' *' && $2 == "${1% \*}" ]]
}

# A settings file's Bash deny rules, a line each, as this shell last read them, and the file's text
# then, each by the file's path.
declare -gA DENY_TEXT=() DENY_RULES=()

# Whether one of the settings file <file>'s Bash deny rules matches <command> in one of its
# deny_forms, as rule_text_matches says, the whole model untraced: denied_in <file> <command>
# The rules are read once a shell, and again once the file's text differs, so a test that writes a
# settings file is answered by what it holds. The rules and forms are walked as arrays: a
# redirection for each rule costs many times the matching.
denied_in() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced denied_in "$@"; return; }
  local text rules pattern form patterns forms
  text=$(<"$1") || return 1
  if [[ ${DENY_TEXT[$1]-} != "$text" ]]; then
    rules=$(jq -r '.permissions.deny[] | select(startswith("Bash(")) | .[5:-1]' <<<"$text") || return 1
    DENY_TEXT[$1]=$text DENY_RULES[$1]=$rules
  fi
  [[ -n ${DENY_RULES[$1]} ]] || return 1
  mapfile -t patterns <<<"${DENY_RULES[$1]}"
  mapfile -t forms <<<"$(deny_forms "$2")"
  for pattern in "${patterns[@]}"; do
    for form in "${forms[@]}"; do
      rule_text_matches "$pattern" "$form" && return 0
    done
  done
  return 1
}

# personal_skill <directory> [<name>]: a skill in the user's skills directory, its frontmatter
# naming it <name> when given.
personal_skill() {
  local name=''
  [[ -z ${2:-} ]] || name="name: $2"$'\n'
  mkdir -p "$HOME/.claude/skills/$1"
  printf -- '---\n%sdescription: A skill of the user.\n---\n\nname: not-frontmatter\n' "$name" \
    >"$HOME/.claude/skills/$1/SKILL.md"
}

# Fail, naming each, when the settings file <file> takes away a tool or skill that one of the
# prompts or briefs <text>... names: a bare tool deny rule whose tool is a word of the text, or a
# skillOverrides entry that hides a skill the text names as `/<skill>`, as a path
# skills/<skill>/SKILL.md, or as the `<skill>` skill. keeps_named <file> <text>...
keeps_named() {
  local settings=$1 tool skill found=0
  shift
  while IFS= read -r tool; do
    if grep -qw -- "$tool" "$@"; then echo "denies $tool, which $(grep -lw -- "$tool" "$@" | head -n 1) names" >&2 && found=1; fi
  done < <(jq -r '.permissions.deny // [] | .[] | select(test("^[A-Za-z][A-Za-z0-9_]*$"))' "$settings")
  while IFS= read -r skill; do
    case $(jq -r --arg s "$skill" '.skillOverrides[$s] // "on"' "$settings") in
      off | user-invocable-only) echo "hides the skill $skill, which the prompt or a brief names" >&2 && found=1 ;;
    esac
  done < <(grep -ohE '`/[a-z][a-z0-9-]*`|skills/[a-z][a-z0-9-]*/SKILL\.md|the `[a-z][a-z0-9-]*` skill' "$@" |
    sed -E 's#^`/##; s#`$##; s#^skills/##; s#/SKILL\.md$##; s#^the `##; s#` skill$##' | sort -u)
  return "$found"
}

# over_cap <file> <cap> <name> <pointers>: the line that says <file>, called <name>, is over its
# cap of <cap> bytes, and nothing when it is not; the file's size is wc -c's, and <pointers> says
# where its material may move.
over_cap() {
  local over_cap_bytes
  over_cap_bytes=$(wc -c <"$1")
  ((over_cap_bytes <= $2)) ||
    echo "$3 is $over_cap_bytes bytes, over its cap of $2: move material behind a pointer ($4), and never raise the cap without Daniel's word"
}

# Every file in <root> that may hold a PreToolUse hook, relative to it, one a line, sorted: the
# role files under settings/, any top-level *.settings.json (so a new one is read with no edit
# here), the gate's settings and each toolkit's hooks/hooks.json. A file with no such hook is
# listed too, for the reader to filter; tests/guard-corpus.bats, tests/guard-injection.bats and
# the PreToolUse hook check in tests/repo.bats read it, so a new file needs no edit in any of them:
# guard_settings_files <root>
guard_settings_files() {
  (
    cd "$1" && shopt -s nullglob &&
      printf '%s\n' settings/*.json *.settings.json bin/lib/gate-claude-settings.json toolkits/*/hooks/hooks.json
  ) | sort
}

# hold_file_lock <file> <-s|-x>: a process that holds the lock file <file> shared or exclusive until
# the test kills it (release_merge_lock); prints its pid once the lock is held.
hold_file_lock() {
  local lock=$1 pid
  mkdir -p "${lock%/*}"
  rm -f "$lock.held"
  # shellcheck disable=SC2016
  bash -c 'exec 9>>"$1" && flock "$2" -n 9 && : >"$1.held" && exec sleep 600' _ "$lock" "$2" >/dev/null 2>&1 3>&- &
  pid=$!
  wait_for_condition --alive "$pid" 30 "the lock's holder to write $lock.held" test -e "$lock.held" || return 1
  echo "$pid"
}

# hold_merge_lock <task>: a process that holds the task's merge lock as team-merge does, the file
# open and locked, until the test kills it; prints its pid once the lock is held.
hold_merge_lock() {
  hold_file_lock "$HOME/.local/state/agent-team/merge/$1.lock" -x
}

# release_merge_lock <pid>: ends hold_file_lock's process <pid>, and returns once it is gone, so
# the lock is free.
release_merge_lock() {
  kill "$1"
  wait_for_condition 30 "process $1 to end after its TERM" ! kill -0 "$1"
}

assert_equal() {
  if [[ $1 != "$2" ]]; then
    printf 'expected: %s\nactual:   %s\n' "$2" "$1" >&2
    return 1
  fi
}

assert_contains() {
  if [[ $1 != *"$2"* ]]; then
    printf 'expected to contain: %s\nactual: %s\n' "$2" "$1" >&2
    return 1
  fi
}

# assert_regex <text> <extended regex>
assert_regex() {
  if [[ ! $1 =~ $2 ]]; then
    printf 'expected to match: %s\nactual:   %s\n' "$2" "$1" >&2
    return 1
  fi
}

# tool_env_of <name>: the env that keeps a session's tool caches in <name>'s folder on disk, as
# JSON, as bin/lib/temp-files.sh session_tool_env gives it.
tool_env_of() {
  jq -cn --arg tools "$HOME/.cache/agent-team/sessions/$1/tools" '{NODE_COMPILE_CACHE: "\($tools)/node-compile-cache",
    PWTEST_CACHE_DIR: "\($tools)/playwright-transform", PUPPETEER_TMP_DIR: $tools}'
}
