# team home push
#               Whether a worker's GitHub credential may write to the records repository (the team
#               home's origin, team_home_url in bin/lib/team.sh), whose every branch (dev, lease,
#               wip/*) a resuming machine reads, by asking GitHub what each may do, never by reading
#               a credential. Its findings, each from GitHub on the login named, every call bounded
#               to 30 s: the worker login (on that login) reaches the records repository with push;
#               the reviewer App's installation on the records repository's owner (on the owner
#               login, orgs/<owner>/installations) holds contents or administration write; a deploy
#               key of the records repository (on the owner login) is not read-only. Fails on the
#               first finding, with Daniel's fix, or when GitHub does not answer one of those
#               questions; warns, where it would pass, while bin/lib/worker-login names no login,
#               since every session then runs on the machine's own login, the owner's, which the
#               team home's own pushes need, until Daniel sets up the worker login. Left out while
#               bin/lib/worker-login or bin/lib/review-app is malformed, or the worker login's file
#               is not usable here, which the worker login and review app lines name.
#               Other Apps installed on the owner are not judged: GitHub lists the repositories an
#               installation chose only to that App's own token.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's

team_home_push_check() {
  local records owner login app app_id reply installation writes keys key doc='sops/machine-setup.md, "The worker login"'
  login=$(worker_login 2>/dev/null) || return 0
  if [[ -n $login ]] && worker_login_problem >/dev/null; then return 0; fi
  app=$(review_app 2>/dev/null) || return 0
  records=$(team_home_url) records=${records#https://github.com/} records=${records%.git}
  owner=${records%%/*}

  # The worker login: GitHub answers it 404 for a repository it cannot see.
  if [[ -n $login ]]; then
    if ! reply=$(with_worker_login bounded 30 gh api "repos/$records" 2>"$err" </dev/null); then
      if ! grep -q '(HTTP 404)' "$err"; then
        report "team home push" FAIL "GitHub did not answer what the worker login may do on $records: $(first_error)" \
          "run team-doctor again once GitHub answers"
        return
      fi
    elif ! jq -e '.permissions.push == false' <<<"$reply" >/dev/null 2>&1; then
      report "team home push" FAIL "the worker login $login may push to $records" \
        "Daniel removes $login's access to $records on GitHub"
      return
    fi
  fi

  # The reviewer App: what its installation on the records repository's owner may write.
  if [[ -n $app ]]; then
    read -r app_id _ <<<"$app"
    if ! reply=$(with_owner_login bounded 30 gh api --paginate "orgs/$owner/installations" \
      --jq '.installations[]' 2>"$err" </dev/null); then
      report "team home push" FAIL "GitHub did not answer what the reviewer App may do on $owner: $(first_error)" \
        "the github login line's fix, then run team-doctor again"
      return
    fi
    if ! installation=$(jq -sc --argjson id "$app_id" 'map(select(.app_id == $id)) | first // empty' <<<"$reply" 2>/dev/null); then
      report "team home push" FAIL "GitHub's list of the App installations on $owner is not JSON" \
        "the github login line's fix, then run team-doctor again"
      return
    fi
    writes=$(jq -r '.permissions // {} | to_entries[] | select(.key == "contents" or .key == "administration")
      | select(.value == "write") | .key' <<<"${installation:-null}" | paste -sd ' ' - | sed 's/ / and /')
    if [[ -n $writes ]]; then
      report "team home push" FAIL "the reviewer App's installation on $owner holds $writes write, which may push to $records" \
        "Daniel takes $writes back to no access in the App's permissions, leaving checks write and metadata read"
      return
    fi
  fi

  # The records repository's deploy keys: one that is not read-only pushes.
  if ! keys=$(with_owner_login bounded 30 gh api --paginate "repos/$records/keys" --jq '.[]' 2>"$err" </dev/null); then
    report "team home push" FAIL "GitHub did not answer which deploy keys $records has: $(first_error)" \
      "the github login line's fix, then run team-doctor again"
    return
  fi
  if ! key=$(jq -sr 'map(select(.read_only != true)) | first // empty | "\(.title) (\(.id))"' <<<"$keys" 2>/dev/null); then
    report "team home push" FAIL "GitHub's list of the deploy keys of $records is not JSON" \
      "the github login line's fix, then run team-doctor again"
    return
  fi
  if [[ -n $key ]]; then
    report "team home push" FAIL "the deploy key $key may push to $records" \
      "Daniel removes that deploy key of $records on GitHub"
    return
  fi

  if [[ -z $login ]]; then
    report "team home push" WARN "the worker login is off, so every session runs on the machine's own GitHub login, the owner's, which the team home's own pushes need" \
      "Daniel sets up the worker login, as $doc says"
    return
  fi
  local said="the worker login $login cannot push there"
  [[ -z $app ]] || said+=", the reviewer App's installation holds no contents or administration write"
  report "team home push" PASS "no worker credential may push to $records: $said, and no deploy key writes"
}
team_home_push_check
