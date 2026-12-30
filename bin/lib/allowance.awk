# Reads the kernel's counters for the CPU allowance (bin/team-capacity) in one start.
# Input lines: <key> TAB <file> TAB <prefix>. Output, one line each: <key> TAB what follows <prefix>
# on the file's first line that starts with it, empty when the file cannot be read or has none.

BEGIN { FS = "\t" }

{
  value = ""
  while ((getline line < $2) > 0)
    if (index(line, $3) == 1) {
      value = substr(line, length($3) + 1)
      break
    }
  close($2)
  print $1 "\t" value
}
