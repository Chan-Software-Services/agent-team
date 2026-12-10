# team home login
#               The team home's git has a login of its own for the records repository, the records
#               login, limited to that one repository. Three findings, in order, the line stopping
#               at the first:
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
#                 values, which git remote set-url cannot set, has its own fix, which names it).
#               So the ledger's pushes, the checkpoint and the lease reach the records repository on
#               the records login from any session, and the team home's git asks for any other
#               repository as the global config says. Left out while the team home line fails.
# shellcheck shell=bash
# shellcheck disable=SC2154 # home_ok, from the team home check
# reads state from: 080-team-home.sh

if ((home_ok)); then
  home_login_why='' home_login_fix=team-bootstrap
  if home_login_why=$(records_login_problem); then
    home_login_fix=$RECORDS_LOGIN_RESTORE
    [[ $home_login_why != *' is not a file' ]] ||
      home_login_fix="move aside what is at $(tilde "$(records_login_file)"), then $home_login_fix"
    home_login_why="the records login is not usable here: $home_login_why"
  elif ! team_home_login_set; then
    home_login_why="the team home's git does not take the records login for the records repository's URL alone"
    home_login_fix="team-bootstrap --stage machine"
  else
    home_login_other=$(team_home_other_urls)
    if [[ -n $home_login_other ]]; then
      home_login_other=${home_login_other%%$'\n'*}
      IFS=$'\t' read -r _ _ home_login_why home_login_fix <<<"$home_login_other"
      : "${home_login_fix:=team-bootstrap}"
    fi
  fi
  if [[ -z $home_login_why ]]; then
    report "team home login" PASS "its git takes the records login for the records repository's URL alone"
  else
    report "team home login" FAIL "$home_login_why" "$home_login_fix"
  fi
fi
