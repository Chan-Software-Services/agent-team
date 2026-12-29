# review app    The reviewer App, whose agent-review check run the team's own project and each
#               project bin/lib/review-app-repos lists merge behind (review_app and
#               review_app_repos in bin/lib/team.sh): passes saying it is off with no
#               bin/lib/review-app, reading no list; else fails on the first of a malformed
#               bin/lib/review-app, its key ~/.config/agent-team/review-app.pem missing, not a file
#               or off mode 600 (no byte of it read), a malformed bin/lib/review-app-repos (read
#               before the registry), no registered project the team's own, or the base of such a
#               project, then of each listed one (own_projects), whose rules, read from GitHub on
#               the owner login (base_rules in bin/lib/team.sh: its classic protection and its
#               rulesets), do not require agent-review from the App's id, a listed project's fix
#               being step 3 of sops/merging.md's "Other projects behind the reviewer App" and the
#               team's own step 6, or that classic protection enforces its required checks for
#               anyone but everyone, or a ruleset of them has a bypass actor. Passes naming each
#               base it read, the listed ones after the team's own; warns, once each passes, naming
#               each repository the list names that no registered project has, compared as own_bar
#               compares them.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's

review_app_check() {
  local app app_id app_slug key=$HOME/.config/agent-team/review-app.pem shown own listed project kind repo base mode rules problem
  local restore="Daniel runs team-secrets restore in their own terminal"
  if ! app=$(review_app 2>"$err"); then
    report "review app" FAIL "$(first_error)" "give bin/lib/review-app its two lines through a PR to dev"
    return
  fi
  if [[ -z $app ]]; then
    report "review app" PASS "off, since no bin/lib/review-app names the reviewer App: the team's own project merges nothing, since its gates need the App's check"
    return
  fi
  read -r app_id app_slug <<<"$app"
  shown=$(tilde "$key")
  local on="the reviewer App $app_slug ($app_id) is on, but its key $shown"
  if [[ ! -e $key ]]; then
    report "review app" FAIL "$on is missing" "$restore"
    return
  elif [[ ! -f $key ]]; then
    report "review app" FAIL "$on is not a file" "move aside what is at $shown, then $restore"
    return
  fi
  mode=$(stat -L -c %a -- "$key")
  if [[ $mode != 600 ]]; then
    report "review app" FAIL "$on is mode $mode, not 600" "Daniel runs chmod 600 $shown"
    return
  fi

  # The list first, so a malformed one is named as itself, never as the registry own_projects reads.
  if ! listed=$(review_app_repos 2>"$err"); then
    report "review app" FAIL "$(first_error)" "give bin/lib/review-app-repos one <owner>/<name> line per repository through a PR to dev"
    return
  fi

  # Each project that is the team's own, then each the list names: its base's rules, as team-merge
  # reads them.
  if ! own=$(own_projects 2>"$err"); then
    report "review app" FAIL "the registry cannot be read: $(first_error)" "the records line's fix, then run team-doctor again"
    return
  fi
  if jq -e '.projects == []' <<<"$own" >/dev/null; then
    report "review app" FAIL "the reviewer App $app_slug ($app_id) is on, but no registered project is the team's own, so no base's rules are read" \
      "register agent-team in projects.toml (team project --help=full)"
    return
  fi
  local where=()
  while IFS=$'\t' read -r kind project; do
    if ! project_registry "$project" 2>"$err"; then
      report "review app" FAIL "the registry cannot be read: $(first_error)" "the records line's fix, then run team-doctor again"
      return
    fi
    # The registry's repo at the end of its moves (bin/lib/repo-moves.json), where GitHub has it
    # now.
    repo=$(canonical_repo "$(jq -r .repo <<<"$registry_reply")") base=$(jq -r .base <<<"$registry_reply")
    if ! rules=$(with_owner_login base_rules "$repo" "$base" 2>"$err"); then
      report "review app" FAIL "$base's rules on $repo cannot be read from GitHub: $(first_error)" \
        "the github login line's fix, then run team-doctor again"
      return
    fi
    problem=$(ledger_jq 'first(review_app_pin_problems($app))
      | if .kind == "pin" then
          "pin\t\($base)'"'"'s protection and rulesets on \($repo) do not require agent-review from the reviewer App \($app), so GitHub does not hold its check"
        elif .kind == "admins" then
          "admins\t\($base)'"'"'s protection on \($repo) enforces its required checks for \(.level), not everyone, so an administrator could merge past them"
        else
          "bypass\t\(.name) (\(.ruleset))\t\($base)'"'"'s \(bypass_text(" on \($repo)"))"
        end' -r --argjson app "$app_id" --arg base "$base" --arg repo "$repo" <<<"$rules") ||
      problem="pin	$base's rules on $repo could not be judged"
    case ${problem%%$'\t'*} in
      pin)
        if [[ $kind == own ]]; then
          report "review app" FAIL "${problem#*$'\t'}" \
            "Daniel takes step 6 of sops/merging.md, agent-review pinned to App $app_id in $base's required checks"
        else
          report "review app" FAIL "${problem#*$'\t'}" \
            "Daniel pins agent-review to App $app_id in $base's required checks on $repo, step 3 of sops/merging.md's \"Other projects behind the reviewer App\""
        fi
        return
        ;;
      admins)
        report "review app" FAIL "${problem#*$'\t'}" "Daniel turns on enforce_admins in $base's protection on $repo"
        return
        ;;
      bypass)
        problem=${problem#*$'\t'}
        report "review app" FAIL "${problem#*$'\t'}" "Daniel removes the bypass actors of ruleset ${problem%%$'\t'*} on $repo"
        return
        ;;
    esac
    where+=("$base's protection and rulesets on $repo")
  done < <(jq -r '(.projects[] | "own\t\(.)"), (.listed[] | "listed\t\(.)")' <<<"$own")
  local joined pass unheld=() registered=()
  joined=$(printf '%s, ' "${where[@]}")
  pass="the reviewer App $app_slug ($app_id) is on: its key $shown is in place with mode 600, and ${joined%, } require agent-review from it, enforced for everyone"

  # Each listed repository no registered project has, compared as the bar compares (app_listed).
  if [[ -n $listed ]]; then
    project_registry --list 2>/dev/null || registry_reply=''
    while IFS= read -r project; do
      [[ -n $project ]] || continue
      project_registry "$project" 2>/dev/null || continue
      registered+=("$(jq -r .repo <<<"$registry_reply")")
    done <<<"$registry_reply"
    mapfile -t unheld < <(ledger_jq '$ARGS.positional as $registered
      | .[] | select([.] as $one | any($registered[]; app_listed($one)) | not)' \
      -r --args "${registered[@]}" < <(jq -Rnc '[inputs | select(. != "")]' <<<"$listed"))
  fi
  if ((${#unheld[@]} == 0)); then
    report "review app" PASS "$pass"
  elif ((${#unheld[@]} == 1)); then
    report "review app" WARN "$pass; bin/lib/review-app-repos lists ${unheld[0]}, which no registered project has, so its agent-review is not held" \
      "register it in projects.toml or remove it from bin/lib/review-app-repos through a PR to dev"
  else
    joined=$(printf '%s, ' "${unheld[@]}")
    report "review app" WARN "$pass; bin/lib/review-app-repos lists ${joined%, }, which no registered project has, so their agent-review is not held" \
      "register them in projects.toml or remove them from bin/lib/review-app-repos through a PR to dev"
  fi
}
review_app_check
