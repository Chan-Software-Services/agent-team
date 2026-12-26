# own user      Whether the team has an OS account of its own, by bin/lib/own-user's rule: it
#               administers nothing, is in no group that is root's equal, cannot write another
#               account's Docker socket and cannot enter another person's home. Each breach is
#               named, under the verdict that helper gives one, the fix in sops/own-user.md.
# shellcheck shell=bash

if own_user_out=$(bounded 30 "$TEAM_LIB/own-user" check 2>&1); then
  report 'own user' PASS "this account administers nothing and reaches no other person's home"
else
  own_user_out=${own_user_out//own user: /}
  own_user_out=${own_user_out:-bin/lib/own-user check gave no answer}
  report 'own user' "$("$TEAM_LIB/own-user" severity)" \
    "${own_user_out//$'\n'/; }" "give the team an account of its own, as sops/own-user.md says"
fi
