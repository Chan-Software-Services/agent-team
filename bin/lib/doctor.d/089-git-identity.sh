# git identity  git has a user.name and a user.email, neither blank, read from the home directory,
#               so one set in a single checkout does not pass: the team commits in the team home
#               (the lease, the records) and in every project (the workers). Without them those
#               commits fail, so this line fails and team-resume refuses the machine before it
#               takes the team. Neither value is printed, and none is guessed: git's own guess
#               from the host's name is what a commit would fail on, or carry wrongly.
# shellcheck shell=bash

identity_missing='' identity_fix=''
if [[ ! $(git -C "$HOME" config --get user.name 2>/dev/null) =~ [^[:space:]] ]]; then
  identity_missing=name identity_fix="git config --global user.name '<your name>'"
fi
if [[ ! $(git -C "$HOME" config --get user.email 2>/dev/null) =~ [^[:space:]] ]]; then
  identity_missing+=${identity_missing:+ and }email
  identity_fix+="${identity_fix:+ && }git config --global user.email '<the address the other machines use>'"
fi
if [[ -z $identity_missing ]]; then
  report "git identity" PASS "git has an author name and email for the team's commits"
else
  report "git identity" FAIL "git has no author $identity_missing, so the lease, the records and every worker's commit fail" "$identity_fix"
fi
