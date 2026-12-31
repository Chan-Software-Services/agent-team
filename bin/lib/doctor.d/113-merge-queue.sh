# merge queue   Each registered project whose base has a merge queue, by its rules read from GitHub
#               on the owner login (base_rules in bin/lib/team.sh: its classic protection and its
#               rulesets): fails naming the first problem of each such project: a check of the
#               registry's required_checks the base does not require, each one missing named (the
#               team's own project alone, own_projects), the queue's merge method not the registry's
#               merge_method, the strict rule (a branch up to date before it merges) on, classic
#               protection left on the base beside the ruleset, the code scanning roll-up CodeQL
#               required (from GitHub Advanced Security, integration 57789, or from no integration),
#               which GitHub posts only on a pull request, never on a trial commit, a required check
#               named "Analyze (<language>)" while the repository's CodeQL default setup is
#               configured (read on the owner login, 30 seconds bounded, only for a base requiring
#               such a check), which runs nothing on a trial commit and refuses the workflow's
#               uploads, or, while the reviewer App is on, for a project that is the team's own or
#               that bin/lib/review-app-repos lists (own_projects), agent-review pinned to the App's
#               id missing from the required checks. Fails too for the team's own project when its
#               base has no queue, an unprotected one included, since CI runs every test before a
#               merge only on the queue's trial commit. Each fix is Daniel's step 6 of
#               sops/merging.md, but for a listed project's missing pin, step 3 of its "Other
#               projects behind the reviewer App". A base whose rules, or a repository whose default
#               setup, cannot be read fails too, with the github login line's fix. Passes naming
#               each project with a queue and the queue's settings, its merge method, the most
#               entries it builds and merges at once and its check timeout ("conventioner (dev on
#               <repo>: merge, build 2, merge 5, timeout 240 min)"), each project the App posts for
#               adding the App's pin, or saying none has one; any other project's base with no
#               queue is not named. Nothing is read while team project refuses the registry, which
#               is the projects line's, or bin/lib/review-app or, with the App on,
#               bin/lib/review-app-repos is malformed, which is the review app line's.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's

# The state of <repo>'s CodeQL default setup ("configured" or "not-configured"), read on the
# caller's login and bounded to 30 seconds; fails writing "gh api <path>: <why>" to $err:
# code_scanning_setup <repo>
code_scanning_setup() {
  local path="repos/$1/code-scanning/default-setup" reply rc=0 why
  reply=$(bounded 30 gh api "$path" 2>"$err" </dev/null) || rc=$?
  if ((rc == 0)) && jq -er '.state | strings' <<<"$reply" 2>/dev/null; then return 0; fi
  why=$(grep -m1 . "$err" || if ((rc == 124)); then echo "no answer in 30 seconds"
  elif ((rc == 0)); then echo "no state in its answer"; else echo "exit $rc"; fi)
  printf 'gh api %s: %s\n' "$path" "$why" >"$err"
  return 1
}

merge_queue_check() {
  local own app project repo base method rules is_own checks problem kind pinned fields setup settings queued=() reasons=() fixes=() joined
  # {projects, listed, app}: the team's own projects, those the App posts for beside them, and the
  # App's id, null while it is off.
  if ! own=$(own_projects 2>"$err") || ! project_registry --list 2>/dev/null; then
    if [[ $(first_error) == *"/review-app-repos is not one <owner>/<name> line per repository" ]]; then
      report "merge queue" PASS "not read, since bin/lib/review-app-repos cannot be read, which the review app line says"
    else
      report "merge queue" PASS "not read, since the registry or bin/lib/review-app cannot be read, which the projects and review app lines say"
    fi
    return
  fi
  app=$(jq -r '.app // empty' <<<"$own")
  while IFS= read -r project; do
    [[ -n $project ]] || continue
    project_registry "$project" 2>/dev/null || continue
    mapfile -d '' -t fields < <(jq --raw-output0 '.repo, .base, .merge_method' <<<"$registry_reply")
    # The registry's repo at the end of its moves (bin/lib/repo-moves.json), where GitHub has it
    # now.
    repo=$(canonical_repo "${fields[0]}") base=${fields[1]} method=${fields[2]}
    if ! rules=$(with_owner_login base_rules "$repo" "$base" 2>"$err"); then
      reasons+=("$base's rules on $repo cannot be read from GitHub: $(first_error)")
      fixes+=("the github login line's fix, then run team-doctor again")
      continue
    fi
    is_own=$(jq --arg project "$project" '.projects | index($project) != null' <<<"$own")
    if ! jq -e '.queue != null' <<<"$rules" >/dev/null; then
      [[ $is_own == true ]] || continue
      reasons+=("$base on $repo, the team's own base, has no merge queue, so nothing runs every test before a merge, which CI does only on the queue's trial commit")
      fixes+=("Daniel takes step 6 of sops/merging.md on $repo, the merge queue set in $base's ruleset")
      continue
    fi
    # The default setup matters only to a base requiring the advanced workflow's Analyze checks.
    setup=''
    if jq -e 'any(.required[]?; .context | startswith("Analyze ("))' <<<"$rules" >/dev/null; then
      if ! setup=$(with_owner_login code_scanning_setup "$repo"); then
        reasons+=("$repo's CodeQL default setup cannot be read from GitHub: $(first_error)")
        fixes+=("the github login line's fix, then run team-doctor again")
        continue
      fi
    fi
    # The checks the queue has to require: the registry's, for the team's own project alone.
    checks='[]'
    [[ $is_own != true ]] || checks=$(jq -c '.required_checks' <<<"$registry_reply")
    # own, listed or nothing: whether the App posts the project's agent-review, and why.
    pinned=$(jq -r --arg project "$project" 'if .app == null then empty elif .projects | index($project) then "own"
      elif .listed // [] | index($project) then "listed" else empty end' <<<"$own")
    # The first problem as "<kind>\t<reason>\t<what step 6 sets>", or nothing; kind is pin for the
    # App's missing pin, else step.
    problem=$(jq -r --arg method "$method" --arg base "$base" --arg repo "$repo" --arg app "$app" --arg setup "$setup" --arg pinned "$pinned" --argjson checks "$checks" '
      "\($base)'"'"'s merge queue on \($repo)" as $queue
      | [.required[]?.context] as $required
      | first(
          ($checks | map(select(IN($required[]) | not)) | select(length > 0) | join(", ")
            | "\($queue) does not require \(.) of the registry'"'"'s required_checks, so GitHub does not hold a trial commit to them all\t\(.) required in \($base)'"'"'s ruleset"),
          (select((.queue.merge_method // "" | ascii_downcase) != $method)
            | "\($queue) merges with \(.queue.merge_method // "no method" | ascii_downcase), not \($method), the registry'"'"'s merge_method\tthe queue'"'"'s merge method \($method | ascii_upcase) in \($base)'"'"'s ruleset"),
          (select(.strict)
            | "\($queue) stands beside a strict rule, which holds each PR until its branch is up to date with \($base)\tthe strict rule off in \($base)'"'"'s ruleset, and its classic protection removed"),
          (select(.classic)
            | "\($queue) stands beside \($base)'"'"'s classic protection, which the ruleset replaces\t\($base)'"'"'s classic protection removed"),
          (select(any(.required[]?; .context == "CodeQL" and (.app_id == null or .app_id == 57789)))
            | "\($queue) requires the code scanning roll-up CodeQL, which GitHub posts only on a pull request, never on a trial commit\tthe CodeQL workflow'"'"'s Analyze (<language>) checks required in its place, and a code_scanning rule, in \($base)'"'"'s ruleset"),
          (select($setup == "configured")
            | [.required[] | .context | select(startswith("Analyze ("))] | unique
            | "\($queue) requires \(join(", ")) while CodeQL'"'"'s default setup is configured, which runs nothing on a trial commit and refuses the workflow'"'"'s uploads\tCodeQL'"'"'s default setup turned off on \($repo)"),
          (select($pinned != "")
            | select(any(.required[]?; .context == "agent-review" and .app_id == ($app | tonumber)) | not)
            | "pin\t\($queue) stands beside required checks without agent-review from the reviewer App \($app), so GitHub does not hold its check\tagent-review pinned to App \($app) in \($base)'"'"'s required checks"),
          empty) | if startswith("pin\t") then . else "step\t\(.)" end' <<<"$rules") || {
      reasons+=("$base's rules on $repo could not be judged")
      fixes+=("run team-doctor again")
      continue
    }
    if [[ -z $problem ]]; then
      settings=$(jq -r '.queue | "\(.merge_method // "no method" | ascii_downcase), build \(.max_entries_to_build // "unset"), merge \(.max_entries_to_merge // "unset"), timeout \(.check_response_timeout_minutes // "unset") min"' <<<"$rules")
      if [[ -n $pinned ]]; then
        queued+=("$project ($base on $repo: $settings, agent-review pinned to the reviewer App $app)")
      else
        queued+=("$project ($base on $repo: $settings)")
      fi
      continue
    fi
    kind=${problem%%$'\t'*} problem=${problem#*$'\t'}
    reasons+=("${problem%%$'\t'*}")
    if [[ $kind == pin && $pinned == listed ]]; then
      fixes+=("Daniel pins agent-review to App $app in $base's required checks on $repo, step 3 of sops/merging.md's \"Other projects behind the reviewer App\"")
    else
      fixes+=("Daniel takes step 6 of sops/merging.md on $repo, ${problem#*$'\t'}")
    fi
  done <<<"$registry_reply"

  if ((${#reasons[@]})); then
    report "merge queue" FAIL "$(printf '%s; ' "${reasons[@]}" | sed 's/; $//')" "$(printf '%s; ' "${fixes[@]}" | sed 's/; $//')"
  elif ((${#queued[@]})); then
    joined=$(printf '%s, ' "${queued[@]}")
    report "merge queue" PASS "${joined%, }: each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  else
    report "merge queue" PASS "no registered project's base has a merge queue"
  fi
}
merge_queue_check
