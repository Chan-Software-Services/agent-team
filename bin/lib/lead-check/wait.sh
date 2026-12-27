# shellcheck shell=bash
# wait.sh <name>...: how the sessions of team-load-check --setup lead wait for each other: returns
# once each file <name> beside this one exists, exit 1 naming the first missing after 280 seconds,
# inside the 300 its call is given.
here=$(dirname "${BASH_SOURCE[0]}")
for ((second = 0; second < 280; second++)); do
  missing=''
  for name in "$@"; do
    [[ -e $here/$name ]] || { missing=$name; break; }
  done
  [[ -n $missing ]] || exit 0
  sleep 1
done
echo "no $missing within 280 seconds"
exit 1
