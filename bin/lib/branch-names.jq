# Names a task's workers could not use: a Bash deny rule of the settings they get (worker.json and
# their role's) refuses every call whose text it matches, so a branch that one matches has its
# workers refused calls naming it. For team-open, which refuses such a branch, and team queue list,
# which warns of a proposal whose branch would be one.

# The Bash deny rules a topic's sessions get ($topic true), or any other task's, of the settings
# files read as inputs (jq -n, settings/*.json as its arguments): worker.json's, and topic.json's
# for a topic or every other file's for the rest. Each rule once, [{rule, file, parts}], parts
# being the literal text between the rule's wildcards: a * matches any text, and \* is a literal
# asterisk.
def deny_rules($topic):
  reduce (inputs
    | (input_filename | sub(".*/"; "")) as $file
    | select($file == "worker.json" or (($file == "topic.json") == $topic))
    | .permissions.deny // [] | .[] | select(startswith("Bash(") and endswith(")"))
    | {rule: ., file: "settings/\($file)",
        parts: (.[5:-1] | gsub("\\\\[*]"; "\u0001") | split("*") | map(gsub("\u0001"; "*")))}) as $new
    ([]; if any(.[]; .rule == $new.rule) then . else . + [$new] end);

# A rule of deny_rules as a message names it.
def rule_label: "the worker deny rule \(.rule) (\(.file))";

# Whether $text is $parts in order with any text between each two, from its start to its end.
def parts_match($parts; $text):
  if ($parts | length) == 1 then $text == $parts[0]
  else ($text | startswith($parts[0]))
    and (reduce ($parts[1:-1][] | select(. != "")) as $part ($text[($parts[0] | length):];
        if . == null then null
        else index($part) as $at | if $at == null then null else .[$at + ($part | length):] end
        end)
      | . != null and endswith($parts[-1]))
  end;

# Whether the rule of deny_rules matches $text as Claude Code does, which also lets a rule whose
# one * ends it after a space match the text before that space.
def rule_matches($text):
  .parts as $parts
  | parts_match($parts; $text)
    or (($parts | length) == 2 and $parts[1] == "" and ($parts[0] | endswith(" ")) and $text == $parts[0][:-1]);

# The branch of a task's slug, $task being its number, or "T<n>" while none is claimed.
def branch_name($type; $task; $slug): "\($type)/\($task)-\($slug)";

# Commands a worker runs that name a branch.
def naming_branch($branch): ["git push -u origin \($branch)", "git ls-remote origin refs/heads/\($branch)"];

# The first of $rules that refuses a command of $named but not the one at its place in $plain,
# which holds plain words for the names (a rule refusing that one too would refuse the command
# whatever it named), or null.
def first_refusing($rules; $named; $plain):
  first($rules[]
    | . as $rule
    | select(any(range($named | length);
        . as $i | ($rule | rule_matches($named[$i])) and ($rule | rule_matches($plain[$i]) | not)))
  ) // null;

# The first of $rules that refuses a command naming the slug's branch, or null.
def refusing_slug($rules; $type; $task; $slug):
  first_refusing($rules; naming_branch(branch_name($type; $task; $slug)); naming_branch("B"));

# $slug less the literal text of each rule that refuses it, its hyphens tidied, until none does;
# null when that leaves nothing, or a rule refuses it for text it does not hold.
def suggested_slug($rules; $type; $task; $slug):
  refusing_slug($rules; $type; $task; $slug) as $rule
  | if $rule == null then $slug
    else ([$rule.parts[] | select(. as $part | $part != "" and ($slug | contains($part)))] | max_by(length)) as $word
    | if $word == null then null
      else ($slug | split($word) | join("-") | split("-") | map(select(. != "")) | join("-")) as $trimmed
      | if $trimmed == "" or $trimmed == $slug then null else suggested_slug($rules; $type; $task; $trimmed) end
      end
    end;

# The slug team-open --queued takes from the proposal $id: the id, cut to 40 characters at its last
# "-" within them, or at 40 when a "-" follows them.
def proposal_slug($id):
  $id as $name
  | if ($name | length) <= 40 then $name
    elif $name[40:41] == "-" then $name[:40]
    else $name[:40] | sub("-[^-]*$"; "")
    end;

# The path and branch type team-open --queued gives a queued proposal of size $size that carries the
# path $path ("" for none): the path it carries, else the size's, small for S and feature above.
def queued_task($size; $path):
  {"feature": {path: "feature", type: "feat"}, "bug": {path: "bug", type: "fix"},
   "small": {path: "small", type: "fix"}, "research": {path: "research", type: "research"}}[$path]
  // if $size == "S" then {path: "small", type: "fix"} else {path: "feature", type: "feat"} end;
