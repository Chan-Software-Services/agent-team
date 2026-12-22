#!/usr/bin/env bats
# docs/adr/ held to docs/adr/README.md's format: each ADR named NNNN-kebab-title.md, numbered from
# 0001 to 0030 with none twice and none skipped, or YYYY-MM-DD-kebab-title.md with a real date, no
# two sharing a slug, its frontmatter's six keys and their values, each path it describes still in
# the repository, each source a hand-off or task id or a team home path, no Discord id, address or
# quote on any line, a "# " title first, and the README listing each numbered one once by that title
# and no dated one. adr_lines prints one line per problem, as "<file's name>:<line>: <reason>", or
# nothing; it runs on the real directory and on printf fixtures of each problem.
load helpers/common

setup() {
  sandbox
}

# The problems of the ADRs in the directory <dir>, every *.md but README.md, whose describes paths
# are read under <root>, and of <dir>/README.md's "## Decisions" list against them, sorted by file
# and line; a problem of a whole file is on line 0: adr_lines <dir> <root>
adr_lines() {
  local dir=$1 root=$2 f files=() args LC_ALL=C
  for f in "$dir"/*.md; do
    [[ -f $f && ${f##*/} != README.md ]] && files+=("$f")
  done
  args=("${files[@]}")
  if [[ -f $dir/README.md ]]; then args+=("$dir/README.md"); else printf 'README.md:0: no such index\n'; fi
  {
    ((${#files[@]})) && awk -v index_file="$dir/README.md" '
      function bare(slug) { sub(/\.md$/, "", slug); return slug }
      function name(path) { sub(/^.*\//, "", path); return path }
      function out(line, reason) { print base ":" line ": " reason }
      function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); sub(/^"/, "", s); sub(/"$/, "", s); return s }
      function real_day(d,   y, m, n, days) {
        if (d !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
        y = substr(d, 1, 4) + 0; m = substr(d, 6, 2) + 0; n = substr(d, 9, 2) + 0
        days = substr("312831303130313130313031", 2 * m - 1, 2) + 0
        if (m == 2 && (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0))) days = 29
        return m >= 1 && m <= 12 && n >= 1 && n <= days
      }
      function entries(line, value, key,   k, i, e, all) {
        if (value !~ /^\[.*\]$/) { out(line, key " is not a list in brackets"); return 0 }
        value = substr(value, 2, length(value) - 2)
        k = split(value, all, ",")
        n_entries = 0
        for (i = 1; i <= k; i++) {
          e = trim(all[i])
          if (e == "") { if (k > 1 || value ~ /[^ ]/) out(line, key " has an empty entry"); continue }
          entry[++n_entries] = e
        }
        if (!n_entries) out(line, key " lists nothing")
        return n_entries
      }
      function finish(   i) {
        if (base == "") return
        if (fm_state == 3) out(1, "no frontmatter opens the file")
        else if (fm_state == 1) out(1, "the frontmatter has no closing ---")
        else for (i = 1; i <= nkeys; i++) if (!((base, keys[i]) in seen_key)) out(1, "the frontmatter has no " keys[i])
        if (fm_state != 1 && !title_seen) out(0, "the file has no heading")
        base = ""
      }
      BEGIN {
        nkeys = split("layer kind describes verified sources status", keys, " ")
        for (i = 1; i <= nkeys; i++) known[keys[i]] = 1
        last_numbered = 30
        digits = "[0-9]"; for (i = 2; i <= 17; i++) digits = digits "[0-9]"
      }
      FNR == 1 { finish() }
      FILENAME == index_file {
        if (FNR == 1) in_list = 0
        if (/^## /) { in_list = ($0 == "## Decisions"); if (in_list) list_seen = 1; next }
        if (!in_list || !/^- /) next
        if (!match($0, /^- \[[0-9][0-9][0-9][0-9]: [^]]+\]\([^)]+\) - [^ ]/)) {
          print "README.md:" FNR ": the line is not - [NNNN: <title>](NNNN-slug.md) - <hook>"; next
        }
        s = $0; sub(/^- \[/, "", s)
        number = substr(s, 1, 4); title = substr(s, 7); sub(/\]\(.*$/, "", title)
        target = s; sub(/^[^]]*\]\(/, "", target); sub(/\).*$/, "", target)
        if (!(target in is_adr)) { print "README.md:" FNR ": " target " is no ADR here"; next }
        if (target in is_dated) { print "README.md:" FNR ": " target " is a dated ADR, which the folder lists, not this index"; next }
        if (target in listed_at) { print "README.md:" FNR ": " target " is listed again, first on line " listed_at[target]; next }
        listed_at[target] = FNR
        if (number != substr(target, 1, 4)) print "README.md:" FNR ": " target " is listed as " number
        if ((target in adr_title) && title != adr_title[target]) print "README.md:" FNR ": " target " is listed as \"" title "\", but its title is \"" adr_title[target] "\""
        next
      }
      FNR == 1 {
        base = name(FILENAME); files[++nfiles] = base; is_adr[base] = 1; fm_state = 0; title_seen = 0; fence = 0
        if (base ~ /^2[0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[a-z0-9]+(-[a-z0-9]+)*\.md$/) {
          is_dated[base] = 1; slug_of[base] = bare(substr(base, 12))
          if (!real_day(substr(base, 1, 10))) out(0, "the date " substr(base, 1, 10) " is no real day")
        } else if (base ~ /^2[0-9][0-9][0-9]-[0-9]/ && base !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([^0-9]|$)/) {
          match(base, /^[0-9]+(-[0-9]+)*/)
          out(0, "the date " substr(base, 1, RLENGTH) " is not YYYY-MM-DD")
        } else if (base !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([^0-9]|$)/ && base ~ /^[0-9][0-9][0-9][0-9]-[a-z0-9]+(-[a-z0-9]+)*\.md$/) {
          number_of[base] = substr(base, 1, 4); slug_of[base] = bare(substr(base, 6))
        } else out(0, "the name is neither NNNN-kebab-title.md nor YYYY-MM-DD-kebab-title.md")
      }
      {
        if (match($0, digits)) out(FNR, "a run of 17 or more digits, a Discord id")
        if ($0 ~ /[^[:space:]@]@[^[:space:]@]*\.[A-Za-z0-9]/) out(FNR, "an address")
        if ($0 ~ /^[[:space:]]*>/) out(FNR, "a line starting > quotes someone")
      }
      fm_state == 0 { if ($0 == "---") { fm_state = 1; next } fm_state = 3 }
      fm_state == 1 && $0 == "---" { fm_state = 2; next }
      fm_state == 1 {
        if (!match($0, /^[a-z]+: /)) { out(FNR, "the frontmatter line is not <key>: <value>"); next }
        key = substr($0, 1, RLENGTH - 2); value = substr($0, RLENGTH + 1); gsub(/[ \t]+$/, "", value)
        if (!(key in known)) { out(FNR, key " is no key of an ADR"); next }
        if ((base, key) in seen_key) { out(FNR, key " again, first on line " seen_key[base, key]); next }
        seen_key[base, key] = FNR
        if (key == "layer" && value != "implementation") out(FNR, "layer is " value ", not implementation")
        if (key == "kind" && value != "adr") out(FNR, "kind is " value ", not adr")
        if (key == "verified" && !real_day(value)) out(FNR, "verified " value " is no real day")
        if (key == "status") {
          if (value ~ /^superseded by ([0-9][0-9][0-9][0-9]|2[0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[a-z0-9]+(-[a-z0-9]+)*)$/) { successor[base] = substr(value, 15); status_line[base] = FNR }
          else if (value != "accepted" && value != "proposed") out(FNR, "status " value " is not accepted, proposed or superseded by an ADR")
        }
        if (key == "describes" || key == "sources") listed = entries(FNR, value, key)
        if (key == "describes") for (i = 1; i <= listed; i++) {
          if (entry[i] ~ /^\// || entry[i] ~ /(^|\/)\.\.(\/|$)/) out(FNR, "describes " entry[i] ", which is outside the repository")
          else print "describes\t" base "\t" FNR "\t" entry[i]
        }
        if (key == "sources") for (i = 1; i <= listed; i++)
          if (entry[i] !~ /^(H|T)[0-9]+( [A-Za-z0-9-]+)*$/ && entry[i] !~ /^[a-z][a-z0-9_.\/-]*\.md$/)
            out(FNR, "source " entry[i] " is neither a hand-off or task id nor a team home path")
        next
      }
      /^```/ { fence = !fence; next }
      !fence && /^#/ && !title_seen {
        title_seen = 1
        if (/^# [^ ]/) adr_title[base] = substr($0, 3)
        else out(FNR, "the first heading is not a # title")
      }
      {
        s = $0
        while (match(s, /\]\([^)#]+/)) { links[base, substr(s, RSTART + 2, RLENGTH - 2)] = 1; s = substr(s, RSTART + RLENGTH) }
      }
      END {
        finish()
        prev = 0
        for (i = 1; i <= nfiles; i++) {
          base = files[i]
          if (!(base in number_of)) continue
          n = number_of[base] + 0
          if (n > last_numbered) { out(0, "number " number_of[base] " is past " sprintf("%04d", last_numbered) ", so a new ADR is named YYYY-MM-DD-kebab-title.md"); continue }
          if (n == 0) out(0, "number 0000 is below 0001")
          else if (n == prev) out(0, "number " number_of[base] " is taken again, first by " first_of[n])
          else if (n != prev + 1) out(0, "number " number_of[base] " skips " sprintf("%04d", prev + 1))
          if (!(n in first_of)) first_of[n] = base
          if (n > prev) prev = n
        }
        for (i = 1; i <= nfiles; i++) {
          base = files[i]
          if (!(base in slug_of)) continue
          if (slug_of[base] in slug_first) out(0, "slug " slug_of[base] " is taken again, first by " slug_first[slug_of[base]])
          else slug_first[slug_of[base]] = base
        }
        for (i = 1; i <= nfiles; i++) {
          base = files[i]
          if (base in successor) {
            s = successor[base] + 0
            if (successor[base] ~ /^2[0-9][0-9][0-9]-.*-/) {
              target = successor[base] ".md"
              if (target == base) out(status_line[base], "superseded by itself")
              else if (!(target in is_adr)) out(status_line[base], "superseded by " successor[base] ", which is no ADR here")
              else if (!((target, base) in links)) out(status_line[base], "superseded by " target ", which does not link back to it")
            } else if (successor[base] == number_of[base]) out(status_line[base], "superseded by its own number")
            else if (!(s in first_of)) out(status_line[base], "superseded by " successor[base] ", which is no ADR here")
            else if (!((first_of[s], base) in links)) out(status_line[base], "superseded by " first_of[s] ", which does not link back to it")
          }
          if (list_seen && !(base in is_dated) && !(base in listed_at)) print "README.md:0: " base " is not listed"
        }
        if (FILENAME == index_file && !list_seen) print "README.md:0: no ## Decisions section"
      }' "${args[@]}"
  } | while IFS= read -r line; do
    if [[ $line == describes$'\t'* ]]; then
      IFS=$'\t' read -r _ f n path <<<"$line"
      if [[ $path == */ ]]; then
        [[ -d $root/$path ]] || printf '%s:%s: describes %s, which is no directory\n' "$f" "$n" "$path"
      else
        [[ -f $root/$path ]] || printf '%s:%s: describes %s, which is no file\n' "$f" "$n" "$path"
      fi
    else
      printf '%s\n' "$line"
    fi
  done | LC_ALL=C sort -t: -k1,1 -k2,2n -s
}

# Writes the ADR <dir>/<name> titled <title>, its frontmatter's lines the six keys of a clean ADR,
# each <key>: <value> given after the title replacing its key's line, or adding a line when the
# key is new, and the line "-<key>" dropping it, then the body lines after a lone "--":
# write_adr <dir> <name> <title> [<line>...] [-- <body line>...]
write_adr() {
  local dir=$1 name=$2 title=$3 key line
  shift 3
  local -A value=([layer]=implementation [kind]=adr [describes]='[bin/x, lib/]' [verified]=2026-12-03
    [sources]='[H1 Q2, T5]' [status]=accepted)
  local order=(layer kind describes verified sources status) body=()
  while (($#)); do
    if [[ $1 == -- ]]; then shift; body=("$@"); break; fi
    if [[ $1 == -* ]]; then unset "value[${1#-}]"; else
      key=${1%%: *}
      [[ -v value[$key] ]] || order+=("$key")
      value[$key]=${1#*: }
    fi
    shift
  done
  {
    printf '%s\n' ---
    for key in "${order[@]}"; do [[ -v value[$key] ]] && printf '%s: %s\n' "$key" "${value[$key]}"; done
    printf '%s\n' --- '' "# $title" '' 'The context, the decision and why.'
    for line in "${body[@]}"; do printf '%s\n' "$line"; done
  } >"$dir/$name"
}

# A repository at $root with the paths the fixtures describe, and $adr, its docs/adr/, empty.
fixture_root() {
  root=$BATS_TEST_TMPDIR/repo
  adr=$root/docs/adr
  mkdir -p "$adr" "$root/bin" "$root/lib"
  : >"$root/bin/x"
}

# Writes $adr/README.md listing each "<file>|<title>" given, after the bar's prose.
write_index() {
  local item
  {
    printf '%s\n' '# Architecture decisions' '' 'The bar, the format, the numbers and superseding.' '' '## Decisions' ''
    for item in "$@"; do printf -- '- [%s: %s](%s) - a hook\n' "${item:0:4}" "${item#*|}" "${item%%|*}"; done
  } >"$adr/README.md"
}

@test "the real docs/adr/ holds every ADR to the format, and its README lists each once by its title" {
  [[ -f $REPO_ROOT/docs/adr/0001-one-log.md ]]
  assert_equal "$(adr_lines "$REPO_ROOT/docs/adr" "$REPO_ROOT")" ""
}

@test "a clean fixture, a superseded ADR linked from its successor among them, prints nothing" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One' 'status: superseded by 0002' 'sources: [team/notes.md, "H3"]'
  write_adr "$adr" 0002-two.md 'Two' 'describes: [bin/x]' 'verified: 2024-02-29' 'status: proposed' -- \
    '' 'It replaces [ADR 0001](0001-one.md#top).' '' '## Consequences' '' '- A cost.'
  write_index '0001-one.md|One' '0002-two.md|Two'
  assert_equal "$(adr_lines "$adr" "$root")" ""
}

@test "a name not NNNN-kebab-title.md, a number taken twice, skipped or zero are named" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One'
  write_adr "$adr" 0001-again.md 'Again'
  write_adr "$adr" 0004-four.md 'Four'
  write_adr "$adr" 0005-Five_Caps.md 'Five'
  write_adr "$adr" 12-short.md 'Short'
  write_index '0001-one.md|One' '0001-again.md|Again' '0004-four.md|Four' '0005-Five_Caps.md|Five' '12-short.md|Short'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0001-one.md:0: number 0001 is taken again, first by 0001-again.md' \
      '0004-four.md:0: number 0004 skips 0002' '0005-Five_Caps.md:0: the name is neither NNNN-kebab-title.md nor YYYY-MM-DD-kebab-title.md' \
      '12-short.md:0: the name is neither NNNN-kebab-title.md nor YYYY-MM-DD-kebab-title.md' 'README.md:0: 12-short.md is not listed' \
      'README.md:11: the line is not - [NNNN: <title>](NNNN-slug.md) - <hook>'
  )"
  rm "$adr"/*.md
  write_adr "$adr" 0000-zero.md 'Zero'
  write_index '0000-zero.md|Zero'
  assert_equal "$(adr_lines "$adr" "$root")" '0000-zero.md:0: number 0000 is below 0001'
}

@test "a frontmatter missing, unclosed, short of a key, with a key twice, an unknown key or a line of another form is named" {
  fixture_root
  printf '%s\n' '# One' '' 'No frontmatter.' >"$adr/0001-one.md"
  printf '%s\n' '---' 'layer: implementation' '# Two' >"$adr/0002-two.md"
  write_adr "$adr" 0003-three.md 'Three' -status -verified
  write_adr "$adr" 0004-four.md 'Four' 'owner: me'
  write_adr "$adr" 0005-five.md 'Five' 'sources: '
  printf '%s\n' '---' 'layer: implementation' 'layer: implementation' 'kind: adr' 'describes: [bin/x]' \
    'verified: 2026-12-03' 'sources:' '  - H1' 'status: accepted' '---' '' '# Six' >"$adr/0006-six.md"
  write_index '0001-one.md|One' '0002-two.md|Two' '0003-three.md|Three' '0004-four.md|Four' '0005-five.md|Five' \
    '0006-six.md|Six'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0001-one.md:1: no frontmatter opens the file' '0002-two.md:1: the frontmatter has no closing ---' \
      '0002-two.md:3: the frontmatter line is not <key>: <value>' '0003-three.md:1: the frontmatter has no verified' \
      '0003-three.md:1: the frontmatter has no status' '0004-four.md:8: owner is no key of an ADR' \
      '0005-five.md:6: sources is not a list in brackets' '0006-six.md:1: the frontmatter has no sources' \
      '0006-six.md:3: layer again, first on line 2' '0006-six.md:7: the frontmatter line is not <key>: <value>' \
      '0006-six.md:8: the frontmatter line is not <key>: <value>'
  )"
}

@test "a layer, kind, verified day or status of another value, and a superseded ADR its successor does not link back to, are named" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One' 'layer: business' 'kind: rule' 'verified: 2026-02-30'
  write_adr "$adr" 0002-two.md 'Two' 'verified: 2026-12-3' 'status: rejected'
  write_adr "$adr" 0003-three.md 'Three' 'verified: 2025-02-29' 'status: superseded by 0004'
  write_adr "$adr" 0004-four.md 'Four' 'verified: 2026-13-01' 'status: superseded by 0009'
  write_adr "$adr" 0005-five.md 'Five' 'status: superseded by 0005'
  write_index '0001-one.md|One' '0002-two.md|Two' '0003-three.md|Three' '0004-four.md|Four' '0005-five.md|Five'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0001-one.md:2: layer is business, not implementation' '0001-one.md:3: kind is rule, not adr' \
      '0001-one.md:5: verified 2026-02-30 is no real day' '0002-two.md:5: verified 2026-12-3 is no real day' \
      '0002-two.md:7: status rejected is not accepted, proposed or superseded by an ADR' \
      '0003-three.md:5: verified 2025-02-29 is no real day' \
      '0003-three.md:7: superseded by 0004-four.md, which does not link back to it' \
      '0004-four.md:5: verified 2026-13-01 is no real day' '0004-four.md:7: superseded by 0009, which is no ADR here' \
      '0005-five.md:7: superseded by its own number'
  )"
}

@test "a describes path missing or outside the repository, an empty list, and a source that is no id or team home path are named" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One' 'describes: [bin/x/, lib, gone.sh, /etc/passwd, bin/../bin/x, lib/]'
  write_adr "$adr" 0002-two.md 'Two' 'describes: []' 'sources: bin/x'
  write_adr "$adr" 0003-three.md 'Three' 'sources: [H12 Q3, T5 churn-2, memory/coordinator/x.md, Daniel, h1, H1 Q1!, /abs.md, T5, ]'
  write_index '0001-one.md|One' '0002-two.md|Two' '0003-three.md|Three'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0001-one.md:4: describes bin/x/, which is no directory' '0001-one.md:4: describes lib, which is no file' \
      '0001-one.md:4: describes gone.sh, which is no file' \
      '0001-one.md:4: describes /etc/passwd, which is outside the repository' \
      '0001-one.md:4: describes bin/../bin/x, which is outside the repository' '0002-two.md:4: describes lists nothing' \
      '0002-two.md:6: sources is not a list in brackets' '0003-three.md:6: sources has an empty entry' \
      '0003-three.md:6: source Daniel is neither a hand-off or task id nor a team home path' \
      '0003-three.md:6: source h1 is neither a hand-off or task id nor a team home path' \
      '0003-three.md:6: source H1 Q1! is neither a hand-off or task id nor a team home path' \
      '0003-three.md:6: source /abs.md is neither a hand-off or task id nor a team home path'
  )"
}

@test "a run of 17 digits, an address and a quote on any line are named, and 16 digits or an @ with no dot after it are not" {
  fixture_root
  local id16 id17 address=someone@example.com
  id16=$(printf '1%.0s' {1..16})
  id17=$(printf '2%.0s' {1..17})
  write_adr "$adr" 0001-one.md 'One' "sources: [H1, T$id17]" -- "Ids $id16 and $id17." "Write to $address." \
    '> Someone said so.' '  > Indented too.' 'An @ alone, @scope/pkg and a > in a line are fine.'
  write_index '0001-one.md|One'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0001-one.md:6: a run of 17 or more digits, a Discord id' '0001-one.md:13: a run of 17 or more digits, a Discord id' \
      '0001-one.md:14: an address' '0001-one.md:15: a line starting > quotes someone' \
      '0001-one.md:16: a line starting > quotes someone'
  )"
}

@test "a first heading not a # title, no heading, and a README missing, doubling, misnaming or mistitling an ADR, or with no Decisions section, are named" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One'
  write_adr "$adr" 0002-two.md 'Two'
  write_adr "$adr" 0003-three.md 'Three'
  printf '%s\n' '---' 'layer: implementation' 'kind: adr' 'describes: [bin/x]' 'verified: 2026-12-03' 'sources: [H1]' \
    'status: accepted' '---' '' '```' '# Not a heading in a fence' '```' '## Four' '' '# Four' >"$adr/0004-four.md"
  printf '%s\n' '---' 'layer: implementation' 'kind: adr' 'describes: [bin/x]' 'verified: 2026-12-03' 'sources: [H1]' \
    'status: accepted' '---' '' 'No heading at all.' >"$adr/0005-five.md"
  printf '%s\n' '# Architecture decisions' '' '- [0003: Three](0003-three.md) - before the list, not read' '' \
    '## Decisions' '' '- [0001: One](0001-one.md) - a hook' '- [0001: One](0001-one.md) - again' \
    '- [0003: Tree](0003-three.md) - a hook' '- [0002: Two](0002-two.md)' '- 0006: Six - a hook' \
    '- [0009: Nine](0009-nine.md) - a hook' '- [0004: Four](0004-four.md) - a hook' >"$adr/README.md"
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0004-four.md:13: the first heading is not a # title' '0005-five.md:0: the file has no heading' \
      'README.md:0: 0002-two.md is not listed' 'README.md:0: 0005-five.md is not listed' \
      'README.md:8: 0001-one.md is listed again, first on line 7' \
      'README.md:9: 0003-three.md is listed as "Tree", but its title is "Three"' \
      'README.md:10: the line is not - [NNNN: <title>](NNNN-slug.md) - <hook>' \
      'README.md:11: the line is not - [NNNN: <title>](NNNN-slug.md) - <hook>' 'README.md:12: 0009-nine.md is no ADR here'
  )"
  printf '%s\n' '# Architecture decisions' '' '- [0001: One](0001-one.md) - a hook' >"$adr/README.md"
  assert_equal "$(adr_lines "$adr" "$root" | grep README)" 'README.md:0: no ## Decisions section'
  rm "$adr/README.md"
  assert_equal "$(adr_lines "$adr" "$root" | grep README)" 'README.md:0: no such index'
  write_index '0001-one.md|One' '0002-two.md|Two' '0003-three.md|Three'
  sed -i 's/^- \[0002: Two\]/- [0003: Two]/' "$adr/README.md"
  assert_equal "$(adr_lines "$adr" "$root" | grep '^README.md:8:')" 'README.md:8: 0002-two.md is listed as 0003'
}

# A repository at $root, docs/adr/ in it holding the ADR 0001 and the index, committed on branch
# dev.
# branch_adding <branch> <name> <title> then adds a dated ADR on a branch of its own, as a task's
# branch does.
git_fixture() {
  fixture_root
  write_adr "$adr" 0001-one.md 'One'
  write_index '0001-one.md|One'
  git init -q -b dev "$root"
  git -C "${root:?}" add -A
  git -C "${root:?}" commit -q -m base
}

branch_adding() {
  git -C "${root:?}" switch -q -c "$1" dev
  write_adr "$adr" "$2" "$3"
  git -C "${root:?}" add -A
  git -C "${root:?}" commit -q -m "$1"
}

@test "two branches that each add a dated ADR merge into dev in either order with no conflict, and the folder passes after each" {
  local first order
  for order in "a b" "b a"; do
    git_fixture
    # The sandbox's identity, so no config of the machine's own reached git.
    assert_equal "$(git -C "${root:?}" log -1 --format=%ae)" team-test@example.invalid
    branch_adding a 2026-12-16-first-decision.md 'First'
    branch_adding b 2026-12-16-second-decision.md 'Second'
    git -C "${root:?}" switch -q dev
    for first in $order; do
      git -C "${root:?}" merge -q --no-ff -m "merge $first" "$first"
      assert_equal "$(adr_lines "$adr" "$root")" ""
    done
    [[ -f $adr/2026-12-16-first-decision.md && -f $adr/2026-12-16-second-decision.md ]]
    rm -rf "${root:?}"
  done
}

@test "a dated ADR with a bad date or a slug not kebab-case, a number past 0030 and a slug taken twice are named, and a dated ADR needs no index row" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One'
  write_adr "$adr" 2026-12-15-fine-one.md 'Fine'
  write_adr "$adr" 2026-02-30-bad-day.md 'Bad day'
  write_adr "$adr" 2026-13-01-bad-month.md 'Bad month'
  write_adr "$adr" 2026-12-15-Not_Kebab.md 'Not kebab'
  write_adr "$adr" 2026-12-16-fine-one.md 'Same slug'
  write_adr "$adr" 0002-fine-one.md 'Numbered, same slug'
  write_adr "$adr" 0031-next.md 'Past the last'
  write_adr "$adr" 2026-1-5-short.md 'Short date'
  write_adr "$adr" 2026-12-17.md 'No slug'
  write_index '0001-one.md|One' '0002-fine-one.md|Numbered, same slug'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0031-next.md:0: number 0031 is past 0030, so a new ADR is named YYYY-MM-DD-kebab-title.md' \
      '2026-02-30-bad-day.md:0: the date 2026-02-30 is no real day' \
      '2026-1-5-short.md:0: the date 2026-1-5 is not YYYY-MM-DD' \
      '2026-12-15-Not_Kebab.md:0: the name is neither NNNN-kebab-title.md nor YYYY-MM-DD-kebab-title.md' \
      '2026-12-15-fine-one.md:0: slug fine-one is taken again, first by 0002-fine-one.md' \
      '2026-12-16-fine-one.md:0: slug fine-one is taken again, first by 0002-fine-one.md' \
      '2026-12-17.md:0: the name is neither NNNN-kebab-title.md nor YYYY-MM-DD-kebab-title.md' \
      '2026-13-01-bad-month.md:0: the date 2026-13-01 is no real day' \
      'README.md:0: 0031-next.md is not listed' 'README.md:0: 2026-1-5-short.md is not listed' \
      'README.md:0: 2026-12-15-Not_Kebab.md is not listed' 'README.md:0: 2026-12-17.md is not listed'
  )"
}

@test "a dated ADR the index lists is named, and a dated successor must exist and link back to the ADR it supersedes" {
  fixture_root
  write_adr "$adr" 0001-one.md 'One' 'status: superseded by 2026-12-15-new-way'
  write_adr "$adr" 0002-two.md 'Two' 'status: superseded by 2026-12-16-other'
  write_adr "$adr" 0003-three.md 'Three' 'status: superseded by 2026-12-17-gone'
  write_adr "$adr" 2026-12-15-new-way.md 'New way' -- '' 'It replaces [ADR 0001](0001-one.md).'
  write_adr "$adr" 2026-12-16-other.md 'Other'
  write_index '0001-one.md|One' '0002-two.md|Two' '0003-three.md|Three' '2026-12-15-new-way.md|New way'
  assert_equal "$(adr_lines "$adr" "$root")" "$(
    printf '%s\n' '0002-two.md:7: superseded by 2026-12-16-other.md, which does not link back to it' \
      '0003-three.md:7: superseded by 2026-12-17-gone, which is no ADR here' \
      'README.md:10: 2026-12-15-new-way.md is a dated ADR, which the folder lists, not this index'
  )"
}
