#!/usr/bin/env bats
# docs/rust-core.md held to its own rules ("How it is kept"): no retired name, an _Avoid_ entry of
# CONTEXT.md, outside that file's _Avoid_ lines and the doc's decisions index, each decision of its
# index cited once in the section it lands in, or listed by the ADR it lands in, each port in the
# template's seven parts, each step needing earlier steps only, its Done by cell - or a task id.
# Each check reads a doc's path, and the retired names' check reads the glossary's too; each prints
# one line per problem, as "<line>: <reason>" ("<file's name>:<line>: <reason>" for the retired
# names), or nothing; it runs on the real files and on printf fixtures of each problem.
load helpers/common

doc=$REPO_ROOT/docs/rust-core.md
context=$REPO_ROOT/CONTEXT.md

# The table between the doc <doc>'s pair of markers named <name> ("<!-- data: <name> -->" and
# "<!-- /data: <name> -->", each alone on its line): its header row and each data row, the rule
# row left out, one per line as "<line><tab><row>", then "<line>: <reason>" for a marker of that
# name with no partner or a name used again, and "0: <reason>" when the doc has no marker of that
# name at all. Only the first pair's rows are printed, and only once it closes: data_rows <doc> <name>
data_rows() {
  awk -v name="$2" '
    BEGIN { open_tag = "<!-- data: " name " -->"; close_tag = "<!-- /data: " name " -->" }
    $0 == open_tag {
      if (pending) problem[++n] = pending ": the marker <!-- data: " name " --> has no closing marker"
      if (first) problem[++n] = NR ": the marker name " name " is used again, first on line " first
      else { first = NR; inside = 1 }
      pending = NR
      next
    }
    $0 == close_tag {
      if (!pending) { problem[++n] = NR ": the marker <!-- /data: " name " --> has no opening marker"; next }
      if (inside) { for (i = 1; i <= rows; i++) print row[i]; inside = 0 }
      pending = 0
      next
    }
    inside && /^\|/ && !/^\|( *:?-+:? *\|)+ *$/ { row[++rows] = NR "\t" $0 }
    END {
      if (pending) problem[++n] = pending ": the marker <!-- data: " name " --> has no closing marker"
      if (!first && !n) problem[++n] = "0: no table sits between markers named " name
      for (i = 1; i <= n; i++) print problem[i]
    }' "$1"
}

# The awk functions a check over data_rows' output shares. read_row(s) passes a problem line
# through and returns 0; the header row maps each column's name to its index in col[] and names
# each of the columns the check's variable want lists ("A|B") that the table lacks, after which
# every row is passed over; a data row sets row_line and the trimmed cells in cell[] and returns 1.
TABLE_AWK='
function read_row(s,   tab, n, i, w, names) {
  if (s ~ /^[0-9]+: /) { print s; return 0 }
  tab = index(s, "\t")
  row_line = substr(s, 1, tab - 1)
  n = split(substr(s, tab + 1), cell, "|")
  for (i = 1; i <= n; i++) gsub(/^ +| +$/, "", cell[i])
  if (header_seen) return !broken
  header_seen = 1
  for (i = 1; i <= n; i++) col[cell[i]] = i
  w = split(want, names, "|")
  for (i = 1; i <= w; i++)
    if (!(names[i] in col)) { print row_line ": the table has no " names[i] " column"; broken = 1 }
  return 0
}'

# The retired names, each comma-separated entry of a line of the glossary <context> that begins
# "_Avoid_:", with its backticks dropped, and the lines that hold one as a fixed string in any case:
# those of the doc <doc> outside its decisions table, then those of <context> outside its "_Avoid_:"
# lines, each as "<file's name>:<line>: <name> is a retired name", or one line saying <context> is
# missing or has no "_Avoid_:" line: retired_name_lines <context> <doc>
retired_name_lines() {
  [[ -f $1 ]] || { printf '%s:0: no such glossary\n' "${1##*/}"; return; }
  awk '
    function name(path) { sub(/^.*\//, "", path); return path }
    FNR == 1 { pass++ }
    pass == 1 && /^_Avoid_:/ {
      k = split(substr($0, 9), entry, ",")
      for (i = 1; i <= k; i++) { term = entry[i]; gsub(/`/, "", term); gsub(/^ +| +$/, "", term); if (term != "") terms[++n] = term }
      next
    }
    pass == 1 { next }
    !n { print name(ARGV[1]) ":0: no line begins _Avoid_:, so no name is retired"; exit }
    pass == 2 && /^<!-- data: decisions -->$/ { skip = 1; next }
    pass == 2 && /^<!-- \/data: decisions -->$/ { skip = 0; next }
    pass == 2 && skip { next }
    pass == 3 && /^_Avoid_:/ { next }
    { text = tolower($0); for (i = 1; i <= n; i++) if (index(text, tolower(terms[i]))) print name(FILENAME) ":" FNR ": " terms[i] " is a retired name" }
  ' "$1" "$2" "$1"
}

# The problems of the doc <doc>'s decisions index against its text outside the index. An Id cell
# of several ids joined by ", " is a row for each. An id may be in one row; its "Lands in" cell
# is a link to a second-level heading's slug, an ADR's link "[ADR NNNN](adr/NNNN-slug.md)" or the
# word superseded; an id landing in a section is cited, as "(<id>)", exactly once, in that
# section; one landing in an ADR is listed in the sources of that file, beside the doc, and is
# cited nowhere, as one landing in decisions-index or superseded is; a superseded id is named in
# another row's Supersedes cell; and every citation is an id of the index: decision_lines <doc>
decision_lines() {
  awk -v want='Id|Supersedes|Lands in' -v doc_dir="$(dirname "$1")" "$TABLE_AWK"'
    function slug(s) { s = tolower(s); gsub(/[^a-z0-9 -]/, "", s); gsub(/ /, "-", s); return s }
    function out(line, reason) { print line ": " reason }
    # The sources of the ADR at <path>, beside the doc, read once: each entry of its frontmatter
    # line "sources: [...]" as a key of adr_source[path, entry]; 0 when the file cannot be read.
    function read_adr(path,   file, l, fm, k, i, e, entry) {
      if (path in adr_read) return adr_read[path]
      file = doc_dir "/" path
      adr_read[path] = 0
      while ((getline l < file) > 0) {
        adr_read[path] = 1
        if (l == "---") { if (++fm == 2) break; continue }
        if (fm != 1 || l !~ /^sources: \[.*\]$/) continue
        k = split(substr(l, 11, length(l) - 11), entry, ",")
        for (i = 1; i <= k; i++) { e = entry[i]; gsub(/^[ \t"]+|[ \t"]+$/, "", e); adr_source[path, e] = 1 }
      }
      close(file)
      return adr_read[path]
    }
    FILENAME == ARGV[1] {
      if (!read_row($0)) next
      rows++
      sup[rows] = cell[col["Supersedes"]]
      lands_cell = cell[col["Lands in"]]
      if (lands_cell == "superseded") where = "superseded"
      else if (lands_cell ~ /^\[[^]]*\]\(#[a-z0-9-]+\)$/) { where = lands_cell; sub(/^.*\(#/, "", where); sub(/\)$/, "", where) }
      else if (lands_cell ~ /^\[ADR [0-9][0-9][0-9][0-9]\]\(adr\/[0-9][0-9][0-9][0-9]-[a-z0-9-]+\.md\)$/ && substr(lands_cell, 6, 4) == substr(lands_cell, 16, 4)) {
        where = "adr"; adr_path = substr(lands_cell, 12, length(lands_cell) - 12); adr_number = substr(lands_cell, 6, 4)
      }
      else where = ""
      k = split(cell[col["Id"]], these, ", ")
      for (i = 1; i <= k; i++) {
        id = these[i]
        if (id in id_line) { out(row_line, id " is in two rows, first on line " id_line[id]); continue }
        ids[++nids] = id; id_line[id] = row_line; id_row[id] = rows; lands[id] = where
        if (where == "adr") { adr_of[id] = adr_path; adr_number_of[id] = adr_number }
        if (where == "") out(row_line, id " lands in neither a link to a section, an ADR\047s link nor superseded")
      }
      next
    }
    /^<!-- data: decisions -->$/ { skip = 1; next }
    /^<!-- \/data: decisions -->$/ { skip = 0; next }
    skip { next }
    /^## / { section = slug(substr($0, 4)); heading[section] = substr($0, 4); next }
    {
      s = $0
      while (match(s, /\((H|T)[0-9]+( [A-Za-z0-9-]+)?\)/)) {
        cites++; cite_id[cites] = substr(s, RSTART + 1, RLENGTH - 2); cite_line[cites] = FNR; cite_in[cites] = section
        s = substr(s, RSTART + RLENGTH)
      }
    }
    END {
      for (i = 1; i <= nids; i++) {
        id = ids[i]; w = lands[id]
        if (w == "adr") {
          if (!read_adr(adr_of[id])) out(id_line[id], id " lands in " adr_of[id] ", which does not exist")
          else if (!((adr_of[id], id) in adr_source)) out(id_line[id], id " lands in " adr_of[id] ", whose sources do not list it")
          continue
        }
        if (w != "" && w != "superseded" && !(w in heading)) { out(id_line[id], id " lands in #" w ", which is no second-level heading"); lands[id] = "" }
      }
      for (i = 1; i <= cites; i++) {
        id = cite_id[i]; w = lands[id]; line = cite_line[i]
        if (!(id in id_line)) { out(line, id " is cited, but no row of the decisions index has it"); continue }
        cited[id]++
        if (w == "") continue
        if (w == "superseded") { out(line, id " is cited, but it is superseded"); continue }
        if (w == "decisions-index") { out(line, id " is cited, but it lands in the decisions index"); continue }
        if (w == "adr") { out(line, id " is cited, but it lands in ADR " adr_number_of[id]); continue }
        if (cite_in[i] != w) {
          here = cite_in[i] == "" ? "the opening" : heading[cite_in[i]]
          out(line, id " is cited in " here ", but lands in " heading[w]); continue
        }
        if (id in cited_at) { out(line, id " is cited again, first on line " cited_at[id]); continue }
        cited_at[id] = line
      }
      for (i = 1; i <= nids; i++) {
        id = ids[i]; w = lands[id]
        if (w != "" && w != "superseded" && w != "decisions-index" && w != "adr" && !cited[id]) out(id_line[id], id " is cited nowhere, but lands in " heading[w])
        if (w != "superseded") continue
        named = 0
        for (r = 1; r <= rows; r++)
          if (r != id_row[id] && sup[r] ~ ("(^|[^A-Za-z0-9-])" id "([^A-Za-z0-9-]|$)")) named = 1
        if (!named) out(id_line[id], id " is superseded, but no other row supersedes it")
      }
    }
  ' <(data_rows "$1" decisions) "$1" | sort -t: -k1,1n -s
}

# The problems of the port subsections of the doc <doc>: under "## Ports and adapters", each
# "### " subsection but "The template" and "The API and its doors" holds the template's seven bold
# labels, each once, each at the start of a list item, in order: port_lines <doc>
port_lines() {
  awk '
    BEGIN {
      labels = split("Purpose|Operations|Adapters|The fake|The contract tests|The capabilities report|Known gaps", label, "|")
      for (i = 1; i <= labels; i++) order[label[i]] = i
    }
    function finish(   i) {
      if (port != "") for (i = 1; i <= labels; i++) if (!(label[i] in seen)) print port_line ": " port " has no " label[i]
      port = ""
    }
    /^## / { finish(); in_ports = ($0 == "## Ports and adapters"); if (in_ports) section_line = FNR; next }
    !in_ports { next }
    /^### / {
      finish()
      name = substr($0, 5)
      if (name != "The template" && name != "The API and its doors") { port = name; port_line = FNR; ports++; split("", seen); last = 0 }
      next
    }
    port != "" && match($0, /^ *[-*] \*\*[^*]+\*\*/) {
      l = substr($0, RSTART, RLENGTH); sub(/^ *[-*] \*\*/, "", l); sub(/\*\*$/, "", l)
      if (!(l in order)) next
      if (l in seen) { print FNR ": " port " has " l " again, first on line " seen[l]; next }
      seen[l] = FNR
      if (order[l] < last) print FNR ": " port " has " l " after " label[last]
      else last = order[l]
    }
    END {
      finish()
      if (!section_line) print "0: the doc has no Ports and adapters section"
      else if (!ports) print section_line ": Ports and adapters has no port subsection"
    }' "$1" | sort -t: -k1,1n -s
}

# The problems of the doc <doc>'s steps table: each Step cell a whole number, or one with a lower-case
# letter after it for a step split in parts ("8a"), rising, and a number's rows all lettered or none;
# each Needs cell "-" or steps joined by ", ", each a step number or a step's phase ("3's phase 1"),
# each step a step of the table, a whole number naming a split step as all its parts, and lower than
# its row's own; each Done by cell "-" or the task id T<n> whose close lands the step
# (bin/lib/architecture): step_lines <doc>
step_lines() {
  data_rows "$1" steps | awk -v want='Step|Needs|Done by' "$TABLE_AWK"'
    function key(id) { return (id + 0) * 100 + (id ~ /[a-z]$/ ? index("abcdefghijklmnopqrstuvwxyz", substr(id, length(id))) : 0) }
    read_row($0) {
      n++; line[n] = row_line; step[n] = cell[col["Step"]]; needs[n] = cell[col["Needs"]]; done_by[n] = cell[col["Done by"]]
      if (step[n] ~ /^[0-9]+[a-z]?$/) { known[step[n]] = 1; if (!((step[n] + 0) in top) || key(step[n]) > top[step[n] + 0]) top[step[n] + 0] = key(step[n]) }
    }
    END {
      prev = ""
      for (i = 1; i <= n; i++) {
        if (done_by[i] != "-" && done_by[i] !~ /^T[1-9][0-9]*$/) print line[i] ": step " step[i] " is done by " done_by[i] ", which is neither - nor a task id T<n>"
        if (step[i] !~ /^[0-9]+[a-z]?$/) { print line[i] ": step " step[i] " is not a whole number or a whole number with a lower-case letter"; continue }
        s = step[i]; own = key(s); num = s + 0
        if (s ~ /[a-z]$/) { if (num in bare) print line[i] ": step " num " has rows with and without a letter"; lettered[num] = 1 }
        else { if (num in lettered) print line[i] ": step " num " has rows with and without a letter"; bare[num] = 1 }
        if (prev != "" && own <= prevkey) print line[i] ": step " s " comes after step " prev
        prev = s; prevkey = own
        if (needs[i] == "-") continue
        if (needs[i] !~ /^[0-9]+[a-z]?(\047s phase [0-9]+)?(, [0-9]+[a-z]?(\047s phase [0-9]+)?)*$/) { print line[i] ": step " s " needs " needs[i] ", which is neither - nor steps joined by a comma"; continue }
        k = split(needs[i], need, ", ")
        for (j = 1; j <= k; j++) {
          m = need[j]; sub(/\047s phase [0-9]+$/, "", m)
          if (m ~ /^[0-9]+$/) { if (m + 0 == num) { print line[i] ": step " s " needs itself"; continue } nk = ((m + 0) in top) ? top[m + 0] : -1 }
          else { if (m == s) { print line[i] ": step " s " needs itself"; continue } nk = (m in known) ? key(m) : -1 }
          if (nk < 0) print line[i] ": step " s " needs step " m ", which is no step of the table"
          else if (nk > own) print line[i] ": step " s " needs step " m ", a later step"
        }
      }
    }' | sort -t: -k1,1n -s
}

@test "the real doc and glossary hold no retired name outside the doc's decisions table and the glossary's _Avoid_ lines" {
  assert_equal "$(retired_name_lines "$context" "$doc")" ""
}

@test "the real doc cites each decision of its index once, in the section it lands in" {
  assert_equal "$(decision_lines "$doc")" ""
}

@test "the real doc gives each port subsection the template's seven parts in order" {
  assert_equal "$(port_lines "$doc")" ""
}

@test "the real doc's steps rise, each needs earlier steps only and each is done by - or a task id" {
  assert_equal "$(step_lines "$doc")" ""
}

@test "a retired name read from the glossary's _Avoid_ lines is named in the doc outside its decisions table and in the glossary outside those lines" {
  printf '%s\n' '# Team' '' '## Language' '' '**Notice**:' 'An item that tells Daniel of a problem.' \
    '_Avoid_: `Notifier`' '' '**Seam**:' 'Where the core meets something outside it, unlike two seams.' \
    '_Avoid_: two seams, interface seam ,' '' '## Retired senses' '' '- A notifier sense.' \
    >"$BATS_TEST_TMPDIR/CONTEXT.md"
  printf '%s\n' '# Doc' '' '## Glossary' '' '<!-- data: retired-names -->' '' '| Retired | Use |' '| - | - |' \
    '| `Notifier` | a notice |' '' '<!-- /data: retired-names -->' '' \
    '## Ports' '' 'The NOTIFIER posts across the Two Seams.' 'An `interface seam` here.' '' '<!-- data: decisions -->' '' \
    '| Id | Says | Supersedes | Lands in |' '| - | - | - | - |' "| H1 | Drops the Notifier | H0's two seams | superseded |" \
    '' '<!-- /data: decisions -->' 'After it, two seams.' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(retired_name_lines "$BATS_TEST_TMPDIR/CONTEXT.md" "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' 'doc.md:9: Notifier is a retired name' 'doc.md:15: Notifier is a retired name' \
      'doc.md:15: two seams is a retired name' 'doc.md:16: interface seam is a retired name' \
      'doc.md:25: two seams is a retired name' 'CONTEXT.md:10: two seams is a retired name' \
      'CONTEXT.md:15: Notifier is a retired name'
  )"
}

@test "a glossary that is missing or has no _Avoid_ line is named, since it would retire no name" {
  printf '%s\n' '# Team' '' '## Language' '' '**Notice**:' 'An item. Avoid: Notifier' >"$BATS_TEST_TMPDIR/CONTEXT.md"
  printf '%s\n' '# Doc' '' 'The Notifier.' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(retired_name_lines "$BATS_TEST_TMPDIR/CONTEXT.md" "$BATS_TEST_TMPDIR/doc.md")" \
    'CONTEXT.md:0: no line begins _Avoid_:, so no name is retired'
  assert_equal "$(retired_name_lines "$BATS_TEST_TMPDIR/none/CONTEXT.md" "$BATS_TEST_TMPDIR/doc.md")" \
    'CONTEXT.md:0: no such glossary'
}

@test "a decision in two rows, landing nowhere, cited twice, elsewhere, nowhere or when it must not be, and a citation of no row are named" {
  printf '%s\n' '# Doc' '' 'Opening (H9).' '' '## What the core is' '' 'The core is (H1 a).' 'It runs (H2) and again (H2).' \
    'It holds (H3).' 'It reads (H5).' '' '## Authority' '' 'Daniel grants (H7).' '' '## Decisions index' '' \
    '<!-- data: decisions -->' '' '| Id | Says | Supersedes | Lands in |' '| - | - | - | - |' \
    '| H1 a | Not read as a citation (H99) | - | [What the core is](#what-the-core-is) |' \
    '| H2 | x | H7 | [What the core is](#what-the-core-is) |' '| H3, H6 | x | - | [Authority](#authority) |' \
    '| H1 a | x | - | [Authority](#authority) |' '| H5 | x | - | [Decisions index](#decisions-index) |' \
    '| H7 | x | - | superseded |' '| H8 | x | - | superseded |' '| H10 | x | H8x | [Open](#open) |' \
    '| H11 | x | - | Authority |' '' '<!-- /data: decisions -->' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(decision_lines "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' '3: H9 is cited, but no row of the decisions index has it' '8: H2 is cited again, first on line 8' \
      '9: H3 is cited in What the core is, but lands in Authority' '10: H5 is cited, but it lands in the decisions index' \
      '14: H7 is cited, but it is superseded' '24: H6 is cited nowhere, but lands in Authority' \
      '25: H1 a is in two rows, first on line 22' '28: H8 is superseded, but no other row supersedes it' \
      '29: H10 lands in #open, which is no second-level heading' \
      "30: H11 lands in neither a link to a section, an ADR's link nor superseded"
  )"
}

@test "a decision landing in an ADR's link whose file is missing, whose sources do not list it, or that the doc cites, is named" {
  mkdir -p "$BATS_TEST_TMPDIR/docs/adr"
  printf '%s\n' '---' 'layer: implementation' 'kind: adr' 'describes: [bin/x]' 'verified: 2026-12-03' \
    'sources: [H1, "H4", H6 Q1, T2]' 'status: accepted' '---' '' '# One' '' 'Not a source here: H3.' \
    >"$BATS_TEST_TMPDIR/docs/adr/0001-one.md"
  printf '%s\n' '# One' '' 'No frontmatter: H7.' >"$BATS_TEST_TMPDIR/docs/adr/0002-two.md"
  printf '%s\n' '# Doc' '' '## Authority' '' 'Daniel grants (H4).' '' '## Decisions index' '' '<!-- data: decisions -->' '' \
    '| Id | Says | Supersedes | Lands in |' '| - | - | - | - |' '| H1 | x | - | [ADR 0001](adr/0001-one.md) |' \
    '| H2 | x | - | [ADR 0009](adr/0009-gone.md) |' '| H3 | x | - | [ADR 0001](adr/0001-one.md) |' \
    '| H4 | x | - | [ADR 0001](adr/0001-one.md) |' '| H5 | x | - | [ADR 0003](adr/0001-one.md) |' \
    '| H6 Q1 | x | - | [ADR 0001](adr/0001-one.md) |' '| H6 | x | - | [ADR 0001](adr/0001-one.md) |' \
    '| H7 | x | - | [ADR 0002](adr/0002-two.md) |' '| H8 | x | - | [ADR 0001](docs/adr/0001-one.md) |' '' \
    '<!-- /data: decisions -->' >"$BATS_TEST_TMPDIR/docs/doc.md"
  assert_equal "$(decision_lines "$BATS_TEST_TMPDIR/docs/doc.md")" "$(
    printf '%s\n' "5: H4 is cited, but it lands in ADR 0001" '14: H2 lands in adr/0009-gone.md, which does not exist' \
      '15: H3 lands in adr/0001-one.md, whose sources do not list it' \
      "17: H5 lands in neither a link to a section, an ADR's link nor superseded" \
      '19: H6 lands in adr/0001-one.md, whose sources do not list it' \
      '20: H7 lands in adr/0002-two.md, whose sources do not list it' \
      "21: H8 lands in neither a link to a section, an ADR's link nor superseded"
  )"
}

@test "a port subsection missing a label, doubling one or holding two out of order, and a doc with no port subsection, are named" {
  printf '%s\n' '# Doc' '' '## Ports and adapters' '' '### The template' '' '- **Purpose**: not a port.' '' \
    '### Platform' '' '- **Purpose**: p.' '- **Operations**: o.' '- **Adapters**: a.' '- **The fake**: f.' \
    '- **The contract tests**: c.' '- **The capabilities report**: r.' '' '### Vcs' '' '- **Purpose**: p.' \
    '- **Adapters**: a.' '- **Operations**: o.' '- **The fake**: f.' '- **The fake**: f again.' \
    '- **The contract tests**: c.' '- **The capabilities report**: r.' '- **Known gaps**: g.' '' \
    '### The API and its doors' '' 'No labels here.' '' '## Crates' '' '### Elsewhere' '' '- **Purpose**: not a port.' \
    >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(port_lines "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' '9: Platform has no Known gaps' '22: Vcs has Operations after Adapters' \
      '24: Vcs has The fake again, first on line 23'
  )"
  printf '%s\n' '# Doc' '' '## Ports and adapters' '' '### The template' '' '### The API and its doors' \
    >"$BATS_TEST_TMPDIR/none.md"
  assert_equal "$(port_lines "$BATS_TEST_TMPDIR/none.md")" '3: Ports and adapters has no port subsection'
  printf '%s\n' '# Doc' '' '## Crates' >"$BATS_TEST_TMPDIR/no-section.md"
  assert_equal "$(port_lines "$BATS_TEST_TMPDIR/no-section.md")" '0: the doc has no Ports and adapters section'
}

@test "a step that needs itself, a later step or one not in the table, and steps out of order, are named" {
  printf '%s\n' '## The order of work' '' '<!-- data: steps -->' '' '| Step | What | Needs | Ends when | Done by |' \
    '| - | - | - | - | - |' '| 0 | a | - | x | T359 |' '| 1 | b | 1 | x | - |' "| 3 | c | 4's phase 1 | x | - |" '| 2 | d | 0, 9 | x | - |' \
    '| 4 | e | 0 and 1 | x | - |' '| x | f | - | x | - |' '' '<!-- /data: steps -->' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' '8: step 1 needs itself' '9: step 3 needs step 4, a later step' '10: step 2 comes after step 3' \
      '10: step 2 needs step 9, which is no step of the table' \
      '11: step 4 needs 0 and 1, which is neither - nor steps joined by a comma' '12: step x is not a whole number or a whole number with a lower-case letter'
  )"
}

@test "a step split in lettered parts rises by letter, and a part needs the earlier parts only" {
  printf '%s\n' '<!-- data: steps -->' '| Step | What | Needs | Done by |' '| - | - | - | - |' '| 5 | a | - | - |' \
    '| 6 | a2 | 5 | - |' '| 7a | b | 5 | T9 |' "| 7b | c | 5, 7a | - |" '| 8a | d | 5, 7 | - |' '| 8b | e | 6, 8a | - |' \
    '<!-- /data: steps -->' >"$BATS_TEST_TMPDIR/ok.md"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/ok.md")" ""
  printf '%s\n' '<!-- data: steps -->' '| Step | What | Needs | Done by |' '| - | - | - | - |' '| 5 | a | - | - |' \
    '| 7a | b | 7b | - |' '| 7b | c | 7b | - |' '| 8b | d | 8 | - |' '| 8a | e | 9a | - |' '| 8 | f | - | - |' \
    '<!-- /data: steps -->' >"$BATS_TEST_TMPDIR/bad.md"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/bad.md")" "$(
    printf '%s\n' '5: step 7a needs step 7b, a later step' '6: step 7b needs itself' '7: step 8b needs itself' \
      '8: step 8a comes after step 8b' '8: step 8a needs step 9a, which is no step of the table' \
      '9: step 8 has rows with and without a letter' '9: step 8 comes after step 8a'
  )"
}

@test "a Done by cell that is neither - nor a task id T<n> is named" {
  printf '%s\n' '<!-- data: steps -->' '| Step | What | Needs | Done by |' '| - | - | - | - |' '| 0 | a | - | T359 |' \
    '| 1 | b | 0 | t370 |' '| 2 | c | 1 | T0 |' '| 3 | d | 2 | T674, T675 |' '| 4 | e | 3 | |' '| 5 | f | 4 | done |' \
    '| 6 | g | 5 | - |' '<!-- /data: steps -->' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' '5: step 1 is done by t370, which is neither - nor a task id T<n>' \
      '6: step 2 is done by T0, which is neither - nor a task id T<n>' \
      '7: step 3 is done by T674, T675, which is neither - nor a task id T<n>' \
      '8: step 4 is done by , which is neither - nor a task id T<n>' \
      '9: step 5 is done by done, which is neither - nor a task id T<n>'
  )"
}

@test "a marker with no partner, a marker name used again, a missing table and a missing column are named" {
  printf '%s\n' '<!-- data: steps -->' '' '| Step | Needs | Done by |' '| - | - | - |' '| 0 | - | - |' '' '<!-- /data: steps -->' \
    '<!-- data: steps -->' '| Step | Needs |' '<!-- /data: steps -->' '<!-- /data: steps -->' '<!-- data: steps -->' \
    >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(data_rows "$BATS_TEST_TMPDIR/doc.md" steps)" "$(
    printf '%s\n' $'3\t| Step | Needs | Done by |' $'5\t| 0 | - | - |' '8: the marker name steps is used again, first on line 1' \
      '11: the marker <!-- /data: steps --> has no opening marker' \
      '12: the marker name steps is used again, first on line 1' \
      '12: the marker <!-- data: steps --> has no closing marker'
  )"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/doc.md")" "$(
    printf '%s\n' '8: the marker name steps is used again, first on line 1' \
      '11: the marker <!-- /data: steps --> has no opening marker' \
      '12: the marker name steps is used again, first on line 1' \
      '12: the marker <!-- data: steps --> has no closing marker'
  )"
  assert_equal "$(decision_lines "$BATS_TEST_TMPDIR/doc.md")" '0: no table sits between markers named decisions'
  printf '%s\n' '<!-- data: steps -->' '| Step | What |' '| - | - |' '| 0 | a |' '<!-- /data: steps -->' \
    >"$BATS_TEST_TMPDIR/columns.md"
  assert_equal "$(step_lines "$BATS_TEST_TMPDIR/columns.md")" "$(printf '%s\n' '2: the table has no Needs column' '2: the table has no Done by column')"
}

@test "a clean doc prints nothing under every check" {
  printf '%s\n' '# Team' '' '## Language' '' '**Notice**:' 'An item that tells Daniel of a problem.' '_Avoid_: `Notifier`' \
    >"$BATS_TEST_TMPDIR/CONTEXT.md"
  printf '%s\n' '# Doc' '' 'Opening.' '' '## Glossary' '' 'A notice is an item (H1).' '' \
    '## Ports and adapters' '' '### The template' '' 'Seven parts.' '' '### Platform' '' '- **Purpose**: p.' \
    '- **Operations**: o.' '' '| Operation | What it does |' '| - | - |' '| spawn | starts (not a citation) |' '' \
    '- **Adapters**: a.' '- **The fake**: f.' '- **The contract tests**: c.' '- **The capabilities report**: r.' \
    '- **Known gaps**: g.' '' '#### More' '' 'Still Platform.' '' '### The API and its doors' '' 'Doors.' '' \
    '## The order of work' '' 'Steps (H2 q1).' '' '<!-- data: steps -->' '' '| Step | What | Needs | Ends when | Done by |' \
    '| - | - | - | - | - |' '| 0 | a | - | x | T3 |' '| 1 | b | 0 | x | T12 |' "| 3 | c | 0, 1's phase 2 | x | - |" '' '<!-- /data: steps -->' '' \
    '## Decisions index' '' '<!-- data: decisions -->' '' '| Id | Says | Supersedes | Lands in |' '| - | - | - | - |' \
    '| H1 | Drops the Notifier | H0, H3 | [Glossary](#glossary) |' '| H2 q1 | x | - | [The order of work](#the-order-of-work) |' \
    '| H3, H4 | x | - | superseded |' '| H5 | x | H4 | [Decisions index](#decisions-index) |' '' \
    '<!-- /data: decisions -->' >"$BATS_TEST_TMPDIR/doc.md"
  assert_equal "$(retired_name_lines "$BATS_TEST_TMPDIR/CONTEXT.md" "$BATS_TEST_TMPDIR/doc.md")" ""
  local check
  for check in decision_lines port_lines step_lines; do
    assert_equal "$check: $("$check" "$BATS_TEST_TMPDIR/doc.md")" "$check: "
  done
}
