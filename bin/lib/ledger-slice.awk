# Cut the ledger's jq library down to what one program uses, so that jq compiles those definitions
# alone; run by ledger_jq (bin/lib/ledger-read.sh), never by hand:
#
#   PROGRAM=<jq program> LC_ALL=C awk -f ledger-slice.awk ledger.jq [<module>.jq]...
#
# It prints the modules' head lines (their imports and includes, but for an include of a module
# given here), then each definition PROGRAM reaches, in the order given, then PROGRAM. A definition
# is reached when its name is a word of PROGRAM or of a definition reached, a field's name or a
# string's word too, so it takes one too many at times and never leaves one out; every definition of
# that name comes, whatever its arity.
#
# It reads no jq, only lines: each top-level definition starts its own line with "def " at column 0,
# and no line of a string starts with "def " or a "#", since a comment's line is dropped. What it
# misses, jq refuses to compile, and ledger_jq then loads the whole library, unless an argument is a
# pipe. tests/ledger-read.bats compares the definitions it finds with those jq lists.

function need(text,   n, i, words) {
  n = split(text, words, /[^A-Za-z0-9_]+/)
  for (i = 1; i <= n; i++) if (words[i] in defs && !(words[i] in asked)) {
    asked[words[i]] = 1
    queue[++queued] = words[i]
  }
}

BEGIN {
  for (i = 1; i < ARGC; i++) {
    name = ARGV[i]
    sub(/^.*\//, "", name)
    sub(/\.jq$/, "", name)
    given[name] = 1
  }
}

FNR == 1 { head = 1 }

/^[ \t]*#/ { next }

/^def / {
  head = 0
  name = $2
  sub(/[^A-Za-z0-9_].*/, "", name)
  defs[name] = defs[name] " " ++count
}

head {
  if ($1 == "include") {
    name = $2
    gsub(/[";]/, "", name)
    if (name in given || name in included) next
    included[name] = 1
  }
  heads = heads $0 "\n"
  next
}

{ body[count] = body[count] $0 "\n" }

END {
  need(ENVIRON["PROGRAM"])
  for (q = 1; q <= queued; q++) {
    n = split(defs[queue[q]], at, " ")
    for (i = 1; i <= n; i++) {
      kept[at[i]] = 1
      need(body[at[i]])
    }
  }
  printf "%s", heads
  for (i = 1; i <= count; i++) if (i in kept) printf "%s", body[i]
  print ENVIRON["PROGRAM"]
}
