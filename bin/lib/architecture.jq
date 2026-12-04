# The weekly architecture review: when one is due, by its schedule and by the Rust steps that
# landed, for bin/lib/architecture status and team-sweep's architecture-due finding. Used through
# ledger_jq --include architecture in team.sh, over every ledger event as one array, with the rows
# rust_core_steps in team.sh reads from docs/rust-core.md's steps table; bin/lib/architecture's
# header documents the fields and the rule.
include "ledger";

# The steps table's rows that name their task, from rust_core_steps' lines ($rows, one string):
# {steps, error}, steps each {step, task} for a row whose Done by is T<n>, in table order, the
# step a number when its cell is one; error null, or why the table cannot be read, steps then [].
def architecture_steps($rows):
  ($rows | split("\n")) as $lines
  | def failed($why): {steps: [], error: $why};
  if ($lines[0] // "") != "doc" then failed("cannot read docs/rust-core.md")
  elif (any($lines[]; . == "open") | not) then failed("docs/rust-core.md has no <!-- data: steps --> marker")
  elif (any($lines[]; . == "close") | not) then failed("docs/rust-core.md's steps table has no closing marker")
  else
    [$lines[] | select(startswith("|")) | split("|") | .[1:-1] | map(trim)
     | select(all(.[]; test("^:?-+:?$")) | not)] as $table
    | ($table[0] // []) as $head
    | ($head | index("Step")) as $step
    | ($head | index("Done by")) as $by
    | if $step == null then failed("docs/rust-core.md's steps table has no Step column")
      elif $by == null then failed("docs/rust-core.md's steps table has no Done by column")
      else {steps: [$table[1:][] | {step: (.[$step] | tonumber? // .), task: .[$by]}
          | select(.task | type == "string" and test("^T[1-9][0-9]*$"))], error: null}
      end
  end;

# Whether an event opens an architecture review task: an opened event with the path architecture.
def architecture_opened: .event == "opened" and .path == "architecture";

# bin/lib/architecture status's JSON, from architecture_steps' object ($steps). The schedule is the
# latest architecture-schedule, on while every_hours is above 0. The last review is the latest
# architecture task that ran (retro_ran: a launch, or no closed yet); running, the latest one still
# open. A step lands when its Done by task has a closed, listed when that closed comes after the
# last review's opening in the ledger, or always when no review ran. The next review is due
# every_hours after the later of the schedule's time and the last review's opening. It is due when
# scheduled, none is running, and that time is past (weekly) or a step is listed (step <n>
# (T<m>)), since the earliest of those: the next time, or each step's close, or the schedule's
# time when that is later.
def architecture_status($steps):
  . as $events
  | [to_entries[] | select(.value | architecture_opened) | .value + {i: .key}] as $reviews
  | ($events | map(select(.event == "architecture-schedule")) | last
     | if . != null and (.every_hours | type) == "number" and .every_hours > 0 then {every_hours, since: .ts, discord_message, task}
       else null end) as $schedule
  | ([$reviews[] | select(retro_ran($events))] | last) as $last
  | ([$reviews[] | .task as $task | select($events | map(select(.task == $task)) | task_status == "open")] | last | .task) as $running
  | ($steps.steps | map(.task)) as $step_tasks
  | (if $step_tasks == [] then {}
     else reduce (to_entries[] | select(.value.event == "closed" and (.value.task | IN($step_tasks[])))) as $e
       ({}; .[$e.value.task] //= {i: $e.key, ts: $e.value.ts}) end) as $closed
  | [$steps.steps[] | . as $s | $closed[$s.task]
     | select(. != null and .i > ($last.i // -1)) | {step: $s.step, task: $s.task, closed: .ts}] as $landed
  | (if $schedule == null then null
     else ([$schedule.since, ($last.ts // empty)] | max | fromdate) + $schedule.every_hours * 3600 | floor | todate end) as $next
  | ($next != null and now >= ($next | fromdate)) as $weekly
  | ($schedule != null and $running == null and ($weekly or $landed != [])) as $due
  | {schema: "team-architecture-status/1",
     schedule: $schedule,
     last: ($last | if . == null then null else .task as $task
       | {task: $task, opened: .ts, status: ($events | map(select(.task == $task)) | task_status)} end),
     running: $running,
     steps: $landed,
     steps_error: $steps.error,
     next: $next,
     due: $due,
     reasons: (if $due then (if $weekly then ["weekly"] else [] end) + [$landed[] | "step \(.step) (\(.task))"] else [] end),
     since: (if $due then [(if $weekly then $next else empty end), ($landed[] | [.closed, $schedule.since] | max)] | min
       else null end)};

# team-sweep's architecture-due finding, from architecture_status' JSON: one while a review is due,
# else none.
def architecture_due_finding:
  select(.due)
  | {task: null, kind: "architecture-due", session: null, name: null, next: "run the architecture-review skill",
     text: "architecture review due since \(.since) (\(.reasons | join(", ")), every \(.schedule.every_hours)h, last review \(.last.task // "none")): run the architecture-review skill"};

# bin/lib/architecture status's text form, from its JSON: one line, then a steps_error line when the
# steps table could not be read.
def architecture_status_text:
  (if .last == null then "" else " Last: \(.last.task), opened \(.last.opened), \(.last.status)." end) as $last
  | (if .running == null then "" else " Running \(.running)." end) as $running
  | (if .steps == [] then "" else " Landed: \([.steps[] | "step \(.step) (\(.task), closed \(.closed))"] | join(", "))." end) as $landed
  | (if .schedule == null then "Architecture reviews are not scheduled." + $last + $running + $landed
     else "Architecture reviews every \(.schedule.every_hours)h since \(.schedule.since) (Discord \(.schedule.discord_message))."
       + (if .last == null then " No review yet." else $last end) + $landed
       + if .running != null then $running
         elif .due then " Due since \(.since) (\(.reasons | join(", ")))."
         else " Next due \(.next)." end
     end)
  + (if .steps_error == null then "" else "\nsteps_error: \(.steps_error)" end);
