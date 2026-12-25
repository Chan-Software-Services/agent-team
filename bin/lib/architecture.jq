# The weekly architecture review: when one is due, by its schedule and by the Rust steps that
# landed, for bin/lib/architecture status and team-sweep's architecture-due finding, and the facts
# its planner reads, for bin/lib/architecture digest and its text form. Used with --include
# architecture (bin/lib/ledger-read.sh), over an array of ledger events: every one through ledger_jq
# for bin/lib/architecture, and for the sweep those ledger_read's mode sweep keeps, so
# architecture_status reads no event of a closed task but the kinds that mode names. It takes the
# rows rust_core_steps in team.sh reads from docs/rust-core.md's steps table;
# bin/lib/architecture's header documents the fields and the rules. ledger_jq cuts it down with
# ledger.jq, so it is laid out as that is, and no definition here has the name and arity of one
# there.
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

# Every architecture review's opened event, with its place i in the ledger, in ledger order.
def architecture_reviews: [to_entries[] | select(.value | architecture_opened) | .value + {i: .key}];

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
  architecture_reviews as $reviews
  | events_of([$reviews[].task]) as $theirs
  | (map(select(.event == "architecture-schedule")) | last
     | if . != null and (.every_hours | type) == "number" and .every_hours > 0 then {every_hours, since: .ts, message, task}
       else null end) as $schedule
  | ([$reviews[] | select(retro_ran($theirs))] | last) as $last
  | ([$reviews[] | .task as $task | select($theirs | map(select(.task == $task)) | task_status == "open")] | last | .task) as $running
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
  | {schema: "team-architecture-status/2",
     schedule: $schedule,
     last: ($last | if . == null then null else .task as $task
       | {task: $task, opened: .ts, status: ($theirs | map(select(.task == $task)) | task_status)} end),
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
     else "Architecture reviews every \(.schedule.every_hours)h since \(.schedule.since) (Discord \(.schedule.message | door_id))."
       + (if .last == null then " No review yet." else $last end) + $landed
       + if .running != null then $running
         elif .due then " Due since \(.since) (\(.reasons | join(", ")))."
         else " Next due \(.next)." end
     end)
  + (if .steps_error == null then "" else "\nsteps_error: \(.steps_error)" end);

# The digest: the facts an architecture review starts from, for bin/lib/architecture digest, whose
# header documents its sections and fields.

# The baselines of the four numbers, from the report of 2026-12-03 (H313 Q17).
def architecture_baselines: {reviews_per_task: 3, notes_share: 26, fix_chain: 3, pauses: 0};

# A task id's number, for ordering tasks.
def architecture_number: .[1:] | tonumber;

# The median of an array of numbers: the middle one, or the mean of the middle two; null for none.
def architecture_median:
  sort | length as $n
  | if $n == 0 then null elif $n % 2 == 1 then .[($n - 1) / 2] else (.[$n / 2 - 1] + .[$n / 2]) / 2 end;

# The port map's path rows, each {path, step}, from the lines of its tables (bin/lib/architecture's
# awk: "open" at each table's marker, then the table's "|" rows): the first cell less its
# backticks, and the cell under the table's Step heading; a table with no Step heading gives none.
def architecture_port_map($rows):
  reduce ($rows | split("\n")[]) as $line ({rows: [], head: false, step: null};
    if $line == "open" then .head = true | .step = null
    elif ($line | startswith("|") | not) then .
    else ($line | split("|") | .[1:-1] | map(trim)) as $cells
      | if all($cells[]; test("^:?-+:?$")) then .
        elif .head then .head = false | .step = ($cells | index("Step"))
        elif .step == null then .
        else .rows += [{path: ($cells[0] | ltrimstr("`") | rtrimstr("`")), step: $cells[.step]}] end
    end)
  | .rows;

# Whether a path is one of $paths or under one of them that ends /.
def architecture_under($paths): . as $path | any($paths[] as $p | $path == $p or (($p | endswith("/")) and ($path | startswith($p))); .);

# A file's port map row: the row naming its path, or a directory's row (a path ending /) holding
# it; null for none.
def architecture_row($map):
  . as $path | first($map[] | select(.path as $row | $path | architecture_under([$row]))) // null;

# Whether a file, with its port map row, is in an architecture review's scope (H313 Q2): under
# crates/, its row's step - or after, or no row; a step's number means that step ports or deletes
# it.
def architecture_in_scope($row): startswith("crates/") or $row == null or ($row.step | IN("-", "after"));


# git log's commits, from its text (--format=%x1e%ct%x09%s --name-only): each {ts, subject, files},
# ts the commit's time in seconds.
def architecture_commits:
  [split("\u001e")[1:][] | split("\n") as $lines
   | $lines[0] | capture("^(?<ct>[0-9]+)\t(?<subject>.*)$")
   | {ts: (.ct | tonumber), subject, files: [$lines[1:][] | select(. != "")]}];

# Each file's count of commits, from an array of git log's commits: {path: count}.
def architecture_touches: [.[].files[]] | group_by(.) | map({key: .[0], value: length}) | from_entries;

# git grep -c's count of lines of each text file at origin/$base, from its text: each {path, lines}.
def architecture_lines($base):
  [split("\n")[] | ltrimstr("origin/\($base):") | capture("^(?<path>.+):(?<lines>[0-9]+)$") | {path, lines: (.lines | tonumber)}];

# A frontmatter list as written in an ADR ([a, "b"]), as its entries.
def architecture_list: ltrimstr("[") | rtrimstr("]") | split(",") | map(trim | ltrimstr("\"") | rtrimstr("\"")) | map(select(. != ""));

# A file's front matter keys, over its lines, as {key: value}: of the lines between a first line
# "---" and the next, or the file's end with none closing, the first of a key given twice; from,
# a comma-joined list of tasks, as an array.
def architecture_front:
  (if .[0] == "---" then .[1:] | .[:index("---") // length] else [] end)
  | [.[] | capture("^(?<key>[a-z_]+): *(?<value>.*)$")] | reverse | from_entries
  | .from = (.from // null | if . == null then [] else split(",") | map(trim) end);

# The ADRs and the queue items of the files before proposals read, each {kind, file, task, keys,
# lines}, from $files ({path: [line]}), the code checkout $code and the team home $home, keys being
# architecture_front's: kind adr for <code>/docs/adr/<file>, and taken, with its task, for
# <home>/tasks/T<n>/queued/<file>; sorted by kind and file.
def architecture_cards($files; $code; $home):
  [$files | to_entries[] | .key as $path | .value as $lines
   | if ($path | startswith("\($code)/docs/adr/")) then {kind: "adr", file: ($path | ltrimstr("\($code)/docs/adr/")), task: null}
     else $path | ltrimstr("\($home)/tasks/") | capture("^(?<task>T[1-9][0-9]*)/queued/(?<file>[^/]+)$") | {kind: "taken", file, task} end
   | . + {keys: ($lines | architecture_front), lines: $lines}]
  | sort_by(.kind, .file);

# Whether an asked event is a design pause's: its id design-<head8>, as team-next asks it, which
# tells it from a planner's design questions of other ids.
def architecture_pause: .id | tostring | test("^design-[0-9a-f]{8}$");

# The findings section, from team findings list --json's answer ({findings: [...]}) and the
# window's bounds in epoch seconds: items, each review-notes proposal holding a pending finding, in
# name order, with the tasks of its pending findings and each of them {finding, n, scope, design,
# text, review}, in the order teamd recorded them; and expired, each finding that expired in the
# window, {finding, task, n, scope, ended, proposal}.
def architecture_findings($listed; $from; $to):
  def note: {finding, n: .number, scope: .note, design, text: (.text // null), review: (.head // null)};
  {items: [$listed.findings[] | select(.state == "pending")]
     | group_by(.proposal // .recorded_in)
     | sort_by(.[0] | .proposal // .recorded_in | [(capture("-(?<k>[0-9]+)$").k // "1" | tonumber), .])
     | map({proposal: (.[0] | .proposal // .recorded_in), from: (map(.task) | unique), notes: map(note)}),
   expired: [$listed.findings[] | select(.state == "expired" and .ended != null)
     | select((.ended | fromdate) > $from and (.ended | fromdate) <= $to)
     | {finding, task, n: .number, scope: .note, ended, proposal: (.proposal // .recorded_in)}]};

# The open proposals of team queue list --json's answer, ready, waiting or unranked, in the order
# proposed: each of kind rule, as {proposal, project, summary, state}, and each of kind redesign
# whose waits names the architecture review, as {proposal, from, summary}; each null when the queue
# was not read.
def architecture_rules($queue):
  if $queue == null then null
  else [($queue.ready + $queue.waiting + $queue.unranked)[] | select(.kind == "rule")]
    | sort_by(.proposed) | map({proposal, project, summary, state}) end;
def architecture_redesigns($queue):
  if $queue == null then null
  else [($queue.ready + $queue.waiting + $queue.unranked)[]
      | select(.kind == "redesign" and (.waits.text // "" | test("architecture review")))]
    | sort_by(.proposed) | map({proposal, from, summary}) end;

# The review-notes proposals a task opened, over the ledger's proposal-proposed, proposal-amended
# and proposal-opened lines as one text (the team's own among them, which ledger_events leaves
# out): each {task, from}, its kind and from as proposed or last amended.
def architecture_opened_notes($lines):
  reduce ($lines | split("\n")[] | fromjson? | objects) as $e ({};
    if $e.event == "proposal-proposed" then .[$e.proposal] = {kind: $e.kind, from: ($e.from // [])}
    elif .[$e.proposal] == null then .
    elif $e.event == "proposal-amended" then
      .[$e.proposal] += ($e | with_entries(select(.key | IN("kind", "from"))) | .from //= [])
    elif $e.event == "proposal-opened" then .[$e.proposal].task = $e.task
    else . end)
  | [.[] | select(.kind == "review-notes" and .task != null) | {task, from}];

# Each task's parents in a fix chain, from architecture_cards and architecture_opened_notes: the
# from tasks of each review-notes proposal it opened or item in its tasks/T<n>/queued/, as
# {T<n>: [T<m>]}.
def architecture_parents($cards; $notes):
  reduce (($cards[] | select(.kind == "taken" and (.file | test("review-notes"))) | {task, from: .keys.from}),
      $notes[]
      | .from |= [.[] | select(test("^T[1-9][0-9]*$"))]
      | select(.task | test("^T[1-9][0-9]*$"))) as $item
    ({}; .[$item.task] = ((.[$item.task] // []) + $item.from | unique));

# Each follow-up's depth and chain, from architecture_parents, as {T<n>: {depth, chain}}: a task
# with a parent of a lower number is one deeper than its deepest such parent, a task with none being
# at depth 1, and its chain runs from that task with none to it, so the depth counts its tasks.
def architecture_depths($parents):
  reduce ($parents | keys_unsorted | sort_by(architecture_number))[] as $task ({};
    . as $known
    | ([$parents[$task][] | select(architecture_number < ($task | architecture_number))
        | {depth: ($known[.].depth // 1), chain: ($known[.].chain // [.])}] | sort_by(.depth) | last) as $deepest
    | if $deepest == null then . else .[$task] = {depth: ($deepest.depth + 1), chain: ($deepest.chain + [$task])} end);

# bin/lib/architecture digest's JSON, over every ledger event, or null when $in.task names a task
# that is no architecture review. $in holds what the caller read: task (T<n>, or null for a dry
# run), rows (rust_core_steps' lines), port_map (the port map tables' lines), log (git log's text
# for architecture_commits), lines (git grep -c's text), base (agent-team's base, or null),
# git_error (null, or why the history was not read), files (the ADRs' and taken queue items'
# lines, {path: [line]}), code (the code checkout), team_home, reports (the tasks with a
# tasks/T<n>/scratch/report.md), findings (team findings list --json's answer, or null when not
# read), findings_error (null, or why), queue (team queue list --json's answer, or null when not
# read), queue_error (null, or why) and proposals (the ledger's lines architecture_opened_notes
# reads).
def architecture_digest($in):
  . as $events
  | if $in.task != null and (any($events[]; .task == $in.task and architecture_opened) | not) then null
    else opened_window(architecture_reviews; $in.task) as $w
    | [to_entries[] | .value + {i: .key}][$w.start:$w.end] as $span
    | ($w.since | if . == null then 0 else fromdate end) as $from
    | ($w.until | fromdate) as $to
    | architecture_steps($in.rows) as $steps
    | architecture_port_map($in.port_map) as $map
    | architecture_cards($in.files; $in.code; $in.team_home) as $cards
    | (reduce ($events[] | select(.event == "opened")) as $e ({}; .[$e.task] = $e.title)) as $titles
    | ($events | map(select(.event == "review") | .task) | group_by(.) | map({key: .[0], value: length}) | from_entries) as $reviewed
    | ([$span[] | select(.event == "closed") | .task] | unique | map($reviewed[.] // 0) | map(select(. > 0))) as $counts
    | [$span[] | select(.event == "opened" and .path != "topic")] as $opened
    | ([$opened[] | select(.title | tostring | test("review notes"; "i"))] | length) as $notes
    | architecture_depths(architecture_parents($cards; architecture_opened_notes($in.proposals))) as $depths
    | ([$span[] | select(.event == "opened") | .task | {task: ., at: $depths[.]} | select(.at != null)]
       | sort_by(.at.depth, (.task | architecture_number)) | last | .at) as $chain
    | [$span[] | select(.event == "asked" and architecture_pause)] as $asks
    | ($in.log | architecture_commits) as $commits
    | [$commits[] | select(.ts > $from and .ts <= $to)] as $window
    | ($window | architecture_touches) as $touched
    | ([$commits[] | select(.ts > $to - 30 * 86400 and .ts <= $to)] | architecture_touches) as $month
    | [$touched | to_entries[] | .key as $path | ($path | architecture_row($map)) as $row
        | {path: $path, window: .value, days_30: ($month[$path] // 0), step: $row.step, in: ($path | architecture_in_scope($row))}] as $files
    | [$files[] | select(.in | not) | .path] as $out
    | [$cards[] | select(.kind == "adr") | (.file | if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}-") then {number: sub("\\.md$"; "")} else capture("^(?<number>[0-9]{4})-") end) as $name
        | {number: $name.number, title: (first(.lines[] | select(startswith("# ")) | ltrimstr("# ")) // null),
           status: (.keys.status // null), describes: (.keys.describes // "" | architecture_list)}] as $adrs
    | def counts: {commits: length, fixes: map(select(.subject | startswith("fix"))) | length};
    {schema: "team-architecture-digest/2",
     window: ($w | {task, previous, since, until}),
     numbers: {
       reviews_per_task: {value: ($counts | architecture_median), tasks: ($counts | length), baseline: architecture_baselines.reviews_per_task},
       notes_share: {value: (if $opened == [] then null else 100 * $notes / ($opened | length) | round end),
         notes: $notes, opened: ($opened | length), baseline: architecture_baselines.notes_share},
       fix_chain: {value: ($chain.depth // 0), chain: ($chain.chain // []), baseline: architecture_baselines.fix_chain},
       pauses: {value: ($asks | length), reviews: ([$asks[] | select(.text | tostring | test("review with findings"))] | length),
         churn: ([$asks[] | select(.text | tostring | test("the churn alarm"))] | length), baseline: architecture_baselines.pauses}},
     hot_spots: {base: $in.base,
       files: ([$files[] | select(.in)] | sort_by(-.window, -.days_30, .path) | .[:20] | map(del(.in))),
       out_of_scope: (if $in.git_error != null then null
         else {files: ($out | length), commits: ([$window[] | select(any(.files[]; IN($out[])))] | length)} end),
       largest: [$in.lines | architecture_lines($in.base)[] | (.path | architecture_row($map)) as $row
         | select(.path | architecture_in_scope($row)) | {path, lines, step: $row.step}] | sort_by(-.lines, .path) | .[:10]},
     git_error: $in.git_error,
     notes: ((if $in.findings == null then {items: null, expired: null}
         else architecture_findings($in.findings; $from; $to) end)
       + {redesigns: architecture_redesigns($in.queue)}),
     findings_error: $in.findings_error,
     rules: architecture_rules($in.queue),
     queue_error: $in.queue_error,
     pauses: [$asks[] | . as $ask
       | {task, title: $titles[.task], id, ts,
          answered: any($events[.i + 1:][]; .task == $ask.task and settles($ask)),
          pr: (($events[:.i + 1] | map(select(.task == $ask.task)) | task_prs | last | .url) // null)}],
     merged: [$span[] | select(.event == "merged") | {task, title: $titles[.task], pr, url: (.url // null), ts}],
     adrs: $adrs,
     guard: (first($steps.steps[] | select(.step | IN(8, "8a"))) // null
       | if . != null then null
         else (first($adrs[] | select(.number == "0014") | .describes) // []) as $paths
           | def guarded: select(any(.files[]; architecture_under($paths)));
           {paths: $paths,
            window: (if $in.git_error != null then null else [$window[] | guarded] | counts end),
            all: (if $in.git_error != null then null else [$commits[] | select(.ts <= $to) | guarded] | counts end)} end),
     previous: ($w.previous | if . == null then null
       else {task: ., report: (if IN($in.reports[]) then "\($in.team_home)/tasks/\(.)/scratch/report.md" else null end),
         answered: (. as $task | any($events[]; .task == $task and .event == "answered" and .id == "architecture"))} end),
     steps_error: $steps.error}
    end;

# bin/lib/architecture digest's text form, from its JSON: the numbers first, as a table against
# their baselines, then each section under its name.
def architecture_digest_text:
  def count($n; $one; $many): "\($n) \(if $n == 1 then $one else $many end)";
  def section($title; $lines): if $lines == [] then "\($title): none" else "\($title) (\($lines | length)):", ($lines[] | "  " + .) end;
  def step: if . == null then "no port map row" else "step \(.)" end;
  def tasks: if . == [] then "no task" else join(", ") end;
  .window as $w
  | .numbers as $n
  | .hot_spots as $h
  | "Numbers, \($w.since // "the start") to \($w.until), "
    + (if $w.task == null then "dry run" else "architecture review \($w.task)" end) + ", previous review \($w.previous // "none"):",
    "| Number | Now | Baseline |",
    "| - | - | - |",
    "| Reviews per task, the median over \(count($n.reviews_per_task.tasks; "task"; "tasks")) closed with a review | "
      + "\($n.reviews_per_task.value // "-") | \($n.reviews_per_task.baseline) |",
    "| Review-notes share, \($n.notes_share.notes) of \(count($n.notes_share.opened; "task"; "tasks")) opened but topics | "
      + "\($n.notes_share.value | if . == null then "-" else "\(.)%" end) | \($n.notes_share.baseline)% |",
    "| Fix-chain depth, \($n.fix_chain.chain | if . == [] then "no follow-up" else join(" > ") end) | \($n.fix_chain.value) | \($n.fix_chain.baseline) |",
    "| Design pauses, \($n.pauses.reviews) at a review count and \($n.pauses.churn) at the churn alarm | \($n.pauses.value) | \($n.pauses.baseline) |",
    (("Hot spots" + if $h.base == null then "" else " on origin/\($h.base)" end) as $title
     | if .git_error != null then "\($title): not read", "Largest in scope: not read", "git_error: \(.git_error)"
       else "\($title), \($h.files | length) in scope; \(count($h.out_of_scope.files; "file"; "files")) out of scope, "
           + "in \(count($h.out_of_scope.commits; "commit"; "commits"))" + (if $h.files == [] then ": none" else ":" end),
         ($h.files[] | "  \(.path): \(.window) in the window, \(.days_30) in 30 days, \(.step | step)"),
         if $h.largest == [] then "Largest in scope: none"
         else "Largest in scope:", ($h.largest[] | "  \(.path): \(.lines) lines, \(.step | step)") end
       end),
    (.notes.items | if . == null then "Notes: not read"
     elif . == [] then "Notes: none"
     else "Notes, \(count(length; "proposal"; "proposals")) waiting on the triage:",
       (.[] | "  \(.proposal), from \(.from | tasks):",
         (.notes[] | "    \(.finding), note \(.n) (\(.scope)\(if .design then ", design" else "" end))"
           + (if .review == null then "" else ", review \(.review)" end) + ": \(.text // "its text is in the review")")) end),
    (.notes.expired | if . == null then "Expired: not read"
     else section("Expired since the last review"; [.[] | "\(.finding), note \(.n) (\(.scope)), expired \(.ended), in \(.proposal)"]) end),
    (.findings_error // empty | "findings_error: \(.)"),
    (.rules | if . == null then "Rules: not read"
     else section("Rules"; [.[] | "\(.proposal) (\(.state), \(.project)): \(.summary)"]) end),
    (.notes.redesigns | if . == null then "Redesigns: not read"
     elif . == [] then "Redesigns: none"
     else "Redesigns, \(count(length; "proposal"; "proposals")) waiting on the triage:",
       (.[] | "  \(.proposal), from \(.from | tasks): \(.summary)") end),
    (.queue_error // empty | "queue_error: \(.)"),
    section("Pauses"; [.pauses[] | "\(.ts) \(.task) \(.id) (\(.title // "untitled")), "
      + (if .answered then "answered" else "awaiting Daniel's answer" end) + ", \(.pr // "no PR")"]),
    section("Merged"; [.merged[] | "\(.ts) \(.task) (\(.title // "untitled")): \(.url // "PR \(.pr)")"]),
    section("ADRs"; [.adrs[] | "\(.number), \(.status // "no status"): \(.title // "untitled") (\(.describes | join(", ")))"]),
    (.guard | if . == null then "Guard: none, since step 8's Done by names its task"
     else "Guard, until step 8 lands (\(.paths | if . == [] then "ADR 0014 names no paths" else join(", ") end))" as $title
       | if .window == null then "\($title): not read"
         else "\($title):", "  the window: \(count(.window.commits; "commit"; "commits")), \(count(.window.fixes; "fix"; "fixes")); "
           + "to the window's end: \(count(.all.commits; "commit"; "commits")), \(count(.all.fixes; "fix"; "fixes"))" end end),
    (.previous | if . == null then "Previous review: none"
     else "Previous review: \(.task), "
       + (if .report == null then "no report at tasks/\(.task)/scratch/report.md" else "its report \(.report)" end)
       + ", Daniel \(if .answered then "answered" else "did not answer" end) its architecture ask" end),
    (.steps_error // empty | "steps_error: \(.)");
