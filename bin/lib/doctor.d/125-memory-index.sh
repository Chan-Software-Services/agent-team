# memory index  Each memory/*/MEMORY.md of the team home, as `team memory check --json` reads it:
#               against Claude Code's load cap and the headroom kept below it, each memory file
#               reached by a link line of the index or of a topic note it links, each link to a file
#               that is there, each index line whole, and each topic note within the bytes Claude
#               Code's recall shows. Every limit in its text is the answer's `limits`, and the
#               check holds none of its own. Warns, never fails, so the load check and team-resume
#               go on, with a reason and a fix for each finding; passes, naming the fullest index,
#               when there is none; passes when there is no index; warns naming a directory or an
#               index it cannot read, a team that cannot run (the fix is the teamd line's), and
#               with no team home. Never prints a memory's text.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err and first_error, the doctor's

memory_commas='def commas: tostring | until(test("^[0-9]{4}") | not; sub("(?<a>[0-9])(?<b>[0-9]{3})(?<c>(,|$))"; "\(.a),\(.b)\(.c)"));'
memory_cli_fix="build the team binary (team-doctor's teamd line), then run team-doctor again"
if [[ -z $TEAM_HOME || ! -d $TEAM_HOME ]]; then
  report "memory index" WARN "no team home to read the memory indexes from (the team home line)" \
    "the team home line's fix, then run team-doctor again"
elif ! memory_cli=$(team_cli_path 2>"$err"); then
  report "memory index" WARN "team memory check cannot run: $(first_error)" "$memory_cli_fix"
else
  memory_status=0
  memory_answer=$(TEAM_HOME=$TEAM_HOME TEAM_LIB=$TEAM_LIB "$memory_cli" memory check --json 2>"$err" </dev/null) || memory_status=$?
  if ((memory_status > 1)) || ! jq -e '(.limits | type == "object") and (.projects | type == "array")' <<<"$memory_answer" >/dev/null 2>&1; then
    memory_why=$(first_error)
    [[ -n $memory_why ]] || memory_why="it exited $memory_status with no answer"
    memory_fix=$memory_cli_fix
    ((memory_status != 75)) || memory_fix="make what it names readable, then run team-doctor again"
    report "memory index" WARN "team memory check did not answer: $memory_why" "$memory_fix"
  else
    memory_view=$(jq -c "$memory_commas"'
      def uniq: reduce .[] as $x ([]; if index([$x]) then . else . + [$x] end);
      def noun($n; $word): "\($n | commas) \($word)\(if $n == 1 then "" else "s" end)";
      def counts: "\(noun(.lines; "line")) and \(.characters | commas) characters";
      def names: if length <= 3 then join(", ") else "\(.[:3] | join(", ")) and \(length - 3) more" end;
      def move($p): "move its lines into topic notes with team memory regroup \($p) --print-map, then --map";
      .limits as $l
      | ("past Claude Code'\''s load cap of \($l.lines | commas) lines or \($l.characters | commas) characters") as $cap
      | [.projects[] | . as $p | ($p.unread) as $unread | $p.index as $i
         | (if $i == null then empty
            elif $i.past_cap then
              {cap: true, fix: move($p.project),
               reason: "\($p.project)'\''s MEMORY.md is \($i | counts), @CAP@, so its sessions load \(if $i.kept == 0 then "part of line 1 and the cut falls inside it" elif $i.kept == 1 then "line 1 and the cut falls at line 2" else "lines 1 to \($i.kept) and the cut falls at line \($i.kept + 1)" end)"}
            elif $i.past_headroom then
              {fix: move($p.project),
               reason: "\($p.project)'\''s MEMORY.md is \($i | counts), past the headroom of \($l.headroom_lines | commas) lines or \($l.headroom_characters | commas) characters"}
            else empty end),
           (if $i == null then empty else $p.unreachable - $unread | select(length > 0)
              | {reason: "\($p.project) has \(noun(length; "memory file")) no index line reaches: \(names)",
                 fix: "list each in a topic note or MEMORY.md with team memory regroup \($p.project)"} end),
           ($p.missing[] | {reason: "\($p.project)'\''s \(.file) links \(.link), which is missing", fix: "remove the line or restore the file"}),
           ($p.broken[] | {reason: "\($p.project)'\''s \(.file) line \(.line) is an index line with no whole link",
                           fix: "rebuild it with team memory regroup \($p.project) --print-map, then --map"}),
           ($p.large[] | {reason: "\($p.project)'\''s \(.file) is \(.bytes | commas) bytes, past the \($l.note_bytes | commas) bytes Claude Code'\''s recall shows",
                          fix: "split it into two topics with team memory regroup \($p.project)"})
        ] as $findings
      | (reduce $findings[] as $f ({seen: false, out: []};
          . as $s
          | if $f.cap then .out += [$f | .reason |= sub("@CAP@"; if $s.seen then "past it too" else $cap end)] | .seen = true
            else .out += [$f] end) | .out) as $words
      | [.projects[] | select(.index != null)
         | {project, counts: (.index | counts), fill: ([.index.lines / $l.lines, .index.characters / $l.characters] | max)}] as $indexes
      | {reasons: [$words[].reason], fixes: ([$words[].fix] | uniq),
         unread: [.projects[] | . as $p | $p.unread[] | "memory/\($p.project)/\(.)"],
         count: (.projects | length),
         fullest: (reduce $indexes[] as $x (null; if . == null or $x.fill > .fill then $x else . end)),
         lines: ($l.lines | commas), characters: ($l.characters | commas)}
    ' <<<"$memory_answer")
    mapfile -t memory_reasons < <(jq -r '.reasons[]' <<<"$memory_view")
    mapfile -t memory_fix_texts < <(jq -r '.fixes[]' <<<"$memory_view")
    mapfile -t memory_unread < <(jq -r '.unread[]' <<<"$memory_view")
    if ((${#memory_unread[@]})); then
      memory_unread_list=$(printf '%s and ' "${memory_unread[@]}")
      memory_reasons+=("${memory_unread_list% and } cannot be read")
      memory_fix_texts+=("make ${memory_unread_list% and } readable, then run team-doctor again")
    fi
    if ((${#memory_reasons[@]})); then
      memory_reason=$(printf '%s; ' "${memory_reasons[@]}")
      memory_fix=$(printf '%s; ' "${memory_fix_texts[@]}")
      report "memory index" WARN "${memory_reason%; }" "${memory_fix%; }"
    elif [[ $(jq -r '.count' <<<"$memory_view") == 0 ]]; then
      report "memory index" PASS "the team home has no memory/*/MEMORY.md, so no index to load"
    else
      memory_count=$(jq -r '.count' <<<"$memory_view")
      memory_fullest=$(jq -r '.fullest.project' <<<"$memory_view")
      memory_counts=$(jq -r '.fullest.counts' <<<"$memory_view")
      memory_cap=$(jq -r '"load cap of \(.lines) lines and \(.characters) characters"' <<<"$memory_view")
      if ((memory_count > 1)); then
        report "memory index" PASS "$memory_count memory indexes, each within Claude Code's $memory_cap; the fullest, $memory_fullest's, is $memory_counts"
      else
        report "memory index" PASS "1 memory index, within Claude Code's $memory_cap; $memory_fullest's is $memory_counts"
      fi
    fi
  fi
fi
