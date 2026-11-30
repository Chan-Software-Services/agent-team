# Names a task's workers could not use: a Bash deny rule of the settings they get (settings/*.json,
# worker.json and each role's) refuses every call whose text it matches, so a branch or a queued
# file's name that one matches has its workers refused each call naming it. For team-open, which
# refuses such a branch, and team-queue, which warns of such a queued file.

# The Bash deny rules of the settings files read as inputs (jq -n, the files as its arguments),
# each rule once, [{rule, file, parts}], parts being the literal text between the rule's wildcards:
# a * matches any text, and \* is a literal asterisk.
def deny_rules:
  reduce (inputs
    | ("settings/" + (input_filename | sub(".*/"; ""))) as $file
    | .permissions.deny // [] | .[] | select(startswith("Bash(") and endswith(")"))
    | {rule: ., $file, parts: (.[5:-1] | gsub("\\\\[*]"; "\u0001") | split("*") | map(gsub("\u0001"; "*")))}) as $new
    ([]; if any(.[]; .rule == $new.rule) then . else . + [$new] end);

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

# Commands a worker runs that name its branch, and the queued file called $name.
def naming($branch; $name):
  ["git push -u origin \($branch)", "git ls-remote origin refs/heads/\($branch)", "cat tasks/queued/\($name).md"];

# The first of $rules that refuses one of naming's commands for the branch and the name, but not
# the same command with a plain word in their place (which it would refuse whatever they were
# called), or null.
def refusing($rules; $branch; $name):
  naming($branch; $name) as $named
  | naming("B"; "F") as $plain
  | first($rules[]
      | . as $rule
      | select(any(range($named | length);
          . as $i | ($rule | rule_matches($named[$i])) and ($rule | rule_matches($plain[$i]) | not)))
    ) // null;

# $slug less the literal text of each rule that refuses it on a $type branch, its hyphens tidied,
# until none does; null when that leaves nothing, or a rule refuses it for text it does not hold.
def suggested_slug($rules; $type; $slug):
  refusing($rules; "\($type)/T<n>-\($slug)"; $slug) as $rule
  | if $rule == null then $slug
    else ([$rule.parts[] | select(. as $part | $part != "" and ($slug | contains($part)))] | max_by(length)) as $word
    | if $word == null then null
      else ($slug | split($word) | join("-") | split("-") | map(select(. != "")) | join("-")) as $less
      | if $less == "" or $less == $slug then null else suggested_slug($rules; $type; $less) end
      end
    end;

# The slug team-open --queued takes from the queued file $file: its name less .md, cut to 40
# characters at its last "-" within them, or at 40 when a "-" follows them.
def queued_slug($file):
  ($file | rtrimstr(".md")) as $name
  | if ($name | length) <= 40 then $name
    elif $name[40:41] == "-" then $name[:40]
    else $name[:40] | sub("-[^-]*$"; "")
    end;
