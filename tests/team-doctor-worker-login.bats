#!/usr/bin/env bats
# shellcheck disable=SC2153 # CODE_CHECKOUT and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the worker login line, each of its steps in order, on a stub gh that answers as
# GitHub would for the login each call runs on (a token's, the worker login's directory's or the
# owner's) and logs the login variables beside each call, real git asking it through the global
# credential helpers, and a stub timeout that logs each bounded call.

load helpers/common
load helpers/doctor

CONVENTIONER_REPO=Chan-Software-Services/Conventioner
DOC='sops/machine-setup.md, "The worker login"'
NEW_TOKEN='fix: a new token, as sops/machine-setup.md says'
HOLDS="as sops/machine-setup.md's \"What holds each base and main\" says"

# The --setup-only fix said to hold the worker login off <branches>: setup_fix <branches>
setup_fix() {
  echo "on Daniel's word, team-repo-create --setup-only conventioner --word <message id> adds the rulesets that hold the worker login off $1, as $DOC says"
}
RULESET_FIX=$(setup_fix "dev and main")

setup() {
  sandbox
  doctor_machine
  only_checks 111-worker-login.sh
  tools_at arch
  worker_login_on
  # Conventioner's base is dev, so its main is asked too; site's is main.
  local registry=$TEAM_HOME/projects.toml
  sed '0,/^base = "main"$/s//base = "dev"/' "$registry" >"$registry.new"
  mv "$registry.new" "$registry"
  # Git's global helpers for github.com, as gh auth setup-git writes them.
  git config --global --add credential.https://github.com.helper ''
  git config --global --add credential.https://github.com.helper '!gh auth git-credential'
  # Everything right: the worker login's token holds repo, workflow and read:org, the records
  # repository answers it 404, it pushes to both projects and administers neither, and every base
  # and main has a ruleset refusing it an update.
  echo 'read:org, repo, workflow' >"$STUB_FIXTURES/scopes"
  echo 404 >"$STUB_FIXTURES/records-status"
  mkdir -p "$STUB_FIXTURES/repos" "$STUB_FIXTURES/branches"
  repo_facts "$CONVENTIONER_REPO" public Organization push
  repo_facts owner/site public User push
  branch_rules "$CONVENTIONER_REPO" dev refused
  branch_rules "$CONVENTIONER_REPO" main refused
  branch_rules owner/site main refused
  # timeout runs its command at once, logging the call (its arguments are the stub's log).
  stub_command timeout
  stub_script timeout <<'EOF'
exec "${@:2}"
EOF
  stub_script gh <<'EOF'
worker_dir=$HOME/.config/agent-team/gh-worker
printf 'GH_CONFIG_DIR=<%s> GH_TOKEN=<%s> GITHUB_TOKEN=<%s>\n' "${GH_CONFIG_DIR-unset}" "${GH_TOKEN-unset}" \
  "${GITHUB_TOKEN-unset}" >>"$STUB_CALLS/gh.env"
# The account this call runs as: its token's, else the worker login directory's, else the owner's.
if [[ -n ${GH_TOKEN:-} ]]; then
  as=${GH_TOKEN#fixture-token-of-} worker=0
elif [[ ${GH_CONFIG_DIR:-} == "$worker_dir" ]]; then
  as=$(cat "$STUB_FIXTURES/worker-as" 2>/dev/null || echo team-worker-bot) worker=1
else
  as=team-owner worker=0
fi
case $* in
  'auth status --hostname github.com') echo "  - Logged in to github.com account $as" ;;
  'auth git-credential get')
    cat >/dev/null
    token=fixture-token-of-team-owner
    ((worker == 0)) || token=$(cat "$STUB_FIXTURES/git-token" 2>/dev/null || echo fixture-token-of-team-worker-bot)
    printf 'protocol=https\nhost=github.com\nusername=x-access-token\npassword=%s\n' "$token" ;;
  'api -i user')
    if [[ -f $STUB_FIXTURES/user.err ]]; then cat "$STUB_FIXTURES/user.err" >&2; exit 1; fi
    # A scopes fixture of "none" is a token GitHub names no scopes for, a fine-grained one.
    if [[ $(cat "$STUB_FIXTURES/scopes") == none ]]; then
      printf 'HTTP/2.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\n\r\n{"login":"%s","id":1}\n' "$as"
    else
      printf 'HTTP/2.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nX-Oauth-Scopes: %s\r\n\r\n{"login":"%s","id":1}\n' \
        "$(cat "$STUB_FIXTURES/scopes")" "$as"
    fi ;;
  'api user --jq .login') echo "$as" ;;
  'api repos/Chan-Software-Services/agent-team-records')
    case $(cat "$STUB_FIXTURES/records-status") in
      404) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
      403) echo "gh: Forbidden (HTTP 403)" >&2; exit 1 ;;
      none) echo "error connecting to api.github.com" >&2; exit 1 ;;
      *) echo '{"full_name": "Chan-Software-Services/agent-team-records"}' ;;
    esac ;;
  'api repos/'*'/rules/branches/'*' --paginate')
    path=${2#repos/}
    branch=$STUB_FIXTURES/branches/${path%/rules/branches/*}/${path##*/}
    if ((worker == 0)) && [[ -f $branch.owner-error ]]; then cat "$branch.owner-error" >&2; exit 1; fi
    cat "$branch.rules" 2>/dev/null || echo '[]' ;;
  'api repos/'*'/rulesets/'*' --jq .current_user_can_bypass')
    path=${2#repos/}
    cat "$STUB_FIXTURES/branches/${path%/rulesets/*}/${path##*/}.bypass" ;;
  'api repos/'*'/rulesets/'*)
    # The whole ruleset, as GitHub answers the login that asks: its own error, and its own bypass.
    path=${2#repos/}
    ruleset=$STUB_FIXTURES/branches/${path%/rulesets/*}/${path##*/}
    error=$ruleset.owner-error bypass=$(cat "$ruleset.owner-bypass" 2>/dev/null || echo exempt)
    ((worker == 0)) || error=$ruleset.error bypass=$(cat "$ruleset.bypass" 2>/dev/null || echo never)
    if [[ -f $error ]]; then cat "$error" >&2; exit 1; fi
    jq -n --argjson id "${path##*/}" --arg bypass "$bypass" \
      --argjson include "$(cat "$ruleset.include" 2>/dev/null || echo '[]')" \
      '{id: $id, name: "holds base \($id)", current_user_can_bypass: $bypass, conditions: {ref_name: {include: $include}}}' ;;
  'api repos/'*'/branches/'*' --jq .protected')
    path=${2#repos/}
    branch=$STUB_FIXTURES/branches/${path%/branches/*}/${path##*/}
    if [[ -f $branch.absent ]]; then echo "gh: Branch not found (HTTP 404)" >&2; exit 1; fi
    if [[ -f $branch.error ]]; then cat "$branch.error" >&2; exit 1; fi
    if [[ -f $branch.rules ]]; then echo true; else echo false; fi ;;
  'api repos/'*)
    facts=$STUB_FIXTURES/repos/${2#repos/}.json
    if [[ ! -f $facts ]]; then echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
    cat "$facts" ;;
  *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# What GitHub's repository read answers the worker login for <repo>: repo_facts <repo>
# <public|private> <Organization|User> <push|pull|admin|maintain> [<default branch>], the fourth
# its role; with no default branch, the answer names none.
repo_facts() {
  mkdir -p "$STUB_FIXTURES/repos/${1%/*}"
  jq -n --arg private "$2" --arg type "$3" --arg role "$4" --arg default "${5:-}" '{private: ($private == "private"),
    owner: {type: $type}, permissions: {admin: ($role == "admin"), maintain: ($role == "admin" or $role == "maintain"),
      push: ($role != "pull"), triage: true, pull: true}} +
    if $default == "" then {} else {default_branch: $default} end' >"$STUB_FIXTURES/repos/$1.json"
}

# What GitHub answers the worker login about <repo>'s <branch>: refused (an active ruleset with an
# update and a deletion rule on it, which the login never bypasses), pushed (such a ruleset, which
# it always bypasses), by-pr (such a ruleset, which it bypasses on a pull request), unruled (rules,
# neither of those), unprotected (no rule at all) or absent (no such branch). The ruleset is 11,
# or 12 on main. GitHub answers the owner login <owner mode> about that ruleset, exempt when none is
# given: branch_rules <repo> <branch> <kind> [<owner mode>]
branch_rules() {
  local dir=$STUB_FIXTURES/branches/$1 id=11 bypass=never
  [[ $2 != main ]] || id=12
  mkdir -p "$dir"
  rm -f "$dir/$2.rules" "$dir/$2.absent" "$dir/$id.owner-bypass" "$dir/$id.include"
  [[ -z ${4:-} ]] || echo "$4" >"$dir/$id.owner-bypass"
  case $3 in
    absent) : >"$dir/$2.absent" && return ;;
    unprotected) return ;;
    unruled) echo '[{"type": "pull_request", "ruleset_id": 1}]' >"$dir/$2.rules" && return ;;
    pushed) bypass=always ;;
    by-pr) bypass=pull_requests_only ;;
  esac
  jq -n --argjson id "$id" '[{type: "pull_request", ruleset_id: 1}, {type: "update", ruleset_id: $id},
    {type: "deletion", ruleset_id: $id}]' >"$dir/$2.rules"
  echo "$bypass" >"$dir/$id.bypass"
}

# A queued base as the reviewer App's check holds it (review_app_on's App, 123456): ruleset 31
# requires a pull request, the merge queue and agent-review from the App and refuses a deletion,
# and the login never bypasses it; <jq filter> changes the rules:
# queued_rules <repo> <branch> [<jq filter>]
queued_rules() {
  local dir=$STUB_FIXTURES/branches/$1
  mkdir -p "$dir"
  rm -f "$dir/$2.absent"
  jq -n '[{type: "pull_request", ruleset_id: 31}, {type: "merge_queue", ruleset_id: 31},
    {type: "required_status_checks", ruleset_id: 31, parameters: {required_status_checks:
      [{context: "test", integration_id: 15368}, {context: "agent-review", integration_id: 123456}]}},
    {type: "deletion", ruleset_id: 31}]' |
    jq "${3:-.}" >"$dir/$2.rules"
  echo never >"$dir/31.bypass"
}

# The worker login line's FAIL with <reason> and <fix>.
fails_with() {
  run_bin -1 team-doctor
  assert_equal "$(line_of 'worker login')" "FAIL worker login: $1; fix: $2"
}

@test "with no bin/lib/worker-login the worker login line passes, saying it is off, and asks GitHub nothing" {
  worker_login_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: off, since no bin/lib/worker-login names the account: every session runs on the machine's own GitHub login"
  assert_equal "$(stub_calls gh)" ""
}

@test "the worker login line fails on a malformed bin/lib/worker-login, naming it, and asks GitHub nothing" {
  echo 'login=' >"$CODE_CHECKOUT/bin/lib/worker-login"
  fails_with "$CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line" \
    "give bin/lib/worker-login its one line through a PR to dev"
  assert_equal "$(stub_calls gh)" ""
}

@test "the worker login line fails on its file missing, empty or off mode 600, with Daniel's restore" {
  local file=$HOME/.config/agent-team/gh-worker/hosts.yml shown=\~/.config/agent-team/gh-worker/hosts.yml
  chmod 644 "$file"
  fails_with "$shown is mode 644, not 600" "Daniel's own terminal: team-secrets restore"
  : >"$file"
  chmod 600 "$file"
  fails_with "$shown is empty" "Daniel's own terminal: team-secrets restore"
  rm "$file"
  fails_with "$shown is missing" "Daniel's own terminal: team-secrets restore"
  assert_equal "$(stub_calls gh)" ""
}

@test "the worker login line fails when git's global helpers for github.com are not an empty value then gh's alone" {
  local key=credential.https://github.com.helper reason="git has another credential helper for github.com, which answers before the worker login"
  git config --global --unset-all "$key"
  fails_with "$reason" "gh auth setup-git"
  git config --global --add "$key" '!gh auth git-credential'
  fails_with "$reason" "gh auth setup-git"
  git config --global --unset-all "$key"
  git config --global --add "$key" ''
  git config --global --add "$key" store
  fails_with "$reason" "gh auth setup-git"
  git config --global --add "$key" '!gh auth git-credential'
  fails_with "$reason" "gh auth setup-git"
  git config --global --unset-all "$key"
  git config --global --add "$key" ''
  git config --global --add "$key" '!gh auth git-credential'
  # gh, alone or by its path, quoted on one side only is not gh's.
  local helper
  for helper in "'gh" "gh'" "'$TOOL_STUBS/gh" "$TOOL_STUBS/gh'"; do
    git config --global --replace-all "$key" "!$helper auth git-credential" '^!'
    fails_with "$reason" "gh auth setup-git"
  done
  assert_equal "$(stub_calls gh)" ""
  # Bare or quoted on both sides, as gh auth setup-git writes it, it is.
  for helper in gh "'gh'" "$TOOL_STUBS/gh" "'$TOOL_STUBS/gh'"; do
    git config --global --replace-all "$key" "!$helper auth git-credential" '^!'
    run_bin -0 team-doctor
    assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  done
}

# A regcomp loaded over the C library's that reads \1 to \9 in an extended regex as the plain digit,
# as macOS's does, which has no backreference there; every other escape is left as it is.
no_backreferences() {
  cat >"$BATS_TEST_TMPDIR/no-backref.c" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <regex.h>
#include <stdlib.h>
#include <string.h>

int regcomp(regex_t *preg, const char *pattern, int cflags) {
  int (*real)(regex_t *, const char *, int) = dlsym(RTLD_NEXT, "regcomp");
  char *read = strdup(pattern), *out = read;
  for (const char *in = pattern; *in; in++) {
    if ((cflags & REG_EXTENDED) && in[0] == '\\' && in[1]) {
      if (in[1] < '1' || in[1] > '9') *out++ = '\\';
      in++;
    }
    *out++ = *in;
  }
  *out = '\0';
  int answer = real(preg, read, cflags);
  free(read);
  return answer;
}
EOF
  cc -shared -fPIC -o "$BATS_TEST_TMPDIR/no-backref.so" "$BATS_TEST_TMPDIR/no-backref.c" -ldl
  export LD_PRELOAD="$BATS_TEST_TMPDIR/no-backref.so${LD_PRELOAD:+ $LD_PRELOAD}"
}

@test "the worker login line passes gh's helper on a regex library with no backreference, as macOS's is" {
  [[ $(command -p uname -s) == Linux ]] || skip "macOS's own regex library has no backreference, so the test above covers it"
  needs_command cc "the case builds a regcomp that reads no backreference"
  no_backreferences
  # The library is the one bash reads its patterns with: \1 is now the digit.
  run -0 bash -c 're="^(a)\\1\$"; [[ a1 =~ $re && ! aa =~ $re ]]'
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  git config --global --replace-all credential.https://github.com.helper "!'$TOOL_STUBS/gh' auth git-credential" '^!'
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

@test "the worker login line fails on GitHub refusing the worker login, with its first error line" {
  printf '%s\n' "gh: Bad credentials (HTTP 401)" "more" >"$STUB_FIXTURES/user.err"
  fails_with "GitHub refuses the worker login: gh: Bad credentials (HTTP 401)" "${NEW_TOKEN#fix: }"
}

@test "the worker login line fails on a login other than the constant's, in any case but its own" {
  echo some-other-bot >"$STUB_FIXTURES/worker-as"
  fails_with "the worker login on this machine is some-other-bot, not team-worker-bot" "${NEW_TOKEN#fix: }"
  echo Team-Worker-Bot >"$STUB_FIXTURES/worker-as"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

@test "the worker login line asks GitHub for a moved repo where it is now, never by the registry's old owner" {
  sed -i "s#^repo = \"$CONVENTIONER_REPO\"\$#repo = \"chanjdaniel/Conventioner\"#" "$TEAM_HOME/projects.toml"
  assert_equal "$(grep -c '^repo = "chanjdaniel/Conventioner"$' "$TEAM_HOME/projects.toml")" 1
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  assert_equal "$(stub_calls gh | jq -r 'join(" ")' | grep -c chanjdaniel || true)" 0
}

@test "the worker login line fails on the owner's own account" {
  worker_login_on Team-Owner
  echo Team-Owner >"$STUB_FIXTURES/worker-as"
  fails_with "the worker login on this machine is the owner's account" "${NEW_TOKEN#fix: }"
  # The owner's account is asked on the owner login, whatever the doctor's session has.
  assert_equal "$(grep -c 'GH_CONFIG_DIR=<unset> GH_TOKEN=<unset> GITHUB_TOKEN=<unset>' "$STUB_CALLS/gh.env")" 1
}

@test "the worker login line fails when git answers for github.com with another login than the worker login" {
  echo fixture-token-of-team-owner >"$STUB_FIXTURES/git-token"
  fails_with "git pushes as team-owner, not the worker login" "gh auth setup-git"
}

@test "the worker login line fails on a token scope beyond repo, workflow and read:org, and passes on fewer" {
  echo 'admin:org, repo, workflow' >"$STUB_FIXTURES/scopes"
  fails_with "the worker login's token holds admin:org, repo, workflow, more than repo, workflow and read:org" "${NEW_TOKEN#fix: }"
  echo 'repo' >"$STUB_FIXTURES/scopes"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

@test "the worker login line warns on a token GitHub names no scopes for, which is no classic token" {
  echo none >"$STUB_FIXTURES/scopes"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "WARN worker login: team-worker-bot: pushes to 2 projects and administers none, but GitHub names no scopes for its token, so it is no classic token and its scopes go unchecked; $NEW_TOKEN"
}

@test "the worker login line says GitHub did not answer when the records repository's call fails with no HTTP status" {
  echo none >"$STUB_FIXTURES/records-status"
  fails_with "GitHub did not answer whether the worker login reaches the records repository: error connecting to api.github.com" \
    "run team-doctor again once GitHub answers"
}

@test "the worker login line fails when the records repository answers the worker login anything but 404" {
  local fix="Daniel removes team-worker-bot's access to Chan-Software-Services/agent-team-records on GitHub"
  echo 200 >"$STUB_FIXTURES/records-status"
  fails_with "the worker login reaches the records repository" "$fix"
  echo 403 >"$STUB_FIXTURES/records-status"
  fails_with "the worker login reaches the records repository" "$fix"
}

@test "the worker login and team home push lines ask GitHub once a run about the records repository, and judge its answer alike" {
  only_checks 111-worker-login.sh 114-team-home-push.sh
  review_app_off
  echo 403 >"$STUB_FIXTURES/records-status"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "FAIL worker login"
  assert_equal "$(line_of 'team home push' | cut -d: -f1)" "FAIL team home push"
  assert_equal "$(stub_calls gh | grep -cFx '["api","repos/Chan-Software-Services/agent-team-records"]')" 1
}

@test "the worker login line fails on a project it cannot push to, or cannot see" {
  repo_facts "$CONVENTIONER_REPO" public Organization pull
  fails_with "the worker login cannot push to $CONVENTIONER_REPO" "Daniel gives team-worker-bot the Write role on $CONVENTIONER_REPO, as $DOC says"
  rm "$STUB_FIXTURES/repos/$CONVENTIONER_REPO.json"
  fails_with "the worker login cannot push to $CONVENTIONER_REPO" "Daniel gives team-worker-bot the Write role on $CONVENTIONER_REPO, as $DOC says"
}

@test "the worker login line fails on a project it administers or maintains" {
  repo_facts owner/site public User admin
  fails_with "the worker login administers owner/site" "Daniel gives team-worker-bot the Write role on owner/site, not Maintain or Admin"
  repo_facts owner/site public User maintain
  fails_with "the worker login administers owner/site" "Daniel gives team-worker-bot the Write role on owner/site, not Maintain or Admin"
}

@test "the worker login line fails on a base or main of a public organisation repository no ruleset refuses it an update or a deletion of" {
  local fails="GitHub does not restrict" dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  # An update rule it bypasses, always or on a pull request alone, refuses it nothing.
  local removes="Daniel removes team-worker-bot's bypass from ruleset 11 \"holds base 11\", $HOLDS"
  branch_rules "$CONVENTIONER_REPO" dev pushed
  fails_with "$fails dev on $CONVENTIONER_REPO to the owner" "$removes"
  branch_rules "$CONVENTIONER_REPO" dev by-pr
  fails_with "$fails dev on $CONVENTIONER_REPO to the owner" "$removes"
  # Nor do other rules alone, nor no rule at all, and both branches are named.
  branch_rules "$CONVENTIONER_REPO" dev unruled
  branch_rules "$CONVENTIONER_REPO" main unprotected
  fails_with "$fails dev and main on $CONVENTIONER_REPO to the owner" "$RULESET_FIX"
  branch_rules "$CONVENTIONER_REPO" dev refused
  # dev is held already, so the command is named for main alone.
  fails_with "$fails main on $CONVENTIONER_REPO to the owner" "$(setup_fix main)"
  # An update rule refuses no deletion: that takes a deletion rule the login never bypasses.
  branch_rules "$CONVENTIONER_REPO" main refused
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  fails_with "$fails dev on $CONVENTIONER_REPO to the owner" "$(deletion_fix 11)"
  echo '[{"type": "update", "ruleset_id": 11}, {"type": "deletion", "ruleset_id": 13}]' >"$dir/dev.rules"
  echo always >"$dir/13.bypass"
  fails_with "$fails dev on $CONVENTIONER_REPO to the owner" "$(deletion_fix 11)"
  echo never >"$dir/13.bypass"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

# The fix that has Daniel add the deletion rule to the stub's ruleset <id>: deletion_fix <id>
deletion_fix() {
  echo "Daniel adds \"Restrict deletions\" to ruleset $1 \"holds base $1\", $HOLDS"
}

@test "the worker login line's fix for a branch with an update rule and no deletion rule names the ruleset to add it to" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  fails_with "GitHub does not restrict dev on $CONVENTIONER_REPO to the owner" "$(deletion_fix 11)"
  # The rule it names, added to that ruleset, ends the FAIL.
  echo '[{"type": "update", "ruleset_id": 11}, {"type": "deletion", "ruleset_id": 11}]' >"$dir/dev.rules"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

@test "the worker login line gives base and main each its own fix where they differ, and one where they do not" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  local fails="GitHub does not restrict dev and main on $CONVENTIONER_REPO to the owner"
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  # --setup-only adds nothing for dev, so it is named for main alone.
  branch_rules "$CONVENTIONER_REPO" main unprotected
  fails_with "$fails" "for dev, $(deletion_fix 11); for main, $(setup_fix main)"
  echo '[{"type": "update", "ruleset_id": 12}]' >"$dir/main.rules"
  fails_with "$fails" "for dev, $(deletion_fix 11); for main, $(deletion_fix 12)"
  # One ruleset holding both branches is named once.
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/main.rules"
  fails_with "$fails" "$(deletion_fix 11)"
}

@test "the worker login line's fix for an update ruleset the login bypasses removes that bypass" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  local fails="GitHub does not restrict dev on $CONVENTIONER_REPO to the owner"
  local removes="Daniel removes team-worker-bot's bypass from ruleset 11 \"holds base 11\""
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  echo always >"$dir/11.bypass"
  fails_with "$fails" "$removes and adds \"Restrict deletions\" to it, $HOLDS"
  # A deletion rule the login never bypasses stands already, in another ruleset.
  echo '[{"type": "update", "ruleset_id": 11}, {"type": "deletion", "ruleset_id": 13}]' >"$dir/dev.rules"
  echo never >"$dir/13.bypass"
  fails_with "$fails" "$removes, $HOLDS"
  # A ruleset that targets the base and main alone, by name or as the default branch, reads so too.
  echo '["refs/heads/dev", "refs/heads/main"]' >"$dir/11.include"
  fails_with "$fails" "$removes, $HOLDS"
  repo_facts "$CONVENTIONER_REPO" public Organization push dev
  echo '["~DEFAULT_BRANCH", "refs/heads/main"]' >"$dir/11.include"
  fails_with "$fails" "$removes, $HOLDS"
}

@test "the worker login line's fix for a bypassed update ruleset that targets other branches too adds a ruleset on the branch alone" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  local fails="GitHub does not restrict dev on $CONVENTIONER_REPO to the owner"
  local adds="Daniel adds a ruleset on dev alone with Repository admin Exempt, which team-worker-bot does not bypass, and the rules \"Restrict updates\", \"Restrict deletions\" and \"Block force pushes\", since ruleset 11 \"holds base 11\" also targets"
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  echo always >"$dir/11.bypass"
  # Sessions push to the other branches under the bypass, so the fix never removes it.
  echo '["~ALL"]' >"$dir/11.include"
  fails_with "$fails" "$adds ~ALL, $HOLDS"
  echo '["refs/heads/dev", "refs/heads/feat/**/*", "refs/heads/main", "refs/heads/fix/**/*"]' >"$dir/11.include"
  fails_with "$fails" "$adds refs/heads/feat/**/*, refs/heads/fix/**/*, $HOLDS"
  # The default branch is another branch where the repository's facts name none, or another one.
  echo '["~DEFAULT_BRANCH"]' >"$dir/11.include"
  fails_with "$fails" "$adds ~DEFAULT_BRANCH, $HOLDS"
  repo_facts "$CONVENTIONER_REPO" public Organization push trunk
  fails_with "$fails" "$adds refs/heads/trunk, $HOLDS"
  # An open main under the same ruleset gets a ruleset of its own, named for main; only the base
  # exempts the role, so a main the team never merges into keeps "Always".
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/main.rules"
  fails_with "GitHub does not restrict dev and main on $CONVENTIONER_REPO to the owner" \
    "for dev, $adds refs/heads/trunk, $HOLDS; for main, ${adds/dev alone with Repository admin Exempt/main alone with Repository admin Always} refs/heads/trunk, $HOLDS"
}

@test "the worker login line names a queued base's section for dev and the ruleset for main" {
  review_app_on
  queued_rules "$CONVENTIONER_REPO" dev
  echo '[{"type": "update", "ruleset_id": 12}]' >"$STUB_FIXTURES/branches/$CONVENTIONER_REPO/main.rules"
  echo never >"$STUB_FIXTURES/branches/$CONVENTIONER_REPO/12.bypass"
  fails_with "GitHub does not restrict main on $CONVENTIONER_REPO to the owner" "$(deletion_fix 12)"
  queued_rules "$CONVENTIONER_REPO" dev 'map(select(.type != "deletion"))'
  fails_with "GitHub does not restrict dev and main on $CONVENTIONER_REPO to the owner" \
    "for dev, $DOC; for main, $(deletion_fix 12)"
}

@test "the worker login line fails with GitHub's error when the ruleset to change cannot be read" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  echo '[{"type": "update", "ruleset_id": 11}]' >"$dir/dev.rules"
  echo "gh: Server Error (HTTP 500)" >"$dir/11.error"
  fails_with "the branches of $CONVENTIONER_REPO cannot be read from GitHub as the worker login: gh: Server Error (HTTP 500)" \
    "run team-doctor again once GitHub answers"
  # The same read gives a bypassed ruleset's targets, so its refusal fails the line the same way.
  echo always >"$dir/11.bypass"
  fails_with "the branches of $CONVENTIONER_REPO cannot be read from GitHub as the worker login: gh: Server Error (HTTP 500)" \
    "run team-doctor again once GitHub answers"
}

@test "the worker login line's ruleset fix names main alone where main is the base" {
  repo_facts owner/site public Organization push
  branch_rules owner/site main unprotected
  fails_with "GitHub does not restrict main on owner/site to the owner" \
    "on Daniel's word, team-repo-create --setup-only site --word <message id> adds the rulesets that hold the worker login off main, as $DOC says"
}

@test "the worker login line passes the rulesets team-repo-create posts, as GitHub answers their rules" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO ref branch fixture id=4100001
  # The branches start with no rule, so only the rulesets clear the FAIL.
  branch_rules "$CONVENTIONER_REPO" dev unprotected
  branch_rules "$CONVENTIONER_REPO" main unprotected
  fails_with "GitHub does not restrict dev and main on $CONVENTIONER_REPO to the owner" "$RULESET_FIX"
  # GitHub answers each branch a ruleset names with its rules, each carrying the ruleset's id,
  # answers the owner login, an admin, the ruleset's own bypass mode, and the worker login, which is
  # not the Repository admin role, bypasses it never.
  for fixture in "$REPO_ROOT"/tests/fixtures/worker-cannot-update-{dev,main}-ruleset.json; do
    for ref in $(jq -r '.conditions.ref_name.include[]' "$fixture"); do
      branch=${ref#refs/heads/}
      jq --argjson id "$id" '[.rules[] | . + {ruleset_id: $id}]' "$fixture" >"$dir/$branch.rules"
    done
    jq -r '.bypass_actors[0].bypass_mode' "$fixture" >"$dir/$id.owner-bypass"
    jq -c '.conditions.ref_name.include' "$fixture" >"$dir/$id.include"
    echo never >"$dir/$id.bypass"
    id=$((id + 1))
  done
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}

@test "the worker login line passes a branch any one of whose update rulesets refuses it" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  echo '[{"type": "update", "ruleset_id": 21}, {"type": "update", "ruleset_id": 22},
    {"type": "deletion", "ruleset_id": 22}]' >"$dir/dev.rules"
  echo always >"$dir/21.bypass"
  echo never >"$dir/22.bypass"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  echo exempt >"$dir/22.bypass"
  fails_with "GitHub does not restrict dev on $CONVENTIONER_REPO to the owner" \
    "Daniel removes team-worker-bot's bypass from ruleset 21 \"holds base 21\" and adds \"Restrict deletions\" to it, $HOLDS"
}

@test "the worker login line passes a queued base the reviewer App's check holds, naming it" {
  review_app_on
  queued_rules "$CONVENTIONER_REPO" dev
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, and merges into no base branch of theirs but dev on $CONVENTIONER_REPO, where it can queue only a pull request carrying the reviewer App's agent-review"
}

@test "the worker login line fails a queued base unless a pull request, the queue and the App's check all hold the login" {
  local fails="GitHub does not restrict dev on $CONVENTIONER_REPO to the owner" filter fix
  # With the reviewer App off, no check of its holds a base.
  queued_rules "$CONVENTIONER_REPO" dev
  fails_with "$fails" "$DOC"
  review_app_on
  # Each of the three rules is needed, agent-review from the App's own id, and the deletion rule.
  for filter in 'map(select(.type != "pull_request"))' 'map(select(.type != "merge_queue"))' \
    'map(select(.type != "required_status_checks"))' 'map(select(.type != "deletion"))' \
    '.[2].parameters.required_status_checks[1] |= del(.integration_id)' \
    '.[2].parameters.required_status_checks[1].integration_id = 15368' \
    '.[2].parameters.required_status_checks[1].context = "review"'; do
    queued_rules "$CONVENTIONER_REPO" dev "$filter"
    # team-repo-create adds no ruleset to a queued base, so it is the fix only with the queue gone.
    fix=$DOC
    [[ $filter != *'!= "merge_queue"'* ]] || fix=$(setup_fix dev)
    fails_with "$fails" "$fix"
  done
  # A ruleset the login can bypass, in any way, holds it to nothing.
  queued_rules "$CONVENTIONER_REPO" dev '.[2].ruleset_id = 32'
  echo pull_requests_only >"$STUB_FIXTURES/branches/$CONVENTIONER_REPO/32.bypass"
  fails_with "$fails" "$DOC"
  echo never >"$STUB_FIXTURES/branches/$CONVENTIONER_REPO/32.bypass"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  # A held queued base with an open main: --setup-only skips the queued base alone, and adds main's.
  branch_rules "$CONVENTIONER_REPO" main unprotected
  fails_with "GitHub does not restrict main on $CONVENTIONER_REPO to the owner" "$(setup_fix main)"
  # An open queued base's own fix stays the section, beside that command for main.
  queued_rules "$CONVENTIONER_REPO" dev 'map(select(.type != "deletion"))'
  fails_with "GitHub does not restrict dev and main on $CONVENTIONER_REPO to the owner" \
    "for dev, $DOC; for main, $(setup_fix main)"
}

# The warn item and the two fixes of a base whose update ruleset does not exempt the owner login:
# the ruleset alone on the base, or holding main too.
owner_item() {
  echo "team-merge cannot merge into $1 on $2: ruleset $3 \"holds base $3\" gives the owner login the bypass $4, not exempt"
}
exempt_fix() {
  echo "Daniel sets Repository admin's bypass to Exempt in ruleset $1 \"holds base $1\", $HOLDS"
}
split_fix() {
  echo "Daniel adds a $1 ruleset with Repository admin Exempt and the rules \"Restrict updates\", \"Restrict deletions\" and \"Block force pushes\", then removes $1 from the targets of ruleset $2 \"holds base $2\", keeping main as made, $HOLDS"
}

# The worker login line's WARN with <items> and <fixes>.
warns_with() {
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "WARN worker login: team-worker-bot: pushes to 2 projects and administers none, but $1; fix: $2"
}

# Each gh call made on the owner login, its arguments on one line.
owner_calls() {
  paste -d' ' <(cut -d' ' -f1 "$STUB_CALLS/gh.env") <(stub_calls gh | jq -r 'join(" ")') |
    sed -n 's/^GH_CONFIG_DIR=<unset> //p'
}

# The owner login's calls with each project's base held by one update ruleset.
owner_reads() {
  cat <<EOF
api user --jq .login
api repos/$CONVENTIONER_REPO/rules/branches/dev --paginate
api repos/$CONVENTIONER_REPO/rulesets/11
api repos/owner/site/rules/branches/main --paginate
api repos/owner/site/rulesets/12
EOF
}

@test "the worker login line warns on a base whose update ruleset does not exempt the owner login" {
  branch_rules "$CONVENTIONER_REPO" dev refused always
  warns_with "$(owner_item dev "$CONVENTIONER_REPO" 11 always)" "$(exempt_fix 11)"
}

@test "the worker login line warns on any owner bypass but exempt, naming it" {
  local bypass
  for bypass in pull_requests_only never; do
    branch_rules "$CONVENTIONER_REPO" dev refused "$bypass"
    warns_with "$(owner_item dev "$CONVENTIONER_REPO" 11 "$bypass")" "$(exempt_fix 11)"
  done
}

@test "the worker login line passes with every base's update ruleset exempting the owner login" {
  branch_rules "$CONVENTIONER_REPO" dev refused exempt
  branch_rules owner/site main refused exempt
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, merges into none of their base branches"
}

@test "the worker login line never reads, on the owner login, a main that is not the base" {
  branch_rules "$CONVENTIONER_REPO" main refused always
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, merges into none of their base branches"
  assert_equal "$(owner_calls)" "$(owner_reads)"
}

@test "the worker login line warns on a base that is main, which it never splits" {
  branch_rules owner/site main refused always
  echo '["refs/heads/main"]' >"$STUB_FIXTURES/branches/owner/site/12.include"
  warns_with "$(owner_item main owner/site 12 always)" "$(exempt_fix 12)"
}

@test "the worker login line names only the update rulesets of a base that do not exempt the owner login" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO
  echo '[{"type": "update", "ruleset_id": 21}, {"type": "update", "ruleset_id": 22},
    {"type": "deletion", "ruleset_id": 22}]' >"$dir/dev.rules"
  echo never >"$dir/21.bypass"
  echo never >"$dir/22.bypass"
  echo always >"$dir/22.owner-bypass"
  warns_with "$(owner_item dev "$CONVENTIONER_REPO" 22 always)" "$(exempt_fix 22)"
}

@test "the worker login line reads nothing of a queued base on the owner login" {
  review_app_on
  queued_rules "$CONVENTIONER_REPO" dev
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, and merges into no base branch of theirs but dev on $CONVENTIONER_REPO, where it can queue only a pull request carrying the reviewer App's agent-review"
  assert_equal "$(owner_calls)" "$(owner_reads | grep -v "$CONVENTIONER_REPO")"
}

# Exempt does not help there, since the rule refuses GitHub's merge queue too.
@test "the worker login line gives no owner fix for a queued base that still carries its update ruleset" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO include
  review_app_on
  queued_rules "$CONVENTIONER_REPO" dev '. + [{type: "update", ruleset_id: 11}]'
  echo never >"$dir/11.bypass"
  echo always >"$dir/11.owner-bypass"
  for include in '["refs/heads/dev"]' '["refs/heads/dev", "refs/heads/main"]'; do
    echo "$include" >"$dir/11.include"
    run_bin -0 team-doctor
    assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, merges into none of their base branches"
  done
}

@test "the worker login line fails where the owner login cannot read a base's rules or a ruleset of them" {
  local dir=$STUB_FIXTURES/branches/$CONVENTIONER_REPO file
  local reason="the rules of dev on $CONVENTIONER_REPO cannot be read from GitHub as the owner login"
  for file in dev.owner-error 11.owner-error; do
    printf '%s\n' "gh: Server Error (HTTP 502)" "more" >"$dir/$file"
    fails_with "$reason: gh: Server Error (HTTP 502)" "run team-doctor again once GitHub answers"
    rm "$dir/$file"
  done
}

@test "the worker login line holds an owner bypass warning beside another, with both fixes" {
  echo none >"$STUB_FIXTURES/scopes"
  branch_rules "$CONVENTIONER_REPO" dev refused always
  warns_with "GitHub names no scopes for its token, so it is no classic token and its scopes go unchecked; $(owner_item dev "$CONVENTIONER_REPO" 11 always)" \
    "${NEW_TOKEN#fix: }; $(exempt_fix 11)"
}

@test "the worker login line says to split an update ruleset that holds main beside another base" {
  local include=$STUB_FIXTURES/branches/$CONVENTIONER_REPO/11.include
  branch_rules "$CONVENTIONER_REPO" dev refused always
  echo '["refs/heads/dev", "refs/heads/main"]' >"$include"
  warns_with "$(owner_item dev "$CONVENTIONER_REPO" 11 always)" "$(split_fix dev 11)"
  echo '["refs/heads/dev"]' >"$include"
  warns_with "$(owner_item dev "$CONVENTIONER_REPO" 11 always)" "$(exempt_fix 11)"
}

@test "the worker login line leaves out a main the repository does not have" {
  branch_rules "$CONVENTIONER_REPO" main absent
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
  # --setup-only adds main's ruleset whether or not the branch exists, so its fix names main too.
  branch_rules "$CONVENTIONER_REPO" dev unprotected
  fails_with "GitHub does not restrict dev on $CONVENTIONER_REPO to the owner" "$RULESET_FIX"
}

@test "the worker login line says when GitHub does not answer for a branch" {
  echo 'gh: Server Error (HTTP 502)' >"$STUB_FIXTURES/branches/$CONVENTIONER_REPO/dev.error"
  fails_with "the branches of $CONVENTIONER_REPO cannot be read from GitHub as the worker login: gh: Server Error (HTTP 502)" \
    "run team-doctor again once GitHub answers"
}

@test "the worker login line warns on each base or main of a private repository or a personal account's" {
  repo_facts "$CONVENTIONER_REPO" private Organization push
  branch_rules "$CONVENTIONER_REPO" dev unprotected
  branch_rules "$CONVENTIONER_REPO" main pushed
  branch_rules owner/site main unruled
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "WARN worker login: team-worker-bot: pushes to 2 projects and administers none, but $CONVENTIONER_REPO: GitHub cannot restrict dev and main here (a private repository, or a personal account's); owner/site: GitHub cannot restrict main here (a private repository, or a personal account's); fix: $DOC"
}

@test "the worker login line passes with everything right, asking each base and main as the worker login, every call bounded" {
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "PASS worker login: team-worker-bot: pushes to 2 projects, administers none, merges into none of their base branches"
  # Each project's base and main are asked, its rules, and the ruleset of its deletion rule and
  # that of its update rule, here one and the same; site's base is main, so its main is read once,
  # as its base. The owner login then reads each base's rules and its update ruleset.
  assert_equal "$(stub_calls gh | jq -r '.[1] | select(test("/(branches|rulesets)/"))')" \
    "repos/$CONVENTIONER_REPO/branches/dev
repos/$CONVENTIONER_REPO/rules/branches/dev
repos/$CONVENTIONER_REPO/rulesets/11
repos/$CONVENTIONER_REPO/rulesets/11
repos/$CONVENTIONER_REPO/rules/branches/dev
repos/$CONVENTIONER_REPO/rulesets/11
repos/$CONVENTIONER_REPO/branches/main
repos/$CONVENTIONER_REPO/rules/branches/main
repos/$CONVENTIONER_REPO/rulesets/12
repos/$CONVENTIONER_REPO/rulesets/12
repos/owner/site/branches/main
repos/owner/site/rules/branches/main
repos/owner/site/rulesets/12
repos/owner/site/rulesets/12
repos/owner/site/rules/branches/main
repos/owner/site/rulesets/12"
  # Every GitHub call runs on the worker login but the owner's account read and the owner's reads
  # of each base, and the one call with git's answer runs on its token.
  assert_equal "$(owner_calls)" "$(owner_reads)"
  local worker="GH_CONFIG_DIR=<$HOME/.config/agent-team/gh-worker>"
  assert_equal "$(cut -d' ' -f1 "$STUB_CALLS/gh.env" | LC_ALL=C sort | uniq -c | sed 's/^ *//')" "18 $worker
5 GH_CONFIG_DIR=<unset>"
  assert_equal "$(grep -c "GH_TOKEN=<fixture-token-of-team-worker-bot>" "$STUB_CALLS/gh.env")" 1
  # Every gh call, and git's, went through timeout 30; git's helper call is git's own. The os
  # line's one question to systemd, whether the host is headless, has 10 s.
  assert_equal "$(stub_calls timeout | jq -r '.[0:2] | join(" ")' | LC_ALL=C sort | uniq -c | sed 's/^ *//')" "1 10 systemctl
22 30 gh
1 30 git"
}

@test "the worker login line never prints, logs or passes as an argument the worker login's token" {
  local all=''
  run_bin -0 team-doctor
  all+=$output
  run_bin -0 team-doctor --json
  all+=$output
  # A failing step prints its reason, never the token git gave.
  echo fixture-token-of-team-owner >"$STUB_FIXTURES/git-token"
  run_bin -1 team-doctor
  all+=$output
  echo some-other-bot >"$STUB_FIXTURES/worker-as"
  run_bin -1 team-doctor
  all+=$output
  assert_equal "$(grep -c fixture-token-of <<<"$all" || true)" 0
  # Nor is it an argument of gh, of timeout or of git.
  assert_equal "$(cat "$STUB_CALLS/gh.log" "$STUB_CALLS/timeout.log" | grep -c fixture-token-of || true)" 0
  # It reached gh through the environment of git's one call alone.
  assert_equal "$(grep -c 'GH_TOKEN=<fixture-token-of-' "$STUB_CALLS/gh.env")" 3
}

@test "on macOS with a no-mistakes project the worker login line warns that the gate's daemon runs on the machine's own login" {
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login')" "WARN worker login: team-worker-bot: pushes to 2 projects and administers none, but the gate's daemon runs on the machine's own GitHub login on macOS"
  # Without one, it passes.
  sed -i 's/^delivery = "no-mistakes"$/delivery = "direct-pr"/' "$TEAM_HOME/projects.toml"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'worker login' | cut -d: -f1)" "PASS worker login"
}
