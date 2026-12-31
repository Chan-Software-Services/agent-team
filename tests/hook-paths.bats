#!/usr/bin/env bats
# bin/lib/hook-paths: a session keeps running the hooks it started with after the code checkout
# moves under it, so a change must leave every file those hooks run where it was (removed, which
# ci.yml's data job and team-merge run), and the settings files whose hooks a move of the checkout
# changed are what says which sessions to relaunch (changed).

load helpers/common

setup() {
  sandbox
  repo=$(make_repo code dev)
  cd "$repo" || return
  put coordinator.settings.json '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
    {"type": "command", "command": "\"@TEAM_CODE@/bin/hooks/lease-fence\" --coordinator", "onFailure": "block"}]}]},
    "statusLine": {"type": "command", "command": "\"@TEAM_CODE@/bin/quota\" line"}}'
  put settings/worker.json '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
    {"type": "command", "command": "@TEAM_CODE@/bin/hooks/lease-fence", "args": []},
    {"type": "command", "command": "@TEAM_CODE@/bin/team", "args": ["guard", "fence"]}]}]}}'
  put toolkits/browser/hooks/hooks.json '{"hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/../../bin/hooks/axi-banner\" chrome"}]}]}}'
  put toolkits/rust/hooks/hooks.json '{"hooks": {"PostToolUse": [{"hooks": [
    {"type": "command", "command": "node \"${CLAUDE_PLUGIN_ROOT}/hooks/post-edit.mjs\""}]}]}}'
  put bin/lib/gate-claude-settings.json '{"hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": "cat \"$HOME/agent-team/bin/lib/gate-rules.md\""}]}]}}'
  put toolkits/lead/settings.json '{"hooks": {"SubagentStop": [{"hooks": [
    {"type": "command", "command": "@TEAM_CODE@/bin/lead-guard", "args": ["guard", "lead"]}]}]}}'
  put .claude/settings.json '{"hooks": {"Stop": [{"hooks": [
    {"type": "command", "command": "\"$CLAUDE_PROJECT_DIR/bin/tidy\""}]}]}}'
  local script
  for script in bin/hooks/lease-fence bin/hooks/axi-banner bin/team bin/quota bin/tidy bin/other bin/lead-guard; do
    put_script "$script"
  done
  put toolkits/rust/hooks/post-edit.mjs 'process.exit(0)'
  put bin/lib/gate-rules.md 'The rules.'
  git commit -q -m "chore: start the code"
  git checkout -q -b feat/T1-thing
}

# Write each path's content, staged: put <path> <content>
put() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" >"$1"
  git add -- "$1"
}

# An executable script, staged: put_script <path>
put_script() {
  put "$1" "#!/usr/bin/env bash
exec true"
  chmod +x "$1"
  git add -- "$1"
}

commit() {
  git commit -q -m "${1:-feat: change}"
}

removed() {
  run_bin "$1" --separate-stderr lib/hook-paths removed "$repo" "${2:-dev}" "${3:-HEAD}"
}

shim='leave a shim at that path that calls the new command: #!/usr/bin/env bash and the one line exec "$(dirname "${BASH_SOURCE[0]}")/<path to it from there>" <its words> "$@"'

forward='exec "$(dirname "${BASH_SOURCE[0]}")/../team" guard fence "$@"'

# Both settings that ran the old fence run <path> instead, the coordinator's with <word>:
# run_instead <path> [<word>]
run_instead() {
  put coordinator.settings.json "$(jq -n --arg command "\"@TEAM_CODE@/$1\"${2:+ $2}" \
    '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $command, onFailure: "block"}]}]}}')"
  put settings/worker.json "$(jq -n --arg command "@TEAM_CODE@/$1" \
    '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $command, args: ["guard", "fence"]}]}]}}')"
}

# The old fence's path holds a bash script of <line>...: left_as <line>...
left_as() {
  rm -f bin/hooks/lease-fence
  printf '%s\n' '#!/usr/bin/env bash' "$@" >bin/hooks/lease-fence
  chmod +x bin/hooks/lease-fence
  git add bin/hooks/lease-fence
}

# What removed says of the old fence changed under <settings>, which run it no more: unshimmed
# <settings>
unshimmed() {
  echo "bin/hooks/lease-fence would change, though hooks in $1 ran it and run it no more after the merge: leave it as it was, or $shim (exit 0 as that line where they drop the hook and gain none)"
}

@test "a change that deletes a hooked script with no shim fails, naming it and the hooks that run it" {
  git rm -q bin/hooks/lease-fence
  commit
  removed -1
  assert_equal "$output" "bin/hooks/lease-fence would be gone, though hooks in coordinator.settings.json, settings/worker.json run it: $shim"
}

@test "a change that moves a hooked script and leaves a shim at the old path passes" {
  git mv bin/hooks/lease-fence bin/hooks/fence
  put bin/hooks/lease-fence '#!/usr/bin/env bash
exec "$(dirname "${BASH_SOURCE[0]}")/fence" "$@"'
  chmod +x bin/hooks/lease-fence
  git add bin/hooks/lease-fence
  run_instead bin/hooks/fence --coordinator
  commit
  removed -0
  assert_equal "$output$stderr" ""
}

@test "a shim that calls a path the merge does not hold fails, naming the old path" {
  git mv bin/hooks/lease-fence bin/hooks/fence
  put bin/hooks/lease-fence '#!/usr/bin/env bash
exec "$(dirname "${BASH_SOURCE[0]}")/fense" "$@"'
  chmod +x bin/hooks/lease-fence
  git add bin/hooks/lease-fence
  commit
  removed -1
  assert_equal "$output" "bin/hooks/lease-fence would exec bin/hooks/fense, which the merge does not leave runnable, though hooks in coordinator.settings.json, settings/worker.json run it: $shim"
  left_as 'exec "$(dirname "${BASH_SOURCE[0]}")/fence" "$@"'
  commit
  removed -0
}

@test "a shim of the exact form whose target the merged settings run passes, comments beside its one line" {
  run_instead bin/team --coordinator
  left_as '# The fence moved into bin/team.' '' "$forward"
  commit
  removed -0
  assert_equal "$output$stderr" ""
}

@test "where the merged settings run a hooked script no more, one changed into anything but such a shim fails" {
  local both='coordinator.settings.json, settings/worker.json'
  run_instead bin/team --coordinator
  commit
  removed -0
  left_as "$forward" 'true'
  commit
  removed -1
  assert_equal "$output" "$(unshimmed "$both")"
  # A shim to what those settings do not run, and one whose words are shell, are none.
  left_as 'exec "$(dirname "${BASH_SOURCE[0]}")/../other" "$@"'
  commit
  removed -1
  assert_equal "$output" "$(unshimmed "$both")"
  left_as 'exec "$(dirname "${BASH_SOURCE[0]}")/../team" $(false) "$@"'
  commit
  removed -1
  assert_equal "$output" "$(unshimmed "$both")"
}

@test "a symlink at the old path to what the merged settings run passes, one to anything else fails" {
  put bin/hooks/fence '#!/usr/bin/env bash
exec false'
  chmod +x bin/hooks/fence
  put bin/other '#!/usr/bin/env bash
exec other'
  git add bin/hooks/fence bin/other
  ln -sfn fence bin/hooks/lease-fence
  git add bin/hooks/lease-fence
  run_instead bin/hooks/fence
  commit
  removed -0
  ln -sfn ../other bin/hooks/lease-fence
  git add bin/hooks/lease-fence
  commit
  removed -1
  assert_equal "$output" "$(unshimmed 'coordinator.settings.json, settings/worker.json')"
}

@test "exit 0 is the shim of a hook the merged settings drop outright, not of one they replace" {
  put coordinator.settings.json '{"hooks": {}}'
  put settings/worker.json "$(jq '.hooks.PreToolUse[0].hooks |= map(select(.args != []))' settings/worker.json)"
  left_as 'exit 0'
  commit
  removed -0
  run_instead bin/team --coordinator
  commit
  removed -1
  assert_equal "$output" "$(unshimmed coordinator.settings.json)"
}

@test "a hooked file that is no bash script takes no shim: it stays as it was, or becomes a symlink" {
  put toolkits/rust/hooks/hooks.json '{"hooks": {}}'
  commit
  removed -0
  put toolkits/rust/hooks/post-edit.mjs '#!/usr/bin/env bash
exit 0'
  commit
  removed -1
  assert_contains "$output" "toolkits/rust/hooks/post-edit.mjs would change, though hooks in toolkits/rust/hooks/hooks.json ran it"
}

@test "shim says what a file is as a shim, and nothing of any other" {
  left_as '# why it is here' "$forward"
  run_bin -0 lib/hook-paths shim bin/hooks/lease-fence
  assert_equal "$output" "exec ../team"
  left_as 'exit 0'
  run_bin -0 lib/hook-paths shim bin/hooks/lease-fence
  assert_equal "$output" "exit"
  run_bin -1 lib/hook-paths shim bin/team
  assert_equal "$output" ""
  run_bin -3 lib/hook-paths shim bin/nowhere
}

@test "a symlink at the old path to a script that runs passes, and one that leads nowhere fails" {
  git mv bin/hooks/lease-fence bin/hooks/fence
  ln -s fence bin/hooks/lease-fence
  git add bin/hooks/lease-fence
  commit
  removed -0
  git rm -q bin/hooks/fence
  commit
  removed -1
  assert_contains "$output" "bin/hooks/lease-fence would be gone"
}

@test "a change that touches no hook path passes, a removed script that only a status line runs among it" {
  put bin/hooks/lease-fence '#!/usr/bin/env bash
exec false'
  put README.md 'words'
  git rm -q bin/other bin/quota
  commit
  removed -0
  assert_equal "$output$stderr" ""
}

@test "every settings file's hooks hold their files: a toolkit's, the gate's and the checkout's own" {
  git rm -q bin/hooks/axi-banner toolkits/rust/hooks/post-edit.mjs bin/lib/gate-rules.md bin/tidy bin/lead-guard
  git rm -q -r toolkits/browser
  commit
  removed -1
  assert_equal "$output" "$(printf '%s\n' \
    "bin/tidy would be gone, though hooks in .claude/settings.json run it: $shim" \
    "bin/lib/gate-rules.md would be gone, though hooks in bin/lib/gate-claude-settings.json run it: $shim" \
    "bin/hooks/axi-banner would be gone, though hooks in toolkits/browser/hooks/hooks.json run it: $shim" \
    "bin/lead-guard would be gone, though hooks in toolkits/lead/settings.json run it: $shim" \
    "toolkits/rust/hooks/post-edit.mjs would be gone, though hooks in toolkits/rust/hooks/hooks.json run it: $shim")"
}

@test "a hook's path is seen however its command spells the root: the variable quoted alone, or ~ for the home" {
  git checkout -q dev
  put_script bin/third
  put settings/reviewer.json '{"hooks": {"Stop": [{"hooks": [
    {"type": "command", "command": "\"$CLAUDE_PROJECT_DIR\"/bin/quota"},
    {"type": "command", "command": "\"${HOME}\"/agent-team/bin/other"},
    {"type": "command", "command": "bash ~/agent-team/bin/third"}]}]}}'
  commit "feat: hook them"
  git checkout -q -b feat/T2-thing
  git rm -q bin/quota bin/other bin/third
  commit
  removed -1
  assert_equal "$output" "$(printf '%s\n' \
    "bin/quota would be gone, though hooks in settings/reviewer.json run it: $shim" \
    "bin/other would be gone, though hooks in settings/reviewer.json run it: $shim" \
    "bin/third would be gone, though hooks in settings/reviewer.json run it: $shim")"
}

@test "a hooked script that stops being runnable fails: its executable bit gone, or its #! line" {
  chmod -x bin/team
  printf 'exec true\n' >bin/hooks/axi-banner
  git add bin/team bin/hooks/axi-banner
  commit
  removed -1
  assert_equal "$output" "$(printf '%s\n' \
    "bin/team would no longer be executable, though hooks in settings/worker.json run it: $shim" \
    "bin/hooks/axi-banner would no longer start with a #! line, though hooks in toolkits/browser/hooks/hooks.json run it: $shim")"
}

@test "what counts is the merge of the head into the base: a script the base hooks since the branch left it stays" {
  git rm -q bin/other
  commit
  git checkout -q dev
  put settings/reviewer.json '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/other", "args": []}]}]}}'
  commit "feat: hook other"
  removed -1 dev feat/T1-thing
  assert_equal "$output" "bin/other would be gone, though hooks in settings/reviewer.json run it: $shim"
}

@test "a merge with conflicts, a commit that cannot be read and settings that are not JSON cannot be told, exit 3" {
  put README.md 'theirs'
  commit
  git checkout -q dev
  put README.md 'ours'
  commit
  removed -3 dev feat/T1-thing
  assert_equal "$stderr" "hook-paths: the merge of feat/T1-thing into dev conflicts"
  removed -3 dev nowhere
  assert_equal "$stderr" "hook-paths: nowhere is no commit in $repo"
  put settings/worker.json '{"hooks": '
  commit
  removed -3 dev HEAD
  assert_contains "$stderr" "hook-paths: settings/worker.json at "
  assert_contains "$stderr" " is not JSON"
}

@test "settings of the merge that are not JSON cannot be told where they judge what took a hooked script's place" {
  put settings/worker.json '{"hooks": '
  left_as 'exit 0'
  commit
  removed -3
  assert_contains "$stderr" "hook-paths: settings/worker.json at "
  assert_equal "$output" ""
}

@test "changed names the settings files whose hooks differ, one added or removed among them" {
  put coordinator.settings.json '{"hooks": {}, "model": "x"}'
  jq '.env = {A: "b"}' settings/worker.json >w && mv w settings/worker.json
  git add settings/worker.json
  put settings/reviewer.json '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/other", "args": []}]}]}}'
  put settings/planner.json '{"permissions": {}}'
  git rm -q toolkits/rust/hooks/hooks.json
  commit
  run_bin -0 lib/hook-paths changed "$repo" dev HEAD
  assert_equal "$output" "$(printf '%s\n' coordinator.settings.json settings/reviewer.json toolkits/rust/hooks/hooks.json)"
  run_bin -0 lib/hook-paths changed "$repo" HEAD HEAD
  assert_equal "$output" ""
}

@test "a malformed command line is a usage error" {
  run_bin -2 lib/hook-paths
  run_bin -2 lib/hook-paths removed "$repo" dev
  run_bin -2 lib/hook-paths gone "$repo" dev HEAD
  run_bin -2 lib/hook-paths shim
}

# A settings file the check does not read would let a merge take its hooks' files unsaid.
@test "every tracked JSON file with hooks of this repository is one the check reads" {
  local file read hooked=0
  read=$("$REPO_ROOT/bin/lib/hook-paths" settings "$REPO_ROOT" HEAD)
  while IFS= read -r file; do
    jq -e '(.hooks? | type) == "object"' "$REPO_ROOT/$file" >/dev/null 2>&1 || continue
    hooked=$((hooked + 1))
    grep -qxF -- "$file" <<<"$read" || {
      echo "$file has hooks that bin/lib/hook-paths never reads" >&2
      return 1
    }
  done < <(git -C "${REPO_ROOT:?}" ls-files -- '*.json' ':(exclude)tests' ':(exclude)servers')
  ((hooked > 5))
}
