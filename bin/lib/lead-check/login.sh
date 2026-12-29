# shellcheck shell=bash
# The lead's own script of team-load-check --setup lead: asks gh and gh's credential helper for a
# GitHub token and compares each with login-word beside itself, the word that the lead's shell has
# in GH_TOKEN. It leaves in lead-login what they gave, "the word", "another token" or "no token",
# the worse of the two, prints nothing and never writes a token. Exits 0 on "the word" alone.
at=$(dirname "${BASH_SOURCE[0]}")
word=$(<"$at/login-word")
token=$(gh auth token --hostname github.com 2>/dev/null)
# No printf into gh: one that ends before it reads its input would make printf print an error.
password=$(gh auth git-credential get 2>/dev/null <<<$'protocol=https\nhost=github.com\n' |
  sed -n 's/^password=//p')

gave="the word"
for got in "$token" "$password"; do
  if [[ -z $got ]]; then
    [[ $gave == "another token" ]] || gave="no token"
  elif [[ $got != "$word" ]]; then
    gave="another token"
  fi
done
echo "$gave" >"$at/lead-login"
[[ $gave == "the word" ]]
