# Whether a test command runs a whole test file or more, by the data of bin/lib/test-names.json,
# for team-heavy test:
#   {schema: "test-names/1", wrappers: [[<word>]], runners: [<row>], not_judged: {<command>: <why>}}
# A wrapper is the words that stand before a runner and are passed over, with the options after
# them. A row is one runner: {words, name_options, value_options, optional_value_options,
# no_test_options, plain_word_names, path_mark, example}. Its words are the command's first, the
# first also as the end of a path, with options between them; name_options pick tests by name;
# value_options take the next word, and optional_value_options take it unless it is an option;
# no_test_options run no test; a plain word names a test with plain_word_names, or when it matches
# the regex path_mark; example is how the refusal says to name one. The first row that matches
# judges; a command no row matches is not judged, and not_judged says why some are not.
# The judgement errs towards letting a run through.

def text: type == "string" and . != "";
def texts: type == "array" and all(.[]; text);
def some_texts: texts and length > 0;

def keys_are($wanted): type == "object" and keys == ($wanted | sort);

def row_ok:
  keys_are(["words", "name_options", "value_options", "optional_value_options", "no_test_options", "plain_word_names",
    "path_mark", "example"])
  and (.words | some_texts)
  and all(.name_options, .value_options, .optional_value_options, .no_test_options; texts)
  and (.plain_word_names | type == "boolean")
  # A path_mark that is no regex fails here.
  and (.path_mark == null or (.path_mark | text and ((. as $mark | "" | test($mark)) | true)))
  and (.example | text);

# The data, or an error that says what is wrong with it.
def checked:
  def wrong($what): error("test-names.json: \($what)");
  if (keys_are(["schema", "wrappers", "runners", "not_judged"]) | not) then
    wrong("must hold schema, wrappers, runners and not_judged alone")
  elif .schema != "test-names/1" then wrong("schema is not test-names/1")
  elif (.wrappers | type == "array" and all(.[]; some_texts) | not) then wrong("wrappers is not a list of word lists")
  elif (.runners | type == "array" and length > 0 | not) then wrong("runners is not a list of rows")
  elif (.not_judged | type == "object" and all(.[]; text) | not) then wrong("not_judged is not commands with reasons")
  else
    ([.runners | to_entries[] | select(.value | row_ok | not) | .key + 1] | first) as $bad
    | if $bad then wrong("row \($bad) of runners has not the shape of a row") else . end
  end;

# Whether the word is the name, or a path that ends with it.
def names_program($name): . == $name or endswith("/" + $name);

def past_options: if (.[0] // "" | startswith("-")) then .[1:] | past_options else . end;

# The words with each leading wrapper and its options passed over.
def unwrapped($wrappers):
  . as $words
  | [$wrappers[]
    | . as $wrapper
    | select(($words | length) >= ($wrapper | length) and ($words[0] | names_program($wrapper[0]))
      and $words[1:$wrapper | length] == $wrapper[1:])] as $found
  | if $found == [] then $words else .[$found[0] | length:] | past_options | unwrapped($wrappers) end;

# How many of the words after the option <word> are its value, <next> being the one after it.
def value_words($row; $next):
  if IN($row.value_options[]) or (IN($row.optional_value_options[]) and ($next // "" | startswith("-") | not))
  then 1 else 0 end;

# The places the row's words stand at in the command, or null.
def places($row):
  . as $words
  | if ($words | length) == 0 or ($words[0] | names_program($row.words[0]) | not) then null
    else
      reduce $row.words[1:][] as $wanted ({at: [0], next: 1};
        if . == null then null
        else
          (.next | until($words[.] == $wanted or ($words[.] // "" | test("^[-+]") | not);
            . + 1 + ($words[. + 1] as $next | $words[.] | value_words($row; $next)))) as $place
          | if $words[$place] == $wanted then {at: (.at + [$place]), next: ($place + 1)} else null end
        end)
      | if . == null then null else .at end
    end;

# Whether the word is an option that picks tests by name: as written, with =<value>, or for a
# one-letter option with its value on it or bundled behind other letters.
def picks($row):
  . as $word
  | any($row.name_options[];
      . as $option
      | $word == $option or ($word | startswith($option + "="))
      or (($option | test("^-[A-Za-z]$")) and ($word | test("^-[A-Za-z]*" + $option[1:]))));

# The files of a run that names no test, or null when it names one or runs none. The row's words
# stand at $at.
def whole_files($row; $at):
  . as $words
  | {next: 1, files: [], named: false}
  | until(.named or .next >= ($words | length);
      .next as $place
      | $words[$place] as $word
      | .next += 1
      | if IN($place; $at[]) then .
        elif IN($word; $row.no_test_options[]) then .named = true
        elif ($word | value_words($row; $words[$place + 1])) == 1 then .next += 1
        elif ($word | picks($row)) then .named = true
        elif ($word | test("^[-+]")) then .
        elif $row.plain_word_names or ($row.path_mark != null and ($word | test($row.path_mark))) then .named = true
        else .files += [$word]
        end)
  | if .named then null else .files end;

def listed: if length > 3 then "\(.[0]) and \(length - 1) more" else join(", ") end;

# The refusal of the command <words>, or nothing for one that is let through.
def whole_run($words):
  checked
  | . as $data
  | ($words | unwrapped($data.wrappers)) as $command
  | [$data.runners[] | . as $row | ($command | places($row)) as $at | select($at != null) | {$row, $at}] as $found
  | if $found == [] then empty
    else
      $found[0] as {$row, $at}
      | ($command | whole_files($row; $at)) as $files
      | if $files == null then empty
        else
          "this runs every test "
          + (if $files == [] then "\($row.words | join(" ")) finds" else "of \($files | listed)" end)
          + ": name the ones your change reaches, for example \($row.example); for the whole file run: team-heavy test --whole-file \"<why>\" -- <command>"
        end
    end;
