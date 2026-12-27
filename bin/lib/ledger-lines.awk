# Drop the ledger's lines that a read of every open task's events, the sweep's among them, or of the
# stops of merges, has no use for, as text, so that jq parses the few that are left; run by
# ledger_read (bin/lib/ledger-read.sh) in its modes open, sweep and worded, never by hand:
#
#   LC_ALL=C awk -v mode=open|sweep|worded -v kinds="closed launch" -f ledger-lines.awk
#
# On stdin, first what jq told of the tasks, a line "closed <task>" for each that closed and
# "worded <task>" for each that logged an event that stops merges or gives them back, then an empty
# line, then the ledger's lines. Modes open and sweep pass on the lines of each task that has not
# closed, or is worded, and every line that holds one of <kinds>, in quotes, the kind that closes a
# task among them; mode worded those of the worded tasks, with no need of <kinds>.
#
# A line goes only when its first key, or the first after a leading "ts", is a "task" that may go:
# teamd writes {"ts":"...","task":"T<n>". Any other shape stays, for jq to read: another key first,
# a space, a second "task" key, whose value would be the one that counts, and a \u escape, which may
# spell any of these.

# One kind, mode open's, is looked for by index, which reads a line faster than an expression does;
# the sweep's five by one expression, faster than five searches.
BEGIN {
  one = kinds ~ / / ? "" : "\"" kinds "\""
  kept = kinds
  gsub(/ /, "|", kept)
  kept = "\"(" kept ")\""
}

!told_all {
  if ($0 == "") told_all = 1
  else if (substr($0, 1, 7) == "closed ") closed[substr($0, 8)] = 1
  else worded[substr($0, 8)] = 1
  next
}

{
  line = $0
  if (substr(line, 1, 7) == "{\"ts\":\"") line = "{" substr(line, 9 + index(substr(line, 8), "\""))
  if (substr(line, 1, 9) != "{\"task\":\"") { print; next }
  line = substr(line, 10)
  end = index(line, "\"")
  task = substr(line, 1, end - 1)
  line = substr(line, end + 1)
  if (task !~ /^T[0-9]+$/ || index(line, "\"task\"") || index($0, "\\u")) { print; next }
  # A line that may close its task stays, so the task never looks open for a line passed on.
  if (task in worded) print
  else if (mode != "worded" && (!(task in closed) || (one != "" ? index(line, one) : line ~ kept))) print
}
