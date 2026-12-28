# Reading state from the ledger's lines, with the ledger contract (ledger-contract.json) as
# $contract. Used through ledger_jq (bin/lib/ledger-read.sh), but for team-time's own includes;
# ledger_jq hands jq only the definitions a program reaches, picked by line
# (bin/lib/ledger-slice.awk): start each top-level definition on a line of its own with "def " at
# column 0, and no line of a string with "def " or "#". No definition here has the name and arity of
# a builtin of jq's. Each *_problems def yields one string per problem found. The contract checks of
# an append and of team-log --check are teamd's (crates/teamd); lifecycle_problems,
# transition_problems and check_lifecycle stay here beside the readers' fold, lifecycle, as the
# oracle tests/fold-check holds teamd's lifecycle check and fold to, until step 5 of
# docs/rust-core.md.

import "lifecycle" as $lifecycle;
import "repo-moves" as $moves;
import "stall-limits" as $stalls;
include "upcast";

# The repositories that moved owner, bin/lib/repo-moves.json, imported as data: each {from, to,
# on}, from an owner/name compared in any case, as GitHub compares them, to spelled as GitHub
# spells it.
def repo_moves: $moves::moves[0].moves;

# Each moved repository's final owner/name, the end of its chain of moves (a move's to may be
# another's from), by its old name in lower case. A chain is followed at most once per move, so a
# cycle, which tests/repo.bats refuses, still ends. A def that canonicalizes many repos binds it
# once and passes it on as $ends.
def repo_ends:
  (repo_moves | map({key: (.from | ascii_downcase), value: .to}) | from_entries) as $to
  | $to | map_values(reduce range($to | length - 1) as $_ (.; $to[ascii_downcase] // .));

# A repo, owner/name, at the end of its moves ($ends, repo_ends'), else the repo as given; anything
# but a string is left as it is.
def canonical_repo($ends): if type != "string" then . else $ends[ascii_downcase] // . end;
def canonical_repo: canonical_repo(repo_ends);

# A GitHub URL, https://github.com/<owner>/<name> and anything after it, with its repo canonical
# (canonical_repo) and the rest as written; any other string, or anything but a string, is left
# as it is.
def canonical_url($ends):
  if type == "string" and startswith("https://github.com/") then
    (capture("\\Ahttps://github\\.com/(?<repo>[A-Za-z0-9-]+/[A-Za-z0-9._-]+?)(?<rest>(\\.git)?([/?#].*)?)\\z")
      // null) as $m
    | if $m == null then . else "https://github.com/\($m.repo | canonical_repo($ends))\($m.rest)" end
  else . end;
def canonical_url: canonical_url(repo_ends);

# Free text with every https://github.com/<from> of a move, in any case, followed by a slash,
# .git, the end or a character no repo name holds, rewritten to the end of its chain of moves;
# anything but a string is left as it is.
def canonical_text:
  if type != "string" then .
  else
    reduce (repo_moves[] | {from: (.from | gsub("\\."; "\\.")), to: (.to | canonical_repo)}) as $m (.;
      gsub("https://github\\.com/\($m.from)(?=\\.git(?![A-Za-z0-9_.-])|\\.(?![A-Za-z0-9_-])|[^A-Za-z0-9_.-]|\\z)";
        "https://github.com/\($m.to)"; "i"))
  end;

# An event with its url, when it has one, canonical (canonical_url): every reader of the ledger
# takes its events through this, so a PR logged under an old owner and under the new one is one
# PR. The ledger itself keeps each line as written.
def canonical_event($ends):
  if type == "object" and (.url | type) == "string" then .url = (.url | canonical_url($ends)) else . end;
def canonical_event: canonical_event(repo_ends);

# A door reference's id, the digits of {door, id} as wire_upcast (bin/lib/upcast.jq) makes every
# older line's, or the value as written when it is no reference (null, or an old line's malformed
# one): .message | door_id.
def door_id: if type == "object" then .id else . end;

# The task of the team's own lines (item-numbered, inbox-posted, each kind of a proposal's but
# proposal-opened, ledger-accepted, and an item's or a word's of the team's own), the one task that
# is not T<n>: the lifecycle neither checks nor folds its lines, and every reader that lists tasks
# skips it.
def team_task: "team";

# A jq type, or a field type of the contract, as a noun: "a list", "a number", "null".
def noun:
  {array: "a list", numbers: "a list of whole numbers", object: "an object", boolean: "a boolean", number: "a number",
    string: "a string", null: "null"}[.];

# Whether a value is a whole number: a number, 0 or more, with no fraction.
def whole_number: type == "number" and . >= 0 and . == floor;

# Whether a value is a whole number written as a string, as a comma list or an old team-log left
# one.
def whole_number_string: type == "string" and test("^[0-9]{1,15}$");

# The field types a kind's line may carry: its required and optional fields, and note.
def field_types($kind): {note: "string"} + $kind.required + ($kind.optional // {});

# A value team-log was given for field $name, whose contract type is $want (null for a field the
# contract does not type), as {value} or {problems}. A list (array, numbers) or an object that
# starts with [ or { is JSON; any other list is a comma list, each item trimmed, none the empty
# list, and any other object key:value pairs separated by commas, each trimmed, a value a number
# when it reads as one. A list of whole numbers holds each item that is a whole number written as
# a string as the number. A choice, a string, an id or digits, a door reference (message, channel,
# conversation) on any kind, and a whole number of 16 digits or more (which a JSON number cannot
# hold exactly) are kept as written; anything else is JSON when it parses as JSON, else a string.
def typed_value($name; $want):
  def trimmed: sub("^\\s+"; "") | sub("\\s+$"; "");
  def items:
    . as $raw | split(",") | map(trimmed)
    | if any(.[]; . == "") then {problems: ["\($name) has an empty item in '\($raw)'"]} else {value: .} end;
  . as $raw
  | if ($want | IN("array", "numbers", "object")) and test("^\\s*[\\[{]") then
      try {value: fromjson} catch {problems: ["\($name) starts as JSON, but is not JSON: \($raw)"]}
    elif ($want | IN("array", "numbers")) then
      if trimmed == "none" then {value: []} else items end
    elif $want == "object" then
      items
      | if .problems then .
        else .value as $pairs
          | [$pairs[] | [capture("^(?<key>[^:]*[^:\\s])\\s*:\\s*(?<value>.+)$")] | first // null] as $parsed
          | [range($parsed | length) | select($parsed[.] == null) | "\($name): \($pairs[.]) is not a key:value pair"]
            + [$parsed | map(.key? // empty) | group_by(.)[] | select(length > 1) | "\($name): \(first) is given twice"]
          | if . != [] then {problems: .}
            else {value: ($parsed | map({key, value: (.value | if test("^-?[0-9]+(\\.[0-9]+)?$") then tonumber else . end)}) | from_entries)}
            end
        end
    elif ($want | type) == "array" or ($want | IN("string", "id", "digits")) or ($name | IN("message", "channel", "conversation"))
      or test("^-?[0-9]{16,}$") then {value: .}
    else {value: ((try fromjson catch null) | if . == null or (type == "number" and isnan) then $raw else . end)}
    end
  | if $want == "numbers" and (.value | type) == "array" then
      .value |= map(if whole_number_string then tonumber else . end)
      | [.value[] | select(whole_number | not) | "\($name): \(strings // tojson) is not a whole number"] as $bad
      | if $bad == [] then . else {problems: $bad} end
    else . end;

# A typed review line whose sent_back names any finding as verdict findings, whatever the reviewer's
# word: a pass whose findings go back before the merge is not ready to merge, so every reader of a
# review's verdict (phase, team-sweep, inbox-rules, team-merge) holds it back. team-log applies it
# to every review it logs, and team-next to a verdict report's review; any other line is left.
def review_sent_back:
  if .event == "review" and .verdict == "pass" and (.sent_back | type) == "array" and .sent_back != []
  then .verdict = "findings" else . end;

# The notes a logged review queues for its task's review-notes follow-up, each {n, scope, design},
# as a stream: its change numbers, then its before ones, less its sent_back, which a pass has none
# of; design is true for a note its design lists, one that names a design smell, which is held for
# the architecture review where the project's design_watch is true. team-next runs team findings
# record for a review with any, which records them.
def queued_notes:
  def numbered($scope): arrays | .[] | tonumber? | {n: ., $scope};
  [.sent_back | numbered("") | .n] as $back
  | [.design | numbered("") | .n] as $design
  | (.change | numbered("change")), (.before | numbered("before"))
  | select(.n | IN($back[]) | not)
  | .design = (.n | IN($design[]));

# The listing rule for rulings (the decisions the team takes on Daniel's behalf, team-log's ruling
# kind), once: which are listed (ruling_listed) and how one reads (ruling_text), for the merge line
# (team-next), the close post (team-close) and the digest (team-digest).
# Whether a ruling is listed for Daniel: a trivial one is never listed, only counted.
def ruling_listed: .level != "trivial";

# One ruling, a ruling line, as Daniel reads it: <level>: <what>; why: <why>; if wrong: <cost>
def ruling_text: "\(.level): \(.what); why: \(.why); if wrong: \(.cost)";

# The rulings among an array of events, as {listed, trivial}: the text of each listed one, oldest
# first (the order of the events), and the count of the trivial ones.
def rulings_view:
  [.[] | select(.event == "ruling")] as $rulings
  | {listed: [$rulings[] | select(ruling_listed) | ruling_text],
     trivial: ([$rulings[] | select(ruling_listed | not)] | length)};

# A rulings_view as one clause: "(1) <text> (2) <text>" up to $cap listed rulings (all of them when
# $cap is null), then "; and <k> more" when more are listed than $cap, then "; and <n> trivial" when
# n is over 0; "<n> trivial, none listed" when nothing is listed; empty when there is no ruling.
def rulings_clause($cap):
  . as $view
  | ($view.listed | length) as $n
  | (if $cap == null then $n else ([$cap, $n] | min) end) as $shown
  | if $n == 0 then (if $view.trivial > 0 then "\($view.trivial) trivial, none listed" else "" end)
    else ([range(0; $shown) as $i | "(\($i + 1)) \($view.listed[$i])"] | join(" "))
      + (if $n > $shown then "; and \($n - $shown) more" else "" end)
      + (if $view.trivial > 0 then "; and \($view.trivial) trivial" else "" end) end;

# The shapes team-log holds beyond the contract's types, each *_problems def yielding
# "<value>: <problem>" lines.

# The finding kinds a review's findings counts, the serious ones first, which alone send a review
# back (one that counts none of them is a pass), and the guarded areas its guarded may name, the
# areas of bin/lib/guarded in its order; dependencies and settings are retired (T276), so a review
# logged before naming them holds nothing back.
def serious_kinds: ["blocking", "correctness", "security", "real-data"];
def finding_kinds: serious_kinds + ["note-change", "note-before"];
def guarded_areas: ["ci", "migrations", "deploy", "permissions", "secrets", "guardrails"];

# How a review's findings, an object, is not the count of each finding kind, exactly.
def findings_problems:
  . as $findings
  | (finding_kinds[] | select(in($findings)) | . as $kind | $findings[$kind]
      | select(type != "number" or . < 0 or . != floor) | "\($kind): \(tojson) is not a whole number"),
    (finding_kinds[] | select(in($findings) | not) | "\(.): missing"),
    (keys_unsorted[] | select(IN(finding_kinds[]) | not) | "\(.): not a finding kind");

# How a list of a review's finding numbers (change, before or widening) holds something other than
# whole numbers above 0, each once.
def finding_numbers_problems:
  (.[] | select(type != "number" or . < 1 or . != floor) | "\(tojson): not a finding number"),
  (map(numbers) | group_by(.) | .[] | select(length > 1) | "\(first): listed twice");

# How a review's guarded, a list, holds something other than guarded areas.
def guarded_problems: .[] | select(IN(guarded_areas[]) | not) | "\(tojson): not a guarded area";

# How a scope entry is not a clean repository path, a file or a directory ending in /; nothing for
# one that is.
def path_problem:
  if type != "string" then "not a string"
  elif startswith("/") then "a leading /"
  elif test("[*?\\[]") then "a glob character"
  elif test("\\s") then "whitespace"
  elif any(rtrimstr("/") | split("/")[]; . == "." or . == "..") then "a . or .. segment"
  elif . == "" or any(rtrimstr("/") | split("/")[]; . == "") then "an empty segment"
  else empty end;

# How a plan's scope, a list (scope.txt's lines, on a plan-approved), holds entries that are not
# clean repository paths.
def scope_problems: .[] | path_problem as $problem | "\(tojson): \($problem)";

# The scripts that write a kind ($kind.writer, one name or a list), as a list.
def writers($kind): [$kind.writer // empty] | flatten;

# Pad a string with spaces to $width.
def pad($width): . + ([range($width - length)] | map(" ") | add // "");

# How a field type reads in the contract table: "commits (list)", "verdict (pass|findings)".
def field_text($want):
  if ($want | type) == "array" then "\(.) (\($want | join("|")))"
  elif $want == "string" then .
  elif $want == "id" or $want == "digits" then "\(.) (\($want))"
  else "\(.) (\($want | noun | sub("^an? "; "")))" end;

# The contract as a table, one row per kind: event, writer, fields, "pushed at once" for a push
# kind, and what the kind is about.
def contract_table:
  .kinds | to_entries
  | (map(.key | length) | max) as $event_width
  | (map(writers(.value) | join(", ") | length) | max) as $writer_width
  | "  \("event" | pad($event_width))  \("written by" | pad($writer_width))  fields",
    (.[] | .value as $kind
      | ([$kind.required | to_entries[] | .value as $type | .key | field_text($type)] as $fields
         | [($kind.optional // {}) | to_entries[] | .value as $type | .key | field_text($type)] as $optional
         | [($kind.one_of // [])[] | "one of \(join(" or "))"] as $one_of
         | if $fields == [] then "-" else $fields | join(", ") end
           + if $optional == [] then "" else "; optional \($optional | join(", "))" end
           + if $one_of == [] then "" else "; \($one_of | join("; "))" end
           + if $kind.push == true then "; pushed at once" else "" end) as $text
      | "  \(.key | pad($event_width))  \(writers($kind) | join(", ") | pad($writer_width))  \($text)"
        + if $kind.about then "  (\($kind.about))" else "" end);

# A recorded path as a path on this machine, whose home directory is $home: every machine keeps
# the same layout under its home, so one under /home/<name> or /Users/<name> is the same path
# under $home. Any other path, or a value that is not a string, is unchanged.
def local_path($home):
  if type == "string" then
    (capture("^/(home|Users)/[^/]+(?<rest>/.*)?$") | ($home | rtrimstr("/")) + (.rest // "")) // .
  else . end;

# An event with its recorded worktree, and the from of a worktree-moved, as paths on this machine
# (local_path).
def local_worktree($home):
  if type == "object" then
    (if has("worktree") then .worktree |= local_path($home) else . end)
    | if has("from") then .from |= local_path($home) else . end
  else . end;

# The open worktrees among a stream of ledger events: one {task, project, branch, worktree, ticket}
# per opened or worktree-added event with no later worktree-returned of the same task, project,
# ticket and worktree, in the order they were added, ticket the two-digit number of a ticket
# worktree (team-open --ticket) and null for the task's own worktree in its project; a
# worktree-moved gives the open worktree of its task, project and ticket its new path, and a
# branch-renamed, which names no ticket, the task's own worktree in its project its new branch.
# Worktrees are paths on this machine (local_worktree). A caller that means the task's worktree in
# a project takes the one whose ticket is null; one that walks every worktree takes all.
def open_worktrees(events; $home):
  reduce (events | local_worktree($home)) as $e ([];
    if $e.event == "opened" or $e.event == "worktree-added" then
      . + [$e | {task, project, branch, worktree, ticket}]
    elif $e.event == "worktree-moved" then
      map(if [.task, .project, .ticket] == [$e.task, $e.project, $e.ticket] then .worktree = $e.worktree else . end)
    elif $e.event == "branch-renamed" then
      map(if [.task, .project, .ticket] == [$e.task, $e.project, null] then .branch = $e.branch else . end)
    elif $e.event == "worktree-returned" then
      map(select([.task, .project, .ticket, .worktree] != [$e.task, $e.project, $e.ticket, $e.worktree]))
    else . end)
  | .[];

# The built tickets of a task, over its events as an array: each ticket with an open ticket
# worktree and a ticket-done since the worktree's latest worktree-added, none of which has a head
# (team-next integrated it) or a pr (a PR carried it). Such a ticket's builder reported it, but its
# commits are not on the task branch, so it is not done.
def built_tickets($home):
  . as $events
  | [open_worktrees($events[]; $home) | select(.ticket != null) | .ticket as $n
     | ([$events | to_entries[] | select(.value.event == "worktree-added" and .value.ticket == $n) | .key]
        | last) as $from
     | select([$events[($from // 0):][] | select(.event == "ticket-done" and .ticket == $n)]
         | . != [] and all(.[]; .head == null and .pr == null))
     | $n]
  | unique;

# A task's open worktrees (open_worktrees, over its events as an array), each with the folder
# under tasks/T<n>/ its task directory is archived to: scratch for the project the task was
# opened in, scratch-<project> for one added later, and for a ticket worktree its task
# worktree's folder with --NN after it (scratch--03, scratch-<project>--03).
def archived_worktrees($home):
  (map(select(.event == "opened")) | first | .project) as $opened
  | open_worktrees(.[]; $home)
  | . + {archive: ((if .project == $opened then "scratch" else "scratch-\(.project)" end)
      + if .ticket == null then "" else "--\(.ticket)" end)};

# Whether $a is a full 40-hex SHA and $b the same one, the case aside: the match where a prefix
# must not stand for a commit, as the reviewer App's check on a head.
def exact_head($a; $b):
  ($a | type) == "string" and ($b | type) == "string" and ($a | test("^[0-9a-fA-F]{40}$"))
  and ($a | ascii_downcase) == ($b | ascii_downcase);

# Whether two heads name the same commit: compared by the shorter one's prefix, which must be at
# least 7 characters, since the ledger holds both short and full SHAs.
def same_head($a; $b):
  if ($a | type) == "string" and ($b | type) == "string" then
    ([($a | length), ($b | length)] | min) as $n
    | $n >= 7 and ($a[:$n] | ascii_downcase) == ($b[:$n] | ascii_downcase)
  else false end;

# The following defs read a task's events, in ledger order, as an array.

# The events that logged a head of the PR at $url, each a head Daniel may be asked on: its pr
# events, and the task's review events after its first pr event (a fix after findings is
# reviewed at a head no pr event logs). A trailing slash aside.
def pr_heads($url):
  ($url | rtrimstr("/")) as $url
  | ([to_entries[] | select(.value.event == "pr" and (.value.url | strings | rtrimstr("/")) == $url) | .key] | first) as $first
  | if $first == null then []
    else [.[$first:][] | select((.event == "pr" and (.url | strings | rtrimstr("/")) == $url) or .event == "review")
      | select(.head | type == "string")] end;

# The first event of pr_heads($url) that logged $head, or null: the earliest Daniel's word on
# $head may be sent.
def head_logged($url; $head): first(pr_heads($url)[] | select(same_head(.head; $head))) // null;

# The milliseconds since the epoch a Discord id (a snowflake) was made at: its bits above the low
# 22, counted from 2015-01-01.
def snowflake_ms: (tonumber / 4194304 | floor) + 1420070400000;

# The lists Daniel may be reading when a word of theirs at $at_ms (milliseconds, from the id of
# their message) names $url at $head, by number $number (null for a word with no item): over the
# ledger's events, the latest inbox-posted (any place) posted at least 15 minutes before the word,
# if any, and each one posted after it and before the word, each {id, ms, ts, numbered, shows} in
# time order, the id and time those of the list's first message (a snowflake's time, so no clock of
# the team's enters).
# numbered: the list numbers an item $number (true of every list for a word with no item); shows:
# the list has the PR's merge item (request/pr/<url>, and /<UTC second> after it once the item was
# opened again) with a line naming the head, "at <head7>", under $number, or at any number for a
# word with no item. A list whose numbered is false is not one the number could have meant.
def list_shown($url; $head; $number; $at_ms):
  # An item's id without the one time it was opened again, in the form team-model's opened_again
  # takes: a real second, written as YYYY-MM-DDTHH:MM:SSZ.
  def first_id:
    (split("/") | last // "") as $end
    | if ($end | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z"))
        and (try ($end | fromdateiso8601 | todate) catch null) == $end
      then rtrimstr("/\($end)") else . end;
  ($url | canonical_url | rtrimstr("/")) as $url
  | ($head | ascii_downcase | .[0:7]) as $head7
  | ([.[] | select(.event == "inbox-posted")
      | ((.messages // [])[0] | door_id | tostring) as $id
      | select($id | test("^[1-9][0-9]{0,18}$"))
      | {id: $id, ms: ($id | snowflake_ms), items: (.items // [])}
      | select(.ms < $at_ms)] | sort_by(.ms)) as $posts
  | ([$posts[] | select(.ms <= $at_ms - 900000)] | last) as $old
  | [$posts[] | select($old == null or .ms >= $old.ms)
      | .items as $items
      | {id, ms, ts: (.ms / 1000 | floor | todate),
         numbered: ($number == null or any($items[]; .number == $number)),
         shows: any($items[]; ($number == null or .number == $number)
           and ((.item // "") | first_id | ltrimstr("request/pr/") | canonical_url
             | rtrimstr("/")) == $url
           and ((.item // "") | startswith("request/pr/"))
           and ((.line // "") | contains("at \($head7) ")))}];

# Whether this event, logged after the ask $ask (an asked event, or the fold's record of one),
# settles it: the answered with its id, or for history a merge-preapproved with it (a kind retired
# by T276), or, for an ask with no script, a merge-approved whose url (a trailing slash aside) the
# ask's text names, not followed by a digit, since the coordinator logs a merge answer as
# merge-approved alone as often as not; the url and the text are compared with each moved repo
# under its new owner (canonical_url, canonical_text). A script ask is owed its own yes, which
# team-run-approved runs it on.
def settles($ask):
  (.event == "answered" and .id == $ask.id)
  or (.event == "merge-preapproved" and .ask == $ask.id)
  or (.event == "merge-approved" and $ask.script == null and (.url | type) == "string" and (.url | test("^https?://"))
    and ((.url | canonical_url | rtrimstr("/")) as $url | ($ask.text // "" | tostring | canonical_text) as $text
      | any($text | indices($url)[]; $text[. + ($url | length):] | test("^[0-9]") | not)));

# The lifecycle: one fold of a task's events into its state, read by every def that asks where
# the task stands. The table is bin/lib/lifecycle.json, imported as data: which kinds a task takes
# in each status and phase, and the effect each kind has here.

# The lifecycle table, lifecycle.json.
def lifecycle_table: $lifecycle::lifecycle[0];

# The statuses the table names: a task's status, and closed-own-retro, a closed retro taking its own
# retro-change.
def lifecycle_statuses: ["unknown", "legacy", "open", "closed", "closed-own-retro"];

# The effects lifecycle_step implements, each named by a kind of the table.
def lifecycle_effects:
  ["open", "close", "approve", "withdraw", "launch", "build", "done", "pr", "review", "rewrite", "merge", "ask",
   "settle", "park", "resume", "stowing", "stowed", "stow-failed", "worktree"];

# The cause of a park event (held, blocked, waiting, paused) that carries none, as an old line
# does, first match wins: a paused whose reason starts with the word stowed (any case) stow, a
# worker's answer to a STOW; a reason holding no room room, a launch refused for room; a reason or
# on naming a usage, token, weekly or session limit limit; a reason holding stowed, shutdown, OS
# update or handoff shutdown; a held daniel-hold; a waiting whose reason is ask <id> ask; a
# waiting on Daniel (any case) or on no one daniel, any other waiting outside; a blocked on a task
# (T<m>) task, one whose reason names a denial (denied, refused, deny rule, denial, permission
# prompt, auto mode) denial, any other worker; a paused naming load, memory, Docker, a daemon, a
# restart or an outage machine; any other worker. It may name a cause the table does not list for
# the kind (an old held for an OS update reads shutdown): the table's kinds bind new lines only.
def legacy_cause:
  (.reason // "" | tostring) as $reason
  | (.on // "" | tostring) as $on
  | ($on | ascii_downcase) as $who
  | .event as $kind
  | if $kind == "paused" and ($reason | test("^stowed\\b"; "i")) then "stow"
    elif $reason | test("no room"; "i") then "room"
    elif "\($reason) \($on)" | test("(usage|token|weekly|session) limit"; "i") then "limit"
    elif $reason | test("stowed|shutdown|OS update|handoff"; "i") then "shutdown"
    elif $kind == "held" then "daniel-hold"
    elif $kind == "waiting" and ($reason | test("^ask \\S+$")) then "ask"
    elif $kind == "waiting" and ($who == "daniel" or $who == "") then "daniel"
    elif $kind == "waiting" then "outside"
    elif $kind == "blocked" and ($who | test("^t[0-9]+$")) then "task"
    elif $kind == "blocked" and ($reason | test("denied|refused|deny rule|denial|permission prompt|auto mode"; "i")) then "denial"
    elif $kind == "blocked" then "worker"
    elif $kind == "paused" and ("\($reason) \($on)" | test("load|memory|docker|daemon|restart|outage"; "i")) then "machine"
    else "worker" end;

# A park event's cause: its own, else legacy_cause's. Every reader that asks whether a park is a
# stow or a room refusal reads this, never the park's words.
def park_cause: .cause // legacy_cause;

# A park event's role: its own, else for a room refusal the role its reason names after session:
# ("no room for session:builder at ..."), else null.
def park_role:
  .role // (if park_cause == "room" then first(.reason | strings | capture("session:(?<r>[a-z]+)") | .r) // null else null end);

# A park event's ticket in the state $state (lifecycle_start's fields tickets and ticket_worktrees):
# the ticket of the launch its session names, a builder's in a ticket worktree, else for
# team-worker's refusal, for room or for the week, of a brief brief-build-NN, or of team-next
# --fill's relaunch brief brief-resume-build-NN (-<k> after it for a later one), while ticket NN's
# worktree is open (the refused launch was that ticket's, into its worktree) NN, else null.
def park_ticket($state):
  (if (.session | type) == "string" then $state.tickets[.session] else null end)
  // (if park_cause | IN("room", "limit") then first(.brief | strings | capture("^brief-(resume-)?build-(?<n>[0-9]{2})(-[0-9]+)?$") | .n
        | select(IN($state.ticket_worktrees[]; .))) // null
      else null end);

# The ticket a launch (the input, a launch event or {ticket, brief}) builds: its ticket (a builder
# in a ticket worktree), else the number of its brief when that is a ticket's build, resume or
# relaunch (brief-build-NN, brief-resume-build-NN, either with -<k>), else null.
def launch_ticket:
  (.ticket | strings)
  // first(.brief | strings | capture("^brief-(resume-)?build-(?<n>[0-9]{2})(-[0-9]+)?$") | .n)
  // null;

# Whether the event ends the worker of the launch <launch> (a launch event, its role, session and
# ticket): a launch with a ticket (a builder in that ticket's worktree) only by a done of its
# session or a ticket-done of its ticket; any other by its DONE, which the coordinator logs as a
# done of that role, a review (a reviewer's), or a ticket-done or a pr (a builder's: a delivering
# builder's PR <url> is logged as a pr, not a done).
def ends_launch($launch):
  if $launch.ticket != null then
    (.event == "done" and .session == $launch.session) or (.event == "ticket-done" and .ticket == $launch.ticket)
  else
    (.event == "done" and .role == $launch.role) or (.event == "review" and $launch.role == "reviewer")
    or ((.event == "ticket-done" or .event == "pr") and $launch.role == "builder")
  end;


# The state before a task's first event. The state's fields, which later readers add to rather
# than fold again:
#   status  unknown (no event), legacy (events but no opened), open, closed.
#   path    the opened's path, null before it.
#   opened_at the opened's ts, null before it.
#   phase   the work phase, one of the table's phases: planning before an opened, then the table's
#           start for its path (planning for a path it lacks), moved by lifecycle_step's effects.
#   since   the ts of the event that set the phase.
#   approval null before a plan-approved, then approved, or withdrawn after a
#           plan-approval-withdrawn until the next plan-approved: while it is withdrawn nothing
#           moves the phase to building.
#   withdrawal the plan-approval-withdrawn's {ts, message (its message's door reference)} while
#           approval is withdrawn, else null.
#   prs     the task's PRs, one per repo, in the order of their latest pr events, as {url, repo,
#           head, number, merged, verdict}: a later pr in the repo replaces its PR (keeping merged
#           for the same url), a history-rewritten moves heads (from its old_head, or every PR's
#           when no PR has that head); merged by a merged event naming it (merged_names); verdict
#           that of the latest review of the PR (reviews_before) on its current head, or null,
#           whether or not a pr event had logged that head (a fix's head is reviewed before one
#           does).
#   reviews each review's head and verdict, in the order logged, for a PR's verdict when its head
#           moves.
#   reviews_before
#           url (a trailing slash aside) -> the number of reviews logged before the first pr event
#           of that url, none of which is a review of its PR: a gated project's head is reviewed
#           before its gate opens the PR.
#   parks   the standing parks (held, blocked, waiting, paused) in the order logged, as {id, kind,
#           cause, typed, on, reason, role, session, ticket, ask, since, ts, i, passed}: id
#           <kind>-<n>, n the park's ordinal among the task's events of its kind; cause
#           park_cause's, typed whether the line carries its own cause; role park_role's; ticket
#           park_ticket's, the ticket whose builder it parks, or null; on, reason, session and ask
#           (a wait's ask id) its fields, or null; since its since field or its ts; i its index
#           among the task's events; passed whether a launch since named its ask (a wait's ask
#           id) in past_ask, so it parks nothing; builds the ticket its refused launch builds
#           (launch_ticket of its ticket and brief), or null. A typed park ends by its cause's rules
#           in the table's causes: a launch by lifecycle_launch_ends (a ticket's park only by a
#           launch of that ticket), a resumed by lifecycle_resume_ends,
#           and an ask's wait (lifecycle_ask_wait) only once no ask of the state is its ask. An
#           asked from the table's asked_parks_from on parks by itself (one before it parks
#           nothing, as history read it): it adds its ask's wait, {id: asked-<n> (n its ordinal
#           among the task's asked events), kind waiting, cause ask, typed, on Daniel, reason "ask
#           <id>", ask <id>, asked true}, which an old line's typed wait on the same ask (team-ask
#           logged one until T303) takes the place of, keeping that line's id and since. An old
#           park (no cause on its line) ends as before: at a launch unless it is a held, and at a
#           resumed with none of id, all and brief; a resumed's id naming it ends it too, and all
#           true when its legacy_cause takes all. A brief alone (a merge-base round's holder brief)
#           ends none; a merge-approved ends every old wait on Daniel
#           (lifecycle_old_wait_on_daniel).
#   asks    the asks no later event settles (settles), as {id, text, ts, i, passed, tickets}, passed
#           whether a launch since named it in past_ask (team-worker --past-ask), so it parks
#           nothing; tickets the asked's tickets (team ask --tickets), the only launches it holds
#           being those tickets' builders', or null for an ask that holds the whole task.
#   stow    null, or the task's stow since its latest launch, as {state, cause, roles, since, i}:
#           state stowing from a stowing (a stow under way, its cause and roles the stowing's),
#           stowed from a stowed (its cause and roles), or failed from a stow-failed, which keeps
#           the stowing's cause and roles and adds reason, read as stowed for the resume; since
#           and i the event's ts and index.
#   tickets each ticket launch's session (a builder's in a ticket worktree), as {<session>: NN}.
#   running the launches but ops' no later event ends (ends_launch), the latest of each role and
#           ticket, as {role, ticket, session, builds, stowed, round}: builds launch_ticket's, the
#           ticket the launch builds, or null; stowed true once a stowed follows it, the work that
#           stow stopped, which the next launch drops (its resume launches each again).
#           unfinished_roles reads the entries no stowed has followed; running_ticket_launches reads
#           the events instead, since it keeps a stopped launch after the next launch, with its
#           index. The builder of the task's own worktree whose launch ended (ended_builder) is one
#           of them again, round true, from a round handed to it with no launch, findings a review
#           sends back or a resumed naming a brief (a merge of the base), until an event ends its
#           launch again, a merge leaves the task no open PR, or a planner is launched with no
#           ticket (a redesign, which drops the round; its withdrawal is logged only for an approved
#           plan).
#   ended_builder the entry of running, not stowed, of the builder whose launch with no ticket an
#           event ended last, taken as the holder of the task's next round (team-next hands none
#           to a ticket builder; in a task of two projects it is the last of either), or null:
#           none ended, it is in a round, a stow stopped it in a round and a later launch
#           dropped it from running, or a builder was launched with no ticket since.
#   ticket_worktrees the tickets whose ticket worktree is open (a worktree-added with ticket and
#           no worktree-returned of that ticket since), in the order added.
#   counts  each park kind's events so far, and the asked events that parked (asked), for the
#           next park's id.
#   seen    the events folded so far, the next event's index.
def lifecycle_start:
  {status: "unknown", path: null, opened_at: null, phase: "planning", since: null, approval: null, withdrawal: null, prs: [], reviews: [], reviews_before: {}, parks: [],
   asks: [], stow: null, tickets: {}, running: [], ended_builder: null, ticket_worktrees: [], counts: {}, seen: 0};

# Whether the merged event $e names the PR (the input, one of the state's or task_prs' PRs) among
# $prs: by its URL when the event names one; a legacy event names only the number, and then, when
# another of $prs has the same number in another repo, its head must be the PR's.
def merged_names($e; $prs):
  . as $pr
  | $e.event == "merged"
    and if $e.url != null then $e.url == $pr.url
      else $pr.number != null and ($e.pr | tostring) == ($pr.number | tostring)
        and (([$prs[] | select(.number == $pr.number)] | length) == 1 or same_head($e.head; $pr.head)) end;

# The state with its work phase moved to $phase at $ts; since stays when the phase does not move.
def lifecycle_move($phase; $ts): if .phase == $phase then . else .phase = $phase | .since = $ts end;

# $url as reviews_before keys it.
def lifecycle_pr_key($url): $url | tostring | rtrimstr("/");

# The verdict of the state's latest review of $head that is a review of the PR at $url
# (reviews_before), or null.
def lifecycle_verdict($head; $url):
  .reviews_before[lifecycle_pr_key($url)] as $before
  | first(.reviews[$before:] | reverse[] | select(same_head(.head; $head)) | .verdict) // null;

# The state's PRs not merged.
def lifecycle_open_prs: [.prs[] | select(.merged | not)];

# Whether a park of the state is an old (untyped) wait on Daniel, which a merge-approved ends, as
# Daniel's word on a merge answers what the wait was for.
def lifecycle_old_wait_on_daniel: .kind == "waiting" and (.typed | not) and IN(.cause; "daniel", "ask");

# The table's rules for a park of the state (its cause's row of causes), or null for a cause the
# table lacks.
def lifecycle_rules: lifecycle_table.causes[.cause // ""] // null;

# Whether a park of the state is a typed wait on an ask (cause ask on its own line), which only
# its ask's settling ends.
def lifecycle_ask_wait: .typed and .cause == "ask";

# Whether the launch $e ends a park of the state: a typed park by its cause's launch rule (any;
# role, a launch of the park's role, or any launch when the park names none; never), an old one
# by phase 1's (every blocked, waiting and paused, never a held); and a ticket's park (its ticket
# not null, park_ticket's) only when $e is a launch of that ticket, so one ticket builder's launch
# never ends another ticket's park.
def lifecycle_launch_ends($e):
  lifecycle_rules as $rules
  | (.ticket == null or ($e.ticket // null) == .ticket)
    and if .typed and $rules != null then
      $rules.launch == "any" or ($rules.launch == "role" and (.role == null or .role == $e.role))
    else .kind != "held" end;

# Whether the resumed $e ends a park of the state: an id naming it ends a typed park whose cause's
# resume is id, or daniel with $e's message, Daniel's word, and an old one whatever its cause, as
# team answer ends an old ask's wait; all true ends one whose cause (legacy_cause's on an old line)
# takes all; an old line with none of id, all and brief ends every old park, and a brief alone ends
# none.
def lifecycle_resume_ends($e):
  lifecycle_rules as $rules
  | ($e.id != null and .id == $e.id
     and ((.typed | not) or $rules.resume == "id" or ($rules.resume == "daniel" and $e.message != null)))
    or ($e.all == true and $rules.all == true)
    or ($e.id == null and $e.all == null and $e.brief == null and (.typed | not));

# The review phase at $ts: awaiting-merge when the task has an open PR and every open PR's verdict
# is pass, else in-review; applied only while the phase is one of $from.
def lifecycle_review_phase($ts; $from):
  if IN(.phase; $from[]) then
    lifecycle_open_prs as $open
    | lifecycle_move(if $open != [] and all($open[]; .verdict == "pass") then "awaiting-merge" else "in-review" end; $ts)
  else . end;
def lifecycle_review_phase($ts): lifecycle_review_phase($ts; ["building", "in-review", "awaiting-merge"]);

# The state once a round is handed to the task's builder with no launch: the builder whose launch
# ended, if any, runs again.
def lifecycle_round:
  if .ended_builder == null then . else .running += [.ended_builder | .round = true] | .ended_builder = null end;

# The entry of a builder that ended, as ended_builder keeps it for a later round.
def lifecycle_ended_builder: .stowed = false | .round = false;

# The state once a round is over with no report of its builder, by a merge or a redesign: the
# builder it brought back, if any, has ended again.
def lifecycle_round_over:
  (first(.running[] | select(.round)) // null) as $builder
  | if $builder == null then .
    else .running |= map(select(.round | not)) | .ended_builder = ($builder | lifecycle_ended_builder) end;

# Whether the task waits in planning for Daniel's plan approval (its path's plan is daniel):
# a builder's launch, a ticket-done and a pr leave it in planning until Daniel's plan-approved.
def lifecycle_waits_in_planning:
  .phase == "planning" and .approval != "approved"
  and (lifecycle_table.paths[.path // ""].plan // "none") == "daniel";

# The state after the event $e: its status (legacy once it has an event), then the effect the table
# gives its kind: open (an opened of an unknown or legacy task: open, its path, the start phase),
# close, approve (approval approved, planning to building), withdraw (approval withdrawn, building
# to planning), launch (a builder's moves planning, merged-part or merged to building unless the
# approval is withdrawn; every launch ends the parks a launch ends, and the stow, and marks passed
# each ask its past_ask names and each standing wait on one), build (a ticket-done: the same moves),
# done (a builder's whose report starts review-ready or merged moves building to in-review; a
# launch, a ticket-done and a pr leave a task in planning while it lifecycle_waits_in_planning), pr,
# review and rewrite (the PRs, then the review phase: a pr's from any phase, a review's or a
# rewrite's from building, in-review or awaiting-merge, a rewrite's only when the task has a PR,
# since no review is under way without one), merge (its PR merged; with none open, merged-part when
# it names a non-empty phases_left, else merged; else the review phase), ask, settle, park, resume,
# stowing, stowed, stow-failed and worktree (a worktree-added or worktree-returned of a ticket
# worktree, ticket_worktrees) (as the state's fields say); a review that sends findings back and a
# resumed naming a brief also hand the builder a round (lifecycle_round), which a merge with no PR
# left open and a launch of the task's planner end (lifecycle_round_over); a launch with a ticket
# also records its session's ticket (tickets), and every event keeps the running launches (running)
# and the builder whose launch ended (ended_builder).
def lifecycle_step($e):
  if $e.task == team_task then . else
    (lifecycle_table.kinds[$e.event // ""].effect // null) as $effect
    | .seen as $i
    | .seen += 1
    | if .status == "unknown" then .status = "legacy" else . end
    | if $effect == "open" then
        if IN(.status; "unknown", "legacy") then
          .status = "open" | .path = $e.path | .opened_at = $e.ts
          | lifecycle_move(lifecycle_table.paths[$e.path // ""].start // "planning"; $e.ts) | .since = $e.ts
        else . end
      elif $effect == "close" then .status = "closed"
      elif $effect == "approve" then
        .approval = "approved" | .withdrawal = null
        | if .phase == "planning" then lifecycle_move("building"; $e.ts) else . end
      elif $effect == "withdraw" then
        .approval = "withdrawn" | .withdrawal = {ts: $e.ts, message: $e.message}
        | if .phase == "building" then lifecycle_move("planning"; $e.ts) else . end
      elif $effect == "launch" then
        ($e.past_ask // []) as $past
        | (if $e.role == "builder" and IN(.phase; "planning", "merged-part", "merged") and .approval != "withdrawn" and (lifecycle_waits_in_planning | not)
           then lifecycle_move("building"; $e.ts) else . end)
        | .asks |= map(if IN(.id; $past[]) then .passed = true else . end)
        | .parks |= map(select(lifecycle_launch_ends($e) | not) | if .ask != null and IN(.ask; $past[]) then .passed = true else . end)
        | .stow = null
        | if ($e.ticket | type) == "string" and ($e.session | type) == "string" then .tickets[$e.session] = $e.ticket else . end
        | if $e.role == "planner" and ($e.ticket // null) == null then lifecycle_round_over else . end
        | if $e.role == "ops" then .
          else .running = [.running[] | select((.stowed | not) and [.role, .ticket] != [$e.role, ($e.ticket // null)])]
            + [{role: $e.role, ticket: ($e.ticket // null), session: ($e.session // null), builds: ($e | launch_ticket), stowed: false, round: false}]
            | if $e.role == "builder" and ($e.ticket // null) == null then .ended_builder = null else . end
          end
      elif $effect == "build" then
        if IN(.phase; "planning", "merged-part", "merged") and .approval != "withdrawn" and (lifecycle_waits_in_planning | not) then lifecycle_move("building"; $e.ts) else . end
      elif $effect == "done" then
        if $e.role == "builder" and .phase == "building" and ($e.report // "" | tostring | test("^(review-ready|merged) "))
        then lifecycle_move("in-review"; $e.ts) else . end
      elif $effect == "pr" then
        (first($e.url | strings | capture("^https://github\\.com/(?<r>[^/]+/[^/]+)/") | .r | ascii_downcase) // $e.url) as $repo
        | (.prs | map(select(.repo == $repo)) | first) as $old
        | .reviews_before[lifecycle_pr_key($e.url)] //= (.reviews | length)
        | .prs = (.prs | map(select(.repo != $repo)))
          + [{url: $e.url, repo: $repo, head: $e.head,
              number: (first($e.url | strings | capture("/pull/(?<n>[0-9]+)/?$") | .n | tonumber) // null),
              merged: ($old != null and $old.url == $e.url and $old.merged), verdict: lifecycle_verdict($e.head; $e.url)}]
        | if lifecycle_waits_in_planning then . else lifecycle_review_phase($e.ts; lifecycle_table.phases) end
      elif $effect == "review" then
        .reviews += [{head: $e.head, verdict: $e.verdict}]
        | .prs |= map(if same_head(.head; $e.head) then .verdict = $e.verdict else . end)
        | lifecycle_review_phase($e.ts)
        | if ($e.sent_back // []) != [] then lifecycle_round else . end
      elif $effect == "rewrite" then
        any(.prs[]; same_head($e.old_head; .head)) as $named
        | . as $state
        | .prs |= map(if ($named | not) or same_head($e.old_head; .head)
            then .head = $e.head | .url as $url | .verdict = ($state | lifecycle_verdict($e.head; $url))
            else . end)
        | if .prs == [] then . else lifecycle_review_phase($e.ts) end
      elif $effect == "merge" then
        .prs as $prs
        | .prs |= map(if merged_names($e; $prs) then .merged = true else . end)
        | if lifecycle_waits_in_planning then .
          elif lifecycle_open_prs == [] then
            lifecycle_round_over
            | lifecycle_move(if ($e.phases_left | type) == "array" and $e.phases_left != [] then "merged-part" else "merged" end; $e.ts)
          else lifecycle_review_phase($e.ts) end
      elif $effect == "ask" then
        .asks += [{id: $e.id, text: $e.text, ts: $e.ts, i: $i, passed: false, tickets: ($e.tickets // null)}
          + if $e.script == null then {} else {script: $e.script} end]
        | if ($e.ts | tostring) < lifecycle_table.asked_parks_from then .
          else
            .counts.asked = ((.counts.asked // 0) + 1)
            | .parks += [{id: "asked-\(.counts.asked)", kind: "waiting", cause: "ask", typed: true, on: "Daniel",
                reason: "ask \($e.id)", role: null, session: null, ticket: null, ask: $e.id, since: $e.ts, ts: $e.ts,
                i: $i, passed: false, asked: true, tickets: ($e.tickets // null)}]
          end
      elif $effect == "settle" then
        .asks |= map(. as $ask | select($e | settles($ask) | not))
        | if $e.event == "merge-approved" then .parks |= map(select(lifecycle_old_wait_on_daniel | not)) else . end
        | .asks as $asks
        | .parks |= map(select(lifecycle_ask_wait and (.ask as $ask | all($asks[]; .id != $ask)) | not))
      elif $effect == "park" then
        .counts[$e.event] = ((.counts[$e.event] // 0) + 1)
        | if $e.event == "waiting" and $e.cause == "ask" and $e.ask != null
          then .parks |= map(select(.asked == true and .ask == $e.ask | not)) else . end
        | . as $state
        | .parks += [{id: "\($e.event)-\(.counts[$e.event])", kind: $e.event, cause: ($e | park_cause),
            typed: ($e.cause != null), on: ($e.on // null), reason: ($e.reason // null), role: ($e | park_role),
            session: ($e.session // null), ticket: ($e | park_ticket($state)), ask: ($e.ask // null),
            since: ($e.since // $e.ts), ts: $e.ts, i: $i, passed: false,
            builds: ({ticket: ($e | park_ticket($state)), brief: $e.brief} | launch_ticket)}]
      elif $effect == "resume" then
        .parks |= map(select(lifecycle_resume_ends($e) | not))
        | if $e.brief != null then lifecycle_round else . end
      elif $effect == "stowing" then
        .stow = {state: "stowing", cause: ($e.cause // null), roles: ($e.roles // []), since: $e.ts, i: $i}
      elif $effect == "stowed" then
        .stow = {state: "stowed", cause: ($e.cause // null), roles: ($e.roles // []), since: $e.ts, i: $i}
        | .running |= map(.stowed = true)
      elif $effect == "stow-failed" then
        (if .stow.state == "stowing" then .stow else {cause: null, roles: []} end) as $stowing
        | .stow = {state: "failed", cause: $stowing.cause, roles: $stowing.roles, since: $e.ts, i: $i, reason: ($e.reason // null)}
      elif $effect == "worktree" and ($e.ticket | type) == "string" then
        if $e.event == "worktree-added" then .ticket_worktrees |= (if index([$e.ticket]) then . else . + [$e.ticket] end)
        else .ticket_worktrees |= map(select(. != $e.ticket)) end
      else . end
    | [.running[] | . as $l | select($e | ends_launch($l))] as $ended
    | if $ended == [] then .
      else
        .running -= $ended
        | (first($ended[] | select(.role == "builder" and .ticket == null)) // null) as $builder
        | if $builder == null then . else .ended_builder = ($builder | lifecycle_ended_builder) end
      end
  end;

# The task's state worked out afresh: its events, in ledger order, folded from lifecycle_start.
def lifecycle_fold: reduce .[] as $e (lifecycle_start; lifecycle_step($e));

# The task's state: the fold kept on its first event (with_fold), {of, state}, while the array has
# the "of" events that fold was made of, else a fold afresh. So a caller cuts an array from a
# task's events by leaving events out, and never changes, adds or reorders one and keeps the count,
# without dropping the "kept fold" key, which no event of the ledger contract has.
def lifecycle:
  (.[0]["kept fold"]? // null) as $kept
  | if $kept != null and $kept.of == length then $kept.state else lifecycle_fold end;

# A task's events with their state kept on the first, for a program that asks for it more than
# once. The events are then for the program alone: the kept fold is never printed.
def with_fold:
  if . == [] then . else {of: length, state: lifecycle} as $kept | .[0]["kept fold"] = $kept end;

# Why a launch of $role in the task $task (the state is the input) is refused, one string each,
# none when it may go; $past the ask ids the launch names (team-worker --past-ask), $hint whether
# a refused ask's text says how to launch past it, and $role "" a message that launches nothing:
#   1. not open: closed, or not opened (no opened event);
#   2. for every role but ops, Daniel's hold (a standing park of cause daniel-hold, typed or by
#      legacy_cause), naming the resumed that lifts it;
#   3. for every role but ops, an open ask neither $past nor an earlier launch's past_ask names,
#      one that names tickets only for a launch of one of them ($ticket, the launch's
#      launch_ticket, null for none), and each $past id that is no open ask;
#   4. a builder or reviewer of a task, on any path and in any phase, whose plan approval is
#      withdrawn, naming the withdrawal; else of a task of a path whose paths row waits for a plan
#      (plan any or daniel) still planning (its work phase planning: no plan-approved, builder
#      launch or ticket-done yet).
def lifecycle_launch_refusal($task; $role; $past; $hint; $ticket):
  if .status == "closed" then "\($task) is closed"
  elif .status != "open" then "\($task) is not open: the ledger has no opened event for it"
  else
    (if $role == "ops" then empty
     else
       ([.parks[] | select(.cause == "daniel-hold")] | last // empty
        | "\($task) is on Daniel's hold since \(.since) (\(.id)): \(.reason); only Daniel's word lifts it: team-log \($task) resumed id=\(.id) message=<their message id>"),
       (.asks[] | select((.passed | not) and (IN(.id; $past[]) | not)
          and (.tickets == null or ($ticket != null and IN($ticket; .tickets[]))))
        | "\($task) has an unanswered ask, \(.id), since \(.ts)" + (if $hint then "; launch past it with --past-ask \(.id)" else "" end)),
       (.asks as $asks | $past[] | select(IN($asks[].id) | not) | "--past-ask \(.) names no unanswered ask of \($task)")
     end),
    (if IN($role; "builder", "reviewer") and .approval == "withdrawn" then
       "\($task)'s plan approval was withdrawn at \(.withdrawal.ts) in Discord message \(.withdrawal.message | door_id), so it takes no \($role) until Daniel approves the plan again (plan-approved by=Daniel)"
     elif IN($role; "builder", "reviewer") and .phase == "planning" and (lifecycle_table.paths[.path // ""].plan // "none") != "none" then
       "\($task) is \(.path | if test("^[aeiou]") then "an" else "a" end) \(.path) task with no approved plan (no plan-approved), so it takes no \($role) yet"
     else empty end)
  end;
def lifecycle_launch_refusal($task; $role; $past; $hint): lifecycle_launch_refusal($task; $role; $past; $hint; null);
def lifecycle_launch_refusal($task; $role; $past): lifecycle_launch_refusal($task; $role; $past; false);

# The launch refusal (lifecycle_launch_refusal) over a task's events, as team-worker and team-next
# check it before they act.
def launch_refusal($task; $role; $past; $hint; $ticket): lifecycle | lifecycle_launch_refusal($task; $role; $past; $hint; $ticket);
def launch_refusal($task; $role; $past; $hint): launch_refusal($task; $role; $past; $hint; null);
def launch_refusal($task; $role; $past): launch_refusal($task; $role; $past; false);

# How the event $e breaks the table in the state (the input), one string each, nothing when the
# table takes it: a status its kind does not take (closed, with closed-own-retro for a closed
# task's own retro-change, its retro this task; not opened, unknown or legacy, naming the kinds
# that status takes in the table's order; opened already), else a phase it does not take, a park
# (a kind of effect park) with no cause, naming the causes the table gives its kind, a held while
# Daniel's hold (a park of cause daniel-hold) stands, and a resumed whose id names no standing
# park, an ask's wait, or Daniel's hold with no message: every resumed id= the fold would
# not end; a plan-approved not by Daniel on a path whose plan is daniel; a launch
# lifecycle_launch_refusal refuses, by its role and past_ask, so the guard and the table cannot
# disagree; and a stowing while one stands, or a stowed or stow-failed with no stowing standing. A
# kind the table does not list takes default. A line of the team_task is no task's: nothing.
def lifecycle_problems($e):
  ($e | wire_upcast) as $e
  | lifecycle_table as $t
  | ($t.kinds[$e.event] // {}) as $row
  | ($row.status // $t.default.status) as $statuses
  | ($row.phases // $t.default.phases) as $phases
  | def kinds_taken($status): [$t.kinds | to_entries[] | select(.value.status // $t.default.status | index([$status])) | .key];
    def listed($word): if length < 2 then join("") else "\(.[:-1] | join(", ")) \($word) \(.[-1])" end;
  if $e.task == team_task then empty
  elif (.status | IN($statuses[]))
     or (.status == "closed" and $e.retro == $e.task and ("closed-own-retro" | IN($statuses[]))) then
    (if $phases == null or (.phase | IN($phases[])) then empty
     else "\($e.task) is \(.phase) since \(.since), and \($e.event) is taken only while it is \($phases | listed("or"))" end),
    (if $row.effect == "park" and $e.cause == null then
       "a \($e.event) needs a cause, one of \([$t.causes | to_entries[] | select(.value.kinds | index([$e.event])) | .key] | sort | join(", "))"
     else empty end),
    (if $e.event == "held" then
       first(.parks[] | select(.cause == "daniel-hold")) | "\($e.task) is on Daniel's hold already: \(.id) since \(.since)"
     else empty end),
    (if $e.event == "resumed" and $e.id != null then
       (first(.parks[] | select(.id == $e.id)) // null) as $park
       | if $park == null then
           "\($e.task) has no standing park \($e.id); its standing parks: \(.parks | map(.id) | if . == [] then "none" else join(", ") end)"
         elif $park | lifecycle_ask_wait then
           "\($e.id) is the wait on ask \($park.ask), which ends when the ask is answered (team answer), not with a resumed"
         elif ($park | lifecycle_rules.resume == "daniel" and (lifecycle_resume_ends($e) | not)) then
           "\($e.id) is Daniel's hold, which only a resumed with message, Daniel's word, lifts"
         else empty end
     else empty end),
    (if $e.event == "plan-approved" and $e.by != "Daniel" and ($t.paths[.path // ""].plan // "none") == "daniel" then
       "\($e.task) is \(.path | if test("^[aeiou]") then "an" else "a" end) \(.path) task, whose plan only Daniel approves: ask them with team ask \($e.task) plan --file <question>, then team-log \($e.task) plan-approved by=Daniel ask=<id> message=<id>"
     else empty end),
    (if $e.event == "launch" then lifecycle_launch_refusal($e.task; $e.role // ""; $e.past_ask // []; false; $e | launch_ticket) else empty end),
    (if $e.event == "stowing" and .stow.state == "stowing" then "\($e.task) is stowing already, since \(.stow.since)"
     elif IN($e.event; "stowed", "stow-failed") and .stow.state != "stowing" then "\($e.event) with no stowing of \($e.task) standing"
     else empty end)
  elif .status == "closed" then "\($e.task) is closed, and a closed task takes no \($e.event)"
  elif IN(.status; "unknown", "legacy") then
    "\($e.task) is not opened (no opened event), and it takes only \(kinds_taken(.status) | listed("and")) before its opened, not \($e.event)"
  elif $e.event == "opened" then "\($e.task) is opened already, at \(.opened_at)"
  else "\($e.task) is \(.status), and an \(.status) task takes no \($e.event)" end;

# How the event $e breaks the table in the state the task's events (the input) reach
# (lifecycle_problems), one string each.
def transition_problems($e): lifecycle | lifecycle_problems($e);

# The replay of a ledger read as raw lines (jq -nR) against the table, in one pass: each line that
# is a JSON object with a task and an event, read as ledger_events reads it (canonical_event, then
# wire_upcast), checked against its task's state before it (lifecycle_problems), then folded into
# it; a line of the team_task is counted and skipped, and any other line is team-log --check's to
# name. As {total (the lines), from (the table's lifecycle_from), bad: [{line, task, event, ts,
# problems}]}.
def check_lifecycle:
  reduce inputs as $raw ({total: 0, tasks: {}, bad: []};
    .total += 1
    | (if $raw | test("^\\s*$") then null else (try ($raw | fromjson) catch null) end) as $e
    | if ($e | type) == "object" and ($e.task | type) == "string" and ($e.event | type) == "string"
         and $e.task != team_task then
        ($e | canonical_event | wire_upcast) as $e
        | (.tasks[$e.task] // lifecycle_start) as $state
        | [$state | lifecycle_problems($e)] as $problems
        | (if $problems == [] then . else .bad += [{line: .total, task: $e.task, event: $e.event, ts: $e.ts, problems: $problems}] end)
        | .tasks[$e.task] = ($state | lifecycle_step($e))
      else . end)
  | {total, from: lifecycle_table.lifecycle_from, bad};

# The task's status: open (opened by team-open, not closed), closed, legacy (from before
# team-open: events but no opened, not closed) or unknown (no events). Read from the events'
# effects in the lifecycle table with no fold, since every reader of the open tasks asks it of each
# task the ledger ever held; it is the fold's status (lifecycle), as tests/lifecycle.bats holds.
def task_status:
  lifecycle_table.kinds as $kinds
  | map(select(.task != team_task) | $kinds[.event // ""].effect // "none")
  | if . == [] then "unknown" elif any(.[]; . == "close") then "closed"
    elif any(.[]; . == "open") then "open" else "legacy" end;

# The task's PRs, one per repo, as {url, head, number}, in the order of their latest pr events
# (the fold's prs).
def task_prs: lifecycle.prs | map({url, head, number});

# What team-merge is given to act on the PR at $url, over the task's events: T<n>, and --pr <url>
# after it when the task has more than one PR (task_prs, one a repository) or its latest pr event
# is another URL's, a trailing slash aside, since team-merge T<n> alone takes that event's.
def merge_args($url):
  ([.[] | select(.event == "pr")] | last | .url // $url) as $latest
  | .[0].task + (if (task_prs | length) > 1 or ($latest | rtrimstr("/")) != ($url | rtrimstr("/")) then " --pr \($url)" else "" end);

# The head the ledger knows for the PR at $url, from task_prs.
def pr_head($url): task_prs | map(select(.url == $url)) | last | .head;

# The branch the task's PR at $url is being replaced by, over the task's events: the branch of the
# latest branch-renamed whose replaces is $url (a trailing slash aside), while no pr event of that
# PR's repository follows it (the new PR's report ends the replacement); else null. A pass on the
# new branch's head is then a pass with no PR, the old PR staying open.
def replaced_by($url):
  def pr_repo: strings | rtrimstr("/") | sub("/pull/[0-9]+$"; "") | ascii_downcase;
  ($url | rtrimstr("/")) as $at
  | ([to_entries[] | select(.value.event == "branch-renamed" and (.value.replaces | strings | rtrimstr("/")) == $at)] | last) as $r
  | if $r == null or any(.[$r.key + 1:][]; .event == "pr" and (.url | pr_repo) == ($url | pr_repo)) then null
    else $r.value.branch end;

# The url of the PR the PR at $new replaces, over the task's events: the replaces of the latest
# branch-renamed that has one, in $new's repository, when no pr event of that repository other than
# $new's follows it (so a rerun after the new PR's report is logged finds it still); else null.
def replaced_by_pr($new):
  def pr_repo: strings | rtrimstr("/") | sub("/pull/[0-9]+$"; "") | ascii_downcase;
  ($new | rtrimstr("/")) as $at
  | ([to_entries[] | select(.value.event == "branch-renamed" and (.value.replaces | strings | pr_repo) == ($new | pr_repo))] | last) as $r
  | if $r == null or ($r.value.replaces | rtrimstr("/")) == $at
      or any(.[$r.key + 1:][]; .event == "pr" and (.url | strings | rtrimstr("/")) != $at and (.url | pr_repo) == ($new | pr_repo))
    then null
    else $r.value.replaces end;

# Whether a PR of task_prs (the input) has a merged event among $events naming it (merged_names
# among $prs, the task's PRs).
def pr_merged($events; $prs): . as $pr | any($events[]; . as $e | $pr | merged_names($e; $prs));

# The task's phase: closed when it is closed, else held while a held stands, else blocked while
# a blocked stands, wherever either was logged, else the fold's work phase (planning, building,
# in-review, awaiting-merge, merged-part or merged).
def lifecycle_phase:
  if .status == "closed" then "closed"
  elif any(.parks[]; .kind == "held") then "held"
  elif any(.parks[]; .kind == "blocked") then "blocked"
  else .phase end;
def phase: lifecycle | lifecycle_phase;

# The state's latest standing park of $kind, or null.
def lifecycle_park($kind): [.parks[] | select(.kind == $kind)] | last;

# The state's stow under way, {since, cause} of its stowing while one stands, or null.
def lifecycle_stowing: .stow | if . != null and .state == "stowing" then {since, cause} else null end;

# The state's standing parks as team-state shows them, in the order logged, each {id, kind, cause
# (its own, else legacy_cause's), on, reason, since, passed}.
def lifecycle_parks: [.parks[] | {id, kind, cause, on, reason, since, passed}];

# What the task is waiting on, from the fold's latest standing waiting, as {on, reason, since (its
# ts)}, or null.
def lifecycle_waiting: lifecycle_park("waiting") | if . == null then null else {on, reason, since: .ts} end;
def waiting: lifecycle | lifecycle_waiting;

# The asks put to Daniel that no later event settles yet, from the fold, as {id, text, ts}.
def lifecycle_pending_asks: [.asks[] | {id, text, ts}];
def pending_asks: lifecycle | lifecycle_pending_asks;

# The asked events no later event settles yet (the fold's asks), each as {k, ask}: its index among
# the events and the event.
def unsettled_asks: . as $events | [lifecycle.asks[] | {k: .i, ask: $events[.i]}];

# The task's manual QC walk: {since} while it is on, since the ts of its latest walk event when that
# says on, with thread, its conversation_kind, when that names one (interview), and reseeded, the id
# of Daniel's message it reseeded on, and the one port that clears when it has one, else null, as
# for a task with none or a closed one, whose walk ended with it. Read by team-ui --walk,
# capture_refusal, task_state and walk_last_note.
def qc_walk:
  if task_status == "closed" then null
  else map(select(.event == "walk")) | last
    | if .state == "on" then
        {since: .ts} + (if .conversation_kind then {thread: .conversation_kind} else {} end)
        + (if .reseeded then {reseeded: (.reseeded | door_id), reseeded_port} else {} end)
      else null end end;

# How long a walk counts with no message from Daniel, in seconds: a person clicking in Chrome makes
# no session busy, so this is all that tells a walk under way from one left on.
def walk_hold_seconds: 14400;

# Over a task's events: when Daniel last spoke on the walk that is on, the latest of its start and
# its walk-message events, or null with no walk on. A message that reached neither team-thread wait
# nor team-ui --note-file is not among them.
def walk_last_note:
  qc_walk as $walk
  | if $walk == null then null
    else [$walk.since, (.[] | select(.event == "walk-message") | .ts)] | max end;

# Over a task's events: whether a walk is on and still counts at the time <now> (seconds), keeping
# its stack up and its task last to stow. Read by team-stack sweep and plan_tasks.
def walk_holds($now):
  walk_last_note | . != null and ($now - fromdateiso8601) <= walk_hold_seconds;

# The worktrees team-resume could not re-home that still are not made: the latest rehome-failed of
# each project and ticket (none for the task's own worktree in the project) with no later opened,
# worktree-added, worktree-moved, rehomed or worktree-returned of that project and ticket, as
# {project, branch, machine, reason, since}, with ticket for a ticket worktree's, in the order
# they failed.
def rehome_failures:
  . as $events
  | [to_entries[] | select(.value.event == "rehome-failed") | .key as $i | .value as $failed
     | select(all($events[$i + 1:][]; .project != $failed.project or .ticket != $failed.ticket
         or (.event | IN("rehome-failed", "opened", "worktree-added", "worktree-moved", "rehomed", "worktree-returned") | not)))
     | $failed | {project, branch, machine, reason, since: .ts} + if .ticket then {ticket} else {} end];

# The index of the task's latest event of $kind, or -1 when it has none.
def latest_index($kind): [to_entries[] | select(.value.event == $kind) | .key] | last // -1;

# Whether the task is a topic, the assistant's conversation with Daniel on one topic (team-topic):
# its latest opened's path is topic. Over a task's events as an array.
def is_topic: (map(select(.event == "opened")) | last | .path) == "topic";

# The task's interview under way: {since, thread}, the ts and conversation id of its latest
# interview-conversation, while the task is not closed and no planner's done and no plan-approved is
# logged after it, else null, whatever the task's phase; a topic's holds from its
# interview-conversation to its close, whatever is logged between, since its session logs no
# planner's done. Read by task_state and interview_under_way.
def qc_interview:
  latest_index("interview-conversation") as $i
  | if task_status != "closed" and $i >= 0 and (is_topic
      or all(.[$i + 1:][]; ((.event == "done" and .role == "planner") or .event == "plan-approved") | not))
    then .[$i] | {since: .ts, thread: (.conversation | door_id | tostring)} else null end;

# The index of the task's latest stowed, or -1 when it has none.
def latest_stowed: latest_index("stowed");

# Whether the task crashed, read on <machine> (this machine's team name): its latest machine event
# (a stowed, stow-failed, launch or worktree-moved) is a launch on another machine, or one that
# names none (an old launch), so the machine it last ran on stopped without handing it off. A
# launch here with no stow after it is no crash here: this machine restarted, and its worktree is
# live where it was.
def crashed($machine):
  [.[] | select(.event | IN("stowed", "stow-failed", "launch", "worktree-moved"))] | last
  | . != null and .event == "launch" and .machine != $machine;

# Whether the task is stowed, waiting to resume: its latest stowed, for the level or a handoff
# (cause level or handoff, or none, as before team-stow), or a stow-failed, which keeps its
# stowing's roles, names roles to relaunch and no launch follows it, so it waits for the resume or
# for room at the team's level to be relaunched here. A stowing (a stow under way) is not.
def lifecycle_stowed_awaiting_resume: .stow != null and IN(.stow.state; "stowed", "failed") and .stow.roles != [];
def stowed_awaiting_resume: lifecycle | lifecycle_stowed_awaiting_resume;

# What keeps a task's parked work $work (its launches, each {role, builds}: builds the ticket a
# builder builds, launch_ticket's, or null), parked at its event of index <since>, from being
# launched, as text, or null, from the fold: wherever it was logged, its latest Daniel's hold (a
# park of cause daniel-hold, "held: <reason>") or its latest ask no launch passed ("unanswered ask
# <id>: <text>") that names no tickets, or names one $work builds while each of $work is a
# builder of a ticket such an ask names (an ask that names tickets holds only their builders'
# launches); else its latest held of another cause, waiting ("waiting on <on>: <reason>") or
# blocked ("blocked: <reason>") logged after <since>, a passed ask's wait and a wait on an ask
# that names tickets aside. A wait or block before it was the state the work was parked in, which
# its launch resumes, and a paused never holds it, since every park logs one; a resumed, or the
# ask's answer, lifts each.
def lifecycle_hold_since($since; $work):
  def after($kind): [.parks[] | select(.kind == $kind and .i > $since and (.passed | not) and .tickets == null)] | last;
  ([.parks[] | select(.cause == "daniel-hold")] | last) as $hold
  | [.asks[] | select(.passed | not)] as $open
  | ([$open[] | .tickets // [] | .[]] | unique) as $held
  | ($work != [] and all($work[]; .role == "builder" and .builds != null and IN(.builds; $held[]))) as $all_held
  | ([$open[] | select(.tickets == null or ($all_held and (.tickets as $t | any($work[]; IN(.builds; $t[])))))] | last) as $ask
  | if $hold != null then "held: \($hold.reason)"
    elif $ask != null then "unanswered ask \($ask.id): \($ask.text)"
    elif after("held") != null then "held: \(after("held").reason)"
    elif after("waiting") != null then after("waiting") | "waiting on \(.on): \(.reason)"
    elif after("blocked") != null then "blocked: \(after("blocked").reason)"
    else null end;
def lifecycle_hold_since($since): lifecycle_hold_since($since; []);
def hold_since($since): lifecycle | lifecycle_hold_since($since);

# What keeps the task, stowed and waiting to resume, from being relaunched (hold_since the fold's
# stow, its work the running launches of the stow's roles): Daniel's hold or an ask no launch
# passed holds it wherever it was logged, an ask that names tickets only while that work is their
# builders', while a wait or block before the stow was the stowed worker's own state (a planner
# interviewing Daniel), which its relaunch resumes.
def lifecycle_stow_hold:
  (.stow.roles // []) as $roles
  | lifecycle_hold_since(.stow.i // -1; [.running[] | select(IN(.role; $roles[])) | {role, builds}]);
def stow_hold: lifecycle | lifecycle_stow_hold;

# The launches of the task refused for room or for the week and not launched or resumed since: the
# fold's standing parks whose role (park_role) is known and whose cause (park_cause) is room, or is
# limit with no session (one with a session is a session's own usage limit), as {at (the latest
# refusal's time), roles (each role once, in the order refused), cause (the latest refusal's: room
# or limit), hold (hold_since the latest refusal, its work the refused launches: Daniel's hold or an
# ask no launch passed wherever it was logged, an ask that names tickets only while those are their
# builders', while a wait or block before it did not stop the launch tried then)}; null with none,
# or while the task is stowed_awaiting_resume, whose resume relaunches its roles.
def lifecycle_refused_launches:
  if lifecycle_stowed_awaiting_resume then null
  else [.parks[] | select(.role != null and (.cause == "room" or (.cause == "limit" and .session == null)))] as $refused
    | if $refused == [] then null
      else {at: $refused[-1].ts, roles: (reduce $refused[].role as $r ([]; if index([$r]) then . else . + [$r] end)),
            cause: $refused[-1].cause,
            hold: lifecycle_hold_since($refused[-1].i; [$refused[] | {role, builds}])}
      end
  end;
def refused_launches: lifecycle | lifecycle_refused_launches;

# Whether a launch of $role in the task whose events are the input is new work, which waits while
# the machine's cores are full (capacity.jq's capacity_admit and capacity_plan); any other carries
# on work in flight. New: any role of a task with no event, or stowed, waiting to resume; else a
# role but the reviewer that the task has never launched, its first planner, topic or builder.
def launch_is_new($role):
  . == [] or stowed_awaiting_resume
  or ($role != "reviewer" and all(.[]; .event != "launch" or .role != $role));

# Whether the task's worktree in <project> of <ticket> (null for the task's own worktree there)
# resumes on <machine> from the last checkpoint's snapshot: the task crashed, read on <machine>,
# or its latest stowed recorded that worktree with uncommitted changes, which the handoff's
# checkpoint kept as wip/<project>/T<n> (a ticket worktree's as wip/<project>/T<n>--NN) on the
# team home's origin. With two arguments, the task's own worktree in <project>.
def snapshot_due($project; $ticket; $machine):
  crashed($machine) or (latest_stowed as $stowed | $stowed >= 0
    and any(.[$stowed].worktrees[]?; .project == $project and .ticket == $ticket and .uncommitted == true));
def snapshot_due($project; $machine): snapshot_due($project; null; $machine);

# The task's unfinished work: the role of each of the fold's running launches no stowed has followed
# (the launches since its latest stowed that no later event ends, and the builder in a round handed
# to it after its launch ended, lifecycle_round), named once, in the order of those launches and
# rounds. The roles a handoff's stowed records and a crash relaunches. Never ops:
# an ops session runs only on Daniel's request, so on the other machine Daniel asks again.
def unfinished_roles:
  lifecycle
  | [.running[] | select(.stowed | not) | .role]
  | reduce .[] as $role ([]; if index([$role]) then . else . + [$role] end);

# Every worktree the task was given (opened or added), at its latest path (worktree-moved) and on
# its latest branch (branch-renamed), and whether it was returned since, each event matched by
# project and ticket (null for the task's own worktree in its project, so a branch-renamed, which
# names no ticket, renames only that one), ticket the number of a ticket worktree.
def worktree_list:
  . as $events
  | [to_entries[] | select(.value.event == "opened" or .value.event == "worktree-added")
    | .key as $i | .value as $w
    | reduce ($events[$i + 1:][] | select(.project == $w.project and .ticket == $w.ticket)) as $e
        ($w | {project, branch, worktree, ticket, returned: false};
         if .returned then .
         elif $e.event == "worktree-moved" then .worktree = $e.worktree
         elif $e.event == "branch-renamed" then .branch = $e.branch
         elif $e.event == "worktree-returned" and $e.worktree == .worktree then .returned = true
         else . end)];

# The task's branch in <project>, over the task's events as an array: the latest opened,
# worktree-added or branch-renamed of the project with no ticket names it (a ticket worktree's
# branch is never the task's); null when none does.
def task_branch($project):
  [.[] | select((.event | IN("opened", "worktree-added", "branch-renamed")) and .project == $project and .ticket == null)]
  | last | .branch // null;

# Why PR #$number, from the branch $branch, is not task $task's own PR for $project, over the
# task's events as an array (task_branch), one string, or none when it is: the default word, given
# on no head, holds only for the task's own branch.
def task_branch_reasons($task; $project; $branch; $number):
  task_branch($project) as $own
  | if $own == null then "\($task) logged no branch for \($project): no opened, worktree-added or branch-renamed event of it"
    elif $branch != $own then "PR #\($number) comes from \($branch), not \($own), \($task)'s branch for \($project)"
    else empty end;

# A launch's session in the session list ($sessions, from claude agents --json), or null: by the
# short id, or by the start of the full session id (interactive sessions have no short id).
def live_session($session; $sessions):
  if ($session | type) == "string" and $session != "" then
    $sessions | map(select(.id == $session or ((.sessionId // "") | startswith($session)))) | first
  else null end;

# Whether the builder of the launch $launch delivered and nothing is asked of it since, over the
# task's events after that launch: a pr follows it, and after the latest one come only launches of a
# reviewer, what another session logged of itself (a reviewer's done), and a park that is not the
# builder's with its end, by the kinds' effects in bin/lib/lifecycle.json: an event that opens a
# park (held, blocked, waiting, paused) and does not name the builder's session, and one that ends
# parks (resumed, which carries no session) with no brief, after such an opening. A review, an ask,
# an answer, a resumed naming a brief or a later builder's launch is the task asking for work again;
# a denied (the worker went past the denial) and a walk-message (Daniel spoke, the worker did not)
# are neither, and are read as if not there.
def delivered($launch):
  def effect: lifecycle_table.kinds[.event // ""].effect // null;
  $launch.role == "builder" and ($launch.ticket | type) != "string"
  and (map(select(.event | IN("denied", "walk-message") | not)) | (map(.event == "pr") | rindex(true)) as $pr
    | $pr != null
      and (.[$pr + 1:] as $after
        | all(range($after | length); . as $k | $after[$k]
            | if .event == "launch" then .role == "reviewer"
              elif effect == "park" then .session != $launch.session
              elif effect == "resume" then .brief == null and any($after[:$k][]; effect == "park")
              else (.session | type) == "string" and .session != $launch.session end)));

# Whether the builder of the launch $launch, in the task's own worktree (no ticket), is
# superseded, over the task's events after that launch: a later builder launch of the same
# worktree, by its path on this machine (local_path's, $home the home directory), has taken its
# work, one builder holding a worktree's work at a time. A ticket builder keeps its own rule
# (ends_launch's ticket-done).
def superseded($launch; $home):
  ($launch.worktree | local_path($home)) as $wt
  | $launch.role == "builder" and ($launch.ticket | type) != "string"
    and any(.[]; .event == "launch" and .role == "builder" and (.worktree | local_path($home)) == $wt);

# Whether the launch $launch's builder holds a built ticket ($built, built_tickets'), over the
# task's events after that launch: its ticket is one of them and no later launch of the ticket
# follows, so team-next --fill asks it to bring the ticket to the task branch, and meanwhile it is
# neither handed on nor waiting for input.
def holds_built($launch; $built):
  ($launch.ticket | type) == "string" and ($launch.ticket | IN($built[]))
    and all(.[]; .event != "launch" or .ticket != $launch.ticket);

# Whether a live session (an entry of claude agents --json) has a dialog open, a permission
# prompt say: its state is blocked, and its status is waiting or it names a waitingFor. Nothing
# its task waits on answers one, so the sweep finds it whatever parks the task (dialog_findings).
def dialog_open: .state == "blocked" and (.status == "waiting" or .waitingFor != null);

# Whether a live session (an entry of claude agents --json) waits for input, given whether its
# launch's builder is done with its work ($done: delivered's, superseded's or holds_built's): its
# state is blocked, but for such a builder idle with no waitingFor, since Claude Code also calls a
# session blocked when its last turn's summary says it waits on someone, as a builder's does after
# its PR ("awaiting the merge word"), and nobody answers a builder whose worktree a later one has
# taken.
# The sweep's waiting-input (task_findings) and the launcher's stop of finished sessions
# (launch_states) both read it, so they cannot differ.
def waits_for_input($done):
  .state == "blocked" and ((.status == "idle" and .waitingFor == null and $done) | not);

# The task's launches whose sessions a new launch of <role> may stop, over its events as an array,
# each {session, role, worktree (local_path's), stowed, delivered, superseded, built, handed_on};
# <role> "" stands for no new launch (the heartbeat's stow plan, over every open task). delivered is
# whether a builder's launch delivered with nothing asked of it since (delivered's), and superseded
# whether a later builder launch of its worktree follows it (superseded's), and built whether it
# holds a built ticket (holds_built's), all of which launch_states reads. They are every planner and
# reviewer, and every builder when the new worker is a builder (team-worker keeps those of its own
# worktree, one builder holding a worktree's work at a time), or with no new launch every builder
# that a later logged builder launch of its worktree follows, and every ticket builder (a launch
# with a ticket) that its ticket's ticket-done follows. Handed on is a launch the ledger follows
# with a done of its session, or for a builder what else ends it (ends_launch: its ticket's
# ticket-done for a ticket builder, else a pr or any ticket-done) or supersedes it (superseded: a
# later builder launch of its worktree, but for a ticket builder), the done and what else ends it
# counting for none while it holds a built ticket, or with a paused whose cause is stow (park_cause:
# "stowed", "stowed, handoff written") and then a logged launch of its role and worktree (a stow
# carries no session, so it hands on only to the fresh worker that resumes the work, and a resumed
# does not undo it); stowed is whether such a paused follows it, so team-worker can count itself as
# that fresh worker. Any other paused is a wait the worker comes back from, and a review carries no
# session, so a reviewer is handed on by the done logged beside its review. A topic or ops session
# is never one of them, so neither the heartbeat's finished step nor a later launch stops a topic
# waiting on Daniel.
def handed_on_launches($role; $home):
  . as $events
  | built_tickets($home) as $built
  | [to_entries[] | .key as $i | .value
     | select(.event == "launch" and (.session | type) == "string" and .session != "")
     | . as $l | ($l.worktree | local_path($home)) as $wt
     | select(.role == "planner" or .role == "reviewer"
         or (.role == "builder"
             and if $role == "" then any($events[$i + 1:][]; (.event == "launch" and .role == "builder"
                   and (.worktree | local_path($home)) == $wt)
                   or ($l.ticket != null and .event == "ticket-done" and .ticket == $l.ticket))
                 else $role == "builder" end))
     | [range($i + 1; $events | length) | select($events[.] | .event == "paused" and park_cause == "stow")] as $stows
     | ($events[$i + 1:] | superseded($l; $home)) as $superseded
     | ($events[$i + 1:] | holds_built($l; $built)) as $holds
     | {session, role, worktree: $wt, stowed: ($stows != []), delivered: ($events[$i + 1:] | delivered($l)),
        superseded: $superseded, built: $holds,
        handed_on: ($superseded
          or (($holds | not) and any($events[$i + 1:][]; (.event == "done" and .session == $l.session)
            or ($l.role == "builder" and .event != "done" and ends_launch($l))))
          or any($stows[] as $k | $events[$k + 1:][]; .event == "launch" and .role == $l.role
            and (.worktree | local_path($home)) == $wt))}];

# The live sessions of handed_on_launches' launches, given the session list <sessions>, each
# {session, role, worktree, state, handed_on}: state "busy", "waiting for input" (waits_for_input,
# as the sweep reads it, so a builder idle after the pr it delivered, or superseded, is not), "no
# status", "status <its status>" for one that is not idle, "handed-on" for an idle one whose work is
# handed on (the one to stop), "stowed" for an idle one a stow followed, else "idle with no event of
# its own since its launch"; handed_on is the launch's, whatever its state, so team-worker can wait
# for a busy one whose work is handed on.
def launch_states($sessions):
  [.[] | live_session(.session; $sessions) as $live | select($live != null)
   | (.delivered or .superseded or .built) as $done
   | {session, role, worktree, handed_on,
      state: (if $live.status == "busy" then "busy"
              elif $live | waits_for_input($done) then "waiting for input"
              elif $live.status == null then "no status"
              elif $live.status != "idle" then "status \($live.status)"
              elif .handed_on then "handed-on"
              elif .stowed then "stowed"
              elif .built then "its ticket is built, not on the task branch"
              else "idle with no event of its own since its launch" end)}];

# Every launch of the task, live when the session list has its session, with that session's context
# when task_state_json added it, the brief the launch logged (or null), its ticket (a builder's in
# ticket NN's worktree, else null) and its session's name, T<n>-<role>, or T<n>-builder-NN for a
# ticket's launch, as team-worker names it.
def workers($sessions):
  [.[] | select(.event == "launch") | live_session(.session; $sessions) as $live
    | (.ticket // null) as $ticket
    | {role, session, name: ("\(.task)-\(.role)" + if $ticket == null then "" else "-\($ticket)" end), ticket: $ticket,
       launched: .ts, worktree, live: ($live != null), status: $live.status, state: $live.state,
       context: $live.context, brief: (.brief // null)}];

# Where the task is, over its events and its workers: tickets (done, the tickets with a ticket-done,
# each once, but a built one (built_tickets), and total and graph, null here, which task_state_json
# reads from team-tickets and the graph's page and PNG), on (each live worker's role, session and
# brief) and reviews (the count of the task's reviews, and the latest one's verdict, head and
# sent_back, each null when there is none).
def progress($workers; $home):
  {tickets: {done: (([.[] | select(.event == "ticket-done") | .ticket] | unique) - built_tickets($home)),
     total: null, graph: null},
   on: [$workers[] | select(.live) | {role, session, brief}],
   reviews: (map(select(.event == "review"))
     | {count: length} + (last // {} | {verdict, head, sent_back}))};

# The full session ids of the task's launches the session list has.
def live_session_ids($sessions):
  [.[] | select(.event == "launch") | live_session(.session; $sessions) | .sessionId // empty | strings] | unique;

# The latest asked of id $id among the task's events, or null: the ask a plan-approved of that id
# answers.
def latest_asked($id): [.[] | select(.event == "asked" and .id == $id)] | last;

# The word <id> (a word's id, <event>/<task>/<message id>), as the task's word-voided,
# word-deferred and word-confirmed lines leave it, by team-model's word table: logged, the state of
# a word no line names; deferred after a word-deferred of a logged word, which a word-confirmed
# makes logged again; voided after a word-voided, for good. A line the table refuses changes
# nothing: word_state(<id>)
def word_state($word):
  reduce (.[] | select((.event == "word-voided" or .event == "word-deferred" or .event == "word-confirmed") and .word == $word)) as $line
    ("logged";
     if . == "voided" then .
     elif $line.event == "word-voided" then "voided"
     elif $line.event == "word-deferred" then (if . == "logged" then "deferred" else . end)
     elif . == "deferred" then "logged"
     else . end);

# The id of the word a line of Daniel's logs, <event>/<task>/<message id>.
def word_of: "\(.event)/\(.task)/\(.message | door_id)";

# Why the word <id> does not stand, from the latest word-voided or word-deferred naming it among
# the events, as text: "voided at <ts> (<reason>)" or "deferred at <ts>, as Discord could not be
# read (<reason>)", or empty when it stands: word_unstood(<id>)
def word_unstood($word):
  word_state($word) as $state
  | select($state != "logged")
  | last(.[] | select(.event == "word-\($state)" and .word == $word))
  | if $state == "voided" then "voided at \(.ts) (\(.reason))"
    else "deferred at \(.ts), as Discord could not be read (\(.reason))" end;

# The task's plan approval, from its latest plan-approved or plan-approval-withdrawn, or null when
# it has neither, as {state, by, ask, message, plan, scope, parallel, ts, legacy, word}: state
# approved or withdrawn; by, ask, plan, scope and parallel (the phases' caps) the approval's (null
# on a withdrawal, and parallel null when it names none), message (its message's door reference) and
# ts the latest event's; legacy true for an approval logged before T276, with no plan, which is read
# as the coordinator's whatever its by says, so no old line is Daniel's read-back word; word the
# state of Daniel's approval as a word (word_state: logged, deferred or voided), null for any other.
# An approval whose word is voided or deferred does not stand: plan_stands says so.
def plan_approval:
  . as $events
  | [.[] | select(.event == "plan-approved" or .event == "plan-approval-withdrawn")] | last
  | if . == null then null
    elif .event == "plan-approval-withdrawn" then
      {state: "withdrawn", by: null, ask: null, message, plan: null, scope: null, parallel: null, ts,
       legacy: false, word: null}
    else
      (.plan == null) as $legacy
      | {state: "approved", by: (if $legacy then "coordinator" else .by end), ask: (.ask // null),
         message: (.message // null), plan: (.plan // null), scope: (.scope // null),
         parallel: (.parallel // null), ts, legacy: $legacy,
         word: (if $legacy or .by != "Daniel" or .message == null then null
                else word_of as $word | $events | word_state($word) end)} end;

# Whether a plan-approved names a spec.md among the plan's files it recorded (team-log).
def names_spec: (.plan // {}) | keys | any(. == "spec.md" or endswith("/spec.md"));

# Whether the task is a small one (its opened event's path) whose spec.md is its builder's own: a
# builder was launched before any plan-approved named a spec.md, and no planner ever was, so the
# spec and tickets in its task directory are the builder's notes on the approved plan.
def builders_own_spec:
  ([.[] | select(.event == "opened") | .path] | first) == "small"
  and (any(.[]; .event == "launch" and .role == "planner") | not)
  and ([.[] | select((.event == "launch" and .role == "builder") or (.event == "plan-approved" and names_spec))]
       | first | .event) == "launch";

# Whether the task is a small one whose PR is its whole scope, with no approved ticket plan: its
# opened event's path is small, and its latest plan-approved (a withdrawal after it does not undo
# the plan it approved) names no spec.md, or the spec.md is its builder's own (builders_own_spec),
# so any ticket its builder wrote for itself is not a phase to build, and a merge of its PR leaves
# no phase. team_model::plan::whole_by_its_pr (crates/team-model/src/plan.rs) is its twin, which
# teamd's pr report reads, and crates/team-model/tests/plan.rs holds the two equal.
def whole_by_its_pr:
  ([.[] | select(.event == "opened") | .path] | first) == "small"
  and (([.[] | select(.event == "plan-approved")] | last | names_spec | not) or builders_own_spec);

# The index just past $project's latest merged part (a merged with phases left: a phase's PR
# merged and the next phase still to build), 0 with none: the reviews from there on are this
# phase's, so a later phase's first PR is a first review, and so are the tickets done from there on
# (pick_due in bin/lib/team.sh). A merged in another project ends no phase of $project's, so its
# PR's reviews before that merge still stand; one naming no project ends every project's.
def phase_start($project):
  ([to_entries[] | select(.value.event == "merged" and (.value.phases_left | type) == "array"
      and .value.phases_left != [] and (.value.project // $project) == $project) | .key + 1] | last) // 0;

# Whether the task's plan approval stands: plan_approval is approved and, when it is Daniel's word,
# that word is neither voided nor deferred.
def plan_stands: plan_approval | . != null and .state == "approved" and (.word // "logged") == "logged";

# Whether a merge-default-withdrawn, merge-default-restored or merge-breaker-tripped covers the PRs
# of task $task in project $project: its scope is task and it is logged under $task, its scope is
# $project, or all.
# An empty $task or $project names none, so a scope of that kind never covers it.
def default_covers($task; $project):
  (.scope == "task" and .task == $task and $task != "") or (.scope == $project and $project != "") or .scope == "all";

# The circuit breaker (H463). Each candidate commit of the input ({sha, date, message}, date its
# committer date in UTC) whose message says it reverts one or more commits, "This reverts commit <7
# to 40 hex>" anywhere in a line, the sha ended by a character that is no hex digit or by the line's
# end: "<sha> <date> <date in epoch seconds> <each sha it names>".
def breaker_candidates:
  [.message | scan("This reverts commit ([0-9a-fA-F]{7,40})(?![0-9a-fA-F])") | .[0] | ascii_downcase] as $named
  | select($named != [])
  | "\(.sha) \(.date) \(.date | fromdate) \($named | unique | join(" "))";

# What the breaker reads of the ledger, over every event as an array: "known <sha>" for each revert
# a merge-breaker-tripped names, then "merge <merge commit> <task> <url> <ts>" for each unattended
# merge of $project, one whose merged holds delegation or carried, the latest first.
def breaker_ledger($project):
  (.[] | select(.event == "merge-breaker-tripped") | "known \(.revert)"),
  ([.[] | select(.event == "merged" and .project == $project and (.delegation != null or .carried != null)
       and (.merge | type) == "string")]
   | reverse[] | "merge \(.merge) \(.task) \(.url) \(.ts)");

# Whether the event withdraws the default word for its scope until a merge-default-restored gives it
# back: Daniel's own withdrawal, or the circuit breaker's trip.
def default_off: .event == "merge-default-withdrawn" or .event == "merge-breaker-tripped";

# The latest withdrawal (default_off) or merge-default-restored of the events (any array, every
# task's) that covers the PRs of task $task in $project (default_covers), or null: the one that
# decides whether the default word stands for them, which it does unless that is a withdrawal.
def default_cover($task; $project):
  [.[] | select((default_off or .event == "merge-default-restored") and default_covers($task; $project))]
  | last;

# Who a withdrawal of the default word or a merge-default-restored is for, as text: its task,
# "project <name>" or "every project".
def default_scope_text: if .scope == "task" then .task elif .scope == "all" then "every project" else "project \(.scope)" end;

# Why the covering event (default_cover) of a default word that is off (default_off) turned it off,
# as text.
def default_off_reason:
  if .event == "merge-default-withdrawn" then
    "the default word was withdrawn for \(default_scope_text) at \(.ts) in Discord message \(.message | door_id), and not given back since"
  else
    "the circuit breaker tripped for \(default_scope_text) at \(.ts): \(.revert[:7]) reverted \(.url), merged unattended at \(.merged_at), within 7 days; Daniel gives the default word back with merge-default-restored"
  end;

# Each task's projects, over every ledger event as an array: an object mapping each task an opened
# or worktree-added names to the projects of those events, each once.
def task_projects:
  [.[] | select((.event == "opened" or .event == "worktree-added") and (.task | type) == "string")]
  | group_by(.task) | map({key: .[0].task, value: (map(.project | strings) | unique)}) | from_entries;

# The PRs, as {task, project} ("" for none), whose default word the withdrawals and
# merge-default-restored events (the input, every task's) and the events $extra may decide: each
# task a scope task names with each of its projects in $projects (task_projects; none known: no
# project), and no task with each project a scope or a task names, and with none.
def default_prs($extra; $projects):
  ([.[], $extra[] | select(.scope == "task") | .task] | unique) as $tasks
  | ([(.[], $extra[] | .scope | strings | select(. != "task" and . != "all")), ($tasks[] | $projects[.] // [] | .[])] | unique + [""]) as $names
  | [($tasks[] | . as $t | ($projects[$t] // [] | if . == [] then [""] else . end) | .[] | {task: $t, project: .}),
     ($names[] | {task: "", project: .})];

# Whether a merge-default-restored of $restore ({task, scope}) would give the default word back
# anywhere, over the ledger's default_events (an array, every task's): whether some PR it covers
# (default_prs) has a withdrawal as the latest event covering it (default_cover). $projects is
# task_projects'.
def default_restore_withdrawn($restore; $projects):
  . as $events
  | any(default_prs([$restore]; $projects)[];
      . as $pr | ($restore | default_covers($pr.task; $pr.project))
      and ($events | default_cover($pr.task; $pr.project) | default_off));

# The withdrawals of the default word (default_off) that stand, over the ledger's default_events (an
# array, every task's), in ledger order: each that is still the latest event covering some PR
# (default_prs, default_cover), so a giving back of all ends every withdrawal before it, a project's
# ends that project's and its tasks', and a task's that task's, and a withdrawal of all leaves no
# earlier one standing. $projects is task_projects'.
def default_withdrawals($projects):
  [to_entries[] | .value + {i: .key}] as $events
  | [default_prs([]; $projects)[] | . as $pr | $events | default_cover($pr.task; $pr.project)
     | select(default_off)]
  | unique_by(.i) | map(del(.i));

# The kinds of the default merge word: a withdrawal of it and its giving back, Daniel's standing
# word and its withdrawal, and the circuit breaker's trip. Each outlives the task it was logged
# under (open_ledger_events).
def default_kinds:
  ["merge-default-withdrawn", "merge-default-restored", "merge-delegated", "merge-delegation-withdrawn",
   "merge-breaker-tripped"];

# The ledger's events of default_kinds, over every ledger event as an array, in ledger order, each
# giving back with thread, the id of the latest conversation of the task it was logged under (a
# string, or null), where its message may be read back: merge_authority's $withdrawals, which
# default_cover and default_withdrawals read for the default word's two kinds and the breaker's
# trips alone, delegation for Daniel's standing word, and default_refusal for the clearing of a
# refusal.
def default_events:
  . as $all
  | [$all[] | select(.event | IN(default_kinds[]))
     | if .event == "merge-default-restored" then
         .task as $t | .thread = ([$all[] | select(.task == $t and .event == "conversation") | .conversation | door_id | tostring] | last)
       else . end];

# The latest merge-delegated or merge-delegation-withdrawn of the events, or null: the word as it
# last stood or was withdrawn, whose withdrawal merge_authority names in its reason.
def delegation_last:
  [.[] | select(.event == "merge-delegated" or .event == "merge-delegation-withdrawn")] | last;

# Daniel's standing merge word, the latest merge-delegated or merge-delegation-withdrawn of the
# events (an array of the whole ledger's, or the events default_events and its callers gather), when
# that is a merge-delegated, else null: a second merge-delegated after a withdrawal gives it again.
def delegation:
  delegation_last | if . != null and .event == "merge-delegated" then . else null end;

# Whether the repo, <owner>/<name>, is one of $listed, the list's repositories each at the end of
# its moves (as review_app_repos in team.sh prints them, or own_bar and own_projects make them of
# review_app_repo_lines'): compared at the end of its moves (canonical_repo) and in any case, so a
# registry and a list naming a moved repo under either owner agree.
def app_listed($listed):
  (canonical_repo | ascii_downcase) as $repo | any($listed[]; ascii_downcase == $repo);

# The bar merge_authority holds $project to, its $own, as own_bar in team.sh gives it, given $own,
# own_projects' {projects, listed, app} in team.sh: {own: true, app} when $project is the team's
# own (one of projects; agent-team by name always is); {own: false, app} when it is one of listed
# (read as [] when the object has none, as the fallbacks of team-sweep and inbox-rules) while app is
# not null; else false.
def own_in($own; $project):
  if $project == "agent-team" or ($project | IN($own.projects[])) then {own: true, app: $own.app}
  elif $own.app != null and ($project | IN(($own.listed // [])[])) then {own: false, app: $own.app}
  else false end;

# Whether the bar $own (own_bar's or own_in's) is the team's own project's: {own: true, app}.
def own_bar_own: type == "object" and .own == true;

# The project of the task's PR $url (a trailing slash aside), over the task's events: its latest
# pr event's project, else the task's opened one's, else null.
def pr_project($url):
  ($url | rtrimstr("/")) as $url
  | ([.[] | select(.event == "pr" and (.url | strings | rtrimstr("/")) == $url) | .project | strings] | last)
    // (map(select(.event == "opened")) | first | .project);

# Why the changed paths (the input, pr_file_reasons' PR_CHANGED: {path} and, for a rename's old
# path, {path, renamed}) are not within the approved plan's scope $scope, one string per path
# outside, none when $scope is null: an entry ending in / covers every path under it, any other
# that path only.
def scope_reasons($scope):
  def name: if .renamed then "\(.path), renamed to \(.renamed)," else .path end;
  select($scope != null) | .[] | .path as $p
  | select(any($scope[]; . as $entry | if endswith("/") then $p | startswith($entry) else $p == $entry end) | not)
  | "\(name) is outside the approved plan's scope: \($scope | join(", "))";

# The project the review at index $i of the task's events was made in, or null: the project of the
# launch of the session of its reviewer's done, the one teamd logged from the verdict report the
# review names (its report, that done's report_id), or for a review from before reports, the one
# logged after it with no other review between, as a verdict was logged before reports (its review,
# then its reviewer's done). Null for a review logged by hand, with no such done, or whose
# reviewer's launch names no project.
def review_project($i):
  . as $events
  | $events[$i].report as $report
  | (if $report != null then
       first(range(length) | select($events[.] | .event == "done" and .role == "reviewer" and .report_id == $report))
     else
       first(range($i + 1; length) | select($events[.] | .event == "review" or (.event == "done" and .role == "reviewer")))
     end // null) as $d
  | if $d == null or $events[$d].event != "done" then null
    else $events[$d].session as $session
      | ([$events[:$d][] | select(.event == "launch" and .session == $session)] | last | .project?) // null end;

# The indexes of the task's reviews made in $project, in ledger order: every review when $project
# is "" or null, else each whose review_project is $project or null, so a review whose project is
# not known counts for every project, and a task with one project reads every review, as it did
# before reviews ran beside each other in two repositories.
def project_reviews($project):
  . as $events
  | [range(length) | select($events[.].event == "review")
      | select(($project // "") == "" or (. as $i | $events | review_project($i) | . == null or . == $project))];

# The head whose review stands for $head: $head itself when a review of it is logged, or, when a
# caught-up event of the task names $head (by the shorter prefix) as the merge team-catch-up made,
# the head it was made from, followed back the same way, the latest such event first, until a head
# has a review of its own or no event names it. reviewed_head_by($head; match) matches two heads
# by match over [<a>, <b>] instead; exact_reviewed_head by exact_head, so no prefix leads back.
def reviewed_head_by($head; match):
  [.[] | select(.event == "caught-up")] as $ups
  | [.[] | select(.event == "review") | .head] as $reviewed
  | def back($h; $n):
      (first($ups | reverse[] | select([.head, $h] | match)) // null) as $up
      | if $up == null or $n <= 0 or any($reviewed[]; [., $h] | match) then $h
        else back($up.from; $n - 1) end;
    back($head; $ups | length);
def reviewed_head($head): reviewed_head_by($head; same_head(.[0]; .[1]));
def exact_reviewed_head($head): reviewed_head_by($head; exact_head(.[0]; .[1]));

# A base's rules, from GitHub's answers for it: the branch's JSON as input (branches/<base>, whose
# protection is classic protection, on unless it says enabled false), $rules the pages of
# rules/branches/<base> (each an array of the active rulesets' rules, each with its ruleset_id), and
# $rulesets each rulesets/<id> read for a ruleset whose rules require a check or a queue. One
# object, base_rules in bin/lib/team.sh's output: required, each {context, app_id} of both sources,
# once (app_id null where any source meets it: a classic context with no check, a ruleset check with
# no integration_id); strict, whether either requires a head up to date with the base; queue, the
# merge queue rule's parameters, or null; classic, whether classic protection is on the base;
# bypass, whether anyone may merge past the required checks, and bypass_by, each way:
# {protection: <level>} when classic protection requires checks for <level>, not everyone, and
# {ruleset, name, actors} for a ruleset read with bypass actors, each "<type>[ <id>] (<mode>)",
# actors null when the answer lists none because this token may not see them.
def base_rules($rules; $rulesets):
  (.protection != null and .protection.enabled != false) as $classic
  | (if $classic then .protection.required_status_checks // {} else {} end) as $protected
  | ($rules | add // []) as $rules
  | [$rules[] | select(.type == "required_status_checks") | .parameters // {}] as $checks
  | (($protected.checks // []) | map({context, app_id: (.app_id // null)})) as $pinned
  | ([$pinned[], ($protected.contexts // [] | .[] | select(IN($pinned[].context) | not) | {context: ., app_id: null}),
      ($checks[].required_status_checks[]? | {context, app_id: (.integration_id // null)})] | unique) as $required
  | ((if $classic and ($pinned + ($protected.contexts // []) | length > 0) and $protected.enforcement_level != "everyone"
      then [{protection: ($protected.enforcement_level // "no one")}] else [] end)
     + [$rulesets[] | select(.bypass_actors != []) | {ruleset: .id, name,
         actors: (.bypass_actors | if . == null then null
           else map("\(.actor_type)\(if .actor_id == null then "" else " \(.actor_id)" end) (\(.bypass_mode // "always"))") end)}]) as $by
  | {required: $required,
     strict: ($protected.strict == true or any($checks[]; .strict_required_status_checks_policy == true)),
     queue: (first($rules[] | select(.type == "merge_queue") | .parameters // {}) // null),
     classic: $classic, bypass: ($by != []), bypass_by: $by};

# How a base's rules, base_rules' object as input, fail to hold the reviewer App $app's check, each
# one object, none when it holds: {kind: "pin"} when no required check agent-review is pinned to
# the App's id (a context alone is a commit status's, met by any token); {kind: "admins", level}
# when classic protection enforces its required checks for less than everyone, so an administrator
# could merge past them; and {kind: "bypass", ruleset, name, actors} for each ruleset with bypass
# actors (bypass_text says it). team-merge's default word and team-doctor's review app line both
# read the pin through it.
def review_app_pin_problems($app):
  (select(any(.required[]?; .context == "agent-review" and .app_id == $app) | not) | {kind: "pin"}),
  (.bypass_by[]? | if has("protection") then {kind: "admins", level: .protection} else {kind: "bypass"} + . end);
# A ruleset's bypass, a bypass problem as input, as a sentence's end after "<base>'s", with $on
# (" on <repo>", or "") after the ruleset's name.
def bypass_text($on):
  "ruleset \(.name) (\(.ruleset))\($on) " + if .actors == null
    then "has bypass actors that cannot be read, so who may merge past its required checks is not known"
    else "lets \(.actors | join(", ")) merge past its required checks" end;

# Whether a failure entry of team-ci-wait's is a job that has not completed, so no failure of any
# class: infrastructure of kind queued (waiting for a runner), stuck (still pending though its run
# completed) or missing (not reported while a workflow run there was open). team-ci-wait lists
# them when its own clock ran out first, but the run may still pass, so a PR the queue merges
# after is no merge over a failure, and one it drops on its check timeout is one to enqueue again.
def pending_job:
  .class == "infrastructure" and (.kind | IN("queued", "stuck", "missing"));
# A list of failure entries without its jobs not completed.
def completed_failures:
  map(select(pending_job | not));

# Whether the merge queue dropped a PR for a runner backlog, a dequeued event or team-land's result
# as input (its reason and failed): no rules failure, and either a job not completed (pending_job)
# stands in the list, which beats a failure of the PR's own listed beside it, since the trial run
# was still going when the queue gave up and the next run shows whether that failure holds, or the
# reason is checks_timed_out, the queue's check timeout, whatever follows a ";", with no failure of
# the PR's own. The checks waited on runners, so a plain run again meets the same wait.
def runner_backlog:
  (.failed // []) as $f
  | (any($f[]; .class == "rules") | not)
    and (any($f[]; pending_job)
      or (((.reason // "") | split(";") | .[0]) == "checks_timed_out" and (any($f[]; .class == "pr") | not)));
# The next step after such a drop, the one team-merge, team-next --ci and team-sweep's merge-due
# name, $merge being what team-merge is given (merge_args).
def runner_step($repo; $merge):
  "the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of \($repo)'s merge queue while the backlog stands, and run team-merge \($merge) again once they say the runners are back";

# One line for each failure of a list (the input) a PR merged over, as team-land and team-merge say
# them: "  <name> failed[ as <class>][ (<step>)][: <link>]", or "was not reported" for a check that
# never reported.
def merged_over_lines:
  .[] | "  \(.name) \(if .kind == "missing" then "was not reported" else "failed" end)"
    + (if .class == "pr" then "" else " as \(.class)" end)
    + (if (.step // "") == "" then "" else " (\(.step))" end)
    + (if (.link // "") == "" then "" else ": \(.link)" end);

# Where the PR at $url stands with its base's merge queue, over the task's events, or null: by the
# latest queued, dequeued or merged naming the URL (a trailing slash aside), which team-merge logs
# as it lands a PR through the queue, {state: "queued", since, head} for a queued (its ts and head),
# {state: "dequeued", since, reason, head, failed, round_due, rules_due, runners_due} for a
# dequeued, and null for a merged or with none. A queued stands only for its head: once the task
# logged another head after it (a pr event of the URL, or any review of the task, whichever of its
# PRs it read, since a fix after findings is reviewed at a head no pr event logs and a review names
# no PR), the PR left the queue with no team-merge to log its dequeued, a push having dropped it,
# and it is null.
# round_due says the queue dropped the PR for a failure of its own on the trial merge (a failed of
# class pr, with no job not completed beside it unless a rules failure stands too: runner_backlog)
# with no pr event of the URL and no review of the task since: the head passed what the trial merge
# failed, so it is the builder's merge-base round, then a rereview, never a second enqueue of the
# same head; beside a rules failure too, since the queue cancels the rest of a trial commit it gives
# up, so a roll-up whose shards it cancelled reads as the rules' once no run is open, and a rules
# gap that is real shows alone on the round's new head.
# rules_due says the queue dropped the PR for a check the base's rules require and no workflow made
# on the trial commit (a failed of class rules), with no failure of the PR's own, no pr event of the
# URL and no review of the task since: the trial merge cannot be judged until every required check
# runs there, so the fix is the base's rules or a workflow's merge_group trigger, then a
# team-merge, whose queued ends it.
# runners_due says the queue dropped the PR for a runner backlog (runner_backlog), with no pr event
# of the URL and no review of the task since: the trial run did not finish, so team-merge runs
# again once the runners are back, and its queued ends it.
def queue_state($url):
  ($url | rtrimstr("/")) as $u
  | . as $events
  | ([range(length) | select($events[.] | (.event | IN("queued", "dequeued", "merged")) and (.url | strings | rtrimstr("/")) == $u)]
     | last) as $i
  | if $i == null then null
    else $events[$i] as $e
    | [$events[$i + 1:][] | select((.event == "pr" and (.url | strings | rtrimstr("/")) == $u) or .event == "review")] as $since
    | if $e.event == "queued" then
        if any($since[]; (.head | type) == "string" and (same_head(.head; $e.head) | not)) then null
        else {state: "queued", since: $e.ts, head: $e.head} end
      elif $e.event == "dequeued" then
        ($since == [] and any($e.failed[]?; .class == "pr") and ($e | runner_backlog | not)) as $round
        | {state: "dequeued", since: $e.ts, reason: $e.reason, head: $e.head, failed: ($e.failed // []),
           round_due: $round, rules_due: ($since == [] and ($round | not) and any($e.failed[]?; .class == "rules")),
           runners_due: ($since == [] and ($e | runner_backlog))}
      else null end
    end;
# The task's PRs not merged that stand in the merge queue (queue_state is queued), from task_prs,
# each with since, the queued's ts.
def queued_prs:
  . as $events
  | task_prs as $prs
  | [$prs[] | select(pr_merged($events; $prs) | not) | . as $pr
     | ($events | queue_state($pr.url)) | select(.state? == "queued") | $pr + {since}];
# The task's PRs not merged that the merge queue dropped for a failure of their own on the trial
# merge, with no head logged or reviewed since (queue_state's round_due), from task_prs, each with
# since, the dequeued's ts, and failed, the names of the checks of its own that failed.
def trial_failed_prs:
  . as $events
  | task_prs as $prs
  | [$prs[] | select(pr_merged($events; $prs) | not) | . as $pr
     | ($events | queue_state($pr.url)) | select(.round_due? == true)
     | $pr + {since, failed: [.failed[] | select(.class == "pr") | .name]}];
# The base of the task's $project, over the task's events as an array, or null: the base of its
# latest opened or worktree-added of the project with no ticket (a ticket worktree's base is the
# task's branch).
def task_base($project):
  [.[] | select((.event | IN("opened", "worktree-added")) and .project == $project and .ticket == null)]
  | last | .base // null;
# The task's PRs not merged that the merge queue dropped for a check the base's rules require and
# no workflow made on the trial commit, with no head logged or reviewed since (queue_state's
# rules_due), from task_prs, each with since, the dequeued's ts, failed, the failures of those
# checks (class rules) as the dequeued holds them, and base, the base of the PR's project
# (task_base of the project the latest queued of the PR names, else the task's opened one), or
# null when no event says it.
def trial_rules_prs:
  . as $events
  | task_prs as $prs
  | (first(.[] | select(.event == "opened") | .project) // null) as $opened
  | [$prs[] | select(pr_merged($events; $prs) | not) | . as $pr
     | ($events | queue_state($pr.url)) | select(.rules_due? == true)
     | ([$events[] | select(.event == "queued" and (.url | strings | rtrimstr("/")) == ($pr.url | rtrimstr("/"))) | .project | strings]
        | last // $opened) as $project
     | $pr + {since, failed: [.failed[] | select(.class == "rules")],
              base: (if $project == null then null else $events | task_base($project) end)}];
# A list of names as a phrase: "a", "a and b", "a, b and c".
def name_list: if length < 2 then join("") else "\(.[:-1] | join(", ")) and \(.[-1])" end;

# The rules failures of a list of failures (the input, as a dequeued's failed holds them) by what
# requires each check, as team-ci-wait's source says: [{source, names}], source rules (the base's
# rules, as a failure logged without a source is) then required_checks (the project's alone), each
# with the names in their order, once each, and a source with none left out.
def rules_failures:
  [.[]? | select(.class == "rules")] as $rules
  | [("rules", "required_checks") as $source
     | {source: $source, names: (reduce ($rules[] | select((.source // "rules") == $source) | .name) as $n ([];
         if IN(.[]; $n) then . else . + [$n] end))}
     | select(.names != [])];
# Why a list of failures (the input) dropped a PR, a clause for each source of rules_failures:
# "<names> never reported on <where>, which <base>'s rules require" ("the base" for a null
# $base), then "; <names> never reported on <where>, which the project's required_checks
# require".
def rules_reason($base; $where):
  [rules_failures[] | "\(.names | name_list) never reported on \($where), which "
    + (if .source == "rules" then "\($base // "the base")'s rules require" else "the project's required_checks require" end)]
  | join("; ");
# The next step for a PR such failures (the input) dropped, the one team-merge and team-next --ci
# name (team-sweep's trial-rules words its own, in trial_rules_findings), by the sources of
# rules_failures: for the base's rules alone, "the base's rules require a check no workflow makes
# on a trial commit: run team-doctor (its merge queue line), fix the workflow's merge_group trigger
# or ask Daniel to change <repo>'s ruleset, then run team-merge <merge> again", $merge being what
# team-merge is given (merge_args); for the project's required_checks it names them among the
# requirers and "or the project's required_checks in the registry" among the fixes, and without the
# rules it names neither team-doctor nor the ruleset.
def rules_step($repo; $merge):
  [rules_failures[].source] as $sources
  | IN($sources[]; "rules") as $rules
  | IN($sources[]; "required_checks") as $registry
  | ([if $rules then "the base's rules" else empty end, if $registry then "the project's required_checks" else empty end]
     | name_list)
    + " require a check no workflow makes on a trial commit: "
    + (if $rules then "run team-doctor (its merge queue line), " else "" end)
    + "fix the workflow's merge_group trigger"
    + (if $registry then " or the project's required_checks in the registry" else "" end)
    + (if $rules then " or ask Daniel to change \($repo)'s ruleset" else "" end)
    + ", then run team-merge \($merge) again";

# The project a PR (one of lifecycle.prs, the input) is of, as the task's reviews show it ($events),
# or null: the project (review_project) of the latest review that names a head one of the PR's pr
# events logged, by the shorter prefix.
def pr_review_project($events):
  (.url // "" | tostring | rtrimstr("/")) as $url
  | [$events[] | select(.event == "pr" and ((.url // "" | tostring | rtrimstr("/")) == $url)) | .head] as $heads
  | [range($events | length) | select($events[.] | .event == "review" and (.head as $h | any($heads[]; same_head(.; $h))))
      | . as $i | $events | review_project($i) | strings] | last;

# What waits on the checks of a pass in $project, over the task's events, or null: null unless the
# latest review made in $project (project_reviews; the task's latest when $project is null or "") is
# a pass on one of its PRs not merged, the PR whose head the pass names (by the shorter prefix),
# else the latest PR whose first pr event came before the pass (a fix's head, which no pr event
# logs), a PR the reviews show as another project's (pr_review_project) left out. Else {project,
# review, url, reviewed, head, since, state, reruns}: project $project, null when it is null or "";
# review the index of the pass in the events; url the PR's; reviewed the passed head; head the
# latest caught-up since the pass made from the passed head or from the head followed so far
# (team-catch-up logs from as the reviewed head, so a second catch-up names the passed head again;
# reviewed_head's rule, forward), else reviewed; state the outcome of the latest ci of head on the
# PR logged after the pass and that catch-up (passed, failed, infrastructure, pending or conflict),
# waiting when none, and waiting again after a failed one once a builder's done follows it with no
# pr of the PR at another head between them (the round's answer on the same head: a rerun that
# passed); since the ts of the latest of the pass, that catch-up, each ci and ci-rerun of head on
# the PR logged after them (a rerun starts the wait again) and that done; reruns the names of the
# checks with a ci-rerun of head on the PR, whenever logged, each once, in the order first rerun.
# URLs compare with a trailing slash aside.
def project_checks_wait($project):
  . as $events
  | def url_of: .url // "" | tostring | rtrimstr("/");
    (project_reviews($project) | last) as $r
  | if $r == null or $events[$r].verdict != "pass" then null
    else $events[$r] as $pass
    | [$events[:$r][] | select(.event == "pr") | url_of] as $before
    | [lifecycle.prs[] | select(url_of as $u | any($before[]; . == $u))
        | select(pr_review_project($events) as $p | ($project // "") == "" or $p == null or $p == $project)] as $prs
    | (first($prs[] | select(same_head(.head; $pass.head))) // ($prs | last)) as $pr
    | if $pr == null or $pr.merged then null
      else ($pr | url_of) as $url
      | (reduce range($r + 1; length) as $i ({head: $pass.head, at: $r};
          $events[$i] as $e
          | if $e.event == "caught-up" and ($e | url_of) == $url and (same_head($e.from; .head) or same_head($e.from; $pass.head))
            then {head: $e.head, at: $i}
            else . end)) as $up
      | [range($up.at + 1; length)
          | select($events[.] | (.event == "ci" or .event == "ci-rerun") and url_of == $url and same_head(.head; $up.head))] as $ends
      | ([$ends[] | select($events[.].event == "ci")] | last) as $c
      | (if $c == null then null else $events[$c] end) as $ci
      | (if $ci.outcome == "failed" then
           (first(range($c + 1; length) | select($events[.] | .event == "pr" and url_of == $url and (same_head(.head; $up.head) | not)))
            // length) as $moved
           | [range($c + 1; $moved) | select($events[.] | .event == "done" and .role == "builder")] | last
         else null end) as $answer
      | {project: (if ($project // "") == "" then null else $project end), review: $r,
         url: $pr.url, reviewed: $pass.head, head: $up.head,
         since: ([$ends[], $answer | values] | max | if . == null then $events[$up.at].ts else $events[.].ts end),
         state: (if $answer != null then "waiting" else $ci.outcome // "waiting" end),
         reruns: (reduce ($events[] | select(.event == "ci-rerun" and url_of == $url and same_head(.head; $up.head)) | .check) as $c
           ([]; if any(.[]; . == $c) then . else . + [$c] end))}
      end
    end;

# The projects the task's reviews were made in (review_project), each once, in the order first
# reviewed; none while no review's project is known.
def review_projects:
  . as $events
  | reduce (range(length) | select($events[.].event == "review") | . as $i | $events | review_project($i) | strings) as $p
      ([]; if any(.[]; . == $p) then . else . + [$p] end);

# The task's checks wait with the project and the review it stands on, or null: of each project
# its reviews were made in (review_projects; of every review when none is known), that project's
# wait (project_checks_wait); the first, in the order of their passes, with no wait ended yet (its
# state waiting or pending), else the first that ended blocked (infrastructure, armed again on
# Daniel's word), else the latest that passed, else the latest that failed. So a pass in one
# repository keeps its wait while another repository's review is logged after it, or while
# another's wait is blocked or its failed checks are out as a round. project is null when no
# review's project is known, and review is the index of the pass in the task's events.
def checks_wait_of:
  [(review_projects | if . == [] then [null] else . end)[] as $p | project_checks_wait($p) | values]
  | sort_by(.review)
  | first(.[] | select(.state | IN("waiting", "pending")))
    // first(.[] | select(.state == "infrastructure"))
    // (map(select(.state == "passed")) | last)
    // last;

# checks_wait_of without its project and review, as team-state prints it.
def checks_wait: checks_wait_of | if . == null then null else del(.project, .review) end;

# Whether the launch (the input) may be one of $project's: any launch when $project is "" or
# null, else one in $project or naming no project, as project_reviews counts a review whose
# project is not known for every project.
def launch_in($project): ($project // "") == "" or .project == null or .project == $project;

# The index of the latest ci of outcome failed logged after index $r of the task's events on a PR
# in the repo $repo (owner/name, either owner of a moved one, in any case), or naming no PR, or
# null: a pass's failed checks that went back as a round (team-next T<n> --ci's), or a findings
# round's look. A ci of any PR counts when $repo is "" or null.
def failed_ci_after($r; $repo):
  . as $events
  | ($repo // "") as $repo
  | "https://github.com/\($repo | canonical_repo | ascii_downcase)/pull/" as $prs
  | [range($r + 1; length) | select($events[.] | .event == "ci" and .outcome == "failed"
      and ($repo == "" or .url == null or (.url | canonical_url | ascii_downcase | startswith($prs))))]
  | last;

# Whether no launch took the round event $at of the task's events started in $project: none there
# (launch_in) followed it but an ops session's aside or a ticket builder's, which works in a
# worktree of its own, not the PR's.
def round_untaken($at; $project):
  any(.[$at + 1:][]; .event == "launch" and .role != "ops" and (.ticket | type) != "string" and launch_in($project)) | not;

# What waits on a fix round in $project, whose repo is $repo, over the task's events, or null: the
# latest review made in $project (project_reviews) when it sent findings back and no launch took
# them (round_untaken), {review: <its index>, ci: null}; else the latest ci of outcome failed after
# that review on a PR of $repo (failed_ci_after) when no launch took it, {review, ci: <its index>}.
# So a review, a ci or a launch of one repository never starts or takes another's round; with
# $project "" or null, every review, ci and launch counts, as it did before reviews ran beside each
# other in two repositories.
def round_wait($project; $repo):
  (project_reviews($project) | last) as $r
  | if $r == null then null
    elif (.[$r].sent_back // []) != [] and round_untaken($r; $project) then {review: $r, ci: null}
    else failed_ci_after($r; $repo) as $c
      | if $c != null and round_untaken($c; $project) then {review: $r, ci: $c} else null end end;

# Why the task's reviews do not let the default word, given on no head, merge the PR's head $head
# unasked, one string per reason, none when they do, judged on the latest review of
# reviewed_head($head), so a head team-catch-up made with no review of its own stands on the review
# of the one it was made from (both named): no review of that head (by the shorter prefix) is
# logged; the latest one is not a pass; it logged no guarded list, or named guarded areas in it (an
# area retired since, which a review logged before may name, is not one); and each review of the
# task, of any head, that left out its finding counts or counted a security or real-data finding,
# fixed or not, named by its head and time.
def unattended_review_reasons($head):
  reviewed_head($head) as $reviewed_head
  | "\($reviewed_head[:7])\(if same_head($reviewed_head; $head) then "" else " (caught up to \($head[:7]))" end)" as $named
  | ([.[] | select(.event == "review" and same_head(.head; $reviewed_head))] | last) as $reviewed
  | "the latest review of the head \($named), at \($reviewed.ts), " as $latest
  | (if $reviewed == null then "no review of the head \($named) is logged, so no reviewer has passed it"
     elif $reviewed.verdict != "pass" then "\($latest)is \($reviewed.verdict), not pass"
     else empty end),
    ($reviewed | select(. != null) | [(.guarded // [])[] | select(IN(guarded_areas[]))] as $areas
     | if has("guarded") | not then "\($latest)logged no guarded areas, so no reviewer has said the change touches none"
       elif $areas != [] then "\($latest)found the change touching guarded areas: \($areas | join(", "))"
       else empty end),
    (.[] | select(.event == "review") | "the review of the head \(.head[:7]), at \(.ts), " as $review
     | if has("findings") | not then
         "\($review)logged no finding counts, so whether it found a security or real-data issue is not known"
       else
         [.findings | ("security", "real-data") as $kind | .[$kind] | select(. > 0)
           | "\(.) \($kind) finding\(if . == 1 then "" else "s" end)"]
         | select(length > 0)
         | "\($review)counted \(join(" and ")): such a finding on the task, even fixed, comes back to Daniel"
       end);

# Why the task's reviews do not let Daniel's word on the head $approved, the merge-approved at index
# $at, carry to $head through commits of the branch's own, one string per reason, none when they do:
# the latest review of reviewed_head($head) was logged before that event, then what
# unattended_review_reasons says of $approved and of $head, each reason once.
def carry_review_reasons($approved; $head; $at):
  reviewed_head($head) as $reviewed
  | ([to_entries[] | select(.value.event == "review" and same_head(.value.head; $reviewed))] | last) as $latest
  | [(select($latest != null and $latest.key < $at)
       | "the latest review of the head \($reviewed[:7]), at \($latest.value.ts), was logged before Daniel's word: review it again, or ask again"),
     unattended_review_reasons($approved), unattended_review_reasons($head)]
  | reduce .[] as $reason ([]; if IN(.[]; $reason) then . else . + [$reason] end) | .[];

# The merge-word-refused of the PR $url with word "default" that still stands for the head $head,
# over the task's events: the latest of the PR names $head (same_head), and no event that records
# its cause fixed was logged after it: a plan-approved or branch-renamed of the task (later in the
# events), a merge-delegated or a merge-default-restored covering the PR (default_covers, in
# $withdrawals, default_events', whose events are told apart by their ts, strictly later, since the
# ledger's order holds only within a task), or null. A cause the ledger cannot show (the short list,
# a proof audit, the App's pin) ends with a new head, which names another head.
def default_refusal($url; $head; $project; $withdrawals):
  . as $events
  | (first($events[] | .task | strings) // "") as $task
  | ([to_entries[] | .value + {i: .key}
      | select(.event == "merge-word-refused" and (.word // "default") == "default" and (.url | strings | rtrimstr("/")) == $url)]
     | last) as $refused
  | if $refused == null or ($refused.head | same_head(.; $head) | not) then null
    elif any($events[$refused.i + 1:][]; .event == "plan-approved" or .event == "branch-renamed") then null
    elif any($withdrawals[]; .ts > $refused.ts
          and (.event == "merge-delegated" or (.event == "merge-default-restored" and default_covers($task; $project)))) then null
    else $refused end;

# The merge-word-refused of the PR $url with word "carried" that stands, over the task's events (an
# array): the latest logged after the PR's latest merge-approved, unless a head logged since by a pr
# event of the PR or a review is another one (pr_heads), or null.
def carried_refusal($url):
  ($url | rtrimstr("/")) as $url
  | . as $events
  | ([to_entries[] | select(.value.event == "merge-approved" and (.value.url | strings | rtrimstr("/")) == $url) | .key]
     | last) as $word
  | ([to_entries[] | select(.value.event == "merge-word-refused" and .value.word == "carried"
        and (.value.url | strings | rtrimstr("/")) == $url)] | last) as $refused
  | if $refused == null or $word == null or $refused.key < $word then null
    elif any($events[$refused.key + 1:][]; (.event == "review" or (.event == "pr" and (.url | strings | rtrimstr("/")) == $url))
          and (.head | type) == "string" and (same_head(.head; $refused.value.head) | not)) then null
    else $refused.value end;

# The words PR $url of $project at the head $head may merge on, from the task's events (as an array)
# alone, every reader's one derivation of them: {words, word}, words the per-head word and then the
# default word, in the order team-merge tries them, each {word: "head" or "default", applies, holds,
# reasons, facts}, and word the first that holds on the ledger, or null. $own is the bar $project is
# held to (own_bar in bin/lib/team.sh): {own: true, app} for the team's own project, app the
# reviewer App's id or null while it is off; {own: false, app} for a project whose agent-review the
# App posts beside it (bin/lib/review-app-repos), which gets exactly the reasons any other project
# gets, since what differs for it is GitHub's check, which team-merge reads; else false. Its two
# own-project reasons read own, never the value's truth; $withdrawals is the ledger's
# default_events, every task's, in ledger order, each giving back with thread, the latest thread of
# the task it was logged under, when team-merge adds it.
# The per-head word applies when a merge-approved names $url (the latest counts, a trailing slash
# aside); its one reason is that none does, or that no pr event of $url, nor a review since,
# logged the head it names; facts: approval (the event, with i its index), head (the head it
# names, or null for a legacy one) and logged ({ts, event} of the event its message is timed
# against: head_logged's, or a legacy one's latest pr event of $url, or null).
# The default word, the approved plan, applies while plan_approval is approved; its reasons: no
# approval, or one withdrawn; on the team's own project with the App off, the one reason that it
# merges unattended only behind the reviewer App's check, which is not set up; else, on the team's
# own project, that the approval is a legacy one, or the coordinator's while Daniel's standing merge
# word does not stand (delegation over $withdrawals; never given, or withdrawn, naming when and in
# which message), and on every project that the default is withdrawn for the task, $project or every
# project (the latest of $withdrawals covering the PR, default_cover, is a withdrawal or a trip of
# the circuit breaker), that the task logged no branch for $project,
# unattended_review_reasons($head), and last that team-merge refused the default word for $head and
# the refusal stands (default_refusal). Its facts, null unless it applies: the approval's by, ts,
# legacy, plan and scope, branch (task_branch), restored (that latest event when it is a giving
# back, whose message team-merge reads back, else null), withdrawn (that latest event when it is a
# withdrawal or a trip of the circuit breaker, else null), delegation (the standing merge-delegated
# when the approval is the coordinator's on the team's own project and the word stands, whose
# message team-merge reads back, else null), and for Daniel's approval its ask, message and asked
# (the latest asked of that id before the approval, or null).
# A word holds on the ledger when it applies with no reason; team-merge checks what the ledger
# cannot show (Discord, git, the plan's files and GitHub's) before it merges on one.
def merge_authority($url; $head; $project; $own; $withdrawals):
  . as $events
  | (first(.[] | .task | strings) // "the task") as $task
  | ([to_entries[] | .value + {i: .key}
      | select(.event == "merge-approved" and (.url | strings | rtrimstr("/")) == $url)] | last) as $approval
  | ($approval.head // null) as $approved
  | (if $approval == null then null
     elif $approved == null then [.[] | select(.event == "pr" and (.url | strings | rtrimstr("/")) == $url)] | last
     else head_logged($url; $approved) end) as $logged
  | (first(if $approval == null then empty else $approval | word_of as $word | $events | word_unstood($word) end) // null) as $unstood
  | (first($events | carried_refusal($url) | select(. != null and same_head(.head; $head))
           | "team-merge refused \(if .carried != null and (.carried | same_head(.; $head)) then "Daniel's word at" else "to carry Daniel's word to" end) \(.head[:7]) at \(.ts): \(.reasons | join("; "))") // null) as $refused
  | {word: "head", applies: ($approval != null),
     reasons: (if $approval == null then ["no merge-approved event for \($url): Daniel's word is not recorded"]
               elif $unstood != null then ["merge-approved names Discord message \($approval.message | door_id), a word the re-check \($unstood): ask Daniel for the word again"]
               elif $logged == null then ["merge-approved names the head \(($approved // "")[:7]), which no pr event of \($url), nor a review since, logged: ask again on the PR's head"]
               else [] end + [$refused | strings]),
     facts: {approval: $approval, head: $approved, logged: (if $logged == null then null else $logged | {ts, event} end), unstood: $unstood,
             refused: $refused}} as $per_head
  | plan_approval as $plan
  | ([to_entries[] | select(.value.event == "plan-approved")] | last | .key) as $at
  | ($withdrawals | default_cover(first($events[] | .task | strings) // ""; $project)) as $cover
  | ($withdrawals | delegation_last) as $standing_last
  | (if $standing_last != null and $standing_last.event == "merge-delegation-withdrawn" then $standing_last else null end) as $standing
  | (if ($own | own_bar_own) and $plan.state == "approved" and $plan.by != "Daniel" and ($plan.legacy | not)
        and $own.app != null then $withdrawals | delegation else null end) as $delegated
  | {word: "default", applies: ($plan.state == "approved"),
     reasons: (if $plan == null then ["\($task) has no approved plan: no plan-approved is logged"]
               elif $plan.state == "withdrawn" then
                 ["\($task)'s plan approval was withdrawn at \($plan.ts) in Discord message \($plan.message | door_id): approve the plan again"]
               elif ($plan.word // "logged") != "logged" then
                 ["\($task)'s plan approval, Discord message \($plan.message | door_id), is a word the re-check \($events | word_unstood("plan-approved/\($task)/\($plan.message | door_id)")): ask Daniel to approve the plan again"]
               elif ($own | own_bar_own) and $own.app == null then
                 ["the team's own project merges unattended only behind the reviewer App's check, which is not set up"]
               else [(select($own | own_bar_own)
                       | if $plan.legacy then
                           "the team's own project merges unattended only on a plan Daniel approved, and \($task)'s approval at \($plan.ts) is a legacy one, logged with no plan: ask Daniel to approve it"
                         elif $plan.by != "Daniel" and $delegated == null then
                           "the team's own project merges unattended on a plan the coordinator approved only under Daniel's standing merge word, which "
                           + (if $standing == null then "is not given"
                              else "Daniel withdrew at \($standing.ts) in Discord message \($standing.message | door_id)" end)
                           + ": ask Daniel to approve \($task)'s plan, or for the per-head word"
                         else empty end),
                     ($cover | select(. != null and default_off) | default_off_reason),
                     (task_branch($project) | select(. == null)
                       | "\($task) logged no branch for \($project): no opened, worktree-added or branch-renamed event of it"),
                     unattended_review_reasons($head),
                     ($events | default_refusal($url; $head; $project; $withdrawals) | select(. != null)
                       | "team-merge refused the default word at \(.head[:7]) at \(.ts): \(.reasons | join("; ")): ask Daniel for the per-head word")] end),
     facts: (if $plan.state != "approved" then null
             else {by: $plan.by, ts: $plan.ts, legacy: $plan.legacy, plan: $plan.plan, scope: $plan.scope,
                   branch: task_branch($project),
                   restored: (if $cover.event == "merge-default-restored" then $cover else null end),
                   withdrawn: (if $cover != null and ($cover | default_off) then $cover else null end),
                   delegation: $delegated}
               + if $plan.by == "Daniel" then
                   {ask: $plan.ask, message: $plan.message, asked: ($events[:$at] | latest_asked($plan.ask)),
                    unstood: (if ($plan.word // "logged") == "logged" then null
                              else $events | word_unstood("plan-approved/\($task)/\($plan.message | door_id)") end)}
                 else {} end end)} as $default
  | [$per_head, $default] | map(.holds = (.applies and .reasons == []))
  | {words: ., word: (first(.[] | select(.holds) | .word) // null)};

# Whether the task's events hold an answered of ask $id read from Discord message $message.
def answered_from($id; $message):
  any(.[]; .event == "answered" and .id == $id and (.message | door_id | tostring) == $message);

# A list of strings as text, its last two joined by "and" and the rest by commas: "1, 2 and 4".
def and_text: if length < 2 then join("") else (.[:-1] | join(", ")) + " and " + .[-1] end;

# A text on one line, each run of white space one space and none at its ends.
def one_line: gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");

# The numbered parts of a reply's text, as Daniel answers several items of the waiting list in one
# message ("3 yes, 5 no"), an array of {n, text} in the order they come. Each line (a trailing \r
# dropped) loses a leading bullet (- or * and spaces), and is split before each separator (a
# comma, semicolon or &, or the word and, with any spaces) that a number follows: an optional #,
# 1 to 3 digits, then a space, one of . ) : - , ; & or the line's end. A piece is a part when it is
# an optional #, a number from 1 to 999, optional spaces, an optional marker (. ) : or -), then
# spaces and its text, or the piece's end; a piece that is not one stays with the piece before it.
# A part with no text takes the text of the next part on its line that has some, so "3 and 5 yes"
# answers both, and keeps an empty text when none has. "1-2 yes" and "2026 was busy" name nothing.
def numbered_parts:
  def trimmed: sub("^\\s+"; "") | sub("\\s+$"; "");
  def part: trimmed | capture("^#?(?<n>[0-9]{1,3})\\s*[.):-]?(?:\\s+(?<text>.*)|$)")
    | {n: (.n | tonumber), text: (.text // "" | trimmed)} | select(.n >= 1 and .n <= 999);
  "\\s*(?:[,;&]|\\band\\b)\\s*(?=#?[0-9]{1,3}(?:[ .):,;&-]|$))" as $separator
  | [split("\n")[] | rtrimstr("\r") | sub("^\\s*[-*]\\s+"; "") | . as $line
    | [$line | splits($separator; "gi")] as $pieces
    | [$line | match($separator; "gi") | .string] as $separators
    | reduce range(1; $pieces | length) as $i ([$pieces[0]];
        if [$pieces[$i] | part] != [] then . + [$pieces[$i]] else .[-1] += $separators[$i - 1] + $pieces[$i] end)
    | [.[] | part] as $parts
    | range($parts | length) as $i
    | $parts[$i] | if .text == "" then .text = (first($parts[$i + 1:][] | .text | select(. != "")) // "") else . end];

# The latest answered of ask $id as {at: <its index>, item, task, whole, text}, or null with none:
# whole its answer, text the same, or, of an answer by the waiting list's number (item), its own
# part of it (numbered_parts).
# Over the events.
def latest_answer($id):
  [to_entries[] | select(.value.event == "answered" and .value.id == $id)] | last
  | if . == null then null
    else .key as $at | .value | .item as $item | (.answer // "" | tostring) as $whole
      | {at: $at, item: $item, task: .task, whole: $whole,
         text: (if $item == null then $whole
                else ([$whole | numbered_parts[] | select(.n == $item)] | first | .text // "") end)}
    end;

# The number of Daniel's answer to the ask <id>, whose choices are numbered 1 to $most (9 at the
# most), as the design-pause skill's step 1 reads it:
# "" while the ask is unanswered, "?" when the latest answered holds no one number from 1 to $most.
# Its text (latest_answer) is read from each of its lines after a bullet, bold marks, a list marker
# (1. or 2)) and this task's id (T14); another item's number or an answer in words is none, so two
# lines naming two numbers is "?".
# Over the events.
def numbered_answer($id; $most):
  def number:
    sub("^\\s*[-*]\\s+"; "") | gsub("\\*"; "") | sub("^\\s+"; "")
    | "(?<n>[1-\($most)])(?:[.):,]|\\s|$)" as $choice
    | (capture("^#?[0-9]+[.)]\\s+" + $choice) // capture("^(?:T[1-9][0-9]*\\s+)?" + $choice)).n?;
  latest_answer($id)
  | if . == null then ""
    else [.text | split("\n")[] | rtrimstr("\r") | number] | unique
      | if length == 1 then .[0] else "?" end
    end;

# Daniel's answer to an ask of the comparison with their pick, whose $most differences are named d1
# to d<$most>, as {n, at, fix, words}: n "" while it is unanswered, "1" keep it as built, "2" fix
# them all, "3" fix those in fix alone, "?" when it is none of these; fix, the numbers of the
# differences to fix; at, the answered's index; words, the answer on one line.
# A word misread here would merge against Daniel's, so beside the number (numbered_answer) the rest
# of the answer must bear it out: a 1 stands alone or with "Keep it as built"; a 2 names no
# difference; a 3 names one or more of the list, each a word of its own, and beside them and the
# choice's own "the rest stay as built" holds only and, fix, only, some, just and please, since any
# other word may turn a name round ("d2 can stay", "d1 to d3"). An answer by the waiting list's
# number is unread, too, when a line of it is no part of that list, or a part of it could go with
# this one: a second one with the same number, one with no text or one that starts with a
# difference's name.
# Over the events.
def pick_answer($id; $most):
  def read($n):
    if $n == "1" then
      if test("^[ .):,;!-]*(?:keep it as built)?[ .!]*$"; "i") then [] else null end
    elif $n == "2" then
      if test("\\bd ?[0-9]"; "i") then null else [range(1; $most + 1)] end
    else
      sub("[ ,;.]*(?:\\band )?the rest stays? as built[ .!]*$"; ""; "i")
      | "(?<![a-z0-9])d(?<k>[0-9]+)(?![a-z0-9])" as $name
      | [match($name; "gi").captures[0].string | tonumber] as $named
      | if $named == [] or any($named[]; . < 1 or . > $most)
          or (gsub($name; " "; "gi") | test("^(?:[ ,;:&+()]|[.](?= |$)|\\b(?:and|fix|only|some|just|please)\\b)*$"; "i") | not)
        then null else $named | unique end
    end;
  numbered_answer($id; 3) as $n
  | latest_answer($id)
  | if . == null then {n: "", at: null, fix: [], words: ""}
    else . as $answer
      | ($answer.item == null
          or ([$answer.whole | split("\n")[] | select(test("\\S")) | numbered_parts] as $lines
              | [$lines[][]] as $parts
              | all($lines[]; . != [])
                and ([$parts[] | select(.n == $answer.item)] | length) == 1
                and all($parts[] | select(.n != $answer.item) | .text; . != "" and (test("^\\W*d ?[0-9]"; "i") | not)))) as $whole
      | (.text | gsub("\\*"; "") | one_line | sub("^- "; "")
          | capture("^(?:\($answer.task) )?(?<n>[1-3])(?<rest>(?:[^0-9a-z].*)?)$"; "i") // null) as $said
      | (if $n == "?" or ($whole | not) or $said == null or $said.n != $n then null
         else $said.rest | read($n) end) as $fix
      | {n: (if $fix == null then "?" else $n end), at, fix: ($fix // []), words: (.text | one_line)}
    end;

# Whether an ask's id is one of a comparison with Daniel's pick: pick-<c8>, or pick-<c8>-2 and on.
def is_pick_ask: type == "string" and test("^pick-[0-9a-f]{8}(-[0-9]+)?$");

# The id of the latest ask of the comparison $c8 (the first 8 characters of compare.json's sha256):
# pick-<c8>, or pick-<c8>-2 and on, asked after an answer that could not be read; "" with none.
# Over the events.
def pick_ask($c8):
  [.[] | select(.event == "asked") | .id | strings | select(test("^pick-\($c8)(?:-[0-9]+)?$"))] | last // "";

# The differences Daniel accepted, each {option, view, words}, from $lists, the lists asked about,
# {<c8>: [{option, view, words, reason}]} (pick/asked-<c8>.json): of each the answer of its latest
# ask counts, and a later answer settles again what it lists.
# Over the events.
def pick_accepted($lists):
  . as $events
  | [$lists | to_entries[] | (.value | map({option, view, words})) as $list | .key as $c8
     | ($events | pick_ask($c8)) as $id | select($id != "")
     | ($events | pick_answer($id; $list | length)) | select(.n | IN("1", "2", "3"))
     | . as $answer | {at, fix: [$list[$answer.fix[] - 1]], list: $list}]
  | reduce sort_by(.at)[] as $answer ([]; . - $answer.list + ($answer.list - $answer.fix));

# The differences of $list, the list asked about, that Daniel's answer $answer (pick_answer) to the
# ask $id has fixed, with their words, as a round names them; "" when it asks for no fix.
def pick_fix($answer; $list; $id):
  if $answer.n | IN("2", "3") | not then ""
  else
    ([$answer.fix[] as $d | $list[$d - 1] | "d\($d) (\(.option) \(.view): \(.words | one_line))"] | and_text)
      + ", the differences from Daniel\u0027s pick they want fixed (their answer to \($id): \($answer.words))"
  end;

# The latest ask whose answer still asks for fixes at the head $head of $project, as {id, fix}, fix
# as pick_fix writes it; null with none. An ask counts when $lists has its comparison's list, no
# later ask of that comparison follows it, it was made at $head, and its answer has a difference
# fixed that no other answer accepts. The head it was made at is $compare.head for one of $compare,
# the comparison on disk (<c8> $c8), else that of the project's latest review before it.
# Over the events.
def pick_held($lists; $project; $head; $compare; $c8):
  . as $events
  | pick_accepted($lists) as $accepted
  | project_reviews($project) as $reviews
  | [range(length) as $i | $events[$i] | select(.event == "asked" and (.id | is_pick_ask)) | .id as $id
     | $id[5:13] as $of | $lists[$of] as $list
     | select($list != null and ($events | pick_ask($of)) == $id)
     | (if $of == $c8 then $compare.head else $events[[$reviews[] | select(. < $i)] | last // empty].head end) as $at
     | select(same_head($at; $head))
     | ($events | pick_answer($id; $list | length)) as $answer
     | select($answer.n | IN("2", "3"))
     | select(any($answer.fix[]; $list[. - 1] | {option, view, words} | IN($accepted[]) | not))
     | {id: $id, fix: pick_fix($answer; $list; $id)}]
  | last;

# A task's state from its events and the session list, its worktrees as paths on this machine,
# whose home directory is $home (local_worktree); team-state adds the pr part.
def task_state($sessions; $home):
  map(local_worktree($home))
  | (map(select(.event == "opened")) | first) as $opened
  | workers($sessions) as $workers
  | lifecycle as $state
  | {schema: "team-state/1", task: .[0].task, title: $opened.title, project: $opened.project,
     path: $opened.path, phase: ($state | lifecycle_phase), worktrees: worktree_list,
     thread: (map(select(.event == "conversation") | .conversation | door_id) | last),
     workers: $workers, last_event: last, pending_asks: ($state | lifecycle_pending_asks),
     waiting: ($state | lifecycle_waiting), parks: ($state | lifecycle_parks), stowing: ($state | lifecycle_stowing), walk: qc_walk,
     interview: qc_interview, rehome_failures: rehome_failures, checks_wait: checks_wait, pr: null,
     progress: progress($workers; $home)};

# A task's state (team-state's JSON) as one line of text, each live worker's context in thousands
# and the brief it is on, then the tickets done, with the graph fresh or stale when there is one,
# the latest review, the PR, the state of the checks wait of its latest pass while one stands
# ("checks <state>", checks_wait's), the PR's place in the merge queue while it stands in it
# ("in the merge queue since <ts>, team-merge is waiting", or ", no team-merge waits on it: run
# team-merge T<n>", the pr's queued), the words on the PR, the walk, a stow under way, and last
# the standing parks; a phase that only says the path again, as the snapshot's topic, is said once:
# T14 agent-team feature building | T14-builder idle 302k on build-04 | tickets 3/7, graph stale |
#   review 4 findings, sent back 5, 6 | PR #5 a1b2c3d 16 behind dev checks 2/2 agent-review missing
def state_line:
  .task as $task
  | ([.task, .project, .path] + if .phase == .path then [] else [.phase] end | map(select(. != null)) | join(" "))
  + " | "
  + ([.workers[] | select(.live)
      | "\(.name // "\($task)-\(.role)") \(.status)" + (if .state == null or .state == "working" then "" else " \(.state)" end)
        + (if (.context | type) == "number" then " \(.context / 1000 | round)k" else "" end)
        + if (.brief | type) == "string" then " on \(.brief | ltrimstr("brief-"))" else "" end]
     | if . == [] then "no live worker" else join(", ") end)
  + (.progress.tickets // {} | (.done // [] | length) as $done
     | if (.total | type) == "number" and .total > 0 then " | tickets \($done)/\(.total)"
       elif $done > 0 then " | tickets \($done) done"
       else "" end
     + if .graph == null then "" elif .graph.fresh then ", graph fresh" else ", graph stale" end)
  + (.progress.reviews // {} | if (.count // 0) == 0 then ""
     else " | review \(.count) \(.verdict)"
       + (if (.sent_back | type) == "array" and .sent_back != [] then ", sent back \(.sent_back | map(tostring) | join(", "))" else "" end)
     end)
  + (if .pr == null then "" else
     .pr | if .number == null then " | PR \(.url) unreadable"
       else " | PR #\(.number)" end
       + if .number == null then ""
         elif .error then " GitHub unavailable"
         else
           (if .state == "open" then "" else " \(.state)" end)
           + " \(.head[:7])"
           + (if .caught_up then " (caught up cleanly with \(.base))" elif .head_moved then " (head moved)" else "" end)
           + (if (.behind_by | type) == "number" and .behind_by > 0 then " \(.behind_by) behind \(.base)" else "" end)
           + " checks \(.checks.passed | length)/\(.checks | map(length) | add)"
           + if .review_check == null then " agent-review \(.agent_review)"
             elif .review_check == "foreign" then " agent-review foreign (\(.review_check_by), not the reviewer App's check)"
             else " agent-review \(.review_check) (the reviewer App's check)" end
         end
     end)
  + (if .checks_wait == null then "" else " | checks \(.checks_wait.state)" end)
  + (if .pr.queued? == null then ""
     else " | in the merge queue since \(.pr.queued.since), " + if .pr.queued.waited_on then "team-merge is waiting"
       else "no team-merge waits on it: run team-merge \($task)" end end)
  + (if (.rehome_failures // []) == [] then ""
     else " | not re-homed: " + (.rehome_failures
       | map("\(.project)\(if .ticket then "--\(.ticket)" else "" end) on \(.machine): \(.reason)") | join("; ")) end)
  + (if .phase != "awaiting-merge" then ""
     else first((.pr.merge_authority // {} | .words // [])[] | select(.word == "default" and .applies)
       | if .holds then " | default word covers it"
         elif .facts.withdrawn != null then " | default word withdrawn"
         else " | default word does not cover it: \(.reasons[0])"
           + (.reasons | length | if . > 1 then " (and \(. - 1) more)" else "" end) end) // "" end)
  + (if .walk == null then "" else " | walk on since \(.walk.since)\(if .walk.thread then " in its \(.walk.thread) thread" else "" end)" end)
  + (if .stowing == null then "" else " | stowing since \(.stowing.since)" end)
  + (.parks // [] | if . == [] then ""
     else " | parks: " + (map("\(.id) \(.cause) since \(.since): \(.reason)" + if .passed then " (passed by a launch)" else "" end) | join("; ")) end);

# The latest launch of each ticket (a builder in its ticket worktree), over a task's events, each
# with i its index among them.
def ticket_launches:
  [to_entries[] | select(.value.event == "launch" and (.value.ticket | type) == "string") | .value + {i: .key}]
  | group_by(.ticket) | map(last);

# The task's running ticket launches, over its events: of ticket_launches, those no later event ends
# (ends_launch: a done of its session or its ticket's ticket-done), live or not, in launch order.
# The fold's running holds the same launches until a stowed and the next launch, which drops the
# ones the stow stopped; these are kept, whole, since parked, ticket-gone and the relaunch judge a
# stopped ticket by the stowed after its index, and the relaunch reads its project and machine.
def running_ticket_launches:
  . as $events
  | ticket_launches
  | map(. as $l | select(any($events[$l.i + 1:][]; ends_launch($l)) | not))
  | sort_by(.i);

# Whether a task is parked, waiting on something other than a worker, by the fold: awaiting merge,
# a park standing (held, blocked, waiting or paused), or an ask nothing settled (settles); an ask a
# launch passed (past_ask), and its wait, park nothing, so the sweep watches that launch's worker.
# A ticket's park (park_ticket's) parks the task only while every running ticket launch's ticket
# has one standing, or a stowed after that launch (a builder the stow stopped without its answer),
# so the sweep still watches the tickets that build beside it. An ask that names tickets (and its
# wait) parks the task only while none of its work is unfinished (unfinished_roles), so the sweep
# watches the work the ask does not hold, and is quiet once only its tickets are left.
def parked:
  . as $events
  | lifecycle as $state
  | ([$state.parks[] | select(.passed | not) | .ticket | strings] | unique) as $tickets
  | ($state | lifecycle_phase) == "awaiting-merge"
    or any($state.parks[]; (.passed | not) and .ticket == null and .tickets == null)
    or any($state.asks[]; (.passed | not) and .tickets == null)
    or (any($state.asks[]; (.passed | not) and .tickets != null) and ($events | unfinished_roles) == [])
    or ($tickets != [] and all($events | running_ticket_launches[];
          IN(.ticket; $tickets[]) or (.i as $i | any($events[$i + 1:][]; .event == "stowed"))));

# One of team-sweep's findings: {task, kind, session, name, next, text}, text being its one line.
def finding($task; $kind; $session; $name; $detail; $next):
  {task: $task, kind: $kind, session: $session, name: $name, next: $next,
   text: "\($task) \($kind): \($detail); next: \($next)"};

# team-sweep's walk-stale finding, over a task's events, or nothing: a walk on that no longer
# counts.
def walk_stale_finding:
  .[0].task as $task | walk_last_note as $last | qc_walk as $walk
  | select($last != null and (walk_holds(now) | not))
  | finding($task; "walk-stale"; null; null;
      "its walk has had no message from Daniel since \($last), over \(walk_hold_seconds / 3600) hours, so it no longer keeps its stack up or stows last";
      "ask Daniel whether it goes on: if not, team-ui \($task) --walk stop; if so, team-ui \($task) --walk stop, then team-ui \($task) --walk start\(if $walk.thread then " --in \($walk.thread)" else "" end)\(if $walk.reseeded then " --reseeded <a new message of Daniel's>" else "" end)");

# Whether a task's merge-base round is in flight, over its events and the session list: its latest
# builder launch or resumed that names a merge-base brief has no later review, caught-up or merged,
# and a worker on it is live with no done since: the builder then in the task's own worktree (its
# latest launch naming no ticket), or a launch since naming no ticket, such as the rereview's; a
# later phase's ticket builder is never on the round. A round whose workers are gone is over, so
# the task is not left unwatched.
def merge_base_round($sessions):
  . as $events
  | ([range(length) | select($events[.]
      | (.event == "resumed" or (.event == "launch" and .role == "builder")) and ((.brief // "") | contains("merge-base")))]
     | last) as $i
  | if $i == null then false
    else $events[$i + 1:] as $rest
    | if any($rest[]; .event | IN("review", "caught-up", "merged")) then false
      else any(([$events[:$i + 1][] | select(.event == "launch" and .role == "builder" and (.ticket | type) != "string")] | last
              | select(. != null)),
            ($rest[] | select(.event == "launch" and (.ticket | type) != "string"));
          . as $l | (any($rest[]; .event == "done" and .session == $l.session) | not)
            and live_session($l.session; $sessions) != null)
      end
    end;

# Whether the default word, the approved plan, holds on the ledger for the task's PR $pr (one of
# task_prs) at the latest head the task logged for it (pr_heads, since no pr event logs a fix), as
# merge_authority says it over the task's events (the input), $withdrawals (default_events') and
# $own (own_projects' {projects, listed, app}, read through own_in), the PR's project its latest pr
# event's, else the task's opened one's.
def default_holds($pr; $withdrawals; $own):
  pr_project($pr.url) as $project
  | $project != null
    and (merge_authority($pr.url | rtrimstr("/"); pr_heads($pr.url) | last | .head // $pr.head; $project;
          own_in($own; $project); $withdrawals)
         | any(.words[]; .word == "default" and .holds));

# merge-due's next step for its PRs $due, over the task's events, those of them in $behind dropped
# by the merge queue for a runner backlog: team-merge, given merge_args, for each other one, then
# the runners' step (runner_step) for each dropped one.
def merge_due_step($due; $behind):
  [($due - $behind)[] as $url | "run team-merge \(merge_args($url))"]
  + [$behind[] as $url | merge_args($url) as $merge
      | $url | capture("^https://github\\.com/(?<repo>[^/]+/[^/]+)/pull/") // {repo: "<owner>/<name>"}
      | runner_step(.repo; $merge)]
  | join("; ");

# team-sweep's merge-due finding, over a task's events and the session list, or nothing: the task
# awaits merge, nothing else parks it (no ask nothing settled, pause or wait; an ask that names
# tickets too, since it may concern a ticket the PR holds), the checks of its latest pass have
# passed (checks_wait's state is passed: team-next T<n> --ci logged a ci passed of the head it waits
# on), no merge-base round is in flight, and a PR not merged has the default word holding on the
# ledger (default_holds, merge_authority's word: the plan approved, the team's own project's by
# Daniel with the reviewer App on and never with it off, not withdrawn for the task, its project or
# all, the task's branch logged, and no review-side reason, as team-state and team-merge read them:
# the sweep reads no GitHub, so a guarded path a reviewer did not name, a plan changed since its
# approval, Daniel's message not reading back or the App's check is team-merge's to find, and of two
# open PRs the later review stands for both); only such PRs are named, and none that stands in the
# merge queue (queued_prs), which team-merge is landing or queue-wait names, and none the queue
# dropped for a failure of its own (trial_failed_prs), which trial-failed names, or for a check the
# base's rules require and no workflow made on the trial commit (trial_rules_prs), which trial-rules
# names; nor any PR of a task whose merge lock is held ($landing, the tasks a team-merge is landing
# a PR of now). A named PR the queue dropped for a runner backlog (queue_state's runners_due) is
# said as dropped, with merge_due_step's next step. $withdrawals is default_events' and $own
# own_projects' {projects, listed, app} (own_in), or null when the registry cannot be read, which
# raises none.
def merge_due_finding($withdrawals; $sessions; $own; $landing):
  .[0].task as $task
  | . as $events
  | lifecycle as $state
  | if $own != null and ($state | lifecycle_phase) == "awaiting-merge" and $state.asks == [] and $state.parks == []
      and ($events | checks_wait | .state) == "passed" and ($task | IN($landing[]) | not) then
      select($events | merge_base_round($sessions) | not)
      | task_prs as $prs
      | [$events | (queued_prs, trial_failed_prs, trial_rules_prs)[] | .url] as $queued
      | [$prs[] | select(pr_merged($events; $prs) | not) | select(.url | IN($queued[]) | not) | . as $pr
         | select($events | default_holds($pr; $withdrawals; $own)) | .url] as $due
      | select($due != [])
      | [$due[] as $url | $events | queue_state($url) | select(.runners_due? == true) | {url: $url, since}] as $behind
      | finding($task; "merge-due"; null; null;
          "awaiting the merge of \($due | join(", ")) on the default word, the approved plan, with no ask open"
            + ($behind | map("; the merge queue dropped \(.url) at \(.since)") | add // "");
          "\(merge_due_step($due; [$behind[].url])); on a refusal, the PR joins the waiting list")
    else empty end;

# The queued events among $lines, lines of the ledger as one text, one {task, url, since} each:
# team-sweep takes the lines before it reads the merge locks, for queue_wait_findings.
def queued_logged($lines):
  repo_ends as $ends
  | $lines | split("\n")[] | fromjson? | objects | select(.event == "queued") | canonical_event($ends)
  | {task, url: (.url | strings | rtrimstr("/")), since: .ts};

# team-sweep's queue-wait findings, over a task's events, one for each of its PRs that stands in
# the merge queue (queued_prs) while no process holds the task's merge lock ($landing, the tasks
# whose lock was held): the queue lands or drops it with no team-merge to log either. $queued is
# the queued events logged before the locks were read (queued_logged), and the events are read
# after them: a queued in both stood while its task's lock was read, so a free lock had no
# team-merge waiting on it, since one holds it from before it logs a queued for as long as it
# waits on the PR. A run again on a queued PR takes it just after its start, or, finding it held
# then, only after its reads of GitHub, so until then a free lock can be read beside it. A queued
# logged while the locks were read is not judged.
def queue_wait_findings($landing; $queued):
  .[0].task as $task
  | select($task | IN($landing[]) | not)
  | queued_prs[] as $pr
  | select({task: $task, url: ($pr.url | rtrimstr("/")), since: $pr.since} | IN($queued[]))
  | merge_args($pr.url) as $merge
  | finding($task; "queue-wait"; null; null;
      "PR \($pr.url) is in the merge queue since \($pr.since) with no team-merge waiting on it";
      "run team-merge \($merge) with Bash run_in_background, which goes on waiting and logs how it ends");

# The task's PRs that stand in the merge queue (queued_prs) whose latest trial-unmarked since the
# latest queued of the PR, logged by team-land, says the trial commit passed every other check, with
# no trial-marked of the PR after it: each the PR with head, trial, reason and since, the
# trial-unmarked's.
def unmarked_trial_prs:
  . as $events
  | queued_prs[] as $pr
  | ($pr.url | rtrimstr("/")) as $u
  | ([range(length) | select($events[.] | .event == "queued" and (.url | strings | rtrimstr("/")) == $u)] | last) as $q
  | [$events[$q + 1:][] | select((.event | IN("trial-unmarked", "trial-marked")) and (.url | strings | rtrimstr("/")) == $u)]
  | last
  | select(.event? == "trial-unmarked" and .checks == "passed")
  | $pr + {head, trial, reason, since};

# team-sweep's trial-unmarked findings, over a task's events, one for each of its PRs whose merge
# queue trial commit passed every other check but has no agent-review, as team-land logged it
# (unmarked_trial_prs), whatever parks the task and whether or not a team-merge waits on it: the
# queue holds the PR, and every PR behind it, until agent-review is posted there or the check times
# out. The next step names the reason, team-merge's --holds that says it again, and team-land's log
# of each look, ~/.local/state/agent-team/merge/land/<owner>/<name>/<n>.log.
def trial_unmarked_findings:
  .[0].task as $task
  | unmarked_trial_prs
  | (.url | capture("^https://github\\.com/(?<repo>[^/]+/[^/]+)/pull/(?<n>[0-9]+)") // {repo: "<owner>/<name>", n: "<n>"}) as $at
  | finding($task; "trial-unmarked"; null; null;
      "PR \(.url) has passed every other check on its merge queue trial commit \(.trial[:7]), but has had no agent-review there since \(.since): \(.reason)";
      "fix what that reason names (team-merge \($task) --pr \(.url) --holds \(.head) says it again, and team-land logs each look in ~/.local/state/agent-team/merge/land/\($at.repo)/\($at.n).log), after which team-land posts agent-review at its next look; tell Daniel if it is not yours to fix");

# team-sweep's trial-failed findings, over a task's events and the session list, one for each of
# its PRs the merge queue dropped for a failure of its own on the trial merge (trial_failed_prs),
# while the task awaits merge with no ask open and nothing parking it, and no merge-base round is
# in flight: the round is the builder's, and team-merge would enqueue the same failing head again.
def trial_failed_findings($sessions):
  .[0].task as $task
  | . as $events
  | lifecycle as $state
  | select(($state | lifecycle_phase) == "awaiting-merge" and $state.asks == [] and $state.parks == [])
  | select($events | merge_base_round($sessions) | not)
  | trial_failed_prs[]
  | finding($task; "trial-failed"; null; null;
      "PR \(.url) failed \(.failed | name_list) on the merge queue's trial merge, which dropped it at \(.since)";
      "run team-next \($task) --ci, which names the builder-merge-base step and who takes it, then a rereview; never team-merge \($task) on the same head");

# team-sweep's trial-rules findings, over a task's events, one for each of its PRs the merge queue
# dropped for a check the base's rules require and no workflow made on the trial commit
# (trial_rules_prs), while the task awaits merge with no ask open and nothing parking it, and no
# process holds its merge lock ($landing, the tasks whose lock is held): the fix is the base's
# rules, which is Daniel's to hear of, the project's required_checks for a check they alone
# require, or a workflow, and a team-merge on the same head would meet the same wall until then;
# its text says what requires each check (rules_reason) and its next step names team-doctor and
# Daniel only for the rules; it ends with the queued of the next team-merge.
def trial_rules_findings($landing):
  .[0].task as $task
  | lifecycle as $state
  | select(($state | lifecycle_phase) == "awaiting-merge" and $state.asks == [] and $state.parks == [])
  | select($task | IN($landing[]) | not)
  | trial_rules_prs[] as $pr
  | [$pr.failed | rules_failures[].source] as $sources
  | finding($task; "trial-rules"; null; null; $pr.failed | rules_reason($pr.base; "the trial commit of \($pr.url)");
      (if IN($sources[]; "rules") then "run team-doctor and tell Daniel; " else "" end)
      + "run team-merge \(merge_args($pr.url)) once "
      + ([if IN($sources[]; "rules") then "the rules" else empty end,
          if IN($sources[]; "required_checks") then "the project's required_checks" else empty end, "the workflow"]
         | if length < 3 then join(" or ") else "\(.[:-1] | join(", ")) or \(.[-1])" end)
      + " are fixed");

# team-sweep's stowing finding, over a task's events, or nothing: its stowing (a stow under way)
# has stood 30 minutes with no stowed or stow-failed, whatever parks the task, since the worker
# that answered its STOW parked it.
def stowing_finding:
  .[0].task as $task
  | lifecycle.stow
  | select(. != null and .state == "stowing" and now - (.since | fromdate) >= 1800)
  | finding($task; "stowing"; null; null; "stowing since \(.since) (\(.cause)), with no stowed";
      "run team-stow \($task), which finishes the stow or logs stow-failed");

# A duration in seconds as <h>h<mm>m, or <m>m under an hour.
def duration:
  (. / 60 | floor) as $m
  | if $m < 60 then "\($m)m" else "\($m / 60 | floor)h\($m % 60 | tostring | if length < 2 then "0" + . else . end)m" end;

# How long, in seconds, a pass's checks may go with no wait of them ending before team-sweep calls
# it ci-due: 100 minutes, team-ci-wait's 90-minute deadline, then its 2-minute settle, then room.
def ci_due_seconds: 6000;

# team-sweep's ci-due finding, over a task's events, or nothing: the task awaits merge with no ask
# nothing settled and no standing park (an ask that names tickets and its wait aside), and its
# checks_wait is waiting or pending since ci_due_seconds or more, so no team-next T<n> --ci has
# ended on the checks of the head its pass waits on, or rerun one of them (whose wait then starts
# again), for that long; with session null. It reads no GitHub and no process: a wait still running
# is the coordinator's to see in its background commands.
def ci_due_finding:
  .[0].task as $task
  | lifecycle as $state
  | select(($state | lifecycle_phase) == "awaiting-merge" and all($state.asks[], $state.parks[]; .tickets != null))
  | checks_wait
  | select(. != null and (.state | IN("waiting", "pending")))
  | (now - (.since | fromdate)) as $age
  | select($age >= ci_due_seconds)
  | finding($task; "ci-due"; null; null; "the checks of \(.url) at \(.head[:8]) have had no wait end for \($age | duration)";
      "arm team-next \($task) --ci with Bash run_in_background unless it is running");

# How long after the closed of the task a park waits on team-sweep calls the park park-over: 15
# minutes, room for the coordinator's own relay to the parks the close frees.
def park_over_seconds: 900;

# team-sweep's park-over findings, over a task's events with every task's events by id ($tasks,
# by_task's), or nothing: one for each standing waiting or blocked whose on names another task
# (T<m>) that has a closed logged after the park, park_over_seconds or more ago, while no held and
# no ask nothing settled (none a launch went past) stands, with session null. Its next step names
# the park's id, which a resumed ends it by.
def park_over_findings($tasks):
  .[0].task as $task
  | lifecycle as $state
  | select(any($state.parks[]; .kind == "held") or any($state.asks[]; .passed | not) | not)
  | $state.parks[]
  | select(IN(.kind; "waiting", "blocked") and (.on | type) == "string" and (.on | test("^T[1-9][0-9]*$")) and .on != $task)
  | . as $park
  | ($tasks[$park.on] // null) as $other
  | select($other != null and ($other | task_status) == "closed")
  | ([$other[] | select(.event == "closed" and (.ts | tostring) > ($park.ts | tostring))] | last) as $closed
  | select($closed != null)
  | (now - ($closed.ts | fromdate)) as $ago
  | select($ago >= park_over_seconds)
  | finding($task; "park-over"; null; null;
      "waits on \($park.on), closed at \($closed.ts) (\($ago | duration) ago): \($park.reason // "no reason logged")";
      "do what it says (tell its holder, or launch its builder), then team-log \($task) resumed id=\($park.id)");

# The stall limits, bin/lib/stall-limits.json imported as data, in seconds: how long a busy
# session's transcripts may go unwritten before team-sweep calls it stalled. default, 50 minutes, so
# with the sweep watch's three-minute stand the coordinator is woken within the hour (a full
# Playwright run or tests/run, up to about 33 minutes seen, passes); gate, 180 minutes, while a
# running call runs the gate, whose runs went up to about 115; ci_wait, 110 minutes, while a running
# call runs team-ci-wait, whose deadline of 90 minutes of sleeps (GitHub's rate limit slept out
# within it) ends it by about 100, each look's reads taking a few seconds on top of its interval;
# ci_run, 205 minutes, while a running call runs team-ci-run, which ends in that wait after at most
# two graces (2 minutes each, up to 5 at a look interval of 300 s) and 90 minutes of sleeps through
# GitHub's rate limit, so by about 200; interview, none (null), while a running call waits on Daniel
# with team-thread wait. teamd session activity names each call's limit from its whole command.
# team-sweep reads teamd session activity's floor from default too, since no session quieter than it
# is stalled.
def stall_limits: $stalls::stalls[0];

# A running call's stall limit: the one teamd session activity names for it (its limit), else
# default.
def call_limit:
  (.limit // "default") as $name
  | if stall_limits | has($name) then stall_limits[$name] else stall_limits.default end;

# A session's stall limit from its running calls (teamd session activity's running, or null when not
# read): the largest of theirs, none when any has none, the default when none runs.
def stall_limit:
  if . == null or . == [] then stall_limits.default
  else map(call_limit) | if any(. == null) then null else max end end;

# What a quiet session waits on, from its running calls, to follow "has written nothing for
# <time>": the newest foreground call when there is one (it holds the turn, and is the innermost
# when an Agent call waits on its subagent's), else the oldest, then how many more run; or that
# none runs.
def waiting_on:
  if . == null then ""
  elif . == [] then " with no tool call running"
  else ((map(select(.background | not)) | last) // first) as $call
    | ([if $call.command != null then $call.tool + (if $call.subagent then " in a subagent" else "" end)
        elif $call.subagent then "in a subagent" else empty end,
        if $call.background then "in the background" else empty end,
        "running \($call.seconds | duration)"] | join(", ")) as $how
    | ", waiting on \(if $call.command == null then $call.tool else "\"\($call.command)\"" end) (\($how))"
      + (if length > 1 then ", and \(length - 1) more running" else "" end)
  end;

# The no-worker, waiting-input, silent, stalled, ticket-gone and ticket-worktree-left findings of an
# open task that is not parked, the stalled one from teamd session activity's object as team-sweep
# passes it ($activity: {sessions}, its object keyed by full session id, or {error} when it failed,
# where none is stalled). A live session is judged by its latest launch, and one waiting for input
# is not also called silent; stalled is a busy session, not waiting for input, whose transcripts
# have gone unwritten past its limit (stall_limits). A topic session is never silent:
# its talk with Daniel is in Discord, not the ledger, so idle with no event since its launch it is
# at work, waiting on them.
# A session waits for input as waits_for_input says, which the launcher's launch_states reads
# too: a builder that delivered, or that a later builder launch of its worktree superseded, with
# no dialog open does not, and it is idle with an event since its launch.
# A live session is at work while it is busy, waiting for input, or idle with no ledger event
# since its launch (silent); idle with an event since, it has handed the next step back to the
# coordinator, so a task with no session at work is no-worker however many are live. A ticket
# launch (a builder in a ticket worktree, T<n>-builder-NN) is judged by its own events: live, it
# is at work until an event ends it (ends_launch: a done of its session or its ticket's
# ticket-done), and silent while idle with no event since its launch naming its session or its
# ticket. ticket-gone is a running ticket launch (running_ticket_launches) whose session is not
# live, with no stowed after it and no park of its ticket standing (park_ticket's: one naming its
# session, or a launch refusal of its brief), in place of no-worker; ticket-worktree-left an open
# ticket worktree whose ticket has a ticket-done since the worktree's latest worktree-added,
# worktree-moved or rehomed of that ticket and is not built (built_tickets: its worktree is kept
# until it is on the task branch), with no stowed after that ticket-done and no park of its ticket
# standing. A denied is no report (the worker went past the denial), nor is a walk-message
# (Daniel spoke, the worker did not), so these findings read the events without them.
# dialog_findings reads it for a parked task or one due a merge too, over its sessions with a
# dialog open alone.
def task_findings($sessions; $activity):
  .[0].task as $task
  | map(select(.event | IN("denied", "walk-message") | not))
  | with_fold
  | . as $events
  | length as $count
  | ([lifecycle.parks[] | select(.passed | not) | .ticket | strings] | unique) as $parked_tickets
  | ($events | built_tickets($home)) as $built
  | (def stowed_after($i): any($events[$i + 1:][]; .event == "stowed");
     def launch_name: "\($task)-\(.role)" + if (.ticket | type) == "string" then "-\(.ticket)" else "" end;
     [to_entries[] | select(.value.event == "launch") | {i: .key, launch: .value}] as $launches
  | ([$launches | reverse | .[] | . + {live: live_session(.launch.session; $sessions)} | select(.live != null)
      | . + {short: (.live.id // .launch.session), name: (.live.name // (.launch | launch_name))}
      | .launch as $l | $events[.i + 1:] as $since
      | . + if ($l.ticket | type) == "string" then
          {ended: any($since[]; ends_launch($l)), quiet: (any($since[]; .session == $l.session or .ticket == $l.ticket) | not)}
        else {ended: false, quiet: (.i == $count - 1)} end
      | . + {prompted: (.live
          | waits_for_input($since | delivered($l) or superseded($l; $home) or holds_built($l; $built)))}]
     | unique_by(.short) | sort_by(.i)) as $live
  | ($live | map(select(.prompted or .live.status != "idle" or .quiet
      or ((.launch.ticket | type) == "string" and (.ended | not))))) as $at_work
  | [$events | running_ticket_launches[]
     | select(live_session(.session; $sessions) == null and (stowed_after(.i) | not) and (IN(.ticket; $parked_tickets[]) | not))
     | launch_name as $name
     | finding($task; "ticket-gone"; .session; $name;
         "ticket \(.ticket): its builder \($name) \(.session) is gone with the ticket not done";
         "recover it (the recover-worker skill)")] as $gone
  | ($launches | last) as $latest
  | if $at_work == [] and $gone == [] and any(.[]; .event == "opened" or .event == "launch") then
      if $latest == null then
        finding($task; "no-worker"; null; null; "opened with no worker launched";
          "launch one with team-worker, or log what is known with team-log")
      else
        ($latest.launch | launch_name) as $name | $latest.launch.session as $session
        | (if $live == [] then "with no live worker" else "with every live worker idle" end) as $how
        | phase as $phase
        | if $phase == "merged" then
            finding($task; "no-worker"; $session; $name;
              "merged and not closed, \($how) (latest \($name) \($session))"; "close it with team-close \($task)")
          elif $phase == "merged-part" then
            (map(select(.event == "merged" and .phases_left != null)) | last | .phases_left | map(tostring) | join(", ")) as $left
            | finding($task; "no-worker"; $session; $name;
                "a part merged, with phase \($left) still to build, \($how) (latest \($name) \($session))";
                "start the next phase with team-next \($task) --fill")
          elif $live == [] then
            finding($task; "no-worker"; $session; $name;
              "no live session among its \($launches | length) launch\(if ($launches | length) == 1 then "" else "es" end) (latest \($name) \($session))";
              "read claude logs \($session) for how it ended, then launch the next worker with team-worker or log what is known with team-log")
          else
            finding($task; "no-worker"; $session; $name;
              "every live worker is idle with a ledger event since its launch (latest \($name) \($session))";
              "send it its next step or launch the next worker with team-worker, or log why the task waits with team-log")
          end
      end
    else empty end,
    ($live[]
      | if .prompted then
          if .live | dialog_open then
            finding($task; "waiting-input"; .short; .name; "\(.name) \(.short) is waiting for input, with a dialog open";
              "read claude logs \(.short)" + if .launch.role == "ops" then
                ": a production write's prompt is Daniel's to approve or decline on their phone, so tell them in #coordinator that it waits; settle any other dialog with the recover-worker skill's dialog rung"
              else ", then settle it with the recover-worker skill's dialog rung: never answer its dialog or pass it on to Daniel" end)
          else
            finding($task; "waiting-input"; .short; .name; "\(.name) \(.short) is waiting for input";
              "read claude logs \(.short), then answer it in one line or put the question to Daniel with team-log \($task) asked")
          end
        elif .live.status == "idle" and .quiet and .launch.role != "topic" and (IN(.launch.ticket; $parked_tickets[]) | not) then
          finding($task; "silent"; .short; .name;
            "\(.name) \(.short) is idle with no ledger event since its launch at \(.launch.ts)";
            "read claude logs \(.short), then send it one line or log what is known with team-log")
        elif .live.status != "idle"
          and ($activity.sessions[.live.sessionId // ""] // null
            | . != null and ((.running | stall_limit) as $limit | $limit != null and .quiet > $limit)) then
          $activity.sessions[.live.sessionId] as $quiet
          | finding($task; "stalled"; .short; .name;
            "\(.name) \(.short) has written nothing for \($quiet.quiet | duration)\($quiet.running | waiting_on)";
            "read claude logs \(.short), then follow the recover-worker skill's stalled rung")
        else empty end),
    $gone[],
    (open_worktrees($events[]; $home) | select(.ticket != null) | .ticket as $n | .worktree as $path
      | ([$events | to_entries[] | select((.value.event | IN("worktree-added", "worktree-moved", "rehomed")) and .value.ticket == $n) | .key]
         | last) as $from
      | ([$events | to_entries[] | select(.key > $from and .value.event == "ticket-done" and .value.ticket == $n) | .key] | first) as $done
      | select($done != null and (stowed_after($done) | not) and (IN($n; $parked_tickets[], $built[]) | not))
      | finding($task; "ticket-worktree-left"; null; null;
          "ticket \($n) is done, but its worktree \($path) is still open";
          "team-close \($task) --ticket \($n)")));

# The waiting-input findings of a task's live sessions with a dialog open, for a task whose
# merge-due or park stands in for task_findings: nothing a task waits on answers a dialog.
def dialog_findings($sessions):
  task_findings($sessions | map(select(dialog_open)); {sessions: {}}) | select(.kind == "waiting-input");

# The following defs read the whole ledger.

# A raw line's object as the event every reader takes: its url canonical (canonical_event), then in
# version 2's names (wire_upcast, bin/lib/upcast.jq), which a line of version 2 or later already
# has.
def read_event($ends): canonical_event($ends) | if (.v | type) == "number" and .v >= 2 then . else wire_upcast end;

# The strings a stream gives, as an object of each to true.
def set_of(strings): reduce strings as $string ({}; .[$string] = true);

# The ledger read as raw lines (jq -nR): each line that is a JSON object naming its task by a
# string, as written.
def task_lines: [inputs | fromjson? | objects | select((.task | type) == "string")];

# The events (read_event) of those of task_lines' lines (the input) whose task is a T<n>, each task
# matched once and not once a line.
def read_task_lines($ends):
  (set_of(.[].task) | with_entries(select(.key | test("^T[1-9][0-9]*$")))) as $tasks
  | [.[] | select($tasks[.task]) | read_event($ends)];

# Every ledger event of a task T<n>, read as raw lines (jq -nR), as one array in ledger order
# (read_event); lines that are not JSON objects with such a task, the team_task's among them, are
# skipped.
def ledger_events: repo_ends as $ends | task_lines | read_task_lines($ends);

# ledger_events of the tasks named in the array $tasks alone, chosen before an event is read.
def ledger_events($tasks):
  repo_ends as $ends | set_of($tasks[]) as $named
  | task_lines | map(select($named[.task])) | read_task_lines($ends);

# ledger_events without the closed tasks, those with an event whose effect in the lifecycle table
# closes, but for a closed task that logged one of default_kinds, since a withdrawal of the default
# word outlives its task.
def open_ledger_events:
  repo_ends as $ends
  | (lifecycle_table.kinds | map_values(select(.effect == "close") | true)) as $closes
  | set_of(default_kinds[]) as $defaults
  | task_lines
  | set_of(.[] | select($closes[.event | strings]) | .task) as $closed
  | set_of(.[] | select($defaults[.event | strings]) | .task) as $worded
  | map(select(($closed[.task] | not) or $worded[.task]))
  | read_task_lines($ends);

# Ledger events as an object of each task's events, keyed by task id.
def by_task: group_by(.task) | map({key: .[0].task, value: .}) | from_entries;

# The events of the tasks named in the array $tasks, from ledger events as one array, in its order.
def events_of($tasks): set_of($tasks[]) as $named | map(select($named[.task]));

# Whether a task's events (an array, or null for a task not in the ledger) are an open task's,
# opened by team-open or legacy: it has events and no closed.
def is_open: . != null and (task_status | IN("open", "legacy"));

# The events of the open tasks (is_open), from every ledger event as one array (ledger_events'),
# as one array in ledger order, each task's status worked out once: a select of is_open per event
# folds a task's lifecycle once for each of its events, a time that grows with the square of an
# open task's events.
def open_task_events: (by_task | map_values(is_open)) as $open | map(select($open[.task]));

# Ledger events as one array, with each open task's state kept on its first event (with_fold), for a
# program whose defs each ask for the state of the same tasks: a fold costs more than any of them.
def with_folds:
  (by_task | map_values(select(is_open) | with_fold | .[0])) as $firsts
  | [.[].task] as $names
  | reduce ($firsts | keys_unsorted[]) as $task (.; .[$names | index($task)] = $firsts[$task]);

# The live sessions named like team workers (T<n>-<role>, or T<n>-<role>-NN for ticket NN's, a
# builder in a ticket worktree), from the session list and every task's events by id: {task, role,
# name, session (the short id), status, state, logged (a launch of the task names it), task_state
# (open, closed, unknown when not in the ledger, or load-check for T0, team-load-check's task,
# which is never in the ledger)}, with ticket after role for a ticket's session.
def team_sessions($tasks; $sessions):
  [$sessions[] | . as $session
    | ((.name // "") | capture("^(?<task>T(0|[1-9][0-9]*))-(?<role>.+?)(-(?<ticket>[0-9]{2}))?$")) as $name
    | ($tasks[$name.task] // null) as $events
    | {task: $name.task, role: $name.role} + (if $name.ticket == null then {} else {ticket: $name.ticket} end)
      + {name, session: (.id // ((.sessionId // "")[:8])), status, state,
       logged: ($events != null and any($events[]; .event == "launch" and live_session(.session; [$session]) != null)),
       task_state: (if $name.task == "T0" then "load-check" elif $events == null then "unknown"
         elif $events | is_open then "open" else "closed" end)}];

# The live team sessions whose hooks a move of the code checkout changed, as {name, worker}, from
# every task's events by id, the session list with every state (claude agents --json --all) and the
# settings files whose hooks changed (bin/lib/hook-paths changed's lines): the coordinator and the
# assistant, by their settings, and each worker of an open task by the shared worker settings, its
# role's and the hooks and settings files of each toolkit its launch named, or of any toolkit when
# no launch names the session. A load check's probe in T0 is none, and neither is a stopped session,
# which nothing wakes; any other, an idle one a message wakes among them, keeps the hooks it started
# with. A name listed more than once, an earlier round's beside the latest, counts once, as the
# session of its latest launch.
def hooks_changed_sessions($tasks; $sessions; $changed):
  reduce ($sessions[] | select(.state != "stopped") | . as $session
    | if .name == "coordinator" or .name == "assistant" then
        {name, worker: false, at: -1, files: ["\(.name).settings.json"]}
      else
        team_sessions($tasks; [$session])[]
        | select(.task_state == "open")
        | ([($tasks[.task] // []) | to_entries[]
            | select(.value.event == "launch" and live_session(.value.session; [$session]) != null)] | last) as $launch
        | {name, worker: true, at: ($launch.key // -1), files: (["settings/worker.json", "settings/\(.role).json"]
            + if $launch == null then [$changed[] | select(startswith("toolkits/"))]
              else [$launch.value.toolkits[]? | "toolkits/\(.)/" + ("hooks/hooks.json", "settings.json")] end)}
      end) as $listed ({}; if .[$listed.name] == null or .[$listed.name].at < $listed.at then .[$listed.name] = $listed else . end)
  | [.[] | select(any(.files[]; IN($changed[]))) | {name, worker}];

# Sort by task number.
def by_task_number: sort_by(.task[1:] | tonumber);

# The following defs serve team-timers' quota step, which logs the week's stop and its end.

# How the reason of the park it logs for the stop starts.
def week_stop_start: "the week's usage ran out at ";

# Whether a park of the state, or a paused event, is a stop park, the one that step logs: of cause
# limit, naming no role, with that reason. A usage limit logged by hand is none, so the step never
# ends one. The heartbeat's ledger step passes it to health.jq's ledger_scan.
def is_week_stop:
  .cause == "limit" and .role == null and (.reason // "" | tostring | startswith(week_stop_start));

# The lines that bring the ledger in line with $week (team-quota status --json's week, or null for
# no reading of it), over every ledger event as one array (ledger_events'), in task number order.
# The week is out while its use is at least 100% and it has not reset: each open task with
# unfinished work and no stop park standing gets one. Once it is not out, each stop park standing
# is ended when the week is back: it has reset, the account's own usage read says under 100% (a
# read can fall before the reset), or the reading is of a later window than the park. A session's
# status line saying under 100% in the park's own window says nothing: it can be older usage.
def week_stop_events($week):
  if $week == null then empty
  else
    ($week.used >= 100 and ($week.reset | not)) as $out
    | (($week.resets_at | fromdateiso8601) - 7 * 86400) as $window
    | open_task_events | by_task | to_entries | map({task: .key, events: .value}) | by_task_number[]
    | .task as $task | .events as $events
    | [$events | lifecycle.parks[] | select(is_week_stop)] as $stops
    | if $out then
        if $stops == [] and ($events | unfinished_roles) != [] then
          {ts: (now | todate), task: $task, event: "paused", cause: "limit", since: $week.at,
           reason: "\(week_stop_start)\($week.at); it \($week.reset_text)"}
        else empty end
      else
        $stops[]
        | select($week.reset or $week.source == "usage" or (.since | fromdateiso8601) < $window)
        | {ts: (now | todate), task: $task, event: "resumed", id: .id, week_back: true}
      end
  end;

# Why a team session is a stray, from team_sessions: "T4 is closed", "T9 is not in the ledger",
# "T0 is the load check's, stray unless one is running".
def stray_reason:
  "\(.task) is \({unknown: "not in the ledger", "load-check": "the load check's, stray unless one is running"}[.task_state] // "closed")";

# The following defs serve team-retro status and team-sweep's retro-due finding, over every ledger
# event as one array.

# Whether an event opens a retro task: an opened event with the path retro.
def retro_opened: .event == "opened" and .path == "retro";

# The retro tasks' opened events in ledger order, each with its place in the ledger as i.
def retros: [to_entries[] | select(.value | retro_opened) | .value + {i: .key}];

# Whether the retro task of one of retros' opened events ran, over every ledger event $events: it
# has a launch, or no closed yet (one still open may be running). A retro closed with no launch was
# opened by mistake, so it is no window's previous retro and no due time's last retro.
def retro_ran($events):
  .task as $task
  | [$events[] | select(.task == $task) | .event] | IN(.[]; "launch") or (IN(.[]; "closed") | not);

# The retros (retros') that ran (retro_ran), in ledger order.
def retros_ran:
  retros as $retros
  | events_of([$retros[].task]) as $theirs
  | [$retros[] | select(retro_ran($theirs))];

# team-retro status's JSON. The schedule is the latest retro-schedule, on while every_hours is
# above 0; the next retro is due every_hours after the later of its time and the opening of the
# latest retro task that ran (retro_ran), unless a retro task is still open.
def retro_status:
  retros as $retros
  | events_of([$retros[].task]) as $theirs
  | (map(select(.event == "retro-schedule")) | last
     | if . != null and (.every_hours | type) == "number" and .every_hours > 0 then {every_hours, since: .ts, message, task}
       else null end) as $schedule
  | ([$retros[] | select(retro_ran($theirs))] | last) as $last
  | ([$retros[] | .task as $task | select($theirs | map(select(.task == $task)) | task_status == "open")] | last | .task) as $running
  | (if $schedule == null then null
     else ([$schedule.since, ($last.ts // empty)] | max | fromdate) + $schedule.every_hours * 3600 | floor | todate end) as $next
  | {schema: "team-retro-status/2",
     schedule: $schedule,
     last: ($last | if . == null then null else .task as $task
       | {task: $task, opened: .ts, status: ($theirs | map(select(.task == $task)) | task_status)} end),
     running: $running,
     next: $next,
     due: ($schedule != null and $running == null and now >= ($next | fromdate))};

# team-sweep's retro-due finding, from team-retro status's JSON: one while a retro is due, else
# none.
def retro_due_finding:
  select(.due)
  | {task: null, kind: "retro-due", session: null, name: null, next: "run the retro skill",
     text: "retro due since \(.next) (every \(.schedule.every_hours)h, last retro \(.last.task // "none")): run the retro skill"};

# team-sweep's level findings, from team-capacity plan --json's object (or {error} when it failed),
# whose fits team-sweep's admitted_plan has made false where admission refuses, each with task and
# session null: level-stow while its stow list is not empty, naming the tasks newest first ("level:
# over budget at minor (30%): stow T174, then T171"); level-resume for the first task stowed,
# waiting to resume, whose roles fit again and that nothing holds (its hold null) ("level: T171 fits
# again: relaunch its builder"); level-launch for the first task whose launches refused for room or
# for the week fit again and that nothing holds, naming its first role alone ("level: T5 has room
# again: launch its reviewer, refused for room at <time>", or, its cause limit, "level: T5 is under
# the week's reserve again: launch its reviewer, refused for the week at <time>"); one level finding
# naming the error when team-capacity failed.
def level_findings:
  def roles: if length < 2 then join("") else "\(.[:-1] | join(", ")) and \(.[-1])" end;
  if .error then
    {task: null, kind: "level", session: null, name: null, next: "fix what team-capacity names",
     text: "level: \(.error): fix what team-capacity names"}
  else
    (select(.stow != []) | "stow \([.stow[].task] | join(", then "))" as $next
     | {task: null, kind: "level-stow", session: null, name: null, next: $next,
        text: "level: over budget at \(.level) (\(.share * 100 | round)%): \($next)"}),
    (first(.resume[] | select(.fits and .hold == null)) | "relaunch its \(.roles | roles)" as $next
     | {task: null, kind: "level-resume", session: null, name: null, next: $next,
        text: "level: \(.task) fits again: \($next)"}),
    (first(.launch // [] | .[] | select(.fits and .hold == null)) | "launch its \(.roles[0])" as $next
     | {task: null, kind: "level-launch", session: null, name: null, next: $next,
        text: (if .cause == "limit" then "level: \(.task) is under the week's reserve again: \($next), refused for the week at \(.refused)"
               else "level: \(.task) has room again: \($next), refused for room at \(.refused)" end)})
  end;

# team-sweep's health findings, from team-timers health --json's view (or {error} when it could
# not be read), each with task and session null: checkpoint-stale for the alerting problems whose
# sweep kind it is (checkpoint, heartbeat), health for those whose kind is health (login-refused,
# ledger, a step failing 12 runs in a row), each kind's joined in one finding, and one health
# finding naming the error when the view could not be read. A view off the lease, or {} (a
# machine with no team name), has no problems, so none.
def health_findings:
  if .error then
    {task: null, kind: "health", session: null, name: null, next: "fix what team-timers names",
     text: "health: \(.error): fix what team-timers names"}
  else
    [.problems // [] | .[] | select(.alerting == true)] as $alerting
    | ([$alerting[] | select(.sweep == "checkpoint-stale") | .text]
       | select(. != [])
       | "fix what it names (heartbeat-failures.log has every line), then run team-checkpoint --force" as $next
       | {task: null, kind: "checkpoint-stale", session: null, name: null, next: $next,
          text: "checkpoint: \(join("; ")); next: \($next)"}),
      ([$alerting[] | select(.sweep == "health") | .text]
       | select(. != [])
       | "fix what each names; team-timers health lists them" as $next
       | {task: null, kind: "health", session: null, name: null, next: $next,
          text: "health: \(join("; ")); next: \($next)"})
  end;

# team-sweep's activity finding, from teamd session activity's object as task_findings takes it: one
# naming the error when it failed, since then no busy worker can be found stalled, else none.
def activity_finding:
  select(.error)
  | {task: null, kind: "activity", session: null, name: null, next: "fix what teamd session activity names",
     text: "activity: \(.error), so no busy worker is found stalled: fix what teamd session activity names"};

# A session of the list's short id: its id, or an interactive one's first 8 characters of its
# session id.
def twin_short: .id // ((.sessionId // "")[:8]);

# A session of the list as a twin finding names it: "<short id> (<kind>, <state or status>,
# started <time>)", "started at an unknown time" when its startedAt is not a number.
def twin_label:
  "\(twin_short) (\(.kind), \(.state // .status // "no state"), \(
    if (.startedAt | type) == "number" then "started \(.startedAt / 1000 | floor | todate)"
    else "started at an unknown time" end))";

# team-sweep's coordinator-twin findings, from the session list (this machine's, as claude agents
# --json lists it) and the full session id of the session the sweep runs in ($self, "" when it is
# not known): when more than one session is named coordinator, one finding for each of them but
# $self's, session being its short id (an interactive one's, the first 8 characters of its session
# id), and when $self names none of them, "one of <n> sessions" in place of "a second session" and
# "if it is not you" before the next step; a session whose startedAt is not a number "started at
# an unknown time". A background twin is stopped with claude stop; an interactive one is Daniel's
# to end. A Remote Control row is not in the list: the coordinator's own ListAgents finds that one
# (bin/hooks/session-digest).
def coordinator_twin_findings($self):
  [.[] | select(.name == "coordinator")] as $coordinators
  | select(($coordinators | length) > 1)
  | any($coordinators[]; $self != "" and .sessionId == $self) as $known
  | $coordinators[] | select(($known | not) or .sessionId != $self)
  | twin_short as $short
  | (if .kind == "interactive" then "ask Daniel to end it, an interactive session, pid \(.pid)"
     else "read claude logs \($short) for anything left to log, then stop it with claude stop \($short)" end
     | if $known then . else "if it is not you, " + . end) as $next
  | {task: null, kind: "coordinator-twin", session: $short, name: "coordinator", next: $next,
     text: "coordinator-twin: coordinator \(twin_label) is \(
       if $known then "a second session" else "one of \($coordinators | length) sessions" end
       ) named coordinator on this machine; next: \($next)"};

# team-sweep's assistant-twin findings, from the session list as coordinator_twin_findings takes
# it: when more than one session is named assistant, one finding for each but the one started
# first (a startedAt that is not a number counting as last), session being its short id. The
# sweep runs in the coordinator, never in an assistant, so no session is its own.
def assistant_twin_findings:
  [.[] | select(.name == "assistant")]
  | select(length > 1)
  | sort_by(if (.startedAt | type) == "number" then .startedAt else infinite end) as $assistants
  | ($assistants[0] | twin_short) as $first
  | $assistants[1:][]
  | twin_short as $short
  | (if .kind == "interactive" then "ask Daniel to end it, an interactive session, pid \(.pid)"
     else "read claude logs \($short) for anything left to hand off, then stop it with claude stop \($short)" end) as $next
  | {task: null, kind: "assistant-twin", session: $short, name: "assistant", next: $next,
     text: "assistant-twin: assistant \(twin_label) is a second session named assistant on this machine, beside \($first), started first; next: \($next)"};

# The assistant's Stop hook's twin lines (bin/hooks/assistant-stop), from the session list and the
# full session id of the assistant it runs in ($self, "" when it is not known): when more than one
# session is named assistant, one line for each but $self's, "a second session" when $self is
# among them, else "one of <n> sessions" and "if it is not you".
def assistant_twin_lines($self):
  [.[] | select(.name == "assistant")] as $assistants
  | select(($assistants | length) > 1)
  | any($assistants[]; $self != "" and .sessionId == $self) as $known
  | $assistants[] | select(($known | not) or .sessionId != $self)
  | "assistant \(twin_label) is \(
      if $known then "a second session" else "one of \($assistants | length) sessions" end
      ) named assistant on this machine\(if $known then "" else ", if it is not you" end)";

# The part of team-sweep's findings read from the ledger, over every ledger event as one array, the
# session list, teamd session activity's object ($activity, as task_findings takes it), $own
# (own_projects' {projects, listed, app}, or null, as merge_due_finding takes it), $landing (the
# tasks whose merge lock a process holds, as merge_due_finding takes it), $queued (the queued events
# logged before those locks were read, as queue_wait_findings takes them) and $architecture (the
# architecture-due findings, worked out by the caller from bin/lib/architecture.jq, which includes
# this module and so cannot be included by it), as {tasks, records}. tasks is each open task's
# stowing finding, then its merge-due (on the default word, judged with every task's withdrawals),
# else its findings unless it is parked, with its dialog_findings after a merge-due or in a parked
# task's place, then its queue-wait, trial-unmarked, trial-failed and trial-rules findings, then its
# walk-stale, parked or not, since a parked task's walk still needs asking about, then its ci-due,
# then its park-over, parked or not, since the park is what it names, then the stray sessions (named
# like a team worker whose task is closed or not in the ledger, never the load check's T0, whose
# session the coordinator waits on for up to 30 minutes), in task number order; records is the
# retro-due and architecture-due findings. Each open task's fold here says whether to ask for its
# stowing, merge-due, trial-failed, trial-rules, ci-due and park-over findings, and a queued event
# of its own whether to ask for queue-wait and trial-unmarked; each finding's def holds its own
# conditions.
def sweep_read($sessions; $activity; $own; $landing; $queued; $architecture):
  . as $events
  | by_task as $tasks
  | default_events as $withdrawals
  | {tasks: ([($tasks[] | select(is_open)
          | lifecycle as $state
          | (($state | lifecycle_phase) == "awaiting-merge") as $awaiting
          | any(.[]; .event == "queued") as $queued_once
          | (if $state.stow != null then stowing_finding else empty end),
            ((if $awaiting then [merge_due_finding($withdrawals; $sessions; $own; $landing)] else [] end) as $due
             | if $due != [] then $due[], dialog_findings($sessions)
               elif parked then dialog_findings($sessions)
               else task_findings($sessions; $activity) end),
            (if $queued_once then queue_wait_findings($landing; $queued), trial_unmarked_findings else empty end),
            (if $awaiting then trial_failed_findings($sessions), trial_rules_findings($landing) else empty end),
            walk_stale_finding,
            (if $awaiting then ci_due_finding else empty end),
            (if $state.parks != [] then park_over_findings($tasks) else empty end)),
        (team_sessions($tasks; $sessions)[] | select(.task_state | IN("closed", "unknown"))
          | finding(.task; "stray"; .session; .name;
              "\(.name) \(.session) is live but \(stray_reason)";
              "read claude logs \(.session) for anything left to log, then stop it with claude stop \(.session)"))]
       | by_task_number),
     records: ([$events | retro_status | retro_due_finding] + $architecture)};

# team-sweep's findings before sweep_views', from sweep_read's {tasks, records}, the session list,
# the stow plan ($plan, as level_findings takes it), teamd session activity's object ($activity),
# the health view ($health, as health_findings takes it) and the sweep's own session id ($self, as
# coordinator_twin_findings takes it): the tasks' findings, then the coordinator-twin,
# assistant-twin, activity, level, retro-due, architecture-due and health findings.
def sweep($sessions; $plan; $activity; $health; $self):
  .tasks
    + [$sessions | coordinator_twin_findings($self)]
    + [$sessions | assistant_twin_findings]
    + [$activity | activity_finding]
    + [$plan | level_findings]
    + .records
    + [$health | health_findings];

# The findings team-sweep adds after sweep's, from the views it reads beside the ledger: team queue
# list --json's object ($queue), its findings (queue-ready, queue, queue-review-due) as team queue
# made them, then team memory due --json's ($memory), its findings, one memory-due for each project
# whose memory review is due, as team memory made them, then team-current check --json's ($current),
# one current-stale finding naming each item whose task closed, and each until item on a task T<m>
# merged that closed with no merge (its closed entry's task being T<m>), counting items by id, so an
# item with both entries is one, then team-current due --json's for the coordinator's list ($due),
# one current-due finding for each item whose review date has come, then team-assistant list --open
# --to coordinator --json's list ($handoffs), one assistant-handoff finding for each sent more than
# 30 minutes before $now (seconds); each view null when there is nothing to read, and {error} when
# its script failed, which is one finding of kind queue, memory, current or assistant-handoff naming
# the error and "fix what <script> names" (one current finding when both team-current views failed).
# Each finding has task and name null, and session null but a memory-due's, its project, a
# current-due's, its item id, and an assistant-handoff's, its hand-off id, so each project, item and
# hand-off is a finding of its own.
def sweep_views($queue; $memory; $current; $due; $handoffs; $now):
  def failed($kind; $script):
    "fix what \($script) names" as $next
    | {task: null, kind: $kind, session: null, name: null, next: $next, text: "\($kind): \(.error): \($next)"};
  ($queue | if . == null then [] elif .error != null then [failed("queue"; "team queue")] else .findings // [] end)
  + ($memory | if . == null then [] elif .error != null then [failed("memory"; "team memory")] else .findings // [] end)
  + ($current
     | if . == null then []
       elif .error != null then [failed("current"; "team-current")]
       elif (.closed // []) == [] then []
       else ([.closed[].id] | unique | length) as $n
         | "team-current done <id> for each that is done, or add it again under an open task" as $next
         | [{task: null, kind: "current-stale", session: null, name: null, next: $next,
             text: "current: \($n) item\(if $n == 1 then " names" else "s name" end) a closed task: \(
               [.closed[] | "\(.id) (\(.task), closed \(.closed_at[:10]))"] | join(", ")); next: \($next)"}]
       end)
  + ($due
     | if . == null then []
       elif .error != null then (if $current.error != null then [] else [failed("current"; "team-current")] end)
       else [.items // [] | .[] | "done it, or renew it with a reason" as $next
         | {task: null, kind: "current-due", session: .id, name: null, next: $next,
            text: "current item \(.id) is due for review since \(.review): \($next)"}]
       end)
  + ($handoffs
     | if . == null then []
       elif type == "object" and .error != null then [failed("assistant-handoff"; "team-assistant")]
       else [.[] | select(.answered == null and .to == "coordinator")
         | ($now - (.sent | try fromdateiso8601 catch $now)) as $seconds
         | select($seconds > 1800)
         | ($seconds / 60 | floor) as $waited
         | "read it with team-assistant show \(.id), act, and answer it" as $next
         | {task: null, kind: "assistant-handoff", session: .id, name: null, next: $next,
            text: "hand-off \(.id) (\(.kind)) from the assistant has waited \($waited) min: \($next)"}]
       end);

# What team-capacity plan reads of the ledger, over every ledger event as one array, with the
# session list <sessions>, which team-sweep works out in its own read and hands plan by file
# (--tasks): one {task, opened (its opened's time, else its first event's), finished ([{session,
# role}]: the idle live sessions whose work is handed on, handed_on_launches with no new launch),
# stowing ({since, cause} of its stowing while that stands, a stow under way, else null), stowed
# (while it is stowed_awaiting_resume, {at, roles} of its latest stowed or stow-failed and hold,
# stow_hold's, else null), stowed_since (that stowed's or stow-failed's time when no launch follows
# it, else null), refused (refused_launches', with new, whether the first of its roles is new work,
# launch_is_new), walk (whether its walk counts now, walk_holds)} per open task, in task number
# order.
def plan_tasks($sessions):
  [by_task | to_entries[] | select(.value | is_open) | .key as $task | .value as $events
   | ($events | lifecycle) as $state
   | {task: $task,
      opened: (first($events[] | select(.event == "opened") | .ts) // $events[0].ts),
      finished: [$events | handed_on_launches(""; $home) | launch_states($sessions)[]
        | select(.state == "handed-on") | {session, role}],
      stowed: (if $state | lifecycle_stowed_awaiting_resume
               then $state.stow | {at: .since, roles, hold: ($state | lifecycle_stow_hold)}
               else null end),
      stowing: ($state | lifecycle_stowing),
      stowed_since: ($state.stow | if . != null and IN(.state; "stowed", "failed") then .since else null end),
      refused: ($state | lifecycle_refused_launches
                | if . == null then . else .roles[0] as $first | . + {new: ($events | launch_is_new($first))} end),
      walk: ($events | walk_holds(now))}]
  | by_task_number;

# The ids of the open tasks stowed, waiting to resume (stowed_awaiting_resume), among every task's
# events by id, in task number order.
def awaiting_resume: [to_entries[] | select((.value | is_open) and (.value | stowed_awaiting_resume)) | .key] | sort_by(.[1:] | tonumber);

# The resources line the snapshot ends its items with, as team inbox --post does, from
# team-level status --json's object $level (its says) and the tasks stowed, waiting to resume
# ($stowed, awaiting_resume's): "Resources: manual, minor (30%): 9.2 GiB and 3.6 cores for the
# team; 6.1 GiB reserved; load 0.4 per core; T171 and T174 stowed, waiting to resume"; null when
# $level is {error}.
def resources_line($level; $stowed):
  if $level.error != null or $level.says == null then null
  else "Resources: \($level.says)"
    + if $stowed == [] then ""
      else "; \(if ($stowed | length) < 2 then $stowed[0] else "\($stowed[:-1] | join(", ")) and \($stowed[-1])" end) stowed, waiting to resume"
      end
  end;

# The ids of the open tasks among every task's events by id, in task number order.
def open_tasks: [to_entries[] | select(.value | is_open) | .key] | sort_by(.[1:] | tonumber);

# The denials workers went past in the last day, over every task's events by id: each open task's
# denied events of the last 24 hours, as {task, ts, role, what, why}, newest first; the status
# report lists them, since a worker that took a refusal's allowed way sends no ping of its own.
def snapshot_denials:
  (now - 86400) as $since
  | [to_entries[] | select(.value | is_open) | .value[]
     | select(.event == "denied" and ((.ts // "") | (try fromdateiso8601 catch 0) >= $since))
     | {task, ts, role, what, why}]
  | sort_by(.ts) | reverse;

# All that team-snapshot takes from the ledger, over its events as an array, printed with -r: first
# its facts, one JSON object, then "T<n> <its events, one JSON array>" for each open task, in task
# number order. The facts are default_withdrawn (the withdrawals of the default merge word that
# stand, default_withdrawals' list), merge_delegated (Daniel's standing merge word, delegation's),
# default_events (default_events' list), team (team_sessions of the session list $sessions),
# awaiting_resume (the open tasks stowed, waiting to resume) and denials (snapshot_denials). The
# lines ledger_read's open mode keeps give the whole ledger's answer: it keeps each open task's,
# each task's that logged an event of the default word, whose projects default_withdrawals looks up,
# and the closing line of any other, which tells a closed task from one not in the ledger.
def snapshot_facts($sessions):
  by_task as $tasks
  | default_events as $defaults
  | ({default_withdrawn: (task_projects as $projects | $defaults | default_withdrawals($projects)),
      merge_delegated: ($defaults | delegation),
      default_events: $defaults,
      team: team_sessions($tasks; $sessions),
      awaiting_resume: ($tasks | awaiting_resume),
      denials: ($tasks | snapshot_denials)} | tojson),
    ($tasks | open_tasks[] as $task | "\($task) \(.[$task] | tojson)");

# team-snapshot's JSON from the ledger's facts ($facts, snapshot_facts' object), the open tasks'
# team-state JSON in task number order ($states; {task, error} for a task whose state could not be
# told), the team's resource level ($level, team-level status --json's object or {error}), each
# registered project's open PRs ($prs), the current items ($items) and the production checks' last
# results ($production, team uptime --json's object or {error}). A topic's state carries
# "topic" in place of its phase, since no event moves a topic's. It carries $level as level,
# the resources_line as resources (null when $level is {error}), $production as production, and
# $queue (team queue list --json's object, {error}, or null with no proposal) as queue, less its
# findings.
def snapshot($facts; $states; $level; $prs; $items; $production; $waiting; $queue):
  $facts.team as $team
  | $facts.awaiting_resume as $stowed
  | {schema: "team-snapshot/1",
     tasks: [$states[] | if .path == "topic" then .phase = "topic" else . end],
     level: $level,
     awaiting_resume: $stowed,
     resources: resources_line($level; $stowed),
     default_withdrawn: $facts.default_withdrawn,
     merge_delegated: $facts.merge_delegated,
     production: $production,
     denials: $facts.denials,
     sessions: [$team[] | select(.task_state == "open") | del(.task_state)],
     strays: [$team[] | select(.task_state != "open") | del(.logged)],
     prs: $prs,
     pending_asks: [$states[] | .task as $task | (.pending_asks // [])[] | {task: $task} + .],
     waiting: $waiting,
     items: $items,
     queue: ($queue | if type == "object" then del(.findings) else null end)};

# The current items of tasks/current.md, over its lines (-R): each line starting "- ", without it.
def current_items: [inputs | rtrimstr("\r") | select(startswith("- ")) | .[2:]];

# Cut a line to $n characters, showing the cut.
def clip($n): if length > $n then .[:$n - 3] + "..." else . end;

# A live session as text: its name, short id, status, and state unless working.
def session_text:
  "\(.name) \(.session) \(.status)" + if .state == null or .state == "working" then "" else " \(.state)" end;

# The checks waits to arm, over team-snapshot's JSON: each open task whose checks_wait (in its
# team-state JSON) is waiting or pending, as {task, url, head, since}, in task number order, so a
# restart or a compaction rearms each team-next T<n> --ci not running.
def checks_waits_to_arm:
  [.tasks[] | select(.error == null and (.checks_wait.state // null | IN("waiting", "pending")))
   | {task} + (.checks_wait | {url, head, since})];

# team-snapshot's text form, one line per string, from its JSON. Lines are cut at 120 columns, so
# ten open tasks fit one screen, but an open task's state, the resources line, the Production line
# and a current item at 200, each being a whole thought (a task's progress and its PR part come
# last on its line). After the open tasks, one line per checks wait to arm (checks_waits_to_arm):
# "Checks waits to arm unless running: team-next T<n> --ci (<url> at <short>, since <ts>)", none
# when there is none. After the resources line, one line per withdrawal of the default merge word
# that stands, then, while Daniel's standing merge word stands, "Standing merge word for the team's
# own project since <ts> (Discord message <id>, <the task it was logged under>)". The Production
# line, after them, is teamd's status line (team uptime), or "Production unreadable: <error>", and
# there is none when no project has a check. The denials line follows it, "Denials gone past in the
# last day: <n>: T<n> <role> <what>: <why>; ...", cut at 200 columns, and there is none with no
# denial; each newline in it is a space. The queue's line ends it, cut at 200:
# "Queue: <r> ready, <w> waiting, <o> opened; <the room's line>; next: <the top ready proposal>
# (<project>, priority <p>, <size>): <its summary>", "Queue: nothing ready; <w> waiting, <o> opened;
# <the room's line>", or "Queue unreadable: <error>", and none with no queue.
def snapshot_text:
  def section($title; $lines; $columns):
    if $lines == [] then "\($title): none" else "\($title) (\($lines | length)):", ($lines[] | "  " + . | clip($columns)) end;
  def section($title; $lines): section($title; $lines; 120);
  section("Open tasks"; [.tasks[] | if .error then "\(.task) state unreadable: \(.error)" else state_line end]; 200),
  (checks_waits_to_arm[]
   | "Checks waits to arm unless running: team-next \(.task) --ci (\(.url) at \(.head[:8]), since \(.since))" | clip(200)),
  (.resources // "Resources unreadable: \(.level.error // "team-level said nothing")" | clip(200)),
  ((.default_withdrawn // [])[]
   | if .event == "merge-breaker-tripped" then
       "Default merge word off for \(default_scope_text) since \(.ts): the circuit breaker (\(.revert[:7]) reverted \(.url), \(.task))" | clip(200)
     else "Default merge word withdrawn for \(default_scope_text) since \(.ts) (Discord message \(.message | door_id), \(.task))" | clip(120) end),
  (.merge_delegated | select(. != null)
   | "Standing merge word for the team's own project since \(.ts) (Discord message \(.message | door_id), \(.task))" | clip(120)),
  (.production // {}
   | if .line | type == "string" then .line | clip(200)
     elif .error != null then "Production unreadable: \(.error)" | clip(200)
     else empty end),
  ((.denials // []) as $denials
   | if $denials == [] then empty
     else "Denials gone past in the last day: \($denials | length): "
       + ([$denials[] | "\(.task) \(.role) \(.what): \(.why)" | gsub("\\s*\n\\s*"; " ")] | join("; ")) | clip(200) end),
  section("Live team sessions";
    [.sessions[] | session_text + if .logged then "" else " (no launch of it in the ledger)" end]),
  section("Stray sessions";
    [.strays[] | session_text + ": \(stray_reason)"]),
  (if .prs == [] then "Open PRs: no registered projects"
   else "Open PRs:",
     (.prs[] | "  \(.project) (\(.repo)):" as $heading
       | if .error then "\($heading) GitHub unavailable (\(.error))" | clip(120)
         elif .prs == [] then "\($heading) none"
         else $heading,
           (.prs[] | "    #\(.number) \(.branch)" + (if .draft then " (draft)" else "" end) + ": \(.title)" | clip(120))
         end)
   end),
  (.waiting as $w
   | if $w != null and $w.error == null then
       (if $w.total == 0 then "Waiting on Daniel: nothing"
        else "Waiting on Daniel (\($w.total)), ranked by what each answer unblocks:", ($w.lines[] | "  " + . | clip(200)),
          (if $w.total > ($w.lines | length) then "  and \($w.total - ($w.lines | length)) more: team inbox --lines" else empty end)
        end),
       ($w.owed[] | "  Owed you: " + . | clip(200))
     else
       (if $w.error != null then "Waiting on Daniel unreadable: \($w.error)" | clip(120) else empty end),
       section("Pending asks"; [.pending_asks[] | "\(.task) \(.id): \(.text)"])
     end),
  ([(.items // [])[] | select(split(" ")[0] != "queued")] as $items
   | if $items == [] then "Current items: none"
     else "Current items (\($items | length)):", ($items[:40][] | "  - " + . | clip(200)),
       if $items | length > 40 then "  and \($items | length - 40) more in tasks/current.md" else empty end
     end),
  (.queue // null
   | if . == null then empty
     elif .error != null then "Queue unreadable: \(.error)" | clip(200)
     else "\(.waiting | length) waiting, \(.opened | length) opened; \(.room.says)" as $rest
       | if .ready == [] then "Queue: nothing ready; \($rest)"
         else .ready[0] as $top
           | "Queue: \(.ready | length) ready, \($rest); next: \($top.proposal) (\($top.project), priority \($top.priority), \($top.size)): \($top.summary)"
         end
       | clip(200)
     end);

# Whether the default word may hold for some PR, over every ledger event as an array: an open task
# awaits merge with its plan approved. team-sweep gives own_in the registry's projects, and names a
# registry it cannot read, only then; inbox-rules does both only then, or while carry_may_hold.
def default_may_hold: by_task | any(.[]; is_open and phase == "awaiting-merge" and plan_stands);

# Whether Daniel's per-head word may carry for some PR (word_may_carry), over every ledger event as
# an array: an open task awaits merge with a word of theirs logged.
def carry_may_hold: by_task | any(.[]; is_open and phase == "awaiting-merge" and any(.[]; .event == "merge-approved"));

# The following defs serve bin/lib/inbox-rules, a task's events as an array, then every ledger
# event as one.

# Whether the task's latest interview thread still holds an interview, as qc_interview says.
def interview_under_way: qc_interview != null;

# Whether the event is a merge-approved naming the PR $pr (one of task_prs) at its head: its url is
# the PR's, a trailing slash aside, and its head the PR's, or none, as a legacy line.
def approves_pr($pr):
  .event == "merge-approved" and (.url | strings | rtrimstr("/")) == ($pr.url | rtrimstr("/"))
  and (.head == null or same_head(.head; $pr.head));

# Whether the reviews let Daniel's word on the head $approved, the merge-approved at index $at,
# carry past commits of the branch's own, as far as the ledger shows, over the task's events: the
# latest review logged after the word passed and named no guarded area, and
# unattended_review_reasons says nothing of $approved. That the commits are the branch's own and
# keep off the short list is team-merge's to check.
def carry_stands($approved; $at):
  ([.[$at + 1:][] | select(.event == "review")] | last) as $latest
  | $approved != null and $latest != null and $latest.verdict == "pass"
    and ($latest.guarded | type) == "array" and all($latest.guarded[]; IN(guarded_areas[]) | not)
    and [unattended_review_reasons($approved)] == [];

# Whether Daniel's per-head word stands for the PR $pr (one of task_prs) on the task's events, as
# sops/merging.md has it as far as the ledger shows: the latest merge-approved naming its url (a
# trailing slash aside) names a head the ledger logged for it (head_logged), or none, as a legacy
# line, its word is neither voided nor deferred (word_state), no refused carry of it stands
# (carried_refusal), and no review logged after that event has a verdict other than pass, or $carry
# (the word may carry through commits of the branch's own, as merge_ready_prs says) and carry_stands
# does. So the word holds through a merge of the base whose re-review passed, and a review that
# found something ends it unless it carries; that the new head adds only merges of the base, or what
# the carry may, stays team-merge's to check.
def word_stands($pr; $carry):
  ($pr.url | rtrimstr("/")) as $url
  | ([to_entries[] | select(.value.event == "merge-approved" and (.value.url | strings | rtrimstr("/")) == $url)]
     | last) as $approval
  | $approval != null
    and word_state($approval.value | word_of) == "logged"
    and ($approval.value.head == null or head_logged($url; $approval.value.head) != null)
    and carried_refusal($url) == null
    and (all(.[$approval.key + 1:][]; .event != "review" or .verdict == "pass")
         or ($carry == true and carry_stands($approval.value.head; $approval.key)));

# Whether Daniel's per-head word may carry through commits of the branch's own on a PR of $project,
# held to the bar $bar (own_bar's or own_in's), over the task's events: the project is the team's
# own with the reviewer App on and the default word is not off for the task there, over
# $withdrawals, default_events'.
def carry_allowed($bar; $project; $withdrawals):
  (first(.[] | .task | strings) // "") as $task
  | ($bar | own_bar_own and .app != null)
    and ($withdrawals | default_cover($task; $project) | . == null or (default_off | not));

# Whether Daniel's per-head word may carry to a later head of the PR $pr (one of task_prs), over the
# task's events: carry_allowed for the PR's project, held to own_in of $own (own_projects'
# {projects, listed, app}, or null, under which none carries).
def word_may_carry($pr; $withdrawals; $own):
  pr_project($pr.url) as $project
  | $own != null and $project != null and carry_allowed(own_in($own; $project); $project; $withdrawals);

# Whether the task's events still want Daniel's word for the PR $pr (one of task_prs): its refused
# carry stands (carried_refusal), or no merge-approved names it at its head (approves_pr) with its
# word neither voided nor deferred (word_state) and no per-head word stands for it (word_stands,
# $carry as it takes it).
def wants_word($pr; $carry):
  . as $events
  | carried_refusal($pr.url) != null
    or ((any($events[]; approves_pr($pr) and (word_of as $word | $events | word_state($word)) == "logged")
         or word_stands($pr; $carry)) | not);

# The task's PRs that wait on Daniel's word to merge, from task_prs: none unless its phase is
# awaiting-merge, then each not merged that the task's events still want a word for (wants_word,
# carrying where word_may_carry says over $own), that does not stand in the merge queue
# (queued_prs: its word was given, and team-merge is landing it), that the queue did not drop for a
# failure of its own with no head logged since (trial_failed_prs: the round is the builder's, and no
# word is asked on the head that failed its trial merge), nor for a check the base's rules require
# and no workflow made on the trial commit (trial_rules_prs: the fix is the base's rules or a
# workflow, and no word is asked until it is queued again, or a pr event of it or a review of the
# task follows), and whose default word does not hold on the ledger (default_holds over
# $withdrawals, default_events', and $own, own_projects' {projects, listed, app}, the team's own,
# the projects the reviewer App posts for beside them and the App; with $own null, as when the
# registry cannot be read, none holds).
def merge_ready_prs($withdrawals; $own):
  . as $events
  | task_prs as $prs
  | if phase != "awaiting-merge" then []
    else [$events | (queued_prs, trial_failed_prs, trial_rules_prs)[] | .url] as $queued
    | [$prs[] | select(pr_merged($events; $prs) | not) | select(.url | IN($queued[]) | not) | . as $pr
      | select($events | wants_word($pr; word_may_carry($pr; $withdrawals; $own)))
      | select($own != null and ($events | default_holds($pr; $withdrawals; $own)) | not)] end;

# Each open task's count of the other open tasks blocked on it, over by_task's answer: {"T<n>": n},
# counting each task whose standing blocked park of cause task (no launch went past it) is on it.
def blocked_on_counts:
  [to_entries[] | select(.value | is_open) | .key as $t
   | [.value | lifecycle | lifecycle_parks[] | select(.kind == "blocked" and .cause == "task" and (.passed | not))
      | .on | tostring | ascii_upcase | select(. != $t)] | unique[] | {on: ., task: $t}]
  | group_by(.on) | map({key: .[0].on, value: length}) | from_entries;

# What waits on Daniel, over every ledger event, each open task's in task number order: {items,
# withdrawn}. items, each with the key teamd's inbox numbers it by: the open asks ({key: "ask <task>
# <id> <the asked's ts>", kind: "ask", task, title, id, text (its first line), thread (the task's
# conversation's id when it was asked), message (the question's message id)}), then the PRs ready to
# merge ({key: "pr <url, its trailing slash dropped>", kind: "pr", task, title, url, head: the PR's
# latest logged head (pr_heads'), null when none}), as merge_ready_prs has them over $own
# (own_projects' {projects, listed, app}, or null), then the interviews under way ({key: "interview
# <task> <thread>", kind: "interview", task, title, thread}, and topic: true for a topic's, its
# thread while the topic is open, which holds no task), none whose walk is on in that thread, which
# the walks list, then the walks under way ({key: "walk <task> <its start's ts>", kind: "walk",
# task, title, thread (the thread it runs in, or null)}); each also with since, when it began (the
# asked's ts, the PR's first pr event's, the latest interview-conversation's, the walk's start's),
# and unblocks, what its answer unblocks, {tasks, tickets, prs}:
# while the item holds its task (an ask no launch went past, a PR ready to merge, an interview or a
# walk under way), tasks is 1 for it and 1 for each other open task blocked on it
# (blocked_on_counts) and tickets its ready tickets, 0 until with_tickets gives the count, else both
# are 0, as for a topic, which holds no task; prs is 1 for a PR ready to merge and for an ask whose
# text names one of its task's PRs not merged, else 0. withdrawn: the withdrawals of the default
# merge word that stand (default_withdrawals), in ledger order, each {task, scope, ts, message,
# channel}, the door references of its message and channel, or for a trip of the circuit breaker
# {task, scope, ts, url, revert}.
def inbox_items($own):
  default_events as $withdrawals
  | ($withdrawals | default_withdrawals(task_projects)) as $withdrawn
  | by_task as $tasks
  | ($tasks | blocked_on_counts) as $blocked
  | [$tasks | to_entries[] | select(.value | is_open)
    | {task: .key, events: .value, title: (.value | map(select(.event == "opened")) | first | .title)}]
  | by_task_number
  | def unblocks($t; $holds; $prs):
      {tasks: (if $holds then 1 + ($blocked[$t] // 0) else 0 end), tickets: 0, prs: $prs};
    {items: ([.[] | . as $t | .events as $events
        | ($events | task_prs | map(select(pr_merged($events; $events | task_prs) | not) | .url | rtrimstr("/"))) as $open_prs
        | ($events | lifecycle.asks | map({key: (.i | tostring), value: .passed}) | from_entries) as $passed
        | $events | unsettled_asks[]
        | (.ask.text | tostring) as $text
        | {key: "ask \($t.task) \(.ask.id) \(.ask.ts)", kind: "ask", task: $t.task, title: $t.title, id: .ask.id,
           text: ($text | split("\n")[0]),
           thread: ([$events[:.k][] | select(.event == "conversation") | .conversation | door_id | strings] | last),
           message: (.ask.message | door_id | if . == null then null else tostring end),
           since: .ask.ts,
           unblocks: unblocks($t.task; $passed[.k | tostring] != true;
             if any($open_prs[]; . as $url | $text | contains($url)) then 1 else 0 end)}]
      + [.[] | . as $t | .events as $events | $events | merge_ready_prs($withdrawals; $own)[] | .url
        | rtrimstr("/") as $url
        | {key: "pr \($url)", kind: "pr", task: $t.task, title: $t.title, url: .,
           head: ($events | pr_heads($url) | last | .head),
           since: ([$events[] | select(.event == "pr" and (.url | strings | rtrimstr("/")) == $url) | .ts] | first),
           unblocks: unblocks($t.task; true; 1)}]
      + [.[] | select(.events | interview_under_way and (qc_walk.thread != "interview"))
        | (.events | map(select(.event == "interview-conversation")) | last) as $interview
        | ($interview.conversation | door_id | tostring) as $thread
        | (.events | is_topic) as $topic
        | {key: "interview \(.task) \($thread)", kind: "interview", task, title, thread: $thread}
          + (if $topic then {topic: true} else {} end)
          + {since: $interview.ts, unblocks: unblocks(.task; $topic | not; 0)}]
      + [.[] | (.events | qc_walk) as $walk | select($walk != null)
        | (if $walk.thread == "interview" then "interview-conversation" else "conversation" end) as $kind
        | {key: "walk \(.task) \($walk.since)", kind: "walk", task, title,
           thread: (.events | map(select(.event == $kind) | .conversation | door_id | strings) | last), since: $walk.since,
           unblocks: unblocks(.task; true; 0)}]),
     withdrawn: [$withdrawn[]
       | if .event == "merge-breaker-tripped" then {task, scope, ts, url, revert}
         else {task, scope, ts, message, channel} end]};

# What an item's answer unblocks, as one count: the sum of its unblocks.
def waiting_rank: [.unblocks // {} | .[] | numbers] | add // 0;

# The posted digest's form of waiting.md's lines (an array, its title first): each item's line
# without what its answer unblocks, or with $unblocks (the before the night slot's) without it only
# when it is " - unblocks 0"; then, when any item is there, the foot saying where an answer counts.
# team-digest draft prints these lines, as teamd's inbox_post's digest_waiting posts them for
# team inbox --post --assistant.
def digest_waiting($unblocks):
  def item: test("^- \\*\\*[0-9]+\\*\\* ");
  map(if item | not then .
      elif $unblocks then sub(" - unblocks 0$"; "")
      else sub(" - unblocks [0-9]+( \\([^()]*\\))?$"; "") end)
  | . + if any(.[]; item) then
      ["-# Answer by number in #coordinator, or in the linked thread; the four words count there, not here."]
    else [] end;

# inbox_items' answer with $tickets' ready count for each item's task ({"T<n>": n}, 0 when it has
# none) as the unblocks' tickets of each item that holds its task.
def with_tickets($tickets):
  .items |= map(if .unblocks.tasks > 0 then .unblocks.tickets = ($tickets[.task] // 0) else . end);

# bin/lib/inbox-rules' answer, over inbox_items' answer (with_tickets), its items ranked by what
# each answer unblocks (waiting_rank), the most first, ties oldest first, then its withdrawals, each
# {key, rule, item, task, text, link, since, unblocks, name}. text and link are the words of the
# item's line in waiting.md (in guild $guild, null when unknown), split at the link it shows in <>,
# without the number, what the answer unblocks or the line's "-# "; item is the request's id, and
# name the words team inbox --item prints for the item. A PR's text ends "ready to merge at <head7>"
# and its name "pr <task> <url> at <head7>", the first 7 characters of the head the list asks on, so
# a word binds to the head it showed (neither says it for a PR with no head).
def inbox_candidates($guild):
  def named: .task + if .title == null then "" else " \(.title | clip(80))" end;
  def zero: {tasks: 0, tickets: 0, prs: 0};
  [.items | sort_by([- waiting_rank, .since // "~"])[]
     | (if .kind == "pr" then "merge-ready" elif .kind == "interview" and .topic then "topic" else .kind end) as $rule
     | {key, rule: $rule,
        item: (if .kind == "ask" then "request/\(.task)/\(.id)/\(.since)"
          elif .kind == "pr" then "request/pr/\(.url | rtrimstr("/"))"
          elif .kind == "walk" then "request/walk/\(.task)/\(.since)"
          else "request/\($rule)/\(.task)/\(.thread)" end),
        task,
        text: (if .kind == "ask" then "\(.task) \(.id): \(.text | clip(150))"
          elif .kind == "pr" then "\(named): ready to merge" + (if .head == null then "" else " at \(.head[:7])" end)
          elif .kind == "walk" then "\(named): walk under way"
          else "\(named): \($rule) under way" end),
        link: (if .kind == "ask" then
            if .thread == null then null
            elif .message != null and $guild != null then "https://discord.com/channels/\($guild)/\(.thread)/\(.message)"
            else "#\(.thread)" end
          elif .kind == "pr" then .url
          elif .thread == null then null
          else "#\(.thread)" end),
        since, unblocks: (zero + .unblocks),
        name: (if .kind == "ask" then "ask \(.task) \(.id)"
          elif .kind == "pr" then "pr \(.task) \(.url)" + (if .head == null then "" else " at \(.head[:7])" end)
          elif .kind == "walk" then "walk \(.task)" + if .thread == null then "" else " \(.thread)" end
          else "\(.kind) \(.task) \(.thread)" end)}]
  + [.withdrawn[]
     | {key: "withdrawal \(.task) \(.ts)", rule: "withdrawal", item: null, task, since: .ts, unblocks: zero, name: null}
       + if .revert != null then
           {text: "Default merge word off for \(default_scope_text) since \(.ts): the circuit breaker, \(.revert[:7]) reverted",
            link: .url}
         else
           {text: ("Default merge word withdrawn for \(default_scope_text) since"
              + if $guild == null then " message \(.message | door_id) in" else "" end),
            link: (if $guild != null then "https://discord.com/channels/\($guild)/\(.channel | door_id)/\(.message | door_id)"
              else "#\(.channel | door_id)" end)}
         end];

# The following defs serve team-retro, over every ledger event as one array.

# The hours from one UTC time to another, to two decimals.
def hours($from; $to): (($to | fromdate) - ($from | fromdate)) / 3600 * 100 | round / 100;

# team-retro status's text form, one line, from its JSON.
def retro_status_text:
  (if .last == null then "" else " Last: \(.last.task), opened \(.last.opened), \(.last.status)." end) as $last
  | (if .running == null then "" else " Running \(.running)." end) as $running
  | if .schedule == null then "Retros are not scheduled." + $last + $running
    else "Retros every \(.schedule.every_hours)h since \(.schedule.since) (Discord \(.schedule.message | door_id))."
      + (if .last == null then " No retro yet." else $last end)
      + if .running != null then $running elif .due then " Due since \(.next)." else " Next due \(.next)." end
    end;

# The window of one of the tasks whose opened events, each with its place i, $opened lists in
# ledger order (retros, or bin/lib/architecture.jq's architecture_reviews), as {task, previous,
# since, until, start, end}, start and end being places in the ledger (end exclusive). For the task
# $task: after the opening of the last of them opened before it that ran (retro_ran), or from the
# first event, up to and including its own opening. For a dry run ($task null): after the opening
# of the latest that ran, up to now.
def opened_window($opened; $task):
  . as $events
  | [$opened[] | select(retro_ran($events))] as $ran
  | (if $task == null then {this: null, previous: ($ran | last)}
     else ($opened | map(.task == $task) | index(true)) as $k
       | $opened[$k] as $this
       | {this: $this, previous: ([$ran[] | select(.i < $this.i)] | last)} end) as $w
  | {task: $task, previous: $w.previous.task,
     since: ($w.previous.ts // $events[0].ts), until: ($w.this.ts // (now | todate)),
     start: (if $w.previous == null then 0 else $w.previous.i + 1 end),
     end: (if $w.this == null then length else $w.this.i + 1 end)};

# A retro's window: opened_window over the retros.
def retro_window($task): opened_window(retros; $task);

# Every span that parks a task, over one task's events (each with its place i) in ledger order:
# {task, kind, on, reason, start, from, end}, end being the event that clears it, or null, and from
# when it began: a park's since when it was logged after the fact, else its ts. waiting, paused and
# blocked clear at the next resumed or launch, held at the next resumed, asked at the event that
# settles it (settles), and every one at the task's closed.
def wait_spans:
  . as $events
  | range(length) as $k | $events[$k] as $s
  | {waiting: ["resumed", "launch"], paused: ["resumed", "launch"], blocked: ["resumed", "launch"], held: ["resumed"], asked: []}[$s.event | tostring] as $clears
  | select($clears != null)
  | {task: $s.task, kind: $s.event,
     on: (if $s.event == "waiting" then $s.on // "unknown" elif $s.event == "asked" then "Daniel" else $s.event end),
     reason: (if $s.event == "asked" then $s.text else $s.reason end),
     start: $s, from: (if $s.event != "asked" then $s.since // $s.ts else $s.ts end),
     end: (first($events[$k + 1:][] | select(.event == "closed" or (.event | IN($clears[]))
       or ($s.event == "asked" and settles($s)))) // null)};

# The hours covered by the union of the spans ({from, to}), overlapping spans counted once.
def wall_hours:
  map([(.from | fromdate), (.to | fromdate)]) | sort
  | reduce .[] as [$from, $to] ([];
      if . != [] and $from <= .[length - 1][1] then .[length - 1][1] = ([.[length - 1][1], $to] | max)
      else . + [[$from, $to]] end)
  | map(.[1] - .[0]) | add / 3600 * 100 | round / 100;

# Whether a blocked or failed reason says an action was refused.
def denial: (. // "") | tostring | test("denied|denies|refused|refuses|auto mode"; "i");

# Events grouped by task, the groups in the order of each task's first event.
def task_groups: group_by(.task) | sort_by(.[0].i);

# The changes earlier retros led to, for the window $w (retro_window's), over every event with its
# place i ($placed), each task's events by id ($tasks) naming its title: each retro-change placed
# before the window's end whose retro is not the window's own, as {retro, proposals, task, title,
# logged, state, landed, prs}. It ends at its own time when logged on its retro (records changed
# in place, landed, no PRs), else at its task's last closed placed before the window's end; prs are
# the task's merged events placed before the window's end, oldest first. state is landed (ended,
# landed at its own time or at the last of those merges), closed (its task closed with no merge)
# or open (not ended, with its PRs merged so far). Kept while open, and when it ended at or after
# the window's start, so a change that ended is listed, and judged, in the one window it ended in.
def retro_changes($w; $placed; $tasks):
  ($placed[:$w.end] | map(select(.event == "merged" or .event == "closed")) | group_by(.task)
    | map({key: .[0].task, value: .}) | from_entries) as $ends
  | [$placed[:$w.end][] | select(.event == "retro-change" and .retro != $w.task) | . as $c
    | ($ends[$c.task] // []) as $mine
    | (if $c.task == $c.retro then {end: $c, at: $c, prs: []}
       else [$mine[] | select(.event == "merged")] as $merges
         | ([$mine[] | select(.event == "closed")] | last) as $closed
         | {end: $closed, at: (if $closed == null then null else $merges | last end),
            prs: [$merges[] | {pr, url, ts}]} end) as $life
    | select($life.end == null or $life.end.i >= $w.start)
    | {retro: $c.retro, proposals: $c.proposals, task: $c.task,
       title: ($tasks[$c.task] | map(select(.event == "opened")) | first | .title),
       logged: $c.ts,
       state: (if $life.at != null then "landed" elif $life.end != null then "closed" else "open" end),
       landed: $life.at.ts, prs: $life.prs}];

# A question's or an asked's text, or for an ops session's question, which logs its length and
# never its text, a line saying so.
def question_text:
  .text // (.chars | if . != null then "(an ops question of \(.) characters, kept out of the ledger)" else null end);

# team-retro digest's JSON for the retro task $task (null for a dry run), the team home $team_home
# naming each task's record directory. Every section is in ledger order.
def retro_digest($task; $team_home):
  . as $events
  | retro_window($task) as $w
  | [to_entries[] | .value + {i: .key}] as $placed
  | $placed[$w.start:$w.end] as $in
  | ([$placed | task_groups[] | wait_spans | .end as $end
      | select(.start.i < $w.end and ($end == null or $end.i >= $w.start))
      | (.start.i < $w.start or .from < $w.since) as $clipped
      | ($end == null or $end.i >= $w.end) as $open
      | (if $clipped then $w.since else .from end) as $from
      | (if $open then $w.until else $end.ts end) as $to
      | {task, kind, on, reason, from: $from, to: $to, hours: hours($from; $to), open: $open, clipped: $clipped, i: .start.i}]
     | sort_by(.i) | map(del(.i))) as $spans
  | ($events | by_task) as $tasks
  | {schema: "team-retro-digest/1",
     window: ($w | {task, previous, since, until}
       + {events: ($in | length), kinds: ($in | group_by(.event) | map({key: (.[0].event | tostring), value: length}) | from_entries)}),
     blocks: [$in[] | select(.event == "blocked" or .event == "failed" or .event == "denied")
       | if .event == "denied" then {ts, task, kind: .event, reason: "\(.role) \(.what): \(.why)", denial: true}
         else {ts, task, kind: .event, reason, denial: (.reason | denial)} end],
     questions: [$in | map(select(.event == "question" or .event == "asked")) | task_groups[]
       | {task: .[0].task, repeated: (length >= 2),
          events: map({ts, kind: .event, text: question_text} + if .event == "asked" then {id} else {role} end)}],
     reviews: [$in | map(select(.event == "review")) | task_groups[]
       | . as $reviews
       | {task: .[0].task, reopened: any(range(length - 1); $reviews[.].verdict == "findings"),
          verdicts: map({ts, verdict, head})}],
     waits: {spans: $spans,
       totals: ($spans | group_by(.on | tostring | ascii_downcase)
         | map({on: .[0].on, hours: (map(.hours) | add * 100 | round / 100), wall_hours: wall_hours, spans: length})
         | sort_by(-.hours))},
     rewrites: [$in[] | select(.event == "history-rewritten" or .event == "gate-lane-cleared")
       | del(.i) | if .event == "history-rewritten" then del(.event) else . end],
     injections: [$in[] | select(.event == "injection") | del(.i, .event)],
     tasks: [$in | task_groups[] | .[0].task as $id | $tasks[$id] as $all
       | ($all | map(select(.event == "opened")) | first) as $opened
       | {task: $id, title: $opened.title, project: $opened.project, path: $opened.path, phase: ($all | phase),
          record: "\($team_home)/tasks/\($id)/",
          sessions: [.[] | select(.event == "launch") | {session, role, launched: .ts}]}],
     changes: retro_changes($w; $placed; $tasks)};

# team-retro digest's text form, one line per string, from its JSON: a heading per section and a
# line per item, uncut, for the retro to read.
def retro_digest_text:
  def plural($n; $word): "\($n) \($word)\(if $n == 1 then "" else "s" end)";
  def section($title; $count; $lines):
    if $lines == [] then "\($title): none" else "\($title) (\($count)):", ($lines[] | "  " + .) end;
  def section($title; $lines): section($title; $lines | length; $lines);
  .window as $w
  | "Window: \($w.since // "the start") to \($w.until), \(plural($w.events; "event")), "
    + (if $w.task == null then "dry run" else "retro \($w.task)" end) + ", previous retro \($w.previous // "none")",
  "  kinds: " + ($w.kinds | to_entries | map("\(.key) \(.value)") | if . == [] then "none" else join(", ") end),
  section("Blocks"; [.blocks[] | "\(.ts) \(.task) \(.kind)\(if .denial then ", denial" else "" end): \(.reason)"]),
  section("Questions"; .questions | length | plural(.; "task");
    [.questions[] | "\(.task)\(if .repeated then ", repeated" else "" end):",
      (.events[] | "  \(.ts) " + if .kind == "asked" then "asked \(.id)" else "question from \(.role)" end + ": \(.text)")]),
  section("Reviews"; .reviews | length | plural(.; "task");
    [.reviews[] | "\(.task)\(if .reopened then ", reopened" else "" end): "
      + (.verdicts | map("\(.verdict) \(.head | tostring | .[:7]) \(.ts)") | join(", "))]),
  section("Waits"; [.waits.spans[] | "\(.task) \(.kind) on \(.on), \(.from) to \(.to), \(.hours)h"
    + (if .clipped then ", clipped to the window's start" else "" end)
    + (if .open then ", open at the window's end" else "" end) + ": \(.reason)"]),
  section("Wait totals"; [.waits.totals[] | "\(.on): \(.hours)h over \(plural(.spans; "span")), \(.wall_hours)h wall-clock"]),
  section("Rewrites"; [.rewrites[] | "\(.ts) \(.task)\(if .branch then " \(.branch)" else "" end): "
    + (if .event == "gate-lane-cleared" then "gate lane cleared, its head " elif .old_head then "\(.old_head) -> " else "to " end)
    + "\(.head)" + (if .note then " (\(.note))" else "" end)]),
  section("Injections"; [.injections[] | "\(.ts) \(.task) \(.role) at \(.source): \(.text)"]),
  section("Tasks"; [.tasks[] | "\(.task) \([.project, .path, .phase] | map(select(. != null)) | join(" ")): \(.title // "untitled")"
    + "; record \(.record); sessions "
    + (.sessions | map("\(.role) \(.session)") | if . == [] then "none" else join(", ") end)]),
  section("Changes"; [.changes[] | "\(.task) (\(.title // "untitled")) for retro \(.retro)'s proposals \(.proposals | tojson): "
    + if .state == "open" then "open at the window's end"
        + if .prs == [] then "" else ", merged so far " + (.prs | map("PR \(.pr)" + if .url == null then "" else " \(.url)" end) | join(", ")) end
      elif .state == "closed" then "closed unmerged"
      elif .prs == [] then "landed \(.landed) in the records, no PR"
      else "landed \(.landed) by " + (.prs | map("PR \(.pr)" + if .url == null then "" else " \(.url)" end) | join(", ")) end]);
