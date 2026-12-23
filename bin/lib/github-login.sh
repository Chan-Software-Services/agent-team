# The GitHub logins, the one place that knows where each lives, sourced by bin/lib/team.sh, so
# every script has it:
#
#   # shellcheck source=bin/lib/github-login.sh
#   source "$TEAM_LIB/github-login.sh"
#
# The worker login is the GitHub account the team's sessions run on, one that pushes branches and
# opens pull requests, named by this checkout's bin/lib/worker-login, a committed constant of
# exactly one login=<name> line, never a registry key, since the registry is a record. With no
# such file the worker login is off and every session runs on the machine's own GitHub login, as
# before. On a machine it is gh's own login file, hosts.yml, in a gh configuration directory of
# its own, ~/.config/agent-team/gh-worker (mode 700, the file mode 600), which team-secrets
# restores as the secret worker-github-login. The owner login is the machine's own gh login, which
# team-merge runs on. The records login is the team home's git's own, limited to one repository: a
# fine-grained token alone on one line of ~/.config/agent-team/records-token (mode 600), which
# team-secrets restores as the secret records-token. The credential helper in the team home's git
# config reads that file and team-secrets save hands it to op; no other script reads it. It
# provides:
#   worker_login           prints the constant's login, or nothing, succeeding, when there is no
#                          bin/lib/worker-login (off); fails, printing nothing and naming the file
#                          on stderr, when the file is anything but one login=<a GitHub login>
#                          line.
#   worker_login_dir       prints the worker login's gh configuration directory.
#   session_login          prints the login this session's gh runs on, as the environment says:
#                          worker when GH_CONFIG_DIR, its trailing slashes cut, is
#                          worker_login_dir, else owner; it reads no file and runs no gh, and
#                          tells no token in GH_TOKEN or GITHUB_TOKEN apart.
#   login_file_problem <file>
#                          prints why a login's file, an absolute path under HOME, is not usable
#                          (missing, not a file, empty, or not mode 600), with ~ for the home
#                          directory, from its type, size and mode alone, never a byte of it;
#                          fails, printing nothing, when it is usable.
#   worker_login_problem   prints why the worker login is not usable on this machine (its
#                          directory or hosts.yml missing, hosts.yml not a file, empty or not mode
#                          600), with ~ for the home directory, reading no byte of the file;
#                          fails, printing nothing, when it is usable.
#   worker_login_env       prints the environment a session gets, one NAME=value per line:
#                          GH_CONFIG_DIR=<worker_login_dir>, GH_TOKEN= and GITHUB_TOKEN= (both
#                          empty, which gh reads as unset, so a token in the launching environment
#                          never wins over the directory); nothing when off; fails as
#                          worker_login does.
#   worker_login_settings_env <login>
#                          prints the env object of a session's settings for <login>,
#                          worker_login's output: {} when it is empty (off), else
#                          worker_login_env's variables; fails, printing nothing, with the
#                          launchers' one refusal on stderr, naming the reason and the fix, when
#                          the login is not usable on this machine.
#   with_worker_login <command>...
#                          runs <command> with worker_login_env's environment, in a subshell, so
#                          the caller's own is unchanged; <command> may be a function, as bounded
#                          is, which timeout alone could not run.
#   worker_gh <arg>...     runs gh with worker_login_env's environment.
#   owner_login_env        prints the names to unset for the owner login, one per line.
#   with_owner_login <command>...
#                          runs <command> with those names unset, in a subshell.
#   owner_gh <arg>...      runs gh with those names unset.
#   use_owner_login        unsets them in the calling shell, for a script that is the owner's
#                          throughout (team-merge).
#   records_login_file     prints the records login's file.
#   records_login_problem  prints why that file is not usable, as login_file_problem does.
#   records_git_helpers    prints the two values of a credential helper key that put a checkout's
#                          git on the records login for the URL the key names, one per line: an
#                          empty one, which drops every helper set before it, then inline sh that
#                          answers get with the token in HOME's records login file. It reads that
#                          file at each call and no login variable, so it answers the same in every
#                          session and from any checkout of the code; when the file is missing or
#                          holds anything but one fine-grained token, it gives no login, names the
#                          file in an error line on stderr and answers quit=1, on which git stops
#                          there and asks no askpass and no terminal for one; on store and erase it
#                          prints nothing and leaves the file alone.
#   login_refused_by <file>
#                          succeeds exactly when git's stderr, in <file>, says that the login it
#                          ran on was refused, or that it had none to give (a credential helper
#                          that told git to quit, as the records login's does), and not that the
#                          repository's host did not answer; it prints nothing.
#   team_home_helper_key   prints the key the team home's own config gives those values,
#                          credential.<team_home_url, bin/lib/team.sh's>.helper, so the records
#                          login answers for the records repository's URL; team-bootstrap sets
#                          it and the doctor's team home login line holds it.
#   team_home_login_set    succeeds exactly when the team home's own config (--local) gives that
#                          key those two values and nothing more, sets credential.useHttpPath to
#                          true, and gives credential.https://github.com.helper no value.
#   records_git_options    sets RECORDS_GIT_OPTIONS to the git -c options that give one call the
#                          team home's own values of that key, with credential.useHttpPath, or to
#                          none while it has none, for a call to the records repository that must
#                          read no checkout's own config.
#   team_home_other_urls   prints each of the first fetch URL and the first push URL of the team
#                          home's origin that names the records repository written otherwise than
#                          team_home_url, which the key above then does not answer for (a rewrite by
#                          a url.<base>.insteadOf entry counts), one line each, four fields
#                          separated by tabs: the words git remote set-url takes before a URL to set
#                          it (origin for the fetch URL, --push origin for a push URL that differs
#                          from it), the URL, why it is not the records repository's, and the fix
#                          where git remote set-url cannot make it (empty where it can): the
#                          git config command for an origin key that holds several values, or the
#                          ones that remove the rewrite (a line saying to remove the entry that
#                          git config --show-origin shows, where none is in a file).
#   team_home_rewrite_removal <url> <words>
#                          prints the git config commands, joined by &&, that remove each rewrite
#                          of <url> from the file it is in; nothing for one not in a file.
#   worker_branch_refusal <repo> <branch>
#                          prints how GitHub, read as the worker login, takes an update of
#                          <repo>'s <branch> from it, a push or a merge, by the active rulesets'
#                          rules the login never bypasses (their current_user_can_bypass is never):
#                          where one of them is a deletion rule, ruleset <id> when one is an update
#                          rule, and queued ruleset <id> when they require a pull request, the
#                          merge queue and agent-review from the reviewer App, so the login can
#                          queue only a pull request that check passed, <id> being the ruleset
#                          requiring the check; absent when there is no such branch; else open.
#                          Every read is bounded by bounded, bin/lib/team.sh's; fails with gh's
#                          error on stderr when GitHub does not answer.
#   github_restricts <repository JSON>
#                          succeeds exactly when GitHub can restrict who updates a branch of the
#                          repository the JSON (the repos API's answer) describes: a public
#                          repository of an organisation, the only kind whose plan has rulesets
#                          that hold a login off a branch; a private repository and a personal
#                          account's cannot. The one home of that rule: the doctor's worker login
#                          line and team-repo-create both call it.
#   github_queued <rules>  succeeds exactly when <rules>, the rules API's answer for a branch (each
#                          page's array), holds a merge_queue rule, so the branch takes no update
#                          rule. When a project's base has one, team-repo-create --setup-only adds
#                          no ruleset for that base, and the worker login line does not name it as
#                          the fix.
#   worker_unbypassed_ruleset <repo> <rules> <type>
#                          prints the first ruleset of <repo> with a <type> rule among <rules> (the
#                          rules API's array) that the worker login never bypasses, or nothing.
#   worker_ruleset_bypass <repo> <id>
#                          prints whether the worker login may bypass the ruleset, as GitHub
#                          answers it.
#   WORKER_TOKEN_SCOPES    an array of the scopes the worker login's token may hold: gh auth login
#                          --with-token refuses a classic token without read:org.
#   WORKER_LOGIN_RESTORE   the doctor's worker login fix while the login's file is not usable
#                          here, by which team-bootstrap puts that line in Daniel's secrets step.
#   RECORDS_LOGIN_RESTORE  the doctor's team home login fix while the records login's file is
#                          missing, empty or off its mode here, by which team-bootstrap puts that
#                          line in the same step.
#   RECORDS_LOGIN_RENEW    the doctor's team home login fix once that file's token does not let the
#                          team home's git push, or is about to expire.
#   LOGIN_VARIABLES        an array of the names that choose a session's GitHub login, which
#                          command-guard's login rows list too.
# shellcheck shell=bash

# shellcheck disable=SC2034 # read by the scripts that source the library
WORKER_TOKEN_SCOPES=(repo workflow read:org)
WORKER_LOGIN_RESTORE="Daniel's own terminal: team-secrets restore"
RECORDS_LOGIN_RESTORE="Daniel's own terminal: team-secrets restore, then team-bootstrap --stage machine"
RECORDS_LOGIN_RENEW="Daniel writes a token again, as the team home's machine/secrets.md says"
LOGIN_VARIABLES=(GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN)

# The worker login's account, from this checkout's bin/lib/worker-login: worker_login
worker_login() {
  local login_file=$TEAM_LIB/worker-login login_lines=()
  [[ -e $login_file ]] || return 0
  if [[ -f $login_file ]]; then mapfile -t login_lines <"$login_file"; fi
  # A GitHub login: letters, digits and single dashes, neither first nor last, at most 39.
  if ((${#login_lines[@]} != 1)) || [[ ! ${login_lines[0]} =~ ^login=[A-Za-z0-9]+(-[A-Za-z0-9]+)*$ ]] ||
    ((${#login_lines[0]} > 6 + 39)); then
    echo "${0##*/}: $login_file is not one login=<a GitHub login> line" >&2
    return 1
  fi
  printf '%s\n' "${login_lines[0]#login=}"
}

# The worker login's gh configuration directory: worker_login_dir
worker_login_dir() {
  printf '%s\n' "$HOME/.config/agent-team/gh-worker"
}

# The login this session's gh runs on, worker or owner: session_login
session_login() {
  local login_dir=${GH_CONFIG_DIR:-}
  while [[ $login_dir == */ ]]; do login_dir=${login_dir%/}; done
  if [[ -n $login_dir && $login_dir == "$(worker_login_dir)" ]]; then echo worker; else echo owner; fi
}

# Why a login's file, an absolute path under HOME, is not usable, from its type, size and mode
# alone, or fails, printing nothing, when it is usable: login_file_problem <file>
login_file_problem() {
  local file_shown=\~/${1#"$HOME"/} file_mode
  if [[ ! -e $1 && ! -L $1 ]]; then
    echo "$file_shown is missing"
  elif [[ ! -f $1 ]]; then
    echo "$file_shown is not a file"
  elif [[ ! -s $1 ]]; then
    echo "$file_shown is empty"
  elif ! file_mode=$(stat -L -c %a -- "$1" 2>/dev/null); then
    echo "$file_shown has no mode stat can read"
  elif [[ $file_mode != 600 ]]; then
    echo "$file_shown is mode $file_mode, not 600"
  else
    return 1
  fi
}

# Why the worker login is not usable on this machine: worker_login_problem
worker_login_problem() {
  local login_dir login_shown
  login_dir=$(worker_login_dir)
  login_shown=\~/${login_dir#"$HOME"/}
  if [[ ! -e $login_dir && ! -L $login_dir ]]; then
    echo "$login_shown is missing"
  elif [[ ! -d $login_dir ]]; then
    echo "$login_shown is not a directory"
  else
    login_file_problem "$login_dir/hosts.yml"
  fi
}

# The environment of a session on the worker login: worker_login_env
worker_login_env() {
  local login_name
  login_name=$(worker_login) || return 1
  [[ -n $login_name ]] || return 0
  printf '%s\n' "GH_CONFIG_DIR=$(worker_login_dir)" GH_TOKEN= GITHUB_TOKEN=
}

# The env object of a session's settings, or the launch's refusal: worker_login_settings_env <login>
worker_login_settings_env() {
  local login_problem
  if [[ -z $1 ]]; then
    echo '{}'
    return 0
  fi
  if login_problem=$(worker_login_problem); then
    echo "${0##*/}: the worker login $1 is not on this machine ($login_problem): Daniel's team-secrets restore brings it (the secret worker-github-login)" >&2
    return 1
  fi
  worker_login_env | jq -Rcn '[inputs | capture("^(?<key>[^=]+)=(?<value>.*)$")] | from_entries'
}

# <command> on the worker login, a function such as bounded too: with_worker_login <command>...
with_worker_login() {
  local login_pairs=() login_env
  login_env=$(worker_login_env) || return 1
  [[ -z $login_env ]] || mapfile -t login_pairs <<<"$login_env"
  (
    ((${#login_pairs[@]} == 0)) || export "${login_pairs[@]}"
    "$@"
  )
}

# gh on the worker login: worker_gh <arg>...
worker_gh() {
  with_worker_login gh "$@"
}

# Whether a ruleset holds the worker login off a branch: worker_branch_refusal <repo> <branch>
worker_branch_refusal() {
  local refusal_errors refusal_protected refusal_rules refusal_ids refusal_id refusal_bypass
  local refusal_app refusal_held refusal_never=()
  refusal_errors=$(team_mktemp) || return 1
  if ! refusal_protected=$(with_worker_login bounded 30 gh api "repos/$1/branches/$2" --jq .protected \
    2>"$refusal_errors" </dev/null); then
    if grep -q '(HTTP 404)' "$refusal_errors"; then
      echo absent
      return 0
    fi
    cat "$refusal_errors" >&2
    return 1
  fi
  # GitHub calls a branch protected once any rule covers it, and refuses the rules read on a
  # private repository whose plan has no rulesets, so only a protected branch is asked for them.
  if [[ $refusal_protected == true ]]; then
    refusal_rules=$(with_worker_login bounded 30 gh api "repos/$1/rules/branches/$2" --paginate </dev/null) || return 1
    refusal_rules=$(jq -cs 'add // []' <<<"$refusal_rules") || return 1
    # Neither an update rule nor a pull request rule refuses a deletion: that takes its own rule.
    refusal_id=$(worker_unbypassed_ruleset "$1" "$refusal_rules" deletion) || return 1
    if [[ -z $refusal_id ]]; then
      echo open
      return 0
    fi
    refusal_id=$(worker_unbypassed_ruleset "$1" "$refusal_rules" update) || return 1
    if [[ -n $refusal_id ]]; then
      echo "ruleset $refusal_id"
      return 0
    fi
    # A queued base takes no update rule, since GitHub's merge queue is refused by it too. It is
    # held when the login bypasses none of a pull request, the queue and agent-review from the
    # reviewer App (review_app in bin/lib/team.sh), which the three may take from any rulesets.
    refusal_app=$(review_app) || return 1
    refusal_held=$(jq -c --arg app "${refusal_app%% *}" '[.[] | select(.type == "pull_request" or .type == "merge_queue"
      or (.type == "required_status_checks" and any(.parameters.required_status_checks[]?;
        .context == "agent-review" and (.integration_id | tostring) == $app)))]' <<<"$refusal_rules") || return 1
    if jq -e '[.[].type] | unique | length == 3' <<<"$refusal_held" >/dev/null; then
      refusal_ids=$(jq -r '[.[].ruleset_id] | unique[]' <<<"$refusal_held") || return 1
      for refusal_id in $refusal_ids; do
        refusal_bypass=$(worker_ruleset_bypass "$1" "$refusal_id") || return 1
        [[ $refusal_bypass != never ]] || refusal_never+=("$refusal_id")
      done
      refusal_held=$(jq -r '[.[] | select(.ruleset_id | tostring | IN($ARGS.positional[]))]
        | if [.[].type] | unique | length == 3
          then "queued ruleset \(first(.[] | select(.type == "required_status_checks")).ruleset_id)"
          else empty end' --args "${refusal_never[@]}" <<<"$refusal_held") || return 1
      if [[ -n $refusal_held ]]; then
        echo "$refusal_held"
        return 0
      fi
    fi
  fi
  echo open
}

# Whether GitHub can restrict a branch of the repository the JSON $1 describes (the header says
# which): github_restricts <repository JSON>
github_restricts() {
  jq -e '.private != true and .owner.type == "Organization"' <<<"$1" >/dev/null 2>&1
}

# Whether a branch is behind a merge queue, from its rules read: github_queued <rules>
github_queued() {
  jq -s -e 'add // [] | any(.[]; .type == "merge_queue")' <<<"$1" >/dev/null
}

# The first ruleset of <repo> with a <type> rule among <rules> that the login never bypasses,
# or nothing: worker_unbypassed_ruleset <repo> <rules> <type>
worker_unbypassed_ruleset() {
  local unbypassed_ids unbypassed_id unbypassed_answer
  unbypassed_ids=$(jq -r --arg type "$3" '[.[] | select(.type == $type) | .ruleset_id] | unique[]' <<<"$2") || return 1
  for unbypassed_id in $unbypassed_ids; do
    unbypassed_answer=$(worker_ruleset_bypass "$1" "$unbypassed_id") || return 1
    if [[ $unbypassed_answer == never ]]; then
      echo "$unbypassed_id"
      return 0
    fi
  done
}

# GitHub's word, read as the worker login, on whether it may bypass <repo>'s ruleset <id>:
# worker_ruleset_bypass <repo> <id>
worker_ruleset_bypass() {
  with_worker_login bounded 30 gh api "repos/$1/rulesets/$2" --jq .current_user_can_bypass </dev/null
}

# The names that, unset, leave gh and git on the owner login, the machine's own: owner_login_env
owner_login_env() {
  printf '%s\n' "${LOGIN_VARIABLES[@]}"
}

# <command> on the owner login, a function such as bounded too: with_owner_login <command>...
with_owner_login() {
  (
    use_owner_login
    "$@"
  )
}

# gh on the owner login: owner_gh <arg>...
owner_gh() {
  with_owner_login gh "$@"
}

# The calling shell on the owner login from here on: use_owner_login
use_owner_login() {
  local login_names=()
  mapfile -t login_names < <(owner_login_env)
  unset "${login_names[@]}"
}

# The records login's file: records_login_file
records_login_file() {
  printf '%s\n' "$HOME/.config/agent-team/records-token"
}

# Why the records login is not usable on this machine: records_login_problem
records_login_problem() {
  login_file_problem "$(records_login_file)"
}

# The credential helpers on the records login: records_git_helpers
# The second value is one line of POSIX sh with no single quote in it, since team-bootstrap prints
# it quoted, and its printf is the shell's own, so the token is no process's argument. On its
# quit=1 git dies repeating the whole helper, so a script that shows git's reason takes the helper's
# own line before it, an error: line like git's: the team-timers probe and the doctor take that line
# as the reason, and team-open passes git's stderr whole, so team-resume's message holds both lines.
records_git_helpers() {
  # shellcheck disable=SC2016 # the helper's own expansions, left to the sh git runs it with
  printf '%s\n' '' '!f() { [ "$1" = get ] || return 0; t=$(cat "$HOME/.config/agent-team/records-token" 2>/dev/null); case $t in *[!A-Za-z0-9_]*) ;; github_pat_?*) printf "username=x-access-token\npassword=%s\n" "$t"; return 0 ;; esac; echo quit=1; echo "error: records login: ~/.config/agent-team/records-token holds no fine-grained token" >&2; }; f'
}

# Whether git's stderr in <file> says the login was refused: login_refused_by <file>
# Its patterns are LOGIN_REFUSED_BY_AS_IN_GITHUB_LOGIN_SH in crates/vcs-github/src/record.rs, which
# also takes the records helper's own line, error: records login: ; a test in that file reads this
# pattern and fails when the two lists differ.
login_refused_by() {
  grep -qiE 'authentication failed|could not read (username|password)|told us to quit|invalid username or password|permission denied \(publickey|returned error: 40[13]|repository not found|access denied|403 forbidden' "$1"
}

# The team home's key for those helpers, the records repository's own URL: team_home_helper_key
team_home_helper_key() {
  local helper_url
  helper_url=$(team_home_url) || return 1
  printf 'credential.%s.helper\n' "$helper_url"
}

# Whether the team home's own config puts its git on the records login for that URL alone:
# team_home_login_set
team_home_login_set() {
  local set_key set_path set_values=()
  set_key=$(team_home_helper_key) || return 1
  mapfile -t set_values < <(git -C "$TEAM_HOME" config --local --get-all "$set_key" || true)
  # Counted first, since $(...) drops the newline a third, empty value would add.
  ((${#set_values[@]} == 2)) || return 1
  [[ $(printf '%s\n' "${set_values[@]}") == "$(records_git_helpers)" ]] || return 1
  set_path=$(git -C "$TEAM_HOME" config --local --bool --get credential.useHttpPath) || return 1
  [[ $set_path == true ]] || return 1
  ! git -C "$TEAM_HOME" config --local --get-all credential.https://github.com.helper >/dev/null
}

# RECORDS_GIT_OPTIONS set to the git -c options that give one call the team home's own values of
# that key, with credential.useHttpPath, or to none while it has none: records_git_options
records_git_options() {
  local records_key records_value
  RECORDS_GIT_OPTIONS=()
  records_key=$(team_home_helper_key) || return 1
  while IFS= read -r -d '' records_value; do
    RECORDS_GIT_OPTIONS+=(-c "$records_key=$records_value")
  done < <(git -C "$TEAM_HOME" config --local --null --get-all "$records_key")
  ((${#RECORDS_GIT_OPTIONS[@]} == 0)) || RECORDS_GIT_OPTIONS+=(-c credential.useHttpPath=true)
}

# The first fetch URL and the first push URL of the team home's origin, each where it names the
# records repository (origin_repo, bin/lib/team.sh) written otherwise than that key's URL, git's
# rewrite by a url.<base>.insteadOf or pushInsteadOf entry counted as a spelling:
# team_home_other_urls One line each, four fields, tab-separated: the words git remote set-url takes
# before a URL, the URL, the reason it is not the records repository's, and the fix when git remote
# set-url cannot make it (empty when it can): git config --replace-all for an origin key that holds
# several values, which set-url refuses to overwrite, and the git config --unset of each rewrite in
# a file for an origin that is the records repository's URL as configured, or else a line saying to
# remove the entry.
team_home_other_urls() {
  local records named fetch push entry words url repo key kind values=() reason fix
  records=$(team_home_url) && named=$(origin_repo "$records") || return 1
  fetch=$(git -C "$TEAM_HOME" remote get-url origin) &&
    push=$(git -C "$TEAM_HOME" remote get-url --push origin) || return 1
  [[ $push != "$fetch" ]] || push=''
  for entry in "origin"$'\t'"$fetch" "--push origin"$'\t'"$push"; do
    words=${entry%%$'\t'*} url=${entry#*$'\t'}
    [[ -n $url && $url != "$records" ]] || continue
    repo=$(origin_repo "$url") || return 1
    [[ ${repo,,} == "${named,,}" ]] || continue
    key=remote.origin.url kind=URL
    [[ $words == origin ]] || key=remote.origin.pushurl kind="push URL"
    mapfile -t values < <(git -C "$TEAM_HOME" config --local --get-all "$key")
    ((${#values[@]} > 0)) || mapfile -t values < <(git -C "$TEAM_HOME" config --local --get-all remote.origin.url)
    reason="the team home's origin $url is not the records repository's URL, which alone its helpers answer for"
    fix=''
    if ((${#values[@]} > 1)); then
      reason="the team home's origin holds ${#values[@]} ${kind}s (${values[*]}), so git remote set-url cannot set the records repository's, which alone its helpers answer for"
      fix="git -C $(printf %q "$TEAM_HOME") config --local --replace-all $key $records"
    elif [[ ${values[0]:-} == "$records" ]]; then
      reason="git's config rewrites the team home's origin $records to $url, which is not the records repository's URL, which alone its helpers answer for"
      fix=$(team_home_rewrite_removal "$records" "$words")
      [[ -n $fix ]] || fix="remove the url.<base>.insteadOf or pushInsteadOf entry that git config --show-origin --get-regexp '^url\\.' shows for it"
    fi
    printf '%s\t%s\t%s\t%s\n' "$words" "$url" "$reason" "$fix"
  done
}

# The git config commands, joined by &&, that remove each url.<base>.insteadOf entry, and each
# pushInsteadOf one for a push URL, whose value starts <url>, from the file it is in; nothing for
# one that is not in a file, each file named by an absolute path, as the team home's own config is:
# team_home_rewrite_removal <url> <words, as team_home_other_urls'>
team_home_rewrite_removal() {
  local origin pair key prefix path command commands=() joined=''
  while IFS=$'\t' read -r origin pair; do
    key=${pair%% *} prefix=${pair#* }
    [[ $origin == file:* && $1 == "$prefix"* ]] || continue
    path=${origin#file:}
    # A file git shows by a relative path is relative to the team home, where git ran.
    [[ $path == /* ]] || path=$TEAM_HOME/$path
    case $key in
      *.insteadof) key=${key%.insteadof}.insteadOf ;;
      *.pushinsteadof) [[ $2 == '--push origin' ]] || continue
        key=${key%.pushinsteadof}.pushInsteadOf ;;
    esac
    commands+=("git config --file $(printf %q "$path") --fixed-value --unset $(printf %q "$key") $(printf %q "$prefix")")
  done < <(git -C "$TEAM_HOME" config --show-origin --get-regexp '^url\..+\.(insteadof|pushinsteadof)$')
  for command in "${commands[@]}"; do joined+=${joined:+ && }$command; done
  [[ -z $joined ]] || printf '%s\n' "$joined"
}
