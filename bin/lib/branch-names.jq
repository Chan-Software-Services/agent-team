# Names a task's workers could not use: a Bash deny rule of the settings they get (worker.json and
# their role's) refuses every call whose text it matches, so a branch or a queued file's name that
# one matches has its workers refused calls naming it. For team-open, which refuses such a name,
# and team-queue, which warns of such a queued file.

# The Bash deny rules a topic's sessions get ($topic true), or any other task's, of the settings
# files read as inputs (jq -n, settings/*.json as its arguments): worker.json's, and topic.json's
# for a topic or builder.json's, planner.json's and reviewer.json's for the rest. Each rule once,
# [{rule, file, parts}], parts being the literal text between the rule's wildcards: a * matches any
# text, and \* is a literal asterisk.
def deny_rules($topic):
  (["worker.json"] + if $topic then ["topic.json"] else ["builder.json", "planner.json", "reviewer.json"] end) as $files
  | reduce (inputs
    | (input_filename | sub(".*/"; "")) as $file
    | select(IN($file; $files[]))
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

# Commands a worker runs that name a branch, and the queued file called $name.
def naming_branch($branch): ["git push -u origin \($branch)", "git ls-remote origin refs/heads/\($branch)"];
def naming_file($name): ["cat tasks/queued/\($name).md"];

# The first of $rules that refuses a command of $named but not the one at its place in $plain,
# which holds plain words for the names (a rule refusing that one too would refuse the command
# whatever it named), or null.
def first_refusing($rules; $named; $plain):
  first($rules[]
    | . as $rule
    | select(any(range($named | length);
        . as $i | ($rule | rule_matches($named[$i])) and ($rule | rule_matches($plain[$i]) | not)))
  ) // null;

# The first of $rules that refuses a read of the queued file called $name, or null.
def refusing_file($rules; $name): first_refusing($rules; naming_file($name); naming_file("F"));

# The first of $rules that refuses a command naming the slug's branch, or a queued file called by
# the slug, or null.
def refusing_slug($rules; $type; $task; $slug):
  first_refusing($rules; naming_branch(branch_name($type; $task; $slug)) + naming_file($slug);
    naming_branch("B") + naming_file("F"));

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

# The advice to rename the queued file called $name, with the name it can take when there is one.
def rename_advice($rules; $type; $task; $name):
  "rename it" + (suggested_slug($rules; $type; $task; $name) | if . == null then "" else ", such as to \(.).md" end);

# The slug team-open --queued takes from the queued file $file: its name less .md, cut to 40
# characters at its last "-" within them, or at 40 when a "-" follows them.
def queued_slug($file):
  ($file | rtrimstr(".md")) as $name
  | if ($name | length) <= 40 then $name
    elif $name[40:41] == "-" then $name[:40]
    else $name[:40] | sub("-[^-]*$"; "")
    end;
