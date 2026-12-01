# team home login
#               The team home's own git config (--local) gives the records repository's URL
#               (team_home_helper_key in bin/lib/github-login.sh) exactly the two values
#               owner_git_helpers prints for the gh that command -v gh finds, an empty one, which
#               drops every helper set before it, then that gh's git-credential with
#               GH_CONFIG_DIR, GH_TOKEN and GITHUB_TOKEN unset; sets credential.useHttpPath to
#               true; and gives credential.https://github.com.helper no owner login helper, of any
#               gh. So the ledger's pushes, the checkpoint and the lease reach the records
#               repository on the owner login from a session on the worker login, which has no
#               access to it, and the team home's git asks for any other repository as the global
#               config says. Otherwise fails, its fix team-bootstrap, whose machine stage sets
#               them, while bin/lib/worker-login names the worker login, and only warns while it
#               names none (or cannot be read), when the machine's own login reaches the records
#               anyway. Left out while the team home line fails.
# shellcheck shell=bash
# shellcheck disable=SC2154 # home_ok, from the team home check
# reads state from: 080-team-home.sh

if ((home_ok)); then
  home_login_gh=$(command -v gh) || home_login_gh=''
  home_login_key=$(team_home_helper_key)
  mapfile -t home_login_helpers < <(git -C "$TEAM_HOME" config --local --get-all "$home_login_key" || true)
  home_login_path=$(git -C "$TEAM_HOME" config --local --bool --get credential.useHttpPath || true)
  home_login_host=$(git -C "$TEAM_HOME" config --local --get-all credential.https://github.com.helper || true)
  # Counted first, since $(...) drops the newline a third, empty value would add.
  if [[ -n $home_login_gh && $home_login_path == true && $home_login_host != *"$(owner_git_helper_start)"* ]] &&
    ((${#home_login_helpers[@]} == 2)) &&
    [[ $(printf '%s\n' "${home_login_helpers[@]}") == "$(owner_git_helpers "$home_login_gh")" ]]; then
    report "team home login" PASS "its git asks $(tilde "$home_login_gh") on the owner login for the records repository's URL"
  else
    home_login_why="the team home's git does not name the owner login for the records repository's URL alone"
    if home_login_worker=$(worker_login 2>/dev/null) && [[ -n $home_login_worker ]]; then
      report "team home login" FAIL "$home_login_why" team-bootstrap
    else
      report "team home login" WARN "$home_login_why, which it needs once bin/lib/worker-login names the worker login" team-bootstrap
    fi
  fi
fi
