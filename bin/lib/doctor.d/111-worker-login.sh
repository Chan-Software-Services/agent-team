# worker login  The GitHub login the team's sessions run on (worker_login in
#               bin/lib/github-login.sh), its steps in order, stopping at the first that fails:
#               passes saying it is off with no bin/lib/worker-login; else fails on a malformed
#               bin/lib/worker-login, on its file ~/.config/agent-team/gh-worker/hosts.yml not
#               usable (missing, not a file, empty or off mode 600; no byte of it read), on git's
#               global helpers for github.com being anything but an empty value then one gh auth
#               git-credential, on GitHub refusing it, on its login being another than the
#               constant's or the owner login's own, on git answering for github.com with another
#               login, on its token holding a scope beyond WORKER_TOKEN_SCOPES, on the records
#               repository answering it anything but 404 (or GitHub giving no answer there), and,
#               per registered project, on it not pushing to the repository or administering it, and
#               on a public organisation repository whose base (or main, when it has one that is not
#               the base) rulesets do not hold it off, a deletion included (worker_branch_refusal:
#               open), so it could push to it, merge into it or delete it, where github_restricts
#               (bin/lib/github-login.sh, which team-repo-create uses too) says GitHub can restrict
#               the repository. For an open branch whose rules hold an update rule, which
#               team-repo-create --setup-only adds nothing for, the fix names that ruleset (the
#               lowest the login never bypasses) for Daniel to add "Restrict deletions" to, or,
#               where the login bypasses every update ruleset, to take its bypass from the lowest,
#               adding the rule too where none would then hold the login, unless that ruleset
#               targets a branch other than the base and main (~DEFAULT_BRANCH read as the
#               repository's default branch, its exclude list not read), which sessions push to
#               under the bypass: there Daniel adds a ruleset on the branch alone. For any other
#               open branch it is team-repo-create --setup-only on Daniel's word, which adds a
#               ruleset that holds the worker login off each of the base and main that has no
#               update rule yet, and so names a main the repository does not have too, whose
#               ruleset that command adds as well; an open queued base, which takes no update
#               ruleset and which that command skips, has sops/machine-setup.md's section as its
#               fix. Base and main are given one fix where it is the same, else each by name.
#               Passes naming each queued base the reviewer App's check holds, where the login can
#               queue a pull request that check passed. Warns, where it would pass, on a token
#               GitHub names no scopes for (no classic token), on each update ruleset of a base
#               held off the worker login, with no merge queue, that does not exempt the owner
#               login, as team-merge's plain merge needs (sops/machine-setup.md, "What holds each
#               base and main"), on each branch no ruleset holds it off, named, of a private
#               repository or a personal account's, which GitHub cannot restrict, and on macOS
#               with a no-mistakes project registered, since the gate's daemon there runs on the
#               machine's own login. It reads the rules of each base held off the worker login by
#               an update ruleset and, where they hold no merge queue, each of those rulesets, on
#               the owner login, and fails where that login cannot. Every GitHub call is bounded
#               to 30 s; the token is never printed.
# shellcheck shell=bash
# shellcheck disable=SC2154 # err and os, the doctor's and the os check's
# reads state from: 010-os.sh

# The login git answers for github.com on the worker login, asked of GitHub with the password git
# gives, which reaches gh only through git_token_login's environment and is never printed:
# worker_git_login <dir>, git run in <dir>, outside every checkout, so only the global helpers
# answer. On failure, its reason is the first line of $err.
worker_git_login() {
  local git_dir=$1 git_answer git_line git_password=''
  if ! git_answer=$(printf 'protocol=https\nhost=github.com\n\n' |
    GIT_TERMINAL_PROMPT=0 with_worker_login bounded 30 git -C "$git_dir" credential fill 2>"$err"); then
    echo "git finds no login for github.com on the worker login: $(first_error)" >"$err"
    return 1
  fi
  while IFS= read -r git_line; do
    [[ $git_line != password=* ]] || git_password=${git_line#password=}
  done <<<"$git_answer"
  if [[ -z $git_password ]]; then
    echo "git finds no login for github.com on the worker login: its answer holds no password" >"$err"
    return 1
  fi
  if ! with_worker_login git_token_login </dev/null 2>"$err"; then
    echo "GitHub refuses the login git answers with: $(first_error)" >"$err"
    return 1
  fi
}

# gh api user's login for the password git gave (worker_git_login's git_password), on the worker
# login's environment but for GH_TOKEN, which gh reads before its directory: git_token_login
git_token_login() {
  export GH_TOKEN=$git_password
  bounded 30 gh api user --jq .login
}

# The update rulesets of <base> that do not exempt the owner login, a line for each, in id order:
# "<id> <answer> <shared> <name>", <shared> being main where the ruleset's include list names
# refs/heads/main and <base> is another branch, else -. It names none for a queued base: the update
# rule refuses GitHub's merge queue whatever the owner's bypass (sops/machine-setup.md, "What holds
# each base and main"). On failure, its reason is the first line of $err:
# worker_owner_bypass <repo> <base>
worker_owner_bypass() {
  local repo=$1 base=$2 rules ids ruleset id
  rules=$(with_owner_login bounded 30 gh api "repos/$repo/rules/branches/$base" --paginate 2>"$err" </dev/null) || return 1
  ! github_queued "$rules" 2>/dev/null || return 0
  ids=$(jq -rs 'add // [] | map(select(.type == "update") | .ruleset_id) | unique[]' <<<"$rules" 2>"$err") || return 1
  for id in $ids; do
    ruleset=$(with_owner_login bounded 30 gh api "repos/$repo/rulesets/$id" 2>"$err" </dev/null) || return 1
    jq -r --arg base "$base" --arg id "$id" 'select(.current_user_can_bypass != "exempt")
      | (.conditions.ref_name.include // [] | index("refs/heads/main")) as $main
      | "\($id) \(.current_user_can_bypass) \(if $base != "main" and $main != null then "main" else "-" end) \(.name)"' \
      <<<"$ruleset" 2>"$err" || return 1
  done
}

# Adds one warning to the check's line, and its fix unless the line has it already, on the caller's
# warn and warn_fix: worker_warn <item> [<fix>]
worker_warn() {
  warn+=("$1")
  [[ -z ${2:-} || "; $warn_fix; " == *"; $2; "* ]] || warn_fix+=${warn_fix:+; }$2
}

# The change to a ruleset that ends the FAIL of an open branch whose rules hold an update rule, for
# which team-repo-create --setup-only adds no ruleset; nothing for a branch whose rules hold none.
# It names the lowest update ruleset the worker login never bypasses, else the lowest one, whose
# bypass goes unless the ruleset targets a branch other than <base> and main (~DEFAULT_BRANCH read
# as <default branch> where that is not empty, the exclude list not read; no conditions in its
# answer count as these branches alone): sessions push to that one under the bypass, so <branch>
# gets a ruleset of its own, Repository admin "Exempt" on <base>, which team-merge's plain merge
# needs, and "Always" on a main that is not <base>. On failure, its reason is the first line of
# $err:
# worker_ruleset_change <repo> <rules> <login> <base> <branch> <default branch>
worker_ruleset_change() {
  local repo=$1 login=$3 base=$4 branch=$5 default=$6 rules lowest id deletion ruleset name others mode add=''
  rules=$(jq -cs 'add // []' <<<"$2" 2>"$err") || return 1
  lowest=$(jq -r 'map(select(.type == "update") | .ruleset_id) | min // empty' <<<"$rules" 2>"$err") || return 1
  [[ -n $lowest ]] || return 0
  id=$(worker_unbypassed_ruleset "$repo" "$rules" update 2>"$err") || return 1
  ruleset=$(with_worker_login bounded 30 gh api "repos/$repo/rulesets/${id:-$lowest}" 2>"$err" </dev/null) || return 1
  name=$(jq -r .name <<<"$ruleset" 2>"$err") || return 1
  if [[ -n $id ]]; then
    echo "Daniel adds \"Restrict deletions\" to ruleset $id \"$name\""
    return
  fi
  others=$(jq -r --arg base "refs/heads/$base" --arg default "${default:+refs/heads/$default}" '
    [.conditions.ref_name.include // [] | .[]
      | if . == "~DEFAULT_BRANCH" and $default != "" then $default else . end
      | select(. != $base and . != "refs/heads/main")] | join(", ")' <<<"$ruleset" 2>"$err") || return 1
  if [[ -n $others ]]; then
    mode=Always
    [[ $branch != "$base" ]] || mode=Exempt
    echo "Daniel adds a ruleset on $branch alone with Repository admin $mode, which $login does not bypass, and the rules \"Restrict updates\", \"Restrict deletions\" and \"Block force pushes\", since ruleset $lowest \"$name\" also targets $others"
    return
  fi
  # The login bypasses every update rule, so a rule added beside its bypass would hold nothing.
  deletion=$(worker_unbypassed_ruleset "$repo" "$rules" deletion 2>"$err") || return 1
  # A deletion rule is added only where none would hold the login: neither one it never bypasses nor
  # one in this ruleset, which holds once the bypass is gone.
  if [[ -z $deletion ]] &&
    ! jq -e --argjson id "$lowest" 'any(.[]; .type == "deletion" and .ruleset_id == $id)' <<<"$rules" >/dev/null; then
    add=' and adds "Restrict deletions" to it'
  fi
  echo "Daniel removes $login's bypass from ruleset $lowest \"$name\"$add"
}

# The fix of the FAIL on a public organisation repository's open branches, one for all of them where
# it is the same, else each naming its branch: for a branch whose rules hold an update rule, the
# change to that ruleset (worker_ruleset_change); for any other, team-repo-create --setup-only,
# which adds main's ruleset whether or not the base is queued; for a queued base, which that command
# skips, sops/machine-setup.md's section. On the caller's doc and holds; on failure, its reason is
# the first line of $err:
# worker_open_fix <repo> <project> <base> <login> <default branch> <absent main> <open branch>...,
# <default branch> the repository's, empty where its facts name none, and <absent main> main where
# the repository has no such branch, else empty.
worker_open_fix() {
  local repo=$1 project=$2 base=$3 login=$4 default=$5 absent=$6 branch rules base_rules change setup i
  local open=("${@:7}") fixes=() unruled=()
  base_rules=$(with_worker_login bounded 30 gh api "repos/$repo/rules/branches/$base" --paginate 2>"$err" </dev/null) || return 1
  for i in "${!open[@]}"; do
    branch=${open[i]} rules=$base_rules change=''
    [[ $branch == "$base" ]] ||
      rules=$(with_worker_login bounded 30 gh api "repos/$repo/rules/branches/$branch" --paginate 2>"$err" </dev/null) || return 1
    # A queued base takes no update rule, so its fix is the doc's.
    if [[ $branch == "$base" ]] && github_queued "$rules"; then
      fixes[i]=$doc
      continue
    fi
    change=$(worker_ruleset_change "$repo" "$rules" "$login" "$base" "$branch" "$default") || return 1
    if [[ -n $change ]]; then
      fixes[i]="$change, $holds"
    else
      unruled+=("$branch")
    fi
  done
  # The command is named for the open branches with no update rule, and for a main the repository
  # does not have, whose ruleset it adds too: it adds nothing for a branch that has an update rule,
  # and a branch that is not open is held already.
  printf -v setup '%s and ' "${unruled[@]}" ${absent:+"$absent"}
  setup="on Daniel's word, team-repo-create --setup-only $project --word <message id> adds the rulesets that hold the worker login off ${setup% and }, as $doc says"
  for i in "${!open[@]}"; do fixes[i]=${fixes[i]:-$setup}; done
  # The open branches are the base, main or both.
  if [[ ${fixes[0]} == "${fixes[-1]}" ]]; then
    echo "${fixes[0]}"
  else
    echo "for ${open[0]}, ${fixes[0]}; for ${open[1]}, ${fixes[1]}"
  fi
}

worker_login_check() {
  local login problem helpers=() gh_helper reply headers body seen owner_login pushes scope scopes=() extra=() held
  local records project repo base facts refusal fix names=() branches=() branch absent default warn=() warn_fix='' gate=0 count noun
  local queued=() merges unexempt id bypass shared name ruleset holds='as sops/machine-setup.md'\''s "What holds each base and main" says'
  local projects=() fix_new="a new token, as sops/machine-setup.md says" doc='sops/machine-setup.md, "The worker login"'
  local -A repo_of=() base_of=() facts_of=()
  if ! login=$(worker_login 2>"$err"); then
    report "worker login" FAIL "$(first_error)" "give bin/lib/worker-login its one line through a PR to dev"
    return
  fi
  if [[ -z $login ]]; then
    report "worker login" PASS "off, since no bin/lib/worker-login names the account: every session runs on the machine's own GitHub login"
    return
  fi
  if problem=$(worker_login_problem); then
    report "worker login" FAIL "$problem" "$WORKER_LOGIN_RESTORE"
    return
  fi

  # Git's helpers for github.com in a project checkout, the global ones: an empty value, dropping
  # every helper set before it, then gh's, which answers with the session's login. Both forms of
  # gh's path, bare and quoted, are spelled out, since macOS's regex library has no backreference.
  mapfile -t helpers < <(git config --global --get-all credential.https://github.com.helper || true)
  gh_helper="^!(([^']*/)?gh|'([^']*/)?gh') auth git-credential$"
  if ((${#helpers[@]} != 2)) || [[ -n ${helpers[0]} || ! ${helpers[1]} =~ $gh_helper ]]; then
    report "worker login" FAIL "git has another credential helper for github.com, which answers before the worker login" "gh auth setup-git"
    return
  fi

  # The account GitHub reads the worker login as, and its token's scopes, from one call; logins
  # compared in any case, as GitHub compares them.
  if ! reply=$(with_worker_login bounded 30 gh api -i user 2>"$err" </dev/null); then
    report "worker login" FAIL "GitHub refuses the worker login: $(first_error)" "$fix_new"
    return
  fi
  reply=${reply//$'\r'/}
  headers=${reply%%$'\n\n'*} body=${reply#*$'\n\n'}
  seen=$(jq -r '.login // empty' <<<"$body" 2>/dev/null) || seen=''
  if [[ ${seen,,} != "${login,,}" ]]; then
    report "worker login" FAIL "the worker login on this machine is ${seen:-no account}, not $login" "$fix_new"
    return
  fi
  if ! owner_login=$(with_owner_login bounded 30 gh api user --jq .login 2>"$err" </dev/null); then
    report "worker login" FAIL "the owner login's account cannot be read from GitHub: $(first_error)" \
      "the github login line's fix, then run team-doctor again"
    return
  fi
  if [[ ${owner_login,,} == "${login,,}" ]]; then
    report "worker login" FAIL "the worker login on this machine is the owner's account" "$fix_new"
    return
  fi
  if ! pushes=$(worker_git_login "$scratch"); then
    report "worker login" FAIL "$(first_error)" "gh auth setup-git"
    return
  fi
  if [[ ${pushes,,} != "${login,,}" ]]; then
    report "worker login" FAIL "git pushes as $pushes, not the worker login" "gh auth setup-git"
    return
  fi
  scope=$(grep -i -m1 '^x-oauth-scopes:' <<<"$headers" || true)
  # A token GitHub names no scopes for is no classic token, so its scopes cannot be read here.
  if [[ -z $scope ]]; then
    worker_warn "GitHub names no scopes for its token, so it is no classic token and its scopes go unchecked" "$fix_new"
  fi
  IFS=', ' read -ra scopes <<<"${scope#*:}"
  for scope in "${scopes[@]}"; do
    for held in "${WORKER_TOKEN_SCOPES[@]}" ''; do [[ $scope != "$held" ]] || break; done
    [[ -n $held ]] || extra+=("$scope")
  done
  if ((${#extra[@]})); then
    held=$(printf '%s, ' "${WORKER_TOKEN_SCOPES[@]:0:${#WORKER_TOKEN_SCOPES[@]}-1}")
    report "worker login" FAIL "the worker login's token holds $(printf '%s, ' "${scopes[@]}" | sed 's/, $//'), more than ${held%, } and ${WORKER_TOKEN_SCOPES[-1]}" "$fix_new"
    return
  fi

  # The records repository, which the worker login must not see at all.
  records=$(team_home_url) records=${records#https://github.com/} records=${records%.git}
  worker_records_reach
  case $worker_records in
    reaches)
      report "worker login" FAIL "the worker login reaches the records repository" "Daniel removes $login's access to $records on GitHub"
      return
      ;;
    unanswered)
      report "worker login" FAIL "GitHub did not answer whether the worker login reaches the records repository: $worker_records_error" \
        "run team-doctor again once GitHub answers"
      return
      ;;
  esac

  # Each registered project: the worker login pushes to it and administers nothing there.
  if ! project_registry --list 2>"$err"; then
    report "worker login" FAIL "the registry cannot be read: $(first_error)" "the records line's fix, then run team-doctor again"
    return
  fi
  mapfile -t projects < <(grep . <<<"$registry_reply" || true)
  for project in "${projects[@]}"; do
    if ! project_registry "$project" 2>"$err"; then
      report "worker login" FAIL "the registry cannot be read: $(first_error)" "the records line's fix, then run team-doctor again"
      return
    fi
    # The registry's repo at the end of its moves (bin/lib/repo-moves.json), where GitHub has it
    # now.
    repo=$(canonical_repo "$(jq -r .repo <<<"$registry_reply")") base=$(jq -r .base <<<"$registry_reply")
    [[ $(jq -r .delivery <<<"$registry_reply") != no-mistakes ]] || gate=1
    if ! facts=$(with_worker_login bounded 30 gh api "repos/$repo" 2>"$err" </dev/null) ||
      ! jq -e '.permissions.push == true' <<<"$facts" >/dev/null 2>&1; then
      report "worker login" FAIL "the worker login cannot push to $repo" "Daniel gives $login the Write role on $repo, as $doc says"
      return
    fi
    if jq -e '.permissions.admin == true or .permissions.maintain == true' <<<"$facts" >/dev/null; then
      report "worker login" FAIL "the worker login administers $repo" "Daniel gives $login the Write role on $repo, not Maintain or Admin"
      return
    fi
    repo_of[$project]=$repo base_of[$project]=$base facts_of[$project]=$facts
  done

  # And merges into none of its base branches: each project's base, and main when the repository
  # has one that is not the base, each of which a ruleset must hold the worker login off.
  for project in "${projects[@]}"; do
    repo=${repo_of[$project]} base=${base_of[$project]} names=("${base_of[$project]}") branches=() absent=''
    [[ $base == main ]] || names+=(main)
    for branch in "${names[@]}"; do
      if ! refusal=$(worker_branch_refusal "$repo" "$branch" 2>"$err"); then
        report "worker login" FAIL "the branches of $repo cannot be read from GitHub as the worker login: $(first_error)" \
          "run team-doctor again once GitHub answers"
        return
      fi
      [[ $refusal != open ]] || branches+=("$branch")
      [[ $refusal != absent || $branch == "$base" ]] || absent=$branch
      [[ $refusal != 'queued ruleset '* ]] || queued+=("$branch on $repo")
      # team-merge merges into the base on the owner login.
      [[ $branch == "$base" && $refusal == 'ruleset '* ]] || continue
      if ! unexempt=$(worker_owner_bypass "$repo" "$base"); then
        report "worker login" FAIL "the rules of $base on $repo cannot be read from GitHub as the owner login: $(first_error)" \
          "run team-doctor again once GitHub answers"
        return
      fi
      while read -r id bypass shared name; do
        [[ -n $id ]] || continue
        # GitHub's Rulesets page lists a ruleset by its name.
        ruleset="ruleset $id \"$name\""
        fix="Daniel sets Repository admin's bypass to Exempt in $ruleset, $holds"
        [[ $shared != main ]] ||
          fix="Daniel adds a $base ruleset with Repository admin Exempt and the rules \"Restrict updates\", \"Restrict deletions\" and \"Block force pushes\", then removes $base from the targets of $ruleset, keeping main as made, $holds"
        worker_warn "team-merge cannot merge into $base on $repo: $ruleset gives the owner login the bypass $bypass, not exempt" "$fix"
      done <<<"$unexempt"
    done
    ((${#branches[@]})) || continue
    branch=$(printf '%s and ' "${branches[@]}" | sed 's/ and $//')
    if github_restricts "${facts_of[$project]}"; then
      default=$(jq -r '.default_branch // empty' <<<"${facts_of[$project]}")
      if ! fix=$(worker_open_fix "$repo" "$project" "$base" "$login" "$default" "$absent" "${branches[@]}"); then
        report "worker login" FAIL "the branches of $repo cannot be read from GitHub as the worker login: $(first_error)" \
          "run team-doctor again once GitHub answers"
        return
      fi
      report "worker login" FAIL "GitHub does not restrict $branch on $repo to the owner" "$fix"
      return
    fi
    worker_warn "$repo: GitHub cannot restrict $branch here (a private repository, or a personal account's)" "$doc"
  done

  count=${#projects[@]} noun=projects
  ((count != 1)) || noun=project
  if [[ $os == macos ]] && ((gate)); then
    worker_warn "the gate's daemon runs on the machine's own GitHub login on macOS"
  fi
  if ((${#warn[@]})); then
    report "worker login" WARN "$login: pushes to $count $noun and administers none, but $(printf '%s; ' "${warn[@]}" | sed 's/; $//')" "$warn_fix"
  else
    merges="merges into none of their base branches"
    if ((${#queued[@]})); then
      merges=$(printf '%s and ' "${queued[@]}" | sed 's/ and $//')
      merges="and merges into no base branch of theirs but $merges, where it can queue only a pull request carrying the reviewer App's agent-review"
    fi
    report "worker login" PASS "$login: pushes to $count $noun, administers none, $merges"
  fi
}
worker_login_check
