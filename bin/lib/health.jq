# The health module: the one place that says what unhealthy means. team-timers run folds each
# run's results into the health record (health_fold) and reads the ledger with ledger_scan;
# team-timers health turns the record, the lease record and now into the view (health_view).
# No includes. Included as: jq -L bin/lib 'include "health"; ...'
#
# The record, ~/.local/state/agent-team/health.json, is team-health/1:
#   {schema, machine, written (when it was last written),
#    last_run: {start, end, ended, holding} (end and ended null while the run goes on; ended is
#      ok, failed, offline, login-refused, not-holder, fenced or timed-out),
#    last_good_run (the start of the last run that ended ok), lease_renewed (the lease's last
#    renewal, as team lease status gave it or the run's renew made it), last_checkpoint (the time
#    of last-checkpoint), offline ({since}, the offline flag) and login_refused ({since, reason},
#    the login-refused notice of the notice record), as the run left them,
#    steps: {<step>: {since, runs, reason, more, run}}, each step failing now: since when, for how
#      many runs in a row, its latest reason, how many more failure lines it gave, and the id of
#      the last run that counted it,
#    ledger: {count, bad_lines, last_event}, the lines that are not JSON objects (the first 100
#      line numbers) and the time of the last line someone attending logged (health_attending),
#    coordinator: what the last coordinator step that could read the session list saw: {live:
#      true} when it listed a session named coordinator, else {live: false, since, runs, run},
#      since when none has been, for how many runs in a row and the id of the last run that
#      counted it (null before any step read it),
#    assistant: the same of a session named assistant, from the same read,
#    findings: [{key, task, kind, session, text, since}], the sweep findings the last coordinator
#      step that could run team-sweep --json saw, each keyed by its task, kind and session as the
#      sweep watch keys them, with when a look first saw it since it last cleared, or the last look
#      that found the account out of usage (null before any step ran the sweep),
#    models_out: [{name, reset_text}], the models whose own week that look found used up,
#    cores: {at, full, since, says, why, open}, what the last capacity step that read the load saw
#      at the time at: whether new work waited for cores, since when (null when no reading says),
#      the words and why, and while the team was full the task sessions open, as team-capacity load
#      --json gives them (null before any step read it),
#    allowance_wait: {at, waiting, since, last, says}, the runs that have waited an hour for CPU
#      allowance, as the capacity step's reads found them: when one was last read, whether it then
#      found such a run, the first and newest read that did, in a row with no hour between two of
#      them, and the newest one's words (null when none has),
#    host: {at, since, shrunk, says, figure, shrink}, what team-level's allowance record says of the
#      host's limit: when the record was written, since when the host limits the machine (null when
#      it does not), whether that limit shrank the allowance, what was seen, allowance_core_hours
#      and the share of it in force (null before any run read a record)}
# Keys it does not name are kept as they are. The open alerts are notices of the health source,
# which teamd keeps (team notice judge), and health_alert_wanted gives what to judge.

# The thresholds, each defined here once: a checkpoint failing for `runs` runs in a row alerts, a
# heartbeat or a good checkpoint older than `stale_minutes` alerts, any other step alerts after
# `step_runs` runs in a row (the services step after `runs`), and a sweep finding seen at every look
# for `unattended_minutes`, none of them out of usage, with no one attending logging a line since
# alerts, and so does new work that has waited for full cores, a full base or CPU allowance, for
# `cores_minutes`; a host's limit that shrank the allowance alerts as soon as it is read, and so
# does a run that has waited an hour for CPU allowance, whose alert stands until no run was read as
# waiting so for `allowance_quiet_minutes`.
def health_limits: {runs: 2, stale_minutes: 15, step_runs: 12, unattended_minutes: 60, cores_minutes: 60,
  allowance_quiet_minutes: 60};

# The thresholds with team-timers' seams laid over them, each a number given as a string, or
# empty for the default: health_limits($seams)
def health_limits($seams):
  health_limits + ($seams | with_entries(select(.value != null and .value != "") | .value |= tonumber));

# The heartbeat's steps in their order, for the view's problems; a step not named here comes after
# them, by name.
def health_steps:
  ["run", "probe", "lease", "checkpoint", "ledger", "usage", "current", "queue", "services",
   "coordinator", "quota", "github", "finished", "capacity", "level", "stacks", "pack", "janitor"];

# The steps the heartbeat no longer runs, whose entries the fold drops: the inbox step, since
# teamd writes waiting.md itself, and the uptime step, since teamd runs the production checks.
def health_retired_steps: ["inbox", "uptime"];

# The kinds of ledger line someone attending logs: the coordinator, the assistant, Daniel or a
# worker, by a command of theirs or a report. Named here one by one, so a kind teamd or the
# heartbeat logs of its own accord, one added later included, counts for nothing until it is put
# here. Left out: denied, the hooks'; the retired kinds, which nothing logs; item-numbered,
# item-surfaced, item-reminded, item-expired, inbox-posted, effect-settled, proposal-expired,
# finding-expired, setting and the words' re-checks, teamd's; proposal-opened, which the
# heartbeat's tidy logs in the same shape as team queue take, whose task's launch counts; and the
# kinds health_attending_mixed takes apart.
def health_attending: [
  "opened", "worktree-added", "conversation", "interview-conversation", "launch", "worktree-returned",
  "closed", "merged", "queued", "dequeued", "queue-reviewed", "trial-unmarked", "trial-marked", "trial", "history-rewritten",
  "gate-lane-cleared", "caught-up", "done", "ticket-done", "question", "asked", "answered", "handoff",
  "ran", "pre-merge-check", "plan-approved", "plan-approval-withdrawn", "blocked", "held", "waiting",
  "pr", "review", "gate-run", "ci", "ci-rerun", "merge-approved", "merge-default-withdrawn",
  "merge-default-restored", "merge-delegated", "merge-delegation-withdrawn", "branch-renamed", "failed", "retro-schedule", "architecture-schedule",
  "retro-change", "ruling", "stowing", "stowed", "stow-failed", "stow-step-failed", "worktree-moved", "injection", "rehome-failed",
  "rehomed", "walk", "walk-message", "attachment-posted", "attachment-retracted", "ledger-accepted",
  "proposal-proposed", "proposal-amended", "finding-recorded", "finding-triaged"];
# The kinds both log: an item opened with no rule is an owe or an ask someone added (a rule's is the
# inbox's, a notice is teamd's); an item closed as done with no note is a team owe done (a note says
# the condition teamd saw met, or the renewal the opened line counts for); an effect claimed under a
# post- or ask- key is a team post or team ask; a proposal approved by a rule is teamd's, by anyone
# else someone's; a proposal dropped because its findings were all let go or expired is teamd's
# findings beat's (team-core's findings::DROPPED), with any other reason someone's; a paused that is
# the stop park is the heartbeat's quota step's, as is a resumed carrying week_back, which that
# step alone writes, any other of either someone's. stop_park says whether a paused is the stop
# park: bin/lib/ledger.jq's is_week_stop, which the caller passes, so this module includes none.
def health_attending_mixed(stop_park):
  if .event == "item-opened" then .kind == "request" and .rule == null
  elif .event == "item-closed" then (.item | type == "string" and startswith("request/")) and .reason == "done" and .note == null
  elif .event == "effect-claimed" then .effect == "door-post" and (.key | type == "string" and test("^(post|ask)-"))
  elif .event == "proposal-approved" then .by != "rule"
  elif .event == "proposal-dropped" then .reason != "its findings were all let go or expired"
  elif .event == "paused" then stop_park | not
  elif .event == "resumed" then .week_back != true
  else false end;
# The ledger read in one pass, over its raw lines (jq -nR): the lines that are not JSON objects,
# counted, the first 100 of them by line number, and the ts of the last line someone attending
# logged; stop_park as in health_attending_mixed: ledger_scan(is_week_stop)
def ledger_scan(stop_park):
  (health_attending | map({key: ., value: true}) | from_entries) as $attending
  | reduce inputs as $line ({n: 0, count: 0, bad_lines: [], last_event: null};
    .n += 1
    | ($line | try fromjson catch null) as $event
    | if ($event | type) == "object" then
        if ($event.ts | type) == "string" and ($event.event | type) == "string"
          and ($attending[$event.event] or ($event | health_attending_mixed(stop_park)))
        then .last_event = $event.ts else . end
      else
        .count += 1 | if (.bad_lines | length) < 100 then .bad_lines += [.n] else . end
      end)
  | del(.n);

# The ledger step's reason for a scan with bad lines: ledger_reason
def ledger_reason:
  "\(.count) line\(if .count == 1 then " is not a JSON object" else "s are not JSON objects" end): line "
  + (.bad_lines[:10] | map(tostring) | join(", "))
  + (if .count > 10 then ", and \(.count - 10) more" else "" end);

# A session's entry of the record, from the run's <key> results (true or false, the last one
# counting; none keeps the record's) and the record's entry: health_session($run; $results; $key;
# $old)
def health_session($run; $results; $key; $old):
  ([$results[] | select(has($key)) | .[$key]] | last) as $live
  | if $live == null then $old
    elif $live then {live: true}
    elif ($old | type) == "object" and $old.live == false then
      (if $old.run == $run.id then $old else $old + {runs: ($old.runs + 1), run: $run.id} end)
    else {live: false, since: $run.now, runs: 1, run: $run.id} end;

def health_epoch: fromdateiso8601;

# Whether the UTC time (the input) is more than a minute ahead of $now (seconds), as a clock since
# put back leaves one: such a stamp is no recent one. What is no time is not ahead:
# health_ahead($now)
def health_ahead($now): (try health_epoch catch null) as $at | $at != null and $at - $now > 60;

# The record's allowance_wait after <old>, the one it holds, and the read (the input) {at, says},
# says null when no run has waited an hour: null when none has in any read, else {at, waiting,
# since, last, says}, since the first read that found such a run with no <quiet> minutes between it
# and the next, up to last, the newest: health_allowance_wait($old; $quiet)
def health_allowance_wait($old; $quiet):
  . as $read
  | (($old | objects) // {}) as $o
  | ($read.says | type) as $type
  | if $type != "string" then (if ($o.since | type) == "string" then $o + {at: $read.at, waiting: false} else null end)
    else (($o.since | type) == "string" and ($o.last | type) == "string"
        and ($o.last | health_ahead($read.at | health_epoch) | not)
        and ($read.at | health_epoch) - ($o.last | health_epoch) < $quiet * 60) as $same
      | {at: $read.at, waiting: true, since: (if $same then $o.since else $read.at end), last: $read.at,
         says: $read.says}
    end;

# Whether a read (the input) was made within $stale seconds of $now: its `at` is that time, and one
# ahead of $now is none: health_read_fresh($now; $stale)
def health_read_fresh($now; $stale):
  (.at | type) == "string" and (.at | health_ahead($now) | not) and $now - (.at | health_epoch) <= $stale;

# Fold one run's results into the record (the input, null or anything else for none):
# health_fold($run; $results), where $run is {machine, id (unique to the run, so two runs that start
# in one second are two), start, now, ended (null while the run goes on), last_checkpoint, offline,
# login_refused} and $results the run's result entries, in order: {step, reason (null when it went
# well), more}, {holding}, {lease_renewed}, {ledger}, {coordinator_live}, {assistant_live}, {cores:
# {at, full, since, says, why, open}}, {allowance_wait: {at, says}}, {host: {at, since, shrunk,
# says, figure, shrink}} and {findings: {at, list, out_of_usage, models_out}}, the sweep's look at
# the time at, out_of_usage whether the account was then out of usage (no key reads as false) and
# models_out as the record holds it (no key reads as []). A step fails in a run when any entry of it
# failed, with the first failure's reason; a step with no entry did not run and keeps its entry;
# a failure counts once per run however often it is folded, and so does a run with no coordinator or
# no assistant. A run with no coordinator_live (its session list unreadable, or the step not run)
# keeps the coordinator as the record has it, and one with no assistant_live the assistant likewise,
# one with no cores (the load not read) the cores and the allowance_wait, one with no host (no
# allowance record) the host, and one with no findings (the sweep could not run, or the step did
# not) keeps the findings but no findings_at, the time of the run's look; a look's finding the
# record already holds keeps its since when the record's run made a look and ended (or, with no end,
# was last written) no more than $limits.stale_minutes before this run started, and neither that
# look nor a newly read ledger.last_event (one the record does not hold) is ahead of this look
# (health_ahead), as a clock put back leaves them, so a finding is aged only while it is seen at
# every run: a failed look, a sleep or such a stamp ahead starts it again, and a long run does not;
# a new one is dated at the look, and one the look does not hold is dropped, so a finding that comes
# back starts again. A look with out_of_usage true dates every finding at itself too, so none ages
# while the account is out of usage and one still there afterwards is aged from the last such look.
# A run with no look keeps the record's models_out.
def health_fold($run; $results; $limits):
  (if type == "object" and .schema == "team-health/1" then . else {} end) as $prev
  | (reduce ($results[] | select(.step)) as $r ({};
      if .[$r.step] == null or (.[$r.step].failed | not) and $r.reason != null then
        .[$r.step] = {failed: ($r.reason != null), reason: $r.reason, more: ($r.more // 0)}
      else . end)) as $ran
  | (reduce ($ran | to_entries[]) as $e ($prev.steps // {} | del(.[health_retired_steps[]]);
      if $e.value.failed then
        .[$e.key] = ((.[$e.key] // null) as $old
          | if $old == null then {since: $run.now, runs: 1}
            elif $old.run == $run.id then $old
            else $old + {runs: ($old.runs + 1)} end
          | . + {reason: $e.value.reason, more: $e.value.more, run: $run.id})
      else del(.[$e.key]) end)) as $steps
  | ([$results[] | select(has("holding")) | .holding] | last // false) as $holding
  | ([$results[] | select(has("ledger")) | .ledger] | last // $prev.ledger) as $ledger
  | ([$results[] | select(has("findings")) | .findings] | last) as $look
  | $prev + {
      schema: "team-health/1",
      machine: $run.machine,
      written: $run.now,
      last_run: {start: $run.start, end: (if $run.ended == null then null else $run.now end),
        ended: $run.ended, holding: $holding},
      last_good_run: (if $run.ended == "ok" then $run.start else $prev.last_good_run end),
      lease_renewed: ([$results[] | select(has("lease_renewed")) | .lease_renewed] | last // $prev.lease_renewed),
      last_checkpoint: $run.last_checkpoint,
      offline: $run.offline,
      login_refused: $run.login_refused,
      steps: $steps,
      ledger: $ledger,
      coordinator: health_session($run; $results; "coordinator_live"; $prev.coordinator),
      assistant: health_session($run; $results; "assistant_live"; $prev.assistant),
      cores: (([$results[] | select(has("cores")) | .cores] | last) // $prev.cores),
      host: (([$results[] | select(has("host")) | .host] | last) // $prev.host),
      allowance_wait: (([$results[] | select(has("allowance_wait")) | .allowance_wait] | last) as $read
        | if $read == null then $prev.allowance_wait
          else $read | health_allowance_wait($prev.allowance_wait; $limits.allowance_quiet_minutes) end),
      findings_at: $look.at,
      models_out: (if $look == null then $prev.models_out else $look.models_out // [] end),
      findings: (if $look == null then $prev.findings
          else ($prev.last_run.end // $prev.written) as $then
            | $ledger.last_event as $event
            | (if $look.out_of_usage != true
                  and ($prev.findings_at | type) == "string" and ($then | type) == "string"
                  and ($prev.findings_at | health_ahead($look.at | health_epoch) | not)
                  and ($event == $prev.ledger.last_event
                    or ($event | health_ahead($look.at | health_epoch) | not))
                then ($run.start | fromdateiso8601) - ($then | fromdateiso8601) <= $limits.stale_minutes * 60
                else false end) as $every
            | (reduce ($prev.findings | arrays | .[] | objects
                  | select($every and (.key | type) == "string")) as $f ({};
                .[$f.key] = $f.since)) as $seen
            | reduce ($look.list[] | {key: "\(.task)/\(.kind)/\(.session)", task, kind, session, text}) as $f ([];
                if any(.[]; .key == $f.key) then . else . + [$f + {since: ($seen[$f.key] // $look.at)}] end)
          end)
    };

# The unattended alert's last words, from the record's models_out (the input, null as []): look at a
# coordinator that may be stalled, or, while models' own weeks are used up, first whether it is
# waiting for one of them: health_remedy
def health_remedy:
  "may be stalled: look at its session, and restart it with claude-coordinator if it is." as $stalled
  | (. // []) as $out
  | if $out == [] then "It \($stalled)"
    else
      ($out | map("\(.name)'s week (\(.reset_text))")) as $weeks
      | (if ($out | length) == 1 then
          "\($out[0].name)'s week is used up (\($out[0].reset_text)): if the coordinator runs on \($out[0].name)"
        else "\($weeks[:-1] | join(", ")) and \($weeks[-1]) are used up: if the coordinator runs on one of them" end)
      + " it is waiting for that, so stop it and start it with claude-coordinator on another model (sops/models.md). Otherwise it \($stalled)"
    end;

# A text cut to <n> characters, its end marked: health_cut($n)
def health_cut($n): if length > $n then .[:$n - 3] + "..." else . end;

# Minutes since the UTC time (the input) at $now: health_age($now)
def health_age($now): ($now - health_epoch) / 60 | floor;

# A UTC time in Discord's markup, relative or as a clock time, and in plain text.
def health_rel: "<t:\(health_epoch):R>";
def health_at: "<t:\(health_epoch):t>";
# How far a UTC time that is ahead of $now (health_ahead) is ahead, in words: health_ahead_by($now)
def health_ahead_by($now): "\(-health_age($now)) minutes ahead of this machine's clock";
# A time for a line in Discord's markup and for plain text. One ahead of $now says so in words,
# since Discord would show it as a time to come; in plain text one less far ahead is 0 minutes ago.
def health_line_rel($now): if health_ahead($now) then health_ahead_by($now) else health_rel end;
def health_plain_rel($now):
  "\(.) (\(if health_ahead($now) then health_ahead_by($now) else "\([health_age($now), 0] | max) minutes ago" end))";

def health_runs: "\(.) run\(if . == 1 then "" else "s" end)";

# A UTC time as hours and minutes in the zone of the jq process's TZ, which the caller sets to
# Daniel's zone (bin/lib/team.sh's daniel_zone), as the heartbeat's other posts write it, with
# " UTC" after it when the caller's DANIEL_ZONE_FALLBACK is set (the zone could not be read):
# health_clock
def health_clock: (health_epoch | strflocaltime("%H:%M")) + (if ($ENV.DANIEL_ZONE_FALLBACK // "") != "" then " UTC" else "" end);

# Discord's limit on a message, less room for the line an alert's edit adds when it resolves.
def health_alert_limit: 2000 - ("\n-# Resolved at 00:00." | length);

# A reason as the end of a sentence: its own last full stop left off.
def health_sentence: rtrimstr(".");

# The view for a machine that keeps no health, one whose record is unknown, and one whose
# problems are known, with or without problems.
def health_not_holding($machine):
  {schema: "team-health/1", machine: $machine, holding: false, ok: true, line: null, text: null, problems: []};

def health_unknown($machine; $why):
  {schema: "team-health/1", machine: $machine, holding: true, ok: false,
   line: "**Health**: unknown - \($why | health_cut(150))",
   text: "Health: unknown - \($why | health_cut(150))",
   problems: [{key: "record", since: null, text: "health unknown: \($why | health_cut(150))", alerting: false, sweep: null}]};

# Each problem of the record (the input) at $now, in the view's order, as {key, since, alerting,
# sweep, line, text}; $lease is the lease record: health_problems($lease; $now; $limits)
def health_problems($lease; $now; $limits):
  . as $rec
  | ($limits.stale_minutes * 60) as $stale
  | ($rec.steps // {}) as $steps
  # When the heartbeat was last seen: its last run's start, or the lease record's later write. A
  # stamp ahead of $now is no sighting: it would hide a heartbeat that stopped until the clock
  # caught up. With no other, the problem names the latest of those ahead.
  | ([$rec.last_run.start, $lease.written_at] | map(strings)) as $stamps
  | ($stamps | map(select(health_ahead($now) | not)) | max) as $sighting
  | ($sighting // ($stamps | max)) as $seen
  # When this holding of the lease began. A taken_at ahead of $now, as a clock put back since the
  # take leaves it, dates nothing: every record would read as written before it.
  | ($lease.taken_at | if type == "string" and (health_ahead($now) | not) then . else null end) as $taken
  # A run of this holding whose record has no end yet is still going, or was killed before it
  # could say so; the record is first written after the lease step, so a renewal in that run
  # may be later than its start.
  | ($rec.last_run.start | strings) as $start
  | ($start != null and $rec.last_run.end == null and ($taken == null or $start >= $taken)) as $going
  | (if $sighting == null or $now - ($sighting | health_epoch) > $stale then
      [{key: "heartbeat", since: $seen, alerting: true, sweep: "checkpoint-stale",
        line: (if $going then "a heartbeat run started \($start | health_line_rel($now)) has not ended"
               else "the heartbeat last ran \(if $seen then $seen | health_line_rel($now) else "never" end)" end),
        text: (if $going then "a heartbeat run started \($start | health_plain_rel($now)) has not ended"
               else "the heartbeat last ran \(if $seen then $seen | health_plain_rel($now) else "never" end)" end)}]
    else [] end) as $heartbeat
  | (if $rec.offline then
      [{key: "offline", since: $rec.offline.since, alerting: false, sweep: null,
        line: "GitHub unreachable since \($rec.offline.since | health_at), the team is holding",
        text: "GitHub unreachable since \($rec.offline.since), the team is holding"}]
    else [] end) as $offline
  | (if $rec.login_refused then
      [{key: "login-refused", since: $rec.login_refused.since, alerting: true, sweep: "health",
        line: "GitHub refuses \($rec.machine)'s login since \($rec.login_refused.since | health_at)",
        text: "GitHub refuses \($rec.machine)'s login since \($rec.login_refused.since)"}]
    else [] end) as $refused
  # A record written before this holding began (the lease's taken_at, which a take or a steal
  # sets and a renewal keeps) says nothing of its checkpoints until the first run is overdue,
  # which the heartbeat problem says; a lease record with no taken_at, or one ahead of $now, hides
  # nothing.
  | ($taken != null and ($rec.written // "") < $taken) as $before
  | (if ($heartbeat + $offline + $refused | length) > 0 or $before then []
    else
      $steps.checkpoint as $failing
      | $rec.last_checkpoint as $good
      | ($good | health_ahead($now)) as $ahead
      | ($good == null or $ahead or $now - ($good | health_epoch) > $stale) as $old
      | (first(health_steps[:index("checkpoint")][] as $s | $steps[$s] // empty | "\($s): \(.reason)")
          // "the checkpoint step did not run") as $why
      | if $failing then
          [{key: "checkpoint", since: $failing.since, alerting: ($failing.runs >= $limits.runs or $old),
            sweep: "checkpoint-stale",
            line: "checkpoint failing since \($failing.since | health_at) (\($failing.runs | health_runs)): \($failing.reason | health_cut(150))",
            text: "checkpoint failing since \($failing.since) (\($failing.runs | health_runs)): \($failing.reason | health_cut(150))",
            alert: ("Checkpoints are failing on \($rec.machine) since \($failing.since | health_clock) (\($failing.runs | health_runs)): "
              + ($failing.reason // "no reason given" | health_sentence)
              + (if ($failing.more // 0) > 0 then ", and \($failing.more) more" else "" end) + ". "
              + (if $good then "Work since the last good one (\($good | health_clock)) is on this machine only."
                 else "No checkpoint has worked yet, so all work is on this machine only." end))}]
        elif $old then
          [{key: "checkpoint", since: $good, alerting: true, sweep: "checkpoint-stale",
            line: ((if $ahead then "the last good checkpoint is stamped \($good | health_ahead_by($now))"
              else "no good checkpoint \(if $good then "since \($good | health_rel)" else "yet" end)" end)
              + ": \($why | health_cut(150))"),
            text: ((if $ahead then "the last good checkpoint is stamped \($good | health_plain_rel($now))"
              else "no good checkpoint \(if $good then "since \($good | health_plain_rel($now))" else "yet" end)" end)
              + ": \($why | health_cut(150))"),
            alert: ((if $ahead then "The last good checkpoint on \($rec.machine) is stamped \($good | health_ahead_by($now))"
              else "No good checkpoint on \($rec.machine) "
                + (if $good then "since \($good | health_clock) (\($good | health_age($now)) minutes)" else "yet" end) end)
              + ": \($why | health_sentence).")}]
        else [] end
    end) as $checkpoint
  # No session named coordinator, as the last step that could read the list saw it, alerting on
  # the second run in a row; it names no sweep kind, since it is about the coordinator itself.
  | (if ($rec.coordinator | type) == "object" and $rec.coordinator.live == false and ($before | not) then
      $rec.coordinator as $c
      | [{key: "coordinator", since: $c.since, alerting: ($c.runs >= $limits.runs), sweep: null,
          line: "no coordinator session since \($c.since | health_at)",
          text: "no coordinator session since \($c.since)",
          alert: "No coordinator session is live on \($rec.machine) since \($c.since | health_clock): workers' reports and your messages go unread until one runs. Start it with claude-coordinator."}]
    else [] end) as $coordinator
  # No session named assistant, as the same step saw it, alerting on the second run in a row, its
  # alert saying Daniel's messages in #assistant go unread; no sweep kind either. The heartbeat
  # never starts one.
  | (if ($rec.assistant | type) == "object" and $rec.assistant.live == false and ($before | not) then
      $rec.assistant as $a
      | [{key: "assistant", since: $a.since, alerting: ($a.runs >= $limits.runs), sweep: null,
          line: "no assistant session since \($a.since | health_at)",
          text: "no assistant session since \($a.since)",
          alert: "No assistant session is live on \($rec.machine) since \($a.since | health_clock): your messages in #assistant go unread until one runs. Start it with claude-assistant."}]
    else [] end) as $assistant
  # The sweep's findings seen at every look for the unattended minutes with no line of someone
  # attending logged since the time each is dated from: the coordinator is live but leaves them.
  # Alerting by definition; no sweep kind, since it is about the coordinator itself. Not raised
  # beside the coordinator problem, whose alert says why nothing is attended, nor before this
  # holding began, nor when the last run made no look, nor beside the heartbeat problem, since a
  # heartbeat that has not run for the stale minutes has not seen the findings at every run. A last
  # event ahead of $now was logged before the clock was put back, so it is not one logged since:
  # health_fold dates every finding anew at the first look that finds the last look or a newly read
  # event ahead.
  | ($rec.ledger.last_event | if type == "string" and (health_ahead($now) | not) then . else null end) as $logged
  | (($rec.findings_at | type) == "string" and $heartbeat == []) as $looked
  | (if $before or $coordinator != [] or ($looked | not) then []
    else
      [$rec.findings | arrays | .[] | objects | select((.since | type) == "string"
        and $now - (.since | health_epoch) >= $limits.unattended_minutes * 60
        and ($logged == null or $logged <= .since))] as $left
      | if $left == [] then []
        else
          ($left | map(.since) | min) as $since
          | ($left | length) as $n
          | "\($n) finding\(if $n == 1 then "" else "s" end)" as $count
          | [{key: "unattended", since: $since, alerting: true, sweep: null,
              line: "the coordinator has left \($count) unattended since \($since | health_at)",
              text: "the coordinator has left \($count) unattended since \($since)",
              alert: ("The coordinator on \($rec.machine) has left \($count) unattended for over an hour, with nothing logged since \($logged // $since | health_clock): "
                + ($left[0].text // "a finding with no text" | health_sentence)
                + (if $n > 1 then "; and \($n - 1) more" else "" end)
                + ". " + ($rec.models_out | health_remedy))}]
        end
    end) as $unattended
  # The cores, or the team's base, full, or the team held to its base by the CPU allowance, for the
  # cores minutes, as the capacity step last read them: new work has waited that long. Alerting; no
  # sweep kind, since there is nothing for the coordinator to fix. A read over the stale minutes old
  # or ahead of $now, as a step that stopped working or a clock put back leaves one, raises nothing,
  # nor does a record written before this holding began.
  | ($rec.cores | if type == "object" then . else {} end) as $c
  | (if ($before | not) and $c.full == true and ($c.since | type) == "string"
        and ($c | health_read_fresh($now; $stale))
        and $now - ($c.since | health_epoch) >= $limits.cores_minutes * 60 then
      (if $c.why == "team" then "the team's base has been full"
       elif $c.why == "allowance" then "the team has been held to its base"
       else "the cores have been full" end) as $full
      | [{key: "cores", since: $c.since, alerting: true, sweep: null,
        line: "\($full) since \($c.since | health_at)",
        text: "\($full) since \($c.since)",
        alert: (if $c.why == "team" then
            "The team on \($rec.machine) has been at its base since \($c.since | health_clock), so new tasks and stowed ones wait while the work in flight goes on: \($c.says). "
            + "\($c.open) session\(if $c.open == 1 then " is" else "s are" end) open. "
            + "To let more in, raise session_share or base_cores in ~/.config/agent-team/capacity.json on \($rec.machine)."
          elif $c.why == "allowance" then
            "The team on \($rec.machine) has been held to its base since \($c.since | health_clock), so new tasks and stowed ones wait while the work in flight goes on: \($c.says)."
          else
            "The cores on \($rec.machine) have been full since \($c.since | health_clock), so new tasks and stowed ones wait while the work in flight goes on: \($c.says). "
            + "To let more in, raise load_per_core in ~/.config/agent-team/capacity.json on \($rec.machine)."
          end)}]
    else [] end) as $cores
  # The host's limit, as the last record read says, by the same marks of age as the cores, so one
  # that a stopped level step left raises nothing. Alerting when the limit shrank the allowance: one
  # that comes back in the same episode is shown, and was told when the episode began.
  | ($rec.host | if type == "object" then . else {} end) as $h
  | (if ($before | not) and ($h.since | type) == "string"
        and ($h | health_read_fresh($now; $stale))
        and ($h.figure | type) == "number" and ($h.shrink | type) == "number" then
      [{key: "host", since: $h.since, alerting: ($h.shrunk == true), sweep: null,
        line: "the host has limited this machine since \($h.since | health_at)",
        text: "the host has limited this machine since \($h.since)",
        alert: ("The host of \($rec.machine) has limited it since \($h.since | health_clock), so nothing heavy starts there until that lifts: \($h.says). "
          + "The CPU allowance is now \($h.figure * $h.shrink * 10 | round / 10) of its \($h.figure) core-hours; to reset it, change allowance_core_hours in ~/.config/agent-team/capacity.json on \($rec.machine).")}]
    else [] end) as $host
  # A run that has waited an hour for CPU allowance, by the same marks of age. One alert stands
  # until no read has found such a run for the quiet minutes; a sweep finding only while the newest
  # does.
  | ($rec.allowance_wait | if type == "object" then . else {} end) as $w
  | (if ($before | not) and ($w.since | type) == "string" and ($w.last | type) == "string"
        and ($w | health_read_fresh($now; $stale))
        and $now - ($w.last | health_epoch) < $limits.allowance_quiet_minutes * 60 then
      [{key: "allowance", since: $w.since, alerting: true, sweep: (if $w.waiting then "health" else null end),
        line: "a run waited an hour or more for CPU allowance, last at \($w.last | health_at)",
        text: (if $w.waiting then $w.says else "a run waited an hour or more for CPU allowance, last at \($w.last)" end),
        alert: "On \($rec.machine) \($w.says)."}]
    else [] end) as $allowance
  | (($rec.ledger.count // 0) > 0 and $steps.ledger != null) as $unparsed
  | (if $unparsed then
      $rec.ledger as $l
      | ("\($l.count) ledger line\(if $l.count == 1 then "" else "s" end) no reader can parse") as $what
      | ("line \($l.bad_lines[:10] | map(tostring) | join(", "))\(if $l.count > 10 then ", and \($l.count - 10) more" else "" end)") as $where
      | [{key: "ledger", since: $steps.ledger.since, alerting: true, sweep: "health", line: $what,
          text: "\($what) (\($where))",
          alert: ((if $l.count == 1 then ["", "it"] else ["s", "them"] end) as [$s, $it]
            | "ledger.jsonl on \($rec.machine) holds \($l.count) line\($s) no reader can parse (\($where)), so every reader skips \($it): team-log --check names \($it).")}]
    else [] end) as $ledger
  | ($steps | keys_unsorted
      | map(select(. != "checkpoint" and (. != "ledger" or ($unparsed | not))))
      | sort_by(. as $name | (health_steps | index($name)) // 999, .)
      | map(. as $name | $steps[$name]
          | ($name == "services") as $services_step
          | (.runs >= (if $services_step then $limits.runs else $limits.step_runs end)) as $alerting
          | {key: "step-\($name)", since: .since, alerting: $alerting, sweep: (if $alerting then "health" else null end),
             line: "\($name) failing since \(.since | health_at) (\(.runs | health_runs)): \(.reason // "no reason given" | health_cut(150))",
             text: "\($name) failing since \(.since) (\(.runs | health_runs)): \(.reason // "no reason given" | health_cut(150))"}
            # A stopped service is the coordinator's to put back, so it posts Daniel nothing.
            + if $services_step then {}
              else {alert: "The heartbeat's \($name) step has failed \(.runs | health_runs) in a row on \($rec.machine), since \(.since | health_clock): \(.reason // "no reason given" | health_sentence)."} end)) as $others
  | $heartbeat + $offline + $refused + $checkpoint + $coordinator + $assistant + $unattended + $cores
    + $host + $allowance + $ledger + $others
  | map(.sweep = (if .alerting then .sweep else null end));

# The alerts the record (the input) calls for at $now: each alerting problem that has an alert text
# (checkpoint, coordinator, assistant, unattended, cores, host, allowance, ledger and step-<name>;
# heartbeat, offline, login-refused and step-services post none here), as {key, since, text}, the
# text cut to health_alert_limit: health_alerts($lease; $now; $limits)
def health_alerts($lease; $now; $limits):
  [health_problems($lease; $now; $limits)[] | select(.alerting and (.alert | type) == "string")
    | {key, since, text: (.alert | health_cut(health_alert_limit))}];

# The alerts to judge at $now, from the record (the input), as team notice judge's problems for the
# health source (team-timers' alerts step): health_alerts' list, each {key, since, text}, or null
# when no judging may happen. Only on the holder, so a machine that does not hold judges nothing,
# and nothing while a heartbeat, offline or login-refused problem stands (a run that has outlasted
# the stale minutes, say), since each hides the checkpoint problem without saying it has ended; null
# for a record that is not team-health/1 too:
# health_alert_wanted($lease; $fenced; $machine; $now; $limits)
def health_alert_wanted($lease; $fenced; $machine; $now; $limits):
  if ($lease | type) != "object" or $lease.holder != $machine or $lease.state != "held" or $fenced
    or type != "object" or .schema != "team-health/1" then
    null
  elif any(health_problems($lease; $now; $limits)[]; .key == "heartbeat" or .key == "offline" or .key == "login-refused") then
    null
  else
    health_alerts($lease; $now; $limits)
  end;

# The view (team-timers health --json) from the record's text $raw (null when there is none), the
# lease record $lease (null when there is none), whether $fenced, this $machine, $now (seconds)
# and $limits: {schema, machine, holding, ok, line (Discord's markup), text (plain), problems,
# each {key, since, text, alerting, sweep}}. Read-only: computed, never stored.
def health_view($raw; $lease; $fenced; $machine; $now; $limits):
  if ($lease | type) != "object" or $lease.holder != $machine or $lease.state != "held" or $fenced then
    health_not_holding($machine)
  elif $raw == null then
    health_unknown($machine; "no health record yet; the heartbeat writes one each run")
  else
    ($raw | try fromjson catch null) as $rec
    | if ($rec | type) != "object" or $rec.schema != "team-health/1" then
        health_unknown($machine; "the health record is not a team-health/1 record (the heartbeat's next run writes it again)")
      else
        ($rec | health_problems($lease; $now; $limits)) as $problems
        | ((if $rec.coordinator.live == true then ", coordinator live" else "" end)
          + (if $rec.assistant.live == true then ", assistant live" else "" end)) as $sessions
        | if $problems == [] then
            {schema: "team-health/1", machine: $machine, holding: true, ok: true,
             line: ("-# Health: ok - last checkpoint \($rec.last_checkpoint | if . then health_rel else "never" end), lease renewed \($rec.lease_renewed | if . then health_rel else "never" end)\($sessions)"
               | health_cut(500)),
             text: ("Health: ok - last checkpoint \($rec.last_checkpoint | if . then health_plain_rel($now) else "never" end), lease renewed \($rec.lease_renewed | if . then health_plain_rel($now) else "never" end)\($sessions)"
               | health_cut(500)),
             problems: []}
          else
            {schema: "team-health/1", machine: $machine, holding: true, ok: false,
             line: ("**Health**: " + ($problems | map(.line) | join("; ")) | health_cut(500)),
             text: ("Health: " + ($problems | map(.text) | join("; ")) | health_cut(500)),
             problems: ($problems | map({key, since, text, alerting, sweep}))}
          end
      end
  end;
