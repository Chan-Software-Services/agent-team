# team home login
#               The team home's git has a login of its own for the records repository, the records
#               login, limited to that one repository. The line gives the first of these findings,
#               in order, whether the worker login is on or off; it fails on:
#               - the login's file is not usable here: ~/.config/agent-team/records-token is missing,
#                 not a file, empty or not mode 600 (records_login_problem,
#                 bin/lib/github-login.sh); its fix is Daniel's team-secrets restore, after moving
#                 aside what is there when that is not a file;
#               - the team home's own git config (--local) is not the one that login needs
#                 (team_home_login_set): exactly the two values records_git_helpers prints for the
#                 records repository's URL, an empty one, which drops every helper set before it,
#                 then the one that answers with that file's token; credential.useHttpPath true; and
#                 no value for credential.https://github.com.helper; its fix is the machine stage of
#                 team-bootstrap, which sets them;
#               - the first fetch URL or the first push URL of its origin names the records
#                 repository written otherwise than that key's (team_home_other_urls: without .git,
#                 in another case, over SSH), which the helpers would not answer for (a push URL set
#                 apart from the fetch URL and spelled the same wrong way takes two team-bootstrap
#                 runs; one rewritten by a url.<base>.insteadOf entry, or set apart in several
#                 values, which git remote set-url cannot set, has its own fix, which names it);
#               - that file holds no fine-grained token, as the helper says when git asks it;
#               - GitHub refuses the login a push (login_refused_by), with git's reason, and the
#                 day it expired once that is past: a dry run of a push of HEAD to the branch
#                 doctor-login, which makes no branch and runs no hook, bounded to 30 s. Its fix,
#                 and the one before's, is a token written again, as machine/secrets.md says;
#               - GitHub does not answer that push, or not in 30 s; its fix is to run team-doctor
#                 again.
#               It warns when machine/secrets.json gives the records-token entry no expires, a
#               date the secrets line checks, and from 30 days before that date, counted in UTC:
#               in <n> days, today, or past while GitHub still takes the login. It passes
#               otherwise, with that date.
#               So the ledger's pushes, the checkpoint and the lease reach the records repository on
#               the records login from any session, and the team home's git asks for any other
#               repository as the global config says. Left out while the team home line fails.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's, and home_ok, from the team home check
# reads state from: 080-team-home.sh

# The entry's expiry, or nothing when it names none that is a date, which the secrets line judges:
# records_login_expiry
records_login_expiry() {
  local day
  day=$(jq -r '.secrets[] | select(.id == "records-token") | .expires // empty' \
    "$TEAM_HOME/machine/secrets.json" 2>/dev/null) || return 0
  [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && $(date -u -d "$day" +%F 2>/dev/null) == "$day" ]] || return 0
  echo "$day"
}

# The team home login line, its findings judged in the header's order: team_home_login_check
team_home_login_check() {
  local why fix other expires today days rc=0
  if why=$(records_login_problem); then
    fix=$RECORDS_LOGIN_RESTORE
    [[ $why != *' is not a file' ]] || fix="move aside what is at $(tilde "$(records_login_file)"), then $fix"
    report "team home login" FAIL "the records login is not usable here: $why" "$fix"
    return
  fi
  if ! team_home_login_set; then
    report "team home login" FAIL "the team home's git does not take the records login for the records repository's URL alone" \
      "team-bootstrap --stage machine"
    return
  fi
  other=$(team_home_other_urls)
  if [[ -n $other ]]; then
    IFS=$'\t' read -r _ _ why fix <<<"${other%%$'\n'*}"
    report "team home login" FAIL "$why" "${fix:-team-bootstrap}"
    return
  fi

  # Asked as a push asks, since a read does not tell whether the login may write.
  GIT_TERMINAL_PROMPT=0 bounded 30 git -C "$TEAM_HOME" -c core.hooksPath=/dev/null push --dry-run --no-verify \
    --porcelain origin HEAD:refs/heads/doctor-login >/dev/null 2>"$err" </dev/null || rc=$?
  expires=$(records_login_expiry)
  today=$(date -u +%F)
  if ((rc)); then
    if why=$(grep -m1 '^error: records login: ' "$err"); then
      report "team home login" FAIL "${why#error: records login: }" "$RECORDS_LOGIN_RENEW"
      return
    fi
    # The reason is git's own last word, with no login a URL in it may hold.
    why=$(sed -nE 's#//[^/@[:space:]]*@#//#g; s/^fatal: //p' "$err" | tail -n 1)
    [[ -n $why ]] || why="git push exited $rc"
    ((rc != 124)) || why="no answer in 30s"
    if ((rc != 124)) && login_refused_by "$err"; then
      [[ -z $expires || ! $expires < $today ]] || why+=" (it expired on $expires)"
      report "team home login" FAIL "GitHub refuses a push of the records on the records login: $why" "$RECORDS_LOGIN_RENEW"
    else
      report "team home login" FAIL "GitHub did not answer whether the records login may push: $why" \
        "run team-doctor again once GitHub answers"
    fi
    return
  fi
  if [[ -z $expires ]]; then
    report "team home login" WARN "its git takes the records login alone, but machine/secrets.json names no expiry for records-token" \
      "add expires to its entry"
    return
  fi
  days=$((($(date -u -d "$expires" +%s) - $(date -u -d "$today" +%s)) / 86400))
  if ((days > 30)); then
    report "team home login" PASS "its git takes the records login for the records repository's URL alone, which may push until $expires"
    return
  fi
  case $days in
    -*) why="the records login expired on $expires, as machine/secrets.json has it, though GitHub still takes it" ;;
    0) why="the records login expires on $expires, today" ;;
    1) why="the records login expires on $expires, in 1 day" ;;
    *) why="the records login expires on $expires, in $days days" ;;
  esac
  report "team home login" WARN "$why" "$RECORDS_LOGIN_RENEW"
}

if ((home_ok)); then
  team_home_login_check
fi
