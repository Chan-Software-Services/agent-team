# The team's shared library: every script in bin/ sources it first, passing its arguments.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/team.sh" "$@"
#
# Before anything else, a working directory that no longer exists (a folder deleted under the
# caller's shell) is left for HOME, saying so on stderr, since Claude Code, Node and others fail
# without one. It then applies bin/lib/platform.sh (Bash 5 or later; on macOS, Homebrew's GNU tools
# first on PATH), and after --help puts the tool directories of bin/lib/tools.lock, which
# bin/lib/tool-dirs holds, on PATH (team_tool_path), exported, so every script and every session it
# starts runs with that one PATH.
# It sets TEAM_HOME (unless already set, the first line of ~/.config/agent-team/home under HOME) and
# TEAM_HOME_FROM, answers --help with the calling script's header (then runs the script's help_more,
# if it defined one before sourcing), and provides die, usage_error, team_project, daniel_zone,
# daniel_zone_strict, daniel_clock, rust_core_steps, json_vars, email_kind, text_emails,
# refused_emails, ledger_append, teamd_run, ledger_push, records_push, task_events,
# task_event_array, known_task_events, open_task_events, task_status, task_worktrees, plan_task_dir,
# plan_files, pick_line, pick_due, project_worktree, pick_place, pick_state, pick_check,
# script_place_refusal, local_path, archive_left_out, rsync_rule, archive_task_dir, times_ms,
# machine_name, os_release_value, os_release, os_name, team_os, host_headless, boot_time,
# running_pids, op_approver_refusal, claude_cache_dir, tool_dir_list, tool_dirs, team_tool_path,
# fence_reason, offline_since, offline_hold, lease_refusal, worker_refusal, assistant_refusal,
# capture_refusal, toolkit_refusal, task_own_dirs, path_under, lease_reason, lease_gate, plain_path,
# worktree_git_dir, wt_run, wt_git, proof_wanted, proof_check, worktree_git_mismatch,
# worktree_git_refusal, worktree_changes, memory_setting, same_path, bounded, detached,
# docker_bounded, docker_silence, trust_probe, pool_name, pool_status, pool_entry, pool_slot,
# pool_slots, pool_trusted, pool_add_worktree, slot_changes, file_text, secret_targets,
# secret_paths, snapshot_left_out, inert_config, worktree_tree, snapshot_message, is_snapshot,
# wip_origin, borrow_objects, only_records, records_list, records_pathspecs, origin_git,
# origin_reason, commit_records, records_pushed, records_push_locked, fast_forward, follow_base,
# render_template, own_project, own_projects, own_bar, advisory_checks, review_app,
# review_app_repos, review_app_repo_lines, base64url, review_app_jwt, review_app_api,
# default_events_json, registered_pr, canonical_url, canonical_repo, origin_repo, moved_origin,
# pool_move_fix, team_home_url, attribution_lines, strip_attribution, live_sessions,
# session_context, machine_level, image_magic, image_type, discord_token, discord_api, discord_link,
# daniel_message, assistant_place, interview_thread_task, topic_place, answer_message, github,
# base_rules, base_rules_once, base_merge, host_merge, breaker_trips, clean_base_merges,
# queue_commit_problems, queue_commit_proof, dequeue_pr, without_merge_lock, fetch_locked,
# merge_locks_open, merge_lock_held, merge_locks_held, pr_task, review_refusal, pr_part,
# guarded_changes, pr_file_reasons, tickets_digest, ticket_graph_dir, task_state_json,
# pr_merge_gates, loose_objects, pack_size, story_file and findings_file, and sets IMAGE_TYPE,
# DATA_EMAIL, DATA_FILE_TYPE, DATA_PROVIDER, PACK_LOOSE, COORDINATOR_CHANNEL, INTERVIEW_CHANNEL,
# TOPIC_CHANNEL, ASSISTANT_CHANNEL, OPS_REQUEST_MAX_AGE, TOPIC_REQUEST_MAX_AGE, TOPIC_MAX_OPEN, and
# LEDGER_TASKS, LEDGER_KINDS and LEDGER_PUSH_DUE for ledger_push, TEAMD_OUT for teamd_run, pick_dir,
# pick_path and pick_lists for pick_place, pick and the pick_ variables its comment lists for
# pick_state, OS_RELEASE_VALUE for os_release_value, OS_NAME for os_name, TOOL_DIRS for
# tool_dir_list, FILE_TEXT for file_text, SECRET_TARGETS and SECRET_TARGETS_TEXT for secret_targets,
# which it sets empty and never exports, and three it sets empty, for a run that keeps one answer
# for all its reads to set, as only team-snapshot does, never exported: DEFAULT_EVENTS_FILE for
# default_events_json, BASE_RULES_DIR for base_rules_once and MERGE_LOCKS_HELD for merge_lock_held.
# It sources bin/lib/github-login.sh, whose header lists what it provides: the GitHub logins'
# functions and arrays, and bin/lib/temp-files.sh, whose header lists its own: team_mktemp,
# team_tmp_add, team_tmp_keep, team_tmp_rm, team_tmp_clean, team_exit_trap, team_exit_action,
# session_tmp_dir and session_cache_dir; and bin/lib/teamd.sh, whose header lists its own:
# teamd_path, team_cli_path, door_discord_path, teamd_build, teamd_unset_cargo_tmpdir, teamd_stale,
# teamd_current, teamd_sources_changed, teamd_prebuild and teamd_move, and TEAM_CODE, the code
# checkout, and TEAM_SNAPSHOT; through teamd.sh, bin/lib/sccache-server.sh, whose header lists its
# own: team_sccache_ensure, team_sccache_jobs, team_sccache_port, team_sccache_unit,
# team_sccache_listening and team_unit_cpu_quota; and bin/lib/ledger-read.sh, whose header lists its
# own: ledger_jq and ledger_read;
# and, in a guard hook, bin/lib/guard.sh, whose header lists its own: guard_check, guard_undecided,
# guard_at, guard_failed and guard_outcome;
# and, in a write-confined session's ledger_append, bin/lib/ledger-relay.sh, whose header lists its
# own.
# Exit codes: 0 done, 1 refused or a check failed, 2 usage error, 75 try again later; a guard hook
# that sets team_guard (below) exits 2 for every exit of its but 0.
# shellcheck shell=bash

# This library's directory, which holds the ledger contract: code, never the team home's data. Here
# it is as the caller named it, and below it is made absolute. Every script's start runs both, so
# neither starts a process for an absolute path. Read by Bash 3.2 too.
TEAM_LIB=${BASH_SOURCE[0]%/*}
[[ $TEAM_LIB != "${BASH_SOURCE[0]}" ]] || TEAM_LIB=.

# A guard hook decides or refuses: a PreToolUse hook of bin/hooks/ sets team_guard to its name
# before sourcing, and bin/lib/guard.sh, sourced first, gives it its checks report and the EXIT
# trap that ends any exit of its but 0 and 2, this library's own refusals and a failed command
# under set -e included, as an exit 2 with one line on stderr saying so, so the call is blocked
# even where its settings entry does not block on a failure. Read by Bash 3.2 too.
if [[ -n ${team_guard:-} ]]; then
  # shellcheck source=bin/lib/guard.sh
  source "$TEAM_LIB/guard.sh"
fi

# PWD names a directory other than ".", or none, once the one the shell is in is deleted. Read by
# Bash 3.2 too, before platform.sh's version check.
if [[ -z ${PWD:-} || ! $PWD -ef . ]]; then
  echo "${0##*/}: the current directory no longer exists; running from ~" >&2
  cd "$HOME" || exit 1
fi

# An absolute path with no empty, . or .. part is what cd and pwd print for it, a link in it
# included. Read by Bash 3.2 too.
if [[ $TEAM_LIB != /* || $TEAM_LIB/ == *//* || $TEAM_LIB/ == */./* || $TEAM_LIB/ == */../* ]]; then
  TEAM_LIB=$(cd "$TEAM_LIB/" && pwd)
fi

# shellcheck source=bin/lib/platform.sh
source "$TEAM_LIB/platform.sh"

# The team home, where the records live: TEAM_HOME when set; else the first line of
# ~/.config/agent-team/home, a path relative to HOME unless it is absolute; never the code
# checkout. TEAM_HOME_FROM says which (variable, setting, or none, where TEAM_HOME is empty).
# TEAM_HOME_PROBLEM is the refusal when neither names a directory, given after --help has had its
# chance; a script that sets team_home_report before sourcing (team-doctor, and the git hooks,
# the records hook, data-check, hook-paths, tests/run, team-heavy, team-capacity jobs, team-quota
# line and servers/install, which need none) is not refused, and reports it itself, and one that
# sets team_home_unnamed (team-bootstrap, which names it) is not refused while nothing names one.
TEAM_HOME_PROBLEM='' TEAM_HOME_FIX='name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home'
TEAM_HOME_FROM=variable
# shellcheck disable=SC2034 # TEAM_HOME_FROM is read by team-doctor and team-bootstrap
if [[ -z ${TEAM_HOME:-} && -f $HOME/.config/agent-team/home ]]; then
  TEAM_HOME_FROM=setting
  IFS= read -r TEAM_HOME <"$HOME/.config/agent-team/home" || true
  if [[ -z $TEAM_HOME ]]; then
    TEAM_HOME_PROBLEM="the setting ~/.config/agent-team/home names no team home; $TEAM_HOME_FIX"
  else
    [[ $TEAM_HOME == /* ]] || TEAM_HOME=$HOME/$TEAM_HOME
    [[ -d $TEAM_HOME ]] ||
      TEAM_HOME_PROBLEM="the team home $TEAM_HOME, named by ~/.config/agent-team/home, is not a directory; $TEAM_HOME_FIX"
  fi
elif [[ -z ${TEAM_HOME:-} ]]; then
  TEAM_HOME_FROM=none TEAM_HOME=''
  TEAM_HOME_PROBLEM="neither TEAM_HOME nor ~/.config/agent-team/home names the team home; $TEAM_HOME_FIX"
fi
# The GitHub logins, the worker login's and the owner's: where each lives and how a script runs gh
# on it.
# shellcheck source=bin/lib/github-login.sh
source "$TEAM_LIB/github-login.sh"
# Temporary files that go however the script ends, and the script's own exit action beside them.
# shellcheck source=bin/lib/temp-files.sh
source "$TEAM_LIB/temp-files.sh"
# The teamd the scripts run, built from this checkout when it is missing or stale.
# shellcheck source=bin/lib/teamd.sh
source "$TEAM_LIB/teamd.sh"
# The jq a script reads the ledger with.
# shellcheck source=bin/lib/ledger-read.sh
source "$TEAM_LIB/ledger-read.sh"
# The extensions of an image, an extended regular expression's alternatives matched in any case:
# the records hook refuses them (data-check) and a task's archive leaves them out
# (archive_left_out), so a screenshot never reaches the team home's history.
IMAGE_TYPE='png|jpe?g|gif|webp|bmp|tiff?|ico|svg|heic|heif|avif'
# An email address as the data rules find one, the file types after a name@word. that make it a
# file's name and no address (logo@2x.png), and the public providers whose addresses the records
# never take: data-check holds a change to them, and ledger_append each event, so no ledger line
# is one the records hook refuses in every later commit of the ledger.
DATA_EMAIL="[A-Za-z0-9._%+'-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,24}"
DATA_FILE_TYPE='png|jpe?g|svg|gif|webp|ico|js|ts|vue|css|scss|py|json|md|html|lock|map|mjs|cjs|txt|min'
DATA_PROVIDER='^(gmail|googlemail|hotmail|outlook|live|msn|yahoo|ymail|icloud|me|mac|aol|protonmail|proton|pm|gmx|mail|shaw|telus|rogers|sympatico|bell|yandex|qq|163|zoho|hey|fastmail)\.[a-z.]{2,8}$'

# The team home's loose objects at which team-timers run's pack step packs it on the lease holder
# (git gc, which since git 2.40, tools.lock's floor, packs the unreachable ones too, in a cruft
# pack, so none stays loose); team-doctor's team home pack line warns at twice as many.
# shellcheck disable=SC2034 # read by team-timers and team-doctor
PACK_LOOSE=200

# Refuse with a reason on stderr.
die() {
  echo "${0##*/}: $*" >&2
  exit 1
}

# Refuse a malformed command line; in a guard hook that has started its checks, could not decide
# at arguments (bin/lib/guard.sh).
usage_error() {
  echo "${0##*/}: $*" >&2
  if [[ -n ${team_guard:-} && -n ${_guard_checks:-} ]]; then
    guard_check arguments
    guard_undecided
  fi
  exit 2
}

# Print the calling script's header: the comment block under its shebang.
team_help() {
  sed -n '2,/^[^#]/{/^#/!q;s/^# \{0,1\}//;p}' "$0"
}

# The rows of the steps table of docs/rust-core.md in this code checkout (the directory above
# bin/), for architecture_steps in bin/lib/architecture.jq to read: "doc" once the doc has a line,
# "open" at its <!-- data: steps --> marker, each table row after it, then "close" at its closing
# marker; nothing, and no failure, when the doc cannot be read: rust_core_steps
rust_core_steps() {
  awk '
    FNR == 1 { print "doc" }
    $0 == "<!-- data: steps -->" { inside = 1; print "open"; next }
    inside && $0 == "<!-- /data: steps -->" { print "close"; exit }
    inside && /^\|/' "$TEAM_CODE/docs/rust-core.md" 2>/dev/null || true
}

# Read several values of one JSON document on stdin into shell variables, in one jq run: each
# <name> is set to its <filter>'s first output as text (a string as it is, null or no output
# empty, anything else compact JSON), with its trailing newlines stripped, as $(jq -r <filter>)
# strips them; the options after -- go to jq (-s, --arg, -L), and with --ledger it runs as
# ledger_jq, with the ledger's definitions and $contract. When jq fails (input that is not JSON), it
# fails with jq's status and sets nothing; with no document on stdin, it fails with 1 and sets
# nothing. The caller's local variables are set, so long as none is named _jv_*:
# json_vars [--ledger] <name>=<filter>... [-- <jq option>...] <<<"$json"
json_vars() {
  local _jv_filter='' _jv_out _jv_i _jv_run=jq
  local -a _jv_names=() _jv_values=()
  if [[ ${1:-} == --ledger ]]; then _jv_run=ledger_jq && shift; fi
  while (($#)) && [[ $1 != -- ]]; do
    [[ $1 =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.+)$ ]] || usage_error "json_vars: '$1' is not <name>=<jq filter>"
    _jv_names+=("${BASH_REMATCH[1]}")
    _jv_filter+="${_jv_filter:+, }([${BASH_REMATCH[2]}] | first | if . == null then \"\" elif type == \"string\" then . else tojson end)"
    shift
  done
  (($# == 0)) || shift
  _jv_out=$("$_jv_run" "[$_jv_filter] | @sh" -r "$@") || return
  [[ -n $_jv_out ]] || return 1
  eval "_jv_values=($_jv_out)"
  for _jv_i in "${!_jv_names[@]}"; do
    printf -v "${_jv_names[_jv_i]}" '%s' "${_jv_values[_jv_i]%"${_jv_values[_jv_i]##*[!$'\n']}"}"
  done
}

# The one rule on email addresses, which data-check's two policies and ledger_append hold to: the
# kind of one address: none (no address), service, fixture, owner (<owner>, git's user.email,
# lowercase, when given), provider or other: email_kind <address> [<owner>]
email_kind() {
  local addr=${1,,} owner=${2:-}
  local name=${addr%@*} domain=${addr##*@}
  if [[ $domain =~ \.($DATA_FILE_TYPE)$ || $domain =~ ^[0-9] ]]; then
    echo none
  elif [[ $name =~ ^no-?reply$ || $name == git || $domain == users.noreply.github.com ]]; then
    echo service
  elif [[ $domain =~ (^|\.)example(\.|$) || $domain =~ \.(test|invalid|localhost)$ ||
    $domain == localhost || $domain =~ (^|\.)ex\.(com|io|org)$ ]]; then
    echo fixture
  elif [[ -n $owner && $addr == "$owner" ]]; then
    echo owner
  elif [[ $domain =~ $DATA_PROVIDER ]]; then
    echo provider
  else
    echo other
  fi
}

# text_emails [<file>...]: each DATA_EMAIL address of stdin, one a line; of <file>s instead,
# those of each after a line "#<its place among them, from 1>", one that cannot be read giving none.
# Each byte no address holds is made a line break first. On a line holding an address, grep's -o
# tries each start after the last match and reads the run of address characters from there, the
# square of a long run: minutes for 1 MB of one line. Cut at the breaks, a run with no address is
# passed over in one pass. A run that holds one still costs the square of what follows it there.
text_emails() {
  local nth=0 file held="A-Za-z0-9._%+'@-"
  {
    if (($# == 0)); then
      LC_ALL=C tr -cs "$held" '\n'
    else
      for file; do
        printf '\n#%d\n' $((++nth))
        { LC_ALL=C tr -cs "$held" '\n' <"$file"; } 2>/dev/null || true
      done
    fi
  } | LC_ALL=C grep -aoE -e "$DATA_EMAIL" -e '^#[0-9]+$' || true
}

# How many addresses in the text on stdin the policy code or records refuses (code: a provider's
# or any other outside the fixture domains; records: a provider's but <owner>'s), as "<count>
# email address(es) <where>" for each kind it refuses, one per line in name order:
# refused_emails code|records [<owner>]
refused_emails() {
  local policy=$1 owner=${2:-} addr kind noun words
  local -A kind_count=()
  while IFS= read -r addr; do
    kind=$(email_kind "$addr" "$owner")
    case $policy:$kind in
      code:provider | code:other | records:provider) kind_count[$kind]=$((${kind_count[$kind]:-0} + 1)) ;;
    esac
  done < <(text_emails)
  for kind in "${!kind_count[@]}"; do
    noun=address words="outside the fixture domains"
    ((kind_count[$kind] == 1)) || noun=addresses
    [[ $kind != provider ]] || words="at a public provider"
    echo "${kind_count[$kind]} email $noun $words"
  done | sort
}

# What the event <line> holds that the records hook refuses, as "<field> holds <count> email
# address(es) at a public provider" for each string field (a list's item as <field>.<index>),
# joined by "; ", or nothing. Each field is read as the line writes it, escapes and all, since
# that is the text the hook reads (an escaped control character's last letters run into the
# address after it), and the owner is the team home's git user.email, as the hook's is:
# ledger_refused_data <line>
ledger_refused_data() {
  local owner field text words out=''
  owner=$(git -C "$TEAM_HOME" config user.email 2>/dev/null) || owner=''
  while IFS=$'\t' read -r field text; do
    while IFS= read -r words; do
      out+="${out:+; }$field holds $words"
    done < <(printf '%s\n' "$text" | refused_emails records "${owner,,}")
  done < <(jq -r 'paths(strings) as $p | getpath($p) | select(test("@"))
    | [($p | map(tostring) | join(".")), tojson] | @tsv' <<<"$1")
  printf '%s' "$out"
}

# The tasks and kinds this script appended to the ledger, in order, and whether one of them makes a
# push due (ledger_append), for ledger_push.
LEDGER_TASKS=() LEDGER_KINDS=() LEDGER_PUSH_DUE=''

# Append one JSON object as one line to the ledger through teamd ledger append (crates/teamd,
# bin/lib/teamd.sh), which takes an exclusive lock beside the ledger, ledger.jsonl.lock, the one
# bash's flock and team-current take, so two scripts never interleave a line. The append is the
# running teamd serve's, which teamd ledger append asks (crates/teamd/src/client.rs), and an append
# while it is down dies with "teamd is not running for <home>: ...". The event must meet the ledger
# contract (team-model's table, generated as bin/lib/ledger-contract.json), the calling script must
# be its kind's writer, and it may not hold v, writer or prev, which teamd writes: it appends the
# event's compact line, its keys in the order given, with "writer" (the calling script), "v" (the
# schema version, team-model's CURRENT_VERSION) and "prev" (the hash chain) after them.
# No string in it may hold what the records hook refuses (an address at a public provider), since
# the ledger is append-only and that line would fail every later commit of it: an event that holds
# an address is first refused here when it holds no object or more than one, then checked against
# the contract by teamd ledger check, then for the address, so the refusals come in the order they
# always did. These checks read the event alone, before the lock.
# Under the lock, the event of a writer in bin/lib/lifecycle.json's refusing_writers is checked
# against the task's state in the replay teamd's writer holds, not the ledger read afresh, so no
# other writer appends between the check and the append. An event the table takes is appended with
# nothing said. One it refuses is, from the table's lifecycle_from on, refused, "refusing a ledger
# event:
# lifecycle: <problems joined by ; >", with nothing appended; the table's is 2026-11-15T11:58:29Z,
# so it refuses every event logged now. With a lifecycle_from that is null or after the event's
# ts, as a test sets one through TEAM_LIFECYCLE_FROM, it is appended with one line on stderr per
# problem, "<script>: lifecycle: <problem> (logged anyway; bin/lib/lifecycle.json refuses it from
# its lifecycle_from, not set yet)", or "..., <lifecycle_from>)". Any other writer acted before it
# logs, so its event is appended unchecked, saying nothing, and team-log --check-lifecycle names
# it. With <seconds>, the lock is waited on at most that long (teamd's --wait), and a missing or
# stale teamd is refused, never built; a lock still held then is a refusal, before any lifecycle
# check, and so is a lock or ledger that cannot be written, or a last line torn since teamd started
# (its next start cuts it and keeps the bytes), nothing appended, whatever the caller's set -e.
# teamd's one writer takes appends in turn, and an append waits for its answer 30 seconds plus any
# <seconds>. Two cases get no answer in that time and end one "could not reach the teamd at
# <socket>: no answer within <n> seconds", nothing appended: an append with no <seconds> whose
# lock stays held past the 30 seconds, and an append queued behind another while the lock is held.
# Every refusal of teamd's, and a build of it that fails, dies with its last line on stderr, exit 1,
# whatever teamd's exit (teamd_run). An event of a kind the contract marks push (Daniel's word, or
# an outside fact) makes a push due, which the script's ledger_push makes. The writer is the calling
# script's name, but in bin/hooks/ledger-relay itself, which appends each relayed event as the
# script that spooled it, LEDGER_WRITER, so no other caller names another writer. In a
# write-confined session (AGENT_TEAM_CONFINE_WRITES=1, which confine.py sets) it appends nothing:
# ledger_relay_spool (bin/lib/ledger-relay.sh) checks the event as above, before the lock, and
# spools it for that hook, or refuses it: ledger_append <event> [<seconds>]
ledger_append() {
  if [[ ${AGENT_TEAM_CONFINE_WRITES:-} == 1 ]]; then
    # shellcheck source=bin/lib/ledger-relay.sh
    source "$TEAM_LIB/ledger-relay.sh"
    ledger_relay_spool "$1"
    return
  fi
  # Every local is prefixed, since a caller's exit action that runs from a die in here sees these
  # in place of its own variables of the same names (a task, an event).
  local append_object append_refused append_push append_task append_kind
  local append_writer=${0##*/} append_build_wait=() append_lock_wait=()
  if [[ $append_writer == ledger-relay && $0 -ef $TEAM_LIB/../hooks/ledger-relay ]]; then
    append_writer=${LEDGER_WRITER:-}
    [[ -n $append_writer ]] || die "names no LEDGER_WRITER for the relayed event: $1"
  fi
  [[ -z ${2:-} ]] || append_build_wait=(-w "$2") append_lock_wait=(--wait "$2")
  if [[ $1 =~ $DATA_EMAIL ]]; then
    # The objects the input holds, as teamd's append finds them, so a refusal of their count is in
    # its words; then the one object's contract refusal, then the address.
    append_object=$(jq -c 'objects' <<<"$1" 2>/dev/null) || append_object=''
    [[ -n $append_object ]] || die "not a JSON object for the ledger: $1"
    [[ $append_object != *$'\n'* ]] || die "not one JSON object for the ledger: $1"
    teamd_run "${append_build_wait[@]}" ledger check --writer "$append_writer" <<<"$append_object"
    append_refused=$(ledger_refused_data "$TEAMD_OUT")
    [[ -z $append_refused ]] ||
      die "refusing a ledger event: $append_refused, which the records never take and the append-only ledger could never drop; give it without the address"
  fi
  teamd_run "${append_build_wait[@]}" ledger append --writer "$append_writer" "${append_lock_wait[@]}" <<<"$1"
  read -r append_push append_task append_kind <<<"$TEAMD_OUT"
  [[ " ${LEDGER_TASKS[*]} " == *" $append_task "* ]] || LEDGER_TASKS+=("$append_task")
  [[ " ${LEDGER_KINDS[*]} " == *" $append_kind "* ]] || LEDGER_KINDS+=("$append_kind")
  [[ $append_push != true ]] || LEDGER_PUSH_DUE=1
}

# Run teamd (teamd_path, built first when it is missing or stale) with <args>, TEAM_HOME in its
# environment and the caller's stdin, its stdout in TEAMD_OUT, its trailing newline stripped, and
# what it says on stderr when it succeeds (an append's lifecycle warnings) on stderr. A copy of
# those words that fails, as on a stderr that is a pipe nobody reads any more, is passed over:
# teamd succeeded, so the caller goes on. On any failure, of the build or of teamd, whatever its
# exit, it dies with the last line of its stderr, or, when teamd said nothing there (a signal
# killed it), "teamd exited <n> and said nothing".
# With -w <seconds>, a missing or stale teamd is refused, never built (teamd_path). Its locals are
# prefixed, as ledger_append's are, for a caller's exit action:
# teamd_run [-w <seconds>] <args>...
TEAMD_OUT=''
teamd_run() {
  local run_teamd run_err run_said run_exit=0 run_build_wait=()
  if [[ $1 == -w ]]; then run_build_wait=("$2") && shift 2; fi
  run_err=$(team_mktemp)
  run_teamd=$(teamd_path "${run_build_wait[@]}" 2>"$run_err") || die "$(tail -n 1 "$run_err")"
  TEAMD_OUT=$(TEAM_HOME=$TEAM_HOME "$run_teamd" "$@" 2>"$run_err") || run_exit=$?
  if ((run_exit != 0)); then
    run_said=$(tail -n 1 "$run_err")
    die "${run_said:-teamd exited $run_exit and said nothing}"
  fi
  cat "$run_err" >&2 || true
  team_tmp_rm "$run_err"
}

# Commit and push the ledger at once when this script appended an event of a kind the contract
# marks push (ledger_append notes it), so Daniel's word and outside facts are on origin the moment
# they are logged; else do nothing. It commits ledger.jsonl alone as "chore: ledger <tasks>
# <kinds>", the tasks and kinds this script appended, and pushes the team home's branch through
# commit_records, each network call limited to 20 s. It prints nothing on stdout and never fails
# its caller: a commit that fails (the records hook refuses it) or a push that fails is one line
# on stderr, "<script>: the ledger is not on origin yet (<why>); the next checkpoint pushes it",
# and a machine that is fenced or lost the lease (lease_refusal) commits and pushes nothing,
# saying so in the same form. While the team holds offline (the heartbeat's offline flag) and the
# machine is not fenced, it makes no network call: it commits nothing and says GitHub is
# unreachable since when, in the first form, since the checkpoint of the heartbeat's back step
# commits and pushes the ledger. A team home that is no git checkout with an origin is left as it
# is, silently. Each script that writes a push kind calls it once, after its last event:
# ledger_push
ledger_push() {
  [[ -n ${LEDGER_PUSH_DUE:-} ]] || return 0
  LEDGER_PUSH_DUE=''
  records_push "the ledger" "commits and pushes no ledger" "chore: ledger ${LEDGER_TASKS[*]} ${LEDGER_KINDS[*]}" ledger.jsonl
}

# Commit the records at <path>... (relative to the team home) alone as <message> and push the team
# home's branch, as ledger_push does for the ledger, with <noun> naming what is not on origin yet
# ("the ledger", "the zone") and <does> what a fenced machine or one that lost the lease
# commits and pushes no <noun> of, in lease_refusal's words. It prints nothing on stdout and never
# fails its caller; a failure is one line on stderr, "<script>: <noun> is not on origin yet
# (<why>); the next checkpoint pushes it": records_push <noun> <does> <message> <path>...
records_push() {
  local noun=$1 does=$2 message=$3 why err since
  shift 3
  [[ -e $TEAM_HOME/.git ]] && git -C "$TEAM_HOME" remote get-url origin >/dev/null 2>&1 || return 0
  if ! fence_reason >/dev/null && since=$(offline_since); then
    echo "${0##*/}: $noun is not on origin yet (GitHub is unreachable since $(daniel_clock "$since"), and the team is holding); the next checkpoint pushes it" >&2
    return 0
  fi
  if why=$(lease_refusal "$does"); then
    echo "${0##*/}: $noun is not on origin yet ($why)" >&2
    return 0
  fi
  err=$(team_mktemp) || return 0
  team_tmp_add "$err.net"
  if ! (NET_ERR=$err.net NET_TIMEOUT=20 commit_records "$message" "$@" \
    >/dev/null 2>"$err"); then
    why=$({ grep -m1 . "$err" || true; } | sed -E "s/^${0##*/}: team home: //; s/^committed [0-9a-f]+ [^;]*; //; s/:$//")
    echo "${0##*/}: $noun is not on origin yet (${why:-commit_records failed with no reason}); the next checkpoint pushes it" >&2
  fi
  team_tmp_rm "$err" "$err.net"
  return 0
}

# All of a task's events, in ledger order, one compact object per line, each url canonical and
# in the wire's version 2 names (read_event in bin/lib/ledger.jq; lines that are not JSON objects
# are skipped): task_events T<n>
task_events() {
  ledger_read "$1" 'repo_ends as $ends | inputs | fromjson? | select(type == "object" and .task == $task) | read_event($ends)' -cnR --arg task "$1"
}

# A task's events as one compact JSON array in ledger order, each url canonical and in version 2's
# names, as task_events reads them, [] when it has none, in one jq run: task_event_array T<n>
task_event_array() {
  ledger_read "$1" 'repo_ends as $ends | [inputs | fromjson? | select(type == "object" and .task == $task) | read_event($ends)]' -cnR --arg task "$1"
}

# A task's events as one JSON array in ledger order, refusing a task the ledger has no events for:
# known_task_events T<n>
known_task_events() {
  local events
  events=$(task_event_array "$1")
  [[ $events != '[]' ]] || die "unknown task $1: the ledger has no events for it"
  printf '%s\n' "$events"
}

# A task's events as one JSON array in ledger order, refusing a task that is not open: one with
# no opened event, or a closed one: open_task_events T<n>
open_task_events() {
  local events
  events=$(task_event_array "$1")
  case $(task_status "$events") in
    open) printf '%s\n' "$events" ;;
    closed) die "$1 is closed" ;;
    *) die "$1 is not open: the ledger has no opened event for it" ;;
  esac
}

# A task's status from its events (one JSON array): open, closed, legacy or unknown, as
# task_status in ledger.jq tells it: task_status '<events>'
task_status() {
  ledger_jq task_status -r <<<"$1"
}

# Read the live session list (claude agents --json, a JSON array) into LIVE_SESSIONS, once per
# run: later calls keep the first read.
LIVE_SESSIONS=''
live_sessions() {
  [[ -z ${LIVE_SESSIONS:-} ]] || return 0
  LIVE_SESSIONS=$(claude agents --json | jq -ce 'select(type == "array")' 2>/dev/null) ||
    die "cannot read the live session list (claude agents --json)"
}

# The team's resource level as one compact line: team-level status --stored --json's object, read
# from the stored readings only (it takes none), or {error} with the last line team-level said on
# stderr (~ for the home directory) when it fails; what it says on stderr when it succeeds (a
# registry it cannot read, so no cost estimates) is dropped: machine_level
machine_level() {
  local out err line
  out=$(team_mktemp)
  err=$(team_mktemp)
  if TEAM_HOME=$TEAM_HOME "$(dirname "$TEAM_LIB")/team-level" status --stored --json >"$out" 2>"$err" </dev/null &&
    jq -ce 'select(.schema == "team-level/1")' "$out" 2>/dev/null; then
    :
  else
    line=$(grep . "$err" | tail -n 1) || line="team-level failed with no reason given"
    jq -cn --arg error "${line//"$HOME/"/"~/"}" '{error: $error}'
  fi
  team_tmp_rm "$out" "$err"
}

# A task's open worktrees (opened and added, minus returned), one compact {task, project, branch,
# worktree, ticket} per line, ticket null but for a ticket worktree (open_worktrees in
# bin/lib/ledger.jq), each worktree a path on this machine (local_path):
# task_worktrees T<n>
task_worktrees() {
  [[ ! -e $TEAM_HOME/ledger.jsonl ]] ||
    ledger_jq 'open_worktrees(inputs | select(.task == $task); $home)' -nc --arg task "$1" "$TEAM_HOME/ledger.jsonl"
}

# The task directory of a task's open worktree in its first project (its opened's project; the
# latest of that project's open worktrees, task_worktrees), as <worktree>/<task_dir>, with
# <task_dir>, the registry's, after a tab; nothing when the task has no opened, or no open worktree
# there that is a directory on this machine. Fails when the registry has no task_dir for that
# project: plan_task_dir T<n>
plan_task_dir() {
  local project worktree dir
  project=$(task_event_array "$1" | jq -r 'first(.[] | select(.event == "opened") | .project | strings) // empty')
  [[ -n $project ]] || return 0
  worktree=$(task_worktrees "$1" | jq -r --arg p "$project" 'select(.project == $p) | .worktree | strings' | tail -n 1)
  [[ -n $worktree && -d $worktree ]] || return 0
  dir=$(team_project "$project" task_dir) || return 1
  dir=${dir%/}
  printf '%s\t%s\n' "$worktree/$dir" "$dir"
}

# The files of a task's plan, as one compact JSON object of each file's path to its sha256, in
# this order, each one only when it exists: tasks/T<n>/plan.md in the team home, by that path, and
# spec.md and scope.txt in its task directory (plan_task_dir), by their paths in the repository
# (<task_dir>/spec.md). team-log records them on a plan-approved, and team-merge compares them at
# the merge, so both read the same files the same way. Fails as plan_task_dir does: plan_files T<n>
plan_files() {
  local task=$1 found file
  local -a pairs=()
  [[ ! -f $TEAM_HOME/tasks/$task/plan.md ]] ||
    pairs+=("tasks/$task/plan.md" "$(sha256sum -- "$TEAM_HOME/tasks/$task/plan.md" | cut -d' ' -f1)")
  found=$(plan_task_dir "$task") || return 1
  if [[ -n $found ]]; then
    for file in spec.md scope.txt; do
      [[ ! -f ${found%%$'\t'*}/$file ]] ||
        pairs+=("${found#*$'\t'}/$file" "$(sha256sum -- "${found%%$'\t'*}/$file" | cut -d' ' -f1)")
    done
  fi
  jq -nc '$ARGS.positional as $p | reduce range(0; $p | length; 2) as $i ({}; .[$p[$i]] = $p[$i + 1])' --args "${pairs[@]}"
}

# The spec's Pick: line in the plan's <task dir>, without its label and trailing space, as
# "<sha256>; B2 by 06, C1 by 08", outside a fenced code block, as team-tickets reads it; nothing
# with none: pick_line <task dir>
pick_line() {
  [[ ! -f $1/spec.md ]] || awk '{ sub(/[[:space:]]+$/, "") }
    /^[[:space:]]*(```|~~~)/ { fence = !fence; next }
    !fence && sub(/^(\*\*Pick:\*\*|Pick:) +/, "") && /^[0-9a-f]+(; .*)?$/ { print; exit }' "$1/spec.md"
}

# The options Daniel picked (pick/pick.json in the plan's task directory, plan_task_dir) that are
# due in <project>'s PR now, one per line in the pick's order, nothing with no pick: each whose
# ticket, by the spec's Pick: line (pick_line), is of <project>, done, and done since <project>'s
# latest merged part (phase_start in bin/lib/ledger.jq); and every one the line gives no ticket, and
# for a small task whose PR is all of it (whole_by_its_pr). With --ever, each one a PR of <project>
# is ever to finish, its ticket done or not. Fails when the pick, the task directory or the tickets
# cannot be read: pick_due T<n> <project> [--ever]
pick_due() {
  local task=$1 project=$2 ever=${3:-} found options by events tickets='[]'
  found=$(plan_task_dir "$task") || return 1
  found=${found%%$'\t'*}
  [[ -n $found && -f $found/pick/pick.json ]] || return 0
  options=$(jq -c '[.parts[].options[]]' "$found/pick/pick.json") || return 1
  events=$(task_event_array "$task") || return 1
  by=$(pick_line "$found") || return 1
  if [[ $by == *'; '* ]] && ! ledger_jq whole_by_its_pr -e <<<"$events" >/dev/null; then
    by=${by#*; }
    tickets=$(TEAM_HOME=$TEAM_HOME "$(dirname "$TEAM_LIB")/team-tickets" "$task" --json) || return 1
  else
    by=''
  fi
  ledger_jq '. as $events | phase_start($project) as $start
    | ($by | [splits(", *") | split(" by ") | select(length == 2) | {key: .[0], value: .[1]}]
       | from_entries) as $by
    | $options[] | . as $option | $by[$option] as $ticket
    | select($ticket == null or (
        any($tickets[]; .ticket == $ticket and .project == $project and ($ever != "" or .state == "done"))
        and ($ever != "" or any($events[$start:][]; .event == "ticket-done" and .ticket == $ticket))))' \
    -r --arg project "$project" --arg by "$by" --arg ever "$ever" \
    --argjson options "$options" --argjson tickets "$tickets" <<<"$events"
}

# The task's own open worktree in <project> (never a ticket worktree), from its events on stdin as a
# JSON array, or a refusal: project_worktree T<n> <project>
project_worktree() {
  local task=$1 worktree
  worktree=$(ledger_jq '[open_worktrees(.[]; $home) | select(.project == $p and .ticket == null)] | last
      | select(. != null) | .worktree | tostring' -r --arg p "$2")
  [[ -n $worktree ]] || die "$task has no open worktree in $2"
  echo "$worktree"
}

# Sets pick_dir, where the comparison with Daniel's pick is in the task's own worktree in <project>,
# pick_path, the same from the worktree's root, and pick_lists, the lists asked about beside it
# (asked-<c8>.json), as pick_accepted takes them, from the task's events on stdin as a JSON array:
# pick_place T<n> <project>
# shellcheck disable=SC2034 # the three are the caller's to read
pick_place() {
  local worktree
  local -a asked_lists
  worktree=$(project_worktree "$1" "$2") || exit 1
  pick_path=$(team_project "$2" task_dir) || exit 1
  pick_path=${pick_path%/}/pick
  pick_dir=$worktree/$pick_path
  pick_lists='{}'
  asked_lists=("$pick_dir"/asked-*.json)
  [[ -e ${asked_lists[0]} ]] || return 0
  pick_lists=$(jq -nc '[inputs | {key: (input_filename | capture("asked-(?<c8>[^/]*)[.]json$").c8), value: .}] | from_entries' "${asked_lists[@]}") ||
    die "cannot read the differences asked about in $pick_dir"
}

# How the built screen of the PR in <project> stands beside Daniel's pick at <head>, from the task's
# events on stdin as a JSON array: pick_state T<n> <project> <head>. Sets $pick, null with no option
# due there (pick_due), else an object read from compare.json, the comparison `look compare` left in
# <project>'s worktree, the lists asked about beside it (asked-<c8>.json) and the ledger, with its
# parts in variables of their own:
# pick_held, the latest ask whose answer still asks for fixes at <head>, "" with none, and pick_fix,
# those differences and Daniel's words, as a round names them (pick_held in ledger.jq): both hold
# whatever compare.json now says.
# pick_missing, what a comparison of <head> lacks, "" when it is whole: every picture the plan's
# pick has of a due option is paired, and every pair is on disk with the sha256 compare.json has of
# it; with something missing only pick_c8, pick_held and pick_fix are set beside it.
# pick_c8, the first 8 characters of compare.json's sha256; pick_pairs, the file names of its pairs,
# and pick_unposted, those no attachment-posted of the task names, JSON lists.
# pick_open, the differences Daniel has not accepted (pick_accepted), and pick_list, the list
# asked about, null with none, JSON lists of {option, view, words, reason}.
# pick_id, the latest ask of this comparison, "" with none; pick_answered, 1, 2, 3 or ? as
# pick_answer reads its answer, ? too when its list is gone, "" while there is none, with
# pick_words, Daniel's words.
# shellcheck disable=SC2034 # what it sets is the caller's to read
pick_state() {
  local task=$1 project=$2 head=$3 events due plan part shots compare='null' found
  local -a shot_lists=()
  pick=null pick_missing='' pick_c8='' pick_pairs='[]' pick_unposted='[]' pick_open='[]' pick_list='null'
  pick_id='' pick_answered='' pick_words='' pick_held='' pick_fix=''
  events=$(cat)
  due=$(pick_due "$task" "$project") || die "cannot tell which options of Daniel's pick are due in $project"
  [[ -n $due ]] || return 0
  plan=$(plan_task_dir "$task") || die "cannot tell where $task's plan is"
  plan=${plan%%$'\t'*}/pick
  while IFS= read -r part; do
    [[ ! -f $plan/$part/shots.json ]] || shot_lists+=("$plan/$part/shots.json")
  done < <(jq -r '.parts | keys[]' "$plan/pick.json")
  shots=$(jq -sc 'add // []' "${shot_lists[@]}" </dev/null) || die "cannot read the pictures of $task's pick in $plan"
  pick_place "$task" "$project" <<<"$events"
  if [[ -f $pick_dir/compare.json ]]; then
    compare=$(jq -ce 'select((.head | type) == "string" and (.pairs | type) == "array" and (.differences | type) == "array")' \
      "$pick_dir/compare.json" 2>/dev/null) || die "$pick_dir/compare.json is no comparison look compare wrote"
    pick_c8=$(sha256sum <"$pick_dir/compare.json" | cut -c 1-8)
  fi
  found=$(cd -- "$pick_dir" 2>/dev/null && find . -maxdepth 1 -type f -name 'pair-*.png' -exec sha256sum {} +) || found=''
  pick=$(ledger_jq '. as $events
    | ($due | split("\n")) as $due
    | [$found | split("\n")[] | capture("^(?<sha256>[0-9a-f]{64}) [ *][.]/(?<file>.*)$")] as $found
    | # A title or a name goes in a command the coordinator copies.
      def plain: gsub("[^A-Za-z0-9._ -]"; "");
    (pick_held($lists; $project; $head; $compare; $c8) // {id: "", fix: ""}) as $held
    | if $compare == null then {missing: "there is no comparison of \($due | and_text | plain) with the pick yet"}
    elif same_head($compare.head; $head) | not then
      {missing: "the comparison of \($due | and_text | plain) with the pick is of \($compare.head[:8] | plain), an earlier head"}
    else
      [$compare.pairs[] | select({sha256, file} | IN($found[]))] as $whole
      | [($shots[] | select(.option | IN($due[])) | {option, view}),
         ($due[] | select(. as $option | any($shots[]; .option == $option) | not) | {option: ., view: null}),
         ($compare.pairs[] | {option, view})
         | . as $want | select(any($whole[]; .option == $want.option and ($want.view == null or .view == $want.view)) | not)
         | "\(.option) \(.view // "")" | one_line | plain] as $lacks
      | if $lacks != [] then
          {missing: "the comparison has no pair of \(reduce $lacks[] as $l ([]; if IN(.[]; $l) then . else . + [$l] end) | and_text)"}
        else
          [$compare.pairs[].file] as $pairs
          | [$events[] | select(.event == "attachment-posted") | .file] as $posted
          | ($events | pick_accepted($lists)) as $accepted
          | ($events | pick_ask($c8)) as $id
          | $lists[$c8] as $list
          | (if $id == "" or ($events | latest_answer($id)) == null then {n: ""}
             elif $list == null then {n: "?", words: ""}
             else $events | pick_answer($id; $list | length) end) as $answer
          | {missing: "", pairs: $pairs, unposted: ($pairs - $posted),
             open: [$compare.differences[] | select({option, view, words} | IN($accepted[]) | not)],
             list: $list, id: $id, n: $answer.n, words: ($answer.words // "")}
        end
    end
    | . + {held: $held.id, fix: $held.fix}' -c --arg project "$project" --arg due "$due" --arg found "$found" --arg head "$head" --arg c8 "$pick_c8" --argjson shots "$shots" \
    --argjson compare "$compare" --argjson lists "$pick_lists" <<<"$events") || die "cannot compare $task's build with Daniel's pick"
  json_vars pick_missing=.missing pick_pairs=.pairs pick_unposted=.unposted pick_open=.open pick_list='.list | tojson' \
    pick_id=.id pick_answered=.n pick_words=.words pick_held=.held pick_fix=.fix <<<"$pick" || exit 1
}

# How the PR of <project> at <head> stands beside Daniel's pick, for team-merge: one JSON object,
# {"problems": [...], "head": <the head the comparison is of, null when nothing is compared>}, each
# problem a reason not to merge that ends with the command that clears it or, for a pick that is not
# the one the line names, with what to put right. No problem while the plan's spec.md has no Pick:
# line, or no plan of the task is on this machine. The pick on disk must be the one the line names.
# With an option due in <project> (pick_due), the comparison must be of the reviewed head
# (reviewed_head, so a head team-catch-up made keeps its review's: the caller checks with git that
# it did), hold every pair, be in the task's thread, and list no difference Daniel has not accepted
# (pick_state), with no ask about another comparison still open; an answer that asks for fixes at
# that head is the one problem named, whatever the comparison says. Fails, the reason on stderr,
# when any of it cannot be read:
# pick_check T<n> <project> <head>
pick_check() {
  local task=$1 project=$2 head=$3 found dir line hash='' events reviewed='' count again posts='' fixes='' asks='' waits id
  # shellcheck disable=SC2034 # pick_state sets each, and not every one is read here
  local pick pick_missing pick_c8 pick_pairs pick_unposted pick_open pick_list pick_id pick_answered pick_words
  # shellcheck disable=SC2034 # as above
  local pick_held pick_fix pick_dir pick_path pick_lists
  local -a pick_wants=()
  found=$(plan_task_dir "$task") || return 1
  dir=${found%%$'\t'*}
  line=''
  [[ -z $dir ]] || line=$(pick_line "$dir") || return 1
  if [[ -z $line ]]; then
    echo '{"problems":[],"head":null}'
    return 0
  fi
  [[ ! -f $dir/pick/pick.json ]] || hash=$(sha256sum <"$dir/pick/pick.json") || return 1
  if [[ ${hash%% *} != "${line%%;*}" ]]; then
    pick_wants+=("the pick is not the one the plan names: put ${found#*$'\t'}/pick back as the plan's approval had it, or write the line team-tickets $task --check names in spec.md and have the plan approved again")
  else
    events=$(task_event_array "$task") || return 1
    reviewed=$(ledger_jq 'reviewed_head($head)' -r --arg head "$head" <<<"$events") || return 1
    pick_state "$task" "$project" "$reviewed" <<<"$events"
    # What a caught-up head's comparison wants is cleared by a review of that head.
    if ledger_jq 'same_head($a; $b)' -ne --arg a "$reviewed" --arg b "$head" >/dev/null; then
      again="run team-next $task --report <the passing review's report id>"
      posts=', which posts it' fixes=', which hands them to the builder' asks=', which asks them'
    else
      again="render team-brief $task rereview --set since=\"the comparison with the pick is of ${reviewed:0:8}, an earlier head\""
    fi
    if [[ $pick == null ]]; then
      reviewed=''
    elif [[ -n $pick_held ]]; then
      [[ -z $pick_missing ]] || reviewed=''
      pick_wants+=("Daniel asked for fixes in $pick_held: $again$fixes")
    elif [[ -n $pick_missing ]]; then
      reviewed=''
      pick_wants+=("no comparison of ${head:0:8} with Daniel's pick: render team-brief $task rereview --set since=\"$pick_missing\"")
    else
      if [[ $pick_unposted != '[]' ]]; then
        pick_wants+=("the comparison of ${head:0:8} is not in the thread: $again$posts")
      fi
      if [[ $pick_open != '[]' ]]; then
        count=$(jq -rn --argjson list "$pick_list" --argjson open "$pick_open" \
          '($list // $open | length) as $n | "\($n) difference\(if $n == 1 then "" else "s" end)"') || return 1
        if [[ -n $pick_id && -z $pick_answered ]]; then
          again="take their answer with team answer $task $pick_id <message id>"
        else
          again+=$asks
        fi
        pick_wants+=("Daniel has not answered ${pick_id:-pick-$pick_c8}, which lists $count: $again")
      else
        waits=$(ledger_jq 'lifecycle.asks[] | select(.passed | not) | .id | select(is_pick_ask)' -r <<<"$events") || return 1
        for id in $waits; do
          pick_wants+=("Daniel has not answered $id, asked about another comparison: take their answer with team answer $task $id <message id>")
        done
      fi
    fi
  fi
  jq -cn '{problems: $ARGS.positional, head: ($reviewed | select(. != "") // null)}' --arg reviewed "$reviewed" --args "${pick_wants[@]}"
}

# Why team-run-approved would never run the script at <path>, a file, for <task>, or fail when it
# would: its symbolic links resolved, it lies under none of the task's open worktrees or the team
# home's tasks/<task>/ (each resolved too), so the reason names <path> as given, ends "so <so>"
# and lists those places. team-run-approved refuses with it before running, as teamd's ask verb
# (team ask --script) does before asking: script_place_refusal <task> <path> <so>
script_place_refusal() {
  local task=$1 path=$2 so=$3 real worktree place
  local -a places=()
  real=$(realpath -e -- "$path")
  while IFS= read -r worktree; do
    [[ -z $worktree || ! -d $worktree ]] || places+=("$(realpath -e -- "$worktree")")
  done < <(task_worktrees "$task" | jq -r '.worktree')
  places+=("$(realpath -m -- "$TEAM_HOME/tasks/$task")")
  for place in "${places[@]}"; do
    [[ $real != "$place"/* ]] || return 1
  done
  echo "$path is not under $task's worktrees or its task directory, so $so: $(printf '%s, ' "${places[@]}" | sed 's/, $//')"
}

# A recorded path as the same path on this machine: one under /home/<name> or /Users/<name> is
# re-rooted to this HOME, since every machine keeps the same layout under its home; any other
# path is printed unchanged. Recorded paths stay as written; readers map them: local_path <path>
local_path() {
  ledger_jq '$path | local_path($home)' -nr --arg path "$1"
}

# The paths of the task directory <dir> that have no place in the team home's history, so its
# archive leaves them out, each as "<why>\t<path>" (relative to <dir>), NUL-terminated, in this
# order, sorted within each:
#   UI capture         a top-level ui/ (a frontend capture's files stay on the machine that took
#                      them)
#   stack logs         a top-level stack-logs/, where team-stack down saves each service's log
#                      tail: for the builder at the time, never the records
#   Lighthouse reports a ui-check run's lighthouse/, ui-check/<run>/lighthouse (its failing
#                      audits are in the run's findings.md, which is kept)
#   nested repository  a directory holding .git, or a bare repository's HEAD, objects/ and refs/,
#                      the outermost of those inside one another; one in a folder of Playwright or
#                      build output goes with that folder, under its reason
#   dependencies       a directory named node_modules, .venv, venv or __pycache__
#   over 200 files     what brings each other directory holding more than 200 files through
#                      its subdirectories (none counted inside a directory another reason
#                      names) to 200 at most: its crowded subdirectories by this same rule, then
#                      its largest other subdirectories, the largest first and a research
#                      task's work/probes/ last, at most ten of them, or else the directory
#                      whole; at work/ beside probes, as many as it takes, so the probes go
#                      only after every other subdirectory, when work/'s own files leave no
#                      room for them
#   link               a symbolic link
#   video              a file named .webm, .mp4, .m4v, .mov, .mkv or .avi, in any case (a
#                      Playwright sweep's video.webm)
#   Playwright output  a directory named test-results, playwright-report or blob-report, and a
#                      trace (trace.zip, or a name ending in .trace.zip or -trace.zip)
#   build output       a directory named dist, and a minified bundle, a source map or a font (a
#                      name ending in .min.js, .min.mjs, .min.cjs, .min.css, .map, .ttf, .otf,
#                      .woff, .woff2 or .eot, in any case)
#   image              a file whose extension IMAGE_TYPE names, in any case, or whose first
#                      bytes image_magic reads as an image's (a screenshot is never kept in git;
#                      the records hook refuses one)
#   over 1 MiB         a file over 1 MiB
#   may hold a secret  a path secret_paths names
#   email at a public  a file whose bytes hold an address refused_emails records counts, the
#   provider           owner being the team home's git user.email: the records hook refuses it,
#                      and one such file would stop every checkpoint's commit of its task
# Nothing is looked for inside a directory a reason names, nor in a file an earlier reason names.
# What is kept is bounded so: no file over 1 MiB, and no directory under <dir> over 200 files,
# a research task's probes as any other path. This is the one place the list is written; the
# scripts that archive, and their docs, point here.
# One find looks at the whole directory first, asking of each path what the rules below ask, and a
# rule's own walk runs only when some path answered it, so a directory of plain text costs that look
# and one walk that lists its files, whose bytes and names are then looked at.
# A missing directory has none: archive_left_out <dir>
archive_left_out() {
  (
    export LC_ALL=C
    cd "$1" 2>/dev/null || exit 0
    local skip=(-path ./ui) dir
    # skip_path <path>: look for nothing inside <path>, its find wildcards escaped.
    skip_path() {
      local pattern=${1//\\/\\\\}
      pattern=${pattern//\*/\\*} pattern=${pattern//\?/\\?} pattern=${pattern//\[/\\[}
      skip+=(-o -path "./$pattern")
    }
    [[ ! -d ui ]] || printf 'UI capture\tui\0'
    if [[ -d stack-logs && ! -L stack-logs ]]; then
      printf 'stack logs\tstack-logs\0'
      skip_path stack-logs
    fi
    if [[ -d ui-check && ! -L ui-check ]]; then
      while IFS= read -r -d '' dir; do
        printf 'Lighthouse reports\t%s\0' "$dir"
        skip_path "$dir"
      done < <(find ui-check -mindepth 2 -maxdepth 2 -type d -name lighthouse -print0 | sort -z)
    fi
    # The directory rules, each read by its name through set_pruned's, dir_rule's and file_rule's
    # namerefs.
    # shellcheck disable=SC2034 # read by name
    local is_deps=(-type d \( -name node_modules -o -name .venv -o -name venv -o -name __pycache__ \)) \
      is_playwright=(-type d \( -name test-results -o -name playwright-report -o -name blob-report \)) \
      is_build_output=(-type d -name dist)
    local is_image=(-regextype posix-extended -iregex ".*\\.($IMAGE_TYPE)")
    local is_video=(-type f -regextype posix-extended -iregex '.*\.(webm|mp4|m4v|mov|mkv|avi)')
    local is_trace=(-type f \( -iname trace.zip -o -iname '*.trace.zip' -o -iname '*-trace.zip' \))
    local is_bundle=(-type f -regextype posix-extended -iregex '.*(\.min\.(js|mjs|cjs|css)|\.map|\.(ttf|otf|woff2?|eot))')
    # A file left out by its name alone, never read for an image, a size, a secret or an address.
    local is_named=(\( "${is_video[@]}" \) -o \( "${is_trace[@]}" \) -o \( "${is_bundle[@]}" \))
    # seen: a letter for each path but those in ui/ or in a .git other than the root's (whose
    # directory is a repository, left out whole), f when it is no directory, then one for each rule
    # that could name it: r repository, d dependencies, l link, v video, p Playwright output, b
    # build output, i image and s over 1 MiB. Each asks with the rule's own test, so a rule whose
    # letter is not there would find nothing. It only says where to look: what is left out is the
    # rules' own.
    local seen
    seen=$(find . -mindepth 1 -path ./ui -prune -o \( \
      ! -type d -printf f , \
      \( -name .git -o -name HEAD \) -printf r , \
      \( "${is_deps[@]}" \) -printf d , \
      -type l -printf l , \
      "${is_video[@]}" -printf v , \
      \( \( "${is_playwright[@]}" \) -o \( "${is_trace[@]}" \) \) -printf p , \
      \( \( "${is_build_output[@]}" \) -o \( "${is_bundle[@]}" \) \) -printf b , \
      -type f "${is_image[@]}" -printf i , \
      -type f -size +1048576c -printf s , \
      -name .git ! -path ./.git -prune \)) || true
    # set_pruned [<rule>...]: set pruned to what skip names, as it grows, and what each directory
    # rule (is_deps, is_playwright, is_build_output) matches but the rules named, the one place
    # their list is written.
    local -a pruned
    set_pruned() {
      local pruned_rule
      pruned=(\( "${skip[@]}" \))
      for pruned_rule in is_deps is_playwright is_build_output; do
        [[ " $* " != *" $pruned_rule "* ]] || continue
        local -n pruned_test=$pruned_rule
        pruned+=(-o \( "${pruned_test[@]}" \))
        unset -n pruned_test
      done
    }
    # walk <from> <expression>: find under <from>, never inside what skip or a directory rule
    # names; the expression applies to every other path.
    walk() {
      set_pruned
      find "$1" -mindepth 1 \( "${pruned[@]}" \) -prune -o "${@:2}"
    }
    # dir_rule <reason> <rule> [<rule>...]: name, as <reason>, each outermost directory the first
    # <rule> matches, never inside what skip or a directory rule other than those given matches.
    dir_rule() {
      local -n dir_test=$2
      set_pruned "${@:2}"
      find . -mindepth 1 \( "${pruned[@]}" \) -prune -o \( "${dir_test[@]}" \) -printf "$1\t%P\0" -prune | sort -z
    }
    # The nested repositories, one inside a dependency tree too: the directory of each .git and each
    # HEAD, with a slash after it so that what a directory holds sorts right after it, before the
    # next name that starts as its own does. Each joins skip, so no later walk looks for one.
    local repo_dir repo_last='' repos=()
    if [[ $seen == *r* ]]; then
      set_pruned is_deps
      while IFS= read -r -d '' repo_dir; do
        repo_dir=${repo_dir#./}
        [[ -n $repo_dir && (-z $repo_last || $repo_dir != "$repo_last"*) ]] || continue
        [[ -e ${repo_dir}.git || (-f ${repo_dir}HEAD && -d ${repo_dir}objects && -d ${repo_dir}refs) ]] || continue
        repo_last=$repo_dir
        repos+=("${repo_dir%/}")
        skip_path "${repo_dir%/}"
      done < <(find . -mindepth 1 \( "${pruned[@]}" \) -prune -o \
        \( -name .git -printf '%h/\0' ! -path ./.git -prune -o -name HEAD -printf '%h/\0' \) | sort -zu)
      ((${#repos[@]} == 0)) || printf 'nested repository\t%s\0' "${repos[@]}" | sort -z
    fi
    [[ $seen != *d* ]] || dir_rule dependencies is_deps
    # crowd_count[<dir>]: how many files <dir> holds through its subdirectories, none inside what
    # skip or a directory rule names, counted in one walk; a directory holding none has no entry,
    # and none has when seen holds at most 200 letters, so at most 200 files (it has a letter or
    # more for each). The walk prints the directory of each file, and a run of the same directory
    # adds its length once to that one and each above it. crowd_names holds each directory counted
    # and crowd_subs_of[<dir>] the places there of those right under <dir>, "." being the root,
    # noted when a directory is first counted, so no later step goes through them all for one.
    local -A crowd_count=() crowd_subs_of=()
    local crowd_dir crowd_up crowd_i crowd_run=0 crowd_files=() crowd_names=()
    ((${#seen} <= 200)) || mapfile -d '' -t crowd_files < <(walk . ! -type d -printf '%h\0')
    for crowd_i in "${!crowd_files[@]}"; do
      crowd_dir=${crowd_files[crowd_i]} crowd_run=$((crowd_run + 1))
      [[ $crowd_dir != "${crowd_files[crowd_i + 1]:-}" ]] || continue
      crowd_dir=${crowd_dir#.} crowd_dir=${crowd_dir#/}
      while [[ -n $crowd_dir ]]; do
        if [[ $crowd_dir == */* ]]; then crowd_up=${crowd_dir%/*}; else crowd_up=''; fi
        if [[ -z ${crowd_count[$crowd_dir]:-} ]]; then
          crowd_subs_of[${crowd_up:-.}]+=" ${#crowd_names[@]}"
          crowd_names+=("$crowd_dir")
        fi
        crowd_count[$crowd_dir]=$((${crowd_count[$crowd_dir]:-0} + crowd_run))
        crowd_dir=$crowd_up
      done
      crowd_run=0
    done
    # crowd_cut <dir>: leave <dir> out, taking what it still holds off its count and each
    # enclosing directory's.
    local -a crowded_dirs=()
    crowd_cut() {
      local cut_dir=$1 cut_files=${crowd_count[$1]}
      while :; do
        crowd_count[$cut_dir]=$((${crowd_count[$cut_dir]} - cut_files))
        [[ $cut_dir == */* ]] || break
        cut_dir=${cut_dir%/*}
      done
      crowded_dirs+=("$1")
    }
    # crowded <dir>: when <dir> holds over 200 files, leave out its crowded subdirectories by this
    # same rule, then its largest other subdirectories, the largest first (the first by name of
    # those as large) and work/probes last, until the rest holds at most 200; when that takes
    # more than ten of them, or they are not enough, leave out <dir> itself in their place. At
    # work/, while work/probes holds files, there is no bound of ten, so its siblings go one by
    # one, as many as it takes, and work/probes goes after every one of them, only when work/'s
    # own files leave no room for it.
    crowded() {
      local crowd_at=$1 crowd_sub crowd_subs=() crowd_most crowd_left crowd_picked=() crowd_cap=10
      ((${crowd_count[$crowd_at]:-0} > 200)) || return 0
      for crowd_i in ${crowd_subs_of[$crowd_at]:-}; do crowd_subs+=("${crowd_names[crowd_i]}"); done
      ((${#crowd_subs[@]} == 0)) || mapfile -d '' -t crowd_subs < <(printf '%s\0' "${crowd_subs[@]}" | sort -z)
      for crowd_sub in "${crowd_subs[@]}"; do crowded "$crowd_sub"; done
      [[ $crowd_at != work ]] || ((${crowd_count[work/probes]:-0} == 0)) || crowd_cap=${#crowd_subs[@]}
      # The subdirectories still holding files, in the order they are taken, sorted once.
      ((${#crowd_subs[@]} == 0)) || mapfile -d '' -t crowd_subs < <(
        for crowd_sub in "${crowd_subs[@]}"; do
          crowd_most=${crowd_count[$crowd_sub]}
          ((crowd_most > 0)) || continue
          [[ $crowd_sub != work/probes ]] || crowd_most=-1
          printf '%s\t%s\0' "$crowd_most" "$crowd_sub"
        done | sort -z -t $'\t' -k1,1nr -k2 | cut -z -f 2-
      )
      crowd_left=${crowd_count[$crowd_at]}
      for crowd_sub in "${crowd_subs[@]}"; do
        ((crowd_left > 200 && ${#crowd_picked[@]} <= crowd_cap)) || break
        crowd_picked+=("$crowd_sub")
        crowd_left=$((crowd_left - ${crowd_count[$crowd_sub]}))
      done
      if ((crowd_left > 200 || ${#crowd_picked[@]} > crowd_cap)); then
        crowd_cut "$crowd_at"
      else
        for crowd_sub in "${crowd_picked[@]}"; do crowd_cut "$crowd_sub"; done
      fi
    }
    while IFS= read -r -d '' crowd_dir; do crowded "$crowd_dir"; done < <(
      for crowd_i in ${crowd_subs_of[.]:-}; do printf '%s\0' "${crowd_names[crowd_i]}"; done | sort -z
    )
    # Each directory left out is named once, never inside another one left out, and no later rule
    # looks inside it.
    local -A crowd_out=()
    local crowd_named=()
    for crowd_dir in "${crowded_dirs[@]}"; do crowd_out[$crowd_dir]=1; done
    for crowd_dir in "${crowded_dirs[@]}"; do
      dir=$crowd_dir
      while [[ $dir == */* ]]; do
        dir=${dir%/*}
        [[ -z ${crowd_out[$dir]:-} ]] || continue 2
      done
      crowd_named+=("$crowd_dir")
      skip_path "$crowd_dir"
    done
    ((${#crowd_named[@]} == 0)) || printf 'over 200 files\t%s\0' "${crowd_named[@]}" | sort -z
    [[ $seen != *l* ]] || walk . -type l -printf 'link\t%P\0' | sort -z
    [[ $seen != *v* ]] || walk . "${is_video[@]}" -printf 'video\t%P\0' | sort -z
    # file_rule <reason> <directory rule> <file rule>: name, as <reason>, each outermost directory
    # the first rule matches and each other file the second does.
    file_rule() {
      local -n file_dir_test=$2 file_test=$3
      set_pruned "$2"
      find . -mindepth 1 \( "${pruned[@]}" \) -prune -o \( "${file_dir_test[@]}" \) -printf "$1\t%P\0" -prune -o \
        \( "${file_test[@]}" \) -printf "$1\t%P\0" | sort -z
    }
    [[ $seen != *p* ]] || file_rule 'Playwright output' is_playwright is_trace
    [[ $seen != *b* ]] || file_rule 'build output' is_build_output is_bundle
    # archive_files: the files whose bytes and names are looked at below, listed once: each that no
    # rule above names and that is no image by its extension. A list that grows with the directory
    # is read by mapfile, since read takes a pipe a byte at a time.
    local -a archive_files=() archive_found=()
    mapfile -d '' -t archive_files < <(walk . -type f ! \( "${is_image[@]}" \) ! \( "${is_named[@]}" \) -printf '%P\0')
    # An image by its extension, or by its first bytes, which image_magic reads only in the files
    # that could start with an image's signature: those grep takes for binary (a NUL byte, as tiff's
    # and ico's signatures hold) or empty, and the text files a line of which starts as png's,
    # jpeg's, gif's (GIF8, whatever byte follows), webp's (RIFF) or bmp's (BM) signature does, or
    # that hold heif's ftyp, so other text is not read a third time for them. A file grep cannot
    # read is left to the mirror, which names it (grep -s).
    local -A image=() candidate=() archive_over=() secret=()
    local path type owner small=() signature=$'^(\x89PNG|\xff\xd8\xff|GIF8|RIFF|BM)|ftyp'
    [[ $seen != *i* ]] || mapfile -d '' -t archive_found < <(walk . -type f "${is_image[@]}" -printf '%P\0')
    for path in "${archive_found[@]}"; do image[$path]=1; done
    archive_found=()
    ((${#archive_files[@]} == 0)) || mapfile -d '' -t archive_found < <(
      printf '%s\0' "${archive_files[@]}" |
        xargs -0r sh -c 'grep -sILZ -e "" -- "$@"; grep -slZE -e "$0" -- "$@"' "$signature" || true
    )
    for path in "${archive_found[@]}"; do candidate[$path]=1; done
    # One subshell reads them all, and prints each path and then its type, empty for none.
    ((${#candidate[@]} == 0)) || while IFS= read -r -d '' path && IFS= read -r -d '' type; do
      [[ -z $type ]] || image[$path]=1
    done < <(
      for path in "${!candidate[@]}"; do
        printf '%s\0' "$path"
        image_magic <"$path" || true
        printf '\0'
      done
    )
    ((${#image[@]} == 0)) || printf 'image\t%s\0' "${!image[@]}" | sort -z
    archive_found=()
    [[ $seen != *s* ]] || mapfile -d '' -t archive_found < <(walk . -type f ! \( "${is_image[@]}" \) ! \( "${is_named[@]}" \) -size +1048576c -printf '%P\0' | sort -z)
    for path in "${archive_found[@]}"; do
      archive_over[$path]=1
      [[ -n ${image[$path]:-} ]] || printf 'over 1 MiB\t%s\0' "$path"
    done
    for path in "${archive_files[@]}"; do
      [[ -n ${image[$path]:-} || -n ${archive_over[$path]:-} ]] || small+=("$path")
    done
    ((${#small[@]} == 0)) || while IFS= read -r path; do
      secret[$path]=1
      printf 'may hold a secret\t%s\0' "$path"
    done < <(printf '%s\0' "${small[@]}" | secret_paths | sort)
    # A file with an address refused_emails records counts, the owner being the team home's git
    # user.email, as the hook's is. Only the files that hold an @, a domain and two letters of its
    # ending, as every address does, are read again, by text_emails, whose "#<n>" line starts the
    # n-th one's addresses. One grep finds them, in the C locale and without -o, where a long line
    # costs no more than its length. An address is judged once, wherever it stands.
    owner=$(git -C "$TEAM_HOME" config user.email 2>/dev/null) || owner=''
    local addr
    local -a at=()
    local -A archive_kinds=() archive_refused=()
    ((${#small[@]} == 0)) || mapfile -d '' -t at < <(
      printf '%s\0' "${small[@]}" | LC_ALL=C xargs -0r grep -saElZ -e '@[A-Za-z0-9.-]+\.[A-Za-z]{2}' -- || true
    )
    archive_found=()
    ((${#at[@]} == 0)) || mapfile -t archive_found < <(text_emails "${at[@]}")
    for addr in "${archive_found[@]}"; do
      if [[ $addr == '#'* ]]; then
        path=${at[${addr#?} - 1]}
      elif [[ -z ${secret[$path]:-} && -z ${archive_refused[$path]:-} ]]; then
        [[ -n ${archive_kinds[$addr]:-} ]] || archive_kinds[$addr]=$(email_kind "$addr" "${owner,,}")
        [[ ${archive_kinds[$addr]} != provider ]] || archive_refused[$path]=1
      fi
    done
    ((${#archive_refused[@]} == 0)) || printf 'email at a public provider\t%s\0' "${!archive_refused[@]}" | sort -z
  )
}

# The rsync rule, NUL-terminated (for --from0), that matches the relative <path> alone, anchored
# at the transfer's root: rsync reads backslash escapes only in a rule with a wildcard, so in one
# with a wildcard every wildcard and backslash is escaped: rsync_rule <path>
rsync_rule() {
  local path=$1
  if [[ $path == *[*?[]* ]]; then
    path=${path//\\/"\\\\"} path=${path//\*/"\\*"} path=${path//\?/"\\?"} path=${path//\[/"\\["}
  fi
  printf '/%s\0' "$path"
}

# Mirror the task directory <dir> of a worktree of <project> into <archive> under the team home
# (tasks/T<n>/scratch or tasks/T<n>/scratch-<project>), so the archive is the task directory as
# it is now, less what archive_left_out names, and removed from an archive made before it was
# left out. Its notes go to stdout, one line each and with no script prefix, for the caller to
# label: "left out of <archive>: <path> (<why>)" for each path left out, and "<dir> is missing,
# so nothing was archived from <project>" (or "is empty"). Returns 0 when it archived, 1 when
# there was nothing to archive, and 2 when the mirror failed, with one line on stderr, "cannot
# mirror <dir> into <archive>: <rsync's first error line>"; it never exits the caller. Given a
# file, it writes there what its own shell's times say once the list of what is left out is made,
# for a caller that runs it in a $(...) and splits its CPU time (times_ms), and then runs
# <listed>, when named, in that shell, so the caller learns that the copy begins:
# archive_task_dir <dir> <project> <archive> [<times file> [<listed>]]
archive_task_dir() {
  local dir=$1 why path archive_rules=() reason rc=0
  if [[ ! -d $dir ]]; then
    echo "$dir is missing, so nothing was archived from $2"
    return 1
  elif [[ -z $(find "$dir" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    echo "$dir is empty, so nothing was archived from $2"
    return 1
  fi
  while IFS=$'\t' read -r -d '' why path; do
    echo "left out of $3: $path ($why)"
    archive_rules+=("$path")
  done < <(archive_left_out "$dir")
  if [[ -n ${4:-} ]]; then
    # Bash counts a process's time once it has waited for it.
    wait "$!" || true
    times >"$4"
    [[ -z ${5:-} ]] || "$5"
  fi
  # rsync reads the rules on its stdin. It may fail before it has read them all, so what writes
  # them says nothing: reason holds only what mkdir and rsync say on stderr.
  {
    reason=$({
      mkdir -p "$TEAM_HOME/$3" &&
        rsync -a --delete --delete-excluded --from0 --exclude-from=- -- "$dir/" "$TEAM_HOME/$3/" \
          < <(for path in "${archive_rules[@]}"; do rsync_rule "$path"; done 2>/dev/null)
    } 2>&1 >&3) || rc=$?
  } 3>&1
  ((rc)) || return 0
  while [[ $reason == $'\n'* ]]; do reason=${reason#$'\n'}; done
  reason=${reason%%$'\n'*}
  echo "cannot mirror $dir into $3: ${reason:-no reason given}" >&2
  return 2
}

# Set TIMES_MS to the CPU time that <file>, the output of Bash's times, holds, in milliseconds: the
# shell's own and that of each process it has waited for, user and system. It starts no process:
# times_ms <file>
times_ms() {
  local times_line
  TIMES_MS=0
  while IFS= read -r times_line; do
    # Two times a line, as 0m1.234s, with the locale's decimal point.
    while [[ $times_line =~ ^\ *([0-9]+)m([0-9]+)[^0-9]+([0-9]{3})s ]]; do
      TIMES_MS=$((TIMES_MS + BASH_REMATCH[1] * 60000 + 10#${BASH_REMATCH[2]} * 1000 + 10#${BASH_REMATCH[3]}))
      times_line=${times_line#*s}
    done
  done <"$1"
}

# Print this machine's team name, the first line of ~/.config/agent-team/machine (lower-case
# kebab case, like home-pc or laptop), or fail saying how to write one.
machine_name() {
  local file=$HOME/.config/agent-team/machine name='' fix='write one with: echo <name> > ~/.config/agent-team/machine'
  if [[ ! -f $file ]]; then
    echo "${0##*/}: this machine has no team name; $fix" >&2
    return 1
  fi
  IFS= read -r name <"$file" || true
  if [[ ! $name =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
    echo "${0##*/}: ~/.config/agent-team/machine names '$name', not a lower-case kebab-case name like home-pc; $fix" >&2
    return 1
  fi
  printf '%s\n' "$name"
}

# A value of the os-release file, unquoted, into OS_RELEASE_VALUE: os_release_value <key>. It is
# empty and 1 is returned for a key the file does not name, 2 for a file that cannot be read.
# TEAM_OS_RELEASE names the file to read instead of /etc/os-release (the tests' seam).
# Every script's start on Linux runs it (os_name), so it starts no process and no subshell.
os_release_value() {
  local file=${TEAM_OS_RELEASE:-/etc/os-release} line
  OS_RELEASE_VALUE=''
  [[ -f $file && -r $file ]] || return 2
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == "$1="* ]] || continue
    OS_RELEASE_VALUE=${line#"$1="}
    if [[ $OS_RELEASE_VALUE =~ ^\"(.*)\"$ ]]; then OS_RELEASE_VALUE=${BASH_REMATCH[1]}; fi
    if [[ $OS_RELEASE_VALUE =~ ^\'(.*)\'$ ]]; then OS_RELEASE_VALUE=${BASH_REMATCH[1]}; fi
    return 0
  done <"$file"
  return 1
}

# Print a value of the os-release file, or nothing for a key it does not name: os_release <key>. A
# file that cannot be read fails with 2.
os_release() {
  local rc=0
  os_release_value "$1" || rc=$?
  case $rc in
    0) printf '%s\n' "$OS_RELEASE_VALUE" ;;
    1) ;;
    *) return "$rc" ;;
  esac
}

# This machine's OS as the team names it, into OS_NAME: arch (Arch Linux, or a derivative whose
# ID_LIKE names arch, like EndeavourOS) or macos; empty, and it fails, on any other.
os_name() {
  OS_NAME=''
  case ${TEAM_KERNEL:-$(uname -s)} in
    Darwin) OS_NAME=macos ;;
    Linux)
      if os_release_value ID && [[ $OS_RELEASE_VALUE == arch ]]; then
        OS_NAME=arch
      elif os_release_value ID_LIKE && [[ " $OS_RELEASE_VALUE " == *" arch "* ]]; then
        OS_NAME=arch
      fi
      ;;
  esac
  [[ -n $OS_NAME ]]
}

# Print it.
team_os() {
  os_name && echo "$OS_NAME"
}

# Whether this host has no graphical login: Linux whose systemd default target is
# multi-user.target, or graphical.target with no display-manager.service. Anything else, a
# systemctl that fails, says nothing or takes over 10 s included, is a desktop. It asks systemd
# once per process.
team_headless=
host_headless() {
  local target state
  if [[ -z $team_headless ]]; then
    team_headless=no
    if [[ ${TEAM_KERNEL:-$(uname -s)} == Linux ]] &&
      target=$(bounded 10 systemctl get-default 2>/dev/null </dev/null); then
      case $target in
        multi-user.target) team_headless=yes ;;
        graphical.target)
          state=$(bounded 10 systemctl show -p LoadState --value display-manager.service 2>/dev/null </dev/null) &&
            [[ $state == not-found ]] && team_headless=yes
          ;;
      esac
    fi
  fi
  [[ $team_headless == yes ]]
}

# This boot's start in epoch seconds: on Linux btime in /proc/stat, on macOS the sec of sysctl -n
# kern.boottime ("{ sec = 1766000000, usec = 0 } ..."). A session launched here before it cannot be
# running from that launch, whatever ended it. A start it cannot read as a whole number prints
# nothing and returns 1. Test seams: TEAM_BOOT_TIME, the start itself, and TEAM_PROC, the /proc to
# read.
boot_time() {
  local boot=${TEAM_BOOT_TIME:-}
  if [[ -z $boot ]]; then
    case ${TEAM_KERNEL:-$(uname -s)} in
      Linux) boot=$(awk '$1 == "btime" { print $2; exit }' "${TEAM_PROC:-/proc}/stat" 2>/dev/null) || boot='' ;;
      Darwin)
        boot=$(sysctl -n kern.boottime 2>/dev/null) || boot=''
        [[ $boot =~ ^\{\ sec\ =\ ([0-9]+), ]] && boot=${BASH_REMATCH[1]} || boot=''
        ;;
    esac
  fi
  [[ $boot =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$boot"
}

# running_pids <a session list, claude agents --json's>: a JSON array of the pids in it that name
# a running process this user may signal, as a session's own is.
running_pids() {
  local pid
  jq -r '.[] | objects | .pid | numbers | select(. > 0)' <<<"$1" |
    while read -r pid; do ! kill -0 "$pid" 2>/dev/null || echo "$pid"; done | jq -cs .
}

# op_approver_refusal - for a script about to start a production session: where its toolkits read
# 1Password through team-op-approve (a headless host, or one with its place: bin/lib/op-ask) and
# nothing answers there, print why and what Daniel runs, and return 0; else return 1.
op_approver_refusal() {
  local ask=$TEAM_CODE/bin/lib/op-ask why
  host_headless || "$ask" --place || return 1
  ! why=$("$ask" --listening 2>&1) || return 1
  printf '%s\n' "${why#op-ask: }"
}

# Claude Code's cache directory, where it keeps each project's MCP logs: env-paths' cache of
# claude-cli-nodejs, ~/Library/Caches/ on macOS, $XDG_CACHE_HOME or ~/.cache/ elsewhere.
claude_cache_dir() {
  if [[ ${TEAM_KERNEL:-$(uname -s)} == Darwin ]]; then
    echo "$HOME/Library/Caches/claude-cli-nodejs"
  else
    echo "${XDG_CACHE_HOME:-$HOME/.cache}/claude-cli-nodejs"
  fi
}

# The directories the tools of bin/lib/tools.lock are installed into on this OS, in the lock's
# order, whether or not they exist, into the array TOOL_DIRS. They are bin/lib/tool-dirs' lines for
# it, "<os> <directory>" each, which bin/lib/tools.jq writes from the lock and tests/repo.bats holds
# to it: ~ is HOME, @NVM_DIR@ is NVM_DIR, else ~/.nvm, and @HOMEBREW_PREFIX@ the prefix
# bin/lib/platform.sh found, a directory under it left out when there is none. None without jq (a
# fresh machine's preflight), on an OS the team does not run on, or, saying so on stderr, when that
# file cannot be read. Test seam: TEAM_SYSTEM_ROOT stands for / in a system directory (treehouse's
# /usr/local/bin on Arch), so the test sandbox, which sets it, never puts the machine's own system
# tools (its 1Password CLI) back on a PATH a test trimmed.
# Every script's start runs it, so it starts no process and no subshell.
tool_dir_list() {
  local file=$TEAM_LIB/tool-dirs os dir
  TOOL_DIRS=()
  command -v jq >/dev/null && os_name || return 0
  if [[ ! -f $file || ! -r $file ]]; then
    echo "${0##*/}: cannot read $file, so no tool directory is put on PATH" >&2
    return 0
  fi
  while read -r os dir; do
    [[ $os == "$OS_NAME" ]] || continue
    case $dir in
      '~'/*) dir=$HOME${dir#'~'} ;;
      @NVM_DIR@/*) dir=${NVM_DIR:-$HOME/.nvm}${dir#@NVM_DIR@} ;;
      @HOMEBREW_PREFIX@/*)
        [[ -n $TEAM_BREW_PREFIX ]] || continue
        dir=$TEAM_BREW_PREFIX${dir#@HOMEBREW_PREFIX@}
        ;;
      /*) dir=${TEAM_SYSTEM_ROOT:-}$dir ;;
    esac
    TOOL_DIRS+=("$dir")
  done <"$file"
}

# Print them, one per line.
tool_dirs() {
  tool_dir_list
  ((${#TOOL_DIRS[@]} == 0)) || printf '%s\n' "${TOOL_DIRS[@]}"
}

# Put the tool directories that exist on PATH, exported, so every script, the sessions it starts
# and the tools they run find the pinned tools whatever shell called them: those under HOME or
# Homebrew's prefix first, right after Homebrew's GNU tools, once; a system directory (treehouse's
# /usr/local/bin on Arch) keeps its place, or comes last when PATH lacks it; TEAM_PATH_FIRST, when
# set, goes before all of them (bin/lib/platform.sh). The library runs it once; team-bootstrap
# again after each install.
team_tool_path() {
  local dir front='' back=''
  team_path_without_first
  tool_dir_list
  for dir in "${TOOL_DIRS[@]}"; do
    [[ -d $dir ]] || continue
    if [[ $dir == "$HOME"/* || (-n $TEAM_BREW_PREFIX && $dir == "$TEAM_BREW_PREFIX"/*) ]]; then
      front+=$dir:
    elif [[ :$PATH: != *:"$dir":* ]]; then
      back+=:$dir
    fi
  done
  front=$TEAM_PLATFORM_FRONT$front
  [[ $PATH == "$front"* ]] || PATH=$front${PATH#"$TEAM_PLATFORM_FRONT"}
  PATH+=$back
  [[ -z ${TEAM_PATH_FIRST:-} ]] || PATH=$TEAM_PATH_FIRST:$PATH
  export PATH
}

# Print why this machine is fenced, "fenced since <time> (holder seen <name>, epoch <n>)", from
# ~/.local/state/agent-team/fenced, which teamd writes when it finds the lease lost; fails
# when this machine is not fenced. A fence file without a since dates from its modification time.
fence_reason() {
  local file=$HOME/.local/state/agent-team/fenced since
  [[ -e $file ]] || return 1
  since=$(jq -er '.since | strings' "$file" 2>/dev/null) || since=$(date -u -r "$file" +%FT%TZ)
  jq -r --arg since "$since" '"fenced since \($since)"
    + if (.holder | type) == "string" then " (holder seen \(.holder), epoch \(.epoch // "?"))" else "" end' \
    "$file" 2>/dev/null || echo "fenced since $since"
}

# Print since when the team holds offline, a UTC time, or fail when it does not: the one reader of
# team-timers' flag, ~/.local/state/agent-team/offline ({"since": "<UTC time>", ...}, dated from
# its modification time without one), for offline_hold, ledger_push and team-timers:
# offline_since
offline_since() {
  local file=$HOME/.local/state/agent-team/offline
  [[ -e $file ]] || return 1
  jq -er '.since | strings' "$file" 2>/dev/null || date -u -r "$file" +%FT%TZ
}

# Print the hold while the team holds offline (offline_since): "GitHub is unreachable (since
# 13:05); the team is holding: commit locally, write handoff.md, report paused offline (a topic
# sends T<n> PAUSED offline), and wait.", or with assistant its own tail, "...: keep talking with
# Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held.";
# fail when it does not hold.
# team-thread wait, team-ci-wait and the assistant's digest give it, and team guard fence (its
# words in crates/team-model) blocks with the same: offline_hold [assistant]
offline_hold() {
  local since what="commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  since=$(offline_since) || return 1
  [[ ${1:-} != assistant ]] ||
    what="keep talking with Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held."
  echo "GitHub is unreachable (since $(daniel_clock "$since")); the team is holding: $what"
}

# Print why this machine must not <does> ("posts nothing to Discord; ..."), or fail when it may:
# "<machine> is fenced since ...: a fenced machine <does>" (fence_reason), else "<machine> no
# longer holds the lease: origin names <holder> (<state>, epoch <n>): a machine that lost the
# lease <does>", when the lease on origin is not this machine's last write (its lease.json, which
# team lease writes) and names another holder or a higher epoch, so an old coordinator or worker
# acts on nothing the holder owns, even before its heartbeat fences it. Origin is asked at most once
# a minute (team lease status, whose teamd caches it in ~/.local/state/agent-team/probe.json:
# {"checked_at": "<UTC time>", "reachable": true, "tip": "<commit>", "lease": {...},
# "unchanged_seconds": <how long this machine has seen that tip>}); a machine with no name or no
# origin, no reading from team lease status, an unreachable origin, a lease commit whose lease.json
# teamd could not read, a lease it cannot judge, or a lease record it cannot read while origin names
# this machine, passes the lease part, since the heartbeat owns offline;
# in a session, team guard fence refuses the call then, a guard that cannot decide. A reachable
# origin with no lease branch reads as released, which is no cause. The scripts that act for the
# holder call it: lease_refusal <does>
lease_refusal() {
  local machine named=1 why
  machine=$(machine_name 2>/dev/null) || machine="this machine" named=0
  if why=$(fence_reason); then
    printf '%s\n' "$machine is $why: a fenced machine $1"
  elif ((named)) && lease_lost "$machine"; then
    printf '%s\n' "$LEASE_LOST: a machine that lost the lease $1"
  else
    return 1
  fi
}

# Print why this session may not <does>, which is the coordinator's, or fail when it may: a worker
# session (its settings' AGENT_TEAM_ROLE names a role other than the coordinator, "an assistant
# session" for the assistant's; Daniel's own shell and the heartbeat set none) may not, except a
# planner or a topic session on its own task (its settings' AGENT_TEAM_TASK) when the caller passes
# --interview, for the interview thread's post, wait and history, and the assistant when the caller
# passes --read, for a read-only form of a coordinator's script (team-log --check and
# --check-lifecycle), which reads what the coordinator reads and writes nothing; a call passes one
# or the other. Worker settings deny most of the same commands by their bare name, and command-guard
# refuses team ask, team answer, team inbox --post and --adopt, team-thread T<n>, team-thread
# archive and team-run-approved by any path where a command starts; this holds where both miss a
# spelling:
# worker_refusal <task or ""> <does> [--interview | --read]
worker_refusal() {
  local role=${AGENT_TEAM_ROLE:-} own=${AGENT_TEAM_TASK:-}
  [[ -n $role && $role != coordinator ]] || return 1
  [[ ${3:-} != --read || $role != assistant ]] || return 1
  if [[ ${3:-} == --interview && $role == @(planner|topic) ]]; then
    [[ -z $1 || $1 != "$own" ]] || return 1
    echo "a $role session of ${own:-no task} $2 for $1: a $role talks with Daniel only in its own task's interview thread"
  else
    local article=a
    [[ $role != assistant ]] || article=an
    echo "$article $role session $2: that is the coordinator's; send it your message"
  fi
}

# Print why the assistant's session may not <does>, one of the coordinator's acts, or fail when it
# may: only the assistant (AGENT_TEAM_ROLE assistant) is refused, since workers run some of the
# acts (a reviewer's team-review-comment, a builder's team-stack up) and Daniel's own shell and the
# heartbeat set no role. command-guard's assistant-acts row refuses the same by every spelling its
# walk reads; this holds where the walk cannot read a call (an interpreter's program, tmux,
# systemd-run). The library answers --help and -h before a script calls it, and a script calls it
# only for its acting subcommands, so it passes the row's read forms: assistant_refusal <does>
assistant_refusal() {
  [[ ${AGENT_TEAM_ROLE:-} == assistant ]] || return 1
  echo "an assistant session $1: that is the coordinator's; send it your message"
}

# Print why this session may not read the Agent Chrome for <task>, or fail when it may: only a
# worker session is held, and the one worker that may is a planner of <task> (its settings'
# AGENT_TEAM_TASK) while that task's walk is on in its interview thread, by Daniel's decision (D1 of
# T216's report, 2026-11-04): that planner captures the page Daniel drives, read-only. A ledger that
# cannot be read refuses. team-ui --capture and the frontend toolkit's ui-capture both ask it:
# capture_refusal <task>
capture_refusal() {
  local task=$1 role=${AGENT_TEAM_ROLE:-} own=${AGENT_TEAM_TASK:-}
  [[ -n $role && $role != coordinator ]] || return 1
  if [[ $role != planner ]]; then
    worker_refusal "$task" "takes no capture of the Agent Chrome"
  elif [[ $task != "$own" ]]; then
    echo "a planner session of ${own:-no task} takes no capture of the Agent Chrome for $task: a planner captures only during its own task's interview walk"
  elif [[ $(task_event_array "$task" | ledger_jq 'qc_walk.thread // empty' -r) != interview ]]; then
    echo "$task has no interview walk on: a planner captures only during its own task's interview walk, which Daniel starts through the coordinator"
  else
    return 1
  fi
}

# Set TASK_OWN_DIRS to the real path of each open worktree's task directory of <task>
# (<worktree>/<task_dir>), what a worker's files must lie under; it holds none for a task with no
# open worktree: task_own_dirs <task>
task_own_dirs() {
  local worktree project dir
  TASK_OWN_DIRS=()
  while IFS=$'\t' read -r worktree project; do
    dir=$(team_project "$project" task_dir) || die "cannot read $project's task directory from the registry"
    TASK_OWN_DIRS+=("$(realpath -m -- "$worktree/$dir")")
  done < <(task_worktrees "$1" | jq -r '[.worktree, .project] | @tsv')
}

# Whether the real path <path> lies under one of <dirs>: path_under <path> <dirs>...
path_under() {
  local path=$1 dir
  for dir in "${@:2}"; do
    [[ $path != "$dir"/* ]] || return 0
  done
  return 1
}

# Print why a worker session of <role> may not load toolkit <name>, or fail when it may: the
# coordinator toolkit is claude-coordinator's alone and the frontend toolkit Daniel's own sessions'
# (it attaches to their one Agent Chrome window, and a walk's planner reads it only through
# capture_refusal's gate), so no worker loads either; a production toolkit (prod-*, and
# vercel-read) is the ops role's alone. The one list of them, which team-worker and
# team-load-check read; an empty <role> judges only the toolkits no worker loads:
# toolkit_refusal <name> <role or "">
toolkit_refusal() {
  case $1 in
    coordinator) echo "toolkit 'coordinator' is the coordinator's own (claude-coordinator loads it)" ;;
    frontend) echo "toolkit 'frontend' is Daniel's own (claude --plugin-dir in their session): it attaches to their one Agent Chrome window, never a worker's; by Daniel's decision (D1 of T216's report, 2026-11-04), a walk's planner only reads that window, by team-ui --capture" ;;
    prod-* | vercel-read) [[ -n $2 && $2 != ops ]] || return 1; echo "toolkit '$1' is for the ops role only" ;;
    *) return 1 ;;
  esac
}

# Set LEASE_LOST to why <machine> no longer holds the lease on origin, or fail when it does or
# cannot tell (lease_refusal's lease part): it cannot when there is no origin remote, no reading of
# origin from team lease status (lease_origin_tip), origin unreachable now or at the probe of the
# last minute, a lease commit whose lease.json teamd could not read, a lease it cannot judge, or,
# when origin's lease names this machine, a lease record of this machine's that exists but cannot
# be read as an object. Origin's tip equal to this machine's recorded commit (held), a reachable
# origin with no lease branch (released, at epoch 0) and no lease record at all (the holder origin
# names decides) are readings too: lease_lost <machine>
lease_lost() {
  local state=$HOME/.local/state/agent-team tip record
  LEASE_LOST=''
  git -C "$TEAM_HOME" remote get-url origin >/dev/null 2>&1 || return 1
  lease_origin_tip "$state/probe.json" || return 1
  tip=$LEASE_TIP
  [[ -n $tip ]] || return 1
  # No record is a reading (the holder origin names decides); one that cannot be read as an object
  # leaves only another holder to judge.
  record='{}'
  if [[ -e $state/lease.json ]] && ! record=$(jq -ce 'select(type == "object")' "$state/lease.json" 2>/dev/null); then
    record='{}'
  fi
  [[ $tip != "$(jq -r '.commit // empty' <<<"$record")" ]] || return 1
  [[ -n $LEASE_ORIGIN ]] || return 1
  # jq -e exits 4 when it prints nothing, the lease still held; any other failure is no reading.
  LEASE_LOST=$(jq -er --arg machine "$1" --argjson record "$record" '
    select(.holder != $machine or ($record.holder == $machine and .epoch > $record.epoch))
    | "\($machine) no longer holds the lease: origin names \(.holder) (\(.state), epoch \(.epoch))"' \
    <<<"$LEASE_ORIGIN" 2>/dev/null)
}

# Set LEASE_TIP to the tip of origin's lease branch (empty when there is none) and LEASE_ORIGIN to
# the lease it holds (one line of JSON, empty when teamd could not read it), from the probe file
# <probe> (teamd's, {"checked_at", "reachable", "tip", "lease"}) when it is of this minute: at
# most a minute old, and stamped no more than a minute ahead of this machine's clock, as teamd
# judges it; else after asking origin by team lease status, which writes it. Fails when origin was
# unreachable, or when team lease status left no probe of this minute (no current team binary, no
# teamd serving the home): lease_origin_tip <probe>
lease_origin_tip() {
  local cli current='now - (.checked_at | fromdateiso8601) | . < 60 and . >= -60'
  LEASE_TIP='' LEASE_ORIGIN=''
  if ! jq -e "$current" "$1" >/dev/null 2>&1; then
    cli=$(team_cli_path 1 2>/dev/null) || return 1
    TEAM_HOME=$TEAM_HOME bounded "${NET_TIMEOUT:-60}" "$cli" lease status --json >/dev/null 2>&1 </dev/null || true
    jq -e "$current" "$1" >/dev/null 2>&1 || return 1
  fi
  LEASE_TIP=$(jq -er 'select(.reachable == true) | .tip // ""' "$1") || return 1
  LEASE_ORIGIN=$(jq -c '.lease | objects' "$1" 2>/dev/null) || LEASE_ORIGIN=''
}

# Why team lease <verb> answered 75, from its <stderr>: the first line, without its program's
# name, or a sentence naming the verb when it said nothing. The command answers 75 both with
# GitHub unreachable and with no teamd serving, so a caller prints this and names neither.
lease_reason() { # <verb> <stderr>
  local line
  line=$(grep -m1 . <<<"$2" | sed -E 's/^team(-[a-z-]+)?: //') || true
  printf '%s\n' "${line:-team lease $1 exited 75 and said nothing}"
}

# Refuse to start <what> ("a coordinator", "a worker") unless this machine holds the lease,
# confirmed against origin by team lease check: the team runs on the lease holder alone, and
# never starts while the lease is unconfirmed. An exit 75 refuses in the check's own words; on
# any other exit its stderr is printed as it is.
lease_gate() {
  local cli=$TEAM_LIB/../team rc=0 holder err
  err=$(TEAM_HOME=$TEAM_HOME "$cli" lease check 2>&1 >/dev/null) || rc=$?
  ((rc != 75)) || die "$(lease_reason check "$err"); $1 never starts while the lease is unconfirmed"
  [[ -z $err ]] || printf '%s\n' "$err" >&2
  ((rc != 0)) || return 0
  holder=$(TEAM_HOME=$TEAM_HOME "$cli" lease status --json 2>/dev/null |
    jq -r 'select(.confirmed and .state == "held" and (.mine | not)) | .holder') || holder=''
  [[ -z $holder ]] || die "$holder holds the lease: run team-resume --wait here, then hand off there once it says this machine is ready"
  die "$1 starts only on the machine that holds the lease"
}

# Whether <path> is what realpath -m makes of it, seen by Bash alone: absolute, with no empty, . or
# .. part, no part of it a link and no line break in it: plain_path <path>
plain_path() {
  local plain_at='' plain_rest=${1#/}/
  [[ $1 == /?* && $1 != *$'\n'* && $1/ != *//* && $1/ != */./* && $1/ != */../* ]] || return 1
  while [[ -n $plain_rest ]]; do
    plain_at+=/${plain_rest%%/*} plain_rest=${plain_rest#*/}
    [[ ! -L $plain_at ]] || return 1
  done
}

# The linked worktree at or containing <path>, taken from its repository's record alone, never from
# the worktree's own .git file: each <common>/worktrees/<id>/gitdir file of a trusted common git
# directory names its worktree's <root>/.git, absolute or relative to <common>/worktrees/<id>, and
# the deepest <root> that is <path> or holds it (both through realpath -m) wins. The trusted common
# git directories are <project>'s primary checkout's or, with no <project>, each registered
# project's and the code checkout's (TEAM_CODE), each from git run in that checkout.
# Sets WORKTREE_ROOT (<root>) and WORKTREE_GIT_DIR (<common>/worktrees/<id>), both resolved; fails,
# printing nothing, with WORKTREE_GIT_WHY set, "<path> is no linked worktree of <project>'s
# repository", or "... of a registered project's repository or of the code checkout's" with no
# <project>, which is a refusal's alone: after an answer it is not to be read.
# The first call reads every record, and keeps, for <project> or for none, each one whose <root>
# and git directory it gives as plain_path has them. A later call for such a <root> itself reads
# that one record again and answers from it while its line is the same; it starts no process when
# <path> is plain too. Any other call, for a folder inside a worktree, for a record not kept or
# after a kept one changed, reads them all again. So an answer is the records' of that moment, but
# for two things the next process sees: a repository new to the list of common git directories,
# read once, and a second record that comes to name a kept <root> while the first stands unchanged.
# A script calls it once in its top-level shell before its git in the worktree, so the calls in its
# command substitutions find the records kept:
# worktree_git_dir <path> [<project>]
# shellcheck disable=SC2034 # WORKTREE_ROOT, WORKTREE_GIT_DIR and WORKTREE_GIT_WHY are the caller's
# to read
# WORKTREE_GIT_KEPT[<project>, a line break, <root>]: the git directory, a line break and the line
# its gitdir file held; empty for a record that cannot be kept.
declare -gA WORKTREE_GIT_KEPT=() WORKTREE_GIT_COMMONS=()
worktree_git_dir() {
  local path=$1 project=${2:-} want kept name checkout common record line root best=0 i
  local wt_projects=() wt_checkouts=() wt_dirs=() wt_roots=() wt_lines=() wt_resolved=()
  local -A wt_read=()
  WORKTREE_ROOT='' WORKTREE_GIT_DIR='' WORKTREE_GIT_WHY="$path is no linked worktree of a registered project's repository or of the code checkout's"
  [[ -z $project ]] || WORKTREE_GIT_WHY="$path is no linked worktree of $project's repository"
  [[ -n $path ]] || return 1
  if plain_path "$path"; then want=$path; else want=$(realpath -m -- "$path"); fi
  kept=${WORKTREE_GIT_KEPT[$project$'\n'$want]:-}
  if [[ -n $kept ]]; then
    record=${kept%%$'\n'*}/gitdir line=''
    [[ ! -f $record ]] || { IFS= read -r line <"$record"; } 2>/dev/null || true
    if [[ $line == "${kept#*$'\n'}" ]]; then
      WORKTREE_ROOT=$want WORKTREE_GIT_DIR=${record%/gitdir}
      return 0
    fi
  fi
  if [[ -z ${WORKTREE_GIT_COMMONS[x$project]+set} ]]; then
    if [[ -n $project ]]; then
      wt_checkouts=("$(team_project "$project" path 2>/dev/null || true)")
    else
      mapfile -t wt_projects < <(team_project --list 2>/dev/null || true)
      for name in "${wt_projects[@]}"; do
        [[ -z $name ]] || wt_checkouts+=("$(team_project "$name" path 2>/dev/null || true)")
      done
      wt_checkouts+=("$TEAM_CODE")
    fi
    WORKTREE_GIT_COMMONS[x$project]=''
    for checkout in "${wt_checkouts[@]}"; do
      [[ -n $checkout ]] || continue
      # A caller's own GIT_DIR (wt_run's, around a function that resolves again) is not this
      # checkout's.
      common=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
        git -C "$checkout" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
      WORKTREE_GIT_COMMONS[x$project]+=$common$'\n'
    done
  fi
  while IFS= read -r common; do
    [[ -n $common ]] || continue
    for record in "$common"/worktrees/*/gitdir; do
      [[ -f $record ]] || continue
      line=''
      IFS= read -r line <"$record" 2>/dev/null || true
      [[ -n $line ]] || continue
      wt_lines+=("$line")
      [[ $line == /* ]] || line=${record%/gitdir}/$line
      wt_dirs+=("${record%/gitdir}") wt_roots+=("${line%/*}")
    done
  done <<<"${WORKTREE_GIT_COMMONS[x$project]}"
  ((${#wt_roots[@]})) || return 1
  mapfile -t wt_resolved < <(realpath -m -- "${wt_roots[@]}" "${wt_dirs[@]}")
  for i in "${!wt_roots[@]}"; do
    root=${wt_resolved[i]}
    # The first of two records of one root answers for it, so it alone is kept, or none is.
    if [[ -z ${wt_read[x$root]:-} ]]; then
      wt_read[x$root]=1 kept=''
      if plain_path "${wt_roots[i]}" && plain_path "${wt_dirs[i]}"; then kept=${wt_dirs[i]}$'\n'${wt_lines[i]}; fi
      WORKTREE_GIT_KEPT[$project$'\n'$root]=$kept
    fi
    [[ $want == "$root" || $want == "${root%/}"/* ]] || continue
    if ((${#root} > best)); then
      best=${#root} WORKTREE_ROOT=$root WORKTREE_GIT_DIR=${wt_resolved[i + ${#wt_roots[@]}]}
    fi
  done
  [[ -n $WORKTREE_ROOT ]] || return 1
  WORKTREE_GIT_WHY=''
}

# Run <command...> in the linked worktree at or containing <path> with its git directory taken from
# the repository's record (worktree_git_dir, with no project): GIT_DIR and GIT_WORK_TREE are set
# for the command alone, so a program, origin_git, bounded or a library function, whose inner git
# inherits them, all run with them. A path no record names runs nothing: "<script>: <why>" on
# stderr, and 128 returned: wt_run <path> <command...>
wt_run() {
  worktree_git_dir "$1" || {
    printf '%s: %s\n' "${0##*/}" "$WORKTREE_GIT_WHY" >&2
    return 128
  }
  GIT_DIR=$WORKTREE_GIT_DIR GIT_WORK_TREE=$WORKTREE_ROOT "${@:2}"
}

# git in the linked worktree <path>, its git directory taken from the repository's record (wt_run);
# -C <path> keeps relative pathspecs as they were: wt_git <path> <git arguments...>
wt_git() {
  wt_run "$1" git -C "$1" "${@:2}"
}

# Whether a PR's proofs are to be checked: 0 when <task>'s path has the deliverable pr-with-proof in
# bin/lib/lifecycle.json (an optimize task, whose PR carries a proof) or GitHub lists a
# docs/proofs/<slug>.md file, one level, among the PR's (a rename's old path too), 1 when neither,
# so a PR with no proof reads no git and no teamd, and 2, with the reason on stdout, when GitHub's
# list cannot be read:
# proof_wanted <task> <repo> <number>
proof_wanted() {
  local task=$1 repo=$2 number=$3 dir rc
  if [[ $(task_event_array "$task" | ledger_jq \
    '(map(select(.event == "opened")) | last | .path // "") as $path | lifecycle_table.paths[$path].deliverable // ""' -r) == pr-with-proof ]]; then
    return 0
  fi
  dir=$(team_mktemp -d) || return 2
  if ! github "$dir" files api "repos/$repo/pulls/$number/files" --paginate; then
    cat "$dir/error"
    team_tmp_rm "$dir"
    return 2
  fi
  rc=0
  jq -se 'add // [] | any(.[]; (.filename, .previous_filename) | strings | test("^docs/proofs/[^/]+[.]md$"))' "$dir/files" >/dev/null || rc=$?
  team_tmp_rm "$dir"
  ((rc == 0)) && return 0
  return 1
}

# The proofs a PR carries, checked: the merge gate of team-next --ci and team-merge. <checkout> is a
# git checkout (a linked worktree or not) holding <head> and <base ref>; the proof docs are the
# docs/proofs/*.md that <base ref>...<head> adds, modifies or renames (one it deletes is not
# audited), each read at <head> and checked with team proof check against its recorded audits. With
# none, no teamd is read and there is no problem, unless the task's path has the deliverable
# pr-with-proof in bin/lib/lifecycle.json (an optimize task), whose PR carries a proof. A proof's
# covered path that <head> lacks is a problem too. Prints one JSON object: {"problems": [...] (each
# shape problem prefixed "<proof>: ", each missing covered path, each audit problem, as team proof
# check words them), "audit_problems": [...] (the audit problems alone: an audit missing, unbound or
# stale, which the consult skill mends, where the rest go back to the builder), "proofs": [each
# proof's team proof check object]} and exits 0, whatever the problems. A git or team failure other
# than team proof check's exit 1 is exit 1 with the reason on stderr, and 75, teamd not answering,
# is passed on: proof_check <task> <checkout> <base ref> <head>
proof_check() {
  local task=$1 checkout=$2 base_ref=$3 head=$4 cli list doc docs=() deliverable proofs=() blob file out rc cover path
  local proof_problems=() proof_audit_problems=() proof_entry proof_shape
  deliverable=$(task_event_array "$task" | ledger_jq \
    '(map(select(.event == "opened")) | last | .path // "") as $path | lifecycle_table.paths[$path].deliverable // ""' -r) ||
    return 1
  list=$(team_mktemp) || return 1
  git -C "$checkout" diff -z --name-only --diff-filter=AMR "$base_ref...$head" -- ':(glob)docs/proofs/*.md' >"$list" || {
    echo "${0##*/}: git diff of $base_ref...$head in $checkout failed" >&2
    return 1
  }
  mapfile -d '' docs <"$list"
  team_tmp_rm "$list"
  if ((${#docs[@]} == 0)); then
    if [[ $deliverable == pr-with-proof ]]; then
      proof_problems+=("the PR adds or changes no proof under docs/proofs/, which an optimize task's PR carries")
    fi
    jq -cn --args '{problems: $ARGS.positional, audit_problems: [], proofs: []}' "${proof_problems[@]}"
    return 0
  fi
  cli=$(team_cli_path) || return 1
  for doc in "${docs[@]}"; do
    blob=$(git -C "$checkout" rev-parse "$head:$doc") || {
      echo "${0##*/}: $head does not hold $doc" >&2
      return 1
    }
    file=$(team_mktemp) || return 1
    git -C "$checkout" show "$head:$doc" >"$file" || {
      echo "${0##*/}: git show of $head:$doc in $checkout failed" >&2
      return 1
    }
    rc=0
    out=$(TEAM_HOME=$TEAM_HOME "$cli" proof check --task "$task" --path "$doc" --blob "$blob" --file "$file") || rc=$?
    team_tmp_rm "$file"
    if ((rc == 75)); then return 75; fi
    if ((rc > 1)) || ! jq -e '.path == $path' --arg path "$doc" <<<"$out" >/dev/null 2>&1; then
      echo "${0##*/}: team proof check of $doc exited $rc: ${out:-no output}" >&2
      return 1
    fi
    proofs+=("$out")
    # The audit problem, when the audit is null, is the last of the problems, after the shape's.
    proof_shape=$(jq -r 'if .audit == null then .problems[:-1] else .problems end | .[]' <<<"$out") || return 1
    while IFS= read -r proof_entry; do
      [[ -z $proof_entry ]] || proof_problems+=("$doc: $proof_entry")
    done <<<"$proof_shape"
    while IFS= read -r cover; do
      [[ -n $cover ]] || continue
      path=${cover%/}
      git -C "$checkout" cat-file -e "$head:$path" 2>/dev/null ||
        proof_problems+=("$doc covers $cover, which ${head:0:8} does not hold")
    done < <(jq -r '.covers[]' <<<"$out")
    proof_entry=$(jq -r 'if .audit == null then .problems[-1] else empty end' <<<"$out") || return 1
    if [[ -n $proof_entry ]]; then
      proof_problems+=("$proof_entry")
      proof_audit_problems+=("$proof_entry")
    fi
  done
  jq -cn --argjson audit "$(jq -cn '$ARGS.positional' --args "${proof_audit_problems[@]}")" \
    --argjson proofs "$(jq -cs . < <(printf '%s\n' "${proofs[@]}"))" \
    '{problems: ($ARGS.positional), audit_problems: $audit, proofs: $proofs}' --args "${proof_problems[@]}"
}

# What the .git file of the linked worktree at or containing <path> is when it does not name the git
# directory the repository's record gives (worktree_git_dir, with <project> when given), in
# WORKTREE_GIT_MISMATCH: "is missing", "is a link", "is a directory", "is no regular file", "holds
# no gitdir line" or "names <x>", <x> being its first line's "gitdir: <x>" with each control
# character and ";" replaced by "?", so a caller can repeat it in one line among others. Empty when
# <root>/.git is a regular file, not a link, whose <x> (a relative one taken from <root>) names that
# git directory. Returns 1, with WORKTREE_GIT_WHY, when no record names the path:
# worktree_git_mismatch <path> [<project>]
# shellcheck disable=SC2034 # WORKTREE_GIT_MISMATCH is the caller's to read
worktree_git_mismatch() {
  local file line='' named
  WORKTREE_GIT_MISMATCH=''
  worktree_git_dir "$@" || return 1
  file=$WORKTREE_ROOT/.git
  if [[ -L $file ]]; then
    WORKTREE_GIT_MISMATCH='is a link'
  elif [[ ! -e $file ]]; then
    WORKTREE_GIT_MISMATCH='is missing'
  elif [[ -d $file ]]; then
    WORKTREE_GIT_MISMATCH='is a directory'
  elif [[ ! -f $file ]]; then
    WORKTREE_GIT_MISMATCH='is no regular file'
  else
    IFS= read -r line <"$file" 2>/dev/null || true
    if [[ $line =~ ^gitdir:\ *(.*[^[:space:]])[[:space:]]*$ ]]; then
      named=${BASH_REMATCH[1]}
      [[ $named == /* ]] || named=$WORKTREE_ROOT/$named
      same_path "$named" "$WORKTREE_GIT_DIR" || WORKTREE_GIT_MISMATCH="names ${BASH_REMATCH[1]//[[:cntrl:];]/?}"
    else
      WORKTREE_GIT_MISMATCH='holds no gitdir line'
    fi
  fi
}

# Why the linked worktree at or containing <path> is refused for a session's work, one line, or
# nothing when worktree_git_mismatch finds its .git file names the git directory the repository's
# record gives. Otherwise "<root>/.git <found>, not its git directory <dir>; restore it by hand once
# you know why it changed: move it aside and write the one line "gitdir: <dir>" to <root>/.git",
# <found> being worktree_git_mismatch's; WORKTREE_GIT_WHY when no record names it. Callers append
# their consequence. Always exits 0: worktree_git_refusal <path> [<project>]
worktree_git_refusal() {
  worktree_git_mismatch "$@" || {
    printf '%s\n' "$WORKTREE_GIT_WHY"
    return 0
  }
  [[ -z $WORKTREE_GIT_MISMATCH ]] ||
    printf '%s\n' "$WORKTREE_ROOT/.git $WORKTREE_GIT_MISMATCH, not its git directory $WORKTREE_GIT_DIR; restore it by hand once you know why it changed: move it aside and write the one line \"gitdir: $WORKTREE_GIT_DIR\" to $WORKTREE_ROOT/.git"
}

# What is not committed in the worktree <wt>, one line per kind, nothing when it is clean (files
# git ignores are fine): "changes to tracked files: <files>", "untracked files: <files>". Its git
# runs through wt_git; a path no repository's record names prints nothing on stdout, wt_run's line
# on stderr, and returns 128, so a caller resolves the worktree first: worktree_changes <wt>
worktree_changes() {
  local list
  wt_run "$1" : || return
  list=$(wt_git "$1" diff --name-only HEAD | paste -sd ' ')
  [[ -z $list ]] || echo "changes to tracked files: $list"
  list=$(wt_git "$1" ls-files --others --exclude-standard | paste -sd ' ')
  [[ -z $list ]] || echo "untracked files: $list"
}

# A project's memory folder in the team home, as its autoMemoryDirectory names it, the one
# definition team-config writes into each checkout's .claude/settings.local.json and team-worker
# into a worker's settings: the team home's memory/<project>, as ~/... when it is under HOME, for
# Claude Code to expand: memory_setting <project>
memory_setting() {
  local dir=$TEAM_HOME/memory/$1
  [[ $dir != "$HOME"/* ]] || dir=\~/${dir#"$HOME"/}
  printf '%s\n' "$dir"
}

# Whether the paths <a> and <b> name one file. Both existing, by identity (-ef), so two spellings
# of one directory are one: through a symlink, or in another case on a case-insensitive filesystem
# (APFS), where realpath keeps the case it is given. Neither existing (a slot not made yet), when
# their realpath -m has the same last name, as text, under one directory, so compared. One
# existing and the other not, or either empty, never: same_path <a> <b>
same_path() {
  local a b
  [[ -n $1 && -n $2 ]] || return 1
  [[ $1 -ef $2 ]] && return 0
  [[ ! -e $1 && ! -e $2 ]] || return 1
  a=$(realpath -m -- "$1") b=$(realpath -m -- "$2")
  [[ $a != / && ${a##*/} == "${b##*/}" ]] && same_path "$(dirname "$a")" "$(dirname "$b")"
}

# Run <command...> for at most <seconds>, or unbounded where there is no timeout (macOS
# without coreutils): bounded <seconds> <command...>
bounded() {
  if command -v timeout >/dev/null; then timeout "$@"; else "${@:2}"; fi
}

# Start <command...> in a session of its own and return at once, so stopping the caller's process
# tree or group spares it and nothing waits on it: stdin from /dev/null, its output appended to
# <log>, every other descriptor closed, and the signals a background shell or python3 leaves
# ignored put back to their defaults. Exit 1 when it cannot be started; a <command> that cannot be
# run says so in <log> alone: detached <log> <command...>
detached() {
  local log=$1
  shift
  python3 -c 'import os, signal, sys
if os.fork() == 0:
    os.setsid()
    os.closerange(3, 1024)
    for ignored in (signal.SIGINT, signal.SIGQUIT, signal.SIGPIPE, signal.SIGXFSZ):
        signal.signal(ignored, signal.SIG_DFL)
    os.execvp(sys.argv[1], sys.argv[1:])' "$@" </dev/null >>"$log" 2>&1
}

# docker <args...>, given TEAM_DOCKER_SECONDS (default 30) to answer and 5 more to die once told
# to, as bin/lib/reading.sh's call to team-stack ls is; exit 124 (or 137) when it did not answer,
# which docker_silence says. timeout runs it in a process group of its own, so a signal that stops
# the caller (the heartbeat's time limit for its step) is passed on to it, and the caller's own
# traps for those signals are put back after: docker_bounded <args...>
docker_bounded() {
  local pid rc=0 traps
  traps=$(trap -p TERM INT HUP)
  timeout --kill-after=5 "${TEAM_DOCKER_SECONDS:-30}" docker "$@" &
  pid=$!
  trap 'kill -TERM "$pid" 2>/dev/null; exit 143' TERM INT HUP
  wait "$pid" || rc=$?
  trap - TERM INT HUP
  eval "$traps"
  return "$rc"
}

# Whether docker_bounded's exit code <rc> is its timeout's, and if so the words for it on stdout:
# docker_silence <rc>
docker_silence() {
  (($1 == 124 || $1 == 137)) && echo "Docker does not answer within ${TEAM_DOCKER_SECONDS:-30} s"
}

# Whether Claude Code trusts the root <path>, from a promptless background session named <name>
# started there, which it refuses in an untrusted root with "Workspace not trusted". The session
# starts with Remote Control off, its --settings remoteControlAtStartup false outranking the user
# settings' true, since claude rm leaves a session's Remote Control row on claude.ai. The probe
# goes either way: the session it printed, and any session of its name (one an earlier probe
# left), are stopped and removed. Sets trust_verdict (trusted, untrusted, or unknown when the
# start printed no session id), trust_left (the sessions claude rm left), trust_rc and trust_out
# (the start's exit code and output): trust_probe <path> <name>
# shellcheck disable=SC2034 # trust_verdict is read by the caller
trust_probe() {
  local name=$2 id line probe_ids=() probe_kept=()
  local -A probe_seen=()
  trust_rc=0 trust_left=()
  trust_out=$(cd "$1" && bounded 60 claude --bg --name "$name" --settings '{"remoteControlAtStartup":false}' 2>&1 </dev/null) ||
    trust_rc=$?
  # The first 8 hex digits of the start's output that stand as a word, then each live session of
  # the probe's name, read with builtins but for the session list's jq; each kept once, no blank.
  if [[ $trust_out != *"Workspace not trusted"* &&
    $trust_out =~ (^|[^A-Za-z0-9_])([0-9a-f]{8})([^A-Za-z0-9_]|$) ]]; then
    probe_ids+=("${BASH_REMATCH[2]}")
  fi
  while IFS= read -r line; do probe_ids+=("$line"); done < <(bounded 30 claude agents --json 2>/dev/null </dev/null |
    jq -r --arg name "$name" 'arrays | .[] | objects
      | select(.name == $name) | .id // ((.sessionId // "")[:8]) | strings' 2>/dev/null || true)
  for line in ${probe_ids[@]+"${probe_ids[@]}"}; do
    [[ -n ${line//[[:space:]]/} && -z ${probe_seen[$line]:-} ]] || continue
    probe_seen[$line]=1 probe_kept+=("$line")
  done
  # shellcheck disable=SC2048 # split as the lines were before: an id is one word
  for id in ${probe_kept[*]}; do
    bounded 30 claude stop "$id" >/dev/null 2>&1 </dev/null || true
    bounded 30 claude rm "$id" >/dev/null 2>&1 </dev/null || trust_left+=("$id")
  done
  if [[ $trust_out == *"Workspace not trusted"* ]]; then
    trust_verdict=untrusted
  elif ((trust_rc == 0 && ${#probe_kept[@]} > 0)); then
    trust_verdict=trusted
  else
    trust_verdict=unknown
  fi
}

# The pool treehouse names for the checkout <path> with origin <url>: <path's folder name>-<the
# first 3 bytes of the SHA-256 of the URL, in hex> (treehouse's ResolvePoolDir): pool_name <path>
# <url>
pool_name() {
  printf '%s-%s\n' "${1##*/}" "$(printf '%s' "$2" | sha256sum | cut -c1-6)"
}

# The treehouse pool of the primary checkout <primary>, as `treehouse status --json` run there
# reports it: one compact {path, status, holder, name, processes} per slot, path its real path,
# holder its lease holder ("" while nobody leases it; status leased, available, dirty or another
# of treehouse's), name the slot's and processes how many processes run in it.
# Fails, printing nothing, when treehouse does not answer within 30 s with a JSON array: pool_status
# <primary>
pool_status() {
  local out path resolved=()
  out=$(cd "$1" && bounded 30 treehouse status --json 2>/dev/null </dev/null) ||
    return 1
  jq -e 'type == "array"' <<<"$out" >/dev/null 2>&1 || return 1
  out=$(jq -c '.[] | objects | {path: (.path | strings), status: (.status // ""), holder: (.lease_holder // ""),
    name: (.name // "" | tostring), processes: (.processes // [] | length)}' <<<"$out")
  while IFS= read -r path; do resolved+=("$(realpath -m -- "$path")"); done < <(jq -r .path <<<"$out")
  jq -cn '[inputs] as $slots | $ARGS.positional as $real | range($slots | length) | $slots[.] + {path: $real[.]}' \
    --args "${resolved[@]}" <<<"$out"
}

# Of the pool's slots <slot>..., the one that is <path>, as the registry spells it; fails, printing
# nothing, when <path> is none of them: pool_slot <path> <slot>...
pool_slot() {
  local slot
  for slot in "${@:2}"; do
    if same_path "$slot" "$1"; then echo "$slot" && return 0; fi
  done
  return 1
}

# A pool's slots: its registered slots <slot>..., then each other numbered worktree of the pool
# that exists, by number. For git (<provider>), each <primary>/.claude/worktrees/<n> (<n> a positive
# whole number with no leading zero), which team-open makes on demand. For treehouse, each other
# <dir>/<n>/<folder> (<n> a number) beside a registered <dir>/<m>/<folder>: treehouse numbers a
# new slot past a folder it finds in the way, an empty one too, so the registry may not list
# every slot it makes: pool_slots <provider> <primary> <slot>...
pool_slots() {
  local provider=$1 primary=$2 slot found extra=()
  shift 2
  (($# == 0)) || printf '%s\n' "$@"
  if [[ $provider == git ]]; then
    for found in "$primary"/.claude/worktrees/*; do
      [[ -d $found && ${found##*/} =~ ^[1-9][0-9]*$ ]] || continue
      pool_slot "$found" "$@" >/dev/null || extra+=("$found")
    done
  else
    for slot in "$@"; do
      for found in "${slot%/*/*}"/*/"${slot##*/}"; do
        [[ -d $found && $(basename "${found%/*}") =~ ^[0-9]+$ ]] || continue
        pool_slot "$found" "$@" "${extra[@]}" >/dev/null || extra+=("$found")
      done
    done
  fi
  ((${#extra[@]} == 0)) || printf '%s\n' "${extra[@]}" | awk -F/ -v git="$([[ $provider == git ]] && echo 1)" \
    '{ print (git ? $NF : $(NF - 1)) "\t" $0 }' | sort -n -k1,1 | cut -f2-
}

# Whether <path>, however spelled, is a worktree path the pool trusts, existing or not: one of its
# registered slots <slot>...; for git (<provider>), any <primary>/.claude/worktrees/<n>; for
# treehouse, any <dir>/<n>/<folder> beside a registered <dir>/<m>/<folder> (<n>, <m> numbers, as
# pool_slots reads them). Prints the path as the registry or the rule spells it; fails, printing
# nothing, when the pool trusts no such path: pool_trusted <provider> <primary> <path> <slot>...
pool_trusted() {
  local provider=$1 primary=$2 path=${3%/} slot n candidate
  shift 3
  pool_slot "$path" "$@" && return 0
  n=${path##*/}
  if [[ $provider == git ]]; then
    candidate=$primary/.claude/worktrees/$n
    if [[ $n =~ ^[1-9][0-9]*$ ]] && same_path "$candidate" "$path"; then echo "$candidate" && return 0; fi
    return 1
  fi
  n=$(basename "$(dirname "$path")")
  [[ $n =~ ^[0-9]+$ ]] || return 1
  for slot in "$@"; do
    candidate=${slot%/*/*}/$n/${slot##*/}
    if same_path "$candidate" "$path"; then echo "$candidate" && return 0; fi
  done
  return 1
}

# Add a worktree of the git pool of the primary checkout <primary> and print its path: the
# preferred path <preferred> (empty for none) while it is free, else the first free registered
# slot <slot>..., else the lowest free <primary>/.claude/worktrees/<n> from 1, made on demand, so
# a git pool is never full. Free means no registered worktree of <primary> is the path (same_path)
# and the path is missing or an empty directory; one that holds anything else is skipped, one line
# on stderr saying so, and a numbered path already tried as the preferred path or a slot is not
# tried again. After -- come the options of `git worktree add` and last its commit-ish:
# `git -C <primary> worktree add -q <option>... <path> <commit>`. The pick and the add are made
# under the pool's lock (team-open-pool.lock in <primary>'s git common directory), after reading
# the registered worktrees again, so two runs at once never take one path: the second waits up to
# TEAM_OPEN_POOL_WAIT_SECONDS (default 600), then exits 75 naming the lock, the only exit 75; the
# lock goes once the add is done, its descriptor closed for git's own processes. Exits 1 when the
# add fails: pool_add_worktree <primary> <preferred> <slot>... -- <option>... <commit>
pool_add_worktree() {
  local primary=$1 preferred=$2 wait=${TEAM_OPEN_POOL_WAIT_SECONDS:-600} lock fd line wt n=0 candidate free tried
  local pool_listed=() pool_options=() pool_worktrees=() pool_candidates=() pool_tried=()
  shift 2
  while (($#)) && [[ $1 != -- ]]; do pool_listed+=("$1") && shift; done
  [[ ${1:-} == -- && $# -ge 2 ]] || die "pool_add_worktree needs -- and the commit to add the worktree at"
  shift
  pool_options=("${@:1:$#-1}")
  [[ $wait =~ ^[0-9]+$ ]] || die "TEAM_OPEN_POOL_WAIT_SECONDS must be a whole number of seconds, not '$wait'"
  lock=$(git -C "$primary" rev-parse --path-format=absolute --git-common-dir)/team-open-pool.lock ||
    die "cannot find the git directory of $primary"
  exec {fd}<>"$lock"
  if ! flock -w "$wait" -x "$fd"; then
    echo "${0##*/}: another run held the pool lock $lock of $primary for $wait seconds; run this again" >&2
    exit 75
  fi
  while IFS= read -r line; do
    [[ $line != "worktree "* ]] || pool_worktrees+=("${line#worktree }")
  done < <(git -C "$primary" worktree list --porcelain)
  [[ -z $preferred ]] || pool_candidates+=("$preferred")
  for candidate in ${pool_listed[@]+"${pool_listed[@]}"}; do
    same_path "$candidate" "$preferred" || pool_candidates+=("$candidate")
  done
  # Each candidate in turn, then each numbered path not tried as a candidate, until one is free.
  while :; do
    if ((${#pool_candidates[@]})); then
      candidate=${pool_candidates[0]} pool_candidates=("${pool_candidates[@]:1}")
      pool_tried+=("$candidate")
    else
      n=$((n + 1)) candidate=$primary/.claude/worktrees/$n tried=''
      for wt in ${pool_tried[@]+"${pool_tried[@]}"}; do
        if same_path "$wt" "$candidate"; then tried=1 && break; fi
      done
      [[ -z $tried ]] || continue
    fi
    free=1
    for wt in ${pool_worktrees[@]+"${pool_worktrees[@]}"}; do
      if same_path "$wt" "$candidate"; then free='' && break; fi
    done
    [[ -n $free ]] || continue
    [[ ! -e $candidate ]] && break
    [[ -d $candidate && -z $(find "$candidate" -mindepth 1 -maxdepth 1 -print -quit) ]] && break
    echo "${0##*/}: $candidate is skipped: it holds files but is no worktree of $primary" >&2
  done
  git -C "$primary" worktree add -q ${pool_options[@]+"${pool_options[@]}"} "$candidate" "${@: -1}" {fd}>&- ||
    die "cannot add $candidate as a worktree of $primary"
  exec {fd}>&-
  echo "$candidate"
}

# The slot of the pool <pool> (pool_status' lines) that is the path <path>; fails, printing
# nothing, when none is: pool_entry <pool> <path>
pool_entry() {
  local entry
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    if same_path "$(jq -r .path <<<"$entry")" "$2"; then echo "$entry" && return 0; fi
  done <<<"$1"
  return 1
}

# What keeps the leased slot <slot> from taking a task, as team-open checks it:
# worktree_git_refusal's line, then worktree_changes' lines, then "a non-empty task directory
# <task_dir>: <names>";
# nothing when it is clean. Fails, printing why, when no repository's record names <slot> as a
# linked worktree, or when the record that does is not the primary checkout <primary>'s:
# slot_changes <primary> <slot> <task_dir>
slot_changes() {
  local primary=$1 slot=$2 task_dir=$3 common list
  worktree_git_dir "$slot" || {
    echo "the leased slot $slot is not a git worktree"
    return 1
  }
  common=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    git -C "$primary" rev-parse --path-format=absolute --git-common-dir)
  same_path "$(dirname "$(dirname "$WORKTREE_GIT_DIR")")" "$common" || {
    echo "the leased slot $slot is not a worktree of $primary"
    return 1
  }
  worktree_git_refusal "$slot"
  worktree_changes "$slot"
  if [[ -d $slot/$task_dir ]]; then
    list=$(find "$slot/$task_dir" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | paste -sd ' ')
    [[ -z $list ]] || echo "a non-empty task directory $task_dir: $list"
  fi
}

# The text of <file> into FILE_TEXT, read by Bash alone, so a caller that kept what a file gave can
# see whether it still says the same. Fails, FILE_TEXT empty, for a file that is missing, cannot
# be read, is empty or holds a NUL byte, so none of them is ever the same: file_text <file>
file_text() {
  FILE_TEXT=''
  [[ -f $1 && -r $1 ]] || return 1
  # A read that meets its delimiter, the NUL byte, is the one that succeeds.
  ! { IFS= read -r -d '' FILE_TEXT <"$1"; } 2>/dev/null || FILE_TEXT=''
  [[ -n $FILE_TEXT ]]
}

# The targets of the team home's machine/secrets.json as a JSON array into SECRET_TARGETS, with the
# file's text they were taken from in SECRET_TARGETS_TEXT, kept while the file says the same, so
# jq is asked again only once it changed. A file that file_text or jq cannot read leaves both
# empty, and secret_paths then reads it itself, so no failure is ever kept. A run that checks many
# paths calls it in its top-level shell first, before each part of its work that must follow a
# change; what the environment holds of either is never read: secret_targets
export -n SECRET_TARGETS='' SECRET_TARGETS_TEXT=''
SECRET_TARGETS_FILTER='[.secrets[]?.target | strings]'
secret_targets() {
  if file_text "$TEAM_HOME/machine/secrets.json"; then
    [[ -z $SECRET_TARGETS || $FILE_TEXT != "$SECRET_TARGETS_TEXT" ]] || return 0
    SECRET_TARGETS_TEXT=$FILE_TEXT
    if SECRET_TARGETS=$(jq -c "$SECRET_TARGETS_FILTER" <<<"$FILE_TEXT" 2>/dev/null) && [[ -n $SECRET_TARGETS ]]; then
      return 0
    fi
  fi
  SECRET_TARGETS='' SECRET_TARGETS_TEXT=''
}

# Of the relative paths on stdin, NUL-separated, those that may hold a secret, one per line: a
# name that starts with .env or ends with .pem or .key, or a path that a secret file's target in
# the team home's machine/secrets.json ends with. A snapshot and a task directory's archive both
# leave them out. It takes the targets a secret_targets of the run kept when the file still says the
# same at this call, and else reads the file: secret_paths
secret_paths() {
  local targets
  if [[ -n $SECRET_TARGETS ]] && file_text "$TEAM_HOME/machine/secrets.json" && [[ $FILE_TEXT == "$SECRET_TARGETS_TEXT" ]]; then
    targets=$SECRET_TARGETS
  else
    targets=$(jq -c "$SECRET_TARGETS_FILTER" "$TEAM_HOME/machine/secrets.json" 2>/dev/null) || targets='[]'
  fi
  jq -Rrs --argjson targets "$targets" 'split("\u0000")[] | select(. != "") | . as $path
    | select((split("/") | last | test("^\\.env|\\.(pem|key)$"))
      or any($targets[]; . == $path or endswith("/" + $path)))'
}

# The untracked files of the worktree <wt> that may hold a secret (secret_paths), one per line,
# which a snapshot leaves out (files git ignores are never in one): snapshot_left_out <wt>
snapshot_left_out() {
  wt_git "$1" -c core.fsmonitor=false ls-files -z --others --exclude-standard | secret_paths
}

# The -c options, one per line, under which git runs no command a worktree's repository config
# names while it reads the worktree's files: no core.fsmonitor, and no clean or process command of
# a filter driver (each one configured, required or not, Git LFS's included), so a file a filter
# would clean is read as it is on disk. A worker session may write that config, and the heartbeat
# that reads the worktree runs outside its permissions: inert_config <wt>
inert_config() {
  local key name
  echo core.fsmonitor=false
  while IFS= read -r key; do
    name=${key#filter.} name=${name%.*}
    printf '%s\n' "filter.$name.clean=" "filter.$name.process=" "filter.$name.required=false"
  done < <(wt_git "$1" config --name-only --get-regexp '^filter\..+\.(clean|process)$' | sort -u)
}

# The tree of the worktree <wt> as it is, uncommitted changes and untracked files included (files
# git ignores, and those snapshot_left_out names, are not), built in a copy of its index so the
# worktree's own index is never touched, under inert_config, so no command of the worktree's runs;
# it equals HEAD's tree when the worktree is clean (a file a filter cleans aside, once changed).
# Its git runs through wt_git, the worktree's git directory taken from the repository's record.
# Every step's status is checked, so it fails the same in a condition as under set -e: it returns
# 1 with the failing command's own lines on stderr (git's, for a file it cannot read or a nested
# repository with no commit), for the caller to report. Given a file, it writes there the names it
# left out, one per line, so a caller that says them says what this tree lacks:
# worktree_tree <wt> [<left-out file>]
worktree_tree() {
  local wt=$1 index copy left tree='' rc=0 option inert=()
  wt_run "$wt" : || return 1
  index=$(wt_git "$wt" rev-parse --path-format=absolute --git-path index) || return 1
  while IFS= read -r option; do inert+=(-c "$option"); done < <(inert_config "$wt")
  copy=$(team_mktemp) || return 1
  # A copy of the real index keeps what git knows of each file's state; with none, HEAD's.
  if [[ -f $index ]]; then cp "$index" "$copy"; else GIT_INDEX_FILE=$copy wt_git "$wt" "${inert[@]}" read-tree HEAD; fi &&
    GIT_INDEX_FILE=$copy wt_git "$wt" "${inert[@]}" add -A &&
    left=$(snapshot_left_out "$wt") && left=${left:+$left$'\n'} &&
    { [[ -z ${2:-} ]] || printf '%s' "$left" >"$2"; } &&
    { [[ -z $left ]] || printf '%s' "$left" | GIT_INDEX_FILE=$copy wt_git "$wt" "${inert[@]}" update-index --force-remove --stdin; } &&
    tree=$(GIT_INDEX_FILE=$copy wt_git "$wt" "${inert[@]}" write-tree) || rc=1
  team_tmp_rm "$copy"
  ((rc == 0)) || return 1
  printf '%s\n' "$tree"
}

# The message of a checkpoint's snapshot commit, which marks it as one (is_snapshot):
# snapshot_message <task> <machine> <UTC time>
snapshot_message() {
  printf 'wip: %s checkpoint on %s at %s\n' "$1" "$2" "$3"
}

# Whether <commit> in the repository <dir> is a checkpoint's snapshot of <task>'s uncommitted
# changes (one parent, snapshot_message's subject) rather than a branch head that a checkpoint of
# a clean worktree pushed as wip/<project>/<task>: is_snapshot <dir> <commit> <task>
is_snapshot() {
  local subject
  [[ $(git -C "$1" rev-list --parents -n 1 "$2" | wc -w) == 2 ]] || return 1
  subject=$(git -C "$1" log -1 --format=%s "$2")
  [[ $subject =~ ^wip:\ $3\ checkpoint\ on\ [a-z0-9-]+\ at\ [0-9T:-]+Z$ ]]
}

# The URL of the team home's origin, where team-checkpoint keeps each worktree's work in flight as
# wip/<project>/T<n>, so a snapshot never reaches a project's own origin, which may be public:
# wip_origin
wip_origin() {
  git -C "$TEAM_HOME" remote get-url origin 2>/dev/null || die "the team home $TEAM_HOME has no remote origin"
}

# A bare repository of the script's own at <dir>, made when missing, with no template, for a git
# call to the team home's origin about the work of the checkout <checkout>, so the call reads none
# of that checkout's repository config: its objects/info/alternates names that repository's
# objects (and its shallow file, when it has one), its core.alternateRefsCommand lists none of
# that repository's refs, and it holds what records_git_options gives a call, so a call from it
# takes the login for the records that the team home's own git takes. A linked worktree's
# repository is the one its record names (worktree_git_dir), never its .git file's, so a caller
# resolves a worktree before it: borrow_objects <dir> <checkout>
borrow_objects() {
  local borrow_common borrow_option
  if [[ ! -d $1 ]]; then
    records_git_options || return 1
    # One left half set up is removed, so the next call makes it again.
    git init -q --bare --template= "$1" || { rm -rf -- "$1" && return 1; }
    git --git-dir="$1" config core.alternateRefsCommand true || { rm -rf -- "$1" && return 1; }
    for borrow_option in "${RECORDS_GIT_OPTIONS[@]}"; do
      [[ $borrow_option != -c ]] || continue
      git --git-dir="$1" config --add "${borrow_option%%=*}" "${borrow_option#*=}" || { rm -rf -- "$1" && return 1; }
    done
  fi
  if worktree_git_dir "$2"; then
    borrow_common=${WORKTREE_GIT_DIR%/*/*}
  else
    borrow_common=$(git -C "$2" rev-parse --path-format=absolute --git-common-dir) || return 1
  fi
  printf '%s\n' "$borrow_common/objects" >"$1/objects/info/alternates" || return 1
  rm -f "$1/shallow"
  [[ ! -f $borrow_common/shallow ]] || cp "$borrow_common/shallow" "$1/shallow"
}

# The records as a reader's list: "ledger.jsonl, manual-steps.md, tasks/, ...".
records_list() {
  local globs
  globs=$(grep -v -e '^#' -e '^$' "$TEAM_LIB/records" | sed 's/\*\*$//' | paste -sd ,)
  printf '%s\n' "${globs//,/, }"
}

# The paths of the NUL-separated list on stdin that are records (bin/lib/records), one per line,
# in order: only_records
only_records() {
  local path record
  local -a records
  mapfile -t records < <(grep -v -e '^#' -e '^$' "$TEAM_LIB/records")
  while IFS= read -r -d '' path; do
    for record in "${records[@]}"; do
      # shellcheck disable=SC2053 # the record is a glob
      if [[ $path == $record ]]; then printf '%s\n' "$path" && break; fi
    done
  done
}

# The records (bin/lib/records) as git pathspecs, one per line: a line ending in ** as a glob
# pathspec of everything under its directory, any other as itself (whose * git matches across
# directories, as bin/lib/records says): records_pathspecs
records_pathspecs() {
  grep -v -e '^#' -e '^$' "$TEAM_LIB/records" | sed -E 's#^(.*/\*\*)$#:(glob)\1#'
}

# Run git against an origin: no credential prompt, at most NET_TIMEOUT seconds (the caller's
# constant, 60 when unset), stdin closed, stderr into the file NET_ERR (the caller's), and the
# caller's lock, the file descriptor in lock_fd when it is set, closed for it, and so is the records
# push lock (records_push_locked), the one in push_lock_fd, so a credential helper or ssh master
# left running never holds either lock: origin_git <git arguments...>
origin_git() {
  if [[ -n ${push_lock_fd:-} ]]; then
    _origin_git "$@" {push_lock_fd}>&-
  else
    _origin_git "$@"
  fi
}

_origin_git() {
  if [[ -n ${lock_fd:-} ]]; then
    GIT_TERMINAL_PROMPT=0 timeout "${NET_TIMEOUT:-60}" git "$@" 2>"$NET_ERR" </dev/null {lock_fd}>&-
  else
    GIT_TERMINAL_PROMPT=0 timeout "${NET_TIMEOUT:-60}" git "$@" 2>"$NET_ERR" </dev/null
  fi
}

# Why the last origin_git failed: its first fatal or error line (credentials in a URL cut out),
# else its exit status: origin_reason <exit status>
origin_reason() {
  local why
  why=$(sed -nE 's/^(fatal|error): //p' "$NET_ERR" | head -n 1 | sed -E 's#//[^/@[:space:]]*@#//#g')
  if [[ -n $why ]]; then
    printf '%s\n' "$why"
  elif (($1 == 124)); then
    echo "no answer in ${NET_TIMEOUT:-60}s"
  else
    echo "exit $1"
  fi
}

# Commit every records path (records_pathspecs) in the team home as <message>, on the branch checked
# out, then push the branch when it is ahead of origin's (or origin's is unknown). The commit is
# made under the ledger's lock and holds the changed records alone, what git ignores left out, so
# whatever else is staged stays staged; the team home's hooks run, and a path they refuse fails the
# commit. When the caller sets records_by_group and that one commit fails, it commits group by group
# instead (records_commit_groups), so a refused path keeps only its own group out, and pushes what
# it committed. The pushes of one machine go one at a time, under a lock of their own
# (records_push_locked, never the ledger's, which a slow GitHub would hold), and a push waits for it
# NET_TIMEOUT seconds at most, else leaves its commit for the next push. A push origin rejects
# fetches its branch and, when origin's tip is not already in the branch, replays the commits it
# lacks onto it (replay_records), when they apply cleanly and no local change is in the way (a
# branch switch's two-tree merge, so what is staged stays staged), then pushes again once. Prints
# one line on stdout, like "team home: committed <sha> <message> and pushed dev" or "team home:
# nothing to commit"; a failure adds its reason on stderr and returns 1. Given <path>s (records,
# relative to the team home), it commits those alone. When the caller sets records_edit to a
# command, it runs first, under the same lock, so the change it makes and its commit are one step;
# when it fails, nothing is committed and its status is returned. Network calls go through
# origin_git, so NET_ERR must name a file. It sets RECORDS_PUSHED, a global, to the branch it pushed
# (its "and pushed <branch>" line), and to empty when it pushed nothing (a branch origin already
# holds, with a commit made or without, or a push that failed); a caller that reads it runs
# commit_records in its own
# shell, never in a $(...) or a pipe, whose copy of the variable is gone with it:
# commit_records <message> [<path>...]
commit_records() {
  local message=$1 branch committed rc=0 split=0
  local -a record_paths records
  RECORDS_PUSHED=''
  if (($# > 1)); then records=("${@:2}"); else mapfile -t records < <(records_pathspecs); fi
  if ! branch=$(git -C "$TEAM_HOME" symbolic-ref -q --short HEAD); then
    echo "${0##*/}: team home: not on a branch, so the records are not committed" >&2
    return 1
  fi
  committed="nothing to commit"
  {
    flock -x 9
    if [[ -n ${records_edit:-} ]]; then $records_edit || return; fi
    mapfile -d '' -t record_paths < <(git -C "$TEAM_HOME" ls-files -z -m -d -o --exclude-standard -- "${records[@]}")
    ((${#record_paths[@]} == 0)) || GIT_LITERAL_PATHSPECS=1 git -C "$TEAM_HOME" add -A -- "${record_paths[@]}"
    mapfile -d '' -t record_paths < <(git -C "$TEAM_HOME" diff --cached -z --name-only --no-renames HEAD -- "${records[@]}")
    if ((${#record_paths[@]})); then
      if records_commit "$message" "${record_paths[@]}"; then
        committed="committed $(git -C "$TEAM_HOME" rev-parse --short HEAD) $message"
      elif [[ -n ${records_by_group:-} ]]; then
        records_commit_groups "$message" "${record_paths[@]}" || split=1
        committed=$RECORDS_COMMITTED
      else
        committed=''
        echo "${0##*/}: team home: cannot commit the records: $RECORDS_WHY" >&2
      fi
    fi
  } 9>>"$TEAM_HOME/ledger.jsonl.lock"
  [[ -n $committed ]] || return 1
  if records_pushed "$branch"; then
    echo "team home: $committed"
    return "$split"
  fi
  records_push_locked "$branch" "$committed" || rc=$?
  ((rc == 0)) || return "$rc"
  return "$split"
}

# Whether origin's <branch> as last fetched or pushed holds the team home's branch: it is known
# and has every commit of the branch: records_pushed <branch>
records_pushed() {
  git -C "$TEAM_HOME" rev-parse -q --verify "refs/remotes/origin/$1" >/dev/null &&
    [[ -z $(git -C "$TEAM_HOME" rev-list -n 1 "refs/remotes/origin/$1..HEAD") ]]
}

# Push the team home's <branch>, committed as <committed> (commit_records' words), under the
# records push lock, a file of its own in the team home's git directory, which waits NET_TIMEOUT
# seconds at most. Another push that held the lock meanwhile may have sent the branch already, so
# it is looked at again once the lock is held. Prints commit_records' line and returns its status:
# records_push_locked <branch> <committed>
records_push_locked() {
  local push_lock_fd gitdir rc=0
  gitdir=$(git -C "$TEAM_HOME" rev-parse --absolute-git-dir)
  # A named-fd redirect (as {push_lock_fd}>>file) leaves the fd open after its command, so it is
  # opened and closed by hand: the next push of the same process would wait on its own lock.
  exec {push_lock_fd}>>"$gitdir/records-push.lock"
  _records_push_locked "$1" "$2" || rc=$?
  exec {push_lock_fd}>&-
  return "$rc"
}

# The body of records_push_locked, run with push_lock_fd open on the lock file:
# _records_push_locked <branch> <committed>
_records_push_locked() {
  local branch=$1 committed=$2 out rc=0
  if ! flock -w "${NET_TIMEOUT:-60}" -x "$push_lock_fd"; then
    echo "${0##*/}: team home: $committed; cannot push $branch: another push of the records held its lock for ${NET_TIMEOUT:-60}s" >&2
    return 1
  fi
  if records_pushed "$branch"; then
    echo "team home: $committed"
    return 0
  fi
  out=$(origin_git -C "$TEAM_HOME" push --porcelain origin "refs/heads/$branch:refs/heads/$branch") || rc=$?
  if ((rc == 0)); then
    RECORDS_PUSHED=$branch
    echo "team home: $committed and pushed $branch"
    return 0
  fi
  if ! grep -q '^!' <<<"$out"; then
    echo "${0##*/}: team home: $committed; cannot push $branch: $(origin_reason "$rc")" >&2
    return 1
  fi
  if ! replay_records "$branch"; then
    echo "team home: $committed"
    echo "${0##*/}: team home: origin's $branch has moved and the commits not on it cannot be replayed onto it ($REPLAY_REASON); they stay unpushed" >&2
    return 1
  fi
  rc=0
  origin_git -C "$TEAM_HOME" push -q origin "refs/heads/$branch:refs/heads/$branch" || rc=$?
  if ((rc)); then
    out=''
    [[ -z $REPLAY_DONE ]] || out="replayed onto origin's $branch, but "
    echo "${0##*/}: team home: $committed; ${out}cannot push it: $(origin_reason "$rc")" >&2
    return 1
  fi
  # shellcheck disable=SC2034 # read by bin/team-checkpoint
  RECORDS_PUSHED=$branch
  if [[ -n $REPLAY_DONE ]]; then
    echo "team home: $committed; origin's $branch had moved; replayed onto it and pushed $branch"
  else
    echo "team home: $committed and pushed $branch"
  fi
}

# Commit the staged records <path>... alone as <message>; on a failure RECORDS_WHY holds git's or
# the hook's first line: records_commit <message> <path>...
records_commit() {
  if GIT_LITERAL_PATHSPECS=1 git -C "$TEAM_HOME" commit -q -m "$1" --only -- "${@:2}" >"$NET_ERR" 2>&1; then
    return 0
  fi
  RECORDS_WHY=$(grep -m1 . "$NET_ERR" || echo "git commit failed")
  return 1
}

# The group the records path <path> is committed in when the one commit fails, in REPLY: ledger
# for ledger.jsonl and level.jsonl, the entry one level down under tasks/ (tasks/T5/,
# tasks/current.md), else the top-level entry (usage/, projects.toml): record_group <path>
record_group() {
  case $1 in
    ledger.jsonl | level.jsonl) REPLY=ledger ;;
    tasks/*/*)
      REPLY=${1#tasks/}
      REPLY=tasks/${REPLY%%/*}/
      ;;
    tasks/*) REPLY=$1 ;;
    */*) REPLY=${1%%/*}/ ;;
    *) REPLY=$1 ;;
  esac
}

# Commit the staged records <path>... group by group (record_group), the ledger's first, then the
# rest in name order, each alone as "<message> <group>", under the caller's lock (commit_records).
# Says "team home: committed <sha> <message> <group>" for each group committed but the last, which
# RECORDS_COMMITTED holds, in commit_records' form, for its push line (empty when none was
# committed); a group that fails is one line on stderr naming it and the hook's first line, stays
# staged and uncommitted, and makes it return 1: records_commit_groups <message> <path>...
records_commit_groups() {
  local message=$1 group path rc=0
  local -a groups paths
  RECORDS_COMMITTED=''
  mapfile -t groups < <(for path in "${@:2}"; do record_group "$path" && printf '%s\n' "$REPLY"; done |
    LC_ALL=C sort -u | awk '$0 == "ledger" { print; next } { rest[++n] = $0 } END { for (i = 1; i <= n; i++) print rest[i] }')
  for group in "${groups[@]}"; do
    paths=()
    for path in "${@:2}"; do
      record_group "$path"
      [[ $REPLY != "$group" ]] || paths+=("$path")
    done
    if records_commit "$message $group" "${paths[@]}"; then
      [[ -z $RECORDS_COMMITTED ]] || echo "team home: $RECORDS_COMMITTED"
      RECORDS_COMMITTED="committed $(git -C "$TEAM_HOME" rev-parse --short HEAD) $message $group"
    else
      echo "${0##*/}: team home: cannot commit $group: $RECORDS_WHY" >&2
      rc=1
    fi
  done
  return "$rc"
}

# The local paths in the way of moving <checkout> from HEAD to <commit>: changed there and here
# (staged, unstaged or untracked), on one line: in_the_way <checkout> <commit>
in_the_way() {
  local their_paths=()
  mapfile -d '' -t their_paths < <(git -C "$1" diff -z --name-only --no-renames HEAD "$2")
  ((${#their_paths[@]})) || return 0
  git -C "$1" -c core.quotePath=false status --porcelain --untracked-files=all -- "${their_paths[@]}" | cut -c4- | paste -sd ' '
}

_ff_merge() {
  git -C "$1" merge -q --ff-only "$2"
}

# Fast-forward <branch>, the branch checked out in <checkout>, to origin's: fetch it, then move
# the branch, index and working tree, local changes that are not in the way staying as they are.
# FF_RESULT says what it did: "<branch> fast-forwarded to <sha>" or "<branch> is up to date at
# <sha>" (also when it is ahead of origin's, FF_AHEAD then counting the commits origin's lacks). On
# failure FF_REASON says why, and it returns 75 when origin cannot be fetched, 1 when origin has no
# <branch>, the branch has diverged from origin's or local changes are in the way. With --check it
# fetches and checks the same, but moves nothing: FF_RESULT is then "<branch> can fast-forward to
# <sha>" where it would have moved. The fetch goes through origin_git, so NET_ERR must name a file.
# FF_MOVE, when set, names the function that moves the checkout in place of git merge --ff-only, run
# as <function> <checkout> <commit> (follow_code's, bin/lib/code-follow.sh):
# fast_forward <checkout> <branch> [--check]
# shellcheck disable=SC2034 # FF_RESULT, FF_REASON and FF_AHEAD are the caller's to read
fast_forward() {
  local checkout=$1 branch=$2 check=${3:-} theirs way rc=0
  FF_RESULT='' FF_REASON='' FF_AHEAD=0
  fetch_locked --stderr "$NET_ERR" "$checkout" origin_git -C "$checkout" fetch -q --no-write-fetch-head origin "+refs/heads/$branch:refs/remotes/origin/$branch" || rc=$?
  if ((rc)) && grep -q "couldn't find remote ref" "$NET_ERR"; then
    FF_REASON="origin has no $branch"
    return 1
  elif ((rc)); then
    FF_REASON="cannot fetch $branch: $(origin_reason "$rc")"
    return 75
  fi
  theirs=$(git -C "$checkout" rev-parse "refs/remotes/origin/$branch")
  if git -C "$checkout" merge-base --is-ancestor "$theirs" HEAD; then
    FF_RESULT="$branch is up to date at $(git -C "$checkout" rev-parse --short=7 HEAD)"
    FF_AHEAD=$(git -C "$checkout" rev-list --count "$theirs..HEAD")
    return 0
  fi
  if ! git -C "$checkout" merge-base --is-ancestor HEAD "$theirs"; then
    FF_REASON="$branch has diverged from origin's"
    return 1
  fi
  git -C "$checkout" update-index -q --refresh || true
  way=$(in_the_way "$checkout" "$theirs")
  if [[ -n $way ]]; then
    FF_REASON="local changes to $way are in the way"
    return 1
  fi
  if [[ -n $check ]]; then
    FF_RESULT="$branch can fast-forward to ${theirs:0:7}"
    return 0
  fi
  if ! "${FF_MOVE:-_ff_merge}" "$checkout" "$theirs" >/dev/null 2>"$NET_ERR"; then
    FF_REASON=$(grep -m1 . "$NET_ERR" | sed -E 's/^(fatal|error): //')
    return 1
  fi
  FF_RESULT="$branch fast-forwarded to ${theirs:0:7}"
}

# Bring <checkout> level with origin's <base> (fast_forward) when it is on <base>, has no local
# changes to tracked files and has no commits origin's lacks, untracked files aside unless in the
# way. FF_RESULT then says what it did; else it returns 1, moving nothing, with the reason in
# FOLLOW_REASON ("it is on <branch>, not <base>", "it has local changes to <paths>", "<base> has
# <n> commits origin's lacks", or fast_forward's). NET_ERR must name a file:
# follow_base <checkout> <base>
# shellcheck disable=SC2034 # FOLLOW_REASON is the caller's to read
follow_base() {
  local on changes s
  FOLLOW_REASON=''
  if ! on=$(git -C "$1" symbolic-ref -q --short HEAD); then
    FOLLOW_REASON="it is on a detached HEAD, not $2"
  elif [[ $on != "$2" ]]; then
    FOLLOW_REASON="it is on $on, not $2"
  elif changes=$(git -C "$1" -c core.quotePath=false status --porcelain --untracked-files=no | cut -c4- | paste -sd ' ') &&
    [[ -n $changes ]]; then
    FOLLOW_REASON="it has local changes to $changes"
  elif ! fast_forward "$1" "$2"; then
    FOLLOW_REASON=$FF_REASON
  elif ((FF_AHEAD)); then
    s=s
    ((FF_AHEAD > 1)) || s=''
    FOLLOW_REASON="$2 has $FF_AHEAD commit$s origin's lacks"
  fi
  [[ -z $FOLLOW_REASON ]]
}

# Replay the commits on the team home's <branch> that origin's lacks onto origin's, moving the
# branch, index and working tree as a branch switch would (commit_records); fails with the reason
# in REPLAY_REASON. Two cases rebuild nothing: origin's tip is already in the branch, so the push
# that was refused only needs trying again (REPLAY_DONE is then empty, else "1"), and a commit
# whose change origin already holds under another id (the same patch, as git cherry compares)
# is left out, so a branch that split from origin's that way is moved onto origin's. The commits
# are built outside the ledger's lock, so inside it the branch head is read again, and one that
# moved meanwhile (another script's commit) is refused, moving nothing: the next push replays it
# with that commit.
replay_records() {
  local branch=$1 base old onto commit tree conflicts way rc=0
  local -a replayed replay_author
  REPLAY_DONE=''
  fetch_locked --stderr "$NET_ERR" "$TEAM_HOME" origin_git -C "$TEAM_HOME" fetch -q origin "refs/heads/$branch:refs/remotes/origin/$branch" || rc=$?
  if ((rc)); then
    REPLAY_REASON="cannot fetch it: $(origin_reason "$rc")"
    return 1
  fi
  base=$(git -C "$TEAM_HOME" rev-parse "refs/remotes/origin/$branch")
  old=$(git -C "$TEAM_HOME" rev-parse HEAD)
  if git -C "$TEAM_HOME" merge-base --is-ancestor "$base" "$old"; then
    return 0
  fi
  REPLAY_DONE=1
  if [[ -n $(git -C "$TEAM_HOME" rev-list --merges "$base..$old") ]]; then
    REPLAY_REASON="a merge commit is among them"
    return 1
  fi
  mapfile -t replayed < <(git -C "$TEAM_HOME" rev-list --reverse --right-only --cherry-pick "$base...$old")
  onto=$base
  for commit in "${replayed[@]}"; do
    rc=0
    tree=$(git -C "$TEAM_HOME" merge-tree --write-tree --name-only --no-messages --merge-base="$commit^" "$onto" "$commit") || rc=$?
    if ((rc)); then
      conflicts=$(tail -n +2 <<<"$tree" | paste -sd ' ')
      REPLAY_REASON="a conflict in ${conflicts:-what $(git -C "$TEAM_HOME" rev-parse --short "$commit") changes}"
      return 1
    fi
    mapfile -t replay_author < <(git -C "$TEAM_HOME" log -1 --format='%an%n%ae%n%aI' "$commit")
    onto=$(git -C "$TEAM_HOME" log -1 --format=%B "$commit" |
      GIT_AUTHOR_NAME=${replay_author[0]} GIT_AUTHOR_EMAIL=${replay_author[1]} GIT_AUTHOR_DATE=${replay_author[2]} \
        git -C "$TEAM_HOME" commit-tree "$tree" -p "$onto" -F -)
  done
  {
    flock -x 9
    if [[ $(git -C "$TEAM_HOME" rev-parse HEAD) != "$old" ]]; then
      REPLAY_REASON="the branch moved meanwhile; the next push replays it"
      return 1
    fi
    git -C "$TEAM_HOME" update-index -q --refresh || true
    way=$(in_the_way "$TEAM_HOME" "$onto")
    if [[ -n $way ]]; then
      REPLAY_REASON="local changes to $way are in the way"
      return 1
    fi
    if ! git -C "$TEAM_HOME" read-tree -m -u HEAD "$onto" 2>"$NET_ERR"; then
      REPLAY_REASON="moving the working tree failed: $(grep -m1 . "$NET_ERR" | sed -E 's/^(fatal|error): //')"
      return 1
    fi
    if ! git -C "$TEAM_HOME" update-ref -m "${0##*/}: replayed onto origin/$branch" "refs/heads/$branch" "$onto" "$old" 2>"$NET_ERR"; then
      REPLAY_REASON="moving the branch failed: $(grep -m1 . "$NET_ERR" | sed -E 's/^(fatal|error): //')"
      # The working tree goes back to the branch it stayed on.
      git -C "$TEAM_HOME" read-tree -m -u "$onto" "$old" 2>/dev/null || true
      return 1
    fi
  } 9>>"$TEAM_HOME/ledger.jsonl.lock"
}

# The agent attribution lines no commit message may carry, one case-insensitive ERE over whole
# lines: a Co-Authored-By naming Claude, Anthropic or an anthropic.com address (human co-authors
# stay), a Claude-Session trailer, and the "Generated with Claude Code" line with or without its
# emoji and link, and the statistics Claude Code adds after it in a pull request's line, "(42%
# 3-shotted by <model>, 2 memories recalled)", whose model name may hold a parenthesis.
ATTRIBUTION_RE='^[[:space:]]*(co-authored-by:(.*[^[:alnum:]])?(claude|anthropic)([^[:alnum:]].*)?|claude-session:.*|(🤖[[:space:]]*)?generated with (claude code|\[claude code\])([[:space:]]*\([^)]*\))?([[:space:]]*\([0-9]+% [0-9]+-shotted by .*\))?\.?)[[:space:]]*$'

# Messages are matched as bytes (LC_ALL=C), so one in another encoding is read whole, never as
# binary; a grep that fails (exit 2) fails the caller.
# The attribution lines of the message on stdin, nothing when it has none.
attribution_lines() {
  LC_ALL=C grep -aEi -- "$ATTRIBUTION_RE" || (($? == 1))
}

# The message on stdin without its attribution lines and the blank lines that leaves at its end.
strip_attribution() {
  { LC_ALL=C grep -aEiv -- "$ATTRIBUTION_RE" || (($? == 1)); } |
    LC_ALL=C awk '{ line[NR] = $0 } END { n = NR; while (n > 0 && line[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print line[i] }'
}

# A template's text with each {{key}} filled from the JSON object <values>, in one pass, so a
# value is never read for placeholders itself; a key with no value stays as it is:
# render_template <text> '<values>'
render_template() {
  # The values by a file: a brief's list of changed paths can pass what one argument holds.
  jq -nr --arg text "$1" --slurpfile values <(printf '%s' "$2") \
    '$text | gsub("\\{\\{(?<key>[a-z][a-z0-9_]*)\\}\\}"; $values[0][.key] // "{{\(.key)}}")'
}

# The team's Discord channels, read from bin/lib/discord-channels, the one place they are named
# (door-discord reads it too), with builtins, since every script sources this library; each has
# its override, TEAM_<NAME>_CHANNEL, as that file's header says. A missing or unreadable file
# leaves every one unset, which the scripts that need one refuse as none set.
declare -A _team_channels=()
if [[ -r $TEAM_LIB/discord-channels ]]; then
  while IFS= read -r _team_channel_line || [[ -n $_team_channel_line ]]; do
    if [[ $_team_channel_line =~ ^(coordinator|interview|topic|assistant)=([0-9]+)$ ]]; then
      _team_channels[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
    fi
  done <"$TEAM_LIB/discord-channels"
fi

# The Discord channel #coordinator, under which every task's thread is opened.
# shellcheck disable=SC2034 # read by the scripts that source this library
COORDINATOR_CHANNEL=${TEAM_COORDINATOR_CHANNEL:-${_team_channels[coordinator]:-}}

# The most seconds before an ops launch that Daniel's message asking for it may have been sent, by
# the time in its id: team-worker refuses an older one.
# shellcheck disable=SC2034 # read by the scripts that source this library
OPS_REQUEST_MAX_AGE=3600

# The Discord channel under which each interviewed task's interview thread is opened: Daniel's,
# kept out of the plugin's access.json groups, so the plugin delivers none of its messages to the
# coordinator (it keys a thread on its parent). TEAM_INTERVIEW_CHANNEL overrides it, an empty one
# included, which the scripts refuse as none set.
# shellcheck disable=SC2034 # read by the scripts that source this library
INTERVIEW_CHANNEL=${TEAM_INTERVIEW_CHANNEL-${_team_channels[interview]:-}}

# The Discord channel under which each topic task's thread is opened (team-thread T<n>
# --interview), bin/lib/discord-channels' topic line. TEAM_TOPIC_CHANNEL overrides it, an empty
# one included, which team-thread refuses as none set.
# shellcheck disable=SC2034 # read by the scripts that source this library
TOPIC_CHANNEL=${TEAM_TOPIC_CHANNEL-${_team_channels[topic]:-}}

# The most seconds before a topic's open that Daniel's message asking for it may have been sent, by
# the time in its id: team-open refuses an older one.
# shellcheck disable=SC2034 # read by the scripts that source this library
TOPIC_REQUEST_MAX_AGE=3600

# The most topic tasks open at once: team-open refuses another while that many are open.
# shellcheck disable=SC2034 # read by the scripts that source this library
TOPIC_MAX_OPEN=2

# The Discord channel #assistant, the one the assistant session (claude-assistant) hears, with
# the threads it opens under it: kept out of the coordinator's access.json groups, so the
# coordinator never hears it. TEAM_ASSISTANT_CHANNEL overrides it, an empty one included, which
# the scripts that need it refuse as none set, naming the variable.
# shellcheck disable=SC2034 # read by the scripts that source this library
ASSISTANT_CHANNEL=${TEAM_ASSISTANT_CHANNEL-${_team_channels[assistant]:-}}
unset _team_channels _team_channel_line

# Print the type of the image whose bytes are on stdin, by its first 16, png, jpeg, gif, webp, bmp,
# tiff, ico or heif, or nothing: the images the data rules refuse (data-check) and the archive
# leaves out (archive_left_out), whatever a file's name, which image_type below narrows to those a
# worker may post. It starts no process and reads nothing past those 16: image_magic <bytes
image_magic() {
  # Under LC_ALL=C a character is a byte. An empty one is a zero byte, which ends a read here, and
  # printf may give one of 128 or over as a negative number, whose last two digits are the byte's.
  local LC_ALL=C hex='' byte
  while ((${#hex} < 32)) && IFS= read -r -d '' -n 1 byte; do
    if [[ -z $byte ]]; then byte=00; else printf -v byte '%02x' "'$byte"; fi
    hex+=${byte: -2}
  done
  case $hex in
    89504e47*) echo png ;;
    ffd8ff*) echo jpeg ;;
    474946383*) echo gif ;;
    52494646????????57454250*) echo webp ;;
    424d*) echo bmp ;;
    49492a00* | 4d4d002a*) echo tiff ;;
    00000100*) echo ico ;;
    ????????66747970*) echo heif ;;
  esac
}

# Print the type of the image <file> holds by its first bytes, png, jpeg, gif or webp, the images a
# post may carry, or nothing: image_type <file>
image_type() {
  local hex
  hex=$(head -c 12 -- "$1" | od -An -tx1 | tr -d ' \n')
  case $hex in
    89504e470d0a1a0a*) echo png ;;
    ffd8ff*) echo jpeg ;;
    474946383761* | 474946383961*) echo gif ;;
    52494646????????57454250*) echo webp ;;
  esac
}

# Print the Discord bot token from ~/.claude/channels/discord/.env, or fail with nothing printed.
# Callers keep it in a variable or test for it (discord_token >/dev/null); never print it.
discord_token() {
  local token='' line file=$HOME/.claude/channels/discord/.env
  # Every DISCORD_BOT_TOKEN= line's value, a line each, read with builtins: it runs on every
  # Discord call.
  if [[ -f $file && -r $file ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      [[ $line != DISCORD_BOT_TOKEN=* ]] || token+=${line#DISCORD_BOT_TOKEN=}$'\n'
    done <"$file"
  fi
  while [[ $token == *$'\n' ]]; do token=${token%$'\n'}; done
  [[ -n $token ]] || return 1
  printf '%s\n' "$token"
}

# Call the Discord API with the bot token: discord_api <path under /api/v10/> [curl options...]
# The token reaches curl on stdin (-H @-), so it never shows in a process list. Prints the
# response; fails with curl's reason on stderr, or with "no DISCORD_BOT_TOKEN ..." without one.
discord_api() {
  local token
  token=$(discord_token) || {
    echo "no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env" >&2
    return 1
  }
  # curl reads no config of the user's (-q, its first argument), so no ~/.curlrc can trace, proxy
  # or add to the call.
  curl -q -fsS -H @- "${@:2}" "https://discord.com/api/v10/$1" <<<"Authorization: Bot $token"
}

# Print the channel and message ids of a Discord message link,
# https://discord.com/channels/<guild>/<channel>/<message>, as "<channel> <message>", or fail
# printing nothing: discord_link <link>
discord_link() {
  [[ $1 =~ ^https://discord\.com/channels/[1-9][0-9]{0,18}/([1-9][0-9]{0,18})/([1-9][0-9]{0,18})$ ]] || return 1
  echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
}

# Read Daniel's word: message <id> of word kind <kind>, through team word read, which has teamd read
# it back through the door (door-discord's read-source) and run its verifier for the kind, whose
# table (team_model::verify) lists the places each kind counts in; so a decision of theirs is read
# from Discord, never taken on a model's word, and no script reads a word back with the bot token.
# <task> (T<n>, or "" for none) gives the task's conversations as places; --since <time or message
# id> refuses a message sent before it; each <place> is a name ending in its channel id, as
# "#coordinator 1562...", where the door reads. Prints {place, channel, who: "<username> (<author
# id>)", message: {id, content, created}}; fails with the verifier's one reason on stderr, exit 1
# refused and 75 when teamd or the door cannot read it.
# daniel_message <message id> <kind> <task or ""> [--since <time or message id>] [<place>...]
daniel_message() {
  local message=$1 kind=$2 task=$3 arguments=()
  shift 3
  [[ -z $task ]] || arguments+=(--task "$task")
  if [[ ${1:-} == --since ]]; then
    arguments+=(--since "$2")
    shift 2
  fi
  for place in "$@"; do arguments+=(--place "$place"); done
  TEAM_HOME=$TEAM_HOME "$TEAM_LIB/../team" word read "$message" --kind "$kind" "${arguments[@]}"
}
# The assistant's thread list: the ids of the threads under #assistant found so far, one per
# line, appended by the assistant's Discord guard, team-assistant thread and assistant_place
# (assistant_thread_keep), and named by the start digest's catch-up step. It is trusted by
# nothing: an id there grants no Discord call, since the guard reads Discord at every call.
# shellcheck disable=SC2034 # read by the scripts that source this library
ASSISTANT_THREADS=$HOME/.local/state/agent-team/assistant-threads

# Succeed when <channel>, Discord's channel object as JSON, is a thread (type 10, 11 or 12)
# whose parent_id is #assistant (ASSISTANT_CHANNEL), the one rule of a thread of the
# assistant's: assistant_thread_of <channel JSON>
assistant_thread_of() {
  [[ -n $ASSISTANT_CHANNEL ]] &&
    jq -e --arg parent "$ASSISTANT_CHANNEL" 'type == "object" and ([.type] | inside([10, 11, 12]))
      and ((.parent_id // "") | tostring) == $parent' >/dev/null 2>&1 <<<"$1"
}

# Add thread <id> to the thread list (ASSISTANT_THREADS) unless it is there: assistant_thread_keep
# <id>
assistant_thread_keep() {
  grep -qxF -- "$1" "$ASSISTANT_THREADS" 2>/dev/null && return 0
  mkdir -p "${ASSISTANT_THREADS%/*}" && echo "$1" >>"$ASSISTANT_THREADS"
}

# The daniel_message place of the Discord channel <id> when it is #assistant (ASSISTANT_CHANNEL),
# "#assistant <id>", or a thread under it (assistant_thread_of), "the #assistant thread <id>",
# read from Discord (discord_api GET channels/<id>) every time, so Daniel's word is held to the
# assistant's channel by Discord's answer alone, never by a file; a thread found so is added to
# the thread list (assistant_thread_keep). Fails with the one reason on stderr: no channel is
# set (TEAM_ASSISTANT_CHANNEL empty), the channel cannot be read, or it is neither.
# team-assistant holds Daniel's word to it: assistant_place <id>
assistant_place() {
  local channel=$1 reply error
  [[ -n $ASSISTANT_CHANNEL ]] || {
    echo "no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so Daniel's word cannot be held to #assistant" >&2
    return 1
  }
  if [[ $channel == "$ASSISTANT_CHANNEL" ]]; then
    echo "#assistant $channel"
    return 0
  fi
  error=$(team_mktemp)
  if ! reply=$(discord_api "channels/$channel" 2>"$error"); then
    echo "channel $channel cannot be read from Discord, so it is not known to be under #assistant ($ASSISTANT_CHANNEL): $(grep -m1 . "$error" || echo "no reason given")" >&2
    team_tmp_rm "$error"
    return 1
  fi
  team_tmp_rm "$error"
  assistant_thread_of "$reply" || {
    echo "channel $channel is neither #assistant ($ASSISTANT_CHANNEL) nor a thread under it, so Daniel's word there is not for the assistant" >&2
    return 1
  }
  assistant_thread_keep "$channel"
  echo "the #assistant thread $channel"
}

# The task whose interview-conversation event names the Discord channel <id>, the latest such, or
# nothing when none does: interview_thread_task <id>
interview_thread_task() {
  [[ ! -e $TEAM_HOME/ledger.jsonl ]] ||
    ledger_jq '[inputs | fromjson? | select(type == "object") | wire_upcast | select(.event == "interview-conversation"
      and ((.conversation | door_id // "") | tostring) == $id) | .task] | last // empty' -nrR --arg id "$1" "$TEAM_HOME/ledger.jsonl"
}

# The daniel_message place of the Discord channel <id> when it is a topic's thread: the latest
# interview-conversation of a topic task (its latest opened's path topic) that is open, and, read
# from Discord (GET channels/<id>) every time, a thread (type 10, 11 or 12) whose parent is the
# topic channel (TOPIC_CHANNEL); "the topic thread <id> of T<n>". With --closed, a closed topic's
# latest thread is taken too, for a word read again after it was taken (team-assistant show). Fails
# with the one reason on stderr: no task's interview-conversation names it, its task is no topic, it
# is an earlier thread of the topic, the topic is closed, no topic channel is set
# (TEAM_TOPIC_CHANNEL empty), or Discord cannot read it or puts it elsewhere. assistant_place keeps
# its own rule;
# team-assistant holds Daniel's word to either: topic_place <id> [--closed]
topic_place() {
  local channel=$1 closed=${2:-} task path topic latest status reply error
  task=$(interview_thread_task "$channel")
  [[ -n $task ]] || {
    echo "channel $channel is the interview thread of no task in the ledger, so it is no topic's thread" >&2
    return 1
  }
  json_vars --ledger path='map(select(.event == "opened")) | last | .path // ""' topic='is_topic' \
    latest='map(select(.event == "interview-conversation")) | last | .conversation | door_id | tostring' \
    status='task_status' <<<"$(task_event_array "$task")"
  [[ $topic == true ]] || {
    echo "channel $channel is the interview thread of $task, a ${path:-unopened} task, not a topic's, so Daniel's word there is not for the assistant" >&2
    return 1
  }
  [[ $latest == "$channel" ]] || {
    echo "channel $channel is an earlier thread of the topic $task, whose thread is $latest now, so Daniel's word there is not for the assistant" >&2
    return 1
  }
  [[ $status == open || ($status == closed && $closed == --closed) ]] || {
    echo "the topic $task is $status, so its thread $channel takes no word of Daniel's" >&2
    return 1
  }
  [[ -n $TOPIC_CHANNEL ]] || {
    echo "no topic channel is set (TEAM_TOPIC_CHANNEL is empty), so channel $channel cannot be held to $task's topic thread" >&2
    return 1
  }
  error=$(team_mktemp)
  if ! reply=$(discord_api "channels/$channel" 2>"$error"); then
    echo "channel $channel cannot be read from Discord, so it is not known to be under the topic channel ($TOPIC_CHANNEL): $(grep -m1 . "$error" || echo "no reason given")" >&2
    team_tmp_rm "$error"
    return 1
  fi
  team_tmp_rm "$error"
  jq -e --arg parent "$TOPIC_CHANNEL" 'type == "object" and ([.type] | inside([10, 11, 12]))
    and ((.parent_id // "") | tostring) == $parent' >/dev/null 2>&1 <<<"$reply" || {
    echo "channel $channel is not a thread under the topic channel ($TOPIC_CHANNEL), as Discord reads it, so it is not $task's topic thread" >&2
    return 1
  }
  echo "the topic thread $channel of $task"
}

# Read Discord message <message> as Daniel's yes to <task>'s script ask <id> (daniel_message, kind
# script-yes): sent after the latest asked of <id> in <events> (the task's events, one JSON array),
# that is after its question's message (the asked's message, which team ask logs), else no earlier
# than the asked's ts; Daniel's, in the task's conversation, else #coordinator, and never edited.
# Prints daniel_message's {place, channel, who, message}, the text being .message.content; fails
# with the one reason on stderr. team-run-approved holds an answer to it (teamd's answer verb, team
# answer, holds one in crates/teamd/src/asks.rs): answer_message <task> <id> <message> <events>
answer_message() {
  local task=$1 id=$2 message=$3 events=$4 since
  since=$(jq -r --arg id "$id" 'map(select(.event == "asked" and .id == $id)) | last
    | ((.message | if type == "object" then .id else . end | strings | select(test("^[1-9][0-9]{0,18}$"))) // .ts // empty)' <<<"$events") ||
    return 1
  daniel_message "$message" script-yes "$task" ${since:+--since "$since"}
}

# The project registry, through team project (crates/team-cli), the binary team_cli_path names, run
# as one process with no launcher between: team_project [<arguments>...] team project refuses a
# broken registry itself, with every problem on stderr; with no team binary and none to build, this
# fails with team_cli_path's one line.
team_project() {
  local cli
  cli=$(team_cli_path) || return 1
  TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB "$cli" project "$@"
}

# The model config, through team models (crates/team-cli), run as team_project runs team project:
# team_models [<arguments>...]
#
# team models names the file's own problems itself, each on stderr as "models.toml: ..."; with no
# team binary and none to build, this fails with team_cli_path's one line.
team_models() {
  local cli
  cli=$(team_cli_path) || return 1
  TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB "$cli" models "$@"
}

# Daniel's zone, the IANA name team zone --name (crates/team-cli) prints, once per process: the
# name on stdout, and in DANIEL_ZONE, which a later call prints without asking again. A script's
# Daniel-facing time is TZ=$(daniel_zone) date ...; $(...) is a subshell, so a script that wants
# the answer kept, or DANIEL_ZONE_FALLBACK, calls daniel_zone >/dev/null once itself first.
# daniel_zone [<seconds>]
# Gives UTC and sets DANIEL_ZONE_FALLBACK to 1 when the zone cannot be read: no team binary, team
# zone refusing a zone.json that breaks a rule, or an old team with no zone command. With no
# zone.json and no digest zone it is UTC and no fallback (nothing is wrong). With <seconds> (a
# status line, a hook) a missing or stale team is never built, the wait for a build lock is at most
# <seconds>, and the call itself is bounded to 2 seconds, so it never holds its caller up.
daniel_zone() {
  if [[ -n ${DANIEL_ZONE:-} ]]; then
    printf '%s\n' "$DANIEL_ZONE"
    return 0
  fi
  local cli zone zone_bound=()
  [[ -z ${1:-} ]] || zone_bound=(bounded 2)
  # shellcheck disable=SC2034 # read by the script that sourced this library
  DANIEL_ZONE_FALLBACK=''
  if cli=$(team_cli_path ${1:+"$1"} 2>/dev/null) &&
    zone=$(TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB "${zone_bound[@]}" "$cli" zone --name 2>/dev/null) &&
    [[ -n $zone ]]; then
    DANIEL_ZONE=$zone
  else
    # shellcheck disable=SC2034 # read by the script that sourced this library
    DANIEL_ZONE=UTC DANIEL_ZONE_FALLBACK=1
  fi
  printf '%s\n' "$DANIEL_ZONE"
}

# A time as hours and minutes in Daniel's zone, with " UTC" after it when the zone fell back to UTC
# (daniel_zone): daniel_clock <time, as date -d reads it: a UTC time, "@<epoch seconds>">
# Fails, printing nothing, when date cannot read <time>. In a $(...) it asks daniel_zone again
# unless the script primed it with daniel_zone >/dev/null.
daniel_clock() {
  local clock_text
  daniel_zone >/dev/null
  clock_text=$(TZ=$DANIEL_ZONE date -d "$1" +%H:%M 2>/dev/null) || return 1
  printf '%s%s\n' "$clock_text" "${DANIEL_ZONE_FALLBACK:+ UTC}"
}

# Daniel's zone for a script that cannot run on the fallback (the digest, the nightly suite's
# window): daniel_zone_strict, called directly and never in $(...), which would lose what it sets.
# On success it sets DANIEL_ZONE to the true zone and returns 0, printing nothing. When the zone
# cannot be read it sets DANIEL_ZONE_WHY to one line naming team zone's own failure, "team zone:
# zone.json: zone: ...", the first line of its stderr, or team_cli_path's line when there is no
# team binary, and returns 1; the caller refuses with that line and never runs on UTC.
daniel_zone_strict() {
  local cli why
  daniel_zone '' >/dev/null
  DANIEL_ZONE_WHY=''
  [[ -n ${DANIEL_ZONE_FALLBACK:-} ]] || return 0
  if cli=$(team_cli_path 2>&1); then
    why=$(TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB "$cli" zone --name 2>&1 >/dev/null) || true
  else
    why=$cli
  fi
  why=${why%%$'\n'*}
  [[ -n $why ]] || why="team zone: gave no zone"
  [[ $why == "team zone: "* ]] || why="team zone: $why"
  # shellcheck disable=SC2034 # read by the script that sourced this library
  DANIEL_ZONE_WHY=$why
  return 1
}

# Whether the registered project <name> is the team's own, which never merges on the default
# word whatever the registry says: named agent-team, its primary checkout the code checkout this
# library runs from or, when that checkout is a linked worktree, its main worktree, or its repo,
# in any case, the owner/name of that checkout's origin (an HTTPS or SSH URL, a trailing .git or
# slash aside), each at the end of its moves (bin/lib/repo-moves.json), so the origin and the
# registry may name a moved repo under either owner. Refuses an unknown project: own_project <name>
own_project() {
  local project='' origin
  # agent-team is the team's own by its name, so its entry is never read.
  [[ $1 == agent-team ]] || project=$(team_project "$1") || exit 1
  _own_by_place "$1" "$project" && return 0
  origin=$(_own_origin) || return 1
  ledger_jq '[$origin, .repo | canonical_repo | ascii_downcase] | .[0] == .[1]' \
    -e --arg origin "$origin" <<<"$project" >/dev/null
}

# Whether the registered project <name>, its registry entry <entry> (team project's JSON), is the
# team's own by its name or its path, as own_project says, its repo aside: _own_by_place <name>
# <entry>
_own_by_place() {
  local code=$TEAM_CODE path common
  [[ $1 != agent-team ]] || return 0
  path=$(jq -r .path <<<"$2")
  same_path "$path" "$code" && return 0
  common=$(git -C "$code" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
    [[ ${common##*/} == .git ]] && same_path "$path" "$(dirname "$common")"
}

# The owner/name of the code checkout's origin, as own_project reads it; fails when it has no
# origin or its URL names none: _own_origin
_own_origin() {
  local url
  url=$(git -C "$TEAM_CODE" remote get-url origin 2>/dev/null) || return 1
  url=${url%/} url=${url%.git}
  [[ $url =~ [:/]([^/:]+/[^/:]+)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# The registered projects that are the team's own (own_project) and those whose agent-review the
# reviewer App posts beside them, each in the registry's order, and the reviewer App's id
# (review_app; null while it is off), as one JSON object {projects, listed, app}, which
# merge_gates' readers take as own_in's $own: projects the team's own, listed every other
# project whose repo bin/lib/review-app-repos names (review_app_repo_lines, read only while the App
# is on, matched as own_bar matches it; [] while it is off). The ledger's definitions are compiled
# once, whatever the number of projects, to match every repository.
# Fails, with team project's reasons on stderr, on a registry it cannot read, or naming
# bin/lib/review-app or bin/lib/review-app-repos when it is malformed: own_projects
own_projects() (
  local list project entry rows='' app lines='' origin own
  list=$(team_project --list) || exit 1
  app=$(review_app) || exit 1
  if [[ -n $app ]]; then lines=$(review_app_repo_lines) || exit 1; fi
  # One row a project, {name, entry, own}, own true when its name or path already says so.
  while IFS= read -r project; do
    [[ -n $project ]] || continue
    entry=$(team_project "$project") || exit 1
    own=false
    ! _own_by_place "$project" "$entry" || own=true
    rows+="{\"name\":\"$project\",\"own\":$own,\"entry\":$entry}"$'\n'
  done <<<"$list"
  origin=$(_own_origin) || origin=''
  ledger_jq '($origin | canonical_repo | ascii_downcase) as $origin
      | [$lines | splits("\n") | select(. != "") | canonical_repo] as $repos
      | [inputs | .own = (.own or ($origin != "" and (.entry.repo | canonical_repo | ascii_downcase) == $origin))]
      | {projects: [.[] | select(.own) | .name],
         listed: [.[] | select(.own | not) | select(.entry.repo | app_listed($repos)) | .name],
         app: (if $app == "" then null else $app | tonumber end)}' \
    -nc --arg origin "$origin" --arg lines "$lines" --arg app "${app%% *}" <<<"$rows"
)

# The bar merge_gates holds the registered project <name> to, its $own as JSON: for the team's own
# project (own_project), whatever bin/lib/review-app-repos says, {"own": true, "app":
# <the reviewer App's id, review_app, or null while it is off>}; for any other project whose repo
# that list names while the App is on (review_app_repo_lines, compared at the end of its moves
# and in any case, app_listed in bin/lib/ledger.jq), {"own": false, "app": <the App's id>}; else
# false, the App off included. So app non-null says the App posts the project's agent-review, and
# own that the project is the team's own; {"own": false, "app": null} never occurs. The list is
# read only while the App is on, and then before the team's own project is told apart, so a
# malformed one fails every project's bar alike; the ledger's definitions are compiled only to
# match a project that is not the team's own against a list that names a repository. Fails on an
# unknown project, or naming bin/lib/review-app or bin/lib/review-app-repos when it is malformed:
# own_bar <name>
own_bar() (
  local app lines='' repo
  app=$(review_app) || exit 1
  if [[ -n $app ]]; then lines=$(review_app_repo_lines) || exit 1; fi
  if (own_project "$1"); then
    jq -cn --arg app "${app%% *}" '{own: true, app: (if $app == "" then null else $app | tonumber end)}'
    return
  fi
  repo=$(team_project "$1" repo) || exit 1
  if [[ -n $lines ]]; then
    ledger_jq 'if $repo | app_listed([$lines | splits("\n") | select(. != "") | canonical_repo])
      then {own: false, app: $app} else false end' \
      -cn --arg repo "$repo" --argjson app "${app%% *}" --arg lines "$lines"
    return
  fi
  echo false
)

# The checks of the registered project <name> that no merge waits on, from this checkout's
# bin/lib/advisory-checks: on the team's own project (own_project) each line as a JSON array of
# {workflow, check}, in the file's order, and [] on any other project. Fails on an unknown
# project, or naming the file on stderr when it is missing or holds a line that is neither a
# comment, blank, nor "<workflow file> <check name>": advisory_checks <name>
advisory_checks() (
  local file=$TEAM_LIB/advisory-checks checks
  if ! (own_project "$1"); then
    team_project "$1" >/dev/null || exit 1
    echo '[]'
    return
  fi
  checks=$(jq -Rnc '[inputs | select(test("^\\s*(#|$)") | not)
      | (capture("^(?<workflow>[A-Za-z0-9._-]+\\.ya?ml) (?<check>[^ ].*)$") // error("not <workflow file> <check name>"))]' \
    "$file" 2>/dev/null) || {
    echo "${0##*/}: $file cannot be read as <workflow file> <check name> lines" >&2
    exit 1
  }
  printf '%s\n' "$checks"
)

# The reviewer App, the one GitHub App whose agent-review check run the team's own project merges
# behind: its id and slug, "<id> <slug>" on one line, from this checkout's bin/lib/review-app, a
# committed constant of exactly two lines, id=<a positive whole number> and then slug=<lowercase
# letters, digits and dashes>, never a registry key, since the registry is a record any session
# can edit. Nothing, success, when the file is missing (the App is off); fails, printing nothing
# and naming the file on stderr, when it holds anything else: review_app
review_app() {
  local file=$TEAM_LIB/review-app lines=()
  [[ -e $file ]] || return 0
  if [[ -f $file ]]; then mapfile -t lines <"$file"; fi
  if ((${#lines[@]} != 2)) || [[ ! ${lines[0]} =~ ^id=[1-9][0-9]*$ || ! ${lines[1]} =~ ^slug=[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
    echo "${0##*/}: $file is not one id=<n> line and one slug=<s> line" >&2
    return 1
  fi
  printf '%s %s\n' "${lines[0]#id=}" "${lines[1]#slug=}"
}

# The repositories beside the team's own whose agent-review the reviewer App posts, from this
# checkout's bin/lib/review-app-repos, a committed constant (never a registry key, since the
# registry is a record any session can edit), read only while bin/lib/review-app names the App:
# each line neither blank nor a comment (# after optional spaces) is one <owner>/<name>, printed
# at the end of its moves (canonical_repo), one per line. Nothing, success, when the file is
# missing; fails, printing nothing and naming the file on stderr, on any other line, or when the
# path is not a regular file it can read: review_app_repos
review_app_repos() {
  local lines repos
  lines=$(review_app_repo_lines) || return 1
  [[ -n $lines ]] || return 0
  mapfile -t repos <<<"$lines"
  ledger_jq '$ARGS.positional[] | canonical_repo' -nr --args "${repos[@]}"
}

# The repositories of bin/lib/review-app-repos as review_app_repos reads and refuses them, but each
# as the file writes it, with no jq run, for a caller that compares them at the end of their moves
# itself: review_app_repo_lines
review_app_repo_lines() {
  local file=$TEAM_LIB/review-app-repos lines=() line repos=() bad=1
  [[ -e $file || -L $file ]] || return 0
  if [[ -f $file && -r $file ]] && mapfile -t lines <"$file"; then
    bad=''
    for line in "${lines[@]}"; do
      [[ ! $line =~ ^[[:space:]]*(#|$) ]] || continue
      if [[ ! $line =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]]; then bad=1 && break; fi
      repos+=("$line")
    done
  fi
  if [[ -n $bad ]]; then
    echo "${0##*/}: $file is not one <owner>/<name> line per repository" >&2
    return 1
  fi
  ((${#repos[@]} == 0)) || printf '%s\n' "${repos[@]}"
}

# stdin as base64url with no padding, the encoding of a JWT's parts: base64url
base64url() {
  openssl base64 -A | tr '+/' '-_' | tr -d '='
}

# A JWT the reviewer App <id> authenticates to GitHub with, signed RS256 by the key file <key>,
# issued 60 seconds back (for a clock running ahead of GitHub's) and expiring 9 minutes on, within
# GitHub's 10; the key is read by openssl alone, and the JWT is printed, for the caller to hold in a
# variable and hand only to review_app_api: review_app_jwt <id> <key>
review_app_jwt() {
  local now header payload signature
  now=$(date +%s)
  header=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | base64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$1" | base64url)
  signature=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$2" -binary | base64url) || return 1
  [[ -n $signature ]] || return 1
  printf '%s.%s.%s\n' "$header" "$payload" "$signature"
}

# Call GitHub's REST API as the reviewer App with <bearer>, its JWT or an installation token, which
# goes to curl only on stdin through --config -, from printf, a builtin, so it is in no process's
# arguments and no child's environment; not through gh, which takes a token only from its
# environment or its login. curl reads no config of the user's (-q, its first argument), so no
# ~/.curlrc can trace, proxy or add to the call, and it follows no redirect, so no answer can move
# the call elsewhere: a 301 is an answer like any other. The answer's body is printed, then its
# HTTP status on a line of its own, for the caller to hold in memory, since a token GitHub mints is
# in the body and no file is to hold it; a call curl cannot make fails with curl's exit, its error
# on stderr. <bearer> is refused unless it is the characters a JWT or a token is made of, so no
# answer GitHub gives can add to curl's config:
# review_app_api <method> <path> <bearer> [<JSON body file>]
review_app_api() {
  local args=(-q --silent --show-error --config - --request "$1" --write-out '\n%{http_code}' --max-time 30
    --header 'Accept: application/vnd.github+json' --header 'X-GitHub-Api-Version: 2022-11-28')
  [[ $3 =~ ^[A-Za-z0-9._-]+$ ]] || { echo "the bearer is not a JWT or a token" >&2; return 1; }
  [[ -z ${4:-} ]] || args+=(--header 'Content-Type: application/json' --data-binary "@$4")
  printf 'header = "Authorization: Bearer %s"\n' "$3" | curl "${args[@]}" "https://api.github.com/$2"
}

# The ledger's merge-default-withdrawn, merge-default-restored and merge-breaker-tripped events,
# every task's, as one JSON array (default_events in bin/lib/ledger.jq: each giving back with the
# thread of the task it was logged under), merge_gates' $withdrawals. A run that set
# DEFAULT_EVENTS_FILE to a file of that array has it printed in place of a read; one the environment
# holds is never read: default_events_json
export -n DEFAULT_EVENTS_FILE=''
default_events_json() {
  if [[ -n $DEFAULT_EVENTS_FILE ]]; then
    cat "$DEFAULT_EVENTS_FILE"
    return
  fi
  ledger_read worded 'ledger_events | default_events' -nRc
}

# The project, its repo and the number of a pull request URL, one per line, refusing any URL but
# https://github.com/<owner>/<name>/pull/<n> in a registered project's repo. The URL may name the
# repo under an old owner or the new one (bin/lib/repo-moves.json), and the repo printed is the
# registry's at the end of its moves, so gh and the reviewer App's calls go to the new owner while
# the registry still names the old: registered_pr <url>
registered_pr() {
  local project repo number
  [[ $1 =~ ^https://github\.com/([A-Za-z0-9-]+/[A-Za-z0-9._-]+)/pull/([1-9][0-9]*)$ ]] ||
    usage_error "not a GitHub pull request URL: $1"
  repo=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
  project=$(team_project --find repo "$repo") || exit 1
  [[ -n $project ]] || die "$repo is no registered project's repo"
  project=${project%%$'\n'*}
  repo=$(canonical_repo "$(team_project "$project" repo)") || exit 1
  printf '%s\n' "$project" "$repo" "$number"
}

# A GitHub URL with its repo at the end of its moves (bin/lib/repo-moves.json), anything after it
# as written, and any other text as it is, by ledger.jq's canonical_url: canonical_url <url>
canonical_url() {
  ledger_jq '$url | canonical_url' -nr --arg url "$1"
}

# A repo, <owner>/<name>, at the end of its moves (bin/lib/repo-moves.json), its old names matched
# in any case, and any other repo as given, by ledger.jq's canonical_repo: canonical_repo <repo>
canonical_repo() {
  ledger_jq '$repo | canonical_repo' -nr --arg repo "$1"
}

# The repo a git remote URL names, at the end of its moves (bin/lib/repo-moves.json), else nothing
# for a URL that names no GitHub repo: an HTTPS (https://github.com/<owner>/<name>) or SSH
# (git@github.com:<owner>/<name>, ssh://git@github.com/<owner>/<name>) URL, a trailing .git or
# slash aside, its repo compared in any case, as canonical_repo compares it: origin_repo <url>
origin_repo() {
  local url=${1%/}
  [[ $url =~ ^(https://github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9-]+/[A-Za-z0-9._-]+)$ ]] || return 0
  canonical_repo "${BASH_REMATCH[2]%.git}"
}

# The repo a git remote URL names, at the end of its moves, when that repo moved, else nothing, the
# URL read as origin_repo reads it: moved_origin <url>
moved_origin() {
  local url=${1%/} to
  to=$(origin_repo "$url") || return
  [[ -n $to ]] || return 0
  url=${url%.git}
  [[ ${url,,} == *"/${to,,}" || ${url,,} == *":${to,,}" ]] || printf '%s\n' "$to"
}

# The fix for the origin of the treehouse project <project>, whose registry repo is <repo>:
# treehouse names a pool by a hash of its checkout's origin URL, so a bare set-url sends the next
# lease to a new, empty pool, and the registry's slots stop matching. It names the SOP's check that
# no session runs in a slot, then team-pool-move with the URL team-pool-move takes, <repo> at the
# end of its moves (bin/lib/repo-moves.json): pool_move_fix <project> <repo>
pool_move_fix() {
  printf "move %s's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move %s https://github.com/%s.git\n" \
    "$1" "$1" "$(canonical_repo "$2")"
}

# The URL the team home is cloned from, https://github.com/<repo>.git, its repo the end of the move
# of agent-team-records in bin/lib/repo-moves.json, so no script spells its owner: team_home_url
team_home_url() {
  ledger_jq '[repo_moves[] | select(.from | ascii_downcase | endswith("/agent-team-records")) | .to | canonical_repo][0]
    // error("bin/lib/repo-moves.json has no move of agent-team-records") | "https://github.com/\(.).git"' -nr
}

# Run gh, keeping its JSON in <dir>/<name>: github <dir> <name> <gh arguments...>
# On failure, false with the reason in <dir>/error. "No checks reported" is an empty list, and gh pr
# checks' exit 8 (checks pending) is a success when it printed the list.
github() {
  local dir=$1 name=$2 status=0
  shift 2
  gh "$@" >"$dir/$name" 2>"$dir/$name.stderr" || status=$?
  if [[ $status -eq 8 && $1 == pr && $2 == checks ]] && jq -e 'type == "array"' "$dir/$name" >/dev/null 2>&1; then
    status=0
  elif [[ $status -ne 0 && $1 == pr && $2 == checks ]] && grep -Eq '^no (required )?checks reported' "$dir/$name.stderr"; then
    echo '[]' >"$dir/$name"
    status=0
  fi
  if [[ $status -eq 0 ]] && jq -e . "$dir/$name" >/dev/null 2>&1; then return 0; fi
  {
    printf 'gh %s %s: ' "$1" "$2"
    grep -m1 . "$dir/$name.stderr" || if [[ $status -eq 0 ]]; then echo "not JSON"; else echo "exit $status"; fi
  } >"$dir/error"
  return 1
}

# A base's rules, read from GitHub: its classic protection (branches/<base>), the active rulesets'
# rules (rules/branches/<base>, every page), and the bypass actors of each ruleset whose rules
# require a check or a queue (rulesets/<id>), each read given 30 seconds. A branch GitHub calls
# unprotected (protected false, which a ruleset's rule on it turns true as classic protection does)
# has no rules to read, and none are asked for, since GitHub refuses that read on a private
# repository whose plan has no rulesets. Prints one JSON object, base_rules in bin/lib/ledger.jq
# says its keys (required, strict, queue, classic, bypass and bypass_by); fails printing on stderr
# the call GitHub refused and its first error line, as github does: base_rules <repo> <base>
base_rules() (
  local rules_repo=$1 rules_base=$2 rules_dir rules_id rules_rc rules_ids
  rules_dir=$(team_mktemp -d) || exit 1
  # The subshell's own end removes it, so a caller that runs on keeps none.
  team_exit_trap 'rm -rf "$rules_dir"'
  read_rules() {
    local rules_name=$1 rules_path=$2
    rules_rc=0
    bounded 30 gh api "$rules_path" "${@:3}" >"$rules_dir/$rules_name" 2>"$rules_dir/$rules_name.stderr" </dev/null || rules_rc=$?
    if ((rules_rc == 0)) && jq -e . "$rules_dir/$rules_name" >/dev/null 2>&1; then return 0; fi
    {
      printf 'gh api %s: ' "$rules_path"
      grep -m1 . "$rules_dir/$rules_name.stderr" || if ((rules_rc == 124)); then echo "no answer in 30 seconds"
      elif ((rules_rc == 0)); then echo "not JSON"; else echo "exit $rules_rc"; fi
    } >&2
    return 1
  }
  read_rules branch "repos/$rules_repo/branches/$rules_base" || exit 1
  if jq -e '.protected == false' "$rules_dir/branch" >/dev/null; then
    echo '[]' >"$rules_dir/rules"
  else
    read_rules rules "repos/$rules_repo/rules/branches/$rules_base" --paginate || exit 1
  fi
  rules_ids=$(jq -rs 'add // [] | [.[] | select(.type == "required_status_checks" or .type == "merge_queue")
    | .ruleset_id | numbers] | unique[]' "$rules_dir/rules") || exit 1
  echo '[]' >"$rules_dir/rulesets"
  for rules_id in $rules_ids; do
    read_rules "ruleset-$rules_id" "repos/$rules_repo/rulesets/$rules_id" || exit 1
    jq -c --slurpfile one "$rules_dir/ruleset-$rules_id" '. + $one' "$rules_dir/rulesets" >"$rules_dir/rulesets.next" || exit 1
    mv "$rules_dir/rulesets.next" "$rules_dir/rulesets"
  done
  ledger_jq 'base_rules($rules; $rulesets[0])' -c --slurpfile rules "$rules_dir/rules" --slurpfile rulesets "$rules_dir/rulesets" "$rules_dir/branch"
)

# base_rules, asked once for each repository and base in a run that set BASE_RULES_DIR to a
# directory of its own: the first to ask reads GitHub under a lock there and keeps its output, its
# error and its exit code, which every later one gets, a failure too. The exit code is written last
# and tells a kept answer, so one who asks after a first that was cut short asks GitHub again. With
# no BASE_RULES_DIR, or one it cannot make the lock in, it is base_rules; one the environment holds
# is never read: base_rules_once <repo> <base>
export -n BASE_RULES_DIR=''
base_rules_once() {
  local kept="$1 $2" rules_fd rules_status=0
  # One file name for each repository and base, a base's own slashes written out.
  kept=${kept//%/%25}
  kept=$BASE_RULES_DIR/${kept//\//%2F}
  if [[ -z $BASE_RULES_DIR ]] || ! { exec {rules_fd}>>"$kept.lock"; } 2>/dev/null; then
    base_rules "$1" "$2"
    return
  fi
  flock "$rules_fd"
  if [[ -s $kept.status ]]; then
    rules_status=$(<"$kept.status")
  else
    base_rules "$1" "$2" >"$kept.out" 2>"$kept.err" {rules_fd}>&- || rules_status=$?
    echo "$rules_status" >"$kept.status"
  fi
  exec {rules_fd}>&-
  cat "$kept.out"
  cat "$kept.err" >&2
  return "$rules_status"
}

# The merge of <base ref> into <head>, judged in <checkout> by git merge-tree, which writes its
# objects but changes no ref, worktree or index; the caller has fetched both. A clean merge prints
# its tree's id; a conflict prints the conflicted paths, one per line, and returns 1; any other
# git failure prints git's first error line and returns 2: base_merge <checkout> <head> <base ref>
base_merge() {
  merge_judged "$2" "$3" git -C "$1"
}

# base_merge's reading of git merge-tree, run as <git command>... on the two commits, and its
# output and return: merge_judged <head> <base ref> <git command>...
merge_judged() {
  local judged_ours=$1 judged_theirs=$2 judged_out judged_err judged_rc=0
  shift 2
  judged_err=$(team_mktemp)
  judged_out=$("$@" merge-tree --write-tree --name-only --no-messages "$judged_ours" "$judged_theirs" 2>"$judged_err") || judged_rc=$?
  # A conflict's output starts with the tree; a commit git cannot read exits 1 too, with none.
  if ((judged_rc == 1)) && [[ ! ${judged_out%%$'\n'*} =~ ^[0-9a-f]{40,64}$ ]]; then judged_rc=2; fi
  case $judged_rc in
    0) printf '%s\n' "$judged_out" ;;
    1) sed '1d;/^$/d' <<<"$judged_out" ;;
    *) grep -m1 . "$judged_err" || echo "git merge-tree failed (exit $judged_rc)" ;;
  esac
  team_tmp_rm "$judged_err"
  ((judged_rc <= 1)) || return 2
  return "$judged_rc"
}

# The merge of <base ref> into <head> as the base's host makes it, a merge that runs no merge
# driver of the project's or the user's own, where base_merge runs each one <checkout> registers:
# judged by git merge-tree in a bare repository made for it and removed after, which reads
# <checkout>'s objects (as its alternate), never writes them, and sees no git configuration but its
# own, made from no template directory, so a path whose attribute names such a driver is merged as
# text. It prints and returns as base_merge does, a repository that cannot be made among the
# failures that return 2:
# host_merge <checkout> <head> <base ref>
host_merge() {
  local host_objects host_dir host_rc=0
  local -a host_git=(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG -u GIT_TEMPLATE_DIR -u GIT_ATTR_SOURCE
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 git)
  if ! host_objects=$(git -C "$1" rev-parse --path-format=absolute --git-path objects 2>/dev/null) || [[ ! -d $host_objects ]]; then
    echo "the objects of $1 cannot be found"
    return 2
  fi
  host_dir=$(team_mktemp -d) || return 2
  if "${host_git[@]}" init -q --bare --template= "$host_dir/repo" 2>/dev/null &&
    printf '%s\n' "$host_objects" >"$host_dir/repo/objects/info/alternates"; then
    merge_judged "$2" "$3" "${host_git[@]}" --git-dir="$host_dir/repo" || host_rc=$?
  else
    echo "no repository could be made to merge in"
    host_rc=2
  fi
  team_tmp_rm "$host_dir"
  return "$host_rc"
}

# The circuit breaker's trips (H463): for the candidate commits on stdin, one JSON object per line
# ({sha, date, message}, date the committer date in UTC), a merge-breaker-tripped line with no ts
# for each revert that no merge-breaker-tripped of the ledger names yet. A revert is a commit whose
# message says "This reverts commit <7 to 40 hex>" (breaker_candidates in bin/lib/ledger.jq) of the
# merge commit of an unattended merge of <project> (a merged of approval default, or an older one
# with delegation or carried), or of a commit that merge brought in, that holds the merge commit and
# was made at most 7 days after it.
# <primary> is the project's checkout, holding the commits: a commit or a merge it does not hold
# trips nothing. A revert of two such merges trips once, for the latest. A subshell:
# breaker_trips <primary> <project>
breaker_trips() (
  local primary=$1 project=$2 candidates ledger known_and_merges line kind rest trip_merge task url merged_at
  local sha date at named targets named_prefix full known=''
  local -a trip_merges=()
  local -A merge_made=()
  candidates=$(ledger_jq 'breaker_candidates' -r) || exit 1
  [[ -n $candidates ]] || exit 0
  ledger=$TEAM_HOME/ledger.jsonl
  [[ -e $ledger ]] || ledger=/dev/null
  known_and_merges=$(ledger_jq 'ledger_events | breaker_ledger($project)' -nRr --arg project "$project" <"$ledger") || exit 1
  while read -r kind rest; do
    case $kind in
      known) known+=" $rest" ;;
      merge) trip_merges+=("$rest") ;;
    esac
  done <<<"$known_and_merges"
  while read -r sha date at named; do
    [[ " $known " != *" $sha "* ]] || continue
    targets=()
    for named_prefix in $named; do
      # A prefix naming no commit, or more than one, names nothing.
      if full=$(git -C "$primary" rev-parse --verify --quiet "$named_prefix^{commit}" 2>/dev/null); then targets+=("$full"); fi
    done
    ((${#targets[@]})) || continue
    for line in "${trip_merges[@]}"; do
      read -r trip_merge task url merged_at <<<"$line"
      [[ $trip_merge != "$sha" ]] || continue
      if [[ -z ${merge_made[$trip_merge]+read} ]]; then
        merge_made[$trip_merge]=$(git -C "$primary" log -1 --format=%ct "$trip_merge^{commit}" -- 2>/dev/null) || merge_made[$trip_merge]=''
      fi
      [[ -n ${merge_made[$trip_merge]} ]] || continue
      ((at - merge_made[$trip_merge] <= 7 * 86400)) || continue
      git -C "$primary" merge-base --is-ancestor "$trip_merge" "$sha" 2>/dev/null || continue
      for full in "${targets[@]}"; do
        # The merge commit, or one it brought in: reachable from it and not from its first parent.
        [[ $full == "$trip_merge" ]] || { git -C "$primary" merge-base --is-ancestor "$full" "$trip_merge" 2>/dev/null &&
          ! git -C "$primary" merge-base --is-ancestor "$full" "$trip_merge^1" 2>/dev/null; } || continue
        jq -cn --arg task "$task" --arg scope "$project" --arg url "$url" --arg merge "$trip_merge" --arg merged_at "$merged_at" \
          --arg revert "$sha" --arg reverted_at "$date" '{task: $task, event: "merge-breaker-tripped", scope: $scope,
            url: $url, merge: $merge, merged_at: $merged_at, revert: $revert, reverted_at: $reverted_at}'
        known+=" $sha"
        break 2
      done
    done
  done <<<"$candidates"
)

# Whether <head> adds to <from> only clean merges of the base, judged in <checkout> (the caller has
# fetched both and <base ref>), changing no ref: every commit reachable from <head> but neither
# from <from> nor from <base ref> has exactly two parents, the second an ancestor of <base ref>,
# and the tree git merge-tree gives its parents with no conflict. Fails printing one line naming
# the first commit (oldest first) that is not, and why, that <head> does not hold <from>, or that
# the commits cannot be listed: clean_base_merges <checkout> <from> <head> <base ref>
clean_base_merges() {
  local dir=$1 from=$2 head=$3 base=$4 commits commit parents tree rc
  if ! git -C "$dir" merge-base --is-ancestor "$from" "$head" 2>/dev/null; then
    echo "${head:0:7} does not hold ${from:0:7}"
    return 1
  fi
  if ! commits=$(git -C "$dir" rev-list --reverse "$head" "^$from" "^$base" 2>/dev/null); then
    echo "the commits of ${head:0:7} past ${from:0:7} and $base cannot be listed"
    return 1
  fi
  while IFS= read -r commit; do
    [[ -n $commit ]] || continue
    read -r -a parents <<<"$(git -C "$dir" rev-list --parents -n 1 "$commit")"
    parents=("${parents[@]:1}")
    if ((${#parents[@]} < 2)); then
      echo "${commit:0:7} is a commit of its own"
      return 1
    elif ((${#parents[@]} > 2)); then
      echo "${commit:0:7} merges ${#parents[@]} parents at once, not the base alone"
      return 1
    elif ! git -C "$dir" merge-base --is-ancestor "${parents[1]}" "$base" 2>/dev/null; then
      echo "${commit:0:7} merges ${parents[1]:0:7}, which is not on $base"
      return 1
    fi
    rc=0
    tree=$(base_merge "$dir" "${parents[0]}" "${parents[1]}") || rc=$?
    if ((rc == 1)); then
      echo "${commit:0:7} conflicted when merged"
      return 1
    elif ((rc)); then
      echo "${commit:0:7} cannot be merged again to check it: $tree"
      return 1
    elif [[ $tree != "$(git -C "$dir" rev-parse "$commit^{tree}")" ]]; then
      echo "${commit:0:7} changes more than the merge of its parents"
      return 1
    fi
  done <<<"$commits"
}

# The proof that <sha> is the merge queue's trial commit of PR <number> of <project>, in <repo>:
# the PR's head, as reviewed, merged cleanly onto what is ahead of it in the queue. Reads the PR's
# queue entry from GitHub by GraphQL (given 30 seconds), then fetches <sha> and the PR's head
# into the project's primary checkout, changing no ref, the fetch not given the task's merge lock
# a run under team-land inherits (without_merge_lock). With no problem it prints the PR's head
# and returns 0. Else it prints the first problem, one line, and returns 1: <sha> is not the
# entry's headCommit (or the PR has no entry); the entry is UNMERGEABLE; <sha> has not exactly two
# parents; its second parent is not the PR's head; its first parent does not hold the entry's
# baseCommit; its tree is not the clean merge of its parents as GitHub makes it, with no merge
# driver of the project's own (host_merge); the project's merge_method is not merge, since the proof
# is of a merge commit. An entry or a commit that cannot be read prints why and returns 2:
# queue_commit_problems <project> <repo> <number> <sha>
queue_commit_problems() {
  local queue_project=$1 queue_repo=$2 queue_number=$3 queue_sha=$4 queue_dir queue_rc=0 queue_out
  queue_dir=$(team_mktemp -d) || return 2
  queue_out=$(queue_commit_proof "$queue_dir") || queue_rc=$?
  team_tmp_rm "$queue_dir"
  printf '%s\n' "$queue_out"
  return "$queue_rc"
}

# queue_commit_problems' reading, with its locals and <dir> for its files: queue_commit_proof <dir>
queue_commit_proof() {
  local dir=$1 rc=0 entry state trial base head primary method tree line short=${queue_sha:0:7}
  local -a parents
  # shellcheck disable=SC2016 # the query's variables are GraphQL's
  bounded 30 gh api graphql -f query='query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    headRefOid mergeQueueEntry { state headCommit { oid } baseCommit { oid } } } } }' \
    -f owner="${queue_repo%%/*}" -f name="${queue_repo#*/}" -F number="$queue_number" \
    >"$dir/entry" 2>"$dir/entry.stderr" </dev/null || rc=$?
  if ((rc != 0)) || ! entry=$(jq -ce '.data.repository.pullRequest | objects' "$dir/entry" 2>/dev/null); then
    printf "the merge queue entry of %s#%s cannot be read: gh api graphql: " "$queue_repo" "$queue_number"
    grep -m1 . "$dir/entry.stderr" || if ((rc == 124)); then echo "no answer in 30 seconds"
    elif ((rc == 0)); then echo "no such pull request"; else echo "exit $rc"; fi
    return 2
  fi
  { read -r head && read -r state && read -r trial && read -r base; } < <(jq -r '.headRefOid // "",
    (.mergeQueueEntry | .state // "", .headCommit.oid // "", .baseCommit.oid // "")' <<<"$entry")
  if [[ -z $state ]]; then
    echo "$queue_repo#$queue_number is not in the merge queue"
    return 1
  elif [[ -z $trial ]]; then
    echo "the queue entry of $queue_repo#$queue_number has no trial commit yet, so $short is not it"
    return 1
  elif [[ $trial != "$queue_sha" ]]; then
    echo "$short is not the trial commit of $queue_repo#$queue_number's queue entry, which is ${trial:0:7}"
    return 1
  elif [[ $state == UNMERGEABLE ]]; then
    echo "the queue entry of $queue_repo#$queue_number is UNMERGEABLE"
    return 1
  fi
  if [[ ! $head =~ ^[0-9a-f]{40}$ || ! $base =~ ^[0-9a-f]{40}$ ]]; then
    echo "the merge queue entry of $queue_repo#$queue_number cannot be read: GitHub's answer names no head or no base commit"
    return 2
  fi
  primary=$(team_project "$queue_project" path) || return 2
  if ! without_merge_lock fetch_locked --stderr "$dir/fetch.stderr" "$primary" git -C "$primary" fetch -q origin "$queue_sha" "$head"; then
    printf "the trial commit %s and the head %s cannot be fetched into %s: " "$short" "${head:0:7}" "$primary"
    grep -m1 . "$dir/fetch.stderr" || echo "git fetch failed"
    return 2
  fi
  if ! line=$(git -C "$primary" rev-list --parents -n 1 "$queue_sha" 2>"$dir/parents.stderr"); then
    printf "the parents of the trial commit %s cannot be read in %s: " "$short" "$primary"
    grep -m1 . "$dir/parents.stderr" || echo "git rev-list failed"
    return 2
  fi
  read -r -a parents <<<"$line"
  parents=("${parents[@]:1}")
  if ((${#parents[@]} < 2)); then
    echo "$short is a commit of its own, not a merge of the PR's head"
    return 1
  elif ((${#parents[@]} > 2)); then
    echo "$short merges ${#parents[@]} parents at once, not the PR's head alone"
    return 1
  elif [[ ${parents[1]} != "$head" ]]; then
    echo "$short merges ${parents[1]:0:7}, which is not the PR's head ${head:0:7}"
    return 1
  elif ! git -C "$primary" merge-base --is-ancestor "$base" "${parents[0]}" 2>/dev/null; then
    echo "$short merges the head onto ${parents[0]:0:7}, which does not hold the queue entry's base ${base:0:7}"
    return 1
  fi
  tree=$(host_merge "$primary" "${parents[0]}" "${parents[1]}") || rc=$?
  if ((rc == 1)); then
    echo "$short is no clean merge: ${head:0:7} conflicts with ${parents[0]:0:7}"
    return 1
  elif ((rc != 0)); then
    echo "the merge of ${head:0:7} onto ${parents[0]:0:7} cannot be judged in $primary: $tree"
    return 2
  elif [[ $tree != "$(git -C "$primary" rev-parse "$queue_sha^{tree}")" ]]; then
    echo "$short changes more than the merge of its parents"
    return 1
  fi
  method=$(team_project "$queue_project" merge_method) || return 2
  if [[ $method != merge ]]; then
    echo "$queue_project merges with $method, and a trial commit is proved only for merge"
    return 1
  fi
  printf '%s\n' "$head"
}

# Take a pull request out of its base's merge queue, by its GraphQL node id, with the mutation
# dequeuePullRequest (given 30 seconds): team-merge and team-land do, for a PR whose merge no
# longer holds or whose trial commit agent-review is refused on. Fails with GitHub's reason, one
# line, on stdout: dequeue_pr <pull request node id>
dequeue_pr() {
  local dequeue_rc=0 dequeue_error
  # shellcheck disable=SC2016 # the mutation's variable is GraphQL's
  dequeue_error=$(bounded 30 gh api graphql -f query='mutation($pr: ID!) {
  dequeuePullRequest(input: {id: $pr}) { mergeQueueEntry { id } } }' -f pr="$1" 2>&1 >/dev/null </dev/null) || dequeue_rc=$?
  ((dequeue_rc != 0)) || return 0
  dequeue_error=$(grep -m1 . <<<"$dequeue_error") || dequeue_error="exit $dequeue_rc"
  ((dequeue_rc != 124)) || dequeue_error="no answer in 30 seconds"
  echo "gh api graphql: ${dequeue_error#gh: }"
  return 1
}

# The task of a pull request: the task of the latest pr event naming <url>, both in canonical form
# (a moved repo under its new owner), a trailing slash and the case aside, so a PR logged under
# either owner is found by either's URL; nothing when no pr event names it: pr_task <url>
pr_task() {
  [[ -s $TEAM_HOME/ledger.jsonl ]] || return 0
  ledger_jq '($url | canonical_url | ascii_downcase) as $url | ledger_events
    | [.[] | select(.event == "pr" and (.url | strings | rtrimstr("/") | ascii_downcase) == $url) | .task]
    | last // empty' -rnR --arg url "$1" "$TEAM_HOME/ledger.jsonl"
}

# Why <task>'s ledger holds no review of <sha> with the verdict agent-review's <conclusion> stands
# for (pass for success, findings for failure), else nothing: its latest review of the sha or, for
# a head team-catch-up made, of the head exact_reviewed_head in bin/lib/ledger.jq leads back to,
# each head matched in full, never by a prefix. Fails on events it cannot read:
# review_refusal <task> <sha> <success|failure>
review_refusal() {
  local verdict=findings
  [[ $3 != success ]] || verdict=pass
  task_event_array "$1" | ledger_jq 'exact_reviewed_head($sha) as $reviewed
  | "\($reviewed[:7])\(if exact_head($reviewed; $sha) then "" else " (caught up to \($sha[:7]))" end)" as $named
  | ([.[] | select(.event == "review" and exact_head(.head; $reviewed))] | last) as $review
  | ([.[] | select(.event == "review" and same_head(.head; $reviewed))] | last) as $prefix
  | if $review == null and $prefix != null then
      "\($task)'"'"'s review of \($prefix.head), at \($prefix.ts // "no time"), names its head by a prefix, not in full, so it stands for no full sha"
    elif $review == null then "\($task) logged no review of \($named), so no reviewer'"'"'s verdict is there to post"
    elif $review.verdict != $verdict then
      "\($task)'"'"'s latest review of \($named), at \($review.ts // "no time"), is \($review.verdict), so agent-review on it is \(
        if $review.verdict == "pass" then "success" else "failure" end), not \($conclusion)"
    else empty end' -r --arg sha "$2" --arg task "$1" --arg verdict "$verdict" --arg conclusion "$3"
}

# The pr part of a task's state: its latest pr event joined with GitHub, using <dir> for gh's
# answers (GitHub's view of the PR, its branch and changed-file count among them, in <dir>/view),
# with behind_by, the commits of its base its head lacks, from GitHub's compare of the two (null for
# a PR not open or when the compare cannot be read), changed_files, GitHub's count of its changed
# files, queue, the merge queue of its base's rules (base_rules, kept in <dir>/rules for an open PR,
# or the reason they cannot be read in <dir>/rules.error; null with no queue, for a PR not open or
# when they cannot be read), caught_up, whether the task's latest caught-up event of the PR made the
# live head from the ledger head, and its merge_gates null for task_state_json to fill in. For a
# project whose agent-review the reviewer App posts (own_bar's app not null: the team's own with the
# App on, or one bin/lib/review-app-repos lists), the App's agent-review on the head, read from
# GitHub's agent-review check runs of the head and its combined commit status: review_app, the App's
# id; review_check, success or failure by the App's latest check run whose app.id is the App's and
# whose head_sha is the head (the highest id, a run not completed with success a failure), else
# foreign when a check run of that name by another App or a commit status of that name is on the
# head, else missing; review_check_run, the App's run's id; and review_check_by, what a foreign one
# is ("a check run of App <id> (<slug>)" or "a commit status by <login>"). Else the four are null,
# nothing more read, and agent_review alone says agent-review's state. The checks no merge waits on
# (advisory_checks, but a name required or of the base's rules is never among them) are in none of
# checks' passed, failing and pending but listed under advisory, each {name, bucket}, a key only a
# head with one has: pr_part '<events>' '<pr event>' <dir>
pr_part() {
  local events=$1 pr=$2 dir=$3 url project repo='' number required_checks='[]' facts behind_by=null queue=null base head bar=false
  local advisory='[]' rules_required='[]'
  local review='{"review_app": null, "review_check": null, "review_check_run": null, "review_check_by": null}'
  url=$(jq -r .url <<<"$pr") || return 1
  project=$(jq -r '.project // empty' <<<"$pr") || return 1
  if [[ $url =~ ^https://github\.com/([^/]+/[^/]+)/pull/([0-9]+)/?$ ]]; then
    repo=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
  else
    jq -cn --arg url "$url" '{url: $url, merge_gates: null, error: "not a GitHub pull request URL: \($url)"}'
    return
  fi
  if [[ -z $project ]]; then
    # A legacy pr event names no project: the registered project whose repo is the URL's.
    project=$(team_project --find repo "$repo") || return 1
    project=${project%%$'\n'*}
  fi
  if [[ -n $project ]]; then
    # Under its new owner while the registry still names the old (bin/lib/repo-moves.json), as
    # registered_pr gives it, so gh reads the PR where it is.
    repo=$(team_project "$project" repo) || return 1
    repo=$(canonical_repo "$repo") || return 1
    required_checks=$(team_project "$project" required_checks) || return 1
    bar=$(own_bar "$project") || return 1
    [[ $bar == false ]] || advisory=$(advisory_checks "$project") || return 1
  fi
  facts=$(ledger_jq '{url: $url, number: $number, repo: $repo, project: $project,
      ledger_head: pr_head($url),
      replaced: replaced_by($url),
      caught_up_by: (map(select(.event == "caught-up" and (.url | strings | rtrimstr("/")) == ($url | rtrimstr("/")))) | last),
      merge_approved: any(.[]; .event == "merge-approved" and (.url | strings | rtrimstr("/")) == ($url | rtrimstr("/"))),
      merge_gates: null}' \
    -c --arg url "$url" --argjson number "$number" --arg repo "$repo" \
    --argjson project "$(jq -n --arg p "$project" 'if $p == "" then null else $p end')" <<<"$events") || return 1
  if github "$dir" view pr view "$number" --repo "$repo" --json number,state,baseRefName,headRefOid,headRefName,changedFiles &&
    github "$dir" checks pr checks "$number" --repo "$repo" --json name,bucket,state &&
    github "$dir" required pr checks "$number" --repo "$repo" --required --json name,bucket,state && {
      head=$(jq -r .headRefOid "$dir/view")
      [[ $bar == false ]] || jq -e '.app == null' <<<"$bar" >/dev/null || {
        github "$dir" review_runs api "repos/$repo/commits/$head/check-runs?check_name=agent-review&filter=latest&per_page=100" &&
          github "$dir" review_status api "repos/$repo/commits/$head/status" &&
          review=$(jq -c --argjson app "$(jq .app <<<"$bar")" --arg head "$head" --slurpfile status "$dir/review_status" '
            [.check_runs[]? | select(.name == "agent-review")] as $runs
            | ([$runs[] | select(.app.id == $app and .head_sha == $head)] | max_by(.id)) as $mine
            | ([$runs[] | select(.app.id != $app)] | first) as $other
            | ([$status[0].statuses[]? | select(.context == "agent-review")] | first) as $status
            | {review_app: $app,
               review_check: (if $mine != null then
                   (if $mine.status == "completed" and $mine.conclusion == "success" then "success" else "failure" end)
                 elif $other != null or $status != null then "foreign" else "missing" end),
               review_check_run: ($mine.id // null),
               review_check_by: (if $mine != null then null
                 elif $other != null then "a check run of App \($other.app.id) (\($other.app.slug))"
                 elif $status != null then "a commit status by \($status.creator.login)" else null end)}' \
            "$dir/review_runs") || { echo "gh api: the agent-review check runs of the head cannot be read" >"$dir/error"; false; }
      }
    }; then
    if jq -e '.state == "OPEN"' "$dir/view" >/dev/null; then
      base=$(jq -r .baseRefName "$dir/view")
      if base_rules_once "$repo" "$base" >"$dir/rules" 2>"$dir/rules.error"; then
        queue=$(jq -c .queue "$dir/rules")
        rules_required=$(jq -c '[.required[].context]' "$dir/rules")
        rm -f "$dir/rules.error"
      else
        rm -f "$dir/rules"
      fi
      if github "$dir" compare api "repos/$repo/compare/$base...$head" --jq .behind_by &&
        jq -e 'type == "number"' "$dir/compare" >/dev/null; then
        behind_by=$(<"$dir/compare")
      fi
    fi
    ledger_jq '
      $view[0] as $view | $checks[0] as $checks
      | ($checks | map(.name)) as $present
      | (($required[0] | map(.name)) + $project_required | unique) as $required
      # The checks no merge waits on, never a name anything requires.
      | [$advisory[].check | select(. as $c | ($required + $rules_required) | index([$c]) | not)] as $aside
      | [$checks[] | select(.name | IN($aside[]) | not)] as $counted
      | [$checks[] | select(.name | IN($aside[])) | {name, bucket}] as $set_aside
      | . + {state: ($view.state | ascii_downcase), base: $view.baseRefName, branch: $view.headRefName,
          head: $view.headRefOid,
          head_moved: (same_head($view.headRefOid; .ledger_head) | not),
          caught_up: (.caught_up_by != null and same_head(.caught_up_by.head; $view.headRefOid)
            and same_head(.caught_up_by.from; .ledger_head)),
          checks: {
            passed: [$counted[] | select(.bucket == "pass" or .bucket == "skipping") | .name] | unique,
            failing: [$counted[] | select(.bucket == "fail" or .bucket == "cancel") | .name] | unique,
            pending: [$counted[] | select(.bucket == "pending") | .name] | unique},
          required: $required,
          required_missing: [$required[] | select(IN($present[]) | not)],
          agent_review: ([$checks[] | select(.name == "agent-review") | .state | ascii_downcase] | first // "missing"),
          behind_by: $behind_by, changed_files: $view.changedFiles, queue: $queue}
      | {url, number, repo, project, state, base, branch, head, ledger_head, head_moved, caught_up, checks, required,
         required_missing, agent_review, merge_approved, behind_by, changed_files, queue, merge_gates} + $review
        + if $set_aside == [] then {} else {advisory: $set_aside} end
        + if .replaced == null then {} else {replaced} end' \
      -c --slurpfile view "$dir/view" --slurpfile checks "$dir/checks" --argjson review "$review" \
      --slurpfile required "$dir/required" --argjson project_required "$required_checks" \
      --argjson advisory "$advisory" --argjson rules_required "$rules_required" \
      --argjson behind_by "$behind_by" --argjson queue "$queue" <<<"$facts"
  else
    jq -c --rawfile error "$dir/error" 'del(.caught_up_by) | if .replaced == null then del(.replaced) else . end | . + {error: ($error | rtrimstr("\n"))}' <<<"$facts"
  fi
}

# The changed paths on stdin (PR_CHANGED's JSON: {path} and, for a rename's old path, {path,
# renamed}) that a pattern of bin/lib/guarded matches, as a JSON list of {path, areas}, each with
# the areas of its patterns: a pattern applies to the registered project <project> when its line has
# no @, an @ naming <project>, or @own and the project is the team's own (own_project). When what
# matches cannot be told, returns 3 and prints why instead, one reason a line: a pattern grep -E
# cannot read, a path that holds a line break. Fails otherwise when jq does: guarded_changes
# <project>
guarded_changes() {
  local project=$1 changed paths humps field area applies own='' pattern lines form rc found matched guarded='' unread
  changed=$(cat)
  # Each guarded pattern's matches among the changed paths, as {path, area} lines: a path matches
  # as it is, or with each camelCase hump split off by an underscore (applicantSessionExpiry.ts
  # as applicant_Session_Expiry.ts, CSRFToken.ts as CSRF_Token.ts), so a pattern's words match
  # inside such a name. A path with a line break is refused first, since grep would read it as two.
  unread=$(jq -r '.[].path | select(test("\n")) | "\(@json) holds a line break, so no guarded pattern can be matched against it"' \
    <<<"$changed") || return 1
  paths=$(jq -r '.[].path' <<<"$changed") || return 1
  humps=$(sed -E 's/([[:lower:][:digit:]])([[:upper:]])/\1_\2/g; s/([[:upper:]])([[:upper:]][[:lower:]])/\1_\2/g' <<<"$paths")
  if own_project "$project"; then own=1; fi
  while read -r field pattern; do
    [[ -n $field && $field != '#'* ]] || continue
    area=${field%%@*}
    if [[ $field == *@* ]]; then
      applies=${field#*@}
      if [[ $applies == own ]]; then [[ -n $own ]] || continue; elif [[ $applies != "$project" ]]; then continue; fi
    fi
    lines=''
    for form in "$paths" "$humps"; do
      rc=0
      found=$(grep -Eixn -e "$pattern" <<<"$form") || rc=$?
      if ((rc > 1)); then
        unread+="${unread:+$'\n'}the guarded pattern '$pattern' ($area) in bin/lib/guarded cannot be read by grep -E"
        break
      fi
      lines+=$(cut -d: -f1 <<<"$found")$'\n'
    done
    matched=$(awk 'NR == FNR { if ($0 != "") hit[$0]; next } FNR in hit' <(printf '%s' "$lines") <(printf '%s\n' "$paths"))
    guarded+=$(jq -cR --arg area "$area" 'select(. != "") | {path: ., area: $area}' <<<"$matched")$'\n'
  done <"$TEAM_LIB/guarded"
  if [[ -n $unread ]]; then
    printf '%s\n' "$unread"
    return 3
  fi
  # The changed paths come by a file, since a PR's list can be longer than an argument may be, and
  # each path's areas are looked up, never searched for.
  jq -cs --slurpfile changed <(printf '%s' "$changed") '
    (reduce .[] as $match ({}; if IN(.[$match.path][]?; $match.area) then . else .[$match.path] += [$match.area] end)) as $areas
    | [reduce $changed[0][].path as $path ({}; .[$path] = true) | keys_unsorted[] | select($areas[.])
        | {path: ., areas: $areas[.]}]' <<<"$guarded"
}

# Why the PR's changed files do not let it merge, read from GitHub's paged list of the files of PR
# <number> in <repo>, of the registered project <project>, using <dir> for gh's answers. The
# reasons, one per element of PR_FILE_REASONS, none when the files allow it: the list cannot be
# read; it holds other than <changed files> (the PR's changedFiles) files; or guarded_changes cannot
# tell which of its paths a guarded pattern matches.
# PR_CHANGED is the changed paths as a JSON list of {path} and, for each rename's old path,
# {path, renamed}, and PR_GUARDED is guarded_changes' list of them, each [] when it cannot be told.
# Returns 1 when GitHub's list cannot be read, and 2 when jq fails:
# pr_file_reasons <dir> <project> <repo> <number> <changed files>
# shellcheck disable=SC2034 # PR_CHANGED and PR_GUARDED are the caller's to read
pr_file_reasons() {
  local dir=$1 project=$2 repo=$3 number=$4 count=$5 listed out rc=0
  PR_FILE_REASONS=() PR_CHANGED='[]' PR_GUARDED='[]'
  if ! github "$dir" files api "repos/$repo/pulls/$number/files" --paginate; then
    PR_FILE_REASONS+=("GitHub cannot be read: $(<"$dir/error")")
    return 1
  fi
  PR_CHANGED=$(jq -cs 'add // [] | [.[] | {path: .filename}, (select(.previous_filename) | {path: .previous_filename, renamed: .filename})]' \
    "$dir/files") && listed=$(jq -s 'add // [] | length' "$dir/files") || return 2
  [[ $listed == "$count" ]] ||
    PR_FILE_REASONS+=("GitHub's list of PR #$number's files holds $listed files, not its $count changed files, so not every file could be checked")
  out=$(guarded_changes "$project" <<<"$PR_CHANGED") || rc=$?
  case $rc in
    0) PR_GUARDED=$out ;;
    3) mapfile -t -O "${#PR_FILE_REASONS[@]}" PR_FILE_REASONS <<<"$out" ;;
    *) return 2 ;;
  esac
}

# What the approved plan's scope <scope> (a JSON list, or null) makes of the changed paths on stdin
# (PR_CHANGED), given what the review that stands for <head> confirms (confirmed_paths), as
# {reasons, confirmed}: scope_reasons' reason, if any, in a list, and confirmed_outside's {path,
# reason} list.
# Each list reaches jq by a file, since either can be longer than an argument may be:
# scope_gate '<events>' <head> '<scope>'
scope_gate() {
  local confirmed
  confirmed=$(ledger_jq 'confirmed_paths($head)' -c --arg head "$2" <<<"$1") || return 1
  ledger_jq '{reasons: [scope_reasons($scope[0]; $confirmed[0])], confirmed: confirmed_outside($scope[0]; $confirmed[0])}' -c \
    --slurpfile scope <(printf '%s' "$3") --slurpfile confirmed <(printf '%s' "$confirmed")
}

# The tokens a session's latest main-conversation reply read (input, cache writes and cache read),
# from its transcript under ~/.claude/projects read from the end, or nothing when it has none:
# session_context <session id>
session_context() {
  local file
  [[ $1 =~ ^[A-Za-z0-9-]+$ ]] || return 0
  for file in "$HOME"/.claude/projects/*/"$1".jsonl; do
    [[ -f $file ]] || continue
    # jq stops at the first reply it finds, so tac may end on a broken pipe.
    { tac -- "$file" 2>/dev/null || true; } | jq -nR 'first(inputs | fromjson? | objects
      | select(.type == "assistant" and (.isSidechain | not)) | .message.usage | objects
      | (.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)
      | numbers | select(. > 0))' 2>/dev/null || true
    return 0
  done
}

# Print the digest of the ticket list on stdin, as team-tickets --json prints it: the sha256 of the
# list as jq -cS . prints it, 64 hex characters, which team-tickets --html stamps on its page, so a
# page tells the tickets it shows from the tickets as they stand: tickets_digest <list
tickets_digest() {
  jq -cS . | sha256sum | cut -c1-64
}

# Print the task directory of the first ticket of the ticket list on stdin, as team-tickets --json
# prints it: the directory above that ticket file's tickets/, where team-tickets --graph writes the
# graph's page and PNG; nothing for an empty list: ticket_graph_dir <list
ticket_graph_dir() {
  local file
  file=$(jq -r '.[0].file // empty')
  [[ -z $file ]] || printf '%s\n' "${file%/tickets/*}"
}

# Run <command>... without the task's merge lock (merge_lock_held) and the code checkout's lock,
# for one that may leave a process behind, which would else hold a lock past the landing (a local
# check's own, git's maintenance after a fetch). team-merge names their descriptors in
# TEAM_MERGE_LOCK_FD and TEAM_MERGE_CODE_FD, which the scripts it runs inherit with them unless run
# through this, as its checks are (team-land the first alone, run while it lets the code lock go,
# and a --holds run under team-land names its own hold of that lock in the second); with those
# unset, the command runs as it is:
# without_merge_lock <command>...
without_merge_lock() (
  merge_fd=${TEAM_MERGE_LOCK_FD:-} code_fd=${TEAM_MERGE_CODE_FD:-}
  [[ -z $merge_fd ]] || exec {merge_fd}>&-
  [[ -z $code_fd ]] || exec {code_fd}>&-
  unset TEAM_MERGE_LOCK_FD TEAM_MERGE_CODE_FD
  "$@"
)

# Run <command>..., a git fetch into <checkout>'s repository, one at a time with every other such
# fetch there: git locks each ref it updates and refuses with "cannot lock ref ... File exists"
# when another fetch has it, as two team-merge runs fetching the base into the code checkout at
# once do. The exclusive lock is agent-team-fetch.lock in the repository's common git directory,
# which a linked worktree shares, waited for TEAM_FETCH_LOCK_WAIT seconds (300 when unset); a run
# that finds it held says so once on stderr, and past the wait nothing runs and 1 is returned.
# The command runs without the lock's descriptor, so a process it leaves behind (git's maintenance
# after a fetch) never holds the lock. With --stderr <file>, the command's stderr goes into <file>
# and the wait's two lines (the notice, the reason) do not: the reason, as "fatal: ...", goes into
# <file> in their place, so a caller that reads <file> for git's reason (its first line, or
# origin_reason for NET_ERR) never reads the notice, and meets the reason when nothing ran. A
# checkout that is a linked worktree is passed under wt_run, which sets the git directory from the
# repository's record, as bin/lib/stow.sh does; its common git directory is then the lock's place.
# Where the lock file cannot be had (no repository, a read-only one), the command runs as it is:
# fetch_locked [--stderr <file>] <checkout> <command>...
fetch_locked() (
  local fetch_err='' checkout dir wait why fetch_fd
  if [[ ${1:-} == --stderr ]]; then
    fetch_err=$2
    shift 2
  fi
  checkout=$1
  shift
  run() {
    if [[ -n $fetch_err ]]; then "$@" 2>"$fetch_err"; else "$@"; fi
  }
  dir=$(git -C "$checkout" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || dir=''
  if [[ -z $dir ]] || ! { exec {fetch_fd}>>"$dir/agent-team-fetch.lock"; } 2>/dev/null; then
    run "$@"
    exit
  fi
  wait=${TEAM_FETCH_LOCK_WAIT:-300}
  if ! flock -x -n "$fetch_fd"; then
    echo "waiting up to $wait seconds for $dir/agent-team-fetch.lock, held by another fetch into $checkout" >&2
    if ! flock -x -w "$wait" "$fetch_fd"; then
      why="another fetch into $checkout held $dir/agent-team-fetch.lock past a wait of $wait seconds"
      if [[ -n $fetch_err ]]; then echo "fatal: $why" >"$fetch_err"; else echo "$why" >&2; fi
      exit 1
    fi
  fi
  run "$@" {fetch_fd}>&-
)

# Those of the merge lock files <lock>... that a process has open, one path a line in the order
# given, by one look at the processes however many files there are: on Linux at each process's open
# files (/proc/<pid>/fd, its own user's), elsewhere by one lsof, and none when lsof cannot be run.
# Test seam: TEAM_PROC, the /proc to read, one with no self/fd being a machine that has none:
# merge_locks_open <lock>...
merge_locks_open() {
  local proc=${TEAM_PROC:-/proc} real locks_real=() locks_found=()
  local -A locks_opened=()
  # A process's open file is named by its real path. With -m, a file that is gone has its line too,
  # so each line stands for the argument in its place.
  mapfile -t locks_real < <(realpath -m -- "$@")
  # No listing's exit code is read, and what it printed stands: find fails on another user's
  # processes, and lsof when only some of the files are open.
  if [[ -d $proc/self/fd ]]; then
    mapfile -t locks_found < <(find "$proc"/[0-9]*/fd -maxdepth 1 -type l -printf '%l\n' 2>/dev/null |
      grep -xF -f <(printf '%s\n' "${locks_real[@]}"))
  else
    # With -F n, an open file is a line of n and its name, after its process's and descriptor's.
    mapfile -t locks_found < <(lsof -F n -- "${locks_real[@]}" 2>/dev/null | sed -n 's/^n//p')
  fi
  for real in "${locks_found[@]}"; do locks_opened[$real]=1; done
  for real in "${locks_real[@]}"; do
    [[ -z ${locks_opened[$real]:-} ]] || printf '%s\n' "$1"
    shift
  done
}

# Whether a process holds a task's merge lock, ~/.local/state/agent-team/merge/T<n>.lock, which
# team-merge keeps for as long as it lands the task's PR through the merge queue (for a PR a queued
# stands for, from its start when no other run holds it then), and team-land under it. Read without
# taking it, since a reader that took it, for an instant, would have a team-merge started in that
# instant say another one is landing the PR: the lock counts as held while a process has the file
# open (merge_locks_open), since only team-merge opens it, to lock it and to write or read the
# holder's pid. Not held with no such file. Each call looks afresh, so it sees a lock taken just
# before, but in a run that set MERGE_LOCKS_HELD to what merge_locks_held printed, which is then
# the answer ([] too) for the rest of that run; one the environment holds is never read:
# merge_lock_held T<n>
export -n MERGE_LOCKS_HELD=''
merge_lock_held() {
  if [[ -n $MERGE_LOCKS_HELD ]]; then
    [[ $MERGE_LOCKS_HELD == *"\"$1\""* ]]
    return
  fi
  local lock=$HOME/.local/state/agent-team/merge/$1.lock
  [[ -f $lock && -n $(merge_locks_open "$lock") ]]
}

# The tasks whose merge lock a process holds (merge_lock_held), as one JSON array of their ids,
# [] with none, always by a fresh look: merge_locks_held
merge_locks_held() {
  local lock locks_files=() locks_tasks=()
  for lock in "$HOME"/.local/state/agent-team/merge/T*.lock; do
    if [[ ${lock##*/} =~ ^T[1-9][0-9]*\.lock$ && -f $lock ]]; then locks_files+=("$lock"); fi
  done
  if ((${#locks_files[@]})); then mapfile -t locks_tasks < <(merge_locks_open "${locks_files[@]}"); fi
  locks_tasks=("${locks_tasks[@]##*/}")
  jq -cn '$ARGS.positional' --args "${locks_tasks[@]%.lock}"
}

# A task's state, as team-state --json prints it but compact, from its events (one JSON array in
# ledger order), the live session list, its live workers' transcripts and, when it has a pr event,
# GitHub. GitHub failures are carried in the pr part; a broken registry or an unreadable session
# list fails with the reason on stderr. With a project, the pr part is of the latest pr event in
# that project (by the event's project, else by its URL's repo, each repo under its new owner),
# null when it has none, in place of the task's latest pr event. The pr part's queued is the PR's
# place in the merge queue, {since, head, waited_on} while the task's latest queued, dequeued or
# merged of it is a queued (queue_state in bin/lib/ledger.jq), waited_on whether a process holds
# the task's merge lock (merge_lock_held), else null. A caller that keeps the events in a file too
# names it, and team-tickets then reads them there and not in the ledger ("" for no project):
# task_state_json '<events>' [<project> [<events file>]]
task_state_json() (
  local events=$1 pr_project=${2:-} events_file=${3:-} pr_repo='' state pr dir session_id context contexts=() out gates
  local in_queue waited_on
  local task tickets graph_dir html png fresh page_digest
  live_sessions
  while IFS= read -r session_id; do
    context=$(session_context "$session_id")
    [[ -z $context ]] || contexts+=("$session_id" "$context")
  done < <(ledger_jq '$sessions_f[0] as $sessions | live_session_ids($sessions)[]' -r \
    --slurpfile sessions_f <(printf '%s\n' "$LIVE_SESSIONS") <<<"$events")
  if [[ -n $pr_project ]]; then
    pr_repo=$(team_project "$pr_project" repo) || exit 1
  fi
  # In one jq run, a line each: the state, with each live session's context; the task; and its
  # latest pr event, in the project when one is given (null when none).
  out=$(ledger_jq '$sessions_f[0] as $sessions | . as $events
    | ($ARGS.positional | [range(0; length; 2) as $i | {key: .[$i], value: (.[$i + 1] | tonumber)}] | from_entries) as $contexts
    | ($sessions | map(if type == "object" then
        .context = ($contexts[.sessionId // "" | tostring] // null) else . end)) as $sessions
    | task_state($sessions; $home)
    | tojson, ($events[0].task | tostring),
      ($events | map(select(.event == "pr" and ($project == ""
          or (if .project != null then .project == $project
              else (.url | strings | canonical_url | ascii_downcase
                | startswith("https://github.com/\($repo | canonical_repo | ascii_downcase)/pull/")) end)))) | last | tojson)' \
    -r --slurpfile sessions_f <(printf '%s\n' "$LIVE_SESSIONS") --arg project "$pr_project" --arg repo "$pr_repo" \
    --args "${contexts[@]}" <<<"$events") || exit 1
  { IFS= read -r state && IFS= read -r task && IFS= read -r pr; } <<<"$out"
  # The ticket total: the ticket files team-tickets reads, null when it refuses them. The graph:
  # the page team-tickets --graph wrote in the task directory of the first ticket, fresh while it
  # was drawn from the tickets as they stand and its PNG is no older than it; null with no page.
  if tickets=$(TEAM_HOME=$TEAM_HOME "$(dirname "$TEAM_LIB")/team-tickets" "$task" --json \
    ${events_file:+--events "$events_file"} 2>/dev/null </dev/null) &&
    out=$(jq -cn 'input as $tickets | input | .progress.tickets.total = ($tickets | length)' 2>/dev/null \
      <<<"$tickets"$'\n'"$state"); then
    state=$out
    graph_dir=$(ticket_graph_dir <<<"$tickets") || exit 1
    if [[ -n $graph_dir && -f $graph_dir/tickets.html ]]; then
      html=$graph_dir/tickets.html png=$graph_dir/tickets.png fresh=false
      page_digest=$(sed -n 's/.*<meta name="team-tickets-digest" content="\([0-9a-f]\{64\}\)">.*/\1/p;T;q' "$html")
      if [[ -n $page_digest && $page_digest == "$(tickets_digest <<<"$tickets")" && -f $png && ! $png -ot $html ]]; then
        fresh=true
      fi
      [[ -f $png ]] || png=
      state=$(jq -c --arg html "$html" --arg png "$png" --argjson fresh "$fresh" \
        '.progress.tickets.graph = {html: $html, png: (if $png == "" then null else $png end), fresh: $fresh}' <<<"$state") || exit 1
    fi
  fi
  if [[ $pr != null ]]; then
    dir=$(team_mktemp -d) || exit 1
    # The subshell's own end removes it, so a caller that runs on keeps none.
    team_exit_trap 'rm -rf "$dir"'
    pr=$(pr_part "$events" "$pr" "$dir") || exit 1
    gates=$(pr_merge_gates "$events" "$state" "$pr" "$dir") || exit 1
    in_queue=$(ledger_jq 'queue_state($url) | if .state? == "queued" then {since, head} else null end' -c \
      --arg url "$(jq -r .url <<<"$pr")" <<<"$events") || exit 1
    if [[ $in_queue != null ]]; then
      waited_on=false
      if merge_lock_held "$task"; then waited_on=true; fi
      in_queue=$(jq -c --argjson waited_on "$waited_on" '.waited_on = $waited_on' <<<"$in_queue") || exit 1
    fi
    state=$(jq -c --argjson pr "$pr" --argjson gates "$gates" --argjson queued "$in_queue" \
      '.pr = $pr | .pr.merge_gates = $gates | .pr.queued = $queued' <<<"$state") || exit 1
  fi
  printf '%s\n' "$state"
)

# The pr part's merge_gates: the gates the PR must hold to merge, as merge_gates in
# bin/lib/ledger.jq reads them from the task's events, every task's withdrawals of merges
# (default_events_json) and the bar the PR's project is held to (own_bar: {own, app}, or false), on
# the head GitHub shows (the ledger's when GitHub cannot be read), or null for a PR of no
# registered project. While the task awaits merge and every gate the ledger shows holds, the
# reasons team-merge finds in GitHub's view are added to it, and holds follows: GitHub unreadable,
# the PR from a branch not the task's, the list of its changed files not read in full
# (pr_file_reasons) and the paths outside the approved plan's scope that the review that stands for
# the head does not confirm (scope_gate). Daniel's messages are not read back, the plan's files are
# not hashed and the checks are not judged:
# pr_merge_gates '<events>' '<state>' '<pr part>' <dir>
pr_merge_gates() {
  local events=$1 state=$2 pr=$3 dir=$4 project own withdrawals gates out rc=0 reasons=()
  project=$(jq -r '.project // empty' <<<"$pr") || return 1
  if [[ -z $project ]]; then echo null; return; fi
  own=$(own_bar "$project") || return 1
  withdrawals=$(default_events_json) || return 1
  gates=$(ledger_jq 'merge_gates($url; $head; $project; $own; $withdrawals)' -c \
    --arg url "$(jq -r '.url | rtrimstr("/")' <<<"$pr")" --arg head "$(jq -r '.head // .ledger_head // ""' <<<"$pr")" \
    --arg project "$project" --argjson own "$own" --argjson withdrawals "$withdrawals" <<<"$events") || return 1
  if [[ $(jq -r .phase <<<"$state") != awaiting-merge ]] || ! jq -e .holds <<<"$gates" >/dev/null; then
    printf '%s\n' "$gates"
    return
  fi
  if jq -e 'has("error")' <<<"$pr" >/dev/null; then
    reasons+=("GitHub cannot be read: $(jq -r .error <<<"$pr")")
  else
    out=$(ledger_jq 'task_branch_reasons($task; $project; $branch; $number)' -r --arg task "$(jq -r .task <<<"$state")" \
      --arg project "$project" --arg branch "$(jq -r '.branch // ""' <<<"$pr")" --arg number "$(jq -r .number <<<"$pr")" \
      <<<"$events") || return 1
    if [[ -n $out ]]; then reasons+=("$out"); fi
    pr_file_reasons "$dir" "$project" "$(jq -r .repo <<<"$pr")" "$(jq -r .number <<<"$pr")" \
      "$(jq -r '.changedFiles // "unknown number of"' "$dir/view")" || rc=$?
    ((rc != 2)) || return 1
    reasons+=("${PR_FILE_REASONS[@]}")
    if ((rc == 0)); then
      out=$(scope_gate "$events" "$(jq -r '.head // .ledger_head // ""' <<<"$pr")" "$(jq -c .facts.scope <<<"$gates")" \
        <<<"$PR_CHANGED") || return 1
      out=$(jq -r '.reasons[]' <<<"$out")
      if [[ -n $out ]]; then reasons+=("$out"); fi
    fi
  fi
  jq -c '.reasons += $ARGS.positional | .holds = (.reasons == [])' --args "${reasons[@]}" <<<"$gates"
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
  team_help
  if declare -F help_more >/dev/null; then help_more; fi
  exit 0
fi

team_tool_path

if [[ -z ${team_home_report:-} && ! ($TEAM_HOME_FROM == none && -n ${team_home_unnamed:-}) ]]; then
  [[ -z $TEAM_HOME_PROBLEM ]] || die "$TEAM_HOME_PROBLEM"
  [[ -d $TEAM_HOME ]] || die "team home $TEAM_HOME is not a directory"
fi

# The team home's loose objects, as git counts them: loose_objects
loose_objects() {
  git -C "$TEAM_HOME" count-objects -v | sed -n 's/^count: //p'
}

# The size of the team home's packs, as git prints it (38.40 MiB): pack_size
pack_size() {
  git -C "$TEAM_HOME" count-objects -vH | sed -n 's/^size-pack: //p'
}

# The team home's backlog file of the story <id> (E<nn>/F<nn>/S<nn>) of <project>,
# projects/<project>/backlog/E<nn>-<slug>/F<nn>-<slug>/S<nn>-<slug>.md whose front matter's id is
# <id>; fails, saying so on stderr, unless exactly one is: story_file <project> <id>
story_file() {
  local backlog=$TEAM_HOME/projects/$1/backlog e f s file story_matches=()
  if [[ ! $2 =~ ^(E[0-9]+)/(F[0-9]+)/(S[0-9]+)$ ]]; then
    echo "${0##*/}: '$2' is no story id like E40/F01/S02" >&2
    return 1
  fi
  e=${BASH_REMATCH[1]} f=${BASH_REMATCH[2]} s=${BASH_REMATCH[3]}
  if [[ -d $backlog ]]; then
    while IFS= read -r -d '' file; do
      [[ $(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } NR > 1 && sub(/^id: */, "") { print; exit }' "$file") != "$2" ]] ||
        story_matches+=("$file")
    done < <(find "$backlog" -mindepth 3 -maxdepth 3 -type f -path "$backlog/$e-*/$f-*/$s-*.md" -print0)
  fi
  case ${#story_matches[@]} in
    1) printf '%s\n' "${story_matches[0]}" ;;
    0)
      echo "${0##*/}: $1's backlog has no story $2 (a file projects/$1/backlog/$e-*/$f-*/$s-*.md whose id is $2)" >&2
      return 1
      ;;
    *)
      echo "${0##*/}: $1's backlog has ${#story_matches[@]} files of the story $2: ${story_matches[*]#"$TEAM_HOME/"}" >&2
      return 1
      ;;
  esac
}

# The name of the newest reviewer's findings file, review.md or a rereview*.md, in the task
# directory <dir>: by mtime, a tie broken by name, or nothing when it holds none or is no
# directory. team-brief derives a round's findings_file from it and team-next a pass's fix
# message, so the two always name the same file: findings_file <dir>
findings_file() {
  [[ -d $1 ]] || return 0
  find "$1" -maxdepth 1 -type f \( -name review.md -o -name 'rereview*.md' \) -printf '%T@ %f\n' |
    sort -k1,1nr -k2,2 | sed -n '1s/^[^ ]* //p'
}
